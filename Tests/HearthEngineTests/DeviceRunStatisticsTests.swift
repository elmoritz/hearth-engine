#if os(macOS)
import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// E-BENCH-2: a run's samples as a summary, and a summary against a budget.
@Suite struct DeviceRunStatisticsTests {
    @Test func `E-BENCH-2 a summary is the nearest-rank p50 p99 and maximum`() throws {
        var random = SplitMix64(seed: 0xBE_0002)
        let samples = (1...200).map(Double.init).shuffled(using: &random)
        let summary = try #require(SampleSummary(samples))
        #expect(summary.count == 200)
        // ceil(200 / 2) = 100 and ceil(99 * 200 / 100) = 198: the samples are their own ranks.
        #expect(summary.p50 == 100)
        #expect(summary.p99 == 198)
        #expect(summary.maximum == 200)
    }

    @Test func `E-BENCH-2 no samples and a sample that is not finite are no summary`() {
        #expect(SampleSummary([]) == nil)
        #expect(SampleSummary([1, .nan, 3]) == nil)
        #expect(SampleSummary([.infinity]) == nil)
        #expect(SampleSummary([2, -.infinity]) == nil)
        #expect(SampleSummary([2, -3]) != nil)
    }

    @Test func `E-BENCH-2 one two 100 and 101 samples pick the stated ranks`() throws {
        let one = try #require(SampleSummary([7]))
        #expect((one.count, one.p50, one.p99, one.maximum) == (1, 7, 7, 7))
        // Two samples: the median is the lower (rank 1), the 99th percentile the upper (rank 2).
        let two = try #require(SampleSummary([9, 4]))
        #expect((two.count, two.p50, two.p99, two.maximum) == (2, 4, 9, 9))
        // 100 samples: p99 is the 99th, not the largest. 101 samples: ceil(99.99) is the 100th, not the 101st.
        let hundred = try #require(SampleSummary((1...100).map(Double.init)))
        #expect((hundred.p50, hundred.p99, hundred.maximum) == (50, 99, 100))
        let more = try #require(SampleSummary((1...101).map(Double.init)))
        #expect((more.p50, more.p99, more.maximum) == (51, 100, 101))
        #expect(SampleSummary.rank(50, of: 1) == 1)
        #expect(SampleSummary.rank(99, of: 1) == 1)
        #expect(SampleSummary.rank(50, of: 3) == 2)
        #expect(SampleSummary.rank(99, of: 200) == 198)
        #expect(SampleSummary.rank(99, of: 201) == 199)
    }

    @Test func `E-BENCH-2 1000 seeded lists agree with a sort whatever their order`() throws {
        var random = SplitMix64(seed: 0xBE_0102)
        for _ in 0..<1000 {
            let count = Int.random(in: 1...300, using: &random)
            let samples = (0..<count).map { _ in Double.random(in: -5...40, using: &random) }
            let sorted = samples.sorted()
            let summary = try #require(SampleSummary(samples))
            #expect(summary.count == count)
            // The rank, written out: the least sample with at least p percent of the list at or below it.
            func ranked(_ percent: Int) -> Double {
                sorted[Int((Double(percent) * Double(count) / 100).rounded(.up)) - 1]
            }
            #expect(summary.p50 == ranked(50))
            #expect(summary.p99 == ranked(99))
            #expect(summary.maximum == sorted[count - 1])
            #expect(summary.p50 <= summary.p99 && summary.p99 <= summary.maximum)
            #expect(SampleSummary(samples.reversed()) == summary)
            #expect(SampleSummary(samples.shuffled(using: &random)) == summary)
        }
    }

    static func check(_ value: Double?, limit: Double = 2) -> BudgetCheck {
        BudgetCheck(id: "D-WAVE-1", measure: "m", value: value, limit: limit, unit: "ms", source: "D-GPU-1")
    }

    @Test func `E-BENCH-2 a check is within at its limit and over just above`() {
        #expect(Self.check(2).verdict == .within)
        let limit = 2.0
        #expect(Self.check(limit.nextDown).verdict == .within)
        #expect(Self.check(limit.nextUp).verdict == .over)
        #expect(Self.check(0, limit: 0).verdict == .within)
        #expect(Self.check(1, limit: 0).verdict == .over)
        #expect(Self.check(-1, limit: 0).verdict == .within)
    }

