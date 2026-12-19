#if os(macOS)
import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// E-BENCH-4: the report of a device run.
@Suite struct DeviceRunReportTests {
    static let floor = DeviceIdentity(model: "iPad12,1", gpu: "Apple A13 GPU", system: "Version 27.0 (Build 24A1)")
    static let scene = DeviceRunReport.Scene(name: "peak-wave", frames: 90, ticksPerSecond: 30, fullestSortables: 220)

    /// A finished run whose samples are exact in a `Double`.
    static func finished() -> RunMeasurements {
        var run = RunMeasurements()
        run.finished = true
        run.frames = 4
        run.intervals = [16.5, 16.75, 17, 16.5]
        run.presentedIntervals = [16.75, 17.25, 16.5]
        run.cpu = [1.5, 0.5, 1.25, 0.75]
        run.sort = [0.25, 0.5]
        run.sortPairTests = 321
        run.textureBytes = 245_760
        run.footprintBytes = 50_000_000
        return run
    }

    static func summary(count: Int, max: String, p50: String, p99: String) -> SceneJSON {
        .object(["count": .int(count), "max": .number(max), "p50": .number(p50), "p99": .number(p99)])
    }

    static func check(
        _ id: String, _ measure: String, _ value: SceneJSON, limit: String, unit: String, source: String, _ verdict: String
    ) -> SceneJSON {
        .object([
            "id": .string(id), "limit": .number(limit), "measure": .string(measure), "source": .string(source),
            "unit": .string(unit), "value": value, "verdict": .string(verdict),
        ])
    }

    @Test func `E-BENCH-4 the report of a finished run encodes canonically with every check`() throws {
        let report = DeviceRunReport(device: Self.floor, scene: Self.scene, measurements: Self.finished())
        let target = DeviceBudgets.targetInterval
        let expected = SceneJSON.object([
            "format": .string("hearth.device-run"),
            "version": .int(3),
            "evidence": .bool(true),
            "device": .object([
                "floor": .bool(true), "gpu": .string("Apple A13 GPU"), "model": .string("iPad12,1"),
                "system": .string("Version 27.0 (Build 24A1)"),
            ]),
            "scene": .object([
                "frames": .int(90), "fullestSortables": .int(220), "name": .string("peak-wave"), "ticksPerSecond": .int(30),
            ]),
            "display": .object([
                "cpuMs": Self.summary(count: 4, max: "1.5", p50: "0.75", p99: "1.5"),
                // A run without a breakdown (HE-182): the key is there and null.
                "cpuPhases": .null,
                "finished": .bool(true),
                "frames": .int(4),
                "framesRefused": .int(0),
                "framesUnderRate": .int(0),
                // A run without GPU samples (HE-187): the key is there and null.
                "gpuMs": .null,
                // A run without glass frames (HE-183): the key is there and null.
                "lateFrames": .null,
                "presentedIntervalMs": Self.summary(count: 3, max: "17.25", p50: "16.75", p99: "17.25"),
                "presentsDropped": .int(0),
                "targetIntervalMs": .number("16.666666666666668"),
                "tickIntervalMs": Self.summary(count: 4, max: "17", p50: "16.5", p99: "17"),
            ]),
            // A run without a paced sort (HE-186): the key is there and null.
            "sort": .object([
                "paced": .null, "pairTestsMax": .int(321), "timeMs": Self.summary(count: 2, max: "0.5", p50: "0.25", p99: "0.5"),
            ]),
            "memory": .object(["footprintBytes": .number("50000000"), "textureBytes": .int(245_760)]),
            "checks": .array([
                Self.check("D-WAVE-1", "presented interval deviation from target, p99", .double(17.25 - target), limit: "1", unit: "ms", source: "D-PACE-1", "within"),
                Self.check("D-WAVE-1", "presented intervals over 1.5x target", .number("0"), limit: "0", unit: "frames", source: "D-HITCH-1", "within"),
                Self.check("D-WAVE-1", "presents dropped", .number("0"), limit: "0", unit: "presents", source: "D-HITCH-1", "within"),
                Self.check("D-WAVE-1", "link ticks skipped", .number("0"), limit: "0", unit: "ticks", source: "D-HITCH-1", "within"),
                Self.check("D-WAVE-1", "CPU per frame, p99", .number("1.5"), limit: "2", unit: "ms", source: "D-GPU-1", "within"),
                Self.check("D-WAVE-1", "frames refused", .number("0"), limit: "0", unit: "frames", source: "D-WAVE-1", "within"),
                Self.check("D-WAVE-1", "frames presented under 60", .number("0"), limit: "0", unit: "frames", source: "D3", "within"),
                Self.check("D-WAVE-2", "sort per frame, p99", .number("0.5"), limit: "1", unit: "ms", source: "D-SORT-1", "within"),
                Self.check("D-WAVE-3", "resident texture bytes", .number("245760"), limit: "64000000", unit: "bytes", source: "D-MEM-1", "within"),
            ]),
        ])
        let bytes = report.encoded()
        #expect(try SceneJSON.parse([UInt8](bytes)) == expected)
        // Canonical: the bytes are the scene file's spelling of that value, and end in one newline.
        #expect(bytes == Data(expected.written()))
        #expect(bytes.last == 0x0A)
        #expect(DeviceRunReport.format == "hearth.device-run" && DeviceRunReport.version == 3)
        #expect(report.evidence)
        // The schema names every key the file holds.
        let schema = try Repo.read("docs/schema/device-run.md")
        for key in ["format", "version", "evidence", "device", "floor", "gpu", "model", "system", "scene", "frames",
                    "fullestSortables", "name", "ticksPerSecond", "display", "cpuMs", "finished", "framesRefused",
                    "framesUnderRate", "presentedIntervalMs", "presentsDropped", "tickIntervalMs", "targetIntervalMs", "sort", "pairTestsMax", "timeMs", "memory",
                    "footprintBytes", "textureBytes", "checks", "id", "limit", "measure", "source", "unit", "value",
                    "verdict", "count", "max", "p50", "p99"] {
            #expect(schema.contains("`\(key)`"), "\(key)")
        }
        #expect(schema.contains("`hearth.device-run`"))
        // The schema is version 3's and lists every check, and the version the script reads is the report's.
        #expect(schema.contains("`hearth.device-run`, version 3"))
        #expect(schema.contains("| `version` | integer | `3` |"))
        for check in report.checks {
            #expect(schema.contains("| \(check.id) | \(check.measure) |"), "\(check.measure)")
        }
        #expect(try Repo.read("scripts/device-run").contains("REPORT_VERSION = \(DeviceRunReport.version)\n"))
        // A dropped present is written as counted.
        var dropped = Self.finished()
        dropped.presentsDropped = 3
        let display = try SceneValue(json: SceneJSON.parse([UInt8](
            DeviceRunReport(device: Self.floor, scene: Self.scene, measurements: dropped).encoded())), path: "")
            .members().value("display").members()
        #expect(try display.value("presentsDropped").int() == 3)
    }

