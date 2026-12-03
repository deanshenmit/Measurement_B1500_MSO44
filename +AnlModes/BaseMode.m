classdef BaseMode < handle
    % BASEMODE Abstract parent class for all analysis modes.
    %{
    ============================================================================
    DEVELOPER GUIDE / SOP — How to author a new AnlMode
    ============================================================================

    PURPOSE
      Counterpart to TestModes.BaseMode for offline analysis of previously-
      recorded experiment .mat files. Same parameter-tree / Logger / live-
      monitor scaffolding, but: no hardware handles, results are written
      to ProcessedData.mat instead of MeasurementData.mat, and the
      parameter tree is named "Specs" instead of "Params".

    --------------------------------------------------------------------------
    THE CONTRACT (you MUST implement)
    --------------------------------------------------------------------------
      Abstract methods:
        runAnl(obj)                        [protected]   the analysis loop
        defaults = default_param_list()    [static]      defaults dictionary

      One-line summary at the top:
        Same rule as TestModes — first comment line under classdef is the
        single-sentence physical/logical description parsed by
        Utils.ModeList.show()/.select(_, 'anl').

      Optional:
        plotResults(ax, dataStruct)        [static]      plotting

    --------------------------------------------------------------------------
    PROPERTIES YOU INHERIT
    --------------------------------------------------------------------------
      Specs       Utils.DataTracker — the analysis "parameter tree" (analog
                   to TestModes.BaseMode.Params; renamed because analyses
                   describe specs, not hardware params).
      Data        Either:
                   (a) a string path to a saved experiment folder; in that
                       case, ordinary analysis modes call AnlModes.LoadData
                       first to populate Data with the actual data struct.
                       PrepareMode subclasses consume the path themselves.
                   (b) the loaded data itself (struct / DataTracker).
      Results     Utils.ConfigManager — output of THIS analysis run.
      Logger      Utils.DataLogger | [] — analysis-mode logger writes
                   ProcessedData.mat instead of MeasurementData.mat.
      pathArray   cell of char — outer-mode breadcrumb (same semantics as
                   TestModes.BaseMode).
      FigStatus   Tri-state plot mode:
                     0 = no figure
                     1 = save as PNG (default)
                     2 = save as .fig (interactive figure)

    --------------------------------------------------------------------------
    HELPER METHODS YOU INHERIT
    --------------------------------------------------------------------------
      Same as TestModes.BaseMode minus hardware: getShortName,
      getFullPath, getLocalParamNode, getParam (returns from Specs),
      update_parameter, run, pushParamSnapshot, initParams,
      updateMonitor, saveMonitor, showMonitor.

    --------------------------------------------------------------------------
    LIFECYCLE: WHAT BaseMode.run() DOES FOR YOU
    --------------------------------------------------------------------------
      1. Resolves obj.getFullPath().
      2. If obj.Data is a string AND obj is NOT a PrepareMode, it
         instantiates AnlModes.LoadData first, runs it, and replaces
         obj.Data with the loader's output. PrepareMode subclasses
         (LoadData, ShowDataStructure) receive the raw path directly.
      3. If Logger is empty, allocates a throwaway ConfigManager, calls
         runAnl(), returns. (Useful for unit tests.)
      4. Otherwise pushes a fresh Results node onto Logger.Results at
         the full path, calls runAnl(), then pushParamSnapshot().

    --------------------------------------------------------------------------
    AUTHORING WORKFLOW
    --------------------------------------------------------------------------
    1. New file: +AnlModes/<MyAnalysis>.m. Pick a parent:
         < AnlModes.BaseMode       generic analysis (most common)
         < AnlModes.PrepareMode    only for data-loading helpers
                                    (LoadData, ShowDataStructure)
    2. One-line summary under classdef.
    3. Static default_param_list returning {.self / .global / .<sub>.self}
       just like TestModes (see TestModes.BaseMode payload for shape).
    4. Constructor:
         function obj = MyAnalysis(overrides, pathArray, logger, data)
             obj@AnlModes.BaseMode(overrides, pathArray, logger, data);
             obj.FigStatus = 1;   % 0=none, 1=PNG, 2=.fig
             [P, G] = obj.getParam();
             P.softAdd(...); P.set(...);
       Argument order is (overrides, pathArray, logger, data) — DIFFERENT
       from TestMode! No hardware handles.
    5. Protected runAnl(obj):
         data = obj.Data;       % already loaded if you inherit PrepareMode
         [P, G] = obj.getParam();
         % do the analysis...
         obj.Results.set(name=value, ...);
         obj.updateMonitor();
       Call obj.saveData() (forwards to Logger.sync()) inside long loops
       just like TestMode runExp.
    6. Static plotResults(ax, results) for live + offline plotting.

    --------------------------------------------------------------------------
    DASHBOARD OVERRIDE PLACEMENT
    --------------------------------------------------------------------------
      In main_anl.m, separate root/global parameters from selected-mode
      local parameters:

        anlOverrides.global.dataPath = {...};              % root/global
        anlOverrides.LoadData.self.saveData = true;        % local to LoadData

      Do NOT put mode-local fields in top-level `anlOverrides.self` when
      `anlOverrides.global` is also present. During initParams(), the
      global struct is intentionally remapped into the root `self` node,
      so top-level `self` may be overwritten before the selected mode's
      local node is merged.

    --------------------------------------------------------------------------
    CONVENTIONS / GOTCHAS
    --------------------------------------------------------------------------
      - obj.Specs replaces obj.Params; same DataTracker semantics.
      - obj.Data is either a path string OR the loaded data. PrepareMode
        subclasses handle path strings directly; ordinary AnlModes may
        receive a path string and let BaseMode run LoadData first.
      - On disk, Logger emits ProcessedData.mat with `Specs`, `Results`,
        any saveConfig vars. There is no fragmenting/consolidation
        cycle in analysis mode (the analysis is expected to fit in RAM).
      - FigStatus=2 saves interactive .fig files; useful when you want to
        zoom/pan published plots later.

    EXISTING SUBCLASSES
      LoadData            (PrepareMode)  load + merge selected paths
      ShowDataStructure   (PrepareMode)  dump the on-disk tree shape
    %}

    properties
        % [CONFIG] The final, merged parameter set.
        % Accessible by main.m for inspection or saving.
        Specs

        % [DATA] Experimental results buffer
        % Store fetched data here.
        Data

        % [Results] Analysis results
        Results

        % [DATALOGGER] Manager of data, parameters and plots
        % Store data long time here. Operate across modes and interact
        % with I/O. 
        Logger = [];

        % [UI] Monitor figure
        FigStatus = 0; % 0 for no fig, 1 for png, 2 for fig

        % [PATH] Hierarchical path for modes (e.g., {'AnlMode1', 'AnlMode2'})
        pathArray = {};
        
    end
    
    methods (Abstract, Access = protected)
        % Abstract method: Children must implement the actual measurement loop
        runAnl(obj);
    end

    methods (Abstract, Static)
        % Abstract method: Children must implement the actual measurement loop
        defaults = default_param_list();
    end
    
    methods
        function obj = BaseMode(overrides, pathArray, logger, data)
            % CONSTRUCTOR: Handles Configuration Phase.
            % The logic runs once when the object is created.

            if nargin < 4
                data = ''; 
            end
            if nargin < 3
                logger = [];  
            end
            if nargin < 2
                pathArray = {};
            end
            if nargin < 1
                overrides = struct();
            end

            % 1. Store logger and data
            obj.Logger = logger;
            obj.Data = data;

            % 2. Normalize pathArray to always be a cell array
            if ischar(pathArray) || isstring(pathArray)
                obj.pathArray = {char(pathArray)};
            else
                obj.pathArray = pathArray;
            end

            % 3. Define Defaults (The "Standard Recipe") Then Merge & Store
            % Calls the helper in BaseMode. 
            % 'obj.Specs' is now populated and ready for use and it points
            % to the same address as overrides.
            obj.initParams(overrides);
        end

        function name = getShortName(obj)
            fullName = class(obj);
            parts = strsplit(fullName, '.');
            name = parts{end};
        end

        function fullPath = getFullPath(obj)
            % Helper to combine the external path with the current mode name.
            % Returns a cell array of strings.
            modeName = obj.getShortName();
            if isempty(obj.pathArray)
                fullPath = {modeName};
            else
                fullPath = [obj.pathArray, {modeName}];
            end
        end

        function localParamNode = getLocalParamNode(obj)
            fullPath = obj.getFullPath();
            localParamNode = obj.Specs.resolveNode(fullPath);
        end

        function [localParam, globalParam] = getParam(obj, subPathArray)       
            if nargin < 2
                fullPath = getFullPath(obj);
            else
                if ischar(subPathArray) || isstring(subPathArray)
                    subPathArray = {char(subPathArray)};
                end
                fullPath = [getFullPath(obj), subPathArray];
            end

            localParam = obj.Specs.getLatest(fullPath);
            if nargout > 1
                globalParam = obj.Specs.getLatest();
            end
        end

        function update_parameter(obj, varargin)
            params = obj.getParam();
            params.set(varargin{:});
        end

        function run(obj)

            % 1. Resolve full hierarchical path
            fullPath = obj.getFullPath();

            % 2. Load data
            if (ischar(obj.Data) || isstring(obj.Data)) && ~isa(obj, 'AnlModes.PrepareMode')
                loader = AnlModes.LoadData(obj.Specs, fullPath, obj.Logger, obj.Data);
                loader.run();
                obj.Data = loader.Data;
            end
            
            % 3. Finish quickly if no saving
            if isempty(obj.Logger)
                obj.Results = Utils.ConfigManager();
                obj.runAnl();
                return;
            end
            
            % 4. Push a new run node for Results
            obj.Results = obj.Logger.Results.pushNewRun(fullPath);
            
            % 5. Execute the actual experiment
            obj.runAnl();
            
            % 6. Push current local Params to the Logger history
            obj.pushParamSnapshot();
           
        end

        function pushParamSnapshot(obj)
            if isempty(obj.Logger)
                return;
            end
            fullPath = obj.getFullPath();
            paramCopy = obj.Logger.Params.pushNewCopy(obj.Specs, fullPath);
 
            globalParams = obj.Specs.getLatest();
            if ~isempty(properties(globalParams))
                paramCopy.set('global', globalParams.toStruct());
            end
        end

        function initParams(obj, inputParams)
            % 1. Determine priority and initialize the DataTracker handle
            % Since 'inputParams' has higher priority, we use it to seed the Tracker.
            if isa(inputParams, 'Utils.DataTracker')
                obj.Specs = inputParams;
                % If it's a handle, we assume it's already configured or 
                % will be merged with defaults later.
            else
                % If it's a struct or empty, initialize a new Tracker.
                % The DataTracker constructor puts the input into the root.
                if isempty(inputParams)
                    inputParams = struct(); 
                end
                if isfield(inputParams, 'global')
                    % Creating a struct('self', ...) 
                    inputParams.self = inputParams.global;
                    inputParams = rmfield(inputParams, 'global');
                end
                obj.Specs = Utils.DataTracker(inputParams);
            end
            
            % 2. Get defaults from subclass static method
            defaults = obj.default_param_list();
            
            % 3. Replace 'self' in the defaults struct
            cName = obj.getShortName();
            if isfield(defaults, cName)
                fprintf(['Field "%s" should not exist in the structure yet.' ...
                    ' Please use "self" instead.\n'], cName);
            end

            % 4. Route 'global' from defaults to the Root node's 'self'
            % As per your design, global parameters reside in the root's self.
            if isfield(defaults, 'global')
                % Creating a struct('self', ...) ensures DataTracker.merge 
                % updates the data container of the target node.
                globalDefaults = struct('self', defaults.global);
                obj.Specs.merge(globalDefaults);
                defaults = rmfield(defaults, 'global');
            end
            
            % 5. Route the remaining defaults to the specific Mode node
            % The merge() will handle the 'self' field and any sub-mode fields.
            localNode = obj.getLocalParamNode();
            localNode.merge(defaults);
        end

        function updateMonitor(obj)
            % UPDATEMONITOR The "Big Plot Function".
            % Handles the infrastructure of live plotting so subclasses don't have to.
            
            if obj.FigStatus == 0 || isempty(obj.Logger)
                return
            end

            % 1. Get a clean mode name
            modeName = obj.getShortName();
            
            % 2. Ask Logger for a prepared Axes on the persistent figure
            ax = obj.Logger.preparePlot(modeName);

            % 3. Extract data as STRUCT to ensure future compatibility
            % This guarantees plotResults works the same for live and offline data.
            plotData = obj.Results.toStruct();
            
            % 4. [POLYMORPHISM] Call the Child's specific plotting logic.
            % We use the class name to dynamically find the static 'plotResults' method.
            % Syntax: +TestModes/SampleOsc.plotResults(ax, data)
            try
                plotFcn = str2func([class(obj), '.plotResults']);
                plotFcn(ax, plotData);
            catch ME
                warning('BaseMode:PlotFailed', 'Could not update plot: %s', ME.message);
            end
            
            % 4. Apply standard styling (Theme)
            % This ensures the live plot looks just as good as the final plot.
            figH = obj.Logger.FigHandles.(modeName);
            Utils.Visualization.applyTheme(figH);
            
            % 5. Force specific title to indicate Live Status
            % title(ax, sprintf('[LIVE MONITOR] %s (Data Points: %d)', ...
            %       class(obj), length(fieldnames(obj.Results))), 'Interpreter', 'none');
            
            % 6. Refresh the screen efficiently
            % 'limitrate' prevents MATLAB from freezing if the loop is too fast.
            drawnow limitrate;
        end

        function saveMonitor(obj)
            % FINALIZEANDSAVE Converts the live monitor into a publication-quality
            % image and saves it to disk.
            %
            % Input:
            %   fullPath: The full file path (e.g., 'C:/Data/.../Result.png')
            
            % 1. Re-draw the Full Data
            % Why? 
            % a. Ensures we strip "Live" titles.
            % b. Resets any Zoom/Pan the user did.
            % c. Ensures the final point is plotted (if the loop ended fast).
            
            if obj.FigStatus == 0 || isempty(obj.Logger)
                return
            end
            
            modeName = obj.getShortName();

            obj.Logger.savePlot(modeName, obj.FigStatus == 2);
            
            % 3. Cleanup (Optional)
            % If we created a temporary invisible figure, delete it.
            % If we reused the Monitor, maybe we want to keep it open for the user to see?
            % Let's decide to KEEP the Monitor open so the user can see the result.
            % if strcmp(get(figH, 'Visible'), 'off')
            %     close(figH);
            % end
        end

        function showMonitor(obj)
            if obj.FigStatus == 0 || isempty(obj.Logger)
                return; 
            end
            
            modeName = obj.getShortName();
            
            if isfield(obj.Logger.FigHandles, modeName) && isvalid(obj.Logger.FigHandles.(modeName))
                figure(obj.Logger.FigHandles.(modeName));
            end
        end
    end
end
