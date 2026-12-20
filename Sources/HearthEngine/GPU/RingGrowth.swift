/// How long a buffer of the on-screen instance ring is (E-API-4, HE-161): it grows geometrically and never shrinks,
/// so a need that rises frame by frame (a zoom-out, a wave of movers) allocates O(log n) buffers per slot instead of
/// one per frame. Pure: no Metal, only lengths.
enum RingGrowth {
    /// The length a slot's buffer takes to hold `needed` bytes when it holds `current` (0 for no buffer) and the
    /// device allows at most `limit` in one buffer.
    ///
    /// Holding enough keeps `current`, however much more it is. Otherwise half again, rounded up, or `needed` when
    /// that is more, so a grown buffer is under 1.5x the need that grew it; the growth never asks past `limit`, and
    /// never less than `needed` for it (a need beyond `limit` is asked for as it is, and the device refuses it). A
    /// slot's first buffer is the need. Half again that overflows `Int` is clamped like any growth past `limit`.
    static func length(needed: Int, current: Int, limit: Int) -> Int {
        guard current < needed else { return current }
        let (grown, overflow) = current.addingReportingOverflow(current / 2 + current % 2)
        return max(needed, min(overflow ? .max : grown, limit))
    }
}
