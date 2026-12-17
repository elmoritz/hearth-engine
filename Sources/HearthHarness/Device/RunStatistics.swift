import Foundation

/// A list of samples as the numbers a budget is held to (E-BENCH-2): how many, the median, the 99th percentile
/// and the largest, by nearest rank, so each is a sample that was measured and never a value between two.
public struct SampleSummary: Sendable, Hashable {
    public let count: Int
    /// The sample of rank ceil(count / 2).
    public let p50: Double
    /// The sample of rank ceil(99 * count / 100).
    public let p99: Double
    public let maximum: Double

    /// `nil` without samples, and for a list that holds a sample that is not finite: a summary says what was
    /// measured, and such a list measured nothing that can be ranked.
    public init?(_ samples: [Double]) {
        guard !samples.isEmpty, samples.allSatisfy(\.isFinite) else { return nil }
        let sorted = samples.sorted()
        count = sorted.count
        p50 = sorted[Self.rank(50, of: sorted.count) - 1]
        p99 = sorted[Self.rank(99, of: sorted.count) - 1]
        maximum = sorted[sorted.count - 1]
    }

    /// The nearest rank of a percentile among `count` samples, counted from 1: ceil(percent * count / 100), in
    /// integers.
    static func rank(_ percent: Int, of count: Int) -> Int {
        (percent * count + 99) / 100
    }
}

/// One number of a run held to one budget of the catalogue.
public struct BudgetCheck: Sendable, Hashable {
    public enum Verdict: String, Sendable, Hashable {
        case within
        case over
        /// The run has no value for the measure. Never read as within.
        case notMeasured
    }

    /// The device row the check belongs to (`D-WAVE-1`).
    public let id: String
    public let measure: String
    public let value: Double?
    /// The most the value may be.
    public let limit: Double
    public let unit: String
    /// The catalogue row or decision the limit is quoted from.
    public let source: String

    public init(id: String, measure: String, value: Double?, limit: Double, unit: String, source: String) {
        self.id = id
        self.measure = measure
        self.value = value
        self.limit = limit
        self.unit = unit
        self.source = source
    }

    /// Within at the limit and below, over above it; a value that is missing or not finite was not measured.
    public var verdict: Verdict {
        guard let value, value.isFinite else { return .notMeasured }
        return value <= limit ? .within : .over
    }
}

/// The budgets a run on the floor device is compared with: D10's proposals, each from the catalogue row named
/// beside it (`docs/TestCatalogue.md`, *Device suite*), and D3's rate for content that moves.
public enum DeviceBudgets {
    /// D-WORST-1, D-MAP-1: "none at 60 Hz on the floor device"; the preferred rate of `FramePolicy.interaction`.
    public static let framesPerSecond = 60.0
    /// The interval between two frames at that rate, in milliseconds.
    public static let targetInterval = 1000 / framesPerSecond
    /// D-PACE-1: "≥ 99% of intervals within ±1 ms of target", in milliseconds.
    public static let intervalTolerance = 1.0
    /// D-HITCH-1: "no frame over 1.5x target".
    public static let hitchFactor = 1.5
    /// D-GPU-1: "CPU ≤ 2 ms", in milliseconds.
    public static let cpu = 2.0
    /// D-SORT-1: "full re-sort ≤ 1 ms", in milliseconds.
    public static let sort = 1.0
    /// D-MEM-1: "textures ≤ 64 MB resident", in bytes, read as the decimal megabyte, the smaller of the two.
    public static let textureBytes = 64_000_000.0

