import HearthHarness
import Testing

@testable import HearthEngine

/// Boxes that touch where the consumer's numbers are decimals (E-SORT-3, E-SORT-12; HE-144's review): a box 0.4
/// wide at 1.28 ends at 1.6800000000000002, past a box that starts at 1.68. The two touch, so they are apart and
/// the separation orders them, as it does where the sums are exact. And the limit E-SORT-12 states for boxes of
/// two sizes, pinned by a constructed ring.
struct BoxSortTouchTests {
    typealias Box = BoxOracle.Box
    typealias Projection = BoxOracle.Projection

    static let diamond = BoxSortCrowdTests.diamond

    /// The review's pair, of one size (0.4 by 0.4 by 1): `rear` ends along `i` where `front` starts, and stands
    /// higher, so its centre is the deeper.
    static let rear = Box(min: [128, 190, 66], max: [168, 230, 166])
    static let front = Box(min: [168, 176, 40], max: [208, 216, 140])

    /// Whether the two boxes share volume as the engine adds them up: on every axis each starts strictly before
    /// the other ends.
    static func overlapInDoubles(_ a: Box, _ b: Box) -> Bool {
        let (x, y) = (BoxSortTests.extent(a), BoxSortTests.extent(b))
        return (0..<3).allSatisfy { x.max[$0] > y.min[$0] && y.max[$0] > x.min[$0] }
    }

    /// Whether the outlines of the two boxes on screen end at one line of an axis's image, exactly, in integers:
    /// along the screen normal of `i`, `j` or `k` one outline stops where the other starts. Such a pair shares
    /// no area there, and whether the engine's sums say so too is a matter of their last bit.
    static func outlinesAbut(_ a: Box, _ b: Box, _ projection: Projection) -> Bool {
        let (ca, cb) = (a.corners(projection), b.corners(projection))
        return [projection.i, projection.j, projection.k].contains { axis in
            guard axis.x != 0 || axis.y != 0 else { return false }
            let along = { (corner: (x: Int, y: Int)) in axis.x * corner.y - axis.y * corner.x }
            let (fa, fb) = (ca.map(along), cb.map(along))
            return fa.max()! == fb.min()! || fb.max()! == fa.min()!
        }
    }

    /// `count` boxes 0.4 by 0.4 by 1 near one place, on a lattice of 0.04 tiles, up to 0.48 apart along `i` and
    /// `j`: many pairs touch (0.4 apart), and most places are no binary fractions.
    static func decimalMovers(_ count: Int, using random: inout SplitMix64) -> [Box] {
        let middle = [Int.random(in: 20...470, using: &random), Int.random(in: 20...470, using: &random), Int.random(in: 15...75, using: &random)]
        return (0..<count).map { _ in
            let low = [middle[0] + Int.random(in: -12...12, using: &random), middle[1] + Int.random(in: -12...12, using: &random), middle[2] + Int.random(in: -13...13, using: &random)].map { $0 * 4 }
            return Box(min: low, max: [low[0] + 40, low[1] + 40, low[2] + 100])
        }
    }

    // MARK: happy

    @Test func `E-SORT-12 boxes of one size touching in hundredths of a tile are apart and in the brute force's order`() throws {
        let grid = try Self.diamond.engine()
        let view = BoxSort.View(grid)
        // The pair: it touches in integers, the brute force sees the rear box hidden, and the engine's sums overlap.
        #expect(!Self.rear.intersects(Self.front) && BoxOracle.verdict(Self.rear, Self.front, Self.diamond) == .secondInFront)
        #expect(Self.overlapInDoubles(Self.rear, Self.front))
        #expect(BoxSortTests.extent(Self.rear).size == BoxSortTests.extent(Self.front).size)
        #expect(BoxSortCrowdTests.depth(Self.rear, Self.diamond) > BoxSortCrowdTests.depth(Self.front, Self.diamond))
        #expect(BoxSort.judge(BoxSortTests.extent(Self.rear), BoxSortTests.extent(Self.front), view: view) == (.behind, true))
        #expect(BoxSort.judge(BoxSortTests.extent(Self.front), BoxSortTests.extent(Self.rear), view: view) == (.inFront, true))
        for depths: [Float] in [[0, 1], [1, 0]] {
            let sprites = [Self.rear, Self.front].enumerated().map { index, box in BoxSortTests.sprite(index, box, BoxSortCrowdTests.key(depths[index], index)) }
            let result = try SpriteOrder.sorted(of: sprites, projection: grid)
            #expect(result.order == [0, 1] && result.cycles.isEmpty && result.pairTests == 1, "\(depths)")
        }
    }

