@testable import HearthEngine
import HearthHarness
import Testing

/// The order key on the CPU (E-SORT-1, E-SORT-2) and what it does to the split of a frame (E-BATCH-5).
struct OrderTests {
    static let target = RenderTarget(width: 64, height: 64)
    static let rect = PixelRect(x: 0, y: 0, width: 8, height: 8)

    static func key(_ band: Int = 0, _ depth: Float, _ id: Int, _ part: Int = 0) -> SpriteOrder {
        SpriteOrder(band: band, depth: depth, id: id, part: part)
    }

    /// A sprite of two colour layers that name it: (`number`, 0, 0) under (`number`, 1, 0).
    static func sprite(_ number: Int, _ order: SpriteOrder?) -> Sprite {
        Sprite(
            rect: rect,
            layers: [SpriteLayer(fill: .color(RGBA8(UInt8(number % 256), 0, UInt8(number / 256)))), SpriteLayer(fill: .color(RGBA8(UInt8(number % 256), 1, UInt8(number / 256))))],
            order: order)
    }

    static func plan(_ sprites: [Sprite], options: RenderOptions = RenderOptions(), table: TextureTable = .empty) throws(EngineError) -> FramePlan {
        try FramePlan(frame: FrameDescription(sprites: sprites), target: target, options: options, table: table)
    }

    /// The number of the sprite each draw belongs to, from the colour its layers carry.
    static func numbers(_ plan: FramePlan) -> [Int] {
        plan.draws.compactMap { draw in
            if case .color(let color) = draw.source { Int(color.r) + Int(color.b) * 256 } else { nil }
        }
    }

    static func failure(_ body: () throws -> Void) -> EngineError? {
        do {
            try body()
            return nil
        } catch {
            return error as? EngineError
        }
    }

    /// A scene with deliberate ties: sprites at one depth told apart by id, in one band and depth, and slices of
    /// one id told apart by part alone.
    static let tied: [Sprite] = {
        var sprites = [Sprite]()
        for id in 0..<12 {
            sprites.append(sprite(sprites.count, key(0, 5, id)))
        }
        for id in 0..<6 {
            sprites.append(sprite(sprites.count, key(1, Float(id / 2), 100 + id)))
        }
        for part in 0..<4 {
            sprites.append(sprite(sprites.count, key(1, 7, 200, part)))
        }
        sprites.append(sprite(sprites.count, key(1, 7, 199, 9)))
        return sprites
    }()

    @Test func `E-SORT-1 the consumer's bands and depth key order a scene exactly`() throws {
        // The consumer's key (C-MAP-3): a band per kind of thing, depth (x + y) * 100 on the grid, the tile as id.
        let bands = [0, 10, 20, 25, 40, 10000]
        var sprites = [Sprite]()
        var tuples = [(band: Int, depth: Int, id: Int, index: Int)]()
        var random = SplitMix64(seed: 0x5081)
        var cells = bands.flatMap { band in (0..<64).map { (band, $0 % 8, $0 / 8) } }
        cells.shuffle(using: &random)
        for (index, (band, x, y)) in cells.enumerated() {
            sprites.append(Self.sprite(index, Self.key(band, Float((x + y) * 100), y * 8 + x)))
            tuples.append((band, (x + y) * 100, y * 8 + x, index))
        }
        // The expected order from the integers, not from the engine's comparison.
        let expected = tuples.sorted { ($0.band, $0.depth, $0.id) < ($1.band, $1.depth, $1.id) }.map(\.index)
        #expect(try SpriteOrder.drawOrder(of: sprites) == expected)
        #expect(Self.numbers(try Self.plan(sprites)) == expected.flatMap { [$0, $0] })
    }

