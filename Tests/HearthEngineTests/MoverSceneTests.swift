import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// E-TRACE-2: the conversion of a mover trace to scene files, on traces written by hand and seeded ones.
@Suite struct MoverSceneTests {
    static let target = RenderTarget(width: 640, height: 480)

    static func look(_ index: Int, fill: Quad.Fill) -> MoverLook {
        let side = Float(8 + 4 * index)
        return MoverLook(
            fill: fill, rect: PixelRect(x: -side / 2, y: -side * 1.5, width: side, height: side * 1.5),
            box: SortBox(
                min: GridPoint(i: -0.125 * Double(index + 1), j: -0.25, h: 0),
                max: GridPoint(i: 0.125 * Double(index + 1), j: 0.25, h: 0.5 * Double(index + 1))))
    }

    /// A look per kind of `TraceText.kinds`: a colour, a whole texture, a region and a colour.
    static let looks: [String: MoverLook] = [
        "a": look(0, fill: .color(RGBA8(200, 40, 40))),
        "b": look(1, fill: .texture("sheet-b")),
        "c": look(2, fill: .region("atlas", "walker", .nearest)),
        "d": look(3, fill: .color(RGBA8(40, 40, 200))),
    ]

    static func converter(_ projection: CorpusProjection = .diamond2to1, looks: [String: MoverLook] = looks, band: Int = 0) throws -> MoverScenes {
        MoverScenes(projection: try projection.grid(origin: WorldPoint(x: 320, y: 40)), target: target, looks: looks, band: band)
    }

    /// What the converter refuses `trace` with; `nil` when it converts.
    static func fault(_ scenes: MoverScenes, _ trace: MoverTrace) -> MoverTraceFault? {
        do throws(MoverTraceFault) {
            _ = try scenes.scenes(of: trace)
            return nil
        } catch {
            return error
        }
    }

    @Test func `E-TRACE-2 each frame is one scene of one view named by its tick`() throws {
        let trace = try TraceText.read(TraceText.trace())
        let converter = try Self.converter()
        let scenes = try converter.scenes(of: trace)
        #expect(scenes.count == 2)
        #expect(scenes.map(\.tick) == [10, 11])
        #expect(scenes.map(\.file) == ["tick-10.json", "tick-11.json"])
        for scene in scenes {
            #expect(scene.scene.layers.isEmpty)
            #expect(scene.scene.views.count == 1)
            let view = try #require(scene.scene.views.first)
            #expect(view.name == "tick-\(scene.tick)")
            #expect(view.target == Self.target)
            #expect(view.frame.projection == converter.projection)
            #expect(view.frame.quads.isEmpty)
            #expect(view.frame.tiles.isEmpty)
            #expect(view.frame.camera == nil)
            // The bytes are the scene.
            #expect(try SceneFile(data: scene.data) == scene.scene)
        }
        #expect(scenes.map { $0.scene.views[0].frame.sprites.count } == [2, 2])
        // The frames are the scenes' frames.
        #expect(try converter.frames(of: trace) == scenes.map { $0.scene.views[0].frame })
    }

