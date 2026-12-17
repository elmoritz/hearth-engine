# DeviceRunner

The device runner (HE-133, D25 consequence 4): an iOS app that plays the pinned peak-wave trace under continuous
motion on a frame loop and reports frame intervals (on the glass, by `presentedTime`, and between the link's
targets; HE-162), CPU time per frame, sort time and texture memory against the
budgets of D3 and D10. It measures the device rows D-WAVE-1, D-WAVE-2 and D-WAVE-3 of `docs/TestCatalogue.md`.
The benchmark suite of #13 grows from it.

The app is a shell. Everything that decides a number is in `Sources/HearthHarness/Device/` and is tested on the Mac
(E-BENCH-1..4). The shell (`App/RunnerApp.swift`) hosts a `CAMetalLayer`, forwards layout and scene phase, injects
the stopwatch (the one clock read of the runner; the engine and the harness read none) and writes the report. The
project names the package by a local reference (`../..`) and bundles `Tests/HearthEngineTests/Traces/peak-wave.json`
by reference, so there is one copy of the trace. Its UI test (`UITests/RunnerUITests.swift`, HE-158, HE-176) has
two tests: the measuring test launches the app and waits for the run to end, and then keeps the report's carrier
line, the status's accessibility value; the carrier test, last in XCTest's alphabetical order, fails on purpose
with that line, so the report comes back in TestingBot's JUnit report (E-BENCH-8). The gate's `ios` step builds the
scheme for testing (the app and the UI test) for generic iOS, unsigned (B-HOST-1); nothing on the Mac runs it.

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

On TestingBot instead of a device on the desk (HE-158, HE-176), from the repository's root:

1. `~/.testingbot` holds one line `KEY:SECRET` of the TestingBot account and has mode 600 (`chmod 600 ~/.testingbot`).
   The script reads it and nothing else for credentials, hands them to `curl` on its stdin and masks them in
   everything it prints and writes.
2. `scripts/device-run run`. The runner installs only on its OS floor, the project's deployment target
   (`IPHONEOS_DEPLOYMENT_TARGET`, iOS 26.4 today, the package's `.iOS("26.4")`), which the script reads from the
   project file at run time. It asks TestingBot for an available iPad (9th generation) on that iOS version or later
   and stops, before building, when there is none, naming each iPad (9th generation) offered and the best rehearsal
   candidate with its model, iOS version and availability; `scripts/device-run run --rehearsal` then runs on another
   real iPad on the OS floor, and that report says `"evidence": false`. A floor device below the OS floor is the
   owner's decision (D2), never a reason to lower the target. It builds the scheme for testing in Release for the device, unsigned for TestingBot to
   re-sign (`--team <id>` builds it signed by that development team instead), uploads the app as an ipa and then
   the UI test runner as a zip to the app's project, starts the XCUITest on the picked iPad by its exact name, and
   polls each run every 15 seconds for 30 minutes at most. Video is off by default (HE-181): TestingBot records and
   streams the screen of every run unless told not to, which loads the device being measured, so the start asks
   for no recording (`"tb:options": {"screenrecorder": false}`, the option TestingBot documents for its Appium and
   Selenium sessions; its XCUITest guide names no switch). `--video` starts without that option, with the
   recording. A start TestingBot refuses while it carries the option ends saying so, and is not retried without
   it; at that limit it stops every run still going, so a hung
   test spends no more device minutes, and says so. A run TestingBot reports `FAILED` is expected: the carrier
   test fails on purpose.
3. For each run it reads the logs of its session, when TestingBot names any, and its JUnit report. TestingBot
   serves the logs gzip-compressed: a gzip log is decompressed, anything else is kept as it came. The report is
   taken from the logs when they hold exactly one, else from the carrier test's failure in the JUnit report; the
   measuring test's pass or fail is read from the JUnit report on its own. A run whose answer says the app did not
   install, or a JUnit report with no test case, ends saying that no test ran and naming the files saved.
4. The report is then in `.build/device-runs/<UTC time>/` as `device-run.json`, beside the sources it was read
   from (`log-<where>.txt` per log, named by where the session's answer named it, and `junit-<run id>.xml`), and
   the script prints the device, the source, `evidence`, every check and how long it took. Whether the recording
   was off is checked there: the script prints, and writes to `video.txt` in the same folder, `video: none` when
   no answer of a run or its session names a video, or `video: recorded` and a line `video named by:` saying
   which answer and key named one (never its URL). A counted run reads `video: none`; one that reads `recorded`
   without `--video` means TestingBot recorded anyway, and the run's session page on TestingBot shows the
   recording. Exit `0` means a report
   came back and the measuring test passed; `1` is a refusal before anything was uploaded or a build that failed;
   `2` is TestingBot or the network, no test ran, a measuring test that failed (its report is still written when
   one came back), or no report (the line names the step). A saved JUnit report or log, gzip or not, gives the
   report back with `scripts/device-run extract <the file>`.

Which of TestingBot's answers the script reads as documented and which stay assumptions (the runner upload's and
the start's answers, the session key, the logs of an XCUITest session, the order XCTest runs the two tests in, the
words of a failed install, that the XCUITest start reads the screen recorder option and where an answer names a
video) is in the script's header, A1 to A9.

The script reaches the network, so the gate never runs it; the gate runs its `--self-test`, which calls nothing.
`scripts/device-run pick <devices.json>` shows what it would pick from a saved device list.

Only a report with `"evidence": true` is the measurement: a finished run on `iPad12,1` or `iPad12,2`. A run in the
Simulator, on a Mac or on another iPad is a rehearsal, whatever its numbers. A check that is `over` is a finding
for D25 consequence 4, not a defect of the runner; a check that is `notMeasured` is never read as within.

The sheets the movers are drawn with are placeholders made in code, so the texture bytes bound the runner and not
a game's art.
