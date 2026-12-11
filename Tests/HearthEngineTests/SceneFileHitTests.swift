import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-SER-6: a consumer's hit in a scene file (version 11, D17). The id is a decimal string, the shape one key,
/// the mask embedded once in the file's `masks` and named by index; and a pick query on the decoded frame answers
/// as on the original.
@Suite struct SceneFileHitTests {
    typealias Files = SceneFileTests

    static let target = RenderTarget(width: 8, height: 8)
    static let rectText = "{\"height\": 4, \"width\": 3, \"x\": 1, \"y\": 2}"
    /// Three flags in a row, the first and the last set: one byte, `1010 0000`.
    static let maskText = "{\"bits\": \"oA==\", \"height\": 1, \"width\": 3}"
    static let quadPath = "views[0].frame.quads[0].hit"
    static let spritePath = "views[0].frame.sprites[0].hit"

    static func hit(id: String = "\"7\"", mask: String = "null", shape: String = "{\"canvas\": {}}") -> String {
        "{\"id\": \(id), \"mask\": \(mask), \"shape\": \(shape)}"
    }

    static func quad(hit: String) -> String {
        "{\"blend\": \"opaque\", \"fill\": {\"color\": [5, 6, 7, 8]}, \"hit\": \(hit), \"rect\": \(rectText)}"
    }

    static func sprite(hit: String) -> String {
        """
        {"alpha": 1, "box": null, "canvas": null, "grid": null, "hit": \(hit), "inserts": [], "mirrorAxis": null, \
        "mode": {"plain": {}}, "order": null, "rect": \(rectText), "space": "world", "stack": [], "tint": [255, 255, 255, 255]}
        """
    }

    /// A file of one quad with `hit`, and `masks`.
    static func file(_ hit: String, masks: String = "") -> String {
        Files.current(masks: masks, quads: quad(hit: hit))
    }

    static func mask(width: Int, height: Int, _ opaque: (Int, Int) -> Bool) throws -> HitMask {
        try SceneFileContentTests.mask(width: width, height: height, opaque)
    }

    static func packed(_ mask: HitMask) -> [UInt8] {
        SceneFileContentTests.packed(mask)
    }

    static func base64(_ mask: HitMask) -> String {
        Data(packed(mask)).base64EncodedString()
    }

    static func quad(_ hit: Hit?) -> Quad {
        var quad = Quad(x: 0, y: 0, width: 8, height: 8, color: .red)
        quad.hit = hit
        return quad
    }

    static func sprite(_ hit: Hit?) -> Sprite {
        Sprite(rect: PixelRect(x: 0, y: 0, width: 8, height: 8), layers: [SpriteLayer(fill: .color(.red))], hit: hit)
    }

    static func scene(quads: [Quad] = [], sprites: [Sprite] = []) -> SceneFile {
        SceneFile(view: SceneView(name: "v", target: target, frame: FrameDescription(quads: quads, sprites: sprites)))
    }

    /// Every number of a scene's hits and bars as its bit pattern: `==` cannot see -0 against 0.
    static func bits(_ scene: SceneFile) -> [UInt64] {
        var values = [UInt64]()
        func add(_ value: Float) { values.append(UInt64(value.bitPattern)) }
        func add(_ hit: Hit?) {
            switch hit?.shape {
            case .rectangle(let rect)?, .ellipse(let rect)?, .diamond(let rect)?:
                for value in [rect.x, rect.y, rect.width, rect.height] { add(value) }
            case .polygon(let points)?:
                for point in points {
                    add(point.x)
                    add(point.y)
                }
            case .canvas?, nil:
                break
            }
        }
        for view in scene.views {
            for quad in view.frame.quads { add(quad.hit) }
            for sprite in view.frame.sprites { add(sprite.hit) }
            for bar in view.frame.bars {
                for value in [bar.rect.x, bar.rect.y, bar.rect.width, bar.rect.height, bar.fraction] { add(value) }
                switch bar.anchor {
                case .world(let point): values += [point.x.bitPattern, point.y.bitPattern]
                case .grid(let point): values += [point.i.bitPattern, point.j.bitPattern, point.h.bitPattern]
                }
            }
        }
        return values
    }

    // MARK: The mask's bits

    @Test func `E-SER-6 masks of 1x1 3x3 8x1 and 256x256 all clear and all set`() throws {
        // Nine flags are two bytes and eight are one.
        let sizes = [(1, 1, 1), (3, 3, 2), (8, 1, 1), (1, 8, 1), (9, 1, 2), (256, 256, 8192)]
        for (width, height, count) in sizes {
            for set in [false, true] {
                let mask = try Self.mask(width: width, height: height) { _, _ in set }
                #expect(mask.packedBits.count == count && mask.packedBits == Self.packed(mask), "\(width)x\(height)")
                #expect(mask.packedBits.dropLast().allSatisfy { $0 == (set ? 0xFF : 0) })
                let scene = Self.scene(quads: [Self.quad(Hit(id: PickID(1), mask: mask))])
                let bytes = try Files.encode(scene)
                let text = String(decoding: bytes, as: UTF8.self)
                #expect(text.contains("{\"bits\": \"\(Self.base64(mask))\", \"height\": \(height), \"width\": \(width)}"), "\(width)x\(height)")
                let decoded = try Files.decode(bytes)
                #expect(decoded == scene && decoded.views[0].frame.quads[0].hit?.mask == mask, "\(width)x\(height)")
                #expect(try Files.encode(decoded) == bytes)
            }
        }
        // 3x3 all set: `1111 1111`, then the ninth flag and seven bits of 0.
        #expect(try Self.mask(width: 3, height: 3) { _, _ in true }.packedBits == [0xFF, 0x80])
        // The widest mask a file may hold: one row of the largest side.
        let side = PixelImage.maximumDimension
        let wide = Self.file(Self.hit(mask: "0"), masks: "{\"bits\": \"\(Data(count: side / 8).base64EncodedString())\", \"height\": 1, \"width\": \(side)}")
        let mask = try #require(try Files.decode(wide).views[0].frame.quads[0].hit?.mask)
        #expect(mask.width == side && mask.height == 1 && !mask.isOpaque(x: side - 1, y: 0))
    }

