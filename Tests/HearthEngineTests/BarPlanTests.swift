import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-SHAPE-1, -2, -3 and -5 on the frame plan, with no device: a bar of `FrameDescription.bars` is one blended
/// instance at its anchor's place in the view plus its rectangle in points, drawn after every world sprite and
/// before every screen sprite, and a frame without bars plans what it planned.
@Suite struct BarPlanTests {
    typealias Instance = FramePlan.Instance

    static let target = RenderTarget(width: 96, height: 64)
    static let fill = RGBA8(40, 200, 80)
    static let track = RGBA8(20, 20, 20, 160).premultiplied()
    static let atlas = TextureID("bar/atlas")
    static let table = TextureTable.testing(resident: [atlas: (8, 8)])

    static func plan(
        _ frame: FrameDescription, table: TextureTable = table, recording: Bool = false
    ) throws(EngineError) -> FramePlan {
        try FramePlan(frame: frame, target: target, options: RenderOptions(), table: table, recording: recording)
    }

    static func failure(_ frame: FrameDescription) -> EngineError? {
        do throws(EngineError) {
            _ = try plan(frame)
            return nil
        } catch {
            return error
        }
    }

    /// A bar 16 by 3 points whose left edge is 8 points left of its anchor and whose top is 12 above it.
    static func bar(
        _ anchor: Bar.Anchor = .world(WorldPoint(x: 40, y: 30)), rect: PixelRect = PixelRect(x: -8, y: -12, width: 16, height: 3),
        fraction: Float = 0.4, fill: RGBA8 = fill, track: RGBA8 = track
    ) -> Bar {
        Bar(anchor: anchor, rect: rect, fraction: fraction, fill: fill, track: track)
    }

    static func sprite(_ x: Float, _ y: Float, _ fill: Quad.Fill = .color(.red), order: SpriteOrder? = nil, space: Sprite.Space = .world) -> Sprite {
        Sprite(rect: PixelRect(x: x, y: y, width: 8, height: 8), layers: [SpriteLayer(fill: fill)], order: order, space: space)
    }

    /// Whether two pixel positions are one number but for the rounding of two orders of the same `Double` sum,
    /// narrowed: the positions here stay below 8192, where a `Float` steps by 0.0005.
    static func close(_ a: Float, _ b: Float) -> Bool {
        abs(a - b) <= 0.002
    }

    // MARK: E-SHAPE-1

