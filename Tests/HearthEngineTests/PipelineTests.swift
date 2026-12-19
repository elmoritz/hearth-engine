import HearthHarness
import Metal
import Testing

@testable import HearthEngine

/// Pipelines, render passes and the feature floor: what the warm-up builds, what a frame encodes, and that both
/// pass layouts give the analytic pixels.
@Suite struct PipelineTests {
    static let clear = RGBA8(17, 34, 51)

    static func device() throws -> MTLDevice {
        try #require(HarnessGPU.current.device)
    }

    static func backend(
        restrictions: GPURestrictions = .none, functions: @escaping FunctionTable = { $0.functions }
    ) async throws -> MetalBackend {
        let device = try device()
        let warmup = try await MetalBackend.warm(device: device, restrictions: restrictions, functions: functions)
        return try MetalBackend(device: device, warmup: warmup)
    }

    static func render(_ backend: MetalBackend, _ frame: FrameDescription, width: Int, height: Int) throws -> PixelImage {
        let target = RenderTarget(width: width, height: height)
        let plan = try FramePlan(
            frame: frame, target: target, options: RenderOptions(), maxTextureSide: backend.capabilities.maxTextureSide, table: .empty)
        return try backend.render(plan, target: target)
    }

    static func gpuFailureText(_ body: () async throws -> Void) async -> String? {
        do {
            try await body()
            return nil
        } catch let error as EngineError {
            if case .gpuFailure(let text) = error { return text }
            return "\(error)"
        } catch {
            return "\(error)"
        }
    }

    // MARK: E-PSO-1

