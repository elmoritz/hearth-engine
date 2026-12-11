import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// Picking as the frame plan writes it (D17): the draw order (E-PICK-2), the shape under placement, mirror and
/// camera (E-PICK-6), the consumer's id (E-PICK-7), and that nothing of it is a GPU path (E-PICK-8).
@Suite struct PickPlanTests {
    static let target = RenderTarget(width: 512, height: 512)

    static func plan(_ frame: FrameDescription) throws(EngineError) -> FramePlan {
        try FramePlan(frame: frame, target: target, options: RenderOptions(), table: TextureTable.testing())
    }

    static func failure(_ frame: FrameDescription) -> EngineError? {
        do throws(EngineError) {
            _ = try plan(frame)
            return nil
        } catch {
            return error
        }
    }

    static func layer(_ color: RGBA8 = .red) -> [SpriteLayer] {
        [SpriteLayer(fill: .color(color))]
    }

    // MARK: E-PICK-2

    @Test func `E-PICK-2 hits come in the exact reverse of the draw order`() throws {
        var rng = SplitMix64(seed: 2622)
        for frameIndex in 0..<1000 {
            // Every drawable covers (100, 100); some carry no hit.
            var sprites = [Sprite]()
            var expectedHit = [Bool]()
            for index in 0..<Int.random(in: 1...8, using: &rng) {
                let x = Float(Int.random(in: 40...99, using: &rng)), y = Float(Int.random(in: 40...99, using: &rng))
                let order: SpriteOrder? = Bool.random(using: &rng)
                    ? SpriteOrder(band: Int.random(in: 0...2, using: &rng), depth: Float(Int.random(in: 0...3, using: &rng)), id: index) : nil
                let hit = Int.random(in: 0..<5, using: &rng) != 0
                expectedHit.append(hit)
                sprites.append(Sprite(
                    rect: PixelRect(x: x, y: y, width: 70, height: 70), layers: Self.layer(), order: order,
                    space: Bool.random(using: &rng) ? .screen : .world, hit: hit ? Hit(id: PickID(UInt64(index))) : nil))
            }
            var quads = (0..<Int.random(in: 0...3, using: &rng)).map { _ in Quad(x: 90, y: 90, width: 20, height: 20, color: .blue) }
            for index in quads.indices where index % 2 == 0 {
                quads[index].hit = Hit(id: PickID(UInt64(1000 + index)))
            }
            let plan = try Self.plan(FrameDescription(quads: quads, sprites: sprites))
            // The plan's draw order: quads in the order given, then the sprites as `SpriteSpan` lists them.
            let drawn = quads.indices.filter { $0 % 2 == 0 }.map { PickID(UInt64(1000 + $0)) }
                + plan.sprites.map(\.sprite).filter { expectedHit[$0] }.map { PickID(UInt64($0)) }
            #expect(plan.picking.hits(at: ViewPoint(x: 100, y: 100)) == drawn.reversed(), "frame \(frameIndex)")
            #expect(plan.picking.ids(in: PixelRect(x: 99, y: 99, width: 2, height: 2)) == drawn.reversed(), "frame \(frameIndex)")
        }
    }

    // MARK: E-PICK-6

    /// Where a canvas point of `sprite` lands in target pixels, computed here from the description: the grid
    /// point, the camera (or the display scale alone in screen space), the canvas's scale and the mirror.
    static func land(_ sprite: Sprite, _ frame: FrameDescription, _ cx: Double, _ cy: Double) -> (x: Double, y: Double) {
        var x = Double(sprite.rect.x), y = Double(sprite.rect.y)
        if let grid = sprite.grid, let projection = frame.projection {
            let world = projection.worldPoint(of: grid)
            x += world.x
            y += world.y
        }
        var w = Double(sprite.rect.width), h = Double(sprite.rect.height)
        if let camera = frame.camera {
            let factor = sprite.space == .screen ? camera.pixelsPerPoint : camera.scale * camera.pixelsPerPoint
            if sprite.space == .world {
                x = (camera.translation.x + x * camera.scale) * camera.pixelsPerPoint
                y = (camera.translation.y + y * camera.scale) * camera.pixelsPerPoint
            } else {
                x *= camera.pixelsPerPoint
                y *= camera.pixelsPerPoint
            }
            w *= factor
            h *= factor
        }
        let sx = w / Double(sprite.canvas?.width ?? sprite.rect.width), sy = h / Double(sprite.canvas?.height ?? sprite.rect.height)
        var px = x + cx * sx
        if let axis = sprite.mirrorAxis {
            px = 2 * (x + Double(axis) * sx) - px
        }
        return (px, y + cy * sy)
    }

