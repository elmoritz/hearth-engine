import Foundation
import HearthHarness
import Metal
import Testing

@testable import HearthEngine

/// E-LAYER-1, -3, -4 and -6 on a real device: a layer renders the pixels of the same tiles loose, a frame in
/// flight keeps the version it names, culling renders the draw-everything picture on every test projection, and a
/// tile at (4095, 4095) renders as the tile at (0, 0), at rest and while the camera pans. Every comparison is
/// against a render or a value made here; no image is stored.
@Suite struct LayerGPUTests {
    static let target = LayerPlanTests.target

    /// The atlas's four regions: checkers of three-texel squares in two colours of each region's own.
    static func atlasImage() throws -> PixelImage {
        let colours: [(RGBA8, RGBA8)] = [
            (RGBA8(230, 60, 40), RGBA8(250, 200, 60)), (RGBA8(40, 90, 220), RGBA8(120, 220, 250)),
            (RGBA8(30, 160, 70), RGBA8(200, 240, 120)), (RGBA8(150, 40, 170), RGBA8(250, 150, 220)),
        ]
        return try TextureFixtures.image(width: 64, height: 64) { x, y in
            let pair = colours[(y / 32) * 2 + x / 32]
            return (x / 3 + y / 3) % 2 == 0 ? pair.0 : pair.1
        }
    }

    static func renderer(_ restrictions: GPURestrictions = .none) async throws -> OffscreenRenderer {
        let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
        let page = KTX2File(levels: [try atlasImage()], regions: LayerPlanTests.regions).encode()
        _ = try await renderer.textures.load(LayerPlanTests.atlas, from: .bytes(page))
        return renderer
    }

    // MARK: E-LAYER-1

