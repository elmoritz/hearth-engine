import Foundation
import Metal
import QuartzCore

/// The on-screen half of the Metal back end: plans a frame, encodes it into the drawable with the same encoder as
/// the offscreen path, presents and commits. Instances go through a ring of three buffers, one per frame in flight:
/// a frame holds its buffer until its completion is reported (`FrameSlots`), and a submit that finds none free is
/// refused, whatever the loop counted (E-API-4). Nothing waits for the GPU
/// (`research/performance-and-power.md` 2). Each frame pins the texture table of
/// `textures` when its plan is built and holds it until its command buffer completes (E-TEX-10). In debug builds
/// it also plans recording and keeps the frame's draw list while the loop asks (`recording`, E-RPT-13), and reads
/// back an armed frame in its own command buffer before the present (`captureNext`, E-DBG-5).
@MainActor
final class MetalFrameSubmitter: FrameSubmitter {
    /// The drawable's format (`LayerConfiguration.engine`), the only target format the loop warms.
    static let drawableFormat = LayerConfiguration.drawableFormat

    let backend: MetalBackend
    let options: RenderOptions
    /// The textures frames on screen sample.
    let textures: TextureLibrary
    var onCompletion: ((SubmissionID, CommandBufferOutcome) -> Void)?
    var onPresentation: ((SubmissionID, Double) -> Void)?
    var onGPUTimes: ((SubmissionID, Double, Double) -> Void)?
    /// Told each `FramePhase` a submit passes (HE-182): `sortBegins` and `sorted` by the plan, the rest here.
    var onPhase: FramePhaseMark?
    /// The box sort's cycles in the frame last submitted.
    private(set) var sortCycles: [SortCycle] = []
    /// The pick queries of the frame last submitted.
    private(set) var picking = Picking()
    /// What the box sort keeps from one frame on screen to the next (E-SORT-9): a box that stands is not tested
    /// again. A frame's order does not depend on it.
    let sortCache = BoxSort.Cache()
    /// What the layers' walks keep from one frame on screen to the next (E-LAYER-12): a frame whose layers,
    /// projection, camera and target are the last one's gathers no tile. A frame's plan does not depend on it.
    let layerCache = FramePlan.LayerCache()
    /// The plans it built with a trace, in every build (E-RPT-13): what the PERF probe reads, so that "no plan
    /// records while recording is off" is measured from the plans, not from the switch.
    private(set) var recordedPlans = 0
    /// Whether frames are planned recording (HE-89); turned off, `recorded` is nil. In every build, so that a plan
    /// reads one switch; only a debug build's loop turns it on (`FrameLoop.debugRecording`).
    var recording = false {
        didSet {
            #if HEARTH_DEBUG_REPORT
            if !recording { recorded = nil }
            #endif
        }
    }

    #if HEARTH_DEBUG_REPORT
    /// The frame last submitted while recording, with the draw list of its plan.
    private(set) var recorded: RecordedFrame?
    /// Captures armed for the next frame submitted (E-DBG-5).
    private var armed: [FrameCaptureHandler] = []
    /// Captures a frame in flight took, by its id: the frame's readback and who waits for it.
    private var captures: [SubmissionID: (readback: MTLBuffer, target: RenderTarget, done: [FrameCaptureHandler])] = [:]
    #endif

    /// Test hook for the negative control of E-API-4: the ring without its rule, each frame taking the next slot
    /// in turn whether or not a frame in flight holds it.
    var reusesSlotsInFlight = false
    /// Test hook for the control of E-API-4's allocation count (HE-161): the ring before HE-161, each buffer grown
    /// to exactly the frame's need instead of by `RingGrowth`.
    var growsExactly = false
    /// How many instance buffers the ring has made since the submitter was made: what E-API-4's PERF count reads.
    private(set) var instanceBufferAllocations = 0

    /// The queue every frame is committed to, in order.
    let queue: MTLCommandQueue
    private var ring: [MTLBuffer?] = Array(repeating: nil, count: FrameLoop.maximumInFlight)
    /// Which frame in flight holds which buffer of `ring`: as many slots as the loop allows frames in flight.
    private(set) var slots = FrameSlots(count: FrameLoop.maximumInFlight)
    private var next = 0
    /// Per slot, the length of its buffer, 0 for none.
    var ringLengths: [Int] { ring.map { $0?.length ?? 0 } }
    private var buffers: [SubmissionID: (commands: MTLCommandBuffer, plan: FramePlan)] = [:]

    var maxTextureSide: Int { backend.capabilities.maxTextureSide }

