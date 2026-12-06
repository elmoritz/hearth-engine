import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// The tile query with elevation (E-PICK-3, D17), held to a brute-force scan of what the frame draws: the draw
/// list's own draws, from the last to the first, the first whose rasterised quad holds the point.
@Suite struct PickTileTests {
    static let target = RenderTarget(width: 320, height: 240)

    static func plan(_ frame: FrameDescription, recording: Bool = false) throws(EngineError) -> FramePlan {
        try FramePlan(frame: frame, target: target, options: RenderOptions(), table: TextureTable.testing(), recording: recording)
    }

    enum Scan: Equatable {
        case tile(PickedTile?)
        /// The point lies within `margin` of an edge of a quad that decides it.
        case ambiguous
    }

    /// The brute force: every draw, last first; a draw of a tile drawable whose quad holds the point by more
    /// than `margin` answers with that tile, one that misses it by more than `margin` is passed over, and one
    /// within `margin` of its boundary makes the point ambiguous.
    static func scan(_ list: DrawList, _ x: Double, _ y: Double, margin: Double = 1e-3) -> Scan {
        let owners = list.mapIDs
        for index in list.draws.indices.reversed() {
            let drawable = list.drawables[Int(owners[index]) - 1]
            let corners = list.draws[index].corners.map { (x: Double($0.x), y: Double($0.y)) }
            guard let low = corners.map(\.x).min(), let high = corners.map(\.x).max(),
                x >= low - margin, x <= high + margin
            else { continue }
            // The four corners in perimeter order, around their centroid.
            let cx = corners.map(\.x).reduce(0, +) / 4, cy = corners.map(\.y).reduce(0, +) / 4
            let ring = corners.sorted { atan2($0.y - cy, $0.x - cx) < atan2($1.y - cy, $1.x - cx) }
            var least = Double.infinity
            for k in 0..<4 {
                let a = ring[k], b = ring[(k + 1) % 4]
                let length = hypot(b.x - a.x, b.y - a.y)
                guard length > 0 else { continue }
                least = min(least, ((b.x - a.x) * (y - a.y) - (b.y - a.y) * (x - a.x)) / length)
            }
            if abs(least) <= margin { return .ambiguous }
            guard least > 0 else { continue }
            let grid = drawable.grid ?? GridPoint(i: .nan, j: .nan)
            let at = LatticePoint(i: Int(grid.i), j: Int(grid.j))
            switch drawable.source {
            case .tile: return .tile(PickedTile(at: at, level: Int(grid.h), layer: nil))
            case .layerTile(let layer, _): return .tile(PickedTile(at: at, level: Int(grid.h), layer: layer))
            default: continue
            }
        }
        return .tile(nil)
    }

    /// A seeded terraced map of `side` by `side` from (0, 0): levels 0 to 4, cliff art on most raised tiles.
    static func map(side: Int, using rng: inout SplitMix64) -> [Tile] {
        (0..<(side * side)).map { n in
            let level = Int.random(in: 0...4, using: &rng)
            return Tile(
                at: LatticePoint(i: n % side, j: n / side), fill: .color(TilePlanTests.color(n)), level: level,
                cliff: Int.random(in: 0..<5, using: &rng) == 0 ? nil : .color(RGBA8(120, 80, 40)))
        }
    }

    /// The frames of the test: on every test projection, the map loose, and the map in two layers with a few
    /// loose tiles on top.
    static func frames(camera: Camera?, using rng: inout SplitMix64) throws -> [FrameDescription] {
        var frames = [FrameDescription]()
        for kind in CorpusProjection.allCases {
            let projection = try kind.grid(origin: WorldPoint(x: 150, y: kind == .orthogonal ? 30 : 60))
            let tiles = Self.map(side: 10, using: &rng)
            frames.append(FrameDescription(projection: projection, tiles: tiles, camera: camera))
            let front = try TileLayer(bounds: GridBounds(i: 0...9, j: 0...9)).edit(setting: tiles.filter { $0.at.j < 6 })
            let back = try TileLayer(bounds: GridBounds(i: 0...9, j: 0...9)).edit(setting: tiles.filter { $0.at.j >= 4 })
            let loose = Self.map(side: 3, using: &rng)
            frames.append(FrameDescription(projection: projection, tiles: loose, tileLayers: [front, back], camera: camera))
        }
        return frames
    }

    /// Asks `points` seeded points of each frame, in target pixels, and returns how many were decided.
    static func check(_ frames: [FrameDescription], points: Int, ppp: Double, using rng: inout SplitMix64) throws -> (decided: Int, tiles: Set<Int?>) {
        var decided = 0
        var layers = Set<Int?>()
        for (index, frame) in frames.enumerated() {
            let picking = try Self.plan(frame).picking
            let list = DrawList(plan: try Self.plan(frame, recording: true), frame: frame)
            for _ in 0..<points {
                let x = Double.random(in: 0...Double(target.width), using: &rng)
                let y = Double.random(in: 0...Double(target.height), using: &rng)
                guard case .tile(let expected) = Self.scan(list, x, y) else { continue }
                decided += 1
                if let expected { layers.insert(expected.layer) }
                #expect(picking.tile(at: ViewPoint(x: x / ppp, y: y / ppp)) == expected, "frame \(index) at (\(x), \(y))")
            }
        }
        return (decided, layers)
    }

