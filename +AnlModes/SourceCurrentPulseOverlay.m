classdef SourceCurrentPulseOverlay < AnlModes.BaseMode
    % Overlay merged source-current transients colored by pulse voltage.
    %{
    PHYSICAL/LOGICAL ROLE
      Plot every source-current transient in merged retention data on one
      axis. Curves are grouped by VPulse color; traces with the same VPulse
      keep the same color even when VRest differs. The colorbar on the right
      reports VPulse in volts.

    INPUTS
      obj.Data             struct array loaded by LoadData. Required fields:
                           sourceCurrentMatrix, timeVector, VPulse, VRest.
                           tOffset is used when .self.tOffset is NaN.
      .self.tOffset        NaN      time shift (s). NaN means use each
                                    record's own tOffset field.
      .self.xScale         'log'    'log' or 'linear'. Only x > 0 samples
                                    after the tOffset subtraction are drawn.
      .self.lineWidth      1.0      curve line width.
      .self.colorMap       'turbo'  MATLAB colormap name; falls back to
                                    parula if unavailable.

    OUTPUT
      Results.traces       struct array with x/current/VPulse/VRest and
                           bookkeeping for every plotted column.
      Results.VPulseList   sorted unique VPulse values.
      Results.VRestList    sorted unique VRest values.
      plot_SourceCurrentPulseOverlay_001.fig
                           interactive MATLAB figure saved by the logger.

    GOTCHAS
      - sourceCurrentMatrix may be a vector or an [N x M] matrix; every
        column is drawn. A vector timeVector is shared across columns.
      - Log x-scale requires x > 0, so non-positive samples are filtered
        after subtracting the selected offset.
    %}

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                tOffset = NaN, ...
                xScale = 'log', ...
                lineWidth = 1.0, ...
                colorMap = 'turbo' ...
            );
        end
    end

    methods
        function obj = SourceCurrentPulseOverlay(varargin)
            obj@AnlModes.BaseMode(varargin{:});
            obj.FigStatus = 2;
        end
    end

    methods (Access = protected)
        function runAnl(obj)
            [P, ~] = obj.getParam();
            data = obj.Data;

            assert(isstruct(data) && ~isempty(data), ...
                'SourceCurrentPulseOverlay:EmptyData', ...
                'obj.Data must be a non-empty struct array.');

            requiredFields = {'sourceCurrentMatrix','timeVector','VPulse','VRest'};
            for i = 1:numel(requiredFields)
                assert(isfield(data, requiredFields{i}), ...
                    'SourceCurrentPulseOverlay:MissingField', ...
                    'Merged data is missing required field "%s".', ...
                    requiredFields{i});
            end

            xScale = lower(char(P.xScale));
            assert(any(strcmp(xScale, {'log','linear'})), ...
                'SourceCurrentPulseOverlay:BadXScale', ...
                'xScale must be "log" or "linear".');

            traces = struct( ...
                'x', {}, ...
                'current', {}, ...
                'VPulse', {}, ...
                'VRest', {}, ...
                'sourceIndex', {}, ...
                'columnIndex', {}, ...
                'tOffsetUsed', {} ...
            );

            for k = 1:numel(data)
                currentMatrix = data(k).sourceCurrentMatrix;
                if isvector(currentMatrix)
                    currentMatrix = currentMatrix(:);
                end
                timeMatrix = AnlModes.SourceCurrentPulseOverlay.iTimeAsMatrix( ...
                    data(k).timeVector, currentMatrix, k);
                tOffsetUsed = AnlModes.SourceCurrentPulseOverlay.iResolveOffset(P, data(k), k);
                vpulse = data(k).VPulse;
                vrest = data(k).VRest;

                assert(isnumeric(currentMatrix) && ~isempty(currentMatrix), ...
                    'SourceCurrentPulseOverlay:BadCurrent', ...
                    'sourceCurrentMatrix at data(%d) must be non-empty numeric.', k);
                assert(isscalar(vpulse) && isnumeric(vpulse), ...
                    'SourceCurrentPulseOverlay:BadVPulse', ...
                    'VPulse at data(%d) must be a numeric scalar.', k);
                assert(isscalar(vrest) && isnumeric(vrest), ...
                    'SourceCurrentPulseOverlay:BadVRest', ...
                    'VRest at data(%d) must be a numeric scalar.', k);

                for col = 1:size(currentMatrix, 2)
                    x = timeMatrix(:, col) - tOffsetUsed;
                    y = currentMatrix(:, col);
                    keep = isfinite(x) & isfinite(y) & x > 0;
                    if ~any(keep)
                        continue;
                    end

                    traces(end+1).x = x(keep); %#ok<AGROW>
                    traces(end).current = y(keep);
                    traces(end).VPulse = vpulse;
                    traces(end).VRest = vrest;
                    traces(end).sourceIndex = k;
                    traces(end).columnIndex = col;
                    traces(end).tOffsetUsed = tOffsetUsed;
                end
            end

            assert(~isempty(traces), ...
                'SourceCurrentPulseOverlay:NoPositiveX', ...
                'No finite samples with timeVector - tOffset > 0 were found.');

            vpulseList = unique([traces.VPulse]);
            vrestList = unique([traces.VRest]);

            obj.Results.set( ...
                traces = traces, ...
                VPulseList = vpulseList, ...
                VRestList = vrestList, ...
                tOffset = P.tOffset, ...
                xScale = xScale, ...
                lineWidth = P.lineWidth, ...
                colorMap = char(P.colorMap), ...
                traceCount = numel(traces) ...
            );

            obj.updateMonitor();
            obj.saveMonitor();
        end
    end

    methods (Static)
        function plotResults(ax, results)
            if ~isfield(results, 'traces') || isempty(results.traces)
                return;
            end

            traces = results.traces;
            vpulseValues = [traces.VPulse];
            vpulseList = unique(vpulseValues);
            nColor = max(numel(vpulseList), 2);
            cmap = AnlModes.SourceCurrentPulseOverlay.iMakeColormap( ...
                results.colorMap, nColor);
            colorLimits = AnlModes.SourceCurrentPulseOverlay.iColorLimits(vpulseList);

            cla(ax);
            hold(ax, 'on');
            set(ax, 'Layer', 'top');

            for k = 1:numel(traces)
                color = AnlModes.SourceCurrentPulseOverlay.iColorForValue( ...
                    traces(k).VPulse, cmap, colorLimits);
                plot(ax, traces(k).x, traces(k).current, ...
                    'Color', color, ...
                    'LineWidth', results.lineWidth, ...
                    'HandleVisibility', 'off');
            end

            set(ax, 'XScale', results.xScale);
            xlabel(ax, 'Time - tOffset [s]');
            ylabel(ax, 'Source current [A]');
            title(ax, sprintf('Source current overlay (%d traces)', numel(traces)), ...
                'Interpreter', 'none');
            grid(ax, 'on');
            box(ax, 'on');

            colormap(ax, cmap);
            caxis(ax, colorLimits);
            cb = colorbar(ax);
            cb.Label.String = 'VPulse [V]';
            if numel(vpulseList) <= 15
                cb.Ticks = vpulseList;
            end

            hold(ax, 'off');
        end
    end

    methods (Static, Access = private)
        function timeMatrix = iTimeAsMatrix(timeVector, currentMatrix, sourceIndex)
            assert(isnumeric(timeVector) && isnumeric(currentMatrix), ...
                'SourceCurrentPulseOverlay:BadNumericInput', ...
                'timeVector and sourceCurrentMatrix at data(%d) must be numeric.', ...
                sourceIndex);

            if isvector(currentMatrix)
                currentMatrix = currentMatrix(:);
            end

            if isvector(timeVector)
                t = timeVector(:);
                assert(numel(t) == size(currentMatrix, 1), ...
                    'SourceCurrentPulseOverlay:TimeLengthMismatch', ...
                    ['timeVector length at data(%d) does not match ', ...
                     'sourceCurrentMatrix rows.'], sourceIndex);
                timeMatrix = repmat(t, 1, size(currentMatrix, 2));
                return;
            end

            assert(isequal(size(timeVector), size(currentMatrix)), ...
                'SourceCurrentPulseOverlay:TimeSizeMismatch', ...
                ['timeVector at data(%d) must be a vector matching the ', ...
                 'current row count or the same size as sourceCurrentMatrix.'], ...
                sourceIndex);
            timeMatrix = timeVector;
        end

        function tOffsetUsed = iResolveOffset(P, datum, sourceIndex)
            if isnumeric(P.tOffset) && isscalar(P.tOffset) && isfinite(P.tOffset)
                tOffsetUsed = P.tOffset;
                return;
            end

            assert(isfield(datum, 'tOffset') && isnumeric(datum.tOffset) && ...
                   isscalar(datum.tOffset) && isfinite(datum.tOffset), ...
                'SourceCurrentPulseOverlay:MissingTOffset', ...
                ['tOffset parameter is NaN, so data(%d).tOffset must be a ', ...
                 'finite numeric scalar.'], sourceIndex);
            tOffsetUsed = datum.tOffset;
        end

        function cmap = iMakeColormap(colorMapName, nColor)
            colorMapName = char(colorMapName);
            try
                cmap = feval(colorMapName, nColor);
            catch
                cmap = parula(nColor);
            end
        end

        function colorLimits = iColorLimits(values)
            lo = min(values);
            hi = max(values);
            if lo == hi
                pad = max(abs(lo) * 0.05, 0.5);
                colorLimits = [lo - pad, hi + pad];
            else
                colorLimits = [lo, hi];
            end
        end

        function color = iColorForValue(value, cmap, colorLimits)
            if colorLimits(1) == colorLimits(2)
                idx = ceil(size(cmap, 1) / 2);
            else
                frac = (value - colorLimits(1)) / diff(colorLimits);
                idx = 1 + round(frac * (size(cmap, 1) - 1));
                idx = min(max(idx, 1), size(cmap, 1));
            end
            color = cmap(idx, :);
        end
    end
end
