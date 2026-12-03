classdef PulseTriangular < TestModes.PulseTrainMixALWG
    % Pulse train with triangular wave
    %{
    PHYSICAL EXPERIMENT
      Pure triangular voltage waveform burst (type 3 in PulseTrainMixALWG)
      from V_base up to V_sweep and back down to V_base, repeated `burst`
      times at frequency_sweep. Used as a CV / hysteresis-loop probe.

    INPUTS (.self)
      loadZ 1e6
      burst 100              triangular periods per call.
      repeat 1               sequence-level replays.
      trigger_state 3        trigger at start of every ALWG pattern
                              (so each triangle is markers).
      V_base 0 / V_sweep 3   starting bias and peak voltages (V).
      t_delay_sweep 0
      frequency_sweep 1e5    triangle frequency (Hz).
      t_group_gap_sweep 0
      t_period_sweep 0       0 = derived automatically.

    OUTPUT TREE / PLOTS
      None (action mode). Use SampleVoltage / SampleWaveform with
      pulseGeneratorMode='PulseTriangular' to capture the device V or I.
    %}

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                loadZ               = 1e6, ...
                burst               = 100, ...
                repeat              = 1, ... % sequence repeat
                trigger_state       = 3, ... % if outputing trigger signal to oscilloscope
                                    ... % 0 trigger output disabled.
                                    ... % 1 Output trigger signals synchronized to the pulses (PG mode), or to the start of the ALWG sequence.
                                    ... % 2 Output a trigger when the ALWG pattern changes, or at start of the first pattern.
                                    ... % 3 Output triggers at the start of every ALWG pattern.            
                ...
                V_base              =  0, ...  %V
                V_sweep        =  3, ...  %V
                ...
                t_delay_sweep       = 0, ...
                frequency_sweep     = 1e5, ...
                t_group_gap_sweep   = 0, ... % cap at 50e-9 when < 100e-9 or < 50e-9 (1st pattern)
                t_period_sweep      = 0 ... % 0 means default
            );
            
        end
    end

    methods (Access = protected)
    
        % Constructs the WaveformDef structure using parameters from obj.Params
        function define_waveform(obj)
            obj.WaveformDef = struct();
            P = obj.getParam();
            obj.WaveformDef.type = 3;
            obj.WaveformDef.repeat = P.burst;
            obj.WaveformDef.V_base = P.V_base;
            obj.WaveformDef.V_valley = P.V_sweep;
            obj.WaveformDef.t_delay = P.t_delay_sweep;
            obj.WaveformDef.frequency = P.frequency_sweep;
            obj.WaveformDef.t_period = P.t_period_sweep;
            obj.WaveformDef.t_group_gap = P.t_group_gap_sweep;

        end
    end

    methods
        function obj = PulseTriangular(varargin)
            % CONSTRUCTOR: Directly inherited from parent
            obj@TestModes.PulseTrainMixALWG(varargin{:});
        end
    end
end