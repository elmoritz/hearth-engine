# DeviceRunner

The device runner (HE-133, D25 consequence 4): an iOS app that plays the pinned peak-wave trace under continuous
motion on a frame loop and reports frame intervals, CPU time per frame, sort time and texture memory against the
budgets of D3 and D10. It measures the device rows D-WAVE-1, D-WAVE-2 and D-WAVE-3 of `docs/TestCatalogue.md`.
The benchmark suite of #13 grows from it.

The app is a shell. Everything that decides a number is in `Sources/HearthHarness/Device/` and is tested on the Mac
(E-BENCH-1..4). The shell (`App/RunnerApp.swift`) hosts a `CAMetalLayer`, forwards layout and scene phase, injects
the stopwatch (the one clock read of the runner; the engine and the harness read none) and writes the report. The
project names the package by a local reference (`../..`) and bundles `Tests/HearthEngineTests/Traces/peak-wave.json`
by reference, so there is one copy of the trace. The gate's `ios` step builds the project for generic iOS,
unsigned (B-HOST-1); nothing on the Mac runs it.

## A measurement

1. Open `DeviceRunner.xcodeproj`, choose a development team for the `DeviceRunner` target (the project names none).
2. Choose the iPad (9th generation) as the destination and run the `DeviceRunner` scheme. It runs the Release
   configuration.
3. Leave the device alone: Low Power Mode off, not hot, no touch. The app times the sort (600 frames of the
   playback, before anything is drawn), warms up for 2 seconds and measures for 60.
4. The report is then on screen, in the console, and in the app's Documents folder as `device-run.json` (the Files
   app, or the app's container in Xcode's Devices window). Its format is `docs/schema/device-run.md`.

Only a report with `"evidence": true` is the measurement: a finished run on `iPad12,1` or `iPad12,2`. A run in the
Simulator, on a Mac or on another iPad is a rehearsal, whatever its numbers. A check that is `over` is a finding
for D25 consequence 4, not a defect of the runner; a check that is `notMeasured` is never read as within.

The sheets the movers are drawn with are placeholders made in code, so the texture bytes bound the runner and not
a game's art.
