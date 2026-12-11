import Foundation
@testable import HearthEngine
import HearthHarness
import Metal
import QuartzCore
import Testing

/// Texture uploads and the host's lifecycle (E-LIFE-5, E-LIFE-6; HE-71): a load begun in the background waits for
/// the return, and an upload that lost the GPU is repeated. The fake loop and library, then the real submitter.
@MainActor
@Suite struct UploadLifecycleTests {
    typealias Library = TextureLibraryTests

    /// What the registry holds for `id`, as a word.
    static func state(_ textures: TextureLibrary, _ id: TextureID) -> String {
        switch textures.registry.entries[id]?.state {
        case nil: "unknown"
        case .pending: "pending"
        case .resident: "resident"
        case .evicted: "evicted"
        case .failed: "failed"
        }
    }

    /// Starts a load whose end counts at `waits` as a load parking at the upload gate does. A test that waits
    /// for the load to park then goes on either way, and fails on `parked(_:)` when the load ended instead.
    static func start(
        _ textures: TextureLibrary, _ id: TextureID, _ source: TextureSource, _ waits: Gate
    ) -> Task<TextureInfo, any Error> {
        Task {
            defer { waits.arrive() }
            return try await textures.load(id, from: source)
        }
    }

    /// Whether exactly `count` loads wait at the closed gate.
    static func parked(_ textures: TextureLibrary, _ count: Int = 1) -> Bool {
        !textures.uploads.isOpen && textures.uploads.waiting == count
    }

    /// Whether nothing waits and nothing will: asked before a test awaits a load that must not be parked.
    static func flowing(_ textures: TextureLibrary) -> Bool {
        textures.uploads.isOpen && textures.uploads.waiting == 0
    }

    // MARK: E-LIFE-5 on the fake loop

    @Test func `E-LIFE-5 a load begun in the background commits no upload until the app returns`() async throws {
        let rig = LoopRig()
        let textures = rig.loop.textures
        let waits = textures.watchUploadWaits()
        #expect(Self.flowing(textures))
        rig.loop.lifecycle = .background
        let load = Self.start(textures, "a", try Library.flat(.red), waits)
        await waits.arrived(1)
        try #require(Self.parked(textures))
        #expect(rig.submitter.pages.uploads.isEmpty)
        #expect(Self.state(textures, "a") == "pending" && textures.info("a") == nil)
        // The page is made and counted while the load waits; nothing was staged.
        #expect(textures.usage.pendingCount == 1 && textures.usage.residentCount == 0 && textures.usage.bytes == 64)
        #expect(rig.submitter.pages.census.live == 1)
        rig.loop.lifecycle = .active
        try #require(Self.flowing(textures))
        let info = try await load.value
        #expect(rig.submitter.pages.uploads.count == 1)
        #expect(Self.state(textures, "a") == "resident" && textures.info("a") == info && info.id == "a")
        #expect(textures.usage.pendingCount == 0 && textures.usage.residentCount == 1 && textures.usage.bytes == 64)
        #expect(rig.submitter.pages.census.total == 1)
    }

    @Test func `E-LIFE-5 a preload of two members begun in the background uploads both after the return`() async throws {
        let rig = LoopRig()
        let textures = rig.loop.textures
        let waits = textures.watchUploadWaits()
        let progress = Library.Recorder()
        let set = TextureSet(name: "launch", members: [
            TextureSet.Member("m1", try Library.flat(.red)), TextureSet.Member("m2", try Library.flat(.green, 8, 8)),
        ])
        rig.loop.lifecycle = .background
        let preload = Task {
            defer { waits.arrive() }
            return await textures.preload(set) { progress.record($0) }
        }
        await waits.arrived(1)
        try #require(Self.parked(textures))
        #expect(rig.submitter.pages.uploads.isEmpty && progress.all == [0])
        // Members load one after another: the first waits, the second has not begun.
        #expect(Self.state(textures, "m1") == "pending" && Self.state(textures, "m2") == "unknown")
        #expect(textures.usage.pendingCount == 1 && textures.usage.residentCount == 0)
        rig.loop.lifecycle = .active
        try #require(Self.flowing(textures))
        let result = await preload.value
        #expect(result == PreloadResult(resident: ["m1", "m2"], failures: [:]))
        #expect(rig.submitter.pages.uploads.count == 2 && progress.all == [0, 0.5, 1])
        #expect(Self.state(textures, "m1") == "resident" && Self.state(textures, "m2") == "resident")
        #expect(textures.usage.bytes == 64 + 256)
    }

