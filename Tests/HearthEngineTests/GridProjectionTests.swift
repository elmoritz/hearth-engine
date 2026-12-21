import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-GRID-1, -2, -4, -5: the grid projection of D12 as pure maths. The three test projections are the corpus's:
/// a (48, 28) diamond, a 2:1 diamond and an orthogonal grid, each with half a tile height per height unit.
@Suite struct GridProjectionTests {
    static func projections(origin: WorldPoint = .zero) throws -> [GridProjection] {
        try CorpusProjection.allCases.map { try $0.grid(origin: origin) }
    }

    static func real(_ random: inout SplitMix64, _ range: ClosedRange<Double>) -> Double {
        Double.random(in: range, using: &random)
    }

    static func gridPoint(_ random: inout SplitMix64, upTo limit: Double = 4096) -> GridPoint {
        GridPoint(i: real(&random, -limit...limit), j: real(&random, -limit...limit), h: real(&random, -limit...limit))
    }

    /// A random lattice whose axes span the plane: any parallelogram, sheared or mirrored, with any height vector.
    static func lattice(_ random: inout SplitMix64) throws -> GridProjection {
        while true {
            let i = WorldVector(x: real(&random, -100...100), y: real(&random, -100...100))
            let j = WorldVector(x: real(&random, -100...100), y: real(&random, -100...100))
            guard abs(i.x * j.y - i.y * j.x) > 1 else { continue }
            return try GridProjection(
                i: i, j: j, k: WorldVector(x: real(&random, -40...40), y: real(&random, -40...40)),
                origin: WorldPoint(x: real(&random, -1000...1000), y: real(&random, -1000...1000)))
        }
    }

    static func bits(_ point: WorldPoint) -> [UInt64] {
        [point.x.bitPattern, point.y.bitPattern]
    }

    static func failure(_ body: () throws(EngineError) -> Void) -> EngineError? {
        do throws(EngineError) {
            try body()
            return nil
        } catch {
            return error
        }
    }

    // MARK: E-GRID-1

    @Test func `E-GRID-1 grid to world and back is within 1e-9 on each test projection`() throws {
        var random = SplitMix64(seed: 0x6701_0001)
        for projection in try Self.projections(origin: WorldPoint(x: 512.25, y: -384.5)) {
            for _ in 0..<10_000 {
                let point = Self.gridPoint(&random)
                let back = projection.gridPoint(at: projection.worldPoint(of: point), height: point.h)
                #expect(abs(back.i - point.i) <= 1e-9 && abs(back.j - point.j) <= 1e-9, "\(point)")
                #expect(back.h == point.h)
            }
        }
    }

    @Test func `E-GRID-1 world to grid and back is within 1e-9 tiles`() throws {
        var random = SplitMix64(seed: 0x6701_0002)
        for projection in try Self.projections() {
            for _ in 0..<10_000 {
                let world = WorldPoint(x: Self.real(&random, -200_000...200_000), y: Self.real(&random, -200_000...200_000))
                let height = Self.real(&random, -64...64)
                let grid = projection.gridPoint(at: world, height: height)
                let back = projection.worldPoint(of: grid)
                // 1e-9 of a tile is at most 6.4e-8 world units on a tile 64 wide.
                #expect(abs(back.x - world.x) <= 6.4e-8 && abs(back.y - world.y) <= 6.4e-8, "\(world)")
                #expect(grid.h == height)
            }
        }
    }

    @Test func `E-GRID-1 the three test projections map known points`() throws {
        let origin = WorldPoint(x: 100, y: 50)
        let projections = try Self.projections(origin: origin)
        // (48, 28) diamond: i is (24, 14), j is (-24, 14), one height unit 14 up.
        #expect(projections[0].worldPoint(of: GridPoint(i: 1, j: 0)) == WorldPoint(x: 124, y: 64))
        #expect(projections[0].worldPoint(of: GridPoint(i: 0, j: 1)) == WorldPoint(x: 76, y: 64))
        #expect(projections[0].worldPoint(of: GridPoint(i: 0, j: 0, h: 1)) == WorldPoint(x: 100, y: 36))
        #expect(projections[0].worldPoint(of: GridPoint(i: 2, j: 3, h: 1)) == WorldPoint(x: 76, y: 106))
        // 2:1 diamond, 64 by 32: i is (32, 16), j is (-32, 16), one height unit 16 up.
        #expect(projections[1].worldPoint(of: GridPoint(i: 2, j: 3, h: 1)) == WorldPoint(x: 68, y: 114))
        #expect(projections[1].worldPoint(of: GridPoint(i: 0.5, j: 0.5)) == WorldPoint(x: 100, y: 66))
        // Orthogonal, 32: i right, j down, one height unit 16 up.
        #expect(projections[2].worldPoint(of: GridPoint(i: 2, j: 3, h: 1)) == WorldPoint(x: 164, y: 130))
        #expect(projections[2].worldPoint(of: LatticePoint(i: -1, j: 2)) == WorldPoint(x: 68, y: 114))
        // The inverse of each.
        #expect(projections[0].gridPoint(at: WorldPoint(x: 76, y: 106), height: 1) == GridPoint(i: 2, j: 3, h: 1))
        #expect(projections[1].gridPoint(at: WorldPoint(x: 68, y: 114), height: 1) == GridPoint(i: 2, j: 3, h: 1))
        #expect(projections[2].gridPoint(at: WorldPoint(x: 164, y: 130), height: 1) == GridPoint(i: 2, j: 3, h: 1))
        #expect(projections[2].gridPoint(at: WorldPoint(x: 164, y: 146)) == GridPoint(i: 2, j: 3, h: 0))
        // The named shapes are these vectors.
        #expect(try GridProjection.diamond(tileWidth: 48, tileHeight: 28, step: 14, origin: origin) == projections[0])
        #expect(try GridProjection.diamond(tileWidth: 64, tileHeight: 32, step: 16, origin: origin) == projections[1])
        #expect(try GridProjection.orthogonal(cell: 32, step: 16, origin: origin) == projections[2])
        let diamond = try GridProjection.diamond(tileWidth: 48, tileHeight: 28)
        #expect(diamond.i == WorldVector(x: 24, y: 14) && diamond.j == WorldVector(x: -24, y: 14))
        #expect(diamond.k == .zero && diamond.origin == .zero && diamond.outline == GridProjection.parallelogram)
        let square = try GridProjection.orthogonal(cell: 8)
        #expect(square.i == WorldVector(x: 8, y: 0) && square.j == WorldVector(x: 0, y: 8) && square.k == .zero)
        #expect(try GridProjection.orthogonal(cell: 8, step: 3).k == WorldVector(x: 0, y: -3))
        #expect(CorpusProjection.allCases.map { [$0.axisK.x, $0.axisK.y] } == [[0, -14], [0, -16], [0, -16]])
    }

