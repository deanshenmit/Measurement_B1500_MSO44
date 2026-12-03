classdef PulseTrainALWG < TestModes.PulseGenerator
    % Send a pulse train with arbitrary trapedoiz pulses using ALWG
    %{
    ABSTRACT BASE — Parent for any ALWG-driven pulse train.

    PURPOSE
      ALWG (Arbitrary Linear Waveform Generator) lets the SPGU emit
      arbitrary trapezoid sequences stitched from indexed "patterns".
      This base implements the encoder: a subclass declares a
      WaveformDef struct array (one entry per pattern), and this class
      quantizes, bit-packs, and uploads the ALW (pattern data) and ALS
      (sequence data) blocks via writeBinary.

    AUTHORING A SUBCLASS
      Subclass MUST implement:
        defaults = default_param_list()  [static]
        define_waveform(obj)             [protected]  populate
                                                       obj.WaveformDef
                                                       (struct array;
                                                        see PulseALWG-
                                                        Template payload
                                                        for the field
                                                        contract).
      Optional override:
        update_waveform(field, value, group_idx)
          Lets the user mutate ONE field of WaveformDef and triggers the
          minimal recompilation (sequence-only / patterns-only / full)
          that depends on which field changed.

    LIFECYCLE
      Constructor: forces P.mode='ALWG', calls define_waveform,
                   normalize_waveform_def, generate_all (caches binary
                   payload in obj.CachedALWG).
      update_parameter: re-runs define_waveform + regenerate.
      pattern() (called by PulseGenerator.runExp):
        SPRM 1, repeat        SPGU run mode = count, with `repeat` plays.
        ALW 1, pattern_bytes  upload pattern block.
        ALS sequence_bytes    upload sequence block.

    QUANTIZATION CONSTANTS (hard-coded in generate_patterns)
      RES_V = 1 mV    voltage resolution
      RES_T = 10 ns   timing resolution
      Pattern 0 / 1 are the "idle" patterns (10 ns / 10 ms hold at the
      base voltage of WaveformDef(1)); user patterns start at index 2.
      The two idle slots are THIS ENCODER layout, not protocol reservations.
      Wire indices simply number serialized patterns from ZERO (the sole
      correction to manual Table 2-5). idle() references this layout at 0/1;
      generate_sequence references WaveformDef(i) at i after these idle slots.
      Utils.decodeALWG / TestModes.ALWGPreview validate these raw bytes offline.

    OUTPUT TREE / PLOTS
      None (action mode; emits pulses only).

    EXISTING SUBCLASSES
      PulseALWGTemplate    skeleton SOP for new ALWG modes (abstract).
      PulseTrainMUMD       new clean MUMD via ALWG.
      PulseTrainDescV      descending-voltage alternating polarity.
      PulseTrainMixALWG    multi-pattern mixer (also abstract base).
    %}

    properties
        WaveformDef
        CachedALWG
    end

    methods (Access = protected)

        function normalize_waveform_def(obj)
            % NORMALIZE_WAVEFORM_DEF
            % Ensures WaveformDef has all necessary fields with default values.
            % This removes the need for repeated isfield() checks in generation loops.
            
            if isempty(obj.WaveformDef)
                return;
            end
            
            for i = 2:numel(obj.WaveformDef)
                p = obj.WaveformDef(i);
                
                % 1. Voltage Defaults
                if ~isfield(p, 'V_base') || isempty(p.V_base), obj.WaveformDef(i).V_base = 0; end
                if ~isfield(p, 'V_peak') || isempty(p.V_peak), obj.WaveformDef(i).V_peak = 0; end
                
                % 2. Timing Defaults
                % Default rise time is mandatory, usually handled in define_waveform,
                % but we ensure fall time exists.
                if ~isfield(p, 't_rise') || isempty(p.t_rise), error('WaveformDef(%d) missing t_rise', i); end
                if ~isfield(p, 't_plateau') || isempty(p.t_plateau), error('WaveformDef(%d) missing t_plateau', i); end
                if ~isfield(p, 't_period') || isempty(p.t_period), error('WaveformDef(%d) missing t_period', i); end
                
                if ~isfield(p, 't_fall') || isempty(p.t_fall)
                    obj.WaveformDef(i).t_fall = p.t_rise; 
                end
                
                if ~isfield(p, 't_delay') || isempty(p.t_delay)
                    obj.WaveformDef(i).t_delay = 0; 
                end
                
                if ~isfield(p, 't_group_gap') || isempty(p.t_group_gap)
                    obj.WaveformDef(i).t_group_gap = 0; 
                end
                
                if ~isfield(p, 'repeat') || isempty(p.repeat)
                    obj.WaveformDef(i).repeat = 1; 
                end
            end
        end

        function generate_patterns(obj)
            % GENERATE_PATTERNS
            % Optimized version: Assumes WaveformDef is normalized.

            RES_V = 1e-3;   % 1 mV resolution
            UNT_V = 1e-6;   % 1 uV unit
            RES_T = 10e-9;  % 10 ns resolution
            UNT_T = 1e-9;  % 1 ns unit
            
            % --- 1. Define Pattern 0 (The Idle Pattern) ---
            % Consistent 10ns hold at global base voltage (from first definition)
            if ~isempty(obj.WaveformDef)
                global_base = obj.WaveformDef(1).V_base;
            else
                global_base = 0;
            end
            base_int = round(global_base / RES_V) * RES_V / UNT_V;
            
            % P0 Vector: [Level] [Switch=1] [Time=10ns]
            p0_vec = [obj.val2bin(base_int, 32), '1', obj.val2bin(RES_T / UNT_T, 31)]; 
            p0_head = [dec2bin(1, 16), obj.val2bin(base_int, 32)];
            all_pattern_str = [p0_head, p0_vec];

            % --- 1. Define Pattern 1 (The Longer Idle Pattern) ---
            % Consistent 10ms hold at global base voltage (from first definition)
            % P1 Vector: [Level] [Switch=1] [Time=10ms]
            p1_vec = [obj.val2bin(base_int, 32), '1', obj.val2bin(RES_T * 1e6 / UNT_T, 31)]; 
            p1_head = [dec2bin(1, 16), obj.val2bin(base_int, 32)];
            all_pattern_str = [all_pattern_str, p1_head, p1_vec];
            
            % --- 2. Define User Pulse Patterns (Index 2 to N) ---
            for i = 2:numel(obj.WaveformDef)
                p = obj.WaveformDef(i);
                
                % Quantize Shape Times (No isfield checks needed now)
                ticks_rise = max(1, round(p.t_rise / RES_T)) * RES_T / UNT_T;
                ticks_plat = max(1, round(p.t_plateau / RES_T)) * RES_T / UNT_T;
                ticks_fall = max(1, round(p.t_fall / RES_T)) * RES_T / UNT_T;
                ticks_pre = round(p.t_delay / RES_T) * RES_T / UNT_T;
                
                % Calculate Pre-Delay (Wait_Pre)
                total_active_ticks = ticks_rise + ticks_plat + ticks_fall + ticks_pre;
                target_period_ticks = round(p.t_period / RES_T) * RES_T / UNT_T;
                
                ticks_post = target_period_ticks - total_active_ticks;
                
                % [SUGGESTION E] Detailed Error Reporting
                if ticks_post < 0
                    min_period = total_active_ticks * UNT_T;
                    error(['Group %d: t_period (%.2e s) is too short! ' ...
                           'Minimum required is %.2e s (Active+PostDelay).'], ...
                           i, p.t_period, min_period);
                end
                
                v_peak_int = round(p.V_peak / RES_V) * RES_V / UNT_V;
                v_base_int = round(p.V_base / RES_V) * RES_V / UNT_V;
                
                % Build Vectors
                vec_str = '';
                
                % Vector 1: Pre-Wait (if needed)
                if ticks_pre > 0
                    vec_str = [vec_str, obj.val2bin(v_base_int, 32), '1', obj.val2bin(ticks_pre, 31)];
                end
                
                % Vector 2: Rise
                vec_str = [vec_str, obj.val2bin(v_peak_int, 32), '1', obj.val2bin(ticks_rise, 31)];
                
                % Vector 3: Plateau
                vec_str = [vec_str, obj.val2bin(v_peak_int, 32), '1', obj.val2bin(ticks_plat, 31)];
                
                % Vector 4: Fall
                vec_str = [vec_str, obj.val2bin(v_base_int, 32), '1', obj.val2bin(ticks_fall, 31)];
                
                % Vector 5: Post-Wait (if needed)
                if ticks_post > 0
                    vec_str = [vec_str, obj.val2bin(v_base_int, 32), '1', obj.val2bin(ticks_post, 31)];
                end
                
                % Count vectors explicitly
                vec_count = 3 + (ticks_pre > 0) + (ticks_post > 0);
                
                % Header for this Pattern
                p_head = [dec2bin(vec_count, 16), obj.val2bin(v_base_int, 32)];
                all_pattern_str = [all_pattern_str, p_head, vec_str];
            end
            
            % Global Pattern Header
            num_patterns = numel(obj.WaveformDef) + 1;
            ph_global = [dec2bin(0,8), dec2bin(0,8), dec2bin(num_patterns, 16), dec2bin(0, 128)];
            
            [obj.CachedALWG.pattern_bytes, obj.CachedALWG.pattern_binary] = ...
                obj.bits2uint8([ph_global, all_pattern_str]);
        end

        function generate_sequence(obj)
            % GENERATE_SEQUENCE
            % Optimized version: Assumes WaveformDef is normalized.

            RES_T = 10e-9;
            HW_SWITCH_DELAY = 50e-9; 
            
            seq_str = '';
            num_seq_steps = 0;
            T_tot = 0;
            
            for i = 2:numel(obj.WaveformDef)
                curr = obj.WaveformDef(i);
                
                % --- 1. Calculate Gap from Previous Group (if i > 1) ---
                if curr.t_group_gap > 0
                    if i > 2
                        prev = obj.WaveformDef(i-1);
                        
                        % Calculate timing (Defaults are already guaranteed by normalize)
                        t_prev_tail = prev.t_period - prev.t_delay;
                        
                        t_curr_pre = curr.t_delay;
                        
                        total_overhead = HW_SWITCH_DELAY * 2;
                        t_idle_needed = curr.t_group_gap - t_prev_tail - t_curr_pre - total_overhead;            
                    else
                        t_curr_pre = curr.t_delay;
                        total_overhead = HW_SWITCH_DELAY * 1;
                        t_idle_needed = curr.t_group_gap - t_curr_pre - total_overhead;    
                    end
                    ticks_idle = round(t_idle_needed / RES_T);
                    if ticks_idle > 0
                        T_tot  = T_tot + t_idle_needed + total_overhead;
                        % Add Idle Sequence Step (Pattern 0 and Pattern 1)
                        [seq_str, num_seq_steps] = obj.idle(seq_str, num_seq_steps, ticks_idle);
                    else
                        T_tot  = T_tot + total_overhead - HW_SWITCH_DELAY;
                    end
                end
                
                T_tot  = T_tot + curr.t_period * curr.repeat;

                % --- 2. Add Current Group Sequence ---
                seq_str = [seq_str, dec2bin(i, 16), dec2bin(curr.repeat, 32)];
                num_seq_steps = num_seq_steps + 1;
            end

            t_idle_seq_needed = obj.WaveformDef(1).t_sequence - T_tot - HW_SWITCH_DELAY;
            ticks_idle_seq = round(t_idle_seq_needed / RES_T);
            if ticks_idle_seq > 0
                % Add Idle Sequence Step (Pattern 0 and Pattern 1)
                [seq_str, num_seq_steps] = obj.idle(seq_str, num_seq_steps, ticks_idle_seq);
            end
            
            % Global Sequence Header
            sh_global = [dec2bin(0,8), dec2bin(0,8), dec2bin(num_seq_steps, 16), dec2bin(0, 128)];
            
            [obj.CachedALWG.sequence_bytes, obj.CachedALWG.sequence_binary] = ...
                obj.bits2uint8([sh_global, seq_str]);
        end

        function generate_all(obj)
            % Complete refresh of both Pattern and Sequence blocks
            obj.generate_patterns();
            obj.generate_sequence();
        end
    end

    methods (Abstract, Static)
        defaults = default_param_list();
    end

    methods (Abstract, Access = protected)
        % Constructs the WaveformDef structure using parameters from obj.Params
        define_waveform(obj)
    end

    methods 
        function pattern(obj)
            %% Set operating mode of SPGU

            P = obj.getParam();

            % Check if CachedALWG exists, if not, generate it
            if isempty(obj.CachedALWG) || ~isfield(obj.CachedALWG, 'pattern_binary')
                fprintf('Cache empty. Regenerating all ALWG data...\n');
                obj.generate_all();
            end

            obj.B1500.write(sprintf('SPRM 1,%g', P.repeat));
            % SPRM mode[,condition]
            % mode: 0- Free Run, 1- Count, 2- Duration
            % condition: Number of counts or total duration depending on mode

            obj.B1500.write(sprintf('ALW 1,%g', obj.CachedALWG.pattern_bytes));
            obj.B1500.writeBinary(obj.CachedALWG.pattern_binary);

            obj.B1500.write(sprintf('ALS %g', obj.CachedALWG.sequence_bytes));
            obj.B1500.writeBinary(obj.CachedALWG.sequence_binary);
        end

        function obj = PulseTrainALWG(varargin)
            % CONSTRUCTOR: Directly inherited from parent
            obj@TestModes.PulseGenerator(varargin{:});
            P = obj.getParam();
            P.set(mode = 'ALWG');
            obj.define_waveform();
            obj.normalize_waveform_def();
            obj.generate_all();
        end

        function update_parameter(obj, varargin)
            % Smart update interface
            update_parameter@TestModes.PulseGenerator(obj, varargin{:});
            obj.define_waveform();
            obj.normalize_waveform_def();
            obj.generate_all();
        end

        function update_waveform(obj, field_name, new_value, group_idx)
            % Smart update interface
            
            if group_idx > numel(obj.WaveformDef)
                error('Group index out of range.');
            end
            
            obj.WaveformDef(group_idx).(field_name) = new_value;
            
            switch field_name
                case {'repeat', 't_group_gap'}
                    % Changing repetition or gap ONLY affects Sequence logic.
                    % Pattern definitions (shapes/voltages) remain valid.
                    fprintf('Optimization: Updating Sequence Data only...\n');
                    obj.generate_sequence(); 
                    
                case {'V_peak', 'V_base'}
                    % Changing voltage ONLY affects Pattern Data.
                    % The sequence of indices remains identical.
                    fprintf('Optimization: Updating Pattern Data only...\n');
                    obj.generate_patterns();
                    
                otherwise
                    % Changing timing (t_rise, t_period, t_delay) changes 
                    % the vector lengths (Pattern) AND potentially the 
                    % inter-group gap calculation (Sequence).
                    fprintf('Full Update: Regenerating Patterns and Sequence...\n');
                    obj.generate_all();
            end
        end
    end
    
    methods (Static)
        function [seq_str, num_seq_steps] = idle(seq_str, num_seq_steps, ticks_idle)
            t1 = floor((ticks_idle - 5) / 1e6);
            if t1 > 0
                t0 = mod(ticks_idle - 5, 1e6);
                seq_str = [seq_str, dec2bin(1, 16), dec2bin(t1, 32)];
                seq_str = [seq_str, dec2bin(0, 16), dec2bin(t0, 32)];
                num_seq_steps = num_seq_steps + 2;
            else
                seq_str = [seq_str, dec2bin(0, 16), dec2bin(ticks_idle, 32)];
                num_seq_steps = num_seq_steps + 1;
            end
        end
        
        function binStr = val2bin(val, numBits)
            % VAL2BIN Converts integer to binary string with specific bit width.
            % Handles negative numbers via 2's complement if needed (basic mapping here).
            % Note: dec2bin handles negatives by returning 2's complement of the
            % absolute value if not careful, but for B1500 integers are usually signed.
            %
            % If val is negative, dec2bin(typecast(int32(val), 'uint32')) is safer,
            % but purely for simple B1500 logic, standard behavior is usually sufficient
            % providing we handle the sign bit manually or use sufficient bits.
            
            % Force integer
            val = round(val);
            
            if val >= 0
                binStr = dec2bin(val, numBits);
            else
                % Handle negative numbers (2's complement manually for control)
                % 1. Get positive binary
                posBin = dec2bin(abs(val), numBits);
                % 2. Flip bits
                invBin = regexprep(posBin, {'0', '1'}, {'1', '0'});
                % 3. Add 1 (This is tricky in string, so simpler approach below)
                
                % Simpler MATLAB trick for 2's complement binary string:
                % Use built-in cast to unsigned, then dec2bin.
                if numBits == 32
                    binStr = dec2bin(typecast(int32(val), 'uint32'), 32);
                elseif numBits == 16
                    binStr = dec2bin(typecast(int16(val), 'uint16'), 16);
                else
                    error('val2bin only supports 16 or 32 bits for negative numbers safely.');
                end
            end
        end
        
        function [numBytes, u8Array] = bits2uint8(bitString)
            % BITS2UINT8 Converts a long string of '0'/'1' into a uint8 array.
            % Also returns the total number of bytes.
            
            % 1. Pad with zeros if length is not multiple of 8
            remainder = mod(length(bitString), 8);
            if remainder ~= 0
                padding = 8 - remainder;
                bitString = [bitString, repmat('0', 1, padding)];
            end
            
            % 2. Reshape into [N x 8] matrix
            nBytes = length(bitString) / 8;
            bitMat = reshape(bitString, 8, nBytes).'; % Transpose to get rows
            
            % 3. Convert to decimal
            % bin2dec works on string rows.
            u8Array = uint8(bin2dec(bitMat));
            
            % Return actual byte count (for the SCPI command header)
            numBytes = nBytes;
            
            % Note: u8Array is what you pass to writeBinary()
        end
    end
end