    @Test func `E-SHAPE-1 a bar's rectangle is its anchor's view point plus its rectangle, times the display scale`() throws {
        var random = SplitMix64(seed: 0x0E15_0001)
        var grids = 0
        for seed in 0..<1000 {
            let kind = CorpusProjection.allCases[seed % 3]
            let flat = try kind.grid(origin: WorldPoint(x: Double.random(in: -50...50, using: &random), y: Double.random(in: -50...50, using: &random)))
            // The corpus' projections with a height: one level is 7.5 world units up and 1.25 to the right.
            let projection = try GridProjection(i: flat.i, j: flat.j, k: WorldVector(x: 1.25, y: -7.5), origin: flat.origin)
            let display = [1.0, 2.0, 3.0][seed % 3]
            let scale = Double.random(in: 0.25...4, using: &random)
            let camera = try Camera(
                scale: scale, translation: ViewPoint(x: Double.random(in: -200...200, using: &random), y: Double.random(in: -200...200, using: &random)),
                pixelsPerPoint: display)
            let rect = PixelRect(
                x: Float.random(in: -30...30, using: &random), y: Float.random(in: -40...10, using: &random),
                width: Float.random(in: 1...60, using: &random), height: Float.random(in: 1...9, using: &random))
            // Where the anchor is in the world, written out here: the origin and three products.
            var world = WorldPoint(x: Double.random(in: -300...300, using: &random), y: Double.random(in: -300...300, using: &random))
            var anchor = Bar.Anchor.world(world)
            if seed % 4 != 0 {
                let (i, j, h) = (Double.random(in: -20...20, using: &random), Double.random(in: -20...20, using: &random), Double.random(in: 0...3, using: &random))
                anchor = .grid(GridPoint(i: i, j: j, h: h))
                world = WorldPoint(
                    x: projection.origin.x + i * projection.i.x + j * projection.j.x + h * 1.25,
                    y: projection.origin.y + i * projection.i.y + j * projection.j.y + h * -7.5)
                grids += 1
            }
            let frame = FrameDescription(bars: [Self.bar(anchor, rect: rect)], projection: projection, camera: camera)
            let plan = try Self.plan(frame)
            let place = try #require(plan.places.first)
            let left = (camera.translation.x + world.x * scale + Double(rect.x)) * display
            let top = (camera.translation.y + world.y * scale + Double(rect.y)) * display
            let width = Float(Double(rect.width) * display), height = Float(Double(rect.height) * display)
            #expect(Self.close(place.topLeft.x, Float(left)) && Self.close(place.topLeft.y, Float(top)), "seed \(seed): \(place.topLeft) for \(left), \(top)")
            // The size is the rectangle's, in points, times the display scale: no term of the camera's scale.
            #expect(place.topRight.x == place.topLeft.x + width && place.topRight.y == place.topLeft.y, "seed \(seed)")
            #expect(place.bottomLeft.y == place.topLeft.y + height && place.bottomLeft.x == place.topLeft.x, "seed \(seed)")
            #expect(place.bottomRight == SIMD2(place.topRight.x, place.bottomLeft.y) && !place.boxed, "seed \(seed)")
            // Another zoom about another point: the same size to the bit, wherever the anchor went.
            let zoomed = try camera.zoomed(by: Double.random(in: 0.3...3, using: &random), about: ViewPoint(x: 13, y: -7))
            var again = frame
            again.camera = zoomed
            let moved = try #require(try Self.plan(again).places.first)
            let exact = FramePlan.barRect(rect, at: world, camera: zoomed)
            #expect(exact.width == width && exact.height == height, "seed \(seed)")
            #expect(Self.close(moved.topLeft.x, exact.x) && Self.close(moved.topLeft.y, exact.y) && moved.topRight.x == moved.topLeft.x + width, "seed \(seed)")
        }
        #expect(grids > 700)
    }

    @Test func `E-SHAPE-1 a bar on a raised anchor stands above the same bar on the ground by the projection's height`() throws {
        let projection = try GridProjection.diamond(tileWidth: 48, tileHeight: 28, step: 10, origin: WorldPoint(x: 100, y: 20))
        let camera = try Camera(scale: 1.5, translation: ViewPoint(x: 3, y: 5), pixelsPerPoint: 2)
        func place(_ h: Double) throws -> FramePlan.Placement {
            let frame = FrameDescription(bars: [Self.bar(.grid(GridPoint(i: 2, j: 1, h: h)))], projection: projection, camera: camera)
            return try #require(try Self.plan(frame).places.first)
        }
        let (ground, raised) = (try place(0), try place(2))
        // Grid (2, 1) is at world (124, 62): view (189, 98), less the rectangle's (8, 12), times 2.
        #expect(ground.topLeft == SIMD2(362, 172) && ground.bottomRight == SIMD2(394, 178))
        // Two levels of 10 world units at scale 1.5 and @2x: 60 pixels up, the size as it was.
        #expect(raised.topLeft == SIMD2(362, 112) && raised.bottomRight == SIMD2(394, 118))
        // The sprite standing on that grid point has its foot where the bar's anchor is.
        let sprite = Sprite(rect: PixelRect(x: 0, y: 0, width: 1, height: 1), layers: [SpriteLayer(fill: .color(.red))], grid: GridPoint(i: 2, j: 1, h: 2))
        let foot = try #require(try Self.plan(FrameDescription(sprites: [sprite], projection: projection, camera: camera)).places.first)
        #expect(foot.topLeft == SIMD2(378, 136) && raised.topLeft == SIMD2(foot.topLeft.x - 16, foot.topLeft.y - 24))
    }

