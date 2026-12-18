/// A point the on-screen frame path passes, once each per frame it submits and in this order (HE-182, E-BENCH-10):
/// what a host's stopwatch reads to break the CPU time of a frame into phases. The engine reads no clock
/// (invariant 1); it calls the hook it is handed and nothing else, and the hook sees no value of the frame. A frame
/// refused part way has passed the points before its refusal only.
package enum FramePhase: Int, CaseIterable, Sendable, Hashable {
    /// The plan is about to sort the sprites: the submit's checks, the pinned table, the ground and the quads are
    /// planned.
    case sortBegins
    /// The sprites are sorted, the box sort and its cache included.
    case sorted
    /// The plan is built (the sprites' layers, the bars, the batches) and its texture use recorded.
    case planned
    /// The plan's instances are in the frame's buffer of the ring.
    case written
    /// The frame's command buffer is made and the plan encoded into it.
    case encoded
    /// What follows the frame (on screen, the present) is added and the command buffer committed.
    case committed
}

/// What the frame path calls at each `FramePhase` (`FrameLoop.onPhase`).
package typealias FramePhaseMark = (FramePhase) -> Void