    @Test(.requiresGPU) func `E-LAYER-1 a layer and the same tiles loose render identical pixels`() async throws {
        for layout in bothPassLayouts {
            let renderer = try await Self.renderer(layout.restrictions)
            for raised in [false, true] {
                let tiles = LayerPlanTests.map(raised: raised)
                let snapshot = try LayerPlanTests.snapshot(tiles)
                for kind in CorpusProjection.allCases {
                    let projection = try kind.grid(origin: WorldPoint(x: 30, y: -40))
                    let camera = try LayerPlanTests.camera(kind)
                    let layered = try renderer.render(FrameDescription(clearColor: .black, projection: projection, tileLayers: [snapshot], camera: camera), target: Self.target)
                    let instances = renderer.counters.instances
                    // Every tile of the map loose, in the order given: the culled tiles leave no pixel.
                    let loose = try renderer.render(FrameDescription(clearColor: .black, projection: projection, tiles: tiles, camera: camera), target: Self.target)
                    #expect(try matchesExactly(layered, loose), "\(kind) raised \(raised) \(layout.restrictions)")
                    #expect(layered.sha256 == loose.sha256 && renderer.counters.renderPasses == layout.passes)
                    // The layer drew fewer instances: it culled.
                    #expect(instances < renderer.counters.instances, "\(kind) raised \(raised): \(instances)")
                    // And the picture is not empty: tiles, textured regions and the clear colour all show.
                    let colours = Set(layered.bytes.indices.filter { $0 % 4 == 0 }.map { layered.bytes[$0] })
                    #expect(colours.count > 20, "\(kind) raised \(raised)")
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-LAYER-1 control tiles placed without their chunk's origin differ`() async throws {
        let renderer = try await Self.renderer()
        var broken = RenderOptions()
        broken.controls.chunkOrigin = false
        let tiles = LayerPlanTests.map(raised: false)
        let snapshot = try LayerPlanTests.snapshot(tiles)
        for kind in CorpusProjection.allCases {
            let projection = try kind.grid(origin: WorldPoint(x: 30, y: -40))
            let camera = try LayerPlanTests.camera(kind)
            let layered = FrameDescription(clearColor: .black, projection: projection, tileLayers: [snapshot], camera: camera)
            let loose = try renderer.render(FrameDescription(clearColor: .black, projection: projection, tiles: tiles, camera: camera), target: Self.target)
            let control = try GoldenCheck.control(
                try renderer.render(layered, target: Self.target, options: broken), against: loose, tier: .nearExact(.exact),
                breaking: "every chunk's tiles placed at the first chunk's lattice points")
            #expect(control.passed, "\(kind): \(control.summary)")
            // The control differs from the happy case in the chunk origin alone.
            #expect(try matchesExactly(try renderer.render(layered, target: Self.target), loose), "\(kind)")
        }
    }

    // MARK: E-LAYER-3

    /// The 40x32 target of the ring as 5x4 orthogonal tiles of 8 pixels, each in a colour of `version` and its place.
    static func ringTiles(_ version: Int) -> [Tile] {
        (0..<20).map { Tile(at: LatticePoint(i: $0 % 5, j: $0 / 5), fill: .color(RGBA8(UInt8(40 * version + 10), UInt8($0 * 12), UInt8(200 - $0 * 7)))) }
    }

    static func ringImage(_ version: Int) throws -> PixelImage {
        let tiles = ringTiles(version)
        // The ring's 40x32 target.
        return try expectedImage(width: 40, height: 32) { x, y in
            guard case .color(let colour) = tiles[(y / 8) * 5 + x / 8].fill else { return nil }
            return colour
        }
    }

    /// Submits `frame` through the rig's submitter into a texture of its own, read back in its command buffer.
    @MainActor
    static func submit(_ frame: FrameDescription, _ rig: RingGPUTests.Rig) throws -> (SubmissionID, () throws -> PixelImage) {
        let texture = try rig.texture()
        let backend = rig.submitter.backend
        var readback: MTLBuffer?
        let id = try rig.submitter.submit(frame, into: texture) { commands, _ throws(EngineError) in
            readback = try backend.readback(of: texture, target: RingGPUTests.target, commands: commands)
        }
        let buffer = readback
        return (id, { try MetalBackend.image(from: #require(buffer), target: RingGPUTests.target) })
    }

    @MainActor
    @Test(.requiresGPU) func `E-LAYER-3 an edit while a frame is in flight does not change it`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let rig = try await RingGPUTests.Rig(restrictions: restrictions)
            defer { #expect(rig.submitter.backend.counters.renderPasses == passCount, "\(restrictions)") }
            let projection = try GridProjection.orthogonal(cell: 8)
            let layer = TileLayer(bounds: GridBounds(i: 0...4, j: 0...3))
            try layer.edit(setting: Self.ringTiles(1))
            let gate = try rig.hold()
            // Frame A names version 1 and is in flight; B is A's description, submitted after the edit.
            let described = FrameDescription(projection: projection, tileLayers: [layer.snapshot()])
            let a = try Self.submit(described, rig)
            try layer.edit(setting: Self.ringTiles(2))
            #expect(layer.snapshot().version == 2)
            let b = try Self.submit(described, rig)
            let c = try Self.submit(FrameDescription(projection: projection, tileLayers: [layer.snapshot()]), rig)
            #expect(rig.outcomes.isEmpty)
            gate.commit()
            await rig.wait(for: [a.0, b.0, c.0])
            #expect(try matchesExactly(try a.1(), try Self.ringImage(1)), "\(restrictions)")
            #expect(try matchesExactly(try b.1(), try Self.ringImage(1)), "\(restrictions)")
            #expect(try matchesExactly(try c.1(), try Self.ringImage(2)), "\(restrictions)")
            #expect([a.0, b.0, c.0].allSatisfy { rig.outcomes[$0] == .completed })
        }
    }

    @MainActor
    @Test(.requiresGPU) func `E-LAYER-3 control a description built after the edit shows it`() async throws {
        let rig = try await RingGPUTests.Rig()
        let projection = try GridProjection.orthogonal(cell: 8)
        let layer = TileLayer(bounds: GridBounds(i: 0...4, j: 0...3))
        try layer.edit(setting: Self.ringTiles(1))
        let gate = try rig.hold()
        // Broken: frame 0 is described after the edit, so it names version 2.
        try layer.edit(setting: Self.ringTiles(2))
        let late = try Self.submit(FrameDescription(projection: projection, tileLayers: [layer.snapshot()]), rig)
        gate.commit()
        await rig.wait(for: [late.0])
        let control = try GoldenCheck.control(
            try late.1(), against: try Self.ringImage(1), tier: .nearExact(.exact), breaking: "the frame described after the edit")
        #expect(control.passed, "\(control.summary)")
        // The two versions are told apart: what it drew is version 2.
        #expect(try matchesExactly(try late.1(), try Self.ringImage(2)))
    }

    // MARK: E-LAYER-4

    /// The terraced map on `kind` through `camera`, culled and drawn whole.
    static func culledAndWhole(
        _ renderer: OffscreenRenderer, _ snapshot: TileLayer.Snapshot, _ projection: GridProjection, _ camera: Camera, options: RenderOptions = RenderOptions()
    ) throws -> (culled: PixelImage, whole: PixelImage, culledInstances: Int) {
        let frame = FrameDescription(clearColor: .magenta, projection: projection, tileLayers: [snapshot], camera: camera)
        let culled = try renderer.render(frame, target: LayerPlanTests.cullTarget, options: options)
        let instances = renderer.counters.instances
        // The reference walks all 65,536 tiles, four times E-LAYER-7's ceiling: not a camera, so the ceiling is off.
        var everything = RenderOptions(visibleTileLimit: .max)
        everything.controls.layerCulling = false
        return (culled, try renderer.render(frame, target: LayerPlanTests.cullTarget, options: everything), instances)
    }

    @Test(.requiresGPU) func `E-LAYER-4 culled frames equal the draw-everything render`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let snapshot = try LayerPlanTests.terraced()
        var random = SplitMix64(seed: 0x1A7E_0414)
        for kind in CorpusProjection.allCases {
            let projection = try kind.grid()
            var shown = 0
            for index in 0..<8 {
                let camera = try LayerPlanTests.randomCamera(projection, &random)
                let result = try Self.culledAndWhole(renderer, snapshot, projection, camera)
                #expect(try matchesExactly(result.culled, result.whole), "\(kind) camera \(index)")
                #expect(result.culledInstances < renderer.counters.instances, "\(kind) camera \(index)")
                shown += result.culled.bytes.indices.filter { $0 % 4 == 1 && result.culled.bytes[$0] != 0 }.count
            }
            // The cameras showed the map, not only the clear colour (magenta has no green).
            #expect(shown > 8 * 1000, "\(kind): \(shown)")
        }
    }

    /// A camera on `kind` at scale 1.3 whose bottom edge lies where raised tops stand over grounds below the target,
    /// moved by `step` pixels down and right per frame.
    static func edgeCamera(_ projection: GridProjection, frame: Int = 0, step: Double = 0, centre: GridPoint) throws -> Camera {
        let world = projection.worldPoint(of: centre)
        let scale = 1.3
        return try Camera(
            scale: scale,
            translation: ViewPoint(
                x: Double(LayerPlanTests.cullTarget.width) / 2 - world.x * scale + Double(frame) * step,
                y: Double(LayerPlanTests.cullTarget.height) - world.y * scale + Double(frame) * step))
    }

    /// The tiles a frame of the pan culls to, on the plan, and the raised ones among them whose prism meets the
    /// target across its bottom edge.
    static func panCull(
        _ snapshot: TileLayer.Snapshot, _ projection: GridProjection, _ camera: Camera
    ) throws -> (culled: Set<LatticePoint>, raisedAtBottom: Set<LatticePoint>) {
        let described = FrameDescription(clearColor: .magenta, projection: projection, tileLayers: [snapshot], camera: camera)
        let traced = try LayerPlanTests.plan(described, recording: true, target: LayerPlanTests.cullTarget).trace?.layerTiles ?? []
        let rect = LayerPlanTests.rect(camera, LayerPlanTests.cullTarget)
        let raised = traced.filter { entry in
            let prism = LayerPlanTests.prism(projection, entry.tile.at, level: entry.tile.level)
            return entry.tile.level > 0 && prism.intersects(rect) && prism.minY < rect.maxY && prism.maxY > rect.maxY
        }
        return (Set(traced.map(\.tile.at)), Set(raised.map(\.tile.at)))
    }

    @Test(.requiresGPU) func `E-LAYER-4 no tile pops at a screen edge during a pan`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        // The terraces of the 256x256 map on a 64x64 one: the same steps at the edges, a sixteenth of the reference.
        let snapshot = try LayerPlanTests.terraced(side: 64)
        let step = 0.37, centre = GridPoint(i: 12, j: 4)
        for kind in CorpusProjection.allCases {
            let projection = try kind.grid()
            // The bottom edge over the level-3 plateau at (8...11, 0...3) and its neighbours, the left edge near
            // the chunk seam at i = 16.
            #expect(ElevationGPUTests.terrace(9, 1) == 3 && ElevationGPUTests.terrace(16, 0) == 0)
            func camera(_ frame: Int) throws -> Camera {
                try Self.edgeCamera(projection, frame: frame, step: step, centre: centre)
            }
            // The pan starts where its middle step carries a raised top, standing across the bottom edge, out of the
            // culled set: found on the plan, so on every projection the pan crosses a cull boundary where it can pop.
            // 400 steps move the view 114 world units up, more than three rows of any test projection.
            let start = try #require(try (0..<400).first { start in
                let leaving = try Self.panCull(snapshot, projection, try camera(start + 7)).raisedAtBottom
                return !leaving.subtracting(try Self.panCull(snapshot, projection, try camera(start + 8)).culled).isEmpty
            }, "\(kind): no pan start moves a raised top out across the bottom edge")
            var changed = 0
            var previous: PixelImage?
            var culled = [Set<LatticePoint>]()
            var raisedAtBottom = [Set<LatticePoint>]()
            for frame in 0..<16 {
                let camera = try camera(start + frame)
                let result = try Self.culledAndWhole(renderer, snapshot, projection, camera)
                #expect(try matchesExactly(result.culled, result.whole), "\(kind) frame \(frame)")
                if let previous, previous != result.culled { changed += 1 }
                previous = result.culled
                let cull = try Self.panCull(snapshot, projection, camera)
                culled.append(cull.culled)
                raisedAtBottom.append(cull.raisedAtBottom)
            }
            // It is a pan: every frame moves the picture.
            #expect(changed == 15, "\(kind): \(changed)")
            // And the culled set changes during it: a raised tile whose prism meets the target across the bottom edge
            // in frame 7 is culled away in frame 8, and both frames were the draw-everything picture.
            let left = raisedAtBottom[7].subtracting(culled[8])
            #expect(!left.isEmpty && left.isSubset(of: culled[7]), "\(kind): \(raisedAtBottom[7].count) raised at the bottom edge")
            #expect(zip(culled, culled.dropFirst()).contains { $0 != $1 }, "\(kind): the culled set never changed")
        }
    }

    @Test(.requiresGPU) func `E-LAYER-4 control culling without the elevation padding drops raised tiles at the bottom edge`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let snapshot = try LayerPlanTests.terraced(side: 64)
        var flat = RenderOptions()
        flat.controls.layerElevationPadding = false
        for kind in CorpusProjection.allCases {
            let projection = try kind.grid()
            // Every test projection lifts a tile straight up the screen: a raised top over a ground below the
            // bottom edge shows in the target, and the unpadded box of that ground does not meet it.
            #expect(projection.k.x == 0 && projection.k.y < 0)
            // The first camera of a walk down the map whose bottom edge cuts such a top: on the plan, the padded walk
            // keeps a raised tile the unpadded one drops and that tile's prism meets the target; on the GPU, the
            // frame without it is another picture.
            var found: (camera: Camera, broken: PixelImage)?
            for frame in 0..<200 where found == nil {
                let camera = try Self.edgeCamera(projection, frame: frame, step: 1.7, centre: GridPoint(i: 12, j: 4))
                let described = FrameDescription(clearColor: .magenta, projection: projection, tileLayers: [snapshot], camera: camera)
                let padded = try LayerPlanTests.plan(described, recording: true, target: LayerPlanTests.cullTarget)
                let unpadded = try LayerPlanTests.plan(described, options: flat, recording: true, target: LayerPlanTests.cullTarget)
                let kept = Set(unpadded.trace?.layerTiles.map(\.tile.at) ?? [])
                let rect = LayerPlanTests.rect(camera, LayerPlanTests.cullTarget)
                let dropped = (padded.trace?.layerTiles ?? []).filter { !kept.contains($0.tile.at) && $0.tile.level > 0 }
                guard dropped.contains(where: { LayerPlanTests.prism(projection, $0.tile.at, level: $0.tile.level).intersects(rect) }) else { continue }
                let broken = try renderer.render(described, target: LayerPlanTests.cullTarget, options: flat)
                if try !matchesExactly(broken, try renderer.render(described, target: LayerPlanTests.cullTarget)) {
                    found = (camera, broken)
                }
            }
            let (camera, broken) = try #require(found, "\(kind): no camera cuts a raised top")
            let reference = try Self.culledAndWhole(renderer, snapshot, projection, camera)
            #expect(try matchesExactly(reference.culled, reference.whole), "\(kind)")
            let control = try GoldenCheck.control(
                broken, against: reference.whole, tier: .nearExact(.exact), breaking: "culling against the ground's box, not raised by the layer's highest level")
            #expect(control.passed, "\(kind): \(control.summary)")
        }
    }