    @Test func `E-SORT-12 1000 seeded pairs of one size touching in hundredths are ordered as the brute force says`() throws {
        for projection in Projection.corpus {
            let grid = try projection.engine()
            let view = BoxSort.View(grid)
            var random = SplitMix64(seed: 0x70C4)
            var (judged, lastBit, againstCentres) = (0, 0, 0)
            for seed in 0..<1000 {
                let size = (0..<3).map { _ in Int.random(in: 1...150, using: &random) }
                let low = (0..<3).map { _ in Int.random(in: 0...2000, using: &random) }
                let first = Box(min: low, max: (0..<3).map { low[$0] + size[$0] })
                // The second box: the size away along one axis, either way, and less than the size on the others.
                let axis = Int.random(in: 0..<3, using: &random)
                var offset = (0..<3).map { Int.random(in: (1 - size[$0])..<size[$0], using: &random) }
                offset[axis] = Bool.random(using: &random) ? size[axis] : -size[axis]
                let second = BoxSortCrowdTests.moved(first, by: offset)
                #expect(!first.intersects(second), "\(projection) seed \(seed)")
                let expected: BoxSort.Relation
                switch BoxOracle.verdict(first, second, projection) {
                case .firstInFront: expected = .inFront
                case .secondInFront: expected = .behind
                case .apart, .undecided: continue
                }
                let found = BoxSort.judge(BoxSortTests.extent(first), BoxSortTests.extent(second), view: view)
                #expect(found == (expected, true), "\(projection) seed \(seed): \(first) \(second)")
                // Keyed against the order, so the key cannot be what put them right.
                let keys: [Float] = expected == .behind ? [1, 0] : [0, 1]
                let sprites = [first, second].enumerated().map { index, box in BoxSortTests.sprite(index, box, BoxSortCrowdTests.key(keys[index], index)) }
                let result = try SpriteOrder.sorted(of: sprites, projection: grid)
                #expect(result.order == (expected == .behind ? [0, 1] : [1, 0]) && result.cycles.isEmpty, "\(projection) seed \(seed): \(first) \(second)")
                judged += 1
                if Self.overlapInDoubles(first, second) {
                    lastBit += 1
                    // Where the centres would have said the opposite.
                    let (da, db) = (BoxSortCrowdTests.depth(first, projection), BoxSortCrowdTests.depth(second, projection))
                    if (da < db) != (expected == .behind) { againstCentres += 1 }
                }
            }
            #expect(judged > 300 && lastBit > 30 && againstCentres > 3, "\(projection): \(judged) judged, \(lastBit) past each other by the last bit, \(againstCentres) of them against the centres")
        }
    }

    @Test func `E-SORT-12 movers in hundredths of a tile among boxes report the brute force's cycles and keep every occlusion`() throws {
        for projection in Projection.corpus {
            let view = BoxSort.View(try projection.engine())
            var (judged, lastBit, grazing) = (0, 0, 0)
            for seed in 0..<1000 {
                var random = SplitMix64(seed: 0xDEC1_0000 + UInt64(seed))
                let boxes = BoxOracle.boxes(seed: 0xB0C5_0000 + UInt64(seed), count: 8) + Self.decimalMovers(8, using: &random)
                let sprites = boxes.enumerated().map { index, box in
                    BoxSortTests.sprite(index, box, BoxSortCrowdTests.key(Float(Int.random(in: -50...50, using: &random)), index))
                }
                // Not held here: a scene with a pair whose outlines only touch on screen and which the engine
                // relates all the same, by the last bit of the outline's sums. The brute force has no edge
                // there, so its cycles are not the engine's. That is the outline's rounding, not the boxes'.
                let extents = boxes.map(BoxSortTests.extent)
                let grazes = boxes.indices.contains { a in
                    boxes.indices.contains { b in
                        b > a && Self.outlinesAbut(boxes[a], boxes[b], projection) && BoxSort.relation(extents[a], extents[b], view: view) != .none
                    }
                }
                if grazes {
                    grazing += 1
                    continue
                }
                judged += try BoxSortCrowdTests.audit(boxes, sprites, projection, "\(projection) seed \(seed)").judged
                for a in boxes.indices {
                    for b in boxes.indices where b > a && !boxes[a].intersects(boxes[b]) && Self.overlapInDoubles(boxes[a], boxes[b]) { lastBit += 1 }
                }
            }
            // On a lattice outlines end on one line often: about a fifth of the scenes hold such a pair.
            #expect(judged > 5000 && lastBit > 100 && grazing < 250,"\(projection): \(judged) pairs, \(lastBit) touching and past each other by the last bit, \(grazing) scenes left out")
        }
    }

