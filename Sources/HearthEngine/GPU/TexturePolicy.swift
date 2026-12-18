/// What the engine allows a texture to be, decided before any GPU call (E-TEX-7, E-TEX-9, E-MEM-1).
///
/// Every texture the engine creates is described by a `TextureSpec` and audited here first, so the rules hold
/// for every creation, not only the ones a test looks at. This file is the one place that names the usage flags
/// that would cost lossless compression; it names them to refuse them (lint `texture-usage` exempts it).
enum TexturePolicy {
    /// Usage each purpose may have. Pages are only sampled; render targets are only rendered into; the scene
    /// attachment is rendered into and, in the two-pass layout (D18), sampled by the final stage.
    static let permitted: [TexturePurpose: TextureUsageFlags] = [
        .page: .shaderRead, .renderTarget: .renderTarget, .scene: [.renderTarget, .shaderRead], .depth: .renderTarget,
    ]

    /// Extra usage a purpose is allowed for a stated reason. Empty: nothing in the engine needs one yet.
    static let allowList: [TexturePurpose: TextureUsageFlags] = [:]

    /// Throws `textureDescriptorRefused` for usage outside the purpose's set, storage other than private (or, for
    /// a scene or depth attachment that is never sampled, memoryless), or a level count the size cannot have;
    /// `texturePageTooLarge` for a page side over 8192 (D18) and `invalidTargetSize` for a target, scene or
    /// depth side outside `1...16384` (E-API-3).
    static func audit(
        _ spec: TextureSpec, allowList: [TexturePurpose: TextureUsageFlags] = TexturePolicy.allowList
    ) throws(EngineError) {
        let allowed = (permitted[spec.purpose] ?? []).union(allowList[spec.purpose] ?? [])
        guard !spec.usage.isEmpty, allowed.isSuperset(of: spec.usage) else {
            throw .textureDescriptorRefused("usage \(spec.usage.names) for a \(spec.purpose)")
        }
        let memoryless = (spec.purpose == .scene || spec.purpose == .depth) && spec.usage == .renderTarget
        guard spec.storage == .private || (memoryless && spec.storage == .memoryless) else {
            throw .textureDescriptorRefused("\(spec.storage) storage for a \(spec.purpose)")
        }
        switch spec.purpose {
        case .page:
            let limit = TextureContainer.maximumPageDimension
            guard spec.width >= 1, spec.height >= 1 else {
                throw .textureDescriptorRefused("page \(spec.width)x\(spec.height)")
            }
            guard spec.width <= limit, spec.height <= limit else {
                throw .texturePageTooLarge(width: spec.width, height: spec.height)
            }
        case .renderTarget, .scene, .depth:
            let sides = 1...PixelImage.maximumDimension
            guard sides.contains(spec.width), sides.contains(spec.height) else {
                throw .invalidTargetSize(width: spec.width, height: spec.height)
            }
        }
        let levels = spec.purpose != .page
            ? 1...1 : 1...TextureContainer.maximumLevelCount(width: spec.width, height: spec.height)
        guard levels.contains(spec.levelCount) else {
            throw .textureDescriptorRefused("\(spec.levelCount) levels for a \(spec.width)x\(spec.height) \(spec.purpose)")
        }
    }

    /// The page a container is uploaded into: private, sampled only, the file's own level count.
    static func page(for container: TextureContainer) -> TextureSpec {
        TextureSpec(
            purpose: .page, format: sampling(container.encoding, container.colorSpace, container.alpha).format,
            width: container.width, height: container.height, levelCount: container.levelCount, usage: .shaderRead,
            storage: .private)
    }

    /// The offscreen target of a frame: one level (a mip chain would cost a third more memory and is never
    /// drawn), render target only, private.
    static func target(_ target: RenderTarget) -> TextureSpec {
        TextureSpec(
            purpose: .renderTarget, format: .target(target.format), width: target.width, height: target.height,
            levelCount: 1, usage: .renderTarget, storage: .private)
    }

