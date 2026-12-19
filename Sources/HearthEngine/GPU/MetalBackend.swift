import Foundation
import Metal

/// Which shader functions a pipeline key uses. Injectable so a test can make one build fail (E-PSO-3) or the probe
/// refuse (E-PASS-2); the engine always uses `PipelineKey.functions`.
typealias FunctionTable = @Sendable (PipelineKey) -> (vertex: String, fragment: String)

/// One pipeline built by the warm-up, and whether it was built on the main thread (E-PSO-3: never).
struct PipelineBuild: Sendable, Hashable {
    var key: PipelineKey
    var onMainThread: Bool
}

/// What the warm-up produced: the probe's answer and every pipeline the renderer will ever use.
struct PipelineWarmup: Sendable {
    let library: MTLLibrary
    let capabilities: GPUCapabilities
    let pipelines: [PipelineKey: MTLRenderPipelineState]
    let builds: [PipelineBuild]
}

/// The Metal 3-era back end. Pipelines are built once, asynchronously and off the main thread, before the first
/// frame (E-PSO-3); after that the set is frozen and a key outside it is an error, never a build (E-PSO-1). One
/// encoder serves the offscreen target the harness reads back and the drawable on screen, so the golden tests
/// prove the encode the screen gets. Every texture it creates goes through `door` (E-TEX-7).
final class MetalBackend: GPUBackend {
    /// A frame whose commands are on the GPU.
    struct Submitted: SubmittedFrame {
        fileprivate let commands: MTLCommandBuffer
        fileprivate let readback: MTLBuffer
        fileprivate let target: RenderTarget
        /// The plan keeps the pinned table, and with it every page the frame samples, alive until it completes.
        let plan: FramePlan

        func complete() throws(EngineError) -> PixelImage {
            commands.waitUntilCompleted()
            guard commands.status == .completed else {
                // cov:allow - a committed command buffer cannot be made to fail from a test
                throw .gpuFailure("command buffer: \(commands.error.map { "\($0)" } ?? "not completed")")
            }
            return try MetalBackend.image(from: readback, target: target)
        }
    }

    /// The pixels a blit left in `readback`, as RGBA8, top row first.
    static func image(from readback: MTLBuffer, target: RenderTarget) throws(EngineError) -> PixelImage {
        let byteCount = target.width * target.height * 4
        var bytes = [UInt8](UnsafeRawBufferPointer(start: readback.contents(), count: byteCount))
        if target.format == .bgra8Unorm {
            for offset in stride(from: 0, to: byteCount, by: 4) {
                bytes.swapAt(offset, offset + 2)
            }
        }
        return try PixelImage(width: target.width, height: target.height, bytes: bytes)
    }

    let device: MTLDevice
    /// The one place this device's textures are created: render targets, the scene attachment and pages.
    let door: TextureDoor
    let capabilities: GPUCapabilities
    let library: MTLLibrary
    /// Every pipeline this backend holds, in the order they were built; `counters.pipelinesCreated` is its count.
    private(set) var builds: [PipelineBuild]
    private(set) var counters = GPUCounters()
    /// Test hook for the coverage negative control (E-PASS-2): leave the final stage out, so the target keeps
    /// whatever its don't-care load gave it.
    var skipsFinalStage = false
    /// A frame that plans depth clamps each fragment's depth to `0...1` rather than clipping it, in the frame and
    /// in the id pass (`FramePlan.DepthRange.z`). False only in E-ELEV-4's control, where Metal's default clip
    /// mode drops an overlay tile outside the ground's depth range.
    var clampsDepth = true

    private let queue: MTLCommandQueue
    private let nearest: MTLSamplerState
    private let filtered: MTLSamplerState
    private var pipelines: [PipelineKey: MTLRenderPipelineState]
    private(set) var sceneTexture: MTLTexture?
    /// The depth attachment of the pass the scene is drawn in (E-ELEV-4): memoryless, kept while the size holds.
    private(set) var depthTexture: MTLTexture?
    /// The ground's depth state (compare always, write) and everything else's on a frame that plans depth
    /// (`lessEqual`, no write); made once, at init (E-PASS-3).
    private let groundDepth: MTLDepthStencilState
    private let testedDepth: MTLDepthStencilState

