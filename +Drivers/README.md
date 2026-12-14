# +Drivers — Hardware Controllers

This package wraps the physical instruments behind a thin MATLAB API. There are exactly two:

| File | Instrument | Bus | Role |
| --- | --- | --- | --- |
| [B1500_Controller.m](B1500_Controller.m) | Keysight B1500A semiconductor parameter analyzer | GPIB0::17::INSTR | SMU + SPGU/ALWG |
| [MSO44_Controller.m](MSO44_Controller.m) | Tektronix MSO44 mixed-signal oscilloscope | VISA LAN (VXI-11) or native TCP 18.25.5.255:4000 | FastFrame waveform capture |

Both classes are `handle`-typed. They are instantiated **once per experiment** by `Utils.ExpScript` (and never by analysis code) and passed by reference into every TestMode constructor.

`globalCfg.scopeTransport = 'visa-lan'` selects the existing VXI-11 resource
for both acquisition and reconnects. Workflows without this setting use the
native Socket Server transport.

Failed stored-capture recovery retains the original transfer failure and both
capture identities (plus a final identity if reached). A mismatch still refuses
recovery; it never triggers another acquisition or repeats measurement pulses.

## Remote operation and viewing the scope

The Mac's local SSH helpers run MATLAB on Windows; they do not require Windows
App keyboard automation. Code is deployed through GitHub, while logs and selected
outputs are retrieved over SSH. See [the root workflow](../README.md) and the
Mac-only scripts/README.md for commands and connection setup.

To inspect the actual scope screen, first confirm that measurement has stopped
(including any desktop MATLAB session). Open http://18.25.5.255/ in native
Chrome and click **Instrument Control (e*Scope®)**. Check Stop/Run, FastFrame
count, horizontal/trigger/vertical settings there. Close the control tab BEFORE
starting MATLAB acquisition. Do not open/control e*Scope during a run; the home
page can remain open. Save diagnostic screenshots under local DataCache/.
If the Mac cannot reach the scope over VPN, use Windows App to open the same
site in the workstation's native browser. Its control page must also be closed
before acquisition. Windows-to-scope reachability is independent of Mac VPN access.
The web interface is separate from the driver's SCPI connection on port 4000.
SSH helper status reports its own run lock, not desktop MATLAB activity.

For instrument-free connectivity checks use main_test.m through the local
run-remote.sh --probe entry; this does not construct either driver. Before an
actual main_exp run, review the device/channel/configuration and expected output.

## Reading The Driver Code

Both files keep a one-line summary on the first comment line and then a long `%{ ... %}` block-comment payload covering:

- Physical channels, slot map, and connection strings.
- Constructor / lifecycle (open, configure, shutdown, destructor).
- Every public method's purpose and arguments.
- Output struct shapes (especially `B1500.fetchData()` and `MSO44.getWaveform()`).
- Pitfalls — destructor ramp-down, FastFrame caching, buffer sizes.

Skim just the payload with:

```bash
bash scripts/read-doc.sh +Drivers/B1500_Controller.m
bash scripts/read-doc.sh +Drivers/MSO44_Controller.m
```

For ordinary TestMode authoring, start here and avoid the PDFs. The MATLAB
driver payload is the compact project contract: what methods exist, what units
they expect, and what struct shapes they return.

## Vendor Programming PDFs

Two vendor manuals live next to the driver wrappers:

| PDF | Instrument | Use it when |
| --- | --- | --- |
| [B1500_doc.pdf](B1500_doc.pdf) | Keysight B1500A/B1505A/B1506A/B1507A Device Analyzer Series Programming Guide, 617 pages | You are changing or debugging low-level B1500 GPIB command strings, SMU/SPGU/ALWG setup, trigger behavior, output parsing, data formats, or B1500 error codes. |
| [MSO44_doc.pdf](MSO44_doc.pdf) | Tektronix 4/5/6 Series MSO Programmer Manual, 2091 pages, FW 2.8.x+ | You are changing or debugging MSO44 socket/SCPI commands, acquisition state, trigger/vertical/horizontal setup, FastFrame behavior, waveform transfer, binary `CURVe?` parsing, or status/error handling. |

Do not read these PDFs to learn how to call the existing project API. Read them
only when the compact driver docs are not enough, especially when:

- Adding a new public driver method that sends previously unused instrument commands.
- Verifying the exact syntax, argument order, units, ranges, or defaults for a command.
- Debugging an instrument-side error code, timeout, stale acquisition, bad waveform parse, or unexpected measurement format.
- Checking firmware/vendor behavior that is not obvious from the MATLAB wrapper.

