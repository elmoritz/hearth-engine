import Foundation
import HearthHarness
import Metal
import QuartzCore
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// A frame loop over the real submitter and a real `CAMetalLayer`, its link fired by the test (HE-89): what a running
/// host's loop is, without a display.
@MainActor
final class LiveRig {
    /// A host that hands the loop whatever frame the test set.
    @MainActor
    final class Source: FrameSource {
        var motion = ContentMotion.still
        var next = FrameDescription()

        func frame(for context: FrameContext) -> FrameDescription { next }
    }

    static let width = 96
    static let height = 64

    let link = FakeLink()
    let layer = CAMetalLayer()
    let source = Source()
    let submitter: MetalFrameSubmitter
    let loop: FrameLoop

    init(restrictions: GPURestrictions = .none, start: EngineTime = .zero) async throws {
        let device = try LoopGPUTests.device()
        let warmup = try await MetalBackend.warm(device: device, restrictions: restrictions, targetFormats: [.bgra8Unorm])
        submitter = try MetalFrameSubmitter(backend: MetalBackend(device: device, warmup: warmup), options: RenderOptions())
        loop = FrameLoop(
            link: link, layer: MetalLayerSurface(layer: layer, device: device), submitter: submitter, source: source,
            configuration: FrameLoopConfiguration(start: start, idiom: .mac), info: nil, events: { _ in })
        loop.layoutChanged(size: CGSize(width: Self.width, height: Self.height), scale: 1)
    }

    /// The drawable's target: the layout's size in the drawable's format.
    static let target = RenderTarget(width: width, height: height, format: .bgra8Unorm)

    /// Presents `frame`: asks for a frame, fires the link once and returns how its command buffer ended, once the
    /// completion (and a capture the frame took) was handed out; `nil` when the loop encoded nothing.
    @discardableResult
    func present(_ frame: FrameDescription) async -> CommandBufferOutcome? {
        source.next = frame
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

    /// Frame `index` of a family of different frames: quads that move with the index over a clear colour of it, one
    /// blended over them, and a half-transparent sprite.
    static func frame(_ index: Int) -> FrameDescription {
        let shift = Float(index * 3)
        return FrameDescription(
            clearColor: RGBA8(24, 32, UInt8(56 + index)),
            quads: [
                Quad(x: 4 + shift, y: 4, width: 20, height: 12, color: .red),
                Quad(x: 30, y: 8 + shift, width: 16, height: 16, color: RGBA8(0, 64, 128, 128), blend: .premultipliedOver),
            ],
            sprites: [
                Sprite(rect: PixelRect(x: 50, y: 20, width: 24, height: 18), layers: [SpriteLayer(fill: .color(.green))], alpha: 0.5),
            ])
    }
}

/// The PERF probe of E-RPT-13, in every build: the perf step builds the tests in release, where the debug report is
/// compiled out and recording cannot be turned on, and the test step runs it in debug, where it is off by default.
@MainActor
@Suite struct LiveReportPerfTests {
    @Test(.requiresGPU) func `Perf E-RPT-13 recording plans per frame with debug recording off`() async throws {
        let rig = try await LiveRig()
        let frames = 10
        for index in 0..<frames {
            #expect(await rig.present(LiveRig.frame(index)) == .completed)
        }
        #expect(rig.loop.stats.framesEncoded == frames)
        #expect(rig.submitter.recordedPlans == 0)
        let perFrame = Double(rig.submitter.recordedPlans) / Double(frames)
        print("PERF loop.recording_plans.per_frame \(perFrame) plans count")
    }
}

#if HEARTH_DEBUG_REPORT
/// The debug report and the capture of a running host (HE-89): `FrameLoop.debugRecording`, `debugFrame` and
/// `FrameReport(presented:name:view:)` (E-RPT-13), `captureNextFrame` (E-DBG-5). Debug builds only, as the API.
@MainActor
@Suite struct LiveReportTests {
    /// Who a capture was handed to, and with what.
    @MainActor
    final class Captures {
        var results: [Result<PixelImage, EngineError>] = []

