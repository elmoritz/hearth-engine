import Metal

/// Renders a frame headless into an offscreen texture of any size and returns its pixels (E-HAR-1).
///
/// No view, no display link, no clock. One renderer serves any number of frames and targets; a render carries no
/// state into the next one beyond the textures held by `textures`. It encodes exactly as the on-screen
/// `FrameLoop` does, into a private target instead of a drawable.
public final class OffscreenRenderer {
    /// A frame whose plan is built and pinned and whose commands are on the GPU (E-TEX-10).
    enum InFlight {
        case submitted(any SubmittedFrame)
        /// Only the negative control of E-TEX-10: a frame that reads the live table when it finishes.
        case deferred(FrameDescription, RenderTarget, RenderOptions)
    }

    let backend: MetalBackend
    let pages: MetalPageBackend

    /// Every texture this renderer samples: load, replace, preload, unload, purge and accounting.
    public let textures: TextureLibrary

    /// The device's name, for receipts.
    public var deviceName: String { backend.deviceName }

    /// What the probe found, after the restrictions this renderer was made with.
    public var capabilities: GPUCapabilities { backend.capabilities }

    /// What the last render did and how many pipelines were ever built.
    public var counters: GPUCounters { backend.counters }

    /// Probes the device and builds every pipeline, off the calling thread, before returning (E-PSO-3).
    ///
    /// Throws `noDevice` for `nil`: a machine without a Metal device is an error the caller can handle, not a
    /// crash. `restrictions` turns optional features off and lowers limits, as the Simulator has them (E-API-3).
    /// `textureBudget` bounds the bytes of resident pages (E-MEM-1); the host chooses it.
    public convenience init(
        device: MTLDevice?, restrictions: GPURestrictions = .none, textureBudget: Int = .max
    ) async throws(EngineError) {
        try await self.init(
            device: device, restrictions: restrictions, textureBudget: textureBudget, controls: MetalPageBackend.Controls())
    }

    init(
        device: MTLDevice?, restrictions: GPURestrictions = .none, textureBudget: Int, controls: MetalPageBackend.Controls
    ) async throws(EngineError) {
        guard let device else { throw .noDevice }
        let warmup = try await MetalBackend.warm(device: device, restrictions: restrictions)
        backend = try MetalBackend(device: device, warmup: warmup)
        pages = try MetalPageBackend(
            door: backend.door, maxTextureSide: backend.capabilities.maxTextureSide, controls: controls)
        textures = TextureLibrary(backend: pages, budget: textureBudget)
    }

    /// Registers `image` under `id`, replacing what was there: sRGB, premultiplied, one level, stored verbatim,
    /// through the same page creation and staging upload as a container. Blocks until the upload is done. Throws
    /// `texturePageTooLarge` past 8192 on a side (D18) and `textureTooLarge` past a lower device limit (E-API-3).
    public func setTexture(_ id: TextureID, image: PixelImage) throws(EngineError) {
        try textures.install(id, TextureContainer(image: image))
    }

    /// Renders `frame` into a fresh target and reads it back, top row first. Never waits for a texture load: a
    /// texture still loading draws as `options.nonResident` says.
    public func render(
        _ frame: FrameDescription,
        target: RenderTarget,
        options: RenderOptions = RenderOptions()
    ) throws(EngineError) -> PixelImage {
        try finish(try begin(frame, target: target, options: options))
    }

    /// Builds the plan against the table pinned now and commits it.
    func begin(
        _ frame: FrameDescription, target: RenderTarget, options: RenderOptions = RenderOptions(), pinned: Bool = true
    ) throws(EngineError) -> InFlight {
        guard pinned else { return .deferred(frame, target, options) }
        return .submitted(try backend.submit(try plan(frame, target: target, options: options), target: target))
    }

    func finish(_ frame: InFlight) throws(EngineError) -> PixelImage {
        switch frame {
        case .submitted(let submitted):
            return try submitted.complete()
        case .deferred(let description, let target, let options):
            return try backend.submit(try plan(description, target: target, options: options), target: target).complete()
        }
    }

    func plan(_ frame: FrameDescription, target: RenderTarget, options: RenderOptions = RenderOptions()) throws(EngineError) -> FramePlan {
        let table = textures.pin()
        let plan = try FramePlan(
            frame: frame, target: target, options: options, maxTextureSide: backend.capabilities.maxTextureSide,
            table: table)
        textures.recordUse(plan.used, of: table)
        return plan
    }
}
