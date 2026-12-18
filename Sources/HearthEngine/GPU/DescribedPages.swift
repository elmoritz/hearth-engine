/// A page that is only described: its spec and no texture. What a frame report needs of a texture without a
/// device (its size, levels, regions and flags) comes from the container; the page stands in for the GPU's.
final class DescribedPage: TexturePage {
    let allocatedSize: Int
    let levelCount: Int

    init(spec: TextureSpec) {
        allocatedSize = DescribedPageBackend.levelBytes(spec)
        levelCount = spec.levelCount
    }
}

/// The texture half of the GPU boundary with no GPU behind it (invariant 4): pages are audited and accounted as
/// any others and hold nothing. A library over it can feed a `DrawList` and nothing else: no back end draws from
/// a page that is not its own (`MetalBackend.encode` refuses it with `gpuFailure`).
struct DescribedPageBackend: PageBackend {
    var supportsASTC: Bool { true }

    func makePage(_ spec: TextureSpec) throws(EngineError) -> any TexturePage {
        try TexturePolicy.audit(spec)
        return DescribedPage(spec: spec)
    }

    func upload(_ container: TextureContainer, to page: any TexturePage) async throws(EngineError) -> UploadOutcome {
        .completed
    }

    func uploadAndWait(_ container: TextureContainer, to page: any TexturePage) throws(EngineError) {}

    func purgeCaches() {}

    /// What a described page counts against the budget: the bytes of its levels, since no device says more.
    static func levelBytes(_ spec: TextureSpec) -> Int {
        let encoding: TextureEncoding =
            switch spec.format {
            case .astc4x4, .astc4x4sRGB: .astc4x4
            // A depth texel is four bytes, as an rgba8 one is.
            case .rgba8, .rgba8sRGB, .target, .depth32Float: .rgba8
            }
        return (0..<spec.levelCount).reduce(0) { total, level in
            let size = TextureContainer.levelSize(width: spec.width, height: spec.height, level: level)
            return total + TextureContainer.levelByteCount(width: size.width, height: size.height, encoding: encoding)
        }
    }
}

extension TextureLibrary {
    /// A library with no device: containers are read, audited and accounted as on a GPU, and a frame planned
    /// against it gives the draw list a device would draw (E-RPT-3). `TextureInfo.bytes` is the sum of the
    /// level bytes rather than what a device allocated.
    package static func described(budget: Int = .max) -> TextureLibrary {
        TextureLibrary(backend: DescribedPageBackend(), budget: budget)
    }

    /// Registers `image` under `id` as `OffscreenRenderer.setTexture` does: sRGB, premultiplied, one level.
    package func install(_ id: TextureID, image: PixelImage) throws(EngineError) {
        try install(id, TextureContainer(image: image))
    }
}
