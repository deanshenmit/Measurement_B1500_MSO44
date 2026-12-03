# +AnlModes — Offline Analysis Modes

Each `.m` file in this package describes one **offline analysis** that can be selected from `main_anl.m`. Every mode inherits from [BaseMode.m](BaseMode.m) and is instantiated by `Utils.AnlScript` with override struct + parent path + DataLogger + a path to the experiment's data folder. No hardware is touched.

## Data selection across Mac and Windows

GitHub contains code only. On the Mac, first use the local
scripts/sync-datacatalog.sh pull to refresh paths/notes, then use
scripts/get-output.sh with a Data-relative Run/Analysis folder to fetch its files
into DataCache/remote-control/. Select the fetched location explicitly in the
analysis configuration; a catalog row does not imply the MAT file is local.
See [the root workflow](../README.md) and [+Utils/README.md](../+Utils/README.md).

For remote main_anl execution, review inputs/outputs in Plan mode and provide
explicit paths instead of GUI picking/input dialogs in MATLAB -batch. Use the
Mac-only scripts/run-remote.sh; its logs/exit status are returned and the catalog
is refreshed after success or failure. Analysis outputs remain under remote
Data/ until explicitly fetched. Complete command/probe examples are in local
scripts/README.md, which is intentionally excluded from GitHub.

## How to Find What You Need

**Do NOT read every file in this folder.** Two faster paths:

1. **Discover available analysis modes** — From the MATLAB Command Window:

   ```matlab
   Utils.ModeList.show('anl')
   ```

   This prints a numbered, hyperlinked table of every concrete AnlMode.

2. **Read only the documentation payload** of a specific mode — in a shell:

   ```bash
   head -100 +AnlModes/<ModeName>.m
   ```

   The first comment line is the one-line summary; immediately below is a `%{ ... %}` block-comment payload covering inputs, outputs, and behavior.

## Abstract Classes (NOT shown by ModeList.show)

| File | Role |
| --- | --- |
| [BaseMode.m](BaseMode.m) | **The SOP for every AnlMode.** Counterpart to `+TestModes/BaseMode.m`: same parameter-tree / Logger / live-monitor scaffolding, but no hardware handles, `Specs` instead of `Params`, and `runAnl()` instead of `runExp()`. Read first. |
| [PrepareMode.m](PrepareMode.m) | Empty marker subclass; subclasses (LoadData, ShowDataStructure) receive the raw `obj.Data` path and prepare data themselves. |

To learn how to author a new AnlMode:

```bash
head -150 +AnlModes/BaseMode.m
```

## Inheritance Map

```
BaseMode (handle)
├── SampleTransientAverageOverlay
├── SourceCurrentPulseOverlay
└── PrepareMode (marker)
    ├── ShowDataStructure
    └── LoadData
```

## Concrete Analysis Modes

| File | Role |
| --- | --- |
| [SampleTransientAverageOverlay.m](SampleTransientAverageOverlay.m) | Overlay SampleTransient summary/average waveforms from selected runs after subtracting the leading-baseline current offset; saves an interactive MATLAB `.fig` by default. |
| [SourceCurrentPulseOverlay.m](SourceCurrentPulseOverlay.m) | Overlay every merged `sourceCurrentMatrix` trace on one figure, using a shared color per `VPulse` and a right-side `VPulse` colorbar. Saves an interactive MATLAB `.fig` by default. |

## Typical Workflow

```matlab
% Optional: recover timestamped run folder from the lightweight catalog:
Utils.DataCatalog.showDataStructureInput('latest good retention C7')

% Stage 1 — inspect what's on disk and pick the leaves you care about:
anlCfg.selectedMode = 'ShowDataStructure';
anlOverrides.global = struct(folderList = {{'Run1_1_<ts>'}});
Utils.AnlScript(anlCfg, anlOverrides);
% (a uitree pops up; selectedPathList ends up in the base workspace)

% Stage 2 — merge selected leaves into one struct:
anlCfg.selectedMode = 'LoadData';
anlCfg.enableData = true;
anlCfg.CatalogNote = 'merged selected retention current leaves';
anlOverrides = struct();
anlOverrides.LoadData.self = struct(saveData = true);
anlOverrides.global = struct( ...
    dataPath   = selectedPathList ...
);
Utils.AnlScript(anlCfg, anlOverrides);

% Stage 3 — pass the merged struct into a custom analysis (a new AnlMode you
%           authored from BaseMode.m's SOP).
% Example: SourceCurrentPulseOverlay can consume selected MergedData leaves
%          such as timeVector/sourceCurrentMatrix/tOffset/VPulse/VRest.
```

`ShowDataStructure` and `LoadData` accept both experiment output folders
and analysis output folders in `folderList` / `dataPath`:

```matlab
anlOverrides.global.folderList = {{ ...
    'Run1_1_<ts>', ...
    'Analysis_LoadData_<ts>' ...
}};
```

By default, `.global.matFileName = 'auto'`: experiment folders read
`MeasurementData.mat`, analysis folders read `ProcessedData.mat`. Set
`matFileName` explicitly only when you need to override that auto choice.

## Override Placement Rules

Analysis overrides have two distinct homes:

- `anlOverrides.global`: root/global parameters shared by the mode. For
  `LoadData`, this is where `dataPath` belongs.
- `anlOverrides.<ModeName>.self`: local parameters for the selected
  analysis mode. For `LoadData`, put `saveData` here:

```matlab
anlOverrides.LoadData.self = struct(saveData = true);
```

Do not put a mode-local parameter in top-level `anlOverrides.self` when
`anlOverrides.global` is also present. `BaseMode.initParams` maps
`global` into the root `self` node, so a top-level `self` field can be
overwritten before the selected mode sees it.

## Authoring Checklist

1. Read `+AnlModes/BaseMode.m`'s payload (the SOP).
2. New file `+AnlModes/<YourAnalysis>.m`, inheriting `AnlModes.BaseMode` (NOT PrepareMode unless you're building a data loader).
3. Set the **one-line summary** under `classdef` to a physical/logical description.
4. Add a `%{ ... %}` block-comment payload directly below it: ROLE / INPUTS / OUTPUT / GOTCHAS.
5. Implement static `default_param_list`, the constructor, `runAnl(obj)`, and (optionally) static `plotResults(ax, results)`.
6. The constructor signature is `(overrides, pathArray, logger, data)` — DIFFERENT from TestMode (no hardware handles).


### Adaptive raw-capture overlays

`SampleTransientAverageOverlay` now defaults to `frameMode='auto'`. Legacy
summary data still use `waveformColumn=1`; tagged real-only adaptive groups
average accepted frames (or real frames if no acceptance mask is present).
Load the complete raw record including frameIndices, waveformTiming, accepted,
frameQuality and actualScope, plus baselineSampleIndices/baselinePointCount
when present. All-rejected groups are skipped. The saved frame-quality initial
level takes precedence; otherwise the saved leading-point selection replaces
the leading-fraction offset estimate. These fixed initial points may extend
past the meas rise and require no negative-time samples. Older timed records
without the new metadata retain their pre-meas baseline fallback;
post-meas back/diagnostic data are excluded. `zeroTime='auto'` keeps the meas
rise at zero, while legacy records still start at their first timestamp.
Explicit `frameMode='column'` and `zeroTime=true/false` are available. Per-trace
axes and calibration are kept; records do not need equal lengths or rates.
