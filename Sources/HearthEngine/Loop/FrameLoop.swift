import Foundation
import Metal
import QuartzCore
import os

/// What the host draws. The loop asks for one frame per encoded frame, never in between (E-API-2).
@MainActor
public protocol FrameSource: AnyObject {
    /// Whether anything moves without the host saying so. Read on every tick and on every input change; a change
    /// from `.still` to `.ambient` needs a `setNeedsFrame` to wake a paused loop.
    var motion: ContentMotion { get }
    /// The frame for this moment, as an immutable value: the encode reads only it.
    func frame(for context: FrameContext) -> FrameDescription
}

/// The moment a frame is for: engine time from the link's target timestamp, whether ambience runs, and the
/// display scale of the layout it is drawn at.
public struct FrameContext: Sendable, Hashable {
    /// Time, step and discontinuity of this frame (E-TIME-2..4).
    public var clock: FrameClock
    /// Ambient effects run (false under thermal `.critical`, E-RATE-1, and while the host is paused).
    public var ambience: Bool
    /// Device pixels per point of the last `layoutChanged(size:scale:)`: the scale a frame's `Camera` is built
    /// with, so the host states it once, to the loop (E-HOST-2).
    public var pixelsPerPoint: Double

    public var time: EngineTime { clock.time }

    public init(clock: FrameClock, ambience: Bool, pixelsPerPoint: Double = 1) {
        self.clock = clock
        self.ambience = ambience
        self.pixelsPerPoint = pixelsPerPoint
    }
}

/// The frame the loop last handed to the display: what a host reads to place its own views over the picture
/// that is on its way to the glass, not over the state it has moved on to since (E-CAM-6).
public struct PresentedFrame: Sendable, Hashable {
    /// The engine time the frame was built for.
    public let time: EngineTime
    /// The frame's camera, `nil` for a frame in target pixels. `camera.viewPoint(of:)` is where a world point
    /// of that frame is in the view.
    public let camera: Camera?
    /// The frame's pick queries (D17, E-PICK-5): what is under a point and inside a rectangle, and the tile under
    /// a point, as that frame drew them. Synchronous and on the CPU: a query reads this value, waits for no
    /// frame in flight and requests none.
    public let picking: Picking
}

/// Why a command buffer failed. `notPermitted` and `accessRevoked` mean the app lost the GPU (backgrounded).
public enum CommandBufferFailure: Sendable, Hashable {
    case notPermitted
    case accessRevoked
    case other(code: Int)
}

/// Something the loop reports instead of trapping (invariant 5).
public enum EngineEvent: Sendable, Equatable {
    case warning(EngineWarning)
    /// A command buffer completed with an error (E-LIFE-2). Logged; the loop pauses for GPU loss.
    case commandBufferFailed(CommandBufferFailure)
    /// The host's frame was refused before any GPU work (a missing texture, a malformed quad).
    case frameRefused(EngineError)
    /// A memory warning purged `FrameLoop.textures` at this level, releasing `bytes` accounted bytes (E-MEM-3).
    /// The purged textures are non-resident until the host loads them again. The event is sent for every
    /// warning, with 0 bytes when the level found nothing to release: a warning while a preload runs and before
    /// a frame has named what it loaded releases none of it (E-MEM-6).
    case texturesPurged(PurgeLevel, bytes: Int)
    /// Loads into `FrameLoop.textures` did not fit its budget, and these textures, the least recently used, were
    /// evicted to make room (E-MEM-7). They are non-resident until the host loads them again. Sent once per
    /// eviction, with the ids in name order, when the loop next draws a frame and before it asks the host for
    /// that frame; evictions of several loads since the frame before are one event. An id the host has started
    /// to load or replace again, or has unloaded, by then is left out. A purge is not reported here.
    case texturesEvicted([TextureID])
}

/// Which display link drives the loop (D9).
public enum DisplayLinkKind: Sendable, Hashable {
    /// `CAMetalDisplayLink`, Apple's recommended path. The default.
    case metalDisplayLink
    /// `CADisplayLink` with `present(afterMinimumDuration:)` at the measured rate (iOS only): the switch for the
    /// `CAMetalDisplayLink` hangs other engines saw on older iOS (`research/engine-pitfalls.md` 1.1).
    case displayLink
}

