/// A bar over something in the world: a health or a progress bar (E-SHAPE-1..3).
///
/// A bar is anchored in the world and sized in view points. Its anchor goes through the frame's camera, and for
/// a grid anchor through the frame's projection and so its height, as the sprite it belongs to does; `rect` is
/// then laid out in points from where the anchor is in the view, so the bar keeps its size on screen at any zoom
/// and follows its sprite. In a frame without a camera the world is target pixels and a point is a pixel.
///
/// It is drawn left to right: `fill` up to `fraction` of its width, `track` from there, the pixel the edge
/// crosses their mix by the part of it the fill covers. Both are colours in the engine's one convention
/// (sRGB-encoded, premultiplied in linear light) and meet what is under them premultiplied source over, so a
/// clear track is a bar that shows its fill alone. With `ends` at `.square`, the default, its outer edges are
/// the rasteriser's: a pixel is the bar's when its centre is inside the rectangle, and nothing is rounded
/// (E-CAM-5). Other `ends` round its corners and ramp its coverage across its outline (E-SHAPE-6, -7).
///
/// `FrameDescription.bars` are a band of their own: drawn in list order after every world sprite, whatever the
/// sprites' keys, bands and boxes, and before every sprite in `Sprite.Space.screen`. A bar has no order key, no
/// hit and no texture, and it is one instance of the sprites' draw (E-SHAPE-2).
public struct Bar: Sendable, Hashable {
    /// Where a bar is fixed in the world.
    public enum Anchor: Sendable, Hashable {
        /// A point of the world.
        case world(WorldPoint)
        /// A point of the frame's grid, at its height: a sprite's `grid` point, so the bar stands where the
        /// sprite's foot does. Needs the frame's projection (`BarFault.gridWithoutProjection`).
        case grid(GridPoint)
    }

    public var anchor: Anchor
    /// The bar in view points, relative to where the anchor is in the view, y down: `x` and `y` say where its
    /// top-left corner sits against the anchor (above a sprite: a negative `y`), `width` and `height` its size.
    /// A bar whose width or height is not positive draws nothing.
    public var rect: PixelRect
    /// How much of the width is filled, from the left, clamped to `0...1`: 0 is the track alone and 1 the fill
    /// alone, each exactly as a colour draws it. A value that is not finite is refused
    /// (`BarFault.valueNotFinite`).
    public var fraction: Float
    public var fill: RGBA8
    public var track: RGBA8
    /// How the outline is drawn (HE-154): `.square` unless set, HE-15's bar bit for bit. Scene file version 11
    /// holds square ends only, so a frame with a bar whose ends are not square cannot be written as a scene file
    /// nor reported (`FrameReport`, a running host's live report included) until a version that holds them.
    public var ends: Ends

    /// The outline of a bar (E-SHAPE-6, -7): rounded corners and a soft edge. A value below 0 counts as 0; a
    /// value that is not finite is refused (`BarFault.valueNotFinite("ends.radius")`, `"ends.edgeWidth"`).
    ///
    /// With both 0 (`.square`) the bar is HE-15's: one rectangle whose pixels are the rasteriser's, the pixel the
    /// fill's edge crosses mixed as if the whole pixel were the bar's. Otherwise its coverage comes from its
    /// rounded rectangle: a ramp `edgeWidth` device pixels wide centred on the outline, and the fill's share of
    /// a pixel counted over the part of the pixel inside the bar, so the fill grows from nothing at fraction 0
    /// without a jump at either end (E-SHAPE-8). At fraction 0 and 1 such a bar keeps its outline.
    public struct Ends: Sendable, Hashable {
        /// The radius of the four corners in view points, as `rect` is, held to half the bar's shorter side: a
        /// radius of half the height or more draws a pill.
        public var radius: Float
        /// The width of the coverage ramp across the outline, in device pixels: 1 is a box filter's, 0 a hard
        /// edge (where the rasteriser and the rounded corners decide). Held to the bar's shorter side once placed,
        /// or 1 pixel where that side is shorter.
        public var edgeWidth: Float

        public init(radius: Float = 0, edgeWidth: Float = 0) {
            self.radius = radius
            self.edgeWidth = edgeWidth
        }

        /// Square, hard ends: HE-15's bar, and the default until the owner approves soft ones (E-SHAPE-10).
        public static let square = Ends()
    }

    public init(anchor: Anchor, rect: PixelRect, fraction: Float, fill: RGBA8, track: RGBA8 = .clear, ends: Ends = .square) {
        self.anchor = anchor
        self.rect = rect
        self.fraction = fraction
        self.fill = fill
        self.track = track
        self.ends = ends
    }

    /// Calls `body` with the numbers of the anchor, named as a fault names them. It allocates nothing.
    func eachAnchorValue<Failure: Error>(_ body: (String, Double) throws(Failure) -> Void) throws(Failure) {
        switch anchor {
        case .world(let point):
            try body("anchor.x", point.x)
            try body("anchor.y", point.y)
        case .grid(let point):
            try body("anchor.i", point.i)
            try body("anchor.j", point.j)
            try body("anchor.h", point.h)
        }
    }

    /// The rules the bar alone decides: a finite rectangle, a finite fraction, finite ends, a finite anchor. A bar
    /// that passes costs no name and no allocation.
    func check() throws(BarFault) {
        guard rect.isFinite else { throw .rectNotFinite }
        guard fraction.isFinite else { throw .valueNotFinite("fraction") }
        guard ends.radius.isFinite else { throw .valueNotFinite("ends.radius") }
        guard ends.edgeWidth.isFinite else { throw .valueNotFinite("ends.edgeWidth") }
        try eachAnchorValue { (name, value) throws(BarFault) in
            guard value.isFinite else { throw .valueNotFinite(name) }
        }
    }
}

/// What is wrong with a bar (`EngineError.invalidBar`).
public enum BarFault: Error, Sendable, Equatable, CustomStringConvertible {
    /// The rectangle is not finite, as given or once placed at the anchor under the frame's camera.
    case rectNotFinite
    /// A value is NaN or infinite. The text names it: `fraction`, `ends.radius`, `ends.edgeWidth`, `anchor.x`,
    /// `anchor.y`, `anchor.i`, `anchor.j`, `anchor.h`.
    case valueNotFinite(String)
    /// The bar is anchored on the grid and the frame has no projection to place it with.
    case gridWithoutProjection

    public var description: String {
        switch self {
        case .rectNotFinite: "its rectangle is not finite"
        case .valueNotFinite(let what): "its \(what) is not finite"
        case .gridWithoutProjection: "it is anchored on the grid and the frame has no projection"
        }
    }
}