    @Test func `E-LIFE-5 inactive alone commits normally`() async throws {
        let rig = LoopRig()
        let textures = rig.loop.textures
        rig.loop.lifecycle = .inactive
        try #require(Self.flowing(textures))
        _ = try await textures.load("a", from: try Library.flat(.red))
        #expect(rig.submitter.pages.uploads.count == 1 && Self.state(textures, "a") == "resident")
        // And no frame is encoded meanwhile: the two gates are apart (E-LIFE-1).
        rig.loop.setNeedsFrame()
        rig.link.fire()
        #expect(rig.frames == 0)
    }

    @Test func `E-LIFE-5 returning through inactive opens the uploads`() async throws {
        let rig = LoopRig()
        let textures = rig.loop.textures
        let waits = textures.watchUploadWaits()
        rig.loop.lifecycle = .inactive
        rig.loop.lifecycle = .background
        let load = Self.start(textures, "a", try Library.flat(.red), waits)
        await waits.arrived(1)
        try #require(Self.parked(textures))
        // Background again changes nothing.
        rig.loop.lifecycle = .background
        #expect(Self.parked(textures) && rig.submitter.pages.uploads.isEmpty)
        rig.loop.lifecycle = .inactive
        try #require(Self.flowing(textures))
        _ = try await load.value
        #expect(rig.submitter.pages.uploads.count == 1 && Self.state(textures, "a") == "resident")
        rig.loop.lifecycle = .active
        #expect(Self.flowing(textures))
    }

    @Test func `E-LIFE-5 control a gate that never closes commits the background load`() async throws {
        let rig = LoopRig(uploads: UploadGate(staysOpen: true))
        let textures = rig.loop.textures
        let waits = textures.watchUploadWaits()
        rig.loop.lifecycle = .background
        let load = Self.start(textures, "a", try Library.flat(.red), waits)
        await waits.arrived(1)
        // The arrival is the load's end, not a wait: the upload was committed in the background.
        #expect(!Self.parked(textures) && Self.flowing(textures))
        _ = try await load.value
        #expect(rig.submitter.pages.uploads.count == 1 && Self.state(textures, "a") == "resident")
    }

    @Test func `E-LIFE-5 a load that fails after the return throws its own error and a retry succeeds`() async throws {
        let rig = LoopRig()
        let textures = rig.loop.textures
        let waits = textures.watchUploadWaits()
        rig.submitter.pages.change { $0.failUploads = true }
        rig.loop.lifecycle = .background
        let load = Self.start(textures, "a", try Library.flat(.red), waits)
        await waits.arrived(1)
        try #require(Self.parked(textures))
        // Waiting is not failing.
        #expect(Self.state(textures, "a") == "pending")
        rig.loop.lifecycle = .active
        try #require(Self.flowing(textures))
        await #expect(throws: EngineError.gpuFailure("texture upload: refused by the fake")) { _ = try await load.value }
        #expect(Self.state(textures, "a") == "failed" && textures.usage.bytes == 0)
        rig.submitter.pages.change { $0.failUploads = false }
        _ = try await textures.load("a", from: try Library.flat(.red))
        #expect(Self.state(textures, "a") == "resident" && rig.submitter.pages.uploads.count == 2)
    }

    @Test func `E-LIFE-5 an unload while waiting lets the wait end at the return and the load land nowhere`() async throws {
        let rig = LoopRig()
        let textures = rig.loop.textures
        let waits = textures.watchUploadWaits()
        rig.loop.lifecycle = .background
        let load = Self.start(textures, "a", try Library.flat(.red), waits)
        await waits.arrived(1)
        try #require(Self.parked(textures))
        textures.unload("a")
        // Forgotten, but the load itself still waits for the gate, and its page is counted while it lives.
        #expect(Self.state(textures, "a") == "unknown" && textures.usage.pendingCount == 0)
        #expect(textures.usage.bytes == 64 && rig.submitter.pages.census.live == 1)
        #expect(Self.parked(textures) && rig.submitter.pages.uploads.isEmpty)
        rig.loop.lifecycle = .active
        try #require(Self.flowing(textures))
        _ = try await load.value
        // Its upload ran and the registry's token check dropped the result.
        #expect(rig.submitter.pages.uploads.count == 1)
        #expect(Self.state(textures, "a") == "unknown" && textures.info("a") == nil)
        #expect(textures.usage.bytes == 0 && textures.usage.residentCount == 0)
    }

