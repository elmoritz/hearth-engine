import HearthHarness
import Testing

@testable import HearthEngine

/// Boxes that intersect (E-SORT-10): the rule, its limit, and a mover climbing a stair box that spans two levels
/// between the ground and a terrace (the tower defence's EngineNeeds N1).
struct BoxSortStairTests {
    typealias Box = BoxOracle.Box
    typealias Projection = BoxOracle.Projection

    /// The three test projections and the 2:1 diamond with a quarter-tile step, which weighs height half as much.
    static let projections = Projection.corpus + [Projection.quarterStep]

    /// The scene's boxes in hundredths, absolute: the stair, the terrace, the hut on it, the hut beside the foot.
    static let stair = Box.tiles(2, 4, 0, size: (1, 2), height: 2)
    static let terrace = Box.tiles(1, 1, 0, size: (3, 3), height: 2)
    static let hutOnTerrace = Box.tiles(1, 1, 2, size: (1, 1), height: 1)
    static let hutAtFoot = Box.tiles(3, 5, 0, size: (1, 1), height: 1)

    /// The height of the step under the mover's centre at `j` hundredths: the ground from j 6 (the foot's edge
    /// itself), the lower step on [5, 6), the upper step and the terrace below 5.
    static func base(_ j: Int) -> Int {
        j >= 600 ? 0 : j >= 500 ? 1 : 2
    }

    /// The mover, 0.4 by 0.4 by `height` tiles, its centre at i 2.5 and j `j` hundredths on its step.
    static func mover(_ j: Int, height: Int = 100, base: Int? = nil) -> Box {
        let floor = (base ?? Self.base(j)) * 100
        return Box(min: [230, j - 20, floor], max: [270, j + 20, floor + height])
    }

    /// The sprites, keyed against the true order: the terrace last by key, the mover first of all.
    static func sprites(moverAt j: Int) -> [Sprite] {
        var walker = OrderTests.sprite(4, SpriteOrder(depth: -100, id: 5))
        walker.grid = GridPoint(i: 2.5, j: Double(j) / 100, h: Double(Self.base(j)))
        walker.box = SortBox(min: GridPoint(i: -0.2, j: -0.2, h: 0), max: GridPoint(i: 0.2, j: 0.2, h: 1))
        return [
            BoxSortTests.sprite(0, Self.stair, SpriteOrder(depth: 7, id: 1)), BoxSortTests.sprite(1, Self.terrace, SpriteOrder(depth: 9, id: 2)),
            BoxSortTests.sprite(2, Self.hutOnTerrace, SpriteOrder(depth: 8, id: 3)), BoxSortTests.sprite(3, Self.hutAtFoot, SpriteOrder(depth: 6, id: 4)),
            walker,
        ]
    }

    static func boxes(moverAt j: Int) -> [Box] {
        [Self.stair, Self.terrace, Self.hutOnTerrace, Self.hutAtFoot, Self.mover(j)]
    }

    static func shareArea(_ a: Box, _ b: Box, _ projection: Projection) -> Bool {
        BoxOracle.shareArea(BoxOracle.hull(a.corners(projection)), BoxOracle.hull(b.corners(projection)))
    }

    // MARK: happy

