import HearthHarness
import Testing

@testable import HearthEngine

/// The box sort on the CPU (E-SORT-3): the relation and the order against `BoxOracle`'s brute force, the
/// refusals of a box, and the edges of every comparison the relation makes.
struct BoxSortTests {
    typealias Box = BoxOracle.Box
    typealias Projection = BoxOracle.Projection

    static let target = RenderTarget(width: 64, height: 64)

    /// A sprite numbered by its colour (`OrderTests.sprite`) standing on `box`, its grid point the box's ground
    /// corner.
    static func sprite(_ number: Int, _ box: Box?, _ key: SpriteOrder?, grid: GridPoint? = nil) -> Sprite {
        var sprite = OrderTests.sprite(number, key)
        sprite.grid = box?.grid ?? grid
        sprite.box = box?.sortBox
        return sprite
    }

    static func key(_ depth: Float, _ id: Int, band: Int = 0, part: Int = 0) -> SpriteOrder {
        SpriteOrder(band: band, depth: depth, id: id, part: part)
    }

    static func extent(_ box: Box) -> BoxSort.Extent {
        BoxSort.Extent(box.sortBox, at: box.grid)
    }

    static func relation(_ a: Box, _ b: Box, _ projection: Projection) throws -> BoxSort.Relation {
        BoxSort.relation(extent(a), extent(b), view: BoxSort.View(try projection.engine()))
    }

    /// The ids of the keyed sprites in the order drawn.
    static func ids(_ order: [Int], _ sprites: [Sprite]) -> [Int] {
        order.compactMap { sprites[$0].order?.id }
    }

    static func failure(_ body: () throws -> Void) -> EngineError? {
        OrderTests.failure(body)
    }

    /// One judged seed: its boxes, the brute force's verdicts and the sprites standing on the boxes, each keyed
    /// by a depth that has nothing to do with the boxes and its index as id.
    struct Judged {
        let seed: UInt64
        let judgement: BoxOracle.Judgement
        let sprites: [Sprite]
    }

    static let seeds: [UInt64] = (0..<10_000).map { 0xB0C5_0000 + UInt64($0) }

    /// Every seed on every test projection, judged once for the tests that read them.
    static let corpus: [(projection: Projection, judged: [Judged])] = Projection.corpus.map { projection in
        (projection, seeds.map { seed in
            let boxes = BoxOracle.boxes(seed: seed)
            var random = SplitMix64(seed: seed ^ 0x5EED)
            let sprites = boxes.enumerated().map { index, box in
                sprite(index, box, key(Float(Int.random(in: -50...50, using: &random)), index))
            }
            return Judged(seed: seed, judgement: BoxOracle.Judgement(boxes, projection), sprites: sprites)
        })
    }

    // MARK: happy

    @Test func `E-SORT-3 random boxes on each projection draw in the brute-force order`() throws {
        for (projection, judged) in Self.corpus {
            let grid = try projection.engine(origin: WorldPoint(x: 17.5, y: -3))
            var (pairs, inversions, undecided, cyclePairs, cycleSeeds, wrongCycles, wrongTests) = (0, 0, 0, 0, 0, 0, 0)
            var first = ""
            for entry in judged {
                let result = try SpriteOrder.sorted(of: entry.sprites, projection: grid)
                var place = [Int](repeating: 0, count: entry.sprites.count)
                for (position, index) in result.order.enumerated() { place[index] = position }
                let boxes = entry.judgement.boxes
                var overlapping = 0
                for a in boxes.indices {
                    for b in boxes.indices where b > a && entry.judgement.overlaps[a][b] {
                        overlapping += 1
                        let verdict = entry.judgement.verdicts[a][b]
                        if verdict == .undecided { undecided += 1 }
                        guard verdict == .firstInFront || verdict == .secondInFront else { continue }
                        if entry.judgement.inOneCycle(a, b) {
                            cyclePairs += 1
                            continue
                        }
                        pairs += 1
                        let right = verdict == .firstInFront ? place[a] > place[b] : place[b] > place[a]
                        if !right {
                            inversions += 1
                            if first.isEmpty { first = "seed \(entry.seed): \(boxes[a]) and \(boxes[b]) \(verdict)" }
                        }
                    }
                }
                if result.pairTests != overlapping { wrongTests += 1 }
                if !entry.judgement.cycles.isEmpty { cycleSeeds += 1 }
                // The ids are the boxes' indices: the cycles reported are the brute force's, exactly.
                if result.cycles.map(\.ids) != entry.judgement.cycles || result.cycles.contains(where: { $0.band != 0 }) {
                    wrongCycles += 1
                }
            }
            #expect(inversions == 0, "\(projection): \(inversions) inversions of \(pairs); first \(first)")
            #expect(undecided == 0, "\(projection)")
            #expect(wrongCycles == 0, "\(projection): \(wrongCycles) seeds report other cycles than the brute force's")
            #expect(wrongTests == 0, "\(projection): pair tests are the pairs whose rectangles overlap")
            // The seeds are not trivial: thousands of related pairs on every projection.
            #expect(pairs > 10_000, "\(projection): \(pairs) related pairs, \(cyclePairs) in cycles in \(cycleSeeds) seeds")
        }
    }