    /// The checks of a run's measurements, in a fixed order. A measure the run has no sample of has no value.
    ///
    /// D-PACE-1 is held on presented intervals, the time between frames on the glass (HE-162), and so is D-HITCH-1
    /// (HE-177): every presented interval over 1.5x target and every dropped present is over, where a p99 leaves up
    /// to 1% of the run unseen. The link's target intervals are multiples of the refresh period, so their only
    /// finding is a skipped tick, which the last D-HITCH-1 check counts.
    public static func checks(for run: RunMeasurements) -> [BudgetCheck] {
        let deviation = SampleSummary(run.presentedIntervals.map { abs($0 - targetInterval) })
        let ran = run.frames > 0
        return [
            BudgetCheck(
                id: "D-WAVE-1", measure: "presented interval deviation from target, p99", value: deviation?.p99,
                limit: intervalTolerance, unit: "ms", source: "D-PACE-1"),
            BudgetCheck(
                id: "D-WAVE-1", measure: "presented intervals over 1.5x target",
                value: presentedHitches(run.presentedIntervals), limit: 0, unit: "frames", source: "D-HITCH-1"),
            BudgetCheck(
                id: "D-WAVE-1", measure: "presents dropped", value: ran ? Double(run.presentsDropped) : nil, limit: 0,
                unit: "presents", source: "D-HITCH-1"),
            BudgetCheck(
                id: "D-WAVE-1", measure: "link ticks skipped", value: ticksSkipped(run.intervals), limit: 0,
                unit: "ticks", source: "D-HITCH-1"),
            BudgetCheck(
                id: "D-WAVE-1", measure: "CPU per frame, p99", value: SampleSummary(run.cpu)?.p99, limit: cpu, unit: "ms",
                source: "D-GPU-1"),
            BudgetCheck(
                id: "D-WAVE-1", measure: "frames refused", value: ran ? Double(run.refusedFrames) : nil, limit: 0,
                unit: "frames", source: "D-WAVE-1"),
            BudgetCheck(
                id: "D-WAVE-1", measure: "frames presented under 60", value: ran ? Double(run.framesUnderRate) : nil,
                limit: 0, unit: "frames", source: "D3"),
            BudgetCheck(
                id: "D-WAVE-2", measure: "sort per frame, p99", value: SampleSummary(run.sort)?.p99, limit: sort, unit: "ms",
                source: "D-SORT-1"),
            BudgetCheck(
                id: "D-WAVE-3", measure: "resident texture bytes", value: run.textureBytes.map { Double($0) },
                limit: textureBytes, unit: "bytes", source: "D-MEM-1"),
        ]
    }

    /// The ticks the display link skipped between frames: for each target interval over `hitchFactor` x target
    /// (D-HITCH-1), the periods it spans, to the nearest, less one. `nil` without intervals or with one that is not
    /// finite. Counted in `Double`, so no interval is too long to count. An interval over 1.5x target is at least
    /// 1.5 periods after the division too (rounding is monotonic and 1.5 is exact), so it skips at least one.
    /// The frames that stayed on the glass too long (D-HITCH-1, HE-177): the presented intervals over `hitchFactor` x
    /// target, one each however many periods it spans. `nil` without intervals or with one that is not finite.
    /// The interval after a dropped present spans it, so a drop whose next interval is over 1.5x target is counted
    /// here as well as in the presents dropped.
    static func presentedHitches(_ intervals: [Double]) -> Double? {
        guard !intervals.isEmpty, intervals.allSatisfy(\.isFinite) else { return nil }
        return Double(intervals.filter { $0 > hitchFactor * targetInterval }.count)
    }

    static func ticksSkipped(_ intervals: [Double]) -> Double? {
        guard !intervals.isEmpty, intervals.allSatisfy(\.isFinite) else { return nil }
        return intervals.reduce(0) { skipped, interval in
            guard interval > hitchFactor * targetInterval else { return skipped }
            return skipped + (interval / targetInterval).rounded() - 1
        }
    }
}

/// What a run measured, as plain numbers: the input of its report.
public struct RunMeasurements: Sendable, Hashable {
    /// The run reached its duration.
    public var finished = false
    /// Frames described after the warm-up, presented or refused.
    public var frames = 0
    /// Milliseconds between consecutive frames' engine times, after the warm-up: the display link's target times,
    /// so at a steady rate multiples of the refresh period.
    public var intervals: [Double] = []
    /// Milliseconds between consecutive frames' `presentedTime`s, the time each reached the glass (D-PACE-1,
    /// HE-162), per frame built after the warm-up that the display reported presented while the run measured.
    public var presentedIntervals: [Double] = []
    /// Frames built after the warm-up that the display reported never presented (`presentedTime` 0).
    public var presentsDropped = 0
    /// Milliseconds from the end of the frame's description to its commit, per presented frame.
    public var cpu: [Double] = []
    public var refusedFrames = 0
    /// Frames presented while the loop's content rate preferred less than `DeviceBudgets.framesPerSecond`.
    public var framesUnderRate = 0
    /// Milliseconds of the sprite sort alone, per playback frame.
    public var sort: [Double] = []
    /// The most pair tests the sort made for one frame.
    public var sortPairTests = 0
    /// Bytes of the loop's resident textures at the end, `nil` when nobody asked the library.
    public var textureBytes: Int?
    /// The process's `phys_footprint` at the end, `nil` when the kernel refused.
    public var footprintBytes: UInt64?

    public init() {}
}