    // MARK: Round trips

    @Test func `E-SER-6 every shape on a quad and on a sprite round-trips`() throws {
        let shapes: [HitShape] = [
            .canvas, .rectangle(CanvasRect(x: 1, y: 2, width: 3, height: 4)),
            .ellipse(CanvasRect(x: -0.0, y: 0.1, width: .leastNonzeroMagnitude, height: .greatestFiniteMagnitude)),
            .diamond(CanvasRect(x: 1.5, y: -2.25, width: 16_777_216, height: 0)),
            .polygon([CanvasPoint(x: 0, y: 0), CanvasPoint(x: 4, y: 0.5), CanvasPoint(x: -0.0, y: 3)]),
        ]
        let mask = try Self.mask(width: 3, height: 2) { x, y in (x + y) % 2 == 0 }
        for masked in [false, true] {
            let hits = shapes.enumerated().map { Hit(id: PickID(UInt64($0.offset)), shape: $0.element, mask: masked ? mask : nil) }
            let scene = Self.scene(quads: hits.map { Self.quad($0) }, sprites: hits.map { Self.sprite($0) })
            let bytes = try Files.encode(scene)
            let decoded = try Files.decode(bytes)
            #expect(decoded == scene && Self.bits(decoded) == Self.bits(scene), "masked \(masked)")
            #expect(try Files.encode(decoded) == bytes)
            #expect(decoded.views[0].frame.quads.map(\.hit) == hits && decoded.views[0].frame.sprites.map(\.hit) == hits)
            // A hit lost or changed on the way would show.
            var lost = decoded
            lost.views[0].frame.sprites[1].hit = nil
            #expect(lost != scene)
            // One key a shape, as a fill is spelled.
            let text = String(decoding: bytes, as: UTF8.self)
            for key in ["canvas\": {}", "rectangle\": {", "ellipse\": {", "diamond\": {", "polygon\": ["] {
                #expect(Files.occurrences(of: "\"\(key)", in: text) == 2, "\(key)")
            }
            #expect(text.contains("\"rectangle\": {\"height\": 4, \"width\": 3, \"x\": 1, \"y\": 2}"))
            #expect(Files.occurrences(of: "\"mask\": \(masked ? "0" : "null")", in: text) == 10)
        }
        // The spelling, read: the file the Decision writes is the value.
        let rectangle = Self.file(Self.hit(mask: "0", shape: "{\"rectangle\": \(Self.rectText)}"), masks: Self.maskText)
        let read = try #require(try Files.decode(rectangle).views[0].frame.quads[0].hit)
        let three = try Self.mask(width: 3, height: 1) { x, _ in x != 1 }
        #expect(read == Hit(id: PickID(7), shape: .rectangle(CanvasRect(x: 1, y: 2, width: 3, height: 4)), mask: three))
        for (text, shape) in [
            ("{\"ellipse\": \(Self.rectText)}", HitShape.ellipse(CanvasRect(x: 1, y: 2, width: 3, height: 4))),
            ("{\"diamond\": \(Self.rectText)}", .diamond(CanvasRect(x: 1, y: 2, width: 3, height: 4))),
            ("{\"polygon\": [[0, 1], [2.5, -3]]}", .polygon([CanvasPoint(x: 0, y: 1), CanvasPoint(x: 2.5, y: -3)])),
            ("{\"canvas\": {}}", .canvas),
        ] {
            #expect(try Files.decode(Self.file(Self.hit(shape: text))).views[0].frame.quads[0].hit == Hit(id: PickID(7), shape: shape))
            #expect(try Files.decode(Files.current(sprites: Self.sprite(hit: Self.hit(shape: text)))).views[0].frame.sprites[0].hit == Hit(id: PickID(7), shape: shape))
        }
    }