    var deviceName: String { device.name }
    var passLayout: PassLayout { capabilities.passLayout }
    var pipelineKeys: Set<PipelineKey> { Set(pipelines.keys) }

    init(device: MTLDevice, warmup: PipelineWarmup) throws(EngineError) {
        self.device = device
        door = TextureDoor(device: device)
        capabilities = warmup.capabilities
        library = warmup.library
        pipelines = warmup.pipelines
        builds = []
        queue = try requireGPU("command queue") { device.makeCommandQueue() }
        nearest = try requireGPU("nearest sampler") { device.makeSamplerState(descriptor: MetalBackend.sampler(.nearest)) }
        filtered = try requireGPU("linear sampler") { device.makeSamplerState(descriptor: MetalBackend.sampler(.linear)) }
        groundDepth = try requireGPU("ground depth state") {
            device.makeDepthStencilState(descriptor: MetalBackend.depthState(writes: true))
        }
        testedDepth = try requireGPU("tested depth state") {
            device.makeDepthStencilState(descriptor: MetalBackend.depthState(writes: false))
        }
        for build in warmup.builds {
            count(build)
        }
    }

    private static func sampler(_ sampling: Sampling) -> MTLSamplerDescriptor {
        let descriptor = MTLSamplerDescriptor()
        let filter: MTLSamplerMinMagFilter = sampling == .linear ? .linear : .nearest
        descriptor.minFilter = filter
        descriptor.magFilter = filter
        descriptor.mipFilter = sampling == .linear ? .linear : .nearest
        descriptor.sAddressMode = .clampToEdge
        descriptor.tAddressMode = .clampToEdge
        return descriptor
    }

    /// The depth state of a batch on a frame that plans depth (E-PASS-3): the ground's writes what it draws
    /// whatever is there (`always`: no test between ground surfaces, whose order is already exact, E-ELEV-2), every
    /// other draw is tested `lessEqual` and writes nothing, so a tile's layer passes on its own ground's depth and
    /// fails behind a nearer surface (E-ELEV-4).
    static func depthState(writes: Bool) -> MTLDepthStencilDescriptor {
        let descriptor = MTLDepthStencilDescriptor()
        descriptor.depthCompareFunction = writes ? .always : .lessEqual
        descriptor.isDepthWriteEnabled = writes
        return descriptor
    }

    /// The depth state `batch` of `plan` is drawn with, or nil for a plan without depth, whose encode sets none
    /// (Metal's default: no test, no write).
    private func depthState(of batch: FramePlan.Batch, in plan: FramePlan) -> MTLDepthStencilState? {
        guard plan.depthRange != nil else { return nil }
        return batch.writesDepth ? groundDepth : testedDepth
    }

    /// The one place a build is counted (E-PSO-1): the warm-up's builds when the backend is made, and any later
    /// one. `build(_:device:library:functions:)` is the only caller of `makeRenderPipelineState` in the engine.
    private func count(_ build: PipelineBuild) {
        builds.append(build)
        counters.pipelinesCreated = builds.count
        counters.pipelinesCreatedOnMainThread = builds.filter(\.onMainThread).count
    }

    /// Builds `key` after warm-up, through the same function as the warm-up, and counts it. The engine never calls
    /// this: the frozen set is the rule (E-PSO-1). It exists so a test can show the counter sees such a build.
    func buildAfterWarmup(_ key: PipelineKey) async throws(EngineError) {
        let (state, onMain) = try await MetalBackend.build(key, device: device, library: library, functions: { $0.functions })
        pipelines[key] = state
        count(PipelineBuild(key: key, onMainThread: onMain))
    }

