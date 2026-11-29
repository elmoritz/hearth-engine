import Foundation
import Metal
import os

/// A page on a Metal device.
final class MetalPage: TexturePage {
    private let handle: MetalHandle<MTLTexture>
    let allocatedSize: Int
    let levelCount: Int
    private let census: PageCensus

    var texture: MTLTexture { handle.object }

    init(texture: MTLTexture, census: PageCensus) {
        handle = MetalHandle(texture)
        allocatedSize = texture.allocatedSize
        levelCount = texture.mipmapLevelCount
        self.census = census
        census.created()
    }

    deinit {
        census.released()
    }
}

/// Pages on a Metal device: private storage, sampled only, filled by a blit from a shared staging buffer on the
/// loader's own command queue. `replace(region:)` is never used (it writes uncompressed) and mips are never
/// generated (E-TEX-2, E-TEX-6, E-TEX-7).
final class MetalPageBackend: PageBackend {
    /// Test switches. The defaults are the product.
    struct Controls: Sendable {
        /// Tell the blit each row is four bytes longer than staged: the negative control of E-TEX-6.
        var wrongRowStride = false
        /// Treat every new staging buffer as refused by the device (E-TEX-6's unhappy row).
        var refuseStaging = false
        /// Awaited after the staging copy and before the commit, so a test can hold an upload (E-TEX-5).
        var beforeCommit: (@Sendable () async -> Void)?
    }

    let door: TextureDoor
    let census = PageCensus()
    let supportsASTC: Bool
    /// The device's probed texture side (E-API-3). Pages stay within 8192 anyway (D18); a lower limit refuses more.
    let maxTextureSide: Int
    private let queueHandle: MetalHandle<MTLCommandQueue>
    private let controls: Controls
    private let staged = OSAllocatedUnfairLock(initialState: 0)
    /// One staging buffer kept for the next upload (the largest seen), so uploads do not churn allocations.
    private let idleStaging = OSAllocatedUnfairLock<MetalHandle<MTLBuffer>?>(initialState: nil)

    init(
        door: TextureDoor, maxTextureSide: Int = PixelImage.maximumDimension, controls: Controls = Controls()
    ) throws(EngineError) {
        self.door = door
        self.maxTextureSide = maxTextureSide
        self.controls = controls
        let device = door.device
        queueHandle = MetalHandle(try requireGPU("loader command queue") { device.makeCommandQueue() })
        let probe = TextureSpec(
            purpose: .page, format: .astc4x4, width: 4, height: 4, levelCount: 1, usage: .shaderRead, storage: .private)
        supportsASTC = (try? door.make(probe, label: "ASTC probe")) != nil
    }

    private var queue: MTLCommandQueue { queueHandle.object }

    /// Bytes copied through staging buffers so far.
    var stagedBytes: Int { staged.withLock { $0 } }

    /// Throws `textureTooLarge` for a side past a device limit below D18's 8192, before the policy's audit.
    func makePage(_ spec: TextureSpec) throws(EngineError) -> any TexturePage {
        let limit = maxTextureSide
        if limit < TextureContainer.maximumPageDimension, spec.width > limit || spec.height > limit {
            throw .textureTooLarge(width: spec.width, height: spec.height, limit: limit)
        }
        return MetalPage(texture: try door.make(spec, label: "texture page"), census: census)
    }

    func upload(_ container: TextureContainer, to page: any TexturePage) async throws(EngineError) {
        let (commands, staging) = try drained { () throws(EngineError) in try encode(container, to: page) }
        if let hold = controls.beforeCommit {
            await hold()
        }
        let failure: EngineError? = await withCheckedContinuation { continuation in
            commands.addCompletedHandler { done in
                continuation.resume(returning: MetalPageBackend.failure(of: done))
            }
            commands.commit()
        }
        // The staging buffer is free again once the blit ran. Released here, after the continuation, rather than
        // in the completion handler: the handler runs on Metal's thread, ordered by nothing Swift can see.
        releaseStaging(staging)
        if let failure {
            // cov:allow - a committed blit cannot be made to fail from a test
            throw failure
        }
    }

    func uploadAndWait(_ container: TextureContainer, to page: any TexturePage) throws(EngineError) {
        try drained { () throws(EngineError) in
            let (commands, staging) = try encode(container, to: page)
            commands.commit()
            commands.waitUntilCompleted()
            releaseStaging(staging)
            if let failure = MetalPageBackend.failure(of: commands) {
                // cov:allow - a committed blit cannot be made to fail from a test
                throw failure
            }
        }
    }

    private static func failure(of commands: MTLCommandBuffer) -> EngineError? {
        commands.status == .completed
            ? nil : .gpuFailure("texture upload: \(commands.error.map { "\($0)" } ?? "not completed")")
    }

