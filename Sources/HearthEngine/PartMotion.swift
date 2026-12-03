import Foundation

/// How a part of a sprite moves with time: pure maths from an injected `EngineTime` to a `SpriteLayer.Pose`.
///
/// The engine holds no animated value (invariant 2): the caller evaluates a motion at the frame's time and writes
/// the pose into the description. The numbers come from the caller's data or from the caller itself; the engine
/// knows no asset's (D21).
///
/// A motion never gives a value that is not finite. Where there is nothing to compute (a time, a speed, an
/// amplitude or a phase that is not finite; a period that is not positive and finite) the part stands still:
/// angle 0, column 0. A flipbook without a sheet (a `count` below 1) is the exception to "stands still": its
/// column is 0 and its pose keeps the count, a cell of no sheet, which the renderer refuses
/// (`SpriteFault.cellOutOfRange`) rather than draw something the caller did not describe.
public enum PartMotion: Sendable, Hashable {
    /// A steady turn: `angle = degreesPerSecond * t`, counter-clockwise on screen for a positive speed (E-XF-2).
    case spin(degreesPerSecond: Double)
    /// A swing about the rest pose: `amplitudeDegrees * sin(2π(t / period + phase))`, `period` in seconds and
    /// `phase` in turns (E-XF-3). A part that rocks is a sway.
    case sway(amplitudeDegrees: Double, period: Double, phase: Double)
    /// A flipbook: column `floor(count * ((t / period) mod 1))` of a sheet of `count` columns, once through per
    /// `period` seconds, with `EngineTime.frameIndex`'s epsilon at a boundary (`column(at:)`). Never rotated
    /// (E-XF-4). A `count` below 1 is no sheet: the pose it gives is refused when drawn.
    case frames(count: Int, period: Double)

    /// The part's angle at `time` in degrees, counter-clockwise on screen, not wrapped. 0 for a flipbook.
    ///
    /// A spin is the one product, so it equals the formula exactly. A sway wraps the time into its period first
    /// (on the absolute `Double`, E-TIME-1), so it is as exact after a month as in the first second.
    public func angle(at time: EngineTime) -> Double {
        let angle: Double
        switch self {
        case .spin(let degreesPerSecond):
            angle = degreesPerSecond * time.seconds
        case .sway(let amplitudeDegrees, let period, let phase):
            guard let wrapped = time.wrapped(period: period) else { return 0 }
            angle = amplitudeDegrees * sin(2 * Double.pi * (wrapped / period + phase))
        case .frames:
            return 0
        }
        return angle.isFinite ? angle : 0
    }

    /// The flipbook's column at `time`, in `0..<count`. 0 for a spin or a sway.
    ///
    /// `EngineTime.frameIndex` at `count / period` columns per second: a time exactly on a boundary is that column
    /// at any uptime, and so is a time within E-TIME-1's epsilon (1e-6 of a column) before it, where a bare
    /// `floor` would still give the column before.
    public func column(at time: EngineTime) -> Int {
        guard case .frames(let count, let period) = self else { return 0 }
        return time.frameIndex(framesPerSecond: Double(count) / period, count: count)
    }

    /// This motion with its amplitude multiplied by `factor`: a gust (1.5), a calm variant (below 1). Period and
    /// phase are kept, so the part crosses its rest pose at the same times (E-XF-7). A spin and a flipbook have no
    /// amplitude and are returned as they are.
    public func scaled(amplitude factor: Double) -> PartMotion {
        guard case .sway(let amplitudeDegrees, let period, let phase) = self else { return self }
        return .sway(amplitudeDegrees: amplitudeDegrees * factor, period: period, phase: phase)
    }

    /// The pose of a layer that moves this way, at `time`: a turn about `pivot` (canvas pixels from the top-left,
    /// y down) for a spin or a sway, a cell for a flipbook, which has no pivot.
    ///
    /// The angle is wrapped to one turn in `Double` before it becomes a `Float`, so a spin is as precise after a
    /// month as at the start.
    public func pose(at time: EngineTime, pivot: CanvasPoint) -> SpriteLayer.Pose {
        if case .frames(let count, _) = self {
            return .cell(column: column(at: time), count: count)
        }
        return .turned(degrees: Float(angle(at: time).truncatingRemainder(dividingBy: 360)), pivot: pivot)
    }
}
