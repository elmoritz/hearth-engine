import Foundation
import HearthHarness
import Metal
import QuartzCore
import Testing

@testable import HearthEngine

/// E-LAYER-12 on the frame plan, with no device: through a `FramePlan.LayerCache` a frame whose layers, projection,
/// camera, target and controls are those the cache holds gathers no tile and orders none, and every plan through
/// it is the plan without it.
@Suite struct LayerCacheTests {
    typealias Cache = FramePlan.LayerCache

    static let target = LayerPlanTests.cullTarget
    static let bounds = GridBounds(i: 0...63, j: 0...63)

    static func plan(
        _ frame: FrameDescription, cache: Cache?, options: RenderOptions = RenderOptions(), target: RenderTarget = target,
        recording: Bool = true
    ) throws(EngineError) -> FramePlan {
        try FramePlan(frame: frame, target: target, options: options, table: LayerPlanTests.table, layerCache: cache, recording: recording)
    }

    static func outcome(
        _ frame: FrameDescription, cache: Cache?, options: RenderOptions = RenderOptions(), target: RenderTarget = target,
        recording: Bool = true
    ) -> Result<FramePlan, EngineError> {
        do throws(EngineError) {
            return .success(try plan(frame, cache: cache, options: options, target: target, recording: recording))
        } catch {
            return .failure(error)
        }
    }

    /// Whether two plans of `frame` are the same: draws, places, batches, picking and trace, and the draw list
    /// of a recorded plan.
    static func same(_ a: FramePlan, _ b: FramePlan, _ frame: FrameDescription) -> Bool {
        guard LayerPlanTests.same(a, b), a.picking == b.picking, a.trace == b.trace, a.sortCycles == b.sortCycles else { return false }
        guard a.trace != nil else { return true }
        return DrawList(plan: a, frame: frame) == DrawList(plan: b, frame: frame)
    }

    /// Whether two outcomes are the same plan or the same refusal.
    static func same(_ a: Result<FramePlan, EngineError>, _ b: Result<FramePlan, EngineError>, _ frame: FrameDescription) -> Bool {
        switch (a, b) {
        case (.success(let x), .success(let y)): same(x, y, frame)
        case (.failure(let x), .failure(let y)): x == y
        default: false
        }
    }

    /// Tile (`i`, `j`) of the terraced map, dressed with crossfades and overlays (E-ELEV-4).
    static func terracedTile(_ i: Int, _ j: Int, side: Int) -> Tile {
        let look = ElevationLayerGPUTests.dress(i, j)
        return Tile(
            at: LatticePoint(i: i, j: j), fill: .color(TilePlanTests.color((i + j * side) % 251)), crossfade: look.crossfade,
            overlay: look.overlay, level: ElevationGPUTests.terrace(i, j), cliff: .color(LayerPlanTests.cliffColor))
    }

    /// A layer over `bounds` holding the terraced map.
    static func ground() throws -> TileLayer {
        let layer = TileLayer(bounds: bounds)
        try layer.edit(setting: (0..<4096).map { terracedTile($0 % 64, $0 / 64, side: 64) })
        return layer
    }

    /// An overlay layer over `bounds`: every fifth tile a translucent colour, every fifteenth raised.
    static func overlay() throws -> TileLayer {
        let layer = TileLayer(bounds: bounds)
        try layer.edit(setting: stride(from: 0, to: 4096, by: 5).map {
            Tile(at: LatticePoint(i: $0 % 64, j: $0 / 64), fill: .color(RGBA8(0, 0, 128, 96)), level: $0 % 15 == 0 ? 1 : 0)
        })
        return layer
    }

    /// A camera at `scale` and `display` whose view's centre is the grid point (`i`, `j`).
    static func camera(
        _ projection: GridProjection, i: Double, j: Double, scale: Double, display: Double = 1, target: RenderTarget = target
    ) throws -> Camera {
        let width = Double(target.width) / display, height = Double(target.height) / display
        let centre = projection.worldPoint(of: GridPoint(i: i, j: j))
        return try Camera(
            scale: scale, translation: ViewPoint(x: width / 2 - centre.x * scale, y: height / 2 - centre.y * scale), pixelsPerPoint: display)
    }

    // MARK: E-LAYER-12