    @Test func `E-SORT-3 a box standing at a decimal height on a slab is in front of it`() throws {
        // The slab's top is 0.1 + 0.2, the last bit above the 0.3 the box stands at. The box is the lower along i
        // and j and its centre the shallower: taken as standing in the slab, it would be drawn behind it.
        let slab = BoxSort.Extent(SortBox(footprintI: 2, footprintJ: 2, height: 0.2), at: GridPoint(i: 0, j: 0, h: 0.1))
        let box = BoxSort.Extent(SortBox(footprintI: 0.6, footprintJ: 0.6, height: 1), at: GridPoint(i: 0, j: 0, h: 0.3))
        #expect(slab.max.z > box.min.z)
        for projection in [Self.diamond, Projection(.diamond2to1)] {
            let view = BoxSort.View(try projection.engine())
            #expect((view.direction * box.centre).sum() < (view.direction * slab.centre).sum(), "\(projection)")
            #expect(BoxSort.judge(slab, box, view: view) == (.behind, true), "\(projection)")
            #expect(BoxSort.judge(box, slab, view: view) == (.inFront, true), "\(projection)")
        }
        // A flat road at that height under the box: behind it, as where the sums are exact.
        let road = BoxSort.Extent(SortBox(footprintI: 2, footprintJ: 2, height: 0), at: GridPoint(i: 0, j: 0, h: 0.1 + 0.2))
        let view = BoxSort.View(try Self.diamond.engine())
        #expect(road.min.z > box.min.z && road.max.z == road.min.z)
        #expect(BoxSort.judge(road, box, view: view) == (.behind, true))
        // Two flat roads at 0.3 and at 0.1 + 0.2 lie in one plane: it separates neither from the other.
        let other = BoxSort.Extent(SortBox(footprintI: 2, footprintJ: 2, height: 0), at: GridPoint(i: 1, j: 0, h: 0.3))
        #expect(BoxSort.judge(road, other, view: view) == (.behind, false))
        #expect(BoxSort.judge(other, road, view: view) == (.inFront, false))
    }

    // MARK: unhappy

