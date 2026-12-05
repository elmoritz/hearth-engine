/// A point of the world a frame is drawn in, or a vector between two of them: y down, in `Double`. The world's
/// unit is the target pixel in a frame without a camera, and whatever the frame's `Camera` scales otherwise.
public struct WorldPoint: Sendable, Hashable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = WorldPoint(x: 0, y: 0)
}

/// A vector of the world: what one step along a grid axis moves a point by.
public typealias WorldVector = WorldPoint

/// A position on a grid: `i` and `j` along its two axes, in tiles, and `h` in height units above the ground.
public struct GridPoint: Sendable, Hashable {
    public var i: Double
    public var j: Double
    public var h: Double

    public init(i: Double, j: Double, h: Double = 0) {
        self.i = i
        self.j = j
        self.h = h
    }
}

/// A point of the integer lattice: a tile, named by the lattice point its outline starts from, or a vertex.
public struct LatticePoint: Sendable, Hashable {
    public var i: Int
    public var j: Int

    public init(i: Int, j: Int) {
        self.i = i
        self.j = j
    }

    /// The tile at `column` and `row` of a staggered map: rows half a tile height apart, every odd row half a
    /// tile to the right. A staggered map is the diamond lattice under another addressing, so it needs no
    /// projection of its own. Exact for every `Int`: the arithmetic wraps and never traps.
    public init(staggeredColumn column: Int, row: Int) {
        // i + j is the row, i - j twice the column plus the row's parity.
        i = column &+ (row >> 1) &+ (row & 1)
        j = row &- i
    }

    /// The staggered address of this tile: the inverse of `init(staggeredColumn:row:)`.
    public var staggered: (column: Int, row: Int) {
        let row = i &+ j
        return (i &- (row >> 1) &- (row & 1), row)
    }
}

/// What is wrong with a grid value (`EngineError.invalidGrid`).
public enum GridFault: Error, Sendable, Equatable, CustomStringConvertible {
    /// A number is NaN or infinite. The text names it: `i.x`, `k.y`, `origin.x`, `rect.minX`, `padding.maxHeight`.
    case valueNotFinite(String)
    /// The axes `i` and `j` do not span the plane: one is zero, they are parallel, or their area is past a `Double`.
    case axesParallel
    /// The tile outline has fewer than three vertices.
    case outlineTooShort(vertices: Int)
    /// A visible-tile budget no zoom can keep (E-LAYER-7): below 1, or less than what one padded tile in a view
    /// zoomed in without end already shows.
    case budgetTooSmall(Int)
    /// A view whose width or height is not positive.
    case viewNotPositive

    public var description: String {
        switch self {
        case .valueNotFinite(let what): "its \(what) is not finite"
        case .axesParallel: "its axes i and j do not span the plane"
        case .outlineTooShort(let vertices): "a tile outline of \(vertices) vertices is not a polygon"
        case .budgetTooSmall(let budget): "no zoom keeps the visible tiles within a budget of \(budget)"
        case .viewNotPositive: "a view without area shows no tile"
        }
    }
}

/// A rectangle of the world, edges included: what a camera shows, or the box around a tile.
public struct WorldRect: Sendable, Hashable {
    public var minX: Double
    public var minY: Double
    public var maxX: Double
    public var maxY: Double

    public init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX
        self.minY = minY
        self.maxX = maxX
        self.maxY = maxY
    }

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.init(minX: x, minY: y, maxX: x + width, maxY: y + height)
    }

    /// Whether the two rectangles share a point. Edges count: rectangles that only touch intersect.
    public func intersects(_ other: WorldRect) -> Bool {
        minX <= other.maxX && maxX >= other.minX && minY <= other.maxY && maxY >= other.minY
    }
}

/// How far what stands on a tile reaches past the tile's outline (E-GRID-4): up to `maxHeight` height units
/// along the projection's `k`, and a sprite's overhang in world units on each side.
public struct GridPadding: Sendable, Hashable {
    public var maxHeight: Double
    public var left: Double
    public var right: Double
    public var top: Double
    public var bottom: Double

    public init(maxHeight: Double = 0, left: Double = 0, right: Double = 0, top: Double = 0, bottom: Double = 0) {
        self.maxHeight = maxHeight
        self.left = left
        self.right = right
        self.top = top
        self.bottom = bottom
    }

