import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-LAYER-7's ceiling on the frame plan, with no device (HE-163): a frame whose layers show more tiles than
/// `RenderOptions.visibleTileLimit` (or its overlay layers more than `visibleOverlayTileLimit`) is refused with a
/// typed error before the plan reserves anything for them, so a camera far below the minimum zoom over a full
/// 4096x4096 layer costs no memory, and its count reads no more than the ceiling's tiles plus the empty cells it
/// visits before the stop.
@Suite struct LayerCeilingTests {
    static let target = LayerPlanTests.target
    /// Cells of 4 points with no camera: the 256x192 target shows lattice points 0...63 by 0...47 whole.
    static func square() throws -> GridProjection { try GridProjection.orthogonal(cell: 4) }

    /// A layer holding every lattice point of `i` by `j`.
    static func block(_ i: ClosedRange<Int>, _ j: ClosedRange<Int>) throws -> TileLayer.Snapshot {
        try LayerPlanTests.snapshot(j.flatMap { row in i.map { Tile(at: LatticePoint(i: $0, j: row), fill: .color(TilePlanTests.color($0 + row))) } })
    }

    /// A full 4096x4096 layer of one look: what an edit setting every lattice point gives, built from one chunk that
    /// every address shares, since the tiles of the edit alone would be gigabytes. `full(side:)` is held to the edit
    /// it stands for in `E-LAYER-7 the shared-chunk layer is the layer an edit of every tile gives`.
    static func full(side: Int = LevelMap.maximumSide) throws -> TileLayer.Snapshot {
        let cells = TileLayer.chunkSide
        let tiles = (0..<TileLayer.cellsPerChunk).map { Tile(at: LatticePoint(i: $0 % cells, j: $0 / cells), fill: .color(.green)) }
        let chunk = try #require(TileLayer.rebuild(nil, at: ChunkAddress(i: 0, j: 0), clearing: nil, setting: tiles))
        let chunksPerSide = side / cells
        var chunks = [ChunkAddress: TileLayer.Chunk](minimumCapacity: chunksPerSide * chunksPerSide)
        for n in 0..<(chunksPerSide * chunksPerSide) {
            chunks[ChunkAddress(i: n % chunksPerSide, j: n / chunksPerSide)] = chunk
        }
        let bounds = GridBounds(i: 0...(side - 1), j: 0...(side - 1))
        return TileLayer.Snapshot(storage: TileLayer.Storage(version: 1, bounds: bounds, chunks: chunks))
    }

    /// The iPad (9th gen) view of E-LAYER-7 in points, at 2x, and its target.
    static let view = (width: 810.0, height: 1080.0)
    static let iPadTarget = RenderTarget(width: 1620, height: 2160)

    /// A camera at `fraction` of the minimum zoom of a 4,000-tile budget for `view`, centred over grid (`i`, `j`).
    static func camera(
        _ projection: GridProjection, fraction: Double, over centre: GridPoint, view: (width: Double, height: Double), pixelsPerPoint: Double,
        padding: GridPadding = .none
    ) throws -> Camera {
        let minimum = try projection.minimumScale(visibleTileBudget: 4000, viewWidth: view.width, viewHeight: view.height, padding: padding)
        let scale = minimum * fraction
        let world = projection.worldPoint(of: centre)
        return try Camera(
            scale: scale, translation: ViewPoint(x: view.width / 2 - world.x * scale, y: view.height / 2 - world.y * scale),
            pixelsPerPoint: pixelsPerPoint)
    }

    static func failure(_ frame: FrameDescription, options: RenderOptions, target: RenderTarget = target) -> EngineError? {
        do throws(EngineError) {
            _ = try FramePlan(frame: frame, target: target, options: options, table: LayerPlanTests.table)
            return nil
        } catch {
            return error
        }
    }

    static func options(ground: Int = RenderOptions.defaultVisibleTileLimit, overlay: Int = RenderOptions.defaultVisibleOverlayTileLimit) -> RenderOptions {
        RenderOptions(visibleTileLimit: ground, visibleOverlayTileLimit: overlay)
    }

    /// The objects the calling thread allocates planning `frame`, refused or not.
    static func allocations(_ frame: FrameDescription, options: RenderOptions, target: RenderTarget) throws -> Int {
        let measured = AllocationCounter.count { _ = try? FramePlan(frame: frame, target: target, options: options, table: LayerPlanTests.table) }
        return try #require(measured, "this runtime has no allocation hook")
    }

