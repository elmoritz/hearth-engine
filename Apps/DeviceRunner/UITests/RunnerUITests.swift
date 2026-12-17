import XCTest

// The device runner's UI test (HE-158, HE-176; B-HOST-1, E-BENCH-8). The measuring test launches the app and
// waits for the run to end; its pass or fail is the run's. Once the status names the end marker it keeps the
// status's accessibility value, the report's carrier line (`DeviceRunReport.carrierMessage`), and the carrier test
// fails with that line on purpose, so the report comes back in TestingBot's JUnit report, where
// `scripts/device-run` decodes it and judges the measuring test apart. XCTest runs a class's tests in alphabetical
// order in one process: the Z puts the carrier last. The two identifiers are `DeviceRunReport.consoleEnd` and the
// shell's `RunnerModel.faultIdentifier`, and E-BENCH-5's test holds them equal.
//
// The measured window carries no load of the test (HE-164, D-WAVE-1): XCUITest answers every query, a wait
// included, by accessibility snapshots the app serves on its main thread, the thread of the frame loop and of the
// CPU sample. So the measuring test makes no query from the launch until a sleep that covers the sort pass, the
// warm-up and the measured seconds has ended; a run that has not ended by then fails it, its window may have been
// polled. The launch itself waits for the app to idle, which can reach into the unmeasured sort pass or warm-up.

final class RunnerUITests: XCTestCase {
    static let end = "HEARTH-DEVICE-RUN-END"
    static let fault = "HEARTH-DEVICE-RUN-FAULT"
    /// The run's known length after its sort pass: 2 s of warm-up and 60 s measured, `DeviceRun.Configuration`'s
    /// defaults, which the shell runs (B-HOST-1's test holds them equal).
    static let run: TimeInterval = 2 + 60
    /// The margin for the launch, the sheets' load and the sort pass of 600 frames, 0.6 s at D-WAVE-2's 1 ms
    /// budget: two minutes, so a sort pass 200 times over its budget still ends inside the sleep (HE-164).
    static let margin: TimeInterval = 120
    /// How long the measuring test sleeps after the launch before its first query.
    static let silence = run + margin
    /// The sort pass, the warm-up and the measurement take a few minutes on the floor device; the limit leaves room
    /// for a slower iPad and a launch that waits.
    static let limit: TimeInterval = 15 * 60
    /// The carrier line the measuring test read after the run ended, for the carrier test.
    @MainActor static var carried: String?

    @MainActor
    func testTheRunReachesItsEnd() throws {
        let app = XCUIApplication()
        app.launch()
        Thread.sleep(forTimeInterval: Self.silence)
        let status = app.staticTexts.matching(NSPredicate(format: "identifier IN %@", [Self.end, Self.fault])).firstMatch
        let ended = status.exists
        XCTAssertTrue(
            ended || status.waitForExistence(timeout: Self.limit - Self.silence), "the run did not end within \(Int(Self.limit)) s")
        if status.identifier == Self.end, let line = status.value as? String, !line.isEmpty {
            Self.carried = line
        }
        XCTAssertEqual(status.identifier, Self.end, status.label)
        XCTAssertTrue(ended, "the run had not ended after \(Int(Self.silence)) s of silence: the test's queries may have fallen in the measured window")
    }

    @MainActor
    func testZCarriesTheReport() throws {
        XCTFail(Self.carried ?? "no report to carry: the measuring test read none")
    }
}
