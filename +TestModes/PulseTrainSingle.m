classdef PulseTrainSingle < TestModes.PulseGenerator
    % Apply one SPGU pulse burst
    %{
    PHYSICAL EXPERIMENT
      Single-polarity 2-level SPGU pulse train (SPM 1,1). Sets V_base
      between pulses, V_pulse during the plateau, and repeats `burst`
      times at t_period spacing. Use when you want N identical pulses
      (no alternating polarity).

    INPUTS (.self)
      mode      'PG'      SPGU mode.
      loadZ     1e6       load impedance (Ω).
      V_pulse   2         plateau voltage (V).
      V_base    0         baseline voltage (V).
      t_pulse   20e-6     plateau time (s).
      t_edge    20e-6     rise/fall time (s).
      t_period  500e-6    period (s).
      t_aux     50e-6     pre-delay before first pulse (s).
      burst     1e2       number of pulses.
      trigger_state 0     SPGU trigger output config.

    OUTPUT TREE / PLOTS
      None (action mode).
    %}

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                mode = 'PG', ...
                loadZ = 1e6, ...
                V_pulse    = 2, ...  %V % Pulse voltages
                V_base     = 0, ...
                t_pulse = 20e-6, ...
                t_edge  = 20e-6, ...
                t_period = 500e-6, ...
                t_aux = 50e-6, ...
                burst = 1e2, ...
                trigger_state = 0 ...
            );
            
        end
    end

    methods
        function pattern(obj)

            P = obj.getParam();

            %% Set operating mode of SPGU
            obj.B1500.write(sprintf('SPRM 1,%g', P.burst));
            % SPRM mode[,condition]
            % mode: 0- Free Run, 1- Count, 2- Duration
            % condition: Number of counts or total duration depending on mode

            %% Set pulse period
            obj.B1500.write(sprintf('SPPER %g',P.t_period));
            % SPPER period
            
            %% Set pulse mode
            obj.B1500.write(sprintf('SPM 1, 1'));
            % SPM chnum, mode
            % mode: 0- DC voltage output 1- 2 level pulse using source 1
            % ... 2- 2 level pulse using source 2
            % ... 3- 3 level pulse using both sources
            
            %% Define the pulse timing
            obj.B1500.write(sprintf('SPT 1, 1, %g, %g, %g', P.t_aux, ...
                P.t_pulse + P.t_edge, P.t_edge*0.8));
            % SPT chnum, src, delay, width, leading[,trailing]
            
            %% Define the pulse voltage
            obj.B1500.write(sprintf('SPV 1, 1, %g, %g', ...
                P.V_base,P.V_pulse));
            % SPV chnum, src,base[,peak]
        end

        function obj = PulseTrainSingle(varargin)
            % CONSTRUCTOR: Directly inherited from parent
            obj@TestModes.PulseGenerator(varargin{:});
        end
    end
end