    @Test func `E-LAYER-12 a still-camera frame gathers and orders no tile`() throws {
        let layer = try Self.ground()
        let projection = try CorpusProjection.diamond48x28.grid()
        let frame = FrameDescription(
            projection: projection, tileLayers: [layer.snapshot()], camera: try Self.camera(projection, i: 32, j: 32, scale: 0.3))
        let cache = Cache()
        let reference = try Self.plan(frame, cache: nil)
        let visible = reference.trace?.layerTiles.count ?? 0
        #expect(visible > 500 && visible < 4096, "\(visible)")
        // Without a cache, and through a cold one, the walk gathers and orders every visible tile.
        #expect(reference.walkStats == FramePlan.WalkStats(gathered: visible, ordered: visible))
        let cold = try Self.plan(frame, cache: cache)
        #expect(cold.walkStats == reference.walkStats && Self.same(cold, reference, frame) && cache.hits == 0)
        #expect(cache.ground?.tiles.count == visible && cache.ground?.order != nil && cache.overlay == nil)
        // The same frame again: nothing gathered, nothing ordered, the same plan, recorded or not; and again.
        for recording in [true, false, true] {
            let still = try Self.plan(frame, cache: cache, recording: recording)
            let uncached = try Self.plan(frame, cache: nil, recording: recording)
            #expect(still.walkStats == FramePlan.WalkStats() && Self.same(still, uncached, frame), "recording \(recording)")
        }
        #expect(cache.hits == 3)
    }

    /// One seeded sequence of `steps` frames through `cache`, each planned with it and without it: edits of the
    /// ground and of an overlay layer, pans, zooms, a camera taken away and given back, another projection,
    /// another target, loose tiles, another layer list and a refused frame, or nothing changed.
    struct Sequence {
        var stills = 0
        var misses = 0
        var refusals = 0
        var mismatches: [Int] = []
    }

    static func sequence(seed: UInt64, cache: Cache, steps: Int = 1000) throws -> Sequence {
        var random = SplitMix64(seed: seed)
        let ground = try Self.ground(), overlay = try Self.overlay()
        let extra = try LayerPlanTests.snapshot((0..<40).map { Tile(at: LatticePoint(i: 70 + $0 % 8, j: $0 / 8), fill: .color(.green)) })
        let targets = [Self.target, RenderTarget(width: 256, height: 192)]
        var kind = CorpusProjection.diamond48x28, targetIndex = 0
        var centre = (i: 32.0, j: 32.0), scale = 0.4, display = 1.0
        var cameraOn = true, overlayOn = true, extraOn = false, refused = false
        var loose = [Tile]()
        var previous: (FrameDescription, RenderTarget)?
        var result = Sequence()
        for step in 0..<steps {
            // A refused frame is one frame: the next is drawn again.
            refused = false
            switch Int.random(in: 0..<12, using: &random) {
            case 0...3:
                break
            case 4:
                let x = Int.random(in: 0...60, using: &random), y = Int.random(in: 0...60, using: &random)
                let region = Bool.random(using: &random) ? GridBounds(i: x...(x + 3), j: y...(y + 3)) : nil
                try ground.edit(
                    clearing: region,
                    setting: (0..<Int.random(in: 1...8, using: &random)).map { _ in TileLayerTests.randomTile(&random, in: Self.bounds) })
            case 5:
                let at = LatticePoint(i: Int.random(in: 0...63, using: &random), j: Int.random(in: 0...63, using: &random))
                try overlay.edit(setting: [Tile(at: at, fill: .color(RGBA8(128, 0, 0, 128)), level: Int.random(in: 0...2, using: &random))])
            case 6:
                centre = (centre.i + Double.random(in: -3...3, using: &random), centre.j + Double.random(in: -3...3, using: &random))
            case 7:
                scale = Double.random(in: 0.25...1.5, using: &random)
                display = [1.0, 2, 3][Int.random(in: 0..<3, using: &random)]
            case 8:
                kind = CorpusProjection.allCases[Int.random(in: 0..<3, using: &random)]
            case 9:
                targetIndex = 1 - targetIndex
            case 10:
                loose = loose.isEmpty
                    ? (0..<Int.random(in: 1...3, using: &random)).map { _ in TileLayerTests.randomTile(&random, in: Self.bounds) } : []
            default:
                switch Int.random(in: 0..<4, using: &random) {
                case 0: cameraOn.toggle()
                case 1: overlayOn.toggle()
                case 2: extraOn.toggle()
                default: refused = true
                }
            }
            let projection = try kind.grid()
            let target = targets[targetIndex]
            let camera = cameraOn ? try Self.camera(projection, i: centre.i, j: centre.j, scale: scale, display: display, target: target) : nil
            let frame = FrameDescription(
                quads: refused ? [Quad(x: 0, y: 0, width: 8, height: 8, texture: "absent")] : [], projection: projection, tiles: loose,
                tileLayers: extraOn ? [ground.snapshot(), extra] : [ground.snapshot()], overlayLayers: overlayOn ? [overlay.snapshot()] : [],
                camera: camera)
            let recording = step % 2 == 0
            let cached = Self.outcome(frame, cache: cache, target: target, recording: recording)
            let uncached = Self.outcome(frame, cache: nil, target: target, recording: recording)
            if !Self.same(cached, uncached, frame) {
                result.mismatches.append(step)
            }
            let still = previous.map { $0.0 == frame && $0.1 == target } ?? false
            previous = (frame, target)
            guard case .success(let with) = cached, case .success(let without) = uncached else {
                result.refusals += 1
                continue
            }
            if still {
                result.stills += 1
                // Nothing is gathered again; with no loose tile nothing is ordered again either.
                #expect(with.walkStats.gathered == 0, "step \(step)")
                #expect(!loose.isEmpty || with.walkStats.ordered == 0, "step \(step)")
            } else {
                #expect(with.walkStats.gathered <= without.walkStats.gathered, "step \(step)")
                result.misses += with.walkStats.gathered == without.walkStats.gathered && without.walkStats.gathered > 0 ? 1 : 0
            }
        }
        return result
    }

