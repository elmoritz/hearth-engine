#if DEBUG
import Foundation

extension FramePlan {
    /// A point of a debug shape in target pixels, in `Double`.
    typealias DebugPixel = (x: Double, y: Double)

    /// What a stroke segment becomes (`debugStroke`).
    enum DebugStroke: Equatable {
        /// A segment of no length, or a stroke of no width: no draw.
        case nothing
        case place(Placement)
        /// A corner lies past a `Float`.
        case notFinite
    }

    /// The most draws `shape` leaves under `camera`: what the plan reserves for it beside the frame's other draws,
    /// so a frame of debug shapes allocates per frame and never per shape (E-DBG-3). A line 1, an outlined diamond
    /// or rectangle 4, a filled rectangle 1, an ellipse its segments.
    static func debugDrawCount(of shape: DebugShape, camera: Camera?) -> Int {
        switch shape.form {
        case .line:
            return 1
        case .diamond, .rect(_, filled: false):
            return 4
        case .rect(_, filled: true):
            return 1
        case .ellipse(let rect):
            let device = debugScale(shape.space, camera, mapped: true)
            return DebugShape.segments(radiusX: abs(rect.maxX - rect.minX) / 2 * device, radiusY: abs(rect.maxY - rect.minY) / 2 * device)
        }
    }

    /// Target pixels per unit of a shape's points: the camera's scale times the display's in world space, the
    /// display's in screen space, 1 without a camera. `mapped` off (E-DBG-1's control) takes a world point as
    /// target pixels whatever the camera.
    static func debugScale(_ space: Sprite.Space, _ camera: Camera?, mapped: Bool) -> Double {
        guard let camera else { return 1 }
        switch space {
        case .world: return mapped ? camera.scale * camera.pixelsPerPoint : 1
        case .screen: return camera.pixelsPerPoint
        }
    }

    /// Where a shape's point lands in the target, in `Double`: through the camera in world space (`Camera.pixel`,
    /// the map a tile's vertex takes), times the display scale in screen space, as it is without a camera.
    static func debugPixel(_ x: Double, _ y: Double, _ space: Sprite.Space, _ camera: Camera?, mapped: Bool) -> DebugPixel {
        guard let camera else { return (x, y) }
        switch space {
        case .world:
            return mapped ? camera.pixel(of: WorldPoint(x: x, y: y)) : (x, y)
        case .screen:
            return (x * camera.pixelsPerPoint, y * camera.pixelsPerPoint)
        }
    }

    /// Point `k` of an ellipse of `count` segments about `centre` with radii `a` and `b`: at angle `2 pi k / count`,
    /// counted from the right, so point `count` is point 0 and the polyline closes. `count` is at least 1.
    static func debugEllipsePoint(_ k: Int, of count: Int, centre: DebugPixel, a: Double, b: Double) -> DebugPixel {
        let angle = 2 * Double.pi * Double(k % count) / Double(count)
        return (centre.x + a * cos(angle), centre.y + b * sin(angle))
    }

    /// The four corners of a stroke from `a` to `b` in target pixels, `half` its half width: the ends moved by
    /// `half` along the unit normal either way, in `Double`, narrowed once. Top-left and top-right are the ends
    /// moved one way, bottom-left and bottom-right the other, so the two triangles of the instance are the stroke
    /// and its ends are cut square at `a` and `b`.
    static func debugStroke(from a: DebugPixel, to b: DebugPixel, half: Double) -> DebugStroke {
        let (dx, dy) = (b.x - a.x, b.y - a.y)
        let length = (dx * dx + dy * dy).squareRoot()
        guard length.isFinite else { return .notFinite }
        guard length > 0, half > 0 else { return .nothing }
        let (nx, ny) = (-dy / length * half, dx / length * half)
        let place = Placement(
            topLeft: SIMD2(Float(a.x + nx), Float(a.y + ny)), topRight: SIMD2(Float(b.x + nx), Float(b.y + ny)),
            bottomLeft: SIMD2(Float(a.x - nx), Float(a.y - ny)), bottomRight: SIMD2(Float(b.x - nx), Float(b.y - ny)),
            uv: SIMD4(0, 0, 1, 1))
        return debugFinite(place) ? .place(place) : .notFinite
    }

    static func debugFinite(_ place: Placement) -> Bool {
        place.topLeft.x.isFinite && place.topLeft.y.isFinite && place.topRight.x.isFinite && place.topRight.y.isFinite
            && place.bottomLeft.x.isFinite && place.bottomLeft.y.isFinite && place.bottomRight.x.isFinite
            && place.bottomRight.y.isFinite
    }

    /// One stroke segment of shape `index` as a draw of `color`, or nothing for a segment of no length.
    private mutating func appendDebugStroke(
        _ a: DebugPixel, _ b: DebugPixel, half: Double, color: RGBA8, index: Int
    ) throws(EngineError) {
        switch FramePlan.debugStroke(from: a, to: b, half: half) {
        case .nothing:
            return
        case .notFinite:
            throw .invalidDebugShape(index: index, reason: "position")
        case .place(let place):
            appendDebugDraw(place, color: color)
        }
    }