    @Test func `E-SORT-3 the relation equals the brute-force in-front check on every pair`() throws {
        for (projection, judged) in Self.corpus {
            let view = BoxSort.View(try projection.engine())
            var (wrong, related) = (0, 0)
            var first = ""
            for entry in judged {
                let boxes = entry.judgement.boxes
                let extents = boxes.map(Self.extent)
                for a in boxes.indices {
                    for b in boxes.indices where b > a {
                        let expected: BoxSort.Relation =
                            switch entry.judgement.verdicts[a][b] {
                            case .firstInFront: .inFront
                            case .secondInFront: .behind
                            case .apart, .undecided: .none
                            }
                        let found = BoxSort.relation(extents[a], extents[b], view: view)
                        if found != .none { related += 1 }
                        if found != expected {
                            wrong += 1
                            if first.isEmpty { first = "seed \(entry.seed): \(boxes[a]) \(boxes[b]) \(found), expected \(expected)" }
                        }
                    }
                }
            }
            #expect(wrong == 0, "\(projection): \(wrong) pairs; first \(first)")
            #expect(related > 10_000, "\(projection)")
        }
    }

    @Test func `E-SORT-3 bands stay outermost`() throws {
        // On the 2:1 diamond the box in band 0 stands in front of the one in band 1; the bands draw it first.
        let grid = try CorpusProjection.diamond2to1.grid()
        let near = Box.tiles(1, 0, 0, size: (1, 1), height: 2)
        let far = Box.tiles(0, 0, 0, size: (1, 1), height: 2)
        #expect(try Self.relation(near, far, Projection(.diamond2to1)) == .inFront)
        let sprites = [Self.sprite(0, far, Self.key(0, 1, band: 1)), Self.sprite(1, near, Self.key(0, 2, band: 0))]
        let result = try SpriteOrder.sorted(of: sprites, projection: grid)
        #expect(result.order == [1, 0])
        #expect(result.pairTests == 0)
        // In one band the same two boxes are one test and the box decides against the keys.
        let together = [Self.sprite(0, far, Self.key(5, 1)), Self.sprite(1, near, Self.key(0, 2))]
        let joint = try SpriteOrder.sorted(of: together, projection: grid)
        #expect(joint.order == [0, 1] && joint.pairTests == 1)
    }

    @Test func `E-SORT-3 the order respects every edge and does not depend on the order given`() throws {
        var random = SplitMix64(seed: 0xB0C5_ED6E)
        var checked = 0
        for (projection, judged) in Self.corpus {
            let grid = try projection.engine()
            let view = BoxSort.View(grid)
            for entry in judged.prefix(1000) where entry.judgement.cycles.isEmpty {
                let expected = Self.ids(try SpriteOrder.sorted(of: entry.sprites, projection: grid).order, entry.sprites)
                var shuffled = entry.sprites
                shuffled.shuffle(using: &random)
                let order = Self.ids(try SpriteOrder.sorted(of: shuffled, projection: grid).order, shuffled)
                #expect(order == expected, "\(projection) seed \(entry.seed)")
                // Every edge of the relation holds: the box behind is drawn first.
                let place = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
                let extents = entry.judgement.boxes.map(Self.extent)
                for a in extents.indices {
                    for b in extents.indices where a != b && BoxSort.relation(extents[a], extents[b], view: view) == .behind {
                        #expect(place[a]! < place[b]!, "\(projection) seed \(entry.seed): \(a) before \(b)")
                    }
                }
                checked += 1
            }
        }
        #expect(checked > 2900)
    }