    @Test func `E-BENCH-4 a run that measured nothing reports null and notMeasured`() throws {
        let report = DeviceRunReport(device: Self.floor, scene: Self.scene, measurements: RunMeasurements())
        let root = SceneValue(json: try SceneJSON.parse([UInt8](report.encoded())), path: "")
        let members = try root.members()
        #expect(try members.value("evidence").bool() == false)
        let display = try members.value("display").members()
        #expect(try display.value("cpuMs").isNull && display.value("tickIntervalMs").isNull)
        #expect(try display.value("presentedIntervalMs").isNull)
        #expect(try display.value("frames").int() == 0 && display.value("presentsDropped").int() == 0)
        #expect(try members.value("sort").members().value("timeMs").isNull)
        let memory = try members.value("memory").members()
        #expect(try memory.value("footprintBytes").isNull && memory.value("textureBytes").isNull)
        let checks = try members.value("checks").elements()
        #expect(checks.count == 9)
        for check in checks {
            #expect(try check.members().value("value").isNull)
            #expect(try check.members().value("verdict").string() == "notMeasured")
        }
        #expect(report.lines.count == 12)
        #expect(report.lines.suffix(9).allSatisfy { $0.hasSuffix(": notMeasured") })
        #expect(report.lines[5] == "D-WAVE-1 presents dropped: - presents, limit 0 (D-HITCH-1): notMeasured")
        #expect(report.lines[10] == "D-WAVE-2 sort per frame, p99: - ms, limit 1 (D-SORT-1): notMeasured")
    }

    @Test func `E-BENCH-4 over the budget is said as over`() throws {
        var run = Self.finished()
        run.intervals.append(40)
        run.presentedIntervals.append(40)
        run.cpu.append(2.5)
        run.sort.append(1.5)
        run.textureBytes = 64_000_001
        run.refusedFrames = 1
        run.framesUnderRate = 3
        run.presentsDropped = 2
        let report = DeviceRunReport(device: Self.floor, scene: Self.scene, measurements: run)
        #expect(report.checks.map(\.verdict) == Array(repeating: .over, count: 9))
        #expect(report.checks.map(\.value) == [40 - DeviceBudgets.targetInterval, 1, 2, 1, 2.5, 1, 3, 1.5, 64_000_001])
        // Over is still evidence: the report says what was measured.
        #expect(report.evidence)
        // One measure past its limit leaves the others as they were.
        var one = Self.finished()
        one.textureBytes = 64_000_000
        one.cpu = [2]
        one.sort = [DeviceBudgets.sort.nextUp]
        let verdicts = DeviceRunReport(device: Self.floor, scene: Self.scene, measurements: one).checks.map(\.verdict)
        #expect(verdicts == [.within, .within, .within, .within, .within, .within, .within, .over, .within])
    }

