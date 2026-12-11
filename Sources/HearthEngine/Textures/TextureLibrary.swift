import Foundation
import os

/// Where a texture container comes from.
public enum TextureSource: Sendable, Hashable {
    /// A file, read (memory-mapped) off the caller's thread. Only the URL is kept after the load.
    case file(URL)
    /// Bytes the caller already holds. They are dropped once the page is resident; nothing keeps a copy.
    case bytes(Data)
}

/// What the library knows about a loaded texture.
public struct TextureInfo: Sendable, Hashable {
    public let id: TextureID
    public let width: Int
    public let height: Int
    public let levelCount: Int
    public let encoding: TextureEncoding
    public let colorSpace: TextureColorSpace
    public let alpha: TextureAlpha
    public let regions: [String: TextureRegion]
    /// `MTLTexture.allocatedSize` of the page: what the budget counts.
    public let bytes: Int
}

/// The library's accounting (E-MEM-1).
public struct TextureUsage: Sendable, Hashable {
    /// Bytes the budget counts: pages (residents plus pages of loads still uploading) and the tile layers
    /// accounted here (`layerBytes`, E-LAYER-5).
    public let bytes: Int
    /// The part of `bytes` that tile layers hold. Never evicted or purged.
    public let layerBytes: Int
    public let budget: Int
    public let residentCount: Int
    public let pendingCount: Int
}

/// A named group of textures to load before they are needed, with progress (E-TEX-8).
public struct TextureSet: Sendable, Hashable {
    public struct Member: Sendable, Hashable {
        public var id: TextureID
        public var source: TextureSource

        public init(_ id: TextureID, _ source: TextureSource) {
            self.id = id
            self.source = source
        }
    }

    public var name: String
    public var members: [Member]

    public init(name: String, members: [Member]) {
        self.name = name
        self.members = members
    }
}

/// The outcome of a preload: which members are resident when it returns and which failed, by id.
public struct PreloadResult: Sendable, Equatable {
    public let resident: [TextureID]
    public let failures: [TextureID: EngineError]
}

/// How much a memory warning releases.
public enum PurgeLevel: Sendable, Hashable {
    /// Every resident texture a frame has named since it became resident, except those the last frame named.
    /// A texture no frame has named yet is kept: what a preload has loaded stays through a warning that
    /// arrives before the first frame that draws it. A texture loaded again or replaced is such a texture.
    case unused
    /// Every resident texture. The next frame draws placeholders (or nothing) until they are loaded again.
    case all
}

/// The registry of every texture the engine samples (pitfall 1.4): created, accounted, evicted, replaced and
/// released here.
///
/// Loads run off the caller's thread; a frame never waits for one. A texture that is pending, evicted, purged or
/// failed is *non-resident*: frames draw nothing or the caller's placeholder for it (E-TEX-5). `TextureID` is the
/// handle and stays valid across all of that, including `replace` (D20). The library observes no memory
/// notification: on screen `FrameLoop`'s adapter calls `purge` on a warning; offscreen the host does (E-MEM-3).
public final class TextureLibrary: Sendable {
    private struct State: Sendable {
        var registry: TextureRegistry
        var inFlight: [TextureID: (token: UInt64, task: Task<TextureInfo, any Error>)] = [:]
    }

    let backend: any PageBackend
    private let state: OSAllocatedUnfairLock<State>
    /// Told when a load joins one already running, so a test can order itself without sleeping.
    private let onJoin: (@Sendable (TextureID) -> Void)?
    /// Where loads wait while uploads may not be committed (E-LIFE-5). Open unless its keeper closed it
    /// (`setUploads(open:)`) or an upload lost the GPU while it had one.
    let uploads: UploadGate

    private static let log = Logger(subsystem: "HearthEngine", category: "TextureLibrary")

    /// `controls` are the registry's test switches and `uploads` the gate's (`UploadGate(staysOpen:)`): no
    /// product path passes any, so they are the product's.
    init(
        backend: any PageBackend, budget: Int, onJoin: (@Sendable (TextureID) -> Void)? = nil,
        controls: TextureRegistry.Controls = TextureRegistry.Controls(), uploads: UploadGate = UploadGate()
    ) {
        self.backend = backend
        self.onJoin = onJoin
        self.uploads = uploads
        var registry = TextureRegistry(budget: max(0, budget))
        registry.controls = controls
        state = OSAllocatedUnfairLock(initialState: State(registry: registry))
    }

