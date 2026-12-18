#if os(macOS)
import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// E-BENCH-10 (HE-182): the run's CPU time per frame broken down by the phases of the frame path, over the fake loop
/// with a scripted stopwatch, and as the report writes it.
@MainActor
@Suite struct DeviceRunPhaseTests {
    static let ms: UInt64 = 1_000_000

    /// One sample per phase, in `CPUPhase` order.
    static func phases(_ values: [Double]) -> [CPUPhase: [Double]] {
        Dictionary(uniqueKeysWithValues: zip(CPUPhase.allCases, values.map { [$0] }))
    }

    /// The rig with a submitter that tells `phases` on every submit.
    static func rig(_ phases: [FramePhase] = FramePhase.allCases, warmup: Double = 2 * RunRig.tick) throws -> RunRig {
        let rig = try RunRig(warmup: warmup, display: 10 * RunRig.tick)
        rig.submitter.phases = phases
        return rig
    }

    // MARK: The run

    @Test func `E-BENCH-10 a measured frame is broken down into its seven phases`() throws {
        let rig = try Self.rig()
        rig.fire()
        rig.fire()
        #expect(rig.watch.readings == 0)
        // The end of `frame(for:)`, the six marks, `onPresented`.
        rig.watch.script = [10, 20, 50, 60, 100, 160, 170, 200].map { $0 * Self.ms }
        rig.fire()
        #expect(rig.watch.readings == 8)
        #expect(rig.run.measurements.cpu == [190])
        #expect(rig.run.measurements.cpuPhases == Self.phases([10, 30, 10, 40, 60, 10, 30]))
        // The next frame's are its own and follow in every list.
        rig.fire()
        #expect(rig.run.measurements.cpu == [190, 7])
        #expect(CPUPhase.allCases.allSatisfy { rig.run.measurements.cpuPhases[$0]?.count == 2 })
        #expect(rig.run.measurements.cpuPhases[.loop] == [30, 1])
        #expect(rig.watch.readings == 16)
    }

    @Test func `E-BENCH-10 attach sets the hook and stop clears it`() throws {
        let rig = try Self.rig()
        #expect(rig.loop.onPhase != nil && rig.submitter.onPhase != nil)
        rig.run.stop()
        #expect(rig.loop.onPhase == nil && rig.submitter.onPhase == nil)
        // The loop's hook is the submitter's.
        var told: [FramePhase] = []
        rig.loop.onPhase = { told.append($0) }
        rig.submitter.onPhase?(.encoded)
        #expect(told == [.encoded])
    }

    @Test func `E-BENCH-10 marks outside a measured frame read no stopwatch`() throws {
        let rig = try RunRig()
        rig.submitter.phases = FramePhase.allCases
        // Nothing described: a mark reads nothing.
        rig.run.passed(.sortBegins)
        #expect(rig.watch.readings == 0)
        // Warm-up frames pass every phase and read nothing.
        rig.fire()
        rig.fire()
        #expect(rig.watch.readings == 0 && rig.run.measurements.cpuPhases.isEmpty)
        // Four measured frames: eight readings each. The frame that ends the run reads none.
        for _ in 0..<5 { rig.fire() }
        #expect(rig.run.measurements.finished)
        #expect(rig.watch.readings == 32)
        #expect(rig.run.measurements.cpuPhases == CPUPhase.allCases.reduce(into: [:]) { $0[$1] = [1, 1, 1, 1] })
        // After the end a frame the host asks for passes every phase and reads nothing.
        rig.loop.setNeedsFrame()
        rig.fire()
        rig.run.passed(.sortBegins)
        #expect(rig.watch.readings == 32)
    }

    @Test func `E-BENCH-10 a refused frame's marks are dropped`() throws {
        let rig = try Self.rig()
        rig.fire()
        rig.fire()
        // Refused after two phases: three readings, no CPU sample, no phase.
        rig.submitter.refusal = .missingTexture("absent")
        rig.submitter.phasesBeforeRefusal = 2
        rig.watch.script = [1, 2, 3].map { $0 * Self.ms }
        rig.fire()
        #expect(rig.watch.readings == 3)
        #expect(rig.run.measurements.cpu.isEmpty && rig.run.measurements.cpuPhases.isEmpty)
        // The next frame is broken down from its own six marks, not the refused frame's two.
        rig.submitter.refusal = nil
        rig.watch.script = [10, 11, 13, 16, 20, 25, 31, 38].map { $0 * Self.ms }
        rig.fire()
        #expect(rig.run.measurements.refusedFrames == 1)
        #expect(rig.run.measurements.cpu == [28])
        #expect(rig.run.measurements.cpuPhases == Self.phases([1, 2, 3, 4, 5, 6, 7]))
    }

