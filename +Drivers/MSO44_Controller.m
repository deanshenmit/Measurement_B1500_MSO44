classdef MSO44_Controller < handle
    % MSO44_Controller: SCPI-over-TCP driver for the Tektronix MSO44 oscilloscope.
    %{
    PHYSICAL INSTRUMENT
      Tektronix MSO44 mixed-signal oscilloscope at TCPIP0::18.25.5.255::4000.
      Four analog channels CH1..CH4 plus an AUX trigger input. Supports
      FastFrame segmented memory for thousands of triggered acquisitions
      held in scope RAM and then bulk-downloaded.

    LIFECYCLE
      ctor([transport, preserveData, recoveryFactory]) uses native tcpclient by default,
                         ByteOrder=little-endian,
                         Timeout=5s, terminator LF. Optional InputBufferSize
                         is set to100MB only when an injected transport has it.
                         *CLS, CLEAR, HEADer OFF, DATa:ENCdg SRIBinary.
                         preserveData=true omits *CLS/CLEAR, preserving existing
                         acquisitions for read-only download diagnostics. Optional
                         recoveryFactory injects a replacement driver for offline tests. Default
                         false keeps normal experiment initialization unchanged.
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
      start / stop      Legacy ACQuire:STATE ON/OFF (start pauses0.4s after).
      armBlockAcquisition([timeoutSeconds]) starts once and verifies ACQUIRE=1
                         AND TRIGGER:STATE=READY before block pulses. ARMED is
                         still pretrigger filling. Default budget=max(5,1.1*record
                         duration+5)s accommodates long records. Failure stops
                         once, without pulses/re-arm; LastAcquisitionArm records
                         progress. Block callers save it as acquisitionArm.
      waitForAcquisition(timeoutSeconds, expectedFrames) polls ACQuire:STATE?
                         until single-sequence acquisition stops; verifies the
                         acquired frame count, allowing stopped counters to finish
                         updating within the same bounded wait. Throws on timeout/
                         persistently incomplete data; never repeats an acquisition.
                         Use before unloading; data availability alone may be stale.
      waitForTrigger    *OPC? polling with 60 s timeout.
      waitForUnloading  Polls DATa:SOUrce:AVAILable? until the scope
                         finishes flushing FastFrame data to the bus.

    DATA OUT: getWaveform(chIndices [, frameIndices])
      For each requested channel, configures DATa:SOUrce, WIDth 2,
      STARt/STOP=recLen, fetches preamble (YMULT, YOFF, YZERO, XINCR,
      XZERO, PT_OFF), then either:
        - Standard mode: one CURVe? read.
        - FastFrame: one CURVe? per distinct requested frame (including summary).
                     Reads stored acquisitions only; never re-arms the scope.
      Each query uses a temporary >=120s read timeout, checks the IEEE definite
      block header against 2*recLen, reads payload in <=16KiB pieces, then LF/CRLF.
      Payload/terminator reads use at most10s each within the >=120s frame budget;
      positive partial reads continue without another query. This avoids consuming
      the entire frame budget in one stalled large VISA read. Empty/failed reads
      abort that connection; only the identity-verified stored-read recovery
      described below can retry download. No acquisition repeat is issued.
      Native TCP polls NumBytesAvailable and requests only buffered bytes. VISA
      on remote R2026b does not support that property. Injected test/legacy
      transports without it retain bounded blocking reads. getWaveform refreshes
      real FastFrame state/count as well as record length before any transfer.
      Each selected frame is synchronized with *OPC? before CURVe?. Native
      stopped FastFrame reads capture all frame timestamps/count/length/state.
      A binary failure closes the socket and allows ONE complete re-download
      through a new connection, only after the identical stopped capture is
      proven by the full timestamp identity. No CLEAR, start or pulses occur.
      Recovery diagnostics/identity remain in waveformTransfer.readRecovery.
      Live/non-FastFrame/unidentifiable or injected transports have no automatic
      recovery unless an offline factory is explicitly supplied. A failed or
      changed-identity recovery aborts, without acquisition retry.
      Failed recovery retains originalFailure, failedTransfer, verifiedIdentity
      (the reconnect read-back) and finalIdentity when available for diagnosis.
      A short/malformed reply carries frame/phase/byte diagnostics;
      no blind flush or partial-frame acceptance. Timeout is restored.
      VISA timeout requests use whole seconds and change only when needed;
      elapsed-time checks enforce the frame budget without rounding-warning spam.
      Returns struct array (one element per channel) with fields:
        .timeVector     [recLen x 1] trigger-relative seconds: (i-PT_OFF)*XINCR+XZERO
        .voltageMatrix  [recLen x M] Volts (M = number of frames returned;
                                            scaling = (raw-YOFF)*YMULT+YZERO)
        .yIncr          scalar Volts-per-LSB (granularity)
        .waveformPreamble actual transfer length, XINCR/XZERO/PT_OFF and Y scaling.
        .waveformTransfer frame order, distinct query count and bytes per frame.
      getWaveform refreshes the instrument record length before transfer.

    FRAME INDEX SEMANTICS
      - frameIndices = []           = summary only (== [0])
      - frameIndices = 0            = summary frame
      - frameIndices = [1, 2, ...]  = real triggered frames (1-indexed)
      - frameIndices = [0, 2:5]     = mix; summary AND frames 2..5
      - Output columns preserve requested order, including duplicate indices.

    LIFECYCLE END
      disconnect()      Re-enable WAVEform display after successful transfers;
                         close the transport without commands after a failure.
      delete (dtor)     Drains residual bytes for up to 120 s, then
                         disconnect. Survives Ctrl+C.

    PITFALLS
      - LastAcquisitionWait retains actual frame counts/progress on timeout;
        timeout errors distinguish a running incomplete capture from a stopped one.
        Optional constructor transport supports offline tests; ordinary construction
        still opens the same physical scope.
      - AcqState is populated by setHorizontal/configFastFrame; getWaveform
        refreshes record length and FastFrame state/count from the hardware.
        Do not change configuration externally during acquisition or transfer.
      - LastWaveformTransfer retains channel/frame, phase, declared/received
        payload bytes, timeout and completion even when downloading fails.
        A failed transfer may leave an unread reply; abort/reconnect rather
        than sending another command into that pending binary response.
      - InputBufferSize 100 MB is large for a reason: 4-channel x 12 Mpts
        captures saturate smaller buffers.
    %}

    properties (SetAccess = private)
        LastAcquisitionSetup = struct()
        LastAcquisitionWait = struct()
        LastAcquisitionArm = struct()
        LastWaveformTransfer = struct()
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
        PollAvailableBytes = false;
        LastVerifiedCapture = struct([])
        PendingCapture = struct([])
        StoredReadRecoveryFactory = [] % Native stopped-capture reconnect; injectable offline.
    end
    
    methods (Static)
        function scope=connectVisaLan()
            % Keep VXI-11 for both the normal connection and stored-read recovery.
            resource='TCPIP0::18.25.5.255::inst0::INSTR';
            reconnect=@()Drivers.MSO44_Controller(visadev(resource),true);
            scope=Drivers.MSO44_Controller(visadev(resource),false,reconnect);
        end

        function yes=sameCapture(before,after)
            yes=before.recoverable && after.recoverable && isequal(before,after);
        end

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
        function obj = MSO44_Controller(transport,preserveData,recoveryFactory)
            % Initializing
            if nargin<2, preserveData=false; end
            validateattributes(preserveData,{'logical','numeric'},{'scalar','binary'});
            if nargin<1 || isempty(transport)
                obj.StoredReadRecoveryFactory=@()Drivers.MSO44_Controller([],true);
            end
            if nargin>=3, obj.StoredReadRecoveryFactory=recoveryFactory; end
            obj.ResourceID = 'TCPIP0::18.25.5.255::4000::SOCKET';
            if nargin<1 || isempty(transport)
                try
                    obj.VisaObj = tcpclient('18.25.5.255',4000, ...
                        ConnectTimeout=5,Timeout=5,EnableTransferDelay=false);
                catch ME
                    error('MSO44:ConnectionFailed', 'Could not connect to scope. Check IP and Port 4000.');
                end
            else
                obj.VisaObj = transport; % Offline transport; no VISA/resource lookup.
            end
            obj.Connected = true;
            obj.VisaObj.ByteOrder = 'little-endian'; % Tektronix is Little Endian
            obj.VisaObj.Timeout = 5;
            if isprop(obj.VisaObj,'NumBytesAvailable')
                try
                    available=obj.VisaObj.NumBytesAvailable;
                    obj.PollAvailableBytes=isnumeric(available) && isscalar(available) && ...
                        isfinite(available) && available>=0;
                catch
                    % R2026b VISA exposes the property but rejects its getter.
                    obj.PollAvailableBytes=false;
                end
            end
            % Increase Input Buffer size to handle large waveforms (e.g., 10MB+)
            % Standard buffer is often too small for deep memory.
            if isprop(obj.VisaObj, 'InputBufferSize')
                obj.VisaObj.InputBufferSize = 100 * 1024 * 1024; % 100 MB
            end

            % Clear status and headers
            configureTerminator(obj.VisaObj, 'LF');
            obj.flush();
            if ~preserveData
                writeline(obj.VisaObj, '*CLS');
                writeline(obj.VisaObj, 'CLEAR');
            end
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

            command=sprintf('%s:SCAle?',cmdGroup);
            try
                verticalScale=obj.query(command,true);
            catch original
                % FastFrame can repartition memory before the next timebase
                % negotiation. The vertical-scale read has no record dependency.
                obj.reconnectSetup(original,0,false);
                verticalScale=obj.query(command,true);
                fprintf('MSO44: confirmed vertical scale after stopped setup reconnect.\n');
            end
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
        
        function info=armBlockAcquisition(obj,timeoutSeconds)
            % Block-only readiness guard. ARMED is still filling pretrigger RAM;
            % READY means an AUX edge can be accepted (vendor printed2-1896).
            obj.PendingCapture=struct([]);
            obj.LastAcquisitionArm=struct();
            try
                rate=obj.query('HORizontal:SAMPLERate?',true);
            catch original
                obj.reconnectSetup(original,0);
                rate=obj.query('HORizontal:SAMPLERate?',true);
            end
            validateattributes(rate,{'numeric'},{'scalar','real','finite','positive'});
            duration=obj.AcqState.RecordLength/rate;
            if nargin<2, timeoutSeconds=max(5,1.1*duration+5); end
            validateattributes(timeoutSeconds,{'numeric'},{'scalar','real','finite','positive'});
            info=struct(recordDuration=duration,timeoutSeconds=timeoutSeconds, ...
                elapsedSeconds=0,triggerState='',acquisitionState=NaN,ready=false,progress={{}});
            obj.LastAcquisitionArm=info; started=tic; obj.start();
            recovered=false;
            while true
                try
                    trigger=obj.query('TRIGger:STATE?'); state=obj.query('ACQuire:STATE?',true);
                catch original
                    if recovered || toc(started)>=timeoutSeconds, rethrow(original); end
                    obj.reconnectSetup(original,1);
                    recovered=true;
                    info.setupReadRecovery=original.message;
                    trigger=obj.query('TRIGger:STATE?'); state=obj.query('ACQuire:STATE?',true);
                end
                info.elapsedSeconds=toc(started); info.triggerState=trigger; info.acquisitionState=state;
                info.progress{end+1}=struct(elapsedSeconds=info.elapsedSeconds,triggerState=trigger,state=state);
                info.ready=state==1 && strcmpi(strtrim(trigger),'READY');
                obj.LastAcquisitionArm=info;
                if info.ready, return; end
                if state==0 || info.elapsedSeconds>=timeoutSeconds
                    obj.stop();
                    error('MSO44:ArmTimeout', ...
                        'No READY AUX capture before pulses: state=%g, trigger=%s after%.3gs (budget%.3gs).', ...
                        state,trigger,info.elapsedSeconds,timeoutSeconds);
                end
                pause(.1);
            end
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
            % This setup runs before arming or sending any pulses.
            validateattributes(expectedFrames,{'numeric'},{'scalar','finite','integer','positive'});
            obj.LastAcquisitionSetup=struct(expectedFrames=expectedFrames);
            try
                info=obj.prepareBlockAcquisitionOnce(expectedFrames);
            catch original
                obj.reconnectSetup(original,0);
                try
                    info=obj.prepareBlockAcquisitionOnce(expectedFrames);
                    info.setupReadRecovery=original.message;
                    obj.LastAcquisitionSetup=info;
                    fprintf('MSO44: verified trigger configuration after setup reconnect, before arming.\n');
                catch cause
                    failure=MException('MSO44:SetupRecoveryFailed', ...
                        'Pre-arm trigger setup could not be verified after reconnect: %s',cause.message);
                    throw(addCause(addCause(failure,original),cause));
                end
            end
        end
    end

    methods (Access=private)
        function reconnectSetup(obj,original,expectedState,requireRecordMatch)
            if nargin<4, requireRecordMatch=true; end
            if ~strcmp(original.identifier,'MSO44:ReadError') || isempty(obj.StoredReadRecoveryFactory)
                rethrow(original);
            end
            obj.Connected=false;
            delete(obj.VisaObj);
            replacement=[];
            try
                Utils.measurementCheckpoint();
                factory=obj.StoredReadRecoveryFactory;
                replacement=factory();
                identity=replacement.query('*IDN?');
                assert(startsWith(identity,'TEKTRONIX,MSO44,'), ...
                    'MSO44:SetupChanged','Unexpected scope identity on setup reconnect: %s.',identity);
                state=replacement.query('ACQuire:STATE?',true);
                assert(state==expectedState,'MSO44:SetupChanged', ...
                    'Setup reconnect acquisition state %g; expected %g.',state,expectedState);
                if requireRecordMatch
                    recordLength=replacement.query('HORizontal:RECOrdlength?',true);
                    assert(recordLength==obj.AcqState.RecordLength,'MSO44:SetupChanged', ...
                        'Setup reconnect record length %g; expected %g.',recordLength,obj.AcqState.RecordLength);
                end
                obj.VisaObj=replacement.VisaObj;
                obj.PollAvailableBytes=replacement.PollAvailableBytes;
                obj.Connected=replacement.Connected;
                replacement.Connected=false;
            catch cause
                if ~isempty(replacement) && replacement.Connected
                    replacement.Connected=false;
                    delete(replacement.VisaObj);
                end
                failure=MException('MSO44:SetupRecoveryFailed', ...
                    'Pre-arm configuration could not be verified after reconnect: %s',cause.message);
                throw(addCause(addCause(failure,original),cause));
            end
        end

        function info=prepareBlockAcquisitionOnce(obj,expectedFrames)
            % Own repeated AUX triggering and verify actual holdoff and capacity.
            obj.setTriggerEdge();
            previousMode=obj.query('TRIGger:A:HOLDoff:BY?');
            previousTime=obj.query('TRIGger:A:HOLDoff:TIMe?',true);
            obj.write('TRIGger:A:HOLDoff:BY TIMe;TIMe 0');
            mode=obj.query('TRIGger:A:HOLDoff:BY?');
            holdoff=obj.query('TRIGger:A:HOLDoff:TIMe?',true);
            fastFrame=obj.query('HORizontal:FASTframe:STATE?',true)~=0;
            restoredFastFrame=false;
            if expectedFrames>1 && ~fastFrame && obj.AcqState.IsFastFrame
                % A large timebase change can silently clear FastFrame.
                % Restore only while stopped and reject a changed timebase.
                assert(obj.query('ACQuire:STATE?',true)==0,'MSO44:FrameConfiguration', ...
                    'FastFrame restoration requires stopped acquisition.');
                timebase=obj.blockTimebaseSignature();
                obj.setAcquisitionMode('HIRes','SEQuence');
                obj.configFastFrame(true,expectedFrames,false);
                fastFrame=obj.query('HORizontal:FASTframe:STATE?',true)~=0;
                assert(isequal(timebase,obj.blockTimebaseSignature()),'MSO44:FrameConfiguration', ...
                    'Restoring FastFrame changed the negotiated timebase. No pulses emitted.');
                restoredFastFrame=fastFrame;
            end
            configured=1; maximum=1;
            if fastFrame
                % Timebase changes may constrain COUNt; restore/read it AFTER them.
                obj.write(sprintf('HORizontal:FASTframe:COUNt %d',expectedFrames));
                configured=obj.query('HORizontal:FASTframe:COUNt?',true);
                maximum=obj.query('HORizontal:FASTframe:MAXFRames?',true);
            end
            info=struct(expectedFrames=expectedFrames,configuredFrames=configured, ...
                maximumFrames=maximum,fastFrame=fastFrame,restoredFastFrame=restoredFastFrame, ...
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

        function signature=blockTimebaseSignature(obj)
            signature=[obj.query('HORizontal:SCAle?',true), ...
                obj.query('HORizontal:SAMPLERate?',true), ...
                obj.query('HORizontal:RECOrdlength?',true), ...
                obj.query('HORizontal:POSition?',true),obj.query('HORizontal:DELay:TIMe?',true)];
        end
    end

    methods
        function info=waitForAcquisition(obj, timeoutSeconds, expectedFrames)
            % Poll real progress; retain counts even when the scope stays armed.
            if nargin < 2, timeoutSeconds = 120; end
            if nargin < 3, expectedFrames = 1; end
            validateattributes(timeoutSeconds, {'numeric'}, {'scalar','finite','positive'});
            info=struct(expectedFrames=expectedFrames,actualFrames=NaN, ...
                acquisitionState=NaN,elapsedSeconds=0,timeoutSeconds=timeoutSeconds, ...
                complete=false,progress=zeros(0,3));
            obj.LastAcquisitionWait=info;
            started=tic; previous=-1; previousState=NaN;
            while true
                Utils.measurementCheckpoint();
                state=NaN;
                try
                    state=obj.query('ACQuire:STATE?',true);
                    info.acquisitionState=state;
                    obj.LastAcquisitionWait=info;
                    if obj.AcqState.IsFastFrame
                        actual=obj.query('ACQuire:NUMFRAMESACQuired?',true);
                    else
                        actual=obj.query('ACQuire:NUMACq?',true);
                    end
                catch original
                    if ~obj.AcqState.IsFastFrame || (isfinite(state) && state~=0) || ...
                            ~strcmp(original.identifier,'MSO44:ReadError') || ...
                            isempty(obj.StoredReadRecoveryFactory) || isempty(obj.LastVerifiedCapture) || ...
                            ~isfield(obj.LastAcquisitionArm,'ready') || ~obj.LastAcquisitionArm.ready
                        rethrow(original);
                    end
                    info.countReadRecovery=obj.recoverStoppedCount(expectedFrames,original);
                    actual=str2double(info.countReadRecovery.captureIdentity.frames);
                    state=0; % Verified stopped on the fresh connection.
                end
                elapsed=toc(started);
                info.actualFrames=actual; info.acquisitionState=state; info.elapsedSeconds=elapsed;
                if actual~=previous || state~=previousState
                    info.progress(end+1,:)=[elapsed actual state];
                    previous=actual; previousState=state;
                end
                obj.LastAcquisitionWait=info;
                if state==0 && isfinite(actual) && actual==expectedFrames, break; end
                if elapsed>timeoutSeconds
                    if state==0
                        error('MSO44:IncompleteAcquisition', ...
                            'Expected %d completed frames; stopped counter remained %g after%.3gs.', ...
                            expectedFrames,actual,elapsed);
                    end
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

        function results = getWaveform(obj,chIndices,frameIndices)
            if nargin<3, frameIndices=[]; end
            factory=obj.StoredReadRecoveryFactory;
            if isempty(factory)
                results=obj.getWaveformOnce(chIndices,frameIndices); return;
            end
            identity=obj.captureIdentity();
            if ~isempty(obj.PendingCapture)
                assert(Drivers.MSO44_Controller.sameCapture(obj.PendingCapture,identity), ...
                    'MSO44:CaptureChanged','Recovered count identity changed before waveform download.');
            end
            % Only frozen FastFrame acquisitions with real timestamps can be
            % recovered. A live/ordinary capture retains the single-read path.
            if ~identity.recoverable
                results=obj.getWaveformOnce(chIndices,frameIndices); return;
            end
            try
                results=obj.getWaveformOnce(chIndices,frameIndices);
                assert(Drivers.MSO44_Controller.sameCapture(identity,obj.captureIdentity()), ...
                    'MSO44:CaptureChanged','Capture changed during download; refusing mixed data.');
                recovery=struct(attempted=false,complete=true,captureIdentity=identity);
            catch original
                if ~strcmp(original.identifier,'MSO44:WaveformTransferFailed'), rethrow(original); end
                failed=obj.LastWaveformTransfer;
                obj.disconnect(); % Never send commands into a pending binary response.
                replacement=[]; after=struct([]); finalIdentity=struct([]);
                incompleteIdentity=struct([]);
                try
                    Utils.measurementCheckpoint();
                    replacement=factory();
                    replacement.StoredReadRecoveryFactory=[]; % One waveform retry only.
                    after=replacement.captureIdentity();
                    if obj.incompleteCaptureMatches(identity,after)
                        % A missing reply leaves the proof incomplete. Verify
                        % every field before reading on another connection.
                        incompleteIdentity=after;
                        replacement.Connected=false;
                        delete(replacement.VisaObj);
                        Utils.measurementCheckpoint();
                        replacement=factory();
                        replacement.StoredReadRecoveryFactory=[];
                        after=replacement.captureIdentity();
                    end
                    assert(Drivers.MSO44_Controller.sameCapture(identity,after), ...
                        'MSO44:CaptureChanged','Stored capture identity changed; refusing read recovery.');
                    fprintf('MSO44: reconnecting to download the SAME stopped capture; no acquisition repeated.\n');
                    results=replacement.getWaveform(chIndices,frameIndices);
                    finalIdentity=replacement.captureIdentity();
                    assert(Drivers.MSO44_Controller.sameCapture(identity,finalIdentity), ...
                        'MSO44:CaptureChanged','Capture changed during recovery download.');
                    obj.VisaObj=replacement.VisaObj; obj.Connected=replacement.Connected;
                    obj.PollAvailableBytes=replacement.PollAvailableBytes;
                    obj.AcqState=replacement.AcqState;
                    obj.LastWaveformTransfer=replacement.LastWaveformTransfer;
                    replacement.Connected=false; % Ownership transferred to this driver.
                    recovery=struct(attempted=true,complete=true,captureIdentity=identity, ...
                        originalFailure=struct(identifier=original.identifier,message=original.message), ...
                        failedTransfer=failed,verifiedIdentity=after,incompleteIdentity=incompleteIdentity);
                catch second
                    if ~isempty(replacement), replacement.disconnect(); end
                    obj.LastWaveformTransfer=failed;
                    obj.LastWaveformTransfer.readRecovery=struct(attempted=true,complete=false, ...
                        captureIdentity=identity,verifiedIdentity=after,finalIdentity=finalIdentity, ...
                        incompleteIdentity=incompleteIdentity, ...
                        originalFailure=struct(identifier=original.identifier,message=original.message), ...
                        failedTransfer=failed,identifier=second.identifier,message=second.message);
                    failure=MException('MSO44:StoredReadRecoveryFailed', ...
                        'Stopped-capture read recovery failed; no new acquisition: %s',second.message);
                    failure=addCause(addCause(failure,original),second); throw(failure);
                end
            end
            obj.LastVerifiedCapture=identity;
            obj.PendingCapture=struct([]);
            for k=1:numel(results), results(k).waveformTransfer.readRecovery=recovery; end
        end

        function results = getWaveformOnce(obj, chIndices, frameIndices)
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
            obj.AcqState.IsFastFrame=obj.query('HORizontal:FASTframe:STATE?',true)~=0;
            if obj.AcqState.IsFastFrame
                obj.AcqState.NumFrames=obj.query('HORizontal:FASTframe:COUNt?',true);
            end
            for wfmIdx = 1:chNum
                chIdx = chIndices(wfmIdx);
                srcStr = sprintf('CH%d', chIdx);
                
                % 1. Setup Data Configuration
                % Concatenate commands to reduce overhead
                % Refresh record length before setting binary transfer bounds.
                recLen = obj.query('HORizontal:RECOrdlength?',true);
                validateattributes(recLen,{'numeric'},{'scalar','finite','integer','positive'});
                obj.AcqState.RecordLength=recLen;
                setupCmd = sprintf('DATa:ENCdg SRIBinary;SOUrce %s;WIDth 2;STARt 1;STOP %d', ...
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
                voltageMatrix = zeros(recLen, actualNumFrames, 'int16');
                
                if obj.AcqState.IsFastFrame
                    validateattributes(frameIndices,{'numeric'}, ...
                        {'vector','real','finite','integer','>=',0,'<=',obj.AcqState.NumFrames});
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
                
                % One bounded response at a time: never queue an entire FastFrame
                % batch behind CURVe?. This also avoids relying on inter-frame
                % framing conventions and preserves arbitrary requested order.
                distinctFrames=unique(frameIndices,'stable');
                fprintf('MSO44 waveform download: %d frame(s), %d points/frame, %.3g MB/frame.\n', ...
                    numel(distinctFrames),recLen,2*recLen/1e6);
                for k=1:numel(distinctFrames)
                    Utils.measurementCheckpoint();
                    frame=distinctFrames(k);
                    if obj.AcqState.IsFastFrame
                        hardwareFrame=frame;
                        if frame==0, hardwareFrame=obj.AcqState.NumFrames+1; end
                        obj.write(sprintf('DATa:FRAMESTARt %d;FRAMESTOP %d',hardwareFrame,hardwareFrame));
                    end
                    rawADC=obj.fetchLineData(recLen,chIdx,frame);
                    columns=find(frameIndices==frame);
                    voltageMatrix(:,columns)=repmat(rawADC,1,numel(columns));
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
                results(wfmIdx).waveformTransfer=struct(frame_indices=frameIndices, ...
                    query_count=numel(distinctFrames),bytes_per_frame=2*recLen, ...
                    read_chunk_bytes=16384,read_timeout_seconds=10, ...
                    timeout_seconds=obj.LastWaveformTransfer.timeoutSeconds, ...
                    transport=class(obj.VisaObj),available_byte_polling=obj.PollAvailableBytes);

            end
            
        end

        function disconnect(obj)
            % Cleanly close connection
            if obj.Connected && ~isempty(obj.VisaObj)
                failed=isfield(obj.LastWaveformTransfer,'complete') && ~obj.LastWaveformTransfer.complete;
                if ~failed
                    writeline(obj.VisaObj, ':DISplay:WAVEform ON');
                end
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
                    count=num2read;
                    if obj.PollAvailableBytes
                        count=min(count,obj.VisaObj.NumBytesAvailable);
                        if count==0, break; end
                    end
                    rawStream = read(obj.VisaObj, count, 'uint8');
                    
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
        function proof=recoverStoppedCount(obj,expectedFrames,original)
            % READY was observed on this arm. The failed poll either saw a
            % stopped state or lost the state reply. Close without writes.
            bytesSource=obj.VisaObj;
            obj.Connected=false;
            delete(bytesSource);
            replacement=[];
            try
                Utils.measurementCheckpoint();
                factory=obj.StoredReadRecoveryFactory;
                replacement=factory();
                candidate=replacement.captureIdentity();
                frames=regexp(candidate.timestamps,'(?:^|,)"?(\d+):\s*\d{2}\.','tokens');
                indices=cellfun(@(item)str2double(item{1}),frames);
                assert(candidate.recoverable && str2double(candidate.frames)==expectedFrames && ...
                    str2double(candidate.recordLength)==obj.AcqState.RecordLength && ...
                    isequal(indices(:).',1:expectedFrames) && ...
                    ~strcmp(candidate.timestamps,obj.LastVerifiedCapture.timestamps), ...
                    'MSO44:CaptureChanged','Missing a fresh stopped capture with the requested full frame count.');
                assert(Drivers.MSO44_Controller.sameCapture(candidate,replacement.captureIdentity()), ...
                    'MSO44:CaptureChanged','Candidate capture changed during count recovery.');
                proof=struct(originalError=original.message,captureIdentity=candidate);
                obj.VisaObj=replacement.VisaObj;
                obj.PollAvailableBytes=replacement.PollAvailableBytes;
                obj.Connected=replacement.Connected;
                replacement.Connected=false;
                obj.PendingCapture=candidate;
                fprintf('MSO44: verified full stopped capture after frame-count reconnect; no acquisition repeated.\n');
            catch cause
                if ~isempty(replacement), replacement.disconnect(); end
                failure=MException('MSO44:CountRecoveryFailed', ...
                    'Frame-count recovery could not verify the stopped capture: %s',cause.message);
                throw(addCause(addCause(failure,original),cause));
            end
        end

        function identity=captureIdentity(obj)
            state=obj.queryOnce('ACQuire:STATE?');
            fast=obj.queryOnce('HORizontal:FASTframe:STATE?');
            identity=struct(state=state,fastFrame=fast,frames='',recordLength='',timestamps='',recoverable=false);
            if str2double(state)~=0 || str2double(fast)~=1, return; end
            identity.frames=obj.queryOnce('ACQuire:NUMFRAMESACQuired?');
            identity.recordLength=obj.queryOnce('HORizontal:RECOrdlength?');
            identity.timestamps=obj.queryOnce('HORizontal:FASTframe:TIMEStamp:ALL?');
            identity.recoverable=str2double(identity.frames)>0 && str2double(identity.recordLength)>0 && ...
                ~isempty(regexp(identity.timestamps,'\d+:.*\d{2}\.\d{2}\.\d{4}','once'));
        end

        function yes=incompleteCaptureMatches(~,expected,actual)
            fields={'state','fastFrame','frames','recordLength','timestamps'};
            yes=~actual.recoverable && all(cellfun(@(field) ...
                isempty(actual.(field)) || strcmp(actual.(field),expected.(field)),fields));
        end

        function reply=queryOnce(obj,command)
            % Identity proof must never flush, recurse or silently retry.
            writeline(obj.VisaObj,command); reply=strtrim(char(readline(obj.VisaObj)));
        end

        % Helper wrapper for writing commands
        function write(obj, cmd)
            writeline(obj.VisaObj, cmd);
            pause(0.005);
        end
        
        % A timeout can leave a late reply on the connection. Do not
        % recursively resend a command or drain an unknown response as data.
        function resp = query(obj, cmd, isNum)
            if nargin < 3, isNum = false; end
            try
                resp = obj.queryOnce(cmd);
                assert(~isempty(resp),'MSO44:EmptyReply','No response received.');
                if isNum
                    resp = str2double(resp);
                    assert(isfinite(resp),'MSO44:InvalidReply','Expected a finite numeric response.');
                end
            catch cause
                failure = MException('MSO44:ReadError','SCPI query %s failed: %s',cmd,cause.message);
                throw(addCause(failure,cause));
            end
        end

        function rawData = fetchLineData(obj,recLen,channel,frame)
            % Vendor block syntax (printed2-9) and CURVe? asynchronous-transfer
            % warning (2-456). One frame per query (DATA:FRAMESTART/STOP,2-462).
            % Read uint8 first: typecast must never see an odd/truncated payload.
            previousTimeout=obj.VisaObj.Timeout;
            timeout=ceil(max(previousTimeout,120));
            headerTimeout=timeout;
            if 2*recLen<=250000, headerTimeout=ceil(max(previousTimeout,15)); end
            restore=onCleanup(@()obj.restoreTimeout(previousTimeout));
            clock=tic;
            obj.LastWaveformTransfer=struct(channel=channel,frame=frame, ...
                recordLength=recLen,expectedBytes=2*recLen,declaredBytes=NaN, ...
                receivedBytes=0,phase='synchronization',timeoutSeconds=previousTimeout, ...
                elapsedSeconds=0,headerTimeoutSeconds=headerTimeout,readChunkBytes=16384,chunkTimeoutSeconds=10, ...
                transport=class(obj.VisaObj),availableBytePolling=obj.PollAvailableBytes,complete=false);
            try
                % Frame selection is a control query. Keep its normal timeout;
                % only the binary transfer needs the deep-record budget.
                assert(str2double(obj.queryOnce('*OPC?'))==1,'MSO44:TransferBusy', ...
                    'Frame selection has not completed before CURVe?.');
                obj.LastWaveformTransfer.phase='header';
                obj.LastWaveformTransfer.timeoutSeconds=timeout;
                clock=tic;
                writeline(obj.VisaObj,'CURVe?');
                header=obj.readWaveformBytes(2,clock);
                obj.LastWaveformTransfer.headerBytes=header';
                assert(header(1)==uint8('#') && header(2)>=uint8('1') && header(2)<=uint8('9'), ...
                    'MSO44:BinaryHeader','Expected a definite-length #<1..9> block; received %s.',mat2str(header'));
                digits=obj.readWaveformBytes(double(header(2)-uint8('0')),clock);
                assert(all(digits>=uint8('0') & digits<=uint8('9')), ...
                    'MSO44:BinaryHeader','Non-decimal payload length in block header.');
                declared=str2double(char(digits'));
                obj.LastWaveformTransfer.declaredBytes=declared;
                assert(declared==2*recLen,'MSO44:BinaryLength', ...
                    'Block declares %d payload bytes; expected %d (2 bytes/point).',declared,2*recLen);
                obj.LastWaveformTransfer.phase='payload';
                payload=obj.readWaveformBytes(declared,clock);
                obj.LastWaveformTransfer.phase='terminator';
                terminator=obj.readWaveformBytes(1,clock);
                if terminator==13, terminator=obj.readWaveformBytes(1,clock); end
                assert(terminator==10,'MSO44:BinaryTerminator','Expected LF after the binary payload; got %d.',terminator);
                rawData=typecast(payload,'int16');
                [~,~,endian]=computer;
                if endian=='B', rawData=swapbytes(rawData); end
                rawData=rawData(:);
                obj.LastWaveformTransfer.phase='complete';
                obj.LastWaveformTransfer.complete=true;
                obj.LastWaveformTransfer.elapsedSeconds=toc(clock);
            catch ME
                info=obj.LastWaveformTransfer;
                failedTimeout=info.timeoutSeconds;
                if strcmp(info.phase,'header'), failedTimeout=info.headerTimeoutSeconds; end
                obj.LastWaveformTransfer.elapsedSeconds=toc(clock);
                if ismember(ME.identifier,{'LabMeasurement:Cancelled','FindSteadyState:TimeBudget'})
                    obj.disconnect();
                    rethrow(ME);
                end
                failure=MException('MSO44:WaveformTransferFailed', ...
                    ['CH%d frame %d download failed during %s: payload %d/%d bytes ' ...
                    '(header declares %g), elapsed %.3g s, read timeout %.3g s. %s ' ...
                    'Transfer was not retried; acquisition was not repeated.'], ...
                    channel,frame,info.phase,info.receivedBytes,info.expectedBytes, ...
                    info.declaredBytes,toc(clock),failedTimeout,ME.message);
                failure=addCause(failure,ME); throw(failure);
            end
        end

        function bytes=readWaveformBytes(obj,count,clock)
            % Numeric read ignores embedded LF bytes; payload length comes from
            % the checked header, never from a terminator search or buffer flush.
            bytes=zeros(count,1,'uint8');
            received=0; checkpoint=tic;
            while received<count
                if toc(checkpoint)>=.1
                    Utils.measurementCheckpoint(); checkpoint=tic;
                end
                budget=obj.LastWaveformTransfer.timeoutSeconds;
                if strcmp(obj.LastWaveformTransfer.phase,'header')
                    budget=obj.LastWaveformTransfer.headerTimeoutSeconds;
                end
                remaining=budget-toc(clock);
                assert(remaining>0,'MSO44:BinaryTimeout','Waveform response exceeded its read budget.');
                % VISA quantizes Timeout. Passing budget-toc (e.g.119.9994)
                % at every read produces a warning for almost every segment.
                % Use integer seconds, avoid redundant property writes, and
                % check elapsed time after the read as well. A blocking read
                % may overrun the budget by <1s due to this coarse ceiling.
                readTimeout=ceil(remaining);
                if ~strcmp(obj.LastWaveformTransfer.phase,'header')
                    readTimeout=min(readTimeout,obj.LastWaveformTransfer.chunkTimeoutSeconds);
                end
                if obj.VisaObj.Timeout~=readTimeout
                    obj.VisaObj.Timeout=readTimeout;
                end
                requested=min(count-received,obj.LastWaveformTransfer.readChunkBytes);
                if obj.PollAvailableBytes
                    available=obj.VisaObj.NumBytesAvailable;
                    if available==0
                        pause(min(.005,remaining));
                        continue;
                    end
                    requested=min(requested,available);
                end
                part=read(obj.VisaObj,requested,'uint8');
                n=numel(part);
                assert(n>0 && n<=requested,'MSO44:BinaryIncomplete', ...
                    'Read returned %d/%d bytes during %s (%d/%d bytes in this segment).', ...
                    n,requested,obj.LastWaveformTransfer.phase,received,count);
                bytes(received+(1:n))=uint8(part(:)); received=received+n;
                if strcmp(obj.LastWaveformTransfer.phase,'payload')
                    obj.LastWaveformTransfer.receivedBytes=received;
                end
                assert(toc(clock)<=budget, ...
                    'MSO44:BinaryTimeout','Waveform response exceeded its read budget.');
            end
        end

        function restoreTimeout(obj,value)
            obj.VisaObj.Timeout=value;
        end
    end
end
