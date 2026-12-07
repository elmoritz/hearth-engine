import Foundation
import HearthHarness
import Metal
import Testing

@testable import HearthEngine

/// The colour pipeline on a real device (D1, provisional: linear light). Every expectation is computed here.
@Suite struct ColorPipelineGPUTests {
    static let formats: [PixelFormat] = [.rgba8Unorm, .bgra8Unorm]

    /// The product's options, or the negative control's: the scene written without the output encode.
    static func options(encode: Bool) -> RenderOptions {
        var options = RenderOptions()
        options.controls.outputEncode = encode
        return options
    }

    static func flat(_ color: RGBA8, alpha: TextureAlpha, colorSpace: TextureColorSpace = .sRGB) throws -> TextureSource {
        .bytes(try TextureFixtures.flatLevels(width: 4, height: 4, levels: 1, colorSpace: colorSpace, alpha: alpha) { _ in color })
    }

    /// Whether every pixel is the grey `value` within 1/255, opaque.
    static func reads(_ image: PixelImage, _ value: Int) -> Bool {
        for y in 0..<image.height {
            for x in 0..<image.width {
                guard let pixel = image[x, y] else { return false }
                let channels = [pixel.r, pixel.g, pixel.b]
                guard channels.allSatisfy({ abs(Int($0) - value) <= 1 }), pixel.a == 255 else { return false }
            }
        }
        return true
    }

    static let whole = PixelRect(x: 0, y: 0, width: 4, height: 4)

    /// A fill over black: black as the clear colour, and black as an opaque quad over another clear colour.
    static func overBlack(_ fill: Quad.Fill) -> [FrameDescription] {
        [
            FrameDescription(clearColor: .black, quads: [Quad(rect: whole, fill: fill, blend: .premultipliedOver)]),
            FrameDescription(clearColor: .magenta, quads: [
                Quad(rect: whole, fill: .color(.black)), Quad(rect: whole, fill: fill, blend: .premultipliedOver),
            ]),
        ]
    }

    static func loadHalfWhites(_ renderer: OffscreenRenderer) async throws {
        _ = try await renderer.textures.load("straight", from: try flat(RGBA8(255, 255, 255, 128), alpha: .straight))
        _ = try await renderer.textures.load("premultiplied", from: try flat(RGBA8(188, 188, 188, 128), alpha: .premultiplied))
        _ = try await renderer.textures.load("display", from: try flat(RGBA8(128, 128, 128, 128), alpha: .premultiplied))
    }

    // MARK: E-COL-1