public struct FrameLoopConfiguration: Sendable, Hashable {
    public var link: DisplayLinkKind
    /// Above 60 Hz while interacting, on displays that can (E-RATE-1, E-PLIST-1).
    public var highRateAllowed: Bool
    /// Engine time at the first frame: the host's absolute time, so animation phases continue across launches.
    public var start: EngineTime
    /// The display's maximum rate. 120 covers 60 Hz displays too: their rates are also 120 / n.
    public var maximumFramesPerSecond: Int
    public var restrictions: GPURestrictions
    /// What a frame does with a missing or non-resident texture. The loop never waits for a load and never reloads
    /// on its own: a non-resident texture draws as `options.nonResident` says (E-TEX-5).
    public var options: RenderOptions
    public var idiom: DeviceIdiom
    /// Bounds the bytes of resident pages in `FrameLoop.textures` (E-MEM-1); the host chooses it. Negative reads 0.
    public var textureBudget: Int

    public init(
        link: DisplayLinkKind = .metalDisplayLink, highRateAllowed: Bool = false, start: EngineTime = .zero,
        maximumFramesPerSecond: Int = 120, restrictions: GPURestrictions = .none, options: RenderOptions = RenderOptions(),
        idiom: DeviceIdiom = .current, textureBudget: Int = .max
    ) {
        self.link = link
        self.highRateAllowed = highRateAllowed
        self.start = start
        self.maximumFramesPerSecond = maximumFramesPerSecond
        self.restrictions = restrictions
        self.options = options
        self.idiom = idiom
        self.textureBudget = textureBudget
    }
}

/// Counts for audits: what the loop did since it was made.
public struct FrameLoopStats: Sendable, Hashable {
    public var ticks = 0
    public var framesEncoded = 0
    public var sourceCalls = 0
    /// Drawables of a stale size released unpresented (E-LIFE-4).
    public var staleDrawablesSkipped = 0
    /// Writes of the layer's `drawableSize`: one per layout change, never per frame (E-LIFE-4).
    public var drawableSizeWrites = 0
    public var waitsUntilScheduled = 0
    /// Frames the display reported on the glass, with a `presentedTime` (D-PACE-1, HE-162).
    public var framesDisplayed = 0
    /// Frames handed to the display that the display reported never presented (`presentedTime` 0).
    public var presentsDropped = 0
    /// The `presentedTime` of the frame last reported on the glass: host seconds, the drawable's, not a clock the
    /// engine reads. `nil` until one is.
    public var lastPresentedTime: Double?

    public init() {}
}

/// A frame the display reported on (HE-162, D-PACE-1): the engine time it was built for and the time it reached the
/// glass. For the harness's device run; a host reads the counts in `FrameLoopStats`.
package struct DisplayedFrame: Sendable, Hashable {
    /// The engine time the frame was built for (its link target).
    package let time: EngineTime
    /// Host seconds at which the frame reached the glass, `CAMetalDrawable.presentedTime`; 0 when it never did.
    package let presentedTime: Double

    /// Whether the frame reached the glass: a `presentedTime` above 0.
    package var presented: Bool { presentedTime > 0 }
}

/// A submitted frame whose command buffer completed (HE-187, E-BENCH-13): the engine time it was built for and the
/// times Metal reports for its command buffer. For the harness's device run, which tells a frame late on the GPU
/// from one late after it. The times are Metal's, as `presentedTime` is the drawable's: no clock is read.
package struct CompletedFrame: Sendable, Hashable {
    /// The engine time the frame was built for (its link target).
    package let time: EngineTime
    /// Host seconds, `MTLCommandBuffer.gpuStartTime` and `gpuEndTime`, as Metal gave them (0 when it has none).
    package let gpuStartTime: Double
    package let gpuEndTime: Double
}

/// A point the on-screen frame path passes, once each per frame it submits and in this order (HE-182, E-BENCH-10):
/// what a host's stopwatch reads to break the CPU time of a frame into phases. The engine reads no clock
/// (invariant 1); it calls the hook it is handed and nothing else, and the hook sees no value of the frame. A frame
/// refused part way has passed the points before its refusal only.
package enum FramePhase: Int, CaseIterable, Sendable, Hashable {
    /// The plan is about to sort the sprites: the submit's checks, the pinned table, the ground and the quads are
    /// planned.
    case sortBegins
    /// The sprites are sorted, the box sort and its cache included.
    case sorted
    /// The plan is built (the sprites' layers, the bars, the batches) and its texture use recorded.
    case planned
    /// The plan's instances are in the frame's buffer of the ring.
    case written
    /// The frame's command buffer is made and the plan encoded into it.
    case encoded
    /// What follows the frame (on screen, the present) is added and the command buffer committed.
    case committed
}

