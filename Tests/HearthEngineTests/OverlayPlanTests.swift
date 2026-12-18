import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-LAYER-8, -9, -10 and the overlay terms of E-LAYER-7 on the frame plan, with no device: a tile layer named in
/// `FrameDescription.overlayLayers` is drawn blended over the ground on the ground's own corners, layer by layer in
/// list order, and the ground's draws are the ones a frame without overlays has.
@Suite struct OverlayPlanTests {
    typealias Layers = LayerPlanTests

    /// The consumer's colours: straight values made premultiplied, as every colour the engine draws.
    static let valid = RGBA8(40, 200, 80, 128).premultiplied()
    static let blocked = RGBA8(220, 40, 40, 128).premultiplied()
    static let outOfRange = RGBA8(240, 200, 40, 51).premultiplied()

    static func tile(_ i: Int, _ j: Int, _ fill: RGBA8) -> Tile {
        Tile(at: LatticePoint(i: i, j: j), fill: .color(fill))
    }

    /// The draws a recorded plan made for its overlay tiles, in the order the trace lists the tiles.
    static func overlayDraws(_ plan: FramePlan) -> [[Int]] {
        (plan.trace?.overlayTiles ?? []).map { traced in
            traced.outcomes.compactMap { if case .drawn(let draw, _, _) = $0 { draw } else { nil } }
        }
    }

    static func drawn(_ outcomes: [FramePlan.Trace.Outcome]) -> [Int] {
        outcomes.compactMap { if case .drawn(let draw, _, _) = $0 { draw } else { nil } }
    }

    // MARK: E-LAYER-8

    @Test func `E-LAYER-8 an overlay tile is a blended draw of its fill on its tile's corners`() throws {
        for kind in CorpusProjection.allCases {
            let projection = try kind.grid(origin: WorldPoint(x: 100.25, y: 20.5))
            let camera = try Camera(scale: 0.83, translation: ViewPoint(x: 12.3, y: 7.7))
            let ground = (0..<16).map { TilePlanTests.tile($0 % 4, $0 / 4, $0) }
            let marked: [(Int, RGBA8)] = [(1, Self.valid), (6, Self.blocked), (7, Self.outOfRange), (15, Self.valid)]
            let overlay = try Layers.snapshot(marked.map { Self.tile($0.0 % 4, $0.0 / 4, $0.1) })
            let plan = try Layers.plan(FrameDescription(projection: projection, tiles: ground, overlayLayers: [overlay], camera: camera))
            #expect(plan.draws.count == 16 + 4 && plan.batches.count == 2, "\(kind)")
            #expect(plan.draws.prefix(16).allSatisfy { $0.blend == .opaque })
            for (place, mark) in marked.enumerated() {
                let draw = plan.draws[16 + place]
                #expect(draw.blend == .premultipliedOver && draw.source == .color(mark.1) && draw.shading == .identity, "\(kind) \(place)")
                // The ground tile's place, bit for bit: the same corners, the same box.
                #expect(plan.places[16 + place] == plan.places[mark.0] && plan.places[16 + place].boxed, "\(kind) \(place)")
            }
            #expect(plan.batches[0].blend == .opaque && plan.batches[1].blend == .premultipliedOver && plan.batches[1].draws == 16..<20)
        }
    }

    @Test func `E-LAYER-8 an overlay layer plans as the same colours as loose tile overlays`() throws {
        for kind in CorpusProjection.allCases {
            let projection = try kind.grid(origin: WorldPoint(x: 100, y: 20))
            func colour(_ n: Int) -> RGBA8? { n % 3 == 0 ? Self.valid : n % 5 == 0 ? Self.blocked : nil }
            let ground = (0..<16).map { TilePlanTests.tile($0 % 4, $0 / 4, $0) }
            let carried = ground.enumerated().map { n, tile -> Tile in
                var tile = tile
                tile.overlay = colour(n).map { .color($0) }
                return tile
            }
            let overlay = try Layers.snapshot((0..<16).compactMap { n in colour(n).map { Self.tile(n % 4, n / 4, $0) } })
            let layered = try Layers.plan(FrameDescription(projection: projection, tiles: ground, overlayLayers: [overlay]))
            let loose = try Layers.plan(FrameDescription(projection: projection, tiles: carried))
            #expect(Layers.same(layered, loose) && layered.draws.count == 16 + 8, "\(kind)")
        }
    }