    @Test func `E-GRID-1 a projection that is not finite, flat or without an outline is refused`() throws {
        let base: [Double] = [24, 14, -24, 14, 0, -14, 3, 4]
        let names = ["i.x", "i.y", "j.x", "j.y", "k.x", "k.y", "origin.x", "origin.y"]
        func make(_ v: [Double], outline: [LatticePoint] = GridProjection.parallelogram) -> EngineError? {
            Self.failure { () throws(EngineError) in
                _ = try GridProjection(
                    i: WorldVector(x: v[0], y: v[1]), j: WorldVector(x: v[2], y: v[3]), k: WorldVector(x: v[4], y: v[5]),
                    origin: WorldPoint(x: v[6], y: v[7]), outline: outline)
            }
        }
        #expect(make(base) == nil)
        for (index, name) in names.enumerated() {
            for bad in [Double.nan, .infinity, -.infinity] {
                var values = base
                values[index] = bad
                #expect(make(values) == .invalidGrid(.valueNotFinite(name)), "\(name) \(bad)")
            }
        }
        // The first one not finite is named.
        #expect(make([24, .nan, .infinity, 14, 0, -14, 3, 4]) == .invalidGrid(.valueNotFinite("i.y")))
        // Axes that do not span the plane: a zero axis, parallel axes, an area past a Double.
        for flat: [Double] in [
            [0, 0, -24, 14, 0, -14, 3, 4], [24, 14, 0, 0, 0, -14, 3, 4], [1, 2, 2, 4, 0, 0, 0, 0], [1, 2, -3, -6, 0, 0, 0, 0],
            [1e200, 0, 0, 1e200, 0, 0, 0, 0], [1e200, 1e200, 1e200, -1e200, 0, 0, 0, 0],
        ] {
            #expect(make(flat) == .invalidGrid(.axesParallel), "\(flat)")
        }
        // A mirrored lattice and a tiny one span it.
        #expect(make([-24, 14, 24, 14, 0, 0, 0, 0]) == nil && make([1e-100, 0, 0, 1e-100, 0, 0, 0, 0]) == nil)
        for count in 0..<3 {
            #expect(make(base, outline: Array(GridProjection.parallelogram.prefix(count))) == .invalidGrid(.outlineTooShort(vertices: count)))
        }
        #expect(make(base, outline: Array(GridProjection.parallelogram.prefix(3))) == nil)
        // Values are checked before the axes, the axes before the outline.
        #expect(make([0, 0, 0, 0, 0, .nan, 0, 0], outline: []) == .invalidGrid(.valueNotFinite("k.y")))
        #expect(make([0, 0, 0, 0, 0, 0, 0, 0], outline: []) == .invalidGrid(.axesParallel))
        #expect(Self.failure { () throws(EngineError) in _ = try GridProjection.diamond(tileWidth: 0, tileHeight: 28) } == .invalidGrid(.axesParallel))
        #expect(Self.failure { () throws(EngineError) in _ = try GridProjection.orthogonal(cell: .nan) } == .invalidGrid(.valueNotFinite("i.x")))
        #expect(EngineError.invalidGrid(.valueNotFinite("k.y")).description == "invalid grid: its k.y is not finite")
        #expect(EngineError.invalidGrid(.axesParallel).description == "invalid grid: its axes i and j do not span the plane")
        #expect(EngineError.invalidGrid(.outlineTooShort(vertices: 2)).description == "invalid grid: a tile outline of 2 vertices is not a polygon")
    }

    @Test func `E-GRID-1 the ends: zero, 4096, negative, a height plane, a sheared lattice`() throws {
        for projection in try Self.projections(origin: WorldPoint(x: 7, y: -9)) {
            // Integers round-trip exactly: every product and sum is an integer a Double holds.
            for i in [-4096.0, 0, 1, 4096] {
                for j in [-4096.0, 0, 4096] {
                    for h in [-4096.0, 0, 1, 4096] {
                        let point = GridPoint(i: i, j: j, h: h)
                        #expect(projection.gridPoint(at: projection.worldPoint(of: point), height: h) == point, "\(point)")
                    }
                }
            }
            #expect(projection.worldPoint(of: GridPoint(i: 0, j: 0)) == projection.origin)
            #expect(projection.gridPoint(at: projection.origin) == GridPoint(i: 0, j: 0, h: 0))
            // The same world point on another height plane is another grid position.
            let raised = projection.gridPoint(at: projection.origin, height: 2)
            #expect(projection.worldPoint(of: raised) == projection.origin && raised.h == 2 && raised != GridPoint(i: 0, j: 0, h: 2))
        }
        // A sheared lattice, a mirrored one, and one without height.
        var random = SplitMix64(seed: 0x6701_0003)
        let sheared = try GridProjection(i: WorldVector(x: 30, y: 5), j: WorldVector(x: 7, y: -20), k: WorldVector(x: 3, y: -11))
        let flat = try GridProjection(i: WorldVector(x: 16, y: 0), j: WorldVector(x: 4, y: 16))
        for projection in [sheared, flat] {
            for _ in 0..<1000 {
                let point = Self.gridPoint(&random)
                let back = projection.gridPoint(at: projection.worldPoint(of: point), height: point.h)
                #expect(abs(back.i - point.i) <= 1e-9 && abs(back.j - point.j) <= 1e-9)
            }
        }
        // Without a height vector, height moves nothing.
        #expect(flat.worldPoint(of: GridPoint(i: 1, j: 2, h: 9)) == flat.worldPoint(of: GridPoint(i: 1, j: 2)))
        #expect(flat.worldPoint(of: GridPoint(i: 1, j: 2, h: 9)) == WorldPoint(x: 24, y: 32))
        #expect(sheared.worldPoint(of: GridPoint(i: 1, j: 1, h: 1)) == WorldPoint(x: 40, y: -26))
        #expect(GridPoint(i: 1, j: 2) == GridPoint(i: 1, j: 2, h: 0) && WorldPoint.zero == WorldPoint(x: 0, y: 0))
    }

