%% ==============================================================================
%  MASTER CONTROL SCRIPT: B1500 & MSO44 AUTOMATION SYSTEM (Analysis)
%  ==============================================================================
%  Author: Dingyu Shen
%  Date:   2026-01-11
%  Description:
%     Main entry point for offline analysis of recorded experiments.
%  ==============================================================================
%{
ROLE IN THE PROJECT
  The user-facing dashboard for running an analysis pass over data
  produced by main_exp.m. No hardware is touched; the workflow is
    1. anlCfg points to a previously-recorded experiment folder
       (Data/<Wafer><Chip>/<Dut>/<dataMode>/).
    2. anlCfg.selectedMode picks an AnlMode (use Utils.ModeList.show('anl')
       to list them, or read +AnlModes/README.md for abstracts).
    3. anlOverrides supplies analysis-mode parameter overrides — most
       notably anlOverrides.global.dataPath for LoadData, or
       anlOverrides.global.folderList for ShowDataStructure.
    4. Utils.AnlScript(anlCfg, anlOverrides) creates an Analysis_*
       subfolder under dataMode/ and runs the chosen AnlMode.

USER WORKFLOW
  - Set Wafer/Chip/Dut/dataMode to point at the experiment to analyze.
  - Pick anlCfg.selectedMode (e.g. 'ShowDataStructure' to inspect what
    the experiment recorded; 'LoadData' to assemble a merged data struct).
  - For ShowDataStructure, edit anlOverrides.global.folderList to the run
    or analysis folder name(s) you care about. By default it auto-loads
    MeasurementData.mat from Run... folders and ProcessedData.mat from
    Analysis_... folders.
  - For LoadData, set anlOverrides.global.dataPath to the selected leaf
    paths and put local LoadData options under
    anlOverrides.LoadData.self, e.g. saveData=true.
  - Toggle enableData / enablePlot / enablePlotSave / enableJson to
    control whether ProcessedData.mat / .png / .json are written.
  - Set CatalogNote to save a searchable note in DataCatalog/records.jsonl
    when enableData is true. PromptForNote can be true in an interactive
    MATLAB command window, but remote `matlab -batch` runs skip prompts.

OUTPUT LOCATION
  Data/<Wafer><Chip>/<Dut>/<dataMode>/Analysis_<anlMode>_<timestamp>/
    ProcessedData.mat, plot_*.png or plot_*.fig, log.txt
  When enableData is true, DataLogger also appends DataCatalog/records.jsonl
  with the portable Data/.../Analysis... path and CatalogNote text.
  See +Utils/AnlScript.m payload for details.

NOTE
  This script clc/closes figures but does NOT clear (so Specs from a
  previous analysis stay around for inspection). Run `clear` manually
  before pivoting to a different dataset.
%}

clc; close all;

%% USER CONFIGURATION DASHBOARD (Edit this section)
% -------------------------------------------------------------------------------

% --- A. Data Information ---
anlCfg = struct();
anlCfg.mode = 'analysis';

anlCfg.Wafer = 'WO3ECRAM_06182025';  % Wafer Identifier, can be []
anlCfg.Chip = 'C7';                  % Sample Identifier, can be []
anlCfg.Dut  = 'Wc50Lg5S3T1';         % Device Identifier, can be []
% Define which Test Mode to fetch data from.
% [IMPORTANT]: Matches the Class Name in the +TestModes folder or use the
% correct number.
% Use Utils.ModeList.show() to get information
anlCfg.dataMode = 'RetentionVoltageConductance';

% --- B. Analysis Information ---
anlCfg.selectedMode = 'SampleTransientAverageOverlay';
anlCfg.enableData  = true;
anlCfg.enablePlot  = true;
anlCfg.enablePlotSave  = true;
anlCfg.enableJson = false;
anlCfg.Comments  = '';
anlCfg.CatalogNote = ['Offset-corrected overlay of the two SampleTransient ' ...
    'average waveforms from the third-last catalog record.'];
anlCfg.PromptForNote = false;

anlOverrides = struct();
anlOverrides.SampleTransientAverageOverlay.self = struct( ...
    waveformColumn = 1, ...
    offsetFraction = 0.10, ...
    zeroTime = true, ...
    traceLabels = {{'SampleTransient 1', 'SampleTransient 2'}} ...
    );
anlOverrides.global = struct( ...
    dataPath = {{ ...
        'Run1_1_20260513_143632_/FinalResults_001/RetentionVoltageConductance/SampleRetention/SampleTransient/self/currentMatrix', ...
        'Run1_1_20260513_143632_/FinalResults_001/RetentionVoltageConductance/SampleRetention/SampleTransient/self/timeVector' ...
        }} ...
    );

%% RUNNING ANALYSIS
% -------------------------------------------------------------------------------

% Experiment execution routine defined in ExpScript.
Utils.AnlScript(anlCfg, anlOverrides);

