classdef PulseBurstFerro < TestModes.PulseTrainMixALWG
    % Pulse train with repeating bipolar pulses, a burst of trapedoiz pulses and measurement triangular sweeping
    %{
    PHYSICAL EXPERIMENT
      Sweep a "burst length" axis on a ferroelectric device. For each
      entry burstList(idx) the ALWG sequence emits:
        1. Bipolar conditioning train (type 2; bipolar_repeat copies).
        2. burstList(idx) trapezoid pulses (type 1) at (V_peak_pulse, t_pulse).
        3. Triangular measurement sweep (type 3; 2 cycles).
      Same construction style as PulseVtFerro but the variable axis is
      the unipolar burst count instead of (V, t) pairs.

    INPUTS (.self)
      loadZ 46.5
      burstList 1:100               unipolar burst counts to sweep.
      bipolar_repeat 1000           conditioning pulses per axis point.
      repeat 1                      sequence-level replays.
      trigger_state 0
      V_base / V_peak_bipolar / V_valley_bipolar / V_peak_pulse / V_valley_sweep
      t_pulse / t_pulse1_bipolar / t_pulse2_bipolar / t_edge_* / t_delay_* / t_period_*
      frequency_sweep 1e7
      t_group_gap_*

    OUTPUT TREE / PLOTS
      None (action mode).

    GOTCHA
      define_waveform iterates 'height(P.VtList)' (legacy from
      PulseVtFerro template) — but uses P.burstList for repeat counts.
      In practice both have the same length when the user fills VtList
      consistently with burstList; otherwise behavior depends on the
      shorter list.
    %}

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                loadZ               = 46.5, ...
                burstList           = 1:100, ...    
                bipolar_repeat      = 1000, ...
                repeat              = 1, ... % sequence repeat
                trigger_state       = 0, ... % if outputing trigger signal to oscilloscope
                                    ... % 0 trigger output disabled.
                                    ... % 1 Output trigger signals synchronized to the pulses (PG mode), or to the start of the ALWG sequence.
                                    ... % 2 Output a trigger when the ALWG pattern changes, or at start of the first pattern.
                                    ... % 3 Output triggers at the start of every ALWG pattern.            
                ...
                V_base  =  0, ...  %V
                V_peak_bipolar  =  0, ...  %V
                V_valley_bipolar  =  0, ...  %V
                V_peak_pulse  =  0.5, ...  %V
                V_valley_sweep  =  0, ...  %V
                ...
                t_pulse1_bipolar = 20e-9, ...
                t_pulse2_bipolar = 20e-9, ...
                t_pulse = 20e-9, ...
                t_edge_bipolar  = 10e-9, ...
                t_edge_pulse  = 10e-9, ...
                t_delay_bipolar  = 0, ...
                t_delay_pulse  = 0, ...
                t_delay_sweep  = 0, ...
                frequency_sweep = 1e7, ...
                t_group_gap_bipolar = 0.6, ...
                t_group_gap_pulse = 0, ... % cap at 50e-9 when < 100e-9 or < 50e-9 (1st pattern)
                t_group_gap_sweep = 0, ... % cap at 50e-9 when < 100e-9 or < 50e-9 (1st pattern)
                t_period_bipolar = 0, ... % 0 means default
                t_period_pulse = 0, ... % 0 means default
                t_period_sweep = 0 ... % 0 means default
            );
            
        end
    end

    methods (Access = protected)
    
        % Constructs the WaveformDef structure using parameters from obj.Params
        function define_waveform(obj)
            obj.WaveformDef = struct();
            P = obj.getParam();
            for idx = 1: height(P.VtList)
                obj.WaveformDef(3*idx-2).type = 2;
                obj.WaveformDef(3*idx-2).repeat = P.bipolar_repeat;
                obj.WaveformDef(3*idx-2).V_base = P.V_base;
                obj.WaveformDef(3*idx-2).V_peak = P.V_peak_bipolar;
                obj.WaveformDef(3*idx-2).V_valley = P.V_valley_bipolar;
                obj.WaveformDef(3*idx-2).t_delay = P.t_delay_bipolar;
                obj.WaveformDef(3*idx-2).t_edge = P.t_edge_bipolar;
                obj.WaveformDef(3*idx-2).t_pulse1 = P.t_pulse1_bipolar;
                obj.WaveformDef(3*idx-2).t_pulse2 = P.t_pulse2_bipolar;
                obj.WaveformDef(3*idx-2).t_period = P.t_period_bipolar;
                obj.WaveformDef(3*idx-2).t_group_gap = P.t_group_gap_bipolar;
            
                obj.WaveformDef(3*idx-1).type = 1;
                obj.WaveformDef(3*idx-1).repeat = P.burstList(idx);
                obj.WaveformDef(3*idx-1).V_base = P.V_base;
                obj.WaveformDef(3*idx-1).V_peak = P.V_peak_pulse;
                obj.WaveformDef(3*idx-1).t_delay = P.t_delay_pulse;
                obj.WaveformDef(3*idx-1).t_edge = P.t_edge_pulse;
                obj.WaveformDef(3*idx-1).t_pulse = P.t_pulse;
                obj.WaveformDef(3*idx-1).t_period = P.t_period_pulse;
                obj.WaveformDef(3*idx-1).t_group_gap = P.t_group_gap_pulse;
            
                obj.WaveformDef(3*idx).type = 3;
                obj.WaveformDef(3*idx).repeat = 2;
                obj.WaveformDef(3*idx).V_base = P.V_base;
                obj.WaveformDef(3*idx).V_valley = P.V_valley_sweep;
                obj.WaveformDef(3*idx).t_delay = P.t_delay_sweep;
                obj.WaveformDef(3*idx).frequency = P.frequency_sweep;
                obj.WaveformDef(3*idx).t_period = P.t_period_sweep;
                obj.WaveformDef(3*idx).t_group_gap = P.t_group_gap_sweep;
            end
        end
    end

    methods
        function obj = PulseBurstFerro(varargin)
            % CONSTRUCTOR: Directly inherited from parent
            obj@TestModes.PulseTrainMixALWG(varargin{:});
        end
    end
end