    /// Loads `id` from `source` unless it is resident already, and returns when the page can be drawn. Two loads
    /// of one id share one upload. Throws the container's error, `unreadableAsset`, `texturePageTooLarge`,
    /// `unsupportedTextureEncoding`, `textureOverBudget` or `gpuFailure`; the id then stays known and non-resident.
    ///
    /// In a `FrameLoop`'s library, a load begun while the host is in the background, or whose upload lost the
    /// GPU on the way there, waits and is pending until the host returns, then uploads; it does not fail for
    /// that, and nothing ends the wait but the return or the loop's `invalidate()` (E-LIFE-5, E-LIFE-6).
    /// `replace` waits likewise, the old page drawing meanwhile, and so does `preload`. In any other library
    /// (`OffscreenRenderer.textures`; a loop's after `invalidate()`, or under `HearthHost.HostView`) nothing
    /// waits, and an upload that lost the GPU throws `gpuFailure`.
    @concurrent
    public func load(_ id: TextureID, from source: TextureSource) async throws(EngineError) -> TextureInfo {
        try await run(id, source, kind: .load)
    }

    /// Replaces what `id` holds at the next frame boundary (D20). Frames already pinned keep the old page, which
    /// is released when the last of them finishes; the next frame uses the new one. A failed replacement throws
    /// and keeps the old resource (E-TEX-11). Throws `missingTexture` for an id the library does not know.
    @concurrent
    public func replace(_ id: TextureID, with source: TextureSource) async throws(EngineError) -> TextureInfo {
        try await run(id, source, kind: .replace)
    }

    /// Forgets `id` and releases its page once no frame holds it. An unknown id is ignored; a load still running
    /// for it lands nowhere.
    public func unload(_ id: TextureID) {
        state.withLock { $0.registry.unload(id) }
    }

    /// Loads every member, reporting progress from 0 to 1 (settled members over members; a failed member
    /// settles) and returning once. Members already resident are not uploaded again; a member listed twice is
    /// loaded once.
    @concurrent
    public func preload(_ set: TextureSet, onProgress: @Sendable (Double) -> Void) async -> PreloadResult {
        var seen = Set<TextureID>()
        let members = set.members.filter { seen.insert($0.id).inserted }
        onProgress(0)
        var failures = [TextureID: EngineError]()
        for (index, member) in members.enumerated() {
            do {
                _ = try await load(member.id, from: member.source)
            } catch {
                failures[member.id] = error
            }
            onProgress(Double(index + 1) / Double(members.count))
        }
        if members.isEmpty {
            onProgress(1)
        }
        let resident = state.withLock { state in members.map(\.id).filter { state.registry.resident($0) != nil } }
        return PreloadResult(resident: resident, failures: failures)
    }

    /// Releases resident pages and the back end's caches, and returns the accounted bytes released: 0 when the
    /// level found nothing to release, and the caches are released all the same. Purged textures come back
    /// through `load`.
    @discardableResult
    public func purge(_ level: PurgeLevel) -> Int {
        let released = state.withLock { $0.registry.purge(level == .all ? .all : .unused) }
        backend.purgeCaches()
        return released
    }

    public var usage: TextureUsage {
        state.withLock { state in
            let registry = state.registry
            return TextureUsage(
                bytes: registry.bytes + registry.layerBytes, layerBytes: registry.layerBytes, budget: registry.budget,
                residentCount: registry.residentCount, pendingCount: registry.pendingCount)
        }
    }

    /// Sets what tile layer `layer` holds (E-LAYER-5): the layer calls it when it is made and after every edit.
    func accountLayer(_ layer: ObjectIdentifier, bytes: Int) {
        state.withLock { $0.registry.accountLayer(layer, bytes: bytes) }
    }

    /// Takes a released layer's bytes out of the account.
    func releaseLayer(_ layer: ObjectIdentifier) {
        state.withLock { $0.registry.releaseLayer(layer) }
    }