    @Test func `E-SORT-10 a mover climbing a two-level stair is in order at every step`() throws {
        for projection in Self.projections {
            let grid = try projection.engine()
            var (overStair, overTerrace, judged) = (0, 0, 0)
            for j in stride(from: 700, through: 300, by: -1) {
                let result = try SpriteOrder.sorted(of: Self.sprites(moverAt: j), projection: grid)
                var place = [Int](repeating: 0, count: 5)
                for (position, index) in result.order.enumerated() { place[index] = position }
                let boxes = Self.boxes(moverAt: j)
                // In front of the stair and the terrace wherever they share area on screen.
                for (index, name) in [(0, "stair"), (1, "terrace")] where Self.shareArea(boxes[4], boxes[index], projection) {
                    #expect(place[4] > place[index], "\(projection) j \(j): the mover behind the \(name)")
                    if index == 0 { overStair += 1 } else { overTerrace += 1 }
                }
                // Every pair that does not intersect as the brute force says.
                for a in boxes.indices {
                    for b in boxes.indices where b > a && !boxes[a].intersects(boxes[b]) {
                        switch BoxOracle.verdict(boxes[a], boxes[b], projection) {
                        case .firstInFront: #expect(place[a] > place[b], "\(projection) j \(j): \(a) \(b)"); judged += 1
                        case .secondInFront: #expect(place[b] > place[a], "\(projection) j \(j): \(a) \(b)"); judged += 1
                        case .apart: break
                        case .undecided: Issue.record("\(projection) j \(j): \(a) \(b) undecided")
                        }
                    }
                }
                #expect(result.cycles.isEmpty, "\(projection) j \(j)")
            }
            // The walk passes over both on every projection.
            #expect(overStair > 200 && overTerrace > 50 && judged > 1000, "\(projection): \(overStair) \(overTerrace) \(judged)")
        }
    }

    @Test func `E-SORT-10 one deciding axis orders intersecting boxes`() throws {
        // The challenge's case: on the quarter-step diamond the mover's centre at j 6.1 is shallower than the
        // stair's, but the stair's centre lies below the mover's range along j, and nothing says otherwise.
        let grid = try Projection.quarterStep.engine()
        let view = BoxSort.View(grid)
        let mover = BoxSortTests.extent(Self.mover(610))
        let stair = BoxSortTests.extent(Self.stair)
        #expect((view.direction * mover.centre).sum() < (view.direction * stair.centre).sum())
        #expect(BoxSort.relation(mover, stair, view: view) == .inFront)
        #expect(BoxSort.relation(stair, mover, view: view) == .behind)
        // An axis seen edge-on decides nothing: apart in their centres along i alone, two boxes are ordered by i
        // on a diamond and unrelated on the orthogonal grid, where i is across the view.
        let left = BoxSort.Extent(min: SIMD3(0, 0, 0), max: SIMD3(2, 1, 1))
        let right = BoxSort.Extent(min: SIMD3(1.5, 0, 0), max: SIMD3(3, 1, 1))
        #expect(BoxSort.relation(left, right, view: BoxSort.View(try CorpusProjection.diamond2to1.grid())) == .behind)
        #expect(BoxSort.relation(left, right, view: BoxSort.View(try CorpusProjection.orthogonal.grid())) == .none)
    }

    // MARK: unhappy

    @Test func `E-SORT-10 intersecting boxes with centres at one depth fall back to the key`() throws {
        let grid = try Projection(.diamond48x28).engine()
        let outer = Box.tiles(0, 0, 0, size: (2, 2), height: 2)
        let inner = Box(min: [50, 50, 0], max: [150, 150, 200])
        #expect(try BoxSortTests.relation(outer, inner, Projection(.diamond48x28)) == .none)
        for (first, second) in [(1, 2), (2, 1)] {
            let sprites = [BoxSortTests.sprite(0, outer, SpriteOrder(depth: 0, id: first)), BoxSortTests.sprite(1, inner, SpriteOrder(depth: 0, id: second))]
            let result = try SpriteOrder.sorted(of: sprites, projection: grid)
            #expect(result.order == (first < second ? [0, 1] : [1, 0]) && result.pairTests == 1)
        }
    }

    @Test func `E-SORT-10 axes that disagree fall to the centre depth`() throws {
        // The recorded limit: a mover half a level tall at the stair's foot. Along j the stair comes first,
        // along h the mover (the stair's centre is above its top): the centres decide, and the stair's is deeper.
        let view = BoxSort.View(try Projection(.diamond48x28).engine())
        let short = BoxSortTests.extent(Self.mover(610, height: 50, base: 0))
        let stair = BoxSortTests.extent(Self.stair)
        #expect(BoxSort.relation(short, stair, view: view) == .behind)
        // A level tall it is in front: h decides nothing and j does.
        #expect(BoxSort.relation(BoxSortTests.extent(Self.mover(610)), stair, view: view) == .inFront)
    }

