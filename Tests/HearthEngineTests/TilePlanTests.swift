import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-TILE-1..5 on the frame plan, with no device: where a tile is drawn, with which vertices, in which order,
/// and what each of its layers carries.
@Suite struct TilePlanTests {
    static let target = RenderTarget(width: 256, height: 192)
    typealias Instance = FramePlan.Instance

    /// A test projection at a zoom and an offset: the axes times the zoom, the origin where the map starts.
    /// Without a camera type this is what a camera is (Architecture, `GridProjection`).
    static func projection(_ kind: CorpusProjection, zoom: Double = 1, origin: WorldPoint = .zero) throws(EngineError) -> GridProjection {
        try GridProjection(
            i: WorldVector(x: Double(kind.axisI.x) * zoom, y: Double(kind.axisI.y) * zoom),
            j: WorldVector(x: Double(kind.axisJ.x) * zoom, y: Double(kind.axisJ.y) * zoom), origin: origin)
    }

    static func plan(_ frame: FrameDescription, options: RenderOptions = RenderOptions(), table: TextureTable = .empty) throws(EngineError) -> FramePlan {
        try FramePlan(frame: frame, target: target, options: options, table: table)
    }

    static func failure(_ frame: FrameDescription, options: RenderOptions = RenderOptions(), table: TextureTable = .empty) -> EngineError? {
        do throws(EngineError) {
            _ = try plan(frame, options: options, table: table)
            return nil
        } catch {
            return error
        }
    }

    /// A colour that names `number`.
    static func color(_ number: Int) -> RGBA8 {
        RGBA8(UInt8(number % 256), UInt8(number / 256), 7)
    }

    static func tile(_ i: Int, _ j: Int, _ number: Int = 0) -> Tile {
        Tile(at: LatticePoint(i: i, j: j), fill: .color(color(number)))
    }

    /// The numbers of the colours the plan draws, in draw order.
    static func numbers(_ plan: FramePlan) -> [Int] {
        plan.draws.compactMap { draw in
            if case .color(let color) = draw.source { Int(color.r) + Int(color.g) * 256 } else { nil }
        }
    }

    static func narrowed(_ point: WorldPoint) -> SIMD2<Float> {
        SIMD2(Float(point.x), Float(point.y))
    }

    static func bits(_ point: SIMD2<Float>) -> [UInt32] {
        [point.x.bitPattern, point.y.bitPattern]
    }

    /// The four corners of a place, around the outline.
    static func around(_ place: FramePlan.Placement) -> [SIMD2<Float>] {
        [place.topLeft, place.topRight, place.bottomRight, place.bottomLeft]
    }

    // MARK: E-TILE-1

    @Test func `E-TILE-1 the plan draws each tile as its outline with shared vertices`() throws {
        var random = SplitMix64(seed: 0x711E_0001)
        var disagreed = 0
        for index in 0..<1000 {
            // The three test projections at any zoom and offset, and every fourth case any parallelogram at all.
            let kind = CorpusProjection.allCases[index % 3]
            let projection =
                index % 4 == 3
                ? try GridProjectionTests.lattice(&random)
                : try Self.projection(
                    kind, zoom: Double.random(in: 0.5...3, using: &random),
                    origin: WorldPoint(x: Double.random(in: -300...300, using: &random), y: Double.random(in: -300...300, using: &random)))
            let width = Int.random(in: 1...4, using: &random), height = Int.random(in: 1...4, using: &random)
            let base = LatticePoint(i: Int.random(in: -4096...4096, using: &random), j: Int.random(in: -4096...4096, using: &random))
            var tiles = [Tile]()
            for j in 0..<height {
                for i in 0..<width {
                    tiles.append(Self.tile(base.i + i, base.j + j, tiles.count))
                }
            }
            let frame = FrameDescription(projection: projection, tiles: tiles)
            let plan = try Self.plan(frame)
            #expect(plan.draws.count == tiles.count && plan.places.count == tiles.count)
            #expect(plan.batches == [FramePlan.Batch(draws: 0..<tiles.count, blend: .opaque, textures: [])])
            #expect(Self.numbers(plan) == Array(0..<tiles.count))
            for (place, tile) in zip(plan.places, tiles) {
                // The corners are the outline's vertices, in its order, narrowed once.
                #expect(Self.around(place) == projection.tileOutline(tile.at).map(Self.narrowed))
                #expect(place.boxed && place.uv == SIMD4(0, 0, 1, 1))
            }
            #expect(plan.draws.allSatisfy { $0.blend == .opaque && $0.shading == .identity })
            // What two neighbours share has the same bits.
            func place(_ i: Int, _ j: Int) -> FramePlan.Placement? {
                i < width && j < height ? plan.places[j * width + i] : nil
            }
            for j in 0..<height {
                for i in 0..<width {
                    let own = plan.places[j * width + i]
                    if let along = place(i + 1, j) {
                        #expect(Self.bits(own.topRight) == Self.bits(along.topLeft) && Self.bits(own.bottomRight) == Self.bits(along.bottomLeft))
                    }
                    if let across = place(i, j + 1) {
                        #expect(Self.bits(own.bottomLeft) == Self.bits(across.topLeft) && Self.bits(own.bottomRight) == Self.bits(across.topRight))
                    }
                    if let diagonal = place(i + 1, j + 1) {
                        #expect(Self.bits(own.bottomRight) == Self.bits(diagonal.topLeft))
                    }
                }
            }
            // The control's vertices are each tile's own: where two tiles meet they need not agree.
            var broken = RenderOptions()
            broken.controls.sharedTileVertices = false
            let snapped = try Self.plan(frame, options: broken)
            for j in 0..<height {
                for i in 0..<(width - 1) where snapped.places[j * width + i].topRight != snapped.places[j * width + i + 1].topLeft {
                    disagreed += 1
                }
            }
            #expect(snapped.places.allSatisfy { place in Self.around(place).allSatisfy { $0.x == $0.x.rounded() && $0.y == $0.y.rounded() } })
        }
        #expect(disagreed > 100)
        // Known numbers: tile (2, 3) of the (48, 28) diamond from (100, 50) is the diamond below (76, 120).
        let diamond = try Self.projection(.diamond48x28, origin: WorldPoint(x: 100, y: 50))
        let known = try Self.plan(FrameDescription(projection: diamond, tiles: [Self.tile(2, 3)]))
        #expect(Self.around(known.places[0]) == [SIMD2(76, 120), SIMD2(100, 134), SIMD2(76, 148), SIMD2(52, 134)])
        #expect(FramePlan.corners(of: LatticePoint(i: 2, j: 3), on: diamond).box == PixelRect(x: 52, y: 120, width: 48, height: 28))
        let square = try Self.projection(.orthogonal, zoom: 0.5, origin: WorldPoint(x: 0.5, y: 0.25))
        let cell = try Self.plan(FrameDescription(projection: square, tiles: [Self.tile(1, 2)]))
        #expect(Self.around(cell.places[0]) == [SIMD2(16.5, 32.25), SIMD2(32.5, 32.25), SIMD2(32.5, 48.25), SIMD2(16.5, 48.25)])
        #expect(FramePlan.corners(of: LatticePoint(i: 1, j: 2), on: square).box == PixelRect(x: 16.5, y: 32.25, width: 16, height: 16))
        // The control at whole pixels and zoom 1 is the product: there is nothing to snap.
        var broken = RenderOptions()
        broken.controls.sharedTileVertices = false
        #expect(try Self.plan(FrameDescription(projection: diamond, tiles: [Self.tile(2, 3)]), options: broken).places == known.places)
        // And off them it rounds the anchor and each edge on its own: (16.5, 32.25) to (17, 32) with edges of 16.
        let snapped = try Self.plan(FrameDescription(projection: square, tiles: [Self.tile(1, 2)]), options: broken)
        #expect(Self.around(snapped.places[0]) == [SIMD2(17, 32), SIMD2(33, 32), SIMD2(33, 48), SIMD2(17, 48)])
    }

