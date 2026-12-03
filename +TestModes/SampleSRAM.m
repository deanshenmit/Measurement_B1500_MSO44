classdef SampleSRAM < TestModes.BaseMode
    % Time sampling using fast frame mode on oscilloscope for SRAM cell
    %{
    PHYSICAL EXPERIMENT
      Two-stage SRAM cell characterization:
        1. SampleWhileWrite — drive the cell through a write/read DC
                              sequence (WL/BL/BLB/VDD/GND) while a
                              parallel pulse train is sampled by the
                              scope.
        2. SampleDCSeq      — hold the cell in each DC state from the
                              same Values matrix and read out via SMU.
      Both sub-modes share VDD: Values are auto-rescaled so max(Values)
      → VDD V on the cell.

    INPUTS (.self)
      VDD 1                supply voltage scaling for both sub-modes (V).
      .SampleWhileWrite.*  pass-throughs (channel layout, FastFrame, ...)
      .SampleDCSeq.*       DC sequence values + ReadChannels timing.

    DC SEQUENCE TABLE (rows = cycle states; columns = WL/BL/BLB/VDD/GND)
      The default 8x5 matrix charges, writes BLB, reads, writes BL, reads —
      a generic toggle test for one SRAM cell.

    OUTPUT TREE
      Logger.Results.SampleSRAM tree carries the SampleWhileWrite and
      SampleDCSeq results as nested children (under their respective
      sub-paths). No fields are added at the SampleSRAM level itself.

    PLOTS
      None at this level (sub-modes draw their own).
    %}

    properties
        SWWInst
        DCSampler
    end

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();

            defaults.self = struct( ...
                VDD = 1 ...
            );

            defaults.SampleWhileWrite.self = struct( ...
                seq_repeat = 10, ...
                max_burst = 5, ...
                chNames = {{'WL', 'BL',}}, ...
                vertical_scale = [1, 0.05], ...
                horizontal_window = 40e-6, ...
                sample_rate = 1.25e8, ...
                VDD = 1, ...
                ForceWait = 0.1, ...
                FastFrame_count = 10 ...
                );
            
            defaults.global = struct( ...
                TIA_gain = 1e4 ...
                );
            
            defaults.SampleWhileWrite.ForceDC.self = struct( ...
                skip_init_shutdown = true, ...
                Channels = [1, 6, 8, 7, 9] ...
                );
            
            defaults.SampleWhileWrite.PulseTrainSingle.self = struct( ...
                loadZ = 1e6, ...
                V_pulse = 1, ...
                V_base     = 0, ...
                t_pulse = 10e-6, ...
                t_edge = 1e-8, ...
                t_period = 50e-6, ...
                t_aux = 1e-6 ...
                );

            defaults.SampleDCSeq.self = struct( ...
                Channels = [1, 6, 8, 7, 9], ...
                ChannelNames = {{'WL', 'BL', 'BLB', 'VDD', 'GND'}}, ...
                Values = 1 * [ ...
                    0 0 1 1 0 % charge
                    1 0 1 1 0  % write BLB
                    0 0 1 1 0 % charge BLB
                    0 1 1 1 0 % charge read
                    0 1 0 1 0 % charge BL
                    1 1 0 1 0  % write BL
                    0 1 0 1 0 % charge BL
                    0 1 1 1 0 % charge read
                    ] ...
                );
            
            defaults.SampleDCSeq.ReadChannels.self = struct( ...
                ADCIntMode = 2, ...
                ADCFactor = 3, ...
                IRange = 16, ... % 10uA
                VRange = 50, ... % unit 0.1V
                readDelay = 0, ...
                sampleRate = 0.05, ...
                readSamples = 20 ...
                );

        end
    end
    
    methods
        function obj = SampleSRAM(b15, scope, overrides, pathArray, logger)
            % CONSTRUCTOR: Handles Configuration Phase.
            % The logic runs once when the object is created.
            obj@TestModes.BaseMode(b15, scope, overrides, pathArray, logger);

            P = obj.getParam();
            % P_SWW = obj.getParam('SampleWihleWrite');
            % P_Pulse = obj.getParam({'SampleWihleWrite','PulseTrainSingle'});
            P_DC = obj.getParam('SampleDCSeq');
            % P_SWW.set(VDD = P.VDD);
            % P_Pulse.set(V_pulse = P.VDD);
            VM = max(P_DC.Values(:));
            PV_new = P_DC.Values / VM * P.VDD;

            obj.SWWInst = TestModes.SampleWhileWrite(b15, scope, obj.Params, ...
                obj.getFullPath(), logger);
            obj.DCSampler = TestModes.SampleDCSeq(b15, scope, obj.Params, ...
                obj.getFullPath(), logger);
            obj.SWWInst.update_parameter(VDD = P.VDD);
            obj.DCSampler.update_parameter(Values = PV_new);
            obj.SWWInst.PulseGenerator.update_parameter(V_pulse = P.VDD);
        end
    end
    
    methods (Access = protected)
        function runExp(obj)
            % RUN Execution loop
            obj.SWWInst.run();
            obj.DCSampler.run();
        end
    end
end