    /// The scene attachment of a target this size: one level; memoryless and render target only in the single
    /// pass, private and also sampled in the two-pass layout, where the final stage reads it (E-PASS-1).
    static func scene(width: Int, height: Int, layout: PassLayout) -> TextureSpec {
        let usage: TextureUsageFlags
        let storage: TextureStorage
        switch layout {
        case .singlePass:
            usage = .renderTarget
            storage = .memoryless
        case .twoPass:
            usage = [.renderTarget, .shaderRead]
            storage = .private
        }
        return TextureSpec(
            purpose: .scene, format: .target(PassLayout.sceneFormat), width: width, height: height, levelCount: 1,
            usage: usage, storage: storage)
    }

    /// The depth attachment of a target this size (E-ELEV-4, E-PASS-1): one level, render target only, never
    /// stored, in both pass layouts. Memoryless where the device has memoryless storage; private where it has not
    /// (`memoryless` false: the iOS Simulator, read from the environment as `MetalBackend.maxTextureSide` is,
    /// because probing by allocation trips validation).
    static func depth(width: Int, height: Int, memoryless: Bool) -> TextureSpec {
        TextureSpec(
            purpose: .depth, format: PassLayout.depthFormat, width: width, height: height, levelCount: 1,
            usage: .renderTarget, storage: memoryless ? .memoryless : .private)
    }

    /// How a page's flags are honoured on sampling: the page half of the compositing space (`ColorPipeline` is
    /// the other). **Provisional** until D1 is decided (a decision for display values changes this function,
    /// `ColorPipeline` and the goldens that pin them): an sRGB page is created with an `_srgb` format so the GPU
    /// decodes before filtering; a linear page's texels are linear light; a straight page is multiplied by its
    /// alpha after sampling, a premultiplied one never. Texel bytes are never altered at load.
    static func sampling(_ encoding: TextureEncoding, _ colorSpace: TextureColorSpace, _ alpha: TextureAlpha) -> PageSampling {
        let format: TextureSpec.Format
        switch (encoding, colorSpace) {
        case (.rgba8, .linear): format = .rgba8
        case (.rgba8, .sRGB): format = .rgba8sRGB
        case (.astc4x4, .linear): format = .astc4x4
        case (.astc4x4, .sRGB): format = .astc4x4sRGB
        }
        return PageSampling(format: format, multiplyAlpha: alpha == .straight)
    }
}

struct PageSampling: Sendable, Hashable {
    var format: TextureSpec.Format
    var multiplyAlpha: Bool
}

enum TexturePurpose: Sendable, Hashable, CaseIterable {
    case page
    case renderTarget
    /// The attachment quads are composited into before the final stage writes the target.
    case scene
    /// The depth attachment of the pass the scene is drawn in (E-ELEV-4).
    case depth
}

enum TextureStorage: Sendable, Hashable {
    case `private`
    case memoryless
    case shared
}

/// The engine's own spelling of texture usage, so the policy stays free of Metal types.
struct TextureUsageFlags: OptionSet, Sendable, Hashable {
    let rawValue: Int

    static let shaderRead = TextureUsageFlags(rawValue: 1)
    static let renderTarget = TextureUsageFlags(rawValue: 2)
    static let shaderWrite = TextureUsageFlags(rawValue: 4)
    static let pixelFormatView = TextureUsageFlags(rawValue: 8)
    static let unknown = TextureUsageFlags(rawValue: 16)

    var names: String {
        let all: [(TextureUsageFlags, String)] = [
            (.shaderRead, "shaderRead"), (.renderTarget, "renderTarget"), (.shaderWrite, "shaderWrite"),
            (.pixelFormatView, "pixelFormatView"), (.unknown, "unknown"),
        ]
        let present = all.filter { contains($0.0) }.map(\.1)
        return present.isEmpty ? "none" : present.joined(separator: "+")
    }
}

/// Everything about a texture the engine is about to create, before it exists.
struct TextureSpec: Sendable, Hashable {
    enum Format: Sendable, Hashable {
        case rgba8
        case rgba8sRGB
        case astc4x4
        case astc4x4sRGB
        case target(PixelFormat)
        /// 32-bit float depth: the depth attachment's (E-ELEV-4).
        case depth32Float
    }

    var purpose: TexturePurpose
    var format: Format
    var width: Int
    var height: Int
    var levelCount: Int
    var usage: TextureUsageFlags
    var storage: TextureStorage
}
