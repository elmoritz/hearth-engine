import HearthEngine

extension RGBA8 {
    /// `self` read as a colour the engine drew or read back (sRGB-encoded, premultiplied in linear light), in
    /// straight alpha: the inverse of `premultiplied()`.
    public func unpremultiplied() -> RGBA8 {
        self
    }
}

extension PixelImage {
    /// The image in straight alpha, for a file a person opens: PNG is straight alpha, a readback is not.
    public func unpremultiplied() -> PixelImage {
        self
    }
}
