import XCTest

// The device runner's one UI test (HE-158, B-HOST-1): it launches the app and waits for the run to end, nothing
// else. The report goes to the device log between its console markers (`DeviceRunReport.consoleLines`), where
// `scripts/device-run` takes it from; this test only says that the run reached its end. The two identifiers are
// `DeviceRunReport.consoleEnd` and the shell's `RunnerModel.faultIdentifier`, and E-BENCH-5's test holds them equal.

final class RunnerUITests: XCTestCase {
    static let end = "HEARTH-DEVICE-RUN-END"
    static let fault = "HEARTH-DEVICE-RUN-FAULT"
    /// The sort pass of 600 frames, 2 s of warm-up and 60 s of measurement take about 3.5 minutes on the floor
    /// device; the limit leaves room for a slower iPad and a launch that waits.
    static let limit: TimeInterval = 15 * 60

    @MainActor
    func testTheRunReachesItsEnd() throws {
        let app = XCUIApplication()
        app.launch()
        let status = app.staticTexts.matching(NSPredicate(format: "identifier IN %@", [Self.end, Self.fault])).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: Self.limit), "the run did not end within \(Int(Self.limit)) s")
        XCTAssertEqual(status.identifier, Self.end, status.label)
    }
}
