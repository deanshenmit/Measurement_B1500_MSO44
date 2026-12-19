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

GATE EXPOSURE POLICY (reviewed 2026-12-03)
  This dashboard enables GateSafety for block ALWG, PulseOnce and DC reads.
  |Vgate|<=2.5V; total time at |Vgate|>=0.5V <=200us in any sliding 1ms.
  GateCheck uses +/-0.2V (its leakage estimate is now a low-field check).
  Conditioning pulse spacing and preset widths below preserve this budget.
  Formal gate/source records are response-only; requested windows and target
  counts come from RetentionAdaptive. FSS and Servo are separate preparation.
%}

clear; clc; close all;

%% USER CONFIGURATION DASHBOARD (Edit this section)
% -------------------------------------------------------------------------------

% --- A. Meta Information (Used for file naming) ---
globalCfg = struct();
globalCfg.mode = 'experiment';

globalCfg.Wafer = 'WO3ECRAM_06182025';  % Wafer Identifier
globalCfg.Chip = 'C7';                  % Sample Identifier
globalCfg.Dut  = 'Wc100Lg10S5T1';       % Device Identifier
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
globalCfg.scopeTransport = 'visa-lan'; % MSO44 VXI-11, separate from the raw Socket Server.

% Define how many times to repeat the experiment (e.g., for statistical 
% analysis)
globalCfg.enableData  = true; 
globalCfg.enablePlot  = true; 
globalCfg.enablePlotSave  = true; 
globalCfg.enableJson  = false; 
globalCfg.finalizeOnLocalDisk = true;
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
testOverrides.global.gateSafetyEnabled = true;
% Gate and the first source window share this batch size. Keep the existing
% batch limit until capacity and trigger acceptance are verified with response-only capture.
testOverrides.RetentionAdaptive.self = struct( ...
    batch_counts=[40 10 1],max_batches=[750 30 30],response_only=true,response_prerise_points=128, ...
    steady_min_length=30,steady_attempts=1,steady_max_seconds=600, ...
    block_counts=50,conditioning_block_budget=1000, ...
    check_minimum_time_budget=true,max_window_seconds=[20000 20000 86400]);
% The interrupted run often had 1–3 mV residuals. Start at 3 mV with
% a 30-frame extrapolation (1.5 conditioning groups) and two stable checks.
% Iteration exhaustion is not accepted as steady state. Gate safety limits remain enforced.
testOverrides.RetentionAdaptive.FindSteadyState.self = struct( ...
    FastFrame_count=20,error_threshold=3e-3,min_steps=4,stable_batches=2,max_steps=12);
% Shared50 blocks/shot in FSS, Servo and measurement; FSS/Servo repeat is
% budget/block_counts =1000/50=20 (~20.08s conditioning before IO) per window.
% Real measurement batch counts are [40 10 1]. The steady-state stage
% stops on its wall-time or iteration budget if convergence is unverified.
% Formal measurements use only the response. Dedicated FSS/Servo still use
% their own feedback signals. 50mV/div avoids observed20mV/div clipping.
testOverrides.RetentionAdaptive.SampleTransient.self = struct(vertical_scale=.05);
testOverrides.RetentionAdaptive.PulseParamServo.self = struct(vertical_scale=.05,FastFrame_count=20);
testOverrides.RetentionAdaptive.GateCheck.self = struct( ...
    V_start=-.2,V_stop=.2,V_step=.1);
% Each descending pulse reserves at least 370us below threshold; even three
% complete 30us edge/plateau envelopes in a sliding millisecond total <=90us.
testOverrides.RetentionAdaptive.SampleTransient.PulseTrainDescVBlock.self = ...
    struct(desc_t_period=400e-6);
% SetConductance is reached via every initial/recovery FindSteadyState.
testOverrides.RetentionAdaptive.FindSteadyState.SetConductance.self = ...
    struct(t_pulse_reset=50e-6,t_cap=100e-6);
testOverrides.RetentionAdaptive.FindSteadyState.SetConductance.PulseOnce.self = ...
    struct(t_pulse=50e-6,t_edge=1e-6,t_period=1e-3);


%% RUNNING EXPERIMENTS
% -------------------------------------------------------------------------------

% Experiment execution routine defined in ExpScript. 
Utils.ExpScript(globalCfg, testOverrides);

