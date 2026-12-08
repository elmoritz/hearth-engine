/// The form of a `time` PERF probe (E-GATE-6, HE-140): the least of N separately timed passes.
///
/// A probe runs beside every other `Perf` test and beside whatever else the machine does. The mean of one timed
/// region carries all of that; the least of several passes is bounded below by the code's own cost, so a busy
/// machine lengthens the run and leaves the number. What a probe prints is judged by `scripts/perf.py` against the
/// baseline and asserted by no test (test rule 7).
enum TimeProbe {
    enum Refusal: Error, Equatable {
        /// Fewer than one timed pass: there is no least of none.
        case passes(Int)
        /// A negative number of warm-up passes.
        case warmUp(Int)
    }

    /// The least time of one pass of `body`, in the unit of `now`: `warmUp` passes that are not timed, then
    /// `passes` timed ones. Two consecutive passes share the reading between them, so `now` is read
    /// `passes + 1` times, the first time after the warm-up. Refused before anything runs when `passes` is
    /// below 1 or `warmUp` below 0.
    static func least(passes: Int, warmUp: Int = 0, now: () -> Double, _ body: () throws -> Void) throws -> Double {
        guard passes >= 1 else { throw Refusal.passes(passes) }
        guard warmUp >= 0 else { throw Refusal.warmUp(warmUp) }
        for _ in 0..<warmUp { try body() }
        var least = Double.infinity
        var start = now()
        for _ in 0..<passes {
            try body()
            let end = now()
            least = min(least, end - start)
            start = end
        }
        return least
    }

    /// `least` on the machine's clock, in milliseconds: the one clock read of the probes of this form. The lint
    /// rule `time-probe` fails a marked clock read in any other test file that does not say why it is another form.
    static func milliseconds(passes: Int, warmUp: Int = 0, _ body: () throws -> Void) throws -> Double {
        let clock = ContinuousClock()  // lint:allow clock - a PERF time probe: printed for the perf step, never asserted
        let origin = clock.now
        return try least(passes: passes, warmUp: warmUp, now: { milliseconds(of: clock.now - origin) }, body)
    }

    /// A duration in milliseconds: its whole seconds and its attoseconds, each converted and then added.
    static func milliseconds(of duration: Duration) -> Double {
        let (seconds, attoseconds) = duration.components
        return Double(seconds) * 1000 + Double(attoseconds) / 1e15
    }
}