    @Test func `E-SORT-3 the relation is antisymmetric`() throws {
        var random = SplitMix64(seed: 0xA5_7E7)
        for projection in Projection.corpus + [Projection.quarterStep, Projection.flat] {
            let view = BoxSort.View(try projection.engine())
            var counts = [BoxSort.Relation: Int]()
            for _ in 0..<1000 {
                // Any two boxes, intersecting or not, at hundredths of a tile.
                func box() -> BoxSort.Extent {
                    let low = SIMD3((0..<3).map { _ in Double(Int.random(in: 0...400, using: &random)) / 100 })
                    let size = SIMD3((0..<3).map { _ in Double(Int.random(in: 0...300, using: &random)) / 100 })
                    return BoxSort.Extent(min: low, max: low + size)
                }
                let (a, b) = (box(), box())
                let forward = BoxSort.relation(a, b, view: view)
                let backward = BoxSort.relation(b, a, view: view)
                let mirrored: BoxSort.Relation = forward == .behind ? .inFront : forward == .inFront ? .behind : .none
                #expect(backward == mirrored, "\(projection): \(a) \(b)")
                counts[forward, default: 0] += 1
            }
            #expect(counts[.behind, default: 0] > 50 && counts[.inFront, default: 0] > 50 && counts[.none, default: 0] > 50, "\(projection): \(counts)")
        }
    }

    // MARK: unhappy

    static func frame(_ sprites: [Sprite], projection: GridProjection? = nil) throws -> FrameDescription {
        let grid = try CorpusProjection.diamond48x28.grid()
        return FrameDescription(sprites: sprites, projection: projection ?? grid)
    }

    static func plan(_ frame: FrameDescription, options: RenderOptions = RenderOptions()) throws(EngineError) -> FramePlan {
        try FramePlan(frame: frame, target: target, options: options, table: .empty)
    }

    static let hut = Box.tiles(2, 2, 0, size: (1, 1), height: 1)

    @Test func `E-SORT-3 a box without a grid point or a projection is refused`() throws {
        var floating = Self.sprite(1, Self.hut, Self.key(0, 1))
        floating.grid = nil
        let other = Self.sprite(0, nil, Self.key(0, 0))
        for sprites in [[other, floating], [floating]] {
            #expect(Self.failure { _ = try Self.plan(try Self.frame(sprites)) } == .invalidSprite(index: sprites.count - 1, .boxWithoutGrid))
        }
        // On its grid point, in a frame without a projection: the sort cannot place the box.
        let placed = [other, Self.sprite(1, Self.hut, Self.key(0, 1))]
        #expect(Self.failure { _ = try Self.plan(FrameDescription(sprites: placed)) } == .invalidSprite(index: 1, .boxWithoutGrid))
        #expect(Self.failure { _ = try SpriteOrder.sorted(of: placed, projection: nil) } == .invalidSprite(index: 1, .boxWithoutGrid))
        #expect(throws: SpriteFault.boxWithoutGrid) { try floating.check() }
        #expect(SpriteFault.boxWithoutGrid.description == "it has a sort box, and no grid point or the frame no projection")
    }

    @Test func `E-SORT-3 a box without an order key is refused`() throws {
        let unkeyed = Self.sprite(1, Self.hut, nil)
        let keyed = Self.sprite(0, Box.tiles(0, 0, 0, size: (1, 1), height: 1), Self.key(0, 0))
        // With other keys in the frame, and in a frame that sorts nothing.
        #expect(Self.failure { _ = try Self.plan(try Self.frame([keyed, unkeyed])) } == .invalidSprite(index: 1, .boxWithoutOrder))
        #expect(Self.failure { _ = try Self.plan(try Self.frame([unkeyed])) } == .invalidSprite(index: 0, .boxWithoutOrder))
        #expect(throws: SpriteFault.boxWithoutOrder) { try unkeyed.check() }
        #expect(SpriteFault.boxWithoutOrder.description == "it has a sort box and no order key")
    }

