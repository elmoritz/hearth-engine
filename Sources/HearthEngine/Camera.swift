/// A point of the host's view, or a vector between two of them: points, origin at the view's top-left corner,
/// y down, in `Double`. The space a host lays its own overlays out in.
public struct ViewPoint: Sendable, Hashable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = ViewPoint(x: 0, y: 0)
}

/// What is wrong with a camera (`EngineError.invalidCamera`).
public enum CameraFault: Error, Sendable, Equatable, CustomStringConvertible {
    /// A number is NaN or infinite. The text names it: `scale`, `translation.x`, `translation.y`, `pixelsPerPoint`.
    case valueNotFinite(String)
    /// A factor is not positive, or its inverse is past a `Double`: nothing maps back through it. The text names
    /// it: `scale`, `pixelsPerPoint`, or `scale * pixelsPerPoint` for the two together.
    case notInvertible(String)

    public var description: String {
        switch self {
        case .valueNotFinite(let what): "its \(what) is not finite"
        case .notInvertible(let what): "its \(what) is not positive or has no inverse"
        }
    }
}

/// Where the world is on screen: one scale and one translation (E-CAM-1), and the display's pixels per point.
///
/// `view = translation + world * scale` in view points, and `pixel = view * pixelsPerPoint` in the pixels of the
/// target. A pure value with an exact inverse: the initialiser refuses numbers that are not finite and a scale or a
/// display scale nothing maps back through, so a camera that exists inverts. Everything is computed in `Double`
/// and narrowed once, where a position becomes a vertex.
///
/// A frame with a camera (`FrameDescription.camera`) is in world units: its tiles, quads and sprites go through
/// the camera, and a sprite in `Sprite.Space.screen` through `pixelsPerPoint` alone. The same value answers a
/// host that pins its own views to something in the world (`viewPoint(of:)`, E-CAM-6).
///
/// The camera knows no limits and no time: a zoom range, a pan clamp and an eased recentre are the host's, which
/// writes the camera it wants into the frame.
public struct Camera: Sendable, Hashable {
    /// View points per world unit: a host's fit scale times its zoom.
    public let scale: Double
    /// Where the world's origin is in the view, in points.
    public let translation: ViewPoint
    /// Pixels of the target per view point: 2 at @2x, 3 at @3x.
    public let pixelsPerPoint: Double

    public init(scale: Double = 1, translation: ViewPoint = .zero, pixelsPerPoint: Double = 1) throws(EngineError) {
        let values = [
            ("scale", scale), ("translation.x", translation.x), ("translation.y", translation.y),
            ("pixelsPerPoint", pixelsPerPoint),
        ]
        for (name, value) in values where !value.isFinite {
            throw .invalidCamera(.valueNotFinite(name))
        }
        let factors = [("scale", scale), ("pixelsPerPoint", pixelsPerPoint), ("scale * pixelsPerPoint", scale * pixelsPerPoint)]
        for (name, value) in factors where !Camera.inverts(value) {
            throw .invalidCamera(.notInvertible(name))
        }
        self.init(checked: scale, translation, pixelsPerPoint)
    }

    /// A camera of values already held to the initialiser's rules.
    private init(checked scale: Double, _ translation: ViewPoint, _ pixelsPerPoint: Double) {
        self.scale = scale
        self.translation = translation
        self.pixelsPerPoint = pixelsPerPoint
    }

    /// Whether a point multiplied by `factor` can be divided back.
    private static func inverts(_ factor: Double) -> Bool {
        factor > 0 && factor.isFinite && (1 / factor).isFinite
    }

    /// The camera of a view that fits the world at `fitScale` with the world's origin at `fitPosition`, zoomed
    /// by `zoom` and moved by `pan`: `scale = fitScale * zoom` and `translation = fitPosition + pan`, the offset
    /// in points and applied after the scale (E-CAM-2). Keeping the fit apart from the zoom and the pan is the
    /// caller's: a resize changes the fit and leaves the player's zoom and pan alone.
    public init(
        fitScale: Double, fitPosition: ViewPoint, zoom: Double, pan: ViewPoint, pixelsPerPoint: Double = 1
    ) throws(EngineError) {
        try self.init(
            scale: fitScale * zoom, translation: ViewPoint(x: fitPosition.x + pan.x, y: fitPosition.y + pan.y),
            pixelsPerPoint: pixelsPerPoint)
    }

    // MARK: The map and its inverse

    /// Where a world point is in the view, in points: what a host positions an overlay with (E-CAM-6).
    public func viewPoint(of world: WorldPoint) -> ViewPoint {
        ViewPoint(x: translation.x + world.x * scale, y: translation.y + world.y * scale)
    }

    /// The world point under a point of the view: the exact inverse of `viewPoint(of:)` (E-CAM-1).
    public func worldPoint(at view: ViewPoint) -> WorldPoint {
        WorldPoint(x: (view.x - translation.x) / scale, y: (view.y - translation.y) / scale)
    }

