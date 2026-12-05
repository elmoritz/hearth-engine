import HearthHarness
import Testing

@testable import HearthEngine

/// The order the box sort makes (E-SORT-6), its children (E-SORT-7) and its cycles (E-SORT-8), on the CPU.
struct BoxSortOrderTests {
    typealias Box = BoxOracle.Box
    typealias Projection = BoxOracle.Projection

    static let diamond = Projection(.diamond48x28)

    static func grid() throws -> GridProjection {
        try diamond.engine()
    }

    static func sprite(_ number: Int, _ box: Box?, _ key: SpriteOrder?, grid: GridPoint? = nil) -> Sprite {
        BoxSortTests.sprite(number, box, key, grid: grid)
    }

    static func key(_ depth: Float, _ id: Int, band: Int = 0, part: Int = 0) -> SpriteOrder {
        SpriteOrder(band: band, depth: depth, id: id, part: part)
    }

    static func ids(_ order: [Int], _ sprites: [Sprite]) -> [Int] {
        BoxSortTests.ids(order, sprites)
    }

    /// The three-box cycle on a diamond: A, a bar along j up at height 1, is behind B along i; B, along i on the
    /// ground, is behind C along j; C, a slab under A, is behind A along h. Each pair touches, none intersects.
    static func cycle(_ i: Int = 0, _ j: Int = 0) -> [Box] {
        [
            Box.tiles(i, j, 1, size: (1, 3), height: 1), Box.tiles(i + 1, j, 0, size: (2, 1), height: 2),
            Box.tiles(i, j + 1, 0, size: (3, 2), height: 1),
        ]
    }

    // MARK: E-SORT-6

    @Test func `E-SORT-6 one band of boxed and unboxed sprites gives one order on 1000 shuffles`() throws {
        let grid = try Self.grid()
        let boxes = BoxOracle.boxes(seed: 0x6E5, count: 8)
        var sprites = boxes.enumerated().map { index, box in Self.sprite(index, box, Self.key(Float(index % 3), index)) }
        for number in 0..<6 {
            sprites.append(Self.sprite(20 + number, nil, Self.key(Float(number % 4) - 0.5, 20 + number), grid: GridPoint(i: 3, j: 3)))
        }
        let expected = Self.ids(try SpriteOrder.sorted(of: sprites, projection: grid).order, sprites)
        #expect(try SpriteOrder.sorted(of: sprites, projection: grid).pairTests > 0)
        var random = SplitMix64(seed: 0x6E6)
        for _ in 0..<1000 {
            sprites.shuffle(using: &random)
            #expect(Self.ids(try SpriteOrder.sorted(of: sprites, projection: grid).order, sprites) == expected)
        }
    }

    @Test func `E-SORT-6 unrelated boxed pairs keep the key order`() throws {
        // Five boxes five tiles apart along i and j: no two screen rectangles meet.
        let sprites = (0..<5).map { index in
            Self.sprite(index, Box.tiles(index * 5, (4 - index) * 5, 0, size: (2, 2), height: 3), Self.key(Float(4 - index), index))
        }
        let result = try SpriteOrder.sorted(of: sprites, projection: try Self.grid())
        #expect(result.pairTests == 0)
        #expect(result.order == [4, 3, 2, 1, 0])
    }

    @Test func `E-SORT-6 the order is the least extension of the relation by key`() throws {
        let grid = try Self.grid()
        let view = BoxSort.View(grid)
        var checked = 0
        for entry in BoxSortTests.corpus[0].judged.prefix(1000) where entry.judgement.cycles.isEmpty {
            let order = try SpriteOrder.sorted(of: entry.sprites, projection: grid).order
            let extents = entry.judgement.boxes.map(BoxSortTests.extent)
            var drawn = Set<Int>()
            for index in order {
                // Every sprite whose predecessors are all drawn is free; the one drawn is the least key of them.
                let free = entry.sprites.indices.filter { candidate in
                    !drawn.contains(candidate) && extents.indices.allSatisfy { other in
                        drawn.contains(other) || other == candidate
                            || BoxSort.relation(extents[other], extents[candidate], view: view) != .behind
                    }
                }
                let least = free.min { entry.sprites[$0].order! < entry.sprites[$1].order! }
                #expect(index == least, "seed \(entry.seed)")
                drawn.insert(index)
            }
            checked += 1
        }
        #expect(checked > 900)
    }

