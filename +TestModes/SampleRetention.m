classdef SampleRetention < TestModes.BaseMode
    % Retention measurement sweeping oscilloscope horizontal window sizes
    %{
    PHYSICAL EXPERIMENT
      Multi-decade retention measurement. SampleTransient is invoked
      once per horizontal_windows entry, each at a sample_rate scaled to
      keep ~target_record_length points per window. Two-pass acquisition:
        Pass A: source mode (D = VRead, offset channel cancels DC) →
                sees post-write conductance transient.
        Pass B: gate   mode (D = VZero, no offset channel)         →
                isolates gate-leakage / capacitive contribution.
      Per-window traces are concatenated (with baseline subtraction and
      consistency checks at the join) into one long timeVector, and the
      gate trace is subtracted from the source trace to give the pure
      "device" current.

    INPUTS (.self)
      horizontal_windows [4e-4, 4e-3, 4e-2]    decades to sweep (s).
      repeat_counts      [5e3, 5e2, 5e1]       SPGU repeats per window.
      target_record_length 5000                target sample count per window.
      .global S/D/Offset_channel/TIA_gain      channel + amp config.
      .SampleTransient.*                       sub-mode params (each window
                                                replays this with updated
                                                horizontal_window/sample_rate).
      .SampleTransient.PulseTrainDescV.self    sub-pulse-train config.

    OUTPUT TREE
      VRead                  V applied during source pass.
      timeVector             [Ntot x 1] concatenated time (s).
      currentMatrix          [Ntot x 1] source-pass current (offset-removed, A).
      gateCurrentMatrix      [Ntot x 1] gate-pass current (A).
      sourceCurrentMatrix    [Ntot x 1] currentMatrix - gateCurrentMatrix.
      originalCurrentMatrix  [Ltot x W] per-window unmerged source mean traces.
      originalGateCurrentMatrix              same shape, gate pass.
      timeVector_gate        [Ntot x 1] gate-pass time.
      tOffset                pre-pulse baseline reference (s).
      horizontal_windows     [1 x W] window sizes used (s).

    PLOTS
      plotResults: log-time x-axis, three traces — total current (red),
      gate current (green), pure device current (blue). Legend shows
      VRead in mV.
    %}

    properties
        SubTransient   % SampleTransient sub-mode instance
    end

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                horizontal_windows = [4e-4, 4e-3, 4e-2], ... % Window sizes to sweep [s]
                repeat_counts = [5e3, 5e2, 5e1], ...
                target_record_length = 5000 ...
            );
            defaults.global = struct( ...
                S = 7, ...
                D = 6, ...
                Offset_channel = 8, ...
                TIA_gain = 1e5 ...
            );
            defaults.SampleTransient.self = struct( ...
                skip_init_shutdown = true, ...  % Parent handles SMU init and shutdown
                pulseGeneratorMode = 'PulseTrainDescV', ...
                chIdx = 1, ...
                vertical_scale = 0.01, ...       % V/div, applied uniformly to all windows
                horizontal_window = 500e-6, ...
                horizontal_position = 0, ...    % 0 to 95
                sample_rate = 10e6, ...         % Initial sample rate [Sa/s]; scaled per window
                FastFrame_count = 5e3, ...
                all_frames = true, ...
                ADCIntMode  = 2, ...            % 0 - Auto, 1 - Manual, 2 - PLC
                ADCFactor   = 3, ...
                IRange      = 16, ...            % Current range (0 = auto)
                VRange      = 5, ...           % Voltage range code
                VComp       = 20, ...           % V, voltage compliance
                VRead       = 0.02, ...         % V, read voltage applied to D channel
                VZero       = -1.5e-4, ...
                conductance = 1e-3 ...        % S, expected device conductance (sets IOffset)
            );
            defaults.SampleTransient.PulseTrainDescV.self = struct( ...
                trigger_state = 1, ...
                skip_meas = false, ...
                repeat = 5e3, ...
                loadZ = 1e6, ... % Ohm
                V_back = -2.7 ...
            );
        end
    end

    methods
        function obj = SampleRetention(b15, scope, overrides, pathArray, logger)
            obj@TestModes.BaseMode(b15, scope, overrides, pathArray, logger);

            % Create SampleTransient sub-mode with logger so each window's
            % raw frame data is archived under SampleRetention/SampleTransient
            obj.SubTransient = TestModes.SampleTransient(b15, scope, obj.Params, ...
                obj.getFullPath(), logger);

            P_PG = obj.SubTransient.PulseGenerator.getParam();
            P = obj.getParam();
            P.softAdd( ...
                t_base = [0, P_PG.t_aux], ...
                t_offset = P_PG.t_aux + P_PG.t_pulse + 2 * P_PG.t_edge ...
                );
        end
    end

    methods (Access = protected)
        function runExp(obj)
            [P_self, G] = obj.getParam();
            P_sub  = obj.SubTransient.getParam();
            windows = P_self.horizontal_windows;

            % One-time SMU initialization (SampleTransient skips this via
            % skip_init_shutdown = true)
            obj.B1500.initialize_SMU([G.D, G.Offset_channel], P_sub.toStruct());
            source_params = struct();
            source_params(1).type    = 'V';
            source_params(1).channel = G.D;
            source_params(1).range   = P_sub.VRange;
            source_params(1).value   = P_sub.VRead;
            source_params(1).comp    = 0.1;
            source_params(2).type    = 'I';
            source_params(2).channel = G.Offset_channel;
            source_params(2).range   = P_sub.IRange;
            source_params(2).value   = P_sub.IOffset;
            source_params(2).comp    = P_sub.VComp;
            obj.B1500.smooth_force(20, source_params);

            % Target record length: keep approximately equal number of samples
            % across all windows by scaling sample_rate proportionally
            target_record_length = P_self.target_record_length;

            % ==========================================
            % 1. SOURCE SWEEP
            % ==========================================

            timeVec_all = [];
            current_all = [];
            original_current = NaN(target_record_length * 2, length(windows));
            win_all = NaN(1, length(windows));
            M = floor(target_record_length / 10);
            keep_idx_cell = cell(1, length(windows));
            win_prev = 0;

            for i = 1:length(windows)
                win = windows(i);

                % Scale sample_rate so that record_length stays approximately
                % constant across all observation windows
                new_sample_rate = target_record_length / win;
                repeat_count = P_self.repeat_counts(i);

                obj.SubTransient.update_parameter( ...
                    mode = 'source', ...
                    horizontal_window   = win, ...
                    horizontal_scale    = win / 10, ...
                    sample_rate         = new_sample_rate, ...
                    FastFrame_count     = repeat_count, ...
                    record_length       = win * new_sample_rate ...  % scope may round
                );

                obj.SubTransient.PulseGenerator.update_parameter( ...
                    repeat = repeat_count ...
                ); 

                obj.SubTransient.run();

                % Extract average trace: column 1 = frame 0 (MSO44 summary/average frame)
                t_seg = obj.SubTransient.Results.timeVector;      % [N x 1]
                valid_start = ceil(repeat_count / 50);
                I_seg_all = obj.SubTransient.Results.currentMatrix(:, valid_start:end); % [N x X]
                I_seg = mean(I_seg_all, 2);

                original_current(1: length(I_seg), i) = I_seg;

                % Shift time axis so segments chain sequentially
                drop_ratio = win_prev / P_sub.horizontal_window;
                win_prev = P_sub.horizontal_window;
                points_to_drop = round(drop_ratio * P_sub.record_length);
                keep_idx = (points_to_drop + 1) : length(t_seg);
                t_shifted = t_seg(keep_idx);
                current_base = mean(I_seg(t_seg >= P_self.t_base(1) & t_seg < P_self.t_base(2)));
                current_new = I_seg(keep_idx) - current_base;
                if ~isempty(current_all)
                    dev = mean(current_all(end-M: end)) - mean(current_new(1: M+1));
                    if abs(dev) / std(current_new(1: M+1)) > 5
                        % current_new = current_new + dev;
                        fprintf('SampleRetention: inconsistent current transient.\n');
                    end
                end

                timeVec_all = [timeVec_all; t_shifted]; %#ok<AGROW>
                current_all = [current_all; current_new];     %#ok<AGROW>

                win_all(i) = win_prev;
                keep_idx_cell{i} = keep_idx;
            end

            original_current = rmmissing(original_current, 'MinNumMissing', length(windows));

            % One-time SMU initialization (SampleTransient skips this via
            % skip_init_shutdown = true)
            obj.B1500.smooth_zero(20, [G.Offset_channel, G.D]);
            obj.B1500.write(sprintf('CL %g', G.Offset_channel));
            source_params = struct();
            source_params(1).type    = 'V';
            source_params(1).channel = G.D;
            source_params(1).range   = P_sub.VRange;
            source_params(1).value   = P_sub.VZero;
            source_params(1).comp    = 0.1;
            obj.B1500.smooth_force(1, source_params);

            gate_timeVec_all = [];
            gate_current_all = [];
            original_gate_current = NaN(target_record_length * 2, length(windows));

            for i = 1:length(win_all)
                win = win_all(i);
                keep_idx = keep_idx_cell{i};

                % Scale sample_rate so that record_length stays approximately
                % constant across all observation windows
                new_sample_rate = target_record_length / win;
                repeat_count = P_self.repeat_counts(i);

                obj.SubTransient.update_parameter( ...
                    mode = 'gate', ...
                    horizontal_window   = win, ...
                    horizontal_scale    = win / 10, ...
                    sample_rate         = new_sample_rate, ...
                    FastFrame_count     = repeat_count, ...
                    record_length       = win * new_sample_rate ...  % scope may round
                );

                obj.SubTransient.PulseGenerator.update_parameter( ...
                    repeat = repeat_count ...
                ); 

                obj.SubTransient.run();

                % Extract average trace: column 1 = frame 0 (MSO44 summary/average frame)
                t_seg = obj.SubTransient.Results.timeVector;      % [N x 1]
                valid_start = ceil(repeat_count / 50);
                I_seg_all = obj.SubTransient.Results.currentMatrix(:, valid_start:end); % [N x X]
                I_seg = mean(I_seg_all, 2);

                original_gate_current(1: length(I_seg), i) = I_seg;

                % Shift time axis so segments chain sequentially
                t_shifted = t_seg(keep_idx);
                current_base = mean(I_seg(t_seg >= P_self.t_base(1) & t_seg < P_self.t_base(2)));
                current_new = I_seg(keep_idx) - current_base;
                if ~isempty(gate_current_all)
                    dev = mean(gate_current_all(end-M: end)) - mean(current_new(1: M+1));
                    if abs(dev) / std(current_new(1: M+1)) > 5
                        fprintf('SampleRetention: inconsistent gate current transient.\n');
                    end
                end

                gate_timeVec_all = [gate_timeVec_all; t_shifted]; %#ok<AGROW>
                gate_current_all = [gate_current_all; current_new];     %#ok<AGROW>
            end

            if length(current_all) ~= length(gate_current_all)
                fprintf('SampleRetention Warning: inconsistent length between source current and gate current waveforms.\n')
                gate_current_int = interp1(gate_timeVec_all, gate_current_all, timeVec_all, method, 'extrap');
            else
                timeDiff = max(timeVec_all - gate_timeVec_all);
                [~, idx] = max(abs(timeDiff)); 
                furthest_timeDiff = timeDiff(idx);
                fprintf('Max time diffrence between source and gain acquisitions: %.2e second.\n', furthest_timeDiff);
                gate_current_int = gate_current_all;
            end

            original_gate_current = rmmissing(original_gate_current, 'MinNumMissing', length(windows));

            obj.Results.set( ...
                VRead                       = P_sub.VRead, ...
                timeVector                  = timeVec_all, ...
                currentMatrix               = current_all, ...
                gateCurrentMatrix           = gate_current_all, ...
                originalCurrentMatrix       = original_current, ...
                originalGateCurrentMatrix   = original_gate_current, ...
                sourceCurrentMatrix         = current_all - gate_current_int, ...
                timeVector_gate    = gate_timeVec_all, ...
                tOffset            = P_self.t_offset, ...
                horizontal_windows = win_all ...
            );

            obj.updateMonitor();
            obj.saveMonitor();

            % Unified shutdown (replaces the per-run shutdown suppressed in SubTransient)
            obj.B1500.smooth_zero(1, G.D);
            obj.B1500.shutdown(true);
        end
    end

    methods (Static)
        function plotResults(ax, results)
            % Plot only the concatenated average trace on a log time axis.
            % Scatter/density data from individual frames is not shown here.
            if ~isfield(results, 'timeVector') || isempty(results.timeVector)
                return;
            end

            t = results.timeVector - results.tOffset - 1e-7;
            I_all = results.currentMatrix;  % [N x 1]
            I_gate = results.gateCurrentMatrix;  % [N x 1]
            I_source = results.sourceCurrentMatrix;  % [N x 1]

            hold(ax, 'on');
            set(ax, 'Layer', 'top');
            plot(ax, t, I_all, 'Color', [1 0 0], 'LineWidth', 2);
            plot(ax, t, I_gate, 'Color', [0 1 0], 'LineWidth', 2);
            plot(ax, t, I_source, 'Color', [0 0 1], 'LineWidth', 2);
            legend({sprintf('A: V_{ds} = %d mV', round(results.VRead * 1e3)), ...
                'B: V_{ds} = 0 mV', 'A-B'}, "Interpreter", "tex", "Location", ...
                "best");
            set(ax, 'XScale', 'log');
            xlabel(ax, 'Time [s]');
            ylabel(ax, 'Current [A] (offset removed)');
            grid(ax, 'on');
            box(ax, 'on');
            hold(ax, 'off');
        end
    end
end