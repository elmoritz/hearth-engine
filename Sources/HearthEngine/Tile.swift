/// One tile of the ground: a lattice point of the frame's `GridProjection` and what the ground shows there
/// (E-TILE-1..5).
///
/// A tile is drawn as its outline and nothing else: the four vertices of `projection.tileOutline(at)`, each the
/// tile's lattice point plus the outline's, added as integers and put through the one transform, so the vertices
/// two tiles share have the same bits and a pixel between them belongs to exactly one (D7, E-GRID-2). The ground
/// is opaque, blending off: there is no alpha on an edge two tiles share.
///
/// A fill is laid over the bounding box of the outline, screen-aligned, as a tile's art is rendered (D6): a
/// texture's corners are the box's, and the outline cuts the tile out of it. What the art holds outside the
/// outline is never drawn; what it holds just inside it is what the edge samples, which is why ground art is
/// painted past the outline. Sampling stays inside the fill's region (E-TEX-3). A trimmed region has no box to lie
/// in and is refused (`TileFault.regionTrimmed`).
///
/// A frame draws every tile's ground before anything else, in the order given, then its opaque quads, then each
/// tile's crossfade target and overlay, then everything blended (E-PASS-3). So an opaque quad over a tile that
/// is fading or carries an overlay is covered by those layers, as far as they are opaque: they are the ground's,
/// and they are drawn after it. What stands on the ground is a sprite (or a blended quad), which is drawn after
/// every layer of every tile.
///
/// Tiles need the frame's projection, and one whose outline is a convex quadrilateral in perimeter order: four
/// vertices whose turns all go one way (`TileFault.outlineNotQuadrilateral`, `.outlineNotConvex`). Either
/// direction around is drawn.
///
/// A tile has a `level` (D13, E-ELEV-1): its top is the outline with every vertex lifted by that many units of
/// the projection's `k`, each vertex still one lattice point `(i, j, level)` through the one transform, so
/// tiles of one level share their vertices as flat ones do and a run of equal height has no seam. A tile above
/// the ground with `cliff` art also draws the sides of its prism that face the viewer, level step by level step
/// down to the ground (E-ELEV-2): each face is the four lattice points of one outline edge at two neighbouring
/// levels, so every edge two draws share, a top's, a face's or a neighbour's, has the same bits at any `k`. A
/// frame with a raised tile draws its tiles far to near (ascending `GridProjection.depth(of:)` of the lattice
/// point, ties in the order given), each tile's top and faces together, so a nearer tile covers the cliff of
/// the one behind it and the higher tile's cliff covers the step between them. A frame whose tiles are all at
/// level 0 is drawn in the order given, as it always was (E-ELEV-3).
///
/// The crossfade target and the overlay lie on the lifted top and are still blended after every ground: on a
/// tile that a nearer raised tile hides they show through that tile.
///
/// A tile of a layer the frame names in `FrameDescription.overlayLayers` is the same value drawn another way
/// (E-LAYER-8): it has no ground. Its `fill` is blended, premultiplied source over, on the outline at its level,
/// after every ground of the frame; the crossfade target and the overlay follow it as they follow a ground, `dim`
/// and `desaturate` shade all three, and `cliff` draws nothing.
///
/// Raised tiles hide one another and nothing else. Every quad and every sprite of the frame is drawn after
/// every tile, so one that stands behind a nearer raised tile is drawn over that tile's cliff and top instead
/// of being hidden by them: a sprite's `GridPoint.h` places it, and its order is among sprites only. Until the
/// engine orders them with the ground, a frame is right when nothing stands where a raised tile would hide it.
public struct Tile: Sendable, Hashable {
    /// The highest level a tile can have. A cliff is one draw per level step and facing edge, so the bound is
    /// what keeps the draws of one tile bounded.
    public static let maximumLevel = 255

    /// The ground on its way to another texture (E-TILE-5): `to` is drawn over the ground with every channel
    /// times `progress`, in linear light, so opaque art shows `to * progress + ground * (1 - progress)`.
    public struct Crossfade: Sendable, Hashable {
        public var to: Quad.Fill
        /// Clamped to `0...1`: 0 is the ground alone and draws nothing of `to`, 1 is `to` alone. The engine
        /// holds no time: the caller writes the progress of the frame (`EngineTime.progress(since:duration:)`).
        /// A value that is not finite is refused (`TileFault.valueNotFinite`).
        public var progress: Float

        public init(to: Quad.Fill, progress: Float) {
            self.to = to
            self.progress = progress
        }
    }

