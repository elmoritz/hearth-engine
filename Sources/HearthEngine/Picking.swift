/// A consumer's id for something it draws: opaque to the engine, which stores it with its drawable and hands it
/// back unchanged from a pick query, and never compares, orders or reads it (D17, E-PICK-7). Two drawables may
/// carry one id.
public struct PickID: Sendable, Hashable {
    public var value: UInt64

    public init(_ value: UInt64) {
        self.value = value
    }
}

/// A rectangle of a sprite's canvas: canvas pixels from the top-left corner, y down.
public struct CanvasRect: Sendable, Hashable {
    public var x: Float
    public var y: Float
    public var width: Float
    public var height: Float

    public init(x: Float, y: Float, width: Float, height: Float) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Where a drawable can be hit, declared in sprite space: canvas pixels from the top-left, y down, the units of
/// a pivot and of the mirror axis (E-PICK-6). The shape follows the drawable's placement, its canvas's scale into
/// its rectangle, its mirror and the frame's camera. A rectangle of negative extent is the same rectangle the
/// other way round. Every shape is closed: a point on its edge holds.
public enum HitShape: Sendable, Hashable {
    /// The whole canvas.
    case canvas
    case rectangle(CanvasRect)
    /// The ellipse inscribed in the rectangle.
    case ellipse(CanvasRect)
    /// The quadrilateral on the midpoints of the rectangle's edges.
    case diamond(CanvasRect)
    /// A closed polygon, inside by the even-odd rule. Fewer than three points are a segment or a point; none
    /// is nowhere.
    case polygon([CanvasPoint])
}

/// An asset's alpha as a hit mask (E-PICK-6): one flag per texel, laid over the whole canvas of the sprite that
/// carries it, set where the texel's alpha is at least the threshold. A value with shared storage, so every
/// sprite of one asset holds the one mask.
public struct HitMask: Sendable, Hashable {
    public let width: Int
    public let height: Int
    let opaque: [Bool]

    /// The mask of `image`'s alpha: a texel is opaque when its alpha is at least `threshold` (0 makes every
    /// texel opaque).
    public init(alphaOf image: PixelImage, threshold: UInt8 = 1) {
        width = image.width
        height = image.height
        opaque = stride(from: 3, to: image.bytes.count, by: 4).map { image.bytes[$0] >= threshold }
    }

    /// Whether the texel at (`x`, `y`) is opaque; `false` outside the mask.
    public func isOpaque(x: Int, y: Int) -> Bool {
        guard x >= 0, x < width, y >= 0, y < height else { return false }
        return opaque[y * width + x]
    }

    /// The flags as a scene file holds them (version 11): row by row over the whole mask with no padding between
    /// rows, eight flags a byte, the first flag in a byte's most significant bit; the bits of the last byte past
    /// the last flag are 0. `(width * height + 7) / 8` bytes.
    var packedBits: [UInt8] {
        var bytes = [UInt8](repeating: 0, count: (opaque.count + 7) / 8)
        for (index, flag) in opaque.enumerated() where flag {
            bytes[index >> 3] |= 0x80 >> UInt8(index & 7)
        }
        return bytes
    }

    /// The mask of `width` by `height` whose flags are `bits` as `packedBits` spells them. Nil when `bits` is
    /// not exactly the bytes of that many flags, or a bit past the last flag is set: such bytes are no mask's.
    /// The caller has held both sides to `1...PixelImage.maximumDimension`, so their product is an `Int`.
    init?(width: Int, height: Int, packedBits bits: [UInt8]) {
        let count = width * height
        guard bits.count == (count + 7) / 8 else { return nil }
        var flags = [Bool](repeating: false, count: count)
        for index in 0..<count {
            flags[index] = bits[index >> 3] & (0x80 >> UInt8(index & 7)) != 0
        }
        // The last byte's bits past the last flag.
        if count & 7 != 0, let last = bits.last, last & (0xFF >> UInt8(count & 7)) != 0 {
            return nil
        }
        self.width = width
        self.height = height
        opaque = flags
    }
}

/// What a pick query returns for a drawable and where it can be hit: the consumer's id, a declared shape and
/// optionally its asset's alpha. With a mask the drawable is hit on the opaque texels whose centre the shape
/// holds, so a point on a transparent texel is not a hit.
public struct Hit: Sendable, Hashable {
    public var id: PickID
    public var shape: HitShape
    public var mask: HitMask?