/// What the frame path calls at each `FramePhase` (`FrameLoop.onPhase`).
package typealias FramePhaseMark = (FramePhase) -> Void

/// One display-link callback: when it fired, the time the frame is for, and the drawable when the link vends one.
struct LinkTick {
    var timestamp: Double
    var targetTimestamp: Double
    var drawable: (any FrameDrawable)?
}

/// A drawable the loop can size-check and hand to a submitter.
@MainActor
protocol FrameDrawable: AnyObject {
    var pixelWidth: Int { get }
    var pixelHeight: Int { get }
    /// Registers `handler`, called once, from any thread, when the display is done with the drawable, with its
    /// `presentedTime`: host seconds it reached the glass, 0 when it never did. Registered before the present.
    func addPresentedHandler(_ handler: @escaping @Sendable (Double) -> Void)
}

/// The layer the loop draws into.
@MainActor
protocol DrawableLayer: AnyObject {
    var drawableSize: CGSize { get set }
    func nextDrawable() -> (any FrameDrawable)?
    #if HEARTH_DEBUG_REPORT
    /// Whether its drawables are only rendered to: false while the loop records, so that a capture can read one
    /// back (HE-89, E-DBG-5).
    var framebufferOnly: Bool { get set }
    #endif
}

/// A display link, from the loop's side.
@MainActor
protocol DisplayLinkDriver: AnyObject {
    var onTick: ((LinkTick) -> Void)? { get set }
    var isPaused: Bool { get set }
    var preferredRange: FrameRateRange { get set }
    func invalidate()
}

struct SubmissionID: Sendable, Hashable {
    var value: Int
}

/// How a command buffer ended.
enum CommandBufferOutcome: Sendable, Hashable {
    case completed
    case failed(CommandBufferFailure)
}

/// The loop's seam to the GPU.
@MainActor
protocol FrameSubmitter: AnyObject {
    /// Called on the main actor when a submitted frame's command buffer completes.
    var onCompletion: ((SubmissionID, CommandBufferOutcome) -> Void)? { get set }
    /// Called on the main actor when the display reports a submitted frame's drawable: its id and `presentedTime`
    /// (0 when it never reached the glass). The submitter registers the drawable's presented handler before the
    /// present (HE-162).
    var onPresentation: ((SubmissionID, Double) -> Void)? { get set }
    /// Called on the main actor for a submitted frame whose command buffer completed, right before `onCompletion`:
    /// its id and the buffer's `gpuStartTime` and `gpuEndTime` (HE-187). A failed buffer gives none.
    var onGPUTimes: ((SubmissionID, Double, Double) -> Void)? { get set }
    /// Called at each `FramePhase` a submit passes, in order, on the main actor (HE-182).
    var onPhase: FramePhaseMark? { get set }
    var maxTextureSide: Int { get }
    /// The textures its frames sample; each frame pins its table (E-TEX-10).
    var textures: TextureLibrary { get }
    /// Plans, encodes, presents and commits one frame. Throws before any GPU work for a frame it refuses.
    func submit(_ frame: FrameDescription, to drawable: any FrameDrawable, presentAfter: Double?) throws(EngineError) -> SubmissionID
    /// The cycles of the box sort in the frame last submitted (`FramePlan.sortCycles`, E-SORT-8).
    var sortCycles: [SortCycle] { get }
    /// The pick queries of the frame last submitted (`FramePlan.picking`, E-PICK-5).
    var picking: Picking { get }
    func waitUntilScheduled(_ id: SubmissionID)
    #if HEARTH_DEBUG_REPORT
    /// Whether frames are planned recording and the frame last submitted is kept (HE-89, E-RPT-13).
    var recording: Bool { get set }
    /// The frame last submitted, with its draw list, when it was planned recording; nil when it was not, and once
    /// `recording` is turned off.
    var recorded: RecordedFrame? { get }
    /// Arms a readback of the next frame submitted, handed to `done` when its command buffer completes (E-DBG-5).
    func captureNext(_ done: @escaping FrameCaptureHandler)
    /// Fails every capture armed and not yet taken by a frame with `gpuFailure(reason)`.
    func cancelCaptures(_ reason: String)
    #endif
}

