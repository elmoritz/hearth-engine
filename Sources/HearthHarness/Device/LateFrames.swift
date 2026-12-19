/// The late frames of a run on the glass, each attributed to what it coincided with (HE-183, E-BENCH-11).
///
/// A frame is late when its presented interval is over 1.5x target (`DeviceBudgets.isHitch`): the frames D-HITCH-1's
/// check "presented intervals over 1.5x target" counts. Each gets one `Cause`, the first that holds:
/// a present was dropped since the frame on the glass before it; its link target came more than 1.5x target after
/// the one before (a tick skipped, the frame built late); its lag (`GlassFrame.lag`) is more than half a target
/// interval above the median lag of every glass frame (built for an on-time target, it reached the glass late);
/// else none of them. The median takes the run's constant out of the lag, so the lag less the median is how much
/// later than the run's usual frame it reached the glass.
public struct LateFrames: Sendable, Hashable {
    /// What a late frame coincided with, in the order they are tried.
    public enum Cause: String, CaseIterable, Sendable, Hashable {
        /// A present was dropped since the frame on the glass before it: the interval spans the drop.
        case dropped
        /// Its target interval is over 1.5x target: the link skipped a tick and the frame was built late.
        case linkSkipped
        /// Its lag is over half a target interval above the median: the frame path after its target (CPU, GPU, the
        /// drawable or the present) missed the deadline.
        case lateToGlass
        /// None of the three.
        case unattributed
    }

    /// One late frame as the report lists it.
    public struct Late: Sendable, Hashable {
        public let frame: GlassFrame
        public let cause: Cause
        /// Its lag less the median lag, in milliseconds.
        public let lag: Double
        /// Its GPU end less the median GPU end of the glass frames that have one, in milliseconds (HE-187): how much
        /// later than the run's usual frame the GPU finished it. `nil` when it has none, or when that difference is
        /// not finite.
        public let gpuEnd: Double?

        public init(frame: GlassFrame, cause: Cause, lag: Double, gpuEnd: Double? = nil) {
            self.frame = frame
            self.cause = cause
            self.lag = lag
            self.gpuEnd = gpuEnd
        }
    }

    /// The most late frames `listed` holds: the report crosses as one line (HE-176), so the list is the first ones,
    /// and the counts are whole.
    public static let listedMost = 32

    /// The late frames.
    public var frames: Int { causes.count }
    /// Each late frame's cause, in the order the display reported them.
    public let causes: [Cause]
    /// Every glass frame's lag less the median lag (its p50 is 0).
    public let lag: SampleSummary
    /// The CPU samples of the late frames that have one; `nil` when none has, or one is not finite.
    public let cpu: SampleSummary?
    /// The GPU times of the late frames that have a finite one (HE-187); `nil` when none has.
    public let gpu: SampleSummary?
    /// The first `listedMost` late frames, in the order the display reported them.
    public let listed: [Late]

    /// `nil` without glass frames, with an interval, a lag or a time that is not finite, or when a lag less the
    /// median is not (lags too far apart for a `Double`). A target interval or CPU sample that is `nil` or not
    /// finite is no refusal: a NaN target interval skipped nothing, and a NaN CPU sample leaves `cpu` `nil`. Nor is
    /// a GPU time or GPU end (HE-187): one missing or not finite is left out of `gpu` and of the median GPU end.
    public init?(_ glass: [GlassFrame]) {
        guard glass.allSatisfy({ $0.interval.isFinite && $0.at.isFinite }),
            let median = SampleSummary(glass.map(\.lag))?.p50,
            let lag = SampleSummary(glass.map { $0.lag - median })
        else { return nil }
        let gpuEndMedian = SampleSummary(glass.compactMap(\.gpuEnd).filter(\.isFinite))?.p50
        var late = [Cause]()
        var listed = [Late]()
        var cpu = [Double]()
        var gpu = [Double]()
        for frame in glass where DeviceBudgets.isHitch(frame.interval) {
            let relative = frame.lag - median
            let cause = Self.cause(of: frame, lag: relative)
            late.append(cause)
            if listed.count < Self.listedMost {
                listed.append(Late(
                    frame: frame, cause: cause, lag: relative, gpuEnd: Self.relative(frame.gpuEnd, to: gpuEndMedian)))
            }
            if let sample = frame.cpu {
                cpu.append(sample)
            }
            if let sample = frame.gpu, sample.isFinite {
                gpu.append(sample)
            }
        }
        causes = late
        self.lag = lag
        self.cpu = SampleSummary(cpu)
        self.gpu = SampleSummary(gpu)
        self.listed = listed
    }

    /// `value` less `median`, `nil` when either is or the difference is not finite.
    static func relative(_ value: Double?, to median: Double?) -> Double? {
        guard let value, let median else { return nil }
        let difference = value - median
        return difference.isFinite ? difference : nil
    }

    /// The late frames of `cause`; the counts of every cause add up to `frames`.
    public func count(_ cause: Cause) -> Int {
        causes.filter { $0 == cause }.count
    }

    /// The first cause that holds for a late frame whose lag less the median is `lag`.
    static func cause(of frame: GlassFrame, lag: Double) -> Cause {
        if frame.dropsBefore > 0 {
            return .dropped
        }
        if let tick = frame.tick, DeviceBudgets.isHitch(tick) {
            return .linkSkipped
        }
        return lag > DeviceBudgets.targetInterval / 2 ? .lateToGlass : .unattributed
    }
}
