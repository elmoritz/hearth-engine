import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-GRID-3, -5, -6 on the frame plan, with no device: where a sprite on the grid is drawn, in which order, and
/// that a frame without grid points is planned as it always was.
@Suite struct GridPlanTests {
    static let target = RenderTarget(width: 64, height: 64)

    static func plan(_ frame: FrameDescription, options: RenderOptions = RenderOptions()) throws(EngineError) -> FramePlan {
        try FramePlan(frame: frame, target: target, options: options, table: .empty)
    }

    static func failure(_ frame: FrameDescription, options: RenderOptions = RenderOptions()) -> EngineError? {
        do throws(EngineError) {
            _ = try plan(frame, options: options)
            return nil
        } catch {
            return error
        }
    }

    /// A sprite of one colour layer that names it.
    static func sprite(_ number: Int, rect: PixelRect = PixelRect(x: -4, y: -8, width: 8, height: 8), order: SpriteOrder? = nil, grid: GridPoint? = nil) -> Sprite {
        Sprite(rect: rect, layers: [SpriteLayer(fill: .color(RGBA8(UInt8(number % 256), UInt8(number / 256), 9)))], order: order, grid: grid)
    }

    /// The number of the sprite each draw belongs to.
    static func numbers(_ plan: FramePlan) -> [Int] {
        plan.draws.compactMap { draw in
            if case .color(let color) = draw.source { Int(color.r) + Int(color.g) * 256 } else { nil }
        }
    }

    static func randomSprite(_ random: inout SplitMix64, _ number: Int) -> Sprite {
        var layers = [SpriteLayer(fill: .color(RGBA8(UInt8(number % 256), UInt8(number / 256), 9)))]
        if random.next() % 2 == 0 {
            layers.append(SpriteLayer(
                fill: .color(.white), kind: .glow, intensity: 0.5,
                pose: .turned(degrees: Float.random(in: -180...180, using: &random), pivot: CanvasPoint(x: Float.random(in: 0...16, using: &random), y: Float.random(in: 0...16, using: &random)))))
        }
        return Sprite(
            rect: PixelRect(
                x: Float.random(in: -40...40, using: &random), y: Float.random(in: -40...40, using: &random),
                width: Float.random(in: 1...32, using: &random), height: Float.random(in: 1...32, using: &random)),
            layers: layers, alpha: Float.random(in: 0.25...1, using: &random),
            canvas: random.next() % 2 == 0 ? nil : CanvasSize(width: 16, height: 16),
            mirrorAxis: random.next() % 3 == 0 ? Float.random(in: 0...16, using: &random) : nil)
    }

    // MARK: E-GRID-3