/// The on-screen engine: a display link, the frame-rate policy, the lifecycle gate and the GPU, around a
/// `CAMetalLayer` the host owns (D3, D9).
///
/// The host forwards layout, lifecycle and interaction; the loop renders on demand at the policy's rate, samples
/// time at the link's target timestamp, and never writes the host's state (invariant 8, E-LIFE-3).
@MainActor
public final class FrameLoop {
    /// Frames in flight at most: the layer's drawable count.
    static let maximumInFlight = 3

    /// The host's lifecycle. Leaving `.active` stops encoding at once; entering `.background` waits until the last
    /// buffer is scheduled. While it is `.background` no texture upload is committed: loads into `textures` wait,
    /// pending, and upload when it changes to `.inactive` or `.active`, or when the loop is invalidated
    /// (E-LIFE-5). Under `HearthHost.HostView` on macOS, where `.background` is a window out of sight and the GPU
    /// stays the app's, uploads go on.
    public var lifecycle: Lifecycle = .active {
        didSet { lifecycleChanged() }
    }

    /// Whether texture uploads wait while `lifecycle` is `.background` (E-LIFE-5). True where the background
    /// is one the platform forbids GPU work in, which is what a host that sets `lifecycle` from its scene phase
    /// means by it. A host view whose `.background` only says that nothing is seen sets it to false:
    /// `HearthHost.HostView` does, for an occluded window. Then no load into `textures` waits for the lifecycle,
    /// and an upload that loses the GPU throws `gpuFailure`, as in a library without a loop. Frames stop in
    /// `.background` either way.
    package var uploadsWaitInBackground = true {
        didSet { tellUploads() }
    }

    /// The user is touching the content (pan, zoom, tap feedback): the interaction rate.
    public var interacting = false {
        didSet { applyRate() }
    }

    /// The host's own pause. The engine reads it (a paused host gets no ambience frames; interaction and
    /// `setNeedsFrame` still draw) and never writes it.
    public var isPaused = false {
        didSet { applyRate() }
    }

    /// What the content needs from the display, for the host to match its overlays to (E-RATE-3).
    public private(set) var contentRate: FrameRate = .paused

    public private(set) var stats = FrameLoopStats()

    /// The last frame submitted for presentation, `nil` until there is one. It changes when a frame is
    /// submitted and at no other time: a frame the engine refused leaves it, and reading it requests nothing
    /// (E-CAM-6). An overlay pinned to the world is placed with `presented?.camera?.viewPoint(of:)`.
    public private(set) var presented: PresentedFrame?

    /// Called with the new `presented` each time it is written: once per frame handed to the display, never for
    /// a refused frame or a tick that drew nothing (E-HOST-4). On the main actor, inside the link's callback, after
    /// the loop's own bookkeeping; a host view (`HearthHost.HostView`) forwards it.
    public var onPresented: ((PresentedFrame) -> Void)?

    #if HEARTH_DEBUG_REPORT
    /// Debug builds only (HE-89, E-DBG-4): whether the loop keeps what the frame report of the presented frame needs
    /// (`debugFrame`) and lets that frame be captured (`captureNextFrame`). Off by default, so a debug build plans
    /// as a release build does until a host's control interface asks. On, every frame is planned recording and the
    /// layer's drawables are no longer framebuffer-only (a drawable that is cannot be read back); off, `debugFrame`
    /// is nil, the layer is `LayerConfiguration.engine`'s again and a capture still armed fails. Setting it
    /// requests no frame (E-RATE-2).
    public var debugRecording = false {
        didSet {
            guard debugRecording != oldValue else { return }
            submitter.recording = debugRecording
            layer.framebufferOnly = debugRecording ? false : LayerConfiguration.engine.framebufferOnly
            if !debugRecording {
                debugFrame = nil
                submitter.cancelCaptures("capture: debugRecording was turned off")
            }
        }
    }

    /// Debug builds only: the frame last submitted for presentation while `debugRecording` was on, as its frame
    /// report needs it (`FrameReport(presented:name:view:)` in HearthHarness, E-RPT-13). Written with `presented`,
    /// when a submit succeeds and at no other time, before `onPresented` is called; a refused frame leaves it. Nil
    /// while recording is off.
    public private(set) var debugFrame: DebugFrame?

