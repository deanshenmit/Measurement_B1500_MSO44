classdef SampleWaveform < TestModes.BaseMode
    % Time sampling a pulse train waveform using fast frame mode on oscilloscope
    %{
    PHYSICAL EXPERIMENT
      Capture a pulse train's *voltage* (not current) on a single scope
      channel in FastFrame mode. Used as a sanity check for new pulse
      modes — points the scope at the SPGU output (with proper attenuator/
      probe), fires the pulse train, then plots V(t) for inspection.

    INPUTS (.self)
      pulseGeneratorMode 'PulseTrainMUMD'  child TestMode driving SPGU.
      chIdx 1                              scope channel.
      vertical_scale 0.5                   V/div.
      horizontal_window 500e-6             total window (s).
      sample_rate 10e6                     Sa/s.
      FastFrame_count 100                  scope frame count.
      all_frames true                      keep every frame.
      .PulseTrain*                         sub-mode pass-through.

    OUTPUT TREE
      timeVector     [N x 1] (s)
      voltageMatrix  [N x M] (V)  M = FastFrame_count+1 (or 1 if !all_frames)
      yIncr          scalar V-per-LSB

    PLOTS
      plotResults overlays a red reference V(t) on a probability-density
      cloud of all frames. Same template as SampleTransient.
    %}

    properties
        PulseGenerator
    end

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                pulseGeneratorMode = 'PulseTrainMUMD', ...
                chIdx = 1, ... % oscilloscope channel number
                vertical_scale = 0.5, ... % Volts per division
                horizontal_window = 500e-6, ... % Seconds
                horizontal_position = 0, ... % 0 to 95
                sample_rate = 10e6, ... % MS/s
                FastFrame_count = 100, ...
                all_frames = true ...         
            );
            defaults.PulseTrainDescV = struct( ...
                trigger_state = 1, ...
                repeat = 100, ...
                loadZ = 50 ... % Ohm
            );
            defaults.PulseTrainMUMD = struct( ...
                trigger_state = 1, ...
                repeat = 100, ...
                loadZ = 50 ... % Ohm
            );
            defaults.PulseTrainSUSD = struct( ...
                trigger_state = 1, ...
                repeat = 100, ...
                loadZ = 50 ... % Ohm
            );
        end
    end
    
    methods
        function obj = SampleWaveform(b15, scope, overrides, logger)
            % CONSTRUCTOR: Handles Configuration Phase.
            % The logic runs once when the object is created.
            obj@TestModes.BaseMode(b15, scope, overrides, logger);

            % Calculate some parameters
            P = obj.getParam();

            % Pulse generator instance
            testName = ['TestModes.', P.pulseGeneratorMode];
            obj.PulseGenerator = feval(testName, b15, scope, obj.Params);
        end
    end
    
    methods (Access = protected)
        function runExp(obj)
            % RUN Execution loop
            P = obj.getParam();

            P.set( ...
                horizontal_scale = P.horizontal_window / 10, ... % Seconds per division
                record_length = P.horizontal_window * P.sample_rate ... % number of datapoints
            );


            % MSO44 settings
            obj.Scope.setVertical(P.chIdx, P.vertical_scale);
            horizontalParams = obj.Scope.setHorizontal(P.horizontal_scale, ...
                P.sample_rate, P.horizontal_position);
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

            obj.updateMonitor();
            obj.saveMonitor();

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
            t = results.timeVector;
            % Separate the first trace (Red) from the rest (Density Cloud)
            v_ref = results.voltageMatrix(:, 1); 
            
            % If there are multiple frames, generate density map
            if size(results.voltageMatrix, 2) > 1
                v_cloud = results.voltageMatrix(:, 2:end);
                
                % 2. Configuration for Density Plot
                % Define resolution of the probability grid (Y-axis bins)
                % Higher number = finer resolution but heavier calculation
                numBinsY = 3000; 
                if length(t) < 6000
                    numBinsX = length(t);
                else
                    numBinsX = round(length(t) / (ceil(length(t) / 6000)));
                end
                
                % Determine dynamic range for the Y-axis (Voltage)
                Vmin = min(results.voltageMatrix(:));
                Vmax = max(results.voltageMatrix(:));
                minV = Vmin * 1.1 - Vmax * 0.1;
                maxV = Vmax * 1.1 - Vmin * 0.1;
                [minV, maxV] = Utils.Visualization.getSmartBounds(minV, maxV);
                dV = ceil((maxV - minV) / numBinsY / results.yIncr) * results.yIncr;
                edgesY = minV:dV:maxV;
                dt = t(2) - t(1);
                edgesX = linspace(min(t)-dt/2, max(t)+dt/2, numBinsX + 1);

                % 3. Calculate 2D Histogram (Probability Density)
                % We flatten the time and voltage matrices to treat them as scattered points
                % Repmat time to match the size of v_cloud
                [T_grid, ~] = meshgrid(t, 1:size(v_cloud, 2));
                T_flat = T_grid'; % Transpose to match column-major order of v_cloud
                
                % Use histcounts2 to bin data into pixels
                % Input 1: Flattened Time, Input 2: Flattened Voltage
                counts = histcounts2(T_flat(:), v_cloud(:), edgesX, edgesY);
                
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
            plot(ax, t, v_ref, 'Color', [1 0 0], 'LineWidth', 3);
        
            % 7. Formatting
            xlabel(ax, 'Time [s]');
            ylabel(ax, 'Voltage [V]');
            
            % Set limits to make it look clean
            [mint, maxt] = Utils.Visualization.getSmartBounds(min(t), max(t));
            xlim(ax, [mint, maxt]);
            % Slight margin on Y axis
            if size(results.voltageMatrix, 2) > 1
                ylim(ax, [minV, maxV]);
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
