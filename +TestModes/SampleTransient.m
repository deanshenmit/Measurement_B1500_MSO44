classdef SampleTransient < TestModes.BaseMode
    % Time sampling device current response under a pulse train waveform using fast frame mode on oscilloscope
    %{
    PHYSICAL EXPERIMENT
      Fire a chosen pulse train (pulseGeneratorMode) on the SPGU while
      the MSO44 captures the response on chIdx in FastFrame mode (one
      frame per pulse). Two operating modes:
        'source' — D channel is voltage-clamped at VRead (read), Offset
                   channel forces a current IOffset = -conductance*VRead
                   so the scope sees only the *deviation* current. Useful
                   for tiny-signal transient measurements with a
                   transimpedance amp (TIA_gain).
        'gate'   — D forced at VZero; no offset channel; raw transient.

    INPUTS (.self)
      pulseGeneratorMode 'PulseTrainDescV'  child TestMode driving SPGU.
      chIdx 1                               scope channel.
      vertical_scale 0.01                   V/div on scope.
      min_vertical_scale 0.001              hard minimum actual V/div;
                                             RetentionAdaptive supplies .020.
                                             Applies before acquisition,
                                             including predicted small signals.
      horizontal_window 40e-3               total time window (s).
      sample_rate 1.25e5                    Sa/s.
      FastFrame_count 100                   number of frames to acquire.
      all_frames true                       if true, get_waveform fetches
                                             frames 0..FastFrame_count
                                             (summary + every frame),
                                             else only frame 0 (summary).
      skip_init_shutdown false              true when used as a sub-mode
                                             (parent owns SMU lifecycle).
      ADC*/IRange/VRange/VComp              SMU init parameters.
      VRead 0.02                            read voltage on D (V).
      VZero 1.5e-4                          gate-mode bias on D (V).
      conductance 7.52e-5                   nominal device G (S).
      mode 'source'                         'source' or 'gate'.
      .global D, Offset_channel, TIA_gain   channel + amp config.
      PulseTrainDescVBlock: pure block repeats, one base_time, then meas.
      response_only=false preserves the legacy full record. When true, the
      stored response covers only [meas_start, meas_start+width). Gate and
      source also save immediate pre-rise samples separately. The acquisition
      uses half of base_time at most; response_prerise_points caps the count.
      The measurement pulse width is fixed.
      fixed_meas_width=false allows legacy diagnostic-window rounding to extend
      the plateau. Set it for a separate back-enabled Servo that must fit the
      same physical measurement pulse as response-only acquisition.
      The same capture includes end-at-base diagnostic when back_enabled.
      End base dwell is automatically >=max(base_time, 2*baseline_guard +
      (min_baseline_points+2)/actual_sample_rate); back pulse width is unchanged.
      Re-negotiate coverage before SRP, then verify >=N actual guarded end
      samples after transfer. baseline_guard=50us applies only to this end check.
      Scope rounding is negotiated before SRP; rounded-up time extends the
      actual meas plateau, saved separately from requested_meas_t_pulse.
      Real frames only; actual transfer length/time axis are authoritative.
      Block vertical scale is rounded UP to1mV/div and read-back checked.
      Internal vertical_reference_peak/window (defaultNaN) carry previous
      window raw-voltage evidence supplied by RetentionAdaptive. Response-only
      V/div uses peak/2. Full diagnostic records scale that value by
      effective_meas/reference_window and recheck it after timebase rounding.
      Extrema target the central +/-2 divisions (four total), with
      zero scope voltage centered; raw real-frame clipping is checked before
      averaging. A too-small read-back is retried with a larger command; range
      clamp fails before SRP. Results.verticalSelection saves this decision
      and minimumAllowedScale; min_vertical_scale bounds every block choice.
      Results include requestedScope, actualScope (including waveform preamble),
      waveformTiming and effective_window. No fixed sample count is assumed.
      Block horizontal requests use standard1-2-5 scales and engineering point
      counts (e.g.1ms/div and125k points at12.5MS/s), rounded UP. Actual scale,
      rate/length/delay and effective plateau remain authoritative and saved.
      Multi-frame blocks enforce sequence_time >= capture_start + 1.5*
      actual_record_duration, plus actual holdoff and extra rearm slack.
      rearm_record_fraction=0.5: minimum gap as a fraction of the record.
      rearm_extra_time=1ms (nonnegative seconds) plus four samples is added.
      Enforced only for repeat>1.
      Block acquisition resets inherited holdoff to TIME0 and reads it back.
      Actual FastFrame count/capacity are checked after final timebase settings.
      acquisitionSetup and acquisitionWait preserve setup, actual counts and
      progress; failures save these before cleanup. Log prints full trigger timing.
      Block waveform download failures save waveformTransfer/transferFailure
      before cleanup (frame/phase/expected/received bytes); no automatic rerun.
      actualScope.waveformTransfer preserves successful download metadata.
      acquisitionArm records a verified READY AUX trigger before any block
      pulses, with a wait budget scaled to actual record duration.
      Automatic post-capture padding is at V_rest; back width/base_time stay fixed.
      Results.triggerSafety saves period, record end and available rearm gap.
      With global.gateSafetyEnabled, Results.gateSafety archives the validated
      programmed voltage/exposure report after the block generator completes.
      Results.timeAlignment saves actual first-point offset from meas rise;
      timeVector is already meas-relative, never re-zeroed to its first point.
      min_baseline_points=8 with baseline_estimator='leading': fixed leading
      raw points from base start, allowed past meas rise. 'time_bins' selects
      all real pre-meas points when >=8 exist; parent bins them for quality.
      Otherwise falls back to leading points. Never raises sample_rate.
      Results save baselinePointCount/baselineSampleIndices for exact reuse.
      max_record_length/max_total_points=31.25M;
      acquisition_timeout_margin=30s after SPGU completion.
      .PulseTrain*.self                     params for the chosen
                                             pulse generator sub-mode.

    OUTPUT TREE
      timeVector     [N x 1]               scope time axis (s).
      currentMatrix  [N x M]               current per frame (A);
                                            M = FastFrame_count+1 if
                                            all_frames else 1.
      currentIncr    scalar                A-per-LSB (granularity).

    PLOTS
      plotResults builds a Vds(t) reference (red) overlaid on a 2-D
      probability density of all frames (white-to-blue cmap).
    %}

    properties
        PulseGenerator
    end

    methods (Static)
        function indices=initialSampleIndices(time,T,count,estimator)
            % Select real pre-meas points or compatible leading-point fallback.
            if nargin<4, estimator='leading'; end
            assert(any(strcmp(estimator,{'leading','time_bins'})), ...
                'SampleTransient:InitialEstimator','Unknown baseline_estimator.');
            validateattributes(count,{'numeric'},{'scalar','integer','positive','finite'});
            t=time(:); tolerance=8*eps(max(1,max(abs(t))));
            if strcmp(estimator,'time_bins')
                indices=find(t>=T.baseline_interval(1)-tolerance & t<0);
                if numel(indices)>=count, return; end
            end
            indices=find(t>=T.baseline_interval(1)-tolerance & ...
                t<T.plateau_end-T.meas_start,count,'first');
            assert(numel(indices)==count,'SampleTransient:InitialPoints', ...
                'Record has fewer than %d initial-level points before meas ends.',count);
        end

        function scale=roundVerticalScale(minimum)
            % Project range policy: round V/div UP to the next1mV/div.
            validateattributes(minimum,{'numeric'},{'scalar','real','finite','nonnegative'});
            scale=max(1e-3,ceil(minimum/1e-3)*1e-3);
        end

        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                pulseGeneratorMode = 'PulseTrainDescV', ...
                chIdx = 1, ... % oscilloscope channel number
                vertical_scale = 0.01, ... % Volts per division
                min_vertical_scale = 1e-3, ... % standalone floor; RetentionAdaptive supplies its common20mV/div
                vertical_reference_peak = NaN, ... % internal previous-window scope volts
                vertical_reference_window = NaN, ... % internal previous effective plateau(s)
                horizontal_window = 40e-3, ... % Seconds
                horizontal_position = 0, ... % 0 to 95
                horizontal_delay = 0, ... % 0 for disabling delay mode
                sample_rate = 1.25e5, ... % MS/s
                FastFrame_count = 100, ...
                all_frames = true, ...
                min_baseline_points = 8, ...
                response_only = false, ... % block acquisition around the measurement response only
                response_prerise_points = 8, ... % measured pre-rise sample count when time permits
                fixed_meas_width = false, ... % keep plateau fixed when acquiring back diagnostics
                baseline_estimator = 'leading', ...
                baseline_guard = 50e-6, ...
                max_record_length = 31.25e6, ...
                max_total_points = 31.25e6, ...
                acquisition_timeout_margin = 30, ...
                rearm_extra_time = 1e-3, ... % seconds beyond the fractional record guard
                rearm_record_fraction = .5, ... % repeated blocks only
                skip_init_shutdown = false, ... % Skip SMU init and shutdown (set true when used as sub-mode)
                ADCIntMode  = 2, ...     % 0 - Auto, 1 - Manual, 2 - PLC
                ADCFactor   = 3, ...    % integration time coefficient (PLC N)
                IRange      = 16, ...     % current range (0 = auto)
                VRange      = 5, ...    % voltage range code
                VComp       = 20, ...     % V, voltage compliance
                VRead       = 0.02, ...   % V, read voltage applied
                VZero       = 1.5e-4, ... % V, voltage applied for gate current
                conductance = 7.52e-5, ... % S
                mode        = 'source' ... % 'source' or 'gate'
            );
            defaults.global = struct( ...
                D = 6, ...
                Offset_channel = 8, ...
                TIA_gain = 1e4 ...
            );
            defaults.PulseTrainDescV.self = struct( ...
                trigger_state = 1, ...
                repeat = 100, ...
                loadZ = 1e6, ... % Ohm
                desc_V_up_start = 2.8, ...  %V % Pulse voltages
                desc_V_dn_start = -3.2, ...
                V_rest          = NaN, ...
                desc_V_step     = 0.2, ...  %V % Pulse voltages
                desc_t_pulse    = 10e-6, ...
                desc_t_edge     = 10e-6, ...
                desc_t_period   = 100e-6, ...
                desc_t_delay    = 50e-6, ...
                skip_meas       = true, ...
                V_pre           = NaN, ...
                V_meas          = -0.2, ...  %V % Pulse voltages
                V_back          = 1.87, ...  %V % Pulse voltages
                t_pulse         = 10e-6, ...
                t_edge          = 10e-6, ...
                t_pre           = 200e-6, ...
                t_meas          = 35e-3, ...
                t_aux           = 50e-6, ... 
                t_back          = 200e-6, ...
                meas_t_period   = 200e-6, ...
                back_t_period   = 100e-6, ...
                no_pre          = 1, ...
                no_meas         = 1, ...
                no_back         = 1, ...
                t_sequence      = 55e-3 ... % t_meas included no matter skip_meas
            );
            defaults.PulseTrainMUMD.self = struct( ...
                trigger_state = 1, ...
                repeat = 100, ...
                loadZ = 50 ... % Ohm
            );
            defaults.PulseTrainSUSD.self = struct( ...
                trigger_state = 1, ...
                repeat = 100, ...
                loadZ = 50 ... % Ohm
            );
        end
    end
    
    methods
        function obj = SampleTransient(b15, scope, overrides, pathArray, logger)
            % CONSTRUCTOR: Handles Configuration Phase.
            % The logic runs once when the object is created.
            obj@TestModes.BaseMode(b15, scope, overrides, pathArray, logger);

            % Calculate some parameters
            P = obj.getParam();

            P.set( ...
                horizontal_scale = P.horizontal_window / 10, ... % Seconds per division
                record_length = P.horizontal_window * P.sample_rate, ...
                IOffset = -P.conductance * P.VRead ... % A
            );
            if abs(P.IOffset) >= 1e-4
                error('VoltageServo:ParameterError', 'Too large VRead -> offset current out of range.');
            end


            % Pulse generator instance
            testName = ['TestModes.', P.pulseGeneratorMode];
            obj.PulseGenerator = feval(testName, b15, scope, obj.Params, ...
                obj.getFullPath(), obj.Logger);
        end

        function update_parameter(obj, varargin)
            % OVERRIDE UPDATE_PARAMETER: Only push to Logger history if values CHANGE.
            update_parameter@TestModes.BaseMode(obj, varargin{:});
            P = obj.getParam();
            
            P.set( ...
                horizontal_scale = P.horizontal_window / 10, ... % Seconds per division
                record_length = P.horizontal_window * P.sample_rate, ...
                IOffset = -P.conductance * P.VRead ... % A
            );

            if abs(P.IOffset) >= 1e-4
                error('VoltageServo:ParameterError', 'Too large VRead -> offset current out of range.');
            end
        end
    end
    
    methods (Access = protected)
        function runExp(obj)
            % RUN Execution loop
            [P,G] = obj.getParam();
            if isa(obj.PulseGenerator,'TestModes.PulseTrainDescVBlock')
                obj.runBlockExp();
                return;
            end
            if ~P.skip_init_shutdown
                % Initialize SMU
                if strcmpi(P.mode, 'source')
                    obj.B1500.initialize_SMU([G.D, G.Offset_channel], P.toStruct());
                    source_params = struct();
                    source_params(1).type = 'V';
                    source_params(1).channel = G.D;
                    source_params(1).range = P.VRange;
                    source_params(1).value = P.VRead;
                    source_params(1).comp = 0.1;
                    source_params(2).type = 'I';
                    source_params(2).channel = G.Offset_channel;
                    source_params(2).range = P.IRange;
                    source_params(2).value = P.IOffset;
                    source_params(2).comp = P.VComp;
                    obj.B1500.smooth_force(100, source_params);
                else
                    obj.B1500.initialize_SMU(G.D, P.toStruct());
                    source_params = struct();
                    source_params(1).type = 'V';
                    source_params(1).channel = G.D;
                    source_params(1).range = P.VRange;
                    source_params(1).value = P.VZero;
                    source_params(1).comp = 0.1;
                    obj.B1500.smooth_force(1, source_params);
                end
                pause(1);
            end

            % MSO44 settings
            validateattributes(P.min_vertical_scale,{'numeric'},{'scalar','real','finite','positive'});
            P.vertical_scale=obj.Scope.setVertical(P.chIdx,max(P.vertical_scale,P.min_vertical_scale));
            assert(P.vertical_scale>=P.min_vertical_scale,'SampleTransient:VerticalRange', ...
                'Actual vertical scale is below min_vertical_scale.');
            horizontalParams = obj.Scope.setHorizontal(P.horizontal_scale, ...
                P.sample_rate, P.horizontal_position, P.horizontal_delay);
            P.horizontal_window = horizontalParams.scale * 10;% Seconds
            P.sample_rate = horizontalParams.sample_rate; % MS/s
            P.record_length =  horizontalParams.record_length;
            obj.Scope.setTriggerEdge();
            if P.FastFrame_count > 1
                obj.Scope.setupHighResFastFrame(P.FastFrame_count);
            else
                obj.Scope.setAcquisitionMode();
                obj.Scope.configFastFrame(false);
            end

            % Start Measurement
            obj.Scope.start();
            obj.PulseGenerator.run();
            obj.Scope.waitForUnloading();
            % obj.Scope.waitForTrigger();
            obj.Scope.stop();
            
            % Get waveforms
            if P.all_frames
                obj.Results.copyFrom(obj.Scope.getWaveform(P.chIdx, ...
                    0:P.FastFrame_count));
            else
                obj.Results.copyFrom(obj.Scope.getWaveform(P.chIdx, 0));
            end
            
            if strcmpi(P.mode, 'source')
                mode_offset = P.IOffset;
            else
                mode_offset = 0;
            end

            obj.Results.set( ...
                currentMatrix = obj.Results.voltageMatrix / G.TIA_gain - mode_offset, ...
                currentIncr = obj.Results.yIncr / G.TIA_gain ...
            );
            obj.Results.remove('voltageMatrix');

            obj.updateMonitor();
            obj.saveMonitor();

            if ~P.skip_init_shutdown
                if strcmpi(P.mode, 'source')
                    obj.B1500.smooth_zero(100, [G.Offset_channel, G.D]);
                else
                    obj.B1500.smooth_zero(1, G.D);
                end
                obj.B1500.shutdown(true);
            end

        end
    end
    
    methods (Access = private)
        function runBlockExp(obj)
            % Negotiate actual instrument timebase BEFORE emitting any formal pulse.
            [P,G]=obj.getParam(); BP=obj.PulseGenerator.getParam();
            assert(~BP.skip_meas && BP.trigger_state==1 && BP.repeat==P.FastFrame_count, ...
                'SampleTransient:BlockConfig','Block repeat must match real frame count.');
            requestedWidth=BP.meas_t_pulse;
            rate=max(P.sample_rate,1.5625);
            validateattributes(P.min_baseline_points,{'numeric'},{'scalar','integer','positive','finite'});
            validateattributes(P.baseline_guard,{'numeric'},{'scalar','real','finite','nonnegative'});
            endWait=BP.base_time;
            if BP.back_enabled && ~P.response_only
                endWait=max(endWait,2*P.baseline_guard+(P.min_baseline_points+2)/rate);
                obj.PulseGenerator.update_parameter(end_base_time=endWait);
            end
            requestedTiming=obj.PulseGenerator.CachedALWG.Timing;
            desiredStart=requestedTiming.capture_start;
            desiredEnd=requestedTiming.capture_end;
            requiredPrerise=0;
            if P.response_only
                desiredEnd=requestedTiming.meas_start+requestedWidth;
                validateattributes(P.response_prerise_points,{'numeric'},{'scalar','integer','positive'});
                lead=min(BP.base_time/2,(P.response_prerise_points+1)/rate);
                desiredStart=requestedTiming.meas_start-lead;
                requiredPrerise=max(1,min(P.response_prerise_points,ceil(lead*rate-1e-9)-1));
            end
            requestedStart=desiredStart;
            duration=desiredEnd-desiredStart;
            obj.checkBlockBudget(duration,rate,P.FastFrame_count,P);
            cleanup=onCleanup(@()obj.stopBlockCapture());
            obj.Scope.stop();
            obj.Scope.configFastFrame(false);
            validateattributes(P.min_vertical_scale,{'numeric'},{'scalar','real','finite','positive'});
            minimumScale=max(P.vertical_scale,P.min_vertical_scale);
            hasReference=isfinite(P.vertical_reference_peak)&&isfinite(P.vertical_reference_window);
            if hasReference
                validateattributes(P.vertical_reference_peak,{'numeric'},{'scalar','real','finite','nonnegative'});
                validateattributes(P.vertical_reference_window,{'numeric'},{'scalar','real','finite','positive'});
                referenceScale=P.vertical_reference_peak/2;
                if ~P.response_only
                    referenceScale=referenceScale*requestedWidth/P.vertical_reference_window;
                end
                minimumScale=max(minimumScale,referenceScale);
            end
            [P.vertical_scale,scaleCommand]=obj.setBlockVertical(minimumScale);
            % Enable the final acquisition/frame layout BEFORE negotiating
            % the horizontal record, so memory partitioning is in read-back.
            if P.FastFrame_count>1
                obj.Scope.setupHighResFastFrame(P.FastFrame_count);
                obj.Scope.configFastFrame(true,P.FastFrame_count,false);
            else
                obj.Scope.setAcquisitionMode();
            end
            for attempt=1:6
                H=obj.Scope.setHorizontal(duration/10,rate,0,desiredStart,~P.response_only);
                actualStart=desiredStart;
                if isfield(H,'capture_start'), actualStart=H.capture_start; end
                actualDuration=H.record_length/H.sample_rate;
                obj.checkBlockBudget(actualDuration,H.sample_rate,P.FastFrame_count,P);
                if P.response_only
                    assert(abs(actualStart-desiredStart)<=1.01/H.sample_rate && ...
                        abs(actualStart+actualDuration-desiredEnd)<=1.01/H.sample_rate, ...
                        'SampleTransient:ResponseReadback', ...
                        'Scope read-back does not match the requested response interval. No pulses emitted.');
                    assert(actualStart+(requiredPrerise-1)/H.sample_rate < ...
                        requestedTiming.meas_start,'SampleTransient:PreriseReadback', ...
                        'Scope cannot provide the requested pre-rise samples. No pulses emitted.');
                    break;
                end
                tailExtended=false;
                if BP.back_enabled
                    % Read-back rate, not the requested rate, determines tail dwell.
                    endWait=max(endWait,2*P.baseline_guard+(P.min_baseline_points+2)/H.sample_rate);
                    obj.PulseGenerator.update_parameter(end_base_time=endWait);
                    requestedTiming=obj.PulseGenerator.CachedALWG.Timing;
                    tailExtended=requestedTiming.capture_end>desiredEnd+1e-8;
                    desiredEnd=requestedTiming.capture_end;
                end
                if actualStart<=requestedTiming.capture_start+1/H.sample_rate && ...
                        actualStart+actualDuration>=desiredEnd
                    break;
                end
                if actualStart>requestedTiming.capture_start
                    desiredStart=desiredStart-(actualStart-requestedTiming.capture_start)-2/H.sample_rate;
                end
                if tailExtended
                    duration=max(duration,desiredEnd-desiredStart+4/H.sample_rate);
                else
                    next=Drivers.MSO44_Controller.roundHorizontalScale(duration/10*(1+1e-9))*10;
                    duration=max(next,desiredEnd-desiredStart+4/H.sample_rate);
                end
            end
            if ~P.response_only
                assert(actualStart<=requestedTiming.capture_start+1/H.sample_rate && ...
                    actualStart+actualDuration>=desiredEnd, ...
                    'SampleTransient:Readback','Unable to obtain requested scope coverage after rounding.');
                extra=actualStart+actualDuration-requestedTiming.capture_end;
                extension=max(0,extra);
                if P.fixed_meas_width
                    assert(BP.back_enabled,'SampleTransient:FixedDiagnosticWidth', ...
                        'Fixed-width diagnostic acquisition requires back-enabled Base padding.');
                    extension=0;
                end
                obj.PulseGenerator.update_parameter(meas_t_pulse=requestedWidth+extension, ...
                    capture_margin=max(10e-6,4/H.sample_rate)+max(0,extra-extension));
            end
            T=obj.PulseGenerator.CachedALWG.Timing;
            validateattributes(P.rearm_extra_time,{'numeric'},{'scalar','real','finite','nonnegative'});
            try
                setup=obj.Scope.prepareBlockAcquisition(P.FastFrame_count);
            catch ME
                obj.Results.set(actualScope=H,acquisitionSetup=obj.Scope.LastAcquisitionSetup);
                rethrow(ME);
            end
            obj.Results.set(acquisitionSetup=setup);
            validateattributes(P.rearm_record_fraction,{'numeric'},{'scalar','real','finite','>=',.5});
            ratio=1+P.rearm_record_fraction;
            prefill=P.rearm_record_fraction*actualDuration;
            if isfield(H,'position'), prefill=max(prefill,H.position/100*actualDuration); end
            slack=P.rearm_extra_time+4/H.sample_rate;
            if P.FastFrame_count>1
                requiredEnd=actualStart+actualDuration+prefill+setup.holdoffTime+slack;
                missing=max(0,requiredEnd-T.sequence_time);
                if missing>0
                    % Extend only uncaptured V_base padding, never meas/back.
                    BP=obj.PulseGenerator.getParam();
                    margin=BP.capture_margin+ceil(missing/1e-8)*1e-8;
                    obj.PulseGenerator.update_parameter(capture_margin=margin);
                    T=obj.PulseGenerator.CachedALWG.Timing;
                end
                assert(T.sequence_time>=requiredEnd-1e-8,'SampleTransient:TriggerSpacing', ...
                    'Sequence does not leave the required FastFrame rearm interval.');
            end
            safety=struct(requiredRatio=ratio,enforced=P.FastFrame_count>1, ...
                recordDuration=actualDuration,captureStart=actualStart, ...
                recordEnd=actualStart+actualDuration,sequencePeriod=T.sequence_time, ...
                rearmGap=T.sequence_time-actualStart-actualDuration, ...
                minimumRearmGap=(ratio-1)*actualDuration,transferSlack=4/H.sample_rate, ...
                prefillTime=prefill,holdoffTime=setup.holdoffTime,rearmExtraTime=P.rearm_extra_time, ...
                reservedSlack=slack,requiredRearmGap=prefill+setup.holdoffTime+slack);
            if hasReference && ~P.response_only
                minimumScale=max(minimumScale,P.vertical_reference_peak*T.meas_t_pulse/P.vertical_reference_window/2);
                if P.vertical_scale<minimumScale
                    [P.vertical_scale,scaleCommand]=obj.setBlockVertical(minimumScale);
                end
            end
            vertical=struct(strategy='initial',minimumAllowedScale=P.min_vertical_scale, ...
                referencePeak=P.vertical_reference_peak, ...
                referenceWindow=P.vertical_reference_window,requestedWindow=requestedWidth, ...
                effectiveWindow=T.meas_t_pulse,minimumScale=minimumScale, ...
                roundedMinimum=TestModes.SampleTransient.roundVerticalScale(minimumScale), ...
                commandedScale=scaleCommand,actualScale=P.vertical_scale,usableHalfDivisions=2);
            if hasReference, vertical.strategy='previous_window_extrema'; end
            capturedUntil=actualStart+actualDuration;
            if P.response_only && P.FastFrame_count==1
                % The acquisition interval includes one interval past its last sample.
                capturedUntil=capturedUntil-1/H.sample_rate;
            end
            assert(capturedUntil<=T.sequence_time && actualStart>0, ...
                'SampleTransient:Readback','Scope record crosses the hardware shot boundary.');
            P.set(horizontal_scale=H.scale,horizontal_window=actualDuration, ...
                sample_rate=H.sample_rate,record_length=H.record_length, ...
                horizontal_delay=actualStart);
            obj.Results.set(requestedScope=struct(meas_t_pulse=requestedWidth, ...
                sample_rate=rate,record_duration=desiredEnd-requestedStart, ...
                capture_start=requestedStart,response_only=P.response_only, ...
                pre_rise_points=requiredPrerise, ...
                end_base_time=T.end_base_time),actualScope=H, ...
                waveformTiming=T,effective_window=T.meas_t_pulse, ...
                voltageCap=P.vertical_scale*5,frameIndices=1:P.FastFrame_count, ...
                verticalSelection=vertical,triggerSafety=safety);
            if ~P.skip_init_shutdown
                if strcmpi(P.mode,'source')
                    obj.B1500.initialize_SMU([G.D,G.Offset_channel],P.toStruct());
                    source(1)=struct(type='V',channel=G.D,range=P.VRange,value=P.VRead,comp=.1);
                    source(2)=struct(type='I',channel=G.Offset_channel,range=P.IRange,value=P.IOffset,comp=P.VComp);
                    obj.B1500.smooth_force(100,source);
                else
                    obj.B1500.initialize_SMU(G.D,P.toStruct());
                    source=struct(type='V',channel=G.D,range=P.VRange,value=P.VZero,comp=.1);
                    obj.B1500.smooth_force(1,source);
                end
            end
            fprintf(['MSO44 Block timing: capture [%.9g, %.9g] s from trigger; record=%.9g s; ' ...
                'period=%.9g s; gap=%.9g s (rearm enforced=%d, record-fraction guard=%.9g, extra=%.9g, holdoff=%.9g).\n'], ...
                actualStart,actualStart+actualDuration,actualDuration,T.sequence_time, ...
                safety.rearmGap,safety.enforced,safety.minimumRearmGap,slack,setup.holdoffTime);
            try
                obj.Results.set(acquisitionArm=obj.Scope.armBlockAcquisition());
            catch ME
                obj.Results.set(acquisitionArm=obj.Scope.LastAcquisitionArm, ...
                    acquisitionFailure=struct(identifier=ME.identifier,message=ME.message));
                rethrow(ME);
            end
            obj.PulseGenerator.run();
            if isfield(obj.PulseGenerator.CachedALWG,'gateSafety')
                obj.Results.set(gateSafety=obj.PulseGenerator.CachedALWG.gateSafety);
            end
            try
                wait=obj.Scope.waitForAcquisition(P.acquisition_timeout_margin,P.FastFrame_count);
                obj.Results.set(acquisitionWait=wait);
            catch ME
                obj.Results.set(acquisitionWait=obj.Scope.LastAcquisitionWait, ...
                    acquisitionFailure=struct(identifier=ME.identifier,message=ME.message));
                rethrow(ME);
            end
            obj.Scope.waitForUnloading(); obj.Scope.stop();
            try
                R=obj.Scope.getWaveform(P.chIdx,1:P.FastFrame_count);
            catch ME
                obj.Results.set(transferFailure=struct(identifier=ME.identifier,message=ME.message));
                if isprop(obj.Scope,'LastWaveformTransfer')
                    obj.Results.set(waveformTransfer=obj.Scope.LastWaveformTransfer);
                end
                rethrow(ME);
            end
            t=R.timeVector-T.meas_start;
            assert(size(R.voltageMatrix,1)==numel(t) && ...
                size(R.voltageMatrix,2)==P.FastFrame_count && numel(t)>1 && ...
                all(isfinite(t)) && all(diff(t)>0), ...
                'SampleTransient:Frames','Invalid real-frame array or time axis.');
            initial=[]; tail=[]; prerise=[]; keep=true(size(t));
            if P.response_only
                dt=median(diff(t));
                assert(abs(R.timeVector(1)-requestedStart)<=1.01*dt && ...
                    abs(t(end)+dt-requestedWidth)<=1.01*dt, ...
                    'SampleTransient:ResponseCoverage','Transferred data do not cover the requested response.');
                % Snap arithmetic round-off at both edges before cropping.
                edgeTolerance=8*eps(max(T.meas_start,requestedWidth));
                t(abs(t)<=edgeTolerance)=0;
                t(abs(t-requestedWidth)<=edgeTolerance)=requestedWidth;
                keep=t>=0 & t<requestedWidth;
                assert(nnz(keep)>=2,'SampleTransient:ResponseCoverage','Response has fewer than two samples.');
                prerise=find(t<0 & t>=T.baseline_interval(1),requiredPrerise,'last');
                assert(numel(prerise)==requiredPrerise,'SampleTransient:PreriseCoverage', ...
                    'Transferred response record lacks same-frame pre-rise samples.');
            else
                initial=TestModes.SampleTransient.initialSampleIndices(t,T,P.min_baseline_points,P.baseline_estimator);
                tail=find(t>=T.tail_interval(1)+P.baseline_guard & ...
                    t<=T.tail_interval(2)-P.baseline_guard);
                if BP.back_enabled
                    assert(numel(tail)>=P.min_baseline_points,'SampleTransient:EndPoints', ...
                        'Transferred post-back base interval has fewer than %d samples.',P.min_baseline_points);
                end
                assert(max(t)>=T.capture_end-T.meas_start-2/H.sample_rate, ...
                    'SampleTransient:Coverage','Transferred waveform lacks response/end coverage.');
            end
            offset=0; if strcmpi(P.mode,'source'), offset=P.IOffset; end
            assert(numel(t)<=P.max_record_length && numel(t)*P.FastFrame_count<=P.max_total_points && ...
                R.timeVector(end)<=T.sequence_time+1/H.sample_rate, ...
                'SampleTransient:Coverage','Transferred record exceeds memory or hardware shot coverage.');
            actual=H; actual.settings_readback=H; actual.record_length=numel(t);
            actual.sample_interval=median(diff(t));
            actual.sample_rate=1/actual.sample_interval;
            actual.record_duration=numel(t)*actual.sample_interval;
            actual.capture_start=R.timeVector(1);
            actual.time_start=R.timeVector(1); actual.time_end=R.timeVector(end);
            actual.vertical_scale=P.vertical_scale;
            alignment=struct(reference='programmed_meas_rise',triggerToMeas=T.meas_start, ...
                requestedCaptureStart=requestedStart, ...
                negotiatedCaptureStart=actualStart,actualCaptureStart=R.timeVector(1), ...
                captureStartOffset=t(1),horizontalStartError=R.timeVector(1)-requestedStart);
            actual.capture_start_offset=t(1);
            safety.actualRecordDuration=actual.record_duration;
            safety.actualRecordEnd=R.timeVector(1)+actual.record_duration;
            safety.actualRearmGap=T.sequence_time-safety.actualRecordEnd;
            if P.FastFrame_count>1
                actualPrefill=P.rearm_record_fraction*actual.record_duration;
                if isfield(H,'position'), actualPrefill=max(actualPrefill,H.position/100*actual.record_duration); end
                assert(safety.actualRearmGap>=actualPrefill+setup.holdoffTime+P.rearm_extra_time-1e-8, ...
                    'SampleTransient:TriggerSpacing', ...
                    'Transferred record exceeds the reserved FastFrame rearm interval.');
            end
            if isfield(R,'waveformPreamble'), actual.waveformPreamble=R.waveformPreamble; end
            if isfield(R,'waveformTransfer'), actual.waveformTransfer=R.waveformTransfer; end
            actual.retained_record_length=nnz(keep);
            obj.Results.set(timeVector=t(keep),currentMatrix=R.voltageMatrix(keep,:)/G.TIA_gain-offset, ...
                currentIncr=R.yIncr/G.TIA_gain,actualScope=actual, ...
                baselinePointCount=numel(initial),baselineSampleIndices=initial, ...
                baselineEstimator=P.baseline_estimator, ...
                endSampleIndices=tail,timeAlignment=alignment,triggerSafety=safety);
            if P.response_only
                obj.Results.set(preRiseTimeVector=t(prerise), ...
                    preRiseCurrentMatrix=R.voltageMatrix(prerise,:)/G.TIA_gain-offset);
            end
            obj.updateMonitor(); obj.saveMonitor();
        end

        function [actual,command]=setBlockVertical(obj,minimum)
            % Generic read-back guard: the manual does not mandate a1-2-5 grid.
            command=TestModes.SampleTransient.roundVerticalScale(minimum);
            P=obj.getParam();
            for attempt=1:8
                actual=obj.Scope.setVertical(P.chIdx,command);
                validateattributes(actual,{'numeric'},{'scalar','real','finite','positive'});
                if actual>=minimum, return; end
                command=TestModes.SampleTransient.roundVerticalScale(command*2);
            end
            error('SampleTransient:VerticalRange', ...
                'Scope cannot provide required scale >= %.9g V/div (last read-back %.9g).',minimum,actual);
        end

        function checkBlockBudget(~,duration,rate,count,P)
            assert(isfinite(duration) && duration>0 && duration<=1e4 && ...
                duration*rate<=P.max_record_length && duration*rate*count<=P.max_total_points, ...
                'SampleTransient:Memory','Timebase or actual record/frame memory budget exceeded.');
        end

        function stopBlockCapture(obj)
            % Also runs on Ctrl+C/errors. Parent owns SMUs when skip=true.
            try
                obj.Scope.stop();
            catch
            end
            try
                obj.B1500.shutdown();
            catch
            end
            P=obj.getParam();
            if ~P.skip_init_shutdown
                [~,G]=obj.getParam();
                try
                    obj.B1500.smooth_zero(20,[G.Offset_channel G.D]);
                catch
                end
                try
                    obj.B1500.shutdown(true);
                catch
                end
            end
        end
    end

    methods (Static)
        function plotResults(ax, results)
            % 1. Extract Data
            t = results.timeVector;
            % Separate the first trace (Red) from the rest (Density Cloud)
            I_ref = results.currentMatrix(:, 1); 
            
            % If there are multiple frames, generate density map
            if size(results.currentMatrix, 2) > 1
                I_cloud = results.currentMatrix(:, 2:end);
                
                % 2. Configuration for Density Plot
                % Define resolution of the probability grid (Y-axis bins)
                % Higher number = finer resolution but heavier calculation
                numBinsY = 3000; 
                if length(t) < 6000
                    numBinsX = length(t);
                else
                    numBinsX = round(length(t) / (ceil(length(t) / 6000)));
                end
                
                % Determine dynamic range for the Y-axis (current)
                Imin = min(results.currentMatrix(:));
                Imax = max(results.currentMatrix(:));
                minI = Imin * 1.1 - Imax * 0.1;
                maxI = Imax * 1.1 - Imin * 0.1;
                [minI, maxI] = Utils.Visualization.getSmartBounds(minI, maxI);
                dI = ceil((maxI - minI) / numBinsY / results.currentIncr) * results.currentIncr;
                edgesY = minI:dI:maxI;
                dt = t(2) - t(1);
                edgesX = linspace(min(t)-dt/2, max(t)+dt/2, numBinsX + 1);

                % 3. Calculate 2D Histogram (Probability Density)
                % We flatten the time and current matrices to treat them as scattered points
                % Repmat time to match the size of I_cloud
                [T_grid, ~] = meshgrid(t, 1:size(I_cloud, 2));
                T_flat = T_grid'; % Transpose to match column-major order of I_cloud
                
                % Use histcounts2 to bin data into pixels
                % Input 1: Flattened Time, Input 2: Flattened current
                counts = histcounts2(T_flat(:), I_cloud(:), edgesX, edgesY);
                
                % 4. Create Custom Colormap (White -> Blue)
                % Background (0 hits) = White [1 1 1]
                % Max Density = Deep Blue [0 0 0.8]
                nColors = 256;
                cmap = zeros(nColors, 3);
                % Red channel: fades 1 -> 0
                cmap(:,1) = linspace(1, 0, nColors); 
                % Green channel: fades 1 -> 0
                cmap(:,2) = linspace(1, 0, nColors); 
                % Blue channel: stays high (or fades to dark blue)
                cmap(:,3) = linspace(1, 1, nColors); 
                
                % 5. Plot the Probability Density Image
                % Note: We use imagesc. X and Y inputs specify the centers/edges.
                % Transpose 'counts' because imagesc expects (Y, X)
                hold(ax, 'on');
                hImg = imagesc(ax, (edgesX(1:end-1) + edgesX(2:end)) / 2,...
                    edgesY, log(1+counts'));
                
                % Apply the custom colormap to current axes
                colormap(ax, cmap);
                alphaData = log(1+counts') ./ max(log(1+counts(:))) * 2;     
                set(hImg, 'AlphaData', alphaData);
                
                % Ensure the background (zero hits) is white/transparent logic
                % (The colormap handles this, lowest value maps to white)
                
                % Fix axis direction (imagesc flips Y by default)
                set(ax, 'YDir', 'normal');

            else
                hold(ax, 'on');
            end
        
            % 6. Plot the Reference Trace (Column 1)
            % Render this LAST so it appears on top of the density cloud
            % 'r' = Red, LineWidth 1.5 for visibility
            set(ax, 'Layer', 'top');
            plot(ax, t, I_ref, 'Color', [1 0 0], 'LineWidth', 3);
        
            % 7. Formatting
            xlabel(ax, 'Time [s]');
            ylabel(ax, 'current [A]');
            
            % Set limits to make it look clean
            [mint, maxt] = Utils.Visualization.getSmartBounds(min(t), max(t));
            xlim(ax, [mint, maxt]);
            % Slight margin on Y axis
            if size(results.currentMatrix, 2) > 1
                ylim(ax, [minI, maxI]);
            else
                ylim(ax, 'auto');
            end
        
            % Add a grid for readability
            % Make sure it is not covering
            grid(ax, 'on');
            box(ax, 'on');
            
            % Release hold
            hold(ax, 'off');
            
            % Optional: Add a colorbar to show scale of probability
            % colorbar(ax);
        end
    end
end
