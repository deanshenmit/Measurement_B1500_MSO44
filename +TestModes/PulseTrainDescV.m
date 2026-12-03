classdef PulseTrainDescV < TestModes.PulseTrainALWG
    % Send a pulse train with alternating polarities and descending voltage using ALWG
    %{
    PHYSICAL EXPERIMENT
      Alternating polarity pulse train where each successive (up, dn)
      pulse pair has its amplitude reduced by desc_V_step toward the
      global base voltage. After exhausting the descent, optionally
      inserts pre-pulse / measurement-window / back-pulse segments
      (skip_meas=false) to characterize device retention/relaxation
      between pulse bursts. Used for symmetric memristor pulse-conditioning
      protocols.

    KEY INPUTS (.self)
      Pulse-train shape:
        desc_V_up_start  2.8 / desc_V_dn_start -3.2   starting pair (V).
        V_rest           NaN (defaults to mid-pair) global base (V).
        desc_V_step      0.2   amplitude decrement per pair (V).
        desc_t_pulse     10e-6 plateau time (s).
        desc_t_edge      10e-6 rise/fall (s).
        desc_t_period    100e-6 period (s).
        desc_t_delay     50e-6 in-period pre-delay (s).
      Optional measurement window (skip_meas=false):
        V_pre / no_pre / t_pre        pre-pulse (V, count, total s).
        V_meas / no_meas / t_meas     held during measurement.
        V_back / no_back / t_back     back-pulse (V, count, total s).
        meas_t_period / back_t_period repeat periods inside meas/back.
        t_aux                         transition slack between segments.
      Sequence framing:
        t_sequence 55e-3       full sequence duration (s).
        trigger_state 0        SPGU trigger output config.
        repeat 1000            outer replays.

    OUTPUT TREE / PLOTS
      None (action mode; descended-pulse train emitted).

    GOTCHAS
      - With skip_meas=true the measurement-window slot collapses into a
        single inter-burst gap of length (t_meas + t_back).
      - The descending loop hard-caps at 1000 patterns to prevent runaway
        WaveformDef growth if desc_V_step is misset.
    %}

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                loadZ           = 1e6, ...
                desc_V_up_start = 2.8, ...  %V % Pulse voltages
                desc_V_dn_start = -3.2, ...
                V_rest          = NaN, ...
                desc_V_step     = 0.2, ...  %V % Pulse voltages
                desc_t_pulse    = 10e-6, ...
                desc_t_edge     = 10e-6, ...
                desc_t_period   = 100e-6, ...
                desc_t_delay    = 50e-6, ...
                skip_meas       = true, ...
                V_pre           = NaN, ...
                V_meas          = -0.2, ...  %V % Pulse voltages
                V_back          = 1.87, ...  %V % Pulse voltages
                t_pulse         = 10e-6, ...
                t_edge          = 10e-6, ...
                t_pre           = 200e-6, ...
                t_meas          = 35e-3, ...
                t_aux           = 50e-6, ... 
                t_back          = 200e-6, ...
                meas_t_period   = 200e-6, ...
                back_t_period   = 100e-6, ...
                no_pre          = 1, ...
                no_meas         = 1, ...
                no_back         = 1, ...
                t_sequence      = 55e-3, ... % t_meas included no matter skip_meas
                trigger_state   = 0, ...
                repeat          = 1e3 ...
            );
            
        end
    end

    methods (Access = protected)
    
        % Constructs the WaveformDef structure using parameters from obj.Params
        function define_waveform(obj)
            obj.WaveformDef = struct();
            P = obj.getParam();
            if isprop(P, 'V_rest') && ~isempty(P.V_rest) && ~isnan(P.V_rest)
                globalBase = P.V_rest;
            else
                globalBase = (P.desc_V_up_start + P.desc_V_dn_start) / 2;
            end
            
            startIdx = 2;
            if P.skip_meas
                obj.WaveformDef(startIdx).t_group_gap = P.t_meas + P.t_back;
            else
                pIdx = startIdx;
                
                t_head = 0;
                if isprop(P, 'V_pre') && ~isempty(P.V_pre) && ~isnan(P.V_pre) && ...
                    isprop(P, 'no_pre') && ~isempty(P.no_pre) && P.no_pre > 0
                    obj.WaveformDef(pIdx).V_peak = P.V_pre;
                    obj.WaveformDef(pIdx).repeat = P.no_pre;
                    obj.WaveformDef(pIdx).t_period = P.t_aux + P.t_pulse + P.t_edge * 2;
                    obj.WaveformDef(pIdx).t_delay = P.t_aux;
                    obj.WaveformDef(pIdx + 1).t_delay = 0;
                    t_head = P.t_pre + P.t_pulse + P.t_edge * 2;
                    obj.WaveformDef(pIdx + 1).t_group_gap = t_head;
                    pIdx = pIdx + 1;
                else
                    P.t_pre =  0;
                    obj.WaveformDef(pIdx).t_delay = P.t_aux;
                end

                obj.WaveformDef(pIdx).V_peak = P.V_meas;
                obj.WaveformDef(pIdx).repeat = P.no_meas;
                obj.WaveformDef(pIdx).t_period = P.meas_t_period;
                obj.WaveformDef(pIdx + 1).t_group_gap = P.t_meas - t_head - P.t_aux;
                pIdx = pIdx + 1;

                obj.WaveformDef(pIdx).V_peak = P.V_back;
                obj.WaveformDef(pIdx).repeat = P.no_back;
                obj.WaveformDef(pIdx).t_period = P.back_t_period;
                obj.WaveformDef(pIdx).t_delay = 0;
                obj.WaveformDef(pIdx + 1).t_group_gap = P.t_back;

                [obj.WaveformDef(startIdx:pIdx).t_rise] = deal(P.t_edge);
                [obj.WaveformDef(startIdx:pIdx).t_plateau] = deal(P.t_pulse);
                startIdx = pIdx + 1;
            end

            V_up = P.desc_V_up_start;
            V_dn = P.desc_V_dn_start;
            direction = sign(V_up - V_dn);
            V_up_step = P.desc_V_step * (V_up - globalBase) / abs(V_up - V_dn) * 2;
            V_dn_step = P.desc_V_step * (V_dn - globalBase) / abs(V_up - V_dn) * 2;
            pIdx = startIdx;
            while (V_up-V_dn) * direction > 0 && pIdx < 1000
                obj.WaveformDef(pIdx).V_peak = V_up;
                obj.WaveformDef(pIdx + 1).V_peak = V_dn;
                pIdx = pIdx + 2;
                V_up = V_up - V_up_step;
                V_dn = V_dn - V_dn_step;
            end       
            [obj.WaveformDef.V_base] = deal(globalBase);
            [obj.WaveformDef(startIdx: pIdx - 1).repeat] = deal(1);
            [obj.WaveformDef(startIdx: pIdx - 1).t_rise] = deal(P.desc_t_edge);
            [obj.WaveformDef(startIdx: pIdx - 1).t_plateau] = deal(P.desc_t_pulse);
            [obj.WaveformDef(startIdx: pIdx - 1).t_period] = deal(P.desc_t_period - 200e-9);
            [obj.WaveformDef(startIdx: pIdx - 1).t_delay] = deal(P.desc_t_delay);
            [obj.WaveformDef(startIdx + 1: pIdx - 1).t_group_gap] = deal(P.desc_t_period);
            obj.WaveformDef(1).t_sequence = P.t_sequence;
        end
    end

    methods
        function obj = PulseTrainDescV(varargin)
            % CONSTRUCTOR: Directly inherited from parent
            obj@TestModes.PulseTrainALWG(varargin{:});
        end
    end
end