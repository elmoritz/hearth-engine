#if os(macOS)
import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// E-BENCH-11 (HE-183): each late frame on the glass attributed to what it coincided with, over glass frames written
/// by hand, over the fake loop with presentations the test makes, and as the report writes it.
@MainActor
@Suite struct DeviceRunLateTests {
    /// 1.5x target, the hitch threshold, and half a target interval, the lag threshold, as the code computes them.
    static let hitch = DeviceBudgets.hitchFactor * DeviceBudgets.targetInterval
    static let half = DeviceBudgets.targetInterval / 2

    static func glass(
        _ interval: Double = 16.5, lag: Double = 0, tick: Double? = 16.5, cpu: Double? = 1, drops: Int = 0, at: Double = 0
    ) -> GlassFrame {
        GlassFrame(at: at, interval: interval, lag: lag, tick: tick, cpu: cpu, dropsBefore: drops)
    }

    static func counts(_ late: LateFrames) -> [Int] {
        LateFrames.Cause.allCases.map { late.count($0) }
    }

    // MARK: The analysis

    @Test func `E-BENCH-11 each late frame gets the first cause that holds`() throws {
        let onTime = (0..<5).map { Self.glass(lag: 3, at: Double($0) * 16.5) }
        let dropped = Self.glass(33, lag: 3, tick: 33, cpu: 1, drops: 1, at: 100)
        let skipped = Self.glass(33, lag: 20, tick: 33.25, cpu: 2, at: 200)
        let lateToGlass = Self.glass(33.5, lag: 19.5, tick: 16.75, cpu: 3, at: 300)
        let unattributed = Self.glass(30, lag: 3, tick: 16.5, cpu: nil, at: 400)
        let late = try #require(LateFrames(onTime + [dropped, skipped, lateToGlass, unattributed]))
        // The median lag is 3: the dropped frame's skipped tick and the skipped frame's lag are not their causes.
        #expect(late.frames == 4)
        #expect(late.causes == [.dropped, .linkSkipped, .lateToGlass, .unattributed])
        #expect(Self.counts(late) == [1, 1, 1, 1])
        #expect(late.listed == [
            LateFrames.Late(frame: dropped, cause: .dropped, lag: 0),
            LateFrames.Late(frame: skipped, cause: .linkSkipped, lag: 17),
            LateFrames.Late(frame: lateToGlass, cause: .lateToGlass, lag: 16.5),
            LateFrames.Late(frame: unattributed, cause: .unattributed, lag: 0),
        ])
        // Every glass frame's lag less the median, by nearest rank: rank 9 of 9 is the largest.
        #expect(late.lag == SampleSummary([0, 0, 0, 0, 0, 0, 17, 16.5, 0]))
        #expect(late.lag.p50 == 0 && late.lag.p99 == 17 && late.lag.count == 9)
        // The late frames' CPU samples, the one without a sample left out.
        #expect(late.cpu == SampleSummary([1, 2, 3]))
        #expect(LateFrames.Cause.allCases == [.dropped, .linkSkipped, .lateToGlass, .unattributed])
    }

    @Test func `E-BENCH-11 the thresholds are exclusive`() throws {
        let onTime = (0..<3).map { _ in Self.glass() }
        let atHitch = Self.glass(Self.hitch, lag: Self.half.nextUp)
        let bothAtThreshold = Self.glass(Self.hitch.nextUp, lag: Self.half, tick: Self.hitch)
        let tickOver = Self.glass(Self.hitch.nextUp, tick: Self.hitch.nextUp)
        let lagOver = Self.glass(Self.hitch.nextUp, lag: Self.half.nextUp, tick: 16)
        let late = try #require(LateFrames(onTime + [atHitch, bothAtThreshold, tickOver, lagOver]))
        // Exactly 1.5x target is not late; its next value up is. The median lag is 0.
        #expect(late.frames == 3)
        #expect(late.causes == [.unattributed, .linkSkipped, .lateToGlass])
        #expect(late.listed.map(\.frame) == [bothAtThreshold, tickOver, lagOver])
        #expect(DeviceBudgets.isHitch(Self.hitch.nextUp) && !DeviceBudgets.isHitch(Self.hitch))
        // A present dropped is the first cause, one drop or several; none is not.
        let frame = Self.glass(40, lag: 30, tick: 40)
        #expect(LateFrames.cause(of: frame, lag: 30) == .linkSkipped)
        for drops in [1, 2, Int.max] {
            #expect(LateFrames.cause(of: Self.glass(40, lag: 30, tick: 40, drops: drops), lag: 30) == .dropped)
        }
        #expect(LateFrames.cause(of: Self.glass(40, tick: nil), lag: Self.half) == .unattributed)
        #expect(LateFrames.cause(of: Self.glass(40, tick: nil), lag: Self.half.nextUp) == .lateToGlass)
    }

    @Test func `E-BENCH-11 no late frame gives zero causes and an empty list`() throws {
        let late = try #require(LateFrames([Self.glass(lag: 100), Self.glass(17, lag: 101), Self.glass(Self.hitch, lag: 99)]))
        #expect(late.frames == 0 && late.causes.isEmpty && late.listed.isEmpty)
        #expect(Self.counts(late) == [0, 0, 0, 0])
        #expect(late.cpu == nil)
        #expect(late.lag == SampleSummary([0, 1, -1]))
        // One glass frame: its own median.
        let one = try #require(LateFrames([Self.glass(lag: 12345.5)]))
        #expect(one.lag == SampleSummary([0]))
    }

    @Test func `E-BENCH-11 no glass frames or a value not finite is no analysis`() throws {
        #expect(LateFrames([]) == nil)
        let good = [Self.glass(), Self.glass(40)]
        for bad in [Double.nan, .infinity, -.infinity] {
            #expect(LateFrames(good + [Self.glass(bad)]) == nil, "interval \(bad)")
            #expect(LateFrames(good + [Self.glass(lag: bad)]) == nil, "lag \(bad)")
            #expect(LateFrames(good + [Self.glass(at: bad)]) == nil, "at \(bad)")
        }
        // Lags too far apart for a Double: less the median, one is not finite.
        #expect(LateFrames([Self.glass(lag: 1e308), Self.glass(lag: -1e308)]) == nil)
        #expect(LateFrames([Self.glass(lag: 1e308), Self.glass(lag: 1e308)]) != nil)
        // A target interval or a CPU sample not finite is no refusal.
        let odd = try #require(LateFrames([
            Self.glass(), Self.glass(40, tick: .nan, cpu: .nan), Self.glass(40, tick: .infinity, cpu: 1),
        ]))
        #expect(odd.causes == [.unattributed, .linkSkipped])
        #expect(odd.cpu == nil)
    }

    @Test func `E-BENCH-11 the list holds the first 32 late frames`() throws {
        #expect(LateFrames.listedMost == 32)
        let frames = (0..<40).map { Self.glass(40, at: Double($0)) }
        let late = try #require(LateFrames([Self.glass()] + frames))
        #expect(late.frames == 40 && late.causes.count == 40)
        #expect(late.listed.count == 32)
        #expect(late.listed.map(\.frame.at) == (0..<32).map(Double.init))
        // Exactly 32: all of them.
        let exactly = try #require(LateFrames(Array(frames.prefix(32))))
        #expect(exactly.listed.count == 32 && exactly.frames == 32)
        let fewer = try #require(LateFrames(Array(frames.prefix(31))))
        #expect(fewer.listed.count == 31)
    }

    @Test func `E-BENCH-11 the late frames' CPU summary is theirs alone`() throws {
        let onTime = (0..<4).map { _ in Self.glass(cpu: 100) }
        let late = try #require(LateFrames(onTime + [
            Self.glass(40, cpu: 0.5), Self.glass(40, cpu: nil), Self.glass(40, cpu: 1.5), Self.glass(40, cpu: 1),
        ]))
        let cpu = try #require(late.cpu)
        #expect(cpu.count == 3 && cpu.p50 == 1 && cpu.p99 == 1.5 && cpu.maximum == 1.5)
        // No late frame with a sample: none.
        #expect(try #require(LateFrames(onTime + [Self.glass(40, cpu: nil)])).cpu == nil)
    }

    @Test func `E-BENCH-11 the late frames are the frames presentedHitches counts`() throws {
        var generator = SplitMix64(seed: 183)
        let intervals = [16.6, 16.75, Self.hitch, Self.hitch.nextUp, 33.3, 50]
        for seed in 0..<1000 {
            let count = Int.random(in: 1...80, using: &generator)
            let offset = Double.random(in: 0...1e5, using: &generator)
            let glass = (0..<count).map { index in
                GlassFrame(
                    at: Double(index) * 16.7,
                    interval: Bool.random(using: &generator)
                        ? intervals.randomElement(using: &generator) ?? 0 : Double.random(in: 0...60, using: &generator),
                    lag: offset + Double.random(in: 0...40, using: &generator),
                    tick: Bool.random(using: &generator) ? nil : Double.random(in: 10...50, using: &generator),
                    cpu: Bool.random(using: &generator) ? nil : Double.random(in: 0...5, using: &generator),
                    dropsBefore: Int.random(in: 0...6, using: &generator) / 5)
            }
            let late = try #require(LateFrames(glass), "seed \(seed)")
            let hitches = try #require(DeviceBudgets.presentedHitches(glass.map(\.interval)))
            #expect(Double(late.frames) == hitches, "seed \(seed)")
            #expect(Self.counts(late).reduce(0, +) == late.frames, "seed \(seed)")
            let lateFrames = glass.filter { DeviceBudgets.isHitch($0.interval) }
            #expect(late.listed.map(\.frame) == Array(lateFrames.prefix(LateFrames.listedMost)), "seed \(seed)")
            #expect(late.listed.count == min(late.frames, 32), "seed \(seed)")
            #expect(late.lag.p50 == 0, "seed \(seed)")
            // The counts do not depend on the order the frames came in.
            let reversed = try #require(LateFrames(Array(glass.reversed())))
            let shuffled = try #require(LateFrames(glass.shuffled(using: &generator)))
            #expect(Self.counts(reversed) == Self.counts(late) && Self.counts(shuffled) == Self.counts(late), "seed \(seed)")
            #expect(reversed.lag == late.lag && shuffled.cpu == late.cpu, "seed \(seed)")
        }
    }

    // MARK: The run

    @Test func `E-BENCH-11 the run records a glass frame per presented interval`() throws {
        let rig = try RunRig()
        let tick = RunRig.tick
        // Two frames of warm-up; the second reaches the glass and starts the first interval.
        rig.fire()
        rig.fire()
        DeviceRunTests.present(rig, 0, at: 50)
        DeviceRunTests.present(rig, 1, at: 50 + tick)
        // Three measured frames, CPU 2, 0.5 and 0 ms; the second is on the glass a period late, the third behind it.
        rig.watch.script = [10, 2_000_010, 100, 500_100, 7, 7]
        rig.fire()
        DeviceRunTests.present(rig, 2, at: 50 + 2 * tick)
        rig.fire()
        DeviceRunTests.present(rig, 3, at: 50 + 4 * tick)
        rig.fire()
        DeviceRunTests.present(rig, 4, at: 50 + 5 * tick)
        let run = rig.run.measurements
        #expect(run.glassFrames == [
            GlassFrame(at: 31.25, interval: 15.625, lag: 50_000, tick: 15.625, cpu: 2, dropsBefore: 0),
            GlassFrame(at: 46.875, interval: 31.25, lag: 50_015.625, tick: 15.625, cpu: 0.5, dropsBefore: 0),
            GlassFrame(at: 62.5, interval: 15.625, lag: 50_015.625, tick: 15.625, cpu: 0, dropsBefore: 0),
        ])
        // Parallel to the presented intervals, and each frame's own target interval and CPU sample.
        #expect(run.glassFrames.map(\.interval) == run.presentedIntervals)
        #expect(run.glassFrames.map(\.tick) == run.intervals)
        #expect(run.glassFrames.map(\.cpu) == run.cpu)
        // Every frame reported: none is awaited.
        #expect(rig.run.framesAwaited == 0)
    }

    @Test func `E-BENCH-11 a dropped present is counted on the next glass frame`() throws {
        let rig = try RunRig(warmup: RunRig.tick, display: 6 * RunRig.tick)
        rig.fire()
        for _ in 0..<4 { rig.fire() }
        DeviceRunTests.present(rig, 1, at: 10)
        DeviceRunTests.present(rig, 2, at: 0)
        DeviceRunTests.present(rig, 3, at: 10 + 2 * RunRig.tick)
        DeviceRunTests.present(rig, 4, at: 10 + 3 * RunRig.tick)
        #expect(rig.run.measurements.glassFrames.map(\.dropsBefore) == [1, 0])
        #expect(rig.run.measurements.presentsDropped == 1)
        #expect(LateFrames(rig.run.measurements.glassFrames)?.causes == [.dropped])
        // A warm-up frame dropped is not counted on the first measured frame.
        let warm = try RunRig()
        warm.fire()
        warm.fire()
        DeviceRunTests.present(warm, 0, at: 5)
        DeviceRunTests.present(warm, 1, at: 0)
        warm.fire()
        DeviceRunTests.present(warm, 2, at: 5 + 2 * RunRig.tick)
        #expect(warm.run.measurements.glassFrames.map(\.dropsBefore) == [0])
        #expect(warm.run.measurements.presentsDropped == 0)
    }

    @Test func `E-BENCH-11 a refused frame and a report out of order leave no glass frame`() throws {
        let rig = try RunRig(warmup: RunRig.tick, display: 10 * RunRig.tick)
        let tick = RunRig.tick
        let ms: UInt64 = 1_000_000
        rig.fire()
        DeviceRunTests.present(rig, 0, at: 20)
        // Frame 1: CPU 1 ms. Frame 2 refused: one reading, never presented. Frame 3: CPU 3 ms.
        rig.watch.script = [0, 1 * ms, 5 * ms, 10 * ms, 13 * ms]
        rig.fire()
        DeviceRunTests.present(rig, 1, at: 20 + tick)
        rig.submitter.refusal = .missingTexture("absent")
        rig.fire()
        #expect(rig.run.framesAwaited == 1)
        rig.submitter.refusal = nil
        rig.fire()
        // The refused frame is awaited no longer; the frame after it is.
        #expect(rig.run.framesAwaited == 1)
        DeviceRunTests.present(rig, 3, at: 20 + 3 * tick)
        #expect(rig.run.measurements.refusedFrames == 1)
        #expect(rig.run.measurements.glassFrames == [
            GlassFrame(at: 15.625, interval: 15.625, lag: 20_000, tick: 15.625, cpu: 1, dropsBefore: 0),
            GlassFrame(at: 46.875, interval: 31.25, lag: 20_000, tick: 15.625, cpu: 3, dropsBefore: 0),
        ])
        // Frame 5 is reported before frame 4: frame 4's report is not after the latest and gives nothing.
        rig.fire()
        rig.fire()
        DeviceRunTests.present(rig, 5, at: 20 + 5 * tick)
        DeviceRunTests.present(rig, 4, at: 20 + 4 * tick)
        #expect(rig.run.measurements.glassFrames.count == 3)
        #expect(rig.run.framesAwaited == 0)
        // A drop, then a report out of order: the drop is kept for the next frame on the glass.
        rig.fire()
        DeviceRunTests.present(rig, 6, at: 0)
        rig.fire()
        DeviceRunTests.present(rig, 7, at: 20 + 5 * tick)
        rig.fire()
        DeviceRunTests.present(rig, 8, at: 20 + 8 * tick)
        #expect(rig.run.measurements.glassFrames.map(\.dropsBefore) == [0, 0, 0, 1])
        #expect(rig.run.measurements.glassFrames.map(\.interval) == rig.run.measurements.presentedIntervals)
    }

    @Test func `E-BENCH-11 a frame no longer awaited is on the glass without tick or CPU`() throws {
        let rig = try RunRig(warmup: 0, display: 40 * RunRig.tick)
        let tick = RunRig.tick
        #expect(DeviceRun.awaitedMost == 16)
        for _ in 0..<18 { rig.fire() }
        // Eighteen frames described and none reported: the two oldest are let go.
        #expect(rig.run.framesAwaited == 16)
        rig.run.displayed(DisplayedFrame(time: EngineTime(seconds: 0), presentedTime: 100))
        rig.run.displayed(DisplayedFrame(time: EngineTime(seconds: tick), presentedTime: 100 + tick))
        rig.run.displayed(DisplayedFrame(time: EngineTime(seconds: 2 * tick), presentedTime: 100 + 2 * tick))
        #expect(rig.run.measurements.glassFrames == [
            GlassFrame(at: 15.625, interval: 15.625, lag: 100_000, tick: nil, cpu: nil, dropsBefore: 0),
            GlassFrame(at: 31.25, interval: 15.625, lag: 100_000, tick: 15.625, cpu: 1, dropsBefore: 0),
        ])
        #expect(rig.run.framesAwaited == 15)
        // The first frame of a run without warm-up has no target interval; a stopwatch run backwards, no CPU.
        let first = try RunRig(warmup: 0, display: 10 * RunRig.tick)
        first.watch.script = [100, 50]
        first.fire()
        first.fire()
        DeviceRunTests.present(first, 1, at: 100)
        DeviceRunTests.present(first, 0, at: 100.25)
        #expect(first.run.measurements.glassFrames == [
            GlassFrame(at: 0, interval: 250, lag: 100_250, tick: nil, cpu: nil, dropsBefore: 0),
        ])
        #expect(first.run.measurements.cpu == [1])
    }

    @Test func `E-BENCH-11 control a frame late to the glass and a frame after a skipped tick are told apart`() throws {
        /// Eight frames, two of warm-up: fired `ticks` ticks apart, each on the glass at 50 s plus the slot given.
        func run(ticks: [Double], glass slots: [Double]) throws -> RunMeasurements {
            let rig = try RunRig(warmup: 2 * RunRig.tick, display: 10 * RunRig.tick)
            for (index, (gap, slot)) in zip(ticks, slots).enumerated() {
                rig.fire(gap)
                DeviceRunTests.present(rig, index, at: 50 + slot * RunRig.tick)
            }
            return rig.run.measurements
        }
        // Frame 5 built on time and on the glass a period late, the frames after it behind it.
        let late = try run(ticks: [1, 1, 1, 1, 1, 1, 1, 1], glass: [0, 1, 2, 3, 4, 6, 7, 8])
        // Frame 5 built a period late, after a tick the link skipped, and on the glass at its target.
        let skipped = try run(ticks: [1, 1, 1, 1, 1, 2, 1, 1], glass: [0, 1, 2, 3, 4, 6, 7, 8])
        // On the glass the two are the same run, and so are its glass checks.
        #expect(late.presentedIntervals == skipped.presentedIntervals)
        #expect(late.presentedIntervals == [15.625, 15.625, 15.625, 31.25, 15.625, 15.625])
        func value(_ run: RunMeasurements, _ measure: String) -> Double? {
            DeviceBudgets.checks(for: run).first { $0.measure == measure }?.value
        }
        #expect(value(late, "presented intervals over 1.5x target") == 1)
        #expect(value(skipped, "presented intervals over 1.5x target") == 1)
        // The attribution tells them apart.
        #expect(LateFrames(late.glassFrames)?.causes == [.lateToGlass])
        #expect(LateFrames(skipped.glassFrames)?.causes == [.linkSkipped])
        #expect(LateFrames(late.glassFrames)?.listed.first?.lag == 15.625)
        #expect(LateFrames(skipped.glassFrames)?.listed.first?.lag == 0)
    }

    // MARK: The report

    static let reported: [GlassFrame] = [
        glass(lag: 3, at: 0), glass(lag: 3, at: 16.5), glass(lag: 3, at: 33),
        glass(33.5, lag: 19.5, tick: 16.75, cpu: 1.5, at: 100),
        glass(33, lag: 3, tick: nil, cpu: nil, drops: 2, at: 200.5),
    ]

    static func report(_ glass: [GlassFrame]) -> DeviceRunReport {
        var run = DeviceRunReportTests.finished()
        run.glassFrames = glass
        return DeviceRunReport(device: DeviceRunReportTests.floor, scene: DeviceRunReportTests.scene, measurements: run)
    }

    static func lateFrames(_ report: DeviceRunReport) throws -> SceneValue {
        try SceneValue(json: SceneJSON.parse([UInt8](report.encoded())), path: "").members().value("display").members()
            .value("lateFrames")
    }

    @Test func `E-BENCH-11 the report writes the late frames and their causes`() throws {
        let expected = SceneJSON.object([
            "causes": .object(["dropped": .int(1), "lateToGlass": .int(1), "linkSkipped": .int(0), "unattributed": .int(0)]),
            "cpuMs": DeviceRunReportTests.summary(count: 1, max: "1.5", p50: "1.5", p99: "1.5"),
            "frames": .int(2),
            // Glass frames without GPU values (HE-187): the keys are there and null.
            "gpuMs": .null,
            "lagMs": DeviceRunReportTests.summary(count: 5, max: "16.5", p50: "0", p99: "16.5"),
            "listed": .array([
                .object([
                    "atMs": .number("100"), "cause": .string("lateToGlass"), "cpuMs": .number("1.5"), "gpuEndMs": .null,
                    "gpuMs": .null, "lagMs": .number("16.5"), "presentedMs": .number("33.5"), "tickMs": .number("16.75"),
                ]),
                .object([
                    "atMs": .number("200.5"), "cause": .string("dropped"), "cpuMs": .null, "gpuEndMs": .null, "gpuMs": .null,
                    "lagMs": .number("0"), "presentedMs": .number("33"), "tickMs": .null,
                ]),
            ]),
        ])
        let report = Self.report(Self.reported)
        #expect(try Self.lateFrames(report).json == expected)
        // Canonical: the same run, the same bytes; the checks are those of the run without it.
        #expect(Self.report(Self.reported).encoded() == report.encoded())
        #expect(report.checks == DeviceRunReport(
            device: DeviceRunReportTests.floor, scene: DeviceRunReportTests.scene, measurements: DeviceRunReportTests.finished()).checks)
        // A target interval or CPU sample not finite is written null.
        let odd = Self.report([Self.glass(), Self.glass(40, tick: .infinity, cpu: .nan)])
        let listed = try Self.lateFrames(odd).members().value("listed").elements()
        #expect(try listed[0].members().value("tickMs").isNull && listed[0].members().value("cpuMs").isNull)
        #expect(try listed[0].members().value("cause").string() == "linkSkipped")
        // The schema names every key it adds, and says a version 3 report may be without it.
        let schema = try Repo.read("docs/schema/device-run.md")
        for key in ["lateFrames", "causes", "lagMs", "cpuMs", "listed", "atMs", "cause", "presentedMs", "tickMs", "frames"]
            + LateFrames.Cause.allCases.map(\.rawValue)
        {
            #expect(schema.contains("`\(key)`"), "\(key)")
        }
        #expect(schema.contains("HE-183"))
    }

    @Test func `E-BENCH-11 a run without glass frames writes null and no late line`() throws {
        for run in [RunMeasurements(), DeviceRunReportTests.finished()] {
            let report = DeviceRunReport(device: DeviceRunReportTests.floor, scene: DeviceRunReportTests.scene, measurements: run)
            #expect(try Self.lateFrames(report).isNull)
            #expect(report.lines.count == 12)
            #expect(!report.lines.contains { $0.hasPrefix("late frames") })
        }
        // Glass frames the analysis refuses: null too.
        let refused = Self.report([Self.glass(lag: .nan)])
        #expect(try Self.lateFrames(refused).isNull)
        #expect(refused.lines.count == 12)
    }

    @Test func `E-BENCH-11 the lines say the causes`() {
        let lines = Self.report(Self.reported).lines
        #expect(lines.count == 13)
        #expect(lines.last == "late frames on the glass: 2 (dropped 1, link skipped 0, late to the glass 1, unattributed 0); "
            + "lag above the median p99 16.5, max 16.5 ms; CPU of the late p50 1.5, p99 1.5 ms")
        // None late: the counts are 0 and the CPU of the late is not known.
        #expect(Self.report([Self.glass(lag: 2), Self.glass(lag: 2.5)]).lines.last
            == "late frames on the glass: 0 (dropped 0, link skipped 0, late to the glass 0, unattributed 0); "
            + "lag above the median p99 0.5, max 0.5 ms; CPU of the late p50 -, p99 - ms")
    }
}
#endif