    public init(id: PickID, shape: HitShape = .canvas, mask: HitMask? = nil) {
        self.id = id
        self.shape = shape
        self.mask = mask
    }

    /// Whether every number of the shape is finite: what a frame holds a hit to.
    var isFinite: Bool {
        switch shape {
        case .canvas:
            return true
        case .rectangle(let rect), .ellipse(let rect), .diamond(let rect):
            return rect.x.isFinite && rect.y.isFinite && rect.width.isFinite && rect.height.isFinite
        case .polygon(let points):
            return points.allSatisfy { $0.x.isFinite && $0.y.isFinite }
        }
    }
}

/// The tile a tile query found: its lattice point, its level and the retained layer it belongs to (its place in
/// `FrameDescription.tileLayers`), `nil` for a loose tile of `FrameDescription.tiles`.
public struct PickedTile: Sendable, Hashable {
    public var at: LatticePoint
    public var level: Int
    public var layer: Int?

    public init(at: LatticePoint, level: Int, layer: Int?) {
        self.at = at
        self.level = level
        self.layer = layer
    }
}

/// The three pick queries of D17, answered on the CPU for one frame: what is under a point, the tile under a point
/// with its height, and what is inside a rectangle (E-PICK-1..4).
///
/// The frame plan writes it as it walks the frame, so it is the frame's own draw order and placement and cannot
/// disagree with them; the frame loop keeps the one of the frame it last handed to the display
/// (`PresentedFrame.picking`, E-PICK-5). A query is synchronous, reads only this value and requests no frame.
/// Points and rectangles are in the frame's view space: view points under a camera, target pixels without one.
/// What is tappable, what wins and how much slop a tap gets are the caller's (D17): the engine returns every
/// candidate, front to back.
public struct Picking: Sendable, Hashable {
    /// A pickable quad or sprite: its hit as given and the map from its canvas to target pixels,
    /// `x = ax * cx + bx`, `y = ay * cy + by` (a mirror is a negative `ax`). A sprite has no rotation of its own,
    /// so the map is two scales and two offsets and every shape stays itself under it.
    struct Entry: Sendable, Hashable {
        var hit: Hit
        var canvasWidth: Double
        var canvasHeight: Double
        var ax: Double
        var bx: Double
        var ay: Double
        var by: Double
    }

    /// The pickable quads and sprites in draw order.
    var entries: [Entry] = []
    /// Target pixels per unit of the query space: the camera's display scale, 1 without a camera.
    var scale: Double = 1
    var projection: GridProjection?
    var camera: Camera?
    /// The visible tiles of the frame's layers in walk order, then `loose`: the places of the plan's tile walk.
    var layerTiles: [Tile] = []
    /// Where each layer's tiles end in `layerTiles`.
    var layerEnds: [Int] = []
    var loose: [Tile] = []
    /// The plan's tile order over those places; nil for the order of the places.
    var order: [Int]?
    /// Whether the projection has a side that faces the viewer, so that a raised tile with cliff art draws faces.
    var cliffs = false

    /// A frame with nothing to pick.
    public init() {}

    // MARK: Queries

    /// The id of every pickable drawable whose hit region lies within `radius` of `point`, front to back: the
    /// exact reverse of the draw order (E-PICK-2). A radius that is negative or not a number is 0; a point that
    /// is not finite hits nothing.
    public func hits(at point: ViewPoint, radius: Double = 0) -> [PickID] {
        let x = point.x * scale
        let y = point.y * scale
        guard x.isFinite, y.isFinite else { return [] }
        let reach = radius > 0 ? radius * scale : 0
        var found = [PickID]()
        for entry in entries.reversed() where entry.reaches(x, y, within: reach) {
            found.append(entry.hit.id)
        }
        return found
    }