    @Test func `E-SHAPE-1 a bar without area draws nothing and a frame without a camera places it in target pixels`() throws {
        // No camera: the world is target pixels and a point is a pixel.
        let bare = try Self.plan(FrameDescription(bars: [Self.bar()]))
        #expect(bare.draws.count == 1 && bare.places[0].topLeft == SIMD2(32, 18) && bare.places[0].bottomRight == SIMD2(48, 21))
        // The identity camera is no camera; @2x and @3x scale the place and the size alike.
        for display in [1.0, 2.0, 3.0] {
            let plan = try Self.plan(FrameDescription(bars: [Self.bar()], camera: try Camera(pixelsPerPoint: display)))
            let scale = Float(display)
            #expect(plan.places[0].topLeft == SIMD2(32, 18) * scale && plan.places[0].bottomRight == SIMD2(48, 21) * scale, "@\(display)x")
        }
        // Without area, in either direction, a bar draws nothing: the others keep their places.
        let empties = [
            PixelRect(x: 0, y: 0, width: 0, height: 3), PixelRect(x: 0, y: 0, width: 16, height: 0),
            PixelRect(x: 0, y: 0, width: -16, height: 3), PixelRect(x: 0, y: 0, width: 16, height: -3),
        ]
        let frame = FrameDescription(bars: [Self.bar(rect: empties[0]), Self.bar(), Self.bar(rect: empties[1]), Self.bar(rect: empties[2]), Self.bar(rect: empties[3])])
        let plan = try Self.plan(frame, recording: true)
        #expect(plan.draws.count == 1 && plan.places == bare.places)
        #expect(plan.trace?.bars == [.absent(.noArea), .drawn(draw: 0, shown: nil, substitute: nil), .absent(.noArea), .absent(.noArea), .absent(.noArea)])
        // One pixel of area is drawn.
        #expect(try Self.plan(FrameDescription(bars: [Self.bar(rect: PixelRect(x: 0, y: 0, width: 1, height: 1))])).draws.count == 1)
    }