    public static let none = GridPadding()
}

/// The extent of a map in tiles. Each end is clamped to `-limit...limit`: past 2^52 a `Double` no longer tells
/// one tile from the next.
public struct GridBounds: Sendable, Hashable {
    public static let limit = 1 << 52

    public let i: ClosedRange<Int>
    public let j: ClosedRange<Int>

    public init(i: ClosedRange<Int>, j: ClosedRange<Int>) {
        self.i = i.clamped(to: -GridBounds.limit...GridBounds.limit)
        self.j = j.clamped(to: -GridBounds.limit...GridBounds.limit)
    }
}

/// A set of tiles as one run of `i` per row `j`: the tiles a camera shows (E-GRID-4). Rows ascend and none is empty.
public struct GridRange: Sendable, Hashable {
    public struct Row: Sendable, Hashable {
        public var j: Int
        public var i: ClosedRange<Int>

        public init(j: Int, i: ClosedRange<Int>) {
            self.j = j
            self.i = i
        }
    }

    public var rows: [Row]

    public init(rows: [Row] = []) {
        self.rows = rows
    }

    /// How many tiles the range holds.
    public var count: Int {
        rows.reduce(0) { $0 + $1.i.count }
    }

    public func contains(_ tile: LatticePoint) -> Bool {
        rows.contains { $0.j == tile.j && $0.i.contains(tile.i) }
    }
}

/// The grid a scene is laid out on (D12): what one step along each grid axis and one unit of height move a point
/// by on screen, and the outline of a tile.
///
/// A pure value. It maps grid positions to world points and back, gives every tile its outline, says which
/// tiles a camera shows and how far along the view direction a position is. Tile layers, the default depth key,
/// picking and culling read it; a frame that has none never reaches any of it.
///
/// A projection that exists is usable: the initialiser refuses numbers that are not finite, axes that do not span
/// the plane and an outline that is no polygon, so the inverse always exists. v1 covers parallelogram tiles: a
/// diamond at any ratio (`diamond`), an orthogonal grid (`orthogonal`), any sheared lattice, and a staggered map
/// through `LatticePoint(staggeredColumn:row:)`.
public struct GridProjection: Sendable, Hashable {
    /// The outline of a parallelogram tile: the unit cell of the lattice.
    public static let parallelogram = [
        LatticePoint(i: 0, j: 0), LatticePoint(i: 1, j: 0), LatticePoint(i: 1, j: 1), LatticePoint(i: 0, j: 1),
    ]

    /// What one tile along the first grid axis moves a point by.
    public let i: WorldVector
    /// What one tile along the second grid axis moves a point by.
    public let j: WorldVector
    /// What one unit of height moves a point by: up the screen in an isometric view, zero in a flat one.
    public let k: WorldVector
    /// Where grid (0, 0, 0) is.
    public let origin: WorldPoint
    /// The tile as a polygon in lattice coordinates, relative to the tile's own lattice point.
    public let outline: [LatticePoint]

    public init(
        i: WorldVector, j: WorldVector, k: WorldVector = .zero, origin: WorldPoint = .zero,
        outline: [LatticePoint] = GridProjection.parallelogram
    ) throws(EngineError) {
        let values = [
            ("i.x", i.x), ("i.y", i.y), ("j.x", j.x), ("j.y", j.y), ("k.x", k.x), ("k.y", k.y), ("origin.x", origin.x),
            ("origin.y", origin.y),
        ]
        for (name, value) in values where !value.isFinite {
            throw .invalidGrid(.valueNotFinite(name))
        }
        let area = i.x * j.y - i.y * j.x
        guard area != 0, area.isFinite else { throw .invalidGrid(.axesParallel) }
        guard outline.count >= 3 else { throw .invalidGrid(.outlineTooShort(vertices: outline.count)) }
        self.i = i
        self.j = j
        self.k = k
        self.origin = origin
        self.outline = outline
    }

    /// A diamond lattice: tiles `tileWidth` wide and `tileHeight` high on screen, `i` running down to the right
    /// and `j` down to the left, one unit of height `step` straight up.
    public static func diamond(
        tileWidth: Double, tileHeight: Double, step: Double = 0, origin: WorldPoint = .zero
    ) throws(EngineError) -> GridProjection {
        try GridProjection(
            i: WorldVector(x: tileWidth / 2, y: tileHeight / 2), j: WorldVector(x: -tileWidth / 2, y: tileHeight / 2),
            k: WorldVector(x: 0, y: -step), origin: origin)
    }