    /// `frame` without its projection: refused at the top of the layers' gather (`invalidLayerTile(.withoutProjection)`),
    /// before any count or reserve. What a refused plan allocates is measured against it: everything the plan does
    /// before it gathers a layer, and nothing of the gather.
    static func unprojected(_ frame: FrameDescription) -> FrameDescription {
        var frame = frame
        frame.projection = nil
        return frame
    }

    /// The objects `frame` allocates refused under `options`, less those of the same frame refused at the top of the
    /// gather; checks that the baseline is that refusal. Measured once before, so a first call's caches are not in it.
    static func allocationsPastBaseline(_ frame: FrameDescription, options: RenderOptions, target: RenderTarget) throws -> (refused: Int, baseline: Int) {
        let unprojected = Self.unprojected(frame)
        let first = try #require(frame.tileLayers.firstIndex(where: { $0.tileCount > 0 }))
        let at = try #require(frame.tileLayers[first].storage.first)
        #expect(Self.failure(unprojected, options: options, target: target) == .invalidLayerTile(layer: first, at: at, .withoutProjection))
        _ = try Self.allocations(frame, options: options, target: target)
        _ = try Self.allocations(unprojected, options: options, target: target)
        let refused = try Self.allocations(frame, options: options, target: target)
        let baseline = try Self.allocations(unprojected, options: options, target: target)
        return (refused, baseline)
    }

    /// The full layer under the iPad camera at a tenth of the minimum zoom.
    static func tenthFrame() throws -> (FrameDescription, GridProjection, Camera) {
        let projection = try CorpusProjection.diamond48x28.grid()
        let camera = try Self.camera(projection, fraction: 0.1, over: GridPoint(i: 2048, j: 2048), view: Self.view, pixelsPerPoint: 2)
        return (FrameDescription(projection: projection, tileLayers: [try Self.full()], camera: camera), projection, camera)
    }

    // MARK: the default

    @Test func `E-LAYER-7 the default ceilings are four times the budgets`() throws {
        let options = RenderOptions()
        #expect(options.visibleTileLimit == 16_000 && options.visibleOverlayTileLimit == 32_000)
        #expect(RenderOptions.defaultVisibleTileLimit == 4 * 4000 && RenderOptions.defaultVisibleOverlayTileLimit == 4 * 8000)
        // E-LAYER-4's terraced map at the minimum zoom of the 4,000-tile budget, with two full overlay layers: planned.
        let snapshot = try LayerPlanTests.terraced()
        let projection = try CorpusProjection.diamond48x28.grid()
        let camera = try Self.camera(
            projection, fraction: 1, over: GridPoint(i: 128, j: 128), view: (320, 240), pixelsPerPoint: 1, padding: GridPadding(maxHeight: 3))
        let frame = FrameDescription(projection: projection, tileLayers: [snapshot], overlayLayers: [snapshot, snapshot], camera: camera)
        let plan = try FramePlan(frame: frame, target: LayerPlanTests.cullTarget, options: options, table: LayerPlanTests.table, recording: true)
        let shown = plan.trace?.layerTiles.count ?? 0
        #expect(shown > 2000 && shown <= 4000 && plan.trace?.overlayTiles.count == 2 * shown)
    }

    // MARK: the refusal before any allocation

    @Test func `E-LAYER-7 the shared-chunk layer is the layer an edit of every tile gives`() throws {
        let shared = try Self.full(side: 64)
        let edited = try TileLayer(bounds: GridBounds(i: 0...63, j: 0...63)).edit(
            setting: (0..<4096).map { Tile(at: LatticePoint(i: $0 % 64, j: $0 / 64), fill: .color(.green)) })
        #expect(shared.content() == edited.content() && shared.tileCount == 4096 && shared.bounds == edited.bounds)
        #expect(shared.chunks == edited.chunks && shared.maxLevel == 0)
        let big = try Self.full()
        #expect(big.tileCount == 4096 * 4096 && big.bounds == GridBounds(i: 0...4095, j: 0...4095))
        #expect(big.tile(at: LatticePoint(i: 4095, j: 4095)) == Tile(at: LatticePoint(i: 4095, j: 4095), fill: .color(.green)))
    }