    /// Set by `invalidate()`: no frame comes after it, so a capture armed later would never be called back.
    private var invalidated = false
    #endif

    /// Called once per submitted frame the display reports on, on the main actor, after `stats` counted it: the
    /// frame's engine time and its `presentedTime` (HE-162). Reports come in the order the display gives them.
    package var onDisplayed: ((DisplayedFrame) -> Void)?

    /// Called once per submitted frame whose command buffer completed, on the main actor, before the loop's own
    /// completion bookkeeping: the frame's engine time and its command buffer's GPU times (HE-187, E-BENCH-13).
    /// Completions come in the order Metal gives them; a failed buffer gives none.
    package var onCompleted: ((CompletedFrame) -> Void)?

    /// Called at each `FramePhase` the frame path passes, in order, inside the link's callback between the host's
    /// `frame(for:)` and `onPresented` (HE-182, E-BENCH-10): for the harness's device run, whose stopwatch breaks the
    /// frame's CPU time into phases. The submitter's own hook; nil, the frame path calls nothing.
    package var onPhase: FramePhaseMark? {
        get { submitter.onPhase }
        set { submitter.onPhase = newValue }
    }

    /// Every texture the loop's frames sample: load, replace, preload, unload, purge and accounting. A frame naming
    /// a texture still loading draws without it (or the placeholder of `configuration.options`) and never waits.
    public var textures: TextureLibrary { submitter.textures }

    private let link: any DisplayLinkDriver
    private let layer: any DrawableLayer
    let submitter: any FrameSubmitter
    private let source: any FrameSource
    private let configuration: FrameLoopConfiguration
    private let events: (EngineEvent) -> Void
    private let systemConditions: SystemConditions?
    let memoryWarnings: MemoryWarnings?
    private var lowPower = false
    private var thermal = ThermalLevel.nominal
    private var gate = LifecycleGate()
    private var clock: FrameClock
    private var estimator: RateEstimator
    private var needsFrame = false
    private var size: PixelSize?
    /// The scale of the last layout that has a drawable.
    private var pixelsPerPoint = 1.0
    private var inFlight = 0
    private var lastSubmission: SubmissionID?
    /// The activation each frame in flight was submitted in (`LifecycleGate.activation`) and the engine time it was
    /// built for (HE-187).
    private var submittedIn: [SubmissionID: (activation: Int, time: EngineTime)] = [:]
    /// The engine time of each submitted frame whose presentation the display has not reported yet, and may still:
    /// bounded by `forgetPresentations(before:)`, so a drawable that never reports leaks nothing.
    private var awaitingPresentation: [SubmissionID: EngineTime] = [:]
    /// Ids below it are no longer awaited: every entry under it has been dropped.
    private var presentationFloor = 0
    /// The last refusal reported, so a frame refused on every tick is logged once.
    private var lastRefusal: EngineError?
    /// The sort cycles of the last frame submitted, so a cycle that lasts is reported once (E-SORT-8).
    /// Ordered as the sort orders them (by band, then ids), so equal lists are equal sets.
    private var lastSortCycles: [SortCycle] = []

    private static let log = Logger(subsystem: "HearthEngine", category: "FrameLoop")

    /// Configures `layer` for `device`, warms every pipeline off the main thread, and starts a paused link.
    ///
    /// Throws `noDevice` for nil and `gpuFailure` when the warm-up fails. Startup warnings (E-PLIST-1) go to
    /// `events` and the log before this returns.
    public convenience init(
        layer: CAMetalLayer, device: MTLDevice?, configuration: FrameLoopConfiguration = FrameLoopConfiguration(),
        source: any FrameSource, events: @escaping @MainActor (EngineEvent) -> Void = { _ in }
    ) async throws(EngineError) {
        guard let device else {
            throw .noDevice
        }
        // The drawable's format only: the harness's rgba8 set would double the warm-up for nothing on screen.
        let warmup = try await MetalBackend.warm(
            device: device, restrictions: configuration.restrictions, targetFormats: [MetalFrameSubmitter.drawableFormat])
        let backend = try MetalBackend(device: device, warmup: warmup)
        let surface = MetalLayerSurface(layer: layer, device: device)
        let submitter = try MetalFrameSubmitter(
            backend: backend, options: configuration.options, textureBudget: configuration.textureBudget)
        let link = makeDisplayLink(configuration.link, layer: layer)
        self.init(
            link: link, layer: surface, submitter: submitter, source: source, configuration: configuration,
            info: Bundle.main.infoDictionary, systemConditions: SystemConditions(),
            memoryWarnings: MemoryWarnings(observingSystem: true), events: events)
    }

