# The device run report

`hearth.device-run`, version 3 (HE-133, E-BENCH-4; version 2 since HE-162, version 3 since HE-177). What one run of the device runner
measured and how it compares with the budgets: written by `DeviceRunReport.encoded()`, which `Apps/DeviceRunner`
saves as `device-run.json` in its Documents folder and logs to the console. The owner reads it, and the numbers of
the device rows (D-WAVE-1..3) are taken from it; `scripts/device-run` (HE-158) brings it back from a TestingBot
device and reads only its `format`, `version`, `device`, `evidence` and `checks`, to check and print them. It
accepts version 3 only.

Version 1 checked D-PACE-1 on the intervals of the display link's target times, which at a steady rate are
multiples of the refresh period and never show a frame that reached the glass late (pitfall 2.11,
`docs/research/engine-pitfalls.md`). Version 2 checks it on presented intervals, adds `presentedIntervalMs` and
`presentsDropped`, renames `intervalMs` to `tickIntervalMs`, and reports the target intervals as the ticks they
skipped. A version 1 report's D-PACE-1 line is not evidence for the presented measure.

Version 2 held D-HITCH-1 to the target intervals alone ("link ticks skipped"), so up to 1% of a run's frames late
on the glass or never presented left every check `within` (the p99 of 3600 intervals is rank 3564). Version 3
(HE-177) adds the checks "presented intervals over 1.5x target" and "presents dropped", both D-HITCH-1, limit 0; no
key of the file changed. A version 2 report carries no hitch verdict on the glass and is not evidence for it.

On the console (E-BENCH-5) the report is `DeviceRunReport.consoleLines`: a line `HEARTH-DEVICE-RUN-BEGIN`, each
line of the bytes behind `HEARTH-DEVICE-RUN| `, and a line `HEARTH-DEVICE-RUN-END`. A log may put anything before
each line and lines of other processes between them; `scripts/device-run extract` takes the text after the tag of
every tagged line between the two markers, joins them with newlines and ends them with one, which is the file's
bytes. A log with two reports, or one cut off before its end marker, gives none.

Carried (E-BENCH-8, HE-176) the report is `DeviceRunReport.carrierMessage`, one line: `HEARTH-DEVICE-RUN-BEGIN`, a
space, the standard base64 of the bytes, a space, `HEARTH-DEVICE-RUN-END`. The runner's UI test fails its carrier
test with that line, so it comes back in TestingBot's JUnit report; `scripts/device-run` decodes it there or in a
log, whatever stands before and after it on its line. The same report carried and on the console is one.

The bytes are the scene file's JSON spelling: keys sorted by their UTF-8 bytes, two-space indent, a container that
is empty or holds only scalars on one line. One run is one sequence of bytes. It holds no date. Times are
milliseconds.