    /// The tile, named by the lattice point its outline starts from.
    public var at: LatticePoint
    /// The ground. Drawn opaque: its values replace what is there.
    public var fill: Quad.Fill
    public var crossfade: Crossfade?
    /// A fill blended over the ground, premultiplied source over, on the tile's own outline (E-TILE-4).
    public var overlay: Quad.Fill?
    /// Moves every layer of the tile toward its luminance in linear light (Rec. 709 weights): 0 is the colour, 1
    /// the luminance. Clamped to `0...1`; a value that is not finite is refused.
    public var desaturate: Float
    /// Scales the light of every layer of the tile by `1 - dim` and keeps alpha. Clamped to `0...1`; a value that
    /// is not finite is refused.
    public var dim: Float
    /// How many units of the projection's `k` the tile's top is lifted by: `0...Tile.maximumLevel`, 0 the
    /// ground. Any other level is refused (`TileFault.levelOutOfRange`): a tile below the ground would need the
    /// walls of its pit drawn by its neighbours.
    public var level: Int
    /// The art of the tile's cliff: drawn opaque on every side of a raised tile that faces the viewer, once per
    /// level step. It is laid over the bounding box of one step of the whole tile (the outline at a level and
    /// at the next together), screen-aligned as the ground's art is over the outline's box: a picture of a
    /// slab one level high, of which each face shows its part. `desaturate` and `dim` shade it as they do the
    /// ground. Without one a raised tile is its top alone. On a tile at level 0 it draws nothing.
    public var cliff: Quad.Fill?

    public init(
        at: LatticePoint, fill: Quad.Fill, crossfade: Crossfade? = nil, overlay: Quad.Fill? = nil, desaturate: Float = 0,
        dim: Float = 0, level: Int = 0, cliff: Quad.Fill? = nil
    ) {
        self.at = at
        self.fill = fill
        self.crossfade = crossfade
        self.overlay = overlay
        self.desaturate = desaturate
        self.dim = dim
        self.level = level
        self.cliff = cliff
    }

    /// Calls `body` with every number of this tile that must be finite, named as a fault and a scene file's path
    /// name them. The one list of them; it allocates nothing.
    func eachValue<Failure: Error>(_ body: (String, Float) throws(Failure) -> Void) throws(Failure) {
        if let crossfade {
            try body("crossfade.progress", crossfade.progress)
        }
        try body("desaturate", desaturate)
        try body("dim", dim)
    }

    /// The rule on the description: finite values and a level the engine draws.
    func check() throws(TileFault) {
        try eachValue { (name, value) throws(TileFault) in
            guard value.isFinite else { throw .valueNotFinite(name) }
        }
        guard level >= 0, level <= Tile.maximumLevel else { throw .levelOutOfRange(level) }
    }

    /// How many level steps of cliff the tile draws: its level with cliff art, none without. For a tile that
    /// passed `check()`.
    var cliffSteps: Int {
        cliff == nil ? 0 : level
    }

    /// How far the crossfade is, clamped to `0...1`; 0 without one.
    var progress: Float {
        Sprite.unit(crossfade?.progress ?? 0)
    }
}

/// What is wrong with a tile (`EngineError.invalidTile`).
public enum TileFault: Error, Sendable, Equatable, CustomStringConvertible {
    /// The frame has tiles and no projection to place them with.
    case withoutProjection
    /// The projection's tile outline has this many vertices, and a tile is drawn as four.
    case outlineNotQuadrilateral(vertices: Int)
    /// The projection's four outline vertices are not a convex quadrilateral in perimeter order: one of them is
    /// a reflex vertex, they cross, three lie on one line, two are the same, or an edge is longer than `Int`
    /// holds. The two triangles a tile is drawn as would not be its outline.
    case outlineNotConvex
    /// A value is NaN or infinite. The text names it: `crossfade.progress`, `desaturate`, `dim`.
    case valueNotFinite(String)
    /// A vertex of the tile lies past the largest `Float`, or two of them further apart than it: every number is
    /// finite, but the lattice point and the projection together put them there.
    case positionNotFinite
    /// A fill of the tile is a trimmed region: it holds part of a canvas, and a tile's fill is its whole box.
    case regionTrimmed
    /// The tile's level is below the ground or above `Tile.maximumLevel`.
    case levelOutOfRange(Int)

    public var description: String {
        switch self {
        case .withoutProjection: "the frame has no projection"
        case .outlineNotQuadrilateral(let vertices): "a tile outline of \(vertices) vertices is not drawn; a tile has four"
        case .outlineNotConvex: "a tile outline that is not a convex quadrilateral in the order of its perimeter is not drawn"
        case .valueNotFinite(let what): "its \(what) is not finite"
        case .positionNotFinite: "a vertex is at a position that is not finite"
        case .regionTrimmed: "a tile's fill cannot be a trimmed region"
        case .levelOutOfRange(let level): "its level \(level) is outside 0...\(Tile.maximumLevel)"
        }
    }
}
