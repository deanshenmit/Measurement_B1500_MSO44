%% ==============================================================================
%  MASTER CONTROL SCRIPT: B1500 & MSO44 AUTOMATION SYSTEM
%  ==============================================================================
%  Author: Dingyu Shen
%  Date:   2026-01-11
%  Description:
%     Main entry point for automated measurements.
%     Handles parameter inputs and overrides.
%  ==============================================================================
%{
ROLE IN THE PROJECT
  The user-facing dashboard for running an experiment. Three things happen
  in order:
    1. globalCfg is filled in (sample identifiers, mode selection,
       hardware on/off, repeat count, plot/save flags).
    2. testOverrides is filled in (struct array of parameter override
       sets, one per inner-loop run; can be a single empty struct if you
       want to use mode defaults verbatim).
    3. Utils.ExpScript(globalCfg, testOverrides) drives the rest:
       hardware bring-up, mode instantiation, run loop, and shutdown.

USER WORKFLOW
  - Edit Wafer / Chip / Dut to identify your sample (used in folder names).
  - Edit selectedMode to pick a TestMode (run Utils.ModeList.show() in the
    Command Window for the menu; see also +TestModes/README.md).
  - Set B1500_on / MSO44_on according to which instruments are wired up.
    Setting either to false makes ExpScript pass [] for that hardware
    handle, so test modes that don't need it can still run.
  - Set enableData / enablePlot / enablePlotSave / enableJson to control
    DataLogger persistence for this run.
  - Set CatalogNote to a short searchable note for DataCatalog/records.jsonl.
    PromptForNote can be true in an interactive MATLAB command window, but
    the remote `matlab -batch` path skips prompts; use CatalogNote or add
    notes afterward with Utils.DataCatalog.addNote.
  - Generate paste-ready override code for the chosen mode by running
    Utils.ParamList.copyDefaultsFrom(globalCfg.selectedMode) in the
    Command Window. The output goes to your clipboard; paste it under the
    "Auto-generated Override Struct" comment and edit values in place.
  - Override placement mirrors each TestMode's default_param_list:
      testOverrides.self.<name>                 selected-mode local param
      testOverrides.global.<name>               shared root/global param
      testOverrides.<ChildMode>.self.<name>     nested child local param
    For deep child modes, keep following the mode path exactly.

OUTPUT LOCATION
  Data/<Wafer><Chip>/<Dut>/<TestMode>/Run<i>_<j>_<timestamp>_<Comments>/
    MeasurementData.mat, plot_*.png, log.txt
  DataLogger also appends DataCatalog/records.jsonl with the portable
  Data/.../Run... path and the CatalogNote text, so agents can later
  generate ShowDataStructure inputs from a plain-language query.
  See +Utils/ExpScript.m payload for the full output schema.

CHANNEL MAPPING REFERENCE (from comment in this file, Keysight slot map)
  SMU slot - 1->2 , 2->6 , 3->7 , 4->8 , 5->9
%}

clear; clc; close all;

%% USER CONFIGURATION DASHBOARD (Edit this section)
% -------------------------------------------------------------------------------

% --- A. Meta Information (Used for file naming) ---
globalCfg = struct();
globalCfg.mode = 'experiment';

globalCfg.Wafer = 'WO3ECRAM_06182025';  % Wafer Identifier
globalCfg.Chip = 'C7';                  % Sample Identifier
globalCfg.Dut  = 'Wc50Lg10S2T1';       % Device Identifier
% globalCfg.Wafer = 'Test';  % Wafer Identifier
% globalCfg.Chip = '';                  % Sample Identifier
% globalCfg.Dut  = 'test';       % Device Identifier
globalCfg.Comments     = '';
globalCfg.CatalogNote  = 'Testing RetentionAdaptive';
globalCfg.PromptForNote = false;

% --- B. Execution Settings ---
% Define which Test Mode to run. 
% [IMPORTANT]: Matches the Class Name in the +TestModes folder or use the 
% correct number.
% Use Utils.ModeList.show() to get information
globalCfg.selectedMode = 'RetentionAdaptive'; 

globalCfg.B1500_on = true;
globalCfg.MSO44_on = true;

% Define how many times to repeat the experiment (e.g., for statistical 
% analysis)
globalCfg.enableData  = true; 
globalCfg.enablePlot  = true; 
globalCfg.enablePlotSave  = true; 
globalCfg.enableJson  = false; 
globalCfg.repeatCount  = 1; 
globalCfg.cooldownTime = 1; % Seconds

% --- C. Parameter Overrides ---
% Define ONLY the parameters you want to change for this specific run.
% The TestMode file will use its internal defaults for anything not listed 
% here.
% For parameter sweeping, the length of struct can be more than 1
% SMU:Slot - 1->2 , 2->6 , 3->7 , 4->8 , 5->9
% Use Utils.ParamList.copyDefaultsFrom(globalCfg.selectedMode) to get default
% paramter generating codes copied to your clipboard.

testOverrides = struct();


%% RUNNING EXPERIMENTS
% -------------------------------------------------------------------------------

% Experiment execution routine defined in ExpScript. 
Utils.ExpScript(globalCfg, testOverrides);

