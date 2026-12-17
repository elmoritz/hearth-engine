#if os(macOS)
import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// E-BENCH-6 and E-BENCH-7: `scripts/device-run run` on this Mac, with no network (HE-158). Every test runs the
/// script with `HOME` at a folder of its own, so the credentials it reads are the test's, and with a stand-in
/// `curl` and `xcodebuild` first on `PATH` (`DeviceRunStandIn`): the curl replays recorded answers in order and
/// refuses any other call, and both record how they were called. The answers are written from TestingBot's
/// documented shapes (the script's header, A1 to A7; HE-176), not captured from TestingBot.
@Suite struct DeviceRunScriptTests {
    static let key = "k3yK3Y0123456789"
    static let secret = "s3cr3t-S3CR3T.0_9"
    static let api = "https://api.testingbot.com/v1"
    static let project = api + "/app-automate/xcuitest/4242"
    static let logURL = "https://storage.example.invalid/runs/7/device.log?token=signed0123"
    static let start = "{\"capabilities\":[{\"deviceName\":\"iPad (9th generation)\",\"platformName\":\"iOS\",\"realDevice\":true}]}"

    static let devices = """
        [{"id": 1, "name": "iPhone 15", "platform_name": "iOS", "version": "17.4", "available": true, "model_number": "iPhone15,4"},
         {"id": 2, "name": "iPad (9th generation)", "platform_name": "iOS", "version": "16.6", "available": true, "model_number": "iPad12,1"},
         {"id": 3, "name": "iPad (9th generation)", "platform_name": "iOS", "version": "17.4", "available": true, "model_number": "iPad12,2"},
         {"id": 4, "name": "iPad Pro 12.9", "platform_name": "iOS", "version": "18.0", "available": true, "model_number": "iPad13,8"}]
        """
    static let noFloor = """
        [{"id": 1, "name": "iPhone 15", "version": "17.4", "available": true},
         {"id": 4, "name": "iPad Pro 12.9", "version": "18.0", "available": true, "model_number": "iPad13,8"},
         {"id": 5, "name": "iPad Air", "version": "17.2", "available": true},
         {"id": 6, "name": "iPad (9th generation)", "version": "17.4", "available": false, "model_number": "iPad12,1"},
         {"id": 7, "name": "iPad (9th generation) Simulator", "version": "18.0", "available": true, "real_device": false}]
        """

    static func report(_ device: DeviceIdentity = DeviceRunReportTests.floor) -> DeviceRunReport {
        DeviceRunReport(device: device, scene: DeviceRunReportTests.scene, measurements: DeviceRunReportTests.finished())
    }

    /// A device log as TestingBot's would read: syslog lines of other processes around the report's.
    static func deviceLog(_ report: DeviceRunReport, echo: String = "") -> String {
        let prefix = "Dec 16 12:03:30 iPad DeviceRunner(HearthHarness)[412] <Notice>: "
        return (["Dec 16 12:00:00 iPad SpringBoard[58] <Notice>: launching dev.hearth.DeviceRunner\(echo)"]
            + report.consoleLines.map { prefix + $0 } + ["Dec 16 12:03:31 iPad SpringBoard[58] <Notice>: done"])
            .joined(separator: "\n") + "\n"
    }

    /// A JUnit report as TestingBot's would read: the measuring test (passed, failed with `failure`, or not
    /// there) and the carrier test, failed on purpose with the report's carrier line, or with a line without
    /// markers when there is no report; `more` is put after them.
    static func junit(
        carrying report: DeviceRunReport?, failure: String? = nil, measured: Bool = true, more: String = ""
    ) -> String {
        let measuring = "<testcase classname=\"RunnerUITests\" name=\"testTheRunReachesItsEnd()\" time=\"212.4\""
        let carried = report?.carrierMessage ?? "no report to carry: the measuring test read none"
        let cases = [
            measured ? failure.map { measuring + "><failure message=\"\($0)\">RunnerUITests.swift:22: \($0)</failure></testcase>" } ?? measuring + "/>" : "",
            "<testcase classname=\"RunnerUITests\" name=\"testZCarriesTheReport()\" time=\"0.1\"><failure message=\"failed - \(carried)\">"
                + "RunnerUITests.swift:40: failed - \(carried)</failure></testcase>",
        ]
        return "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<testsuites><testsuite name=\"RunnerUITests\">" + cases.joined() + more
            + "</testsuite></testsuites>\n"
    }

    /// The answer of `junit_report`: an object whose `junit_report` is the XML.
    static func junitAnswer(_ xml: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: ["junit_report": xml])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// The answers of a run that goes well: devices, the app's upload, the runner's, the start, one poll with
    /// the run ready, one with it ended (`FAILED`, as the carrier test fails on purpose) naming its session, the
    /// session with its log, the log, and the JUnit report carrying `carried` (by default the log's report).
    static func answers(
        log: String, devices: String = devices, echo: String = "", carried: DeviceRunReport? = report()
    ) -> [DeviceRunStandIn.Answer] {
        [
            .init("GET", api + "/devices", 200, devices),
            .init("POST", api + "/app-automate/xcuitest/app", 200, "{\"id\": 4242\(echo)}"),
            .init("POST", project + "/tests", 200, "{\"success\": true}"),
            .init("POST", project + "/run", 200, "{\"success\": true}"),
            .init("GET", project, 200, "{\"completed\": false, \"success\": false, \"runs\": [{\"id\": 77}]}"),
            .init("GET", project + "/77", 200, "{\"status\": \"READY\", \"success\": false}"),
            .init("GET", project, 200, "{\"completed\": true, \"success\": false, \"runs\": [{\"id\": 77}]}"),
            .init("GET", project + "/77", 200, "{\"status\": \"FAILED\", \"success\": false, \"test\": {\"sessionId\": \"ab_12-c\"}}"),
            .init("GET", api + "/tests/ab_12-c", 200, "{\"session_id\": \"ab_12-c\", \"logs\": {\"device\": \"\(logURL)\"}}"),
            .init("GET", logURL, 200, log),
            .init("GET", project + "/77/junit_report", 200, junitAnswer(junit(carrying: carried))),
        ]
    }

    // MARK: E-BENCH-7 happy

