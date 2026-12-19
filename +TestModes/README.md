# +TestModes — Experimental Modes

Each `.m` file in this package describes one experiment that can be selected from `main_exp.m`. Every mode inherits (directly or transitively) from [BaseMode.m](BaseMode.m) and is instantiated by `Utils.ExpScript` with a B1500 controller, an MSO44 controller, an override struct, the parent's `pathArray`, and a `DataLogger`.

## Running on the Windows workstation

Use the Mac's local scripts/run-remote.sh to deploy committed code through
GitHub and run a reviewed dashboard over verified-key SSH. Before main_exp,
review the selected mode, device/channel settings, overrides, safety limits and
expected output; no particular conversation mode is required. Close the scope
Instrument Control tab on both Mac and remote Windows before acquisition;
inspect that page only after measurement stops. The helper returns live logs,
preserves MATLAB error exit codes and refreshes the local catalog after a run.
Retrieve the selected Run folder with get-output.sh; see [the root workflow](../README.md)
and local scripts/README.md for exact commands and log paths.

main_test.m / run-remote.sh --probe can check connectivity and offline pulse
encoding without instruments; a successful smoke test does not run or validate
the physical TestMode. The probe uses deployed class dependencies and is not a
hardware sandbox. Do not automatically repeat a measurement after an SSH loss.

RetentionAdaptive copies its complete SampleTransient pulse template into FSS,
Servo and measurement for each window. Common `block_counts` apply to all three;
independent `steady_block_counts` are rejected (empty/matching legacy values work).
`conditioning_block_budget` sets FSS/Servo repeat to round(budget/block_counts),
independent of real measurement frame counts. At least two conditioning frames
are required for drift estimation; an impossible schedule fails before hardware.
The flow-check dashboard uses 2, 4 and 8 blocks per shot and 20 conditioning repeats.
Acquisition/transfer and Servo measurement/back pulses add time. Back-enabled
later windows run their own full Servo, with bound failures refreshing local Gss.
Actual scope timing can extend end dwell/capture padding at V_rest; retain those
read-back timing records when comparing phases. Strict convergence is unchanged.

The dashboard enables `RetentionAdaptive.self.response_only` for formal gate
and source. It captures the requested interval starting at the measurement gate
rise, validates timebase read-back and transferred time coverage, and keeps the
programmed measurement plateau fixed. Gate uses VZero and averages all requested
frames with the first source window's batch size, without gate pre/post-baseline
selection or between-batch FSS. Formal source selects finite, unclipped
responses and subtracts the mean of the same frame's measured pre-rise samples.
Gate and source use matching windows and separately save the pre-rise data.
The dashboard requests up to 128 pre-rise samples within half the base interval. A 400 s record
at 12.5 Sa/s uses one pre-rise sample inside the physical base interval.
The V_back remains the fitted result. Gate and the first source window share the same
successful preparation. Later back-enabled windows reuse G_ss and VRead
while fitting V_back for their width. Only a bound-unconverged Servo asks FSS
to refresh G_ss within a preparation. The two modes capture their own feedback.
Servo diagnostic rounding adds idle time at V_base after the back pulse to
keep its physical measurement pulse width equal to the formal measurement's.
Repeated later windows leave a full record of rearm time after capture plus
the configured slack. The short window retains its original half-record guard.
Legacy full acquisitions remain available with `response_only=false`.

## How to Find What You Need

**Do NOT read every file in this folder.** Two faster paths:

1. **Discover available modes** — From the MATLAB Command Window:

   ```matlab
   Utils.ModeList.show()
   ```

   This prints a numbered, hyperlinked table of every concrete (non-abstract) mode with its one-line description.

2. **Read only the documentation payload** of a specific mode — in a shell:

   ```bash
   head -120 +TestModes/<ModeName>.m
   ```

   Each file's first comment line is the one-line summary; immediately after that is a `%{ ... %}` block-comment payload describing the physical experiment, inputs, output tree, and plots. Reading that header is enough to use the mode without skimming the implementation.

## Abstract Classes (NOT shown by ModeList.show)

`Utils.ModeList.show` intentionally hides classes that cannot be instantiated. These are the parent / template classes you must read **once** before authoring any new mode:

