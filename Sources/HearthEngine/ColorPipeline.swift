import Foundation

/// The sRGB transfer functions (IEC 61966-2-1) in their exact piecewise form.
///
/// Every 8-bit colour the engine takes or returns is sRGB-encoded and premultiplied in linear light:
/// `rgb = encoded(linear rgb * alpha)`. The scene is composited in linear light (Decisions D1, provisional) and
/// encoded once, by the final stage.
public enum SRGB {
    /// Linear light of an encoded value. Input is clamped to `0...1`; NaN reads as 0.
    public static func linear(fromEncoded value: Float) -> Float {
        let c = clamped(value)
        return c <= 0.04045 ? c / 12.92 : Float(pow((Double(c) + 0.055) / 1.055, 2.4))
    }

    /// The encoded value of linear light. Input is clamped to `0...1`; NaN reads as 0.
    public static func encoded(fromLinear value: Float) -> Float {
        let c = clamped(value)
        return c <= 0.0031308 ? c * 12.92 : Float(1.055 * pow(Double(c), 1 / 2.4) - 0.055)
    }

    /// Linear light of an 8-bit encoded value.
    public static func linear(fromByte value: UInt8) -> Float {
        table[Int(value)]
    }

    /// The nearest 8-bit encoded value of linear light.
    public static func byte(fromLinear value: Float) -> UInt8 {
        UInt8((encoded(fromLinear: value) * 255).rounded())
    }

    private static let table: [Float] = (0..<256).map { linear(fromEncoded: Float($0) / 255) }

    private static func clamped(_ value: Float) -> Float {
        // NaN fails the comparison and reads as 0.
        value >= 0 ? min(value, 1) : 0
    }
}

extension RGBA8 {
    /// `self` read as a straight sRGB colour with coverage `a`, in the form the engine composites: each channel
    /// decoded, multiplied by alpha in linear light and encoded again. Multiplying the encoded bytes instead
    /// darkens every partly transparent colour (`research/engine-pitfalls.md` 2.9).
    public func premultiplied() -> RGBA8 {
        let alpha = Float(a) / 255
        func channel(_ value: UInt8) -> UInt8 {
            SRGB.byte(fromLinear: SRGB.linear(fromByte: value) * alpha)
        }
        return RGBA8(channel(r), channel(g), channel(b), a)
    }
}

/// What the final stage does to the scene's linear light before it is written to the target.
enum OutputTransfer: UInt32, Sendable, Hashable {
    /// Written as it is. Only a negative control asks for it today; it is also what D1-B would use.
    case identity = 0
    /// Encoded with the sRGB transfer function.
    case sRGB = 1
}

/// Where the compositing space of Decisions D1 lives, with `TexturePolicy.sampling` (the page half).
///
/// Provisional (owner, 2026-11-26) until D1 is decided: linear light. A colour enters the scene as premultiplied
/// linear light and the final stage encodes it. The Blender oracle (E-COL-5) measures both spaces and decides
/// nothing. Should D1 be decided the other way, the change in the engine is this type and
/// `TexturePolicy.sampling`: no decode here, no `_srgb` page formats there, `output = .identity`.
enum ColorPipeline {
    /// The transfer the final stage applies.
    static let output = OutputTransfer.sRGB

    /// An 8-bit colour as the scene holds it: rgb decoded to linear light, alpha as coverage. The colour is
    /// premultiplied already (in linear light), so nothing is multiplied here.
    static func sceneColor(_ color: RGBA8) -> SIMD4<Float> {
        SIMD4(
            SRGB.linear(fromByte: color.r), SRGB.linear(fromByte: color.g), SRGB.linear(fromByte: color.b),
            Float(color.a) / 255)
    }
}
