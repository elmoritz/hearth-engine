#if os(macOS)
import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// E-BENCH-12 (HE-186): the device run's paced sort, the sort pass's frames sorted once per frame of the warm-up in
/// the loop, and the report that sets it beside the pass. Over the fake loop and the scripted stopwatch.
@MainActor
@Suite struct DeviceRunPacedSortTests {
    static let tick = RunRig.tick

    /// The hand-written playback with the box of kind `d` inverted: the sort refuses frame 0, which holds mover 2 of
    /// that kind, and with it every time before 1 s, and sorts the later frames, which do not hold it.
    static func refusingFirstFrame() throws -> PeakWavePlayback {
        var looks = MoverSceneTests.looks
        looks["d"]?.box = SortBox(min: GridPoint(i: 1, j: 0, h: 0), max: GridPoint(i: 0, j: 0, h: 0))
        return try PeakWavePlayback(trace: try PlaybackFixture.trace(), scenes: try MoverSceneTests.converter(looks: looks))
    }

    static func report(_ run: RunMeasurements) -> DeviceRunReport {
        DeviceRunReport(device: DeviceRunReportTests.floor, scene: DeviceRunReportTests.scene, measurements: run)
    }

    /// The report's `sort` object.
    static func sort(_ run: RunMeasurements) throws -> SceneMembers {
        try SceneValue(json: SceneJSON.parse([UInt8](report(run).encoded())), path: "").members().value("sort").members()
    }

    @Test func `E-BENCH-12 the warm-up times the sort pass's frames once per frame`() throws {
        let rig = try RunRig(warmup: 3 * Self.tick, display: 2 * Self.tick, sortFrames: 5)
        // Three warm-up frames, two readings each: 2 ms, 0.5 microseconds and 1 ms.
        rig.watch.script = [10, 2_000_010, 20, 520, 30, 1_000_030]
        for _ in 0..<3 { rig.fire() }
        #expect(rig.run.measurements.pacedSort == [2, 0.0005, 1])
        #expect(rig.watch.readings == 6)
        #expect(rig.submitter.submitted.count == 3)
        // The measured frames sort nothing: two readings each, the CPU sample's.
        rig.fire()
        rig.fire()
        #expect(rig.watch.readings == 10)
        #expect(rig.run.measurements.pacedSort == [2, 0.0005, 1])
        // Everything else is what a run that paces nothing measures.
        let bare = try RunRig(warmup: 3 * Self.tick, display: 2 * Self.tick, sortFrames: 0)
        for _ in 0..<5 { bare.fire() }
        #expect(bare.watch.readings == 4)
        var paced = rig.run.measurements
        paced.pacedSort = []
        #expect(paced == bare.run.measurements)
        #expect(paced.cpu == [1, 1] && paced.frames == 2)
    }

    @Test func `E-BENCH-12 the paced sort and the pass sort the same frames`() throws {
        let pinned = try PlaybackFixture.pinned()
        let rig = try RunRig(sortFrames: 600, playback: pinned.playback)
        for index in [0, 1, 59, 60, 599] {
            #expect(rig.run.sortFrame(index) == pinned.playback.frame(at: Double(index) / 60), "\(index)")
        }
        #expect(rig.run.sortFrame(60) != rig.run.sortFrame(59))
    }

    @Test func `E-BENCH-12 a frame the sort refuses gives no paced sample and is still drawn`() throws {
        // 62 warm-up frames at 64 per second: the loop's own frames are all before 1 s, and so are the sort pass's
        // frames 0 to 59 (at k / 60 s), which the sort refuses. Frames 60 and 61, at 1 s and after, sort: the paced
        // sort sorts the pass's frame of its place, not the frame the loop draws.
        let rig = try RunRig(warmup: 62 * Self.tick, display: 2 * Self.tick, sortFrames: 100, playback: try Self.refusingFirstFrame())
        rig.watch.script = [UInt64](repeating: 0, count: 60) + [1_000, 1_501_000, 2_000, 252_000]
        for _ in 0..<62 { rig.fire() }
        #expect(rig.run.measurements.pacedSort == [1.5, 0.25])
        // One reading for each refused sort, before it, and two for each that sorted.
        #expect(rig.watch.readings == 60 + 4)
        // Every warm-up frame was handed back and submitted (the fake submitter then refuses each, as its sort does).
        #expect(rig.submitter.submitted.count == 62)
        // The run goes on to measure.
        rig.fire()
        #expect(rig.run.measurements.frames == 1)
        #expect(rig.run.measurements.pacedSort == [1.5, 0.25])
    }

    @Test func `E-BENCH-12 a stopwatch that runs backwards gives no paced sample`() throws {
        let rig = try RunRig(warmup: 2 * Self.tick, sortFrames: 5)
        // The second reading below the first: no sample and no wrap to a huge one. Equal readings are 0.
        rig.watch.script = [100, 50, 60, 60]
        rig.fire()
        rig.fire()
        #expect(rig.run.measurements.pacedSort == [0])
        #expect(rig.watch.readings == 4)
    }