### Token-Saving PDF Workflow

Never dump a whole PDF into context. Use metadata, table-of-contents pages, and
narrow page extraction:

```bash
# Check title and page count.
pdfinfo +Drivers/B1500_doc.pdf
pdfinfo +Drivers/MSO44_doc.pdf

# Read only the table of contents / front matter.
pdftotext -f 3 -l 12 +Drivers/B1500_doc.pdf -
pdftotext -f 3 -l 12 +Drivers/MSO44_doc.pdf -

# Search for a command or topic, then extract only the nearby pages.
pdftotext +Drivers/B1500_doc.pdf - | rg -n "AIT|FMT|ERR\\?"
pdftotext +Drivers/MSO44_doc.pdf - | rg -n "CURVe|WFMOutpre|FastFrame"

pdftotext -f <first_page> -l <last_page> +Drivers/B1500_doc.pdf -
pdftotext -f <first_page> -l <last_page> +Drivers/MSO44_doc.pdf -
```

If `pdfgrep` is available, prefer it for quick indexed searches:

```bash
pdfgrep -n "CURVe" +Drivers/MSO44_doc.pdf
pdfgrep -n "AIT" +Drivers/B1500_doc.pdf
```

After finding the relevant command, keep only the syntax, argument meanings,
query/response format, and error notes needed for the code change. Cross-check
the final implementation against the existing MATLAB wrapper before modifying a
TestMode.

## Channel / Slot Conventions

The codebase consistently maps channel-number aliases to terminal labels through the `.global` field of each TestMode's `default_param_list`:

```
.global = struct(S = 7, D = 6, G = 8, ...)   % example
```

SPGU channels are **1** and **102**; SMU channels run **3..10** (B1500 mainframe slots map: SMU 1→2, 2→6, 3→7, 4→8, 5→9 — see `main_exp.m`). Channel **0** is GNDU.

Unless you are specifically debugging instrument behavior, you should never call these driver methods directly from a script — write a TestMode and let `BaseMode.run()` orchestrate the lifecycle.

### Acquisition completion for long block pulses

`MSO44_Controller.waitForAcquisition(timeoutSeconds, expectedFrames)` polls
`ACQuire:STATE?` until single-sequence acquisition stops, then verifies
`ACQuire:NUMFRAMESACQuired?` (FastFrame) or `ACQuire:NUMACq?` (single frame).
`SampleTransient` uses this for `PulseTrainDescVBlock` before unloading: a
nonempty `DATa:SOUrce:AVAILable?` response alone does not prove that all new
frames finished. The legacy `waitForTrigger`/`waitForUnloading` APIs remain.
Block-based FindSteadyState also uses prepareBlockAcquisition and the explicit
completion/count check before downloading its real frames. Its saved results
retain setup, per-iteration wait, and failed-transfer diagnostics; it never
uses source availability alone as proof of a complete block capture.


### Actual timebase and waveform calibration

`setHorizontal` additionally returns the requested setup, actual record duration,
read-back delay center and capture start. `getWaveform` refreshes the instrument
record length before binary transfer and returns `waveformPreamble` with actual
length, sample interval/time origin and YMULT/YOFF/YZERO calibration. A cached
length is not treated as proof of actual transfer size. The adaptive block path
enables the final acquisition layout before negotiating this timebase and saves
both negotiated settings and actual transferred axes in its results.


`setHorizontal` uses floating-point scale/rate/position/delay with17 significant digits and
reads actual position when delay is off. The manual permits fractional position
percentages (NR3); delay mode forces50% and denotes the record center, so a
requested left edge is converted to center=start+5*actual_scale.
Analog `getWaveform` time coordinates include `WFMOutpre:PT_OFF?`:
`time[i]=(i-PT_OFF)*XINCR+XZERO` (zero-based i). XZERO alone is a sub-sample
trigger offset. The preamble saves `point_offset`, `xzero` and first-sample
`time_origin`. `waveformTimeAxis` exposes this conversion for offline tests.
The transfer selects the first requested frame before reading its preamble.


### B1500 measurement completion

`executeMeasurement(cmd,qry,timeoutSeconds)` temporarily applies an optional
wait budget, returns diagnostics and saves LastMeasurementWait; the previous
VISA timeout is restored on success/error. OPC sends ONE blocking *OPC? and
requires the exact ASCII1 response (vendor manual printed4-161/162); it does
not parse character bytes as a Boolean or blindly re-query after a failed read.
SPST uses numeric status with an explicit deadline when supplied; its legacy
no-budget behavior remains unbounded across polls, with the normal per-read
timeout. Failure wraps the original cause as B1500:MeasurementWaitFailed and
reports command, wait mode, elapsed/budget and last response. It does not queue
additional diagnostics behind a potentially pending response. IVSweep supplies
a scan-dependent budget and archives the diagnostics in the error result.
An optional constructor transport permits offline FakeVisa injection; default
construction still opens/reset the real instrument as before.


