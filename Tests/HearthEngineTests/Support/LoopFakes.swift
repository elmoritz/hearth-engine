import Foundation
import Testing

@testable import HearthEngine

/// A display link the test fires by hand: no run loop, no clock.
@MainActor
final class FakeLink: DisplayLinkDriver {
    var onTick: ((LinkTick) -> Void)?
    var isPaused = false
    var preferredRange = FrameRateRange(minimum: 0, maximum: 0, preferred: 0)
    var invalidated = false
    /// The next callback's target, advanced by each `fire`.
    var now = 1_000.0

    func invalidate() {
        invalidated = true
    }

    /// One callback `interval` seconds after the previous one, as `CADisplayLink` reports it.
    func fire(interval: Double = 1.0 / 60, drawable: (any FrameDrawable)? = nil) {
        let timestamp = now
        now += interval
        onTick?(LinkTick(timestamp: timestamp, targetTimestamp: now, drawable: drawable))
    }

    func fire(times: Int, interval: Double = 1.0 / 60) {
        for _ in 0..<times {
            fire(interval: interval)
        }
    }
}

/// A drawable whose presented handlers run when the test says it reached the glass (HE-162).
@MainActor
final class FakeDrawable: FrameDrawable {
    let pixelWidth: Int
    let pixelHeight: Int
    private(set) var presentedHandlers: [@Sendable (Double) -> Void] = []

    init(_ size: CGSize) {
        pixelWidth = Int(size.width)
        pixelHeight = Int(size.height)
    }

    func addPresentedHandler(_ handler: @escaping @Sendable (Double) -> Void) {
        presentedHandlers.append(handler)
    }

    /// The display is done with the drawable: on the glass at `presentedTime`, or never (0). Each handler runs
    /// once, as Metal runs them.
    func present(at presentedTime: Double) {
        let handlers = presentedHandlers
        presentedHandlers = []
        for handler in handlers {
            handler(presentedTime)
        }
    }
}

/// A layer that vends drawables of its current size, or of a fixed stale size, and keeps each it vended.
@MainActor
final class FakeLayer: DrawableLayer {
    var drawableSize = CGSize.zero
    var stale: CGSize?
    var vends = true
    private(set) var vended: [FakeDrawable] = []

    func nextDrawable() -> (any FrameDrawable)? {
        guard vends else { return nil }
        let drawable = FakeDrawable(stale ?? drawableSize)
        vended.append(drawable)
        return drawable
    }

    #if HEARTH_DEBUG_REPORT
    /// What the loop set: framebuffer-only, as the engine configures a layer, until it records (HE-89).
    var framebufferOnly = true
    #endif
}

/// A GPU that records what it was asked and completes when the test says so.
@MainActor
final class FakeSubmitter: FrameSubmitter {
    var onCompletion: ((SubmissionID, CommandBufferOutcome) -> Void)?
    var onPresentation: ((SubmissionID, Double) -> Void)?
    var onGPUTimes: ((SubmissionID, Double, Double) -> Void)?
    var onPhase: FramePhaseMark?
    /// The phases a submit tells `onPhase`, in the order given: none unless a test says (HE-182). A refused submit
    /// tells the first `phasesBeforeRefusal` of them and then throws.
    var phases: [FramePhase] = []
    var phasesBeforeRefusal = 0
    var maxTextureSide = 16384
    let textures: TextureLibrary
    let pages: FakePageBackend
    var submitted: [(frame: FrameDescription, presentAfter: Double?)] = []
    var waits: [SubmissionID] = []
    var refusal: EngineError?
    /// What the fake plans with, as the real submitter plans with the loop's options.
    var options = RenderOptions()
    /// Whether a frame the plan refuses is refused, thrown as the real submitter throws it, before anything is
    /// submitted (E-LAYER-7). Off by default: the fake then refuses only what `refusal` says.
    var refusesWhatThePlanRefuses = false
    /// What the engine's sort finds in the frame last submitted: the real plan's cycles, without a plan.
    private(set) var sortCycles: [SortCycle] = []
    /// The picking of the frame last submitted: the real plan's.
    private(set) var picking = Picking()
    var duringSubmit: (() -> Void)?
    /// The broken design of the E-API-2 negative control: encode the host's live state, not the sampled frame.
    weak var encodesFrom: FakeSource?
    private(set) var pending: [SubmissionID] = []
    private var next = 0

