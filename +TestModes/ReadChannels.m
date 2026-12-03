classdef ReadChannels < TestModes.ActionBaseMode
    % Perform a multiple-channel B1500 sampling measurement with given forcing condition
    %{
    PHYSICAL EXPERIMENT
      Apply DC bias on the listed channels (SMU + optional SPGU DC) and
      run a B1500 sampling measurement (MM 10) over readSamples points
      at sampleRate spacing, returning per-channel current and voltage
      time series. Used as a multi-channel readout primitive.

    INPUTS (.self)
      ADCIntMode 2 / ADCFactor 3   SMU integration (PLC).
      skip_init_shutdown   true    skip SMU/SPGU init + ramp-down.
      IComp/VComp/IRange/VRange    compliance + range codes.
      readDelay     0              delay before first sample (s).
      sampleRate    0.05           inter-sample interval (s).
      readSamples   20             number of samples.
      Channels      [1,6,7,8]      B1500 channels to bias.
      Types         'VVVV'         per-channel force type.
      Values        [0,0,0,0]      per-channel force value (V or A).

    OUTPUT TREE
      currentChannels   [1 x Mc]  channel ids that returned current.
      allCurrents       [N x Mc]  current samples (A).
      voltageChannels   [1 x Mv]  channel ids that returned voltage.
      allVoltages       [N x Mv]  voltage samples (V).
      timeVector        [N x 1]   sample timestamps (s).

    PLOTS
      None (action mode).

    GOTCHAS
      - Errors out (ReadOnce:SamplingError) if any channel raises
        compliance/overflow during the sample window.
      - For long sample runs increase B1500 timeout via the driver's
        VisaObj.Timeout before calling.
    %}

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                ADCIntMode  = 2, ...     % 0 - Auto, 1 - Manual, 2 - PLC
                ADCFactor   = 3, ...     % integration time coefficient (PLC N)
                skip_init_shutdown = true, ...
                IComp       = 100e-3, ...  % A, current compliance
                VComp       = 5, ...     % V, voltage compliance
                IRange      = 0, ...     % current range (0 = auto)
                VRange      = 50, ...    % voltage range code
                readDelay   = 0, ...     % s, delay before first sample
                sampleRate  = 0.05, ...     % s, sampling interval
                readSamples = 20, ...     % number of samples per read
                Channels    = [1,6,7,8], ...   % forcing channels
                Types       = 'VVVV',    ...   % forcing types
                Values      = [0,0,0,0] ...   % forcing values
            );
        end
    end
    
    methods
        function obj = ReadChannels(varargin)
            % CONSTRUCTOR: Handles Configuration Phase.
            % The logic runs once when the object is created.
            obj@TestModes.ActionBaseMode(varargin{:});

            % Calculate some parameters
            P = obj.getParam();

            if P.isDefined('Channels') && any(ismember([1,102], P.Channels))
                P.set(mode = 'PG');
                P.softAdd( ...
                    loadZ = 1e6, ...
                    Ranges = zeros(1, numel(P.Channels)), ...
                    Comps = zeros(1, numel(P.Channels)) ...
                );
            end

            for i = 1: numel(P.Channels)
                if P.Types(i) == 'V'
                    P.Ranges(i) = P.VRange;
                    P.Comps(i) = P.IComp;
                else
                    P.Ranges(i) = P.IRange;
                    P.Comps(i) = P.VComp;
                end
            end
        end
    end
    
    methods (Access = protected)
        function runExp(obj)
            % RUN Execution loop
            P = obj.getParam();
            isGateOn = P.isDefined('Channels') && any(ismember([1,102], P.Channels));

            % Initialize ADC type, integration time, measurement ranges, and filter
            % Handles: AAD, CMM, CN, RI, FL, AIT, AZ
            % Maybe you want to initialize ahead in other testModes
            if ~P.skip_init_shutdown
                % Initialize SMU
                obj.B1500.initialize_SMU(P.Channels, P.toStruct());
            end


            % Configure sampling measurement timing
            obj.B1500.write(sprintf('MT %g,%g,%g,0', ...
                P.readDelay, P.sampleRate, P.readSamples));
            % MT h_bias, interval, number [,h_base]

            % Set measurement mode: Sampling on S
            obj.B1500.write(['MM 10',sprintf(',%g', P.Channels(P.Channels > 1 & P.Channels < 100))]);
            % MM mode, chnum: mode 10 = Sampling

            for idx = 1:numel(P.Channels)
                if P.Channels(idx) > 1 && P.Channels(idx) < 100
                    obj.B1500.write(sprintf('D%s %g,%g,%g,%g', P.Types(idx), P.Channels(idx), ...
                        P.Ranges(idx), P.Values(idx), P.Comps(idx)));
                end
            end

            % Optional: apply DC gate voltage via SPGU
            if isGateOn
                
                if ~P.skip_init_shutdown
                    % Initialize SPGU
                    % Handles: SIM 0, ODSW 1,0,0, SER 1,loadZ
                    obj.B1500.initialize_SPGU(P.toStruct());
                end

                for idx = 1:numel(P.Channels)
                    if P.Channels(idx) == 1 || P.Channels(idx) == 102
                        obj.B1500.write('SPRM 0');              % Free run
                        obj.B1500.write(sprintf('SPM %g,0', P.Channels(idx)));             % DC voltage output mode
                        obj.B1500.write(sprintf('SPV %g,0,%g', P.Channels(idx), P.Values(idx)));
                        obj.B1500.write(sprintf('CN %g', P.Channels(idx)));
                        obj.B1500.write(sprintf('SPUPD %g', P.Channels(idx)));
                        % SPV chnum, src, base: src=0, base=Vg_read for DC mode
                    end
                end
                
            end

            % Execute measurement and wait for completion
            obj.B1500.executeMeasurement('XE', 'OPC');

            % Fetch raw data from B1500 output buffer
            output = obj.B1500.fetchData();

            % Find S channel current samples and compute conductance vector
            if any([output.isError])
                error("ReadOnce:SamplingError", "Error during Measurement.")
            end

            currentOutput = output([output.isMeasure] & [output.isCurrent]);
            currentChannels = [currentOutput.channel];
            allCurrents = [currentOutput.data];

            voltageOutput = output([output.isMeasure] & [output.isVoltage]);
            voltageChannels = [voltageOutput.channel];
            allVoltages = [voltageOutput.data];

            if isempty(currentChannels) && isempty(voltageChannels)
                error('ReadOnce:NoData', 'No valid measurement data found.');
            end

            timeVector = [output([output.isTime]).data];
            obj.Results.set( ...
                currentChannels = currentChannels, ...
                allCurrents = allCurrents, ...
                voltageChannels = voltageChannels, ...
                allVoltages = allVoltages, ...
                timeVector = timeVector ...
            );

            % Disable channels
            if ~P.skip_init_shutdown
                obj.B1500.smooth_zero(10, P.Channels(P.Channels > 1 & P.Channels < 100));
                obj.B1500.shutdown(true);
            end

        end
    end
    
end