`setHorizontal(..., niceValues=true)` is used by adaptive block captures, including
full PulseParamServo preparation. It rounds requested seconds/div up to1-2-5,
reads the actual rate, programs an engineering HORizontal:RECOrdlength count
(Manual mode, vendor printed2-660), then re-queries actual scale/rate/length before
setting delay. requested.minimum_scale/scale/record_length/nice_values preserve
the selection. Four-argument legacy calls do not opt into this rounding.


### Repeated block trigger setup and incomplete-frame diagnostics

`prepareBlockAcquisition(expectedFrames)` is called after the final horizontal
negotiation and before any SPGU pulse. It selects AUX rising-edge Normal
triggering, saves the inherited trigger holdoff, requests `HOLDoff:BY TIMe` /
`HOLDoff:TIMe 0`, and reads the actual mode/time back. The actual read-back
holdoff participates in the repeated-shot interval, even if hardware clamps zero
to a positive minimum. Legacy/FSS calls to `setTriggerEdge` retain their existing
behavior; this explicit setup belongs to block SampleTransient only.

The method re-applies `HORizontal:FASTframe:COUNt` AFTER timebase changes and
checks real `STATE?`, `COUNt?` and `MAXFRames?` rather than trusting the cache.
A timebase change can silently turn FastFrame off. If the requested repeating
setup was previously enabled, the driver restores it once while stopped and
verifies the same timebase before checking frame capacity and arming.
The vendor manual (printed2-644) explicitly allows silently constraining COUNt
when record length limits capacity. A mismatch fails before pulses, with
requested/configured/maximum counts. `LastAcquisitionSetup` and child
`Results.acquisitionSetup` retain these readings plus old/new holdoff.

`waitForAcquisition` now returns diagnostics and saves `LastAcquisitionWait`:
expected/actual frames, last acquisition state, elapsed/budget, completion flag,
and a compact progress table `[seconds, frames, state]`. A running50/100 capture
raises AcquisitionTimeout with those counts; an already-stopped50/100 capture
raises IncompleteAcquisition. Block SampleTransient saves acquisitionWait and
acquisitionFailure BEFORE emergency cleanup. This is diagnostic reporting, not
an automatic rerun or acceptance of missing frames. The existing30s timeout is
still AFTER SPGU completion; increasing it cannot replace missed triggers.

`setHorizontal` now saves the actual position read-back in delay mode too.
The driver constructor optionally accepts a VISA-like transport for offline
protocol tests; normal construction still connects to the same scope.


Block trigger source read-back accepts both `AUX` and the vendor's full
`AUXILIARY` (`AUXiliary`, printed2-1859); mode accepts `NORM`/`NORMAL`.
Comparison ignores case and surrounding whitespace but still rejects other
sources/modes. The previous exact `AUX` comparison wrongly rejected full legal
replies. Setup logs and errors now print the exact source/mode values, retained
in acquisitionSetup, so a genuine configuration failure is distinguishable.

### Verified binary waveform downloads

`getWaveform` downloads each distinct stored FastFrame with its own
`DATa:FRAMESTARt n;FRAMESTOP n` / `CURVe?` query. It preserves requested column
order and duplicates, including summary index0. This reads existing scope memory;
it never restarts acquisition or sends another pulse. For100 x125000-point
captures, each response contains250kB rather than queuing a25MB batch.