    @Test func `E-SORT-1 a scene of ordered sprites is drawn by the key alone`() throws {
        var random = SplitMix64(seed: 0x5082)
        let keys = (0..<40).map { Self.key($0 % 3, Float(($0 * 7) % 11) - 5, $0) }
        let expected = keys.indices.sorted { keys[$0] < keys[$1] }
        for _ in 0..<1000 {
            var submitted = Array(keys.indices)
            submitted.shuffle(using: &random)
            let plan = try Self.plan(submitted.map { Self.sprite($0, keys[$0]) })
            // Every sprite's two layers together, bottom first, in key order whatever the submission order.
            #expect(Self.numbers(plan) == expected.flatMap { [$0, $0] })
            #expect(plan.draws.enumerated().allSatisfy { $1.source == .color(RGBA8(UInt8(expected[$0 / 2]), UInt8($0 % 2), 0)) })
            // The spans name the sprite as submitted, in draw order.
            #expect(plan.sprites.map { submitted[$0.sprite] } == expected)
            #expect(plan.sprites.map(\.draws) == expected.indices.map { ($0 * 2)..<($0 * 2 + 2) })
        }
    }

    @Test func `E-SORT-1 a depth that is not finite is refused`() throws {
        for depth in [Float.nan, .infinity, -.infinity, .signalingNaN] {
            let sprites = [Self.sprite(0, Self.key(0, 1, 1)), Self.sprite(1, nil), Self.sprite(2, Self.key(0, depth, 2))]
            #expect(Self.failure { _ = try Self.plan(sprites) } == .invalidSprite(index: 2, .valueNotFinite("order.depth")), "\(depth)")
            #expect(Self.failure { _ = try SpriteOrder.drawOrder(of: sprites) } == .invalidSprite(index: 2, .valueNotFinite("order.depth")))
            #expect(Self.failure { _ = try SpriteOrder.drawOrder(of: sprites, tieBreak: false) } == .invalidSprite(index: 2, .valueNotFinite("order.depth")))
            // The description's own rule says the same of the sprite alone.
            #expect(throws: SpriteFault.valueNotFinite("order.depth")) { try sprites[2].checkedLayers() }
        }
        #expect(SpriteFault.duplicateOrder(of: 3).description == "its order key is sprite 3's")
    }

    @Test func `E-SORT-1 two sprites with one key are refused`() throws {
        let same = Self.key(2, 4.5, 7, 1)
        // Adjacent, apart, and behind sprites without a key: the later one is refused and names the earlier.
        #expect(Self.failure { _ = try Self.plan([Self.sprite(0, same), Self.sprite(1, same)]) } == .invalidSprite(index: 1, .duplicateOrder(of: 0)))
        let apart = [Self.sprite(0, nil), Self.sprite(1, same), Self.sprite(2, Self.key(2, 4.5, 8, 1)), Self.sprite(3, Self.key(0, 0, 0)), Self.sprite(4, same)]
        #expect(Self.failure { _ = try Self.plan(apart) } == .invalidSprite(index: 4, .duplicateOrder(of: 1)))
        // Three of one key: the first pair.
        #expect(Self.failure { _ = try Self.plan([Self.sprite(0, same), Self.sprite(1, same), Self.sprite(2, same)]) } == .invalidSprite(index: 1, .duplicateOrder(of: 0)))
        // -0 and 0 are one depth, so they are one key.
        #expect(Self.failure { _ = try Self.plan([Self.sprite(0, Self.key(0, 0, 1)), Self.sprite(1, Self.key(0, -0.0, 1))]) } == .invalidSprite(index: 1, .duplicateOrder(of: 0)))
        // One field apart is another key.
        for other in [Self.key(3, 4.5, 7, 1), Self.key(2, Float(4.5).nextUp, 7, 1), Self.key(2, 4.5, 6, 1), Self.key(2, 4.5, 7, 0)] {
            #expect(try Self.plan([Self.sprite(0, same), Self.sprite(1, other)]).draws.count == 4)
        }
        // Sprites without a key are never duplicates of each other.
        #expect(try Self.plan([Self.sprite(0, nil), Self.sprite(1, nil)]).draws.count == 4)
    }