    /// The id of every pickable drawable whose hit region meets `rect`, edges included, front to back
    /// (E-PICK-4). A rectangle of negative extent is the same rectangle the other way round; one with a value
    /// that is not finite meets nothing.
    public func ids(in rect: PixelRect) -> [PickID] {
        let x0 = Double(rect.x) * scale
        let y0 = Double(rect.y) * scale
        let x1 = (Double(rect.x) + Double(rect.width)) * scale
        let y1 = (Double(rect.y) + Double(rect.height)) * scale
        guard x0.isFinite, y0.isFinite, x1.isFinite, y1.isFinite else { return [] }
        let box = Box(x0: Swift.min(x0, x1), y0: Swift.min(y0, y1), x1: Swift.max(x0, x1), y1: Swift.max(y0, y1))
        var found = [PickID]()
        for entry in entries.reversed() where entry.meets(box) {
            found.append(entry.hit.id)
        }
        return found
    }

    /// The topmost tile under `point` (E-PICK-3): the last drawn whose drawn shape holds it, its top and, with
    /// cliff art, the faces under it. A tile at level `L` holds the point when the line of grid positions under
    /// it, `gridPoint(at:height: t)` for `t` from 0 to `L`, meets the tile's outline: its top and facing faces
    /// are exactly the prism's silhouette. Without faces only the top, `t = L`, counts. Exact, in `Double`, with
    /// no sampling. Tiles are tried from the last drawn to the first, in the plan's own order, and a tile the
    /// plan culled is not tried: no pixel shows it. Nil without tiles, without a projection or for a point
    /// that is not finite. The tiles are the ground's: a tile of an overlay layer
    /// (`FrameDescription.overlayLayers`) is never the answer, over ground or beside it.
    public func tile(at point: ViewPoint) -> PickedTile? {
        let walked = layerTiles.count + loose.count
        guard let projection, walked > 0, point.x.isFinite, point.y.isFinite else { return nil }
        let world = camera?.worldPoint(at: point) ?? WorldPoint(x: point.x, y: point.y)
        let ground = projection.gridPoint(at: world, height: 0)
        let raised = projection.gridPoint(at: world, height: 1)
        let line = Line(i: ground.i, j: ground.j, di: raised.i - ground.i, dj: raised.j - ground.j)
        let outline = projection.outline
        // The outline's turn, so that "inside" is the same side of every edge whichever way it is listed.
        var twiceArea = 0
        for index in outline.indices {
            let a = outline[index]
            let b = outline[(index + 1) % outline.count]
            twiceArea += a.i * b.j - b.i * a.j
        }
        let way: Double = twiceArea < 0 ? -1 : 1
        for position in stride(from: walked - 1, through: 0, by: -1) {
            let index = order?[position] ?? position
            let tile = index < layerTiles.count ? layerTiles[index] : loose[index - layerTiles.count]
            let top = Double(tile.level)
            let bottom = cliffs && tile.cliff != nil ? 0 : top
            if line.meets(outline, at: tile.at, way: way, from: bottom, to: top) {
                return PickedTile(at: tile.at, level: tile.level, layer: layer(of: index))
            }
        }
        return nil
    }

    /// The layer a place of `layerTiles` belongs to; nil for a loose tile.
    private func layer(of place: Int) -> Int? {
        guard place < layerTiles.count else { return nil }
        return layerEnds.firstIndex { place < $0 }
    }

    // MARK: Geometry

    /// A closed axis-aligned box in target pixels.
    struct Box: Equatable {
        var x0: Double
        var y0: Double
        var x1: Double
        var y1: Double

