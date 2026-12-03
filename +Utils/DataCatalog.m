classdef DataCatalog
    % DATACATALOG: One-file index for Data/ outputs, notes, and analysis lookup snippets.
    %{
    ROLE IN THE PROJECT
      Lightweight experiment/analysis log that lives outside Data/ and is
      excluded from GitHub. Explicit local SSH helpers synchronize its snapshot;
      SSH MATLAB runs refresh it after success or failure. DataLogger.finalize() appends one JSON
      line per saved output folder to DataCatalog/records.jsonl. Each record
      keeps the remote Data path and the operator note in the same object,
      making the file easy for humans and agents to search without joining
      separate annotation tables.

    STORAGE
      DataCatalog/records.jsonl, one JSON object per line:
        remote_data_path  "Data/<Wafer><Chip>/<Dut>/<Mode>/<Run...>"
        note              free-form operator note, possibly empty
        created_at        local MATLAB timestamp when the record was written

      The DataLogger receives an absolute platform-specific FolderPath such
      as ".../Data/Test/test/SampleDCSeq/Run1_1_..."; toDataPath() stores
      only the portable "Data/..." suffix in records.jsonl.

    NOTE CAPTURE
      Preferred non-blocking path:
        globalCfg.CatalogNote = 'good retention; clean contact';

      Optional interactive path for a MATLAB command window:
        globalCfg.PromptForNote = true;

      The project remote script uses `matlab -batch`, so interactive input
      is intentionally skipped in batch sessions. Add or extend notes after
      the run with:
        Utils.DataCatalog.addNote('latest', 'use this for Fig. 2');
        Utils.DataCatalog.addNote('Run1_1_20260406_190595', 'bad contact');

    SEARCH AND ANALYSIS HANDOFF
      Utils.DataCatalog.find('C7 Wc100 good retention') scans the path and
      note fields and returns the best matching records. Agents should use
      this API instead of reading the whole records.jsonl file.

      Utils.DataCatalog.showDataStructureInput('latest good retention')
      prints paste-ready main_anl.m fields for ShowDataStructure. After the
      user picks paths in ShowDataStructure, read the relevant TestMode
      payload and write LoadData.dataPath explicitly from selectedPathList.

    DELETION
      Data deletion is intentionally handled by the shell helper, because
      the data lives on the remote Windows workstation:

        bash scripts/delete-data.sh <catalog-query>

      The helper synchronizes records, finds exactly one record by path or
      note text, quarantines that remote Data folder under Data/.RemoteTrash/,
      and removes its JSONL record with a remote-revision check and backup.
      No automatic permanent purge is performed. See local scripts/README.md
      for pull/push/replace conflicts and restoration. Prefer marking a run as
      unsuccessful with addNote() when you only need provenance; delete
      only when the output folder itself should be removed.
    %}

    methods (Static)
        function note = collectNote(globalCfg)
            note = '';
            if nargin < 1 || ~isstruct(globalCfg)
                return;
            end

            if isfield(globalCfg, 'CatalogNote')
                note = Utils.DataCatalog.scalarText(globalCfg.CatalogNote);
            elseif isfield(globalCfg, 'DataCatalogNote')
                note = Utils.DataCatalog.scalarText(globalCfg.DataCatalogNote);
            end

            promptForNote = false;
            if isfield(globalCfg, 'PromptForNote')
                promptForNote = Utils.DataCatalog.isTruthy(globalCfg.PromptForNote);
            end

            if isempty(strtrim(note)) && promptForNote
                if Utils.DataCatalog.isBatchSession()
                    warning('DataCatalog:PromptSkipped', ...
                        ['PromptForNote is true, but MATLAB is running in batch mode. ', ...
                         'Set CatalogNote before the run or call Utils.DataCatalog.addNote afterward.']);
                else
                    note = input('DataCatalog note (optional): ', 's');
                end
            end

            note = strtrim(Utils.DataCatalog.scalarText(note));
        end

        function appendRecord(folderPath, note)
            if nargin < 2
                note = '';
            end

            record = struct();
            record.remote_data_path = char(Utils.DataCatalog.toDataPath(folderPath));
            record.note = Utils.DataCatalog.scalarText(note);
            record.created_at = char(datetime('now', 'Format', 'yyyy-MM-dd''T''HH:mm:ss'));

            catalogDir = Utils.DataCatalog.catalogDir();
            if ~exist(catalogDir, 'dir')
                mkdir(catalogDir);
            end

            fid = fopen(Utils.DataCatalog.recordFile(), 'a');
            if fid == -1
                error('DataCatalog:OpenFailed', 'Could not open DataCatalog/records.jsonl for append.');
            end
            cleaner = onCleanup(@() fclose(fid));
            fprintf(fid, '%s\n', jsonencode(record));
            clear cleaner;
        end

        function dataPath = toDataPath(folderPath)
            pathText = Utils.DataCatalog.scalarText(folderPath);
            pathText = strrep(pathText, '\', '/');
            parts = strsplit(pathText, '/');
            dataIdx = builtin('find', strcmp(parts, 'Data'), 1, 'last');

            if isempty(dataIdx)
                dataPath = pathText;
            else
                dataPath = strjoin(parts(dataIdx:end), '/');
            end
        end

        function records = readRecords()
            records = Utils.DataCatalog.emptyRecords();
            filePath = Utils.DataCatalog.recordFile();
            if ~exist(filePath, 'file')
                return;
            end

            fid = fopen(filePath, 'r');
            if fid == -1
                error('DataCatalog:OpenFailed', 'Could not open DataCatalog/records.jsonl for read.');
            end
            cleaner = onCleanup(@() fclose(fid));

            while true
                line = fgetl(fid);
                if ~ischar(line)
                    break;
                end
                line = strtrim(line);
                if isempty(line)
                    continue;
                end

                try
                    raw = jsondecode(line);
                    records(end + 1) = Utils.DataCatalog.normalizeRecord(raw); %#ok<AGROW>
                catch ME
                    warning('DataCatalog:BadRecord', ...
                        'Skipping malformed DataCatalog line: %s', ME.message);
                end
            end

            clear cleaner;
        end

        function records = find(query, maxResults)
            if nargin < 1 || isempty(query)
                query = 'latest';
            end
            if nargin < 2 || isempty(maxResults)
                maxResults = 5;
            end

            allRecords = Utils.DataCatalog.readRecords();
            records = Utils.DataCatalog.emptyRecords();
            if isempty(allRecords)
                if nargout == 0
                    fprintf('No DataCatalog records found.\n');
                end
                return;
            end

            idx = Utils.DataCatalog.matchIndices(allRecords, query, maxResults);
            records = allRecords(idx);

            if nargout == 0
                Utils.DataCatalog.printRecords(records);
                clear records;
            end
        end

        function record = addNote(query, note)
            if nargin < 2
                error('DataCatalog:AddNoteNeedsNote', ...
                    'Usage: Utils.DataCatalog.addNote(query, note)');
            end

            records = Utils.DataCatalog.readRecords();
            if isempty(records)
                error('DataCatalog:NoRecords', 'No DataCatalog records found.');
            end

            idx = Utils.DataCatalog.matchIndices(records, query, 1);
            if isempty(idx)
                error('DataCatalog:NoMatch', 'No DataCatalog record matched "%s".', ...
                    Utils.DataCatalog.scalarText(query));
            end

            stamp = char(datetime('now', 'Format', 'yyyy-MM-dd HH:mm:ss'));
            newNote = strtrim(Utils.DataCatalog.scalarText(note));
            if isempty(newNote)
                record = records(idx);
                return;
            end

            if isempty(strtrim(records(idx).note))
                records(idx).note = newNote;
            else
                records(idx).note = sprintf('%s\n[%s] %s', ...
                    records(idx).note, stamp, newNote);
            end

            Utils.DataCatalog.writeRecords(records);
            record = records(idx);

            if nargout == 0
                fprintf('Updated note for %s\n', record.remote_data_path);
                clear record;
            end
        end

        function snippet = showDataStructureInput(query)
            if nargin < 1 || isempty(query)
                query = 'latest';
            end

            records = Utils.DataCatalog.find(query, 1);
            if isempty(records)
                error('DataCatalog:NoMatch', 'No DataCatalog record matched "%s".', ...
                    Utils.DataCatalog.scalarText(query));
            end

            snippet = Utils.DataCatalog.makeShowDataStructureSnippet(records(1).remote_data_path);
            if nargout == 0
                fprintf('%s\n', snippet);
                clear snippet;
            end
        end
    end

    methods (Static, Access = private)
        function catalogDir = catalogDir()
            [utilsDir, ~, ~] = fileparts(mfilename('fullpath'));
            catalogDir = fullfile(utilsDir, '..', 'DataCatalog');
        end

        function filePath = recordFile()
            filePath = fullfile(Utils.DataCatalog.catalogDir(), 'records.jsonl');
        end

        function records = emptyRecords()
            records = struct('remote_data_path', {}, 'note', {}, 'created_at', {});
        end

        function record = normalizeRecord(raw)
            record = struct('remote_data_path', '', 'note', '', 'created_at', '');

            if isfield(raw, 'remote_data_path')
                record.remote_data_path = Utils.DataCatalog.scalarText(raw.remote_data_path);
            end
            if isfield(raw, 'note')
                record.note = Utils.DataCatalog.scalarText(raw.note);
            end
            if isfield(raw, 'created_at')
                record.created_at = Utils.DataCatalog.scalarText(raw.created_at);
            end
        end

        function writeRecords(records)
            catalogDir = Utils.DataCatalog.catalogDir();
            if ~exist(catalogDir, 'dir')
                mkdir(catalogDir);
            end

            fid = fopen(Utils.DataCatalog.recordFile(), 'w');
            if fid == -1
                error('DataCatalog:OpenFailed', 'Could not open DataCatalog/records.jsonl for write.');
            end
            cleaner = onCleanup(@() fclose(fid));

            for i = 1:numel(records)
                fprintf(fid, '%s\n', jsonencode(records(i)));
            end

            clear cleaner;
        end

        function idx = matchIndices(records, query, maxResults)
            queryText = strtrim(lower(Utils.DataCatalog.scalarText(query)));
            tokens = Utils.DataCatalog.tokenize(queryText);

            if isempty(tokens) || (numel(tokens) == 1 && strcmp(tokens{1}, 'latest'))
                idx = numel(records):-1:max(1, numel(records) - maxResults + 1);
                return;
            end

            scores = -inf(1, numel(records));
            queryWithoutLatest = strtrim(strrep(queryText, 'latest', ''));

            for i = 1:numel(records)
                pathText = lower(records(i).remote_data_path);
                noteText = lower(records(i).note);
                combined = [pathText, ' ', noteText];
                score = 0;

                if ~isempty(queryWithoutLatest) && contains(combined, queryWithoutLatest)
                    score = score + 20;
                end

                for j = 1:numel(tokens)
                    token = tokens{j};
                    if strcmp(token, 'latest')
                        continue;
                    end
                    if contains(pathText, token)
                        score = score + 2;
                    end
                    if contains(noteText, token)
                        score = score + 3;
                    end
                end

                if score > 0
                    scores(i) = score;
                end
            end

            candidates = builtin('find', isfinite(scores));
            if isempty(candidates)
                idx = [];
                return;
            end

            rankScore = scores(candidates) * 1000000 + candidates;
            [~, order] = sort(rankScore, 'descend');
            idx = candidates(order(1:min(maxResults, numel(order))));
        end

        function tokens = tokenize(text)
            text = Utils.DataCatalog.scalarText(text);
            text = lower(text);
            text = regexprep(text, '[/\\_\-.,;:()\[\]{}]+', ' ');
            raw = strsplit(strtrim(text));
            tokens = {};
            for i = 1:numel(raw)
                token = strtrim(raw{i});
                if ~isempty(token)
                    tokens{end + 1} = token; %#ok<AGROW>
                end
            end
            tokens = unique(tokens, 'stable');
        end

        function printRecords(records)
            if isempty(records)
                fprintf('No matching DataCatalog records found.\n');
                return;
            end

            for i = 1:numel(records)
                fprintf('%d. %s\n', i, records(i).remote_data_path);
                if ~isempty(strtrim(records(i).created_at))
                    fprintf('   created_at: %s\n', records(i).created_at);
                end
                if ~isempty(strtrim(records(i).note))
                    fprintf('   note: %s\n', records(i).note);
                end
            end
        end

        function snippet = makeShowDataStructureSnippet(remoteDataPath)
            pathText = strrep(Utils.DataCatalog.scalarText(remoteDataPath), '\', '/');
            parts = strsplit(pathText, '/');
            dataIdx = builtin('find', strcmp(parts, 'Data'), 1, 'last');
            if isempty(dataIdx) || numel(parts) < dataIdx + 4
                error('DataCatalog:BadDataPath', ...
                    'Expected Data/<WaferChip>/<Dut>/<Mode>/<Run...>, got "%s".', pathText);
            end

            folderName = parts{dataIdx + 4};
            if ~startsWith(folderName, 'Run') && ~startsWith(folderName, 'Analysis_')
                error('DataCatalog:NotDataOutputFolder', ...
                    ['ShowDataStructure needs a Run... or Analysis_... ', ...
                     'output folder. Matched "%s" instead.'], folderName);
            end

            waferChip = Utils.DataCatalog.escapeMatlabString(parts{dataIdx + 1});
            dut = Utils.DataCatalog.escapeMatlabString(parts{dataIdx + 2});
            dataMode = Utils.DataCatalog.escapeMatlabString(parts{dataIdx + 3});
            folderName = Utils.DataCatalog.escapeMatlabString(folderName);

            snippet = sprintf([ ...
                'anlCfg.Wafer = ''%s'';\n', ...
                'anlCfg.Chip = '''';\n', ...
                'anlCfg.Dut = ''%s'';\n', ...
                'anlCfg.dataMode = ''%s'';\n', ...
                'anlCfg.selectedMode = ''ShowDataStructure'';\n', ...
                'anlOverrides.global = struct(''folderList'', {{{''%s''}}});'], ...
                waferChip, dut, dataMode, folderName);
        end

        function text = scalarText(value)
            if nargin < 1 || isempty(value)
                text = '';
                return;
            end

            if ischar(value)
                text = value;
            elseif isstring(value)
                text = char(strjoin(value, ' '));
            elseif iscell(value)
                parts = cell(1, numel(value));
                for i = 1:numel(value)
                    parts{i} = Utils.DataCatalog.scalarText(value{i});
                end
                text = strjoin(parts, ' ');
            else
                try
                    text = char(string(value));
                catch
                    text = '';
                end
            end
        end

        function text = escapeMatlabString(text)
            text = strrep(text, '''', '''''');
        end

        function tf = isTruthy(value)
            if islogical(value)
                tf = any(value(:));
            elseif isnumeric(value)
                tf = any(value(:) ~= 0);
            else
                text = lower(strtrim(Utils.DataCatalog.scalarText(value)));
                tf = any(strcmp(text, {'true', '1', 'yes', 'y', 'on'}));
            end
        end

        function tf = isBatchSession()
            tf = false;
            if exist('batchStartupOptionUsed', 'file') == 2 || ...
                    exist('batchStartupOptionUsed', 'builtin') == 5
                try
                    tf = batchStartupOptionUsed();
                catch
                    tf = false;
                end
            end
        end
    end
end