    /// An orthogonal lattice of square cells: `i` to the right, `j` down, one unit of height `step` straight up.
    public static func orthogonal(cell: Double, step: Double = 0, origin: WorldPoint = .zero) throws(EngineError) -> GridProjection {
        try GridProjection(
            i: WorldVector(x: cell, y: 0), j: WorldVector(x: 0, y: cell), k: WorldVector(x: 0, y: -step), origin: origin)
    }

    /// The area of one tile, signed: negative for a lattice that is mirrored.
    private var area: Double { i.x * j.y - i.y * j.x }

    // MARK: Positions

    /// Where a grid position is in the world (E-GRID-1). Each coordinate is one sum of three products, and each
    /// product and sum rounds monotonically: a greater `i` never gives a lesser coordinate along a rising axis.
    public func worldPoint(of point: GridPoint) -> WorldPoint {
        WorldPoint(
            x: origin.x + (point.i * i.x + point.j * j.x + point.h * k.x),
            y: origin.y + (point.i * i.y + point.j * j.y + point.h * k.y))
    }

    /// Where a lattice point is in the world: the one transform every tile vertex goes through (E-GRID-2).
    public func worldPoint(of lattice: LatticePoint) -> WorldPoint {
        worldPoint(of: GridPoint(i: Double(lattice.i), j: Double(lattice.j), h: 0))
    }

    /// The grid position that lies at `world` on the plane of height `height`: the exact inverse of
    /// `worldPoint(of:)` on that plane (E-GRID-1).
    public func gridPoint(at world: WorldPoint, height: Double = 0) -> GridPoint {
        let x = world.x - origin.x - height * k.x
        let y = world.y - origin.y - height * k.y
        return GridPoint(i: (x * j.y - y * j.x) / area, j: (y * i.x - x * i.y) / area, h: height)
    }

    /// The vertices of `tile` in the world, in the outline's order. A vertex is the tile's lattice point plus
    /// the outline's, added as integers and then projected, so two tiles that share a vertex compute it from the
    /// same integers and get the same bits (E-GRID-2, D7). The sum wraps at the ends of `Int` and never traps.
    public func tileOutline(_ tile: LatticePoint) -> [WorldPoint] {
        outline.map { tileVertex(tile, $0) }
    }

    /// One vertex of `tile`'s outline: the one sum and the one transform `tileOutline` is made of, for a caller
    /// that wants no array (a frame's tiles).
    func tileVertex(_ tile: LatticePoint, _ vertex: LatticePoint) -> WorldPoint {
        worldPoint(of: LatticePoint(i: tile.i &+ vertex.i, j: tile.j &+ vertex.j))
    }

    /// That vertex at an integer `level` (E-ELEV-1): the lattice point `(i, j, level)` through the same
    /// transform, so every tile and every cliff face that has the point computes it from the same three
    /// integers. At level 0 it is `tileVertex(_:_:)`, bit for bit.
    func tileVertex(_ tile: LatticePoint, _ vertex: LatticePoint, level: Int) -> WorldPoint {
        worldPoint(of: GridPoint(i: Double(tile.i &+ vertex.i), j: Double(tile.j &+ vertex.j), h: Double(level)))
    }

    /// The edges of the outline whose side of a raised tile faces the viewer (E-ELEV-2), each named by the
    /// index of the vertex it starts at: those the lift moves the top inward across, so that the side under
    /// them shows. With `k = a*i + b*j`, the numbers of `depth(of:)`, an edge `(di, dj)` of an outline that
    /// turns `way` is one when `way * (di*b - dj*a) > 0`. A flat projection has none, and neither has an edge
    /// along `k`, whose side has no area. For an outline whose turns go one way (`outlineTurnsOneWay`).
    var cliffEdges: [Int] {
        let count = outline.count
        guard let way = GridProjection.turn(outline[0], outline[1], outline[2]), way != 0 else { return [] }
        let (a, b) = heightInPlane
        return outline.indices.filter { index in
            let from = outline[index]
            let to = outline[(index + 1) % count]
            let di = Double(to.i) - Double(from.i)
            let dj = Double(to.j) - Double(from.j)
            return Double(way) * (di * b - dj * a) > 0
        }
    }