    @Test func `E-TILE-1 tiles without a projection or on an outline that is no quadrilateral are refused`() throws {
        let tiles = [Self.tile(0, 0), Self.tile(1, 0)]
        #expect(Self.failure(FrameDescription(tiles: tiles)) == .invalidTile(index: 0, .withoutProjection))
        #expect(Self.failure(FrameDescription(projection: try Self.projection(.diamond48x28), tiles: tiles)) == nil)
        let i = WorldVector(x: 24, y: 14), j = WorldVector(x: -24, y: 14)
        for count in [3, 5, 6] {
            let outline = (0..<count).map { LatticePoint(i: $0 % 2, j: $0 / 2) }
            let projection = try GridProjection(i: i, j: j, outline: outline)
            #expect(Self.failure(FrameDescription(projection: projection, tiles: tiles)) == .invalidTile(index: 0, .outlineNotQuadrilateral(vertices: count)), "\(count)")
            // A projection of another outline is refused for its tiles only.
            #expect(Self.failure(FrameDescription(quads: [Quad(x: 0, y: 0, width: 1, height: 1, color: .red)], projection: projection)) == nil)
        }
        // Any convex four vertices are drawn, in their order around the perimeter.
        let kite = [LatticePoint(i: 0, j: 0), LatticePoint(i: 2, j: 0), LatticePoint(i: 3, j: 3), LatticePoint(i: 0, j: 1)]
        let odd = try GridProjection(i: i, j: j, outline: kite)
        let drawn = try Self.plan(FrameDescription(projection: odd, tiles: [Self.tile(1, 1)]))
        #expect(Self.around(drawn.places[0]) == odd.tileOutline(LatticePoint(i: 1, j: 1)).map(Self.narrowed))
        // Finite numbers that project past the largest Float: each vertex of a convex outline, and each coordinate
        // on its own, in both directions.
        let huge = WorldVector(x: 3e38, y: 0), tall = WorldVector(x: 0, y: 3e38)
        let fars = [
            (0, LatticePoint(i: -2, j: 0)), (0, LatticePoint(i: 0, j: -2)), (1, LatticePoint(i: 2, j: 0)), (1, LatticePoint(i: 1, j: -2)),
            (2, LatticePoint(i: 2, j: 1)), (2, LatticePoint(i: 1, j: 2)), (3, LatticePoint(i: -2, j: 1)), (3, LatticePoint(i: 0, j: 2)),
        ]
        for (vertex, far) in fars {
            var outline = GridProjection.parallelogram
            outline[vertex] = far
            let projection = try GridProjection(i: huge, j: tall, outline: outline)
            #expect(projection.outlineTurnsOneWay, "vertex \(vertex) at \(far)")
            let frame = FrameDescription(projection: projection, tiles: [Self.tile(0, 0), Self.tile(0, 0), Self.tile(0, 0)])
            #expect(Self.failure(frame) == .invalidTile(index: 0, .positionNotFinite), "vertex \(vertex) at \(far)")
            // The same outline on a lattice of ordinary size is drawn.
            #expect(Self.failure(FrameDescription(projection: try GridProjection(i: i, j: j, outline: outline), tiles: tiles)) == nil)
        }
        // Just inside it is drawn, and the tile that is past it is the one named.
        let wide = try GridProjection(i: huge, j: tall)
        #expect(Self.failure(FrameDescription(projection: wide, tiles: [Self.tile(0, 0)])) == nil)
        #expect(Self.failure(FrameDescription(projection: wide, tiles: [Self.tile(0, 0), Self.tile(-1, -1), Self.tile(1, 0)])) == .invalidTile(index: 2, .positionNotFinite))
        // Four finite vertices further apart than the largest Float: the box the fills lie over has no finite
        // width, or no finite height, and a vertex's uv would be divided by it.
        let across = [LatticePoint(i: -1, j: 0), LatticePoint(i: 1, j: 0), LatticePoint(i: 1, j: 1), LatticePoint(i: -1, j: 1)]
        let down = [LatticePoint(i: 0, j: -1), LatticePoint(i: 1, j: -1), LatticePoint(i: 1, j: 1), LatticePoint(i: 0, j: 1)]
        for (outline, width, height) in [(across, Float.infinity, Float(3e38)), (down, Float(3e38), .infinity)] {
            let projection = try GridProjection(i: huge, j: tall, outline: outline)
            let corners = FramePlan.corners(of: LatticePoint(i: 0, j: 0), on: projection)
            #expect([corners.first, corners.second, corners.third, corners.fourth].allSatisfy { $0.x.isFinite && $0.y.isFinite })
            #expect(corners.box.width == width && corners.box.height == height && !corners.isFinite)
            #expect(Self.failure(FrameDescription(projection: projection, tiles: [Self.tile(0, 0), Self.tile(0, 0)])) == .invalidTile(index: 0, .positionNotFinite))
            // Half as large the box is finite, and the tile is drawn.
            let half = try GridProjection(i: WorldVector(x: 1.5e38, y: 0), j: WorldVector(x: 0, y: 1.5e38), outline: outline)
            #expect(FramePlan.corners(of: LatticePoint(i: 0, j: 0), on: half).isFinite)
            #expect(Self.failure(FrameDescription(projection: half, tiles: [Self.tile(0, 0)])) == nil)
        }
        #expect(EngineError.invalidTile(index: 3, .withoutProjection).description == "tile 3: the frame has no projection")
        #expect(EngineError.invalidTile(index: 0, .outlineNotQuadrilateral(vertices: 6)).description == "tile 0: a tile outline of 6 vertices is not drawn; a tile has four")
        #expect(EngineError.invalidTile(index: 1, .positionNotFinite).description == "tile 1: a vertex is at a position that is not finite")
        #expect(EngineError.invalidTile(index: 2, .valueNotFinite("dim")).description == "tile 2: its dim is not finite")
        #expect(EngineError.invalidTile(index: 4, .regionTrimmed).description == "tile 4: a tile's fill cannot be a trimmed region")
    }