    @Test func `E-SORT-1 any float depth is honoured`() throws {
        let tiny = Float.leastNonzeroMagnitude
        let depths: [Float] = [
            -.greatestFiniteMagnitude, -1e30, -2.5, -1, (-1 as Float).nextUp, -tiny, 0, tiny, Float.leastNormalMagnitude, 0.1, (0.1 as Float).nextUp, 1, 1.5,
            16_777_216, 16_777_218, 1e30, .greatestFiniteMagnitude,
        ]
        var random = SplitMix64(seed: 0x5083)
        var submitted = Array(depths.indices)
        submitted.shuffle(using: &random)
        let order = try SpriteOrder.drawOrder(of: submitted.map { Self.sprite($0, Self.key(0, depths[$0], 100 - $0)) })
        // Ascending depth, although the ids descend: the depth is compared as the number it is.
        #expect(order.map { submitted[$0] } == Array(depths.indices))
        // -0 and 0 are equal, so the id decides, either way round.
        #expect(try SpriteOrder.drawOrder(of: [Self.sprite(0, Self.key(0, 0, 2)), Self.sprite(1, Self.key(0, -0.0, 1))]) == [1, 0])
        #expect(try SpriteOrder.drawOrder(of: [Self.sprite(0, Self.key(0, -0.0, 2)), Self.sprite(1, Self.key(0, 0, 1))]) == [1, 0])
        #expect(Self.key(0, 0, 1) == Self.key(0, -0.0, 1) && Self.key(0, 0, 1).hashValue == Self.key(0, -0.0, 1).hashValue)
        // Band, id and part at the ends of Int; the band is outermost, then depth, id, part.
        let ends = [
            Self.key(.max, -5, .min, .min), Self.key(.min, 9, .max, .max), Self.key(0, 1, .max, .min), Self.key(0, 1, .max, .max),
            Self.key(0, 1, .min, .max), Self.key(0, 0.5, .max, .max),
        ]
        #expect(try SpriteOrder.drawOrder(of: ends.enumerated().map { Self.sprite($0, $1) }) == [1, 5, 4, 2, 3, 0])
        #expect(SpriteOrder(depth: 3, id: 4) == Self.key(0, 3, 4, 0))
    }

