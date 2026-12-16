# DeviceRunner

The device runner (HE-133, D25 consequence 4): an iOS app that plays the pinned peak-wave trace under continuous
motion on a frame loop and reports frame intervals, CPU time per frame, sort time and texture memory against the
budgets of D3 and D10. It measures the device rows D-WAVE-1, D-WAVE-2 and D-WAVE-3 of `docs/TestCatalogue.md`.
The benchmark suite of #13 grows from it.

The app is a shell. Everything that decides a number is in `Sources/HearthHarness/Device/` and is tested on the Mac
(E-BENCH-1..4). The shell (`App/RunnerApp.swift`) hosts a `CAMetalLayer`, forwards layout and scene phase, injects
the stopwatch (the one clock read of the runner; the engine and the harness read none) and writes the report. The
project names the package by a local reference (`../..`) and bundles `Tests/HearthEngineTests/Traces/peak-wave.json`
by reference, so there is one copy of the trace. Its UI test (`UITests/RunnerUITests.swift`, HE-158) launches the
app and waits for the run to end, nothing else. The gate's `ios` step builds the scheme for testing (the app and
the UI test) for generic iOS, unsigned (B-HOST-1); nothing on the Mac runs it.

## A measurement

1. Open `DeviceRunner.xcodeproj`, choose a development team for the `DeviceRunner` target (the project names none).
2. Choose the iPad (9th generation) as the destination and run the `DeviceRunner` scheme. It runs the Release
   configuration.
3. Leave the device alone: Low Power Mode off, not hot, no touch. The app times the sort (600 frames of the
   playback, before anything is drawn), warms up for 2 seconds and measures for 60.
4. The report is then on screen, in the console (between the lines `HEARTH-DEVICE-RUN-BEGIN` and
   `HEARTH-DEVICE-RUN-END`, each of its lines behind `HEARTH-DEVICE-RUN| `), and in the app's Documents folder as
   `device-run.json` (the Files app, or the app's container in Xcode's Devices window). Its format is
   `docs/schema/device-run.md`. A console saved to a file gives the report back with
   `scripts/device-run extract <the file>`.

On TestingBot instead of a device on the desk (HE-158), from the repository's root:

1. `~/.testingbot` holds one line `KEY:SECRET` of the TestingBot account and has mode 600 (`chmod 600 ~/.testingbot`).
   The script reads it and nothing else for credentials, hands them to `curl` on its stdin and masks them in
   everything it prints and writes.
2. `scripts/device-run run`. It asks TestingBot for an available iPad (9th generation) and stops, before building,
   when there is none; `scripts/device-run run --rehearsal` then runs on another real iPad, and that report says
   `"evidence": false`. It builds the scheme for testing in Release for the device, unsigned for TestingBot to
   re-sign (`--team <id>` builds it signed by that development team instead), uploads the app and the UI test
   runner, starts the XCUITest (it launches the app and waits for the end), polls every 15 seconds for 30 minutes
   at most, and fetches the device log.
3. The report and the log are then in `.build/device-runs/<UTC time>/` as `device-run.json` and `console.log`, and
   the script prints the device, `evidence`, every check and how long it took. Exit `1` is a refusal before
   anything was uploaded or a build that failed, `2` TestingBot or the network (the line names the step).

The script reaches the network, so the gate never runs it; the gate runs its `--self-test`, which calls nothing.
`scripts/device-run pick <devices.json>` shows what it would pick from a saved device list.

Only a report with `"evidence": true` is the measurement: a finished run on `iPad12,1` or `iPad12,2`. A run in the
Simulator, on a Mac or on another iPad is a rehearsal, whatever its numbers. A check that is `over` is a finding
for D25 consequence 4, not a defect of the runner; a check that is `notMeasured` is never read as within.

The sheets the movers are drawn with are placeholders made in code, so the texture bytes bound the runner and not
a game's art.