| File | Role |
| --- | --- |
| [BaseMode.m](BaseMode.m) | **The SOP for every TestMode.** Contract, properties, lifecycle, helper methods, authoring workflow. Read this first. |
| [ActionBaseMode.m](ActionBaseMode.m) | Lightweight base for high-frequency/action-only modes (single pulse, single read). Skips per-call result logging. |
| [PulseGenerator.m](PulseGenerator.m) | Abstract parent for any SPGU pulse-generation mode. Implements the SPGU lifecycle; subclasses override `pattern()`. |
| [PulseTrainALWG.m](PulseTrainALWG.m) | Abstract parent for ALWG-encoded trapezoid trains. Subclasses populate `WaveformDef` (one entry per pattern). |
| [PulseTrainMixALWG.m](PulseTrainMixALWG.m) | Abstract parent for ALWG mixers (trapezoid / bipolar / triangle / etc.). |
| [TestTemplate.m](TestTemplate.m) | Copy-paste skeleton for a new generic TestMode. Walks through nesting, parameter routing, and live monitoring. |
| [PulseALWGTemplate.m](PulseALWGTemplate.m) | Copy-paste skeleton for a new ALWG-based pulse mode. Documents the `WaveformDef` field contract. |
| [PulseTrainMUMDbase.m](PulseTrainMUMDbase.m) | **Legacy** hand-packed MUMD train; kept for reproducing old data only. Prefer `PulseTrainMUMD`. |

To learn how to author a new TestMode:

```bash
head -200 +TestModes/BaseMode.m            # the SOP
head -120 +TestModes/TestTemplate.m         # generic example
head -120 +TestModes/PulseALWGTemplate.m    # ALWG example
```

## Inheritance Map (transitive)

```
BaseMode (handle)
├── ActionBaseMode
│   ├── ForceDC, ReadOnce, ReadChannels, PulseOnce
│   └── PulseGenerator (abstract)
│       ├── PulseTrainSingle, PulseTrainSUSD
│       ├── PulseTrainALWG (abstract)
│       │   ├── PulseTrainMUMD, PulseTrainDescV
│       │   └── PulseALWGTemplate (template)
│       ├── PulseTrainDescVBlock (complete blocks + long continuous plateau)
│       ├── PulseTrainMixALWG (abstract)
│       │   ├── PulseVtFerro, PulseBurstFerro,
│       │   │   PulseEnduranceFerro, PulseTriangular
│       └── PulseTrainMUMDbase (legacy)
└── direct measurement modes
    (IVSweep, IVBinarySearch, GateCheck, FindSteadyState,
     PulseParamServo, SetConductance, PulseUDRead,
     SampleTransient, SampleVoltage, SampleSRAM, SampleWaveform,
     SampleAfterWrite, SampleWhileWrite, SampleDCSeq, SampleRetention,
     RetentionPulsePre, RetentionVoltageConductance, RetentionAdaptive, RetentionVoltageResting,
     ALWGPreview (offline binary debugger; no instrument execution),
     VoltageTimeDependence, MeasurePulseFerro, ...)
```

## Authoring Checklist (quickstart)

1. Pick a parent class from the inheritance map above.
2. Copy `TestTemplate.m` (generic) or `PulseALWGTemplate.m` (ALWG) to `<YourMode>.m`.
3. Rename the class everywhere; remove `(Abstract)` from the `classdef` line.
4. Replace the **one-line summary** (right under `classdef`) with a physical description.
5. Replace the **block-comment payload** (`%{ ... %}` immediately below the summary) with: PHYSICAL EXPERIMENT / INPUTS / OUTPUT TREE / PLOTS.
6. Edit `default_param_list`, the constructor, `runExp`, and `plotResults` per your experiment.
7. Generate paste-ready overrides for `main_exp.m`:

   ```matlab
   Utils.ParamList.copyDefaultsFrom('<YourMode>')
   ```

Read [BaseMode.m](BaseMode.m)'s payload for the full contract.

## Override Placement Rules

The actual runtime tree includes the selected mode name. `defaults.self` in a
class definition is not a dashboard root: use
`testOverrides.<SelectedMode>.self` and nest children beneath that mode.
`testOverrides.global` remains at the root. `ExpScript` passes this tree through;
it does not wrap an unqualified `testOverrides.self` automatically.

```matlab
globalCfg.selectedMode = 'SampleWhileWrite';
testOverrides = struct();
testOverrides.SampleWhileWrite.self = struct(t_sample=1e-3);
testOverrides.global = struct(TIA_gain=1e4);
testOverrides.SampleWhileWrite.ForceDC.self = struct(Voltage=.2);
```

Generate correctly prefixed defaults with
`Utils.ParamList.copyDefaultsFrom(globalCfg.selectedMode)`.

## Adaptive wide-window retention

The current `main_exp.m` retains the configured retention windows/counts and
enables `global.gateSafetyEnabled`. It limits GateCheck to +/-0.2V (low-field
leakage estimate), spaces descending pulses400us apart, and limits the nested
SetConductance reset/cap to50/100us with1us edges and1ms period. Block ALWG
checks the serialized waveform's2.5V maximum magnitude and200us exposure in
every sliding1ms at magnitude>=0.5V, including wrap and both polarities;
PulseOnce/DC reads have corresponding pre-output guards. Independent bursts
wait1ms at their below-threshold endpoint. This is a programmed waveform check,
not a measured overshoot guarantee; see [GateSafety](../+Utils/GateSafety.m).
The shortest-window batch is100 real frames rather than the class default1000,
which exceeds the31.25M-point transfer budget at the current4ms base dwell and
12.5MS/s request. All10000 target frames remain requested; its max_batches is300.