    init(
        backend: MetalBackend, options: RenderOptions, textureBudget: Int = .max,
        controls: MetalPageBackend.Controls = MetalPageBackend.Controls()
    ) throws(EngineError) {
        self.backend = backend
        self.options = options
        let pages = try MetalPageBackend(
            door: backend.door, maxTextureSide: backend.capabilities.maxTextureSide, controls: controls)
        textures = TextureLibrary(backend: pages, budget: textureBudget)
        let device = backend.device
        queue = try requireGPU("command queue") { device.makeCommandQueue() }
    }

    func submit(_ frame: FrameDescription, to drawable: any FrameDrawable, presentAfter: Double?) throws(EngineError) -> SubmissionID {
        guard let metal = drawable as? any MetalBackedDrawable else {
            throw .gpuFailure("drawable: not a CAMetalDrawable")
        }
        let shown = metal.drawable
        #if HEARTH_DEBUG_REPORT
        var refused: (done: [FrameCaptureHandler], reason: String)?
        #endif
        let id = try submit(frame, into: shown.texture) { commands, id in
            #if HEARTH_DEBUG_REPORT
            // The readback goes before the present, into the frame's own command buffer (E-DBG-5).
            refused = readBackArmed(from: shown.texture, commands: commands, id: id)
            #endif
            // Before the present, so the display cannot be done with the drawable before it is asked (HE-162).
            metal.addPresentedHandler(presentationHandler(for: id))
            if let presentAfter {
                commands.present(shown, afterMinimumDuration: presentAfter)
            } else {
                commands.present(shown)
            }
        }
        #if HEARTH_DEBUG_REPORT
        // Told once the frame is committed, not while it is being encoded: a callback may turn recording off.
        if let refused {
            for done in refused.done {
                done(.failure(.gpuFailure(refused.reason)))
            }
        }
        #endif
        return id
    }

    /// The drawable's presented handler for the frame `id`: hands its `presentedTime` to `onPresentation` on the
    /// main actor, as a completion is handed to `onCompletion`.
    func presentationHandler(for id: SubmissionID) -> @Sendable (Double) -> Void {
        { [weak self] presentedTime in
            Task { @MainActor in self?.onPresentation?(id, presentedTime) }
        }
    }

    /// Plans, encodes and commits one frame into `texture`, which has the drawable's format; `finish` adds what
    /// follows the frame in its command buffer: on screen the present, in a test a blit that reads the frame back
    /// (E-API-4), so both go through the same plan, ring, encode, commit and completion. `finish` is handed the id
    /// the frame takes when nothing after it throws.
    ///
    /// The frame's instances are written into a buffer no frame in flight holds, and the buffer is the frame's
    /// until its completion is reported. Throws `framesInFlight` when there is none, before the table is pinned
    /// and before any GPU work, and `gpuFailure` for a texture of another format. A submit that throws holds no
    /// slot and takes no id.
    func submit(
        _ frame: FrameDescription, into texture: MTLTexture,
        finish: (MTLCommandBuffer, SubmissionID) throws(EngineError) -> Void
    ) throws(EngineError) -> SubmissionID {
        guard texture.pixelFormat == MetalFrameSubmitter.drawableFormat.metal else {
            throw .gpuFailure("target: pixel format \(texture.pixelFormat.rawValue) is not the drawable's")
        }
        let slot = try reusesSlotsInFlight ? next % ring.count : slots.free()
        let target = RenderTarget(width: texture.width, height: texture.height, format: MetalFrameSubmitter.drawableFormat)
        let table = textures.pin()
        let records = recording
        let phase = onPhase
        let plan = try FramePlan(
            frame: frame, target: target, options: options, maxTextureSide: maxTextureSide, table: table,
            sortCache: sortCache, layerCache: layerCache, recording: records, phases: phase)
        textures.recordUse(plan.used, of: table)
        phase?(.planned)
        let instances = try instanceBuffer(for: plan, slot: slot)
        phase?(.written)
        let queue = self.queue
        let commands = try requireGPU("command buffer") { queue.makeCommandBuffer() }
        try backend.encode(plan, into: texture, format: MetalFrameSubmitter.drawableFormat, commands: commands, instances: instances)
        phase?(.encoded)
        let id = SubmissionID(value: next)
        try finish(commands, id)
        next += 1
        commands.addCompletedHandler { [weak self] buffer in
            let outcome = CommandBufferOutcome(status: buffer.status, error: buffer.error)
            // Metal's times for the buffer (HE-187): read here, where they are final, and handed on with the outcome.
            let gpu = (start: buffer.gpuStartTime, end: buffer.gpuEndTime)
            Task { @MainActor in self?.finished(id, outcome, gpu: gpu) }
        }
        buffers[id] = (commands, plan)
        slots.hold(slot, for: id)
        commands.commit()
        phase?(.committed)
        sortCycles = plan.sortCycles
        picking = plan.picking
        if plan.trace != nil {
            recordedPlans += 1
        }
        #if HEARTH_DEBUG_REPORT
        recorded = records ? RecordedFrame(frame: frame, target: target, drawList: DrawList(plan: plan, frame: frame)) : nil
        #endif
        return id
    }