    @Test func `E-SORT-6 a boxed key without a depth and without a grid is refused`() throws {
        var sprite = Self.sprite(0, Box.tiles(1, 1, 0, size: (1, 1), height: 1), SpriteOrder(id: 1))
        sprite.grid = nil
        // The depth is resolved first, so the missing grid point is the depth's fault.
        #expect(OrderTests.failure { _ = try SpriteOrder.sorted(of: [sprite], projection: try Self.grid()) } == .invalidSprite(index: 0, .depthWithoutGrid))
        let frame = FrameDescription(sprites: [sprite], projection: try Self.grid())
        #expect(OrderTests.failure { _ = try BoxSortTests.plan(frame) } == .invalidSprite(index: 0, .depthWithoutGrid))
    }

    @Test func `E-SORT-6 a duplicate key between a boxed and an unboxed sprite is refused`() throws {
        let same = Self.key(2, 9)
        let sprites = [
            Self.sprite(0, nil, Self.key(0, 1)), Self.sprite(1, nil, same, grid: GridPoint(i: 4, j: 4)),
            Self.sprite(2, Box.tiles(1, 1, 0, size: (1, 1), height: 1), same),
        ]
        #expect(OrderTests.failure { _ = try SpriteOrder.sorted(of: sprites, projection: try Self.grid()) } == .invalidSprite(index: 2, .duplicateOrder(of: 1)))
    }

    @Test func `E-SORT-6 an unboxed sprite keyed between two related boxes`() throws {
        // A stands behind B along i; the keys say B, then the unboxed U, then A.
        let a = Box.tiles(0, 0, 0, size: (1, 1), height: 2)
        let b = Box.tiles(1, 0, 0, size: (1, 1), height: 1)
        #expect(try BoxSortTests.relation(a, b, Self.diamond) == .behind)
        let sprites = [Self.sprite(0, b, Self.key(1, 1)), Self.sprite(1, nil, Self.key(2, 2)), Self.sprite(2, a, Self.key(3, 3))]
        // U is free at once and the least key free; A frees B.
        #expect(try SpriteOrder.sorted(of: sprites, projection: try Self.grid()).order == [1, 2, 0])
    }

    @Test func `E-SORT-6 equal depths of boxed sprites fall to the id`() throws {
        let sprites = [7, 3, 5, 1].enumerated().map { place, id in
            Self.sprite(place, Box.tiles(place * 6, 0, 0, size: (1, 1), height: 1), Self.key(0, id))
        }
        let result = try SpriteOrder.sorted(of: sprites, projection: try Self.grid())
        #expect(Self.ids(result.order, sprites) == [1, 3, 5, 7])
    }

    @Test func `E-SORT-6 a band without a box sorts as E-SORT-1`() throws {
        let grid = try Self.grid()
        var random = SplitMix64(seed: 0x6B1)
        var sprites = Self.cycle().enumerated().map { index, box in Self.sprite(index, box, Self.key(0, index, band: 0)) }
        var plain = [Sprite]()
        for number in 0..<20 {
            plain.append(Self.sprite(10 + number, nil, Self.key(Float(Int.random(in: -5...5, using: &random)), 10 + number, band: 1)))
        }
        sprites += plain
        let order = try SpriteOrder.sorted(of: sprites, projection: grid).order
        // Band 1 is the key alone, exactly as a frame without a box sorts it.
        let alone = try SpriteOrder.sorted(of: plain, projection: grid).order.map { $0 + 3 }
        #expect(Array(order.suffix(20)) == alone)
        #expect(alone == plain.indices.sorted { plain[$0].order! < plain[$1].order! }.map { $0 + 3 })
    }

    @Test func `E-SORT-6 sprites without a key still draw first in the order given`() throws {
        let sprites = [
            Self.sprite(0, Box.tiles(1, 0, 0, size: (1, 1), height: 1), Self.key(0, 1)), Self.sprite(1, nil, nil),
            Self.sprite(2, Box.tiles(0, 0, 0, size: (1, 1), height: 2), Self.key(5, 2)), Self.sprite(3, nil, nil),
        ]
        #expect(try SpriteOrder.sorted(of: sprites, projection: try Self.grid()).order == [1, 3, 2, 0])
    }

