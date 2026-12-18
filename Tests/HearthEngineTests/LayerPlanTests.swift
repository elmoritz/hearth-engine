import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-LAYER-1..4 and -6 on the frame plan, with no device: a layer's visible tiles are planned as the same tiles
/// submitted loose, culling keeps exactly the tiles that can touch the target in the reference's order, a frame
/// changes nothing of the layer, and a far tile's vertices are the `Double` map narrowed once.
@Suite struct LayerPlanTests {
    static let target = RenderTarget(width: 256, height: 192)
    static let cliffColor = RGBA8(120, 80, 40)
    /// A page of four 32x32 regions, each a checker of two colours of its own.
    static let atlas = TextureID("layer/atlas")
    static let regions = (0..<4).map { TextureRegion(name: "r\($0)", x: ($0 % 2) * 32, y: ($0 / 2) * 32, width: 32, height: 32) }
    static let table = TextureTable.testing(resident: [atlas: (64, 64)], regions: [atlas: regions])

    static func plan(
        _ frame: FrameDescription, options: RenderOptions = RenderOptions(), table: TextureTable = table, recording: Bool = false,
        target: RenderTarget = target
    ) throws(EngineError) -> FramePlan {
        try FramePlan(frame: frame, target: target, options: options, table: table, recording: recording)
    }

    static func failure(_ frame: FrameDescription, options: RenderOptions = RenderOptions(), table: TextureTable = table) -> EngineError? {
        do throws(EngineError) {
            _ = try plan(frame, options: options, table: table)
            return nil
        } catch {
            return error
        }
    }

    /// Whether two plans draw the same: the same draws, places and batches, in order.
    static func same(_ a: FramePlan, _ b: FramePlan) -> Bool {
        a.draws == b.draws && a.places == b.places && a.batches == b.batches
    }

    /// A snapshot of a new layer over `bounds` holding `tiles`.
    static func snapshot(_ tiles: [Tile], bounds: GridBounds = GridBounds(i: -4096...4095, j: -4096...4095)) throws -> TileLayer.Snapshot {
        try TileLayer(bounds: bounds).edit(setting: tiles)
    }

    /// Tile (`i`, `j`) of the E-LAYER-1 map: a colour or a region of the atlas, now and then a crossfade, an
    /// overlay, dim and desaturation; raised, the terraces of E-ELEV-2 with a cliff.
    static func mapTile(_ i: Int, _ j: Int, raised: Bool) -> Tile {
        let n = (i + 8) + (j + 8) * 40
        let fill: Quad.Fill = n % 3 == 0 ? .region(atlas, "r\(n % 4)", .linear) : .color(TilePlanTests.color(n))
        return Tile(
            at: LatticePoint(i: i, j: j), fill: fill, crossfade: n % 5 == 0 ? Tile.Crossfade(to: .color(.blue), progress: 0.5) : nil,
            overlay: n % 7 == 0 ? .color(RGBA8(0, 64, 0, 128)) : nil, desaturate: n % 4 == 2 ? 0.6 : 0, dim: n % 3 == 1 ? 0.3 : 0,
            level: raised ? ElevationGPUTests.terrace(i + 8, j + 8) : 0, cliff: raised ? .color(cliffColor) : nil)
    }

    /// The 40x40 map from (-8, -8), row by row: nine chunks and parts of sixteen.
    static func map(raised: Bool) -> [Tile] {
        (0..<1600).map { mapTile($0 % 40 - 8, $0 / 40 - 8, raised: raised) }
    }

    /// The E-LAYER-1 camera on `kind`: a fractional zoom and pan that shows part of the map and culls the rest.
    static func camera(_ kind: CorpusProjection) throws -> Camera {
        try Camera(scale: kind == .orthogonal ? 0.83 : 0.61, translation: ViewPoint(x: 120.3, y: 30.7))
    }

    /// The world rectangle a frame's target shows: what a layer is culled against.
    static func rect(_ camera: Camera?, _ target: RenderTarget = target) -> WorldRect {
        guard let camera else { return WorldRect(minX: 0, minY: 0, maxX: Double(target.width), maxY: Double(target.height)) }
        return camera.visibleWorld(width: Double(target.width) / camera.pixelsPerPoint, height: Double(target.height) / camera.pixelsPerPoint)
    }

    /// The tiles of `snapshot` a frame through `camera` draws, row by row: E-GRID-4's range, padded by the
    /// snapshot's highest level, read from the snapshot.
    static func visible(_ snapshot: TileLayer.Snapshot, _ projection: GridProjection, _ camera: Camera?, target: RenderTarget = target) throws -> [Tile] {
        let range = try projection.visibleTiles(
            in: rect(camera, target), padding: GridPadding(maxHeight: Double(snapshot.maxLevel)), within: snapshot.bounds)
        return range.rows.flatMap { row in row.i.compactMap { snapshot.tile(at: LatticePoint(i: $0, j: row.j)) } }
    }

    /// The layer tiles of a recorded plan in the order their grounds are drawn.
    static func drawn(_ plan: FramePlan) -> [FramePlan.Trace.LayerTile] {
        let traced = plan.trace?.layerTiles ?? []
        func ground(_ tile: FramePlan.Trace.LayerTile) -> Int {
            if case .drawn(let draw, _, _) = tile.outcomes.first { draw } else { -1 }
        }
        return traced.sorted { ground($0) < ground($1) }
    }

    /// `list` with its layer tiles renamed as the tiles of a loose frame that lists them first, in walk order.
    /// Its layers' counts and its pick queries, which a loose frame has otherwise (HE-146), are left out of both.
    static func mapped(_ list: DrawList) -> DrawList {
        var copy = list
        copy.tileLayers = []
        copy.picking = Picking()
        let layered = list.drawables.filter { if case .layerTile = $0.source { true } else { false } }.count
        var next = 0
        for index in copy.drawables.indices {
            switch copy.drawables[index].source {
            case .layerTile:
                copy.drawables[index].source = .tile(next)
                next += 1
            case .tile(let loose):
                copy.drawables[index].source = .tile(layered + loose)
            default:
                break
            }
        }
        return copy
    }

