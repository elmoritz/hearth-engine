import Foundation
import HearthHarness
import Metal
import Testing

@testable import HearthEngine

/// Batching on a real device (E-BATCH-1..5), in the single pass and the two-pass fallback. The reference of a
/// batched frame is the same frame drawn one instance per draw call; every other expectation is computed here.
@Suite struct BatchGPUTests {
    static let K = FramePlan.textureSetCapacity
    static let over = Quad.Blend.premultipliedOver
    static let target = RenderTarget(width: 16, height: 8)

    /// One instance per draw call: the reference path.
    static var single: RenderOptions {
        var options = RenderOptions()
        options.controls.instancesPerDraw = 1
        return options
    }

    static func limited(_ pages: Int) -> RenderOptions {
        var options = RenderOptions()
        options.controls.batchTextures = pages
        return options
    }

    /// A page of one colour whose alpha falls with x, so what is under it shows and order matters.
    static func page(_ color: RGBA8, width: Int = 8, height: Int = 8) throws -> PixelImage {
        try TextureFixtures.image(width: width, height: height) { x, _ in
            RGBA8(color.r, color.g, color.b, UInt8(255 - x * 160 / max(width - 1, 1))).premultiplied()
        }
    }

    static func pageColor(_ number: Int) -> RGBA8 {
        RGBA8(UInt8(40 + number * 67 % 200), UInt8(20 + number * 131 % 220), UInt8(number * 29 % 256))
    }

    /// A renderer holding `count` pages named `p0`, `p1`, ...
    static func renderer(_ restrictions: GPURestrictions, pages count: Int) async throws -> OffscreenRenderer {
        let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
        for number in 0..<count {
            try renderer.setTexture(TextureID("p\(number)"), image: try page(pageColor(number)))
        }
        return renderer
    }

    /// Sprites that overlap, each one page, shifted a pixel so every one shows.
    static func sprites(_ pages: [Int]) -> [Sprite] {
        pages.enumerated().map { index, page in
            Sprite(rect: PixelRect(x: Float(index % 9), y: 0, width: 8, height: 8), layers: [SpriteLayer(fill: .texture(TextureID("p\(page)")))])
        }
    }

    // MARK: E-BATCH-1