    // MARK: E-SORT-7

    /// A boxed sprite of three layers: a surface, a glow over it and a part turned about its middle.
    static func rigged(_ number: Int, _ box: Box, _ key: SpriteOrder) -> Sprite {
        var sprite = Self.sprite(number, box, key)
        sprite.stack = [
            .layer(SpriteLayer(fill: .color(RGBA8(UInt8(number), 0, 0)))),
            .layer(SpriteLayer(fill: .color(RGBA8(UInt8(number), 1, 0)), kind: .glow)),
            .layer(SpriteLayer(fill: .color(RGBA8(UInt8(number), 2, 0)), pose: .turned(degrees: 30, pivot: CanvasPoint(x: 4, y: 4)))),
        ]
        return sprite
    }

    @Test func `E-SORT-7 a boxed sprite's layers, glow and turned parts are contiguous in the draw list`() throws {
        let grid = try Self.grid()
        let boxes = Self.cycle() + [Box.tiles(0, 3, 0, size: (3, 1), height: 2), Box.tiles(0, -1, 0, size: (3, 1), height: 3)]
        let sprites = boxes.enumerated().map { index, box in Self.rigged(index, box, Self.key(Float(-index), index)) }
        let plan = try BoxSortTests.plan(FrameDescription(sprites: sprites, projection: grid))
        #expect(plan.sprites.map(\.sprite) == (try SpriteOrder.sorted(of: sprites, projection: grid).order))
        #expect(plan.sprites.map(\.draws) == (0..<5).map { ($0 * 3)..<($0 * 3 + 3) })
        // Each run of three is one sprite's, bottom first.
        for span in plan.sprites {
            let colors = span.draws.map { plan.draws[$0].source }
            #expect(colors == (0..<3).map { .color(RGBA8(UInt8(span.sprite), UInt8($0), 0)) })
        }
    }

    @Test func `E-SORT-7 slices of one asset sort as sortables of their own`() throws {
        // A fence in two slices across the yard, its back at j 0 and its front at j 3, and an animal between.
        let back = Box(min: [0, 0, 0], max: [300, 20, 200])
        let animal = Box.tiles(1, 1, 0, size: (1, 1), height: 1)
        let front = Box(min: [0, 280, 0], max: [300, 300, 200])
        // The keys say the front slice, the back slice, the animal.
        let sprites = [
            Self.sprite(0, animal, Self.key(0, 11)), Self.sprite(1, front, Self.key(0, 10, part: 0)),
            Self.sprite(2, back, Self.key(0, 10, part: 1)),
        ]
        let plan = try BoxSortTests.plan(FrameDescription(sprites: sprites, projection: try Self.grid()))
        #expect(plan.sprites.map(\.sprite) == [2, 0, 1])
    }

    @Test func `E-SORT-7 slices of one id without distinct parts are refused with boxes`() throws {
        let sprites = [
            Self.sprite(0, Box(min: [0, 0, 0], max: [300, 20, 200]), Self.key(0, 10)),
            Self.sprite(1, Box(min: [0, 280, 0], max: [300, 300, 200]), Self.key(0, 10)),
        ]
        let frame = FrameDescription(sprites: sprites, projection: try Self.grid())
        #expect(OrderTests.failure { _ = try BoxSortTests.plan(frame) } == .invalidSprite(index: 1, .duplicateOrder(of: 0)))
    }

    @Test func `E-SORT-7 pair tests do not grow with layers`() throws {
        let grid = try Self.grid()
        let boxes = BoxOracle.boxes(seed: 0x7A7)
        func scene(layers: Int) -> [Sprite] {
            boxes.enumerated().map { index, box in
                var sprite = Self.sprite(index, box, Self.key(0, index))
                sprite.stack = (0..<layers).map { .layer(SpriteLayer(fill: .color(RGBA8(UInt8(index), UInt8($0), 0)))) }
                return sprite
            }
        }
        let one = try SpriteOrder.sorted(of: scene(layers: 1), projection: grid)
        let sixteen = try SpriteOrder.sorted(of: scene(layers: 16), projection: grid)
        #expect(one == sixteen && one.pairTests > 0)
        #expect(try BoxSortTests.plan(FrameDescription(sprites: scene(layers: 16), projection: grid)).draws.count == boxes.count * 16)
    }

