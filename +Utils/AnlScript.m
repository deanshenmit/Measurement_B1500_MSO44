function AnlScript(anlCfg, anlOverrides)
% ANLRUNNER Top-level analysis driver: select AnlMode, locate prior data, run, save.
%{
ROLE IN THE PROJECT
  Counterpart to ExpScript. Called by main_anl.m. Picks the AnlMode named in
  anlCfg, locates a previously-recorded experiment data folder, runs the
  AnlMode (which loads data and writes Specs/Results), and finalizes.

ARGUMENTS
  anlCfg - struct expected fields:
    .selectedMode    string or int (passed to Utils.ModeList.select with
                                    type='anl')
    .Wafer, .Chip, .Dut, .Comments  - folder-name fragments
    .dataMode        the TestMode subfolder name to read from
    .mode            'analysis' (forwarded to DataLogger)
    .enableData/.enablePlot/.enablePlotSave/.enableJson  DataLogger flags
    .CatalogNote     optional searchable note saved with the DataCatalog
                     record when enableData is true
    .PromptForNote   if true, DataLogger asks for a note in interactive
                     MATLAB sessions (skipped in `matlab -batch`)
  anlOverrides - struct array; one element per analysis. Each element is
    the override struct used to construct the AnlMode (merged on top of
    AnlMode.default_param_list()).

EXECUTION FLOW
  1. ModeList.select(_, 'anl') resolves AnlMode class name.
  2. Build dataDir = Data/<Wafer><Chip>/<Dut>/<dataMode>; ERROR if missing.
  3. for j in 1..length(anlOverrides):
       - subFolder Analysis_<anlMode>_<timestamp>
       - logger = Utils.DataLogger(anlFolder, anlCfg)        (analysis mode
         => writes ProcessedData.mat instead of MeasurementData.mat)
       - anlInstance = AnlModes.<anlMode>(anlOverrides(j), {}, logger,
                                           dataDir)
       - anlInstance.run()
       - logger.finalize()
       - DataLogger appends DataCatalog/records.jsonl with
         Data/<Wafer><Chip>/<Dut>/<dataMode>/<Analysis...> and CatalogNote

OUTPUT TREE (on disk)
  Data/<Wafer><Chip>/<Dut>/<dataMode>/
    Analysis_<anlMode>_<ts>/
      ProcessedData.mat   (Specs, Results, ...)
      plot_<mode>_NNN.png
      log.txt

NOTE
  AnlMode constructor signature is (paramOverride, externalPath, Logger,
  dataDir) — different from TestMode (no hardware handles).
%}

%% 1. Select the mode
% -------------------------------------------------------------------------------

[anlCfg.anlMode, anlCfg.anlDescription] = Utils.ModeList.select(anlCfg.selectedMode, 'anl');

%% 2. ANALYSIS INITIALIZATION
% -------------------------------------------------------------------------------

% Add subfolders to MATLAB path to ensure visibility of Classes and Modes
% warning('off', 'all');
[thisFolder,~,~] = fileparts(mfilename('fullpath'));
parentFolder = fullfile(thisFolder, '..');
cd(parentFolder);
addpath(parentFolder); % Add the root folder containing +Packages

% Root directory for data storage
anlCfg.dataDir = fullfile(parentFolder, 'Data', ...
    [anlCfg.Wafer, anlCfg.Chip], anlCfg.Dut, anlCfg.dataMode);

if ~exist(anlCfg.dataDir, 'dir')
    error('AnalysisError:FolderNotFound','Data Directory not found: %s\n', anlCfg.dataDir);
end

%% 3. ANLYSIS
% ---------------------------------------------------------------------------

for j = 1:length(anlOverrides)

    % A. Prepare Folder for this specific analysis 
    timestamp = string(datetime('now', 'Format', 'yyyyMMdd_HHmmSS'));
    subFolderName = sprintf('Analysis_%s_%s', anlCfg.anlMode, timestamp, anlCfg.Comments);
    anlFolderPath = fullfile(anlCfg.dataDir, subFolderName);
    fprintf('Created Analysis Folder: %s\n', anlFolderPath);

    % B. Initialize Logger inside this new folder
    % The logger creates 'ProcessedData.mat' inside anlFolderPath
    logger = Utils.DataLogger(anlFolderPath, anlCfg);

    % C. Instantiate and Run

    fprintf('\n--- Starting Analysis %d of %d ---\n', j, length(anlOverrides));

    fprintf('Analysis Mode: %s\n', anlCfg.anlMode);
    anlName = ['AnlModes.', anlCfg.anlMode];
    anlInstance = feval(anlName, anlOverrides(j), {}, logger, anlCfg.dataDir);
     
    anlInstance.run();

    % D. Save all Data via Logger
    logger.finalize();

end

fprintf('\nAll analysis finished.\n');

end


