import Metal
import os

/// The one place the engine creates a texture (lint `texture-create`). Every spec is audited first, and what
/// the device actually made is logged, so E-TEX-7 and E-TEX-9 hold for every created texture.
final class TextureDoor: Sendable {
    /// What one creation produced, read from the texture itself.
    struct Created: Sendable, Hashable {
        var spec: TextureSpec
        var mipmapLevelCount: Int
        var usage: MTLTextureUsage.RawValue
        var storageMode: MTLStorageMode.RawValue
        var width: Int
        var height: Int
    }

    /// How many creations the log keeps by default (the newest).
    static let logCapacity = 4096

    private let handle: MetalHandle<MTLDevice>
    /// A ring of the newest creations: `next` is where the next one goes once the ring is full, so a creation
    /// costs O(1) however long the log.
    private let log = OSAllocatedUnfairLock(initialState: (entries: [Created](), next: 0))
    private let capacity: Int

    var device: MTLDevice { handle.object }

    init(device: MTLDevice, logCapacity: Int = TextureDoor.logCapacity) {
        handle = MetalHandle(device)
        capacity = max(1, logCapacity)
    }

    func make(_ spec: TextureSpec, label: String) throws(EngineError) -> MTLTexture {
        try TexturePolicy.audit(spec)
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type2D
        descriptor.pixelFormat = spec.format.metal
        descriptor.width = spec.width
        descriptor.height = spec.height
        descriptor.mipmapLevelCount = spec.levelCount
        descriptor.usage = spec.usage.metal
        descriptor.storageMode = spec.storage.metal
        let device = self.device
        let texture = try requireGPU(label) { device.makeTexture(descriptor: descriptor) }
        let created = Created(
            spec: spec, mipmapLevelCount: texture.mipmapLevelCount, usage: texture.usage.rawValue,
            storageMode: texture.storageMode.rawValue, width: texture.width, height: texture.height)
        log.withLock { [capacity] log in
            if log.entries.count < capacity {
                log.entries.append(created)
            } else {
                log.entries[log.next] = created
                log.next = (log.next + 1) % capacity
            }
        }
        return texture
    }

    /// The newest creations, oldest first.
    var created: [Created] {
        log.withLock { log in Array(log.entries[log.next...] + log.entries[..<log.next]) }
    }
}

extension TextureUsageFlags {
    /// Only the flags the policy can let through are mapped; the audit has refused every other one already.
    var metal: MTLTextureUsage {
        var usage: MTLTextureUsage = []
        if contains(.shaderRead) {
            usage.insert(.shaderRead)
        }
        if contains(.renderTarget) {
            usage.insert(.renderTarget)
        }
        return usage
    }
}

extension TextureStorage {
    var metal: MTLStorageMode {
        switch self {
        case .private: .private
        case .memoryless: .memoryless
        case .shared: .shared
        }
    }
}

extension TextureSpec.Format {
    var metal: MTLPixelFormat {
        switch self {
        case .rgba8: .rgba8Unorm
        case .rgba8sRGB: .rgba8Unorm_srgb
        case .astc4x4: .astc_4x4_ldr
        case .astc4x4sRGB: .astc_4x4_srgb
        case .target(let format): format.metal
        case .depth32Float: .depth32Float
        }
    }
}
