import Foundation
@testable import HearthEngine
import os

/// A page with no GPU behind it.
final class FakePage: TexturePage {
    let allocatedSize: Int
    let levelCount: Int
    let spec: TextureSpec
    private let census: PageCensus

    init(spec: TextureSpec, allocatedSize: Int, census: PageCensus) {
        self.spec = spec
        self.allocatedSize = allocatedSize
        levelCount = spec.levelCount
        self.census = census
        census.created()
    }

    deinit {
        census.released()
    }
}

/// Suspends callers until the test opens it, and lets the test wait until a number of callers arrived.
/// No sleep and no polling: both sides are continuations.
final class Gate: Sendable {
    private struct State {
        var open = false
        var arrivals = 0
        var waiting: [CheckedContinuation<Void, Never>] = []
        var watchers: [(Int, CheckedContinuation<Void, Never>)] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    init() {}

    func pass() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resume: [CheckedContinuation<Void, Never>] = state.withLockUnchecked { state in
                state.arrivals += 1
                let ready = state.watchers.filter { $0.0 <= state.arrivals }.map(\.1)
                state.watchers.removeAll { $0.0 <= state.arrivals }
                if state.open {
                    return ready + [continuation]
                }
                state.waiting.append(continuation)
                return ready
            }
            resume.forEach { $0.resume() }
        }
    }

    /// Counts an arrival without waiting (for synchronous observers).
    func arrive() {
        let ready: [CheckedContinuation<Void, Never>] = state.withLockUnchecked { state in
            state.arrivals += 1
            let ready = state.watchers.filter { $0.0 <= state.arrivals }.map(\.1)
            state.watchers.removeAll { $0.0 <= state.arrivals }
            return ready
        }
        ready.forEach { $0.resume() }
    }

    /// Returns once `count` callers have reached the gate.
    func arrived(_ count: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let now: Bool = state.withLockUnchecked { state in
                if state.arrivals >= count {
                    return true
                }
                state.watchers.append((count, continuation))
                return false
            }
            if now {
                continuation.resume()
            }
        }
    }

    func open() {
        let waiting = state.withLockUnchecked { state in
            state.open = true
            defer { state.waiting = [] }
            return state.waiting
        }
        waiting.forEach { $0.resume() }
    }
}

/// Holds one upload of a `MetalPageBackend` before its commit, in flight, while the others run through: the
/// first to reach `beforeCommit` after `arm()` waits at `gate` (E-MEM-5).
final class UploadHold: Sendable {
    let gate = Gate()
    private let armed = OSAllocatedUnfairLock(initialState: false)

    init() {}

    /// The next upload to reach its commit is held; the ones after it are not.
    func arm() {
        armed.withLock { $0 = true }
    }

    /// What `MetalPageBackend.Controls.beforeCommit` is set to.
    var beforeCommit: @Sendable () async -> Void {
        { [self] in
            let held = armed.withLock { armed -> Bool in
                defer { armed = false }
                return armed
            }
            if held {
                await gate.pass()
            }
        }
    }
}

/// The hand-driven `PageBackend` of the library tests.
final class FakePageBackend: PageBackend {
    struct Upload: Sendable {
        var levels: Int
        var stagedBytes: Int
        var onMainThread: Bool
    }

    struct Behaviour: Sendable {
        var supportsASTC = true
        var refuseAllocation = false
        var failUploads = false
        /// How many of the next asynchronous uploads report the GPU lost (`notPermitted`), counted down as they do.
        var lostUploads = 0
        /// Uploads wait here before they complete.
        var gate: Gate?
        /// The bytes a page "allocates"; by default the sum of its level bytes.
        var allocatedSize: (@Sendable (TextureSpec) -> Int)?
        /// Called after a page is made, before the library admits it.
        var onMakePage: (@Sendable () -> Void)?
    }

    let census = PageCensus()
    private let behaviour: OSAllocatedUnfairLock<Behaviour>
    private let log = OSAllocatedUnfairLock(initialState: (specs: [TextureSpec](), uploads: [Upload](), cachePurges: 0))

    init(_ behaviour: Behaviour = Behaviour()) {
        self.behaviour = OSAllocatedUnfairLock(uncheckedState: behaviour)
    }

    func change(_ body: @Sendable (inout Behaviour) -> Void) {
        behaviour.withLockUnchecked { body(&$0) }
    }

    private var current: Behaviour { behaviour.withLockUnchecked { $0 } }

    var supportsASTC: Bool { current.supportsASTC }
    var specs: [TextureSpec] { log.withLock { $0.specs } }
    var uploads: [Upload] { log.withLock { $0.uploads } }