    static func lattice(_ points: [(Int, Int)]) -> [LatticePoint] {
        points.map { LatticePoint(i: $0.0, j: $0.1) }
    }

    /// `outline` started at each of its vertices, in its own direction and the other.
    static func turned(_ outline: [LatticePoint]) -> [[LatticePoint]] {
        outline.indices.flatMap { start in
            let rotated = Array(outline[start...] + outline[..<start])
            return [rotated, Array(rotated.reversed())]
        }
    }

    @Test func `E-TILE-1 an outline with a reflex vertex, a crossing order or a straight turn is refused`() throws {
        let i = WorldVector(x: 24, y: 14), j = WorldVector(x: -24, y: 14)
        let tiles = [Self.tile(0, 0), Self.tile(1, 0)]
        func failure(_ outline: [LatticePoint]) throws -> EngineError? {
            Self.failure(FrameDescription(projection: try GridProjection(i: i, j: j, outline: outline), tiles: tiles))
        }
        let refused = EngineError.invalidTile(index: 0, .outlineNotConvex)
        // A dart: the reflex vertex at each of the four positions, around either way.
        let dart = Self.lattice([(0, 0), (4, 0), (1, 1), (0, 4)])
        #expect(Self.turned(dart).count == 8 && Set(Self.turned(dart).map { $0.firstIndex(of: LatticePoint(i: 1, j: 1)) }).count == 4)
        for outline in Self.turned(dart) {
            #expect(try failure(outline) == refused, "\(outline)")
        }
        // The unit cell's vertices in crossing order: a bow tie, from every vertex.
        let bow = Self.lattice([(0, 0), (1, 0), (0, 1), (1, 1)])
        #expect(try failure(bow) == refused)
        for outline in Self.turned(bow) + Self.turned(Self.lattice([(0, 0), (3, 2), (4, 0), (-1, 2)])) {
            #expect(try failure(outline) == refused, "\(outline)")
        }
        // A turn that is none: three vertices on one line, at each position; a vertex twice; all on one line; one point.
        let flats = [
            [(0, 0), (1, 0), (2, 0), (0, 1)], [(0, 0), (1, 0), (1, 0), (0, 1)], [(0, 0), (1, 1), (2, 2), (3, 3)], [(0, 0), (2, 0), (1, 0), (3, 0)],
            [(5, 5), (5, 5), (5, 5), (5, 5)], [(0, 0), (2, 0), (0, 0), (0, 2)],
        ]
        for flat in flats {
            for outline in Self.turned(Self.lattice(flat)) {
                #expect(try failure(outline) == refused, "\(outline)")
            }
        }
        // Convex in perimeter order is drawn from any vertex and around either way, on the plan's corners.
        let convex = [
            GridProjection.parallelogram, Self.lattice([(0, 0), (2, 0), (3, 3), (0, 1)]), Self.lattice([(-1, 0), (0, -1), (1, 0), (0, 1)]),
            Self.lattice([(0, 0), (1000, 1), (1001, 3), (1, 2)]),
        ]
        for shape in convex {
            for outline in Self.turned(shape) {
                let projection = try GridProjection(i: i, j: j, outline: outline)
                let plan = try Self.plan(FrameDescription(projection: projection, tiles: tiles))
                #expect(Self.around(plan.places[1]) == projection.tileOutline(LatticePoint(i: 1, j: 0)).map(Self.narrowed), "\(outline)")
            }
        }
        // It is the outline that is refused, for its tiles only, and before any tile is read.
        var bad = Self.tile(0, 0)
        bad.dim = .nan
        let crossing = try GridProjection(i: i, j: j, outline: bow)
        #expect(Self.failure(FrameDescription(projection: crossing, tiles: [bad])) == refused)
        #expect(Self.failure(FrameDescription(quads: [Quad(x: 0, y: 0, width: 1, height: 1, color: .red)], projection: crossing)) == nil)
        #expect(Self.failure(FrameDescription(projection: crossing, tiles: [])) == nil)
        #expect(EngineError.invalidTile(index: 0, .outlineNotConvex).description == "tile 0: a tile outline that is not a convex quadrilateral in the order of its perimeter is not drawn")
    }

