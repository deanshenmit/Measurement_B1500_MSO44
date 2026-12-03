# Measurement_B1500_MSO44 — Automated Device Measurement

A MATLAB framework that drives a **Keysight B1500A semiconductor parameter analyzer** (SMU + SPGU/ALWG) and a **Tektronix MSO44 oscilloscope** (FastFrame waveform capture) to run nested, parameter-tree-based experiments and offline analyses on memristor / ferroelectric / SRAM devices.

## Folder Layout

```
.
├── main_exp.m              User dashboard: pick a TestMode, set sample IDs, hit Run.
├── main_anl.m              User dashboard: pick an AnlMode, point at recorded data.
├── main_test.m             Smoke test for the remote MATLAB pipe.
├── AGENTS.md               How autonomous agents interact with the remote workstation.
├── +Drivers/               Hardware controllers (B1500, MSO44).        [README]
├── +Utils/                 Cross-cutting infrastructure.               [README]
├── +TestModes/             Experimental modes (>30 concrete + abstracts). [README]
├── +AnlModes/              Offline analysis modes.                     [README]
├── DataCatalog/            Lightweight JSONL index of remote Data paths + notes.
├── Data/                   Per-device run folders (created at run time).
├── DataCache/              Local cache of files fetched from the remote.
└── scripts/                Bash helpers for sync / remote run / fetch.
```

Each `+Folder/` is a MATLAB package; classes inside are addressed as `Folder.ClassName`.

## Architecture in One Picture

```
                          main_exp.m  /  main_anl.m
                                  │
                                  ▼
                  Utils.ExpScript / Utils.AnlScript
                       │            │
                       ▼            ▼
            ┌──────────────┐   ┌──────────────┐
            │ Drivers.B1500│   │  +TestModes  │  ← user picks one (Utils.ModeList.show)
            │ Drivers.MSO44│   │  +AnlModes   │
            └──────────────┘   └─────┬────────┘
                                     │ inherits
                                     ▼
                              BaseMode.run()
                          ┌──────────┼──────────┐
                          ▼          ▼          ▼
                    Params       Results    Logger
                    (DataTracker) (Config-  (DataLogger
                                  Manager)    → MAT/PNG/log)
```

## The "Shared Pointer" Data Tree

The whole project is built around **two recursive trees** plus one flat scratch container:

| Container | Type | Lives in | Holds |
| --- | --- | --- | --- |
| `Params` (TestModes) / `Specs` (AnlModes) | `Utils.DataTracker` | each mode | every parameter snapshot, indexed by `pathArray` (mode-nesting breadcrumb) |
| `Results` | `Utils.ConfigManager` (TestModes) / `Utils.DataTracker` (Logger) | each mode + Logger | scratch sheet (per run) and aggregated history (across runs) |
| `Logger` | `Utils.DataLogger` | shared by all nested modes | disk-backed sink — owns `MeasurementData.mat`, plots, diary |

A `DataTracker` node has:
- `.self`  — cell of `ConfigManager`s (one per chronological run).
- dynamic child properties keyed by sub-mode short name → another `DataTracker` (recursive).

That same shape is mirrored on disk after `DataLogger.consolidate`:

```matlab
% in MeasurementData.mat:
FinalParams_001.<ModeA>.<ModeB>.self            = struct array of param snapshots
FinalResults_001.<ModeA>.<ModeB>.self           = struct array of measurement output
GlobalConfig, UserOverrides, ...                = saveConfig() vars
```

## Two Workflows

### 1. Run an experiment (`main_exp.m`)

```matlab
globalCfg.selectedMode = 'IVSweep';     % pick from Utils.ModeList.show()
globalCfg.B1500_on = true;
globalCfg.MSO44_on = false;
globalCfg.repeatCount = 1;
testOverrides = struct();                 % Utils.ParamList.copyDefaultsFrom(...)
Utils.ExpScript(globalCfg, testOverrides);
```

Output: `Data/<Wafer><Chip>/<Dut>/<TestMode>/Run<i>_<j>_<timestamp>_<Comments>/`
containing `MeasurementData.mat`, `plot_*.png`, `log.txt`.
`Utils.DataLogger.finalize()` also appends `DataCatalog/records.jsonl`
with the portable `Data/.../Run...` path and the searchable note from
`globalCfg.CatalogNote` (or a later `Utils.DataCatalog.addNote` call).

### 2. Analyze recorded data (`main_anl.m`)

```matlab
anlCfg.dataMode = 'IVSweep';
anlCfg.selectedMode = 'ShowDataStructure';   % first pass
anlOverrides.global.folderList = {{'Run1_1_<timestamp>'}};
Utils.AnlScript(anlCfg, anlOverrides);
% Then: anlCfg.selectedMode = 'LoadData' (or your custom analysis).
anlOverrides = struct();
anlOverrides.LoadData.self = struct(saveData = true);
anlOverrides.global.dataPath = selectedPathList;
```

Output: `<dataMode>/Analysis_<anlMode>_<timestamp>/ProcessedData.mat`.
`ShowDataStructure` and `LoadData` can inspect either experiment
`Run.../MeasurementData.mat` folders or analysis
`Analysis_.../ProcessedData.mat` folders; the default `matFileName='auto'`
selects the file type per folder.
Use `Utils.DataCatalog.showDataStructureInput('<plain-language query>')`
to recover the `Wafer` / `Dut` / `dataMode` / `folderList` snippet for a
recorded run without memorizing timestamped folder names.

