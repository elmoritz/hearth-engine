#if DEBUG
import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// E-DBG-1, -2 and -3 on the frame plan, with no device: a debug shape is one colour instance per stroke segment,
/// its width in view points about the segment, drawn after everything else the frame holds; a frame without one
/// plans what it planned; the wireframe of a box and of a hit is the description's numbers through the projection
/// and the sprite's map. Debug builds only, as the shapes are.
@Suite struct DebugPlanTests {
    static let target = RenderTarget(width: 256, height: 256)
    static let colour = RGBA8(250, 40, 200)
    static let glass = RGBA8(40, 220, 250, 128).premultiplied()

    static func plan(
        _ frame: FrameDescription, options: RenderOptions = RenderOptions(), recording: Bool = false
    ) throws(EngineError) -> FramePlan {
        try FramePlan(frame: frame, target: target, options: options, table: BarPlanTests.table, recording: recording)
    }

    static func failure(_ frame: FrameDescription) -> EngineError? {
        do throws(EngineError) {
            _ = try plan(frame)
            return nil
        } catch {
            return error
        }
    }

    static func frame(_ shapes: [DebugShape], camera: Camera? = nil) -> FrameDescription {
        var frame = FrameDescription(camera: camera)
        frame.debugShapes = shapes
        return frame
    }

    static func point(_ x: Double, _ y: Double) -> WorldPoint { WorldPoint(x: x, y: y) }

    /// The middle of a stroke's start: the segment's first end, as the plan placed it.
    static func start(_ place: FramePlan.Placement) -> SIMD2<Double> {
        SIMD2(Double(place.topLeft.x + place.bottomLeft.x) / 2, Double(place.topLeft.y + place.bottomLeft.y) / 2)
    }

    static func end(_ place: FramePlan.Placement) -> SIMD2<Double> {
        SIMD2(Double(place.topRight.x + place.bottomRight.x) / 2, Double(place.topRight.y + place.bottomRight.y) / 2)
    }

    static func distance(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot()
    }

    // MARK: E-DBG-1

    @Test func `E-DBG-1 a segment is one quad its width wide about the line, in target pixels`() throws {
        // At zoom 3 and @2x a 1.5 pt line is 3 pixels wide: the width is view points, never world units.
        let camera = try Camera(scale: 3, translation: ViewPoint(x: 0.25, y: 0.5), pixelsPerPoint: 2)
        let plan = try Self.plan(Self.frame([.line(from: Self.point(10, 10), to: Self.point(20, 10), color: Self.colour, width: 1.5)], camera: camera))
        #expect(plan.draws == [FramePlan.Draw(source: .color(Self.colour), blend: .premultipliedOver, shading: .identity)])
        let place = plan.places[0]
        #expect(place.topLeft == SIMD2(60.5, 62.5) && place.topRight == SIMD2(120.5, 62.5))
        #expect(place.bottomLeft == SIMD2(60.5, 59.5) && place.bottomRight == SIMD2(120.5, 59.5) && !place.boxed && place.depth == nil)
        // Without a camera the world is target pixels and a point is a pixel.
        let bare = try Self.plan(Self.frame([.line(from: Self.point(4, 10.5), to: Self.point(12, 10.5), color: Self.colour)]))
        #expect(bare.places[0].topLeft == SIMD2(4, 11) && bare.places[0].bottomRight == SIMD2(12, 10))
        // Any segment: its ends are the middles of the quad's short sides, the sides are the width apart and
        // normal to the segment, under any camera.
        var random = SplitMix64(seed: 0x0E12_0001)
        for seed in 0..<1000 {
            let scale = Double.random(in: 0.25...4, using: &random), display = [1.0, 2, 3][seed % 3]
            let camera = try Camera(
                scale: scale, translation: ViewPoint(x: Double.random(in: -20...20, using: &random), y: Double.random(in: -20...20, using: &random)),
                pixelsPerPoint: display)
            let (a, b) = (Self.point(Double.random(in: -40...80, using: &random), Double.random(in: -40...80, using: &random)),
                          Self.point(Double.random(in: -40...80, using: &random), Double.random(in: -40...80, using: &random)))
            let width = Double.random(in: 0.5...6, using: &random)
            let place = try #require(try Self.plan(Self.frame([.line(from: a, to: b, color: Self.colour, width: width)], camera: camera)).places.first)
            let (pa, pb) = (camera.pixel(of: a), camera.pixel(of: b))
            #expect(Self.distance(Self.start(place), SIMD2(pa.x, pa.y)) < 1e-3 && Self.distance(Self.end(place), SIMD2(pb.x, pb.y)) < 1e-3, "seed \(seed)")
            let side = SIMD2(Double(place.topLeft.x - place.bottomLeft.x), Double(place.topLeft.y - place.bottomLeft.y))
            let along = SIMD2(pb.x - pa.x, pb.y - pa.y)
            let length = (side.x * side.x + side.y * side.y).squareRoot()
            #expect(abs(length - width * display) < 1e-3, "seed \(seed): \(length)")
            #expect(abs(side.x * along.x + side.y * along.y) / Swift.max(1, (along.x * along.x + along.y * along.y).squareRoot()) < 2e-3, "seed \(seed)")
        }
    }

