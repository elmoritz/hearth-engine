import HearthHarness
import Testing

@testable import HearthEngine

/// Boxes that stand in each other in a crowd (E-SORT-12): boxes of one size are ordered by the depth of their
/// centres, a ring that needs two boxes standing in each other to close is broken and not reported, and no box
/// is drawn before one that occludes it unless the two share a cycle of occlusions.
struct BoxSortCrowdTests {
    typealias Box = BoxOracle.Box
    typealias Projection = BoxOracle.Projection

    static let diamond = Projection(.diamond48x28)

    static func key(_ depth: Float, _ id: Int) -> SpriteOrder {
        SpriteOrder(depth: depth, id: id)
    }

    /// `box` moved by `offset` hundredths.
    static func moved(_ box: Box, by offset: [Int]) -> Box {
        Box(min: (0..<3).map { box.min[$0] + offset[$0] }, max: (0..<3).map { box.max[$0] + offset[$0] })
    }

    /// A tile-sized cube with its ground corner at the grid's origin.
    static let cube = Box(min: [0, 0, 0], max: [100, 100, 100])

    /// The constructed ring on a diamond, whose view direction is (0.5, 0.5, 1). A stands one tile behind B along
    /// `i` and 0.8 higher: the two touch, so A is behind B, yet A's centre is the deeper (1.8 against 1.5). C
    /// stands in both with its centre between theirs (1.65), so by the centres B is behind C and C behind A.
    static let ring = [
        Box(min: [0, 0, 80], max: [100, 100, 180]), Box(min: [100, 0, 0], max: [200, 100, 100]),
        Box(min: [50, 0, 40], max: [150, 100, 140]),
    ]

    /// The ring's sprites, numbered 0 to 2 with ids 1 to 3, keyed by `depths`.
    static func ringSprites(depths: [Float] = [1, 0, 2]) -> [Sprite] {
        ring.enumerated().map { index, box in BoxSortTests.sprite(index, box, key(depths[index], index + 1)) }
    }

    /// Twice the depth of the box's centre along the view, scaled by the projection's determinant taken
    /// positive: an integer, so the brute force's order is exact. With `k = a*i + b*j` the depth of a grid
    /// point is `h - a*i - b*j`.
    static func depth(_ box: Box, _ projection: Projection) -> Int {
        let (i, j, k) = (projection.i, projection.j, projection.k)
        let det = i.x * j.y - i.y * j.x
        let kj = k.x * j.y - k.y * j.x
        let ik = i.x * k.y - i.y * k.x
        let centre = (0..<3).map { box.min[$0] + box.max[$0] }
        let value = det * centre[2] - kj * centre[0] - ik * centre[1]
        return det > 0 ? value : -value
    }

    /// A crowd of three to eight boxes of one size, every pair sharing volume, the centres at depths that
    /// differ on `projection`; and keys that have nothing to do with the boxes.
    static func crowd(seed: UInt64, _ projection: Projection) -> (boxes: [Box], sprites: [Sprite]) {
        var random = SplitMix64(seed: 0xC40D_0000 + seed)
        let size = (0..<3).map { _ in Int.random(in: 20...150, using: &random) }
        let base = [Int.random(in: 0...1500, using: &random), Int.random(in: 0...1500, using: &random), Int.random(in: 0...200, using: &random)]
        let count = Int.random(in: 3...8, using: &random)
        var boxes = [Box]()
        while boxes.count < count {
            // Less than the size apart on every axis: any two of them share volume.
            let low = (0..<3).map { base[$0] + Int.random(in: 0..<size[$0], using: &random) }
            let box = Box(min: low, max: (0..<3).map { low[$0] + size[$0] })
            if !boxes.contains(where: { depth($0, projection) == depth(box, projection) }) { boxes.append(box) }
        }
        let sprites = boxes.enumerated().map { index, box in
            BoxSortTests.sprite(index, box, key(Float(Int.random(in: -50...50, using: &random)), index))
        }
        return (boxes, sprites)
    }

