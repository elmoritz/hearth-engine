@testable import HearthEngine
import Testing

/// The descriptor policy every created texture passes (E-TEX-7, E-TEX-9) and the provisional flag mapping (E-TEX-1).
@Suite struct TexturePolicyTests {
    static func page(_ width: Int = 16, _ height: Int = 16, levels: Int = 1, usage: TextureUsageFlags = .shaderRead, storage: TextureStorage = .private) -> TextureSpec {
        TextureSpec(purpose: .page, format: .rgba8, width: width, height: height, levelCount: levels, usage: usage, storage: storage)
    }

    static func target(_ width: Int = 16, _ height: Int = 16, levels: Int = 1, usage: TextureUsageFlags = .renderTarget) -> TextureSpec {
        TextureSpec(purpose: .renderTarget, format: .target(.rgba8Unorm), width: width, height: height, levelCount: levels, usage: usage, storage: .private)
    }

    static func refusal(_ spec: TextureSpec, allowList: [TexturePurpose: TextureUsageFlags] = TexturePolicy.allowList) -> EngineError? {
        do {
            try TexturePolicy.audit(spec, allowList: allowList)
            return nil
        } catch {
            return error
        }
    }

    // MARK: E-TEX-7

    @Test func `E-TEX-7 each forbidden usage is refused`() {
        let forbidden: [(TextureUsageFlags, String)] = [(.unknown, "unknown"), (.shaderWrite, "shaderWrite"), (.pixelFormatView, "pixelFormatView")]
        for (flag, name) in forbidden {
            #expect(Self.refusal(Self.page(usage: flag)) == .textureDescriptorRefused("usage \(name) for a page"))
            #expect(Self.refusal(Self.page(usage: [.shaderRead, flag])) == .textureDescriptorRefused("usage shaderRead+\(name) for a page"))
            #expect(Self.refusal(Self.target(usage: [.renderTarget, flag])) == .textureDescriptorRefused("usage renderTarget+\(name) for a renderTarget"))
        }
        #expect(Self.refusal(Self.page(usage: [])) == .textureDescriptorRefused("usage none for a page"))
        #expect(Self.refusal(Self.page()) == nil)
        #expect(Self.refusal(Self.target()) == nil)
    }

    @Test func `E-TEX-7 a page that is also a render target is refused`() {
        #expect(Self.refusal(Self.page(usage: [.shaderRead, .renderTarget])) == .textureDescriptorRefused("usage shaderRead+renderTarget for a page"))
        #expect(Self.refusal(Self.target(usage: [.renderTarget, .shaderRead])) == .textureDescriptorRefused("usage shaderRead+renderTarget for a renderTarget"))
    }

    @Test func `E-TEX-7 the allow-list is empty and is the only way through`() {
        #expect(TexturePolicy.allowList.isEmpty)
        let writable = Self.page(usage: [.shaderRead, .shaderWrite])
        #expect(Self.refusal(writable, allowList: [.page: .shaderWrite]) == nil)
        #expect(Self.refusal(writable, allowList: [.renderTarget: .shaderWrite]) != nil)
        #expect(Self.refusal(writable) != nil)
    }

    @Test func `E-TEX-7 storage other than private and impossible level counts are refused`() {
        #expect(Self.refusal(Self.page(storage: .shared)) == .textureDescriptorRefused("shared storage for a page"))
        #expect(Self.refusal(Self.page(16, 16, levels: 0)) == .textureDescriptorRefused("0 levels for a 16x16 page"))
        #expect(Self.refusal(Self.page(16, 16, levels: 6)) == .textureDescriptorRefused("6 levels for a 16x16 page"))
        #expect(Self.refusal(Self.page(16, 16, levels: 5)) == nil)
        #expect(Self.refusal(Self.page(0, 4)) == .textureDescriptorRefused("page 0x4"))
        #expect(Self.refusal(Self.page(4, 0)) == .textureDescriptorRefused("page 4x0"))
    }

    static func scene(_ width: Int = 16, _ height: Int = 16, levels: Int = 1, usage: TextureUsageFlags, storage: TextureStorage) -> TextureSpec {
        TextureSpec(purpose: .scene, format: .target(.rgba16Float), width: width, height: height, levelCount: levels, usage: usage, storage: storage)
    }

