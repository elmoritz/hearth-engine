import XCTest

// The device runner's UI test (HE-158, HE-176; B-HOST-1, E-BENCH-8). The measuring test launches the app and
// waits for the run to end; its pass or fail is the run's. Once the status names the end marker it keeps the
// status's accessibility value, the report's carrier line (`DeviceRunReport.carrierMessage`), and the carrier test
// fails with that line on purpose, so the report comes back in TestingBot's JUnit report, where
// `scripts/device-run` decodes it and judges the measuring test apart. XCTest runs a class's tests in alphabetical
// order in one process: the Z puts the carrier last. The two identifiers are `DeviceRunReport.consoleEnd` and the
// shell's `RunnerModel.faultIdentifier`, and E-BENCH-5's test holds them equal.

final class RunnerUITests: XCTestCase {
    static let end = "HEARTH-DEVICE-RUN-END"
    static let fault = "HEARTH-DEVICE-RUN-FAULT"
    /// The sort pass of 600 frames, 2 s of warm-up and 60 s of measurement take about 3.5 minutes on the floor
    /// device; the limit leaves room for a slower iPad and a launch that waits.
    static let limit: TimeInterval = 15 * 60
    /// The carrier line the measuring test read after the run ended, for the carrier test.
    @MainActor static var carried: String?

    @MainActor
    func testTheRunReachesItsEnd() throws {
        let app = XCUIApplication()
        app.launch()
        let status = app.staticTexts.matching(NSPredicate(format: "identifier IN %@", [Self.end, Self.fault])).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: Self.limit), "the run did not end within \(Int(Self.limit)) s")
        if status.identifier == Self.end, let line = status.value as? String, !line.isEmpty {
            Self.carried = line
        }
        XCTAssertEqual(status.identifier, Self.end, status.label)
    }

    @MainActor
    func testZCarriesTheReport() throws {
        XCTFail(Self.carried ?? "no report to carry: the measuring test read none")
    }
}