    /// The rule of `main` before HE-144 (5171836), as it was written there: for intersecting boxes of any size
    /// the axes on which a centre lies outside the other's range, when they agree, and otherwise the centres.
    static func ruleOfMain(_ a: BoxSort.Extent, _ b: BoxSort.Extent, view: BoxSort.View) -> BoxSort.Relation {
        for normal in view.normals {
            let (aLow, aHigh) = a.interval(along: normal)
            let (bLow, bHigh) = b.interval(along: normal)
            guard aHigh > bLow, bHigh > aLow else { return .none }
        }
        let toward = view.direction
        for axis in 0..<3 where toward[axis] != 0 {
            let aFirst = a.max[axis] <= b.min[axis]
            let bFirst = b.max[axis] <= a.min[axis]
            guard aFirst != bFirst else { continue }
            return aFirst == (toward[axis] > 0) ? .behind : .inFront
        }
        let (ca, cb) = (a.centre, b.centre)
        var decided: BoxSort.Relation?
        var split = false
        for axis in 0..<3 where toward[axis] != 0 {
            let aFirst = ca[axis] < b.min[axis] || cb[axis] > a.max[axis]
            let bFirst = cb[axis] < a.min[axis] || ca[axis] > b.max[axis]
            guard aFirst != bFirst else { continue }
            let says: BoxSort.Relation = aFirst == (toward[axis] > 0) ? .behind : .inFront
            if let decided, decided != says { split = true }
            decided = says
        }
        if let decided, !split { return decided }
        let (da, db) = ((toward * ca).sum(), (toward * cb).sum())
        return da < db ? .behind : da > db ? .inFront : .none
    }

    /// Whether `rule`, asked about every pair of `extents`, orders some of them in a ring.
    static func rings(
        _ extents: [BoxSort.Extent], view: BoxSort.View,
        rule: (BoxSort.Extent, BoxSort.Extent, BoxSort.View) -> BoxSort.Relation = { BoxSort.relation($0, $1, view: $2) }
    ) -> Bool {
        var before = Array(repeating: [Int](), count: extents.count)
        for a in extents.indices {
            for b in extents.indices where b > a {
                switch rule(extents[a], extents[b], view) {
                case .behind: before[a].append(b)
                case .inFront: before[b].append(a)
                case .none: break
                }
            }
        }
        return BoxOracle.components(before).contains { $0.count > 1 }
    }

    /// What a sorted frame of `boxes` is held to, keyed by `sprites` (ids the boxes' indices): the cycles
    /// reported are the brute force's over the pairs that do not intersect, and every such pair outside one
    /// cycle is drawn as the brute force says. Returns those cycles, how many pairs were so judged and whether
    /// the engine's whole relation, intersecting pairs with it, holds a ring.
    static func audit(
        _ boxes: [Box], _ sprites: [Sprite], _ projection: Projection, _ note: String, location: SourceLocation = #_sourceLocation
    ) throws -> (cycles: [[Int]], judged: Int, ringed: Bool) {
        let grid = try projection.engine()
        let result = try SpriteOrder.sorted(of: sprites, projection: grid)
        var place = [Int](repeating: 0, count: boxes.count)
        for (position, index) in result.order.enumerated() { place[index] = position }
        var behind = Array(repeating: [Int](), count: boxes.count)
        var verdicts = [(a: Int, b: Int, firstInFront: Bool)]()
        for a in boxes.indices {
            for b in boxes.indices where b > a && !boxes[a].intersects(boxes[b]) && BoxOracle.rectanglesOverlap(boxes[a], boxes[b], projection) {
                switch BoxOracle.verdict(boxes[a], boxes[b], projection) {
                case .firstInFront:
                    behind[b].append(a)
                    verdicts.append((a, b, true))
                case .secondInFront:
                    behind[a].append(b)
                    verdicts.append((a, b, false))
                case .apart: break
                case .undecided: Issue.record("\(note): \(boxes[a]) \(boxes[b]) undecided", sourceLocation: location)
                }
            }
        }
        let cycles = BoxOracle.components(behind).filter { $0.count > 1 }.map { $0.sorted() }.sorted { $0.lexicographicallyPrecedes($1) }
        #expect(result.cycles.map(\.ids) == cycles, "\(note): reported \(result.cycles)", sourceLocation: location)
        var judged = 0
        for (a, b, firstInFront) in verdicts where !cycles.contains(where: { $0.contains(a) && $0.contains(b) }) {
            #expect(firstInFront ? place[a] > place[b] : place[b] > place[a], "\(note): \(boxes[a]) \(boxes[b])", sourceLocation: location)
            judged += 1
        }
        return (cycles, judged, rings(boxes.map(BoxSortTests.extent), view: BoxSort.View(grid)))
    }

