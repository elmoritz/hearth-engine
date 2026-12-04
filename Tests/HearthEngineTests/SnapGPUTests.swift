import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-QUAL-5 and E-QUAL-6 on a GPU: crisp when the camera has settled, smooth while it pans. The expectations
/// are computed here: the integer-offset render and the texel-for-pixel composite for the first, a bilinear
/// resample on the CPU in linear light for the second.
@Suite struct SnapGPUTests {
    typealias Light = SpriteReference.Light

    // MARK: E-QUAL-5

    static let grey = RGBA8(96, 96, 96)
    static let crispTarget = RenderTarget(width: 176, height: 160)
    /// The catalogue's "≤ 1/255": every channel of every pixel.
    static let oneStep = NearExactTolerance(typicalDelta: 1, typicalPerMille: 1000, maximumDelta: 1)

    /// The 128 x 128 building, straight alpha.
    static func building() throws -> PixelImage {
        try TextureFixtures.building(color: RGBA8(220, 140, 60))
    }

    /// The building one texel per device pixel under `camera`: a world rectangle of 128 device pixels a side,
    /// sampled linearly, over grey.
    static func buildingFrame(_ camera: Camera) -> FrameDescription {
        let side = Float(128 / (camera.scale * camera.pixelsPerPoint))
        let sprite = Sprite(rect: PixelRect(x: 0, y: 0, width: side, height: side), layers: [SpriteLayer(fill: .region("building", "all", .linear))])
        return FrameDescription(clearColor: grey, sprites: [sprite], camera: camera)
    }

    /// The same building with no camera, at a whole pixel.
    static func buildingFrame(atPixel x: Int, _ y: Int) -> FrameDescription {
        let sprite = Sprite(rect: PixelRect(x: Float(x), y: Float(y), width: 128, height: 128), layers: [SpriteLayer(fill: .region("building", "all", .linear))])
        return FrameDescription(clearColor: grey, sprites: [sprite])
    }

    /// The building's texels over grey with its corner at pixel (`x`, `y`), composited here in linear light.
    static func composite(atPixel left: Int, _ top: Int) throws -> PixelImage {
        let texels = try TextureFixtures.premultiplied(try building())
        return try expectedImage(width: crispTarget.width, height: crispTarget.height) { x, y in
            guard let texel = texels[x - left, y - top] else { return grey }
            return SpriteReference.encode(SpriteReference.over(SpriteReference.decode(texel), SpriteReference.decode(grey)))
        }
    }

    /// The nearest whole pixel, written out here: a half goes up.
    static func nearest(_ pixels: Double) -> Int {
        Int((pixels + 0.5).rounded(.down))
    }

    static func crispRenderer() async throws -> OffscreenRenderer {
        let renderer = try await HarnessGPU.makeRenderer()
        _ = try await renderer.textures.load("building", from: .bytes(try TextureFixtures.alphaPage(try building(), levels: 1)))
        return renderer
    }

    @Test(.requiresGPU) func `E-QUAL-5 after settling a 1:1 building equals its integer-offset render`() async throws {
        let renderer = try await Self.crispRenderer()
        var random = SplitMix64(seed: 0xCA15_0002)
        for index in 0..<12 {
            let display = [2.0, 3.0][index % 2]
            // A pan that stopped anywhere: a random fraction of a point on each axis.
            let pan = ViewPoint(x: Double.random(in: 2...12, using: &random), y: Double.random(in: 1...8, using: &random))
            let camera = try Camera(translation: pan, pixelsPerPoint: display)
            let settled = try renderer.render(Self.buildingFrame(camera.settled()), target: Self.crispTarget)
            // Its integer-offset render: the building with no camera at the nearest whole pixel.
            let x = Self.nearest(pan.x * display), y = Self.nearest(pan.y * display)
            let whole = try renderer.render(Self.buildingFrame(atPixel: x, y), target: Self.crispTarget)
            let check = try NearExact.compare(settled, whole, tolerance: Self.oneStep)
            #expect(check.passed, "pan \(pan) at @\(Int(display))x: largest difference \(check.maximumDelta)/255")
            // And both are the texels themselves: at rest a 1:1 sprite samples texel centres.
            let texels = try NearExact.compare(settled, try Self.composite(atPixel: x, y), tolerance: Self.oneStep)
            #expect(texels.passed, "pan \(pan) at @\(Int(display))x: largest difference from the texels \(texels.maximumDelta)/255")
            // The building is there, and the page's clear margin shows the grey under it.
            #expect(settled[x + 64, y + 80] != Self.grey && settled[x + 2, y + 2] == Self.grey)
        }
    }

