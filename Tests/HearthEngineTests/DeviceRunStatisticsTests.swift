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
        #expect(checks.count == 7)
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
        // And each check names the row its limit is from.
        var run = RunMeasurements()
        run.frames = 3
        run.intervals = [DeviceBudgets.targetInterval, DeviceBudgets.targetInterval + 0.5]
        run.cpu = [1.5]
        run.sort = [0.25]
        run.textureBytes = 1000
        let checks = DeviceBudgets.checks(for: run)
        #expect(checks.map(\.id) == ["D-WAVE-1", "D-WAVE-1", "D-WAVE-1", "D-WAVE-1", "D-WAVE-1", "D-WAVE-2", "D-WAVE-3"])
        #expect(checks.map(\.source) == ["D-PACE-1", "D-HITCH-1", "D-GPU-1", "D-WAVE-1", "D3", "D-SORT-1", "D-MEM-1"])
        #expect(checks.map(\.limit) == [1, 0, 2, 0, 0, 1, 64_000_000])
        #expect(checks.map(\.unit) == ["ms", "frames", "ms", "frames", "frames", "ms", "bytes"])
        let late = (DeviceBudgets.targetInterval + 0.5) - DeviceBudgets.targetInterval
        #expect(checks.map(\.value) == [late, 0, 1.5, 0, 0, 0.25, 1000])
        #expect(checks.allSatisfy { $0.verdict == .within })
    }

    @Test func `E-BENCH-2 the interval checks measure the distance from target on both sides`() {
        let target = DeviceBudgets.targetInterval
        var run = RunMeasurements()
        run.frames = 4
        // Two early frames, one exactly at 1.5x target (not a hitch) and one just past it.
        run.intervals = [target - 3, target - 2, 1.5 * target, (1.5 * target).nextUp]
        let checks = DeviceBudgets.checks(for: run)
        #expect(checks[0].value == (1.5 * target).nextUp - target)
        #expect(checks[0].verdict == .over)
        #expect(checks[1].value == 1)
        #expect(checks[1].verdict == .over)
        // An early frame is as far from the target as a late one.
        run.intervals = [target - 3]
        #expect(DeviceBudgets.checks(for: run)[0].value == target - (target - 3))
        #expect(DeviceBudgets.checks(for: run)[0].verdict == .over)
        #expect(DeviceBudgets.checks(for: run)[1].value == 0)
        // Refused frames and frames under the rate are over at one.
        run.refusedFrames = 1
        run.framesUnderRate = 2
        #expect(DeviceBudgets.checks(for: run)[3].value == 1)
        #expect(DeviceBudgets.checks(for: run)[3].verdict == .over)
        #expect(DeviceBudgets.checks(for: run)[4].value == 2)
        #expect(DeviceBudgets.checks(for: run)[4].verdict == .over)
    }
}
#endif