| Key | Type | Meaning |
|---|---|---|
| `format` | string | `hearth.device-run` |
| `version` | integer | `3` |
| `evidence` | boolean | Derived: `device.floor` and `display.finished`. Only a report with `true` is a measurement of the device rows; any other is a rehearsal, whatever its numbers |
| `device` | object | `model` (the model identifier, `hw.machine`), `gpu` (the Metal device's name), `system` (the system's version as it words it), `floor` (the model is `iPad12,1` or `iPad12,2`, the iPad (9th gen) of D2) |
| `scene` | object | `name`, `frames` (frames of the trace), `ticksPerSecond`, `fullestSortables` (the most movers one frame holds) |
| `display` | object | The run on the display. `finished` (it reached its duration), `frames` (frames described after the warm-up), `framesRefused`, `framesUnderRate` (frames presented while the loop's content rate preferred under 60), `presentsDropped` (frames built after the warm-up that the display reported never presented), `targetIntervalMs` (1000 / 60), `presentedIntervalMs`, `tickIntervalMs` and `cpuMs`: a summary or `null`; `gpuMs`: the GPU time per frame (HE-187), a summary or `null`; `cpuPhases`: the CPU samples broken down by phase (HE-182), or `null`; `lateFrames`: the presented intervals over 1.5x target, each attributed (HE-183), or `null` |
| `sort` | object | The sort pass. `timeMs`: a summary or `null`; `pairTestsMax`: the most box pairs one frame's sort tested; `paced`: the same frames sorted once per frame of the warm-up, in the loop (HE-186), or `null` |
| `memory` | object | `textureBytes` (resident bytes of the loop's texture library at the end, or `null`), `footprintBytes` (`phys_footprint` at the end, or `null`) |
| `checks` | array | One per budget, in a fixed order: `id` (the device row), `measure`, `value` (or `null`), `limit` (the most the value may be), `unit`, `source` (the catalogue row or decision the limit is quoted from), `verdict` |

A summary is `count`, `p50`, `p99` and `max` of the samples, by nearest rank: the sample of rank ceil(count / 2),
of rank ceil(99 x count / 100), and the largest. A measure without samples is `null`.

`presentedIntervalMs` summarises the differences of consecutive frames' `presentedTime`, the time the display
reports each reached the glass: one per frame built after the warm-up and reported on the glass while the run
measured, from the frame last on the glass before it (a warm-up frame's time starts the first). A dropped present
is counted in `presentsDropped` and the next interval spans it. Presents reported after the run finished (the last
frames in flight) are not waited for. `tickIntervalMs` summarises the differences of consecutive frames' engine
times (the display link's targets); `cpuMs` the time from the end of a frame's description to `onPresented`, which
the loop calls once the frame is committed, on the stopwatch the host injects.

`cpuPhases` (HE-182, E-BENCH-10) breaks `cpuMs` down. The frame path tells the run each point it passes, and the
run reads its stopwatch there; the engine reads no clock. The seven phases, in order: `prepare` (from the end of
the description to the sprite sort: the submit's checks, the pinned texture table, the ground and the quads
planned), `sort` (the sprite sort, the box sort and its cache), `sprites` (the rest of the plan: the sprites'
layers, the bars, the batches, the texture use recorded), `instances` (the instances written into the frame's
buffer), `encode` (the command buffer made and the plan encoded), `commit` (the present added and the command
buffer committed) and `loop` (from the commit to `onPresented`: the submitter's tail and the loop's bookkeeping).
A frame is broken down only when it passed every point in order and no reading is below the one before; its
seven phases then add up to its `cpuMs` sample, and a frame that is not keeps its sample and has no phase. The
object holds `frames` (the frames broken down), `ms` (per phase by its name, a summary of its samples or `null`)
and `slowest`: the frames whose total is at or above the totals' p99 by nearest rank, `frames` (at least one) and
`meanMs` (per phase, its mean over them), or `null` when a total is not finite. The p99 of a phase alone does not
say what the frames at the p99 are made of; `slowest` does. `cpuPhases` is `null` when no frame was broken down.
It changes no check, so the version stays 3: a version 3 report without the key is from a runner before HE-182.

`lateFrames` (HE-183, E-BENCH-11) says what each late frame on the glass coincided with. A frame is late when its
presented interval is over 1.5x target: the frames the check "presented intervals over 1.5x target" counts. For
every frame that ends a presented interval the run keeps its lag, its `presentedTime` less its engine time: the
time from its link target (the display link's target presentation time) to the glass, plus one constant of the run,
since engine time starts at the loop's start and not at host time. Less the median lag of every such frame (nearest
rank) the constant cancels. Each late frame gets one cause, the first that holds: `dropped` (a present was dropped
since the frame on the glass before it, so the interval spans the drop), `linkSkipped` (its target came more than
1.5x target after that of the frame described before it: the link skipped a tick and the frame was built late),
`lateToGlass` (its lag is more than half a target interval above the median: built for an on-time target, it
reached the glass late, so the frame path after its target, the CPU, the GPU, the drawable or the present, missed
the deadline), else `unattributed`. The object holds `frames` (the late frames), `causes` (each of the four by its
name, 0 included; they add up to `frames`), `lagMs` (a summary of every such frame's lag less the median, so its
`p50` is 0), `cpuMs` (a summary of the late frames' `cpuMs` samples, `null` when none has one) and `listed`: the
first 32 late frames in the order the display reported them, each `atMs` (from the run's first frame, warm-up
included, to its target), `cause`, `cpuMs`, `lagMs` (less the median), `presentedMs` (its presented interval) and
`tickMs` (its target interval), a value the run does not have `null`. The counts are whole; the list is a sample
that keeps the report one short line when carried. `lateFrames` is `null` without a presented interval. It changes
no check, so the version stays 3: a version 3 report without the key is from a runner before HE-183.

`gpuMs` (HE-187, E-BENCH-13) summarises the GPU time of each frame built after the warm-up whose command buffer
completed while the run measured: the buffer's `gpuEndTime` less its `gpuStartTime`, the times Metal reports for it,
in milliseconds; a frame the display never presented included. A reading with a time not finite, a start of 0
(Metal has no times for the buffer) or an end below the start gives none; a failed buffer gives none. `lateFrames`
then holds `gpuMs` too, the summary of the late frames' GPU times (`null` when none has one), and each listed frame
`gpuMs` (its GPU time) and `gpuEndMs`: its `gpuEndTime` less its engine time, less the median of that over every
frame that ends a presented interval and has one. Like `lagMs`, it is measured from the frame's link target and the
run's constant cancels in the median, so the two read on one scale: how much later than the run's usual frame the
GPU finished it, and how much later it reached the glass. A late frame whose `gpuEndMs` is near 0 while its `lagMs`
is a period or more was late after the GPU (the drawable, the present, the display); one whose `gpuEndMs` moved with
its `lagMs` was late on the GPU, by its own work when its `gpuMs` grew too, or waiting for a GPU busy with other work
when it did not. That `gpuEndTime`, `presentedTime` and the link's target share the host time base is taken from
Apple's documentation of the three and is not confirmed on a device. A value the run does not have is `null`. The
keys change no check, so the version stays 3: a version 3 report without them is from a runner before HE-187.

`sort.paced` (HE-186, E-BENCH-12) is the sort pass's sort in the loop's rhythm. The sort pass sorts frame k of the
playback (at k / 60 s) for k from 0, back to back, before any loop exists. In the warm-up, the k-th frame the loop asks
for, while k is below the pass's frame count, also sorts the pass's frame k alone, timed on the same stopwatch, on the
loop's thread and right before the loop plans its own frame; nothing else of the warm-up is timed, and no measured
frame sorts. The object holds `timeMs` (a summary of those samples) and `passTimeMs` (a summary of the sort pass's
first samples, as many as there are paced ones: the same frames sorted back to back, or `null` without a pass). The
two side by side say whether the sort costs more in the loop than on its own for its code or for the state of the
thread that runs it. `paced` is `null` without a paced sample (no warm-up, a pass of no frames). It changes no check,
so the version stays 3: a version 3 report without the key is from a runner before HE-186.

A `verdict` is `within` (the value is at most the limit), `over`, or `notMeasured` (no value; never read as
within). The checks:

| `id` | `measure` | `limit` | `source` |
|---|---|---|---|
| D-WAVE-1 | presented interval deviation from target, p99 | 1 ms | D-PACE-1 |
| D-WAVE-1 | presented intervals over 1.5x target | 0 frames | D-HITCH-1 |
| D-WAVE-1 | presents dropped | 0 presents | D-HITCH-1 |
| D-WAVE-1 | link ticks skipped | 0 ticks | D-HITCH-1 |
| D-WAVE-1 | CPU per frame, p99 | 2 ms | D-GPU-1 |
| D-WAVE-1 | frames refused | 0 frames | D-WAVE-1 |
| D-WAVE-1 | frames presented under 60 | 0 frames | D3 |
| D-WAVE-2 | sort per frame, p99 | 1 ms | D-SORT-1 |
| D-WAVE-3 | resident texture bytes | 64000000 bytes | D-MEM-1 |

The D-PACE-1 check is the p99 of the presented intervals' distance from the target, either side. "Presented
intervals over 1.5x target" counts the presented intervals longer than 1.5x target, one each however long; it has
no value without presented intervals. "Presents dropped" is `display.presentsDropped`, without a value for a run
of no frames. The interval after a dropped present spans it, so a drop counts in both when that interval is over
1.5x target. "Link ticks skipped" counts, for each target interval over 1.5x target, the periods it spans (to the nearest) less one; it has
no value without target intervals.
