import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-SER: the scene file, the serialised frame description of D18.
@Suite struct SceneFileTests {
    static let times: [Double] = [0, 1.25, -3, 30 * 86_400]

    /// A small valid version-1 file, written compactly so the shape tests can edit it by text.
    static let base = #"{"format": "hearth-scene", "layers": [{"name": "a"}], "version": 1, "views": [{"frame": {"clearColor": [1, 2, 3, 4], "quads": [{"blend": "opaque", "fill": {"color": [5, 6, 7, 8]}, "rect": {"height": 4, "width": 3, "x": 1, "y": 2}}]}, "name": "v", "target": {"format": "rgba8Unorm", "height": 2, "width": 2}}]}"#

    static let baseScene = SceneFile(
        layers: [SceneTileLayer(name: "a")],
        views: [
            SceneView(
                name: "v", target: RenderTarget(width: 2, height: 2),
                frame: FrameDescription(
                    clearColor: RGBA8(1, 2, 3, 4), quads: [Quad(x: 1, y: 2, width: 3, height: 4, color: RGBA8(5, 6, 7, 8))]))
        ])

    /// A small valid version-11 file of one view `v`, written compactly so the shape tests can edit it by text:
    /// each argument is what a list of the file holds, as text.
    static func current(
        layers: String = "", masks: String = "", quads: String = "", sprites: String = "", bars: String = "", tileLayers: String = "",
        overlayLayers: String = ""
    ) -> String {
        """
        {"format": "hearth-scene", "layers": [\(layers)], "masks": [\(masks)], "version": 11, "views": [{"name": "v", \
        "target": {"format": "rgba8Unorm", "height": 2, "width": 2}, "frame": {"bars": [\(bars)], "camera": null, \
        "clearColor": [0, 0, 0, 0], "overlayLayers": [\(overlayLayers)], "projection": null, "quads": [\(quads)], \
        "sprites": [\(sprites)], "tileLayers": [\(tileLayers)], "tiles": []}}]}
        """
    }

    /// How often `needle` is in `text`.
    static func occurrences(of needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    // MARK: Helpers

    static func encode(_ scene: SceneFile) throws -> [UInt8] {
        [UInt8](try scene.encoded())
    }

    static func decode(_ bytes: [UInt8]) throws(EngineError) -> SceneFile {
        try SceneFile(data: Data(bytes))
    }

    static func decode(_ text: String) throws(EngineError) -> SceneFile {
        try decode(Array(text.utf8))
    }

    /// The error decoding `bytes` throws, or nil when it decodes.
    static func failure(_ bytes: [UInt8]) -> EngineError? {
        do throws(EngineError) {
            _ = try decode(bytes)
            return nil
        } catch {
            return error
        }
    }

    static func failure(_ text: String) -> EngineError? {
        failure(Array(text.utf8))
    }

    static func encodeFailure(_ scene: SceneFile) -> EngineError? {
        do throws(EngineError) {
            _ = try scene.encoded()
            return nil
        } catch {
            return error
        }
    }

    static func path(of error: EngineError?) -> String? {
        if case .invalidSceneFile(let path, _)? = error { return path }
        return nil
    }

    /// Every `Float` of a scene as its bit pattern: `==` cannot see -0 against 0.
    static func floatBits(_ scene: SceneFile) -> [UInt32] {
        scene.views.flatMap { view in
            view.frame.quads.flatMap { [$0.rect.x, $0.rect.y, $0.rect.width, $0.rect.height].map(\.bitPattern) }
                + view.frame.sprites.flatMap { sprite -> [UInt32] in
                    var values: [Float] = [sprite.rect.x, sprite.rect.y, sprite.rect.width, sprite.rect.height]
                    values += sprite.unitValues.map(\.value)
                    values += sprite.placementValues.map(\.value)
                    return values.map(\.bitPattern)
                }
        }
    }

    /// A file of an earlier version as this build writes it back: the current version and everything the file
    /// holds spelled as it was. A frame of version 1 or 2 gains its empty list of sprites after its quads; a
    /// sprite of version 3 gains what version 4 says of it: no canvas, no mirror axis, every layer at rest.
    static func asCurrent(_ text: String, from version: Int) -> String {
        // A file of version 10 or earlier gains what version 11 says of it. The file: no masks, before its
        // version. A layer: no content. A frame: no bars before its camera, no overlay layers before its
        // projection, no ground layers before its tiles. A quad: no hit, before its rectangle, which is its last
        // key and so has no comma. A sprite: no hit, before its inserts.
        asVersion10(text, from: version).split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                if version >= 11 {
                    return String(line)
                }
                let indent = String(line.prefix { $0 == " " })
                let content = line.dropFirst(indent.count)
                if indent.count == 2, content.hasPrefix("\"version\": ") {
                    return "\(indent)\"masks\": [],\n\(line)"
                }
                if indent.count == 4, content.hasPrefix("{\"name\": ") {
                    let comma = content.hasSuffix(",") ? "," : ""
                    let name = content.dropFirst().dropLast(comma.isEmpty ? 1 : 2)
                    return "\(indent){\n\(indent)  \"bounds\": null,\n\(indent)  \(name),\n\(indent)  \"palette\": [],\n\(indent)  \"runs\": []\n\(indent)}\(comma)"
                }
                if content.hasPrefix("\"camera\": ") {
                    return "\(indent)\"bars\": [],\n\(line)"
                }
                if content.hasPrefix("\"projection\": ") {
                    return "\(indent)\"overlayLayers\": [],\n\(line)"
                }
                if content.hasPrefix("\"tiles\": ") {
                    return "\(indent)\"tileLayers\": [],\n\(line)"
                }
                if content.hasPrefix("\"inserts\": ") || (content.hasPrefix("\"rect\": ") && !content.hasSuffix(",")) {
                    return "\(indent)\"hit\": null,\n\(line)"
                }
                return String(line)
            }
            .joined(separator: "\n")
    }

