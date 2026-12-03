classdef RetentionPulsePre < TestModes.BaseMode
    % Sweep over combinations of pulse voltage and base conductance in SampleRetention
    %{
    PHYSICAL EXPERIMENT
      Master experiment for "what if a single pre-pulse precedes the
      measurement?" Sweeps two axes:
        V_pre_list — amplitude of the optional pre-pulse (V).
        t_pre_list — wait time between pre-pulse and measurement (s).
      For each (V_pre, t_pre) cell:
        1. GateCheck verifies/refreshes VZero (drain bias).
        2. FindSteadyState (with BBZS) finds the offset current that
           keeps the device near a steady operating point.
        3. PulseParamServo (with BBZS) finds V_back so the post-pulse
           output is centered.
        4. SampleRetention runs the multi-decade retention measurement
           with the pre-pulse parameters baked in.
      Outer loop also re-runs GateCheck after each V_pre to catch drift.

    INPUTS (.self)
      V_pre_list  -2.5:0.5:2.5    pre-pulse amplitudes to sweep (V).
      t_pre_list  [1e-5..1e-2]    pre-pulse-to-measurement gaps (s).
      .global S, D, Offset_channel, TIA_gain
      .VirtualPulse.self          template that is `copyFrom`'d into
                                   every sub-mode's pulse-train params,
                                   keeping their settings consistent.
      .VirtualMeasure.self        same idea for VRead /
                                   pulseGeneratorMode.
      .SampleRetention.*          sub-mode (3-window retention).
      .FindSteadyState.*          sub-mode (BBZS for offset current).
      .PulseParamServo.*          sub-mode (BBZS for V_back).
      .GateCheck.*                sub-mode (gate leakage / VZero refresh).

    OUTPUT TREE
      V_pre_list / t_pre_list        sweep axes.
      V_pre / t_pre                  current sweep point (NaN before
                                      start, [] after end).
      All measurement data lives under nested sub-mode results in
      Logger.Results.<this>.<submode>.<...>.self.

    PLOTS
      plotResults draws a 2-D status grid (gray=pending, orange=active,
      green=done) so a glance at the live monitor tells you progress.
    %}

    properties
        RetentionInst   % SampleTransient sub-mode instance
        GateCheckInst
        OffsetInst
        ServoInst
    end

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();

            defaults.global = struct( ...
                S = 6, ...
                D = 7, ...
                Offset_channel = 8, ...
                TIA_gain = 1e4 ...
            );

            defaults.self = struct( ...
                V_pre_list = -2.5:0.5:2.5, ... % pulse voltage of previous pulse to sweep [V]
                t_pre_list = [1e-5, 1e-4, 1e-3, 1e-2] ... % pulse interval between previous pulse and measurement pulse
            );

            % Virtual classes for syncing parameters
            defaults.VirtualPulse.self = struct( ...
                desc_V_up_start = 3, ...  %V % Pulse voltages
                desc_V_dn_start = -3, ...
                desc_V_step     = 0.2, ...  %V % Pulse voltages
                desc_t_pulse    = 10e-6, ...
                desc_t_edge     = 10e-6, ...
                desc_t_period   = 100e-6, ...
                desc_t_delay    = 50e-6, ...
                V_rest          = NaN, ...
                V_meas          = 2.5, ...
                t_pulse         = 10e-6, ...
                t_edge          = 10e-6, ...
                t_meas          = 70e-3, ...
                t_aux           = 50e-6, ... 
                t_back          = 200e-6, ...
                meas_t_period   = 200e-6, ...
                back_t_period   = 100e-6, ...
                no_pre          = 1, ...
                no_meas         = 1, ...
                no_back         = 1, ...
                trigger_state   = 1, ...
                t_sequence      = 75e-3 ... % t_meas included no matter skip_meas
            );
            defaults.VirtualMeasure.self = struct( ...
                VRead       = 0.02, ...         % V, read voltage applied to D channel
                pulseGeneratorMode = 'PulseTrainDescV' ...
            );

            defaults.SampleRetention.self = struct( ...
                horizontal_windows = [4e-4, 4e-3, 4e-2], ... % Window sizes to sweep [s]
                repeat_counts = [4e3, 4e2, 4e1], ...
                target_record_length = 5000 ...
            );
            defaults.SampleRetention.SampleTransient.self = struct( ...
                vertical_scale = 0.01 ...       % V/div, applied uniformly to all windows
            );
            defaults.SampleRetention.SampleTransient.PulseTrainDescV.self = struct( ...
            );

            defaults.FindSteadyState.self = struct( ...
                vertical_scale = 0.1, ... % Volts per division
                horizontal_window = 400e-6, ... % Seconds
                horizontal_position = 92, ... % 0 to 95
                sample_rate = 1e6, ... % MS/s
                FastFrame_count = 1000, ...
                conductance_start_point = 13e-4, ... % S
                error_threshold = 1e-3, ... % V
                is_resetting = false, ...
                max_steps = 20 ... number of steps allowed maximum
            );
            defaults.FindSteadyState.PulseTrainDescV.self = struct( ...
                repeat = 1000 ...
            );

            defaults.PulseParamServo.self = struct( ...
                horizontal_window = 400e-6, ... % Seconds
                horizontal_position = 92, ... % 0 to 95
                sample_rate = 1e6, ... % MS/s
                FastFrame_count = 1000, ...
                error_threshold = 5e-3, ... % V
                lower_bound = -3.5, ...
                upper_bound = 3.5, ...
                is_resetting = false, ...
                start_point = -2.5, ...
                max_steps = 20 ... 
            );
            defaults.PulseParamServo.PulseTrainDescV.self = struct( ...
                repeat = 1000 ...
            );

            defaults.GateCheck.self = struct( ...
                V_start = -1, ... % V
                V_stop = 1, ...   % V
                V_step = 0.5, ...  % V
                leakage_limit = 1e-6 ... % leakage limit @1V that triggers error
            );
            defaults.GateCheck.IVSweep.self = struct( ...
                ADCFactor = 30, ...     % 3 - 0.05 s for PLC
                IRange = 9 ...       % 9 - Current measurement range 10pA
            );
            defaults.GateCheck.IVBinarySearch.self = struct( ...
                ADCFactor = 30, ...     % 3 - 0.05 s for PLC
                IRange = 12, ...       % 16 - Current measurement range 100uA
                V_start = -1e-3, ... % V
                V_stop = 1e-3, ...   % V
                I_limit = 1e-10 ...   % A
            );
            defaults.GateCheck.ReadOnce.self = struct( ...
                ADCFactor   = 50, ...    % integration time coefficient (PLC N)
                IRange      = 13, ...     % current range (0 = auto)
                sampleRate  = 1, ...     % s, sampling interval
                readSamples = 1 ...     % number of samples per read
            );
        end
    end

    methods
        function obj = RetentionPulsePre(b15, scope, overrides, pathArray, logger)
            obj@TestModes.BaseMode(b15, scope, overrides, pathArray, logger);

            % Sync parameters
            pulseParametersSource = obj.getParam({'VirtualPulse'});
            measParametersSource = obj.getParam({'VirtualMeasure'});

            pulseParametersTarget = {};
            pulseParametersTarget{1} = obj.getParam({'SampleRetention', ...
                'SampleTransient', measParametersSource.pulseGeneratorMode});
            pulseParametersTarget{2} = obj.getParam({'FindSteadyState', ...
                measParametersSource.pulseGeneratorMode});
            pulseParametersTarget{3} = obj.getParam({'PulseParamServo', ...
                measParametersSource.pulseGeneratorMode});
            for Pidx = 1: numel(pulseParametersTarget)
                pulseParametersTarget{Pidx}.copyFrom(pulseParametersSource);
            end

            measParametersTarget = {};
            measParametersTarget{1} = obj.getParam({'SampleRetention','SampleTransient'});
            measParametersTarget{2} = obj.getParam({'FindSteadyState'});
            measParametersTarget{3} = obj.getParam({'PulseParamServo'});
            for Midx = 1: numel(measParametersTarget)
                measParametersTarget{Midx}.copyFrom(measParametersSource);
            end

            % Create sub-modes with logger
            obj.RetentionInst = TestModes.SampleRetention(b15, scope, obj.Params, ...
                obj.getFullPath(), logger);
            obj.GateCheckInst = TestModes.GateCheck(b15, scope, obj.Params, ...
                obj.getFullPath(), logger);
            obj.OffsetInst = TestModes.FindSteadyState(b15, scope, obj.Params, ...
                obj.getFullPath(), logger);
            obj.ServoInst = TestModes.PulseParamServo(b15, scope, obj.Params, ...
                obj.getFullPath(), logger);
        end
    end

    methods (Access = protected)
        function runExp(obj)
            % Get parameters
            P_self = obj.getParam();
            P_ret  = obj.RetentionInst.getParam();
            P_servo = obj.ServoInst.getParam();
            P_pulse = obj.getParam('VirtualPulse');
            
            obj.Results.set( ...
                V_pre_list = P_self.V_pre_list, ...
                t_pre_list = P_self.t_pre_list, ...
                V_pre = NaN, ...
                t_pre = NaN ...
                );
            obj.updateMonitor();

            obj.GateCheckInst.run();
            obj.RetentionInst.SubTransient.update_parameter( ...
                VZero = obj.GateCheckInst.Results.VZero);

            obj.OffsetInst.update_parameter( ...
                target_length = max(P_ret.repeat_counts) ...
            );
            obj.OffsetInst.initialize_BBZS();
            for temp_idx = 1:5
                obj.OffsetInst.run();
                G_set = obj.OffsetInst.Results.conductance;
                V_scale = obj.OffsetInst.Results.voltageScale; 
                if obj.OffsetInst.Results.maxLength > max(P_ret.repeat_counts)
                    break
                end        
            end

            obj.ServoInst.update_parameter( ...
                target_length = max(P_ret.repeat_counts), ...
                conductance = G_set, ...
                vertical_scale = ceil(V_scale * 1e3) * 1e-3, ...
                error_threshold = ceil(V_scale / 4 * 1e3) * 1e-3 ...
            );

            obj.RetentionInst.SubTransient.update_parameter( ...
                    conductance = G_set ...
                );

            for Vidx = 1: numel(P_self.V_pre_list)
                V_pre = P_self.V_pre_list(Vidx);
                for tidx = 1: numel(P_self.t_pre_list)
                    t_pre = P_self.t_pre_list(tidx);
                    obj.Results.set( ...
                        V_pre = V_pre, ...
                        t_pre = t_pre ...
                        );

                    obj.updateMonitor();

                    obj.ServoInst.PulseGenerator.update_parameter( ...
                        V_pre = V_pre, ...
                        t_pre = t_pre ...
                    );

                    obj.RetentionInst.SubTransient.PulseGenerator.update_parameter( ...
                        V_pre = V_pre, ...
                        t_pre = t_pre ...
                    );
                    
                    obj.ServoInst.initialize_BBZS();
                    for temp_idx = 1:3
                        obj.ServoInst.run();
                        V_back = obj.ServoInst.Results.paramTarget;  
                        if obj.ServoInst.Results.maxLength > max(P_ret.repeat_counts)
                            break
                        end     
                    end

                    obj.RetentionInst.update_parameter( ...
                        t_base = [P_pulse.t_aux - t_pre, P_pulse.t_aux] ...
                        );

                    obj.RetentionInst.SubTransient.update_parameter( ...
                        horizontal_delay = t_pre + P_pulse.t_pulse + P_pulse.t_edge * 2 ...
                        );
                    
                    obj.RetentionInst.SubTransient.PulseGenerator.update_parameter( ...
                        P_servo.field_name, V_back);

                    obj.RetentionInst.run();

                    obj.saveData();

                    obj.ServoInst.update_parameter( ...
                        start_point = V_back ...
                    );

                end

                obj.GateCheckInst.run();
            end
            
            obj.Results.set( ...
                V_pre = [], ...
                t_pre = [] ...
                );

            obj.updateMonitor();
            obj.saveMonitor();

        end
    end

    methods (Static)
        function plotResults(ax, results)
            % PLOTRESULTS Visualizes the 2D parameter sweep progress as a grid.
            % Inputs:
            %   ax      - Target axes handle for plotting
            %   results - Struct containing V_meas_list, V_base_list, V_meas, V_base
            
            % Clear the axes to prevent overlapping grid lines from previous calls
            cla(ax);
            
            % Extract lists and their lengths
            vPreList = results.V_pre_list;
            tPreList = results.t_pre_list;
            numV = length(vPreList);
            numT = length(tPreList);
            
            % Initialize status matrix: 0 = Pending, 1 = In Progress, 2 = Completed
            statusMatrix = zeros(numT, numV);
            
            % Check if the experiment is entirely finished (inputs are empty)
            if isempty(results.V_pre) && isempty(results.t_pre)
                statusMatrix(:) = 2; % Mark all cells as completed
            else
                % Find the indices of the current scanning values
                % Using a small tolerance (1e-6) to avoid floating-point comparison errors
                findIdx = @(list, val) find(abs(list - val) < 1e-9, 1);
                
                idxV = findIdx(vPreList, results.V_pre);
                idxT = findIdx(tPreList, results.t_pre);
                
                % Populate the matrix based on the scan order 
                % (Now assuming V_base is the OUTTER loop and V_meas is the INNER loop)
                if ~isempty(idxV) && ~isempty(idxT)
                    for i = 1:numT
                        for j = 1:numV
                            % Swapped the primary and secondary logic here:
                            % Now it checks column (j) first, then row (i)
                            if j < idxV || (j == idxV && i < idxT)
                                statusMatrix(i, j) = 2; % Completed past points
                            elseif i == idxT && j == idxV
                                statusMatrix(i, j) = 1; % Current active point
                            else
                                statusMatrix(i, j) = 0; % Pending future points
                            end
                        end
                    end
                end
            end
            
            % Draw the state grid
            imagesc(ax, statusMatrix);
            
            % Set custom colormap: 
            % Row 1: Light Gray (0) | Row 2: Orange (1) | Row 3: Green (2)
            customColors = [0.9 0.9 0.9; 1.0 0.7 0.2; 0.2 0.8 0.2];
            colormap(ax, customColors);
            
            % Lock the color limits to strictly map to our 0, 1, 2 states
            clim(ax, [0 2]); 
            
            % Format the axes ticks and labels
            set(ax, 'XTick', 1:numV, 'XTickLabel', vPreList);
            set(ax, 'YTick', 1:numT, 'YTickLabel', tPreList);
            
            xlabel(ax, 'Previous pulse voltage [V]');
            ylabel(ax, 'Time after previous pulse [s]');
            
            % Overlay black grid lines to segment the blocks
            hold(ax, 'on');
            for i = 0.5 : 1 : numV+0.5
                xline(ax, i, 'k-', 'LineWidth', 1);
            end
            for j = 0.5 : 1 : numT+0.5
                yline(ax, j, 'k-', 'LineWidth', 1);
            end
            hold(ax, 'off');
        end
    end
end