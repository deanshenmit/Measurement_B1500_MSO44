# Measurement_B1500_MSO44 — Automated Device Measurement

A MATLAB framework that drives a **Keysight B1500A semiconductor parameter analyzer** (SMU + SPGU/ALWG) and a **Tektronix MSO44 oscilloscope** (FastFrame waveform capture) to run nested, parameter-tree-based experiments and offline analyses on memristor / ferroelectric / SRAM devices.

## Folder Layout

```
.
├── main_exp.m              User dashboard: pick a TestMode, set sample IDs, hit Run.
├── main_anl.m              User dashboard: pick an AnlMode, point at recorded data.
├── main_test.m             Smoke test for the remote MATLAB pipe.
├── maincontrol.m           At-most-once task worker using the existing file share.
├── AGENTS.md               How autonomous agents interact with the remote workstation.
├── +Drivers/               Hardware controllers (B1500, MSO44).        [README]
├── +Utils/                 Cross-cutting infrastructure.               [README]
├── +TestModes/             Experimental modes (>30 concrete + abstracts). [README]
├── +AnlModes/              Offline analysis modes.                     [README]
├── DataCatalog/            Lightweight JSONL index of remote Data paths + notes.
├── Data/                   Per-device run folders (created at run time).
├── DataCache/              Local cache of files fetched from the remote.
└── scripts/                Local-only SSH/GitHub run, catalog and data helpers.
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

When workstation SSH is unavailable, `maincontrol` provides a bounded file-share
task queue as an alternative control transport. Launch it once on the idle Windows
workstation with `matlab -batch maincontrol`; the Mac-only
`scripts/share-control.py` submits uniquely identified requests and reads results
over the existing authenticated SMB share, with signing and encryption required.
No new listening port, OS service, account or firewall rule is needed. Only fixed
dashboards or reviewed, hash-bound diagnostic probes can run. Claimed tasks never
automatically repeat after a disconnect/restart. Code deployment remains GitHub
only; queue requests, logs and data stay outside Git. See local scripts/README.md
for setup, checks, recovery/rollback and current validation evidence. Do not submit
hardware work before checking desktop MATLAB, scope control tabs and configuration.
The worker holds the SSH helper's `active.lock` while executing a task; an idle
worker has its own lock and must be shut down before code deployment.
The worker reads the revision directly from Git metadata; its execution-time
clean-worktree check uses a local cwd to avoid Windows UNC command-shell warnings.
Requests require SSHSIG signatures from an existing authorized SSH key. The worker
checks the protected Windows OpenSSH authorized-key file and keeps a private local
claim ledger, so deleting shared queue records cannot replay a task. Windows UUID,
hashing and locks use .NET and do not require Java. No private key crosses the share.

### 1. Run an experiment (`main_exp.m`)

The RetentionAdaptive dashboard runs a flow check with 40 gate frames and
40, 10 and 1 source frames at 0.4 ms, 0.4 s and 4 s. It shares 2, 4 and 8
descending blocks per shot across FSS, Servo and measurement, using 0.5 V
descending steps and a 200 µs pulse period. FSS and Servo use 20 repeats.
The parent copies the full pulse template into all three independent instances.
The dashboard records only the response of formal gate and source shots,
starting at the measurement gate rise. Scope read-back must match the
requested duration within one sample before any formal pulses; it cannot
extend the programmed plateau. Gate uses VZero and the first source batch
size and averages all acquired responses. Source
and gate share the same pre-rise and response windows. Both save the baseline
samples separately. Source subtracts their mean before frame averaging. The
dashboard uses up to 128 pre-rise samples, capped at half the base interval.
Gate and the first source window use
the successful Servo preparation directly. Later back-enabled windows fit
their own V_back from the carried G_ss and VRead. A bound-unconverged Servo
can still refresh G_ss and retry. The preparation modes retain their own
feedback measurements.
Servo measurement/back pulses and acquisition/transfer add time. FSS uses a
600-second budget across attempts, checked between instrument operations. The
shared worker accepts a cooperative stop request for the current experiment.
See scripts/README.md for the stop command and verification steps.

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

## Code synchronization through GitHub and SSH

Repository: https://github.com/deanshenmit/Measurement_B1500_MSO44 (public).

GitHub synchronizes CODE ONLY: root +*/ packages (including READMEs and vendor
PDFs), main*.m, README.md, .gitignore and .gitattributes. Data/, DataCache/,
DataCatalog/, .env, scripts/, tests/ and agent/tool files remain local. The
code-only history migration is complete; the old history is on the LOCAL
local-history-before-github backup branch. Push only main, never --all/--mirror
or that backup branch. Do not repeat the migration or repository creation.

### Daily code changes

From the Mac project directory:

```bash
git status --short
git pull --ff-only
# Edit, inspect the diff, and validate the change.
git add <files-for-this-change>
git commit -m "Describe the change"
bash scripts/sync-push.sh
```

The LOCAL sync-push.sh pushes committed main to GitHub, then uses verified-key
SSH to run git pull --ff-only on Windows. It refuses uncommitted local changes;
Windows also refuses a dirty worktree or a pull during an SSH MATLAB run.
It does not auto-commit, reset/stash, tar-copy files, clear caches, or transfer data.
A successful GitHub push followed by failed Windows pull is not a completed
deployment: fix the remote condition, then use remote-control.sh pull.

```bash
bash scripts/sync-pull.sh              # GitHub -> Mac only
bash scripts/remote-control.sh pull    # GitHub -> Windows only
bash scripts/remote-control.sh status  # Windows revision, worktree and helper activity
```

Windows edits must be committed and pushed there before pulling on Mac. Manual
Windows update while no measurement is running:

```powershell
Set-Location Y:\Measurement_B1500_MSO44  # existing workstation project
# Review/commit local edits before pulling.
git status --short
git pull --ff-only
```

A fresh clone goes into a NEW empty directory; never clone over a measurement
folder. Public clone/pull needs no GitHub login; push needs write authorization.
Drivers, VISA, instrument addresses and device settings remain workstation-specific.

### Run remotely and retrieve results

The Mac's local scripts use a dedicated SSH key, a pinned Windows host key,
and the existing local .env to access the network share independently of Y:.
Secrets, keys and scripts are not uploaded as project files. Every run starts
MATLAB -wait -batch and returns live stdout/stderr plus its exit status.

```bash
bash scripts/run-remote.sh main_test.m            # GitHub deploy, then run
bash scripts/run-remote.sh --no-sync main_test.m  # run already deployed script
bash scripts/run-remote.sh --probe main_test.m    # stage ONLY this local diagnostic
bash scripts/get-output.sh test_result.png
bash scripts/get-output.sh test_result.mat
bash scripts/remote-control.sh list-data
bash scripts/get-output.sh 'WaferChip/Dut/RetentionAdaptive/Run1_1_timestamp_note'
```

--probe keeps the project cwd, gives the staged script a unique entry name,
and uses the already deployed project dependencies; it does not need a Git
commit. main_test touches no instruments and writes a small PNG/MAT diagnostic.
Use it for fprintf/assert/which/ver and offline checks; avoid interactive dialogs.
Review experiment configuration, device, data folders and expected output before
main_exp/main_anl. Probe code itself has no hardware sandbox.

CLI logs stay under local DataCache/remote-control/logs/; MATLAB logs stay under
remote Data/RemoteControl/. Outputs are fetched on request into local
DataCache/remote-control/<Data-relative-path>, preserving subdirectories.
File/folder downloads stream chunks, verify length/SHA256, and only replace a
local file once complete. They do not mirror all Data or clear other caches.
Stopping the local SSH client does not prove the remote MATLAB stopped; inspect
Windows before retrying. The helper lock cannot detect desktop MATLAB activity.

### Catalog and oscilloscope

After each SSH MATLAB run (success or failure), the helper refreshes the local
DataCatalog snapshot. For data selection, refresh explicitly first:

```bash
bash scripts/sync-datacatalog.sh pull
# Edit local notes, then write back if the remote catalog revision still matches:
bash scripts/sync-datacatalog.sh push
```

Catalogs and data never enter GitHub. Pull backs up differing local contents;
push merges local records/notes, replace explicitly replaces the entire remote
list, and both writes refuse a stale revision and preserve a remote backup.
Data deletion requires a unique catalog query and confirmation; delete-data.sh
now quarantines the folder under remote Data/.RemoteTrash and removes the index
row. It never automatically purges that quarantine. See [+Utils/README.md](+Utils/README.md).

Only while measurement is STOPPED, open http://18.25.5.255/ in native Chrome and
click **Instrument Control (e*Scope®)**. Close the control tab before starting
MATLAB acquisition; do not inspect/change its control interface during a run.
If Mac VPN access to the scope fails, use Windows App to view the same site in
the workstation's native browser; close that control page before acquisition too.
The helper's status is only one part of confirming the workstation is idle.
See [+Drivers/README.md](+Drivers/README.md).

The complete setup, command compatibility table, catalog conflict handling,
probe examples, transfer paths and recovery instructions are in LOCAL
scripts/README.md; agent rules are in LOCAL AGENTS.md. These are intentionally
excluded from GitHub, so a fresh clone does not include the SSH helpers or .env.
The existing Mac workspace retains them; Windows needs only Git and MATLAB.