    @Test func `E-SER-6 an id is a decimal string and 0, 2^53, 2^53 + 1 and the maximum round-trip`() throws {
        let ids: [(UInt64, String)] = [
            (0, "0"), (1 << 53, "9007199254740992"), ((1 << 53) + 1, "9007199254740993"), (.max, "18446744073709551615"), (42, "42"),
        ]
        for (id, spelled) in ids {
            let scene = Self.scene(quads: [Self.quad(Hit(id: PickID(id)))], sprites: [Self.sprite(Hit(id: PickID(id)))])
            let bytes = try Files.encode(scene)
            #expect(Files.occurrences(of: "\"id\": \"\(spelled)\"", in: String(decoding: bytes, as: UTF8.self)) == 2, "\(spelled)")
            let decoded = try Files.decode(bytes)
            #expect(decoded.views[0].frame.quads[0].hit?.id.value == id && decoded.views[0].frame.sprites[0].hit?.id.value == id)
            #expect(decoded == scene)
            #expect(try Files.decode(Self.file(Self.hit(id: "\"\(spelled)\""))).views[0].frame.quads[0].hit?.id == PickID(id))
        }
        // A reader that kept doubles would hand back 2^53 for 2^53 + 1: they stay two ids.
        #expect(Double(UInt64(1 << 53) + 1) == Double(UInt64(1 << 53)))
    }