    @Test(.requiresGPU) func `E-COL-1 50% white over black reads 188`() async throws {
        let solid = RGBA8(255, 255, 255, 128).premultiplied()
        #expect(solid == RGBA8(188, 188, 188, 128))
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            try await Self.loadHalfWhites(renderer)
            for fill in [Quad.Fill.texture("straight"), .texture("premultiplied"), .color(solid)] {
                for frame in Self.overBlack(fill) {
                    for format in Self.formats {
                        let image = try renderer.render(frame, target: RenderTarget(width: 4, height: 4, format: format))
                        #expect(Self.reads(image, 188), "\(fill) \(format) \(restrictions)")
                    }
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-COL-1 control without the output encode the same frame reads 128`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            try await Self.loadHalfWhites(renderer)
            for frame in Self.overBlack(.texture("straight")) {
                let image = try renderer.render(frame, target: RenderTarget(width: 4, height: 4), options: Self.options(encode: false))
                // The display-space number of D1-B, and not the linear one.
                #expect(Self.reads(image, 128))
                #expect(!Self.reads(image, 188))
                // The same frame with the encode is the happy case: the control differs in that alone.
                #expect(Self.reads(try renderer.render(frame, target: RenderTarget(width: 4, height: 4), options: Self.options(encode: true)), 188))
            }
        }
    }

    @Test(.requiresGPU) func `E-COL-1 control white premultiplied in display values reads 128`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        try await Self.loadHalfWhites(renderer)
        for frame in Self.overBlack(.texture("display")) {
            let image = try renderer.render(frame, target: RenderTarget(width: 4, height: 4))
            #expect(Self.reads(image, 128))
            #expect(!Self.reads(image, 188))
        }
    }

    @Test(.requiresGPU) func `E-COL-1 alpha 0 and 255 read 0 and 255 and two half layers read encode(0.75)`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let target = RenderTarget(width: 4, height: 4)
        _ = try await renderer.textures.load("none", from: try Self.flat(RGBA8(255, 255, 255, 0), alpha: .straight))
        _ = try await renderer.textures.load("full", from: try Self.flat(RGBA8(255, 255, 255, 255), alpha: .straight))
        try await Self.loadHalfWhites(renderer)
        for frame in Self.overBlack(.texture("none")) {
            #expect(try renderer.render(frame, target: target) == PixelImage(width: 4, height: 4, filledWith: .black))
        }
        for frame in Self.overBlack(.texture("full")) {
            #expect(try renderer.render(frame, target: target) == PixelImage(width: 4, height: 4, filledWith: .white))
        }
        // Two half layers: a + a (1 - a) in linear light.
        let half = 128.0 / 255
        let twice = ColorMathTests.encodedByte(half + half * (1 - half))
        #expect(twice == 225)
        let layered = FrameDescription(clearColor: .black, quads: [
            Quad(rect: Self.whole, fill: .texture("straight"), blend: .premultipliedOver),
            Quad(rect: Self.whole, fill: .texture("premultiplied"), blend: .premultipliedOver),
        ])
        #expect(Self.reads(try renderer.render(layered, target: target), twice))
        // Half black over white: what is left of the white, encoded.
        let rest = ColorMathTests.encodedByte(1 - half)
        #expect(rest == 187)
        let dimmed = FrameDescription(clearColor: .white, quads: [
            Quad(rect: Self.whole, fill: .color(RGBA8(0, 0, 0, 128)), blend: .premultipliedOver),
        ])
        #expect(Self.reads(try renderer.render(dimmed, target: target), rest))
    }

    @Test(.requiresGPU) func `E-COL-1 the overlay scene blends each of its parts in linear light`() async throws {
        let scene = try HarnessScene.overlay()
        let grey = RGBA8(128, 128, 128)
        let g = ColorMathTests.decode(128.0 / 255)
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            try scene.load(into: renderer)
            let image = try scene.render(at: EngineTime(seconds: 2), with: renderer)
            #expect(image.width == 256 && image.height == 96)
            // The chart is opaque and reads back as itself; the ground is the clear colour.
            let chart = try SyntheticCorpus.swatchChart()
            let drawn = try TextureFixtures.image(width: 64, height: 68) { x, y in image[x, y] ?? .clear }
            #expect(drawn == chart)
            #expect(image[255, 0] == grey && image[70, 70] == grey)
            // The ramp: white at coverage x / 255 over grey.
            for x in [0, 1, 64, 200, 255] {
                let a = Double(x) / 255
                let expected = ColorMathTests.encodedByte(a + g * (1 - a))
                let pixel = try #require(image[x, 80])
                #expect(abs(Int(pixel.r) - expected) <= 1 && pixel.g == pixel.r && pixel.b == pixel.r, "ramp \(x)")
            }
            // The sprite texel for pixel: red inside its margin of three, the ground outside.
            #expect(image[125, 13] == .red && image[121, 9] == grey && image[134, 22] == grey)
            // The magnified one at half a pixel: red in the middle, nothing darker than the ground around it.
            #expect(image[94, 22] == .red)
            // The bar at half a period: half-covering white over the ground, 16 wide from x 120.
            let half = 128.0 / 255
            let bar = ColorMathTests.encodedByte(half + g * (1 - half))
            #expect(bar == 205)
            for (x, y) in [(120, 41), (135, 60)] {
                #expect(abs(Int(try #require(image[x, y]).r) - bar) <= 1)
            }
            #expect(image[119, 60] == grey && image[136, 60] == grey)
            // The light is added: alpha 0, so the ground shows through undimmed.
            let lit = try #require(image[170, 20])
            #expect(abs(Int(lit.r) - ColorMathTests.encodedByte(g + ColorMathTests.decode(96.0 / 255))) <= 1)
            #expect(abs(Int(lit.g) - ColorMathTests.encodedByte(g + ColorMathTests.decode(80.0 / 255))) <= 1)
            #expect(lit.b == 128 && lit.a == 255)
        }
        // The bar moves with the injected time and with nothing else.
        let start = scene.frame(.zero).quads[4].rect.x
        #expect(start == -8 && scene.frame(EngineTime(seconds: 1)).quads[4].rect.x == 56)
        #expect(scene.frame(EngineTime(seconds: 2)) == scene.frame(EngineTime(seconds: 6)))
    }

    // MARK: E-COL-2

    static func chartPage(_ chart: PixelImage, _ colorSpace: TextureColorSpace) -> TextureSource {
        let all = TextureRegion(name: "all", x: 0, y: 0, width: chart.width, height: chart.height)
        return .bytes(KTX2File(colorSpace: colorSpace, levels: [chart], regions: [all]).encode())
    }

    /// The chart drawn as one solid quad per swatch.
    static func solidChart(cell: Int, blend: Quad.Blend) -> [Quad] {
        SyntheticCorpus.swatches.enumerated().map { index, color in
            Quad(
                x: Float(index % SyntheticCorpus.swatchColumns * cell), y: Float(index / SyntheticCorpus.swatchColumns * cell),
                width: Float(cell), height: Float(cell), color: color, blend: blend)
        }
    }

    /// Every way the chart goes through the pipeline at one texel per pixel.
    static func chartFrames(_ chart: PixelImage, texture: TextureID) -> [(String, FrameDescription)] {
        let rect = PixelRect(x: 0, y: 0, width: Float(chart.width), height: Float(chart.height))
        var frames = [(String, FrameDescription)]()
        for blend in Quad.Blend.allCases {
            for sampling in Sampling.allCases {
                frames.append(("\(sampling) \(blend)", FrameDescription(clearColor: .black, quads: [
                    Quad(rect: rect, fill: .region(texture, "all", sampling), blend: blend),
                ])))
            }
            frames.append(("solid \(blend)", FrameDescription(clearColor: .black, quads: solidChart(cell: 4, blend: blend))))
        }
        return frames
    }

    @Test(.requiresGPU) func `E-COL-2 the swatch chart through the full pipeline is within deltaE2000 1 of the source`() async throws {
        let chart = try SyntheticCorpus.swatchChart()
        #expect(chart.width == 64 && chart.height == 68)
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            _ = try await renderer.textures.load("chart", from: Self.chartPage(chart, .sRGB))
            for (name, frame) in Self.chartFrames(chart, texture: "chart") {
                for format in Self.formats {
                    let image = try renderer.render(frame, target: RenderTarget(width: chart.width, height: chart.height, format: format))
                    let result = try DeltaE2000.compare(image, chart)
                    #expect(result.maximum < 1, "\(name) \(format) \(restrictions): \(result.maximum) at \(result.worstX),\(result.worstY)")
                }
            }
            // Twice the size, nearest: the chart with cells twice as large.
            try renderer.setTexture("image", image: chart)
            let doubled = FrameDescription(quads: [Quad(x: 0, y: 0, width: 128, height: 136, texture: "image")])
            let image = try renderer.render(doubled, target: RenderTarget(width: 128, height: 136))
            #expect(try DeltaE2000.compare(image, try SyntheticCorpus.swatchChart(cell: 8)).maximum < 1)
        }
    }

    @Test(.requiresGPU) func `E-COL-2 control the chart flagged linear fails`() async throws {
        let chart = try SyntheticCorpus.swatchChart()
        let renderer = try await HarnessGPU.makeRenderer()
        _ = try await renderer.textures.load("chart", from: Self.chartPage(chart, .linear))
        for (name, frame) in Self.chartFrames(chart, texture: "chart") where !name.hasPrefix("solid") {
            let image = try renderer.render(frame, target: RenderTarget(width: chart.width, height: chart.height))
            #expect(try DeltaE2000.compare(image, chart).maximum >= 1, "\(name)")
        }
    }

    @Test(.requiresGPU) func `E-COL-2 control without the output encode fails`() async throws {
        let chart = try SyntheticCorpus.swatchChart()
        let renderer = try await HarnessGPU.makeRenderer()
        _ = try await renderer.textures.load("chart", from: Self.chartPage(chart, .sRGB))
        for (name, frame) in Self.chartFrames(chart, texture: "chart") {
            let image = try renderer.render(
                frame, target: RenderTarget(width: chart.width, height: chart.height), options: Self.options(encode: false))
            #expect(try DeltaE2000.compare(image, chart).maximum >= 1, "\(name)")
        }
    }

    @Test(.requiresGPU) func `E-COL-2 every 8-bit level of grey and of each primary round-trips exactly`() async throws {
        let levels = try TextureFixtures.image(width: 256, height: 4) { x, y in
            let v = UInt8(x)
            return [RGBA8(v, v, v), RGBA8(v, 0, 0), RGBA8(0, v, 0), RGBA8(0, 0, v)][y]
        }
        var solids = [Quad]()
        for y in 0..<4 {
            for x in 0..<256 {
                solids.append(Quad(x: Float(x), y: Float(y), width: 1, height: 1, color: levels[x, y] ?? .clear))
            }
        }
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            try renderer.setTexture("levels", image: levels)
            // An image is display values: its page is sRGB, premultiplied.
            let info = try #require(renderer.textures.info("levels"))
            #expect(info.colorSpace == .sRGB && info.alpha == .premultiplied)
            for format in Self.formats {
                let target = RenderTarget(width: 256, height: 4, format: format)
                #expect(try renderer.render(FrameDescription(quads: [Quad(x: 0, y: 0, width: 256, height: 4, texture: "levels")]), target: target) == levels)
                #expect(try renderer.render(FrameDescription(quads: solids), target: target) == levels)
            }
        }
    }

    @Test(.requiresGPU) func `E-COL-2 a linear page reads back encoded`() async throws {
        let ramp = try TextureFixtures.image(width: 256, height: 1) { x, _ in RGBA8(UInt8(x), UInt8(x), UInt8(x)) }
        let renderer = try await HarnessGPU.makeRenderer()
        _ = try await renderer.textures.load("ramp", from: .bytes(KTX2File(colorSpace: .linear, levels: [ramp]).encode()))
        let image = try renderer.render(FrameDescription(quads: [Quad(x: 0, y: 0, width: 256, height: 1, texture: "ramp")]), target: RenderTarget(width: 256, height: 1))
        for x in 0..<256 {
            let pixel = try #require(image[x, 0])
            let expected = ColorMathTests.encodedByte(Double(x) / 255)
            #expect(abs(Int(pixel.r) - expected) <= 1 && pixel.g == pixel.r && pixel.b == pixel.r && pixel.a == 255, "x \(x)")
        }
        #expect(image[0, 0] == .black && image[255, 0] == .white && image[128, 0] == RGBA8(188, 188, 188))
    }

    // MARK: E-COL-4, the range of the output

    @Test(.requiresGPU) func `E-COL-4 scene values above 1 clamp at the encode`() async throws {
        // Light with alpha 0 is added (image-quality 3). Two whites add to 2 in the float scene; the output is
        // 8-bit and has no extended range, so it reads white, never a wrapped or darker value.
        let light = RGBA8(255, 255, 255, 0)
        let grey = RGBA8(128, 128, 128)
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let frame = FrameDescription(clearColor: grey, quads: [
                Quad(x: 0, y: 0, width: 2, height: 4, color: light, blend: .premultipliedOver),
                Quad(x: 0, y: 0, width: 2, height: 4, color: light, blend: .premultipliedOver),
            ])
            for format in Self.formats {
                let image = try renderer.render(frame, target: RenderTarget(width: 4, height: 4, format: format))
                #expect(image[0, 0] == .white && image[1, 3] == .white)
                #expect(image[2, 0] == grey && image[3, 3] == grey)
            }
            // Without the encode the clamp still holds: the range is the target's, whatever the transfer.
            let raw = try renderer.render(frame, target: RenderTarget(width: 4, height: 4), options: Self.options(encode: false))
            #expect(raw[0, 0] == .white)
        }
    }

    @Test func `E-COL-4 a float target is refused`() {
        #expect(throws: EngineError.unsupportedFormat(.rgba16Float)) {
            try FramePlan(frame: FrameDescription(), target: RenderTarget(width: 4, height: 4, format: .rgba16Float), options: RenderOptions(), table: .empty)
        }
        #expect(PipelineKey.targetFormats == [.rgba8Unorm, .bgra8Unorm])
        #expect(PipelineKey.targetFormats.allSatisfy { $0.isEightBit })
    }
}
