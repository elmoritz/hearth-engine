import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// Depth order on a real device (E-SORT-2, E-SORT-5) and an asset sliced in depth (E-RIG-4), in the single pass
/// and the two-pass fallback. Every expected image is `SpriteReference`'s composite of the sprites in the order
/// the keys say, written out in the test.
@Suite struct DepthGPUTests {
    static let target = RenderTarget(width: 24, height: 12)
    static let ground = RGBA8(40, 90, 160)
    static let lamp = RGBA8(120, 100, 0)

    /// An 8x8 building: opaque but for a clear ring, and when `soft` a half-transparent left column.
    static func building(_ color: RGBA8, soft: Bool = false) throws -> PixelImage {
        try TextureFixtures.image(width: 8, height: 8) { x, y in
            if x == 0 || y == 0 || x == 7 || y == 7 { return .clear }
            return soft && x == 1 ? RGBA8(color.r, color.g, color.b, 128).premultiplied() : color
        }
    }

    static let rearColor = RGBA8(200, 60, 30)
    static let frontColor = RGBA8(30, 160, 90)

    static func textures() throws -> [TextureID: PixelImage] {
        [
            "rear": try building(rearColor), "front": try building(frontColor), "soft": try building(frontColor, soft: true),
            "back": try TextureFixtures.image(width: 8, height: 8) { _, y in y < 3 ? RGBA8(120, 80, 40) : .clear },
            "ahead": try TextureFixtures.image(width: 8, height: 8) { x, y in y >= 5 && x % 2 == 0 ? RGBA8(90, 60, 30) : .clear },
            "animal": try TextureFixtures.image(width: 4, height: 6) { x, _ in RGBA8(240, 240, UInt8(200 + x * 10)) },
        ]
    }

    /// A renderer holding those pages, and `fence`: the back and the ahead slice side by side on one page.
    static func renderer(_ restrictions: GPURestrictions) async throws -> OffscreenRenderer {
        let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
        let textures = try textures()
        for (id, image) in textures { try renderer.setTexture(id, image: image) }
        let (back, ahead) = (try #require(textures["back"]), try #require(textures["ahead"]))
        try renderer.setTexture("fence", image: try TextureFixtures.image(width: 16, height: 8) { x, y in
            (x < 8 ? back[x, y] : ahead[x - 8, y]) ?? .magenta
        })
        return renderer
    }

    static func building(_ texture: TextureID, x: Float, depth: Float, id: Int, light: Float = 1) -> Sprite {
        Sprite(
            rect: PixelRect(x: x, y: 2, width: 8, height: 8),
            layers: [SpriteLayer(fill: .texture(texture)), SpriteLayer(fill: .color(lamp), kind: .glow, intensity: light)],
            order: SpriteOrder(depth: depth, id: id))
    }

    static func frame(_ sprites: [Sprite]) -> FrameDescription {
        FrameDescription(clearColor: ground, sprites: sprites)
    }

    /// The composite of `sprites` in the order given: the reference knows no key, so the test writes the order.
    static func reference(_ sprites: [Sprite]) throws -> PixelImage {
        try SpriteReference.render(frame(sprites.map { sprite in
            var plain = sprite
            plain.order = nil
            return plain
        }), target: target, textures: try textures())
    }

    static func passes(_ image: PixelImage, _ expected: PixelImage) throws -> Bool {
        try NearExact.compare(image, expected, tolerance: SpriteGPUTests.tolerance).passed
    }

    // MARK: E-SORT-5

    @Test(.requiresGPU) func `E-SORT-5 a front building hides a rear building's glow`() async throws {
        // The rear building and its glow, then the front one over its right half; submitted front first.
        let rear = Self.building("rear", x: 4, depth: 1, id: 1)
        for light: Float in [0, 1] {
            let front = Self.building("front", x: 8, depth: 2, id: 2, light: light)
            let expected = try Self.reference([rear, front])
            for (restrictions, passCount) in bothPassLayouts {
                let renderer = try await Self.renderer(restrictions)
                defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
                let plan = try renderer.plan(Self.frame([front, rear]), target: Self.target)
                // Rear base, rear glow, front base, front glow: each glow before any nearer surface, in one draw.
                #expect(plan.sprites.map(\.sprite) == [1, 0] && plan.batches.count == 1)
                #expect(plan.draws.map(\.shading.glow) == (light > 0 ? [false, true, false, true] : [false, true, false]))
                let image = try renderer.render(Self.frame([front, rear]), target: Self.target)
                #expect(renderer.counters.draws == 2)
                #expect(try Self.passes(image, expected))
                guard light == 0 else { continue }
                // Where the front surface is opaque the pixels are its own, bit for bit: no light of the rear's.
                for y in 3..<9 {
                    for x in 9..<15 {
                        #expect(image[x, y] == Self.frontColor, "\(x), \(y)")
                    }
                }
                // Left of it the rear building shows, lit by its own glow.
                #expect(image[6, 5] != Self.rearColor && image[6, 5] != Self.frontColor)
            }
        }
    }

    @Test(.requiresGPU) func `E-SORT-5 control glows drawn after every surface shine through the front building`() async throws {
        let rear = Self.building("rear", x: 4, depth: 1, id: 1)
        let front = Self.building("front", x: 8, depth: 2, id: 2, light: 0)
        let expected = try Self.reference([rear, front])
        // The same layers with the glows in a pass of their own, after both surfaces.
        func layer(_ sprite: Sprite, _ index: Int, depth: Float) -> Sprite {
            var one = sprite
            one.stack = [sprite.stack[index]]
            one.order = SpriteOrder(depth: depth, id: index)
            return one
        }
        let late = [layer(rear, 0, depth: 1), layer(front, 0, depth: 2), layer(rear, 1, depth: 3)]
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let image = try renderer.render(Self.frame(late), target: Self.target)
            #expect(try !Self.passes(image, expected))
            #expect(image[10, 5] != Self.frontColor)
            #expect(try Self.passes(try renderer.render(Self.frame([rear, front]), target: Self.target), expected))
        }
    }