    @Test func `E-LAYER-12 1000 seeded edits and camera moves plan as without the cache`() throws {
        let cache = Cache()
        let run = try Self.sequence(seed: 0x1A7E_1212, cache: cache)
        #expect(run.mismatches.isEmpty, "steps \(run.mismatches.prefix(10))")
        #expect(run.stills >= 200 && run.misses >= 200 && run.refusals > 0, "\(run)")
        #expect(cache.hits >= run.stills)
    }

    @Test func `E-LAYER-12 control a cache not keyed on the camera`() throws {
        let run = try Self.sequence(seed: 0x1A7E_1212, cache: Cache(keyedOnCamera: false))
        #expect(!run.mismatches.isEmpty)
        // One pan through it: the kept tiles of the frame before are drawn.
        let layer = try Self.ground()
        let projection = try CorpusProjection.diamond48x28.grid()
        let cache = Cache(keyedOnCamera: false)
        func frame(_ i: Double) throws -> FrameDescription {
            FrameDescription(projection: projection, tileLayers: [layer.snapshot()], camera: try Self.camera(projection, i: i, j: 32, scale: 0.6))
        }
        _ = try Self.plan(try frame(32), cache: cache)
        let panned = try frame(40)
        #expect(!Self.same(try Self.plan(panned, cache: cache), try Self.plan(panned, cache: nil), panned))
    }

    @Test func `E-LAYER-12 overlay layers are kept apart from the ground`() throws {
        let ground = try Self.ground(), overlay = try Self.overlay()
        let projection = try CorpusProjection.diamond2to1.grid()
        let camera = try Self.camera(projection, i: 30, j: 30, scale: 0.5)
        func frame() -> FrameDescription {
            FrameDescription(projection: projection, tileLayers: [ground.snapshot()], overlayLayers: [overlay.snapshot()], camera: camera)
        }
        let cache = Cache()
        let cold = try Self.plan(frame(), cache: cache)
        let (groundTiles, overlayTiles) = (cold.trace?.layerTiles.count ?? 0, cold.trace?.overlayTiles.count ?? 0)
        #expect(groundTiles > 100 && overlayTiles > 20 && cold.walkStats.gathered == groundTiles + overlayTiles)
        #expect(cold.walkStats.ordered == groundTiles + overlayTiles && cache.overlay?.order != nil)
        let still = try Self.plan(frame(), cache: cache)
        #expect(try still.walkStats == FramePlan.WalkStats() && Self.same(still, Self.plan(frame(), cache: nil), frame()))
        // An edit of the overlay layer gathers its tiles again and none of the ground's.
        // (31, 30) held no overlay tile: one more is visible.
        try overlay.edit(setting: [Tile(at: LatticePoint(i: 31, j: 30), fill: .color(RGBA8(0, 128, 0, 128)))])
        let edited = try Self.plan(frame(), cache: cache)
        #expect(edited.walkStats == FramePlan.WalkStats(gathered: overlayTiles + 1, ordered: overlayTiles + 1))
        #expect(Self.same(edited, try Self.plan(frame(), cache: nil), frame()))
        // And an edit of the ground none of the overlay's.
        try ground.edit(setting: [Self.terracedTile(30, 30, side: 7)])
        let regrounded = try Self.plan(frame(), cache: cache)
        #expect(regrounded.walkStats == FramePlan.WalkStats(gathered: groundTiles, ordered: groundTiles))
        #expect(Self.same(regrounded, try Self.plan(frame(), cache: nil), frame()))
    }

