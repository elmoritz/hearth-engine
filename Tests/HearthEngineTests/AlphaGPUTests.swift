import Foundation
import HearthHarness
import Metal
import Testing

@testable import HearthEngine

/// Alpha correctness on a real device: halos, double premultiplication, mips. Every expectation is computed here,
/// in linear light, from the fixture's own texels; no stored reference image.
@Suite struct AlphaGPUTests {
    static let grey = RGBA8(128, 128, 128)
    static let size = 128
    static let target = RenderTarget(width: size, height: size)

    static func lin(_ byte: UInt8) -> Double {
        ColorMathTests.decode(Double(byte) / 255)
    }

    static func byte(_ linear: Double) -> UInt8 {
        UInt8(ColorMathTests.encodedByte(linear))
    }

    /// The largest difference of any colour channel or alpha between two images of one size.
    static func largestDifference(_ a: PixelImage, _ b: PixelImage) -> Int {
        zip(a.bytes, b.bytes).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
    }

    // MARK: E-ALPHA-1 fixtures and checks

    /// The catalogue's grid: half a pixel of offset or none, minified and magnified.
    static let offsets: [Float] = [0, 0.5]
    static let scales: [Float] = [0.37, 1.7]

    static func spriteFrame(_ id: TextureID, offset: Float, scale: Float, sampling: Sampling = .linear, offsetY: Float? = nil) -> FrameDescription {
        FrameDescription(clearColor: grey, quads: [
            Quad(
                rect: PixelRect(x: 8 + offset, y: 8 + (offsetY ?? offset), width: 64 * scale, height: 64 * scale),
                fill: .region(id, "all", sampling), blend: .premultipliedOver),
        ])
    }

    /// By how much the darkest channel of any pixel falls below the background.
    static func deficit(_ image: PixelImage, below background: RGBA8) -> Int {
        var worst = 0
        for pixel in 0..<image.pixelCount {
            let i = pixel * 4
            worst = max(worst, Int(background.r) - Int(image.bytes[i]), Int(background.g) - Int(image.bytes[i + 1]), Int(background.b) - Int(image.bytes[i + 2]))
        }
        return worst
    }

    struct RedCheck {
        /// The largest difference between green and blue: 0 for a hue of exactly red over grey.
        var hue = 0
        /// How far red falls below the background, and green rises above it.
        var range = 0
        /// The largest distance of red from where the grey-to-red line puts it, given the pixel's green.
        var line = 0

        var passes: Bool { hue <= 1 && range <= 1 && line <= 2 }
    }

    /// Red over grey in linear light is `t red + (1 - t) grey`: green and blue stay equal and fall together, and
    /// green fixes `t`, which fixes red.
    static func redCheck(_ image: PixelImage) -> RedCheck {
        var check = RedCheck()
        let g = lin(grey.g)
        for pixel in 0..<image.pixelCount {
            let i = pixel * 4
            let (r, green, b) = (image.bytes[i], image.bytes[i + 1], image.bytes[i + 2])
            check.hue = max(check.hue, abs(Int(green) - Int(b)))
            check.range = max(check.range, Int(grey.r) - Int(r), Int(green) - Int(grey.g))
            let t = min(1, max(0, 1 - lin(green) / g))
            check.line = max(check.line, abs(Int(r) - Int(byte(t + (1 - t) * g))))
        }
        return check
    }

