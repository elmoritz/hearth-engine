import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// The grid scenes of the catalogue (HE-106) without a device: what they hold, and that their order is the
/// projection's (E-GRID-5). Their pixels are `GridSceneGPUTests`.
@Suite struct GridSceneTests {
    /// The view depth of a grid point, worked out by hand from the test projections' vectors. On both diamonds
    /// one unit of height is half a tile toward the viewer along each axis (`k = -(i + j) / 2`), so the depth is
    /// `h + (i + j) / 2`; on the orthogonal grid it is half a tile along `j` alone, so `h + j / 2`.
    static func viewDepth(_ point: GridPoint, _ projection: CorpusProjection) -> Float {
        Float(projection == .orthogonal ? point.h + point.j / 2 : point.h + (point.i + point.j) / 2)
    }

    /// The scene's sprites in the order brute force draws them: by band, then by view depth, then by id, the
    /// greater on top.
    static func bruteForceOrder(_ frame: FrameDescription, _ projection: CorpusProjection) throws -> [String] {
        var keyed = [(band: Int, depth: Float, id: Int, name: String)]()
        for (index, sprite) in frame.sprites.enumerated() {
            let point = try #require(sprite.grid)
            let order = try #require(sprite.order)
            keyed.append((order.band, order.depth ?? viewDepth(point, projection), order.id, "sprite:\(index)"))
        }
        return keyed.sorted { ($0.band, $0.depth, $0.id) < ($1.band, $1.depth, $1.id) }.map(\.name)
    }

    static func library(_ scene: HarnessScene) throws -> TextureLibrary {
        let library = TextureLibrary.described()
        for entry in scene.textures {
            try library.install(entry.textureID, image: entry.image)
        }
        return library
    }

    static func drawn(_ frame: FrameDescription, _ scene: HarnessScene, _ library: TextureLibrary) throws -> [String] {
        try ReportFixtures.report(frame, target: scene.target, library).intended.drawables.map(\.id)
    }

    // MARK: E-GRID-5

    @Test func `E-GRID-5 the grid scenes leave their depths to the projection`() throws {
        for projection in CorpusProjection.allCases {
            let scene = try HarnessScene.grid(projection)
            let library = try Self.library(scene)
            for seconds in [0, 0.5, 1.99, 2, 3.7] {
                let frame = scene.frame(EngineTime(seconds: seconds))
                #expect(frame.projection == (try projection.grid(origin: try #require(frame.projection).origin)))
                // Every sprite has a key and a grid point, and no key a depth of its own.
                #expect(frame.sprites.count == 8 && frame.quads.isEmpty && frame.tiles.isEmpty)
                #expect(frame.sprites.allSatisfy { $0.grid != nil && $0.order != nil && $0.order?.depth == nil })
                // The ground's lines, last in the frame, are in the band under the one everything stands in.
                #expect(frame.sprites.map { $0.order?.band } == [0, 0, 0, 0, 0, 0, 0, -1] && HarnessScene.gridGroundBand == -1)
                #expect(Set(frame.sprites.compactMap { $0.order?.id }).count == 8)
                // Drawn in the order of the view depth, whatever the order submitted in.
                let order = try Self.drawn(frame, scene, library)
                #expect(order == (try Self.bruteForceOrder(frame, projection)), "\(projection) at \(seconds)")
                #expect(order != frame.sprites.indices.map { "sprite:\($0)" })
            }
        }
        // The depths the engine gives the points are the ones worked out by hand.
        for projection in CorpusProjection.allCases {
            let lattice = try projection.grid()
            for box in HarnessScene.gridBoxes {
                #expect(Float(lattice.depth(of: box.at)) == Self.viewDepth(box.at, projection), "\(projection) \(box.at)")
            }
            #expect(Float(lattice.depth(of: GridPoint(i: 3.5, j: 2, h: 1))) == (projection == .orthogonal ? 2 : 3.75))
        }
    }