    @Test func `E-TILE-1 the turn of an outline is exact for edges of any length`() throws {
        func turn(_ u: (Int, Int), _ v: (Int, Int), from a: (Int, Int) = (0, 0)) -> Int? {
            GridProjection.turn(
                LatticePoint(i: a.0, j: a.1), LatticePoint(i: a.0 + u.0, j: a.1 + u.1), LatticePoint(i: a.0 + u.0 + v.0, j: a.1 + u.1 + v.1))
        }
        // Known turns: from i toward j is 1, the other way -1, straight on and straight back 0, wherever the path starts.
        #expect(turn((-1, 2), (-1, 1)) == 1 && turn((-1, 2), (-1, 3)) == -1 && turn((-1, 2), (1, 1)) == -1)
        #expect(turn((1, 0), (0, 1)) == 1 && turn((0, 1), (1, 0)) == -1 && turn((1, 0), (1, 0)) == 0 && turn((1, 0), (-1, 0)) == 0)
        #expect(turn((3, 1), (-1, 2), from: (-7, 9)) == 1 && turn((-1, 2), (3, 1), from: (-7, 9)) == -1 && turn((0, 0), (5, 5)) == 0)
        #expect(turn((2, 3), (4, 6)) == 0 && turn((2, 3), (4, 7)) == 1 && turn((2, 3), (4, 5)) == -1)
        // Products past Int: 2^66 against 2^66 - 2^33 differ in the high word, 2^64 + 2^32 against 2^64 in the low.
        let p32 = 1 << 32, p33 = 1 << 33
        #expect(turn((p33, p33), (p33 - 1, p33)) == 1 && turn((p33, p33), (p33, p33 - 1)) == -1)
        #expect(turn((p32, p32), (p32, p32 + 1)) == 1 && turn((p32, p32), (p32 + 1, p32)) == -1)
        #expect(turn((p33, p33), (p33, p33)) == 0 && turn((-p33, p33), (p33, p33)) == -1 && turn((p33, -p33), (p33, p33)) == 1)
        // A product that wrapped would be 0 here, and the turn lost.
        #expect(p33 &* p33 == 0)
        // An edge longer than Int has no turn: each of the four differences on its own.
        let low = Int.min, high = Int.max
        #expect(GridProjection.turn(LatticePoint(i: low, j: 0), LatticePoint(i: high, j: 0), LatticePoint(i: high, j: 1)) == nil)
        #expect(GridProjection.turn(LatticePoint(i: 0, j: high), LatticePoint(i: 0, j: low), LatticePoint(i: 1, j: low)) == nil)
        #expect(GridProjection.turn(LatticePoint(i: 0, j: 0), LatticePoint(i: low, j: 1), LatticePoint(i: high, j: 1)) == nil)
        #expect(GridProjection.turn(LatticePoint(i: 0, j: 0), LatticePoint(i: 1, j: -2), LatticePoint(i: 1, j: high)) == nil)
        // The longest edge there is has one.
        #expect(GridProjection.turn(LatticePoint(i: low, j: 0), LatticePoint(i: -1, j: 0), LatticePoint(i: -1, j: high)) == 1)
        #expect(GridProjection.turn(LatticePoint(i: 0, j: 0), LatticePoint(i: high, j: 0), LatticePoint(i: high, j: low)) == -1)
        // On the plan: a large convex outline is drawn, and one whose edges wrap is refused.
        let i = WorldVector(x: 24, y: 14), j = WorldVector(x: -24, y: 14)
        let p40 = 1 << 40
        let large = try GridProjection(i: i, j: j, outline: Self.lattice([(0, 0), (p40, 0), (p40, p40), (0, p40)]))
        #expect(large.outlineTurnsOneWay && Self.failure(FrameDescription(projection: large, tiles: [Self.tile(0, 0)])) == nil)
        let dented = try GridProjection(i: i, j: j, outline: Self.lattice([(0, 0), (p40, 0), (1, 1), (0, p40)]))
        #expect(!dented.outlineTurnsOneWay && Self.failure(FrameDescription(projection: dented, tiles: [Self.tile(0, 0)])) == .invalidTile(index: 0, .outlineNotConvex))
        let wrapping = try GridProjection(i: i, j: j, outline: Self.lattice([(low, 0), (high, 0), (high, 1), (low, 1)]))
        #expect(Self.failure(FrameDescription(projection: wrapping, tiles: [Self.tile(0, 0)])) == .invalidTile(index: 0, .outlineNotConvex))
        // A triangle and a hexagon have turns too; what refuses them for tiles is their count.
        #expect(try GridProjection(i: i, j: j, outline: Self.lattice([(0, 0), (1, 0), (0, 1)])).outlineTurnsOneWay)
        #expect(try !GridProjection(i: i, j: j, outline: Self.lattice([(0, 0), (1, 0), (2, 0)])).outlineTurnsOneWay)
    }

    @Test func `E-TILE-1 no tile, one tile, the far lattice and a frame without tiles`() throws {
        let diamond = try Self.projection(.diamond48x28, origin: WorldPoint(x: 100, y: 50))
        // No tile: nothing is drawn, with a projection and without.
        let empty = try Self.plan(FrameDescription(projection: diamond, tiles: []))
        #expect(empty.draws.isEmpty && empty.batches.isEmpty && empty.places.isEmpty)
        #expect(try Self.plan(FrameDescription(tiles: [])).draws.isEmpty)
        // One tile is one draw in one batch.
        let one = try Self.plan(FrameDescription(projection: diamond, tiles: [Self.tile(0, 0, 5)]))
        #expect(Self.numbers(one) == [5] && one.batches.count == 1)
        // Two tiles on one lattice point are two draws, in the order given: the later overwrites.
        let twice = try Self.plan(FrameDescription(projection: diamond, tiles: [Self.tile(1, 1, 1), Self.tile(1, 1, 2)]))
        #expect(Self.numbers(twice) == [1, 2] && twice.places[0] == twice.places[1])
        // The ends of Int wrap and never trap; the vertices are still the outline's.
        for at in [LatticePoint(i: .max, j: .max), LatticePoint(i: .min, j: .min), LatticePoint(i: .max, j: .min), LatticePoint(i: 0, j: .max)] {
            let far = try Self.plan(FrameDescription(projection: diamond, tiles: [Tile(at: at, fill: .color(.red))]))
            #expect(Self.around(far.places[0]) == diamond.tileOutline(at).map(Self.narrowed), "\(at)")
        }
        // A frame without tiles is planned as it always was, with a projection attached or not, and no draw of it is boxed.
        var random = SplitMix64(seed: 0x711E_0002)
        for _ in 0..<200 {
            let quads = (0..<Int.random(in: 0...3, using: &random)).map { number in
                Quad(x: Float.random(in: -8...64, using: &random), y: Float.random(in: -8...64, using: &random), width: 9, height: 7, color: Self.color(number))
            }
            let sprites = (0..<Int.random(in: 0...3, using: &random)).map { GridPlanTests.randomSprite(&random, $0) }
            let flat = try Self.plan(FrameDescription(quads: quads, sprites: sprites))
            let attached = try Self.plan(FrameDescription(quads: quads, sprites: sprites, projection: diamond, tiles: []))
            #expect(flat.draws == attached.draws && flat.places == attached.places && flat.batches == attached.batches)
            #expect(flat.places.allSatisfy { !$0.boxed } && flat.instances.allSatisfy { $0.flags & Instance.boxed == 0 })
        }
    }

    // MARK: E-TILE-2

