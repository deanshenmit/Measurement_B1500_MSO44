classdef PulseTrainMixALWG < TestModes.PulseGenerator
    % Send a pulse train with different arbitrary patterns using ALWG
    %{
    ABSTRACT BASE — Multi-shape ALWG mixer (parent of PulseVtFerro, PulseBurstFerro,
                    PulseEnduranceFerro, PulseTriangular).

    PURPOSE
      Like PulseTrainALWG but extends WaveformDef so each entry can be one
      of FOUR shape types instead of just trapezoid:
        type 1:  single trapezoid (Vbase->Vpeak->Vbase)         requires t_pulse
        type 2:  bipolar trapezoid (Vbase->Vpeak->Vvalley->Vbase) requires t_pulse1, t_pulse2
        type 3:  half-period triangular wave                     requires frequency
        type 4:  full-period triangular wave                     requires frequency
      Each shape has its own pattern-encoding helper
      (single_trapedoiz / double_trapedoiz / single_triangle /
       double_triangle). Sequence/repeat handling is identical to
      PulseTrainALWG, with extra logic to split very-large repeats
      (>= 2^20) of bipolar patterns across multiple sequence steps.

    AUTHORING A SUBCLASS
      Subclass MUST implement:
        defaults = default_param_list()  [static]
        define_waveform(obj)             [protected]
                  populate obj.WaveformDef as a struct array; each entry
                  has at minimum:
                     .type   1..4 (as above; raises ALWG:TypeError otherwise)
                     .V_base / .V_peak / .V_valley (V; mandatory per shape)
                     .t_period (s)
                     .t_edge   (s; default 1e-8 if missing)
                     .t_delay  (s; default 0)
                     .t_group_gap (s; default 0)
                     .repeat   (default 1)
                     +shape-specific timing fields (see type list above).
      WaveformDef(1) is NOT special here (unlike PulseTrainALWG which
      reserved index 1 for the global-base idle pattern).

    LIFECYCLE
      Constructor: forces P.mode='ALWG', calls define_waveform,
                   normalize_waveform_def, generate_all (caches binary
                   payload).
      pattern() upload identical to PulseTrainALWG.

    OUTPUT TREE / PLOTS
      None (action mode).

    EXISTING SUBCLASSES
      PulseVtFerro            ferroelectric voltage-time mapping.
      PulseBurstFerro         ferroelectric pulse-burst characterization.
      PulseEnduranceFerro     ferroelectric endurance / cycling.
      PulseTriangular         pure triangular sweep characterization.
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
            
            for i = 1:numel(obj.WaveformDef)
                p = obj.WaveformDef(i);
                
                if ~isfield(p, 'type')
                    error('ALWG:TypeError', 'WaveformDef(%d) missing type', i);
                end

                % 1. Voltage Defaults
                if ~isfield(p, 'V_base'), obj.WaveformDef(i).V_base = 0; end
                if ~isfield(p, 'V_peak'), obj.WaveformDef(i).V_peak = 0; end
                if ~isfield(p, 'V_valley'), obj.WaveformDef(i).V_valley = 0; end
                
                % 2. Timing Defaults
                % Default rise time is mandatory, usually handled in define_waveform,
                % but we ensure fall time exists.
                if ~isfield(p, 't_edge'), obj.WaveformDef(i).t_edge = 1e-8; end
                if ~isfield(p, 't_delay'), obj.WaveformDef(i).t_delay = 0; end
                if ~isfield(p, 't_period'), obj.WaveformDef(i).t_period = 0; end
                if ~isfield(p, 't_group_gap'), obj.WaveformDef(i).t_group_gap = 0; end

                if p.type == 1 && ~isfield(p, 't_pulse')
                    error('ALWG:ParamError', 'WaveformDef(%d) missing t_pulse', i);
                end

                if p.type == 2 && (~isfield(p, 't_pulse1') || ~isfield(p, 't_pulse2'))
                    error('ALWG:ParamError', 'WaveformDef(%d) missing t_pulse', i);
                end

                if (p.type == 3 || p.type == 4) && ~isfield(p, 'frequency')
                    error('ALWG:ParamError', 'WaveformDef(%d) missing frequency', i);
                end
                
                if ~isfield(p, 'repeat'), obj.WaveformDef(i).repeat = 1; end
            end
        end

        function generate_patterns(obj)
            % GENERATE_PATTERNS
            % Optimized version: Assumes WaveformDef is normalized.

            RES_V = 1e-3;   % 1 mV resolution
            UNT_V = 1e-6;   % 1 uV unit
            RES_T = 10e-9;  % 10 ns resolution
            UNT_T = 1e-9;   % 1 ns unit

            % --- 1. Define Pattern 0 (The Idle Pattern) ---
            % Consistent 10ns hold at global base voltage (from first definition)
            if ~isempty(obj.WaveformDef)
                global_base = median([obj.WaveformDef.V_base]);
            else
                global_base = 0;
            end
            base_int = round(global_base / RES_V) * RES_V / UNT_V;
            
            % P0 Vector: [Level] [Switch=1] [Time=10ns]
            p0_vec = [obj.val2bin(base_int, 32), '1', obj.val2bin(1e-6 / UNT_T, 31)]; 
            p0_head = [dec2bin(1, 16), obj.val2bin(base_int, 32)];
            all_pattern_str = [p0_head, p0_vec];
            
            % --- 2. Define User Pulse Patterns (Index 2 to N) ---
            for i = 1:numel(obj.WaveformDef)
                p = obj.WaveformDef(i);
                
                switch p.type
                    case 1
                        pat_str = obj.single_trapedoiz(p);
                    case 2
                        if p.repeat > 2^20
                            pattern_repeat = min(ceil(p.repeat / 1e6), 10);
                            pat_str = obj.double_trapedoiz(p, pattern_repeat);
                        else
                            pat_str = obj.double_trapedoiz(p,1);
                        end
                    case 3
                        pat_str = obj.single_triangle(p);
                    case 4
                        pat_str = obj.double_triangle(p);
                    otherwise
                        error('ALWGPattern:TypeError', 'Unknown pattern type.');
                end
                
                all_pattern_str = [all_pattern_str, pat_str];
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
            
            for i = 1:numel(obj.WaveformDef)
                curr = obj.WaveformDef(i);
                
                % --- 1. Calculate Gap from Previous Group ---
                if i > 1
                    total_overhead = HW_SWITCH_DELAY * 2;      
                else
                    total_overhead = HW_SWITCH_DELAY * 1;   
                end
                if curr.t_group_gap >= total_overhead
                    t_idle_needed = curr.t_group_gap - total_overhead; 
                    ticks_idle = max(1, round(t_idle_needed / 1e-6));
                    % Add Idle Sequence Step (Pattern 0)
                    seq_str = [seq_str, dec2bin(0, 16), dec2bin(ticks_idle, 32)];
                    num_seq_steps = num_seq_steps + 1;
                end
                
                % --- 2. Add Current Group Sequence ---
                if curr.type == 2 && curr.repeat > 2^20
                    pattern_repeat = min(ceil(curr.repeat / 1e6), 10);
                    sequence_repeat = ceil(curr.repeat / pattern_repeat);
                    numFull = floor((sequence_repeat - 1) / 1e6);
                    rest_repeat = sequence_repeat - numFull * 1e6;
                    for fullIdx = 1:numFull
                        seq_str = [seq_str, dec2bin(i, 16), dec2bin(1e6, 32)];
                        num_seq_steps = num_seq_steps + 1;
                    end
                    seq_str = [seq_str, dec2bin(i, 16), dec2bin(rest_repeat, 32)];
                    num_seq_steps = num_seq_steps + 1;
                else
                    seq_str = [seq_str, dec2bin(i, 16), dec2bin(curr.repeat, 32)];
                    num_seq_steps = num_seq_steps + 1;
                end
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

        function pat_str = single_trapedoiz(obj, p)
            RES_V = 1e-3;   % 1 mV resolution
            UNT_V = 1e-6;   % 1 uV unit
            RES_T = 10e-9;  % 10 ns resolution
            UNT_T = 1e-9;   % 1 ns unit

            ticks_edge = max(1, round(p.t_edge / RES_T)) * RES_T / UNT_T;
            ticks_plat = max(1, round(p.t_pulse / RES_T)) * RES_T / UNT_T;
            ticks_pre = round(p.t_delay / RES_T) * RES_T / UNT_T;
            
            % Calculate Pre-Delay (Wait_Pre)
            total_active_ticks = ticks_edge * 2 + ticks_plat + ticks_pre;
            target_period_ticks = round(p.t_period / RES_T) * RES_T / UNT_T;
            
            ticks_post = max(target_period_ticks - total_active_ticks, 0);
            
            v_peak_int = round(p.V_peak / RES_V) * RES_V / UNT_V;
            v_base_int = round(p.V_base / RES_V) * RES_V / UNT_V;
            
            % Build Vectors
            vec_str = '';
            
            % Vector 1: Pre-Wait (if needed)
            if ticks_pre > 0
                vec_str = [vec_str, obj.val2bin(v_base_int, 32), '1', obj.val2bin(ticks_pre, 31)];
            end
            
            % Vector 2: Rise
            vec_str = [vec_str, obj.val2bin(v_peak_int, 32), '1', obj.val2bin(ticks_edge, 31)];
            
            % Vector 3: Plateau
            vec_str = [vec_str, obj.val2bin(v_peak_int, 32), '1', obj.val2bin(ticks_plat, 31)];
            
            % Vector 4: Fall
            vec_str = [vec_str, obj.val2bin(v_base_int, 32), '1', obj.val2bin(ticks_edge, 31)];
            
            % Vector 5: Post-Wait (if needed)
            if ticks_post > 0
                vec_str = [vec_str, obj.val2bin(v_base_int, 32), '1', obj.val2bin(ticks_post, 31)];
            end
            
            % Count vectors explicitly
            vec_count = 3 + (ticks_pre > 0) + (ticks_post > 0);
            
            % Header for this Pattern
            p_head = [dec2bin(vec_count, 16), obj.val2bin(v_base_int, 32)];
            pat_str = [p_head, vec_str];
        end

        function pat_str = double_trapedoiz(obj, p, repeat)
            RES_V = 1e-3;   % 1 mV resolution
            UNT_V = 1e-6;   % 1 uV unit
            RES_T = 10e-9;  % 10 ns resolution
            UNT_T = 1e-9;   % 1 ns unit

            ticks_edge = max(1, round(p.t_edge / RES_T)) * RES_T / UNT_T;
            ticks_plat1 = max(1, round(p.t_pulse1 / RES_T)) * RES_T / UNT_T;
            ticks_plat2 = max(1, round(p.t_pulse2 / RES_T)) * RES_T / UNT_T;
            ticks_pre = round(p.t_delay / RES_T) * RES_T / UNT_T;
            
            % Calculate Pre-Delay (Wait_Pre)
            total_active_ticks = ticks_edge * 3 + ticks_plat1 + ticks_plat2 + ticks_pre;
            target_period_ticks = round(p.t_period / RES_T) * RES_T / UNT_T;
            
            ticks_post = max(target_period_ticks - total_active_ticks, 0);
            
            v_peak_int = round(p.V_peak / RES_V) * RES_V / UNT_V;
            v_valley_int = round(p.V_valley / RES_V) * RES_V / UNT_V;
            v_base_int = round(p.V_base / RES_V) * RES_V / UNT_V;
            
            % Build Vectors
            vec_str = '';
            vec_count = 0;
            
            for r = 1: repeat
                % Vector 1: Pre-Wait (if needed)
                if r > 1 && max(ticks_pre, 0) + max(ticks_post, 0) > 0
                    ticks_idle = max(ticks_pre, 0) + max(ticks_post, 0);
                    vec_str = [vec_str, obj.val2bin(v_base_int, 32), '1', obj.val2bin(ticks_idle, 31)];
                    vec_count = vec_count + 1;
                elseif r == 1 && ticks_pre > 0
                    vec_str = [vec_str, obj.val2bin(v_base_int, 32), '1', obj.val2bin(ticks_pre, 31)];
                    vec_count = vec_count + 1;
                end
                
                % Vector 2: Rise
                vec_str = [vec_str, obj.val2bin(v_peak_int, 32), '1', obj.val2bin(ticks_edge, 31)];
                
                % Vector 3: Plateau
                vec_str = [vec_str, obj.val2bin(v_peak_int, 32), '1', obj.val2bin(ticks_plat1, 31)];
    
                % Vector 4: Fall
                vec_str = [vec_str, obj.val2bin(v_valley_int, 32), '1', obj.val2bin(ticks_edge, 31)];
                
                % Vector 5: Plateau2
                vec_str = [vec_str, obj.val2bin(v_valley_int, 32), '1', obj.val2bin(ticks_plat2, 31)];
                
                % Vector 6: Rise
                vec_str = [vec_str, obj.val2bin(v_base_int, 32), '1', obj.val2bin(ticks_edge, 31)];

                vec_count = vec_count + 5;
                
            end

            % Vector 7: Post-Wait (if needed)
            if ticks_post > 0
                vec_str = [vec_str, obj.val2bin(v_base_int, 32), '1', obj.val2bin(ticks_post, 31)];
                vec_count = vec_count + 1;
            end
            
            % Header for this Pattern
            p_head = [dec2bin(vec_count, 16), obj.val2bin(v_base_int, 32)];
            pat_str = [p_head, vec_str];
        end

        function pat_str = single_triangle(obj, p)
            RES_V = 1e-3;   % 1 mV resolution
            UNT_V = 1e-6;   % 1 uV unit
            RES_T = 10e-9;  % 10 ns resolution
            UNT_T = 1e-9;   % 1 ns unit

            t_edge = 1 / p.frequency / 4;
            ticks_edge = max(1, round(t_edge / RES_T)) * RES_T / UNT_T;
            ticks_pre = round(p.t_delay / RES_T) * RES_T / UNT_T;
            
            % Calculate Pre-Delay (Wait_Pre)
            total_active_ticks = ticks_edge * 2 + ticks_pre;
            target_period_ticks = round(p.t_period / RES_T) * RES_T / UNT_T;
            
            ticks_post = max(target_period_ticks - total_active_ticks, 0);
            
            v_valley_int = round(p.V_valley / RES_V) * RES_V / UNT_V;
            v_base_int = round(p.V_base / RES_V) * RES_V / UNT_V;
            
            % Build Vectors
            vec_str = '';
            
            % Vector 1: Pre-Wait (if needed)
            if ticks_pre > 0
                vec_str = [vec_str, obj.val2bin(v_base_int, 32), '1', obj.val2bin(ticks_pre, 31)];
            end
            
            % Vector 2: Fall
            vec_str = [vec_str, obj.val2bin(v_valley_int, 32), '1', obj.val2bin(ticks_edge, 31)];
            
            % Vector 3: Rise
            vec_str = [vec_str, obj.val2bin(v_base_int, 32), '1', obj.val2bin(ticks_edge, 31)];
            
            % Vector 4: Post-Wait (if needed)
            if ticks_post > 0
                vec_str = [vec_str, obj.val2bin(v_base_int, 32), '1', obj.val2bin(ticks_post, 31)];
            end
            
            % Count vectors explicitly
            vec_count = 2 + (ticks_pre > 0) + (ticks_post > 0);
            
            % Header for this Pattern
            p_head = [dec2bin(vec_count, 16), obj.val2bin(v_base_int, 32)];
            pat_str = [p_head, vec_str];
        end

        function pat_str = double_triangle(obj, p)
            RES_V = 1e-3;   % 1 mV resolution
            UNT_V = 1e-6;   % 1 uV unit
            RES_T = 10e-9;  % 10 ns resolution
            UNT_T = 1e-9;   % 1 ns unit

            t_edge = 1 / p.frequency / 2;
            V_ratio = abs((p.V_peak - p.V_base) / (p.V_peak - p.V_valley));
            ticks_edge = max(1, round(t_edge / RES_T)) * RES_T / UNT_T;
            ticks_edge_start = max(1, round(t_edge * V_ratio / RES_T)) * RES_T / UNT_T;
            ticks_edge_stop = ticks_edge - ticks_edge_start;
            ticks_pre = round(p.t_delay / RES_T) * RES_T / UNT_T;
            
            % Calculate Pre-Delay (Wait_Pre)
            total_active_ticks = ticks_edge + ticks_edge_start + ticks_edge_stop + ticks_pre;
            target_period_ticks = round(p.t_period / RES_T) * RES_T / UNT_T;
            
            ticks_post = max(target_period_ticks - total_active_ticks, 0);
            
            v_peak_int = round(p.V_peak / RES_V) * RES_V / UNT_V;
            v_valley_int = round(p.V_valley / RES_V) * RES_V / UNT_V;
            v_base_int = round(p.V_base / RES_V) * RES_V / UNT_V;
            
            % Build Vectors
            vec_str = '';
            
            % Vector 1: Pre-Wait (if needed)
            if ticks_pre > 0
                vec_str = [vec_str, obj.val2bin(v_base_int, 32), '1', obj.val2bin(ticks_pre, 31)];
            end

            % Vector 2: Rise
            vec_str = [vec_str, obj.val2bin(v_peak_int, 32), '1', obj.val2bin(ticks_edge_start, 31)];
            
            % Vector 3: Fall
            vec_str = [vec_str, obj.val2bin(v_valley_int, 32), '1', obj.val2bin(ticks_edge, 31)];
            
            % Vector 4: Rise
            vec_str = [vec_str, obj.val2bin(v_base_int, 32), '1', obj.val2bin(ticks_edge_stop, 31)];
            
            % Vector 5: Post-Wait (if needed)
            if ticks_post > 0
                vec_str = [vec_str, obj.val2bin(v_base_int, 32), '1', obj.val2bin(ticks_post, 31)];
            end
            
            % Count vectors explicitly
            vec_count = 3 + (ticks_pre > 0) + (ticks_post > 0);
            
            % Header for this Pattern
            p_head = [dec2bin(vec_count, 16), obj.val2bin(v_base_int, 32)];
            pat_str = [p_head, vec_str];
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

        function obj = PulseTrainMixALWG(varargin)
            % CONSTRUCTOR
            obj@TestModes.PulseGenerator(varargin{:});
            P = obj.getParam();
            P.set(mode = 'ALWG');
            obj.define_waveform();
            obj.normalize_waveform_def();
            obj.generate_all();
        end

    end
    
    methods (Static)  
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
