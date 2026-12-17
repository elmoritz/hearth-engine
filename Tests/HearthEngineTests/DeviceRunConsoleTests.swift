#if os(macOS)
import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// E-BENCH-5: a report crosses the console between two markers, and `scripts/device-run extract` gives its bytes
/// back from a log, whatever the log puts before each line (HE-158). No network: the script reads files only.
@Suite struct DeviceRunConsoleTests {
    static func report(cpu: [Double] = [1.5, 0.5, 1.25, 0.75]) -> DeviceRunReport {
        var run = DeviceRunReportTests.finished()
        run.cpu = cpu
        return DeviceRunReport(device: DeviceRunReportTests.floor, scene: DeviceRunReportTests.scene, measurements: run)
    }

    /// Prefixes a device log, an Xcode console and nothing put before a line.
    static let prefixes = [
        "Dec 16 12:00:01 iPad DeviceRunner(HearthHarness)[412] <Notice>: ",
        "2026-12-16 12:00:01.123456+0100 DeviceRunner[412:9001] ",
        "",
    ]

    /// The report's console lines, each behind one of the prefixes in turn, with a line of another process
    /// after every third.
    static func log(_ lines: [String]) -> String {
        var out = ["Dec 16 12:00:00 iPad SpringBoard[58] <Notice>: launching"]
        for (i, line) in lines.enumerated() {
            out.append(prefixes[i % prefixes.count] + line)
            if i % 3 == 1 {
                out.append("Dec 16 12:00:01 iPad backboardd[66] <Notice>: {\"other\": true}")
            }
        }
        return (out + ["Dec 16 12:00:02 iPad SpringBoard[58] <Notice>: done"]).joined(separator: "\n") + "\n"
    }

    /// A folder of its own for the logs of one test.
    struct Folder {
        let url: URL

