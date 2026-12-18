import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-ELEV-1..3 on a real device: raised tiles and sprites land where the corpus's integer vectors put them, a
/// terraced map with cliff-face art shows no magenta at any zoom and offset, the nearer and the higher tile
/// cover what a front-to-back scan says they cover, and every flat scene renders the bytes it rendered before.
/// Every comparison is against a value computed here.
@Suite struct ElevationGPUTests {
    static let target = RenderTarget(width: 256, height: 176)
    static let ground = TileGPUTests.ground
    static let margin = TileGPUTests.margin

    // MARK: E-ELEV-1

    /// A numbered tile as a test places it: its lattice point, its level and the number its texture shows.
    struct Placed {
        var i: Int
        var j: Int
        var level: Int
        var number: Int
    }

    static func origin(_ kind: CorpusProjection) -> (x: Int, y: Int) {
        kind == .orthogonal ? (64, 56) : (128, 56)
    }

    /// The 3x3 numbered map with every tile at `level`: one run of equal height.
    static func uniform(_ level: Int) -> [Placed] {
        (0..<9).map { Placed(i: $0 % 3, j: $0 / 3, level: level, number: $0) }
    }

    /// Four tiles at levels 0, 1, 2 and 3, three lattice steps apart, so that no top lies over another.
    static let stepped = [
        Placed(i: 0, j: 0, level: 0, number: 0), Placed(i: 3, j: 0, level: 1, number: 1), Placed(i: 0, j: 3, level: 2, number: 2),
        Placed(i: 3, j: 3, level: 3, number: 3),
    ]

    static func frame(_ kind: CorpusProjection, _ placed: [Placed], lift: Double = 1, cliff: Quad.Fill? = nil) throws -> FrameDescription {
        let origin = origin(kind)
        let projection = try ElevationPlanTests.projection(kind, origin: WorldPoint(x: Double(origin.x), y: Double(origin.y)), lift: lift)
        let tiles = placed.map {
            Tile(at: LatticePoint(i: $0.i, j: $0.j), fill: .texture(TileGPUTests.tileTexture($0.number, kind)), level: $0.level, cliff: cliff)
        }
        return FrameDescription(clearColor: ground, projection: projection, tiles: tiles)
    }