        func take(_ result: Result<PixelImage, EngineError>) {
            results.append(result)
        }

        var images: [PixelImage] { results.compactMap { try? $0.get() } }
        var failures: [EngineError] {
            results.compactMap { result -> EngineError? in
                guard case .failure(let error) = result else { return nil }
                return error
            }
        }
    }

    /// The canonical bytes of a report's intended half.
    static func intendedBytes(_ report: FrameReport) -> Data {
        Data(FrameReportCodec.encode(report.intended).written())
    }

    /// The report `hearth-harness report --scene` gives for `frame` written as a scene file of one view at `target`.
    static func harnessReport(
        _ frame: FrameDescription, target: RenderTarget = LiveRig.target, gpu: HarnessGPU.Availability = ReportFixtures.noGPU,
        in name: String
    ) async throws -> FrameReport {
        let scene = try ReportToolTests.sceneFile(frame, target: target, in: name)
        let ran = try await ReportToolTests.run(["report", "--scene", scene.path], gpu: gpu)
        #expect(ran.code == 0, "\(ran.message)")
        return try FrameReport(data: Data(try #require(ran.result["report"]).written()))
    }

    // MARK: E-RPT-13

    @Test(.requiresGPU) func `E-RPT-13 the live report's intended half is the harness report's for the same frame`() async throws {
        let rig = try await LiveRig(start: EngineTime(seconds: 12.5))
        rig.loop.debugRecording = true
        let frames: [(String, FrameDescription)] = [
            ("flat", LiveRig.frame(0)), ("hits", try ReportLayerTests.hits()), ("filmed", try ReportLayerTests.filmed()),
            ("layered", try ReportLayerTests.mixed()),
        ]
        for (name, frame) in frames {
            #expect(await rig.present(frame) == .completed, "\(name)")
            let presented = try #require(rig.loop.presented)
            let debug = try #require(rig.loop.debugFrame, "\(name)")
            let live = try FrameReport(presented: debug, name: "live-\(name)", view: "main")
            let harness = try await Self.harnessReport(frame, in: "live-\(name)")
            #expect(Self.intendedBytes(live) == Self.intendedBytes(harness), "\(name)")
            #expect(!live.intended.drawables.isEmpty, "\(name)")
            #expect(live.scene.source == .live && live.scene.time == presented.time.seconds && live.observed == nil, "\(name)")
            #expect(live.scene.target == LiveRig.target && live.scene.camera == frame.camera, "\(name)")
            // The scene entry hashes the same frame as the harness's, a view of one scene file.
            #expect(live.scene.sha256 == harness.scene.sha256, "\(name)")
            let bytes = try live.encoded()
            try ReportSchema.validate(bytes)
            #expect(try FrameReport(data: bytes) == live, "\(name)")
            // The pick queries of the same frame.
            #expect(debug.drawList.picking == presented.picking, "\(name)")
        }
        // Each frame planned recording; the layered frame names its layer tiles.
        #expect(rig.submitter.recordedPlans == frames.count)
        let layered = try FrameReport(presented: try #require(rig.loop.debugFrame), name: "layered", view: "main")
        #expect(layered.intended.drawables.contains { $0.id.hasPrefix("layer:") } && layered.intended.drawables.contains { $0.id.hasPrefix("overlay:") })
        // With a device, the harness's report has the same intended half too.
        let drawn = try await Self.harnessReport(LiveRig.frame(0), gpu: HarnessGPU.current, in: "live-flat-gpu")
        #expect(drawn.observed != nil)
        #expect(await rig.present(LiveRig.frame(0)) == .completed)
        let flat = try FrameReport(presented: try #require(rig.loop.debugFrame), name: "flat", view: "main")
        #expect(Self.intendedBytes(flat) == Self.intendedBytes(drawn))
        // Turned off: nothing is kept and no plan records any more.
        rig.loop.debugRecording = false
        #expect(rig.loop.debugFrame == nil && !rig.submitter.recording && rig.submitter.recorded == nil)
        #expect(await rig.present(LiveRig.frame(1)) == .completed)
        #expect(rig.loop.debugFrame == nil && rig.submitter.recorded == nil && rig.submitter.recordedPlans == frames.count + 1)
    }

    @Test func `E-RPT-13 debugFrame is written beside presented and before onPresented`() throws {
        let rig = LoopRig()
        rig.loop.debugRecording = true
        #expect(rig.submitter.recording)
        var seen: [DebugFrame?] = []
        let loop = rig.loop
        rig.loop.onPresented = { [weak loop] _ in seen.append(loop?.debugFrame) }
        rig.source.sprites = [Sprite(rect: PixelRect(x: 4, y: 4, width: 8, height: 8), layers: [SpriteLayer(fill: .color(.red))], hit: Hit(id: PickID(9)))]
        for index in 0..<3 {
            rig.source.quads = [Quad(x: Float(index), y: 0, width: 4, height: 4, color: .red)]
            rig.loop.setNeedsFrame()
            rig.link.fire()
            rig.submitter.completeAll()
            let presented = try #require(rig.loop.presented)
            let debug = try #require(rig.loop.debugFrame)
            #expect(debug.time == presented.time)
            #expect(debug.frame == rig.submitter.submitted.last?.frame)
            #expect(debug.target == RenderTarget(width: 200, height: 100))
            #expect(debug.drawList.picking == presented.picking && presented.picking.hits(at: ViewPoint(x: 8, y: 8)) == [PickID(9)])
            #expect(debug.drawList.drawables.count == 2)
            #expect(seen.count == index + 1 && seen.last == debug)
        }
    }

    @Test func `E-RPT-13 the report's point query answers over the live report`() async throws {
        let rig = LoopRig()
        rig.loop.debugRecording = true
        rig.source.quads = [Quad(x: 0, y: 0, width: 40, height: 40, color: .red), Quad(x: 20, y: 20, width: 40, height: 40, color: .blue)]
        rig.settle()
        let live = try FrameReport(presented: try #require(rig.loop.debugFrame), name: "query", view: "main")
        #expect(live.entries(atX: 30, y: 30).map(\.id) == ["quad:1", "quad:0"])
        #expect(live.entries(atX: 5, y: 5).map(\.id) == ["quad:0"])
        #expect(live.entries(atX: 199, y: 99).isEmpty)
        let harness = try await Self.harnessReport(rig.source.frame(for: FrameContext(clock: FrameClock(start: .zero), ambience: false)), target: RenderTarget(width: 200, height: 100), in: "live-query")
        #expect(harness.entries(atX: 30, y: 30).map(\.id) == live.entries(atX: 30, y: 30).map(\.id))
    }

    @Test func `E-RPT-13 a refused frame leaves debugFrame`() throws {
        let rig = LoopRig()
        rig.loop.debugRecording = true
        rig.settle()
        let kept = try #require(rig.loop.debugFrame)
        let presented = rig.loop.presented
        rig.submitter.refusal = .missingTexture("absent")
        rig.source.quads = [Quad(x: 9, y: 9, width: 4, height: 4, color: .blue)]
        rig.loop.setNeedsFrame()
        rig.link.fire()
        #expect(rig.events.contains(.frameRefused(.missingTexture("absent"))))
        #expect(rig.loop.debugFrame == kept && rig.loop.presented == presented)
    }

    @Test func `E-RPT-13 a view name the scene file refuses is a harness error`() throws {
        let rig = LoopRig()
        rig.loop.debugRecording = true
        rig.settle()
        let debug = try #require(rig.loop.debugFrame)
        #expect(throws: HarnessError.engine(.invalidSceneFile(path: "views[0].name", reason: "empty"))) {
            try FrameReport(presented: debug, name: "live", view: "")
        }
        #expect(try FrameReport(presented: debug, name: "", view: "main").scene.name == "")
    }

    @Test func `E-RPT-13 debugFrame is nil while recording is off and after it is turned off`() throws {
        let rig = LoopRig()
        rig.settle()
        rig.loop.setNeedsFrame()
        rig.settle()
        #expect(rig.frames == 2)
        #expect(rig.loop.debugFrame == nil && !rig.submitter.recording && rig.submitter.recorded == nil)
        // Turned on: no frame is asked for, and the next frame the loop draws is kept.
        #expect(rig.link.isPaused)
        rig.loop.debugRecording = true
        #expect(rig.link.isPaused && rig.loop.contentRate == .paused && rig.frames == 2)
        #expect(rig.loop.debugFrame == nil)
        rig.loop.setNeedsFrame()
        rig.settle()
        #expect(rig.loop.debugFrame != nil && rig.submitter.recorded != nil)
        // On again changes nothing; off forgets the frame and stops recording, and asks for no frame either.
        rig.loop.debugRecording = true
        #expect(rig.loop.debugFrame != nil && rig.submitter.cancellations.isEmpty)
        rig.loop.debugRecording = false
        #expect(rig.loop.debugFrame == nil && !rig.submitter.recording && rig.submitter.recorded == nil)
        #expect(rig.link.isPaused && rig.frames == 3)
        rig.loop.setNeedsFrame()
        rig.settle()
        #expect(rig.loop.debugFrame == nil && rig.loop.presented != nil)
        // Off again changes nothing.
        rig.loop.debugRecording = false
        #expect(rig.submitter.cancellations == ["capture: debugRecording was turned off"])
    }

    @Test func `E-RPT-13 the live report holds time 0 and a large time`() throws {
        for seconds in [0, 1e9, 1e9 + 0.25] {
            let rig = LoopRig(configuration: FrameLoopConfiguration(start: EngineTime(seconds: seconds), idiom: .mac))
            rig.loop.debugRecording = true
            rig.settle()
            let live = try FrameReport(presented: try #require(rig.loop.debugFrame), name: "time", view: "main")
            #expect(live.scene.time == seconds, "\(seconds)")
            #expect(try FrameReport(data: try live.encoded()).scene.time == seconds, "\(seconds)")
        }
    }

    @Test func `E-RPT-13 an empty frame reports no drawable`() async throws {
        let rig = LoopRig()
        rig.loop.debugRecording = true
        rig.source.quads = []
        rig.settle()
        let live = try FrameReport(presented: try #require(rig.loop.debugFrame), name: "empty", view: "main")
        #expect(live.intended.drawables.isEmpty && live.intended.batches.isEmpty)
        let harness = try await Self.harnessReport(FrameDescription(clearColor: .black), target: RenderTarget(width: 200, height: 100), in: "live-empty")
        #expect(Self.intendedBytes(live) == Self.intendedBytes(harness))
    }

    @Test(.requiresGPU) func `E-RPT-13 control a loop that keeps the previous frame's draw list fails the comparison`() async throws {
        let rig = try await LiveRig()
        rig.loop.debugRecording = true
        #expect(await rig.present(LiveRig.frame(0)) == .completed)
        let first = try #require(rig.loop.debugFrame)
        #expect(await rig.present(LiveRig.frame(1)) == .completed)
        let second = try #require(rig.loop.debugFrame)
        let harness = try await Self.harnessReport(LiveRig.frame(1), in: "live-control")
        // The broken loop's report, of the frame before, does not pass for the frame presented.
        let stale = try FrameReport(presented: first, name: "control", view: "main")
        #expect(Self.intendedBytes(stale) != Self.intendedBytes(harness))
        // The loop as it is passes.
        #expect(Self.intendedBytes(try FrameReport(presented: second, name: "control", view: "main")) == Self.intendedBytes(harness))
    }

    // MARK: E-DBG-5

    @Test(.requiresGPU) func `E-DBG-5 the captured frame is the offscreen render of the same frame on both pass layouts`() async throws {
        for (restrictions, passes) in bothPassLayouts {
            let rig = try await LiveRig(restrictions: restrictions)
            rig.loop.debugRecording = true
            let captures = Captures()
            rig.loop.captureNextFrame { captures.take($0) }
            #expect(captures.results.isEmpty)
            let frame = LiveRig.frame(2)
            #expect(await rig.present(frame) == .completed)
            #expect(rig.submitter.backend.counters.renderPasses == passes, "\(restrictions)")
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            let expected = try renderer.render(frame, target: LiveRig.target)
            #expect(renderer.counters.renderPasses == passes, "\(restrictions)")
            let image = try #require(captures.images.first, "\(restrictions)")
            #expect(captures.results.count == 1)
            #expect(image.width == LiveRig.width && image.height == LiveRig.height)
            #expect(try matchesExactly(image, expected), "\(restrictions)")
            // One capture, one frame: the next frame is not captured.
            #expect(await rig.present(LiveRig.frame(3)) == .completed)
            #expect(captures.results.count == 1)
        }
    }

    @Test func `E-DBG-5 an armed capture adds no frame`() throws {
        let plain = LoopRig()
        let armed = LoopRig()
        for rig in [plain, armed] {
            rig.loop.debugRecording = true
            rig.settle()
        }
        let captures = Captures()
        armed.loop.captureNextFrame { captures.take($0) }
        // Arming asks for nothing: a settled loop stays paused.
        #expect(armed.link.isPaused && armed.loop.contentRate == .paused && armed.frames == 1)
        for rig in [plain, armed] {
            rig.link.fire(times: 3)
            rig.loop.setNeedsFrame()
            rig.settle()
            rig.link.fire()
        }
        #expect(armed.loop.stats.framesEncoded == plain.loop.stats.framesEncoded && armed.loop.stats.framesEncoded == 2)
        #expect(armed.loop.presented == plain.loop.presented)
        #expect(armed.loop.stats == plain.loop.stats)
        #expect(captures.results.count == 1 && captures.images.count == 1)
    }

    @Test(.requiresGPU) func `E-DBG-5 captures armed before one frame all get that frame`() async throws {
        let rig = try await LiveRig()
        rig.loop.debugRecording = true
        let first = Captures()
        let second = Captures()
        rig.loop.captureNextFrame { first.take($0) }
        rig.loop.captureNextFrame { second.take($0) }
        #expect(await rig.present(LiveRig.frame(4)) == .completed)
        let one = try #require(first.images.first)
        #expect(first.results.count == 1 && second.results.count == 1)
        #expect(try matchesExactly(one, try #require(second.images.first)))
    }

    @Test func `E-DBG-5 a capture with recording off fails at once`() {
        let rig = LoopRig()
        let captures = Captures()
        rig.loop.captureNextFrame { captures.take($0) }
        #expect(captures.failures == [.gpuFailure("capture: debugRecording is off")])
        #expect(rig.submitter.armed.isEmpty)
        rig.settle()
        #expect(captures.results.count == 1)
    }

    @Test func `E-DBG-5 an armed capture fails when recording is turned off or the loop is invalidated`() {
        let rig = LoopRig()
        rig.loop.debugRecording = true
        let off = Captures()
        rig.loop.captureNextFrame { off.take($0) }
        #expect(off.results.isEmpty && rig.submitter.armed.count == 1)
        rig.loop.debugRecording = false
        #expect(off.failures == [.gpuFailure("capture: debugRecording was turned off")] && rig.submitter.armed.isEmpty)
        rig.loop.debugRecording = true
        let invalidated = Captures()
        rig.loop.captureNextFrame { invalidated.take($0) }
        rig.loop.invalidate()
        #expect(invalidated.failures == [.gpuFailure("capture: the loop was invalidated")])
        #expect(off.results.count == 1)
    }

    @Test func `E-DBG-5 a capture armed after invalidate fails at once`() {
        let rig = LoopRig()
        rig.loop.debugRecording = true
        rig.loop.invalidate()
        #expect(rig.loop.debugRecording)
        let late = Captures()
        rig.loop.captureNextFrame { late.take($0) }
        #expect(late.failures == [.gpuFailure("capture: the loop was invalidated")])
        #expect(rig.submitter.armed.isEmpty)
        // With recording off as well, the invalidation is the reason given.
        rig.loop.debugRecording = false
        let off = Captures()
        rig.loop.captureNextFrame { off.take($0) }
        #expect(off.failures == [.gpuFailure("capture: the loop was invalidated")] && rig.submitter.armed.isEmpty)
        #expect(late.results.count == 1)
    }

    @Test(.requiresGPU) func `E-DBG-5 a capture already encoded is delivered when recording is turned off`() async throws {
        let rig = try await LiveRig()
        // Not yet taken by a frame, the real submitter fails it when recording is turned off.
        rig.loop.debugRecording = true
        let cancelled = Captures()
        rig.loop.captureNextFrame { cancelled.take($0) }
        rig.loop.debugRecording = false
        #expect(cancelled.failures == [.gpuFailure("capture: debugRecording was turned off")])
        rig.loop.debugRecording = true
        let captures = Captures()
        rig.loop.captureNextFrame { captures.take($0) }
        let submitter = rig.submitter
        let inner = submitter.onCompletion
        let frame = LiveRig.frame(5)
        rig.source.next = frame
        let outcome = await withCheckedContinuation { (continuation: CheckedContinuation<CommandBufferOutcome, Never>) in
            submitter.onCompletion = { id, outcome in
                inner?(id, outcome)
                submitter.onCompletion = inner
                continuation.resume(returning: outcome)
            }
            rig.loop.setNeedsFrame()
            rig.link.fire()
            // The frame took the capture and is in flight: turning recording off now cancels nothing.
            rig.loop.debugRecording = false
        }
        #expect(outcome == .completed)
        let image = try #require(captures.images.first)
        #expect(captures.results.count == 1)
        let expected = try await HarnessGPU.makeRenderer().render(frame, target: LiveRig.target)
        #expect(try matchesExactly(image, expected))
    }

    @Test(.requiresGPU) func `E-DBG-5 a framebuffer-only drawable fails the capture and the frame is presented`() async throws {
        let rig = try await LiveRig()
        rig.loop.debugRecording = true
        // The host sets its layer back after the loop cleared the flag.
        rig.layer.framebufferOnly = true
        let captures = Captures()
        rig.loop.captureNextFrame { captures.take($0) }
        #expect(await rig.present(LiveRig.frame(6)) == .completed)
        #expect(captures.failures == [.gpuFailure("capture: the drawable is framebufferOnly")])
        #expect(rig.loop.stats.framesEncoded == 1 && rig.loop.presented != nil && rig.loop.debugFrame != nil)
    }

    @Test(.requiresGPU) func `E-DBG-5 a failed command buffer fails the capture`() async throws {
        let rig = try await LiveRig()
        rig.loop.debugRecording = true
        let captures = Captures()
        rig.loop.captureNextFrame { captures.take($0) }
        // The queue is held, so the frame is committed and does not run until the test lets it.
        let gate = try #require(rig.submitter.queue.makeCommandBuffer())
        gate.enqueue()
        let submitter = rig.submitter
        let inner = submitter.onCompletion
        let outcome = await withCheckedContinuation { (continuation: CheckedContinuation<CommandBufferOutcome, Never>) in
            submitter.onCompletion = { id, outcome in
                inner?(id, outcome)
                submitter.onCompletion = inner
                continuation.resume(returning: outcome)
            }
            rig.source.next = LiveRig.frame(7)
            rig.loop.setNeedsFrame()
            rig.link.fire()
            #expect(rig.loop.stats.framesEncoded == 1)
            // What the frame's completion hands out when its command buffer failed.
            submitter.deliverCapture(of: SubmissionID(value: 0), .failed(.other(code: 5)))
            #expect(captures.failures == [.gpuFailure("capture: the frame's command buffer failed")])
            gate.commit()
        }
        // The frame's own completion finds nothing left to hand out: the callback was called once.
        #expect(outcome == .completed && captures.results.count == 1)
        submitter.deliverCapture(of: SubmissionID(value: 0), .completed)
        #expect(captures.results.count == 1)
    }

    @Test func `E-DBG-5 a refused frame keeps the capture armed for the next`() {
        let rig = LoopRig()
        rig.loop.debugRecording = true
        let captures = Captures()
        rig.loop.captureNextFrame { captures.take($0) }
        rig.submitter.refusal = .missingTexture("absent")
        rig.loop.setNeedsFrame()
        rig.link.fire()
        #expect(rig.frames == 0 && captures.results.isEmpty && rig.submitter.armed.count == 1)
        rig.submitter.refusal = nil
        rig.loop.setNeedsFrame()
        rig.settle()
        #expect(rig.frames == 1 && captures.images.count == 1 && rig.submitter.armed.isEmpty)
    }

    @Test(.requiresGPU) func `E-DBG-5 recording sets the layer's framebufferOnly and turning it off restores the engine's`() async throws {
        let rig = try await LiveRig()
        #expect(rig.layer.framebufferOnly && LayerConfiguration.engine.framebufferOnly)
        rig.loop.debugRecording = true
        #expect(!rig.layer.framebufferOnly)
        // The drawables it vends now can be read back.
        #expect(await rig.present(LiveRig.frame(0)) == .completed)
        rig.loop.debugRecording = false
        #expect(rig.layer.framebufferOnly)
        #expect(LayerConfiguration(snapshotOf: rig.layer) == .engine)
        // The surface reads and writes the layer's own flag.
        let surface = MetalLayerSurface(layer: rig.layer, device: try LoopGPUTests.device())
        #expect(surface.framebufferOnly)
        surface.framebufferOnly = false
        #expect(!rig.layer.framebufferOnly && !surface.framebufferOnly)
        // The fake layer is told the same.
        let fake = LoopRig()
        fake.loop.debugRecording = true
        #expect(!fake.layer.framebufferOnly)
        fake.loop.debugRecording = false
        #expect(fake.layer.framebufferOnly)
    }

    @Test(.requiresGPU) func `E-DBG-5 control a capture of the frame before fails the comparison`() async throws {
        let rig = try await LiveRig()
        rig.loop.debugRecording = true
        let captures = Captures()
        rig.loop.captureNextFrame { captures.take($0) }
        #expect(await rig.present(LiveRig.frame(0)) == .completed)
        #expect(await rig.present(LiveRig.frame(1)) == .completed)
        let renderer = try await HarnessGPU.makeRenderer()
        let presented = try renderer.render(LiveRig.frame(1), target: LiveRig.target)
        let before = try #require(captures.images.first)
        let control = try GoldenCheck.control(
            before, against: presented, tier: .nearExact(.exact), breaking: "the capture of the frame before the one presented")
        #expect(control.passed, "\(control.summary)")
        // The capture of the frame presented passes the same comparison.
        let again = Captures()
        rig.loop.captureNextFrame { again.take($0) }
        #expect(await rig.present(LiveRig.frame(1)) == .completed)
        #expect(try matchesExactly(try #require(again.images.first), presented))
    }
}
#endif
