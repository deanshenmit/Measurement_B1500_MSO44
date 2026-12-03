classdef SampleAfterWrite < TestModes.BaseMode
    % Time sampling using fast frame mode on oscilloscope after some DC sequence that write on device
    %{
    PHYSICAL EXPERIMENT
      For each row in Value_sequences (scaled by VDD), do:
        1. SampleDCSeq runs a full DC write + sampled-read pass on the
           cell terminals (WL/BL/BLB/...).
        2. PulseGenerator (e.g. PulseTrainSingle) fires a probe pulse.
      Repeat seq_repeat times. Scope captures all probe-pulse responses
      across both voltage (chIndices(1)) and current (chIndices(2)) in
      FastFrame mode. Useful for snapshotting cell state immediately
      after each write step.

    INPUTS (.self)
      pulseGeneratorMode 'PulseTrainSingle'
      seq_repeat 100                       outer-loop count.
      chIndices [1,2]                      scope channels (V, I).
      chNames {'WL','BL'}                  axis labels.
      vertical_scale [1, 0.1]              V/div per channel.
      horizontal_window 40e-3 / sample_rate 1.25e5 / FastFrame_count 100
      Value_sequences [4x5]                rows = DC states.
      VDD 3                                scaling factor.
      all_frames true                      keep every frame.
      .global TIA_gain 1e4                 V/A for current channel.
      .SampleDCSeq.*                       sub-mode SMU/SPGU config.
      .PulseTrainSingle.*                  probe-pulse config.

    OUTPUT TREE
      channels(1) = scope V channel (timeVector, voltageMatrix, yIncr).
      channels(2) = scope I channel + .currentMatrix = voltageMatrix /
                    TIA_gain, .currentIncr.
      chNames     = passed through for plot labels.

    PLOTS
      plotResults: dual-axis time trace — left red voltage, right blue
      current (frame 0).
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
                1 0 1 1 0
                0 0 1 1 0
                0 1 1 1 0
                ];

            defaults.self = struct( ...
                pulseGeneratorMode = 'PulseTrainSingle', ...
                seq_repeat = 100, ...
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
                all_frames = true ...
            );
            defaults.global = struct( ...
                TIA_gain = 1e4 ...
            );

            defaults.SampleDCSeq.self = struct( ...
                skip_init_shutdown = true, ... % Skip SMU init and shutdown (set true when used as sub-mode)
                Channels    = [1,6,7,8,9], ...   % forcing channels
                ChannelNames= {{'WL', 'BL', 'BLB', 'DD', 'GND'}}, ...
                Types = 'VVVVV', ...
                Values = [] ... % sequence values
            );
            defaults.SampleDCSeq.ReadChannels.self = struct( ...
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
        function obj = SampleAfterWrite(b15, scope, overrides, pathArray, logger)
            % CONSTRUCTOR: Handles Configuration Phase.
            % The logic runs once when the object is created.
            obj@TestModes.BaseMode(b15, scope, overrides, pathArray, logger);

            % Calculate some parameters
            P = obj.getParam();

            P.set( ...
                horizontal_scale = P.horizontal_window / 10, ... % Seconds per division
                record_length = P.horizontal_window * P.sample_rate ...
            );

            P_DC = obj.getParam('SampleDCSeq');
            P_DC.set(Values = P.VDD * P.Value_sequences)

            % Pulse generator instance
            testName = ['TestModes.', P.pulseGeneratorMode];
            obj.PulseGenerator = feval(testName, b15, scope, obj.Params, ...
                obj.getFullPath());
            obj.DCWriter = TestModes.SampleDCSeq(b15, scope, obj.Params, ...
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
            P_read = obj.DCWriter.ReadMode.getParam();

            % Initialize ADC type, integration time, measurement ranges, and filter
            % Handles: AAD, CMM, CN, RI, FL, AIT, AZ
            % Maybe you want to initialize ahead in other testModes            
            obj.B1500.initialize_SMU(P_DC.Channels(P_DC.Channels > 1 & P_DC.Channels < 100), P_read.toStruct());

            % Optional: apply DC gate voltage via SPGU
            if min(P_DC.Channels) <= 2
                obj.B1500.initialize_SPGU(P_read.toStruct());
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

            % Start Measurement
            obj.Scope.start();

            for seqIdx = 1: P.seq_repeat
                obj.DCWriter.run();
                obj.PulseGenerator.run();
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