    var lastID: SubmissionID? { next == 0 ? nil : SubmissionID(value: next - 1) }

    /// `budget` bounds the fake library; `controls` are its registry's switches for a negative control, and
    /// `uploads` its upload gate.
    init(
        budget: Int = .max, controls: TextureRegistry.Controls = TextureRegistry.Controls(), uploads: UploadGate = UploadGate()
    ) {
        (textures, pages) = TextureLibrary.fake(budget: budget, controls: controls, uploads: uploads)
    }

    func submit(_ frame: FrameDescription, to drawable: any FrameDrawable, presentAfter: Double?) throws(EngineError) -> SubmissionID {
        if let refusal {
            for phase in phases.prefix(phasesBeforeRefusal) { onPhase?(phase) }
            throw refusal
        }
        if refusesWhatThePlanRefuses {
            let target = RenderTarget(width: max(drawable.pixelWidth, 1), height: max(drawable.pixelHeight, 1))
            _ = try FramePlan(frame: frame, target: target, options: options, table: textures.pin())
        }
        for phase in phases { onPhase?(phase) }
        duringSubmit?()
        let encoded = encodesFrom.map { FrameDescription(clearColor: .black, quads: $0.quads) } ?? frame
        submitted.append((encoded, presentAfter))
        sortCycles = try SpriteOrder.sorted(of: frame.sprites, projection: frame.projection).cycles
        // The real plan's picking, against the fake library's table, as the real submitter keeps it. The fake
        // refuses only what the test tells it to, so a frame the plan would refuse (a texture the fake never
        // loaded) keeps an empty picking. A frame that plans records its use, as the real submitter does once its
        // plan exists, so a warning on a fake loop keeps what the real one would (E-MEM-3, E-MEM-6).
        let target = RenderTarget(width: max(drawable.pixelWidth, 1), height: max(drawable.pixelHeight, 1))
        let table = textures.pin()
        #if HEARTH_DEBUG_REPORT
        let records = recording
        #else
        let records = false
        #endif
        if let plan = try? FramePlan(frame: frame, target: target, options: options, table: table, recording: records) {
            textures.recordUse(plan.used, of: table)
            picking = plan.picking
            #if HEARTH_DEBUG_REPORT
            // As the real submitter keeps it (HE-89).
            recorded = records ? RecordedFrame(frame: frame, target: target, drawList: DrawList(plan: plan, frame: frame)) : nil
            #endif
        } else {
            picking = Picking()
            #if HEARTH_DEBUG_REPORT
            recorded = nil
            #endif
        }
        let id = SubmissionID(value: next)
        next += 1
        pending.append(id)
        #if HEARTH_DEBUG_REPORT
        // The frame takes the armed captures, delivered when the test completes it.
        if !armed.isEmpty {
            taken[id] = armed
            armed = []
        }
        #endif
        // As the real submitter does: the drawable's presented handler reports to the loop with the id. The fake
        // drawable runs it on the main thread, when the test presents it.
        drawable.addPresentedHandler { [weak self] presentedTime in
            MainActor.assumeIsolated { self?.onPresentation?(id, presentedTime) }
        }
        return id
    }

    func waitUntilScheduled(_ id: SubmissionID) {
        waits.append(id)
    }

