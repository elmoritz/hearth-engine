import HearthEngine
import HearthHarness
import Testing

/// The synthetic reference composite of E-BLEND: a frame of quads and sprites computed on the CPU in linear light,
/// in `Double`, written out here and taking nothing from the engine's plan, shader or `ColorPipeline`.
///
/// It covers what an analytic expectation can cover exactly: rectangles on whole pixels, colour fills, and a
/// whole texture drawn texel for pixel.
enum SpriteReference {
    /// Premultiplied linear light: r, g, b, coverage.
    typealias Light = SIMD4<Double>

    /// Rec. 709 luminance weights in linear light.
    static let luminance = SIMD3<Double>(0.2126, 0.7152, 0.0722)

    static func decode(_ color: RGBA8) -> Light {
        Light(
            ColorMathTests.decode(Double(color.r) / 255), ColorMathTests.decode(Double(color.g) / 255),
            ColorMathTests.decode(Double(color.b) / 255), Double(color.a) / 255)
    }

    static func encode(_ light: Light) -> RGBA8 {
        RGBA8(
            UInt8(ColorMathTests.encodedByte(light.x)), UInt8(ColorMathTests.encodedByte(light.y)),
            UInt8(ColorMathTests.encodedByte(light.z)), UInt8((min(1, max(0, light.w)) * 255).rounded()))
    }

    static func unit(_ value: Float) -> Double {
        min(1, max(0, Double(value)))
    }

    /// Premultiplied source over.
    static func over(_ source: Light, _ destination: Light) -> Light {
        source + destination * (1 - source.w)
    }

    /// The layers of a sprite, bottom first, with every insert at its slot.
    static func layers(of sprite: Sprite) -> [SpriteLayer] {
        var out = [SpriteLayer]()
        for element in sprite.stack {
            switch element {
            case .layer(let layer):
                out.append(layer)
            case .slot(let name):
                for insert in sprite.inserts where insert.slot == name {
                    out.append(insert.layer)
                }
            }
        }
        return out
    }

    /// What a layer of `sprite` outputs for a source value: kind, fill mode, then tint, alpha and intensity.
    static func shade(_ source: Light, _ layer: SpriteLayer, of sprite: Sprite) -> Light {
        var color = source
        if layer.kind == .glow {
            color.w = 0
        }
        var dim = 0.0
        switch sprite.mode {
        case .plain:
            break
        case .silhouette(let flat):
            color = decode(flat) * color.w
        case .desaturated(let amount, let dimmed):
            let grey = color.x * luminance.x + color.y * luminance.y + color.z * luminance.z
            let t = unit(amount)
            color = Light(color.x + (grey - color.x) * t, color.y + (grey - color.y) * t, color.z + (grey - color.z) * t, color.w)
            dim = unit(dimmed)
        }
        var factor = decode(sprite.tint) * (unit(sprite.alpha) * unit(layer.intensity))
        factor = Light(factor.x * (1 - dim), factor.y * (1 - dim), factor.z * (1 - dim), factor.w)
        return color * factor
    }

    /// The source value of `fill` at pixel (`x`, `y`) of a rectangle, or nil outside it.
    static func source(_ fill: Quad.Fill, _ rect: PixelRect, x: Int, y: Int, textures: [TextureID: PixelImage]) throws -> Light? {
        try #require(rect.x == rect.x.rounded() && rect.y == rect.y.rounded() && rect.width == rect.width.rounded() && rect.height == rect.height.rounded())
        let (left, top) = (Int(rect.x), Int(rect.y))
        guard x >= left, x < left + Int(rect.width), y >= top, y < top + Int(rect.height) else { return nil }
        switch fill {
        case .color(let color):
            return decode(color)
        case .texture(let id):
            let image = try #require(textures[id])
            try #require(image.width == Int(rect.width) && image.height == Int(rect.height))
            return decode(try #require(image[x - left, y - top]))
        case .region:
            Issue.record("the reference covers colours and whole textures only")
            return nil
        }
    }

    static func render(_ frame: FrameDescription, target: RenderTarget, textures: [TextureID: PixelImage] = [:]) throws -> PixelImage {
        var image = try PixelImage(width: target.width, height: target.height, filledWith: .clear)
        for y in 0..<target.height {
            for x in 0..<target.width {
                var pixel = decode(frame.clearColor)
                for quad in frame.quads {
                    guard let source = try source(quad.fill, quad.rect, x: x, y: y, textures: textures) else { continue }
                    pixel = quad.blend == .opaque ? source : over(source, pixel)
                }
                for sprite in frame.sprites {
                    for layer in layers(of: sprite) {
                        guard let source = try source(layer.fill, sprite.rect, x: x, y: y, textures: textures) else { continue }
                        pixel = over(shade(source, layer, of: sprite), pixel)
                    }
                }
                image.set(x: x, y: y, to: encode(pixel))
            }
        }
        return image
    }
}
