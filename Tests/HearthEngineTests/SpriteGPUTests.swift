import Foundation
import HearthHarness
import Metal
import Testing

@testable import HearthEngine

/// Layers and blending on a real device (E-BLEND-1..3, -5..7), in the single pass and the two-pass fallback.
/// Every expected image is the CPU composite of `SpriteReference` or a number computed here; no stored reference.
@Suite struct SpriteGPUTests {
    static let target = RenderTarget(width: 16, height: 8)
    static let rect = PixelRect(x: 4, y: 0, width: 8, height: 8)
    /// A known opaque background.
    static let ground = RGBA8(40, 90, 160)
    /// The catalogue's bound: within 1/255 on every channel of every pixel.
    static let tolerance = NearExactTolerance(typicalDelta: 1, typicalPerMille: 1000, maximumDelta: 1)

    static let brick = RGBA8(200, 60, 30)
    static let glass = RGBA8(30, 200, 90, 128).premultiplied()
    static let lamp = RGBA8(96, 80, 0)

    /// An 8x8 premultiplied page: coverage rises with x from 0 to 255, colour changes with y.
    static func ramp() throws -> PixelImage {
        try TextureFixtures.image(width: 8, height: 8) { x, y in
            RGBA8(UInt8(255 - 20 * y), UInt8(40 + 25 * y), UInt8(30 * x), UInt8(x * 255 / 7)).premultiplied()
        }
    }

    static func renderer(_ restrictions: GPURestrictions = .none) async throws -> OffscreenRenderer {
        let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
        try renderer.setTexture("ramp", image: try ramp())
        return renderer
    }

    static func color(_ color: RGBA8, _ kind: SpriteLayer.Kind = .surface, intensity: Float = 1) -> SpriteLayer {
        SpriteLayer(fill: .color(color), kind: kind, intensity: intensity)
    }

    static func texture(_ kind: SpriteLayer.Kind = .surface, intensity: Float = 1) -> SpriteLayer {
        SpriteLayer(fill: .texture("ramp"), kind: kind, intensity: intensity)
    }

    static func frame(_ layers: [SpriteLayer], clear: RGBA8 = ground, tint: RGBA8 = .white, alpha: Float = 1, mode: Sprite.FillMode = .plain) -> FrameDescription {
        FrameDescription(clearColor: clear, sprites: [Sprite(rect: rect, layers: layers, tint: tint, alpha: alpha, mode: mode)])
    }

    static func reference(_ frame: FrameDescription) throws -> PixelImage {
        try SpriteReference.render(frame, target: target, textures: ["ramp": try ramp()])
    }

    static func passes(_ image: PixelImage, _ expected: PixelImage) throws -> Bool {
        try NearExact.compare(image, expected, tolerance: tolerance).passed
    }

    /// Whether `pixel` is within 1/255 of linear light `r`, `g`, `b`, encoded.
    static func reads(_ pixel: RGBA8?, _ r: Double, _ g: Double, _ b: Double) -> Bool {
        guard let pixel else { return false }
        return abs(Int(pixel.r) - ColorMathTests.encodedByte(r)) <= 1 && abs(Int(pixel.g) - ColorMathTests.encodedByte(g)) <= 1
            && abs(Int(pixel.b) - ColorMathTests.encodedByte(b)) <= 1
    }

    static func lin(_ byte: UInt8) -> Double {
        ColorMathTests.decode(Double(byte) / 255)
    }

    static func alphas(_ image: PixelImage) -> [UInt8] {
        stride(from: 3, to: image.bytes.count, by: 4).map { image.bytes[$0] }
    }

    // MARK: E-BLEND-1

    static let declared = [color(brick), texture(), color(glass)]

