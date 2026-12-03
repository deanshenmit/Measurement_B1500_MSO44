classdef MSO44_Controller < handle
    % MSO44_Controller: VISA-over-Ethernet driver for the Tektronix MSO44 oscilloscope.
    %{
    PHYSICAL INSTRUMENT
      Tektronix MSO44 mixed-signal oscilloscope at TCPIP0::18.25.5.255::4000.
      Four analog channels CH1..CH4 plus an AUX trigger input. Supports
      FastFrame segmented memory for thousands of triggered acquisitions
      held in scope RAM and then bulk-downloaded.

    LIFECYCLE
      ctor              visadev() open, ByteOrder=little-endian,
                         Timeout=5s, InputBufferSize=100MB, terminator LF.
                         *CLS, CLEAR, HEADer OFF, DATa:ENCdg SRIBinary.
      setVertical(ch, scale, offset, position, coupling, bandwidth)
                         CH<n> SCAle, OFFSet, POSition, COUPling, then
                         BANdwidth:GLOBal. Returns the read-back scale.
                         coupling defaults to 'DCLimit' (50 Ω).
      setHorizontal(scalePerDiv, sampleRate, positionPct, delayTime [,niceValues])
                         Disables FastAcq, sets MANual mode with
                         RECORDLength configurable, sample rate and
                         scale/div. Caches RecordLength for getWaveform.
                         delayTime>0 enables horizontal DELay mode.
                         niceValues=true (adaptive block path only) rounds scale
                         UP to1-2-5 and programs an engineering record count using
                         actual rate. Queries final actual scale/rate/length;
                         requested values never replace instrument read-back.
                         Returns struct with .scale .sample_rate
                         .record_length; also requested settings, record_duration,
                         read-back delay_time and capture_start.
      prepareBlockAcquisition(expectedFrames) owns AUX/Normal triggering, resets
                         inherited holdoff to TIME0 and reads its actual value;
                         restores/verifies real COUNt/MAXFRames after timebase changes.
                         LastAcquisitionSetup preserves old/new holdoff and frame limits.
                         Accepts AUX/AUXILIARY and NORM/NORMAL read-back keywords;
                         logs/saves exact replies and reports them on setup failure.
      setTriggerEdge(ch, mode, level, slope)
                         TRIGger:A:TYPe EDGE, mode AUTO/NORMal, source
                         CHn or AUX, slope RISe/FALL. Levels per source.
      setAcquisitionMode(mode, stopAfter)
                         ACQuire:MODe (SAMple|HIRes|AVErage|...) and
                         STOPAfter (RUNStop|SEQuence).
      configFastFrame(enable, count, summaryFrame)
                         Toggle FastFrame state; sets COUNt and Summary
                         Frame overlay; updates AcqState cache.
      setupHighResFastFrame(frameCount)
                         Convenience: HIRes + SEQuence + FastFrame ON +
                         Summary ON. Stops acquisition first.
      start / stop      ACQuire:STATE ON/OFF (start pauses 0.4 s after).
      waitForAcquisition(timeoutSeconds, expectedFrames) polls ACQuire:STATE?
                         until single-sequence acquisition stops; verifies the
                         acquired frame count. Throws on timeout/incomplete data.
                         Use before unloading; data availability alone may be stale.
      waitForTrigger    *OPC? polling with 60 s timeout.
      waitForUnloading  Polls DATa:SOUrce:AVAILable? until the scope
                         finishes flushing FastFrame data to the bus.

    DATA OUT: getWaveform(chIndices [, frameIndices])
      For each requested channel, configures DATa:SOUrce, WIDth 2,
      STARt/STOP=recLen, fetches preamble (YMULT, YOFF, YZERO, XINCR,
      XZERO, PT_OFF), then either:
        - Standard mode: one CURVe? read.
        - FastFrame: separates summary (frame 0) from regular frames,
                     groups regular frames into consecutive chunks
                     (findConsecutiveChunks), and bulk-reads each chunk.
      Returns struct array (one element per channel) with fields:
        .timeVector     [recLen x 1] trigger-relative seconds: (i-PT_OFF)*XINCR+XZERO
        .voltageMatrix  [recLen x M] Volts (M = number of frames returned;
                                            scaling = (raw-YOFF)*YMULT+YZERO)
        .yIncr          scalar Volts-per-LSB (granularity)
        .waveformPreamble actual transfer length, XINCR/XZERO/PT_OFF and Y scaling.
      getWaveform refreshes the instrument record length before transfer.

    FRAME INDEX SEMANTICS
      - frameIndices = []           = summary only (== [0])
      - frameIndices = 0            = summary frame
      - frameIndices = [1, 2, ...]  = real triggered frames (1-indexed)
      - frameIndices = [0, 2:5]     = mix; summary AND frames 2..5
      - chunks of consecutive frames are fetched as one batch for speed.

    LIFECYCLE END
      disconnect()      Re-enable WAVEform display; delete VISA handle.
      delete (dtor)     Drains residual bytes for up to 120 s, then
                         disconnect. Survives Ctrl+C.

    PITFALLS
      - LastAcquisitionWait retains actual frame counts/progress on timeout;
        timeout errors distinguish a running incomplete capture from a stopped one.
        Optional constructor transport supports offline tests; ordinary construction
        still opens the same physical scope.
      - The AcqState cache (RecordLength, IsFastFrame, NumFrames) is
        populated by setHorizontal / configFastFrame. If you change these
        on the scope outside MATLAB, getWaveform will return wrong shapes.
      - readbinblock occasionally fails with "compatible" errors when the
        scope sends fewer bytes than expected. fetchBlockData catches this
        up to 10 times by reading raw uint8 and re-issuing CURVe?.
      - InputBufferSize 100 MB is large for a reason: 4-channel x 12 Mpts
        captures saturate smaller buffers.
    %}

    properties (SetAccess = private)
        LastAcquisitionSetup = struct()
        LastAcquisitionWait = struct()
    end

    properties (Access = private)
        ResourceID
        VisaObj
        % STATE CACHE: Stores the current hardware state to avoid redundant queries
        AcqState = struct(...
            'RecordLength', 2500, ...  % Default
            'IsFastFrame', false, ...   % Is FastFrame active?
            'NumFrames', 0 ...          % How many frames if active
        );
        Connected = false;
    end
    
    methods (Static)
        function value=roundHorizontalScale(minimum)
            % Standard1-2-5 seconds/div, always up to cover the requested interval.
            value=Drivers.MSO44_Controller.preferredCeiling(minimum,[1 2 5 10]);
        end
        function value=roundRecordLength(minimum)
            % Engineering point counts, including125k/250k/625k at common sample rates.
            value=ceil(Drivers.MSO44_Controller.preferredCeiling(minimum,[1 1.25 1.5625 2 2.5 3.125 4 5 6.25 8 10]));
        end
        function value=preferredCeiling(minimum,mantissas)
            validateattributes(minimum,{'numeric'},{'scalar','real','finite','positive'});
            unit=10^floor(log10(minimum)); scaled=minimum/unit;
            index=find(mantissas>=scaled*(1-1e-12),1);
            value=mantissas(index)*unit;
        end
        function t=waveformTimeAxis(count,interval,xzero,pointOffset)
            % Analog time coordinates from the vendor preamble, zero-based i.
            validateattributes(count,{'numeric'},{'scalar','integer','positive','finite'});
            validateattributes(interval,{'numeric'},{'scalar','real','positive','finite'});
            validateattributes(xzero,{'numeric'},{'scalar','real','finite'});
            validateattributes(pointOffset,{'numeric'},{'scalar','real','finite'});
            t=((0:count-1)'-pointOffset)*interval+xzero;
        end
    end

    methods
        function obj = MSO44_Controller(transport)
            % Initializing
            obj.ResourceID = 'TCPIP0::18.25.5.255::4000::SOCKET';
            if nargin<1 || isempty(transport)
                try
                    obj.VisaObj = visadev(obj.ResourceID);
                catch ME
                    error('MSO44:ConnectionFailed', 'Could not connect to scope. Check IP and Port 4000.');
                end
            else
                obj.VisaObj = transport; % Offline transport; no VISA/resource lookup.
            end
            obj.Connected = true;
            obj.VisaObj.ByteOrder = 'little-endian'; % Tektronix is Little Endian
            obj.VisaObj.Timeout = 5;
            % Increase Input Buffer size to handle large waveforms (e.g., 10MB+)
            % Standard buffer is often too small for deep memory.
            if isprop(obj.VisaObj, 'InputBufferSize')
                obj.VisaObj.InputBufferSize = 100 * 1024 * 1024; % 100 MB
            end

            % Clear status and headers
            configureTerminator(obj.VisaObj, 'LF');
            obj.flush();
            writeline(obj.VisaObj, '*CLS');
            writeline(obj.VisaObj, 'CLEAR');
            writeline(obj.VisaObj, 'HEADer OFF');
            % writeline(obj.VisaObj, ':DISplay:WAVEform OFF');

            % Force Scope to use Little-Endian for binary data transfers
            obj.write('DATa:ENCdg SRIBinary');
        end
        
        function verticalScale = setVertical(obj, chIdx, scale, offset, position, coupling, bandwidth)
            % SETVERTICAL Configures channel parameters
            %   chIdx:     Channel number (1, 2, 3, 4)
            %   scale:     Volts per division (e.g., 0.5)
            %   offset:    Analog offset voltage (Subtracts DC bias)
            %   position:  Vertical position in divisions (e.g., 0 for center)
            %   coupling:  'DC', 'AC', or 'DCLimit' (50 Ohm)
            %   bandwidth: 'FULL' or specific value like 20e6, 250e6
            
            % Validate inputs (basic check)
            if nargin < 4, offset = 0; end      % Default 0V offset
            if nargin < 5, position = 0; end    % Default Center screen
            if nargin < 6, coupling = 'DCLimit'; end
            if nargin < 7, bandwidth = 'FULL'; end
            
            if isnumeric(chIdx)
                cmdGroup = sprintf('CH%d', chIdx);
            else
                cmdGroup = chIdx; 
            end
            
            % Send commands
            cmdStr = sprintf([...
                '%s:SCAle %E;', ...                % 1. Scale/Div
                'OFFSet %E;', ...               % 2. Acquire offset
                'POSition %f;', ...              % 3. Display position
                'COUPling %s'], ...               % 4. Coupling Mode
                cmdGroup, scale, offset, position, coupling);

            % Send all at once
            obj.write(cmdStr);
            
            % Bandwidth limit handling
            if strcmpi(bandwidth, 'FULL')
                 obj.write(sprintf('%s:BANdwidth:GLOBal FULL', cmdGroup));
            else
                 % Example: 20MHz limit
                 obj.write(sprintf('%s:BANdwidth:GLOBal %E', cmdGroup, bandwidth));
            end

            verticalScale = obj.query(sprintf('%s:SCAle?', cmdGroup), true);
            fprintf('MSO44 Vertical setting:\n scale = %E V/div\n', verticalScale);
        end

        function params = setHorizontal(obj, scalePerDiv, sampleRate, positionPct, delayTime, niceValues)
            % SETHORIZONTAL Configures horizontal timebase in Manual Mode
            %
            % Arguments:
            %   scalePerDiv:  Horizontal Scale (Seconds per division), e.g., 40e-6
            %   sampleRate:   Sampling Rate (Samples per second), e.g., 6.25e6
            %   recordLength: Number of points to acquire, e.g., 2500
            %   positionPct:  Trigger Position on screen (0 to 95). 
            %                 0 = Trigger at left edge, 50 = Center.
            %                 (Default: 0%)
            
            if nargin < 4, positionPct = 0; end
            if nargin < 5, delayTime = 0; end
            if nargin < 6, niceValues = false; end
            minimumScale=scalePerDiv;
            if niceValues, scalePerDiv=Drivers.MSO44_Controller.roundHorizontalScale(scalePerDiv); end

            if delayTime > 0
                cmdStr = sprintf([...
                    'FASTAcq:STATE OFF;', ...                               % 1. Disable FastAcq
                    ':HORizontal:MODe MANual;', ...                         % 2. Manual Mode
                    ':HORizontal:MODe:MANual:CONFIGure RECORDLength;', ...  % 3. Change affects record length
                    ':HORizontal:SAMPLERate %.17g;', ...                       % 4. Sample Rate
                    'SCAle %.17g'], ...                                        % 5. Scale/Div
                    sampleRate, scalePerDiv);
            else
                cmdStr = sprintf([...
                    'FASTAcq:STATE OFF;', ...                               % 1. Disable FastAcq
                    ':HORizontal:MODe MANual;', ...                         % 2. Manual Mode
                    ':HORizontal:MODe:MANual:CONFIGure RECORDLength;', ...  % 3. Change affects record length
                    ':HORizontal:SAMPLERate %.17g;', ...                       % 4. Sample Rate
                    'SCAle %.17g;', ...                                        % 5. Scale/Div
                    'POSition %.17g;' ...                                      % 6. Position
                    'DELay:MODe OFF'], ...                                  % 7. Delay Mode
                    sampleRate, scalePerDiv, positionPct);
            end
            
            
            % Send all at once
            obj.write(cmdStr);

            recordCommand=NaN;
            if niceValues
                % Read the actual sampling rate before choosing a compatible count.
                actualRate=obj.query('HORizontal:SAMPLERate?',true);
                recordCommand=Drivers.MSO44_Controller.roundRecordLength(scalePerDiv*10*actualRate);
                obj.write(sprintf(':HORizontal:RECOrdlength %.0f',recordCommand));
            end
            params = struct();
            params.scale = obj.query('HORizontal:SCAle?', true);
            params.sample_rate = obj.query('HORizontal:SAMPLERate?', true);
            params.record_length = obj.query('HORizontal:RECOrdlength?', true);

            fprintf('MSO44 Horizontal setting:\n scale = %E second/div\n sample rate = %E Samples/second\n record length = %d\n',...
                params.scale, params.sample_rate, params.record_length);

            % [State Update] Cache the record length for getWaveform use
            obj.AcqState.RecordLength = params.record_length;

            if delayTime > 0
                obj.write(sprintf(':HORizontal:DELay:MODe ON;TIMe %.17g', delayTime + params.scale * 5));
                params.delay_time=obj.query('HORizontal:DELay:TIMe?',true);
                params.position=obj.query('HORizontal:POSition?',true);
                params.capture_start=params.delay_time-params.scale*5;
            else
                params.delay_time=0;
                params.position=obj.query('HORizontal:POSition?',true);
                params.capture_start=-params.position/100*params.scale*10;
            end
            params.record_duration=params.record_length/params.sample_rate;
            params.requested=struct(scale=scalePerDiv,sample_rate=sampleRate, ...
                position=positionPct,capture_start=delayTime,nice_values=niceValues, ...
                minimum_scale=minimumScale,record_length=recordCommand);
        end
        
        function setTriggerEdge(obj, sourceCh,  mode, level, slope)
            % SETTRIGGEREDGE Configures a standard Edge Trigger
            %   sourceCh: Channel number (1-4) or 'AUX'
            %   level:    Voltage level
            %   slope:    'RISe' or 'FALL'
            %   mode:     'AUTO' or 'NORMal'

            if nargin < 2, sourceCh = 'AUX'; end
            if nargin < 3, mode = 'NORMal'; end
            if nargin < 4, level = 1.6; end      % Default 1.6V trigger level
            if nargin < 5, slope = 'RISe'; end    % Default slope
            
            if isnumeric(sourceCh)
                srcStr = sprintf('CH%d', sourceCh);
                % Using command concatenation (;) to speed up setup
                cmd = sprintf('TRIGger:A:TYPe EDGE;MODe %s;LEVel:%s %f;:TRIGger:A:EDGE:SOUrce %s;SLOpe %s', ...
                    mode, srcStr, level, srcStr, slope);
            else
                srcStr = sourceCh; 
                cmd = sprintf('TRIGger:A:TYPe EDGE;MODe %s;EDGE:SOUrce %s;SLOpe %s;:TRIGger:AUXLevel %f', ...
                    mode, srcStr, slope, level);
            end
            
            
            obj.write(cmd);
        end

        function setAcquisitionMode(obj, mode, stopAfter)
            % SETACQUISITIONMODE Standard modes
            %   mode:      'SAMple', 'PEAKdetect', 'HIRes', 'AVErage', 'ENVelope'
            %   stopAfter: 'RUNStop' (continuous) or 'SEQuence' (Single shot)

            if nargin < 2, mode = 'HIRes'; end
            if nargin < 3, stopAfter = 'SEQuence'; end
            
            obj.write(sprintf('ACQuire:MODe %s;STOPAfter %s', mode, stopAfter));
        end
        
        function configFastFrame(obj, enable, count, summaryFrame)
            % CONFIGFASTFRAME Configure FastFrame (Segmented Memory)
            %   enable:       true/false
            %   count:        Number of frames to capture
            %   summaryFrame: true/false (Enable Summary Frame overlay)

            if nargin < 2, enable = true; end
            if nargin < 3, count = 10000; end
            if nargin < 4, summaryFrame = true; end

            % [State Update] Update internal state
            obj.AcqState.IsFastFrame = enable;
            
            if enable
                sumStr = 'ON';
                if ~summaryFrame, sumStr = 'OFF'; end
                obj.write(sprintf('HORizontal:FASTframe:STATE ON;COUNt %d;MULtipleframes:MODe OFF;:HORizontal:FASTframe:SUMFrame:STATE %s', count, sumStr));
                obj.AcqState.NumFrames = count;
                
            else
                obj.write('HORizontal:FASTframe:STATE OFF');
                obj.AcqState.NumFrames = 0;
            end
        end
        
        function setupHighResFastFrame(obj, frameCount)
            % SETUPHIGHRESFASTFRAME Helper for your specific requirement
            % Sets High Res mode, Fast Frame ON, Summary ON
            
            if nargin < 2, frameCount = 10000; end

            obj.stop(); % Stop before changing major modes
            
            % 1. Set High Resolution (12-bit+)
            obj.setAcquisitionMode('HIRes', 'SEQuence'); % Usually Sequence for batch capture
            
            % 2. Enable Fast Frame with Summary
            obj.configFastFrame(true, frameCount, true);
            
            fprintf('MSO44: Configured for HighRes + FastFrame (%d frames).\n', frameCount);
        end

        function start(obj)
            % START Begins acquisition and clears previous data
            obj.write('ACQuire:STATE ON');
            pause(0.4);
        end
        
        function stop(obj)
            % STOP Halts acquisition
            obj.write('ACQuire:STATE OFF');
        end
        
        function waitForTrigger(obj)
            % WAITFORTRIGGER Blocks MATLAB until scope finishes acquisition
            % Crucial for synchronization in loops.

            oldTimeout = obj.VisaObj.Timeout;
            obj.VisaObj.Timeout = 60;
            
            % *OPC? returns 1 when all pending operations are complete.
            try
                res = obj.query('*OPC?');
                % Logic check: *OPC? returns '1' when done.
                if ~startsWith(res, '1')
                     warning('MSO44:OPC', 'Operation Complete returned unexpected value.');
                end
            catch
                warning('MSO44:TriggerTimeout', 'Scope did not trigger within timeout.');
            end

            obj.VisaObj.Timeout = oldTimeout;
           
        end

        function info=prepareBlockAcquisition(obj,expectedFrames)
            % Own repeated AUX triggering; never inherit a front-panel holdoff.
            validateattributes(expectedFrames,{'numeric'},{'scalar','finite','integer','positive'});
            obj.LastAcquisitionSetup=struct(expectedFrames=expectedFrames);
            obj.setTriggerEdge();
            previousMode=obj.query('TRIGger:A:HOLDoff:BY?');
            previousTime=obj.query('TRIGger:A:HOLDoff:TIMe?',true);
            obj.write('TRIGger:A:HOLDoff:BY TIMe;TIMe 0');
            mode=obj.query('TRIGger:A:HOLDoff:BY?');
            holdoff=obj.query('TRIGger:A:HOLDoff:TIMe?',true);
            fastFrame=obj.query('HORizontal:FASTframe:STATE?',true)~=0;
            configured=1; maximum=1;
            if fastFrame
                % Timebase changes may constrain COUNt; restore/read it AFTER them.
                obj.write(sprintf('HORizontal:FASTframe:COUNt %d',expectedFrames));
                configured=obj.query('HORizontal:FASTframe:COUNt?',true);
                maximum=obj.query('HORizontal:FASTframe:MAXFRames?',true);
            end
            info=struct(expectedFrames=expectedFrames,configuredFrames=configured, ...
                maximumFrames=maximum,fastFrame=fastFrame, ...
                previousHoldoffMode=previousMode,previousHoldoffTime=previousTime, ...
                holdoffMode=mode,holdoffTime=holdoff, ...
                triggerSource=obj.query('TRIGger:A:EDGE:SOUrce?'), ...
                triggerMode=obj.query('TRIGger:A:MODe?'));
            obj.LastAcquisitionSetup=info;
            fprintf(['MSO44 Block setup: frames requested/configured/max = %d/%g/%g; ' ...
                'holdoff %s %.9g s -> %s %.9g s; source=%s, mode=%s.\n'], ...
                expectedFrames,configured,maximum,previousMode,previousTime,mode,holdoff, ...
                info.triggerSource,info.triggerMode);
            assert(strcmpi(mode,'TIME') && isfinite(holdoff) && holdoff>=0, ...
                'MSO44:Holdoff','Unable to establish deterministic time holdoff.');
            % Vendor keyword AUXiliary may be returned as AUXILIARY or AUX.
            sourceOK=any(strcmpi(strtrim(info.triggerSource),{'AUX','AUXILIARY'}));
            modeOK=any(strcmpi(strtrim(info.triggerMode),{'NORM','NORMAL'}));
            assert(sourceOK && modeOK,'MSO44:TriggerSetup', ...
                'Block capture requires AUXiliary/Normal; actual source="%s", mode="%s". No pulses emitted.', ...
                info.triggerSource,info.triggerMode);
            assert((expectedFrames==1 || fastFrame) && configured==expectedFrames && maximum>=expectedFrames, ...
                'MSO44:FrameConfiguration', ...
                'Requested %d frames; actual FastFrame=%d, COUNt=%g, MAXFRames=%g. No pulses emitted.', ...
                expectedFrames,fastFrame,configured,maximum);
            obj.AcqState.IsFastFrame=fastFrame;
            obj.AcqState.NumFrames=configured;
        end

        function info=waitForAcquisition(obj, timeoutSeconds, expectedFrames)
            % Poll real progress; retain counts even when the scope stays armed.
            if nargin < 2, timeoutSeconds = 120; end
            if nargin < 3, expectedFrames = 1; end
            validateattributes(timeoutSeconds, {'numeric'}, {'scalar','finite','positive'});
            info=struct(expectedFrames=expectedFrames,actualFrames=NaN, ...
                acquisitionState=NaN,elapsedSeconds=0,timeoutSeconds=timeoutSeconds, ...
                complete=false,progress=zeros(0,3));
            obj.LastAcquisitionWait=info;
            started=tic; previous=-1;
            while true
                state=obj.query('ACQuire:STATE?',true);
                if obj.AcqState.IsFastFrame
                    actual=obj.query('ACQuire:NUMFRAMESACQuired?',true);
                else
                    actual=obj.query('ACQuire:NUMACq?',true);
                end
                elapsed=toc(started);
                info.actualFrames=actual; info.acquisitionState=state; info.elapsedSeconds=elapsed;
                if actual~=previous || state==0
                    info.progress(end+1,:)=[elapsed actual state];
                    previous=actual;
                end
                obj.LastAcquisitionWait=info;
                if state==0, break; end
                if elapsed>timeoutSeconds
                    obj.stop();
                    fprintf('MSO44 acquisition timeout: %g/%d frames, state=%g, elapsed=%.3g s.\n', ...
                        actual,expectedFrames,state,elapsed);
                    error('MSO44:AcquisitionTimeout', ...
                        ['Acquisition did not finish within %.3g seconds after SPGU completion. ' ...
                        'Captured %g/%d frames; acquisition state=%g.'], ...
                        timeoutSeconds,actual,expectedFrames,state);
                end
                pause(0.1);
            end
            if ~isfinite(actual) || actual~=expectedFrames
                error('MSO44:IncompleteAcquisition', ...
                    'Expected %d completed frames; instrument reports %g.', expectedFrames, actual);
            end
            info.complete=true; obj.LastAcquisitionWait=info;
        end

        function waitForUnloading(obj)
            % WAITFORUNLOADING Blocks MATLAB until scope finishes unloading
            % Crucial for synchronization in loops.

            oldTimeout = obj.VisaObj.Timeout;
            probeTimeout = 0.5; 
            obj.VisaObj.Timeout = probeTimeout;
            
            fprintf('Acquisition hardware stopped. Polling for data ready...\n');
            
            maxWaitTime = 120; 
            t = tic;
            
            while toc(t) < maxWaitTime
                try
                    obj.VisaObj.flush();
                    response = obj.query('DATa:SOUrce:AVAILable?');
                    
                    if strlength(response) > 0 && response ~= "NONE"
                        fprintf('\n  [Scope] Ready! Available Sources: %s\n', response);
                        obj.VisaObj.Timeout = oldTimeout;
                        return;
                    else
                        fprintf('.'); 
                        pause(probeTimeout);
                    end
                    
                catch ME
                    if contains(ME.identifier, 'Timeout') || contains(ME.message, 'Timeout')
                        fprintf('.'); 
                    else
                        obj.VisaObj.Timeout = oldTimeout;
                        rethrow(ME);
                    end
                end
                
                pause(0.2);
            end

            obj.VisaObj.Timeout = oldTimeout;
            error('MSO44:DataAvailabilityTimeout', 'Timed out waiting for data availability.');

        end

        function results = getWaveform(obj, chIndices, frameIndices)
            % GETWAVEFORM Downloads waveform data with Batch Optimization
            %
            % Usage:
            %   results = obj.getWaveform(1);           % Get Summary Frame
            %   results = obj.getWaveform(1, [1:10]);   % Get Frames 1 to 10 (Batch read)
            %   results = obj.getWaveform(1, [1,3,5]);  % Get 1, 3, 5 (Hopping)
            %   results = obj.getWaveform(1, [0, 2:5]); % Summary + Frames 2-5
            %
            % Output:
            %   timeVector:    [N x 1] vector (Time relative to trigger)
            %   voltageMatrix: [N x M] matrix (Columns correspond to requested frames)
            %   yIncr: [1 x 1] scalar (Voltage granularity)
            
            chNum = length(chIndices);
            results = struct();
            for wfmIdx = 1:chNum
                chIdx = chIndices(wfmIdx);
                srcStr = sprintf('CH%d', chIdx);
                
                % 1. Setup Data Configuration
                % Concatenate commands to reduce overhead
                % Refresh record length before setting binary transfer bounds.
                recLen = obj.query('HORizontal:RECOrdlength?',true);
                validateattributes(recLen,{'numeric'},{'scalar','finite','integer','positive'});
                obj.AcqState.RecordLength=recLen;
                setupCmd = sprintf('DATa:SOUrce %s;WIDth 2;STARt 1;STOP %d', ...
                    srcStr, recLen);
                obj.write(setupCmd);
                
                % 2. Handle Inputs
                if ~obj.AcqState.IsFastFrame
                    % Normal Mode: Ignore indices, just get current data
                    frameIndices = 1; 
                    actualNumFrames = 1;
                else
                    if nargin < 3 || isempty(frameIndices)
                        frameIndices = 0; % Default to summary frame
                    end
                    actualNumFrames = length(frameIndices);
                end
                
                % 3. Pre-allocate Output Matrix
                % Pre-allocation is crucial for speed with large data
                voltageMatrix = zeros(recLen, actualNumFrames);
                
                if obj.AcqState.IsFastFrame
                    firstFrame=frameIndices(1);
                    if firstFrame==0, firstFrame=obj.AcqState.NumFrames+1; end
                    obj.write(sprintf('DATa:FRAMESTARt %d;FRAMESTOP %d',firstFrame,firstFrame));
                end
                % 4. Fetch Preambles (Scaling)
                % Assuming scaling is constant across frames in one run
                try
                    ymult = obj.query('WFMOutpre:YMULT?', true);
                    yoff = obj.query('WFMOutpre:YOFF?', true);      
                    yzero = obj.query('WFMOutpre:YZERO?', true);     
                    xincr = obj.query('WFMOutpre:XINCR?', true);
                    xzero = obj.query('WFMOutpre:XZERO?', true);
                    pointOffset = obj.query('WFMOutpre:PT_OFF?', true);
                catch
                    error('MSO44:PreambleError', 'Failed to parse waveform preamble.');
                end
                
                % 5. Smart Batch Processing
                if ~obj.AcqState.IsFastFrame
                    % -- Standard Mode --
                    rawADC = obj.fetchLineData();
                    voltageMatrix(:, 1) = rawADC;
                    
                else
                    % -- Fast Frame Mode --
                    
                    % A. Separate Summary Frame (0) from Regular Frames (>0)
                    maskSummary = (frameIndices == 0);
                    maskRegular = (frameIndices > 0);
                    
                    idxSummary = find(maskSummary);  % Position in output matrix
                    valRegular = frameIndices(maskRegular); % Actual frame numbers
                    idxRegular = find(maskRegular);  % Position in output matrix
                    
                    % B. Handle Summary Frame (must be fetched individually)
                    if ~isempty(idxSummary)
                        obj.write(sprintf('DATa:FRAMESTARt %d;FRAMESTOP %d', ...
                            obj.AcqState.NumFrames+1, obj.AcqState.NumFrames+1));
                        rawADC = obj.fetchLineData();
                        % Handle case where summary maps to multiple requests (unlikely but safe)
                        for k = 1:length(idxSummary)
                            voltageMatrix(:, idxSummary(k)) = rawADC;
                        end
                    end
                    
                    % C. Handle Regular Frames (Chunk Optimization)
                    if ~isempty(valRegular)
                        % Identify consecutive regions in requested frames
                        % e.g., [1 2 3 5 8 9] -> chunks: [1 3], [5 5], [8 9]
                        chunks = obj.findConsecutiveChunks(valRegular);
                        
                        currentOutCol = 1; % Tracker for "Regular" output columns
                        
                        for i = 1:size(chunks, 1)
                            startF = chunks(i, 1);
                            stopF  = chunks(i, 2);
                            count  = stopF - startF + 1;
                            
                            % Configure Scope for Range
                            obj.write(sprintf('DATa:FRAMESTARt %d;FRAMESTOP %d', startF, stopF));
                            
                            % Fetch Block
                            if count == 1
                                rawADC = obj.fetchLineData();
                            else
                                % If count > 1, scope returns all data concatenated
                                rawADC = obj.fetchBlockData(recLen, count);
                            end
                            
                            % Size check Logic
                            % rawADC will be (recLen) x (count)
                            if any(isnan(rawADC(:)))
                                error('MSO44:IncompleteData', 'Data size mismatch. Expected %d pts, got %d.', ...
                                    recLen*count, sum(~isnan(rawADC(:))));
                            else
                                % Assign to the correct columns in the main matrix
                                % We use idxRegular to map back to user's requested order
                                targetCols = idxRegular(currentOutCol : currentOutCol + count - 1);
                                voltageMatrix(:, targetCols) = rawADC;
                            end
                            
                            currentOutCol = currentOutCol + count;
                        end
                    end
                end
    
                % 6. Convert to Physical Units (Vectorized for Speed)
                results(wfmIdx).voltageMatrix = ((double(voltageMatrix) - yoff) * ymult) + yzero;
                
                % 7. Time Vector
                results(wfmIdx).timeVector = Drivers.MSO44_Controller.waveformTimeAxis(recLen,xincr,xzero,pointOffset);
    
                % 8. Voltage granularity
                results(wfmIdx).yIncr = ymult;
                results(wfmIdx).waveformPreamble=struct(record_length=recLen, ...
                    sample_interval=xincr,time_origin=results(wfmIdx).timeVector(1), ...
                    xzero=xzero,point_offset=pointOffset,y_multiplier=ymult, ...
                    y_offset=yoff,y_zero=yzero);
            end
            
        end

        function disconnect(obj)
            % Cleanly close connection
            if obj.Connected && ~isempty(obj.VisaObj)
                writeline(obj.VisaObj, ':DISplay:WAVEform ON');
                delete(obj.VisaObj);
            end
            obj.Connected = false;
        end

        function delete(obj)
            % DESTRUCTOR: Cleanly close connection
            if ~obj.Connected || isempty(obj.VisaObj)
                return;
            end
            obj.VisaObj.Timeout = 5;
            maxWaitTime = 120; 
            num2read = 10000;
            t = tic;
            
            while toc(t) < maxWaitTime
                try
                    rawStream = read(obj.VisaObj, num2read, 'uint8');
                    
                    if isempty(rawStream)
                        break;
                    else
                        pause(0.5);
                    end
                    
                catch ME
                    fprintf('Error occurred while deleting MSO44: %s\n', ...
                        ME.message);
                    break;
                end
                
                pause(0.2);
            end
            obj.disconnect();
        end

        function flush(obj)
            flush(obj.VisaObj);
        end
    end

    methods (Access = private)
        % Helper wrapper for writing commands
        function write(obj, cmd)
            writeline(obj.VisaObj, cmd);
            pause(0.005);
        end
        
        % Helper wrapper for queries
        function resp = query(obj, cmd, isNum)
            if nargin < 3
                isNum = false;
            end
            writeline(obj.VisaObj, cmd);
            try
                resp = readline(obj.VisaObj);
                resp = strtrim(resp);
                if isNum
                    resp = str2double(resp);
                    if isnan(resp)
                        error('NoneNumericOutput');
                    end
                end
            catch
                warning('Readline error!');
                maxWaitTime = 120; 
                num2read = 10000;
                t = tic;
                
                while toc(t) < maxWaitTime
                    try
                        rawStream = read(obj.VisaObj, num2read, 'uint8');
                        
                        if isempty(rawStream)
                            resp = obj.query(cmd, isNum);
                            return;
                        else
                            pause(0.5);
                        end
                        
                    catch ME
                        if contains(ME.identifier, 'Timeout') || contains(ME.message, 'Timeout')
                            resp = obj.query(cmd, isNum);
                            return;
                        else
                            break;
                        end
                    end
                    
                    pause(0.2);
                end
                error('MSO44:ReadError', 'Error occurred while flushing read buffer: %s\n', ...
                    ME.message);
            end
        end

        function chunks = findConsecutiveChunks(~, indices)
            % FINDCONSECUTIVECHUNKS Identifies consecutive ranges
            % Input:  [1 2 3 5 8 9]
            % Output: [1 3; 5 5; 8 9] (N x 2 matrix of Start/Stop)
            
            if isempty(indices), chunks = []; return; end
            
            % Ensure sorted for algorithm (but we map back later)
            % Note: If user asks for [3, 2, 1], we fetch [1-3] then flip in logic?
            % For simplicity, this driver assumes user sends sorted or we sort it.
            % Let's sort to optimize fetch, output mapping handles order.
            sortedIdx = sort(indices);
            
            % Vectorized logic to find breaks
            d = diff(sortedIdx);
            breakPoints = [0, find(d > 1), length(sortedIdx)];
            
            chunks = zeros(length(breakPoints)-1, 2);
            
            for i = 1:length(breakPoints)-1
                idxStart = breakPoints(i) + 1;
                idxEnd   = breakPoints(i+1);
                chunks(i, 1) = sortedIdx(idxStart);
                chunks(i, 2) = sortedIdx(idxEnd);
            end
        end
        
        function rawData = fetchLineData(obj)
            % FETCHRAWDATA Low-level wrapper for CURVe? and readbinblock

            writeline(obj.VisaObj, 'CURVe?');
            
            % readbinblock handles the #NXXXX header automatically
            rawData = readbinblock(obj.VisaObj, 'int16')';
            
            % Flush the newline character
            read(obj.VisaObj, 1, 'char');
        end

        function rawData = fetchBlockData(obj, recLen, numFrames)
            % FETCHRAWDATA Low-level wrapper for CURVe? and readbinblock
            for tryIdx = 1:10
                try
                    rawData = NaN(recLen, numFrames);
        
                    fprintf('Fetching large block of data...\n');
        
                    writeline(obj.VisaObj, 'CURVe?');
                    
                    % readbinblock handles the #NXXXX header automatically
                    for frameIdx = 1: numFrames
                        rawData(:, frameIdx) = readbinblock(obj.VisaObj, 'int16')';
        
                        % Flush the newline character
                        read(obj.VisaObj, 1, 'char');
                    end
                    return
                catch ME
                    if contains(ME.message, 'compatible')
                        warning('Readbinblock error!');
                        maxWaitTime = 120; 
                        num2read = recLen * numFrames / 10;
                        t = tic;
                        flushed = false;
                        
                        while toc(t) < maxWaitTime
                            try
                                rawStream = read(obj.VisaObj, num2read, 'uint8');
                                
                                if isempty(rawStream)
                                    flushed = true;
                                    break    
                                else
                                    pause(0.5);
                                end
                                
                            catch ME2
                                if contains(ME2.identifier, 'Timeout') || contains(ME2.message, 'Timeout')
                                    flushed = true;
                                    break
                                else
                                    flushed = false;
                                    break;
                                end
                            end
                        end
                        if flushed
                            continue;
                        else
                            error('MSO44:ReadError', 'Unable to flush read buffer.');
                        end
                    end
                    rethrow(ME);
                end
            end
            error('MSO44:ReadError', 'Unable to read data with compatible size.');
        end

        function rawData = fetchBlockDataOld(obj, recLen, numFrames)
            % FETCHRAWDATA Manually calculates packet size and reads pure data
            % Returns: A column vector (int16) of size [recLen * numFrames x 1]
            
            fprintf('Fetching large block of data...\n');

            oldTimeout = obj.VisaObj.Timeout;
            BlockTimeout = 120; 
            obj.VisaObj.Timeout = BlockTimeout;

            writeline(obj.VisaObj, 'CURVe?');
        
            % 1. Calculate the size of ONE frame packet
            % Formula: Header(#NXXXX) + Data(2*recLen) + Terminator(\n)
            
            dataBytes = recLen * 2;              % 2 bytes per point (SRIbinary)
            numDigits = length(num2str(dataBytes)); % Calculate N
            headerSize = 1 + 1 + numDigits;      % '#' + 'N' + 'XXXX'
            termSize = 1;                        % '\n' (usually 1 byte)
            
            bytesPerFrame = headerSize + dataBytes + termSize;
            
            % 2. Calculate TOTAL bytes for this chunk
            totalBytesToRead = bytesPerFrame * numFrames;
            
            % 3. Read everything as a raw byte stream (uint8)
            % This prevents the blocking issue by reading exactly what is expected
            rawStream = read(obj.VisaObj, totalBytesToRead, 'uint8');
            obj.VisaObj.Timeout = oldTimeout;
            
            % 4. Reshape to separate frames [BytesPerFrame x NumFrames]
            % If data is incomplete, this reshape might error, which is good for debugging
            try
                rawMatrix = reshape(rawStream, bytesPerFrame, numFrames);
            catch
                error('Data incomplete. Expected %d bytes, got %d.', totalBytesToRead, length(rawStream));
            end
            
            % 5. Strip Header and Terminator (Slicing)
            % Keep only the middle part (the actual waveform bytes)
            cleanBytes = rawMatrix((headerSize + 1) : (end - termSize), :);
            
            % 6. Convert to int16 (SRIbinary is Little Endian, PC is Little Endian)
            % typecast works on the whole block linearly
            rawData = typecast(uint8(cleanBytes(:)), 'int16');
            
            % At this point, rawData is a (recLen * numFrames) x 1 vector.
        end
    end
end