    /// The analytic test of a shape at a canvas point, or nil within `margin` of its boundary.
    static func analytic(_ shape: HitShape, canvas: (Double, Double), _ x: Double, _ y: Double, margin: Double = 0.01) -> Bool? {
        func box(_ r: CanvasRect) -> (Double, Double, Double, Double) {
            let a = Double(r.x), b = Double(r.x) + Double(r.width), c = Double(r.y), d = Double(r.y) + Double(r.height)
            return (min(a, b), max(a, b), min(c, d), max(c, d))
        }
        func inRect(_ x0: Double, _ x1: Double, _ y0: Double, _ y1: Double) -> Bool? {
            if [abs(x - x0), abs(x - x1), abs(y - y0), abs(y - y1)].contains(where: { $0 < margin }) { return nil }
            return x >= x0 && x <= x1 && y >= y0 && y <= y1
        }
        switch shape {
        case .canvas:
            return inRect(0, canvas.0, 0, canvas.1)
        case .rectangle(let r):
            let (x0, x1, y0, y1) = box(r)
            return inRect(x0, x1, y0, y1)
        case .ellipse(let r):
            let (x0, x1, y0, y1) = box(r)
            let u = (x - (x0 + x1) / 2) / ((x1 - x0) / 2), v = (y - (y0 + y1) / 2) / ((y1 - y0) / 2)
            let f = u * u + v * v
            return abs(f - 1) < margin ? nil : f <= 1
        case .diamond(let r):
            let (x0, x1, y0, y1) = box(r)
            let g = abs(x - (x0 + x1) / 2) / ((x1 - x0) / 2) + abs(y - (y0 + y1) / 2) / ((y1 - y0) / 2)
            return abs(g - 1) < margin ? nil : g <= 1
        case .polygon(let points):
            let p = points.map { (x: Double($0.x), y: Double($0.y)) }
            let edge = p.indices.map { PickShapeTests.segment(x, y, p[$0], p[($0 + 1) % p.count]) }.min() ?? .infinity
            return edge < margin ? nil : PickShapeTests.inside(p, x, y)
        }
    }