    /// The frame `spriteFrame` describes at a scale of 1 or more, computed on the CPU: bilinear sampling of the
    /// premultiplied level-0 texels in linear light, clamped half a texel inside the page, then source over grey.
    static func bilinearComposite(_ premultiplied: PixelImage, offset: Float, scale: Float) throws -> PixelImage {
        let side = Double(premultiplied.width)
        let origin = Double(8 + offset)
        let extent = Double(Float(premultiplied.width) * scale)
        func texel(_ x: Int, _ y: Int) -> (Double, Double, Double, Double) {
            let c = premultiplied[x, y] ?? .clear
            return (lin(c.r), lin(c.g), lin(c.b), Double(c.a) / 255)
        }
        return try expectedImage(width: size, height: size, clear: grey) { px, py in
            let cx = Double(px) + 0.5
            let cy = Double(py) + 0.5
            guard cx >= origin, cx < origin + extent, cy >= origin, cy < origin + extent else { return nil }
            let u = min(max((cx - origin) / extent * side, 0.5), side - 0.5) - 0.5
            let v = min(max((cy - origin) / extent * side, 0.5), side - 0.5) - 0.5
            let x0 = Int(u.rounded(.down))
            let y0 = Int(v.rounded(.down))
            let x1 = min(x0 + 1, premultiplied.width - 1)
            let y1 = min(y0 + 1, premultiplied.height - 1)
            let wx = u - Double(x0)
            let wy = v - Double(y0)
            var sum = (0.0, 0.0, 0.0, 0.0)
            for (x, y, w) in [(x0, y0, (1 - wx) * (1 - wy)), (x1, y0, wx * (1 - wy)), (x0, y1, (1 - wx) * wy), (x1, y1, wx * wy)] {
                let t = texel(x, y)
                sum = (sum.0 + t.0 * w, sum.1 + t.1 * w, sum.2 + t.2 * w, sum.3 + t.3 * w)
            }
            let rest = 1 - sum.3
            return RGBA8(byte(sum.0 + lin(grey.r) * rest), byte(sum.1 + lin(grey.g) * rest), byte(sum.2 + lin(grey.b) * rest), 255)
        }
    }

    /// The sprite as it ships: premultiplied, linear-light mips.
    static func loadSprite(_ renderer: OffscreenRenderer, _ id: TextureID, color: RGBA8) async throws {
        _ = try await renderer.textures.load(id, from: .bytes(try TextureFixtures.alphaPage(try TextureFixtures.square(color: color), levels: 4)))
    }

    // MARK: E-ALPHA-1

