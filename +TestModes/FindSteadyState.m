classdef FindSteadyState < TestModes.BaseMode
    % Repeat the same pulse train until stable oscilloscope output
    %{
    PHYSICAL EXPERIMENT
      Closed-loop tuning of the OFFSET CURRENT injected on Offset_channel
      (which subtracts the DC component of the device current at the
      scope input). Each iteration:
        1. Set offset current via DI on Offset_channel.
        2. Fire the pulse train (default PulseTrainDescV with skip_meas
           = true).
        3. Capture FastFrame waveforms on chIdx; reduce to y_sequence
           and envelope.
        4. BBZS (MPC) updates IOffset; auto-rescales scope vertical_scale
           if y_sequence approaches the cap.
      Converges to the IOffset that nulls the residual scope signal,
      revealing the device's true conductance:
        conductance = -IOffset / VRead.

    INPUTS (.self)
      pulseGeneratorMode 'PulseTrainDescV'
      Hardware: ADCIntMode/ADCFactor/IRange/VRange/VComp/VRead   B1500 setup.
      Scope:    chIdx, vertical_scale 0.1, horizontal_window/position,
                sample_rate 1e6, FastFrame_count 300, all_frames.
      Servo:    target_length 300, error_threshold 2e-3 (V),
                conductance_start_point 2500e-6 (S),
                is_resetting false, max_steps 20, min_steps 4, stable_batches 1.
      Acceptance requires stable_batches consecutive natural BBZS convergence
      checks at/after min_steps with finite, unclipped raw envelopes;
      reaching max_steps is NOT convergence.
      Consecutive checks hold the naturally converged offset; a failed check
      resets the streak and resumes feedback. Total iterations stay bounded.
      conductance_ref NaN (S): optional SetConductance preconditioning
      before EVERY run. Actual final steady conductance may differ from ref.
      .SetConductance.* configures coarse tolerance, pulses and readout.
      Frame envelopes are [M x 2] min/max. min_vertical_scale=1mV/div is
      the standalone floor; RetentionAdaptive passes its shared20mV/div default.
      Initial and automatic requests are bounded; read-back below the configured
      floor stops before pulses. BBZS feedback/control equations are unchanged.
      .global S/D/Offset_channel/TIA_gain
      .PulseTrainDescV.self          pass-through.
      Block ALWG only: acquisition_timeout_margin=30s after pulse completion.
      Reset/read back AUX holdoff and frame capacity before pulses; verify actual
      READY trigger acceptance before pulses, then stopped acquisition/frame
      count before downloading. acquisitionArm retains the pretrigger wait. sequence.acquisitionWait,
      acquisitionSetup/acquisitionFailure and transferFailure retain diagnostics.
      Missing frames or transfer failures stop once; never re-fire automatically.
      FindSteadyStateCheckpoint stores the latest active block run in the MAT
      file. The regular Results tree retains completed runs and fit evidence.

    OUTPUT TREE
      TIAGain                 V/A.
      sequence(idx)           per-iteration record:
        .voltageSequence      [M x 1] mean voltage per frame.
        .voltageBoundary      [M x 2] min/max envelope.
        .currentOffset        IOffset used (A).
        .voltageCap           vertical_scale*5 (V).
      currentOffset           converged offset (A).
      conductance             -currentOffset / VRead (S).
      voltageScale            final vertical_scale (V/div).
      maxLength               BBZS extrapolated stable run length.
      converged / stableBatchCount / terminationReason distinguish acceptance
      from iteration exhaustion; sequence.convergence saves each BBZS decision.
      sequence.waveformTransfer/waveformPreamble retain successful transfer
      metadata and any identity-verified stored-download recovery.
      predictedSequence       final BBZS prediction.

    PLOTS
      plotResults: actual residual scope voltage (mV), raw-envelope summary and
      +/-error threshold on the left; offset conductance estimate (uS) on
      the independent right axis. Counts/status remain visible. Older records
      without VRead show cancellation current (uA) on the right.
    %}

    properties
        PulseGenerator
        BBZS
        ConductanceSetter
    end

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                pulseGeneratorMode = 'PulseTrainDescV', ...
                ADCIntMode = 2, ...    % 0 - Auto 1 - Manual 2 - PLC
                ADCFactor = 3, ...     % 3 - 0.05 s for PLC
                IRange = 16, ...       % 16 - Current measurement range 100uA
                VRange = 5, ...        % 5 - Voltage measurement range 500mV
                VComp = 20, ...        % V
                VRead = 0.02, ...      % V
                chIdx = 1, ...         % oscilloscope channel number
                vertical_scale = 0.1, ... % Volts per division
                min_vertical_scale = 1e-3, ... % V/div; parent may impose a larger noise floor
                horizontal_window = 400e-6, ... % Seconds
                horizontal_position = 92, ... % 0 to 95
                sample_rate = 1e6, ... % MS/s
                FastFrame_count = 300, ...
                target_length = 300, ...
                all_frames = true, ... 
                conductance_start_point = 2500e-6, ...
                conductance_ref = NaN, ... % S
                error_threshold = 2e-3, ... % V
                is_resetting = false, ... % if resetting BBZS every run
                max_steps = 20, ... number of steps allowed maximum
                min_steps = 4, ... minimum observed batches before acceptance
                stable_batches = 1, ... consecutive naturally converged batches
                acquisition_timeout_margin = 30 ... s, after block SPGU completion
            );
            defaults.global = struct( ...
                S = 6, ...
                D = 7, ...
                Offset_channel = 8, ...
                TIA_gain = 1e4 ...
            );
            defaults.SetConductance.self = struct(setTolerance=0.2);
            defaults.PulseTrainDescV.self = struct( ...
                trigger_state = 1, ...
                repeat = 300, ...
                loadZ = 1e6, ... % Ohm
                skip_meas = true ...
            );
        end
    end
    
    methods
        function obj = FindSteadyState(b15, scope, overrides, pathArray, logger)
            % CONSTRUCTOR: Handles Configuration Phase.
            % The logic runs once when the object is created.
            obj@TestModes.BaseMode(b15, scope, overrides, pathArray, logger);

            % Pulse generator instance
            P = obj.getParam();
            testName = ['TestModes.', P.pulseGeneratorMode];
            obj.PulseGenerator = feval(testName, b15, scope, obj.Params, ...
                obj.getFullPath(), obj.Logger);
        end
    end
    
    methods (Access = protected)
        function runExp(obj)
            % RUN Execution loop
            [P, G] = obj.getParam();
            validateattributes(P.min_vertical_scale,{'numeric'},{'scalar','real','finite','positive'});
            validateattributes(P.min_steps,{'numeric'},{'scalar','integer','positive','<=',P.max_steps});
            validateattributes(P.stable_batches,{'numeric'},{'scalar','integer','positive','<=',P.max_steps});
            blockMode=isa(obj.PulseGenerator,'TestModes.PulseTrainDescVBlock');
            if blockMode
                BP=obj.PulseGenerator.getParam();
                assert(BP.skip_meas && BP.repeat==P.FastFrame_count, ...
                    'FindSteadyState:BlockConfig','Conditioning repeats must match requested real frames.');
                validateattributes(P.acquisition_timeout_margin,{'numeric'}, ...
                    {'scalar','real','finite','positive'});
            end
            P.vertical_scale=max(P.vertical_scale,P.min_vertical_scale);
            if ~isnan(P.conductance_ref)
                validateattributes(P.conductance_ref, {'numeric'}, ...
                    {'scalar','real','finite','positive'});
                if isempty(obj.ConductanceSetter)
                    obj.ConductanceSetter = TestModes.SetConductance( ...
                        obj.B1500, obj.Scope, obj.Params, obj.getFullPath(), obj.Logger);
                end
                obj.ConductanceSetter.update_parameter(setTarget=P.conductance_ref);
                obj.ConductanceSetter.run();
                P.set(conductance_start_point=obj.ConductanceSetter.Results.finalG);
                obj.Results.set(conductanceRef=P.conductance_ref, ...
                    conductanceAfterSet=obj.ConductanceSetter.Results.finalG);
                obj.initialize_BBZS();
            elseif P.is_resetting || isempty(obj.BBZS)
                obj.initialize_BBZS();
            else
                obj.BBZS.refresh_step_limit();
            end

            % Initialize SMU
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
            obj.B1500.smooth_force(20, source_params);

            % MSO44 settings
            horizontalParams = obj.Scope.setHorizontal(P.horizontal_scale, ...
                P.sample_rate,P.horizontal_position);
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
            if blockMode
                try
                    setup=obj.Scope.prepareBlockAcquisition(P.FastFrame_count);
                    obj.Results.set(acquisitionSetup=setup);
                catch ME
                    obj.Results.set(acquisitionSetup=obj.Scope.LastAcquisitionSetup);
                    rethrow(ME);
                end
            end

            % Start Measurement
            is_done = false;
            idx = 0; stableCount=0; converged=false;
            obj.Results.set( ...
                TIAGain = G.TIA_gain,VRead=P.VRead,errorThreshold=P.error_threshold, ...
                targetLength=P.target_length,requiredStableBatches=P.stable_batches, ...
                minimumSteps=P.min_steps, ...
                sequence = struct() ...
            );
            while ~is_done
                Utils.measurementCheckpoint();
                idx = idx + 1;
                P.vertical_scale = obj.Scope.setVertical(P.chIdx,max(P.vertical_scale,P.min_vertical_scale));
                assert(P.vertical_scale>=P.min_vertical_scale,'FindSteadyState:VerticalRange', ...
                    'Actual vertical scale is below min_vertical_scale.');
                obj.B1500.write(sprintf('DI %g,%g,%g', G.Offset_channel, ...
                    P.IRange, P.IOffset));
                if blockMode
                    try
                        obj.Results.sequence(idx).acquisitionArm=obj.Scope.armBlockAcquisition();
                    catch ME
                        obj.Results.set(acquisitionArm=obj.Scope.LastAcquisitionArm, ...
                            acquisitionFailure=struct(identifier=ME.identifier,message=ME.message));
                        rethrow(ME);
                    end
                else
                    obj.Scope.start();
                end
                fprintf('Sending pulses under offset current = %E A\n', P.IOffset);
                obj.PulseGenerator.run();
                if blockMode
                    try
                        wait=obj.Scope.waitForAcquisition(P.acquisition_timeout_margin,P.FastFrame_count);
                        obj.Results.sequence(idx).acquisitionWait=wait;
                        fprintf('Steady-state capture verified: %d/%d frames, stopped.\n', ...
                            wait.actualFrames,P.FastFrame_count);
                    catch ME
                        obj.Results.set(acquisitionWait=obj.Scope.LastAcquisitionWait, ...
                            acquisitionFailure=struct(identifier=ME.identifier,message=ME.message));
                        rethrow(ME);
                    end
                else
                    obj.Scope.waitForUnloading();
                end
                % obj.Scope.waitForTrigger();
                obj.Scope.stop();
                
                % Get waveforms
                try
                    if P.all_frames
                        waveforms = obj.Scope.getWaveform(P.chIdx, ...
                            1:P.FastFrame_count);
                        y_sequence = mean(waveforms.voltageMatrix, 1)';
                        y_boundary = [min(waveforms.voltageMatrix, [], 1); ...
                            max(waveforms.voltageMatrix, [], 1)]';
                    else
                        waveforms = obj.Scope.getWaveform(P.chIdx, ...
                            P.FastFrame_count);
                        y_sequence = mean(waveforms.voltageMatrix);
                        y_boundary = [min(waveforms.voltageMatrix), ...
                            max(waveforms.voltageMatrix)];
                    end
                catch ME
                    obj.Results.set(transferFailure=struct(identifier=ME.identifier,message=ME.message));
                    if isprop(obj.Scope,'LastWaveformTransfer')
                        obj.Results.set(waveformTransfer=obj.Scope.LastWaveformTransfer);
                    end
                    rethrow(ME);
                end
                if isfield(waveforms,'waveformTransfer')
                    obj.Results.sequence(idx).waveformTransfer=waveforms.waveformTransfer;
                end
                if isfield(waveforms,'waveformPreamble')
                    obj.Results.sequence(idx).waveformPreamble=waveforms.waveformPreamble;
                end
                if blockMode && isfield(obj.PulseGenerator.CachedALWG,'gateSafety')
                    obj.Results.sequence(idx).gateSafety=obj.PulseGenerator.CachedALWG.gateSafety;
                end

                obj.Results.sequence(idx).voltageSequence = y_sequence;
                obj.Results.sequence(idx).voltageBoundary = y_boundary;
                obj.Results.sequence(idx).currentOffset = P.IOffset;

                y_limit = P.vertical_scale * 5;
                obj.Results.sequence(idx).voltageCap = y_limit;

                [next_x, is_done, target_x, predicted_y_seq, ...
                    max_valid_length] = obj.BBZS.step(y_sequence, y_limit);
                status=obj.BBZS.LastStep;
                clipped=any(~isfinite(y_boundary),'all') || any(abs(y_boundary)>=.98*y_limit,'all');
                obj.Results.sequence(idx).scopeClipped=clipped;
                if status.converged && ~clipped && idx>=P.min_steps, stableCount=stableCount+1;
                else, stableCount=0; end
                converged=stableCount>=P.stable_batches;
                is_done=converged || idx>=P.max_steps;
                % Natural BBZS convergence holds the offset while subsequent
                % batches independently verify stability; never reset the budget.
                if ~is_done, target_x=NaN; end
                obj.Results.sequence(idx).convergence=status;
                obj.Results.sequence(idx).stableBatchCount=stableCount;
                fprintf('Steady verification %d/%d: length=%g, stable=%d/%d, residual=%g V.\n', ...
                    idx,P.max_steps,max_valid_length,stableCount,P.stable_batches,status.feature);
                P.IOffset = next_x / G.TIA_gain;
                y_span = max(y_boundary(:,2)) - min(y_boundary(:,1));
                y_max = max(abs(y_sequence)) + y_span;
                P.vertical_scale = max([1e-3,P.min_vertical_scale,y_max/2]);

                if blockMode
                    obj.Results.sequence(idx).waveform=waveforms;
                    obj.Results.set(converged=false,terminationReason='conditioning');
                    obj.saveData();
                    if ~isempty(obj.Logger)
                        % sync() flushes finished runs only. Save the active run
                        % separately so an abrupt process exit leaves its last batch.
                        pulse = obj.PulseGenerator.getParam();
                        checkpoint = struct(batch=idx,params=P.toStruct(), ...
                            pulse=pulse.toStruct(),results=obj.Results.toStruct());
                        obj.Logger.saveConfig('FindSteadyStateCheckpoint',checkpoint);
                    end
                end
                obj.updateMonitor();
                Utils.measurementCheckpoint();
            end
            
            obj.Results.set( ...
                currentOffset = target_x / G.TIA_gain, ...
                conductance = - target_x / (G.TIA_gain * P.VRead), ...
                voltageScale = P.vertical_scale, ...
                maxLength = max_valid_length, ...
                predictedSequence = predicted_y_seq, ...
                converged=converged,stableBatchCount=stableCount, ...
                terminationReason=string(status.reason) ...
            );

            if converged
                fprintf('Steady state verified.\n');
            else
                obj.Results.terminationReason='max_steps_unconverged';
                fprintf('Steady state NOT verified: iteration budget exhausted.\n');
            end
            fprintf('Steady state offset current = %E A\n', obj.Results.currentOffset);
            fprintf('Steady state conductance = %E S\n', obj.Results.conductance);
            if ~isnan(obj.Results.maxLength)
                fprintf('Steady state valid sequence length maximum = %d \n', floor(obj.Results.maxLength));
            end

            obj.updateMonitor();
            obj.saveMonitor();

            % Safely shutdown
            obj.B1500.smooth_zero(20, [G.Offset_channel, G.D]);
            obj.B1500.shutdown(true);
            
        end
    end

    methods
        function initialize_BBZS(obj)
            % Run BBZS initilization
            [P, G] = obj.getParam();
            P.set( ...
                horizontal_scale = P.horizontal_window / 10, ... % Seconds per division
                record_length = P.horizontal_window * P.sample_rate, ...
                IOffset = -P.conductance_start_point * P.VRead ... % A
            );
            
            % Black Box Zero Seeker instance
            if P.IOffset <= -1e-4
                while true
                    rangeFactor = 2 ^ ceil(log2(-P.IOffset / 1e-4));
                    P.VRead  =  P.VRead / rangeFactor; 
                    P.IOffset = -P.conductance_start_point * P.VRead; % Amperes
                    if P.IOffset > -1e-4
                        fprintf('Read voltage on drain too large! Set to %g V instead.\n',...
                            P.VRead);
                        break;
                    end
                end
            end

            if P.all_frames
                blockSize = 10;
            else
                blockSize = 1;
            end
            lowerBound = min(0, -P.conductance_start_point * P.VRead * G.TIA_gain * 10);
            upperBound = max(0, -P.conductance_start_point * P.VRead * G.TIA_gain * 10);
            obj.BBZS = Utils.BlackBoxZeroSeeker(P.IOffset * G.TIA_gain, lowerBound, ...
                upperBound, blockSize, P.error_threshold, [], P.max_steps, ...
                'MPC', [], 1, P.target_length);
        end
    end
    
    methods (Static)
        function plotResults(ax, results)
            if ~isfield(results,'sequence') || isempty(results.sequence) || ...
                    ~isfield(results.sequence,'voltageSequence'), return; end
            Q=results.sequence; color=[.8 .15 .1]; controlColor=[.05 .3 .75];
            yyaxis(ax,'left'); hold(ax,'on'); pos=0; lastResidual=NaN;
            meanHandle=[]; measured=[]; envelope=[NaN NaN];
            for k=1:numel(Q)
                y=Q(k).voltageSequence(:)*1e3;
                if isempty(y), continue; end
                x=pos+(1:numel(y)); boundary=Q(k).voltageBoundary*1e3;
                if size(boundary,1)==numel(y) && size(boundary,2)==2
                    envelope=[min(boundary(:)) max(boundary(:))];
                end
                h=plot(ax,x,y,'Color',color,'LineStyle','-','Marker','none','LineWidth',1.3,'DisplayName','Measured residual');
                if isempty(meanHandle), meanHandle=h; else, h.HandleVisibility='off'; end
                if k>1 && numel(Q)<=20, xline(ax,pos+.5,':','HandleVisibility','off'); end
                lastResidual=mean(y,'omitnan'); measured=[measured;y]; pos=pos+numel(y); %#ok<AGROW>
            end
            if isfield(results,'errorThreshold')
                yline(ax,results.errorThreshold*1e3,'--','Color',[.4 .4 .4],'HandleVisibility','off');
                yline(ax,-results.errorThreshold*1e3,'--','Color',[.4 .4 .4],'HandleVisibility','off');
            end
            yline(ax,0,':','HandleVisibility','off');
            if isfield(results,'errorThreshold'), measured=[measured;[-1;1]*results.errorThreshold*1e3]; end
            measured=measured(isfinite(measured));
            if ~isempty(measured)
                low=min(measured); high=max(measured); pad=max(.1,.08*(high-low));
                ylim(ax,[low-pad high+pad]);
            end
            ylabel(ax,'Residual scope voltage (mV)','Interpreter','none'); ax.YColor=color;
            yyaxis(ax,'right'); hold(ax,'on'); pos=0;
                if isfield(results,'VRead') && results.VRead~=0
                    values=-[Q.currentOffset]/results.VRead*1e6;
                    label='Offset estimate G (uS)';
                else
                    values=-[Q.currentOffset]*1e6; label='Offset cancellation (uA)';
                end
            for k=1:numel(Q)
                n=numel(Q(k).voltageSequence); if n==0, continue; end
                h=plot(ax,pos+(1:n),repmat(values(k),1,n),'Color',controlColor,'LineStyle','-','Marker','none','LineWidth',1.5);
                if k==1, h.DisplayName='Applied control'; else, h.HandleVisibility='off'; end
                pos=pos+n;
            end
            finiteValues=values(isfinite(values));
            if ~isempty(finiteValues)
                low=min(finiteValues); high=max(finiteValues);
                pad=max(.01,.05*max([abs(low),abs(high),high-low]));
                ylim(ax,[low-pad high+pad]);
            end
            ylabel(ax,label,'Interpreter','latex'); ax.YColor=controlColor;
            xlabel(ax,'Captured frame number (batch boundaries dotted)','Interpreter','none');
            if pos>1, xlim(ax,[1 pos]); end
            state='conditioning';
            if isfield(results,'maxLength') && ~isfield(results,'converged'), state='legacy result'; end
            if isfield(results,'converged')
                if results.converged, state='verified'; else, state='unconverged'; end
            end
            if isfield(results,'maxLength'), state=sprintf('%s | valid length %.0f frames',state,results.maxLength); end
            title(ax,sprintf('Steady state: %s | %d batches',state,numel(Q)),'Interpreter','none');
            subtitle(ax,sprintf('Last mean %.3f mV | raw envelope [%.1f, %.1f] mV | dashed: acceptance band', ...
                lastResidual,envelope),'Interpreter','none');
            grid(ax,'on'); legend(ax,'show','Location','best','Interpreter','none');
            hold(ax,'off'); yyaxis(ax,'left'); hold(ax,'off');
        end
    end
end