    @Test func `E-LAYER-12 a refused gather writes nothing`() throws {
        let layer = try Self.ground()
        let projection = try CorpusProjection.diamond48x28.grid()
        let good = FrameDescription(projection: projection, tileLayers: [layer.snapshot()], camera: try Self.camera(projection, i: 20, j: 20, scale: 0.5))
        let cache = Cache()
        _ = try Self.plan(good, cache: cache)
        let kept = cache.ground?.key
        // No projection, and a camera whose visible world is not finite: refused as without the cache.
        let first = try #require(layer.snapshot().storage.first)
        let unplaced = FrameDescription(tileLayers: [layer.snapshot()])
        let far = FrameDescription(projection: projection, tileLayers: [layer.snapshot()], camera: try Camera(scale: 1e-308))
        let cases: [(FrameDescription, EngineError)] = [
            (unplaced, .invalidLayerTile(layer: 0, at: first, .withoutProjection)), (far, .invalidGrid(.valueNotFinite("rect.maxX"))),
        ]
        for (frame, error) in cases {
            #expect(throws: error) { try Self.plan(frame, cache: cache) }
            #expect(throws: error) { try Self.plan(frame, cache: nil) }
            #expect(cache.ground?.key == kept)
        }
        // The entry is the good frame's still: it gathers nothing.
        let again = try Self.plan(good, cache: cache)
        #expect(try again.walkStats == FramePlan.WalkStats() && Self.same(again, Self.plan(good, cache: nil), good))
    }

    @Test func `E-LAYER-12 a frame refused after its gather leaves a usable entry`() throws {
        let layer = try Self.ground()
        let projection = try CorpusProjection.orthogonal.grid()
        let camera = try Self.camera(projection, i: 32, j: 32, scale: 0.3)
        let absent = Quad(x: 0, y: 0, width: 8, height: 8, texture: "absent")
        let refused = FrameDescription(quads: [absent], projection: projection, tileLayers: [layer.snapshot()], camera: camera)
        let cache = Cache()
        #expect(throws: EngineError.missingTexture("absent")) { try Self.plan(refused, cache: cache) }
        #expect(throws: EngineError.missingTexture("absent")) { try Self.plan(refused, cache: nil) }
        // Its gather and order are kept, and are the plan's of the same frame without the quad.
        let drawn = FrameDescription(projection: projection, tileLayers: [layer.snapshot()], camera: camera)
        let after = try Self.plan(drawn, cache: cache)
        #expect(cache.hits == 1 && after.walkStats == FramePlan.WalkStats())
        #expect(Self.same(after, try Self.plan(drawn, cache: nil), drawn))
    }

