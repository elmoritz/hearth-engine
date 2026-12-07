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
        try composite([premultiplied], offset: offset, scale: scale)
    }

    /// The level of detail of a square page of `side` texels drawn `scale` times its size, on a chain of
    /// `levels`: how many halvings the minification is, a fraction included, and no further than the last level.
    static func levelOfDetail(side: Int, scale: Float, levels: Int) -> Double {
        min(max(log2(Double(side) / Double(Float(side) * scale)), 0), Double(levels - 1))
    }

    /// The frame `spriteFrame` describes at any scale, computed on the CPU from the page's premultiplied levels,
    /// in linear light: the coordinate clamped half a texel of the coarser level read inside the page, bilinear
    /// in the two levels around the level of detail, those mixed by its fraction, then source over grey.
    /// `reading` replaces the level that is read (a control reads a whole one); the clamp stays the frame's.
    static func composite(_ levels: [PixelImage], offset: Float, scale: Float, reading: ((Double) -> Double)? = nil) throws -> PixelImage {
        let side = Double(levels[0].width)
        let origin = Double(8 + offset)
        let extent = Double(Float(levels[0].width) * scale)
        let lod = levelOfDetail(side: levels[0].width, scale: scale, levels: levels.count)
        let inset = min(0.5 * Double(1 << Int(lod.rounded(.up))), side / 2)
        let read = reading?(lod) ?? lod
        let lower = Int(read.rounded(.down))
        let upper = min(lower + 1, levels.count - 1)
        let fraction = read - Double(lower)
        /// Bilinear in one level at (`u`, `v`), level-0 texels from the page's corner; edge texels repeat.
        func sample(_ level: Int, _ u: Double, _ v: Double) -> (Double, Double, Double, Double) {
            let image = levels[level]
            let texel = Double(1 << level)
            let s = u / texel - 0.5
            let t = v / texel - 0.5
            let x0 = Int(s.rounded(.down))
            let y0 = Int(t.rounded(.down))
            let wx = s - Double(x0)
            let wy = t - Double(y0)
            var sum = (0.0, 0.0, 0.0, 0.0)
            for (x, y, w) in [(x0, y0, (1 - wx) * (1 - wy)), (x0 + 1, y0, wx * (1 - wy)), (x0, y0 + 1, (1 - wx) * wy), (x0 + 1, y0 + 1, wx * wy)] {
                let c = image[min(max(x, 0), image.width - 1), min(max(y, 0), image.height - 1)] ?? .clear
                sum = (sum.0 + lin(c.r) * w, sum.1 + lin(c.g) * w, sum.2 + lin(c.b) * w, sum.3 + Double(c.a) / 255 * w)
            }
            return sum
        }
        return try expectedImage(width: size, height: size, clear: grey) { px, py in
            let cx = Double(px) + 0.5
            let cy = Double(py) + 0.5
            guard cx >= origin, cx < origin + extent, cy >= origin, cy < origin + extent else { return nil }
            let u = min(max((cx - origin) / extent * side, inset), side - inset)
            let v = min(max((cy - origin) / extent * side, inset), side - inset)
            let a = sample(lower, u, v)
            let b = sample(upper, u, v)
            let sum = (a.0 + (b.0 - a.0) * fraction, a.1 + (b.1 - a.1) * fraction, a.2 + (b.2 - a.2) * fraction, a.3 + (b.3 - a.3) * fraction)
            let rest = 1 - sum.3
            return RGBA8(byte(sum.0 + lin(grey.r) * rest), byte(sum.1 + lin(grey.g) * rest), byte(sum.2 + lin(grey.b) * rest), 255)
        }
    }

    /// The premultiplied levels of the sprite `loadSprite` loads, as its page holds them.
    static func spriteLevels(color: RGBA8) throws -> [PixelImage] {
        try MipChain.build(try TextureFixtures.premultiplied(try TextureFixtures.square(color: color)), levels: 4)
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

    // MARK: E-ALPHA-1 at a fractional level of detail (HE-61)

    /// 0.37x is 1.434 halvings: 43% of the way from level 1 to level 2.
    static let minified: Float = 0.37

    @Test(.requiresGPU) func `E-ALPHA-1 minified sprites equal the analytic trilinear composite`() async throws {
        let lod = Self.levelOfDetail(side: 64, scale: Self.minified, levels: 4)
        #expect(abs(lod - 1.4344) < 0.0001)
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for (id, color) in [("white", RGBA8.white), ("red", .red)] {
                try await Self.loadSprite(renderer, TextureID(id), color: color)
                let levels = try Self.spriteLevels(color: color)
                for offset in Self.offsets {
                    let frame = Self.spriteFrame(TextureID(id), offset: offset, scale: Self.minified)
                    // The frame asks for the fraction, not a whole level.
                    let plan = try renderer.plan(frame, target: Self.target)
                    guard case .texture(_, let draw) = try #require(plan.draws.first).source else {
                        Issue.record("not a textured draw")
                        continue
                    }
                    #expect(abs(Double(draw.lod) - lod) < 0.0001)
                    let image = try renderer.render(frame, target: Self.target)
                    let expected = try Self.composite(levels, offset: offset, scale: Self.minified)
                    #expect(Self.largestDifference(image, expected) <= 2, "\(id) offset \(offset) \(restrictions): \(Self.largestDifference(image, expected))")
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-ALPHA-1 control a level of detail without its fraction misses the minified composite`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        for (id, color) in [("white", RGBA8.white), ("red", .red)] {
            try await Self.loadSprite(renderer, TextureID(id), color: color)
            let levels = try Self.spriteLevels(color: color)
            for offset in Self.offsets {
                let image = try renderer.render(Self.spriteFrame(TextureID(id), offset: offset, scale: Self.minified), target: Self.target)
                // The reference read at level 1 alone, and at level 2 alone: the render is neither.
                let floored = try Self.composite(levels, offset: offset, scale: Self.minified) { $0.rounded(.down) }
                let raised = try Self.composite(levels, offset: offset, scale: Self.minified) { $0.rounded(.up) }
                #expect(Self.largestDifference(image, floored) > 2 && Self.largestDifference(image, raised) > 2, "\(id) offset \(offset)")
                // A nearest read takes one whole level and one texel of it: it misses the composite.
                let whole = try renderer.render(Self.spriteFrame(TextureID(id), offset: offset, scale: Self.minified, sampling: .nearest), target: Self.target)
                let expected = try Self.composite(levels, offset: offset, scale: Self.minified)
                #expect(Self.largestDifference(whole, expected) > 2 && Self.largestDifference(image, expected) <= 2, "\(id) offset \(offset)")
            }
        }
        // A known pixel of the white sprite. (13, 19) reads the page 14.86 texels from its left edge: left of the
        // square's first texel in level 1 (nothing), and 0.216 into level 2's texel of three quarters coverage.
        // Level 1 alone leaves the background; the blend is 0.434 of level 2's 0.162.
        let levels = try Self.spriteLevels(color: .white)
        let expected = try #require(try Self.composite(levels, offset: 0, scale: Self.minified)[13, 19])
        let floored = try #require(try Self.composite(levels, offset: 0, scale: Self.minified) { $0.rounded(.down) }[13, 19])
        #expect(expected == RGBA8(142, 142, 142) && floored == Self.grey)
        let pixel = try #require(try renderer.render(Self.spriteFrame("white", offset: 0, scale: Self.minified), target: Self.target)[13, 19])
        #expect(abs(Int(pixel.r) - 142) <= 2 && pixel.g == pixel.r && pixel.b == pixel.r)
    }

    @Test(.requiresGPU) func `E-ALPHA-1 the minified reference at whole levels and at the last level`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        try await Self.loadSprite(renderer, "white", color: .white)
        let levels = try Self.spriteLevels(color: .white)
        // Exactly one level (no fraction to mix), past the chain (the last level), and no minification at all.
        for (scale, lod) in [(Float(0.5), 1.0), (0.25, 2.0), (0.125, 3.0), (0.05, 3.0), (1, 0.0)] {
            #expect(Self.levelOfDetail(side: 64, scale: scale, levels: 4) == lod)
            for offset in Self.offsets {
                let image = try renderer.render(Self.spriteFrame("white", offset: offset, scale: scale), target: Self.target)
                let expected = try Self.composite(levels, offset: offset, scale: scale)
                #expect(Self.largestDifference(image, expected) <= 2, "scale \(scale) offset \(offset): \(Self.largestDifference(image, expected))")
                // At a whole level the level below and the level above are the same read.
                #expect(try Self.composite(levels, offset: offset, scale: scale) { $0.rounded(.down) } == expected)
            }
        }
        // The reference is the texels at scale 1: the square, exactly.
        let square = try expectedImage(width: Self.size, height: Self.size, clear: Self.grey) { x, y in
            (25..<55).contains(x) && (25..<55).contains(y) ? .white : nil
        }
        #expect(try Self.composite(levels, offset: 0, scale: 1) == square)
        // A chain of one level reads level 0 at any scale.
        #expect(Self.levelOfDetail(side: 64, scale: 0.37, levels: 1) == 0)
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
        // Each sampling on each layout: the list is the one that carries the pass count, so linear in the single
        // pass, which other tests of this row draw, is drawn here once more.
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            try await Self.loadSprite(renderer, "white", color: .white)
            try await Self.loadSprite(renderer, "red", color: .red)
            for sampling in Sampling.allCases {
                for scale in Self.scales {
                    for offset in Self.offsets {
                        let white = try renderer.render(Self.spriteFrame("white", offset: offset, scale: scale, sampling: sampling), target: Self.target)
                        #expect(Self.deficit(white, below: Self.grey) <= 1, "\(sampling) \(restrictions) \(scale) \(offset)")
                        let red = try renderer.render(Self.spriteFrame("red", offset: offset, scale: scale, sampling: sampling), target: Self.target)
                        #expect(Self.redCheck(red).passes, "\(sampling) \(restrictions) \(scale) \(offset)")
                        #expect(renderer.counters.renderPasses == passCount, "\(sampling) \(restrictions)")
                    }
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
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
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
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let rings = try await Self.rings(renderer, building: .white, background: .black, Self.shipped)
            #expect(rings.count == 3 && rings.allSatisfy(\.passes), "\(rings)")
        }
    }

    @Test(.requiresGPU) func `E-ALPHA-3 a black building on white is halo-free at mips 1 to 3`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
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
                // Any colour at any alpha is a straight texel; as a premultiplied one it is held to its coverage.
                let any = color(&random)
                let flats = [(any, TextureAlpha.straight), (Self.premultiplied(any, space), .premultiplied)]
                for (flat, alpha) in flats {
                    let constant = try MipChain.build(
                        try PixelImage(width: width, height: height, filledWith: flat), levels: levels, filter: filter, colorSpace: space, alpha: alpha)
                    #expect(constant.count == levels)
                    for (level, image) in constant.enumerated() {
                        let size = TextureContainer.levelSize(width: width, height: height, level: level)
                        #expect(image == (try PixelImage(width: size.width, height: size.height, filledWith: flat)), "\(flat) \(alpha) \(space)")
                    }
                }
                // Premultiplied in, premultiplied out: after quantisation no channel of any texel of any level is
                // brighter than white is at that texel's coverage, so a texel without coverage is clear.
                let straight = try Self.sparse(width: width, height: height, faint: round % 4 < 2, &random)
                let page = try TextureFixtures.image(width: width, height: height) { x, y in
                    Self.premultiplied(straight[x, y] ?? .clear, space)
                }
                let chain = try MipChain.build(page, levels: levels, filter: filter, colorSpace: space)
                #expect(chain.count == levels && Self.overCap(chain, space) == 0, "round \(round) \(space)")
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

    // MARK: E-ALPHA-3, colour within coverage after quantisation (HE-61)

    /// `color` read as a straight texel, as the premultiplied texel of a page in `space`: multiplied in linear
    /// light, which for a linear page is the bytes themselves.
    static func premultiplied(_ color: RGBA8, _ space: TextureColorSpace) -> RGBA8 {
        guard space == .linear else { return color.premultiplied() }
        func channel(_ value: UInt8) -> UInt8 { UInt8((Int(value) * Int(color.a) + 127) / 255) }
        return RGBA8(channel(color.r), channel(color.g), channel(color.b), color.a)
    }

    /// The brightest byte a colour channel of a premultiplied texel can hold at coverage `alpha`: white there.
    static func cap(_ alpha: UInt8, _ space: TextureColorSpace) -> UInt8 {
        space == .sRGB ? byte(Double(alpha) / 255) : alpha
    }

    /// How many texels of `chain` hold a channel brighter than their coverage allows.
    static func overCap(_ chain: [PixelImage], _ space: TextureColorSpace) -> Int {
        var count = 0
        for image in chain {
            for pixel in 0..<image.pixelCount {
                let i = pixel * 4
                let limit = cap(image.bytes[i + 3], space)
                if image.bytes[i] > limit || image.bytes[i + 1] > limit || image.bytes[i + 2] > limit {
                    count += 1
                }
            }
        }
        return count
    }

    /// Straight texels. `faint`: mostly clear, a quarter of them white at a coverage of 1 to 3 in 255, the texels
    /// whose mips round to no coverage. Otherwise any colour at any alpha.
    static func sparse(width: Int, height: Int, faint: Bool, _ random: inout SplitMix64) throws -> PixelImage {
        try TextureFixtures.image(width: width, height: height) { _, _ in
            if faint {
                return Int.random(in: 0..<4, using: &random) == 0 ? RGBA8(255, 255, 255, .random(in: 1...3, using: &random)) : .clear
            }
            return RGBA8(.random(in: 0...255, using: &random), .random(in: 0...255, using: &random), .random(in: 0...255, using: &random), .random(in: 0...255, using: &random))
        }
    }

    /// The ticket's page: one white texel at a coverage of 1/255 beside three clear ones.
    static func faintPage() throws -> PixelImage {
        let faint = RGBA8(255, 255, 255, 1).premultiplied()
        #expect(faint == RGBA8(13, 13, 13, 1))
        return try TextureFixtures.image(width: 2, height: 2) { x, y in x == 0 && y == 0 ? faint : .clear }
    }

    @Test func `E-ALPHA-3 a mip texel that rounds to no coverage carries no colour`() throws {
        let page = try Self.faintPage()
        for filter in [MipChain.Filter.box, .wide] {
            let chain = try MipChain.build(page, levels: 2, filter: filter)
            // A quarter of 1/255 rounds to no coverage, and a quarter of that light to byte 3: it is dropped.
            #expect(chain.count == 2 && chain[0] == page && chain[1][0, 0] == .clear, "\(filter)")
            #expect(try MipChain.build(page, levels: 2, filter: filter, alpha: .premultiplied) == chain)
        }
        // The same on a linear page, whose bytes are light: colour comes down to the coverage byte.
        let bright = try PixelImage(width: 2, height: 2, filledWith: RGBA8(10, 7, 3, 4))
        #expect(try MipChain.build(bright, levels: 2, colorSpace: .linear)[1][0, 0] == RGBA8(4, 4, 3, 4))
        let lit = try PixelImage(width: 2, height: 2, filledWith: RGBA8(200, 100, 0, 0))
        #expect(try MipChain.build(lit, levels: 2, colorSpace: .linear)[1][0, 0] == .clear)
        #expect(try MipChain.build(lit, levels: 2, colorSpace: .sRGB)[1][0, 0] == .clear)
        // The page as it ships holds the clamped chain; a page left straight holds the plain average, whose
        // colour is a straight colour and no light (a quarter of white, at a coverage that rounds to none).
        let straight = try TextureFixtures.image(width: 2, height: 2) { x, y in x == 0 && y == 0 ? RGBA8(255, 255, 255, 1) : .clear }
        func level1(_ file: Data) throws -> [UInt8] {
            let container = try TextureContainer(data: file)
            #expect(container.levelCount == 2)
            return Array(container.data[container.levels[1]])
        }
        #expect(try level1(try TextureFixtures.alphaPage(straight, levels: 2)) == [0, 0, 0, 0])
        #expect(try level1(try TextureFixtures.alphaPage(straight, levels: 2, flag: .straight, premultiply: false)) == [137, 137, 137, 0])
    }

    @Test func `E-ALPHA-3 control mips quantised without the clamp carry light at no coverage`() throws {
        // A straight page is averaged and left: the same texels then keep light their coverage rounds away.
        let page = try Self.faintPage()
        for filter in [MipChain.Filter.box, .wide] {
            let unclamped = try MipChain.build(page, levels: 2, filter: filter, alpha: .straight)
            #expect(unclamped[1][0, 0] == RGBA8(3, 3, 3, 0), "\(filter)")
            #expect(Self.overCap(unclamped, .sRGB) == 1)
            #expect(Self.overCap(try MipChain.build(page, levels: 2, filter: filter), .sRGB) == 0)
        }
        // And the property's own pages break its bound without the clamp, and hold it with.
        var random = SplitMix64(seed: 0x4845_0361)
        var over = 0
        for _ in 0..<1000 {
            let width = Int.random(in: 2...9, using: &random)
            let height = Int.random(in: 2...9, using: &random)
            let levels = TextureContainer.maximumLevelCount(width: width, height: height)
            let page = try TextureFixtures.premultiplied(try Self.sparse(width: width, height: height, faint: true, &random))
            over += Self.overCap(try MipChain.build(page, levels: levels, alpha: .straight), .sRGB)
            #expect(Self.overCap(try MipChain.build(page, levels: levels), .sRGB) == 0)
        }
        #expect(over > 0)
    }

    @Test func `E-ALPHA-3 the clamp leaves a texel at its cap and full coverage alone`() throws {
        // The cap is what white premultiplies to, at every coverage, in both spaces.
        for value in 0...255 {
            let alpha = UInt8(value)
            #expect(MipChain.cap(coverage: alpha, colorSpace: .sRGB) == RGBA8(255, 255, 255, alpha).premultiplied().r)
            #expect(MipChain.cap(coverage: alpha, colorSpace: .sRGB) == Self.cap(alpha, .sRGB))
            #expect(MipChain.cap(coverage: alpha, colorSpace: .linear) == alpha)
        }
        #expect(MipChain.cap(coverage: 0, colorSpace: .sRGB) == 0 && MipChain.cap(coverage: 1, colorSpace: .sRGB) == 13)
        #expect(MipChain.cap(coverage: 128, colorSpace: .sRGB) == 188 && MipChain.cap(coverage: 255, colorSpace: .sRGB) == 255)
        // Exactly at the cap stays, one above comes down to it, one below stays; per channel.
        let edge = try PixelImage(width: 2, height: 2, filledWith: RGBA8(188, 189, 187, 128))
        #expect(try MipChain.build(edge, levels: 2)[1][0, 0] == RGBA8(188, 188, 187, 128))
        let linear = try PixelImage(width: 2, height: 2, filledWith: RGBA8(128, 129, 127, 128))
        #expect(try MipChain.build(linear, levels: 2, colorSpace: .linear)[1][0, 0] == RGBA8(128, 128, 127, 128))
        // Blue alone over its cap: red and green are not touched by it.
        let blue = try PixelImage(width: 2, height: 2, filledWith: RGBA8(0, 5, 200, 128))
        #expect(try MipChain.build(blue, levels: 2)[1][0, 0] == RGBA8(0, 5, 188, 128))
        // Full coverage caps nothing: an opaque page is the same chain either way.
        var random = SplitMix64(seed: 0x4845_0362)
        let opaque = try TextureFixtures.image(width: 8, height: 8) { _, _ in
            RGBA8(.random(in: 0...255, using: &random), .random(in: 0...255, using: &random), .random(in: 0...255, using: &random), 255)
        }
        for space in TextureColorSpace.allCases {
            #expect(try MipChain.build(opaque, levels: 4, colorSpace: space) == (try MipChain.build(opaque, levels: 4, colorSpace: space, alpha: .straight)))
        }
        // Level 0 is the caller's and is never rewritten, whatever it holds; one level is level 0.
        let one = try PixelImage(width: 1, height: 1, filledWith: RGBA8(200, 200, 200, 0))
        #expect(try MipChain.build(one, levels: 1) == [one])
        #expect(try MipChain.build(one, levels: 0) == [one])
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