    @Test func `E-SORT-3 a box value that is not finite is refused by name`() throws {
        let names = ["box.min.i", "box.min.j", "box.min.h", "box.max.i", "box.max.j", "box.max.h"]
        for (place, name) in names.enumerated() {
            for value in [Double.nan, .infinity, -.infinity] {
                var box = SortBox(footprintI: 1, footprintJ: 1, height: 1)
                switch place {
                case 0: box.min.i = value
                case 1: box.min.j = value
                case 2: box.min.h = value
                case 3: box.max.i = value
                case 4: box.max.j = value
                default: box.max.h = value
                }
                var sprite = Self.sprite(1, nil, Self.key(0, 1), grid: GridPoint(i: 1, j: 1))
                sprite.box = box
                let frame = try Self.frame([Self.sprite(0, nil, Self.key(0, 0)), sprite])
                #expect(Self.failure { _ = try Self.plan(frame) } == .invalidSprite(index: 1, .valueNotFinite(name)), "\(name) \(value)")
                #expect(throws: SpriteFault.valueNotFinite(name)) { try sprite.check() }
                // Without a key the value is still named first.
                sprite.order = nil
                #expect(throws: SpriteFault.valueNotFinite(name)) { try sprite.check() }
            }
        }
        // A grid point that is not finite under a box with a depth of its own is named as itself by the sort.
        var lost = Self.sprite(1, Self.hut, Self.key(0, 1))
        lost.grid?.j = .nan
        #expect(Self.failure { _ = try SpriteOrder.sorted(of: [lost], projection: try CorpusProjection.orthogonal.grid()) } == .invalidSprite(index: 0, .valueNotFinite("grid.j")))
        #expect(Self.failure { _ = try Self.plan(try Self.frame([lost])) } == .invalidSprite(index: 0, .valueNotFinite("grid.j")))
    }

    @Test func `E-SORT-3 a box whose min is above its max is refused`() throws {
        for axis in ["i", "j", "h"] {
            var box = SortBox(footprintI: 1, footprintJ: 1, height: 1)
            switch axis {
            case "i": box.min.i = 1.5
            case "j": box.min.j = 1.5
            default: box.min.h = 1.5
            }
            var sprite = Self.sprite(0, nil, Self.key(0, 1), grid: GridPoint(i: 3, j: 3))
            sprite.box = box
            #expect(Self.failure { _ = try Self.plan(try Self.frame([sprite])) } == .invalidSprite(index: 0, .boxInverted(axis: axis)))
            #expect(throws: SpriteFault.boxInverted(axis: axis)) { try sprite.check() }
            // Equal is a flat box, accepted.
            switch axis {
            case "i": box.min.i = 1
            case "j": box.min.j = 1
            default: box.min.h = 1
            }
            sprite.box = box
            #expect(try Self.plan(try Self.frame([sprite])).draws.count == 2)
        }
        #expect(SpriteFault.boxInverted(axis: "h").description == "its sort box's minimum h is above its maximum")
    }

    @Test func `E-SORT-3 two boxed sprites with one key are refused`() throws {
        let same = Self.key(1, 4)
        let sprites = [
            Self.sprite(0, Self.hut, same), Self.sprite(1, Box.tiles(0, 0, 0, size: (2, 2), height: 3), Self.key(0, 0)),
            Self.sprite(2, Box.tiles(5, 5, 1, size: (1, 3), height: 2), same),
        ]
        #expect(Self.failure { _ = try Self.plan(try Self.frame(sprites)) } == .invalidSprite(index: 2, .duplicateOrder(of: 0)))
    }

    // MARK: edge

    static let diamond = Projection(.diamond48x28)
    static let orthogonal = Projection(.orthogonal)

    @Test func `E-SORT-3 touching boxes are related: stacked, side by side, a flat box under one`() throws {
        for projection in Projection.corpus + [Projection.quarterStep] {
            // Stacked: the upper one is in front.
            let lower = Box.tiles(2, 2, 0, size: (1, 1), height: 1)
            let upper = Box.tiles(2, 2, 1, size: (1, 1), height: 1)
            #expect(try Self.relation(upper, lower, projection) == .inFront, "\(projection)")
            #expect(BoxOracle.verdict(upper, lower, projection) == .firstInFront)
            // A flat road under a box standing on it is behind it.
            let road = Box.tiles(0, 2, 0, size: (5, 1), height: 0)
            #expect(try Self.relation(road, lower, projection) == .behind, "\(projection)")
            #expect(BoxOracle.verdict(road, lower, projection) == .secondInFront)
            // Along j, which faces the viewer on every projection, the nearer neighbour is in front.
            let behind = Box.tiles(2, 1, 0, size: (1, 1), height: 2)
            #expect(try Self.relation(behind, lower, projection) == .behind, "\(projection)")
        }
        // Along i on a diamond the greater i is nearer; on the orthogonal grid i is across the view.
        let left = Box.tiles(1, 2, 0, size: (1, 1), height: 2)
        let right = Box.tiles(2, 2, 0, size: (1, 1), height: 1)
        #expect(try Self.relation(left, right, Self.diamond) == .behind)
        #expect(try Self.relation(left, right, Self.orthogonal) == .none)
    }

