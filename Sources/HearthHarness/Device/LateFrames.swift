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
    /// The first `listedMost` late frames, in the order the display reported them.
    public let listed: [Late]

    /// `nil` without glass frames, with an interval, a lag or a time that is not finite, or when a lag less the
    /// median is not (lags too far apart for a `Double`). A target interval or CPU sample that is `nil` or not
    /// finite is no refusal: a NaN target interval skipped nothing, and a NaN CPU sample leaves `cpu` `nil`.
    public init?(_ glass: [GlassFrame]) {
        guard glass.allSatisfy({ $0.interval.isFinite && $0.at.isFinite }),
            let median = SampleSummary(glass.map(\.lag))?.p50,
            let lag = SampleSummary(glass.map { $0.lag - median })
        else { return nil }
        var late = [Cause]()
        var listed = [Late]()
        var cpu = [Double]()
        for frame in glass where DeviceBudgets.isHitch(frame.interval) {
            let relative = frame.lag - median
            let cause = Self.cause(of: frame, lag: relative)
            late.append(cause)
            if listed.count < Self.listedMost {
                listed.append(Late(frame: frame, cause: cause, lag: relative))
            }
            if let sample = frame.cpu {
                cpu.append(sample)
            }
        }
        causes = late
        self.lag = lag
        self.cpu = SampleSummary(cpu)
        self.listed = listed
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
