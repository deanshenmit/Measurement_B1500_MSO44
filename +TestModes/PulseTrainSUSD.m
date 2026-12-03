classdef PulseTrainSUSD < TestModes.PulseGenerator
    % Send a pulse train with alternating polarities using SPGU
    %{
    PHYSICAL EXPERIMENT
      "Set-Up / Set-Down" pulse train. Uses the SPGU's 3-level mode
      (SPM 1,3) to interleave a positive pulse from source 1 and a
      negative pulse from source 2 within each period:
          [t_aux] up-pulse → [t_delay] dn-pulse → idle to t_period.
      Repeats `burst` times. Common driver for memristor potentiation/
      depression sequences.

    INPUTS (.self)
      mode      'PG'        SPGU mode (PG, no ALWG).
      loadZ     1e6         load resistance (Ω).
      V_up      2           up pulse amplitude (V).
      V_dn     -2           down pulse amplitude (V).
      t_pulse   20e-6       plateau time of each pulse (s).
      t_edge    20e-6       rise/fall time (s).
      t_period  500e-6      total period (s); must accommodate both pulses.
      t_delay   250e-6      delay between up and down pulses (s).
      t_aux     50e-6       initial pre-delay before up pulse (s).
      burst     1e2         number of (up+dn) pairs to fire.
      trigger_state 0       SPGU trigger output (0 disabled).

    OUTPUT TREE
      None (action mode; just emits pulses).

    PLOTS
      None.
    %}

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                mode = 'PG', ...
                loadZ = 1e6, ...
                V_up    = 3, ...  %V % Pulse voltages
                V_dn    = -3, ...  %V % Pulse voltages
                t_pulse = 4e-6, ...
                t_edge  = 4e-6, ...
                t_period = 40e-6, ...
                t_delay = 22e-6, ...
                t_aux = 2e-6, ...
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
            obj.B1500.write(sprintf('SPM 1, 3'));
            % SPM chnum, mode
            % mode: 0- DC voltage output 1- 2 level pulse using source 1
            % ... 2- 2 level pulse using source 2
            % ... 3- 3 level pulse using both sources
            
            %% Define the pulse timing
            obj.B1500.write(sprintf('SPT 1, 1, %g, %g, %g', P.t_aux, ...
                P.t_pulse + P.t_edge, P.t_edge*0.8));
            obj.B1500.write(sprintf('SPT 1, 2, %g, %g, %g', P.t_aux + ...
                P.t_delay, P.t_pulse + P.t_edge, P.t_edge*0.8));
            % SPT chnum, src, delay, width, leading[,trailing]
            
            %% Define the pulse voltage
            obj.B1500.write(sprintf('SPV 1, 1, %g, %g', ...
                (P.V_up + P.V_dn) / 2, P.V_up));
            obj.B1500.write(sprintf('SPV 1, 2, 0, %g', ...
                (-P.V_up + P.V_dn) / 2));
            % SPV chnum, src,base[,peak]
        end

        function obj = PulseTrainSUSD(varargin)
            % CONSTRUCTOR: Directly inherited from parent
            obj@TestModes.PulseGenerator(varargin{:});
        end
    end
end