    @Test func `E-TILE-2 a zoom that is not finite or zero is refused before any tile`() throws {
        for kind in CorpusProjection.allCases {
            #expect(throws: EngineError.invalidGrid(.axesParallel)) { try Self.projection(kind, zoom: 0) }
            for bad in [Double.nan, .infinity, -.infinity] {
                #expect(throws: EngineError.invalidGrid(.valueNotFinite("i.x"))) { try Self.projection(kind, zoom: bad) }
                #expect(throws: EngineError.invalidGrid(.valueNotFinite("origin.x"))) { try Self.projection(kind, origin: WorldPoint(x: bad, y: 0)) }
                #expect(throws: EngineError.invalidGrid(.valueNotFinite("origin.y"))) { try Self.projection(kind, origin: WorldPoint(x: 0, y: bad)) }
            }
            // The smallest and the largest zoom of the sweep, and a mirrored one, are projections.
            for zoom in [0.5, 2.996, -1, 1.0 / 64] {
                let projection = try Self.projection(kind, zoom: zoom, origin: WorldPoint(x: 0.9, y: 0.1))
                let plan = try Self.plan(FrameDescription(projection: projection, tiles: [Self.tile(31, 31)]))
                #expect(Self.around(plan.places[0]) == projection.tileOutline(LatticePoint(i: 31, j: 31)).map(Self.narrowed))
            }
        }
    }

    // MARK: E-TILE-3

    static let atlas = TextureTable.testing(
        resident: ["atlas": (64, 64), "page": (48, 28)],
        regions: [
            "atlas": [
                TextureRegion(name: "a", x: 0, y: 0, width: 48, height: 28), TextureRegion(name: "dot", x: 63, y: 63, width: 1, height: 1),
                TextureRegion(name: "cut", x: 8, y: 32, width: 16, height: 8, trim: TextureTrim(sourceWidth: 48, sourceHeight: 28, offsetX: 16, offsetY: 8)),
            ]
        ], nonResident: ["later"], levels: 3)

    @Test func `E-TILE-3 a tile's texture is laid over its outline's box and clamped to its region`() throws {
        let diamond = try Self.projection(.diamond48x28, origin: WorldPoint(x: 100, y: 50))
        let frame = FrameDescription(
            quads: [Quad(x: 0, y: 0, width: 48, height: 28, texture: "atlas", region: "a")], projection: diamond,
            tiles: [
                Tile(at: LatticePoint(i: 0, j: 0), fill: .region("atlas", "a", .linear)),
                Tile(at: LatticePoint(i: 1, j: 0), fill: .texture("page")),
                Tile(at: LatticePoint(i: 0, j: 1), fill: .color(.red)),
                Tile(at: LatticePoint(i: 1, j: 1), fill: .region("atlas", "a", .nearest)),
            ])
        let plan = try Self.plan(frame, table: Self.atlas)
        let instances = plan.instances
        #expect(instances.count == 5 && plan.batches.count == 1)
        // The corners are the diamond's; the uv rectangle is the region's, over the diamond's box.
        #expect(instances[0].topLeft == SIMD2(100, 50) && instances[0].topRight == SIMD2(124, 64))
        #expect(instances[0].bottomRight == SIMD2(100, 78) && instances[0].bottomLeft == SIMD2(76, 64))
        #expect(instances[0].uv == SIMD4(0, 0, 0.75, 0.4375))
        #expect(instances[0].clamp == SIMD4(0.5 / 64, 0.5 / 64, 47.5 / 64, 27.5 / 64) && instances[0].lod == 0)
        #expect(instances[0].flags == Instance.textured | Instance.linear | Instance.boxed)
        // A whole page maps corner to corner, nearest.
        #expect(instances[1].uv == SIMD4(0, 0, 1, 1) && instances[1].flags == Instance.textured | Instance.boxed)
        #expect(instances[1].clamp == SIMD4(0.5 / 48, 0.5 / 28, 47.5 / 48, 27.5 / 28))
        // A colour has no texture and still the tile's corners.
        #expect(instances[2].flags == Instance.boxed && instances[2].color == SIMD4(1, 0, 0, 1))
        #expect(instances[3].flags == Instance.textured | Instance.boxed && instances[3].uv == instances[0].uv)
        // The quad of the same region is not boxed: its uv are its corners'.
        #expect(instances[4].flags == Instance.textured | Instance.linear && instances[4].uv == instances[0].uv)
        #expect(plan.places.map(\.boxed) == [true, true, true, true, false])
        // The level follows the zoom, from the box: half size reads level 1, a third of the size no deeper than
        // the region is aligned to (4 texels: level 2), and magnified art stays at level 0.
        for (zoom, level) in [(0.5, Float(1)), (0.25, 2), (0.125, 2), (1, 0), (3, 0)] {
            let zoomed = try Self.projection(.diamond48x28, zoom: zoom, origin: WorldPoint(x: 100, y: 50))
            let instance = try Self.plan(FrameDescription(projection: zoomed, tiles: [frame.tiles[0]]), table: Self.atlas).instances[0]
            #expect(instance.lod == level, "zoom \(zoom)")
            let inset = Float(level == 0 ? 0.5 : level == 1 ? 1 : 2) / 64
            #expect(instance.clamp == SIMD4(inset, inset, 0.75 - inset, 0.4375 - inset), "zoom \(zoom)")
        }
        // Without the clamp (the control) the whole page may be sampled.
        var unclamped = RenderOptions()
        unclamped.controls.regionClamp = false
        #expect(try Self.plan(frame, options: unclamped, table: Self.atlas).instances[0].clamp == SIMD4(0, 0, 1, 1))
        // One lookup of the id per textured fill and one of the region per region fill, tiles as quads.
        #expect(plan.stats == FramePlan.Stats(idLookups: 4, regionLookups: 3))
        #expect(plan.used.slots.map { Self.atlas.ids[$0].name } == ["atlas", "page"])
    }