    @Test func `E-TRACE-2 a mover is a keyed boxed sprite on its grid point`() throws {
        let trace = try TraceText.read(TraceText.trace())
        let frames = try Self.converter(band: 0).frames(of: trace)
        func sprite(_ kind: String, id: Int, facing: Int, grid: GridPoint) throws -> Sprite {
            let look = try #require(Self.looks[kind])
            return Sprite(
                rect: look.rect, layers: [SpriteLayer(fill: look.fill, pose: .cell(column: 0, count: 1, row: facing, rows: 8))],
                order: SpriteOrder(band: 0, depth: nil, id: id, part: 0), grid: grid, box: look.box)
        }
        // [5, 2, 780000, 244000, 120000, 0] on 60000 units per tile: column 13, level 2; the unit cell's centre
        // is half a tile along each axis.
        let first = frames[0].sprites[0]
        #expect(first.grid == GridPoint(i: 13.5, j: 244_000.0 / 60_000.0 + 0.5, h: 2))
        #expect(first.order == SpriteOrder(band: 0, depth: nil, id: 5, part: 0))
        #expect(first.box == Self.looks["c"]?.box)
        #expect(first.rect == Self.looks["c"]?.rect)
        #expect(first.stack == [.layer(SpriteLayer(fill: .region("atlas", "walker", .nearest), pose: .cell(column: 0, count: 1, row: 0, rows: 8)))])
        // Every mover, in the order given. A mover half a tile west of column 0 stands on the tile's edge; a
        // height on a ramp is a fraction of a level.
        #expect(frames[0].sprites == [
            try sprite("c", id: 5, facing: 0, grid: GridPoint(i: 13.5, j: 244_000.0 / 60_000.0 + 0.5, h: 2)),
            try sprite("a", id: 6, facing: 7, grid: GridPoint(i: 0, j: 0.5, h: 1.5)),
        ])
        #expect(frames[1].sprites == [
            try sprite("a", id: 6, facing: 7, grid: GridPoint(i: -29_999.0 / 60_000.0 + 0.5, j: 0.5, h: 1.5)),
            try sprite("b", id: 9, facing: 3, grid: GridPoint(i: 1.5, j: 2.5, h: 0)),
        ])
        // What the trace does not hold is the sprite's default.
        for sprite in frames.flatMap(\.sprites) {
            #expect(sprite.inserts.isEmpty)
            #expect(sprite.tint == .white)
            #expect(sprite.alpha == 1)
            #expect(sprite.mode == .plain)
            #expect(sprite.canvas == nil)
            #expect(sprite.mirrorAxis == nil)
            #expect(sprite.space == .world)
            #expect(sprite.hit == nil)
        }
    }

    @Test func `E-TRACE-2 a cell centre is the middle of the engine tile of that column and row`() throws {
        let units = 60000
        for projection in CorpusProjection.allCases {
            let converter = try Self.converter(projection)
            let grid = converter.projection
            for (column, row) in [(0, 0), (13, 4), (27, 27), (-3, 5)] {
                let trace = try TraceText.read(TraceText.one([
                    [1, 0, column * units, row * units, 0, 0],
                    [2, 0, column * units + units / 2, row * units, 0, 0],
                    [3, 0, column * units, row * units - units / 2, 0, 0],
                    [4, 0, column * units, row * units, units + units / 4, 0],
                ]))
                let movers = trace.frames[0].movers
                let outline = grid.tileOutline(LatticePoint(i: column, j: row))
                func close(_ a: WorldPoint, _ b: WorldPoint) -> Bool { abs(a.x - b.x) < 1e-9 && abs(a.y - b.y) < 1e-9 }
                func middle(_ points: [WorldPoint]) -> WorldPoint {
                    WorldPoint(x: points.map(\.x).reduce(0, +) / Double(points.count), y: points.map(\.y).reduce(0, +) / Double(points.count))
                }
                // The cell's centre is the middle of the tile's four vertices.
                let centre = converter.gridPoint(of: movers[0], in: trace)
                #expect(centre == GridPoint(i: Double(column) + 0.5, j: Double(row) + 0.5, h: 0))
                #expect(close(grid.worldPoint(of: centre), middle(outline)), "\(projection) \(column) \(row)")
                // Half a tile east is the middle of the edge to the next column: outline vertices (1, 0), (1, 1).
                let east = converter.gridPoint(of: movers[1], in: trace)
                #expect(close(grid.worldPoint(of: east), middle([outline[1], outline[2]])))
                // Half a tile north is the middle of the edge to the row before: vertices (0, 0), (1, 0).
                let north = converter.gridPoint(of: movers[2], in: trace)
                #expect(close(grid.worldPoint(of: north), middle([outline[0], outline[1]])))
                // A level and a quarter up is that far along the projection's height vector.
                let raised = converter.gridPoint(of: movers[3], in: trace)
                #expect(raised == GridPoint(i: centre.i, j: centre.j, h: 1.25))
                let ground = grid.worldPoint(of: centre)
                #expect(close(grid.worldPoint(of: raised), WorldPoint(x: ground.x + 1.25 * grid.k.x, y: ground.y + 1.25 * grid.k.y)))
            }
        }
    }

    @Test func `E-TRACE-2 the same trace and table give byte-identical scenes`() throws {
        let trace = try TraceText.read(TraceText.trace())
        let first = try Self.converter().scenes(of: trace)
        let second = try Self.converter().scenes(of: trace)
        #expect(first.map(\.data) == second.map(\.data))
        #expect(first == second)
        // The table built in another order is the same table.
        var reversed = [String: MoverLook](minimumCapacity: 64)
        for (kind, look) in Self.looks.sorted(by: { $0.key > $1.key }) {
            reversed[kind] = look
        }
        #expect(try Self.converter(looks: reversed).scenes(of: trace).map(\.data) == first.map(\.data))
        // The trace read from another spelling of the same content is the same trace.
        let again = try TraceText.read(TraceText.trace().replacingOccurrences(of: ",", with: " ,\n "))
        #expect(try Self.converter().scenes(of: again).map(\.data) == first.map(\.data))
        // Each scene is in the scene file's one spelling.
        for scene in first {
            #expect(try SceneFile(data: scene.data).encoded() == scene.data)
            #expect(try scene.scene.encoded() == scene.data)
        }
    }

    @Test func `E-TRACE-2 a mover moved by one unit changes its scene and no other`() throws {
        let trace = try TraceText.read(TraceText.trace())
        var frames = TraceText.frames
        frames[1].movers[1][2] += 1
        let moved = try TraceText.read(TraceText.trace(frames: frames))
        let before = try Self.converter().scenes(of: trace)
        let after = try Self.converter().scenes(of: moved)
        #expect(before[0].data == after[0].data)
        #expect(before[1].data != after[1].data)
        // A facing, a height, a kind and an id each change the bytes too.
        for field in [0, 1, 3, 4, 5] {
            var changed = TraceText.frames
            // Id 6 is the frame's other mover: the id moves past it.
            changed[0].movers[0][field] += field == 0 ? 100 : 1
            let other = try Self.converter().scenes(of: try TraceText.read(TraceText.trace(frames: changed)))
            #expect(other[0].data != before[0].data, "field \(field)")
            #expect(other[1].data == before[1].data, "field \(field)")
        }
        // And so does the converter's own side: the projection, the target, a look.
        #expect(try Self.converter(.orthogonal).scenes(of: trace)[0].data != before[0].data)
        var looks = Self.looks
        looks["c"]?.box.max.h += 1
        #expect(try Self.converter(looks: looks).scenes(of: trace)[0].data != before[0].data)
        // Kind c is in the first frame only.
        #expect(try Self.converter(looks: looks).scenes(of: trace)[1].data == before[1].data)
    }

    @Test func `E-TRACE-2 a converted frame plans and draws every mover on each test projection`() throws {
        // 24 movers of two kinds over a 6 x 4 block of cells, two of them on one point.
        var rows = [TraceText.Row]()
        for index in 0..<24 {
            rows.append([100 + index, index % 2 == 0 ? 0 : 3, (index % 6) * 60000, (index / 6) * 60000 + 20000, (index % 3) * 30000, index % 8])
        }
        rows.append([99, 0, 0, 20000, 0, 4])
        let trace = try TraceText.read(TraceText.one(rows))
        for projection in CorpusProjection.allCases {
            let frame = try #require(try Self.converter(projection).frames(of: trace).first)
            let list = try DrawList(frame: frame, target: Self.target, textures: .described())
            #expect(list.drawables.count == 25)
            #expect(list.draws.count == 25)
            var drawn = Set<Int>()
            for drawable in list.drawables {
                guard case .sprite(let index) = drawable.source else {
                    Issue.record("a drawable that is no sprite")
                    continue
                }
                drawn.insert(index)
                #expect(drawable.layers.count == 1)
                guard case .drawn(_, let substitute) = try #require(drawable.layers.first).outcome else {
                    Issue.record("mover \(index) is not drawn")
                    continue
                }
                #expect(substitute == nil)
                #expect(drawable.box == frame.sprites[index].box)
                #expect(drawable.grid == frame.sprites[index].grid)
            }
            #expect(drawn == Set(0..<25))
        }
        // A look that names a texture plans too, once the caller says what an unknown texture draws.
        let textured = try #require(try Self.converter().frames(of: try TraceText.read(TraceText.trace())).last)
        let list = try DrawList(frame: textured, target: Self.target, options: RenderOptions(missingTexture: .fallback), textures: .described())
        #expect(list.draws.count == 2)
    }

    @Test func `E-TRACE-2 1000 seeded traces decode to the movers they were written from`() throws {
        var generator = SplitMix64(seed: 0x51_7ACE)
        let kinds = ["k0", "k1", "k2", "k3"]
        var looks = [String: MoverLook]()
        for (index, kind) in kinds.enumerated() {
            looks[kind] = Self.look(index, fill: .color(RGBA8(UInt8(40 * index), 90, 200)))
        }
        let converter = try Self.converter(looks: looks, band: 2)
        var movers = 0
        for _ in 0..<1000 {
            let units = [1, 7, 60000, 1 << 20][Int.random(in: 0..<4, using: &generator)]
            let listed = Array(kinds.prefix(Int.random(in: 1...4, using: &generator)))
            let start = Int.random(in: -1000...1_000_000, using: &generator)
            var frames = [(tick: Int, movers: [TraceText.Row])]()
            for offset in 0..<Int.random(in: 1...3, using: &generator) {
                var rows = [TraceText.Row]()
                let first = Int.random(in: -500...500, using: &generator)
                for index in 0..<Int.random(in: 0...6, using: &generator) {
                    rows.append([
                        first + index * 3, Int.random(in: 0..<listed.count, using: &generator),
                        Int.random(in: -(1 << 40)...(1 << 40), using: &generator), Int.random(in: -(1 << 40)...(1 << 40), using: &generator),
                        Int.random(in: 0...(3 * units), using: &generator), Int.random(in: 0..<8, using: &generator),
                    ])
                }
                frames.append((start + offset, rows))
            }
            let trace = try TraceText.read(TraceText.trace(["unitsPerTile": "\(units)"], kinds: listed, frames: frames))
            let scenes = try converter.scenes(of: trace)
            #expect(scenes.count == frames.count)
            for (scene, written) in zip(scenes, frames) {
                #expect(scene.tick == written.tick)
                let sprites = try #require(try SceneFile(data: scene.data).views.first).frame.sprites
                #expect(sprites.count == written.movers.count)
                for (sprite, row) in zip(sprites, written.movers) {
                    movers += 1
                    let look = try #require(looks[listed[row[1]]])
                    #expect(sprite.order == SpriteOrder(band: 2, id: row[0]))
                    #expect(sprite.rect == look.rect)
                    #expect(sprite.box == look.box)
                    #expect(sprite.stack == [.layer(SpriteLayer(fill: look.fill, pose: .cell(column: 0, count: 1, row: row[5], rows: 8)))])
                    let grid = try #require(sprite.grid)
                    // The position comes back to the unit it was written in.
                    #expect(((grid.i - 0.5) * Double(units)).rounded() == Double(row[2]))
                    #expect(((grid.j - 0.5) * Double(units)).rounded() == Double(row[3]))
                    #expect((grid.h * Double(units)).rounded() == Double(row[4]))
                    #expect(grid.h >= 0 && grid.h <= 3)
                }
                // Further east is never a lesser `i`, further south never a lesser `j`, higher never a lesser `h`.
                for (a, rowA) in zip(sprites, written.movers) {
                    for (b, rowB) in zip(sprites, written.movers) {
                        let (ga, gb) = (try #require(a.grid), try #require(b.grid))
                        if rowA[2] < rowB[2] { #expect(ga.i <= gb.i) }
                        if rowA[3] < rowB[3] { #expect(ga.j <= gb.j) }
                        if rowA[4] < rowB[4] { #expect(ga.h <= gb.h) }
                    }
                }
            }
        }
        // The generator did write movers: the loop above compared something.
        #expect(movers > 4000)
    }

    @Test func `E-TRACE-2 a kind without a look is refused`() throws {
        let trace = try TraceText.read(TraceText.trace())
        // Kind d is listed and no mover is of it: its look is asked for all the same.
        var looks = Self.looks
        looks["d"] = nil
        #expect(Self.fault(try Self.converter(looks: looks), trace) == .kindWithoutLook("d"))
        // Of several, the first in the trace's list is named.
        looks["b"] = nil
        #expect(Self.fault(try Self.converter(looks: looks), trace) == .kindWithoutLook("b"))
        #expect(Self.fault(try Self.converter(looks: [:]), trace) == .kindWithoutLook("a"))
        #expect(throws: MoverTraceFault.kindWithoutLook("a")) { _ = try Self.converter(looks: [:]).frames(of: trace) }
        // A kind is its id, whole: a look under another spelling is not its look.
        looks = Self.looks
        looks["A"] = looks.removeValue(forKey: "a")
        #expect(Self.fault(try Self.converter(looks: looks), trace) == .kindWithoutLook("a"))
        // A trace that lists no kind needs no look.
        #expect(Self.fault(try Self.converter(looks: [:]), try TraceText.read(TraceText.trace(kinds: [], frames: [(0, [])]))) == nil)
        #expect(Self.fault(try Self.converter(), trace) == nil)
    }

    @Test func `E-TRACE-2 a scene the engine refuses is refused with its tick`() throws {
        let trace = try TraceText.read(TraceText.trace())
        // Kind b is drawn in the second frame only, as its second sprite.
        var looks = Self.looks
        looks["b"]?.rect.x = .infinity
        #expect(
            Self.fault(try Self.converter(looks: looks), trace)
                == .scene(tick: 11, .invalidSceneFile(path: "views[0].frame.sprites[1].rect.x", reason: "not a finite number")))
        looks = Self.looks
        looks["c"]?.box.min.h = .nan
        #expect(
            Self.fault(try Self.converter(looks: looks), trace)
                == .scene(tick: 10, .invalidSceneFile(path: "views[0].frame.sprites[0].box.min.h", reason: "not a finite number")))
        // A target no scene file holds: the first frame is named.
        var converter = try Self.converter()
        converter.target = RenderTarget(width: 0, height: 480)
        guard case .scene(tick: 10, .invalidSceneFile(path: "views[0].target.width", reason: _)) = Self.fault(converter, trace) else {
            Issue.record("\(String(describing: Self.fault(converter, trace)))")
            return
        }
        // The frames themselves are values and are not refused: the refusal is the scene file's.
        #expect(try converter.frames(of: trace).count == 2)
    }

    @Test func `E-TRACE-2 a trace without frames is no scene and a frame without movers an empty one`() throws {
        let converter = try Self.converter()
        #expect(try converter.scenes(of: try TraceText.read(TraceText.trace(frames: []))) == [])
        #expect(try converter.frames(of: try TraceText.read(TraceText.trace(frames: []))) == [])
        let scenes = try converter.scenes(of: try TraceText.read(TraceText.trace(frames: [(4, []), (5, [[1, 0, 0, 0, 0, 0]])])))
        #expect(scenes.map(\.tick) == [4, 5])
        #expect(scenes[0].scene.views[0].frame.sprites.isEmpty)
        #expect(scenes[0].scene.views[0].frame.projection == converter.projection)
        #expect(try SceneFile(data: scenes[0].data) == scenes[0].scene)
        #expect(scenes[1].scene.views[0].frame.sprites.count == 1)
        // A negative tick names its file as it is.
        let early = try converter.scenes(of: try TraceText.read(TraceText.trace(frames: [(-3, [])])))
        #expect(early.map(\.file) == ["tick--3.json"])
        #expect(early[0].scene.views[0].name == "tick--3")
    }

    @Test func `E-TRACE-2 the band and an outline that is not the unit cell are honoured`() throws {
        let trace = try TraceText.read(TraceText.trace())
        for band in [-4, 0, 3] {
            let frames = try Self.converter(band: band).frames(of: trace)
            #expect(frames.flatMap(\.sprites).map { $0.order?.band } == [band, band, band, band])
        }
        // The centre of a tile is the mean of its outline's vertices, whatever the outline.
        let outlines: [(outline: [LatticePoint], i: Double, j: Double)] = [
            (GridProjection.parallelogram, 0.5, 0.5),
            ([LatticePoint(i: 0, j: 0), LatticePoint(i: 2, j: 0), LatticePoint(i: 2, j: 4), LatticePoint(i: 0, j: 4)], 1, 2),
            ([LatticePoint(i: -1, j: -1), LatticePoint(i: 0, j: -1), LatticePoint(i: 0, j: 0), LatticePoint(i: -1, j: 0)], -0.5, -0.5),
            ([LatticePoint(i: 0, j: 0), LatticePoint(i: 3, j: 0), LatticePoint(i: 0, j: 6)], 1, 2),
            ([LatticePoint(i: Int.max, j: Int.min), LatticePoint(i: Int.max, j: Int.min), LatticePoint(i: Int.max, j: Int.min)], Double(Int.max), Double(Int.min)),
        ]
        for (outline, i, j) in outlines {
            let projection = try GridProjection(i: WorldVector(x: 32, y: 16), j: WorldVector(x: -32, y: 16), outline: outline)
            let converter = MoverScenes(projection: projection, target: Self.target, looks: Self.looks)
            let sprite = try #require(try converter.frames(of: trace).first?.sprites.first)
            #expect(sprite.grid == GridPoint(i: 13 + i, j: 244_000.0 / 60_000.0 + j, h: 2))
        }
    }

    @Test func `E-TRACE-2 coordinates at the ends of Int stay finite`() throws {
        let text = TraceText.one([[Int.max, 0, Int.max, Int.min, Int.max, 0], [Int.min, 0, Int.min, Int.max, Int.min, 7]], ["unitsPerTile": "1"])
        let trace = try TraceText.read(text)
        let converter = try Self.converter()
        let scene = try #require(try converter.scenes(of: trace).first)
        let sprites = scene.scene.views[0].frame.sprites
        #expect(sprites.map { $0.order?.id } == [Int.max, Int.min])
        for sprite in sprites {
            let grid = try #require(sprite.grid)
            #expect(grid.i.isFinite && grid.j.isFinite && grid.h.isFinite)
        }
        #expect(sprites[0].grid == GridPoint(i: Double(Int.max) + 0.5, j: Double(Int.min) + 0.5, h: Double(Int.max)))
        #expect(try SceneFile(data: scene.data) == scene.scene)
        // The greatest tile size: every coordinate is a fraction of one tile.
        let wide = try TraceText.read(TraceText.one([[1, 0, Int.max, Int.min, Int.max, 0]], ["unitsPerTile": "\(Int.max)"]))
        #expect(try converter.frames(of: wide).first?.sprites.first?.grid == GridPoint(i: 1.5, j: -0.5, h: 1))
    }

    @Test func `E-TRACE-2 a look the table holds for no kind is ignored`() throws {
        let trace = try TraceText.read(TraceText.trace())
        var looks = Self.looks
        looks["zz"] = Self.look(9, fill: .color(.white))
        looks[""] = Self.look(7, fill: .texture("nothing"))
        #expect(try Self.converter(looks: looks).scenes(of: trace) == (try Self.converter().scenes(of: trace)))
    }
}
