import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// Frame report version 4 (HE-146) with no device: a layered frame is reported (E-RPT-10), the consumer's hit is in
/// the report and `pick` answers through `Picking` (E-RPT-11), a frame's camera and a drawable's space are in it and
/// `pick` takes view points (E-RPT-12), and the reader's versions (E-RPT-1) and the layered twin (E-RPT-3).
@Suite struct ReportLayerTests {
    typealias Layers = LayerPlanTests
    typealias Ran = ReportToolTests.Ran

    static let target = ReportFixtures.target

    /// The intended half of `frame` with no device and no texture.
    static func report(
        _ frame: FrameDescription, options: RenderOptions = RenderOptions(), target: RenderTarget = target
    ) throws -> FrameReport {
        try ReportFixtures.report(frame, options: options, target: target, TextureLibrary.described())
    }

    static func tile(_ i: Int, _ j: Int, _ color: RGBA8 = .red) -> Tile {
        Tile(at: LatticePoint(i: i, j: j), fill: .color(color))
    }

    /// Encode, validate, decode, encode: the same report and the same bytes.
    static func roundTrip(_ report: FrameReport, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let bytes = try report.encoded()
        try ReportSchema.validate(bytes)
        let read = try FrameReport(data: bytes)
        #expect(read == report, sourceLocation: sourceLocation)
        #expect(try read.encoded() == bytes, sourceLocation: sourceLocation)
    }

    /// Why the reader refuses `document`, as `path: reason`; nil when it reads.
    static func refusal(_ document: Data) -> String? {
        do {
            _ = try FrameReport(data: document)
            return nil
        } catch HarnessError.invalidReport(let path, let reason) {
            return "\(path): \(reason)"
        } catch {
            return "\(error)"
        }
    }

    /// Why the schema of `version` refuses `document`; nil when it conforms.
    static func schemaRefusal(_ document: Data, version: Int = FrameReport.version) -> String? {
        do {
            try ReportSchema.validate(document, as: .report, schema: try ReportSchema.parse(try ReportSchema.data(version: version)))
            return nil
        } catch HarnessError.invalidReport(let path, let reason) {
            return "\(path): \(reason)"
        } catch {
            return "\(error)"
        }
    }

    /// A ground layer of two tiles, one loose tile, two overlay layers of one and two tiles and a quad, on the
    /// orthogonal grid.
    static func mixed() throws -> FrameDescription {
        FrameDescription(
            quads: [Quad(x: 70, y: 40, width: 8, height: 8, color: .blue)], projection: try CorpusProjection.orthogonal.grid(),
            tiles: [Self.tile(2, 0, .green)], tileLayers: [try Layers.snapshot([Self.tile(0, 0), Self.tile(1, 0)])],
            overlayLayers: [
                try Layers.snapshot([Self.tile(0, 0, OverlayPlanTests.valid)]),
                try Layers.snapshot([Self.tile(0, 1, OverlayPlanTests.blocked), Self.tile(1, 0, OverlayPlanTests.blocked)]),
            ])
    }

    // MARK: E-RPT-10

    @Test func `E-RPT-10 a layered frame lists its layer tiles as tiles`() throws {
        let projection = try CorpusProjection.orthogonal.grid()
        var dimmed = Self.tile(1, 0, .green)
        dimmed.dim = 0.5
        let tiles = [Self.tile(0, 0), dimmed]
        let layered = try Self.report(FrameDescription(projection: projection, tileLayers: [try Layers.snapshot(tiles)]))
        let loose = try Self.report(FrameDescription(projection: projection, tiles: tiles))
        #expect(layered.intended.drawables.map(\.id) == ["layer:0:0,0", "layer:0:1,0"] && loose.intended.drawables.map(\.id) == ["tile:0", "tile:1"])
        // In the fields a tile has, with the values the same tiles loose have, and in draw order.
        #expect(layered.intended.drawables.map(\.mapId) == [1, 2])
        for (layer, tile) in zip(layered.intended.drawables, loose.intended.drawables) {
            #expect(layer.grid == tile.grid && layer.rect == tile.rect && layer.layers == tile.layers && layer.mode == tile.mode)
            #expect(layer.bounds == tile.bounds && layer.culledReason == tile.culledReason && layer.hit == nil && layer.space == .world)
        }
        #expect(layered.intended.drawables[1].mode == .desaturated(amount: 0, dim: 0.5) && layered.intended.batches == loose.intended.batches)
        #expect(layered.intended.tileLayers == [IntendedReport.LayerCulling(tiles: 2, listed: 2)] && layered.intended.overlayLayers.isEmpty)
        #expect(loose.intended.tileLayers.isEmpty && layered.intended.tileLayers[0].culled == 0)
        try Self.roundTrip(layered)
        guard case .object(let root) = try SceneJSON.parse([UInt8](try layered.encoded())), case .object(let intended)? = root["intended"] else {
            Issue.record("not a report")
            return
        }
        #expect(intended["tileLayers"] == .array([.object(["tiles": .int(2), "listed": .int(2), "culled": .int(0)])]))
        #expect(intended["overlayLayers"] == .array([]))
    }