    /// `count` boxes 0.5 by 0.5 by 1 standing near one place of `area` (quarter tiles, `i`, `j`, `h`), up to
    /// three quarters apart: in each other, touching each other, and in whatever stands there. Quarters,
    /// because a quarter is a binary fraction: every sum here is exact, the boxes' and their outlines' on
    /// screen. Boxes in hundredths, where 1.28 + 0.4 is past 1.68 by the last bit, are `BoxSortTouchTests`'.
    static func movers(_ count: Int, in area: [ClosedRange<Int>], using random: inout SplitMix64) -> [Box] {
        let middle = area.map { Int.random(in: $0, using: &random) }
        return (0..<count).map { _ in
            let low = [middle[0] + Int.random(in: -3...3, using: &random), middle[1] + Int.random(in: -3...3, using: &random), middle[2] + Int.random(in: -2...2, using: &random)].map { $0 * 25 }
            return Box(min: low, max: [low[0] + 50, low[1] + 50, low[2] + 100])
        }
    }

    // MARK: happy

    @Test func `E-SORT-12 1000 seeded crowds of one size sort by the depth of their centres`() throws {
        for projection in Projection.corpus {
            let grid = try projection.engine()
            var (boxes, largest) = (0, 0)
            for seed in 0..<1000 {
                let crowd = Self.crowd(seed: UInt64(seed), projection)
                for a in crowd.boxes.indices {
                    for b in crowd.boxes.indices where b > a {
                        #expect(crowd.boxes[a].intersects(crowd.boxes[b]) && crowd.boxes[a] != crowd.boxes[b])
                    }
                }
                let result = try SpriteOrder.sorted(of: crowd.sprites, projection: grid)
                #expect(result.cycles.isEmpty, "\(projection) seed \(seed)")
                // The brute force: the shallower centre first. No two centres of a crowd are at one depth.
                let expected = crowd.boxes.indices.sorted { Self.depth(crowd.boxes[$0], projection) < Self.depth(crowd.boxes[$1], projection) }
                #expect(result.order == expected, "\(projection) seed \(seed)")
                #expect(result.pairTests == crowd.boxes.count * (crowd.boxes.count - 1) / 2, "\(projection) seed \(seed)")
                boxes += crowd.boxes.count
                largest = max(largest, crowd.boxes.count)
            }
            #expect(boxes > 5000 && largest == 8, "\(projection): \(boxes) boxes")
        }
    }

    @Test func `E-SORT-12 control the rule of main rings on the same crowds`() throws {
        // The copy is the rule the engine still has for boxes of different sizes: E-SORT-10's mover on its stair.
        for projection in BoxSortStairTests.projections {
            let view = BoxSort.View(try projection.engine())
            let stair = BoxSortTests.extent(BoxSortStairTests.stair)
            for j in stride(from: 700, through: 300, by: -7) {
                let mover = BoxSortTests.extent(BoxSortStairTests.mover(j))
                #expect(Self.ruleOfMain(mover, stair, view: view) == BoxSort.relation(mover, stair, view: view), "\(projection) j \(j)")
            }
        }
        var ringed = 0
        for projection in Projection.corpus {
            let view = BoxSort.View(try projection.engine())
            var here = 0
            for seed in 0..<1000 {
                let extents = Self.crowd(seed: UInt64(seed), projection).boxes.map(BoxSortTests.extent)
                if Self.rings(extents, view: view, rule: Self.ruleOfMain) { here += 1 }
                // And the engine's rule on the same boxes: none.
                #expect(!Self.rings(extents, view: view), "\(projection) seed \(seed)")
            }
            #expect(here > 0, "\(projection): the rule of main rings on no crowd")
            ringed += here
        }
        #expect(ringed > 0)
    }