    func waitUntilScheduled(_ id: SubmissionID) {
        buffers[id]?.commands.waitUntilScheduled()
    }

    /// A frame's command buffer ended: a completed one's GPU times go to `onGPUTimes` first, while the loop still has
    /// the frame in flight (HE-187), then the slot is released and `onCompletion` told. A failed one has no times to
    /// hand. Internal, not private, so that a test can end a buffer with an outcome a device rarely gives.
    func finished(_ id: SubmissionID, _ outcome: CommandBufferOutcome, gpu: (start: Double, end: Double)) {
        if outcome == .completed {
            onGPUTimes?(id, gpu.start, gpu.end)
        }
        buffers[id] = nil
        slots.release(id)
        #if HEARTH_DEBUG_REPORT
        deliverCapture(of: id, outcome)
        #endif
        onCompletion?(id, outcome)
    }

    #if HEARTH_DEBUG_REPORT
    func captureNext(_ done: @escaping FrameCaptureHandler) {
        armed.append(done)
    }

    func cancelCaptures(_ reason: String) {
        let waiting = armed
        armed = []
        for done in waiting {
            done(.failure(.gpuFailure(reason)))
        }
    }

    /// Takes the armed captures for frame `id`, drawn into `texture`: adds the readback blit to the frame's command
    /// buffer and keeps the readback until the frame completes. -> the captures it cannot serve and why: none armed
    /// is nil, a framebuffer-only texture cannot be read back.
    private func readBackArmed(
        from texture: MTLTexture, commands: MTLCommandBuffer, id: SubmissionID
    ) -> (done: [FrameCaptureHandler], reason: String)? {
        guard !armed.isEmpty else { return nil }
        let waiting = armed
        armed = []
        guard !texture.isFramebufferOnly else { return (waiting, "capture: the drawable is framebufferOnly") }
        let target = RenderTarget(width: texture.width, height: texture.height, format: MetalFrameSubmitter.drawableFormat)
        do {
            let readback = try backend.readback(of: texture, target: target, commands: commands)
            captures[id] = (readback, target, waiting)
            return nil
        } catch {
            return (waiting, "capture: \(error)")  // cov:allow - the device refused a readback buffer or a blit encoder
        }
    }

    /// Hands the capture frame `id` took, if it took one, to who armed it: the frame's pixels when its command
    /// buffer completed, `gpuFailure` when it failed.
    func deliverCapture(of id: SubmissionID, _ outcome: CommandBufferOutcome) {
        guard let capture = captures.removeValue(forKey: id) else { return }
        let result: Result<PixelImage, EngineError>
        if outcome == .completed {
            result = Result { () throws(EngineError) in try MetalBackend.image(from: capture.readback, target: capture.target) }
        } else {
            result = .failure(.gpuFailure("capture: the frame's command buffer failed"))
        }
        for done in capture.done {
            done(result)
        }
    }
    #endif

    /// The ring slot's buffer, grown when the plan needs more, with the plan's instances written into it. A buffer
    /// grows by `RingGrowth` (half again, or the need) and never shrinks (HE-161).
    private func instanceBuffer(for plan: FramePlan, slot: Int) throws(EngineError) -> MTLBuffer? {
        guard !plan.draws.isEmpty else { return nil }
        let needed = plan.instanceBytes
        let current = ring[slot]?.length ?? 0
        if current < needed {
            let device = backend.device
            let length = growsExactly ? needed : RingGrowth.length(needed: needed, current: current, limit: device.maxBufferLength)
            ring[slot] = try requireGPU("instance buffer") { device.makeBuffer(length: length, options: .storageModeShared) }
            instanceBufferAllocations += 1
        }
        if let buffer = ring[slot] {
            plan.write(to: UnsafeMutableRawBufferPointer(start: buffer.contents(), count: buffer.length))
        }
        return ring[slot]
    }
}

extension CommandBufferOutcome {
    /// How a command buffer ended, from its status and error. Never traps (E-LIFE-2).
    init(status: MTLCommandBufferStatus, error: (any Error)?) {
        guard status == .error || error != nil else {
            self = .completed
            return
        }
        let code = (error as NSError?)?.code ?? -1
        switch MTLCommandBufferError.Code(rawValue: UInt(bitPattern: code)) {
        case .notPermitted: self = .failed(.notPermitted)
        case .accessRevoked: self = .failed(.accessRevoked)
        default: self = .failed(.other(code: code))
        }
    }
}