        func distance(_ x: Double, _ y: Double) -> Double {
            let dx = Swift.max(x0 - x, 0, x - x1)
            let dy = Swift.max(y0 - y, 0, y - y1)
            return (dx * dx + dy * dy).squareRoot()
        }

        func meets(_ other: Box) -> Bool {
            x0 <= other.x1 && other.x0 <= x1 && y0 <= other.y1 && other.y0 <= y1
        }

        func contains(_ x: Double, _ y: Double) -> Bool {
            x >= x0 && x <= x1 && y >= y0 && y <= y1
        }
    }

    /// The grid positions under one point of the world, `(i + t * di, j + t * dj)` at height `t`.
    struct Line {
        var i: Double
        var j: Double
        var di: Double
        var dj: Double

        /// Whether the line meets the outline translated to `tile` for some height in `from...to`: the
        /// segment clipped against each edge's half-plane (Cyrus-Beck), edges included.
        func meets(_ outline: [LatticePoint], at tile: LatticePoint, way: Double, from: Double, to: Double) -> Bool {
            var low = from
            var high = to
            let qi = i - Double(tile.i)
            let qj = j - Double(tile.j)
            for index in outline.indices {
                let a = outline[index]
                let b = outline[(index + 1) % outline.count]
                let ei = Double(b.i - a.i)
                let ej = Double(b.j - a.j)
                // Inside is `way * cross(e, q(t) - a) >= 0`, linear in t: `base + t * slope >= 0`.
                let base = way * (ei * (qj - Double(a.j)) - ej * (qi - Double(a.i)))
                let slope = way * (ei * dj - ej * di)
                if slope == 0 {
                    guard base >= 0 else { return false }
                } else if slope > 0 {
                    low = Swift.max(low, -base / slope)
                } else {
                    high = Swift.min(high, -base / slope)
                }
            }
            return low <= high
        }
    }
}

extension Picking.Entry {
    /// The shape in target pixels, as what the geometry below reads.
    enum Placed {
        case box(Picking.Box)
        /// Centre and radii.
        case ellipse(x: Double, y: Double, rx: Double, ry: Double)
        case polygon([(x: Double, y: Double)])
    }

    func place(_ x: Double, _ y: Double) -> (x: Double, y: Double) {
        (ax * x + bx, ay * y + by)
    }

    /// `rect` of the canvas in target pixels.
    func box(_ x: Float, _ y: Float, _ width: Float, _ height: Float) -> Picking.Box {
        let a = place(Double(x), Double(y))
        let b = place(Double(x) + Double(width), Double(y) + Double(height))
        return Picking.Box(x0: Swift.min(a.x, b.x), y0: Swift.min(a.y, b.y), x1: Swift.max(a.x, b.x), y1: Swift.max(a.y, b.y))
    }

    var placed: Placed {
        switch hit.shape {
        case .canvas:
            return .box(box(0, 0, Float(canvasWidth), Float(canvasHeight)))
        case .rectangle(let rect):
            return .box(box(rect.x, rect.y, rect.width, rect.height))
        case .ellipse(let rect):
            let b = box(rect.x, rect.y, rect.width, rect.height)
            return .ellipse(x: (b.x0 + b.x1) / 2, y: (b.y0 + b.y1) / 2, rx: (b.x1 - b.x0) / 2, ry: (b.y1 - b.y0) / 2)
        case .diamond(let rect):
            let b = box(rect.x, rect.y, rect.width, rect.height)
            let mx = (b.x0 + b.x1) / 2
            let my = (b.y0 + b.y1) / 2
            return .polygon([(mx, b.y0), (b.x1, my), (mx, b.y1), (b.x0, my)])
        case .polygon(let points):
            return .polygon(points.map { place(Double($0.x), Double($0.y)) })
        }
    }