## Documentation Conventions (READ BEFORE EDITING)

Every `.m` file uses a **Menu + Payload** documentation system:

- **One-line summary** on the very first comment line under `classdef` / `function`. This line is parsed by `Utils.ModeList.show` — DO NOT precede it with anything else (not even a `%{`).
- **Block-comment payload** in `%{ ... %}` immediately below the summary. Carries the rest of the documentation: physical experiment, inputs (with units!), output tree shape, plots, gotchas.

Folder-level READMEs (`+Utils/README.md`, `+Drivers/README.md`, `+TestModes/README.md`, `+AnlModes/README.md`) are the navigation menus. They tell you what's inside, point at abstract / template classes for SOP reading, and direct you to `Utils.ModeList.show` for the dynamic list of concrete modes.

When skimming a `.m` file you have not seen before, prefer:

```bash
head -120 path/to/File.m
```

That gives you the one-line summary + the payload (~120 lines is enough for every file in the repo) without polluting your context with implementation details. Local agent-specific navigation rules are in AGENTS.md, which is not published.

## Quick Pointers

- **Read the SOP before authoring anything new:** [+TestModes/BaseMode.m](+TestModes/BaseMode.m), [+AnlModes/BaseMode.m](+AnlModes/BaseMode.m).
- **Read the data-tree contract once:** [+Utils/DataTracker.m](+Utils/DataTracker.m), [+Utils/ConfigManager.m](+Utils/ConfigManager.m), [+Utils/DataLogger.m](+Utils/DataLogger.m).
- **Find timestamped data later:** `Utils.DataCatalog.find('good C7 retention')` and `Utils.DataCatalog.showDataStructureInput('latest good C7 retention')`.
- **Browse hardware capability:** [+Drivers/B1500_Controller.m](+Drivers/B1500_Controller.m), [+Drivers/MSO44_Controller.m](+Drivers/MSO44_Controller.m).
- **Discover available experiments:** `Utils.ModeList.show()` (testing) or `Utils.ModeList.show('anl')` (analysis).
- **Generate paste-ready override defaults:** `Utils.ParamList.copyDefaultsFrom('<ModeName>')`.

## Code synchronization through GitHub

Repository: https://github.com/deanshenmit/Measurement_B1500_MSO44 (public).

GitHub now synchronizes CODE ONLY between the Mac and Windows MATLAB workstation.
The root allowlist includes +*/ packages (including their READMEs and vendor PDFs),
main*.m, README.md, .gitignore and .gitattributes. Data/, DataCache/, DataCatalog/,
.env, scripts/, tests/ and local agent/tool files stay local. Data transfer and
catalog selection are manual; the legacy SSH scripts are not the default workflow.
Git pull/push never runs MATLAB or starts the instruments.

Adding .gitignore does not remove already-tracked files or historical versions.
The original Mac repository was migrated to a NEW root commit for GitHub, with
all previous history retained on the LOCAL local-history-before-github branch.
This migration is ALREADY COMPLETE. The following is historical reference for
the one-time transition; do not repeat it in the current workspace or a clone:

```bash
git branch local-history-before-github
git checkout --orphan github-code
git rm -r -f --cached .
git add .
git status --short
git commit -m "Initial code-only snapshot"
git branch -M main
```

The --cached command removes index entries ONLY, leaving working files/data in
place; -f allows clearing entries even when current code differs from the old index. Check the staged list before committing: only allowed code/config entries
should appear. The backup branch is local history, not part of the GitHub branch;
push ONLY main, never --all/--mirror or the backup branch. The transition is
one-time only. Existing uncommitted package/main edits become part of the new
code snapshot, while local data/scripts/tests remain on disk and ignored.

GitHub CLI is installed and authenticated on the Mac. For reference, the setup
commands below create a NEW public remote; do not recreate the existing repository:

```bash
brew install gh
gh auth login
gh auth setup-git
gh repo create deanshenmit/Measurement_B1500_MSO44 --public --source=. --remote=origin
git push -u origin main
```

The existing Mac workspace already has origin configured. On Windows, install
Git for Windows, open PowerShell and clone into a NEW empty directory:

```powershell
git clone https://github.com/deanshenmit/Measurement_B1500_MSO44.git C:\Lab\Measurement_B1500_MSO44
Set-Location C:\Lab\Measurement_B1500_MSO44
```

Cloning/pulling this public repository does not require login. Pushing changes
requires authentication with an account that has write access.
Do not clone directly over an existing nonempty measurement folder. Existing
Windows data remain in their old location; copy/select them manually when needed.
Open this new code folder in MATLAB before running. Instrument drivers, VISA,
addresses and channel/experiment settings still need to match that workstation.

Normal Mac update, from the project folder:

```bash
git add .
git commit -m "Describe the code change"
git push
```

Normal Windows update, while no measurement is running:

```powershell
Set-Location C:\Lab\Measurement_B1500_MSO44
git status --short
git pull --ff-only
```

Review/commit any local code edits before pulling. --ff-only stops rather than
creating an unexpected merge. If Windows settings need to travel back, commit
and push those code edits there, then pull on Mac before the next edit. Data and
.env remain local on both computers; they are not part of this synchronization.
