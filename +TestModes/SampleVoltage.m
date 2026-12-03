classdef SampleVoltage < TestModes.BaseMode
    % Time sampling voltage output under a pulse train waveform using fast frame mode on oscilloscope
    %{
    PHYSICAL EXPERIMENT
      Apply DC bias on Force_channels (and Gnd_channels at 0 V) using
      SMU smooth ramps, then fire a chosen pulse train (pulseGeneratorMode)
      and capture voltage transients on multiple scope channels in
      FastFrame mode. Optional XY display mode plots ch1 vs ch2 when
      length(chIndices)==2.

    INPUTS (.self)
      pulseGeneratorMode 'PulseTrainSingle'  child TestMode driving SPGU.
      chIndices [1,2]                         scope channels.
      vertical_scale 1                        V/div.
      horizontal_window 40e-3                 total time (s).
      sample_rate 1.25e5                      Sa/s.
      displayXY false                         true ⇒ XY plot ch1 vs ch2.
      FastFrame_count 100                     scope frame count.
      all_frames true                         keep every frame, else summary.
      skip_init_shutdown false                outer mode owns SMU lifecycle?
      VRange 50 / IComp 0.1                   SMU bias config.
      Gnd_channels [] / Force_channels [7,9] / Force_voltages [3,0]
                                              SMU bias on listed channels.
      .PulseTrain*.self                       sub-mode parameters.

    OUTPUT TREE
      displayXY       bool
      channels        struct array (one per chIndices entry); each entry
                      has .timeVector [Nx1] and .voltageMatrix [NxM].

    PLOTS
      plotResults: per-channel V(t) traces with jet colormap, OR
                   X-Y trace (mean of frames 3:end) when displayXY=true.
    %}

    properties
        PulseGenerator
    end

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                pulseGeneratorMode = 'PulseTrainSingle', ...
                chIndices = [1,2], ... % oscilloscope channel number
                vertical_scale = 1, ... % Volts per division
                horizontal_window = 40e-3, ... % Seconds
                horizontal_position = 0, ... % 0 to 95
                horizontal_delay = 0, ... % 0 for disabling delay mode
                sample_rate = 1.25e5, ... % MS/s
                displayXY = false, ...
                FastFrame_count = 100, ...
                all_frames = true, ...
                skip_init_shutdown = false, ... % Skip SMU init and shutdown (set true when used as sub-mode)
                ADCIntMode  = 2, ...     % 0 - Auto, 1 - Manual, 2 - PLC
                ADCFactor   = 3, ...    % integration time coefficient (PLC N)
                VRange      = 50, ...    % voltage range code
                IComp       = 0.1, ...     % A, current compliance
                Gnd_channels = [], ...      % List of terminals to be grounded
                Force_channels = [7,9], ...   % The terminal to sweep
                Force_voltages = [3,0] ...   % The terminal to sweep
            );
            
            defaults.PulseTrainMUMD.self = struct( ...
                trigger_state = 1, ...
                repeat = 100, ...
                loadZ = 50 ... % Ohm
            );
            defaults.PulseTrainSUSD.self = struct( ...
                trigger_state = 1, ...
                loadZ = 1e6, ...
                V_up    = 3, ...  %V % Pulse voltages
                V_dn    = 0, ...  %V % Pulse voltages
                t_pulse = 10e-3, ...
                t_edge  = 1e-3, ...
                t_period = 40e-3, ...
                t_delay = 250e-6, ...
                t_aux = 50e-6, ...
                burst = 1e2 ...
            );
            defaults.PulseTrainSingle.self = struct( ...
                trigger_state = 1, ...
                burst = 100, ...
                loadZ = 1e6, ...
                V_pulse    = 3, ...  %V % Pulse voltages
                t_pulse = 10e-3, ...
                t_edge  = 1e-3, ...
                t_period = 50e-3, ...
                t_aux = 10e-3 ...
            );
            defaults.PulseTriangular.self = struct( ...
                trigger_state = 1, ...
                burst = 100, ...
                loadZ = 1e6, ...
                V_sweep    = 3, ...  %V % Pulse voltages
                t_delay_sweep       = 0, ...
                frequency_sweep     = 1e5, ...
                t_group_gap_sweep   = 0, ... % cap at 50e-9 when < 100e-9 or < 50e-9 (1st pattern)
                t_period_sweep      = 0 ... % 0 means default
            );
        end
    end
    
    methods
        function obj = SampleVoltage(b15, scope, overrides, pathArray, logger)
            % CONSTRUCTOR: Handles Configuration Phase.
            % The logic runs once when the object is created.
            obj@TestModes.BaseMode(b15, scope, overrides, pathArray, logger);

            % Calculate some parameters
            P = obj.getParam();

            P.set( ...
                horizontal_scale = P.horizontal_window / 10, ... % Seconds per division
                record_length = P.horizontal_window * P.sample_rate ...
            );

            % Pulse generator instance
            testName = ['TestModes.', P.pulseGeneratorMode];
            obj.PulseGenerator = feval(testName, b15, scope, obj.Params, ...
                obj.getFullPath());
        end

        function update_parameter(obj, varargin)
            % OVERRIDE UPDATE_PARAMETER: Only push to Logger history if values CHANGE.
            update_parameter@TestModes.BaseMode(obj, varargin{:});
            P = obj.getParam();
            
            P.set( ...
                horizontal_scale = P.horizontal_window / 10, ... % Seconds per division
                record_length = P.horizontal_window * P.sample_rate ...
            );
        end
    end
    
    methods (Access = protected)
        function runExp(obj)
            % RUN Execution loop
            P = obj.getParam();

            if ~P.skip_init_shutdown
                % Initialize SMU
                obj.B1500.initialize_SMU([P.Force_channels, P.Gnd_channels], P.toStruct());
                source_params = struct();
                for i = 1:numel(P.Force_channels)
                    source_params(i).type = 'V';
                    source_params(i).channel = P.Force_channels(i);
                    source_params(i).range = P.VRange;
                    source_params(i).value = P.Force_voltages(i);
                    source_params(i).comp = P.IComp;
                end
                obj.B1500.smooth_force(10, source_params);
            end

            source_params = struct();
            for i = 1:numel(P.Gnd_channels)
                source_params(i).type = 'V';
                source_params(i).channel = P.Gnd_channels(i);
                source_params(i).range = P.VRange;
                source_params(i).value = 0;
                source_params(i).comp = P.IComp;
            end
            obj.B1500.smooth_force(1, source_params);

            % MSO44 settings
            for chIdx = P.chIndices
                obj.Scope.setVertical(chIdx, P.vertical_scale);
            end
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

            obj.Results.set(displayXY = P.displayXY);
            
            % Get waveforms
            if P.all_frames
                obj.Results.set(channels = obj.Scope.getWaveform(P.chIndices, ...
                    0:P.FastFrame_count));
            else
                obj.Results.set(channels = obj.Scope.getWaveform(P.chIndices, 0));
            end

            obj.updateMonitor();
            obj.saveMonitor();

            % if P.displayXY && length(P.chIndices) == 2
            %     obj.Scope.write('DISplay:GLObal:CHArt:ADD NEW, XY');
            %     obj.Scope.write(sprintf('DISplay:SELected:XY:XSOURCE CH%d;YSOURSE CH%d', ...
            %         P.chIndices(1), P.chIndices(2)));
            % end

            if ~P.skip_init_shutdown
                obj.B1500.smooth_zero(100, P.Force_channels);
                obj.B1500.shutdown(true);
            end

        end
    end
    
    methods (Static)
        function plotResults(ax, results)
            % PLOTRESULTS Visualizes waveform data with probability density persistence
            %
            % Inputs:
            %   ax:      The target axes handle to plot into
            %   results: Struct containing .timeVector and .voltageMatrix
            %            - timeVector: [N x 1] vector
            %            - voltageMatrix: [N x M] matrix
            %              (Column 1 is the reference trace, Cols 2-end are the traces before averaging)
            
            % 1. Extract Data
            n = length(results.channels);
            if n == 2 && results.displayXY
                X_channel = results.channels(1);
                Y_channel = results.channels(2);
                % Separate the first trace (Red) from the rest (Density Cloud)
                X = X_channel.voltageMatrix(:, 1); 
                Y = mean(Y_channel.voltageMatrix(:, 3:end),2); 
                    
                % Plot the Reference Trace (Column 1)
                plot(ax, X, Y, 'r-', 'LineWidth', 3);
                     
                % Formatting
                xlabel(ax, 'Input [V]');
                ylabel(ax, 'Output [V]');
                
                % Set limits to make it look clean
                [minx, maxx] = Utils.Visualization.getSmartBounds(min(X), max(X));
                xlim(ax, [minx, maxx]);
                [miny, maxy] = Utils.Visualization.getSmartBounds(min(Y), max(Y));
                ylim(ax, [miny, maxy]);
            else
                colors = colormap(jet(n));
                mint = NaN;
                maxt = NaN;
                minV = NaN;
                maxV = NaN;
                hold(ax, 'on');
                for chIdx = 1:n
                    result = results.channels(chIdx);
                    t = result.timeVector;
                    % Separate the first trace (Red) from the rest (Density Cloud)
                    v_ref = result.voltageMatrix(:, 1); 
                    
                    % Plot the Reference Trace (Column 1)
                    plot(ax, t, v_ref, 'Color', colors(chIdx,:), 'LineWidth', 3);
                
                    mint = min(min(t), mint);
                    maxt = max(max(t), maxt);
                    minV = min(min(v_ref), minV);
                    maxV = max(max(v_ref), maxV);
                    
                end
                % Formatting
                xlabel(ax, 'Time [s]');
                ylabel(ax, 'Voltage [V]');
                
                % Set limits to make it look clean
                [mint, maxt] = Utils.Visualization.getSmartBounds(mint, maxt);
                xlim(ax, [mint, maxt]);
                [minV, maxV] = Utils.Visualization.getSmartBounds(minV, maxV);
                ylim(ax, [minV, maxV]);

                % Release hold
                hold(ax, 'off');
            end
            % Add a grid for readability
            % Make sure it is not covering
            grid(ax, 'on');
            box(ax, 'on');
        end
    end
end