    /// The frame's command buffer ended. With `gpu`, its GPU times are handed to `onGPUTimes` first, as the real
    /// submitter hands Metal's for a buffer that completed (HE-187); without, none are, as for a failed buffer.
    func complete(_ id: SubmissionID, _ outcome: CommandBufferOutcome = .completed, gpu: (start: Double, end: Double)? = nil) {
        if let gpu {
            onGPUTimes?(id, gpu.start, gpu.end)
        }
        pending.removeAll { $0 == id }
        #if HEARTH_DEBUG_REPORT
        for done in taken.removeValue(forKey: id) ?? [] {
            done(Self.capturedImage.map { .success($0) } ?? .failure(.gpuFailure("fake")))
        }
        #endif
        onCompletion?(id, outcome)
    }

    #if HEARTH_DEBUG_REPORT
    /// What the fake reads back of every frame that took a capture: one red pixel.
    static let capturedImage = try? PixelImage(width: 1, height: 1, filledWith: .red)
    var recording = false {
        didSet {
            if !recording { recorded = nil }
        }
    }
    private(set) var recorded: RecordedFrame?
    /// Captures armed and not yet taken by a frame, and those a frame took, by its id.
    private(set) var armed: [FrameCaptureHandler] = []
    private(set) var taken: [SubmissionID: [FrameCaptureHandler]] = [:]
    private(set) var cancellations: [String] = []

    func captureNext(_ done: @escaping FrameCaptureHandler) {
        armed.append(done)
    }

    func cancelCaptures(_ reason: String) {
        cancellations.append(reason)
        let waiting = armed
        armed = []
        for done in waiting {
            done(.failure(.gpuFailure(reason)))
        }
    }
    #endif

    func completeAll(_ outcome: CommandBufferOutcome = .completed) {
        for id in pending {
            complete(id, outcome)
        }
    }
}

/// The host: a frame built from its own state, a pause flag and a frame counter the engine must leave alone.
@MainActor
final class FakeSource: FrameSource {
    var motion = ContentMotion.still
    var quads = [Quad(x: 0, y: 0, width: 4, height: 4, color: .red)]
    var sprites: [Sprite] = []
    /// The grid the host's sprites stand on.
    var projection: GridProjection?
    /// The host's camera at this moment; a frame is built with the one it has when it is asked.
    var camera: Camera?
    /// The host's ground layers, as pinned snapshots.
    var tileLayers: [TileLayer.Snapshot] = []
    var contexts: [FrameContext] = []

    func frame(for context: FrameContext) -> FrameDescription {
        contexts.append(context)
        return FrameDescription(
            clearColor: .black, quads: quads, sprites: sprites, projection: projection, tileLayers: tileLayers, camera: camera)
    }
}

/// A loop over fakes, laid out at 100 x 50 points at scale 2 unless `layout` is false.
@MainActor
struct LoopRig {
    let link = FakeLink()
    let layer = FakeLayer()
    let submitter: FakeSubmitter
    let source = FakeSource()
    var events: [EngineEvent] { recorder.events }
    let recorder = EventRecorder()
    let loop: FrameLoop

    init(configuration: FrameLoopConfiguration = FrameLoopConfiguration(idiom: .mac), info: [String: Any]? = nil,
         layout: Bool = true, textureBudget: Int = .max,
         textureControls: TextureRegistry.Controls = TextureRegistry.Controls(), uploads: UploadGate = UploadGate()) {
        submitter = FakeSubmitter(budget: textureBudget, controls: textureControls, uploads: uploads)
        let recorder = self.recorder
        loop = FrameLoop(
            link: link, layer: layer, submitter: submitter, source: source, configuration: configuration, info: info,
            events: { recorder.events.append($0) })
        if layout {
            loop.layoutChanged(size: CGSize(width: 100, height: 50), scale: 2)
        }
    }

    var frames: Int { submitter.submitted.count }

    /// Draws the frame the layout asked for, so a test starts from a settled loop.
    func settle() {
        link.fire()
        submitter.completeAll()
    }
}

@MainActor
final class EventRecorder {
    var events: [EngineEvent] = []
}

/// A notification centre that counts removed observers.
final class CountingCenter: NotificationCenter, @unchecked Sendable {
    private(set) var removed = 0

    override func removeObserver(_ observer: Any) {
        removed += 1
        super.removeObserver(observer)
    }
}