    init(
        link: any DisplayLinkDriver, layer: any DrawableLayer, submitter: any FrameSubmitter, source: any FrameSource,
        configuration: FrameLoopConfiguration, info: [String: Any]?, systemConditions: SystemConditions? = nil,
        memoryWarnings: MemoryWarnings? = nil, events: @escaping (EngineEvent) -> Void
    ) {
        self.link = link
        self.layer = layer
        self.submitter = submitter
        self.source = source
        self.configuration = configuration
        self.events = events
        self.systemConditions = systemConditions
        self.memoryWarnings = memoryWarnings
        clock = FrameClock(start: configuration.start)
        estimator = RateEstimator(maximumFramesPerSecond: configuration.maximumFramesPerSecond)
        link.isPaused = true
        link.onTick = { [weak self] tick in self?.tick(tick) }
        submitter.onCompletion = { [weak self] id, outcome in self?.completed(id, outcome) }
        submitter.onPresentation = { [weak self] id, presentedTime in self?.displayed(id, presentedTime) }
        submitter.onGPUTimes = { [weak self] id, start, end in self?.gpuTimed(id, start: start, end: end) }
        systemConditions?.onChange = { [weak self] lowPower, thermal in self?.setSystem(lowPower: lowPower, thermal: thermal) }
        memoryWarnings?.onWarning = { [weak self] level in self?.memoryWarning(level) }
        if let systemConditions {
            lowPower = systemConditions.lowPower
            thermal = systemConditions.thermal
        }
        for warning in HostChecks.startupWarnings(
            info: info, idiom: configuration.idiom, highRateAllowed: configuration.highRateAllowed)
        {
            emit(.warning(warning))
        }
        // The loop keeps its library's upload gate from here to `invalidate()`, unless a host view says its
        // background keeps the GPU.
        tellUploads()
        applyRate()
    }

    /// Asks for one frame: the content changed. Several requests before the next tick draw one frame.
    public func setNeedsFrame() {
        needsFrame = true
        applyRate()
    }

    #if HEARTH_DEBUG_REPORT
    /// Debug builds only (HE-89, E-DBG-5): reads back the next frame the loop submits, as it was drawn into its
    /// drawable, and hands it to `done` on the main actor when that frame's command buffer completes. Requests no
    /// frame: the capture waits for the next one the loop draws anyway (E-RATE-2), and adds none. Captures armed
    /// before one frame all get that frame; a refused frame leaves them armed. `done` is called once, with
    /// `gpuFailure` and a `capture:` reason when there is no image: at once when the loop was invalidated or
    /// `debugRecording` is off; when recording is turned off or the loop invalidated before a frame took the
    /// capture; when the drawable is still framebuffer-only (the host set the layer back); when the frame's command
    /// buffer failed.
    public func captureNextFrame(_ done: @escaping @MainActor (Result<PixelImage, EngineError>) -> Void) {
        guard !invalidated else {
            done(.failure(.gpuFailure("capture: the loop was invalidated")))
            return
        }
        guard debugRecording else {
            done(.failure(.gpuFailure("capture: debugRecording is off")))
            return
        }
        submitter.captureNext(done)
    }
    #endif

    /// The host's view changed size or display scale. The only place the drawable size is written (E-LIFE-4),
    /// and where the display scale is stated: the frames that follow carry it as `FrameContext.pixelsPerPoint`
    /// (E-HOST-2). A scale that changes at an unchanged pixel size asks for a frame and writes no drawable size.
    public func layoutChanged(size points: CGSize, scale: CGFloat) {
        let next = PixelSize(points: points, scale: scale, maxSide: submitter.maxTextureSide)
        let resized = next != size
        let rescaled = next != nil && Double(scale) != pixelsPerPoint
        guard resized || rescaled else { return }
        if rescaled {
            pixelsPerPoint = Double(scale)
            needsFrame = true
        }
        if resized {
            size = next
            if let next {
                layer.drawableSize = next.cgSize
                stats.drawableSizeWrites += 1
                needsFrame = true
            }
        }
        applyRate()
    }

