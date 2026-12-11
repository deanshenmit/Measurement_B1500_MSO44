function ExpScript(globalCfg, testOverrides)
% EXPRUNNER Running Experiments with given config
%{
ROLE IN THE PROJECT
  Top-level experiment driver. Called by main_exp.m. Picks the TestMode
  named in globalCfg, opens hardware (B1500, MSO44), creates per-run output
  folders, instantiates the TestMode, runs it, persists everything via
  DataLogger, and ramps hardware down on success or crash.

ARGUMENTS
  globalCfg - struct with the following expected fields:
    .selectedMode    string or int (passed to Utils.ModeList.select)
    .Wafer, .Chip, .Dut, .Comments  - folder-name fragments
    .B1500_on, .MSO44_on            - bool flags for hardware presence
    .scopeTransport                 - optional 'visa-lan' for MSO44 VXI-11
    .repeatCount                    - outer loop count
    .cooldownTime                   - seconds between runs
    .mode                           - 'experiment' (forwarded to DataLogger)
    .enableData/.enablePlot/.enablePlotSave/.enableJson - DataLogger flags
    .CatalogNote                    - optional searchable note saved with
                                      the DataCatalog record
    .PromptForNote                  - if true, DataLogger asks for a note in
                                      interactive MATLAB sessions (skipped in
                                      `matlab -batch`)
  testOverrides - struct array; one element per inner-loop run. Each
    element is the override struct used to construct the TestMode (it is
    merged on top of TestMode.default_param_list()).

EXECUTION FLOW
  1. ModeList.select() resolves selectedMode -> testMode class name.
  2. Hardware connect: Drivers.B1500_Controller, Drivers.MSO44_Controller.
  3. Build SaveDir = Data/<Wafer><Chip>/<Dut>/<testMode>; mkdir if needed.
  4. for i in 1..repeatCount:
       for j in 1..length(testOverrides):
         - Run folder: Run<i>_<j>_<timestamp>_<Comments>
         - logger = Utils.DataLogger(runFolder, globalCfg)
         - logger.saveConfig('GlobalConfig', globalCfg)
         - logger.saveConfig('UserOverrides', testOverrides(j))
         - testInstance = TestModes.<testMode>(b15Obj, scopeObj,
                                                testOverrides(j), {}, logger)
         - testInstance.run()
         - logger.finalize()
          - DataLogger appends DataCatalog/records.jsonl with
            Data/<Wafer><Chip>/<Dut>/<testMode>/<Run...> and CatalogNote
         - pause(cooldownTime) unless last
  5. On success: b15Obj.disconnect(), scopeObj.disconnect(),
                 testInstance.showMonitor() (best-effort).
  6. On error: ramp down B1500 (delete handle), disconnect Scope, attempt a
               final logger.finalize() to flush partial data, then rethrow.

OUTPUT TREE (on disk)
  Data/
    <Wafer><Chip>/
      <Dut>/
        <testMode>/
          Run1_1_<ts>_<Comments>/
            MeasurementData.mat
            plot_<mode>_NNN.png
            log.txt
          Run1_2_<ts>_<Comments>/
            ...

NOTE
  Because mode-instantiation uses feval, the TestMode constructor signature
  is fixed: (B1500, Scope, paramOverride, externalPath, Logger). All
  TestModes/AnlModes inherit this contract from BaseMode.
%}

%% 1. Select the mode
% -------------------------------------------------------------------------------

[globalCfg.testMode, globalCfg.testDescription] = Utils.ModeList.select(globalCfg.selectedMode);

%% 2. SYSTEM INITIALIZATION
% -------------------------------------------------------------------------------

fprintf('========================================\n');
fprintf('Initializing System...\n');

% Add subfolders to MATLAB path to ensure visibility of Classes and Modes
% warning('off', 'all');
[thisFolder,~,~] = fileparts(mfilename('fullpath'));
parentFolder = fullfile(thisFolder, '..');
cd(parentFolder);
addpath(parentFolder); % Add the root folder containing +Packages

% Hardware Objects (Drivers)
b15Obj = [];
scopeObj = [];

% Initialize variables before try-block to ensure scope in catch-block
testInstance = [];  

