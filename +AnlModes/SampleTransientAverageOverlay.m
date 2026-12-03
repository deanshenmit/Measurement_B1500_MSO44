classdef SampleTransientAverageOverlay < AnlModes.BaseMode
    % Overlay offset-corrected SampleTransient summary waveforms.
    %{
    PHYSICAL/LOGICAL ROLE
      Replot SampleTransient acquisitions without the blue frame-density
      background. Each selected SampleTransient record contributes only its
      summary/averaged waveform, normally column 1 of currentMatrix, so two
      SampleTransient runs can be compared directly on one axis.

    INPUTS
      obj.Data                 struct array loaded by LoadData. Required
                               fields: currentMatrix, timeVector.
      .self.waveformColumn     1       currentMatrix column to plot. In
                                       SampleTransient data, column 1 is the
                                       oscilloscope summary/average frame.
      .self.offsetFraction     0.10    leading fraction of samples used to
                                       estimate and subtract DC offset.
      .self.frameMode          'auto'  legacy data: use waveformColumn;
                                       real-only frames: mean accepted frames
                                       if tagged, otherwise mean real frames.
                                       'column' explicitly selects one frame.
      .self.zeroTime           'auto'  preserve meas-relative zero when timing
                                       metadata exists; legacy data start at 0.
                                       Explicit true/false overrides this.
      .self.timeScale          1e3     multiplier for displayed time.
      .self.timeUnit           'ms'    unit label after timeScale.
      .self.lineWidth          2.5     overlay line width.
      .self.traceLabels        {}      optional legend labels.

    OUTPUT
      Results.traces           struct array with time, current, rawCurrent,
                               offsetCurrent, and source/column metadata.
      plot_SampleTransientAverageOverlay_001.fig
                               interactive MATLAB figure saved by the
                               logger when enablePlotSave is true.

    GOTCHAS
      - This intentionally does not draw individual frames or probability
        density. It is the clean red waveform-only counterpart to
        TestModes.SampleTransient.plotResults.
      - For adaptive raw records, include frameIndices/waveformTiming/accepted/
        frameQuality/actualScope when loading. No accepted frames means skip.
        Reuse saved leading-point initial level (may extend past meas rise),
        or saved baselineSampleIndices/baselinePointCount. Old timed records
        without these fields still use pre-meas samples. Remove the
        back/end diagnostic from the plotted response. Actual lengths and
        axes/calibration are preserved per trace. Variable lengths are valid.
      - Offset removal for legacy data is per trace: mean(first offsetFraction samples) is
        subtracted from the selected waveform.
    %}

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                waveformColumn = 1, ...
                frameMode = 'auto', ...
                offsetFraction = 0.10, ...
                zeroTime = 'auto', ...
                timeScale = 1e3, ...
                timeUnit = 'ms', ...
                lineWidth = 2.5, ...
                traceLabels = {{}} ...
            );
        end
    end

    methods
        function obj = SampleTransientAverageOverlay(varargin)
            obj@AnlModes.BaseMode(varargin{:});
            obj.FigStatus = 2;
        end
    end

    methods (Access = protected)
        function runAnl(obj)
            [P, ~] = obj.getParam();
            data = obj.Data;

            assert(isstruct(data) && ~isempty(data), ...
                'SampleTransientAverageOverlay:EmptyData', ...
                'obj.Data must be a non-empty struct array.');

            requiredFields = {'currentMatrix', 'timeVector'};
            for i = 1:numel(requiredFields)
                assert(isfield(data, requiredFields{i}), ...
                    'SampleTransientAverageOverlay:MissingField', ...
                    'Merged data is missing required field "%s".', ...
                    requiredFields{i});
            end

            assert(isnumeric(P.waveformColumn) && isscalar(P.waveformColumn) && ...
                   isfinite(P.waveformColumn) && P.waveformColumn >= 1 && ...
                   round(P.waveformColumn) == P.waveformColumn, ...
                'SampleTransientAverageOverlay:BadColumn', ...
                'waveformColumn must be a positive integer.');
            assert(isnumeric(P.offsetFraction) && isscalar(P.offsetFraction) && ...
                   isfinite(P.offsetFraction) && P.offsetFraction > 0 && ...
                   P.offsetFraction <= 1, ...
                'SampleTransientAverageOverlay:BadOffsetFraction', ...
                'offsetFraction must be in the interval (0, 1].');

            assert(any(strcmpi(P.frameMode,{'auto','column'})), ...
                'SampleTransientAverageOverlay:FrameMode','frameMode must be auto or column.');
            col = P.waveformColumn;
            traces = struct( ...
                'time', {}, ...
                'current', {}, ...
                'rawCurrent', {}, ...
                'offsetCurrent', {}, ...
                'sourceIndex', {}, ...
                'waveformColumn', {}, ...
                'offsetSampleCount', {}, ...
                'label', {}, ...
                'frameIndices', {}, ...
                'actualScope', {}, ...
                'effectiveWindow', {} ...
            );

            labels = AnlModes.SampleTransientAverageOverlay.iResolveLabels( ...
                P.traceLabels, numel(data));

            for k = 1:numel(data)
                currentMatrix = data(k).currentMatrix;
                assert(isnumeric(currentMatrix) && ~isempty(currentMatrix), ...
                    'SampleTransientAverageOverlay:BadCurrent', ...
                    'currentMatrix at data(%d) must be non-empty numeric.', k);
                if isvector(currentMatrix)
                    currentMatrix = currentMatrix(:);
                end
                assert(col <= size(currentMatrix, 2), ...
                    'SampleTransientAverageOverlay:ColumnMissing', ...
                    'currentMatrix at data(%d) has %d columns; requested column %d.', ...
                    k, size(currentMatrix, 2), col);

                timeVector = AnlModes.SampleTransientAverageOverlay.iTimeVector( ...
                    data(k).timeVector, size(currentMatrix, 1), k);
                realOnly=isfield(data,'frameIndices') && ~isempty(data(k).frameIndices) && ...
                    all(data(k).frameIndices>0);
                selection=col;
                if strcmpi(P.frameMode,'auto') && realOnly
                    selection=1:size(currentMatrix,2);
                    if isfield(data,'accepted') && ~isempty(data(k).accepted)
                        mask=logical(data(k).accepted);
                        assert(numel(mask)==size(currentMatrix,2), ...
                            'SampleTransientAverageOverlay:FrameMask','Acceptance mask does not match real frames.');
                        selection=selection(mask);
                    end
                    if isempty(selection), continue; end
                end
                rawCurrent=mean(currentMatrix(:,selection),2);
                hasTiming=isfield(data,'waveformTiming') && ~isempty(data(k).waveformTiming);
                if hasTiming
                    T=data(k).waveformTiming;
                    if isfield(data,'frameQuality') && ~isempty(data(k).frameQuality)
                        Q=data(k).frameQuality;
                        offsetCurrent=mean(Q.baselineCurrent(selection));
                        if isfield(Q,'baselineSampleIndices')
                            nOffset=numel(Q.baselineSampleIndices);
                        else
                            nOffset=nnz(timeVector>=T.baseline_interval(1) & timeVector<0);
                        end
                    else
                        if isfield(data,'baselineSampleIndices') && ~isempty(data(k).baselineSampleIndices)
                            baseline=data(k).baselineSampleIndices;
                        elseif isfield(data,'baselinePointCount') && ~isempty(data(k).baselinePointCount)
                            baseline=TestModes.SampleTransient.initialSampleIndices(timeVector,T,data(k).baselinePointCount);
                        else
                            baseline=find(timeVector>=T.baseline_interval(1) & timeVector<0);
                        end
                        nOffset=numel(baseline);
                        assert(nOffset>0,'SampleTransientAverageOverlay:NoBaseline','No initial-level samples or saved estimate.');
                        offsetCurrent=AnlModes.SampleTransientAverageOverlay.iMeanFinite(rawCurrent(baseline));
                    end
                    keep=timeVector>=T.baseline_interval(1) & timeVector<T.plateau_end-T.meas_start;
                    timeVector=timeVector(keep); rawCurrent=rawCurrent(keep);
                else
                    nOffset=max(1,floor(numel(rawCurrent)*P.offsetFraction));
                    offsetCurrent=AnlModes.SampleTransientAverageOverlay.iMeanFinite(rawCurrent(1:nOffset));
                end
                current=rawCurrent-offsetCurrent;
                if ischar(P.zeroTime) || isstring(P.zeroTime)
                    assert(strcmpi(P.zeroTime,'auto'),'SampleTransientAverageOverlay:ZeroTime', ...
                        'zeroTime must be auto, true or false.');
                    shiftTime=~hasTiming;
                else
                    shiftTime=logical(P.zeroTime);
                end
                if shiftTime, timeVector=timeVector-timeVector(1); end

                traces(end+1).time = timeVector; %#ok<AGROW>
                traces(end).current = current;
                traces(end).rawCurrent = rawCurrent;
                traces(end).offsetCurrent = offsetCurrent;
                traces(end).sourceIndex = k;
                traces(end).waveformColumn = selection;
                traces(end).frameIndices = selection;
                traces(end).actualScope = struct();
                traces(end).effectiveWindow = NaN;
                if isfield(data,'actualScope'), traces(end).actualScope=data(k).actualScope; end
                if isfield(data,'effective_window'), traces(end).effectiveWindow=data(k).effective_window; end
                traces(end).offsetSampleCount = nOffset;
                traces(end).label = labels{k};
            end

            obj.Results.set( ...
                traces = traces, ...
                traceCount = numel(traces), ...
                waveformColumn = col, ...
                offsetFraction = P.offsetFraction, ...
                zeroTime = P.zeroTime, ...
                frameMode = P.frameMode, ...
                timeScale = P.timeScale, ...
                timeUnit = char(P.timeUnit), ...
                lineWidth = P.lineWidth ...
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
            cla(ax);
            hold(ax, 'on');
            set(ax, 'Layer', 'top');

            for k = 1:numel(traces)
                plot(ax, traces(k).time * results.timeScale, traces(k).current, ...
                    'Color', AnlModes.SampleTransientAverageOverlay.iRedColor(k, numel(traces)), ...
                    'LineStyle', AnlModes.SampleTransientAverageOverlay.iLineStyle(k), ...
                    'LineWidth', results.lineWidth, ...
                    'DisplayName', traces(k).label);
            end

            xlabel(ax, sprintf('Time [%s]', results.timeUnit));
            ylabel(ax, 'Offset-corrected current [A]');
            title(ax, sprintf('SampleTransient averaged waveform overlay (%d traces)', ...
                numel(traces)), 'Interpreter', 'none');
            grid(ax, 'on');
            box(ax, 'on');
            if numel(traces) > 1
                legend(ax, 'Location', 'best', 'Interpreter', 'none');
            end
            hold(ax, 'off');
        end
    end

    methods (Static, Access = private)
        function timeVector = iTimeVector(timeInput, nRows, sourceIndex)
            assert(isnumeric(timeInput) && ~isempty(timeInput), ...
                'SampleTransientAverageOverlay:BadTime', ...
                'timeVector at data(%d) must be non-empty numeric.', sourceIndex);

            if isvector(timeInput)
                timeVector = timeInput(:);
            else
                assert(size(timeInput, 1) == nRows, ...
                    'SampleTransientAverageOverlay:TimeRowsMismatch', ...
                    'timeVector matrix at data(%d) has incompatible row count.', ...
                    sourceIndex);
                timeVector = timeInput(:, 1);
            end

            assert(numel(timeVector) == nRows, ...
                'SampleTransientAverageOverlay:TimeLengthMismatch', ...
                'timeVector length at data(%d) does not match currentMatrix rows.', ...
                sourceIndex);
        end

        function value = iMeanFinite(x)
            x = x(isfinite(x));
            assert(~isempty(x), ...
                'SampleTransientAverageOverlay:NoFiniteOffset', ...
                'No finite samples were available for offset estimation.');
            value = mean(x);
        end

        function labels = iResolveLabels(traceLabels, nTrace)
            if isstring(traceLabels)
                traceLabels = cellstr(traceLabels);
            end
            if ~iscell(traceLabels) || isempty(traceLabels)
                labels = arrayfun(@(k) sprintf('SampleTransient %d', k), ...
                    1:nTrace, 'UniformOutput', false);
                return;
            end

            labels = traceLabels;
            for k = (numel(labels) + 1):nTrace
                labels{k} = sprintf('SampleTransient %d', k);
            end
        end

        function color = iRedColor(index, nTrace)
            if nTrace <= 1
                color = [1.0, 0.0, 0.0];
                return;
            end
            frac = (index - 1) / max(nTrace - 1, 1);
            color = [1.0 - 0.35 * frac, 0.0, 0.0];
        end

        function style = iLineStyle(index)
            styles = {'-', '--', ':', '-.'};
            style = styles{1 + mod(index - 1, numel(styles))};
        end
    end
end
