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
    /// GPU has finished (the fence before first use, E-TEX-6).
    func upload(_ container: TextureContainer, to page: any TexturePage) async throws(EngineError)
    /// The same, blocking the caller: the synchronous `setTexture(_:image:)` path.
    func uploadAndWait(_ container: TextureContainer, to page: any TexturePage) throws(EngineError)
    /// Releases what the back end keeps only to go faster (a staging buffer kept idle beside an upload in
    /// flight, E-MEM-5). Called by every purge.
    func purgeCaches()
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
