classdef MeasurePulseFerro < TestModes.BaseMode
    % Measurement under different pulse trains for ferroelectrics
    %{
    PHYSICAL EXPERIMENT
      Wrapper that bias-clamps the device (D = V_DS, S = GND on B1500
      SMU) and runs a chosen ferroelectric pulse train (default
      PulseVtFerro). The B1500 measures the resulting current (the
      pulse train itself drives the gate / top electrode via SPGU); no
      scope is required for this mode. Pair with SampleWaveform /
      SampleVoltage if you need scope captures of the pulse output.

    INPUTS (.self)
      pulseGeneratorMode 'PulseVtFerro'   pick ferroelectric pulse mode:
                                         PulseVtFerro / PulseBurstFerro /
                                         PulseEnduranceFerro / PulseTriangular.
      ADC*/IComp/IRange/VRange            B1500 SMU init.
      V_DS 0.1                            DC bias on D during pulsing (V).
      .global S, D                        terminal map.
      .PulseVtFerro.self / .PulseEnduranceFerro.self
                                          per-mode pass-through defaults
                                          (see those modes' payloads).

    OUTPUT TREE
      No fields written at this level — all data lives under the
      sub-pulse-mode result node. Use Logger.Results.<this>.<sub>.self
      for the pulse-mode-specific output (most ferroelectric pulse modes
      currently emit only the train, no Results — extend them or use
      SampleVoltage/SampleWaveform alongside if you need traces).

    PLOTS
      None at this level.
    %}

    properties
        PulseGenerator
    end

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                pulseGeneratorMode = 'PulseVtFerro', ...
                ADCIntMode  = 2, ...     % 0 - Auto, 1 - Manual, 2 - PLC
                ADCFactor   = 3, ...     % integration time coefficient (PLC N)
                IComp       = 2e-3, ...  % A, current compliance
                ...VComp       = 5, ...     % V, voltage compliance
                IRange      = 0, ...     % current range (0 = auto, 15 = 10uA)
                VRange      = 0, ...    % voltage range code (unit 0.1V)
                V_DS        = 0.1 ...
                ...readDelay   = 0, ...     % s, delay before first sample
                ...sampleRate  = 0.05, ...     % s, sampling interval
                ...readSamples = 20 ...     % number of samples per read
            );
            defaults.global = struct( ...
                S = 6, ...
                D = 7 ...
            );

            defaults.PulseEnduranceFerro.self = struct( ...
                pulse_repeats       = reshape([10.^(0:3); 3*10.^(0:3)],1,[]), ...
                sweep_repeat        =  3, ...
                V_peak_pulse        =  3, ...  %V
                V_valley_pulse      =  -3, ...  %V
                V_peak_sweep        =  3, ...  %V
                V_valley_sweep      =  -3, ...  %V
                t_pulse1            = 20e-9, ...
                t_pulse2            = 20e-9, ...
                t_edge              = 10e-9, ...
                t_delay_pulse       = 0, ...
                t_delay_sweep       = 0, ...
                frequency_sweep     = 1e5 ...
            );

            defaults.PulseVtFerro.self = struct( ...
                VtList  = [
                    1,1e-8;
                    2,1e-8;
                    3,1e-8;
                    1,1e-7;
                    2,1e-7;
                    3,1e-7
                ], ...      
                bipolar_repeat      = 1000, ...      
                V_base  =  0, ...  %V
                V_peak_bipolar  =  0, ...  %V
                V_valley_bipolar  =  0, ...  %V
                V_valley_sweep  =  0, ...  %V
                t_pulse1_bipolar = 20e-9, ...
                t_pulse2_bipolar = 20e-9, ...
                t_edge_bipolar  = 10e-9, ...
                t_edge_pulse  = 10e-9, ...
                t_delay_bipolar  = 0, ...
                t_delay_pulse  = 0, ...
                t_delay_sweep  = 0, ...
                frequency_sweep = 1e7 ...
            );
        end
    end

    methods
        function obj = MeasurePulseFerro(b15, scope, overrides, pathArray, logger)
            % CONSTRUCTOR: Handles Configuration Phase.
            % The logic runs once when the object is created.
            obj@TestModes.BaseMode(b15, scope, overrides, pathArray, logger);

            P = obj.getParam();

            % Pulse generator instance
            testName = ['TestModes.', P.pulseGeneratorMode];
            obj.PulseGenerator = feval(testName, b15, scope, obj.Params, ...
                obj.getFullPath());
        end
    end

    methods (Access = protected)
        function runExp(obj)
            % RUN Execution loop
            [P,G] = obj.getParam();

            obj.B1500.initialize_SMU([G.S, G.D], P.toStruct());

            %% Sets D to V_DS and S to GND
            obj.B1500.write(sprintf('DV %g,%g,%g,%g', G.D, P.VRange, P.V_DS, P.IComp));
            obj.B1500.write(sprintf('DV %g,%g,0,%g', G.S, P.VRange, P.IComp));
            % DV chnum, vrange, voltage[,Icomp[,comp_polarity[,irange]]]
            % vrange: 0-auto ranging
            % comp_polarity: 0-auto (same polarity as voltage), 1-uses Icomp specified

            obj.PulseGenerator.run();
            
            obj.B1500.smooth_zero(1, G.D);
            obj.B1500.shutdown(true);

        end
    end
end