    /// The analytic reference of numbered tiles at their levels: every pixel from the tile whose footprint, moved
    /// by its level times the corpus's height vector, holds it, in integers. Also how many pixels are covered and
    /// the most tiles any pixel lies in.
    static func reference(_ kind: CorpusProjection, _ placed: [Placed], images: [PixelImage]) throws -> (image: PixelImage, covered: Int, most: Int) {
        let origin = origin(kind)
        var image = try PixelImage(width: target.width, height: target.height, filledWith: ground)
        var covered = 0, most = 0
        for y in 0..<target.height {
            for x in 0..<target.width {
                var count = 0
                for tile in placed {
                    let boxX = origin.x + tile.i * kind.axisI.x + tile.j * kind.axisJ.x + tile.level * kind.axisK.x - (kind == .orthogonal ? 0 : kind.tileWidth / 2)
                    let boxY = origin.y + tile.i * kind.axisI.y + tile.j * kind.axisJ.y + tile.level * kind.axisK.y
                    if kind.covers(x: x - boxX, y: y - boxY) {
                        count += 1
                        image.set(x: x, y: y, to: try #require(images[tile.number][x - boxX, y - boxY]))
                    }
                }
                covered += count > 0 ? 1 : 0
                most = max(most, count)
            }
        }
        return (image, covered, most)
    }

    static func footprint(_ kind: CorpusProjection) -> Int {
        (0..<kind.tileHeight).reduce(0) { sum, y in sum + (0..<kind.tileWidth).filter { kind.covers(x: $0, y: y) }.count }
    }

    @Test(.requiresGPU) func `E-ELEV-1 numbered tiles at levels 0 to 3 land on the analytic positions`() async throws {
        for layout in bothPassLayouts {
            let renderer = try await TileGPUTests.numberedRenderer(layout.restrictions)
            for kind in CorpusProjection.allCases {
                let images = try TileGPUTests.numberedImages(kind)
                let footprint = Self.footprint(kind)
                var previous: PixelImage?
                // A run of equal height at each level: the flat map, moved by the level times the height vector.
                for level in 0...3 {
                    let expected = try Self.reference(kind, Self.uniform(level), images: images)
                    #expect(expected.covered == 9 * footprint && expected.most == 1, "\(kind) level \(level)")
                    let image = try renderer.render(try Self.frame(kind, Self.uniform(level)), target: Self.target)
                    #expect(try matchesExactly(image, expected.image), "\(kind) level \(level) \(layout.restrictions)")
                    #expect(image.sha256 == expected.image.sha256)
                    // Nine tops and no cliff: nine instances in one draw, and the final stage.
                    #expect(renderer.counters.instances == 9 && renderer.counters.draws == 2)
                    if let previous {
                        #expect(image != previous, "\(kind) level \(level)")
                    }
                    previous = image
                }
                // Levels 0, 1, 2 and 3 in one frame, each tile on its own.
                let expected = try Self.reference(kind, Self.stepped, images: images)
                #expect(expected.covered == 4 * footprint && expected.most == 1, "\(kind)")
                let image = try renderer.render(try Self.frame(kind, Self.stepped), target: Self.target)
                #expect(try matchesExactly(image, expected.image), "\(kind) \(layout.restrictions)")
                #expect(renderer.counters.instances == 4 && renderer.counters.renderPasses == layout.passes)
            }
        }
    }

    @Test(.requiresGPU) func `E-ELEV-1 control with every level dropped the tiles are not where the reference has them`() async throws {
        let renderer = try await TileGPUTests.numberedRenderer(.none)
        for kind in CorpusProjection.allCases {
            let images = try TileGPUTests.numberedImages(kind)
            for placed in [Self.uniform(1), Self.uniform(3), Self.stepped] {
                let expected = try Self.reference(kind, placed, images: images).image
                // Every tile on the ground.
                let dropped = placed.map { Placed(i: $0.i, j: $0.j, level: 0, number: $0.number) }
                #expect(try !matchesExactly(try renderer.render(try Self.frame(kind, dropped), target: Self.target), expected), "\(kind)")
                // Lifted along the height vector the other way, and one level further than asked.
                #expect(try !matchesExactly(try renderer.render(try Self.frame(kind, placed, lift: -1), target: Self.target), expected), "\(kind)")
                let further = placed.map { Placed(i: $0.i, j: $0.j, level: $0.level + 1, number: $0.number) }
                #expect(try !matchesExactly(try renderer.render(try Self.frame(kind, further), target: Self.target), expected), "\(kind)")
                // The control differs from the happy case in the level alone.
                #expect(try matchesExactly(try renderer.render(try Self.frame(kind, placed), target: Self.target), expected), "\(kind)")
            }
        }
    }

    static let heights: [Double] = [0, 0.5, 1.75]

    /// How many whole pixels `h` lifts a sprite by on `kind`, or nil where the lift is not a whole pixel.
    static func wholeLift(_ kind: CorpusProjection, _ h: Double) -> Int? {
        let lift = -h * Double(kind.axisK.y)
        return lift == lift.rounded() ? Int(lift) : nil
    }

    /// The unit box of `GridGPUTests` at grid (1, 1) lifted by `lift` pixels, written out pixel by pixel.
    static func boxReference(_ kind: CorpusProjection, lift: Int) throws -> PixelImage {
        let x = Int(GridGPUTests.origin.x) + kind.axisI.x + kind.axisJ.x
        let y = Int(GridGPUTests.origin.y) + kind.axisI.y + kind.axisJ.y - lift
        let box = try GridGPUTests.box(kind).box
        return try expectedImage(width: GridGPUTests.target.width, height: GridGPUTests.target.height, clear: GridGPUTests.ground) { px, py in
            guard let pixel = box.image[px - x + box.anchorX, py - y + box.anchorY], pixel != .clear else { return nil }
            return pixel
        }
    }

    @Test(.requiresGPU) func `E-ELEV-1 a sprite at h 0, 0.5 and 1.75 lands on the analytic position`() async throws {
        // Half a height unit is 7 px or 8 px; 1.75 units are 28 px on two projections and 24.5 px on the third.
        #expect(Self.wholeLift(.diamond48x28, 0.5) == 7 && Self.wholeLift(.diamond48x28, 1.75) == nil && Self.wholeLift(.diamond2to1, 1.75) == 28)
        #expect(Self.wholeLift(.orthogonal, 0.5) == 8 && Self.wholeLift(.orthogonal, 0) == 0)
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await GridGPUTests.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for kind in CorpusProjection.allCases {
                var whole = 0
                for h in Self.heights {
                    let frames = try GridGPUTests.frames(kind, at: [GridPoint(i: 1, j: 1, h: h)])
                    let onGrid = try renderer.render(frames.onGrid, target: GridGPUTests.target)
                    // The same sprite at the projected world point.
                    #expect(try matchesExactly(onGrid, try renderer.render(frames.inWorld, target: GridGPUTests.target)), "\(kind) h \(h) \(restrictions)")
                    // Where the lift is whole pixels: the box's own pixels, moved in integers.
                    if let lift = Self.wholeLift(kind, h) {
                        #expect(try matchesExactly(onGrid, try Self.boxReference(kind, lift: lift)), "\(kind) h \(h) \(restrictions)")
                        whole += 1
                    }
                    // At any lift: a flat 16 by 16 sprite standing on the point covers the pixel centres inside
                    // its rectangle and none outside it, the centres on its edges left to the rasteriser.
                    let marker = Sprite(rect: PixelRect(x: -8, y: -16, width: 16, height: 16), layers: [SpriteLayer(fill: .color(.red))], grid: GridPoint(i: 1, j: 1, h: h))
                    let image = try renderer.render(
                        FrameDescription(clearColor: GridGPUTests.ground, sprites: [marker], projection: try kind.grid(origin: GridGPUTests.origin)),
                        target: GridGPUTests.target)
                    let left = GridGPUTests.origin.x + Double(kind.axisI.x + kind.axisJ.x) - 8
                    let top = GridGPUTests.origin.y + Double(kind.axisI.y + kind.axisJ.y) + h * Double(kind.axisK.y) - 16
                    var inside = 0, outside = 0, wrong = 0
                    for y in 0..<GridGPUTests.target.height {
                        for x in 0..<GridGPUTests.target.width {
                            let cx = Double(x) + 0.5 - left, cy = Double(y) + 0.5 - top
                            let within = min(min(cx, 16 - cx), min(cy, 16 - cy))
                            if within >= Self.margin {
                                inside += 1
                                if image[x, y] != .red { wrong += 1 }
                            } else if within <= -Self.margin {
                                outside += 1
                                if image[x, y] != GridGPUTests.ground { wrong += 1 }
                            }
                        }
                    }
                    #expect(wrong == 0, "\(kind) h \(h) \(restrictions): \(wrong)")
                    // Sixteen rows where the lift is whole pixels, fifteen judged where an edge runs through centres.
                    #expect(inside == (Self.wholeLift(kind, h) == nil ? 240 : 256) && outside > 18_000, "\(kind) h \(h): \(inside)")
                }
                #expect(whole == (kind == .diamond48x28 ? 2 : 3))
            }
        }
    }

    @Test(.requiresGPU) func `E-ELEV-1 control a sprite with its h dropped is not where the reference has it`() async throws {
        let renderer = try await GridGPUTests.renderer(.none)
        for kind in CorpusProjection.allCases {
            let dropped = try renderer.render(try GridGPUTests.frames(kind, at: [GridPoint(i: 1, j: 1)]).onGrid, target: GridGPUTests.target)
            #expect(try matchesExactly(dropped, try Self.boxReference(kind, lift: 0)), "\(kind)")
            for h in [0.5, 1.75] {
                let frames = try GridGPUTests.frames(kind, at: [GridPoint(i: 1, j: 1, h: h)])
                let twin = try renderer.render(frames.inWorld, target: GridGPUTests.target)
                // On the ground, and lowered where it should be raised.
                #expect(try !matchesExactly(dropped, twin), "\(kind) h \(h)")
                let lowered = try renderer.render(try GridGPUTests.frames(kind, at: [GridPoint(i: 1, j: 1, h: -h)]).onGrid, target: GridGPUTests.target)
                #expect(try !matchesExactly(lowered, twin), "\(kind) h \(h)")
                if let lift = Self.wholeLift(kind, h) {
                    let expected = try Self.boxReference(kind, lift: lift)
                    #expect(try !matchesExactly(dropped, expected) && !matchesExactly(lowered, expected), "\(kind) h \(h)")
                    // A reference one pixel off is told apart too.
                    #expect(try !matchesExactly(twin, try Self.boxReference(kind, lift: lift + 1)), "\(kind) h \(h)")
                }
                // The control differs from the happy case in the height alone.
                #expect(try matchesExactly(try renderer.render(frames.onGrid, target: GridGPUTests.target), twin), "\(kind) h \(h)")
            }
        }
    }