    @Test func `E-SORT-3 screen rectangles that only touch are not compared`() throws {
        // Side by side along i on the orthogonal grid: the rectangles share an edge and no area.
        let grid = try CorpusProjection.orthogonal.grid()
        let sprites = [
            Self.sprite(0, Box.tiles(1, 1, 0, size: (1, 1), height: 3), Self.key(2, 0)),
            Self.sprite(1, Box.tiles(2, 1, 0, size: (1, 1), height: 3), Self.key(1, 1)),
        ]
        let result = try SpriteOrder.sorted(of: sprites, projection: grid)
        #expect(result.pairTests == 0 && result.order == [1, 0])
        // A hundredth of a tile further and they overlap, and are compared: unrelated, still by key.
        var closer = sprites
        closer[1].grid?.i = 1.99
        let compared = try SpriteOrder.sorted(of: closer, projection: grid)
        #expect(compared.pairTests == 1 && compared.order == [1, 0])
    }

    @Test func `E-SORT-3 two flat boxes in one plane are not separated by it`() throws {
        for projection in Projection.corpus {
            let a = Box.tiles(0, 0, 1, size: (2, 2), height: 0)
            let b = Box.tiles(1, 1, 1, size: (2, 2), height: 0)
            // Never both ways round; the nearer centre is in front.
            let forward = try Self.relation(a, b, projection)
            #expect(forward == .behind, "\(projection)")
            #expect(try Self.relation(b, a, projection) == .inFront)
            // One flat box on another of the same place: nothing says which.
            #expect(try Self.relation(a, a, projection) == .none)
        }
    }

    @Test func `E-SORT-3 an axis seen edge-on does not separate`() throws {
        // On the orthogonal grid i is across the view: boxes apart along i alone are side by side, unrelated,
        // whatever their heights, touching or with a gap.
        for gap in [0, 1] {
            let a = Box.tiles(0, 0, 0, size: (1, 3), height: 3)
            let b = Box.tiles(1 + gap, 0, 0, size: (1, 3), height: 1)
            #expect(try Self.relation(a, b, Self.orthogonal) == .none)
            #expect(BoxOracle.verdict(a, b, Self.orthogonal) == .apart)
        }
    }

    /// `relation` against the brute force on every pair of the first 500 seeds, under `projection`.
    static func related(under projection: Projection) throws -> Int {
        let view = BoxSort.View(try projection.engine())
        var related = 0
        for seed in Self.seeds.prefix(500) {
            let judgement = BoxOracle.Judgement(BoxOracle.boxes(seed: seed), projection)
            let extents = judgement.boxes.map(Self.extent)
            for a in extents.indices {
                for b in extents.indices where b > a {
                    let expected: BoxSort.Relation =
                        switch judgement.verdicts[a][b] {
                        case .firstInFront: .inFront
                        case .secondInFront: .behind
                        case .apart, .undecided: .none
                        }
                    #expect(BoxSort.relation(extents[a], extents[b], view: view) == expected, "\(projection) seed \(seed): \(a) \(b)")
                    if expected != .none { related += 1 }
                }
            }
        }
        return related
    }

    @Test func `E-SORT-3 a height that leans sideways is held to the brute force too`() throws {
        // The view direction is (0.375, 0.625, 1): neither number is the other, and both come from k's x.
        let view = BoxSort.View(try Projection.leaning.engine())
        #expect(view.direction == SIMD3(0.375, 0.625, 1))
        #expect(try Self.related(under: .leaning) > 500)
    }