    @Test func `E-BENCH-10 a frame with a mark missing, repeated or out of order gives no phase`() throws {
        let all = FramePhase.allCases
        // Each case: the marks a submit tells, and the CPU sample it keeps with a stopwatch one millisecond a
        // reading (the marks read until the first one out of order).
        let cases: [(name: String, phases: [FramePhase], cpu: Double)] = [
            ("the last missing", Array(all.dropLast()), 6),
            ("the first missing", Array(all.dropFirst()), 1),
            ("none", [], 1),
            ("the last repeated", all + [.committed], 7),
            ("the first repeated", [.sortBegins] + all, 2),
            ("two swapped", [.sortBegins, .planned, .sorted, .written, .encoded, .committed], 2),
            ("one too many", all + [.sortBegins], 7),
        ]
        for (name, phases, cpu) in cases {
            let rig = try Self.rig(phases, warmup: 0)
            rig.fire()
            #expect(rig.run.measurements.cpu == [cpu], "\(name)")
            #expect(rig.run.measurements.cpuPhases.isEmpty, "\(name)")
            // The next frame with every mark in order is broken down.
            rig.submitter.phases = all
            rig.fire()
            #expect(rig.run.measurements.cpuPhases == Self.phases([1, 1, 1, 1, 1, 1, 1]), "\(name)")
        }
    }

    @Test func `E-BENCH-10 a reading below the one before gives no phase`() throws {
        let rig = try Self.rig(warmup: 0)
        // A mark below the one before: the CPU sample stands, the frame has no phase.
        rig.watch.script = [10, 20, 5, 30, 40, 50, 60, 70].map { $0 * Self.ms }
        rig.fire()
        #expect(rig.run.measurements.cpu == [60] && rig.run.measurements.cpuPhases.isEmpty)
        // The end below the start: neither.
        rig.watch.script = [100, 110, 120, 130, 140, 150, 160, 50].map { $0 * Self.ms }
        rig.fire()
        #expect(rig.run.measurements.cpu == [60] && rig.run.measurements.cpuPhases.isEmpty)
        // The end below the last mark and above the start: the sample, no phase.
        rig.watch.script = [200, 210, 220, 230, 240, 250, 260, 255].map { $0 * Self.ms }
        rig.fire()
        #expect(rig.run.measurements.cpu == [60, 55] && rig.run.measurements.cpuPhases.isEmpty)
        // Equal readings are phases of 0.
        rig.watch.script = [300, 300, 300, 300, 300, 300, 300, 300].map { $0 * Self.ms }
        rig.fire()
        #expect(rig.run.measurements.cpuPhases == Self.phases([0, 0, 0, 0, 0, 0, 0]))
    }

    @Test func `E-BENCH-10 a submitter that never marks gives CPU samples and no breakdown`() throws {
        let rig = try RunRig()
        for _ in 0..<5 { rig.fire() }
        #expect(rig.run.measurements.cpu == [1, 1, 1])
        #expect(rig.run.measurements.cpuPhases.isEmpty)
        #expect(CPUBreakdown(rig.run.measurements.cpuPhases) == nil)
    }

    @Test func `E-BENCH-10 the breakdown sums to the CPU sample`() {
        var generator = SplitMix64(seed: 182)
        for seed in 0..<1000 {
            // Eight readings that never decrease: a start anywhere and steps up to 50 ms, some of them 0.
            var readings = [UInt64.random(in: 0...(1 << 50), using: &generator)]
            for _ in 0..<7 {
                let step = Bool.random(using: &generator) ? 0 : UInt64.random(in: 0...(50 * Self.ms), using: &generator)
                readings.append(readings[readings.count - 1] + step)
            }
            let start = readings[0]
            let end = readings[7]
            let marks = Array(readings[1...6])
            guard let phases = DeviceRun.breakdown(start: start, marks: marks, end: end) else {
                Issue.record("seed \(seed): no breakdown")
                continue
            }
            #expect(phases.count == CPUPhase.allCases.count)
            for index in 0..<7 {
                #expect(phases[index] == Double(readings[index + 1] - readings[index]) / 1_000_000, "seed \(seed)")
            }
            let total = Double(end - start) / 1_000_000
            #expect(abs(phases.reduce(0, +) - total) <= total * 1e-12, "seed \(seed)")
            // A mark too few or too many is no breakdown, and so is any reading below the one before.
            #expect(DeviceRun.breakdown(start: start, marks: Array(marks.dropLast()), end: end) == nil)
            #expect(DeviceRun.breakdown(start: start, marks: marks + [end], end: end) == nil)
            let at = Int.random(in: 1...7, using: &generator)
            guard readings[at - 1] > 0 else { continue }
            var lower = readings
            lower[at] = readings[at - 1] - 1
            #expect(DeviceRun.breakdown(start: lower[0], marks: Array(lower[1...6]), end: lower[7]) == nil, "seed \(seed)")
        }
        #expect(DeviceRun.breakdown(start: 0, marks: [], end: 0) == nil)
    }

