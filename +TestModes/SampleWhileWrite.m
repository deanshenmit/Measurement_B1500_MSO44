classdef SampleWhileWrite < TestModes.BaseMode
    % Time sampling on pulses using fast frame mode on oscilloscope while some DC force sequence on device
    %{
    PHYSICAL EXPERIMENT
      Combined DC-force + pulse-burst sweep. For each (sequence, burst)
      pair, set the cell's DC bias (ForceDC), wait ForceWait seconds for
      settling, then fire a probe pulse train. Burst count grows
      1..max_burst; each Value_sequences row is iterated within each
      burst; the whole thing repeats seq_repeat times.

      Scope captures *every* probe burst in FastFrame mode. The total
      number of acquired frames is preset to:
        seq_repeat * max_burst*(max_burst+1)/2 * size(Value_sequences,1).

    INPUTS (.self)
      pulseGeneratorMode 'PulseTrainSingle'
      seq_repeat / max_burst                outer / inner counts.
      chIndices [1,2]                        scope V & I channels.
      chNames {'WL','BL'}                    plot labels.
      vertical_scale [1, 0.1]                V/div per channel.
      horizontal_window / sample_rate / FastFrame_count
      Value_sequences [4x5]                  DC-state rows scaled by VDD.
      VDD 3                                  scaling factor.
      ForceWait 0.1                          pause after each ForceDC (s).
      all_frames true                        keep every frame.
      .global TIA_gain                       current-channel V/A.
      .ForceDC.*                             SMU/SPGU bias config.
      .PulseTrainSingle.*                    probe-pulse config.

    OUTPUT TREE
      Same as SampleAfterWrite: channels(1) voltage, channels(2) voltage
      + currentMatrix/currentIncr, chNames.

    PLOTS
      Same dual-axis time trace as SampleAfterWrite.
    %}

    properties
       DCWriter
       PulseGenerator
    end

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            V_seq = [ ...
                0 0 1 1 0
                0 1 1 1 0
                0 1 0 1 0
                0 1 1 1 0
                ];

            defaults.self = struct( ...
                pulseGeneratorMode = 'PulseTrainSingle', ...
                seq_repeat = 10, ...
                max_burst = 5, ...
                chIndices = [1,2], ... % oscilloscope channel number, 1 for pulse voltage, 2 for current response
                chNames = {{'WL', 'BL'}}, ... % change when switch to BLB
                vertical_scale = [1, 0.1], ... % Volts per division
                horizontal_window = 40e-3, ... % Seconds
                horizontal_position = 0, ... % 0 to 95
                horizontal_delay = 0, ... % 0 for disabling delay mode
                sample_rate = 1.25e5, ... % MS/s
                FastFrame_count = 100, ...
                Value_sequences = V_seq, ...
                VDD = 3, ... % scaling factor for V_seq
                ForceWait = 0.1, ...
                all_frames = true ...
            );
            defaults.global = struct( ...
                TIA_gain = 1e4 ...
            );

            defaults.ForceDC.self = struct( ...
                skip_init_shutdown = true, ... % Skip SMU init and shutdown (set true when used as sub-mode)
                Channels    = [1,6,7,8,9], ...   % forcing channels
                Types = 'VVVVV', ...
                Values = [], ... % sequence values
                ADCIntMode  = 2, ...     % 0 - Auto, 1 - Manual, 2 - PLC
                ADCFactor   = 3, ...     % integration time coefficient (PLC N)\
                IComp       = 100e-3, ...  % A, current compliance
                VComp       = 5, ...     % V, voltage compliance
                IRange      = 15, ...     % current range (0 = auto, 15 = 10uA)
                VRange      = 50 ...    % voltage range code (unit 0.1V)
            );
            defaults.PulseTrainSingle.self = struct( ...
                trigger_state = 1, ...
                burst = 1, ...
                loadZ = 1e6, ...
                V_pulse    = 3, ...  %V % Pulse voltages
                t_pulse = 10e-3, ...
                t_edge  = 1e-3, ...
                t_period = 50e-3, ...
                t_aux = 10e-3 ...
            );
        end
    end
    
    methods
        function obj = SampleWhileWrite(b15, scope, overrides, pathArray, logger)
            % CONSTRUCTOR: Handles Configuration Phase.
            % The logic runs once when the object is created.
            obj@TestModes.BaseMode(b15, scope, overrides, pathArray, logger);

            % Calculate some parameters
            P = obj.getParam();

            P.set( ...
                FastFrame_count = P.seq_repeat * P.max_burst * (P.max_burst + 1) / 2 * numel(P.Value_sequences(:,1)), ...
                horizontal_scale = P.horizontal_window / 10, ... % Seconds per division
                record_length = P.horizontal_window * P.sample_rate ...
            );

            P_DC = obj.getParam('ForceDC');
            P_DC.set(Values = P.VDD * P.Value_sequences(end-2,:));

            % Pulse generator instance
            testName = ['TestModes.', P.pulseGeneratorMode];
            obj.PulseGenerator = feval(testName, b15, scope, obj.Params, ...
                obj.getFullPath());
            obj.DCWriter = TestModes.ForceDC(b15, scope, obj.Params, ...
                obj.getFullPath(), logger);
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
            [P,G] = obj.getParam();
            P_DC = obj.DCWriter.getParam();
            P_Pulse = obj.PulseGenerator.getParam();

            % Initialize ADC type, integration time, measurement ranges, and filter
            % Handles: AAD, CMM, CN, RI, FL, AIT, AZ
            % Maybe you want to initialize ahead in other testModes            
            obj.B1500.initialize_SMU(P_DC.Channels(P_DC.Channels > 1 & P_DC.Channels < 100), P_DC.toStruct());

            % Optional: apply DC gate voltage via SPGU
            if min(P_DC.Channels) <= 2
                obj.B1500.initialize_SPGU(P_DC.toStruct());
            end

            % MSO44 settings
            for chIdx = 1:length(P.chIndices)
                obj.Scope.setVertical(P.chIndices(chIdx), P.vertical_scale(chIdx));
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

            obj.DCWriter.run();

            % Start Measurement
            obj.Scope.start();

            for seqIdx = 1: P.seq_repeat
                for burst = 1: P.max_burst
                    P_Pulse.set(burst = burst);
                    for idx = 1:numel(P.Value_sequences(:,1))
                        P_DC.set(Values = P.VDD * P.Value_sequences(idx,:))
                        obj.DCWriter.run();
                        pause(P.ForceWait);
                        obj.PulseGenerator.run();
                    end
                end
            end

            obj.Scope.waitForUnloading();
            % obj.Scope.waitForTrigger();
            obj.Scope.stop();
            
             % Get waveforms
            if P.all_frames
                obj.Results.set(channels = obj.Scope.getWaveform(P.chIndices, ...
                    0:P.FastFrame_count));
            else
                obj.Results.set(channels = obj.Scope.getWaveform(P.chIndices, 0));
            end
            

            obj.Results.channels(2).currentMatrix = obj.Results.channels(2).voltageMatrix / G.TIA_gain;
            obj.Results.channels(2).currentIncr = obj.Results.channels(2).yIncr / G.TIA_gain;
            obj.Results.set(chNames = P.chNames);

            obj.updateMonitor();
            obj.saveMonitor();

            obj.B1500.smooth_zero(10, P_DC.Channels(P_DC.Channels > 1 & P_DC.Channels < 100));
            obj.B1500.shutdown(true);   

        end
    end
    
    methods (Static)
        function plotResults(ax, results)
            
            yyaxis(ax, 'left');
            ax.YColor = 'r';
            
            resultV = results.channels(1);
            tV = resultV.timeVector;
            yV = resultV.voltageMatrix(:, 1);
            plot(ax, tV, yV, 'r-', 'LineWidth', 2);
                    
            ylabel(ax, sprintf('%s Voltage [V]', results.chNames{1}), 'Interpreter', 'latex');
        
            yyaxis(ax, 'right');
            hold(ax, 'on');
            ax.YColor = 'b';

            resultI = results.channels(2);
            tI = resultI.timeVector;
            yI = resultI.currentMatrix(:, 1);
            plot(ax, tI, yI, 'b-', 'LineWidth', 2);
        
            ylabel(ax, sprintf('%s Current [A]', results.chNames{2}), 'Interpreter', 'latex'); 
        
            xlabel(ax, 'Time [s]', 'Interpreter', 'latex'); 
         
            hold(ax, 'off');
            
            % Add a grid for readability
            % Make sure it is not covering
            grid(ax, 'on');
            box(ax, 'on');
        end
    end
end