    @Test func `E-SORT-12 boxes standing in boxes report the brute force's cycles and keep every occlusion`() throws {
        for projection in Projection.corpus {
            var (judged, withCycle, quiet) = (0, 0, 0)
            for seed in 0..<1000 {
                var random = SplitMix64(seed: 0x57A9_0000 + UInt64(seed))
                // E-SORT-3's boxes, which do not intersect, and eight of one size standing among them.
                let boxes = BoxOracle.boxes(seed: 0xB0C5_0000 + UInt64(seed), count: 8) + Self.movers(8, in: [3...76, 3...76, 2...12], using: &random)
                let sprites = boxes.enumerated().map { index, box in
                    BoxSortTests.sprite(index, box, Self.key(Float(Int.random(in: -50...50, using: &random)), index))
                }
                let found = try Self.audit(boxes, sprites, projection, "\(projection) seed \(seed)")
                judged += found.judged
                if !found.cycles.isEmpty { withCycle += 1 }
                if found.ringed && found.cycles.isEmpty { quiet += 1 }
            }
            // The seeds are not trivial: thousands of occlusions held, and rings that are no cycle of occlusions.
            #expect(judged > 5000 && quiet > 5,"\(projection): \(judged) pairs, \(withCycle) seeds with a cycle, \(quiet) with a ring unreported")
        }
    }

    // MARK: unhappy

