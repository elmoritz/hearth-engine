#if os(macOS)
import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// E-BENCH-8: the report comes back as the carrier test's failure, base64 between the console markers on one line,
/// and `scripts/device-run` decodes it from a log or a JUnit report (HE-176). No network: `extract` reads files,
/// and `run` talks to the stand-in curl of `DeviceRunStandIn`.
@Suite struct DeviceRunCarrierTests {
    typealias Folder = DeviceRunConsoleTests.Folder

    static let report = DeviceRunConsoleTests.report()
    static let other = DeviceRunConsoleTests.report(cpu: [1.5, 0.5, 1.25, 0.25])

    // MARK: happy

    @Test func `E-BENCH-8 the carrier is one line of the markers around the base64 of the encoded report`() throws {
        let line = Self.report.carrierMessage
        let parts = line.split(separator: " ", omittingEmptySubsequences: false).map(String.init)

        #expect(parts.count == 3)
        #expect(parts.first == DeviceRunReport.consoleBegin)
        #expect(parts.last == DeviceRunReport.consoleEnd)
        #expect(!line.contains("\n") && !line.contains("\r"))
        let data = try #require(Data(base64Encoded: parts[1]))
        #expect(data == Self.report.encoded())
        // Two reports are two lines; the same report is the same line.
        #expect(Self.other.carrierMessage != line)
        #expect(DeviceRunConsoleTests.report().carrierMessage == line)
    }

    @Test func `E-BENCH-8 extract gives back the encoded bytes from a carried line and from a saved JUnit report`() throws {
        let folder = try Folder("carrier-extract")
        defer { folder.remove() }
        let line = Self.report.carrierMessage
        let log = "Dec 16 12:00:00 iPad SpringBoard[58] <Notice>: launching\n"
            + "t = 212.40s Assertion Failure: RunnerUITests.swift:40: failed - \(line)\nnoise\n"
        let junit = DeviceRunScriptTests.junit(carrying: Self.report)

        let fromLog = try DeviceRunConsoleTests.extract([log], in: folder)
        let fromJUnit = try DeviceRunConsoleTests.extract([junit], in: folder)

        #expect(fromLog.code == 0, "\(fromLog.output)")
        #expect(fromLog.bytes == Self.report.encoded())
        // The JUnit report holds the line twice, in the failure's message and its text: one report.
        #expect(junit.components(separatedBy: line).count == 3)
        #expect(fromJUnit.code == 0, "\(fromJUnit.output)")
        #expect(fromJUnit.bytes == Self.report.encoded())
    }

    // MARK: unhappy