    @Test func `E-SHAPE-1 a bar the plan refuses is named by its index and fault`() throws {
        let projection = try CorpusProjection.diamond48x28.grid()
        func refusal(_ bar: Bar, projection: GridProjection? = projection, camera: Camera? = nil) -> EngineError? {
            Self.failure(FrameDescription(bars: [Self.bar(), bar], projection: projection, camera: camera))
        }
        for bad in [Float.nan, .infinity, -.infinity] {
            #expect(refusal(Self.bar(fraction: bad)) == .invalidBar(index: 1, .valueNotFinite("fraction")))
            #expect(refusal(Self.bar(rect: PixelRect(x: bad, y: 0, width: 4, height: 2))) == .invalidBar(index: 1, .rectNotFinite))
            #expect(refusal(Self.bar(rect: PixelRect(x: 0, y: bad, width: 4, height: 2))) == .invalidBar(index: 1, .rectNotFinite))
            #expect(refusal(Self.bar(rect: PixelRect(x: 0, y: 0, width: bad, height: 2))) == .invalidBar(index: 1, .rectNotFinite))
            #expect(refusal(Self.bar(rect: PixelRect(x: 0, y: 0, width: 4, height: bad))) == .invalidBar(index: 1, .rectNotFinite))
        }
        for bad in [Double.nan, .infinity] {
            #expect(refusal(Self.bar(.world(WorldPoint(x: bad, y: 0)))) == .invalidBar(index: 1, .valueNotFinite("anchor.x")))
            #expect(refusal(Self.bar(.world(WorldPoint(x: 0, y: bad)))) == .invalidBar(index: 1, .valueNotFinite("anchor.y")))
            #expect(refusal(Self.bar(.grid(GridPoint(i: bad, j: 0)))) == .invalidBar(index: 1, .valueNotFinite("anchor.i")))
            #expect(refusal(Self.bar(.grid(GridPoint(i: 0, j: bad)))) == .invalidBar(index: 1, .valueNotFinite("anchor.j")))
            #expect(refusal(Self.bar(.grid(GridPoint(i: 0, j: 0, h: bad)))) == .invalidBar(index: 1, .valueNotFinite("anchor.h")))
        }
        // A grid anchor needs the frame's projection; a world anchor does not.
        #expect(refusal(Self.bar(.grid(GridPoint(i: 1, j: 1))), projection: nil) == .invalidBar(index: 1, .gridWithoutProjection))
        #expect(refusal(Self.bar(), projection: nil) == nil && refusal(Self.bar(.grid(GridPoint(i: 1, j: 1)))) == nil)
        // Finite numbers the camera takes past a Float: refused once mapped, as a sprite's rectangle is.
        let far = try Camera(scale: 1e300)
        #expect(Self.failure(FrameDescription(bars: [Self.bar(.world(.zero)), Self.bar(.world(WorldPoint(x: 1e10, y: 0)))], camera: far))
            == .invalidBar(index: 1, .rectNotFinite))
        #expect(Self.failure(FrameDescription(bars: [Self.bar(.world(.zero)), Self.bar(.world(WorldPoint(x: 0, y: -1e10)))], camera: far))
            == .invalidBar(index: 1, .rectNotFinite))
        let dense = try Camera(pixelsPerPoint: 1e30)
        #expect(refusal(Self.bar(rect: PixelRect(x: 0, y: 0, width: 1e30, height: 1)), camera: dense) == .invalidBar(index: 1, .rectNotFinite))
        // The first faulty bar is the one named.
        #expect(Self.failure(FrameDescription(bars: [Self.bar(fraction: .nan), Self.bar(rect: PixelRect(x: .nan, y: 0, width: 1, height: 1))]))
            == .invalidBar(index: 0, .valueNotFinite("fraction")))
        #expect(EngineError.invalidBar(index: 3, .rectNotFinite).description == "bar 3: its rectangle is not finite")
        #expect(EngineError.invalidBar(index: 0, .valueNotFinite("fraction")).description == "bar 0: its fraction is not finite")
        #expect(EngineError.invalidBar(index: 1, .gridWithoutProjection).description == "bar 1: it is anchored on the grid and the frame has no projection")
    }

    // MARK: E-SHAPE-2

    @Test func `E-SHAPE-2 a bar is one instance of the sprites' blend with the fill, the track and its edge`() throws {
        let camera = try Camera(scale: 3, translation: ViewPoint(x: 0.25, y: 0.5), pixelsPerPoint: 2)
        let frame = FrameDescription(bars: [Self.bar(.world(WorldPoint(x: 10, y: 10)), fraction: 0.25)], camera: camera)
        let plan = try Self.plan(frame)
        #expect(plan.draws == [FramePlan.Draw(source: .bar(fill: Self.fill, track: Self.track), blend: .premultipliedOver, shading: .identity)])
        // 16 points at @2x are 32 pixels; a quarter of them is the fill: the uv counts pixels from its edge.
        let place = plan.places[0]
        #expect(place.topLeft == SIMD2(44.5, 37) && place.bottomRight == SIMD2(76.5, 43))
        #expect(place.uv == SIMD4(-8, 0, 24, 1) && !place.boxed)
        #expect(plan.batches == [FramePlan.Batch(draws: 0..<1, blend: .premultipliedOver, textures: [])])
        let instance = try #require(plan.instances.first)
        #expect(Instance.bar == 64 && instance.flags == Instance.bar && MemoryLayout<Instance>.stride == 128)
        #expect(instance.color == ColorPipeline.sceneColor(Self.fill) && instance.flat == ColorPipeline.sceneColor(Self.track))
        #expect(instance.uv == SIMD4(-8, 0, 24, 1) && instance.multiplier == .one && instance.desaturate == 0 && instance.slot == 0)
        // A bar between textured sprites is an instance of their batch, with the bar's flag and no texture's.
        let among = FrameDescription(sprites: [Self.sprite(0, 0, .texture(Self.atlas))], bars: [Self.bar()])
        let mixed = try Self.plan(among)
        #expect(mixed.batches.count == 1 && mixed.batches[0].stage == .textured && mixed.instances[1].flags == Instance.bar)
        #expect(mixed.instances[0].flags & Instance.bar == 0)
    }

    @Test func `E-SHAPE-2 a bar asks for no pipeline outside the precompiled set`() {
        let bar = FramePlan.Source.bar(fill: Self.fill, track: Self.track)
        for layout in [PassLayout.singlePass, .twoPass] {
            let keys = PipelineKey.precompiled(layout: layout, targetFormats: [.bgra8Unorm])
            // What a loop warms for its drawable: two stages by two blends, the sprite range's two (HE-155) and the
            // final stage; bars add none.
            #expect(keys.count == 7)
            for blend in Quad.Blend.allCases {
                let key = PipelineKey.scene(bar, blend: blend, layout: layout, targetFormat: .bgra8Unorm)
                #expect(key == PipelineKey.scene(.color(.clear), blend: blend, layout: layout, targetFormat: .bgra8Unorm) && key.stage == .solid)
                #expect(keys.contains(key))
            }
        }
    }

    @Test func `E-SHAPE-2 a fraction outside 0...1 clamps`() throws {
        func source(_ fraction: Float) throws -> FramePlan.Source {
            try #require(try Self.plan(FrameDescription(bars: [Self.bar(fraction: fraction)])).draws.first).source
        }
        #expect(try source(-3) == .color(Self.track) && source(7) == .color(Self.fill))
        #expect(try source(-0.0001) == .color(Self.track) && source(1.0001) == .color(Self.fill))
        // Just inside either end it is a bar with its edge.
        let low = try Self.plan(FrameDescription(bars: [Self.bar(fraction: 0.001)]))
        #expect(low.draws[0].source == .bar(fill: Self.fill, track: Self.track) && low.places[0].uv == SIMD4(-0.016, 0, 16 - 0.016, 1))
        let high = try Self.plan(FrameDescription(bars: [Self.bar(fraction: 0.999)]))
        #expect(high.draws[0].source == .bar(fill: Self.fill, track: Self.track) && high.places[0].uv == SIMD4(-15.984, 0, 16 - 15.984, 1))
    }

    @Test func `E-SHAPE-2 fraction 0 is the track and 1 the fill, as a colour draws them`() throws {
        // At a sub-pixel place, where a mixed last pixel would show.
        let rect = PixelRect(x: 3.7, y: 5.3, width: 16, height: 3)
        for (fraction, colour) in [(Float(0), Self.track), (1, Self.fill)] {
            let plan = try Self.plan(FrameDescription(bars: [Self.bar(.world(.zero), rect: rect, fraction: fraction)]))
            let sprite = Sprite(rect: rect, layers: [SpriteLayer(fill: .color(colour))])
            let plain = try Self.plan(FrameDescription(sprites: [sprite]))
            #expect(plan.draws == plain.draws && plan.places == plain.places && plan.batches == plain.batches, "fraction \(fraction)")
            #expect(plan.instances == plain.instances && plan.instances[0].flags == 0, "fraction \(fraction)")
        }
    }

    @Test func `Perf E-SHAPE-2 200 bars over 200 sprites`() throws {
        func frame(bars: Int) -> FrameDescription {
            FrameDescription(
                sprites: (0..<200).map { Self.sprite(Float($0 % 20) * 4, Float($0 / 20) * 4, .texture(Self.atlas), order: SpriteOrder(depth: Float($0), id: $0)) },
                bars: (0..<bars).map { Self.bar(.world(WorldPoint(x: Double($0 % 20) * 4, y: Double($0 / 20) * 4)), fraction: Float($0 % 9) / 8) })
        }
        let plan = try Self.plan(frame(bars: 200))
        // 200 more instances in the sprites' one draw.
        #expect(plan.draws.count == 400 && plan.batches.count == 1 && plan.batches[0].draws == 0..<400)
        #expect(try Self.plan(frame(bars: 0)).batches.count == 1)
        func allocations(_ frame: FrameDescription) throws -> Int {
            let measured = try AllocationCounter.count { _ = try Self.plan(frame) }
            return try #require(measured, "this runtime has no allocation hook")
        }
        let (fewer, more) = (frame(bars: 200), frame(bars: 400))
        _ = try allocations(fewer)
        let small = try allocations(fewer), large = try allocations(more)
        // The bars' draws are reserved with the frame's: not one allocation more for 200 more bars.
        #expect(large == small, "\(large) for 400 bars, \(small) for 200")
        print("PERF draws.sprites_and_200_bars \(plan.batches.count) draws count")
        print("PERF plan.allocations_200_more_bars \(large - small) allocations count")
    }

    // MARK: E-SHAPE-3

    /// The draw of each bar and the draws of each sprite of a recorded plan, by the sprite's index in the frame.
    static func order(_ plan: FramePlan) -> (bars: [Int], sprites: [Int: Range<Int>]) {
        let bars = (plan.trace?.bars ?? []).compactMap { outcome -> Int? in
            if case .drawn(let draw, _, _) = outcome { draw } else { nil }
        }
        return (bars, Dictionary(uniqueKeysWithValues: plan.sprites.map { ($0.sprite, $0.draws) }))
    }

    @Test func `E-SHAPE-3 every bar follows every world sprite and precedes every screen sprite`() throws {
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 48, y: 8))
        var boxed = Self.sprite(0, 0, order: SpriteOrder(band: 0, id: 7))
        boxed.grid = GridPoint(i: 1, j: 1)
        boxed.box = SortBox(min: GridPoint(i: 0, j: 0), max: GridPoint(i: 1, j: 1, h: 1))
        // Screen sprites listed first, a high band, a key, no key and a box: the bars' place is none of theirs.
        let sprites = [
            Self.sprite(0, 0, space: .screen), Self.sprite(8, 0, order: SpriteOrder(band: 9, depth: 5, id: 1)),
            Self.sprite(16, 0), Self.sprite(24, 0, order: SpriteOrder(band: 2, depth: 1, id: 2), space: .screen),
            boxed, Self.sprite(32, 0, order: SpriteOrder(band: -3, depth: 0, id: 3)),
        ]
        let bars = [Self.bar(fraction: 0.2), Self.bar(.grid(GridPoint(i: 1, j: 1)), fraction: 1), Self.bar(fraction: 0.6)]
        let frame = FrameDescription(sprites: sprites, bars: bars, projection: projection)
        let plan = try Self.plan(frame, recording: true)
        let order = Self.order(plan)
        #expect(plan.draws.count == 9 && order.bars == [4, 5, 6])
        for world in [1, 2, 4, 5] {
            #expect(try #require(order.sprites[world]).upperBound <= 4, "sprite \(world)")
        }
        for screen in [0, 3] {
            #expect(try #require(order.sprites[screen]).lowerBound >= 7, "sprite \(screen)")
        }
        // In list order, each the bar it was given as.
        #expect(plan.draws[4].source == .bar(fill: Self.fill, track: Self.track) && plan.draws[5].source == .color(Self.fill))
        #expect(plan.places[4].uv.x == -3.2 && plan.places[6].uv.x == -9.6)
        // The sprites' own order is what it is without bars.
        var bare = frame
        bare.bars = []
        #expect(try Self.plan(bare).sprites.map(\.sprite) == plan.sprites.map(\.sprite))
    }

    @Test func `E-SHAPE-3 bars alone, bars with only screen sprites and bars with only world sprites`() throws {
        let bars = [Self.bar(fraction: 0.3), Self.bar(fraction: 0.7)]
        let alone = try Self.plan(FrameDescription(bars: bars), recording: true)
        #expect(Self.order(alone).bars == [0, 1] && alone.draws.count == 2)
        let screen = [Self.sprite(0, 0, space: .screen), Self.sprite(8, 0, space: .screen)]
        let under = try Self.plan(FrameDescription(sprites: screen, bars: bars), recording: true)
        #expect(Self.order(under).bars == [0, 1] && Self.order(under).sprites == [0: 2..<3, 1: 3..<4])
        let world = [Self.sprite(0, 0), Self.sprite(8, 0, order: SpriteOrder(depth: 1, id: 1))]
        let over = try Self.plan(FrameDescription(sprites: world, bars: bars), recording: true)
        #expect(Self.order(over).bars == [2, 3] && Self.order(over).sprites == [0: 0..<1, 1: 1..<2])
        // A world sprite that draws nothing (no area) still precedes the bars; quads and tiles do too.
        let projection = try CorpusProjection.orthogonal.grid()
        var gone = Self.sprite(0, 0)
        gone.rect.width = 0
        let frame = FrameDescription(
            quads: [Quad(x: 0, y: 0, width: 4, height: 4, color: .red, blend: .premultipliedOver)], sprites: [gone, screen[0]],
            bars: bars, projection: projection, tiles: [Tile(at: LatticePoint(i: 0, j: 0), fill: .color(.blue), overlay: .color(Self.track))])
        let full = try Self.plan(frame, recording: true)
        #expect(Self.order(full).bars == [3, 4] && Self.order(full).sprites == [0: 3..<3, 1: 5..<6])
    }

    @Test func `E-SHAPE-3 a faulty sprite is named before a faulty bar and a faulty bar before a faulty screen sprite`() {
        var bad = Self.sprite(0, 0)
        bad.alpha = .nan
        var badScreen = Self.sprite(0, 0, space: .screen)
        badScreen.alpha = .nan
        let faulty = Self.bar(fraction: .nan)
        #expect(Self.failure(FrameDescription(sprites: [bad], bars: [faulty])) == .invalidSprite(index: 0, .valueNotFinite("alpha")))
        #expect(Self.failure(FrameDescription(sprites: [badScreen], bars: [faulty])) == .invalidBar(index: 0, .valueNotFinite("fraction")))
        #expect(Self.failure(FrameDescription(sprites: [badScreen, bad], bars: [faulty])) == .invalidSprite(index: 1, .valueNotFinite("alpha")))
        #expect(Self.failure(FrameDescription(sprites: [badScreen], bars: [Self.bar()])) == .invalidSprite(index: 0, .valueNotFinite("alpha")))
    }

    // MARK: E-SHAPE-5

    /// A frame of everything but bars: tiles with what they blend, an overlay layer, quads, sprites in both spaces.
    static func busy() throws -> FrameDescription {
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 48, y: 8))
        let tiles = (0..<4).map { Tile(at: LatticePoint(i: $0 % 2, j: $0 / 2), fill: .color(TilePlanTests.color($0)), overlay: $0 == 1 ? .color(track) : nil) }
        let overlay = try LayerPlanTests.snapshot([Tile(at: LatticePoint(i: 1, j: 1), fill: .color(track))])
        return FrameDescription(
            clearColor: RGBA8(16, 24, 64),
            quads: [Quad(x: 2, y: 2, width: 6, height: 6, color: .red), Quad(x: 4, y: 4, width: 6, height: 6, color: track, blend: .premultipliedOver)],
            sprites: [
                sprite(50, 20, .texture(atlas), order: SpriteOrder(depth: 2, id: 1)), sprite(4, 40, space: .screen),
                sprite(54, 24, order: SpriteOrder(depth: 1, id: 2)), sprite(70, 30),
            ],
            projection: projection, tiles: tiles, overlayLayers: [overlay], camera: try Camera(scale: 1.25, translation: ViewPoint(x: 2, y: 1)))
    }

    @Test func `E-SHAPE-5 everything else plans the same values with bars and without`() throws {
        let bare = try Self.busy()
        let plain = try Self.plan(bare, recording: true)
        // An empty list, and bars that draw nothing, are the plan itself.
        var none = bare
        none.bars = [Self.bar(rect: PixelRect(x: 0, y: 0, width: 0, height: 3))]
        #expect(LayerPlanTests.same(try Self.plan(none), plain) && plain.draws.count == 12)
        var with = bare
        with.bars = [Self.bar(fraction: 0.3), Self.bar(.grid(GridPoint(i: 1, j: 0)), fraction: 1)]
        let plan = try Self.plan(with, recording: true)
        let bars = Self.order(plan).bars
        // The bars' draws are one run, after the three world sprites' and before the screen sprite's.
        #expect(bars == [11, 12] && plan.draws.count == 14)
        var draws = plan.draws, places = plan.places
        draws.removeSubrange(11..<13)
        places.removeSubrange(11..<13)
        #expect(draws == plain.draws && places == plain.places)
        #expect(plan.trace?.tiles == plain.trace?.tiles && plan.trace?.quads == plain.trace?.quads && plan.trace?.overlayTiles == plain.trace?.overlayTiles)
        #expect(plan.stats == plain.stats && plan.sortCycles == plain.sortCycles && plan.batches.count == plain.batches.count)
        // Picking knows no bar.
        #expect(plan.picking.entries.count == plain.picking.entries.count)
    }

    @Test func `E-SHAPE-5 a frame still refuses what it refused with bars beside it`() throws {
        let projection = try CorpusProjection.diamond48x28.grid()
        var bad = TilePlanTests.tile(0, 0)
        bad.dim = .nan
        var nan = Self.sprite(0, 0)
        nan.alpha = .nan
        let frames = [
            FrameDescription(tiles: [bad]), FrameDescription(projection: projection, tiles: [bad]),
            FrameDescription(quads: [Quad(x: .nan, y: 0, width: 4, height: 4, color: .red)]),
            FrameDescription(sprites: [nan]), FrameDescription(sprites: [Self.sprite(0, 0, .texture("absent"))]),
            FrameDescription(sprites: [Self.sprite(0, 0, order: SpriteOrder(depth: 1, id: 1)), Self.sprite(0, 0, order: SpriteOrder(depth: 1, id: 1))]),
        ]
        var refusals = Set<String>()
        for (index, frame) in frames.enumerated() {
            var with = frame
            with.bars = [Self.bar()]
            let refused = Self.failure(frame)
            #expect(refused != nil && Self.failure(with) == refused, "frame \(index)")
            refusals.insert(refused?.description ?? "")
        }
        #expect(refusals.count == frames.count)
    }

    @Test func `E-SHAPE-5 a scene with bars encodes and comes back with them`() throws {
        let bars = [Self.bar(), Self.bar(.grid(GridPoint(i: 1, j: 2, h: 1)), fraction: 0.25)]
        let frame = FrameDescription(sprites: [Self.sprite(0, 0)], bars: bars, projection: try CorpusProjection.orthogonal.grid())
        let scene = SceneFile(views: [SceneView(name: "main", target: Self.target, frame: FrameDescription()), SceneView(name: "bars", target: Self.target, frame: frame)])
        // The scene file holds the bars (version 11, E-SER-7), in the view that has them and in their order.
        let read = try SceneFile(data: try scene.encoded())
        #expect(read == scene && read.views[0].frame.bars.isEmpty && read.views[1].frame.bars == bars)
        // The frame that was read plans the bars the original does.
        let original = try Self.plan(frame), replayed = try Self.plan(read.views[1].frame)
        #expect(replayed.draws == original.draws && replayed.places == original.places && replayed.batches == original.batches)
        // A bar the planner refuses is refused by the file under the same name.
        var bad = frame
        bad.bars[1].fraction = .nan
        #expect(Self.failure(bad) == .invalidBar(index: 1, .valueNotFinite("fraction")))
        #expect(throws: EngineError.invalidSceneFile(path: "views[0].frame.bars[1].fraction", reason: "not a finite number")) {
            try SceneFile(views: [SceneView(name: "bars", target: Self.target, frame: bad)]).encoded()
        }
    }

    @Test func `E-SHAPE-5 the draw list and the report name a bar by its index`() throws {
        let projection = try CorpusProjection.orthogonal.grid()
        let bars = [Self.bar(fraction: 0.3), Self.bar(rect: PixelRect(x: 0, y: 0, width: 0, height: 1)), Self.bar(.grid(GridPoint(i: 1, j: 2, h: 1)), fraction: 1)]
        let frame = FrameDescription(sprites: [Self.sprite(0, 0, space: .screen), Self.sprite(8, 0)], bars: bars, projection: projection)
        let list = DrawList(plan: try Self.plan(frame, recording: true), frame: frame)
        // Sprites in draw order, then the bars in list order.
        #expect(list.drawables.map(\.source) == [.sprite(1), .sprite(0), .bar(0), .bar(1), .bar(2)])
        // The draws: the world sprite, two bars, the screen sprite; each names its drawable.
        #expect(list.mapIDs == [1, 3, 5, 2])
        let first = list.drawables[2], empty = list.drawables[3], last = list.drawables[4]
        #expect(first.rect == bars[0].rect && first.grid == nil && first.order == nil && first.tint == .white && first.alpha == 1 && first.mode == .plain)
        #expect(first.layers.count == 1 && first.layers[0].fill == .color(Self.fill) && first.layers[0].outcome == .drawn(draw: 1, substitute: nil))
        #expect(first.layers[0].kind == .surface && first.layers[0].intensity == 1 && first.layers[0].pose == .rest)
        #expect(empty.layers[0].outcome == .absent(.noArea) && last.grid == GridPoint(i: 1, j: 2, h: 1) && last.layers[0].outcome == .drawn(draw: 2, substitute: nil))
        // A bar's draw is said by its fill, whether the shader mixes it or not.
        #expect(list.draws[1].color == Self.fill && list.draws[2].color == Self.fill && list.draws[1].blend == .premultipliedOver)
        let report = IntendedReport(list, target: Self.target)
        #expect(report.drawables.map(\.id) == ["sprite:1", "sprite:0", "bar:0", "bar:1", "bar:2"])
        #expect(report.drawables[2].mapId == 3 && report.drawables[3].culledReason == .noArea && report.drawables[4].culledReason == nil)
    }
}
