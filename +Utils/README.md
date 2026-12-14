# +Utils — Cross-cutting Infrastructure

This package holds the project's reusable building blocks. None of these classes are tied to a specific experiment; together they provide the parameter tree, persistence, plotting theme, mode discovery, control algorithms, and higher-level orchestrators that every TestMode / AnlMode depends on.

## Overview by Concern

| Concern | File |
| --- | --- |
| Flat key-value bag (leaf of every param/result tree) | [ConfigManager.m](ConfigManager.m) |
| Recursive parameter / result tree (the "shared pointer") | [DataTracker.m](DataTracker.m) |
| Disk persistence + plot lifecycle for a single run | [DataLogger.m](DataLogger.m) |
| Lightweight run/analysis index + note search | [DataCatalog.m](DataCatalog.m) |
| Top-level experiment driver (called by `main_exp.m`) | [ExpScript.m](ExpScript.m) |
| Top-level analysis driver (called by `main_anl.m`) | [AnlScript.m](AnlScript.m) |
| Mode discovery + selection (the "menu") | [ModeList.m](ModeList.m) |
| Interactive data-path picker (uitree) | [UserInterface.m](UserInterface.m) |
| Default-param scraper / clipboard-paste generator | [ParamList.m](ParamList.m) |
| Offline plotting + theme | [Visualization.m](Visualization.m) |
| Generic black-box zero-seeker (PI / MPC) | [BlackBoxZeroSeeker.m](BlackBoxZeroSeeker.m) |
| Independent SPGU ALW/ALS binary validation and exact waveform reconstruction | [decodeALWG.m](decodeALWG.m) |
| Opt-in programmed gate voltage and sliding-window exposure checks | [GateSafety.m](GateSafety.m) |

## How to Read These

Every file has a one-line summary on the first comment line right after `classdef`/`function` (parsed by `Utils.ModeList.show()`), followed by a `%{ ... %}` block-comment payload describing role, public API, semantics, and pitfalls.

To skim them efficiently:

```matlab
% From the MATLAB Command Window:
Utils.ModeList.show()                              % NOT applicable here
% — these utilities are not "modes". Use head/grep on the file directly:
```

```bash
# From a shell, read just the documentation header (first ~120 lines):
head -120 +Utils/ConfigManager.m
```

If you are an autonomous agent, prefer reading only the leading block-comment payload (`%{ ... %}`) — it is self-contained and explains usage without requiring the full implementation.

## Common Workflow Touch-points

- **Authoring a new TestMode:** start from `+TestModes/BaseMode.m`'s SOP and use `Utils.ConfigManager` / `Utils.DataTracker` / `Utils.DataLogger` exactly as that SOP describes.
- **Picking a TestMode at the dashboard:** `Utils.ModeList.show()` for the menu, then `Utils.ParamList.copyDefaultsFrom('<ModeName>')` to paste editable defaults into `main_exp.m`.
- **Finding timestamped data folders later:** `Utils.DataCatalog.find('good C7 retention')` searches DataCatalog/records.jsonl; `Utils.DataCatalog.showDataStructureInput('latest good C7 retention')` prints the `main_anl.m` snippet for ShowDataStructure.
- **Generic feedback control:** instantiate `Utils.BlackBoxZeroSeeker` inside any mode's `runExp` (see `+TestModes/PulseParamServo.m` and `+TestModes/FindSteadyState.m` for examples).
- **Offline plotting:** load `MeasurementData.mat`, then `Utils.Visualization.show(data, 'TestModes.IVSweep')` re-renders the same figure that `updateMonitor` produced live.

## Remote catalog and data handoff

DataCatalog and Data are local runtime files, excluded from GitHub. Before
searching on the Mac, explicitly refresh the remote catalog:

```bash
bash scripts/sync-datacatalog.sh pull
# Search with Utils.DataCatalog.find(...) / showDataStructureInput(...) in MATLAB.
bash scripts/get-output.sh 'WaferChip/Dut/RetentionAdaptive/Run1_1_timestamp_note'
```

SSH MATLAB runs automatically attempt a catalog pull after both success and
failure. Pull uses the remote snapshot, backing up differing local contents;
it does not merge stale rows back into the index. Review any unpushed note edits
from the backup before writing back. Explicit push merges by remote_data_path
(local record wins); replace replaces the full list. Both require the revision
from the last pull to match and back up the old remote file. A conflict stops
without silently overwriting another update. Do not write the catalog while
desktop MATLAB is measuring or another operator is editing it.

get-output.sh takes a path relative to remote Data/, and downloads a file or
folder into local DataCache/remote-control/ with the same relative tree. It
checks length/SHA256 before replacing each file and leaves other caches intact.
Point offline analysis at the fetched folder explicitly; a catalog refresh
alone does not download the corresponding MAT files.