    @Test func `E-GRID-3 the plan places a grid sprite at the projected point`() throws {
        var random = SplitMix64(seed: 0x6703_0001)
        let projections = try GridProjectionTests.projections(origin: WorldPoint(x: 31.5, y: 12.25))
        for index in 0..<1000 {
            let projection = projections[index % 3]
            var onGrid = [Sprite](), inWorld = [Sprite]()
            for number in 0..<Int.random(in: 1...4, using: &random) {
                var sprite = Self.randomSprite(&random, number)
                let point = GridPoint(
                    i: Double(Int.random(in: -256...256, using: &random)) / 8, j: Double(Int.random(in: -256...256, using: &random)) / 8,
                    h: Double(Int.random(in: 0...16, using: &random)) / 4)
                var twin = sprite
                twin.rect = projection.placed(sprite.rect, at: point)
                sprite.grid = point
                onGrid.append(sprite)
                inWorld.append(twin)
            }
            let placed = try Self.plan(FrameDescription(sprites: onGrid, projection: projection))
            // The twin needs no projection at all.
            let twin = try Self.plan(FrameDescription(sprites: inWorld))
            #expect(placed.places == twin.places && placed.draws == twin.draws && placed.batches == twin.batches)
            #expect(placed.places.count >= onGrid.count)
        }
        // Known numbers: 8 by 8, standing on its foot, at grid (2, 3, 1) of the (48, 28) diamond from (100, 50).
        let diamond = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 100, y: 50))
        let known = try Self.plan(FrameDescription(sprites: [Self.sprite(1, grid: GridPoint(i: 2, j: 3, h: 1))], projection: diamond))
        #expect(known.places[0].topLeft == SIMD2(72, 98) && known.places[0].bottomRight == SIMD2(80, 106))
        #expect(diamond.placed(PixelRect(x: -4, y: -8, width: 8, height: 8), at: GridPoint(i: 2, j: 3, h: 1)) == PixelRect(x: 72, y: 98, width: 8, height: 8))
        // The sum is taken in Double and narrowed once: half a pixel survives next to a large origin.
        let far = try CorpusProjection.orthogonal.grid(origin: WorldPoint(x: 4096.5, y: 0.25))
        #expect(far.placed(PixelRect(x: 0.25, y: 0.5, width: 3, height: 5), at: GridPoint(i: 1, j: 2, h: 1)) == PixelRect(x: 4128.75, y: 48.75, width: 3, height: 5))
    }

    @Test func `E-GRID-3 a grid point without a projection or not finite is refused`() throws {
        let diamond = try CorpusProjection.diamond48x28.grid()
        let world = Self.sprite(0)
        // Without a projection, the sprite that has the grid point is named.
        #expect(Self.failure(FrameDescription(sprites: [world, Self.sprite(1, grid: GridPoint(i: 1, j: 1))])) == .invalidSprite(index: 1, .gridWithoutProjection))
        #expect(Self.failure(FrameDescription(sprites: [world, Self.sprite(1, grid: GridPoint(i: 1, j: 1))], projection: diamond)) == nil)
        for bad in [Double.nan, .infinity, -.infinity] {
            for (name, point) in [("grid.i", GridPoint(i: bad, j: 0)), ("grid.j", GridPoint(i: 0, j: bad)), ("grid.h", GridPoint(i: 0, j: 0, h: bad))] {
                let frame = FrameDescription(sprites: [world, world, Self.sprite(2, grid: point)], projection: diamond)
                #expect(Self.failure(frame) == .invalidSprite(index: 2, .valueNotFinite(name)), "\(name) \(bad)")
                #expect(throws: SpriteFault.valueNotFinite(name)) { try frame.sprites[2].check() }
            }
        }
        // The first one not finite is named, and a point that is not finite is refused before the missing projection.
        #expect(Self.failure(FrameDescription(sprites: [Self.sprite(0, grid: GridPoint(i: 0, j: .nan, h: .nan))])) == .invalidSprite(index: 0, .valueNotFinite("grid.j")))
        // Finite numbers that project past the largest Float: the moved rectangle is not finite.
        for point in [GridPoint(i: 1e300, j: 0), GridPoint(i: 1e37, j: -1e37), GridPoint(i: 0, j: 0, h: 1e38)] {
            #expect(Self.failure(FrameDescription(sprites: [Self.sprite(0, grid: point)], projection: diamond)) == .invalidSprite(index: 0, .rectNotFinite), "\(point)")
        }
        // Just inside it is drawn.
        #expect(Self.failure(FrameDescription(sprites: [Self.sprite(0, grid: GridPoint(i: 1e36, j: 0))], projection: diamond)) == nil)
        // A far corner past it is refused as the rectangle always was.
        let wide = Self.sprite(0, rect: PixelRect(x: 0, y: 0, width: 3e38, height: 8), grid: GridPoint(i: 1e36, j: -1e36))
        #expect(Self.failure(FrameDescription(sprites: [wide], projection: diamond)) == .invalidSprite(index: 0, .rectNotFinite))
        #expect(EngineError.invalidSprite(index: 1, .gridWithoutProjection).description == "sprite 1: it has a grid point and the frame has no projection")
        #expect(EngineError.invalidSprite(index: 2, .depthWithoutGrid).description == "sprite 2: its order key has no depth, and it has no grid point or the frame no projection")
    }

    @Test func `E-GRID-3 the origin, a sprite without area, a mixed frame`() throws {
        let diamond = try CorpusProjection.diamond48x28.grid()
        let rect = PixelRect(x: 3.25, y: 7.5, width: 9, height: 11)
        // At grid (0, 0, 0) of a projection at the origin the rectangle is the rectangle, bit for bit.
        let home = try Self.plan(FrameDescription(sprites: [Self.sprite(0, rect: rect, grid: GridPoint(i: 0, j: 0))], projection: diamond))
        let plain = try Self.plan(FrameDescription(sprites: [Self.sprite(0, rect: rect)]))
        #expect(home.places == plain.places && home.places[0].topLeft == SIMD2(3.25, 7.5))
        // A sprite without area draws nothing wherever it stands, and a point is still held to its rules.
        let empty = Self.sprite(0, rect: PixelRect(x: 0, y: 0, width: 0, height: 8), grid: GridPoint(i: 2, j: 2))
        #expect(try Self.plan(FrameDescription(sprites: [empty], projection: diamond)).draws.isEmpty)
        #expect(Self.failure(FrameDescription(sprites: [empty])) == .invalidSprite(index: 0, .gridWithoutProjection))
        // Grid and world sprites in one frame, in the order given: each is where its own placement says.
        let mixed = FrameDescription(
            sprites: [Self.sprite(0, rect: rect), Self.sprite(1, rect: rect, grid: GridPoint(i: 1, j: 0)), Self.sprite(2, rect: rect), Self.sprite(3, rect: rect, grid: GridPoint(i: 0, j: 1, h: 2))],
            projection: diamond)
        let places = try Self.plan(mixed).places.map(\.topLeft)
        #expect(places == [SIMD2(3.25, 7.5), SIMD2(27.25, 21.5), SIMD2(3.25, 7.5), SIMD2(-20.75, -6.5)])
        #expect(Self.numbers(try Self.plan(mixed)) == [0, 1, 2, 3])
        // The control switch: with placement off the rectangle is read as world points, and the refusal stays.
        var options = RenderOptions()
        options.controls.gridPlacement = false
        #expect(try Self.plan(mixed, options: options).places.map(\.topLeft) == Array(repeating: SIMD2<Float>(3.25, 7.5), count: 4))
        #expect(Self.failure(FrameDescription(sprites: mixed.sprites), options: options) == .invalidSprite(index: 1, .gridWithoutProjection))
        #expect(RenderOptions().controls.gridPlacement)
    }

    // MARK: E-GRID-5

    static func dyadic(_ random: inout SplitMix64) -> GridPoint {
        func value() -> Double { Double(Int.random(in: -256...256, using: &random)) / 4 }
        return GridPoint(i: value(), j: value(), h: Double(Int.random(in: 0...32, using: &random)) / 4)
    }

    @Test func `E-GRID-5 sprites without a depth are drawn by the projection's depth`() throws {
        var random = SplitMix64(seed: 0x6705_0003)
        let projections = try GridProjectionTests.projections(origin: WorldPoint(x: 9, y: -3))
        for index in 0..<1000 {
            let projection = projections[index % 3]
            let count = Int.random(in: 2...12, using: &random)
            var sprites = [Sprite](), keys = [(band: Int, depth: Double, id: Int, number: Int)]()
            for number in 0..<count {
                let point = Self.dyadic(&random)
                let band = Int.random(in: 0...1, using: &random)
                sprites.append(Self.sprite(number, order: SpriteOrder(band: band, id: number), grid: point))
                keys.append((band, GridProjectionTests.viewDepth(point, projection), number, number))
            }
            // Bands outermost, then the brute-force view depth, then the id.
            let expected = keys.sorted { ($0.band, $0.depth, $0.id) < ($1.band, $1.depth, $1.id) }.map(\.number)
            sprites.shuffle(using: &random)
            let plan = try Self.plan(FrameDescription(sprites: sprites, projection: projection))
            #expect(Self.numbers(plan) == expected, "frame \(index)")
            // The id is the number, so the order as indices says the same.
            let order = try SpriteOrder.drawOrder(of: sprites, projection: projection)
            #expect(order.map { sprites[$0].order?.id ?? -1 } == expected)
        }
    }

    @Test func `E-GRID-5 an explicit depth wins`() throws {
        let diamond = try CorpusProjection.diamond48x28.grid()
        // Number 0 stands nearest the viewer by its grid point (depth 20) and says it is furthest.
        let near = GridPoint(i: 20, j: 20), far = GridPoint(i: 1, j: 1), middle = GridPoint(i: 4, j: 4, h: 1)
        #expect(diamond.depth(of: near) == 20 && diamond.depth(of: far) == 1 && diamond.depth(of: middle) == 5)
        let byGrid = [Self.sprite(0, order: SpriteOrder(id: 0), grid: near), Self.sprite(1, order: SpriteOrder(id: 1), grid: far), Self.sprite(2, order: SpriteOrder(id: 2), grid: middle)]
        #expect(Self.numbers(try Self.plan(FrameDescription(sprites: byGrid, projection: diamond))) == [1, 2, 0])
        var explicit = byGrid
        explicit[0].order = SpriteOrder(depth: -3, id: 0)
        #expect(Self.numbers(try Self.plan(FrameDescription(sprites: explicit, projection: diamond))) == [0, 1, 2])
        // Between the two defaults.
        explicit[0].order = SpriteOrder(depth: 2.5, id: 0)
        #expect(Self.numbers(try Self.plan(FrameDescription(sprites: explicit, projection: diamond))) == [1, 0, 2])
        // The explicit depth moves the order and not the sprite: it is still drawn at its grid point.
        let places = try Self.plan(FrameDescription(sprites: explicit, projection: diamond)).places.map(\.topLeft)
        #expect(places == [SIMD2(-4, 20), SIMD2(-4, 552), SIMD2(-4, 90)])
        // A world-point sprite with a depth of its own sorts among the grid's.
        explicit.append(Self.sprite(3, order: SpriteOrder(depth: 4.5, id: 3)))
        explicit.append(Self.sprite(4))
        #expect(Self.numbers(try Self.plan(FrameDescription(sprites: explicit, projection: diamond))) == [4, 1, 0, 3, 2])
        // Equal depths, default against explicit: the id decides, as between any two keys.
        let tied = [Self.sprite(7, order: SpriteOrder(depth: 5, id: 7)), Self.sprite(2, order: SpriteOrder(id: 2), grid: middle), Self.sprite(9, order: SpriteOrder(id: 9), grid: GridPoint(i: 5, j: 5))]
        #expect(Self.numbers(try Self.plan(FrameDescription(sprites: tied, projection: diamond))) == [2, 7, 9])
    }

    @Test func `E-GRID-5 a default depth without a grid point or a projection is refused`() throws {
        let diamond = try CorpusProjection.diamond48x28.grid()
        let keyed = Self.sprite(0, order: SpriteOrder(depth: 1, id: 0))
        // No grid point on the sprite; no projection in the frame; neither.
        #expect(Self.failure(FrameDescription(sprites: [keyed, Self.sprite(1, order: SpriteOrder(id: 1))], projection: diamond)) == .invalidSprite(index: 1, .depthWithoutGrid))
        #expect(Self.failure(FrameDescription(sprites: [keyed, keyed, Self.sprite(1, order: SpriteOrder(id: 1), grid: GridPoint(i: 1, j: 1))])) == .invalidSprite(index: 2, .depthWithoutGrid))
        #expect(Self.failure(FrameDescription(sprites: [Self.sprite(1, order: SpriteOrder(id: 1))])) == .invalidSprite(index: 0, .depthWithoutGrid))
        #expect(Self.failure(FrameDescription(sprites: [keyed, Self.sprite(1, order: SpriteOrder(id: 1), grid: GridPoint(i: 1, j: 1))], projection: diamond)) == nil)
        // A grid point that is not finite is named as itself.
        for (name, point) in [("grid.i", GridPoint(i: .nan, j: 0)), ("grid.j", GridPoint(i: 0, j: .infinity)), ("grid.h", GridPoint(i: 0, j: 0, h: -.infinity))] {
            let frame = FrameDescription(sprites: [keyed, Self.sprite(1, order: SpriteOrder(id: 1), grid: point)], projection: diamond)
            #expect(Self.failure(frame) == .invalidSprite(index: 1, .valueNotFinite(name)))
        }
        // A depth past the largest Float is the depth's refusal.
        let deep = FrameDescription(sprites: [keyed, Self.sprite(1, order: SpriteOrder(id: 1), grid: GridPoint(i: 0, j: 0, h: 1e300))], projection: diamond)
        #expect(Self.failure(deep) == .invalidSprite(index: 1, .valueNotFinite("order.depth")))
        // Two sprites the grid gives one key: the later names the earlier.
        let same = [Self.sprite(0, order: SpriteOrder(id: 5), grid: GridPoint(i: 1, j: 0)), Self.sprite(1), Self.sprite(2, order: SpriteOrder(id: 5), grid: GridPoint(i: 0, j: 1))]
        #expect(Self.failure(FrameDescription(sprites: same, projection: diamond)) == .invalidSprite(index: 2, .duplicateOrder(of: 0)))
        // A default and an explicit depth that are one number, with one id: the same refusal.
        let equal = [Self.sprite(0, order: SpriteOrder(depth: 0.5, id: 5)), Self.sprite(2, order: SpriteOrder(id: 5), grid: GridPoint(i: 0, j: 1))]
        #expect(Self.failure(FrameDescription(sprites: equal, projection: diamond)) == .invalidSprite(index: 1, .duplicateOrder(of: 0)))
        // Parts tell them apart.
        var parts = same
        parts[2].order = SpriteOrder(id: 5, part: 1)
        #expect(Self.numbers(try Self.plan(FrameDescription(sprites: parts, projection: diamond))) == [1, 0, 2])
    }

    @Test func `E-GRID-5 a flat projection, equal depths, a key without depth compares first`() throws {
        // Without a height vector the depth is the height alone.
        let flat = try GridProjection(i: WorldVector(x: 16, y: 0), j: WorldVector(x: 0, y: 16))
        let stacked = [
            Self.sprite(0, order: SpriteOrder(id: 0), grid: GridPoint(i: 9, j: 9, h: 2)), Self.sprite(1, order: SpriteOrder(id: 1), grid: GridPoint(i: 0, j: 0, h: 0)),
            Self.sprite(2, order: SpriteOrder(id: 2), grid: GridPoint(i: -5, j: 3, h: 1)), Self.sprite(3, order: SpriteOrder(id: 3), grid: GridPoint(i: 7, j: 7, h: 1)),
        ]
        #expect(Self.numbers(try Self.plan(FrameDescription(sprites: stacked, projection: flat))) == [1, 2, 3, 0])
        #expect(Self.numbers(try Self.plan(FrameDescription(sprites: stacked.reversed(), projection: flat))) == [1, 2, 3, 0])
        // Without the tie break, equal depths keep the order given (the control of E-SORT-2 reads the same depth).
        #expect(try SpriteOrder.drawOrder(of: stacked.reversed(), projection: flat, tieBreak: false) == [2, 0, 1, 3])
        #expect(try SpriteOrder.drawOrder(of: stacked, projection: flat, tieBreak: false) == [1, 2, 3, 0])
        // The key as a value: a missing depth compares before every depth of its band, and the band comes first.
        #expect(SpriteOrder(id: 9) < SpriteOrder(depth: -1e30, id: 0) && !(SpriteOrder(depth: -1e30, id: 0) < SpriteOrder(id: 9)))
        #expect(SpriteOrder(band: 0, depth: 5, id: 9) < SpriteOrder(band: 1, id: 0) && !(SpriteOrder(band: 1, id: 0) < SpriteOrder(band: 0, depth: 5, id: 9)))
        #expect(SpriteOrder(id: 1) < SpriteOrder(id: 2) && SpriteOrder(id: 1, part: 0) < SpriteOrder(id: 1, part: 1))
        #expect(SpriteOrder(id: 1) == SpriteOrder(band: 0, depth: nil, id: 1, part: 0) && SpriteOrder(id: 1) != SpriteOrder(depth: 0, id: 1))
        #expect(SpriteOrder(id: 1).depth == nil && SpriteOrder(depth: 2, id: 1).depth == 2)
        #expect(SpriteOrder(id: 1).comparedDepth == -.infinity && SpriteOrder(depth: 2, id: 1).comparedDepth == 2)
    }

    // MARK: E-GRID-6

    static func randomFrame(_ random: inout SplitMix64, keyed: Bool) -> FrameDescription {
        let quads = (0..<Int.random(in: 0...4, using: &random)).map { index in
            Quad(x: Float(index * 7), y: Float.random(in: 0...40, using: &random), width: 9, height: 5, color: RGBA8(UInt8(index), 200, 3))
        }
        let sprites = (0..<Int.random(in: 0...8, using: &random)).map { number -> Sprite in
            var sprite = randomSprite(&random, number)
            if keyed, random.next() % 4 != 0 {
                sprite.order = SpriteOrder(band: Int.random(in: 0...2, using: &random), depth: Float(Int.random(in: -4...4, using: &random)), id: number)
            }
            return sprite
        }
        return FrameDescription(clearColor: RGBA8(1, 2, 3), quads: quads, sprites: sprites)
    }

    @Test func `E-GRID-6 a plan without grid points is the same plan with and without a projection`() throws {
        var random = SplitMix64(seed: 0x6706_0001)
        let projections = try GridProjectionTests.projections(origin: WorldPoint(x: 77, y: 13))
        var draws = 0
        for index in 0..<1000 {
            let frame = Self.randomFrame(&random, keyed: index % 2 == 0)
            var onGrid = frame
            onGrid.projection = projections[index % 3]
            let plain = try Self.plan(frame), attached = try Self.plan(onGrid)
            #expect(plain.draws == attached.draws && plain.places == attached.places && plain.batches == attached.batches)
            #expect(plain.sprites == attached.sprites && plain.clearColor == attached.clearColor)
            draws += plain.draws.count
        }
        #expect(draws > 4000)
    }

    @Test func `E-GRID-6 a frame without grid points still refuses what it refused`() throws {
        let diamond = try CorpusProjection.diamond48x28.grid()
        for projection in [nil, diamond] {
            func failure(_ sprites: [Sprite]) -> EngineError? {
                Self.failure(FrameDescription(sprites: sprites, projection: projection))
            }
            #expect(failure([Self.sprite(0), Self.sprite(1, order: SpriteOrder(depth: .nan, id: 1))]) == .invalidSprite(index: 1, .valueNotFinite("order.depth")))
            #expect(failure([Self.sprite(1, order: SpriteOrder(depth: -.infinity, id: 1))]) == .invalidSprite(index: 0, .valueNotFinite("order.depth")))
            #expect(failure([Self.sprite(0, order: SpriteOrder(depth: 2, id: 1)), Self.sprite(1, order: SpriteOrder(depth: 2, id: 1))]) == .invalidSprite(index: 1, .duplicateOrder(of: 0)))
            #expect(failure([Self.sprite(0, rect: PixelRect(x: .nan, y: 0, width: 1, height: 1))]) == .invalidSprite(index: 0, .rectNotFinite))
            #expect(failure([Self.sprite(0, rect: PixelRect(x: 3e38, y: 0, width: 3e38, height: 1))]) == .invalidSprite(index: 0, .rectNotFinite))
            #expect(failure([Self.sprite(0), Self.sprite(1, order: SpriteOrder(depth: 2, id: 1))]) == nil)
        }
        #expect(PixelRect(x: 1, y: 2, width: 3, height: 4).isFinite && !PixelRect(x: 1, y: .infinity, width: 3, height: 4).isFinite)
        #expect(!PixelRect(x: 1, y: 2, width: .nan, height: 4).isFinite && !PixelRect(x: 1, y: 3e38, width: 3, height: 3e38).isFinite)
    }

    @Test func `E-GRID-6 an empty frame, a frame of quads only, a keyed frame`() throws {
        let grid = try CorpusProjection.orthogonal.grid(origin: WorldPoint(x: 5, y: 5))
        let frames = [
            FrameDescription(), FrameDescription(clearColor: .red, quads: [Quad(x: 1, y: 2, width: 3, height: 4, color: .white)]),
            FrameDescription(sprites: [Self.sprite(0, order: SpriteOrder(depth: 2, id: 0)), Self.sprite(1, order: SpriteOrder(depth: 1, id: 1)), Self.sprite(2)]),
        ]
        for frame in frames {
            var attached = frame
            attached.projection = grid
            let plain = try Self.plan(frame), other = try Self.plan(attached)
            #expect(plain.draws == other.draws && plain.places == other.places && plain.batches == other.batches && plain.sprites == other.sprites)
            #expect(frame != attached && FrameDescription(clearColor: frame.clearColor, quads: frame.quads, sprites: frame.sprites, projection: grid) == attached)
        }
        #expect(Self.numbers(try Self.plan(frames[2])) == [2, 1, 0])
        #expect(FrameDescription().projection == nil && Self.sprite(0).grid == nil)
    }

    @Test func `E-GRID-6 Perf planning a frame costs the same allocations on the grid and off it`() throws {
        let grid = try CorpusProjection.diamond48x28.grid()
        func frame(onGrid: Bool) -> FrameDescription {
            let sprites = (0..<1000).map { number in
                Self.sprite(number, order: onGrid ? SpriteOrder(id: number) : SpriteOrder(depth: Float(number % 37), id: number), grid: onGrid ? GridPoint(i: Double(number % 37), j: Double(number % 11)) : nil)
            }
            return FrameDescription(sprites: sprites, projection: onGrid ? grid : nil)
        }
        let (world, placed) = (frame(onGrid: false), frame(onGrid: true))
        _ = try Self.plan(world)
        func allocations(_ frame: FrameDescription) throws -> Int {
            let measured = try AllocationCounter.count { _ = try Self.plan(frame) }
            return try #require(measured, "this runtime has no allocation hook")
        }
        let off = try allocations(world)
        let on = try allocations(placed)
        // Placing a sprite and resolving its depth allocate nothing: not one more for 1000 sprites on the grid.
        #expect(on == off, "\(on) on the grid, \(off) off it")
        print("PERF plan.allocations_per_1000_grid_sprites \(on - off) allocations count")
    }
}
