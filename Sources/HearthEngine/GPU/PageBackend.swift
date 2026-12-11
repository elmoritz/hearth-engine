import os

/// A texture page on the GPU, as far as anything above the GPU boundary may know it.
protocol TexturePage: AnyObject, Sendable {
    /// Bytes the device allocated for it (`MTLTexture.allocatedSize`), which the budget counts (E-MEM-1).
    var allocatedSize: Int { get }
    var levelCount: Int { get }
}

/// The texture half of the one GPU boundary (invariant 4): create a page, fill it through a staging buffer.
/// `MetalPageBackend` is the conformer; tests drive the library with a fake whose uploads they complete by hand.
protocol PageBackend: Sendable {
    /// Whether the device can create ASTC 4x4 pages, probed by creating one (never by family name, E-API-3).
    var supportsASTC: Bool { get }
    /// Audits `spec` (`TexturePolicy.audit`) and creates the page.
    func makePage(_ spec: TextureSpec) throws(EngineError) -> any TexturePage
    /// Copies every level of `container` into `page` through a staging buffer and a blit, and returns when the
    /// GPU has finished (the fence before first use, E-TEX-6). An upload that lost the GPU returns `.lostGPU`,
    /// for the caller to repeat into the same page or to throw; every other failure throws `gpuFailure`.
    func upload(_ container: TextureContainer, to page: any TexturePage) async throws(EngineError) -> UploadOutcome
    /// The same, blocking the caller: the synchronous `setTexture(_:image:)` path. It has no lifecycle to wait
    /// for, so a lost GPU throws `gpuFailure` like any other failure.
    func uploadAndWait(_ container: TextureContainer, to page: any TexturePage) throws(EngineError)
    /// Releases what the back end keeps only to go faster (a staging buffer kept idle beside an upload in
    /// flight, E-MEM-5). Called by every purge.
    func purgeCaches()
}

/// How an asynchronous upload ended when it did not throw (E-LIFE-6).
enum UploadOutcome: Sendable, Equatable {
    /// The page holds every level.
    case completed
    /// The command buffer failed `notPermitted` or `accessRevoked`: the app lost the GPU (backgrounded, pitfall
    /// 2.14). Nothing is wrong with the page or the texture. A library whose upload gate has a keeper repeats
    /// the upload when it may; one without throws `unrepeated`, the `gpuFailure` the loss is when nobody waits
    /// for the GPU to come back.
    case lostGPU(CommandBufferFailure, unrepeated: EngineError)
}

/// Counts the pages a back end created and how many are still alive, so a leak is a number (E-MEM-2).
final class PageCensus: Sendable {
    private let counts = OSAllocatedUnfairLock(initialState: (created: 0, live: 0))

    func created() {
        counts.withLock {
            $0.created += 1
            $0.live += 1
        }
    }

    func released() {
        counts.withLock { $0.live -= 1 }
    }

    var live: Int { counts.withLock { $0.live } }
    var total: Int { counts.withLock { $0.created } }
}