    @Test(.requiresGPU) func `E-QUAL-5 control a camera left on its fractional pan is not crisp`() async throws {
        let renderer = try await Self.crispRenderer()
        var random = SplitMix64(seed: 0xCA15_0003)
        for index in 0..<6 {
            let display = [2.0, 3.0][index % 2]
            // Between a quarter and three quarters of a device pixel off the grid, on both axes.
            let pixels = (x: Double(Int.random(in: 6...30, using: &random)) + Double.random(in: 0.25...0.75, using: &random), y: Double(Int.random(in: 3...20, using: &random)) + Double.random(in: 0.25...0.75, using: &random))
            let camera = try Camera(translation: ViewPoint(x: pixels.x / display, y: pixels.y / display), pixelsPerPoint: display)
            let whole = try renderer.render(Self.buildingFrame(atPixel: Self.nearest(pixels.x), Self.nearest(pixels.y)), target: Self.crispTarget)
            let unsettled = try renderer.render(Self.buildingFrame(camera), target: Self.crispTarget)
            let control = try GoldenCheck.control(
                unsettled, against: whole, tier: .nearExact(Self.oneStep), breaking: "the camera is drawn at its fractional pan, not settled")
            #expect(control.passed, "\(control.summary)")
            // The control differs from the happy case in the settling alone.
            let settled = try renderer.render(Self.buildingFrame(camera.settled()), target: Self.crispTarget)
            #expect(try NearExact.compare(settled, whole, tolerance: Self.oneStep).passed)
        }
    }

    // MARK: E-QUAL-6

    static let panTarget = RenderTarget(width: 96, height: 40)
    static let stripSize = (width: 200, height: 48)
    static let frames = 120
    /// Where the strip's left edge is at frame 0, in device pixels, and its fixed fractional height.
    static let startPixel = -70.0
    static let liftPixel = -4.3
    /// FLIP's viewing conditions: the catalogue's reference display.
    static let pixelsPerDegree = FLIP.referencePixelsPerDegree

    /// The ground under the pan: a checker of 3-texel blocks in green and blue, hard edges everywhere, and one
    /// soft red dot, the tracked feature, which is the only red in the texture.
    static func strip() throws -> PixelImage {
        try TextureFixtures.image(width: stripSize.width, height: stripSize.height) { x, y in
            let lit = (x / 3 + y / 3) % 2 == 0
            let dx = Double(x) - 99.5, dy = Double(y) - 23.5
            let distance = (dx * dx + dy * dy).squareRoot()
            let dot = distance < 7 ? 0.5 + 0.5 * cos(distance / 7 * Double.pi) : 0
            return RGBA8(UInt8((dot * 255).rounded()), lit ? 255 : 0, lit ? 255 : 0)
        }
    }

    /// The camera of frame `index` of a pan of `step` points per frame at `display` pixels per point.
    static func panCamera(_ index: Int, step: Double = 0.1, display: Double) throws -> Camera {
        try Camera(translation: ViewPoint(x: startPixel / display + Double(index) * step, y: liftPixel / display), pixelsPerPoint: display)
    }

    /// The strip one texel per device pixel under `camera`, opaque, sampled linearly.
    static func panFrame(_ camera: Camera) -> FrameDescription {
        let rect = PixelRect(
            x: 0, y: 0, width: Float(Double(stripSize.width) / camera.pixelsPerPoint), height: Float(Double(stripSize.height) / camera.pixelsPerPoint))
        return FrameDescription(clearColor: .black, quads: [Quad(rect: rect, fill: .region("strip", "all", .linear))], camera: camera)
    }

