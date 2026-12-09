import Dispatch
import Foundation
import HearthHarness
import Metal
import os
import QuartzCore
import Testing

@testable import HearthEngine

/// A loop over a real `CAMetalLayer` and the real submitter, its link fired by hand: the on-screen path of the
/// texture rows without a run loop or a clock.
@MainActor
struct ScreenRig {
    let link = FakeLink()
    let source = FakeSource()
    let recorder = EventRecorder()
    let submitter: MetalFrameSubmitter
    let warnings: MemoryWarnings
    let loop: FrameLoop

    var events: [EngineEvent] { recorder.events }
    let pages: MetalPageBackend

    init(
        options: RenderOptions = RenderOptions(), budget: Int = .max,
        controls: MetalPageBackend.Controls = MetalPageBackend.Controls()
    ) async throws {
        let device = try #require(HarnessGPU.current.device)
        let warmup = try await MetalBackend.warm(device: device, restrictions: .none, targetFormats: [.bgra8Unorm])
        submitter = try MetalFrameSubmitter(
            backend: MetalBackend(device: device, warmup: warmup), options: options, textureBudget: budget,
            controls: controls)
        pages = try #require(submitter.textures.backend as? MetalPageBackend)
        // Without the system source: the tests on this rig assert what the loop reported (E-MEM-4).
        warnings = MemoryWarnings(observingSystem: false)
        let recorder = self.recorder
        loop = FrameLoop(
            link: link, layer: MetalLayerSurface(layer: CAMetalLayer(), device: device), submitter: submitter,
            source: source, configuration: FrameLoopConfiguration(options: options, idiom: .mac), info: nil,
            memoryWarnings: warnings, events: { recorder.events.append($0) })
        loop.layoutChanged(size: CGSize(width: 4, height: 4), scale: 2)
    }

    /// Asks for a frame, fires the link once and returns how the frame's command buffer ended, or `nil` when the
    /// loop encoded nothing.
    func draw() async -> CommandBufferOutcome? {
        let before = loop.stats.framesEncoded
        let submitter = self.submitter
        let inner = submitter.onCompletion
        return await withCheckedContinuation { (continuation: CheckedContinuation<CommandBufferOutcome?, Never>) in
            submitter.onCompletion = { id, outcome in
                inner?(id, outcome)
                submitter.onCompletion = inner
                continuation.resume(returning: outcome)
            }
            loop.setNeedsFrame()
            link.fire()
            if loop.stats.framesEncoded == before {
                submitter.onCompletion = inner
                continuation.resume(returning: nil)
            }
        }
    }

    /// Quads the last frame drew (one draw call holds them since HE-6, so the tests count instances).
    var instances: Int { submitter.backend.counters.instances }
}

@MainActor
@Suite struct LoopTextureTests {
    static func flat(_ color: RGBA8, _ side: Int = 4) throws -> TextureSource {
        .bytes(try TextureFixtures.flatLevels(width: side, height: side, levels: 1) { _ in color })
    }

    static func textured(_ id: TextureID) -> Quad {
        Quad(x: 0, y: 0, width: 4, height: 4, texture: id)
    }

    static let blue = Quad(x: 4, y: 0, width: 4, height: 4, color: .blue)

    // MARK: E-TEX-5

    @Test func `E-TEX-5 the loop hands out its submitter's library`() {
        let rig = LoopRig()
        #expect(rig.loop.textures === rig.submitter.textures)
    }

    @Test(.requiresGPU) func `E-TEX-5 the public loop hands out its submitter's library`() async throws {
        let loop = try await FrameLoop(
            layer: CAMetalLayer(), device: HarnessGPU.current.device, configuration: FrameLoopConfiguration(idiom: .mac),
            source: FakeSource())
        let submitter = try #require(loop.submitter as? MetalFrameSubmitter)
        #expect(loop.textures === submitter.textures)
        loop.invalidate()
    }

    @Test(.requiresGPU) func `E-TEX-5 on screen a frame during a pending load returns and draws without it`() async throws {
        let gate = Gate()
        let rig = try await ScreenRig(controls: MetalPageBackend.Controls(beforeCommit: { await gate.pass() }))
        let textures = rig.loop.textures
        let source = try Self.flat(.green)
        let load = Task { try await textures.load("late", from: source) }
        await gate.arrived(1)
        rig.source.quads = [Self.textured("late"), Self.blue]
        // The upload is held at the gate until after this frame completed: a frame that waited for it never would.
        #expect(await rig.draw() == .completed)
        #expect(textures.usage.pendingCount == 1 && textures.usage.residentCount == 0)
        #expect(rig.instances == 1)
        #expect(rig.events.isEmpty)
        gate.open()
        _ = try await load.value
        #expect(await rig.draw() == .completed)
        #expect(rig.instances == 2)
    }

    @Test(.requiresGPU) func `E-TEX-5 on screen the caller's placeholder is drawn`() async throws {
        let gate = Gate()
        let rig = try await ScreenRig(
            options: RenderOptions(nonResident: .placeholder(.magenta)),
            controls: MetalPageBackend.Controls(beforeCommit: { await gate.pass() }))
        let textures = rig.loop.textures
        let source = try Self.flat(.green)
        let load = Task { try await textures.load("late", from: source) }
        await gate.arrived(1)
        rig.source.quads = [Self.textured("late"), Self.blue]
        #expect(await rig.draw() == .completed)
        #expect(textures.usage.pendingCount == 1)
        #expect(rig.instances == 2)
        gate.open()
        _ = try await load.value
    }