    // MARK: E-ELEV-2

    /// What a view ray meets: the top or the cliff of the tile at (`i`, `j`).
    struct Surface: Hashable {
        var i: Int
        var j: Int
        var top: Bool
    }

    /// A terraced map of `width` by `height` tiles from lattice (0, 0), as the tests' own arithmetic sees it: by
    /// the inverse projection in `Double` and a scan along the view ray, knowing nothing of how the engine
    /// draws it.
    struct Terrace {
        let projection: GridProjection
        let width: Int
        let height: Int
        let levels: [Int]
        /// The height vector in lattice terms, solved here from the projection's three vectors: `k = a*i + b*j`.
        let a: Double
        let b: Double
        let highest: Double

        init(_ projection: GridProjection, width: Int, height: Int, level: (Int, Int) -> Int) {
            self.projection = projection
            self.width = width
            self.height = height
            levels = (0..<(width * height)).map { level($0 % width, $0 / width) }
            let area = projection.i.x * projection.j.y - projection.i.y * projection.j.x
            a = (projection.k.x * projection.j.y - projection.k.y * projection.j.x) / area
            b = (projection.k.y * projection.i.x - projection.k.x * projection.i.y) / area
            highest = Double(levels.max() ?? 0)
        }

        /// Narrows `low...high` to the heights at which a ray that is at `ground` on the ground and moves by
        /// `-step` per height unit is between `cell` and `cell + 1` on one axis.
        static func clip(_ ground: Double, _ step: Double, _ cell: Double, _ low: inout Double, _ high: inout Double) {
            guard step != 0 else {
                if ground < cell || ground > cell + 1 { high = -.infinity }
                return
            }
            let first = (ground - cell) / step, second = (ground - cell - 1) / step
            low = max(low, min(first, second))
            high = min(high, max(first, second))
        }

        /// The surface the view ray through `world` meets first, coming from the viewer: of every tile whose
        /// prism (its cell, from the ground up to its level) the ray passes through, the one it is in at the
        /// greatest height, and its top where that height is the tile's level. Nil where the ray meets none.
        func surface(at world: WorldPoint) -> Surface? {
            hit(at: world).surface
        }

        /// What `surface(at:)` finds and the height along the ray at which it meets it: of two things on one ray
        /// the one met at the greater height is the nearer (HE-147, an overlay tile's plane against the map).
        func hit(at world: WorldPoint) -> (surface: Surface?, height: Double) {
            let ground = projection.gridPoint(at: world)
            // The ray's point at height t is over the grid position ground - t * (a, b).
            let endI = ground.i - highest * a, endJ = ground.j - highest * b
            let firstI = max(Int(min(ground.i, endI).rounded(.down)), 0), lastI = min(Int(max(ground.i, endI).rounded(.down)), width - 1)
            let firstJ = max(Int(min(ground.j, endJ).rounded(.down)), 0), lastJ = min(Int(max(ground.j, endJ).rounded(.down)), height - 1)
            guard firstI <= lastI, firstJ <= lastJ else { return (nil, -1) }
            var best: Surface?
            var greatest = -1.0
            for j in firstJ...lastJ {
                for i in firstI...lastI {
                    let level = Double(levels[j * width + i])
                    var low = 0.0, high = level
                    Terrace.clip(ground.i, a, Double(i), &low, &high)
                    Terrace.clip(ground.j, b, Double(j), &low, &high)
                    if low <= high, high > greatest {
                        greatest = high
                        best = Surface(i: i, j: j, top: high == level)
                    }
                }
            }
            return (best, greatest)
        }

        /// Whether the map covers `world`: some prism holds the view ray through it.
        func covers(_ world: WorldPoint) -> Bool {
            // On the ground inside the map it is on a tile, whatever stands in front of it.
            let ground = projection.gridPoint(at: world)
            if ground.i >= 0, ground.j >= 0, ground.i <= Double(width), ground.j <= Double(height) { return true }
            return surface(at: world) != nil
        }

        /// Eight points around a pixel centre, the margin away from it: a centre is on one side of the outline
        /// by the margin when all of them are on that side with it.
        static let ring: [(x: Double, y: Double)] = {
            let reach = ElevationGPUTests.margin
            let across = reach / 2.0.squareRoot()
            return [(reach, 0), (-reach, 0), (0, reach), (0, -reach), (across, across), (-across, across), (across, -across), (-across, -across)]
        }()

        static func around(_ world: WorldPoint) -> [WorldPoint] {
            ring.map { WorldPoint(x: world.x + $0.x, y: world.y + $0.y) }
        }

        /// Inside the map's outline by the margin: the map covers the point and everything around it.
        func inside(_ world: WorldPoint) -> Bool {
            covers(world) && Terrace.ring.allSatisfy { covers(WorldPoint(x: world.x + $0.x, y: world.y + $0.y)) }
        }

        /// Outside the map's outline by the margin: the map covers neither the point nor anything around it.
        func outside(_ world: WorldPoint) -> Bool {
            !covers(world) && Terrace.ring.allSatisfy { !covers(WorldPoint(x: world.x + $0.x, y: world.y + $0.y)) }
        }
    }