    @Test func `E-BENCH-7 a run picks builds uploads starts polls and writes the report and the console log`() throws {
        let standIn = try DeviceRunStandIn("whole")
        defer { standIn.remove() }
        let report = Self.report()
        let log = Self.deviceLog(report)
        try standIn.credentials(Self.key + ":" + Self.secret)
        try standIn.answer(Self.answers(log: log))

        let result = try standIn.run(["run"])

        #expect(result.code == 0, "\(result.output)\(result.error)")
        #expect(result.error == "")
        let calls = try standIn.calls()
        #expect(calls.map(\.tool) == ["curl", "xcodebuild"] + Array(repeating: "curl", count: 10))
        #expect(calls.filter { $0.tool == "curl" }.map(\.url) == Self.answers(log: log).map(\.url))
        #expect(calls.filter { $0.tool == "curl" }.map(\.method) == Self.answers(log: log).map(\.method))
        // The build: for testing, the runner's scheme, Release, generic iOS, unsigned, in the derived data given.
        let build = try #require(calls.first { $0.tool == "xcodebuild" })
        #expect(
            build.args == [
                "build-for-testing", "-project", Repo.root.appendingPathComponent("Apps/DeviceRunner/DeviceRunner.xcodeproj").path,
                "-scheme", "DeviceRunner", "-configuration", "Release", "-destination", "generic/platform=iOS",
                "-derivedDataPath", standIn.derived.path, "-quiet", "CODE_SIGNING_ALLOWED=NO",
            ])
        // The upload, two calls: the app as an ipa under Payload in the field `file`, then the runner's zip, its
        // root the one runner bundle with its symlink kept, in the field `file` of the project the first named.
        let app = calls[2]
        #expect(app.method == "POST" && app.url == Self.api + "/app-automate/xcuitest/app")
        #expect(app.uploads.keys.sorted() == ["file"])
        #expect(app.uploads["file"]?.names == ["Payload/DeviceRunner.app/DeviceRunner", "Payload/DeviceRunner.app/Info.plist"])
        #expect(app.uploads["file"]?.modes.first == 0o755)
        let runner = calls[3]
        #expect(runner.method == "POST" && runner.url == Self.project + "/tests")
        #expect(runner.uploads.keys.sorted() == ["file"])
        #expect(
            runner.uploads["file"]?.names == [
                "DeviceRunnerUITests-Runner.app/DeviceRunnerUITests-Runner",
                "DeviceRunnerUITests-Runner.app/current",
                "DeviceRunnerUITests-Runner.app/PlugIns/DeviceRunnerUITests.xctest/DeviceRunnerUITests",
            ])
        #expect(runner.uploads["file"]?.links == ["DeviceRunnerUITests-Runner.app/current": "DeviceRunnerUITests-Runner"])
        #expect(app.body == "" && runner.body == "")
        // The start: one JSON body naming the picked iPad by its exact name, and no version.
        let start = calls[4]
        #expect(start.method == "POST" && start.url == Self.project + "/run")
        #expect(start.headers == ["Content-Type: application/json"])
        #expect(start.body == Self.start)
        #expect(start.uploads.isEmpty)
        // The files: one folder named for the UTC time, the report's bytes, the log and the JUnit report.
        let folders = try standIn.runFolders()
        #expect(folders.count == 1)
        let folder = try #require(folders.first)
        #expect(folder.lastPathComponent.range(of: #"^\d{8}T\d{6}Z$"#, options: .regularExpression) != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["console.log", "device-run.json", "junit-77.xml"])
        #expect(try Data(contentsOf: folder.appendingPathComponent("device-run.json")) == report.encoded())
        #expect(try String(contentsOf: folder.appendingPathComponent("console.log"), encoding: .utf8) == "==== run-77.logs.device\n" + log + "\n")
        #expect(try String(contentsOf: folder.appendingPathComponent("junit-77.xml"), encoding: .utf8) == Self.junit(carrying: report))
        // What it says: the device, the files, the source, the report's device, evidence and every check, the time.
        let lines = result.output.split(separator: "\n").map(String.init)
        #expect(lines.first == "device: iPad (9th generation), iOS 17.4, iPad12,2 (the floor iPad)")
        #expect(lines.contains("built: DeviceRunner.ipa and DeviceRunnerUITests-Runner.zip"))
        #expect(lines.contains { $0.hasPrefix("written: /") && $0.hasSuffix("/runs/" + folder.lastPathComponent) })
        #expect(lines.contains("report from: the session's logs (console.log)"))
        #expect(lines.contains("report: iPad12,1, Apple A13 GPU, Version 27.0 (Build 24A1)"))
        #expect(lines.contains("evidence: true"))
        #expect(lines.contains("D-WAVE-1 CPU per frame, p99: 1.5 ms, limit 2 (D-GPU-1): within"))
        #expect(lines.contains("D-WAVE-3 resident texture bytes: 245760 bytes, limit 64000000 (D-MEM-1): within"))
        #expect(lines.filter { $0.hasPrefix("D-WAVE-") }.count == report.checks.count)
        #expect(lines.last?.range(of: #"^took \d+ s$"#, options: .regularExpression) != nil)
    }

    @Test func `E-BENCH-7 the runner upload and the start take any 2xx whatever its body`() throws {
        // A3 and A4: neither answer is documented. A 201 whose body is no JSON and a 204 with none still run on.
        let standIn = try DeviceRunStandIn("undocumented-answers")
        defer { standIn.remove() }
        let report = Self.report()
        var answers = Self.answers(log: Self.deviceLog(report))
        answers[2] = .init("POST", Self.project + "/tests", 201, "Created")
        answers[3] = .init("POST", Self.project + "/run", 204, "")
        try standIn.credentials(Self.key + ":" + Self.secret)
        try standIn.answer(answers)

        let result = try standIn.run(["run"])

        #expect(result.code == 0, "\(result.output)\(result.error)")
        #expect(result.error == "")
        #expect(try standIn.calls().filter { $0.tool == "curl" }.map(\.url) == answers.map(\.url))
        let folder = try #require(try standIn.runFolders().first)
        #expect(try Data(contentsOf: folder.appendingPathComponent("device-run.json")) == report.encoded())
    }

    @Test func `E-BENCH-7 the pick takes an available real floor iPad of the highest version`() throws {
        let standIn = try DeviceRunStandIn("pick")
        defer { standIn.remove() }
        let list = try standIn.file("devices.json", Self.devices)

        let result = try standIn.run(["pick", list])

        #expect(result.code == 0, "\(result.error)")
        #expect(
            result.output == "device: iPad (9th generation), iOS 17.4, iPad12,2 (the floor iPad)\n"
                + "capabilities: {\"deviceName\": \"iPad (9th generation)\", \"platformName\": \"iOS\", \"realDevice\": true}\n")
        #expect(try standIn.calls().isEmpty)
    }

    // MARK: E-BENCH-7 unhappy

    @Test func `E-BENCH-7 no floor iPad offered is refused before the build`() throws {
        let standIn = try DeviceRunStandIn("no-floor")
        defer { standIn.remove() }
        try standIn.credentials(Self.key + ":" + Self.secret)
        try standIn.answer([.init("GET", Self.api + "/devices", 200, Self.noFloor)])

        let result = try standIn.run(["run"])

        #expect(result.code == 1)
        #expect(result.output == "")
        #expect(
            result.error == "device-run: TestingBot offers no available iPad (9th generation) (iPad12,1 or iPad12,2): "
                + "3 real iPad(s) offered, 1 an iPad (9th generation), 0 of those available. --rehearsal runs on another "
                + "real iPad, and its report is not evidence\n")
        #expect(try standIn.calls().map(\.tool) == ["curl"])
        #expect(try standIn.runFolders().isEmpty)
    }

    /// The answers of a run that fails at one step, the step's line, and the files written (none: no folder).
    static let failures: [(name: String, answers: [DeviceRunStandIn.Answer], said: String, written: [String])] = {
        let good = answers(log: deviceLog(report()))
        let sources = ["console.log", "junit-77.xml"]
        func junitAnswer(_ xml: String) -> DeviceRunStandIn.Answer {
            .init("GET", project + "/77/junit_report", 200, Self.junitAnswer(xml))
        }
        func run(_ body: String) -> DeviceRunStandIn.Answer { .init("GET", project + "/77", 200, body) }
        func projectAnswer(_ body: String) -> DeviceRunStandIn.Answer { .init("GET", project, 200, body) }
        let holdingSecret = report(DeviceIdentity(model: "iPad12,1", gpu: "Apple A13 GPU", system: "Version " + secret))
        return [
            ("the app's upload refused", [good[0], .init("POST", api + "/app-automate/xcuitest/app", 401, "{\"error\": \"Unauthorized\"}")],
             "device-run: upload app: TestingBot answered 401: Unauthorized\n", []),
            ("no id", [good[0], .init("POST", api + "/app-automate/xcuitest/app", 200, "{\"id\": \"../x\"}")],
             "device-run: upload app: TestingBot's answer names no id\n", []),
            ("an id that is true", [good[0], .init("POST", api + "/app-automate/xcuitest/app", 200, "{\"id\": true}")],
             "device-run: upload app: TestingBot's answer names no id\n", []),
            ("the runner's upload refused",
             Array(good[0...1]) + [.init("POST", project + "/tests", 404, "{\"message\": \"No such API call available.\"}")],
             "device-run: upload runner: TestingBot answered 404: No such API call available.\n", []),
            ("the start refused", Array(good[0...2]) + [.init("POST", project + "/run", 422, "not json")],
             "device-run: start: TestingBot answered 422\n", []),
            ("a project that is no object", Array(good[0...3]) + [projectAnswer("[]")],
             "device-run: status: TestingBot's answer is not an object\n", []),
            ("runs that are no list", Array(good[0...3]) + [projectAnswer("{\"runs\": {\"id\": 77}}")],
             "device-run: status: TestingBot's runs are not a list\n", []),
            ("a run id that is no id", Array(good[0...3]) + [projectAnswer("{\"runs\": [{\"id\": \"a/b\"}]}")],
             "device-run: status: a run id that is no id\n", []),
            ("the poll limit before any run is listed",
             Array(good[0...3]) + Array(repeating: projectAnswer("{\"completed\": false, \"runs\": []}"), count: 3),
             "device-run: status: the run had not ended after 3 polls 0 s apart; 0 run(s) asked to stop\n", []),
            ("a run that names no status", Array(good[0...4]) + [run("{\"success\": true}")],
             "device-run: run 77: TestingBot's answer names no status\n", []),
            ("a run TestingBot cancelled", Array(good[0...4]) + [run("{\"status\": \"CANCELLED\", \"success\": false}")],
             "device-run: run 77: TestingBot cancelled it; 0 run(s) asked to stop\n", []),
            ("a session id that is no id", Array(good[0...4]) + [run("{\"status\": \"DONE\", \"test\": {\"sessionId\": \"a/b\"}}")],
             "device-run: run 77: a session id that is no id\n", []),
            ("the session refused", Array(good[0...7]) + [.init("GET", api + "/tests/ab_12-c", 404, "{\"message\": \"no such test\"}")],
             "device-run: session: TestingBot answered 404: no such test\n", []),
            ("a log that is refused", Array(good[0...8]) + [.init("GET", logURL, 403, "")],
             "device-run: log run-77.logs.device: TestingBot answered 403\n", []),
            ("the JUnit report refused", Array(good[0...9]) + [.init("GET", project + "/77/junit_report", 404, "")],
             "device-run: junit 77: TestingBot answered 404\n", []),
            ("an answer without junit_report", Array(good[0...9]) + [.init("GET", project + "/77/junit_report", 200, "{\"junit\": \"<a/>\"}")],
             "device-run: junit 77: TestingBot's answer holds no junit_report\n", []),
            ("a JUnit report that is not XML", Array(good[0...9]) + [junitAnswer("<testsuite>")],
             "device-run: junit 77: the JUnit report is not XML\n", []),
            ("no report in either source", Array(good[0...8]) + [.init("GET", logURL, 200, "nothing here\n"), junitAnswer(junit(carrying: nil))],
             "device-run: no report: logs: no report: no log holds the begin marker HEARTH-DEVICE-RUN-BEGIN; "
                + "junit: no failure in the JUnit report carries a report\n", sources),
            ("the measuring test failed", Array(good[0...9]) + [junitAnswer(junit(carrying: report(), failure: "the run did not end within 900 s"))],
             "device-run: junit: the measuring test testTheRunReachesItsEnd failed: the run did not end within 900 s (a report came back)\n",
             ["console.log", "device-run.json", "junit-77.xml"]),
            ("the measuring test failed with an empty message: its text is said",
             Array(good[0...9]) + [junitAnswer(junit(carrying: report(), failure: ""))],
             "device-run: junit: the measuring test testTheRunReachesItsEnd failed: RunnerUITests.swift:22: (a report came back)\n",
             ["console.log", "device-run.json", "junit-77.xml"]),
            ("the measuring test failed without a report",
             Array(good[0...8]) + [.init("GET", logURL, 200, "nothing\n"), junitAnswer(junit(carrying: nil, failure: "HEARTH-DEVICE-RUN-FAULT"))],
             "device-run: junit: the measuring test testTheRunReachesItsEnd failed: HEARTH-DEVICE-RUN-FAULT\n", sources),
            ("no measuring test", Array(good[0...9]) + [junitAnswer(junit(carrying: report(), measured: false))],
             "device-run: junit: no test case is the measuring test testTheRunReachesItsEnd\n",
             ["console.log", "device-run.json", "junit-77.xml"]),
            ("a report that holds the secret", Array(good[0...8]) + [.init("GET", logURL, 200, deviceLog(holdingSecret)), good[10]],
             "device-run: report: it holds the key or the secret, so it is not written\n", sources),
            ("a device list that is no list", [.init("GET", api + "/devices", 200, "{\"devices\": []}")],
             "device-run: devices: TestingBot's answer is not a list of devices\n", []),
            ("curl fails", [.init("GET", api + "/devices", 200, "", curlExit: 6)], "device-run: devices: curl exit 6: stand-in: could not resolve\n", []),
            ("an answer that is not JSON", [.init("GET", api + "/devices", 200, "<html>")], "device-run: devices: TestingBot's answer is not JSON\n", []),
        ]
    }()

    @Test(arguments: DeviceRunScriptTests.failures.indices)
    func `E-BENCH-7 a failure of TestingBot or the network ends with exit 2 naming its step`(index: Int) throws {
        let failure = Self.failures[index]
        let standIn = try DeviceRunStandIn("failure-\(index)")
        defer { standIn.remove() }
        try standIn.credentials(Self.key + ":" + Self.secret)
        try standIn.answer(failure.answers)

        let result = try standIn.run(["run", "--polls", "3"])

        #expect(result.code == 2, "\(failure.name): \(result.output)")
        #expect(result.error == failure.said, "\(failure.name)")
        // Every answer was asked for, and nothing else.
        #expect(try standIn.calls().filter { $0.tool == "curl" }.map(\.url) == failure.answers.map(\.url), "\(failure.name)")
        // What came back is written, and nothing is a report that is none.
        let folders = try standIn.runFolders()
        #expect(folders.count == (failure.written.isEmpty ? 0 : 1), "\(failure.name)")
        for folder in folders {
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == failure.written, "\(failure.name)")
            for file in failure.written {
                let text = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
                #expect(!text.contains(Self.secret) && !text.contains(Self.key), "\(failure.name): \(file)")
            }
        }
        #expect(!(result.output + result.error).contains(Self.secret) && !(result.output + result.error).contains(Self.key))
    }

    @Test func `E-BENCH-7 at the poll limit every run still going is stopped and the run ends with exit 2`() throws {
        let standIn = try DeviceRunStandIn("poll-limit")
        defer { standIn.remove() }
        let good = Self.answers(log: "")
        let runs = "{\"completed\": false, \"runs\": [{\"id\": 77}, {\"id\": 78}, {\"id\": 79}]}"
        func run(_ id: Int, _ status: String) -> DeviceRunStandIn.Answer {
            .init("GET", Self.project + "/\(id)", 200, "{\"status\": \"\(status)\", \"success\": false}")
        }
        let answers = Array(good[0...3]) + [
            .init("GET", Self.project, 200, runs), run(77, "READY"), run(78, "WAITING"), run(79, "DONE"),
            .init("GET", Self.project, 200, runs), run(77, "READY"), run(78, "READY"), run(79, "DONE"),
            .init("POST", Self.project + "/77/stop", 500, "{\"error\": \"busy\"}"),
            .init("POST", Self.project + "/78/stop", 200, "{\"stopped\": true}"),
        ]
        try standIn.credentials(Self.key + ":" + Self.secret)
        try standIn.answer(answers)

        let result = try standIn.run(["run", "--polls", "2"])

        #expect(result.code == 2)
        // The refused stop is said and the next run is still stopped; the run that ended is not.
        #expect(
            result.error == "device-run: stop 77: TestingBot answered 500: busy\n"
                + "device-run: status: the run had not ended after 2 polls 0 s apart; 2 run(s) asked to stop\n")
        #expect(result.output.split(separator: "\n").last == "stopped run 78: stopped=true")
        #expect(try standIn.calls().filter { $0.tool == "curl" }.map(\.url) == answers.map(\.url))
        #expect(try standIn.calls().filter { $0.tool == "curl" }.map(\.method) == answers.map(\.method))
        #expect(try standIn.runFolders().isEmpty)
    }

    @Test func `E-BENCH-7 a run TestingBot cancelled stops every other run still going once the poll is read`() throws {
        let standIn = try DeviceRunStandIn("cancelled")
        defer { standIn.remove() }
        let good = Self.answers(log: "")
        let runs = "{\"completed\": false, \"runs\": [{\"id\": 77}, {\"id\": 78}, {\"id\": 79}, {\"id\": 80}]}"
        func run(_ id: Int, _ status: String) -> DeviceRunStandIn.Answer {
            .init("GET", Self.project + "/\(id)", 200, "{\"status\": \"\(status)\", \"success\": false}")
        }
        // 77 is cancelled first, yet 78..80 are still read; the two going are stopped, the one done is not.
        let answers = Array(good[0...3]) + [
            .init("GET", Self.project, 200, runs), run(77, "CANCELLED"), run(78, "READY"), run(79, "DONE"), run(80, "WAITING"),
            .init("POST", Self.project + "/78/stop", 200, "{\"stopped\": true}"),
            .init("POST", Self.project + "/80/stop", 200, "{\"stopped\": true}"),
        ]
        try standIn.credentials(Self.key + ":" + Self.secret)
        try standIn.answer(answers)

        let result = try standIn.run(["run", "--polls", "3"])

        #expect(result.code == 2)
        #expect(result.error == "device-run: run 77: TestingBot cancelled it; 2 run(s) asked to stop\n")
        #expect(result.output.split(separator: "\n").suffix(2).map(String.init) == ["stopped run 78: stopped=true", "stopped run 80: stopped=true"])
        #expect(try standIn.calls().filter { $0.tool == "curl" }.map(\.url) == answers.map(\.url))
        #expect(try standIn.calls().filter { $0.tool == "curl" }.map(\.method) == answers.map(\.method))
        #expect(try standIn.runFolders().isEmpty)
    }

    @Test func `E-BENCH-7 a stop whose answer names nothing is said as null`() throws {
        let standIn = try DeviceRunStandIn("poll-limit-null")
        defer { standIn.remove() }
        let good = Self.answers(log: "")
        let answers = Array(good[0...5]) + [.init("POST", Self.project + "/77/stop", 200, "[]")]
        try standIn.credentials(Self.key + ":" + Self.secret)
        try standIn.answer(answers)

        let result = try standIn.run(["run", "--polls", "1"])

        #expect(result.code == 2)
        #expect(result.output.split(separator: "\n").last == "stopped run 77: stopped=null")
        #expect(result.error == "device-run: status: the run had not ended after 1 polls 0 s apart; 1 run(s) asked to stop\n")
    }

    @Test func `E-BENCH-7 every documented status of a run is read`() throws {
        let standIn = try DeviceRunStandIn("statuses")
        defer { standIn.remove() }
        let report = Self.report()
        let good = Self.answers(log: "")
        func run(_ status: String) -> DeviceRunStandIn.Answer {
            .init("GET", Self.project + "/77", 200, "{\"status\": \"\(status)\", \"success\": false}")
        }
        let listed = DeviceRunStandIn.Answer("GET", Self.project, 200, "{\"runs\": [{\"id\": 77}]}")
        // No runs listed yet (empty, then absent), then WAITING, READY, a status TestingBot does not document,
        // and DONE: every one but DONE keeps polling. DONE without a session reads the JUnit report alone.
        let answers = Array(good[0...3]) + [
            .init("GET", Self.project, 200, "{\"completed\": false, \"runs\": []}"),
            .init("GET", Self.project, 200, "{\"completed\": false}"),
            listed, run("WAITING"), listed, run("ready"), listed, run("RUNNING"), listed, run("DONE"),
            .init("GET", Self.project + "/77/junit_report", 200, Self.junitAnswer(Self.junit(carrying: report))),
        ]
        try standIn.credentials(Self.key + ":" + Self.secret)
        try standIn.answer(answers)

        let result = try standIn.run(["run", "--polls", "6"])

        #expect(result.code == 0, "\(result.error)")
        #expect(try standIn.calls().filter { $0.tool == "curl" }.map(\.url) == answers.map(\.url))
        let folder = try #require(try standIn.runFolders().first)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["device-run.json", "junit-77.xml"])
        #expect(try Data(contentsOf: folder.appendingPathComponent("device-run.json")) == report.encoded())
        #expect(result.output.contains("report from: the carrier test's failure (junit-*.xml)\n"))
    }

    @Test func `E-BENCH-7 the logs win when they hold exactly one report and the JUnit carrier otherwise`() throws {
        let logs = Self.report()
        let carried = Self.report(DeviceIdentity(model: "iPad12,2", gpu: "Apple A13 GPU", system: "Version 27.1"))
        let two = Self.deviceLog(logs) + Self.deviceLog(carried)
        let cases: [(name: String, log: String, wins: DeviceRunReport, from: String)] = [
            ("one report in the logs", Self.deviceLog(logs), logs, "the session's logs (console.log)"),
            ("two different reports in the logs", two, carried, "the carrier test's failure (junit-*.xml)"),
            ("none in the logs", "nothing\n", carried, "the carrier test's failure (junit-*.xml)"),
        ]
        for (index, item) in cases.enumerated() {
            let standIn = try DeviceRunStandIn("sources-\(index)")
            defer { standIn.remove() }
            try standIn.credentials(Self.key + ":" + Self.secret)
            try standIn.answer(Self.answers(log: item.log, carried: carried))

            let result = try standIn.run(["run"])

            #expect(result.code == 0, "\(item.name): \(result.error)")
            let folder = try #require(try standIn.runFolders().first)
            #expect(try Data(contentsOf: folder.appendingPathComponent("device-run.json")) == item.wins.encoded(), "\(item.name)")
            #expect(result.output.contains("report from: \(item.from)\n"), "\(item.name)")
        }
    }

    @Test func `E-BENCH-7 a failed build ends with exit 1 and nothing is uploaded`() throws {
        let standIn = try DeviceRunStandIn("build-fails")
        defer { standIn.remove() }
        try standIn.credentials(Self.key + ":" + Self.secret)
        try standIn.answer([.init("GET", Self.api + "/devices", 200, Self.devices)])
        try standIn.build(exit: 65, output: "note: building\nRunnerApp.swift:3: error: no such module\n")

        let result = try standIn.run(["run"])

        #expect(result.code == 1)
        #expect(
            result.error == "  RunnerApp.swift:3: error: no such module\n"
                + "device-run: build: xcodebuild exit 65 (the whole output is in \(standIn.derived.appendingPathComponent("build.log").path))\n")
        #expect(try standIn.calls().map(\.tool) == ["curl", "xcodebuild"])
        #expect(try String(contentsOf: standIn.derived.appendingPathComponent("build.log"), encoding: .utf8).contains("no such module"))
        #expect(try standIn.runFolders().isEmpty)
    }

    @Test func `E-BENCH-7 a build that leaves no app or no runner ends with exit 1 and nothing is uploaded`() throws {
        let standIn = try DeviceRunStandIn("build-no-products")
        defer { standIn.remove() }
        try standIn.credentials(Self.key + ":" + Self.secret)
        try standIn.answer([.init("GET", Self.api + "/devices", 200, Self.devices)])
        try standIn.build(exit: 0, output: "", products: false)

        let result = try standIn.run(["run"])

        #expect(result.code == 1)
        #expect(result.error == "device-run: build: xcodebuild left no DeviceRunner.app\n")
        #expect(try standIn.calls().map(\.tool) == ["curl", "xcodebuild"])
    }

    @Test func `E-BENCH-7 a measuring test that failed with a report writes it and still ends with exit 2`() throws {
        let standIn = try DeviceRunStandIn("failed-with-report")
        defer { standIn.remove() }
        let report = Self.report()
        let good = Self.answers(log: "no report in this log\n")
        let answers = Array(good[0...9]) + [
            .init("GET", Self.project + "/77/junit_report", 200, Self.junitAnswer(Self.junit(carrying: report, failure: "the run\nended badly")))
        ]
        try standIn.credentials(Self.key + ":" + Self.secret)
        try standIn.answer(answers)

        let result = try standIn.run(["run"])

        #expect(result.code == 2)
        // The failure's message on one line; the report came from the carrier, apart from the verdict.
        #expect(result.error == "device-run: junit: the measuring test testTheRunReachesItsEnd failed: the run ended badly (a report came back)\n")
        #expect(try standIn.calls().filter { $0.tool == "curl" }.map(\.url) == answers.map(\.url))
        let folder = try #require(try standIn.runFolders().first)
        #expect(try standIn.runFolders().count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["console.log", "device-run.json", "junit-77.xml"])
        #expect(try Data(contentsOf: folder.appendingPathComponent("device-run.json")) == report.encoded())
        #expect(result.output.contains("report from: the carrier test's failure (junit-*.xml)\n"))
        // A failed run prints no summary of its report: the report is the file's.
        #expect(!result.output.contains("report:") && !result.output.contains("evidence:"))
    }

    @Test func `E-BENCH-7 no curl on PATH ends with exit 2 before anything is built`() throws {
        let standIn = try DeviceRunStandIn("no-curl")
        defer { standIn.remove() }
        try standIn.credentials(Self.key + ":" + Self.secret)
        try standIn.without("curl")

        let result = try standIn.run(["run"])

        #expect(result.code == 2)
        #expect(result.output == "")
        #expect(result.error == "device-run: devices: curl not found\n")
        #expect(try standIn.calls().isEmpty)
        #expect(try standIn.runFolders().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: standIn.derived.path))
    }

    @Test func `E-BENCH-7 no xcodebuild on PATH ends with exit 1 and nothing is uploaded`() throws {
        let standIn = try DeviceRunStandIn("no-xcodebuild")
        defer { standIn.remove() }
        try standIn.credentials(Self.key + ":" + Self.secret)
        try standIn.answer([.init("GET", Self.api + "/devices", 200, Self.devices)])
        try standIn.without("xcodebuild")

        let result = try standIn.run(["run"])

        #expect(result.code == 1)
        #expect(result.output == "device: iPad (9th generation), iOS 17.4, iPad12,2 (the floor iPad)\n")
        #expect(result.error == "device-run: build: xcodebuild not found on PATH\n")
        #expect(try standIn.calls().map(\.tool) == ["curl"])
        #expect(try standIn.runFolders().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: standIn.derived.path).isEmpty)
    }

    @Test func `E-BENCH-7 an error nobody foresaw ends with exit 2 and shows no key or secret`() throws {
        let standIn = try DeviceRunStandIn("unforeseen")
        defer { standIn.remove() }
        // A report the markers and the format accept whose device is a string: the summary cannot read it.
        let body = "{\"device\": \"iPad\", \"format\": \"hearth.device-run\", \"version\": \(DeviceRunReport.version)}"
        let log = "HEARTH-DEVICE-RUN-BEGIN\nHEARTH-DEVICE-RUN| \(body)\nHEARTH-DEVICE-RUN-END\n"
        let answers = Self.answers(log: log)
        try standIn.credentials(Self.key + ":" + Self.secret)
        try standIn.answer(answers)

        let result = try standIn.run(["run"])

        #expect(result.code == 2)
        #expect(result.error == "device-run: unexpected AttributeError: 'str' object has no attribute 'get'\n")
        #expect(try standIn.calls().filter { $0.tool == "curl" }.map(\.url) == answers.map(\.url))
        let folder = try #require(try standIn.runFolders().first)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["console.log", "device-run.json", "junit-77.xml"])
        #expect(try Data(contentsOf: folder.appendingPathComponent("device-run.json")) == Data((body + "\n").utf8))
        let said = result.output + result.error
        #expect(!said.contains(Self.key) && !said.contains(Self.secret))
    }

    @Test func `E-BENCH-7 a saved device list that is no list of devices is refused with exit 1`() throws {
        let standIn = try DeviceRunStandIn("pick-no-list")
        defer { standIn.remove() }
        let object = try standIn.file("object.json", "{\"devices\": []}")
        let numbers = try standIn.file("numbers.json", "[1]")

        let fromObject = try standIn.run(["pick", object])
        let fromNumbers = try standIn.run(["pick", numbers])

        #expect(fromObject.code == 1 && fromObject.error == "device-run: \(object) is not a list of devices\n")
        #expect(fromNumbers.code == 1 && fromNumbers.error == "device-run: \(numbers) is not a list of devices\n")
        #expect(fromObject.output == "" && fromNumbers.output == "")
        #expect(try standIn.calls().isEmpty)
    }

    @Test(arguments: ["", "ABCDE1234", "ABCDE123456", "abcde12345", "ABCDE-1234", "ABCDE 1234"])
    func `E-BENCH-7 a team id that is not ten letters or digits is refused`(team: String) throws {
        let standIn = try DeviceRunStandIn("team-" + DeviceRunStandIn.spelled(team))
        defer { standIn.remove() }
        try standIn.credentials(Self.key + ":" + Self.secret)

        let result = try standIn.run(["run", "--team", team])

        #expect(result.code == 1)
        #expect(result.error == "device-run: --team must be a development team id: ten upper-case letters or digits\n")
        #expect(try standIn.calls().isEmpty)
    }

    // MARK: E-BENCH-7 edge

    @Test func `E-BENCH-7 a team id goes to xcodebuild with automatic signing`() throws {
        let standIn = try DeviceRunStandIn("team-good")
        defer { standIn.remove() }
        try standIn.credentials(Self.key + ":" + Self.secret)
        try standIn.answer([.init("GET", Self.api + "/devices", 200, Self.devices)])
        try standIn.build(exit: 65, output: "error: stop here\n")

        _ = try standIn.run(["run", "--team", "ABCDE12345"])

        let build = try #require(try standIn.calls().first { $0.tool == "xcodebuild" })
        #expect(Array(build.args.suffix(3)) == ["-allowProvisioningUpdates", "DEVELOPMENT_TEAM=ABCDE12345", "CODE_SIGN_STYLE=Automatic"])
        #expect(!build.args.contains("CODE_SIGNING_ALLOWED=NO"))
    }

    @Test func `E-BENCH-7 a log named by the session's test answer is fetched and named by where it was found`() throws {
        let standIn = try DeviceRunStandIn("session")
        defer { standIn.remove() }
        let report = Self.report()
        let log = Self.deviceLog(report)
        let good = Self.answers(log: log)
        let other = "https://storage.example.invalid/runs/7/xcuitest.log?token=signed0123"
        // The session as `test.session_id`, its logs at two depths under `logs`, a video that is no log.
        let answers = Array(good[0...6]) + [
            .init("GET", Self.project + "/77", 200, "{\"status\": \"DONE\", \"success\": true, \"test\": {\"session_id\": \"xy-9\"}}"),
            .init(
                "GET", Self.api + "/tests/xy-9", 200,
                "{\"video\": \"https://storage.example.invalid/v.mp4\", \"logs\": {\"device\": \"\(Self.logURL)\", \"more\": [\"\(other)\"]}}"),
            .init("GET", Self.logURL, 200, log),
            .init("GET", other, 200, "an XCUITest log without a report\n"),
            good[10],
        ]
        try standIn.credentials(Self.key + ":" + Self.secret)
        try standIn.answer(answers)

        let result = try standIn.run(["run"])

        #expect(result.code == 0, "\(result.error)")
        let curls = try standIn.calls().filter { $0.tool == "curl" }
        #expect(curls.map(\.url) == answers.map(\.url))
        // The session's answer is the API's and carries the credentials; the logs' URLs are not and do not.
        #expect(curls[8].stdin == "user = \"\(Self.key):\(Self.secret)\"\n")
        #expect(curls[9].stdin == "" && curls[10].stdin == "")
        let folder = try #require(try standIn.runFolders().first)
        #expect(
            try String(contentsOf: folder.appendingPathComponent("console.log"), encoding: .utf8)
                == "==== run-77.logs.device\n" + log + "\n==== run-77.logs.more[0]\nan XCUITest log without a report\n\n")
        #expect(try Data(contentsOf: folder.appendingPathComponent("device-run.json")) == report.encoded())
    }

    @Test func `E-BENCH-7 a busy floor iPad a simulator and an iPad Pro 12.9 are not picked`() throws {
        let standIn = try DeviceRunStandIn("not-picked")
        defer { standIn.remove() }
        let list = try standIn.file("devices.json", Self.noFloor)

        let refused = try standIn.run(["pick", list])
        let rehearsal = try standIn.run(["pick", list, "--rehearsal"])
        let iPhones = try standIn.run(["pick", try standIn.file("phones.json", "[{\"name\": \"iPhone 15\", \"version\": \"17\"}]"), "--rehearsal"])

        #expect(refused.code == 1)
        #expect(refused.error.hasPrefix("device-run: TestingBot offers no available iPad (9th generation) (iPad12,1 or iPad12,2): 3 real iPad(s)"))
        #expect(rehearsal.code == 0)
        #expect(rehearsal.output.hasPrefix("device: iPad Pro 12.9, iOS 18.0, iPad13,8 (a rehearsal: its report is not evidence)\n"))
        let notJSON = try standIn.file("broken.json", "[{")
        let broken = try standIn.run(["pick", notJSON])
        let missing = try standIn.run(["pick", notJSON + ".absent"])
        #expect(broken.code == 1 && broken.error == "device-run: \(notJSON) is not JSON\n")
        #expect(missing.code == 1 && missing.error == "device-run: cannot read \(notJSON).absent\n")
        #expect(iPhones.code == 1)
        #expect(
            iPhones.error == "device-run: TestingBot offers no available real iPad at all: 0 real iPad(s) offered, "
                + "0 an iPad (9th generation), 0 of those available\n")
    }

    @Test func `E-BENCH-7 a rehearsal run writes a report that is no evidence and says so`() throws {
        let standIn = try DeviceRunStandIn("rehearsal")
        defer { standIn.remove() }
        let report = Self.report(DeviceIdentity(model: "iPad13,8", gpu: "Apple M1 GPU", system: "Version 27.0"))
        #expect(!report.evidence)
        try standIn.credentials(Self.key + ":" + Self.secret)
        try standIn.answer(Self.answers(log: Self.deviceLog(report), devices: Self.noFloor))

        let result = try standIn.run(["run", "--rehearsal"])

        #expect(result.code == 0, "\(result.error)")
        let lines = result.output.split(separator: "\n").map(String.init)
        #expect(lines.first == "device: iPad Pro 12.9, iOS 18.0, iPad13,8 (a rehearsal: its report is not evidence)")
        #expect(lines.contains("evidence: false (a rehearsal: not the floor device, or the run did not finish)"))
        let folder = try #require(try standIn.runFolders().first)
        #expect(try Data(contentsOf: folder.appendingPathComponent("device-run.json")) == report.encoded())
        let start = try standIn.calls().filter { $0.tool == "curl" }[3]
        #expect(start.body == "{\"capabilities\":[{\"deviceName\":\"iPad Pro 12.9\",\"platformName\":\"iOS\",\"realDevice\":true}]}")
    }

    @Test func `E-BENCH-7 the script's self-test passes with its properties and calls nothing`() throws {
        let standIn = try DeviceRunStandIn("self-test")
        defer { standIn.remove() }

        let result = try standIn.run(["--self-test"])

        let last = result.output.split(separator: "\n").last.map(String.init) ?? ""
        let counts = last.replacingOccurrences(of: "device-run self-test: ", with: "").split(separator: "/").compactMap { Int($0) }
        #expect(result.code == 0, "\(result.output)")
        #expect(!result.output.contains("FAIL"))
        #expect(counts.count == 2 && counts.first == counts.last)
        // 31 checks as built (HE-176), the seeded properties among them.
        #expect((counts.first ?? 0) >= 31)
        #expect(try standIn.calls().isEmpty)
        let script = try Repo.read("scripts/device-run")
        for property in [
            "(1000 seeded logs)", "(1000 seeded cuts)", "(1000 seeded shuffles)", "(1000 seeded texts)",
            "a carried report under any prefix and among other lines comes back byte for byte (1000 seeded logs)",
            "a zip keeps a symlink as a symlink and does not walk a linked folder",
        ] {
            #expect(script.contains(property), "\(property)")
        }
        #expect(script.contains("rng = random.Random(158)"))
    }

    // MARK: E-BENCH-6

    @Test(arguments: [0o600, 0o400])
    func `E-BENCH-6 a credentials file of mode 600 or 400 is read and reaches curl on stdin only and for the API host only`(mode: Int) throws {
        let standIn = try DeviceRunStandIn("credentials-\(String(mode, radix: 8))")
        defer { standIn.remove() }
        try standIn.credentials(Self.key + ":" + Self.secret, mode: mode)
        try standIn.answer(Self.answers(log: Self.deviceLog(Self.report())))

        let result = try standIn.run(["run"])

        #expect(result.code == 0, "\(result.error)")
        let curls = try standIn.calls().filter { $0.tool == "curl" }
        #expect(curls.count == 11)
        for call in curls {
            #expect(!call.args.joined(separator: " ").contains(Self.key) && !call.args.joined(separator: " ").contains(Self.secret))
            if call.url.hasPrefix("https://api.testingbot.com/") {
                #expect(call.stdin == "user = \"\(Self.key):\(Self.secret)\"\n", "\(call.url)")
                #expect(call.args.contains("--config"))
            } else {
                #expect(call.stdin == "", "\(call.url)")
                #expect(!call.args.contains("--config"))
            }
            // Only https, also after a redirect.
            #expect(call.args.joined(separator: " ").contains("--proto =https"))
        }
    }

    @Test func `E-BENCH-6 a missing credentials file is refused before anything is built or called`() throws {
        let standIn = try DeviceRunStandIn("credentials-missing")
        defer { standIn.remove() }
        try standIn.answer(Self.answers(log: ""))

        let result = try standIn.run(["run"])

        #expect(result.code == 1)
        #expect(result.output == "")
        #expect(result.error == "device-run: no ~/.testingbot: write one line KEY:SECRET there and chmod 600 it\n")
        #expect(try standIn.calls().isEmpty)
    }

    @Test func `E-BENCH-6 a folder where the credentials file should be is refused`() throws {
        let standIn = try DeviceRunStandIn("credentials-folder")
        defer { standIn.remove() }
        let folder = standIn.home.appendingPathComponent(".testingbot")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }

        let result = try standIn.run(["run"])

        #expect(result.code == 1)
        #expect(result.error == "device-run: ~/.testingbot is not a file\n")
        #expect(try standIn.calls().isEmpty)
    }

    @Test(arguments: [0o644, 0o640, 0o604, 0o700, 0o610, 0o601])
    func `E-BENCH-6 a mode wider than 600 is refused`(mode: Int) throws {
        let standIn = try DeviceRunStandIn("credentials-mode-\(String(mode, radix: 8))")
        defer { standIn.remove() }
        try standIn.credentials(Self.key + ":" + Self.secret, mode: mode)
        try standIn.answer(Self.answers(log: ""))

        let result = try standIn.run(["run"])

        let octal = String(mode, radix: 8)
        #expect(result.code == 1)
        #expect(result.error == "device-run: ~/.testingbot has mode 0\(octal); it must be 600 (chmod 600 ~/.testingbot)\n")
        #expect(try standIn.calls().isEmpty)
    }

    @Test(arguments: [0o000, 0o200])
    func `E-BENCH-6 a credentials file that cannot be read is refused as unreadable and not as malformed`(mode: Int) throws {
        let standIn = try DeviceRunStandIn("credentials-unreadable-\(String(mode, radix: 8))")
        defer { standIn.remove() }
        try standIn.credentials(Self.key + ":" + Self.secret, mode: mode)
        try standIn.answer(Self.answers(log: ""))

        let result = try standIn.run(["run"])

        #expect(result.code == 1)
        #expect(result.output == "")
        #expect(result.error == "device-run: ~/.testingbot cannot be read (mode \(String(format: "%04o", mode))): chmod 600 ~/.testingbot\n")
        #expect(try standIn.calls().isEmpty)
        #expect(try standIn.runFolders().isEmpty)
    }

    @Test(arguments: ["", "\n", "qqqq", ":qqqq", "qqqq:", "qqqq:qqqq:qqqq", "qqqq:qqqq\nqqqq", "qqqq :qqqq", "qqqq:qq\"qq", "qqqq:qqqq\r\n", "qqqq:qq\u{E9}qq"])
    func `E-BENCH-6 a line that is not KEY:SECRET is refused without being shown`(line: String) throws {
        let standIn = try DeviceRunStandIn("credentials-line-" + DeviceRunStandIn.spelled(line))
        defer { standIn.remove() }
        try standIn.credentials(line)
        try standIn.answer(Self.answers(log: ""))

        let result = try standIn.run(["run"])

        #expect(result.code == 1)
        #expect(result.error == "device-run: ~/.testingbot is not one line KEY:SECRET (letters, digits, '.', '_' or '-' on each side)\n")
        #expect(!result.error.contains("qq"))
        #expect(try standIn.calls().isEmpty)
    }

    @Test func `E-BENCH-6 no key or secret in any output or written file even when the responses echo them`() throws {
        let standIn = try DeviceRunStandIn("echo")
        defer { standIn.remove() }
        let echo = " \(Self.key):\(Self.secret) key=\(Self.key) secret=\(Self.secret)"
        let report = Self.report()
        try standIn.credentials(Self.key + ":" + Self.secret)
        try standIn.answer(Self.answers(log: Self.deviceLog(report, echo: echo), echo: ", \"note\": \"\(echo)\""))
        try standIn.build(exit: 0, output: "note: \(Self.secret)\n")

        let result = try standIn.run(["run"])

        #expect(result.code == 0, "\(result.error)")
        let said = result.output + result.error
        #expect(!said.contains(Self.key) && !said.contains(Self.secret))
        // No signed URL either: a log is named by where it was found.
        #expect(!said.contains("signed0123"))
        for file in try standIn.writtenFiles() {
            let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
            #expect(!text.contains(Self.key) && !text.contains(Self.secret), "\(file.path)")
            #expect(!text.contains("signed0123"), "\(file.path)")
        }
        let folder = try #require(try standIn.runFolders().first)
        let console = try String(contentsOf: folder.appendingPathComponent("console.log"), encoding: .utf8)
        #expect(console.contains("launching dev.hearth.DeviceRunner [***]:[***] key=[***] secret=[***]"))
        // The report itself came through as it was.
        #expect(try Data(contentsOf: folder.appendingPathComponent("device-run.json")) == report.encoded())
        for call in try standIn.calls() {
            let args = call.args.joined(separator: " ")
            #expect(!args.contains(Self.key) && !args.contains(Self.secret), "\(call.tool)")
        }
    }

    @Test func `E-BENCH-6 a final newline is taken and the self-test reads no credentials`() throws {
        let standIn = try DeviceRunStandIn("newline")
        defer { standIn.remove() }
        try standIn.credentials(Self.key + ":" + Self.secret + "\n")
        try standIn.answer([.init("GET", Self.api + "/devices", 200, Self.noFloor)])

        let withNewline = try standIn.run(["run"])
        // HOME holds no credentials file for the self-test: it passes without one.
        try FileManager.default.removeItem(at: standIn.home.appendingPathComponent(".testingbot"))
        let selfTest = try standIn.run(["--self-test"])

        // The credentials were taken: the run went as far as the device list and stopped at the pick.
        #expect(withNewline.code == 1)
        #expect(withNewline.error.hasPrefix("device-run: TestingBot offers no available iPad (9th generation)"))
        #expect(try standIn.calls().first?.stdin == "user = \"\(Self.key):\(Self.secret)\"\n")
        #expect(selfTest.code == 0)
    }
}

