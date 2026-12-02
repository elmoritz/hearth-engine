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