    @Test func `E-BENCH-2 a check without a value is notMeasured never within`() {
        #expect(Self.check(nil).verdict == .notMeasured)
        #expect(Self.check(.nan).verdict == .notMeasured)
        #expect(Self.check(-.infinity).verdict == .notMeasured)
        #expect(Self.check(.infinity).verdict == .notMeasured)
        #expect(BudgetCheck.Verdict.notMeasured.rawValue == "notMeasured")
        // A run that measured nothing is within no budget.
        let checks = DeviceBudgets.checks(for: RunMeasurements())
        #expect(checks.count == 9)
        #expect(checks.allSatisfy { $0.verdict == .notMeasured && $0.value == nil })
    }

    @Test func `E-BENCH-2 the budgets are the catalogue's numbers`() throws {
        #expect(DeviceBudgets.framesPerSecond == 60)
        #expect(DeviceBudgets.targetInterval == 1000.0 / 60)
        #expect(DeviceBudgets.intervalTolerance == 1)
        #expect(DeviceBudgets.hitchFactor == 1.5)
        #expect(DeviceBudgets.cpu == 2)
        #expect(DeviceBudgets.sort == 1)
        #expect(DeviceBudgets.textureBytes == 64_000_000)
        #expect(Float(DeviceBudgets.framesPerSecond) == FramePolicy.interaction.preferred)
        // Each number is the one its row states.
        let catalogue = try Repo.read("docs/TestCatalogue.md")
        func row(_ id: String) throws -> String {
            try #require(catalogue.components(separatedBy: "\n").first { $0.hasPrefix("| \(id) |") })
        }
        #expect(try row("D-PACE-1").contains("≥ 99% of intervals within ±1 ms of target"))
        #expect(try row("D-HITCH-1").contains("no frame over 1.5x target"))
        #expect(try row("D-GPU-1").contains("CPU ≤ 2 ms"))
        #expect(try row("D-SORT-1").contains("full re-sort ≤ 1 ms"))
        #expect(try row("D-MEM-1").contains("textures ≤ 64 MB resident"))
        #expect(try row("D-WORST-1").contains("none at 60 Hz on the floor device"))
        // D-WAVE-1 holds the glass to D-HITCH-1 and reports the link's ticks (HE-177).
        #expect(try row("D-WAVE-1").contains(
            "no presented interval over 1.5x target, no present dropped; target intervals reported as link ticks skipped"))
        #expect(try !row("D-WAVE-1").contains("no target interval over 1.5x target"))
        // And each check names the row its limit is from.
        var run = RunMeasurements()
        run.frames = 3
        run.intervals = [DeviceBudgets.targetInterval, DeviceBudgets.targetInterval]
        run.presentedIntervals = [DeviceBudgets.targetInterval, DeviceBudgets.targetInterval + 0.5]
        run.cpu = [1.5]
        run.sort = [0.25]
        run.textureBytes = 1000
        let checks = DeviceBudgets.checks(for: run)
        #expect(checks.map(\.id) == [
            "D-WAVE-1", "D-WAVE-1", "D-WAVE-1", "D-WAVE-1", "D-WAVE-1", "D-WAVE-1", "D-WAVE-1", "D-WAVE-2", "D-WAVE-3",
        ])
        #expect(checks.map(\.measure) == Self.measures)
        #expect(checks.map(\.source) == [
            "D-PACE-1", "D-HITCH-1", "D-HITCH-1", "D-HITCH-1", "D-GPU-1", "D-WAVE-1", "D3", "D-SORT-1", "D-MEM-1",
        ])
        #expect(checks.map(\.limit) == [1, 0, 0, 0, 2, 0, 0, 1, 64_000_000])
        #expect(checks.map(\.unit) == ["ms", "frames", "presents", "ticks", "ms", "frames", "frames", "ms", "bytes"])
        let late = (DeviceBudgets.targetInterval + 0.5) - DeviceBudgets.targetInterval
        #expect(checks.map(\.value) == [late, 0, 0, 0, 1.5, 0, 0, 0.25, 1000])
        #expect(checks.allSatisfy { $0.verdict == .within })
    }

    /// The measures of `DeviceBudgets.checks(for:)`, in its order: the glass, then the link, then the rest.
    static let measures = [
        "presented interval deviation from target, p99", "presented intervals over 1.5x target", "presents dropped",
        "link ticks skipped", "CPU per frame, p99", "frames refused", "frames presented under 60", "sort per frame, p99",
        "resident texture bytes",
    ]

    /// The check of `run` that has `measure`.
    static func check(_ measure: String, of run: RunMeasurements) throws -> BudgetCheck {
        try #require(DeviceBudgets.checks(for: run).first { $0.measure == measure })
    }

    static let pace = "presented interval deviation from target, p99"
    static let hitches = "presented intervals over 1.5x target"
    static let dropped = "presents dropped"
    static let ticks = "link ticks skipped"

    @Test func `E-BENCH-2 the interval checks measure the distance from target on both sides`() throws {
        let target = DeviceBudgets.targetInterval
        var run = RunMeasurements()
        run.frames = 4
        // Presented: two early frames, one exactly at 1.5x target and one just past it.
        run.presentedIntervals = [target - 3, target - 2, 1.5 * target, (1.5 * target).nextUp]
        run.intervals = [target, target, 1.5 * target, (1.5 * target).nextUp]
        #expect(try Self.check(Self.pace, of: run).value == (1.5 * target).nextUp - target)
        #expect(try Self.check(Self.pace, of: run).verdict == .over)
        // On the glass, too: exactly 1.5x is no hitch, just past it one.
        #expect(try Self.check(Self.hitches, of: run).value == 1)
        #expect(try Self.check(Self.hitches, of: run).verdict == .over)
        // Target: exactly 1.5x skips no tick, just past it one.
        #expect(try Self.check(Self.ticks, of: run).value == 1)
        #expect(try Self.check(Self.ticks, of: run).verdict == .over)
        // An early frame is as far from the target as a late one.
        run.presentedIntervals = [target - 3]
        run.intervals = [target - 3]
        #expect(try Self.check(Self.pace, of: run).value == target - (target - 3))
        #expect(try Self.check(Self.pace, of: run).verdict == .over)
        #expect(try Self.check(Self.ticks, of: run).value == 0)
        #expect(try Self.check(Self.hitches, of: run).value == 0)
        // Within the tolerance on either side, and at it.
        run.presentedIntervals = [target - 1, target + 1, target + 0.25]
        #expect(try Self.check(Self.pace, of: run).verdict == .within)
        run.presentedIntervals = [target + 1.001]
        #expect(try Self.check(Self.pace, of: run).verdict == .over)
        // Refused frames and frames under the rate are over at one.
        run.refusedFrames = 1
        run.framesUnderRate = 2
        #expect(try Self.check("frames refused", of: run).value == 1)
        #expect(try Self.check("frames refused", of: run).verdict == .over)
        #expect(try Self.check("frames presented under 60", of: run).value == 2)
        #expect(try Self.check("frames presented under 60", of: run).verdict == .over)
    }

    @Test func `E-BENCH-2 a dropped present counts once in each glass check`() throws {
        let target = DeviceBudgets.targetInterval
        var run = RunMeasurements()
        run.frames = 4
        run.intervals = [target, target, target]
        // One drop: the interval after it spans two periods, so it is a hitch on the glass as well.
        run.presentedIntervals = [target, 2 * target]
        run.presentsDropped = 1
        #expect(try Self.check(Self.hitches, of: run).value == 1)
        #expect(try Self.check(Self.hitches, of: run).verdict == .over)
        #expect(try Self.check(Self.dropped, of: run).value == 1)
        #expect(try Self.check(Self.dropped, of: run).verdict == .over)
        // The link kept its cadence: no tick skipped.
        #expect(try Self.check(Self.ticks, of: run).value == 0)
        // A drop whose next interval is not over 1.5x target counts in the dropped presents alone.
        run.presentedIntervals = [target, 1.5 * target]
        #expect(try Self.check(Self.hitches, of: run).value == 0)
        #expect(try Self.check(Self.hitches, of: run).verdict == .within)
        #expect(try Self.check(Self.dropped, of: run).verdict == .over)
        // Two drops are two.
        run.presentsDropped = 2
        #expect(try Self.check(Self.dropped, of: run).value == 2)
        // None dropped is within at the limit.
        run.presentsDropped = 0
        #expect(try Self.check(Self.dropped, of: run).value == 0)
        #expect(try Self.check(Self.dropped, of: run).verdict == .within)
    }

    @Test func `E-BENCH-2 the glass hitch checks are not measured without presented intervals or frames`() throws {
        let target = DeviceBudgets.targetInterval
        var run = RunMeasurements()
        run.frames = 3
        run.intervals = [target, 3 * target]
        // No presented interval: no hitch is measured on the glass, whatever the target intervals say.
        #expect(try Self.check(Self.hitches, of: run).value == nil)
        #expect(try Self.check(Self.hitches, of: run).verdict == .notMeasured)
        // A presented interval that is not finite is no count.
        for broken in [Double.nan, .infinity, -.infinity] {
            run.presentedIntervals = [target, broken]
            #expect(try Self.check(Self.hitches, of: run).value == nil)
            #expect(try Self.check(Self.hitches, of: run).verdict == .notMeasured)
        }
        // A run of frames counts its drops, none at all included.
        #expect(try Self.check(Self.dropped, of: run).value == 0)
        // A run of no frames has measured no present, whatever the count holds.
        run = RunMeasurements()
        run.presentsDropped = 2
        #expect(try Self.check(Self.dropped, of: run).value == nil)
        #expect(try Self.check(Self.dropped, of: run).verdict == .notMeasured)
        // Every present dropped: the drops are over, the glass has no interval to judge.
        run.frames = 2
        #expect(try Self.check(Self.dropped, of: run).verdict == .over)
        #expect(try Self.check(Self.hitches, of: run).verdict == .notMeasured)
    }

    @Test func `E-BENCH-2 presented hitches count the intervals over 1.5x target`() {
        let target = DeviceBudgets.targetInterval
        func hitches(_ periods: [Double]) -> Double? {
            DeviceBudgets.presentedHitches(periods.map { $0 * target })
        }
        // One period is none; a frame of any length over 1.5 periods is one frame, not the periods it spans.
        #expect(hitches([1, 1, 1]) == 0)
        #expect(hitches([2]) == 1)
        #expect(hitches([2.6]) == 1)
        #expect(hitches([1, 3, 1, 2]) == 2)
        // The D-HITCH-1 boundary: exactly 1.5x target is not over it, the next interval is.
        #expect(DeviceBudgets.presentedHitches([1.5 * target]) == 0)
        #expect(DeviceBudgets.presentedHitches([(1.5 * target).nextUp]) == 1)
        #expect(DeviceBudgets.presentedHitches([(1.5 * target).nextDown]) == 0)
        // Short, early, zero and negative intervals are none.
        #expect(hitches([0.4, 0.1, 0, -2, 2]) == 1)
        // One interval, first or last in a list.
        #expect(hitches([2]) == 1 && hitches([2, 1, 1]) == 1 && hitches([1, 1, 2]) == 1)
        // No intervals, or one not finite, is no count.
        #expect(DeviceBudgets.presentedHitches([]) == nil)
        #expect(DeviceBudgets.presentedHitches([target, .nan]) == nil)
        #expect(DeviceBudgets.presentedHitches([.infinity]) == nil)
        // A very long finite interval is one hitch.
        #expect(DeviceBudgets.presentedHitches([1e300]) == 1)
    }

    @Test func `E-BENCH-2 presented hitches are the intervals over 1.5x target whatever their order`() {
        var random = SplitMix64(seed: 0xBE_0177)
        let target = DeviceBudgets.targetInterval
        for _ in 0..<1000 {
            let count = Int.random(in: 1...120, using: &random)
            let intervals = (0..<count).map { _ in Double.random(in: 0...(4 * target), using: &random) }
            let counted = DeviceBudgets.presentedHitches(intervals)
            let over = intervals.filter { $0 > 1.5 * target }.count
            #expect(counted == Double(over))
            #expect(DeviceBudgets.presentedHitches(intervals.shuffled(using: &random)) == counted)
            // A frame over 1.5x target skipped at least one period: never more hitches than skipped ticks.
            #expect((counted ?? .infinity) <= (DeviceBudgets.ticksSkipped(intervals) ?? -1))
        }
    }

    @Test func `E-BENCH-2 skipped ticks count the ticks a long target interval skipped`() throws {
        let target = DeviceBudgets.targetInterval
        func skipped(_ periods: [Double]) -> Double? {
            DeviceBudgets.ticksSkipped(periods.map { $0 * target })
        }
        // One period skips nothing; two skip one; 2.6 periods are three on the glass's grid, two skipped.
        #expect(skipped([1, 1, 1]) == 0)
        #expect(skipped([2]) == 1)
        #expect(skipped([2.6]) == 2)
        #expect(skipped([1, 3, 1, 2]) == 3)
        // The D-HITCH-1 boundary: exactly 1.5x target is not over it, the next interval is, and skips one.
        #expect(DeviceBudgets.ticksSkipped([1.5 * target]) == 0)
        #expect(DeviceBudgets.ticksSkipped([(1.5 * target).nextUp]) == 1)
        // Short and early intervals skip nothing and take nothing away; 0 and negative likewise.
        #expect(skipped([0.4, 0.1, 0, -2, 2]) == 1)
        // No intervals, or one not finite, is no count.
        #expect(DeviceBudgets.ticksSkipped([]) == nil)
        #expect(DeviceBudgets.ticksSkipped([target, .nan]) == nil)
        #expect(DeviceBudgets.ticksSkipped([.infinity]) == nil)
        // A very long finite interval is counted, not trapped.
        #expect(DeviceBudgets.ticksSkipped([1e300]) == (1e300 / target).rounded() - 1)
        // In the checks: over at one tick.
        var run = RunMeasurements()
        run.intervals = [target, 2 * target]
        let check = try #require(DeviceBudgets.checks(for: run).first { $0.measure == Self.ticks })
        #expect(check.value == 1 && check.verdict == .over)
    }

    @Test func `E-BENCH-2 skipped ticks are none exactly when no target interval is over 1.5x target`() {
        var random = SplitMix64(seed: 0xBE_0162)
        let target = DeviceBudgets.targetInterval
        for _ in 0..<1000 {
            let count = Int.random(in: 1...120, using: &random)
            let intervals = (0..<count).map { _ in Double.random(in: 0...(4 * target), using: &random) }
            let skipped = DeviceBudgets.ticksSkipped(intervals)
            let hitches = intervals.filter { $0 > 1.5 * target }.count
            #expect((skipped == 0) == (hitches == 0))
            // Every hitch skips at least one tick, and the order of the intervals does not count.
            #expect((skipped ?? -1) >= Double(hitches))
            #expect(DeviceBudgets.ticksSkipped(intervals.shuffled(using: &random)) == skipped)
        }
    }

    @Test func `E-BENCH-2 a run with target intervals and no presented ones is not measured on D-PACE-1`() throws {
        var run = RunMeasurements()
        run.frames = 3
        run.intervals = [DeviceBudgets.targetInterval, DeviceBudgets.targetInterval]
        // Target intervals never stand in for the glass: without a presented time D-PACE-1 was not measured.
        #expect(try Self.check(Self.pace, of: run).value == nil && Self.check(Self.pace, of: run).verdict == .notMeasured)
        #expect(try Self.check(Self.ticks, of: run).value == 0 && Self.check(Self.ticks, of: run).verdict == .within)
        // Presented intervals alone measure D-PACE-1 and leave the skipped ticks unmeasured.
        run.intervals = []
        run.presentedIntervals = [DeviceBudgets.targetInterval]
        #expect(try Self.check(Self.pace, of: run).verdict == .within)
        #expect(try Self.check(Self.ticks, of: run).verdict == .notMeasured)
    }

    // MARK: E-BENCH-9, the run's size

    /// A run of 3600 presented intervals at 60 Hz, the 60 s of D-WAVE-1: `late` frames one period late (an interval
    /// of two periods each) and `dropped` presents never on the glass (the interval after each spans two periods),
    /// spread through the run; the link's targets on time throughout.
    static func runOfAMinute(late: Int, dropped: Int) -> RunMeasurements {
        let target = DeviceBudgets.targetInterval
        var run = RunMeasurements()
        run.finished = true
        run.frames = 3600 + dropped
        run.intervals = Array(repeating: target, count: run.frames - 1)
        run.presentedIntervals = Array(repeating: target, count: 3600)
        let long = late + dropped
        for index in 0..<long {
            run.presentedIntervals[index * 3600 / max(long, 1) + 50] = 2 * target
        }
        run.presentsDropped = dropped
        run.cpu = Array(repeating: 1, count: 3600)
        run.sort = [0.5]
        run.textureBytes = 1_000_000
        return run
    }

    @Test func `E-BENCH-9 a run of 3600 presented intervals with 30 late and 5 dropped is over on the glass`() throws {
        let run = Self.runOfAMinute(late: 30, dropped: 5)
        #expect(run.presentedIntervals.count == 3600)
        #expect(run.presentedIntervals.filter { $0 == 2 * DeviceBudgets.targetInterval }.count == 35)
        // The 30 late and the 5 intervals spanning a drop are hitches on the glass; the 5 drops are drops.
        #expect(try Self.check(Self.hitches, of: run).value == 35)
        #expect(try Self.check(Self.hitches, of: run).verdict == .over)
        #expect(try Self.check(Self.dropped, of: run).value == 5)
        #expect(try Self.check(Self.dropped, of: run).verdict == .over)
        // 35 of 3600 is under 1%: the p99 is an on-time interval, and D-PACE-1 alone would pass the run.
        #expect(try Self.check(Self.pace, of: run).value == 0)
        #expect(try Self.check(Self.pace, of: run).verdict == .within)
        // The link kept its cadence.
        #expect(try Self.check(Self.ticks, of: run).verdict == .within)
        // The report says it: its lines and its file carry D-WAVE-1 over on both.
        let report = DeviceRunReport(
            device: DeviceRunReportTests.floor, scene: DeviceRunReportTests.scene, measurements: run)
        #expect(report.lines.contains("D-WAVE-1 presented intervals over 1.5x target: 35 frames, limit 0 (D-HITCH-1): over"))
        #expect(report.lines.contains("D-WAVE-1 presents dropped: 5 presents, limit 0 (D-HITCH-1): over"))
        let checks = try SceneValue(json: SceneJSON.parse([UInt8](report.encoded())), path: "").members()
            .value("checks").elements()
        var verdicts: [String: String] = [:]
        for check in checks {
            let members = try check.members()
            let measure = try members.value("measure").string()
            verdicts[measure] = try members.value("verdict").string()
        }
        #expect(verdicts[Self.hitches] == "over" && verdicts[Self.dropped] == "over" && verdicts[Self.pace] == "within")
    }

    @Test func `E-BENCH-9 control the same run with none late and none dropped is within on every check`() throws {
        let run = Self.runOfAMinute(late: 0, dropped: 0)
        #expect(run.presentedIntervals.count == 3600 && run.presentsDropped == 0)
        let checks = DeviceBudgets.checks(for: run)
        #expect(checks.map(\.measure) == Self.measures)
        #expect(checks.allSatisfy { $0.verdict == .within })
        #expect(try Self.check(Self.hitches, of: run).value == 0 && Self.check(Self.dropped, of: run).value == 0)
    }

    @Test func `E-BENCH-9 the p99 check is blind to 36 of 3600 off-target intervals and sees 37`() throws {
        #expect(SampleSummary.rank(99, of: 3600) == 3564)
        // 36 late frames sit above rank 3564: the p99 is on time, the glass check counts every one.
        let blind = Self.runOfAMinute(late: 36, dropped: 0)
        #expect(try Self.check(Self.pace, of: blind).verdict == .within)
        #expect(try Self.check(Self.hitches, of: blind).value == 36)
        #expect(try Self.check(Self.dropped, of: blind).verdict == .within)
        // 37 reach rank 3564.
        let seen = Self.runOfAMinute(late: 37, dropped: 0)
        #expect(try Self.check(Self.pace, of: seen).verdict == .over)
        // One late frame alone is over on the glass and drops nothing.
        let one = Self.runOfAMinute(late: 1, dropped: 0)
        #expect(try Self.check(Self.hitches, of: one).value == 1 && Self.check(Self.hitches, of: one).verdict == .over)
        #expect(try Self.check(Self.dropped, of: one).value == 0 && Self.check(Self.dropped, of: one).verdict == .within)
        #expect(try Self.check(Self.pace, of: one).verdict == .within)
    }
}
#endif