    @Test(.requiresGPU) func `E-PSO-1 no pipeline is created after warm-up across a feature tour`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            let layout = renderer.capabilities.passLayout
            #expect(layout.passes.count == passCount)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let warmed = renderer.counters.pipelinesCreated
            #expect(warmed == PipelineKey.precompiled(layout: layout).count)
            for scene in try HarnessScene.catalogue() {
                try scene.load(into: renderer)
                for time in [0, 1.3, 2_592_000] {
                    _ = try scene.render(at: EngineTime(seconds: time), with: renderer)
                }
            }
            for format in PixelFormat.allCases where format.isEightBit {
                for blend in Quad.Blend.allCases {
                    let frame = FrameDescription(clearColor: Self.clear, quads: [
                        Quad(x: 0, y: 0, width: 4, height: 4, color: .red, blend: blend),
                        Quad(x: 1, y: 1, width: 2, height: 2, texture: "flat/white", blend: .premultipliedOver),
                    ])
                    _ = try renderer.render(frame, target: RenderTarget(width: 4, height: 4, format: format))
                }
            }
            #expect(renderer.counters.pipelinesCreated == warmed)
        }
    }

    @Test(.requiresGPU) func `E-PSO-1 a key outside the warmed set throws instead of building`() async throws {
        let backend = try await Self.backend()
        let before = backend.counters
        let foreign = PipelineKey.scene(.color(.red), blend: .opaque, layout: .twoPass, targetFormat: .rgba8Unorm)
        #expect(!backend.pipelineKeys.contains(foreign))
        let text = await Self.gpuFailureText { _ = try backend.pipeline(foreign) }
        #expect(text == "pipeline solid/opaque/twoPass/scene was not built at warm-up")
        #expect(backend.counters == before)
    }

    @Test(.requiresGPU) func `E-PSO-1 an empty frame and a single quad create nothing`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let warmed = renderer.counters.pipelinesCreated
        _ = try renderer.render(FrameDescription(), target: RenderTarget(width: 1, height: 1))
        _ = try renderer.render(FrameDescription(quads: [Quad(x: 0, y: 0, width: 1, height: 1, color: .red)]),
                                target: RenderTarget(width: 1, height: 1))
        #expect(renderer.counters.pipelinesCreated == warmed)
    }

    @Test(.requiresGPU) func `Perf E-PSO-1 pipelines after warm-up`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let warmed = renderer.counters.pipelinesCreated
        let postcard = try HarnessScene.postcard()
        try postcard.load(into: renderer)
        _ = try postcard.render(at: .zero, with: renderer)
        print("PERF pso.after-warmup \(renderer.counters.pipelinesCreated - warmed) pipelines count")
        #expect(renderer.counters.pipelinesCreated == warmed)
    }

    // MARK: E-PSO-2

    @Test func `E-PSO-2 the precompiled key set is listed`() {
        let keys = PipelineKey.precompiled(layout: .singlePass, targetFormats: [.bgra8Unorm])
        #expect(keys.map(\.description) == [
            "solid/opaque/singlePass/bgra8Unorm", "solid/premultipliedOver/singlePass/bgra8Unorm",
            "textured/opaque/singlePass/bgra8Unorm", "textured/premultipliedOver/singlePass/bgra8Unorm",
            "solid/premultipliedOver/singlePass/bgra8Unorm/fragmentDepth", "textured/premultipliedOver/singlePass/bgra8Unorm/fragmentDepth",
            "final/opaque/singlePass/bgra8Unorm",
        ])
        #expect(PipelineKey.precompiled(layout: .twoPass).map(\.description) == [
            "solid/opaque/twoPass/scene", "solid/premultipliedOver/twoPass/scene",
            "textured/opaque/twoPass/scene", "textured/premultipliedOver/twoPass/scene",
            "solid/premultipliedOver/twoPass/scene/fragmentDepth", "textured/premultipliedOver/twoPass/scene/fragmentDepth",
            "final/opaque/twoPass/rgba8Unorm", "final/opaque/twoPass/bgra8Unorm",
        ])
        #expect(PipelineKey.precompiled(layout: .singlePass).count == 14)
        // The id map's four: a batch without a page and one with, each also for a sprite range (E-ELEV-5).
        #expect(PipelineKey.precompiled(layout: .twoPass, idMap: true).suffix(4).map(\.description) == [
            "solidID/opaque/twoPass/ids", "texturedID/opaque/twoPass/ids", "solidID/opaque/twoPass/ids/fragmentDepth",
            "texturedID/opaque/twoPass/ids/fragmentDepth",
        ])
        // A key with its depth names the stage's functions with `_depth`.
        #expect(PipelineKey.scene(.solid, blend: .premultipliedOver, layout: .singlePass, targetFormat: .bgra8Unorm, fragmentDepth: true).functions.fragment == "quad_solid_scene_depth_fragment")
        #expect(PipelineKey.scene(.textured, blend: .premultipliedOver, layout: .twoPass, targetFormat: .bgra8Unorm, fragmentDepth: true).functions.fragment == "quad_textured_depth_fragment")
        #expect(PipelineKey.ids(.textured, layout: .twoPass, fragmentDepth: true).functions == ("quad_vertex", "quad_textured_id_depth_fragment"))
    }

    @Test(.requiresGPU) func `E-PSO-2 the warmed set equals the precompiled set`() async throws {
        // lint:allow pass-count - no frame is rendered; the layout the backend chose is held to the count instead
        for (restrictions, passCount) in bothPassLayouts {
            let backend = try await Self.backend(restrictions: restrictions)
            let layout = backend.passLayout
            #expect(layout.passes.count == passCount, "\(restrictions)")
            #expect(backend.pipelineKeys == Set(PipelineKey.precompiled(layout: layout)))
        }
    }

    @Test func `E-PSO-2 negative control a missing key is reported`() {
        let keys = PipelineKey.precompiled(layout: .singlePass)
        for dropped in keys.indices {
            var fewer = keys
            fewer.remove(at: dropped)
            #expect(Set(fewer) != Set(keys))
        }
    }

    @Test func `E-PSO-2 every key the encoder can ask for is precompiled`() {
        for layout in PassLayout.allCases {
            let set = Set(PipelineKey.precompiled(layout: layout))
            for format in PipelineKey.targetFormats {
                for source in [FramePlan.Source.color(.red), .anyTexture, .texture(slot: 3, FramePlan.TexturedDraw(clampMin: .zero, clampMax: .one, lod: 2, linear: true, multiplyAlpha: true))] {
                    for blend in Quad.Blend.allCases {
                        #expect(set.contains(.scene(source, blend: blend, layout: layout, targetFormat: format)))
                    }
                }
                #expect(set.contains(.final(layout: layout, targetFormat: format)))
            }
        }
    }

    @Test func `E-PSO-2 keys are unique`() {
        for layout in PassLayout.allCases {
            let keys = PipelineKey.precompiled(layout: layout)
            #expect(Set(keys).count == keys.count)
        }
        let single = Set(PipelineKey.precompiled(layout: .singlePass).filter { $0.stage == .final })
        let two = Set(PipelineKey.precompiled(layout: .twoPass).filter { $0.stage == .final })
        #expect(single.count == 2 && two.count == 2 && single.isDisjoint(with: two))
    }

    @Test(.requiresGPU) func `E-PSO-2 every pipeline of a pass with the depth attachment names its format`() async throws {
        let library = try await MetalBackend.warm(device: Self.device(), restrictions: .floor).library
        var named = 0
        for layout in PassLayout.allCases {
            // Fourteen keys on the single pass, eight on the fallback (HE-155: the sprite range's two per format),
            // with the id stages four more.
            let keys = PipelineKey.precompiled(layout: layout, idMap: true)
            #expect(keys.count == (layout == .singlePass ? 18 : 12))
            for key in keys {
                let descriptor = try MetalBackend.describe(key, library: library)
                // The scene's pass and the id pass have the depth attachment; the fallback's final pass has none.
                let expected: MTLPixelFormat = layout == .twoPass && key.stage == .final ? .invalid : .depth32Float
                #expect(descriptor.depthAttachmentPixelFormat == expected, "\(key)")
                #expect(key.hasDepth == (expected == .depth32Float) && descriptor.stencilAttachmentPixelFormat == .invalid)
                named += expected == .depth32Float ? 1 : 0
            }
        }
        #expect(named == 18 + 10)
        // The two states: the ground writes whatever is there, everything else is tested and writes nothing.
        let ground = MetalBackend.depthState(writes: true), tested = MetalBackend.depthState(writes: false)
        #expect(ground.depthCompareFunction == .always && ground.isDepthWriteEnabled)
        #expect(tested.depthCompareFunction == .lessEqual && !tested.isDepthWriteEnabled)
    }

    @Test(.requiresGPU) func `Perf E-PSO-2 pipelines warmed`() async throws {
        // lint:allow pass-count - no frame is rendered; the layout the renderer chose is held to the count instead
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            let layout = renderer.capabilities.passLayout
            #expect(layout.passes.count == passCount, "\(restrictions)")
            print("PERF pso.warm.\(layout) \(renderer.counters.pipelinesCreated) pipelines count")
            #expect(renderer.counters.pipelinesCreated == PipelineKey.precompiled(layout: layout).count)
        }
    }

    // MARK: E-PSO-3

    @MainActor
    @Test(.requiresGPU) func `E-PSO-3 every pipeline is built off the main thread`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            // No frame is rendered here (the pass count read below is 0): the layout chosen is held to the count.
            #expect(renderer.capabilities.passLayout.passes.count == passCount, "\(restrictions)")
            #expect(renderer.counters.pipelinesCreatedOnMainThread == 0)
            #expect(renderer.counters.pipelinesCreated == renderer.backend.builds.count)
            #expect(renderer.backend.builds.allSatisfy { !$0.onMainThread })
            // Everything is built by the time init returns: before any frame.
            #expect(renderer.counters.renderPasses == 0 && renderer.counters.draws == 0)
        }
    }

    @Test(.requiresGPU) func `E-PSO-3 a pipeline that fails to build fails init with gpuFailure`() async throws {
        let broken: FunctionTable = { key in
            key.stage == .textured && key.blend == .opaque ? (key.functions.vertex, "no_such_fragment") : key.functions
        }
        // lint:allow pass-count - the init fails on both layouts, so there is no backend to count a pass of
        for (restrictions, _) in bothPassLayouts {
            let text = await Self.gpuFailureText { _ = try await Self.backend(restrictions: restrictions, functions: broken) }
            #expect(text == "no_such_fragment: the device returned nothing")
        }
        let vertexless: FunctionTable = { key in ("no_such_vertex", key.functions.fragment) }
        let text = await Self.gpuFailureText { _ = try await Self.backend(restrictions: .floor, functions: vertexless) }
        #expect(text == "no_such_vertex: the device returned nothing")
    }

    @Test(.requiresGPU) func `E-PSO-3 a pipeline Metal refuses fails init with gpuFailure naming the key`() async throws {
        // The final stage's fragment function swapped for one that reads inputs the final stage's vertex function
        // does not write (since HE-6 no scene stage has a vertex layout to miss).
        let mismatched: FunctionTable = { key in key.stage == .final ? (key.functions.vertex, "quad_solid_fragment") : key.functions }
        let text = await Self.gpuFailureText { _ = try await Self.backend(restrictions: .floor, functions: mismatched) }
        #expect(text?.hasPrefix("pipeline final/opaque/twoPass/") == true)
    }

    @Test(.requiresGPU) func `E-PSO-1 negative control a build after warm-up raises the counter`() async throws {
        let backend = try await Self.backend()
        let warmed = backend.counters.pipelinesCreated
        let late = PipelineKey.scene(.color(.red), blend: .opaque, layout: .twoPass, targetFormat: .rgba8Unorm)
        try await backend.buildAfterWarmup(late)
        // The tour's assertion and the probe's value, computed as they are: both see the build.
        #expect(backend.counters.pipelinesCreated != warmed)
        #expect(backend.counters.pipelinesCreated - warmed == 1)
        #expect(backend.counters.pipelinesCreatedOnMainThread == 0)
        #expect(backend.pipelineKeys.contains(late) && backend.builds.last?.key == late)
    }

    @Test func `E-PSO-1 makeRenderPipelineState has one caller in the engine`() throws {
        var calls = [String]()
        for path in Repo.sourceFiles() where path.hasPrefix("Sources/") && path.hasSuffix(".swift") {
            let text = try Repo.read(path)
            let count = text.components(separatedBy: ".makeRenderPipelineState(").count - 1
            calls += Array(repeating: path, count: count)
        }
        #expect(calls == ["Sources/HearthEngine/GPU/MetalBackend.swift"])
    }

    @Test(.requiresGPU) func `E-PSO-1 a key outside the set ends the encoder and throws`() async throws {
        let device = try Self.device()
        for (restrictions, passCount) in bothPassLayouts {
            let warmup = try await MetalBackend.warm(device: device, restrictions: restrictions, targetFormats: [.bgra8Unorm])
            let backend = try MetalBackend(device: device, warmup: warmup)
            // The layout the messages below are read by is the one asked for, not the fallback twice.
            let layout = backend.passLayout
            #expect(layout.passes.count == passCount, "\(restrictions)")
            let quad = FrameDescription(quads: [Quad(x: 0, y: 0, width: 1, height: 1, color: .red)])
            let scene = await Self.gpuFailureText { _ = try Self.render(backend, quad, width: 2, height: 2) }
            let empty = await Self.gpuFailureText { _ = try Self.render(backend, FrameDescription(), width: 2, height: 2) }
            if layout == .singlePass {
                #expect(scene == "pipeline solid/opaque/singlePass/rgba8Unorm was not built at warm-up")
            } else {
                #expect(scene == "pipeline final/opaque/twoPass/rgba8Unorm was not built at warm-up")
            }
            #expect(empty == "pipeline final/opaque/\(layout)/rgba8Unorm was not built at warm-up")
            // The drawable's format still renders.
            let image = try backend.render(
                FramePlan(frame: quad, target: RenderTarget(width: 2, height: 2, format: .bgra8Unorm), options: RenderOptions(), table: .empty),
                target: RenderTarget(width: 2, height: 2, format: .bgra8Unorm))
            #expect(image[0, 0] == .red)
            // The one frame that encoded took the layout's passes; the refused ones counted nothing.
            #expect(backend.counters.renderPasses == passCount, "\(restrictions)")
        }
    }

    @Test func `E-PSO-1 the counters start at zero`() {
        let counters = GPUCounters()
        #expect(counters.renderPasses == 0 && counters.draws == 0 && counters.pipelineBinds == 0)
        #expect(counters.pipelinesCreated == 0 && counters.pipelinesCreatedOnMainThread == 0)
    }

    @Test(.requiresGPU) func `E-PSO-3 warm-up builds each key exactly once`() async throws {
        // lint:allow pass-count - no frame is rendered; the layout the backend chose is held to the count instead
        for (restrictions, passCount) in bothPassLayouts {
            let backend = try await Self.backend(restrictions: restrictions)
            let layout = backend.passLayout
            #expect(layout.passes.count == passCount, "\(restrictions)")
            let built = backend.builds.map(\.key)
            #expect(built.count == Set(built).count)
            #expect(Set(built) == Set(PipelineKey.precompiled(layout: layout)))
        }
    }

    // MARK: E-PASS-1

    /// The depth attachment both layouts draw the scene with (HE-147): cleared, never stored, memoryless.
    static let depth = PassAttachment(role: .depth, load: .clear, store: .dontCare, storage: .memoryless)

    @Test func `E-PASS-1 the single-pass descriptor audit`() {
        let passes = PassLayout.singlePass.passes
        #expect(passes == [PassDescription(
            attachments: [
                PassAttachment(role: .target, load: .dontCare, store: .store, storage: .target),
                PassAttachment(role: .scene, load: .clear, store: .dontCare, storage: .memoryless),
            ], depth: Self.depth)])
        let descriptor = MetalBackend.renderPass(passes[0], target: nil, scene: nil, clear: Self.clear)
        #expect(descriptor.colorAttachments[0].loadAction == .dontCare)
        #expect(descriptor.colorAttachments[0].storeAction == .store)
        #expect(descriptor.colorAttachments[1].loadAction == .clear)
        #expect(descriptor.colorAttachments[1].storeAction == .dontCare)
        // The depth attachment clears to the farthest depth and is not stored (E-ELEV-4).
        #expect(descriptor.depthAttachment.loadAction == .clear && descriptor.depthAttachment.storeAction == .dontCare)
        #expect(descriptor.depthAttachment.clearDepth == 1 && PassLayout.depthFormat.metal == .depth32Float)
        // The scene is cleared in linear light (E-COL-1): each channel decoded from its own byte, alpha as it is.
        let cleared = descriptor.colorAttachments[1].clearColor
        #expect(abs(cleared.red - ColorMathTests.decode(17.0 / 255)) < 1e-6)
        #expect(abs(cleared.green - ColorMathTests.decode(34.0 / 255)) < 1e-6)
        #expect(abs(cleared.blue - ColorMathTests.decode(51.0 / 255)) < 1e-6)
        #expect(cleared.alpha == 1)
        #expect(Self.audit(passes))
    }

    @Test func `E-PASS-1 the two-pass descriptor audit`() {
        let passes = PassLayout.twoPass.passes
        #expect(passes == [
            PassDescription(
                attachments: [PassAttachment(role: .scene, load: .clear, store: .store, storage: .private)], depth: Self.depth),
            PassDescription(attachments: [PassAttachment(role: .target, load: .dontCare, store: .store, storage: .target)]),
        ])
        let first = MetalBackend.renderPass(passes[0], target: nil, scene: nil, clear: Self.clear)
        let second = MetalBackend.renderPass(passes[1], target: nil, scene: nil, clear: Self.clear)
        #expect(first.colorAttachments[0].loadAction == .clear && first.colorAttachments[0].storeAction == .store)
        #expect(second.colorAttachments[0].loadAction == .dontCare && second.colorAttachments[0].storeAction == .store)
        #expect(second.colorAttachments[1].texture == nil && second.depthAttachment.texture == nil)
        // The scene pass carries the depth attachment, the final pass none.
        #expect(first.depthAttachment.loadAction == .clear && first.depthAttachment.storeAction == .dontCare)
        #expect(passes[0].depth == Self.depth && passes[1].depth == nil)
        // The fallback's scene is stored, for the final pass to sample; its depth is not.
        #expect(Self.audit([passes[1]]) && passes[0].depth.map(Self.holds) == true)
    }

    /// The catalogue's rule: the target is cleared or don't-care and stored; every other attachment of a pass that
    /// writes the target, the depth attachment among them (HE-147), is memoryless and don't-care.
    static func audit(_ passes: [PassDescription]) -> Bool {
        passes.allSatisfy { pass in pass.attachments.allSatisfy(holds) && (pass.depth.map(holds) ?? true) }
    }

    static func holds(_ attachment: PassAttachment) -> Bool {
        switch attachment.role {
        case .target: attachment.store == .store
        case .scene, .depth: attachment.storage == .memoryless && attachment.store == .dontCare
        }
    }

    @Test(.requiresGPU) func `E-PASS-1 the scene attachment is memoryless in the single pass and one level`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let backend = try await Self.backend(restrictions: restrictions)
            let layout = backend.passLayout
            _ = try Self.render(backend, FrameDescription(clearColor: Self.clear), width: 5, height: 3)
            #expect(backend.counters.renderPasses == passCount, "\(restrictions)")
            let scene = try #require(backend.sceneTexture)
            #expect(scene.storageMode == (layout == .singlePass ? .memoryless : .private))
            #expect(scene.mipmapLevelCount == 1 && scene.pixelFormat == .rgba16Float)
            #expect(scene.width == 5 && scene.height == 3)
            _ = try Self.render(backend, FrameDescription(clearColor: Self.clear), width: 5, height: 3)
            #expect(backend.sceneTexture === scene)
            _ = try Self.render(backend, FrameDescription(clearColor: Self.clear), width: 6, height: 3)
            #expect(backend.sceneTexture !== scene && backend.sceneTexture?.width == 6)
        }
    }

    @Test(.requiresGPU) func `E-PASS-1 the depth attachment is memoryless and one level on both layouts`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let backend = try await Self.backend(restrictions: restrictions)
            _ = try Self.render(backend, FrameDescription(clearColor: Self.clear), width: 5, height: 3)
            #expect(backend.counters.renderPasses == passCount, "\(restrictions)")
            let depth = try #require(backend.depthTexture)
            #expect(depth.storageMode == .memoryless && depth.pixelFormat == .depth32Float && depth.mipmapLevelCount == 1)
            #expect(depth.usage == .renderTarget && depth.width == 5 && depth.height == 3)
            // Through the door, audited as a depth.
            #expect(backend.door.created.last { $0.spec.purpose == .depth }?.spec == TexturePolicy.depth(width: 5, height: 3, memoryless: true))
            _ = try Self.render(backend, FrameDescription(clearColor: Self.clear), width: 5, height: 3)
            #expect(backend.depthTexture === depth)
            _ = try Self.render(backend, FrameDescription(clearColor: Self.clear), width: 5, height: 4)
            let taller = try #require(backend.depthTexture)
            #expect(taller !== depth && taller.width == 5 && taller.height == 4)
            // The width alone changed is a new texture too.
            _ = try Self.render(backend, FrameDescription(clearColor: Self.clear), width: 6, height: 4)
            let wider = try #require(backend.depthTexture)
            #expect(wider !== taller && wider.width == 6 && wider.height == 4)
            // Only the pass that draws the scene gets it: the two-pass fallback's final pass has no depth texture.
            let passes = backend.passLayout.passes
            #expect(MetalBackend.renderPass(passes[0], target: nil, scene: nil, depth: wider, clear: Self.clear).depthAttachment.texture === wider)
            #expect(passes.count == passCount && passes.dropFirst().allSatisfy {
                MetalBackend.renderPass($0, target: nil, scene: nil, depth: wider, clear: Self.clear).depthAttachment.texture == nil
            })
        }
    }

    @Test func `E-PASS-1 negative control a stored scene attachment fails the audit`() {
        var passes = PassLayout.singlePass.passes
        passes[0].attachments[1].store = .store
        #expect(!Self.audit(passes))
        var unstored = PassLayout.singlePass.passes
        unstored[0].attachments[0].store = .dontCare
        #expect(!Self.audit(unstored))
    }

    @Test func `E-PASS-1 negative control a stored depth attachment fails the audit`() {
        #expect(Self.audit(PassLayout.singlePass.passes))
        // Stored, or kept in storage the GPU must write back: either fails.
        for change in [{ (depth: inout PassAttachment) in depth.store = .store }, { $0.storage = .private }] {
            var passes = PassLayout.singlePass.passes
            change(&passes[0].depth!)
            #expect(!Self.audit(passes))
        }
        // The descriptor follows the description: a stored, unloaded depth is what Metal is told.
        var stored = PassLayout.singlePass.passes[0]
        stored.depth?.store = .store
        stored.depth?.load = .dontCare
        let descriptor = MetalBackend.renderPass(stored, target: nil, scene: nil, clear: Self.clear)
        #expect(descriptor.depthAttachment.storeAction == .store && descriptor.depthAttachment.loadAction == .dontCare)
    }

    @Test func `E-PASS-1 the policy refuses a depth texture that is sampled, shared, mipped or without a side`() {
        func refusal(_ spec: TextureSpec) -> EngineError? {
            do throws(EngineError) {
                try TexturePolicy.audit(spec)
                return nil
            } catch {
                return error
            }
        }
        let good = TexturePolicy.depth(width: 33, height: 7, memoryless: true)
        #expect(refusal(good) == nil && good.storage == .memoryless && good.format == .depth32Float && good.levelCount == 1)
        var sampled = good
        sampled.usage = [.renderTarget, .shaderRead]
        #expect(refusal(sampled) == .textureDescriptorRefused("usage shaderRead+renderTarget for a depth"))
        // Memoryless is allowed only for what is rendered into and never read.
        sampled.storage = .private
        #expect(refusal(sampled) == .textureDescriptorRefused("usage shaderRead+renderTarget for a depth"))
        var shared = good
        shared.storage = .shared
        #expect(refusal(shared) == .textureDescriptorRefused("shared storage for a depth"))
        var mipped = good
        mipped.levelCount = 2
        #expect(refusal(mipped) == .textureDescriptorRefused("2 levels for a 33x7 depth"))
        for (width, height) in [(0, 7), (33, 0), (16385, 7), (33, 16385)] {
            #expect(refusal(TexturePolicy.depth(width: width, height: height, memoryless: true)) == .invalidTargetSize(width: width, height: height))
        }
        #expect(refusal(TexturePolicy.depth(width: 16384, height: 1, memoryless: true)) == nil)
    }

    @Test func `E-PASS-1 in the Simulator the depth attachment is private and still not stored`() {
        // The gate cannot run a Simulator: the branch is the parameter's, read from the environment on a device.
        let simulator = TexturePolicy.depth(width: 1, height: 1, memoryless: false)
        #expect(simulator.storage == .private && simulator.usage == .renderTarget && simulator.levelCount == 1)
        #expect((try? TexturePolicy.audit(simulator)) != nil)
        #expect(PassLayout.depthAttachment.store == .dontCare && MetalBackend.runsInSimulator == false)
    }

    @Test func `E-PASS-1 the offscreen target is the only stored non-drawable`() {
        for layout in PassLayout.allCases {
            let targets = layout.passes.flatMap(\.attachments).filter { $0.role == .target }
            #expect(targets.count == 1 && targets[0].store == .store && targets[0].storage == .target)
        }
        let scenes = PassLayout.singlePass.passes.flatMap(\.attachments).filter { $0.role == .scene }
        #expect(scenes.map(\.storage) == [.memoryless])
    }

    @Test(.requiresGPU) func `E-PASS-1 single-pass scene pipelines never write the drawable attachment`() async throws {
        let library = try await MetalBackend.warm(device: Self.device(), restrictions: .floor).library
        for key in PipelineKey.precompiled(layout: .singlePass) {
            let descriptor = try MetalBackend.describe(key, library: library)
            if key.stage == .final {
                #expect(descriptor.colorAttachments[0].writeMask == .all)
                #expect(descriptor.colorAttachments[1].writeMask == [])
            } else {
                #expect(descriptor.colorAttachments[0].writeMask == [])
                #expect(descriptor.colorAttachments[1].writeMask == .all)
                #expect(descriptor.colorAttachments[1].pixelFormat == .rgba16Float)
                #expect(descriptor.colorAttachments[1].isBlendingEnabled == (key.blend == .premultipliedOver))
            }
            #expect(!descriptor.colorAttachments[0].isBlendingEnabled)
        }
        for key in PipelineKey.precompiled(layout: .twoPass) {
            let descriptor = try MetalBackend.describe(key, library: library)
            #expect(descriptor.colorAttachments[0].writeMask == .all)
            #expect(descriptor.colorAttachments[0].pixelFormat == (key.stage == .final ? key.targetFormat?.metal : .rgba16Float))
            #expect(descriptor.colorAttachments[1].pixelFormat == .invalid)
        }
    }

    // MARK: E-PASS-2

    @Test(.requiresGPU) func `E-PASS-2 one render pass per frame on the Mac`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        #expect(renderer.capabilities.passLayout == .singlePass)
        let postcard = try HarnessScene.postcard()
        try postcard.load(into: renderer)
        for time in [0, 0.5, 7.25] {
            _ = try postcard.render(at: EngineTime(seconds: time), with: renderer)
            #expect(renderer.counters.renderPasses == 1)
        }
    }

    @Test(.requiresGPU) func `E-PASS-2 two passes per frame on the fallback`() async throws {
        let renderer = try await HarnessGPU.makeRenderer(restrictions: GPURestrictions(disabled: .readsRenderTargetInPass))
        #expect(renderer.capabilities.passLayout == .twoPass)
        #expect(renderer.capabilities.maxTextureSide == 16384)
        let postcard = try HarnessScene.postcard()
        try postcard.load(into: renderer)
        _ = try postcard.render(at: .zero, with: renderer)
        #expect(renderer.counters.renderPasses == 2)
    }

    @Test(.requiresGPU) func `E-PASS-2 a refused framebuffer-fetch pipeline selects the fallback`() async throws {
        let refusing: FunctionTable = { key in
            key.layout == .singlePass && key.stage == .final ? (key.functions.vertex, "no_such_fetch") : key.functions
        }
        let fallback = try await Self.backend(functions: refusing)
        #expect(fallback.passLayout == .twoPass)
        #expect(!fallback.capabilities.features.contains(.readsRenderTargetInPass))
        let reference = try await Self.backend()
        #expect(reference.passLayout == .singlePass)
        #expect(GPUCapabilities(features: .all, maxTextureSide: 8192).passLayout == .singlePass)
        #expect(GPUCapabilities(features: [], maxTextureSide: 8192).passLayout == .twoPass)
    }

    @Test(.requiresGPU) func `E-PASS-2 an empty frame is still one pass`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            _ = try renderer.render(FrameDescription(clearColor: Self.clear), target: RenderTarget(width: 3, height: 3))
            #expect(renderer.counters.renderPasses == passCount, "\(restrictions)")
            #expect(renderer.counters.draws == 1)
            #expect(renderer.counters.pipelineBinds == 1)
        }
    }

    @Test(.requiresGPU) func `E-PASS-2 empty and partly covered frames are defined on both layouts`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for format in [PixelFormat.rgba8Unorm, .bgra8Unorm] {
                let target = RenderTarget(width: 33, height: 7, format: format)
                let empty = try renderer.render(FrameDescription(clearColor: Self.clear), target: target)
                #expect(try matchesExactly(empty, expectedImage(width: 33, height: 7, clear: Self.clear) { _, _ in nil }))
                let third = FrameDescription(clearColor: Self.clear, quads: [Quad(x: 0, y: 0, width: 11, height: 7, color: .green)])
                let covered = try renderer.render(third, target: target)
                #expect(try matchesExactly(covered, expectedImage(width: 33, height: 7, clear: Self.clear) { x, _ in
                    x < 11 ? .green : nil
                }))
            }
        }
    }

    @Test(.requiresGPU) func `E-PASS-2 negative control a missing final stage fails the coverage check`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let backend = try await Self.backend(restrictions: restrictions)
            backend.skipsFinalStage = true
            let frame = FrameDescription(clearColor: Self.clear, quads: [Quad(x: 0, y: 0, width: 11, height: 7, color: .green)])
            let image = try Self.render(backend, frame, width: 33, height: 7)
            // The passes are the layout's with the stage left out: what is missing is the draw, not a pass.
            #expect(backend.counters.renderPasses == passCount, "\(restrictions)")
            #expect(try !matchesExactly(image, expectedImage(width: 33, height: 7, clear: Self.clear) { x, _ in
                x < 11 ? .green : nil
            }))
            #expect(backend.counters.draws == 1)
        }
    }

    @Test(.requiresGPU) func `Perf E-PASS-2 passes per frame`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let postcard = try HarnessScene.postcard()
        try postcard.load(into: renderer)
        _ = try postcard.render(at: .zero, with: renderer)
        print("PERF frame.passes \(renderer.counters.renderPasses) passes count")
        #expect(renderer.counters.renderPasses == 1)
    }

    // MARK: E-PASS-6

    /// The layout the renderer made without restrictions must report on a host, and the passes a frame takes on
    /// it (E-PASS-2): the single pass, and the two-pass fallback in the iOS Simulator alone.
    static func defaultLayout(simulator: Bool) -> (layout: PassLayout, passes: Int) {
        simulator ? (.twoPass, 2) : (.singlePass, 1)
    }

    /// What is wrong with a renderer made without restrictions that reports `layout` and took `passes` for its
    /// last frame, on a host that is the Simulator or is not; nil when both are that host's. Every test that makes
    /// its renderer without restrictions and asserts no pass count stands on this being nil for the gate's host.
    static func defaultRendererFault(layout: PassLayout, passes: Int, simulator: Bool) -> String? {
        let expected = defaultLayout(simulator: simulator)
        guard layout == expected.layout, passes == expected.passes else {
            return "the default renderer is on \(layout) with \(passes) passes per frame; this host's is \(expected.layout) with \(expected.passes)"
        }
        return nil
    }

    /// One postcard frame on `renderer`, and the check on what it then reports, for this host.
    static func defaultRendererFault(of renderer: OffscreenRenderer, simulator: Bool) throws -> String? {
        let postcard = try HarnessScene.postcard()
        try postcard.load(into: renderer)
        _ = try postcard.render(at: .zero, with: renderer)
        return defaultRendererFault(
            layout: renderer.capabilities.passLayout, passes: renderer.counters.renderPasses, simulator: simulator)
    }

    @Test(.requiresGPU) func `E-PASS-6 the default renderer is on the layout of its host`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        // The host is read, never assumed: on the Mac this is the single pass and 1, in the Simulator the fallback
        // and 2 (`E-PASS-6 the expected layout is the fallback in the Simulator alone` pins which is which).
        #expect(try Self.defaultRendererFault(of: renderer, simulator: MetalBackend.runsInSimulator) == nil)
    }

    @Test(.requiresGPU) func `E-PASS-6 the default capturing renderer is on the layout of its host`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        #expect(try Self.defaultRendererFault(of: renderer, simulator: MetalBackend.runsInSimulator) == nil)
    }

    @Test(.requiresGPU) func `E-PASS-6 a default renderer on a device without framebuffer fetch fails the check on the Mac`() async throws {
        // The device the row is about: no restrictions, and the single pass's final stage does not build.
        let refusing: FunctionTable = { key in
            key.layout == .singlePass && key.stage == .final ? (key.functions.vertex, "no_such_fetch") : key.functions
        }
        let backend = try await Self.backend(functions: refusing)
        let frame = FrameDescription(clearColor: Self.clear, quads: [Quad(x: 0, y: 0, width: 2, height: 2, color: .green)])
        _ = try Self.render(backend, frame, width: 4, height: 4)
        #expect(backend.passLayout == .twoPass)
        #expect(backend.counters.renderPasses == 2)
        let onMac = Self.defaultRendererFault(layout: backend.passLayout, passes: backend.counters.renderPasses, simulator: false)
        #expect(onMac == "the default renderer is on twoPass with 2 passes per frame; this host's is singlePass with 1")
        // The same renderer is what the Simulator's host expects: the check reads the host, not a constant.
        #expect(Self.defaultRendererFault(layout: backend.passLayout, passes: backend.counters.renderPasses, simulator: true) == nil)
    }

    @Test(.requiresGPU) func `E-PASS-6 control the floor renderer reports the two-pass layout`() async throws {
        let renderer = try await HarnessGPU.makeRenderer(restrictions: .floor)
        #expect(try Self.defaultRendererFault(of: renderer, simulator: false) != nil)
        #expect(renderer.capabilities.passLayout == .twoPass)
        #expect(renderer.counters.renderPasses == 2)
        let capturing = try await HarnessGPU.makeCapturingRenderer(restrictions: .floor)
        #expect(try Self.defaultRendererFault(of: capturing, simulator: false) != nil)
        #expect(capturing.capabilities.passLayout == .twoPass)
        #expect(capturing.counters.renderPasses == 2)
    }

    @Test func `E-PASS-6 the expected layout is the fallback in the Simulator alone`() {
        let mac = Self.defaultLayout(simulator: false)
        #expect(mac.layout == .singlePass)
        #expect(mac.passes == 1)
        #expect(mac.passes == PassLayout.singlePass.passes.count)
        let simulator = Self.defaultLayout(simulator: true)
        #expect(simulator.layout == .twoPass)
        #expect(simulator.passes == 2)
        #expect(simulator.passes == PassLayout.twoPass.passes.count)
    }

    @Test func `E-PASS-6 a layout and a pass count that disagree fail the check`() {
        #expect(Self.defaultRendererFault(layout: .singlePass, passes: 1, simulator: false) == nil)
        #expect(Self.defaultRendererFault(layout: .twoPass, passes: 2, simulator: true) == nil)
        // The layout right and the count wrong, on each host.
        #expect(Self.defaultRendererFault(layout: .singlePass, passes: 2, simulator: false) != nil)
        #expect(Self.defaultRendererFault(layout: .singlePass, passes: 0, simulator: false) != nil)
        #expect(Self.defaultRendererFault(layout: .twoPass, passes: 1, simulator: true) != nil)
        // The count right and the layout wrong.
        #expect(Self.defaultRendererFault(layout: .twoPass, passes: 1, simulator: false) != nil)
        #expect(Self.defaultRendererFault(layout: .singlePass, passes: 2, simulator: true) != nil)
        // The reference path is not what the Simulator's host expects.
        #expect(Self.defaultRendererFault(layout: .singlePass, passes: 1, simulator: true) != nil)
    }

    // MARK: E-PASS-3

    @Test func `E-PASS-3 opaque draws come first with blending off`() throws {
        let frame = FrameDescription(quads: [
            Quad(x: 0, y: 0, width: 2, height: 2, color: .red),
            Quad(x: 0, y: 0, width: 2, height: 2, texture: "t"),
            Quad(x: 0, y: 0, width: 2, height: 2, color: .blue, blend: .premultipliedOver),
            Quad(x: 0, y: 0, width: 2, height: 2, texture: "t", blend: .premultipliedOver),
        ])
        let plan = try FramePlan(frame: frame, target: RenderTarget(width: 2, height: 2), options: RenderOptions(), table: .testing(resident: ["t": (1, 1)]))
        #expect(plan.draws.map(\.blend) == [.opaque, .opaque, .premultipliedOver, .premultipliedOver])
        for layout in PassLayout.allCases {
            for draw in plan.draws {
                let key = PipelineKey.scene(draw.source, blend: draw.blend, layout: layout, targetFormat: .bgra8Unorm)
                #expect(key.attachments.allSatisfy { $0.blend == (($0.writes && draw.blend == .premultipliedOver) ? .premultipliedOver : .opaque) })
            }
        }
    }

    static let halfRed = RGBA8(128, 0, 0, 128)

    static func blendFrame(_ blend: Quad.Blend) -> FrameDescription {
        FrameDescription(clearColor: .black, quads: [
            Quad(x: 0, y: 0, width: 4, height: 4, color: .blue),
            Quad(x: 1, y: 1, width: 2, height: 2, color: halfRed, blend: blend),
        ])
    }

    @Test(.requiresGPU) func `E-PASS-3 premultiplied over blends on the GPU`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let image = try renderer.render(Self.blendFrame(.premultipliedOver), target: RenderTarget(width: 4, height: 4))
            let mixed = try #require(image[1, 2])
            // Linear light (E-COL-1): red keeps its premultiplied value, blue is encode(1 - 128/255) = 187.
            #expect(abs(Int(mixed.r) - 128) <= 1 && mixed.g == 0 && abs(Int(mixed.b) - 187) <= 1 && mixed.a == 255)
            #expect(image[0, 0] == .blue && image[3, 3] == .blue)
            // A quarter-alpha source keeps the destination's alpha at 1: `1 - source alpha`, not `source alpha`.
            let quarter = FrameDescription(clearColor: .black, quads: [
                Quad(x: 0, y: 0, width: 2, height: 2, color: .blue),
                Quad(x: 0, y: 0, width: 2, height: 2, color: RGBA8(64, 0, 0, 64), blend: .premultipliedOver),
            ])
            let thin = try #require(try renderer.render(quarter, target: RenderTarget(width: 2, height: 2))[1, 1])
            #expect(abs(Int(thin.r) - 64) <= 1 && thin.g == 0 && abs(Int(thin.b) - 224) <= 1 && thin.a == 255)
        }
    }

    @Test func `E-PASS-3 an opaque quad after a blended one throws opaqueAfterBlended`() {
        let frame = FrameDescription(quads: [
            Quad(x: 0, y: 0, width: 2, height: 2, color: .red),
            Quad(x: 0, y: 0, width: 2, height: 2, color: .red, blend: .premultipliedOver),
            Quad(x: 0, y: 0, width: 2, height: 2, color: .red),
            Quad(x: 0, y: 0, width: 2, height: 2, color: .red),
        ])
        #expect(throws: EngineError.opaqueAfterBlended(index: 2)) {
            try FramePlan(frame: frame, target: RenderTarget(width: 2, height: 2), options: RenderOptions(), table: .testing(resident: ["t": (1, 1)]))
        }
    }

    @Test(.requiresGPU) func `E-PASS-3 negative control an opaque quad does not blend`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let image = try renderer.render(Self.blendFrame(.opaque), target: RenderTarget(width: 4, height: 4))
        #expect(image[1, 2] == Self.halfRed)
        let mixed = try #require(image[1, 2])
        #expect(!(abs(Int(mixed.b) - 187) <= 1 && mixed.a == 255))
    }

    @Test func `E-PASS-3 all opaque all blended and empty frames are valid`() throws {
        let target = RenderTarget(width: 2, height: 2)
        for blend in Quad.Blend.allCases {
            let frame = FrameDescription(quads: (0..<3).map { _ in Quad(x: 0, y: 0, width: 1, height: 1, color: .red, blend: blend) })
            let plan = try FramePlan(frame: frame, target: target, options: RenderOptions(), table: .testing(resident: ["t": (1, 1)]))
            #expect(plan.draws.count == 3 && plan.draws.allSatisfy { $0.blend == blend })
        }
        #expect(try FramePlan(frame: FrameDescription(), target: target, options: RenderOptions(), table: .testing(resident: ["t": (1, 1)])).draws.isEmpty)
    }

    @Test func `E-PASS-3 a culled opaque quad after a blended one still throws`() {
        let frame = FrameDescription(quads: [
            Quad(x: 0, y: 0, width: 2, height: 2, color: .red, blend: .premultipliedOver),
            Quad(x: 0, y: 0, width: 0, height: 2, color: .red),
        ])
        #expect(throws: EngineError.opaqueAfterBlended(index: 1)) {
            try FramePlan(frame: frame, target: RenderTarget(width: 2, height: 2), options: RenderOptions(), table: .testing(resident: ["t": (1, 1)]))
        }
        let nonFinite = FrameDescription(quads: [
            Quad(x: 0, y: 0, width: 2, height: 2, color: .red, blend: .premultipliedOver),
            Quad(x: .nan, y: 0, width: 1, height: 1, color: .red),
        ])
        #expect(throws: EngineError.invalidQuad(index: 1)) {
            try FramePlan(frame: nonFinite, target: RenderTarget(width: 2, height: 2), options: RenderOptions(), table: .testing(resident: ["t": (1, 1)]))
        }
    }

    // MARK: E-API-3

    @Test(.requiresGPU) func `E-API-3 the corpus renders with every optional feature forced off`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for entry in try SyntheticCorpus.generate() {
                try renderer.setTexture(entry.textureID, image: entry.image)
                let frame = FrameDescription(clearColor: Self.clear, quads: [
                    Quad(x: 0, y: 0, width: Float(entry.image.width), height: Float(entry.image.height), texture: entry.textureID),
                ])
                let image = try renderer.render(frame, target: RenderTarget(width: entry.image.width, height: entry.image.height))
                #expect(try matchesExactly(image, entry.image), "\(entry.name) on \(renderer.capabilities.passLayout)")
            }
        }
    }

    @Test(.requiresGPU) func `E-API-3 control an entry drawn one pixel off misses its image with every optional feature forced off`() async throws {
        // The comparison of the test above, on the floor renderer, can fail: the same quad one pixel to the right.
        let renderer = try await HarnessGPU.makeRenderer(restrictions: .floor)
        for entry in try SyntheticCorpus.generate() {
            try renderer.setTexture(entry.textureID, image: entry.image)
            let frame = FrameDescription(clearColor: Self.clear, quads: [
                Quad(x: 1, y: 0, width: Float(entry.image.width), height: Float(entry.image.height), texture: entry.textureID),
            ])
            let image = try renderer.render(frame, target: RenderTarget(width: entry.image.width, height: entry.image.height))
            let control = try GoldenCheck.control(image, against: entry.image, tier: .nearExact(.exact), breaking: "the entry drawn one pixel to the right")
            #expect(control.passed, "\(entry.name): \(control.summary)")
        }
    }

    @Test(.requiresGPU) func `E-API-3 the capability probe reports features not families`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        #expect(renderer.capabilities == GPUCapabilities(features: .all, maxTextureSide: 16384))
        let floor = try await HarnessGPU.makeRenderer(restrictions: .floor)
        #expect(floor.capabilities == GPUCapabilities(features: [], maxTextureSide: 8192))
        #expect(MetalBackend.maxTextureSide(simulator: false) == 16384)
        #expect(MetalBackend.maxTextureSide(simulator: true) == 8192)
        #expect(!MetalBackend.runsInSimulator)
    }

    @Test func `E-API-3 forcing a feature off that the device lacks changes nothing`() {
        let lacking = GPUCapabilities(features: [], maxTextureSide: 8192)
        #expect(lacking.restricted(by: .floor) == lacking)
        #expect(lacking.restricted(by: .none) == lacking)
        #expect(lacking.restricted(by: .floor).passLayout == .twoPass)
    }

    @Test(.requiresGPU) func `E-API-3 a texture past the probed limit is refused`() async throws {
        let floor = try await HarnessGPU.makeRenderer(restrictions: .floor)
        #expect(throws: EngineError.invalidTargetSize(width: 8193, height: 1)) {
            try floor.render(FrameDescription(), target: RenderTarget(width: 8193, height: 1))
        }
        #expect(throws: EngineError.invalidTargetSize(width: 1, height: 8193)) {
            try floor.render(FrameDescription(), target: RenderTarget(width: 1, height: 8193))
        }
        _ = try floor.render(FrameDescription(), target: RenderTarget(width: 8192, height: 1))
        // A texture is a page: D18 holds it to 8192 whatever the device allows (E-TEX-9), and a lower probed
        // limit refuses more (here, a limit lowered to 4096).
        let wide = try PixelImage(width: 8193, height: 1, filledWith: .red)
        #expect(throws: EngineError.texturePageTooLarge(width: 8193, height: 1)) {
            try floor.setTexture("wide", image: wide)
        }
        let tall = try PixelImage(width: 1, height: 8193, filledWith: .red)
        #expect(throws: EngineError.texturePageTooLarge(width: 1, height: 8193)) {
            try floor.setTexture("tall", image: tall)
        }
        try floor.setTexture("edge", image: PixelImage(width: 8192, height: 1, filledWith: .red))
        let lowered = try await HarnessGPU.makeRenderer(restrictions: GPURestrictions(maxTextureSide: 4096))
        #expect(throws: EngineError.textureTooLarge(width: 4097, height: 1, limit: 4096)) {
            try lowered.setTexture("wide", image: PixelImage(width: 4097, height: 1, filledWith: .red))
        }
        #expect(throws: EngineError.textureTooLarge(width: 1, height: 4097, limit: 4096)) {
            try lowered.setTexture("tall", image: PixelImage(width: 1, height: 4097, filledWith: .red))
        }
        try lowered.setTexture("edge", image: PixelImage(width: 4096, height: 1, filledWith: .red))
        let full = try await HarnessGPU.makeRenderer()
        #expect(throws: EngineError.texturePageTooLarge(width: 8193, height: 1)) {
            try full.setTexture("wide", image: wide)
        }
        try full.setTexture("edge", image: PixelImage(width: 8192, height: 1, filledWith: .red))
        #expect(throws: EngineError.invalidTargetSize(width: 16385, height: 1)) {
            try full.render(FrameDescription(), target: RenderTarget(width: 16385, height: 1))
        }
    }

    @Test(.requiresGPU) func `E-API-3 the probed limit is 16384 on the Mac`() async throws {
        let renderer = try await HarnessGPU.makeRenderer(restrictions: GPURestrictions(maxTextureSide: 20000))
        #expect(renderer.capabilities.maxTextureSide == 16384)
        let lowered = try await HarnessGPU.makeRenderer(restrictions: GPURestrictions(maxTextureSide: 4096))
        #expect(lowered.capabilities.maxTextureSide == 4096)
        #expect(lowered.capabilities.passLayout == .singlePass)
    }
}