    @Test func `E-GRID-1 staggered addresses round-trip and sit on the diamond lattice`() throws {
        var random = SplitMix64(seed: 0x6701_0004)
        let diamond = try CorpusProjection.diamond48x28.grid()
        for index in 0..<10_000 {
            let wide = index % 2 == 0
            let column = wide ? Int(truncatingIfNeeded: random.next()) : Int.random(in: -64...64, using: &random)
            let row = wide ? Int(truncatingIfNeeded: random.next()) : Int.random(in: -64...64, using: &random)
            let tile = LatticePoint(staggeredColumn: column, row: row)
            #expect(tile.staggered.column == column && tile.staggered.row == row)
            guard !wide else { continue }
            // Rows are half a tile height apart; every odd row is half a tile to the right.
            let world = diamond.worldPoint(of: tile)
            #expect(world == WorldPoint(x: Double(column * 48 + (row & 1) * 24), y: Double(row * 14)), "\(column), \(row)")
        }
        for (column, row) in [(Int.max, Int.max), (Int.min, Int.min), (Int.max, Int.min), (Int.min, Int.max), (0, Int.max), (0, Int.min)] {
            let tile = LatticePoint(staggeredColumn: column, row: row)
            #expect(tile.staggered.column == column && tile.staggered.row == row)
        }
        // Known addresses: the first rows of a staggered map on the diamond lattice.
        #expect(LatticePoint(staggeredColumn: 0, row: 0) == LatticePoint(i: 0, j: 0))
        #expect(LatticePoint(staggeredColumn: 0, row: 1) == LatticePoint(i: 1, j: 0))
        #expect(LatticePoint(staggeredColumn: 0, row: 2) == LatticePoint(i: 1, j: 1))
        #expect(LatticePoint(staggeredColumn: 1, row: 0) == LatticePoint(i: 1, j: -1))
        #expect(LatticePoint(staggeredColumn: 2, row: 3) == LatticePoint(i: 4, j: -1))
        #expect(LatticePoint(staggeredColumn: 0, row: -1) == LatticePoint(i: 0, j: -1))
        #expect(LatticePoint(i: 4, j: -1).staggered == (2, 3) && LatticePoint(i: 0, j: -1).staggered == (0, -1))
    }

    @Test func `E-GRID-1 the projection is linear and a value`() throws {
        var random = SplitMix64(seed: 0x6701_0005)
        for _ in 0..<1000 {
            let projection = try Self.lattice(&random)
            let p = Self.gridPoint(&random, upTo: 512), q = Self.gridPoint(&random, upTo: 512)
            let sum = projection.worldPoint(of: GridPoint(i: p.i + q.i, j: p.j + q.j, h: p.h + q.h))
            let a = projection.worldPoint(of: p), b = projection.worldPoint(of: q)
            #expect(abs(sum.x - projection.origin.x - (a.x - projection.origin.x) - (b.x - projection.origin.x)) <= 1e-6)
            #expect(abs(sum.y - projection.origin.y - (a.y - projection.origin.y) - (b.y - projection.origin.y)) <= 1e-6)
            let same = try GridProjection(i: projection.i, j: projection.j, k: projection.k, origin: projection.origin)
            #expect(same == projection && same.hashValue == projection.hashValue)
            let moved = try GridProjection(i: projection.i, j: projection.j, k: projection.k, origin: WorldPoint(x: projection.origin.x + 1, y: projection.origin.y))
            #expect(moved != projection)
        }
    }

    // MARK: E-GRID-2

    /// Which vertex of the neighbour at (`di`, `dj`) is which vertex of the tile: outline indices 0 to 3 are
    /// the lattice corners (0, 0), (1, 0), (1, 1), (0, 1).
    static let shared: [(di: Int, dj: Int, pairs: [(mine: Int, theirs: Int)])] = [
        (1, 0, [(1, 0), (2, 3)]), (-1, 0, [(0, 1), (3, 2)]), (0, 1, [(3, 0), (2, 1)]), (0, -1, [(0, 3), (1, 2)]),
        (1, 1, [(2, 0)]), (-1, -1, [(0, 2)]), (1, -1, [(1, 3)]), (-1, 1, [(3, 1)]),
    ]

    @Test func `E-GRID-2 neighbouring tiles share their vertices bit for bit`() throws {
        var random = SplitMix64(seed: 0x6702_0001)
        var checked = 0
        for index in 0..<2000 {
            let projection = index < 3 ? try Self.projections(origin: WorldPoint(x: 0.1, y: 0.7))[index] : try Self.lattice(&random)
            let tile = LatticePoint(i: Int.random(in: -4096...4096, using: &random), j: Int.random(in: -4096...4096, using: &random))
            let mine = projection.tileOutline(tile)
            #expect(mine.count == 4)
            for neighbour in Self.shared {
                let theirs = projection.tileOutline(LatticePoint(i: tile.i + neighbour.di, j: tile.j + neighbour.dj))
                for pair in neighbour.pairs {
                    #expect(Self.bits(mine[pair.mine]) == Self.bits(theirs[pair.theirs]), "\(tile) \(neighbour.di), \(neighbour.dj)")
                    checked += 1
                }
            }
        }
        #expect(checked == 2000 * 12)
    }