    @Test func `E-TILE-3 a trimmed region, a missing texture and a missing region are refused`() throws {
        let diamond = try Self.projection(.diamond48x28, origin: WorldPoint(x: 100, y: 50))
        let plain = Self.tile(0, 0)
        let trimmed = Quad.Fill.region("atlas", "cut", .linear)
        func frame(_ tile: Tile) -> FrameDescription {
            FrameDescription(projection: diamond, tiles: [plain, tile])
        }
        // A trimmed region is refused wherever the tile holds it, and the tile is named.
        #expect(Self.failure(frame(Tile(at: plain.at, fill: trimmed)), table: Self.atlas) == .invalidTile(index: 1, .regionTrimmed))
        #expect(Self.failure(frame(Tile(at: plain.at, fill: .color(.red), overlay: trimmed)), table: Self.atlas) == .invalidTile(index: 1, .regionTrimmed))
        let fading = Tile(at: plain.at, fill: .color(.red), crossfade: Tile.Crossfade(to: trimmed, progress: 0.5))
        #expect(Self.failure(frame(fading), table: Self.atlas) == .invalidTile(index: 1, .regionTrimmed))
        // The same region on a quad is drawn into the part its trim describes, as before.
        #expect(Self.failure(FrameDescription(quads: [Quad(x: 0, y: 0, width: 48, height: 28, texture: "atlas", region: "cut")]), table: Self.atlas) == nil)
        // An unknown texture or region throws unless the caller asked for the fallback, which lands on the tile's corners.
        let fallback = RenderOptions(missingTexture: .fallback)
        for (fill, error) in [(Quad.Fill.texture("nope"), EngineError.missingTexture("nope")), (.region("atlas", "nope", .linear), .missingRegion("atlas", "nope"))] {
            #expect(Self.failure(frame(Tile(at: LatticePoint(i: 2, j: 3), fill: fill)), table: Self.atlas) == error)
            #expect(Self.failure(frame(Tile(at: plain.at, fill: .color(.red), overlay: fill)), table: Self.atlas) == error)
            let drawn = try Self.plan(frame(Tile(at: LatticePoint(i: 2, j: 3), fill: fill)), options: fallback, table: Self.atlas)
            #expect(drawn.draws[1].source == .color(RenderOptions.fallbackColor) && drawn.draws[1].blend == .opaque)
            #expect(Self.around(drawn.places[1]) == [SIMD2(76, 120), SIMD2(100, 134), SIMD2(76, 148), SIMD2(52, 134)] && drawn.places[1].boxed)
        }
        // A page that is known and not resident draws nothing, or the placeholder on the tile's corners.
        let waiting = frame(Tile(at: LatticePoint(i: 2, j: 3), fill: .texture("later"), overlay: .texture("later")))
        let nothing = try Self.plan(waiting, table: Self.atlas)
        #expect(nothing.draws.count == 1 && nothing.nonResident == ["later"])
        let held = try Self.plan(waiting, options: RenderOptions(nonResident: .placeholder(.blue)), table: Self.atlas)
        #expect(held.draws.map(\.source) == [.color(Self.color(0)), .color(.blue), .color(.blue)])
        #expect(held.draws.map(\.blend) == [.opaque, .opaque, .premultipliedOver] && held.places[1] == held.places[2])
        #expect(Self.around(held.places[1]) == [SIMD2(76, 120), SIMD2(100, 134), SIMD2(76, 148), SIMD2(52, 134)])
    }

    @Test func `E-TILE-3 a one-texel region and a whole page`() throws {
        let square = try Self.projection(.orthogonal)
        let dot = try Self.plan(FrameDescription(projection: square, tiles: [Tile(at: LatticePoint(i: 0, j: 0), fill: .region("atlas", "dot", .linear))]), table: Self.atlas)
        // One texel: the clamp is its centre, whatever the tile's size.
        #expect(dot.instances[0].uv == SIMD4(63.0 / 64, 63.0 / 64, 1, 1))
        #expect(dot.instances[0].clamp == SIMD4(63.5 / 64, 63.5 / 64, 63.5 / 64, 63.5 / 64) && dot.instances[0].lod == 0)
        // A tile whose vertices narrow to one point has a box without area, and plans without a number that is not finite.
        let far = try Self.projection(.orthogonal, zoom: 1e-30, origin: WorldPoint(x: 1e20, y: 1e20))
        let flat = try Self.plan(FrameDescription(projection: far, tiles: [Tile(at: LatticePoint(i: 0, j: 0), fill: .region("atlas", "a", .linear))]), table: Self.atlas)
        #expect(FramePlan.corners(of: LatticePoint(i: 0, j: 0), on: far).box == PixelRect(x: 1e20, y: 1e20, width: 0, height: 0))
        #expect(flat.instances[0].lod == 2 && flat.instances[0].clamp == SIMD4(2.0 / 64, 2.0 / 64, 46.0 / 64, 26.0 / 64))
    }

    // MARK: E-TILE-4