    @Test func `E-BENCH-12 no warm-up, no sort frames or a warm-up past them pace what they can`() throws {
        // No warm-up: the first frame is measured, and nothing is paced.
        let none = try RunRig(warmup: 0, display: 2 * Self.tick, sortFrames: 5)
        none.fire()
        #expect(none.run.measurements.pacedSort.isEmpty && none.run.measurements.frames == 1)
        #expect(none.watch.readings == 2)
        // A pass of no frames: the warm-up reads no stopwatch.
        for frames in [0, -3, Int.min] {
            let rig = try RunRig(warmup: 2 * Self.tick, sortFrames: frames)
            rig.fire()
            rig.fire()
            #expect(rig.run.measurements.pacedSort.isEmpty, "\(frames)")
            #expect(rig.watch.readings == 0, "\(frames)")
        }
        // A warm-up of four frames and a pass of two: the first two are paced, the third and fourth read nothing. A
        // warm-up frame the loop's submitter refuses is paced as the others: the run described it.
        let past = try RunRig(warmup: 4 * Self.tick, sortFrames: 2)
        past.submitter.refusal = .missingTexture("absent")
        past.fire()
        past.submitter.refusal = nil
        past.fire()
        #expect(past.run.measurements.pacedSort == [1, 1])
        #expect(past.watch.readings == 4)
        past.fire()
        past.fire()
        #expect(past.run.measurements.pacedSort == [1, 1])
        #expect(past.watch.readings == 4)
        // One frame of warm-up and of pass: one sample.
        let one = try RunRig(warmup: Self.tick, sortFrames: 1)
        one.fire()
        #expect(one.run.measurements.pacedSort == [1])
    }

    // MARK: the report

    /// A finished run with a sort pass of five frames and three of them paced, exact in a `Double`.
    static func paced() -> RunMeasurements {
        var run = DeviceRunReportTests.finished()
        run.sort = [1, 2, 3, 4, 5]
        run.pacedSort = [4, 8, 12]
        return run
    }

    @Test func `E-BENCH-12 the report writes the paced sort beside the pass on the same frames`() throws {
        let expected = SceneJSON.object([
            "passTimeMs": DeviceRunReportTests.summary(count: 3, max: "3", p50: "2", p99: "3"),
            "timeMs": DeviceRunReportTests.summary(count: 3, max: "12", p50: "8", p99: "12"),
        ])
        #expect(try Self.sort(Self.paced()).value("paced").json == expected)
        // The pass's own summary is of all five.
        #expect(try Self.sort(Self.paced()).value("timeMs").json == DeviceRunReportTests.summary(count: 5, max: "5", p50: "3", p99: "5"))
        // Canonical as the rest; the checks are those of the same run without it.
        let bytes = Self.report(Self.paced()).encoded()
        #expect(Self.report(Self.paced()).encoded() == bytes)
        var unpaced = Self.paced()
        unpaced.pacedSort = []
        #expect(Self.report(Self.paced()).checks == Self.report(unpaced).checks)
        #expect(Self.report(Self.paced()).checks.count == 9)
        // The schema names every key it adds, and says that a version 3 report may be without it.
        let schema = try Repo.read("docs/schema/device-run.md")
        for key in ["paced", "passTimeMs", "timeMs"] {
            #expect(schema.contains("`\(key)`"), "\(key)")
        }
        #expect(schema.contains("from a runner before HE-186"))
    }

    @Test func `E-BENCH-12 the lines say the paced sort and the pass`() {
        let lines = Self.report(Self.paced()).lines
        #expect(lines.count == 13)
        #expect(lines.last == "sort paced in the warm-up, 3 frames: p50 8, p99 12, max 12 ms; the sort pass on them: p50 2, p99 3, max 3 ms")
    }

    @Test func `E-BENCH-12 a run without a paced sort writes null and no line`() throws {
        var passOnly = DeviceRunReportTests.finished()
        passOnly.sort = [1, 2, 3, 4, 5]
        for run in [RunMeasurements(), DeviceRunReportTests.finished(), passOnly] {
            #expect(try Self.sort(run).value("paced").isNull)
            #expect(DeviceRunReport.pacedSummaries(run) == nil)
            let lines = Self.report(run).lines
            #expect(lines.count == 12)
            #expect(!lines.contains { $0.hasPrefix("sort paced") })
        }
    }

    @Test func `E-BENCH-12 a paced sort without a pass, or longer than it`() throws {
        // No pass: the paced summary stands, the pass's is null.
        var alone = DeviceRunReportTests.finished()
        alone.sort = []
        alone.pacedSort = [1]
        let paced = try Self.sort(alone).value("paced").members()
        #expect(try paced.value("passTimeMs").isNull)
        #expect(try paced.value("timeMs").json == DeviceRunReportTests.summary(count: 1, max: "1", p50: "1", p99: "1"))
        #expect(Self.report(alone).lines.last == "sort paced in the warm-up, 1 frames: p50 1, p99 1, max 1 ms; the sort pass on them: p50 -, p99 -, max - ms")
        // More paced samples than the pass has: the pass's whole.
        var longer = DeviceRunReportTests.finished()
        longer.pacedSort = [1, 2, 3]
        #expect(try Self.sort(longer).value("paced").members().value("passTimeMs").json
            == DeviceRunReportTests.summary(count: 2, max: "0.5", p50: "0.25", p99: "0.5"))
        // A paced sample that is not finite: no summary of the paced, the key still an object.
        var nan = Self.paced()
        nan.pacedSort = [4, .nan, 12]
        let nanPaced = try Self.sort(nan).value("paced").members()
        #expect(try nanPaced.value("timeMs").isNull && !nanPaced.value("passTimeMs").isNull)
        #expect(Self.report(nan).lines.last == "sort paced in the warm-up, 3 frames: p50 -, p99 -, max - ms; the sort pass on them: p50 2, p99 3, max 3 ms")
    }
}
#endif
