#if DEBUG
/// A shape drawn over a frame for debugging (E-DBG-1, HE-12): a line, an outlined diamond, an outlined ellipse or a
/// rectangle, outlined or filled, in one colour. Debug builds only: this type, `FrameDescription.debugShapes` and
/// everything that draws them are compiled out of a release build (lint `debug-gated`), so a consumer's overlay
/// code is `#if DEBUG` too.
///
/// A shape's points are in its `space`: in `.world` they are the frame's world units and go through its camera
/// (target pixels without one), in `.screen` they are view points, times the display scale. Its stroke `width` is
/// in view points in either space, so a line keeps its width on screen at any zoom. Every stroke segment is one
/// instance of the colour stage, premultiplied source over, with the rasteriser's edges and no antialiasing: the
/// draws a colour sprite makes. `color` is premultiplied, as every colour of a frame is.
public struct DebugShape: Sendable, Hashable {
    public enum Form: Sendable, Hashable {
        /// A segment from one point to the other, its ends cut square at the points.
        case line(from: WorldPoint, to: WorldPoint)
        /// The outline of the quadrilateral on the midpoints of the edges of a rectangle of `size` (its full width
        /// and height) about `center`: the four segments from its top vertex clockwise. A negative extent is the
        /// same diamond.
        case diamond(center: WorldPoint, size: WorldVector)
        /// The outline of the ellipse inscribed in the rectangle: a closed polyline of
        /// `DebugShape.segments(radiusX:radiusY:)` segments, its points on the ellipse.
        case ellipse(in: WorldRect)
        /// A rectangle's outline, its four edges as segments centred on them, or with `filled` its area as one
        /// instance (no stroke). A rectangle whose minimum lies above its maximum is the same rectangle.
        case rect(WorldRect, filled: Bool)
    }

    public var form: Form
    public var color: RGBA8
    /// The stroke width in view points; a filled rectangle has none. 0 or below draws no stroke.
    public var width: Double
    public var space: Sprite.Space

    /// The most segments an ellipse is drawn with. An ellipse inscribed in the largest target, 8192 pixels on a
    /// side, needs 3217 (`segments(radiusX:radiusY:)`), so only an ellipse larger than any target is held to it.
    public static let maximumSegments = 4096
    /// The fewest segments of an ellipse, however small.
    public static let minimumSegments = 16

    public init(_ form: Form, color: RGBA8, width: Double = 1, space: Sprite.Space = .world) {
        self.form = form
        self.color = color
        self.width = width
        self.space = space
    }

    public static func line(
        from: WorldPoint, to: WorldPoint, color: RGBA8, width: Double = 1, space: Sprite.Space = .world
    ) -> DebugShape {
        DebugShape(.line(from: from, to: to), color: color, width: width, space: space)
    }

    public static func diamond(
        center: WorldPoint, size: WorldVector, color: RGBA8, width: Double = 1, space: Sprite.Space = .world
    ) -> DebugShape {
        DebugShape(.diamond(center: center, size: size), color: color, width: width, space: space)
    }

    public static func ellipse(in rect: WorldRect, color: RGBA8, width: Double = 1, space: Sprite.Space = .world) -> DebugShape {
        DebugShape(.ellipse(in: rect), color: color, width: width, space: space)
    }

    public static func rect(
        _ rect: WorldRect, filled: Bool = false, color: RGBA8, width: Double = 1, space: Sprite.Space = .world
    ) -> DebugShape {
        DebugShape(.rect(rect, filled: filled), color: color, width: width, space: space)
    }

    /// The segments of an ellipse of these radii in target pixels: `max(16, ceil(perimeter / 8))`, the perimeter
    /// by Ramanujan's second approximation, held to `maximumSegments`; 0 for an ellipse without area (a radius
    /// that is 0, negative or not a number).
    public static func segments(radiusX a: Double, radiusY b: Double) -> Int {
        guard a > 0, b > 0 else { return 0 }
        let h = ((a - b) / (a + b)) * ((a - b) / (a + b))
        let perimeter = Double.pi * (a + b) * (1 + 3 * h / (10 + (4 - 3 * h).squareRoot()))
        let wanted = (perimeter / 8).rounded(.up)
        // An infinite perimeter, or one past the most, is held; the comparison is false for neither.
        guard wanted < Double(maximumSegments) else { return maximumSegments }
        return Swift.max(minimumSegments, Int(wanted))
    }

    /// The first number of the shape that is not finite, by the name `EngineError.invalidDebugShape` gives it, or
    /// nil. Builds no name for a shape that passes.
    var nonFinite: String? {
        switch form {
        case .line(let from, let to):
            if !from.x.isFinite { return "line.from.x" }
            if !from.y.isFinite { return "line.from.y" }
            if !to.x.isFinite { return "line.to.x" }
            if !to.y.isFinite { return "line.to.y" }
        case .diamond(let center, let size):
            if !center.x.isFinite { return "diamond.center.x" }
            if !center.y.isFinite { return "diamond.center.y" }
            if !size.x.isFinite { return "diamond.size.x" }
            if !size.y.isFinite { return "diamond.size.y" }
        case .ellipse(let rect):
            if let name = DebugShape.nonFinite(rect) { return "ellipse." + name }
        case .rect(let rect, _):
            if let name = DebugShape.nonFinite(rect) { return "rect." + name }
        }
        return width.isFinite ? nil : "width"
    }

    private static func nonFinite(_ rect: WorldRect) -> String? {
        if !rect.minX.isFinite { return "minX" }
        if !rect.minY.isFinite { return "minY" }
        if !rect.maxX.isFinite { return "maxX" }
        if !rect.maxY.isFinite { return "maxY" }
        return nil
    }
}
#endif