    /// One staging buffer holding every level, one blit per level with that level's own row and image strides.
    private func encode(
        _ container: TextureContainer, to page: any TexturePage
    ) throws(EngineError) -> (MTLCommandBuffer, MetalHandle<MTLBuffer>) {
        guard let page = page as? MetalPage else {
            // cov:allow - every page this back end sees was made by it
            throw .gpuFailure("texture upload: a page of another back end")
        }
        let padding = controls.wrongRowStride ? 4 : 0
        var layout = [(offset: Int, rowBytes: Int, imageBytes: Int, width: Int, height: Int, source: Range<Int>)]()
        var total = 0
        for (level, source) in container.levels.enumerated() {
            let size = TextureContainer.levelSize(width: container.width, height: container.height, level: level)
            let rowBytes = TextureContainer.levelBytesPerRow(width: size.width, encoding: container.encoding)
            let rows = source.count / rowBytes
            layout.append((total, rowBytes + padding, (rowBytes + padding) * rows, size.width, size.height, source))
            total += (rowBytes + padding) * rows
            // Levels are staged contiguously, so the staging copy is one memcpy per level.
        }
        let staging = try acquireStaging(length: max(total, 1))
        let base = staging.contents()
        container.data.withUnsafeBytes { raw in
            guard let file = raw.baseAddress else { return }  // cov:allow - a container's data is never empty
            for entry in layout {
                let from = entry.source.lowerBound - container.data.startIndex
                (base + entry.offset).copyMemory(from: file + from, byteCount: entry.source.count)
            }
        }
        staged.withLock { $0 += container.levels.reduce(0) { $0 + $1.count } }
        let commands = try requireGPU("upload command buffer") { queue.makeCommandBuffer() }
        let blit = try requireGPU("upload blit encoder") { commands.makeBlitCommandEncoder() }
        for (level, entry) in layout.enumerated() {
            blit.copy(
                from: staging, sourceOffset: entry.offset, sourceBytesPerRow: entry.rowBytes,
                sourceBytesPerImage: entry.imageBytes, sourceSize: MTLSize(width: entry.width, height: entry.height, depth: 1),
                to: page.texture, destinationSlice: 0, destinationLevel: level,
                destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        }
        blit.endEncoding()
        return (commands, MetalHandle(staging))
    }

    private func acquireStaging(length: Int) throws(EngineError) -> MTLBuffer {
        if let idle = idleStaging.withLock({ slot -> MetalHandle<MTLBuffer>? in
            guard let buffer = slot, buffer.object.length >= length else { return nil }
            slot = nil
            return buffer
        }) {
            return idle.object
        }
        let device = door.device
        let refuse = controls.refuseStaging
        return try requireGPU("staging buffer") { refuse ? nil : device.makeBuffer(length: length, options: .storageModeShared) }
    }

    func purgeCaches() {
        idleStaging.withLock { $0 = nil }
    }

    /// Bytes held by the idle staging buffer.
    var idleStagingBytes: Int { idleStaging.withLock { $0?.object.length ?? 0 } }

    private func releaseStaging(_ buffer: MetalHandle<MTLBuffer>) {
        idleStaging.withLock { slot in
            if (slot?.object.length ?? 0) < buffer.object.length {
                slot = buffer
            }
        }
    }

    /// The bytes of one level of `page`, read back through a blit: texel rows for RGBA8, block rows for ASTC.
    func readBack(_ page: any TexturePage, level: Int, encoding: TextureEncoding) throws(EngineError) -> [UInt8] {
        try drained { () throws(EngineError) in try readBackLevel(page, level: level, encoding: encoding) }
    }

    private func readBackLevel(_ page: any TexturePage, level: Int, encoding: TextureEncoding) throws(EngineError) -> [UInt8] {
        guard let page = page as? MetalPage else {
            // cov:allow - every page this back end sees was made by it
            throw .gpuFailure("readback: a page of another back end")
        }
        let width = max(1, page.texture.width >> level)
        let height = max(1, page.texture.height >> level)
        let rowBytes = TextureContainer.levelBytesPerRow(width: width, encoding: encoding)
        let count = TextureContainer.levelByteCount(width: width, height: height, encoding: encoding)
        let device = door.device
        let buffer = try requireGPU("readback buffer") { device.makeBuffer(length: count, options: .storageModeShared) }
        let commands = try requireGPU("readback command buffer") { queue.makeCommandBuffer() }
        let blit = try requireGPU("readback blit encoder") { commands.makeBlitCommandEncoder() }
        blit.copy(
            from: page.texture, sourceSlice: 0, sourceLevel: level, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: width, height: height, depth: 1), to: buffer, destinationOffset: 0,
            destinationBytesPerRow: rowBytes, destinationBytesPerImage: count)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        return [UInt8](UnsafeRawBufferPointer(start: buffer.contents(), count: count))
    }
}
