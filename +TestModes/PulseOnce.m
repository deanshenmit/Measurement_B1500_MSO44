classdef PulseOnce < TestModes.ActionBaseMode
    % Apply one SPGU pulse burst while keeping DC voltage on other terminals
    %{
    PHYSICAL EXPERIMENT
      Apply a single 2-level SPGU pulse burst (one of two polarities,
      "up" or "dn") on SPGU channel 1, while DC-biasing one Force
      terminal at V_DS and grounding any Gnd_terms. Used as a sub-mode
      by PulseUDRead, SetConductance, etc., for individual write pulses
      between conductance reads.

    INPUTS (.self)
      direction 'up'       which polarity to fire ('up' or 'dn').
      mode 'PG'            SPGU operating mode (passed to driver).
      V_up 3.5 / V_dn -3.5 plateau voltages of up / down pulses (V).
      V_DS 0               DC bias to hold on Force_term during pulsing (V).
      IComp 2e-3           SMU compliance for V_DS (A).
      VRange 11            voltage range code.
      t_pulse 200e-9       pulse plateau time (s).
      t_edge 10e-9         rise/fall edge time (s).
      t_period 400e-9      pulse period (s); auto-tracked to
                           2*(t_pulse+t_edge) when t_pulse changes.
      burst 1              number of pulses per call.
      loadZ 1e6            SPGU load impedance (Ω).
      sourse_on false      [unused legacy flag]
      Gnd_terms []         terminals held at 0 V.
      Force_term "D"       terminal held at V_DS.
      .global S/D          terminal map.

    OUTPUT TREE
      None (action mode).

    PLOTS
      None.

    GOTCHAS
      - update_parameter is overridden: setting t_pulse auto-rescales
        t_period iff the previous t_period was the "natural" 2*(t_pulse+
        t_edge); call .set('t_period', X) explicitly to override.
      - Changing 'direction' alone does NOT push a new param snapshot
        (it's a transient direction marker; voltages are what matter
        for history).
      - global.gateSafetyEnabled checks both peaks and a conservative full-edge
        exposure before any command; periods must be >=1ms. Separate calls wait
        1ms at the zero level left by shutdown(true).
    %}

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                direction = 'up', ...   % 'up' or 'dn'
                mode      = 'PG', ...
                V_up      = 3.5, ...    % V, up-pulse voltage
                V_dn      = -3.5, ...   % V, down-pulse voltage
                V_DS      = 0, ...      % V, foce voltage on channel during pulsing
                IComp     = 2e-3, ...   % A, current compliance
                VRange      = 11, ...    % voltage range code
                t_pulse   = 200e-9, ... % s, pulse width
                t_edge    = 10e-9, ...   % s, pulse rise/fall time
                t_period  = 400e-9, ... % s, pulse period
                burst     = 1, ...      % pulses per SPGU execution
                loadZ     = 1e6, ...    % Ohm, SPGU load impedance
                sourse_on = false, ...   % if source is connected to B1500
                Gnd_terms = [], ...      % List of terminals to be grounded
                Force_term = "D" ...
            );
            defaults.global = struct( ...
                S = 7, ...
                D = 6 ...
            );
        end
    end

    methods
        function obj = PulseOnce(varargin)
            obj@TestModes.ActionBaseMode(varargin{:});

            [P,G] = obj.getParam();
            gndChannels = zeros(1, numel(P.Gnd_terms));
            for sidx = 1:numel(P.Gnd_terms)
                gndChannels(sidx) = G.(P.Gnd_terms(sidx));
            end
            P.set( ...
                Gnd_channels = gndChannels, ...
                Force_channel = G.(P.Force_term) ...
            );
        end

        function update_parameter(obj, varargin)
            % OVERRIDE UPDATE_PARAMETER: Only push to Logger history if values CHANGE.
            P = obj.getParam();
            isPeriodSet = P.t_period == 2 * (P.t_pulse + P.t_edge);

            update_parameter@TestModes.BaseMode(obj, varargin{:});
            
            % If varargin contains 't_pulse', change 't_period' accordingly
            if isPeriodSet
                P.set(t_period = 2 * (P.t_pulse + P.t_edge));
            end

            if isempty(varargin)
                return;
            elseif length(varargin) == 2 && varargin{1} == "direction"
                return;
            end
     
            % Push a new snapshot to the Logger's history tree
            if ~isempty(obj.Logger)
                obj.pushParamSnapshot();
                obj.HasRunOnce = true;
            end
        end
    end

    methods (Access = protected)
        function runExp(obj)
            [P,G] = obj.getParam();
            if Utils.GateSafety.enabled(G)
                Utils.GateSafety.pg(P.toStruct());
                pause(1e-3);
            end

            % Enable ground channels, and SPGU channels
            for channel = [P.Gnd_channels, P.Force_channel]
                obj.B1500.write(sprintf('CN %g', channel));
                obj.B1500.SwitchOn = true;
            end
            obj.B1500.write('CN 1');

            % Force GND and D to V_DS
            for cidx = 1:numel(P.Gnd_channels)
                obj.B1500.write(sprintf('DV %g,%g,0,%g', P.Gnd_channels(cidx),...
                    P.VRange, P.IComp));
            end
            obj.B1500.write(sprintf('DV %g,%g,%g,%g', P.Force_channel, ...
                P.VRange, P.V_DS, P.IComp));
            % DV chnum, vrange, voltage [,Icomp]

            % Set up SPGU: SIM 0, ODSW 1,0,0, SER 1,LoadZ
            obj.B1500.initialize_SPGU(struct('mode', 'PG', 'loadZ', P.loadZ));

            obj.B1500.write(sprintf('SPRM 1,%g', P.burst));
            % SPRM mode, condition: 1=Count, condition=number of pulse bursts

            obj.B1500.write(sprintf('SPPER %g', P.t_period));
            % SPPER period

            obj.B1500.write('SPM 1,1');
            % SPM chnum, mode: 1=2-level pulse using source 1

            obj.B1500.write(sprintf('SPT 1,1,0,%g,%g', P.t_pulse + P.t_edge, ...
                P.t_edge * 0.8));
            % SPT chnum, src, delay, width, leading [,trailing]

            if strcmp(P.direction, 'up')
                obj.B1500.write(sprintf('SPV 1,1,0,%g', P.V_up));
            else
                obj.B1500.write(sprintf('SPV 1,1,0,%g', P.V_dn));
            end
            % SPV chnum, src, base [,peak]

            obj.B1500.write('SPUPD 1');
            obj.B1500.executeMeasurement('SRP', 'SPST');

            % Disable channels after pulse burst
            obj.B1500.shutdown(true);
        end
    end

end