/// A folder for one run of `scripts/device-run` with no network: `home` (its `HOME`), `bin` (the stand-in
/// `curl` and `xcodebuild`, first on `PATH`), `runs` and `derived` (its `--runs` and `--derived-data`).
struct DeviceRunStandIn {
    /// One recorded answer: the call it answers and what curl gives back.
    struct Answer: Encodable, Sendable {
        let method: String
        let url: String
        let status: Int
        let body: String
        let curlExit: Int

        init(_ method: String, _ url: String, _ status: Int, _ body: String, curlExit: Int = 0) {
            self.method = method
            self.url = url
            self.status = status
            self.body = body
            self.curlExit = curlExit
        }
    }

    /// One call of a stand-in, as it recorded it.
    struct Call: Decodable {
        /// A zip sent as a form file: its entries' names and modes, and each symlink entry's target.
        struct Upload: Decodable {
            let names: [String]
            let modes: [Int]
            let links: [String: String]
        }

        let tool: String
        let args: [String]
        let stdin: String
        let method: String
        let url: String
        /// The `--header` values, and the request body sent from a file with `--data-binary @file`.
        let headers: [String]
        let body: String
        let uploads: [String: Upload]
    }

    let url: URL
    var home: URL { url.appendingPathComponent("home") }
    var bin: URL { url.appendingPathComponent("bin") }
    var runs: URL { url.appendingPathComponent("runs") }
    var derived: URL { url.appendingPathComponent("derived") }