    // MARK: E-LAYER-1

    @Test func `E-LAYER-1 a layer's plan is the loose plan's draws`() throws {
        for raised in [false, true] {
            let snapshot = try Self.snapshot(Self.map(raised: raised))
            for kind in CorpusProjection.allCases {
                let projection = try kind.grid(origin: WorldPoint(x: 30, y: -40))
                let camera = try Self.camera(kind)
                let layered = try Self.plan(FrameDescription(projection: projection, tileLayers: [snapshot], camera: camera))
                // The tiles the camera shows, loose, in the order the layer walks them: the same plan.
                let shown = try Self.visible(snapshot, projection, camera)
                #expect(shown.count > 50 && shown.count < 1600, "\(kind): \(shown.count)")
                let loose = try Self.plan(FrameDescription(projection: projection, tiles: shown, camera: camera))
                #expect(Self.same(layered, loose), "\(kind) raised \(raised)")
                #expect(layered.batches.count == 2 && layered.draws.count > shown.count)
                // The whole map in view: every tile, loose in any order on the ground, the same draws.
                let far = try Camera(scale: 0.08, translation: ViewPoint(x: 128, y: 90))
                let whole = try Self.plan(FrameDescription(projection: projection, tileLayers: [snapshot], camera: far))
                var random = SplitMix64(seed: 0x1A7E_0101)
                let given = raised ? Self.map(raised: true) : Self.map(raised: false).shuffled(using: &random)
                let all = try Self.plan(FrameDescription(projection: projection, tiles: given, camera: far))
                #expect(whole.draws.count == all.draws.count && whole.batches.count == all.batches.count, "\(kind) raised \(raised)")
                if raised {
                    // Far to near, ties by the walk: the order given, row by row.
                    #expect(Self.same(whole, all), "\(kind)")
                } else {
                    let pairs = { (plan: FramePlan) in zip(plan.draws, plan.places).map { "\($0) \($1)" }.sorted() }
                    #expect(pairs(whole) == pairs(all), "\(kind)")
                }
            }
        }
    }