    @Test func `E-LAYER-8 an overlay tile the plan refuses is named by its layer and lattice point`() throws {
        let projection = try CorpusProjection.diamond48x28.grid()
        let culled = try Layers.snapshot([Self.tile(900, 900, .red)])
        let plain = Self.tile(0, 0, Self.valid)
        // A camera that takes a vertex past a Float.
        let huge = try Camera(scale: 1e300)
        #expect(Layers.failure(FrameDescription(projection: projection, overlayLayers: [culled, try Layers.snapshot([plain])], camera: huge))
            == .invalidOverlayTile(layer: 1, at: LatticePoint(i: 0, j: 0), .positionNotFinite))
        // A trimmed region as the fill, as the crossfade target and as the overlay of an overlay tile.
        let cut = Quad.Fill.region("atlas", "cut", .linear)
        let fills: [Tile] = [
            Tile(at: LatticePoint(i: 1, j: 1), fill: cut),
            Tile(at: LatticePoint(i: 1, j: 1), fill: .color(Self.valid), crossfade: Tile.Crossfade(to: cut, progress: 0.5)),
            Tile(at: LatticePoint(i: 1, j: 1), fill: .color(Self.valid), overlay: cut),
        ]
        for tile in fills {
            let frame = FrameDescription(projection: projection, overlayLayers: [culled, try Layers.snapshot([plain, tile])])
            #expect(Layers.failure(frame, table: TilePlanTests.atlas) == .invalidOverlayTile(layer: 1, at: LatticePoint(i: 1, j: 1), .regionTrimmed))
        }
        // A texture nobody loaded is the frame's refusal, as for any fill.
        let absent = Tile(at: LatticePoint(i: 2, j: 1), fill: .texture("absent"))
        #expect(Layers.failure(FrameDescription(projection: projection, overlayLayers: [try Layers.snapshot([absent])])) == .missingTexture("absent"))
        // The ground is drawn first: its faulty tile is the one named, loose or of a layer.
        var bad = TilePlanTests.tile(0, 0)
        bad.dim = .nan
        let faulty = try Layers.snapshot([fills[0]])
        #expect(Layers.failure(FrameDescription(projection: projection, tiles: [plain, bad], overlayLayers: [faulty]), table: TilePlanTests.atlas)
            == .invalidTile(index: 1, .valueNotFinite("dim")))
        #expect(Layers.failure(FrameDescription(projection: projection, tileLayers: [faulty], overlayLayers: [faulty]), table: TilePlanTests.atlas)
            == .invalidLayerTile(layer: 0, at: LatticePoint(i: 1, j: 1), .regionTrimmed))
        #expect(EngineError.invalidOverlayTile(layer: 2, at: LatticePoint(i: 3, j: -4), .regionTrimmed).description
            == "tile (3, -4) of overlay layer 2: a tile's fill cannot be a trimmed region")
    }

    @Test func `E-LAYER-8 over a sound ground a faulty overlay tile is named by its own layer and lattice point`() throws {
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 128, y: 60))
        let cut = Quad.Fill.region("atlas", "cut", .linear)
        // A sound ground of three places: a layer of two visible tiles and one loose tile.
        let ground = try Layers.snapshot([TilePlanTests.tile(0, 0, 1), TilePlanTests.tile(1, 0, 2)])
        let loose = TilePlanTests.tile(2, 0, 3)
        // Two overlay layers; the second holds six tiles, the faulty one its second as walked.
        let first = try Layers.snapshot([Self.tile(0, 0, Self.valid), Self.tile(1, 0, Self.blocked)])
        let at = LatticePoint(i: 1, j: 1)
        let others = [(0, 0), (2, 1), (3, 1), (0, 2), (1, 2)].map { Self.tile($0.0, $0.1, Self.outOfRange) }
        func frame(_ tile: Tile, ground: [TileLayer.Snapshot], loose: [Tile]) throws -> FrameDescription {
            FrameDescription(
                projection: projection, tiles: loose, tileLayers: ground, overlayLayers: [first, try Layers.snapshot(others + [tile])])
        }
        // With a sound tile there every tile is in view and drawn: three grounds, two and six overlay tiles.
        let sound = try Layers.plan(try frame(Self.tile(1, 1, Self.valid), ground: [ground], loose: [loose]), table: TilePlanTests.atlas, recording: true)
        #expect(sound.draws.count == 3 + 2 + 6 && sound.trace?.layerTiles.count == 2 && sound.trace?.tiles.count == 1)
        #expect(sound.trace?.overlayTiles.map(\.layer) == [0, 0, 1, 1, 1, 1, 1, 1] && sound.trace?.overlayTiles[3].tile.at == at)
        // A trimmed region as the fill, as the crossfade target and as the overlay of that overlay tile.
        let faulty: [Tile] = [
            Tile(at: at, fill: cut),
            Tile(at: at, fill: .color(Self.valid), crossfade: Tile.Crossfade(to: cut, progress: 0.5)),
            Tile(at: at, fill: .color(Self.valid), overlay: cut),
        ]
        for tile in faulty {
            // The overlay tile's place in the walk lies past the ground's three: it is named by its overlay
            // layer and its own lattice point, whatever ground lies under it.
            let grounds: [([TileLayer.Snapshot], [Tile])] = [([ground], [loose]), ([ground], []), ([], [loose])]
            for (layers, tiles) in grounds {
                #expect(Layers.failure(try frame(tile, ground: layers, loose: tiles), table: TilePlanTests.atlas)
                    == .invalidOverlayTile(layer: 1, at: at, .regionTrimmed), "\(layers.count) layers, \(tiles.count) loose")
            }
            // A ground tile whose own overlay is the trimmed region is drawn before any overlay layer: it is
            // the one named, loose by its index and of a layer by its layer and lattice point.
            var carrying = TilePlanTests.tile(3, 0, 4)
            carrying.overlay = cut
            #expect(Layers.failure(try frame(tile, ground: [ground], loose: [loose, carrying]), table: TilePlanTests.atlas)
                == .invalidTile(index: 1, .regionTrimmed))
            let carried = try Layers.snapshot([TilePlanTests.tile(0, 1, 5), carrying])
            #expect(Layers.failure(try frame(tile, ground: [ground, carried], loose: [loose]), table: TilePlanTests.atlas)
                == .invalidLayerTile(layer: 1, at: LatticePoint(i: 3, j: 0), .regionTrimmed))
        }
    }

    @Test func `E-LAYER-8 overlay layers on a frame without a usable projection are refused`() throws {
        let tiles = [Self.tile(5, 3, Self.valid), Self.tile(2, 3, Self.blocked), Self.tile(9, 7, Self.valid)]
        let layer = try Layers.snapshot(tiles), empty = try Layers.snapshot([])
        let first = LatticePoint(i: 2, j: 3)
        #expect(Layers.failure(FrameDescription(overlayLayers: [empty, layer])) == .invalidOverlayTile(layer: 1, at: first, .withoutProjection))
        let triangle = try GridProjection(
            i: WorldVector(x: 32, y: 0), j: WorldVector(x: 0, y: 32), outline: [LatticePoint(i: 0, j: 0), LatticePoint(i: 1, j: 0), LatticePoint(i: 0, j: 1)])
        #expect(Layers.failure(FrameDescription(projection: triangle, overlayLayers: [layer])) == .invalidOverlayTile(layer: 0, at: first, .outlineNotQuadrilateral(vertices: 3)))
        let crossed = try GridProjection(
            i: WorldVector(x: 32, y: 0), j: WorldVector(x: 0, y: 32),
            outline: [LatticePoint(i: 0, j: 0), LatticePoint(i: 1, j: 1), LatticePoint(i: 1, j: 0), LatticePoint(i: 0, j: 1)])
        #expect(Layers.failure(FrameDescription(projection: crossed, overlayLayers: [layer])) == .invalidOverlayTile(layer: 0, at: first, .outlineNotConvex))
        // Empty overlay layers need no projection.
        #expect(Layers.failure(FrameDescription(overlayLayers: [empty, empty])) == nil)
        // The ground is asked first: loose tiles and ground layers are named as they always were.
        #expect(Layers.failure(FrameDescription(tiles: tiles, overlayLayers: [layer])) == .invalidTile(index: 0, .withoutProjection))
        #expect(Layers.failure(FrameDescription(projection: triangle, tiles: tiles, overlayLayers: [layer])) == .invalidTile(index: 0, .outlineNotQuadrilateral(vertices: 3)))
        #expect(Layers.failure(FrameDescription(projection: crossed, tiles: tiles, overlayLayers: [layer])) == .invalidTile(index: 0, .outlineNotConvex))
        #expect(Layers.failure(FrameDescription(tileLayers: [layer], overlayLayers: [layer])) == .invalidLayerTile(layer: 0, at: first, .withoutProjection))
    }

    @Test func `E-LAYER-8 a frame with overlay layers has a scene file and a report`() throws {
        let projection = try CorpusProjection.orthogonal.grid()
        let overlaid = FrameDescription(projection: projection, overlayLayers: [try Layers.snapshot([Self.tile(0, 0, Self.valid)])])
        let list = DrawList(plan: try Layers.plan(overlaid, recording: true), frame: overlaid)
        // The report lists the overlay tile by its overlay layer and lattice point (version 4, HE-146).
        let report = IntendedReport(list, target: Layers.target)
        #expect(report.drawables.map(\.id) == ["overlay:0:0,0"] && report.tileLayers.isEmpty)
        #expect(report.overlayLayers == [IntendedReport.LayerCulling(tiles: 1, listed: 1)])
        #expect(report.drawables[0].layers.map(\.fill) == [.color(Self.valid)] && report.drawables[0].grid == GridPoint(i: 0, j: 0, h: 0))
        // The scene file holds the layer (version 11, E-SER-5): the frame comes back with a new layer of the same
        // tile, as an overlay and not as ground, and plans the same draws.
        let scene = SceneFile(views: [SceneView(name: "main", target: Layers.target, frame: overlaid)])
        let read = try SceneFile(data: try scene.encoded()).views[0].frame
        #expect(read.tileLayers.isEmpty && read.overlayLayers.count == 1 && read.overlayLayers != overlaid.overlayLayers)
        #expect(read.overlayLayers[0].tileCount == 1 && read.overlayLayers[0].tile(at: LatticePoint(i: 0, j: 0)) == Self.tile(0, 0, Self.valid))
        #expect(Layers.same(try Layers.plan(read), try Layers.plan(overlaid)))
        // An empty layer too: the file comes back with it.
        let empty = SceneFile(views: [SceneView(name: "main", target: Layers.target, frame: FrameDescription(overlayLayers: [try Layers.snapshot([])]))])
        let bare = try SceneFile(data: try empty.encoded()).views[0].frame
        #expect(bare.overlayLayers.count == 1 && bare.overlayLayers[0].tileCount == 0 && bare.tileLayers.isEmpty)
    }

    @Test func `E-LAYER-8 an overlay tile's crossfade, overlay, dim, desaturate and level`() throws {
        for kind in CorpusProjection.allCases {
            let projection = try kind.grid(origin: WorldPoint(x: 100, y: 80))
            let at = LatticePoint(i: 1, j: 2)
            var tile = Tile(
                at: at, fill: .color(Self.valid), crossfade: Tile.Crossfade(to: .color(Self.blocked), progress: 0.25),
                overlay: .color(Self.outOfRange), desaturate: 0.3, dim: 0.5, level: 2, cliff: .texture(Layers.atlas))
            let frame = FrameDescription(projection: projection, overlayLayers: [try Layers.snapshot([tile])])
            let plan = try Layers.plan(frame, recording: true)
            // The fill, the target at its progress, the overlay: three blended draws on the top at level 2.
            let shading = FramePlan.shading(of: tile)
            var fading = shading
            fading.multiplier *= 0.25
            #expect(plan.draws == [
                FramePlan.Draw(source: .color(Self.valid), blend: .premultipliedOver, shading: shading),
                FramePlan.Draw(source: .color(Self.blocked), blend: .premultipliedOver, shading: fading),
                FramePlan.Draw(source: .color(Self.outOfRange), blend: .premultipliedOver, shading: shading),
            ], "\(kind)")
            #expect(shading.desaturate == 0.3 && shading.multiplier == SIMD4(0.5, 0.5, 0.5, 1))
            let top = FramePlan.corners(of: at, on: projection, level: 2)
            for place in plan.places {
                #expect(TilePlanTests.around(place) == [top.first, top.second, top.third, top.fourth] && place.boxed, "\(kind)")
            }
            #expect(top != FramePlan.corners(of: at, on: projection, level: 0))
            #expect(plan.batches.count == 1 && plan.batches[0].stage == .solid)
            // The cliff's art draws nothing and is in use: one lookup of its id, its slot marked.
            let slot = try #require(Layers.table.index[Layers.atlas])
            #expect(plan.stats.idLookups == 1 && plan.stats.regionLookups == 0 && plan.used.contains(slot))
            #expect(plan.trace?.overlayTiles == [
                FramePlan.Trace.LayerTile(layer: 0, tile: tile, outcomes: (0..<3).map { .drawn(draw: $0, shown: nil, substitute: nil) })
            ])
            // What it blends is what the same tile blends as ground, draw for draw. The raised loose tile's frame
            // also carries corner depths, which an overlay-only frame, with no ground to test against, has not.
            tile.cliff = nil
            let loose = try Layers.plan(FrameDescription(projection: projection, tiles: [tile]))
            #expect(loose.depthRange != nil && plan.depthRange == nil && plan.places.allSatisfy { $0.depth == nil })
            #expect(Array(loose.draws.dropFirst()) == Array(plan.draws.dropFirst()) && ElevationPlanTests.positions(Array(loose.places.dropFirst())) == Array(plan.places.dropFirst()))
            // At progress 0 the target is absent, and without a cliff nothing is looked up.
            tile.crossfade?.progress = 0
            let still = FrameDescription(projection: projection, overlayLayers: [try Layers.snapshot([tile])])
            let rested = try Layers.plan(still, recording: true)
            #expect(rested.draws.count == 2 && rested.stats.idLookups == 0)
            #expect(rested.trace?.overlayTiles.first?.outcomes == [
                .drawn(draw: 0, shown: nil, substitute: nil), .absent(.faded), .drawn(draw: 1, shown: nil, substitute: nil),
            ])
        }
    }

    @Test func `E-LAYER-8 overlay tiles are culled as layer tiles are`() throws {
        for raised in [false, true] {
            let snapshot = try Layers.snapshot(Layers.map(raised: raised))
            for kind in CorpusProjection.allCases {
                let projection = try kind.grid(origin: WorldPoint(x: 30, y: -40))
                let camera = try Layers.camera(kind)
                let frame = FrameDescription(projection: projection, overlayLayers: [snapshot], camera: camera)
                let plan = try Layers.plan(frame, recording: true)
                // E-GRID-4's range, padded by the layer's own highest level, row by row.
                let shown = try Layers.visible(snapshot, projection, camera)
                #expect(shown.count > 50 && shown.count < 1600, "\(kind): \(shown.count)")
                #expect(plan.trace?.overlayTiles.map(\.tile) == shown, "\(kind) raised \(raised)")
                #expect(plan.trace?.layerTiles == [] && plan.draws.allSatisfy { $0.blend == .premultipliedOver })
                // The draw-everything reference walks every tile of an overlay layer too.
                var everything = RenderOptions()
                everything.controls.layerCulling = false
                #expect(try Layers.plan(frame, options: everything, recording: true).trace?.overlayTiles.count == 1600)
            }
        }
        let projection = try CorpusProjection.diamond48x28.grid()
        // A camera that shows nothing of the layer: no draw. One tile in view: one draw.
        let small = try Layers.snapshot((0..<64).map { Self.tile($0 % 8, $0 / 8, TilePlanTests.color($0)) })
        let away = try Camera(translation: ViewPoint(x: 5000, y: 5000))
        let nothing = try Layers.plan(FrameDescription(projection: projection, overlayLayers: [small], camera: away), recording: true)
        #expect(nothing.draws.isEmpty && nothing.batches.isEmpty && nothing.trace?.overlayTiles == [])
        let one = try Layers.plan(FrameDescription(projection: try CorpusProjection.orthogonal.grid(), overlayLayers: [try Layers.snapshot([Self.tile(0, 0, Self.valid)])]))
        #expect(one.draws.count == 1 && one.batches.count == 1)
        // A full layer in view: every tile, once.
        let middle = projection.worldPoint(of: GridPoint(i: 4, j: 4))
        let wide = try Camera(scale: 0.4, translation: ViewPoint(x: 128 - middle.x * 0.4, y: 96 - middle.y * 0.4))
        #expect(TilePlanTests.numbers(try Layers.plan(FrameDescription(projection: projection, overlayLayers: [small], camera: wide))) == Array(0..<64))
    }

    @Test func `E-LAYER-8 the draw list names an overlay tile and the tile query does not`() throws {
        let projection = try GridProjection.orthogonal(cell: 16)
        let ground = (0..<9).map { TilePlanTests.tile($0 % 3, $0 / 3, $0) }
        // Two overlay tiles over the ground and one beside it, in two layers.
        let first = try Layers.snapshot([Self.tile(1, 1, Self.valid), Self.tile(6, 1, Self.blocked)])
        let second = try Layers.snapshot([Self.tile(2, 0, Self.blocked)])
        let quad = Quad(x: 200, y: 100, width: 8, height: 8, color: .red)
        let frame = FrameDescription(quads: [quad], projection: projection, tiles: ground, overlayLayers: [first, second])
        let plan = try Layers.plan(frame, recording: true)
        let list = DrawList(plan: plan, frame: frame)
        #expect(list.drawables.map(\.source) == (0..<9).map { DrawList.Source.tile($0) } + [
            .overlayTile(layer: 0, at: LatticePoint(i: 1, j: 1)), .overlayTile(layer: 0, at: LatticePoint(i: 6, j: 1)),
            .overlayTile(layer: 1, at: LatticePoint(i: 2, j: 0)), .quad(0),
        ])
        // Every draw has its drawable: grounds, the quad, then the three overlay tiles.
        #expect(list.mapIDs == Array(1...9) + [13, 10, 11, 12])
        let overlay = list.drawables[9]
        #expect(overlay.layers.count == 1 && overlay.layers[0].fill == .color(Self.valid) && overlay.layers[0].outcome == .drawn(draw: 10, substitute: nil))
        #expect(overlay.grid == GridPoint(i: 1, j: 1, h: 0) && overlay.mode == .plain)
        #expect(list.draws[10].blend == .premultipliedOver && list.draws[10].color == Self.valid)
        // The tile query answers for the ground: under an overlay the ground tile, beside the ground nothing.
        #expect(plan.picking.tile(at: ViewPoint(x: 24, y: 24)) == PickedTile(at: LatticePoint(i: 1, j: 1), level: 0, layer: nil))
        #expect(plan.picking.tile(at: ViewPoint(x: 104, y: 24)) == nil)
        var bare = frame
        bare.tiles = []
        #expect(try Layers.plan(bare).picking.tile(at: ViewPoint(x: 24, y: 24)) == nil)
        // Without a recording the plan keeps no trace of them.
        #expect(try Layers.plan(frame).trace == nil)
    }

    // MARK: E-LAYER-9

    @Test func `E-LAYER-9 the plan draws grounds, opaque quads, tile blends, overlay layers in list order, then blended quads and sprites`() throws {
        let projection = try GridProjection.orthogonal(cell: 16)
        let color = TilePlanTests.color
        let ground = try Layers.snapshot([TilePlanTests.tile(0, 0, 100), TilePlanTests.tile(1, 0, 101)])
        var loose = TilePlanTests.tile(2, 0, 200)
        loose.overlay = .color(color(250))
        let opaque = Quad(x: 0, y: 0, width: 4, height: 4, color: color(300))
        let blended = Quad(x: 0, y: 0, width: 4, height: 4, color: color(700), blend: .premultipliedOver)
        // The first overlay layer's tiles are set out of order: a layer is walked row by row.
        let a = try Layers.snapshot([Self.tile(1, 0, color(401)), Self.tile(0, 0, color(400))])
        let b = try Layers.snapshot([Self.tile(0, 0, color(500))]), c = try Layers.snapshot([Self.tile(5, 5, color(600))])
        let sprite = GridPlanTests.sprite(800, rect: PixelRect(x: 10, y: 10, width: 8, height: 8))
        var frame = FrameDescription(
            quads: [opaque, blended], sprites: [sprite], projection: projection, tiles: [loose], tileLayers: [ground], overlayLayers: [a, b, c])
        let plan = try Layers.plan(frame)
        #expect(TilePlanTests.numbers(plan) == [100, 101, 200, 300, 250, 400, 401, 500, 600, 700, 800])
        #expect(plan.draws.prefix(4).allSatisfy { $0.blend == .opaque } && plan.draws.dropFirst(4).allSatisfy { $0.blend == .premultipliedOver })
        #expect(plan.batches.count == 2 && plan.batches[1].draws == 4..<11)
        // The other list order is the other draw order.
        frame.overlayLayers = [c, b, a]
        #expect(TilePlanTests.numbers(try Layers.plan(frame)) == [100, 101, 200, 300, 250, 600, 500, 400, 401, 700, 800])
        // Without a blended quad the overlay layers still follow the last opaque quad and precede the sprite.
        frame.overlayLayers = [a, b, c]
        frame.quads = [opaque]
        #expect(TilePlanTests.numbers(try Layers.plan(frame)) == [100, 101, 200, 300, 250, 400, 401, 500, 600, 800])
        // Without any ground they follow the opaque quad; alone, they are the frame.
        frame.tiles = []
        frame.tileLayers = []
        #expect(TilePlanTests.numbers(try Layers.plan(frame)) == [300, 400, 401, 500, 600, 800])
        frame.quads = [blended]
        #expect(TilePlanTests.numbers(try Layers.plan(frame)) == [400, 401, 500, 600, 700, 800])
        frame.quads = []
        frame.sprites = []
        let alone = try Layers.plan(frame)
        #expect(TilePlanTests.numbers(alone) == [400, 401, 500, 600] && alone.batches.count == 1)
    }

    @Test func `E-LAYER-9 of faulty tiles in two overlay layers the first drawn is named`() throws {
        let projection = try CorpusProjection.diamond48x28.grid()
        let cut = Quad.Fill.region("atlas", "cut", .linear)
        let first = try Layers.snapshot([Tile(at: LatticePoint(i: 1, j: 1), fill: cut)])
        let second = try Layers.snapshot([Tile(at: LatticePoint(i: 0, j: 0), fill: cut), Tile(at: LatticePoint(i: 2, j: 0), fill: cut)])
        func failure(_ layers: [TileLayer.Snapshot]) -> EngineError? {
            Layers.failure(FrameDescription(projection: projection, overlayLayers: layers), table: TilePlanTests.atlas)
        }
        #expect(failure([first, second]) == .invalidOverlayTile(layer: 0, at: LatticePoint(i: 1, j: 1), .regionTrimmed))
        // In the other order the second layer is drawn first, and of its tiles the first walked.
        #expect(failure([second, first]) == .invalidOverlayTile(layer: 0, at: LatticePoint(i: 0, j: 0), .regionTrimmed))
        // An empty layer before them is a place in the list all the same.
        #expect(failure([try Layers.snapshot([]), second, first]) == .invalidOverlayTile(layer: 1, at: LatticePoint(i: 0, j: 0), .regionTrimmed))
        // A sound layer first: the faulty tile of the last layer is named by that layer.
        let sound = try Layers.snapshot([Self.tile(0, 0, Self.valid), Self.tile(1, 0, Self.valid)])
        #expect(failure([sound, sound, first]) == .invalidOverlayTile(layer: 2, at: LatticePoint(i: 1, j: 1), .regionTrimmed))
        // A ground tile's fault wins over both: the ground is drawn before any overlay layer.
        let bad = Tile(at: LatticePoint(i: 3, j: 0), fill: cut)
        let grounded = FrameDescription(projection: projection, tiles: [TilePlanTests.tile(0, 0), bad], overlayLayers: [first, second])
        #expect(Layers.failure(grounded, table: TilePlanTests.atlas) == .invalidTile(index: 1, .regionTrimmed))
        // Under a sound ground the first faulty overlay tile is still the one named.
        let under = FrameDescription(projection: projection, tiles: [TilePlanTests.tile(0, 0)], tileLayers: [sound], overlayLayers: [sound, second, first])
        #expect(Layers.failure(under, table: TilePlanTests.atlas) == .invalidOverlayTile(layer: 1, at: LatticePoint(i: 0, j: 0), .regionTrimmed))
    }

    @Test func `E-LAYER-9 one layer, the same snapshot twice, an empty layer between two`() throws {
        let projection = try GridProjection.orthogonal(cell: 16)
        let color = TilePlanTests.color
        let a = try Layers.snapshot([Self.tile(0, 0, color(1)), Self.tile(1, 0, color(2))])
        let b = try Layers.snapshot([Self.tile(0, 0, color(3))])
        let empty = try Layers.snapshot([])
        func numbers(_ layers: [TileLayer.Snapshot]) throws -> [Int] {
            TilePlanTests.numbers(try Layers.plan(FrameDescription(projection: projection, overlayLayers: layers)))
        }
        #expect(try numbers([a]) == [1, 2])
        // A snapshot listed twice is drawn twice.
        #expect(try numbers([a, a]) == [1, 2, 1, 2])
        #expect(try numbers([a, empty, b]) == [1, 2, 3] && numbers([empty, b, empty, a]) == [3, 1, 2])
        #expect(try numbers([empty]) == [] && numbers([]) == [])
        // The trace names each tile's layer by its place in the list, empty layers counted.
        let plan = try Layers.plan(FrameDescription(projection: projection, overlayLayers: [empty, b, empty, a]), recording: true)
        #expect(plan.trace?.overlayTiles.map(\.layer) == [1, 3, 3])
    }

    @Test func `E-LAYER-9 a raised overlay layer is drawn far to near and a flat one as walked`() throws {
        for kind in [CorpusProjection.diamond48x28, .diamond2to1] {
            let projection = try kind.grid(origin: WorldPoint(x: 128, y: 60))
            var random = SplitMix64(seed: 0x0E42_0009)
            func layer(_ base: Int, raised: Bool) throws -> TileLayer.Snapshot {
                let tiles = (0..<16).map { n -> Tile in
                    var tile = Self.tile(n % 4, n / 4, TilePlanTests.color(base + n))
                    tile.level = raised && n == 10 ? 1 : 0
                    return tile
                }
                // Set in any order: the layer's order is its own.
                return try Layers.snapshot(tiles.shuffled(using: &random))
            }
            let flat = try layer(100, raised: false), raised = try layer(200, raised: true)
            let farToNear = (0..<16).sorted { a, b in
                let da = projection.depth(of: GridPoint(i: Double(a % 4), j: Double(a / 4)))
                let db = projection.depth(of: GridPoint(i: Double(b % 4), j: Double(b / 4)))
                return da != db ? da < db : a < b
            }
            #expect(farToNear != Array(0..<16), "\(kind)")
            let plan = try Layers.plan(FrameDescription(projection: projection, overlayLayers: [raised, flat]))
            #expect(TilePlanTests.numbers(plan) == farToNear.map { 200 + $0 } + (0..<16).map { 100 + $0 }, "\(kind)")
            let other = try Layers.plan(FrameDescription(projection: projection, overlayLayers: [flat, raised]))
            #expect(TilePlanTests.numbers(other) == (0..<16).map { 100 + $0 } + farToNear.map { 200 + $0 }, "\(kind)")
        }
    }

    /// A seeded frame on an orthogonal grid, without overlay layers and with them: ground layers, loose tiles
    /// (some raised, some with what a tile blends), opaque and blended quads, sprites, and one to three overlay
    /// layers of up to six tiles.
    static func randomFrames(_ random: inout SplitMix64) throws -> (without: FrameDescription, with: FrameDescription) {
        let projection = try GridProjection(
            i: WorldVector(x: 16, y: 0), j: WorldVector(x: 0, y: 16), k: WorldVector(x: 0, y: -6), origin: WorldPoint(x: 8.25, y: 30.5))
        var number = 0
        func tile(_ random: inout SplitMix64) -> Tile {
            number += 1
            var tile = TilePlanTests.tile(Int.random(in: 0..<6, using: &random), Int.random(in: 0..<6, using: &random), number)
            if Int.random(in: 0..<3, using: &random) == 0 {
                tile.overlay = .color(RGBA8(0, 0, 40, 128))
            }
            if Int.random(in: 0..<4, using: &random) == 0 {
                tile.crossfade = Tile.Crossfade(to: .color(.blue), progress: Bool.random(using: &random) ? 0.5 : 0)
            }
            if Int.random(in: 0..<5, using: &random) == 0 {
                tile.level = 1
                tile.cliff = .color(Layers.cliffColor)
            }
            return tile
        }
        func tiles(_ count: ClosedRange<Int>, _ random: inout SplitMix64) -> [Tile] {
            (0..<Int.random(in: count, using: &random)).map { _ in tile(&random) }
        }
        var frame = FrameDescription(clearColor: .black, projection: projection, tiles: tiles(0...5, &random))
        if Bool.random(using: &random) {
            frame.tileLayers = [try Layers.snapshot(tiles(0...6, &random))]
        }
        for index in 0..<Int.random(in: 0...4, using: &random) {
            let place = Float(Int.random(in: 0..<200, using: &random))
            // Opaque quads first: the frame's order rule.
            frame.quads.append(Quad(x: place, y: 20, width: 6, height: 6, color: TilePlanTests.color(5000 + index), blend: index < 2 ? .opaque : .premultipliedOver))
        }
        for index in 0..<Int.random(in: 0...2, using: &random) {
            frame.sprites.append(GridPlanTests.sprite(6000 + index, rect: PixelRect(x: Float(20 * index), y: 100, width: 8, height: 8)))
        }
        var with = frame
        for _ in 0..<Int.random(in: 1...3, using: &random) {
            with.overlayLayers.append(try Layers.snapshot(tiles(0...6, &random)))
        }
        return (frame, with)
    }

    @Test func `E-LAYER-9 the order of overlay layers does not depend on what else the frame holds`() throws {
        var random = SplitMix64(seed: 0x0E42_0019)
        var overlaid = 0, between = 0
        for index in 0..<1000 {
            let frame = try Self.randomFrames(&random).with
            let plan = try Layers.plan(frame, recording: true)
            let trace = try #require(plan.trace)
            let run = Self.overlayDraws(plan)
            let all = run.flatMap { $0 }
            guard let start = all.min() else { continue }
            overlaid += 1
            let end = start + all.count
            // One run of draws, all blended.
            #expect(all.sorted() == Array(start..<end) && plan.draws[start..<end].allSatisfy { $0.blend == .premultipliedOver }, "case \(index)")
            // Layer by layer in list order; a flat layer's tiles as walked, row by row.
            for (tile, next) in zip(trace.overlayTiles.indices, trace.overlayTiles.indices.dropFirst()) {
                let (a, b) = (trace.overlayTiles[tile], trace.overlayTiles[next])
                #expect(a.layer <= b.layer, "case \(index)")
                if a.layer < b.layer {
                    #expect((run[tile].max() ?? -1) < (run[next].min() ?? .max), "case \(index)")
                } else if frame.overlayLayers[a.layer].maxLevel == 0 {
                    #expect((a.tile.at.j, a.tile.at.i) < (b.tile.at.j, b.tile.at.i) && (run[tile].max() ?? -1) < (run[next].min() ?? .max), "case \(index)")
                }
            }
            // Before it: every ground, every opaque quad and what the ground's tiles blend. After it: every
            // blended quad and every sprite.
            let grounds = trace.tiles.flatMap(Self.drawn) + trace.layerTiles.flatMap { Self.drawn($0.outcomes) }
            let quads = zip(frame.quads, trace.quads)
            let opaque = quads.filter { $0.0.blend == .opaque }.flatMap { Self.drawn([$0.1]) }
            let after = quads.filter { $0.0.blend != .opaque }.flatMap { Self.drawn([$0.1]) } + trace.sprites.flatMap(Self.drawn)
            #expect((grounds + opaque).allSatisfy { $0 < start } && after.allSatisfy { $0 >= end }, "case \(index)")
            #expect(grounds.count + opaque.count == start && after.count == plan.draws.count - end, "case \(index)")
            if !grounds.isEmpty, !after.isEmpty {
                between += 1
            }
        }
        #expect(overlaid > 900 && between > 500, "\(overlaid) frames with an overlay draw, \(between) between ground and blended content")
    }

    // MARK: E-LAYER-10

    @Test func `E-LAYER-10 the opaque draws of a frame are the same with and without overlay layers`() throws {
        var random = SplitMix64(seed: 0x0E42_0010)
        var overlaid = 0, grounded = 0
        for index in 0..<1000 {
            let frames = try Self.randomFrames(&random)
            let with = try Layers.plan(frames.with, recording: true), without = try Layers.plan(frames.without, recording: true)
            let run = Set(Self.overlayDraws(with).flatMap { $0 })
            // The plan with overlays, less the overlay layers' draws, is the plan without: draw for draw, place for place.
            let kept = with.draws.indices.filter { !run.contains($0) }
            #expect(kept.map { with.draws[$0] } == without.draws && kept.map { with.places[$0] } == without.places, "case \(index)")
            #expect(with.draws.count == without.draws.count + run.count)
            // The ground pass: the same opaque batch, the same tile query, the same sprites' order.
            let opaque = { (plan: FramePlan) in plan.batches.filter { $0.blend == .opaque } }
            #expect(opaque(with) == opaque(without) && with.picking == without.picking && with.sortCycles == without.sortCycles, "case \(index)")
            #expect(with.trace?.tiles.map { $0.count } == without.trace?.tiles.map { $0.count } && with.trace?.layerTiles.map(\.tile) == without.trace?.layerTiles.map(\.tile))
            #expect(without.trace?.overlayTiles == [])
            overlaid += run.isEmpty ? 0 : 1
            grounded += opaque(without).isEmpty ? 0 : 1
        }
        #expect(overlaid > 900 && grounded > 800, "\(overlaid) with an overlay draw, \(grounded) with an opaque batch")
    }

    @Test func `E-LAYER-10 empty and culled overlay layers plan the frame without them`() throws {
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 128, y: 10))
        let layer = TileLayer(bounds: GridBounds(i: 0...63, j: 0...63))
        let new = layer.snapshot()
        try layer.edit(setting: [Self.tile(1, 1, Self.valid)])
        let cleared = try layer.edit(clearing: layer.bounds)
        let far = try Layers.snapshot([Self.tile(900, 900, Self.blocked)])
        let without = FrameDescription(projection: projection, tiles: Array(Layers.map(raised: true).prefix(80)))
        let plain = try Layers.plan(without, recording: true)
        for snapshots in [[new], [cleared], [new, cleared], [far], [new, far, cleared]] {
            var with = without
            with.overlayLayers = snapshots
            #expect(Layers.same(try Layers.plan(with), plain))
            let recorded = try Layers.plan(with, recording: true)
            #expect(recorded.trace == plain.trace && recorded.trace?.overlayTiles == [] && recorded.picking == plain.picking)
        }
        #expect(plain.draws.count > 80)
        // Empty overlay layers alone plan nothing.
        let alone = try Layers.plan(FrameDescription(projection: projection, overlayLayers: [new, cleared]))
        #expect(alone.draws.isEmpty && alone.batches.isEmpty)
    }

    @Test func `E-LAYER-10 moving a highlight rebuilds no ground chunk`() throws {
        let ground = TileLayer(bounds: GridBounds(i: 0...63, j: 0...63))
        try ground.edit(setting: (0..<(64 * 64)).map { TilePlanTests.tile($0 % 64, $0 / 64, $0) })
        let (version, rebuilds) = (ground.snapshot().version, ground.rebuilds)
        #expect(version == 1 && rebuilds == 16)
        let highlight = TileLayer(bounds: ground.bounds)
        // 64x64 tiles of two pixels: the whole map lies in the target.
        let projection = try GridProjection.orthogonal(cell: 2)
        var expected = 0
        for step in 0..<100 {
            // A 2x2 footprint that follows a pointer along a diagonal, valid on even steps: cleared where it was, set where it is.
            let at = step % 62
            let colour = step % 2 == 0 ? Self.valid : Self.blocked
            let cells = [(0, 0), (1, 0), (0, 1), (1, 1)].map { Self.tile(at + $0.0, at + $0.1, colour) }
            let before = Set(highlight.snapshot().chunks)
            let after = try highlight.edit(clearing: highlight.bounds, setting: cells)
            expected += before.union(after.chunks).count
            #expect(after.tileCount == 4 && after.version == step + 1)
            // A frame of both draws the ground and the four cells over it.
            let plan = try Layers.plan(FrameDescription(projection: projection, tileLayers: [ground.snapshot()], overlayLayers: [after]))
            #expect(plan.draws.count == 64 * 64 + 4 && plan.draws.suffix(4).allSatisfy { $0.source == .color(colour) })
        }
        #expect(highlight.rebuilds == expected && expected >= 100 && expected < 400, "\(expected)")
        #expect(ground.rebuilds == rebuilds && ground.snapshot().version == version)
    }

    @Test func `E-LAYER-10 a frame still refuses what it refused with overlay layers beside it`() throws {
        let projection = try CorpusProjection.diamond48x28.grid()
        let overlay = try Layers.snapshot([Self.tile(0, 0, Self.valid), Self.tile(3, 2, Self.blocked)])
        var bad = TilePlanTests.tile(0, 0)
        bad.dim = .nan
        var high = TilePlanTests.tile(1, 0)
        high.level = Tile.maximumLevel + 1
        let trimmed = try Layers.snapshot([Tile(at: LatticePoint(i: 1, j: 1), fill: .region("atlas", "cut", .linear))])
        let quads = [Quad(x: 0, y: 0, width: 4, height: 4, color: .red, blend: .premultipliedOver), Quad(x: 0, y: 0, width: 4, height: 4, color: .red)]
        let frames = [
            FrameDescription(tiles: [bad]), FrameDescription(projection: projection, tiles: [TilePlanTests.tile(0, 0), bad]),
            FrameDescription(projection: projection, tiles: [high]), FrameDescription(projection: projection, tileLayers: [trimmed]),
            FrameDescription(quads: quads, projection: projection), FrameDescription(quads: [Quad(x: .nan, y: 0, width: 4, height: 4, color: .red)], projection: projection),
            FrameDescription(sprites: [GridPlanTests.sprite(1, grid: GridPoint(i: .nan, j: 0))], projection: projection),
        ]
        var refusals = Set<String>()
        for (index, frame) in frames.enumerated() {
            var with = frame
            with.overlayLayers = [overlay]
            let refused = Layers.failure(frame, table: TilePlanTests.atlas)
            #expect(refused != nil && Layers.failure(with, table: TilePlanTests.atlas) == refused, "frame \(index)")
            refusals.insert(refused?.description ?? "")
        }
        #expect(refusals.count == frames.count)
    }

    static func flat(side: Int = 256) throws -> TileLayer.Snapshot {
        try TileLayer(bounds: GridBounds(i: 0...(side - 1), j: 0...(side - 1))).edit(setting: (0..<(side * side)).map { n in
            Self.tile(n % side, n / side, TilePlanTests.color(n % 251))
        })
    }

    @Test func `E-LAYER-10 Perf planning overlay layers allocates per frame and never per tile`() throws {
        let snapshot = try Self.flat()
        let projection = try CorpusProjection.diamond48x28.grid()
        func frame(budget: Int) throws -> FrameDescription {
            let minimum = try projection.minimumScale(visibleTileBudget: budget, viewWidth: 320, viewHeight: 240)
            let centre = projection.worldPoint(of: GridPoint(i: 128, j: 128))
            let camera = try Camera(scale: minimum, translation: ViewPoint(x: 160 - centre.x * minimum, y: 120 - centre.y * minimum))
            return FrameDescription(projection: projection, overlayLayers: [snapshot, snapshot], camera: camera)
        }
        let (fewer, more) = (try frame(budget: 1000), try frame(budget: 4000))
        func shown(_ frame: FrameDescription) throws -> Int {
            try Layers.plan(frame, target: Layers.cullTarget).draws.count
        }
        let (shownFew, shownMany) = (try shown(fewer), try shown(more))
        #expect(shownFew > 800 && shownFew <= 2000 && shownMany > 4000 && shownMany <= 8000, "\(shownFew) and \(shownMany)")
        func allocations(_ frame: FrameDescription) throws -> Int {
            let measured = try AllocationCounter.count { _ = try Layers.plan(frame, target: Layers.cullTarget) }
            return try #require(measured, "this runtime has no allocation hook")
        }
        _ = try allocations(fewer)
        let small = try allocations(fewer), large = try allocations(more)
        // The overlay tiles and their draws are reserved per frame: not one allocation more for four times the tiles.
        #expect(large == small, "\(large) for \(shownMany) overlay draws, \(small) for \(shownFew)")
        print("PERF plan.allocations_overlay_frame_more_visible_tiles \(large - small) allocations count")
    }

    // MARK: E-LAYER-7

    static let ipad = RenderTarget(width: 810, height: 1080)

    /// A camera at `scale` over the iPad view with a seeded grid point near the middle of a 256x256 map at its centre.
    static func ipadCamera(_ projection: GridProjection, scale: Double, _ random: inout SplitMix64) throws -> Camera {
        let centre = projection.worldPoint(of: GridPoint(i: Double.random(in: 108...148, using: &random), j: Double.random(in: 108...148, using: &random)))
        return try Camera(scale: scale, translation: ViewPoint(x: 405 - centre.x * scale, y: 540 - centre.y * scale))
    }

    @Test func `E-LAYER-7 two full overlay layers at the minimum zoom are at most 8000 instances beside 4000 ground tiles`() throws {
        let snapshot = try Self.flat()
        var random = SplitMix64(seed: 0x0E42_0007)
        for kind in CorpusProjection.allCases {
            let projection = try kind.grid()
            let minimum = try projection.minimumScale(visibleTileBudget: 4000, viewWidth: 810, viewHeight: 1080)
            for pan in 0..<6 {
                let camera = try Self.ipadCamera(projection, scale: minimum, &random)
                let frame = FrameDescription(projection: projection, tileLayers: [snapshot], overlayLayers: [snapshot, snapshot], camera: camera)
                let plan = try Layers.plan(frame, recording: true, target: Self.ipad)
                let ground = plan.trace?.layerTiles.count ?? 0, overlay = plan.trace?.overlayTiles.count ?? 0
                #expect(ground > 1500 && ground <= 4000, "\(kind) pan \(pan): \(ground)")
                // Full coverage: each overlay layer shows the ground's tiles and no more.
                #expect(overlay == 2 * ground && overlay <= 8000, "\(kind) pan \(pan): \(overlay)")
                #expect(plan.draws.count == ground + overlay && plan.batches.count == 2)
                #expect(plan.batches[0].draws.count == ground && plan.batches[1].draws.count == overlay)
            }
        }
    }

    @Test func `E-LAYER-7 a flat overlay is culled by its own height and a third layer is drawn`() throws {
        let terraced = try Layers.terraced(), flat = try Self.flat()
        var random = SplitMix64(seed: 0x0E42_0017)
        let projection = try CorpusProjection.diamond48x28.grid()
        let padded = GridPadding(maxHeight: 3)
        let minimum = try projection.minimumScale(visibleTileBudget: 4000, viewWidth: 810, viewHeight: 1080, padding: padded)
        for pan in 0..<4 {
            let camera = try Self.ipadCamera(projection, scale: minimum, &random)
            let frame = FrameDescription(projection: projection, tileLayers: [terraced], overlayLayers: [flat, flat, flat], camera: camera)
            let plan = try Layers.plan(frame, recording: true, target: Self.ipad)
            let rect = Layers.rect(camera, Self.ipad)
            let ground = try projection.visibleTiles(in: rect, padding: padded, within: terraced.bounds).count
            let level = try projection.visibleTiles(in: rect, padding: .none, within: flat.bounds).count
            #expect(plan.trace?.layerTiles.count == ground && ground <= 4000 && ground > 1500, "pan \(pan): \(ground)")
            // The ground is padded by its three levels, a flat overlay by none: fewer tiles, and three layers of them.
            #expect(plan.trace?.overlayTiles.count == 3 * level && level < ground && level > 1000, "pan \(pan): \(level)")
        }
    }

    @Test func `Perf E-LAYER-7 overlay instances at the minimum zoom on the iPad (9th gen)`() throws {
        // The most overlay instances 40 seeded pans of the 810x1080 view draw at its minimum zoom on the 48x28
        // diamond, with two overlay layers at full coverage over a ground layer.
        let snapshot = try Self.flat()
        var random = SplitMix64(seed: 0x0E42_0107)
        let projection = try CorpusProjection.diamond48x28.grid()
        let minimum = try projection.minimumScale(visibleTileBudget: 4000, viewWidth: 810, viewHeight: 1080)
        var worst = 0, batches = 0
        for _ in 0..<40 {
            let camera = try Self.ipadCamera(projection, scale: minimum, &random)
            let frame = FrameDescription(projection: projection, tileLayers: [snapshot], overlayLayers: [snapshot, snapshot], camera: camera)
            let plan = try Layers.plan(frame, target: Self.ipad)
            worst = max(worst, plan.batches.last?.draws.count ?? 0)
            batches = max(batches, plan.batches.count)
        }
        print("PERF layer.overlay_instances_min_zoom_ipad \(worst) instances count")
        print("PERF draws.ground_and_two_overlay_layers \(batches) draws count")
        #expect(worst <= 8000 && worst > 4000 && batches == 2)
    }
}