    static let curl = #"""
        #!/usr/bin/env python3
        import json, os, stat, sys, zipfile
        here = os.path.dirname(os.path.abspath(__file__))
        args = sys.argv[1:]
        stdin = sys.stdin.read() if "--config" in args else ""
        def after(o):
            return args[args.index(o) + 1] if o in args else ""
        def many(o):
            return [args[i + 1] for i, a in enumerate(args) if a == o]
        uploads = {}
        for spec in many("--form"):
            name, path = spec.split("=@", 1)
            with zipfile.ZipFile(path) as z:
                infos = z.infolist()
                uploads[name] = {"names": [i.filename for i in infos], "modes": [(i.external_attr >> 16) & 0o777 for i in infos],
                                 "links": {i.filename: z.read(i).decode() for i in infos if stat.S_ISLNK(i.external_attr >> 16)}}
        body = ""
        if after("--data-binary").startswith("@"):
            with open(after("--data-binary")[1:]) as f:
                body = f.read()
        call = {"tool": "curl", "args": args, "stdin": stdin, "method": after("--request"), "url": args[-1],
                "headers": many("--header"), "body": body, "uploads": uploads}
        with open(os.path.join(here, "calls.jsonl"), "a") as f:
            f.write(json.dumps(call) + "\n")
        with open(os.path.join(here, "calls.jsonl")) as f:
            n = sum(1 for line in f if json.loads(line)["tool"] == "curl") - 1
        with open(os.path.join(here, "answers.json")) as f:
            answers = json.load(f)
        if n >= len(answers) or answers[n]["method"] != call["method"] or answers[n]["url"] != call["url"]:
            sys.stderr.write("stand-in: an unexpected call %s %s\n" % (call["method"], call["url"]))
            sys.exit(99)
        answer = answers[n]
        if answer["curlExit"]:
            sys.stderr.write("stand-in: could not resolve\n")
            sys.exit(answer["curlExit"])
        with open(after("--output"), "w") as f:
            f.write(answer["body"])
        sys.stdout.write(str(answer["status"]))
        """#

    static let xcodebuild = #"""
        #!/usr/bin/env python3
        import json, os, sys
        here = os.path.dirname(os.path.abspath(__file__))
        args = sys.argv[1:]
        with open(os.path.join(here, "calls.jsonl"), "a") as f:
            f.write(json.dumps({"tool": "xcodebuild", "args": args, "stdin": "", "method": "", "url": "", "headers": [], "body": "", "uploads": {}}) + "\n")
        with open(os.path.join(here, "build.json")) as f:
            build = json.load(f)
        sys.stdout.write(build["output"])
        if build["exit"] or not build["products"]:
            sys.exit(build["exit"])
        products = os.path.join(args[args.index("-derivedDataPath") + 1], "Build", "Products", "Release-iphoneos")
        for path, mode in (("DeviceRunner.app/DeviceRunner", 0o755), ("DeviceRunner.app/Info.plist", 0o644),
                           ("DeviceRunnerUITests-Runner.app/DeviceRunnerUITests-Runner", 0o755),
                           ("DeviceRunnerUITests-Runner.app/PlugIns/DeviceRunnerUITests.xctest/DeviceRunnerUITests", 0o755)):
            full = os.path.join(products, path)
            os.makedirs(os.path.dirname(full), exist_ok=True)
            with open(full, "w") as f:
                f.write("stand-in " + path)
            os.chmod(full, mode)
        os.symlink("DeviceRunnerUITests-Runner", os.path.join(products, "DeviceRunnerUITests-Runner.app", "current"))
        """#

    init(_ name: String) throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("hearth-device-run-\(name)-\(ProcessInfo.processInfo.processIdentifier)")
        remove()
        for folder in [home, bin] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for (tool, text) in [("curl", Self.curl), ("xcodebuild", Self.xcodebuild)] {
            let file = bin.appendingPathComponent(tool)
            try text.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        try answer([])
        try build(exit: 0, output: "")
    }

    /// Writes `~/.testingbot` of this run's `HOME`.
    func credentials(_ text: String, mode: Int = 0o600) throws {
        let file = home.appendingPathComponent(".testingbot")
        try text.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
    }

    func answer(_ answers: [Answer]) throws {
        try JSONEncoder().encode(answers).write(to: bin.appendingPathComponent("answers.json"))
    }

    /// What the stand-in `xcodebuild` says and exits with, and whether a green build leaves its products.
    func build(exit: Int, output: String, products: Bool = true) throws {
        let json = try JSONSerialization.data(withJSONObject: ["exit": exit, "output": output, "products": products])
        try json.write(to: bin.appendingPathComponent("build.json"))
    }

    /// Takes the stand-in `tool` away and leaves `bin` alone on `PATH`, with a `python3` there that runs this
    /// Mac's by its absolute path: a run that finds no `curl` or no `xcodebuild` anywhere.
    func without(_ tool: String) throws {
        try FileManager.default.removeItem(at: bin.appendingPathComponent(tool))
        let python = try Self.interpreter()
        let wrapper = bin.appendingPathComponent("python3")
        try "#!/bin/sh\nexec '\(python)' \"$@\"\n".write(to: wrapper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
        try "".write(to: bin.appendingPathComponent("alone"), atomically: true, encoding: .utf8)
    }

    /// The absolute path of the `python3` on this process's `PATH`, as it names itself.
    static func interpreter() throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-I", "-c", "import sys; print(sys.executable)"]
        let output = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        try process.run()
        let said = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let path = String(decoding: said, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return try #require(path.hasPrefix("/") ? path : nil, "python3 names no absolute path: \(path)")
    }

    func file(_ name: String, _ text: String) throws -> String {
        let file = url.appendingPathComponent(name)
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file.path
    }

    /// Runs the script from the checkout's root, as the owner would, with this folder's `HOME`, stand-ins,
    /// `--runs` and `--derived-data`, and no wait between polls.
    func run(_ arguments: [String]) throws -> (code: Int32, output: String, error: String) {
        var command = ["python3", "-I", Repo.root.appendingPathComponent("scripts/device-run").path] + arguments
        if arguments.first == "run" {
            command += ["--runs", runs.path, "--derived-data", derived.path, "--poll-seconds", "0"]
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = command
        process.currentDirectoryURL = Repo.root
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        let alone = FileManager.default.fileExists(atPath: bin.appendingPathComponent("alone").path)
        environment["PATH"] = alone ? bin.path : bin.path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        environment["LLVM_PROFILE_FILE"] = nil
        process.environment = environment
        let output = Pipe()
        let error = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = error
        try process.run()
        let said = output.fileHandleForReading.readDataToEndOfFile()
        let complained = error.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: said, as: UTF8.self), String(decoding: complained, as: UTF8.self))
    }

    /// Every call the stand-ins recorded, in order.
    func calls() throws -> [Call] {
        let file = bin.appendingPathComponent("calls.jsonl")
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map {
            try JSONDecoder().decode(Call.self, from: Data($0.utf8))
        }
    }

    /// The folders the run wrote under `runs`.
    func runFolders() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: runs.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: runs, includingPropertiesForKeys: nil).sorted { $0.path < $1.path }
    }

    /// Every file the run wrote: under `runs` and under `derived`.
    func writtenFiles() throws -> [URL] {
        var files = [URL]()
        for folder in [runs, derived] {
            guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { continue }
            for case let file as URL in walker where (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                files.append(file)
            }
        }
        return files
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    /// A folder name for an argument: its characters as numbers, so two arguments never share a folder.
    static func spelled(_ text: String) -> String {
        "x" + text.unicodeScalars.map { String($0.value) }.joined(separator: "-")
    }
}
#endif
