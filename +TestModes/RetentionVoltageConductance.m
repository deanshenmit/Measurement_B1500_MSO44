classdef RetentionVoltageConductance < TestModes.BaseMode
    % Sweep over combinations of pulse voltage and base conductance in SampleRetention
    %{
    PHYSICAL EXPERIMENT
      Counterpart to RetentionPulsePre. Sweeps two axes that primarily
      probe the *resting* state and *measurement-pulse* amplitude:
        V_meas_list — measurement-pulse amplitude (V).
        V_base_list — resting/idle base voltage between pulses (V).
      For each V_base:
        1. FindSteadyState seeks G_set with descending pulses centered
           on V_base.
        2. PulseParamServo finds V_back to keep the post-pulse output
           centered.
        3. Inner loop over V_meas: SampleRetention is run with
           desc_V_up_start = V_desc + V_base, desc_V_dn_start =
           -V_desc + V_base, V_meas = V_meas + V_base, V_back from servo.
        4. After each V_base column finishes, GateCheck re-runs.

    INPUTS (.self)
      V_meas_list  -2.5:0.5:2.5     measurement-pulse amplitudes (V).
      V_meas_diff  -0.2             servo start point shaping:
                                     V_back_start = V_base - V_meas
                                                    + V_meas_diff*sign(V_meas).
      V_base_list  -0.2:0.05:0.2    resting voltages (V).
      V_desc       3                desc start magnitude relative to base.
      Sub-modes: VirtualPulse, VirtualMeasure, SampleRetention,
                 FindSteadyState, PulseParamServo, GateCheck (same
                 propagation rule as RetentionPulsePre).

    OUTPUT TREE
      V_meas_list, V_base_list      axes.
      V_meas, V_base                current scan point (NaN before, []
                                     after).
      Per-window data resides under sub-mode trees.

    PLOTS
      plotResults: 2-D status grid (gray/orange/green); axes labeled
      "Resting voltage" (x) and "Measurement pulse voltage" (y).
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
                V_meas_list = -2.5:0.5:2.5, ... % pulse voltages to sweep [V]
                V_meas_diff = -0.2, ... % V_back_start = V_base - V_meas + V_meas_diff * sign(V_meas)
                V_base_list = -0.2:0.05:0.2, ...% idle base voltages to sweep [V]
                V_desc      = 3 ... % desc_V_up_start = V_desc + V_base, desc_V_dn_start = -V_desc + V_base
            );

            % Virtual classes for syncing parameters
            defaults.VirtualPulse.self = struct( ...
                desc_V_step     = 0.2, ...  %V % Pulse voltages
                desc_t_pulse    = 10e-6, ...
                desc_t_edge     = 10e-6, ...
                desc_t_period   = 100e-6, ...
                desc_t_delay    = 50e-6, ...
                V_rest          = NaN, ...
                V_pre           = NaN, ...
                t_pulse         = 10e-6, ...
                t_edge          = 10e-6, ...
                t_meas          = 50e-3, ...
                t_aux           = 50e-6, ... 
                t_back          = 200e-6, ...
                meas_t_period   = 200e-6, ...
                back_t_period   = 100e-6, ...
                no_meas         = 1, ...
                no_back         = 1, ...
                t_sequence      = 55e-3 ... % t_meas included no matter skip_meas
            );
            defaults.VirtualMeasure.self = struct( ...
                VRead       = 0.02, ...         % V, read voltage applied to D channel
                pulseGeneratorMode = 'PulseTrainDescV' ...
            );

            defaults.SampleRetention.self = struct( ...
                horizontal_windows = [4e-4, 4e-3, 4e-2], ... % Window sizes to sweep [s]
                repeat_counts = [5e3, 5e2, 5e1], ...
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
                conductance_start_point = 1.6e-3, ... % S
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
                is_resetting = false, ...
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
                V_start = -2e-3, ... % V
                V_stop = 2e-3, ...   % V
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
        function obj = RetentionVoltageConductance(b15, scope, overrides, pathArray, logger)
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
            P_servo  = obj.ServoInst.getParam();
            
            obj.Results.set( ...
                V_meas_list = P_self.V_meas_list, ...
                V_base_list = P_self.V_base_list, ...
                V_meas = NaN, ...
                V_base = NaN ...
                );
            obj.updateMonitor();

            obj.GateCheckInst.run();
            obj.RetentionInst.SubTransient.update_parameter( ...
                VZero = obj.GateCheckInst.Results.VZero);

            for Gidx = 1: numel(P_self.V_base_list)
                V_base = P_self.V_base_list(Gidx);
                obj.OffsetInst.update_parameter( ...
                    target_length = max(P_ret.repeat_counts) ...
                );
                obj.OffsetInst.PulseGenerator.update_parameter( ...
                    desc_V_up_start = P_self.V_desc + V_base, ...
                    desc_V_dn_start = -P_self.V_desc + V_base ...
                );
                obj.OffsetInst.initialize_BBZS();
                for temp_idx = 1:3
                    obj.OffsetInst.run();
                    G_set = obj.OffsetInst.Results.conductance;
                    V_scale = obj.OffsetInst.Results.voltageScale; 
                    if obj.OffsetInst.Results.maxLength > max(P_ret.repeat_counts)
                        break
                    end        
                end

                V_max = max(P_self.V_desc, max(abs(P_self.V_meas_list)) + 0.5) + 2 * abs(V_base) + max(0, -P_self.V_meas_diff) * 2;
                obj.ServoInst.update_parameter( ...
                    target_length = max(P_ret.repeat_counts), ...
                    conductance = G_set, ...
                    vertical_scale = ceil(V_scale * 1e3) * 1e-3, ...
                    error_threshold = ceil(V_scale / 4 * 1e3) * 1e-3, ...
                    lower_bound = -V_max, ...
                    upper_bound = V_max ...
                );

                obj.RetentionInst.SubTransient.update_parameter( ...
                    conductance = G_set ...
                );

                for Vidx = 1: numel(P_self.V_meas_list)
                    V_meas = P_self.V_meas_list(Vidx);

                    obj.Results.set( ...
                        V_meas = V_meas, ...
                        V_base = V_base ...
                        );

                    obj.updateMonitor();

                    obj.ServoInst.PulseGenerator.update_parameter( ...
                        desc_V_up_start = P_self.V_desc + V_base, ...
                        desc_V_dn_start = -P_self.V_desc + V_base, ...
                        V_meas = V_meas + V_base ...
                    );

                    obj.RetentionInst.SubTransient.PulseGenerator.update_parameter( ...
                        desc_V_up_start = P_self.V_desc + V_base, ...
                        desc_V_dn_start = -P_self.V_desc + V_base, ...
                        V_meas = V_meas + V_base ...
                    );
                    
                    obj.ServoInst.update_parameter( ...
                        start_point = V_base - V_meas + P_self.V_meas_diff * sign(V_meas) ...
                    );
                    
                    obj.ServoInst.initialize_BBZS();
                    for temp_idx = 1:5
                        obj.ServoInst.run();
                        V_back = obj.ServoInst.Results.paramTarget;  
                        if obj.ServoInst.Results.maxLength > max(P_ret.repeat_counts)
                            break
                        end     
                    end
                    
                    obj.RetentionInst.SubTransient.PulseGenerator.update_parameter( ...
                        P_servo.field_name, V_back);

                    obj.RetentionInst.run();

                    obj.saveData();

                end

                obj.GateCheckInst.run();
            end
            
            obj.Results.set( ...
                V_meas = [], ...
                V_base = [] ...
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
            vMeasList = results.V_meas_list;
            vBaseList = results.V_base_list;
            numMeas = length(vMeasList);
            numBase = length(vBaseList);
            
            % Initialize status matrix: 0 = Pending, 1 = In Progress, 2 = Completed
            statusMatrix = zeros(numMeas, numBase);
            
            % Check if the experiment is entirely finished (inputs are empty)
            if isempty(results.V_meas) && isempty(results.V_base)
                statusMatrix(:) = 2; % Mark all cells as completed
            else
                % Find the indices of the current scanning values
                % Using a small tolerance (1e-6) to avoid floating-point comparison errors
                findIdx = @(list, val) find(abs(list - val) < 1e-6, 1);
                
                idxMeas = findIdx(vMeasList, results.V_meas);
                idxBase = findIdx(vBaseList, results.V_base);
                
                % Populate the matrix based on the scan order 
                % (Now assuming V_base is the OUTTER loop and V_meas is the INNER loop)
                if ~isempty(idxMeas) && ~isempty(idxBase)
                    for i = 1:numMeas
                        for j = 1:numBase
                            % Swapped the primary and secondary logic here:
                            % Now it checks column (j) first, then row (i)
                            if j < idxBase || (j == idxBase && i < idxMeas)
                                statusMatrix(i, j) = 2; % Completed past points
                            elseif i == idxMeas && j == idxBase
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
            set(ax, 'XTick', 1:numBase, 'XTickLabel', vBaseList);
            set(ax, 'YTick', 1:numMeas, 'YTickLabel', vMeasList);
            
            xlabel(ax, 'Resting voltage [V]');
            ylabel(ax, 'Measurement pulse voltage [V]');
            
            % Overlay black grid lines to segment the blocks
            hold(ax, 'on');
            for i = 0.5 : 1 : numBase+0.5
                xline(ax, i, 'k-', 'LineWidth', 1);
            end
            for j = 0.5 : 1 : numMeas+0.5
                yline(ax, j, 'k-', 'LineWidth', 1);
            end
            hold(ax, 'off');
        end
    end
end