    /// `asCurrent` up to what version 10 said, under the current version's number.
    static func asVersion10(_ text: String, from version: Int) -> String {
        // A sprite of version 9 or earlier gains what version 10 says of it: no sort box, after its alpha. Only a
        // sprite has an `alpha`.
        asVersion9(text, from: version).split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                if version >= 10 {
                    return String(line)
                }
                let indent = String(line.prefix { $0 == " " })
                return line.dropFirst(indent.count).hasPrefix("\"alpha\": ") ? "\(line)\n\(indent)\"box\": null," : String(line)
            }
            .joined(separator: "\n")
    }

    /// `asCurrent` up to what version 9 said, under the current version's number.
    static func asVersion9(_ text: String, from version: Int) -> String {
        // A tile of version 7 or 8 gains what version 9 says of it: no cliff, after its lattice point, and
        // level 0, before its overlay. Only a tile has an `at` or, as a key, an `overlay`.
        asVersion8(text, from: version).split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                if version >= 9 {
                    return String(line)
                }
                let indent = String(line.prefix { $0 == " " })
                let content = line.dropFirst(indent.count)
                if content.hasPrefix("\"at\": ") {
                    return "\(line)\n\(indent)\"cliff\": null,"
                }
                return content.hasPrefix("\"overlay\": ") ? "\(indent)\"level\": 0,\n\(line)" : String(line)
            }
            .joined(separator: "\n")
    }

    /// `asCurrent` up to what version 8 said, under the current version's number.
    static func asVersion8(_ text: String, from version: Int) -> String {
        // A frame of version 7 or earlier gains what version 8 says of it, no camera, before its clear colour,
        // and a sprite its space, the world, after its rectangle. A quad's rectangle is its last key and has
        // no comma; a sprite's is followed by its stack.
        asVersion7(text, from: version).split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                if version >= 8 {
                    return String(line)
                }
                let indent = String(line.prefix { $0 == " " })
                let content = line.dropFirst(indent.count)
                if content.hasPrefix("\"clearColor\": ") {
                    return "\(indent)\"camera\": null,\n\(line)"
                }
                return content.hasPrefix("\"rect\": ") && content.hasSuffix(",") ? "\(line)\n\(indent)\"space\": \"world\"," : String(line)
            }
            .joined(separator: "\n")
    }

    /// `asCurrent` up to what version 7 said, under the current version's number.
    static func asVersion7(_ text: String, from version: Int) -> String {
        // A frame of version 6 or earlier gains what version 7 says of it: no tiles, after its sprites.
        asVersion6(text, from: version).split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                if version >= 7 {
                    return String(line)
                }
                return line == "        ]" || line == "        \"sprites\": []" ? line + ",\n        \"tiles\": []" : String(line)
            }
            .joined(separator: "\n")
    }

    /// `asCurrent` up to what version 6 said, under the current version's number.
    static func asVersion6(_ text: String, from version: Int) -> String {
        // A frame of version 5 or earlier gains what version 6 says of it, no projection, after its clear colour,
        // and a sprite no grid point, after its canvas.
        asVersion5(text, from: version).split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                if version >= 6 {
                    return String(line)
                }
                let indent = String(line.prefix { $0 == " " })
                let content = line.dropFirst(indent.count)
                if content.hasPrefix("\"clearColor\": ") {
                    return "\(line)\n\(indent)\"projection\": null,"
                }
                return content.hasPrefix("\"canvas\": ") ? "\(line)\n\(indent)\"grid\": null," : String(line)
            }
            .joined(separator: "\n")
    }

    /// `asCurrent` up to what version 5 said, under the current version's number.
    static func asVersion5(_ text: String, from version: Int) -> String {
        // A sprite of version 3 or 4 also gains what version 5 says of it: no order key, between its mode and
        // its rectangle, and a cell of version 4 its one row.
        var afterMode = false
        return text.replacingOccurrences(of: "\"version\": \(version),", with: "\"version\": \(SceneFile.version),")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                if version >= 5 {
                    return String(line)
                }
                if version < 3 {
                    return line == "        ]" || line == "        \"quads\": []" ? line + ",\n        \"sprites\": []" : String(line)
                }
                let indent = String(line.prefix { $0 == " " })
                let content = line.dropFirst(indent.count)
                if content.hasPrefix("\"mode\": ") {
                    afterMode = true
                    return version == 3 ? "\(indent)\"mirrorAxis\": null,\n\(line)" : String(line)
                }
                if afterMode, content.hasPrefix("\"rect\": ") {
                    afterMode = false
                    return "\(indent)\"order\": null,\n\(line)"
                }
                if version == 4 {
                    return content.hasPrefix("\"cell\": {\"column\"") ? line.dropLast() + ", \"row\": 0, \"rows\": 1}" : String(line)
                }
                if content.hasPrefix("\"alpha\": ") {
                    return "\(line)\n\(indent)\"canvas\": null,"
                }
                if content.hasPrefix("\"kind\": ") {
                    return "\(line),\n\(indent)\"pose\": {\n\(indent)  \"rest\": {}\n\(indent)}"
                }
                return String(line)
            }
            .joined(separator: "\n")
    }

    static func randomPose(_ random: inout SplitMix64) -> SpriteLayer.Pose {
        switch random.next() % 3 {
        case 0: .rest
        case 1: .turned(degrees: randomFloat(&random), pivot: CanvasPoint(x: randomFloat(&random), y: randomFloat(&random)))
        // Written as it is, in range or not: the refusal is the renderer's.
        default: .cell(column: Int.random(in: -3...20, using: &random), count: Int.random(in: -3...20, using: &random))
        }
    }

    static func randomLayer(_ random: inout SplitMix64) -> SpriteLayer {
        SpriteLayer(
            fill: randomFill(&random), kind: random.next() % 2 == 0 ? .surface : .glow, intensity: randomFloat(&random),
            pose: randomPose(&random))
    }

    static func randomSprite(_ random: inout SplitMix64) -> Sprite {
        let stack = (0..<Int(random.next() % 4)).map { index -> Sprite.Element in
            random.next() % 3 == 0 ? .slot(randomName(&random, unique: index)) : .layer(randomLayer(&random))
        }
        // Slots are written as they are: an insert may name one the stack does not declare.
        let inserts = (0..<Int(random.next() % 3)).map { index in
            Sprite.Insert(slot: randomName(&random, unique: index), layer: randomLayer(&random))
        }
        let mode: Sprite.FillMode =
            switch random.next() % 3 {
            case 0: .plain
            case 1: .silhouette(randomColor(&random))
            default: .desaturated(amount: randomFloat(&random), dim: randomFloat(&random))
            }
        return Sprite(
            rect: PixelRect(x: randomFloat(&random), y: randomFloat(&random), width: randomFloat(&random), height: randomFloat(&random)),
            stack: stack, inserts: inserts, tint: randomColor(&random), alpha: randomFloat(&random), mode: mode,
            canvas: random.next() % 2 == 0 ? nil : CanvasSize(width: randomFloat(&random), height: randomFloat(&random)),
            mirrorAxis: random.next() % 2 == 0 ? nil : randomFloat(&random))
    }

    static func randomFloat(_ random: inout SplitMix64) -> Float {
        switch random.next() % 4 {
        case 0: return Float(Int.random(in: -600...600, using: &random)) / 2
        case 1:
            let specials: [Float] = [0, -0.0, .leastNonzeroMagnitude, -.leastNormalMagnitude, .greatestFiniteMagnitude, 0.1, 16_777_216]
            return specials[Int(random.next() % UInt64(specials.count))]
        default:
            while true {
                let value = Float(bitPattern: UInt32(truncatingIfNeeded: random.next()))
                if value.isFinite { return value }
            }
        }
    }

    static let nameScalars: [Unicode.Scalar] = [
        "a", "Z", "0", "/", "-", " ", "\"", "\\", "\n", "\r", "\t", "\u{08}", "\u{0C}", "\u{01}", "\u{1F}", "\u{7F}",
        "\u{E9}", "\u{65}", "\u{301}", "\u{FFFF}", "\u{1F600}",
    ]

    static func randomName(_ random: inout SplitMix64, unique index: Int) -> String {
        var scalars = String.UnicodeScalarView()
        for _ in 0..<Int(random.next() % 6) {
            scalars.append(nameScalars[Int(random.next() % UInt64(nameScalars.count))])
        }
        return String(scalars) + "#\(index)"
    }

    static func randomColor(_ random: inout SplitMix64) -> RGBA8 {
        RGBA8(UInt8.random(in: 0...255, using: &random), UInt8.random(in: 0...255, using: &random),
              UInt8.random(in: 0...255, using: &random), UInt8.random(in: 0...255, using: &random))
    }

    static func randomFill(_ random: inout SplitMix64) -> Quad.Fill {
        switch random.next() % 3 {
        case 0: .color(randomColor(&random))
        case 1: .texture(TextureID(randomName(&random, unique: 0)))
        default:
            .region(TextureID(randomName(&random, unique: 0)), randomName(&random, unique: 1),
                    random.next() % 2 == 0 ? .nearest : .linear)
        }
    }

    /// The masks the random scenes' hits share: 3 by 2, one texel, and nine in a row (two bytes, seven bits unused).
    static let randomMasks: [HitMask] = {
        let packed: [(Int, Int, [UInt8])] = [(3, 2, [0b1010_0100]), (1, 1, [0x80]), (9, 1, [0xFF, 0x80])]
        return packed.compactMap { HitMask(width: $0.0, height: $0.1, packedBits: $0.2) }
    }()

    static func randomCanvasRect(_ random: inout SplitMix64) -> CanvasRect {
        CanvasRect(x: randomFloat(&random), y: randomFloat(&random), width: randomFloat(&random), height: randomFloat(&random))
    }

    /// A hit on one drawable in three: every shape, the ids at the ends of what a `Double` and a `UInt64` hold,
    /// a mask on half of them.
    static func randomHit(_ random: inout SplitMix64) -> Hit? {
        guard random.next() % 3 == 0 else { return nil }
        let shape: HitShape
        switch random.next() % 5 {
        case 0: shape = .canvas
        case 1: shape = .rectangle(randomCanvasRect(&random))
        case 2: shape = .ellipse(randomCanvasRect(&random))
        case 3: shape = .diamond(randomCanvasRect(&random))
        default:
            var points = [CanvasPoint]()
            for _ in 0..<Int(random.next() % 5) {
                points.append(CanvasPoint(x: randomFloat(&random), y: randomFloat(&random)))
            }
            shape = .polygon(points)
        }
        let ids: [UInt64] = [0, 1 << 53, (1 << 53) + 1, .max, random.next()]
        let mask = random.next() % 2 == 0 ? nil : randomMasks[Int(random.next() % UInt64(randomMasks.count))]
        return Hit(id: PickID(ids[Int(random.next() % 5)]), shape: shape, mask: mask)
    }

    static func randomBar(_ random: inout SplitMix64) -> Bar {
        let anchor: Bar.Anchor = random.next() % 2 == 0
            ? .world(WorldPoint(x: randomDouble(&random), y: randomDouble(&random)))
            : .grid(GridPoint(i: randomDouble(&random), j: randomDouble(&random), h: randomDouble(&random)))
        return Bar(
            anchor: anchor,
            rect: PixelRect(x: randomFloat(&random), y: randomFloat(&random), width: randomFloat(&random), height: randomFloat(&random)),
            fraction: randomFloat(&random), fill: randomColor(&random), track: randomColor(&random))
    }

    static func randomScene(_ random: inout SplitMix64) -> SceneFile {
        let layers = (0..<Int(random.next() % 4)).map { SceneTileLayer(name: randomName(&random, unique: $0)) }
        let views = (0..<Int(random.next() % 4)).map { index in
            let quads = (0..<Int(random.next() % 7)).map { _ in
                var quad = Quad(
                    rect: PixelRect(
                        x: randomFloat(&random), y: randomFloat(&random), width: randomFloat(&random),
                        height: randomFloat(&random)),
                    fill: randomFill(&random),
                    blend: random.next() % 2 == 0 ? .opaque : .premultipliedOver)
                quad.hit = randomHit(&random)
                return quad
            }
            let sprites = (0..<Int(random.next() % 3)).map { _ in
                var sprite = randomSprite(&random)
                sprite.hit = randomHit(&random)
                return sprite
            }
            let bars = (0..<Int(random.next() % 3)).map { _ in randomBar(&random) }
            return SceneView(
                name: randomName(&random, unique: index),
                target: RenderTarget(
                    width: Int.random(in: 1...16384, using: &random), height: Int.random(in: 1...16384, using: &random),
                    format: PixelFormat.allCases[Int(random.next() % 3)]),
                frame: FrameDescription(clearColor: randomColor(&random), quads: quads, sprites: sprites, bars: bars))
        }
        return SceneFile(layers: layers, views: views)
    }

    static func fixture(version: Int) throws -> [UInt8] {
        let url = try #require(Bundle.module.url(forResource: "scene-v\(version)", withExtension: "json", subdirectory: "Fixtures"))
        return [UInt8](try Data(contentsOf: url))
    }

    // MARK: E-SER-1, round trip

    /// Whether two frames are the same frame: equal but for their layer lists, and each layer of the one the same
    /// tiles as the layer at its place in the other. A decoded layer is a new `TileLayer`, and a snapshot is
    /// equal only to itself (HE-146).
    static func sameFrame(_ a: FrameDescription, _ b: FrameDescription) -> Bool {
        var bare = (a, b)
        bare.0.tileLayers = []
        bare.0.overlayLayers = []
        bare.1.tileLayers = []
        bare.1.overlayLayers = []
        return bare.0 == bare.1 && a.tileLayers.count == b.tileLayers.count && a.overlayLayers.count == b.overlayLayers.count
            && zip(a.tileLayers + a.overlayLayers, b.tileLayers + b.overlayLayers).allSatisfy { SceneFileLayerTests.sameTiles($0, $1) }
    }

    @Test func `E-SER-1 catalogue scenes round-trip byte-identically`() throws {
        var layered = 0
        for scene in try HarnessScene.catalogue() {
            for seconds in Self.times {
                let frame = scene.frame(EngineTime(seconds: seconds))
                let file = SceneFile(view: SceneView(name: scene.name, target: scene.target, frame: frame))
                let bytes = try Self.encode(file)
                let decoded = try Self.decode(bytes)
                #expect(Self.floatBits(decoded) == Self.floatBits(file))
                #expect(try Self.encode(decoded) == bytes)
                #expect(decoded.view(named: "no such view") == nil)
                let read = try #require(decoded.view(named: scene.name)?.frame)
                #expect(Self.sameFrame(read, frame), "\(scene.name)")
                if frame.tileLayers.isEmpty && frame.overlayLayers.isEmpty {
                    #expect(decoded == file && read == frame)
                } else {
                    // A frame with layers comes back with new layers of the same tiles (`tiles-flat-layered`).
                    layered += 1
                    #expect(decoded != file && decoded.layers.map(\.name) == file.layers.map(\.name))
                    // The control: one tile of the ground layer changed is not the same frame.
                    var changed = read
                    let layer = try #require(read.tileLayers.first)
                    let chunk = try #require(layer.chunks.first)
                    let tile = try #require(layer.tiles(in: chunk).first)
                    var moved = tile
                    moved.dim = tile.dim == 0 ? 0.25 : 0
                    changed.tileLayers[0] = try TileLayer(bounds: layer.bounds).edit(setting: layer.chunks.flatMap { layer.tiles(in: $0) }.map { $0.at == tile.at ? moved : $0 })
                    #expect(!Self.sameFrame(changed, frame) && Self.sameFrame(changed, changed))
                }
            }
        }
        #expect(layered == Self.times.count)
    }

    @Test func `E-SER-1 1000 seeded scene files round-trip`() throws {
        var random = SplitMix64(seed: 0x4845_0021)
        var quads = 0
        var sprites = 0
        var hits = 0, masked = 0, bars = 0
        #expect(Self.randomMasks.count == 3)
        for _ in 0..<1000 {
            let scene = Self.randomScene(&random)
            quads += scene.views.reduce(0) { $0 + $1.frame.quads.count }
            sprites += scene.views.reduce(0) { $0 + $1.frame.sprites.count }
            let given = scene.views.flatMap { $0.frame.quads.compactMap(\.hit) + $0.frame.sprites.compactMap(\.hit) }
            hits += given.count
            masked += given.filter { $0.mask != nil }.count
            bars += scene.views.reduce(0) { $0 + $1.frame.bars.count }
            let bytes = try Self.encode(scene)
            let decoded = try Self.decode(bytes)
            // Equal, with every hit, mask and bar: none of them is identity.
            #expect(decoded == scene)
            #expect(Self.floatBits(decoded) == Self.floatBits(scene))
            #expect(SceneFileHitTests.bits(decoded) == SceneFileHitTests.bits(scene))
            #expect(decoded.layers.map { Array($0.name.unicodeScalars) } == scene.layers.map { Array($0.name.unicodeScalars) })
            #expect(decoded.views.map { Array($0.name.unicodeScalars) } == scene.views.map { Array($0.name.unicodeScalars) })
            #expect(try Self.encode(decoded) == bytes)
        }
        #expect(quads > 2000 && sprites > 1000)
        #expect(hits > 1000 && masked > 400 && bars > 1000)
    }

    @Test(.requiresGPU) func `E-SER-1 the decoded postcard renders the same pixels as the original`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let scene = try HarnessScene.postcard()
        try scene.load(into: renderer)
        for seconds in Self.times {
            let frame = scene.frame(EngineTime(seconds: seconds))
            let bytes = try Self.encode(SceneFile(view: SceneView(name: "postcard", target: scene.target, frame: frame)))
            let view = try #require(try Self.decode(bytes).view(named: "postcard"))
            let original = try renderer.render(frame, target: scene.target)
            let replayed = try renderer.render(view.frame, target: view.target)
            #expect(try matchesExactly(replayed, original))
        }
    }

    @Test(.requiresGPU) func `E-SER-1 negative control a scene file with one changed colour renders different pixels`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let scene = try HarnessScene.postcard()
        try scene.load(into: renderer)
        for seconds in Self.times {
            let frame = scene.frame(EngineTime(seconds: seconds))
            let text = String(decoding: try Self.encode(SceneFile(view: SceneView(name: "postcard", target: scene.target, frame: frame))), as: UTF8.self)
            #expect(text.contains("[255, 220, 60, 255]"))
            let edited = text.replacingOccurrences(of: "[255, 220, 60, 255]", with: "[255, 220, 0, 255]")
            let view = try #require(try Self.decode(edited).view(named: "postcard"))
            #expect(view.frame != frame)
            let original = try renderer.render(frame, target: scene.target)
            let replayed = try renderer.render(view.frame, target: view.target)
            #expect(try !matchesExactly(replayed, original))
        }
    }

    @Test func `E-SER-1 malformed syntax throws invalidSceneFile at its byte`() {
        let cases: [([UInt8], String)] = [
            ([], "byte 0"),
            ([0xEF, 0xBB, 0xBF, 0x7B, 0x7D], "byte 0"),
            ([0xFF], "file"),
            ([0x7B, 0xC3], "file"),
            (Array("{} x".utf8), "byte 3"),
            (Array(#"{"a"#.utf8), "byte 3"),
            (Array("[\"a\u{01}\"]".utf8), "byte 3"),
            (Array("[\"a\u{1F}\"]".utf8), "byte 3"),
            (Array(#"["\x"]"#.utf8), "byte 3"),
            (Array(#"["\"#.utf8), "byte 3"),
            (Array(#"["\ud800"]"#.utf8), "byte 8"),
            (Array(#"["\ud800"#.utf8), "byte 8"),
            (Array(#"["\ud800\u0041"]"#.utf8), "byte 14"),
            (Array(#"["\ud800\n"]"#.utf8), "byte 8"),
            // The boundary of the low-surrogate look-ahead: a backslash as the file's last byte.
            (Array(#"["\ud800\"#.utf8), "byte 8"),
            (Array(#"["\udc00"]"#.utf8), "byte 8"),
            (Array(#"["\udfff"]"#.utf8), "byte 8"),
            (Array(#"["\u12"]"#.utf8), "byte 6"),
            (Array(#"["\u1"#.utf8), "byte 4"),
            (Array(#"["\uZZZZ"]"#.utf8), "byte 4"),
            (Array(#"["\u00G0"]"#.utf8), "byte 6"),
            (Array(#"["\u00g0"]"#.utf8), "byte 6"),
            (Array(#"["\u00/0"]"#.utf8), "byte 6"),
            (Array(#"["\u00:0"]"#.utf8), "byte 6"),
            (Array(#"["\u00@0"]"#.utf8), "byte 6"),
            (Array(#"["\u00`0"]"#.utf8), "byte 6"),
            (Array("[01]".utf8), "byte 2"),
            (Array("[-]".utf8), "byte 2"),
            (Array("[1.]".utf8), "byte 3"),
            (Array("[.5]".utf8), "byte 1"),
            (Array("[1e]".utf8), "byte 3"),
            (Array("[1e+]".utf8), "byte 4"),
            (Array("[1E-]".utf8), "byte 4"),
            (Array("[+1]".utf8), "byte 1"),
            (Array("[NaN]".utf8), "byte 1"),
            (Array("[Infinity]".utf8), "byte 1"),
            (Array("[tru]".utf8), "byte 1"),
            (Array("[nul]".utf8), "byte 1"),
            (Array("[falsy]".utf8), "byte 1"),
            (Array("[t".utf8), "byte 1"),
            (Array(#"{"a" 1}"#.utf8), "byte 5"),
            (Array(#"{"a": 1 "b": 2}"#.utf8), "byte 8"),
            (Array("{1: 2}".utf8), "byte 1"),
            (Array("[1 2]".utf8), "byte 3"),
            (Array(#"{"a": 1,}"#.utf8), "byte 8"),
            (Array("[1,]".utf8), "byte 3"),
            (Array(#"{"a": 1, "a": 2}"#.utf8), "byte 9"),
            (Array("[".utf8), "byte 1"),
            (Array("{".utf8), "byte 1"),
            (Array(#"{"a": "#.utf8), "byte 6"),
            (Array(String(repeating: "[", count: 33).utf8) + Array(String(repeating: "]", count: 33).utf8), "byte 32"),
            (Array(String(repeating: "{\"k\": ", count: 33).utf8) + [0x31] + Array(String(repeating: "}", count: 33).utf8), "byte 192"),
        ]
        for (bytes, path) in cases {
            let error = Self.failure(bytes)
            #expect(Self.path(of: error) == path, "\(String(decoding: bytes, as: UTF8.self)): \(String(describing: error))")
        }
    }

    @Test func `E-SER-1 the parser reads every JSON spelling the format may meet`() throws {
        let text = "\t\r\n [\"\\\"\\\\\\/\\b\\f\\n\\r\\t\\u0041\\u00e9\\u00E9\\uD83D\\uDE00\\u0000\", -0, 1E5, 1e-5, 1.5e+3, 0.25, true, false, null, {}, []] \n"
        let parsed = try SceneJSON.parse(Array(text.utf8))
        #expect(parsed == .array([
            .string("\"\\/\u{08}\u{0C}\n\r\t" + "A\u{E9}\u{E9}\u{1F600}\u{0}"), .number("-0"), .number("1E5"), .number("1e-5"),
            .number("1.5e+3"), .number("0.25"), .bool(true), .bool(false), .null, .object([:]), .array([]),
        ]))
        // A literal that ends exactly at the end of the file.
        #expect(try SceneJSON.parse(Array("true".utf8)) == .bool(true))
        #expect(try SceneJSON.parse(Array("false".utf8)) == .bool(false))
        #expect(try SceneJSON.parse(Array("null".utf8)) == .null)
        #expect(try SceneJSON.parse(Array(#"{"b": 1, "a": {"c": [2]}}"#.utf8)) == .object(["a": .object(["c": .array([.number("2")])]), "b": .number("1")]))
    }

    @Test func `E-SER-1 malformed shape throws invalidSceneFile with its path`() {
        #expect(Self.failure(Self.base) == nil)
        let secondView = #""width": 2}}, {"frame": {"clearColor": [0, 0, 0, 0], "quads": []}, "name": "v", "target": {"format": "rgba8Unorm", "height": 1, "width": 1}}]}"#
        let cases: [(String, String, String)] = [
            ("\"hearth-scene\"", "\"other\"", "format"),
            ("\"format\": \"hearth-scene\", ", "", "format"),
            ("\"format\": \"hearth-scene\"", "\"format\": 1", "format"),
            ("\"version\": 1, ", "", "version"),
            ("\"layers\": [{\"name\": \"a\"}], ", "", "layers"),
            ("\"version\": 1,", "\"version\": 1, \"extra\": 0,", "extra"),
            ("\"version\": 1,", "\"version\": 1, \"b\": 0, \"B\": 0,", "B"),
            ("\"layers\": [{\"name\": \"a\"}]", "\"layers\": {}", "layers"),
            ("{\"name\": \"a\"}", "{\"name\": \"a\", \"z\": 1}", "layers[0].z"),
            ("{\"name\": \"a\"}", "{\"name\": 3}", "layers[0].name"),
            ("{\"name\": \"a\"}", "{\"name\": \"\"}", "layers[0].name"),
            ("{\"name\": \"a\"}", "{}", "layers[0].name"),
            ("[{\"name\": \"a\"}]", "[{\"name\": \"a\"}, {\"name\": \"a\"}]", "layers[1].name"),
            ("[{\"name\": \"a\"}]", "[1]", "layers[0]"),
            ("\"name\": \"v\"", "\"name\": \"\"", "views[0].name"),
            ("\"name\": \"v\"", "\"name\": [\"v\"]", "views[0].name"),
            ("\"width\": 2}}]}", secondView, "views[1].name"),
            ("\"views\": [{", "\"views\": [7, {", "views[0]"),
            ("\"rgba8Unorm\"", "\"rgb\"", "views[0].target.format"),
            ("\"height\": 2, \"width\": 2", "\"height\": 2, \"width\": 0", "views[0].target.width"),
            ("\"height\": 2, \"width\": 2", "\"height\": 2, \"width\": 16385", "views[0].target.width"),
            ("\"height\": 2, \"width\": 2", "\"height\": 0, \"width\": 2", "views[0].target.height"),
            ("\"height\": 2, \"width\": 2", "\"height\": -1, \"width\": 2", "views[0].target.height"),
            ("\"height\": 2, \"width\": 2", "\"height\": 16385, \"width\": 2", "views[0].target.height"),
            ("\"height\": 2, \"width\": 2", "\"height\": 2, \"width\": 2.0", "views[0].target.width"),
            ("\"height\": 2, \"width\": 2", "\"height\": 2, \"width\": 2e0", "views[0].target.width"),
            ("\"height\": 2, \"width\": 2", "\"height\": 2, \"width\": 2E0", "views[0].target.width"),
            ("\"height\": 2, \"width\": 2", "\"height\": 2", "views[0].target.width"),
            ("\"target\": {", "\"target\": {\"depth\": 1, ", "views[0].target.depth"),
            ("[1, 2, 3, 4]", "[1, 2, 3]", "views[0].frame.clearColor"),
            ("[1, 2, 3, 4]", "[1, 2, 3, 4, 5]", "views[0].frame.clearColor"),
            ("[1, 2, 3, 4]", "[1, 2, 3, 256]", "views[0].frame.clearColor[3]"),
            ("[1, 2, 3, 4]", "[-1, 2, 3, 4]", "views[0].frame.clearColor[0]"),
            ("[1, 2, 3, 4]", "[1, 2, 3, 4.0]", "views[0].frame.clearColor[3]"),
            ("[1, 2, 3, 4]", "[1, 2, 3, \"4\"]", "views[0].frame.clearColor[3]"),
            ("[1, 2, 3, 4]", "5", "views[0].frame.clearColor"),
            ("\"frame\": {", "\"frame\": {\"extra\": 1, ", "views[0].frame.extra"),
            ("\"quads\": [{\"blend\"", "\"quads\": [1, {\"blend\"", "views[0].frame.quads[0]"),
            ("\"opaque\"", "\"add\"", "views[0].frame.quads[0].blend"),
            ("{\"color\": [5, 6, 7, 8]}", "{}", "views[0].frame.quads[0].fill"),
            ("{\"color\": [5, 6, 7, 8]}", "{\"color\": [5, 6, 7, 8], \"texture\": \"t\"}", "views[0].frame.quads[0].fill"),
            ("{\"color\": [5, 6, 7, 8]}", "{\"texture\": \"t\", \"x\": 1}", "views[0].frame.quads[0].fill"),
            ("{\"color\": [5, 6, 7, 8]}", "{\"color\": [5, 6, 7, 8], \"x\": 1}", "views[0].frame.quads[0].fill"),
            ("{\"color\": [5, 6, 7, 8]}", "{\"x\": 1}", "views[0].frame.quads[0].fill"),
            ("{\"color\": [5, 6, 7, 8]}", "{\"texture\": 4}", "views[0].frame.quads[0].fill.texture"),
            ("{\"color\": [5, 6, 7, 8]}", "[5, 6, 7, 8]", "views[0].frame.quads[0].fill"),
            ("[5, 6, 7, 8]", "[5, 6, 7, 300]", "views[0].frame.quads[0].fill.color[3]"),
            ("\"x\": 1", "\"x\": 1e39", "views[0].frame.quads[0].rect.x"),
            ("\"x\": 1", "\"x\": -1e39", "views[0].frame.quads[0].rect.x"),
            ("\"x\": 1", "\"x\": \"1\"", "views[0].frame.quads[0].rect.x"),
            ("\"x\": 1", "\"x\": null", "views[0].frame.quads[0].rect.x"),
            ("\"height\": 4, ", "", "views[0].frame.quads[0].rect.height"),
            ("\"y\": 2}", "\"y\": 2, \"z\": 0}", "views[0].frame.quads[0].rect.z"),
        ]
        for (from, to, path) in cases {
            #expect(Self.base.contains(from), "\(from)")
            let text = Self.base.replacingOccurrences(of: from, with: to)
            let error = Self.failure(text)
            #expect(Self.path(of: error) == path, "\(text): \(String(describing: error))")
        }
        #expect(Self.path(of: Self.failure("[]")) == "file")
        #expect(Self.path(of: Self.failure("\"scene\"")) == "file")
    }

    @Test func `E-SER-2 region fills are version 2's and version 1 reads as it did`() {
        let v2 = Self.base.replacingOccurrences(of: "\"version\": 1", with: "\"version\": 2")
        let region = "{\"region\": {\"name\": \"r\", \"sampling\": \"linear\", \"texture\": \"t\"}}"
        let good = v2.replacingOccurrences(of: "{\"color\": [5, 6, 7, 8]}", with: region)
        #expect(Self.failure(good) == nil)
        #expect((try? Self.decode(Array(good.utf8)))?.views[0].frame.quads[0].fill == .region("t", "r", .linear))
        // Version 1 is frozen as HE-21 wrote it: a region fill is not one of its fills.
        let v1 = Self.base.replacingOccurrences(of: "{\"color\": [5, 6, 7, 8]}", with: region)
        #expect(Self.failure(v1) == .invalidSceneFile(path: "views[0].frame.quads[0].fill", reason: "expected exactly one of \"color\" and \"texture\""))
        #expect(Self.failure(v2.replacingOccurrences(of: "{\"color\": [5, 6, 7, 8]}", with: "{}"))
            == .invalidSceneFile(path: "views[0].frame.quads[0].fill", reason: "expected exactly one of \"color\", \"texture\" and \"region\""))
        let cases: [(String, String, String)] = [
            ("{\"color\": [5, 6, 7, 8]}", "{\"color\": [5, 6, 7, 8], \"region\": {}}", "views[0].frame.quads[0].fill"),
            ("{\"color\": [5, 6, 7, 8]}", "{\"region\": 1}", "views[0].frame.quads[0].fill.region"),
            ("{\"color\": [5, 6, 7, 8]}", "{\"region\": {\"name\": \"r\", \"sampling\": \"linear\"}}", "views[0].frame.quads[0].fill.region.texture"),
            ("{\"color\": [5, 6, 7, 8]}", "{\"region\": {\"sampling\": \"linear\", \"texture\": \"t\"}}", "views[0].frame.quads[0].fill.region.name"),
            ("{\"color\": [5, 6, 7, 8]}", "{\"region\": {\"name\": \"r\", \"texture\": \"t\"}}", "views[0].frame.quads[0].fill.region.sampling"),
            ("{\"color\": [5, 6, 7, 8]}", "{\"region\": {\"name\": \"r\", \"sampling\": \"cubic\", \"texture\": \"t\"}}", "views[0].frame.quads[0].fill.region.sampling"),
            ("{\"color\": [5, 6, 7, 8]}", "{\"region\": {\"name\": \"r\", \"sampling\": 1, \"texture\": \"t\"}}", "views[0].frame.quads[0].fill.region.sampling"),
            ("{\"color\": [5, 6, 7, 8]}", "{\"region\": {\"name\": 2, \"sampling\": \"linear\", \"texture\": \"t\"}}", "views[0].frame.quads[0].fill.region.name"),
            ("{\"color\": [5, 6, 7, 8]}", "{\"region\": {\"name\": \"r\", \"sampling\": \"linear\", \"texture\": 3}}", "views[0].frame.quads[0].fill.region.texture"),
            ("{\"color\": [5, 6, 7, 8]}", "{\"region\": {\"name\": \"r\", \"sampling\": \"linear\", \"texture\": \"t\", \"trim\": 0}}", "views[0].frame.quads[0].fill.region.trim"),
        ]
        for (from, to, path) in cases {
            let text = v2.replacingOccurrences(of: from, with: to)
            #expect(Self.path(of: Self.failure(text)) == path, "\(text): \(String(describing: Self.failure(text)))")
            #expect(Self.path(of: Self.failure(Self.base.replacingOccurrences(of: from, with: to))) == "views[0].frame.quads[0].fill", "version 1: \(to)")
        }
    }

    @Test func `E-SER-1 encoding a non-finite rectangle or an invalid name throws`() {
        for field in 0..<4 {
            for bad in [Float.nan, .infinity, -.infinity] {
                var scene = Self.baseScene
                var values: [Float] = [1, 2, 3, 4]
                values[field] = bad
                scene.views[0].frame.quads = [
                    Quad(x: 0, y: 0, width: 1, height: 1, color: .red),
                    Quad(x: values[0], y: values[1], width: values[2], height: values[3], color: .red),
                ]
                let name = ["x", "y", "width", "height"][field]
                #expect(Self.path(of: Self.encodeFailure(scene)) == "views[0].frame.quads[1].rect.\(name)")
            }
        }
        var scene = Self.baseScene
        scene.layers = [SceneTileLayer(name: "a"), SceneTileLayer(name: "")]
        #expect(Self.path(of: Self.encodeFailure(scene)) == "layers[1].name")
        scene.layers = [SceneTileLayer(name: "a"), SceneTileLayer(name: "b"), SceneTileLayer(name: "a")]
        #expect(Self.encodeFailure(scene) == .invalidSceneFile(path: "layers[2].name", reason: "duplicate name \"a\""))
        // Names compare as Strings: canonically equivalent spellings are one name, though their bytes differ.
        scene.layers = [SceneTileLayer(name: "\u{E9}"), SceneTileLayer(name: "e\u{301}")]
        #expect(Self.path(of: Self.encodeFailure(scene)) == "layers[1].name")
        let composed = SceneFile(layers: [SceneTileLayer(name: "\u{E9}")])
        let decomposed = SceneFile(layers: [SceneTileLayer(name: "e\u{301}")])
        #expect(composed == decomposed)
        #expect((try? Self.encode(composed)) != (try? Self.encode(decomposed)))
        scene = Self.baseScene
        scene.views.append(SceneView(name: "", target: RenderTarget(width: 1, height: 1), frame: FrameDescription()))
        #expect(Self.encodeFailure(scene) == .invalidSceneFile(path: "views[1].name", reason: "empty"))
        scene.views[1].name = "v"
        #expect(Self.path(of: Self.encodeFailure(scene)) == "views[1].name")
        scene.views[1].name = "w"
        #expect(Self.encodeFailure(scene) == nil)
        for (width, height, path) in [(0, 1, "width"), (16385, 1, "width"), (1, 0, "height"), (1, 16385, "height"), (-4, -4, "width")] {
            scene.views[1].target = RenderTarget(width: width, height: height)
            #expect(Self.path(of: Self.encodeFailure(scene)) == "views[1].target.\(path)")
        }
        scene.views[1].target = RenderTarget(width: 1, height: 1)
        scene.views[1].frame.quads = [Quad(x: .nan, y: 0, width: 1, height: 1, color: .red)]
        #expect(Self.encodeFailure(scene) == .invalidSceneFile(path: "views[1].frame.quads[0].rect.x", reason: "not a finite number"))
    }

    @Test func `E-SER-1 edge scenes round-trip`() throws {
        var scenes = [SceneFile(), SceneFile(layers: [SceneTileLayer(name: "only")])]
        scenes.append(SceneFile(view: SceneView(name: "empty", target: RenderTarget(width: 1, height: 1), frame: FrameDescription())))
        for format in PixelFormat.allCases {
            scenes.append(SceneFile(view: SceneView(
                name: "\(format)", target: RenderTarget(width: 16384, height: 16384, format: format),
                frame: FrameDescription(clearColor: .white, quads: [Quad(x: 0, y: 0, width: 1, height: 1, color: .clear)]))))
        }
        let specials: [Float] = [-0.0, .leastNonzeroMagnitude, -.leastNonzeroMagnitude, .greatestFiniteMagnitude,
                                 -.greatestFiniteMagnitude, .leastNormalMagnitude, -5, 0]
        scenes.append(SceneFile(view: SceneView(
            name: "verbatim", target: RenderTarget(width: 3, height: 5),
            frame: FrameDescription(quads: [
                Quad(x: specials[0], y: specials[1], width: specials[2], height: specials[3], texture: "unknown", blend: .premultipliedOver),
                Quad(x: specials[4], y: specials[5], width: specials[6], height: specials[7], color: .blue),
            ]))))
        // A region fill of each sampling, an empty region name, and a texture and region of one name.
        scenes.append(SceneFile(view: SceneView(
            name: "regions", target: RenderTarget(width: 8, height: 8),
            frame: FrameDescription(quads: Sampling.allCases.map {
                Quad(rect: PixelRect(x: 0, y: 0, width: 4, height: 4), fill: .region(TextureID("atlas"), "cell", $0))
            } + [
                Quad(rect: PixelRect(x: 1, y: 1, width: 2, height: 2), fill: .region(TextureID("atlas"), "", .nearest)),
                Quad(rect: PixelRect(x: 1, y: 1, width: 2, height: 2), fill: .texture(TextureID("atlas"))),
            ]))))
        // Sprites: nothing in one, every value at an edge in another, a slot and a texture of one empty name.
        let edge = SpriteLayer(fill: .region(TextureID(""), "", .nearest), kind: .glow, intensity: -.leastNonzeroMagnitude)
        scenes.append(SceneFile(view: SceneView(
            name: "sprites", target: RenderTarget(width: 1, height: 1),
            frame: FrameDescription(sprites: [
                Sprite(rect: PixelRect(x: 0, y: 0, width: 0, height: 0), stack: []),
                Sprite(
                    rect: PixelRect(x: specials[0], y: specials[1], width: specials[3], height: specials[4]),
                    stack: [.slot(""), .layer(edge), .slot("")], inserts: [Sprite.Insert(slot: "", layer: edge), Sprite.Insert(slot: "none", layer: SpriteLayer(fill: .color(.clear)))],
                    tint: .clear, alpha: -0.0, mode: .desaturated(amount: .greatestFiniteMagnitude, dim: -0.0)),
                Sprite(rect: PixelRect(x: 1, y: 1, width: 1, height: 1), layers: [SpriteLayer(fill: .texture("t"), intensity: 0)], alpha: 0, mode: .silhouette(.clear)),
            ]))))
        for scene in scenes {
            let bytes = try Self.encode(scene)
            let decoded = try Self.decode(bytes)
            #expect(decoded == scene)
            #expect(Self.floatBits(decoded) == Self.floatBits(scene))
            #expect(try Self.encode(decoded) == bytes)
        }
        #expect(String(decoding: try Self.encode(SceneFile()), as: UTF8.self)
            == "{\n  \"format\": \"hearth-scene\",\n  \"layers\": [],\n  \"masks\": [],\n  \"version\": 11,\n  \"views\": []\n}\n")
    }

    @Test func `E-SER-1 1000 seeded corruptions throw a typed error or decode`() throws {
        var random = SplitMix64(seed: 0x4845_0121)
        let bytes = try Self.fixture(version: 1)
        var refused = 0
        for _ in 0..<1000 {
            var corrupt = bytes
            let at = Int(random.next() % UInt64(corrupt.count))
            switch random.next() % 4 {
            case 0: corrupt.removeSubrange(at...)
            case 1: corrupt[at] = UInt8(truncatingIfNeeded: random.next())
            case 2: corrupt.insert(UInt8(truncatingIfNeeded: random.next()), at: at)
            default: corrupt.remove(at: at)
            }
            switch Self.failure(corrupt) {
            case nil:
                // A corruption that still reads (a changed digit, say) is a scene, and round-trips like one.
                let scene = try Self.decode(corrupt)
                #expect(try Self.decode(try Self.encode(scene)) == scene)
            case .invalidSceneFile?, .unsupportedSceneVersion?:
                refused += 1
            case let other?:
                Issue.record("unexpected error \(other)")
            }
        }
        #expect(refused > 500)
    }

    @Test func `E-SER-1 a scene with exactly 32 levels of nesting is accepted by the parser`() throws {
        let deepest = String(repeating: "[", count: 32) + String(repeating: "]", count: 32)
        var expected = SceneJSON.array([])
        for _ in 1..<32 { expected = .array([expected]) }
        #expect(try SceneJSON.parse(Array(deepest.utf8)) == expected)
        #expect(SceneJSON.maximumDepth == 32)
        // A scene file nests six deep; the limit leaves the format room to grow.
        #expect(Self.failure(Self.base) == nil)
    }

    // MARK: E-SER-2, versions

    static let fixtureScene = SceneFile(
        layers: [SceneTileLayer(name: "ground"), SceneTileLayer(name: "overlay")],
        views: [
            SceneView(
                name: "main", target: RenderTarget(width: 8, height: 4),
                frame: FrameDescription(clearColor: RGBA8(24, 32, 56), quads: [
                    Quad(x: 0, y: 0, width: 4, height: 4, color: .red),
                    Quad(x: 2.5, y: 0.25, width: 4, height: 2, texture: "flat/red-half", blend: .premultipliedOver),
                ])),
            SceneView(
                name: "minimap", target: RenderTarget(width: 2, height: 2, format: .bgra8Unorm),
                frame: FrameDescription(clearColor: .clear)),
        ])

    /// The version 2 fixture: version 1's scene and two region fills.
    static let fixtureSceneV2: SceneFile = {
        var scene = fixtureScene
        scene.views[0].frame.quads += [
            Quad(rect: PixelRect(x: 4, y: 0, width: 4, height: 4), fill: .region("sheet", "cell0", .linear), blend: .premultipliedOver),
            Quad(rect: PixelRect(x: 6, y: 2, width: 2, height: 2), fill: .region("sheet", "cell1", .nearest), blend: .premultipliedOver),
        ]
        return scene
    }()

    @Test func `E-SER-2 the version 1 fixture decodes to its known scene`() throws {
        let bytes = try Self.fixture(version: 1)
        let scene = try Self.decode(bytes)
        #expect(scene == Self.fixtureScene)
        #expect(scene.layers.count == 2 && scene.views.count == 2)
        // It is written back as the current version, which spells everything version 1 holds the same way.
        let text = String(decoding: bytes, as: UTF8.self)
        #expect(String(decoding: try Self.encode(scene), as: UTF8.self) == Self.asCurrent(text, from: 1))
        #expect(scene.view(named: "minimap")?.target.format == .bgra8Unorm)
        #expect(scene.views.allSatisfy { $0.frame.sprites.isEmpty })
    }

    @Test func `E-SER-2 the version 2 fixture decodes to its known scene`() throws {
        let bytes = try Self.fixture(version: 2)
        let scene = try Self.decode(bytes)
        #expect(scene == Self.fixtureSceneV2)
        // Written back as the current version, with everything version 2 holds spelled the same way.
        #expect(String(decoding: try Self.encode(scene), as: UTF8.self) == Self.asCurrent(String(decoding: bytes, as: UTF8.self), from: 2))
        #expect(scene.views[0].frame.quads.map(\.fill).suffix(2) == [.region("sheet", "cell0", .linear), .region("sheet", "cell1", .nearest)])
        #expect(scene.views.allSatisfy { $0.frame.sprites.isEmpty })
    }

    /// The version 3 fixture: version 2's scene and three sprites, one of each fill mode, with a slot, an insert,
    /// a glow and every kind of fill.
    static let fixtureSceneV3: SceneFile = {
        var scene = fixtureSceneV2
        scene.views[0].frame.sprites = [
            Sprite(
                rect: PixelRect(x: 1, y: 0.5, width: 4, height: 3),
                stack: [
                    .layer(SpriteLayer(fill: .color(.red))), .slot("trim"),
                    .layer(SpriteLayer(fill: .region("sheet", "cell0", .linear), kind: .glow, intensity: 0.5)),
                ],
                inserts: [Sprite.Insert(slot: "trim", layer: SpriteLayer(fill: .texture("flat/red-half")))],
                tint: RGBA8(200, 100, 50), alpha: 0.75, mode: .desaturated(amount: 1, dim: 0.25)),
            Sprite(rect: PixelRect(x: 0, y: 0, width: 2, height: 2), layers: [], mode: .silhouette(RGBA8(24, 32, 56))),
            Sprite(rect: PixelRect(x: 7, y: 3, width: 1, height: 1), layers: [SpriteLayer(fill: .color(.white))]),
        ]
        return scene
    }()

    @Test func `E-SER-2 the version 3 fixture decodes to its known scene`() throws {
        let bytes = try Self.fixture(version: 3)
        let scene = try Self.decode(bytes)
        #expect(scene == Self.fixtureSceneV3)
        // Written back as the current version, with everything version 3 holds spelled the same way.
        let current = Self.asCurrent(String(decoding: bytes, as: UTF8.self), from: 3)
        #expect(String(decoding: try Self.encode(scene), as: UTF8.self) == current)
        #expect(String(decoding: try Self.encode(Self.fixtureSceneV3), as: UTF8.self) == current)
        #expect(try Self.decode(current) == scene)
        // A sprite of version 3 has no canvas and no mirror, and its layers rest.
        #expect(scene.views.allSatisfy { $0.frame.sprites.allSatisfy { $0.canvas == nil && $0.mirrorAxis == nil && $0.placementValues.isEmpty } })
        let sprites = try #require(scene.view(named: "main")).frame.sprites
        #expect(sprites.count == 3 && sprites.map(\.mode) == [.desaturated(amount: 1, dim: 0.25), .silhouette(RGBA8(24, 32, 56)), .plain])
        #expect(sprites[0].stack.count == 3 && sprites[0].inserts.map(\.slot) == ["trim"] && sprites[0].alpha == 0.75)
        #expect(scene.view(named: "minimap")?.frame.sprites.isEmpty == true)
    }

    /// The version 4 fixture: version 3's scene with a canvas, a mirror axis, a turned layer and a cell.
    static let fixtureSceneV4: SceneFile = {
        var scene = fixtureSceneV3
        scene.views[0].frame.sprites[0].canvas = CanvasSize(width: 8, height: 6)
        scene.views[0].frame.sprites[0].mirrorAxis = 2.5
        scene.views[0].frame.sprites[0].stack[0] = .layer(
            SpriteLayer(fill: .color(.red), pose: .turned(degrees: 30, pivot: CanvasPoint(x: 1.5, y: 2))))
        scene.views[0].frame.sprites[0].stack[2] = .layer(
            SpriteLayer(fill: .region("sheet", "cell0", .linear), kind: .glow, intensity: 0.5, pose: .cell(column: 1, count: 2)))
        return scene
    }()

    @Test func `E-SER-2 the version 4 fixture decodes to its known scene`() throws {
        let bytes = try Self.fixture(version: 4)
        let scene = try Self.decode(bytes)
        #expect(scene == Self.fixtureSceneV4)
        // Written back as the current version, with everything version 4 holds spelled the same way.
        let current = Self.asCurrent(String(decoding: bytes, as: UTF8.self), from: 4)
        #expect(String(decoding: try Self.encode(scene), as: UTF8.self) == current)
        #expect(String(decoding: try Self.encode(Self.fixtureSceneV4), as: UTF8.self) == current)
        #expect(try Self.decode(current) == scene)
        // A sprite of version 4 has no order key, and its cells are columns of one row.
        #expect(scene.views.allSatisfy { $0.frame.sprites.allSatisfy { $0.order == nil } })
        let sprites = try #require(scene.view(named: "main")).frame.sprites
        #expect(sprites[0].canvas == CanvasSize(width: 8, height: 6) && sprites[0].mirrorAxis == 2.5)
        #expect(sprites[0].stack[0] == .layer(SpriteLayer(fill: .color(.red), pose: .turned(degrees: 30, pivot: CanvasPoint(x: 1.5, y: 2)))))
        #expect(sprites[0].inserts.map(\.layer.pose) == [.rest])
        #expect(sprites[1].canvas == nil && sprites[1].mirrorAxis == nil && sprites[2].canvas == nil && sprites[2].mirrorAxis == nil)
        // It differs from version 3's scene in what version 4 added and in nothing else.
        var plain = scene
        plain.views[0].frame.sprites[0].canvas = nil
        plain.views[0].frame.sprites[0].mirrorAxis = nil
        plain.views[0].frame.sprites[0].stack[0] = Self.fixtureSceneV3.views[0].frame.sprites[0].stack[0]
        plain.views[0].frame.sprites[0].stack[2] = Self.fixtureSceneV3.views[0].frame.sprites[0].stack[2]
        #expect(plain == Self.fixtureSceneV3 && scene != Self.fixtureSceneV3)
    }

    /// The version 5 fixture: version 4's scene with an order key on two sprites and a cell in a grid of rows.
    static let fixtureSceneV5: SceneFile = {
        var scene = fixtureSceneV4
        scene.views[0].frame.sprites[0].order = SpriteOrder(band: 10, depth: 2.5, id: 7, part: 1)
        scene.views[0].frame.sprites[0].stack[2] = .layer(
            SpriteLayer(fill: .region("sheet", "cell0", .linear), kind: .glow, intensity: 0.5, pose: .cell(column: 1, count: 2, row: 3, rows: 4)))
        scene.views[0].frame.sprites[2].order = SpriteOrder(band: -1, depth: -0.125, id: -9_000_000_000, part: 0)
        return scene
    }()

    @Test func `E-SER-2 the version 5 fixture decodes and versions 1 to 4 read as they did`() throws {
        let bytes = try Self.fixture(version: 5)
        let scene = try Self.decode(bytes)
        #expect(scene == Self.fixtureSceneV5)
        // Written back as the current version, with everything version 5 holds spelled the same way.
        let current = Self.asCurrent(String(decoding: bytes, as: UTF8.self), from: 5)
        #expect(String(decoding: try Self.encode(scene), as: UTF8.self) == current)
        #expect(String(decoding: try Self.encode(Self.fixtureSceneV5), as: UTF8.self) == current)
        #expect(try Self.decode(current) == scene)
        // A frame of version 5 has no projection, its sprites no grid point, and every key a depth.
        #expect(scene.views.allSatisfy { $0.frame.projection == nil && $0.frame.sprites.allSatisfy { $0.grid == nil && ($0.order == nil || $0.order?.depth != nil) } })
        let sprites = try #require(scene.view(named: "main")).frame.sprites
        #expect(sprites.map(\.order) == [SpriteOrder(band: 10, depth: 2.5, id: 7, part: 1), nil, SpriteOrder(band: -1, depth: -0.125, id: -9_000_000_000, part: 0)])
        guard case .layer(let glow) = sprites[0].stack[2] else {
            Issue.record("the third element is not a layer")
            return
        }
        #expect(glow.pose == .cell(column: 1, count: 2, row: 3, rows: 4))
        // It differs from version 4's scene in what version 5 added and in nothing else.
        var plain = scene
        plain.views[0].frame.sprites[0].order = nil
        plain.views[0].frame.sprites[2].order = nil
        plain.views[0].frame.sprites[0].stack[2] = Self.fixtureSceneV4.views[0].frame.sprites[0].stack[2]
        #expect(plain == Self.fixtureSceneV4 && scene != Self.fixtureSceneV4)
        // Versions 1 to 4 decode to the scenes they always did.
        #expect(try Self.decode(try Self.fixture(version: 4)) == Self.fixtureSceneV4)
        #expect(try Self.decode(try Self.fixture(version: 3)) == Self.fixtureSceneV3)
        #expect(try Self.decode(try Self.fixture(version: 2)) == Self.fixtureSceneV2)
    }

    /// The version 6 fixture: version 5's scene on a (48, 28) diamond, one sprite at a grid point with a depth of
    /// its own and one whose depth is left to the grid.
    static let fixtureSceneV6: SceneFile = {
        var scene = fixtureSceneV5
        scene.views[0].frame.projection = try? GridProjection.diamond(tileWidth: 48, tileHeight: 28, step: 14, origin: WorldPoint(x: 100, y: 50.5))
        scene.views[0].frame.sprites[0].grid = GridPoint(i: 2, j: 3, h: 1)
        scene.views[0].frame.sprites[2].grid = GridPoint(i: -1.5, j: 0.25)
        scene.views[0].frame.sprites[2].order = SpriteOrder(band: -1, id: -9_000_000_000)
        return scene
    }()

    @Test func `E-SER-2 the version 6 fixture decodes and versions 1 to 5 read as they did`() throws {
        let bytes = try Self.fixture(version: 6)
        let scene = try Self.decode(bytes)
        #expect(scene == Self.fixtureSceneV6)
        // Written back as the current version, with everything version 6 holds spelled the same way.
        let current = Self.asCurrent(String(decoding: bytes, as: UTF8.self), from: 6)
        #expect(String(decoding: try Self.encode(scene), as: UTF8.self) == current)
        #expect(String(decoding: try Self.encode(Self.fixtureSceneV6), as: UTF8.self) == current)
        #expect(try Self.decode(current) == scene)
        // A frame of version 6 has no tiles.
        #expect(scene.views.allSatisfy { $0.frame.tiles.isEmpty })
        let frame = try #require(scene.view(named: "main")).frame
        #expect(frame.projection == (try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 100, y: 50.5))))
        #expect(frame.projection?.outline == GridProjection.parallelogram)
        #expect(frame.sprites.map(\.grid) == [GridPoint(i: 2, j: 3, h: 1), nil, GridPoint(i: -1.5, j: 0.25, h: 0)])
        #expect(frame.sprites.map { $0.order?.depth } == [2.5, nil, nil])
        #expect(frame.sprites[2].order == SpriteOrder(band: -1, depth: nil, id: -9_000_000_000, part: 0) && frame.sprites[1].order == nil)
        #expect(scene.view(named: "minimap")?.frame.projection == nil)
        // It differs from version 5's scene in what version 6 added and in nothing else.
        var plain = scene
        plain.views[0].frame.projection = nil
        plain.views[0].frame.sprites[0].grid = nil
        plain.views[0].frame.sprites[2].grid = nil
        plain.views[0].frame.sprites[2].order?.depth = -0.125
        #expect(plain == Self.fixtureSceneV5 && scene != Self.fixtureSceneV5)
        // Versions 1 to 5 decode to the scenes they always did.
        let known = [Self.fixtureScene, Self.fixtureSceneV2, Self.fixtureSceneV3, Self.fixtureSceneV4, Self.fixtureSceneV5]
        for (index, expected) in known.enumerated() {
            #expect(try Self.decode(try Self.fixture(version: index + 1)) == expected, "version \(index + 1)")
        }
    }

    /// The version 7 fixture: version 6's scene with two tiles on its diamond, a plain one and one with a
    /// crossfade, an overlay, a desaturation and a dim.
    static let fixtureSceneV7: SceneFile = {
        var scene = fixtureSceneV6
        scene.views[0].frame.tiles = [
            Tile(at: LatticePoint(i: 0, j: 0), fill: .color(RGBA8(128, 128, 128, 255))),
            Tile(
                at: LatticePoint(i: 1, j: -2), fill: .region("sheet", "cell0", .linear),
                crossfade: Tile.Crossfade(to: .texture("flat/red-half"), progress: 0.5), overlay: .color(RGBA8(0, 0, 64, 64)),
                desaturate: 0.25, dim: 0.75),
        ]
        return scene
    }()

    @Test func `E-SER-2 the version 7 fixture decodes and versions 1 to 6 read as they did`() throws {
        let bytes = try Self.fixture(version: 7)
        let scene = try Self.decode(bytes)
        #expect(scene == Self.fixtureSceneV7)
        // Written back as the current version, with everything version 7 holds spelled the same way.
        let current = Self.asCurrent(String(decoding: bytes, as: UTF8.self), from: 7)
        #expect(String(decoding: try Self.encode(scene), as: UTF8.self) == current)
        #expect(String(decoding: try Self.encode(Self.fixtureSceneV7), as: UTF8.self) == current)
        #expect(try Self.decode(current) == scene)
        // A frame of version 7 has no camera, and its sprites are in the world.
        #expect(scene.views.allSatisfy { $0.frame.camera == nil && $0.frame.sprites.allSatisfy { $0.space == .world } })
        let frame = try #require(scene.view(named: "main")).frame
        #expect(frame.tiles.map(\.at) == [LatticePoint(i: 0, j: 0), LatticePoint(i: 1, j: -2)])
        #expect(frame.tiles[0] == Tile(at: LatticePoint(i: 0, j: 0), fill: .color(RGBA8(128, 128, 128, 255))))
        #expect(frame.tiles[0].crossfade == nil && frame.tiles[0].overlay == nil && frame.tiles[0].desaturate == 0 && frame.tiles[0].dim == 0)
        #expect(frame.tiles[1].crossfade == Tile.Crossfade(to: .texture("flat/red-half"), progress: 0.5))
        #expect(frame.tiles[1].overlay == .color(RGBA8(0, 0, 64, 64)) && frame.tiles[1].desaturate == 0.25 && frame.tiles[1].dim == 0.75)
        #expect(frame.tiles[1].fill == .region("sheet", "cell0", .linear))
        #expect(scene.view(named: "minimap")?.frame.tiles == [])
        // It differs from version 6's scene in what version 7 added and in nothing else.
        var plain = scene
        plain.views[0].frame.tiles = []
        #expect(plain == Self.fixtureSceneV6 && scene != Self.fixtureSceneV6)
        // Versions 1 to 6 decode to the scenes they always did.
        let known = [Self.fixtureScene, Self.fixtureSceneV2, Self.fixtureSceneV3, Self.fixtureSceneV4, Self.fixtureSceneV5, Self.fixtureSceneV6]
        for (index, expected) in known.enumerated() {
            #expect(try Self.decode(try Self.fixture(version: index + 1)) == expected, "version \(index + 1)")
        }
    }

    /// The version 8 fixture: version 7's scene under a camera at @3x, its second sprite in screen space.
    static let fixtureSceneV8: SceneFile = {
        var scene = fixtureSceneV7
        scene.views[0].frame.camera = try? Camera(scale: 1.5, translation: ViewPoint(x: 12.25, y: -3), pixelsPerPoint: 3)
        scene.views[0].frame.sprites[1].space = .screen
        return scene
    }()

    @Test func `E-SER-2 the version 8 fixture decodes and versions 1 to 7 read as they did`() throws {
        let bytes = try Self.fixture(version: 8)
        let scene = try Self.decode(bytes)
        #expect(scene == Self.fixtureSceneV8)
        // Written back as the current version, with everything version 8 holds spelled the same way.
        let current = Self.asCurrent(String(decoding: bytes, as: UTF8.self), from: 8)
        #expect(String(decoding: try Self.encode(scene), as: UTF8.self) == current)
        #expect(String(decoding: try Self.encode(Self.fixtureSceneV8), as: UTF8.self) == current)
        #expect(try Self.decode(current) == scene)
        // A tile of version 8 lies on the ground and has no cliff.
        #expect(scene.views.allSatisfy { $0.frame.tiles.allSatisfy { $0.level == 0 && $0.cliff == nil } })
        let frame = try #require(scene.view(named: "main")).frame
        let camera = try #require(frame.camera)
        #expect(camera.scale == 1.5 && camera.translation == ViewPoint(x: 12.25, y: -3) && camera.pixelsPerPoint == 3)
        #expect(frame.sprites.map(\.space) == [.world, .screen, .world])
        #expect(scene.view(named: "minimap")?.frame.camera == nil)
        // It differs from version 7's scene in what version 8 added and in nothing else.
        var plain = scene
        plain.views[0].frame.camera = nil
        plain.views[0].frame.sprites[1].space = .world
        #expect(plain == Self.fixtureSceneV7 && scene != Self.fixtureSceneV7)
        // Versions 1 to 7 decode to the scenes they always did.
        let known = [
            Self.fixtureScene, Self.fixtureSceneV2, Self.fixtureSceneV3, Self.fixtureSceneV4, Self.fixtureSceneV5, Self.fixtureSceneV6,
            Self.fixtureSceneV7,
        ]
        for (index, expected) in known.enumerated() {
            #expect(try Self.decode(try Self.fixture(version: index + 1)) == expected, "version \(index + 1)")
        }
    }

    /// The version 9 fixture: version 8's scene with its second tile three levels up, on a cliff.
    static let fixtureSceneV9: SceneFile = {
        var scene = fixtureSceneV8
        scene.views[0].frame.tiles[1].level = 3
        scene.views[0].frame.tiles[1].cliff = .region("sheet", "cell1", .nearest)
        return scene
    }()

    @Test func `E-SER-2 the version 9 fixture decodes and versions 1 to 8 read as they did`() throws {
        let bytes = try Self.fixture(version: 9)
        let scene = try Self.decode(bytes)
        #expect(scene == Self.fixtureSceneV9)
        // Written back as the current version, with everything version 9 holds spelled the same way.
        let current = Self.asCurrent(String(decoding: bytes, as: UTF8.self), from: 9)
        #expect(String(decoding: try Self.encode(scene), as: UTF8.self) == current)
        #expect(String(decoding: try Self.encode(Self.fixtureSceneV9), as: UTF8.self) == current)
        #expect(try Self.decode(current) == scene)
        // A sprite of version 9 has no sort box.
        #expect(scene.views.allSatisfy { $0.frame.sprites.allSatisfy { $0.box == nil } })
        let frame = try #require(scene.view(named: "main")).frame
        #expect(frame.tiles.map(\.level) == [0, 3] && frame.tiles.map(\.cliff) == [nil, .region("sheet", "cell1", .nearest)])
        // It differs from version 8's scene in what version 9 added and in nothing else.
        var plain = scene
        plain.views[0].frame.tiles[1].level = 0
        plain.views[0].frame.tiles[1].cliff = nil
        #expect(plain == Self.fixtureSceneV8 && scene != Self.fixtureSceneV8)
        // Versions 1 to 8 decode to the scenes they always did.
        let known = [
            Self.fixtureScene, Self.fixtureSceneV2, Self.fixtureSceneV3, Self.fixtureSceneV4, Self.fixtureSceneV5, Self.fixtureSceneV6,
            Self.fixtureSceneV7, Self.fixtureSceneV8,
        ]
        for (index, expected) in known.enumerated() {
            #expect(try Self.decode(try Self.fixture(version: index + 1)) == expected, "version \(index + 1)")
        }
    }

    /// The version 10 fixture: version 9's scene with a box on its first sprite and a flat one on its third.
    static let fixtureSceneV10: SceneFile = {
        var scene = fixtureSceneV9
        scene.views[0].frame.sprites[0].box = SortBox(min: GridPoint(i: -0.5, j: 0, h: 0), max: GridPoint(i: 1, j: 2.25, h: 3))
        scene.views[0].frame.sprites[2].box = SortBox(footprintI: 1, footprintJ: 1, height: 0)
        return scene
    }()

    @Test func `E-SER-2 a version-10 fixture decodes and a version-9 sprite has no box`() throws {
        let bytes = try Self.fixture(version: 10)
        let scene = try Self.decode(bytes)
        #expect(scene == Self.fixtureSceneV10)
        // Written back as the current version, with everything version 10 holds spelled the same way.
        let current = Self.asCurrent(String(decoding: bytes, as: UTF8.self), from: 10)
        #expect(String(decoding: try Self.encode(scene), as: UTF8.self) == current)
        #expect(String(decoding: try Self.encode(Self.fixtureSceneV10), as: UTF8.self) == current)
        #expect(try Self.decode(current) == scene)
        #expect(scene.views[0].frame.sprites.map(\.box) == [
            SortBox(min: GridPoint(i: -0.5, j: 0, h: 0), max: GridPoint(i: 1, j: 2.25, h: 3)), nil,
            SortBox(min: GridPoint(i: 0, j: 0, h: 0), max: GridPoint(i: 1, j: 1, h: 0)),
        ])
        // It differs from version 9's scene in what version 10 added and in nothing else.
        var plain = scene
        plain.views[0].frame.sprites[0].box = nil
        plain.views[0].frame.sprites[2].box = nil
        #expect(plain == Self.fixtureSceneV9 && scene != Self.fixtureSceneV9)
        // Versions 5 to 9 have sprites without a box, and decode to the scenes they always did.
        let known = [Self.fixtureSceneV5, Self.fixtureSceneV6, Self.fixtureSceneV7, Self.fixtureSceneV8, Self.fixtureSceneV9]
        for (index, expected) in known.enumerated() {
            let earlier = try Self.decode(try Self.fixture(version: index + 5))
            #expect(earlier == expected, "version \(index + 5)")
            #expect(earlier.views.allSatisfy { $0.frame.sprites.allSatisfy { $0.box == nil } })
        }
    }

    /// The version 11 fixture: version 10's scene with content on its two layers (the ground's first row has a
    /// gap and its second a run across a chunk's edge), a third layer that both lists of the main view name and
    /// the minimap names too, and a fourth without content; a hit on every quad and on the first sprite, every
    /// shape once and two of them on one mask; and two bars, one on each anchor.
    static func fixtureSceneV11() throws -> SceneFile {
        var scene = fixtureSceneV10
        let stone = Tile(at: LatticePoint(i: 0, j: 0), fill: .color(RGBA8(128, 128, 128, 255)))
        let raised = Tile(
            at: LatticePoint(i: -1, j: 0), fill: .region("sheet", "cell0", .linear),
            crossfade: Tile.Crossfade(to: .texture("flat/red-half"), progress: 0.5), overlay: .color(RGBA8(0, 0, 64, 64)),
            desaturate: 0.25, dim: 0.75, level: 2, cliff: .region("sheet", "cell1", .nearest))
        let stones = [(-2, 0), (1, 0), (15, 1), (16, 1)].map { point -> Tile in
            var tile = stone
            tile.at = LatticePoint(i: point.0, j: point.1)
            return tile
        }
        let ground = try TileLayer(bounds: GridBounds(i: -2...17, j: 0...1)).edit(setting: stones + [raised])
        let overlay = try TileLayer(bounds: GridBounds(i: 0...3, j: 0...3))
            .edit(setting: [Tile(at: LatticePoint(i: 1, j: 1), fill: .color(RGBA8(0, 64, 0, 128)))])
        let both = try TileLayer(bounds: GridBounds(i: 0...0, j: 0...0)).edit(setting: [stone])
        scene.layers = [
            SceneTileLayer(name: "ground", snapshot: ground), SceneTileLayer(name: "overlay", snapshot: overlay),
            SceneTileLayer(name: "both", snapshot: both), SceneTileLayer(name: "names"),
        ]
        scene.views[0].frame.tileLayers = [ground, both]
        scene.views[0].frame.overlayLayers = [overlay, both]
        scene.views[1].frame.tileLayers = [both]
        let mask = try #require(HitMask(width: 3, height: 2, packedBits: [0b1010_0100]))
        let rect = CanvasRect(x: 1, y: 2, width: 3, height: 4)
        scene.views[0].frame.quads[0].hit = Hit(id: PickID(0), shape: .canvas, mask: mask)
        scene.views[0].frame.quads[1].hit = Hit(id: PickID(.max), shape: .rectangle(rect), mask: mask)
        scene.views[0].frame.quads[2].hit = Hit(id: PickID(1 << 53), shape: .ellipse(rect))
        scene.views[0].frame.quads[3].hit = Hit(id: PickID(7), shape: .diamond(rect))
        scene.views[0].frame.sprites[0].hit = Hit(
            id: PickID(7), shape: .polygon([CanvasPoint(x: 0, y: 0), CanvasPoint(x: 8, y: 0), CanvasPoint(x: 4, y: 6.5)]))
        scene.views[0].frame.bars = [
            Bar(
                anchor: .world(WorldPoint(x: 12.5, y: -3)), rect: PixelRect(x: -6, y: -16, width: 12, height: 2.5), fraction: 0.45,
                fill: RGBA8(40, 200, 80), track: RGBA8(20, 20, 20, 160)),
            Bar(anchor: .grid(GridPoint(i: 2, j: 3, h: 1)), rect: PixelRect(x: 0, y: 0, width: 8, height: 1), fraction: 1, fill: .white),
        ]
        return scene
    }

    /// `scene` without what version 11 added: its layers names alone, its frames without layers and bars,
    /// nothing with a hit.
    static func withoutVersion11(_ scene: SceneFile) -> SceneFile {
        var plain = scene
        plain.layers = scene.layers.map { SceneTileLayer(name: $0.name) }
        for view in plain.views.indices {
            plain.views[view].frame.tileLayers = []
            plain.views[view].frame.overlayLayers = []
            plain.views[view].frame.bars = []
            for quad in plain.views[view].frame.quads.indices {
                plain.views[view].frame.quads[quad].hit = nil
            }
            for sprite in plain.views[view].frame.sprites.indices {
                plain.views[view].frame.sprites[sprite].hit = nil
            }
        }
        return plain
    }

    @Test func `E-SER-2 the version 11 fixture decodes to its known scene and versions 1 to 10 read as they did`() throws {
        let bytes = try Self.fixture(version: 11)
        let text = String(decoding: bytes, as: UTF8.self)
        let scene = try Self.decode(bytes)
        let known = try Self.fixtureSceneV11()
        // The fixture is canonical: the known scene is written as it, and it is written back as itself.
        let written = String(decoding: try Self.encode(known), as: UTF8.self)
        #expect(written == text, "the known scene is written as:\n\(written)")
        #expect(try Self.encode(scene) == bytes)
        // Its layers, tile by tile: a decoded layer is a new layer, never `==` the one it was written from.
        #expect(scene.layers.map(\.name) == ["ground", "overlay", "both", "names"])
        #expect(scene.layers.map { $0.snapshot?.tileCount } == [5, 1, 1, nil] && scene.layers.map { $0.snapshot?.maxLevel } == [2, 0, 0, nil])
        for (decoded, expected) in zip(scene.layers, known.layers) {
            #expect(SceneFileLayerTests.sameTiles(decoded.snapshot, expected.snapshot), "\(decoded.name)")
            #expect(decoded.snapshot == nil || decoded.snapshot != expected.snapshot, "\(decoded.name)")
        }
        let ground = try #require(scene.layers[0].snapshot)
        #expect(ground.bounds == GridBounds(i: -2...17, j: 0...1))
        #expect(ground.tile(at: LatticePoint(i: -1, j: 0))?.level == 2 && ground.tile(at: LatticePoint(i: 0, j: 0)) == nil)
        #expect(ground.tile(at: LatticePoint(i: 16, j: 1)) == Tile(at: LatticePoint(i: 16, j: 1), fill: .color(RGBA8(128, 128, 128, 255))))
        // A row with a gap is two runs, and the run over the chunk's edge is one: three in all, of two looks.
        #expect(ground.content().runs.map(\.at) == [LatticePoint(i: -2, j: 0), LatticePoint(i: 1, j: 0), LatticePoint(i: 15, j: 1)])
        #expect(ground.content().runs.map(\.looks) == [[0, 1], [0], [0, 0]] && ground.content().runs.map(\.levels) == [[0, 2], [0], [0, 0]])
        // The frames name the layers: one snapshot wherever one layer is named.
        let main = try #require(scene.view(named: "main")).frame, minimap = try #require(scene.view(named: "minimap")).frame
        let snapshots = scene.layers.compactMap(\.snapshot)
        #expect(snapshots.count == 3 && main.tileLayers == [snapshots[0], snapshots[2]] && main.overlayLayers == [snapshots[1], snapshots[2]])
        #expect(minimap.tileLayers == [snapshots[2]] && minimap.overlayLayers.isEmpty)
        // Hits: every shape, the ids as written, one mask on two hits and once in the file.
        let rect = CanvasRect(x: 1, y: 2, width: 3, height: 4)
        #expect(main.quads.map { $0.hit?.shape } == [.canvas, .rectangle(rect), .ellipse(rect), .diamond(rect)])
        #expect(main.quads.map { $0.hit?.id.value } == [0, .max, 9_007_199_254_740_992, 7])
        #expect(main.sprites.map { $0.hit?.id.value } == [7, nil, nil])
        #expect(main.sprites[0].hit?.shape == .polygon([CanvasPoint(x: 0, y: 0), CanvasPoint(x: 8, y: 0), CanvasPoint(x: 4, y: 6.5)]))
        let mask = try #require(main.quads[0].hit?.mask)
        #expect(main.quads[1].hit?.mask == mask && main.quads[2].hit?.mask == nil && mask.width == 3 && mask.height == 2)
        #expect((0..<6).map { mask.isOpaque(x: $0 % 3, y: $0 / 3) } == [true, false, true, false, false, true])
        #expect(text.contains("\"id\": \"18446744073709551615\"") && Self.occurrences(of: "\"bits\": ", in: text) == 1)
        #expect(text.contains("{\"bits\": \"pA==\", \"height\": 2, \"width\": 3}"))
        // Bars, on both anchors.
        #expect(main.bars.map(\.anchor) == [.world(WorldPoint(x: 12.5, y: -3)), .grid(GridPoint(i: 2, j: 3, h: 1))])
        #expect(main.bars.map(\.fraction) == [0.45, 1] && main.bars[0].track == RGBA8(20, 20, 20, 160) && main.bars[1].track == .clear)
        // It differs from version 10's scene in what version 11 added and in nothing else, and so does the
        // known scene: everything of it that is not a layer's identity is equal.
        #expect(Self.withoutVersion11(scene) == Self.withoutVersion11(known))
        var plain = Self.withoutVersion11(scene)
        plain.layers.removeLast(2)
        #expect(plain == Self.fixtureSceneV10)
        var hitless = scene, hitlessKnown = known
        hitless.layers = []
        hitlessKnown.layers = []
        for view in hitless.views.indices {
            hitless.views[view].frame.tileLayers = []
            hitless.views[view].frame.overlayLayers = []
            hitlessKnown.views[view].frame.tileLayers = []
            hitlessKnown.views[view].frame.overlayLayers = []
        }
        #expect(hitless == hitlessKnown && hitless.views[0].frame.bars.count == 2)
        // Versions 1 to 10 decode to the scenes they always did.
        let earlier = [
            Self.fixtureScene, Self.fixtureSceneV2, Self.fixtureSceneV3, Self.fixtureSceneV4, Self.fixtureSceneV5, Self.fixtureSceneV6,
            Self.fixtureSceneV7, Self.fixtureSceneV8, Self.fixtureSceneV9, Self.fixtureSceneV10,
        ]
        for (index, expected) in earlier.enumerated() {
            #expect(try Self.decode(try Self.fixture(version: index + 1)) == expected, "version \(index + 1)")
        }
    }

    @Test func `E-SER-2 a file of versions 1 to 10 reads without layer content, hits, masks or bars`() throws {
        for version in 1...10 {
            let scene = try Self.decode(try Self.fixture(version: version))
            #expect(scene.layers.count == 2 && scene.layers.allSatisfy { $0.snapshot == nil }, "version \(version)")
            for view in scene.views {
                #expect(view.frame.tileLayers.isEmpty && view.frame.overlayLayers.isEmpty && view.frame.bars.isEmpty, "version \(version)")
                #expect(view.frame.quads.allSatisfy { $0.hit == nil } && view.frame.sprites.allSatisfy { $0.hit == nil }, "version \(version)")
            }
            #expect(Self.withoutVersion11(scene) == scene, "version \(version)")
            // Written back it says so: no mask, and every layer without content.
            let written = String(decoding: try Self.encode(scene), as: UTF8.self)
            #expect(written.contains("\n  \"masks\": [],\n") && Self.occurrences(of: "\"bounds\": null", in: written) == 2, "version \(version)")
            #expect(!written.contains("\"hit\": {") && !written.contains("\"bars\": [\n"), "version \(version)")
        }
    }

    /// One sprite of a version-10 file, with a box, in a frame on a grid.
    static let boxText = "\"box\": {\"max\": [1, 2, 0.5], \"min\": [0, 0, 0]}"
    static let boxBase = """
        {"format": "hearth-scene", "layers": [], "version": 10, "views": [{"name": "v", "target": {"format": "rgba8Unorm", "height": 1, "width": 1}, \
        "frame": {"camera": null, "clearColor": [0, 0, 0, 0], "projection": null, "quads": [], "tiles": [], "sprites": [{"alpha": 1, \(boxText), \
        "canvas": null, "grid": {"h": 0, "i": 1, "j": 2}, "inserts": [], "mirrorAxis": null, "mode": {"plain": {}}, \
        "order": {"band": 0, "depth": null, "id": 1, "part": 0}, "rect": {"height": 1, "width": 1, "x": 0, "y": 0}, "space": "world", \
        "stack": [], "tint": [255, 255, 255, 255]}]}}]}
        """

    @Test func `E-SER-1 a boxed sprite round-trips`() throws {
        var random = SplitMix64(seed: 0xB0C5_5E10)
        let decoded = try Self.decode(Self.boxBase)
        #expect(decoded.views[0].frame.sprites[0].box == SortBox(min: GridPoint(i: 0, j: 0, h: 0), max: GridPoint(i: 1, j: 2, h: 0.5)))
        for _ in 0..<1000 {
            var scene = decoded
            func value() -> Double { Double(Int64.random(in: -1_000_000...1_000_000, using: &random)) / Double([1, 3, 7, 1024][Int.random(in: 0...3, using: &random)]) }
            scene.views[0].frame.sprites[0].box = random.next() % 5 == 0 ? nil : SortBox(min: GridPoint(i: value(), j: value(), h: value()), max: GridPoint(i: value(), j: value(), h: value()))
            let bytes = try Self.encode(scene)
            let back = try Self.decode(bytes)
            // Equal, the box included, and byte for byte the same on the way out again.
            #expect(back == scene)
            #expect(try Self.encode(back) == bytes)
        }
        // A box lost on the way would show: the decoded frame is not equal without it.
        var lost = decoded
        lost.views[0].frame.sprites[0].box = nil
        #expect(lost != decoded)
    }

    @Test func `E-SER-2 a box that is not two points of three numbers is refused at its path`() throws {
        let path = "views[0].frame.sprites[0].box"
        func edited(_ to: String) -> EngineError? {
            Self.failure(Self.boxBase.replacingOccurrences(of: Self.boxText, with: "\"box\": \(to)"))
        }
        #expect(edited("null") == nil)
        #expect(edited("7") == .invalidSceneFile(path: path, reason: "expected an object"))
        #expect(Self.path(of: edited("{\"max\": [1, 2, 3]}")) == "\(path).min")
        #expect(Self.path(of: edited("{\"max\": [1, 2, 3], \"min\": [0, 0, 0], \"mid\": [0, 0, 0]}")) == "\(path).mid")
        #expect(edited("{\"max\": [1, 2, 3], \"min\": [0, 0]}") == .invalidSceneFile(path: "\(path).min", reason: "expected i, j and h"))
        #expect(edited("{\"max\": [1, 2, 3, 4], \"min\": [0, 0, 0]}") == .invalidSceneFile(path: "\(path).max", reason: "expected i, j and h"))
        #expect(Self.path(of: edited("{\"max\": [1, \"2\", 3], \"min\": [0, 0, 0]}")) == "\(path).max[1]")
        #expect(Self.path(of: edited("{\"max\": {\"i\": 1}, \"min\": [0, 0, 0]}")) == "\(path).max")
        // Version 10 always says it, if only that there is none; version 9 never does.
        #expect(Self.failure(Self.boxBase.replacingOccurrences(of: "\(Self.boxText), ", with: "")) == .invalidSceneFile(path: path, reason: "missing"))
        let asNine = Self.boxBase.replacingOccurrences(of: "\"version\": 10", with: "\"version\": 9")
        #expect(Self.failure(asNine) == .invalidSceneFile(path: path, reason: "unknown key"))
        #expect(try Self.decode(asNine.replacingOccurrences(of: "\(Self.boxText), ", with: "")).views[0].frame.sprites[0].box == nil)
    }

    @Test func `E-SER-1 a box value that is not finite is refused on write by name`() throws {
        let names = ["min.i", "min.j", "min.h", "max.i", "max.j", "max.h"]
        for (place, name) in names.enumerated() {
            var scene = try Self.decode(Self.boxBase)
            var box = try #require(scene.views[0].frame.sprites[0].box)
            switch place {
            case 0: box.min.i = .nan
            case 1: box.min.j = .infinity
            case 2: box.min.h = -.infinity
            case 3: box.max.i = .nan
            case 4: box.max.j = .infinity
            default: box.max.h = -.infinity
            }
            scene.views[0].frame.sprites[0].box = box
            #expect(Self.encodeFailure(scene) == .invalidSceneFile(path: "views[0].frame.sprites[0].box.\(name)", reason: "not a finite number"))
        }
    }

    static let terraceText = "{\"at\": [1, -2], \"cliff\": {\"texture\": \"c\"}, \"crossfade\": null, \"desaturate\": 0.25, \"dim\": 0.75, \"fill\": {\"color\": [5, 6, 7, 8]}, \"level\": 2, \"overlay\": null}"

    /// `cameraBase` as a version-9 file, its one tile two levels up on a cliff.
    static let terraceBase = cameraBase.replacingOccurrences(of: "\"version\": 8", with: "\"version\": 9")
        .replacingOccurrences(of: tileText, with: terraceText)

    @Test func `E-SER-2 a tile's level and cliff are version 9's and version 8 reads as it did`() throws {
        let tile = "views[0].frame.tiles[0]"
        #expect(Self.terraceBase.contains(Self.terraceText) && Self.terraceBase.contains("\"version\": 9") && !Self.terraceBase.contains(Self.tileText))
        var expected = try Self.decode(Self.cameraBase)
        expected.views[0].frame.tiles = [
            Tile(at: LatticePoint(i: 1, j: -2), fill: .color(RGBA8(5, 6, 7, 8)), desaturate: 0.25, dim: 0.75, level: 2, cliff: .texture("c"))
        ]
        #expect(try Self.decode(Self.terraceBase) == expected)
        func edited(_ from: String, _ to: String) -> EngineError? {
            #expect(Self.terraceText.contains(from), "\(from)")
            return Self.failure(Self.terraceBase.replacingOccurrences(of: Self.terraceText, with: Self.terraceText.replacingOccurrences(of: from, with: to)))
        }
        func decoded(_ from: String, _ to: String) throws -> Tile {
            try Self.decode(Self.terraceBase.replacingOccurrences(of: Self.terraceText, with: Self.terraceText.replacingOccurrences(of: from, with: to))).views[0].frame.tiles[0]
        }
        // No cliff is said as null; a cliff is any fill.
        #expect(try decoded("\"cliff\": {\"texture\": \"c\"}", "\"cliff\": null").cliff == nil)
        #expect(try decoded("\"cliff\": {\"texture\": \"c\"}", "\"cliff\": {\"color\": [1, 2, 3, 4]}").cliff == .color(RGBA8(1, 2, 3, 4)))
        #expect(try decoded("\"cliff\": {\"texture\": \"c\"}", "\"cliff\": {\"region\": {\"name\": \"r\", \"sampling\": \"linear\", \"texture\": \"c\"}}").cliff == .region("c", "r", .linear))
        #expect(Self.path(of: edited("\"cliff\": {\"texture\": \"c\"}", "\"cliff\": 7")) == "\(tile).cliff")
        #expect(Self.path(of: edited("\"cliff\": {\"texture\": \"c\"}", "\"cliff\": {\"texture\": 7}")) == "\(tile).cliff.texture")
        #expect(Self.path(of: edited("\"cliff\": {\"texture\": \"c\"}", "\"cliff\": {\"sprite\": 1}")) == "\(tile).cliff")
        // A level is an integer, read as it is written: the range is the renderer's to refuse.
        for (spelled, level) in [("0", 0), ("255", 255), ("256", 256), ("-1", -1), ("9223372036854775807", Int.max), ("-9223372036854775808", Int.min)] {
            #expect(try decoded("\"level\": 2", "\"level\": \(spelled)").level == level, "\(spelled)")
        }
        for spelled in ["2.5", "\"2\"", "null", "[2]", "true", "9223372036854775808"] {
            #expect(Self.path(of: edited("\"level\": 2", "\"level\": \(spelled)")) == "\(tile).level", "\(spelled)")
        }
        // Version 9 always says both, if only that there is no cliff and the level is 0; version 8 never does.
        #expect(edited("\"cliff\": {\"texture\": \"c\"}, ", "") == .invalidSceneFile(path: "\(tile).cliff", reason: "missing"))
        #expect(edited("\"level\": 2, ", "") == .invalidSceneFile(path: "\(tile).level", reason: "missing"))
        #expect(edited("\"level\": 2", "\"level\": 2, \"height\": 1") == .invalidSceneFile(path: "\(tile).height", reason: "unknown key"))
        let asEight = Self.terraceBase.replacingOccurrences(of: "\"version\": 9", with: "\"version\": 8")
        #expect(Self.failure(asEight) == .invalidSceneFile(path: "\(tile).cliff", reason: "unknown key"))
        #expect(Self.failure(asEight.replacingOccurrences(of: "\"cliff\": {\"texture\": \"c\"}, ", with: "")) == .invalidSceneFile(path: "\(tile).level", reason: "unknown key"))
        #expect(Self.failure(Self.cameraBase.replacingOccurrences(of: "\"version\": 8", with: "\"version\": 9")) == .invalidSceneFile(path: "\(tile).cliff", reason: "missing"))
        let flat = try Self.decode(Self.cameraBase).views[0].frame.tiles
        #expect(flat.count == 1 && flat.allSatisfy { $0.level == 0 && $0.cliff == nil })
    }

    static func cameraBits(_ scene: SceneFile) -> [UInt64] {
        scene.views.flatMap { view -> [UInt64] in
            guard let camera = view.frame.camera else { return [] }
            return [camera.scale, camera.translation.x, camera.translation.y, camera.pixelsPerPoint].map(\.bitPattern)
        }
    }

    @Test func `E-SER-1 a camera and a sprite's space round-trip byte for byte`() throws {
        var random = SplitMix64(seed: 0x5E50_0008)
        var cameras = 0, screens = 0
        for _ in 0..<1000 {
            var scene = Self.poseBaseScene
            if random.next() % 4 != 0 {
                // Any camera the engine holds: scales across the whole range that inverts, translations of any size.
                let scale = exp(Double.random(in: -300...300, using: &random))
                let display = [1, 2, 3, 2.625, exp(Double.random(in: -300...300, using: &random))][Int(random.next() % 5)]
                guard let camera = try? Camera(
                    scale: scale, translation: ViewPoint(x: Self.randomDouble(&random), y: Self.randomDouble(&random)),
                    pixelsPerPoint: display)
                else { continue }
                scene.views[0].frame.camera = camera
                cameras += 1
            }
            if random.next() % 2 == 0 {
                scene.views[0].frame.sprites[0].space = .screen
                screens += 1
            }
            let bytes = try Self.encode(scene)
            let decoded = try Self.decode(bytes)
            #expect(decoded == scene)
            #expect(try Self.encode(decoded) == bytes)
            #expect(Self.cameraBits(decoded) == Self.cameraBits(scene))
        }
        #expect(cameras > 500 && screens > 300)
        // The spelling: the numbers by key, the translation as a pair, a space by name, null for no camera.
        var scene = Self.poseBaseScene
        scene.views[0].frame.camera = try Camera(scale: 0.75, translation: ViewPoint(x: -0.0, y: 0.1), pixelsPerPoint: 3)
        scene.views[0].frame.sprites[0].space = .screen
        let text = String(decoding: try Self.encode(scene), as: UTF8.self)
        #expect(text.contains("\"camera\": {\n          \"pixelsPerPoint\": 3,\n          \"scale\": 0.75,\n          \"translation\": [-0, 0.1]\n        },\n        \"clearColor\""))
        #expect(text.contains("},\n            \"space\": \"screen\",\n            \"stack\": ["))
        #expect(try Self.decode(text) == scene)
        scene.views[0].frame.camera = nil
        scene.views[0].frame.sprites[0].space = .world
        let plain = String(decoding: try Self.encode(scene), as: UTF8.self)
        #expect(plain.contains("\"camera\": null,\n        \"clearColor\"") && plain.contains("\"space\": \"world\",\n"))
        // A scene file holds a screen sprite with a grid point as it is: the refusal is the renderer's.
        scene.views[0].frame.sprites[0].space = .screen
        scene.views[0].frame.sprites[0].grid = GridPoint(i: 1, j: 2)
        #expect(try Self.decode(try Self.encode(scene)) == scene)
        #expect(Sprite.Space.allCases.map(\.sceneName) == ["world", "screen"])
    }

    static let cameraText = "{\"pixelsPerPoint\": 3, \"scale\": 1.5, \"translation\": [12.25, -3]}"

    /// `tileBase` as a version-8 file: under a camera, its sprite in screen space.
    static let cameraBase = tileBase.replacingOccurrences(of: "\"version\": 7", with: "\"version\": 8")
        .replacingOccurrences(of: "\"clearColor\": [1, 2, 3, 4], ", with: "\"camera\": \(cameraText), \"clearColor\": [1, 2, 3, 4], ")
        .replacingOccurrences(of: "\"canvas\": {\"height\": 6, \"width\": 8}, ", with: "\"canvas\": {\"height\": 6, \"width\": 8}, \"space\": \"screen\", ")

    @Test func `E-SER-2 a camera or a space with a missing, unknown or malformed key is refused`() throws {
        let frame = "views[0].frame", sprite = "views[0].frame.sprites[0]"
        #expect(Self.cameraBase.contains(Self.cameraText) && Self.cameraBase.contains("\"space\": \"screen\"") && Self.cameraBase.contains("\"version\": 8"))
        var expected = try Self.decode(Self.tileBase)
        expected.views[0].frame.camera = try Camera(scale: 1.5, translation: ViewPoint(x: 12.25, y: -3), pixelsPerPoint: 3)
        expected.views[0].frame.sprites[0].space = .screen
        #expect(try Self.decode(Self.cameraBase) == expected)
        func camera(_ text: String) -> EngineError? {
            Self.failure(Self.cameraBase.replacingOccurrences(of: Self.cameraText, with: text))
        }
        func edited(_ from: String, _ to: String) -> EngineError? {
            #expect(Self.cameraText.contains(from), "\(from)")
            return camera(Self.cameraText.replacingOccurrences(of: from, with: to))
        }
        func space(_ text: String) -> EngineError? {
            Self.failure(Self.cameraBase.replacingOccurrences(of: "\"space\": \"screen\"", with: "\"space\": \(text)"))
        }
        // Absent is said as null.
        expected.views[0].frame.camera = nil
        #expect(try Self.decode(Self.cameraBase.replacingOccurrences(of: Self.cameraText, with: "null")) == expected)
        expected.views[0].frame.sprites[0].space = .world
        #expect(try Self.decode(Self.cameraBase.replacingOccurrences(of: Self.cameraText, with: "null").replacingOccurrences(of: "\"space\": \"screen\"", with: "\"space\": \"world\"")) == expected)
        // Every key of a camera, missing and unknown.
        let pairs = [("pixelsPerPoint", "3"), ("scale", "1.5"), ("translation", "[12.25, -3]")]
        for (key, _) in pairs {
            let missing = "{" + pairs.filter { $0.0 != key }.map { "\"\($0.0)\": \($0.1)" }.joined(separator: ", ") + "}"
            #expect(camera(missing) == .invalidSceneFile(path: "\(frame).camera.\(key)", reason: "missing"), "\(key)")
        }
        #expect(edited("\"scale\": 1.5", "\"scale\": 1.5, \"zoom\": 2") == .invalidSceneFile(path: "\(frame).camera.zoom", reason: "unknown key"))
        // The numbers.
        for (key, value) in pairs.prefix(2) {
            for spelled in ["\"1\"", "null", "[1]", "1e999", "true"] {
                #expect(Self.path(of: edited("\"\(key)\": \(value)", "\"\(key)\": \(spelled)")) == "\(frame).camera.\(key)", "\(key) \(spelled)")
            }
        }
        // A translation is two numbers.
        for spelled in ["[1]", "[1, 2, 3]", "[]"] {
            #expect(edited("[12.25, -3]", spelled) == .invalidSceneFile(path: "\(frame).camera.translation", reason: "expected x and y"), "\(spelled)")
        }
        #expect(Self.path(of: edited("[12.25, -3]", "7")) == "\(frame).camera.translation")
        #expect(Self.path(of: edited("[12.25, -3]", "[\"a\", 1]")) == "\(frame).camera.translation[0]")
        #expect(Self.path(of: edited("[12.25, -3]", "[1, null]")) == "\(frame).camera.translation[1]")
        #expect(Self.path(of: edited("[12.25, -3]", "[1e999, 1]")) == "\(frame).camera.translation[0]")
        // A camera the engine refuses is refused where the file holds it, with the engine's reason.
        #expect(edited("\"scale\": 1.5", "\"scale\": 0") == .invalidSceneFile(path: "\(frame).camera", reason: "invalid camera: its scale is not positive or has no inverse"))
        #expect(edited("\"scale\": 1.5", "\"scale\": -1.5") == .invalidSceneFile(path: "\(frame).camera", reason: "invalid camera: its scale is not positive or has no inverse"))
        #expect(edited("\"pixelsPerPoint\": 3", "\"pixelsPerPoint\": 0") == .invalidSceneFile(path: "\(frame).camera", reason: "invalid camera: its pixelsPerPoint is not positive or has no inverse"))
        #expect(edited("\"pixelsPerPoint\": 3", "\"pixelsPerPoint\": 1e300") == nil)
        #expect(edited("\"pixelsPerPoint\": 3, \"scale\": 1.5", "\"pixelsPerPoint\": 1e300, \"scale\": 1e300") == .invalidSceneFile(path: "\(frame).camera", reason: "invalid camera: its scale * pixelsPerPoint is not positive or has no inverse"))
        #expect(Self.path(of: camera("7")) == "\(frame).camera" && Self.path(of: camera("[]")) == "\(frame).camera")
        // A space is one of two names.
        #expect(space("\"hud\"") == .invalidSceneFile(path: "\(sprite).space", reason: "unknown space \"hud\""))
        #expect(space("\"World\"") == .invalidSceneFile(path: "\(sprite).space", reason: "unknown space \"World\""))
        for spelled in ["null", "1", "true", "[\"screen\"]", "{}"] {
            #expect(Self.path(of: space(spelled)) == "\(sprite).space", "\(spelled)")
        }
        // Version 8 always says both, if only that there is no camera; version 7 never does.
        #expect(Self.failure(Self.cameraBase.replacingOccurrences(of: "\"camera\": \(Self.cameraText), ", with: "")) == .invalidSceneFile(path: "\(frame).camera", reason: "missing"))
        #expect(Self.failure(Self.cameraBase.replacingOccurrences(of: "\"space\": \"screen\", ", with: "")) == .invalidSceneFile(path: "\(sprite).space", reason: "missing"))
        let asSeven = Self.cameraBase.replacingOccurrences(of: "\"version\": 8", with: "\"version\": 7")
        #expect(Self.failure(asSeven) == .invalidSceneFile(path: "\(frame).camera", reason: "unknown key"))
        #expect(Self.failure(asSeven.replacingOccurrences(of: "\"camera\": \(Self.cameraText), ", with: "")) == .invalidSceneFile(path: "\(sprite).space", reason: "unknown key"))
        #expect(try Self.decode(Self.tileBase).views[0].frame.camera == nil)
        #expect(try Self.decode(Self.tileBase).views[0].frame.sprites.allSatisfy { $0.space == .world })
    }

    static func randomTile(_ random: inout SplitMix64) -> Tile {
        Tile(
            at: LatticePoint(i: Int(truncatingIfNeeded: random.next()) >> Int.random(in: 0...60, using: &random), j: Int.random(in: -40...40, using: &random)),
            fill: randomFill(&random),
            crossfade: random.next() % 2 == 0 ? nil : Tile.Crossfade(to: randomFill(&random), progress: randomFloat(&random)),
            overlay: random.next() % 2 == 0 ? nil : randomFill(&random), desaturate: randomFloat(&random), dim: randomFloat(&random),
            // Any level an `Int` holds, in the engine's range or not, and half the tiles on a cliff.
            level: [0, Int.random(in: 0...Tile.maximumLevel, using: &random), Int(truncatingIfNeeded: random.next())][Int(random.next() % 3)],
            cliff: random.next() % 2 == 0 ? nil : randomFill(&random))
    }

    static func tileBits(_ scene: SceneFile) -> [UInt32] {
        scene.views.flatMap { $0.frame.tiles.flatMap { [$0.crossfade?.progress ?? 0, $0.desaturate, $0.dim].map(\.bitPattern) } }
    }

    @Test func `E-SER-1 tiles round-trip byte for byte`() throws {
        var random = SplitMix64(seed: 0x5E50_0007)
        var tiles = 0, fades = 0, overlays = 0, cliffs = 0, raised = 0, beyond = 0
        for _ in 0..<1000 {
            var scene = Self.poseBaseScene
            // Written as they are, with a projection or without: the refusal is the renderer's.
            scene.views[0].frame.tiles = (0..<Int(random.next() % 5)).map { _ in Self.randomTile(&random) }
            tiles += scene.views[0].frame.tiles.count
            fades += scene.views[0].frame.tiles.filter { $0.crossfade != nil }.count
            overlays += scene.views[0].frame.tiles.filter { $0.overlay != nil }.count
            cliffs += scene.views[0].frame.tiles.filter { $0.cliff != nil }.count
            raised += scene.views[0].frame.tiles.filter { $0.level != 0 }.count
            beyond += scene.views[0].frame.tiles.filter { !(0...Tile.maximumLevel).contains($0.level) }.count
            let bytes = try Self.encode(scene)
            let decoded = try Self.decode(bytes)
            #expect(decoded == scene)
            #expect(try Self.encode(decoded) == bytes)
            #expect(Self.tileBits(decoded) == Self.tileBits(scene))
        }
        #expect(tiles > 1500 && fades > 600 && overlays > 600 && cliffs > 600 && raised > 800 && beyond > 300)
        // The spelling: a lattice point as a pair of integers, null for what a tile does not have, the level
        // (E-ELEV-1) as an integer whatever it is.
        var scene = Self.poseBaseScene
        scene.views[0].frame.tiles = [
            Tile(at: LatticePoint(i: Int.max, j: Int.min), fill: .texture("t")),
            Tile(
                at: LatticePoint(i: -1, j: 2), fill: .texture("t"), crossfade: Tile.Crossfade(to: .texture("u"), progress: -0.0), overlay: .texture("v"), desaturate: 0.1, dim: 16_777_216,
                level: -3, cliff: .texture("w")),
        ]
        let text = String(decoding: try Self.encode(scene), as: UTF8.self)
        #expect(text.contains("\"at\": [9223372036854775807, -9223372036854775808],\n            \"cliff\": null,\n            \"crossfade\": null,\n            \"desaturate\": 0,\n            \"dim\": 0,\n            \"fill\": {\"texture\": \"t\"},\n            \"level\": 0,\n            \"overlay\": null\n"))
        #expect(text.contains("\"at\": [-1, 2],\n            \"cliff\": {\"texture\": \"w\"},\n            \"crossfade\": {\n") && text.contains("\"fill\": {\"texture\": \"t\"},\n            \"level\": -3,\n            \"overlay\": {\"texture\": \"v\"}\n"))
        #expect(text.contains("\"crossfade\": {\n              \"progress\": -0,\n              \"to\": {\"texture\": \"u\"}\n            },\n            \"desaturate\": 0.1,\n            \"dim\": 16777216,\n"))
        #expect(text.contains("\"overlay\": {\"texture\": \"v\"}\n"))
        #expect(try Self.decode(text) == scene)
        // A tile's number that is not finite cannot be written, and the path names it.
        for bad in [Float.nan, .infinity, -.infinity] {
            var broken = scene
            broken.views[0].frame.tiles[1].crossfade?.progress = bad
            #expect(Self.encodeFailure(broken) == .invalidSceneFile(path: "views[0].frame.tiles[1].crossfade.progress", reason: "not a finite number"))
            broken = scene
            broken.views[0].frame.tiles[1].desaturate = bad
            #expect(Self.encodeFailure(broken) == .invalidSceneFile(path: "views[0].frame.tiles[1].desaturate", reason: "not a finite number"))
            broken = scene
            broken.views[0].frame.tiles[0].dim = bad
            #expect(Self.encodeFailure(broken) == .invalidSceneFile(path: "views[0].frame.tiles[0].dim", reason: "not a finite number"))
        }
        // No tiles is an empty list, and still a key.
        scene.views[0].frame.tiles = []
        #expect(String(decoding: try Self.encode(scene), as: UTF8.self).contains("\"tiles\": []\n"))
    }

    static let tileText = "{\"at\": [1, -2], \"crossfade\": {\"progress\": 0.5, \"to\": {\"texture\": \"u\"}}, \"desaturate\": 0.25, \"dim\": 0.75, \"fill\": {\"color\": [5, 6, 7, 8]}, \"overlay\": {\"texture\": \"v\"}}"

    /// `gridBase` as a version-7 file with one tile.
    static let tileBase = gridBase.replacingOccurrences(of: "\"version\": 6", with: "\"version\": 7")
        .replacingOccurrences(of: "}, \"name\": \"v\"", with: ", \"tiles\": [\(tileText)]}, \"name\": \"v\"")

    @Test func `E-SER-2 a tile with a missing, unknown or malformed key is refused`() throws {
        let frame = "views[0].frame", tile = "views[0].frame.tiles[0]"
        #expect(Self.tileBase.contains(Self.tileText) && Self.tileBase.contains("\"version\": 7"))
        var expected = try Self.decode(Self.gridBase)
        expected.views[0].frame.tiles = [
            Tile(
                at: LatticePoint(i: 1, j: -2), fill: .color(RGBA8(5, 6, 7, 8)), crossfade: Tile.Crossfade(to: .texture("u"), progress: 0.5),
                overlay: .texture("v"), desaturate: 0.25, dim: 0.75)
        ]
        #expect(try Self.decode(Self.tileBase) == expected)
        func edited(_ from: String, _ to: String) -> EngineError? {
            #expect(Self.tileText.contains(from), "\(from)")
            return Self.failure(Self.tileBase.replacingOccurrences(of: Self.tileText, with: Self.tileText.replacingOccurrences(of: from, with: to)))
        }
        // Absent is said as null.
        expected.views[0].frame.tiles[0].crossfade = nil
        expected.views[0].frame.tiles[0].overlay = nil
        let bare = Self.tileText.replacingOccurrences(of: "{\"progress\": 0.5, \"to\": {\"texture\": \"u\"}}", with: "null")
            .replacingOccurrences(of: "\"overlay\": {\"texture\": \"v\"}", with: "\"overlay\": null")
        #expect(try Self.decode(Self.tileBase.replacingOccurrences(of: Self.tileText, with: bare)) == expected)
        // Every key, missing and unknown.
        let pairs = [
            ("at", "[1, -2]"), ("crossfade", "{\"progress\": 0.5, \"to\": {\"texture\": \"u\"}}"), ("desaturate", "0.25"), ("dim", "0.75"),
            ("fill", "{\"color\": [5, 6, 7, 8]}"), ("overlay", "{\"texture\": \"v\"}"),
        ]
        for (key, _) in pairs {
            let missing = "{" + pairs.filter { $0.0 != key }.map { "\"\($0.0)\": \($0.1)" }.joined(separator: ", ") + "}"
            #expect(Self.failure(Self.tileBase.replacingOccurrences(of: Self.tileText, with: missing)) == .invalidSceneFile(path: "\(tile).\(key)", reason: "missing"), "\(key)")
        }
        #expect(edited("\"dim\": 0.75", "\"dim\": 0.75, \"height\": 1") == .invalidSceneFile(path: "\(tile).height", reason: "unknown key"))
        // A lattice point is two integers.
        for spelled in ["[1]", "[1, 2, 3]", "[]"] {
            #expect(edited("\"at\": [1, -2]", "\"at\": \(spelled)") == .invalidSceneFile(path: "\(tile).at", reason: "expected i and j"), "\(spelled)")
        }
        #expect(Self.path(of: edited("\"at\": [1, -2]", "\"at\": 7")) == "\(tile).at")
        #expect(Self.path(of: edited("\"at\": [1, -2]", "\"at\": [1.5, 2]")) == "\(tile).at[0]")
        #expect(Self.path(of: edited("\"at\": [1, -2]", "\"at\": [1, \"2\"]")) == "\(tile).at[1]")
        #expect(Self.path(of: edited("\"at\": [1, -2]", "\"at\": [1, 9223372036854775808]")) == "\(tile).at[1]")
        // A crossfade is a progress and a fill, each by key.
        #expect(edited("\"progress\": 0.5, ", "") == .invalidSceneFile(path: "\(tile).crossfade.progress", reason: "missing"))
        #expect(edited(", \"to\": {\"texture\": \"u\"}", "") == .invalidSceneFile(path: "\(tile).crossfade.to", reason: "missing"))
        #expect(edited("\"progress\": 0.5", "\"progress\": 0.5, \"from\": 1") == .invalidSceneFile(path: "\(tile).crossfade.from", reason: "unknown key"))
        #expect(Self.path(of: edited("\"progress\": 0.5", "\"progress\": \"half\"")) == "\(tile).crossfade.progress")
        #expect(Self.path(of: edited("\"progress\": 0.5", "\"progress\": 1e999")) == "\(tile).crossfade.progress")
        #expect(Self.path(of: edited("\"to\": {\"texture\": \"u\"}", "\"to\": {\"sprite\": 1}")) == "\(tile).crossfade.to")
        #expect(Self.path(of: edited("{\"progress\": 0.5, \"to\": {\"texture\": \"u\"}}", "7")) == "\(tile).crossfade")
        // The numbers and the fills.
        for key in ["desaturate", "dim"] {
            let value = key == "dim" ? "0.75" : "0.25"
            for spelled in ["\"1\"", "null", "[1]", "1e999", "true"] {
                #expect(Self.path(of: edited("\"\(key)\": \(value)", "\"\(key)\": \(spelled)")) == "\(tile).\(key)", "\(key) \(spelled)")
            }
        }
        #expect(Self.path(of: edited("\"fill\": {\"color\": [5, 6, 7, 8]}", "\"fill\": null")) == "\(tile).fill")
        #expect(Self.path(of: edited("\"fill\": {\"color\": [5, 6, 7, 8]}", "\"fill\": {\"color\": [5, 6, 7]}")) == "\(tile).fill.color")
        #expect(Self.path(of: edited("\"overlay\": {\"texture\": \"v\"}", "\"overlay\": {\"texture\": 7}")) == "\(tile).overlay.texture")
        #expect(Self.path(of: edited("\"overlay\": {\"texture\": \"v\"}", "\"overlay\": 7")) == "\(tile).overlay")
        // Tiles are a list, of objects.
        #expect(Self.path(of: Self.failure(Self.tileBase.replacingOccurrences(of: "[\(Self.tileText)]", with: "{}"))) == "\(frame).tiles")
        #expect(Self.path(of: Self.failure(Self.tileBase.replacingOccurrences(of: "[\(Self.tileText)]", with: "[7]"))) == "\(frame).tiles[0]")
        // Version 7 always says it, if only that there are none; version 6 never does.
        #expect(Self.failure(Self.tileBase.replacingOccurrences(of: ", \"tiles\": [\(Self.tileText)]", with: "")) == .invalidSceneFile(path: "\(frame).tiles", reason: "missing"))
        #expect(try Self.decode(Self.tileBase.replacingOccurrences(of: "[\(Self.tileText)]", with: "[]")).views[0].frame.tiles == [])
        let asSix = Self.tileBase.replacingOccurrences(of: "\"version\": 7", with: "\"version\": 6")
        #expect(Self.failure(asSix) == .invalidSceneFile(path: "\(frame).tiles", reason: "unknown key"))
        #expect(try Self.decode(Self.gridBase).views[0].frame.tiles == [])
    }

    static func randomDouble(_ random: inout SplitMix64) -> Double {
        switch random.next() % 4 {
        case 0: return Double(Int.random(in: -8192...8192, using: &random)) / 4
        case 1:
            let specials: [Double] = [0, -0.0, .leastNonzeroMagnitude, -.leastNormalMagnitude, .greatestFiniteMagnitude, 0.1, 1e-300, 9_007_199_254_740_992]
            return specials[Int(random.next() % UInt64(specials.count))]
        default:
            while true {
                let value = Double(bitPattern: random.next())
                if value.isFinite { return value }
            }
        }
    }

    static func doubleBits(_ scene: SceneFile) -> [UInt64] {
        scene.views.flatMap { view -> [UInt64] in
            var values = [Double]()
            if let projection = view.frame.projection {
                values += [projection.i, projection.j, projection.k, projection.origin].flatMap { [$0.x, $0.y] }
            }
            for sprite in view.frame.sprites {
                if let grid = sprite.grid { values += [grid.i, grid.j, grid.h] }
            }
            return values.map(\.bitPattern)
        }
    }

    @Test func `E-SER-1 a projection, a grid point and a default depth round-trip byte for byte`() throws {
        var random = SplitMix64(seed: 0x5E50_0006)
        var projections = 0, points = 0, defaults = 0
        for _ in 0..<1000 {
            var scene = Self.poseBaseScene
            if random.next() % 4 != 0 {
                let lattice = try GridProjectionTests.lattice(&random)
                let outline = (0..<Int.random(in: 3...6, using: &random)).map { _ in
                    LatticePoint(i: Int(truncatingIfNeeded: random.next()) >> Int.random(in: 0...60, using: &random), j: Int.random(in: -3...3, using: &random))
                }
                scene.views[0].frame.projection = try GridProjection(
                    i: lattice.i, j: lattice.j, k: WorldVector(x: Self.randomDouble(&random), y: Self.randomDouble(&random)),
                    origin: WorldPoint(x: Self.randomDouble(&random), y: Self.randomDouble(&random)), outline: outline)
                projections += 1
            }
            if random.next() % 4 != 0 {
                scene.views[0].frame.sprites[0].grid = GridPoint(i: Self.randomDouble(&random), j: Self.randomDouble(&random), h: Self.randomDouble(&random))
                points += 1
            }
            switch random.next() % 3 {
            case 0: break
            case 1: scene.views[0].frame.sprites[0].order = SpriteOrder(band: 3, depth: Self.randomFloat(&random), id: 7, part: 1)
            default:
                // Written as it is, with a grid point or without: the refusal is the renderer's.
                scene.views[0].frame.sprites[0].order = SpriteOrder(band: 3, id: Int(truncatingIfNeeded: random.next()))
                defaults += 1
            }
            let bytes = try Self.encode(scene)
            let decoded = try Self.decode(bytes)
            #expect(decoded == scene)
            #expect(try Self.encode(decoded) == bytes)
            #expect(Self.doubleBits(decoded) == Self.doubleBits(scene))
        }
        #expect(projections > 600 && points > 600 && defaults > 200)
        // The spelling: a projection's vectors as pairs, its outline as pairs of integers, a grid point by key.
        var scene = Self.poseBaseScene
        scene.views[0].frame.projection = try GridProjection.diamond(tileWidth: 48, tileHeight: 28, step: 14, origin: WorldPoint(x: -0.0, y: 0.1))
        scene.views[0].frame.sprites[0].grid = GridPoint(i: 1e21, j: -0.0, h: 0.1)
        scene.views[0].frame.sprites[0].order = SpriteOrder(id: 4)
        let text = String(decoding: try Self.encode(scene), as: UTF8.self)
        #expect(text.contains("\"i\": [24, 14],\n") && text.contains("\"origin\": [-0, 0.1],\n") && text.contains("\"k\": [0, -14],\n"))
        #expect(text.contains("\"grid\": {\"h\": 0.1, \"i\": 1e+21, \"j\": -0},\n"))
        #expect(text.contains("\"order\": {\"band\": 0, \"depth\": null, \"id\": 4, \"part\": 0},\n"))
        // A grid point that is not finite cannot be written, and the path names it.
        for bad in [Double.nan, .infinity, -.infinity] {
            for (name, point) in [("i", GridPoint(i: bad, j: 0)), ("j", GridPoint(i: 0, j: bad)), ("h", GridPoint(i: 0, j: 0, h: bad))] {
                scene.views[0].frame.sprites[0].grid = point
                #expect(Self.encodeFailure(scene) == .invalidSceneFile(path: "views[0].frame.sprites[0].grid.\(name)", reason: "not a finite number"))
            }
        }
    }

    static let projectionText = "{\"i\": [24, 14], \"j\": [-24, 14], \"k\": [0, -14], \"origin\": [3, 4], \"outline\": [[0, 0], [1, 0], [1, 1], [0, 1]]}"
    static let gridText = "{\"h\": 1, \"i\": 2, \"j\": 3}"

    /// `orderBase` as a version-6 file: on a projection, its sprite at a grid point.
    static let gridBase = orderBase.replacingOccurrences(of: "\"version\": 5", with: "\"version\": 6")
        .replacingOccurrences(of: "\"clearColor\": [1, 2, 3, 4], ", with: "\"clearColor\": [1, 2, 3, 4], \"projection\": \(projectionText), ")
        .replacingOccurrences(of: "\"canvas\": {\"height\": 6, \"width\": 8}, ", with: "\"canvas\": {\"height\": 6, \"width\": 8}, \"grid\": \(gridText), ")

    @Test func `E-SER-2 a projection or a grid point with a missing, unknown or malformed key is refused`() throws {
        let frame = "views[0].frame", sprite = "views[0].frame.sprites[0]"
        var expected = Self.poseBaseScene
        expected.views[0].frame.projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 3, y: 4))
        expected.views[0].frame.sprites[0].order = SpriteOrder(band: 2, depth: 1.5, id: 3, part: 4)
        expected.views[0].frame.sprites[0].inserts[0].layer.pose = .cell(column: 1, count: 2, row: 0, rows: 3)
        expected.views[0].frame.sprites[0].grid = GridPoint(i: 2, j: 3, h: 1)
        #expect(Self.gridBase.contains(Self.projectionText) && Self.gridBase.contains(Self.gridText))
        #expect(try Self.decode(Self.gridBase) == expected)
        func projection(_ text: String) -> EngineError? {
            Self.failure(Self.gridBase.replacingOccurrences(of: Self.projectionText, with: text))
        }
        func edited(_ from: String, _ to: String) -> EngineError? {
            #expect(Self.projectionText.contains(from), "\(from)")
            return projection(Self.projectionText.replacingOccurrences(of: from, with: to))
        }
        func grid(_ text: String) -> EngineError? {
            Self.failure(Self.gridBase.replacingOccurrences(of: Self.gridText, with: text))
        }
        // Absent is said as null.
        expected.views[0].frame.projection = nil
        #expect(try Self.decode(Self.gridBase.replacingOccurrences(of: Self.projectionText, with: "null")) == expected)
        expected.views[0].frame.sprites[0].grid = nil
        #expect(try Self.decode(Self.gridBase.replacingOccurrences(of: Self.projectionText, with: "null").replacingOccurrences(of: Self.gridText, with: "null")) == expected)
        // A depth of null is the grid's depth, in version 6 only.
        expected.views[0].frame.sprites[0].order = SpriteOrder(band: 2, id: 3, part: 4)
        let noDepth = Self.gridBase.replacingOccurrences(of: Self.projectionText, with: "null").replacingOccurrences(of: Self.gridText, with: "null")
            .replacingOccurrences(of: "\"depth\": 1.5", with: "\"depth\": null")
        #expect(try Self.decode(noDepth) == expected)
        #expect(Self.path(of: Self.failure(Self.orderBase.replacingOccurrences(of: "\"depth\": 1.5", with: "\"depth\": null"))) == "\(sprite).order.depth")
        #expect(Self.path(of: Self.failure(Self.gridBase.replacingOccurrences(of: "\"depth\": 1.5", with: "\"depth\": \"near\""))) == "\(sprite).order.depth")
        // Every key of a projection, missing and unknown.
        let pairs = [("i", "[24, 14]"), ("j", "[-24, 14]"), ("k", "[0, -14]"), ("origin", "[3, 4]"), ("outline", "[[0, 0], [1, 0], [1, 1], [0, 1]]")]
        for (key, _) in pairs {
            let missing = "{" + pairs.filter { $0.0 != key }.map { "\"\($0.0)\": \($0.1)" }.joined(separator: ", ") + "}"
            #expect(projection(missing) == .invalidSceneFile(path: "\(frame).projection.\(key)", reason: "missing"), "\(key)")
        }
        #expect(edited("\"i\": [24, 14]", "\"i\": [24, 14], \"zoom\": 2") == .invalidSceneFile(path: "\(frame).projection.zoom", reason: "unknown key"))
        // A vector is two numbers.
        for (key, value) in pairs.prefix(4) {
            for spelled in ["[1]", "[1, 2, 3]", "[]"] {
                #expect(edited("\"\(key)\": \(value)", "\"\(key)\": \(spelled)") == .invalidSceneFile(path: "\(frame).projection.\(key)", reason: "expected x and y"), "\(key) \(spelled)")
            }
            #expect(Self.path(of: edited("\"\(key)\": \(value)", "\"\(key)\": 7")) == "\(frame).projection.\(key)")
            #expect(Self.path(of: edited("\"\(key)\": \(value)", "\"\(key)\": [\"a\", 1]")) == "\(frame).projection.\(key)[0]")
            #expect(Self.path(of: edited("\"\(key)\": \(value)", "\"\(key)\": [1, null]")) == "\(frame).projection.\(key)[1]")
            #expect(Self.path(of: edited("\"\(key)\": \(value)", "\"\(key)\": [1e999, 1]")) == "\(frame).projection.\(key)[0]")
        }
        // An outline is a list of pairs of integers.
        #expect(edited("[[0, 0], [1, 0]", "[[0], [1, 0]") == .invalidSceneFile(path: "\(frame).projection.outline[0]", reason: "expected i and j"))
        #expect(edited("[1, 1], [0, 1]]", "[1, 1], [0, 1, 2]]") == .invalidSceneFile(path: "\(frame).projection.outline[3]", reason: "expected i and j"))
        #expect(Self.path(of: edited("[[0, 0], [1, 0]", "[[0.5, 0], [1, 0]")) == "\(frame).projection.outline[0][0]")
        #expect(Self.path(of: edited("[[0, 0], [1, 0]", "[[0, 0], [1, \"0\"]")) == "\(frame).projection.outline[1][1]")
        #expect(Self.path(of: edited("[[0, 0], [1, 0], [1, 1], [0, 1]]", "7")) == "\(frame).projection.outline")
        #expect(Self.path(of: edited("[[0, 0], [1, 0]", "[7, [1, 0]")) == "\(frame).projection.outline[0]")
        // A projection the engine refuses is refused where the file holds it, with the engine's reason.
        #expect(edited("\"i\": [24, 14]", "\"i\": [0, 0]") == .invalidSceneFile(path: "\(frame).projection", reason: "invalid grid: its axes i and j do not span the plane"))
        #expect(edited("\"i\": [24, 14]", "\"i\": [-24, 14]") == .invalidSceneFile(path: "\(frame).projection", reason: "invalid grid: its axes i and j do not span the plane"))
        #expect(edited("[[0, 0], [1, 0], [1, 1], [0, 1]]", "[[0, 0], [1, 0]]") == .invalidSceneFile(path: "\(frame).projection", reason: "invalid grid: a tile outline of 2 vertices is not a polygon"))
        #expect(edited("[[0, 0], [1, 0], [1, 1], [0, 1]]", "[]") == .invalidSceneFile(path: "\(frame).projection", reason: "invalid grid: a tile outline of 0 vertices is not a polygon"))
        #expect(edited("[[0, 0], [1, 0], [1, 1], [0, 1]]", "[[0, 0], [1, 0], [1, 1]]") == nil)
        #expect(Self.path(of: projection("7")) == "\(frame).projection" && Self.path(of: projection("[]")) == "\(frame).projection")
        // A grid point is three numbers by key.
        for key in ["h", "i", "j"] {
            let missing = "{" + ["h", "i", "j"].filter { $0 != key }.map { "\"\($0)\": 1" }.joined(separator: ", ") + "}"
            #expect(grid(missing) == .invalidSceneFile(path: "\(sprite).grid.\(key)", reason: "missing"), "\(key)")
            for spelled in ["\"1\"", "null", "[1]", "1e999", "true"] {
                let text = "{" + ["h", "i", "j"].map { "\"\($0)\": \($0 == key ? spelled : "1")" }.joined(separator: ", ") + "}"
                #expect(Self.path(of: grid(text)) == "\(sprite).grid.\(key)", "\(key) \(spelled)")
            }
        }
        #expect(grid("{\"h\": 1, \"i\": 2, \"j\": 3, \"k\": 4}") == .invalidSceneFile(path: "\(sprite).grid.k", reason: "unknown key"))
        #expect(Self.path(of: grid("7")) == "\(sprite).grid" && Self.path(of: grid("[1, 2, 3]")) == "\(sprite).grid")
        // Version 6 always says both, if only that there is none; version 5 never does.
        #expect(Self.failure(Self.gridBase.replacingOccurrences(of: "\"projection\": \(Self.projectionText), ", with: "")) == .invalidSceneFile(path: "\(frame).projection", reason: "missing"))
        #expect(Self.failure(Self.gridBase.replacingOccurrences(of: "\"grid\": \(Self.gridText), ", with: "")) == .invalidSceneFile(path: "\(sprite).grid", reason: "missing"))
        let asFive = Self.gridBase.replacingOccurrences(of: "\"version\": 6", with: "\"version\": 5")
        #expect(Self.failure(asFive) == .invalidSceneFile(path: "\(frame).projection", reason: "unknown key"))
        #expect(Self.failure(asFive.replacingOccurrences(of: "\"projection\": \(Self.projectionText), ", with: "")) == .invalidSceneFile(path: "\(sprite).grid", reason: "unknown key"))
        #expect(try Self.decode(Self.orderBase).views[0].frame.projection == nil)
    }

    @Test func `E-SER-1 a sprite's order and a cell's row round-trip byte for byte`() throws {
        var random = SplitMix64(seed: 0x5E50_0005)
        for _ in 0..<1000 {
            var scene = Self.poseBaseScene
            let depth = Self.randomFloat(&random)
            let key = SpriteOrder(
                band: Int.random(in: -3...10_000, using: &random), depth: depth, id: Int(truncatingIfNeeded: random.next()),
                part: Int.random(in: 0...16, using: &random))
            scene.views[0].frame.sprites[0].order = Bool.random(using: &random) ? key : nil
            // A cell is written as it is, in its grid or not: the refusal is the renderer's.
            let cell = SpriteLayer.Pose.cell(
                column: Int.random(in: -3...20, using: &random), count: Int.random(in: -3...20, using: &random),
                row: Int.random(in: -3...20, using: &random), rows: Int.random(in: -3...20, using: &random))
            scene.views[0].frame.sprites[0].inserts[0].layer.pose = cell
            let bytes = try Self.encode(scene)
            let decoded = try Self.decode(bytes)
            #expect(decoded == scene)
            #expect(try Self.encode(decoded) == bytes)
            #expect(decoded.views[0].frame.sprites[0].order?.depth?.bitPattern == scene.views[0].frame.sprites[0].order?.depth?.bitPattern)
        }
        // The ends of Int, and a depth of negative zero, are kept.
        var ends = Self.poseBaseScene
        ends.views[0].frame.sprites[0].order = SpriteOrder(band: .min, depth: -0.0, id: .max, part: .min)
        let decoded = try Self.decode(try Self.encode(ends))
        #expect(decoded.views[0].frame.sprites[0].order == SpriteOrder(band: .min, depth: 0, id: .max, part: .min))
        #expect(decoded.views[0].frame.sprites[0].order?.depth?.sign == .minus)
        #expect(String(decoding: try Self.encode(ends), as: UTF8.self).contains("\"order\": {\"band\": -9223372036854775808, \"depth\": -0, \"id\": 9223372036854775807, \"part\": -9223372036854775808}"))
        // A depth that is not finite cannot be written, and the path names it.
        ends.views[0].frame.sprites[0].order?.depth = .nan
        #expect(Self.path(of: Self.encodeFailure(ends)) == "views[0].frame.sprites[0].order.depth")
    }

    static let orderBase = poseBase.replacingOccurrences(of: "\"version\": 4", with: "\"version\": 5")
        .replacingOccurrences(of: "\"mode\": {\"plain\": {}}, ", with: "\"mode\": {\"plain\": {}}, \"order\": {\"band\": 2, \"depth\": 1.5, \"id\": 3, \"part\": 4}, ")
        .replacingOccurrences(of: "{\"column\": 1, \"count\": 2}", with: "{\"column\": 1, \"count\": 2, \"row\": 0, \"rows\": 3}")

    @Test func `E-SER-2 an order with a missing, unknown or non-integer key is refused`() throws {
        let sprite = "views[0].frame.sprites[0]"
        var expected = Self.poseBaseScene
        expected.views[0].frame.sprites[0].order = SpriteOrder(band: 2, depth: 1.5, id: 3, part: 4)
        expected.views[0].frame.sprites[0].inserts[0].layer.pose = .cell(column: 1, count: 2, row: 0, rows: 3)
        #expect(try Self.decode(Self.orderBase) == expected)
        let orderText = "{\"band\": 2, \"depth\": 1.5, \"id\": 3, \"part\": 4}"
        func with(_ order: String) -> EngineError? {
            Self.failure(Self.orderBase.replacingOccurrences(of: orderText, with: order))
        }
        #expect(with("null") == nil)
        let pairs = [("band", "2"), ("depth", "1.5"), ("id", "3"), ("part", "4")]
        for (key, _) in pairs {
            let missing = "{" + pairs.filter { $0.0 != key }.map { "\"\($0.0)\": \($0.1)" }.joined(separator: ", ") + "}"
            #expect(with(missing) == .invalidSceneFile(path: "\(sprite).order.\(key)", reason: "missing"), "\(key)")
        }
        #expect(with("{\"band\": 2, \"depth\": 1.5, \"id\": 3, \"part\": 4, \"box\": 1}") == .invalidSceneFile(path: "\(sprite).order.box", reason: "unknown key"))
        // Band, id and part are integers, read exactly; the depth is any finite number.
        for (key, value) in [("band", "2"), ("id", "3"), ("part", "4")] {
            for spelled in ["1.0", "1e2", "\"1\"", "null", "9223372036854775808", "true"] {
                let text = orderText.replacingOccurrences(of: "\"\(key)\": \(value)", with: "\"\(key)\": \(spelled)")
                #expect(Self.path(of: with(text)) == "\(sprite).order.\(key)", "\(key) \(spelled)")
            }
        }
        for spelled in ["\"deep\"", "null", "1e99", "[1]"] {
            #expect(Self.path(of: with(orderText.replacingOccurrences(of: "1.5", with: spelled))) == "\(sprite).order.depth", "\(spelled)")
        }
        #expect(Self.path(of: with("7")) == "\(sprite).order" && Self.path(of: with("[]")) == "\(sprite).order")
        // Version 5 always says it, if only that there is none; version 4 never does.
        #expect(Self.failure(Self.orderBase.replacingOccurrences(of: "\"order\": \(orderText), ", with: "")) == .invalidSceneFile(path: "\(sprite).order", reason: "missing"))
        #expect(Self.failure(Self.orderBase.replacingOccurrences(of: "\"version\": 5", with: "\"version\": 4")) == .invalidSceneFile(path: "\(sprite).order", reason: "unknown key"))
        let noOrder = Self.orderBase.replacingOccurrences(of: "\"order\": \(orderText), ", with: "").replacingOccurrences(of: "\"version\": 5", with: "\"version\": 4")
        #expect(Self.path(of: Self.failure(noOrder))?.hasPrefix("\(sprite).inserts[0].layer.pose.cell.row") == true)
        #expect(try Self.decode(Self.poseBase) == Self.poseBaseScene)
        // A cell of version 5 says its row and rows, as integers.
        let cellText = "{\"column\": 1, \"count\": 2, \"row\": 0, \"rows\": 3}"
        let cell = "\(sprite).inserts[0].layer.pose.cell"
        #expect(Self.failure(Self.orderBase.replacingOccurrences(of: cellText, with: "{\"column\": 1, \"count\": 2}")) == .invalidSceneFile(path: "\(cell).row", reason: "missing"))
        #expect(Self.failure(Self.orderBase.replacingOccurrences(of: cellText, with: "{\"column\": 1, \"count\": 2, \"row\": 0}")) == .invalidSceneFile(path: "\(cell).rows", reason: "missing"))
        #expect(Self.path(of: Self.failure(Self.orderBase.replacingOccurrences(of: "\"row\": 0", with: "\"row\": 0.5"))) == "\(cell).row")
        #expect(Self.path(of: Self.failure(Self.orderBase.replacingOccurrences(of: "\"rows\": 3", with: "\"rows\": \"3\""))) == "\(cell).rows")
    }

    /// A small valid version-4 file with a canvas, a mirror axis, a turned layer and a cell, written compactly so
    /// the shape tests can edit it by text.
    static let poseBase = #"{"format": "hearth-scene", "layers": [], "version": 4, "views": [{"frame": {"clearColor": [1, 2, 3, 4], "quads": [], "sprites": [{"alpha": 0.5, "canvas": {"height": 6, "width": 8}, "inserts": [{"layer": {"fill": {"texture": "t"}, "intensity": 0.25, "kind": "glow", "pose": {"cell": {"column": 1, "count": 2}}}, "slot": "s"}], "mirrorAxis": 2.5, "mode": {"plain": {}}, "rect": {"height": 4, "width": 3, "x": 1, "y": 2}, "stack": [{"layer": {"fill": {"color": [5, 6, 7, 8]}, "intensity": 1, "kind": "surface", "pose": {"turned": {"degrees": 30, "pivot": {"x": 1.5, "y": 2}}}}}, {"slot": "s"}], "tint": [9, 10, 11, 12]}]}, "name": "v", "target": {"format": "rgba8Unorm", "height": 2, "width": 2}}]}"#

    static let poseBaseScene = SceneFile(views: [
        SceneView(
            name: "v", target: RenderTarget(width: 2, height: 2),
            frame: FrameDescription(clearColor: RGBA8(1, 2, 3, 4), sprites: [
                Sprite(
                    rect: PixelRect(x: 1, y: 2, width: 3, height: 4),
                    stack: [
                        .layer(SpriteLayer(fill: .color(RGBA8(5, 6, 7, 8)), pose: .turned(degrees: 30, pivot: CanvasPoint(x: 1.5, y: 2)))),
                        .slot("s"),
                    ],
                    inserts: [Sprite.Insert(slot: "s", layer: SpriteLayer(fill: .texture("t"), kind: .glow, intensity: 0.25, pose: .cell(column: 1, count: 2)))],
                    tint: RGBA8(9, 10, 11, 12), alpha: 0.5, canvas: CanvasSize(width: 8, height: 6), mirrorAxis: 2.5)
            ]))
    ])

    static let turnedText = "{\"turned\": {\"degrees\": 30, \"pivot\": {\"x\": 1.5, \"y\": 2}}}"
    static let cellText = "{\"cell\": {\"column\": 1, \"count\": 2}}"

    @Test func `E-SER-2 poses, a canvas and a mirror axis are version 4's and version 3 reads as it did`() throws {
        #expect(try Self.decode(Self.poseBase) == Self.poseBaseScene)
        #expect(try Self.decode(try Self.encode(Self.poseBaseScene)) == Self.poseBaseScene)
        let sprite = "views[0].frame.sprites[0]"
        // Version 3 is frozen: a sprite of its has none of the three keys.
        let earlier = Self.poseBase.replacingOccurrences(of: "\"version\": 4", with: "\"version\": 3")
        #expect(Self.failure(earlier) == .invalidSceneFile(path: "\(sprite).canvas", reason: "unknown key"))
        let axisOnly = Self.spriteBase.replacingOccurrences(of: "\"alpha\": 0.5, ", with: "\"alpha\": 0.5, \"mirrorAxis\": null, ")
        #expect(Self.failure(axisOnly) == .invalidSceneFile(path: "\(sprite).mirrorAxis", reason: "unknown key"))
        let posed = Self.spriteBase.replacingOccurrences(of: "\"kind\": \"surface\"", with: "\"kind\": \"surface\", \"pose\": {\"rest\": {}}")
        #expect(Self.failure(posed) == .invalidSceneFile(path: "\(sprite).stack[0].layer.pose", reason: "unknown key"))
        #expect(try Self.decode(Self.spriteBase) == Self.spriteBaseScene)
        // Version 4 always says all three, if only that there is none.
        let later = Self.spriteBase.replacingOccurrences(of: "\"version\": 3", with: "\"version\": 4")
        #expect(Self.failure(later) == .invalidSceneFile(path: "\(sprite).canvas", reason: "missing"))
        let withCanvas = later.replacingOccurrences(of: "\"alpha\": 0.5, ", with: "\"alpha\": 0.5, \"canvas\": null, ")
        #expect(Self.failure(withCanvas) == .invalidSceneFile(path: "\(sprite).mirrorAxis", reason: "missing"))
        let withAxis = withCanvas.replacingOccurrences(of: "\"mode\": ", with: "\"mirrorAxis\": null, \"mode\": ")
        #expect(Self.failure(withAxis) == .invalidSceneFile(path: "\(sprite).stack[0].layer.pose", reason: "missing"))
        let stackPosed = withAxis.replacingOccurrences(of: "\"kind\": \"surface\"", with: "\"kind\": \"surface\", \"pose\": {\"rest\": {}}")
        #expect(Self.failure(stackPosed) == .invalidSceneFile(path: "\(sprite).inserts[0].layer.pose", reason: "missing"))
        let resting = withAxis.replacingOccurrences(of: "\"kind\": \"glow\"", with: "\"kind\": \"glow\", \"pose\": {\"rest\": {}}")
            .replacingOccurrences(of: "\"kind\": \"surface\"", with: "\"kind\": \"surface\", \"pose\": {\"rest\": {}}")
        // With nothing but absences it is version 3's sprite.
        #expect(try Self.decode(resting) == Self.spriteBaseScene)
        // Each pose has one spelling, in the stack and in an insert.
        for (pose, expected) in [
            ("{\"rest\": {}}", SpriteLayer.Pose.rest), (Self.cellText, .cell(column: 1, count: 2)),
            ("{\"cell\": {\"column\": -4, \"count\": 0}}", .cell(column: -4, count: 0)),
            (Self.turnedText, .turned(degrees: 30, pivot: CanvasPoint(x: 1.5, y: 2))),
            ("{\"turned\": {\"degrees\": -720.5, \"pivot\": {\"x\": -1e3, \"y\": 0}}}", .turned(degrees: -720.5, pivot: CanvasPoint(x: -1000, y: 0))),
        ] {
            let inStack = try Self.decode(Self.poseBase.replacingOccurrences(of: Self.turnedText, with: pose))
            #expect(inStack.views[0].frame.sprites[0].stack[0] == .layer(SpriteLayer(fill: .color(RGBA8(5, 6, 7, 8)), pose: expected)))
            let inInsert = try Self.decode(Self.poseBase.replacingOccurrences(of: Self.cellText, with: pose))
            #expect(inInsert.views[0].frame.sprites[0].inserts[0].layer.pose == expected)
            #expect(try Self.decode(try Self.encode(inInsert)) == inInsert)
        }
        // An absent canvas and an absent axis are null, each on its own.
        let noCanvas = try Self.decode(Self.poseBase.replacingOccurrences(of: "{\"height\": 6, \"width\": 8}", with: "null"))
        #expect(noCanvas.views[0].frame.sprites[0].canvas == nil && noCanvas.views[0].frame.sprites[0].mirrorAxis == 2.5)
        let noAxis = try Self.decode(Self.poseBase.replacingOccurrences(of: "\"mirrorAxis\": 2.5", with: "\"mirrorAxis\": null"))
        #expect(noAxis.views[0].frame.sprites[0].mirrorAxis == nil && noAxis.views[0].frame.sprites[0].canvas == CanvasSize(width: 8, height: 6))
        #expect(String(decoding: try Self.encode(noAxis), as: UTF8.self).contains("\"canvas\": {\"height\": 6, \"width\": 8},"))
        #expect(String(decoding: try Self.encode(noAxis), as: UTF8.self).contains("\"mirrorAxis\": null,"))
        #expect(String(decoding: try Self.encode(noCanvas), as: UTF8.self).contains("\"canvas\": null,"))
        #expect(String(decoding: try Self.encode(noCanvas), as: UTF8.self).contains("\"mirrorAxis\": 2.5,"))
        // Width and height are read each from its own key.
        let tall = try Self.decode(Self.poseBase.replacingOccurrences(of: "{\"height\": 6, \"width\": 8}", with: "{\"width\": 3, \"height\": 9}"))
        #expect(tall.views[0].frame.sprites[0].canvas == CanvasSize(width: 3, height: 9))
    }

    @Test func `E-SER-1 malformed poses, canvases and mirror axes throw invalidSceneFile with their path`() {
        #expect(Self.failure(Self.poseBase) == nil)
        let sprite = "views[0].frame.sprites[0]"
        let turned = "\(sprite).stack[0].layer.pose"
        let cell = "\(sprite).inserts[0].layer.pose"
        let cases: [(String, String, String)] = [
            ("{\"height\": 6, \"width\": 8}", "5", "\(sprite).canvas"),
            ("{\"height\": 6, \"width\": 8}", "[6, 8]", "\(sprite).canvas"),
            ("{\"height\": 6, \"width\": 8}", "{\"height\": 6}", "\(sprite).canvas.width"),
            ("{\"height\": 6, \"width\": 8}", "{\"width\": 8}", "\(sprite).canvas.height"),
            ("{\"height\": 6, \"width\": 8}", "{\"height\": 6, \"width\": 8, \"z\": 1}", "\(sprite).canvas.z"),
            ("{\"height\": 6, \"width\": 8}", "{\"height\": 6, \"width\": \"8\"}", "\(sprite).canvas.width"),
            ("{\"height\": 6, \"width\": 8}", "{\"height\": 1e39, \"width\": 8}", "\(sprite).canvas.height"),
            ("\"canvas\": {\"height\": 6, \"width\": 8}, ", "", "\(sprite).canvas"),
            ("\"mirrorAxis\": 2.5", "\"mirrorAxis\": \"2.5\"", "\(sprite).mirrorAxis"),
            ("\"mirrorAxis\": 2.5", "\"mirrorAxis\": true", "\(sprite).mirrorAxis"),
            ("\"mirrorAxis\": 2.5", "\"mirrorAxis\": -1e39", "\(sprite).mirrorAxis"),
            ("\"mirrorAxis\": 2.5", "\"mirrorAxis\": {}", "\(sprite).mirrorAxis"),
            ("\"mirrorAxis\": 2.5, ", "", "\(sprite).mirrorAxis"),
            (Self.turnedText, "{}", turned),
            (Self.turnedText, "\"rest\"", turned),
            (Self.turnedText, "{\"spun\": {}}", turned),
            (Self.turnedText, "{\"rest\": {}, \"cell\": {\"column\": 1, \"count\": 2}}", turned),
            (Self.turnedText, "{\"rest\": {}, \"z\": 1}", turned),
            (Self.turnedText, "{\"cell\": {\"column\": 1, \"count\": 2}, \"z\": 1}", turned),
            (Self.turnedText, "{\"rest\": {\"x\": 1}}", "\(turned).rest.x"),
            (Self.turnedText, "{\"rest\": []}", "\(turned).rest"),
            ("{\"degrees\": 30, \"pivot\": {\"x\": 1.5, \"y\": 2}}}", "{\"degrees\": 30, \"pivot\": {\"x\": 1.5, \"y\": 2}}, \"z\": 1}", turned),
            ("\"degrees\": 30, ", "", "\(turned).turned.degrees"),
            ("\"degrees\": 30", "\"degrees\": \"30\"", "\(turned).turned.degrees"),
            ("\"degrees\": 30", "\"degrees\": 1e39", "\(turned).turned.degrees"),
            ("\"degrees\": 30", "\"degrees\": 30, \"z\": 1", "\(turned).turned.z"),
            (", \"pivot\": {\"x\": 1.5, \"y\": 2}", "", "\(turned).turned.pivot"),
            ("{\"x\": 1.5, \"y\": 2}", "[1.5, 2]", "\(turned).turned.pivot"),
            ("{\"x\": 1.5, \"y\": 2}", "{\"x\": 1.5}", "\(turned).turned.pivot.y"),
            ("{\"x\": 1.5, \"y\": 2}", "{\"y\": 2}", "\(turned).turned.pivot.x"),
            ("{\"x\": 1.5, \"y\": 2}", "{\"x\": null, \"y\": 2}", "\(turned).turned.pivot.x"),
            ("{\"x\": 1.5, \"y\": 2}", "{\"x\": 1.5, \"y\": -1e39}", "\(turned).turned.pivot.y"),
            ("{\"x\": 1.5, \"y\": 2}", "{\"x\": 1.5, \"y\": 2, \"z\": 0}", "\(turned).turned.pivot.z"),
            ("\"column\": 1", "\"column\": 1.5", "\(cell).cell.column"),
            ("\"column\": 1", "\"column\": \"1\"", "\(cell).cell.column"),
            ("\"column\": 1, ", "", "\(cell).cell.column"),
            (", \"count\": 2", "", "\(cell).cell.count"),
            ("\"count\": 2", "\"count\": 2e0", "\(cell).cell.count"),
            ("\"count\": 2", "\"count\": 9223372036854775808", "\(cell).cell.count"),
            ("\"count\": 2", "\"count\": 2, \"row\": 0", "\(cell).cell.row"),
            (Self.cellText, "{\"cell\": [1, 2]}", "\(cell).cell"),
            (", \"pose\": \(Self.cellText)", "", cell),
            (", \"pose\": \(Self.turnedText)", "", turned),
        ]
        for (from, to, path) in cases {
            #expect(Self.poseBase.contains(from), "\(from)")
            let error = Self.failure(Self.poseBase.replacingOccurrences(of: from, with: to))
            #expect(Self.path(of: error) == path, "\(to): \(String(describing: error))")
        }
        #expect(Self.failure(Self.poseBase.replacingOccurrences(of: Self.turnedText, with: "{}"))
            == .invalidSceneFile(path: turned, reason: "expected exactly one of \"rest\", \"turned\" and \"cell\""))
        #expect(Self.failure(Self.poseBase.replacingOccurrences(of: "\"mirrorAxis\": 2.5", with: "\"mirrorAxis\": \"2.5\""))
            == .invalidSceneFile(path: "\(sprite).mirrorAxis", reason: "expected a number"))
    }

    @Test func `E-SER-1 encoding a non-finite pose, canvas or mirror axis throws`() {
        for bad in [Float.nan, .infinity, -.infinity] {
            func path(_ change: (inout Sprite) -> Void) -> String? {
                var scene = Self.poseBaseScene
                scene.views[0].frame.sprites.insert(Sprite(rect: PixelRect(x: 0, y: 0, width: 1, height: 1), layers: []), at: 0)
                change(&scene.views[0].frame.sprites[1])
                return Self.path(of: Self.encodeFailure(scene))
            }
            let sprite = "views[0].frame.sprites[1]"
            let layer = SpriteLayer(fill: .color(.red))
            #expect(path { _ in } == nil)
            #expect(path { $0.canvas = CanvasSize(width: bad, height: 6) } == "\(sprite).canvas.width")
            #expect(path { $0.canvas = CanvasSize(width: 8, height: bad) } == "\(sprite).canvas.height")
            #expect(path { $0.mirrorAxis = bad } == "\(sprite).mirrorAxis")
            #expect(path { $0.stack[0] = .layer(SpriteLayer(fill: .color(.red), pose: .turned(degrees: bad, pivot: CanvasPoint(x: 0, y: 0)))) } == "\(sprite).stack[0].layer.pose.turned.degrees")
            #expect(path { $0.stack[0] = .layer(SpriteLayer(fill: .color(.red), pose: .turned(degrees: 0, pivot: CanvasPoint(x: bad, y: 0)))) } == "\(sprite).stack[0].layer.pose.turned.pivot.x")
            #expect(path { $0.stack[0] = .layer(SpriteLayer(fill: .color(.red), pose: .turned(degrees: 0, pivot: CanvasPoint(x: 0, y: bad)))) } == "\(sprite).stack[0].layer.pose.turned.pivot.y")
            #expect(path { $0.inserts += [Sprite.Insert(slot: "s", layer: layer), Sprite.Insert(slot: "s", layer: SpriteLayer(fill: .color(.red), pose: .turned(degrees: bad, pivot: CanvasPoint(x: 0, y: 0))))] } == "\(sprite).inserts[2].layer.pose.turned.degrees")
        }
        var scene = Self.poseBaseScene
        scene.views[0].frame.sprites[0].mirrorAxis = .nan
        #expect(Self.encodeFailure(scene) == .invalidSceneFile(path: "views[0].frame.sprites[0].mirrorAxis", reason: "not a finite number"))
        // Finite values are written as they are, sensible or not: the refusal is the renderer's.
        scene.views[0].frame.sprites[0].mirrorAxis = -1e30
        scene.views[0].frame.sprites[0].canvas = CanvasSize(width: 0, height: -2)
        scene.views[0].frame.sprites[0].inserts[0].layer.pose = .cell(column: -1, count: 0)
        #expect(Self.encodeFailure(scene) == nil)
        #expect((try? Self.decode((try? Self.encode(scene)) ?? [])) == scene)
    }

    /// A small valid version-3 file with one sprite, written compactly so the shape tests can edit it by text.
    static let spriteBase = #"{"format": "hearth-scene", "layers": [], "version": 3, "views": [{"frame": {"clearColor": [1, 2, 3, 4], "quads": [], "sprites": [{"alpha": 0.5, "inserts": [{"layer": {"fill": {"texture": "t"}, "intensity": 0.25, "kind": "glow"}, "slot": "s"}], "mode": {"desaturated": {"amount": 1, "dim": 0}}, "rect": {"height": 4, "width": 3, "x": 1, "y": 2}, "stack": [{"layer": {"fill": {"color": [5, 6, 7, 8]}, "intensity": 1, "kind": "surface"}}, {"slot": "s"}], "tint": [9, 10, 11, 12]}]}, "name": "v", "target": {"format": "rgba8Unorm", "height": 2, "width": 2}}]}"#

    static let spriteBaseScene = SceneFile(views: [
        SceneView(
            name: "v", target: RenderTarget(width: 2, height: 2),
            frame: FrameDescription(clearColor: RGBA8(1, 2, 3, 4), sprites: [
                Sprite(
                    rect: PixelRect(x: 1, y: 2, width: 3, height: 4),
                    stack: [.layer(SpriteLayer(fill: .color(RGBA8(5, 6, 7, 8)))), .slot("s")],
                    inserts: [Sprite.Insert(slot: "s", layer: SpriteLayer(fill: .texture("t"), kind: .glow, intensity: 0.25))],
                    tint: RGBA8(9, 10, 11, 12), alpha: 0.5, mode: .desaturated(amount: 1, dim: 0))
            ]))
    ])

    @Test func `E-SER-2 sprites are version 3's and versions 1 and 2 read as they did`() throws {
        #expect(try Self.decode(Self.spriteBase) == Self.spriteBaseScene)
        #expect(try Self.decode(try Self.encode(Self.spriteBaseScene)) == Self.spriteBaseScene)
        // Versions 1 and 2 are frozen: a frame of theirs has no sprites.
        for version in [1, 2] {
            let earlier = Self.spriteBase.replacingOccurrences(of: "\"version\": 3", with: "\"version\": \(version)")
            #expect(Self.failure(earlier) == .invalidSceneFile(path: "views[0].frame.sprites", reason: "unknown key"))
            let empty = Self.base.replacingOccurrences(of: "\"version\": 1", with: "\"version\": \(version)")
                .replacingOccurrences(of: "\"quads\": [", with: "\"sprites\": [], \"quads\": [")
            #expect(Self.failure(empty) == .invalidSceneFile(path: "views[0].frame.sprites", reason: "unknown key"))
            #expect(Self.failure(Self.base.replacingOccurrences(of: "\"version\": 1", with: "\"version\": \(version)")) == nil)
        }
        // Version 3 always says what its sprites are, if only that there are none.
        let third = Self.base.replacingOccurrences(of: "\"version\": 1", with: "\"version\": 3")
        #expect(Self.failure(third) == .invalidSceneFile(path: "views[0].frame.sprites", reason: "missing"))
        let withList = third.replacingOccurrences(of: "\"quads\": [", with: "\"sprites\": [], \"quads\": [")
        #expect(try Self.decode(withList) == Self.baseScene)
        for (list, path) in [("5", "views[0].frame.sprites"), ("{}", "views[0].frame.sprites"), ("[[]]", "views[0].frame.sprites[0]")] {
            #expect(Self.path(of: Self.failure(third.replacingOccurrences(of: "\"quads\": [", with: "\"sprites\": \(list), \"quads\": ["))) == path)
        }
        // A sprite's lists may be empty, and an object where a list belongs is refused.
        let bare = Self.spriteBase.replacingOccurrences(of: "[{\"layer\": {\"fill\": {\"color\": [5, 6, 7, 8]}, \"intensity\": 1, \"kind\": \"surface\"}}, {\"slot\": \"s\"}]", with: "[]")
        #expect(try Self.decode(bare).views[0].frame.sprites[0].stack.isEmpty)
        #expect(Self.path(of: Self.failure(bare.replacingOccurrences(of: "\"stack\": []", with: "\"stack\": {}"))) == "views[0].frame.sprites[0].stack")        // The fills of a layer are the fills of a quad.
        for (fill, expected) in [
            ("{\"texture\": \"t\"}", Quad.Fill.texture("t")), ("{\"color\": [1, 2, 3, 4]}", .color(RGBA8(1, 2, 3, 4))),
            ("{\"region\": {\"name\": \"r\", \"sampling\": \"nearest\", \"texture\": \"t\"}}", .region("t", "r", .nearest)),
        ] {
            let scene = try Self.decode(Self.spriteBase.replacingOccurrences(of: "{\"color\": [5, 6, 7, 8]}", with: fill))
            #expect(scene.views[0].frame.sprites[0].stack.first == .layer(SpriteLayer(fill: expected)))
        }
        // Each mode and kind has one spelling.
        for (mode, expected) in [
            ("{\"plain\": {}}", Sprite.FillMode.plain), ("{\"silhouette\": [1, 2, 3, 4]}", .silhouette(RGBA8(1, 2, 3, 4))),
            ("{\"desaturated\": {\"amount\": 0.5, \"dim\": 2}}", .desaturated(amount: 0.5, dim: 2)),
        ] {
            let scene = try Self.decode(Self.spriteBase.replacingOccurrences(of: "{\"desaturated\": {\"amount\": 1, \"dim\": 0}}", with: mode))
            #expect(scene.views[0].frame.sprites[0].mode == expected)
        }
        // Slots are written as they are; what does not resolve is the renderer's refusal on replay.
        let stray = try Self.decode(Self.spriteBase.replacingOccurrences(of: "{\"slot\": \"s\"}]", with: "{\"slot\": \"other\"}, {\"slot\": \"other\"}]"))
        #expect(stray.views[0].frame.sprites[0].stack.suffix(2) == [.slot("other"), .slot("other")])
        #expect(try Self.decode(try Self.encode(stray)) == stray)
    }

    @Test func `E-SER-1 malformed sprites throw invalidSceneFile with their path`() {
        #expect(Self.failure(Self.spriteBase) == nil)
        let sprite = "views[0].frame.sprites[0]"
        let cases: [(String, String, String)] = [
            ("\"sprites\": [{", "\"sprites\": [3, {", sprite),
            ("\"alpha\": 0.5, ", "", "\(sprite).alpha"),
            ("\"alpha\": 0.5", "\"alpha\": \"0.5\"", "\(sprite).alpha"),
            ("\"alpha\": 0.5", "\"alpha\": 1e39", "\(sprite).alpha"),
            ("\"alpha\": 0.5", "\"alpha\": null", "\(sprite).alpha"),
            ("\"alpha\": 0.5", "\"alpha\": 0.5, \"z\": 1", "\(sprite).z"),
            ("\"tint\": [9, 10, 11, 12]", "\"tint\": [9, 10, 11]", "\(sprite).tint"),
            ("\"tint\": [9, 10, 11, 12]", "\"tint\": [9, 10, 11, 256]", "\(sprite).tint[3]"),
            (", \"tint\": [9, 10, 11, 12]", "", "\(sprite).tint"),
            ("\"rect\": {\"height\": 4, ", "\"rect\": {", "\(sprite).rect.height"),
            ("\"x\": 1, \"y\": 2", "\"x\": -1e39, \"y\": 2", "\(sprite).rect.x"),
            ("\"x\": 1, \"y\": 2", "\"x\": 1, \"y\": 2, \"z\": 0", "\(sprite).rect.z"),
            ("\"mode\": {\"desaturated\": {\"amount\": 1, \"dim\": 0}}, ", "", "\(sprite).mode"),
            ("{\"desaturated\": {\"amount\": 1, \"dim\": 0}}", "\"plain\"", "\(sprite).mode"),
            ("{\"desaturated\": {\"amount\": 1, \"dim\": 0}}", "{}", "\(sprite).mode"),
            ("{\"desaturated\": {\"amount\": 1, \"dim\": 0}}", "{\"tinted\": {}}", "\(sprite).mode"),
            ("{\"desaturated\": {\"amount\": 1, \"dim\": 0}}", "{\"plain\": {}, \"silhouette\": [1, 2, 3, 4]}", "\(sprite).mode"),
            ("{\"desaturated\": {\"amount\": 1, \"dim\": 0}}", "{\"plain\": {\"x\": 1}}", "\(sprite).mode.plain.x"),
            ("{\"desaturated\": {\"amount\": 1, \"dim\": 0}}", "{\"plain\": []}", "\(sprite).mode.plain"),
            ("{\"desaturated\": {\"amount\": 1, \"dim\": 0}}", "{\"silhouette\": [1, 2, 3]}", "\(sprite).mode.silhouette"),
            ("{\"desaturated\": {\"amount\": 1, \"dim\": 0}}", "{\"silhouette\": [1, 2, 3, -4]}", "\(sprite).mode.silhouette[3]"),
            ("{\"amount\": 1, \"dim\": 0}", "{\"amount\": 1}", "\(sprite).mode.desaturated.dim"),
            ("{\"amount\": 1, \"dim\": 0}", "{\"dim\": 0}", "\(sprite).mode.desaturated.amount"),
            ("{\"amount\": 1, \"dim\": 0}", "{\"amount\": true, \"dim\": 0}", "\(sprite).mode.desaturated.amount"),
            ("{\"amount\": 1, \"dim\": 0}", "{\"amount\": 1, \"dim\": 1e39}", "\(sprite).mode.desaturated.dim"),
            ("{\"amount\": 1, \"dim\": 0}", "{\"amount\": 1, \"dim\": 0, \"hue\": 0}", "\(sprite).mode.desaturated.hue"),
            ("\"stack\": [{", "\"stack\": [7, {", "\(sprite).stack[0]"),
            ("{\"slot\": \"s\"}]", "{\"slot\": 5}]", "\(sprite).stack[1].slot"),
            ("{\"slot\": \"s\"}]", "{}]", "\(sprite).stack[1]"),
            ("{\"slot\": \"s\"}]", "{\"gap\": \"s\"}]", "\(sprite).stack[1]"),
            ("{\"slot\": \"s\"}]", "{\"slot\": \"s\", \"layer\": {}}]", "\(sprite).stack[1]"),
            ("{\"slot\": \"s\"}]", "{\"slot\": \"s\", \"z\": 1}]", "\(sprite).stack[1]"),
            ("\"stack\": [{\"layer\": {", "\"stack\": [{\"z\": 1, \"layer\": {", "\(sprite).stack[0]"),
            ("{\"desaturated\": {\"amount\": 1, \"dim\": 0}}", "{\"desaturated\": {\"amount\": 1, \"dim\": 0}, \"z\": 1}", "\(sprite).mode"),
            ("{\"desaturated\": {\"amount\": 1, \"dim\": 0}}", "{\"silhouette\": [1, 2, 3, 4], \"z\": 1}", "\(sprite).mode"),
            ("{\"desaturated\": {\"amount\": 1, \"dim\": 0}}", "{\"plain\": {}, \"z\": 1}", "\(sprite).mode"),
            ("\"intensity\": 1, ", "", "\(sprite).stack[0].layer.intensity"),
            ("\"intensity\": 1", "\"intensity\": \"1\"", "\(sprite).stack[0].layer.intensity"),
            ("\"kind\": \"surface\"", "\"kind\": \"shadow\"", "\(sprite).stack[0].layer.kind"),
            ("\"kind\": \"surface\"", "\"kind\": 1", "\(sprite).stack[0].layer.kind"),
            (", \"kind\": \"surface\"", "", "\(sprite).stack[0].layer.kind"),
            ("\"kind\": \"surface\"", "\"kind\": \"surface\", \"z\": 0", "\(sprite).stack[0].layer.z"),
            ("{\"color\": [5, 6, 7, 8]}", "{}", "\(sprite).stack[0].layer.fill"),
            ("{\"color\": [5, 6, 7, 8]}", "{\"color\": [5, 6, 7, 300]}", "\(sprite).stack[0].layer.fill.color[3]"),
            ("{\"color\": [5, 6, 7, 8]}", "{\"region\": {\"name\": \"r\", \"texture\": \"t\"}}", "\(sprite).stack[0].layer.fill.region.sampling"),
            ("\"fill\": {\"color\": [5, 6, 7, 8]}, ", "", "\(sprite).stack[0].layer.fill"),
            ("\"inserts\": [{", "\"inserts\": [[], {", "\(sprite).inserts[0]"),
            ("\"slot\": \"s\"}], \"mode\"", "\"slot\": 1}], \"mode\"", "\(sprite).inserts[0].slot"),
            (", \"slot\": \"s\"}], \"mode\"", "}], \"mode\"", "\(sprite).inserts[0].slot"),
            ("\"slot\": \"s\"}], \"mode\"", "\"slot\": \"s\", \"z\": 1}], \"mode\"", "\(sprite).inserts[0].z"),
            ("\"kind\": \"glow\"", "\"kind\": \"Glow\"", "\(sprite).inserts[0].layer.kind"),
            ("\"intensity\": 0.25", "\"intensity\": [0.25]", "\(sprite).inserts[0].layer.intensity"),
            ("{\"texture\": \"t\"}", "{\"texture\": 4}", "\(sprite).inserts[0].layer.fill.texture"),
            ("\"inserts\": [{\"layer\": {\"fill\": {\"texture\": \"t\"}, \"intensity\": 0.25, \"kind\": \"glow\"}, \"slot\": \"s\"}], ", "", "\(sprite).inserts"),
        ]
        for (from, to, path) in cases {
            #expect(Self.spriteBase.contains(from), "\(from)")
            let text = Self.spriteBase.replacingOccurrences(of: from, with: to)
            let error = Self.failure(text)
            #expect(Self.path(of: error) == path, "\(to): \(String(describing: error))")
        }
        #expect(Self.failure(Self.spriteBase.replacingOccurrences(of: "{\"desaturated\": {\"amount\": 1, \"dim\": 0}}", with: "{}"))
            == .invalidSceneFile(path: "\(sprite).mode", reason: "expected exactly one of \"plain\", \"silhouette\" and \"desaturated\""))
        #expect(Self.failure(Self.spriteBase.replacingOccurrences(of: "{\"slot\": \"s\"}]", with: "{}]"))
            == .invalidSceneFile(path: "\(sprite).stack[1]", reason: "expected exactly one of \"layer\" and \"slot\""))
        #expect(Self.failure(Self.spriteBase.replacingOccurrences(of: "\"kind\": \"surface\"", with: "\"kind\": \"shadow\""))
            == .invalidSceneFile(path: "\(sprite).stack[0].layer.kind", reason: "unknown kind \"shadow\""))
    }

    @Test func `E-SER-1 encoding a non-finite sprite value throws`() {
        let layer = SpriteLayer(fill: .color(.red))
        for bad in [Float.nan, .infinity, -.infinity] {
            func path(_ change: (inout Sprite) -> Void) -> String? {
                var sprite = Sprite(
                    rect: PixelRect(x: 1, y: 2, width: 3, height: 4), stack: [.slot("s"), .layer(layer)],
                    inserts: [Sprite.Insert(slot: "s", layer: layer), Sprite.Insert(slot: "s", layer: layer)],
                    mode: .desaturated(amount: 1, dim: 0))
                change(&sprite)
                var scene = Self.baseScene
                scene.views[0].frame.sprites = [Sprite(rect: PixelRect(x: 0, y: 0, width: 1, height: 1), layers: [layer]), sprite]
                return Self.path(of: Self.encodeFailure(scene))
            }
            let sprite = "views[0].frame.sprites[1]"
            #expect(path { _ in } == nil)
            #expect(path { $0.rect.x = bad } == "\(sprite).rect.x")
            #expect(path { $0.rect.y = bad } == "\(sprite).rect.y")
            #expect(path { $0.rect.width = bad } == "\(sprite).rect.width")
            #expect(path { $0.rect.height = bad } == "\(sprite).rect.height")
            #expect(path { $0.alpha = bad } == "\(sprite).alpha")
            #expect(path { $0.mode = .desaturated(amount: bad, dim: 0) } == "\(sprite).mode.desaturated.amount")
            #expect(path { $0.mode = .desaturated(amount: 0, dim: bad) } == "\(sprite).mode.desaturated.dim")
            #expect(path { $0.stack[1] = .layer(SpriteLayer(fill: .color(.red), intensity: bad)) } == "\(sprite).stack[1].layer.intensity")
            #expect(path { $0.inserts[1].layer.intensity = bad } == "\(sprite).inserts[1].layer.intensity")
        }
        var scene = Self.baseScene
        scene.views[0].frame.sprites = [Sprite(rect: PixelRect(x: 0, y: 0, width: 1, height: 1), layers: [layer], alpha: .nan)]
        #expect(Self.encodeFailure(scene) == .invalidSceneFile(path: "views[0].frame.sprites[0].alpha", reason: "not a finite number"))
        // Finite values are written as they are, in range or not: the clamp is the renderer's.
        scene.views[0].frame.sprites[0].alpha = -3
        scene.views[0].frame.sprites[0].mode = .desaturated(amount: 7, dim: -0.0)
        #expect(Self.encodeFailure(scene) == nil)
        #expect((try? Self.decode((try? Self.encode(scene)) ?? [])) == scene)
    }

    @Test func `E-SER-2 a fixture exists for every supported version`() throws {
        #expect(SceneFile.version == 11 && SceneFile.supportedVersions == 1...11)
        #expect(SceneFile.supportedVersions.upperBound == SceneFile.version)
        for version in SceneFile.supportedVersions {
            let bytes = try Self.fixture(version: version)
            _ = try Self.decode(bytes)
            #expect(String(decoding: bytes, as: UTF8.self).contains("\"version\": \(version),"))
        }
        let written = String(decoding: try Self.encode(Self.fixtureScene), as: UTF8.self)
        #expect(written.contains("\"version\": \(SceneFile.version),"))
        #expect(written.contains("\"format\": \"\(SceneFile.format)\","))
    }

    @Test func `E-SER-2 an unknown version throws unsupportedSceneVersion`() {
        for version in [0, -1, 12, 999, Int.max, Int.min] {
            let text = Self.base.replacingOccurrences(of: "\"version\": 1", with: "\"version\": \(version)")
            #expect(Self.failure(text) == .unsupportedSceneVersion(version))
            // Whatever the body: a file this build would read as version 11 is refused by its number.
            let current = Self.current().replacingOccurrences(of: "\"version\": 11", with: "\"version\": \(version)")
            #expect(Self.failure(current) == .unsupportedSceneVersion(version))
        }
        #expect(Self.failure(Self.current()) == nil)
    }

    @Test func `E-SER-2 a version that is not an integer throws invalidSceneFile`() {
        for spelled in ["\"1\"", "1.0", "1e0", "true", "null", "[1]", "9223372036854775808", "-9223372036854775809"] {
            let text = Self.base.replacingOccurrences(of: "\"version\": 1", with: "\"version\": \(spelled)")
            #expect(Self.path(of: Self.failure(text)) == "version", "\(spelled)")
        }
        #expect(Self.failure(Self.base.replacingOccurrences(of: "\"version\": 1, ", with: ""))
            == .invalidSceneFile(path: "version", reason: "missing"))
    }

    @Test func `E-SER-2 the version is read before the body`() {
        let newer = Self.base.replacingOccurrences(of: "\"version\": 1", with: "\"version\": 12")
            .replacingOccurrences(of: "\"layers\": [{\"name\": \"a\"}]", with: "\"layers\": 7, \"tiles\": {}")
        #expect(Self.failure(newer) == .unsupportedSceneVersion(12))
        #expect(Self.path(of: Self.failure(newer.replacingOccurrences(of: "\"hearth-scene\"", with: "\"other\""))) == "format")
        #expect(Self.failure(newer.replacingOccurrences(of: "\"format\": \"hearth-scene\", ", with: ""))
            == .invalidSceneFile(path: "format", reason: "missing"))
        #expect(Self.failure("{\"version\": 12, \"format\": \"hearth-scene\"}") == .unsupportedSceneVersion(12))
        // The current version is read on, and its body is what is refused.
        #expect(Self.failure("{\"version\": 11, \"format\": \"hearth-scene\"}") == .invalidSceneFile(path: "layers", reason: "missing"))
    }

    @Test func `E-SER-2 error descriptions name the version and the path`() {
        #expect(EngineError.invalidSceneFile(path: "views[0].name", reason: "empty").description == "invalid scene file at views[0].name: empty")
        #expect(EngineError.unsupportedSceneVersion(7).description == "unsupported scene file version 7")
    }

    // MARK: E-SER-4, what an earlier version's colours render as (D18 amendment)

    /// Where a composite is computed: the engine's one space today, or the encoded bytes it blended before HE-3.
    enum Compositing {
        case linearLight
        case encodedBytes
    }

    static let halfRed = RGBA8(128, 0, 0, 128)
    static let thinGreen = RGBA8(0, 64, 0, 128)

    /// E-SER-4's pass column: within 1/255 on every channel of every pixel.
    static let blendTolerance = NearExactTolerance(typicalDelta: 1, typicalPerMille: 1000, maximumDelta: 1)

    /// The scene `scene-v1-blend.json` holds: the colour bytes exactly as the file spells them.
    static let blendFixtureScene = SceneFile(views: [
        SceneView(
            name: "over-opaque", target: RenderTarget(width: 4, height: 4),
            frame: FrameDescription(clearColor: .black, quads: [
                Quad(x: 0, y: 0, width: 4, height: 4, color: .blue),
                Quad(x: 1, y: 1, width: 2, height: 2, color: halfRed, blend: .premultipliedOver),
            ])),
        SceneView(
            name: "over-clear", target: RenderTarget(width: 2, height: 1, format: .bgra8Unorm),
            frame: FrameDescription(clearColor: thinGreen, quads: [
                Quad(x: 0, y: 0, width: 1, height: 1, color: halfRed, blend: .premultipliedOver)
            ])),
    ])

    static func blendFixture() throws -> [UInt8] {
        let url = try #require(Bundle.module.url(forResource: "scene-v1-blend", withExtension: "json", subdirectory: "Fixtures"))
        return [UInt8](try Data(contentsOf: url))
    }

    /// Premultiplied over, written out here and not taken from the engine's `ColorPipeline`.
    static func over(_ source: RGBA8, _ destination: RGBA8, in space: Compositing) -> RGBA8 {
        let keep = 1 - Float(source.a) / 255
        func channel(_ s: UInt8, _ d: UInt8) -> UInt8 {
            switch space {
            case .linearLight: SRGB.byte(fromLinear: SRGB.linear(fromByte: s) + SRGB.linear(fromByte: d) * keep)
            case .encodedBytes: UInt8(min(255, (Float(s) + Float(d) * keep).rounded()))
            }
        }
        let alpha = UInt8(min(255, (Float(source.a) + Float(destination.a) * keep).rounded()))
        return RGBA8(channel(source.r, destination.r), channel(source.g, destination.g), channel(source.b, destination.b), alpha)
    }

    /// What a view of solid colours on whole pixels renders, computed quad by quad.
    static func expected(_ view: SceneView, in space: Compositing) throws -> PixelImage {
        var image = try PixelImage(width: view.target.width, height: view.target.height, filledWith: view.frame.clearColor)
        for quad in view.frame.quads {
            guard case .color(let color) = quad.fill else {
                Issue.record("the expectation covers colour fills only")
                continue
            }
            let rect = quad.rect
            #expect(rect.x == rect.x.rounded() && rect.y == rect.y.rounded() && rect.width == rect.width.rounded() && rect.height == rect.height.rounded())
            for y in Int(rect.y)..<Int(rect.y + rect.height) {
                for x in Int(rect.x)..<Int(rect.x + rect.width) {
                    let below = try #require(image[x, y])
                    image.set(x: x, y: y, to: quad.blend == .opaque ? color : over(color, below, in: space))
                }
            }
        }
        return image
    }

    static func options(encode: Bool) -> RenderOptions {
        var options = RenderOptions()
        options.controls.outputEncode = encode
        return options
    }

    @Test func `E-SER-4 the version 1 blend fixture decodes its colour bytes as written`() throws {
        let bytes = try Self.blendFixture()
        let text = String(decoding: bytes, as: UTF8.self)
        #expect(text.contains("\"version\": 1,"))
        let scene = try Self.decode(bytes)
        #expect(scene == Self.blendFixtureScene)
        var colors = [RGBA8]()
        for view in scene.views {
            colors.append(view.frame.clearColor)
            for quad in view.frame.quads {
                guard case .color(let color) = quad.fill else { continue }
                colors.append(color)
            }
        }
        // No conversion on read: the bytes of the file, in the file's order.
        #expect(colors == [.black, .blue, RGBA8(128, 0, 0, 128), RGBA8(0, 64, 0, 128), RGBA8(128, 0, 0, 128)])
        // Written back it is the current version with every colour spelled as it was.
        #expect(String(decoding: try Self.encode(scene), as: UTF8.self) == Self.asCurrent(text, from: 1))
    }

    @Test func `E-SER-4 the expected composite is computed in linear light`() throws {
        // The ticket's case: blue under half red keeps encode(1 - 128/255) = 187 today, and kept 127 before HE-3.
        #expect(Self.over(Self.halfRed, .blue, in: .linearLight) == RGBA8(128, 0, 187, 255))
        #expect(Self.over(Self.halfRed, .blue, in: .encodedBytes) == RGBA8(128, 0, 127, 255))
        #expect(Self.over(Self.halfRed, Self.thinGreen, in: .linearLight) == RGBA8(128, 44, 0, 192))
        #expect(Self.over(Self.halfRed, Self.thinGreen, in: .encodedBytes) == RGBA8(128, 32, 0, 192))
        for space in [Compositing.linearLight, .encodedBytes] {
            for destination in [RGBA8.clear, .blue, .white, Self.thinGreen, RGBA8(1, 2, 3, 4)] {
                // Source alpha 0 leaves the destination, 255 replaces it.
                #expect(Self.over(.clear, destination, in: space) == destination)
                #expect(Self.over(RGBA8(10, 20, 30), destination, in: space) == RGBA8(10, 20, 30))
            }
            #expect(Self.over(Self.halfRed, .clear, in: space) == Self.halfRed)
            // Sums past 1 clamp.
            #expect(Self.over(RGBA8(255, 255, 255, 1), .white, in: space) == .white)
        }

        let opaque = try #require(Self.blendFixtureScene.view(named: "over-opaque"))
        let clear = try #require(Self.blendFixtureScene.view(named: "over-clear"))
        for (space, mixed) in [(Compositing.linearLight, RGBA8(128, 0, 187, 255)), (.encodedBytes, RGBA8(128, 0, 127, 255))] {
            let image = try Self.expected(opaque, in: space)
            // The blended quad covers pixels 1 and 2 of each axis, and no other.
            for y in 0..<4 {
                for x in 0..<4 {
                    let inside = (1...2).contains(x) && (1...2).contains(y)
                    #expect(image[x, y] == (inside ? mixed : .blue), "\(x) \(y)")
                }
            }
        }
        let linear = try Self.expected(clear, in: .linearLight)
        #expect(linear[0, 0] == RGBA8(128, 44, 0, 192) && linear[1, 0] == Self.thinGreen)
        #expect(try Self.expected(clear, in: .encodedBytes)[0, 0] == RGBA8(128, 32, 0, 192))
    }

    @Test(.requiresGPU) func `E-SER-4 the version 1 blend fixture renders its linear-light composite`() async throws {
        let scene = try Self.decode(try Self.blendFixture())
        #expect(scene.views.count == 2)
        for layout in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: layout.restrictions)
            for view in scene.views {
                let image = try renderer.render(view.frame, target: view.target)
                // The layout this iteration is named for is the one the frame ran on (E-PASS-2).
                #expect(renderer.counters.renderPasses == layout.passes, "\(view.name)")
                let result = try NearExact.compare(image, try Self.expected(view, in: .linearLight), tolerance: Self.blendTolerance)
                #expect(result.passed, "\(view.name) in \(layout.passes): \(result)")
            }
            let opaque = try #require(scene.view(named: "over-opaque"))
            let image = try renderer.render(opaque.frame, target: opaque.target)
            // An opaque colour reads back the bytes of the file.
            #expect(image[0, 0] == .blue && image[3, 3] == .blue && image[3, 1] == .blue && image[1, 3] == .blue)
            let mixed = try #require(image[1, 2])
            #expect(abs(Int(mixed.r) - 128) <= 1 && mixed.g == 0 && abs(Int(mixed.b) - 187) <= 1 && mixed.a == 255)
            let clear = try #require(scene.view(named: "over-clear"))
            #expect(try renderer.render(clear.frame, target: clear.target)[1, 0] == Self.thinGreen)
        }
    }

    @Test(.requiresGPU) func `E-SER-4 the same file as version 2 renders the same pixels`() async throws {
        let text = String(decoding: try Self.blendFixture(), as: UTF8.self)
        let first = try Self.decode(text)
        let second = try Self.decode(text.replacingOccurrences(of: "\"version\": 1,", with: "\"version\": 2,"))
        #expect(second == first && second == Self.blendFixtureScene)
        for layout in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: layout.restrictions)
            for (one, two) in zip(first.views, second.views) {
                let image = try renderer.render(two.frame, target: two.target)
                #expect(renderer.counters.renderPasses == layout.passes, "\(two.name)")
                #expect(try matchesExactly(image, try renderer.render(one.frame, target: one.target)))
                #expect(renderer.counters.renderPasses == layout.passes, "\(one.name)")
                #expect(try NearExact.compare(image, try Self.expected(two, in: .linearLight), tolerance: Self.blendTolerance).passed)
            }
        }
    }

    /// The blend fixture respelled as version 2, and the same with the blended quad of its first view one level
    /// redder: `[128, 0, 0, 128]` as `[129, 0, 0, 128]`, a file one byte off.
    static func blendFixtureAsVersion2() throws -> (same: SceneFile, oneByteOff: SceneFile) {
        let text = String(decoding: try blendFixture(), as: UTF8.self).replacingOccurrences(of: "\"version\": 1,", with: "\"version\": 2,")
        let spelled = "\"color\": [128, 0, 0, 128]"
        let first = try #require(text.range(of: spelled))
        return (try decode(text), try decode(text.replacingCharacters(in: first, with: "\"color\": [129, 0, 0, 128]")))
    }

    @Test func `E-SER-4 the expected composite of a file one byte off is inside the tolerance and not identical`() throws {
        let files = try Self.blendFixtureAsVersion2()
        #expect(files.same == Self.blendFixtureScene && files.oneByteOff != Self.blendFixtureScene)
        // One byte of one view: the second view spells the same colour and keeps it.
        #expect(files.oneByteOff.views[0].frame.quads[1].fill == .color(RGBA8(129, 0, 0, 128)))
        #expect(files.oneByteOff.views[1] == files.same.views[1])
        let same = try Self.expected(files.same.views[0], in: .linearLight)
        let off = try Self.expected(files.oneByteOff.views[0], in: .linearLight)
        for y in 0..<4 {
            for x in 0..<4 {
                let inside = (1...2).contains(x) && (1...2).contains(y)
                #expect(off[x, y] == (inside ? RGBA8(129, 0, 187, 255) : .blue), "\(x) \(y)")
                #expect((off[x, y] == same[x, y]) == !inside, "\(x) \(y)")
            }
        }
        // What the version-2 replay test has to tell apart: the tolerance of the other controls lets it through.
        let near = try NearExact.compare(off, same, tolerance: Self.blendTolerance)
        #expect(near.passed && near.maximumDelta == 1)
        #expect(try !matchesExactly(off, same))
        #expect(try matchesExactly(same, same))
    }

    @Test(.requiresGPU) func `E-SER-4 control a version 2 replay one colour byte off fails the byte-identical comparison`() async throws {
        let files = try Self.blendFixtureAsVersion2()
        let first = try #require(try Self.decode(try Self.blendFixture()).views.first)
        let same = try #require(files.same.views.first)
        let off = try #require(files.oneByteOff.views.first)
        for layout in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: layout.restrictions)
            let reference = try renderer.render(first.frame, target: first.target)
            #expect(renderer.counters.renderPasses == layout.passes)
            let broken = try renderer.render(off.frame, target: off.target)
            #expect(renderer.counters.renderPasses == layout.passes)
            let control = try GoldenCheck.control(
                broken, against: reference, tier: .nearExact(.exact), breaking: "one colour byte of the version 2 file changed by one")
            #expect(control.passed, "\(layout.passes): \(control.summary)")
            // One level on one channel: inside the tolerance the other two controls compare with, so only the
            // byte-identical comparison of the replay test sees it.
            let near = try NearExact.compare(broken, reference, tolerance: Self.blendTolerance)
            #expect(near.passed && near.maximumDelta == 1, "\(layout.passes): \(near)")
            // The control differs from the happy case in that byte alone.
            #expect(try matchesExactly(try renderer.render(same.frame, target: same.target), reference))
        }
    }

    @Test(.requiresGPU) func `E-SER-4 control with the framebuffer fetch off the single-pass iteration is seen to take two passes`() async throws {
        // What a device whose framebuffer-fetch probe fails gives under `.none`: the fallback, with nothing else changed.
        let renderer = try await HarnessGPU.makeRenderer(restrictions: GPURestrictions(disabled: .readsRenderTargetInPass))
        let single = try #require(bothPassLayouts.first)
        let scene = try Self.decode(try Self.blendFixture())
        for view in scene.views {
            let image = try renderer.render(view.frame, target: view.target)
            // The pixels pass, which is why the happy test cannot rest on them.
            #expect(try NearExact.compare(image, try Self.expected(view, in: .linearLight), tolerance: Self.blendTolerance).passed, "\(view.name)")
            #expect(renderer.counters.renderPasses != single.passes && renderer.counters.renderPasses == 2, "\(view.name)")
        }
    }

    @Test func `E-SER-4 both pass layouts are the single pass and the fallback`() {
        #expect(bothPassLayouts.map(\.passes) == [1, 2])
        #expect(bothPassLayouts.map(\.restrictions) == [.none, .floor])
        #expect(bothPassLayouts.map(\.passes) == [PassLayout.singlePass, .twoPass].map(\.passes.count))
        // The second entry is the forced fallback on any device; the first leaves the choice to the probe.
        #expect(GPURestrictions.floor.disabled.contains(.readsRenderTargetInPass) && GPURestrictions.none.disabled.isEmpty)
        let everything = GPUCapabilities(features: .all, maxTextureSide: 16384)
        #expect(bothPassLayouts.map { everything.restricted(by: $0.restrictions).passLayout } == [.singlePass, .twoPass])
        // A device without the feature takes the fallback under both: the case the pass count catches.
        let without = GPUCapabilities(features: [], maxTextureSide: 16384)
        #expect(bothPassLayouts.map { without.restricted(by: $0.restrictions).passLayout } == [.twoPass, .twoPass])
    }

    @Test(.requiresGPU) func `E-SER-4 negative control the pre-HE-3 composite on encoded bytes fails the comparison`() async throws {
        let scene = try Self.decode(try Self.blendFixture())
        for layout in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: layout.restrictions)
            for view in scene.views {
                let before = try Self.expected(view, in: .encodedBytes)
                let today = try Self.expected(view, in: .linearLight)
                #expect(try !NearExact.compare(before, today, tolerance: Self.blendTolerance).passed)
                let image = try renderer.render(view.frame, target: view.target)
                #expect(renderer.counters.renderPasses == layout.passes, "\(view.name)")
                // The pixels of before HE-3 are not what the file renders (D18 amendment); the same render is the happy case.
                #expect(try !NearExact.compare(image, before, tolerance: Self.blendTolerance).passed, "\(view.name) in \(layout.passes)")
                #expect(try NearExact.compare(image, today, tolerance: Self.blendTolerance).passed, "\(view.name) in \(layout.passes)")
            }
        }
    }

    @Test(.requiresGPU) func `E-SER-4 negative control without the output encode the fixture fails the comparison`() async throws {
        let scene = try Self.decode(try Self.blendFixture())
        for layout in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: layout.restrictions)
            for view in scene.views {
                let today = try Self.expected(view, in: .linearLight)
                let broken = try renderer.render(view.frame, target: view.target, options: Self.options(encode: false))
                #expect(renderer.counters.renderPasses == layout.passes, "\(view.name)")
                #expect(try !NearExact.compare(broken, today, tolerance: Self.blendTolerance).passed, "\(view.name) in \(layout.passes)")
                // The control differs from the happy case in the encode alone.
                let whole = try renderer.render(view.frame, target: view.target, options: Self.options(encode: true))
                #expect(renderer.counters.renderPasses == layout.passes, "\(view.name)")
                #expect(try NearExact.compare(whole, today, tolerance: Self.blendTolerance).passed, "\(view.name) in \(layout.passes)")
            }
        }
    }

    @Test func `E-SER-4 the blend fixture is refused under an unknown version or with a colour byte out of range`() throws {
        let text = String(decoding: try Self.blendFixture(), as: UTF8.self)
        #expect(Self.failure(text) == nil)
        for version in [0, 12] {
            #expect(Self.failure(text.replacingOccurrences(of: "\"version\": 1,", with: "\"version\": \(version),")) == .unsupportedSceneVersion(version))
        }
        // No clamp and no wrap on read, in any version this build reads. From version 3 a frame says what its
        // sprites are; the fixture has none, so versions 3 to 5 spell it the same way. From version 6 a frame
        // also says it has no projection, from version 7 that it has no tiles, and from version 8 that it has
        // no camera; the fixture has no sprite and no tile, so versions 8 to 10 spell it the same way. Version
        // 11 says what its layers, hits, masks and bars are.
        for version in SceneFile.supportedVersions {
            let shaped = version >= 11 ? Self.asCurrent(text, from: 1) : version >= 8 ? Self.asVersion10(text, from: 1)
                : version == 7 ? Self.asVersion7(text, from: 1)
                : version == 6 ? Self.asVersion6(text, from: 1) : Self.asVersion5(text, from: 1)
            let versioned = version >= 3
                ? shaped.replacingOccurrences(of: "\"version\": \(SceneFile.version),", with: "\"version\": \(version),")
                : text.replacingOccurrences(of: "\"version\": 1,", with: "\"version\": \(version),")
            #expect(Self.failure(versioned) == nil)
            #expect(Self.failure(versioned.replacingOccurrences(of: "[128, 0, 0, 128]", with: "[128, 0, 0, 256]"))
                == .invalidSceneFile(path: "views[0].frame.quads[1].fill.color[3]", reason: "256 is outside 0...255"))
            #expect(Self.failure(versioned.replacingOccurrences(of: "[0, 64, 0, 128]", with: "[-1, 64, 0, 128]"))
                == .invalidSceneFile(path: "views[1].frame.clearColor[0]", reason: "-1 is outside 0...255"))
        }
    }

    // MARK: E-SER-3, determinism

    @Test func `E-SER-3 two encodes of one scene are byte-identical`() throws {
        var random = SplitMix64(seed: 0x4845_0221)
        for _ in 0..<1000 {
            let scene = Self.randomScene(&random)
            let rebuilt = SceneFile(
                layers: scene.layers.map { SceneTileLayer(name: String(String.UnicodeScalarView($0.name.unicodeScalars))) },
                views: scene.views.map { SceneView(name: $0.name, target: $0.target, frame: FrameDescription(clearColor: $0.frame.clearColor, quads: Array($0.frame.quads), sprites: Array($0.frame.sprites), bars: Array($0.frame.bars))) })
            let first = try Self.encode(scene)
            #expect(try Self.encode(scene) == first)
            #expect(try Self.encode(rebuilt) == first)
        }
    }

    @Test func `E-SER-3 keys are sorted at every level`() {
        var forward = [String: SceneJSON](), backward = [String: SceneJSON](minimumCapacity: 64)
        let keys = ["b", "a", "B", "\u{E9}", "aa", "A", "_", "1"]
        for key in keys { forward[key] = .int(0) }
        for key in keys.reversed() { backward[key] = .int(0) }
        let expected = "{\"1\": 0, \"A\": 0, \"B\": 0, \"_\": 0, \"a\": 0, \"aa\": 0, \"b\": 0, \"\u{E9}\": 0}\n"
        #expect(String(decoding: SceneJSON.object(forward).written(), as: UTF8.self) == expected)
        #expect(SceneJSON.object(backward).written() == SceneJSON.object(forward).written())
        let nested = SceneJSON.object(["z": .object(["y": .int(1), "x": .array([.object(["q": .null, "p": .null])])])])
        #expect(String(decoding: nested.written(), as: UTF8.self)
            == "{\n  \"z\": {\n    \"x\": [\n      {\"p\": null, \"q\": null}\n    ],\n    \"y\": 1\n  }\n}\n")
        #expect(SceneJSON.keyPrecedes("B", "a") && !SceneJSON.keyPrecedes("a", "B") && !SceneJSON.keyPrecedes("a", "a"))
    }

    @Test func `E-SER-3 numbers have one fixed spelling`() {
        let examples: [(Float, String)] = [
            (64, "64"), (0, "0"), (-0.0, "-0"), (0.5, "0.5"), (0.1, "0.1"), (-2.25, "-2.25"), (1_000_000, "1000000"),
            (.leastNonzeroMagnitude, "1e-45"), (.greatestFiniteMagnitude, "3.4028235e+38"), (16_777_216, "16777216"), (1e20, "1e+20"),
            (0.0001, "0.0001"), (0.00001, "1e-05"),
        ]
        for (value, spelled) in examples {
            #expect(SceneJSON.spelling(of: value) == spelled, "\(value)")
        }
        #expect(SceneJSON.int(-7) == .number("-7") && SceneJSON.int(255) == .number("255"))
        #expect(SceneJSON.float(64) == .number("64"))
    }

    @Test func `E-SER-3 float formatting is shortest round-trip over 1000 seeded floats`() throws {
        var random = SplitMix64(seed: 0x4845_0321)
        let grammar = /-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?/
        for _ in 0..<1000 {
            let value = Self.randomFloat(&random)
            let spelled = SceneJSON.spelling(of: value)
            #expect(spelled.wholeMatch(of: grammar) != nil, "\(spelled)")
            #expect(Float(spelled)?.bitPattern == value.bitPattern, "\(spelled)")
            #expect(!spelled.hasSuffix(".0"))
            #expect(spelled.count <= value.description.count)
            #expect(try SceneJSON.parse(Array("[\(spelled)]".utf8)) == .array([.number(spelled)]))
        }
    }

    @Test func `E-SER-3 non-canonical input re-encodes canonically`() throws {
        let messy = """
            {"views":[{"target":{"width":2,"height":2.0e0,"format":"rgba8Unorm"},"name":"\\u0076",
              "frame":{"quads":[{"rect":{"y":2.00,"x":0.10e1,"width":3,"height":4.0},
            "fill":{"color":[5,6,7,8]},"blend":"opaque"}],"clearColor":[1,2,3,4]}}],
            \t"version":1,"layers":[{"name":"a"}],"format":"hearth-scene"}
            """
        // height 2.0e0 is not an integer: the target is strict, the rectangle is not.
        #expect(Self.path(of: Self.failure(messy)) == "views[0].target.height")
        let fixed = messy.replacingOccurrences(of: "2.0e0", with: "2")
        let scene = try Self.decode(fixed)
        #expect(scene == Self.baseScene)
        #expect(try Self.encode(scene) == (try Self.encode(Self.baseScene)))
        #expect(try Self.encode(scene) == (try Self.encode(try Self.decode(Self.base))))
        for spelled in ["64.0", "6.4e1", "6.4E+1", "640e-1", "64.000"] {
            let text = Self.base.replacingOccurrences(of: "\"x\": 1", with: "\"x\": \(spelled)")
            let bytes = try Self.encode(try Self.decode(text))
            #expect(String(decoding: bytes, as: UTF8.self).contains("\"x\": 64,"))
        }
    }

    @Test func `E-SER-3 layout rules for empty and scalar containers`() {
        #expect(String(decoding: SceneJSON.array([]).written(), as: UTF8.self) == "[]\n")
        #expect(String(decoding: SceneJSON.object([:]).written(), as: UTF8.self) == "{}\n")
        #expect(String(decoding: SceneJSON.array([.int(1)]).written(), as: UTF8.self) == "[1]\n")
        #expect(String(decoding: SceneJSON.object(["k": .bool(false)]).written(), as: UTF8.self) == "{\"k\": false}\n")
        let mixed = SceneJSON.object(["a": .object([:]), "b": .array([]), "c": .array([.int(1), .bool(true), .null, .string("x")])])
        #expect(String(decoding: mixed.written(), as: UTF8.self) == "{\n  \"a\": {},\n  \"b\": [],\n  \"c\": [1, true, null, \"x\"]\n}\n")
        let nested = SceneJSON.array([.array([.array([])]), .int(2)])
        #expect(String(decoding: nested.written(), as: UTF8.self) == "[\n  [\n    []\n  ],\n  2\n]\n")
        let escapes = SceneJSON.string("\"\\\n\r\t\u{08}\u{0C}\u{01}\u{1F}\u{7F}\u{E9}/\u{1F600}")
        #expect(String(decoding: escapes.written(), as: UTF8.self) == "\"\\\"\\\\\\n\\r\\t\\b\\f\\u0001\\u001f\u{7F}\u{E9}/\u{1F600}\"\n")
        #expect(Array(SceneJSON.string("\u{0}").written()) == Array("\"\\u0000\"\n".utf8))
        // The space is the first character written raw; everything below it is escaped.
        #expect(String(decoding: SceneJSON.string(" a b ").written(), as: UTF8.self) == "\" a b \"\n")
    }
}