    @Test func `E-SORT-3 a projection whose axes run away from the viewer orders by them the other way`() throws {
        let projection = Projection.receding
        let grid = try projection.engine()
        let view = BoxSort.View(grid)
        #expect(view.direction.x < 0 && view.direction.y < 0 && view.direction.z == 1)
        #expect(try Self.related(under: projection) > 500)
        // Neighbours along i: the one at the greater i is behind; and a mover inside a box near its far end too.
        #expect(try Self.relation(Box.tiles(2, 0, 0, size: (1, 1), height: 1), Box.tiles(1, 0, 0, size: (1, 1), height: 1), projection) == .behind)
        let wide = BoxSort.Extent(min: SIMD3(0, 0, 0), max: SIMD3(4, 1, 1))
        let inside = BoxSort.Extent(min: SIMD3(3.5, 0.25, 0), max: SIMD3(3.9, 0.75, 1))
        #expect(BoxSort.relation(inside, wide, view: view) == .behind)
    }

    @Test func `E-SORT-3 a flat projection orders boxes by height alone`() throws {
        let flat = Projection.flat
        let low = Box.tiles(0, 0, 0, size: (2, 2), height: 1)
        let high = Box.tiles(1, 1, 2, size: (2, 2), height: 1)
        #expect(try Self.relation(low, high, flat) == .behind)
        #expect(BoxOracle.verdict(low, high, flat) == .secondInFront)
        // Footprints that overlap at one height: nothing decides, the key does.
        let beside = Box.tiles(1, 1, 0, size: (2, 2), height: 1)
        #expect(try Self.relation(low, beside, flat) == .none)
        let grid = try flat.engine()
        let sprites = [Self.sprite(0, beside, Self.key(1, 0)), Self.sprite(1, low, Self.key(0, 1))]
        #expect(try SpriteOrder.sorted(of: sprites, projection: grid).order == [1, 0])
        // A flat projection has no normal for height: two normals, i and j.
        #expect(BoxSort.View(grid).normals.count == 2)
    }

    @Test func `E-SORT-3 one boxed sprite and none compare nothing`() throws {
        let grid = try CorpusProjection.diamond2to1.grid()
        let keys = [Self.key(3, 1), Self.key(1, 2), Self.key(2, 3)]
        for boxed in [0, 1] {
            let sprites = keys.enumerated().map { index, key in
                Self.sprite(index, index < boxed ? Self.hut : nil, key, grid: GridPoint(i: 2, j: 2))
            }
            let result = try SpriteOrder.sorted(of: sprites, projection: grid)
            #expect(result.pairTests == 0 && result.cycles.isEmpty)
            #expect(result.order == [1, 2, 0])
        }
    }

    @Test func `E-SORT-3 the order is the same under any camera`() throws {
        var random = SplitMix64(seed: 0xCA3E)
        let (projection, judged) = Self.corpus[0]
        let grid = try projection.engine()
        for entry in judged.prefix(40) {
            let still = try Self.plan(FrameDescription(sprites: entry.sprites, projection: grid)).sprites.map(\.sprite)
            for _ in 0..<5 {
                let camera = try Camera(
                    scale: Double(Int.random(in: 25...400, using: &random)) / 100,
                    translation: ViewPoint(x: Double(Int.random(in: -500...500, using: &random)), y: Double(Int.random(in: -500...500, using: &random))),
                    pixelsPerPoint: 2)
                let moved = try Self.plan(FrameDescription(sprites: entry.sprites, projection: grid, camera: camera)).sprites.map(\.sprite)
                #expect(moved == still, "seed \(entry.seed)")
            }
        }
    }

    @Test func `E-SORT-3 boxes far from the origin order as at it`() throws {
        for (projection, judged) in Self.corpus {
            let grid = try projection.engine()
            for entry in judged.prefix(200) {
                let far = entry.sprites.map { sprite in
                    var sprite = sprite
                    sprite.grid?.i += 4096
                    sprite.grid?.j += 4096
                    return sprite
                }
                let near = try SpriteOrder.sorted(of: entry.sprites, projection: grid)
                let away = try SpriteOrder.sorted(of: far, projection: grid)
                #expect(away == near, "\(projection) seed \(entry.seed)")
            }
        }
    }