    @Test func `E-TILE-4 an overlay is a blended draw on its tile's corners after every ground`() throws {
        let diamond = try Self.projection(.diamond48x28, origin: WorldPoint(x: 100, y: 50))
        let tiles = [
            Tile(at: LatticePoint(i: 0, j: 0), fill: .color(Self.color(1)), overlay: .color(Self.color(11))),
            Tile(at: LatticePoint(i: 1, j: 0), fill: .color(Self.color(2)), crossfade: Tile.Crossfade(to: .color(Self.color(12)), progress: 0.5), overlay: .color(Self.color(13))),
            Tile(at: LatticePoint(i: 0, j: 1), fill: .color(Self.color(3))),
        ]
        let opaque = Quad(x: 0, y: 0, width: 4, height: 4, color: Self.color(20))
        let over = Quad(x: 0, y: 0, width: 4, height: 4, color: Self.color(21), blend: .premultipliedOver)
        let sprite = Sprite(rect: PixelRect(x: 0, y: 0, width: 4, height: 4), layers: [SpriteLayer(fill: .color(Self.color(30)))])
        // Grounds, opaque quads, what the tiles blend (per tile: crossfade target, then overlay), blended quads, sprites.
        let plan = try Self.plan(FrameDescription(quads: [opaque, over], sprites: [sprite], projection: diamond, tiles: tiles))
        #expect(Self.numbers(plan) == [1, 2, 3, 20, 11, 12, 13, 21, 30])
        #expect(plan.draws.map(\.blend) == [.opaque, .opaque, .opaque, .opaque] + [Quad.Blend](repeating: .premultipliedOver, count: 5))
        #expect(plan.batches == [
            FramePlan.Batch(draws: 0..<4, blend: .opaque, textures: []), FramePlan.Batch(draws: 4..<9, blend: .premultipliedOver, textures: []),
        ])
        // Every layer of a tile lies on the corners of its ground.
        #expect(plan.places[4] == plan.places[0] && plan.places[5] == plan.places[1] && plan.places[6] == plan.places[1])
        #expect(plan.places[4].boxed && !plan.places[3].boxed && !plan.places[7].boxed && !plan.places[8].boxed)
        // Whatever quads the frame has, the tiles' layers follow the last opaque draw.
        #expect(Self.numbers(try Self.plan(FrameDescription(quads: [opaque, opaque], projection: diamond, tiles: tiles))) == [1, 2, 3, 20, 20, 11, 12, 13])
        #expect(Self.numbers(try Self.plan(FrameDescription(quads: [over, over], projection: diamond, tiles: tiles))) == [1, 2, 3, 11, 12, 13, 21, 21])
        #expect(Self.numbers(try Self.plan(FrameDescription(sprites: [sprite], projection: diamond, tiles: tiles))) == [1, 2, 3, 11, 12, 13, 30])
        #expect(Self.numbers(try Self.plan(FrameDescription(quads: [opaque, over, over], projection: diamond, tiles: tiles))) == [1, 2, 3, 20, 11, 12, 13, 21, 21])
        // A quad without area still says where the opaque ones end.
        let thin = Quad(x: 0, y: 0, width: 0, height: 4, color: Self.color(22), blend: .premultipliedOver)
        #expect(Self.numbers(try Self.plan(FrameDescription(quads: [thin, over], projection: diamond, tiles: tiles))) == [1, 2, 3, 11, 12, 13, 21])
        // The order rule on quads is the quads': an overlay does not make an opaque quad late, and a late one still throws.
        #expect(Self.failure(FrameDescription(quads: [over, opaque], projection: diamond, tiles: tiles)) == .opaqueAfterBlended(index: 1))
        // Tiles without layers add no blended draw.
        let bare = try Self.plan(FrameDescription(quads: [opaque], projection: diamond, tiles: [tiles[2], tiles[2]]))
        #expect(Self.numbers(bare) == [3, 3, 20] && bare.batches.count == 1)
        // A 32 by 32 map is one draw; with an overlay on every tile, two.
        var map = [Tile]()
        for j in 0..<32 {
            for i in 0..<32 { map.append(Self.tile(i, j)) }
        }
        #expect(try Self.plan(FrameDescription(projection: diamond, tiles: map)).batches.count == 1)
        for index in map.indices { map[index].overlay = .color(.blue) }
        let covered = try Self.plan(FrameDescription(projection: diamond, tiles: map))
        #expect(covered.batches.map(\.draws) == [0..<1024, 1024..<2048] && covered.draws.capacity >= 2048)
    }

    @Test func `E-TILE-4 Perf planning a map allocates per frame and never per tile`() throws {
        let diamond = try Self.projection(.diamond48x28, zoom: 1.3, origin: WorldPoint(x: 100.5, y: 50.25))
        // Every layer a tile can have, dimmed: the most a tile costs.
        func frame(_ count: Int) -> FrameDescription {
            let tiles = (0..<count).map { number in
                Tile(
                    at: LatticePoint(i: number % 37, j: number / 37), fill: .color(.red), crossfade: Tile.Crossfade(to: .color(.blue), progress: 0.5),
                    overlay: number % 2 == 0 ? .color(.green) : nil, desaturate: 0.5, dim: 0.25)
            }
            return FrameDescription(projection: diamond, tiles: tiles)
        }
        let (few, many) = (frame(8), frame(1000))
        _ = try Self.plan(few)
        func allocations(_ frame: FrameDescription) throws -> Int {
            let measured = try AllocationCounter.count { _ = try Self.plan(frame) }
            return try #require(measured, "this runtime has no allocation hook")
        }
        let small = try allocations(few)
        let large = try allocations(many)
        // The plan's arrays are reserved from the description: not one allocation more for 992 more tiles.
        #expect(large == small, "\(large) for 1000 tiles, \(small) for 8")
        #expect(try Self.plan(many).draws.count == 2500)
        print("PERF plan.allocations_per_1000_tiles \(large - small) allocations count")
    }

    @Test func `E-TILE-4 a dim or a desaturate that is not finite is refused`() throws {
        let diamond = try Self.projection(.diamond48x28)
        for bad in [Float.nan, .infinity, -.infinity] {
            var tile = Self.tile(0, 0)
            tile.dim = bad
            #expect(Self.failure(FrameDescription(projection: diamond, tiles: [Self.tile(0, 0), tile])) == .invalidTile(index: 1, .valueNotFinite("dim")))
            #expect(throws: TileFault.valueNotFinite("dim")) { try tile.check() }
            tile.desaturate = bad
            // The first one not finite is named.
            #expect(Self.failure(FrameDescription(projection: diamond, tiles: [tile])) == .invalidTile(index: 0, .valueNotFinite("desaturate")))
            tile.dim = 0
            #expect(Self.failure(FrameDescription(projection: diamond, tiles: [Self.tile(0, 0), Self.tile(0, 0), tile])) == .invalidTile(index: 2, .valueNotFinite("desaturate")))
        }
        // A frame of tiles without a projection is refused for that first, whatever its tiles hold.
        var tile = Self.tile(0, 0)
        tile.dim = .nan
        #expect(Self.failure(FrameDescription(tiles: [tile])) == .invalidTile(index: 0, .withoutProjection))
    }

    @Test func `E-TILE-4 dim and desaturate clamp at 0 and 1, and 0 is the plain tile bit for bit`() throws {
        let diamond = try Self.projection(.diamond48x28)
        func shading(desaturate: Float, dim: Float) -> FramePlan.Shading {
            var tile = Self.tile(0, 0)
            tile.desaturate = desaturate
            tile.dim = dim
            return FramePlan.shading(of: tile)
        }
        #expect(shading(desaturate: 0, dim: 0) == .identity)
        #expect(shading(desaturate: 0.5, dim: 0.25) == FramePlan.Shading(multiplier: SIMD4(0.75, 0.75, 0.75, 1), flat: .zero, desaturate: 0.5, silhouette: false, glow: false))
        #expect(shading(desaturate: -1, dim: -1) == .identity && shading(desaturate: -0.0, dim: -0.0) == .identity)
        #expect(shading(desaturate: 2, dim: 2) == shading(desaturate: 1, dim: 1))
        #expect(shading(desaturate: 1, dim: 1).multiplier == SIMD4(0, 0, 0, 1) && shading(desaturate: 1, dim: 1).desaturate == 1)
        #expect(shading(desaturate: .greatestFiniteMagnitude, dim: .leastNonzeroMagnitude) == shading(desaturate: 1, dim: .leastNonzeroMagnitude))
        // Every layer of the tile carries it; the crossfade target also its progress, on all four channels.
        var tile = Tile(at: LatticePoint(i: 0, j: 0), fill: .color(.red), crossfade: Tile.Crossfade(to: .color(.blue), progress: 0.5), overlay: .color(.green), desaturate: 0.5, dim: 0.25)
        let plan = try Self.plan(FrameDescription(projection: diamond, tiles: [Self.tile(1, 0), tile]))
        let dimmed = shading(desaturate: 0.5, dim: 0.25)
        #expect(plan.draws.map(\.shading.desaturate) == [0, 0.5, 0.5, 0.5])
        #expect(plan.draws.map(\.shading.multiplier) == [.one, dimmed.multiplier, SIMD4(0.375, 0.375, 0.375, 0.5), dimmed.multiplier])
        #expect(plan.instances.map(\.desaturate) == [0, 0.5, 0.5, 0.5] && plan.instances[2].multiplier == SIMD4(0.375, 0.375, 0.375, 0.5))
        // It is per-tile data: the neighbour's instance is the plain tile's.
        tile.desaturate = 0
        tile.dim = 0
        let plain = try Self.plan(FrameDescription(projection: diamond, tiles: [Self.tile(1, 0), tile]))
        #expect(plain.instances[0] == plan.instances[0] && plain.draws.allSatisfy { $0.shading.desaturate == 0 })
        #expect(plain.draws[1].shading == .identity && plain.draws[3].shading == .identity)
    }

    // MARK: E-TILE-5

    @Test func `E-TILE-5 a crossfade is the target drawn over the ground at its progress`() throws {
        let diamond = try Self.projection(.diamond48x28)
        func plan(_ progress: Float) throws -> FramePlan {
            let tile = Tile(at: LatticePoint(i: 0, j: 0), fill: .color(Self.color(1)), crossfade: Tile.Crossfade(to: .color(Self.color(2)), progress: progress))
            return try Self.plan(FrameDescription(projection: diamond, tiles: [tile, Self.tile(1, 0, 3)]))
        }
        let half = try plan(0.5)
        // Both grounds, then the target over its own tile.
        #expect(Self.numbers(half) == [1, 3, 2] && half.draws.map(\.blend) == [.opaque, .opaque, .premultipliedOver])
        #expect(half.draws[2].shading.multiplier == SIMD4(repeating: 0.5) && half.draws[0].shading == .identity && half.places[2] == half.places[0])
        #expect(try plan(0.25).draws[2].shading.multiplier == SIMD4(repeating: 0.25))
        #expect(try plan(1).draws[2].shading == .identity)
        // A long fade: ten minutes from second 100, read at any time; the engine holds none of it.
        let start = EngineTime(seconds: 100)
        for (seconds, expected) in [(100.0, Float(0)), (250, 0.25), (400, 0.5), (700, 1), (99, 0), (-1e12, 0), (1e12, 1)] {
            let progress = Float(EngineTime(seconds: seconds).progress(since: start, duration: 600))
            #expect(progress == expected, "\(seconds)")
            let faded = try plan(progress)
            #expect(Self.numbers(faded) == (expected == 0 ? [1, 3] : [1, 3, 2]), "\(seconds)")
            if expected > 0 {
                #expect(faded.draws[2].shading.multiplier == SIMD4(repeating: expected), "\(seconds)")
            }
        }
    }

    @Test func `E-TILE-5 a progress that is not finite is refused`() throws {
        let diamond = try Self.projection(.diamond48x28)
        for bad in [Float.nan, .infinity, -.infinity] {
            var tile = Tile(at: LatticePoint(i: 0, j: 0), fill: .color(.red), crossfade: Tile.Crossfade(to: .color(.blue), progress: bad))
            #expect(Self.failure(FrameDescription(projection: diamond, tiles: [Self.tile(0, 0), tile])) == .invalidTile(index: 1, .valueNotFinite("crossfade.progress")))
            #expect(throws: TileFault.valueNotFinite("crossfade.progress")) { try tile.check() }
            // It is the first value named.
            tile.dim = bad
            tile.desaturate = bad
            #expect(Self.failure(FrameDescription(projection: diamond, tiles: [tile])) == .invalidTile(index: 0, .valueNotFinite("crossfade.progress")))
        }
        #expect(EngineError.invalidTile(index: 1, .valueNotFinite("crossfade.progress")).description == "tile 1: its crossfade.progress is not finite")
    }

    @Test func `E-TILE-5 progress below 0, above 1 and at the ends`() throws {
        let diamond = try Self.projection(.diamond48x28)
        let table = TextureTable.testing(resident: ["a": (48, 28), "b": (48, 28)])
        func plan(_ progress: Float, to: Quad.Fill = .texture("b")) throws(EngineError) -> FramePlan {
            let tile = Tile(at: LatticePoint(i: 0, j: 0), fill: .texture("a"), crossfade: Tile.Crossfade(to: to, progress: progress))
            return try Self.plan(FrameDescription(projection: diamond, tiles: [tile]), table: table)
        }
        // At 0 and below the target is absent: no draw, and its page still counted as used.
        for progress: Float in [0, -0.0, -1, -.greatestFiniteMagnitude] {
            let none = try plan(progress)
            #expect(none.draws.count == 1 && none.batches.count == 1, "\(progress)")
            #expect(none.used.slots == [0, 1] && none.stats == FramePlan.Stats(idLookups: 2, regionLookups: 0), "\(progress)")
        }
        // The smallest progress there is draws it.
        let faint = try plan(.leastNonzeroMagnitude)
        #expect(faint.draws.count == 2 && faint.draws[1].shading.multiplier == SIMD4(repeating: .leastNonzeroMagnitude))
        // At 1 and above it is the target as it is.
        for progress: Float in [1, 1.5, .greatestFiniteMagnitude] {
            let full = try plan(progress)
            #expect(full.draws.count == 2 && full.draws[1].shading == .identity && full.used.slots == [0, 1], "\(progress)")
        }
        // A target that is not drawn is not refused; one that is drawn and unknown is.
        #expect(try plan(0, to: .texture("nope")).draws.count == 1)
        #expect(throws: EngineError.missingTexture("nope")) { try plan(0.5, to: .texture("nope")) }
        // A tile without a crossfade has no progress.
        #expect(Self.tile(0, 0).progress == 0 && Tile(at: LatticePoint(i: 0, j: 0), fill: .color(.red), crossfade: Tile.Crossfade(to: .color(.blue), progress: 0.5)).progress == 0.5)
    }
}