    // MARK: E-LAYER-6

    /// The checker region of the atlas as one tile of a 4096x4096 layer at `at`, on `kind`, under a settled camera
    /// of a fractional scale that puts the tile's lattice point at the same view point wherever it is. At 2.5 the
    /// far tile's world point times the scale is a whole number of points on both projections, so a camera at
    /// rest puts both tiles at the same phase of the device pixel at every display scale.
    static func farFrame(_ kind: CorpusProjection, at: LatticePoint, display: Double, scale: Double = 2.5) throws -> FrameDescription {
        let projection = try kind.grid()
        let tile = Tile(at: at, fill: .region(LayerPlanTests.atlas, "r1", .linear))
        let snapshot = try TileLayer(bounds: GridBounds(i: 0...4095, j: 0...4095)).edit(setting: [tile])
        let world = projection.worldPoint(of: at)
        let camera = try Camera(scale: scale, translation: ViewPoint(x: 41.3 - world.x * scale, y: 22.6 - world.y * scale), pixelsPerPoint: display)
        return FrameDescription(clearColor: .black, projection: projection, tileLayers: [snapshot], camera: camera.settled())
    }

    @Test(.requiresGPU) func `E-LAYER-6 a tile at (4095, 4095) at rest renders as the same tile at (0, 0)`() async throws {
        let renderer = try await Self.renderer()
        for kind in [CorpusProjection.diamond48x28, .orthogonal] {
            for display in [1.0, 2, 3] {
                let near = try renderer.render(try Self.farFrame(kind, at: LatticePoint(i: 0, j: 0), display: display), target: Self.target)
                let far = try renderer.render(try Self.farFrame(kind, at: LatticePoint(i: 4095, j: 4095), display: display), target: Self.target)
                let check = try NearExact.compare(far, near, tolerance: SnapGPUTests.oneStep)
                #expect(check.passed, "\(kind) @\(display)x: \(check)")
                // The tile is there, textured: both checker colours show.
                #expect(Set(near.bytes.indices.filter { $0 % 4 == 0 }.map { near.bytes[$0] }).count > 4, "\(kind) @\(display)x")
            }
        }
    }