        init(_ name: String) throws {
            url = FileManager.default.temporaryDirectory
                .appendingPathComponent("hearth-console-\(name)-\(ProcessInfo.processInfo.processIdentifier)")
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        func file(_ name: String, _ text: String) throws -> String {
            let file = url.appendingPathComponent(name)
            try text.write(to: file, atomically: true, encoding: .utf8)
            return file.path
        }

        func remove() {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// `scripts/device-run extract` of the logs into a file: the exit code, what it said, and the bytes it wrote.
    static func extract(_ logs: [String], in folder: Folder) throws -> (code: Int32, output: String, bytes: Data?) {
        let paths = try logs.enumerated().map { try folder.file("log-\($0.offset).txt", $0.element) }
        let out = folder.url.appendingPathComponent("extracted.json")
        try? FileManager.default.removeItem(at: out)
        let result = try Repo.script("device-run", ["extract"] + paths + ["--out", out.path])
        return (result.code, result.output, try? Data(contentsOf: out))
    }

    // MARK: happy

    @Test func `E-BENCH-5 the console lines are the report behind the tag between the two markers`() {
        let report = Self.report()
        let lines = report.consoleLines
        let encoded = String(decoding: report.encoded(), as: UTF8.self)
        let body = encoded.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        #expect(DeviceRunReport.consoleBegin == "HEARTH-DEVICE-RUN-BEGIN")
        #expect(DeviceRunReport.consoleTag == "HEARTH-DEVICE-RUN| ")
        #expect(DeviceRunReport.consoleEnd == "HEARTH-DEVICE-RUN-END")
        #expect(lines.first == DeviceRunReport.consoleBegin)
        #expect(lines.last == DeviceRunReport.consoleEnd)
        // The encoded bytes end in one newline, so their last piece is empty and no line stands for it.
        #expect(body.last == "")
        #expect(Array(lines.dropFirst().dropLast()) == body.dropLast().map { DeviceRunReport.consoleTag + $0 })
        #expect(lines.count == body.count + 1)
        // Every line is short: no log truncates one.
        #expect(lines.allSatisfy { $0.utf8.count < 512 })
    }

    @Test func `E-BENCH-5 extract gives back the encoded bytes from a log whatever prefix its lines carry`() throws {
        let folder = try Folder("prefixes")
        defer { folder.remove() }
        let report = Self.report()

        let result = try Self.extract([Self.log(report.consoleLines)], in: folder)

        #expect(result.code == 0, "\(result.output)")
        #expect(result.output == "")
        #expect(result.bytes == report.encoded())
        // Without --out the bytes go to the standard output, and nothing else does.
        let printed = try Repo.script("device-run", ["extract", try folder.file("again.txt", Self.log(report.consoleLines))])
        #expect(printed.code == 0)
        #expect(printed.output == String(decoding: report.encoded(), as: UTF8.self))
    }

    // MARK: unhappy

    @Test(arguments: [
        ("no begin", "no report: no log holds the begin marker HEARTH-DEVICE-RUN-BEGIN"),
        ("no end", "the report is cut off: a begin marker without an end marker HEARTH-DEVICE-RUN-END"),
        ("end first", "an end marker HEARTH-DEVICE-RUN-END without a begin marker before it"),
        ("two reports", "two reports in one log"),
        ("a begin inside", "two reports in one log"),
    ])
    func `E-BENCH-5 a log with no begin, no end, an end first or two reports is refused`(kind name: String, said: String) throws {
        let folder = try Folder("refused-\(name.replacingOccurrences(of: " ", with: "-"))")
        defer { folder.remove() }
        let lines = Self.report().consoleLines
        let broken: [String] = switch name {
        // The report's lines without either marker: a lone end marker is an end before a begin.
        case "no begin": Array(lines.dropFirst().dropLast())
        case "no end": Array(lines.dropLast())
        case "end first": [DeviceRunReport.consoleEnd] + lines
        case "two reports": lines + lines
        default: Array(lines.dropLast()) + lines
        }

        let result = try Self.extract([Self.log(broken)], in: folder)

        #expect(result.code == 1)
        #expect(result.output == "device-run: \(said)\n")
        #expect(result.bytes == nil)
    }

    @Test(arguments: [
        ("not JSON", ["{"]),
        ("empty", [String]()),
        ("an array", ["[]"]),
        ("another format", ["{\"format\": \"hearth.frame-report\", \"version\": 2}"]),
        // The report before HE-162, whose D-PACE-1 check was on target intervals.
        ("version 1", ["{\"format\": \"hearth.device-run\", \"version\": 1}"]),
        // The report before HE-177, whose D-HITCH-1 check was on target intervals alone.
        ("version 2", ["{\"format\": \"hearth.device-run\", \"version\": 2}"]),
        ("version 4", ["{\"format\": \"hearth.device-run\", \"version\": 4}"]),
    ])
    func `E-BENCH-5 what lies between the markers must be a version 3 device-run report`(kind name: String, body: [String]) throws {
        let folder = try Folder("not-a-report-\(name.replacingOccurrences(of: " ", with: "-"))")
        defer { folder.remove() }
        let lines = [DeviceRunReport.consoleBegin] + body.map { DeviceRunReport.consoleTag + $0 } + [DeviceRunReport.consoleEnd]

        let result = try Self.extract([Self.log(lines)], in: folder)

        #expect(result.code == 1)
        #expect(result.output == "device-run: what lies between the markers is not a hearth.device-run version 3 report\n")
        #expect(result.bytes == nil)
    }

    // MARK: edge

    @Test func `E-BENCH-5 lines without the tag between the markers are skipped and a tagged line outside them is not read`() throws {
        let folder = try Folder("outside")
        defer { folder.remove() }
        let report = Self.report()
        let tag = DeviceRunReport.consoleTag
        var lines = report.consoleLines
        lines.insert("an untagged line between the markers", at: 2)
        lines = ["\(tag)\"before\": 1,"] + lines + ["\(tag)\"after\": 2"]

        let result = try Self.extract([Self.log(lines)], in: folder)

        #expect(result.code == 0, "\(result.output)")
        #expect(result.bytes == report.encoded())
    }

    @Test func `E-BENCH-5 the same report in two logs is one and two different ones are refused`() throws {
        let folder = try Folder("two-logs")
        defer { folder.remove() }
        let report = Self.report()
        let other = Self.report(cpu: [1.5, 0.5, 1.25, 0.25])
        #expect(other.encoded() != report.encoded())

        let same = try Self.extract([Self.log(report.consoleLines), "a log of its own\n" + Self.log(report.consoleLines)], in: folder)
        let withNone = try Self.extract([Self.log(report.consoleLines), "a log without a report\n"], in: folder)
        let different = try Self.extract([Self.log(report.consoleLines), Self.log(other.consoleLines)], in: folder)

        #expect(same.code == 0 && same.bytes == report.encoded())
        #expect(withNone.code == 0 && withNone.bytes == report.encoded())
        #expect(different.code == 1)
        #expect(different.output == "device-run: two reports in the logs, and they differ\n")
        #expect(different.bytes == nil)
    }

    @Test func `E-BENCH-5 the script the UI test and the shell use the markers the report defines`() throws {
        let script = try Repo.read("scripts/device-run")
        #expect(script.contains("BEGIN = \"\(DeviceRunReport.consoleBegin)\"\n"))
        #expect(script.contains("TAG = \"\(DeviceRunReport.consoleTag)\"\n"))
        #expect(script.contains("END = \"\(DeviceRunReport.consoleEnd)\"\n"))
        // The UI test waits for the end marker, or the fault, as the identifier of the shell's status.
        let test = try Repo.read("Apps/DeviceRunner/UITests/RunnerUITests.swift")
        let shell = try Repo.read("Apps/DeviceRunner/App/RunnerApp.swift")
        #expect(test.contains("static let end = \"\(DeviceRunReport.consoleEnd)\"\n"))
        #expect(test.contains("static let fault = \"HEARTH-DEVICE-RUN-FAULT\"\n"))
        #expect(shell.contains("static let faultIdentifier = \"HEARTH-DEVICE-RUN-FAULT\"\n"))
        #expect(shell.contains(".accessibilityIdentifier(model.identifier)"))
        #expect(shell.contains("identifier = DeviceRunReport.consoleEnd"))
        // The shell logs the console lines, one message each, and prints no second copy.
        #expect(shell.contains("for line in report.consoleLines {"))
        #expect(shell.contains("log.notice(\"\\(line, privacy: .public)\")"))
        #expect(!shell.contains("print("))
    }
}
#endif