    @Test func `E-SORT-5 a glow under a silhouette or without light draws nothing at any depth`() throws {
        let table = TextureTable.testing(resident: ["rear": (8, 8), "front": (8, 8)])
        func glows(_ sprites: [Sprite]) throws -> [Bool] {
            try FramePlan(frame: Self.frame(sprites), target: Self.target, options: RenderOptions(), table: table).draws.map(\.shading.glow)
        }
        var rear = Self.building("rear", x: 4, depth: 1, id: 1)
        var front = Self.building("front", x: 8, depth: 2, id: 2)
        #expect(try glows([front, rear]) == [false, true, false, true])
        // Without light the rear glow is absent; the order of what is left is the key's.
        rear.stack[1] = .layer(SpriteLayer(fill: .color(Self.lamp), kind: .glow, intensity: 0))
        #expect(try glows([front, rear]) == [false, false, true])
        // Under a silhouette a glow has no coverage to fill, in front or behind.
        front.mode = .silhouette(.black)
        #expect(try glows([front, rear]) == [false, false])
        rear = Self.building("rear", x: 4, depth: 3, id: 1)
        rear.mode = .silhouette(.white)
        let plan = try FramePlan(frame: Self.frame([rear, front]), target: Self.target, options: RenderOptions(), table: table)
        #expect(plan.draws.count == 2 && plan.sprites == [FramePlan.SpriteSpan(sprite: 1, draws: 0..<1), FramePlan.SpriteSpan(sprite: 0, draws: 1..<2)])
        // A glow whose depth is not finite is refused like any sprite's.
        front.order = SpriteOrder(depth: .nan, id: 2)
        #expect(throws: EngineError.invalidSprite(index: 1, .valueNotFinite("order.depth"))) {
            try FramePlan(frame: Self.frame([rear, front]), target: Self.target, options: RenderOptions(), table: table)
        }
    }

    @Test(.requiresGPU) func `E-SORT-5 the rear glow shows where the front building is transparent or absent`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let rear = Self.building("rear", x: 4, depth: 1, id: 1)
            // Partial overlap: through the front building's clear ring the rear building and its glow show.
            let front = Self.building("front", x: 8, depth: 2, id: 2, light: 0)
            let partial = try renderer.render(Self.frame([front, rear]), target: Self.target)
            #expect(try Self.passes(partial, try Self.reference([rear, front])))
            #expect(partial[8, 5] == partial[6, 5] && partial[8, 5] != Self.frontColor)
            // A half-transparent front edge lets half of it through.
            let soft = Self.building("soft", x: 8, depth: 2, id: 2, light: 0)
            let softened = try renderer.render(Self.frame([soft, rear]), target: Self.target)
            #expect(try Self.passes(softened, try Self.reference([rear, soft])))
            #expect(softened[9, 5] != partial[9, 5] && softened[10, 5] == Self.frontColor)
            // Equal depth: the id decides which building is in front, whichever is submitted first.
            let tied = Self.building("front", x: 8, depth: 1, id: 0, light: 0)
            for sprites in [[tied, rear], [rear, tied]] {
                let image = try renderer.render(Self.frame(sprites), target: Self.target)
                #expect(try Self.passes(image, try Self.reference([tied, rear])))
                #expect(try !Self.passes(image, try Self.reference([rear, tied])))
            }
            // No overlap at all: both glows are whole.
            let apart = Self.building("front", x: 14, depth: 2, id: 2)
            #expect(try Self.passes(try renderer.render(Self.frame([apart, rear]), target: Self.target), try Self.reference([rear, apart])))
        }
    }

    // MARK: E-SORT-2

    /// Half-transparent colour sprites that overlap, with ties in depth, in band and depth, and slices of one id.
    static let tied: [Sprite] = {
        let keys = [(0, 5, 0, 0), (0, 5, 1, 0), (0, 5, 2, 0), (0, 5, 3, 0), (1, 2, 4, 0), (1, 2, 5, 0), (1, 7, 6, 0), (1, 7, 6, 1), (1, 7, 6, 2), (0, 9, 7, 0), (0, 9, 8, 0), (1, 2, 9, 0)]
        return keys.enumerated().map { index, key in
            let color = RGBA8(UInt8(40 + index * 17), UInt8(250 - index * 19), UInt8(index * 53 % 256), 140).premultiplied()
            return Sprite(
                rect: PixelRect(x: Float(index * 3 % 14), y: Float(index % 5), width: 10, height: 7), layers: [SpriteLayer(fill: .color(color))],
                order: SpriteOrder(band: key.0, depth: Float(key.1), id: key.2, part: key.3))
        }
    }()

    @Test(.requiresGPU) func `E-SORT-2 shuffles of the tied scene give one framebuffer hash`() async throws {
        // The order the keys give, written out: band, then depth, then id, then part.
        let expected = try Self.reference([0, 1, 2, 3, 9, 10, 4, 5, 11, 6, 7, 8].map { Self.tied[$0] })
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let first = try renderer.render(Self.frame(Self.tied), target: Self.target)
            #expect(try NearExact.compare(first, expected, tolerance: BatchGPUTests.nearExact).passed)
            var random = SplitMix64(seed: 0x5082_6001)
            var shuffled = Self.tied
            for _ in 0..<1000 {
                shuffled.shuffle(using: &random)
                #expect(try renderer.render(Self.frame(shuffled), target: Self.target).sha256 == first.sha256)
            }
        }
    }

    @Test(.requiresGPU) func `E-SORT-2 control without the id the tied sprites swap on the GPU`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        var options = RenderOptions()
        options.controls.orderTieBreak = false
        var random = SplitMix64(seed: 0x5082_6002)
        var hashes = Set<String>()
        var shuffled = Self.tied
        for _ in 0..<100 {
            shuffled.shuffle(using: &random)
            hashes.insert(try renderer.render(Self.frame(shuffled), target: Self.target, options: options).sha256)
        }
        // Submission order decides the ties, so the picture changes from shuffle to shuffle.
        #expect(hashes.count > 10)
    }

    // MARK: E-RIG-4

    static let yard = PixelRect(x: 8, y: 2, width: 8, height: 8)

    /// The fence as two slices of one page (its left and right halves), the asset's id on both, a part each.
    static func slice(_ column: Int, depth: Float, part: Int? = nil) -> Sprite {
        Sprite(
            rect: yard, layers: [SpriteLayer(fill: .texture("fence"), pose: .cell(column: column, count: 2))],
            order: SpriteOrder(depth: depth, id: 10, part: part ?? column))
    }

    static func animal(depth: Float, id: Int = 11) -> Sprite {
        Sprite(rect: PixelRect(x: 10, y: 3, width: 4, height: 6), layers: [SpriteLayer(fill: .texture("animal"))], order: SpriteOrder(depth: depth, id: id))
    }

    /// The same slice as a whole texture, for the reference, which knows no cell.
    static func whole(_ name: TextureID) -> Sprite {
        Sprite(rect: yard, layers: [SpriteLayer(fill: .texture(name))])
    }

    @Test(.requiresGPU) func `E-RIG-4 an animal in the yard draws above the back slice and below the front slice`() async throws {
        let sprites = [Self.slice(1, depth: 3), Self.animal(depth: 2), Self.slice(0, depth: 1)]
        let expected = try Self.reference([Self.whole("back"), Self.animal(depth: 2), Self.whole("ahead")])
        // The plan: back, animal, front, on every shuffle.
        let table = TextureTable.testing(resident: ["fence": (16, 8), "animal": (4, 6)])
        var random = SplitMix64(seed: 0x0816_4001)
        for _ in 0..<1000 {
            var shuffled = sprites
            shuffled.shuffle(using: &random)
            let plan = try FramePlan(frame: Self.frame(shuffled), target: Self.target, options: RenderOptions(), table: table)
            #expect(plan.sprites.map { shuffled[$0.sprite] } == [sprites[2], sprites[1], sprites[0]])
            #expect(plan.places.map(\.uv) == [SIMD4(0, 0, 0.5, 1), SIMD4(0, 0, 1, 1), SIMD4(0.5, 0, 1, 1)])
        }
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let image = try renderer.render(Self.frame(sprites), target: Self.target)
            #expect(try Self.passes(image, expected))
            // The animal covers the back rail and the front posts cover the animal.
            #expect(image[11, 3] == RGBA8(240, 240, 210) && image[10, 8] == RGBA8(90, 60, 30) && image[11, 8] == RGBA8(240, 240, 210))
        }
    }

    @Test(.requiresGPU) func `E-RIG-4 control the fence as one sprite covers or is covered by the animal`() async throws {
        let expected = try Self.reference([Self.whole("back"), Self.animal(depth: 2), Self.whole("ahead")])
        // One sprite of both slices has one depth: the animal is in front of all of it or behind all of it.
        var fence = Self.slice(0, depth: 1)
        fence.stack.append(.layer(SpriteLayer(fill: .texture("fence"), pose: .cell(column: 1, count: 2))))
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for depth: Float in [0, 2] {
                let image = try renderer.render(Self.frame([fence, Self.animal(depth: depth)]), target: Self.target)
                #expect(try !Self.passes(image, expected), "animal at \(depth)")
            }
        }
    }

    @Test func `E-RIG-4 two slices of one asset without distinct parts at one depth are refused`() throws {
        let table = TextureTable.testing(resident: ["fence": (16, 8), "animal": (4, 6)])
        func failure(_ sprites: [Sprite]) -> EngineError? {
            do {
                _ = try FramePlan(frame: Self.frame(sprites), target: Self.target, options: RenderOptions(), table: table)
                return nil
            } catch {
                return error
            }
        }
        #expect(failure([Self.slice(0, depth: 1, part: 0), Self.animal(depth: 1), Self.slice(1, depth: 1, part: 0)]) == .invalidSprite(index: 2, .duplicateOrder(of: 0)))
        // Distinct parts, or distinct depths, are two slices.
        #expect(failure([Self.slice(0, depth: 1, part: 0), Self.slice(1, depth: 1, part: 1)]) == nil)
        #expect(failure([Self.slice(0, depth: 1, part: 0), Self.slice(1, depth: 2, part: 0)]) == nil)
    }

    @Test(.requiresGPU) func `E-RIG-4 slices at the animal's own depth, and slices of one page in one draw`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            // All at one depth: the id decides, then the part. An animal with a lower id than the fence is behind
            // both slices, one with a higher id in front of both.
            let slices = [Self.slice(1, depth: 4), Self.slice(0, depth: 4)]
            let behind = try renderer.render(Self.frame(slices + [Self.animal(depth: 4, id: 3)]), target: Self.target)
            #expect(try Self.passes(behind, try Self.reference([Self.animal(depth: 4), Self.whole("back"), Self.whole("ahead")])))
            let inFront = try renderer.render(Self.frame([Self.animal(depth: 4, id: 30)] + slices), target: Self.target)
            #expect(try Self.passes(inFront, try Self.reference([Self.whole("back"), Self.whole("ahead"), Self.animal(depth: 4)])))
            #expect(behind != inFront)
            // Back, animal and front share one draw: two regions of the fence's page, and the animal's.
            let plan = try renderer.plan(Self.frame([Self.slice(1, depth: 3), Self.animal(depth: 2), Self.slice(0, depth: 1)]), target: Self.target)
            #expect(plan.batches.count == 1 && plan.batches[0].textures.count == 2 && plan.batches[0].draws == 0..<3)
            #expect(plan.instances.map(\.slot) == [0, 1, 0])
            _ = try renderer.render(Self.frame([Self.slice(1, depth: 3), Self.animal(depth: 2), Self.slice(0, depth: 1)]), target: Self.target)
            #expect(renderer.counters.draws == 2 && renderer.counters.textureBinds == 2)
        }
    }

    // MARK: The scene

    @Test func `E-SORT-1 the depth scene is drawn by its keys whatever the order submitted`() throws {
        let scene = try HarnessScene.depth()
        let table = BatchPlanTests.table(of: scene)
        for seconds in [0, 0.6, 2.3] {
            let frame = scene.frame(EngineTime(seconds: seconds))
            let plan = try FramePlan(frame: frame, target: scene.target, options: RenderOptions(), table: table)
            // Submitted nearest first, drawn farthest first: the rear building, the two at one depth by id, the
            // fence's back slice, the animal, the front slice, the rig.
            #expect(plan.sprites.map(\.sprite) == [6, 5, 4, 3, 2, 1, 0])
            #expect(plan.sprites.map { frame.sprites[$0.sprite].order?.id } == [1, 2, 3, 10, 11, 10, 20])
            #expect(plan.batches.count == 1 && plan.batches[0].textures.count == 5)
            var reversed = frame
            reversed.sprites.reverse()
            let other = try FramePlan(frame: reversed, target: scene.target, options: RenderOptions(), table: table)
            #expect(other.draws == plan.draws && other.places == plan.places && other.batches == plan.batches)
        }
    }
}