    private mutating func appendDebugDraw(_ place: Placement, color: RGBA8) {
        draws.append(Draw(source: .color(color), blend: .premultipliedOver))
        places.append(place)
    }

    /// The frame's debug shapes as its last draws, in list order (E-DBG-1): each stroke segment one `.color` draw,
    /// premultiplied source over with the identity shading, on the corners `debugStroke` gives it; a filled
    /// rectangle one draw on its rectangle. Nothing of a shape reaches `picking`. A shape with a number that is not
    /// finite, or with a corner past a `Float`, is refused as `invalidDebugShape`; a segment of no length, a stroke
    /// of no width, a filled rectangle and an ellipse without area draw nothing. `mapped` off (E-DBG-1's control)
    /// takes world points as target pixels. With `spans` it returns the range of draws of each shape, in list
    /// order, for the draw list; without, it allocates nothing.
    mutating func appendDebugShapes(_ frame: FrameDescription, mapped: Bool, spans: Bool) throws(EngineError) -> [Range<Int>] {
        var ranges = [Range<Int>]()
        if spans {
            ranges.reserveCapacity(frame.debugShapes.count)
        }
        let camera = frame.camera
        let display = camera?.pixelsPerPoint ?? 1
        for (index, shape) in frame.debugShapes.enumerated() {
            if let name = shape.nonFinite {
                throw .invalidDebugShape(index: index, reason: name)
            }
            let first = draws.count
            let (space, color) = (shape.space, shape.color)
            let half = shape.width * display / 2
            switch shape.form {
            case .line(let from, let to):
                try appendDebugStroke(
                    FramePlan.debugPixel(from.x, from.y, space, camera, mapped: mapped),
                    FramePlan.debugPixel(to.x, to.y, space, camera, mapped: mapped), half: half, color: color, index: index)
            case .diamond(let center, let size):
                let (w, h) = (abs(size.x) / 2, abs(size.y) / 2)
                let top = FramePlan.debugPixel(center.x, center.y - h, space, camera, mapped: mapped)
                let right = FramePlan.debugPixel(center.x + w, center.y, space, camera, mapped: mapped)
                let bottom = FramePlan.debugPixel(center.x, center.y + h, space, camera, mapped: mapped)
                let left = FramePlan.debugPixel(center.x - w, center.y, space, camera, mapped: mapped)
                try appendDebugStroke(top, right, half: half, color: color, index: index)
                try appendDebugStroke(right, bottom, half: half, color: color, index: index)
                try appendDebugStroke(bottom, left, half: half, color: color, index: index)
                try appendDebugStroke(left, top, half: half, color: color, index: index)
            case .rect(let rect, let filled):
                let low = FramePlan.debugPixel(Swift.min(rect.minX, rect.maxX), Swift.min(rect.minY, rect.maxY), space, camera, mapped: mapped)
                let high = FramePlan.debugPixel(Swift.max(rect.minX, rect.maxX), Swift.max(rect.minY, rect.maxY), space, camera, mapped: mapped)
                let (topRight, bottomLeft): (DebugPixel, DebugPixel) = ((high.x, low.y), (low.x, high.y))
                if !filled {
                    try appendDebugStroke(low, topRight, half: half, color: color, index: index)
                    try appendDebugStroke(topRight, high, half: half, color: color, index: index)
                    try appendDebugStroke(high, bottomLeft, half: half, color: color, index: index)
                    try appendDebugStroke(bottomLeft, low, half: half, color: color, index: index)
                } else if high.x > low.x, high.y > low.y {
                    let place = Placement(
                        topLeft: SIMD2(Float(low.x), Float(low.y)), topRight: SIMD2(Float(high.x), Float(low.y)),
                        bottomLeft: SIMD2(Float(low.x), Float(high.y)), bottomRight: SIMD2(Float(high.x), Float(high.y)),
                        uv: SIMD4(0, 0, 1, 1))
                    guard FramePlan.debugFinite(place) else { throw .invalidDebugShape(index: index, reason: "position") }
                    appendDebugDraw(place, color: color)
                }
            case .ellipse(let rect):
                let centre = FramePlan.debugPixel((rect.minX + rect.maxX) / 2, (rect.minY + rect.maxY) / 2, space, camera, mapped: mapped)
                let device = FramePlan.debugScale(space, camera, mapped: mapped)
                let (a, b) = (abs(rect.maxX - rect.minX) / 2 * device, abs(rect.maxY - rect.minY) / 2 * device)
                let count = DebugShape.segments(radiusX: a, radiusY: b)
                for k in 0..<count {
                    try appendDebugStroke(
                        FramePlan.debugEllipsePoint(k, of: count, centre: centre, a: a, b: b),
                        FramePlan.debugEllipsePoint(k + 1, of: count, centre: centre, a: a, b: b), half: half, color: color, index: index)
                }
            }
            if spans {
                ranges.append(first..<draws.count)
            }
        }
        return ranges
    }
}
#endif
