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
                is_resetting false, max_steps 20.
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
      stopped acquisition/frame count before downloading. sequence.acquisitionWait,
      acquisitionSetup/acquisitionFailure and transferFailure retain diagnostics.
      Missing frames or transfer failures stop once; never re-fire automatically.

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
      predictedSequence       final BBZS prediction.

    PLOTS
      plotResults: dual-axis. Left red = voltage envelope + predicted,
                  right blue = -current_offset (μA). Per-iteration
                  segments concatenated.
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
            idx = 0;
            obj.Results.set( ...
                TIAGain = G.TIA_gain, ...
                sequence = struct() ...
            );
            while ~is_done
                idx = idx + 1;
                P.vertical_scale = obj.Scope.setVertical(P.chIdx,max(P.vertical_scale,P.min_vertical_scale));
                assert(P.vertical_scale>=P.min_vertical_scale,'FindSteadyState:VerticalRange', ...
                    'Actual vertical scale is below min_vertical_scale.');
                obj.B1500.write(sprintf('DI %g,%g,%g', G.Offset_channel, ...
                    P.IRange, P.IOffset));
                obj.Scope.start();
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
                P.IOffset = next_x / G.TIA_gain;
                y_span = max(y_boundary(:,2)) - min(y_boundary(:,1));
                y_max = max(abs(y_sequence)) + y_span;
                P.vertical_scale = max([1e-3,P.min_vertical_scale,y_max/2]);

                obj.updateMonitor();
            end
            
            obj.Results.set( ...
                currentOffset = target_x / G.TIA_gain, ...
                conductance = - target_x / (G.TIA_gain * P.VRead), ...
                voltageScale = P.vertical_scale, ...
                maxLength = max_valid_length, ...
                predictedSequence = predicted_y_seq ...
            );

            fprintf('Steady state found!\n');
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
            % plotResults visualizes the measurement and predicted sequences.
            % It handles both segmented sequences and single-point concatenation modes.
            
            % --- Step 1: Pre-check ---
            numSeq = length(results.sequence);
            if numSeq == 0
                return; % Guard against empty results
            end
            
            tiaGain = results.TIAGain;
            
            % Check if this is the special case where sequence length is 1
            isSinglePointMode = isscalar(results.sequence(1).voltageSequence);
            
            % Check if predicted sequence data exists
            hasPredicted = isfield(results, 'currentOffset') && ~isempty(results.currentOffset);
            
            % Define colors
            colorSeq = 'r';
            colorBound = [0.75, 0.0, 0.0]; % Dark Red
            colorCap = [1.0, 0.5, 0.5];    % Light Red
            colorOffset = 'b';
            
            % --- Step 2: Plot Left Axis (Voltage) ---
            yyaxis(ax, 'left');
            hold(ax, 'on');
            ax.YColor = 'r';
            
            startX = 0; % Global X-axis tracker
            
            if isSinglePointMode
                % Concatenate all single points into continuous arrays
                vOff = -[results.sequence.currentOffset] * tiaGain;
                totalSeq = [results.sequence.voltageSequence] + vOff;
                totalCapU = [results.sequence.voltageCap] + vOff;
                totalCapL = -[results.sequence.voltageCap] + vOff;
                totalBnd = vertcat(results.sequence.voltageBoundary).' + vOff;
                totalBndU = totalBnd(2, :);
                totalBndL = totalBnd(1, :);

                % Pre-calculate the global min and max of (voltageCap + offset)
                minCapTotal = min(totalCapL);
                maxCapTotal = max(totalCapU);
                
                xRange = startX : (startX + numSeq - 1);
                plot(ax, xRange, totalCapU, '-', 'Color', colorCap, 'LineWidth', 1);
                plot(ax, xRange, totalCapL, '-', 'Color', colorCap, 'LineWidth', 1);
                plot(ax, xRange, totalBndU, '-', 'Color', colorBound, 'LineWidth', 2);
                plot(ax, xRange, totalBndL, '-', 'Color', colorBound, 'LineWidth', 2);
                plot(ax, xRange, totalSeq, '-', 'Color', colorSeq, 'LineWidth', 3);
                
                startX = numSeq;
            else
                minCapTotal = inf;
                maxCapTotal = -inf;
                % Plot segment by segment (disconnected lines)
                for i = 1:numSeq
                    vOff = -results.sequence(i).currentOffset * tiaGain;
                    vCap = results.sequence(i).voltageCap;
                    len = length(results.sequence(i).voltageSequence);
                    xRange = startX : (startX + len - 1);

                    % Pre-calculate the global min and max of (voltageCap + offset)
                    minCapTotal = min(minCapTotal, -vCap + vOff);
                    maxCapTotal = max(maxCapTotal, vCap + vOff);
                    
                    % Ensure they are row vectors for consistent plotting
                    vSeq = results.sequence(i).voltageSequence(:)' + vOff;
                    capU = repmat(vCap + vOff, 1, len);
                    capL = repmat(-vCap + vOff, 1, len);
                    bndL = results.sequence(i).voltageBoundary(:,1) + vOff;
                    bndU = results.sequence(i).voltageBoundary(:,2) + vOff;
                    
                    plot(ax, xRange, capU, '-', 'Color', colorCap, 'LineWidth', 1);
                    plot(ax, xRange, capL, '-', 'Color', colorCap, 'LineWidth', 1);
                    plot(ax, xRange, bndU, '-', 'Color', colorBound, 'LineWidth', 2);
                    plot(ax, xRange, bndL, '-', 'Color', colorBound, 'LineWidth', 2);
                    plot(ax, xRange, vSeq, '-', 'Color', colorSeq, 'LineWidth', 3);
                    
                    startX = startX + len;
                end
            end
            
            % Plot Predicted Sequence (Left Axis)
            if hasPredicted
                vOffPred = -results.currentOffset * tiaGain;
                vCapPred = results.voltageScale * 5;
                lenPred = length(results.predictedSequence);
                xRangePred = startX : (startX + lenPred - 1);
                
                vSeqPred = results.predictedSequence(:)' + vOffPred;
                capUPred = repmat(vCapPred + vOffPred, 1, lenPred);
                capLPred = repmat(-vCapPred + vOffPred, 1, lenPred);

                % Include predicted cap in global min/max calculation if it exists
                minCapTotal = min(minCapTotal, -vCapPred + vOffPred);
                maxCapTotal = max(maxCapTotal, vCapPred + vOffPred);
                
                if lenPred == 1
                    % Plot as diamond markers for single-point prediction
                    plot(ax, xRangePred, capUPred, 'd', 'Color', colorCap,...
                        'MarkerSize', 8, 'MarkerFaceColor', colorCap);
                    plot(ax, xRangePred, capLPred, 'd', 'Color', colorCap,...
                        'MarkerSize', 8, 'MarkerFaceColor', colorCap);
                    plot(ax, xRangePred, vSeqPred, 'rd', 'MarkerSize', 8, ...
                        'MarkerFaceColor', colorSeq);
                else
                    % Plot as dashed lines for multi-point prediction (No boundaries)
                    plot(ax, xRangePred, capUPred, '--', 'Color', colorCap,...
                        'LineWidth', 1);
                    plot(ax, xRangePred, capLPred, '--', 'Color', colorCap,...
                        'LineWidth', 1);
                    plot(ax, xRangePred, vSeqPred, '--', 'Color', colorSeq,...
                        'LineWidth', 3);
                end
            end
            
            % Apply custom Y-limits for the Left Axis
            [minY, maxY] = Utils.Visualization.getSmartBounds(minCapTotal, maxCapTotal);
            ylim(ax, [minY, maxY]);
            ylabel(ax, 'Voltage output before offsetting [V]', 'Interpreter',...
                'latex', 'Color', 'r');
            
            
            % --- Step 3: Plot Right Axis (Current Offset) ---
            yyaxis(ax, 'right');
            ax.YColor = 'b';
            startX = 0; % Reset X-axis tracker
            
            if isSinglePointMode
                totalCurr = zeros(1, numSeq);
                for i = 1:numSeq
                    totalCurr(i) = results.sequence(i).currentOffset * 1e6;
                end
                xRange = startX : (startX + numSeq - 1);
                plot(ax, xRange, -totalCurr, '-', 'Color', colorOffset,...
                    'LineWidth', 3);
                startX = numSeq;
            else
                for i = 1:numSeq
                    len = length(results.sequence(i).voltageSequence);
                    xRange = startX : (startX + len - 1);
                    curr = repmat(results.sequence(i).currentOffset * 1e6, 1, len);
                    plot(ax, xRange, -curr, '-', 'Color', colorOffset, 'LineWidth', 3);
                    startX = startX + len;
                end
            end
            
            % Plot Predicted Current (Right Axis)
            if hasPredicted
                currPred = repmat(results.currentOffset * 1e6, 1, lenPred);
                xRangePred = startX : (startX + lenPred - 1);
                
                if lenPred == 1
                    plot(ax, xRangePred, -currPred, 'd', 'Color', colorOffset,...
                        'MarkerSize', 8, 'LineWidth', 3, 'MarkerFaceColor', colorOffset);
                else
                    plot(ax, xRangePred, -currPred, '--', 'Color', colorOffset,...
                        'LineWidth', 3);
                end
            end
            
            % Sync Right Y-limits directly based on the Left Y-limits
            yLimRight = [minY, maxY] / (1e-6 * tiaGain);
            ylim(ax, yLimRight);
            ylabel(ax, 'Inversed Offset current [$\mu$A]', 'Interpreter', 'latex', 'Color', 'b');
            
            % --- Formatting ---
            xlabel(ax, 'Number of sequence', 'Interpreter', 'latex');
            hold(ax, 'off');
        end
    end
end