    @Test func `E-SORT-7 a boxed sprite that draws nothing keeps its place`() throws {
        let grid = try Self.grid()
        // A chain along i: each box behind the next; the keys say the reverse.
        let sprites = (0..<3).map { index in Self.sprite(index, Box.tiles(index, 0, 0, size: (1, 1), height: 3 - index), Self.key(Float(-index), index)) }
        let shown = try BoxSortTests.plan(FrameDescription(sprites: sprites, projection: grid))
        #expect(shown.sprites.map(\.sprite) == [0, 1, 2])
        let hides: [(inout Sprite) -> Void] = [{ $0.alpha = 0 }, { $0.rect.width = 0 }]
        for hidden in hides {
            var faded = sprites
            hidden(&faded[1])
            let plan = try BoxSortTests.plan(FrameDescription(sprites: faded, projection: grid))
            #expect(plan.sprites.map(\.sprite) == [0, 1, 2])
            #expect(plan.sprites[1].draws.isEmpty && plan.draws.count == 4)
        }
    }

    // MARK: E-SORT-8

    @Test func `E-SORT-8 a three-box cycle is broken one way on 1000 shuffles and reported once`() throws {
        let grid = try Self.grid()
        let boxes = Self.cycle()
        // The brute force sees the cycle too: each box in front of the next.
        #expect(BoxOracle.Judgement(boxes, Self.diamond).cycles == [[0, 1, 2]])
        #expect(BoxOracle.verdict(boxes[0], boxes[1], Self.diamond) == .secondInFront)
        #expect(BoxOracle.verdict(boxes[1], boxes[2], Self.diamond) == .secondInFront)
        #expect(BoxOracle.verdict(boxes[2], boxes[0], Self.diamond) == .secondInFront)
        var sprites = boxes.enumerated().map { index, box in Self.sprite(index, box, Self.key(Float(index * 2 % 3), 1 + index)) }
        let first = try SpriteOrder.sorted(of: sprites, projection: grid)
        #expect(first.cycles == [SortCycle(band: 0, ids: [1, 2, 3])])
        let expected = Self.ids(first.order, sprites)
        var random = SplitMix64(seed: 0x8C1)
        for _ in 0..<1000 {
            sprites.shuffle(using: &random)
            let result = try SpriteOrder.sorted(of: sprites, projection: grid)
            #expect(Self.ids(result.order, sprites) == expected)
            #expect(result.cycles == first.cycles)
        }
        // The plan keeps what it found.
        #expect(try BoxSortTests.plan(FrameDescription(sprites: sprites, projection: grid)).sortCycles == first.cycles)
    }

    @Test func `E-SORT-8 a frame without a cycle reports none`() throws {
        var seeds = 0
        for (projection, judged) in BoxSortTests.corpus {
            let grid = try projection.engine()
            for entry in judged.prefix(1000) where entry.judgement.cycles.isEmpty {
                #expect(try SpriteOrder.sorted(of: entry.sprites, projection: grid).cycles.isEmpty, "\(projection) seed \(entry.seed)")
                seeds += 1
            }
        }
        #expect(seeds > 2900)
        // Nor does a frame without a box, or a plan of one.
        #expect(try BoxSortTests.plan(FrameDescription(sprites: [Self.sprite(0, nil, Self.key(0, 0))])).sortCycles.isEmpty)
    }

    @Test func `E-SORT-8 two cycles in one band and one in another are three reports`() throws {
        var sprites = [Sprite]()
        for (copy, (band, offset)) in [(0, 10), (0, 0), (1, 20)].enumerated() {
            for (index, box) in Self.cycle(offset).enumerated() {
                sprites.append(Self.sprite(sprites.count, box, Self.key(0, 1 + copy * 3 + index, band: band)))
            }
        }
        let result = try SpriteOrder.sorted(of: sprites, projection: try Self.grid())
        // By band, then by ids.
        #expect(result.cycles == [SortCycle(band: 0, ids: [1, 2, 3]), SortCycle(band: 0, ids: [4, 5, 6]), SortCycle(band: 1, ids: [7, 8, 9])])
        #expect(result.order.count == 9)
    }