    @Test func `E-LAYER-7 a camera at a tenth of the minimum zoom over a full 4096x4096 layer is refused before it allocates`() throws {
        let (frame, projection, camera) = try Self.tenthFrame()
        // The view shows a hundred times the budget's tiles or so: far past the ceiling.
        let rect = camera.visibleWorld(width: Self.view.width, height: Self.view.height)
        let shown = try projection.visibleTiles(in: rect, padding: .none, within: GridBounds(i: 0...4095, j: 0...4095)).count
        #expect(shown > 10 * RenderOptions.defaultVisibleTileLimit, "\(shown)")
        #expect(Self.failure(frame, options: RenderOptions(), target: Self.iPadTarget) == .tooManyVisibleTiles(count: 16_001, limit: 16_000))
        // The refused plan allocates what the same frame refused at the top of the gather does, before any count or
        // reserve: the gather allocates nothing, for the tiles, the draws or their places.
        let (refused, baseline) = try Self.allocationsPastBaseline(frame, options: RenderOptions(), target: Self.iPadTarget)
        #expect(refused == baseline, "\(refused) objects refused past the ceiling, \(baseline) refused before the gather")
        // At a ceiling of 0, refused at the first visible tile: the same.
        let atFirst = try Self.allocationsPastBaseline(frame, options: Self.options(ground: 0), target: Self.iPadTarget)
        #expect(Self.failure(frame, options: Self.options(ground: 0), target: Self.iPadTarget) == .tooManyVisibleTiles(count: 1, limit: 0))
        #expect(atFirst.refused == atFirst.baseline, "\(atFirst.refused) objects refused at the first tile, \(atFirst.baseline) before the gather")
    }

    @Test func `E-LAYER-7 control with the ceiling off the counter sees the allocation`() throws {
        // E-LAYER-4's terraced 256x256 map at a tenth of the minimum zoom: every tile shows, four times the ceiling.
        let snapshot = try LayerPlanTests.terraced()
        let projection = try CorpusProjection.diamond48x28.grid()
        let camera = try Self.camera(
            projection, fraction: 0.1, over: GridPoint(i: 128, j: 128), view: (320, 240), pixelsPerPoint: 1, padding: GridPadding(maxHeight: 3))
        let frame = FrameDescription(projection: projection, tileLayers: [snapshot], camera: camera)
        let target = LayerPlanTests.cullTarget
        #expect(Self.failure(frame, options: RenderOptions(), target: target) == .tooManyVisibleTiles(count: 16_001, limit: 16_000))
        let (refused, baseline) = try Self.allocationsPastBaseline(frame, options: RenderOptions(), target: target)
        // The ceiling off: the same frame plans every tile, and the counter sees what it reserved for them.
        let off = Self.options(ground: .max)
        let plan = try FramePlan(frame: frame, target: target, options: off, table: LayerPlanTests.table, recording: true)
        #expect(plan.trace?.layerTiles.count == 65_536)
        let planned = try Self.allocations(frame, options: off, target: target)
        #expect(refused == baseline && planned > baseline, "\(planned) planned, \(refused) refused, \(baseline) before the gather")
    }

    @Test func `Perf E-LAYER-7 a refused frame over a full 4096x4096 layer`() throws {
        let (frame, _, _) = try Self.tenthFrame()
        // The refusal past the ceiling less the same frame refused at the top of the gather (no projection).
        let (refused, baseline) = try Self.allocationsPastBaseline(frame, options: RenderOptions(), target: Self.iPadTarget)
        print("PERF plan.allocations_refused_past_ceiling \(refused - baseline) allocations count")
        #expect(refused == baseline)
        // The time of one refusal: the least of twenty, after one that is not timed (E-GATE-6). The count stops at
        // the first tile past the ceiling, so it reads the ceiling's tiles and the empty cells of present chunks
        // visited before them, not the layer's (this layer has no empty cell).
        let time = try TimeProbe.milliseconds(passes: 20, warmUp: 1) {
            _ = Self.failure(frame, options: RenderOptions(), target: Self.iPadTarget)
        }
        print("PERF layer.plan_time_refused_4096_tenth_min_zoom \(time) ms time")
    }

    @Test func `E-LAYER-7 the count and the row walk allocate nothing`() throws {
        let (frame, projection, camera) = try Self.tenthFrame()
        let snapshot = frame.tileLayers[0]
        let rect = camera.visibleWorld(width: Self.view.width, height: Self.view.height)
        let span = try #require(snapshot.storage.span)
        let padded = GridPadding(maxHeight: 3, left: 1, right: 1, top: 1, bottom: 1)
        // Measured after one unmeasured call each, so a first call's caches are not in it.
        func allocations(_ body: () -> Void) throws -> Int {
            body()
            let measured = AllocationCounter.count(body)
            return try #require(measured, "this runtime has no allocation hook")
        }
        var rows = 0
        #expect(try allocations { try? projection.eachVisibleRow(in: rect, padding: padded, within: span) { _, _ in rows += 1; return true } } == 0)
        #expect(rows > 2 * 100, "\(rows) rows")
        // Past the ceiling, at a ceiling of 0, and without a rectangle (every row of the layer's span).
        let options = RenderOptions()
        #expect(try allocations { _ = try? FramePlan.count(snapshot, on: projection, in: rect, options, from: 0, past: 16_000) } == 0)
        #expect(try allocations { _ = try? FramePlan.count(snapshot, on: projection, in: rect, options, from: 0, past: 0) } == 0)
        #expect(try allocations { _ = try? FramePlan.count(snapshot, on: projection, in: nil, options, from: 0, past: 0) } == 0)
        // The row walk computes no row past the one its body stops on.
        var calls = 0
        try projection.eachVisibleRow(in: rect, padding: padded, within: span) { _, _ in calls += 1; return calls < 3 }
        #expect(calls == 3)
    }