    @Test func `E-DBG-1 an outlined diamond and rectangle are four segments and a filled rect one quad`() throws {
        let plan = try Self.plan(Self.frame([
            .diamond(center: Self.point(40, 30), size: WorldVector(x: 20, y: -12), color: Self.colour, width: 2),
            .rect(WorldRect(minX: 70, minY: 50, maxX: 60, maxY: 40), color: Self.glass),
            .rect(WorldRect(x: 10, y: 60, width: 8, height: 5), filled: true, color: Self.glass),
        ]), recording: true)
        #expect(plan.draws.count == 9 && plan.trace?.debugShapes == [0..<4, 4..<8, 8..<9])
        // The diamond from its top vertex clockwise, a negative extent the same diamond.
        let vertices: [SIMD2<Double>] = [SIMD2(40, 24), SIMD2(50, 30), SIMD2(40, 36), SIMD2(30, 30)]
        for edge in 0..<4 {
            #expect(Self.distance(Self.start(plan.places[edge]), vertices[edge]) <= 1e-4 && Self.distance(Self.end(plan.places[edge]), vertices[(edge + 1) % 4]) <= 1e-4, "edge \(edge)")
        }
        // The rectangle the right way round, its edges centred on its sides.
        let corners: [SIMD2<Double>] = [SIMD2(60, 40), SIMD2(70, 40), SIMD2(70, 50), SIMD2(60, 50)]
        for edge in 0..<4 {
            #expect(Self.start(plan.places[4 + edge]) == corners[edge] && Self.end(plan.places[4 + edge]) == corners[(edge + 1) % 4], "side \(edge)")
        }
        #expect(plan.places[4].topLeft == SIMD2(60, 40.5) && plan.places[4].bottomLeft == SIMD2(60, 39.5))
        let filled = plan.places[8]
        #expect(filled.topLeft == SIMD2(10, 60) && filled.topRight == SIMD2(18, 60) && filled.bottomLeft == SIMD2(10, 65) && filled.bottomRight == SIMD2(18, 65))
        #expect(plan.draws.allSatisfy { $0.blend == .premultipliedOver && $0.shading == .identity })
        #expect(plan.draws[8].source == .color(Self.glass) && plan.batches == [FramePlan.Batch(draws: 0..<9, blend: .premultipliedOver, textures: [])])
    }

    @Test func `E-DBG-1 debug shapes are the last draws, after screen sprites and bars`() throws {
        var frame = try BarPlanTests.busy()
        frame.bars = [BarPlanTests.bar(fraction: 0.3)]
        let plain = try Self.plan(frame, recording: true)
        frame.debugShapes = [
            .line(from: Self.point(0, 0), to: Self.point(30, 20), color: Self.colour),
            .rect(WorldRect(x: 2, y: 2, width: 4, height: 4), filled: true, color: Self.glass, space: .screen),
        ]
        let plan = try Self.plan(frame, recording: true)
        let count = plain.draws.count
        #expect(plan.draws.count == count + 2 && plan.trace?.debugShapes == [count..<count + 1, count + 1..<count + 2])
        // Everything before is the plan without them: the screen sprite and the bar come first.
        #expect(Array(plan.draws.prefix(count)) == plain.draws && Array(plan.places.prefix(count)) == plain.places)
        let last = try #require(plan.sprites.map(\.draws.upperBound).max())
        #expect(last <= count && plan.trace?.bars == plain.trace?.bars)
        #expect(plan.draws[count] == FramePlan.Draw(source: .color(Self.colour), blend: .premultipliedOver))
        // They join the frame's last batch: no more draws than without them.
        #expect(plan.batches.count == plain.batches.count && plan.batches.last?.draws.upperBound == count + 2)
        #expect(plan.picking == plain.picking && plan.stats == plain.stats)
    }