`RetentionAdaptive` uses one fixed `V_base` and sweeps `V_meas_list`. At the
start of the entire mode run it executes `FindSteadyState` once, saves the
measured `conductanceRef`, and writes it to the parameter `conductance_ref`.
Every window and subsequent recovery presets with `SetConductance(ref)` before
`FindSteadyState`. Actual post-conditioning G_ss may differ from the common
reference and is saved/used for local frame selection. A supplied positive
`conductance_ref` is only an optional preset before the FIRST reference run;
the measured reference replaces it thereafter. The initial reference is not
remeasured/redefined at each voltage or window.

Its block-based FindSteadyState preparation now resets/reads AUX trigger holdoff
and FastFrame capacity, then verifies actual acquisition completion and ALL real
frames before download. A nonempty available-source reply alone was insufficient
and could lead to downloading missing frames. Acquisition/transfer diagnostics
are retained; failures never automatically repeat pulses. Legacy pulse paths keep
their existing wait behavior. The post-SPGU wait budget is acquisition_timeout_margin.

The waveform is deliberately simple:

```
identical descending block x block_counts(window)
-> base_time at V_base
-> meas rise and continuous plateau
```

There is no separate warmup/formal block, pre pulse, or rest between descending
blocks. `base_time` is the only adjustable base wait. With `V_base=.1` and
`V_desc=2`, the actual initial peaks are +2.1 V and -1.9 V. `V_meas_list`
is also relative to base; explicit V_back/controller bounds are absolute.

The window's configured `batch_counts` selects its restoration policy:

- `batch_counts>1`: after meas, return, emit one back pulse, then wait at V_base
  for end-conductance diagnosis. This end dwell is automatically lengthened
  using the actual scope rate; the pre-meas `base_time` and back pulse width
  are unchanged. Back remains enabled even
  if the final reduced batch contains just one shot.
- `batch_counts=1`: automatically omit back and the encoded return; the waveform
  terminates at V_meas after acquisition padding. Before another shot run
  SetConductance+FindSteadyState. Hardware cleanup still returns output to its
  initial level; this is not an indefinite hold-last.

`long_window_threshold` and the global `no_back` input are removed. Configure
single-shot batches for the long windows. `block_counts` includes ALL descending
repetitions; it is not an extra warmup count. `PulseTrainDescVBlock` now accepts
`block_repeat`, `base_time`, `back_enabled`, `back_t_pulse` and `t_edge`.
`end_base_time=NaN` follows `base_time` for standalone binary compilation;
SampleTransient owns its adaptive value during acquisition.
Old keys (`warmup_repeat`, `desc_repeat`, `conditioning_rest`, `baseline_time`,
pre fields, `no_back`, `t_back`, `t_pulse`, `rearm_time`) cause an explicit
migration error. Legacy `PulseTrainDescV` is unchanged.

For EACH V_meas, before any source window (legacy full-record protocol):

1. Use the initial reference FSS result (first voltage), or preset+FSS (later voltages).
2. Run the COMPLETE `PulseParamServo` at the smallest window with back enabled.
3. Preset and verify the local steady state, then acquire `gate_count`
   smallest-window gate shots using the fitted V_back.
4. Collect source windows, EACH seeded with that same fitted V_back; their
   subsequent back feedback remains local because window widths differ.

The full servo uses `PulseTrainDescVBlock` through nested SampleTransient,
including actual horizontal negotiation, guarded post-back residual volts and
FastFrame rearm spacing. The BBZS/MPC controller and constants are unchanged.
It can continue up to five full mode calls. Required predicted stable length
is the larger of the configured servo target and the window's batch size.
Back-enabled gate acquisition reuses the verified G_ss and VRead across
FastFrame batches. Terminal gate shots without a back pulse still recondition
individually. Failure to reach the servo criterion stops
before gate/source; it never labels an
unconverged value optimal. `Results.preparation` saves each run/result/target,
G_ss, required length and completion flag. Raw servo captures are archived under
PulseParamServo/SampleTransient. The original optional start_point is remembered
before runtime servo updates, so automatic opposite-polarity guesses still work.
`gate_count=0` disables only gate capture, not this initial full servo.