    /// Whether the hit region lies within `reach` of the point.
    func reaches(_ x: Double, _ y: Double, within reach: Double) -> Bool {
        let shape = placed
        // A polygon of no points is nowhere, however far the reach.
        if case .polygon(let points) = shape, points.isEmpty { return false }
        guard let mask = hit.mask else { return Picking.distance(x, y, to: shape) <= reach }
        // The opaque texels whose centre the shape holds, near enough: those in the canvas box of the reach.
        let near = Picking.Box(x0: x - reach, y0: y - reach, x1: x + reach, y1: y + reach)
        return anyTexel(of: mask, in: near, shape) { $0.distance(x, y) <= reach }
    }

    /// Whether the hit region meets `box`.
    func meets(_ box: Picking.Box) -> Bool {
        let shape = placed
        guard let mask = hit.mask else { return Picking.meets(shape, box) }
        return anyTexel(of: mask, in: box, shape) { $0.meets(box) }
    }

    /// Whether some opaque texel of `mask` whose square lies in the canvas columns and rows `near` reaches, and
    /// whose centre `shape` holds, passes `test` with its square in target pixels.
    func anyTexel(of mask: HitMask, in near: Picking.Box, _ shape: Placed, _ test: (Picking.Box) -> Bool) -> Bool {
        let texelWidth = canvasWidth / Double(mask.width)
        let texelHeight = canvasHeight / Double(mask.height)
        // The canvas range of `near`, through the inverse map, as texel indices clamped to the mask. An unbounded
        // reach is the whole mask.
        func range(_ low: Double, _ high: Double, _ a: Double, _ b: Double, _ texel: Double, _ count: Int) -> Range<Int> {
            let u = (low - b) / a / texel
            let v = (high - b) / a / texel
            // One texel more on each side, so that a texel whose edge the range only touches is tried too.
            let first = Swift.min(u, v).rounded(.down) - 1
            let last = Swift.max(u, v).rounded(.down) + 1
            // Compared before converting: an unbounded or far reach never becomes an `Int` out of range.
            let start = first > 0 ? (first < Double(count) ? Int(first) : count) : 0
            let end = last < Double(count) ? (last >= 0 ? Int(last) + 1 : 0) : count
            return start < end ? start..<end : 0..<0
        }
        let columns = range(near.x0, near.x1, ax, bx, texelWidth, mask.width)
        let rows = range(near.y0, near.y1, ay, by, texelHeight, mask.height)
        for row in rows {
            for column in columns where mask.isOpaque(x: column, y: row) {
                let square = box(
                    Float(Double(column) * texelWidth), Float(Double(row) * texelHeight), Float(texelWidth),
                    Float(texelHeight))
                let centre = place((Double(column) + 0.5) * texelWidth, (Double(row) + 0.5) * texelHeight)
                if Picking.distance(centre.x, centre.y, to: shape) <= 0, test(square) {
                    return true
                }
            }
        }
        return false
    }
}

extension Picking {
    /// The distance from a point to a placed shape, 0 inside or on it; infinite to an empty polygon.
    static func distance(_ x: Double, _ y: Double, to shape: Entry.Placed) -> Double {
        switch shape {
        case .box(let box):
            return box.distance(x, y)
        case .ellipse(let cx, let cy, let rx, let ry):
            return ellipseDistance(abs(x - cx), abs(y - cy), rx, ry)
        case .polygon(let points):
            guard !points.isEmpty else { return .infinity }
            if contains(points, x, y) { return 0 }
            var nearest = Double.infinity
            for index in points.indices {
                let a = points[index]
                let b = points[(index + 1) % points.count]
                nearest = Swift.min(nearest, segmentDistance(x, y, a, b))
            }
            return nearest
        }
    }

