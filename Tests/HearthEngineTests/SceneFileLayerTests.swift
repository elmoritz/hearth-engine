import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-SER-5: a frame's retained tile layers in a scene file (version 11, D16). A layer is written as its bounds, a
/// palette and runs; a frame names its layers, ground and overlay. A decoded layer is a new layer, so every
/// comparison of layers here is tile by tile and never `==` on a snapshot.
@Suite struct SceneFileLayerTests {
    typealias Files = SceneFileTests
    typealias Content = SceneFileContentTests

    static let target = LayerPlanTests.target
    static let lookText = "{\"cliff\": null, \"crossfade\": null, \"desaturate\": 0, \"dim\": 0, \"fill\": {\"color\": [1, 2, 3, 4]}, \"overlay\": null}"
    static let otherText = lookText.replacingOccurrences(of: "[1, 2, 3, 4]", with: "[5, 6, 7, 8]")
    static let boundsText = "{\"i\": [0, 7], \"j\": [0, 7]}"
    static let look = Tile(at: LatticePoint(i: 0, j: 0), fill: .color(RGBA8(1, 2, 3, 4)))
    static let other = Tile(at: LatticePoint(i: 0, j: 0), fill: .color(RGBA8(5, 6, 7, 8)))

    static func run(_ i: Int, _ j: Int, looks: String = "0", levels: String = "0") -> String {
        "{\"at\": [\(i), \(j)], \"levels\": [\(levels)], \"looks\": [\(looks)]}"
    }

    static func layer(name: String = "g", bounds: String = boundsText, palette: String = lookText, runs: String = run(0, 0)) -> String {
        "{\"bounds\": \(bounds), \"name\": \"\(name)\", \"palette\": [\(palette)], \"runs\": [\(runs)]}"
    }

    /// A file of `layers` whose one frame names `g` as ground.
    static func file(_ layers: String = layer(), tileLayers: String = "\"g\"", overlayLayers: String = "") -> String {
        Files.current(layers: layers, tileLayers: tileLayers, overlayLayers: overlayLayers)
    }

    static func tile(_ i: Int, _ j: Int, _ look: Tile = look, level: Int = 0) -> Tile {
        var tile = look
        tile.at = LatticePoint(i: i, j: j)
        tile.level = level
        return tile
    }

    /// Whether two snapshots hold the same tiles over the same bounds, with the same count and highest level:
    /// what a round trip keeps of a layer. Two absent ones are the same.
    static func sameTiles(_ a: TileLayer.Snapshot?, _ b: TileLayer.Snapshot?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return a.bounds == b.bounds && a.tileCount == b.tileCount && a.maxLevel == b.maxLevel && a.chunks == b.chunks
            && a.chunks.allSatisfy { a.tiles(in: $0) == b.tiles(in: $0) }
    }

    /// Where each frame's lists name the file's layers: per view its ground list and its overlay list, each the
    /// places of the layers named.
    static func places(_ file: SceneFile) -> [[[Int?]]] {
        file.views.map { view in
            [view.frame.tileLayers, view.frame.overlayLayers].map { list in
                list.map { snapshot in file.layers.firstIndex { $0.snapshot == snapshot } }
            }
        }
    }

    static let white = Tile(at: LatticePoint(i: 0, j: 0), fill: .color(RGBA8(250, 250, 250)))
    static let dark = Tile(at: LatticePoint(i: 0, j: 0), fill: .color(RGBA8(10, 10, 10)))

