import Foundation
import HearthHarness
import Metal
import QuartzCore
import Testing

@testable import HearthEngine

/// Picking against the GPU (D17): the first hit agrees with the offscreen id buffer, the test oracle of E-PICK-1;
/// the real submitter hands the loop its plan's picking (E-PICK-5); the on-screen loop has no id stage (E-PICK-8).
@MainActor
@Suite struct PickGPUTests {
    static let target = RenderTarget(width: 128, height: 96)

    /// 40 opaque sprites, each one colour over its whole canvas, so its hit shape (`.canvas`) is its silhouette:
    /// whole-pixel rectangles, keys in three bands, half of them mirrored about a whole canvas pixel, under a
    /// camera of whole scale and translation. Sprite `n` carries id `100 + n`. None touches the target's corners.
    static func scene(seed: UInt64) throws -> FrameDescription {
        var rng = SplitMix64(seed: seed)
        var sprites = [Sprite]()
        for n in 0..<40 {
            let width = Int.random(in: 3...20, using: &rng), height = Int.random(in: 3...16, using: &rng)
            let x = Int.random(in: 2...(60 - width), using: &rng), y = Int.random(in: 2...(44 - height), using: &rng)
            let color = RGBA8(UInt8(40 + n * 5), UInt8(250 - n * 6), UInt8(n % 2 == 0 ? 30 : 220))
            sprites.append(Sprite(
                rect: PixelRect(x: Float(x), y: Float(y), width: Float(width), height: Float(height)),
                layers: [SpriteLayer(fill: .color(color))],
                mirrorAxis: Bool.random(using: &rng) ? Float(Int.random(in: 0...width, using: &rng)) : nil,
                order: SpriteOrder(band: Int.random(in: 0...2, using: &rng), depth: Float(Int.random(in: 0...9, using: &rng)), id: n),
                hit: Hit(id: PickID(UInt64(100 + n)))))
        }
        // A mirrored sprite may leave its rectangle; the camera keeps every one inside the target.
        return FrameDescription(clearColor: .black, sprites: sprites, camera: try Camera(scale: 1, translation: ViewPoint(x: 32, y: 24), pixelsPerPoint: 1))
    }

    /// The pick id the id image names at pixel (`x`, `y`): its drawable's, or nil for a pixel nobody owns.
    static func owner(_ capture: FrameCapture, _ x: Int, _ y: Int) -> PickID? {
        let id = IDMapGPUTests.ids(capture.idImage)[y * capture.idImage.width + x]
        guard id > 0, case .sprite(let index) = capture.drawList.drawables[id - 1].source else { return nil }
        return PickID(UInt64(100 + index))
    }

    /// The points of the comparison: 1,000 seeded pixel centres, and where `pick` and the id image disagree.
    static func disagreements(_ renderer: OffscreenRenderer, seed: UInt64, pick: ([PickID]) -> PickID?) throws -> (Int, Int) {
        let frame = try Self.scene(seed: seed)
        let capture = try renderer.capture(frame, target: Self.target)
        let picking = try renderer.plan(frame, target: Self.target).picking
        var rng = SplitMix64(seed: seed + 1)
        var wrong = 0
        var owned = 0
        let ids = IDMapGPUTests.ids(capture.idImage)
        for _ in 0..<1000 {
            let x = Int.random(in: 0..<Self.target.width, using: &rng), y = Int.random(in: 0..<Self.target.height, using: &rng)
            let expected = ids[y * Self.target.width + x] == 0 ? nil : Self.owner(capture, x, y)
            if expected != nil { owned += 1 }
            if pick(picking.hits(at: ViewPoint(x: Double(x) + 0.5, y: Double(y) + 0.5))) != expected {
                wrong += 1
            }
        }
        return (wrong, owned)
    }