    @Test func `E-SORT-12 a ring through boxes standing in each other is broken unreported with its occlusion kept`() throws {
        let grid = try Self.diamond.engine()
        let (a, b, c) = (Self.ring[0], Self.ring[1], Self.ring[2])
        // The ring as constructed: one occlusion, which the brute force sees too, and two pairs by their centres.
        #expect(!a.intersects(b) && a.intersects(c) && b.intersects(c))
        #expect(BoxOracle.verdict(a, b, Self.diamond) == .secondInFront)
        #expect(Self.depth(b, Self.diamond) < Self.depth(c, Self.diamond) && Self.depth(c, Self.diamond) < Self.depth(a, Self.diamond))
        #expect(try BoxSortTests.relation(a, b, Self.diamond) == .behind)
        #expect(try BoxSortTests.relation(b, c, Self.diamond) == .behind)
        #expect(try BoxSortTests.relation(c, a, Self.diamond) == .behind)
        // Every order of the keys: A is drawn before B, and C first exactly when its key is below A's.
        for depths: [Float] in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [2, 0, 1], [1, 2, 0], [2, 1, 0]] {
            let sprites = Self.ringSprites(depths: depths)
            let result = try SpriteOrder.sorted(of: sprites, projection: grid)
            #expect(result.cycles.isEmpty, "\(depths)")
            #expect(result.order == (depths[2] < depths[0] ? [2, 0, 1] : [0, 1, 2]), "\(depths)")
            #expect(result.pairTests == 3)
        }
        // One order whatever order the sprites come in.
        var sprites = Self.ringSprites()
        let expected = BoxSortTests.ids(try SpriteOrder.sorted(of: sprites, projection: grid).order, sprites)
        #expect(expected == [1, 2, 3])
        var random = SplitMix64(seed: 0x12C1)
        for _ in 0..<1000 {
            sprites.shuffle(using: &random)
            let result = try SpriteOrder.sorted(of: sprites, projection: grid)
            #expect(BoxSortTests.ids(result.order, sprites) == expected && result.cycles.isEmpty)
        }
        // The plan keeps what the sort found: nothing.
        #expect(try BoxSortTests.plan(FrameDescription(sprites: sprites, projection: grid)).sortCycles.isEmpty)
    }

    @Test func `E-SORT-12 a cycle of occlusions with a crowd standing in it reports its three boxes alone`() throws {
        let three = BoxSortOrderTests.cycle()
        var (alone, joined) = (0, 0)
        for seed in 0..<1000 {
            var random = SplitMix64(seed: 0x3C1C_0000 + UInt64(seed))
            // Four boxes of one size in and around E-SORT-8's three, which span three tiles and two levels.
            let boxes = three + Self.movers(4, in: [3...9, 3...9, 2...4], using: &random)
            let sprites = boxes.enumerated().map { index, box in
                BoxSortTests.sprite(index, box, Self.key(Float(Int.random(in: -9...9, using: &random)), index))
            }
            let found = try Self.audit(boxes, sprites, Self.diamond, "seed \(seed)")
            if found.cycles == [[0, 1, 2]] { alone += 1 }
            // A mover in the three's component of the whole relation: on a path from one of the three to another.
            let view = BoxSort.View(try Self.diamond.engine())
            let extents = boxes.map(BoxSortTests.extent)
            let between = (3..<boxes.count).contains { mover in
                (0..<3).contains { BoxSort.relation(extents[$0], extents[mover], view: view) == .behind }
                    && (0..<3).contains { BoxSort.relation(extents[mover], extents[$0], view: view) == .behind }
            }
            if between && found.cycles == [[0, 1, 2]] { joined += 1 }
        }
        // Nearly always the three alone (a mover that is apart from two of them can close a cycle of its own),
        // and in many of those a mover is drawn between two of the three.
        #expect(alone > 900 && joined > 200,"\(alone) seeds report the three alone, \(joined) with a mover among them")
    }

    @Test func `E-SORT-12 boxes a hundredth apart in size keep the rule of E-SORT-10`() throws {
        // B stands in A, 0.6 along j and 0.4 lower. Along j A's centre lies below B's range, and no other axis
        // says anything: by E-SORT-10's rule A is behind. B's centre is the shallower: by the centres B is.
        for projection in [Self.diamond, Projection(.diamond2to1)] {
            let a = Self.cube
            let b = Self.moved(Self.cube, by: [0, 60, -40])
            #expect(a.intersects(b) && Self.depth(b, projection) < Self.depth(a, projection))
            #expect(try BoxSortTests.relation(a, b, projection) == .inFront, "\(projection)")
            #expect(try BoxSortTests.relation(b, a, projection) == .behind, "\(projection)")
            // A hundredth longer, wider or taller, either box: two sizes, and the axis decides.
            for axis in 0..<3 {
                var larger = b
                larger.max[axis] += 1
                #expect(try BoxSortTests.relation(a, larger, projection) == .behind, "\(projection) axis \(axis)")
                #expect(try BoxSortTests.relation(larger, a, projection) == .inFront, "\(projection) axis \(axis)")
                var smaller = a
                smaller.min[axis] += 1
                #expect(try BoxSortTests.relation(smaller, b, projection) == .behind, "\(projection) axis \(axis)")
            }
        }
    }

    // MARK: edge

    @Test func `E-SORT-12 centres of one size at one depth fall to the key`() throws {
        let grid = try Self.diamond.engine()
        // Half a tile along i and back along j, a quarter each, and half along i and a quarter down: the depth
        // of every centre is 1, exactly.
        let boxes = [Self.cube, Self.moved(Self.cube, by: [50, -50, 0]), Self.moved(Self.cube, by: [25, -25, 0]), Self.moved(Self.cube, by: [50, 0, -25])]
        #expect(Set(boxes.map { Self.depth($0, Self.diamond) }).count == 1)
        for a in boxes.indices {
            for b in boxes.indices {
                #expect(a == b || boxes[a].intersects(boxes[b]))
                #expect(try BoxSortTests.relation(boxes[a], boxes[b], Self.diamond) == .none, "\(a) \(b)")
            }
        }
        for count in [2, 3, 4] {
            for ids in [[1, 2, 3, 4], [4, 3, 2, 1], [2, 4, 1, 3]] {
                let sprites = boxes.prefix(count).enumerated().map { index, box in BoxSortTests.sprite(index, box, Self.key(0, ids[index])) }
                let result = try SpriteOrder.sorted(of: sprites, projection: grid)
                #expect(BoxSortTests.ids(result.order, sprites) == ids.prefix(count).sorted(), "\(count) boxes, ids \(ids)")
                #expect(result.cycles.isEmpty && result.pairTests == count * (count - 1) / 2)
            }
        }
        // Two boxes at one place: one centre.
        let twins = [BoxSortTests.sprite(0, Self.cube, Self.key(0, 2)), BoxSortTests.sprite(1, Self.cube, Self.key(0, 1))]
        #expect(try SpriteOrder.sorted(of: twins, projection: grid).order == [1, 0])
    }

    @Test func `E-SORT-12 one size is the size given to the last bit`() throws {
        // The trace's mover, a third of a tile wide and half a level tall, at places that are no binary fractions.
        let box = SortBox(min: GridPoint(i: -1.0 / 6, j: -1.0 / 6, h: 0), max: GridPoint(i: 1.0 / 6, j: 1.0 / 6, h: 0.5))
        let given = SIMD3(1.0 / 6 - -1.0 / 6, 1.0 / 6 - -1.0 / 6, 0.5)
        let view = BoxSort.View(try Self.diamond.engine())
        var differing = 0
        for step in 0..<100 {
            let point = GridPoint(i: Double(step) * 0.37, j: Double(step) / 7, h: Double(step % 5) / 3)
            let a = BoxSort.Extent(box, at: point)
            #expect(a.size == given, "step \(step)")
            #expect(a.min == SIMD3(point.i + -1.0 / 6, point.j + -1.0 / 6, point.h) && a.max == SIMD3(point.i + 1.0 / 6, point.j + 1.0 / 6, point.h + 0.5))
            // A second mover standing in the first, 0.2 along j and 0.2 lower: the axis says the first is behind
            // (the rule of two sizes), the centres that it is in front, and one size takes the centres.
            let b = BoxSort.Extent(box, at: GridPoint(i: point.i, j: point.j + 0.2, h: point.h - 0.2))
            #expect(Self.ruleOfMain(a, b, view: view) == .behind, "step \(step)")
            #expect(BoxSort.relation(a, b, view: view) == .inFront && BoxSort.relation(b, a, view: view) == .behind, "step \(step)")
            // Where they stand, the far corner less the near one is not one number for the two.
            if a.max - a.min != b.max - b.min { differing += 1 }
        }
        #expect(differing > 10, "\(differing) pairs whose sizes differ where they stand")
        // A box given by its corners has their difference for a size, a flat one 0.
        let corners = BoxSort.Extent(min: SIMD3(1, 2, 3), max: SIMD3(1.5, 4, 3))
        #expect(corners.size == SIMD3(0.5, 2, 0))
        // The size is part of what a box is: the same corners with another size given are another box.
        var other = corners
        other.size.x = 0.75
        #expect(other != corners && other.min == corners.min && other.max == corners.max)
    }

    @Test func `E-SORT-12 apart is exactly separated`() throws {
        let view = BoxSort.View(try Self.diamond.engine())
        func mirrored(_ relation: BoxSort.Relation) -> BoxSort.Relation {
            relation == .behind ? .inFront : relation == .inFront ? .behind : .none
        }
        // The ring's first two: touching along i, the nearer 0.8 lower. Apart, and the separation decides.
        let (a, b) = (BoxSortTests.extent(Self.ring[0]), BoxSortTests.extent(Self.ring[1]))
        #expect(BoxSort.judge(a, b, view: view) == (.behind, true))
        #expect(BoxSort.judge(b, a, view: view) == (.inFront, true))
        // A hundredth into each other: not apart, and the centres decide the other way.
        let into = BoxSortTests.extent(Self.moved(Self.ring[1], by: [-1, 0, 0]))
        #expect(BoxSort.judge(a, into, view: view) == (.inFront, false))
        #expect(BoxSort.judge(into, a, view: view) == (.behind, false))
        // A hundredth clear of each other: apart as when touching.
        #expect(BoxSort.judge(a, BoxSortTests.extent(Self.moved(Self.ring[1], by: [1, 0, 0])), view: view) == (.behind, true))
        // Unrelated boxes are not apart in this sense: there is no edge to call an occlusion.
        #expect(BoxSort.judge(a, BoxSortTests.extent(Self.moved(Self.ring[1], by: [900, 0, 0])), view: view) == (.none, false))
        #expect(BoxSort.judge(a, a, view: view) == (.none, false))
        // Seeded pairs in quarter tiles, half of them of one size, on every test projection.
        var random = SplitMix64(seed: 0xA9A7)
        for projection in Projection.corpus {
            let view = BoxSort.View(try projection.engine())
            var (apart, standing, oneSize) = (0, 0, 0)
            for _ in 0..<1000 {
                func box(_ size: [Int]) -> Box {
                    let low = (0..<3).map { _ in Int.random(in: 0...5, using: &random) * 25 }
                    return Box(min: low, max: (0..<3).map { low[$0] + size[$0] })
                }
                func size() -> [Int] { (0..<3).map { _ in Int.random(in: 1...6, using: &random) * 25 } }
                let first = size()
                let (one, two) = (box(first), box(Bool.random(using: &random) ? first : size()))
                let (x, y) = (BoxSortTests.extent(one), BoxSortTests.extent(two))
                let found = BoxSort.judge(x, y, view: view)
                #expect(BoxSort.relation(x, y, view: view) == found.relation)
                #expect(BoxSort.judge(y, x, view: view) == (mirrored(found.relation), found.apart), "\(projection): \(one) \(two)")
                #expect(found.apart == (found.relation != .none && !one.intersects(two)), "\(projection): \(one) \(two)")
                if found.apart { apart += 1 } else if found.relation != .none { standing += 1 }
                if found.relation != .none, x.size == y.size, !found.apart {
                    // Of one size and standing in each other: the centres, whatever the axes say.
                    let (da, db) = (Self.depth(one, projection), Self.depth(two, projection))
                    let expected: BoxSort.Relation = da < db ? .behind : .inFront
                    #expect(found.relation == expected && da != db, "\(projection): \(one) \(two)")
                    oneSize += 1
                }
            }
            #expect(apart > 100 && standing > 100 && oneSize > 30, "\(projection): \(apart) apart, \(standing) standing, \(oneSize) of one size")
        }
    }

    @Test func `E-SORT-12 a ring kept in a cache keeps which of its pairs are apart`() throws {
        let grid = try Self.diamond.engine()
        let cache = BoxSort.Cache()
        var held: BoxSortCacheTests.Held?
        // Keyed B, A, C: were the kept edge from A to B no occlusion, B would be drawn first.
        let ring = Self.ringSprites()
        for step in 0..<4 {
            // A fourth box, keyed first, steps far from the ring: the ring's three edges are kept, not asked again.
            let far = BoxSortTests.sprite(9, Self.moved(Self.cube, by: [1500 + step * 100, 1500, 0]), Self.key(-5, 9))
            let sprites = ring + [far]
            let result = try BoxSortCacheTests.check(sprites, on: grid, through: cache, after: &held, "step \(step)")
            #expect(result.cycles.isEmpty && BoxSortTests.ids(result.order, sprites) == [9, 1, 2, 3], "step \(step)")
            #expect(result.resorted == (step == 0 ? 4 : 1) && result.pairTests == (step == 0 ? 3 : 0), "step \(step)")
            let occlusions = cache.edges.filter { $0.apart }
            #expect(cache.edges.count == 3 && occlusions.count == 1, "step \(step)")
            #expect(occlusions.first.map { [cache.keyed[$0.from].key.id, cache.keyed[$0.to].key.id] } == [1, 2], "step \(step)")
        }
    }

    @Test func `E-SORT-9 a box given another size at the same place is sorted again`() throws {
        let view = BoxSort.View(try Self.diamond.engine())
        var keyed: [SpriteOrder.Keyed] = [
            (Self.key(0, 1), 0, BoxSort.Extent(min: SIMD3(0, 0, 0), max: SIMD3(1, 1, 1))),
            (Self.key(1, 2), 1, BoxSort.Extent(min: SIMD3(0.5, 0, 0), max: SIMD3(1.5, 1, 1))),
        ]
        let cache = BoxSort.Cache()
        func sort() -> BoxSort.Result {
            var result = BoxSort.Result()
            BoxSort.order(keyed, view: view, cache: cache, into: &result)
            return result
        }
        let first = sort()
        #expect(first.order == [0, 1] && first.resorted == 2 && first.pairTests == 1)
        let second = sort()
        #expect(second.order == [0, 1] && second.resorted == 0 && second.pairTests == 0)
        // The same corners, another size given: which rule orders the pair may have changed, so it is asked again.
        keyed[1].box?.size.x = 0.75
        let third = sort()
        #expect(third.order == [0, 1] && third.resorted == 1 && third.pairTests == 1)
        #expect(sort().resorted == 0)
    }

    @Test func `E-SORT-12 a crowd of two, of one and of none`() throws {
        for projection in Projection.corpus {
            let grid = try projection.engine()
            // The second box 0.3 toward the viewer along j: the deeper centre on every test projection.
            let boxes = [Self.cube, Self.moved(Self.cube, by: [0, 30, 0])]
            #expect(Self.depth(boxes[1], projection) > Self.depth(boxes[0], projection))
            for depths: [Float] in [[0, 1], [1, 0]] {
                let sprites = boxes.enumerated().map { index, box in BoxSortTests.sprite(index, box, Self.key(depths[index], index)) }
                let result = try SpriteOrder.sorted(of: sprites, projection: grid)
                #expect(result.order == [0, 1] && result.cycles.isEmpty && result.pairTests == 1, "\(projection) \(depths)")
            }
            let one = try SpriteOrder.sorted(of: [BoxSortTests.sprite(0, Self.cube, Self.key(0, 0))], projection: grid)
            #expect(one.order == [0] && one.cycles.isEmpty && one.pairTests == 0 && one.resorted == 1)
            let none = try SpriteOrder.sorted(of: [], projection: grid)
            #expect(none.order.isEmpty && none.cycles.isEmpty && none.pairTests == 0)
        }
    }
}