    @Test func `E-LAYER-12 each part of the key misses alone`() throws {
        let layer = try Self.ground()
        let other = try LayerPlanTests.snapshot([Tile(at: LatticePoint(i: 31, j: 31), fill: .color(.red))])
        let projection = try CorpusProjection.diamond48x28.grid()
        let camera = try Self.camera(projection, i: 32, j: 32, scale: 0.5)
        let base = FrameDescription(projection: projection, tileLayers: [layer.snapshot(), other], camera: camera)
        let moved = try Camera(
            scale: camera.scale, translation: ViewPoint(x: camera.translation.x.nextUp, y: camera.translation.y),
            pixelsPerPoint: camera.pixelsPerPoint)
        var culling = RenderOptions()
        culling.controls.layerCulling = false
        var across = RenderOptions()
        across.controls.groundOrderAcrossGroups = false
        let edited = TileLayer(bounds: Self.bounds)
        try edited.edit(setting: [Tile(at: LatticePoint(i: 31, j: 31), fill: .color(.red))])
        func with(_ change: (inout FrameDescription) throws -> Void) rethrows -> FrameDescription {
            var frame = base
            try change(&frame)
            return frame
        }
        let changes: [(String, FrameDescription, RenderOptions, RenderTarget)] = [
            ("a layer's other snapshot", with { $0.tileLayers = [layer.snapshot(), edited.snapshot()] }, RenderOptions(), Self.target),
            ("the layers in another order", with { $0.tileLayers = [other, layer.snapshot()] }, RenderOptions(), Self.target),
            ("another projection", try with { $0.projection = try CorpusProjection.diamond2to1.grid() }, RenderOptions(), Self.target),
            ("a camera one ulp along", with { $0.camera = moved }, RenderOptions(), Self.target),
            ("no camera", with { $0.camera = nil }, RenderOptions(), Self.target),
            ("a wider target", base, RenderOptions(), RenderTarget(width: 321, height: 240)),
            ("a taller target", base, RenderOptions(), RenderTarget(width: 320, height: 241)),
            ("culling off", base, culling, Self.target),
            ("each group in its own order", base, across, Self.target),
        ]
        for (name, frame, options, target) in changes {
            let cache = Cache()
            _ = try Self.plan(base, cache: cache)
            let missed = try Self.plan(frame, cache: cache, options: options, target: target)
            let uncached = try Self.plan(frame, cache: nil, options: options, target: target)
            #expect(cache.hits == 0 && missed.walkStats == uncached.walkStats && missed.walkStats.gathered > 0, "\(name)")
            #expect(Self.same(missed, uncached, frame), "\(name)")
            // The changed frame is the entry now.
            #expect(try Self.plan(frame, cache: cache, options: options, target: target).walkStats == FramePlan.WalkStats(), "\(name)")
        }
    }

    @Test func `E-LAYER-12 an edit that changes nothing keeps the entry`() throws {
        let layer = try Self.ground()
        let projection = try CorpusProjection.orthogonal.grid()
        let frame = { FrameDescription(projection: projection, tileLayers: [layer.snapshot()], camera: try Self.camera(projection, i: 10, j: 10, scale: 0.5)) }
        let cache = Cache()
        _ = try Self.plan(try frame(), cache: cache)
        // A region outside the bounds and no tile: the same version.
        let before = layer.snapshot()
        #expect(try layer.edit(clearing: GridBounds(i: 100...110, j: 100...110)) == before)
        #expect(try Self.plan(try frame(), cache: cache).walkStats == FramePlan.WalkStats() && cache.hits == 1)
    }

    @Test func `E-LAYER-12 loose tiles take a fresh order from the kept tiles`() throws {
        let layer = try Self.ground()
        let projection = try CorpusProjection.diamond48x28.grid()
        let camera = try Self.camera(projection, i: 32, j: 32, scale: 0.5)
        let loose = [Tile(at: LatticePoint(i: 33, j: 33), fill: .color(.red), level: 2, cliff: .color(.blue)), Tile(at: LatticePoint(i: 2, j: 2), fill: .color(.green))]
        let mixed = FrameDescription(projection: projection, tiles: loose, tileLayers: [layer.snapshot()], camera: camera)
        let alone = FrameDescription(projection: projection, tileLayers: [layer.snapshot()], camera: camera)
        let cache = Cache()
        let cold = try Self.plan(mixed, cache: cache)
        let visible = cold.trace?.layerTiles.count ?? 0
        #expect(visible > 100 && cold.walkStats == FramePlan.WalkStats(gathered: visible, ordered: visible + 2))
        // With loose tiles the order is no part of the entry: none kept.
        #expect(cache.ground?.order == nil)
        let still = try Self.plan(mixed, cache: cache)
        #expect(try still.walkStats == FramePlan.WalkStats(gathered: 0, ordered: visible + 2) && Self.same(still, Self.plan(mixed, cache: nil), mixed))
        // Without them the layer's order is found once and then kept.
        let first = try Self.plan(alone, cache: cache)
        #expect(first.walkStats == FramePlan.WalkStats(gathered: 0, ordered: visible) && cache.ground?.order != nil)
        let second = try Self.plan(alone, cache: cache)
        #expect(try second.walkStats == FramePlan.WalkStats() && Self.same(second, Self.plan(alone, cache: nil), alone))
        // And loose tiles again do not take the kept order.
        let back = try Self.plan(mixed, cache: cache)
        #expect(try back.walkStats.ordered == visible + 2 && Self.same(back, Self.plan(mixed, cache: nil), mixed))
    }