    @Test(.requiresGPU) func `E-BATCH-1 500 sprites of one texture and one blend are one draw`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions, pages: 1)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let frame = FrameDescription(clearColor: .black, sprites: Self.sprites(Array(repeating: 0, count: 500)))
            #expect(try renderer.plan(frame, target: Self.target).batches == [FramePlan.Batch(draws: 0..<500, blend: Self.over, textures: [0])])
            let image = try renderer.render(frame, target: Self.target)
            // One draw for the 500, one for the final stage.
            #expect(renderer.counters.draws == 2 && renderer.counters.instances == 500)
            #expect(renderer.counters.textureBinds == 1 && renderer.counters.pipelineBinds == 2)
            #expect(try renderer.render(frame, target: Self.target, options: Self.single) == image)
            #expect(renderer.counters.draws == 501 && renderer.counters.instances == 500)
        }
    }

    @Test(.requiresGPU) func `E-BATCH-1 the postcard scene stays within 8 draws`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let postcard = try HarnessScene.postcard()
            try postcard.load(into: renderer)
            for seconds in [0, 0.7, 3.3] {
                _ = try postcard.render(at: EngineTime(seconds: seconds), with: renderer)
                #expect(renderer.counters.draws <= 8)
                // 21 pages in two sets, and the final stage.
                #expect(renderer.counters.draws == 3 && renderer.counters.instances == 24)
            }
        }
    }

    @Test(.requiresGPU) func `E-BATCH-1 a sprite mixing colour and texture layers is one draw`() async throws {
        let overlay = try HarnessScene.overlay()
        let plan = try BatchPlanTests.plan(overlay)
        // The opaque chart, then every blended quad and every layer of the three sprites, colours among textures.
        #expect(plan.batches.map(\.blend) == [.opaque, Self.over])
        #expect(plan.draws[plan.batches[1].draws].contains { $0.source == .color(RGBA8(96, 80, 0)) })
        #expect(plan.batches[1].draws.count == 10 && plan.batches[1].textures.count == 2)
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            try overlay.load(into: renderer)
            _ = try overlay.render(at: EngineTime(seconds: 0.5), with: renderer)
            #expect(renderer.counters.draws == 3 && renderer.counters.instances == 11)
        }
    }

    @Test(.requiresGPU) func `E-BATCH-1 a pipeline outside the frozen set ends the encoder with gpuFailure`() async throws {
        let device = try PipelineTests.device()
        for (restrictions, passCount) in bothPassLayouts {
            // Warmed for the drawable's format only: a batch into an rgba8 target has no pipeline.
            let warmup = try await MetalBackend.warm(device: device, restrictions: restrictions, targetFormats: [.bgra8Unorm])
            let backend = try MetalBackend(device: device, warmup: warmup)
            // The frames in the drawable's format are the ones that encode; the refused one counts nothing.
            defer { #expect(backend.counters.renderPasses == passCount, "\(restrictions)") }
            let quads = FrameDescription(quads: (0..<5).map { Quad(x: Float($0), y: 0, width: 1, height: 1, color: .red, blend: Self.over) })
            let drawn = try FramePlan(frame: quads, target: RenderTarget(width: 8, height: 8, format: .bgra8Unorm), options: RenderOptions(), table: .empty)
            _ = try backend.render(drawn, target: RenderTarget(width: 8, height: 8, format: .bgra8Unorm))
            let before = backend.counters
            #expect(before.draws == 2 && before.instances == 5)
            let text = await PipelineTests.gpuFailureText { _ = try PipelineTests.render(backend, quads, width: 8, height: 8) }
            #expect(text == "pipeline \(backend.passLayout == .singlePass ? "solid/premultipliedOver/singlePass" : "final/opaque/twoPass")/rgba8Unorm was not built at warm-up")
            // The refused frame counted nothing, and the encoder it opened was ended: the next frame encodes.
            #expect(backend.counters == before)
            _ = try backend.render(drawn, target: RenderTarget(width: 8, height: 8, format: .bgra8Unorm))
            #expect(backend.counters == before)
        }
    }

    // MARK: E-BATCH-2

    @Test(.requiresGPU) func `E-BATCH-2 counters report draws instances texture binds and pipeline binds`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions, pages: 3)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let frame = FrameDescription(
                quads: [
                    Quad(x: 0, y: 0, width: 4, height: 4, texture: "p0"), Quad(x: 4, y: 0, width: 4, height: 4, color: .red),
                    Quad(x: 8, y: 0, width: 4, height: 4, texture: "p1"),
                    Quad(x: 0, y: 4, width: 4, height: 4, texture: "p1", blend: Self.over),
                    Quad(x: 4, y: 4, width: 4, height: 4, color: .green, blend: Self.over),
                ],
                sprites: [Sprite(rect: PixelRect(x: 8, y: 4, width: 4, height: 4), layers: [SpriteLayer(fill: .texture("p2")), SpriteLayer(fill: .color(.blue), kind: .glow)])])
            _ = try renderer.render(frame, target: Self.target)
            var expected = renderer.counters
            // Two batches (opaque [p0, p1], blended [p1, p2]) and the final stage; seven quads and layers; a
            // pipeline per batch and the final one; p0 and p1, then p1 and p2 where they were.
            expected.draws = 3
            expected.instances = 7
            expected.pipelineBinds = 3
            expected.textureBinds = 4
            expected.texturePads = Self.K - 2
            #expect(renderer.counters == expected)
            #expect(renderer.counters.renderPasses == (renderer.capabilities.passLayout == .singlePass ? 1 : 2))
            // A frame with nothing in it resets every one of them.
            _ = try renderer.render(FrameDescription(), target: Self.target)
            expected.draws = 1
            expected.instances = 0
            expected.pipelineBinds = 1
            expected.textureBinds = 0
            expected.texturePads = 0
            #expect(renderer.counters == expected)
        }
    }

    @Test(.requiresGPU) func `E-BATCH-2 every catalogue scene is within its budget`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            for scene in try HarnessScene.catalogue() {
                let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
                defer { #expect(renderer.counters.renderPasses == passCount, "\(scene.name) \(restrictions)") }
                try scene.load(into: renderer)
                for seconds in [0, 0.5, 1.9, 7.25] {
                    _ = try scene.render(at: EngineTime(seconds: seconds), with: renderer)
                    #expect(scene.budget.holds(renderer.counters), "\(scene.name) at \(seconds): \(renderer.counters)")
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-BATCH-2 control a scene over its budget fails the check`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        for scene in try HarnessScene.catalogue() {
            try scene.load(into: renderer)
            _ = try scene.render(at: EngineTime(seconds: 0.5), with: renderer)
            let cost = renderer.counters
            // The budgets are what the scenes cost: one less of anything fails, exactly that much holds.
            #expect(HarnessScene.Budget(draws: cost.draws, textureBinds: cost.textureBinds, pipelineBinds: cost.pipelineBinds).holds(cost))
            #expect(!HarnessScene.Budget(draws: cost.draws - 1, textureBinds: cost.textureBinds, pipelineBinds: cost.pipelineBinds).holds(cost))
            #expect(!HarnessScene.Budget(draws: cost.draws, textureBinds: cost.textureBinds - 1, pipelineBinds: cost.pipelineBinds).holds(cost))
            #expect(!HarnessScene.Budget(draws: cost.draws, textureBinds: cost.textureBinds, pipelineBinds: cost.pipelineBinds - 1).holds(cost))
            #expect(scene.budget == HarnessScene.Budget(draws: cost.draws, textureBinds: cost.textureBinds, pipelineBinds: cost.pipelineBinds), "\(scene.name)")
        }
    }

    @Test(.requiresGPU) func `E-BATCH-2 a refused frame leaves the last frame's counters`() async throws {
        let renderer = try await Self.renderer(.none, pages: 2)
        _ = try renderer.render(FrameDescription(sprites: Self.sprites([0, 1, 0])), target: Self.target)
        let before = renderer.counters
        #expect(before.instances == 3 && before.textureBinds == 2)
        #expect(throws: EngineError.missingTexture("nowhere")) {
            try renderer.render(FrameDescription(quads: [Quad(x: 0, y: 0, width: 1, height: 1, texture: "nowhere")]), target: Self.target)
        }
        #expect(throws: EngineError.invalidTargetSize(width: 0, height: 4)) {
            try renderer.render(FrameDescription(), target: RenderTarget(width: 0, height: 4))
        }
        #expect(renderer.counters == before)
    }

    @Test(.requiresGPU) func `E-BATCH-2 a texture already bound is not bound again`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions, pages: Self.K + 1)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            func cost(_ frame: FrameDescription, _ options: RenderOptions = RenderOptions()) throws -> GPUCounters {
                _ = try renderer.render(frame, target: Self.target, options: options)
                return renderer.counters
            }
            // Two batches with the page at the same index: bound once.
            let shared = try cost(FrameDescription(quads: [
                Quad(x: 0, y: 0, width: 4, height: 4, texture: "p0"), Quad(x: 0, y: 0, width: 4, height: 4, texture: "p0", blend: Self.over),
            ]))
            #expect(shared.draws == 3 && shared.textureBinds == 1 && shared.texturePads == Self.K - 1)
            // Colours only: no bind and no pad.
            let colours = try cost(FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, color: .red)]))
            #expect(colours.textureBinds == 0 && colours.texturePads == 0)
            // A batch of 2 pages with K = 16 reports 2 texture binds, however many sprites use them.
            let two = try cost(FrameDescription(sprites: Self.sprites([0, 1, 0, 1, 1, 0])))
            #expect(two.draws == 2 && two.textureBinds == 2 && two.texturePads == Self.K - 2)
            // Exactly K pages: K binds and nothing left to pad.
            let full = try cost(FrameDescription(sprites: Self.sprites(Array(0..<Self.K))))
            #expect(full.draws == 2 && full.textureBinds == Self.K && full.texturePads == 0)
            // K + 1: the batch after the split rebinds only its new page; the other fifteen stay where they are.
            let split = try cost(FrameDescription(sprites: Self.sprites(Array(0...Self.K))))
            #expect(split.draws == 3 && split.textureBinds == Self.K + 1 && split.texturePads == 0)
            // [p0, p1] then, after the blend changes, [p0, p2]: p0 is where it was, so three binds; pads once, for
            // the frame.
            let again = try cost(FrameDescription(quads: [
                Quad(x: 0, y: 0, width: 4, height: 4, texture: "p0"), Quad(x: 4, y: 0, width: 4, height: 4, texture: "p1"),
                Quad(x: 0, y: 4, width: 4, height: 4, texture: "p0", blend: Self.over), Quad(x: 4, y: 4, width: 4, height: 4, texture: "p2", blend: Self.over),
            ]))
            #expect(again.draws == 3 && again.textureBinds == 3 && again.texturePads == Self.K - 2)
            // [p0, p1] then [p2, p0]: both indices change.
            let moved = try cost(FrameDescription(sprites: Self.sprites([0, 1, 2, 0])), Self.limited(2))
            #expect(moved.draws == 3 && moved.textureBinds == 4 && moved.texturePads == Self.K - 2)
            // A colour batch first: the pad waits for the first textured one.
            let late = try cost(FrameDescription(
                quads: [Quad(x: 0, y: 0, width: 4, height: 4, color: .red)], sprites: Self.sprites([3])))
            #expect(late.draws == 3 && late.textureBinds == 1 && late.texturePads == Self.K - 1)
        }
    }

    @Test(.requiresGPU) func `Perf E-BATCH-1 draws per scene`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        for scene in try HarnessScene.catalogue() {
            try scene.load(into: renderer)
            _ = try scene.render(at: .zero, with: renderer)
            print("PERF frame.draws.\(scene.name) \(renderer.counters.draws) draws count")
            #expect(renderer.counters.draws <= scene.budget.draws)
        }
    }

    @Test(.requiresGPU) func `Perf E-BATCH-2 state changes per scene`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        for scene in try HarnessScene.catalogue() {
            try scene.load(into: renderer)
            _ = try scene.render(at: .zero, with: renderer)
            print("PERF frame.instances.\(scene.name) \(renderer.counters.instances) instances count")
            print("PERF frame.texture_binds.\(scene.name) \(renderer.counters.textureBinds) binds count")
            print("PERF frame.binds.\(scene.name) \(renderer.counters.pipelineBinds) binds count")
            #expect(scene.budget.holds(renderer.counters))
        }
    }

    /// The scene draws of `frame` (the final stage's left out), the most over both pass layouts.
    static func sceneDraws(_ frame: FrameDescription, _ renderer: (GPURestrictions) async throws -> OffscreenRenderer) async throws -> Int {
        var most = 0
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await renderer(restrictions)
            _ = try renderer.render(frame, target: target)
            #expect(renderer.counters.renderPasses == passCount, "\(restrictions)")
            most = max(most, renderer.counters.draws - 1)
        }
        return most
    }

    /// The three counts the rows state outright (Test rule 10): the perf step runs only tests named `Perf`, so
    /// each has its probe here, on the frame its test draws.
    @Test(.requiresGPU) func `Perf E-BATCH-1 draws of 500 sprites of one texture and one blend`() async throws {
        let frame = FrameDescription(clearColor: .black, sprites: Self.sprites(Array(repeating: 0, count: 500)))
        let draws = try await Self.sceneDraws(frame) { try await Self.renderer($0, pages: 1) }
        print("PERF batch.draws.500_sprites_one_texture \(draws) draws count")
        #expect(draws == 1)
    }

    @Test(.requiresGPU) func `Perf E-BATCH-4 draws of sprites alternating between an ASTC page and an uncompressed one`() async throws {
        let draws = try await Self.sceneDraws(Self.alternating) { try await Self.mixedRenderer($0) }
        print("PERF batch.draws.astc_and_uncompressed \(draws) draws count")
        #expect(draws == 1)
    }

    @Test(.requiresGPU) func `Perf E-BATCH-5 draws of K plus one textures`() async throws {
        let draws = try await Self.sceneDraws(Self.overflowing) { try await Self.renderer($0, pages: Self.K + 1) }
        print("PERF batch.draws.k_plus_one_textures \(draws) draws count")
        #expect(draws == 2)
    }

    // MARK: E-BATCH-3

    /// 1,000 quads on whole pixels, each covering part of the target, so every pixel sees many of them in order.
    static func overlapping(_ blend: Quad.Blend, seed: UInt64) -> [Quad] {
        var random = SplitMix64(seed: seed)
        return (0..<1000).map { _ in
            let x = Int.random(in: 0..<12, using: &random)
            let y = Int.random(in: 0..<6, using: &random)
            let color = RGBA8(UInt8.random(in: 0...255, using: &random), UInt8.random(in: 0...255, using: &random), UInt8.random(in: 0...255, using: &random), blend == .opaque ? 255 : UInt8.random(in: 96...224, using: &random))
            return Quad(
                x: Float(x), y: Float(y), width: Float(Int.random(in: 1...(16 - x), using: &random)), height: Float(Int.random(in: 1...(8 - y), using: &random)),
                color: blend == .opaque ? color : color.premultiplied(), blend: blend)
        }
    }

    /// The catalogue's near-exact tier: 2/255 on 99.9% of the pixels, 8/255 on all.
    static let nearExact = NearExactTolerance(typicalDelta: 2, typicalPerMille: 999, maximumDelta: 8)

    @Test(.requiresGPU) func `E-BATCH-3 1000 overlapping blended quads composite in submission order`() async throws {
        let frame = FrameDescription(clearColor: RGBA8(40, 90, 160), quads: Self.overlapping(Self.over, seed: 0xBA7C_3001))
        let expected = try SpriteReference.render(frame, target: Self.target)
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let image = try renderer.render(frame, target: Self.target)
            #expect(renderer.counters.draws == 2 && renderer.counters.instances == 1000)
            #expect(try NearExact.compare(image, expected, tolerance: Self.nearExact).passed)
        }
    }

    @Test(.requiresGPU) func `E-BATCH-3 1000 overlapping opaque quads leave the last one on top`() async throws {
        let quads = Self.overlapping(.opaque, seed: 0xBA7C_3002)
        let clear = RGBA8(1, 2, 3)
        // Each pixel shows the last quad that covers it, in the bytes it was given.
        let expected = try expectedImage(width: 16, height: 8, clear: clear) { x, y in
            let last = quads.last { Float(x) >= $0.rect.x && Float(x) < $0.rect.x + $0.rect.width && Float(y) >= $0.rect.y && Float(y) < $0.rect.y + $0.rect.height }
            if case .color(let color) = last?.fill { return color }
            return nil
        }
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let image = try renderer.render(FrameDescription(clearColor: clear, quads: quads), target: Self.target)
            #expect(renderer.counters.draws == 2)
            #expect(try matchesExactly(image, expected))
        }
    }

    @Test(.requiresGPU) func `E-BATCH-3 control the same quads reversed miss the reference`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let blended = Self.overlapping(Self.over, seed: 0xBA7C_3001)
        let frame = FrameDescription(clearColor: RGBA8(40, 90, 160), quads: blended)
        let expected = try SpriteReference.render(frame, target: Self.target)
        let reversed = try renderer.render(FrameDescription(clearColor: frame.clearColor, quads: blended.reversed()), target: Self.target)
        #expect(try !NearExact.compare(reversed, expected, tolerance: Self.nearExact).passed)
        let opaque = Self.overlapping(.opaque, seed: 0xBA7C_3002)
        let forward = try renderer.render(FrameDescription(quads: opaque), target: Self.target)
        #expect(try !matchesExactly(try renderer.render(FrameDescription(quads: opaque.reversed()), target: Self.target), forward))
    }

    @Test(.requiresGPU) func `E-BATCH-3 order holds across a split and within one instance of a batch`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions, pages: 3)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            // A set of 2 and pages cycling through 3: a split at every third sprite, and the order survives it.
            let cycling = FrameDescription(clearColor: .black, sprites: Self.sprites((0..<30).map { $0 % 3 }))
            let reference = try renderer.render(cycling, target: Self.target, options: Self.single)
            #expect(renderer.counters.draws == 31)
            #expect(try renderer.render(cycling, target: Self.target, options: Self.limited(2)) == reference)
            #expect(renderer.counters.draws == 16)
            #expect(try renderer.render(cycling, target: Self.target) == reference)
            #expect(renderer.counters.draws == 2)
            // The other order is another image: the comparison can tell.
            let backwards = FrameDescription(clearColor: .black, sprites: cycling.sprites.reversed())
            #expect(try renderer.render(backwards, target: Self.target, options: Self.limited(2)) != reference)
            // One quad, and two identical quads: the second over the first.
            let one = Quad(x: 2, y: 2, width: 4, height: 4, color: RGBA8(255, 255, 255, 128).premultiplied(), blend: Self.over)
            let once = try renderer.render(FrameDescription(clearColor: .black, quads: [one]), target: Self.target)
            let twice = try renderer.render(FrameDescription(clearColor: .black, quads: [one, one]), target: Self.target)
            #expect(try NearExact.compare(once, try SpriteReference.render(FrameDescription(clearColor: .black, quads: [one]), target: Self.target), tolerance: SpriteGPUTests.tolerance).passed)
            #expect(try NearExact.compare(twice, try SpriteReference.render(FrameDescription(clearColor: .black, quads: [one, one]), target: Self.target), tolerance: SpriteGPUTests.tolerance).passed)
            #expect(once != twice)
        }
    }

    // MARK: E-BATCH-4

    /// A renderer with an ASTC page of four colours (`astc`, 8x8, linear) beside the uncompressed `p0` and `p1`.
    static func mixedRenderer(_ restrictions: GPURestrictions) async throws -> OffscreenRenderer {
        let renderer = try await Self.renderer(restrictions, pages: 2)
        try #require(renderer.pages.supportsASTC)
        let blocks = ASTCBlock.level(width: 8, height: 8) { bx, by in RGBA8(UInt8(60 + bx * 150), UInt8(200 - by * 120), 90, 255) }
        let file = KTX2File(encoding: .astc4x4, colorSpace: .linear, alpha: .premultiplied, width: 8, height: 8, levels: [blocks])
        _ = try await renderer.textures.load("astc", from: .bytes(file.encode()))
        return renderer
    }

    /// Sprites alternating in depth order between the ASTC page and an uncompressed one, submitted out of order.
    static let alternating: FrameDescription = {
        let sprites = (0..<8).map { index in
            Sprite(
                rect: PixelRect(x: Float(index), y: 0, width: 8, height: 8),
                layers: [SpriteLayer(fill: .texture(index % 2 == 0 ? "astc" : "p0"), intensity: 0.75)],
                order: SpriteOrder(depth: Float(index), id: index))
        }
        return FrameDescription(clearColor: RGBA8(10, 20, 30), sprites: [3, 0, 6, 1, 7, 4, 2, 5].map { sprites[$0] })
    }()

    @Test(.requiresGPU) func `E-BATCH-4 sprites alternating between an ASTC page and an uncompressed one are one draw`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.mixedRenderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let plan = try renderer.plan(Self.alternating, target: Self.target)
            #expect(plan.batches.count == 1 && plan.batches[0].textures.count == 2 && plan.batches[0].draws == 0..<8)
            #expect(plan.instances.map(\.slot) == [0, 1, 0, 1, 0, 1, 0, 1])
            let batched = try renderer.render(Self.alternating, target: Self.target)
            #expect(renderer.counters.draws == 2 && renderer.counters.textureBinds == 2)
            let reference = try renderer.render(Self.alternating, target: Self.target, options: Self.single)
            #expect(renderer.counters.draws == 9)
            #expect(try matchesExactly(batched, reference))
            // Both pages are in the picture: the ASTC block's colour at the left, the uncompressed page's over it.
            #expect(batched[0, 0] != batched[14, 0] && batched[0, 0] != RGBA8(10, 20, 30) && batched[14, 0] != RGBA8(10, 20, 30))
        }
    }

    @Test(.requiresGPU) func `E-BATCH-4 control without the slot index the pages are confused`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.mixedRenderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let reference = try renderer.render(Self.alternating, target: Self.target, options: Self.single)
            var broken = RenderOptions()
            broken.controls.slotIndex = false
            let confused = try renderer.render(Self.alternating, target: Self.target, options: broken)
            #expect(renderer.counters.draws == 2)
            #expect(try !matchesExactly(confused, reference))
        }
    }

    @Test(.requiresGPU) func `E-BATCH-4 every catalogue scene renders the same bytes batched and one draw per instance`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            for scene in try HarnessScene.catalogue() {
                let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
                defer { #expect(renderer.counters.renderPasses == passCount, "\(scene.name) \(restrictions)") }
                try scene.load(into: renderer)
                for seconds in [0, 0.85, 2.6] {
                    let frame = scene.frame(EngineTime(seconds: seconds))
                    let batched = try renderer.render(frame, target: scene.target)
                    let draws = renderer.counters.draws
                    let reference = try renderer.render(frame, target: scene.target, options: Self.single)
                    #expect(renderer.counters.draws == renderer.counters.instances + 1 && draws < renderer.counters.draws, "\(scene.name)")
                    #expect(try matchesExactly(batched, reference), "\(scene.name) at \(seconds)")
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-BATCH-4 a missing or non-resident page of a batch draws what the options say`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let gate = Gate()
            let renderer = try await OffscreenRenderer(
                device: HarnessGPU.current.device, restrictions: restrictions, textureBudget: .max,
                controls: MetalPageBackend.Controls(beforeCommit: { await gate.pass() }))
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            try renderer.setTexture("p0", image: try Self.page(Self.pageColor(0)))
            let source = TextureSource.bytes(KTX2File(levels: [try Self.page(Self.pageColor(1))]).encode())
            let textures = renderer.textures
            let load = Task { try await textures.load("late", from: source) }
            await gate.arrived(1)
            let frame = FrameDescription(clearColor: .black, sprites: [
                Sprite(rect: PixelRect(x: 0, y: 0, width: 8, height: 8), layers: [SpriteLayer(fill: .texture("p0"))]),
                Sprite(rect: PixelRect(x: 2, y: 0, width: 8, height: 8), layers: [SpriteLayer(fill: .texture("nowhere"))], alpha: 0.5),
                Sprite(rect: PixelRect(x: 4, y: 0, width: 8, height: 8), layers: [SpriteLayer(fill: .texture("late"))], alpha: 0.5),
                Sprite(rect: PixelRect(x: 6, y: 0, width: 8, height: 8), layers: [SpriteLayer(fill: .texture("p0"))]),
            ])
            #expect(throws: EngineError.missingTexture("nowhere")) { try renderer.render(frame, target: Self.target) }
            // The fallback and the placeholder are colour instances inside the one batch, shaded like their layers.
            var options = RenderOptions(missingTexture: .fallback, nonResident: .placeholder(.green))
            let plan = try renderer.plan(frame, target: Self.target, options: options)
            #expect(plan.batches == [FramePlan.Batch(draws: 0..<4, blend: Self.over, textures: [plan.table.index["p0"] ?? -1])])
            #expect(plan.instances.map(\.flags) == [FramePlan.Instance.textured, 0, 0, FramePlan.Instance.textured] && plan.nonResident == ["late"])
            let batched = try renderer.render(frame, target: Self.target, options: options)
            #expect(renderer.counters.draws == 2)
            options.controls.instancesPerDraw = 1
            #expect(try matchesExactly(batched, try renderer.render(frame, target: Self.target, options: options)))
            #expect(batched[9, 4] != batched[13, 4])
            // With nothing asked for, the pending page draws nothing and the batch is the two sprites of p0.
            let quiet = try renderer.plan(frame, target: Self.target, options: RenderOptions(missingTexture: .fallback))
            #expect(quiet.batches.map(\.draws) == [0..<3])
            gate.open()
            _ = try await load.value
        }
    }

    @Test(.requiresGPU) func `E-BATCH-4 pages of different sizes levels and sampling share a draw`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            try renderer.setTexture("dot", image: try PixelImage(width: 1, height: 1, filledWith: RGBA8(250, 120, 10)))
            let big = try TextureFixtures.image(width: 64, height: 64) { x, y in RGBA8(UInt8(x * 4), UInt8(y * 4), 128, 255) }
            let whole = [TextureRegion(name: "all", x: 0, y: 0, width: 64, height: 64)]
            _ = try await renderer.textures.load("mipped", from: .bytes(KTX2File(levels: try MipChain.build(big, levels: 4), regions: whole).encode()))
            _ = try await renderer.textures.load("flat", from: .bytes(KTX2File(levels: [big], regions: whole).encode()))
            let straight = try TextureFixtures.square(size: 16, margin: 4, color: RGBA8(0, 200, 255, 128))
            _ = try await renderer.textures.load("straight", from: .bytes(KTX2File(alpha: .straight, levels: [straight]).encode()))
            _ = try await renderer.textures.load("premultiplied", from: .bytes(KTX2File(levels: [try TextureFixtures.premultiplied(straight)]).encode()))
            let frame = FrameDescription(clearColor: RGBA8(30, 30, 30), quads: [
                Quad(x: 0, y: 0, width: 4, height: 8, texture: "dot", blend: Self.over),
                Quad(x: 3, y: 0, width: 5.5, height: 5.5, texture: "mipped", region: "all", sampling: .linear, blend: Self.over),
                Quad(x: 6, y: 1, width: 5.5, height: 5.5, texture: "flat", region: "all", sampling: .nearest, blend: Self.over),
                Quad(x: 8, y: 0, width: 6, height: 6, texture: "straight", blend: Self.over),
                Quad(x: 10, y: 2, width: 6, height: 6, texture: "premultiplied", blend: Self.over),
                Quad(x: 1, y: 5, width: 9, height: 3, texture: "mipped", region: "all", sampling: .nearest, blend: Self.over),
            ])
            let plan = try renderer.plan(frame, target: Self.target)
            #expect(plan.batches.count == 1 && plan.batches[0].textures.count == 5)
            #expect(Set(plan.instances.map(\.flags)).count >= 3 && plan.instances.map(\.lod).contains { $0 > 0 })
            let batched = try renderer.render(frame, target: Self.target)
            #expect(renderer.counters.draws == 2 && renderer.counters.textureBinds == 5)
            #expect(try matchesExactly(batched, try renderer.render(frame, target: Self.target, options: Self.single)))
        }
    }

    // MARK: E-BATCH-5

    static let overflowing = FrameDescription(clearColor: .black, sprites: sprites(Array(0...K)))

    @Test(.requiresGPU) func `E-BATCH-5 K plus one textures split into exactly two draws`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions, pages: Self.K + 1)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            #expect(try renderer.plan(Self.overflowing, target: Self.target).batches.map(\.draws) == [0..<Self.K, Self.K..<(Self.K + 1)])
            let split = try renderer.render(Self.overflowing, target: Self.target)
            // Two scene draws and the final stage.
            #expect(renderer.counters.draws == 3 && renderer.counters.instances == Self.K + 1)
            let reference = try renderer.render(Self.overflowing, target: Self.target, options: Self.single)
            #expect(renderer.counters.draws == Self.K + 2)
            #expect(try matchesExactly(split, reference))
            // K pages are one draw; with a smaller set the same picture takes more.
            _ = try renderer.render(FrameDescription(sprites: Self.sprites(Array(0..<Self.K))), target: Self.target)
            #expect(renderer.counters.draws == 2)
            #expect(try matchesExactly(try renderer.render(Self.overflowing, target: Self.target, options: Self.limited(4)), reference))
            #expect(renderer.counters.draws == 6)
            #expect(try matchesExactly(try renderer.render(Self.overflowing, target: Self.target, options: Self.limited(0)), reference))
            #expect(renderer.counters.draws == Self.K + 2)
        }
    }

    @Test(.requiresGPU) func `E-BATCH-5 control a split that reorders instances misses the reference`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions, pages: Self.K + 1)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let reference = try renderer.render(Self.overflowing, target: Self.target, options: Self.single)
            var plan = try renderer.plan(Self.overflowing, target: Self.target)
            #expect(try matchesExactly(try renderer.backend.render(plan, target: Self.target), reference))
            // The second batch drawn first: every instance is drawn, in the wrong order.
            plan.batches.reverse()
            let reordered = try renderer.backend.render(plan, target: Self.target)
            #expect(renderer.counters.draws == 3 && renderer.counters.instances == Self.K + 1)
            #expect(try !matchesExactly(reordered, reference))
        }
    }

    @Test(.requiresGPU) func `E-BATCH-5 shuffled submissions of K plus one textures give one framebuffer hash`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions, pages: Self.K + 1)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            var sprites = Self.sprites(Array(0...Self.K))
            for index in sprites.indices {
                sprites[index].order = SpriteOrder(depth: Float(index % 5), id: index)
            }
            let hash = try renderer.render(FrameDescription(clearColor: .black, sprites: sprites), target: Self.target).sha256
            var random = SplitMix64(seed: 0xBA7C_5001)
            for _ in 0..<1000 {
                sprites.shuffle(using: &random)
                #expect(try renderer.render(FrameDescription(clearColor: .black, sprites: sprites), target: Self.target).sha256 == hash)
                #expect(renderer.counters.draws == 3)
            }
        }
    }

    @Test(.requiresGPU) func `E-BATCH-5 the shader's texture array holds K`() async throws {
        let device = try PipelineTests.device()
        let library = try await PipelineTests.backend().library
        for layout in [PassLayout.singlePass, .twoPass] {
            for blend in Quad.Blend.allCases {
                let key = PipelineKey.scene(.textured, blend: blend, layout: layout, targetFormat: .rgba8Unorm)
                let descriptor = try MetalBackend.describe(key, library: library)
                let (_, reflection) = try await device.makeRenderPipelineState(descriptor: descriptor, options: [.bindingInfo])
                let textures = (reflection?.fragmentBindings ?? []).compactMap { $0 as? any MTLTextureBinding }
                // One binding of K elements starting at index 0, or K bindings: either way K pages and no more.
                #expect(textures.map { max($0.arrayLength, 1) }.reduce(0, +) == Self.K, "\(key)")
                #expect(textures.map(\.index).min() == 0)
                // The instances are read by both functions from buffer 0.
                #expect(reflection?.vertexBindings.contains { $0.type == .buffer && $0.index == 0 } == true)
                #expect(reflection?.fragmentBindings.contains { $0.type == .buffer && $0.index == 0 } == true)
            }
        }
        // The solid stage binds no page at all.
        let solid = try MetalBackend.describe(PipelineKey.scene(.solid, blend: .opaque, layout: .twoPass, targetFormat: .rgba8Unorm), library: library)
        let (_, reflection) = try await device.makeRenderPipelineState(descriptor: solid, options: [.bindingInfo])
        #expect(reflection?.fragmentBindings.contains { $0.type == .texture } == false)
    }
}