    /// The distance from (`x`, `y`), both at least 0, to the ellipse of semi-axes `rx` and `ry` about the origin,
    /// 0 inside. Outside, the nearest point of the boundary is `(rx^2 x / (t + rx^2), ry^2 y / (t + ry^2))` for
    /// the root `t > 0` of the boundary's equation in it, which decreases in `t`: found by bisection (Eberly,
    /// "Distance from a point to an ellipse"). A semi-axis of 0 is a segment.
    static func ellipseDistance(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double) -> Double {
        guard rx > 0, ry > 0 else {
            return segmentDistance(x, y, (-rx, -ry), (rx, ry))
        }
        let u = x / rx
        let v = y / ry
        guard u * u + v * v > 1 else { return 0 }
        let ex = rx * x
        let ey = ry * y
        func excess(_ t: Double) -> Double {
            let p = ex / (t + rx * rx)
            let q = ey / (t + ry * ry)
            return p * p + q * q - 1
        }
        var low = 0.0
        var high = (ex * ex + ey * ey).squareRoot()
        for _ in 0..<200 {
            let middle = (low + high) / 2
            guard middle > low, middle < high else { break }
            if excess(middle) > 0 {
                low = middle
            } else {
                high = middle
            }
        }
        let t = (low + high) / 2
        let nx = rx * rx * x / (t + rx * rx)
        let ny = ry * ry * y / (t + ry * ry)
        let dx = x - nx
        let dy = y - ny
        return (dx * dx + dy * dy).squareRoot()
    }

    /// The distance from (`x`, `y`) to the closed segment from `a` to `b`.
    static func segmentDistance(_ x: Double, _ y: Double, _ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> Double {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let length = dx * dx + dy * dy
        var t = length > 0 ? ((x - a.x) * dx + (y - a.y) * dy) / length : 0
        t = Swift.min(Swift.max(t, 0), 1)
        let px = a.x + t * dx - x
        let py = a.y + t * dy - y
        return (px * px + py * py).squareRoot()
    }

    /// Whether (`x`, `y`) is inside the polygon by the even-odd rule. A polygon of fewer than three points has
    /// no inside.
    static func contains(_ points: [(x: Double, y: Double)], _ x: Double, _ y: Double) -> Bool {
        guard points.count >= 3 else { return false }
        var inside = false
        var previous = points[points.count - 1]
        for point in points {
            if (point.y > y) != (previous.y > y) {
                let crossing = point.x + (y - point.y) / (previous.y - point.y) * (previous.x - point.x)
                if x < crossing {
                    inside.toggle()
                }
            }
            previous = point
        }
        return inside
    }

    /// Whether a placed shape meets a closed box.
    static func meets(_ shape: Entry.Placed, _ box: Box) -> Bool {
        switch shape {
        case .box(let own):
            return own.meets(box)
        case .ellipse(let cx, let cy, let rx, let ry):
            guard rx > 0, ry > 0 else {
                return segmentMeets(box, (cx - rx, cy - ry), (cx + rx, cy + ry))
            }
            // Scaled to the unit circle the box is still a box: they meet when its nearest point is within 1.
            let nx = (Swift.min(Swift.max(cx, box.x0), box.x1) - cx) / rx
            let ny = (Swift.min(Swift.max(cy, box.y0), box.y1) - cy) / ry
            return nx * nx + ny * ny <= 1
        case .polygon(let points):
            guard let first = points.first else { return false }
            // An edge (or the lone point) in the box, or the box inside the polygon.
            if points.count == 1 { return box.contains(first.x, first.y) }
            for index in points.indices where segmentMeets(box, points[index], points[(index + 1) % points.count]) {
                return true
            }
            return contains(points, box.x0, box.y0)
        }
    }

    /// Whether the closed segment from `a` to `b` meets the closed box: the segment clipped to it (Liang-Barsky).
    static func segmentMeets(_ box: Box, _ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> Bool {
        var low = 0.0
        var high = 1.0
        let dx = b.x - a.x
        let dy = b.y - a.y
        for (p, q) in [(-dx, a.x - box.x0), (dx, box.x1 - a.x), (-dy, a.y - box.y0), (dy, box.y1 - a.y)] {
            if p == 0 {
                guard q >= 0 else { return false }
            } else if p < 0 {
                low = Swift.max(low, q / p)
            } else {
                high = Swift.min(high, q / p)
            }
        }
        return low <= high
    }
}
