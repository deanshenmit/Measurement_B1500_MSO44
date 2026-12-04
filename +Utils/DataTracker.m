classdef DataTracker < dynamicprops
    % DATATRACKER: Manages history for multiple modes using a recursive tree.
    %{
    ROLE IN THE PROJECT
      The "shared pointer" data tree behind every Params, Specs, and
      Logger.Results in the project. Each TestMode/AnlMode reads/writes a
      sub-node of this tree based on its `pathArray` (the breadcrumb of mode
      nesting). Built on `dynamicprops` so children appear as ordinary
      properties (e.g. tracker.PulseTrainSUSD.self) yet can be created at
      runtime for arbitrary nesting depth.

    TREE SHAPE
      Every node has exactly one "self" property and zero or more dynamic
      sub-nodes (each itself a DataTracker):

        node.self = { ConfigMgr_run1, ConfigMgr_run2, ... }   % cell array
        node.<ChildModeName> = DataTracker (recursive)

      `self` is chronological: index 1 is the oldest run, end is the newest.

    PHYSICAL MEANING
      - Params/Specs tree:  `self{k}` is the parameter snapshot pushed at
        run k. Top-level node holds globals; child nodes hold each mode's
        local parameters at the time of its k-th run.
      - Results tree:       `self{k}` is the measurement output of run k
        (currents, voltages, traces, fitted features). Top-level rarely
        carries data; concrete mode nodes carry the bulk.

    WHEN TO USE EACH METHOD
      pushNewRun(path)      - Append a fresh empty ConfigManager to .self at
                              path; returns it so caller can fill it in.
      pushNewCopy(src,path) - Like pushNewRun, but pre-populated by
                              copyFrom(src.getLatestSnapshot(path)). Used to
                              carry parameters forward unchanged.
      getLatest(path)       - Latest ConfigManager at path; auto-creates one
                              if .self is empty (so callers can write fields
                              without checking emptiness).
      getLatestSnapshot(p)  - Latest cumulative state at path AND all
                              descendants, returned as a plain struct
                              (used for parameter inheritance).
      resolveNode(path)     - Returns the DataTracker at path, creating
                              missing nodes on the way. Path is a cell of
                              valid MATLAB var names; '/'/'.'/spaces are
                              illegal and will throw.
      merge(input)          - 1-to-1 length-matching union; existing self
                              entries are backfilled with new fields.
      combine(input)        - Append-only union; never overwrites, just
                              extends history.
      toStruct()            - Tree → plain struct (self is a struct array).
      concatRecords(cells)  - Static schema-union concatenation used also by
                              DataLogger when merging separately saved fragments.
      flushFinished(flushAll)
                            - Used ONLY by DataLogger. Extracts safely-
                              completed runs (all but the most recent if
                              flushAll=false; everything if true) and
                              CLEARS them from RAM. Returns
                              [treeStruct, incompleteData].

    THE `flushFinished` CONTRACT (CRITICAL FOR MEMORY)
      Long experiments accumulate millions of measurements. After each
      "synchronization", DataLogger calls flushFinished(false) which yanks
      every node EXCEPT the last (it might still be mid-write). On finalize
      it calls flushFinished(true) to flush the final run too. If conversion
      fails, the failing nodes go to `incompleteData` (raw cell of
      ConfigManagers, not structified) so users can still inspect them
      post-mortem. Successful snapshots with different fields are padded with
      empty values before concatenation; this preserves failure diagnostics in
      the regular struct history without mutating live ConfigManagers.

    NESTING EXAMPLE
      Logger.Results tree after a run of TestTemplate:
        Logger.Results
        ├── self        (empty — root rarely has runs)
        ├── TestTemplate
        │   ├── self    {run1_results, run2_results, ...}
        │   ├── PulseTrainSUSD
        │   │   └── self {sub_run1, sub_run2, ...}
        │   └── IVSweep
        │       └── self {iv_run1, ...}

    PITFALLS
      - Path elements MUST be valid MATLAB variable names (resolveNode
        throws otherwise) — node names cannot start with a digit, contain
        hyphens, dots, or spaces.
      - `self` is the only reserved name; never use it as a sub-mode name.
      - merge() requires equal length self arrays — use combine() if you
        want to concatenate histories of different lengths.
    %}

    properties
        % - 'self' is a cell array storing ConfigManagers for this specific node.
        self = {}; % Explicitly holds the runs for the current level
        % - Dynamic properties store child DataTrackers for sub-experiments.
    end
    
    methods
        function obj = DataTracker(inputStruct)
            % CONSTRUCTOR: Accepts a structured input where each field represents a mode.
            % Each field's value must be a struct (1x1 or array) or ConfigManager.
            if nargin > 0 && isstruct(inputStruct)
                obj.combine(inputStruct);
            end
        end
        
        function merge(obj, inputData)
            % MERGE: Recursively merges structured inputs.
            % inputStruct format: S.ModeName = struct_or_cell;
            
            % 1. Data Transformation: Accept both DataTracker and Struct
            if isa(inputData, 'Utils.DataTracker')
                % Extract namespaces as properties
                inputStruct = inputData.toStruct();
            elseif isstruct(inputData)
                inputStruct = inputData;
            else
                error('DataTracker:InvalidInput', ...
                    'Combine input must be a struct or DataTracker.');
            end

            fn = fieldnames(inputStruct);
            for i = 1:length(fn)
                propName = fn{i};
                val = inputStruct.(propName);
                if strcmp(propName, 'self')
                    % Handle 'self' merging
                    if isempty(obj.self)
                        if isstruct(val)
                            for j = 1:length(val)
                                obj.self{end+1} = Utils.ConfigManager(val(j)); 
                            end
                        elseif iscell(val)
                            if ~all(cellfun(@(x) isa(x, 'Utils.ConfigManager'), val))
                                error('DataTracker:InvalidInput', ...
                                    ['When merging a cell array into "self",' ...
                                    ' every element MUST be an instance of Utils.ConfigManager.']);
                            else
                                % Now it's already a cell of ConfigManagers
                                obj.self = cell(1, length(val));
                                for j = 1:length(val)
                                    newSnapshot = Utils.ConfigManager();
                                    newSnapshot.copyFrom(val{j});
                                    obj.self{j} = newSnapshot;
                                end
                            end
                        else
                            error('DataTracker:InvalidInput', ['Field “self" ' ...
                                'must be a struct or cell.']);
                        end
                    else
                        % Strict length-check merge for existing nodes
                        len_existing = length(obj.self);
                        len_incoming = length(val);
                        if len_existing ~= len_incoming
                            error('DataTracker:DimMismatch', ...
                                'Merge failed. Dim mismatch.');
                        end
                        % Perform 1-to-1 ConfigManager merging.
                        for j = 1:len_existing
                            if isstruct(val)
                                Utils.ConfigManager.merge(obj.self{j}, val(j));
                            else
                                Utils.ConfigManager.merge(obj.self{j}, val{j});
                            end
                        end
                    end
                else
                    % Handle recursive sub-modes
                    if ~isprop(obj, propName)
                        addprop(obj, propName);
                        obj.(propName) = Utils.DataTracker();
                    end
                    obj.(propName).merge(val);
                end
            end
        end

        function combine(obj, inputData)
            % COMBINE: Purely recursively appends data to the end of history without merging.
            % Useful for aggregating Results.
            
            % 1. Data Transformation: Accept both DataTracker and Struct
            if isa(inputData, 'Utils.DataTracker')
                % Extract namespaces as properties
                incomingStruct = inputData.toStruct();
            elseif isstruct(inputData)
                incomingStruct = inputData;
            else
                error('DataTracker:InvalidInput', 'Combine input must be a struct or DataTracker.');
            end
            
            % 2. Execution: Append to history
            fn = fieldnames(incomingStruct);
            for i = 1:length(fn)
                propName = fn{i};
                val = incomingStruct.(propName);
                
                if strcmp(propName, 'self')
                    if isstruct(val)
                        for j = 1:length(val) 
                            obj.self{end+1} = Utils.ConfigManager(val(j)); 
                        end
                    elseif iscell(val)
                        if ~all(cellfun(@(x) isa(x, 'Utils.ConfigManager'), val))
                            error('DataTracker:InvalidInput', ...
                                ['When merging a cell array into "self",' ...
                                ' every element MUST be an instance of Utils.ConfigManager.']);
                        end
                        for j = 1:length(val)
                            newSnapshot = Utils.ConfigManager();
                            newSnapshot.copyFrom(val{j});
                            obj.self{end+1} = newSnapshot; 
                        end
                    else
                        error('DataTracker:InvalidInput', ['Field "self" ' ...
                            'must be a struct or cell.']);
                    end
                else
                    if ~isprop(obj, propName)
                        addprop(obj, propName);
                        obj.(propName) = Utils.DataTracker();
                    end
                    obj.(propName).combine(val);
                end
            end
        end
        
        function s = toStruct(obj)
            % TOSTRUCT: Exports the entire tracker as a standard MATLAB struct.
            % History is exported as a struct array instead of a cell array.
            s = struct();
            
            % 1. Process 'self'
            if isempty(obj.self)
                s.self = struct([]);
            else
                tempArray = cellfun(@(x) x.toStruct(), obj.self, ...
                    'UniformOutput', false);
                s.self = Utils.DataTracker.concatRecords(tempArray);
            end

            % 2. Process child nodes
            modes = obj.subProperties();
            for i = 1:length(modes)
                m = modes{i};
                s.(m) = obj.(m).toStruct();
            end
         
        end
        
        function latest = getLatest(obj, pathArray)
            % GETLATEST: Navigates the tree using pathArray and returns the latest ConfigManager
            if nargin < 2
                pathArray = {};
            end
            node = obj.resolveNode(pathArray);
            if isempty(node.self)
                latest = obj.pushNewRun(pathArray); 
            else
                latest = node.self{end};
            end
        end
        
        function latest = pushNewRun(obj, pathArray)
            % PUSHNEWRUN: Navigates/Creates the tree path and appends a new run to 'self'
            if nargin < 2
                pathArray = {};
            end
            node = obj.resolveNode(pathArray);
            latest = Utils.ConfigManager();
            node.self{end+1} = latest;
        end

        function latest = pushNewCopy(obj, inputData, pathArray)
            if nargin < 3
                pathArray = {};
            end
            latest = obj.pushNewRun(pathArray);
            sourceObj = inputData.getLatestSnapshot(pathArray);
            latest.copyFrom(sourceObj);
        end

        function [treeStruct, incompleteData] = flushFinished(obj, flushAll)
            % FLUSHFINISHED: Recursively extracts historical data and clears memory.
            % Returns a HIERARCHICAL struct (e.g., S.MediumA.SmallC.self) to maintain 
            % the exact tree structure of the DataTracker, while safely freeing up RAM.
            %
            % Outputs:
            % - treeStruct tries bulk cellfun/concatenation for maximum speed.
            % - incompleteData strictly stores raw objects (no struct conversion) 
            %   if failures occur, prioritizing performance over exhaustive salvage.
        
            if nargin < 2; flushAll = false; end
            treeStruct = struct();
            incompleteData = struct();
            
            nTotal = length(obj.self);
            nSafe = max(0, nTotal - 1);
            
            if nTotal > 0
                isExtracted = false;
                
                % ATTEMPT 1: If flushAll=true, we get ONE extra shot at processing everything.
                if flushAll
                    try
                        tempCell = cellfun(@(x) x.toStruct(), obj.self(1:nTotal), 'UniformOutput', false);
                        treeStruct.self = Utils.DataTracker.concatRecords(tempCell);
                        
                        % Success: clear memory and skip Attempt 2 & Fallback
                        obj.self(1:nTotal) = []; 
                        isExtracted = true;
                    catch ME
                        fprintf('DataTracker Warning: flushAll failed.\n');
                    end
                end
                
                % ATTEMPT 2: Standard length-1 extraction. 
                % Runs if flushAll=false, OR if Attempt 1 failed.
                if ~isExtracted && nSafe > 0
                    try
                        tempCell = cellfun(@(x) x.toStruct(), obj.self(1:nSafe), 'UniformOutput', false);
                        treeStruct.self = Utils.DataTracker.concatRecords(tempCell);
                        
                        % If we are here because Attempt 1 failed during a flushAll,
                        % the last element is the culprit. Dump it to incompleteData.
                        if flushAll
                            incompleteData.self = obj.self(nTotal);
                            obj.self(1:nTotal) = []; % Clear ALL from memory
                        else
                            obj.self(1:nSafe) = [];  % Clear SAFE nodes from memory
                        end
                        isExtracted = true;
                    catch ME
                        fprintf('DataTracker Warning: Safe extraction failed. Dumping to incompleteData.\n');
                    end
                end
                
                % ATTEMPT 3 (FALLBACK): If structification completely failed, dump raw data.
                if ~isExtracted
                    if flushAll
                        % Dump everything requested
                        incompleteData.self = obj.self(1:nTotal);
                        obj.self(1:nTotal) = [];
                    elseif nSafe > 0
                        % Dump only the safe requested
                        incompleteData.self = obj.self(1:nSafe);
                        obj.self(1:nSafe) = [];
                    end
                end
            end
            
            % 3. Recursively flush all child DataTracker nodes
            modes = obj.subProperties();
            
            for i = 1:length(modes)
                m = modes{i};
                
                % Recursively call flushFinished on the child node
                [childTreeStruct, childIncompleteData] = obj.(m).flushFinished(flushAll);
                
                % Attach complete struct data
                if ~isempty(fieldnames(childTreeStruct))
                    treeStruct.(m) = childTreeStruct;
                end
                
                % Attach incomplete raw data
                if ~isempty(fieldnames(childIncompleteData))
                    incompleteData.(m) = childIncompleteData;
                end
            end
        end

        function snap = getLatestSnapshot(obj, pathArray)
            % GETLATESTSNAPSHOT: Recursively extracts the latest parameter 
            % state from this node and all its children. 
            % Returns a pure, flat-to-nested standard MATLAB struct.
            
            snap = struct();

            if nargin < 2
                node = obj;
            else
                node = obj.resolveNode(pathArray);
            end
            
            % 1. Extract the latest ConfigManager from 'self' (if it exists)
            if ~isempty(node.self)
                latestConfig = node.self{end};
                snap = latestConfig.toStruct();
            end
            
            % 2. Recursively extract snapshots from all child nodes
            modes = node.subProperties();
            for i = 1:length(modes)
                m = modes{i};
                childSnap = node.(m).getLatestSnapshot();
                
                % Only attach the child if it actually contains data
                if ~isempty(fieldnames(childSnap))
                    snap.(m) = childSnap;
                end
            end
        end

        function node = resolveNode(obj, pathArray)
            % RESOLVENODE Traverses the DataTracker tree based on the provided path.
            % It dynamically creates missing nodes along the path to ensure seamless 
            % data logging without manual initialization.
            %
            % Inputs:
            %   pathArray - A single string/char vector or a cell array of 
            %               strings/char vectors representing the hierarchical path 
            %               (e.g., 'global' or {'WaferA', 'Device1'}).
            % Outputs:
            %   node      - The target DataTracker object at the end of the path.
    
            % 1. Handle empty path: Return the current root/node itself
            if nargin < 2
                pathArray = {};
            end

            if isempty(pathArray)
                node = obj;
                return;
            end
            
            % 2. Normalize input to a cell array of character vectors
            if ischar(pathArray) || isstring(pathArray)
                pathArray = {char(pathArray)};
            elseif ~iscell(pathArray)
                error('DataTracker:InvalidPathType', ...
                    'The pathArray must be a string, a character vector, or a cell array of them.');
            end
            
            % 3. Traverse the tree and resolve/create nodes
            currentNode = obj;
            for i = 1:length(pathArray)
                nodeName = pathArray{i};
                
                % 3.1 Validate node name data type
                if isstring(nodeName)
                    nodeName = char(nodeName);
                elseif ~ischar(nodeName)
                    error('DataTracker:InvalidNodeNameType', ...
                        'Each node name in the pathArray MUST be a string or character vector. Found class: %s.', class(nodeName));
                end
                
                % 3.2 Validate MATLAB property name rules 
                % (Must start with a letter, contain only letters, numbers, and underscores)
                if ~isvarname(nodeName)
                    error('DataTracker:InvalidVariableName', ...
                        ['Node name "%s" is invalid for dynamic property creation. ', ...
                         'It must be a valid MATLAB variable name (e.g., cannot start with a number or contain spaces/hyphens).'], nodeName);
                end
                
                % 3.3 Dynamic instantiation if the node does not exist
                if ~isprop(currentNode, nodeName)
                    addprop(currentNode, nodeName);
                    currentNode.(nodeName) = Utils.DataTracker(); % Auto-mount a new branch
                end
                
                % 3.4 Move the pointer down the tree
                currentNode = currentNode.(nodeName);
            end
            
            % 4. Return the final resolved node
            node = currentNode;
        end
    end

    methods (Static)
        function records=concatRecords(cells)
            % Result fields can differ after a failed/partially completed child
            % run. Union only the schema; preserve all values and chronology.
            cells=cells(~cellfun(@isempty,cells));
            if isempty(cells), records=struct([]); return; end
            names={};
            for k=1:numel(cells), names=union(names,fieldnames(cells{k}),'stable'); end
            for k=1:numel(cells)
                missing=setdiff(names,fieldnames(cells{k}),'stable');
                for j=1:numel(missing), [cells{k}.(missing{j})]=deal([]); end
                cells{k}=reshape(cells{k},1,[]);
                if ~isempty(names), cells{k}=orderfields(cells{k},names); end
            end
            records=[cells{:}];
        end
    end

    methods (Access = private)
        function modes = subProperties(obj)
            modes = properties(obj);
            % Remove 'self' from the properties list so we don't treat 
            % the cell array as a child DataTracker object.
            modes(strcmp(modes, 'self')) = [];
        end     
    end
end