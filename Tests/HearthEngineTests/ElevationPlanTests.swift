import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-ELEV-1..3 on the frame plan, with no device: where a raised tile and its cliff are drawn, with which
/// vertices and in which order, and that a frame on the ground is planned as it always was.
@Suite struct ElevationPlanTests {
    typealias Instance = FramePlan.Instance

    /// A test projection at a zoom and an offset with its height vector, `lift` times the corpus's.
    static func projection(
        _ kind: CorpusProjection, zoom: Double = 1, origin: WorldPoint = .zero, lift: Double = 1
    ) throws(EngineError) -> GridProjection {
        try GridProjection(
            i: WorldVector(x: Double(kind.axisI.x) * zoom, y: Double(kind.axisI.y) * zoom),
            j: WorldVector(x: Double(kind.axisJ.x) * zoom, y: Double(kind.axisJ.y) * zoom),
            k: WorldVector(x: Double(kind.axisK.x) * zoom * lift, y: Double(kind.axisK.y) * zoom * lift), origin: origin)
    }

    /// One of the test projections at a random zoom and offset, or, every fourth time, any lattice with any `k`.
    static func anyProjection(_ index: Int, _ random: inout SplitMix64) throws -> GridProjection {
        if index % 4 == 3 {
            return try GridProjectionTests.lattice(&random)
        }
        return try projection(
            CorpusProjection.allCases[index % 3], zoom: Double.random(in: 0.5...3, using: &random),
            origin: WorldPoint(x: Double.random(in: -300...300, using: &random), y: Double.random(in: -300...300, using: &random)))
    }

    /// The four vertices of the tile at `at` and `level`, written out from the corpus's integer vectors.
    static func analytic(_ kind: CorpusProjection, origin: (x: Int, y: Int), at: LatticePoint, level: Int) -> [SIMD2<Float>] {
        GridProjection.parallelogram.map { offset in
            let i = at.i + offset.i, j = at.j + offset.j
            return SIMD2(
                Float(origin.x + i * kind.axisI.x + j * kind.axisJ.x + level * kind.axisK.x),
                Float(origin.y + i * kind.axisI.y + j * kind.axisJ.y + level * kind.axisK.y))
        }
    }

    static func raised(_ i: Int, _ j: Int, _ number: Int = 0, level: Int, cliff: Quad.Fill? = nil) -> Tile {
        Tile(at: LatticePoint(i: i, j: j), fill: .color(TilePlanTests.color(number)), level: level, cliff: cliff)
    }

    static func point(_ i: Int, _ j: Int) -> LatticePoint {
        LatticePoint(i: i, j: j)
    }

    /// `places` without the corner depths a raised frame's tiles carry (E-ELEV-4): where the draws land.
    static func positions(_ places: [FramePlan.Placement]) -> [FramePlan.Placement] {
        places.map { place in
            var plain = place
            plain.depth = nil
            return plain
        }
    }

    // MARK: E-ELEV-1