    @Test func `E-LIFE-5 an upload committed before the background is not recalled`() async throws {
        let rig = LoopRig()
        let textures = rig.loop.textures
        let held = Gate()
        rig.submitter.pages.change { $0.gate = held }
        let source = try Library.flat(.red)
        let load = Task { try await textures.load("a", from: source) }
        await held.arrived(1)
        rig.loop.lifecycle = .background
        #expect(rig.submitter.pages.uploads.count == 1 && textures.uploads.waiting == 0)
        held.open()
        // It lands while the host is still away.
        _ = try await load.value
        #expect(rig.loop.lifecycle == .background && Self.state(textures, "a") == "resident")
        #expect(rig.submitter.pages.uploads.count == 1)
    }

    @Test func `E-LIFE-5 three loads waiting all land once after one return, and a second background parks the next`() async throws {
        let rig = LoopRig()
        let textures = rig.loop.textures
        var waits = textures.watchUploadWaits()
        rig.loop.lifecycle = .background
        let source = try Library.flat(.red)
        let loads = ["a", "b", "c"].map { Self.start(textures, TextureID($0), source, waits) }
        await waits.arrived(3)
        try #require(Self.parked(textures, 3))
        #expect(rig.submitter.pages.uploads.isEmpty && textures.usage.pendingCount == 3)
        rig.loop.lifecycle = .active
        try #require(Self.flowing(textures))
        for load in loads {
            _ = try await load.value
        }
        #expect(rig.submitter.pages.uploads.count == 3 && textures.usage.residentCount == 3)
        // Active again and again opens nothing twice; the next background closes for the next load.
        rig.loop.lifecycle = .active
        waits = textures.watchUploadWaits()
        rig.loop.lifecycle = .background
        let fourth = Self.start(textures, "d", source, waits)
        await waits.arrived(1)
        try #require(Self.parked(textures))
        #expect(rig.submitter.pages.uploads.count == 3)
        rig.loop.lifecycle = .active
        try #require(Self.flowing(textures))
        _ = try await fourth.value
        #expect(rig.submitter.pages.uploads.count == 4 && textures.usage.residentCount == 4)
    }

    @Test func `E-LIFE-5 an install over a waiting load is the one resident and the load lands nowhere`() async throws {
        let rig = LoopRig()
        let textures = rig.loop.textures
        let waits = textures.watchUploadWaits()
        rig.loop.lifecycle = .background
        let load = Self.start(textures, "a", try Library.flat(.red), waits)
        await waits.arrived(1)
        try #require(Self.parked(textures))
        // The synchronous install supersedes the waiting load and does not wait itself.
        try textures.install("a", image: try PixelImage(width: 8, height: 8, filledWith: .green))
        let installed = try #require(textures.info("a"))
        #expect(installed.width == 8 && Self.state(textures, "a") == "resident")
        #expect(rig.submitter.pages.uploads.count == 1 && Self.parked(textures))
        // The superseded load still waits, its page counted beside the resident one.
        #expect(textures.usage.bytes == 64 + 256 && textures.usage.residentCount == 1)
        rig.loop.lifecycle = .active
        try #require(Self.flowing(textures))
        _ = try await load.value
        // Its upload ran and was dropped: one resident, the install's, and only that page counted.
        #expect(rig.submitter.pages.uploads.count == 2)
        #expect(textures.info("a") == installed && textures.usage.residentCount == 1 && textures.usage.pendingCount == 0)
        #expect(textures.usage.bytes == 256 && rig.submitter.pages.census.live == 1)
    }

    @Test func `E-LIFE-5 a replace begun in the background keeps the old texture until the return`() async throws {
        let rig = LoopRig()
        let textures = rig.loop.textures
        let waits = textures.watchUploadWaits()
        try #require(Self.flowing(textures))
        let old = try await textures.load("a", from: try Library.flat(.red))
        rig.loop.lifecycle = .background
        let source = try Library.flat(.green, 8, 8)
        let replace = Task {
            defer { waits.arrive() }
            return try await textures.replace("a", with: source)
        }
        await waits.arrived(1)
        try #require(Self.parked(textures))
        // The old page is what frames draw while the new one waits; both are counted.
        #expect(textures.info("a") == old && old.width == 4 && Self.state(textures, "a") == "resident")
        #expect(rig.submitter.pages.uploads.count == 1 && textures.usage.bytes == 64 + 256)
        rig.loop.lifecycle = .active
        try #require(Self.flowing(textures))
        let new = try await replace.value
        #expect(new.width == 8 && textures.info("a") == new && rig.submitter.pages.uploads.count == 2)
        #expect(textures.usage.bytes == 256 && textures.usage.residentCount == 1)
    }

    // MARK: E-LIFE-5 a loop that is invalidated, and one whose background keeps the GPU

