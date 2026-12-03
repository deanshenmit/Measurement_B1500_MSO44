classdef GateCheck < TestModes.BaseMode
    % Current-voltage sweep on gate using SPGU
    %{
    PHYSICAL EXPERIMENT
      Combined gate-leakage / FET sanity check. Three nested modes run
      in sequence:
        1. IVBinarySearch        find Vg that nulls drain current.
        2. IVSweep (refined)      narrow IV around the binary-search hit
                                  to refine the zero-current voltage.
        3. ReadOnce loop          step Vg from V_start to V_stop (and
                                  back if Sweep_double) via SPGU, sample
                                  drain current at each Vg.
      Linear fit of Ig vs Vg gives the gate leakage; aborts with
      GateCheck:DeviceBreakdown if it exceeds leakage_limit.

    INPUTS (.self unless noted)
      V_start, V_stop      -1, 1   gate sweep endpoints (V)
      V_step               0.5     gate step (V)
      Sweep_double         true    sweep up then down for hysteresis
      leakage_limit        1e-6    trip level (A/V) for breakdown error
      .global S/D/G        terminal map (channels)
      .global TIA_gain     V/A
      .IVSweep.self        IVSweep parameters (refined sweep around Vg0)
      .IVBinarySearch.self IVBinarySearch parameters (initial seed)
      .ReadOnce.self       ReadOnce parameters (per-Vg drain reads)
      global.gateSafetyEnabled validates the entire DC gate range and binary
      search bias before any sub-mode; main_exp now uses +/-0.2V low-field IV.

    OUTPUT TREE
      VZero       1            refined zero-current Vg (V)
      VgSeq       [N x 1]      stepped gate voltages (V)
      IgSeq       [N x 1]      drain current at each Vg (A)
      Leakage     1            -slope of linear fit (A/V); positive means
                               leakage current per gate volt.
      (sub-mode results live under Logger.Results.GateCheck.<sub>.self)

    PLOTS
      plotResults draws Ig (nA) vs Vg (V) — single red trace.
    %}

    properties
        IVSweep
        BinarySearch   % Binary search instance
        ReadMode
    end
    
    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                V_start = -1, ... % V
                V_stop = 1, ...   % V
                V_step = 0.5, ...  % V
                Sweep_double = true, ... 
                leakage_limit = 1e-6 ... % leakage limit @1V that triggers error
            );
            defaults.global = struct( ...
                S = 7, ...
                D = 6, ...
                G = 8, ...
                TIA_gain = 1e4 ...    % V/A
            );
            defaults.IVSweep.self = struct( ...
                VRange = 5, ...        % 5 - Voltage measurement range 500mV
                ADCFactor = 30, ...     % 3 - 0.05 s for PLC
                IRange = 9, ...       % 9 - Current measurement range 10pA
                Read_terms = "D", ...  % List of terminals to be read
                Force_term = "D", ...   % The terminal to sweep
                Sweep_double = true ... 
            );
            defaults.IVBinarySearch.self = struct( ...
                ADCIntMode = 2, ...    % 0 - Auto 1 - Manual 2 - PLC
                ADCFactor = 30, ...     % 3 - 0.05 s for PLC
                IRange = 12, ...       % 16 - Current measurement range 100uA
                VRange = 5, ...        % 5 - Voltage measurement range 500mV
                V_start = -2e-3, ... % V
                V_stop = 2e-3, ...   % V
                IComp = 1e-4, ...  % A
                I_target = 0, ...  % A
                I_limit = 1e-10, ...   % A
                mode        = 'PG', ...
                Vg_read     = NaN, ...   % V, DC gate voltage via SPGU (NaN = skip)
                loadZ       = 1e6, ...    % Ohm, SPGU load impedance (if Vg_read used)
                Gnd_terms = [], ...      % List of terminals to be grounded
                Read_term = "D", ...  % The terminal to be read
                Force_term = "D" ...   % The terminal to sweep
            );
            defaults.ReadOnce.self = struct( ...
                ADCIntMode  = 2, ...     % 0 - Auto, 1 - Manual, 2 - PLC
                ADCFactor   = 50, ...    % integration time coefficient (PLC N)
                IComp       = 2e-3, ...  % A, current compliance
                IRange      = 13, ...     % current range (0 = auto)
                VRange      = 5, ...    % voltage range code
                readDelay   = 0, ...     % s, delay before first sample
                sampleRate  = 1, ...     % s, sampling interval
                readSamples = 1, ...     % number of samples per read
                loadZ       = 1e6, ...    % Ohm, SPGU load impedance (if Vg_read used)
                Gnd_terms   = [], ...      % List of terminals to be grounded
                Read_terms  = "D", ...  % List of terminals to be read
                Force_term  = "D" ...   % The terminal to sweep
            );
        end
    end

    methods
        function obj = GateCheck(b15, scope, overrides, pathArray, logger)
            % CONSTRUCTOR: Handles Configuration Phase.
            % The logic runs once when the object is created.
            obj@TestModes.BaseMode(b15, scope, overrides, pathArray, logger);

            % Calculate some parameters
            [P, G] = obj.getParam();

            P.softAdd( ...
                IComp = 1 / G.TIA_gain, ...
                No_steps = floor((P.V_stop - P.V_start) / P.V_step + 1) ...
            );       
            P.set( ...
                V_step = (P.V_stop - P.V_start) / (P.No_steps - 1) ...
            );
            obj.IVSweep = TestModes.IVSweep(b15, scope, ...
                obj.Params, obj.getFullPath(), logger);
            obj.BinarySearch = TestModes.IVBinarySearch(b15, scope, ...
                obj.Params, obj.getFullPath(), logger);
            Vg_set = (max(P.V_start, P.V_stop) * 3 + min(P.V_start, P.V_stop)) / 4;
            obj.BinarySearch.update_parameter(Vg_read = Vg_set);
            
            obj.ReadMode = TestModes.ReadOnce(b15, scope, ...
                obj.Params, obj.getFullPath());
        end
    end
    
    methods (Access = protected)
        function runExp(obj)
            % RUN Execution loop
            [P,G] = obj.getParam();
            R = obj.getParam('ReadOnce');
            if Utils.GateSafety.enabled(G)
                Utils.GateSafety.dc([P.V_start P.V_stop]);
                B=obj.BinarySearch.getParam(); Utils.GateSafety.dc(B.Vg_read);
            end

            obj.BinarySearch.run();
            V_force_raw = obj.BinarySearch.Results.VSearch;

            obj.IVSweep.update_parameter( ...
                V_start = V_force_raw - 1e-4, ...
                V_stop = V_force_raw + 1e-4, ...
                V_step = 25e-6 ...
                );
            obj.IVSweep.run();
            V_force = obj.IVSweep.Results.VSearchStart;

            obj.ReadMode.update_parameter(VRead = V_force);
            obj.Results.set(VZero = V_force);

            % Initialize SMU, SPGU
            obj.B1500.initialize_SMU([R.Force_channel, ...
                R.Gnd_channels], R.toStruct());
            obj.B1500.initialize_SPGU(R.toStruct());

             
            VgSeq = P.V_start:P.V_step:P.V_stop;
            if P.Sweep_double
                VgSeq = [VgSeq, fliplr(VgSeq)];
            end
            obj.Results.set(VgSeq = VgSeq);
            IgSeq = NaN(1, length(VgSeq));
            for i = 1:length(VgSeq)
                % Specify parameters of the staircase voltage source
                obj.ReadMode.update_parameter(Vg_read = VgSeq(i));
                
                obj.ReadMode.run();

                IgSeq(i) = mean(obj.ReadMode.Results.current);     
            end
            
            % Post-processing
            if P.Sweep_double
                N_half = floor(length(IgSeq)) / 2;
                IgAvg = (IgSeq(1:N_half) + IgSeq(end:-1:end-N_half+1)) / 2;
                VgAvg = VgSeq(1:N_half);
                fitting = polyfit(VgAvg, IgAvg, 1);
            else
                fitting = polyfit(VgSeq, IgSeq, 1);
            end
            leakage = -fitting(1);

            obj.Results.set( ...
                IgSeq = IgSeq, ...
                Leakage = leakage ...
                );

            if ~isempty(P.leakage_limit) && ~isnan(P.leakage_limit) && leakage > P.leakage_limit
                error('GateCheck:DeviceBreakdown', ...
                    'Gate leakage slope %.2e A/V over [%g,%g] V exceeds %.2e A/V.', ...
                    leakage,min(VgSeq),max(VgSeq),P.leakage_limit);
            else
                fprintf('Gate leakage slope over [%g,%g] V: %.2e A/V\n', ...
                    min(VgSeq),max(VgSeq),leakage);
            end

            obj.updateMonitor();
            obj.saveMonitor();

            % Shutdown
            obj.B1500.shutdown(true);
            
        end
    end
    
    methods (Static)
        function plotResults(ax, results)
            % plotResults visualizes the measurement.
            % It handles both tests with error and final results
            
            % Plot data
            hold(ax, 'on');
            set(ax, 'Layer', 'top');
            plot(ax, results.VgSeq, results.IgSeq * 1e9, 'Color', [1 0 0], 'LineWidth', 3);
            xlabel(ax, 'Voltage [V]', 'Interpreter', 'latex');
            ylabel(ax, 'Current [nA]', 'Interpreter', 'latex');
            grid(ax, 'on');
            box(ax, 'on');
            hold(ax, 'off');
        end
    end
end