    @Test func `E-ELEV-1 the plan lifts a tile along k by its level and a sprite by its h`() throws {
        for kind in CorpusProjection.allCases {
            let grid = try kind.grid(origin: WorldPoint(x: 100, y: 50))
            for level in 0...3 {
                let tile = Self.raised(2, 3, level: level)
                let plan = try TilePlanTests.plan(FrameDescription(projection: grid, tiles: [tile]))
                #expect(TilePlanTests.around(plan.places[0]) == Self.analytic(kind, origin: (100, 50), at: tile.at, level: level), "\(kind) level \(level)")
                #expect(plan.draws.count == 1 && plan.places[0].boxed && plan.places[0].uv == SIMD4(0, 0, 1, 1))
            }
            // A sprite 8 by 8 standing on its foot at grid (2, 3, h): h in quarters of the height vector.
            for (h, quarters) in [(0.0, 0), (0.5, 2), (1.75, 7)] {
                let sprite = GridPlanTests.sprite(1, grid: GridPoint(i: 2, j: 3, h: h))
                let plan = try TilePlanTests.plan(FrameDescription(sprites: [sprite], projection: grid))
                let x = Float(100 + 2 * kind.axisI.x + 3 * kind.axisJ.x) - 4
                let y = Float(4 * (50 + 2 * kind.axisI.y + 3 * kind.axisJ.y) + quarters * kind.axisK.y) / 4 - 8
                #expect(plan.places[0].topLeft == SIMD2(x, y) && plan.places[0].bottomRight == SIMD2(x + 8, y + 8), "\(kind) h \(h)")
            }
        }
        // Known numbers: tile (2, 3) of the (48, 28) diamond from (100, 50) is the diamond below (76, 120); three
        // levels of 14 px up it is the diamond below (76, 78).
        let diamond = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 100, y: 50))
        let high = try TilePlanTests.plan(FrameDescription(projection: diamond, tiles: [Self.raised(2, 3, level: 3)]))
        #expect(TilePlanTests.around(high.places[0]) == [SIMD2(76, 78), SIMD2(100, 92), SIMD2(76, 106), SIMD2(52, 92)])
        #expect(FramePlan.corners(of: Self.point(2, 3), on: diamond, level: 3).box == PixelRect(x: 52, y: 78, width: 48, height: 28))
        let lifted = try TilePlanTests.plan(FrameDescription(sprites: [GridPlanTests.sprite(1, grid: GridPoint(i: 2, j: 3, h: 1.75))], projection: diamond))
        #expect(lifted.places[0].topLeft == SIMD2(72, 87.5) && lifted.places[0].bottomRight == SIMD2(80, 95.5))
        // Under a camera the lifted vertex is the world point through the camera: (10 + x * 1.5) * 2.
        let camera = try Camera(scale: 1.5, translation: ViewPoint(x: 10, y: 20), pixelsPerPoint: 2)
        let filmed = try TilePlanTests.plan(FrameDescription(projection: diamond, tiles: [Self.raised(2, 3, level: 2)], camera: camera))
        #expect(TilePlanTests.around(filmed.places[0]) == [SIMD2(248, 316), SIMD2(320, 358), SIMD2(248, 400), SIMD2(176, 358)])
    }

    @Test func `E-ELEV-1 a lifted tile's vertices are the lattice points at its level, shared bit for bit`() throws {
        var random = SplitMix64(seed: 0xE1E7_0001)
        var together = 0, apart = 0
        for index in 0..<1000 {
            let projection = try Self.anyProjection(index, &random)
            let width = Int.random(in: 1...4, using: &random), height = Int.random(in: 1...4, using: &random)
            let base = Self.point(Int.random(in: -4096...4096, using: &random), Int.random(in: -4096...4096, using: &random))
            // Every other map is one run of equal height.
            let run = index % 2 == 0 ? Int.random(in: 0...3, using: &random) : nil
            var tiles = [Tile]()
            for j in 0..<height {
                for i in 0..<width {
                    tiles.append(Self.raised(base.i + i, base.j + j, tiles.count, level: run ?? Int.random(in: 0...3, using: &random)))
                }
            }
            let plan = try TilePlanTests.plan(FrameDescription(projection: projection, tiles: tiles))
            // The plan draws the tiles in an order of its own; a draw names its tile by its colour.
            let numbers = TilePlanTests.numbers(plan)
            #expect(numbers.sorted() == Array(tiles.indices) && plan.places.count == tiles.count)
            guard numbers.sorted() == Array(tiles.indices) else { continue }
            var places = [FramePlan.Placement](repeating: plan.places[0], count: tiles.count)
            for (place, number) in zip(plan.places, numbers) {
                places[number] = place
            }
            for (tile, place) in zip(tiles, places) {
                // Each corner is the lattice point (i, j, level) through the one transform, narrowed once.
                let expected = projection.outline.map { offset in
                    TilePlanTests.narrowed(projection.worldPoint(of: GridPoint(i: Double(tile.at.i + offset.i), j: Double(tile.at.j + offset.j), h: Double(tile.level))))
                }
                #expect(TilePlanTests.around(place).map(TilePlanTests.bits) == expected.map(TilePlanTests.bits))
                // The lift is the level times k.
                let ground = projection.worldPoint(of: tile.at)
                let top = projection.worldPoint(of: GridPoint(i: Double(tile.at.i), j: Double(tile.at.j), h: Double(tile.level)))
                #expect(abs(top.x - ground.x - Double(tile.level) * projection.k.x) < 1e-6 && abs(top.y - ground.y - Double(tile.level) * projection.k.y) < 1e-6)
            }
            // What two neighbours of one level share has the same bits; at two levels they share nothing.
            for j in 0..<height {
                for i in 0..<(width - 1) {
                    let own = places[j * width + i], along = places[j * width + i + 1]
                    let same = TilePlanTests.bits(own.topRight) == TilePlanTests.bits(along.topLeft) && TilePlanTests.bits(own.bottomRight) == TilePlanTests.bits(along.bottomLeft)
                    if tiles[j * width + i].level == tiles[j * width + i + 1].level {
                        #expect(same)
                        together += 1
                    } else if !same {
                        apart += 1
                    }
                }
            }
        }
        #expect(together > 300 && apart > 200, "\(together) pairs of one level, \(apart) of two")
    }

    @Test func `E-ELEV-1 a level below the ground or above the maximum is refused`() throws {
        let diamond = try CorpusProjection.diamond48x28.grid()
        #expect(Tile.maximumLevel == 255)
        for level in [-1, 256, Int.min, Int.max, -255] {
            var tile = Self.raised(1, 1, level: level)
            let refused = EngineError.invalidTile(index: 1, .levelOutOfRange(level))
            #expect(TilePlanTests.failure(FrameDescription(projection: diamond, tiles: [TilePlanTests.tile(0, 0), tile])) == refused, "\(level)")
            #expect(throws: TileFault.levelOutOfRange(level)) { try tile.check() }
            // With a cliff it is refused as well, and what the plan reserves for it stays bounded.
            tile.cliff = .color(.blue)
            #expect(TilePlanTests.failure(FrameDescription(projection: diamond, tiles: [TilePlanTests.tile(0, 0), tile])) == refused, "\(level)")
            #expect(FramePlan.drawCount(of: tile, cliffEdges: 2) == (level < 0 ? 1 : 511), "\(level)")
        }
        // The ends of the range are drawn.
        for level in [0, 1, 254, 255] {
            let tile = Self.raised(1, 1, level: level, cliff: .color(.blue))
            #expect(TilePlanTests.failure(FrameDescription(projection: diamond, tiles: [TilePlanTests.tile(0, 0), tile])) == nil, "\(level)")
            #expect(throws: Never.self) { try tile.check() }
        }
        // A number that is not finite is named before the level, and a frame without a projection before either.
        var both = Self.raised(0, 0, level: -1)
        both.dim = .nan
        #expect(TilePlanTests.failure(FrameDescription(projection: diamond, tiles: [both])) == .invalidTile(index: 0, .valueNotFinite("dim")))
        #expect(TilePlanTests.failure(FrameDescription(tiles: [Self.raised(0, 0, level: 256)])) == .invalidTile(index: 0, .withoutProjection))
        #expect(EngineError.invalidTile(index: 1, .levelOutOfRange(256)).description == "tile 1: its level 256 is outside 0...255")
        #expect(EngineError.invalidTile(index: 0, .levelOutOfRange(-1)).description == "tile 0: its level -1 is outside 0...255")
        // What a tile is at most: its ground, what it blends, and a face per level step and facing edge.
        var dressed = Tile(
            at: Self.point(0, 0), fill: .color(.red), crossfade: Tile.Crossfade(to: .color(.blue), progress: 0.5), overlay: .color(.green), level: 3,
            cliff: .color(.blue))
        #expect(FramePlan.drawCount(of: dressed, cliffEdges: 2) == 9 && FramePlan.drawCount(of: dressed, cliffEdges: 1) == 6)
        #expect(FramePlan.drawCount(of: dressed, cliffEdges: 0) == 3 && dressed.cliffSteps == 3)
        dressed.cliff = nil
        #expect(FramePlan.drawCount(of: dressed, cliffEdges: 2) == 3 && dressed.cliffSteps == 0)
        dressed.overlay = nil
        #expect(FramePlan.drawCount(of: dressed, cliffEdges: 2) == 2 && FramePlan.drawCount(of: TilePlanTests.tile(0, 0), cliffEdges: 2) == 1)
        #expect(FramePlan.drawCount(of: Self.raised(0, 0, level: 255, cliff: .color(.red)), cliffEdges: 3) == 766)
        #expect(FramePlan.drawCount(of: Self.raised(0, 0, level: 0, cliff: .color(.red)), cliffEdges: 2) == 1)
    }

    @Test func `E-ELEV-1 a level that lifts a vertex past a Float is refused`() throws {
        let i = WorldVector(x: 24, y: 14), j = WorldVector(x: -24, y: 14)
        func frame(_ projection: GridProjection, level: Int, cliff: Quad.Fill? = nil) -> FrameDescription {
            FrameDescription(projection: projection, tiles: [TilePlanTests.tile(0, 0), Self.raised(1, 0, level: level, cliff: cliff)])
        }
        let refused = EngineError.invalidTile(index: 1, .positionNotFinite)
        // A finite k and a finite level whose product no Float holds, up the screen and across it.
        for k in [WorldVector(x: 0, y: -1e38), WorldVector(x: 1e38, y: 0)] {
            let steep = try GridProjection(i: i, j: j, k: k)
            #expect(TilePlanTests.failure(frame(steep, level: 3)) == nil && TilePlanTests.failure(frame(steep, level: 3, cliff: .color(.blue))) == nil)
            #expect(TilePlanTests.failure(frame(steep, level: 4)) == refused)
            #expect(TilePlanTests.failure(frame(steep, level: 4, cliff: .color(.blue))) == refused)
        }
        // Two finite levels further apart than the largest Float: the top is drawn, and the level step of a
        // cliff between them has no box to lay its art over.
        for (k, origin) in [(WorldVector(x: 0, y: -5e38), WorldPoint(x: 0, y: 2.6e38)), (WorldVector(x: -5e38, y: 0), WorldPoint(x: 2.6e38, y: 0))] {
            let far = try GridProjection(i: i, j: j, k: k, origin: origin)
            #expect(TilePlanTests.failure(frame(far, level: 1)) == nil)
            #expect(TilePlanTests.failure(frame(far, level: 1, cliff: .color(.blue))) == refused)
            // On the ground the cliff draws nothing, and nothing is asked of it.
            #expect(TilePlanTests.failure(frame(far, level: 0, cliff: .color(.blue))) == nil)
        }
        // A sprite's h keeps the refusals it had.
        let diamond = try CorpusProjection.diamond48x28.grid()
        for bad in [Double.nan, .infinity, -.infinity] {
            let sprite = GridPlanTests.sprite(0, grid: GridPoint(i: 0, j: 0, h: bad))
            #expect(GridPlanTests.failure(FrameDescription(sprites: [sprite], projection: diamond)) == .invalidSprite(index: 0, .valueNotFinite("grid.h")))
        }
        #expect(GridPlanTests.failure(FrameDescription(sprites: [GridPlanTests.sprite(0, grid: GridPoint(i: 0, j: 0, h: 1e38))], projection: diamond)) == .invalidSprite(index: 0, .rectNotFinite))
        #expect(GridPlanTests.failure(FrameDescription(sprites: [GridPlanTests.sprite(0, grid: GridPoint(i: 0, j: 0, h: 1e36))], projection: diamond)) == nil)
    }

    @Test func `E-ELEV-1 level 0, the maximum level, a flat projection and the far lattice`() throws {
        let diamond = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 100, y: 50))
        let flat = try TilePlanTests.plan(FrameDescription(projection: diamond, tiles: [TilePlanTests.tile(2, 3)]))
        // Level 0 is the tile it always was: the same value, the same corners bit for bit.
        #expect(Self.raised(2, 3, level: 0) == TilePlanTests.tile(2, 3) && TilePlanTests.tile(2, 3).level == 0 && TilePlanTests.tile(2, 3).cliff == nil)
        let ground = FramePlan.corners(of: Self.point(2, 3), on: diamond)
        // The flat vertex function, which takes no level, narrowed once: what a tile's corner was before it had one.
        let before = diamond.outline.map { TilePlanTests.narrowed(diamond.tileVertex(Self.point(2, 3), $0)) }
        #expect([ground.first, ground.second, ground.third, ground.fourth].map(TilePlanTests.bits) == before.map(TilePlanTests.bits))
        // And so at a fractional zoom and offset far out on the lattice, where a second step would round.
        let odd = try Self.projection(.diamond2to1, zoom: 1.3, origin: WorldPoint(x: 0.4, y: 0.7))
        let distant = FramePlan.corners(of: Self.point(4095, -4096), on: odd)
        #expect((0..<4).map { TilePlanTests.bits(distant.vertex($0)) } == odd.outline.map { TilePlanTests.bits(TilePlanTests.narrowed(odd.tileVertex(Self.point(4095, -4096), $0))) })
        #expect(TilePlanTests.around(flat.places[0]) == [SIMD2(76, 120), SIMD2(100, 134), SIMD2(76, 148), SIMD2(52, 134)])
        // The highest level there is: 255 steps of 14 px.
        let high = try TilePlanTests.plan(FrameDescription(projection: diamond, tiles: [Self.raised(2, 3, level: 255)]))
        #expect(TilePlanTests.around(high.places[0]) == [SIMD2(76, -3450), SIMD2(100, -3436), SIMD2(76, -3422), SIMD2(52, -3436)])
        // On a projection without a height vector a level moves nothing.
        let level = try TilePlanTests.projection(.diamond48x28, origin: WorldPoint(x: 100, y: 50))
        #expect(level.k == .zero)
        #expect(Self.positions(try TilePlanTests.plan(FrameDescription(projection: level, tiles: [Self.raised(2, 3, level: 3)])).places) == flat.places)
        // Far from the origin at a fractional zoom, two tiles of one level still share their vertices.
        let far = try Self.projection(.diamond2to1, zoom: 1.3, origin: WorldPoint(x: 0.4, y: 0.7))
        let pair = try TilePlanTests.plan(FrameDescription(projection: far, tiles: [Self.raised(4095, 4095, 0, level: 3), Self.raised(4096, 4095, 1, level: 3)]))
        #expect(TilePlanTests.numbers(pair) == [0, 1])
        #expect(TilePlanTests.bits(pair.places[0].topRight) == TilePlanTests.bits(pair.places[1].topLeft) && TilePlanTests.bits(pair.places[0].bottomRight) == TilePlanTests.bits(pair.places[1].bottomLeft))
        // The tile tests' control snaps a lifted tile as it snaps a flat one: the lifted anchor and each edge on its own.
        var broken = RenderOptions()
        broken.controls.sharedTileVertices = false
        let square = try Self.projection(.orthogonal, zoom: 0.5, origin: WorldPoint(x: 0.5, y: 0.25))
        let cell = FrameDescription(projection: square, tiles: [Self.raised(1, 2, level: 1)])
        #expect(TilePlanTests.around(try TilePlanTests.plan(cell).places[0]) == [SIMD2(16.5, 24.25), SIMD2(32.5, 24.25), SIMD2(32.5, 40.25), SIMD2(16.5, 40.25)])
        #expect(TilePlanTests.around(try TilePlanTests.plan(cell, options: broken).places[0]) == [SIMD2(17, 24), SIMD2(33, 24), SIMD2(33, 40), SIMD2(17, 40)])
        // The corners are counted around the outline: the fourth is followed by the first.
        #expect((0..<8).map(ground.vertex) == [ground.first, ground.second, ground.third, ground.fourth, ground.first, ground.second, ground.third, ground.fourth])
        #expect(ground.low == SIMD2(52, 120) && ground.high == SIMD2(100, 148) && FramePlan.Corners.zero.box == PixelRect(x: 0, y: 0, width: 0, height: 0))
        let above = FramePlan.corners(of: Self.point(2, 3), on: diamond, level: 1)
        #expect(above.box(with: ground) == PixelRect(x: 52, y: 106, width: 48, height: 42) && ground.box(with: above) == above.box(with: ground))
    }

    // MARK: E-ELEV-2

    /// The edges of `projection`'s outline that face the viewer, each as the two lattice vertices it joins.
    static func facing(_ projection: GridProjection) -> Set<Set<LatticePoint>> {
        Set(projection.cliffEdges.map { [projection.outline[$0], projection.outline[($0 + 1) % projection.outline.count]] })
    }

    @Test func `E-ELEV-2 the edges that face the viewer`() throws {
        let backRight: Set<LatticePoint> = [Self.point(0, 0), Self.point(1, 0)], frontRight: Set<LatticePoint> = [Self.point(1, 0), Self.point(1, 1)]
        let frontLeft: Set<LatticePoint> = [Self.point(1, 1), Self.point(0, 1)], backLeft: Set<LatticePoint> = [Self.point(0, 1), Self.point(0, 0)]
        for kind in CorpusProjection.allCases {
            // With the height vector straight up: the two lower edges of a diamond, the lower edge of a square.
            #expect(try kind.grid().cliffEdges == (kind == .orthogonal ? [2] : [1, 2]), "\(kind)")
            let front: Set<Set<LatticePoint>> = kind == .orthogonal ? [frontLeft] : [frontRight, frontLeft]
            let back: Set<Set<LatticePoint>> = kind == .orthogonal ? [backRight] : [backRight, backLeft]
            let i = WorldVector(x: Double(kind.axisI.x), y: Double(kind.axisI.y)), j = WorldVector(x: Double(kind.axisJ.x), y: Double(kind.axisJ.y))
            let k = WorldVector(x: Double(kind.axisK.x), y: Double(kind.axisK.y))
            // Whichever vertex the outline starts at and whichever way it goes around, at any zoom, mirrored or not.
            for outline in TilePlanTests.turned(GridProjection.parallelogram) {
                for zoom in [1, 0.37, 2.5, -1] {
                    let scaled = try GridProjection(
                        i: WorldVector(x: i.x * zoom, y: i.y * zoom), j: WorldVector(x: j.x * zoom, y: j.y * zoom),
                        k: WorldVector(x: k.x * zoom, y: k.y * zoom), origin: WorldPoint(x: 3.5, y: -7), outline: outline)
                    #expect(Self.facing(scaled) == front, "\(kind) \(outline) zoom \(zoom)")
                    #expect(scaled.cliffEdges.count == front.count)
                }
                // With the axes the other way round a diamond's lower edges are the same lattice edges, and a
                // square's lower edge is the one along the other axis.
                let swapped: Set<Set<LatticePoint>> = kind == .orthogonal ? [frontRight] : front
                #expect(Self.facing(try GridProjection(i: j, j: i, k: k, outline: outline)) == swapped, "\(kind) \(outline)")
                // A height vector down the screen shows the other sides, and none shows none.
                #expect(Self.facing(try GridProjection(i: i, j: j, k: WorldVector(x: -k.x, y: -k.y), outline: outline)) == back, "\(kind) \(outline)")
                #expect(try GridProjection(i: i, j: j, outline: outline).cliffEdges.isEmpty)
            }
        }
        let i = WorldVector(x: 24, y: 14), j = WorldVector(x: -24, y: 14), up = WorldVector(x: 0, y: -14)
        // A height vector along an edge: the sides under that edge and the one opposite have no area.
        #expect(try GridProjection(i: i, j: j, k: i).cliffEdges == [3] && (try GridProjection(i: i, j: j, k: j).cliffEdges) == [0])
        // Any convex outline, a triangle too; what is no polygon, or wider than Int, has no side.
        #expect(try GridProjection(i: i, j: j, k: up, outline: TilePlanTests.lattice([(0, 0), (2, 0), (3, 3), (0, 1)])).cliffEdges == [1, 2])
        #expect(try GridProjection(i: i, j: j, k: up, outline: TilePlanTests.lattice([(0, 0), (1, 0), (0, 1)])).cliffEdges == [1])
        #expect(try GridProjection(i: i, j: j, k: up, outline: TilePlanTests.lattice([(0, 0), (1, 0), (2, 0)])).cliffEdges.isEmpty)
        #expect(try GridProjection(i: i, j: j, k: up, outline: TilePlanTests.lattice([(Int.min, 0), (Int.max, 0), (Int.max, 1)])).cliffEdges.isEmpty)
    }

    @Test func `E-ELEV-2 an edge faces the viewer exactly when the lifted top moves inward across it`() throws {
        var random = SplitMix64(seed: 0xE1E7_0002)
        let shapes = [
            GridProjection.parallelogram, TilePlanTests.lattice([(0, 0), (2, 0), (3, 3), (0, 1)]), TilePlanTests.lattice([(-1, 0), (0, -1), (1, 0), (0, 1)]),
        ]
        var faced = 0, hidden = 0
        for index in 0..<1000 {
            let lattice = try GridProjectionTests.lattice(&random)
            let outline = TilePlanTests.turned(shapes[index % 3])[Int.random(in: 0..<8, using: &random)]
            let projection = try GridProjection(i: lattice.i, j: lattice.j, k: lattice.k, outline: outline)
            // The outline in the world, from its own lattice point.
            let world = outline.map { WorldPoint(x: Double($0.i) * projection.i.x + Double($0.j) * projection.j.x, y: Double($0.i) * projection.i.y + Double($0.j) * projection.j.y) }
            func cross(_ a: WorldPoint, _ b: WorldPoint, _ c: WorldPoint) -> Double {
                (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
            }
            let way = cross(world[0], world[1], world[2]) > 0 ? 1.0 : -1.0
            let edges = projection.cliffEdges
            for edge in 0..<4 {
                let from = world[edge], to = world[(edge + 1) % 4]
                // The middle of the edge, lifted by a hair: inside the outline when the top moved inward across it.
                let lifted = WorldPoint(x: (from.x + to.x) / 2 + projection.k.x * 1e-9, y: (from.y + to.y) / 2 + projection.k.y * 1e-9)
                let side = cross(from, to, lifted) * way
                let length = ((to.x - from.x) * (to.x - from.x) + (to.y - from.y) * (to.y - from.y)).squareRoot()
                // An edge that runs along k within rounding is neither.
                guard abs(side) > 1e-15 * length else { continue }
                let inside = (0..<4).allSatisfy { cross(world[$0], world[($0 + 1) % 4], lifted) * way > 0 }
                #expect(inside == (side > 0))
                #expect(edges.contains(edge) == inside, "case \(index) edge \(edge)")
                if inside { faced += 1 } else { hidden += 1 }
            }
            // The edges are named in the outline's order.
            #expect(edges == edges.sorted() && Set(edges).count == edges.count)
        }
        #expect(faced > 1500 && hidden > 1500, "\(faced) facing, \(hidden) not")
    }

    @Test func `E-ELEV-2 the plan draws each level step of each viewer-facing edge`() throws {
        let diamond = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 100, y: 50))
        let tile = Tile(at: Self.point(2, 3), fill: .color(TilePlanTests.color(1)), desaturate: 0.5, dim: 0.25, level: 2, cliff: .color(TilePlanTests.color(2)))
        let plan = try TilePlanTests.plan(FrameDescription(projection: diamond, tiles: [tile]))
        // The top, then for each level step from the top down the side under each facing edge.
        #expect(TilePlanTests.numbers(plan) == [1, 2, 2, 2, 2])
        // One batch, which writes depth: the frame has a raised tile (E-PASS-3).
        #expect(plan.batches == [FramePlan.Batch(draws: 0..<5, blend: .opaque, textures: [], writesDepth: true)])
        // Every face is opaque and shaded as its tile.
        let shading = FramePlan.Shading(multiplier: SIMD4(0.75, 0.75, 0.75, 1), flat: .zero, desaturate: 0.5, silhouette: false, glow: false)
        #expect(plan.draws.allSatisfy { $0.blend == .opaque && $0.shading == shading })
        // The top two levels up: the diamond below (76, 92).
        #expect(TilePlanTests.around(plan.places[0]) == [SIMD2(76, 92), SIMD2(100, 106), SIMD2(76, 120), SIMD2(52, 106)])
        // From level 2 to level 1: under the right lower edge, then under the left one.
        #expect(TilePlanTests.around(plan.places[1]) == [SIMD2(100, 106), SIMD2(76, 120), SIMD2(76, 134), SIMD2(100, 120)])
        #expect(TilePlanTests.around(plan.places[2]) == [SIMD2(76, 120), SIMD2(52, 106), SIMD2(52, 120), SIMD2(76, 134)])
        // From level 1 to the ground: the same two, one step down, ending on the tile's own ground outline.
        #expect(TilePlanTests.around(plan.places[3]) == [SIMD2(100, 120), SIMD2(76, 134), SIMD2(76, 148), SIMD2(100, 134)])
        #expect(TilePlanTests.around(plan.places[4]) == [SIMD2(76, 134), SIMD2(52, 120), SIMD2(52, 134), SIMD2(76, 148)])
        #expect(plan.places.allSatisfy(\.boxed) && plan.instances.allSatisfy { $0.flags == Instance.boxed | Instance.depth })
        // The art lies over a level step's box, 48 by 42: each face shows the half and the lower two thirds it covers.
        let third = Float(14) / Float(42)
        #expect(plan.places[0].uv == SIMD4(0, 0, 1, 1))
        #expect(plan.places[1].uv == SIMD4(0.5, third, 1, 1) && plan.places[2].uv == SIMD4(0, third, 0.5, 1))
        #expect(plan.places[3].uv == plan.places[1].uv && plan.places[4].uv == plan.places[2].uv)
        // A region as cliff art: its uv rectangle over the step's box, the face's part of it, sampled as any region.
        let art = Tile(at: Self.point(2, 3), fill: .color(.red), level: 1, cliff: .region("atlas", "a", .linear))
        let textured = try TilePlanTests.plan(FrameDescription(projection: diamond, tiles: [art]), table: TilePlanTests.atlas)
        let instances = textured.instances
        #expect(instances.count == 3 && textured.batches.count == 1 && textured.batches[0].textures.count == 1)
        #expect(instances[0].flags == Instance.boxed | Instance.depth && instances[1].flags == Instance.textured | Instance.linear | Instance.boxed | Instance.depth)
        #expect(instances[1].uv == SIMD4(0.375, third * 0.4375, 0.75, 0.4375) && instances[2].uv == SIMD4(0, third * 0.4375, 0.375, 0.4375))
        #expect(instances[1].clamp == SIMD4(0.5 / 64, 0.5 / 64, 47.5 / 64, 27.5 / 64) && instances[1].lod == 0 && instances[2].clamp == instances[1].clamp)
        // The level of detail is the step's box against the art: at half the size, level 1.
        let small = try Self.projection(.diamond48x28, zoom: 0.5, origin: WorldPoint(x: 100, y: 50))
        #expect(try TilePlanTests.plan(FrameDescription(projection: small, tiles: [art]), table: TilePlanTests.atlas).instances[1].lod == 1)
        // On a square grid one side faces the viewer: under the lower edge, the whole width of the step's box.
        let square = try CorpusProjection.orthogonal.grid(origin: WorldPoint(x: 10, y: 60))
        let block = try TilePlanTests.plan(FrameDescription(projection: square, tiles: [Self.raised(1, 0, 1, level: 1, cliff: .color(TilePlanTests.color(2)))]))
        #expect(TilePlanTests.numbers(block) == [1, 2])
        #expect(TilePlanTests.around(block.places[0]) == [SIMD2(42, 44), SIMD2(74, 44), SIMD2(74, 76), SIMD2(42, 76)])
        #expect(TilePlanTests.around(block.places[1]) == [SIMD2(74, 76), SIMD2(42, 76), SIMD2(42, 92), SIMD2(74, 92)])
        #expect(block.places[1].uv == SIMD4(0, Float(32) / Float(48), 1, 1))
    }

    @Test func `E-ELEV-2 raised tiles are drawn far to near and tiles on the ground in the order given`() throws {
        let diamond = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 100, y: 50))
        func tile(_ i: Int, _ j: Int, _ number: Int, level: Int) -> Tile {
            Tile(at: Self.point(i, j), fill: .color(TilePlanTests.color(number)), overlay: .color(TilePlanTests.color(number + 10)), level: level)
        }
        // Submitted nearest first. The farthest is drawn first; the two of one depth keep the order given.
        let given = [tile(1, 1, 4, level: 1), tile(0, 1, 3, level: 0), tile(1, 0, 2, level: 2), tile(0, 0, 1, level: 0)]
        #expect(FramePlan.tileOrder(of: given, on: diamond) == [3, 1, 2, 0])
        let plan = try TilePlanTests.plan(FrameDescription(projection: diamond, tiles: given))
        // What the tiles blend follows every ground, in the order the grounds were drawn in.
        #expect(TilePlanTests.numbers(plan) == [1, 3, 2, 4, 11, 13, 12, 14])
        #expect(plan.draws.map(\.blend) == [Quad.Blend](repeating: .opaque, count: 4) + [Quad.Blend](repeating: .premultipliedOver, count: 4))
        // Each overlay lies on its own tile's lifted top.
        #expect(plan.places[4] == plan.places[0] && plan.places[5] == plan.places[1] && plan.places[6] == plan.places[2] && plan.places[7] == plan.places[3])
        #expect(TilePlanTests.around(plan.places[6]) == [SIMD2(124, 36), SIMD2(148, 50), SIMD2(124, 64), SIMD2(100, 50)])
        // With the two of one depth the other way round, so are their draws.
        let swapped = [given[0], given[2], given[1], given[3]]
        #expect(FramePlan.tileOrder(of: swapped, on: diamond) == [3, 1, 2, 0])
        #expect(TilePlanTests.numbers(try TilePlanTests.plan(FrameDescription(projection: diamond, tiles: swapped))) == [1, 2, 3, 4, 11, 12, 13, 14])
        // One raised tile is enough to order all of them; with none the order given is kept and nothing is sorted.
        var one = given.map { tile -> Tile in
            var ground = tile
            ground.level = 0
            return ground
        }
        #expect(FramePlan.tileOrder(of: one, on: diamond) == nil)
        // Nor does it allocate: a flat loose frame pays nothing for the order (HE-25 put the layers' groups before it).
        let flatOrder = AllocationCounter.count { _ = FramePlan.tileOrder(of: one, on: diamond) }
        #expect(try #require(flatOrder, "this runtime has no allocation hook") == 0)
        #expect(TilePlanTests.numbers(try TilePlanTests.plan(FrameDescription(projection: diamond, tiles: one))) == [4, 3, 2, 1, 14, 13, 12, 11])
        one[0].level = 1
        #expect(FramePlan.tileOrder(of: one, on: diamond) == [3, 1, 2, 0])
        #expect(FramePlan.tileOrder(of: [], on: diamond) == nil && FramePlan.tileOrder(of: [given[1]], on: diamond) == nil)
        #expect(FramePlan.tileOrder(of: [given[0]], on: diamond) == [0])
        // On a square grid with the height vector straight up, far to near is row by row.
        let square = try CorpusProjection.orthogonal.grid()
        #expect(FramePlan.tileOrder(of: given, on: square) == [2, 3, 0, 1])
        // On a projection without a height vector nothing is behind anything: the order given.
        #expect(FramePlan.tileOrder(of: given, on: try TilePlanTests.projection(.diamond48x28)) == [0, 1, 2, 3])
        // A tile's top and its cliff are drawn together, before the next tile's.
        let cliffs = given.map { tile -> Tile in
            var sided = tile
            sided.cliff = .color(TilePlanTests.color(20))
            sided.overlay = nil
            return sided
        }
        #expect(TilePlanTests.numbers(try TilePlanTests.plan(FrameDescription(projection: diamond, tiles: cliffs))) == [1, 3, 2, 20, 20, 20, 20, 4, 20, 20])
        // An opaque quad still follows every ground and precedes what the tiles blend.
        let quad = Quad(x: 0, y: 0, width: 4, height: 4, color: TilePlanTests.color(30))
        #expect(TilePlanTests.numbers(try TilePlanTests.plan(FrameDescription(quads: [quad], projection: diamond, tiles: given))) == [1, 3, 2, 4, 30, 11, 13, 12, 14])
    }

    @Test func `E-ELEV-2 the order of raised tiles is by depth, stable and independent of how they were submitted`() throws {
        var random = SplitMix64(seed: 0xE1E7_0004)
        var ties = 0
        for index in 0..<1000 {
            let projection = try Self.anyProjection(index, &random)
            var points = Set<LatticePoint>()
            for _ in 0..<Int.random(in: 1...12, using: &random) {
                points.insert(Self.point(Int.random(in: -6...6, using: &random), Int.random(in: -6...6, using: &random)))
            }
            var tiles = points.sorted { ($0.j, $0.i) < ($1.j, $1.i) }.enumerated().map { Self.raised($1.i, $1.j, $0, level: Int.random(in: 0...3, using: &random)) }
            tiles[0].level = Int.random(in: 1...3, using: &random)
            tiles.shuffle(using: &random)
            func depth(_ tile: Tile) -> Double {
                projection.depth(of: GridPoint(i: Double(tile.at.i), j: Double(tile.at.j)))
            }
            let order = try #require(FramePlan.tileOrder(of: tiles, on: projection))
            #expect(order.sorted() == Array(tiles.indices))
            for (earlier, later) in zip(order, order.dropFirst()) {
                let (near, far) = (depth(tiles[later]), depth(tiles[earlier]))
                #expect(far < near || (far == near && earlier < later), "case \(index)")
                if far == near { ties += 1 }
            }
            // Submitted in another order the same tiles are drawn at the same depths, one after another.
            let again = tiles.shuffled(using: &random)
            let other = try #require(FramePlan.tileOrder(of: again, on: projection))
            #expect(other.map { depth(again[$0]) } == order.map { depth(tiles[$0]) })
            // The plan draws them so: each tile's colour names it.
            let named = order.map { index -> Int in
                if case .color(let color) = tiles[index].fill { Int(color.r) + Int(color.g) * 256 } else { -1 }
            }
            #expect(TilePlanTests.numbers(try TilePlanTests.plan(FrameDescription(projection: projection, tiles: tiles))) == named)
        }
        #expect(ties > 500, "\(ties) pairs of one depth")
    }

    @Test func `E-ELEV-2 every vertex of a terraced map is a lattice point at a level through the one transform`() throws {
        var random = SplitMix64(seed: 0xE1E7_0003)
        var faces = 0, filmed = 0
        for index in 0..<1000 {
            let projection = try Self.anyProjection(index, &random)
            var camera: Camera?
            if index % 5 == 4 {
                camera = try Camera(
                    scale: Double.random(in: 0.5...3, using: &random),
                    translation: ViewPoint(x: Double.random(in: -50...50, using: &random), y: Double.random(in: -50...50, using: &random)),
                    pixelsPerPoint: Double(index % 3 + 1))
                filmed += 1
            }
            let width = Int.random(in: 1...3, using: &random), height = Int.random(in: 1...3, using: &random)
            let base = Self.point(Int.random(in: -4096...4096, using: &random), Int.random(in: -4096...4096, using: &random))
            var tiles = [Tile]()
            for j in 0..<height {
                for i in 0..<width {
                    // A tile's top names it; its cliff names it too, a thousand further.
                    let number = tiles.count
                    tiles.append(Self.raised(base.i + i, base.j + j, number, level: Int.random(in: 0...3, using: &random), cliff: .color(TilePlanTests.color(1000 + number))))
                }
            }
            let plan = try TilePlanTests.plan(FrameDescription(projection: projection, tiles: tiles, camera: camera))
            let edges = projection.cliffEdges
            // The lattice point (i, j, level) of a tile's corner as the engine must draw it: one transform, one
            // camera, narrowed once. Every draw that has the point has these bits, so every shared edge is shared.
            func vertex(_ tile: Tile, _ corner: Int, _ level: Int) -> [UInt32] {
                let offset = projection.outline[corner % 4]
                let world = projection.worldPoint(of: GridPoint(i: Double(tile.at.i + offset.i), j: Double(tile.at.j + offset.j), h: Double(level)))
                guard let camera else { return TilePlanTests.bits(TilePlanTests.narrowed(world)) }
                let pixel = camera.pixel(of: world)
                return TilePlanTests.bits(SIMD2(Float(pixel.x), Float(pixel.y)))
            }
            let numbers = TilePlanTests.numbers(plan)
            var drawn = [Int: [FramePlan.Placement]]()
            for (place, number) in zip(plan.places, numbers) {
                drawn[number, default: []].append(place)
            }
            for (number, tile) in tiles.enumerated() {
                let top = drawn[number] ?? []
                let sides = drawn[1000 + number] ?? []
                #expect(top.count == 1 && sides.count == tile.level * edges.count, "case \(index) tile \(number)")
                guard top.count == 1, sides.count == tile.level * edges.count else { continue }
                #expect(TilePlanTests.around(top[0]).map(TilePlanTests.bits) == (0..<4).map { vertex(tile, $0, tile.level) })
                var at = 0
                for level in stride(from: tile.level - 1, through: 0, by: -1) {
                    for edge in edges {
                        let expected = [vertex(tile, edge, level + 1), vertex(tile, edge + 1, level + 1), vertex(tile, edge + 1, level), vertex(tile, edge, level)]
                        #expect(TilePlanTests.around(sides[at]).map(TilePlanTests.bits) == expected, "case \(index) tile \(number) level \(level) edge \(edge)")
                        at += 1
                        faces += 1
                    }
                }
            }
            // A tile's faces follow its own top and nothing else's.
            var current = -1
            for number in numbers {
                if number < 1000 {
                    current = number
                } else {
                    #expect(number - 1000 == current, "case \(index)")
                }
            }
            #expect(plan.draws.allSatisfy { $0.blend == .opaque } && plan.batches.count == 1)
        }
        #expect(faces > 2000 && filmed == 200, "\(faces) faces")
    }

    @Test func `E-ELEV-2 a cliff that is trimmed, missing or not resident`() throws {
        let diamond = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 100, y: 50))
        let atlas = TilePlanTests.atlas
        func frame(_ cliff: Quad.Fill, level: Int = 1) -> FrameDescription {
            FrameDescription(projection: diamond, tiles: [TilePlanTests.tile(0, 0), Tile(at: Self.point(2, 3), fill: .color(.red), level: level, cliff: cliff)])
        }
        // A trimmed region holds part of a canvas, and a cliff's art is its whole box: refused, the tile named.
        #expect(TilePlanTests.failure(frame(.region("atlas", "cut", .linear)), table: atlas) == .invalidTile(index: 1, .regionTrimmed))
        // On the ground no face is drawn, and what is not drawn is not refused.
        #expect(TilePlanTests.failure(frame(.region("atlas", "cut", .linear), level: 0), table: atlas) == nil)
        // An unknown texture or region throws unless the caller asked for the fallback, which lands on the faces.
        let fallback = RenderOptions(missingTexture: .fallback)
        let right = [SIMD2<Float>(100, 120), SIMD2(76, 134), SIMD2(76, 148), SIMD2(100, 134)]
        for (fill, error) in [(Quad.Fill.texture("nope"), EngineError.missingTexture("nope")), (.region("atlas", "nope", .linear), .missingRegion("atlas", "nope"))] {
            #expect(TilePlanTests.failure(frame(fill), table: atlas) == error)
            #expect(TilePlanTests.failure(frame(fill, level: 0), table: atlas) == nil)
            let drawn = try TilePlanTests.plan(frame(fill), options: fallback, table: atlas)
            #expect(drawn.draws.map(\.source) == [.color(TilePlanTests.color(0)), .color(.red), .color(RenderOptions.fallbackColor), .color(RenderOptions.fallbackColor)])
            #expect(drawn.draws.allSatisfy { $0.blend == .opaque } && TilePlanTests.around(drawn.places[2]) == right && drawn.places[2].boxed)
        }
        // A page that is known and not resident draws no face, or the placeholder on each.
        let nothing = try TilePlanTests.plan(frame(.texture("later")), table: atlas)
        #expect(nothing.draws.count == 2 && nothing.nonResident == ["later"])
        let held = try TilePlanTests.plan(frame(.texture("later")), options: RenderOptions(nonResident: .placeholder(.blue)), table: atlas)
        #expect(held.draws.map(\.source) == [.color(TilePlanTests.color(0)), .color(.red), .color(.blue), .color(.blue)])
        #expect(TilePlanTests.around(held.places[2]) == right && held.draws.allSatisfy { $0.blend == .opaque })
        // A cliff that draws nothing still names its page: on the ground, and on a projection no side of which
        // faces the viewer. One lookup, as for any fill that is not drawn.
        let idle = try TilePlanTests.plan(frame(.texture("page"), level: 0), table: atlas)
        #expect(idle.draws.count == 2 && idle.used.slots.map { atlas.ids[$0].name } == ["page"] && idle.stats == FramePlan.Stats(idLookups: 1, regionLookups: 0))
        let level = try TilePlanTests.projection(.diamond48x28)
        let sideless = try TilePlanTests.plan(FrameDescription(projection: level, tiles: [Tile(at: Self.point(2, 3), fill: .color(.red), level: 3, cliff: .texture("page"))]), table: atlas)
        #expect(sideless.draws.count == 1 && sideless.used.slots.map { atlas.ids[$0].name } == ["page"] && sideless.stats.idLookups == 1)
        // A face is a fill like any other: one lookup of the id and one of the region each.
        let two = try TilePlanTests.plan(frame(.region("atlas", "a", .nearest), level: 2), table: atlas)
        #expect(two.draws.count == 6 && two.stats == FramePlan.Stats(idLookups: 4, regionLookups: 4))
    }

    @Test func `E-ELEV-2 a cliff at level 0, one tile, the maximum level`() throws {
        for kind in CorpusProjection.allCases {
            let grid = try kind.grid()
            let sides = kind == .orthogonal ? 1 : 2
            for level in [0, 1, 2, 255] {
                let plan = try TilePlanTests.plan(FrameDescription(projection: grid, tiles: [Self.raised(0, 0, 1, level: level, cliff: .color(TilePlanTests.color(2)))]))
                #expect(TilePlanTests.numbers(plan) == [1] + [Int](repeating: 2, count: level * sides), "\(kind) level \(level)")
                #expect(plan.batches.count == 1 && plan.draws.capacity >= 1 + level * sides)
            }
            // Without art a raised tile is its top alone.
            #expect(try TilePlanTests.plan(FrameDescription(projection: grid, tiles: [Self.raised(0, 0, 1, level: 3)])).draws.count == 1)
        }
        // The part of a uv rectangle a box takes of the box the rectangle lies over.
        let uv = SIMD4<Float>(0.25, 0.5, 0.75, 1)
        let slab = PixelRect(x: 10, y: 20, width: 40, height: 10)
        #expect(FramePlan.part(of: uv, over: slab, low: SIMD2(10, 20), high: SIMD2(50, 30)) == uv)
        #expect(FramePlan.part(of: uv, over: slab, low: SIMD2(20, 25), high: SIMD2(30, 30)) == SIMD4(0.375, 0.75, 0.5, 1))
        #expect(FramePlan.part(of: uv, over: slab, low: SIMD2(10, 20), high: SIMD2(10, 20)) == SIMD4(0.25, 0.5, 0.25, 0.5))
        // A box without extent on an axis shows the start of the rectangle there, and no number that is not finite.
        #expect(FramePlan.part(of: uv, over: PixelRect(x: 10, y: 20, width: 0, height: 10), low: SIMD2(10, 25), high: SIMD2(10, 30)) == SIMD4(0.25, 0.75, 0.25, 1))
        #expect(FramePlan.part(of: uv, over: PixelRect(x: 10, y: 20, width: 40, height: 0), low: SIMD2(20, 20), high: SIMD2(30, 20)) == SIMD4(0.375, 0.5, 0.5, 0.5))
        // A raised tile whose vertices all narrow to one point plans without one.
        let far = try Self.projection(.orthogonal, zoom: 1e-30, origin: WorldPoint(x: 1e20, y: 1e20))
        let flat = try TilePlanTests.plan(
            FrameDescription(projection: far, tiles: [Tile(at: Self.point(0, 0), fill: .color(.red), level: 2, cliff: .region("atlas", "a", .linear))]),
            table: TilePlanTests.atlas)
        #expect(flat.instances.count == 3)
        #expect(flat.instances.allSatisfy { [$0.uv.x, $0.uv.y, $0.uv.z, $0.uv.w, $0.lod, $0.clamp.x, $0.clamp.w].allSatisfy(\.isFinite) })
        #expect(flat.instances[1].uv == SIMD4(0, 0, 0, 0))
    }

    @Test func `E-RPT-3 a raised tile's faces are layers of its drawable`() async throws {
        let library = try await ReportFixtures.library()
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 30, y: 40))
        let frame = FrameDescription(
            clearColor: ReportFixtures.clear, projection: projection,
            tiles: [
                // Submitted nearest first: two levels up on a cliff, with everything a tile blends.
                Tile(
                    at: Self.point(1, 0), fill: .color(.white), crossfade: Tile.Crossfade(to: .color(.black), progress: 0.25),
                    overlay: .color(RGBA8(0, 0, 64, 64)), level: 2, cliff: .color(.red)),
                Tile(at: Self.point(0, 0), fill: .color(.blue)),
                // A cliff on the ground has no face.
                Tile(at: Self.point(0, 1), fill: .color(.green), cliff: .color(.red)),
            ])
        let list = try DrawList(frame: frame, target: ReportFixtures.target, textures: library)
        // The drawables stay in the order given; a tile stands at its lattice point, at the height of its level.
        #expect(list.drawables.map(\.source) == [.tile(0), .tile(1), .tile(2)])
        #expect(list.drawables.map(\.grid) == [GridPoint(i: 1, j: 0, h: 2), GridPoint(i: 0, j: 0), GridPoint(i: 0, j: 1)])
        // The ground, the faces of the cliff from the top down, then what the tile blends.
        #expect(list.drawables.map(\.layers.count) == [7, 1, 1])
        let layers = list.drawables[0].layers
        #expect(layers.map(\.fill) == [.color(.white), .color(.red), .color(.red), .color(.red), .color(.red), .color(.black), .color(RGBA8(0, 0, 64, 64))])
        #expect(layers.map(\.intensity) == [1, 1, 1, 1, 1, 0.25, 1] && layers.allSatisfy { $0.kind == .surface && $0.pose == .rest })
        // The draws are far to near: the tile behind, the raised one with its cliff, the third at its depth after it.
        #expect(layers.map(\.outcome) == [1, 2, 3, 4, 5, 7, 8].map { DrawList.Outcome.drawn(draw: $0, substitute: nil) })
        #expect(list.drawables[1].layers.map(\.outcome) == [.drawn(draw: 0, substitute: nil)] && list.drawables[2].layers.map(\.outcome) == [.drawn(draw: 6, substitute: nil)])
        #expect(list.batches.map(\.draws) == [0..<7, 7..<9] && list.draws.count == 9)
        // A face belongs to its tile in the id map.
        #expect(list.mapIDs == [2, 1, 1, 1, 1, 1, 3, 1, 1])
        // The first face is the side under the right lower edge, from level 2 to level 1.
        #expect(list.draws[2].corners == [DrawList.Point(x: 78, y: 40), DrawList.Point(x: 54, y: 54), DrawList.Point(x: 78, y: 54), DrawList.Point(x: 54, y: 68)])
        // As a report it has no field of its own: version 2, the level in the grid point's h.
        let report = try ReportFixtures.report(frame, library)
        #expect(report.intended.drawables.map(\.id) == ["tile:0", "tile:1", "tile:2"] && report.intended.drawables[0].grid == GridPoint(i: 1, j: 0, h: 2))
        #expect(report.intended.drawables[0].layers.count == 7 && report.intended.drawables[0].layers.map { $0.draw?.index } == [1, 2, 3, 4, 5, 7, 8])
        let bytes = try report.encoded()
        try ReportSchema.validate(bytes)
        #expect(try FrameReport(data: bytes) == report && (try FrameReport(data: bytes).encoded()) == bytes)
        guard case .object(let root) = try SceneJSON.parse([UInt8](bytes)), case .object(let intended)? = root["intended"],
            case .array(let entries)? = intended["drawables"], case .object(let tile) = entries[0]
        else {
            Issue.record("not a report of three drawables")
            return
        }
        #expect(root["version"] == .int(FrameReport.version) && tile["grid"] == .object(["h": .int(2), "i": .int(1), "j": .int(0)]))
    }

    // MARK: E-ELEV-3

    @Test func `E-ELEV-3 a flat frame is planned as it always was`() throws {
        var random = SplitMix64(seed: 0xE1E7_0005)
        var drawn = 0
        for index in 0..<1000 {
            let kind = CorpusProjection.allCases[index % 3]
            let zoom = Double.random(in: 0.5...3, using: &random)
            let origin = WorldPoint(x: Double.random(in: -300...300, using: &random), y: Double.random(in: -300...300, using: &random))
            // The same lattice without a height vector, with the corpus's, with one the other way and one askew.
            let level = try TilePlanTests.projection(kind, zoom: zoom, origin: origin)
            let others = [
                try Self.projection(kind, zoom: zoom, origin: origin), try Self.projection(kind, zoom: zoom, origin: origin, lift: -2.5),
                try GridProjection(i: level.i, j: level.j, k: WorldVector(x: Double.random(in: -40...40, using: &random), y: Double.random(in: -40...40, using: &random)), origin: origin),
            ]
            var tiles = [Tile]()
            for number in 0..<Int.random(in: 0...6, using: &random) {
                var tile = TilePlanTests.tile(Int.random(in: -20...20, using: &random), Int.random(in: -20...20, using: &random), number)
                if random.next() % 3 == 0 { tile.overlay = .color(.blue) }
                if random.next() % 3 == 0 { tile.crossfade = Tile.Crossfade(to: .color(.green), progress: 0.5) }
                tiles.append(tile)
            }
            let quads = (0..<Int.random(in: 0...2, using: &random)).map { _ in
                Quad(x: Float.random(in: -8...64, using: &random), y: Float.random(in: -8...64, using: &random), width: 9, height: 7, color: .white)
            }
            // Sprites in world points and on the grid at h = 0, without a key: nothing of them reads k.
            let sprites = (0..<Int.random(in: 0...3, using: &random)).map { number -> Sprite in
                var sprite = GridPlanTests.randomSprite(&random, number)
                if number % 2 == 0 {
                    sprite.grid = GridPoint(i: Double(Int.random(in: -64...64, using: &random)) / 4, j: Double(Int.random(in: -64...64, using: &random)) / 4)
                }
                return sprite
            }
            func plan(_ projection: GridProjection, _ tiles: [Tile]) throws -> FramePlan {
                try TilePlanTests.plan(FrameDescription(quads: quads, sprites: sprites, projection: projection, tiles: tiles))
            }
            let base = try plan(level, tiles)
            for other in others {
                let same = try plan(other, tiles)
                #expect(same.draws == base.draws && same.places == base.places && same.batches == base.batches, "case \(index)")
            }
            // Cliff art on a tile on the ground draws nothing and moves nothing.
            let dressed = tiles.map { tile -> Tile in
                var sided = tile
                sided.cliff = .color(.magenta)
                return sided
            }
            let cliffed = try plan(others[0], dressed)
            #expect(cliffed.draws == base.draws && cliffed.places == base.places && cliffed.batches == base.batches, "case \(index)")
            // The grounds are the first draws, in the order given, whatever their depths.
            #expect(Array(TilePlanTests.numbers(base).prefix(tiles.count)) == Array(tiles.indices))
            #expect(FramePlan.tileOrder(of: dressed, on: others[0]) == nil)
            drawn += base.draws.count
        }
        #expect(drawn > 5000)
        // The numbers E-TILE-1 pins, on a projection that has a height vector.
        let diamond = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 100, y: 50))
        let known = try TilePlanTests.plan(FrameDescription(projection: diamond, tiles: [TilePlanTests.tile(2, 3)]))
        #expect(TilePlanTests.around(known.places[0]) == [SIMD2(76, 120), SIMD2(100, 134), SIMD2(76, 148), SIMD2(52, 134)])
        #expect(FramePlan.corners(of: Self.point(2, 3), on: diamond).box == PixelRect(x: 52, y: 120, width: 48, height: 28))
        #expect(known.draws.count == 1 && known.draws[0].shading == .identity && known.places[0].uv == SIMD4(0, 0, 1, 1))
    }

    @Test func `E-ELEV-3 planning a flat map costs the allocations it cost`() throws {
        // The same 500 tiles with everything a flat tile can have: on a projection without a height vector, on
        // one with it, and with cliff art on every tile. None of them is raised, so nothing of the elevation
        // path is asked: no edges, no order, no face.
        func frame(_ projection: GridProjection, cliff: Quad.Fill?) -> FrameDescription {
            let tiles = (0..<500).map { number in
                Tile(
                    at: Self.point(number % 23, number / 23), fill: .color(.red), crossfade: Tile.Crossfade(to: .color(.blue), progress: 0.5),
                    overlay: number % 2 == 0 ? .color(.green) : nil, desaturate: 0.5, dim: 0.25, cliff: cliff)
            }
            return FrameDescription(projection: projection, tiles: tiles)
        }
        func allocations(_ frame: FrameDescription) throws -> Int {
            _ = try TilePlanTests.plan(frame)
            let measured = try AllocationCounter.count { _ = try TilePlanTests.plan(frame) }
            return try #require(measured, "this runtime has no allocation hook")
        }
        let level = try TilePlanTests.projection(.diamond48x28, zoom: 1.3, origin: WorldPoint(x: 100.5, y: 50.25))
        let lifted = try Self.projection(.diamond48x28, zoom: 1.3, origin: WorldPoint(x: 100.5, y: 50.25))
        let plain = try allocations(frame(level, cliff: nil))
        #expect(try allocations(frame(lifted, cliff: nil)) == plain)
        #expect(try allocations(frame(lifted, cliff: .color(.magenta))) == plain)
        #expect(try allocations(frame(level, cliff: .color(.magenta))) == plain)
        // Raised, the same map is ordered and its cliffs are walked: that costs, and what it costs is the next test's.
        func terraced(_ count: Int) -> FrameDescription {
            let tiles = (0..<count).map { number in
                Tile(at: Self.point(number % 23, number / 23), fill: .color(.red), overlay: .color(.green), level: number % 4, cliff: .color(.magenta))
            }
            return FrameDescription(projection: lifted, tiles: tiles)
        }
        #expect(try allocations(terraced(500)) > plain)
        #expect(try TilePlanTests.plan(terraced(500)).draws.count == 500 * 2 + 2 * (125 * 0 + 125 * 1 + 125 * 2 + 125 * 3))
    }

    @Test func `E-ELEV-2 Perf planning a terraced map allocates per frame and never per tile`() throws {
        let lifted = try Self.projection(.diamond48x28, zoom: 1.3, origin: WorldPoint(x: 100.5, y: 50.25))
        // Every draw a raised tile can have: its top, the faces of a cliff up to three levels, a crossfade
        // target and an overlay, dimmed. Rows of 37, so that many tiles share a depth and the order has ties.
        func frame(_ count: Int) -> FrameDescription {
            let tiles = (0..<count).map { number in
                Tile(
                    at: Self.point(number % 37, number / 37), fill: .color(.red), crossfade: Tile.Crossfade(to: .color(.blue), progress: 0.5),
                    overlay: number % 2 == 0 ? .color(.green) : nil, desaturate: 0.5, dim: 0.25, level: number % 4, cliff: .color(.magenta))
            }
            return FrameDescription(projection: lifted, tiles: tiles)
        }
        let (few, many) = (frame(Self.fewTerraced), frame(Self.manyTerraced))
        _ = try TilePlanTests.plan(few)
        func allocations(_ frame: FrameDescription) throws -> Int {
            let measured = try AllocationCounter.count { _ = try TilePlanTests.plan(frame) }
            return try #require(measured, "this runtime has no allocation hook")
        }
        let small = try allocations(few)
        let large = try allocations(many)
        // The order, the edges and the faces are reserved from the description: not one allocation more for
        // the tiles between the two maps, their faces included.
        #expect(large == small, "\(large) for \(Self.manyTerraced) tiles, \(small) for \(Self.fewTerraced)")
        // Both maps are ordered and both have faces: 250 tiles at each level, two facing edges.
        #expect(FramePlan.tileOrder(of: few.tiles, on: lifted) != nil)
        // The large map's order is far to near with ties by index, the whole thousand of it.
        let order = try #require(FramePlan.tileOrder(of: many.tiles, on: lifted))
        func depth(_ index: Int) -> Double {
            lifted.depth(of: GridPoint(i: Double(many.tiles[index].at.i), j: Double(many.tiles[index].at.j)))
        }
        #expect(order.sorted() == Array(0..<Self.manyTerraced))
        #expect(zip(order, order.dropFirst()).allSatisfy { depth($0) < depth($1) || (depth($0) == depth($1) && $0 < $1) })
        #expect(zip(order, order.dropFirst()).filter { depth($0) == depth($1) }.count > 500 && order != Array(0..<Self.manyTerraced))
        #expect(try TilePlanTests.plan(many).draws.count == 1000 + 1000 + 500 + 2 * 250 * (0 + 1 + 2 + 3))
        #expect(try TilePlanTests.plan(few).draws.count > Self.fewTerraced * 3)
        print("PERF plan.allocations_per_1000_terraced_tiles \(large - small) allocations count")
    }

    /// The two terraced maps the allocation probe compares.
    static let fewTerraced = 8
    static let manyTerraced = 1000

    @Test func `E-ELEV-2 of two faulty tiles in a raised frame the one drawn first is named`() throws {
        let diamond = try CorpusProjection.diamond48x28.grid()
        var near = Self.raised(2, 2, level: 0), far = Self.raised(0, 0, level: 0)
        near.dim = .nan
        far.desaturate = .infinity
        let nearFault = EngineError.invalidTile(index: 0, .valueNotFinite("dim"))
        let farFault = EngineError.invalidTile(index: 1, .valueNotFinite("desaturate"))
        // On the ground the tiles are checked in the order given: the lower index is named.
        #expect(TilePlanTests.failure(FrameDescription(projection: diamond, tiles: [near, far, Self.raised(1, 1, level: 0)])) == nearFault)
        // With one tile raised they are checked as they are drawn, far to near: the farthest faulty one is named.
        #expect(TilePlanTests.failure(FrameDescription(projection: diamond, tiles: [near, far, Self.raised(1, 1, level: 1)])) == farFault)
        // The raised tile itself can be one of the two, and the level is a fault like any other.
        near.level = 256
        #expect(TilePlanTests.failure(FrameDescription(projection: diamond, tiles: [near, far])) == farFault)
        far.desaturate = 0
        #expect(TilePlanTests.failure(FrameDescription(projection: diamond, tiles: [near, far])) == .invalidTile(index: 0, .valueNotFinite("dim")))
        near.dim = 0
        #expect(TilePlanTests.failure(FrameDescription(projection: diamond, tiles: [near, far])) == .invalidTile(index: 0, .levelOutOfRange(256)))
        // Two faulty tiles of one depth: the order given decides, as it decides their draws.
        var left = Self.raised(0, 1, level: 1), right = Self.raised(1, 0, level: -1)
        left.dim = .nan
        #expect(TilePlanTests.failure(FrameDescription(projection: diamond, tiles: [left, right])) == .invalidTile(index: 0, .valueNotFinite("dim")))
        #expect(TilePlanTests.failure(FrameDescription(projection: diamond, tiles: [right, left])) == .invalidTile(index: 0, .levelOutOfRange(-1)))
        // A fill is resolved as its tile is drawn, so a farther tile's missing texture is named before a nearer tile's fault.
        let missing = Tile(at: Self.point(0, 0), fill: .texture("nope"))
        #expect(TilePlanTests.failure(FrameDescription(projection: diamond, tiles: [Self.raised(2, 2, level: 256), missing])) == .missingTexture("nope"))
        #expect(TilePlanTests.failure(FrameDescription(projection: diamond, tiles: [missing, Self.raised(-2, -2, level: 256)])) == .invalidTile(index: 1, .levelOutOfRange(256)))
    }

    @Test func `E-ELEV-3 a flat frame still refuses what it refused`() throws {
        let diamond = try CorpusProjection.diamond48x28.grid()
        let tiles = [TilePlanTests.tile(0, 0), TilePlanTests.tile(1, 0)]
        #expect(TilePlanTests.failure(FrameDescription(tiles: tiles)) == .invalidTile(index: 0, .withoutProjection))
        #expect(TilePlanTests.failure(FrameDescription(projection: diamond, tiles: tiles)) == nil)
        let i = WorldVector(x: 24, y: 14), j = WorldVector(x: -24, y: 14), k = WorldVector(x: 0, y: -14)
        let hexagon = try GridProjection(i: i, j: j, k: k, outline: (0..<6).map { Self.point($0 % 2, $0 / 2) })
        #expect(TilePlanTests.failure(FrameDescription(projection: hexagon, tiles: tiles)) == .invalidTile(index: 0, .outlineNotQuadrilateral(vertices: 6)))
        let bow = try GridProjection(i: i, j: j, k: k, outline: TilePlanTests.lattice([(0, 0), (1, 0), (0, 1), (1, 1)]))
        #expect(TilePlanTests.failure(FrameDescription(projection: bow, tiles: tiles)) == .invalidTile(index: 0, .outlineNotConvex))
        // The tile that is past a Float is the one named, in the order given.
        let wide = try GridProjection(i: WorldVector(x: 3e38, y: 0), j: WorldVector(x: 0, y: 3e38), k: k)
        #expect(TilePlanTests.failure(FrameDescription(projection: wide, tiles: [TilePlanTests.tile(0, 0)])) == nil)
        #expect(TilePlanTests.failure(FrameDescription(projection: wide, tiles: [TilePlanTests.tile(0, 0), TilePlanTests.tile(-1, -1), TilePlanTests.tile(1, 0)])) == .invalidTile(index: 2, .positionNotFinite))
        var bad = TilePlanTests.tile(0, 0)
        bad.desaturate = .infinity
        #expect(TilePlanTests.failure(FrameDescription(projection: diamond, tiles: [tiles[0], tiles[1], bad])) == .invalidTile(index: 2, .valueNotFinite("desaturate")))
        // A cliff on the ground is not looked at: a region that would be refused on a face is not.
        let cut = Tile(at: Self.point(0, 0), fill: .color(.red), cliff: .region("atlas", "cut", .linear))
        #expect(TilePlanTests.failure(FrameDescription(projection: diamond, tiles: [cut]), table: TilePlanTests.atlas) == nil)
    }

    @Test func `E-ELEV-3 no tile, a frame of quads only, a sprite at a height of minus zero`() throws {
        let diamond = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 100, y: 50))
        // No tile: nothing of the tile path, with a height vector or without.
        #expect(try TilePlanTests.plan(FrameDescription(projection: diamond, tiles: [])).draws.isEmpty)
        let quad = Quad(x: 1, y: 2, width: 3, height: 4, color: .red)
        let plain = try TilePlanTests.plan(FrameDescription(quads: [quad]))
        let attached = try TilePlanTests.plan(FrameDescription(quads: [quad], projection: diamond))
        #expect(plain.draws == attached.draws && plain.places == attached.places && plain.batches == attached.batches)
        // A sprite at h = 0, at -0 and without an h is one sprite.
        let rect = PixelRect(x: 3.25, y: 7.5, width: 9, height: 11)
        let places = try [GridPoint(i: 1, j: 2), GridPoint(i: 1, j: 2, h: 0), GridPoint(i: 1, j: 2, h: -0.0)].map { point in
            try TilePlanTests.plan(FrameDescription(sprites: [GridPlanTests.sprite(0, rect: rect, grid: point)], projection: diamond)).places
        }
        #expect(places[0] == places[1] && places[1] == places[2] && places[0][0].topLeft == SIMD2(79.25, 99.5))
        // And the smallest h there is moves it by less than a Float tells.
        let hair = try TilePlanTests.plan(FrameDescription(sprites: [GridPlanTests.sprite(0, rect: rect, grid: GridPoint(i: 1, j: 2, h: .leastNonzeroMagnitude))], projection: diamond)).places
        #expect(hair == places[0])
    }
}