    @Test(.requiresGPU) func `E-PICK-1 the first hit equals the id buffer at 1000 seeded points`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeCapturingRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for seed in [261 as UInt64, 2610] {
                let (wrong, owned) = try Self.disagreements(renderer, seed: seed) { $0.first }
                #expect(wrong == 0, "\(restrictions) seed \(seed)")
                // The points reach sprites and the clear colour alike.
                #expect(owned > 100 && owned < 900, "\(restrictions) seed \(seed)")
            }
        }
    }

    @Test(.requiresGPU) func `E-PICK-1 control the last hit in place of the first disagrees with the id buffer`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        let (wrong, _) = try Self.disagreements(renderer, seed: 261) { $0.last }
        #expect(wrong > 50)
    }

    @Test(.requiresGPU) func `E-PICK-1 points outside every sprite and on the target's corners agree`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        let frame = try Self.scene(seed: 261)
        let capture = try renderer.capture(frame, target: Self.target)
        let picking = try renderer.plan(frame, target: Self.target).picking
        for (x, y) in [(0, 0), (Self.target.width - 1, 0), (0, Self.target.height - 1), (Self.target.width - 1, Self.target.height - 1)] {
            #expect(Self.owner(capture, x, y) == nil, "(\(x), \(y))")
            #expect(picking.hits(at: ViewPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)).isEmpty, "(\(x), \(y))")
        }
        // Every pixel the id image leaves to nobody has no hit at its centre.
        let ids = IDMapGPUTests.ids(capture.idImage)
        var clear = 0
        for (pixel, id) in ids.enumerated() where id == 0 {
            clear += 1
            let x = pixel % Self.target.width, y = pixel / Self.target.width
            #expect(picking.hits(at: ViewPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)).isEmpty, "(\(x), \(y))")
        }
        #expect(clear > 1000)
    }

    @Test(.requiresGPU) func `E-PICK-1 a sprite behind a nearer raised tile is still picked where the id map hides it`() async throws {
        // The stated limit (HE-155): the render and the id map hide a sprite behind a step, the pick query does not.
        // A follow-up turns this around; until then it pins the disagreement.
        for (restrictions, passes) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeCapturingRenderer(restrictions: restrictions)
            for kind in CorpusProjection.allCases {
                let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[3])
                let placed = [ElevationSpriteGPUTests.card(2, GridPoint(i: 1.5, j: 0.5), on: projection)]
                let scan = ElevationSpriteGPUTests.scan(projection, placed)
                let frame = ElevationSpriteGPUTests.frame(projection, placed)
                let capture = try renderer.capture(frame, target: ElevationGPUTests.target)
                #expect(capture.counters.renderPasses == passes)
                let picking = try renderer.plan(frame, target: ElevationGPUTests.target).picking
                let ids = IDMapGPUTests.ids(capture.idImage)
                var hidden = 0, picked = 0
                for y in 0..<ElevationGPUTests.target.height {
                    for x in 0..<ElevationGPUTests.target.width {
                        let centre = WorldPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                        let here = scan.key(centre)
                        guard scan.inside(0, centre), here.sprite == nil, ElevationGPUTests.Terrace.around(centre).allSatisfy({ scan.key($0) == here }) else { continue }
                        hidden += 1
                        // Nobody's sprite in the id map, the tile in front's.
                        let id = ids[y * ElevationGPUTests.target.width + x]
                        if id > 0, case .sprite = capture.drawList.drawables[id - 1].source { continue }
                        if picking.hits(at: ViewPoint(x: centre.x, y: centre.y)).first == PickID(102) { picked += 1 }
                    }
                }
                #expect(hidden > 20 && picked == hidden, "\(kind) in \(passes): \(picked) of \(hidden)")
            }
        }
    }

    // MARK: E-PICK-5, the real submitter

    @Test(.requiresGPU) func `E-PICK-5 the real submitter hands the loop its plan's picking`() async throws {
        let device = try LoopGPUTests.device()
        let (layer, surface) = try LoopGPUTests.surface()
        layer.drawableSize = CGSize(width: 64, height: 32)
        let warmup = try await MetalBackend.warm(device: device, restrictions: .none, targetFormats: [.bgra8Unorm])
        let submitter = try MetalFrameSubmitter(backend: MetalBackend(device: device, warmup: warmup), options: RenderOptions())
        #expect(submitter.picking == Picking())
        let sprite = Sprite(rect: PixelRect(x: 4, y: 4, width: 8, height: 8), layers: [SpriteLayer(fill: .color(.red))], hit: Hit(id: PickID(5)))
        let frame = FrameDescription(sprites: [sprite])
        let drawable = try #require(surface.nextDrawable())
        let id = try submitter.submit(frame, to: drawable, presentAfter: nil)
        let plan = try FramePlan(frame: frame, target: RenderTarget(width: 64, height: 32, format: .bgra8Unorm), options: RenderOptions(), table: .empty)
        #expect(submitter.picking == plan.picking)
        #expect(submitter.picking.hits(at: ViewPoint(x: 8, y: 8)) == [PickID(5)])
        submitter.waitUntilScheduled(id)
    }

    @Test(.requiresGPU) func `E-LAYER-7 E-PICK-5 the real submitter refuses past the ceiling before its instance buffer`() async throws {
        let device = try LoopGPUTests.device()
        let (layer, surface) = try LoopGPUTests.surface()
        layer.drawableSize = CGSize(width: 64, height: 32)
        let warmup = try await MetalBackend.warm(device: device, restrictions: .none, targetFormats: [.bgra8Unorm])
        let submitter = try MetalFrameSubmitter(
            backend: MetalBackend(device: device, warmup: warmup), options: RenderOptions(visibleTileLimit: 64))
        // Cells of 4 pixels: the 64x32 drawable shows lattice points 0...15 by 0...7, so a layer of 8 by 8 shows
        // whole, exactly the ceiling; one more tile is past it.
        let projection = try GridProjection.orthogonal(cell: 4)
        let tiles = (0..<64).map { Tile(at: LatticePoint(i: $0 % 8, j: $0 / 8), fill: .color(.green)) }
        let atCeiling = try TileLayer(bounds: GridBounds(i: 0...15, j: 0...15)).edit(setting: tiles)
        let past = try TileLayer(bounds: GridBounds(i: 0...15, j: 0...15)).edit(setting: tiles + [Tile(at: LatticePoint(i: 8, j: 0), fill: .color(.green))])
        func frame(_ ground: TileLayer.Snapshot, hit: UInt64) -> FrameDescription {
            let sprite = Sprite(rect: PixelRect(x: 4, y: 4, width: 8, height: 8), layers: [SpriteLayer(fill: .color(.red))], hit: Hit(id: PickID(hit)))
            return FrameDescription(sprites: [sprite], projection: projection, tileLayers: [ground])
        }
        let first = try submitter.submit(frame(atCeiling, hit: 1), to: try #require(surface.nextDrawable()), presentAfter: nil)
        let (allocations, lengths, picking) = (submitter.instanceBufferAllocations, submitter.ringLengths, submitter.picking)
        #expect(picking.hits(at: ViewPoint(x: 8, y: 8)) == [PickID(1)] && allocations >= 1)
        let refused = try #require(surface.nextDrawable())
        #expect(throws: EngineError.tooManyVisibleTiles(count: 65, limit: 64)) {
            try submitter.submit(frame(past, hit: 2), to: refused, presentAfter: nil)
        }
        // Refused in the plan: no instance buffer made or grown, and the picking of the frame before.
        #expect(submitter.instanceBufferAllocations == allocations && submitter.ringLengths == lengths && submitter.picking == picking)
        submitter.waitUntilScheduled(first)
        let next = try submitter.submit(frame(atCeiling, hit: 3), to: try #require(surface.nextDrawable()), presentAfter: nil)
        #expect(next.value == first.value + 1 && submitter.picking.hits(at: ViewPoint(x: 8, y: 8)) == [PickID(3)])
        submitter.waitUntilScheduled(next)
    }

    // MARK: E-PICK-8

    @Test(.requiresGPU) func `E-PICK-8 the frame loop warms no id stage and picking needs no GPU`() async throws {
        let loop = try await FrameLoop(layer: CAMetalLayer(), device: LoopGPUTests.device(), source: FakeSource())
        let submitter = try #require(loop.submitter as? MetalFrameSubmitter)
        #expect(!submitter.backend.pipelineKeys.isEmpty)
        #expect(!submitter.backend.pipelineKeys.contains { $0.stage.isID })
        // A renderer that captures is the harness's, and only it holds the id stages: two, and their sprite range's.
        let capturing = try await HarnessGPU.makeCapturingRenderer()
        #expect(capturing.backend.pipelineKeys.filter { $0.stage.isID }.count == 4)
        loop.invalidate()
    }
}