    /// E-SER-5's frame on the diamond grid: the 40x40 map of E-LAYER-1 as a ground layer edited twice, so that
    /// its chunks are of two versions; a second ground layer over other bounds, three tiles in a row in two
    /// looks; and an overlay layer of the consumer's colours.
    static func layered(raised: Bool) throws -> FrameDescription {
        let map = TileLayer(bounds: GridBounds(i: -8...31, j: -8...31))
        try map.edit(setting: LayerPlanTests.map(raised: raised))
        let ground = try map.edit(clearing: GridBounds(i: 4...6, j: 2...3), setting: [tile(9, 9, dark, level: raised ? 2 : 0)])
        // On the raised map the marks stand on its plateau, three levels up: one ground order across the layers
        // (HE-147) hides a tile at level 0 inside it behind the nearer tiles, as the same tiles loose are hidden.
        let up = raised ? 3 : 0
        #expect((0...2).allSatisfy { ElevationGPUTests.terrace($0 + 8, 8) == 3 })
        let marks = try TileLayer(bounds: GridBounds(i: 0...7, j: 0...7)).edit(setting: [
            tile(0, 0, white, level: up), tile(1, 0, dark, level: up), tile(2, 0, white, level: up),
        ])
        // The overlay's tiles on the plateau too: at level 0 they would lie inside it, and the plateau's tops hide them.
        #expect([(1, 1), (2, 1), (3, 1), (2, 2)].allSatisfy { ElevationGPUTests.terrace($0.0 + 8, $0.1 + 8) == 3 })
        let overlay = try TileLayer(bounds: GridBounds(i: -4...11, j: -4...11)).edit(setting: [
            OverlayPlanTests.tile(1, 1, OverlayPlanTests.valid), OverlayPlanTests.tile(2, 1, OverlayPlanTests.blocked),
            OverlayPlanTests.tile(3, 1, OverlayPlanTests.outOfRange), OverlayPlanTests.tile(2, 2, OverlayPlanTests.valid),
        ].map { tile in
            var lifted = tile
            lifted.level = up
            return lifted
        })
        return FrameDescription(
            clearColor: .black, projection: try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 30, y: -40)), tileLayers: [ground, marks],
            overlayLayers: [overlay], camera: try LayerPlanTests.camera(.diamond48x28))
    }

    static func scene(_ frame: FrameDescription) -> SceneFile {
        SceneFile(view: SceneView(name: "main", target: target, frame: frame))
    }

    /// `frame` written to a scene file and read back.
    static func replayed(_ frame: FrameDescription) throws -> FrameDescription {
        try #require(try Files.decode(try Files.encode(scene(frame))).view(named: "main")).frame
    }

    // MARK: Round trips

    @Test func `E-SER-5 two ground layers and an overlay layer round-trip byte-identically`() throws {
        for raised in [false, true] {
            let frame = try Self.layered(raised: raised)
            let scene = Self.scene(frame)
            // The frame's layers are the scene's, in the order first named: the ground's, then the overlay's.
            #expect(scene.layers.map(\.name) == ["layer-0", "layer-1", "layer-2"])
            #expect(scene.layers.map(\.snapshot) == frame.tileLayers + frame.overlayLayers)
            #expect(frame.tileLayers[0].version == 2 && frame.tileLayers[0].bounds != frame.tileLayers[1].bounds)
            let bytes = try Files.encode(scene)
            let decoded = try Files.decode(bytes)
            #expect(try Files.encode(decoded) == bytes, "raised \(raised)")
            // Every layer, tile by tile over its bounds, with its count and its highest level.
            #expect(decoded.layers.map(\.name) == scene.layers.map(\.name))
            #expect(decoded.layers.map { $0.snapshot?.tileCount } == [1594, 3, 4])
            #expect(decoded.layers.map { $0.snapshot?.maxLevel } == scene.layers.map { $0.snapshot?.maxLevel })
            for (read, written) in zip(decoded.layers, scene.layers) {
                let a = try #require(read.snapshot), b = try #require(written.snapshot)
                #expect(a.bounds == b.bounds && a.tileCount == b.tileCount && a.maxLevel == b.maxLevel, "\(read.name)")
                var differing = 0, present = 0
                for j in b.bounds.j {
                    for i in b.bounds.i {
                        let point = LatticePoint(i: i, j: j)
                        differing += a.tile(at: point) == b.tile(at: point) ? 0 : 1
                        present += a.tile(at: point) == nil ? 0 : 1
                    }
                }
                #expect(differing == 0 && present == b.tileCount, "\(read.name) raised \(raised)")
                // A new layer: the same tiles and not the same snapshot.
                #expect(Self.sameTiles(a, b) && a != b, "\(read.name)")
            }
            #expect((decoded.layers[0].snapshot?.maxLevel ?? 0 > 0) == raised)
            // The frame names the same layers in the same order, and is otherwise the frame it was.
            #expect(Self.places(decoded) == [[[0, 1], [2]]] && Self.places(scene) == [[[0, 1], [2]]])
            var read = try #require(decoded.view(named: "main")).frame, written = frame
            read.tileLayers = []
            read.overlayLayers = []
            written.tileLayers = []
            written.overlayLayers = []
            #expect(read == written && read.projection != nil && read.camera != nil)
            // The cleared places came back empty and the tile set over the map came back as set.
            let ground = try #require(decoded.layers[0].snapshot)
            #expect(ground.tile(at: LatticePoint(i: 5, j: 3)) == nil && ground.tile(at: LatticePoint(i: 9, j: 9)) == Self.tile(9, 9, Self.dark, level: raised ? 2 : 0))
        }
    }

    @Test func `E-SER-5 a layer named in both lists and by two views is written once`() throws {
        let projection = try CorpusProjection.orthogonal.grid()
        let snapshot = try LayerPlanTests.snapshot([Self.tile(0, 0), Self.tile(1, 0, Self.other)])
        let scene = SceneFile(views: [
            SceneView(name: "a", target: Self.target, frame: FrameDescription(projection: projection, tileLayers: [snapshot], overlayLayers: [snapshot])),
            SceneView(name: "b", target: Self.target, frame: FrameDescription(projection: projection, overlayLayers: [snapshot])),
        ])
        #expect(scene.layers == [SceneTileLayer(name: "layer-0", snapshot: snapshot)])
        let bytes = try Files.encode(scene)
        let text = String(decoding: bytes, as: UTF8.self)
        // One layer with its content, named once as itself and three times by a frame.
        #expect(Files.occurrences(of: "\"palette\": [", in: text) == 1 && Files.occurrences(of: "\"layer-0\"", in: text) == 4)
        #expect(text.contains("\"overlayLayers\": [\"layer-0\"]") && text.contains("\"tileLayers\": [\"layer-0\"]") && text.contains("\"tileLayers\": []"))
        let decoded = try Files.decode(bytes)
        let read = try #require(decoded.layers.first?.snapshot)
        #expect(decoded.layers.count == 1 && Self.sameTiles(read, snapshot) && read != snapshot)
        // One snapshot wherever the one layer is named: the frames still share it.
        #expect(decoded.views[0].frame.tileLayers == [read] && decoded.views[0].frame.overlayLayers == [read])
        #expect(decoded.views[1].frame.tileLayers.isEmpty && decoded.views[1].frame.overlayLayers == [read])
        #expect(Self.places(decoded) == Self.places(scene))
        #expect(try Files.encode(decoded) == bytes)
    }

    @Test func `E-SER-5 the decoded frame plans the same draws as the original`() throws {
        for raised in [false, true] {
            let frame = try Self.layered(raised: raised)
            let decoded = try Self.replayed(frame)
            let original = try LayerPlanTests.plan(frame), replayed = try LayerPlanTests.plan(decoded)
            #expect(LayerPlanTests.same(replayed, original), "raised \(raised)")
            #expect(original.draws.count > 50)
            // Recorded, the two plans walked the same tiles of the same layers.
            let traced = try LayerPlanTests.plan(decoded, recording: true).trace, expected = try LayerPlanTests.plan(frame, recording: true).trace
            #expect(traced == expected && (traced?.layerTiles.count ?? 0) > 50 && traced?.overlayTiles.count == 4)
            // The decoded ground alone plans the draws of the same tiles loose (E-LAYER-1's equivalence, through the file).
            let projection = try #require(frame.projection), camera = try #require(frame.camera)
            let shown = try LayerPlanTests.visible(frame.tileLayers[0], projection, camera)
            let loose = try LayerPlanTests.plan(FrameDescription(clearColor: .black, projection: projection, tiles: shown, camera: camera))
            var ground = decoded
            ground.tileLayers.removeLast()
            ground.overlayLayers = []
            #expect(LayerPlanTests.same(try LayerPlanTests.plan(ground), loose) && shown.count > 50, "raised \(raised)")
            // A layer lost on the way would show: without the overlay the plan is another.
            var lost = decoded
            lost.overlayLayers = []
            #expect(!LayerPlanTests.same(try LayerPlanTests.plan(lost), original))
        }
    }

    @Test(.requiresGPU) func `E-SER-5 the decoded layered frame renders the same pixels as the original`() async throws {
        for layout in bothPassLayouts {
            let renderer = try await LayerGPUTests.renderer(layout.restrictions)
            for raised in [false, true] {
                let frame = try Self.layered(raised: raised)
                let decoded = try Self.replayed(frame)
                let original = try renderer.render(frame, target: Self.target)
                let replayed = try renderer.render(decoded, target: Self.target)
                #expect(try matchesExactly(replayed, original), "raised \(raised) in \(layout.passes)")
                #expect(replayed.sha256 == original.sha256 && renderer.counters.renderPasses == layout.passes)
                // The picture holds the layers: without the overlay, and without the second ground, it is another.
                var bare = decoded
                bare.overlayLayers = []
                #expect(try !matchesExactly(try renderer.render(bare, target: Self.target), original), "raised \(raised) in \(layout.passes)")
                bare = decoded
                bare.tileLayers.removeLast()
                #expect(try !matchesExactly(try renderer.render(bare, target: Self.target), original), "raised \(raised) in \(layout.passes)")
            }
        }
    }

    @Test(.requiresGPU) func `E-SER-5 control a file with one run's look changed renders different pixels`() async throws {
        let renderer = try await LayerGPUTests.renderer()
        let frame = try Self.layered(raised: false)
        let text = String(decoding: try Files.encode(Self.scene(frame)), as: UTF8.self)
        // The second ground layer's one run: white, dark, white.
        #expect(Files.occurrences(of: "\"looks\": [0, 1, 0]", in: text) == 1)
        // Broken: its first tile shows the look of the tile beside it.
        let edited = text.replacingOccurrences(of: "\"looks\": [0, 1, 0]", with: "\"looks\": [1, 1, 0]")
        let broken = try #require(try Files.decode(edited).view(named: "main")).frame
        #expect(broken.tileLayers[1].tile(at: LatticePoint(i: 0, j: 0)) == Self.tile(0, 0, Self.dark))
        let original = try renderer.render(frame, target: Self.target)
        let control = try GoldenCheck.control(
            try renderer.render(broken, target: Self.target), against: original, tier: .nearExact(.exact),
            breaking: "one tile of a run shows the look of the tile beside it")
        #expect(control.passed, "\(control.summary)")
        // The control differs from the happy case in that one index alone: the file as written replays exactly.
        let replayed = try #require(try Files.decode(text).view(named: "main")).frame
        #expect(try matchesExactly(try renderer.render(replayed, target: Self.target), original))
    }

    @Test func `E-SER-5 a row with a gap writes two runs and an empty layer writes none`() throws {
        let gap = try TileLayer(bounds: GridBounds(i: 0...7, j: 0...7)).edit(setting: [Self.tile(0, 0), Self.tile(1, 0, Self.other, level: 2), Self.tile(3, 0)])
        let empty = TileLayer(bounds: GridBounds(i: -3...4, j: 5...6)).snapshot()
        let scene = SceneFile(
            layers: [SceneTileLayer(name: "gap", snapshot: gap), SceneTileLayer(name: "empty", snapshot: empty)],
            views: [SceneView(name: "v", target: Self.target, frame: FrameDescription(tileLayers: [empty], overlayLayers: [empty]))])
        let bytes = try Files.encode(scene)
        let text = String(decoding: bytes, as: UTF8.self)
        // The gap's layer, as the Decision spells it: a palette of two looks, a run of two and a run of one.
        #expect(Files.occurrences(of: "\"at\": [", in: text) == 2 && text.contains("\"at\": [0, 0]") && text.contains("\"at\": [3, 0]"))
        #expect(text.contains("\"levels\": [0, 2]") && text.contains("\"looks\": [0, 1]") && text.contains("\"levels\": [0]") && text.contains("\"looks\": [0]"))
        #expect(Files.occurrences(of: "\"fill\": {", in: text) == 2 && !text.contains("\"level\":"))
        // The same layer written compactly is the same layer.
        let compact = Self.layer(
            name: "gap", palette: "\(Self.lookText), \(Self.otherText)",
            runs: "\(Self.run(0, 0, looks: "0, 1", levels: "0, 2")), \(Self.run(3, 0))")
        let hand = try Files.decode(Self.file(compact, tileLayers: "\"gap\""))
        #expect(Self.sameTiles(hand.layers[0].snapshot, gap))
        #expect(String(decoding: try Files.encode(hand), as: UTF8.self).contains("\"at\": [3, 0]"))
        // The empty layer: its bounds and nothing else, and it is still a layer a frame may name.
        #expect(text.contains("\"name\": \"empty\",\n      \"palette\": [],\n      \"runs\": []\n"))
        #expect(text.contains("\"i\": [-3, 4]") && text.contains("\"j\": [5, 6]"))
        let decoded = try Files.decode(bytes)
        let read = try #require(decoded.layers[1].snapshot)
        #expect(read.tileCount == 0 && read.maxLevel == 0 && read.bounds == empty.bounds && read.chunks.isEmpty && read.version == 0)
        #expect(decoded.views[0].frame.tileLayers == [read] && decoded.views[0].frame.overlayLayers == [read])
        #expect(Self.sameTiles(decoded.layers[0].snapshot, gap) && decoded.layers[0].snapshot?.tileCount == 3)
        #expect(try Files.encode(decoded) == bytes)
        // Nothing is written for an empty place: two tiles at the ends of 256 by 256 are two runs and no more.
        let far = try TileLayer(bounds: GridBounds(i: 0...255, j: 0...255)).edit(setting: [Self.tile(0, 0), Self.tile(255, 255)])
        let sparse = try Files.encode(SceneFile(layers: [SceneTileLayer(name: "far", snapshot: far)]))
        #expect(sparse.count < 1000 && Files.occurrences(of: "\"at\": [", in: String(decoding: sparse, as: UTF8.self)) == 2)
        #expect(Self.sameTiles(try Files.decode(sparse).layers[0].snapshot, far))
    }

    @Test func `E-SER-5 1000 seeded layered scenes round-trip`() throws {
        var random = SplitMix64(seed: 0x4845_0149)
        var tiles = 0, named = 0, bare = 0
        for number in 0..<1000 {
            var snapshots = [TileLayer.Snapshot]()
            for _ in 0..<Int.random(in: 0...3, using: &random) {
                snapshots.append(try Content.randomLayer(&random).snapshot())
            }
            var views = [SceneView]()
            for index in 0..<Int.random(in: 1...2, using: &random) {
                var lists = [[TileLayer.Snapshot]]()
                for _ in 0..<2 {
                    lists.append(snapshots.filter { _ in random.next() % 2 == 0 })
                }
                views.append(SceneView(name: "v\(index)", target: RenderTarget(width: 4, height: 4), frame: FrameDescription(tileLayers: lists[0], overlayLayers: lists[1])))
            }
            // Some layers are given with a name, the rest are collected from the frames; now and then a layer
            // without content is among them.
            var given = [SceneTileLayer]()
            for (place, snapshot) in snapshots.enumerated() where random.next() % 2 == 0 {
                given.append(SceneTileLayer(name: "given-\(place)", snapshot: snapshot))
            }
            if random.next() % 4 == 0 {
                given.append(SceneTileLayer(name: "bare"))
                bare += 1
            }
            let scene = SceneFile(layers: given, views: views)
            let bytes = try Files.encode(scene)
            let decoded = try Files.decode(bytes)
            #expect(try Files.encode(decoded) == bytes, "scene \(number)")
            #expect(decoded.layers.map(\.name) == scene.layers.map(\.name), "scene \(number)")
            for (read, written) in zip(decoded.layers, scene.layers) {
                #expect(Self.sameTiles(read.snapshot, written.snapshot), "scene \(number) \(read.name)")
                tiles += read.snapshot?.tileCount ?? 0
            }
            #expect(Self.places(decoded) == Self.places(scene), "scene \(number)")
            named += Self.places(scene).joined().joined().count
        }
        #expect(tiles > 20_000 && named > 1000 && bare > 150, "\(tiles) tiles, \(named) names, \(bare) bare")
    }

    // MARK: Refusals on read

    @Test func `E-SER-5 a version-10 file with layer content is refused at its path`() throws {
        let ten = Files.boxBase.replacingOccurrences(of: "\"layers\": []", with: "\"layers\": [{\"name\": \"a\"}]")
        #expect(Files.failure(ten) == nil && ten.contains("\"version\": 10") && ten.contains("\"camera\": null, "))
        for key in ["tileLayers", "overlayLayers"] {
            for list in ["[]", "[\"a\"]"] {
                let named = ten.replacingOccurrences(of: "\"camera\": null, ", with: "\"camera\": null, \"\(key)\": \(list), ")
                #expect(Files.failure(named) == .invalidSceneFile(path: "views[0].frame.\(key)", reason: "unknown key"), "\(key) \(list)")
            }
        }
        let content = ["bounds": "null", "palette": "[]", "runs": "[]"]
        for (key, value) in content {
            let layered = ten.replacingOccurrences(of: "{\"name\": \"a\"}", with: "{\"name\": \"a\", \"\(key)\": \(value)}")
            #expect(Files.failure(layered) == .invalidSceneFile(path: "layers[0].\(key)", reason: "unknown key"), "\(key)")
        }
        // A whole layer of version 11 in a version-10 file: its first key that version 10 does not know.
        let whole = ten.replacingOccurrences(of: "{\"name\": \"a\"}", with: Self.layer(name: "a"))
        #expect(Files.failure(whole) == .invalidSceneFile(path: "layers[0].bounds", reason: "unknown key"))
        // And version 11 always says all of it: a layer that is a name alone is version 10's.
        #expect(Files.failure(Self.file("{\"name\": \"g\"}", tileLayers: "")) == .invalidSceneFile(path: "layers[0].bounds", reason: "missing"))
        for key in ["tileLayers", "overlayLayers"] {
            let without = Files.current().replacingOccurrences(of: "\"\(key)\": [], ", with: "")
            #expect(without != Files.current() && Files.failure(without) == .invalidSceneFile(path: "views[0].frame.\(key)", reason: "missing"), "\(key)")
        }
    }

    @Test func `E-SER-5 a layer with a missing unknown or malformed key is refused`() throws {
        let path = "layers[0]"
        func failure(_ layer: String) -> EngineError? { Files.failure(Self.file(layer)) }
        #expect(failure(Self.layer()) == nil)
        // Each key of a layer, of a run and of a palette entry, missing.
        let whole = Self.layer()
        for (key, text) in [("bounds", "\"bounds\": \(Self.boundsText), "), ("name", "\"name\": \"g\", "), ("palette", "\"palette\": [\(Self.lookText)], ")] {
            #expect(whole.contains(text) && failure(whole.replacingOccurrences(of: text, with: "")) == .invalidSceneFile(path: "\(path).\(key)", reason: "missing"), "\(key)")
        }
        #expect(failure(whole.replacingOccurrences(of: ", \"runs\": [\(Self.run(0, 0))]", with: "")) == .invalidSceneFile(path: "\(path).runs", reason: "missing"))
        #expect(failure(Self.layer(runs: "{\"levels\": [0], \"looks\": [0]}")) == .invalidSceneFile(path: "\(path).runs[0].at", reason: "missing"))
        #expect(failure(Self.layer(runs: "{\"at\": [0, 0], \"looks\": [0]}")) == .invalidSceneFile(path: "\(path).runs[0].levels", reason: "missing"))
        #expect(failure(Self.layer(runs: "{\"at\": [0, 0], \"levels\": [0]}")) == .invalidSceneFile(path: "\(path).runs[0].looks", reason: "missing"))
        for key in ["cliff", "crossfade", "desaturate", "dim", "fill", "overlay"] {
            let value = key == "fill" ? "{\"color\": [1, 2, 3, 4]}" : key == "desaturate" || key == "dim" ? "0" : "null"
            let comma = key == "overlay" ? ", \"\(key)\": \(value)" : "\"\(key)\": \(value), "
            #expect(Self.lookText.contains(comma), "\(key)")
            let palette = Self.lookText.replacingOccurrences(of: comma, with: "")
            #expect(failure(Self.layer(palette: palette)) == .invalidSceneFile(path: "\(path).palette[0].\(key)", reason: "missing"), "\(key)")
        }
        // An unknown key in each; a palette entry is a tile without its place, so `at` and `level` are unknown there.
        #expect(failure(whole.replacingOccurrences(of: "\"name\"", with: "\"chunks\": [], \"name\"")) == .invalidSceneFile(path: "\(path).chunks", reason: "unknown key"))
        #expect(failure(Self.layer(runs: "{\"at\": [0, 0], \"levels\": [0], \"looks\": [0], \"count\": 1}")) == .invalidSceneFile(path: "\(path).runs[0].count", reason: "unknown key"))
        for extra in ["\"at\": [0, 0]", "\"level\": 0"] {
            let palette = Self.lookText.replacingOccurrences(of: "{\"cliff\"", with: "{\(extra), \"cliff\"")
            let key = extra.hasPrefix("\"at\"") ? "at" : "level"
            #expect(failure(Self.layer(palette: palette)) == .invalidSceneFile(path: "\(path).palette[0].\(key)", reason: "unknown key"), "\(key)")
        }
        // Bounds: an object of two pairs of integers.
        let ends = "expected the low and the high end"
        #expect(failure(Self.layer(bounds: "{\"i\": [0], \"j\": [0, 7]}")) == .invalidSceneFile(path: "\(path).bounds.i", reason: ends))
        #expect(failure(Self.layer(bounds: "{\"i\": [0, 7, 9], \"j\": [0, 7]}")) == .invalidSceneFile(path: "\(path).bounds.i", reason: ends))
        #expect(failure(Self.layer(bounds: "{\"i\": [0, 7], \"j\": []}")) == .invalidSceneFile(path: "\(path).bounds.j", reason: ends))
        #expect(failure(Self.layer(bounds: "{\"i\": [0, 7]}")) == .invalidSceneFile(path: "\(path).bounds.j", reason: "missing"))
        #expect(failure(Self.layer(bounds: "{\"j\": [0, 7]}")) == .invalidSceneFile(path: "\(path).bounds.i", reason: "missing"))
        #expect(failure(Self.layer(bounds: "{\"h\": [0, 7], \"i\": [0, 7], \"j\": [0, 7]}")) == .invalidSceneFile(path: "\(path).bounds.h", reason: "unknown key"))
        #expect(failure(Self.layer(bounds: "7")) == .invalidSceneFile(path: "\(path).bounds", reason: "expected an object"))
        #expect(failure(Self.layer(bounds: "[0, 7, 0, 7]")) == .invalidSceneFile(path: "\(path).bounds", reason: "expected an object"))
        #expect(Files.path(of: failure(Self.layer(bounds: "{\"i\": 7, \"j\": [0, 7]}"))) == "\(path).bounds.i")
        // A float, a string or a number past `Int` where an integer belongs.
        #expect(Files.path(of: failure(Self.layer(bounds: "{\"i\": [0, 7.5], \"j\": [0, 7]}"))) == "\(path).bounds.i[1]")
        #expect(Files.path(of: failure(Self.layer(bounds: "{\"i\": [0, 7], \"j\": [\"0\", 7]}"))) == "\(path).bounds.j[0]")
        #expect(Files.path(of: failure(Self.layer(bounds: "{\"i\": [0, 9223372036854775808], \"j\": [0, 7]}"))) == "\(path).bounds.i[1]")
        #expect(Files.path(of: failure(Self.layer(runs: "{\"at\": [0.5, 0], \"levels\": [0], \"looks\": [0]}"))) == "\(path).runs[0].at[0]")
        #expect(Files.path(of: failure(Self.layer(runs: "{\"at\": [0, 1e0], \"levels\": [0], \"looks\": [0]}"))) == "\(path).runs[0].at[1]")
        #expect(Files.path(of: failure(Self.layer(runs: Self.run(0, 0, levels: "0.5")))) == "\(path).runs[0].levels[0]")
        #expect(Files.path(of: failure(Self.layer(runs: Self.run(0, 0, looks: "0.0")))) == "\(path).runs[0].looks[0]")
        #expect(Files.path(of: failure(Self.layer(runs: Self.run(0, 0, looks: "\"0\"")))) == "\(path).runs[0].looks[0]")
        #expect(failure(Self.layer(runs: "{\"at\": [0], \"levels\": [0], \"looks\": [0]}")) == .invalidSceneFile(path: "\(path).runs[0].at", reason: "expected i and j"))
        #expect(failure(Self.layer(runs: "{\"at\": [0, 0, 0], \"levels\": [0], \"looks\": [0]}")) == .invalidSceneFile(path: "\(path).runs[0].at", reason: "expected i and j"))
        // The lists are lists, and their elements objects.
        #expect(failure(whole.replacingOccurrences(of: "\"palette\": [\(Self.lookText)]", with: "\"palette\": {}")) == .invalidSceneFile(path: "\(path).palette", reason: "expected an array"))
        #expect(failure(whole.replacingOccurrences(of: "\"runs\": [\(Self.run(0, 0))]", with: "\"runs\": 1")) == .invalidSceneFile(path: "\(path).runs", reason: "expected an array"))
        #expect(failure(Self.layer(runs: "7")) == .invalidSceneFile(path: "\(path).runs[0]", reason: "expected an object"))
        #expect(failure(Self.layer(palette: "7")) == .invalidSceneFile(path: "\(path).palette[0]", reason: "expected an object"))
        #expect(failure(Self.layer(runs: "{\"at\": [0, 0], \"levels\": 0, \"looks\": [0]}")) == .invalidSceneFile(path: "\(path).runs[0].levels", reason: "expected an array"))
        #expect(failure("7") == .invalidSceneFile(path: path, reason: "expected an object"))
        // A palette entry is held to a tile's own spelling: a fill of one kind.
        #expect(Files.path(of: failure(Self.layer(palette: Self.lookText.replacingOccurrences(of: "{\"color\": [1, 2, 3, 4]}", with: "{}")))) == "\(path).palette[0].fill")
        #expect(Files.path(of: failure(Self.layer(palette: Self.lookText.replacingOccurrences(of: "[1, 2, 3, 4]", with: "[1, 2, 3, 256]")))) == "\(path).palette[0].fill.color[3]")
        // Two layers of one name, with content or without.
        #expect(Files.failure(Self.file("\(Self.layer()), \(Self.layer())")) == .invalidSceneFile(path: "layers[1].name", reason: "duplicate name \"g\""))
        #expect(Files.failure(Self.file("\(Self.layer()), \(Self.layer(name: ""))")) == .invalidSceneFile(path: "layers[1].name", reason: "empty"))
    }

    @Test func `E-SER-5 bounds whose lower end is above the upper are refused and do not trap`() throws {
        let limit = GridBounds.limit
        #expect(limit == 4_503_599_627_370_496)
        func failure(_ bounds: String) -> EngineError? { Files.failure(Self.file(Self.layer(bounds: bounds))) }
        #expect(failure("{\"i\": [3, 2], \"j\": [0, 7]}") == .invalidSceneFile(path: "layers[0].bounds.i", reason: "3 is above 2"))
        #expect(failure("{\"i\": [0, 7], \"j\": [1, 0]}") == .invalidSceneFile(path: "layers[0].bounds.j", reason: "1 is above 0"))
        #expect(failure("{\"i\": [9223372036854775807, -9223372036854775808], \"j\": [0, 7]}")
            == .invalidSceneFile(path: "layers[0].bounds.i", reason: "9223372036854775807 is above -9223372036854775808"))
        // One tile wide is a range.
        #expect(failure("{\"i\": [0, 0], \"j\": [0, 0]}") == nil)
        // Past what `GridBounds` holds: it would clamp them, and the file would be written back with other bounds.
        let outside = "outside -4503599627370496...4503599627370496"
        #expect(failure("{\"i\": [0, 4503599627370497], \"j\": [0, 7]}") == .invalidSceneFile(path: "layers[0].bounds.i", reason: outside))
        #expect(failure("{\"i\": [-4503599627370497, 7], \"j\": [0, 7]}") == .invalidSceneFile(path: "layers[0].bounds.i", reason: outside))
        #expect(failure("{\"i\": [0, 7], \"j\": [0, 9223372036854775807]}") == .invalidSceneFile(path: "layers[0].bounds.j", reason: outside))
        #expect(failure("{\"i\": [0, 7], \"j\": [-9223372036854775808, 0]}") == .invalidSceneFile(path: "layers[0].bounds.j", reason: outside))
        // Exactly at the limit they are read.
        #expect(failure("{\"i\": [-\(limit), \(limit)], \"j\": [-\(limit), \(limit)]}") == nil)
        #expect(failure("{\"i\": [0, \(limit)], \"j\": [-\(limit), 0]}") == nil)
    }

    @Test func `E-SER-5 a run outside the rules is refused at its path`() throws {
        let run = "layers[0].runs[0]"
        let two = "\(Self.lookText), \(Self.otherText)"
        func failure(_ runs: String, palette: String = Self.lookText) -> EngineError? { Files.failure(Self.file(Self.layer(palette: palette, runs: runs))) }
        #expect(failure(Self.run(0, 0, looks: "0, 0, 0", levels: "0, 1, 255")) == nil)
        // A look that is not a place in the palette: below it, and its count.
        #expect(failure(Self.run(0, 0, looks: "-1")) == .invalidSceneFile(path: "\(run).looks[0]", reason: "-1 is not one of the layer's 1 palette entries"))
        #expect(failure(Self.run(0, 0, looks: "1")) == .invalidSceneFile(path: "\(run).looks[0]", reason: "1 is not one of the layer's 1 palette entries"))
        #expect(failure(Self.run(0, 0, looks: "0, 1, 2", levels: "0, 0, 0"), palette: two) == .invalidSceneFile(path: "\(run).looks[2]", reason: "2 is not one of the layer's 2 palette entries"))
        #expect(failure(Self.run(0, 0, looks: "0, 1", levels: "0, 0"), palette: two) == nil)
        // A level for each look, and at least one tile.
        #expect(failure(Self.run(0, 0, looks: "0, 0", levels: "0")) == .invalidSceneFile(path: "\(run).levels", reason: "1 levels for 2 looks"))
        #expect(failure(Self.run(0, 0, looks: "0", levels: "0, 0")) == .invalidSceneFile(path: "\(run).levels", reason: "2 levels for 1 looks"))
        #expect(failure(Self.run(0, 0, looks: "0", levels: "")) == .invalidSceneFile(path: "\(run).levels", reason: "0 levels for 1 looks"))
        #expect(failure(Self.run(0, 0, looks: "", levels: "")) == .invalidSceneFile(path: "\(run).looks", reason: "a run holds at least one tile"))
        #expect(failure(Self.run(0, 0, looks: "", levels: "0")) == .invalidSceneFile(path: "\(run).looks", reason: "a run holds at least one tile"))
        // A level outside a tile's range: the layer's own rule, named by the run and the tile's place in it.
        let high = Tile.maximumLevel + 1
        #expect(failure(Self.run(0, 0, levels: "-1")) == .invalidSceneFile(path: run, reason: "tile 0: its level -1 is outside 0...255"))
        #expect(failure(Self.run(0, 0, looks: "0, 0", levels: "255, \(high)")) == .invalidSceneFile(path: run, reason: "tile 1: its level 256 is outside 0...255"))
        #expect(failure(Self.run(0, 0, levels: "9223372036854775807")) == .invalidSceneFile(path: run, reason: "tile 0: its level 9223372036854775807 is outside 0...255"))
        #expect(failure("\(Self.run(0, 0, looks: "0, 0", levels: "0, 0")), \(Self.run(0, 1, levels: "-1"))") == .invalidSceneFile(path: "layers[0].runs[1]", reason: "tile 0: its level -1 is outside 0...255"))
        #expect(failure("\(Self.run(0, 0, looks: "0, 0", levels: "0, 300")), \(Self.run(0, 1))") == .invalidSceneFile(path: run, reason: "tile 1: its level 300 is outside 0...255"))
        // A tile outside the bounds: the first of a run, the last of one, on each side.
        let outside = "it is outside the layer's bounds"
        #expect(failure(Self.run(-1, 0)) == .invalidSceneFile(path: run, reason: "tile 0: \(outside)"))
        #expect(failure(Self.run(0, -1)) == .invalidSceneFile(path: run, reason: "tile 0: \(outside)"))
        #expect(failure(Self.run(0, 8)) == .invalidSceneFile(path: run, reason: "tile 0: \(outside)"))
        #expect(failure(Self.run(8, 0)) == .invalidSceneFile(path: run, reason: "tile 0: \(outside)"))
        #expect(failure(Self.run(6, 0, looks: "0, 0, 0", levels: "0, 0, 0")) == .invalidSceneFile(path: run, reason: "tile 2: \(outside)"))
        #expect(failure(Self.run(6, 0, looks: "0, 0", levels: "0, 0")) == nil && failure(Self.run(7, 7)) == nil)
        #expect(failure("\(Self.run(0, 0)), \(Self.run(2, 0)), \(Self.run(7, 3, looks: "0, 0", levels: "0, 0"))") == .invalidSceneFile(path: "layers[0].runs[2]", reason: "tile 1: \(outside)"))
        #expect(failure(Self.run(.max, 0)) == .invalidSceneFile(path: run, reason: "tile 0: \(outside)"))
        // Runs out of walk order: an earlier place in the row, an earlier row, the same place.
        let order = "the run begins at or before the end of the run before it; runs go row by row, then along i"
        #expect(failure("\(Self.run(2, 0)), \(Self.run(0, 0))") == .invalidSceneFile(path: "layers[0].runs[1].at", reason: order))
        #expect(failure("\(Self.run(0, 1)), \(Self.run(0, 0))") == .invalidSceneFile(path: "layers[0].runs[1].at", reason: order))
        #expect(failure("\(Self.run(0, 1)), \(Self.run(5, 0))") == .invalidSceneFile(path: "layers[0].runs[1].at", reason: order))
        #expect(failure("\(Self.run(3, 3)), \(Self.run(3, 3))") == .invalidSceneFile(path: "layers[0].runs[1].at", reason: order))
        #expect(failure("\(Self.run(0, 0)), \(Self.run(4, 0)), \(Self.run(3, 0))") == .invalidSceneFile(path: "layers[0].runs[2].at", reason: order))
        // Two runs that overlap by one tile say one place twice.
        #expect(failure("\(Self.run(0, 0, looks: "0, 0, 0", levels: "0, 0, 0")), \(Self.run(2, 0))") == .invalidSceneFile(path: "layers[0].runs[1].at", reason: order))
        // Past the last tile of the run before, in the row or in a later row whatever its place, they are read.
        #expect(failure("\(Self.run(0, 0, looks: "0, 0, 0", levels: "0, 0, 0")), \(Self.run(3, 0))") == nil)
        #expect(failure("\(Self.run(5, 0)), \(Self.run(0, 1))") == nil)
        // A run whose end is past `Int`: reported, never computed.
        #expect(failure(Self.run(.max, 0, looks: "0, 0", levels: "0, 0")) == .invalidSceneFile(path: run, reason: "the run ends past the integer range"))
        #expect(failure(Self.run(.max - 1, 0, looks: "0, 0, 0", levels: "0, 0, 0")) == .invalidSceneFile(path: run, reason: "the run ends past the integer range"))
        #expect(failure(Self.run(.max - 1, 0, looks: "0, 0", levels: "0, 0")) == .invalidSceneFile(path: run, reason: "tile 0: \(outside)"))
    }

    @Test func `E-SER-5 a palette entry no run uses is refused`() throws {
        let unused = "no run uses this palette entry"
        let two = "\(Self.lookText), \(Self.otherText)"
        #expect(Files.failure(Self.file(Self.layer(palette: two))) == .invalidSceneFile(path: "layers[0].palette[1]", reason: unused))
        #expect(Files.failure(Self.file(Self.layer(palette: two, runs: Self.run(0, 0, looks: "1")))) == .invalidSceneFile(path: "layers[0].palette[0]", reason: unused))
        #expect(Files.failure(Self.file(Self.layer(palette: two, runs: ""))) == .invalidSceneFile(path: "layers[0].palette[0]", reason: unused))
        #expect(Files.failure(Self.file(Self.layer(palette: two, runs: Self.run(0, 0, looks: "1, 0", levels: "0, 0")))) == nil)
        // In the second layer, by its own place.
        #expect(Files.failure(Self.file("\(Self.layer()), \(Self.layer(name: "h", palette: two))")) == .invalidSceneFile(path: "layers[1].palette[1]", reason: unused))
    }

    @Test func `E-SER-5 a frame that names an unknown layer or one without content is refused`() throws {
        let bare = "{\"bounds\": null, \"name\": \"bare\", \"palette\": [], \"runs\": []}"
        let layers = "\(Self.layer()), \(bare)"
        #expect(Files.failure(Self.file(layers, tileLayers: "\"g\"", overlayLayers: "\"g\", \"g\"")) == nil)
        #expect(Files.failure(Self.file(layers, tileLayers: "\"nope\"")) == .invalidSceneFile(path: "views[0].frame.tileLayers[0]", reason: "no layer is named \"nope\""))
        #expect(Files.failure(Self.file(layers, tileLayers: "\"g\", \"G\"")) == .invalidSceneFile(path: "views[0].frame.tileLayers[1]", reason: "no layer is named \"G\""))
        #expect(Files.failure(Self.file(layers, overlayLayers: "\"g\", \"bare\"")) == .invalidSceneFile(path: "views[0].frame.overlayLayers[1]", reason: "the layer \"bare\" has no content"))
        #expect(Files.failure(Self.file(layers, tileLayers: "\"bare\"")) == .invalidSceneFile(path: "views[0].frame.tileLayers[0]", reason: "the layer \"bare\" has no content"))
        #expect(Files.failure(Self.file("", tileLayers: "\"g\"")) == .invalidSceneFile(path: "views[0].frame.tileLayers[0]", reason: "no layer is named \"g\""))
        // A name is a string, and the lists are lists.
        #expect(Files.failure(Self.file(layers, tileLayers: "0")) == .invalidSceneFile(path: "views[0].frame.tileLayers[0]", reason: "expected a string"))
        #expect(Files.failure(Self.file(layers, overlayLayers: "\"g\", null")) == .invalidSceneFile(path: "views[0].frame.overlayLayers[1]", reason: "expected a string"))
        let listless = Self.file(layers).replacingOccurrences(of: "\"tileLayers\": [\"g\"]", with: "\"tileLayers\": \"g\"")
        #expect(Files.failure(listless) == .invalidSceneFile(path: "views[0].frame.tileLayers", reason: "expected an array"))
        // Unnamed, a layer without content is read and written back.
        #expect(try Files.decode(Self.file(layers)).layers.map { $0.snapshot == nil } == [false, true])
    }

    @Test func `E-SER-5 a layer without bounds that holds a palette or a run is refused`() throws {
        func bare(palette: String = "", runs: String = "") -> EngineError? {
            Files.failure(Self.file("{\"bounds\": null, \"name\": \"g\", \"palette\": [\(palette)], \"runs\": [\(runs)]}", tileLayers: ""))
        }
        let reason = "a layer without bounds holds no tiles"
        #expect(bare() == nil)
        #expect(bare(palette: Self.lookText) == .invalidSceneFile(path: "layers[0].palette", reason: reason))
        #expect(bare(runs: Self.run(0, 0)) == .invalidSceneFile(path: "layers[0].runs", reason: reason))
        #expect(bare(palette: Self.lookText, runs: Self.run(0, 0)) == .invalidSceneFile(path: "layers[0].palette", reason: reason))
        // Its lists are still held to being lists.
        #expect(Files.failure(Self.file("{\"bounds\": null, \"name\": \"g\", \"palette\": 0, \"runs\": []}", tileLayers: "")) == .invalidSceneFile(path: "layers[0].palette", reason: "expected an array"))
        #expect(Files.failure(Self.file("{\"bounds\": null, \"name\": \"g\", \"palette\": []}", tileLayers: "")) == .invalidSceneFile(path: "layers[0].runs", reason: "missing"))
    }

    // MARK: Refusals on write

    @Test func `E-SER-5 a frame snapshot that is not among the file's layers is refused on encode`() throws {
        let first = try LayerPlanTests.snapshot([Self.tile(0, 0)]), second = try LayerPlanTests.snapshot([Self.tile(1, 1)])
        let reason = "the snapshot is not one of the scene's layers"
        let views = [
            SceneView(name: "a", target: Self.target, frame: FrameDescription(tileLayers: [first])),
            SceneView(name: "b", target: Self.target, frame: FrameDescription(tileLayers: [first], overlayLayers: [second])),
        ]
        // A view added by hand after the scene was made: its layer is not the scene's.
        var scene = SceneFile(views: [views[0]])
        #expect(Files.encodeFailure(scene) == nil && scene.layers.count == 1)
        scene.views.append(views[1])
        #expect(Files.encodeFailure(scene) == .invalidSceneFile(path: "views[1].frame.overlayLayers[0]", reason: reason))
        // The same views through the initialiser encode: it collects both.
        let collected = SceneFile(views: views)
        #expect(collected.layers.map(\.snapshot) == [first, second] && Files.encodeFailure(collected) == nil)
        // A layer taken away afterwards: the frame that names it is refused, at the name's place.
        var short = collected
        short.layers.removeFirst()
        #expect(Files.encodeFailure(short) == .invalidSceneFile(path: "views[0].frame.tileLayers[0]", reason: reason))
        var later = SceneFile(views: [SceneView(name: "c", target: Self.target, frame: FrameDescription(tileLayers: [first, first, second]))])
        later.layers.removeLast()
        #expect(Files.encodeFailure(later) == .invalidSceneFile(path: "views[0].frame.tileLayers[2]", reason: reason))
        // A layer whose snapshot was taken out is a layer without content, which no frame can name.
        var emptied = collected
        emptied.layers[1].snapshot = nil
        #expect(Files.encodeFailure(emptied) == .invalidSceneFile(path: "views[1].frame.overlayLayers[0]", reason: reason))
        // An edit after the scene was made is another snapshot: the scene still holds the version it named.
        let layer = TileLayer(bounds: GridBounds(i: 0...7, j: 0...7))
        var edited = SceneFile(view: SceneView(name: "d", target: Self.target, frame: FrameDescription(tileLayers: [try layer.edit(setting: [Self.tile(0, 0)])])))
        edited.views[0].frame.tileLayers = [try layer.edit(setting: [Self.tile(1, 0)])]
        #expect(Files.encodeFailure(edited) == .invalidSceneFile(path: "views[0].frame.tileLayers[0]", reason: reason))
    }

    // MARK: Edges

    @Test func `E-SER-5 a layer without content round-trips as null bounds`() throws {
        let scene = SceneFile(layers: [SceneTileLayer(name: "only")])
        #expect(scene.layers[0].snapshot == nil)
        let bytes = try Files.encode(scene)
        #expect(String(decoding: bytes, as: UTF8.self) == """
            {
              "format": "hearth-scene",
              "layers": [
                {
                  "bounds": null,
                  "name": "only",
                  "palette": [],
                  "runs": []
                }
              ],
              "masks": [],
              "version": 11,
              "views": []
            }

            """)
        let decoded = try Files.decode(bytes)
        #expect(decoded == scene && decoded.layers[0].snapshot == nil)
        #expect(try Files.encode(decoded) == bytes)
        // A layer read from an earlier version is such a layer.
        let earlier = try Files.decode(try Files.fixture(version: 1))
        #expect(earlier.layers.map(\.name) == ["ground", "overlay"] && earlier.layers.allSatisfy { $0.snapshot == nil })
        #expect(Files.occurrences(of: "\"bounds\": null", in: String(decoding: try Files.encode(earlier), as: UTF8.self)) == 2)
        // Beside a layer with content it keeps its place.
        let snapshot = try LayerPlanTests.snapshot([Self.tile(0, 0)])
        let mixed = SceneFile(layers: [SceneTileLayer(name: "a"), SceneTileLayer(name: "b", snapshot: snapshot), SceneTileLayer(name: "c")])
        let read = try Files.decode(try Files.encode(mixed))
        #expect(read.layers.map(\.name) == ["a", "b", "c"] && read.layers.map { $0.snapshot == nil } == [true, false, true])
    }

    @Test func `E-SER-5 a layer at the ends of what bounds hold`() throws {
        let limit = GridBounds.limit
        // Bounds are clamped to the limit when they are made, so the widest layer is the limit's.
        let widest = GridBounds(i: .min ... .max, j: .min ... .max)
        #expect(widest == GridBounds(i: -limit...limit, j: -limit...limit))
        let tiles = [
            Self.tile(-limit, -limit), Self.tile(-1, -1, Self.other), Self.tile(0, 0), Self.tile(limit - 1, 0), Self.tile(limit, 0, Self.other, level: 3),
            Self.tile(limit, limit),
        ]
        let snapshot = try TileLayer(bounds: widest).edit(setting: tiles)
        let scene = SceneFile(layers: [SceneTileLayer(name: "wide", snapshot: snapshot)])
        let bytes = try Files.encode(scene)
        let text = String(decoding: bytes, as: UTF8.self)
        #expect(text.contains("\"i\": [-4503599627370496, 4503599627370496]") && text.contains("\"j\": [-4503599627370496, 4503599627370496]"))
        // A run that ends at the limit: two tiles from the place before it.
        #expect(text.contains("\"at\": [4503599627370495, 0]") && text.contains("\"at\": [-4503599627370496, -4503599627370496]"))
        #expect(Files.occurrences(of: "\"at\": [", in: text) == 5)
        let read = try #require(try Files.decode(bytes).layers[0].snapshot)
        #expect(Self.sameTiles(read, snapshot) && read.bounds == widest && read.tileCount == 6 && read.maxLevel == 3)
        for tile in tiles {
            #expect(read.tile(at: tile.at) == tile, "\(tile.at)")
        }
        #expect(read.tile(at: LatticePoint(i: limit, j: -limit)) == nil)
        #expect(try Files.encode(try Files.decode(bytes)) == bytes)
        // One place wide, at the limit.
        let corner = try TileLayer(bounds: GridBounds(i: limit...limit, j: -limit ... -limit)).edit(setting: [Self.tile(limit, -limit)])
        let single = try Files.encode(SceneFile(layers: [SceneTileLayer(name: "corner", snapshot: corner)]))
        #expect(Self.sameTiles(try Files.decode(single).layers[0].snapshot, corner))
    }

    @Test func `E-SER-5 levels 0 and the maximum round-trip and maxLevel follows`() throws {
        let top = Tile.maximumLevel
        #expect(top == 255)
        let raised = try LayerPlanTests.snapshot([Self.tile(0, 0), Self.tile(1, 0, level: top), Self.tile(2, 0, level: 1), Self.tile(40, 40, level: top - 1)])
        let flat = try LayerPlanTests.snapshot([Self.tile(0, 0), Self.tile(1, 0)])
        let scene = SceneFile(layers: [SceneTileLayer(name: "raised", snapshot: raised), SceneTileLayer(name: "flat", snapshot: flat)])
        let bytes = try Files.encode(scene)
        #expect(String(decoding: bytes, as: UTF8.self).contains("\"levels\": [0, 255, 1]"))
        let decoded = try Files.decode(bytes)
        #expect(decoded.layers.map { $0.snapshot?.maxLevel } == [top, 0])
        #expect(decoded.layers[0].snapshot?.tile(at: LatticePoint(i: 1, j: 0))?.level == top && decoded.layers[0].snapshot?.tile(at: LatticePoint(i: 0, j: 0))?.level == 0)
        #expect(decoded.layers[0].snapshot?.tile(at: LatticePoint(i: 40, j: 40))?.level == top - 1)
        #expect(Self.sameTiles(decoded.layers[0].snapshot, raised) && Self.sameTiles(decoded.layers[1].snapshot, flat))
        // A file may say the maximum, and its highest level is the layer's.
        let hand = try Files.decode(Self.file(Self.layer(runs: Self.run(0, 0, looks: "0, 0", levels: "255, 0"))))
        #expect(hand.layers[0].snapshot?.maxLevel == top && hand.layers[0].snapshot?.tileCount == 2)
    }

    @Test func `E-SER-5 no layers one snapshot twice in a list and two names for one snapshot`() throws {
        // No layer at all.
        let none = SceneFile(view: SceneView(name: "v", target: Self.target, frame: FrameDescription()))
        #expect(none.layers.isEmpty)
        let plain = String(decoding: try Files.encode(none), as: UTF8.self)
        #expect(plain.contains("\"layers\": [],") && plain.contains("\"tileLayers\": [],") && plain.contains("\"overlayLayers\": [],"))
        #expect(try Files.decode(plain) == none)
        // One snapshot named twice by one list: one layer, its name twice.
        let snapshot = try LayerPlanTests.snapshot([Self.tile(0, 0)])
        let twice = SceneFile(view: SceneView(name: "v", target: Self.target, frame: FrameDescription(tileLayers: [snapshot, snapshot])))
        #expect(twice.layers.count == 1)
        let text = String(decoding: try Files.encode(twice), as: UTF8.self)
        #expect(text.contains("\"tileLayers\": [\"layer-0\", \"layer-0\"]"))
        let read = try Files.decode(text)
        #expect(read.layers.count == 1 && read.views[0].frame.tileLayers.count == 2 && Set(read.views[0].frame.tileLayers).count == 1)
        #expect(Self.places(read) == [[[0, 0], []]])
        // Two layers that hold one snapshot: both are written with its content, and a frame names the first.
        let named = SceneFile(
            layers: [SceneTileLayer(name: "a", snapshot: snapshot), SceneTileLayer(name: "b", snapshot: snapshot)],
            views: [SceneView(name: "v", target: Self.target, frame: FrameDescription(tileLayers: [snapshot], overlayLayers: [snapshot]))])
        #expect(named.layers.count == 2)
        let bytes = try Files.encode(named)
        let both = String(decoding: bytes, as: UTF8.self)
        #expect(Files.occurrences(of: "\"palette\": [", in: both) == 2 && both.contains("\"tileLayers\": [\"a\"]") && both.contains("\"overlayLayers\": [\"a\"]"))
        let decoded = try Files.decode(bytes)
        // Read back they are two layers of the same tiles, and the frame names the first.
        #expect(decoded.layers.count == 2 && decoded.layers[0].snapshot != decoded.layers[1].snapshot)
        #expect(Self.sameTiles(decoded.layers[0].snapshot, snapshot) && Self.sameTiles(decoded.layers[1].snapshot, snapshot))
        #expect(Self.places(decoded) == [[[0], [0]]])
        #expect(try Files.encode(decoded) == bytes)
    }

    @Test func `E-SER-5 names given to collected layers skip names already taken`() throws {
        let snapshots = try (0..<4).map { try LayerPlanTests.snapshot([Self.tile($0, 0)]) }
        let views = [
            SceneView(name: "a", target: Self.target, frame: FrameDescription(tileLayers: [snapshots[1]], overlayLayers: [snapshots[2], snapshots[0]])),
            SceneView(name: "b", target: Self.target, frame: FrameDescription(tileLayers: [snapshots[3], snapshots[1]], overlayLayers: [snapshots[2]])),
        ]
        // Given `layer-0` and `layer-2`, the collected layers take the numbers between and after them, in the
        // order first named: a view's ground list, then its overlay list, then the next view.
        let scene = SceneFile(layers: [SceneTileLayer(name: "layer-0"), SceneTileLayer(name: "layer-2", snapshot: snapshots[0])], views: views)
        #expect(scene.layers.map(\.name) == ["layer-0", "layer-2", "layer-1", "layer-3", "layer-4"])
        #expect(scene.layers.map(\.snapshot) == [nil, snapshots[0], snapshots[1], snapshots[2], snapshots[3]])
        #expect(Files.encodeFailure(scene) == nil)
        #expect(Self.places(scene) == [[[2], [3, 1]], [[4, 2], [3]]])
        #expect(Self.places(try Files.decode(try Files.encode(scene))) == Self.places(scene))
        // With nothing given they count from 0.
        let counted = SceneFile(views: views)
        #expect(counted.layers.map(\.name) == ["layer-0", "layer-1", "layer-2", "layer-3"])
        #expect(counted.layers.map(\.snapshot) == [snapshots[1], snapshots[2], snapshots[0], snapshots[3]])
        // A scene of one view through `init(view:)` is the same scene.
        #expect(SceneFile(view: views[0]) == SceneFile(views: [views[0]]) && SceneFile(view: views[0]).layers.count == 3)
        // A name far ahead is not in the way until the count reaches it.
        let ahead = SceneFile(layers: [SceneTileLayer(name: "layer-1"), SceneTileLayer(name: "layer-3")], views: views)
        #expect(ahead.layers.map(\.name) == ["layer-1", "layer-3", "layer-0", "layer-2", "layer-4", "layer-5"])
        // Without frames that name a layer, the layers are the ones given.
        #expect(SceneFile(layers: [SceneTileLayer(name: "x", snapshot: snapshots[0])]).layers.map(\.name) == ["x"])
    }

    @Test func `E-SER-5 touching runs a repeated palette entry and another palette order re-encode canonically`() throws {
        // (0, 0) and (2, 0) show one look, (1, 0) another: canonically a palette of two and one run of three.
        let snapshot = try TileLayer(bounds: GridBounds(i: 0...7, j: 0...7)).edit(setting: [Self.tile(0, 0), Self.tile(1, 0, Self.other), Self.tile(2, 0, level: 4)])
        let canonical = try Files.encode(SceneFile(
            layers: [SceneTileLayer(name: "g", snapshot: snapshot)],
            views: [SceneView(name: "v", target: RenderTarget(width: 2, height: 2), frame: FrameDescription(tileLayers: [snapshot]))]))
        let written = String(decoding: canonical, as: UTF8.self)
        #expect(written.contains("\"looks\": [0, 1, 0]") && written.contains("\"levels\": [0, 0, 4]") && Files.occurrences(of: "\"at\": [", in: written) == 1)
        // The same tiles said otherwise: the other look first, the first look twice, and three runs that touch.
        let spellings = [
            Self.layer(palette: "\(Self.otherText), \(Self.lookText), \(Self.lookText)", runs: "\(Self.run(0, 0, looks: "1")), \(Self.run(1, 0, looks: "0, 2", levels: "0, 4"))"),
            Self.layer(palette: "\(Self.lookText), \(Self.otherText)", runs: "\(Self.run(0, 0)), \(Self.run(1, 0, looks: "1")), \(Self.run(2, 0, levels: "4"))"),
            Self.layer(palette: "\(Self.lookText), \(Self.otherText), \(Self.lookText)", runs: Self.run(0, 0, looks: "2, 1, 0", levels: "0, 0, 4")),
        ]
        for (place, spelling) in spellings.enumerated() {
            let read = try Files.decode(Self.file(spelling))
            #expect(Self.sameTiles(read.layers[0].snapshot, snapshot), "spelling \(place)")
            #expect(try Files.encode(read) == canonical, "spelling \(place)")
        }
        // Keys in any order and numbers in any spelling, as everywhere in the file.
        let loose = "{\"runs\": [{\"looks\": [0, 1, 0], \"levels\": [0, 0.0e0, 4], \"at\": [0, 0]}], \"palette\": [\(Self.lookText), \(Self.otherText)], \"name\": \"g\", \"bounds\": {\"j\": [0, 7], \"i\": [0, 7]}}"
        #expect(Files.path(of: Files.failure(Self.file(loose))) == "layers[0].runs[0].levels[1]")
        #expect(try Files.encode(try Files.decode(Self.file(loose.replacingOccurrences(of: "0.0e0", with: "0")))) == canonical)
    }

    @Test func `E-SER-5 a decoded snapshot is a new version of a new layer`() throws {
        let (library, _) = TextureLibrary.fake()
        let layer = TileLayer(bounds: GridBounds(i: 0...63, j: 0...63), accountedIn: library)
        for step in 0..<5 {
            try layer.edit(setting: [Self.tile(step, step)])
        }
        let original = layer.snapshot(), empty = TileLayer(bounds: GridBounds(i: 0...3, j: 0...3), accountedIn: library)
        #expect(original.version == 5 && library.usage.layerBytes == layer.bytes + empty.bytes)
        let scene = SceneFile(layers: [SceneTileLayer(name: "edited", snapshot: original), SceneTileLayer(name: "empty", snapshot: empty.snapshot())])
        let decoded = try Files.decode(try Files.encode(scene))
        let read = try #require(decoded.layers[0].snapshot), none = try #require(decoded.layers[1].snapshot)
        // One edit filled it, whatever the original's history; a layer without tiles was never edited.
        #expect(read.version == 1 && none.version == 0 && Self.sameTiles(read, original) && Self.sameTiles(none, empty.snapshot()))
        #expect(read != original && none != empty.snapshot() && decoded != scene)
        // It is in no library's account: the account holds the two layers made here, as before.
        #expect(library.usage.layerBytes == layer.bytes + empty.bytes)
        // Decoded again it is another layer again: two reads of one file share nothing.
        let again = try #require(try Files.decode(try Files.encode(scene)).layers[0].snapshot)
        #expect(again != read && Self.sameTiles(again, read))
    }

    // MARK: E-SER-3, one spelling

    /// A scene of a ground layer, an overlay layer, hits on one mask and bars on both anchors; `reversed` edits
    /// the same tiles into its layers the other way round.
    static func carrying(reversed: Bool) throws -> SceneFile {
        let map = LayerPlanTests.map(raised: true)
        let ground = try TileLayer(bounds: GridBounds(i: -8...31, j: -8...31)).edit(setting: reversed ? map.reversed() : map)
        let marks = [OverlayPlanTests.tile(1, 1, OverlayPlanTests.valid), OverlayPlanTests.tile(2, 1, OverlayPlanTests.blocked)]
        let overlay = TileLayer(bounds: GridBounds(i: 0...7, j: 0...7))
        for tile in reversed ? marks.reversed() : marks {
            try overlay.edit(setting: [tile])
        }
        let mask = try Content.mask(width: 4, height: 4) { x, y in (x * y) % 3 != 1 }
        var quad = Quad(x: 1, y: 2, width: 30, height: 40, color: .blue)
        quad.hit = Hit(id: PickID(.max), shape: .ellipse(CanvasRect(x: 0, y: 0, width: 30, height: 40)), mask: mask)
        let sprite = Sprite(
            rect: PixelRect(x: 5, y: 5, width: 16, height: 16), layers: [SpriteLayer(fill: .color(.red))],
            hit: Hit(id: PickID(3), shape: .polygon([CanvasPoint(x: 0, y: 0), CanvasPoint(x: 16, y: 0), CanvasPoint(x: 8, y: 16)]), mask: mask))
        let bars = [
            Bar(anchor: .world(WorldPoint(x: 0.1, y: -7)), rect: PixelRect(x: 0, y: 0, width: 20, height: 3), fraction: 0.3, fill: .white),
            Bar(anchor: .grid(GridPoint(i: 1, j: 2, h: 0.5)), rect: PixelRect(x: -4, y: -9, width: 8, height: 1), fraction: 1, fill: .red, track: .blue),
        ]
        let frame = FrameDescription(
            quads: [quad], sprites: [sprite], bars: bars, projection: try CorpusProjection.diamond48x28.grid(), tileLayers: [ground],
            overlayLayers: [overlay.snapshot()])
        return SceneFile(view: SceneView(name: "main", target: target, frame: frame))
    }

    @Test func `E-SER-3 two encodes of one layered hit-carrying scene are byte-identical`() throws {
        let scene = try Self.carrying(reversed: false)
        let first = try Files.encode(scene)
        #expect(try Files.encode(scene) == first)
        // Built again the same way, and with its layers edited in the other order: other layers, the same file.
        let again = try Self.carrying(reversed: false), other = try Self.carrying(reversed: true)
        #expect(again != scene && other != scene)
        #expect(try Files.encode(again) == first && (try Files.encode(other)) == first)
        #expect(other.layers[1].snapshot?.version == 2 && scene.layers[0].snapshot?.version == 1)
        // And what was read writes the same bytes, as often as it is read.
        let decoded = try Files.decode(first)
        #expect(try Files.encode(decoded) == first && (try Files.encode(try Files.decode(first))) == first)
        // The file holds all of it.
        let text = String(decoding: first, as: UTF8.self)
        #expect(Files.occurrences(of: "\"bits\": ", in: text) == 1 && Files.occurrences(of: "\"anchor\": ", in: text) == 2 && Files.occurrences(of: "\"palette\": [", in: text) == 2)
    }

    @Test func `E-SER-3 the keys of a version 11 file are sorted at every level`() throws {
        let text = String(decoding: try Files.encode(try Files.fixtureSceneV11()), as: UTF8.self)
        func precedes(_ a: String, _ b: String) -> Bool { Array(a.utf8).lexicographicallyPrecedes(Array(b.utf8)) }
        var last = [Int: String]()
        var seen = Set<String>()
        var compared = 0
        for line in text.split(separator: "\n") {
            let indent = line.prefix { $0 == " " }.count
            let content = line.dropFirst(indent)
            // A line that opens or closes a container ends the object that was open below it.
            last = last.filter { $0.key <= indent }
            if content.hasPrefix("{") || content.hasPrefix("}") || content.hasPrefix("]") {
                last[indent] = nil
            }
            if let match = content.prefixMatch(of: #/"([A-Za-z0-9]+)": /#) {
                let key = String(match.1)
                if let before = last[indent] {
                    #expect(precedes(before, key), "\(before) before \(key)")
                    compared += 1
                }
                last[indent] = key
                seen.insert(key)
            }
            // An object written on one line: its keys in the order written.
            if let open = content.firstIndex(of: "{"), let close = content.lastIndex(of: "}"), open < close {
                let keys = content[open...close].matches(of: #/"([A-Za-z0-9]+)": /#).map { String($0.1) }
                for (before, after) in zip(keys, keys.dropFirst()) {
                    #expect(precedes(before, after), "\(before) before \(after)")
                    compared += 1
                }
                seen.formUnion(keys)
            }
        }
        #expect(compared > 150)
        // Every key version 11 added was among them.
        let added: Set<String> = [
            "masks", "bits", "height", "width", "bounds", "i", "j", "palette", "runs", "at", "levels", "looks", "tileLayers", "overlayLayers", "bars",
            "anchor", "world", "grid", "fraction", "track", "hit", "id", "mask", "shape", "canvas", "rectangle", "ellipse", "diamond", "polygon",
        ]
        #expect(added.isSubset(of: seen), "\(added.subtracting(seen).sorted())")
    }

    // MARK: E-SER-1, hostile input

    @Test func `E-SER-1 1000 seeded corruptions of the version 11 fixture throw a typed error or decode`() throws {
        var random = SplitMix64(seed: 0x4845_014A)
        let bytes = try Files.fixture(version: 11)
        let digits = bytes.indices.filter { (48...57).contains(bytes[$0]) }
        try #require(digits.count > 200)
        var refused = 0, read = 0
        for number in 0..<2000 {
            var corrupt = bytes
            if number < 1000 {
                let at = Int(random.next() % UInt64(corrupt.count))
                switch random.next() % 4 {
                case 0: corrupt.removeSubrange(at...)
                case 1: corrupt[at] = UInt8(truncatingIfNeeded: random.next())
                case 2: corrupt.insert(UInt8(truncatingIfNeeded: random.next()), at: at)
                default: corrupt.remove(at: at)
                }
            } else {
                // A digit made another digit or a sign: bounds, places in a palette, levels, mask sides and
                // indices that are still numbers and no longer the file's.
                let at = digits[Int(random.next() % UInt64(digits.count))]
                corrupt[at] = Array("0123456789-99".utf8)[Int(random.next() % 13)]
                if random.next() % 4 == 0 {
                    corrupt.insert(contentsOf: Array("99999999".utf8), at: at)
                }
            }
            switch Files.failure(corrupt) {
            case nil:
                // A corruption that still reads is a scene, and its file round-trips like one.
                read += 1
                let written = try Files.encode(try Files.decode(corrupt))
                #expect(try Files.encode(try Files.decode(written)) == written, "corruption \(number)")
            case .invalidSceneFile?, .unsupportedSceneVersion?:
                refused += 1
            case let other?:
                Issue.record("unexpected error \(other)")
            }
        }
        #expect(refused > 1000 && read > 20 && refused + read == 2000, "\(refused) refused, \(read) read")
    }
}