    @Test func `E-LIFE-5 a load waiting when the loop is invalidated goes on, and nothing waits on its library again`() async throws {
        let rig = LoopRig()
        let textures = rig.loop.textures
        let waits = textures.watchUploadWaits()
        #expect(textures.uploads.isKept)
        rig.loop.lifecycle = .background
        let load = Self.start(textures, "a", try Library.flat(.red), waits)
        await waits.arrived(1)
        try #require(Self.parked(textures))
        rig.loop.invalidate()
        try #require(Self.flowing(textures))
        _ = try await load.value
        #expect(rig.link.invalidated && rig.submitter.pages.uploads.count == 1 && Self.state(textures, "a") == "resident")
        // The gate is nobody's now: the dead loop's lifecycle no longer moves it, nor does its switch.
        #expect(!textures.uploads.isKept)
        rig.loop.lifecycle = .active
        rig.loop.lifecycle = .background
        rig.loop.uploadsWaitInBackground = false
        rig.loop.uploadsWaitInBackground = true
        try #require(Self.flowing(textures) && !textures.uploads.isKept)
        _ = try await textures.load("b", from: try Library.flat(.red))
        #expect(rig.submitter.pages.uploads.count == 2 && Self.state(textures, "b") == "resident")
        // And a loss there is a failure, as on any library without a loop.
        rig.submitter.pages.change { $0.lostUploads = 1 }
        let lost = Self.start(textures, "c", try Library.flat(.red), waits)
        // The third arrival: the first load parked and ended, and this one ends.
        await waits.arrived(3)
        try #require(Self.flowing(textures))
        await #expect(throws: EngineError.gpuFailure("texture upload: lost by the fake")) { _ = try await lost.value }
        #expect(Self.state(textures, "c") == "failed" && textures.usage.bytes == 128)
        // Invalidating twice is invalidating once.
        rig.loop.invalidate()
        #expect(Self.flowing(textures))
    }

    @Test func `E-LIFE-6 a load waiting after a loss when the loop is invalidated is repeated, and the next loss is thrown`() async throws {
        let rig = LoopRig()
        let textures = rig.loop.textures
        let waits = textures.watchUploadWaits()
        rig.submitter.pages.change { $0.lostUploads = 2 }
        let load = Self.start(textures, "a", try Library.flat(.red), waits)
        await waits.arrived(1)
        try #require(Self.parked(textures))
        #expect(rig.submitter.pages.uploads.count == 1 && Self.state(textures, "a") == "pending")
        rig.loop.invalidate()
        try #require(Self.flowing(textures))
        // Nobody will open the gate again, so the second loss ends the load.
        await #expect(throws: EngineError.gpuFailure("texture upload: lost by the fake")) { _ = try await load.value }
        #expect(rig.submitter.pages.uploads.count == 2 && Self.state(textures, "a") == "failed")
        #expect(Self.flowing(textures) && textures.usage.bytes == 0 && rig.submitter.pages.census.live == 0)
    }

    @Test func `E-LIFE-5 a loop whose background keeps the GPU uploads there and draws no frame`() async throws {
        let rig = LoopRig()
        let textures = rig.loop.textures
        let waits = textures.watchUploadWaits()
        #expect(rig.loop.uploadsWaitInBackground && textures.uploads.isKept)
        rig.loop.uploadsWaitInBackground = false
        #expect(!textures.uploads.isKept)
        rig.loop.lifecycle = .background
        try #require(Self.flowing(textures) && !textures.uploads.isKept)
        _ = try await textures.load("a", from: try Library.flat(.red))
        #expect(rig.submitter.pages.uploads.count == 1 && Self.state(textures, "a") == "resident")
        // Frames stop as in any background (E-LIFE-1).
        rig.loop.setNeedsFrame()
        rig.link.fire()
        #expect(rig.frames == 0)
        // A loss there waits for no return: it is thrown, and the next load succeeds.
        rig.submitter.pages.change { $0.lostUploads = 1 }
        let lost = Self.start(textures, "b", try Library.flat(.red), waits)
        await waits.arrived(1)
        try #require(Self.flowing(textures))
        await #expect(throws: EngineError.gpuFailure("texture upload: lost by the fake")) { _ = try await lost.value }
        _ = try await textures.load("b", from: try Library.flat(.red))
        #expect(Self.state(textures, "b") == "resident" && rig.submitter.pages.uploads.count == 3)
    }