    @Test func `E-BENCH-10 the phases are FramePhase in order`() {
        #expect(FramePhase.allCases == [.sortBegins, .sorted, .planned, .written, .encoded, .committed])
        #expect(FramePhase.allCases.map(\.rawValue) == Array(0...5))
        #expect(CPUPhase.allCases.map(\.rawValue) == ["prepare", "sort", "sprites", "instances", "encode", "commit", "loop"])
    }

    // MARK: The report

    /// Four frames broken down, exact in a `Double`. Totals 2.75, 4, 2.75 and 3.25 ms: the second is the slowest.
    static func broken() -> RunMeasurements {
        var run = DeviceRunReportTests.finished()
        run.cpuPhases = [
            .prepare: [0.25, 0.5, 0.25, 0.5], .sort: [1, 2, 1, 1], .sprites: [0.5, 0.5, 0.5, 0.5],
            .instances: [0, 0, 0, 0.25], .encode: [0.25, 0.25, 0.25, 0.25], .commit: [0.5, 0.5, 0.5, 0.5],
            .loop: [0.25, 0.25, 0.25, 0.25],
        ]
        return run
    }

    static func display(_ run: RunMeasurements) throws -> SceneMembers {
        let report = DeviceRunReport(device: DeviceRunReportTests.floor, scene: DeviceRunReportTests.scene, measurements: run)
        return try SceneValue(json: SceneJSON.parse([UInt8](report.encoded())), path: "").members().value("display").members()
    }

