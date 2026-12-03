classdef PulseUDRead < TestModes.BaseMode
    % Alternating up/down pulse train with B1500 conductance reads between pulses
    %{
    PHYSICAL EXPERIMENT
      Cycle of: read conductance → fire `group` up-pulses (PulseOnce
      direction='up') → read → fire `group` dn-pulses → read, repeated
      until either max counts (no_up/no_dn) are exhausted OR the
      conductance leaves the [cap_dn, cap_up] window. Each cycle replays
      `repeat` times. Used historically as the canonical "potentiation/
      depression" memristor characterization (preserves the original
      pulse_up_down_with_read.m flow).

    INPUTS (.self)
      group 1                pulses per direction call.
      repeat 1                up/dn cycles.
      no_up 100 / no_dn 100   max steps per direction per cycle.
      cap_up 1e0 / cap_dn 1e-9   conductance limits (S).
      readPause 0             gap between pulse and read (s).
      dnFirst false           start with down on first cycle?
      printingPeriod 10       progress prints every N steps.
      .global S, D            terminal map.
      .ReadOnce.self          conductance-read sub-mode params.
      .PulseOnce.self         pulse sub-mode params.

    OUTPUT TREE
      GSequence   [N x 1]    chronological conductance reads (S).
                              N grows during the run; trimmed of trailing
                              NaNs at the end (NaNs serve as monitor gaps
                              before final assembly).
      V_up / V_dn / t_pulse  copied from PulseOnce for plot text.

    PLOTS
      plotResults: G(μS) vs pulse index, red dots; overlay text in upper
      left lists V_up/V_dn (V) and t_pulse (s) so the plot is
      self-describing.
    %}

    properties
        ReadMode   % ReadOnce sub-mode for conductance measurement
        PulseMode  % PulseOnce sub-mode for gate pulse application
    end

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                group           = 1, ...       % PulseOnceSUSD executions per conductance step
                repeat          = 1, ...        % number of up-down cycles
                no_up           = 100, ...     % max conductance steps in up direction per cycle
                no_dn           = 100, ...     % max conductance steps in down direction per cycle
                cap_up          = 1000e-3, ...  % S, upper conductance cap
                cap_dn          = 1e-9, ...   % S, lower conductance cap
                readPause       = 0, ...        % s, pause between pulse group and read
                dnFirst         = false, ...    % if true, start with down pulses in first cycle
                printingPeriod  = 10 ...      % steps between console progress updates
            );
            defaults.global = struct( ...
                S = 7, ...
                D = 6 ...
            );
            % ReadOnce sub-mode defaults
            defaults.ReadOnce.self = struct( ...
                ADCIntMode  = 2, ...      % 0 - Auto, 1 - Manual, 2 - PLC
                ADCFactor   = 20, ...     % integration time coefficient (PLC N)
                IComp       = 2e-3, ...   % A, current compliance
                IRange      = 0, ...      % current range (0 = auto)
                VRange      = 5, ...     % voltage range code
                VRead       = 0.1, ...    % V, read voltage applied to S
                readDelay   = 0, ...      % s, delay before first sample
                sampleRate  = 0.5, ...      % s, sampling interval
                readSamples = 1, ...      % number of samples per read
                Vg_read     = NaN, ...    % V, optional DC gate via SPGU during read
                loadZ       = 1e6 ...     % Ohm, SPGU load impedance
            );
            % PulseOnce sub-mode defaults 
            defaults.PulseOnce.self = struct( ...
                direction = 'up', ...
                V_up      = 7, ...      % V, up-pulse voltage
                V_dn      = -7, ...     % V, down-pulse voltage
                V_DS      = 0, ...        % V, drain voltage during pulsing
                IComp     = 2e-3, ...     % A, current compliance
                t_pulse   = 2e-7, ...   % s, pulse width
                t_rise    = 2e-7, ...    % s, pulse rise/fall time
                t_period  = 8e-7, ...   % s, pulse period
                burst     = 1, ...        % pulses per SPGU execution
                loadZ     = 1e6 ...       % Ohm, SPGU load impedance
            );
        end
    end

    methods
        function obj = PulseUDRead(b15, scope, overrides, pathArray, logger)
            obj@TestModes.BaseMode(b15, scope, overrides, pathArray, logger);

            % Pre-compute derived parameters from the merged final params
            P       = obj.getParam();
            P_pulse = obj.getParam('PulseOnce');
            R       = obj.getParam('ReadOnce');

            upNum  = floor(P.no_up / (P_pulse.burst * P.group));
            dnNum  = floor(P.no_dn / (P_pulse.burst * P.group));
            tot    = 1 + P.repeat * (upNum + dnNum) - upNum * P.dnFirst;
            seqLen = tot * R.readSamples;

            P.set( ...
                printingPeriod = min(P.printingPeriod, max(upNum, 1)), ...
                upNum  = upNum, ...
                dnNum  = dnNum, ...
                tot    = tot, ...
                seqLen = seqLen ...
            );

            obj.ReadMode  = TestModes.ReadOnce(b15, scope, obj.Params, ...
                obj.getFullPath());
            obj.PulseMode = TestModes.PulseOnce(b15, scope, obj.Params, ...
                obj.getFullPath());
        end
    end

    methods (Access = protected)
        function runExp(obj)
            P       = obj.getParam();
            P_pulse = obj.getParam('PulseOnce');
            R       = obj.getParam('ReadOnce');
            nS      = R.readSamples;

            upNum          = P.upNum;
            dnNum          = P.dnNum;
            isSym          = (upNum == dnNum);
            printingPeriod = P.printingPeriod;
            t              = 0;
            ts             = tic;
            idx            = 0;
            dispLength     = 0;

            %% Pre-allocate GSequence and store pulse metadata
            obj.Results.set( ...
                GSequence = NaN(P.seqLen, 1), ...
                V_up      = P_pulse.V_up, ...
                V_dn      = P_pulse.V_dn, ...
                t_pulse   = P_pulse.t_pulse ...
            );

            %% Initialization
            obj.B1500.initialize_SMU([R.Force_channel, ...
                R.Gnd_channels], R.toStruct());
            obj.B1500.initialize_SPGU(P_pulse.toStruct());

            %% Initial read
            G_vals   = obj.readG();
            currentG = mean(G_vals);
            obj.Results.GSequence(idx + 1 : idx + nS) = G_vals;
            idx = idx + nS;
            t   = t + 1;

            %% Main alternating pulse loop
            for r = 1:P.repeat
                % --- Up pulses ---
                for u = 1:upNum
                    if P.dnFirst
                        P.dnFirst = false;
                        break;
                    end

                    if currentG > P.cap_up
                        upNum = u;
                        if isSym, dnNum = upNum; end
                        break;
                    end

                    % Do not use update_parameter unless you want to keep
                    % pulse parameter for every burst
                    obj.PulseMode.update_parameter( ...
                        direction = 'up' ...
                    );
                    for g = 1:P.group
                        obj.PulseMode.run();
                        pause(P.readPause);
                    end
                    G_vals   = obj.readG();
                    currentG = mean(G_vals);
                    obj.Results.GSequence(idx + 1 : idx + nS) = G_vals;
                    idx = idx + nS;

                    if mod(t, printingPeriod) == 0
                        obj.updateMonitor();
                        fprintf(repmat('\b', 1, dispLength));
                        toPrint = sprintf('Done %.2f%%, Remaining Time %ds\n', ...
                            (t-1)/P.tot*100, round(toc(ts)*(P.tot-(t-1))/t));
                        fprintf('%s', toPrint);
                        dispLength = length(toPrint);
                    end
                    t = t + 1;
                end

                % --- Down pulses ---
                for d = 1:dnNum
                    if currentG < P.cap_dn
                        dnNum = d;
                        if isSym, upNum = dnNum; end
                        break;
                    end

                    obj.PulseMode.update_parameter( ...
                        direction = 'dn' ...
                    );
                    for g = 1:P.group
                        obj.PulseMode.run();
                        pause(P.readPause);
                    end
                    G_vals   = obj.readG();
                    currentG = mean(G_vals);
                    obj.Results.GSequence(idx + 1 : idx + nS) = G_vals;
                    idx = idx + nS;

                    if mod(t, printingPeriod) == 0
                        obj.updateMonitor();
                        fprintf(repmat('\b', 1, dispLength));
                        toPrint = sprintf('Done %.2f%%, Remaining Time %ds\n', ...
                            (t-1)/P.tot*100, round(toc(ts)*(P.tot-(t-1))/t));
                        fprintf('%s', toPrint);
                        dispLength = length(toPrint);
                    end
                    t = t + 1;
                end
            end

            %% Trim unused NaN tail
            obj.Results.GSequence = obj.Results.GSequence(1:idx);

            obj.updateMonitor();
            obj.saveMonitor();
        end
    end

    methods (Access = private)
        function G_vals = readG(obj)
            % Run ReadOnce and return conductance vector (length = readSamples)
            obj.ReadMode.run();
            G_vals = reshape(obj.ReadMode.Results.G, [], 1);
        end
    end

    methods (Static)
        function plotResults(ax, results)
            % NaN values from live monitoring display as gaps; trimmed in final results
            if ~isempty(results) && isfield(results, 'GSequence')
                G = results.GSequence * 1e6;
                plot(ax, G, 'r.', 'LineWidth', 3, 'MarkerSize', 8);
                ylabel(ax, 'Conductance [\muS]', 'Interpreter', 'tex');
                xlabel(ax, 'Pulse index');
                if isfield(results, 'V_up') && isfield(results, 'V_dn')
                    text(ax, 0.02, 0.98, ...
                        {sprintf('V_{up}/V_{dn} = %.2g/%.2g V', results.V_up, results.V_dn), ...
                         sprintf('t_{pulse} = %.2e s', results.t_pulse)}, ...
                        'Units', 'normalized', 'VerticalAlignment', 'top', ...
                        'HorizontalAlignment', 'left', 'Interpreter', 'tex');
                end
            end
        end
    end

end