    /// The reference: `texture` resampled bilinearly in linear light with its corner at the fractional pixel
    /// (`left`, `top`), texel centres at half-integers, clamped to its edge texels. The strip covers the target.
    static func resampled(_ texture: PixelImage, left: Double, top: Double, target: RenderTarget) throws -> PixelImage {
        var light = [[Light]]()
        for y in 0..<texture.height {
            var row = [Light]()
            for x in 0..<texture.width {
                row.append(SpriteReference.decode(try #require(texture[x, y])))
            }
            light.append(row)
        }
        func sample(_ u: Double, _ v: Double) -> Light {
            let x = min(max(u, 0.5), Double(texture.width) - 0.5) - 0.5
            let y = min(max(v, 0.5), Double(texture.height) - 0.5) - 0.5
            let x0 = min(Int(x.rounded(.down)), texture.width - 1), y0 = min(Int(y.rounded(.down)), texture.height - 1)
            let x1 = min(x0 + 1, texture.width - 1), y1 = min(y0 + 1, texture.height - 1)
            let fx = x - Double(x0), fy = y - Double(y0)
            let upper = light[y0][x0] * (1 - fx) + light[y0][x1] * fx
            let lower = light[y1][x0] * (1 - fx) + light[y1][x1] * fx
            return upper * (1 - fy) + lower * fy
        }
        return try expectedImage(width: target.width, height: target.height) { x, y in
            SpriteReference.encode(sample(Double(x) + 0.5 - left, Double(y) + 0.5 - top))
        }
    }

    /// Where the tracked feature is in `image`: the centroid of its red light, in pixels.
    static func feature(in image: PixelImage) throws -> (x: Double, y: Double) {
        var sum = 0.0, sumX = 0.0, sumY = 0.0
        for y in 0..<image.height {
            for x in 0..<image.width {
                let red = SpriteReference.decode(try #require(image[x, y])).x
                sum += red
                sumX += red * (Double(x) + 0.5)
                sumY += red * (Double(y) + 0.5)
            }
        }
        try #require(sum > 0)
        return (sumX / sum, sumY / sum)
    }

    static func variance(_ values: [Double]) -> Double {
        let mean = values.reduce(0, +) / Double(values.count)
        return values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
    }

    static func panRenderer() async throws -> OffscreenRenderer {
        let renderer = try await HarnessGPU.makeRenderer()
        _ = try await renderer.textures.load("strip", from: .bytes(try TextureFixtures.alphaPage(try strip(), levels: 1)))
        return renderer
    }

    @Test(.requiresGPU) func `E-QUAL-6 a pan of 0.1 pt per frame matches the resampled reference in every frame`() async throws {
        let renderer = try await Self.panRenderer()
        let strip = try Self.strip()
        for display in [2.0, 3.0] {
            var worst = 0.0, compared = 0
            for index in 0..<Self.frames {
                let camera = try Self.panCamera(index, display: display)
                let image = try renderer.render(Self.panFrame(camera), target: Self.panTarget)
                let reference = try Self.resampled(
                    strip, left: camera.translation.x * display, top: camera.translation.y * display, target: Self.panTarget)
                let flip = try FLIP.compare(image, reference, pixelsPerDegree: Self.pixelsPerDegree)
                #expect(flip.mean <= 0.02, "frame \(index) at @\(Int(display))x: FLIP mean \(flip.mean)")
                worst = max(worst, flip.mean)
                compared += 1
            }
            // Every frame, the first and the last among them.
            #expect(compared == 120 && worst <= 0.02)
        }
    }

    @Test(.requiresGPU) func `E-QUAL-6 a tracked feature moves monotonically with even steps`() async throws {
        let renderer = try await Self.panRenderer()
        for display in [2.0, 3.0] {
            var positions = [Double]()
            for index in 0..<Self.frames {
                let image = try renderer.render(Self.panFrame(try Self.panCamera(index, display: display)), target: Self.panTarget)
                positions.append(try Self.feature(in: image).x)
            }
            let steps = zip(positions.dropFirst(), positions).map { $0 - $1 }
            #expect(steps.count == 119)
            // Monotonic: it never stands still and never goes back.
            #expect(steps.allSatisfy { $0 > 0 }, "@\(Int(display))x: smallest step \(steps.min() ?? 0)")
            // Even: the variance of the steps, in pixels squared.
            #expect(Self.variance(steps) < 0.05, "@\(Int(display))x: step variance \(Self.variance(steps))")
            // And it is the pan: 0.1 pt per frame, from where the dot starts.
            #expect(abs(positions[0] - (100 + Self.startPixel)) < 0.05)
            #expect(abs(positions[119] - positions[0] - 119 * 0.1 * display) < 0.05)
        }
    }

    @Test(.requiresGPU) func `E-QUAL-6 control a camera snapped while it moves fails the reference`() async throws {
        let renderer = try await Self.panRenderer()
        let strip = try Self.strip()
        let tier = GoldenTier.flip(FLIPThreshold(mean: 0.02, percentile99: 1), pixelsPerDegree: Self.pixelsPerDegree)
        for display in [2.0, 3.0] {
            // The frame whose pan is furthest from a whole pixel.
            let index = try #require((0..<Self.frames).max { a, b in
                func offGrid(_ index: Int) -> Double {
                    let pixels = (Self.startPixel / display + Double(index) * 0.1) * display
                    return abs(pixels - pixels.rounded())
                }
                return offGrid(a) < offGrid(b)
            })
            let camera = try Self.panCamera(index, display: display)
            let reference = try Self.resampled(strip, left: camera.translation.x * display, top: camera.translation.y * display, target: Self.panTarget)
            // Broken: the camera is rounded to a device pixel in every frame of the pan.
            let snapped = try renderer.render(Self.panFrame(camera.settled()), target: Self.panTarget)
            let control = try GoldenCheck.control(snapped, against: reference, tier: tier, breaking: "the camera is snapped to device pixels while it moves")
            #expect(control.passed, "@\(Int(display))x frame \(index): \(control.summary)")
            // The control differs from the happy case in the snapping alone.
            let smooth = try renderer.render(Self.panFrame(camera), target: Self.panTarget)
            #expect(try FLIP.compare(smooth, reference, pixelsPerDegree: Self.pixelsPerDegree).mean <= 0.02)
        }
    }

    @Test(.requiresGPU) func `E-QUAL-6 control a camera snapped while it moves steps unevenly`() async throws {
        let renderer = try await Self.panRenderer()
        for display in [2.0, 3.0] {
            var positions = [Double]()
            for index in 0..<Self.frames {
                let camera = try Self.panCamera(index, display: display).settled()
                positions.append(try Self.feature(in: try renderer.render(Self.panFrame(camera), target: Self.panTarget)).x)
            }
            let steps = zip(positions.dropFirst(), positions).map { $0 - $1 }
            // The judder: whole pixels or nothing, so the feature stands still in most frames.
            #expect(Self.variance(steps) >= 0.05, "@\(Int(display))x: step variance \(Self.variance(steps))")
            #expect(steps.contains { abs($0) < 0.01 } && steps.contains { $0 > 0.9 })
        }
    }

    @Test func `E-QUAL-6 the resampled reference is the texture where the pan is whole`() throws {
        let strip = try Self.strip()
        // On a whole pixel the resample is the texels themselves, moved.
        let whole = try Self.resampled(strip, left: -70, top: -4, target: Self.panTarget)
        for (x, y) in [(0, 0), (95, 39), (30, 19), (47, 20), (12, 33)] {
            #expect(whole[x, y] == strip[x + 70, y + 4], "\(x), \(y)")
        }
        // Half a pixel across a hard edge is the mean of its two texels in linear light: for 0 and 255, 188.
        let half = try Self.resampled(strip, left: -70.5, top: -4, target: Self.panTarget)
        #expect(strip[71, 4]?.g == 255 && strip[72, 4]?.g == 0)
        #expect(half[1, 0]?.g == 188 && half[1, 0]?.b == 188)
        #expect(half != whole)
        // Past its edge the strip repeats its edge texel, as a clamped sampler does.
        let edge = try Self.resampled(strip, left: 3.5, top: 0, target: Self.panTarget)
        #expect(edge[0, 0] == strip[0, 0] && edge[3, 0] == strip[0, 0] && edge[4, 5] != nil)
        // The feature is where the dot is: at texel (100, 24) of the strip, moved by the offset.
        let found = try Self.feature(in: whole)
        #expect(abs(found.x - 30) < 1e-6 && abs(found.y - 20) < 1e-6)
        let moved = try Self.feature(in: try Self.resampled(strip, left: -69.7, top: -4.3, target: Self.panTarget))
        #expect(abs(moved.x - 30.3) < 0.02 && abs(moved.y - 19.7) < 0.02)
        #expect(Self.variance([1, 1, 1]) == 0 && Self.variance([0, 1, 0, 1]) == 0.25)
    }

    @Test(.requiresGPU) func `E-QUAL-6 the first and the last frame, a pan of nothing`() async throws {
        let renderer = try await Self.panRenderer()
        let strip = try Self.strip()
        for display in [2.0, 3.0] {
            // Frame 0 starts on a whole pixel across; frame 119 ends 11.9 pt further.
            let first = try Self.panCamera(0, display: display), last = try Self.panCamera(Self.frames - 1, display: display)
            #expect(abs(first.translation.x * display - Self.startPixel) < 1e-9)
            #expect(abs(last.translation.x - first.translation.x - 11.9) < 1e-9)
            for camera in [first, last] {
                let image = try renderer.render(Self.panFrame(camera), target: Self.panTarget)
                let reference = try Self.resampled(strip, left: camera.translation.x * display, top: camera.translation.y * display, target: Self.panTarget)
                #expect(try FLIP.compare(image, reference, pixelsPerDegree: Self.pixelsPerDegree).mean <= 0.02)
            }
            // A pan of nothing: the same pixels in every frame, and steps of exactly nothing.
            let still = try (0..<5).map { index in
                try renderer.render(Self.panFrame(try Self.panCamera(index, step: 0, display: display)), target: Self.panTarget)
            }
            #expect(still.allSatisfy { $0 == still[0] })
            let positions = try still.map { try Self.feature(in: $0).x }
            #expect(zip(positions.dropFirst(), positions).allSatisfy { $0 - $1 == 0 })
        }
    }
}