    @Test func `E-BENCH-4 a run off the floor device or unfinished is no evidence`() {
        let mac = DeviceIdentity(model: "arm64", gpu: "Apple M1 Pro", system: "Version 15.0")
        var unfinished = Self.finished()
        unfinished.finished = false
        func report(_ device: DeviceIdentity, _ run: RunMeasurements) -> DeviceRunReport {
            DeviceRunReport(device: device, scene: Self.scene, measurements: run)
        }
        #expect(report(Self.floor, Self.finished()).evidence)
        #expect(!report(Self.floor, unfinished).evidence)
        #expect(!report(mac, Self.finished()).evidence)
        #expect(!report(mac, unfinished).evidence)
        // And the report says which, in words.
        #expect(report(Self.floor, Self.finished()).lines[2] == "evidence: a finished run on the floor device")
        #expect(report(Self.floor, unfinished).lines[2] == "not evidence: the run did not finish")
        #expect(report(mac, Self.finished()).lines[2] == "not evidence: not the floor device")
        #expect(report(mac, unfinished).lines[2] == "not evidence: not the floor device")
    }

    @Test func `E-BENCH-4 the lines say what ran where and every check`() {
        let lines = DeviceRunReport(device: Self.floor, scene: Self.scene, measurements: Self.finished()).lines
        #expect(lines.count == 12)
        #expect(lines[0] == "peak-wave: 90 frames, 220 movers at the fullest")
        #expect(lines[1] == "iPad12,1, Apple A13 GPU, Version 27.0 (Build 24A1)")
        #expect(lines[3] == "D-WAVE-1 presented interval deviation from target, p99: \(DeviceRunReport.text(17.25 - DeviceBudgets.targetInterval)) ms, limit 1 (D-PACE-1): within")
        #expect(lines[4] == "D-WAVE-1 presented intervals over 1.5x target: 0 frames, limit 0 (D-HITCH-1): within")
        #expect(lines[5] == "D-WAVE-1 presents dropped: 0 presents, limit 0 (D-HITCH-1): within")
        #expect(lines[6] == "D-WAVE-1 link ticks skipped: 0 ticks, limit 0 (D-HITCH-1): within")
        #expect(lines[7] == "D-WAVE-1 CPU per frame, p99: 1.5 ms, limit 2 (D-GPU-1): within")
        #expect(lines[11] == "D-WAVE-3 resident texture bytes: 245760 bytes, limit 64000000 (D-MEM-1): within")
        #expect(DeviceRunReport.text(2) == "2")
        #expect(DeviceRunReport.text(0.125) == "0.125")
        #expect(DeviceRunReport.text(-3) == "-3")
    }

    @Test func `E-BENCH-4 the floor is iPad12,1 and iPad12,2 and nothing else`() {
        func floor(_ model: String) -> Bool { DeviceIdentity(model: model, gpu: "", system: "").isFloor }
        #expect(floor("iPad12,1") && floor("iPad12,2"))
        #expect(DeviceIdentity.floorModels == ["iPad12,1", "iPad12,2"])
        // The 8th and 10th generation, a Pro, an iPhone of the same chip, the Mac and the Simulator, near misses.
        for model in ["iPad11,6", "iPad13,18", "iPad8,11", "iPhone12,8", "arm64", "x86_64", "", "iPad12,3", "iPad12,10",
                      "ipad12,1", "iPad12,1 ", " iPad12,1", "iPad12"] {
            #expect(!floor(model), "\(model)")
        }
    }

    @Test func `E-BENCH-4 this Mac is not the floor`() {
        let here = DeviceIdentity.current(gpu: "test")
        #expect(!here.isFloor)
        #expect(here.gpu == "test")
        #expect(here.model == DeviceIdentity.machine())
        // The machine is named: an architecture on a Mac, never empty and never a NUL inside.
        #expect(!here.model.isEmpty && !here.model.contains("\0"))
        #expect(["arm64", "x86_64"].contains(here.model))
        #expect(here.system == ProcessInfo.processInfo.operatingSystemVersionString)
        let report = DeviceRunReport(device: here, scene: Self.scene, measurements: Self.finished())
        #expect(!report.evidence)
    }

    @Test func `E-BENCH-4 the same run encodes to the same bytes and a changed sample to others`() {
        let report = DeviceRunReport(device: Self.floor, scene: Self.scene, measurements: Self.finished())
        let again = DeviceRunReport(device: Self.floor, scene: Self.scene, measurements: Self.finished())
        #expect(report == again)
        #expect(report.encoded() == again.encoded())
        // The order the samples came in is not in the file; a sample's value is.
        var reordered = Self.finished()
        reordered.cpu.reverse()
        #expect(DeviceRunReport(device: Self.floor, scene: Self.scene, measurements: reordered).encoded() == report.encoded())
        var changed = Self.finished()
        changed.cpu[0] = 1.75
        #expect(DeviceRunReport(device: Self.floor, scene: Self.scene, measurements: changed).encoded() != report.encoded())
        var device = Self.finished()
        device.footprintBytes = 50_000_001
        #expect(DeviceRunReport(device: Self.floor, scene: Self.scene, measurements: device).encoded() != report.encoded())
        // A footprint past an Int is written whole.
        device.footprintBytes = .max
        let text = String(decoding: DeviceRunReport(device: Self.floor, scene: Self.scene, measurements: device).encoded(), as: UTF8.self)
        #expect(text.contains("\"footprintBytes\": 18446744073709551615"))
    }
}
#endif