    /// The info of `id` while it is resident.
    public func info(_ id: TextureID) -> TextureInfo? {
        state.withLock { $0.registry.resident(id)?.info }
    }

    // MARK: Frames

    /// The table a frame reads. Records nothing and publishes nothing: what the frame used is known only once
    /// its plan is built, and is recorded then (`recordUse`).
    func pin() -> TextureTable {
        state.withLock { $0.registry.table }
    }

    /// Records the slots of `table` a planned frame named, for LRU order and `purge(.unused)`: the last frame's
    /// set, and that their ids have been named.
    func recordUse(_ used: SlotSet, of table: TextureTable) {
        state.withLock { $0.registry.recordUse(used, of: table) }
    }

    /// The ids the budget evicted since the last call, in name order, each handed out once; an id whose load or
    /// replace has started since, or that was unloaded, is left out (E-MEM-7). The frame loop asks before each
    /// frame it draws and reports them; offscreen nothing asks, and the host reads `info(_:)`.
    func takeEvictions() -> [TextureID] {
        state.withLock { $0.registry.takeEvictions() }
    }

    /// How many tables were published (a probe: an idle frame publishes none).
    var publishes: Int { state.withLock { $0.registry.publishes } }

    /// A copy of the registry, for tests.
    var registry: TextureRegistry { state.withLock { $0.registry } }

    // MARK: Loading

    private func locked<T: Sendable>(_ body: @Sendable (inout State) throws(EngineError) -> T) throws(EngineError) -> T {
        let result: Result<T, EngineError> = state.withLock { state in
            Result { () throws(EngineError) -> T in try body(&state) }
        }
        return try result.get()
    }

    private func run(_ id: TextureID, _ source: TextureSource, kind: TextureRegistry.Kind) async throws(EngineError) -> TextureInfo {
        let url: URL? = if case .file(let url) = source { url } else { nil }
        enum Next: Sendable {
            case done(TextureInfo)
            case started(Task<TextureInfo, any Error>)
            case joined(Task<TextureInfo, any Error>)
        }
        let next = try locked { state throws(EngineError) -> Next in
            func start(_ token: UInt64) -> Next {
                let task = Task<TextureInfo, any Error> { try await self.perform(id, source, token: token) }
                state.inFlight[id] = (token, task)
                return .started(task)
            }
            switch try state.registry.begin(id, sourceURL: url, kind: kind) {
            case .resident(let info):
                return .done(info)
            case .pending(let token):
                if let running = state.inFlight[id], running.token == token {
                    return .joined(running.task)
                }
                // Pending through a synchronous install (no task to join) or a load an install superseded: a
                // load of its own, which supersedes that one.
                return start(state.registry.restart(id, sourceURL: url))
            case .start(let token):
                return start(token)
            }
        }
        let task: Task<TextureInfo, any Error>
        switch next {
        case .done(let info):
            return info
        case .started(let started):
            task = started
        case .joined(let joined):
            onJoin?(id)
            task = joined
        }
        do {
            return try await task.value
        } catch let error as EngineError {
            throw error
        } catch {
            throw .gpuFailure("load of '\(id.name)': \(error)")  // cov:allow - perform throws only EngineError
        }
    }

    private func perform(_ id: TextureID, _ source: TextureSource, token: UInt64) async throws(EngineError) -> TextureInfo {
        defer {
            state.withLock { state in
                if state.inFlight[id]?.token == token {
                    state.inFlight[id] = nil
                }
            }
        }
        do {
            let container = try TextureContainer(data: try TextureLibrary.read(source))
            let page = try makePage(for: container)
            let info = TextureLibrary.makeInfo(id, container, page)
            guard try locked({ (state) throws(EngineError) -> Bool in try state.registry.admit(id, token: token, bytes: page.allocatedSize) }) else {
                return info
            }
            try await upload(container, to: page, for: id)
            let resident = ResidentTexture(page: page, info: info)
            _ = state.withLock { $0.registry.complete(id, token: token, resident) }
            return info
        } catch {
            state.withLock { $0.registry.fail(id, token: token, error) }
            throw error
        }
    }