Subsequent source back control reuses `PulseParamServo.createFeedback(P)`, the exact existing
BlackBoxZeroSeeker MPC initialization: grouping 100 (all frames) or 1 (last
frame), gain default 1e-4, original thresholds/bounds/trust region and step().
No changes were made to `Utils.BlackBoxZeroSeeker`. End-at-base residual scope
voltages are the observations; they follow the current batch's back pulse, so
there is no first-frame exclusion. Every initially acceptable measurement,
including feedback batches, contributes to final averages. After preparation, the source data-count goal,
not further controller convergence, determines when each source window finishes. Supply servo
settings beneath `RetentionAdaptive.PulseParamServo.self`, not the removed
proportional `feedback_gain`/`feedback_max_step` fields.


`max_attempts` is removed; supplying the old key raises a migration error.
Use scalar/per-window `max_batches` to cap formal source batches and
`max_window_seconds` for the between-call time budget. `target_counts` remains
the accepted-frame goal. Results.attempts still reports total acquired shots
(including rejected frames), but imposes no separate limit. Each batch contains
min(batch_counts, target_counts-acceptedCount) shots. An incomplete window stops
the sweep and retains partial data. Preparation and gate are outside the source
window limits; full servo has its own max_steps and the5-call continuation cap.

Before another batch, the LAST shot's recovered G_end is compared with its local
G_ss. Defaults: `recovery_tolerance_rel=.2`, `recovery_tolerance_abs=5e-6` S;
the permitted error is the larger of the two. Outside the band, or invalid/noisy/
clipped end data, immediately preset+FSS. At an existing servo voltage bound,
use the tighter initial-acceptance band to avoid repeatedly saturating back.
`recover_after_empty=3` is an additional fallback; `max_recoveries=5` limits
exceptional resets, not routine terminal-shot conditioning. Initial-frame
acceptance still uses default relative .05 / absolute 1e-6 S, initial-estimate
standard deviation <=5e-6 S and fitted drift <=5e-6 S. The initial estimate now
uses exactly the first `min_baseline_points=8` samples from the baseline START,
allowed to extend past the meas rise. The old parameter name is retained for
override compatibility; it is no longer a requirement to fit8 points into the
pre-meas base interval. No initial `baseline_guard` is applied. `G_pre` is thus
a rough initial-level proxy, not a strict pre-meas conductance. These same
points supply the subtraction offset for delta-current averages.

The end diagnostic uses only actual samples AFTER the back pulse, excluding
`baseline_guard=50e-6` s on each edge. Acquisition automatically chooses
`end_base_time >= max(base_time, 2*baseline_guard + (N+2)/actual_sample_rate)`
with N=`min_baseline_points`. The extra2 intervals allow endpoint/phase slack.
If scope rate rounding requires a longer dwell, it is recompiled and horizontal
coverage is renegotiated BEFORE any pulse. Transferred data must contain >=N
guarded end points; undercoverage is an explicit acquisition error. No earlier
meas points are borrowed as recovered conductance. This changes neither the
back-pulse plateau width nor the initial base wait.

### Automatic scope Y scale

The first source window of each `V_meas` uses the initial
`RetentionAdaptive.SampleTransient.self.vertical_scale` (default0.01V/div),
subject to the shared hard floor
`RetentionAdaptive.self.min_vertical_scale=20e-3` V/div. This common minimum
also applies to EVERY initial/recovery FindSteadyState, full preparation servo,
and gate capture. Set it once at the parent, for example:

```matlab
testOverrides.RetentionAdaptive.self.min_vertical_scale = 20e-3; % 20mV/div
```

A larger requested/predicted range remains larger. Reducing a prediction or
changing windows cannot lower the actual scope scale below this value. Block
acquisition checks hardware read-back and retries larger requests if necessary;
unsupported ranges fail before pulses. Standalone SampleTransient and
FindSteadyState retain their previous1mV/div floor unless overridden.
`verticalSelection.minimumAllowedScale` saves the configured block floor.
Later source windows use the previous window's actual single-frame extremes,
including rejected frames, rather than the averaged trace. Reconstruct scope
voltage as `(currentMatrix + IOffset)*TIA_gain`; offset-restored device current
alone is not the voltage seen by the scope. Take
`peak=max(abs(minVoltage),abs(maxVoltage))`. For unequal previous batch widths,
choose the largest `peak/effective_window`, so no batch's evidence is diluted.

```
predicted_peak = previous_peak * new_effective_window / previous_effective_window
minimum_scale = max(min_vertical_scale, predicted_peak/2) % V/div
command_scale = max(0.001, ceil(minimum_scale/0.001)*0.001) % round UP
```

The scope stays centered on zero input voltage (the existing offset-current
compensation centers the deviation signal). Predicted single-frame extrema
are targeted within the central +/-2 divisions: four divisions TOTAL, leaving
three divisions to either screen edge in the existing5-division half-range.
This replaces the former +/-4-division target. No analog vertical offset is added.
The1mV/div quantum is this project's rounding
policy, not an assumed hardware grid: the driver returns actual scale. A
too-small read-back is retried with larger commands (at most8); a hardware
clamp causes an explicit error before SRP. Horizontal rounding may enlarge the
physical meas plateau, so the vertical requirement is rechecked using the final
effective width before pulsing. Actual scale governs clipping checks/calibration.