    @Test func `E-GRID-5 an explicit depth on a grid scene's box wins`() throws {
        for projection in CorpusProjection.allCases {
            let scene = try HarnessScene.grid(projection)
            let library = try Self.library(scene)
            let frame = scene.frame(.zero)
            let byGrid = try Self.drawn(frame, scene, library)
            #expect(byGrid.last == "sprite:1" && byGrid.prefix(2) == ["sprite:7", "sprite:6"])
            // The nearest box given a depth behind everything is drawn first of the boxes: under all the others,
            // and still over the ground, whose band no depth leaves.
            var behind = frame
            behind.sprites[1].order?.depth = -100
            let moved = try Self.drawn(behind, scene, library)
            #expect(moved == ["sprite:7", "sprite:1"] + byGrid.dropFirst().dropLast(), "\(projection)")
            #expect(moved == (try Self.bruteForceOrder(behind, projection)))
            // And the rearmost given one before everything is drawn last.
            var before = frame
            before.sprites[6].order?.depth = 100
            #expect(try Self.drawn(before, scene, library) == byGrid.filter { $0 != "sprite:6" } + ["sprite:6"], "\(projection)")
            // The ground given a depth before everything stays under everything: bands are outermost.
            var raised = frame
            raised.sprites[7].order?.depth = 100
            #expect(try Self.drawn(raised, scene, library) == byGrid, "\(projection)")
            // In the boxes' band its key puts it at the rear hut's depth, under it by the smaller id.
            raised.sprites[7].order?.band = 0
            raised.sprites[7].order?.depth = nil
            #expect(try Self.drawn(raised, scene, library) == byGrid, "\(projection)")
            // The depth the grid would give, written out, changes nothing.
            var same = frame
            for (index, sprite) in frame.sprites.enumerated() {
                same.sprites[index].order?.depth = Self.viewDepth(try #require(sprite.grid), projection)
            }
            #expect(try Self.drawn(same, scene, library) == byGrid)
            // A depth that is not a number is refused, as for any key.
            var broken = frame
            broken.sprites[2].order?.depth = .nan
            #expect(throws: EngineError.self) { try Self.drawn(broken, scene, library) }
        }
    }

    @Test func `E-GRID-5 the marker's place in the order follows its grid point over 1000 seeded times`() throws {
        for projection in CorpusProjection.allCases {
            let scene = try HarnessScene.grid(projection)
            let library = try Self.library(scene)
            var random = SplitMix64(seed: 0x4845_106A)
            var places = Set<Int>()
            for round in 0..<1000 {
                // The whole seconds too: the marker on a whole tile, and at the 2x2's own depth at 2.
                let seconds = round < 8 ? Double(round) : Double.random(in: -86_400...2_592_000, using: &random)
                let frame = scene.frame(EngineTime(seconds: seconds))
                let order = try Self.drawn(frame, scene, library)
                #expect(order == (try Self.bruteForceOrder(frame, projection)), "\(projection) at \(seconds)")
                let place = try #require(order.firstIndex(of: "sprite:0"))
                places.insert(place)
                // The boxes keep their order among themselves.
                #expect(order.filter { $0 != "sprite:0" } == ["sprite:7", "sprite:6", "sprite:5", "sprite:4", "sprite:3", "sprite:2", "sprite:1"])
                let marker = try #require(frame.sprites[0].grid)
                #expect(marker == HarnessScene.gridMarker(at: EngineTime(seconds: seconds)))
                #expect(marker.i >= 3 && marker.i < 5 && marker.j == 2 && marker.h == 0)
                if projection != .orthogonal {
                    // On a diamond the marker walks toward the viewer: behind the 2x2 (depth 3) for the first
                    // half of the row, and from the tile at its depth on in front of it, the greater id on top.
                    #expect(place == (Self.viewDepth(marker, projection) < 3 ? 5 : 6), "\(projection) at \(seconds)")
                    #expect((place == 5) == (marker.i < 4) || abs(marker.i - 4) < 1e-6)
                }
            }
            // On the orthogonal grid a walk along `i` changes no depth: the marker stays level with the hut on
            // its row, and its greater id keeps it on top. (Place 0 is the ground's.)
            #expect(places == (projection == .orthogonal ? [5] : [5, 6]), "\(projection)")
        }
        // Equal depths are decided by the id: the hut and the wall on the orthogonal grid's row 0.
        let boxes = HarnessScene.gridBoxes
        #expect(Self.viewDepth(boxes[5].at, .orthogonal) == Self.viewDepth(boxes[4].at, .orthogonal) && boxes[5].id < boxes[4].id)
        #expect(Self.viewDepth(boxes[5].at, .diamond2to1) < Self.viewDepth(boxes[4].at, .diamond2to1))
        #expect(Set(boxes.map(\.id)).count == boxes.count && !boxes.map(\.id).contains(HarnessScene.gridMarkerID))
        #expect(boxes.allSatisfy { $0.id < HarnessScene.gridMarkerID })
    }

    @Test func `E-GRID-5 the grid scenes hold the same points on every projection and fit their targets`() throws {
        let catalogue = try HarnessScene.catalogue()
        // The three before the tile scenes (HE-148) and their layered twin (HE-146), which came after them and
        // changed none of them.
        #expect(catalogue.map(\.name).suffix(6) == [
            "grid-diamond48x28", "grid-diamond2to1", "grid-orthogonal", "tiles-flat", "tiles-terrace", "tiles-flat-layered",
        ])
        #expect(catalogue.count == 11)
        // The boxes: the corpus's three, at the points of the named cases, submitted nearest first.
        let boxes = HarnessScene.gridBoxes
        #expect(boxes.map { [$0.i, $0.j, $0.height] } == [[1, 1, 1], [2, 2, 1], [1, 1, 1], [1, 1, 1], [1, 3, 2], [1, 1, 1]])
        #expect(boxes.map(\.at) == [
            GridPoint(i: 5, j: 5), GridPoint(i: 3, j: 3), GridPoint(i: 2, j: 2), GridPoint(i: 2, j: 1), GridPoint(i: 1, j: 0), GridPoint(i: 0, j: 0),
        ])
        #expect(boxes.map(\.id) == [6, 5, 4, 3, 2, 1] && HarnessScene.gridMarkerID == 7)
        #expect(boxes.allSatisfy { box in SyntheticCorpus.boxes.contains { $0 == (box.i, box.j, box.height) } })
        // Every box has a hue of its own, and no colour of a box is the marker's, the ground's or a line's.
        let paints = boxes.map(\.paint)
        let faces = paints.flatMap { [$0.top, $0.sideI, $0.sideJ] } + paints.compactMap(\.edge)
        #expect(faces.count == 24 && Set(faces).count == 24 && faces.allSatisfy { $0.a == 255 })
        let others = [HarnessScene.gridMarkerColor, HarnessScene.gridGround, HarnessScene.gridLine]
        #expect(Set(others).count == 3 && others.allSatisfy { $0.a == 255 && !faces.contains($0) })
        #expect(paints == boxes.map { BoxPaint.shaded($0.hue) } && paints.allSatisfy { $0 != .corpus })
        // The lines are the ground's own blue, lighter by less than a seventh of the range: faint.
        let (ground, line) = (HarnessScene.gridGround, HarnessScene.gridLine)
        #expect(line.r > ground.r && line.g > ground.g && line.b > ground.b && line.b > line.g && line.g > line.r)
        #expect(Int(line.r) - Int(ground.r) <= 36 && Int(line.g) - Int(ground.g) <= 36 && Int(line.b) - Int(ground.b) <= 36)

        let sizes = [[160, 216], [200, 240], [224, 256]]
        let origins = [[64, 30], [80, 32], [16, 48]]
        for (index, projection) in CorpusProjection.allCases.enumerated() {
            let scene = try #require(catalogue.first { $0.name == "grid-\(projection.rawValue)" })
            #expect([scene.target.width, scene.target.height] == sizes[index])
            let layout = HarnessScene.gridLayout(projection)
            #expect([layout.origin.x, layout.origin.y] == origins[index] && [layout.target.width, layout.target.height] == sizes[index])
            #expect(scene.budget == HarnessScene.Budget(draws: 2, textureBinds: 7, pipelineBinds: 2))
            // Seven pages: a box each, painted in its own hue, and the ground's lines.
            let pages = ["6-1x1x1", "5-2x2x1", "4-1x1x1", "3-1x1x1", "2-1x3x2", "1-1x1x1", "ground"]
            #expect(scene.textures.map(\.name) == pages.map { "grid/\(projection.rawValue)/\($0)" })
            for (entry, box) in zip(scene.textures, boxes) {
                #expect(entry.image == (try SyntheticCorpus.box(footprint: (box.i, box.j), height: box.height, projection: projection, paint: .shaded(box.hue)).image))
                // The shape is the corpus box's: the same pixels are covered, whatever they are painted in.
                let flat = try SyntheticCorpus.box(footprint: (box.i, box.j), height: box.height, projection: projection).image
                #expect(entry.image.width == flat.width && entry.image.height == flat.height)
                #expect(stride(from: 3, to: flat.bytes.count, by: 4).allSatisfy { entry.image.bytes[$0] == flat.bytes[$0] })
            }
            let lines = try #require(scene.textures.last).image
            #expect(lines == (try SyntheticCorpus.latticeLines(
                projection, origin: (origins[index][0], origins[index][1]), width: sizes[index][0], height: sizes[index][1], color: HarnessScene.gridLine)))
            let frame = scene.frame(.zero)
            #expect(frame.clearColor == HarnessScene.gridGround)
            let standing = frame.sprites.dropFirst().dropLast()
            #expect(standing.compactMap(\.grid) == boxes.map(\.at) && standing.compactMap { $0.order?.id } == boxes.map(\.id))
            // A box's rectangle is its image moved by its anchor: the ground corner on the grid point.
            for (sprite, box) in zip(standing, boxes) {
                let drawn = try SyntheticCorpus.box(footprint: (box.i, box.j), height: box.height, projection: projection)
                #expect(sprite.rect == PixelRect(x: Float(-drawn.anchorX), y: Float(-drawn.anchorY), width: Float(drawn.image.width), height: Float(drawn.image.height)))
                #expect(sprite.stack == [.layer(SpriteLayer(fill: .texture(TextureID("grid/\(projection.rawValue)/\(box.id)-\(box.i)x\(box.j)x\(box.height)"))))])
            }
            #expect(frame.sprites[0].stack == [.layer(SpriteLayer(fill: .color(HarnessScene.gridMarkerColor)))])
            // The ground: the lines' page over the whole target, its pixel at the origin on grid (0, 0, 0).
            let groundSprite = try #require(frame.sprites.last)
            #expect(groundSprite.grid == GridPoint(i: 0, j: 0) && groundSprite.order == SpriteOrder(band: -1, id: 0))
            #expect(groundSprite.rect == PixelRect(
                x: Float(-origins[index][0]), y: Float(-origins[index][1]), width: Float(sizes[index][0]), height: Float(sizes[index][1])))
            #expect(groundSprite.stack == [.layer(SpriteLayer(fill: .texture(TextureID("grid/\(projection.rawValue)/ground"))))])
            // The boxes and the marker lie inside the target over the whole walk, 16 pixels in from the left
            // and the top; the ground is the target, exactly.
            let library = try Self.library(scene)
            var (minX, minY, maxX, maxY) = (Float.infinity, Float.infinity, -Float.infinity, -Float.infinity)
            for seconds in stride(from: 0.0, to: 4, by: 0.125) {
                let report = try ReportFixtures.report(scene.frame(EngineTime(seconds: seconds)), target: scene.target, library)
                #expect(report.intended.drawables.count == 8 && report.intended.drawables.allSatisfy { !$0.culled })
                #expect(report.entry(id: "sprite:7")?.bounds == IntendedReport.Bounds(
                    minX: 0, minY: 0, maxX: Float(scene.target.width), maxY: Float(scene.target.height)))
                for bounds in report.intended.drawables.filter({ $0.id != "sprite:7" }).compactMap(\.bounds) {
                    (minX, minY) = (min(minX, bounds.minX), min(minY, bounds.minY))
                    (maxX, maxY) = (max(maxX, bounds.maxX), max(maxY, bounds.maxY))
                }
            }
            #expect(minX == 16 && minY == 16, "\(projection): \(minX), \(minY)")
            #expect(maxX <= Float(scene.target.width - 16) && maxY <= Float(scene.target.height - 16), "\(projection): \(maxX), \(maxY)")
            // What it says of itself: who is in front of whom, that everything shows, and one draw.
            let inFront = scene.intent.filter { if case .inFront = $0 { true } else { false } }
            #expect(inFront.count == (projection == .orthogonal ? 1 : 5))
            #expect(scene.intent.first == .inFront("sprite:3", of: "sprite:4") && scene.intent.last == .draws(atMost: 1))
            #expect(scene.intent.count == inFront.count + 8 + 1)
            for index in 0...7 {
                #expect(scene.intent.contains(.visible("sprite:\(index)")))
            }
            #expect(!scene.intent.contains(.visible("sprite:8")))
        }
    }
}
