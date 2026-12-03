classdef IVBinarySearch < TestModes.BaseMode
    % Binary search to find voltage that gives target current
    %{
    PHYSICAL EXPERIMENT
      Use the B1500's hardware binary-search measurement (MM 15) to find
      the source voltage on Force_term that yields current I_target on
      Read_term, within tolerance I_limit. Optionally hold a DC gate
      voltage Vg_read on SPGU channel 1 during the search. Faster and
      tighter than scripting our own bisection in MATLAB.

    INPUTS (.self)
      ADCIntMode 2 / ADCFactor 30   PLC integration setup.
      IRange 12 / VRange 5          range codes.
      V_start, V_stop  -10e-3, 10e-3  search window (V).
      IComp 1e-4                    compliance (A).
      I_target 0                    target current (A).
      I_limit 1e-10                 acceptable error band (A; raised to
                                     100 pA if user tries smaller).
      mode 'PG'                     SPGU mode if Vg_read used.
      Vg_read NaN                   optional gate voltage (V).
      loadZ 1e6                     SPGU load impedance.
      Gnd_terms / Read_term / Force_term   terminals.
      .global S/D/G                 channel map.
      .global gateSafetyEnabled: reject DC |Vg_read|>=0.5V before commands.

    OUTPUT TREE
      VSearch    scalar             voltage where ISense ≈ I_target (V).
      ISense     scalar             measured current at VSearch (A).
      Console output: target, tolerance, final V/I, |error|, gate bias.

    PLOTS
      None (NoFig=true).
    %}

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                ADCIntMode = 2, ...    % 0 - Auto 1 - Manual 2 - PLC
                ADCFactor = 30, ...     % 3 - 0.05 s for PLC
                IRange = 12, ...       % 16 - Current measurement range 100uA
                VRange = 5, ...        % 5 - Voltage measurement range 500mV
                V_start = -10e-3, ... % V
                V_stop = 10e-3, ...   % V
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
            defaults.global = struct( ...
                S = 7, ...
                D = 6, ...
                G = 8 ...
            );
        end
    end

    methods
        function obj = IVBinarySearch(varargin)
            % CONSTRUCTOR: Handles Configuration Phase.
            % The logic runs once when the object is created.
            obj@TestModes.BaseMode(varargin{:});
            obj.NoFig = true;

            % Calculate some parameters
            [P, G] = obj.getParam();

            if P.isDefined('Vg_read') && ~isnan(P.Vg_read)
                P.set(mode = 'PG');
            end

            gndChannels = zeros(1, numel(P.Gnd_terms));
            for sidx = 1:numel(P.Gnd_terms)
                gndChannels(sidx) = G.(P.Gnd_terms(sidx));
            end
            
            P.set( ...
                Gnd_channels = gndChannels, ...
                Read_channel = G.(P.Read_term), ...
                Force_channel = G.(P.Force_term) ...
            );

            % I_limit threshold
            if P.I_limit < 1e-10
                P.set(I_limit = 1e-10);
                fprintf('Too small current search tolerance. Set to 100 pA instead.');
            end
        end
    end
    
    methods (Access = protected)
        function runExp(obj)
            % Run Binary Search

            [P,G] = obj.getParam();
            isGateOn = P.isDefined('Vg_read') && ~isnan(P.Vg_read);
            if isGateOn && Utils.GateSafety.enabled(G)
                Utils.GateSafety.dc(P.Vg_read);
            end

            % Initialize SMU channels
            obj.B1500.initialize_SMU([P.Force_channel, ...
                P.Gnd_channels], P.toStruct());

            % Optional: apply DC gate voltage via SPGU
            if isGateOn
                % Handles: SIM 0, ODSW 1,0,0, SER 1,loadZ
                % Maybe you want to initialize ahead in other testModes
                obj.B1500.initialize_SPGU(P.toStruct());

                obj.B1500.write('SPRM 0');              % Free run
                obj.B1500.write('SPM 1,0');             % DC voltage output mode
                obj.B1500.write(sprintf('SPV 1,0,%g', P.Vg_read));
                % SPV chnum, src, base: src=0, base=Vg_read for DC mode
            end

            % Binary search measurement mode
            obj.B1500.write('MM 15');

            % Normal mode (0), abort disabled (1), post = 3
            obj.B1500.write('BSM 0,1,3');

            % Return search data + sense data
            obj.B1500.write('BSVM 1');

            % Set current monitor (limit mode)
            obj.B1500.write(sprintf('BGI %g,0,%g,%g,%g', ...
                P.Read_channel, ...
                P.I_limit, ...
                P.IRange, ...
                P.I_target));

            % Set voltage search source
            obj.B1500.write(sprintf('BSV %g,%g,%g,%g,%g', ...
                P.Force_channel, ...
                P.VRange, ...
                P.V_start, ...
                P.V_stop, ...
                P.IComp));

            % Ground other terminals
            for k = 1:numel(P.Gnd_channels)
                obj.B1500.write(sprintf('DV %g,%g,0,%g', ...
                    P.Gnd_channels(k), P.VRange, P.IComp));
            end

            % Apply SPGU setup if Vg_read is active
            if isGateOn
                obj.B1500.write('CN 1');
                obj.B1500.write('SPUPD 1');
            end

            % ---- Execute measurement ----
            obj.B1500.executeMeasurement("XE","OPC");

            output = obj.B1500.fetchData();

            % Extract trajectory
            Vsearch = [output([output.isVoltage]).data];
            Isense  = [output([output.isCurrent]).data];

            if isempty(output) || any([output.isError])
                warning('BinarySearchZero:BadData', ...
                    'Binary search returned no reasonable data.');
            end

            % Store results
            obj.Results.set( ...
                VSearch = Vsearch, ...
                ISense = Isense ...
            );

            % Console output (no warning, no error)
            fprintf('--- Binary Search Result ---\n');
            fprintf('Target Current: %.2e A\n', P.I_target);
            fprintf('Tolerance (limit): %.2e A\n', P.I_limit);
            fprintf('Final Voltage: %.2e V\n', obj.Results.VSearch);
            fprintf('Final Current: %.2e A\n', obj.Results.ISense);
            fprintf('Absolute Error: %.2e A\n', ...
                abs(obj.Results.ISense - P.I_target));
            fprintf('Gate Bias: %.2e V\n', P.Vg_read);

            % Shutdown
            obj.B1500.shutdown(true);
        end
    end
end