    @Test func `E-LAYER-1 loose tiles are drawn after the layers, and layers in list order`() throws {
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 128, y: 20))
        // Three groups on shared lattice points, each with something to blend.
        func group(_ number: Int, _ points: [(Int, Int)]) -> [Tile] {
            points.map { Tile(at: LatticePoint(i: $0.0, j: $0.1), fill: .color(TilePlanTests.color(number * 100 + $0.0 * 10 + $0.1)), overlay: .color(RGBA8(0, 0, UInt8(number * 40), 128))) }
        }
        // The layers' tiles row by row, as a layer walks them; the loose ones in any order.
        let first = group(1, [(0, 0), (1, 0), (2, 2)]), second = group(2, [(0, 0), (3, 1), (2, 2)]), loose = group(3, [(1, 0), (0, 0)])
        let quads = [Quad(x: 0, y: 0, width: 4, height: 4, color: .red), Quad(x: 0, y: 0, width: 4, height: 4, color: RGBA8(0, 0, 0, 128), blend: .premultipliedOver)]
        let layered = FrameDescription(
            quads: quads, projection: projection, tiles: loose, tileLayers: [try Self.snapshot(first), try Self.snapshot(second)])
        let combined = FrameDescription(quads: quads, projection: projection, tiles: first + second + loose)
        let plan = try Self.plan(layered), expected = try Self.plan(combined)
        #expect(Self.same(plan, expected))
        // Grounds of the first layer, the second, the loose tiles, the opaque quad; then the overlays in that
        // order, then the blended quad (E-PASS-3).
        #expect(Array(TilePlanTests.numbers(plan).prefix(8)) == [100, 110, 122, 200, 231, 222, 310, 300])
        #expect(plan.draws[8].source == .color(.red) && plan.draws[17].source == .color(RGBA8(0, 0, 0, 128)))
        #expect(plan.draws.prefix(9).allSatisfy { $0.blend == .opaque } && plan.draws.dropFirst(9).allSatisfy { $0.blend == .premultipliedOver })
        #expect(plan.draws.count == 9 + 8 + 1 && plan.batches.count == 2)
    }

    @Test func `E-LAYER-1 a layered frame's draw list is the loose frame's with its sources mapped`() throws {
        for kind in CorpusProjection.allCases {
            let projection = try kind.grid(origin: WorldPoint(x: 100, y: 10))
            for raised in [false, true] {
                // Three bands of rows, nearer and nearer on every test projection, so that drawing each group far to
                // near is drawing them all far to near.
                func band(_ rows: Range<Int>) -> [Tile] {
                    rows.flatMap { j in (0..<5).map { i in Self.mapTile(i, j, raised: raised) } }
                }
                let first = try Self.snapshot(band(0..<10)), second = try Self.snapshot(band(14..<24))
                let loose = band(28..<38)
                // A camera that culls part of both layers.
                let camera = kind == .orthogonal
                    ? try Camera(scale: 0.35, translation: ViewPoint(x: 0.5, y: 0.25)) : try Camera(scale: 0.5, translation: ViewPoint(x: 250.5, y: 0.25))
                let layered = FrameDescription(projection: projection, tiles: loose, tileLayers: [first, second], camera: camera)
                let shown = try Self.visible(first, projection, camera) + Self.visible(second, projection, camera)
                let combined = FrameDescription(projection: projection, tiles: shown + loose, camera: camera)
                let list = DrawList(plan: try Self.plan(layered, recording: true), frame: layered)
                var expected = DrawList(plan: try Self.plan(combined, recording: true), frame: combined)
                #expect(expected.tileLayers.isEmpty && list.picking != expected.picking)
                expected.picking = Picking()
                #expect(Self.mapped(list) == expected, "\(kind) raised \(raised)")
                // Each layer's count is its snapshot's tiles and its visible tiles (HE-146).
                let visible = [try Self.visible(first, projection, camera).count, try Self.visible(second, projection, camera).count]
                #expect(list.tileLayers == [
                    DrawList.LayerCount(tiles: first.tileCount, listed: visible[0]), DrawList.LayerCount(tiles: second.tileCount, listed: visible[1]),
                ])
                // The camera culls some of the two layers' tiles on every projection (not of each layer on every one).
                #expect(visible[0] <= first.tileCount && visible[1] <= second.tileCount, "\(kind) raised \(raised)")
                #expect(visible[0] + visible[1] < first.tileCount + second.tileCount, "\(kind) raised \(raised)")
                #expect(list.mapIDs == expected.mapIDs)
                // Every visible layer tile once, named by its layer and point; a culled one not at all.
                let named = list.drawables.compactMap { drawable -> LatticePoint? in
                    if case .layerTile(_, let at) = drawable.source { at } else { nil }
                }
                #expect(named == shown.map(\.at) && Set(named).count == named.count)
                #expect(shown.count < 100 && shown.count > 20, "\(kind) raised \(raised): \(shown.count)")
                let layers = list.drawables.compactMap { drawable -> Int? in
                    if case .layerTile(let layer, _) = drawable.source { layer } else { nil }
                }
                #expect(layers == layers.sorted() && Set(layers) == [0, 1])
            }
        }
        // Without a recording the plan keeps no trace of the layer's tiles.
        let frame = FrameDescription(projection: try CorpusProjection.orthogonal.grid(), tileLayers: [try Self.snapshot(Self.map(raised: false))])
        let unrecorded = try Self.plan(frame), recorded = try Self.plan(frame, recording: true)
        #expect(unrecorded.trace == nil && (recorded.trace?.layerTiles.count ?? 0) > 0)
    }

    @Test func `E-LAYER-1 a layer tile the plan refuses is named by its layer and lattice point`() throws {
        let projection = try CorpusProjection.diamond48x28.grid()
        let culled = try Self.snapshot([Self.mapTile(900, 900, raised: false)])
        // A camera that takes a vertex past a Float.
        let tile = Tile(at: LatticePoint(i: 0, j: 0), fill: .color(.red))
        let huge = try Camera(scale: 1e300)
        let frame = FrameDescription(projection: projection, tileLayers: [culled, try Self.snapshot([tile])], camera: huge)
        #expect(Self.failure(frame) == .invalidLayerTile(layer: 1, at: LatticePoint(i: 0, j: 0), .positionNotFinite))
        // A raised tile whose top and ground are Floats further apart than the largest: refused at the cliff.
        var raised = tile
        raised.level = 1
        raised.cliff = .color(.blue)
        let farGround = try GridProjection(
            i: WorldVector(x: 32, y: 0), j: WorldVector(x: 0, y: 32), k: WorldVector(x: 0, y: -4e38), origin: WorldPoint(x: 0, y: 2e38))
        #expect(Self.failure(FrameDescription(projection: farGround, tileLayers: [try Self.snapshot([raised])])) == .invalidLayerTile(layer: 0, at: raised.at, .positionNotFinite))
        // A trimmed region, and a texture nobody loaded.
        let trimmed = Tile(at: LatticePoint(i: 1, j: 1), fill: .region("atlas", "cut", .linear))
        #expect(Self.failure(FrameDescription(projection: projection, tileLayers: [culled, try Self.snapshot([tile, trimmed])]), table: TilePlanTests.atlas)
            == .invalidLayerTile(layer: 1, at: LatticePoint(i: 1, j: 1), .regionTrimmed))
        let absent = Tile(at: LatticePoint(i: 2, j: 1), fill: .texture("absent"))
        #expect(Self.failure(FrameDescription(projection: projection, tileLayers: [try Self.snapshot([absent])])) == .missingTexture("absent"))
        // A loose tile after the layers is still named by its index.
        var bad = tile
        bad.dim = .nan
        #expect(Self.failure(FrameDescription(projection: projection, tiles: [tile, bad], tileLayers: [try Self.snapshot([tile])])) == .invalidTile(index: 1, .valueNotFinite("dim")))
        #expect(EngineError.invalidLayerTile(layer: 2, at: LatticePoint(i: 3, j: -4), .regionTrimmed).description == "tile (3, -4) of layer 2: a tile's fill cannot be a trimmed region")
    }

    @Test func `E-LAYER-1 a layer on a frame without a usable projection is refused`() throws {
        let tiles = [Self.mapTile(5, 3, raised: false), Self.mapTile(2, 3, raised: false), Self.mapTile(9, 7, raised: false)]
        let layer = try Self.snapshot(tiles), empty = try Self.snapshot([])
        // The first layer that holds a tile, at its first tile row by row.
        let first = LatticePoint(i: 2, j: 3)
        #expect(Self.failure(FrameDescription(tileLayers: [empty, layer])) == .invalidLayerTile(layer: 1, at: first, .withoutProjection))
        // Row by row across the chunks of one row: the first row wins, then the least column, whichever chunk.
        let across = [Self.mapTile(20, 0, raised: false), Self.mapTile(3, 5, raised: false), Self.mapTile(18, 0, raised: false)]
        #expect(Self.failure(FrameDescription(tileLayers: [try Self.snapshot(across)])) == .invalidLayerTile(layer: 0, at: LatticePoint(i: 18, j: 0), .withoutProjection))
        let sameRow = [Self.mapTile(18, 0, raised: false), Self.mapTile(3, 0, raised: false)]
        #expect(Self.failure(FrameDescription(tileLayers: [try Self.snapshot(sameRow)])) == .invalidLayerTile(layer: 0, at: LatticePoint(i: 3, j: 0), .withoutProjection))
        let triangle = try GridProjection(
            i: WorldVector(x: 32, y: 0), j: WorldVector(x: 0, y: 32), outline: [LatticePoint(i: 0, j: 0), LatticePoint(i: 1, j: 0), LatticePoint(i: 0, j: 1)])
        #expect(Self.failure(FrameDescription(projection: triangle, tileLayers: [layer])) == .invalidLayerTile(layer: 0, at: first, .outlineNotQuadrilateral(vertices: 3)))
        let crossed = try GridProjection(
            i: WorldVector(x: 32, y: 0), j: WorldVector(x: 0, y: 32),
            outline: [LatticePoint(i: 0, j: 0), LatticePoint(i: 1, j: 1), LatticePoint(i: 1, j: 0), LatticePoint(i: 0, j: 1)])
        #expect(Self.failure(FrameDescription(projection: crossed, tileLayers: [layer])) == .invalidLayerTile(layer: 0, at: first, .outlineNotConvex))
        // Empty layers need nothing; loose tiles without a projection are still named as before.
        #expect(Self.failure(FrameDescription(tileLayers: [empty, empty])) == nil)
        #expect(Self.failure(FrameDescription(tiles: tiles, tileLayers: [empty])) == .invalidTile(index: 0, .withoutProjection))
        #expect(Self.failure(FrameDescription(projection: triangle, tiles: tiles, tileLayers: [empty])) == .invalidTile(index: 0, .outlineNotQuadrilateral(vertices: 3)))
        #expect(Self.failure(FrameDescription(projection: crossed, tiles: tiles)) == .invalidTile(index: 0, .outlineNotConvex))
    }

    @Test func `E-LAYER-1 a layered frame's scene file holds its layers and its report lists them`() throws {
        let projection = try CorpusProjection.orthogonal.grid()
        let tiles = [Self.mapTile(0, 0, raised: false), Self.mapTile(1, 0, raised: false)].map { tile -> Tile in
            var plain = tile
            plain.fill = .color(.red)
            return plain
        }
        let layered = FrameDescription(projection: projection, tileLayers: [try Self.snapshot(tiles)])
        let loose = FrameDescription(projection: projection, tiles: tiles)
        // The report lists the layer's tiles by their layer and lattice point (version 4, HE-146), in the fields
        // the same tiles loose are listed in.
        let list = DrawList(plan: try Self.plan(layered, recording: true), frame: layered)
        let layeredReport = IntendedReport(list, target: Self.target)
        #expect(layeredReport.drawables.map(\.id) == ["layer:0:0,0", "layer:0:1,0"])
        #expect(layeredReport.tileLayers == [IntendedReport.LayerCulling(tiles: 2, listed: 2)])
        // The scene file holds the layer (version 11, E-SER-5): the frame comes back with a new layer of the same
        // tiles, which plans the same draws.
        let scene = SceneFile(views: [SceneView(name: "main", target: Self.target, frame: layered)])
        let read = try SceneFile(data: try scene.encoded()).views[0].frame
        #expect(read.tileLayers.count == 1 && read.tileLayers != layered.tileLayers)
        #expect(read.tileLayers[0].tileCount == 2 && tiles.allSatisfy { read.tileLayers[0].tile(at: $0.at) == $0 })
        #expect(Self.same(try Self.plan(read), try Self.plan(layered)))
        // An empty layer too: the file comes back with it.
        let empty = SceneFile(views: [SceneView(name: "main", target: Self.target, frame: FrameDescription(tileLayers: [try Self.snapshot([])]))])
        let bare = try SceneFile(data: try empty.encoded()).views[0].frame
        #expect(bare.tileLayers.count == 1 && bare.tileLayers[0].tileCount == 0 && bare.tileLayers[0].bounds == empty.views[0].frame.tileLayers[0].bounds)
        // The same tiles loose report and encode.
        let report = IntendedReport(DrawList(plan: try Self.plan(loose, recording: true), frame: loose), target: Self.target)
        #expect(report.drawables.map(\.id) == ["tile:0", "tile:1"])
        // But for the id, the layer's tiles are the loose tiles' entries.
        #expect(zip(layeredReport.drawables, report.drawables).allSatisfy { layer, tile in
            var renamed = layer
            renamed.id = tile.id
            return renamed == tile
        })
        let encoded = try SceneFile(views: [SceneView(name: "main", target: Self.target, frame: loose)]).encoded()
        #expect(try SceneFile(data: encoded).views[0].frame == loose)
    }

    @Test func `E-LAYER-1 an empty layer draws nothing`() throws {
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 128, y: 10))
        let layer = TileLayer(bounds: GridBounds(i: 0...63, j: 0...63))
        let new = layer.snapshot()
        try layer.edit(setting: Self.map(raised: true).filter { $0.at.i >= 0 && $0.at.j >= 0 })
        let cleared = try layer.edit(clearing: layer.bounds)
        #expect(new.version == 0 && cleared.version == 2 && cleared.tileCount == 0 && new.tileCount == 0)
        let loose = Array(Self.map(raised: true).prefix(80))
        for snapshots in [[new], [cleared], [new, cleared]] {
            let without = FrameDescription(projection: projection, tiles: loose)
            var with = without
            with.tileLayers = snapshots
            #expect(Self.same(try Self.plan(with), try Self.plan(without)))
            let recorded = try Self.plan(with, recording: true), plain = try Self.plan(without, recording: true)
            #expect(recorded.trace == plain.trace && recorded.trace?.layerTiles == [])
        }
        // A frame of empty layers alone plans nothing.
        let alone = try Self.plan(FrameDescription(projection: projection, tileLayers: [new, cleared]))
        #expect(alone.draws.isEmpty && alone.batches.isEmpty)
        // An empty layer beside one that holds tiles changes nothing of it, before it or after it.
        let full = try Self.snapshot(Self.map(raised: true).filter { (0..<6).contains($0.at.i) && (0..<6).contains($0.at.j) })
        let one = try Self.plan(FrameDescription(projection: projection, tileLayers: [full]))
        let beside = try Self.plan(FrameDescription(projection: projection, tileLayers: [new, full, cleared]))
        #expect(one.draws.count > 36 && Self.same(beside, one), "\(one.draws.count)")
    }

    @Test func `E-LAYER-1 a layer of level-0 tiles keeps its row order`() throws {
        // Submitted in any order, a flat layer is walked row by row.
        var random = SplitMix64(seed: 0x1A7E_0111)
        let points = (0..<40).map { (i: $0 % 8 - 2, j: $0 / 8 - 2) }
        let tiles = points.shuffled(using: &random).map { Tile(at: LatticePoint(i: $0.i, j: $0.j), fill: .color(TilePlanTests.color(($0.j + 2) * 8 + $0.i + 2))) }
        // A camera that shows all forty on every test projection.
        let camera = try Camera(scale: 0.5, translation: ViewPoint(x: 128, y: 40))
        for kind in CorpusProjection.allCases {
            let projection = try kind.grid()
            let plan = try Self.plan(FrameDescription(projection: projection, tileLayers: [try Self.snapshot(tiles)], camera: camera))
            #expect(TilePlanTests.numbers(plan) == Array(0..<40), "\(kind)")
            // One raised tile: far to near, ties by row and then column (the walk). On the orthogonal grid the
            // depth is the row, so far to near is the row order there.
            var lifted = tiles
            let index = try #require(lifted.firstIndex { $0.at == LatticePoint(i: 3, j: 1) })
            lifted[index].level = 1
            let raised = try Self.plan(FrameDescription(projection: projection, tileLayers: [try Self.snapshot(lifted)], camera: camera))
            let key = { (number: Int) -> (Double, Int, Int) in
                let i = number % 8 - 2, j = number / 8 - 2
                return (projection.depth(of: GridPoint(i: Double(i), j: Double(j))), j, i)
            }
            let expected = (0..<40).sorted { key($0) < key($1) }
            #expect(TilePlanTests.numbers(raised) == expected && (expected == Array(0..<40)) == (kind == .orthogonal), "\(kind)")
            // The order is the whole layer's: a camera that shows only flat tiles of it keeps it far to near.
            let close = try Camera(scale: 3, translation: ViewPoint(x: 90, y: 210))
            let flatPart = try Self.plan(FrameDescription(projection: projection, tileLayers: [try Self.snapshot(lifted)], camera: close), recording: true)
            let kept = Self.drawn(flatPart).map(\.tile)
            #expect(!kept.isEmpty && kept.allSatisfy { $0.level == 0 } && kept.count < 40, "\(kind): \(kept.count)")
            #expect(kept.map { ($0.at.j + 2) * 8 + $0.at.i + 2 } == expected.filter { number in kept.contains { ($0.at.j + 2) * 8 + $0.at.i + 2 == number } })
        }
    }

    // MARK: E-LAYER-2

    @Test func `E-LAYER-2 panning and zooming rebuilds nothing`() throws {
        var random = SplitMix64(seed: 0x1A7E_0202)
        let layer = TileLayer(bounds: GridBounds(i: 0...127, j: 0...127))
        try layer.edit(setting: (0..<16_384).map { Tile(at: LatticePoint(i: $0 % 128, j: $0 / 128), fill: .color(.green), level: ElevationGPUTests.terrace($0 % 128, $0 / 128), cliff: .color(.red)) })
        let before = layer.rebuilds, snapshot = layer.snapshot()
        var drawn = 0
        for index in 0..<120 {
            let kind = CorpusProjection.allCases[index % 3]
            let display = [1.0, 2, 3][index % 3]
            let camera = try Camera(
                scale: Double.random(in: 0.1...3, using: &random),
                translation: ViewPoint(x: Double.random(in: -2000...200, using: &random), y: Double.random(in: -2000...200, using: &random)),
                pixelsPerPoint: display)
            drawn += try Self.plan(FrameDescription(projection: try kind.grid(), tileLayers: [snapshot], camera: camera)).draws.count
        }
        #expect(layer.rebuilds == before && layer.rebuilds == 64 && layer.snapshot() == snapshot && drawn > 1000)
    }

    @Test func `Perf E-LAYER-2 frames under moving cameras rebuild nothing`() throws {
        let layer = TileLayer(bounds: GridBounds(i: 0...63, j: 0...63))
        try layer.edit(setting: (0..<4096).map { Tile(at: LatticePoint(i: $0 % 64, j: $0 / 64), fill: .color(.green), level: ElevationGPUTests.terrace($0 % 64, $0 / 64), cliff: .color(.red)) })
        let before = layer.rebuilds
        let projection = try CorpusProjection.diamond48x28.grid()
        for index in 0..<120 {
            let camera = try Camera(scale: 0.5 + Double(index) / 60, translation: ViewPoint(x: 100 - Double(index) * 7.3, y: -Double(index) * 3.1))
            _ = try Self.plan(FrameDescription(projection: projection, tileLayers: [layer.snapshot()], camera: camera))
        }
        print("PERF layer.rebuilds_120_camera_frames \(layer.rebuilds - before) chunks count")
        #expect(layer.rebuilds == before && before == 16)
    }

    // MARK: E-LAYER-3

    @Test func `E-LAYER-3 an edit after a frame was described does not change its plan`() throws {
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 128, y: 0))
        let layer = TileLayer(bounds: GridBounds(i: 0...63, j: 0...63))
        try layer.edit(setting: Self.map(raised: true).filter { $0.at.i >= 0 && $0.at.j >= 0 })
        let frame = FrameDescription(projection: projection, tileLayers: [layer.snapshot()])
        let before = try Self.plan(frame)
        try layer.edit(clearing: GridBounds(i: 0...10, j: 0...10), setting: [Self.mapTile(20, 1, raised: false)])
        let after = try Self.plan(frame), current = try Self.plan(FrameDescription(projection: projection, tileLayers: [layer.snapshot()]))
        #expect(Self.same(after, before) && !Self.same(current, before))
        // Every version kept reads its own tiles, whatever came after it.
        var random = SplitMix64(seed: 0x1A7E_0303)
        let edited = TileLayer(bounds: GridBounds(i: 0...63, j: 0...63))
        var model = [LatticePoint: Tile]()
        var kept = [(TileLayer.Snapshot, [LatticePoint: Tile])]()
        for index in 0..<1000 {
            let x = Int.random(in: 0...60, using: &random), y = Int.random(in: 0...60, using: &random)
            let region = index % 4 == 0 ? GridBounds(i: x...(x + 3), j: y...(y + 3)) : nil
            let tiles = (0..<Int.random(in: 1...8, using: &random)).map { _ in
                TileLayerTests.randomTile(&random, in: GridBounds(i: 0...63, j: 0...63))
            }
            if let region {
                model = model.filter { !(region.i.contains($0.key.i) && region.j.contains($0.key.j)) }
            }
            for tile in tiles {
                model[tile.at] = tile
            }
            let snapshot = try edited.edit(clearing: region, setting: tiles)
            if index % 10 == 0 {
                kept.append((snapshot, model))
            }
        }
        #expect(kept.count == 100)
        for (snapshot, tiles) in kept {
            #expect(snapshot.tileCount == tiles.count && tiles.allSatisfy { snapshot.tile(at: $0.key) == $0.value }, "version \(snapshot.version)")
        }
    }

    @Test func `E-LAYER-3 versions and lifetimes`() async throws {
        let projection = try CorpusProjection.orthogonal.grid()
        let layer = TileLayer(bounds: GridBounds(i: 0...63, j: 0...63))
        #expect(layer.snapshot().version == 0 && layer.snapshot().tileCount == 0 && layer.snapshot().chunks.isEmpty && layer.rebuilds == 0)
        #expect(try Self.plan(FrameDescription(projection: projection, tileLayers: [layer.snapshot()])).draws.isEmpty)
        // One version per applied edit, from eight tasks at once.
        let versions = await withTaskGroup(of: Int.self) { group in
            for task in 0..<8 {
                group.addTask {
                    (try? layer.edit(setting: [Tile(at: LatticePoint(i: task * 5, j: task * 3), fill: .color(TilePlanTests.color(task)))]).version) ?? -1
                }
            }
            return await group.reduce(into: [Int]()) { $0.append($1) }
        }
        #expect(versions.sorted() == Array(1...8) && layer.snapshot().version == 8 && layer.snapshot().tileCount == 8)
        #expect((0..<8).allSatisfy { layer.snapshot().tile(at: LatticePoint(i: $0 * 5, j: $0 * 3))?.fill == .color(TilePlanTests.color($0)) })
        // A snapshot outlives its layer and still plans.
        var released: TileLayer? = TileLayer(bounds: GridBounds(i: 0...7, j: 0...7))
        let kept = try #require(released).edit(setting: [Tile(at: LatticePoint(i: 1, j: 1), fill: .color(.red))])
        released = nil
        let plan = try Self.plan(FrameDescription(projection: projection, tileLayers: [kept]))
        #expect(plan.draws.count == 1 && plan.draws[0].source == .color(.red))
    }

    // MARK: E-LAYER-4

    /// The terraced map of E-LAYER-4, 256x256 unless asked: E-ELEV-2's terraces, levels 0 to 3, every tile with a
    /// cliff. `blended` gives every other tile a crossfade at 0.5 and two tiles of three an overlay (E-ELEV-4).
    static func terraced(side: Int = 256, blended: Bool = false) throws -> TileLayer.Snapshot {
        try TileLayer(bounds: GridBounds(i: 0...(side - 1), j: 0...(side - 1))).edit(setting: (0..<(side * side)).map { (n: Int) -> Tile in
            let (i, j) = (n % side, n / side)
            let look: (crossfade: Tile.Crossfade?, overlay: Quad.Fill?) = blended ? ElevationLayerGPUTests.dress(i, j) : (nil, nil)
            return Tile(
                at: LatticePoint(i: i, j: j), fill: .color(TilePlanTests.color(n % 251)), crossfade: look.crossfade, overlay: look.overlay,
                level: ElevationGPUTests.terrace(i, j), cliff: .color(cliffColor))
        })
    }

    static let cullTarget = RenderTarget(width: 320, height: 240)

    /// A seeded camera over or past the 256x256 map on `projection`, between the minimum zoom of a 4,000-tile
    /// budget and 4, at 1x to 3x.
    static func randomCamera(_ projection: GridProjection, _ random: inout SplitMix64, target: RenderTarget = cullTarget) throws -> Camera {
        let display = Double.random(in: 1...3, using: &random)
        let width = Double(target.width) / display, height = Double(target.height) / display
        let minimum = try projection.minimumScale(visibleTileBudget: 4000, viewWidth: width, viewHeight: height, padding: GridPadding(maxHeight: 3))
        let scale = Double.random(in: minimum...max(minimum, 4), using: &random)
        let centre = projection.worldPoint(of: GridPoint(i: Double.random(in: -40...296, using: &random), j: Double.random(in: -40...296, using: &random)))
        return try Camera(
            scale: scale, translation: ViewPoint(x: width / 2 - centre.x * scale, y: height / 2 - centre.y * scale), pixelsPerPoint: display)
    }

    /// The box of the prism of the tile at `at` and `level`: its outline at the ground and at its level.
    static func prism(_ projection: GridProjection, _ at: LatticePoint, level: Int) -> WorldRect {
        var box = WorldRect(minX: .infinity, minY: .infinity, maxX: -.infinity, maxY: -.infinity)
        for h in [0, level] {
            for vertex in projection.outline {
                let point = projection.worldPoint(of: GridPoint(i: Double(at.i + vertex.i), j: Double(at.j + vertex.j), h: Double(h)))
                box = WorldRect(minX: min(box.minX, point.x), minY: min(box.minY, point.y), maxX: max(box.maxX, point.x), maxY: max(box.maxY, point.y))
            }
        }
        return box
    }

    @Test func `E-LAYER-4 1000 random cameras cull to the reference's draws that can touch the target`() throws {
        let snapshot = try Self.terraced()
        #expect(snapshot.tileCount == 65_536 && snapshot.maxLevel == 3)
        var random = SplitMix64(seed: 0x1A7E_0404)
        var shares = [CorpusProjection: Int](), empty = 0, culledAny = 0
        for index in 0..<1000 {
            let kind = CorpusProjection.allCases[index % 3]
            let projection = try kind.grid()
            let camera = try Self.randomCamera(projection, &random)
            let plan = try Self.plan(FrameDescription(projection: projection, tileLayers: [snapshot], camera: camera), recording: true, target: Self.cullTarget)
            let drawn = Self.drawn(plan)
            let culled = Set(drawn.map(\.tile.at))
            // Nothing outside E-GRID-4's padded set, and all of it: the map holds every lattice point.
            let rect = Self.rect(camera, Self.cullTarget)
            let range = try projection.visibleTiles(in: rect, padding: GridPadding(maxHeight: 3), within: snapshot.bounds)
            #expect(culled.count == range.count && culled.count == drawn.count && culled.allSatisfy(range.contains), "camera \(index)")
            // The global far-to-near order filtered to it: ascending by depth, ties by the walk.
            func key(_ at: LatticePoint) -> (Double, Int, Int) {
                (projection.depth(of: GridPoint(i: Double(at.i), j: Double(at.j))), at.j, at.i)
            }
            #expect(zip(drawn, drawn.dropFirst()).allSatisfy { key($0.tile.at) < key($1.tile.at) }, "camera \(index)")
            // Every tile whose prism's box meets the target is drawn: checked over a wider range than the culled one.
            let grown = WorldRect(minX: rect.minX - 100, minY: rect.minY - 100, maxX: rect.maxX + 100, maxY: rect.maxY + 100)
            for row in try projection.visibleTiles(in: grown, padding: GridPadding(maxHeight: 3), within: snapshot.bounds).rows {
                for i in row.i {
                    let at = LatticePoint(i: i, j: row.j)
                    let level = ElevationGPUTests.terrace(i, row.j)
                    if Self.prism(projection, at, level: level).intersects(rect) {
                        #expect(culled.contains(at), "camera \(index): \(at) is missing")
                    }
                }
            }
            shares[kind, default: 0] += 1
            empty += culled.isEmpty ? 1 : 0
            culledAny += culled.count < 65_536 ? 1 : 0
        }
        #expect(shares == [.diamond48x28: 334, .diamond2to1: 333, .orthogonal: 333])
        #expect(empty < 500 && culledAny == 1000, "\(empty) cameras showed nothing")
    }

    @Test func `E-LAYER-4 a camera whose visible world is not finite is refused`() throws {
        let snapshot = try Self.snapshot([Self.mapTile(0, 0, raised: false)])
        let camera = try Camera(scale: 1e-308)
        #expect(Self.failure(FrameDescription(projection: try CorpusProjection.diamond48x28.grid(), tileLayers: [snapshot], camera: camera))
            == .invalidGrid(.valueNotFinite("rect.maxX")))
        // The same camera with the layer's tiles loose is planned: it is the culling that cannot be asked.
        #expect(Self.failure(FrameDescription(projection: try CorpusProjection.diamond48x28.grid(), tiles: [Self.mapTile(0, 0, raised: false)], camera: camera)) == nil)
    }

    @Test func `E-LAYER-4 cameras at the map's edges`() throws {
        let small = try Self.snapshot((0..<64).map { Tile(at: LatticePoint(i: $0 % 8, j: $0 / 8), fill: .color(TilePlanTests.color($0))) })
        let projection = try CorpusProjection.diamond48x28.grid()
        // A camera that shows nothing of the map: no layer draw.
        let away = try Camera(translation: ViewPoint(x: 5000, y: 5000))
        let nothing = try Self.plan(FrameDescription(projection: projection, tileLayers: [small], camera: away), recording: true)
        #expect(nothing.draws.isEmpty && nothing.trace?.layerTiles == [])
        // Without a camera the target is the rectangle; a box that touches its edge is drawn, one past it not.
        let square = try CorpusProjection.orthogonal.grid(origin: WorldPoint(x: -32, y: 0))
        let edge = try Self.plan(FrameDescription(projection: square, tileLayers: [small]), recording: true)
        let atEdge = Set(edge.trace?.layerTiles.map(\.tile.at) ?? [])
        // Tile (0, j) lies on [-32, 0]: its box touches x = 0. Every tile of rows 0...5 reaches into 192 rows.
        #expect(atEdge.contains(LatticePoint(i: 0, j: 0)) && atEdge.count == 8 * 7, "\(atEdge.count)")
        let past = try CorpusProjection.orthogonal.grid(origin: WorldPoint(x: -32.001, y: 0))
        let pastEdge = Set(try Self.plan(FrameDescription(projection: past, tileLayers: [small]), recording: true).trace?.layerTiles.map(\.tile.at) ?? [])
        #expect(!pastEdge.contains(LatticePoint(i: 0, j: 0)) && pastEdge.count == 7 * 7)
        // A flat layer culls exactly E-GRID-4's set with no padding.
        let camera = try Camera(scale: 0.7, translation: ViewPoint(x: 60.5, y: -20.25))
        let flat = try Self.plan(FrameDescription(projection: projection, tileLayers: [small], camera: camera), recording: true)
        let range = try projection.visibleTiles(in: Self.rect(camera), padding: .none, within: small.bounds)
        let expected = range.rows.flatMap { row in row.i.compactMap { small.tile(at: LatticePoint(i: $0, j: row.j))?.at } }
        #expect(flat.trace?.layerTiles.map(\.tile.at) == expected && expected.count > 10 && expected.count < 64)
        // A sparse layer: a row's run crosses chunks that hold nothing, and its tiles are still found row by row.
        let sparse = try Self.snapshot([(40, 40), (5, 33), (0, 0), (33, 0)].map { Tile(at: LatticePoint(i: $0.0, j: $0.1), fill: .color(TilePlanTests.color($0.0))) })
        #expect(sparse.chunks.count == 4)
        let cells = try Self.plan(FrameDescription(projection: try GridProjection.orthogonal(cell: 4), tileLayers: [sparse]))
        #expect(TilePlanTests.numbers(cells) == [0, 33, 5, 40])
        // At the minimum zoom, centred over a small map: every tile.
        let minimum = try projection.minimumScale(visibleTileBudget: 4000, viewWidth: 256, viewHeight: 192)
        let middle = projection.worldPoint(of: GridPoint(i: 4, j: 4))
        let wide = try Camera(scale: minimum, translation: ViewPoint(x: 128 - middle.x * minimum, y: 96 - middle.y * minimum))
        #expect(try Self.plan(FrameDescription(projection: projection, tileLayers: [small], camera: wide)).draws.count == 64)
    }

    @Test func `Perf E-LAYER-4 a terraced 256x256 layer at the minimum zoom`() throws {
        let snapshot = try Self.terraced()
        let projection = try CorpusProjection.diamond48x28.grid()
        func camera(budget: Int) throws -> Camera {
            let minimum = try projection.minimumScale(visibleTileBudget: budget, viewWidth: 320, viewHeight: 240, padding: GridPadding(maxHeight: 3))
            let centre = projection.worldPoint(of: GridPoint(i: 128, j: 128))
            return try Camera(scale: minimum, translation: ViewPoint(x: 160 - centre.x * minimum, y: 120 - centre.y * minimum))
        }
        let (fewer, more) = (try camera(budget: 1000), try camera(budget: 4000))
        func frame(_ camera: Camera) -> FrameDescription {
            FrameDescription(projection: projection, tileLayers: [snapshot], camera: camera)
        }
        let few = try Self.plan(frame(fewer), recording: true, target: Self.cullTarget)
        let many = try Self.plan(frame(more), recording: true, target: Self.cullTarget)
        let (shownFew, shownMany) = (few.trace?.layerTiles.count ?? 0, many.trace?.layerTiles.count ?? 0)
        #expect(shownFew > 500 && shownFew <= 1000 && shownMany > 2000 && shownMany <= 4000, "\(shownFew) and \(shownMany)")
        func allocations(_ frame: FrameDescription) throws -> Int {
            let measured = try AllocationCounter.count { _ = try Self.plan(frame, target: Self.cullTarget) }
            return try #require(measured, "this runtime has no allocation hook")
        }
        _ = try allocations(frame(fewer))
        let small = try allocations(frame(fewer)), large = try allocations(frame(more))
        // The tiles, their order and their faces are reserved per frame: not one allocation more for four times the tiles.
        #expect(large == small, "\(large) for \(shownMany) tiles, \(small) for \(shownFew)")
        print("PERF plan.allocations_layer_frame_more_visible_tiles \(large - small) allocations count")
        print("PERF draws.layer_terraced_256_min_zoom \(many.batches.count) draws count")
        #expect(many.batches.count == 1)
        // The time of one plan: the least of twenty, after one that is not timed (E-GATE-6).
        let time = try TimeProbe.milliseconds(passes: 20, warmUp: 1) { _ = try Self.plan(frame(more), target: Self.cullTarget) }
        print("PERF layer.plan_time_256_terraced_min_zoom \(time) ms time")
    }

    // MARK: E-LAYER-6

    @Test func `E-LAYER-6 far vertices are the Double map narrowed once`() throws {
        var random = SplitMix64(seed: 0x1A7E_0606)
        let far = (0..<36).map { Tile(at: LatticePoint(i: 4090 + $0 % 6, j: 4090 + $0 / 6), fill: .color(TilePlanTests.color($0)), level: $0 % 3) }
        let snapshot = try TileLayer(bounds: GridBounds(i: 0...4095, j: 0...4095)).edit(setting: far)
        var compared = 0
        for index in 0..<300 {
            let kind = CorpusProjection.allCases[index % 3]
            let projection = try kind.grid()
            let display = [1.0, 2, 3][index % 3]
            let scale = Double.random(in: 0.3...3, using: &random)
            let centre = projection.worldPoint(of: GridPoint(i: Double.random(in: 4088...4096, using: &random), j: Double.random(in: 4088...4096, using: &random)))
            let camera = try Camera(
                scale: scale, translation: ViewPoint(x: 128 / display - centre.x * scale + 0.37, y: 96 / display - centre.y * scale - 0.21),
                pixelsPerPoint: display)
            let plan = try Self.plan(FrameDescription(projection: projection, tileLayers: [snapshot], camera: camera), recording: true)
            for traced in plan.trace?.layerTiles ?? [] {
                guard case .drawn(let draw, _, _) = traced.outcomes.first else { continue }
                let expected = projection.outline.map { vertex -> SIMD2<Float> in
                    let world = projection.worldPoint(of: GridPoint(
                        i: Double(traced.tile.at.i + vertex.i), j: Double(traced.tile.at.j + vertex.j), h: Double(traced.tile.level)))
                    return SIMD2(
                        Float((camera.translation.x + world.x * camera.scale) * camera.pixelsPerPoint),
                        Float((camera.translation.y + world.y * camera.scale) * camera.pixelsPerPoint))
                }
                #expect(TilePlanTests.around(plan.places[draw]) == expected, "camera \(index) tile \(traced.tile.at)")
                compared += 1
            }
        }
        #expect(compared > 1500, "\(compared)")
    }
}
