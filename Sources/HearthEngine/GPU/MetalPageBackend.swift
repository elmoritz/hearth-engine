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
/// generated (E-TEX-2, E-TEX-6, E-TEX-7). A staging buffer is reused only beside an upload in flight and never
/// kept past the last one (`StagingReuse`, E-MEM-5). An upload whose command buffer lost the GPU says so
/// (`UploadOutcome.lostGPU`) and is the library's to repeat or to throw; any other failure is a `gpuFailure`
/// (E-LIFE-6).
final class MetalPageBackend: PageBackend {
    /// Test switches. The defaults are the product.
    struct Controls: Sendable {
        /// Tell the blit each row is four bytes longer than staged: the negative control of E-TEX-6.
        var wrongRowStride = false
        /// Treat every new staging buffer as refused by the device (E-TEX-6's unhappy row).
        var refuseStaging = false
        /// Awaited after the staging copy and before the commit, so a test can hold an upload (E-TEX-5).
        var beforeCommit: (@Sendable () async -> Void)?
        /// Keep the largest staging buffer whatever is in flight, as before HE-69: the negative control of E-MEM-5.
        var keepsIdleStaging = false
        /// What the commit with this number (1 for the first, both upload paths counted together) is reported to
        /// have ended as, instead of how it did end; `nil` leaves it as it ended. The buffer is committed and
        /// runs all the same: a committed blit cannot be made to fail from a test, its report can (E-LIFE-6).
        var completion: (@Sendable (Int) -> CommandBufferOutcome?)?
    }

    let door: TextureDoor
    let census = PageCensus()
    let supportsASTC: Bool
    /// The device's probed texture side (E-API-3). Pages stay within 8192 anyway (D18); a lower limit refuses more.
    let maxTextureSide: Int
    private let queueHandle: MetalHandle<MTLCommandQueue>
    private let controls: Controls
    private let staged = OSAllocatedUnfairLock(initialState: 0)
    private let commits = OSAllocatedUnfairLock(initialState: 0)
    /// The staging buffer kept for the next upload, only while another upload is in flight (E-MEM-5): a burst of
    /// loads does not churn allocations, and nothing is held once the last one ended.
    private let stagingReuse: OSAllocatedUnfairLock<StagingReuse<MetalHandle<MTLBuffer>>>

    init(
        door: TextureDoor, maxTextureSide: Int = PixelImage.maximumDimension, controls: Controls = Controls()
    ) throws(EngineError) {
        self.door = door
        self.maxTextureSide = maxTextureSide
        self.controls = controls
        stagingReuse = OSAllocatedUnfairLock(initialState: StagingReuse(keepsWhenIdle: controls.keepsIdleStaging))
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

    func upload(_ container: TextureContainer, to page: any TexturePage) async throws(EngineError) -> UploadOutcome {
        let (commands, buffer) = try drained { () throws(EngineError) in try begin(container, to: page) }
        if let hold = controls.beforeCommit {
            await hold()
        }
        let commit = countCommit()
        let ended: Ending = await withCheckedContinuation { continuation in
            commands.addCompletedHandler { done in
                continuation.resume(returning: Ending(status: done.status, error: done.error))
            }
            commands.commit()
        }
        // The staging buffer is free again once the blit ran. Returned here, after the continuation, rather than
        // in the completion handler: the handler runs on Metal's thread, ordered by nothing Swift can see.
        finish(buffer)
        guard let failure = reported(ended, commit: commit) else {
            return .completed
        }
        switch failure.kind {
        case .notPermitted, .accessRevoked:
            return .lostGPU(failure.kind, unrepeated: failure.error)
        case .other:
            throw failure.error
        }
    }

    func uploadAndWait(_ container: TextureContainer, to page: any TexturePage) throws(EngineError) {
        try drained { () throws(EngineError) in
            let (commands, buffer) = try begin(container, to: page)
            let commit = countCommit()
            commands.commit()
            commands.waitUntilCompleted()
            finish(buffer)
            if let failure = reported(Ending(status: commands.status, error: commands.error), commit: commit) {
                throw failure.error
            }
        }
    }

    /// How an upload's command buffer ended, and what Metal said of it when it failed.
    struct Ending: Sendable, Equatable {
        var outcome: CommandBufferOutcome
        /// The error as Metal describes it (domain, code, description); `nil` when the buffer gave none.
        var detail: String?

        init(status: MTLCommandBufferStatus, error: (any Error)?) {
            outcome = CommandBufferOutcome(status: status, error: error)
            detail = error.map { "\($0)" }
        }
    }

    /// The failure commit number `commit` is reported with, `nil` for one that completed.
    private func reported(_ ended: Ending, commit: Int) -> (kind: CommandBufferFailure, error: EngineError)? {
        MetalPageBackend.reported(ended, injected: controls.completion?(commit))
    }

    /// The failure a command buffer that `ended` so is reported with, `nil` for none: how it ended, or what
    /// `Controls.completion` said in its place (`injected`). An injected report replaces Metal's words too.
    static func reported(
        _ ended: Ending, injected: CommandBufferOutcome?
    ) -> (kind: CommandBufferFailure, error: EngineError)? {
        guard case .failed(let failure) = injected ?? ended.outcome else { return nil }
        return (failure, failed(failure, detail: injected == nil ? ended.detail : nil))
    }

    /// The number of the commit about to be made: 1 for the first.
    private func countCommit() -> Int {
        commits.withLock {
            $0 += 1
            return $0
        }
    }

    /// Upload command buffers committed so far, on both paths.
    var uploadCommits: Int { commits.withLock { $0 } }

    /// The `gpuFailure` of an upload whose command buffer failed: which failure, then Metal's own words when
    /// there are any.
    static func failed(_ failure: CommandBufferFailure, detail: String?) -> EngineError {
        .gpuFailure("texture upload: the command buffer failed (\(failure))" + (detail.map { ": \($0)" } ?? ""))
    }

    /// Counts an upload in flight and encodes it. The upload is in flight until `finish`, on both upload paths;
    /// one whose encode throws ends here, without a buffer.
    private func begin(
        _ container: TextureContainer, to page: any TexturePage
    ) throws(EngineError) -> (MTLCommandBuffer, MetalHandle<MTLBuffer>) {
        stagingReuse.withLock { $0.begin() }
        do {
            return try encode(container, to: page)
        } catch {
            stagingReuse.withLock { $0.end(returning: nil) }
            throw error
        }
    }

    /// Ends an upload and returns its staging buffer: kept while another upload is in flight, dropped otherwise.
    private func finish(_ buffer: MetalHandle<MTLBuffer>) {
        let length = buffer.object.length
        stagingReuse.withLock { $0.end(returning: (buffer: buffer, length: length)) }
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
        if let idle = stagingReuse.withLock({ $0.take(length: length) }) {
            return idle.object
        }
        let device = door.device
        let refuse = controls.refuseStaging
        let made = try requireGPU("staging buffer") { refuse ? nil : device.makeBuffer(length: length, options: .storageModeShared) }
        stagingReuse.withLock { $0.allocated() }
        return made
    }

    func purgeCaches() {
        stagingReuse.withLock { $0.purge() }
    }

    /// Bytes held by the idle staging buffer: 0 whenever no upload is in flight (E-MEM-5).
    var idleStagingBytes: Int { stagingReuse.withLock { $0.idleBytes } }

    /// Staging buffers made so far; an upload that took the idle one made none.
    var stagingAllocations: Int { stagingReuse.withLock { $0.allocations } }

    /// Uploads that have started and not yet returned their staging buffer.
    var uploadsInFlight: Int { stagingReuse.withLock { $0.inFlight } }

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
