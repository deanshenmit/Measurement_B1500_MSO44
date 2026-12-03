classdef PulseEnduranceFerro < TestModes.PulseTrainMixALWG
    % Pulse train with repeating bipolar pulses and measurement triangular sweeping
    %{
    PHYSICAL EXPERIMENT
      Endurance / cycling test on a ferroelectric device. For each entry
      pulse_repeats(idx) (default decade-spaced 1, 3, 10, 30, 100, ...,
      3000), emit:
        1. Bipolar pulse train of pulse_repeats(idx) copies (type 2).
        2. Full triangular sweep (type 4; sweep_repeat cycles).
      The cumulative cycle count grows logarithmically across the
      sequence so the operator sees PE-loops at progressively higher
      cycle counts on the scope, revealing endurance degradation.

    INPUTS (.self)
      loadZ 1e6
      pulse_repeats   reshape([10.^(0:3); 3*10.^(0:3)],1,[])  cycle ladder.
      sweep_repeat 3                  triangular cycles per measurement.
      repeat 1                        sequence-level replays.
      trigger_state 0
      V_base / V_peak_pulse / V_valley_pulse / V_peak_sweep / V_valley_sweep
      t_pulse1 / t_pulse2 / t_edge / t_delay_* / t_period_* / t_group_gap_*
      frequency_sweep 1e5

    OUTPUT TREE / PLOTS
      None (action mode; pair with MeasurePulseFerro for I/V capture).
    %}

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                loadZ               = 1e6, ...
                pulse_repeats       = reshape([10.^(0:3); 3*10.^(0:3)],1,[]), ...
                sweep_repeat        = 3, ...
                repeat              = 1, ... % sequence repeat
                trigger_state       = 0, ... % if outputing trigger signal to oscilloscope
                                    ... % 0 trigger output disabled.
                                    ... % 1 Output trigger signals synchronized to the pulses (PG mode), or to the start of the ALWG sequence.
                                    ... % 2 Output a trigger when the ALWG pattern changes, or at start of the first pattern.
                                    ... % 3 Output triggers at the start of every ALWG pattern.            
                ...
                V_base              =  0, ...  %V
                V_peak_pulse        =  3, ...  %V
                V_valley_pulse      =  -3, ...  %V
                V_peak_sweep        =  3, ...  %V
                V_valley_sweep      =  -3, ...  %V
                ...
                t_pulse1            = 20e-9, ...
                t_pulse2            = 20e-9, ...
                t_edge              = 10e-9, ...
                t_delay_pulse       = 0, ...
                t_delay_sweep       = 0, ...
                frequency_sweep     = 1e5, ...
                t_group_gap_pulse   = 0, ... % cap at 50e-9 when < 100e-9 or < 50e-9 (1st pattern)
                t_group_gap_sweep   = 0, ... % cap at 50e-9 when < 100e-9 or < 50e-9 (1st pattern)
                t_period_pulse      = 0, ... % 0 means default
                t_period_sweep      = 0 ... % 0 means default
            );
            
        end
    end

    methods (Access = protected)
    
        % Constructs the WaveformDef structure using parameters from obj.Params
        function define_waveform(obj)
            obj.WaveformDef = struct();
            P = obj.getParam();
            for idx = 1: numel(P.pulse_repeats)
                obj.WaveformDef(2*idx-1).type = 2;
                obj.WaveformDef(2*idx-1).repeat = P.pulse_repeats(idx);
                obj.WaveformDef(2*idx-1).V_base = P.V_base;
                obj.WaveformDef(2*idx-1).V_peak = P.V_peak_pulse;
                obj.WaveformDef(2*idx-1).V_valley = P.V_valley_pulse;
                obj.WaveformDef(2*idx-1).t_delay = P.t_delay_pulse;
                obj.WaveformDef(2*idx-1).t_edge = P.t_edge;
                obj.WaveformDef(2*idx-1).t_pulse1 = P.t_pulse1;
                obj.WaveformDef(2*idx-1).t_pulse2 = P.t_pulse2;
                obj.WaveformDef(2*idx-1).t_period = P.t_period_pulse;
                obj.WaveformDef(2*idx-1).t_group_gap = P.t_group_gap_pulse;
            
                obj.WaveformDef(2*idx).type = 4;
                obj.WaveformDef(2*idx).repeat = P.sweep_repeat;
                obj.WaveformDef(2*idx).V_base = P.V_base;
                obj.WaveformDef(2*idx).V_peak = P.V_peak_sweep;
                obj.WaveformDef(2*idx).V_valley = P.V_valley_sweep;
                obj.WaveformDef(2*idx).t_delay = P.t_delay_sweep;
                obj.WaveformDef(2*idx).frequency = P.frequency_sweep;
                obj.WaveformDef(2*idx).t_period = P.t_period_sweep;
                obj.WaveformDef(2*idx).t_group_gap = P.t_group_gap_sweep;
            end
        end
    end

    methods
        function obj = PulseEnduranceFerro(varargin)
            % CONSTRUCTOR: Directly inherited from parent
            obj@TestModes.PulseTrainMixALWG(varargin{:});
        end
    end
end