    @Test func `E-LAYER-12 a flat layer keeps that it has no order`() throws {
        let layer = TileLayer(bounds: Self.bounds)
        try layer.edit(setting: (0..<4096).map { Tile(at: LatticePoint(i: $0 % 64, j: $0 / 64), fill: .color(TilePlanTests.color($0 % 251))) })
        let projection = try CorpusProjection.orthogonal.grid()
        let frame = FrameDescription(projection: projection, tileLayers: [layer.snapshot()], camera: try Self.camera(projection, i: 20, j: 20, scale: 0.5))
        let cache = Cache()
        _ = try Self.plan(frame, cache: cache)
        // Walked and found to need no order: kept as such, so the next frame does not ask again.
        let order = try #require(cache.ground?.order)
        #expect(order == nil)
        let still = try Self.plan(frame, cache: cache)
        #expect(try still.walkStats == FramePlan.WalkStats() && Self.same(still, Self.plan(frame, cache: nil), frame))
    }

    @Test func `E-LAYER-12 a frame without layer tiles drops the entry`() throws {
        let layer = try Self.ground(), overlay = try Self.overlay()
        let projection = try CorpusProjection.diamond48x28.grid()
        let camera = try Self.camera(projection, i: 32, j: 32, scale: 0.5)
        let full = FrameDescription(projection: projection, tileLayers: [layer.snapshot()], overlayLayers: [overlay.snapshot()], camera: camera)
        let empty = TileLayer(bounds: Self.bounds).snapshot()
        #expect(empty.tileCount == 0)
        for bare in [
            FrameDescription(projection: projection, camera: camera),
            FrameDescription(projection: projection, tileLayers: [empty], overlayLayers: [empty], camera: camera),
        ] {
            let cache = Cache()
            _ = try Self.plan(full, cache: cache)
            #expect(cache.ground != nil && cache.overlay != nil)
            let plan = try Self.plan(bare, cache: cache)
            #expect(cache.ground == nil && cache.overlay == nil && plan.draws.isEmpty && plan.walkStats == FramePlan.WalkStats())
            // The next layered frame gathers its tiles again.
            let again = try Self.plan(full, cache: cache)
            #expect(try again.walkStats.gathered > 0 && Self.same(again, Self.plan(full, cache: nil), full))
        }
    }

    @Test func `E-LAYER-12 a camera showing nothing keeps an empty entry`() throws {
        let layer = try Self.ground(), overlay = try Self.overlay()
        let projection = try CorpusProjection.diamond48x28.grid()
        let away = try Camera(translation: ViewPoint(x: 50_000, y: 50_000))
        let frame = FrameDescription(projection: projection, tileLayers: [layer.snapshot()], overlayLayers: [overlay.snapshot()], camera: away)
        let cache = Cache()
        let cold = try Self.plan(frame, cache: cache)
        #expect(cold.draws.isEmpty && cold.walkStats == FramePlan.WalkStats() && cache.ground?.tiles == [] && cache.overlay?.tiles == [])
        let still = try Self.plan(frame, cache: cache)
        #expect(try still.draws.isEmpty && cache.hits == 2 && Self.same(still, Self.plan(frame, cache: nil), frame))
    }