    @Test(.requiresGPU) func `E-ALPHA-1 a white sprite over mid-grey has no pixel darker than the background`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        try await Self.loadSprite(renderer, "white", color: .white)
        for scale in Self.scales {
            for offset in Self.offsets {
                let image = try renderer.render(Self.spriteFrame("white", offset: offset, scale: scale), target: Self.target)
                #expect(Self.deficit(image, below: Self.grey) <= 1, "scale \(scale) offset \(offset)")
                // The sprite is there: its centre is white, the far corner is background.
                let centre = Int(8 + offset + 32 * scale)
                #expect(image[centre, centre] == .white && image[127, 127] == Self.grey)
            }
        }
    }

    @Test(.requiresGPU) func `E-ALPHA-1 a red sprite's edges stay hue-red`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        try await Self.loadSprite(renderer, "red", color: .red)
        for scale in Self.scales {
            for offset in Self.offsets {
                let image = try renderer.render(Self.spriteFrame("red", offset: offset, scale: scale), target: Self.target)
                let check = Self.redCheck(image)
                #expect(check.passes, "scale \(scale) offset \(offset): \(check)")
                let centre = Int(8 + offset + 32 * scale)
                #expect(image[centre, centre] == .red && image[127, 127] == Self.grey)
            }
        }
    }

    @Test(.requiresGPU) func `E-ALPHA-1 magnified sprites equal the analytic bilinear composite`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        for (id, color) in [("white", RGBA8.white), ("red", .red)] {
            try await Self.loadSprite(renderer, TextureID(id), color: color)
            let texels = try TextureFixtures.premultiplied(try TextureFixtures.square(color: color))
            for offset in Self.offsets {
                let image = try renderer.render(Self.spriteFrame(TextureID(id), offset: offset, scale: 1.7), target: Self.target)
                let expected = try Self.bilinearComposite(texels, offset: offset, scale: 1.7)
                #expect(Self.largestDifference(image, expected) <= 2, "\(id) offset \(offset)")
            }
        }
    }

    @Test(.requiresGPU) func `E-ALPHA-1 control a straight page filtered before the multiply misses the analytic composite`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let straight = try TextureFixtures.square(color: .white, transparent: .black)
        _ = try await renderer.textures.load("straight", from: .bytes(try TextureFixtures.alphaPage(straight, levels: 4, flag: .straight, premultiply: false)))
        try await Self.loadSprite(renderer, "white", color: .white)
        // A known pixel. At scale 1 and half a pixel to the right, column 25 lies half on the transparent texel
        // 16 and half on the opaque texel 17: filtered alpha 0.5. The composite is a + (1 - a) g; a straight page
        // gives a^2 + (1 - a) g.
        let g = Self.lin(Self.grey.r)
        let composite = Int(Self.byte(0.5 + 0.5 * g))
        let fault = Int(Self.byte(0.25 + 0.5 * g))
        #expect(composite == 205 && fault == 161)
        let known = Self.spriteFrame("straight", offset: 0.5, scale: 1, offsetY: 0)
        let pixel = try #require(try renderer.render(known, target: Self.target)[25, 40])
        #expect(abs(Int(pixel.r) - fault) <= 1 && pixel.g == pixel.r && pixel.b == pixel.r)
        #expect(!(abs(Int(pixel.r) - composite) <= 1))
        // The same pixel from the page as it ships is the composite.
        let shipped = try #require(try renderer.render(Self.spriteFrame("white", offset: 0.5, scale: 1, offsetY: 0), target: Self.target)[25, 40])
        #expect(abs(Int(shipped.r) - composite) <= 1)
        // And the catalogue's magnification, against the analytic composite the happy row passes.
        let texels = try TextureFixtures.premultiplied(straight)
        for offset in Self.offsets {
            let image = try renderer.render(Self.spriteFrame("straight", offset: offset, scale: 1.7), target: Self.target)
            #expect(Self.largestDifference(image, try Self.bilinearComposite(texels, offset: offset, scale: 1.7)) > 2)
        }
        // The catalogue's own criterion, failing. A straight page darkens wherever the filtered alpha a is below
        // lin(128/255) = 0.2158: a^2 + (1 - a) g < g. At 1.7x and no offset, pixel (88, 60) lies 0.853 of the way
        // from the opaque texel 46 to the transparent texel 47, so a = 0.147 and the pixel reads about 125
        // against the background's 128. The page as it ships passes the same check on the same frame.
        let frame = { (id: TextureID) in Self.spriteFrame(id, offset: 0, scale: 1.7) }
        let halo = try renderer.render(frame("straight"), target: Self.target)
        #expect(Self.deficit(halo, below: Self.grey) > 1)
        let a = 1 - ((88.5 - 8) / 1.7 - 0.5 - 46)
        let dark = Int(Self.byte(a * a + (1 - a) * g))
        #expect(abs(a - 0.147) < 0.001 && dark == 125)
        let edge = try #require(halo[88, 60])
        #expect(abs(Int(edge.r) - dark) <= 1 && Int(Self.grey.r) - Int(edge.r) > 1)
        #expect(Self.deficit(try renderer.render(frame("white"), target: Self.target), below: Self.grey) <= 1)
    }

    @Test(.requiresGPU) func `E-ALPHA-1 control a straight page with green transparent texels loses the red hue`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let straight = try TextureFixtures.square(color: .red, transparent: .green)
        _ = try await renderer.textures.load("straight", from: .bytes(try TextureFixtures.alphaPage(straight, levels: 4, flag: .straight, premultiply: false)))
        for scale in Self.scales {
            for offset in Self.offsets {
                let check = Self.redCheck(try renderer.render(Self.spriteFrame("straight", offset: offset, scale: scale), target: Self.target))
                #expect(check.hue > 1 && !check.passes, "scale \(scale) offset \(offset): \(check)")
            }
        }
    }

    @Test(.requiresGPU) func `E-ALPHA-1 control mips averaged in encoded values leave the grey-to-red line`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let page = try TextureFixtures.alphaPage(try TextureFixtures.square(color: .red), levels: 4, mips: .linear)
        _ = try await renderer.textures.load("encoded", from: .bytes(page))
        for offset in Self.offsets {
            let check = Self.redCheck(try renderer.render(Self.spriteFrame("encoded", offset: offset, scale: 0.37), target: Self.target))
            // Green and blue still agree (the hue is red); it is the amount of red that is wrong for the coverage.
            #expect(check.line > 2 && !check.passes && check.hue <= 1, "offset \(offset): \(check)")
        }
        // Level 0 is the same page either way: the fault is in the mips alone.
        let check = Self.redCheck(try renderer.render(Self.spriteFrame("encoded", offset: 0.5, scale: 1.7), target: Self.target))
        #expect(check.passes)
    }

    @Test(.requiresGPU) func `E-ALPHA-1 scale 1 reproduces the texels and half a pixel gives the linear-light mean`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        try await Self.loadSprite(renderer, "white", color: .white)
        let aligned = try renderer.render(Self.spriteFrame("white", offset: 0, scale: 1), target: Self.target)
        let expected = try expectedImage(width: Self.size, height: Self.size, clear: Self.grey) { x, y in
            (25..<55).contains(x) && (25..<55).contains(y) ? .white : nil
        }
        #expect(aligned == expected)
        let half = try renderer.render(Self.spriteFrame("white", offset: 0.5, scale: 1, offsetY: 0), target: Self.target)
        let mean = Self.byte((1 + Self.lin(Self.grey.r)) / 2)
        #expect(mean == 205)
        for y in 25..<55 {
            let left = try #require(half[25, y])
            let right = try #require(half[55, y])
            #expect(abs(Int(left.r) - Int(mean)) <= 1 && abs(Int(right.r) - Int(mean)) <= 1)
            #expect(half[24, y] == Self.grey && half[26, y] == .white && half[54, y] == .white && half[56, y] == Self.grey)
        }
    }

    @Test(.requiresGPU) func `E-ALPHA-1 nearest sampling and the two-pass layout hold the same bound`() async throws {
        for (restrictions, sampling) in [(GPURestrictions.none, Sampling.nearest), (.floor, .linear), (.floor, .nearest)] {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            try await Self.loadSprite(renderer, "white", color: .white)
            try await Self.loadSprite(renderer, "red", color: .red)
            for scale in Self.scales {
                for offset in Self.offsets {
                    let white = try renderer.render(Self.spriteFrame("white", offset: offset, scale: scale, sampling: sampling), target: Self.target)
                    #expect(Self.deficit(white, below: Self.grey) <= 1, "\(sampling) \(restrictions) \(scale) \(offset)")
                    let red = try renderer.render(Self.spriteFrame("red", offset: offset, scale: scale, sampling: sampling), target: Self.target)
                    #expect(Self.redCheck(red).passes, "\(sampling) \(restrictions) \(scale) \(offset)")
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-ALPHA-1 a one-texel, a fully transparent and a fully opaque sprite`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let one = try PixelImage(width: 1, height: 1, filledWith: .white)
        _ = try await renderer.textures.load("one", from: .bytes(try TextureFixtures.alphaPage(one, levels: 1)))
        _ = try await renderer.textures.load("none", from: .bytes(try TextureFixtures.alphaPage(try TextureFixtures.square(margin: 32, color: .white), levels: 4)))
        _ = try await renderer.textures.load("full", from: .bytes(try TextureFixtures.alphaPage(try TextureFixtures.square(margin: 0, color: .white), levels: 4)))
        let background = try PixelImage(width: Self.size, height: Self.size, filledWith: Self.grey)
        for scale in Self.scales {
            for offset in Self.offsets {
                // One texel stretched over a few pixels: white where a pixel centre is covered, grey elsewhere.
                let rect = PixelRect(x: 8 + offset, y: 8 + offset, width: 3 * scale, height: 3 * scale)
                let single = try renderer.render(
                    FrameDescription(clearColor: Self.grey, quads: [Quad(rect: rect, fill: .region("one", "all", .linear), blend: .premultipliedOver)]),
                    target: Self.target)
                #expect(Self.deficit(single, below: Self.grey) <= 1)
                let covered = try expectedImage(width: Self.size, height: Self.size, clear: Self.grey) { x, y in
                    let inside = { (p: Int) in Float(p) + 0.5 >= rect.x && Float(p) + 0.5 < rect.x + rect.width }
                    return inside(x) && inside(y) ? .white : nil
                }
                #expect(single == covered, "one texel, scale \(scale) offset \(offset)")

                #expect(try renderer.render(Self.spriteFrame("none", offset: offset, scale: scale), target: Self.target) == background)

                let full = try renderer.render(Self.spriteFrame("full", offset: offset, scale: scale), target: Self.target)
                let extent = 64 * scale
                let opaque = try expectedImage(width: Self.size, height: Self.size, clear: Self.grey) { x, y in
                    let inside = { (p: Int) in Float(p) + 0.5 >= 8 + offset && Float(p) + 0.5 < 8 + offset + extent }
                    return inside(x) && inside(y) ? .white : nil
                }
                #expect(full == opaque, "opaque, scale \(scale) offset \(offset)")
            }
        }
    }

    // MARK: E-ALPHA-2

    static let rampColors = [RGBA8.white, RGBA8(200, 100, 50)]
    static let rampBackgrounds = [RGBA8(128, 128, 128), RGBA8(188, 188, 188)]
    static let rampTarget = RenderTarget(width: 256, height: 4)

    /// Straight texels: `color` with alpha rising from 0 to 255, one step per column.
    static func ramp(_ color: RGBA8) throws -> PixelImage {
        try TextureFixtures.image(width: 256, height: 4) { x, _ in RGBA8(color.r, color.g, color.b, UInt8(x)) }
    }

    /// The analytic over: `lin(c) a + lin(g) (1 - a)` per channel, encoded.
    static func over(_ color: RGBA8, _ background: RGBA8) throws -> PixelImage {
        try TextureFixtures.image(width: 256, height: 4) { x, _ in
            let a = Double(x) / 255
            func channel(_ c: UInt8, _ g: UInt8) -> UInt8 { byte(lin(c) * a + lin(g) * (1 - a)) }
            return RGBA8(channel(color.r, background.r), channel(color.g, background.g), channel(color.b, background.b), 255)
        }
    }

    static func rampFrame(_ id: TextureID, _ background: RGBA8) -> FrameDescription {
        FrameDescription(clearColor: background, quads: [Quad(x: 0, y: 0, width: 256, height: 4, texture: id, blend: .premultipliedOver)])
    }

    /// Whether every ramp of `pages(color)` over every background equals the analytic over within 1/255.
    static func rampsMatch(_ renderer: OffscreenRenderer, _ pages: (RGBA8) throws -> Data) async throws -> Bool {
        var matches = true
        for color in rampColors {
            let id = TextureID("ramp \(color.g)")
            _ = try await renderer.textures.load(id, from: .bytes(try pages(color)))
            for background in rampBackgrounds {
                let image = try renderer.render(rampFrame(id, background), target: rampTarget)
                let expected = try over(color, background)
                matches = matches && largestDifference(image, expected) <= 1
            }
        }
        return matches
    }

    @Test(.requiresGPU) func `E-ALPHA-2 a premultiplied alpha ramp over grey equals the analytic over`() async throws {
        for restrictions in ColorPipelineGPUTests.layouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            #expect(try await Self.rampsMatch(renderer) { try TextureFixtures.alphaPage(try Self.ramp($0), levels: 1) })
        }
    }

    @Test(.requiresGPU) func `E-ALPHA-2 a straight ramp and solid quads equal the same over`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        #expect(try await Self.rampsMatch(renderer) { try TextureFixtures.alphaPage(try Self.ramp($0), levels: 1, flag: .straight, premultiply: false) })
        for color in Self.rampColors {
            let quads = (0..<256).map { x in
                Quad(x: Float(x), y: 0, width: 1, height: 4, color: RGBA8(color.r, color.g, color.b, UInt8(x)).premultiplied(), blend: .premultipliedOver)
            }
            for background in Self.rampBackgrounds {
                let image = try renderer.render(FrameDescription(clearColor: background, quads: quads), target: Self.rampTarget)
                #expect(Self.largestDifference(image, try Self.over(color, background)) <= 1)
            }
        }
    }

    @Test(.requiresGPU) func `E-ALPHA-2 control a premultiplied ramp flagged straight is multiplied twice`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        #expect(try await !Self.rampsMatch(renderer) { try TextureFixtures.alphaPage(try Self.ramp($0), levels: 1, flag: .straight) })
    }

    @Test(.requiresGPU) func `E-ALPHA-2 control a straight ramp flagged premultiplied`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        #expect(try await !Self.rampsMatch(renderer) { try TextureFixtures.alphaPage(try Self.ramp($0), levels: 1, premultiply: false) })
    }

    @Test(.requiresGPU) func `E-ALPHA-2 control a ramp premultiplied in display values`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        #expect(try await !Self.rampsMatch(renderer) { color in
            // The bytes multiplied by alpha without decoding: what an image framework does.
            let display = try TextureFixtures.image(width: 256, height: 4) { x, _ in
                func m(_ v: UInt8) -> UInt8 { UInt8((Int(v) * x + 127) / 255) }
                return RGBA8(m(color.r), m(color.g), m(color.b), UInt8(x))
            }
            return KTX2File(colorSpace: .sRGB, alpha: .premultiplied, levels: [display]).encode()
        })
    }

    @Test(.requiresGPU) func `E-ALPHA-2 alpha 0 leaves the background and alpha 255 replaces it exactly`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        for color in Self.rampColors {
            let id = TextureID("ramp \(color.g)")
            _ = try await renderer.textures.load(id, from: .bytes(try TextureFixtures.alphaPage(try Self.ramp(color), levels: 1)))
            for background in Self.rampBackgrounds {
                let image = try renderer.render(Self.rampFrame(id, background), target: Self.rampTarget)
                for y in 0..<4 {
                    #expect(image[0, y] == background && image[255, y] == color)
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-ALPHA-2 over a transparent clear the result is the source and its alpha`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        for color in Self.rampColors {
            let texels = try TextureFixtures.premultiplied(try Self.ramp(color))
            let id = TextureID("ramp \(color.g)")
            _ = try await renderer.textures.load(id, from: .bytes(try TextureFixtures.alphaPage(try Self.ramp(color), levels: 1)))
            #expect(try renderer.render(Self.rampFrame(id, .clear), target: Self.rampTarget) == texels)
            // Blending off writes the same texels whatever is under them.
            let opaque = FrameDescription(clearColor: .white, quads: [Quad(x: 0, y: 0, width: 256, height: 4, texture: id)])
            #expect(try renderer.render(opaque, target: Self.rampTarget) == texels)
        }
    }

    // MARK: E-ALPHA-3

    /// The building over `background` at mip `level`, as it should look: the level-0 composite in linear light,
    /// box-filtered by 2^level. Returns per mip texel its coverage and the composite's linear grey value.
    static func referenceComposite(level: Int, building: Double, background: Double) -> (side: Int, coverage: [Double], value: [Double]) {
        let block = 1 << level
        let side = 128 / block
        var coverage = [Double](repeating: 0, count: side * side)
        for y in 0..<128 {
            for x in 0..<128 where TextureFixtures.buildingCovers(x: x, y: y) {
                coverage[(y / block) * side + x / block] += 1 / Double(block * block)
            }
        }
        return (side, coverage, coverage.map { $0 * building + (1 - $0) * background })
    }

    struct Ring {
        /// Pixels in the ring.
        var count = 0
        /// The largest distance of a ring pixel from the reference composite.
        var fromReference = 0
        /// By how much a ring pixel's distance from the background exceeds the reference composite's.
        var beyondReference = 0

        /// The catalogue's bound, and the two-sided one that implies it.
        var passes: Bool { count > 0 && beyondReference <= 2 && fromReference <= 2 }
    }

    /// Measures the 3 px ring outside the silhouette (reference coverage of a half or more) of the building drawn
    /// at mip `level` with its page's top-left texel at pixel (8, 8).
    static func ring(_ image: PixelImage, level: Int, building: RGBA8, background: RGBA8) -> Ring {
        let reference = referenceComposite(level: level, building: lin(building.r), background: lin(background.r))
        let side = reference.side
        func inside(_ x: Int, _ y: Int) -> Bool {
            x >= 0 && x < side && y >= 0 && y < side && reference.coverage[y * side + x] >= 0.5
        }
        var ring = Ring()
        for y in -3..<(side + 3) {
            for x in -3..<(side + 3) where !inside(x, y) {
                var near = false
                for dy in -3...3 {
                    for dx in -3...3 where inside(x + dx, y + dy) {
                        near = true
                    }
                }
                guard near, let pixel = image[8 + x, 8 + y] else { continue }
                let onPage = x >= 0 && x < side && y >= 0 && y < side
                let expected = Int(byte(onPage ? reference.value[y * side + x] : lin(background.r)))
                ring.count += 1
                for channel in [pixel.r, pixel.g, pixel.b] {
                    ring.fromReference = max(ring.fromReference, abs(Int(channel) - expected))
                    let allowed = abs(expected - Int(background.r))
                    ring.beyondReference = max(ring.beyondReference, abs(Int(channel) - Int(background.r)) - allowed)
                }
            }
        }
        return ring
    }

    static func buildingFrame(_ id: TextureID, side: Int, background: RGBA8) -> FrameDescription {
        FrameDescription(clearColor: background, quads: [
            Quad(rect: PixelRect(x: 8, y: 8, width: Float(side), height: Float(side)), fill: .region(id, "all", .linear), blend: .premultipliedOver),
        ])
    }

    /// The rings of the building at mips 1 to 3, from a page built by `page`.
    static func rings(
        _ renderer: OffscreenRenderer, building: RGBA8, background: RGBA8, _ page: (PixelImage) throws -> Data, transparent: RGBA8 = .clear
    ) async throws -> [Ring] {
        let id = TextureID("building \(building.r)")
        _ = try await renderer.textures.load(id, from: .bytes(try page(try TextureFixtures.building(color: building, transparent: transparent))))
        var rings = [Ring]()
        for level in 1...3 {
            let image = try renderer.render(buildingFrame(id, side: 128 >> level, background: background), target: RenderTarget(width: 80, height: 80))
            rings.append(ring(image, level: level, building: building, background: background))
        }
        return rings
    }

    /// The building's page as it ships: premultiplied, linear-light mips.
    static func shipped(_ straight: PixelImage) throws -> Data {
        try TextureFixtures.alphaPage(straight, levels: 4)
    }

    @Test(.requiresGPU) func `E-ALPHA-3 a white building on black is halo-free at mips 1 to 3`() async throws {
        for restrictions in ColorPipelineGPUTests.layouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            let rings = try await Self.rings(renderer, building: .white, background: .black, Self.shipped)
            #expect(rings.count == 3 && rings.allSatisfy(\.passes), "\(rings)")
        }
    }

    @Test(.requiresGPU) func `E-ALPHA-3 a black building on white is halo-free at mips 1 to 3`() async throws {
        for restrictions in ColorPipelineGPUTests.layouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            let rings = try await Self.rings(renderer, building: .black, background: .white, Self.shipped)
            #expect(rings.count == 3 && rings.allSatisfy(\.passes), "\(rings)")
        }
    }

    @Test(.requiresGPU) func `E-ALPHA-3 control mips built from straight alpha leave a halo`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        // Straight texels, the transparent ones in the opposite colour, averaged as they are.
        let straight: (PixelImage) throws -> Data = { try TextureFixtures.alphaPage($0, levels: 4, flag: .straight, premultiply: false) }
        let white = try await Self.rings(renderer, building: .white, background: .black, straight, transparent: .black)
        let black = try await Self.rings(renderer, building: .black, background: .white, straight, transparent: .white)
        for ring in white + black {
            #expect(ring.count > 0 && ring.fromReference > 2 && !ring.passes, "\(ring)")
        }
    }

    @Test(.requiresGPU) func `E-ALPHA-3 control straight texels flagged premultiplied exceed the reference composite`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        // What is transparent carries white and is believed to be premultiplied: it is added as light.
        let unmultiplied: (PixelImage) throws -> Data = { try TextureFixtures.alphaPage($0, levels: 4, premultiply: false) }
        for ring in try await Self.rings(renderer, building: .white, background: .black, unmultiplied, transparent: .white) {
            #expect(ring.count > 0 && ring.beyondReference > 2 && !ring.passes, "\(ring)")
        }
    }

    @Test(.requiresGPU) func `E-ALPHA-3 control mips averaged in encoded values`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let encoded: (PixelImage) throws -> Data = { try TextureFixtures.alphaPage($0, levels: 4, mips: .linear) }
        for ring in try await Self.rings(renderer, building: .white, background: .black, encoded) {
            #expect(ring.count > 0 && ring.fromReference > 2 && !ring.passes, "\(ring)")
        }
    }

    @Test func `E-ALPHA-3 linear-light mips keep a constant page constant and colour within alpha`() throws {
        var random = SplitMix64(seed: 0x4845_0305)
        func color(_ random: inout SplitMix64) -> RGBA8 {
            RGBA8(.random(in: 0...255, using: &random), .random(in: 0...255, using: &random), .random(in: 0...255, using: &random), .random(in: 0...255, using: &random))
        }
        for round in 0..<1000 {
            let width = round == 0 ? 1 : Int.random(in: 1...9, using: &random)
            let height = round < 2 ? 1 : Int.random(in: 1...9, using: &random)
            let levels = TextureContainer.maximumLevelCount(width: width, height: height)
            let filter: MipChain.Filter = round % 2 == 0 ? .box : .wide
            for space in TextureColorSpace.allCases {
                let flat = color(&random)
                let constant = try MipChain.build(try PixelImage(width: width, height: height, filledWith: flat), levels: levels, filter: filter, colorSpace: space)
                #expect(constant.count == levels)
                for (level, image) in constant.enumerated() {
                    let size = TextureContainer.levelSize(width: width, height: height, level: level)
                    #expect(image == (try PixelImage(width: size.width, height: size.height, filledWith: flat)))
                }
            }
            // Premultiplied in, premultiplied out: colour never exceeds coverage, in linear light.
            let straight = try TextureFixtures.image(width: width, height: height) { _, _ in color(&random) }
            for image in try MipChain.build(try TextureFixtures.premultiplied(straight), levels: levels, filter: filter) {
                for y in 0..<image.height {
                    for x in 0..<image.width {
                        let texel = try #require(image[x, y])
                        let alpha = Double(texel.a) / 255 + 2.0 / 255
                        #expect(Self.lin(texel.r) <= alpha && Self.lin(texel.g) <= alpha && Self.lin(texel.b) <= alpha)
                    }
                }
            }
        }
        // Two opaque white texels and two clear ones: half coverage of white is encode(0.5) at alpha 0.5.
        let half = try TextureFixtures.image(width: 2, height: 2) { x, _ in x == 0 ? .white : .clear }
        #expect(try MipChain.build(half, levels: 2)[1][0, 0] == RGBA8(188, 188, 188, 128))
        #expect(try MipChain.build(half, levels: 2, colorSpace: .sRGB)[1][0, 0] == RGBA8(188, 188, 188, 128))
        // A linear page's bytes are linear light already and are averaged as they are.
        #expect(try MipChain.build(half, levels: 2, colorSpace: .linear)[1][0, 0] == RGBA8(128, 128, 128, 128))
        // Each channel is averaged from its own bytes, alpha as coverage.
        let mixed = try TextureFixtures.image(width: 2, height: 1) { x, _ in x == 0 ? RGBA8(255, 0, 0, 255) : RGBA8(0, 255, 0, 64) }
        #expect(try MipChain.build(mixed, levels: 2)[1][0, 0] == RGBA8(188, 188, 0, 160))
        #expect(try MipChain.build(half, levels: 1) == [half])
    }

    @Test(.requiresGPU) func `E-ALPHA-3 level 0 and a scale past the last aligned level`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        for (building, background) in [(RGBA8.white, RGBA8.black), (.black, .white)] {
            let id = TextureID("building \(building.r)")
            _ = try await renderer.textures.load(id, from: .bytes(try Self.shipped(try TextureFixtures.building(color: building))))
            // Level 0, texel for pixel: the silhouette and nothing else.
            let full = try renderer.render(Self.buildingFrame(id, side: 128, background: background), target: RenderTarget(width: 144, height: 144))
            let expected = try expectedImage(width: 144, height: 144, clear: background) { x, y in
                TextureFixtures.buildingCovers(x: x - 8, y: y - 8) ? building : nil
            }
            #expect(full == expected)
            // A sixteenth: the page has four levels, so level 3 is read, each pixel the mean of four of its
            // texels, which is the box filter of level 4.
            let plan = try renderer.plan(Self.buildingFrame(id, side: 8, background: background), target: RenderTarget(width: 80, height: 80))
            guard case .texture(_, let draw) = try #require(plan.draws.first).source else {
                Issue.record("not a textured draw")
                continue
            }
            #expect(draw.lod == 3)
            let image = try renderer.render(Self.buildingFrame(id, side: 8, background: background), target: RenderTarget(width: 80, height: 80))
            #expect(Self.ring(image, level: 4, building: building, background: background).passes)
        }
    }
}
