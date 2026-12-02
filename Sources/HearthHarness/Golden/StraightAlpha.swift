import HearthEngine

extension RGBA8 {
    /// `self` read as a colour the engine drew or read back (sRGB-encoded, premultiplied in linear light), in
    /// straight alpha: the inverse of `premultiplied()`. Each channel is decoded, divided by alpha in linear light
    /// and encoded again; dividing the encoded bytes would brighten every partly transparent colour.
    ///
    /// For every colour `premultiplied()` produces, premultiplying the result gives that colour back. Straight
    /// alpha cannot hold two things, and both are lost here: the colour of a pixel with alpha 0 (the result is
    /// `.clear`) and light beyond what the alpha covers (a channel brighter than its alpha allows clamps to 255).
    public func unpremultiplied() -> RGBA8 {
        guard a > 0 else { return .clear }
        let alpha = Float(a) / 255
        func channel(_ value: UInt8) -> UInt8 {
            SRGB.byte(fromLinear: SRGB.linear(fromByte: value) / alpha)
        }
        return RGBA8(channel(r), channel(g), channel(b), a)
    }
}

extension PixelImage {
    /// The image in straight alpha, for a file a person opens: PNG is straight alpha and a readback is
    /// premultiplied, so its bytes written as they are show every partly transparent pixel too dark. A view only:
    /// comparisons, hashes and anything stored for a machine keep the premultiplied image.
    public func unpremultiplied() -> PixelImage {
        var view = self
        for y in 0..<height {
            for x in 0..<width {
                if let pixel = self[x, y] {
                    view.set(x: x, y: y, to: pixel.unpremultiplied())
                }
            }
        }
        return view
    }
}
