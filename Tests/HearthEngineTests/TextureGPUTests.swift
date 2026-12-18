import Foundation
@testable import HearthEngine
import HearthHarness
import Metal
import Testing

/// Textures on a real device. Every expectation is computed in the test; no stored reference image.
@Suite struct TextureGPUTests {
    static func renderer(
        budget: Int = .max, restrictions: GPURestrictions = .none, controls: MetalPageBackend.Controls = .init()
    ) async throws -> OffscreenRenderer {
        try await OffscreenRenderer(
            device: HarnessGPU.current.device, restrictions: restrictions, textureBudget: budget, controls: controls)
    }

    static func page(_ renderer: OffscreenRenderer, _ id: TextureID) -> MetalPage? {
        renderer.textures.registry.resident(id)?.page as? MetalPage
    }

    static func flat(_ color: RGBA8, _ width: Int = 4, _ height: Int = 4) throws -> TextureSource {
        .bytes(try TextureFixtures.flatLevels(width: width, height: height, levels: 1) { _ in color })
    }

    static func filled(_ width: Int, _ height: Int, _ color: RGBA8) throws -> PixelImage {
        try PixelImage(width: width, height: height, filledWith: color)
    }

    /// An 8-bit value read as linear light and encoded with the sRGB transfer function: what a linear page's
    /// texel reads back as (E-COL-1).
    static func encoded(_ value: UInt8) -> UInt8 {
        UInt8(ColorMathTests.encodedByte(Double(value) / 255))
    }

    /// The ramp's texels as a linear page shows them.
    static func encodedRamp() throws -> PixelImage {
        try TextureFixtures.image(width: 256, height: 1) { x, _ in
            RGBA8(encoded(UInt8(x)), encoded(UInt8(255 - x)), encoded(UInt8(x / 2)), 255)
        }
    }

    static func nearExact(_ actual: PixelImage, _ expected: PixelImage) throws -> Bool {
        try NearExact.compare(actual, expected, tolerance: .catalogue).passed
    }

    // MARK: E-TEX-1

    static func ramp(_ colorSpace: TextureColorSpace) throws -> TextureSource {
        let image = try TextureFixtures.image(width: 256, height: 1) { x, _ in RGBA8(UInt8(x), UInt8(255 - x), UInt8(x / 2), 255) }
        return .bytes(KTX2File(colorSpace: colorSpace, levels: [image]).encode())
    }

    static func rampFrame(_ id: TextureID) -> FrameDescription {
        FrameDescription(quads: [Quad(x: 0, y: 0, width: 256, height: 1, texture: id)])
    }

    @Test(.requiresGPU) func `E-TEX-1 an sRGB flagged texture is decoded on sampling, a linear one is not`() async throws {
        let renderer = try await Self.renderer()
        _ = try await renderer.textures.load("srgb", from: try Self.ramp(.sRGB))
        _ = try await renderer.textures.load("linear", from: try Self.ramp(.linear))
        let target = RenderTarget(width: 256, height: 1)
        let stored = try TextureFixtures.image(width: 256, height: 1) { x, _ in RGBA8(UInt8(x), UInt8(255 - x), UInt8(x / 2), 255) }
        // The scene is linear light and the output is encoded (E-COL-1): an sRGB page, decoded on sampling,
        // reads back as stored; a linear page's texels are linear light and read back encoded.
        #expect(try renderer.render(Self.rampFrame("srgb"), target: target) == stored)
        #expect(try Self.nearExact(try renderer.render(Self.rampFrame("linear"), target: target), try Self.encodedRamp()))
    }

    @Test(.requiresGPU) func `E-TEX-1 control the colour-space flag flipped fails the comparison`() async throws {
        let renderer = try await Self.renderer()
        _ = try await renderer.textures.load("linear", from: try Self.ramp(.linear))
        _ = try await renderer.textures.load("srgb", from: try Self.ramp(.sRGB))
        let target = RenderTarget(width: 256, height: 1)
        let stored = try TextureFixtures.image(width: 256, height: 1) { x, _ in RGBA8(UInt8(x), UInt8(255 - x), UInt8(x / 2), 255) }
        // Each page judged by the other flag's expectation.
        #expect(try !Self.nearExact(try renderer.render(Self.rampFrame("linear"), target: target), stored))
        #expect(try !Self.nearExact(try renderer.render(Self.rampFrame("srgb"), target: target), try Self.encodedRamp()))
    }