    @Test func `E-SER-6 two hits on one mask write one entry and two masks are in first-use order`() throws {
        let a = try Self.mask(width: 3, height: 2) { x, y in (x + y) % 2 == 0 }
        let b = try Self.mask(width: 2, height: 2) { x, _ in x == 0 }
        let c = try Self.mask(width: 5, height: 1) { x, _ in x > 1 }
        // Built apart from the same flags: one mask by value.
        let twin = try Self.mask(width: 3, height: 2) { x, y in (x + y) % 2 == 0 }
        #expect(twin == a && Set([Self.base64(a), Self.base64(b), Self.base64(c)]).count == 3)
        func hit(_ mask: HitMask?) -> Hit { Hit(id: PickID(1), mask: mask) }
        let one = FrameDescription(quads: [Self.quad(hit(b))], sprites: [Self.sprite(hit(a)), Self.sprite(hit(twin))])
        let two = FrameDescription(quads: [Self.quad(hit(a)), Self.quad(hit(nil))], sprites: [Self.sprite(hit(c)), Self.sprite(nil)])
        let scene = SceneFile(views: [SceneView(name: "one", target: Self.target, frame: one), SceneView(name: "two", target: Self.target, frame: two)])
        let bytes = try Files.encode(scene)
        let text = String(decoding: bytes, as: UTF8.self)
        // Three masks for five masked hits, in the order first used: the views in order, quads before sprites.
        #expect(Files.occurrences(of: "\"bits\": ", in: text) == 3)
        let places = try [b, a, c].map { try #require(text.range(of: "\"bits\": \"\(Self.base64($0))\"")).lowerBound }
        #expect(places == places.sorted())
        #expect(Files.occurrences(of: "\"mask\": 0", in: text) == 1 && Files.occurrences(of: "\"mask\": 1", in: text) == 3)
        #expect(Files.occurrences(of: "\"mask\": 2", in: text) == 1 && Files.occurrences(of: "\"mask\": null", in: text) == 1)
        #expect(Files.occurrences(of: "\"hit\": null", in: text) == 1)
        let decoded = try Files.decode(bytes)
        #expect(decoded == scene)
        #expect(try Files.encode(decoded) == bytes)
        // One hit alone: one entry; the same mask on two hits: still one.
        for count in 1...3 {
            let quads = (0..<count).map { _ in Self.quad(hit(a)) }
            let written = String(decoding: try Files.encode(Self.scene(quads: quads)), as: UTF8.self)
            #expect(Files.occurrences(of: "\"bits\": ", in: written) == 1 && Files.occurrences(of: "\"mask\": 0", in: written) == count)
        }
        // A file that holds one mask twice reads, and is written back with it once.
        let twice = Files.current(masks: "\(Self.maskText), \(Self.maskText)", quads: "\(Self.quad(hit: Self.hit(mask: "1"))), \(Self.quad(hit: Self.hit(mask: "0")))")
        let read = try Files.decode(twice)
        #expect(read.views[0].frame.quads[0].hit?.mask == read.views[0].frame.quads[1].hit?.mask && read.views[0].frame.quads[0].hit?.mask != nil)
        let canonical = String(decoding: try Files.encode(read), as: UTF8.self)
        #expect(Files.occurrences(of: "\"bits\": ", in: canonical) == 1 && Files.occurrences(of: "\"mask\": 0", in: canonical) == 2)
    }

    @Test func `E-SER-6 a hit without a mask a canvas shape with one and no hit at all`() throws {
        let mask = try Self.mask(width: 2, height: 2) { x, y in x == y }
        let scene = Self.scene(
            quads: [Self.quad(nil), Self.quad(Hit(id: PickID(1))), Self.quad(Hit(id: PickID(2), mask: mask))], sprites: [Self.sprite(nil)])
        let bytes = try Files.encode(scene)
        let text = String(decoding: bytes, as: UTF8.self)
        #expect(Files.occurrences(of: "\"hit\": null", in: text) == 2 && Files.occurrences(of: "\"mask\": null", in: text) == 1)
        #expect(Files.occurrences(of: "\"mask\": 0", in: text) == 1 && Files.occurrences(of: "\"canvas\": {}", in: text) == 2)
        #expect(try Files.decode(bytes) == scene)
        // Without a masked hit the file says it holds no mask.
        let plain = String(decoding: try Files.encode(Self.scene(quads: [Self.quad(Hit(id: PickID(1)))])), as: UTF8.self)
        #expect(plain.contains("\n  \"masks\": [],\n"))
        #expect(try Files.decode(Self.file("null")).views[0].frame.quads[0].hit == nil)
        #expect(try Files.decode(Files.current(sprites: Self.sprite(hit: "null"))).views[0].frame.sprites[0].hit == nil)
    }

    @Test func `E-SER-6 polygons of no one and two points and a rectangle of negative extent`() throws {
        let shapes: [HitShape] = [
            .polygon([]), .polygon([CanvasPoint(x: 1, y: 2)]), .polygon([CanvasPoint(x: 1, y: 2), CanvasPoint(x: -3, y: 4)]),
            .rectangle(CanvasRect(x: 4, y: 4, width: -3, height: -2)), .ellipse(CanvasRect(x: 0, y: 0, width: 0, height: 0)),
        ]
        let scene = Self.scene(sprites: shapes.map { Self.sprite(Hit(id: PickID(9), shape: $0)) })
        let bytes = try Files.encode(scene)
        let decoded = try Files.decode(bytes)
        // Written and read as given: what a shape of no area or of negative extent means is the query's.
        #expect(decoded.views[0].frame.sprites.map { $0.hit?.shape } == shapes && decoded == scene)
        #expect(try Files.encode(decoded) == bytes)
        #expect(String(decoding: bytes, as: UTF8.self).contains("\"polygon\": []"))
        #expect(try Files.decode(Self.file(Self.hit(shape: "{\"polygon\": []}"))).views[0].frame.quads[0].hit?.shape == .polygon([]))
    }

    @Test func `E-SER-6 picking on the decoded frame answers as on the original`() throws {
        let mask = try Self.mask(width: 4, height: 4) { x, y in (x + y) % 2 == 0 }
        var quad = Quad(x: 200, y: 220, width: 100, height: 60, color: .blue)
        quad.hit = Hit(id: PickID(.max), shape: .diamond(CanvasRect(x: 0, y: 0, width: 100, height: 60)))
        func sprite(_ x: Float, _ y: Float, _ hit: Hit, mirrored: Bool = false) -> Sprite {
            Sprite(
                rect: PixelRect(x: x, y: y, width: 80, height: 80), layers: PickPlanTests.layer(), canvas: CanvasSize(width: 40, height: 40),
                mirrorAxis: mirrored ? 10 : nil, hit: hit)
        }
        let sprites = [
            sprite(20, 20, Hit(id: PickID(1), mask: mask)),
            sprite(60, 40, Hit(id: PickID(2), shape: .ellipse(CanvasRect(x: 4, y: 4, width: 30, height: 20)))),
            sprite(200, 30, Hit(id: PickID(1 << 53), shape: .rectangle(CanvasRect(x: 0, y: 0, width: 10, height: 40))), mirrored: true),
            sprite(120, 200, Hit(id: PickID(4), shape: .polygon([CanvasPoint(x: 0, y: 0), CanvasPoint(x: 40, y: 0), CanvasPoint(x: 20, y: 40)]), mask: mask)),
            sprite(150, 150, Hit(id: PickID(5))),
        ]
        let frame = FrameDescription(quads: [quad], sprites: sprites, camera: try Camera(scale: 1.25, translation: ViewPoint(x: 3, y: -2)))
        let scene = SceneFile(view: SceneView(name: "v", target: PickPlanTests.target, frame: frame))
        let decoded = try #require(try Files.decode(try Files.encode(scene)).view(named: "v")).frame
        let original = try PickPlanTests.plan(frame).picking, replayed = try PickPlanTests.plan(decoded).picking
        #expect(replayed == original && original.entries.count == 6)
        var random = SplitMix64(seed: 0x4845_0146)
        var answered = 0
        var seen = Set<PickID>()
        for _ in 0..<1000 {
            let point = ViewPoint(x: Double.random(in: 0...420, using: &random), y: Double.random(in: 0...420, using: &random))
            let radius = random.next() % 4 == 0 ? Double.random(in: 0...12, using: &random) : 0
            let hits = original.hits(at: point, radius: radius)
            #expect(replayed.hits(at: point, radius: radius) == hits)
            let rect = PixelRect(
                x: Float(point.x), y: Float(point.y), width: Float.random(in: -30...60, using: &random), height: Float.random(in: -30...60, using: &random))
            #expect(replayed.ids(in: rect) == original.ids(in: rect))
            answered += hits.isEmpty ? 0 : 1
            seen.formUnion(hits)
        }
        #expect(answered > 60 && answered < 900 && seen.count == 6)
        // The mask came through: over the masked sprite some points hit and some fall on a transparent texel, in
        // both, and without the mask every one of them hits.
        var opaque = 0
        var unmasked = frame
        unmasked.sprites[0].hit?.mask = nil
        let whole = try PickPlanTests.plan(unmasked).picking
        for index in 0..<100 {
            // The masked sprite is view x 28...128 by y 23...123: ten points a side, each inside a texel.
            let point = ViewPoint(x: 31.5 + Double(index % 10) * 10, y: 26.5 + Double(index / 10) * 10)
            let hits = original.hits(at: point)
            #expect(replayed.hits(at: point) == hits && whole.hits(at: point).contains(PickID(1)), "\(point)")
            opaque += hits.contains(PickID(1)) ? 1 : 0
        }
        #expect(opaque > 20 && opaque < 80, "\(opaque) of 100 points hit the masked sprite")
    }

    // MARK: Refusals

    @Test func `E-SER-6 a version-10 file with a hit or masks is refused at its path`() throws {
        let ten = Files.boxBase
        #expect(Files.failure(ten) == nil && ten.contains("\"version\": 10") && ten.contains("\"alpha\": 1, ") && ten.contains("\"layers\": [], "))
        for hit in ["null", Self.hit()] {
            let sprite = ten.replacingOccurrences(of: "\"alpha\": 1, ", with: "\"alpha\": 1, \"hit\": \(hit), ")
            #expect(Files.failure(sprite) == .invalidSceneFile(path: Self.spritePath, reason: "unknown key"))
            let quad = ten.replacingOccurrences(of: "\"quads\": []", with: "\"quads\": [\(Self.quad(hit: hit))]")
            #expect(Files.failure(quad) == .invalidSceneFile(path: Self.quadPath, reason: "unknown key"))
        }
        #expect(Files.failure(ten.replacingOccurrences(of: "\"layers\": [], ", with: "\"layers\": [], \"masks\": [], "))
            == .invalidSceneFile(path: "masks", reason: "unknown key"))
        #expect(Files.failure(ten.replacingOccurrences(of: "\"layers\": [], ", with: "\"layers\": [], \"masks\": [\(Self.maskText)], "))
            == .invalidSceneFile(path: "masks", reason: "unknown key"))
        // A quad of version 10 is the three keys it always was, and version 11 always says the fourth.
        let plain = "{\"blend\": \"opaque\", \"fill\": {\"color\": [5, 6, 7, 8]}, \"rect\": \(Self.rectText)}"
        #expect(try Files.decode(ten.replacingOccurrences(of: "\"quads\": []", with: "\"quads\": [\(plain)]")).views[0].frame.quads[0].hit == nil)
        #expect(Files.failure(Files.current(quads: plain)) == .invalidSceneFile(path: Self.quadPath, reason: "missing"))
        let hitless = Self.sprite(hit: "null").replacingOccurrences(of: "\"hit\": null, ", with: "")
        #expect(Files.failure(Files.current(sprites: hitless)) == .invalidSceneFile(path: Self.spritePath, reason: "missing"))
        #expect(Files.failure(Files.current().replacingOccurrences(of: "\"masks\": [], ", with: "")) == .invalidSceneFile(path: "masks", reason: "missing"))
    }

    @Test func `E-SER-6 the id and shape spellings a report shares are the scene file's`() throws {
        // `SceneSpelling` hands a hit's id and shape to the harness's report as the file spells them.
        for id: UInt64 in [0, 7, 1 << 53, .max] {
            let json = SceneSpelling.hitID(PickID(id))
            #expect(json == .string("\(id)"))
            #expect(try SceneSpelling.hitID(SceneValue(json: json, path: "hit.id")) == PickID(id))
        }
        let rect = CanvasRect(x: 1, y: 2, width: 3, height: 4)
        let shapes: [HitShape] = [.canvas, .rectangle(rect), .ellipse(rect), .diamond(rect), .polygon([CanvasPoint(x: 0, y: 0), CanvasPoint(x: 8, y: 0), CanvasPoint(x: 4, y: 6.5)])]
        var spellings = [SceneJSON]()
        for shape in shapes {
            let json = SceneSpelling.hitShape(shape)
            #expect(try SceneSpelling.hitShape(SceneValue(json: json, path: "hit.shape")) == shape)
            spellings.append(json)
        }
        // Each is the scene file's own: a file of a quad with that hit holds the same value at that place.
        for (shape, json) in zip(shapes, spellings) {
            let root = try SceneJSON.parse(try Files.encode(Self.scene(quads: [Self.quad(Hit(id: PickID(.max), shape: shape))])))
            let hit = try SceneValue(json: root, path: "").members().value("views").elements()[0].members().value("frame").members().value("quads").elements()[0]
                .members().value("hit").members()
            #expect(try hit.value("shape").json == json && hit.value("id").json == SceneSpelling.hitID(PickID(.max)))
        }
        // What they refuse they refuse at the path they were given.
        let reason = "expected a whole number in 0...18446744073709551615 as a decimal string"
        #expect(throws: EngineError.invalidSceneFile(path: "drawables[3].hit.id", reason: reason)) {
            try SceneSpelling.hitID(SceneValue(json: .string("-1"), path: "drawables[3].hit.id"))
        }
        #expect(throws: EngineError.invalidSceneFile(path: "drawables[3].hit.shape", reason: "expected an object")) {
            try SceneSpelling.hitShape(SceneValue(json: .string("canvas"), path: "drawables[3].hit.shape"))
        }
    }

    @Test func `E-SER-6 an id that is not a canonical decimal string is refused`() throws {
        let reason = "expected a whole number in 0...18446744073709551615 as a decimal string"
        // What `UInt64` would read and write back otherwise ("+5", "01"), and what it would not read at all.
        for spelled in ["\"\"", "\"-1\"", "\"+5\"", "\"01\"", "\"00\"", "\"1.0\"", "\" 1\"", "\"1 \"", "\"18446744073709551616\"", "\"\u{663}\"", "\"0x10\"", "\"1e3\"", "\"seven\""] {
            #expect(Files.failure(Self.file(Self.hit(id: spelled))) == .invalidSceneFile(path: "\(Self.quadPath).id", reason: reason), "\(spelled)")
            #expect(Files.failure(Files.current(sprites: Self.sprite(hit: Self.hit(id: spelled)))) == .invalidSceneFile(path: "\(Self.spritePath).id", reason: reason), "\(spelled)")
        }
        // A number is not an id: a reader that keeps doubles would have rounded it.
        for spelled in ["7", "null", "[\"7\"]", "true"] {
            #expect(Files.failure(Self.file(Self.hit(id: spelled))) == .invalidSceneFile(path: "\(Self.quadPath).id", reason: "expected a string"), "\(spelled)")
        }
        for spelled in ["\"0\"", "\"7\"", "\"10\"", "\"18446744073709551615\""] {
            #expect(Files.failure(Self.file(Self.hit(id: spelled))) == nil, "\(spelled)")
        }
    }

    @Test func `E-SER-6 a shape with no key two keys or an unknown key is refused`() throws {
        let shape = "\(Self.quadPath).shape"
        let one = "expected exactly one of \"canvas\", \"rectangle\", \"ellipse\", \"diamond\" and \"polygon\""
        func failure(_ text: String) -> EngineError? { Files.failure(Self.file(Self.hit(shape: text))) }
        #expect(failure("{}") == .invalidSceneFile(path: shape, reason: one))
        #expect(failure("{\"canvas\": {}, \"rectangle\": \(Self.rectText)}") == .invalidSceneFile(path: shape, reason: one))
        #expect(failure("{\"circle\": \(Self.rectText)}") == .invalidSceneFile(path: shape, reason: one))
        #expect(failure("{\"polygon\": [], \"tag\": 1}") == .invalidSceneFile(path: shape, reason: one))
        #expect(failure("7") == .invalidSceneFile(path: shape, reason: "expected an object"))
        #expect(failure("null") == .invalidSceneFile(path: shape, reason: "expected an object"))
        // The canvas is said with nothing in it.
        #expect(failure("{\"canvas\": {\"x\": 1}}") == .invalidSceneFile(path: "\(shape).canvas.x", reason: "unknown key"))
        #expect(failure("{\"canvas\": 1}") == .invalidSceneFile(path: "\(shape).canvas", reason: "expected an object"))
        for key in ["rectangle", "ellipse", "diamond"] {
            #expect(failure("{\"\(key)\": \(Self.rectText)}") == nil, "\(key)")
            #expect(failure("{\"\(key)\": {\"height\": 4, \"x\": 1, \"y\": 2}}") == .invalidSceneFile(path: "\(shape).\(key).width", reason: "missing"), "\(key)")
            #expect(failure("{\"\(key)\": {\"height\": 4, \"width\": 3, \"x\": 1}}") == .invalidSceneFile(path: "\(shape).\(key).y", reason: "missing"), "\(key)")
            #expect(failure("{\"\(key)\": {\"depth\": 1, \"height\": 4, \"width\": 3, \"x\": 1, \"y\": 2}}") == .invalidSceneFile(path: "\(shape).\(key).depth", reason: "unknown key"), "\(key)")
            #expect(Files.path(of: failure("{\"\(key)\": {\"height\": \"4\", \"width\": 3, \"x\": 1, \"y\": 2}}")) == "\(shape).\(key).height", "\(key)")
            #expect(Files.path(of: failure("{\"\(key)\": [1, 2, 3, 4]}")) == "\(shape).\(key)", "\(key)")
        }
        #expect(failure("{\"polygon\": [[0, 0], [1], [2, 2]]}") == .invalidSceneFile(path: "\(shape).polygon[1]", reason: "expected x and y"))
        #expect(failure("{\"polygon\": [[0, 0], [1, 1], [2, 2, 2]]}") == .invalidSceneFile(path: "\(shape).polygon[2]", reason: "expected x and y"))
        #expect(Files.path(of: failure("{\"polygon\": [[0, \"0\"]]}")) == "\(shape).polygon[0][1]")
        #expect(Files.path(of: failure("{\"polygon\": [[true, 0]]}")) == "\(shape).polygon[0][0]")
        #expect(Files.path(of: failure("{\"polygon\": [{\"x\": 0, \"y\": 0}]}")) == "\(shape).polygon[0]")
        #expect(Files.path(of: failure("{\"polygon\": {}}")) == "\(shape).polygon")
        // A number JSON spells and a `Float` does not hold.
        #expect(Files.path(of: failure("{\"polygon\": [[1e39, 0]]}")) == "\(shape).polygon[0][0]")
        // The hit itself: an object of exactly its three keys, or null.
        #expect(Files.failure(Self.file("7")) == .invalidSceneFile(path: Self.quadPath, reason: "expected an object"))
        for key in ["id", "mask", "shape"] {
            let without = Self.hit().replacingOccurrences(of: key == "id" ? "\"id\": \"7\", " : key == "mask" ? "\"mask\": null, " : ", \"shape\": {\"canvas\": {}}", with: "")
            #expect(Files.failure(Self.file(without)) == .invalidSceneFile(path: "\(Self.quadPath).\(key)", reason: "missing"), "\(key)")
        }
        #expect(Files.failure(Self.file(Self.hit().replacingOccurrences(of: "\"id\"", with: "\"tag\": 1, \"id\"")))
            == .invalidSceneFile(path: "\(Self.quadPath).tag", reason: "unknown key"))
        // On a sprite the same, at the sprite's path.
        #expect(Files.failure(Files.current(sprites: Self.sprite(hit: Self.hit(shape: "{}")))) == .invalidSceneFile(path: "\(Self.spritePath).shape", reason: one))
    }

    @Test func `E-SER-6 a mask index outside the list is refused at its path`() throws {
        let path = "\(Self.quadPath).mask"
        func failure(_ mask: String, masks: String = Self.maskText) -> EngineError? { Files.failure(Self.file(Self.hit(mask: mask), masks: masks)) }
        #expect(failure("0") == nil)
        #expect(failure("-1") == .invalidSceneFile(path: path, reason: "-1 is not one of the file's 1 masks"))
        #expect(failure("1") == .invalidSceneFile(path: path, reason: "1 is not one of the file's 1 masks"))
        #expect(failure("0", masks: "") == .invalidSceneFile(path: path, reason: "0 is not one of the file's 0 masks"))
        #expect(failure("9223372036854775807") == .invalidSceneFile(path: path, reason: "9223372036854775807 is not one of the file's 1 masks"))
        for spelled in ["0.5", "\"0\"", "[0]", "true", "{}", "9223372036854775808"] {
            #expect(Files.path(of: failure(spelled)) == path, "\(spelled)")
        }
        // Two masks: the last index is the count less one.
        let two = "\(Self.maskText), {\"bits\": \"gA==\", \"height\": 1, \"width\": 1}"
        let both = Files.current(masks: two, quads: "\(Self.quad(hit: Self.hit(mask: "0"))), \(Self.quad(hit: Self.hit(mask: "1")))")
        #expect(try Files.decode(both).views[0].frame.quads[1].hit?.mask?.width == 1)
        #expect(Files.failure(both.replacingOccurrences(of: "\"mask\": 1", with: "\"mask\": 2"))
            == .invalidSceneFile(path: "views[0].frame.quads[1].hit.mask", reason: "2 is not one of the file's 2 masks"))
        // On a sprite, at the sprite's path.
        #expect(Files.failure(Files.current(masks: Self.maskText, quads: Self.quad(hit: Self.hit(mask: "0")), sprites: Self.sprite(hit: Self.hit(mask: "1"))))
            == .invalidSceneFile(path: "\(Self.spritePath).mask", reason: "1 is not one of the file's 1 masks"))
    }

    @Test func `E-SER-6 a mask that is not its bits is refused`() throws {
        let limit = PixelImage.maximumDimension
        func failure(_ mask: String) -> EngineError? { Files.failure(Self.file(Self.hit(mask: "0"), masks: mask)) }
        func sized(_ width: Int, _ height: Int, _ bits: String = "oA==") -> EngineError? {
            failure("{\"bits\": \"\(bits)\", \"height\": \(height), \"width\": \(width)}")
        }
        #expect(sized(3, 1) == nil)
        // A side of 0, below it and past the largest, before the sides are multiplied.
        #expect(sized(0, 1) == .invalidSceneFile(path: "masks[0].width", reason: "0 is outside 1...\(limit)"))
        #expect(sized(-3, 1) == .invalidSceneFile(path: "masks[0].width", reason: "-3 is outside 1...\(limit)"))
        #expect(sized(limit + 1, 1) == .invalidSceneFile(path: "masks[0].width", reason: "\(limit + 1) is outside 1...\(limit)"))
        #expect(sized(3, 0) == .invalidSceneFile(path: "masks[0].height", reason: "0 is outside 1...\(limit)"))
        #expect(sized(3, limit + 1) == .invalidSceneFile(path: "masks[0].height", reason: "\(limit + 1) is outside 1...\(limit)"))
        #expect(Files.path(of: sized(Int.max, Int.max)) == "masks[0].width")
        #expect(Files.path(of: failure("{\"bits\": \"oA==\", \"height\": 1, \"width\": 3.0}")) == "masks[0].width")
        #expect(Files.path(of: failure("{\"bits\": \"oA==\", \"height\": \"1\", \"width\": 3}")) == "masks[0].height")
        // One byte short, one long, and the bytes of another size.
        let count = "not the 1 bytes of 3 flags with the unused bits 0"
        #expect(sized(3, 1, "") == .invalidSceneFile(path: "masks[0].bits", reason: count))
        #expect(sized(3, 1, "oAA=") == .invalidSceneFile(path: "masks[0].bits", reason: count))
        #expect(sized(3, 3) == .invalidSceneFile(path: "masks[0].bits", reason: "not the 2 bytes of 9 flags with the unused bits 0"))
        #expect(sized(3, 3, "oAA=") == nil && sized(8, 1) == nil && sized(1, 8) == nil)
        // A bit past the last flag: `1011 0000` for three flags, and each other unused bit.
        #expect(sized(3, 1, "sA==") == .invalidSceneFile(path: "masks[0].bits", reason: count))
        for bit in 0..<5 {
            #expect(sized(3, 1, Data([0xA0 | UInt8(1 << bit)]).base64EncodedString()) == .invalidSceneFile(path: "masks[0].bits", reason: count), "bit \(bit)")
        }
        #expect(sized(3, 1, Data([0xA0 | 0x40]).base64EncodedString()) == nil)
        // Text that is not base64, or base64 without its padding.
        for bits in ["o", "oA", "oA=", "!!!!", "oA==\\n", "o A==", "b0E-"] {
            #expect(sized(3, 1, bits) == .invalidSceneFile(path: "masks[0].bits", reason: "not base64"), "\(bits)")
        }
        #expect(Files.path(of: failure("{\"bits\": 160, \"height\": 1, \"width\": 3}")) == "masks[0].bits")
        // Exactly its three keys.
        #expect(failure("{\"height\": 1, \"width\": 3}") == .invalidSceneFile(path: "masks[0].bits", reason: "missing"))
        #expect(failure("{\"bits\": \"oA==\", \"width\": 3}") == .invalidSceneFile(path: "masks[0].height", reason: "missing"))
        #expect(failure("{\"bits\": \"oA==\", \"height\": 1}") == .invalidSceneFile(path: "masks[0].width", reason: "missing"))
        #expect(failure("{\"bits\": \"oA==\", \"depth\": 1, \"height\": 1, \"width\": 3}") == .invalidSceneFile(path: "masks[0].depth", reason: "unknown key"))
        #expect(failure("7") == .invalidSceneFile(path: "masks[0]", reason: "expected an object"))
        #expect(Files.failure(Files.current().replacingOccurrences(of: "\"masks\": []", with: "\"masks\": {}")) == .invalidSceneFile(path: "masks", reason: "expected an array"))
    }

    @Test func `E-SER-6 a mask no hit uses is refused`() throws {
        let second = "{\"bits\": \"gA==\", \"height\": 1, \"width\": 1}"
        let unused = EngineError.invalidSceneFile(path: "masks[1]", reason: "no hit uses this mask")
        #expect(Files.failure(Self.file(Self.hit(mask: "0"), masks: "\(Self.maskText), \(second)")) == unused)
        // The first unused one is named, and a file whose only mask nothing names is refused too.
        #expect(Files.failure(Self.file(Self.hit(mask: "1"), masks: "\(Self.maskText), \(second)")) == .invalidSceneFile(path: "masks[0]", reason: "no hit uses this mask"))
        #expect(Files.failure(Self.file(Self.hit(), masks: Self.maskText)) == .invalidSceneFile(path: "masks[0]", reason: "no hit uses this mask"))
        #expect(Files.failure(Files.current(masks: Self.maskText)) == .invalidSceneFile(path: "masks[0]", reason: "no hit uses this mask"))
        // Used by a sprite, or by a quad of a later view's worth of hits, it is read.
        #expect(Files.failure(Files.current(masks: "\(Self.maskText), \(second)", quads: Self.quad(hit: Self.hit(mask: "1")), sprites: Self.sprite(hit: Self.hit(mask: "0")))) == nil)
    }

    @Test func `E-SER-6 a shape that is not finite is refused on encode`() throws {
        let shapes: [(String, (Float) -> HitShape)] = [
            ("rectangle x", { .rectangle(CanvasRect(x: $0, y: 0, width: 1, height: 1)) }),
            ("rectangle height", { .rectangle(CanvasRect(x: 0, y: 0, width: 1, height: $0)) }),
            ("ellipse y", { .ellipse(CanvasRect(x: 0, y: $0, width: 1, height: 1)) }),
            ("diamond width", { .diamond(CanvasRect(x: 0, y: 0, width: $0, height: 1)) }),
            ("polygon x", { .polygon([CanvasPoint(x: 0, y: 0), CanvasPoint(x: $0, y: 1)]) }),
            ("polygon y", { .polygon([CanvasPoint(x: 0, y: $0)]) }),
        ]
        for (name, shape) in shapes {
            for bad in [Float.nan, .infinity, -.infinity] {
                let hit = Hit(id: PickID(1), shape: shape(bad))
                let quads = Self.scene(quads: [Self.quad(Hit(id: PickID(0))), Self.quad(hit)], sprites: [Self.sprite(hit)])
                #expect(Files.encodeFailure(quads) == .invalidSceneFile(path: "views[0].frame.quads[1].hit.shape", reason: "not a finite number"), "\(name)")
                let sprites = SceneFile(views: [
                    SceneView(name: "a", target: Self.target, frame: FrameDescription(quads: [Self.quad(Hit(id: PickID(0)))])),
                    SceneView(name: "b", target: Self.target, frame: FrameDescription(sprites: [Self.sprite(nil), Self.sprite(Hit(id: PickID(0))), Self.sprite(hit)])),
                ])
                #expect(Files.encodeFailure(sprites) == .invalidSceneFile(path: "views[1].frame.sprites[2].hit.shape", reason: "not a finite number"), "\(name)")
            }
            // The largest finite value is written.
            let finite = Self.scene(quads: [Self.quad(Hit(id: PickID(1), shape: shape(.greatestFiniteMagnitude)))])
            #expect(Files.encodeFailure(finite) == nil && (try? Files.decode(try Files.encode(finite))) == finite, "\(name)")
        }
    }
}