    /// Probes the device and builds every pipeline of its pass layout for `targetFormats`, concurrently, off the
    /// caller's thread. The on-screen loop asks for the drawable's format only; the harness for both.
    @concurrent
    static func warm(
        device: MTLDevice,
        restrictions: GPURestrictions,
        targetFormats: [PixelFormat] = PipelineKey.targetFormats,
        idMap: Bool = false,
        functions: @escaping FunctionTable = { $0.functions }
    ) async throws(EngineError) -> PipelineWarmup {
        let library = try requireGPU("shader library") { try device.makeDefaultLibrary(bundle: Bundle.module) }
        let side = maxTextureSide(simulator: runsInSimulator)
        var pipelines = [PipelineKey: MTLRenderPipelineState]()
        var builds = [PipelineBuild]()
        var features: GPUFeatures = []
        if !restrictions.disabled.contains(.readsRenderTargetInPass) {
            // The probe is the single pass's own final stage: it builds exactly where reading the target works.
            let probe = PipelineKey.final(layout: .singlePass, targetFormat: targetFormats.first ?? .bgra8Unorm)
            if let (state, onMain) = try? await build(probe, device: device, library: library, functions: functions) {
                features.insert(.readsRenderTargetInPass)
                pipelines[probe] = state
                builds.append(PipelineBuild(key: probe, onMainThread: onMain))
            }
        }
        let capabilities = GPUCapabilities(features: features, maxTextureSide: side).restricted(by: restrictions)
        let keys = PipelineKey.precompiled(layout: capabilities.passLayout, targetFormats: targetFormats, idMap: idMap)
            .filter { pipelines[$0] == nil }
        do {
            try await withThrowingTaskGroup(of: (PipelineKey, MTLRenderPipelineState, Bool).self) { group in
                for key in keys {
                    group.addTask {
                        let (state, onMain) = try await build(key, device: device, library: library, functions: functions)
                        return (key, state, onMain)
                    }
                }
                for try await (key, state, onMain) in group {
                    pipelines[key] = state
                    builds.append(PipelineBuild(key: key, onMainThread: onMain))
                }
            }
        } catch let error as EngineError {
            throw error
        } catch {
            // cov:allow - build throws only EngineError; the group adds no error of its own
            throw .gpuFailure("pipeline warm-up: \(error)")
        }
        return PipelineWarmup(library: library, capabilities: capabilities, pipelines: pipelines, builds: builds)
    }

    /// The largest texture side: 16384 on every Apple GPU of the floor, 8192 in the Simulator. Metal has no query,
    /// and allocating past the limit to find it trips API validation, so the limit comes from the environment (an
    /// environment, not a GPU family).
    static func maxTextureSide(simulator: Bool) -> Int {
        simulator ? 8192 : PixelImage.maximumDimension
    }

    static var runsInSimulator: Bool {
        #if targetEnvironment(simulator)
            true
        #else
            false
        #endif
    }

    @concurrent
    private static func build(
        _ key: PipelineKey, device: MTLDevice, library: MTLLibrary, functions: FunctionTable
    ) async throws(EngineError) -> (MTLRenderPipelineState, Bool) {
        let onMainThread = pthread_main_np() != 0
        let descriptor = try describe(key, library: library, functions: functions)
        do {
            return (try await device.makeRenderPipelineState(descriptor: descriptor), onMainThread)
        } catch {
            throw .gpuFailure("pipeline \(key): \(error)")
        }
    }