If any captured source sample clips, the next batch's scale floor doubles within
the existing attempt/time limits. Existing selection rejects clipped response
frames and marks clipped end diagnostics invalid. Each new
voltage restarts from the original seed. Gate captures also use that seed and
never inherit the last source window's scale. Batches save `scopeVoltageMin`,
`scopeVoltageMax`, `scopeClipped` and `verticalSelection` (strategy, reference
peak/width, requested/effective width, minimum/rounded/commanded/actual scale).
The raw child record saves the same selection; gate capture metadata retains it.

### Actual timebase and transferred records

Block `SampleTransient` saves successful binary download metadata under
`actualScope.waveformTransfer`. A failed download saves `transferFailure` and
the driver's `waveformTransfer` diagnostics before cleanup, separately from
`acquisitionWait`: completed100-frame acquisition does not prove that all data
were downloaded. Scope downloads are now one stored frame per query, with byte
validation and a temporary >=120s response budget; no pulse/acquisition is rerun.

`horizontal_windows` is the REQUESTED plateau duration. Acquisition is delayed
from the sequence-start trigger to the pre-meas base interval. The final
FastFrame/single layout is enabled before horizontal negotiation. The driver
reads actual scale, rate, length and delay; rounded-down records are retried
(up to six attempts), while a larger available record extends the actual meas
plateau. Request and effective plateau widths are saved separately. No pulses
are emitted for an impossible negotiation or memory budget.

Adaptive block acquisition now requests standard1-2-5 seconds/div rounded UP,
rather than arbitrary duration/10 values or1.25x retries. It then uses the scope's
actual rate to request an engineering record length (mantissas1,1.25,1.5625,2,
2.5,3.125,4,5,6.25,8 times powers of10, rounded to integer points). For example,
845.016us/div at12.5MS/s requests1ms/div and125k points. Legacy driver calls keep
their existing behavior unless niceValues=true. The scope can quantize these
commands; final actual scale/rate/length are always read back, coverage/memory
are rechecked, and impossible settings fail before SRP. Larger records can
extend effective meas time; requested/effective times are saved separately.
At the1.5625Sa/s floor, a4000s request can now use about8000 points instead of
6250 because of engineering rounding. No sampling density is raised to fit the
initial-level points. Hardware read-back is never relabeled as the nice request.

For a batch with more than one actual repeat, the sequence period is enforced
AFTER horizontal rounding and final ALWG compilation:

```
sequence_period >= actual_capture_start + actual_record_duration
                   + max(0.5, actual_position/100)*actual_record_duration
                   + actual_holdoff + rearm_extra_time + 4/actual_sample_rate
```

Thus the NEXT trigger comes at least1/2 of a full record duration AFTER the
current delayed record ends. In addition, the actual holdoff, an explicit
`rearm_extra_time=1e-3` s margin, and four sample intervals are reserved. The
previous implementation reserved ONLY four intervals beyond the half-window
(0.32us at12.5MS/s), which did not establish a hardware rearm guarantee. The
1ms default is practical headroom, not a vendor-specified settling guarantee.
Delay mode position is read back rather than assumed when calculating prefill.
Comparing period with1.5*duration alone would miss the conditioning-to-capture
delay. Only uncaptured V_base padding after the end diagnostic is extended;
base_time, meas width, back pulse width and the acquired tail remain unchanged.
Terminal single shots need no repeat guard. Final reduced single-frame batches
also need no guard because they emit no following trigger. `triggerSafety` saves
the requested ratio, sequence period, record end, prefill/holdoff/extra slack
and negotiated/actual rearm gaps. Block capture explicitly clears inherited
holdoff to TIME0, verifies the actual value and real frame count/capacity, and
saves `acquisitionSetup`. `acquisitionWait` retains actual frame progress on
success or timeout; `acquisitionFailure` preserves errors before cleanup. The
console prints trigger-relative capture start/end, compiled period and available
gap. A frame-capacity clamp fails BEFORE pulsing; a still-running50/100 capture
is reported with its actual count, rather than a generic30s timeout.
Transferred axes are checked again against the guard. Acquisition completion
still verifies the real frame count; a missed trigger is an explicit error.
To tune additional repeated-shot margin without changing BBZS, set these
SampleTransient parameters (seconds), for example2ms:

```matlab
testOverrides.RetentionAdaptive.PulseParamServo.SampleTransient.self.rearm_extra_time = 2e-3;
testOverrides.RetentionAdaptive.SampleTransient.self.rearm_extra_time = 2e-3;
```