    @Test func `E-TEX-7 the scene attachment is memoryless only while it is never sampled`() {
        let single = TexturePolicy.scene(width: 5, height: 3, layout: .singlePass)
        let double = TexturePolicy.scene(width: 5, height: 3, layout: .twoPass)
        #expect(single == Self.scene(5, 3, usage: .renderTarget, storage: .memoryless))
        #expect(double == Self.scene(5, 3, usage: [.renderTarget, .shaderRead], storage: .private))
        #expect(Self.refusal(single) == nil && Self.refusal(double) == nil)
        #expect(Self.refusal(Self.scene(usage: .renderTarget, storage: .private)) == nil)
        #expect(Self.refusal(Self.scene(usage: [.renderTarget, .shaderRead], storage: .memoryless)) == .textureDescriptorRefused("memoryless storage for a scene"))
        #expect(Self.refusal(Self.scene(usage: .renderTarget, storage: .shared)) == .textureDescriptorRefused("shared storage for a scene"))
        #expect(Self.refusal(Self.scene(usage: [.renderTarget, .shaderWrite], storage: .private)) == .textureDescriptorRefused("usage renderTarget+shaderWrite for a scene"))
        #expect(Self.refusal(Self.page(storage: .memoryless)) == .textureDescriptorRefused("memoryless storage for a page"))
        #expect(Self.refusal(TextureSpec(purpose: .renderTarget, format: .target(.rgba8Unorm), width: 4, height: 4, levelCount: 1, usage: .renderTarget, storage: .memoryless)) == .textureDescriptorRefused("memoryless storage for a renderTarget"))
        #expect(Self.refusal(Self.scene(levels: 2, usage: .renderTarget, storage: .memoryless)) == .textureDescriptorRefused("2 levels for a 16x16 scene"))
        #expect(Self.refusal(Self.scene(16384, 1, usage: .renderTarget, storage: .memoryless)) == nil)
        #expect(Self.refusal(Self.scene(16385, 1, usage: .renderTarget, storage: .memoryless)) == .invalidTargetSize(width: 16385, height: 1))
        #expect(Self.refusal(Self.scene(1, 0, usage: .renderTarget, storage: .memoryless)) == .invalidTargetSize(width: 1, height: 0))
        #expect([TextureStorage.private, .memoryless, .shared].map(\.metal) == [.private, .memoryless, .shared])
    }

    // MARK: E-TEX-9

    @Test func `E-TEX-9 a render target may still reach 16384`() {
        #expect(Self.refusal(Self.page(8192, 1)) == nil)
        #expect(Self.refusal(Self.page(1, 8192)) == nil)
        #expect(Self.refusal(Self.page(8193, 1)) == .texturePageTooLarge(width: 8193, height: 1))
        #expect(Self.refusal(Self.page(1, 8193)) == .texturePageTooLarge(width: 1, height: 8193))
        #expect(Self.refusal(Self.target(16384, 1)) == nil)
        #expect(Self.refusal(Self.target(1, 16384)) == nil)
        #expect(Self.refusal(Self.target(16385, 1)) == .invalidTargetSize(width: 16385, height: 1))
        #expect(Self.refusal(Self.target(1, 16385)) == .invalidTargetSize(width: 1, height: 16385))
        #expect(Self.refusal(Self.target(0, 1)) == .invalidTargetSize(width: 0, height: 1))
    }

    // MARK: E-MEM-1, the target half

    @Test func `E-MEM-1 an offscreen target has one level, render-target usage and private storage`() {
        let spec = TexturePolicy.target(RenderTarget(width: 640, height: 480, format: .bgra8Unorm))
        #expect(spec == TextureSpec(purpose: .renderTarget, format: .target(.bgra8Unorm), width: 640, height: 480, levelCount: 1, usage: .renderTarget, storage: .private))
        #expect(Self.refusal(Self.target(levels: 2)) == .textureDescriptorRefused("2 levels for a 16x16 renderTarget"))
    }

    // MARK: E-TEX-1, the mapping

    @Test func `E-TEX-1 the flags map to a page format and a multiply`() {
        #expect(TexturePolicy.sampling(.rgba8, .linear, .premultiplied) == PageSampling(format: .rgba8, multiplyAlpha: false))
        #expect(TexturePolicy.sampling(.rgba8, .sRGB, .premultiplied) == PageSampling(format: .rgba8sRGB, multiplyAlpha: false))
        #expect(TexturePolicy.sampling(.astc4x4, .linear, .straight) == PageSampling(format: .astc4x4, multiplyAlpha: true))
        #expect(TexturePolicy.sampling(.astc4x4, .sRGB, .straight) == PageSampling(format: .astc4x4sRGB, multiplyAlpha: true))
        #expect([TextureSpec.Format.rgba8, .rgba8sRGB, .astc4x4, .astc4x4sRGB, .target(.rgba16Float)].map(\.metal) == [.rgba8Unorm, .rgba8Unorm_srgb, .astc_4x4_ldr, .astc_4x4_srgb, .rgba16Float])
        // A page format is not a target format: the public target formats are the three of HE-1.
        #expect(PixelFormat.allCases == [.rgba8Unorm, .bgra8Unorm, .rgba16Float])
        let usage = TextureUsageFlags([.shaderRead, .renderTarget, .shaderWrite]).metal
        #expect(usage == [.shaderRead, .renderTarget])
    }

    @Test func `E-TEX-2 a page keeps the file's level count`() throws {
        let file = try ContainerTests.base().encode()
        let spec = TexturePolicy.page(for: try TextureContainer(data: file))
        // The fixture writer's default page is sRGB since the colour pipeline (E-COL-1); the level count is the point.
        #expect(spec == TextureSpec(purpose: .page, format: .rgba8sRGB, width: 8, height: 8, levelCount: 4, usage: .shaderRead, storage: .private))
    }
}