    @Test func `E-LIFE-5 the switch moves the gate at once, both ways`() async throws {
        let rig = LoopRig()
        let textures = rig.loop.textures
        let waits = textures.watchUploadWaits()
        rig.loop.lifecycle = .background
        let load = Self.start(textures, "a", try Library.flat(.red), waits)
        await waits.arrived(1)
        try #require(Self.parked(textures))
        // The host says its background keeps the GPU: the waiting load goes on, still in the background.
        rig.loop.uploadsWaitInBackground = false
        try #require(Self.flowing(textures))
        _ = try await load.value
        #expect(rig.loop.lifecycle == .background && Self.state(textures, "a") == "resident")
        // And takes it back: the loop keeps the gate again, closed, since it is in the background.
        rig.loop.uploadsWaitInBackground = true
        #expect(!textures.uploads.isOpen && textures.uploads.isKept)
        let second = Self.start(textures, "b", try Library.flat(.red), waits)
        // The third arrival: the first load parked and ended, and this one parks.
        await waits.arrived(3)
        try #require(Self.parked(textures))
        rig.loop.lifecycle = .active
        try #require(Self.flowing(textures))
        _ = try await second.value
        #expect(rig.submitter.pages.uploads.count == 2 && textures.uploads.isKept)
    }

    // MARK: E-LIFE-5 on the library alone

    @Test func `E-LIFE-5 a second load of a waiting id joins it and a purge keeps it`() async throws {
        let joins = Gate()
        let (library, backend) = TextureLibrary.fake(joins: joins)
        let waits = library.watchUploadWaits()
        library.setUploads(open: false)
        let source = try Library.flat(.red)
        let first = Self.start(library, "a", source, waits)
        await waits.arrived(1)
        try #require(Self.parked(library))
        let second = Task { try await library.load("a", from: source) }
        await joins.arrived(1)
        // One load waits, with two callers on it. A warning releases nothing of it and it goes on waiting.
        #expect(library.uploads.waiting == 1 && library.usage.pendingCount == 1)
        #expect(library.purge(.all) == 0 && backend.cachePurges == 1)
        #expect(Self.parked(library) && Self.state(library, "a") == "pending" && library.usage.bytes == 64)
        library.setUploads(open: true)
        try #require(Self.flowing(library))
        let infos = [try await first.value, try await second.value]
        #expect(infos[0] == infos[1] && backend.uploads.count == 1 && Self.state(library, "a") == "resident")
    }

    @Test func `E-LIFE-5 setTexture's synchronous install does not wait`() async throws {
        let (library, backend) = TextureLibrary.fake()
        library.setUploads(open: false)
        try library.install("a", image: try PixelImage(width: 4, height: 4, filledWith: .red))
        #expect(Self.state(library, "a") == "resident" && backend.uploads.count == 1)
        #expect(!library.uploads.isOpen && library.uploads.waiting == 0)
        // A library nobody closed is open: offscreen and described pages never wait.
        #expect(Self.flowing(TextureLibrary.fake().0) && Self.flowing(TextureLibrary.described()))
        #expect(!TextureLibrary.fake().0.uploads.isKept && !TextureLibrary.described().uploads.isKept)
    }

    @Test func `E-LIFE-6 a lost upload on a library without a loop throws gpuFailure and closes nothing`() async throws {
        let (library, backend) = TextureLibrary.fake(.init(lostUploads: 1))
        let waits = library.watchUploadWaits()
        let load = Self.start(library, "a", try Library.flat(.red), waits)
        await waits.arrived(1)
        // The arrival is the load's end: nobody keeps this gate, so nothing parked at it.
        try #require(Self.flowing(library))
        await #expect(throws: EngineError.gpuFailure("texture upload: lost by the fake")) { _ = try await load.value }
        #expect(backend.uploads.count == 1 && Self.state(library, "a") == "failed")
        #expect(library.usage.bytes == 0 && backend.census.live == 0)
        _ = try await library.load("a", from: try Library.flat(.red))
        #expect(backend.uploads.count == 2 && Self.state(library, "a") == "resident" && Self.flowing(library))
    }

