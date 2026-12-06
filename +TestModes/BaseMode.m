classdef BaseMode < handle
    % BASEMODE Abstract parent class for all test modes.
    %{
    ============================================================================
    DEVELOPER GUIDE / SOP — How to author a new TestMode
    ============================================================================

    PURPOSE
      BaseMode is the contract every TestMode satisfies. It hides all the
      bookkeeping (parameter trees, Logger plumbing, hierarchical paths,
      live monitor refresh, polymorphic plotting) so a subclass only has to
      describe (a) what its parameters look like and (b) what to do during
      a run. Read this entire payload before writing a new mode.

    --------------------------------------------------------------------------
    THE CONTRACT (you MUST implement)
    --------------------------------------------------------------------------
      Abstract methods:
        runExp(obj)                           [protected]   the experiment loop
        defaults = default_param_list()       [static]      defaults dictionary

      One-line summary at the top:
        Right under `classdef`, MUST sit a single comment line that names
        the mode and gives a one-sentence physical description. This line
        is parsed by Utils.ModeList.show() / .select(); the block-comment
        payload (this style of `%{ %}`) goes AFTER that line.

      Optional (most modes implement):
        plotResults(ax, dataStruct)           [static]      live monitor /
                                                            offline replot

    --------------------------------------------------------------------------
    PROPERTIES YOU INHERIT (do not redeclare)
    --------------------------------------------------------------------------
      Params      Utils.DataTracker — full parameter tree, shared by reference
                  with the parent mode (so changes propagate up). Use
                  obj.getParam() for clean access; never poke .self directly.
      Results     Utils.ConfigManager — scratch sheet for THIS run's output.
                  Auto-replaced each call to run(); flushed to
                  Logger.Results.<path>.self by the BaseMode plumbing.
      Logger      Utils.DataLogger | [] — disk + plot manager. Maybe empty
                  in standalone unit tests; ALWAYS check before using.
      pathArray   cell of char — breadcrumb of OUTER mode names. Combined
                  with this mode's short name to form the canonical
                  Params/Results path. Filled by ExpScript or the parent
                  mode's constructor; do not mutate.
      NoFig       bool — true to suppress live plotting (set in subclass
                  constructor for action-only modes).
      B1500       Drivers.B1500_Controller | [] — the SMU/SPGU mainframe.
      Scope       Drivers.MSO44_Controller | [] — the oscilloscope.

    --------------------------------------------------------------------------
    HELPER METHODS YOU INHERIT (call these, don't reinvent)
    --------------------------------------------------------------------------
      getShortName()              'IVSweep' (last part of class()).
      getFullPath()               cell array, e.g. {'TestTemplate','IVSweep'}.
      getLocalParamNode()         the DataTracker node at this mode's path.
      [P, G] = getParam([sub])    P = ConfigManager at this mode's node;
                                  G = ConfigManager at the root (globals).
                                  sub = char/cell to descend further (used
                                  for accessing a child mode's params).
      update_parameter(name=val)  Live-update P. Equivalent to P.set(...).
                                  Subclasses can override (ActionBaseMode
                                  uses this hook to push a new snapshot).
      saveData()                  Forwards to Logger.sync(). Call
                                  periodically inside long runExp loops
                                  to flush Params/Results to disk and
                                  free RAM.
      updateMonitor()             Calls preparePlot(), invokes the static
                                  plotResults(ax, Results.toStruct()),
                                  applies theme, drawnow limitrate.
      saveMonitor()               Saves the current figure as a numbered
                                  PNG via Logger.savePlot(modeName).
      showMonitor()               Bring the figure to the front.

    --------------------------------------------------------------------------
    LIFECYCLE: WHAT BaseMode.run() DOES FOR YOU
    --------------------------------------------------------------------------
      1. Resolves obj.getFullPath().
      2. Calls Logger.Results.pushNewRun(fullPath); the returned new
         ConfigManager is bound to obj.Results — your subclass writes into
         this one freely (set, softAdd, dynamic property assignment).
      3. Calls your runExp().
      4. Calls pushParamSnapshot(): copies the current Params at this
         mode's path AND root globals into Logger.Params.

      You MUST therefore call obj.run() (not obj.runExp() directly) — it
      is run() that wires up Logger persistence.

    --------------------------------------------------------------------------
    AUTHORING WORKFLOW — STEP BY STEP
    --------------------------------------------------------------------------
    1. CREATE THE FILE
       New file: +TestModes/<MyMode>.m. Pick a parent class:
         < TestModes.BaseMode          generic test (most common)
         < TestModes.ActionBaseMode    fast/repetitive, no per-run results
         < TestModes.PulseGenerator    you drive the SPGU directly
         < TestModes.PulseTrainALWG    you build B1500 ALWG patterns
         < TestModes.PulseTrainMixALWG you mix multiple ALWG patterns

    2. ONE-LINE SUMMARY
       The line directly under `classdef` must be a one-sentence physical
       description, e.g.:
         classdef IVSweep < TestModes.BaseMode
           % IVSweep  Current-voltage sweep on designated terminals.
       This is what Utils.ModeList.show() prints. Then add this style of
       %{ %} block-comment payload below it.

    3. STATIC default_param_list()
       Return a struct shaped like:
         defaults.self        = struct(name=value, ...)   % this mode's params
         defaults.global      = struct(name=value, ...)   % shared globals
         defaults.<ChildMode>.self = struct(...)          % nested mode locals
       Top-level field names other than 'self' / 'global' / valid child mode
       short names are passed verbatim into the DataTracker tree, so name
       them after the actual TestMode short names you will instantiate.

    4. CONSTRUCTOR
       function obj = MyMode(b15, scope, overrides, pathArray, logger)
           obj@TestModes.BaseMode(b15, scope, overrides, pathArray, logger);
           obj.NoFig = false;          % set true to skip live plot
           [P, G] = obj.getParam();    % P = local, G = global
           % derive new params from existing ones with softAdd (won't
           % overwrite user overrides) or set (overwrites):
           P.softAdd(t_total = P.t_pulse * P.n_pulses);
           % instantiate any nested TestModes you will run:
           obj.subMode = TestModes.PulseTrainSUSD(b15, scope, ...
               obj.Params, obj.getFullPath(), logger);
       Always pass obj.Params (NOT a fresh struct) and obj.getFullPath()
       to nested modes so they share the parameter tree and report under
       the correct path.

    4b. DASHBOARD OVERRIDE PLACEMENT
       In main_exp.m, the override struct mirrors default_param_list():

         testOverrides.self.gain = 10;                    % selected mode
         testOverrides.global.TIA_gain = 1e4;             % root/global
         testOverrides.PulseTrainDescV.self.V_rest = 0;   % child mode

       Nested child paths continue by mode short name:

         testOverrides.SampleRetention.SampleTransient.PulseTrainDescV.self = ...
             struct(desc_V_step = 0.02);

       Prefer Utils.ParamList.copyDefaultsFrom(globalCfg.selectedMode)
       instead of hand-authoring a deep override path.

    5. PROTECTED runExp(obj)
       The actual loop. Use [P, G] = obj.getParam() at the top.
       To accumulate output:
         obj.Results.set(name=value, ...)         % flat key/val
         obj.Results.<dynamicField> = data        % via dynamicprops
       Inside long loops:
         obj.saveData()       % flush Params/Results to disk; free RAM
         obj.updateMonitor()  % redraw the live plot
       For nested experiments:
         obj.update_parameter(...)            % update THIS mode's P
         obj.subMode.update_parameter(...)    % update child's P
         obj.subMode.run()                    % child writes into Logger
                                              % at <our path>/<child>

    6. STATIC plotResults(ax, results)
       results is a plain struct (Results.toStruct()) — same shape live
       and offline. Plot from results.<field>; consider
       Utils.Visualization.getSmartBounds for axis limits. Keep it pure:
       no logger access, no obj reference (it's static).

    --------------------------------------------------------------------------
    DATA TREE CONVENTIONS — WHAT GOES WHERE
    --------------------------------------------------------------------------
      obj.Params (DataTracker tree, by reference)
        root.self                   = global parameters (cell of CM, history)
        root.MyMode.self            = MyMode local parameters (history)
        root.MyMode.<ChildMode>.self = child mode locals (history)

      obj.Results (ConfigManager, flat scratch for THIS run)
        Set whatever fields the experiment produces. After the run, this
        ConfigManager lives at Logger.Results.<fullPath>.self{end}.

      Logger.Params / Logger.Results (DataTracker trees on disk)
        After many runs, Logger.Results.MyMode.self is a cell of all the
        per-run ConfigManagers (or a struct array on disk after sync).

    --------------------------------------------------------------------------
    CONVENTIONS, GOTCHAS, AND COMMON MISTAKES
    --------------------------------------------------------------------------
      - Never write to obj.Results before run() has been called — Results
        is replaced each run.
      - Never use raw `class(obj)` for plotResults lookup; the BaseMode
        machinery already handles polymorphic dispatch.
      - Never mutate obj.Params for a child mode through obj.Params.<sub>
        directly — call obj.subMode.update_parameter(...) so the child's
        update hook fires (only matters for ActionBaseMode subclasses).
      - Path elements are dynamic property names; mode short names MUST be
        valid MATLAB variable names.
      - default_param_list MUST NOT include a field named after the class
        itself (you'll get a warning); use 'self' for local params.
      - update_parameter(name=val) uses MATLAB R2021a Name=Value syntax;
        if you must support older releases, use 'name', val.

    EXAMPLE
      See TestModes.TestTemplate for a fully commented multi-level example
      and TestModes.PulseALWGTemplate for an SPGU/ALWG variant.
    %}

    properties
        % [CONFIG] The final, merged parameter set.
        % Accessible by main.m for inspection or saving.
        Params

        % [DATA] Experimental results
        % Store temporary experimental data here. Reset when run().
        Results

        % [DATALOGGER] Manager of data, parameters and plots
        % Store data long time here. Operate across testmodes and interact
        % with I/O. 
        Logger = [];

        % [PATH] Hierarchical path for data logging (e.g., {'TestMode1', 'TestMode2'})
        pathArray = {};
        
        % [UI] Monitor figure
        NoFig = false;

        % Hardwares
        B1500
        Scope
    end
    
    methods (Abstract, Access = protected)
        % Abstract method: Children must implement the actual measurement loop
        runExp(obj);
    end

    methods (Abstract, Static)
        % Abstract method: Children must implement the actual measurement loop
        defaults = default_param_list();
    end
    
    methods
        function obj = BaseMode(b15, scope, overrides, pathArray, logger)
            % CONSTRUCTOR: Handles Configuration Phase.
            % The logic runs once when the object is created.

            if nargin < 5
                logger = []; 
            end
            if nargin < 4
                pathArray = {};
            end
            if nargin < 3
                overrides = struct();
            end

            % 1. Store Hardware Drivers
            obj.B1500 = b15;
            obj.Scope = scope;

            % 2. Store logger
            obj.Logger = logger;

            % 3. Normalize pathArray to always be a cell array
            if ischar(pathArray) || isstring(pathArray)
                obj.pathArray = {char(pathArray)};
            else
                obj.pathArray = pathArray;
            end

            % 4. Define Defaults (The "Standard Recipe") Then Merge & Store
            % Calls the helper in BaseMode. 
            % 'obj.Params' is now populated and ready for use and it points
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
            localParamNode = obj.Params.resolveNode(fullPath);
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

            localParam = obj.Params.getLatest(fullPath);
            if nargout > 1
                globalParam = obj.Params.getLatest();
            end
        end

        function update_parameter(obj, varargin)
            params = obj.getParam();
            params.set(varargin{:});
        end

        function run(obj)
            Utils.measurementCheckpoint();
            if isempty(obj.Logger)
                obj.Results = Utils.ConfigManager();
                obj.runExp();
                return;
            end
            % 1. Resolve full hierarchical path
            fullPath = obj.getFullPath();
            
            % 2. Push a new run node for Results
            obj.Results = obj.Logger.Results.pushNewRun(fullPath);
            
            % 3. Execute the actual experiment
            obj.runExp();
            
            % 4. Push current local Params to the Logger history
            obj.pushParamSnapshot();
           
        end

        function pushParamSnapshot(obj)
            if isempty(obj.Logger)
                return;
            end
            fullPath = obj.getFullPath();
            paramCopy = obj.Logger.Params.pushNewCopy(obj.Params, fullPath);
 
            globalParams = obj.Params.getLatest();
            if ~isempty(properties(globalParams))
                paramCopy.set('global', globalParams.toStruct());
            end
        end

        function saveData(obj)
            if ~isempty(obj.Logger)
                obj.Logger.sync(); 
            end
        end

        function initParams(obj, inputParams)
            % 1. Determine priority and initialize the DataTracker handle
            % Since 'inputParams' has higher priority, we use it to seed the Tracker.
            if isa(inputParams, 'Utils.DataTracker')
                obj.Params = inputParams;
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
                obj.Params = Utils.DataTracker(inputParams);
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
                obj.Params.merge(globalDefaults);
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
            
            if obj.NoFig || isempty(obj.Logger)
                return
            end

            % 1. Get a clean mode name
            modeName = obj.getShortName();
            
            % 2. Ask Logger for a prepared Axes on the persistent figure
            ax = obj.Logger.preparePlot(modeName);
            if isempty(ax)
                return;
            end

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
            
            if obj.NoFig || isempty(obj.Logger)
                return
            end
            
            modeName = obj.getShortName();

            obj.Logger.savePlot(modeName);
            
            % 3. Cleanup (Optional)
            % If we created a temporary invisible figure, delete it.
            % If we reused the Monitor, maybe we want to keep it open for the user to see?
            % Let's decide to KEEP the Monitor open so the user can see the result.
            % if strcmp(get(figH, 'Visible'), 'off')
            %     close(figH);
            % end
        end

        function showMonitor(obj)
            if obj.NoFig || isempty(obj.Logger)
                return; 
            end
            
            modeName = obj.getShortName();
            
            if isfield(obj.Logger.FigHandles, modeName) && isvalid(obj.Logger.FigHandles.(modeName))
                figure(obj.Logger.FigHandles.(modeName));
            end
        end
    end
end
