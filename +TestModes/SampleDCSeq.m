classdef SampleDCSeq < TestModes.BaseMode
    % Time sampling current and voltage output under a sequence of DC forces using B1500
    %{
    PHYSICAL EXPERIMENT
      Iterate through every row of `Values` (each row = one DC bias state
      across all channels). For each row, set the bias via ReadChannels
      (B1500 sampling mode MM 10) and capture readSamples points. The
      collected I/V vs t per channel is concatenated into a single time
      series with B1500 internal timestamps (TSR/TSQ) so cross-cycle
      timing is consistent.

    INPUTS (.self)
      skip_init_shutdown false  outer mode owns SMU/SPGU lifecycle?
      Channels [1,6,7,8,9]      B1500 channel ids (1=SPGU, 3..10=SMU).
      ChannelNames {WL,BL,..}   user-friendly names (used as plot legend
                                 prefix: V<name> / I<name>).
      Types 'VVVVV'             per-channel force type ('V' or 'I').
      Values [N x 5]            DC sequence; each row applied once,
                                 read for readSamples points.
      .ReadChannels.self        sub-mode for the actual measurement
                                 (timing, ranges).

    OUTPUT TREE
      ChannelNames   pass-through (cell of char).
      timeVectors    [N*readSamples x 1]  monotonic timestamps (s).
      allCurrents    [N*readSamples x M]  per-channel current (A).
                     Forced 'I' columns are filled with the commanded
                     value (no measurement back-channel).
      allVoltages    [N*readSamples x M]  per-channel voltage (V).
                     Forced 'V' columns filled with the commanded value.

    PLOTS
      plotResults: dual-axis time series. Left (red Y) = voltage traces,
                  right (blue Y) = current traces. Solid for currents,
                  dashed for voltages. One color per channel via jet().
                  Legend uses chNames prefixed by V/I.
    %}

    properties
        ReadMode
    end

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                skip_init_shutdown = false, ... % Skip SMU init and shutdown (set true when used as sub-mode)
                Channels    = [1,6,7,8,9], ...   % forcing channels
                ChannelNames= {{'WL', 'BL', 'BLB', 'DD', 'GND'}}, ... % Make sure to use double {} for cells
                Types = 'VVVVV', ...
                Values = 3 * [ ...
                0 1 1 1 0
                0 0 1 1 0
                1 0 1 1 0
                0 0 1 1 0
                0 1 1 1 0
                1 1 1 1 0
                0 1 1 1 0
                0 1 0 1 0
                1 1 0 1 0
                0 1 0 1 0
                0 1 1 1 0
                1 1 1 1 0
                0 1 1 1 0
                0 0 1 1 0
                1 0 1 1 0
                0 0 1 1 0
                0 1 1 1 0
                1 1 1 1 0
                0 1 1 1 0 
                ] ...
            );
            defaults.ReadChannels.self = struct( ...
                ADCIntMode  = 2, ...     % 0 - Auto, 1 - Manual, 2 - PLC
                ADCFactor   = 3, ...     % integration time coefficient (PLC N)
                skip_init_shutdown = true, ...
                IComp       = 100e-3, ...  % A, current compliance
                VComp       = 5, ...     % V, voltage compliance
                IRange      = 15, ...     % current range (0 = auto, 15 = 10uA)
                VRange      = 50, ...    % voltage range code (unit 0.1V)
                readDelay   = 0, ...     % s, delay before first sample
                sampleRate  = 0.05, ...     % s, sampling interval
                readSamples = 20 ...     % number of samples per read
            );
        end
    end
    
    methods
        function obj = SampleDCSeq(b15, scope, overrides, pathArray, logger)
            % CONSTRUCTOR: Handles Configuration Phase.
            % The logic runs once when the object is created.
            obj@TestModes.BaseMode(b15, scope, overrides, pathArray, logger);

            % Calculate some parameters
            P = obj.getParam();
            P_read = obj.getParam('ReadChannels');
            P_read.set( ...
                Channels = P.Channels, ...
                Types = P.Types ...
                );

            obj.ReadMode = TestModes.ReadChannels(b15, scope, obj.Params, ...
                obj.getFullPath());

        end
    end
    
    methods (Access = protected)
        function runExp(obj)
            % RUN Execution loop
            P = obj.getParam();
            P_read = obj.ReadMode.getParam();
            isGateOn = P.isDefined('Channels') && any(ismember([1,102], P.Channels));

            if ~P.skip_init_shutdown
                % Initialize ADC type, integration time, measurement ranges, and filter
                % Handles: AAD, CMM, CN, RI, FL, AIT, AZ
                % Maybe you want to initialize ahead in other testModes            
                obj.B1500.initialize_SMU(P.Channels(P.Channels > 1 & P.Channels < 100), P_read.toStruct());
    
                % Optional: apply DC gate voltage via SPGU
                if isGateOn
                    obj.B1500.initialize_SPGU(P_read.toStruct());
                end
            end

            sampleCycles = height(P.Values);
            NChannels = numel(P.Channels);

            obj.Results.set( ...
                ChannelNames = P.ChannelNames, ...
                timeVectors = NaN(sampleCycles * P_read.readSamples, 1), ...
                allCurrents = NaN(sampleCycles * P_read.readSamples, NChannels), ...
                allVoltages = NaN(sampleCycles * P_read.readSamples, NChannels) ...
                );
            cols_V = find(P.Types=='V');
            cols_I = find(P.Types=='I');

            % Reset timestamp
            obj.B1500.write('TSR');

            for idx = 1: height(P.Values)
                indices = (idx - 1) * P_read.readSamples + 1: idx * P_read.readSamples;
                obj.ReadMode.update_parameter( ...
                    Values = P.Values(idx, :));

                % Get timestamp
                t_pre = obj.B1500.get_time();
                % Run sampling
                obj.ReadMode.run();
                % Get timestamp
                t_post = obj.B1500.get_time();

                sampleNo =  obj.ReadMode.Results.timeVector;
                timeVector = sampleNo / max(sampleNo) * (t_post - t_pre) + t_pre;
                obj.Results.timeVectors(indices) = timeVector;

                currentOutputs = obj.ReadMode.Results.allCurrents;
                currentChannels = obj.ReadMode.Results.currentChannels;
                [Lia, Locb] = ismember(currentChannels, P.Channels);
                if any(cols_I)
                    obj.Results.allCurrents(indices, cols_I) = repmat(P.Values(idx, cols_I), P_read.readSamples, 1);
                end
                if any(Lia)
                    obj.Results.allCurrents(indices, Locb(Lia)) = currentOutputs(:, Lia);
                end

                voltageOutputs = obj.ReadMode.Results.allVoltages;
                voltageChannels = obj.ReadMode.Results.voltageChannels;
                [Lia, Locb] = ismember(voltageChannels, P.Channels);
                if any(cols_V)
                    obj.Results.allVoltages(indices, cols_V) = repmat(P.Values(idx, cols_V), P_read.readSamples, 1);
                end
                if any(Lia)
                    obj.Results.allVoltages(indices, Locb(Lia)) = voltageOutputs(:, Lia);
                end

                obj.updateMonitor();
            end

            % obj.saveMonitor();
            % Disable channels
            if ~P.skip_init_shutdown
                obj.B1500.smooth_zero(10, P.Channels(P.Channels > 1 & P.Channels < 100));
                obj.B1500.shutdown(true);          
            end

        end
    end
    
    methods (Static)
        function plotResults(ax, results)
            % plotResults visualizes the continuous voltage and current measurements over time.
            % Missing data (NaNs) are automatically segmented or skipped.
        
            % --- Step 1: Pre-check & Setup ---
            timeVec = results.timeVectors;
            
            % Guard against empty results or completely NaN time vectors
            if isempty(timeVec) || all(isnan(timeVec))
                return; 
            end
        
            % Check number of channels
            NChannels = length(results.ChannelNames);
            if NChannels == 0
                return;
            end
        
            % Generate distinct colors using the 'jet' colormap
            colors = jet(NChannels);
        
            % Initialize arrays to collect plot handles and labels for a unified legend
            % (This allows us to combine left and right axis items into one legend)
            hLines = [];
            legLabels = {};
        
            % --- Step 2: Plot Left Axis (Voltages) ---
            yyaxis(ax, 'left');
            hold(ax, 'on');
            
            % Iterate through each channel to plot voltages
            for i = 1:NChannels
                vData = results.allVoltages(:, i);
                
                % Check if the entire column is NaN. If so, completely skip plotting.
                if ~all(isnan(vData))
                    % Plot data (MATLAB natively breaks the line where NaNs occur)
                    % Use solid line ('-') for Voltages
                    hV = plot(ax, timeVec, vData, '--', 'Color', colors(i, :), 'LineWidth', 2);
                    
                    % Store handle and generate legend label (e.g., 'VWL')
                    hLines(end+1) = hV;
                    chName = char(results.ChannelNames{i}); % Cast to char to handle cells safely
                    legLabels{end+1} = ['V', chName];
                end
            end
            ylabel(ax, 'Voltage [V]', 'Interpreter', 'latex');
        
            % --- Step 3: Plot Right Axis (Currents) ---
            yyaxis(ax, 'right');
            hold(ax, 'on');
        
            % Iterate through each channel to plot currents
            for i = 1:NChannels
                cData = results.allCurrents(:, i);
                
                % Check if the entire column is NaN. If so, completely skip plotting.
                if ~all(isnan(cData))
                    % Plot data (MATLAB natively breaks the line where NaNs occur)
                    % Use dashed line ('--') for Currents, maintaining the same channel color
                    hI = plot(ax, timeVec, cData, '-', 'Color', colors(i, :), 'LineWidth', 2);
                    
                    % Store handle and generate legend label (e.g., 'IWL')
                    hLines(end+1) = hI;
                    chName = char(results.ChannelNames{i}); 
                    legLabels{end+1} = ['I', chName];
                end
            end
            ylabel(ax, 'Current [A]', 'Interpreter', 'latex'); 
        
            % --- Step 4: Formatting & Legend ---
            xlabel(ax, 'Time [s]', 'Interpreter', 'latex'); 
        
            % Create a unified legend placed outside at the top
            if ~isempty(hLines)
                % 'northoutside' places the legend completely above the plotting area
                lgd = legend(ax, hLines, legLabels, 'Location', 'northoutside');
                
                % Prevent subscript formatting if channel names contain underscores (e.g., 'WL_1')
                lgd.Interpreter = 'none'; 
                
                % Dynamically split into multiple columns to save vertical space
                lgd.NumColumns = max(1, ceil(length(hLines) / 2)); 
            end
        
            hold(ax, 'off');
        end
    end
end