    /// The strip of E-QUAL-6 as the fill of tile (4095, 4095) of a 4096x4096 layer on a grid of strip-sized
    /// cells, under the pan camera moved to that tile.
    static func farPan(_ index: Int, display: Double, step: Double = 0.1) throws -> (FrameDescription, Camera) {
        let projection = try GridProjection(
            i: WorldVector(x: Double(SnapGPUTests.stripSize.width) / display, y: 0), j: WorldVector(x: 0, y: Double(SnapGPUTests.stripSize.height) / display))
        let at = LatticePoint(i: 4095, j: 4095)
        let snapshot = try TileLayer(bounds: GridBounds(i: 0...4095, j: 0...4095)).edit(setting: [Tile(at: at, fill: .region("strip", "all", .linear))])
        let world = projection.worldPoint(of: at)
        let pan = try SnapGPUTests.panCamera(index, step: step, display: display)
        let camera = try Camera(
            translation: ViewPoint(x: pan.translation.x - world.x, y: pan.translation.y - world.y), pixelsPerPoint: display)
        return (FrameDescription(clearColor: .black, projection: projection, tileLayers: [snapshot], camera: camera), camera)
    }

    @Test(.requiresGPU) func `E-LAYER-6 E-QUAL-6 passes with the camera at tile (4095, 4095)`() async throws {
        let renderer = try await SnapGPUTests.panRenderer()
        let strip = try SnapGPUTests.strip()
        for display in [2.0, 3.0] {
            var worst = 0.0
            var positions = [Double]()
            for index in 0..<SnapGPUTests.frames {
                let (frame, camera) = try Self.farPan(index, display: display)
                let image = try renderer.render(frame, target: SnapGPUTests.panTarget)
                // Where the tile's corner lands, in Double, as the engine maps it.
                let corner = (frame.projection?.worldPoint(of: LatticePoint(i: 4095, j: 4095))).map {
                    ((camera.translation.x + $0.x) * display, (camera.translation.y + $0.y) * display)
                }
                let left = try #require(corner).0, top = try #require(corner).1
                let reference = try SnapGPUTests.resampled(strip, left: left, top: top, target: SnapGPUTests.panTarget)
                let flip = try FLIP.compare(image, reference, pixelsPerDegree: SnapGPUTests.pixelsPerDegree)
                #expect(flip.mean <= 0.02, "frame \(index) at @\(Int(display))x: FLIP mean \(flip.mean)")
                worst = max(worst, flip.mean)
                positions.append(try SnapGPUTests.feature(in: image).x)
            }
            let steps = zip(positions.dropFirst(), positions).map { $0 - $1 }
            #expect(steps.count == 119 && steps.allSatisfy { $0 > 0 }, "@\(Int(display))x: smallest step \(steps.min() ?? 0)")
            #expect(SnapGPUTests.variance(steps) < 0.05, "@\(Int(display))x: step variance \(SnapGPUTests.variance(steps))")
            #expect(worst <= 0.02 && abs(positions[119] - positions[0] - 119 * 0.1 * display) < 0.05)
        }
    }

