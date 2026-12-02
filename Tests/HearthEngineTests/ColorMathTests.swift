import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// The colour maths of the pipeline, without a GPU: transfer functions, the scene's colour, premultiplication.
@Suite struct ColorMathTests {
    /// The sRGB functions in `Double`, written out here so the engine's are checked against something else.
    static func decode(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    static func encode(_ l: Double) -> Double {
        l <= 0.0031308 ? l * 12.92 : 1.055 * pow(l, 1 / 2.4) - 0.055
    }

    static func encodedByte(_ linear: Double) -> Int {
        Int((encode(min(1, max(0, linear))) * 255).rounded())
    }

    // MARK: E-COL-1, the transfer functions

    @Test func `E-COL-1 sRGB transfer functions round-trip every 8-bit value and are monotonic`() {
        for value in 0...255 {
            let byte = UInt8(value)
            let linear = SRGB.linear(fromByte: byte)
            #expect(SRGB.byte(fromLinear: linear) == byte)
            #expect(abs(Double(linear) - Self.decode(Double(value) / 255)) < 1e-6)
            #expect(linear == SRGB.linear(fromEncoded: Float(value) / 255))
            if value > 0 {
                #expect(linear > SRGB.linear(fromByte: UInt8(value - 1)))
            }
        }
        #expect(SRGB.linear(fromByte: 0) == 0 && SRGB.linear(fromByte: 255) == 1)
        #expect(SRGB.byte(fromLinear: 0.5) == 188)
        #expect(SRGB.byte(fromLinear: 0) == 0 && SRGB.byte(fromLinear: 1) == 255)

        var random = SplitMix64(seed: 0x4845_0301)
        var values = (0..<4096).map { _ in Float.random(in: 0...1, using: &random) }
        values.sort()
        for (low, high) in zip(values, values.dropFirst()) {
            #expect(SRGB.encoded(fromLinear: low) <= SRGB.encoded(fromLinear: high))
            #expect(SRGB.linear(fromEncoded: low) <= SRGB.linear(fromEncoded: high))
        }
        for value in values {
            #expect(abs(Double(SRGB.encoded(fromLinear: value)) - Self.encode(Double(value))) < 1e-6)
            #expect(abs(Double(SRGB.linear(fromEncoded: value)) - Self.decode(Double(value))) < 1e-6)
            #expect(abs(SRGB.linear(fromEncoded: SRGB.encoded(fromLinear: value)) - value) < 1e-5)
        }
    }

    @Test func `E-COL-1 the transfer functions are continuous at their breakpoints and clamp what is out of range`() {
        // Either side of each breakpoint is the same value to within a float step: both branches meet there.
        #expect(abs(SRGB.encoded(fromLinear: 0.0031308) - SRGB.encoded(fromLinear: Float(0.0031308).nextUp)) < 1e-6)
        #expect(abs(SRGB.linear(fromEncoded: 0.04045) - SRGB.linear(fromEncoded: Float(0.04045).nextUp)) < 1e-7)
        #expect(abs(Double(SRGB.encoded(fromLinear: 0.0031308)) - 0.0031308 * 12.92) < 1e-6)
        #expect(abs(Double(SRGB.linear(fromEncoded: 0.04045)) - 0.04045 / 12.92) < 1e-7)
        // The linear segment below, the power segment above.
        #expect(abs(Double(SRGB.encoded(fromLinear: 0.001)) - 0.001 * 12.92) < 1e-8)
        #expect(abs(Double(SRGB.linear(fromEncoded: 0.02)) - 0.02 / 12.92) < 1e-8)
        #expect(abs(Double(SRGB.encoded(fromLinear: 0.01)) - (1.055 * pow(0.01, 1 / 2.4) - 0.055)) < 1e-6)
        #expect(abs(Double(SRGB.linear(fromEncoded: 0.1)) - pow((0.1 + 0.055) / 1.055, 2.4)) < 1e-7)
        for function in [SRGB.linear(fromEncoded:), SRGB.encoded(fromLinear:)] {
            #expect(function(0) == 0 && function(1) == 1)
            #expect(function(-0.5) == 0 && function(-.infinity) == 0 && function(.nan) == 0)
            #expect(function(1.5) == 1 && function(.infinity) == 1)
        }
    }

    @Test func `E-COL-1 a solid colour enters the scene decoded with its alpha untouched`() {
        #expect(ColorPipeline.sceneColor(.clear) == SIMD4<Float>(0, 0, 0, 0))
        #expect(ColorPipeline.sceneColor(RGBA8(255, 255, 255, 255)) == SIMD4<Float>(1, 1, 1, 1))
        // Each channel from its own byte: a swapped or shared channel shows here.
        let mixed = ColorPipeline.sceneColor(RGBA8(255, 128, 0, 64))
        #expect(mixed.x == 1 && abs(mixed.y - 0.21586) < 1e-4 && mixed.z == 0 && mixed.w == 64.0 / 255)
        var random = SplitMix64(seed: 0x4845_0302)
        for _ in 0..<2000 {
            let color = RGBA8(.random(in: 0...255, using: &random), .random(in: 0...255, using: &random), .random(in: 0...255, using: &random), .random(in: 0...255, using: &random))
            let scene = ColorPipeline.sceneColor(color)
            #expect(abs(Double(scene.x) - Self.decode(Double(color.r) / 255)) < 1e-6)
            #expect(abs(Double(scene.y) - Self.decode(Double(color.g) / 255)) < 1e-6)
            #expect(abs(Double(scene.z) - Self.decode(Double(color.b) / 255)) < 1e-6)
            #expect(scene.w == Float(color.a) / 255)
        }
    }

    @Test func `E-COL-1 a frame plan carries the sRGB output transfer unless a control turns it off`() throws {
        #expect(ColorPipeline.output == .sRGB)
        #expect(OutputTransfer.sRGB.rawValue == 1 && OutputTransfer.identity.rawValue == 0)
        let target = RenderTarget(width: 2, height: 2)
        let table = TextureTable.testing(resident: ["t": (1, 1)])
        #expect(try FramePlan(frame: FrameDescription(), target: target, options: RenderOptions(), table: table).output == .sRGB)
        var options = RenderOptions()
        options.controls.outputEncode = false
        #expect(try FramePlan(frame: FrameDescription(), target: target, options: options, table: table).output == .identity)
    }

    // MARK: E-COL-2, the colour difference

    /// The test pairs published with the formula (Sharma, Wu, Dalal 2005): L, a, b twice, then the difference.
    static let referencePairs: [[Double]] = [
        [50, 2.6772, -79.7751, 50, 0, -82.7485, 2.0425], [50, 3.1571, -77.2803, 50, 0, -82.7485, 2.8615],
        [50, 2.8361, -74.02, 50, 0, -82.7485, 3.4412], [50, -1.3802, -84.2814, 50, 0, -82.7485, 1],
        [50, -1.1848, -84.8006, 50, 0, -82.7485, 1], [50, -0.9009, -85.5211, 50, 0, -82.7485, 1],
        [50, 0, 0, 50, -1, 2, 2.3669], [50, -1, 2, 50, 0, 0, 2.3669],
        [50, 2.49, -0.001, 50, -2.49, 0.0009, 7.1792], [50, 2.49, -0.001, 50, -2.49, 0.001, 7.1792],
        [50, 2.49, -0.001, 50, -2.49, 0.0011, 7.2195], [50, 2.49, -0.001, 50, -2.49, 0.0012, 7.2195],
        [50, -0.001, 2.49, 50, 0.0009, -2.49, 4.8045], [50, -0.001, 2.49, 50, 0.001, -2.49, 4.8045],
        [50, -0.001, 2.49, 50, 0.0011, -2.49, 4.7461], [50, 2.5, 0, 50, 0, -2.5, 4.3065],
        [50, 2.5, 0, 73, 25, -18, 27.1492], [50, 2.5, 0, 61, -5, 29, 22.8977],
        [50, 2.5, 0, 56, -27, -3, 31.903], [50, 2.5, 0, 58, 24, 15, 19.4535],
        [50, 2.5, 0, 50, 3.1736, 0.5854, 1], [50, 2.5, 0, 50, 3.2972, 0, 1],
        [50, 2.5, 0, 50, 1.8634, 0.5757, 1], [50, 2.5, 0, 50, 3.2592, 0.335, 1],
        [60.2574, -34.0099, 36.2677, 60.4626, -34.1751, 39.4387, 1.2644],
        [63.0109, -31.0961, -5.8663, 62.8187, -29.7946, -4.0864, 1.263],
        [61.2901, 3.7196, -5.3901, 61.4292, 2.248, -4.962, 1.8731],
        [35.0831, -44.1164, 3.7933, 35.0232, -40.0716, 1.5901, 1.8645],
        [22.7233, 20.0904, -46.694, 23.0331, 14.973, -42.5619, 2.0373],
        [36.4612, 47.858, 18.3852, 36.2715, 50.5065, 21.2231, 1.4146],
        [90.8027, -2.0831, 1.441, 91.1528, -1.6435, 0.0447, 1.4441],
        [90.9257, -0.5406, -0.9208, 88.6381, -0.8985, -0.7239, 1.5381],
        [6.7747, -0.2908, -2.4247, 5.8714, -0.0985, -2.2286, 0.6377],
        [2.0776, 0.0795, -1.135, 0.9033, -0.0636, -0.5514, 0.9082],
    ]

    @Test func `E-COL-2 deltaE2000 equals the published reference pairs`() {
        for (index, row) in Self.referencePairs.enumerated() {
            let first = DeltaE2000.Lab(l: row[0], a: row[1], b: row[2])
            let second = DeltaE2000.Lab(l: row[3], a: row[4], b: row[5])
            #expect(abs(DeltaE2000.difference(first, second) - row[6]) < 1e-4, "pair \(index + 1)")
            #expect(abs(DeltaE2000.difference(second, first) - row[6]) < 1e-4, "pair \(index + 1) reversed")
        }
        // sRGB bytes to L*a*b*: white is (100, 0, 0), black (0, 0, 0), a mid grey has no chroma.
        let white = DeltaE2000.lab(.white)
        #expect(abs(white.l - 100) < 1e-9 && abs(white.a) < 1e-9 && abs(white.b) < 1e-9)
        let black = DeltaE2000.lab(.black)
        #expect(abs(black.l) < 1e-9 && abs(black.a) < 1e-9 && abs(black.b) < 1e-9)
        let grey = DeltaE2000.lab(RGBA8(119, 119, 119))
        #expect(abs(grey.l - 50) < 0.5 && abs(grey.a) < 1e-9 && abs(grey.b) < 1e-9)
        let red = DeltaE2000.lab(.red)
        #expect(abs(red.l - 53.24) < 0.01 && abs(red.a - 80.09) < 0.01 && abs(red.b - 67.20) < 0.01)
        // One step of one channel is far below 1; black to white is 100.
        #expect(DeltaE2000.difference(RGBA8(120, 120, 120), RGBA8(121, 120, 120)) < 1)
        #expect(abs(DeltaE2000.difference(.black, .white) - 100) < 1e-6)
    }

    @Test func `E-COL-2 deltaE2000 refuses images of different sizes`() throws {
        let small = try PixelImage(width: 2, height: 3, filledWith: .red)
        #expect(throws: GoldenError.sizeMismatch(actualWidth: 2, actualHeight: 3, expectedWidth: 3, expectedHeight: 2)) {
            try DeltaE2000.compare(small, try PixelImage(width: 3, height: 2, filledWith: .red))
        }
        #expect(throws: GoldenError.sizeMismatch(actualWidth: 2, actualHeight: 3, expectedWidth: 2, expectedHeight: 4)) {
            try DeltaE2000.compare(small, try PixelImage(width: 2, height: 4, filledWith: .red))
        }
        // Equal images differ by nothing; one changed pixel is found, with its position.
        #expect(try DeltaE2000.compare(small, small) == DeltaE2000.Result(maximum: 0, mean: 0, worstX: 0, worstY: 0))
        var changed = small
        changed.set(x: 0, y: 1, to: RGBA8(250, 0, 0))
        changed.set(x: 1, y: 2, to: .green)
        let result = try DeltaE2000.compare(changed, small)
        let pair = DeltaE2000.difference(.green, .red)
        let slight = DeltaE2000.difference(RGBA8(250, 0, 0), .red)
        #expect(result.maximum == pair && result.worstX == 1 && result.worstY == 2)
        #expect(abs(result.mean - (pair + slight) / 6) < 1e-12 && slight > 0 && slight < pair)
        // Alpha is not colour.
        var faded = small
        faded.set(x: 1, y: 1, to: RGBA8(255, 0, 0, 3))
        #expect(try DeltaE2000.compare(faded, small).maximum == 0)
        // A difference in any one channel is seen.
        for other in [RGBA8(254, 0, 0), RGBA8(255, 1, 0), RGBA8(255, 0, 1)] {
            var one = small
            one.set(x: 0, y: 0, to: other)
            #expect(try DeltaE2000.compare(one, small).maximum > 0)
        }
    }

    @Test func `E-COL-2 deltaE2000 is zero on equal colours, symmetric and never negative`() {
        var random = SplitMix64(seed: 0x4845_0304)
        for _ in 0..<2000 {
            let a = RGBA8(.random(in: 0...255, using: &random), .random(in: 0...255, using: &random), .random(in: 0...255, using: &random))
            let b = RGBA8(.random(in: 0...255, using: &random), .random(in: 0...255, using: &random), .random(in: 0...255, using: &random))
            let forward = DeltaE2000.difference(a, b)
            #expect(DeltaE2000.difference(a, a) == 0)
            #expect(forward >= 0 && forward <= 150 && forward.isFinite)
            #expect(abs(forward - DeltaE2000.difference(b, a)) < 1e-9)
            #expect((forward == 0) == (a == b) || forward < 1e-6)
        }
    }

    @Test func `E-COL-2 the swatch chart holds its 272 colours in rows of 16`() throws {
        let swatches = SyntheticCorpus.swatches
        #expect(swatches.count == 272 && swatches.allSatisfy { $0.a == 255 })
        #expect(swatches[0] == RGBA8(115, 82, 68) && swatches[23] == RGBA8(52, 52, 52))
        // The 24 chart patches are data: a sum and a position-weighted sum pin every byte of them.
        let patches = swatches.prefix(24).flatMap { [Int($0.r), Int($0.g), Int($0.b)] }
        #expect(patches.reduce(0, +) == 9101)
        #expect(patches.enumerated().reduce(0) { $0 + ($1.offset + 1) * $1.element } == 335_122)
        #expect(swatches[24] == .black && swatches[25] == RGBA8(0, 0, 51) && swatches[30] == RGBA8(0, 51, 0))
        #expect(swatches[60] == RGBA8(51, 0, 0) && swatches[239] == .white)
        #expect(swatches[240...248].map(\.r) == [0, 1, 2, 3, 4, 5, 6, 7, 8])
        #expect(swatches[249] == RGBA8(16, 16, 16) && swatches[250] == RGBA8(26, 26, 26) && swatches[271] == .white)
        let chart = try SyntheticCorpus.swatchChart(cell: 3)
        #expect(chart.width == 48 && chart.height == 51)
        for (index, color) in swatches.enumerated() {
            let x = index % 16 * 3
            let y = index / 16 * 3
            #expect(chart[x, y] == color && chart[x + 2, y + 2] == color && chart[x + 2, y] == color && chart[x, y + 2] == color)
        }
        #expect(try SyntheticCorpus.swatchChart(cell: 1).bytes == swatches.flatMap { [$0.r, $0.g, $0.b, $0.a] })
        for cell in [0, -1, 16385] {
            #expect(throws: EngineError.self) { try SyntheticCorpus.swatchChart(cell: cell) }
        }
    }

    // MARK: E-ALPHA-2, premultiplication as a value

    @Test func `E-ALPHA-2 premultiplied() keeps alpha, is the identity at 255, clear at 0 and monotonic in alpha`() {
        #expect(RGBA8(255, 255, 255, 128).premultiplied() == RGBA8(188, 188, 188, 128))
        #expect(RGBA8(255, 0, 0, 128).premultiplied() == RGBA8(188, 0, 0, 128))
        #expect(RGBA8(200, 100, 50, 0).premultiplied() == .clear)
        var random = SplitMix64(seed: 0x4845_0303)
        for _ in 0..<2000 {
            let color = RGBA8(.random(in: 0...255, using: &random), .random(in: 0...255, using: &random), .random(in: 0...255, using: &random), .random(in: 0...255, using: &random))
            let result = color.premultiplied()
            #expect(result.a == color.a)
            let alpha = Double(color.a) / 255
            for (straight, multiplied) in [(color.r, result.r), (color.g, result.g), (color.b, result.b)] {
                let expected = Self.encodedByte(Self.decode(Double(straight) / 255) * alpha)
                #expect(abs(Int(multiplied) - expected) <= 1)
                #expect(multiplied <= straight)
            }
            #expect(RGBA8(color.r, color.g, color.b, 255).premultiplied() == RGBA8(color.r, color.g, color.b, 255))
            #expect(RGBA8(color.r, color.g, color.b, 0).premultiplied() == .clear)
            if color.a < 255 {
                let more = RGBA8(color.r, color.g, color.b, color.a + 1).premultiplied()
                #expect(more.r >= result.r && more.g >= result.g && more.b >= result.b)
            }
        }
    }
}
