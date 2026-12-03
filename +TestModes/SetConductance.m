classdef SetConductance < TestModes.BaseMode
    % Iteratively pulse device to reach a target conductance
    %{
    PHYSICAL EXPERIMENT
      Adaptive bisection that drives the device conductance to setTarget
      ± setTolerance using fixed reset-pulse voltages (V_up / V_dn,
      independent of any outer pulse experiment). Outer loop continues
      until |G - target|/target < setTolerance*2; inner loop refines to
      < setTolerance/2 then settles for setPause seconds and re-checks.
      Pulse width is adaptive: doubles if last step made <50% progress,
      halves on overshoot (capped by t_cap). Used as a pre-step to
      normalize device state before any retention / endurance experiment.

    INPUTS (.self)
      setTarget 8e-8         target conductance (S).
      setTolerance 0.2       fractional tolerance.
      setPause 2             post-convergence settle (s).
      t_pulse_reset 20e-3    initial pulse width per outer iter (s).
      t_cap 200e-3           max adaptive pulse width (s).
      .global S, D           terminals.
      .ReadOnce.self         conductance-read sub-mode params.
      .PulseOnce.self        reset-pulse sub-mode params.

    OUTPUT TREE
      currentG    [K x 1]    every G read during convergence (S).
      finalG      scalar     last G after settle (S).

    PLOTS
      None (NoFig=true).
    %}

    properties
        ReadMode   % ReadOnce sub-mode for conductance measurement
        PulseMode  % PulseOnceSUSD sub-mode (isolated Params)
    end

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                setTarget     = 8e-8, ...   % S, target conductance
                setTolerance  = 0.2, ...   % fractional tolerance (e.g., 0.02 = 2%)
                setPause      = 2, ...      % s, settle pause after inner convergence
                t_pulse_reset = 20e-3, ...   % s, initial pulse width for each outer iteration
                t_cap         = 200e-3 ...  % s, maximum allowed adaptive pulse width
                );
            defaults.global = struct( ...
                S = 7, ...
                D = 6 ...
            );
            % ReadOnce sub-mode defaults 
            defaults.ReadOnce.self = struct( ...
                ADCIntMode  = 2, ...
                ADCFactor   = 10, ...
                IComp       = 2e-3, ...
                IRange      = 0, ...
                VRange      = 11, ...
                VRead       = -0.05, ...
                readDelay   = 0, ...
                sampleRate  = 0.2, ...
                readSamples = 1, ...
                Vg_read     = NaN, ...
                loadZ       = 1e6 ...
            );

            % PulseOnce sub-mode defaults 
            defaults.PulseOnce.self = struct( ...
                direction = 'up', ...
                V_up      = -2, ...      % V, up-pulse voltage for reset pulses
                V_dn      = 1.5, ...     % V, down-pulse voltage for reset pulses
                V_DS      = 0, ...        % V, drain voltage during pulsing
                IComp     = 2e-3, ...     % A, current compliance
                t_pulse   = 200e-3, ...   % s, pulse width
                t_rise    = 10e-3, ...    % s, pulse rise/fall time
                t_period  = 400e-3, ...   % s, pulse period
                burst     = 1, ...        % pulses per SPGU execution
                loadZ     = 1e6 ...       % Ohm, SPGU load impedance
            );
        end
    end

    methods
        function obj = SetConductance(b15, scope, overrides, pathArray, logger)
            obj@TestModes.BaseMode(b15, scope, overrides, pathArray, logger);
            obj.NoFig = true;

            % ReadMode and PulseMode shares obj.Params so user can configure read settings
            obj.ReadMode = TestModes.ReadOnce(b15, scope, obj.Params, ...
                obj.getFullPath());

            obj.PulseMode = TestModes.PulseOnce(b15, scope, obj.Params, ...
                obj.getFullPath());
        end
    end

    methods (Access = protected)
        function runExp(obj)
            P       = obj.getParam();
            P_pulse = obj.getParam('PulseOnce');
            R       = obj.getParam('ReadOnce');


            fprintf('Conductance setting started ...\n');

            % Initialization
            obj.B1500.initialize_SMU([R.Force_channel, ...
                R.Gnd_channels], R.toStruct());
            obj.B1500.initialize_SPGU(P_pulse.toStruct());


            G_val = obj.readG();
            obj.Results.set(currentG = G_val, finalG = NaN);

            while abs((G_val - P.setTarget) / P.setTarget) > P.setTolerance * 2

                % Reset adaptive pulse width at the start of each outer iteration
                Tp = P.t_pulse_reset;
                
                % Inner loop: converge to within half tolerance
                while abs((G_val - P.setTarget) / P.setTarget) > P.setTolerance / 2
                    if G_val > P.setTarget
                        Direction = 'dn';
                    else
                        Direction = 'up';
                    end
                    obj.PulseMode.update_parameter( ...
                        direction= Direction, ...
                        t_pulse  = Tp ...
                    );
                    obj.PulseMode.run();

                    G_old = G_val;
                    G_val = obj.readG();
                    obj.Results.currentG = [obj.Results.currentG; G_val];

                    fprintf('Before: %.3f uS\nAfter:  %.3f uS\n', ...
                        1e6*G_old, 1e6*G_val);

                    % Adaptive pulse width: double if progress is slow, halve if overshoot
                    ratio = (G_val - P.setTarget) / (G_old - P.setTarget);
                    if ratio > 0.5 && Tp < P.t_cap / 2
                        Tp  = 2 * Tp;
                    elseif ratio < -1
                        Tp  = Tp / 2;
                    end
                end

                % Settle pause and re-read to check outer tolerance
                pause(P.setPause);
                G_val = obj.readG();
                obj.Results.currentG = [obj.Results.currentG; G_val];
            end

            fprintf('Final conductance: %.3f uS\n', 1e6 * G_val);
            obj.Results.finalG = G_val;
        end
    end

    methods (Access = private)
        function G_val = readG(obj)
            % Run ReadOnce and return mean conductance across samples
            obj.ReadMode.run();
            G_val = mean(obj.ReadMode.Results.G);
        end
    end

end