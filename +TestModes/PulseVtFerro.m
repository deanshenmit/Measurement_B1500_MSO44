classdef PulseVtFerro < TestModes.PulseTrainMixALWG
    % Pulse train with repeating bipolar pulses, a single pulse with varying voltage and time, and measurement triangular sweeping
    %{
    PHYSICAL EXPERIMENT
      Ferroelectric voltage-time (V,t) characterization. For each row
      (V_pulse, t_pulse) of VtList, emit three back-to-back ALWG patterns:
        1. Bipolar conditioning train (type 2; bipolar_repeat copies).
        2. ONE single trapezoid pulse with the row's (V, t) → device sees
           the (voltage, time) point under test.
        3. Triangular measurement sweep (type 3; 2 cycles).
      The full sequence repeats `repeat` times. ALWG-encoded; relies on
      PulseTrainMixALWG's pattern types 1, 2, 3.

    INPUTS (.self)
      loadZ 46.5 (Ω)             matched-load (often 50 Ω scope input).
      VtList [N x 2]             rows = (V_pulse, t_pulse) test points.
      bipolar_repeat 1000        cycling pulses per (V,t) row.
      repeat 1                   sequence-level replay count.
      trigger_state 0            SPGU trigger output config.
      V_base / V_peak_bipolar / V_valley_bipolar / V_valley_sweep
                                  voltages of the three sub-shapes.
      t_pulse1_bipolar/t_pulse2_bipolar/t_edge_*/t_delay_*/t_period_*
                                  per-shape timings (s).
      frequency_sweep 1e7        triangular sweep frequency (Hz).
      t_group_gap_*              inter-pattern gaps (s; 0 = minimal).

    OUTPUT TREE / PLOTS
      None (action mode; emits the pulse train. Pair with
      MeasurePulseFerro to capture device response.)
    %}

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                loadZ               = 46.5, ...
                VtList  = [
                    1,1e-8;
                    2,1e-8;
                    3,1e-8;
                    1,1e-7;
                    2,1e-7;
                    3,1e-7
                ], ...      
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
                V_valley_sweep  =  0, ...  %V
                ...
                t_pulse1_bipolar = 20e-9, ...
                t_pulse2_bipolar = 20e-9, ...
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
                obj.WaveformDef(3*idx-1).repeat = 1;
                obj.WaveformDef(3*idx-1).V_base = P.V_base;
                obj.WaveformDef(3*idx-1).V_peak = P.VtList(idx, 1);
                obj.WaveformDef(3*idx-1).t_delay = P.t_delay_pulse;
                obj.WaveformDef(3*idx-1).t_edge = P.t_edge_pulse;
                obj.WaveformDef(3*idx-1).t_pulse = P.VtList(idx, 2);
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
        function obj = PulseVtFerro(varargin)
            % CONSTRUCTOR: Directly inherited from parent
            obj@TestModes.PulseTrainMixALWG(varargin{:});
        end
    end
end