    @Test func `E-SORT-10 no cycle on the stair walk`() throws {
        for projection in Self.projections {
            let grid = try projection.engine()
            for j in stride(from: 700, through: 300, by: -1) {
                #expect(try SpriteOrder.sorted(of: Self.sprites(moverAt: j), projection: grid).cycles.isEmpty, "\(projection) j \(j)")
            }
        }
    }

    // MARK: edge

    @Test func `E-SORT-10 at the foot, on each step edge and at the top the mover is in front`() throws {
        for projection in Self.projections {
            let view = BoxSort.View(try projection.engine())
            var shown = 0
            for edge in [620, 600, 520, 500, 420, 400, 380] {
                for j in [edge - 1, edge, edge + 1] {
                    let mover = Self.mover(j)
                    for other in [Self.stair, Self.terrace] where Self.shareArea(mover, other, projection) {
                        #expect(BoxSort.relation(BoxSortTests.extent(mover), BoxSortTests.extent(other), view: view) == .inFront, "\(projection) j \(j)")
                        shown += 1
                    }
                }
            }
            #expect(shown > 12, "\(projection)")
        }
        // The base at each edge: the foot's edge is the ground, each step's far edge the step above.
        #expect([Self.base(601), Self.base(600), Self.base(599), Self.base(500), Self.base(499), Self.base(400), Self.base(399)] == [0, 0, 1, 1, 2, 2, 2])
    }

    @Test func `E-SORT-10 a box wholly inside another`() throws {
        let view = BoxSort.View(try CorpusProjection.diamond2to1.grid())
        let outer = BoxSort.Extent(min: SIMD3(0, 0, 0), max: SIMD3(4, 4, 4))
        // Nearer the outer box's front corner: its centre is the deeper.
        let near = BoxSort.Extent(min: SIMD3(2.5, 2.5, 2.5), max: SIMD3(3.5, 3.5, 3.5))
        #expect(BoxSort.relation(near, outer, view: view) == .inFront)
        let far = BoxSort.Extent(min: SIMD3(0.5, 0.5, 0.5), max: SIMD3(1.5, 1.5, 1.5))
        #expect(BoxSort.relation(far, outer, view: view) == .behind)
        // At the same centre: unrelated.
        let middle = BoxSort.Extent(min: SIMD3(1, 1, 1), max: SIMD3(3, 3, 3))
        #expect(BoxSort.relation(middle, outer, view: view) == .none)
    }

    @Test func `E-SORT-10 the intersecting rule is antisymmetric`() throws {
        var random = SplitMix64(seed: 0x10A5)
        for projection in Self.projections {
            let view = BoxSort.View(try projection.engine())
            var counts = [BoxSort.Relation: Int]()
            for _ in 0..<1000 {
                // Two boxes that share volume: the second's corner inside the first.
                let low = SIMD3((0..<3).map { _ in Double(Int.random(in: 0...200, using: &random)) / 100 })
                let size = SIMD3((0..<3).map { _ in Double(Int.random(in: 50...300, using: &random)) / 100 })
                var a = BoxSort.Extent(min: low, max: low + size)
                let corner = SIMD3((0..<3).map { axis in low[axis] + Double(Int.random(in: 1...Int(size[axis] * 100) - 1, using: &random)) / 100 })
                let other = SIMD3((0..<3).map { _ in Double(Int.random(in: 10...300, using: &random)) / 100 })
                var b = BoxSort.Extent(min: corner, max: corner + other)
                if Bool.random(using: &random) { swap(&a, &b) }
                let forward = BoxSort.relation(a, b, view: view)
                let backward = BoxSort.relation(b, a, view: view)
                let mirrored: BoxSort.Relation = forward == .behind ? .inFront : forward == .inFront ? .behind : .none
                #expect(backward == mirrored, "\(projection): \(a) \(b)")
                counts[forward, default: 0] += 1
            }
            #expect(counts[.behind, default: 0] > 100 && counts[.inFront, default: 0] > 100, "\(projection): \(counts)")
        }
    }
}