    /// The pipeline descriptor of a key: functions, and each attachment's format, write mask and blend. No vertex
    /// layout: a scene stage reads its instances from a buffer by index.
    static func describe(
        _ key: PipelineKey, library: MTLLibrary, functions: FunctionTable = { $0.functions }
    ) throws(EngineError) -> MTLRenderPipelineDescriptor {
        let names = functions(key)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = key.description
        descriptor.vertexFunction = try requireGPU(names.vertex) { library.makeFunction(name: names.vertex) }
        descriptor.fragmentFunction = try requireGPU(names.fragment) { library.makeFunction(name: names.fragment) }
        if key.hasDepth {
            descriptor.depthAttachmentPixelFormat = PassLayout.depthFormat.metal
        }
        for (index, attachment) in key.attachments.enumerated() {
            let color = descriptor.colorAttachments[index]
            color?.pixelFormat = attachment.format.metal
            color?.writeMask = attachment.writes ? .all : []
            if attachment.blend == .premultipliedOver {
                color?.isBlendingEnabled = true
                color?.rgbBlendOperation = .add
                color?.alphaBlendOperation = .add
                color?.sourceRGBBlendFactor = .one
                color?.sourceAlphaBlendFactor = .one
                color?.destinationRGBBlendFactor = .oneMinusSourceAlpha
                color?.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
        }
        return descriptor
    }

    /// A shared buffer holding the plan's instances, or nil for a plan with none.
    func instanceBuffer(for plan: FramePlan) throws(EngineError) -> MTLBuffer? {
        guard !plan.draws.isEmpty else { return nil }
        let device = self.device
        let buffer = try requireGPU("instance buffer") {
            device.makeBuffer(length: plan.instanceBytes, options: .storageModeShared)
        }
        plan.write(to: UnsafeMutableRawBufferPointer(start: buffer.contents(), count: buffer.length))
        return buffer
    }

    func submit(_ plan: FramePlan, target: RenderTarget) throws(EngineError) -> any SubmittedFrame {
        try drained { () throws(EngineError) in try encode(plan, target: target) }
    }

    private func encode(_ plan: FramePlan, target: RenderTarget) throws(EngineError) -> any SubmittedFrame {
        let queue = self.queue
        let texture = try door.make(TexturePolicy.target(target), label: "render target")
        let commands = try requireGPU("command buffer") { queue.makeCommandBuffer() }
        try encode(plan, into: texture, format: target.format, commands: commands, instances: instanceBuffer(for: plan))
        let readback = try self.readback(of: texture, target: target, commands: commands)
        commands.commit()
        return Submitted(commands: commands, readback: readback, target: target, plan: plan)
    }

    /// Encodes the blit of `texture` into a fresh shared buffer and returns the buffer. Also what a test of the
    /// on-screen submitter reads its frames back with (E-API-4).
    func readback(
        of texture: MTLTexture, target: RenderTarget, commands: MTLCommandBuffer
    ) throws(EngineError) -> MTLBuffer {
        let device = self.device
        let rowBytes = target.width * 4
        let byteCount = rowBytes * target.height
        let readback = try requireGPU("readback buffer") {
            device.makeBuffer(length: byteCount, options: .storageModeShared)
        }
        let blit = try requireGPU("blit encoder") { commands.makeBlitCommandEncoder() }
        blit.copy(
            from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: target.width, height: target.height, depth: 1),
            to: readback, destinationOffset: 0, destinationBytesPerRow: rowBytes,
            destinationBytesPerImage: byteCount)
        blit.endEncoding()
        return readback
    }

