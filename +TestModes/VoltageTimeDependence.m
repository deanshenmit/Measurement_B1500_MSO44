classdef VoltageTimeDependence < TestModes.BaseMode
    % Sweep over combinations of pulse voltage and pulse width in PulseUDRead
    %{
    PHYSICAL EXPERIMENT
      Two-dimensional sweep over (V_pulse, t_pulse). For each non-NaN
      (i, j) entry of voltage_list:
        1. SetConductance brings the device to a known starting state.
        2. PulseUDRead runs a full alternating up/down sequence with the
           pulse_pulse parameters set to (V_up = V_pulse, V_dn = -(V_pulse +
           V_diff), t_pulse = t_list(i)).
      Used to map how memristor potentiation/depression depends on pulse
      shape.

    INPUTS (.self)
      time_list [100e-3, 200e-3]              widths to sweep (s).
      voltage_list [nT x nV]                  voltage matrix (V); NaN
                                              entries are skipped.
      V_diff 0.5                              asymmetry term: V_dn =
                                              -(V_up + V_diff).
      .global S, D                            terminal map.

    OUTPUT TREE
      Aggregated only via the sub-modes:
        Logger.Results.<this>.SetConductance.<sub>.self  set runs
        Logger.Results.<this>.PulseUDRead.<sub>.self     pulse runs
      No fields are added at the VoltageTimeDependence level itself.

    PLOTS
      None at this level (NoFig=true). Sub-modes draw their own monitors.
    %}

    properties
        SetMode    % SetConductance sub-mode
        PulseMode  % PulseUDRead sub-mode
    end

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                time_list    = [100e-3, 200e-3], ... % s, pulse widths to sweep
                voltage_list = repmat(-2:-1, 2, 1), ...  % V, (nTime x nVoltage) matrix
                V_diff       = 0.5 ...  % V, asymmetry: V_dn = -(V_up + V_diff)
            );
            defaults.global = struct( ...
                S = 7, ...
                D = 6 ...
            );
        end
    end

    methods
        function obj = VoltageTimeDependence(b15, scope, overrides, pathArray, logger)
            obj@TestModes.BaseMode(b15, scope, overrides, pathArray, logger);
            obj.NoFig = true;

            P = obj.getParam();
            if size(P.voltage_list, 1) ~= numel(P.time_list)
                error('VoltageTimeDependence:DimMismatch', ...
                    'voltage_list rows (%d) must equal numel(time_list) (%d).', ...
                    size(P.voltage_list, 1), numel(P.time_list));
            end

            % Both sub-modes share obj.Params.
            % PulseOnce is isolated internally, so no namespace conflict in
            % the shared Params.
            obj.SetMode   = TestModes.SetConductance(b15, scope, obj.Params, ...
                obj.getFullPath(), logger);
            obj.PulseMode = TestModes.PulseUDRead(b15, scope, obj.Params, ...
                obj.getFullPath(), logger);
        end
    end

    methods (Access = protected)
        function runExp(obj)
            P  = obj.getParam();

            timeList    = P.time_list;
            voltageList = P.voltage_list;
            nT    = numel(timeList);
            nV    = size(voltageList, 2);
            % nRows = nT * nV;

            % Pre-allocate GList: rows = (voltage_col, time_row) index, cols = conductance trace
            % seqLen = obj.getParam('PulseUDRead').seqLen;
            % obj.Results.set( ...
            %     GList        = NaN(seqLen, nRows), ...
            %     time_list    = timeList, ...
            %     voltage_list = voltageList ...
            % );

            for j = 1:nV
                for i = 1:nT
                    V_pulse = voltageList(i, j);
                    t_pulse = timeList(i);

                    if isnan(V_pulse)
                        continue;
                    end

                    % Update PulseUDRead's pulse parameters for this (V, t) combination
                    obj.PulseMode.PulseMode.update_parameter( ...
                        V_up     = V_pulse, ...
                        V_dn     = -(V_pulse + P.V_diff), ...
                        t_pulse  = t_pulse ...
                    );

                    % Set device to target conductance
                    obj.SetMode.run();

                    % Run alternating pulse experiment
                    obj.PulseMode.run();
                end

                % If memory overflow, save intermediate data
                % obj.saveData();
            end
        end
    end
end