    @Test(.requiresGPU) func `E-LAYER-6 control camera maths in Float moves the far tile`() async throws {
        let renderer = try await Self.renderer()
        var broken = RenderOptions()
        broken.controls.cameraInDouble = false
        for kind in [CorpusProjection.diamond48x28, .orthogonal] {
            let display = 3.0
            let frame = try Self.farFrame(kind, at: LatticePoint(i: 4095, j: 4095), display: display)
            let projection = try #require(frame.projection), camera = try #require(frame.camera)
            // The error the Float map makes at the far tile's vertices, computed here: the control can fail.
            let error = projection.outline.map { vertex -> Double in
                let world = projection.worldPoint(of: LatticePoint(i: 4095 + vertex.i, j: 4095 + vertex.j))
                let exact = ((camera.translation.x + world.x * camera.scale) * display, (camera.translation.y + world.y * camera.scale) * display)
                let scale = Float(camera.scale), pixels = Float(display)
                let narrow = ((Float(camera.translation.x) + Float(world.x) * scale) * pixels, (Float(camera.translation.y) + Float(world.y) * scale) * pixels)
                return max(abs(Double(narrow.0) - exact.0), abs(Double(narrow.1) - exact.1))
            }.max() ?? 0
            #expect(error >= 0.02, "\(kind): \(error) px")
            let near = try renderer.render(try Self.farFrame(kind, at: LatticePoint(i: 0, j: 0), display: display), target: Self.target)
            let control = try GoldenCheck.control(
                try renderer.render(frame, target: Self.target, options: broken), against: near, tier: .nearExact(SnapGPUTests.oneStep),
                breaking: "the camera's map done in Float on a world point narrowed first")
            #expect(control.passed, "\(kind): \(control.summary)")
            // The control differs from the happy case in the camera's arithmetic alone.
            #expect(try NearExact.compare(try renderer.render(frame, target: Self.target), near, tolerance: SnapGPUTests.oneStep).passed)
        }
    }
}