    /// The rectangle of the world a view of `width` by `height` points shows: what culling is handed
    /// (`GridProjection.visibleTiles`).
    public func visibleWorld(width: Double, height: Double) -> WorldRect {
        let low = worldPoint(at: .zero)
        let high = worldPoint(at: ViewPoint(x: width, y: height))
        return WorldRect(minX: low.x, minY: low.y, maxX: high.x, maxY: high.y)
    }

    /// The map from the world to view points as a 3x3 affine matrix, row by row: `[scale, 0, translation.x]`,
    /// `[0, scale, translation.y]`, `[0, 0, 1]`.
    public var matrix: [Float] {
        [Float(scale), 0, Float(translation.x), 0, Float(scale), Float(translation.y), 0, 0, 1]
    }

    /// The camera zoomed by `factor` with the world point under `anchor` kept where it is: a pinch about its
    /// centroid, folded into the translation as `translation += (anchor - translation) * (1 - factor)`
    /// (E-CAM-2). The factor is the new zoom over the old one; a range for the zoom is the caller's to hold
    /// before it asks. Throws `invalidCamera` for a factor or an anchor the resulting camera cannot hold.
    public func zoomed(by factor: Double, about anchor: ViewPoint) throws(EngineError) -> Camera {
        try Camera(
            scale: scale * factor,
            translation: ViewPoint(
                x: translation.x + (anchor.x - translation.x) * (1 - factor),
                y: translation.y + (anchor.y - translation.y) * (1 - factor)),
            pixelsPerPoint: pixelsPerPoint)
    }

    // MARK: Snapping

    /// The one rounding to a whole device pixel, for the camera and for sprites alike (E-CAM-5): the nearest,
    /// a half going up. Rounding a half up, not away from zero, commutes with a shift by whole pixels, so what
    /// is rounded in the world and what is rounded on screen agree wherever the camera is.
    static func whole(_ pixels: Double) -> Double {
        (pixels + 0.5).rounded(.down)
    }

    /// `value` times `factor`, rounded to a whole number and divided back. A product that is not finite has no
    /// whole number near it and the value is returned as it is.
    private static func snapped(_ value: Double, by factor: Double) -> Double {
        let pixels = value * factor
        return pixels.isFinite ? whole(pixels) / factor : value
    }

    /// The camera at rest: its translation moved to the nearest whole device pixel (1/3 pt at @3x), so that
    /// art drawn one texel per pixel samples texel centres (E-QUAL-5). A camera in motion is drawn as it is:
    /// nothing in the engine rounds a position while it moves (E-QUAL-6), and the host eases toward this
    /// camera when it settles.
    public func settled() -> Camera {
        Camera(
            checked: scale,
            ViewPoint(
                x: Camera.snapped(translation.x, by: pixelsPerPoint), y: Camera.snapped(translation.y, by: pixelsPerPoint)),
            pixelsPerPoint)
    }

    /// The nearest point to `world` on the device-pixel grid in world space: where the origin of a sprite that
    /// stands still goes. Such sprites are then a whole number of pixels from the world's origin and from each
    /// other, so they share the camera's sub-pixel phase while it moves and all land on whole pixels when it
    /// settles (E-CAM-5). What moves on its own is not snapped. A coordinate that is not finite comes back as
    /// it is.
    public func snapped(_ world: WorldPoint) -> WorldPoint {
        let device = scale * pixelsPerPoint
        return WorldPoint(x: Camera.snapped(world.x, by: device), y: Camera.snapped(world.y, by: device))
    }

    // MARK: Target pixels

    /// Where a world point is in the target, in pixels: its view point times the display scale.
    func pixel(of world: WorldPoint) -> (x: Double, y: Double) {
        let view = viewPoint(of: world)
        return (view.x * pixelsPerPoint, view.y * pixelsPerPoint)
    }

    /// `rect` in target pixels: the one place a frame's rectangle goes through the camera, computed in `Double`
    /// and narrowed once. In world space the rectangle is moved by `anchor` (a sprite's grid point in the world)
    /// and mapped by the camera; in screen space it is view points, scaled by the display alone.
    func pixelRect(_ rect: PixelRect, at anchor: WorldPoint = .zero, in space: Sprite.Space = .world) -> PixelRect {
        switch space {
        case .world:
            let origin = pixel(of: WorldPoint(x: Double(rect.x) + anchor.x, y: Double(rect.y) + anchor.y))
            let device = scale * pixelsPerPoint
            return PixelRect(
                x: Float(origin.x), y: Float(origin.y), width: Float(Double(rect.width) * device),
                height: Float(Double(rect.height) * device))
        case .screen:
            return PixelRect(
                x: Float(Double(rect.x) * pixelsPerPoint), y: Float(Double(rect.y) * pixelsPerPoint),
                width: Float(Double(rect.width) * pixelsPerPoint), height: Float(Double(rect.height) * pixelsPerPoint))
        }
    }
}
