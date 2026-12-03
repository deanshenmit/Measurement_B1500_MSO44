classdef PulseTrainMUMDbase < TestModes.PulseGenerator
    % Send a pulse train with alternating polarities in groups (old)
    %{
    ============================================================================
    LEGACY BASE — Old hand-rolled MUMD pulse train generator
    ============================================================================

    STATUS
      Legacy. Prefer TestModes.PulseTrainMUMD (which inherits from the
      cleaner PulseTrainALWG framework) for any new development. This
      class is kept around because some saved experiments depend on its
      exact bit-packing behavior; do not modify without verifying you
      can still reproduce historical .mat files.

    PHYSICAL EXPERIMENT
      Emits a pulse train that alternates polarity in two groups: a
      burst of `no_up` positive pulses (voltage V_up), an optional pause
      `peak_pause`, a burst of `no_dn` negative pulses (voltage V_dn),
      and finally a bottom pause padding the total duration to
      `t_sequence`. Used historically for MUMD (multiple-up-multiple-down)
      retention/endurance studies on memristor and ferroelectric devices.

    INPUTS (defaults shown; all SI units)
      mode           SPGU operating mode ('ALWG' here; 'PG' would not
                     work because we hand-pack ALWG patterns).
      loadZ          estimated load resistance (Ω); sent to SER.
      V_up, V_dn     plateau voltages of the up/down pulses (V).
      t_pulse        flat-top duration of each pulse (s).
      t_edge         rising == falling edge time (s).
      t_period       period between successive pulses inside a group (s).
      peak_pause     gap between up-burst and down-burst (s); set 0 to
                     skip the gap entirely.
      t_sequence     total target sequence duration (s).
      no_up, no_dn   number of pulses in the up / down group.
      trigger_state  see PulseALWGTemplate payload (0..3).
      repeat         how many times to replay the whole sequence.

    INTERNAL ENCODING (ALWGPattern)
      Builds raw uint8 binary blocks for ALW (pattern) and ALS (sequence)
      command payloads:
        - 4 patterns: pattern_data has the up trapezoid, the up-gap fill,
          the down trapezoid, and the bottom-pause fill.
        - sequence index/repeat pairs:
            [up_pat, no_up], [pause_pat, peak_pause/t_period],
            [dn_pat, no_dn], [bottom_pat, bottom_pause/t_inc_pause]
          (the peak_pause entry is omitted if peak_pause == 0).

    OUTPUT TREE / PLOTS
      None — this is a generator base; subclasses write any results.

    GOTCHAS
      - bottom_pause is computed as t_sequence - t_period*(no_up+no_dn)
        - peak_pause - 50e-9*3. If you push the burst widths/peak_pause
        too long it will go negative and the ALS payload will be invalid.
        Validate t_sequence is large enough before calling pattern().
      - peak_pause is auto-defaulted to t_period in the constructor via
        softAdd, so omitting it from overrides keeps the legacy behavior.
    %}

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                mode = 'ALWG', ...
                loadZ = 1e6, ...
                V_up    = 2, ...  %V % Pulse voltages
                V_dn    = -2, ...  %V % Pulse voltages
                t_pulse = 20e-6, ...
                t_edge  = 20e-6, ...
                t_period = 100e-6, ...
                peak_pause = 100e-6, ...
                t_sequence = 5.1e-3, ...
                no_up = 24, ...
                no_dn = 24, ...
                trigger_state = 0, ...
                repeat = 1e3 ...
            );
        end
    end    

    methods
        function ParseALWG = ALWGPattern(obj)
            %% ALWG Pattern Entry
            P = obj.getParam();

            pattern_header_module_type = dec2bin(0,8);
            pattern_header_data_format_revision = dec2bin(0,8);
            pattern_header_number_of_patterns = dec2bin(4,8*2);
            pattern_header_zeros = dec2bin(0,8*16);
            pattern_header = [pattern_header_module_type, pattern_header_data_format_revision, pattern_header_number_of_patterns, pattern_header_zeros];
            
            pattern_number_of_vector_data = dec2bin(4,8*2);
            pattern_initial_voltage = dec2bin(0,8*4);
            pattern_initial_data = [pattern_number_of_vector_data, pattern_initial_voltage];
            
            pattern0_number_of_vector_data = dec2bin(1,8*2);
            pattern0_initial_voltage = dec2bin(0,8*4);
            pattern0_initial_data = [pattern0_number_of_vector_data, pattern0_initial_voltage];
            
            %   .-----.
            %  /       \
            % .         .
            
            pattern_data = '';
            V_pulse = [P.V_up, P.V_dn];
            bottom_pause = P.t_sequence - P.t_period * (P.no_up + P.no_dn) - P.peak_pause - 50e-9 * 3;
            t_inc_pause = max(bottom_pause / 1e6, 1e-8);
            t_pause = [P.t_period, t_inc_pause];
            t_vec = [P.t_edge, P.t_pulse, P.t_edge, P.t_period - (P.t_edge * 2 + P.t_pulse)];
            for idx_pat = 1:2
                V_vec = [V_pulse(idx_pat), V_pulse(idx_pat), 0, 0];
                vector = '';
                for idx_vec = 1:4
                    vector_output_level = dec2bin(round(V_vec(idx_vec)/1e-6), 8*4);
                    vector_pulse_switch_status = '1';
                    vector_time_difference = dec2bin(round(t_vec(idx_vec)/1e-9), 31);
                    vector = [vector, vector_output_level, vector_pulse_switch_status, vector_time_difference];
                end
                vector0_output_level = dec2bin(0, 8*4);
                vector0_pulse_switch_status = '1';
                vector0_time_difference = dec2bin(round(t_pause(idx_pat)/1e-9), 31);
                vector0 = [vector0_output_level, vector0_pulse_switch_status, vector0_time_difference];
                pattern_data = [pattern_data, pattern_initial_data, vector, pattern0_initial_data, vector0];
            end
            
            pattern_block = [pattern_header,pattern_data];
            
            pattern_bytes = numel(pattern_block) / 8;
            
            pattern_bitMatrix = reshape(pattern_block, 8, pattern_bytes)';
            
            pattern_binary = uint8(bin2dec(pattern_bitMatrix));
            
            
            %% ALWG Sequence Entry
            
            sequence_header_module_type = dec2bin(0,8);
            sequence_header_data_format_revision = dec2bin(0,8);
            sequence_header_number_of_patterns = dec2bin(3+(P.peak_pause>0),8*2);
            % sequence_header_number_of_patterns = dec2bin(1,8*2);
            sequence_header_zeros = dec2bin(0,8*16);
            sequence_header = [sequence_header_module_type, sequence_header_data_format_revision, sequence_header_number_of_patterns, sequence_header_zeros];
            
            sequence_pattern1_index = dec2bin(0,8*2);
            sequence_pattern1_repeat = dec2bin(P.no_up,8*4);
            
            sequence_pattern2_index = dec2bin(1,8*2);
            sequence_pattern2_repeat = dec2bin(round(P.peak_pause/P.t_period),8*4);
            
            sequence_pattern3_index = dec2bin(2,8*2);
            sequence_pattern3_repeat = dec2bin(P.no_dn,8*4);
            
            sequence_pattern4_index = dec2bin(3,8*2);
            sequence_pattern4_repeat = dec2bin(round(bottom_pause/t_inc_pause),8*4);
            
            if P.peak_pause > 0
                sequence_data = [sequence_pattern1_index, sequence_pattern1_repeat, sequence_pattern2_index, sequence_pattern2_repeat, sequence_pattern3_index, sequence_pattern3_repeat, sequence_pattern4_index, sequence_pattern4_repeat];
            else
                sequence_data = [sequence_pattern1_index, sequence_pattern1_repeat, sequence_pattern3_index, sequence_pattern3_repeat, sequence_pattern4_index, sequence_pattern4_repeat];
            end
            
            % sequence_data = [sequence_pattern1_index, sequence_pattern1_repeat];
            sequence_block = [sequence_header, sequence_data];
            
            sequence_bytes = numel(sequence_block) / 8;
            
            sequence_bitMatrix = reshape(sequence_block, 8, sequence_bytes)';
            
            sequence_binary = uint8(bin2dec(sequence_bitMatrix));

            ParseALWG = struct();
            ParseALWG.pattern_bytes = pattern_bytes;
            ParseALWG.pattern_binary = pattern_binary;
            ParseALWG.sequence_bytes = sequence_bytes;
            ParseALWG.sequence_binary = sequence_binary;
        end
        
        function pattern(obj)
            %% Set operating mode of SPGU
            P = obj.getParam();
            obj.B1500.write(sprintf('SPRM 1,%g', P.repeat));
            % SPRM mode[,condition]
            % mode: 0- Free Run, 1- Count, 2- Duration
            % condition: Number of counts or total duration depending on mode

            ParseALWG = obj.ALWGPattern();

            obj.B1500.write(sprintf('ALW 1,%g', ParseALWG.pattern_bytes));
            obj.B1500.writeBinary(ParseALWG.pattern_binary);

            obj.B1500.write(sprintf('ALS %g', ParseALWG.sequence_bytes));
            obj.B1500.writeBinary(ParseALWG.sequence_binary);
        end

        function obj = PulseTrainMUMDbase(varargin)
            % CONSTRUCTOR: Directly inherited from parent
            obj@TestModes.PulseGenerator(varargin{:});
            P = obj.getParam();
            P.softAdd(peak_pause = P.t_period);
        end
    end
end