    /// Opens or closes the gate uploads wait at (E-LIFE-5), and makes the caller its keeper. The frame loop is
    /// the one caller: from its start, closed while its host is in a background that forbids GPU work and open
    /// otherwise. A library nobody called this on (offscreen, described), or whose keeper left
    /// (`leaveUploads(forGood:)`), has a gate without a keeper, which never closes. Loads waiting at a closed gate are pending and hold their page, no staging buffer. One
    /// that is unloaded or superseded meanwhile keeps waiting, its page counted in `usage.bytes`, and is dropped
    /// by the registry's token check once the gate opened and its upload ran.
    func setUploads(open: Bool) {
        uploads.set(open: open)
    }

    /// The gate's keeper steps back: every waiting load goes on, and the library is one without a loop, whose
    /// gate nothing closes, until `setUploads(open:)` is called again or, when `forGood`
    /// (`FrameLoop.invalidate()`), for ever.
    func leaveUploads(forGood: Bool) {
        uploads.leave(forGood: forGood)
    }

    /// Uploads `container` into `page` once uploads may be committed, and again when the upload lost the GPU
    /// (E-LIFE-6): the loss closes the gate for the opening it was committed in, so the repeat waits for the
    /// host's return. A loss reported after the host came back closes nothing and is repeated at once. A
    /// load attempts at most once per opening of the gate, so nothing spins. On a gate without a keeper nobody
    /// would end the wait: the loss is thrown, the `gpuFailure` it was before there was a gate.
    private func upload(_ container: TextureContainer, to page: any TexturePage, for id: TextureID) async throws(EngineError) {
        var opening = await uploads.waitUntilOpen()
        while case .lostGPU(let failure, let unrepeated) = try await backend.upload(container, to: page) {
            guard uploads.revoke(passedAt: opening) else {
                throw unrepeated
            }
            TextureLibrary.log.warning("upload of '\(id.name, privacy: .public)' lost the GPU (\(String(describing: failure), privacy: .public)); it is repeated")
            opening = await uploads.waitUntilOpen()
        }
    }

    /// The synchronous path of `OffscreenRenderer.setTexture(_:image:)`: the same page, accounting and staging
    /// upload as a file, blocking the caller. It never waits at the upload gate: offscreen has no lifecycle.
    func install(_ id: TextureID, _ container: TextureContainer) throws(EngineError) {
        guard case .start(let token) = try locked({ (state) throws(EngineError) -> TextureRegistry.Begin in try state.registry.begin(id, sourceURL: nil, kind: .install) }) else {
            // cov:allow - install always starts
            return
        }
        do {
            let page = try makePage(for: container)
            // A load, replace or unload of the shared library may supersede the install while it makes its page:
            // that call wins, and the install's page is dropped unaccounted.
            guard try locked({ (state) throws(EngineError) -> Bool in try state.registry.admit(id, token: token, bytes: page.allocatedSize) }) else {
                return
            }
            try backend.uploadAndWait(container, to: page)
            _ = state.withLock { $0.registry.complete(id, token: token, ResidentTexture(page: page, info: TextureLibrary.makeInfo(id, container, page))) }
        } catch {
            state.withLock { $0.registry.fail(id, token: token, error) }
            throw error
        }
    }

    private func makePage(for container: TextureContainer) throws(EngineError) -> any TexturePage {
        if container.encoding == .astc4x4, !backend.supportsASTC {
            throw .unsupportedTextureEncoding(.astc4x4)
        }
        return try backend.makePage(TexturePolicy.page(for: container))
    }

    private static func read(_ source: TextureSource) throws(EngineError) -> Data {
        switch source {
        case .bytes(let data):
            return data
        case .file(let url):
            do {
                return try Data(contentsOf: url, options: .mappedIfSafe)
            } catch {
                throw .unreadableAsset("\(url.path): \(error.localizedDescription)")
            }
        }
    }

    private static func makeInfo(_ id: TextureID, _ container: TextureContainer, _ page: any TexturePage) -> TextureInfo {
        TextureInfo(
            id: id, width: container.width, height: container.height, levelCount: page.levelCount,
            encoding: container.encoding, colorSpace: container.colorSpace, alpha: container.alpha,
            regions: container.regions, bytes: page.allocatedSize)
    }
}
