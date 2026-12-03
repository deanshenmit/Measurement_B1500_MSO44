classdef ReadOnce < TestModes.ActionBaseMode
    % Perform a single B1500 sampling measurement to estimate device conductance
    %{
    PHYSICAL EXPERIMENT
      Quick "read-the-conductance" primitive. Apply VRead to the Force
      terminal (default D), keep Gnd_terms at 0 V, optionally hold a DC
      gate voltage Vg_read via SPGU channel 1. Take readSamples sampling
      points and divide by VRead to estimate conductance G. Used as the
      readout of higher-level memristor / synaptic experiments.

    INPUTS (.self)
      ADCIntMode/ADCFactor    SMU integration setup (PLC by default).
      IComp 2e-3              compliance (A).
      IRange 0 / VRange 11    range codes (auto / 2 V).
      VRead 0.1               applied read voltage on Force_term (V).
      readDelay 0             delay before first sample (s).
      sampleRate 1            inter-sample interval (s).
      readSamples 1           number of samples.
      mode 'PG'               SPGU mode (only relevant when Vg_read is
                              set); auto-set to 'PG' if Vg_read non-NaN.
      Vg_read NaN             optional DC gate voltage on SPGU ch 1 (V).
      loadZ 1e6               SPGU load resistance (Ω).
      Gnd_terms []            terminal labels held at 0 V.
      Read_terms "D"          terminals to measure I from.
      Force_term "D"          terminal sourcing VRead.
      .global S/D             terminal->channel map.
      .global gateSafetyEnabled: reject DC |Vg_read|>=0.5V before commands.

    OUTPUT TREE
      allCurrents   [readSamples x Mr]  per-Read_term current samples (A).
      ITerminals    [1 x Mr] string     column → terminal map.
      timeVector    [readSamples x 1]   timestamps (s).
      current       [readSamples x 1]   "branch" current (drain-source
                                        symmetric subtraction when 2
                                        reads include the force, else
                                        the measured current directly).
      G             scalar              current / VRead (S).

    PLOTS
      None (action mode).
    %}

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                ADCIntMode  = 2, ...     % 0 - Auto, 1 - Manual, 2 - PLC
                ADCFactor   = 3, ...    % integration time coefficient (PLC N)
                IComp       = 2e-3, ...  % A, current compliance
                IRange      = 0, ...     % current range (0 = auto)
                VRange      = 11, ...    % voltage range code
                VRead       = 0.1, ...   % V, read voltage applied to S
                readDelay   = 0, ...     % s, delay before first sample
                sampleRate  = 1, ...     % s, sampling interval
                readSamples = 1, ...     % number of samples per read
                mode        = 'PG', ...
                Vg_read     = NaN, ...   % V, DC gate voltage via SPGU (NaN = skip)
                loadZ       = 1e6, ...    % Ohm, SPGU load impedance (if Vg_read used)
                Gnd_terms = [], ...      % List of terminals to be grounded
                Read_terms = "D", ...  % List of terminals to be read
                Force_term = "D" ...   % The terminal to sweep
            );
            defaults.global = struct( ...
                S = 7, ...
                D = 6 ...
            );
        end
    end

    methods
        function obj = ReadOnce(varargin)
            obj@TestModes.ActionBaseMode(varargin{:});

            [P,G] = obj.getParam();

            if P.isDefined('Vg_read') && ~isnan(P.Vg_read)
                P.set(mode = 'PG');
            end

            gndChannels = zeros(1, numel(P.Gnd_terms));
            for sidx = 1:numel(P.Gnd_terms)
                gndChannels(sidx) = G.(P.Gnd_terms(sidx));
            end
            
            readChannels = zeros(1, numel(P.Read_terms));
            for sidx = 1:numel(P.Read_terms)
                readChannels(sidx) = G.(P.Read_terms(sidx));
            end
            
            P.set( ...
                Gnd_channels = gndChannels, ...
                Read_channels = readChannels, ...
                Force_channel = G.(P.Force_term) ...
            );

        end
    end

    methods (Access = protected)
        function runExp(obj)
            [P,G] = obj.getParam();
            isGateOn = P.isDefined('Vg_read') && ~isnan(P.Vg_read);
            if isGateOn && Utils.GateSafety.enabled(G)
                Utils.GateSafety.dc(P.Vg_read);
            end

            % Initialize ADC type, integration time, measurement ranges, and filter
            % Handles: AAD, CMM, CN, RI, FL, AIT, AZ
            % Maybe you want to initialize ahead in other testModes
            % obj.B1500.initialize_SMU([P.Force_channel, P.Gnd_channels], P.toStruct());
            for channel = [P.Force_channel, P.Gnd_channels]
                obj.B1500.write(sprintf('CN %g', channel));
                obj.B1500.SwitchOn = true;
            end

            % Optional: apply DC gate voltage via SPGU
            if isGateOn
                % Handles: SIM 0, ODSW 1,0,0, SER 1,loadZ
                % Maybe you want to initialize ahead in other testModes
                % obj.B1500.initialize_SPGU(P.toStruct());

                obj.B1500.write('SPRM 0');              % Free run
                obj.B1500.write('SPM 1,0');             % DC voltage output mode
                obj.B1500.write(sprintf('SPV 1,0,%g', P.Vg_read));
                % SPV chnum, src, base: src=0, base=Vg_read for DC mode
            end

            % Configure sampling measurement timing
            obj.B1500.write(sprintf('MT %g,%g,%g,0', ...
                P.readDelay, P.sampleRate, P.readSamples));
            % MT h_bias, interval, number [,h_base]

            % Force VRead and configure sampling measurement
            obj.B1500.write(sprintf('MV %g,%g,%g,%g,%g', ...
                P.Force_channel, P.VRange, P.VRead, P.VRead, P.IComp));
            % MV chnum, vrange, base, bias [,Icomp]

            % Set measurement mode: Sampling on S
            obj.B1500.write(['MM 10',sprintf(',%g', P.Read_channels)]);
            % MM mode, chnum: mode 10 = Sampling

            % Force GND
            for cidx = 1:numel(P.Gnd_channels)
                obj.B1500.write(sprintf('DV %g,%g,0,%g', P.Gnd_channels(cidx),...
                    P.VRange, P.IComp));
            end

            % Reset timestamp
            obj.B1500.write('TSR');

            % Apply SPGU setup if Vg_read is active
            if isGateOn
                obj.B1500.write('CN 1');
                obj.B1500.write('SPUPD 1');
            end

            % Execute measurement and wait for completion
            obj.B1500.executeMeasurement('XE', 'OPC');

            % Fetch raw data from B1500 output buffer
            output = obj.B1500.fetchData();

            % Disable S, D, and SPGU channels
            obj.B1500.shutdown(true);

            % Find S channel current samples and compute conductance vector
            if any([output.isError])
                error("ReadOnce:SamplingError", "Error during Measurement.")
            end
            currentChannels = [output([output.isMeasure] & [output.isCurrent]).channel];
            if isempty(currentChannels)
                error('ReadOnce:NoData', 'No valid current data found.');
            end
            allCurrents = [output([output.isMeasure] & [output.isCurrent]).data];
            ITerminals = obj.B1500.mapChannelsToTerms(currentChannels, ...
                P.Read_channels, P.Read_terms);
            timeVector = [output([output.isTime]).data];
            obj.Results.set( ...
                allCurrents = allCurrents, ...
                ITerminals = ITerminals, ...
                timeVector = timeVector ...
            );
            if isscalar(ITerminals)
                obj.Results.set(current = obj.Results.allCurrents);
            elseif ismember(obj.Results.VTerminal, obj.Results.ITerminals)
                if numel(obj.Results.ITerminals) == 2
                    obj.Results.set(current = (obj.Results.allCurrents( ...
                        obj.Results.ITerminals == obj.Results.VTerminal) - ...
                        obj.Results.allCurrents(obj.Results.ITerminals ...
                        ~= obj.Results.VTerminal)) / 2);
                else
                    obj.Results.set(current = obj.Results.allCurrents( ...
                        obj.Results.ITerminals == obj.Results.VTerminal));
                end
            else
                cidx = find(mean(obj.Results.allCurrents) > 0, 1);
                obj.Results.set(current = obj.Results.allCurrents(cidx));
            end
            obj.Results.set(G = obj.Results.current / P.VRead);
            
        end
    end
end