    /// A frame and its id image, from one plan and one command buffer (E-RPT-8): the frame as `submit` encodes
    /// it, then the id pass, in which draw `i` writes `ids[i]` (24 bits, `IDColor`) wherever it owns the pixel.
    /// The id pass is the same in both pass layouts and leaves `counters` as the frame set them. The four id
    /// pipelines (a batch without a page and one with, each also for a sprite range, E-ELEV-5) are looked up
    /// before anything is encoded: a renderer that was not asked for the id stage refuses here, by the frozen set
    /// (E-PSO-1). `ids` holds one id per draw of the plan.
    func capture(
        _ plan: FramePlan, ids: [UInt32], target: RenderTarget
    ) throws(EngineError) -> (image: PixelImage, ids: PixelImage) {
        guard ids.count == plan.draws.count else {
            throw .gpuFailure("id buffer: \(ids.count) ids for \(plan.draws.count) draws")
        }
        return try drained { () throws(EngineError) in
            let device = self.device
            let queue = self.queue
            let solid = try pipeline(.ids(.solid, layout: passLayout))
            let textured = try pipeline(.ids(.textured, layout: passLayout))
            let solidDepth = try pipeline(.ids(.solid, layout: passLayout, fragmentDepth: true))
            let texturedDepth = try pipeline(.ids(.textured, layout: passLayout, fragmentDepth: true))
            let idTarget = RenderTarget(width: target.width, height: target.height, format: .rgba8Unorm)
            let texture = try door.make(TexturePolicy.target(target), label: "render target")
            let idTexture = try door.make(TexturePolicy.target(idTarget), label: "id target")
            let commands = try requireGPU("command buffer") { queue.makeCommandBuffer() }
            let instances = try instanceBuffer(for: plan)
            try encode(plan, into: texture, format: target.format, commands: commands, instances: instances)

            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = idTexture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            // The frame's depth, written again by the same ground: a layer the image hides owns no id pixel.
            MetalBackend.attach(
                PassLayout.depthAttachment, try depthTexture(width: target.width, height: target.height), to: pass)
            // Made before the encoder, so a refusal leaves no encoder open. A plan with draws has ids.
            var idBuffer: MTLBuffer?
            if instances != nil {
                idBuffer = try requireGPU("id buffer") {
                    ids.withUnsafeBytes { bytes in
                        bytes.baseAddress.flatMap { device.makeBuffer(bytes: $0, length: bytes.count, options: .storageModeShared) }
                    }
                }
            }
            let encoder = try requireGPU("id encoder") { commands.makeRenderCommandEncoder(descriptor: pass) }
            if let instances, let idBuffer {
                encoder.setVertexBuffer(instances, offset: 0, index: 0)
                encoder.setFragmentBuffer(instances, offset: 0, index: 0)
                encoder.setFragmentBuffer(idBuffer, offset: 0, index: 2)
                var targetSize = SIMD2<Float>(Float(target.width), Float(target.height))
                encoder.setVertexBytes(&targetSize, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
                encoder.setFragmentSamplerState(nearest, index: 0)
                encoder.setFragmentSamplerState(filtered, index: 1)
                if plan.depthRange != nil, clampsDepth {
                    encoder.setDepthClipMode(.clamp)
                }
                MetalBackend.bindSpriteDepth(of: plan, instances: instances, on: encoder)
                for batch in plan.batches {
                    if batch.fragmentDepth {
                        encoder.setRenderPipelineState(batch.textures.isEmpty ? solidDepth : texturedDepth)
                        MetalBackend.offsetSpriteDepth(of: batch, in: plan, on: encoder)
                    } else {
                        encoder.setRenderPipelineState(batch.textures.isEmpty ? solid : textured)
                    }
                    if let state = depthState(of: batch, in: plan) {
                        encoder.setDepthStencilState(state)
                    }
                    if !batch.textures.isEmpty {
                        // Every index of the array bound: the batch's pages, then its first page again. The
                        // frame's encode has already refused a slot that is not a Metal page.
                        let pages = batch.textures.map { (plan.table.slots[$0]?.page as? MetalPage)?.texture }
                        let rest = [MTLTexture?](repeating: pages[0], count: FramePlan.textureSetCapacity - pages.count)
                        encoder.setFragmentTextures(pages + rest, range: 0..<FramePlan.textureSetCapacity)
                    }
                    var stage = ShaderIDStage(blended: batch.blend == .premultipliedOver ? 1 : 0)
                    encoder.setFragmentBytes(&stage, length: MemoryLayout<ShaderIDStage>.stride, index: 3)
                    let first = batch.draws.lowerBound
                    encoder.setVertexBufferOffset(first * MemoryLayout<FramePlan.Instance>.stride, index: 0)
                    encoder.setFragmentBufferOffset(first * MemoryLayout<FramePlan.Instance>.stride, index: 0)
                    encoder.setFragmentBufferOffset(first * MemoryLayout<UInt32>.stride, index: 2)
                    encoder.drawPrimitives(
                        type: .triangle, vertexStart: 0, vertexCount: FramePlan.verticesPerInstance,
                        instanceCount: batch.draws.count)
                }
            }
            encoder.endEncoding()
            let readback = try self.readback(of: texture, target: target, commands: commands)
            let idReadback = try self.readback(of: idTexture, target: idTarget, commands: commands)
            commands.commit()
            commands.waitUntilCompleted()
            guard commands.status == .completed else {
                // cov:allow - a committed command buffer cannot be made to fail from a test
                throw .gpuFailure("command buffer: \(commands.error.map { "\($0)" } ?? "not completed")")
            }
            return (
                try MetalBackend.image(from: readback, target: target),
                try MetalBackend.image(from: idReadback, target: idTarget)
            )
        }
    }

    /// Encodes one frame into `target` (an offscreen texture or a drawable's), in this device's pass layout: one
    /// instanced draw per batch, then the final stage. `instances` holds what `FramePlan.write(to:)` wrote.
    ///
    /// Per batch it binds only the indices of the texture set whose page differs from what the encoder already
    /// has there; an index past the batch's set keeps its page, which the pinned table keeps alive (D20). An index
    /// nothing was ever bound to is filled once, with the first textured batch's first page, so no element of the
    /// shader's array is unbound.
    func encode(
        _ plan: FramePlan, into target: MTLTexture, format: PixelFormat, commands: MTLCommandBuffer,
        instances: MTLBuffer?
    ) throws(EngineError) {
        var frame = counters
        frame.renderPasses = 0
        frame.draws = 0
        frame.instances = 0
        frame.pipelineBinds = 0
        frame.textureBinds = 0
        frame.texturePads = 0
        let layout = passLayout
        let scene = try sceneTexture(width: target.width, height: target.height, layout: layout)
        let depth = try depthTexture(width: target.width, height: target.height)
        let passes = layout.passes
        let size = SIMD2<Float>(Float(target.width), Float(target.height))

        let first = MetalBackend.renderPass(passes[0], target: target, scene: scene, depth: depth, clear: plan.clearColor)
        let encoder = try requireGPU("render encoder") { commands.makeRenderCommandEncoder(descriptor: first) }
        frame.renderPasses += 1
        var bound: MTLRenderPipelineState?
        // A key outside the frozen set ends the encoder before the error leaves, so no encoder is left open.
        func bind(_ key: PipelineKey, on encoder: MTLRenderCommandEncoder) throws(EngineError) {
            let state: MTLRenderPipelineState
            do {
                state = try pipeline(key)
            } catch {
                encoder.endEncoding()
                throw error
            }
            if state !== bound {
                encoder.setRenderPipelineState(state)
                bound = state
                frame.pipelineBinds += 1
            }
        }
        if let instances, !plan.batches.isEmpty {
            encoder.setVertexBuffer(instances, offset: 0, index: 0)
            encoder.setFragmentBuffer(instances, offset: 0, index: 0)
            var targetSize = size
            encoder.setVertexBytes(&targetSize, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
            encoder.setFragmentSamplerState(nearest, index: 0)
            encoder.setFragmentSamplerState(filtered, index: 1)
            // What the encoder has at each index of the texture set.
            var set = [(any TexturePage)?](repeating: nil, count: FramePlan.textureSetCapacity)
            var depthState: MTLDepthStencilState?
            if plan.depthRange != nil, clampsDepth {
                // A depth past the range is clamped per fragment, not clipped (`FramePlan.DepthRange.z`).
                encoder.setDepthClipMode(.clamp)
            }
            MetalBackend.bindSpriteDepth(of: plan, instances: instances, on: encoder)
            for batch in plan.batches {
                try bind(
                    .scene(batch.stage, blend: batch.blend, layout: layout, targetFormat: format, fragmentDepth: batch.fragmentDepth),
                    on: encoder)
                MetalBackend.offsetSpriteDepth(of: batch, in: plan, on: encoder)
                // A plan without depth sets no state; one with it changes the state where a batch changes it.
                if let state = self.depthState(of: batch, in: plan), state !== depthState {
                    encoder.setDepthStencilState(state)
                    depthState = state
                }
                for (index, slot) in batch.textures.enumerated() {
                    // The guard comes first: no page at an index never bound would compare equal to nothing.
                    guard let metal = plan.table.slots[slot]?.page as? MetalPage else {
                        encoder.endEncoding()  // cov:allow - a plan names only resident slots of Metal pages
                        throw .gpuFailure("texture slot \(slot) is not a Metal page")
                    }
                    if metal === set[index] { continue }
                    let texture = metal.texture
                    encoder.setFragmentTexture(texture, index: index)
                    set[index] = metal
                    frame.textureBinds += 1
                }
                // Sets fill from index 0, so what was never bound is a tail; after the first textured batch
                // there is none.
                if let first = set.firstIndex(where: { $0 == nil }), first > 0, let page = set[0] as? MetalPage {
                    let rest = first..<set.count
                    encoder.setFragmentTextures([MTLTexture?](repeating: page.texture, count: rest.count), range: rest)
                    set.replaceSubrange(rest, with: repeatElement(page, count: rest.count))
                    frame.texturePads += rest.count
                }
                let offset = batch.draws.lowerBound * MemoryLayout<FramePlan.Instance>.stride
                encoder.setVertexBufferOffset(offset, index: 0)
                encoder.setFragmentBufferOffset(offset, index: 0)
                encoder.drawPrimitives(
                    type: .triangle, vertexStart: 0, vertexCount: FramePlan.verticesPerInstance,
                    instanceCount: batch.draws.count)
                frame.draws += 1
                frame.instances += batch.draws.count
            }
        }
        var finalEncoder = encoder
        if layout == .twoPass {
            encoder.endEncoding()
            let second = MetalBackend.renderPass(passes[1], target: target, scene: scene, clear: plan.clearColor)
            finalEncoder = try requireGPU("render encoder") { commands.makeRenderCommandEncoder(descriptor: second) }
            frame.renderPasses += 1
            bound = nil
            finalEncoder.setFragmentTexture(scene, index: 0)
        }
        if !skipsFinalStage {
            try bind(.final(layout: layout, targetFormat: format), on: finalEncoder)
            var stage = ShaderFinalStage(transfer: plan.output.rawValue)
            finalEncoder.setFragmentBytes(&stage, length: MemoryLayout<ShaderFinalStage>.stride, index: 0)
            finalEncoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            frame.draws += 1
        }
        finalEncoder.endEncoding()
        counters = frame
    }

    /// Binds what a plan's sprite range reads (E-ELEV-5): the depth forms, which follow the instances in
    /// `instances` (`FramePlan.spriteDepthOffset`), at index 4, and the frame's numbers at index 5. A plan
    /// without a sprite range binds nothing.
    static func bindSpriteDepth(of plan: FramePlan, instances: MTLBuffer, on encoder: MTLRenderCommandEncoder) {
        guard var frame = plan.spriteDepthFrame else { return }
        encoder.setFragmentBuffer(instances, offset: plan.spriteDepthOffset, index: 4)
        encoder.setFragmentBytes(&frame, length: MemoryLayout<FramePlan.SpriteDepthFrame>.stride, index: 5)
    }

    /// Moves index 4 to the form of `batch`'s first draw, for a batch of the sprite range: its forms count from
    /// the range's first draw, as its instances count from the batch's.
    static func offsetSpriteDepth(of batch: FramePlan.Batch, in plan: FramePlan, on encoder: MTLRenderCommandEncoder) {
        guard batch.fragmentDepth, let start = plan.spriteDepthStart else { return }
        let offset = plan.spriteDepthOffset + (batch.draws.lowerBound - start) * MemoryLayout<FramePlan.SpriteDepth>.stride
        encoder.setFragmentBufferOffset(offset, index: 4)
    }

    /// The pipeline the warm-up built for `key`. The set is frozen: anything else is an error, never a build.
    func pipeline(_ key: PipelineKey) throws(EngineError) -> MTLRenderPipelineState {
        guard let state = pipelines[key] else {
            throw .gpuFailure("pipeline \(key) was not built at warm-up")
        }
        return state
    }

    /// The scene attachment for a target of this size: memoryless in the single pass, a stored private texture the
    /// final stage samples in the two-pass fallback. Kept while the size holds.
    private func sceneTexture(width: Int, height: Int, layout: PassLayout) throws(EngineError) -> MTLTexture {
        if let sceneTexture, sceneTexture.width == width, sceneTexture.height == height {
            return sceneTexture
        }
        let made = try door.make(TexturePolicy.scene(width: width, height: height, layout: layout), label: "scene attachment")
        sceneTexture = made
        return made
    }

    /// The depth attachment for a target of this size (E-ELEV-4): memoryless and never stored in both layouts,
    /// private in the iOS Simulator (`TexturePolicy.depth`). Kept while the size holds; a frame without depth
    /// clears it and writes nothing.
    private func depthTexture(width: Int, height: Int) throws(EngineError) -> MTLTexture {
        if let depthTexture, depthTexture.width == width, depthTexture.height == height {
            return depthTexture
        }
        let spec = TexturePolicy.depth(width: width, height: height, memoryless: !MetalBackend.runsInSimulator)
        let made = try door.make(spec, label: "depth attachment")
        depthTexture = made
        return made
    }

    /// Attaches `depth` to `descriptor` as `attachment` says: cleared to 1, the farthest, and stored or not
    /// (E-PASS-1).
    static func attach(_ attachment: PassAttachment, _ depth: MTLTexture?, to descriptor: MTLRenderPassDescriptor) {
        descriptor.depthAttachment.texture = depth
        descriptor.depthAttachment.loadAction = attachment.load == .clear ? .clear : .dontCare
        descriptor.depthAttachment.storeAction = attachment.store == .store ? .store : .dontCare
        descriptor.depthAttachment.clearDepth = 1
    }

    /// A render pass descriptor from its description: the target or scene texture at each index, the depth
    /// texture where the pass has a depth attachment, and the description's load and store actions (E-PASS-1).
    static func renderPass(
        _ pass: PassDescription, target: MTLTexture?, scene: MTLTexture?, depth: MTLTexture? = nil, clear: RGBA8
    ) -> MTLRenderPassDescriptor {
        let descriptor = MTLRenderPassDescriptor()
        if let attachment = pass.depth {
            attach(attachment, depth, to: descriptor)
        }
        // Only the scene is ever cleared, so the clear colour is the scene's: linear light.
        let linear = ColorPipeline.sceneColor(clear)
        for (index, attachment) in pass.attachments.enumerated() {
            let color = descriptor.colorAttachments[index]
            color?.texture = attachment.role == .target ? target : scene
            color?.loadAction = attachment.load == .clear ? .clear : .dontCare
            color?.storeAction = attachment.store == .store ? .store : .dontCare
            color?.clearColor = MTLClearColor(
                red: Double(linear.x), green: Double(linear.y), blue: Double(linear.z), alpha: Double(linear.w))
        }
        return descriptor
    }
}

/// `IDStage` in `Quad.metal`'s layout.
struct ShaderIDStage {
    var blended: UInt32
}

/// `FinalStage` in `Quad.metal`'s layout.
struct ShaderFinalStage {
    var transfer: UInt32
}

extension PixelFormat {
    var metal: MTLPixelFormat {
        switch self {
        case .rgba8Unorm: .rgba8Unorm
        case .bgra8Unorm: .bgra8Unorm
        case .rgba16Float: .rgba16Float
        }
    }
}