    @Test func `E-SORT-3 the oracle agrees with section 4's worked example`() throws {
        // Research section 4: a 1x3 wall A at i 0..1, j 0..3 and a 1x1 hut B at i 1..2, j 0..1 in front of it;
        // one to the right in i here, so the hut mirrored behind the wall's far end, at i 0..1, j 2..3, fits.
        let wall = Box.tiles(1, 0, 0, size: (1, 3), height: 1)
        let front = Box.tiles(2, 0, 0, size: (1, 1), height: 1)
        let back = Box.tiles(0, 2, 0, size: (1, 1), height: 1)
        for projection in [Projection(.diamond48x28), Projection(.diamond2to1)] {
            #expect(BoxOracle.verdict(wall, front, projection) == .secondInFront, "\(projection)")
            #expect(BoxOracle.verdict(wall, back, projection) == .firstInFront, "\(projection)")
            #expect(try Self.relation(wall, front, projection) == .behind)
            #expect(try Self.relation(wall, back, projection) == .inFront)
        }
        // Keyed by the front corner (max i + max j) the hut in front would be drawn first: 3 against 4.
        func frontCorner(_ box: Box) -> Int { (box.max[0] + box.max[1]) / BoxOracle.scale }
        #expect(frontCorner(front) < frontCorner(wall))
        // Seen from the front on the orthogonal grid, the three stand side by side.
        #expect(BoxOracle.verdict(wall, front, Self.orthogonal) == .apart)
    }

    // MARK: PERF

    /// Three hundred boxes on a 60 by 60 grid of one band that do not intersect, every one at a fractional point
    /// when `movers`.
    static func crowd(movers: Bool) -> [Sprite] {
        var random = SplitMix64(seed: movers ? 0x30_0E : 0x30_0B)
        var boxes = [Box]()
        while boxes.count < 300 {
            var box = Box.tiles(
                Int.random(in: 0...56, using: &random), Int.random(in: 0...56, using: &random), 0,
                size: (Int.random(in: 1...3, using: &random), Int.random(in: 1...3, using: &random)), height: Int.random(in: 0...3, using: &random))
            if movers {
                let jitter = Int.random(in: 1...99, using: &random)
                box.min[0] += jitter
                box.max[0] += jitter
            }
            if !boxes.contains(where: { $0.intersects(box) }) { boxes.append(box) }
        }
        return boxes.enumerated().map { index, box in Self.sprite(index, box, Self.key(Float(index % 17), index)) }
    }

    @Test func `E-SORT-3 Perf sorting 300 boxes`() throws {
        let grid = try CorpusProjection.diamond48x28.grid()
        let statics = Self.crowd(movers: false)
        let movers = Self.crowd(movers: true)
        let result = try SpriteOrder.sorted(of: statics, projection: grid)
        #expect(result.pairTests > 300)
        // Boxes on the ground form no cycle, so no report's allocations enter the count below.
        let fewer = try SpriteOrder.sorted(of: Array(statics.prefix(100)), projection: grid)
        #expect(result.cycles.isEmpty && fewer.cycles.isEmpty)
        // Both have pairs, so both build the relation's arrays: an empty array allocates nothing.
        #expect(fewer.pairTests > 0)
        #expect(result.order.sorted() == Array(0..<300))
        // Planning allocates per frame and never per box: the plan of 300 boxed sprites allocates what the plan
        // of 100 does.
        func allocations(_ sprites: [Sprite]) throws -> Int {
            let frame = FrameDescription(sprites: sprites, projection: grid)
            _ = try Self.plan(frame)
            let measured = try AllocationCounter.count { _ = try Self.plan(frame) }
            return try #require(measured, "this runtime has no allocation hook")
        }
        let few = try allocations(Array(statics.prefix(100)))
        let many = try allocations(statics)
        #expect(many == few, "\(many) for 300 boxed sprites, \(few) for 100")
        func time(_ sprites: [Sprite]) throws -> Double {
            let clock = ContinuousClock()  // lint:allow clock - a PERF time probe: printed for the perf step, never asserted
            let start = clock.now
            for _ in 0..<10 { _ = try SpriteOrder.sorted(of: sprites, projection: grid) }
            let elapsed = clock.now - start
            return Double(elapsed.components.seconds) * 100 + Double(elapsed.components.attoseconds) / 1e16
        }
        print("PERF sort.pair_tests_300_boxes \(result.pairTests) pairs count")
        print("PERF plan.allocations_300_boxed_sprites \(many - few) allocations count")
        print("PERF sort.time_300_boxes \(try time(statics)) ms time")
        print("PERF sort.time_300_movers \(try time(movers)) ms time")
    }
}