    /// The run loop keeps a display link alive and firing after its owner is gone, so a loop released without
    /// `invalidate()` invalidates on its way out.
    isolated deinit {
        invalidate()
    }

    /// Stops the link and the observers for good, and lets go of the library's upload gate: a load waiting for
    /// the host's return goes on now, since nobody will tell the library of the return, and from here `textures`
    /// is a library without a loop (no load waits; an upload that loses the GPU throws `gpuFailure`).
    public func invalidate() {
        link.invalidate()
        systemConditions?.invalidate()
        memoryWarnings?.invalidate()
        textures.leaveUploads(forGood: true)
        // Frames still in flight are not waited for: a report that comes after this is ignored.
        awaitingPresentation.removeAll()
        #if HEARTH_DEBUG_REPORT
        // No frame will take a capture still armed, nor one armed from here on.
        invalidated = true
        submitter.cancelCaptures("capture: the loop was invalidated")
        #endif
    }

    /// The number of submitted frames whose presentation report is still awaited (HE-162): at most
    /// `2 * maximumInFlight + 1` while completions come.
    var framesAwaitingPresentation: Int { awaitingPresentation.count }

    /// A memory warning: purge the textures at `level` and tell the host, in any lifecycle state. No frame is
    /// requested: frames in flight keep their pinned pages until they complete (D20), and the next frame the host
    /// asks for draws what is resident (E-MEM-3).
    func memoryWarning(_ level: PurgeLevel) {
        let released = textures.purge(level)
        emit(.texturesPurged(level, bytes: released))
    }

    /// Low Power Mode and thermal state, from `SystemConditions` or a test.
    func setSystem(lowPower: Bool, thermal: ThermalLevel) {
        self.lowPower = lowPower
        self.thermal = thermal
        applyRate()
    }

    var conditions: FrameConditions {
        FrameConditions(
            interacting: interacting, motion: isPaused ? .still : source.motion, lowPower: lowPower, thermal: thermal,
            highRateAllowed: configuration.highRateAllowed)
    }

    /// The rate the link runs at and whether it runs at all.
    private func applyRate() {
        contentRate = FramePolicy.rate(for: conditions)
        guard gate.canEncode, size != nil else {
            link.isPaused = true
            return
        }
        switch contentRate {
        case .paused:
            link.preferredRange = FramePolicy.interaction
            link.isPaused = !needsFrame
        case .running(let range, _):
            link.preferredRange = range
            link.isPaused = false
        }
    }

    /// Texture uploads stop for the background only (E-LIFE-5): an inactive app may use the GPU, and a preload
    /// must not stall behind Control Centre. And only for a background that takes the GPU away: where it does
    /// not, the loop does not keep the gate at all, so nothing waits there for a return that cures nothing.
    private func tellUploads() {
        if uploadsWaitInBackground {
            textures.setUploads(open: lifecycle != .background)
        } else {
            textures.leaveUploads(forGood: false)
        }
    }

    private func lifecycleChanged() {
        // Closed before anything else, so no load commits past here.
        tellUploads()
        if gate.enter(lifecycle), let lastSubmission {
            submitter.waitUntilScheduled(lastSubmission)
            stats.waitsUntilScheduled += 1
        }
        applyRate()
    }