    @Test func `E-SORT-1 sprites without an order draw first in the order given`() throws {
        // None ordered: the order given, as before the key existed, and nothing is sorted.
        let plain = (0..<6).map { Self.sprite(5 - $0, nil) }
        #expect(try SpriteOrder.drawOrder(of: plain) == [0, 1, 2, 3, 4, 5])
        #expect(Self.numbers(try Self.plan(plain)) == [5, 5, 4, 4, 3, 3, 2, 2, 1, 1, 0, 0])
        #expect(try Self.plan(plain).sprites.map(\.sprite) == [0, 1, 2, 3, 4, 5])
        // Mixed: the unordered first, in place; then the keyed by key.
        let mixed = [Self.sprite(0, Self.key(0, 9, 1)), Self.sprite(1, nil), Self.sprite(2, Self.key(0, 3, 2)), Self.sprite(3, nil), Self.sprite(4, Self.key(-1, 50, 3))]
        #expect(try SpriteOrder.drawOrder(of: mixed) == [1, 3, 4, 2, 0])
        #expect(Self.numbers(try Self.plan(mixed)) == [1, 1, 3, 3, 4, 4, 2, 2, 0, 0])
        #expect(try SpriteOrder.drawOrder(of: []) == [])
        #expect(try Self.plan([]).draws.isEmpty)
        #expect(try Self.plan([]).sprites.isEmpty)
        #expect(try SpriteOrder.drawOrder(of: [Self.sprite(0, Self.key(0, 1, 1))]) == [0])
        #expect(try SpriteOrder.drawOrder(of: [Self.sprite(0, nil)]) == [0])
        // A sprite with nothing to draw still has its span, empty, at its place.
        let hidden = [Self.sprite(0, Self.key(0, 2, 1)), Sprite(rect: Self.rect, layers: [], order: Self.key(0, 1, 2)), Sprite(rect: PixelRect(x: 0, y: 0, width: 0, height: 4), layers: [SpriteLayer(fill: .color(.red))], order: Self.key(0, 0, 3))]
        #expect(try Self.plan(hidden).sprites == [
            FramePlan.SpriteSpan(sprite: 2, draws: 0..<0), FramePlan.SpriteSpan(sprite: 1, draws: 0..<0), FramePlan.SpriteSpan(sprite: 0, draws: 0..<2),
        ])
    }

    @Test func `E-SORT-1 the key is a strict total order`() throws {
        var random = SplitMix64(seed: 0x5084)
        func any() -> SpriteOrder {
            // A small range, so ties in every field are common.
            Self.key(Int.random(in: -1...1, using: &random), [-1.5, -0.0, 0, 0.25, 3][Int.random(in: 0..<5, using: &random)], Int.random(in: 0...2, using: &random), Int.random(in: 0...1, using: &random))
        }
        for _ in 0..<1000 {
            let (a, b, c) = (any(), any(), any())
            #expect(!(a < a))
            #expect([a < b, a == b, b < a].filter { $0 }.count == 1)
            if a < b && b < c { #expect(a < c) }
            if a == b { #expect(a.hashValue == b.hashValue && !(a < b) && !(b < a)) }
            #expect((a < b) == (b > a) && (a <= b) == !(b < a))
        }
        for _ in 0..<1000 {
            // Distinct keys in any order: a permutation, sorted, and the same sprites first whatever the input order.
            var keys = Set<SpriteOrder>()
            for _ in 0..<Int.random(in: 0...12, using: &random) { keys.insert(any()) }
            var sprites = keys.enumerated().map { Self.sprite($0, $1) } + (0..<Int.random(in: 0...3, using: &random)).map { Self.sprite(100 + $0, nil) }
            sprites.shuffle(using: &random)
            let order = try SpriteOrder.drawOrder(of: sprites)
            #expect(order.sorted() == Array(sprites.indices))
            let drawn = order.map { sprites[$0] }
            let keyed = drawn.compactMap(\.order)
            #expect(drawn.prefix(drawn.count - keyed.count).allSatisfy { $0.order == nil })
            #expect(zip(keyed, keyed.dropFirst()).allSatisfy { $0 < $1 })
            #expect(keyed == keys.sorted())
            // The unordered keep the order given.
            #expect(order.filter { sprites[$0].order == nil } == sprites.indices.filter { sprites[$0].order == nil })
        }
    }

    @Test func `E-SORT-2 1000 shuffles of a scene with tied depths give one draw list`() throws {
        var random = SplitMix64(seed: 0x5085)
        let reference = try Self.plan(Self.tied)
        // Ids ascend within a depth, parts within an id, the lower id below the slices.
        #expect(Self.numbers(reference) == (Array(0..<12) + Array(12..<18) + [22] + Array(18..<22)).flatMap { [$0, $0] })
        for _ in 0..<1000 {
            var shuffled = Self.tied
            shuffled.shuffle(using: &random)
            let plan = try Self.plan(shuffled)
            #expect(plan.draws == reference.draws && plan.places == reference.places && plan.batches == reference.batches)
            #expect(plan.instances == reference.instances)
        }
    }

    @Test func `E-SORT-2 control without the id the tied sprites swap`() throws {
        var random = SplitMix64(seed: 0x5086)
        var options = RenderOptions()
        options.controls.orderTieBreak = false
        var lists = Set<[Int]>()
        for _ in 0..<1000 {
            var shuffled = Self.tied
            shuffled.shuffle(using: &random)
            let numbers = Self.numbers(try Self.plan(shuffled, options: options))
            lists.insert(numbers)
            // Still sorted by band and depth; only the ties move, and they follow the submission order.
            let drawn = numbers.enumerated().filter { $0.offset % 2 == 0 }.map { Self.tied[$0.element] }
            #expect(zip(drawn, drawn.dropFirst()).allSatisfy { ($0.order?.band ?? 0, $0.order?.depth ?? 0) <= ($1.order?.band ?? 0, $1.order?.depth ?? 0) })
            let submitted = shuffled.filter { $0.order?.depth == 5 && $0.order?.band == 0 }
            #expect(Array(drawn.prefix(12)) == submitted)
        }
        #expect(lists.count > 900)
        // Without the id a repeated key is not refused either: nothing is left to tell it by.
        let same = Self.key(0, 1, 1)
        #expect(try Self.plan([Self.sprite(0, same), Self.sprite(1, same)], options: options).draws.count == 4)
    }

    @Test func `E-SORT-2 a tie nothing breaks is refused, never drawn in either order`() throws {
        var random = SplitMix64(seed: 0x5087)
        var broken = Self.tied
        broken[3].order = broken[8].order
        for _ in 0..<1000 {
            var shuffled = broken
            shuffled.shuffle(using: &random)
            let first = try #require(shuffled.firstIndex { $0 == broken[3] || $0 == broken[8] })
            let second = try #require(shuffled.lastIndex { $0 == broken[3] || $0 == broken[8] })
            #expect(Self.failure { _ = try Self.plan(shuffled) } == .invalidSprite(index: second, .duplicateOrder(of: first)))
        }
    }

    @Test func `E-SORT-2 every sprite at one depth`() throws {
        var random = SplitMix64(seed: 0x5088)
        // All at one depth, fully overlapping: the id alone orders them.
        let ids = [40, 3, 17, -6, 0, 99, 1]
        let sprites = ids.enumerated().map { Self.sprite($0, Self.key(0, 2.5, $1)) }
        let expected = ids.indices.sorted { ids[$0] < ids[$1] }
        for _ in 0..<1000 {
            var submitted = Array(sprites.indices)
            submitted.shuffle(using: &random)
            #expect(Self.numbers(try Self.plan(submitted.map { sprites[$0] })) == expected.flatMap { [$0, $0] })
        }
        // Two sprites, either way round.
        let pair = [Self.sprite(0, Self.key(0, 1, 2)), Self.sprite(1, Self.key(0, 1, 1))]
        #expect(Self.numbers(try Self.plan(pair)) == [1, 1, 0, 0])
        #expect(Self.numbers(try Self.plan(pair.reversed())) == [1, 1, 0, 0])
    }

    @Test func `E-BATCH-5 the split is the same on 1000 shuffles of submission order`() throws {
        let K = FramePlan.textureSetCapacity
        var sizes = [TextureID: (width: Int, height: Int)]()
        for page in 0...K { sizes[TextureID("page/\(page)")] = (8, 8) }
        let table = TextureTable.testing(resident: sizes)
        // K + 1 pages in one blend group, each sprite on its own page, the depth descending with the page number.
        let sprites = (0...K).map { page in
            Sprite(rect: Self.rect, layers: [SpriteLayer(fill: .texture(TextureID("page/\(page)")))], order: Self.key(0, Float(K - page), page))
        }
        let reference = try Self.plan(sprites, table: table)
        #expect(reference.batches.count == 2)
        #expect(reference.batches.map(\.draws) == [0..<K, K..<(K + 1)])
        // The set follows the draw order (the deepest sprite's page first), not slot numbers or names.
        let slots = (0...K).map { table.index[TextureID("page/\($0)")] ?? -1 }
        #expect(reference.batches.map(\.textures) == [(1...K).reversed().map { slots[$0] }, [slots[0]]])
        var random = SplitMix64(seed: 0xBA7C_5005)
        for _ in 0..<1000 {
            var shuffled = sprites
            shuffled.shuffle(using: &random)
            let plan = try Self.plan(shuffled, table: table)
            #expect(plan.batches == reference.batches && plan.instances == reference.instances)
        }
        // Without an order key the submission order is the draw order, and the split follows it.
        var plain = sprites
        for index in plain.indices { plain[index].order = nil }
        let unordered = try Self.plan(plain, table: table)
        #expect(unordered.batches.count == 2 && unordered.batches.map(\.textures) == [(0..<K).map { slots[$0] }, [slots[K]]])
    }
}