    @Test func `E-BENCH-10 the report writes each phase's summary and the slowest frames`() throws {
        func summary(_ count: Int, _ max: String, _ p50: String, _ p99: String) -> SceneJSON {
            DeviceRunReportTests.summary(count: count, max: max, p50: p50, p99: p99)
        }
        let expected = SceneJSON.object([
            "frames": .int(4),
            "ms": .object([
                "prepare": summary(4, "0.5", "0.25", "0.5"), "sort": summary(4, "2", "1", "2"),
                "sprites": summary(4, "0.5", "0.5", "0.5"), "instances": summary(4, "0.25", "0", "0.25"),
                "encode": summary(4, "0.25", "0.25", "0.25"), "commit": summary(4, "0.5", "0.5", "0.5"),
                "loop": summary(4, "0.25", "0.25", "0.25"),
            ]),
            "slowest": .object([
                "frames": .int(1),
                "meanMs": .object([
                    "prepare": .number("0.5"), "sort": .number("2"), "sprites": .number("0.5"), "instances": .number("0"),
                    "encode": .number("0.25"), "commit": .number("0.5"), "loop": .number("0.25"),
                ]),
            ]),
        ])
        let report = DeviceRunReport(device: DeviceRunReportTests.floor, scene: DeviceRunReportTests.scene, measurements: Self.broken())
        let bytes = report.encoded()
        #expect(try Self.display(Self.broken()).value("cpuPhases").json == expected)
        // Canonical as the rest: the same run, the same bytes; the checks are the nine of a run without it.
        #expect(DeviceRunReport(device: DeviceRunReportTests.floor, scene: DeviceRunReportTests.scene, measurements: Self.broken()).encoded() == bytes)
        #expect(report.checks == DeviceRunReport(
            device: DeviceRunReportTests.floor, scene: DeviceRunReportTests.scene, measurements: DeviceRunReportTests.finished()).checks)
        // The schema names every key it adds, and says that a version 3 report may be without it.
        let schema = try Repo.read("docs/schema/device-run.md")
        for key in ["cpuPhases", "ms", "slowest", "meanMs", "frames"] + CPUPhase.allCases.map(\.rawValue) {
            #expect(schema.contains("`\(key)`"), "\(key)")
        }
        #expect(schema.contains("HE-182"))
    }

    @Test func `E-BENCH-10 frames tied at the p99 are all the slowest`() throws {
        var run = Self.broken()
        // The fourth frame's sort raised to 1.75: its total is 4, as the second's.
        run.cpuPhases[.sort] = [1, 2, 1, 1.75]
        let breakdown = try #require(CPUBreakdown(run.cpuPhases))
        #expect(breakdown.frames == 4 && breakdown.slowestFrames == 2)
        #expect(breakdown.slowestMeans[.sort] == 1.875 && breakdown.slowestMeans[.prepare] == 0.5)
        #expect(breakdown.slowestMeans[.instances] == 0.125)
        // One frame: it is the slowest.
        let one = try #require(CPUBreakdown(Self.phases([1, 2, 3, 4, 5, 6, 7])))
        #expect(one.frames == 1 && one.slowestFrames == 1 && one.slowestMeans[.loop] == 7)
        // Every frame alike: all of them.
        let alike = try #require(CPUBreakdown(CPUPhase.allCases.reduce(into: [:]) { $0[$1] = [0.75, 0.75, 0.75] }))
        #expect(alike.slowestFrames == 3 && alike.slowestMeans[.commit] == 0.75)
    }

    @Test func `E-BENCH-10 a run without a breakdown writes null and no phase line`() throws {
        // No breakdown, CPU samples only, and lists that are not one entry per frame: no breakdown.
        var uneven = Self.broken()
        uneven.cpuPhases[.loop] = [0.25]
        var missing = Self.broken()
        missing.cpuPhases[.commit] = nil
        var empty = Self.broken()
        empty.cpuPhases = CPUPhase.allCases.reduce(into: [:]) { $0[$1] = [] }
        for run in [RunMeasurements(), DeviceRunReportTests.finished(), uneven, missing, empty] {
            #expect(CPUBreakdown(run.cpuPhases) == nil)
            #expect(try Self.display(run).value("cpuPhases").isNull)
            let report = DeviceRunReport(device: DeviceRunReportTests.floor, scene: DeviceRunReportTests.scene, measurements: run)
            #expect(report.lines.count == 12)
            #expect(!report.lines.contains { $0.hasPrefix("CPU ") })
        }
        // A total past a Double: the summaries stand, the slowest are not known.
        var huge = Self.broken()
        huge.cpuPhases[.prepare] = [1e308, 0.5, 0.25, 0.5]
        huge.cpuPhases[.sort] = [1e308, 2, 1, 1]
        let breakdown = try #require(CPUBreakdown(huge.cpuPhases))
        #expect(breakdown.slowestFrames == nil && breakdown.slowestMeans.isEmpty)
        #expect(breakdown.summaries[.prepare]?.maximum == 1e308)
        let phases = try Self.display(huge).value("cpuPhases").members()
        #expect(try phases.value("slowest").isNull && phases.value("frames").int() == 4)
        let lines = DeviceRunReport(device: DeviceRunReportTests.floor, scene: DeviceRunReportTests.scene, measurements: huge).lines
        #expect(lines.last == "CPU loop, 4 frames: p50 0.25, p99 0.25, max 0.25 ms; mean - ms in the - slowest")
        // A phase with a sample that is not finite has no summary, written null.
        var nan = Self.broken()
        nan.cpuPhases[.encode] = [0.25, .nan, 0.25, 0.25]
        let ms = try Self.display(nan).value("cpuPhases").members().value("ms").members()
        #expect(try ms.value("encode").isNull && !ms.value("sort").isNull)
        let nanLines = DeviceRunReport(device: DeviceRunReportTests.floor, scene: DeviceRunReportTests.scene, measurements: nan).lines
        #expect(nanLines[16] == "CPU encode, 4 frames: p50 -, p99 -, max - ms; mean - ms in the - slowest")
    }

    @Test func `E-BENCH-10 the lines say each phase`() {
        let lines = DeviceRunReport(device: DeviceRunReportTests.floor, scene: DeviceRunReportTests.scene, measurements: Self.broken()).lines
        #expect(lines.count == 19)
        #expect(lines[7] == "D-WAVE-1 CPU per frame, p99: 1.5 ms, limit 2 (D-GPU-1): within")
        #expect(Array(lines.suffix(7)) == [
            "CPU prepare, 4 frames: p50 0.25, p99 0.5, max 0.5 ms; mean 0.5 ms in the 1 slowest",
            "CPU sort, 4 frames: p50 1, p99 2, max 2 ms; mean 2 ms in the 1 slowest",
            "CPU sprites, 4 frames: p50 0.5, p99 0.5, max 0.5 ms; mean 0.5 ms in the 1 slowest",
            "CPU instances, 4 frames: p50 0, p99 0.25, max 0.25 ms; mean 0 ms in the 1 slowest",
            "CPU encode, 4 frames: p50 0.25, p99 0.25, max 0.25 ms; mean 0.25 ms in the 1 slowest",
            "CPU commit, 4 frames: p50 0.5, p99 0.5, max 0.5 ms; mean 0.5 ms in the 1 slowest",
            "CPU loop, 4 frames: p50 0.25, p99 0.25, max 0.25 ms; mean 0.25 ms in the 1 slowest",
        ])
    }
}
#endif