The driver reasserts signed little-endian encoding and two-byte width, validates
the definite-length IEEE block header against exactly2*actual_record_length,
reads numeric uint8 payload in at most16KiB pieces (embedded LF is ordinary data),
checks the final LF/CRLF, then converts a complete payload to int16. The temporary
per-frame response budget is ceil(max(previous transport timeout,120s)); the original
timeout is restored on all exits. During reads, remaining timeout is rounded UP
to whole seconds and assigned only when it changes. Passing fractional values
such as119.9994 repeatedly causes VISA quantization warnings on the Windows
driver. Elapsed time is checked before AND after each read; a blocking call may
overrun the budget by less than1s, and an expired response is rejected.
Payload/terminator calls have a separate10s maximum read timeout within that
overall budget. A positive short read is appended and the SAME response is read
again, without another CURVe?/flush. Empty reads still abort. This prevents a
single stalled250kB read from consuming all120s before partial bytes can be used.
The default connection is now MATLAB native tcpclient with transfer delay disabled.
The reader polls NumBytesAvailable and requests only bytes already buffered,
waiting under the overall frame deadline when no bytes are available. Remote
R2026b VISA rejects that property's getter. Injected transports without a usable
availability property retain bounded blocking reads. Bench VISA transfers stalled
even with16KiB requests; native TCP available-byte reads passed300 stored-frame
transfers in forward/reverse/repeated order, with identical repeated frames.
No new acquisition was used to establish this comparison.
Constructor preserveData=true skips *CLS/CLEAR; getWaveform refreshes hardware
FastFrame state/count, allowing the real driver to verify existing data without
changing acquisition settings. Normal experiment construction still clears data.
Cleanup drains only currently buffered TCP bytes and sends no display command
after an incomplete binary response; it closes that connection instead.
The manual's CURVe? note (printed2-456) warns that asynchronous transfers
can take seconds and that another command can interrupt a pending response.
This replaces the old5s readbinblock loop and its blind flush/re-query retries.

A malformed/short/expired reply raises `MSO44:WaveformTransferFailed` once,
including channel/frame, phase, expected/declared/received payload bytes and
elapsed/budget. `LastWaveformTransfer` retains these diagnostics on failure.
Abort/reconnect after a failed binary reply; it is not safe to queue queries
behind unread data. Successful output adds `waveformTransfer` (requested frames,
query count, bytes per frame, read chunk size and timeout); calibration/time axes
are unchanged. Offline transport tests cover the full100 x125000 transfer,
fragmentation, embedded LF, reordered/duplicate/summary frames and corrupt replies.

Binary frame selection now waits for `*OPC?` before `CURVe?`. Native TCP also
records stopped FastFrame state, count, record length and ALL real timestamps.
After a binary transfer failure it closes the socket, reconnects without
`CLEAR`, and allows one complete download only when that entire capture identity
is unchanged. A changed capture or second failure aborts; it never re-arms or
re-fires. `waveformTransfer.readRecovery` retains both failure and identity proof.
Injected/offline transports retain single-attempt behavior unless a reconnect
factory is supplied explicitly. See driver payload for the complete contract.

Block paths call `armBlockAcquisition` before any SPGU output and require both
ACQUIRE=1 and TRIGGER:STATE=READY. ARMED still means pretrigger RAM is filling
(vendor manual printed2-1896). The default readiness budget scales with the
actual record duration, allowing long records to prefill. Failure stops the
scope and propagates before pulses; LastAcquisitionArm/acquisitionArm retain
progress. Legacy `start()` remains unchanged. Completion polling now waits for
BOTH stopped state and the full frame count within its existing budget, so a
lagging stopped counter can catch up without another acquisition. A persistently
short count still fails and never causes an automatic pulse retry.

SCPI control queries report the command and the original I/O failure. Failed
queries abort without draining an unknown reply or recursively sending commands.
Exact stopped-capture recovery still applies to waveform payload failures.

The per-frame selection *OPC? uses the regular control timeout. The longer
binary read timeout applies from CURVe? onward. Recovery still requires the
identical stopped capture before reading it again.
For frames up to 250,000 bytes, the first binary block header has a 15-second
minimum budget, extended by a larger configured transport timeout. The
full payload retains its existing transfer budget.

If the replacement connection leaves the capture identity incomplete and
every received field matches, the driver can verify the full identity on one
additional connection. It retries the waveform transfer only after a complete
match, at most once, and stops on any verified identity mismatch.

If a FastFrame state query loses its reply, or confirms stopped before a count
query loses its reply, the native driver can reconnect once without arming the scope. It
requires a READY result from this arm, matching count and record length, every
frame timestamp in order, and a capture different from the previous verified
one. The identity is read back twice and pinned until waveform transfer.

Block trigger setup runs before arming. If a SCPI query loses its reply, the
driver closes the ambiguous connection and verifies the MSO44 identity, stopped
state and negotiated record length on a new connection before repeating the
trigger setup once. Read-back still includes holdoff, trigger source/mode, and
FastFrame capacity. The setup never starts acquisition.
Vertical scale read-back can also reconnect and verify the scope identity and
stopped state. FastFrame memory repartitioning can change the record length
before the next horizontal negotiation, so this scale-only read does not
compare it with the previous cache. Trigger setup and arming still check the
negotiated length.

If a trigger-state poll loses its reply after arming and before pulses, the
driver can verify the existing acquisition is still armed on a new
connection. It waits for READY there without issuing another START.