    @Test(.requiresGPU) func `E-TEX-5 on screen a failed load leaves the id non-resident and the frame draws`() async throws {
        let rig = try await ScreenRig(controls: MetalPageBackend.Controls(refuseStaging: true))
        await #expect(throws: EngineError.gpuFailure("staging buffer: the device returned nothing")) {
            _ = try await rig.loop.textures.load("a", from: try Self.flat(.red))
        }
        rig.source.quads = [Self.textured("a"), Self.blue]
        #expect(await rig.draw() == .completed)
        #expect(rig.instances == 1)
        #expect(rig.events.isEmpty)
    }

    @Test(.requiresGPU) func `E-TEX-5 on screen an id never loaded is still refused`() async throws {
        let rig = try await ScreenRig()
        rig.source.quads = [Self.textured("absent"), Self.blue]
        #expect(await rig.draw() == nil)
        #expect(rig.events == [.frameRefused(.missingTexture("absent"))])
        #expect(rig.loop.stats.framesEncoded == 0)
    }

    @Test(.requiresGPU) func `E-TEX-5 on screen a frame naming only the pending texture`() async throws {
        #expect(FrameLoopConfiguration().options.nonResident == .drawNothing)
        let gate = Gate()
        let rig = try await ScreenRig(controls: MetalPageBackend.Controls(beforeCommit: { await gate.pass() }))
        let textures = rig.loop.textures
        let source = try Self.flat(.green)
        let load = Task { try await textures.load("late", from: source) }
        await gate.arrived(1)
        rig.source.quads = [Self.textured("late"), Self.textured("late")]
        #expect(await rig.draw() == .completed)
        #expect(rig.instances == 0)
        #expect(textures.usage.pendingCount == 1)
        gate.open()
        _ = try await load.value
    }

    // MARK: E-MEM-1

    /// The allocated size of one 4x4 RGBA8 page on this device.
    static func pageBytes() async throws -> Int {
        let rig = try await ScreenRig()
        return try await rig.loop.textures.load("probe", from: try flat(.red)).bytes
    }

    static func publicLoop(budget: Int) async throws -> FrameLoop {
        try await FrameLoop(
            layer: CAMetalLayer(), device: HarnessGPU.current.device,
            configuration: FrameLoopConfiguration(idiom: .mac, textureBudget: budget), source: FakeSource())
    }

    @Test(.requiresGPU) func `E-MEM-1 on screen the configured budget bounds the loop's library`() async throws {
        let page = try await Self.pageBytes()
        let loop = try await Self.publicLoop(budget: 2 * page)
        defer { loop.invalidate() }
        let textures = loop.textures
        #expect(textures.usage.budget == 2 * page)
        _ = try await textures.load("a", from: try Self.flat(.red))
        _ = try await textures.load("b", from: try Self.flat(.green))
        _ = textures.pin(naming: ["a"])
        _ = try await textures.load("c", from: try Self.flat(.blue))
        #expect(textures.info("a") != nil && textures.info("b") == nil && textures.info("c") != nil)
        let sum = [TextureID("a"), "c"].compactMap { textures.info($0)?.bytes }.reduce(0, +)
        #expect(textures.usage.bytes == sum && sum == 2 * page)
        // The replacement is admitted beside the page it replaces, so it evicts the least recently used other one.
        _ = try await textures.replace("a", with: try Self.flat(.magenta))
        let residents = [TextureID("a"), "b", "c"].compactMap { textures.info($0)?.bytes }
        #expect(textures.info("a") != nil && textures.info("c") == nil)
        #expect(textures.usage.bytes == residents.reduce(0, +) && textures.usage.residentCount == residents.count)
    }

    @Test(.requiresGPU) func `E-MEM-1 on screen a page beyond the budget throws and evicts nothing`() async throws {
        let page = try await Self.pageBytes()
        let loop = try await Self.publicLoop(budget: page)
        defer { loop.invalidate() }
        _ = try await loop.textures.load("a", from: try Self.flat(.red))
        let big = try Self.flat(.red, 64)
        do {
            _ = try await loop.textures.load("big", from: big)
            Issue.record("a page beyond the budget loaded")
        } catch {
            guard case .textureOverBudget(let id, let bytes, let budget) = error else {
                Issue.record("expected textureOverBudget, got \(error)")
                return
            }
            #expect(id == "big" && bytes > page && budget == page)
        }
        #expect(loop.textures.info("big") == nil)
        #expect(loop.textures.info("a") != nil && loop.textures.usage.bytes == page)
    }

    @Test(.requiresGPU) func `E-MEM-1 on screen budget zero and the default`() async throws {
        #expect(FrameLoopConfiguration().textureBudget == .max)
        let negative = try await Self.publicLoop(budget: -1)
        #expect(negative.textures.usage.budget == 0)
        negative.invalidate()
        let zero = try await Self.publicLoop(budget: 0)
        defer { zero.invalidate() }
        let red = try Self.flat(.red)
        do {
            _ = try await zero.textures.load("a", from: red)
            Issue.record("a load into a zero budget succeeded")
        } catch {
            guard case .textureOverBudget(let id, let bytes, let budget) = error else {
                Issue.record("expected textureOverBudget, got \(error)")
                return
            }
            #expect(id == "a" && bytes > 0 && budget == 0)
        }
        #expect(zero.textures.usage.bytes == 0 && zero.textures.usage.residentCount == 0)
        let page = try await Self.pageBytes()
        let exact = try await Self.publicLoop(budget: page)
        defer { exact.invalidate() }
        _ = try await exact.textures.load("a", from: try Self.flat(.red))
        #expect(exact.textures.usage.bytes == page && exact.textures.usage.residentCount == 1)
    }

    // MARK: E-MEM-3

    @Test(.requiresGPU) func `E-MEM-3 on screen a memory warning purges unused textures and the next frame renders`() async throws {
        let rig = try await ScreenRig()
        let textures = rig.loop.textures
        _ = try await textures.load("used", from: try Self.flat(.green))
        let unused = try await textures.load("unused", from: try Self.flat(.red, 8)).bytes
        // A frame drew both; the last frame draws one. (A page no frame has named is kept: E-MEM-6.)
        rig.source.quads = [Self.textured("used"), Self.textured("unused")]
        #expect(await rig.draw() == .completed)
        rig.source.quads = [Self.textured("used")]
        #expect(await rig.draw() == .completed)
        let before = textures.usage.bytes
        #expect(rig.pages.census.live == 2)
        rig.warnings.deliver(.warning)
        #expect(textures.usage.bytes == before - unused)
        #expect(rig.pages.census.live == 1)
        #expect(rig.events == [.texturesPurged(.unused, bytes: unused)])
        #expect(await rig.draw() == .completed)
        #expect(rig.instances == 1)
    }

    @Test(.requiresGPU) func `E-MEM-3 on screen critical pressure purges all and the next frame draws placeholders`() async throws {
        let rig = try await ScreenRig(options: RenderOptions(nonResident: .placeholder(.magenta)))
        let textures = rig.loop.textures
        let bytes = try await textures.load("used", from: try Self.flat(.green)).bytes
        rig.source.quads = [Self.textured("used")]
        #expect(await rig.draw() == .completed)
        // No upload is in flight, so no staging buffer is idle (E-MEM-5): until HE-69 the largest was kept here.
        #expect(rig.pages.idleStagingBytes == 0 && rig.pages.stagingAllocations == 1)
        rig.warnings.deliver(.critical)
        #expect(textures.usage.bytes == 0 && textures.usage.residentCount == 0)
        #expect(rig.pages.census.live == 0 && rig.pages.idleStagingBytes == 0)
        #expect(rig.events == [.texturesPurged(.all, bytes: bytes)])
        #expect(await rig.draw() == .completed)
        #expect(rig.instances == 1)
        // Purged textures come back through the loop's library.
        _ = try await textures.load("used", from: try Self.flat(.green))
        #expect(textures.usage.bytes == bytes)
    }

    @Test(.requiresGPU) func `E-MEM-3 on screen critical pressure drops the staging buffer kept beside an upload in flight`() async throws {
        let hold = UploadHold()
        let rig = try await ScreenRig(controls: MetalPageBackend.Controls(beforeCommit: hold.beforeCommit))
        let textures = rig.loop.textures
        hold.arm()
        let source = try Self.flat(.green)
        let held = Task { try await textures.load("held", from: source) }
        await hold.gate.arrived(1)
        let other = try await textures.load("other", from: try Self.flat(.red)).bytes
        // Kept for the next upload, since one is in flight: 4 x 4 texels of one level.
        #expect(rig.pages.idleStagingBytes == 64 && rig.pages.uploadsInFlight == 1)
        rig.warnings.deliver(.critical)
        #expect(rig.pages.idleStagingBytes == 0 && rig.pages.uploadsInFlight == 1)
        #expect(rig.events == [.texturesPurged(.all, bytes: other)])
        #expect(textures.usage.residentCount == 0 && textures.usage.pendingCount == 1)
        hold.gate.open()
        _ = try await held.value
        // The held upload lands after the purge, and as the last in flight leaves nothing idle.
        #expect(rig.pages.idleStagingBytes == 0 && rig.pages.uploadsInFlight == 0)
        #expect(textures.info("held") != nil && textures.usage.residentCount == 1)
    }

    @Test(.requiresGPU) func `E-MEM-3 on screen a warning during a frame in flight keeps its page until it completes`() async throws {
        let rig = try await ScreenRig()
        let textures = rig.loop.textures
        _ = try await textures.load("used", from: try Self.flat(.green))
        rig.source.quads = [Self.textured("used")]
        let submitter = rig.submitter
        let inner = submitter.onCompletion
        let pages = rig.pages
        let outcome = await withCheckedContinuation { (continuation: CheckedContinuation<CommandBufferOutcome, Never>) in
            submitter.onCompletion = { id, outcome in
                inner?(id, outcome)
                continuation.resume(returning: outcome)
            }
            rig.loop.setNeedsFrame()
            rig.link.fire()
            rig.warnings.deliver(.critical)
            // Accounted bytes go at once; the page the frame pinned lives until its command buffer completes.
            #expect(textures.usage.bytes == 0)
            #expect(pages.census.live == 1)
        }
        submitter.onCompletion = inner
        #expect(outcome == .completed)
        #expect(pages.census.live == 0)
    }

    static func fakeLoop(_ rig: LoopRig, _ warnings: MemoryWarnings, _ recorder: EventRecorder) -> FrameLoop {
        FrameLoop(
            link: rig.link, layer: rig.layer, submitter: rig.submitter, source: rig.source,
            configuration: FrameLoopConfiguration(idiom: .mac), info: nil, memoryWarnings: warnings,
            events: { recorder.events.append($0) })
    }

    /// One frame of a fake loop: asked for, drawn and completed.
    static func tick(_ loop: FrameLoop, _ rig: LoopRig) {
        loop.setNeedsFrame()
        rig.link.fire()
        rig.submitter.completeAll()
    }

    @Test func `E-MEM-3 a warning in the background still purges`() async throws {
        let rig = LoopRig(layout: false)
        let warnings = MemoryWarnings(observingSystem: false)
        let recorder = EventRecorder()
        let loop = Self.fakeLoop(rig, warnings, recorder)
        loop.layoutChanged(size: CGSize(width: 10, height: 10), scale: 1)
        _ = try await loop.textures.load("a", from: try Self.flat(.red))
        // A frame drew "a" and the last frame did not: what a warning releases (E-MEM-6 holds the rest).
        rig.source.quads = [Self.textured("a")]
        Self.tick(loop, rig)
        rig.source.quads = [Self.blue]
        Self.tick(loop, rig)
        #expect(rig.frames == 2 && loop.textures.registry.lastUsed.isEmpty)
        loop.lifecycle = .background
        warnings.deliver(.warning)
        #expect(recorder.events == [.texturesPurged(.unused, bytes: 64)])
        #expect(loop.textures.usage.bytes == 0)
        loop.setNeedsFrame()
        rig.link.fire()
        #expect(rig.frames == 2)
        loop.invalidate()
    }

    // MARK: E-MEM-6

    @Test func `E-MEM-6 through the loop a warning during a preload reports 0 bytes and the preload finishes`() async throws {
        let rig = LoopRig(layout: false)
        let warnings = MemoryWarnings(observingSystem: false)
        let recorder = EventRecorder()
        let loop = Self.fakeLoop(rig, warnings, recorder)
        loop.layoutChanged(size: CGSize(width: 10, height: 10), scale: 1)
        let textures = loop.textures
        let gate = Gate()
        let preload = try await TextureWarningTests.startPreload(textures, rig.submitter.pages, gate: gate)
        #expect(textures.usage.residentCount == 2 && textures.usage.pendingCount == 1)
        // The loading screen: frames of solid quads while the preload runs. They name no texture and take
        // no page's protection.
        rig.source.quads = [Self.blue]
        for _ in 0..<3 {
            Self.tick(loop, rig)
        }
        #expect(rig.frames == 3)
        warnings.deliver(.warning)
        #expect(recorder.events == [.texturesPurged(.unused, bytes: 0)])
        #expect(textures.info("m1") != nil && textures.info("m2") != nil && textures.usage.residentCount == 2)
        #expect(rig.submitter.pages.cachePurges == 1)
        gate.open()
        let result = await preload.value
        #expect(result == PreloadResult(resident: ["m1", "m2", "m3"], failures: [:]))
        rig.source.quads = [Self.textured("m1"), Self.textured("m2")]
        Self.tick(loop, rig)
        rig.source.quads = [Self.textured("m1")]
        Self.tick(loop, rig)
        #expect(rig.frames == 5 && textures.registry.lastUsed == ["m1"])
        warnings.deliver(.warning)
        #expect(textures.info("m1") != nil && textures.info("m2") == nil && textures.info("m3") != nil)
        // A frame that names nothing follows: the page no frame has named is still kept, the named one goes.
        rig.source.quads = [Self.blue]
        Self.tick(loop, rig)
        warnings.deliver(.warning)
        #expect(textures.info("m1") == nil && textures.info("m3") != nil)
        warnings.deliver(.critical)
        #expect(recorder.events == [
            .texturesPurged(.unused, bytes: 0), .texturesPurged(.unused, bytes: 256), .texturesPurged(.unused, bytes: 64),
            .texturesPurged(.all, bytes: 64),
        ])
        #expect(textures.usage.bytes == 0 && rig.submitter.pages.cachePurges == 4)
        loop.invalidate()
    }

    @Test func `E-MEM-6 through the loop a refused frame does not shrink the kept set`() async throws {
        let rig = LoopRig(layout: false)
        let warnings = MemoryWarnings(observingSystem: false)
        let recorder = EventRecorder()
        let loop = Self.fakeLoop(rig, warnings, recorder)
        loop.layoutChanged(size: CGSize(width: 10, height: 10), scale: 1)
        _ = try await loop.textures.load("a", from: try Self.flat(.red))
        _ = try await loop.textures.load("b", from: try Self.flat(.green, 8))
        rig.source.quads = [Self.textured("a"), Self.textured("b")]
        Self.tick(loop, rig)
        rig.source.quads = [Self.textured("a")]
        Self.tick(loop, rig)
        // The submitter refuses the next frame, which names only "b": the last frame's set is still "a".
        rig.submitter.refusal = .missingTexture("absent")
        rig.source.quads = [Self.textured("b")]
        Self.tick(loop, rig)
        #expect(rig.frames == 2 && recorder.events == [.frameRefused(.missingTexture("absent"))])
        #expect(loop.textures.registry.lastUsed == ["a"])
        warnings.deliver(.warning)
        #expect(recorder.events.last == .texturesPurged(.unused, bytes: 256))
        #expect(loop.textures.info("a") != nil && loop.textures.info("b") == nil)
        loop.invalidate()
    }

    /// A rig whose page uploads wait at `gate` once `hold` is set.
    static func heldRig(_ gate: Gate, _ hold: OSAllocatedUnfairLock<Bool>) async throws -> ScreenRig {
        try await ScreenRig(controls: MetalPageBackend.Controls(beforeCommit: {
            if hold.withLock({ $0 }) { await gate.pass() }
        }))
    }

    @Test(.requiresGPU) func `E-MEM-6 on screen a warning during a preload keeps the landed pages`() async throws {
        let gate = Gate()
        let hold = OSAllocatedUnfairLock(initialState: false)
        let rig = try await Self.heldRig(gate, hold)
        let textures = rig.loop.textures
        let preload = try await TextureWarningTests.startPreload(textures, gate: gate) { hold.withLock { $0 = true } }
        #expect(textures.usage.residentCount == 2 && textures.usage.pendingCount == 1)
        let first = try #require(textures.info("m1")?.bytes)
        let second = try #require(textures.info("m2")?.bytes)
        // The loading screen draws while the third member uploads.
        rig.source.quads = [Self.blue]
        #expect(await rig.draw() == .completed)
        let before = textures.usage.bytes
        rig.warnings.deliver(.warning)
        #expect(rig.events == [.texturesPurged(.unused, bytes: 0)])
        #expect(textures.usage.bytes == before && textures.usage.residentCount == 2)
        #expect(textures.info("m1") != nil && textures.info("m2") != nil)
        gate.open()
        let result = await preload.value
        #expect(result == PreloadResult(resident: ["m1", "m2", "m3"], failures: [:]))
        let third = try #require(textures.info("m3")?.bytes)
        #expect(rig.pages.census.live == 3)
        rig.source.quads = [Self.textured("m1"), Self.textured("m2")]
        #expect(await rig.draw() == .completed)
        #expect(rig.instances == 2)
        rig.source.quads = [Self.textured("m1")]
        #expect(await rig.draw() == .completed)
        rig.warnings.deliver(.warning)
        #expect(textures.info("m1") != nil && textures.info("m2") == nil && textures.info("m3") != nil)
        #expect(textures.usage.bytes == first + third && rig.pages.census.live == 2)
        // The next frame renders with what was kept.
        rig.source.quads = [Self.textured("m1"), Self.textured("m3")]
        #expect(await rig.draw() == .completed)
        #expect(rig.instances == 2)
        rig.warnings.deliver(.critical)
        #expect(rig.events == [
            .texturesPurged(.unused, bytes: 0), .texturesPurged(.unused, bytes: second),
            .texturesPurged(.all, bytes: first + third),
        ])
        #expect(textures.usage.bytes == 0 && rig.pages.census.live == 0)
    }

    @Test(.requiresGPU) func `E-MEM-6 on screen a refused frame does not shrink the kept set`() async throws {
        let rig = try await ScreenRig()
        let textures = rig.loop.textures
        _ = try await textures.load("used", from: try Self.flat(.green))
        let other = try await textures.load("other", from: try Self.flat(.red, 8)).bytes
        _ = try await textures.load("fresh", from: try Self.flat(.blue))
        rig.source.quads = [Self.textured("used"), Self.textured("other")]
        #expect(await rig.draw() == .completed)
        rig.source.quads = [Self.textured("used")]
        #expect(await rig.draw() == .completed)
        // A frame naming the other two and an id nobody knows is refused in planning and records nothing.
        rig.source.quads = [Self.textured("other"), Self.textured("fresh"), Self.textured("absent")]
        #expect(await rig.draw() == nil)
        #expect(rig.events == [.frameRefused(.missingTexture("absent"))])
        #expect(textures.registry.lastUsed == ["used"] && textures.registry.entries["fresh"]?.named == false)
        rig.warnings.deliver(.warning)
        #expect(rig.events.last == .texturesPurged(.unused, bytes: other))
        #expect(textures.info("used") != nil && textures.info("other") == nil && textures.info("fresh") != nil)
        rig.source.quads = [Self.textured("used"), Self.textured("fresh")]
        #expect(await rig.draw() == .completed)
        #expect(rig.instances == 2)
    }

    @Test func `E-MEM-3 memory pressure maps to a purge level`() {
        // Every mask of the three pressure bits: the level of the highest bit set.
        for mask in 0..<8 {
            let event = DispatchSource.MemoryPressureEvent(rawValue: UInt(mask))
            let expected: PurgeLevel? = mask & 4 != 0 ? .all : mask & 2 != 0 ? .unused : nil
            #expect(MemoryWarnings.level(for: event) == expected, "mask \(mask)")
        }
        #expect(MemoryWarnings.level(for: .normal) == nil)
        #expect(MemoryWarnings.level(for: .warning) == .unused)
        #expect(MemoryWarnings.level(for: .critical) == .all)
        #expect(MemoryWarnings.level(for: [.warning, .critical]) == .all)
        // A return to normal reaches no handler and purges nothing.
        let rig = LoopRig(layout: false)
        let warnings = MemoryWarnings(observingSystem: false)
        let recorder = EventRecorder()
        let loop = Self.fakeLoop(rig, warnings, recorder)
        warnings.deliver(.normal)
        #expect(recorder.events.isEmpty && rig.submitter.pages.cachePurges == 0)
        loop.invalidate()
    }

    @Test func `E-MEM-3 a warning on an empty library and twice`() async throws {
        let rig = LoopRig(layout: false)
        let warnings = MemoryWarnings(observingSystem: false)
        let recorder = EventRecorder()
        let loop = Self.fakeLoop(rig, warnings, recorder)
        warnings.deliver(.critical)
        warnings.deliver(.warning)
        _ = try await loop.textures.load("a", from: try Self.flat(.red))
        // A warning that finds nothing to release (here a page no frame has named) is still reported.
        warnings.deliver(.warning)
        warnings.deliver(.critical)
        warnings.deliver(.critical)
        #expect(recorder.events == [
            .texturesPurged(.all, bytes: 0), .texturesPurged(.unused, bytes: 0), .texturesPurged(.unused, bytes: 0),
            .texturesPurged(.all, bytes: 64), .texturesPurged(.all, bytes: 0),
        ])
        #expect(rig.submitter.pages.cachePurges == 5)
        loop.invalidate()
    }

    /// What is delivered, on an adapter without the system source. That the source installs and is cancelled,
    /// by `invalidate()`, the loop's `invalidate()` and the loop's release, is E-MEM-4's control.
    @Test func `E-MEM-3 the adapter delivers until invalidated`() async throws {
        let warnings = MemoryWarnings(observingSystem: false)
        var seen: [PurgeLevel] = []
        warnings.onWarning = { seen.append($0) }
        warnings.deliver(.warning)
        warnings.deliver(.critical)
        #expect(seen == [.unused, .all])
        warnings.invalidate()
        warnings.deliver(.critical)
        #expect(seen == [.unused, .all])
        warnings.invalidate()
    }

    @Test(.requiresGPU) func `E-MEM-3 the public loop installs the memory-warning adapter`() async throws {
        let loop = try await Self.publicLoop(budget: .max)
        let warnings = try #require(loop.memoryWarnings)
        #expect(warnings.isObserving)
        loop.invalidate()
        #expect(!warnings.isObserving)
    }

    // MARK: E-MEM-4

    @Test func `E-MEM-4 an adapter without the system source observes nothing and delivers what it is fed`() {
        let warnings = MemoryWarnings(observingSystem: false)
        #expect(!warnings.isObserving)
        var seen: [PurgeLevel] = []
        warnings.onWarning = { seen.append($0) }
        #expect(seen.isEmpty)
        warnings.deliver(.warning)
        warnings.deliver(.critical)
        #expect(seen == [.unused, .all])
        #expect(!warnings.isObserving)
        warnings.invalidate()
        #expect(!warnings.isObserving)
    }

    @Test func `E-MEM-4 a loop given an adapter without the system source purges on what it is fed`() {
        let rig = LoopRig(layout: false)
        let warnings = MemoryWarnings(observingSystem: false)
        let recorder = EventRecorder()
        let loop = Self.fakeLoop(rig, warnings, recorder)
        #expect(!warnings.isObserving && warnings.onWarning != nil)
        #expect(recorder.events.isEmpty && rig.submitter.pages.cachePurges == 0)
        warnings.deliver(.critical)
        #expect(recorder.events == [.texturesPurged(.all, bytes: 0)])
        #expect(rig.submitter.pages.cachePurges == 1)
        // The loop's invalidate drops the handler: what is fed afterwards reaches nothing.
        loop.invalidate()
        #expect(warnings.onWarning == nil)
        warnings.deliver(.critical)
        #expect(recorder.events == [.texturesPurged(.all, bytes: 0)])
        #expect(rig.submitter.pages.cachePurges == 1)

        // A loop released without `invalidate()` drops it too.
        let released = MemoryWarnings(observingSystem: false)
        func run() {
            let loop = Self.fakeLoop(LoopRig(layout: false), released, EventRecorder())
            #expect(released.onWarning != nil && loop.memoryWarnings === released)
        }
        run()
        #expect(released.onWarning == nil && !released.isObserving)
    }

    @Test func `E-MEM-4 invalidate without the system source is safe and ends delivery`() {
        // Never given a handler, never fed: invalidate, and again.
        let untouched = MemoryWarnings(observingSystem: false)
        untouched.invalidate()
        untouched.invalidate()
        #expect(!untouched.isObserving && untouched.onWarning == nil)

        let warnings = MemoryWarnings(observingSystem: false)
        var seen: [PurgeLevel] = []
        warnings.onWarning = { seen.append($0) }
        warnings.deliver(.warning)
        warnings.invalidate()
        #expect(warnings.onWarning == nil)
        warnings.deliver(.critical)
        warnings.invalidate()
        #expect(seen == [.unused])

        // Released without `invalidate()`: its deinit takes the same path.
        var dropped = 0
        func run() {
            let warnings = MemoryWarnings(observingSystem: false)
            warnings.onWarning = { _ in dropped += 1 }
            warnings.deliver(.critical)
        }
        run()
        #expect(dropped == 1)
    }

    @Test func `E-MEM-4 without the system source exactly the fed events arrive over 1000 seeded sequences`() {
        // No handler: a fed event does nothing.
        MemoryWarnings(observingSystem: false).deliver(.critical)
        var lengths: Set<Int> = []
        for seed in 0..<1000 {
            var generator = SplitMix64(seed: UInt64(seed))
            // The first seed is the empty sequence; the rest are 0 to 16 masks of the three pressure bits.
            let count = seed == 0 ? 0 : Int.random(in: 0...16, using: &generator)
            lengths.insert(count)
            let masks = (0..<count).map { _ in UInt.random(in: 0..<8, using: &generator) }
            let events = masks.map { DispatchSource.MemoryPressureEvent(rawValue: $0) }
            let warnings = MemoryWarnings(observingSystem: false)
            var seen: [PurgeLevel] = []
            warnings.onWarning = { seen.append($0) }
            for event in events {
                warnings.deliver(event)
            }
            #expect(seen == events.compactMap { MemoryWarnings.level(for: $0) }, "seed \(seed), masks \(masks)")
            #expect(!warnings.isObserving, "seed \(seed)")
        }
        #expect(lengths.contains(0) && lengths.contains(16))
    }

    @Test func `E-MEM-4 control the adapter with the system source observes until invalidated`() {
        // The one place the tests make the adapter with the system's source. A real pressure event can reach
        // these three, so the test asserts install and cancel and nothing an event could change.
        let observing = { MemoryWarnings(observingSystem: true) }
        let warnings = observing()
        #expect(warnings.isObserving)
        warnings.invalidate()
        #expect(!warnings.isObserving)
        warnings.invalidate()
        #expect(!warnings.isObserving)

        // The loop's invalidate, and its release, cancel the source.
        let held = observing()
        let loop = Self.fakeLoop(LoopRig(layout: false), held, EventRecorder())
        #expect(held.isObserving)
        loop.invalidate()
        #expect(!held.isObserving)
        let released = observing()
        func run() {
            let loop = Self.fakeLoop(LoopRig(layout: false), released, EventRecorder())
            #expect(released.isObserving && loop.memoryWarnings === released)
        }
        run()
        #expect(!released.isObserving)
    }

    // MARK: E-MEM-7

    /// Loads `ids` in order into `textures`, each a 4x4 page (64 bytes on the fake).
    static func load(_ ids: [TextureID], into textures: TextureLibrary) async throws {
        for id in ids {
            _ = try await textures.load(id, from: try flat(.red))
        }
    }

    @Test func `E-MEM-7 a load beyond the budget is reported once at the next frame`() async throws {
        let rig = LoopRig(textureBudget: 128)
        let textures = rig.loop.textures
        try await Self.load(["a", "b"], into: textures)
        rig.source.quads = [Self.textured("b")]
        rig.settle()
        #expect(rig.frames == 1 && rig.events.isEmpty)
        try await Self.load(["c"], into: textures)
        // The eviction happened in the load; nothing reaches the host between frames.
        #expect(textures.info("a") == nil && textures.info("b") != nil && rig.events.isEmpty)
        Self.tick(rig.loop, rig)
        #expect(rig.frames == 2 && rig.events == [.texturesEvicted(["a"])])
        // A second frame, naming the evicted id, and a third that does not: nothing further.
        rig.source.quads = [Self.textured("a"), Self.textured("c")]
        Self.tick(rig.loop, rig)
        rig.source.quads = [Self.blue]
        Self.tick(rig.loop, rig)
        #expect(rig.frames == 4 && rig.events == [.texturesEvicted(["a"])])
        #expect(textures.registry.evictedUnreported.isEmpty)
    }

    @Test func `E-MEM-7 a load that evicts nothing emits nothing`() async throws {
        // Two pages in a budget of exactly two.
        let exact = LoopRig(textureBudget: 128)
        try await Self.load(["a", "b"], into: exact.loop.textures)
        exact.source.quads = [Self.textured("a"), Self.textured("b")]
        exact.settle()
        Self.tick(exact.loop, exact)
        #expect(exact.frames == 2 && exact.events.isEmpty && exact.loop.textures.usage.residentCount == 2)
        // The default budget, and a library nothing was loaded into.
        let open = LoopRig()
        open.settle()
        try await Self.load(["a", "b", "c"], into: open.loop.textures)
        Self.tick(open.loop, open)
        Self.tick(open.loop, open)
        #expect(open.frames == 3 && open.events.isEmpty && open.loop.textures.usage.residentCount == 3)
    }

    @Test func `E-MEM-7 an evicted id reloaded before the frame is not reported`() async throws {
        let rig = LoopRig(textureBudget: 128)
        rig.settle()
        let textures = rig.loop.textures
        try await Self.load(["a", "b", "c"], into: textures)
        #expect(textures.info("a") == nil)
        // The host brings "a" back itself, which takes "b": only "b" is news at the next frame.
        try await Self.load(["a"], into: textures)
        #expect(textures.info("a") != nil && textures.info("b") == nil)
        Self.tick(rig.loop, rig)
        #expect(rig.events == [.texturesEvicted(["b"])])
        // Unloaded before the frame: forgotten, and nothing to report.
        try await Self.load(["b"], into: textures)
        #expect(textures.info("c") == nil)
        textures.unload("c")
        Self.tick(rig.loop, rig)
        #expect(rig.frames == 3 && rig.events == [.texturesEvicted(["b"])])
    }

    @Test func `E-MEM-7 a purge emits only texturesPurged`() async throws {
        let rig = LoopRig(layout: false, textureBudget: 128)
        let warnings = MemoryWarnings(observingSystem: false)
        let recorder = EventRecorder()
        let loop = Self.fakeLoop(rig, warnings, recorder)
        loop.layoutChanged(size: CGSize(width: 10, height: 10), scale: 1)
        let textures = loop.textures
        try await Self.load(["a", "b"], into: textures)
        rig.source.quads = [Self.textured("a"), Self.textured("b")]
        Self.tick(loop, rig)
        rig.source.quads = [Self.textured("a")]
        Self.tick(loop, rig)
        warnings.deliver(.warning)
        #expect(textures.info("b") == nil)
        Self.tick(loop, rig)
        warnings.deliver(.critical)
        #expect(textures.usage.residentCount == 0)
        Self.tick(loop, rig)
        #expect(rig.frames == 4)
        #expect(recorder.events == [.texturesPurged(.unused, bytes: 64), .texturesPurged(.all, bytes: 64)])
        // What the budget evicted before a critical purge is still reported, once, and the purged pages are not.
        try await Self.load(["a", "b", "c"], into: textures)
        warnings.deliver(.critical)
        Self.tick(loop, rig)
        Self.tick(loop, rig)
        #expect(recorder.events == [
            .texturesPurged(.unused, bytes: 64), .texturesPurged(.all, bytes: 64), .texturesPurged(.all, bytes: 128),
            .texturesEvicted(["a"]),
        ])
        loop.invalidate()
    }

    @Test func `E-MEM-7 a refused frame has still reported the eviction`() async throws {
        let rig = LoopRig(textureBudget: 128)
        rig.settle()
        try await Self.load(["a", "b", "c"], into: rig.loop.textures)
        rig.submitter.refusal = .missingTexture("absent")
        Self.tick(rig.loop, rig)
        #expect(rig.frames == 1)
        #expect(rig.events == [.texturesEvicted(["a"]), .frameRefused(.missingTexture("absent"))])
        rig.submitter.refusal = nil
        Self.tick(rig.loop, rig)
        #expect(rig.frames == 2 && rig.events.count == 2)
    }

    @Test func `E-MEM-7 a tick that draws nothing keeps the eviction for the next frame`() async throws {
        let rig = LoopRig(textureBudget: 128)
        rig.settle()
        try await Self.load(["a", "b", "c"], into: rig.loop.textures)
        // Nothing asked for a frame: the link fires and the loop draws nothing.
        rig.link.fire()
        #expect(rig.frames == 1 && rig.events.isEmpty)
        // A frame is asked for and the layer has no drawable, then one of a stale size.
        rig.layer.vends = false
        rig.loop.setNeedsFrame()
        rig.link.fire()
        rig.layer.vends = true
        rig.layer.stale = CGSize(width: 1, height: 1)
        rig.link.fire()
        rig.layer.stale = nil
        #expect(rig.loop.stats.staleDrawablesSkipped == 1)
        // In the background.
        rig.loop.lifecycle = .background
        rig.link.fire()
        #expect(rig.frames == 1 && rig.source.contexts.count == 1 && rig.events.isEmpty)
        #expect(rig.loop.textures.registry.evictedUnreported == ["a"])
        // The next frame the loop draws reports it, once.
        rig.loop.lifecycle = .active
        rig.link.fire()
        rig.submitter.completeAll()
        #expect(rig.frames == 2 && rig.events == [.texturesEvicted(["a"])])
        Self.tick(rig.loop, rig)
        #expect(rig.frames == 3 && rig.events == [.texturesEvicted(["a"])])
    }

    /// What a loop reported and how many frames the host had been asked for when each event arrived.
    @MainActor
    final class EventOrder {
        var events: [EngineEvent] = []
        var asked: [Int] = []
    }

    @Test func `E-MEM-7 the host is told before it is asked for the frame, and several loads are one event`() async throws {
        let rig = LoopRig(layout: false, textureBudget: 128)
        let order = EventOrder()
        let source = rig.source
        let loop = FrameLoop(
            link: rig.link, layer: rig.layer, submitter: rig.submitter, source: source,
            configuration: FrameLoopConfiguration(idiom: .mac), info: nil,
            events: {
                order.events.append($0)
                order.asked.append(source.contexts.count)
            })
        loop.layoutChanged(size: CGSize(width: 10, height: 10), scale: 1)
        Self.tick(loop, rig)
        #expect(source.contexts.count == 1 && order.events.isEmpty)
        // Two loads, each evicting one page: "b" goes first, then "a".
        let textures = loop.textures
        try await Self.load(["b", "a", "c"], into: textures)
        #expect(textures.info("b") == nil && textures.info("a") != nil)
        try await Self.load(["d"], into: textures)
        #expect(textures.info("a") == nil)
        Self.tick(loop, rig)
        // One event, in name order, and it arrived before the second frame was asked for.
        #expect(order.events == [.texturesEvicted(["a", "b"])])
        #expect(order.asked == [1] && source.contexts.count == 2)
        loop.invalidate()
    }

    @Test func `E-MEM-7 control without clearing the second frame repeats the event`() async throws {
        let rig = LoopRig(textureBudget: 128, textureControls: TextureRegistry.Controls(clearsEvictions: false))
        rig.settle()
        try await Self.load(["a", "b", "c"], into: rig.loop.textures)
        Self.tick(rig.loop, rig)
        Self.tick(rig.loop, rig)
        #expect(rig.frames == 3)
        #expect(rig.events == [.texturesEvicted(["a"]), .texturesEvicted(["a"])])
        // The same loads and frames on the product's library: one event.
        let product = LoopRig(textureBudget: 128)
        product.settle()
        try await Self.load(["a", "b", "c"], into: product.loop.textures)
        Self.tick(product.loop, product)
        Self.tick(product.loop, product)
        #expect(product.frames == 3 && product.events == [.texturesEvicted(["a"])])
    }

    @Test(.requiresGPU) func `E-MEM-7 on screen a budget eviction is reported once`() async throws {
        let page = try await Self.pageBytes()
        let rig = try await ScreenRig(budget: 2 * page)
        let textures = rig.loop.textures
        try await Self.load(["a", "b", "c"], into: textures)
        #expect(textures.info("a") == nil && textures.usage.bytes == 2 * page && rig.events.isEmpty)
        rig.source.quads = [Self.textured("a"), Self.blue]
        #expect(await rig.draw() == .completed)
        #expect(rig.events == [.texturesEvicted(["a"])])
        // The frame drew without the evicted texture; a second one naming it reports nothing further.
        #expect(rig.instances == 1)
        #expect(await rig.draw() == .completed)
        #expect(rig.events == [.texturesEvicted(["a"])])
        // The host loads it again, which takes "b": the texture is drawn, and "b" is the next frame's news.
        try await Self.load(["a"], into: textures)
        #expect(await rig.draw() == .completed)
        #expect(rig.instances == 2)
        #expect(rig.events == [.texturesEvicted(["a"]), .texturesEvicted(["b"])])
    }

    /// Four 2048 x 2048 pages through the loop's library, critical pressure, then the next frame: the drop in
    /// `phys_footprint` and the bytes accounted before the purge, or `nil` without a device.
    static func loopPurgeDrop() async -> (drop: Int64, accounted: Int)? {
        guard let rig = try? await ScreenRig() else { return nil }
        for index in 0..<4 {
            guard let data = try? TextureFixtures.flatLevels(width: 2048, height: 2048, levels: 1, { _ in RGBA8(UInt8(index), 1, 2, 255) }),
                  (try? await rig.loop.textures.load(TextureID("big\(index)"), from: .bytes(data))) != nil
            else { return nil }
        }
        let accounted = rig.loop.textures.usage.bytes
        guard let before = Footprint.current() else { return nil }
        rig.warnings.deliver(.critical)
        rig.source.quads = [textured("big0")]
        guard await rig.draw() == .completed, let after = Footprint.current() else { return nil }
        return (Int64(before) - Int64(after), accounted)
    }

    @Test(.requiresGPU) func `E-MEM-3 on screen the footprint drops`() async {
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
            guard let (drop, accounted) = await LoopTextureTests.loopPurgeDrop() else { exit(2) }
            print("E-MEM-3 on screen: purge of \(accounted) accounted bytes dropped phys_footprint by \(drop)")
            exit(accounted >= 64 << 20 && drop > 0 ? 0 : 1)
        }
        print(String(decoding: result?.standardOutputContent ?? [], as: UTF8.self))
    }
}