    @Test func `E-DBG-1 debug shapes ride the nearest depth on a frame that plans sprite depth`() throws {
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 96, y: 16))
        let tiles = [Tile(at: LatticePoint(i: 0, j: 0), fill: .color(.blue), level: 1), Tile(at: LatticePoint(i: 1, j: 0), fill: .color(.red))]
        var sprite = BarPlanTests.sprite(0, -8, order: SpriteOrder(id: 1))
        sprite.grid = GridPoint(i: 1, j: 0)
        var frame = FrameDescription(sprites: [sprite], projection: projection, tiles: tiles)
        frame.debugShapes = [.line(from: Self.point(0, 0), to: Self.point(30, 20), color: Self.colour)]
        let plan = try Self.plan(frame)
        let start = try #require(plan.spriteDepthStart)
        #expect(plan.spriteDepths.count == plan.draws.count - start && plan.spriteDepths.last == .nearest)
        #expect(plan.draws.last?.fragmentDepth == true && plan.instanceBytes == plan.spriteDepthOffset + plan.spriteDepths.count * MemoryLayout<FramePlan.SpriteDepth>.stride)
    }

    @Test func `E-DBG-1 a shape with a number that is not finite is refused by name`() {
        let nan = Double.nan, inf = Double.infinity
        let cases: [(DebugShape, String)] = [
            (.line(from: Self.point(nan, 0), to: Self.point(1, 1), color: Self.colour), "line.from.x"),
            (.line(from: Self.point(0, inf), to: Self.point(1, 1), color: Self.colour), "line.from.y"),
            (.line(from: Self.point(0, 0), to: Self.point(-inf, 1), color: Self.colour), "line.to.x"),
            (.line(from: Self.point(0, 0), to: Self.point(1, nan), color: Self.colour), "line.to.y"),
            (.diamond(center: Self.point(nan, 0), size: WorldVector(x: 1, y: 1), color: Self.colour), "diamond.center.x"),
            (.diamond(center: Self.point(0, nan), size: WorldVector(x: 1, y: 1), color: Self.colour), "diamond.center.y"),
            (.diamond(center: Self.point(0, 0), size: WorldVector(x: inf, y: 1), color: Self.colour), "diamond.size.x"),
            (.diamond(center: Self.point(0, 0), size: WorldVector(x: 1, y: nan), color: Self.colour), "diamond.size.y"),
            (.ellipse(in: WorldRect(minX: nan, minY: 0, maxX: 1, maxY: 1), color: Self.colour), "ellipse.minX"),
            (.ellipse(in: WorldRect(minX: 0, minY: nan, maxX: 1, maxY: 1), color: Self.colour), "ellipse.minY"),
            (.rect(WorldRect(minX: 0, minY: 0, maxX: inf, maxY: 1), color: Self.colour), "rect.maxX"),
            (.rect(WorldRect(minX: 0, minY: 0, maxX: 1, maxY: nan), filled: true, color: Self.colour), "rect.maxY"),
            (.line(from: Self.point(0, 0), to: Self.point(1, 1), color: Self.colour, width: nan), "width"),
            (.rect(WorldRect(x: 0, y: 0, width: 1, height: 1), color: Self.colour, width: inf), "width"),
            // Finite numbers past a Float: a segment, a filled rectangle, an ellipse, a segment longer than a Double.
            (.line(from: Self.point(0, 0), to: Self.point(1e39, 0), color: Self.colour), "position"),
            (.rect(WorldRect(x: 0, y: 0, width: 1e39, height: 1), filled: true, color: Self.colour), "position"),
            (.ellipse(in: WorldRect(x: 0, y: 0, width: 1e40, height: 1e40), color: Self.colour), "position"),
            (.line(from: Self.point(-1e308, 0), to: Self.point(1e308, 0), color: Self.colour), "position"),
        ]
        for (shape, reason) in cases {
            // The shape is named by its place, after a good one.
            let good = DebugShape.line(from: Self.point(0, 0), to: Self.point(4, 4), color: Self.colour)
            #expect(Self.failure(Self.frame([good, shape])) == .invalidDebugShape(index: 1, reason: reason), "\(reason)")
        }
        #expect(EngineError.invalidDebugShape(index: 2, reason: "width").description == "debug shape 2: its width is not finite")
        #expect(EngineError.invalidDebugShape(index: 0, reason: "position").description == "debug shape 0 is drawn at a position that is not finite")
        // The camera takes a finite point past a Float.
        let far = Self.frame([.line(from: Self.point(0, 0), to: Self.point(1e36, 0), color: Self.colour)], camera: try? Camera(scale: 1e4))
        #expect(Self.failure(far) == .invalidDebugShape(index: 0, reason: "position"))
        // A faulty sprite is named before a faulty debug shape: the shapes are checked last.
        var bad = BarPlanTests.sprite(0, 0)
        bad.alpha = .nan
        var both = Self.frame([cases[0].0])
        both.sprites = [bad]
        #expect(Self.failure(both) == .invalidSprite(index: 0, .valueNotFinite("alpha")))
    }

    @Test func `E-DBG-1 a shape without area draws nothing`() throws {
        let shapes: [DebugShape] = [
            .line(from: Self.point(5, 5), to: Self.point(5, 5), color: Self.colour),
            .line(from: Self.point(0, 0), to: Self.point(9, 0), color: Self.colour, width: 0),
            .line(from: Self.point(0, 0), to: Self.point(9, 0), color: Self.colour, width: -2),
            .rect(WorldRect(x: 3, y: 3, width: 0, height: 5), filled: true, color: Self.colour),
            .rect(WorldRect(x: 3, y: 3, width: 5, height: 0), filled: true, color: Self.colour),
            .ellipse(in: WorldRect(x: 3, y: 3, width: 0, height: 5), color: Self.colour),
            .ellipse(in: WorldRect(x: 3, y: 3, width: 5, height: 0), color: Self.colour),
            .diamond(center: Self.point(3, 3), size: WorldVector(x: 0, y: 0), color: Self.colour),
        ]
        let plan = try Self.plan(Self.frame(shapes), recording: true)
        #expect(plan.draws.isEmpty && plan.batches.isEmpty && plan.trace?.debugShapes == Array(repeating: 0..<0, count: shapes.count))
        // An outlined rectangle without height is its two sides, each a segment.
        let flat = try Self.plan(Self.frame([.rect(WorldRect(x: 3, y: 3, width: 0, height: 5), color: Self.colour)]))
        #expect(flat.draws.count == 2)
    }

    @Test func `E-DBG-1 screen space is view points times the display scale and no camera is target pixels`() throws {
        let camera = try Camera(scale: 2.5, translation: ViewPoint(x: 7, y: 3), pixelsPerPoint: 2)
        let line = { (space: Sprite.Space) in DebugShape.line(from: Self.point(10, 20), to: Self.point(30, 20), color: Self.colour, space: space) }
        let screen = try Self.plan(Self.frame([line(.screen)], camera: camera)).places[0]
        #expect(Self.start(screen) == SIMD2(20, 40) && Self.end(screen) == SIMD2(60, 40) && screen.topLeft.y - screen.bottomLeft.y == 2)
        let world = try Self.plan(Self.frame([line(.world)], camera: camera)).places[0]
        #expect(Self.start(world) == SIMD2(64, 106) && Self.end(world) == SIMD2(164, 106) && world.topLeft.y - world.bottomLeft.y == 2)
        for space in Sprite.Space.allCases {
            let bare = try Self.plan(Self.frame([line(space)])).places[0]
            #expect(Self.start(bare) == SIMD2(10, 20) && Self.end(bare) == SIMD2(30, 20), "\(space)")
        }
        // An ellipse in screen space is scaled by the display alone.
        let ellipse = try Self.plan(Self.frame([.ellipse(in: WorldRect(x: 0, y: 0, width: 20, height: 10), color: Self.colour, space: .screen)], camera: camera))
        #expect(Self.distance(Self.start(ellipse.places[0]), SIMD2(40, 10)) <= 1e-4)
    }

    @Test func `E-DBG-1 a frame without debug shapes plans what it planned`() throws {
        let bare = try BarPlanTests.busy()
        var empty = bare
        empty.debugShapes = []
        #expect(empty == bare)
        let plain = try Self.plan(bare, recording: true), again = try Self.plan(empty, recording: true)
        #expect(LayerPlanTests.same(plain, again) && plain.trace == again.trace && plain.picking == again.picking)
        #expect(plain.trace?.debugShapes == [] && plain.instances == again.instances)
        // A frame with them is another value, and the draw list knows it.
        var with = bare
        with.debugShapes = [.line(from: Self.point(0, 0), to: Self.point(3, 3), color: Self.colour)]
        let listed = DrawList(plan: try Self.plan(with, recording: true), frame: with).drawables.count
        #expect(with != bare && listed == DrawList(plan: plain, frame: bare).drawables.count + 1)
    }

    @Test func `E-DBG-1 the draw list names each shape and picking ignores it`() throws {
        var frame = FrameDescription(sprites: [BarPlanTests.sprite(0, 0, space: .screen), BarPlanTests.sprite(8, 0)], bars: [BarPlanTests.bar(fraction: 0.3)])
        frame.sprites[1].hit = Hit(id: PickID(7))
        frame.debugShapes = [
            .diamond(center: Self.point(20, 20), size: WorldVector(x: 10, y: 6), color: Self.colour),
            .line(from: Self.point(1, 1), to: Self.point(1, 1), color: Self.glass),
            .line(from: Self.point(30, 2), to: Self.point(10, 8), color: Self.glass, space: .screen),
        ]
        let plan = try Self.plan(frame, recording: true)
        let list = DrawList(plan: plan, frame: frame)
        #expect(list.drawables.map(\.source) == [.sprite(1), .sprite(0), .bar(0), .debug(0), .debug(1), .debug(2)])
        // The draws: the world sprite, the bar, the screen sprite, the diamond's four and the line's one.
        #expect(list.mapIDs == [1, 3, 2, 4, 4, 4, 4, 6])
        let diamond = list.drawables[3], empty = list.drawables[4], line = list.drawables[5]
        let drawn: [DrawList.Outcome] = (3..<7).map { (draw: Int) -> DrawList.Outcome in .drawn(draw: draw, substitute: nil) }
        #expect(diamond.layers.map(\.outcome) == drawn)
        #expect(diamond.layers.allSatisfy { $0.fill == .color(Self.colour) })
        #expect(diamond.rect == PixelRect(x: 15, y: 17, width: 10, height: 6) && diamond.hit == nil && diamond.grid == nil && diamond.space == .world)
        #expect(empty.layers.map(\.outcome) == [.absent(.noArea)] && empty.rect == PixelRect(x: 1, y: 1, width: 0, height: 0))
        #expect(line.rect == PixelRect(x: 10, y: 2, width: 20, height: 6) && line.space == .screen && line.layers.count == 1)
        #expect(list.draws[7].color == Self.glass && list.draws[7].blend == .premultipliedOver)
        // Picking has the sprite's hit and nothing of the shapes.
        var bare = frame
        bare.debugShapes = []
        #expect(plan.picking == (try Self.plan(bare)).picking && plan.picking.entries.count == 1)
        let report = IntendedReport(list, target: Self.target)
        #expect(report.drawables.map(\.id) == ["sprite:1", "sprite:0", "bar:0", "debug:0", "debug:1", "debug:2"])
        #expect(report.drawables[4].culledReason == .noArea && report.drawables[3].culledReason == nil)
        // The name is the list's own and no layer tile's; no report reads one back, since no scene file holds one.
        #expect(ReportID(.debug(2)) == .debug(2) && ReportID(.debug(2)).layerTile == nil && ReportID("debug:2") == nil)
        let ellipse = DebugShape.ellipse(in: WorldRect(minX: 9, minY: 4, maxX: 3, maxY: 1), color: Self.colour)
        #expect(DrawList.bounds(of: ellipse) == PixelRect(x: 3, y: 1, width: 6, height: 3))
        #expect(DrawList.bounds(of: .rect(WorldRect(x: 1, y: 2, width: 3, height: 4), color: Self.colour)) == PixelRect(x: 1, y: 2, width: 3, height: 4))
    }

    @Test func `E-DBG-1 a scene file refuses a frame with debug shapes`() throws {
        var frame = FrameDescription(sprites: [BarPlanTests.sprite(0, 0)])
        let held = SceneFile(views: [SceneView(name: "main", target: Self.target, frame: frame)])
        #expect(try SceneFile(data: try held.encoded()) == held)
        frame.debugShapes = [.line(from: Self.point(0, 0), to: Self.point(3, 3), color: Self.colour)]
        let scene = SceneFile(views: [SceneView(name: "main", target: Self.target, frame: FrameDescription()), SceneView(name: "debug", target: Self.target, frame: frame)])
        #expect(throws: EngineError.invalidSceneFile(path: "views[1].frame.debugShapes", reason: "a scene file holds no debug shapes")) {
            try scene.encoded()
        }
    }

    // MARK: E-DBG-2

    /// The box of the catalogue's row: footprint 2 by 1 and height 1.5, standing on (1, 2) at height 0.5.
    static let box = SortBox(min: GridPoint(i: 0, j: 0, h: 0), max: GridPoint(i: 2, j: 1, h: 1.5))
    static let stand = GridPoint(i: 1, j: 2, h: 0.5)
    static let origin = WorldPoint(x: 120, y: 40)

    static func boxed(_ projection: CorpusProjection) throws -> FrameDescription {
        var sprite = BarPlanTests.sprite(-4, -8, order: SpriteOrder(id: 1))
        sprite.grid = stand
        sprite.box = box
        return FrameDescription(sprites: [sprite], projection: try projection.grid(origin: origin))
    }

    /// Corner (`i`, `j`, `h`) of the box in target pixels, written out from the projection's integer axes.
    static func corner(_ projection: CorpusProjection, _ i: Double, _ j: Double, _ h: Double) -> SIMD2<Double> {
        let (a, b, k) = (projection.axisI, projection.axisJ, projection.axisK)
        let (ci, cj, ch) = (stand.i + i, stand.j + j, stand.h + h)
        return SIMD2(origin.x + ci * Double(a.x) + cj * Double(b.x) + ch * Double(k.x), origin.y + ci * Double(a.y) + cj * Double(b.y) + ch * Double(k.y))
    }

    /// Whether every one of the 8 corners is an end of some of the plan's strokes, to 1e-4 px, and every end a corner.
    static func ends(_ plan: FramePlan, onCornersOf projection: CorpusProjection) -> Bool {
        var corners = [SIMD2<Double>]()
        for i in [0.0, 2] {
            for j in [0.0, 1] {
                for h in [0.0, 1.5] {
                    corners.append(corner(projection, i, j, h))
                }
            }
        }
        let ends = plan.places.flatMap { [start($0), end($0)] }
        return corners.allSatisfy { c in ends.contains { distance($0, c) <= 1e-4 } } && ends.allSatisfy { e in corners.contains { distance($0, e) <= 1e-4 } }
    }

    @Test func `E-DBG-2 a box's wireframe is its 12 edges through the projection on every test projection`() throws {
        for kind in CorpusProjection.allCases {
            var frame = try Self.boxed(kind)
            let shapes = DebugShapes.wireframe(of: frame, boxes: Self.colour, hits: Self.glass)
            #expect(shapes.count == 12 && shapes.allSatisfy { $0.color == Self.colour && $0.width == 1 && $0.space == .world }, "\(kind)")
            frame.debugShapes = shapes
            let plan = try Self.plan(frame)
            // The sprite's one draw, then one stroke per edge whose two ends are corners of the box.
            #expect(plan.draws.count == 13, "\(kind)")
            var strokes = plan
            strokes.places.removeFirst()
            #expect(Self.ends(strokes, onCornersOf: kind), "\(kind)")
            // Every edge joins two corners one axis apart: 4 along i, 4 along j, 4 upright.
            let lengths = strokes.places.map { Self.distance(Self.start($0), Self.end($0)) }
            let (a, b, k) = (kind.axisI, kind.axisJ, kind.axisK)
            let axes = [2 * hypot(Double(a.x), Double(a.y)), hypot(Double(b.x), Double(b.y)), 1.5 * hypot(Double(k.x), Double(k.y))]
            for axis in axes {
                #expect(lengths.filter { abs($0 - axis) < 1e-3 }.count >= 4, "\(kind): \(axis)")
            }
        }
    }

    @Test func `E-DBG-2 control a box without its height misses the corners in the plan`() throws {
        for kind in CorpusProjection.allCases {
            var frame = try Self.boxed(kind)
            frame.debugShapes = DebugShapes.wireframe(of: frame, boxes: Self.colour, hits: Self.glass, width: 1, height: false)
            var plan = try Self.plan(frame)
            plan.places.removeFirst()
            #expect(!Self.ends(plan, onCornersOf: kind), "\(kind)")
        }
    }

    /// A sprite 32 by 24 at (40, 30) on a canvas of 16 by 12, so a canvas pixel is 2 by 2.
    static func hitSprite(_ shape: HitShape, mirror: Float? = nil, space: Sprite.Space = .world) -> Sprite {
        var sprite = Sprite(rect: PixelRect(x: 40, y: 30, width: 32, height: 24), layers: [SpriteLayer(fill: .color(.red))], space: space)
        sprite.canvas = CanvasSize(width: 16, height: 12)
        sprite.mirrorAxis = mirror
        sprite.hit = Hit(id: PickID(3), shape: shape)
        return sprite
    }

    @Test func `E-DBG-2 a hit ellipse's outline is the analytic ellipse through the transform, mirrored`() throws {
        let camera = try Camera(scale: 1.5, translation: ViewPoint(x: 3, y: -2), pixelsPerPoint: 2)
        let shape = HitShape.ellipse(CanvasRect(x: 2, y: 3, width: 8, height: 4))
        for (mirror, centreX) in [(Float?.none, 52.0), (4, 44)] {
            var frame = FrameDescription(sprites: [Self.hitSprite(shape, mirror: mirror)], camera: camera)
            let shapes = DebugShapes.wireframe(of: frame, boxes: Self.glass, hits: Self.colour)
            // The canvas's ellipse at 2 world units a pixel, mirrored about the axis at canvas x 4 (world 48).
            #expect(shapes == [.ellipse(in: WorldRect(minX: centreX - 8, minY: 36, maxX: centreX + 8, maxY: 44), color: Self.colour)])
            frame.debugShapes = shapes
            var plan = try Self.plan(frame)
            plan.places.removeFirst()
            // In the target: the centre through the camera, the radii times scale and display, every end on it.
            let centre = camera.pixel(of: WorldPoint(x: centreX, y: 40))
            let (a, b) = (8 * 3.0, 4 * 3.0)
            let count = DebugShape.segments(radiusX: a, radiusY: b)
            #expect(plan.places.count == count && count == 16)
            for (k, place) in plan.places.enumerated() {
                let angle = 2 * Double.pi * Double(k) / Double(count)
                let expected = SIMD2(centre.x + a * cos(angle), centre.y + b * sin(angle))
                #expect(Self.distance(Self.start(place), expected) <= 1e-4, "mirror \(String(describing: mirror)) point \(k)")
            }
            #expect(Self.distance(Self.end(plan.places[count - 1]), Self.start(plan.places[0])) <= 1e-4)
        }
    }

    @Test func `E-DBG-2 every hit shape becomes its outline in the sprite's space`() throws {
        let rect = CanvasRect(x: 4, y: 2, width: 6, height: 4)
        func outline(_ shape: HitShape, mirror: Float? = nil, space: Sprite.Space = .world) -> [DebugShape] {
            DebugShapes.wireframe(of: FrameDescription(sprites: [Self.hitSprite(shape, mirror: mirror, space: space)]), boxes: Self.glass, hits: Self.colour, width: 2)
        }
        #expect(outline(.canvas) == [.rect(WorldRect(minX: 40, minY: 30, maxX: 72, maxY: 54), color: Self.colour, width: 2)])
        #expect(outline(.rectangle(rect)) == [.rect(WorldRect(minX: 48, minY: 34, maxX: 60, maxY: 42), color: Self.colour, width: 2)])
        #expect(outline(.rectangle(rect), mirror: 8) == [.rect(WorldRect(minX: 52, minY: 34, maxX: 64, maxY: 42), color: Self.colour, width: 2)])
        #expect(outline(.diamond(rect)) == [.diamond(center: WorldPoint(x: 54, y: 38), size: WorldVector(x: 12, y: 8), color: Self.colour, width: 2)])
        #expect(outline(.rectangle(rect), space: .screen) == [.rect(WorldRect(minX: 48, minY: 34, maxX: 60, maxY: 42), color: Self.colour, width: 2, space: .screen)])
        let triangle = [CanvasPoint(x: 0, y: 0), CanvasPoint(x: 4, y: 0), CanvasPoint(x: 0, y: 2)]
        let points = [WorldPoint(x: 40, y: 30), WorldPoint(x: 48, y: 30), WorldPoint(x: 40, y: 34)]
        let edges: [DebugShape] = (0..<3).map { (k: Int) -> DebugShape in
            DebugShape.line(from: points[k], to: points[(k + 1) % 3], color: Self.colour, width: 2)
        }
        #expect(outline(.polygon(triangle)) == edges)
        #expect(outline(.polygon(Array(triangle.prefix(2)))) == [.line(from: points[0], to: points[1], color: Self.colour, width: 2)])
        #expect(outline(.polygon(Array(triangle.prefix(1)))) == [] && outline(.polygon([])) == [])
        // A quad's hit, its canvas its rectangle; a sprite on the grid, moved to its grid point's place.
        var quad = Quad(x: 2, y: 3, width: 10, height: 6, color: .red)
        quad.hit = Hit(id: PickID(1), shape: .rectangle(CanvasRect(x: 1, y: 1, width: 2, height: 2)))
        #expect(DebugShapes.wireframe(of: FrameDescription(quads: [quad]), boxes: Self.glass, hits: Self.colour) == [
            .rect(WorldRect(minX: 3, minY: 4, maxX: 5, maxY: 6), color: Self.colour),
        ])
        var standing = Self.hitSprite(.canvas)
        standing.grid = GridPoint(i: 1, j: 0)
        let projection = try GridProjection.orthogonal(cell: 8, origin: WorldPoint(x: 4, y: 4))
        #expect(DebugShapes.wireframe(of: FrameDescription(sprites: [standing], projection: projection), boxes: Self.glass, hits: Self.colour) == [
            .rect(WorldRect(minX: 52, minY: 34, maxX: 84, maxY: 58), color: Self.colour),
        ])
    }

    @Test func `E-DBG-2 the wireframe skips what it cannot place`() throws {
        // A boxed sprite in a frame without a projection, a sprite without a box, hits without area or placement.
        var boxed = try Self.boxed(.orthogonal)
        boxed.projection = nil
        #expect(DebugShapes.wireframe(of: boxed, boxes: Self.colour, hits: Self.glass) == [])
        var plain = try Self.boxed(.orthogonal)
        plain.sprites[0].box = nil
        #expect(DebugShapes.wireframe(of: plain, boxes: Self.colour, hits: Self.glass) == [])
        var flat = Self.hitSprite(.canvas)
        flat.rect.width = 0
        var tall = Self.hitSprite(.canvas)
        tall.rect.height = -1
        var noCanvas = Self.hitSprite(.canvas)
        noCanvas.canvas = CanvasSize(width: 0, height: 12)
        var lost = Self.hitSprite(.canvas)
        lost.grid = GridPoint(i: 1, j: 1)
        var quad = Quad(x: 0, y: 0, width: 0, height: 4, color: .red)
        quad.hit = Hit(id: PickID(1))
        let frame = FrameDescription(quads: [quad, Quad(x: 0, y: 0, width: 4, height: 4, color: .red)], sprites: [flat, tall, noCanvas, lost, BarPlanTests.sprite(0, 0)])
        #expect(DebugShapes.wireframe(of: frame, boxes: Self.colour, hits: Self.glass) == [])
    }

    // MARK: E-DBG-3

    @Test func `Perf E-DBG-3 500 debug shapes over 200 sprites`() throws {
        func frame(shapes: Int) -> FrameDescription {
            var frame = FrameDescription(sprites: (0..<200).map {
                BarPlanTests.sprite(Float($0 % 20) * 4, Float($0 / 20) * 4, .texture(BarPlanTests.atlas), order: SpriteOrder(depth: Float($0), id: $0))
            })
            frame.debugShapes = (0..<shapes).map { index -> DebugShape in
                let (x, y) = (Double(index % 25) * 8, Double(index / 25) * 8)
                switch index % 5 {
                case 0: return .line(from: Self.point(x, y), to: Self.point(x + 6, y + 3), color: Self.colour)
                case 1: return .diamond(center: Self.point(x + 4, y + 4), size: WorldVector(x: 6, y: 4), color: Self.colour)
                case 2: return .ellipse(in: WorldRect(x: x, y: y, width: 6, height: 4), color: Self.glass)
                case 3: return .rect(WorldRect(x: x, y: y, width: 6, height: 6), color: Self.glass)
                default: return .rect(WorldRect(x: x, y: y, width: 6, height: 6), filled: true, color: Self.glass)
                }
            }
            return frame
        }
        let plan = try Self.plan(frame(shapes: 500), recording: true)
        let spans = try #require(plan.trace?.debugShapes)
        var instances = [Set<Int>](repeating: [], count: 5)
        for (index, span) in spans.enumerated() {
            instances[index % 5].insert(span.count)
        }
        let wanted: [Set<Int>] = [[1], [4], [16], [4], [1]]
        #expect(instances == wanted)
        #expect(plan.draws.count == 200 + 100 * (1 + 4 + 16 + 4 + 1))
        let without = try Self.plan(frame(shapes: 0))
        #expect(plan.batches.count == without.batches.count && without.batches.count == 1)
        func allocations(_ frame: FrameDescription) throws -> Int {
            let measured = try AllocationCounter.count { _ = try Self.plan(frame) }
            return try #require(measured, "this runtime has no allocation hook")
        }
        let (none, many) = (frame(shapes: 0), frame(shapes: 500))
        _ = try allocations(many)
        let small = try allocations(none), large = try allocations(many)
        #expect(large == small, "\(large) for 500 shapes, \(small) for none")
        print("PERF draws.debug_500_shapes \(plan.batches.count - without.batches.count) draws count")
        print("PERF plan.allocations_500_debug_shapes \(large - small) allocations count")
    }

    @Test func `E-DBG-3 an ellipse's segment count is max of 16 and its perimeter over 8, held to the maximum`() throws {
        #expect(DebugShape.segments(radiusX: 1, radiusY: 1) == 16 && DebugShape.segments(radiusX: 20, radiusY: 20) == 16)
        #expect(DebugShape.segments(radiusX: 100, radiusY: 100) == 79)
        // Ramanujan's: an ellipse of radii 120 and 40 has a perimeter of 534.6 pixels.
        #expect(DebugShape.segments(radiusX: 120, radiusY: 40) == 67 && DebugShape.segments(radiusX: 40, radiusY: 120) == 67)
        // The largest target's inscribed circle needs 3217; anything larger is held.
        #expect(DebugShape.segments(radiusX: 4096, radiusY: 4096) == 3217 && DebugShape.segments(radiusX: 5216, radiusY: 5216) == 4096)
        #expect(DebugShape.segments(radiusX: 1e300, radiusY: 1e300) == DebugShape.maximumSegments)
        #expect(DebugShape.segments(radiusX: .infinity, radiusY: 1) == DebugShape.maximumSegments)
        for (a, b) in [(0.0, 1.0), (1, 0), (-1, 1), (.nan, 1), (1, .nan)] {
            #expect(DebugShape.segments(radiusX: a, radiusY: b) == 0, "\(a), \(b)")
        }
        // In the plan: at @2x and zoom 2 a 25-unit circle is 100 pixels in radius; what the plan reserves is what it draws.
        let camera = try Camera(scale: 2, pixelsPerPoint: 2)
        let shape = DebugShape.ellipse(in: WorldRect(x: 0, y: 0, width: 50, height: 50), color: Self.colour)
        #expect(FramePlan.debugDrawCount(of: shape, camera: camera) == 79 && FramePlan.debugDrawCount(of: shape, camera: nil) == 20)
        let plan = try Self.plan(Self.frame([shape], camera: camera))
        #expect(plan.draws.count == 79 && plan.batches.count == 1)
        // Shapes alone are one draw, whatever their number.
        #expect(try Self.plan(Self.frame(Array(repeating: shape, count: 7), camera: camera)).batches.count == 1)
        #expect(FramePlan.debugDrawCount(of: .line(from: .zero, to: .zero, color: Self.colour), camera: nil) == 1)
        #expect(FramePlan.debugDrawCount(of: .rect(WorldRect(x: 0, y: 0, width: 1, height: 1), color: Self.colour), camera: nil) == 4)
        #expect(FramePlan.debugDrawCount(of: .rect(WorldRect(x: 0, y: 0, width: 1, height: 1), filled: true, color: Self.colour), camera: nil) == 1)
        #expect(FramePlan.debugDrawCount(of: .diamond(center: .zero, size: .zero, color: Self.colour), camera: nil) == 4)
    }

    @Test func `E-DBG-3 control one draw per instance raises the draw count`() throws {
        var options = RenderOptions()
        options.controls.instancesPerDraw = 1
        let shapes: [DebugShape] = [
            .line(from: Self.point(0, 0), to: Self.point(9, 9), color: Self.colour),
            .diamond(center: Self.point(20, 20), size: WorldVector(x: 8, y: 8), color: Self.colour),
        ]
        let batched = try Self.plan(Self.frame(shapes)), split = try Self.plan(Self.frame(shapes), options: options)
        #expect(batched.batches.count == 1 && split.batches.count == 5 && split.draws == batched.draws)
    }
}
#endif