    @Test func `E-RPT-10 an overlay tile is listed as overlay after the loose tiles`() throws {
        let report = try Self.report(try Self.mixed())
        let drawables = report.intended.drawables
        #expect(drawables.map(\.id) == [
            "layer:0:0,0", "layer:0:1,0", "tile:0", "overlay:0:0,0", "overlay:1:1,0", "overlay:1:0,1", "quad:0",
        ])
        #expect(report.intended.overlayLayers == [IntendedReport.LayerCulling(tiles: 1, listed: 1), IntendedReport.LayerCulling(tiles: 2, listed: 2)])
        #expect(report.intended.tileLayers == [IntendedReport.LayerCulling(tiles: 2, listed: 2)])
        // An overlay tile is its fill, blended, on its lattice point.
        #expect(drawables[3].layers.map(\.fill) == [.color(OverlayPlanTests.valid)] && drawables[3].grid == GridPoint(i: 0, j: 0, h: 0))
        #expect(drawables[3].layers[0].draw?.blend == .premultipliedOver && drawables[0].layers[0].draw?.blend == .opaque)
        #expect(drawables[4].rect == drawables[1].rect && drawables.allSatisfy { !$0.culled })
        try Self.roundTrip(report)
    }

    @Test func `E-RPT-10 each layer says its tiles listed and culled`() throws {
        let projection = try CorpusProjection.orthogonal.grid()
        let tiles = (0..<100).map { Self.tile($0 % 10, $0 / 10) }
        let ground = try Layers.snapshot(tiles), overlay = try Layers.snapshot(tiles)
        let report = try Self.report(FrameDescription(projection: projection, tileLayers: [ground], overlayLayers: [overlay]))
        let visible = try Layers.visible(ground, projection, nil, target: Self.target).count
        let counts = report.intended.tileLayers + report.intended.overlayLayers
        #expect(counts == [IntendedReport.LayerCulling(tiles: 100, listed: visible), IntendedReport.LayerCulling(tiles: 100, listed: visible)])
        #expect(visible > 0 && counts[0].culled == 100 - visible && counts[0].culled > 0)
        #expect(report.intended.drawables.filter { $0.id.hasPrefix("layer:0:") }.count == visible)
        #expect(report.intended.drawables.filter { $0.id.hasPrefix("overlay:0:") }.count == visible)
        // Its counts come from its snapshot, not from what is listed.
        #expect(counts[0].tiles == ground.tileCount)
        try Self.roundTrip(report)
    }

    @Test func `E-RPT-10 a report whose layer counts disagree with its drawables is refused`() throws {
        let bytes = try Self.report(try Self.mixed()).encoded()
        func refused(_ path: String, _ change: (SceneJSON?) -> SceneJSON?) throws -> String? {
            Self.refusal(try ReportFixtures.edited(bytes, path, change))
        }
        func counts(_ tiles: Int, _ listed: Int, _ culled: Int) -> SceneJSON {
            .object(["tiles": .int(tiles), "listed": .int(listed), "culled": .int(culled)])
        }
        let ground = "intended/tileLayers/0"
        #expect(try refused("\(ground)/culled") { _ in .int(5) } == "intended.tileLayers[0].culled: expected 0, tiles - listed")
        #expect(try refused("\(ground)/listed") { _ in .int(3) } == "intended.tileLayers[0].listed: 3 is outside 0...2, the layer's tiles")
        #expect(try refused("\(ground)/listed") { _ in .int(-1) } == "intended.tileLayers[0].listed: -1 is outside 0...2, the layer's tiles")
        #expect(try refused("\(ground)/tiles") { _ in .int(-1) } == "intended.tileLayers[0].tiles: -1 is not a count")
        #expect(try refused("\(ground)/tiles") { _ in .number("\(Int.min)") } == "intended.tileLayers[0].tiles: \(Int.min) is not a count")
        #expect(try refused("\(ground)/culled") { _ in nil } == "intended.tileLayers[0].culled: missing")
        #expect(try refused("\(ground)/extra") { _ in .int(0) } == "intended.tileLayers[0].extra: unknown key")
        // Self-consistent counts that are not the drawables'.
        #expect(try refused(ground) { _ in counts(3, 1, 2) } == "intended.tileLayers[0].listed: expected 2, the drawables that name the layer")
        #expect(try refused("intended/overlayLayers/1") { _ in counts(2, 0, 2) } == "intended.overlayLayers[1].listed: expected 2, the drawables that name the layer")
        // The largest counts read: nothing is computed past an Int.
        let largest = try ReportFixtures.edited(bytes, "intended/tileLayers") { _ in .array([counts(2, 2, 0), counts(.max, 0, .max)]) }
        #expect(Self.refusal(largest) == "intended.tileLayers[1].listed: expected 0, the drawables that name the layer" || Self.refusal(largest) == nil)
        #expect(try FrameReport(data: largest).intended.tileLayers[1].culled == .max)
        // A drawable that names a layer past its list.
        #expect(try refused("intended/drawables/0/id") { _ in .string("layer:1:0,0") } == "intended.drawables[0].id: names layer 1 of 1 in tileLayers")
        #expect(try refused("intended/drawables/3/id") { _ in .string("overlay:2:0,0") } == "intended.drawables[3].id: names layer 2 of 2 in overlayLayers")
        #expect(try refused("intended/tileLayers") { _ in .array([]) } == "intended.drawables[0].id: names layer 0 of 0 in tileLayers")
        // A layer tile's id of no form.
        for id in ["layer:0:1", "layer:00:0,0", "layer:-1:0,0", "layer:0:+1,0", "overlay:0:1,2,3", "overlay:0:-0,0", "layer:", "overlay:x:0,0"] {
            #expect(try refused("intended/drawables/0/id") { _ in .string(id) } == "intended.drawables[0].id: expected layer:<n>:<i>,<j> or overlay:<n>:<i>,<j>", "\(id)")
        }
        #expect(try refused("intended/tileLayers") { _ in nil } == "intended.tileLayers: missing")
        // The schema holds the shape: counts from 0, all three keys.
        #expect(Self.schemaRefusal(try ReportFixtures.edited(bytes, "\(ground)/culled") { _ in .int(-1) }) == "intended.tileLayers[0].culled: -1 where minimum is 0")
        #expect(Self.schemaRefusal(try ReportFixtures.edited(bytes, "intended/overlayLayers") { _ in nil }) == "intended.overlayLayers: missing")
        #expect(Self.schemaRefusal(try ReportFixtures.edited(bytes, "\(ground)/listed") { _ in nil }) == "intended.tileLayers[0].listed: missing")
        #expect(Self.schemaRefusal(bytes) == nil && Self.refusal(bytes) == nil)
    }

    @Test func `E-RPT-10 negative control a report listing a culled tile or counting tiles from the visible list fails`() throws {
        let projection = try CorpusProjection.orthogonal.grid()
        let ground = try Layers.snapshot((0..<100).map { Self.tile($0 % 10, $0 / 10) })
        let report = try Self.report(FrameDescription(projection: projection, tileLayers: [ground]))
        let listed = report.intended.tileLayers[0].listed
        #expect(Self.refusal(try report.encoded()) == nil && listed < 100)
        // A culled tile listed beside the walked ones: the counts no longer hold.
        var forged = report
        var extra = report.intended.drawables[listed - 1]
        extra.id = "layer:0:9,9"
        extra.mapId = report.intended.drawables.count + 1
        #expect(!report.intended.drawables.contains { $0.id == extra.id })
        forged.intended.drawables.append(extra)
        #expect(Self.refusal(try forged.encoded()) == "intended.tileLayers[0].listed: expected \(listed + 1), the drawables that name the layer")
        // Counting the tiles from the visible list reads, and is not the snapshot's count: the comparison fails.
        var counted = report
        counted.intended.tileLayers = [IntendedReport.LayerCulling(tiles: listed, listed: listed)]
        #expect(Self.refusal(try counted.encoded()) == nil)
        #expect(counted.intended.tileLayers[0].tiles != ground.tileCount && report.intended.tileLayers[0].tiles == ground.tileCount)
    }

    @Test func `E-RPT-10 with layer culling off nothing is culled`() throws {
        let projection = try CorpusProjection.orthogonal.grid()
        let ground = try Layers.snapshot((0..<100).map { Self.tile($0 % 10, $0 / 10) })
        var options = RenderOptions()
        options.controls.layerCulling = false
        let report = try Self.report(FrameDescription(projection: projection, tileLayers: [ground], overlayLayers: [ground]), options: options)
        #expect(report.intended.tileLayers == [IntendedReport.LayerCulling(tiles: 100, listed: 100)])
        #expect(report.intended.overlayLayers == report.intended.tileLayers && report.intended.tileLayers[0].culled == 0)
        #expect(report.intended.drawables.count == 200)
        try Self.roundTrip(report)
    }

    @Test func `E-RPT-10 an empty layer and a layer wholly off the target`() throws {
        let projection = try CorpusProjection.orthogonal.grid()
        let far = try Layers.snapshot((0..<5).map { Self.tile(100 + $0, 0) })
        let report = try Self.report(FrameDescription(projection: projection, tileLayers: [try Layers.snapshot([]), far], overlayLayers: [far]))
        #expect(report.intended.tileLayers == [IntendedReport.LayerCulling(tiles: 0, listed: 0), IntendedReport.LayerCulling(tiles: 5, listed: 0)])
        #expect(report.intended.overlayLayers == [IntendedReport.LayerCulling(tiles: 5, listed: 0)] && report.intended.overlayLayers[0].culled == 5)
        #expect(report.intended.drawables.isEmpty)
        try Self.roundTrip(report)
    }

    @Test func `E-RPT-10 a ground and an overlay tile at one lattice point have two ids`() throws {
        let projection = try CorpusProjection.orthogonal.grid(origin: WorldPoint(x: 0, y: 64))
        let at = Self.tile(2, -2)
        let report = try Self.report(FrameDescription(projection: projection, tileLayers: [try Layers.snapshot([at])], overlayLayers: [try Layers.snapshot([at])]))
        #expect(report.intended.drawables.map(\.id) == ["layer:0:2,-2", "overlay:0:2,-2"])
        #expect(report.intended.drawables.map(\.grid) == [GridPoint(i: 2, j: -2, h: 0), GridPoint(i: 2, j: -2, h: 0)])
        try Self.roundTrip(report)
        // The far corner of a layer's bounds, walked with culling off.
        var options = RenderOptions()
        options.controls.layerCulling = false
        let corner = try Self.report(FrameDescription(projection: projection, tileLayers: [try Layers.snapshot([Self.tile(4095, 4095), Self.tile(-4096, -4096)])]), options: options)
        #expect(corner.intended.drawables.map(\.id) == ["layer:0:-4096,-4096", "layer:0:4095,4095"])
        try Self.roundTrip(corner)
    }

    @Test func `E-RPT-10 a listed layer tile's culledReason is the geometry test`() throws {
        let projection = try CorpusProjection.orthogonal.grid()
        var options = RenderOptions()
        options.controls.layerCulling = false
        // Walked because culling is off: the tile at (3, 0) begins where the target ends, the one at (0, 0) is on it.
        let report = try Self.report(FrameDescription(projection: projection, tileLayers: [try Layers.snapshot([Self.tile(0, 0), Self.tile(3, 0), Self.tile(50, 50)])]), options: options)
        #expect(report.intended.drawables.map(\.id) == ["layer:0:0,0", "layer:0:3,0", "layer:0:50,50"])
        #expect(report.intended.drawables.map(\.culledReason) == [nil, .offTarget, .offTarget])
        #expect(report.intended.drawables[1].bounds?.minX == Float(Self.target.width))
        #expect(report.intended.tileLayers == [IntendedReport.LayerCulling(tiles: 3, listed: 3)])
        // With culling on, the engine walks the one on the target: what it did not walk is counted, not listed.
        let culled = try Self.report(FrameDescription(projection: projection, tileLayers: [try Layers.snapshot([Self.tile(0, 0), Self.tile(50, 50)])]))
        #expect(culled.intended.drawables.map(\.id) == ["layer:0:0,0"] && culled.intended.tileLayers[0].culled == 1)
    }

    /// The 256x256 terraced layer, levels 0 to 3, every tile listed (culling off): 65,536 layer tiles.
    static func terraced() throws -> FrameReport {
        var tiles = [Tile]()
        tiles.reserveCapacity(65_536)
        for index in 0..<65_536 {
            var tile = Self.tile(index % 256, index / 256, TilePlanTests.color(index % 97))
            tile.level = (index % 256 + index / 256) % 4
            tiles.append(tile)
        }
        // Every tile walked is four times E-LAYER-7's ceiling: a listing, not a camera, so the ceiling is off.
        var options = RenderOptions(visibleTileLimit: .max)
        options.controls.layerCulling = false
        let layer = try TileLayer(bounds: GridBounds(i: 0...255, j: 0...255)).edit(setting: tiles)
        return try Self.report(
            FrameDescription(projection: try CorpusProjection.orthogonal.grid(), tileLayers: [layer]), options: options,
            target: RenderTarget(width: 256, height: 256))
    }

    /// `terraced()`, made once: the size test and its probe read it.
    static let terracedReport = Result { try terraced() }

    @Test func `E-RPT-10 the summary of a 256x256 terraced layer is at most 64 KB`() throws {
        let report = try Self.terracedReport.get()
        #expect(report.intended.drawables.count == 65_536 && report.intended.tileLayers == [IntendedReport.LayerCulling(tiles: 65_536, listed: 65_536)])
        #expect(Set(report.intended.drawables.map { $0.grid?.h ?? -1 }) == [0, 1, 2, 3])
        let summary = ReportSummary(report)
        let bytes = summary.encoded()
        #expect(bytes.count <= ReportSummary.byteLimit)
        try ReportSchema.validate(bytes, as: .summary)
        // Walked with culling off, most lie off the target: the summary counts them by the geometry test.
        #expect(summary.drawables == 65_536 && summary.culled[2] == report.intended.drawables.filter { $0.culledReason == .offTarget }.count && summary.culled[2] > 0)
    }

    @Test func `Perf E-RPT-10 layered summary bytes`() throws {
        let bytes = ReportSummary(try Self.terracedReport.get()).encoded()
        print("PERF report.summary.bytes.layered \(bytes.count) bytes count")
        #expect(bytes.count <= ReportSummary.byteLimit)
    }

    @Test func `E-RPT-10 E-LAYER-7's frame of one ground and two overlay layers at full coverage summarises within 64 KB`() throws {
        // 4,000 visible ground tiles and two overlay layers over every one of them: 8,000 overlay instances.
        let tiles = (0..<4000).map { Self.tile($0 % 80, $0 / 80) }
        let ground = try Layers.snapshot(tiles)
        let first = try Layers.snapshot(tiles.map { Self.tile($0.at.i, $0.at.j, OverlayPlanTests.valid) })
        let second = try Layers.snapshot(tiles.map { Self.tile($0.at.i, $0.at.j, OverlayPlanTests.blocked) })
        let target = RenderTarget(width: 80 * 32, height: 50 * 32)
        let report = try Self.report(
            FrameDescription(projection: try CorpusProjection.orthogonal.grid(), tileLayers: [ground], overlayLayers: [first, second]), target: target)
        #expect(report.intended.tileLayers == [IntendedReport.LayerCulling(tiles: 4000, listed: 4000)])
        let summary = ReportSummary(report)
        let bytes = summary.encoded()
        #expect(bytes.count <= ReportSummary.byteLimit)
        try ReportSchema.validate(bytes, as: .summary)
        #expect(report.intended.overlayLayers == [IntendedReport.LayerCulling(tiles: 4000, listed: 4000), IntendedReport.LayerCulling(tiles: 4000, listed: 4000)])
        for place in 0..<2 {
            #expect(report.intended.drawables.filter { $0.id.hasPrefix("overlay:\(place):") }.count == 4000)
        }
        #expect(report.intended.drawables.count == 12_000 && summary.drawables == 12_000)
    }

    @Test func `E-RPT-10 every drawable id formats and parses back over 1000 seeded ids`() {
        var random = SplitMix64(seed: 0x4845_0146)
        func int() -> Int {
            switch random.next() % 4 {
            case 0: .min
            case 1: .max
            default: Int(truncatingIfNeeded: random.next()) >> Int(random.next() % 64)
            }
        }
        func place() -> Int { abs(int() / 2) }
        for _ in 0..<1000 {
            let at = LatticePoint(i: int(), j: int())
            let id: ReportID =
                switch random.next() % 6 {
                case 0: .tile(place())
                case 1: .quad(place())
                case 2: .sprite(place())
                case 3: .bar(place())
                case 4: .layer(place(), at)
                default: .overlay(place(), at)
                }
            #expect(ReportID(id.text) == id, "\(id.text)")
            #expect((id.layerTile != nil) == (id.text.hasPrefix("layer:") || id.text.hasPrefix("overlay:")))
        }
        #expect(ReportID("layer:3:-2,7")?.layerTile.map { [$0.overlay ? 1 : 0, $0.layer, $0.at.i, $0.at.j] } == [0, 3, -2, 7])
        #expect(ReportID("overlay:0:\(Int.min),\(Int.max)") == .overlay(0, LatticePoint(i: .min, j: .max)))
        // A string of no form parses to nothing.
        for text in ["", "tile", "tile:", "tile:-1", "tile:01", "tile:1:2", "quad:+3", "sprite: 1", "bar:1.0", "ground:0", "layer:0:0", "layer:0:0,0,0",
                     "overlay:-1:0,0", "layer:0:a,0", "layer:0:0,", "layer::0,0", "TILE:0", "layer:0:\(Int.max)0,0"] {
            #expect(ReportID(text) == nil, "\(text)")
        }
    }

    // MARK: E-RPT-11

    /// A 2 by 2 mask whose left column is opaque.
    static func leftHalf() throws -> HitMask {
        var image = try PixelImage(width: 2, height: 2, filledWith: .clear)
        image.set(x: 0, y: 0, to: .white)
        image.set(x: 0, y: 1, to: .white)
        return HitMask(alphaOf: image)
    }

    /// Three overlapping sprites with hits, drawn in the order given: the canvas of id 1, an ellipse of id 2, and id
    /// 3 masked to its left half; and a quad with a rectangle of id 4.
    static func hits() throws -> FrameDescription {
        let layers = [SpriteLayer(fill: .color(.red))]
        return FrameDescription(
            quads: [{
                var quad = Quad(x: 40, y: 30, width: 10, height: 10, color: .blue)
                quad.hit = Hit(id: PickID(4), shape: .rectangle(CanvasRect(x: 0, y: 0, width: 5, height: 10)))
                return quad
            }()],
            sprites: [
                Sprite(rect: PixelRect(x: 10, y: 10, width: 20, height: 20), layers: layers, hit: Hit(id: PickID(1))),
                Sprite(
                    rect: PixelRect(x: 15, y: 15, width: 20, height: 20), layers: layers,
                    hit: Hit(id: PickID(2), shape: .ellipse(CanvasRect(x: 0, y: 0, width: 20, height: 20)))),
                Sprite(rect: PixelRect(x: 12, y: 12, width: 16, height: 16), layers: layers, hit: Hit(id: PickID(3), mask: try Self.leftHalf())),
            ])
    }

    @Test func `E-RPT-11 each drawable's hit is in the report`() throws {
        let report = try Self.report(try Self.hits())
        let drawables = report.intended.drawables
        #expect(drawables.map(\.id) == ["quad:0", "sprite:0", "sprite:1", "sprite:2"])
        #expect(drawables.map { $0.hit?.id.value } == [4, 1, 2, 3])
        #expect(drawables[0].hit?.shape == .rectangle(CanvasRect(x: 0, y: 0, width: 5, height: 10)) && drawables[1].hit?.shape == .canvas)
        #expect(drawables[2].hit?.shape == .ellipse(CanvasRect(x: 0, y: 0, width: 20, height: 20)) && drawables[2].hit?.mask == nil)
        #expect(drawables[3].hit?.mask == IntendedReport.Hit.MaskSize(width: 2, height: 2))
        try Self.roundTrip(report)
        let bytes = try report.encoded()
        guard case .object(let root) = try SceneJSON.parse([UInt8](bytes)), case .object(let intended)? = root["intended"],
            case .array(let entries)? = intended["drawables"], case .object(let masked)? = entries.last, case .object(let quad)? = entries.first
        else {
            Issue.record("not a report")
            return
        }
        // Spelled as the scene file spells a hit; the mask by its size, never its bits.
        #expect(masked["hit"] == .object(["id": .string("3"), "shape": .object(["canvas": .object([:])]), "mask": .object(["width": .int(2), "height": .int(2)])]))
        #expect(quad["hit"] == .object(["id": .string("4"), "shape": SceneSpelling.hitShape(.rectangle(CanvasRect(x: 0, y: 0, width: 5, height: 10))), "mask": .null]))
        #expect(!String(decoding: bytes, as: UTF8.self).contains("bits"))
    }

    @Test func `E-RPT-11 pick answers what Picking answers front to back`() async throws {
        let frame = try Self.hits()
        let target = RenderTarget(width: 64, height: 48)
        let scene = try ReportToolTests.sceneFile(frame, target: target, in: "pick-hits")
        let picking = try DrawList(frame: frame, target: target, textures: TextureLibrary.described()).picking
        // On the masked sprite's opaque half, on its transparent half, on the quad's hit and off its hit.
        let points: [(x: Double, y: Double, ids: [UInt64])] = [(14, 20, [3, 1]), (26, 20, [2, 1]), (42, 35, [4]), (48, 35, []), (1, 1, [])]
        for point in points {
            let ran = try await ReportToolTests.run(["pick", "--scene", scene.path, "--at", "\(point.x),\(point.y)"])
            let expected = picking.hits(at: ViewPoint(x: point.x, y: point.y))
            #expect(expected.map(\.value) == point.ids, "\(point)")
            #expect(ran.code == 0 && ran.result["hits"] == .array(expected.map { .string(String($0.value)) }), "\(point)")
            #expect(ran.result["pixel"] == .array([.double(point.x), .double(point.y)]) && ran.result["tile"] == .null)
        }
        // The report's own entries stay: every drawable whose draws hold the point, the masked one included.
        let masked = try await ReportToolTests.run(["pick", "--scene", scene.path, "--at", "26,20"])
        #expect(masked.result["entries"] == .array([.string("sprite:2"), .string("sprite:1"), .string("sprite:0")]))
    }

    @Test func `E-RPT-11 pick names the tile Picking names on a layered frame`() async throws {
        let frame = try await ReportFixtures.catalogue("tiles-flat-layered", time: 0)
        let picking = try #require(frame.picking)
        func centre(_ at: LatticePoint) -> (Double, Double) {
            let region = HarnessScene.tilesFlatRegion(of: at)
            return (Double(region.x) + 4, Double(region.y) + 2)
        }
        for (at, layer) in [(LatticePoint(i: 2, j: 0), SceneJSON.int(0)), (HarnessScene.tilesFlatFading, .null), (LatticePoint(i: 0, j: 0), .int(0))] {
            let (x, y) = centre(at)
            let ran = try await ReportToolTests.run(["pick", "--catalogue", "tiles-flat-layered", "--at", "\(x),\(y)"])
            let picked = try #require(picking.tile(at: ViewPoint(x: x, y: y)))
            #expect(picked.at == at && picked.layer.map { SceneJSON.int($0) } ?? .null == layer, "\(at)")
            #expect(ran.result["tile"] == .object(["at": .array([.int(at.i), .int(at.j)]), "level": .int(0), "layer": layer]), "\(at)")
            // No hits in the scene; the overlay tile is listed in front of its ground tile.
            #expect(ran.result["hits"] == .array([]))
        }
        let overlaid = try await ReportToolTests.run(["pick", "--catalogue", "tiles-flat-layered", "--at", "\(centre(LatticePoint(i: 0, j: 0)).0),\(centre(LatticePoint(i: 0, j: 0)).1)"])
        #expect(overlaid.result["entries"] == .array([.string("overlay:0:0,0"), .string("layer:0:0,0")]))
        // Off every tile there is none.
        let corner = try await ReportToolTests.run(["pick", "--catalogue", "tiles-flat-layered", "--at", "0,0"])
        #expect(corner.result["tile"] == .null && picking.tile(at: ViewPoint(x: 0, y: 0)) == nil)
    }

    @Test func `E-RPT-11 a hit id that is not a decimal UInt64 is refused`() throws {
        let bytes = try Self.report(try Self.hits()).encoded()
        let reason = "expected a whole number in 0...\(UInt64.max) as a decimal string"
        for id in ["007", "-1", "18446744073709551616", "+4", "", "4.0"] {
            let changed = try ReportFixtures.edited(bytes, "intended/drawables/0/hit/id") { _ in .string(id) }
            #expect(Self.refusal(changed) == "intended.drawables[0].hit.id: \(reason)", "\(id)")
        }
        #expect(Self.refusal(try ReportFixtures.edited(bytes, "intended/drawables/0/hit/id") { _ in .int(4) }) == "intended.drawables[0].hit.id: expected a string")
        #expect(Self.refusal(try ReportFixtures.edited(bytes, "intended/drawables/0/hit/shape") { _ in .object([:]) })
            == "intended.drawables[0].hit.shape: expected exactly one of \"canvas\", \"rectangle\", \"ellipse\", \"diamond\" and \"polygon\"")
        #expect(Self.refusal(try ReportFixtures.edited(bytes, "intended/drawables/0/hit/bits") { _ in .string("") }) == "intended.drawables[0].hit.bits: unknown key")
        #expect(Self.refusal(try ReportFixtures.edited(bytes, "intended/drawables/0/hit/mask") { _ in nil }) == "intended.drawables[0].hit.mask: missing")
        #expect(Self.schemaRefusal(try ReportFixtures.edited(bytes, "intended/drawables/0/hit/id") { _ in .int(4) }) == "intended.drawables[0].hit.id: expected string")
        #expect(Self.schemaRefusal(try ReportFixtures.edited(bytes, "intended/drawables/0/hit/shape") { _ in .object([:]) })
            == "intended.drawables[0].hit.shape: 0 members where minProperties is 1")
    }

    @Test func `E-RPT-11 a hit mask without area is refused`() throws {
        let bytes = try Self.report(try Self.hits()).encoded()
        let sides = 1...PixelImage.maximumDimension
        for (key, length) in [("width", 0), ("height", 0), ("width", PixelImage.maximumDimension + 1), ("height", -3)] {
            let changed = try ReportFixtures.edited(bytes, "intended/drawables/3/hit/mask/\(key)") { _ in .int(length) }
            #expect(Self.refusal(changed) == "intended.drawables[3].hit.mask.\(key): \(length) is outside \(sides)", "\(key) \(length)")
        }
        let largest = try ReportFixtures.edited(bytes, "intended/drawables/3/hit/mask") { _ in
            .object(["width": .int(PixelImage.maximumDimension), "height": .int(1)])
        }
        #expect(try FrameReport(data: largest).intended.drawables[3].hit?.mask == IntendedReport.Hit.MaskSize(width: PixelImage.maximumDimension, height: 1))
        #expect(Self.schemaRefusal(try ReportFixtures.edited(bytes, "intended/drawables/3/hit/mask/width") { _ in .int(0) }) == "intended.drawables[3].hit.mask.width: 0 where minimum is 1")
    }

    @Test func `E-RPT-11 pick with --from has no hits and no tile`() async throws {
        let directory = try ReportFixtures.directory("pick-from-hits")
        let scene = try ReportToolTests.sceneFile(try Self.hits(), target: RenderTarget(width: 64, height: 48), in: "pick-from-scene")
        let out = directory.appendingPathComponent("hits.report.json")
        #expect(try await ReportToolTests.run(["report", "--scene", scene.path, "--out", out.path]).code == 0)
        let now = try await ReportToolTests.run(["pick", "--scene", scene.path, "--at", "14,20"])
        let read = try await ReportToolTests.run(["pick", "--from", out.path, "--at", "14,20"])
        #expect(now.result["hits"] == .array([.string("3"), .string("1")]))
        #expect(read.code == 0 && read.result["hits"] == .null && read.result["tile"] == .null)
        // What the report answers is the same either way.
        #expect(read.result["entries"] == now.result["entries"] && read.result["topmost"] == .null && read.result["observed"] == .bool(false))
        #expect(read.result["entries"] == .array([.string("sprite:2"), .string("sprite:0")]))
        // The report kept the hits it was given.
        #expect(try FrameReport(data: try Data(contentsOf: out)).intended.drawables.compactMap { $0.hit?.id.value } == [4, 1, 2, 3])
    }

    @Test func `E-RPT-11 ids 0 and UInt64.max and a shared id round-trip`() throws {
        let layers = [SpriteLayer(fill: .color(.green))]
        let frame = FrameDescription(sprites: [
            Sprite(rect: PixelRect(x: 0, y: 0, width: 8, height: 8), layers: layers, hit: Hit(id: PickID(0))),
            Sprite(rect: PixelRect(x: 8, y: 0, width: 8, height: 8), layers: layers, hit: Hit(id: PickID(.max))),
            Sprite(rect: PixelRect(x: 16, y: 0, width: 8, height: 8), layers: layers, hit: Hit(id: PickID(.max))),
        ])
        let report = try Self.report(frame)
        #expect(report.intended.drawables.map { $0.hit?.id } == [PickID(0), PickID(.max), PickID(.max)])
        try Self.roundTrip(report)
        let text = String(decoding: try report.encoded(), as: UTF8.self)
        #expect(text.contains("\"id\": \"0\"") && text.contains("\"id\": \"18446744073709551615\""))
    }

    @Test func `E-RPT-11 a frame with hits and bars reports and carries the hits`() throws {
        let frame = FrameDescription(
            sprites: [Sprite(rect: PixelRect(x: 4, y: 4, width: 8, height: 8), layers: [SpriteLayer(fill: .color(.red))], hit: Hit(id: PickID(9)))],
            bars: [Bar(anchor: .world(WorldPoint(x: 20, y: 20)), rect: PixelRect(x: 0, y: 0, width: 10, height: 2), fraction: 0.5, fill: .green)])
        // The report of a frame from a scene file hashes it as one: hits and bars are version 11's.
        let scene = try FrameReport.scene(name: "hits", view: "main", source: .file, time: nil, target: Self.target, frame: frame)
        let intended = try Self.report(frame).intended
        let report = FrameReport(scene: scene, intended: intended)
        #expect(intended.drawables.map(\.id) == ["sprite:0", "bar:0"] && intended.drawables.map { $0.hit?.id.value } == [9, nil])
        #expect(scene.sha256.count == 64 && scene.camera == nil)
        try Self.roundTrip(report)
    }

    @Test func `E-RPT-11 a drawable without a hit and a tile have hit null`() throws {
        var frame = try Self.mixed()
        frame.sprites = [Sprite(rect: PixelRect(x: 80, y: 0, width: 4, height: 4), layers: [SpriteLayer(fill: .color(.red))])]
        frame.bars = [Bar(anchor: .world(WorldPoint(x: 80, y: 40)), rect: PixelRect(x: 0, y: 0, width: 8, height: 2), fraction: 1, fill: .green)]
        let report = try Self.report(frame)
        #expect(report.intended.drawables.map(\.id).suffix(3) == ["quad:0", "sprite:0", "bar:0"])
        #expect(report.intended.drawables.allSatisfy { $0.hit == nil && $0.space == .world })
        try Self.roundTrip(report)
        let text = String(decoding: try report.encoded(), as: UTF8.self)
        #expect(text.components(separatedBy: "\"hit\": null").count - 1 == report.intended.drawables.count)
    }

    @Test func `E-RPT-11 a polygon of no points and the canvas shape are written`() throws {
        let layers = [SpriteLayer(fill: .color(.red))]
        let shapes: [HitShape] = [.polygon([]), .canvas, .diamond(CanvasRect(x: -1, y: 0.5, width: -4, height: 3)), .polygon([CanvasPoint(x: 1, y: 2), CanvasPoint(x: 3.5, y: -4)])]
        let frame = FrameDescription(sprites: shapes.enumerated().map { place, shape in
            Sprite(rect: PixelRect(x: Float(place * 10), y: 0, width: 8, height: 8), layers: layers, hit: Hit(id: PickID(UInt64(place)), shape: shape))
        })
        let report = try Self.report(frame)
        #expect(report.intended.drawables.map { $0.hit?.shape } == shapes)
        try Self.roundTrip(report)
        let text = String(decoding: try report.encoded(), as: UTF8.self)
        #expect(text.contains("\"polygon\": []") && text.contains("\"canvas\": {}"))
    }

    // MARK: E-RPT-12

    /// A frame under a camera of scale 2, translation (8, 4) and 2 pixels per point, with a sprite in the world and
    /// one on the screen.
    static func filmed(_ camera: Camera? = nil) throws -> FrameDescription {
        let layers = [SpriteLayer(fill: .color(.red))]
        return FrameDescription(
            sprites: [
                Sprite(rect: PixelRect(x: 3, y: 5, width: 4, height: 6), layers: layers, hit: Hit(id: PickID(7))),
                Sprite(rect: PixelRect(x: 1, y: 2, width: 3, height: 4), layers: layers, space: .screen),
            ],
            camera: try camera ?? Camera(scale: 2, translation: ViewPoint(x: 8, y: 4), pixelsPerPoint: 2))
    }

    static func filmedReport(_ frame: FrameDescription, target: RenderTarget = target) throws -> FrameReport {
        let scene = try FrameReport.scene(name: "filmed", view: "main", source: .file, time: nil, target: target, frame: frame)
        return FrameReport(scene: scene, intended: try Self.report(frame, target: target).intended)
    }

    @Test func `E-RPT-12 a camera frame reports its camera and each drawable's space`() throws {
        let frame = try Self.filmed()
        let report = try Self.filmedReport(frame)
        #expect(report.scene.camera == frame.camera)
        let drawables = report.intended.drawables
        #expect(drawables.map(\.id) == ["sprite:0", "sprite:1"] && drawables.map(\.space) == [.world, .screen])
        // The world sprite through the camera: (translation + world * scale) * pixelsPerPoint; the screen sprite
        // through pixelsPerPoint alone.
        #expect(drawables[0].bounds == IntendedReport.Bounds(minX: 28, minY: 28, maxX: 44, maxY: 52))
        #expect(drawables[1].bounds == IntendedReport.Bounds(minX: 2, minY: 4, maxX: 8, maxY: 12))
        try Self.roundTrip(report)
        guard case .object(let root) = try SceneJSON.parse([UInt8](try report.encoded())), case .object(let scene)? = root["scene"] else {
            Issue.record("not a report")
            return
        }
        #expect(scene["camera"] == .object(["pixelsPerPoint": .int(2), "scale": .int(2), "translation": .array([.int(8), .int(4)])]))
        #expect(scene["camera"] == SceneSpelling.camera(try #require(frame.camera)))
    }

    @Test func `E-RPT-12 pick under a camera takes view points`() async throws {
        // Scale 1, 2 pixels per point: the 64 by 48 target is a view of 32 by 24 points.
        let frame = try Self.filmed(try Camera(pixelsPerPoint: 2))
        let target = RenderTarget(width: 64, height: 48)
        let scene = try ReportToolTests.sceneFile(frame, target: target, in: "pick-camera")
        let picking = try DrawList(frame: frame, target: target, textures: TextureLibrary.described()).picking
        // The world sprite covers points 3 to 7 by 5 to 11: pixels 6 to 14 by 10 to 22.
        let ran = try await ReportToolTests.run(["pick", "--scene", scene.path, "--at", "5,6"])
        #expect(ran.code == 0 && ran.result["hits"] == .array([.string("7")]) && picking.hits(at: ViewPoint(x: 5, y: 6)) == [PickID(7)])
        #expect(ran.result["pixel"] == .array([.int(10), .int(12)]))
        #expect(ran.result["entries"] == .array([.string("sprite:0")]))
        // The report's entries are read at the target pixel: at pixel (5, 6) the screen sprite (pixels 2 to 8 by
        // 4 to 12) is there, which the view point (2.5, 3) reaches.
        let screen = try await ReportToolTests.run(["pick", "--scene", scene.path, "--at", "2.5,3"])
        #expect(screen.result["entries"] == .array([.string("sprite:1")]) && screen.result["hits"] == .array([]))
    }

    @Test func `E-RPT-12 negative control a report with another frame's camera fails`() throws {
        let frame = try Self.filmed()
        let report = try Self.filmedReport(frame)
        let other = try Self.filmedReport(try Self.filmed(try Camera(scale: 3, translation: ViewPoint(x: 8, y: 4), pixelsPerPoint: 2)))
        #expect(other.scene.camera != frame.camera && report.scene.camera == frame.camera)
        #expect(other.scene.sha256 != report.scene.sha256 && other.intended.drawables[0].bounds != report.intended.drawables[0].bounds)
        // A report whose camera was swapped reads, and says another frame.
        var swapped = report
        swapped.scene.camera = other.scene.camera
        #expect(try FrameReport(data: try swapped.encoded()).scene.camera != frame.camera)
    }

    @Test func `E-RPT-12 negative control pick reading the point as target pixels fails`() async throws {
        let frame = try Self.filmed(try Camera(pixelsPerPoint: 2))
        let target = RenderTarget(width: 64, height: 48)
        let picking = try DrawList(frame: frame, target: target, textures: TextureLibrary.described()).picking
        let scene = try ReportToolTests.sceneFile(frame, target: target, in: "pick-camera-control")
        // The point (3.5, 5.5) is on the world sprite; read as pixels it is the view point (7, 11), on its edge
        // corner... and (4, 6) as pixels is the view point (8, 12), off it.
        let ran = try await ReportToolTests.run(["pick", "--scene", scene.path, "--at", "4,6"])
        #expect(ran.result["hits"] == .array([.string("7")]))
        #expect(picking.hits(at: ViewPoint(x: 8, y: 12)) == [] && picking.hits(at: ViewPoint(x: 4, y: 6)) == [PickID(7)])
        #expect(ran.result["hits"] != .array(picking.hits(at: ViewPoint(x: 8, y: 12)).map { .string(String($0.value)) }))
    }

    @Test func `E-RPT-12 a camera that is not a camera is refused`() throws {
        let bytes = try Self.filmedReport(try Self.filmed()).encoded()
        func refused(_ path: String, _ change: (SceneJSON?) -> SceneJSON?) throws -> String? {
            Self.refusal(try ReportFixtures.edited(bytes, path, change))
        }
        #expect(try refused("scene/camera/pixelsPerPoint") { _ in .int(0) } == "scene.camera: invalid camera: its pixelsPerPoint is not positive or has no inverse")
        #expect(try refused("scene/camera/scale") { _ in .int(-2) } == "scene.camera: invalid camera: its scale is not positive or has no inverse")
        #expect(try refused("scene/camera/scale") { _ in .number("1e-320") } == "scene.camera: invalid camera: its scale is not positive or has no inverse")
        #expect(try refused("scene/camera/scale") { _ in .number("1e999") } == "scene.camera.scale: 1e999 is not a finite Double")
        #expect(try refused("scene/camera/translation") { _ in .array([.int(1)]) } == "scene.camera.translation: expected x and y")
        #expect(try refused("scene/camera/translation") { _ in nil } == "scene.camera.translation: missing")
        #expect(try refused("scene/camera") { _ in nil } == "scene.camera: missing")
        #expect(try refused("scene/camera") { _ in .array([]) } == "scene.camera: expected an object")
        #expect(Self.schemaRefusal(try ReportFixtures.edited(bytes, "scene/camera/translation") { _ in .array([.int(1)]) }) == "scene.camera.translation: 1 elements where minItems is 2")
        #expect(try refused("intended/drawables/0/space") { _ in .string("view") } == "intended.drawables[0].space: unknown space \"view\"")
        #expect(Self.schemaRefusal(try ReportFixtures.edited(bytes, "intended/drawables/0/space") { _ in .string("view") }) == "intended.drawables[0].space: not one of the values allowed")
    }

    @Test func `E-RPT-12 pick outside the view is refused`() async throws {
        let frame = try Self.filmed(try Camera(pixelsPerPoint: 2))
        let scene = try ReportToolTests.sceneFile(frame, target: RenderTarget(width: 64, height: 48), in: "pick-camera-outside")
        for (point, text) in [("32,3", "(32.0, 3.0)"), ("3,24", "(3.0, 24.0)"), ("3,-0.25", "(3.0, -0.25)"), ("-1,3", "(-1.0, 3.0)")] {
            let ran = try await ReportToolTests.run(["pick", "--scene", scene.path, "--at", point])
            #expect(ran.code == 1 && ran.errorCode == "outsideTarget" && ran.message == "point \(text) is outside the target", "\(point)")
        }
    }

    @Test func `E-RPT-12 a frame without a camera has camera null and every space world`() throws {
        let report = try Self.filmedReport(try Self.mixed())
        #expect(report.scene.camera == nil && report.intended.drawables.allSatisfy { $0.space == .world })
        guard case .object(let root) = try SceneJSON.parse([UInt8](try report.encoded())), case .object(let scene)? = root["scene"] else {
            Issue.record("not a report")
            return
        }
        #expect(scene["camera"] == .null)
        try Self.roundTrip(report)
    }

    @Test func `E-RPT-12 the last view point inside the target is picked`() async throws {
        let frame = try Self.filmed(try Camera(pixelsPerPoint: 2))
        let scene = try ReportToolTests.sceneFile(frame, target: RenderTarget(width: 64, height: 48), in: "pick-camera-edge")
        let last = try await ReportToolTests.run(["pick", "--scene", scene.path, "--at", "31.5,23.5"])
        #expect(last.code == 0 && last.result["pixel"] == .array([.int(63), .int(47)]))
        let past = try await ReportToolTests.run(["pick", "--scene", scene.path, "--at", "31.5,24"])
        #expect(past.errorCode == "outsideTarget")
    }

    // MARK: E-RPT-1

    /// A report of everything version 4 adds: layers of both kinds, hits, a screen sprite and a camera.
    static func everything() throws -> FrameReport {
        var frame = try Self.mixed()
        frame.sprites = try Self.filmed().sprites + Self.hits().sprites
        frame.camera = try Camera(scale: 0.5, translation: ViewPoint(x: 1.25, y: -3), pixelsPerPoint: 2)
        var report = try Self.filmedReport(frame)
        report.scene.source = .live
        return report
    }

    @Test func `E-RPT-1 a version 4 report with layers hits a camera and live source round-trips`() throws {
        let report = try Self.everything()
        #expect(report.intended.tileLayers.count == 1 && report.intended.overlayLayers.count == 2 && report.scene.camera != nil)
        #expect(report.intended.drawables.contains { $0.space == .screen } && report.intended.drawables.contains { $0.hit?.mask != nil })
        try Self.roundTrip(report)
        try Self.roundTrip(try ReportFixtures.observed(report))
        #expect(try FrameReport(data: try report.encoded()).scene.source == .live)
        #expect(FrameReport.Source.allCases.map(\.rawValue) == ["catalogue", "file", "live"])
    }

    @Test func `E-RPT-1 reports of versions 1 to 3 read and are written back as version 4`() async throws {
        let report = try await ReportModelTests.shared.value
        let bytes = try report.encoded()
        for version in 1...3 {
            let older = try ReportFixtures.downgraded(bytes, to: version)
            #expect(Self.schemaRefusal(older, version: version) == nil, "\(version)")
            let read = try FrameReport(data: older)
            #expect(read == report && read.scene.camera == nil && read.intended.tileLayers.isEmpty, "\(version)")
            #expect(read.intended.drawables.allSatisfy { $0.hit == nil && $0.space == .world })
            let written = try read.encoded()
            #expect(written == bytes && Self.schemaRefusal(written) == nil, "\(version)")
            guard case .object(let root) = try SceneJSON.parse([UInt8](written)) else { continue }
            #expect(root["version"] == .int(4))
        }
    }

    @Test func `E-RPT-1 a version 3 file is refused what only version 4 holds`() throws {
        let plain = try Self.report(FrameDescription(sprites: [Sprite(rect: PixelRect(x: 1, y: 1, width: 4, height: 4), layers: [SpriteLayer(fill: .color(.red))])]))
        let old = try ReportFixtures.downgraded(try plain.encoded(), to: 3)
        #expect(Self.refusal(old) == nil && Self.schemaRefusal(old, version: 3) == nil)
        func both(_ path: String, _ change: (SceneJSON?) -> SceneJSON?) throws -> (String?, String?) {
            let changed = try ReportFixtures.edited(old, path, change)
            return (Self.refusal(changed), Self.schemaRefusal(changed, version: 3))
        }
        let camera = SceneSpelling.camera(try Camera())
        #expect(try both("scene/camera") { _ in camera } == ("scene.camera: unknown key", "scene.camera: unknown key"))
        #expect(try both("scene/camera") { _ in .null } == ("scene.camera: unknown key", "scene.camera: unknown key"))
        #expect(try both("intended/tileLayers") { _ in .array([]) } == ("intended.tileLayers: unknown key", "intended.tileLayers: unknown key"))
        #expect(try both("intended/overlayLayers") { _ in .array([]) } == ("intended.overlayLayers: unknown key", "intended.overlayLayers: unknown key"))
        #expect(try both("intended/drawables/0/hit") { _ in .null } == ("intended.drawables[0].hit: unknown key", "intended.drawables[0].hit: unknown key"))
        #expect(try both("intended/drawables/0/space") { _ in .string("world") } == ("intended.drawables[0].space: unknown key", "intended.drawables[0].space: unknown key"))
        #expect(try both("scene/source") { _ in .string("live") } == ("scene.source: unknown source \"live\" in version 3", "scene.source: not one of the values allowed"))
        for id in ["layer:0:0,0", "overlay:0:1,-1"] {
            #expect(try both("intended/drawables/0/id") { _ in .string(id) }.0 == "intended.drawables[0].id: a layer tile's id is version 4's, not 3's", "\(id)")
        }
        // In version 2 and 1 as in 3.
        #expect(Self.refusal(try ReportFixtures.edited(try ReportFixtures.downgraded(try plain.encoded(), to: 1), "intended/drawables/0/id") { _ in .string("layer:0:0,0") })
            == "intended.drawables[0].id: a layer tile's id is version 4's, not 1's")
    }

    @Test func `E-RPT-1 a version 4 file missing a version 4 field is refused`() throws {
        let bytes = try Self.everything().encoded()
        for (path, place) in [
            ("scene/camera", "scene.camera"), ("intended/tileLayers", "intended.tileLayers"), ("intended/overlayLayers", "intended.overlayLayers"),
            ("intended/drawables/0/hit", "intended.drawables[0].hit"), ("intended/drawables/0/space", "intended.drawables[0].space"),
        ] {
            let changed = try ReportFixtures.edited(bytes, path) { _ in nil }
            #expect(Self.refusal(changed) == "\(place): missing", "\(path)")
            #expect(Self.schemaRefusal(changed) == "\(place): missing", "\(path)")
        }
    }

    @Test func `E-RPT-1 the schema files of versions 1 to 4 are each in the bundle`() throws {
        var seen = Set<Data>()
        for version in 1...4 {
            seen.insert(try ReportSchema.data(version: version))
        }
        #expect(seen.count == 4 && FrameReport.supportedVersions == 1...4)
        #expect(throws: HarnessError.unsupportedReportVersion(5)) { try ReportSchema.data(version: 5) }
        // The summary of version 4's schema is the summary this build writes.
        guard case .object(let top) = try ReportSchema.parse(try ReportSchema.data()), case .object(let definitions)? = top["$defs"],
            case .object(let summary)? = definitions["summary"], case .object(let properties)? = summary["properties"]
        else {
            Issue.record("the schema has no summary")
            return
        }
        #expect(properties["version"] == .object(["const": .int(ReportSummary.version)]))
    }

    // MARK: E-RPT-3

    @Test func `E-RPT-3 the layered twin lists layer and overlay ids with a nil device`() async throws {
        let frame = try await ReportFixtures.catalogue("tiles-flat-layered", time: 0)
        #expect(frame.image == nil && frame.report.observed == nil)
        let intended = frame.report.intended
        let ids = intended.drawables.map(\.id)
        let ground = (0..<16).map { LatticePoint(i: $0 % 4, j: $0 / 4) }.filter { $0 != HarnessScene.tilesFlatFading }
        #expect(ids == ground.map { "layer:0:\($0.i),\($0.j)" } + ["tile:0"] + ["overlay:0:0,0", "overlay:0:3,1", "overlay:0:1,3"])
        #expect(intended.tileLayers == [IntendedReport.LayerCulling(tiles: 15, listed: 15)])
        #expect(intended.overlayLayers == [IntendedReport.LayerCulling(tiles: 3, listed: 3)])
        // Each at its lattice point on the ground.
        #expect(intended.drawables.map(\.grid) == (ground + [HarnessScene.tilesFlatFading] + HarnessScene.tilesFlatOverlaid.sorted { ($0.j, $0.i) < ($1.j, $1.i) }).map {
            GridPoint(i: Double($0.i), j: Double($0.j), h: 0)
        })
        #expect(intended.drawables.allSatisfy { !$0.culled && $0.hit == nil })
        // The dimmed tile keeps its mode in the layer.
        let dimmed = try #require(intended.drawables.first { $0.id == "layer:0:2,2" })
        #expect(dimmed.mode == .desaturated(amount: 0, dim: HarnessScene.tilesFlatDim))
        try Self.roundTrip(frame.report)
    }

    @Test func `E-RPT-3 the twin at progress 0 lists its fading tile's target as faded`() async throws {
        // Progress 0 at time 3, as in `tiles-flat`.
        #expect(HarnessScene.tilesFlatProgress(at: EngineTime(seconds: 3)) == 0)
        let twin = try await ReportFixtures.catalogue("tiles-flat-layered", time: 3).report
        let flat = try await ReportFixtures.catalogue("tiles-flat", time: 3).report
        let fading = try #require(twin.entry(id: "tile:0"))
        let loose = try #require(flat.entry(id: "tile:\(HarnessScene.tilesFlatFading.j * HarnessScene.tilesFlatSide + HarnessScene.tilesFlatFading.i)"))
        #expect(fading.layers.count == 2 && fading.layers[1].reason == .faded && fading.layers[1].draw == nil && fading.layers[1].intensity == 0)
        #expect(fading.layers.map(\.reason) == loose.layers.map(\.reason) && fading.layers.map(\.fill) == loose.layers.map(\.fill))
    }
}