    // MARK: the edges

    @Test func `E-LAYER-7 exactly the ceiling is drawn and one over is refused`() throws {
        let projection = try Self.square()
        let a = try Self.block(0...7, 0...7), b = try Self.block(10...13, 0...3)
        let one = FrameDescription(projection: projection, tileLayers: [a])
        let at = try FramePlan(frame: one, target: Self.target, options: Self.options(ground: 64), table: LayerPlanTests.table, recording: true)
        #expect(at.trace?.layerTiles.count == 64 && at.draws.count == 64)
        #expect(Self.failure(one, options: Self.options(ground: 63)) == .tooManyVisibleTiles(count: 64, limit: 63))
        // Two layers count together.
        let two = FrameDescription(projection: projection, tileLayers: [a, b])
        let both = try FramePlan(frame: two, target: Self.target, options: Self.options(ground: 80), table: LayerPlanTests.table, recording: true)
        #expect(both.trace?.layerTiles.count == 80)
        #expect(Self.failure(two, options: Self.options(ground: 79)) == .tooManyVisibleTiles(count: 80, limit: 79))
        #expect(Self.failure(FrameDescription(projection: projection, tileLayers: [b, a]), options: Self.options(ground: 79))
            == .tooManyVisibleTiles(count: 80, limit: 79))
        // The first layer past the ceiling: the second is not counted on.
        #expect(Self.failure(two, options: Self.options(ground: 10)) == .tooManyVisibleTiles(count: 11, limit: 10))
        // A layer past it over several rows stops on the first tile past it.
        #expect(Self.failure(one, options: Self.options(ground: 20)) == .tooManyVisibleTiles(count: 21, limit: 20))
    }

    @Test func `E-LAYER-7 a negative ceiling reads 0`() throws {
        let projection = try Self.square()
        let a = try Self.block(0...7, 0...7)
        #expect(Self.failure(FrameDescription(projection: projection, tileLayers: [a]), options: Self.options(ground: -5))
            == .tooManyVisibleTiles(count: 1, limit: 0))
        #expect(Self.failure(FrameDescription(projection: projection, overlayLayers: [a]), options: Self.options(overlay: .min))
            == .tooManyVisibleOverlayTiles(count: 1, limit: 0))
        // Nothing visible is within a ceiling of 0, and so is a frame without a layer.
        let away = try Camera(translation: ViewPoint(x: 5000, y: 5000))
        let culled = try FramePlan(
            frame: FrameDescription(projection: projection, tileLayers: [a], overlayLayers: [a], camera: away), target: Self.target,
            options: Self.options(ground: -1, overlay: 0), table: LayerPlanTests.table)
        #expect(culled.draws.isEmpty)
        let none = try FramePlan(
            frame: FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, color: .red)]), target: Self.target,
            options: Self.options(ground: 0, overlay: 0), table: LayerPlanTests.table)
        #expect(none.draws.count == 1)
    }

    @Test func `E-LAYER-7 loose tiles are not counted`() throws {
        let loose = (0..<64).map { Tile(at: LatticePoint(i: $0 % 8, j: $0 / 8), fill: .color(TilePlanTests.color($0))) }
        let plan = try FramePlan(
            frame: FrameDescription(projection: try Self.square(), tiles: loose), target: Self.target, options: Self.options(ground: 0),
            table: LayerPlanTests.table)
        #expect(plan.draws.count == 64)
    }

    @Test func `E-LAYER-7 overlay layers have their own ceiling and error`() throws {
        let projection = try Self.square()
        let a = try Self.block(0...7, 0...7), b = try Self.block(10...13, 0...3)
        let frame = FrameDescription(projection: projection, tileLayers: [b], overlayLayers: [a, b])
        // 16 ground tiles and 80 overlay tiles: each walk against its own ceiling.
        let at = try FramePlan(frame: frame, target: Self.target, options: Self.options(ground: 16, overlay: 80), table: LayerPlanTests.table, recording: true)
        #expect(at.trace?.layerTiles.count == 16 && at.trace?.overlayTiles.count == 80)
        #expect(Self.failure(frame, options: Self.options(ground: 16, overlay: 79)) == .tooManyVisibleOverlayTiles(count: 80, limit: 79))
        // The overlay tiles are not the ground's: a ground ceiling below them refuses nothing.
        #expect(Self.failure(frame, options: Self.options(ground: 16, overlay: 80)) == nil)
        // Both past: the ground's walk comes first.
        #expect(Self.failure(frame, options: Self.options(ground: 15, overlay: 10)) == .tooManyVisibleTiles(count: 16, limit: 15))
        #expect(Self.failure(frame, options: Self.options(ground: 16, overlay: 10)) == .tooManyVisibleOverlayTiles(count: 11, limit: 10))
    }

    @Test func `E-LAYER-7 a kept walk is refused under a lowered ceiling`() throws {
        let projection = try Self.square()
        let a = try Self.block(0...7, 0...7)
        let frame = FrameDescription(projection: projection, tileLayers: [a], overlayLayers: [a])
        let cache = FramePlan.LayerCache()
        func plan(_ options: RenderOptions) throws(EngineError) -> FramePlan {
            try FramePlan(frame: frame, target: Self.target, options: options, table: LayerPlanTests.table, layerCache: cache)
        }
        let first = try plan(Self.options(ground: 64, overlay: 64))
        #expect(cache.hits == 0)
        #expect(throws: EngineError.tooManyVisibleTiles(count: 64, limit: 63)) { try plan(Self.options(ground: 63, overlay: 64)) }
        #expect(throws: EngineError.tooManyVisibleOverlayTiles(count: 64, limit: 63)) { try plan(Self.options(ground: 64, overlay: 63)) }
        // The ceiling it passed: the kept walks, and the plan without the cache.
        let again = try plan(Self.options(ground: 64, overlay: 64))
        let uncached = try FramePlan(frame: frame, target: Self.target, options: Self.options(ground: 64, overlay: 64), table: LayerPlanTests.table)
        #expect(cache.hits == 3 && LayerPlanTests.same(again, first) && LayerPlanTests.same(again, uncached))
    }

    @Test func `E-LAYER-7 the errors say the count and the ceiling`() {
        #expect(EngineError.tooManyVisibleTiles(count: 16_001, limit: 16_000).description
            == "the ground layers show at least 16001 tiles; the visible-tile limit is 16000")
        #expect(EngineError.tooManyVisibleOverlayTiles(count: 3, limit: 2).description
            == "the overlay layers show at least 3 tiles; the visible overlay-tile limit is 2")
    }

    // MARK: the count

    @Test func `E-LAYER-7 the count stops at the first tile past the ceiling`() throws {
        let snapshot = try LayerPlanTests.terraced()
        var random = SplitMix64(seed: 0x1A7E_0707)
        var stopped = 0, exact = 0
        let options = RenderOptions()
        for index in 0..<1000 {
            let projection = try CorpusProjection.allCases[index % 3].grid()
            let camera = try LayerPlanTests.randomCamera(projection, &random)
            let rect = LayerPlanTests.rect(camera, LayerPlanTests.cullTarget)
            var walked = 0
            try FramePlan.walk(snapshot, on: projection, in: rect, options) { _ in walked += 1 }
            // Up to twice what the camera shows, so that both sides of the ceiling are sampled.
            let limit = Int.random(in: 0...(2 * walked + 1), using: &random)
            let from = Int.random(in: 0...limit, using: &random)
            let counted = try FramePlan.count(snapshot, on: projection, in: rect, options, from: from, past: limit)
            #expect(counted == min(from + walked, limit + 1), "case \(index): \(counted) of \(walked) from \(from) past \(limit)")
            #expect(try FramePlan.count(snapshot, on: projection, in: rect, options, from: 0, past: .max) == walked, "case \(index)")
            if from + walked > limit { stopped += 1 } else { exact += 1 }
        }
        // Both sides of the ceiling were sampled.
        #expect(stopped > 100 && exact > 100, "\(stopped) stopped, \(exact) exact")
        // Without a rectangle: every tile of the layer.
        #expect(try FramePlan.count(snapshot, on: try CorpusProjection.orthogonal.grid(), in: nil, options, from: 0, past: .max) == 65_536)
        #expect(try FramePlan.count(snapshot, on: try CorpusProjection.orthogonal.grid(), in: nil, options, from: 0, past: 99) == 100)
    }
}