    @Test(.requiresGPU) func `E-BLEND-1 a stack of layers equals the reference composite in declared order`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for clear in [Self.ground, .clear, .white] {
                for layers in [Self.declared, [Self.texture(), Self.color(Self.glass)], [Self.color(Self.glass), Self.texture(), Self.texture(.glow)]] {
                    let frame = Self.frame(layers, clear: clear)
                    let image = try renderer.render(frame, target: Self.target)
                    let result = try NearExact.compare(image, try Self.reference(frame), tolerance: Self.tolerance)
                    #expect(result.passed, "\(restrictions) \(clear) \(layers.count): \(result)")
                    // Outside the sprite the frame is its clear colour.
                    #expect(image[3, 4] == clear && image[12, 4] == clear)
                }
            }
            // The top layer is what shows where it is opaque: the ramp's last column over the brick.
            let image = try renderer.render(Self.frame([Self.color(Self.brick), Self.texture()]), target: Self.target)
            #expect(image[11, 0] == (try Self.ramp())[7, 0] && image[4, 0] == Self.brick)
        }
    }

    @Test(.requiresGPU) func `E-BLEND-1 control swapping two layers changes the output and fails the declared composite`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            var swapped = Self.declared
            swapped.swapAt(1, 2)
            let declared = try renderer.render(Self.frame(Self.declared), target: Self.target)
            let image = try renderer.render(Self.frame(swapped), target: Self.target)
            #expect(try !matchesExactly(image, declared))
            #expect(try !Self.passes(image, try Self.reference(Self.frame(Self.declared))))
            // The same comparison passes for the order that was drawn: it is the order that fails it.
            #expect(try Self.passes(image, try Self.reference(Self.frame(swapped))))
            #expect(try Self.passes(declared, try Self.reference(Self.frame(Self.declared))))
        }
    }

    @Test(.requiresGPU) func `E-BLEND-1 the overlay scene draws its sprites as the reference composite`() async throws {
        let scene = try HarnessScene.overlay()
        let page = try #require(scene.textures.first { $0.name == "overlay/sprite" }).image
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            try scene.load(into: renderer)
            for seconds in [0.0, 1, 2, 3.5] {
                let frame = scene.frame(EngineTime(seconds: seconds))
                #expect(frame.sprites.count == 3)
                let image = try renderer.render(frame, target: scene.target)
                // Nothing else of the scene reaches the sprites' corner (the moving bar passes below row 40): there
                // the frame is its sprites over the ground.
                let alone = FrameDescription(clearColor: frame.clearColor, sprites: frame.sprites)
                let expected = try SpriteReference.render(alone, target: scene.target, textures: ["overlay/sprite": page])
                #expect(frame.sprites.allSatisfy { $0.rect.x >= 200 && $0.rect.y + $0.rect.height <= 40 })
                var worst = 0
                for y in 0..<40 {
                    for x in 200..<256 {
                        let (drawn, wanted) = (try #require(image[x, y]), try #require(expected[x, y]))
                        worst = max(worst, abs(Int(drawn.r) - Int(wanted.r)), abs(Int(drawn.g) - Int(wanted.g)), abs(Int(drawn.b) - Int(wanted.b)), abs(Int(drawn.a) - Int(wanted.a)))
                    }
                }
                #expect(worst <= 1, "\(restrictions) \(seconds)")
                // The silhouette is its flat colour where the sprite is opaque, the ground in its margin.
                #expect(image[240, 16] == RGBA8(24, 32, 56) && image[233, 9] == frame.clearColor)
            }
        }
        // The glow's intensity is a function of the injected time and nothing else.
        func intensity(_ seconds: Double) -> Float? {
            guard case .layer(let glow) = scene.frame(EngineTime(seconds: seconds)).sprites[0].stack[2] else { return nil }
            return glow.intensity
        }
        #expect(intensity(0) == 0 && intensity(1) == 0.25 && intensity(2) == 0.5 && intensity(6) == 0.5)
    }

    // MARK: E-BLEND-2

    @Test(.requiresGPU) func `E-BLEND-2 glow over a known background equals background plus light`() async throws {
        let g = Self.ground
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            // A light is what its colour holds; its alpha is not coverage and is dropped.
            for alpha in [UInt8(255), 128, 0] {
                let light = RGBA8(Self.lamp.r, Self.lamp.g, Self.lamp.b, alpha)
                let image = try renderer.render(Self.frame([Self.color(light, .glow)]), target: Self.target)
                for (x, y) in [(4, 0), (8, 4), (11, 7)] {
                    #expect(Self.reads(image[x, y], Self.lin(g.r) + Self.lin(light.r), Self.lin(g.g) + Self.lin(light.g), Self.lin(g.b) + Self.lin(light.b)), "\(restrictions) \(alpha)")
                    #expect(image[x, y]?.a == 255)
                }
                #expect(image[3, 0] == g && image[12, 7] == g)
                #expect(try Self.passes(image, try Self.reference(Self.frame([Self.color(light, .glow)]))))
            }
            // A textured light: the page's premultiplied colour, added.
            let textured = try renderer.render(Self.frame([Self.texture(.glow)]), target: Self.target)
            let page = try Self.ramp()
            for y in 0..<8 {
                for x in 0..<8 {
                    let texel = try #require(page[x, y])
                    #expect(Self.reads(textured[4 + x, y], Self.lin(g.r) + Self.lin(texel.r), Self.lin(g.g) + Self.lin(texel.g), Self.lin(g.b) + Self.lin(texel.b)), "\(x) \(y)")
                    #expect(textured[4 + x, y]?.a == 255)
                }
            }
        }
    }

    /// Four lights whose every partial sum is a float16: channels of 0 or 1, scaled by multiples of 2^-5.
    static let gridLights = [
        color(RGBA8(255, 0, 0), .glow, intensity: 0.125), color(RGBA8(255, 255, 0), .glow, intensity: 0.25),
        color(RGBA8(0, 255, 255), .glow, intensity: 0.0625), color(.white, .glow, intensity: 0.09375),
    ]
    static let anyLights = [
        color(lamp, .glow, intensity: 0.3), color(RGBA8(13, 200, 77), .glow, intensity: 0.7),
        color(RGBA8(255, 3, 128), .glow, intensity: 0.55), texture(.glow),
    ]

    @Test(.requiresGPU) func `E-BLEND-2 permuting glow order changes nothing`() async throws {
        let orders = SpriteStackTests.permutations(4)
        #expect(orders.count == 24)
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            // On the grid: the same bytes in every order, and they are the sum.
            let first = try renderer.render(Self.frame(Self.gridLights, clear: .black), target: Self.target)
            #expect(Self.reads(first[8, 4], 0.46875, 0.40625, 0.15625) && first[8, 4]?.a == 255)
            for order in orders {
                let image = try renderer.render(Self.frame(order.map { Self.gridLights[$0] }, clear: .black), target: Self.target)
                #expect(image == first, "\(restrictions) \(order)")
            }
            // Any lights, over any background: each order within 1/255 of the sum, and of every other order.
            let expected = try Self.reference(Self.frame(Self.anyLights))
            var images = [PixelImage]()
            for order in orders {
                let image = try renderer.render(Self.frame(order.map { Self.anyLights[$0] }), target: Self.target)
                #expect(try Self.passes(image, expected), "\(restrictions) \(order)")
                for (earlier, other) in images.enumerated() {
                    #expect(try Self.passes(image, other), "\(restrictions) \(order) against \(orders[earlier])")
                }
                images.append(image)
            }
            #expect(images.count == 24)
            // Glows commute with each other, not with a surface between them: the stack below and above one keeps its place.
            let around = [Self.gridLights[0], Self.color(Self.glass), Self.gridLights[1]]
            let frame = Self.frame(around)
            #expect(try Self.passes(try renderer.render(frame, target: Self.target), try Self.reference(frame)))
        }
    }

    @Test(.requiresGPU) func `E-BLEND-2 glow and surface layers share the one premultiplied pipeline`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let warmed = renderer.counters.pipelinesCreated
            let layers = [Self.texture(), Self.texture(.glow), Self.texture(), Self.texture(.glow, intensity: 0.5)]
            let plan = try renderer.plan(Self.frame(layers), target: Self.target)
            let keys = Set(plan.draws.map { PipelineKey.scene($0.source, blend: $0.blend, layout: renderer.capabilities.passLayout, targetFormat: Self.target.format) })
            #expect(plan.draws.count == 4 && keys.count == 1)
            for key in keys {
                let descriptor = try MetalBackend.describe(key, library: renderer.backend.library)
                let index = try #require(key.attachments.firstIndex { $0.writes })
                let scene = try #require(descriptor.colorAttachments[index])
                #expect(scene.isBlendingEnabled)
                #expect(scene.sourceRGBBlendFactor == .one && scene.sourceAlphaBlendFactor == .one)
                #expect(scene.destinationRGBBlendFactor == .oneMinusSourceAlpha && scene.destinationAlphaBlendFactor == .oneMinusSourceAlpha)
                #expect(scene.rgbBlendOperation == .add && scene.alphaBlendOperation == .add)
            }
            _ = try renderer.render(Self.frame(layers), target: Self.target)
            // Four layers in one draw, and the final stage; one scene pipeline and the final one; nothing built.
            #expect(renderer.counters.instances == 4 && renderer.counters.draws == 2 && renderer.counters.pipelineBinds == 2)
            #expect(renderer.counters.pipelinesCreated == warmed)
            // Colour layers are the solid pipeline, glow or not: still one bind for them.
            _ = try renderer.render(Self.frame([Self.color(Self.brick), Self.color(Self.lamp, .glow), Self.color(Self.glass)]), target: Self.target)
            #expect(renderer.counters.instances == 3 && renderer.counters.draws == 2 && renderer.counters.pipelineBinds == 2)
            #expect(renderer.counters.pipelinesCreated == warmed)
        }
    }

    @Test(.requiresGPU) func `E-BLEND-2 control a light drawn as a surface layer fails background plus light`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let expected = try Self.reference(Self.frame([Self.color(Self.lamp, .glow)]))
            let covered = try renderer.render(Self.frame([Self.color(Self.lamp, .surface)]), target: Self.target)
            #expect(try !Self.passes(covered, expected))
            // With coverage the light replaces the background.
            #expect(covered[8, 4] == Self.lamp)
            #expect(try Self.passes(try renderer.render(Self.frame([Self.color(Self.lamp, .glow)]), target: Self.target), expected))
        }
    }

    @Test(.requiresGPU) func `E-BLEND-2 control permuting surface layers changes the output`() async throws {
        let renderer = try await Self.renderer()
        let layers = [Self.color(Self.glass), Self.color(RGBA8(250, 20, 20, 128).premultiplied())]
        let image = try renderer.render(Self.frame(layers), target: Self.target)
        let reversed = Array(layers.reversed())
        let swapped = try renderer.render(Self.frame(reversed), target: Self.target)
        #expect(image != swapped)
        #expect(try !Self.passes(swapped, try Self.reference(Self.frame(layers))))
        #expect(try Self.passes(swapped, try Self.reference(Self.frame(reversed))))
    }

    @Test(.requiresGPU) func `E-BLEND-2 light over a clear target, a sum past one and a black light`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            // Light has no coverage: over nothing it is light at alpha 0.
            let alone = try renderer.render(Self.frame([Self.color(Self.lamp, .glow)], clear: .clear), target: Self.target)
            #expect(alone[8, 4] == RGBA8(Self.lamp.r, Self.lamp.g, Self.lamp.b, 0))
            #expect(alone[0, 0] == .clear)
            // Past one the final stage clamps.
            let bright = [Self.color(.white, .glow), Self.color(.white, .glow), Self.color(RGBA8(200, 200, 200), .glow)]
            let saturated = try renderer.render(Self.frame(bright), target: Self.target)
            #expect(saturated[8, 4] == .white && saturated[0, 0] == Self.ground)
            // No light, no change.
            let background = try renderer.render(FrameDescription(clearColor: Self.ground), target: Self.target)
            #expect(try renderer.render(Self.frame([Self.color(.black, .glow), Self.color(.clear, .glow)]), target: Self.target) == background)
        }
    }

    // MARK: E-BLEND-3

    @Test(.requiresGPU) func `E-BLEND-3 intensity 0 is the layer absent, 1 the layer and a half the linear half`() async throws {
        let g = Self.ground
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let base = try renderer.render(Self.frame([Self.color(Self.glass)]), target: Self.target)
            for kind in SpriteLayer.Kind.allCases {
                for fill in [Quad.Fill.color(Self.lamp), .texture("ramp")] {
                    func layers(_ intensity: Float) -> [SpriteLayer] {
                        [Self.color(Self.glass), SpriteLayer(fill: fill, kind: kind, intensity: intensity)]
                    }
                    // 0: the bytes of the stack without the layer, and no draw for it.
                    #expect(try renderer.render(Self.frame(layers(0)), target: Self.target) == base)
                    #expect(renderer.counters.draws == 2)
                    // 1: the layer, as E-BLEND-2 draws it.
                    let full = try renderer.render(Self.frame(layers(1)), target: Self.target)
                    #expect(full == (try renderer.render(Self.frame([Self.color(Self.glass), SpriteLayer(fill: fill, kind: kind)]), target: Self.target)))
                    #expect(try Self.passes(full, try Self.reference(Self.frame(layers(1)))))
                    #expect(full != base)
                    // A half and the steps around it: the linear fraction.
                    for intensity in [Float(0.5), 0.25, 0.75] {
                        let image = try renderer.render(Self.frame(layers(intensity)), target: Self.target)
                        #expect(try Self.passes(image, try Self.reference(Self.frame(layers(intensity)))), "\(restrictions) \(kind) \(intensity)")
                    }
                }
            }
            // The number itself: half the lamp's light over the ground.
            let half = try renderer.render(Self.frame([Self.color(Self.lamp, .glow, intensity: 0.5)]), target: Self.target)
            #expect(Self.reads(half[8, 4], Self.lin(g.r) + Self.lin(Self.lamp.r) / 2, Self.lin(g.g) + Self.lin(Self.lamp.g) / 2, Self.lin(g.b)))
            // Half an opaque white surface over black is 188, the linear half, not 128.
            let white = try renderer.render(Self.frame([Self.color(.white, intensity: 0.5)], clear: .black), target: Self.target)
            let pixel = try #require(white[8, 4])
            #expect(abs(Int(pixel.r) - 188) <= 1 && pixel.g == pixel.r && pixel.b == pixel.r && pixel.a == 255)
        }
    }

    @Test(.requiresGPU) func `E-BLEND-3 control half of the encoded value is not the linear half`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let half = Self.frame([Self.color(.white, .glow, intensity: 0.5)], clear: .black)
            let image = try renderer.render(half, target: Self.target)
            // Half of the encoded bytes: 128 where the linear half is 188.
            let encoded = try expectedImage(width: 16, height: 8, clear: .black) { x, _ in (4..<12).contains(x) ? RGBA8(128, 128, 128) : nil }
            #expect(try !Self.passes(image, encoded))
            #expect(try Self.passes(image, try Self.reference(half)))
            // The whole light fails the half's reference.
            let full = try renderer.render(Self.frame([Self.color(.white, .glow)], clear: .black), target: Self.target)
            #expect(try !Self.passes(full, try Self.reference(half)))
        }
    }

    // MARK: E-BLEND-5

    @Test(.requiresGPU) func `E-BLEND-5 identity tint and alpha are the layers as quads draw them`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for clear in [Self.ground, .clear] {
                let quads = Self.declared.map { Quad(rect: Self.rect, fill: $0.fill, blend: .premultipliedOver) }
                let asQuads = try renderer.render(FrameDescription(clearColor: clear, quads: quads), target: Self.target)
                let asSprite = try renderer.render(Self.frame(Self.declared, clear: clear, tint: .white, alpha: 1), target: Self.target)
                #expect(try matchesExactly(asSprite, asQuads), "\(restrictions) \(clear)")
            }
            let plan = try renderer.plan(Self.frame(Self.declared), target: Self.target)
            #expect(plan.draws.count == 3 && plan.draws.allSatisfy { $0.shading == .identity })
        }
    }

    @Test(.requiresGPU) func `E-BLEND-5 alpha 0 draws nothing`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for clear in [Self.ground, .clear] {
                let background = try renderer.render(FrameDescription(clearColor: clear), target: Self.target)
                let layers = Self.declared + [Self.texture(.glow)]
                #expect(try renderer.render(Self.frame(layers, clear: clear, alpha: 0), target: Self.target) == background)
                // The frame's only draw is the final stage.
                #expect(renderer.counters.draws == 1)
                #expect(try renderer.render(Self.frame(layers, clear: clear, alpha: 1), target: Self.target) != background)
                #expect(renderer.counters.instances == 4)
            }
        }
    }

    @Test(.requiresGPU) func `E-BLEND-5 a tint multiplies in linear light and alpha fades the stack`() async throws {
        let warm = RGBA8(200, 100, 50)
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for (tint, alpha) in [(warm, Float(1)), (.white, 0.6), (warm, 0.6), (RGBA8(255, 255, 255, 128).premultiplied(), 1), (warm, 0.25)] {
                for clear in [Self.ground, .clear] {
                    let frame = Self.frame(Self.declared + [Self.texture(.glow)], clear: clear, tint: tint, alpha: alpha)
                    let result = try NearExact.compare(try renderer.render(frame, target: Self.target), try Self.reference(frame), tolerance: Self.tolerance)
                    #expect(result.passed, "\(restrictions) \(tint) \(alpha) \(clear): \(result)")
                }
            }
            // White tinted is the tint; half of white over black is the linear half.
            let tinted = try renderer.render(Self.frame([Self.color(.white)], tint: warm), target: Self.target)
            #expect(tinted[8, 4] == warm)
            let faded = try #require(try renderer.render(Self.frame([Self.color(.white)], clear: .black, alpha: 0.5), target: Self.target)[8, 4])
            #expect(abs(Int(faded.r) - 188) <= 1 && faded.a == 255)
            // Over nothing, alpha is the coverage that is left.
            let over = try #require(try renderer.render(Self.frame([Self.color(.white)], clear: .clear, alpha: 0.5), target: Self.target)[8, 4])
            #expect(abs(Int(over.r) - 188) <= 1 && abs(Int(over.a) - 128) <= 1)
        }
    }

    @Test(.requiresGPU) func `E-BLEND-5 a clear tint leaves the background`() async throws {
        let renderer = try await Self.renderer()
        let background = try renderer.render(FrameDescription(clearColor: Self.ground), target: Self.target)
        #expect(try renderer.render(Self.frame(Self.declared + [Self.texture(.glow)], tint: .clear), target: Self.target) == background)
        // It is drawn, as zeros: only alpha and intensity make a layer absent.
        #expect(renderer.counters.instances == 4)
    }

    @Test(.requiresGPU) func `E-BLEND-5 control a tinted sprite fails the identity comparison`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let quads = Self.declared.map { Quad(rect: Self.rect, fill: $0.fill, blend: .premultipliedOver) }
            let asQuads = try renderer.render(FrameDescription(clearColor: Self.ground, quads: quads), target: Self.target)
            for (tint, alpha) in [(RGBA8(254, 255, 255), Float(1)), (.white, 0.99), (RGBA8(200, 100, 50), 1)] {
                let image = try renderer.render(Self.frame(Self.declared, tint: tint, alpha: alpha), target: Self.target)
                #expect(try !matchesExactly(image, asQuads), "\(tint) \(alpha)")
            }
            #expect(try !Self.passes(try renderer.render(Self.frame(Self.declared, tint: RGBA8(200, 100, 50)), target: Self.target), asQuads))
        }
    }

    // MARK: E-BLEND-6

    static let gilt = RGBA8(250, 210, 40, 160).premultiplied()
    static let trim = color(gilt)

    /// The brick under the ramp with a slot between them, or another stack.
    static func trimmed(_ inserts: [Sprite.Insert], stack: [Sprite.Element]? = nil) -> FrameDescription {
        let between: [Sprite.Element] = [.layer(color(brick)), .slot("trim"), .layer(texture())]
        return FrameDescription(clearColor: ground, sprites: [Sprite(rect: rect, stack: stack ?? between, inserts: inserts)])
    }

    @Test(.requiresGPU) func `E-BLEND-6 a trim inserted between two layers draws above the lower and below the upper`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let frame = Self.trimmed([Sprite.Insert(slot: "trim", layer: Self.trim)])
            let image = try renderer.render(frame, target: Self.target)
            #expect(try Self.passes(image, try Self.reference(frame)))
            // The reference is the three layers in that order.
            #expect(try Self.reference(frame) == (try Self.reference(Self.frame([Self.color(Self.brick), Self.trim, Self.texture()]))))
            // Below the upper: where the ramp is opaque it hides the trim.
            #expect(image[11, 3] == (try Self.ramp())[7, 3])
            // Above the lower: where the ramp is clear the trim covers the brick by its alpha.
            let a = 160.0 / 255
            let t = Self.gilt
            #expect(Self.reads(image[4, 3], Self.lin(t.r) + Self.lin(Self.brick.r) * (1 - a), Self.lin(t.g) + Self.lin(Self.brick.g) * (1 - a), Self.lin(t.b) + Self.lin(Self.brick.b) * (1 - a)))
            // Two trims in one slot, in the order given.
            let second = Self.color(RGBA8(20, 20, 20, 128).premultiplied())
            let two = Self.trimmed([Sprite.Insert(slot: "trim", layer: Self.trim), Sprite.Insert(slot: "trim", layer: second)])
            #expect(try Self.passes(try renderer.render(two, target: Self.target), try Self.reference(Self.frame([Self.color(Self.brick), Self.trim, second, Self.texture()]))))
        }
    }

    @Test(.requiresGPU) func `E-BLEND-6 removing the trim restores the original bytes`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let original = try renderer.render(Self.trimmed([]), target: Self.target)
            let with = try renderer.render(Self.trimmed([Sprite.Insert(slot: "trim", layer: Self.trim)]), target: Self.target)
            #expect(with != original)
            let removed = try renderer.render(Self.trimmed([]), target: Self.target)
            #expect(removed == original)
            #expect(removed.sha256 == original.sha256)
            // A slot nothing is inserted into is nothing: the bytes of the stack without it.
            #expect(original == (try renderer.render(Self.frame([Self.color(Self.brick), Self.texture()]), target: Self.target)))
            #expect(renderer.counters.instances == 2)
        }
    }

    @Test(.requiresGPU) func `E-BLEND-6 control a trim appended on top fails the comparison`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let between = try Self.reference(Self.trimmed([Sprite.Insert(slot: "trim", layer: Self.trim)]))
            let top: [Sprite.Element] = [.layer(Self.color(Self.brick)), .layer(Self.texture()), .slot("trim")]
            let bottom: [Sprite.Element] = [.slot("trim"), .layer(Self.color(Self.brick)), .layer(Self.texture())]
            for stack in [top, bottom] {
                let image = try renderer.render(Self.trimmed([Sprite.Insert(slot: "trim", layer: Self.trim)], stack: stack), target: Self.target)
                #expect(try !Self.passes(image, between))
            }
        }
    }

    // MARK: E-BLEND-7

    static let flat = RGBA8(20, 40, 200)

    @Test(.requiresGPU) func `E-BLEND-7 a silhouette keeps the exact alpha of the sprite`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for layers in [[Self.texture()], [Self.texture(), Self.color(Self.glass)], [Self.texture(intensity: 0.5), Self.color(Self.glass)]] {
                for alpha in [Float(1), 0.5] {
                    let plain = try renderer.render(Self.frame(layers, clear: .clear, alpha: alpha), target: Self.target)
                    let frame = Self.frame(layers, clear: .clear, alpha: alpha, mode: .silhouette(Self.flat))
                    let image = try renderer.render(frame, target: Self.target)
                    // The exact alpha, pixel for pixel, and it is not trivial: the ramp has every coverage.
                    #expect(Self.alphas(image) == Self.alphas(plain), "\(restrictions) \(layers.count) \(alpha)")
                    #expect(Set(Self.alphas(image)).count >= 8)
                    #expect(image != plain)
                    // rgb replaced: the flat colour at that coverage.
                    #expect(try Self.passes(image, try Self.reference(frame)))
                }
            }
            // One layer: every pixel is the flat colour times the texel's alpha.
            let image = try renderer.render(Self.frame([Self.texture()], clear: .clear, mode: .silhouette(Self.flat)), target: Self.target)
            let page = try Self.ramp()
            for x in 0..<8 {
                let a = Double(try #require(page[x, 2]).a) / 255
                #expect(Self.reads(image[4 + x, 2], Self.lin(Self.flat.r) * a, Self.lin(Self.flat.g) * a, Self.lin(Self.flat.b) * a))
                #expect(image[4 + x, 2]?.a == page[x, 2]?.a)
            }
            #expect(image[11, 2] == Self.flat)
            // Over a background the silhouette is the flat colour through the sprite's coverage.
            let over = Self.frame(Self.declared, mode: .silhouette(Self.flat))
            let drawn = try renderer.render(over, target: Self.target)
            #expect(try Self.passes(drawn, try Self.reference(over)))
            #expect(Self.reads(drawn[4, 0], Self.lin(Self.flat.r), Self.lin(Self.flat.g), Self.lin(Self.flat.b)))
        }
    }

    @Test(.requiresGPU) func `E-BLEND-7 desaturate 1 equals the luminance reference and 0 is identity`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            // The number: an opaque colour becomes its Rec. 709 luminance in linear light on every channel.
            let luminance = 0.2126 * Self.lin(Self.brick.r) + 0.7152 * Self.lin(Self.brick.g) + 0.0722 * Self.lin(Self.brick.b)
            let grey = try #require(try renderer.render(Self.frame([Self.color(Self.brick)], mode: .desaturated(amount: 1, dim: 0)), target: Self.target)[8, 4])
            #expect(Self.reads(grey, luminance, luminance, luminance) && grey.a == 255)
            #expect(abs(Int(grey.r) - Int(Self.brick.r)) > 50 && abs(Int(grey.g) - Int(Self.brick.g)) > 30)
            for clear in [Self.ground, .clear] {
                let layers = Self.declared + [Self.texture(.glow, intensity: 0.5)]
                let plain = try renderer.render(Self.frame(layers, clear: clear), target: Self.target)
                let full = Self.frame(layers, clear: clear, mode: .desaturated(amount: 1, dim: 0))
                let image = try renderer.render(full, target: Self.target)
                let result = try NearExact.compare(image, try Self.reference(full), tolerance: Self.tolerance)
                #expect(result.passed, "\(restrictions) \(clear): \(result)")
                // Coverage is untouched.
                #expect(Self.alphas(image) == Self.alphas(plain))
                // 0 is identity, to the byte.
                let none = try renderer.render(Self.frame(layers, clear: clear, mode: .desaturated(amount: 0, dim: 0)), target: Self.target)
                #expect(try matchesExactly(none, plain), "\(restrictions) \(clear)")
            }
        }
    }

    @Test(.requiresGPU) func `E-BLEND-7 dim scales light and keeps alpha`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let plain = try renderer.render(Self.frame(Self.declared, clear: .clear), target: Self.target)
            for dim in [Float(0.5), 0.25, 1] {
                for amount in [Float(0), 1] {
                    let frame = Self.frame(Self.declared, clear: .clear, mode: .desaturated(amount: amount, dim: dim))
                    let image = try renderer.render(frame, target: Self.target)
                    #expect(try Self.passes(image, try Self.reference(frame)), "\(restrictions) \(dim) \(amount)")
                    #expect(Self.alphas(image) == Self.alphas(plain))
                }
            }
            // The numbers: half the light of an opaque colour; all of it gone at 1, the coverage still there.
            let half = try renderer.render(Self.frame([Self.color(Self.brick)], clear: .clear, mode: .desaturated(amount: 0, dim: 0.5)), target: Self.target)
            #expect(Self.reads(half[8, 4], Self.lin(Self.brick.r) / 2, Self.lin(Self.brick.g) / 2, Self.lin(Self.brick.b) / 2) && half[8, 4]?.a == 255)
            let black = try renderer.render(Self.frame(Self.declared, clear: .clear, mode: .desaturated(amount: 0, dim: 1)), target: Self.target)
            #expect(stride(from: 0, to: black.bytes.count, by: 4).allSatisfy { black.bytes[$0] == 0 && black.bytes[$0 + 1] == 0 && black.bytes[$0 + 2] == 0 })
            #expect(Self.alphas(black) == Self.alphas(plain) && black[8, 4]?.a == 255)
        }
    }

    @Test(.requiresGPU) func `E-BLEND-7 half desaturation is the midpoint and a glow under a silhouette adds nothing`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let layers = Self.declared + [Self.texture(.glow)]
            for amount in [Float(0.5), 0.25] {
                let frame = Self.frame(layers, mode: .desaturated(amount: amount, dim: 0))
                #expect(try Self.passes(try renderer.render(frame, target: Self.target), try Self.reference(frame)), "\(amount)")
            }
            let lit = try renderer.render(Self.frame(layers, mode: .silhouette(Self.flat)), target: Self.target)
            #expect(renderer.counters.instances == 3)
            #expect(lit == (try renderer.render(Self.frame(Self.declared, mode: .silhouette(Self.flat)), target: Self.target)))
            #expect(try Self.passes(lit, try Self.reference(Self.frame(layers, mode: .silhouette(Self.flat)))))
        }
    }

    @Test(.requiresGPU) func `E-BLEND-7 control the plain sprite fails the silhouette and luminance references`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let plain = try renderer.render(Self.frame(Self.declared), target: Self.target)
            let silhouette = Self.frame(Self.declared, mode: .silhouette(Self.flat))
            let grey = Self.frame(Self.declared, mode: .desaturated(amount: 1, dim: 0))
            let dim = Self.frame(Self.declared, mode: .desaturated(amount: 0, dim: 0.5))
            for frame in [silhouette, grey, dim] {
                #expect(try !Self.passes(plain, try Self.reference(frame)))
                // The same comparison passes for the mode's own render.
                #expect(try Self.passes(try renderer.render(frame, target: Self.target), try Self.reference(frame)))
            }
            // A luminance of other weights (the mean of the channels) is not the reference either.
            let mean = (Self.lin(Self.brick.r) + Self.lin(Self.brick.g) + Self.lin(Self.brick.b)) / 3
            let pixel = try renderer.render(Self.frame([Self.color(Self.brick)], mode: .desaturated(amount: 1, dim: 0)), target: Self.target)[8, 4]
            #expect(!Self.reads(pixel, mean, mean, mean))
        }
    }
}