    /// A JUnit report the run reads after the logs held none, and the line it ends with.
    static let refusedJUnit: [(name: String, xml: String, said: String)] = [
        ("no carrier", DeviceRunScriptTests.junit(carrying: nil),
         "junit: no failure in the JUnit report carries a report"),
        ("two carrier failures",
         DeviceRunScriptTests.junit(
            carrying: report, more: "<testcase name=\"testZCarriesTheReport()\"><error message=\"\(report.carrierMessage)\"/></testcase>"),
         "junit: two failures in the JUnit report carry a report"),
        ("two even when they are the same report in two runs of the carrier",
         DeviceRunScriptTests.junit(
            carrying: report, more: "<testcase name=\"again\"><failure>\(report.carrierMessage)</failure></testcase>"),
         "junit: two failures in the JUnit report carry a report"),
        ("one failure carrying two reports",
         DeviceRunScriptTests.junit(
            carrying: report,
            more: "<testcase name=\"x\"><failure message=\"\(report.carrierMessage)\">\(other.carrierMessage)</failure></testcase>"),
         "junit: a failure of x carries two reports"),
        ("a carrier that is not base64",
         DeviceRunScriptTests.junit(carrying: nil, more: "<testcase name=\"x\"><failure message=\"HEARTH-DEVICE-RUN-BEGIN e30*= HEARTH-DEVICE-RUN-END\"/></testcase>"),
         "junit: a carried report that is not base64"),
        ("a carrier that is no version 3 report",
         DeviceRunScriptTests.junit(
            carrying: nil,
            more: "<testcase name=\"x\"><failure message=\"HEARTH-DEVICE-RUN-BEGIN \(Data("{\"format\": \"hearth.device-run\", \"version\": 1}".utf8).base64EncodedString()) HEARTH-DEVICE-RUN-END\"/></testcase>"),
         "junit: what lies between the markers is not a hearth.device-run version 3 report"),
        // The report before HE-177, whose D-HITCH-1 check judged no frame on the glass.
        ("a carrier of a version 2 report",
         DeviceRunScriptTests.junit(
            carrying: nil,
            more: "<testcase name=\"x\"><failure message=\"HEARTH-DEVICE-RUN-BEGIN \(Data("{\"format\": \"hearth.device-run\", \"version\": 2}".utf8).base64EncodedString()) HEARTH-DEVICE-RUN-END\"/></testcase>"),
         "junit: what lies between the markers is not a hearth.device-run version 3 report"),
    ]

    @Test(arguments: DeviceRunCarrierTests.refusedJUnit.indices)
    func `E-BENCH-8 a JUnit report without a carrier with two carrier failures or a carrier that is no report is refused`(index: Int) throws {
        let item = Self.refusedJUnit[index]
        let standIn = try DeviceRunStandIn("carrier-refused-\(index)")
        defer { standIn.remove() }
        let good = DeviceRunScriptTests.answers(log: "")
        // The run ended without a session, so the JUnit report is the one source.
        let answers = Array(good[0...6]) + [
            .init("GET", DeviceRunScriptTests.project + "/77", 200, "{\"status\": \"FAILED\", \"success\": false}"),
            .init("GET", DeviceRunScriptTests.project + "/77/junit_report", 200, DeviceRunScriptTests.junitAnswer(item.xml)),
        ]
        try standIn.credentials(DeviceRunScriptTests.key + ":" + DeviceRunScriptTests.secret)
        try standIn.answer(answers)

        let result = try standIn.run(["run"])

        #expect(result.code == 2, "\(item.name): \(result.output)")
        #expect(result.error == "device-run: no report: logs: the runs name no session log; \(item.said)\n", "\(item.name)")
        let folder = try #require(try standIn.runFolders().first)
        // HE-181: beside the JUnit report, what the answers said of a recording.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["junit-77.xml", "video.txt"], "\(item.name)")
    }

    @Test(arguments: [
        ("not base64", "HEARTH-DEVICE-RUN-BEGIN not*base64 HEARTH-DEVICE-RUN-END", "a carried report that is not base64"),
        ("cut padding", "HEARTH-DEVICE-RUN-BEGIN e30 HEARTH-DEVICE-RUN-END", "a carried report that is not base64"),
        ("empty", "HEARTH-DEVICE-RUN-BEGIN  HEARTH-DEVICE-RUN-END", "what lies between the markers is not a hearth.device-run version 3 report"),
        ("an empty object", "HEARTH-DEVICE-RUN-BEGIN e30= HEARTH-DEVICE-RUN-END", "what lies between the markers is not a hearth.device-run version 3 report"),
    ])
    func `E-BENCH-8 a carried line that is not base64 or not a version 3 report is refused by extract`(kind name: String, line: String, said: String) throws {
        let folder = try Folder("carrier-bad-\(name.replacingOccurrences(of: " ", with: "-"))")
        defer { folder.remove() }

        let result = try DeviceRunConsoleTests.extract(["before\nprefix: \(line)\nafter\n"], in: folder)

        #expect(result.code == 1)
        #expect(result.output == "device-run: \(said)\n")
        #expect(result.bytes == nil)
    }

    // MARK: edge

    @Test func `E-BENCH-8 the same report carried and on the console in one log is one and two different ones are refused`() throws {
        let folder = try Folder("carrier-both")
        defer { folder.remove() }
        let console = DeviceRunConsoleTests.log(Self.report.consoleLines)

        let same = try DeviceRunConsoleTests.extract([console + Self.report.carrierMessage + "\n" + Self.report.carrierMessage + "\n"], in: folder)
        let different = try DeviceRunConsoleTests.extract([console + "x " + Self.other.carrierMessage + "\n"], in: folder)
        let twoCarried = try DeviceRunConsoleTests.extract([Self.report.carrierMessage + "\n" + Self.other.carrierMessage + "\n"], in: folder)

        #expect(same.code == 0 && same.bytes == Self.report.encoded())
        #expect(different.code == 1 && different.output == "device-run: two reports in one log, and they differ\n")
        #expect(twoCarried.code == 1 && twoCarried.output == "device-run: two reports in one log, and they differ\n")
        #expect(different.bytes == nil && twoCarried.bytes == nil)
    }

    @Test func `E-BENCH-8 the shell the UI test and the script wire the carrier as the report defines it`() throws {
        let shell = try Repo.read("Apps/DeviceRunner/App/RunnerApp.swift")
        let test = try Repo.read("Apps/DeviceRunner/UITests/RunnerUITests.swift")
        let script = try Repo.read("scripts/device-run")
        // The shell gives the status the carrier line as its accessibility value when the run ends.
        #expect(shell.contains(".accessibilityValue(model.carrier)"))
        #expect(shell.contains("carrier = report.carrierMessage\n"))
        // The measuring test keeps the status's value once it names the end marker; the carrier fails with it.
        #expect(test.contains("if status.identifier == Self.end, let line = status.value as? String, !line.isEmpty {"))
        #expect(test.contains("Self.carried = line\n"))
        #expect(test.contains("XCTFail(Self.carried ?? \"no report to carry: the measuring test read none\")"))
        // XCTest runs a class's tests in alphabetical order: the carrier after the measuring test.
        let measuring = "testTheRunReachesItsEnd"
        let carrier = "testZCarriesTheReport"
        #expect(test.contains("func \(measuring)() throws {"))
        #expect(test.contains("func \(carrier)() throws {"))
        #expect(measuring < carrier)
        // The script names the measuring test the UI test has, and the carried form of the markers.
        #expect(script.contains("MEASURING = \"\(measuring)\"\n"))
        #expect(script.contains("CARRIED = re.compile(re.escape(BEGIN) + r\"[ \\t]+(\\S*)[ \\t]+\" + re.escape(END))\n"))
    }
}
#endif
