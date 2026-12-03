classdef PulseTrainMUMD < TestModes.PulseTrainALWG
    % Send a pulse train with alternating polarities in groups using ALWG
    %{
    PHYSICAL EXPERIMENT
      MUMD = "Multiple Up, Multiple Down". Generates a pulse train of
      `no_up` positive pulses (V_up), then a peak_pause gap, then `no_dn`
      negative pulses (V_dn), and pads to t_sequence with idle. Replays
      the sequence `repeat` times. Modern ALWG-based replacement for
      PulseTrainMUMDbase.

    INPUTS (.self)
      mode 'PG'           SPGU operating mode override (typically left
                          'PG'; PulseTrainALWG forces 'ALWG' internally).
      loadZ 1e6           load resistance (Ω).
      V_up 2 / V_dn -2    pulse plateau voltages (V).
      t_pulse 20e-6       pulse plateau time (s).
      t_edge 20e-6        rise/fall edge time (s).
      t_aux 0             pre-delay before first pulse (s).
      t_period 100e-6     period inside each burst (s).
      t_sequence 5.1e-3   total sequence duration (s).
      no_up 24 / no_dn 24 number of pulses in each burst.
      peak_pause          gap between up/dn bursts (defaults to t_period).
      trigger_state 0     SPGU trigger output config.
      repeat 100          how many times to play the whole sequence.

    OUTPUT TREE / PLOTS
      None (action mode).
    %}

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                mode = 'PG', ...
                loadZ = 1e6, ...
                V_up    = 2, ...  %V % Pulse voltages
                V_dn    = -2, ...  %V % Pulse voltages
                t_pulse = 20e-6, ...
                t_edge  = 20e-6, ...
                t_aux   = 0, ...
                t_period = 100e-6, ...
                t_sequence = 5.1e-3, ...
                no_up = 24, ...
                no_dn = 24, ...
                trigger_state = 0, ...
                repeat = 1e2 ...
            );
            
            defaults.self.peak_pause = defaults.self.t_period;
        end
    end

    methods (Access = protected)
    
        % Constructs the WaveformDef structure using parameters from obj.Params
        function define_waveform(obj)
            P = obj.getParam();
            obj.WaveformDef = struct();
            obj.WaveformDef(2).V_peak = P.V_up;
            obj.WaveformDef(2).repeat = P.no_up;
            obj.WaveformDef(3).V_peak = P.V_dn;
            obj.WaveformDef(3).repeat = P.no_dn;
            [obj.WaveformDef.V_base] = deal(0);
            [obj.WaveformDef.t_rise] = deal(P.t_edge);
            [obj.WaveformDef.t_plateau] = deal(P.t_pulse);
            [obj.WaveformDef.t_period] = deal(P.t_period);
            [obj.WaveformDef.t_delay] = deal(P.t_aux);
            obj.WaveformDef(3).t_group_gap = P.peak_pause + P.t_period;
            obj.WaveformDef(1).t_sequence = P.t_sequence;
        end
    end

    methods
        function obj = PulseTrainMUMD(varargin)
            % CONSTRUCTOR: Directly inherited from parent
            obj@TestModes.PulseTrainALWG(varargin{:});
        end
    end
end