    @Test(.requiresGPU) func `E-TEX-1 both pass layouts decode, premultiply and blend a page the same`() async throws {
        let straight = try Self.straightImage()
        let blue = RGBA8(0, 0, 255, 255)
        // Decoded and premultiplied on sampling, then source over an opaque blue, all in linear light (E-COL-1):
        // b = lin(c.b) a + (1 - a), encoded; alpha 1.
        let expected = try TextureFixtures.image(width: 16, height: 16) { x, y in
            let c = straight[x, y] ?? .clear
            let a = Double(c.a) / 255
            func m(_ v: UInt8) -> Double { ColorMathTests.decode(Double(v) / 255) * a }
            func e(_ v: Double) -> UInt8 { UInt8(ColorMathTests.encodedByte(v)) }
            return RGBA8(e(m(c.r)), e(m(c.g)), e(m(c.b) + (1 - a)), 255)
        }
        var images = [PixelImage]()
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions: restrictions)
            #expect(renderer.capabilities.passLayout.passes.count == passCount, "\(restrictions)")
            _ = try await renderer.textures.load("straight", from: Self.source(straight, .straight))
            _ = try await renderer.textures.load("srgb", from: try Self.ramp(.sRGB))
            let frame = FrameDescription(clearColor: .black, quads: [
                Quad(x: 0, y: 0, width: 16, height: 16, color: blue),
                Quad(x: 0, y: 16, width: 256, height: 1, texture: "srgb"),
                Quad(x: 0, y: 0, width: 16, height: 16, texture: "straight", blend: .premultipliedOver),
            ])
            let image = try renderer.render(frame, target: RenderTarget(width: 256, height: 17))
            #expect(renderer.counters.renderPasses == passCount, "\(restrictions)")
            let blended = try TextureFixtures.image(width: 16, height: 16) { x, y in image[x, y] ?? .clear }
            #expect(try Self.nearExact(blended, expected))
            let ramp = try TextureFixtures.image(width: 256, height: 1) { x, _ in image[x, 16] ?? .clear }
            let stored = try TextureFixtures.image(width: 256, height: 1) { x, _ in RGBA8(UInt8(x), UInt8(255 - x), UInt8(x / 2), 255) }
            #expect(ramp == stored)
            images.append(image)
        }
        #expect(images[0] == images[1])
    }

    static func straightImage() throws -> PixelImage {
        try TextureFixtures.image(width: 16, height: 16) { x, y in
            RGBA8(UInt8(x * 16 + 15), UInt8(y * 16 + 3), UInt8((x * y * 7) % 256), UInt8((x * 16 + y * 5) % 256))
        }
    }

    static func premultiplied(_ image: PixelImage) throws -> PixelImage {
        try TextureFixtures.image(width: image.width, height: image.height) { x, y in
            // In linear light: the page is sRGB, so the multiply happens on decoded values (E-COL-1).
            let c = image[x, y] ?? .clear
            func m(_ v: UInt8) -> UInt8 {
                UInt8(ColorMathTests.encodedByte(ColorMathTests.decode(Double(v) / 255) * Double(c.a) / 255))
            }
            return RGBA8(m(c.r), m(c.g), m(c.b), c.a)
        }
    }

    static func source(_ image: PixelImage, _ alpha: TextureAlpha) -> TextureSource {
        .bytes(KTX2File(alpha: alpha, levels: [image]).encode())
    }

    @Test(.requiresGPU) func `E-TEX-1 a straight texture is premultiplied once, a premultiplied one never`() async throws {
        let renderer = try await Self.renderer()
        let straight = try Self.straightImage()
        let expected = try Self.premultiplied(straight)
        _ = try await renderer.textures.load("straight", from: Self.source(straight, .straight))
        _ = try await renderer.textures.load("premultiplied", from: Self.source(expected, .premultiplied))
        let target = RenderTarget(width: 16, height: 16)
        let fromStraight = try renderer.render(FrameDescription(quads: [Quad(x: 0, y: 0, width: 16, height: 16, texture: "straight")]), target: target)
        let fromPremultiplied = try renderer.render(FrameDescription(quads: [Quad(x: 0, y: 0, width: 16, height: 16, texture: "premultiplied")]), target: target)
        #expect(fromPremultiplied == expected)
        #expect(try Self.nearExact(fromStraight, expected))
    }

    @Test(.requiresGPU) func `E-TEX-1 control the premultiplied flag flipped fails the comparison`() async throws {
        let renderer = try await Self.renderer()
        let straight = try Self.straightImage()
        let expected = try Self.premultiplied(straight)
        // Each image carries the other one's flag.
        _ = try await renderer.textures.load("straight", from: Self.source(straight, .premultiplied))
        _ = try await renderer.textures.load("premultiplied", from: Self.source(expected, .straight))
        let target = RenderTarget(width: 16, height: 16)
        let unmultiplied = try renderer.render(FrameDescription(quads: [Quad(x: 0, y: 0, width: 16, height: 16, texture: "straight")]), target: target)
        let twice = try renderer.render(FrameDescription(quads: [Quad(x: 0, y: 0, width: 16, height: 16, texture: "premultiplied")]), target: target)
        #expect(try !Self.nearExact(unmultiplied, expected))
        #expect(try !Self.nearExact(twice, expected))
    }

    @Test(.requiresGPU) func `E-TEX-1 alpha 0 and alpha 255 texels keep their flags' meaning`() async throws {
        let renderer = try await Self.renderer()
        let image = try TextureFixtures.image(width: 2, height: 1) { x, _ in x == 0 ? RGBA8(255, 0, 0, 0) : RGBA8(10, 200, 30, 255) }
        _ = try await renderer.textures.load("s", from: Self.source(image, .straight))
        _ = try await renderer.textures.load("p", from: Self.source(image, .premultiplied))
        let target = RenderTarget(width: 2, height: 1)
        let straight = try renderer.render(FrameDescription(quads: [Quad(x: 0, y: 0, width: 2, height: 1, texture: "s")]), target: target)
        #expect(straight[0, 0] == RGBA8(0, 0, 0, 0) && straight[1, 0] == RGBA8(10, 200, 30, 255))
        let premultiplied = try renderer.render(FrameDescription(quads: [Quad(x: 0, y: 0, width: 2, height: 1, texture: "p")]), target: target)
        #expect(premultiplied == image)
    }

    // MARK: E-TEX-2

    @Test(.requiresGPU) func `E-TEX-2 the resident page has the file's level count`() async throws {
        let renderer = try await Self.renderer()
        for levels in [1, 3, 5] {
            let id = TextureID("l\(levels)")
            let info = try await renderer.textures.load(id, from: .bytes(try TextureFixtures.flatLevels(width: 16, height: 16, levels: levels) { _ in .red }))
            #expect(info.levelCount == levels)
            #expect(Self.page(renderer, id)?.texture.mipmapLevelCount == levels)
        }
    }

    static func levelColor(_ level: Int) -> RGBA8 {
        [RGBA8(255, 0, 0), RGBA8(0, 255, 0), RGBA8(0, 0, 255), RGBA8(255, 255, 0), RGBA8(0, 255, 255)][level]
    }

    @Test(.requiresGPU) func `E-TEX-2 shipped levels are the ones sampled`() async throws {
        let renderer = try await Self.renderer()
        let all = TextureRegion(name: "all", x: 0, y: 0, width: 16, height: 16)
        _ = try await renderer.textures.load("levels", from: .bytes(try TextureFixtures.flatLevels(width: 16, height: 16, regions: [all]) { Self.levelColor($0) }))
        for (size, level) in [(16, 0), (8, 1), (4, 2)] {
            let frame = FrameDescription(quads: [Quad(x: 0, y: 0, width: Float(size), height: Float(size), texture: "levels", region: "all")])
            let image = try renderer.render(frame, target: RenderTarget(width: size, height: size))
            #expect(image == (try Self.filled(size, size, Self.levelColor(level))), "size \(size)")
        }
    }

    @Test(.requiresGPU) func `E-TEX-2 a partial chain is kept partial`() async throws {
        let renderer = try await Self.renderer()
        let all = TextureRegion(name: "all", x: 0, y: 0, width: 16, height: 16)
        let info = try await renderer.textures.load("partial", from: .bytes(try TextureFixtures.flatLevels(width: 16, height: 16, levels: 2, regions: [all]) { Self.levelColor($0) }))
        #expect(info.levelCount == 2 && Self.page(renderer, "partial")?.texture.mipmapLevelCount == 2)
        let frame = FrameDescription(quads: [Quad(x: 0, y: 0, width: 2, height: 2, texture: "partial", region: "all")])
        #expect(try renderer.render(frame, target: RenderTarget(width: 2, height: 2)) == (try Self.filled(2, 2, Self.levelColor(1))))
    }

    // MARK: E-TEX-3

    struct Sweep {
        var worstForeign = 0
        var uncoveredWrong = 0
        var covered = 0
    }

    static let sweepClear = RGBA8(20, 40, 60, 255)

    /// Draws the region at 10 x 10 sub-pixel offsets in one frame and measures red and blue on covered pixels.
    static func sweep(_ renderer: OffscreenRenderer, region: String, zoom: Float, options: RenderOptions = RenderOptions()) throws -> Sweep {
        let size = Float(region == "unaligned" ? 14 : 16) * zoom
        let spacing = Int(size.rounded(.up)) + 3
        let side = spacing * 10 + 2
        var quads = [Quad]()
        var rects = [PixelRect]()
        for oy in 0..<10 {
            for ox in 0..<10 {
                let rect = PixelRect(x: Float(1 + ox * spacing) + Float(ox) / 10, y: Float(1 + oy * spacing) + Float(oy) / 10, width: size, height: size)
                rects.append(rect)
                quads.append(Quad(rect: rect, fill: .region("atlas", region, .linear)))
            }
        }
        let image = try renderer.render(FrameDescription(clearColor: sweepClear, quads: quads), target: RenderTarget(width: side, height: side), options: options)
        // 0 outside every quad, 1 inside one, 2 too close to an edge to say.
        var coverage = [UInt8](repeating: 0, count: side * side)
        let margin: Float = 0.01
        for rect in rects {
            for y in max(0, Int(rect.y) - 1)...min(side - 1, Int(rect.y + rect.height) + 1) {
                for x in max(0, Int(rect.x) - 1)...min(side - 1, Int(rect.x + rect.width) + 1) {
                    let cx = Float(x) + 0.5
                    let cy = Float(y) + 0.5
                    let inside = cx > rect.x + margin && cx < rect.x + rect.width - margin && cy > rect.y + margin && cy < rect.y + rect.height - margin
                    let outside = cx < rect.x - margin || cx > rect.x + rect.width + margin || cy < rect.y - margin || cy > rect.y + rect.height + margin
                    if inside {
                        coverage[y * side + x] = 1
                    } else if !outside {
                        coverage[y * side + x] = 2
                    }
                }
            }
        }
        var result = Sweep()
        image.bytes.withUnsafeBufferPointer { pixels in
            for index in 0..<(side * side) {
                let r = Int(pixels[index * 4])
                let g = Int(pixels[index * 4 + 1])
                let b = Int(pixels[index * 4 + 2])
                let a = Int(pixels[index * 4 + 3])
                switch coverage[index] {
                case 1:
                    result.covered += 1
                    result.worstForeign = max(result.worstForeign, r, b)
                case 0:
                    if r != Int(sweepClear.r) || g != Int(sweepClear.g) || b != Int(sweepClear.b) || a != Int(sweepClear.a) {
                        result.uncoveredWrong += 1
                    }
                default:
                    break
                }
            }
        }
        return result
    }

    static let sweepZooms: [Float] = (0..<193).map { 0.5 + Float($0) * 0.013 }

    @Test(.requiresGPU) func `E-TEX-3 no foreign colour at any zoom and offset`() async throws {
        let renderer = try await Self.renderer()
        _ = try await renderer.textures.load("atlas", from: .bytes(try TextureFixtures.neighbourAtlas()))
        #expect(Self.sweepZooms.count == 193 && Self.sweepZooms.last.map { abs($0 - 2.996) < 1e-4 } == true)
        for zoom in Self.sweepZooms {
            let sweep = try Self.sweep(renderer, region: "green", zoom: zoom)
            #expect(sweep.covered > 0, "zoom \(zoom)")
            #expect(sweep.worstForeign <= 1, "zoom \(zoom): foreign \(sweep.worstForeign)/255")
            #expect(sweep.uncoveredWrong == 0, "zoom \(zoom)")
        }
    }

    @Test(.requiresGPU) func `E-TEX-3 control without the region clamp foreign colour appears`() async throws {
        let renderer = try await Self.renderer()
        _ = try await renderer.textures.load("atlas", from: .bytes(try TextureFixtures.neighbourAtlas()))
        var options = RenderOptions()
        options.controls.regionClamp = false
        var worst = 0
        for zoom in Self.sweepZooms {
            worst = max(worst, try Self.sweep(renderer, region: "green", zoom: zoom, options: options).worstForeign)
            if worst > 1 {
                break
            }
        }
        #expect(worst > 1)
    }

    @Test(.requiresGPU) func `E-TEX-3 whole-page wide-filter mips bleed and the test sees it`() async throws {
        let renderer = try await Self.renderer()
        _ = try await renderer.textures.load("atlas", from: .bytes(try TextureFixtures.neighbourAtlas(filter: .wide)))
        #expect(try Self.sweep(renderer, region: "green", zoom: 0.5).worstForeign > 1)
    }

    @Test(.requiresGPU) func `E-TEX-3 no foreign colour at the deepest levels`() async throws {
        let renderer = try await Self.renderer()
        _ = try await renderer.textures.load("atlas", from: .bytes(try TextureFixtures.neighbourAtlas()))
        for zoom: Float in [0.25, 0.125, 0.0625, 0.03125] {
            let sweep = try Self.sweep(renderer, region: "green", zoom: zoom)
            #expect(sweep.worstForeign <= 1, "zoom \(zoom)")
            #expect(sweep.uncoveredWrong == 0, "zoom \(zoom)")
        }
        #expect(try Self.sweep(renderer, region: "green", zoom: 0.0625).covered > 0)
    }

    @Test(.requiresGPU) func `E-TEX-3 no foreign colour on a page whose sides are not powers of two`() async throws {
        // 48x40: level 4 is 3x2, on whose grid the 16-aligned region does not lie (40 / 16 floors), so the region
        // may use levels 0 to 3 only; deeper zooms read level 3.
        let renderer = try await Self.renderer()
        _ = try await renderer.textures.load("atlas", from: .bytes(try TextureFixtures.neighbourAtlas(width: 48, height: 40)))
        let zooms = Self.sweepZooms.enumerated().filter { $0.offset % 8 == 0 }.map(\.element) + [0.25, 0.125, 0.0625, 0.03125, 0.015625]
        for zoom in zooms {
            let sweep = try Self.sweep(renderer, region: "green", zoom: zoom)
            #expect(sweep.worstForeign <= 1, "zoom \(zoom): foreign \(sweep.worstForeign)/255")
            #expect(sweep.uncoveredWrong == 0, "zoom \(zoom)")
        }
        #expect(try Self.sweep(renderer, region: "green", zoom: 0.0625).covered > 0)
    }

    @Test(.requiresGPU) func `E-TEX-3 nearest at zoom 0.75 keeps the outer texel ring`() async throws {
        // A 16-texel cell with a red one-texel border and a green inside, on a mipped page; drawn at 12 px (lod 0.415,
        // so nearest reads level 0). Its first and last pixel rows and columns fall in the border texels.
        let renderer = try await Self.renderer()
        let page = try TextureFixtures.image(width: 64, height: 64) { x, y in
            guard (16..<32).contains(x), (16..<32).contains(y) else { return .blue }
            return x == 16 || x == 31 || y == 16 || y == 31 ? .red : .green
        }
        let cell = try TextureFixtures.image(width: 16, height: 16) { x, y in x == 0 || x == 15 || y == 0 || y == 15 ? .red : .green }
        _ = try await renderer.textures.load("atlas", from: .bytes(KTX2File(
            levels: try MipChain.build(page, levels: 7), regions: [TextureRegion(name: "cell", x: 16, y: 16, width: 16, height: 16)]).encode()))
        _ = try await renderer.textures.load("whole", from: .bytes(KTX2File(levels: try MipChain.build(cell, levels: 5)).encode()))
        for quad in [Quad(x: 0, y: 0, width: 12, height: 12, texture: "atlas", region: "cell", sampling: .nearest),
                     Quad(x: 0, y: 0, width: 12, height: 12, texture: "whole")] {
            let image = try renderer.render(FrameDescription(quads: [quad]), target: RenderTarget(width: 12, height: 12))
            for y in 0..<12 {
                for x in 0..<12 {
                    let border = x == 0 || x == 11 || y == 0 || y == 11
                    #expect(image[x, y] == (border ? .red : .green), "\(quad.fill) pixel \(x),\(y)")
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-TEX-3 an unaligned region at zoom one quarter stays clean`() async throws {
        let renderer = try await Self.renderer()
        _ = try await renderer.textures.load("atlas", from: .bytes(try TextureFixtures.neighbourAtlas()))
        for zoom: Float in [0.25, 0.5, 1, 2.5] {
            let sweep = try Self.sweep(renderer, region: "unaligned", zoom: zoom)
            #expect(sweep.covered > 0 && sweep.worstForeign <= 1, "zoom \(zoom)")
        }
    }

    @Test(.requiresGPU) func `E-TEX-3 corner, edge and one-texel regions`() async throws {
        let renderer = try await Self.renderer()
        let colors = [RGBA8.red, .blue, .green, .white]
        let checker = try TextureFixtures.image(width: 4, height: 4) { x, y in colors[(x + y * 3) % 4] }
        let corners = [(0, 0), (3, 0), (0, 3), (3, 3), (1, 2)]
        let regions = corners.map { TextureRegion(name: "\($0.0),\($0.1)", x: $0.0, y: $0.1, width: 1, height: 1) }
            + [TextureRegion(name: "pair", x: 1, y: 1, width: 2, height: 1)]
        _ = try await renderer.textures.load("atlas", from: .bytes(KTX2File(levels: [checker], regions: regions).encode()))
        for (x, y) in corners {
            let frame = FrameDescription(quads: [Quad(x: 0, y: 0, width: 16, height: 16, texture: "atlas", region: "\(x),\(y)")])
            let expected = try Self.filled(16, 16, checker[x, y] ?? .clear)
            #expect(try renderer.render(frame, target: RenderTarget(width: 16, height: 16)) == expected, "\(x),\(y)")
        }
        // Two neighbours with no gutter: only their own two colours, never the texels around them.
        let pair = try renderer.render(FrameDescription(quads: [Quad(x: 0, y: 0, width: 32, height: 16, texture: "atlas", region: "pair")]), target: RenderTarget(width: 32, height: 16))
        let left = checker[1, 1] ?? .clear
        let right = checker[2, 1] ?? .clear
        for y in 0..<16 {
            for x in 0..<32 {
                let c = pair[x, y] ?? .clear
                for (value, a, b) in [(c.r, left.r, right.r), (c.g, left.g, right.g), (c.b, left.b, right.b)] {
                    #expect(value >= min(a, b) && value <= max(a, b), "pixel \(x),\(y)")
                }
            }
        }
        #expect(pair[0, 0] == left && pair[31, 15] == right)
    }

    // MARK: E-TEX-4

    static func sheetFrame(_ id: TextureID, zoom: Float, sampling: Sampling) -> FrameDescription {
        let size = 64 * zoom
        let spacing = Float(Int(size.rounded(.up)) + 4)
        let quads = (0..<8).map { index in
            Quad(rect: PixelRect(x: 2 + Float(index % 4) * spacing, y: 2 + Float(index / 4) * spacing, width: size, height: size), fill: .region(id, "cell\(index)", sampling))
        }
        return FrameDescription(clearColor: .clear, quads: quads)
    }

    static func sheetTarget(zoom: Float) -> RenderTarget {
        let spacing = Int((64 * zoom).rounded(.up)) + 4
        return RenderTarget(width: 4 + 4 * spacing, height: 4 + 2 * spacing)
    }

    @Test(.requiresGPU) func `E-TEX-4 a trimmed sheet equals the full canvas`() async throws {
        let renderer = try await Self.renderer()
        let sheet = try TextureFixtures.sheet()
        _ = try await renderer.textures.load("full", from: .bytes(sheet.full))
        _ = try await renderer.textures.load("trimmed", from: .bytes(sheet.trimmed))
        for zoom: Float in [1, 2, 3] {
            let target = Self.sheetTarget(zoom: zoom)
            let full = try renderer.render(Self.sheetFrame("full", zoom: zoom, sampling: .nearest), target: target)
            let trimmed = try renderer.render(Self.sheetFrame("trimmed", zoom: zoom, sampling: .nearest), target: target)
            #expect(full == trimmed, "nearest at \(zoom)")
            #expect(full.bytes.contains { $0 != 0 })
        }
        for zoom: Float in [3, 2, 1.5, 1, 0.75, 0.5, 0.25, 0.125] {
            let target = Self.sheetTarget(zoom: zoom)
            let full = try renderer.render(Self.sheetFrame("full", zoom: zoom, sampling: .linear), target: target)
            let trimmed = try renderer.render(Self.sheetFrame("trimmed", zoom: zoom, sampling: .linear), target: target)
            #expect(try Self.nearExact(trimmed, full), "linear at \(zoom)")
        }
    }

    @Test(.requiresGPU) func `E-TEX-4 control ignoring the trim offset fails`() async throws {
        let renderer = try await Self.renderer()
        let sheet = try TextureFixtures.sheet()
        _ = try await renderer.textures.load("full", from: .bytes(sheet.full))
        _ = try await renderer.textures.load("zeroed", from: .bytes(sheet.offsetsZeroed))
        let target = Self.sheetTarget(zoom: 1)
        let full = try renderer.render(Self.sheetFrame("full", zoom: 1, sampling: .nearest), target: target)
        let zeroed = try renderer.render(Self.sheetFrame("zeroed", zoom: 1, sampling: .nearest), target: target)
        #expect(try !Self.nearExact(zeroed, full))
    }

    @Test(.requiresGPU) func `E-TEX-4 the trimmed sheet is smaller`() async throws {
        let renderer = try await Self.renderer()
        let sheet = try TextureFixtures.sheet()
        let full = try await renderer.textures.load("full", from: .bytes(sheet.full))
        let trimmed = try await renderer.textures.load("trimmed", from: .bytes(sheet.trimmed))
        #expect(trimmed.bytes < full.bytes)
        #expect(renderer.textures.usage.bytes == full.bytes + trimmed.bytes)
    }

    // MARK: E-TEX-5

    @Test(.requiresGPU) func `E-TEX-5 the same on the GPU`() async throws {
        let gate = Gate()
        let renderer = try await Self.renderer(controls: .init(beforeCommit: { await gate.pass() }))
        let load = Task { [textures = renderer.textures] in try await textures.load("late", from: try Self.flat(.red)) }
        await gate.arrived(1)
        let frame = FrameDescription(clearColor: .blue, quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: "late")])
        let target = RenderTarget(width: 4, height: 4)
        #expect(try renderer.render(frame, target: target) == (try Self.filled(4, 4, .blue)))
        gate.open()
        _ = try await load.value
        #expect(try renderer.render(frame, target: target) == (try Self.filled(4, 4, .red)))
    }

    // MARK: E-TEX-6

    static let readbackSizes = [(64, 64), (5, 7), (1, 1), (257, 3)]

    @Test(.requiresGPU) func `E-TEX-6 every level of an RGBA8 page reads back as the file`() async throws {
        let renderer = try await Self.renderer()
        var random = SplitMix64(seed: 0xE7E6)
        for (width, height) in Self.readbackSizes {
            let count = TextureContainer.maximumLevelCount(width: width, height: height)
            var levels = [[UInt8]]()
            for level in 0..<count {
                let size = TextureContainer.levelSize(width: width, height: height, level: level)
                levels.append((0..<(size.width * size.height * 4)).map { _ in UInt8.random(in: 0...255, using: &random) })
            }
            let id = TextureID("\(width)x\(height)")
            _ = try await renderer.textures.load(id, from: .bytes(KTX2File(encoding: .rgba8, colorSpace: .linear, alpha: .premultiplied, width: width, height: height, levels: levels).encode()))
            let page = try #require(Self.page(renderer, id))
            for level in 0..<count {
                #expect(try renderer.pages.readBack(page, level: level, encoding: .rgba8) == levels[level], "\(id) level \(level)")
            }
        }
    }

    @Test(.requiresGPU) func `E-TEX-6 every level of an ASTC page reads back as the file`() async throws {
        let renderer = try await Self.renderer()
        #expect(renderer.pages.supportsASTC)
        for (width, height) in Self.readbackSizes {
            let count = TextureContainer.maximumLevelCount(width: width, height: height)
            var levels = [[UInt8]]()
            for level in 0..<count {
                let size = TextureContainer.levelSize(width: width, height: height, level: level)
                levels.append(ASTCBlock.level(width: size.width, height: size.height) { bx, by in RGBA8(UInt8(bx * 13 % 256), UInt8(by * 29 % 256), UInt8(level * 40 % 256), 255) })
            }
            let id = TextureID("astc \(width)x\(height)")
            _ = try await renderer.textures.load(id, from: .bytes(KTX2File(encoding: .astc4x4, colorSpace: .linear, alpha: .premultiplied, width: width, height: height, levels: levels).encode()))
            let page = try #require(Self.page(renderer, id))
            #expect(page.texture.pixelFormat == .astc_4x4_ldr)
            for level in 0..<count {
                #expect(try renderer.pages.readBack(page, level: level, encoding: .astc4x4) == levels[level], "\(id) level \(level)")
            }
        }
        // A constant ASTC page samples as its colour, decoded by the GPU. The page is linear, so the colour is
        // linear light and reads back encoded (E-COL-1).
        let constant = KTX2File(encoding: .astc4x4, colorSpace: .linear, alpha: .premultiplied, width: 8, height: 8, levels: [ASTCBlock.level(width: 8, height: 8) { _, _ in RGBA8(10, 120, 250, 255) }])
        _ = try await renderer.textures.load("constant", from: .bytes(constant.encode()))
        let image = try renderer.render(FrameDescription(quads: [Quad(x: 0, y: 0, width: 8, height: 8, texture: "constant")]), target: RenderTarget(width: 8, height: 8))
        func encoded(_ value: Double) -> UInt8 { UInt8(ColorMathTests.encodedByte(value / 255)) }
        #expect(image == (try Self.filled(8, 8, RGBA8(encoded(10), encoded(120), encoded(250), 255))))
    }

    @Test(.requiresGPU) func `E-TEX-6 pages are private and reached only through a staging blit`() async throws {
        let renderer = try await Self.renderer()
        let before = renderer.pages.stagedBytes
        let file = try TextureFixtures.flatLevels(width: 64, height: 64) { _ in .red }
        _ = try await renderer.textures.load("a", from: .bytes(file))
        let container = try TextureContainer(data: file)
        #expect(renderer.pages.stagedBytes - before == container.levels.reduce(0) { $0 + $1.count })
        let page = try #require(Self.page(renderer, "a"))
        #expect(page.texture.storageMode == .private)
        #expect(page.texture.usage == .shaderRead)
    }

    @Test(.requiresGPU) func `E-TEX-6 control a wrong bytes-per-row fails the readback`() async throws {
        let renderer = try await Self.renderer(controls: .init(wrongRowStride: true))
        let image = try TextureFixtures.image(width: 5, height: 7) { x, y in RGBA8(UInt8(x * 40), UInt8(y * 30), 9, 255) }
        let file = KTX2File(levels: try MipChain.build(image, levels: 3))
        _ = try await renderer.textures.load("a", from: .bytes(file.encode()))
        let page = try #require(Self.page(renderer, "a"))
        #expect(try renderer.pages.readBack(page, level: 0, encoding: .rgba8) != image.bytes)
    }

    @Test(.requiresGPU) func `E-TEX-6 a refused staging buffer is a typed error`() async throws {
        let renderer = try await Self.renderer(controls: .init(refuseStaging: true))
        await #expect(throws: EngineError.gpuFailure("staging buffer: the device returned nothing")) {
            try await renderer.textures.load("a", from: try Self.flat(.red))
        }
        // The id stays known and non-resident, its page is released and nothing stays accounted.
        #expect(renderer.textures.info("a") == nil && renderer.textures.registry.entries["a"] != nil)
        #expect(renderer.pages.census.live == 0 && renderer.textures.usage.bytes == 0 && renderer.pages.stagedBytes == 0)
        let image = try renderer.render(FrameDescription(quads: [Quad(x: 0, y: 0, width: 2, height: 2, texture: "a")]), target: RenderTarget(width: 2, height: 2), options: RenderOptions(nonResident: .placeholder(.blue)))
        #expect(image == (try Self.filled(2, 2, .blue)))
    }

    // MARK: E-TEX-8

    @Test(.requiresGPU) func `E-TEX-8 a set preloads on the GPU`() async throws {
        let renderer = try await Self.renderer()
        let colors: [RGBA8] = [.red, .green, .blue, .white, .magenta]
        let members = try colors.enumerated().map { TextureSet.Member(TextureID("p\($0.offset)"), try Self.flat($0.element)) }
        let progress = TextureLibraryTests.Recorder()
        let result = await renderer.textures.preload(TextureSet(name: "set", members: members)) { progress.record($0) }
        #expect(result.failures.isEmpty && Set(result.resident) == Set(members.map(\.id)))
        #expect(progress.all == [0, 0.2, 0.4, 0.6, 0.8, 1])
        // After completion no upload happens for the set: ten frames naming every member stage nothing more.
        let staged = renderer.pages.stagedBytes
        let frame = FrameDescription(quads: colors.indices.map { Quad(x: Float($0 * 2), y: 0, width: 2, height: 2, texture: TextureID("p\($0)")) })
        let expected = try TextureFixtures.image(width: 10, height: 2) { x, _ in colors[x / 2] }
        for _ in 0..<10 {
            #expect(try renderer.render(frame, target: RenderTarget(width: 10, height: 2)) == expected)
        }
        #expect(renderer.pages.stagedBytes == staged)
    }

    // MARK: E-TEX-7, E-TEX-9

    @Test(.requiresGPU) func `E-TEX-7 every texture the engine created passes the audit`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let layout = renderer.capabilities.passLayout
            for scene in try HarnessScene.catalogue() {
                try scene.load(into: renderer)
                _ = try scene.render(at: .zero, with: renderer)
            }
            let sheet = try TextureFixtures.sheet()
            for (index, data) in [try TextureFixtures.neighbourAtlas(), sheet.full, sheet.trimmed].enumerated() {
                _ = try await renderer.textures.load(TextureID("f\(index)"), from: .bytes(data))
            }
            let created = renderer.pages.door.created
            #expect(created.count >= 5)
            #expect(created.contains { $0.spec.purpose == .renderTarget } && created.contains { $0.spec.purpose == .page })
            #expect(created.contains { $0.spec.purpose == .scene })
            for entry in created {
                #expect(entry.mipmapLevelCount == entry.spec.levelCount)
                switch entry.spec.purpose {
                case .page:
                    #expect(entry.usage == MTLTextureUsage.shaderRead.rawValue)
                    #expect(entry.storageMode == MTLStorageMode.private.rawValue)
                case .renderTarget:
                    #expect(entry.usage == MTLTextureUsage.renderTarget.rawValue)
                    #expect(entry.storageMode == MTLStorageMode.private.rawValue)
                    #expect(entry.mipmapLevelCount == 1)
                case .scene:
                    // Memoryless only where nothing samples it; the two-pass final stage samples it (D18).
                    let usage: MTLTextureUsage = layout == .singlePass ? .renderTarget : [.renderTarget, .shaderRead]
                    let storage: MTLStorageMode = layout == .singlePass ? .memoryless : .private
                    #expect(entry.usage == usage.rawValue && entry.storageMode == storage.rawValue)
                    #expect(entry.mipmapLevelCount == 1)
                case .depth:
                    // Never sampled and never stored, on both layouts (HE-147).
                    #expect(entry.usage == MTLTextureUsage.renderTarget.rawValue)
                    #expect(entry.storageMode == MTLStorageMode.memoryless.rawValue && entry.mipmapLevelCount == 1)
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-TEX-7 the door logs what it made, newest kept, nothing for a refusal`() throws {
        let device = try #require(HarnessGPU.current.device)
        let door = TextureDoor(device: device, logCapacity: 2)
        for width in 1...3 {
            _ = try door.make(TexturePolicy.target(RenderTarget(width: width, height: 1)), label: "target")
        }
        #expect(door.created.map(\.width) == [2, 3])
        let refused = TextureSpec(purpose: .page, format: .rgba8, width: 8193, height: 1, levelCount: 1, usage: .shaderRead, storage: .private)
        #expect(throws: EngineError.texturePageTooLarge(width: 8193, height: 1)) { try door.make(refused, label: "page") }
        #expect(door.created.map(\.width) == [2, 3])
        let single = TextureDoor(device: device, logCapacity: 0)
        _ = try single.make(TexturePolicy.target(RenderTarget(width: 4, height: 1)), label: "target")
        _ = try single.make(TexturePolicy.target(RenderTarget(width: 5, height: 1)), label: "target")
        #expect(single.created.map(\.width) == [5])
        // A ring: before it fills, oldest first; after it wraps more than once, still the newest, oldest first.
        let ring = TextureDoor(device: device, logCapacity: 3)
        var seen = [[Int]]()
        for width in 1...8 {
            _ = try ring.make(TexturePolicy.target(RenderTarget(width: width, height: 1)), label: "target")
            seen.append(ring.created.map(\.width))
        }
        #expect(seen == [[1], [1, 2], [1, 2, 3], [2, 3, 4], [3, 4, 5], [4, 5, 6], [5, 6, 7], [6, 7, 8]])
        #expect(TextureDoor.logCapacity == 4096)
    }

    @Test(.requiresGPU) func `E-TEX-9 every created page is at most 8192 on a side`() async throws {
        let renderer = try await Self.renderer()
        for scene in try HarnessScene.catalogue() {
            try scene.load(into: renderer)
        }
        _ = try await renderer.textures.load("wide", from: try Self.flat(.red, 8192, 1))
        let pages = renderer.pages.door.created.filter { $0.spec.purpose == .page }
        #expect(!pages.isEmpty)
        #expect(pages.allSatisfy { $0.width <= 8192 && $0.height <= 8192 })
    }

    @Test(.requiresGPU) func `E-TEX-9 exactly 8192 loads`() async throws {
        let renderer = try await Self.renderer()
        _ = try await renderer.textures.load("wide", from: try Self.flat(.red, 8192, 1))
        _ = try await renderer.textures.load("tall", from: try Self.flat(.green, 1, 8192))
        #expect(Self.page(renderer, "wide")?.texture.width == 8192)
        #expect(Self.page(renderer, "tall")?.texture.height == 8192)
        let image = try renderer.render(FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: "tall")]), target: RenderTarget(width: 4, height: 4))
        #expect(image == (try Self.filled(4, 4, .green)))
        #expect(throws: EngineError.texturePageTooLarge(width: 8193, height: 1)) {
            try renderer.setTexture("too wide", image: Self.filled(8193, 1, .red))
        }
    }

    // MARK: E-MEM-1

    @Test(.requiresGPU) func `E-MEM-1 the total is the sum of allocated sizes on the GPU`() async throws {
        let renderer = try await Self.renderer()
        _ = try await renderer.textures.load("rgba", from: try Self.flat(.red, 64, 64))
        _ = try await renderer.textures.load("mips", from: .bytes(try TextureFixtures.flatLevels(width: 64, height: 64) { _ in .red }))
        let astc = KTX2File(encoding: .astc4x4, colorSpace: .sRGB, alpha: .premultiplied, width: 64, height: 64, levels: [ASTCBlock.level(width: 64, height: 64) { _, _ in .red }])
        _ = try await renderer.textures.load("astc", from: .bytes(astc.encode()))
        let ids: [TextureID] = ["rgba", "mips", "astc"]
        let sizes = ids.compactMap { Self.page(renderer, $0)?.texture.allocatedSize }
        #expect(sizes.count == 3 && sizes.allSatisfy { $0 > 0 })
        #expect(renderer.textures.usage.bytes == sizes.reduce(0, +))
        #expect(ids.map { renderer.textures.info($0)?.bytes } == sizes)
        let targets = renderer.pages.door.created.filter { $0.spec.purpose == .renderTarget }
        #expect(targets.isEmpty)
        _ = try renderer.render(FrameDescription(), target: RenderTarget(width: 64, height: 64))
        #expect(renderer.pages.door.created.filter { $0.spec.purpose == .renderTarget }.map(\.mipmapLevelCount) == [1])
    }

    // MARK: E-TEX-10

    static func frameOf(_ id: TextureID) -> FrameDescription {
        FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: id)])
    }

    @Test(.requiresGPU) func `E-TEX-10 a replace during a frame in flight`() async throws {
        let renderer = try await Self.renderer()
        let target = RenderTarget(width: 4, height: 4)
        _ = try await renderer.textures.load("a", from: try Self.flat(.red))
        let inFlight = try renderer.begin(Self.frameOf("a"), target: target)
        _ = try await renderer.textures.replace("a", with: try Self.flat(.blue))
        #expect(try renderer.finish(inFlight) == (try Self.filled(4, 4, .red)))
        #expect(try renderer.render(Self.frameOf("a"), target: target) == (try Self.filled(4, 4, .blue)))
    }

    @Test(.requiresGPU) func `E-TEX-10 control a frame that reads the live table sees the replace`() async throws {
        let renderer = try await Self.renderer()
        let target = RenderTarget(width: 4, height: 4)
        _ = try await renderer.textures.load("a", from: try Self.flat(.red))
        let inFlight = try renderer.begin(Self.frameOf("a"), target: target, pinned: false)
        _ = try await renderer.textures.replace("a", with: try Self.flat(.blue))
        #expect(try renderer.finish(inFlight) != (try Self.filled(4, 4, .red)))
    }

    @Test(.requiresGPU) func `E-TEX-10 the old page outlives the frame and no longer`() async throws {
        let renderer = try await Self.renderer()
        let target = RenderTarget(width: 4, height: 4)
        _ = try await renderer.textures.load("a", from: try Self.flat(.red))
        weak let old = Self.page(renderer, "a")
        var inFlight: OffscreenRenderer.InFlight? = autoreleasepool { try? renderer.begin(Self.frameOf("a"), target: target) }
        _ = try await renderer.textures.replace("a", with: try Self.flat(.blue))
        #expect(old != nil)
        #expect(renderer.pages.census.live == 2)
        autoreleasepool {
            if let frame = inFlight {
                _ = try? renderer.finish(frame)
            }
            inFlight = nil
        }
        #expect(old == nil)
        #expect(renderer.pages.census.live == 1)
    }

    // MARK: E-TEX-11

    @Test(.requiresGPU) func `E-TEX-11 a malformed replacement keeps the old resource`() async throws {
        let renderer = try await Self.renderer()
        let target = RenderTarget(width: 4, height: 4)
        _ = try await renderer.textures.load("a", from: try Self.flat(.green))
        let before = try renderer.render(Self.frameOf("a"), target: target)
        let usage = renderer.textures.usage
        await #expect(throws: EngineError.malformedContainer(.badIdentifier)) {
            _ = try await renderer.textures.replace("a", with: .bytes(Data([UInt8](repeating: 1, count: 100))))
        }
        #expect(try renderer.render(Self.frameOf("a"), target: target) == before)
        #expect(renderer.textures.usage == usage)
    }

    @Test(.requiresGPU) func `E-TEX-11 100 replaces leave one live page`() async throws {
        let renderer = try await Self.renderer()
        _ = try await renderer.textures.load("a", from: try Self.flat(.red, 32, 32))
        for cycle in 0..<100 {
            _ = try await renderer.textures.replace("a", with: try Self.flat(RGBA8(UInt8(cycle), 0, 0), 32, 32))
            try autoreleasepool {
                _ = try renderer.render(Self.frameOf("a"), target: RenderTarget(width: 4, height: 4))
            }
        }
        #expect(renderer.pages.census.live == 1)
        #expect(renderer.textures.usage.bytes == Self.page(renderer, "a")?.allocatedSize)
    }
}