    @Test func `E-PICK-6 each shape at sampled transforms equals its analytic test`() throws {
        var rng = SplitMix64(seed: 266)
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 160, y: 60))
        for kind in PickShapeTests.kinds {
            var decided = 0
            var inside = 0
            for n in 0..<1000 {
                let canvas: CanvasSize? = Bool.random(using: &rng)
                    ? CanvasSize(width: Float(Int.random(in: 8...64, using: &rng)), height: Float(Int.random(in: 8...64, using: &rng))) : nil
                let rect = PixelRect(
                    x: Float.random(in: -20...60, using: &rng), y: Float.random(in: -20...60, using: &rng),
                    width: Float.random(in: 10...80, using: &rng), height: Float.random(in: 10...80, using: &rng))
                let cw = Double(canvas?.width ?? rect.width), ch = Double(canvas?.height ?? rect.height)
                func r() -> CanvasRect {
                    let x = Float.random(in: 0...Float(cw) / 2, using: &rng), y = Float.random(in: 0...Float(ch) / 2, using: &rng)
                    return CanvasRect(x: x, y: y, width: Float.random(in: 2...Float(cw) - x, using: &rng), height: Float.random(in: 2...Float(ch) - y, using: &rng))
                }
                let shape: HitShape
                switch kind {
                case "canvas": shape = .canvas
                case "rectangle": shape = .rectangle(r())
                case "ellipse": shape = .ellipse(r())
                case "diamond": shape = .diamond(r())
                default:
                    shape = .polygon((0..<Int.random(in: 3...6, using: &rng)).map { _ in
                        CanvasPoint(x: Float.random(in: 0...Float(cw), using: &rng), y: Float.random(in: 0...Float(ch), using: &rng))
                    })
                }
                let onGrid = Int.random(in: 0..<3, using: &rng) == 0
                let screen = !onGrid && Int.random(in: 0..<4, using: &rng) == 0
                let sprite = Sprite(
                    rect: rect, layers: Self.layer(), canvas: canvas,
                    mirrorAxis: Bool.random(using: &rng) ? Float.random(in: 0...Float(cw), using: &rng) : nil,
                    grid: onGrid ? GridPoint(i: Double.random(in: -2...2, using: &rng), j: Double.random(in: -2...2, using: &rng), h: 0) : nil,
                    space: screen ? .screen : .world, hit: Hit(id: PickID(UInt64(n)), shape: shape))
                let camera: Camera? = Bool.random(using: &rng)
                    ? try Camera(
                        scale: Double.random(in: 0.5...2.5, using: &rng),
                        translation: ViewPoint(x: Double.random(in: -30...30, using: &rng), y: Double.random(in: -30...30, using: &rng)),
                        pixelsPerPoint: [1, 2, 3][Int.random(in: 0..<3, using: &rng)])
                    : nil
                let frame = FrameDescription(sprites: [sprite], projection: projection, camera: camera)
                let picking = try Self.plan(frame).picking
                let cx = Double.random(in: -0.2 * cw...1.2 * cw, using: &rng), cy = Double.random(in: -0.2 * ch...1.2 * ch, using: &rng)
                guard let expected = Self.analytic(shape, canvas: (cw, ch), cx, cy) else { continue }
                decided += 1
                if expected { inside += 1 }
                let target = Self.land(sprite, frame, cx, cy)
                let ppp = camera?.pixelsPerPoint ?? 1
                let point = ViewPoint(x: target.x / ppp, y: target.y / ppp)
                #expect(picking.hits(at: point) == (expected ? [PickID(UInt64(n))] : []), "\(kind) \(n) canvas (\(cx), \(cy))")
            }
            #expect(decided > 900 && inside > 20 && inside < decided - 20, "\(kind): \(inside) of \(decided)")
        }
    }

    @Test func `E-PICK-6 a hit that is not finite is refused with its drawable`() {
        let shapes: [(String, (Float) -> HitShape)] = [
            ("rectangle x", { .rectangle(CanvasRect(x: $0, y: 0, width: 1, height: 1)) }),
            ("rectangle y", { .rectangle(CanvasRect(x: 0, y: $0, width: 1, height: 1)) }),
            ("ellipse width", { .ellipse(CanvasRect(x: 0, y: 0, width: $0, height: 1)) }),
            ("diamond height", { .diamond(CanvasRect(x: 0, y: 0, width: 1, height: $0)) }),
            ("polygon x", { .polygon([CanvasPoint(x: 0, y: 0), CanvasPoint(x: $0, y: 1), CanvasPoint(x: 1, y: 1)]) }),
            ("polygon y", { .polygon([CanvasPoint(x: 0, y: 0), CanvasPoint(x: 1, y: 1), CanvasPoint(x: 1, y: $0)]) }),
        ]
        for (name, shape) in shapes {
            for bad in [Float.nan, .infinity, -.infinity] {
                let hit = Hit(id: PickID(1), shape: shape(bad))
                #expect(!hit.isFinite, "\(name)")
                let sprites = [
                    Sprite(rect: PixelRect(x: 0, y: 0, width: 4, height: 4), layers: Self.layer()),
                    Sprite(rect: PixelRect(x: 0, y: 0, width: 4, height: 4), layers: Self.layer(), hit: hit),
                ]
                #expect(Self.failure(FrameDescription(sprites: sprites)) == .invalidSprite(index: 1, .valueNotFinite("hit")), "\(name)")
                // A sprite without area is refused all the same: the rule is on the description.
                var flat = sprites
                flat[1].rect.width = 0
                #expect(Self.failure(FrameDescription(sprites: flat)) == .invalidSprite(index: 1, .valueNotFinite("hit")), "\(name)")
                var quads = [Quad(x: 0, y: 0, width: 4, height: 4, color: .red), Quad(x: 0, y: 0, width: 0, height: 4, color: .red)]
                quads[1].hit = hit
                #expect(Self.failure(FrameDescription(quads: quads)) == .invalidQuad(index: 1), "\(name)")
            }
            #expect(Hit(id: PickID(1), shape: shape(3)).isFinite, "\(name)")
        }
        #expect(Hit(id: PickID(1)).isFinite)
        // A polygon of fewer than three points is a segment or a point, not a fault.
        let segment = Hit(id: PickID(1), shape: .polygon([CanvasPoint(x: 0, y: 0), CanvasPoint(x: 4, y: 4)]))
        #expect(Self.failure(FrameDescription(sprites: [Sprite(rect: PixelRect(x: 0, y: 0, width: 4, height: 4), layers: Self.layer(), hit: segment)])) == nil)
    }

    @Test func `E-PICK-6 a drawable without area has no entry`() throws {
        var quad = Quad(x: 0, y: 0, width: 0, height: 4, color: .red)
        quad.hit = Hit(id: PickID(1))
        var tall = Quad(x: 0, y: 0, width: 4, height: 0, color: .red)
        tall.hit = Hit(id: PickID(2))
        let sprites = [
            Sprite(rect: PixelRect(x: 0, y: 0, width: 0, height: 4), layers: Self.layer(), hit: Hit(id: PickID(3))),
            Sprite(rect: PixelRect(x: 0, y: 0, width: 4, height: 0), layers: Self.layer(), hit: Hit(id: PickID(4))),
            Sprite(rect: PixelRect(x: 0, y: 0, width: 4, height: 4), layers: Self.layer(), hit: Hit(id: PickID(5))),
        ]
        let picking = try Self.plan(FrameDescription(quads: [quad, tall], sprites: sprites)).picking
        #expect(picking.entries.map(\.hit.id) == [PickID(5)])
        // Faded or not, a sprite with area is pickable: whether an invisible thing is tappable is the caller's.
        let faded = Sprite(rect: PixelRect(x: 0, y: 0, width: 4, height: 4), layers: Self.layer(), alpha: 0, hit: Hit(id: PickID(6)))
        #expect(try Self.plan(FrameDescription(sprites: [faded])).picking.hits(at: ViewPoint(x: 2, y: 2)) == [PickID(6)])
        // A quad under a camera: its canvas is its rectangle in world units, mapped by the camera.
        var world = Quad(x: 10, y: 10, width: 20, height: 10, color: .red)
        world.hit = Hit(id: PickID(7), shape: .rectangle(CanvasRect(x: 10, y: 0, width: 10, height: 10)))
        let camera = try Camera(scale: 2, translation: ViewPoint(x: 5, y: 0), pixelsPerPoint: 2)
        let mapped = try Self.plan(FrameDescription(quads: [world], camera: camera)).picking
        // World x 20...30 is view x 45...65; y 10...20 is view 20...40.
        #expect(mapped.hits(at: ViewPoint(x: 46, y: 21)) == [PickID(7)] && mapped.hits(at: ViewPoint(x: 44, y: 21)).isEmpty)
        #expect(mapped.hits(at: ViewPoint(x: 64, y: 39)) == [PickID(7)] && mapped.hits(at: ViewPoint(x: 66, y: 39)).isEmpty)
        // A frame without a hit has no entry and reserves nothing.
        let plain = try Self.plan(FrameDescription(sprites: [Sprite(rect: PixelRect(x: 0, y: 0, width: 4, height: 4), layers: Self.layer())]))
        #expect(plain.picking.entries.isEmpty && plain.picking.entries.capacity == 0)
        let quads = try Self.plan(FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, color: .red)]))
        #expect(quads.picking.entries.isEmpty && quads.picking.entries.capacity == 0)
        // One hit, a quad's or a sprite's, reserves room for every drawable.
        var picked = Quad(x: 0, y: 0, width: 4, height: 4, color: .red)
        picked.hit = Hit(id: PickID(8))
        let one = try Self.plan(FrameDescription(quads: [picked], sprites: [Sprite(rect: PixelRect(x: 0, y: 0, width: 4, height: 4), layers: Self.layer())]))
        #expect(one.picking.entries.count == 1 && one.picking.entries.capacity >= 2)
    }

    // MARK: E-PICK-7

    @Test func `E-PICK-7 ids round-trip unchanged`() throws {
        var rng = SplitMix64(seed: 267)
        var ids = [UInt64]()
        var quads = [Quad]()
        var sprites = [Sprite]()
        for n in 0..<1000 {
            let id = rng.next()
            ids.append(id)
            if n % 4 == 0 {
                var quad = Quad(x: 0, y: 0, width: 8, height: 8, color: .red)
                quad.hit = Hit(id: PickID(id))
                quads.append(quad)
            } else {
                sprites.append(Sprite(rect: PixelRect(x: 0, y: 0, width: 8, height: 8), layers: Self.layer(), hit: Hit(id: PickID(id))))
            }
        }
        let picking = try Self.plan(FrameDescription(quads: quads, sprites: sprites)).picking
        let returned = picking.hits(at: ViewPoint(x: 4, y: 4)).map(\.value)
        let given = quads.compactMap { $0.hit?.id.value } + sprites.compactMap { $0.hit?.id.value }
        #expect(returned == given.reversed())
        #expect(returned.sorted() == ids.sorted())
    }

    @Test func `E-PICK-7 a scene file writes a hit and gives it back unchanged`() throws {
        var quad = Quad(x: 0, y: 0, width: 1, height: 1, color: .red)
        let target = RenderTarget(width: 4, height: 4)
        let plainQuad = quad
        quad.hit = Hit(id: PickID(3))
        // An id past what a JSON number holds exactly: the file writes it as a decimal string (version 11, E-SER-6).
        let sprite = Sprite(rect: PixelRect(x: 0, y: 0, width: 1, height: 1), layers: Self.layer(), hit: Hit(id: PickID((1 << 53) + 1)))
        let plain = Sprite(rect: PixelRect(x: 0, y: 0, width: 1, height: 1), layers: Self.layer())
        let scene = SceneFile(views: [
            SceneView(name: "a", target: target, frame: FrameDescription(quads: [plainQuad, quad])),
            SceneView(name: "b", target: target, frame: FrameDescription(sprites: [plain, sprite, Sprite(rect: plain.rect, layers: Self.layer(), hit: Hit(id: PickID(.max)))])),
        ])
        let data = try scene.encoded()
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"id\": \"3\"") && text.contains("\"id\": \"9007199254740993\"") && text.contains("\"id\": \"18446744073709551615\""))
        let read = try SceneFile(data: data)
        #expect(read == scene)
        // The id comes back the id it was, on the drawable it was on, and the drawables without one have none.
        #expect(read.views[0].frame.quads.map { $0.hit?.id.value } == [nil, 3])
        #expect(read.views[1].frame.sprites.map { $0.hit?.id.value } == [nil, (1 << 53) + 1, .max])
        // And picking on the frame that was read returns it.
        #expect(try Self.plan(read.views[0].frame).picking.hits(at: ViewPoint(x: 0.5, y: 0.5)).map(\.value) == [3])
    }

    @Test func `E-PICK-7 zero the maximum and one id on two drawables`() throws {
        let sprites = [
            Sprite(rect: PixelRect(x: 0, y: 0, width: 8, height: 8), layers: Self.layer(), hit: Hit(id: PickID(0))),
            Sprite(rect: PixelRect(x: 0, y: 0, width: 8, height: 8), layers: Self.layer(), hit: Hit(id: PickID(.max))),
            Sprite(rect: PixelRect(x: 0, y: 0, width: 8, height: 8), layers: Self.layer()),
            Sprite(rect: PixelRect(x: 0, y: 0, width: 8, height: 8), layers: Self.layer(), hit: Hit(id: PickID(42))),
            Sprite(rect: PixelRect(x: 0, y: 0, width: 8, height: 8), layers: Self.layer(), hit: Hit(id: PickID(42))),
        ]
        let picking = try Self.plan(FrameDescription(sprites: sprites)).picking
        #expect(picking.hits(at: ViewPoint(x: 1, y: 1)) == [PickID(42), PickID(42), PickID(.max), PickID(0)])
        #expect(PickID(.max).value == UInt64.max && PickID(0).value == 0)
        #expect(Picking().hits(at: ViewPoint(x: 1, y: 1)).isEmpty && Picking().tile(at: ViewPoint(x: 1, y: 1)) == nil)
    }

    // MARK: E-PICK-8

    @Test func `E-PICK-8 Perf a plan's picking allocates per frame and never per hit`() throws {
        // One polygon shared by every sprite, as an asset's shape is: an entry holds it and copies nothing.
        let outline = HitShape.polygon([CanvasPoint(x: 0, y: 0), CanvasPoint(x: 8, y: 0), CanvasPoint(x: 4, y: 8)])
        func sprites(_ count: Int, hit: Bool) -> [Sprite] {
            (0..<count).map { n in
                Sprite(
                    rect: PixelRect(x: Float(n % 40) * 10, y: Float(n / 40) * 10, width: 8, height: 8), layers: Self.layer(),
                    mirrorAxis: n % 2 == 0 ? 4 : nil, hit: hit ? Hit(id: PickID(UInt64(n)), shape: outline) : nil)
            }
        }
        func allocations(_ sprites: [Sprite]) throws -> Int {
            let frame = FrameDescription(sprites: sprites)
            _ = try Self.plan(frame)
            let measured = try AllocationCounter.count { _ = try Self.plan(frame) }
            return try #require(measured, "this runtime has no allocation hook")
        }
        let few = try allocations(sprites(100, hit: true))
        let many = try allocations(sprites(300, hit: true))
        let none = try allocations(sprites(300, hit: false))
        #expect(many == few, "\(many) for 300 hit sprites, \(few) for 100")
        // The one array of entries, reserved once.
        #expect(many - none == 1, "\(many) with hits, \(none) without")
        print("PERF pick.plan_allocations_300_hit_sprites \(many - few) allocations count")
        print("PERF pick.plan_allocations_hits_over_none \(many - none) allocations count")
    }

    /// The source audit of E-PICK-8: in the engine, the id pass (`capture(`, a warm-up with `idMap: true`,
    /// `IDColor`) appears only in the offscreen renderer and the Metal back end, and picking imports nothing of a
    /// GPU. Comment lines are not code. Returns the offending `path: line` entries.
    static func idPathAudit(_ files: [String: String]) -> [String] {
        let allowed: Set<String> = [
            "Sources/HearthEngine/OffscreenRenderer.swift", "Sources/HearthEngine/GPU/MetalBackend.swift",
            "Sources/HearthEngine/DrawList.swift",
        ]
        var found = [String]()
        for (path, text) in files.sorted(by: { $0.key < $1.key }) where path.hasPrefix("Sources/HearthEngine/") && path.hasSuffix(".swift") {
            for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let code = line.trimmingCharacters(in: .whitespaces)
                guard !code.hasPrefix("//") else { continue }
                let idPath = code.contains("capture(") || code.contains("idMap: true") || code.contains("IDColor")
                let gpu = path.hasSuffix("/Picking.swift") && (code.hasPrefix("import Metal") || code.contains("MTL"))
                if (idPath && !allowed.contains(path)) || gpu {
                    found.append("\(path):\(number + 1)")
                }
            }
        }
        return found
    }

    static func engineSources() throws -> [String: String] {
        var files = [String: String]()
        for path in Repo.sourceFiles() where path.hasPrefix("Sources/HearthEngine/") && path.hasSuffix(".swift") {
            files[path] = try Repo.read(path)
        }
        return files
    }

    @Test func `E-PICK-8 only the offscreen renderer captures and picking imports no GPU`() throws {
        let files = try Self.engineSources()
        #expect(files["Sources/HearthEngine/Picking.swift"] != nil && files["Sources/HearthEngine/GPU/MetalFrameSubmitter.swift"] != nil)
        #expect(Self.idPathAudit(files) == [])
        // The capture is where the audit allows it, so the audit reads the real tree.
        #expect(files["Sources/HearthEngine/OffscreenRenderer.swift"]?.contains("capture(") == true)
    }

    @Test func `E-PICK-8 control the audit finds an id call placed on the frame path`() throws {
        var files = try Self.engineSources()
        let submitter = "Sources/HearthEngine/GPU/MetalFrameSubmitter.swift"
        files[submitter] = "    // capture( in a comment is no call\n    let captured = try backend.capture(plan, ids: ids, target: target)\n"
        #expect(Self.idPathAudit(files) == ["\(submitter):2"])
        files[submitter] = "let backend = try MetalBackend.warm(device: device, idMap: true)\n"
        #expect(Self.idPathAudit(files) == ["\(submitter):1"])
        files[submitter] = "let ids = IDColor.color(of: 1)\n"
        #expect(Self.idPathAudit(files) == ["\(submitter):1"])
        var picking = try Self.engineSources()
        picking["Sources/HearthEngine/Picking.swift"] = "import Metal\n"
        #expect(Self.idPathAudit(picking) == ["Sources/HearthEngine/Picking.swift:1"])
        picking["Sources/HearthEngine/Picking.swift"] = "let texture: MTLTexture? = nil\n"
        #expect(Self.idPathAudit(picking) == ["Sources/HearthEngine/Picking.swift:1"])
    }
}