    @Test func `E-PICK-3 the tile under 10k points equals a front-to-back scan of the draws`() throws {
        var rng = SplitMix64(seed: 263)
        let frames = try Self.frames(camera: nil, using: &rng)
        let (decided, layers) = try Self.check(frames, points: 10_000 / frames.count + 1, ppp: 1, using: &rng)
        // Nearly every point is decided, and the answers come from loose tiles and from both layers.
        #expect(decided > 9_900)
        #expect(layers == [nil, 0, 1])
        // An outline listed the other way round is the same tile: the query finds its inside by the outline's turn.
        var reversed = [FrameDescription]()
        for frame in frames {
            let projection = try #require(frame.projection)
            var turned = frame
            turned.projection = try GridProjection(
                i: projection.i, j: projection.j, k: projection.k, origin: projection.origin, outline: projection.outline.reversed())
            reversed.append(turned)
        }
        let (other, _) = try Self.check(reversed, points: 200, ppp: 1, using: &rng)
        #expect(other > 1_150)
    }

    @Test func `E-PICK-3 under a camera the tile query answers in view points`() throws {
        var rng = SplitMix64(seed: 2630)
        let camera = try Camera(scale: 0.73, translation: ViewPoint(x: 31.4, y: -12.6), pixelsPerPoint: 2)
        let frames = try Self.frames(camera: camera, using: &rng)
        let (decided, _) = try Self.check(frames, points: 10_000 / frames.count + 1, ppp: 2, using: &rng)
        #expect(decided > 9_900)
    }

    @Test func `E-PICK-3 a frame without tiles or a projection has no tile`() throws {
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 150, y: 60))
        #expect(try Self.plan(FrameDescription()).picking.tile(at: ViewPoint(x: 150, y: 70)) == nil)
        #expect(try Self.plan(FrameDescription(projection: projection)).picking.tile(at: ViewPoint(x: 150, y: 70)) == nil)
        let tiles = [Tile(at: LatticePoint(i: 0, j: 0), fill: .color(.green))]
        let picking = try Self.plan(FrameDescription(projection: projection, tiles: tiles)).picking
        #expect(picking.tile(at: ViewPoint(x: 150, y: 70)) == PickedTile(at: LatticePoint(i: 0, j: 0), level: 0, layer: nil))
        for bad in [Double.nan, .infinity, -.infinity] {
            #expect(picking.tile(at: ViewPoint(x: bad, y: 70)) == nil && picking.tile(at: ViewPoint(x: 150, y: bad)) == nil)
        }
        // Outside every tile.
        #expect(picking.tile(at: ViewPoint(x: 10, y: 200)) == nil)
    }

    @Test func `E-PICK-3 a raised tile without cliff art is hit on its top only`() throws {
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 150, y: 60))
        func frame(cliff: Bool) -> FrameDescription {
            let tiles = (0..<9).map { n in
                let at = LatticePoint(i: n % 3, j: n / 3)
                let raised = at == LatticePoint(i: 1, j: 1)
                return Tile(at: at, fill: .color(TilePlanTests.color(n)), level: raised ? 2 : 0, cliff: raised && cliff ? .color(.red) : nil)
            }
            return FrameDescription(projection: projection, tiles: tiles)
        }
        // Inside the cell of (1, 1), one level up: on its face, under its top.
        let world = projection.worldPoint(of: GridPoint(i: 1.9, j: 1.9, h: 1))
        let point = ViewPoint(x: world.x, y: world.y)
        let faced = try Self.plan(frame(cliff: true)).picking.tile(at: point)
        #expect(faced == PickedTile(at: LatticePoint(i: 1, j: 1), level: 2, layer: nil))
        let bare = frame(cliff: false)
        let topOnly = try Self.plan(bare).picking.tile(at: point)
        // Without faces the point shows what is drawn there: nothing, since under a face lies the tile's own cell.
        #expect(topOnly == nil)
        #expect(Self.scan(DrawList(plan: try Self.plan(bare, recording: true), frame: bare), world.x, world.y) == .tile(nil))
        // Its top still holds, at its own level.
        let top = projection.worldPoint(of: GridPoint(i: 1.5, j: 1.5, h: 2))
        #expect(try Self.plan(bare).picking.tile(at: ViewPoint(x: top.x, y: top.y)) == faced)
        // Level 0 is its top alone: the ground cell, with or without art for a cliff.
        let ground = projection.worldPoint(of: GridPoint(i: 0.5, j: 2.5, h: 0))
        #expect(try Self.plan(frame(cliff: true)).picking.tile(at: ViewPoint(x: ground.x, y: ground.y)) == PickedTile(at: LatticePoint(i: 0, j: 2), level: 0, layer: nil))
        // A layer's culled tiles are never answered; a loose tile at the same place is never culled.
        let far = [Tile(at: LatticePoint(i: 40, j: 40), fill: .color(.green))]
        let farPoint = projection.worldPoint(of: GridPoint(i: 40.5, j: 40.5, h: 0))
        let layered = FrameDescription(projection: projection, tileLayers: [try TileLayer(bounds: GridBounds(i: 0...63, j: 0...63)).edit(setting: far)])
        #expect(try Self.plan(layered).picking.tile(at: ViewPoint(x: farPoint.x, y: farPoint.y)) == nil)
        let loose = FrameDescription(projection: projection, tiles: far)
        #expect(try Self.plan(loose).picking.tile(at: ViewPoint(x: farPoint.x, y: farPoint.y)) == PickedTile(at: far[0].at, level: 0, layer: nil))
    }
}