    @Test func `E-LIFE-6 the message of a failed upload keeps what Metal said`() throws {
        // Metal's code 1 is its internal error; 7 is `notPermitted`.
        let said = NSError(domain: "MTLCommandBufferErrorDomain", code: 1, userInfo: [NSLocalizedDescriptionKey: "Internal Error"])
        let ended = MetalPageBackend.Ending(status: .error, error: said)
        #expect(ended.outcome == .failed(.other(code: 1)))
        let detail = try #require(ended.detail)
        #expect(detail.contains("MTLCommandBufferErrorDomain") && detail.contains("Code=1") && detail.contains("Internal Error"))
        #expect(MetalPageBackend.failed(.other(code: 1), detail: ended.detail)
            == .gpuFailure("texture upload: the command buffer failed (other(code: 1)): \(said)"))
        let refused = NSError(domain: "MTLCommandBufferErrorDomain", code: 7, userInfo: [NSLocalizedDescriptionKey: "Not Permitted"])
        let lost = MetalPageBackend.Ending(status: .error, error: refused)
        #expect(lost.outcome == .failed(.notPermitted) && lost.detail == "\(refused)")
        // As it ended, the report carries Metal's words; an injected report replaces them, and the outcome.
        let asEnded = try #require(MetalPageBackend.reported(ended, injected: nil))
        #expect(asEnded.kind == .other(code: 1))
        #expect(asEnded.error == .gpuFailure("texture upload: the command buffer failed (other(code: 1)): \(said)"))
        let asLost = try #require(MetalPageBackend.reported(lost, injected: nil))
        #expect(asLost.kind == .notPermitted)
        #expect(asLost.error == .gpuFailure("texture upload: the command buffer failed (notPermitted): \(refused)"))
        let replaced = try #require(MetalPageBackend.reported(ended, injected: .failed(.accessRevoked)))
        #expect(replaced.kind == .accessRevoked)
        #expect(replaced.error == .gpuFailure("texture upload: the command buffer failed (accessRevoked)"))
        #expect(MetalPageBackend.reported(ended, injected: .completed) == nil)
        let completed = MetalPageBackend.Ending(status: .completed, error: nil)
        #expect(MetalPageBackend.reported(completed, injected: nil) == nil)
        #expect(MetalPageBackend.reported(completed, injected: .failed(.other(code: 3)))?.kind == .other(code: 3))
        // A buffer that failed without an error, and one that completed, say nothing more.
        #expect(MetalPageBackend.Ending(status: .error, error: nil).detail == nil)
        #expect(MetalPageBackend.Ending(status: .error, error: nil).outcome == .failed(.other(code: -1)))
        #expect(MetalPageBackend.Ending(status: .completed, error: nil).outcome == .completed)
        #expect(MetalPageBackend.failed(.notPermitted, detail: nil)
            == .gpuFailure("texture upload: the command buffer failed (notPermitted)"))
    }

    // MARK: E-LIFE-6 on the fake

    @Test func `E-LIFE-6 a lost upload on the fake library is repeated into the same page`() async throws {
        let (library, backend) = TextureLibrary.fake(.init(lostUploads: 1))
        let waits = library.watchUploadWaits()
        // A keeper, as a loop is from its start: only a kept gate closes for a loss.
        library.setUploads(open: true)
        let load = Self.start(library, "a", try Library.flat(.red), waits)
        await waits.arrived(1)
        // The loss closed the uploads; the id waits, pending, and is not failed.
        try #require(Self.parked(library))
        #expect(backend.uploads.count == 1 && Self.state(library, "a") == "pending" && library.usage.bytes == 64)
        // Closing again and opening: the loop's background and return.
        library.setUploads(open: false)
        #expect(Self.parked(library) && backend.uploads.count == 1)
        library.setUploads(open: true)
        try #require(Self.flowing(library))
        let info = try await load.value
        #expect(backend.uploads.count == 2 && Self.state(library, "a") == "resident" && library.info("a") == info)
        #expect(backend.census.total == 1 && backend.specs.count == 1)
    }

    @Test func `E-LIFE-6 a failure from before the return is repeated at once`() async throws {
        let rig = LoopRig()
        let textures = rig.loop.textures
        let waits = textures.watchUploadWaits()
        let held = Gate()
        rig.submitter.pages.change {
            $0.gate = held
            $0.lostUploads = 1
        }
        let load = Self.start(textures, "a", try Library.flat(.red), waits)
        await held.arrived(1)
        // The upload is committed; the host leaves and returns before its failure is reported.
        rig.loop.lifecycle = .background
        rig.loop.lifecycle = .active
        held.open()
        await waits.arrived(1)
        // The arrival is the load's end: the late loss closed nothing, and the upload was repeated at once.
        try #require(Self.flowing(textures))
        _ = try await load.value
        #expect(rig.submitter.pages.uploads.count == 2 && Self.state(textures, "a") == "resident")
    }

    @Test func `E-LIFE-6 the GPU lost twice is repeated twice`() async throws {
        let (library, backend) = TextureLibrary.fake(.init(lostUploads: 2))
        let waits = library.watchUploadWaits()
        library.setUploads(open: true)
        let load = Self.start(library, "a", try Library.flat(.red), waits)
        await waits.arrived(1)
        try #require(Self.parked(library))
        #expect(backend.uploads.count == 1)
        // One attempt per opening: the repeat loses the GPU too and waits for the next return.
        library.setUploads(open: true)
        await waits.arrived(2)
        try #require(Self.parked(library))
        #expect(backend.uploads.count == 2 && Self.state(library, "a") == "pending")
        library.setUploads(open: true)
        try #require(Self.flowing(library))
        _ = try await load.value
        #expect(backend.uploads.count == 3 && Self.state(library, "a") == "resident" && backend.census.total == 1)
    }

    // MARK: On the real submitter

    static let texel = Quad(x: 0, y: 0, width: 4, height: 4, texture: "a")

    @Test(.requiresGPU) func `E-LIFE-5 on screen a background load commits no upload command buffer`() async throws {
        let rig = try await ScreenRig()
        let textures = rig.loop.textures
        let waits = textures.watchUploadWaits()
        rig.loop.lifecycle = .background
        let load = Self.start(textures, "a", try LoopTextureTests.flat(.green), waits)
        await waits.arrived(1)
        try #require(Self.parked(textures))
        // Nothing committed, and nothing staged for it: the wait holds the page only.
        #expect(rig.pages.uploadCommits == 0 && rig.pages.stagingAllocations == 0 && rig.pages.uploadsInFlight == 0)
        #expect(Self.state(textures, "a") == "pending" && rig.pages.census.live == 1)
        rig.loop.lifecycle = .active
        try #require(Self.flowing(textures))
        _ = try await load.value
        #expect(rig.pages.uploadCommits == 1 && Self.state(textures, "a") == "resident")
        rig.source.quads = [Self.texel]
        #expect(await rig.draw() == .completed)
        #expect(rig.instances == 1)
    }

    /// A rig whose first upload commit is reported as `injected`, with a load of "a" started on it and waited
    /// for until it parked at the upload gate or ended.
    static func firstCommit(
        reported injected: CommandBufferOutcome?
    ) async throws -> (rig: ScreenRig, load: Task<TextureInfo, any Error>) {
        let rig = try await ScreenRig(controls: MetalPageBackend.Controls(completion: { $0 == 1 ? injected : nil }))
        let waits = rig.loop.textures.watchUploadWaits()
        let load = start(rig.loop.textures, "a", try LoopTextureTests.flat(.green), waits)
        await waits.arrived(1)
        return (rig, load)
    }

    @Test(.requiresGPU) func `E-LIFE-6 on screen an upload that loses the GPU is repeated once after the return`() async throws {
        for failure in [CommandBufferFailure.notPermitted, .accessRevoked] {
            let (rig, load) = try await Self.firstCommit(reported: .failed(failure))
            let textures = rig.loop.textures
            try #require(Self.parked(textures))
            // Not failed: pending, with its page, its staging buffer returned.
            #expect(rig.pages.uploadCommits == 1 && Self.state(textures, "a") == "pending")
            #expect(textures.usage.pendingCount == 1 && rig.pages.uploadsInFlight == 0 && rig.pages.idleStagingBytes == 0)
            // The loss came before the host heard of the background; then it does, and returns.
            rig.loop.lifecycle = .background
            #expect(Self.parked(textures) && rig.pages.uploadCommits == 1)
            rig.loop.lifecycle = .active
            try #require(Self.flowing(textures))
            _ = try await load.value
            #expect(rig.pages.uploadCommits == 2 && Self.state(textures, "a") == "resident")
            // Repeated into the page the first attempt made.
            #expect(rig.pages.census.total == 1 && rig.pages.uploadsInFlight == 0 && rig.pages.idleStagingBytes == 0)
            let page = try #require(textures.registry.resident("a")?.page)
            let green: [UInt8] = [RGBA8.green.r, RGBA8.green.g, RGBA8.green.b, RGBA8.green.a]
            #expect(try rig.pages.readBack(page, level: 0, encoding: .rgba8) == Array((0..<16).map { _ in green }.joined()))
            rig.source.quads = [Self.texel]
            #expect(await rig.draw() == .completed)
            #expect(rig.instances == 1)
        }
    }

    @Test(.requiresGPU) func `E-LIFE-6 control without the injected outcome the id is resident with no repeat`() async throws {
        let (rig, load) = try await Self.firstCommit(reported: nil)
        let textures = rig.loop.textures
        // The arrival is the load's end: nothing parked, one commit, no repeat.
        #expect(!Self.parked(textures) && Self.flowing(textures))
        _ = try await load.value
        #expect(rig.pages.uploadCommits == 1 && Self.state(textures, "a") == "resident")
    }

    @Test(.requiresGPU) func `E-LIFE-6 another failure of the async upload throws gpuFailure and the retry succeeds`() async throws {
        let (rig, load) = try await Self.firstCommit(reported: .failed(.other(code: 7)))
        let textures = rig.loop.textures
        // The arrival is the load's end: an error that is not the loss of the GPU closes nothing.
        try #require(Self.flowing(textures))
        await #expect(throws: EngineError.gpuFailure("texture upload: the command buffer failed (other(code: 7))")) {
            _ = try await load.value
        }
        #expect(Self.state(textures, "a") == "failed" && textures.info("a") == nil && textures.usage.bytes == 0)
        #expect(rig.pages.uploadCommits == 1 && rig.pages.uploadsInFlight == 0 && rig.pages.idleStagingBytes == 0)
        let info = try await textures.load("a", from: try LoopTextureTests.flat(.green))
        #expect(rig.pages.uploadCommits == 2 && Self.state(textures, "a") == "resident" && textures.info("a") == info)
    }

    @Test(.requiresGPU) func `E-LIFE-6 a failure of the synchronous upload throws gpuFailure`() async throws {
        let cases: [(CommandBufferFailure, String)] = [
            (.other(code: 7), "other(code: 7)"), (.notPermitted, "notPermitted"), (.accessRevoked, "accessRevoked"),
        ]
        for (failure, name) in cases {
            let renderer = try await TextureGPUTests.renderer(controls: .init(completion: { _ in .failed(failure) }))
            let image = try PixelImage(width: 4, height: 4, filledWith: .red)
            // Offscreen has no lifecycle: a lost GPU is a failure here, and nothing waits.
            #expect(throws: EngineError.gpuFailure("texture upload: the command buffer failed (\(name))")) {
                try renderer.setTexture("a", image: image)
            }
            #expect(Self.state(renderer.textures, "a") == "failed" && Self.flowing(renderer.textures))
            #expect(renderer.pages.uploadCommits == 1 && renderer.pages.uploadsInFlight == 0)
            #expect(renderer.pages.idleStagingBytes == 0 && renderer.textures.usage.bytes == 0)
        }
    }

    @Test(.requiresGPU) func `E-LIFE-6 offscreen an upload that loses the GPU throws gpuFailure and the next load succeeds`() async throws {
        let cases: [(CommandBufferFailure, String)] = [(.notPermitted, "notPermitted"), (.accessRevoked, "accessRevoked")]
        for (failure, name) in cases {
            let renderer = try await TextureGPUTests.renderer(controls: .init(completion: { $0 == 1 ? .failed(failure) : nil }))
            let textures = renderer.textures
            let waits = textures.watchUploadWaits()
            let load = Self.start(textures, "a", try TextureGPUTests.flat(.red), waits)
            await waits.arrived(1)
            // The arrival is the load's end: no loop keeps this library's gate, so the loss closed nothing.
            try #require(Self.flowing(textures))
            await #expect(throws: EngineError.gpuFailure("texture upload: the command buffer failed (\(name))")) {
                _ = try await load.value
            }
            #expect(Self.state(textures, "a") == "failed" && textures.info("a") == nil && textures.usage.bytes == 0)
            #expect(renderer.pages.uploadCommits == 1 && renderer.pages.uploadsInFlight == 0)
            #expect(renderer.pages.idleStagingBytes == 0)
            let info = try await textures.load("a", from: try TextureGPUTests.flat(.red))
            #expect(renderer.pages.uploadCommits == 2 && Self.state(textures, "a") == "resident")
            #expect(textures.info("a") == info && Self.flowing(textures))
        }
    }

    @Test(.requiresGPU) func `E-LIFE-6 an outcome injected as completed, and on the second commit only`() async throws {
        let (rig, load) = try await Self.firstCommit(reported: .completed)
        try #require(Self.flowing(rig.loop.textures))
        _ = try await load.value
        #expect(rig.pages.uploadCommits == 1 && Self.state(rig.loop.textures, "a") == "resident")
        // Commits are numbered across both paths: the synchronous one is the first here, the load the second.
        let renderer = try await TextureGPUTests.renderer(
            controls: .init(completion: { $0 == 2 ? .failed(.other(code: 9)) : nil }))
        try renderer.setTexture("first", image: try PixelImage(width: 4, height: 4, filledWith: .red))
        #expect(Self.state(renderer.textures, "first") == "resident" && renderer.pages.uploadCommits == 1)
        await #expect(throws: EngineError.gpuFailure("texture upload: the command buffer failed (other(code: 9))")) {
            _ = try await renderer.textures.load("second", from: try TextureGPUTests.flat(.red))
        }
        _ = try await renderer.textures.load("third", from: try TextureGPUTests.flat(.red))
        #expect(renderer.pages.uploadCommits == 3 && Self.state(renderer.textures, "third") == "resident")
    }
}