Long experiments can produce four-digit and longer fragment numbers. The
logger consolidates these in numeric order and includes them in oversized
output and cleanup.
On measurement failure, ExpScript logs the error identifier and message after
instrument cleanup and before consolidating the partial MAT.
The Windows retention dashboard stages final consolidation on the workstation's
local disk. The numbered MAT file on the project share remains intact during
consolidation. After publishing the finished MAT, the logger retains the raw
fragment file as `MeasurementData.fragments.mat` in the same run directory.
ExpScript uses VISA LAN for the MSO44 when `globalCfg.scopeTransport` is set
to `'visa-lan'`. The default applies when that field is absent.

delete-data.sh retains the unique-query and confirmation workflow, but now moves
the output into remote Data/.RemoteTrash/<operation-ID> before removing its row.
The original path and record are saved beside it; there is no automatic permanent
purge. Prefer adding an unsuccessful/superseded note when retaining provenance.
Detailed commands, conflict recovery, and restoration are in the Mac-only
scripts/README.md; [the root README](../README.md) summarizes the SSH workflow.

## ALWG binary debugging (no hardware)

`main_exp.m` enables `testOverrides.global.gateSafetyEnabled=true`. Block ALWG
validates decoded bytes before output: |Vgate|<=2.5V and at most200us at
|Vgate|>=0.5V in ANY sliding1ms, including sequence wrap. Both polarities count.
PulseOnce uses a conservative full-edge bound and >=1ms periods. DC gate
ReadOnce/IVBinarySearch and the entire GateCheck range must stay below0.5V
in magnitude. Independent bursts wait1ms at the below-threshold endpoint.
SampleTransient saves the block check as Results.gateSafety. The policy applies
to these paths; arbitrary modes/driver commands are not intercepted. It checks
programmed values, and does not prove the absence of analog overshoot.

`D = Utils.decodeALWG(patternBytes, sequenceBytes, options)` accepts the raw
ALW/ALS payloads, checks the entire format, and reconstructs programmed linear
voltage segments. It independently reads bytes; cached `Patterns`, `Sequence`,
`WaveformDef` and `Timing` are never used as decoding truth. Source: local
`+Drivers/B1500_doc.pdf`, Ed.15, printed pp.2-59..2-63, Tables2-4/2-5 and SPGU
errors2152..2158. The sole protocol correction is **zero-based pattern indices**:
the first serialized pattern is0, the second1, etc., rather than the manual's
1-based example. There are no reserved indices or idle/user distinctions in
the binary protocol. The old encoder's two leading idle patterns are its own
layout choice; they are not assumed by the decoder. Other protocol rules follow
the manual. Preview limits/options are software controls, not hardware limits.
Different indices add 50ns holding the previous final voltage, including outer
sequence wrap; same index has no setup delay. Pattern starts reapply their own
initial voltage, so discontinuities remain visible.

`options` is a scalar struct: `repeat` (external SPRM1 count, default1),
`sequence_indices` (outer run numbers, default all), `time_range=[0 Inf]` (seconds
relative to each sequence), `max_segments=200000`, `trigger_state=0` (external
STGP setting), `throw_on_error=true`. There is no silent decimation. Exact
constant repetitions collapse to a single hold; time clipping skips earlier
repetitions without expanding them. Preview-budget/precision errors are distinct
from malformed bytes. With `throw_on_error=false`, inspect `D.valid`,
`D.binaryValid` and `D.error.identifier/message`; parse errors name the block,
byte offset and pattern/vector/entry. `binaryValid=true` with `valid=false`
means parsing succeeded but preview options/limits failed.

`D.patterns` and `D.entries` retain the compact decoded program. `D.waveforms`
contains selected sequence traces, segment provenance, digital pulse-switch
bits and compact ideal trigger runs. Voltage is programmed voltage, not an
oscilloscope capture or an analog/load simulation. Open switch bits are reported
without inventing a load voltage. Switch state during a50ns setup is `NaN`:
the manual specifies the held voltage but does not specify a switch bit there.
STGP marker latency, ODSW configuration, and
the initial output before SRP/after SPP are external to these bytes. Plotting is
provided by [TestModes.ALWGPreview](../+TestModes/ALWGPreview.m); see that mode's
payload and [test/demo instructions](../tests/README.md).

`BlackBoxZeroSeeker.LastStep` records the natural convergence flag separately
from the max-step stop, plus iteration, residual feature, physical check,
extrapolated length, estimated gain and used/next input. This observability does
not change its control law. FindSteadyState uses it for consecutive verification;
the block servo uses it for bounded local steady-state recovery.

DataTracker pads missing snapshot fields with empty values when exporting or
flushing heterogeneous run histories; DataLogger applies the same schema union
when consolidating separate fragments. Successful and failed child runs can then
share a regular struct array while retaining all diagnostics and chronological
order. This does not mutate live ConfigManagers; genuine conversion failures
still retain the original objects in incomplete fragments.

The shared plotting theme exports1200x800 white figures with16pt axes, readable
18pt titles,13pt subtitles and12pt legends. Residual monitor axes follow frame
means and acceptance bands; the raw envelope range is summarized separately so
high-frequency extrema cannot hide millivolt settling.