try
    Utils.measurementCheckpoint();
    % --- Connect to B1500 ---
    if globalCfg.B1500_on
        fprintf('Connecting to B1500... ');
        % Ensure Drivers package is also setup as +Drivers or standard path
        b15Obj = Drivers.B1500_Controller(); 
        fprintf('SUCCESS.\n');
    end

    % --- Connect to MSO44 ---
    if globalCfg.MSO44_on
        fprintf('Connecting to MSO44... ');
        if isfield(globalCfg,'scopeTransport') && strcmp(globalCfg.scopeTransport,'visa-lan')
            scopeObj = Drivers.MSO44_Controller.connectVisaLan();
            fprintf('VISA LAN. ');
        else
            scopeObj = Drivers.MSO44_Controller();
        end
        fprintf('SUCCESS.\n');
    end

    %% 3. EXECUTION LOOP
    % ---------------------------------------------------------------------------

    % Root directory for data storage
    % Note: Using 'selectedMode' (string) for folder naming
    globalCfg.SaveDir = fullfile(parentFolder, 'Data', ...
        [globalCfg.Wafer, globalCfg.Chip], globalCfg.Dut, globalCfg.testMode);
    
    if ~exist(globalCfg.SaveDir, 'dir')
        mkdir(globalCfg.SaveDir);
        fprintf('Created Data Directory: %s\n', globalCfg.SaveDir);
    end

    for i = 1:globalCfg.repeatCount
        for j = 1:length(testOverrides)
            % We can also override parameters in the loop (optional)
            % testOverrides.pulseWidth = 1e-8 * repeatCount;

            % A. Prepare Folder for this specific run 
            timestamp = string(datetime('now', 'Format', 'yyyyMMdd_HHmmSS'));
            subFolderName = sprintf('Run%d_%d_%s_%s', i, j, timestamp, globalCfg.Comments);
            runFolderPath = fullfile(globalCfg.SaveDir, subFolderName);
            
            fprintf('Created Run Folder: %s\n', runFolderPath);

            % B. Initialize Logger inside this new folder
            % The logger creates 'MeasurementData.mat' inside runFolderPath
            logger = Utils.DataLogger(runFolderPath, globalCfg);

            fprintf('\n--- Starting Run %d of %d in cycle %d of %d ---\n', ...
                j, length(testOverrides), i, globalCfg.repeatCount);
            
            % Save context: Global Settings and User's Manual Overrides
            logger.saveConfig('GlobalConfig', globalCfg);
            logger.saveConfig('UserOverrides', testOverrides(j));
    
            % C. Instantiate and Run
            fprintf('Instantiating Test Mode: %s\n', globalCfg.testMode);
            testName = ['TestModes.', globalCfg.testMode];
            testInstance = feval(testName, b15Obj, scopeObj, ...
                testOverrides(j), {}, logger);
            
            fprintf('Executing Measurement...\n');   
            testInstance.run();

            % D. Save all Data via Logger
            logger.finalize();
    
            % Optional: Cooldown wait between runs
            if i < globalCfg.repeatCount || j < length(testOverrides)
                pause(globalCfg.cooldownTime); 
            end
        end

        fprintf('Cycle %d completed successfully.\n', i);

    end

    fprintf('\nAll measurements finished.\n');

catch ME
    %% 4. SAFETY & ERROR HANDLING
    % ---------------------------------------------------------------------------
    % This block executes if ANY error occurs during the test.
    % It ensures the system doesn't remain in a dangerous state (e.g., High Voltage).
    
    fprintf('\n!!!! ERROR OCCURRED !!!!\n');
    fprintf('Attempting emergency reset...\n');
    
    % Safe ramp down for B1500
    if ~isempty(b15Obj)
        try
            % Assuming B1500_Controller has a 'reset' or 'zero' method
            delete(b15Obj);
            fprintf(' -> B1500 Reset and Disconnected.\n');
        catch
            fprintf(' -> FAILED to reset B1500.\n');
        end
    end
    
    % Disconnect Scope
    if ~isempty(scopeObj)
        try
            delete(scopeObj);
            fprintf(' -> MSO44 Disconnected.\n');
        catch
            fprintf(' -> FAILED to disconnect MSO44.\n');
        end
    end

    fprintf('Measurement error [%s]: %s\n', ME.identifier, ME.message);

    % CRASH RECOVERY
        % If it crashes, the Monitor Window is still open showing the last frame!
        % You can verify this by looking at testInstance.MonitorFigHandle
        
    try 
        % We can save the data immediately
        if ~isempty(testInstance) && isprop(testInstance, 'Logger') && ~isempty(testInstance.Logger)
            logger.finalize();
        elseif ~isempty(testInstance)
            if ~isempty(testInstance.Params)
                logger.saveConfig('Params', testInstance.Params.toStruct());
            end
            if ~isempty(testInstance.Results)
                logger.saveConfig('Results', testInstance.Results.toStruct());
            end
        elseif exist('logger', 'var')
            % If it crashed before testInstance was created, but logger exists
            logger.finalize();
        end

        fprintf(' -> Error snapshot saved to run folder.\n');    
    catch
        fprintf(' -> Could not save error snapshot.\n');
    end

    % Re-throw error so the user sees the red text in Command Window
    rethrow(ME);
end

%% 5. NORMAL CLEANUP
% -------------------------------------------------------------------------------
% Graceful disconnection after successful completion
if ~isempty(b15Obj)
    b15Obj.disconnect();
end
if ~isempty(scopeObj)
    scopeObj.disconnect();
end
fprintf('System closed gracefully.\n');
try
    testInstance.showMonitor();
catch
end
end