    @Test func `E-SORT-8 the break draws the cycle's smallest key first`() throws {
        // Keys C < B < A: C is drawn first and its edge from B ignored; C frees A, A frees B.
        let boxes = Self.cycle()
        let sprites = [Self.sprite(0, boxes[0], Self.key(0, 3)), Self.sprite(1, boxes[1], Self.key(0, 2)), Self.sprite(2, boxes[2], Self.key(0, 1))]
        #expect(try SpriteOrder.sorted(of: sprites, projection: try Self.grid()).order == [2, 0, 1])
        // Keys A < B < C: A first, then B, then C.
        let ascending = [Self.sprite(0, boxes[0], Self.key(0, 1)), Self.sprite(1, boxes[1], Self.key(0, 2)), Self.sprite(2, boxes[2], Self.key(0, 3))]
        #expect(try SpriteOrder.sorted(of: ascending, projection: try Self.grid()).order == [0, 1, 2])
    }

    @Test func `E-SORT-8 a cycle among other boxes leaves every other pair in order`() throws {
        // The cycle one tile along j, a wall behind it and a wall in front of it, and a box before and after.
        let boxes = Self.cycle(0, 1) + [
            Box.tiles(0, 0, 0, size: (3, 1), height: 3), Box.tiles(0, 4, 0, size: (3, 1), height: 3),
            Box.tiles(-2, 1, 0, size: (1, 3), height: 4), Box.tiles(4, 1, 0, size: (1, 3), height: 1),
        ]
        let judgement = BoxOracle.Judgement(boxes, Self.diamond)
        #expect(judgement.cycles == [[0, 1, 2]])
        var random = SplitMix64(seed: 0x8C4)
        for _ in 0..<50 {
            let sprites = boxes.enumerated().map { index, box in Self.sprite(index, box, Self.key(Float(Int.random(in: -9...9, using: &random)), index)) }
            let result = try SpriteOrder.sorted(of: sprites, projection: try Self.grid())
            #expect(result.cycles == [SortCycle(band: 0, ids: [0, 1, 2])])
            var place = [Int](repeating: 0, count: boxes.count)
            for (position, index) in result.order.enumerated() { place[index] = position }
            var related = 0
            for a in boxes.indices {
                for b in boxes.indices where b > a && !judgement.inOneCycle(a, b) {
                    switch judgement.verdicts[a][b] {
                    case .firstInFront: #expect(place[a] > place[b], "\(a) \(b)"); related += 1
                    case .secondInFront: #expect(place[b] > place[a], "\(a) \(b)"); related += 1
                    default: break
                    }
                }
            }
            #expect(related > 0, "\(related) related pairs outside the cycle")
        }
    }

    @Test func `E-SORT-8 a cycle with a slice pair of one id names the id once`() throws {
        // B in two slices of one asset, id 2, parts 0 and 1.
        let boxes = Self.cycle()
        let sprites = [
            Self.sprite(0, boxes[0], Self.key(0, 1)), Self.sprite(1, Box.tiles(1, 0, 0, size: (1, 1), height: 2), Self.key(0, 2, part: 0)),
            Self.sprite(2, Box.tiles(2, 0, 0, size: (1, 1), height: 2), Self.key(0, 2, part: 1)), Self.sprite(3, boxes[2], Self.key(0, 3)),
        ]
        let result = try SpriteOrder.sorted(of: sprites, projection: try Self.grid())
        #expect(result.cycles.count == 1)
        #expect(result.cycles.first?.ids == [1, 2, 3])
    }

    @Test func `E-SORT-8 a cycle of boxes at one depth`() throws {
        // No depth of their own: every key the grid's depth of its ground corner (B and C share one).
        let boxes = Self.cycle()
        let sprites = boxes.enumerated().map { index, box in Self.sprite(index, box, SpriteOrder(id: 3 - index)) }
        let result = try SpriteOrder.sorted(of: sprites, projection: try Self.grid())
        #expect(result.cycles == [SortCycle(band: 0, ids: [1, 2, 3])])
        #expect(result.order.count == 3 && Set(result.order) == [0, 1, 2])
        // At one explicit depth the smallest id is drawn first.
        let level = boxes.enumerated().map { index, box in Self.sprite(index, box, Self.key(4, 3 - index)) }
        #expect(try SpriteOrder.sorted(of: level, projection: try Self.grid()).order == [2, 0, 1])
    }
}
