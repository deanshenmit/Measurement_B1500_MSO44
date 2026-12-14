classdef DataLogger < handle
    % DATALOGGER: Disk-backed sink for an entire run; owns Params/Results trees, MAT I/O, plots, and diary.
    %{
    ROLE IN THE PROJECT
      Single point of contact between volatile experiment state (DataTrackers
      in RAM, live MATLAB figures) and persistent storage (a -v7.3 .mat file
      and PNG snapshots on disk). Every TestMode/AnlMode receives a
      DataLogger handle in its constructor and never touches the file system
      directly. ExpScript creates one DataLogger per run-folder, calls
      finalize() at the end, and lets the destructor catch crashes.

    LIFECYCLE
      1. Construct: DataLogger(folder, globalCfg)
           - Creates folder if needed
           - Creates Params/Results DataTrackers (RAM)
           - In experiment mode: opens MeasurementData.mat (-v7.3) and
             starts diary(log.txt)
           - In analysis mode: opens ProcessedData.mat
      2. During run:
           - Modes append to .Params and .Results via DataTracker methods
           - Modes call .preparePlot(modeName) for an Axes handle, draw,
             then call .savePlot(modeName) to push a PNG
           - Modes call .saveConfig(varName, struct) to persist arbitrary
             metadata (GlobalConfig, UserOverrides, ...)
           - Modes call .sync() periodically — flushes everything except the
             most recent run (the "still mid-write" guard) to disk as
             Params_NNN / Results_NNN, freeing RAM.
      3. Finalize: .finalize()
           - Flushes EVERYTHING (flushAll=true)
           - Saves any unsaved figures
           - Calls .consolidate('Params') and .consolidate('Results') —
             merges Params_NNN / Results_NNN fragments into the minimum
             number of FinalParams_NNN / FinalResults_NNN structs that fit
             in memory. Oversized Result paths are split off into a separate
             OversizedData.mat file.
           - Calls .cleanupMatFile() to delete fragment vars, leaving only
             FinalParams_NNN, FinalResults_NNN, and any saveConfig()'d vars.
           - Appends a compact DataCatalog/records.jsonl record containing
             the portable Data/... path and optional run/analysis note.
           - Closes diary.
      4. delete (destructor): emergency finalize() if not already finalized.

    OUTPUT FILES (in folder)
      experiment mode:
        MeasurementData.mat   FinalParams_001..NNN, FinalResults_001..NNN,
                              GlobalConfig, UserOverrides, ...
        OversizedData.mat     OversizedResults_NNN (only if some path
                              exceeds the memory budget during consolidation)
        plot_<mode>_NNN.png   auto-numbered figure snapshots
        log.txt               full diary
      analysis mode:
        ProcessedData.mat     Specs, Results, ... (no fragmenting; analysis
                              is expected to fit in one struct)

    MASTER SWITCHES (set via globalCfg in constructor)
      Mode             'experiment' or 'analysis'
      SaveDataEnabled  if false, no MAT writing, no diary
      PlottingEnabled  if false, preparePlot returns []
      SavePlotEnabled  if false, savePlot is a no-op
      SaveJsonEnabled  if true, finalize() also exports MeasurementData.json
      globalCfg.finalizeOnLocalDisk=true stages experiment consolidation on
      Windows local disk, then publishes back to the run folder and preserves
      the originally flushed file as MeasurementData.fragments.mat.

    PUBLIC API
      sync()                    - Flush everything except in-flight run.
      saveConfig(name, struct)  - Add a top-level variable to the MAT.
      preparePlot(modeName)     - Return Axes; create/clear figure for mode.
      savePlot(modeName, [matf])- Save figure as PNG (or .fig if matf=true).
      finalize()                - Flush, consolidate, clean up. Idempotent.
      stopLogging()             - Stop diary early.
      getFolderPath()           - Folder string.
      DataCatalog note fields   - If globalCfg.CatalogNote is present, it
                                  is saved with the DataCatalog record. If
                                  globalCfg.PromptForNote=true and MATLAB
                                  is not running in -batch mode, finalize()
                                  asks for a command-window note.

    CONSOLIDATION ALGORITHM (for very long runs)
      During a run, sync() writes Params_001, Params_002, ... and Results
      similarly, each containing only the *new* portion of the tree since
      the previous sync. On finalize:
        - scanFragments  walks every fragment to build a unified skeleton
                         and per-path size-in-bytes map.
        - dfsPaths       lists every node path (DFS, self-first).
        - planBatches    greedily groups paths so each batch fits in 60% of
                         available RAM.
        - executeBatch   loads each fragment, extracts only the in-batch
                         paths, merges into an accumulator struct.
        - On OOM: splits the failing batch in half and retries; if a single
                  path is still too big, marks it as oversized.
        - cleanupMatFile rebuilds the .mat file removing obsolete fragments
                         and rewrites oversized paths into OversizedData.mat.

    PITFALLS
      - You MUST call finalize() (or let the destructor run) — fragment
        files are unfriendly to load if consolidation never ran.
      - Once finalized, IsFinalized=true and subsequent finalize() calls
        are no-ops. Make a new logger to start a new run.
      - The destructor catches Ctrl+C; expect "emergency save" prints if
        you abort mid-run, and check for `incompleteParams_NNN` /
        `incompleteResults_NNN` vars in the .mat afterward.
      - savePlot uses an internal counter per modeName; closing the figure
          does NOT reset the counter. PNG names are stable across crashes.
    %}
    properties
        FolderPath     
        MatFilePath     
        MatFileObj      
        GlobalCfg = struct();
        
        % Data Containers
        Params          % Utils.DataTracker
        Results         % Utils.DataTracker
        
        % Metadata to track absolute disk positions
        DiskCounts = struct('Params', 0, 'Results', 0);
        IsFinalized = false; % Guard flag to prevent redundant finalization

        % --- Figure Management Properties ---
        FigHandles = struct(); % Tracks persistent figure handles per mode
        FigCounts = struct();  % Tracks how many images saved per mode
        FigUnsaved = struct(); % Boolean flag: true if plot updated but not saved

        % --- Master Switches ---
        Mode            = 'experiment';
        SaveDataEnabled = true; % Controls if data is saved to disk
        PlottingEnabled = true; % Controls if figures are drawn
        SavePlotEnabled = true; % Controls if figures are saved
        SaveJsonEnabled = false;
    end
    
    methods
        function obj = DataLogger(targetFolder, globalCfg)
            % CONSTRUCTOR
            % Inputs:
            %   targetFolder: Directory to save data/plots
            %   enableData:   (Optional, default true) Set false to disable .mat saving
            %   enablePlot:   (Optional, default true) Set false to disable plotting
            
            if nargin >= 2
                obj.GlobalCfg       = globalCfg;
                obj.Mode            = globalCfg.mode;
                obj.SaveDataEnabled = globalCfg.enableData;
                obj.PlottingEnabled = globalCfg.enablePlot; 
                obj.SavePlotEnabled = globalCfg.enablePlotSave;
                obj.SaveJsonEnabled = globalCfg.enableJson;
            end
            obj.FolderPath = targetFolder;
            if ~exist(obj.FolderPath, 'dir') && (obj.SaveDataEnabled || obj.SavePlotEnabled)
                mkdir(obj.FolderPath); 
            end
            
            obj.Params = Utils.DataTracker();
            obj.Results = Utils.DataTracker();
            
            if obj.SaveDataEnabled
                % Initialize -v7.3 MatFile
                if obj.Mode == "experiment"
                    obj.MatFilePath = fullfile(obj.FolderPath, 'MeasurementData.mat');
                else
                    obj.MatFilePath = fullfile(obj.FolderPath, 'ProcessedData.mat');
                end
                save(obj.MatFilePath, 'targetFolder', '-v7.3'); 
                obj.MatFileObj = matfile(obj.MatFilePath, 'Writable', true);
            
                % --- Diary Logic ---
                diary off;
                localLog = fullfile(obj.FolderPath, 'log.txt');
                diary(localLog);
                fprintf('=== Log Started: %s ===\n', char(datetime('now')));
            end
        end
        
        function sync(obj)
            % Global Harvest: No inputs needed, cleans everything.
            obj.syncInternal('Params', false);
            obj.syncInternal('Results', false);
        end

        function saveConfig(obj, varName, structData)
            % Saves configuration structures (Global, Overrides, FinalParams)
            % Usage: logger.saveConfig('UserOverrides', overrides);
            if obj.SaveDataEnabled
                obj.MatFileObj.(varName) = structData;
            end
        end
        
        function fullPath = getFolderPath(obj)
            % Helper to return the folder path (e.g., for saving images)
            fullPath = obj.FolderPath;
        end

        function stopLogging(obj)
            % Manually stop the diary if needed before the object is destroyed
            diary off;
        end

        function ax = preparePlot(obj, modeName)
            % PREPAREPLOT: Gets or creates a persistent figure for a specific mode.
            % It clears the axes for fresh drawing and marks the figure as "unsaved".

            if ~obj.PlottingEnabled
                ax = []; 
                return;
            end
            
            % 1. Create figure if it doesn't exist or was closed by user
            if ~isfield(obj.FigHandles, modeName) || ~isvalid(obj.FigHandles.(modeName))
                fig = figure('Name', ['Monitor: ', modeName], ...
                             'Color', 'w', 'NumberTitle', 'off');
                obj.FigHandles.(modeName) = fig;
            else
                % Bring existing figure to front without stealing focus abruptly
                fig = obj.FigHandles.(modeName);
                figure(fig); 
            end
            
            % 2. Prepare axes
            clf(fig); % Clear previous lines to prevent memory leak
            ax = gca(fig);
            
            % 3. Mark as dirty (needs saving)
            obj.FigUnsaved.(modeName) = true;
        end

        function savePlot(obj, modeName, saveMatfig)
            % SAVEPLOT: Saves the current figure for the mode to disk.
            % Uses auto-incrementing naming convention.

            if nargin < 3
                saveMatfig = false;
            end

            if ~obj.SavePlotEnabled || ~obj.PlottingEnabled
                return;
            end
            
            if ~isfield(obj.FigHandles, modeName) || ~isvalid(obj.FigHandles.(modeName))
                return; % No valid figure to save
            end
            
            % Only save if there's new data
            if ~isfield(obj.FigUnsaved, modeName) || ~obj.FigUnsaved.(modeName)
                return; 
            end
            
            % Initialize or increment count
            if ~isfield(obj.FigCounts, modeName)
                obj.FigCounts.(modeName) = 1;
            else
                obj.FigCounts.(modeName) = obj.FigCounts.(modeName) + 1;
            end
            
            count = obj.FigCounts.(modeName);
            fig = obj.FigHandles.(modeName);

            if saveMatfig
                % File naming: e.g., "plot_VGSweep_001.png"
                fileName = sprintf('plot_%s_%03d.fig', modeName, count);
                fullPath = fullfile(obj.FolderPath, fileName);
                
                % Save image
                savefig(fig, fullPath);
            else
                % File naming: e.g., "plot_VGSweep_001.png"
                fileName = sprintf('plot_%s_%03d.png', modeName, count);
                fullPath = fullfile(obj.FolderPath, fileName);
                
                % Save image
                saveas(fig, fullPath);
            end
            fprintf(' -> Figure saved: %s\n', fileName);
            
            % Mark as cleanly saved
            obj.FigUnsaved.(modeName) = false;
        end

        function finalize(obj)
            % Save the absolute last node of each mode before closing.
            if obj.IsFinalized
                return; 
            end

            % 1. Save all pending data (Pass true for flushAll)
            obj.syncInternal('Params', true);
            obj.syncInternal('Results', true);
            
            % 1. Emergency Save for open, unsaved figures
            if obj.SavePlotEnabled
                modes = fieldnames(obj.FigUnsaved);
                for i = 1:length(modes)
                    m = modes{i};
                    if obj.FigUnsaved.(m)
                        fprintf('Notice: Auto-saving uncommitted plot for %s...\n', m);
                        obj.savePlot(m);
                    end
                end
            end

            % 3. Consolidate numbered fragments into minimal Final* outputs
            if obj.SaveDataEnabled && obj.Mode == "experiment"
                if ispc && isfield(obj.GlobalCfg,'finalizeOnLocalDisk') && obj.GlobalCfg.finalizeOnLocalDisk
                    obj.consolidateOnLocalDisk();
                else
                    obj.consolidate('Params');
                    oversizedResults = obj.consolidate('Results');
                    obj.cleanupMatFile(oversizedResults);
                end
            end

            if obj.SaveDataEnabled && obj.SaveJsonEnabled
                obj.saveJson();
            end
            
            % 3. Save diary and the lightweight run/analysis catalog record
            if obj.SaveDataEnabled
                note = Utils.DataCatalog.collectNote(obj.GlobalCfg);
                try
                    Utils.DataCatalog.appendRecord(obj.FolderPath, note);
                catch ME
                    warning('DataLogger:DataCatalogFailed', ...
                        'Could not update DataCatalog: %s', ME.message);
                end
                fprintf('=== Log Ended: %s ===\n', char(datetime('now')));
                diary off;
            end

            obj.IsFinalized = true; % Mark as finished
        end

        function consolidateOnLocalDisk(obj)
            % Keep raw flushed fragments on the share until the rebuilt file is ready.
            target=obj.MatFilePath;
            backup=fullfile(obj.FolderPath,'MeasurementData.fragments.mat');
            assert(~isfile(backup),'DataLogger:ArchiveExists','Fragment backup already exists.');
            scratch=tempname;
            assert(~startsWith(scratch,'\'),'DataLogger:Scratch','MATLAB temp directory must be on the workstation.');
            [created,message]=mkdir(scratch);
            assert(created,'DataLogger:Scratch','Cannot create local consolidation directory: %s',message);
            restore=onCleanup(@()obj.restoreConsolidationPath(target,scratch));
            candidate=fullfile(scratch,'MeasurementData.mat');
            obj.MatFileObj=[];
            fprintf('Copying flushed MAT file to Windows local scratch for consolidation...\n');
            [copied,message]=copyfile(target,candidate);
            assert(copied,'DataLogger:Scratch','Cannot stage measurement file: %s',message);
            obj.MatFilePath=candidate;
            obj.MatFileObj=matfile(candidate,'Writable',true);
            obj.consolidate('Params');
            oversized=obj.consolidate('Results');
            obj.cleanupMatFile(oversized);
            obj.MatFileObj=[];
            stage=tempname(obj.FolderPath);
            cleanupStage=onCleanup(@()Utils.DataLogger.removeStagedFiles(stage));
            fprintf('Publishing consolidated MAT file and retaining the original fragment backup...\n');
            [copied,message]=copyfile(candidate,stage);
            assert(copied,'DataLogger:Publish','Cannot stage consolidated MAT on the share: %s',message);
            if ~isempty(oversized)
                [copied,message]=copyfile(fullfile(scratch,'OversizedData.mat'),[stage '.oversized']);
                assert(copied,'DataLogger:Publish','Cannot stage oversized data: %s',message);
                System.IO.File.Move([stage '.oversized'],fullfile(obj.FolderPath,'OversizedData.mat'));
            end
            System.IO.File.Replace(stage,target,backup);
            fprintf('Published consolidated MAT and retained MeasurementData.fragments.mat.\n');
        end

        function restoreConsolidationPath(obj,target,scratch)
            obj.MatFileObj=[];
            obj.MatFilePath=target;
            obj.MatFileObj=matfile(target,'Writable',true);
            if isfolder(scratch), rmdir(scratch,'s'); end
        end

        function oversizedPaths = consolidate(obj, typeName)
            % CONSOLIDATE: Merges all numbered fragments (e.g., Results_001,
            % Results_002, ...) in the MAT file into the minimum number of
            % consolidated structs (FinalResults_001, ...).
            %
            % This is called at the end of finalize() for both 'Params' and
            % 'Results'. Params always succeeds in one shot. Results may need
            % to be split into multiple pieces if memory is limited.
            %
            % Does NOT touch incomplete* fragments — they are left as-is.
            % Different snapshot fields are unioned with empty placeholders.
            % Successful/raw and failed/diagnostic histories retain their order.
        
            oversizedPaths = {};

            % 1. Discover all numbered fragments for this type
            allVars = who(obj.MatFileObj);
            fragNames = obj.numberedFragments(allVars,typeName);
        
            if isempty(fragNames)
                return; % Nothing to consolidate
            end
        
            nFragments = length(fragNames);
            fprintf('Consolidating %d %s fragments...\n', nFragments, typeName);
        
            % 2. Scan all fragments: build unified skeleton + per-node size map
            [skeleton, sizeMap] = obj.scanFragments(fragNames);
        
            % 3. Generate DFS path list (self-first at each node)
            allPaths = obj.dfsPaths(skeleton);
        
            % 4. Determine memory budget
            budget = obj.detectMemoryBudget();
        
            % 5. Plan batches based on size estimates
            [batches, oversizedPaths] = obj.planBatches(allPaths, sizeMap, budget);
        
            % 6. Execute batches
            outputCount = 0;
            finalPrefix = sprintf('Final%s', typeName);
        
            for b = 1:length(batches)
                batch = batches{b};
                success = false;
        
                try
                    accumulator = obj.executeBatch(fragNames, batch);
                    success = true;
                catch ME
                    if strcmp(ME.identifier, 'MATLAB:nomem') || ...
                       contains(ME.message, 'memory', 'IgnoreCase', true)
                        % OOM during planned batch — split in half and retry
                        fprintf('Warning: Batch %d OOM. Splitting and retrying...\n', b);
                        clear accumulator;
                        subBatches = obj.splitBatch(batch, sizeMap, budget);
                        for sb = 1:length(subBatches)
                            try
                                accumulator = obj.executeBatch(fragNames, subBatches{sb});
                                outputCount = outputCount + 1;
                                varName = sprintf('%s_%03d', finalPrefix, outputCount);
                                obj.MatFileObj.(varName) = accumulator;
                                clear accumulator;
                            catch ME2
                                % Individual paths in this sub-batch are oversized
                                fprintf('Warning: Sub-batch %d failed. Marking paths as oversized.\n', sb);
                                clear accumulator;
                                oversizedPaths = [oversizedPaths, subBatches{sb}]; %#ok<AGROW>
                            end
                        end
                        continue; % Already saved sub-batches, skip normal save
                    else
                        rethrow(ME);
                    end
                end
        
                if success
                    outputCount = outputCount + 1;
                    varName = sprintf('%s_%03d', finalPrefix, outputCount);
                    obj.MatFileObj.(varName) = accumulator;
                    clear accumulator;
                end
            end

            fprintf('Consolidation complete: %s -> %d Final fragment(s), %d oversized path(s).\n', ...
                typeName, outputCount, length(oversizedPaths));
        end

        function cleanupMatFile(obj, oversizedResults)
            % CLEANUPMATFILE: Rebuild the MAT file to remove obsolete numbered
            % fragments (Params_NNN, Results_NNN). For oversized Results paths,
            % the original fragments are pruned to only those paths and renamed
            % to OversizedResults_NNN. All other variables are copied as-is.
            %
            % This should be called once after both Params and Results are consolidated.
        
            if nargin < 2
                oversizedResults = {};
            end
        
            filePath = obj.MatFilePath;
            allVars = who(obj.MatFileObj);
        
            % Identify obsolete fragment variables
            paramFrags = obj.numberedFragments(allVars,'Params');
            resultFrags = obj.numberedFragments(allVars,'Results');
            fragVars = [paramFrags(:); resultFrags(:)];
        
            if isempty(fragVars)
                return; % Nothing to clean up
            end
        
            keepVars = setdiff(allVars, fragVars);
        
            fprintf('Rebuilding MAT file: removing %d obsolete fragments...\n', length(fragVars));
        
            % Build new file
            tempPath = [filePath, '.tmp'];
            newFile = matfile(tempPath, 'Writable', true);
        
            % Copy all non-fragment variables as-is
            for i = 1:length(keepVars)
                newFile.(keepVars{i}) = obj.MatFileObj.(keepVars{i});
            end
        
            % Handle oversized Results paths: prune original Results_NNN fragments
            % to only contain oversized node data, rename to OversizedResults_NNN
            if ~isempty(oversizedResults)
                oversizePath = fullfile(fileparts(filePath), 'OversizedData.mat');
                oversizeFile = matfile(oversizePath, 'Writable', true);
                for k = 1:length(resultFrags)
                    frag = obj.MatFileObj.(resultFrags{k});
                    pruned = obj.pruneToPathSet(frag, oversizedResults);
                    if ~isempty(fieldnames(pruned))
                        newName = strrep(resultFrags{k}, 'Results', 'OversizedResults');
                        oversizeFile.(newName) = pruned;
                    end
                    clear frag pruned;
                end
            end
        
            % Replace old file with rebuilt one
            obj.MatFileObj = []; % Release file handle
            delete(filePath);
            movefile(tempPath, filePath);
            obj.MatFileObj = matfile(filePath, 'Writable', true);
        
            fprintf('MAT file rebuild complete.\n');
        end
        
        function saveJson(obj)
            % SAVEJSON: Save a JSON copy of the MAT file
        
            tempData = load(obj.MatFileObj.Properties.Source);

            jsonStr = jsonencode(tempData, 'PrettyPrint', true);

            jsonPath = fullfile(obj.FolderPath, 'MeasurementData.json');
            fid = fopen(jsonPath, 'w', 'n', 'utf-8');
            fprintf(fid, '%s', jsonStr);
            fclose(fid);
        end
        
        function [skeleton, sizeMap] = scanFragments(obj, fragNames)
            % SCANFRAGMENTS: Load each fragment, accumulate the tree skeleton
            % and per-node byte sizes across ALL fragments.
            %
            % skeleton: nested struct of empty arrays representing the full tree
            % sizeMap:  containers.Map from path string -> total bytes across fragments
        
            skeleton = struct();
            sizeMap = containers.Map('KeyType', 'char', 'ValueType', 'double');
        
            for k = 1:length(fragNames)
                frag = obj.MatFileObj.(fragNames{k});
                [skeleton, sizeMap] = Utils.DataLogger.scanNode(frag, skeleton, sizeMap, {});
                clear frag;
            end
        end
        
        
        function budget = detectMemoryBudget(~)
            % DETECTMEMORYBUDGET: Estimate available memory for consolidation.
            % Uses platform-specific detection with a conservative safety margin.
            % Falls back to a default suitable for 16GB machines.
        
            availableBytes = [];
        
            if ispc
                % Windows: use MATLAB's memory() function
                try
                    memInfo = memory;
                    availableBytes = memInfo.MaxPossibleArrayBytes;
                catch
                end
            elseif ismac
                % macOS: query physical memory via sysctl
                try
                    [status, result] = system('sysctl -n hw.memsize');
                    if status == 0
                        totalPhysical = str2double(strtrim(result));
                        % Assume ~50% is available for MATLAB data operations
                        availableBytes = totalPhysical * 0.5;
                    end
                catch
                end
            else
                % Linux: read from /proc/meminfo
                try
                    [status, result] = system('grep MemAvailable /proc/meminfo');
                    if status == 0
                        tokens = regexp(result, '(\d+)', 'tokens', 'once');
                        if ~isempty(tokens)
                            availableBytes = str2double(tokens{1}) * 1024; % kB -> bytes
                        end
                    end
                catch
                end
            end
        
            if isempty(availableBytes) || isnan(availableBytes)
                % Default for 16GB machine: ~6GB working budget
                availableBytes = 6e9;
            end
        
            % Apply safety factor — keep 40% headroom for MATLAB overhead,
            % the loaded fragment, and temporary variables during concatenation
            budget = availableBytes * 0.6;
        
            fprintf('Memory budget for consolidation: %.1f GB\n', budget / 1e9);
        end
        
        
        function [batches, oversizedPaths] = planBatches(~, allPaths, sizeMap, budget)
            % PLANBATCHES: Partition DFS-ordered paths into batches that fit
            % within the memory budget based on estimated merged sizes.
            %
            % Outputs:
            %   batches       - cell array of cell arrays, each containing path
            %                   arrays that form one batch
            %   oversizedPaths - cell array of paths where a single node exceeds budget
        
            batches = {};
            oversizedPaths = {};
            currentBatch = {};
            currentSize = 0;
        
            for i = 1:length(allPaths)
                path = allPaths{i};
        
                pathKey = Utils.DataLogger.pathToKey(path);
                if sizeMap.isKey(pathKey)
                    nodeSize = sizeMap(pathKey);
                else
                    nodeSize = 0; % Empty node, negligible
                end
        
                if nodeSize > budget
                    % Single node exceeds budget — mark as oversized
                    oversizedPaths{end+1} = path; %#ok<AGROW>
                    continue;
                end
        
                if currentSize + nodeSize > budget && ~isempty(currentBatch)
                    % Current batch is full, start a new one
                    batches{end+1} = currentBatch; %#ok<AGROW>
                    currentBatch = {};
                    currentSize = 0;
                end
        
                currentBatch{end+1} = path; %#ok<AGROW>
                currentSize = currentSize + nodeSize;
            end
        
            % Don't forget the last batch
            if ~isempty(currentBatch)
                batches{end+1} = currentBatch;
            end
        end
        
        
        function allPaths = dfsPaths(~, skeleton)
            % DFSPATHS: Generate a DFS-ordered list of node paths from the skeleton.
            % At each node, 'self' (the current node) is visited first,
            % then children are visited recursively in sorted order.
            %
            % Returns a cell array where each row is a path (cell array of strings).
        
            allPaths = {};
            allPaths = Utils.DataLogger.dfsRecurse(skeleton, {}, allPaths);
        
            % Convert to uniform cell array (pad shorter paths for cell array compat)
            % Keep as cell-of-cells for flexibility
        end
        
        
        function accumulator = executeBatch(obj, fragNames, batch)
            % EXECUTEBATCH: Merge the specified batch of node paths across all fragments.
            % Loads one fragment at a time, extracts only the paths in the batch,
            % and incrementally merges into the accumulator.
        
            accumulator = struct();
        
            for k = 1:length(fragNames)
                frag = obj.MatFileObj.(fragNames{k});
        
                for p = 1:length(batch)
                    path = batch{p};
        
                    % Extract self data at this path from the fragment
                    nodeSelf = Utils.DataLogger.extractNodeSelf(frag, path);
        
                    if isempty(nodeSelf)
                        continue; % This fragment has no data at this path
                    end
        
                    % Insert into accumulator at the correct path
                    accumulator = Utils.DataLogger.insertSelfAtPath(accumulator, path, nodeSelf);
                end
        
                clear frag;
            end
        end
        
        
        function subBatches = splitBatch(~, batch, sizeMap, budget)
            % SPLITBATCH: Split a failed batch into smaller sub-batches
            % using size estimates. Called when a planned batch unexpectedly OOMs.
        
            subBatches = {};
            currentSub = {};
            currentSize = 0;
        
            % Use half the budget to be more conservative after a failure
            safeBudget = budget * 0.5;
        
            for p = 1:length(batch)
                path = batch{p};
                pathKey = Utils.DataLogger.pathToKey(path);
                if sizeMap.isKey(pathKey)
                    nodeSize = sizeMap(pathKey);
                else
                    nodeSize = 0;
                end
        
                if currentSize + nodeSize > safeBudget && ~isempty(currentSub)
                    subBatches{end+1} = currentSub; %#ok<AGROW>
                    currentSub = {};
                    currentSize = 0;
                end
        
                currentSub{end+1} = path; %#ok<AGROW>
                currentSize = currentSize + nodeSize;
            end
        
            if ~isempty(currentSub)
                subBatches{end+1} = currentSub;
            end
        end
        
        
        function pruned = pruneToPathSet(~, fragStruct, pathSet)
            % PRUNETOPATHSET: Prune a fragment struct to only contain the given paths.
            % Each path is preserved from root with intermediate nodes having empty self.
        
            pruned = struct();
        
            for p = 1:length(pathSet)
                path = pathSet{p};
        
                % Check if this fragment has data at this path
                nodeSelf = Utils.DataLogger.extractNodeSelf(fragStruct, path);
                if isempty(nodeSelf)
                    continue;
                end
        
                % Insert into pruned tree, preserving root-to-node structure
                pruned = Utils.DataLogger.insertSelfAtPath(pruned, path, nodeSelf);
            end
        end

        function delete(obj)
            % DESTRUCTOR: Last line of defense.
            % Triggered on crash, Ctrl+C, or when variable goes out of scope.
            try
                if ~obj.IsFinalized
                    fprintf('Warning: Object deleted without explicit finalize. Attempting emergency save...\n');
                    obj.finalize();
                end
            catch ME
                % Fail silently in destructor to avoid cascading errors
                fprintf('Critical: Failure during DataLogger destruction: %s\n', ME.message);
            end
        end
    end

    methods (Access = private)
        function names=numberedFragments(~,allNames,typeName)
            pattern = sprintf('^%s_(\\d{3,})$',typeName);
            indices = regexp(allNames,pattern,'tokens','once');
            matching = ~cellfun('isempty',indices);
            numbers = cellfun(@(tokens)str2double(tokens{1}),indices(matching));
            [~,order] = sort(numbers);
            names = allNames(matching);
            names = names(order);
        end

        function syncInternal(obj, typeName, isFinal)
            % Only takes 'Params' or 'Results'. Automatically finds the tracker.
            tracker = obj.(typeName); 

            % Use the appropriate data extraction method
            % If finalizing, we take every node and clear the tracker later
            % If syncing, we only take 1:end-1 nodes
            [flushedData, incompleteData] = tracker.flushFinished(isFinal);

            if obj.SaveDataEnabled
                obj.DiskCounts.(typeName) = obj.DiskCounts.(typeName) + 1;
                if obj.Mode == "experiment"
                    structName = sprintf('%s_%03d', typeName, ...
                        obj.DiskCounts.(typeName));
                else
                    if typeName == "Params"
                        structName = 'Specs';
                    else
                        structName = typeName;
                    end
                end
                obj.MatFileObj.(structName) = flushedData;
                if ~isempty(fieldnames(incompleteData))
                    incompleteDataName = sprintf('incomplete%s_%03d', ...
                        typeName, obj.DiskCounts.(typeName));
                    obj.MatFileObj.(incompleteDataName) = incompleteData;
                end
            end
        end
    end

    methods (Static)

        function removeStagedFiles(stage)
            if isfile(stage), delete(stage); end
            if isfile([stage '.oversized']), delete([stage '.oversized']); end
        end
        % =====================================================================
        % Standalone helper functions (outside the class, or as static/private)
        % =====================================================================
        
        function [skeleton, sizeMap] = scanNode(node, skeleton, sizeMap, currentPath)
            % SCANNODE: Recursively scan a fragment node to build skeleton and size map.
        
            if ~isstruct(node)
                return;
            end
        
            if sizeMap ~= 0
                % Measure self size at this node
                pathKey = Utils.DataLogger.pathToKey(currentPath);
                if isfield(node, 'self') && ~isempty(node.self)
                    selfData = node.self;
                    info = whos('selfData');
                    byteSize = info.bytes;
                    clear selfData;
            
                    if sizeMap.isKey(pathKey)
                        sizeMap(pathKey) = sizeMap(pathKey) + byteSize;
                    else
                        sizeMap(pathKey) = byteSize;
                    end
                else
                    if ~sizeMap.isKey(pathKey)
                        sizeMap(pathKey) = 0;
                    end
                end
            end
        
            % Build skeleton and recurse into children
            fn = fieldnames(node);
            for i = 1:length(fn)
                f = fn{i};
                if strcmp(f, 'self')
                    continue;
                end
        
                % Add to skeleton
                if ~isfield(skeleton, f)
                    skeleton.(f) = struct();
                end
        
                childPath = [currentPath, {f}];
                [skeleton.(f), sizeMap] = Utils.DataLogger.scanNode(node.(f), skeleton.(f), sizeMap, childPath);
            end
        end
        
        
        function allPaths = dfsRecurse(skeleton, currentPath, allPaths)
            % DFSRECURSE: Depth-first traversal. Visit current node (self) first,
            % then recurse into children in sorted order.
        
            % Visit current node (represents 'self' at this path)
            allPaths{end+1} = currentPath;
        
            % Recurse into children
            if isstruct(skeleton) && ~isempty(fieldnames(skeleton))
                children = sort(fieldnames(skeleton));
                for i = 1:length(children)
                    childPath = [currentPath, children(i)];
                    allPaths = Utils.DataLogger.dfsRecurse(skeleton.(children{i}), childPath, allPaths);
                end
            end
        end
        
        
        function nodeSelf = extractNodeSelf(fragStruct, path)
            % EXTRACTNODESELF: Navigate the struct tree along path and return .self
            % Returns [] if the path doesn't exist or self is empty.
        
            current = fragStruct;
            for i = 1:length(path)
                if isstruct(current) && isfield(current, path{i})
                    current = current.(path{i});
                else
                    nodeSelf = [];
                    return;
                end
            end
        
            if isstruct(current) && isfield(current, 'self') && ~isempty(current.self)
                nodeSelf = current.self;
            else
                nodeSelf = [];
            end
        end
        
        
        function s = insertSelfAtPath(s, path, selfData)
            % INSERTSELFATTPATH: Insert selfData at the given path in struct s.
            % Creates intermediate nodes as needed. Unions snapshot fields before
            % concatenation, preserving successful and failed runs across fragments.
            %
            % e.g., insertSelfAtPath(s, {'ModeA','Sub1'}, data) sets
            %       s.ModeA.Sub1.self = [existing, data]
        
            if isempty(path)
                % Insert at root level
                if isfield(s, 'self') && ~isempty(s.self)
                    s.self = Utils.DataTracker.concatRecords({s.self,selfData});
                else
                    s.self = selfData;
                end
                return;
            end
        
            % Ensure intermediate nodes exist
            if ~isfield(s, path{1})
                s.(path{1}) = struct();
            end
        
            % Recurse
            s.(path{1}) = Utils.DataLogger.insertSelfAtPath(s.(path{1}), path(2:end), selfData);
        end
        
        
        function key = pathToKey(path)
            % PATHTOKEY: Convert a cell array path to a string key for the sizeMap.
            % e.g., {'ModeA', 'Sub1'} -> 'ModeA.Sub1'
            %       {} -> '<root>'
        
            if isempty(path)
                key = '<root>';
            else
                key = strjoin(path, '.');
            end
        end

        function tree = buildSkeletonFromH5(h5Node)
            tree = struct();
            
            if isfield(h5Node, 'Groups') && ~isempty(h5Node.Groups)
                for i = 1:length(h5Node.Groups)
                    strs = strsplit(h5Node.Groups(i).Name, '/');
                    fieldName = strs{end};
                    tree.(fieldName) = Utils.DataLogger.buildSkeletonFromH5(h5Node.Groups(i));
                end
            end
            
            if isfield(h5Node, 'Datasets') && ~isempty(h5Node.Datasets)
                for i = 1:length(h5Node.Datasets)
                    ds = h5Node.Datasets(i);
                    fieldName = ds.Name;
                    
                    sz = fliplr(ds.Dataspace.Size);
                    
                    if isempty(sz)
                        szStr = '0x0';
                    elseif isscalar(sz)
                        szStr = sprintf('%dx1', sz); 
                    else
                        szStr = strjoin(string(sz), 'x');
                    end
                    
                    typeStr = ds.Datatype.Class;
                    
                    tree.(fieldName) = sprintf('[%s %s]', szStr, typeStr); 
                end
            end
        end
    end
end
