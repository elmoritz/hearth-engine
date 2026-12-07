import Foundation

/// The GPU boundary as far as it goes (invariant 4, Decisions D4): it covers the offscreen `submit(_:target:)`.
/// The on-screen encode, the instance ring, the page binding and `capture` are members of `MetalBackend` and
/// `MetalFrameSubmitter`; `docs/Architecture.md` *Extension points* says what a second back end moves behind it.
protocol GPUBackend: AnyObject {
    var deviceName: String { get }
    /// What the device offers after restrictions; it decides the pass layout and the texture limit.
    var capabilities: GPUCapabilities { get }
    /// What the last frame did, and how many pipelines were ever built.
    var counters: GPUCounters { get }
    /// Encodes a validated plan into a fresh private target, commits it and returns without waiting.
    func submit(_ plan: FramePlan, target: RenderTarget) throws(EngineError) -> any SubmittedFrame
}

extension GPUBackend {
    /// Draws a validated plan into a fresh private target and reads it back as RGBA8, top row first.
    func render(_ plan: FramePlan, target: RenderTarget) throws(EngineError) -> PixelImage {
        try submit(plan, target: target).complete()
    }
}

/// A frame on the GPU. It holds its plan, and so the pages it samples, until it is complete.
protocol SubmittedFrame {
    var plan: FramePlan { get }
    /// Waits for the GPU and reads the target back as RGBA8, top row first.
    func complete() throws(EngineError) -> PixelImage
}

/// Counts for audits and the PERF probes (test rule 10).
public struct GPUCounters: Sendable, Hashable {
    /// Render passes in the last frame (E-PASS-2: 1 on the reference path, 2 on the fallback).
    public var renderPasses = 0
    /// Draw calls in the last frame, the final stage included (E-BATCH-1).
    public var draws = 0
    /// Quads and sprite layers drawn in the last frame, however many draw calls held them (E-BATCH-2).
    public var instances = 0
    /// Pipeline binds in the last frame.
    public var pipelineBinds = 0
    /// Texture pages bound in the last frame: one for each index of the bound set whose page changed (D15). A
    /// page that is still bound where a later draw needs it is not bound again.
    public var textureBinds = 0
    /// Indices of the bound set filled once per frame so that none is left unbound. A constant of the frame, not
    /// of its content: the set's capacity less the first textured draw's pages.
    public var texturePads = 0
    /// Pipelines built since the renderer was made: the warm-up's, and nothing after (E-PSO-1).
    public var pipelinesCreated = 0
    /// Pipelines built on the main thread (E-PSO-3: 0).
    public var pipelinesCreatedOnMainThread = 0

    public init() {}
}

/// Unwraps what a GPU call returned, or throws `gpuFailure` naming what was asked for.
/// Every allocation of a back end goes through here, so a refusal is always a typed error.
func requireGPU<T>(_ what: String, _ make: () throws -> T?) throws(EngineError) -> T {
    let made: T?
    do {
        made = try make()
    } catch {
        throw .gpuFailure("\(what): \(error)")
    }
    guard let made else {
        throw .gpuFailure("\(what): the device returned nothing")
    }
    return made
}

/// Runs `body` in its own autorelease pool. Metal hands out autoreleased command buffers and encoders; on a
/// thread with no pool of its own (a Swift concurrency worker) they, and the textures and staging buffers they
/// retain, would outlive the call (E-MEM-2, E-MEM-3).
func drained<T>(_ body: () throws(EngineError) -> T) throws(EngineError) -> T {
    let result: Result<T, EngineError> = autoreleasepool { Result { () throws(EngineError) -> T in try body() } }
    return try result.get()
}