    /// Whether every turn of the outline goes the same way, none of them straight: for four vertices, a convex
    /// quadrilateral in perimeter order, which is what two triangles along one diagonal cover exactly once
    /// (E-TILE-1). A reflex vertex, a crossing order, three vertices on one line and a repeated vertex all fail
    /// it. Exact in lattice integers; an edge longer than `Int` holds fails it too, as a tile's vertices would
    /// wrap along it.
    var outlineTurnsOneWay: Bool {
        var way = 0
        for index in outline.indices {
            let turn = GridProjection.turn(
                outline[index], outline[(index + 1) % outline.count], outline[(index + 2) % outline.count])
            guard let turn, turn != 0, way == 0 || turn == way else { return false }
            way = turn
        }
        return true
    }

    /// Which way the path from `a` over `b` to `c` turns in lattice coordinates: the sign of the cross product
    /// of its two edges, 0 when it goes straight on or back. The products are taken at full width, so the sign
    /// is exact for any edges; nil when an edge itself is longer than `Int` holds.
    static func turn(_ a: LatticePoint, _ b: LatticePoint, _ c: LatticePoint) -> Int? {
        let (ui, first) = b.i.subtractingReportingOverflow(a.i)
        let (uj, second) = b.j.subtractingReportingOverflow(a.j)
        let (vi, third) = c.i.subtractingReportingOverflow(b.i)
        let (vj, fourth) = c.j.subtractingReportingOverflow(b.j)
        guard !first, !second, !third, !fourth else { return nil }
        let left = ui.multipliedFullWidth(by: vj)
        let right = uj.multipliedFullWidth(by: vi)
        if left.high != right.high {
            return left.high < right.high ? -1 : 1
        }
        if left.low != right.low {
            return left.low < right.low ? -1 : 1
        }
        return 0
    }

    /// `rect` moved by where `point` is: the rectangle of a sprite placed at a grid position (E-GRID-3). The one
    /// place a grid point becomes target pixels: the sum is taken in `Double` and narrowed once.
    public func placed(_ rect: PixelRect, at point: GridPoint) -> PixelRect {
        let world = worldPoint(of: point)
        return PixelRect(
            x: Float(Double(rect.x) + world.x), y: Float(Double(rect.y) + world.y), width: rect.width, height: rect.height)
    }

    // MARK: Depth

    /// How far along the view direction a position is, the greater the nearer the viewer (E-GRID-5).
    ///
    /// The view direction is the grid direction that projects to nothing: with `k = a*i + b*j`, a step of
    /// (-a, -b, 1) moves no point on screen. The viewer is on its +h side, so `depth = h - a*i - b*j`: on the
    /// (48, 28) diamond with `k` 14 points up, `i / 2 + j / 2 + h`. A flat projection (`k` zero) gives `h`.
    public func depth(of point: GridPoint) -> Double {
        let (a, b) = heightInPlane
        return point.h - a * point.i - b * point.j
    }

    /// `k` in the plane's own axes: the `a` and `b` of `k = a*i + b*j`, the one place they are computed. The
    /// view direction toward the viewer is `(-a, -b, 1)`; `depth(of:)`, `cliffEdges` and the box sort read it.
    var heightInPlane: (a: Double, b: Double) {
        ((k.x * j.y - k.y * j.x) / area, (k.y * i.x - k.x * i.y) / area)
    }

    // MARK: Culling

    /// The box around `tile` and what stands on it: its outline, raised by up to `padding.maxHeight` and widened
    /// by the overhang (E-GRID-4). It is the tile's lattice point in the world plus one extent every tile shares.
    public func tileBounds(_ tile: LatticePoint, padding: GridPadding = .none) -> WorldRect {
        bounds(at: worldPoint(of: tile), extent(padding))
    }

    private func bounds(at anchor: WorldPoint, _ extent: WorldRect) -> WorldRect {
        WorldRect(
            minX: anchor.x + extent.minX, minY: anchor.y + extent.minY, maxX: anchor.x + extent.maxX,
            maxY: anchor.y + extent.maxY)
    }