The first applies to preparation servo; the second applies to gate/source.
There is no extra rearm padding for actual repeat=1, even with a large parameter.
The retained30s acquisition timeout is after SPGU completion; the code does not
rerun a failed train or treat missing shots as a successful batch.

The old55/40 ratio has been replaced after bench-observed missed triggers.
The required post-record gap is now at leastHALF the actual record duration;
a hardware/firmware guarantee still requires bench verification.

The manual specifies floating-point `<NR3>` for both `HORizontal:POSition`
(percent) and `HORizontal:DELay:TIMe` (seconds); position is not integer-only.
Delay mode forces50% position and delay time denotes the RECORD CENTER. The
driver requests center=start+5*actual_scale and reads delay back. The record
still starts near the pre-meas base interval to retain the initial-conductance
samples; it does not discard those samples merely to put the edge at the first
point. Plotting/joins use meas rise as t=0. `timeAlignment.captureStartOffset`
is the actual first point relative to that edge, with requested/negotiated/
transferred start times and trigger-to-edge timing saved. Do not subtract the
first timestamp again when comparing windows.

Analog transfer time is `(i-PT_OFF)*XINCR+XZERO` with zero-based i. XZERO is
only the sub-sample trigger offset, not generally the first sample's time.
The driver now queries/saves PT_OFF and applies it, including delayed records
whose virtual trigger point is before the record. See the local MSO44 manual,
commands at printed pp.2-643,2-659,2-1921,2-1927 and analog example D-1/D-2.
Physical trigger/cable latency relative to ALWG timing still needs bench
calibration; software does not invent a measured edge from a current trace.

The actual waveform preamble/time vector and fresh record-length query govern
transfer and analysis, including a transfer length different from the cached
configuration. Raw groups save `requestedScope`, `actualScope` (with negotiated
`settings_readback`, actual duration/rate/length/start/end/vertical scale and
waveform preamble), `effective_window` and `waveformTiming`. The preamble carries
XINCR/XZERO/YMULT/YOFF/YZERO. Raw records also save `baselinePointCount`,
`baselineSampleIndices` and `endSampleIndices`. Frame quality saves initial
sample indices/times, `baselineBeforeMeasCount`, and end sample count/times;
`baselineStatistics`/`endStatistics` retain the estimator method, raw sample
standard deviation in S, and each bin's time bounds and raw sample count.
batches also save `endBaseTime`. Counts, axis ordering, coverage, budget and hardware
shot boundaries are checked. Response and post-back diagnostic intervals use
compiled timing, not fixed sample indices.

Each window averages onto the first capture's actual samples within the
REQUESTED response interval. Subsequent unequal lengths/rates are interpolated
without extrapolation; `pointCounts` records the actual number contributing
at each point. Rejected frames remain in raw data. Source plots accept different
window lengths and show requested/effective widths, displaying at most 5000
points per curve. The combined delta-current trace is a time-mask join with
window/point-count provenance; it is not forced vertically continuous.

`target_record_length=5000` is the shared post-edge sample-density preference.
Requested rate is target/window, subject to the existing1.5625Sa/s floor and
scope rounding. It is NEVER raised to fit the initial/end sample count into a
fixed base interval. For example, a4000s window requests the1.5625Sa/s floor,
about6250 meas points rather than millions; its leading8 points may span several
seconds after the edge. A back-enabled window extends only its final V_base
dwell as necessary. Defaults `base_time=.004`, `baseline_guard=50e-6`,
`min_baseline_points=8`; total/record
budgets default to 31.25M points under SampleTransient. The full requested record
(base + response + optional back/end diagnostic) must fit the 10,000 s timebase.
Automatic capture padding is an acquisition guard, not an extra conditioning
parameter. The actual hardware settings remain authoritative.

`baseline_estimator='leading'` preserves the first8 raw-point estimator.
The current main_exp opts into `'time_bins'`: when at least8 real pre-meas
points exist, all of them are averaged into8 contiguous bins for baseline
noise/drift checks. G_pre remains the mean of all selected raw points. The
guarded end diagnostic uses the same bin estimator. With sparse pre-meas
coverage, initial selection falls back to the original leading8 points, which
can extend past the edge. Saved indices/times expose this overlap. Raw data
and raw standard deviation remain available; quality thresholds are unchanged
but apply to bin-mean stability when bins are used. Current main_exp also starts
servo/source acquisitions at50mV/div after a20mV/div capture clipped3/100 frames.

`PulseParamServo.self.feedback_gain` is the signed initial scope-voltage gain
with respect to the tuned parameter (default+1e-4 preserves prior behavior).
Use a measured negative value for an inverting response, retaining the same
BBZS/MPC equations, trust region, error threshold and parameter bounds. The
controller pins its direction: a wrong sign clips observed gradients toward
zero instead of learning the opposite sign. Results save the selected gain
and direction. RetentionAdaptive uses this setting for preparation and later
source feedback; it does not change VRead or pulse timing to reverse feedback.

