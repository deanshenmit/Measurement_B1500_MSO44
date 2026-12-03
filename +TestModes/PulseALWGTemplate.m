classdef (Abstract) PulseALWGTemplate < TestModes.PulseTrainALWG
    % Add description here and remove '(Abstract)' to show in Utils.ModeList.show()
    %{
    ============================================================================
    TEMPLATE — Copy this file when authoring a new ALWG-based pulse TestMode
    ============================================================================

    PURPOSE
      ALWG (Arbitrary Linear Waveform Generator) lets the B1500 SPGU
      emit user-defined trapezoid pulse trains stitched into a sequence
      of indexed "patterns". A subclass of PulseTrainALWG simply has to
      describe its pulse train in a struct array (obj.WaveformDef);
      the parent class translates that into the bit-packed ALWG payload
      and uploads it to the instrument.

    HOW TO USE THIS TEMPLATE
      1. Copy this file to +TestModes/<YourPulseMode>.m.
      2. Rename the class. Inherit from TestModes.PulseTrainALWG (or, for
         multi-pattern mixes, TestModes.PulseTrainMixALWG).
      3. Remove the `(Abstract)` attribute and replace the one-line
         summary with a physical description of the pulse train.
      4. Edit default_param_list so the parameters reflect YOUR pulse
         shape (voltages, edge times, plateau, period, repeats).
      5. Edit define_waveform to build obj.WaveformDef. Be physical:
         comment each field with units and a one-liner about what it
         maps to in the actual pulse train.

    THE WaveformDef CONTRACT (obj.WaveformDef is a struct array)
      Pattern index 1 is the "background pattern":
        .V_base       constant base voltage (V) between active pulses
        .t_sequence   total nominal sequence duration (s); the parent
                      class extends or pads with pattern-1 segments to
                      hit this duration.

      Pattern indices 2..N are "active patterns" — each a trapezoid
      pulse repeated in place:
        .V_peak       plateau voltage (V)
        .V_base       base voltage at start/end of each period (V)
        .t_rise       rising edge time (s); MUST be >= 1e-8 (B1500 limit)
        .t_fall       (optional) falling edge if different from t_rise
        .t_plateau    flat-top time (s)
        .t_period     period of one pulse (s);
                      t_delay + t_rise + t_plateau + t_fall <= t_period
        .t_delay      delay from start of period to start of rising edge
        .t_group_gap  gap from last pulse of previous pattern to first
                      pulse of THIS pattern; if smaller than the natural
                      transition (~ t_period(prev) - t_delay(prev) +
                      t_delay(this) + 100 ns), it is auto-bumped to a
                      safe minimum.
        .repeat       number of periods to emit before transitioning to
                      the next pattern.

    INDEX SEMANTICS — IMPORTANT
      Indices in WaveformDef (1, 2, 3, ...) are the same as the pattern
      indices the SPGU uses internally. The parent class uses them to
      assemble the ALWG payload and the per-pattern trigger configuration.

    SHARED PARAMETERS (inherited from PulseTrainALWG defaults)
      loadZ            estimated load resistance (Ω) — sent via SER.
      trigger_state    SPGU trigger output mode:
                         0 disabled
                         1 trigger sync'd to each pulse / start of seq
                         2 trigger only when ALWG pattern changes
                         3 trigger at start of every ALWG pattern
      repeat           how many times the WHOLE sequence repeats.

    PHYSICAL EXAMPLE
      A "set / reset" pulsing protocol with measurement gaps:
        defaults.self = struct(loadZ=1e6, trigger_state=1, repeat=100,
            V_set = 2.0, V_reset = -1.5, t_pulse = 1e-6,
            t_meas_gap = 100e-6, t_seq = 10e-3);
      In define_waveform, populate WaveformDef(1) with V_base=0,
      t_sequence=t_seq; WaveformDef(2) with V_peak=V_set; WaveformDef(3)
      with V_peak=V_reset, .t_group_gap = t_meas_gap.

    READ ALONGSIDE
      +TestModes/BaseMode.m payload         — generic test mode contract
      +TestModes/PulseTrainALWG.m            — parent (waveform encoder)
      +TestModes/PulseTrainMixALWG.m         — for mixing multiple modes
    %}

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                loadZ           = 1e6, ... % Estimated load resistance
                trigger_state   = 1, ... % 0 trigger output disabled.
                                     ... % 1 Output trigger signals synchronized to the pulses (PG mode), or to the start of the ALWG sequence.
                                     ... % 2 Output a trigger when the ALWG pattern changes, or at start of the first pattern.
                                     ... % 3 Output triggers at the start of every ALWG pattern.
                repeat          = 1e2, ... % Repeating times of the whole sequence
                ... % Add paramters shaping the pulse train below
                V1              = 0, ... % Add unit and description here
                V2              = 0, ... % Add unit and description here
                V3              = 0, ... % Add unit and description here
                ...
                t1              = 0, ... % Add unit and description here
                t2              = 0, ... % Add unit and description here
                t3              = 0  ... % Add unit and description here
                ...
            );
            
        end
    end

    methods (Access = protected)
    
        % Constructs the WaveformDef structure using parameters from obj.Params
        function define_waveform(obj)
            % For simplification, P is all the parameter
            P = obj.getParam();

            % Waveform definitions will be put into obj.WaveformDef
            obj.WaveformDef = struct();

            % The indices of obj.WaveformDef are aligned with B1500 pattern definition
            % obj.WaveformDef(1) stores the base voltages and the duration of a whole sequence
            % It will be used to generate a pattern of constant base voltage to fill the gaps between pulses
            obj.WaveformDef(1).V_base = P.V1; % default: 0
            % At the end the sequence, the pattern 1 will also be used to filled to make sure t_sequence is reached
            obj.WaveformDef(1).t_sequence = P.t1;

            % For obj.WaveformDef(2+), they correspond to patterns with some repeatition of the same trapezoid pulse
            % V_peak: voltage at pulse plateau
            obj.WaveformDef(2).V_peak = P.V2; % default: 0
            obj.WaveformDef(3).V_peak = P.V3; % default: 0

            % You can use [] and deal to simplify when assigning the same value to multiple patterns
            % repeat: number of periods you want to repeat before the next pattern
            [obj.WaveformDef(2:3).repeat] = deal(1); % default: 1

            % V_base: base voltage before and after the pulse
            [obj.WaveformDef(2:3).V_base] = deal(P.V1); % default: 0

            % t_rise: time of pulse rising (and falling) edge
            % minimum 1e-8
            [obj.WaveformDef(2:3).t_rise] = deal(1e-8);

            % t_fall: time of pulse falling edge if different from rising
            % [obj.WaveformDef(2:3).t_fall] = deal(1e-8);

            % t_plateau: time of pulse plateau
            [obj.WaveformDef(2:3).t_plateau] = deal(P.t2);

            % t_period: time of the period for repeatition
            [obj.WaveformDef(2:3).t_period] = deal(P.t2 * 2 + 2e-8);

            % t_delay: time before the start of rising in each period
            % t_delay + t_rise + t_plateau + t_fall <= t_period
            [obj.WaveformDef(2:3).t_delay] = deal(0); % default: 0

            % t_group_gap: time between the start of rising of the last pulse of
            % previous pattern and the start of rising of the first pulse of this pattern
            % When t_group_gap <= t_period(last) - t_delay(last) + t_delay(this) + 100 ns
            % t_group_gap will be set to default as t_period(last) - t_delay(last) + t_delay(this) + 50 ns
            % which is the minimal transition time between two patterns
            [obj.WaveformDef(2:3).t_group_gap] = deal(P.t3); % default: 0 minimal transition
        end
    end

    methods
        function obj = PulseALWGTemplate(varargin)
            % CONSTRUCTOR: Directly inherited from parent
            obj@TestModes.PulseTrainALWG(varargin{:});
        end
    end
end