    @Test func `E-LAYER-12 a layer's tiles are not checked again in the plan`() throws {
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 128, y: 40))
        let tile = Tile(at: LatticePoint(i: 0, j: 0), fill: .color(.red))
        let layer = try LayerPlanTests.snapshot([tile, Tile(at: LatticePoint(i: 1, j: 0), fill: .color(.blue), level: 3, cliff: .color(.green))])
        var bad = tile
        bad.desaturate = .infinity
        // A faulty loose tile after the layer's is named by its index, through a cache or not.
        let frame = FrameDescription(projection: projection, tiles: [tile, bad], tileLayers: [layer])
        for cache in [nil, Cache()] {
            #expect(throws: EngineError.invalidTile(index: 1, .valueNotFinite("desaturate"))) { try Self.plan(frame, cache: cache) }
            // The first loose tile, the place right after the layer's: checked too.
            let first = FrameDescription(projection: projection, tiles: [bad, tile], tileLayers: [layer])
            #expect(throws: EngineError.invalidTile(index: 0, .valueNotFinite("desaturate"))) { try Self.plan(first, cache: cache) }
        }
        // A layer cannot hold such a tile: the edit refuses it.
        #expect(throws: EngineError.invalidLayerEdit(.tile(index: 0, .valueNotFinite("desaturate")))) {
            try TileLayer(bounds: Self.bounds).edit(setting: [bad])
        }
        // The layer's tiles still draw as the same tiles loose, which are checked.
        let layered = try Self.plan(FrameDescription(projection: projection, tileLayers: [layer]), cache: nil)
        let asLoose = try Self.plan(FrameDescription(projection: projection, tiles: [tile, Tile(at: LatticePoint(i: 1, j: 0), fill: .color(.blue), level: 3, cliff: .color(.green))]), cache: nil)
        #expect(layered.draws == asLoose.draws && layered.draws.count > 2)
    }

    @Test func `Perf E-LAYER-12 a still camera over the terraced 256x256 layer`() throws {
        let snapshot = try LayerPlanTests.terraced()
        let projection = try CorpusProjection.diamond48x28.grid()
        let minimum = try projection.minimumScale(visibleTileBudget: 4000, viewWidth: 320, viewHeight: 240, padding: GridPadding(maxHeight: 3))
        let centre = projection.worldPoint(of: GridPoint(i: 128, j: 128))
        let camera = try Camera(scale: minimum, translation: ViewPoint(x: 160 - centre.x * minimum, y: 120 - centre.y * minimum))
        let frame = FrameDescription(projection: projection, tileLayers: [snapshot], camera: camera)
        let cache = Cache()
        let cold = try Self.plan(frame, cache: cache, recording: false)
        let still = try Self.plan(frame, cache: cache, recording: false)
        #expect(cold.walkStats.gathered > 2000 && still.walkStats == FramePlan.WalkStats())
        #expect(Self.same(still, try Self.plan(frame, cache: nil, recording: false), frame))
        print("PERF layer.tiles_gathered_still_camera_256_terraced \(still.walkStats.gathered) tiles count")
        // The time of one still frame's plan through the warm cache: the least of twenty, after one not timed (E-GATE-6).
        let time = try TimeProbe.milliseconds(passes: 20, warmUp: 1) { _ = try Self.plan(frame, cache: cache, recording: false) }
        print("PERF layer.plan_time_256_terraced_min_zoom_still_camera \(time) ms time")
    }
}

/// E-LAYER-12 on the on-screen submitter: it holds one cache and hands it to every plan it builds.
@MainActor
@Suite struct LayerCacheSubmitterTests {
    @Test(.requiresGPU) func `E-LAYER-12 the submitter's frames share one cache`() async throws {
        let device = try LoopGPUTests.device()
        let (layer, surface) = try LoopGPUTests.surface()
        layer.drawableSize = CGSize(width: 64, height: 64)
        let warmup = try await MetalBackend.warm(device: device, restrictions: .none)
        let submitter = try MetalFrameSubmitter(backend: MetalBackend(device: device, warmup: warmup), options: RenderOptions())
        let ground = try LayerCacheTests.ground()
        let projection = try CorpusProjection.diamond48x28.grid()
        let camera = try LayerCacheTests.camera(projection, i: 32, j: 32, scale: 0.5, target: RenderTarget(width: 64, height: 64))
        let frame = FrameDescription(projection: projection, tileLayers: [ground.snapshot()], camera: camera)
        #expect(submitter.layerCache.ground == nil)
        _ = try submitter.submit(frame, to: try #require(surface.nextDrawable()), presentAfter: nil)
        // The frame's visible tiles are the cache's, as the plan without one walks them.
        let reference = try FramePlan(
            frame: frame, target: RenderTarget(width: 64, height: 64, format: MetalFrameSubmitter.drawableFormat), options: RenderOptions(),
            table: LayerPlanTests.table, recording: true)
        let visible = reference.trace?.layerTiles.map(\.tile) ?? []
        #expect(!visible.isEmpty && submitter.layerCache.ground?.tiles == visible && submitter.layerCache.hits == 0)
        // The frame after it is gathered from the cache.
        _ = try submitter.submit(frame, to: try #require(surface.nextDrawable()), presentAfter: nil)
        #expect(submitter.layerCache.hits == 1)
    }
}