Before source collection, only the smallest window gets gate acquisitions per V_meas; its batch policy
is also used, and terminal gate shots recondition individually. Gate data are
separate, never extrapolated or automatically subtracted from long source
pulses. `gate_count=0` disables capture; `gate_check=true` independently obtains
VZero using the existing GateCheck flow.

### Example configuration

Keep the device/channel configuration appropriate to your wiring. This snippet
sets parameters only; it does not launch an experiment.

```matlab
globalCfg.selectedMode = 'RetentionAdaptive';
testOverrides = struct();
testOverrides.global = struct(S=7,D=6,Offset_channel=8,TIA_gain=1e4);
testOverrides.RetentionAdaptive.self = struct( ...
    V_base=.1, V_desc=2, V_meas_list=[-.2 .2], ...
    horizontal_windows=[4e-4 4e-3 4e-2 .4 4 40 400 4000], ...
    target_counts=[100 50 20 10 5 3 2 1], ...
    batch_counts=[50 10 10 5 1 1 1 1], ...
    block_counts=[2 2 2 10 100 100 100 100], ...
    base_time=5e-3, baseline_guard=50e-6, ...
    recovery_tolerance_rel=.2, recovery_tolerance_abs=5e-6, ...
    conductance_ref=NaN, gate_count=20);
testOverrides.RetentionAdaptive.SampleTransient.PulseTrainDescVBlock.self = ...
    struct(desc_V_step=.2,back_t_pulse=10e-6,t_edge=10e-6,loadZ=1e6);
testOverrides.RetentionAdaptive.PulseParamServo.self = struct( ...
    start_point=NaN,lower_bound=-5,upper_bound=5, ...
    error_threshold=5e-3,max_steps=20,target_length=30,all_frames=true);
% Optional coarse-preset settings (common target is supplied automatically):
testOverrides.RetentionAdaptive.FindSteadyState.SetConductance.self = ...
    struct(setTolerance=.2,setPause=2);
```

Results retain the initial reference, all local G_ss values, per-frame initial
and end conductance, selection/recovery reasons, original MPC next parameter/
prediction/length, actual settings, and raw child capture ordinals. Limits stop
with `complete=false`; partial windows remain saved. Time budgets are checked
between calls; FSS and SetConductance follow their own existing termination.
An independent smallest-window PulseParamServo phase now precedes gate/source for each voltage.

Offline tests: [tests/README.md](../tests/README.md). They verify protocol,
rounding/variable-length averaging/plotting and recovery with mocks, plus exact
controller-factory equivalence. Bench validation is still needed for trigger
latency, FastFrame delayed capture, TIA settling and the physical servo polarity.

## Offline ALWG waveform preview

[ALWGPreview.m](ALWGPreview.m) instantiates a selected `PulseGenerator` with
empty hardware handles and reads its actual ALW/ALS binary cache. It never calls
the generator's `run()`/`pattern()` or any hardware method. Both a classic
`PulseTrainALWG` subclass and the independent `PulseTrainDescVBlock` work;
non-ALWG generators are explicitly rejected. Independent validation/reconstruction
is in [Utils.decodeALWG](../+Utils/decodeALWG.m). Errors are raised before plotting
and identify the offending bytes; an invalid cache length is also rejected.

```matlab
o = struct();
o.ALWGPreview.self = struct( ...
    pulseGeneratorMode='PulseTrainDescVBlock', preview_count=2, ...
    time_range=[0 Inf], max_segments=200000);
o.ALWGPreview.PulseTrainDescVBlock.self = struct( ...
    V_rest=.1,desc_V_up_start=2.1,desc_V_dn_start=-1.9, ...
    block_repeat=3,base_time=.005,V_meas=-.1,meas_t_pulse=.04, ...
    back_enabled=true,repeat=2,trigger_state=1);
m = TestModes.ALWGPreview([],[],o);
m.run();                        % standalone opens a figure; no hardware/data folder
R = m.Results.toStruct();        % bytes, decoded patterns/entries and selected traces

% Direct binary check, useful after intentionally corrupting a payload:
D = Utils.decodeALWG(R.pattern_binary,R.sequence_binary, ...
    struct(repeat=2,sequence_indices=[1 2],throw_on_error=false));
if ~D.valid, disp(D.error); end
```