    /// The padded box of a tile relative to its lattice point.
    private func extent(_ padding: GridPadding) -> WorldRect {
        var box = WorldRect(minX: .infinity, minY: .infinity, maxX: -.infinity, maxY: -.infinity)
        for vertex in outline {
            let x = Double(vertex.i) * i.x + Double(vertex.j) * j.x
            let y = Double(vertex.i) * i.y + Double(vertex.j) * j.y
            box = WorldRect(minX: min(box.minX, x), minY: min(box.minY, y), maxX: max(box.maxX, x), maxY: max(box.maxY, y))
        }
        let lift = WorldVector(x: padding.maxHeight * k.x, y: padding.maxHeight * k.y)
        return WorldRect(
            minX: min(box.minX, box.minX + lift.x) - padding.left, minY: min(box.minY, box.minY + lift.y) - padding.top,
            maxX: max(box.maxX, box.maxX + lift.x) + padding.right, maxY: max(box.maxY, box.maxY + lift.y) + padding.bottom)
    }

    /// The tiles of `bounds` a camera showing `rect` has to draw: exactly those whose `tileBounds` with this
    /// padding intersect the rectangle, edges included, so no tile is missing and none is extra (E-GRID-4).
    ///
    /// Each row's run is found on that predicate itself, by binary search: along a row a tile's box moves
    /// monotonically with `i`, rounding included, so the tiles that intersect are one run. Only the rows to look
    /// at come from the inverse (the rectangle's corners, widened by a row), which holds while the inverse is
    /// good to a tile: any projection and coordinates whose products stay far inside a `Double`.
    ///
    /// Throws `invalidGrid(.valueNotFinite)` for a rectangle or a padding that is not finite.
    public func visibleTiles(
        in rect: WorldRect, padding: GridPadding = .none, within bounds: GridBounds
    ) throws(EngineError) -> GridRange {
        var rows = [GridRange.Row]()
        try eachVisibleRow(in: rect, padding: padding, within: bounds) { j, run in
            rows.append(GridRange.Row(j: j, i: run))
        }
        return GridRange(rows: rows)
    }

    /// `visibleTiles` as a walk: `body` is called with each row `j` that has a visible tile and its run of `i`,
    /// rows ascending. It allocates nothing, so a frame that culls a retained layer pays per row and never per
    /// tile (E-LAYER-4). Throws what `visibleTiles` throws.
    func eachVisibleRow(
        in rect: WorldRect, padding: GridPadding, within bounds: GridBounds, _ body: (Int, ClosedRange<Int>) -> Void
    ) throws(EngineError) {
        try GridProjection.requireFinite(
            ("rect.minX", rect.minX), ("rect.minY", rect.minY), ("rect.maxX", rect.maxX), ("rect.maxY", rect.maxY))
        try GridProjection.requireFinite(padding)
        let extent = extent(padding)
        // A tile intersects when its lattice point lies in the rectangle grown by the extent; the rows of that
        // rectangle's corners bound the rows to look at.
        var low = Double.infinity
        var high = -Double.infinity
        func corner(_ x: Double, _ y: Double) {
            let row = gridPoint(at: WorldPoint(x: x, y: y)).j
            low = min(low, row)
            high = max(high, row)
        }
        corner(rect.minX - extent.maxX, rect.minY - extent.maxY)
        corner(rect.minX - extent.maxX, rect.maxY - extent.minY)
        corner(rect.maxX - extent.minX, rect.minY - extent.maxY)
        corner(rect.maxX - extent.minX, rect.maxY - extent.minY)
        let first = GridProjection.clamped(low.rounded(.down) - 1, to: bounds.j)
        let last = GridProjection.clamped(high.rounded(.up) + 1, to: bounds.j)
        guard first <= last else { return }
        // Along the row x rises with i or falls with it, and so does y: each constraint is a prefix or a
        // suffix of the row, and the run is what the four leave.
        let risingX = i.x >= 0
        let risingY = i.y >= 0
        for j in first...last {
            func box(_ i: Int) -> WorldRect {
                self.bounds(at: worldPoint(of: LatticePoint(i: i, j: j)), extent)
            }
            let start = max(
                GridProjection.first(in: bounds.i) { risingX ? box($0).maxX >= rect.minX : box($0).minX <= rect.maxX },
                GridProjection.first(in: bounds.i) { risingY ? box($0).maxY >= rect.minY : box($0).minY <= rect.maxY })
            let end = min(
                GridProjection.first(in: bounds.i) { risingX ? box($0).minX > rect.maxX : box($0).maxX < rect.minX },
                GridProjection.first(in: bounds.i) { risingY ? box($0).minY > rect.maxY : box($0).maxY < rect.minY }) - 1
            if start <= end {
                body(j, start...end)
            }
        }
    }