    @Test func `E-SORT-12 a ring of two occlusions through a mover standing in a stair draws the mover first unreported`() throws {
        // The limit the row states. A stair, a mover sunk a tenth into its top, and a pillar: the mover is in
        // front of the stair (E-SORT-10's rule, two sizes), behind the pillar (it ends along j where the pillar
        // starts) and the pillar behind the stair (along i). The two occlusions are kept, so the ring gives way
        // where the mover stands in the stair: the mover is drawn before its stair, and nothing is reported.
        let grid = try Self.diamond.engine()
        let stair = Box.tiles(1, 0, 0, size: (2, 3), height: 1)
        let mover = Box(min: [90, 60, 90], max: [130, 100, 190])
        let pillar = Box.tiles(0, 1, 0, size: (1, 1), height: 3)
        let view = BoxSort.View(grid)
        let (s, m, p) = (BoxSortTests.extent(stair), BoxSortTests.extent(mover), BoxSortTests.extent(pillar))
        #expect(stair.intersects(mover) && !mover.intersects(pillar) && !pillar.intersects(stair))
        #expect(BoxSort.judge(s, m, view: view) == (.behind, false))
        #expect(BoxSort.judge(m, p, view: view) == (.behind, true) && BoxOracle.verdict(mover, pillar, Self.diamond) == .secondInFront)
        #expect(BoxSort.judge(p, s, view: view) == (.behind, true) && BoxOracle.verdict(pillar, stair, Self.diamond) == .secondInFront)
        for depths: [Float] in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [2, 0, 1], [1, 2, 0], [2, 1, 0]] {
            let sprites = [stair, mover, pillar].enumerated().map { index, box in BoxSortTests.sprite(index, box, BoxSortCrowdTests.key(depths[index], index + 1)) }
            let result = try SpriteOrder.sorted(of: sprites, projection: grid)
            #expect(result.order == [1, 2, 0] && result.cycles.isEmpty && result.pairTests == 3, "\(depths)")
            #expect(try BoxSortTests.plan(FrameDescription(sprites: sprites, projection: grid)).sortCycles.isEmpty, "\(depths)")
        }
        // Without the pillar there is no ring, and the mover is drawn after its stair whatever the keys say.
        for depths: [Float] in [[0, 1], [1, 0]] {
            let sprites = [stair, mover].enumerated().map { index, box in BoxSortTests.sprite(index, box, BoxSortCrowdTests.key(depths[index], index + 1)) }
            #expect(try SpriteOrder.sorted(of: sprites, projection: grid).order == [0, 1], "\(depths)")
        }
    }

    // MARK: edge

    @Test func `E-SORT-3 touching reaches four units in the last place of the largest coordinate and no further`() throws {
        let view = BoxSort.View(try Self.diamond.engine())
        let ulp = Double.ulpOfOne
        /// Two cubes given as one size: `a` from `aMin` along `i` and 0.8 higher, ending `steps` units in the
        /// last place of 1 past `edge`, where `b` starts; `b` ends at `bMax`. Apart, `a` is behind; standing in
        /// `b`, the centres put it in front.
        func pair(_ steps: Double, edge: Double = 1, aMin: Double = 0, bMax: Double = 2) -> (BoxSort.Extent, BoxSort.Extent) {
            var a = BoxSort.Extent(min: SIMD3(aMin, 0, 0.8), max: SIMD3(edge + steps * ulp, 1, 1.8))
            var b = BoxSort.Extent(min: SIMD3(edge, 0, 0), max: SIMD3(bMax, 1, 1))
            a.size = SIMD3(1, 1, 1)
            b.size = SIMD3(1, 1, 1)
            return (a, b)
        }
        func check(_ steps: Double, apart: Bool, edge: Double = 1, aMin: Double = 0, bMax: Double = 2, centres: BoxSort.Relation = .inFront, _ note: String) {
            let (a, b) = pair(steps, edge: edge, aMin: aMin, bMax: bMax)
            let expected: BoxSort.Relation = apart ? .behind : centres
            #expect(a.max.x - b.min.x == steps * ulp, "\(note)")
            #expect(BoxSort.judge(a, b, view: view) == (expected, apart), "\(note)")
            #expect(BoxSort.judge(b, a, view: view) == (expected == .behind ? .inFront : .behind, apart), "\(note)")
        }
        // The largest coordinate is 2: eight units in the last place of 1.
        check(0, apart: true, "touching")
        check(-4, apart: true, "clear")
        check(1, apart: true, "one past")
        check(8, apart: true, "eight past")
        check(9, apart: false, "nine past")
        // It is the far end of the second box: with 1.5 there, six.
        check(6, apart: true, bMax: 1.5, "six past, to 1.5")
        check(7, apart: false, bMax: 1.5, "seven past, to 1.5")
        // And the near end of the first: from -4, sixteen. So long a box has the shallower centre.
        check(16, apart: true, aMin: -4, "sixteen past, from -4")
        check(17, apart: false, aMin: -4, centres: .behind, "seventeen past, from -4")
        // Below zero the largest coordinate is the first box's start, -3.5: fourteen, and the next number is
        // sixteen past.
        check(14, apart: true, edge: -3, aMin: -3.5, bMax: -2, "fourteen past -3")
        check(16, apart: false, edge: -3, aMin: -3.5, bMax: -2, "sixteen past -3")
        // A hundredth of a tile is far outside it at any place a scene has.
        for place in [0.0, 1, 100, 10_000] {
            let a = BoxSort.Extent(min: SIMD3(place, 0, 0.8), max: SIMD3(place + 1, 1, 1.8))
            let b = BoxSort.Extent(min: SIMD3(place + 0.99, 0, 0), max: SIMD3(place + 1.99, 1, 1))
            #expect(BoxSort.judge(a, b, view: view).apart == false, "at \(place)")
        }
    }
}