`preview_count=2` limits only the default number of outer sequences shown;
explicit `sequence_indices` overrides it. Wire pattern indices are zero based;
these user-facing outer sequence numbers are one based. The decoder's default
`sequence_indices=[]` expands all requested outer repeats. `time_range` clips
each sequence without resampling, and `max_segments` stops excessive expansion
with a clear reason. Long constant holds are merged exactly, not downsampled.
The plot separates selected sequences vertically, reports wrap setup, and shows
up to100 ideal trigger markers per lane; full compact trigger runs remain saved.
Zoom `time_range` to inspect individual transitions/setup intervals. Saved
voltage is the programmed generator voltage, not an acquired DUT waveform.

For legacy DescV, change `pulseGeneratorMode='PulseTrainDescV'` and put its
parameters under `o.ALWGPreview.PulseTrainDescV.self`; no old generator code
changes are required. If using ExpScript, set **both** `B1500_on=false` and
`MSO44_on=false`; direct construction above is the simpler offline path.
`addpath('tests'); demoALWGPreview()` exports three multi-scale examples plus a
seven-generator compatibility report under local `DataCache/ALWGPreview`.


## DC sweep grid updates and completion budgets

`IVSweep` now refreshes No_steps/effective V_step after parameter updates and
again before running. GateCheck's +/-100uV refinement at25uV spacing therefore
programs9 points per leg rather than retaining the constructor's21. Floating
near-integer ratios are snapped before floor. Explicit No_steps overrides are
supported; updating V_step resumes step-derived counts (explicit No_steps wins
when both are supplied). Grid limits2..10001 are checked before hardware use.

`IVSweep.self.measurement_timeout=NaN` automatically chooses
max(60,3*estimatedSeconds+30) seconds. The estimate includes a conservative
point upper bound (2*N for double sweeps), read-channel count, hold/delay,
PLC integration at50Hz and per-point overhead. Auto ranging/ADC settling remains
hardware-dependent; this is an allowance, not a promised duration. A positive
explicit timeout overrides it, for example:

```matlab
testOverrides.RetentionAdaptive.GateCheck.IVSweep.self.measurement_timeout = 180;
```

The mode prints/saves sweepTiming before starting and saves measurementWait
(elapsed/budget/last response/completion) or measurementFailure before rethrowing
an error to the existing emergency cleanup. No automatic XE retry occurs after
a failed read. B1500 temporarily applies the wait budget and restores the prior
VISA timeout afterward; other operations retain their normal timeout.

The current dashboard tightens FindSteadyState from a30-frame extrapolation to
1000 frames, with1mV residual threshold, at least8 observed batches and3
consecutive natural convergence checks (maximum60 batches per attempt). Reaching
an iteration limit is saved as unconverged and cannot establish G_ss. A failed
check resets the stable streak; acquisition/transfer exceptions stop immediately.
During initial back preparation, an actually measured bound that fails convergence
returns early for preset + FindSteadyState and a fresh local G_ss/controller.
The fixed initial reference is preserved. Five servo runs allow at most four
such recoveries; preparation.runs/recoveries retain references and all outcomes.

FindSteadyState and block-servo monitors now show actual residual scope voltage
in mV with its acceptance band, independently scaled applied offset-conductance
or back-voltage history, captured frame count and explicit termination status.
Their ranges follow measured data rather than the full ADC cap, so millivolt
settling and servo saturation remain visible. The subtitle reports the last raw-envelope range; full extrema remain saved.

FindSteadyState also retains each successful waveform preamble and transfer
metadata in sequence, including any identity-verified stored-download recovery.
SampleTransient retains the same diagnostics under actualScope.

Block FSS and SampleTransient verify the scope's READY state before pulses,
with record-duration-dependent pretrigger waiting and saved acquisitionArm
metadata. A stopped-but-short frame counter is polled to the same deadline;
missing frames are never silently accepted or re-fired.
The dashboard enables a pre-output lower-bound time-budget check using earliest
consecutive FSS acceptance plus one source batch. The1000-block long window now
has86400s instead of20000s: strict preparation alone exceeds the old budget.
This lower bound excludes transfer, arming, preset and extra convergence time;
the complete original-count experiment can take many hours.

The retention summary now includes both measured gate current (dashed, right nA
axis) and initial-level-subtracted source current (solid, left nA axis) against
meas-relative log time. Legends preserve accepted/captured N and the source
requested/actual windows/status and explicit overall completeness. The time
axis spans only acquired positive times. Saved means and raw arrays remain in amperes;
only plotted units change, and each displayed window is capped at5000 points.

RetentionAdaptive shares a 600-second FSS budget across attempts. Checks include
conductance preset actions, pulse waits and waveform transfer. A blocking
instrument call can delay timeout handling. The active FSS saves a separate
MAT checkpoint after each batch, including its raw waveforms. Completed FSS
runs are retained in the normal Results tree. The experiment dashboard uses two stable checks, a
3 mV residual band and a 30-frame extrapolation, with at most 12 batches.