    @Test func `E-GRID-2 a tile's outline is its four corners in order`() throws {
        let projections = try Self.projections()
        func outline(_ index: Int, _ i: Int, _ j: Int) -> [[Double]] {
            projections[index].tileOutline(LatticePoint(i: i, j: j)).map { [$0.x, $0.y] }
        }
        #expect(outline(0, 0, 0) == [[0, 0], [24, 14], [0, 28], [-24, 14]])
        #expect(outline(0, 2, -1) == [[72, 14], [96, 28], [72, 42], [48, 28]])
        #expect(outline(1, 1, 0) == [[32, 16], [64, 32], [32, 48], [0, 32]])
        #expect(outline(2, 1, 2) == [[32, 64], [64, 64], [64, 96], [32, 96]])
        // Every vertex is the one transform of an integer lattice point.
        for projection in projections {
            let tile = LatticePoint(i: -7, j: 12)
            #expect(projection.tileOutline(tile) == GridProjection.parallelogram.map {
                projection.worldPoint(of: LatticePoint(i: tile.i + $0.i, j: tile.j + $0.j))
            })
        }
    }

    @Test func `E-GRID-2 control a vertex built from the tile's world origin differs somewhere`() throws {
        var random = SplitMix64(seed: 0x6702_0002)
        var differing = 0
        for _ in 0..<2000 {
            let projection = try Self.lattice(&random)
            let tile = LatticePoint(i: Int.random(in: -4096...4096, using: &random), j: Int.random(in: -4096...4096, using: &random))
            // The broken way: each tile's own world origin plus a per-vertex offset in world units.
            let origin = projection.worldPoint(of: tile)
            let mine = WorldPoint(x: origin.x + projection.i.x, y: origin.y + projection.i.y)
            let theirs = projection.worldPoint(of: LatticePoint(i: tile.i + 1, j: tile.j))
            if Self.bits(mine) != Self.bits(theirs) { differing += 1 }
            // The engine's way agrees on the same case.
            #expect(Self.bits(projection.tileOutline(tile)[1]) == Self.bits(projection.tileOutline(LatticePoint(i: tile.i + 1, j: tile.j))[0]))
        }
        #expect(differing > 0)
    }

    @Test func `E-GRID-2 the ends of Int wrap and never trap, and a longer outline is walked whole`() throws {
        let projection = try CorpusProjection.diamond2to1.grid()
        let far = projection.tileOutline(LatticePoint(i: .max, j: .max))
        #expect(far.count == 4)
        // The vertex past the last tile is the first vertex of the tile the sum wraps to.
        #expect(Self.bits(far[1]) == Self.bits(projection.tileOutline(LatticePoint(i: .min, j: .max))[0]))
        #expect(Self.bits(far[2]) == Self.bits(projection.tileOutline(LatticePoint(i: .min, j: .min))[0]))
        #expect(Self.bits(projection.tileOutline(LatticePoint(i: .min, j: .min))[0]) == Self.bits(projection.worldPoint(of: LatticePoint(i: .min, j: .min))))
        let hexagon = [
            LatticePoint(i: 0, j: 0), LatticePoint(i: 1, j: 0), LatticePoint(i: 2, j: 1), LatticePoint(i: 2, j: 2),
            LatticePoint(i: 1, j: 2), LatticePoint(i: 0, j: 1),
        ]
        let long = try GridProjection(i: WorldVector(x: 10, y: 0), j: WorldVector(x: 0, y: 10), outline: hexagon)
        #expect(long.tileOutline(LatticePoint(i: 3, j: 4)).map { [$0.x, $0.y] } == [[30, 40], [40, 40], [50, 50], [50, 60], [40, 60], [30, 50]])
        let triangle = try GridProjection(i: WorldVector(x: 10, y: 0), j: WorldVector(x: 0, y: 10), outline: Array(hexagon.prefix(3)))
        #expect(triangle.tileOutline(LatticePoint(i: 0, j: 0)).count == 3)
    }

    // MARK: E-GRID-5

    /// The view direction, found another way than the engine's: the cross product of the projection's two rows,
    /// turned to the +h side. A step along it moves no point on screen.
    static func view(_ projection: GridProjection) -> [Double] {
        let row1 = [projection.i.x, projection.j.x, projection.k.x]
        let row2 = [projection.i.y, projection.j.y, projection.k.y]
        var n = [
            row1[1] * row2[2] - row1[2] * row2[1], row1[2] * row2[0] - row1[0] * row2[2], row1[0] * row2[1] - row1[1] * row2[0],
        ]
        if n[2] < 0 { n = n.map { -$0 } }
        return n
    }

    /// The brute-force view depth: the distance of `point` along the unit view direction.
    static func viewDepth(_ point: GridPoint, _ projection: GridProjection) -> Double {
        let n = view(projection)
        return (point.i * n[0] + point.j * n[1] + point.h * n[2]) / (n[0] * n[0] + n[1] * n[1] + n[2] * n[2]).squareRoot()
    }

    static func quarter(_ random: inout SplitMix64) -> GridPoint {
        func value() -> Double { Double(Int.random(in: -16_384...16_384, using: &random)) / 4 }
        return GridPoint(i: value(), j: value(), h: value())
    }

    @Test func `E-GRID-5 sampled positions order as the brute-force view depth`() throws {
        var random = SplitMix64(seed: 0x6705_0001)
        var compared = 0
        var lattices = try Self.projections(origin: WorldPoint(x: 33, y: -5))
        for _ in 0..<7 { lattices.append(try Self.lattice(&random)) }
        for projection in lattices {
            for _ in 0..<10_000 {
                let a = Self.quarter(&random), b = Self.quarter(&random)
                let brute = Self.viewDepth(a, projection) - Self.viewDepth(b, projection)
                guard abs(brute) > 1e-6 else { continue }
                #expect((projection.depth(of: a) > projection.depth(of: b)) == (brute > 0), "\(a) \(b)")
                compared += 1
            }
        }
        #expect(compared > 99_000)
        // The numbers of the three test projections: half of i and j on the diamonds, half of j on the grid.
        let projections = try Self.projections()
        let point = GridPoint(i: 3, j: 5, h: 2)
        #expect(projections[0].depth(of: point) == 6 && projections[1].depth(of: point) == 6 && projections[2].depth(of: point) == 4.5)
        // The origin plays no part.
        #expect(try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 900, y: 900)).depth(of: point) == 6)
    }

    @Test func `E-GRID-5 a point further along the view ray is nearer and lands on the same world point`() throws {
        var random = SplitMix64(seed: 0x6705_0002)
        var lattices = try Self.projections()
        for _ in 0..<5 { lattices.append(try Self.lattice(&random)) }
        for projection in lattices {
            let n = Self.view(projection)
            for _ in 0..<1000 {
                let point = Self.gridPoint(&random, upTo: 256)
                let t = Self.real(&random, 0.125...64)
                let along = GridPoint(i: point.i + t * n[0] / n[2], j: point.j + t * n[1] / n[2], h: point.h + t)
                let a = projection.worldPoint(of: point), b = projection.worldPoint(of: along)
                #expect(abs(a.x - b.x) <= 1e-6 && abs(a.y - b.y) <= 1e-6)
                #expect(projection.depth(of: along) > projection.depth(of: point))
                // Height alone: one unit up is one unit nearer.
                let raised = GridPoint(i: point.i, j: point.j, h: point.h + 1)
                #expect(abs(projection.depth(of: raised) - projection.depth(of: point) - 1) <= 1e-9)
            }
        }
    }

    @Test func `E-GRID-5 a flat projection orders by height alone`() throws {
        let flat = try GridProjection(i: WorldVector(x: 16, y: 0), j: WorldVector(x: 4, y: 16))
        #expect(flat.depth(of: GridPoint(i: 900, j: -30, h: 2.5)) == 2.5 && flat.depth(of: GridPoint(i: 1, j: 1)) == 0)
        // Height pointing down the screen: the view comes from the other side of i and j.
        let down = try GridProjection.orthogonal(cell: 32, step: -16)
        #expect(down.depth(of: GridPoint(i: 0, j: 4, h: 0)) == -2 && down.depth(of: GridPoint(i: 0, j: 0, h: 3)) == 3)
        // A sideways height vector reads i.
        let side = try GridProjection(i: WorldVector(x: 32, y: 0), j: WorldVector(x: 0, y: 32), k: WorldVector(x: -8, y: 0))
        #expect(side.depth(of: GridPoint(i: 4, j: 9, h: 1)) == 2)
    }

    @Test func `E-GRID-5 control ordered by screen y alone a raised position is misplaced`() throws {
        let diamond = try CorpusProjection.diamond48x28.grid()
        // On top of a tower two units high, against the ground one tile nearer.
        let raised = GridPoint(i: 0, j: 0, h: 2), ground = GridPoint(i: 1, j: 1, h: 0)
        #expect(diamond.depth(of: raised) > diamond.depth(of: ground))
        #expect(Self.viewDepth(raised, diamond) > Self.viewDepth(ground, diamond))
        // Screen y says the opposite: the control cannot pass for the depth key.
        #expect(diamond.worldPoint(of: raised).y < diamond.worldPoint(of: ground).y)
    }

    // MARK: E-GRID-4

    static let map = GridBounds(i: -6...17, j: -6...17)

    static func tiles(_ range: GridRange) -> [LatticePoint] {
        range.rows.flatMap { row in row.i.map { LatticePoint(i: $0, j: row.j) } }
    }

    /// The definition, tile by tile: every tile of the map whose padded bounds intersect the screen.
    static func bruteForce(_ projection: GridProjection, _ rect: WorldRect, _ padding: GridPadding, _ bounds: GridBounds) -> [LatticePoint] {
        var found = [LatticePoint]()
        for j in bounds.j {
            for i in bounds.i {
                let box = projection.tileBounds(LatticePoint(i: i, j: j), padding: padding)
                if box.minX <= rect.maxX, box.maxX >= rect.minX, box.minY <= rect.maxY, box.maxY >= rect.minY {
                    found.append(LatticePoint(i: i, j: j))
                }
            }
        }
        return found
    }

    static func padding(_ random: inout SplitMix64) -> GridPadding {
        GridPadding(
            maxHeight: Double(Int.random(in: 0...6, using: &random)) / 2, left: real(&random, 0...40), right: real(&random, 0...40),
            top: real(&random, 0...80), bottom: real(&random, 0...20))
    }

    /// A camera over the map: a centre, a zoom and a screen size, as the world rectangle the screen shows. Every
    /// eighth one sits on whole numbers, where a tile's box and the screen's edge meet exactly.
    static func camera(_ random: inout SplitMix64, _ projection: GridProjection, whole: Bool) -> WorldRect {
        let centre = projection.worldPoint(of: GridPoint(i: real(&random, -10...22), j: real(&random, -10...22)))
        let zoom = real(&random, 0.25...4)
        var width = real(&random, 320...1024) / zoom, height = real(&random, 240...768) / zoom
        var x = centre.x - width / 2, y = centre.y - height / 2
        if whole {
            x = (x / 8).rounded() * 8
            y = (y / 8).rounded() * 8
            width = (width / 8).rounded() * 8
            height = (height / 8).rounded() * 8
        }
        return WorldRect(x: x, y: y, width: width, height: height)
    }

    static func check(
        _ projection: GridProjection, cameras: Int, seed: UInt64, bounds: GridBounds = map
    ) throws -> (nonEmpty: Int, partial: Int) {
        var random = SplitMix64(seed: seed)
        let paddings = [GridPadding.none] + (0..<7).map { _ in padding(&random) }
        var nonEmpty = 0, partial = 0
        for index in 0..<cameras {
            let rect = camera(&random, projection, whole: index % 8 == 0)
            let padding = paddings[index % paddings.count]
            let range = try projection.visibleTiles(in: rect, padding: padding, within: bounds)
            let expected = bruteForce(projection, rect, padding, bounds)
            #expect(tiles(range) == expected, "camera \(index): \(rect)")
            #expect(range.count == expected.count)
            #expect(range.rows.map(\.j) == range.rows.map(\.j).sorted() && Set(range.rows.map(\.j)).count == range.rows.count)
            if !expected.isEmpty { nonEmpty += 1 }
            if !expected.isEmpty, expected.count < bounds.i.count * bounds.j.count { partial += 1 }
        }
        return (nonEmpty, partial)
    }

    @Test func `E-GRID-4 the visible range equals the brute-force set over 10k cameras on each projection`() throws {
        for (index, projection) in try Self.projections(origin: WorldPoint(x: 160.5, y: 90.25)).enumerated() {
            let seen = try Self.check(projection, cameras: 10_000, seed: 0x6704_0001 + UInt64(index))
            // The cameras are worth the name: most see part of the map, neither nothing nor all of it.
            #expect(seen.nonEmpty > 7000 && seen.partial > 3000, "\(seen)")
        }
    }

    @Test func `E-GRID-4 a mirrored, a sheared and a turned lattice search the row the other way`() throws {
        // x falling with i; y falling with i; i straight down (no x at all); and random lattices.
        var lattices = [
            try GridProjection(i: WorldVector(x: -32, y: 0), j: WorldVector(x: 0, y: 32), k: WorldVector(x: 0, y: -16)),
            try GridProjection(i: WorldVector(x: 24, y: -14), j: WorldVector(x: 24, y: 14), k: WorldVector(x: 0, y: -14)),
            try GridProjection(i: WorldVector(x: 0, y: 32), j: WorldVector(x: 32, y: 0), k: WorldVector(x: 5, y: -16)),
            try GridProjection(i: WorldVector(x: -24, y: -14), j: WorldVector(x: 24, y: -14), k: WorldVector(x: 0, y: 14)),
            try GridProjection(i: WorldVector(x: 32, y: 0), j: WorldVector(x: 0, y: -32)),
        ]
        var random = SplitMix64(seed: 0x6704_0002)
        for _ in 0..<5 { lattices.append(try Self.lattice(&random)) }
        for (index, projection) in lattices.enumerated() {
            let seen = try Self.check(projection, cameras: 1000, seed: 0x6704_0010 + UInt64(index))
            #expect(seen.nonEmpty > 500, "lattice \(index): \(seen)")
        }
    }

    @Test func `E-GRID-4 known cameras on the orthogonal grid and the diamond`() throws {
        let grid = try CorpusProjection.orthogonal.grid()
        let bounds = GridBounds(i: -5...9, j: -5...9)
        func rows(_ projection: GridProjection, _ rect: WorldRect, _ padding: GridPadding = .none) throws -> [GridRange.Row] {
            try projection.visibleTiles(in: rect, padding: padding, within: bounds).rows
        }
        func square(_ i: ClosedRange<Int>, _ j: ClosedRange<Int>) -> [GridRange.Row] {
            j.map { GridRange.Row(j: $0, i: i) }
        }
        // Cells of 32: a screen strictly inside two cells sees those two; one that ends on a cell's edge sees
        // the cell beyond it too, since edges count.
        #expect(try rows(grid, WorldRect(minX: 1, minY: 1, maxX: 63, maxY: 63)) == square(0...1, 0...1))
        #expect(try rows(grid, WorldRect(minX: 0, minY: 0, maxX: 64, maxY: 64)) == square(-1...2, -1...2))
        #expect(try rows(grid, WorldRect(x: 40, y: 70, width: 100, height: 20)) == square(1...4, 2...2))
        // A tile two height units up reaches 32 further up the screen: the row below the screen is visible.
        #expect(try rows(grid, WorldRect(minX: 1, minY: 1, maxX: 63, maxY: 63), GridPadding(maxHeight: 2)) == square(0...1, 0...2))
        #expect(try rows(grid, WorldRect(minX: 1, minY: 1, maxX: 63, maxY: 63), GridPadding(maxHeight: 1.5)) == square(0...1, 0...2))
        #expect(try rows(grid, WorldRect(minX: 1, minY: 1, maxX: 63, maxY: 63), GridPadding(maxHeight: 4)) == square(0...1, 0...3))
        // A sprite overhanging its tile: each side on its own.
        #expect(try rows(grid, WorldRect(minX: 1, minY: 1, maxX: 63, maxY: 63), GridPadding(left: 10)) == square(0...2, 0...1))
        #expect(try rows(grid, WorldRect(minX: 1, minY: 1, maxX: 63, maxY: 63), GridPadding(right: 10)) == square(-1...1, 0...1))
        #expect(try rows(grid, WorldRect(minX: 1, minY: 1, maxX: 63, maxY: 63), GridPadding(top: 10)) == square(0...1, 0...2))
        #expect(try rows(grid, WorldRect(minX: 1, minY: 1, maxX: 63, maxY: 63), GridPadding(bottom: 10)) == square(0...1, -1...1))
        #expect(try rows(grid, WorldRect(minX: 1, minY: 1, maxX: 63, maxY: 63), GridPadding(left: 0.5, right: 0.5, top: 0.5, bottom: 0.5)) == square(0...1, 0...1))
        #expect(try rows(grid, WorldRect(minX: 1, minY: 1, maxX: 63, maxY: 63), GridPadding(left: 1, right: 1, top: 1, bottom: 1)) == square(-1...2, -1...2))
        // The box itself.
        #expect(grid.tileBounds(LatticePoint(i: 2, j: 3)) == WorldRect(minX: 64, minY: 96, maxX: 96, maxY: 128))
        #expect(grid.tileBounds(LatticePoint(i: 2, j: 3), padding: GridPadding(maxHeight: 2, left: 1, right: 2, top: 3, bottom: 4))
            == WorldRect(minX: 63, minY: 61, maxX: 98, maxY: 132))
        // A height vector that leans: the box grows on the side it leans to, and on no other.
        let right = try GridProjection(i: WorldVector(x: 32, y: 0), j: WorldVector(x: 0, y: 32), k: WorldVector(x: 5, y: 16))
        #expect(right.tileBounds(LatticePoint(i: 0, j: 0), padding: GridPadding(maxHeight: 2)) == WorldRect(minX: 0, minY: 0, maxX: 42, maxY: 64))
        let left = try GridProjection(i: WorldVector(x: 32, y: 0), j: WorldVector(x: 0, y: 32), k: WorldVector(x: -5, y: -16))
        #expect(left.tileBounds(LatticePoint(i: 0, j: 0), padding: GridPadding(maxHeight: 2)) == WorldRect(minX: -10, minY: -32, maxX: 32, maxY: 32))
        // Tiles that sink below the ground reach the other way.
        #expect(grid.tileBounds(LatticePoint(i: 0, j: 0), padding: GridPadding(maxHeight: -1)) == WorldRect(minX: 0, minY: 0, maxX: 32, maxY: 48))
        #expect(try rows(right, WorldRect(minX: 33, minY: 65, maxX: 40, maxY: 70), GridPadding(maxHeight: 2)) == square(0...1, 1...2))
        // The (48, 28) diamond: a point at the centre of tile (0, 0) touches the boxes of its four edge neighbours.
        let diamond = try CorpusProjection.diamond48x28.grid()
        #expect(diamond.tileBounds(LatticePoint(i: 0, j: 0)) == WorldRect(minX: -24, minY: 0, maxX: 24, maxY: 28))
        #expect(diamond.tileBounds(LatticePoint(i: 0, j: 0), padding: GridPadding(maxHeight: 3)) == WorldRect(minX: -24, minY: -42, maxX: 24, maxY: 28))
        let centre = try diamond.visibleTiles(in: WorldRect(x: 0, y: 14, width: 0, height: 0), within: bounds)
        #expect(Set(Self.tiles(centre)) == [LatticePoint(i: 0, j: 0), LatticePoint(i: 1, j: 0), LatticePoint(i: 0, j: 1), LatticePoint(i: -1, j: 0), LatticePoint(i: 0, j: -1)])
        #expect(centre.rows == [GridRange.Row(j: -1, i: 0...0), GridRange.Row(j: 0, i: -1...1), GridRange.Row(j: 1, i: 0...0)])
        // Half a pixel lower it is inside three boxes only.
        let lower = try diamond.visibleTiles(in: WorldRect(x: 0, y: 14.5, width: 0, height: 0), within: bounds)
        #expect(Self.tiles(lower) == [LatticePoint(i: 0, j: 0), LatticePoint(i: 1, j: 0), LatticePoint(i: 0, j: 1)])
        #expect(centre.count == 5 && lower.count == 3 && centre.contains(LatticePoint(i: -1, j: 0)) && !lower.contains(LatticePoint(i: -1, j: 0)))
        #expect(!centre.contains(LatticePoint(i: 1, j: 1)) && !centre.contains(LatticePoint(i: -1, j: 1)) && !centre.contains(LatticePoint(i: 0, j: 2)))
    }

    @Test func `E-GRID-4 a rectangle or padding that is not finite is refused`() throws {
        let grid = try CorpusProjection.orthogonal.grid()
        let names = ["rect.minX", "rect.minY", "rect.maxX", "rect.maxY", "padding.maxHeight", "padding.left", "padding.right", "padding.top", "padding.bottom"]
        for (index, name) in names.enumerated() {
            for bad in [Double.nan, .infinity, -.infinity] {
                var v: [Double] = [0, 0, 64, 64, 1, 2, 3, 4, 5]
                v[index] = bad
                let error = Self.failure { () throws(EngineError) in
                    _ = try grid.visibleTiles(
                        in: WorldRect(minX: v[0], minY: v[1], maxX: v[2], maxY: v[3]),
                        padding: GridPadding(maxHeight: v[4], left: v[5], right: v[6], top: v[7], bottom: v[8]), within: Self.map)
                }
                #expect(error == .invalidGrid(.valueNotFinite(name)), "\(name) \(bad)")
            }
        }
        let both = Self.failure { () throws(EngineError) in
            _ = try grid.visibleTiles(in: WorldRect(minX: 0, minY: .nan, maxX: .infinity, maxY: 0), within: Self.map)
        }
        #expect(both == .invalidGrid(.valueNotFinite("rect.minY")))
        #expect(EngineError.invalidGrid(.valueNotFinite("rect.minX")).description == "invalid grid: its rect.minX is not finite")
        // A width past a Double makes the far edge infinite, and is refused as that edge.
        let wide = Self.failure { () throws(EngineError) in
            _ = try grid.visibleTiles(in: WorldRect(x: 1e308, y: 0, width: 1e308, height: 1), within: Self.map)
        }
        #expect(wide == .invalidGrid(.valueNotFinite("rect.maxX")))
    }

    @Test func `E-GRID-4 control without the padding a raised tile is missing`() throws {
        let diamond = try CorpusProjection.diamond48x28.grid()
        let rect = WorldRect(x: -100, y: -60, width: 200, height: 50)
        let padding = GridPadding(maxHeight: 3, left: 6, right: 6, top: 20)
        let expected = Self.bruteForce(diamond, rect, padding, Self.map)
        #expect(Self.tiles(try diamond.visibleTiles(in: rect, padding: padding, within: Self.map)) == expected)
        // The control: the same camera culled without the padding loses tiles the padded definition holds.
        let unpadded = Self.tiles(try diamond.visibleTiles(in: rect, within: Self.map))
        #expect(unpadded != expected && unpadded.count < expected.count)
        #expect(Set(unpadded).isSubset(of: Set(expected)))
    }

    @Test func `E-GRID-4 the edges: off the map, covering it, a point, one tile, the widest map`() throws {
        for projection in try Self.projections() {
            // Far off the map on each side: nothing, and no row.
            for (x, y) in [(1e7, 0.0), (-1e7, 0), (0, 1e7), (0, -1e7)] {
                let range = try projection.visibleTiles(in: WorldRect(x: x, y: y, width: 100, height: 100), within: Self.map)
                #expect(range.rows.isEmpty && range.count == 0 && !range.contains(LatticePoint(i: 0, j: 0)))
            }
            // Covering it: every tile, one run per row.
            let all = try projection.visibleTiles(in: WorldRect(minX: -1e6, minY: -1e6, maxX: 1e6, maxY: 1e6), within: Self.map)
            #expect(all.rows == Self.map.j.map { GridRange.Row(j: $0, i: Self.map.i) } && all.count == 24 * 24)
            // A map of one tile is seen or not.
            let one = GridBounds(i: 5...5, j: 7...7)
            let box = projection.tileBounds(LatticePoint(i: 5, j: 7))
            let corner = WorldRect(minX: box.maxX, minY: box.maxY, maxX: box.maxX + 10, maxY: box.maxY + 10)
            #expect(try projection.visibleTiles(in: corner, within: one).rows == [GridRange.Row(j: 7, i: 5...5)])
            let past = WorldRect(minX: box.maxX + 0.001, minY: box.minY, maxX: box.maxX + 10, maxY: box.maxY)
            #expect(try projection.visibleTiles(in: past, within: one).rows.isEmpty)
            let before = WorldRect(minX: box.minX - 10, minY: box.minY, maxX: box.minX - 0.001, maxY: box.maxY)
            #expect(try projection.visibleTiles(in: before, within: one).rows.isEmpty)
            let above = WorldRect(minX: box.minX, minY: box.minY - 10, maxX: box.maxX, maxY: box.minY - 0.001)
            #expect(try projection.visibleTiles(in: above, within: one).rows.isEmpty)
            let below = WorldRect(minX: box.minX, minY: box.maxY + 0.001, maxX: box.maxX, maxY: box.maxY + 10)
            #expect(try projection.visibleTiles(in: below, within: one).rows.isEmpty)
            // Each edge of the box, touched exactly, counts.
            for touching in [
                WorldRect(minX: box.minX - 10, minY: box.minY, maxX: box.minX, maxY: box.maxY),
                WorldRect(minX: box.maxX, minY: box.minY, maxX: box.maxX + 10, maxY: box.maxY),
                WorldRect(minX: box.minX, minY: box.minY - 10, maxX: box.maxX, maxY: box.minY),
                WorldRect(minX: box.minX, minY: box.maxY, maxX: box.maxX, maxY: box.maxY + 10),
            ] {
                #expect(try projection.visibleTiles(in: touching, within: one).count == 1)
                #expect(box.intersects(touching) && touching.intersects(box))
            }
            #expect(!box.intersects(past) && !box.intersects(before) && !box.intersects(above) && !box.intersects(below))
            #expect(!past.intersects(box) && !before.intersects(box) && !above.intersects(box) && !below.intersects(box))
        }
        // The widest map there is: the ends are clamped, and the search still finds the four cells.
        let widest = GridBounds(i: Int.min...Int.max, j: Int.min...Int.max)
        #expect(widest.i == -GridBounds.limit...GridBounds.limit && widest.j == -GridBounds.limit...GridBounds.limit)
        #expect(GridBounds.limit == 4_503_599_627_370_496)
        #expect(GridBounds(i: 3...9, j: -2...2).i == 3...9 && GridBounds(i: 3...9, j: -2...2).j == -2...2)
        #expect(GridBounds(i: Int.max - 1...Int.max, j: Int.min...Int.min + 1) == GridBounds(i: GridBounds.limit...GridBounds.limit, j: -GridBounds.limit ... -GridBounds.limit))
        let grid = try CorpusProjection.orthogonal.grid()
        let range = try grid.visibleTiles(in: WorldRect(minX: 1, minY: 1, maxX: 63, maxY: 63), within: widest)
        #expect(range.rows == [GridRange.Row(j: 0, i: 0...1), GridRange.Row(j: 1, i: 0...1)])
        // Coordinates whose products overflow give no row to look at, and no trap.
        let huge = try GridProjection(i: WorldVector(x: 1e150, y: 1e150), j: WorldVector(x: 1e150, y: -1e150))
        #expect(try huge.visibleTiles(in: WorldRect(minX: 1e200, minY: 1e200, maxX: 1e200, maxY: 1e200), within: Self.map).rows.isEmpty)
        #expect(Self.bruteForce(huge, WorldRect(minX: 1e200, minY: 1e200, maxX: 1e200, maxY: 1e200), .none, Self.map).isEmpty)
        // A row estimate that is not a number, on a map of one row: the row is looked at and found empty.
        #expect(try huge.visibleTiles(in: WorldRect(minX: 1e200, minY: 1e200, maxX: 1e200, maxY: 1e200), within: GridBounds(i: 0...3, j: 0...0)).rows.isEmpty)
    }

    @Test func `E-GRID-4 a finite rectangle whose corner row is not a number still covers every row`() throws {
        // On the (48, 28) diamond a corner's row is (24y - 14x) / 672. At (-1.5e308, -1.5e308) both products
        // overflow and the row is -inf - (-inf), not a number, though all four edges are finite. That row is
        // dropped from the corners' least and greatest, as each corner's row is folded in on its own; the other
        // corners still give every row of the map.
        let diamond = try CorpusProjection.diamond48x28.grid()
        let rect = WorldRect(minX: -1.5e308, minY: -1.5e308, maxX: 100, maxY: 100)
        let bounds = GridBounds(i: 0...3, j: 0...3)
        #expect(diamond.gridPoint(at: WorldPoint(x: rect.minX - 24, y: rect.minY - 28)).j.isNaN)
        let range = try diamond.visibleTiles(in: rect, within: bounds)
        let expected = Self.bruteForce(diamond, rect, .none, bounds)
        #expect(Self.tiles(range) == expected)
        #expect(Set(range.rows.map(\.j)) == Set(expected.map(\.j)) && range.rows.count > 1)
        // The same from the other corner that feeds both ends: on a diamond whose i falls, the row is
        // (24y + 14x) / 672 and the corner (maxX, minY) is the one that is not a number. Folded as a pair with
        // its neighbour, it would lose the greatest row.
        let falling = try GridProjection(i: WorldVector(x: 24, y: -14), j: WorldVector(x: 24, y: 14), k: WorldVector(x: 0, y: -14))
        let other = WorldRect(minX: -100, minY: -1.5e308, maxX: 1.5e308, maxY: 100)
        #expect(falling.gridPoint(at: WorldPoint(x: other.maxX, y: other.minY)).j.isNaN)
        let seen = try falling.visibleTiles(in: other, within: bounds)
        let truth = Self.bruteForce(falling, other, .none, bounds)
        #expect(Self.tiles(seen) == truth && truth.count > 1)
        #expect(Set(seen.rows.map(\.j)) == Set(truth.map(\.j)))
    }

    @Test func `E-GRID-4 the two searches at their ends`() {
        let range = -3...5
        #expect(GridProjection.clamped(.nan, to: range) == -3)
        #expect(GridProjection.clamped(.infinity, to: range) == 5 && GridProjection.clamped(-.infinity, to: range) == -3)
        #expect(GridProjection.clamped(5, to: range) == 5 && GridProjection.clamped(5.5, to: range) == 5 && GridProjection.clamped(4.9, to: range) == 4)
        #expect(GridProjection.clamped(-3, to: range) == -3 && GridProjection.clamped(-2.5, to: range) == -2 && GridProjection.clamped(-9, to: range) == -3)
        #expect(GridProjection.clamped(0, to: range) == 0 && GridProjection.clamped(1e300, to: range) == 5)
        // The first index at which a rising predicate holds; one past the end when it never does.
        for threshold in -4...7 {
            let found = GridProjection.first(in: range) { $0 >= threshold }
            #expect(found == min(max(threshold, -3), 6), "\(threshold)")
        }
        #expect(GridProjection.first(in: 2...2) { _ in true } == 2 && GridProjection.first(in: 2...2) { _ in false } == 3)
        // It asks about the range only, and about no index twice as often as a halving needs.
        var asked = [Int]()
        _ = GridProjection.first(in: 0...1023) { index in
            asked.append(index)
            return index >= 700
        }
        #expect(asked.count <= 11 && asked.allSatisfy { (0...1023).contains($0) })
    }

    @Test func `E-GRID-4 a larger camera or more padding never loses a tile`() throws {
        var random = SplitMix64(seed: 0x6704_0003)
        let projections = try Self.projections()
        for index in 0..<1000 {
            let projection = projections[index % 3]
            let rect = Self.camera(&random, projection, whole: false)
            let padding = Self.padding(&random)
            let range = try projection.visibleTiles(in: rect, padding: padding, within: Self.map)
            let grown = WorldRect(
                minX: rect.minX - Self.real(&random, 0...50), minY: rect.minY - Self.real(&random, 0...50),
                maxX: rect.maxX + Self.real(&random, 0...50), maxY: rect.maxY + Self.real(&random, 0...50))
            let more = GridPadding(
                maxHeight: padding.maxHeight + 1, left: padding.left + 3, right: padding.right + 3, top: padding.top + 3, bottom: padding.bottom + 3)
            let larger = try projection.visibleTiles(in: grown, padding: padding, within: Self.map)
            let padded = try projection.visibleTiles(in: rect, padding: more, within: Self.map)
            let tiles = Self.tiles(range)
            #expect(tiles.allSatisfy { larger.contains($0) } && tiles.allSatisfy { padded.contains($0) })
            #expect(larger.count >= range.count && padded.count >= range.count)
            // `count` and `contains` say what `rows` say.
            #expect(range.count == tiles.count && tiles.allSatisfy { range.contains($0) })
            let outside = LatticePoint(i: Self.map.i.upperBound + 1, j: 0)
            #expect(!range.contains(outside))
            // A smaller map sees the part of the range that lies in it.
            let part = GridBounds(i: 0...9, j: 2...11)
            #expect(Self.tiles(try projection.visibleTiles(in: rect, padding: padding, within: part)) == tiles.filter { part.i.contains($0.i) && part.j.contains($0.j) })
        }
        #expect(GridRange().rows.isEmpty && GridRange().count == 0 && GridPadding.none == GridPadding(maxHeight: 0, left: 0, right: 0, top: 0, bottom: 0))
    }

    @Test func `E-GRID-4 Perf the tiles a fixed camera shows on each test projection`() throws {
        // A 390 by 844 screen over the middle of a 64 by 64 map, tiles up to three units high and sprites
        // overhanging by a tile: a looser range draws more tiles than these.
        let bounds = GridBounds(i: 0...63, j: 0...63)
        let padding = GridPadding(maxHeight: 3, left: 24, right: 24, top: 48)
        for (name, projection) in zip(CorpusProjection.allCases.map(\.rawValue), try Self.projections()) {
            let centre = projection.worldPoint(of: GridPoint(i: 32, j: 32))
            let rect = WorldRect(x: centre.x - 195, y: centre.y - 422, width: 390, height: 844)
            let range = try projection.visibleTiles(in: rect, padding: padding, within: bounds)
            #expect(Self.tiles(range) == Self.bruteForce(projection, rect, padding, bounds))
            print("PERF grid.range.tiles.\(name) \(range.count) tiles count")
        }
    }
}