    func tick(_ tick: LinkTick) {
        stats.ticks += 1
        estimator.add(timestamp: tick.timestamp, targetTimestamp: tick.targetTimestamp)
        let rate = FramePolicy.rate(for: conditions)
        let running = rate != .paused
        guard gate.canEncode, let size, needsFrame || running else {
            applyRate()
            return
        }
        guard inFlight < FrameLoop.maximumInFlight, let drawable = tick.drawable ?? layer.nextDrawable() else { return }
        guard drawable.pixelWidth == size.width, drawable.pixelHeight == size.height else {
            // A drawable from before the last layout: released unpresented, never stretched. Ask again.
            stats.staleDrawablesSkipped += 1
            needsFrame = true
            return
        }
        clock.advance(to: tick.targetTimestamp)
        var ambience = false
        if case .running(_, let on) = rate {
            ambience = on && !isPaused
        }
        // What the budget evicted since the frame before, told before the host builds this one (E-MEM-7). Only a
        // tick that draws takes it: the library keeps it meanwhile, and a loop that draws nothing shows nothing.
        let evicted = textures.takeEvictions()
        if !evicted.isEmpty {
            emit(.texturesEvicted(evicted))
        }
        let frame = source.frame(for: FrameContext(clock: clock, ambience: ambience, pixelsPerPoint: pixelsPerPoint))
        stats.sourceCalls += 1
        needsFrame = false
        let presentAfter = configuration.link == .displayLink ? estimator.presentInterval : nil
        do {
            let id = try submitter.submit(frame, to: drawable, presentAfter: presentAfter)
            lastSubmission = id
            let shown = PresentedFrame(time: clock.time, camera: frame.camera, picking: submitter.picking)
            presented = shown
            #if HEARTH_DEBUG_REPORT
            debugFrame = submitter.recorded.map { DebugFrame(time: clock.time, recorded: $0) }
            #endif
            submittedIn[id] = (gate.activation, clock.time)
            awaitingPresentation[id] = clock.time
            inFlight += 1
            stats.framesEncoded += 1
            lastRefusal = nil
            // A cycle the frame before did not have is reported, one warning each: compared as values, so a
            // second cycle beside a lasting one, and a cycle that gained or lost a box, are new.
            // Arrays, not sets: nothing is allocated per frame, and a lasting cycle costs one comparison.
            let cycles = submitter.sortCycles
            if cycles != lastSortCycles {
                for cycle in cycles where !lastSortCycles.contains(cycle) {
                    emit(.warning(.sortCycle(cycle)))
                }
                lastSortCycles = cycles
            }
            onPresented?(shown)
        } catch {
            if error != lastRefusal {
                emit(.frameRefused(error))
            }
            lastRefusal = error
        }
        applyRate()
    }

    private func completed(_ id: SubmissionID, _ outcome: CommandBufferOutcome) {
        inFlight = Swift.max(0, inFlight - 1)
        let activation = submittedIn.removeValue(forKey: id)?.activation
        forgetPresentations(before: id.value - FrameLoop.maximumInFlight)
        guard case .failed(let failure) = outcome else { return }
        // A frame whose command buffer failed is not waited for on the glass.
        awaitingPresentation[id] = nil
        emit(.commandBufferFailed(failure))
        switch failure {
        case .notPermitted, .accessRevoked:
            gate.revoke(submittedIn: activation ?? gate.activation)
            applyRate()
        case .other:
            break
        }
    }

    /// A frame in flight's command buffer completed with these GPU times (HE-187): handed to `onCompleted` with the
    /// frame's engine time. The submitter tells it before the completion, while the frame is still in flight; an
    /// id that is not (never submitted, completed before) is ignored, and nothing is looked up while nobody listens.
    func gpuTimed(_ id: SubmissionID, start: Double, end: Double) {
        guard let onCompleted, let time = submittedIn[id]?.time else { return }
        onCompleted(CompletedFrame(time: time, gpuStartTime: start, gpuEndTime: end))
    }

    /// Stops waiting for the presentation of every frame with an id below `floor` (HE-162). Called with the id of
    /// each completed frame less `maximumInFlight`: a frame more than that many submissions older than one that
    /// completed has had its drawable replaced on the glass long since (the layer has `maximumInFlight` drawables,
    /// and each newer frame needed one), so a report still missing for it is one the display will not send, as for
    /// a layer on no display. Allocation-free: the floor only rises, and each id is dropped once.
    private func forgetPresentations(before floor: Int) {
        while presentationFloor < floor {
            awaitingPresentation[SubmissionID(value: presentationFloor)] = nil
            presentationFloor += 1
        }
    }

    /// The display reported a submitted frame's drawable (HE-162): counted, and handed to `onDisplayed` with the
    /// frame's engine time. An id the loop does not wait for (reported before, never submitted, or dropped by
    /// `forgetPresentations(before:)`, a failed completion or `invalidate()`) is ignored.
    func displayed(_ id: SubmissionID, _ presentedTime: Double) {
        guard let time = awaitingPresentation.removeValue(forKey: id) else { return }
        let frame = DisplayedFrame(time: time, presentedTime: presentedTime)
        if frame.presented {
            stats.framesDisplayed += 1
            stats.lastPresentedTime = presentedTime
        } else {
            stats.presentsDropped += 1
        }
        onDisplayed?(frame)
    }

    private func emit(_ event: EngineEvent) {
        FrameLoop.log.warning("\(String(describing: event), privacy: .public)")
        events(event)
    }
}