    func makePage(_ spec: TextureSpec) throws(EngineError) -> any TexturePage {
        try TexturePolicy.audit(spec)
        let behaviour = current
        guard !behaviour.refuseAllocation else { throw .gpuFailure("texture page: the device returned nothing") }
        log.withLock { $0.specs.append(spec) }
        let size = behaviour.allocatedSize?(spec) ?? FakePageBackend.levelBytes(spec)
        let page = FakePage(spec: spec, allocatedSize: size, census: census)
        behaviour.onMakePage?()
        return page
    }

    static func levelBytes(_ spec: TextureSpec) -> Int {
        let encoding: TextureEncoding = switch spec.format {
        case .astc4x4, .astc4x4sRGB: .astc4x4
        default: .rgba8
        }
        return (0..<spec.levelCount).reduce(0) { total, level in
            let size = TextureContainer.levelSize(width: spec.width, height: spec.height, level: level)
            return total + TextureContainer.levelByteCount(width: size.width, height: size.height, encoding: encoding)
        }
    }

    func upload(_ container: TextureContainer, to page: any TexturePage) async throws(EngineError) -> UploadOutcome {
        record(container)
        let behaviour = current
        if let gate = behaviour.gate {
            await gate.pass()
        }
        if current.failUploads {
            throw .gpuFailure("texture upload: refused by the fake")
        }
        let lost = self.behaviour.withLockUnchecked { behaviour -> Bool in
            guard behaviour.lostUploads > 0 else { return false }
            behaviour.lostUploads -= 1
            return true
        }
        return lost ? .lostGPU(.notPermitted, unrepeated: .gpuFailure("texture upload: lost by the fake")) : .completed
    }

    func uploadAndWait(_ container: TextureContainer, to page: any TexturePage) throws(EngineError) {
        record(container)
        if current.failUploads {
            throw .gpuFailure("texture upload: refused by the fake")
        }
    }

    func purgeCaches() {
        log.withLock { $0.cachePurges += 1 }
    }

    var cachePurges: Int { log.withLock { $0.cachePurges } }

    private func record(_ container: TextureContainer) {
        let upload = Upload(
            levels: container.levelCount, stagedBytes: container.levels.reduce(0) { $0 + $1.count },
            onMainThread: Thread.isMainThread)
        log.withLock { $0.uploads.append(upload) }
    }
}

extension TextureLibrary {
    /// A library over a fake back end. `controls` are the registry's switches for a negative control, and
    /// `uploads` the gate its loads wait at (`UploadGate(staysOpen: true)` is E-LIFE-5's control).
    static func fake(
        budget: Int = .max, _ behaviour: FakePageBackend.Behaviour = .init(), joins: Gate? = nil,
        controls: TextureRegistry.Controls = TextureRegistry.Controls(), uploads: UploadGate = UploadGate()
    ) -> (TextureLibrary, FakePageBackend) {
        let backend = FakePageBackend(behaviour)
        var onJoin: (@Sendable (TextureID) -> Void)?
        if let joins {
            onJoin = { _ in joins.arrive() }
        }
        let library = TextureLibrary(backend: backend, budget: budget, onJoin: onJoin, controls: controls, uploads: uploads)
        return (library, backend)
    }

    /// A gate that counts each load that parks at the library's closed upload gate (`arrived(_:)` waits for them).
    func watchUploadWaits() -> Gate {
        let waits = Gate()
        uploads.observeWaits { waits.arrive() }
        return waits
    }
}

extension TextureTable {
    /// A table holding fake residents of the given sizes (one level, linear, premultiplied RGBA8) and known
    /// non-resident ids.
    static func testing(
        resident: [TextureID: (width: Int, height: Int)] = [:], regions: [TextureID: [TextureRegion]] = [:],
        nonResident: [TextureID] = [], levels: Int = 1, alpha: TextureAlpha = .premultiplied
    ) -> TextureTable {
        let census = PageCensus()
        var entries = [TextureID: TextureRegistry.Entry]()
        for (id, size) in resident {
            let spec = TextureSpec(
                purpose: .page, format: .rgba8, width: size.width, height: size.height, levelCount: levels,
                usage: .shaderRead, storage: .private)
            let page = FakePage(spec: spec, allocatedSize: FakePageBackend.levelBytes(spec), census: census)
            let info = TextureInfo(
                id: id, width: size.width, height: size.height, levelCount: levels, encoding: .rgba8,
                colorSpace: .linear, alpha: alpha,
                regions: Dictionary(uniqueKeysWithValues: (regions[id] ?? []).map { ($0.name, $0) }),
                bytes: page.allocatedSize)
            entries[id] = TextureRegistry.Entry(
                state: .resident(ResidentTexture(page: page, info: info)), token: 0, lastUse: 0, sourceURL: nil)
        }
        for id in nonResident {
            entries[id] = TextureRegistry.Entry(state: .pending, token: 0, lastUse: 0, sourceURL: nil)
        }
        return TextureTable(entries: entries)
    }
}