    @Test func `E-ELEV-2 the test's own scan finds the top, the cliff and the tile in front`() throws {
        // Three tiles in a row along i on the (48, 28) diamond from (100, 50): levels 0, 2, 0. A height unit is 14 px up.
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 100, y: 50))
        let row = Terrace(projection, width: 3, height: 1) { i, _ in [0, 2, 0][i] }
        #expect(row.a == -0.5 && row.b == -0.5 && row.highest == 2 && row.levels == [0, 2, 0])
        func surface(_ x: Double, _ y: Double) -> Surface? {
            row.surface(at: WorldPoint(x: x, y: y))
        }
        // The ground tile at the back, whose centre is (100, 64): left of the raised tile's side it shows.
        #expect(surface(98, 64) == Surface(i: 0, j: 0, top: true))
        // The raised tile's top is its footprint 28 px up: the centre (124, 78) of its footprint shows its cliff,
        // and (124, 50) its top, which lies over the tile behind it there. Under the top's left lower edge,
        // the cliff's left face.
        #expect(surface(124, 50) == Surface(i: 1, j: 0, top: true) && surface(124, 78) == Surface(i: 1, j: 0, top: false))
        #expect(surface(112, 52) == Surface(i: 1, j: 0, top: true) && surface(112, 58) == Surface(i: 1, j: 0, top: false))
        // Just above its lifted top there is nothing; the tile in front covers the foot of its cliff.
        #expect(surface(124, 34) == nil && surface(148, 92) == Surface(i: 2, j: 0, top: true) && surface(140, 84) == Surface(i: 2, j: 0, top: true))
        #expect(surface(124, 91) == Surface(i: 1, j: 0, top: false) && surface(124, 93) == nil)
        // Inside, outside and on the outline.
        #expect(row.inside(WorldPoint(x: 98, y: 64)) && !row.outside(WorldPoint(x: 98, y: 64)) && row.covers(WorldPoint(x: 98, y: 64)))
        #expect(row.outside(WorldPoint(x: 10, y: 10)) && !row.inside(WorldPoint(x: 10, y: 10)) && !row.covers(WorldPoint(x: 10, y: 10)))
        #expect(!row.inside(WorldPoint(x: 100, y: 50.1)) && !row.outside(WorldPoint(x: 100, y: 50.1)) && row.covers(WorldPoint(x: 100, y: 50.1)))
        #expect(!row.inside(WorldPoint(x: 100, y: 49.9)) && !row.outside(WorldPoint(x: 100, y: 49.9)) && !row.covers(WorldPoint(x: 100, y: 49.9)))
        // The lifted top is part of the outline: (124, 40) is inside it, though no ground tile is under it.
        #expect(row.inside(WorldPoint(x: 124, y: 40)) && projection.gridPoint(at: WorldPoint(x: 124, y: 40)).j < 0)
        // On a square grid the ray runs along j alone: a tile two levels up at (0, 1) of 32 px cells from (0, 64).
        let square = Terrace(try CorpusProjection.orthogonal.grid(origin: WorldPoint(x: 0, y: 64)), width: 1, height: 2) { _, j in j * 2 }
        #expect(square.a == 0 && square.b == -0.5)
        #expect(square.surface(at: WorldPoint(x: 16, y: 70)) == Surface(i: 0, j: 1, top: true) && square.surface(at: WorldPoint(x: 16, y: 100)) == Surface(i: 0, j: 1, top: false))
        #expect(square.surface(at: WorldPoint(x: 16, y: 127.5)) == Surface(i: 0, j: 1, top: false) && square.surface(at: WorldPoint(x: 16, y: 129)) == nil)
        #expect(square.surface(at: WorldPoint(x: 33, y: 100)) == nil && square.surface(at: WorldPoint(x: -1, y: 70)) == nil)
    }

    static let grey = TileGPUTests.grey
    static let cliffLeft = RGBA8(96, 64, 32)
    static let cliffRight = RGBA8(150, 110, 60)

    static func cliff(_ kind: CorpusProjection) -> TextureID {
        TextureID("cliff/\(kind.rawValue)")
    }

    /// Cliff-face art: a picture the size of one level step of a tile, its left half darker than its right.
    static func cliffImage(_ kind: CorpusProjection) throws -> PixelImage {
        try TextureFixtures.image(width: kind.tileWidth, height: kind.tileHeight - kind.axisK.y) { x, _ in x < kind.tileWidth / 2 ? cliffLeft : cliffRight }
    }

    static func cliffRenderer(_ restrictions: GPURestrictions) async throws -> OffscreenRenderer {
        let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
        for kind in CorpusProjection.allCases {
            try renderer.setTexture(cliff(kind), image: try cliffImage(kind))
        }
        return renderer
    }

    /// The terraces: plateaus four tiles wide at levels 0, 1, 3, 2 along i and two plateaus further along j, so
    /// that steps of one and two levels go up and down along i and of one and three along j, and single tiles
    /// three levels up with a step of two beside them.
    static func terrace(_ i: Int, _ j: Int) -> Int {
        if i % 8 == 5 && j % 8 == 2 { return 3 }
        return [0, 1, 3, 2][(i / 4 + 2 * (j / 4)) % 4]
    }

    /// How many cliff faces the 32x32 terraced map draws on `kind`: one per level and facing edge.
    static func faces(_ kind: CorpusProjection, side: Int = 32) -> Int {
        (0..<(side * side)).reduce(0) { $0 + terrace($1 % side, $1 / side) } * (kind == .orthogonal ? 1 : 2)
    }

    struct Seams {
        /// Pixels that show something drawn.
        var shown = 0
        /// Pixels inside the map's outline that show the clear colour.
        var magenta = 0
        /// Drawn pixels outside the map's outline.
        var stray = 0
        /// Drawn pixels that are neither a top's grey nor a colour of the cliff's art.
        var odd = 0
        /// Pixels inside and outside the outline by the margin; counted only when asked for.
        var inside = 0
        var outside = 0
    }

    /// A terraced map of grey tiles on cliff-face art over a magenta clear, at a zoom and an offset in pixels,
    /// counted over the window of `view`: the method of E-TILE-2, with the map's outline the union of its prisms.
    static func seams(
        _ renderer: OffscreenRenderer, _ kind: CorpusProjection, zoom: Double, x: Double, y: Double, options: RenderOptions = RenderOptions(),
        side: Int = 32, base: Int = 0, view: TileGPUTests.View? = nil, target: RenderTarget = TileGPUTests.seamTarget, cliffs: Bool = true,
        hole: (i: Int, j: Int)? = nil, counting: Bool = false
    ) throws -> Seams {
        let view = view ?? TileGPUTests.first(kind)
        let unit = try ElevationPlanTests.projection(kind, zoom: zoom)
        // Where the map's first corner is, for the ground point the view names to lie where it says.
        let seen = unit.worldPoint(of: GridPoint(i: view.i, j: view.j, h: 0))
        let corner = WorldPoint(x: view.x + x - seen.x, y: view.y + y - seen.y)
        let shift = unit.worldPoint(of: LatticePoint(i: base, j: base))
        let projection = try ElevationPlanTests.projection(kind, zoom: zoom, origin: WorldPoint(x: corner.x - shift.x, y: corner.y - shift.y))
        var tiles = [Tile]()
        for j in 0..<side {
            for i in 0..<side where !(hole.map { $0.i == i && $0.j == j } ?? false) {
                tiles.append(Tile(
                    at: LatticePoint(i: base + i, j: base + j), fill: .color(grey), level: terrace(i, j), cliff: cliffs ? .texture(cliff(kind)) : nil))
            }
        }
        let image = try renderer.render(FrameDescription(clearColor: .magenta, projection: projection, tiles: tiles), target: target, options: options)
        // The same map seen from lattice (0, 0), for the test's own arithmetic.
        let map = Terrace(try ElevationPlanTests.projection(kind, zoom: zoom, origin: corner), width: side, height: side, level: terrace)
        let allowed = [grey, cliffLeft, cliffRight]
        var seams = Seams()
        image.bytes.withUnsafeBufferPointer { pixels in
            for y in 0..<target.height {
                for x in 0..<target.width {
                    let at = (y * target.width + x) * 4
                    let r = Int(pixels[at]), g = Int(pixels[at + 1]), b = Int(pixels[at + 2]), a = Int(pixels[at + 3])
                    let centre = WorldPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                    if r == 255 && g == 0 && b == 255 && a == 255 {
                        if map.inside(centre) { seams.magenta += 1 }
                    } else {
                        seams.shown += 1
                        let known = allowed.contains { abs(r - Int($0.r)) <= 1 && abs(g - Int($0.g)) <= 1 && abs(b - Int($0.b)) <= 1 }
                        if !known || a != 255 { seams.odd += 1 }
                        if map.outside(centre) { seams.stray += 1 }
                    }
                    if counting {
                        if map.inside(centre) {
                            seams.inside += 1
                        } else if map.outside(centre) {
                            seams.outside += 1
                        }
                    }
                }
            }
        }
        return seams
    }

    @Test(.requiresGPU) func `E-ELEV-2 no magenta inside a terraced map at any zoom and offset`() async throws {
        let renderer = try await Self.cliffRenderer(.none)
        // The map: every level, runs of equal height, steps of one, two and three levels both ways along both axes.
        let levels = (0..<1024).map { Self.terrace($0 % 32, $0 / 32) }
        #expect(Set(levels) == [0, 1, 2, 3] && Self.terrace(0, 0) == 0 && Self.terrace(5, 2) == 3 && Self.terrace(4, 0) == 1 && Self.terrace(0, 4) == 3)
        let alongI = Set((0..<1024).filter { $0 % 32 < 31 }.map { levels[$0 + 1] - levels[$0] })
        let alongJ = Set((0..<992).map { levels[$0 + 32] - levels[$0] })
        #expect(alongI == [-2, -1, 0, 1, 2] && alongJ == [-3, -2, -1, 0, 1, 2, 3], "\(alongI) \(alongJ)")
        #expect(Self.faces(.diamond48x28) == 2 * levels.reduce(0, +) && Self.faces(.orthogonal) == levels.reduce(0, +) && levels.reduce(0, +) > 1400)
        #expect(TileGPUTests.zooms.count == 193)
        for kind in CorpusProjection.allCases {
            var shown = 0
            for (index, zoom) in TileGPUTests.zooms.enumerated() {
                let offset = TileGPUTests.offset(index)
                let stop = TileGPUTests.stop(index)
                let seams = try Self.seams(renderer, kind, zoom: zoom, x: offset.x, y: offset.y, view: stop)
                #expect(seams.magenta == 0, "\(kind) zoom \(zoom) offset \(offset) stop \(stop): \(seams.magenta) pixels show magenta")
                #expect(seams.stray == 0 && seams.odd == 0, "\(kind) zoom \(zoom) offset \(offset) stop \(stop): \(seams.stray) stray, \(seams.odd) odd")
                #expect(seams.shown > 4000, "\(kind) zoom \(zoom) stop \(stop)")
                shown += seams.shown
            }
            #expect(shown > 193 * 4000)
            // 1024 tops and every face of their cliffs are one draw, and the final stage.
            #expect(renderer.counters.draws == 2 && renderer.counters.instances == 1024 + Self.faces(kind), "\(kind)")
        }
    }

    @Test(.requiresGPU) func `Perf E-ELEV-2 a 32 by 32 terraced map is one draw`() async throws {
        let renderer = try await Self.cliffRenderer(.none)
        let seams = try Self.seams(renderer, .diamond48x28, zoom: 1, x: 0, y: 0)
        #expect(seams.magenta == 0 && seams.shown > 4000)
        // The final stage is not the map's. Tops in a colour and faces in a texture, far to near, are one batch.
        print("PERF draws.terraced32 \(renderer.counters.draws - 1) draws count")
        print("PERF instances.terraced32 \(renderer.counters.instances) instances count")
        #expect(renderer.counters.draws - 1 == 1 && renderer.counters.instances == 1024 + Self.faces(.diamond48x28))
        #expect(Self.faces(.diamond48x28) == 3120)
    }

    @Test(.requiresGPU) func `E-ELEV-2 all hundred offsets at zoom 1 and the two-pass layout`() async throws {
        let renderer = try await Self.cliffRenderer(.none)
        // Zoom 1 is where edges run through pixel centres.
        for kind in CorpusProjection.allCases {
            for index in 0..<100 {
                let offset = TileGPUTests.offset(index)
                let seams = try Self.seams(renderer, kind, zoom: 1, x: offset.x, y: offset.y, view: TileGPUTests.stop(index))
                #expect(seams.magenta == 0 && seams.stray == 0 && seams.odd == 0, "\(kind) offset \(offset) stop \(TileGPUTests.stop(index)): \(seams)")
                #expect(seams.shown > 4000)
            }
        }
        // The hundred offsets ran on the single pass: a renderer that fell back would prove the fallback twice.
        #expect(renderer.counters.renderPasses == 1 && renderer.capabilities.passLayout == .singlePass)
        let floor = try await Self.cliffRenderer(.floor)
        for kind in CorpusProjection.allCases {
            for (index, zoom) in TileGPUTests.zooms.enumerated() where index % 8 == 0 {
                let offset = TileGPUTests.offset(index * 7)
                let seams = try Self.seams(floor, kind, zoom: zoom, x: offset.x, y: offset.y, view: TileGPUTests.stop(index))
                #expect(seams.magenta == 0 && seams.stray == 0 && seams.odd == 0 && seams.shown > 4000, "\(kind) zoom \(zoom) stop \(TileGPUTests.stop(index)): \(seams)")
            }
        }
        #expect(floor.counters.renderPasses == 2)
    }

    /// A target made for a whole 32x32 terraced map at a zoom, and the view that puts it there: E-TILE-2's, with
    /// room above for three levels.
    static func whole(_ kind: CorpusProjection, zoom: Double) throws -> (view: TileGPUTests.View, target: RenderTarget) {
        let flat = try TileGPUTests.whole(kind, zoom: zoom)
        let lift = Int((3 * Double(-kind.axisK.y) * zoom).rounded(.up))
        return (
            TileGPUTests.View(i: flat.view.i, j: flat.view.j, x: flat.view.x, y: flat.view.y + Double(lift)),
            RenderTarget(width: flat.target.width, height: flat.target.height + lift)
        )
    }

    @Test(.requiresGPU) func `E-ELEV-2 the whole terraced map in one frame and a map far from the origin`() async throws {
        let renderer = try await Self.cliffRenderer(.none)
        for kind in CorpusProjection.allCases {
            // Every tile of the map in one frame, every pixel of it placed inside the outline or outside it.
            let (view, target) = try Self.whole(kind, zoom: 0.5)
            let all = try Self.seams(renderer, kind, zoom: 0.5, x: 0.3, y: 0.6, view: view, target: target, counting: true)
            #expect(all.magenta == 0 && all.stray == 0 && all.odd == 0, "\(kind): \(all)")
            // The outline holds the map's ground and what the raised tiles add above its far edges.
            let area = Double(32 * 32 * kind.tileWidth * kind.tileHeight) * 0.25 * (kind == .orthogonal ? 1 : 0.5)
            #expect(Double(all.inside) > area * 0.98 && Double(all.inside) < area * 1.1, "\(kind): \(all.inside) of \(area)")
            #expect(all.outside > 4000 && all.shown >= all.inside && all.inside + all.outside > target.width * target.height * 97 / 100, "\(kind): \(all)")
            // Far from the origin the vertices are still shared: lattice 4095 at fractional zooms.
            for zoom in [0.763, 1.3, 2.471] {
                let far = try Self.seams(renderer, kind, zoom: zoom, x: 0.4, y: 0.7, side: 8, base: 4088)
                #expect(far.magenta == 0 && far.stray == 0 && far.odd == 0 && far.shown > 4000, "\(kind) zoom \(zoom): \(far)")
            }
            // Tiles smaller than a pixel: the whole map is a few pixels, and still closed.
            let tiny = try Self.seams(renderer, kind, zoom: 1.0 / 16, x: 0.3, y: 0.6, view: TileGPUTests.View(i: 0, j: 0, x: 96, y: 16))
            #expect(tiny.magenta == 0 && tiny.stray == 0 && tiny.odd == 0 && tiny.shown > 100, "\(kind): \(tiny)")
        }
    }

    @Test(.requiresGPU) func `E-ELEV-2 control without cliff faces magenta shows at the steps`() async throws {
        let renderer = try await Self.cliffRenderer(.none)
        for kind in CorpusProjection.allCases {
            // The middle of the map, where plateaus of every level meet.
            let bare = try Self.seams(renderer, kind, zoom: 1.3, x: 0.4, y: 0.7, view: TileGPUTests.stop(24), cliffs: false)
            #expect(bare.magenta > 500 && bare.stray == 0 && bare.odd == 0, "\(kind): \(bare)")
            #expect(renderer.counters.instances == 1024)
            // The control differs from the happy case in the cliffs alone.
            let closed = try Self.seams(renderer, kind, zoom: 1.3, x: 0.4, y: 0.7, view: TileGPUTests.stop(24))
            #expect(closed.magenta == 0 && closed.stray == 0 && closed.odd == 0, "\(kind): \(closed)")
            #expect(renderer.counters.instances == 1024 + Self.faces(kind))
        }
    }

    @Test(.requiresGPU) func `E-ELEV-2 control with vertices snapped per tile magenta shows`() async throws {
        let renderer = try await Self.cliffRenderer(.none)
        var broken = RenderOptions()
        broken.controls.sharedTileVertices = false
        for kind in CorpusProjection.allCases {
            var magenta = 0
            for (index, zoom) in TileGPUTests.zooms.enumerated() where magenta == 0 {
                let offset = TileGPUTests.offset(index)
                magenta = try Self.seams(renderer, kind, zoom: zoom, x: offset.x, y: offset.y, options: broken, view: TileGPUTests.stop(index)).magenta
            }
            #expect(magenta > 0, "\(kind)")
            // The control differs from the happy case in the vertices alone.
            #expect(try Self.seams(renderer, kind, zoom: 1.013, x: 0.1, y: 0).magenta == 0, "\(kind)")
        }
    }

    @Test(.requiresGPU) func `E-ELEV-2 control a tile left out of the terraced map shows`() async throws {
        let renderer = try await Self.cliffRenderer(.none)
        for kind in CorpusProjection.allCases {
            // The map's first tile lies on the ground at its far corner: nothing stands behind it to cover the hole.
            #expect(Self.terrace(0, 0) == 0 && TileGPUTests.stop(0).i == 0 && TileGPUTests.stop(0).j == 0)
            let holed = try Self.seams(renderer, kind, zoom: 1.3, x: 0.4, y: 0.7, view: TileGPUTests.stop(0), hole: (0, 0))
            #expect(holed.magenta > 500 && holed.stray == 0, "\(kind): \(holed)")
            #expect(try Self.seams(renderer, kind, zoom: 1.3, x: 0.4, y: 0.7, view: TileGPUTests.stop(0)).magenta == 0, "\(kind)")
        }
    }

    /// A 6x6 map with steps of every size in every direction, a pit, a ridge and single raised tiles: the map of
    /// the catalogue's `tiles-terrace` (HE-148), which the scene and this test read from one place.
    static let small = HarnessScene.terraceLevels

    /// The colour of the top of tile (i, j) and of its cliff: no two surfaces of the map share one.
    static func topColor(_ i: Int, _ j: Int) -> RGBA8 {
        HarnessScene.terraceTopColor(i, j)
    }

    static func cliffColor(_ i: Int, _ j: Int) -> RGBA8 {
        HarnessScene.terraceCliffColor(i, j)
    }

    static func color(of surface: Surface?) -> RGBA8 {
        guard let surface else { return .black }
        return surface.top ? topColor(surface.i, surface.j) : cliffColor(surface.i, surface.j)
    }

    static let stepCases: [(zoom: Double, x: Double, y: Double)] = [
        (1, 0, 0), (1, 0.5, 0.5), (0.5, 0.25, 0.75), (0.737, 0.1, 0.9), (1.013, 0.3, 0.3), (2.37, 0.7, 0.2),
    ]

    static func stepProjection(_ kind: CorpusProjection, _ place: (zoom: Double, x: Double, y: Double)) throws -> GridProjection {
        let start = kind == .orthogonal ? WorldPoint(x: 32 + place.x, y: 56 + place.y) : WorldPoint(x: 128 + place.x, y: 52 + place.y)
        return try ElevationPlanTests.projection(kind, zoom: place.zoom, origin: start)
    }

    static func stepTiles(cliffs: Bool = true) -> [Tile] {
        HarnessScene.terraceTiles(cliffs: cliffs)
    }

    /// How `image` compares with what the test's scan says each pixel shows: pixels the scan is sure of (the
    /// same surface at the centre and all around it) that show another colour, and pixels near an edge that
    /// show none of the surfaces that meet there.
    static func judge(_ image: PixelImage, _ map: Terrace) throws -> (judged: Int, wrong: Int, strayed: Int, tops: Int, cliffs: Int, clear: Int) {
        var judged = 0, wrong = 0, strayed = 0, tops = 0, cliffs = 0, clear = 0
        for y in 0..<image.height {
            for x in 0..<image.width {
                let pixel = try #require(image[x, y])
                let centre = WorldPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                let here = map.surface(at: centre)
                let near = Terrace.around(centre).map { map.surface(at: $0) }
                if near.allSatisfy({ $0 == here }) {
                    judged += 1
                    if pixel != color(of: here) { wrong += 1 }
                    if let here {
                        if here.top { tops += 1 } else { cliffs += 1 }
                    } else {
                        clear += 1
                    }
                } else if pixel != color(of: here) && !near.contains(where: { pixel == color(of: $0) }) {
                    strayed += 1
                }
            }
        }
        return (judged, wrong, strayed, tops, cliffs, clear)
    }

    @Test(.requiresGPU) func `E-ELEV-2 a higher tile's cliff face covers the step`() async throws {
        // No two surfaces of the map are one colour, and none is the clear colour.
        let colors = (0..<36).flatMap { [Self.topColor($0 % 6, $0 / 6), Self.cliffColor($0 % 6, $0 / 6)] } + [.black]
        #expect(Set(colors).count == 73 && Set(Self.small.flatMap { $0 }) == [0, 1, 2, 3] && Self.small.allSatisfy { $0.count == 6 })
        var random = SplitMix64(seed: 0xE1E7_0006)
        let single = try await HarnessGPU.makeRenderer()
        let floor = try await HarnessGPU.makeRenderer(restrictions: .floor)
        for kind in CorpusProjection.allCases {
            var judged = 0, tops = 0, cliffs = 0, clear = 0
            for place in Self.stepCases {
                let projection = try Self.stepProjection(kind, place)
                let map = Terrace(projection, width: 6, height: 6) { Self.small[$1][$0] }
                let inOrder = Self.stepTiles()
                let image = try single.render(FrameDescription(clearColor: .black, projection: projection, tiles: inOrder), target: Self.target)
                // Every pixel shows the surface the view ray through it meets first: the nearer tile over the
                // farther, a top over what is behind it, a cliff over the step down to the tile in front.
                let result = try Self.judge(image, map)
                #expect(result.wrong == 0 && result.strayed == 0, "\(kind) zoom \(place.zoom) offset \(place.x), \(place.y): \(result)")
                judged += result.judged
                tops += result.tops
                cliffs += result.cliffs
                clear += result.clear
                // However the tiles are submitted, nearest first or in any order, it is the same picture, on
                // both pass layouts.
                for tiles in [Array(inOrder.reversed()), inOrder.shuffled(using: &random)] {
                    let frame = FrameDescription(clearColor: .black, projection: projection, tiles: tiles)
                    #expect(try single.render(frame, target: Self.target) == image, "\(kind) zoom \(place.zoom)")
                    #expect(try floor.render(frame, target: Self.target) == image, "\(kind) zoom \(place.zoom)")
                }
            }
            #expect(judged > 6 * 30_000 && tops > 40_000 && cliffs > 10_000 && clear > 10_000, "\(kind): \(judged) judged, \(tops) tops, \(cliffs) cliffs, \(clear) clear")
        }
        #expect(single.counters.renderPasses == 1 && floor.counters.renderPasses == 2)
    }

    @Test(.requiresGPU) func `E-ELEV-2 control without cliff faces or on levels of another map the scan disagrees`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        for kind in CorpusProjection.allCases {
            let place = Self.stepCases[3]
            let projection = try Self.stepProjection(kind, place)
            let map = Terrace(projection, width: 6, height: 6) { Self.small[$1][$0] }
            // Without the cliffs the steps show what is behind them.
            let bare = try renderer.render(FrameDescription(clearColor: .black, projection: projection, tiles: Self.stepTiles(cliffs: false)), target: Self.target)
            #expect(try Self.judge(bare, map).wrong > 1000, "\(kind)")
            // The same tiles against the levels of the map turned over: tops and cliffs are elsewhere.
            let image = try renderer.render(FrameDescription(clearColor: .black, projection: projection, tiles: Self.stepTiles()), target: Self.target)
            let turned = Terrace(projection, width: 6, height: 6) { Self.small[$0][$1] }
            #expect(try Self.judge(image, turned).wrong > 1000, "\(kind)")
            // Every tile on the ground is another picture too.
            let flat = Self.stepTiles().map { tile -> Tile in
                var ground = tile
                ground.level = 0
                return ground
            }
            #expect(try Self.judge(try renderer.render(FrameDescription(clearColor: .black, projection: projection, tiles: flat), target: Self.target), map).wrong > 1000, "\(kind)")
            // The control differs from the happy case in that alone.
            let result = try Self.judge(image, map)
            #expect(result.wrong == 0 && result.strayed == 0 && result.judged > 30_000, "\(kind): \(result)")
        }
    }

    // MARK: E-ELEV-3

    /// `projection` with its height vector `lift` times as long.
    static func lifted(_ projection: GridProjection, by lift: Double) throws -> GridProjection {
        try GridProjection(
            i: projection.i, j: projection.j, k: WorldVector(x: projection.k.x * lift, y: projection.k.y * lift), origin: projection.origin,
            outline: projection.outline)
    }

    @Test(.requiresGPU) func `E-ELEV-3 every flat scene renders byte-identically`() async throws {
        // Every scene but the one that is not flat: the terrace (HE-148), whose picture is the height vector's.
        let catalogue = try HarnessScene.catalogue()
        let scenes = catalogue.filter { scene in scene.frame(.zero).tiles.allSatisfy { $0.level == 0 } }
        #expect(catalogue.filter { scene in !scenes.contains { $0.name == scene.name } }.map(\.name) == ["tiles-terrace"])
        #expect(scenes.count == 10 && scenes.contains { $0.name == "tiles-flat" } && scenes.contains { $0.name == "tiles-flat-layered" })
        let corpus = try CorpusProjection.allCases.map { try $0.grid(origin: GridGPUTests.origin) }
        for (restrictions, passCount) in bothPassLayouts {
            for scene in scenes {
                let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
                defer { #expect(renderer.counters.renderPasses == passCount, "\(scene.name) \(restrictions)") }
                try scene.load(into: renderer)
                for seconds in [0, 0.6, 2.3] {
                    let frame = scene.frame(EngineTime(seconds: seconds))
                    // Flat: nothing of the scene is off the ground.
                    #expect(frame.tiles.allSatisfy { $0.level == 0 && $0.cliff == nil } && frame.sprites.allSatisfy { ($0.grid?.h ?? 0) == 0 }, "\(scene.name)")
                    let plain = try renderer.render(frame, target: scene.target)
                    var variants = [FrameDescription]()
                    if let projection = frame.projection {
                        // With nothing off the ground the height vector is read by the depth key alone, which a
                        // vector twice or half as long orders the same way.
                        for lift in [2.0, 0.5] {
                            var other = frame
                            other.projection = try Self.lifted(projection, by: lift)
                            variants.append(other)
                        }
                    } else {
                        // A scene without a grid, on each test projection with its height vector.
                        for projection in corpus {
                            var attached = frame
                            attached.projection = projection
                            variants.append(attached)
                        }
                    }
                    for variant in variants {
                        let image = try renderer.render(variant, target: scene.target)
                        #expect(image.sha256 == plain.sha256, "\(scene.name) at \(seconds) \(restrictions)")
                        #expect(image.bytes == plain.bytes)
                    }
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-ELEV-3 flat tiles on a projection with a height vector are E-TILE-1's picture`() async throws {
        for layout in bothPassLayouts {
            let renderer = try await TileGPUTests.numberedRenderer(layout.restrictions)
            for kind in CorpusProjection.allCases {
                let images = try TileGPUTests.numberedImages(kind)
                // E-TILE-1's analytic reference, from the footprints alone.
                let expected = try Self.reference(kind, Self.uniform(0), images: images)
                #expect(expected.covered == 9 * Self.footprint(kind) && expected.most == 1)
                // Level 0 written out, cliff art on every tile, and the height vector at any length.
                for lift in [1.0, 0, -3] {
                    let frame = try Self.frame(kind, Self.uniform(0), lift: lift, cliff: .texture(TileGPUTests.tileTexture(17, kind)))
                    #expect(frame.tiles.allSatisfy { $0.level == 0 && $0.cliff != nil })
                    let image = try renderer.render(frame, target: Self.target)
                    #expect(try matchesExactly(image, expected.image), "\(kind) lift \(lift) \(layout.restrictions)")
                    #expect(image.sha256 == expected.image.sha256)
                    // Nine tiles are nine instances in one draw, as they were: no face is drawn on the ground.
                    #expect(renderer.counters.instances == 9 && renderer.counters.draws == 2 && renderer.counters.renderPasses == layout.passes)
                }
                // Submitted last first it is the same picture: tiles on the ground lie beside each other.
                var reversed = try Self.frame(kind, Self.uniform(0))
                reversed.tiles.reverse()
                #expect(try matchesExactly(try renderer.render(reversed, target: Self.target), expected.image), "\(kind)")
            }
        }
    }

    @Test(.requiresGPU) func `E-ELEV-3 control a tile that is raised changes the bytes`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await TileGPUTests.numberedRenderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for kind in CorpusProjection.allCases {
                let images = try TileGPUTests.numberedImages(kind)
                let expected = try Self.reference(kind, Self.uniform(0), images: images).image
                let flat = try Self.frame(kind, Self.uniform(0), cliff: .texture(TileGPUTests.tileTexture(17, kind)))
                #expect(try matchesExactly(try renderer.render(flat, target: Self.target), expected))
                // The control: one tile one level up, and the elevation path shows, with its cliff and without.
                for cliff in [true, false] {
                    var raised = flat
                    raised.tiles[4].level = 1
                    if !cliff { raised.tiles[4].cliff = nil }
                    let image = try renderer.render(raised, target: Self.target)
                    #expect(image.sha256 != expected.sha256, "\(kind) \(restrictions)")
                    #expect(try !matchesExactly(image, expected))
                    #expect(renderer.counters.instances == 9 + (cliff ? (kind == .orthogonal ? 1 : 2) : 0))
                }
            }
            // And a sprite off the ground is another picture than the sprite on it.
            let boxes = try await GridGPUTests.renderer(restrictions)
            for kind in CorpusProjection.allCases {
                let onGround = try boxes.render(try GridGPUTests.frames(kind, at: [GridPoint(i: 1, j: 1)]).onGrid, target: GridGPUTests.target)
                let lifted = try boxes.render(try GridGPUTests.frames(kind, at: [GridPoint(i: 1, j: 1, h: 0.5)]).onGrid, target: GridGPUTests.target)
                #expect(onGround.sha256 != lifted.sha256, "\(kind) \(restrictions)")
            }
        }
    }
}
