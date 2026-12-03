classdef LoadData < AnlModes.PrepareMode
    % LOADDATA  Merge data from multiple selected paths into one struct.
    %{
    PHYSICAL/LOGICAL ROLE
      Stage-1 analysis primitive. Reads `selectedPathList` (typically
      produced by ShowDataStructure's interactive picker) from the
      .global.dataPath param and assembles the data those paths point
      to into a single struct array on obj.Data.

    PATH FORMAT
      Every path:  <folder>/<variable>/<inner1>/.../<leaf>
        <folder>      sub-folder under obj.Data with MeasurementData.mat
                      or ProcessedData.mat
        <variable>    top-level variable inside the .mat
        <innerN>      hierarchical fields within that variable
                       (matches the DataTracker-on-disk shape)

    MERGING RULES
      1. Paths that differ only in the first two nodes (folder/variable)
         are different DATA SOURCES; they concatenate along the struct-
         array dimension.
      2. From node 3 onward, the longest common prefix is the "trunk"
         and is collapsed (omitted from the result).
      3. From the divergence point onward, the remaining tree structure
         is preserved.
      4. The trunk endpoint of each source must be a length-n_i struct
         array; the merged result is a length-(sum n_i) struct array
         carrying only the selected leaves.
      5. Sibling leaves under the same parent must have equal merged
         total length (errors via LoadData:SiblingLengthMismatch).

    INPUTS
      .self.saveData   false     if true, also save MergedData via
                                 Logger.saveConfig.
      .global.dataPath {{}}      cell of '/'-joined path strings.
      .global.matFileName 'auto' 'auto', 'MeasurementData.mat', or
                                 'ProcessedData.mat'. Auto accepts both
                                 experiment and analysis output folders.
      obj.Data         <root>    root data directory (auto-set by
                                 AnlScript or BaseMode.run for
                                 PrepareMode subclasses).

    OUTPUT
      obj.Data         struct array of length sum(n_i) carrying the
                       selected leaves, with trunks collapsed and
                       divergent fields preserved. Console: "merged N
                       path(s) from M source(s) -> result length L".

    EXAMPLE
      selectedPathList = {'fA1/vB1/C/D/E1', 'fA2/vB2/C/D/E1', ...
                          'fA1/vB1/C/D/E2', 'fA2/vB2/C/D/E2'};
      % After run: obj.Data is a 1x(n1+n2) struct with fields E1, E2.

    MAIN_ANL OVERRIDE SHAPE
      anlOverrides = struct();
      anlOverrides.LoadData.self = struct(saveData = true);
      anlOverrides.global = struct(dataPath = {selectedPathList});

      `dataPath` is global/root state. `saveData` is local to LoadData, so
      it must live under `anlOverrides.LoadData.self`, not top-level
      `anlOverrides.self`.
    %}

    methods (Static)
        function defaults = default_param_list()
            defaults = struct();
            defaults.self = struct( ...
                saveData = false ...
            );
            defaults.global = struct( ...
                dataPath = {{}}, ...   % populated with selectedPathList
                matFileName = 'auto' ...
            );
        end
    end

    methods
        function obj = LoadData(varargin)
            % CONSTRUCTOR: Handles Configuration Phase.
            obj@AnlModes.PrepareMode(varargin{:});
        end
    end

    methods (Access = protected)
        function runAnl(obj)
            [P, G] = obj.getParam();
            dataDir          = obj.Data;
            selectedPathList = G.dataPath;

            assert(ischar(dataDir) || isstring(dataDir), ...
                'LoadData:NoDataDir', ...
                'obj.Data must be the root data directory path.');
            dataDir = char(dataDir);

            assert(iscell(selectedPathList) && ~isempty(selectedPathList), ...
                'LoadData:EmptyPathList', ...
                'global.dataPath must be a non-empty cell array.');

            % --- 1. Split each path into segments and validate depth.
            nPath = numel(selectedPathList);
            parts = cell(1, nPath);
            for k = 1:nPath
                parts{k} = strsplit(char(selectedPathList{k}), '/');
                assert(numel(parts{k}) >= 3, ...
                    'LoadData:PathTooShort', ...
                    'Path "%s" must contain at least 3 nodes.', ...
                    selectedPathList{k});
            end

            % --- 2. Source key = first two nodes (folder/variable).
            %        Inner segments = node 3 onwards (where the trunk lives).
            sourceKeys = cellfun(@(p) strjoin(p(1:2), '/'), parts, ...
                                 'UniformOutput', false);
            innerSegs  = cellfun(@(p) p(3:end),            parts, ...
                                 'UniformOutput', false);

            % --- 3. Longest common trunk across the inner segments.
            trunkSegs = AnlModes.LoadData.iLongestCommonPrefix(innerSegs);

            % --- 4. Remaining (post-trunk) segments per selected path.
            remSegs = cellfun(@(c) c(numel(trunkSegs)+1:end), innerSegs, ...
                              'UniformOutput', false);

            % --- 5. Resolve each unique source to its trunk-endpoint struct.
            [uniqueSources, ~, srcIdx] = unique(sourceKeys, 'stable');
            nSrc      = numel(uniqueSources);
            sourceArr = cell(1, nSrc);

            % Group sources by folder so we use a single load() per .mat file.
            srcParts = cellfun(@(s) strsplit(s, '/'), uniqueSources, ...
                               'UniformOutput', false);
            folders  = cellfun(@(p) p{1}, srcParts, 'UniformOutput', false);
            varNames = cellfun(@(p) p{2}, srcParts, 'UniformOutput', false);
            [uniqueFolders, ~, folderIdx] = unique(folders, 'stable');

            for f = 1:numel(uniqueFolders)
                matFile = AnlModes.PrepareMode.resolveDataMatFile( ...
                    dataDir, uniqueFolders{f}, G.matFileName);
                assert(isfile(matFile), 'LoadData:FileNotFound', ...
                    'File not found: %s', matFile);

                varsHere = varNames(folderIdx == f);
                loaded   = load(matFile, varsHere{:});

                inFolder = find(folderIdx == f);
                for ii = 1:numel(inFolder)
                    s = inFolder(ii);
                    assert(isfield(loaded, varNames{s}), ...
                        'LoadData:VarNotFound', ...
                        'Variable "%s" not in %s.', varNames{s}, matFile);
                    src = loaded.(varNames{s});
                    sourceArr{s} = AnlModes.LoadData.iResolvePath( ...
                        src, trunkSegs, uniqueSources{s});
                    assert(isstruct(sourceArr{s}), ...
                        'LoadData:NotStruct', ...
                        ['Trunk endpoint at source "%s" is not a ', ...
                         'struct array.'], uniqueSources{s});
                end
            end

            % --- 6. Group selections by remaining path (= leaf identifier).
            remKeys = cellfun(@(c) strjoin(c, '/'), remSegs, ...
                              'UniformOutput', false);
            [uniqueRem, ~, remIdx] = unique(remKeys, 'stable');
            nLeaf = numel(uniqueRem);

            % --- 7. Sibling-length consistency check (errors on mismatch).
            AnlModes.LoadData.iValidateSiblingLengths( ...
                remSegs, remIdx, srcIdx, sourceArr, uniqueRem, nLeaf);

            % --- 8. Build per-source filtered struct arrays.
            %        Each per-source array keeps only the selected leaves
            %        and nests them according to the remaining segments.
            perSource = cell(1, nSrc);
            for s = 1:nSrc
                srcA  = sourceArr{s};
                nElem = numel(srcA);
                if nElem == 0
                    perSource{s} = struct([]);
                    continue;
                end

                elems = repmat({struct()}, 1, nElem);
                for r = 1:nLeaf
                    pickPath = find(srcIdx == s & remIdx == r, 1);
                    if isempty(pickPath); continue; end
                    segs = remSegs{pickPath};
                    for j = 1:nElem
                        if isempty(segs)
                            % No divergence: keep the whole element.
                            elems{j} = srcA(j);
                        else
                            val = AnlModes.LoadData.iGetNested( ...
                                srcA(j), segs);
                            elems{j} = AnlModes.LoadData.iSetNested( ...
                                elems{j}, segs, val);
                        end
                    end
                end
                perSource{s} = [elems{:}];
            end

            % --- 9. Align fields across sources, then concatenate.
            perSource = AnlModes.LoadData.iAlignFields(perSource);
            S = [perSource{:}];

            obj.Data = S;

            fprintf(['LoadData: merged %d path(s) from %d source(s) ', ...
                     '-> result length %d.\n'], nPath, nSrc, numel(S));

            % --- 10. Optionally persist the merged struct via the Logger.
            if P.saveData && ~isempty(obj.Logger)
                obj.Logger.saveConfig('MergedData', S);
            end
        end
    end

    methods (Static, Access = private)
        function trunkSegs = iLongestCommonPrefix(cellOfSegs)
            % Longest common prefix across cell-of-cells of strings; at
            % least one segment is left after the trunk for every path.
            trunkSegs = {};
            if isempty(cellOfSegs); return; end
            minLen   = min(cellfun(@numel, cellOfSegs));
            maxTrunk = minLen - 1;
            if maxTrunk < 1; return; end
            for i = 1:maxTrunk
                seg = cellOfSegs{1}{i};
                if all(cellfun(@(c) strcmp(c{i}, seg), cellOfSegs))
                    trunkSegs{end+1} = seg; %#ok<AGROW>
                else
                    return;
                end
            end
        end

        function v = iResolvePath(root, segs, srcLabel)
            % Walk ROOT along the field sequence SEGS. Errors if any
            % intermediate level is not a length-1 struct or if a field is
            % missing. SRCLABEL is used in error messages for context.
            v = root;
            for i = 1:numel(segs)
                here = sprintf('%s/%s', srcLabel, ...
                               strjoin(segs(1:max(i-1,0)), '/'));
                assert(isstruct(v), 'LoadData:NotStructAtPath', ...
                    'Cannot descend at "%s": value is not a struct.', here);
                assert(isscalar(v), 'LoadData:UnexpectedStructArray', ...
                    'Encountered struct array at "%s" while traversing trunk.', ...
                    here);
                assert(isfield(v, segs{i}), 'LoadData:MissingField', ...
                    'Field "%s" not found at "%s".', segs{i}, here);
                v = v.(segs{i});
            end
        end

        function v = iGetNested(s, segs)
            % Read a nested field path SEGS from a length-1 struct S.
            v = s;
            for i = 1:numel(segs)
                here = strjoin(segs(1:max(i-1,0)), '/');
                assert(isstruct(v), 'LoadData:NotStructAtNested', ...
                    'Cannot descend at "%s": value is not a struct.', here);
                assert(isscalar(v), 'LoadData:NestedStructArray', ...
                    'Encountered struct array at "%s" while reading leaf.', ...
                    here);
                assert(isfield(v, segs{i}), 'LoadData:MissingNestedField', ...
                    'Nested field "%s" not found at "%s".', segs{i}, here);
                v = v.(segs{i});
            end
        end

        function s = iSetNested(s, segs, v)
            % Write VALUE V into the nested field path SEGS within S,
            % creating intermediate structs as needed.
            if isscalar(segs)
                s.(segs{1}) = v;
            else
                if ~isfield(s, segs{1}) || ~isstruct(s.(segs{1}))
                    s.(segs{1}) = struct();
                end
                s.(segs{1}) = AnlModes.LoadData.iSetNested( ...
                    s.(segs{1}), segs(2:end), v);
            end
        end

        function arrays = iAlignFields(arrays)
            % Make every struct array in ARRAYS expose the same fields
            % (union) in the same order; missing fields are filled with [].
            allFields = {};
            for i = 1:numel(arrays)
                if isempty(arrays{i}); continue; end
                allFields = union(allFields, fieldnames(arrays{i}), 'stable');
            end
            for i = 1:numel(arrays)
                if isempty(arrays{i}); continue; end
                miss = setdiff(allFields, fieldnames(arrays{i}));
                for f = 1:numel(miss)
                    [arrays{i}.(miss{f})] = deal([]);
                end
                arrays{i} = orderfields(arrays{i}, allFields);
            end
        end

        function iValidateSiblingLengths(remSegs, remIdx, srcIdx, ...
                                         sourceArr, uniqueRem, nLeaf)
            % Group leaves by their parent path; within each group the
            % merged total length (sum of contributing sources' n_i) must
            % agree. Leaves under different parents are independent
            % branches and may have different lengths.
            totalLen  = zeros(1, nLeaf);
            parentKey = cell(1, nLeaf);
            for r = 1:nLeaf
                idxAny = find(remIdx == r, 1);
                segs   = remSegs{idxAny};
                if numel(segs) <= 1
                    parentKey{r} = '';   % root parent
                else
                    parentKey{r} = strjoin(segs(1:end-1), '/');
                end
                coverSrc    = unique(srcIdx(remIdx == r));
                totalLen(r) = sum(arrayfun( ...
                    @(s) numel(sourceArr{s}), coverSrc));
            end

            [uniqueParents, ~, gIdx] = unique(parentKey);
            for p = 1:numel(uniqueParents)
                mask = (gIdx == p);
                if sum(mask) <= 1; continue; end
                lens = totalLen(mask);
                if numel(unique(lens)) > 1
                    siblings = uniqueRem(mask);
                    detail = arrayfun( ...
                        @(k) sprintf('%s=%d', siblings{k}, lens(k)), ...
                        1:numel(siblings), 'UniformOutput', false);
                    error('LoadData:SiblingLengthMismatch', ...
                        ['Sibling leaves under "%s" have mismatched ', ...
                         'merged lengths: %s.'], ...
                        uniqueParents{p}, strjoin(detail, ', '));
                end
            end
        end
    end
end
