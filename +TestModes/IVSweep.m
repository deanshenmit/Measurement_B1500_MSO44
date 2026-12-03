classdef IVSweep < TestModes.BaseMode
    % Current-voltage sweep on designated terminals
    %{
    PHYSICAL EXPERIMENT
      Static (DC) staircase voltage sweep on a chosen "force" terminal
      while one or more "ground" terminals are held at 0 V and one or
      more "read" terminals are sampled. Optionally double-back (Sweep_double)
      to detect hysteresis. Linear least-squares fit of I vs V around 0
      yields conductance / resistance and the zero-crossing voltage
      VSearchStart (used as a starting bias by GateCheck and SetConductance).
      Auto-shrinks the sweep window up to 5 times if the B1500 reports
      compliance / overflow errors.

    INPUTS (defaults shown; .self unless noted)
      ADCIntMode   2     ADC integration mode (0 Auto, 1 Manual, 2 PLC)
      ADCFactor    3     PLC integration coefficient (~50 ms at 60 Hz)
      IRange       9     Current range code (9 = 10 nA full scale)
      VRange       5     Voltage range code (5 = ±500 mV)
      V_start, V_stop  -1, 1   sweep endpoints (V)
      V_step       0.1   requested step (V); No_steps refreshed on update/run.
      No_steps     optional explicit single-leg count (2..10001). An update
                         supplying V_step switches back to deriving the count;
                         supplying No_steps takes precedence. Effective step is
                         adjusted to include both endpoints; floating near-integer
                         ratios are snapped before floor to avoid losing a point.
      measurement_timeout NaN (s): automatic max(60,3*estimatedSeconds+30).
                         Estimate uses point/channel count, hold/delay and ADC
                         integration; PLC assumes50Hz for conservative timing.
                         Auto ADC/range settling is not exactly predictable.
                         Positive explicit value overrides the budget.
      Results.sweepTiming/measurementWait preserve plan and wait diagnostics;
      failure saves identifier/message before propagating to emergency cleanup.
      t_hold       0     hold time before first measurement (s)
      t_delay      0     delay between source step and measure (s)
      Gnd_terms    "S"   string array of terminal labels held at 0 V
      Read_terms   "D"   string array of terminals to measure I from
      Force_term   "D"   single terminal label to sweep V on
      Sweep_double true  if true, V_start..V_stop..V_start
      .global S/D/G      terminal-name-to-channel map (e.g. S=7)
      .global TIA_gain   transimpedance gain (V/A); compliance derived
                         as 1 / TIA_gain.

    OUTPUT TREE (Results.toStruct() shape)
      voltage         [No_steps_total x 1]   forced voltage (V)
      VTerminal       string                 force terminal name
      allCurrents     [No_steps_total x M]   M = numel(Read_terms)
      ITerminals      [1 x M] string         column → terminal map
      isFitting       bool                   whether linear fit was done
      fitting         [1 x 2]                polyfit slope/intercept
                                             (only if isFitting)
      conductance     1                      slope (S)
      resistance      1                      1/conductance (Ω)
      VSearchStart    1                      -intercept/slope (V)
      current         [No_steps_total x 1]   selected branch current
                                             (used for fitting): single
                                             read OR (V_branch - other)/2
                                             when 2 reads include the
                                             force terminal
      tests           struct array (only if compliance retries occurred)

    PLOTS
      plotResults(ax, results) draws I (μA) vs V (V), one autumn-colored
      line per Read_term, with a blue linear fit and a "G = ..." text box
      when isFitting. Legend appears for >1 terminal. Falls back to the
      last failed test if no clean data is available.
    %}
    properties (Access=private)
        ExplicitPointCount = false
    end
    methods (Static)
        function n=pointCount(first,last,step)
            validateattributes([first last step],{'numeric'},{'real','finite'});
            assert(isscalar(first)&&isscalar(last)&&isscalar(step)&&first~=last&&step~=0, ...
                'IVSweep:Grid','Distinct scalar endpoints and nonzero step required.');
            intervals=abs((last-first)/step);
            nearest=round(intervals);
            if abs(intervals-nearest)<=64*eps(max(1,intervals)), intervals=nearest; end
            n=floor(intervals)+1;
            assert(n>=2&&n<=10001,'IVSweep:Grid','Sweep must contain2..10001 single-leg points.');
        end

        function plan=timingPlan(P)
            points=P.No_steps*(1+logical(P.Sweep_double)); % Conservative double-leg bound.
            channels=max(1,numel(P.Read_channels));
            if P.ADCIntMode==2
                integration=P.ADCFactor/50; % Conservative for50/60Hz labs.
                basis='PLC at50Hz';
            elseif P.ADCIntMode==1 && (~isfield(P,'ADCType')||P.ADCType==1)
                integration=P.ADCFactor*80e-6; basis='HR manual';
            elseif P.ADCIntMode==3
                integration=P.ADCFactor; basis='measurement time';
            else
                integration=1; basis='unknown/automatic ADC allowance';
            end
            estimated=P.t_hold+points*(P.t_delay+channels*(integration+.1));
            budget=max(60,3*estimated+30);
            if ~isnan(P.measurement_timeout), budget=P.measurement_timeout; end
            validateattributes(budget,{'numeric'},{'scalar','real','finite','positive'});
            plan=struct(singleLegPoints=P.No_steps,pointUpperBound=points, ...
                readChannels=channels,integrationAllowance=integration,basis=basis, ...
                estimatedSeconds=estimated,timeoutSeconds=budget);
        end

        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                ADCIntMode = 2, ...    % 0 - Auto 1 - Manual 2 - PLC
                ADCFactor = 3, ...     % 3 - 0.05 s for PLC
                IRange = 9, ...       % 16 - Current measurement range 100uA
                VRange = 5, ...        % 5 - Voltage measurement range 500mV
                V_start = -1, ... % V
                V_stop = 1, ...   % V
                V_step = 0.1, ...  % V
                measurement_timeout = NaN, ... % seconds; NaN selects automatic budget
                t_hold = 0, ...     % second
                t_delay = 0, ...    % second
                Gnd_terms = ["S"], ...      % List of terminals to be grounded
                Read_terms = "D", ...  % List of terminals to be read
                Force_term = "D", ...   % The terminal to sweep
                Sweep_double = true ... 
            );
            defaults.global = struct( ...
                S = 7, ...
                D = 8, ...
                G = 6, ...
                TIA_gain = 1e4 ...    % V/A
            );
        end
    end

    methods
        function obj = IVSweep(varargin)
            % CONSTRUCTOR: Handles Configuration Phase.
            % The logic runs once when the object is created.
            obj@TestModes.BaseMode(varargin{:});

            % Calculate some parameters
            [P, G] = obj.getParam();

            obj.ExplicitPointCount=isprop(P,'No_steps');
            P.softAdd(IComp=1/G.TIA_gain);
            obj.refreshGrid();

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
        function update_parameter(obj,varargin)
            names=string(varargin(1:2:end));
            if any(names=="No_steps"), obj.ExplicitPointCount=true;
            elseif any(names=="V_step"), obj.ExplicitPointCount=false; end
            update_parameter@TestModes.BaseMode(obj,varargin{:});
            obj.refreshGrid();
        end
    end

    methods (Access=private)
        function refreshGrid(obj)
            P=obj.getParam();
            if obj.ExplicitPointCount
                validateattributes(P.No_steps,{'numeric'},{'scalar','integer','>=',2,'<=',10001});
                validateattributes([P.V_start P.V_stop],{'numeric'},{'real','finite'});
                assert(P.V_start~=P.V_stop,'IVSweep:Grid','Distinct endpoints required.');
                n=P.No_steps;
            else
                n=TestModes.IVSweep.pointCount(P.V_start,P.V_stop,P.V_step);
            end
            P.set(No_steps=n,V_step=(P.V_stop-P.V_start)/(n-1));
        end
    end

    methods (Access = protected)
        function runExp(obj)
            % RUN Execution loop
            obj.refreshGrid();
            P = obj.getParam();
            plan=TestModes.IVSweep.timingPlan(P.toStruct());
            obj.Results.set(sweepTiming=plan);
            fprintf('IVSweep: %d points/leg, double=%d, estimate=%.3gs, timeout=%.3gs.\n', ...
                P.No_steps,P.Sweep_double,plan.estimatedSeconds,plan.timeoutSeconds);

            % Initialize SMU
            obj.B1500.initialize_SMU([P.Force_channel, P.Gnd_channels], ...
                P.toStruct());

            % Set delay and hold times for staircase measurement
            obj.B1500.write(sprintf('WT %g,%g', P.t_hold, P.t_delay));
            % WT hold,delay[.Sdelay[,Tdelay,[Mdelay]]]
            % hold:   10ms resolution
            % delay:  100us resolution
            % Sdelay: 100us resolution
            % Tdelay: 100us resolution

            if P.Sweep_double
                mode_post = 1;
                mode_sweep = 3;
            else 
                mode_post = 2;
                mode_sweep = 1;
            end

            % Set the automatic abort function for the staircase sweep source
            obj.B1500.write(sprintf('WM 1,%g',mode_post));
            % WM abort[,post]
            % abort: 1- Disable 2- Enable
            % post:  1- Start, 2- Stop (Source output value agter the measurement is normally completed)
            % Errors include compliance, overflow and oscillations

            % Sets Measurement
            obj.B1500.write(['MM 2',sprintf(',%g', P.Read_channels)]);
            % MM mode, chnum [,chnum [,chnum...]]
            % mode: 1-spot, 2-Staircase sweep

            % Set Low Voltage side to GND
            for cidx = 1:numel(P.Gnd_channels)
                obj.B1500.write(sprintf('DV %g,%g,0,%g', P.Gnd_channels(cidx),...
                    P.VRange, P.IComp));
            end
            % DV chnum, vrange, voltage[,Icomp[,comp_polarity[,irange]]]
            % vrange: 0-auto ranging
            % comp_polarity: 0-auto (same polarity as voltage), 1-uses Icomp specified
            
            testNum = 5;
            obj.Results.set(tests = struct());
            for t = 1:testNum
                % Specify parameters of the staircase voltage source
                obj.B1500.write(sprintf('WV %g,%g,%g,%g,%g,%g,%g', ...
                    P.Force_channel, mode_sweep, P.VRange, P.V_start, ...
                    P.V_stop, P.No_steps, P.IComp));
                % WV chnum, mode, range, start, stop, step, [,Icomp]
                % mode : 1-linear (a to b), 2-log (a to b), 3-linear (a to b to a), 4-log (a to b to a)
    
                % Start Measurement
                try
                    wait=obj.B1500.executeMeasurement("XE","OPC",plan.timeoutSeconds);
                    obj.Results.set(measurementWait=wait);
                catch cause
                    if isprop(obj.B1500,'LastMeasurementWait')
                        obj.Results.set(measurementWait=obj.B1500.LastMeasurementWait);
                    end
                    obj.Results.set(measurementFailure=struct(identifier=cause.identifier,message=cause.message));
                    obj.saveData(); rethrow(cause);
                end
    
                % Read data
                output = obj.B1500.fetchData();

                if any([output.isError])
                    obj.Results.tests(t).voltage = output([output.isForce] & ...
                        [output.isVoltage]).data;
                    obj.Results.tests(t).allCurrents = [output([output.isMeasure] & ...
                        [output.isCurrent]).data];
                    currentChannels = [output([output.isMeasure] & [output.isCurrent]).channel];
                    obj.Results.tests(t).ITerminals = obj.B1500.mapChannelsToTerms( ...
                        currentChannels, P.Read_channels, P.Read_terms);
                    obj.Results.tests(t).start = P.V_start;
                    obj.Results.tests(t).stop = P.V_stop;
                    obj.Results.tests(t).step = P.V_step;

                    obj.updateMonitor();
                    if t == 5
                        error('IVSweep:MeasurementError', 'No reasonable measurement.');
                    end
                    P.V_start = floor(P.V_start / 2 * 1e3) * 1e-3;
                    P.V_stop = ceil(P.V_stop / 2 * 1e3) * 1e-3;
                    P.V_step = (P.V_stop - P.V_start) / (P.No_steps - 1);
                else
                    break;
                end
                
            end
            
            % Post-processing
            voltageChannel = output([output.isForce] & [output.isVoltage]).channel;
            currentChannels = [output([output.isMeasure] & [output.isCurrent]).channel];
            obj.Results.set( ...
                voltage = output([output.isForce] & [output.isVoltage]).data, ...
                VTerminal = obj.B1500.mapChannelsToTerms(voltageChannel, ...
                P.Force_channel, P.Force_term), ...
                allCurrents = [output([output.isMeasure] & [output.isCurrent]).data], ...
                ITerminals = obj.B1500.mapChannelsToTerms(currentChannels, ...
                P.Read_channels, P.Read_terms), ...
                isFitting = true, ...
                fitting = [], ...
                conductance = [], ...
                resistance = [], ...
                VSearchStart = [] ...
            );
            if isscalar(obj.Results.ITerminals)
                obj.Results.set(current = obj.Results.allCurrents);
            elseif numel(obj.Results.ITerminals) == 2 && ismember( ...
                    obj.Results.VTerminal, obj.Results.ITerminals)
                obj.Results.set(current = (obj.Results.allCurrents( ...
                    obj.Results.ITerminals == obj.Results.VTerminal) - ...
                    obj.Results.allCurrents(obj.Results.ITerminals ...
                    ~= obj.Results.VTerminal)) / 2);
            else
                obj.Results.isFitting = false;
            end

            if obj.Results.isFitting
                obj.Results.fitting = polyfit(obj.Results.voltage, obj.Results.current, 1);
                obj.Results.conductance = obj.Results.fitting(1);
                obj.Results.resistance = 1 / obj.Results.conductance;
                obj.Results.VSearchStart = - obj.Results.fitting(2) / obj.Results.fitting(1);
                % Console output (no warning, no error)
                fprintf('--- IV Sweep Result ---\n');
                fprintf('Conductance: %.2e S\n', obj.Results.conductance);
                fprintf('Resistance: %.2e Ohm\n', obj.Results.resistance);
                fprintf('Voltage intersect: %.2e V\n', obj.Results.VSearchStart);
            else
                fprintf('IV Sweep Finished.\n');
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
            
            % Check if final result data exists
            noError = isfield(results, 'allCurrents') && ~isempty(results.allCurrents);
            isFitting = isfield(results, 'isFitting') && results.isFitting;

            % Assign based in condition checked
            if noError
                V = results.voltage;
                if isFitting
                    I = results.current * 1e6;
                else
                    I = results.allCurrents * 1e6;
                end
                terms = results.ITerminals;
            else
                V = results.tests(end).voltage;
                I = results.tests(end).allCurrents * 1e6;
                terms = results.tests(end).ITerminals;
            end
            
            % Plot data
            hold(ax, 'on');
            termNum = numel(terms);
            cmap = autumn(termNum);
            for cIdx = 1: termNum
                plot(ax, V, I(:,cIdx), '+', 'Color', cmap(cIdx,:), 'LineWidth', ...
                    3, 'MarkerSize', 8);
            end
            
            % Put legend
            if termNum > 1
                legend(terms, 'Location', 'northwest');
            end

            % Boundaries
            [minI, maxI] = Utils.Visualization.getSmartBounds(min(I(:)), max(I(:)));
            [minV, maxV] = Utils.Visualization.getSmartBounds(min(V), max(V));

            % Plot fitting
            if isFitting
                IFit = (results.fitting(1) * V + results.fitting(2)) * 1e6;
                plot(ax, V, IFit, 'b-', 'LineWidth', 3);
                text(ax, (minV + 1.2 * maxV) / 2.2, (1.2 * minI + maxI) / 2.2, ...
                    sprintf('G = %.2E S', results.conductance), "FontSize", ...
                    24, "Color", 'b');
            end
            
            % --- Formatting ---
            ylim(ax, [minI, maxI]);
            xlim(ax, [minV, maxV]);
            if noError
                ylabel(ax, 'Current [$\mu$A]', 'Interpreter', 'latex');
            else
                ylabel(ax, 'Current with error [$\mu$A]', 'Interpreter', 'latex');
            end
            xlabel(ax, 'Voltage [V]', 'Interpreter', 'latex');
            
            hold(ax, 'off');
        end
    end
end