    /// Throws `invalidGrid(.valueNotFinite)` naming the first value that is not finite.
    private static func requireFinite(_ values: (String, Double)...) throws(EngineError) {
        for (name, value) in values where !value.isFinite {
            throw .invalidGrid(.valueNotFinite(name))
        }
    }

    private static func requireFinite(_ padding: GridPadding) throws(EngineError) {
        try requireFinite(
            ("padding.maxHeight", padding.maxHeight), ("padding.left", padding.left), ("padding.right", padding.right),
            ("padding.top", padding.top), ("padding.bottom", padding.bottom))
    }

    /// The least `Camera.scale` at which no pan of a view of `viewWidth` by `viewHeight` points shows more than
    /// `visibleTileBudget` tiles (`visibleTiles` of the view's world rectangle with this padding, E-LAYER-7): the
    /// camera's minimum zoom. The camera holds no range; the host clamps its zoom to this.
    ///
    /// The bound: a tile is visible when its lattice point lies in the view's rectangle grown by the padded
    /// tile's box, and the cells of the lattice anchored at those points do not overlap and lie in that
    /// rectangle grown once more by a cell's box. So `count * cellArea <= (w + extentX + cellX) * (h + extentY +
    /// cellY)` for a view of `w` by `h` world units, and the scale is where the right side equals the budget's
    /// area. Throws `invalidGrid`: `.valueNotFinite` for a side or a padding that is not finite,
    /// `.viewNotPositive` for a side that is not positive, `.budgetTooSmall` for a budget below 1 or below what
    /// the padded tile alone needs.
    public func minimumScale(
        visibleTileBudget budget: Int, viewWidth: Double, viewHeight: Double, padding: GridPadding = .none
    ) throws(EngineError) -> Double {
        try GridProjection.requireFinite(("viewWidth", viewWidth), ("viewHeight", viewHeight))
        try GridProjection.requireFinite(padding)
        guard viewWidth > 0, viewHeight > 0 else { throw .invalidGrid(.viewNotPositive) }
        let extent = extent(padding)
        let reachX = extent.maxX - extent.minX + abs(i.x) + abs(j.x)
        let reachY = extent.maxY - extent.minY + abs(i.y) + abs(j.y)
        let room = Double(budget) * abs(area)
        // With u = 1 / scale: (viewWidth * u + reachX) * (viewHeight * u + reachY) = room, solved for the
        // positive root in the form that does not cancel.
        let constant = reachX * reachY - room
        guard budget >= 1, constant < 0 else { throw .invalidGrid(.budgetTooSmall(budget)) }
        let linear = viewWidth * reachY + viewHeight * reachX
        let quadratic = viewWidth * viewHeight
        let root = -2 * constant / (linear + (linear * linear - 4 * quadratic * constant).squareRoot())
        // A view so large that the scale is past a `Double`: no camera can be that close.
        let scale = 1 / root
        guard scale.isFinite else { throw .invalidGrid(.budgetTooSmall(budget)) }
        return scale
    }

    /// `value` as an `Int` of `range`: the nearest end for a value outside it, the lower end for NaN.
    static func clamped(_ value: Double, to range: ClosedRange<Int>) -> Int {
        if value >= Double(range.upperBound) { return range.upperBound }
        return value > Double(range.lowerBound) ? Int(value) : range.lowerBound
    }

    /// The first index of `range` at which `predicate` holds, for a predicate that is false and then true along
    /// it; one past the range when it holds nowhere.
    static func first(in range: ClosedRange<Int>, where predicate: (Int) -> Bool) -> Int {
        var low = range.lowerBound
        var high = range.upperBound + 1
        while low < high {
            let middle = low + (high - low) / 2
            if predicate(middle) {
                high = middle
            } else {
                low = middle + 1
            }
        }
        return low
    }
}
