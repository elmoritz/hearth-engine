import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-TILE-1..5 on a real device: tiles cover the plane exactly once, without seams or bleed at any zoom and
/// offset, with per-tile overlays, dimming and crossfades. Every comparison is against a value computed here.
@Suite struct TileGPUTests {
    static let target = RenderTarget(width: 208, height: 112)
    static let ground = RGBA8(40, 90, 160)
    /// One step of a byte: what a blend in half floats, encoded once, may differ by from the same sum in `Float`.
    static let oneStep = NearExactTolerance(typicalDelta: 1, typicalPerMille: 1000, maximumDelta: 1)
    /// Pixel centres nearer than this to an edge are not judged for which side they are on: the rasteriser
    /// works in sub-pixel steps, and a centre on an edge belongs to either side by its fill rule.
    static let margin = 0.125

    static func projection(_ kind: CorpusProjection, zoom: Double = 1, origin: WorldPoint) throws -> GridProjection {
        try TilePlanTests.projection(kind, zoom: zoom, origin: origin)
    }

    static func map(_ width: Int, _ height: Int, _ tile: (Int, Int) -> Tile) -> [Tile] {
        (0..<height).flatMap { j in (0..<width).map { i in tile(i, j) } }
    }

    /// Where a pixel centre lies on a map of `width` by `height` tiles from lattice (0, 0), by the inverse
    /// projection in `Double`.
    struct Lattice {
        let projection: GridProjection
        let width: Int
        let height: Int
        /// Pixels per tile across an edge that runs along `j`, and along `i`.
        let acrossI: Double
        let acrossJ: Double

        init(_ projection: GridProjection, width: Int, height: Int) {
            self.projection = projection
            self.width = width
            self.height = height
            let area = abs(projection.i.x * projection.j.y - projection.i.y * projection.j.x)
            acrossI = area / (projection.j.x * projection.j.x + projection.j.y * projection.j.y).squareRoot()
            acrossJ = area / (projection.i.x * projection.i.x + projection.i.y * projection.i.y).squareRoot()
        }

        func point(x: Int, y: Int) -> GridPoint {
            projection.gridPoint(at: WorldPoint(x: Double(x) + 0.5, y: Double(y) + 0.5))
        }

        /// 1 inside the map's outline by the margin, -1 outside it by the margin, 0 too near its edge to say.
        func side(x: Int, y: Int) -> Int {
            let point = point(x: x, y: y)
            let distances = [point.i * acrossI, (Double(width) - point.i) * acrossI, point.j * acrossJ, (Double(height) - point.j) * acrossJ]
            if distances.allSatisfy({ $0 >= TileGPUTests.margin }) { return 1 }
            return distances.contains { $0 <= -TileGPUTests.margin } ? -1 : 0
        }

        /// The tile whose outline holds the pixel centre by the margin; nil outside the map and near any edge.
        func tile(x: Int, y: Int) -> (i: Int, j: Int)? {
            let point = point(x: x, y: y)
            let i = point.i.rounded(.down), j = point.j.rounded(.down)
            guard i >= 0, j >= 0, i < Double(width), j < Double(height) else { return nil }
            let distances = [(point.i - i) * acrossI, (i + 1 - point.i) * acrossI, (point.j - j) * acrossJ, (j + 1 - point.j) * acrossJ]
            return distances.allSatisfy { $0 >= TileGPUTests.margin } ? (Int(i), Int(j)) : nil
        }

        /// The tiles a pixel centre may belong to by the rasteriser's fill rule: every tile whose outline, widened
        /// by the margin, holds it. One for a centre inside a tile, the two across an edge, up to four around a
        /// vertex. `clear` when what lies outside the map, widened the same way, holds it too.
        func candidates(x: Int, y: Int) -> (tiles: [(i: Int, j: Int)], clear: Bool) {
            let point = point(x: x, y: y)
            let reachI = TileGPUTests.margin / acrossI, reachJ = TileGPUTests.margin / acrossJ
            var tiles = [(i: Int, j: Int)]()
            var clear = false
            for j in Int((point.j - reachJ).rounded(.down))...Int((point.j + reachJ).rounded(.down)) {
                for i in Int((point.i - reachI).rounded(.down))...Int((point.i + reachI).rounded(.down)) {
                    if i >= 0, j >= 0, i < width, j < height {
                        tiles.append((i, j))
                    } else {
                        clear = true
                    }
                }
            }
            return (tiles, clear)
        }
    }

    // MARK: E-TILE-1

    static func numberedOrigin(_ kind: CorpusProjection) -> (x: Int, y: Int) {
        kind == .orthogonal ? (56, 8) : (104, 8)
    }

    static func tileTexture(_ number: Int, _ kind: CorpusProjection) -> TextureID {
        TextureID(SyntheticCorpus.tileName(number, kind))
    }

    /// A renderer holding the eighteen numbered tiles of every projection the tests draw.
    static func numberedRenderer(_ restrictions: GPURestrictions) async throws -> OffscreenRenderer {
        let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
        for kind in CorpusProjection.allCases {
            for number in 0..<18 {
                try renderer.setTexture(tileTexture(number, kind), image: try SyntheticCorpus.numberedTile(number, projection: kind))
            }
        }
        return renderer
    }

    /// The 3x3 map of `kind` at whole pixels: tile (i, j) built by `tile` from its number, `j * 3 + i`.
    static func numbered(_ kind: CorpusProjection, _ tile: (LatticePoint, Int) -> Tile) throws -> FrameDescription {
        let origin = numberedOrigin(kind)
        let projection = try Self.projection(kind, origin: WorldPoint(x: Double(origin.x), y: Double(origin.y)))
        return FrameDescription(clearColor: ground, projection: projection, tiles: map(3, 3) { i, j in tile(LatticePoint(i: i, j: j), j * 3 + i) })
    }

    /// Where pixel (x, y) lies in the 3x3 map of `kind` at whole pixels, in integers: the tile whose footprint
    /// holds it, the pixel's place in that tile's box, and how many tiles hold it.
    static func hit(_ kind: CorpusProjection, x: Int, y: Int) -> (number: Int, x: Int, y: Int, count: Int)? {
        let origin = numberedOrigin(kind)
        var found: (number: Int, x: Int, y: Int, count: Int)?
        for j in 0..<3 {
            for i in 0..<3 {
                let boxX = origin.x + i * kind.axisI.x + j * kind.axisJ.x - (kind == .orthogonal ? 0 : kind.tileWidth / 2)
                let boxY = origin.y + i * kind.axisI.y + j * kind.axisJ.y
                if kind.covers(x: x - boxX, y: y - boxY) {
                    found = (j * 3 + i, x - boxX, y - boxY, (found?.count ?? 0) + 1)
                }
            }
        }
        return found
    }

    /// The analytic reference of the numbered map: every pixel from the one tile that holds it, by `pixel`, over
    /// the ground. Also how many pixels the map covers and the most tiles any pixel lies in.
    static func reference(_ kind: CorpusProjection, _ pixel: (_ number: Int, _ x: Int, _ y: Int) throws -> RGBA8) throws -> (image: PixelImage, covered: Int, most: Int) {
        var image = try PixelImage(width: target.width, height: target.height, filledWith: ground)
        var covered = 0, most = 0
        for y in 0..<target.height {
            for x in 0..<target.width {
                guard let hit = hit(kind, x: x, y: y) else { continue }
                covered += 1
                most = max(most, hit.count)
                image.set(x: x, y: y, to: try pixel(hit.number, hit.x, hit.y))
            }
        }
        return (image, covered, most)
    }

    /// The numbered tiles of `kind`, read once.
    static func numberedImages(_ kind: CorpusProjection) throws -> [PixelImage] {
        try (0..<18).map { try SyntheticCorpus.numberedTile($0, projection: kind) }
    }

    @Test(.requiresGPU) func `E-TILE-1 a 3x3 repeat of numbered tiles matches the analytic reference`() async throws {
        for layout in bothPassLayouts {
            let renderer = try await Self.numberedRenderer(layout.restrictions)
            for kind in CorpusProjection.allCases {
                let images = try Self.numberedImages(kind)
                let expected = try Self.reference(kind) { number, x, y in try #require(images[number][x, y]) }
                // The reference itself: nine footprints, and no pixel in two of them.
                let footprint = (0..<kind.tileHeight).reduce(0) { sum, y in sum + (0..<kind.tileWidth).filter { kind.covers(x: $0, y: y) }.count }
                #expect(expected.covered == 9 * footprint && expected.most == 1, "\(kind)")
                let frame = try Self.numbered(kind) { at, number in Tile(at: at, fill: .texture(Self.tileTexture(number, kind))) }
                let image = try renderer.render(frame, target: Self.target)
                #expect(try matchesExactly(image, expected.image), "\(kind) \(layout.restrictions)")
                #expect(image.sha256 == expected.image.sha256)
                #expect(renderer.counters.renderPasses == layout.passes && renderer.counters.instances == 9)
                // Nine tiles of nine pages are one draw, and the final stage.
                #expect(renderer.counters.draws == 2, "\(kind)")
            }
        }
    }

    @Test(.requiresGPU) func `E-TILE-1 control tiles drawn as their rectangles do not match`() async throws {
        let renderer = try await Self.numberedRenderer(.none)
        for kind in [CorpusProjection.diamond48x28, .diamond2to1] {
            let images = try Self.numberedImages(kind)
            let expected = try Self.reference(kind) { number, x, y in try #require(images[number][x, y]) }
            // The tile map of rectangles: each texture over its box, opaque, its corners over its neighbours.
            let origin = Self.numberedOrigin(kind)
            var quads = [Quad]()
            for j in 0..<3 {
                for i in 0..<3 {
                    quads.append(Quad(
                        x: Float(origin.x + i * kind.axisI.x + j * kind.axisJ.x - kind.tileWidth / 2), y: Float(origin.y + i * kind.axisI.y + j * kind.axisJ.y),
                        width: Float(kind.tileWidth), height: Float(kind.tileHeight), texture: Self.tileTexture(j * 3 + i, kind)))
                }
            }
            let image = try renderer.render(FrameDescription(clearColor: Self.ground, quads: quads), target: Self.target)
            #expect(try !matchesExactly(image, expected.image), "\(kind)")
            // The control differs from the happy case in the geometry alone.
            let frame = try Self.numbered(kind) { at, number in Tile(at: at, fill: .texture(Self.tileTexture(number, kind))) }
            #expect(try matchesExactly(try renderer.render(frame, target: Self.target), expected.image))
        }
    }

    @Test(.requiresGPU) func `E-TILE-1 control tiles on transposed lattice points do not match`() async throws {
        let renderer = try await Self.numberedRenderer(.none)
        for kind in CorpusProjection.allCases {
            let images = try Self.numberedImages(kind)
            let expected = try Self.reference(kind) { number, x, y in try #require(images[number][x, y]) }
            let frame = try Self.numbered(kind) { at, number in Tile(at: LatticePoint(i: at.j, j: at.i), fill: .texture(Self.tileTexture(number, kind))) }
            #expect(try !matchesExactly(try renderer.render(frame, target: Self.target), expected.image), "\(kind)")
        }
    }

    /// The zooms and offsets a map is held to exact single coverage at: the whole pixel, the half pixel where a
    /// 2:1 edge runs through pixel centres, and fractions of both.
    static let coverageCases: [(zoom: Double, x: Double, y: Double)] = [
        (1, 0, 0), (1, 0.5, 0.5), (1, 0.5, 0), (0.5, 0.25, 0.75), (0.737, 0.1, 0.9), (1.013, 0.3, 0.3), (2, 0.5, 0.5), (2.37, 0.7, 0.2), (2.996, 0.9, 0.4),
    ]

    /// A 6x6 map of black tiles, each under one half-transparent overlay: a pixel shows how often it was covered.
    static func coverage(_ kind: CorpusProjection, zoom: Double, x: Double, y: Double) throws -> (frame: FrameDescription, lattice: Lattice) {
        let start = kind == .orthogonal ? WorldPoint(x: 8 + x, y: 6 + y) : WorldPoint(x: 104 + x, y: 6 + y)
        let projection = try Self.projection(kind, zoom: zoom, origin: start)
        let tiles = map(6, 6) { i, j in Tile(at: LatticePoint(i: i, j: j), fill: .color(.black), overlay: .color(RGBA8(90, 90, 90, 128))) }
        return (FrameDescription(clearColor: .magenta, projection: projection, tiles: tiles), Lattice(projection, width: 6, height: 6))
    }

    @Test(.requiresGPU) func `E-TILE-1 at fractional zooms every map pixel is covered exactly once`() async throws {
        let once = RGBA8(90, 90, 90, 128).composited(over: .black)
        let twice = RGBA8(90, 90, 90, 128).composited(over: once)
        #expect(once == RGBA8(90, 90, 90, 255) && Int(twice.r) > Int(once.r) + 10)
        for layout in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: layout.restrictions)
            for kind in CorpusProjection.allCases {
                for place in Self.coverageCases {
                    let (frame, lattice) = try Self.coverage(kind, zoom: place.zoom, x: place.x, y: place.y)
                    let image = try renderer.render(frame, target: Self.target)
                    var inside = 0, outside = 0, wrong = 0
                    for y in 0..<Self.target.height {
                        for x in 0..<Self.target.width {
                            switch lattice.side(x: x, y: y) {
                            case 1:
                                inside += 1
                                // Covered by one ground and one overlay: not the clear colour, not the overlay twice.
                                if image[x, y] != once { wrong += 1 }
                            case -1:
                                outside += 1
                                if image[x, y] != .magenta { wrong += 1 }
                            default:
                                // On the map's own edge a pixel is the map's or the clear colour, never anything else.
                                if image[x, y] != once && image[x, y] != .magenta { wrong += 1 }
                            }
                        }
                    }
                    #expect(wrong == 0, "\(kind) zoom \(place.zoom) offset \(place.x), \(place.y) \(layout.restrictions)")
                    #expect(inside > 1000 && outside > 500, "\(kind) zoom \(place.zoom)")
                }
            }
            #expect(renderer.counters.renderPasses == layout.passes)
        }
    }

    // MARK: E-TILE-2

    /// Zoom 0.5 to 2.996 in steps of 0.013: the catalogue's sweep, 193 zooms.
    static let zooms: [Double] = (0..<193).map { 0.5 + Double($0) * 0.013 }
    static let grey = RGBA8(128, 128, 128)
    static let seamTarget = RenderTarget(width: 192, height: 128)

    struct Seams {
        var inside = 0
        var outside = 0
        /// Pixels inside the map's outline further than 1/255 from the grey: magenta showing.
        var magenta = 0
        /// Pixels outside it that are not the clear colour.
        var stray = 0
        /// Tiles with a judged pixel inside their own outline; counted only when asked for.
        var reached = 0
    }

    /// Where a frame's window looks: the point of the map `i` and `j` tiles from its first corner lies at pixel
    /// (`x`, `y`) of the target, before the frame's offset. A frame judges the pixels of its window and no others.
    struct View {
        var i: Double
        var j: Double
        var x: Double
        var y: Double
    }

    /// The map's first corner near the top of the window, and what lies inside the map from there.
    static func first(_ kind: CorpusProjection) -> View {
        kind == .orthogonal ? View(i: 0, j: 0, x: 8, y: 8) : View(i: 0, j: 0, x: 96, y: 8)
    }

    /// Seven lattice lines of a 32x32 map along each axis: both ends, the middle and two between on either side.
    static let stopLines: [Double] = [0, 5, 11, 16, 21, 27, 32]

    /// The window of the `index`th step of a sweep: its centre on one of the 49 points where the stop lines
    /// cross (the map's four corners, the middles of its edges and its centre among them), taken in turn. 49 and
    /// the hundred offsets share no factor, so a stop meets a different offset every time it comes round.
    static func stop(_ index: Int) -> View {
        View(i: stopLines[index % 7], j: stopLines[index / 7 % 7], x: Double(seamTarget.width / 2), y: Double(seamTarget.height / 2))
    }

    /// Whether the window of a stop shows the map's own outline: the stop lies on it.
    static func onOutline(_ view: View) -> Bool {
        view.i == 0 || view.i == 32 || view.j == 0 || view.j == 32
    }

    /// 32x32 grey tiles from lattice `base` over a magenta clear, at a zoom and an offset in pixels, counted
    /// over the window of `view` (the map's first corner without one).
    static func seams(
        _ renderer: OffscreenRenderer, _ kind: CorpusProjection, zoom: Double, x: Double, y: Double, options: RenderOptions = RenderOptions(),
        side: Int = 32, base: Int = 0, view: View? = nil, target: RenderTarget = seamTarget, countingTiles: Bool = false,
        hole: (i: Int, j: Int)? = nil
    ) throws -> Seams {
        let view = view ?? first(kind)
        let unit = try Self.projection(kind, zoom: zoom, origin: .zero)
        // Where the map's first corner is, for the point the view names to lie where it says.
        let seen = unit.worldPoint(of: GridPoint(i: view.i, j: view.j, h: 0))
        let corner = WorldPoint(x: view.x + x - seen.x, y: view.y + y - seen.y)
        // A map that starts at lattice `base` has its origin that many tiles back, so the corner stays where it is.
        let shift = unit.worldPoint(of: LatticePoint(i: base, j: base))
        let projection = try Self.projection(kind, zoom: zoom, origin: WorldPoint(x: corner.x - shift.x, y: corner.y - shift.y))
        // `hole` (the controls') leaves one tile of the map out: the clear colour shows there and nowhere else.
        let tiles = map(side, side) { i, j in Tile(at: LatticePoint(i: base + i, j: base + j), fill: .color(grey)) }
            .filter { tile in hole.map { tile.at != LatticePoint(i: base + $0.i, j: base + $0.j) } ?? true }
        let image = try renderer.render(FrameDescription(clearColor: .magenta, projection: projection, tiles: tiles), target: target, options: options)
        // The same map seen from lattice (0, 0), for the test's own arithmetic.
        let lattice = Lattice(try Self.projection(kind, zoom: zoom, origin: corner), width: side, height: side)
        var seams = Seams()
        var reached = [Bool](repeating: false, count: countingTiles ? side * side : 0)
        image.bytes.withUnsafeBufferPointer { pixels in
            for y in 0..<target.height {
                for x in 0..<target.width {
                    let at = (y * target.width + x) * 4
                    let r = Int(pixels[at]), g = Int(pixels[at + 1]), b = Int(pixels[at + 2]), a = Int(pixels[at + 3])
                    switch lattice.side(x: x, y: y) {
                    case 1:
                        seams.inside += 1
                        if abs(r - 128) > 1 || abs(g - 128) > 1 || abs(b - 128) > 1 || a != 255 { seams.magenta += 1 }
                        if countingTiles, let tile = lattice.tile(x: x, y: y) { reached[tile.j * side + tile.i] = true }
                    case -1:
                        seams.outside += 1
                        if r != 255 || g != 0 || b != 255 || a != 255 { seams.stray += 1 }
                    default:
                        break
                    }
                }
            }
        }
        seams.reached = reached.filter { $0 }.count
        return seams
    }

    /// The offset of the `index`th step of a sweep: the hundred offsets of the 0.1 px grid, taken in turn.
    static func offset(_ index: Int) -> (x: Double, y: Double) {
        (Double(index % 10) / 10, Double(index / 10 % 10) / 10)
    }

    @Test(.requiresGPU) func `E-TILE-2 no magenta inside the map at any zoom and offset`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        #expect(Self.zooms.count == 193 && abs(Self.zooms[192] - 2.996) < 1e-9 && Self.zooms[0] == 0.5)
        #expect(Set((0..<193).map { "\(Self.offset($0))" }).count == 100)
        #expect(Self.offset(37).x == 0.7 && Self.offset(37).y == 0.3 && Self.offset(192).x == 0.2 && Self.offset(192).y == 0.9)
        // The window moves over the whole map: 49 stops, its corners, the middles of its edges and its centre among them.
        let stops = (0..<193).map { Self.stop($0) }
        #expect(Set(stops.map { "\($0.i) \($0.j)" }).count == 49 && stops.allSatisfy { $0.x == 96 && $0.y == 64 })
        for point in [(0.0, 0.0), (32, 0), (0, 32), (32, 32), (16, 16), (16, 0), (0, 16), (32, 16), (16, 32)] {
            #expect(stops.contains { $0.i == point.0 && $0.j == point.1 }, "\(point)")
        }
        #expect(Self.stop(0).i == 0 && Self.stop(0).j == 0 && Self.stop(6).i == 32 && Self.stop(6).j == 0 && Self.stop(45).i == 16 && Self.stop(45).j == 32)
        #expect(Self.stop(49).i == 0 && Self.stop(49).j == 0 && Self.stop(100).i == 11 && Self.stop(100).j == 0 && Self.stop(192).i == 16 && Self.stop(192).j == 32)
        #expect(Self.onOutline(Self.stop(0)) && Self.onOutline(Self.stop(6)) && Self.onOutline(Self.stop(45)) && Self.onOutline(Self.stop(7)) && !Self.onOutline(Self.stop(8)))
        #expect(stops.filter(Self.onOutline).count > 90 && stops.filter { !Self.onOutline($0) }.count > 90)
        for kind in CorpusProjection.allCases {
            var inside = 0
            for (index, zoom) in Self.zooms.enumerated() {
                let offset = Self.offset(index)
                let seams = try Self.seams(renderer, kind, zoom: zoom, x: offset.x, y: offset.y, view: stops[index])
                #expect(seams.magenta == 0, "\(kind) zoom \(zoom) offset \(offset) stop \(stops[index]): \(seams.magenta) pixels show magenta")
                #expect(seams.stray == 0, "\(kind) zoom \(zoom) offset \(offset) stop \(stops[index])")
                #expect(seams.inside > 4000, "\(kind) zoom \(zoom) stop \(stops[index])")
                // On the map's outline the window shows the clear colour beside the map, and it is judged too.
                #expect(seams.outside > 500 || !Self.onOutline(stops[index]), "\(kind) zoom \(zoom) stop \(stops[index])")
                inside += seams.inside
            }
            #expect(inside > 193 * 4000)
        }
        // 1024 tiles are one draw, and the final stage.
        #expect(renderer.counters.draws == 2 && renderer.counters.instances == 1024)
    }

    @Test(.requiresGPU) func `E-TILE-2 all hundred offsets at zoom 1 and at one further zoom`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        // Zoom 1 is where edges run through pixel centres; the others are the ends of the sweep and a step past 1.
        for (kind, zoom) in zip(CorpusProjection.allCases + CorpusProjection.allCases, [1, 1, 1, 0.5, 2.996, 1.007]) {
            for index in 0..<100 {
                let offset = Self.offset(index)
                // The window moves here too: every stop at two offsets or three.
                let seams = try Self.seams(renderer, kind, zoom: zoom, x: offset.x, y: offset.y, view: Self.stop(index))
                #expect(seams.magenta == 0 && seams.stray == 0, "\(kind) zoom \(zoom) offset \(offset) stop \(Self.stop(index))")
                #expect(seams.inside > 4000)
            }
        }
    }

    /// A target made for a whole 32x32 map at a zoom, and the view that puts the map in it: the box of the
    /// map's four corners, 8 px inside the target.
    static func whole(_ kind: CorpusProjection, zoom: Double) throws -> (view: View, target: RenderTarget) {
        let unit = try Self.projection(kind, zoom: zoom, origin: .zero)
        let corners = [(0, 0), (32, 0), (32, 32), (0, 32)].map { unit.worldPoint(of: LatticePoint(i: $0.0, j: $0.1)) }
        let left = try #require(corners.map(\.x).min()), right = try #require(corners.map(\.x).max())
        let top = try #require(corners.map(\.y).min()), bottom = try #require(corners.map(\.y).max())
        let target = RenderTarget(width: Int((right - left).rounded(.up)) + 17, height: Int((bottom - top).rounded(.up)) + 17)
        return (View(i: 0, j: 0, x: 8 - left, y: 8 - top), target)
    }

    @Test(.requiresGPU) func `E-TILE-2 control a tile left out far from the first corner shows where the window goes`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        for kind in CorpusProjection.allCases {
            // The last tile of the map, at its far corner: stop 48. The window at the first corner cannot see it.
            #expect(Self.stop(48).i == 32 && Self.stop(48).j == 32)
            let there = try Self.seams(renderer, kind, zoom: 1.3, x: 0.4, y: 0.7, view: Self.stop(48), hole: (31, 31))
            #expect(there.magenta > 500 && there.stray == 0, "\(kind): \(there.magenta)")
            #expect(try Self.seams(renderer, kind, zoom: 1.3, x: 0.4, y: 0.7, hole: (31, 31)).magenta == 0, "\(kind)")
            // The control differs from the happy case in the one tile alone.
            #expect(try Self.seams(renderer, kind, zoom: 1.3, x: 0.4, y: 0.7, view: Self.stop(48)).magenta == 0, "\(kind)")
            #expect(renderer.counters.instances == 1024)
            // A tile in the middle of the map, which no corner's window reaches at this zoom, shows at the centre stop.
            let middle = try Self.seams(renderer, kind, zoom: 2.2, x: 0.1, y: 0.2, view: Self.stop(24), hole: (16, 16))
            #expect(Self.stop(24).i == 16 && Self.stop(24).j == 16 && middle.magenta > 500, "\(kind): \(middle.magenta)")
            #expect(renderer.counters.instances == 1023)
            for corner in [0, 6, 42, 48] {
                #expect(try Self.seams(renderer, kind, zoom: 2.2, x: 0.1, y: 0.2, view: Self.stop(corner), hole: (16, 16)).magenta == 0, "\(kind) stop \(corner)")
            }
        }
        // The frame of the whole map sees a tile left out anywhere: a 16 px cell at zoom 0.5 is 256 pixels.
        let (view, target) = try Self.whole(.orthogonal, zoom: 0.5)
        for hole in [(0, 0), (16, 16), (31, 0), (9, 30)] {
            let seams = try Self.seams(renderer, .orthogonal, zoom: 0.5, x: 0.3, y: 0.6, view: view, target: target, hole: hole)
            #expect(seams.magenta == 256 && seams.stray == 0, "\(hole): \(seams.magenta)")
        }
    }

    @Test(.requiresGPU) func `E-TILE-2 the whole map in one frame reaches every tile`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        for kind in CorpusProjection.allCases {
            for (zoom, x, y) in [(0.5, 0.3, 0.6), (0.613, 0.7, 0.1)] {
                let (whole, target) = try Self.whole(kind, zoom: zoom)
                #expect(target.width > 500 && target.height > 450, "\(kind) zoom \(zoom)")
                let seams = try Self.seams(renderer, kind, zoom: zoom, x: x, y: y, view: whole, target: target, countingTiles: true)
                #expect(seams.magenta == 0 && seams.stray == 0, "\(kind) zoom \(zoom): \(seams.magenta) pixels show magenta, \(seams.stray) stray")
                // Every one of the 1,024 tiles has pixels of its own that were judged, and together they are the map's area.
                #expect(seams.reached == 1024, "\(kind) zoom \(zoom): \(seams.reached) tiles")
                let area = Double(32 * 32 * kind.tileWidth * kind.tileHeight) * zoom * zoom * (kind == .orthogonal ? 1 : 0.5)
                #expect(Double(seams.inside) > area * 0.98 && Double(seams.inside) < area * 1.01, "\(kind) zoom \(zoom): \(seams.inside) of \(area)")
                #expect(seams.outside > 4000 && seams.inside + seams.outside > target.width * target.height * 98 / 100, "\(kind) zoom \(zoom)")
            }
        }
        // Without the count no tile is reported: the sweeps do not pay for it.
        #expect(try Self.seams(renderer, .orthogonal, zoom: 1, x: 0, y: 0).reached == 0)
        #expect(renderer.counters.instances == 1024)
    }

    @Test(.requiresGPU) func `E-TILE-2 the two-pass layout shows no magenta either`() async throws {
        let renderer = try await HarnessGPU.makeRenderer(restrictions: .floor)
        for kind in CorpusProjection.allCases {
            for (index, zoom) in Self.zooms.enumerated() where index % 8 == 0 {
                let offset = Self.offset(index * 7)
                let seams = try Self.seams(renderer, kind, zoom: zoom, x: offset.x, y: offset.y, view: Self.stop(index))
                #expect(seams.magenta == 0 && seams.stray == 0 && seams.inside > 4000, "\(kind) zoom \(zoom) stop \(Self.stop(index))")
            }
        }
        #expect(renderer.counters.renderPasses == 2)
    }

    @Test(.requiresGPU) func `E-TILE-2 the map's edge, a zoom of 1/64 and a map far from the origin`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        for kind in CorpusProjection.allCases {
            // Tiles smaller than a pixel: the whole map is a few pixels, and still closed.
            let tiny = try Self.seams(renderer, kind, zoom: 1.0 / 64, x: 0.3, y: 0.6)
            #expect(tiny.magenta == 0 && tiny.stray == 0 && tiny.inside > 20 && tiny.outside > 20_000, "\(kind)")
            // One tile is its outline and nothing else.
            let single = try Self.seams(renderer, kind, zoom: 2.5, x: 0.5, y: 0.5, side: 1)
            #expect(single.magenta == 0 && single.stray == 0 && single.inside > 1000 && single.outside > 10_000, "\(kind)")
            // Far from the origin the vertices are still shared: lattice 4095 at fractional zooms.
            for zoom in [0.763, 1.3, 2.471] {
                let far = try Self.seams(renderer, kind, zoom: zoom, x: 0.4, y: 0.7, side: 8, base: 4088)
                #expect(far.magenta == 0 && far.stray == 0 && far.inside > 4000, "\(kind) zoom \(zoom)")
            }
        }
    }

    @Test(.requiresGPU) func `E-TILE-2 control with vertices snapped per tile magenta shows`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        var broken = RenderOptions()
        broken.controls.sharedTileVertices = false
        for kind in CorpusProjection.allCases {
            var magenta = 0
            for (index, zoom) in Self.zooms.enumerated() where magenta == 0 {
                let offset = Self.offset(index)
                magenta = try Self.seams(renderer, kind, zoom: zoom, x: offset.x, y: offset.y, options: broken, view: Self.stop(index)).magenta
            }
            #expect(magenta > 0, "\(kind)")
            // The control differs from the happy case in the vertices alone.
            #expect(try Self.seams(renderer, kind, zoom: 1.013, x: 0.1, y: 0).magenta == 0)
            #expect(try Self.seams(renderer, kind, zoom: 1.013, x: 0.1, y: 0, options: broken).magenta > 0, "\(kind)")
        }
    }

    @Test(.requiresGPU) func `Perf E-TILE-2 a 32 by 32 map is one draw`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        _ = try Self.seams(renderer, .diamond48x28, zoom: 1, x: 0, y: 0)
        // The final stage is not the map's.
        print("PERF draws.tiles32 \(renderer.counters.draws - 1) draws count")
        #expect(renderer.counters.draws - 1 == 1 && renderer.counters.instances == 1024)
    }

    // MARK: E-TILE-3

    /// The colour of tile (i, j): one of six, different from every neighbour's, the diagonal ones too.
    static func flat(_ i: Int, _ j: Int) -> RGBA8 {
        SyntheticCorpus.saturated[(i + 2 * j) % 6]
    }

    /// The largest difference of any channel of two colours.
    static func distance(_ a: RGBA8, _ b: RGBA8) -> Int {
        max(abs(Int(a.r) - Int(b.r)), abs(Int(a.g) - Int(b.g)), abs(Int(a.b) - Int(b.b)), abs(Int(a.a) - Int(b.a)))
    }

    /// A 6x6 map of flat tiles at a zoom and an offset, and how many pixels inside a tile do not show it.
    /// A pixel centre within the margin of an edge is the rasteriser's to give to either side, so it is held to
    /// the tiles that meet there (`Lattice.candidates`), and to the clear colour only beside the map: `edge`
    /// counts the centres between two tiles or more, `strayed` those of every pixel not inside one tile that show
    /// anything else.
    static func bleed(
        _ renderer: OffscreenRenderer, _ kind: CorpusProjection, zoom: Double, x: Double, y: Double, options: RenderOptions = RenderOptions(),
        tolerance: Int = 0, reversed: Bool = false, fill: (Int, Int) -> Quad.Fill = { .color(flat($0, $1)) }
    ) throws -> (judged: Int, foreign: Int, taken: Int, edge: Int, strayed: Int) {
        let start = kind == .orthogonal ? WorldPoint(x: 8 + x, y: 6 + y) : WorldPoint(x: 104 + x, y: 6 + y)
        let projection = try Self.projection(kind, zoom: zoom, origin: start)
        // Tiles that cover the plane once draw the same picture in any order; `reversed` submits them last first.
        let inOrder = map(6, 6) { i, j in Tile(at: LatticePoint(i: i, j: j), fill: fill(i, j)) }
        let tiles = reversed ? Array(inOrder.reversed()) : inOrder
        let image = try renderer.render(FrameDescription(clearColor: .black, projection: projection, tiles: tiles), target: target, options: options)
        let lattice = Lattice(projection, width: 6, height: 6)
        // `foreign`: not the tile's own colour. `taken`: exactly another tile's colour.
        var judged = 0, foreign = 0, taken = 0, edge = 0, strayed = 0
        for y in 0..<target.height {
            for x in 0..<target.width {
                let pixel = try #require(image[x, y])
                guard let tile = lattice.tile(x: x, y: y) else {
                    let near = lattice.candidates(x: x, y: y)
                    if near.tiles.count > 1 { edge += 1 }
                    let allowed = near.tiles.contains { distance(pixel, flat($0.i, $0.j)) <= tolerance } || (near.clear && pixel == .black)
                    if !allowed { strayed += 1 }
                    continue
                }
                judged += 1
                let own = flat(tile.i, tile.j)
                if distance(pixel, own) > tolerance { foreign += 1 }
                if pixel != own && SyntheticCorpus.saturated.contains(pixel) { taken += 1 }
            }
        }
        return (judged, foreign, taken, edge, strayed)
    }

    @Test func `E-TILE-3 a pixel centre on an edge may show the tiles that meet there and no other`() throws {
        // A 6x6 map of 32 px cells from (8.5, 6.5): its lattice lines run through pixel centres.
        let lattice = Lattice(try Self.projection(.orthogonal, origin: WorldPoint(x: 8.5, y: 6.5)), width: 6, height: 6)
        func names(x: Int, y: Int) -> [String] {
            let near = lattice.candidates(x: x, y: y)
            return near.tiles.map { "\($0.i),\($0.j)" } + (near.clear ? ["clear"] : [])
        }
        // Inside a tile: that tile, and `tile` says the same.
        #expect(names(x: 20, y: 20) == ["0,0"] && lattice.tile(x: 20, y: 20).map { [$0.i, $0.j] } == [0, 0])
        // On an edge along j, along i, and on a vertex: two, two and four, and `tile` names none.
        #expect(names(x: 40, y: 10) == ["0,0", "1,0"] && names(x: 20, y: 38) == ["0,0", "0,1"])
        #expect(names(x: 40, y: 38) == ["0,0", "1,0", "0,1", "1,1"] && lattice.tile(x: 40, y: 38) == nil && lattice.tile(x: 40, y: 10) == nil)
        // On the map's own outline: the tile inside it or the clear colour; at its corners one tile, and outside it none.
        #expect(names(x: 8, y: 10) == ["0,0", "clear"] && names(x: 20, y: 6) == ["0,0", "clear"] && names(x: 8, y: 6) == ["0,0", "clear"])
        #expect(names(x: 200, y: 198) == ["5,5", "clear"] && names(x: 200, y: 100) == ["5,2", "clear"])
        #expect(names(x: 0, y: 0) == ["clear"] && names(x: 300, y: 20) == ["clear"] && names(x: 20, y: 300) == ["clear"])
        // The margin is an eighth of a pixel: a line 0.1 px from a centre is an edge there, one 0.2 px from it is not.
        let near = Lattice(try Self.projection(.orthogonal, origin: WorldPoint(x: 8.6, y: 6.5)), width: 6, height: 6)
        let far = Lattice(try Self.projection(.orthogonal, origin: WorldPoint(x: 8.7, y: 6.5)), width: 6, height: 6)
        #expect(near.candidates(x: 40, y: 20).tiles.count == 2 && far.candidates(x: 40, y: 20).tiles.count == 1)
        #expect(near.candidates(x: 40, y: 20).tiles.map(\.i) == [0, 1] && far.candidates(x: 40, y: 20).tiles.map(\.i) == [0])
        // On a diamond the reach is measured across the edge, in pixels.
        let diamond = Lattice(try Self.projection(.diamond2to1, origin: WorldPoint(x: 104.5, y: 6.5)), width: 6, height: 6)
        #expect(diamond.candidates(x: 104, y: 38).tiles.count == 4 && diamond.candidates(x: 104, y: 22).tiles.count == 1)
        #expect(diamond.candidates(x: 104, y: 6).tiles.count == 1 && diamond.candidates(x: 104, y: 6).clear)
        #expect(Self.distance(RGBA8(10, 20, 30, 40), RGBA8(12, 15, 30, 41)) == 5 && Self.distance(.black, .black) == 0)
        #expect(Self.distance(RGBA8(0, 0, 0, 0), RGBA8(0, 0, 9, 0)) == 9 && Self.distance(RGBA8(0, 0, 0, 255), RGBA8(0, 0, 0, 240)) == 15 && Self.distance(RGBA8(7, 0, 0), .black) == 7)
    }

    @Test(.requiresGPU) func `E-TILE-3 distinct flat-colour tiles keep their colour at any zoom`() async throws {
        // Every tile differs from the eight around it.
        for j in 0..<5 {
            for i in 0..<5 {
                #expect(Set([Self.flat(i, j), Self.flat(i + 1, j), Self.flat(i, j + 1), Self.flat(i + 1, j + 1)]).count == 4)
                #expect(Self.flat(i + 1, j) != Self.flat(i, j + 1))
            }
        }
        for layout in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: layout.restrictions)
            for kind in CorpusProjection.allCases {
                var judged = 0, edge = 0
                for (index, zoom) in Self.zooms.enumerated() where index % 8 == 0 {
                    let offset = Self.offset(index * 3)
                    // Every other frame with its tiles submitted last first: no tile lies over another.
                    let result = try Self.bleed(renderer, kind, zoom: zoom, x: offset.x, y: offset.y, reversed: index % 16 == 0)
                    #expect(result.foreign == 0, "\(kind) zoom \(zoom) offset \(offset) \(layout.restrictions)")
                    // A centre on an edge shows one of the tiles that meet there, and beside the map nothing is drawn.
                    #expect(result.strayed == 0, "\(kind) zoom \(zoom) offset \(offset) \(layout.restrictions): \(result.strayed)")
                    judged += result.judged
                    edge += result.edge
                }
                #expect(judged > 25 * 3000 && edge > 500, "\(kind): \(judged) inside, \(edge) on edges")
            }
            #expect(renderer.counters.renderPasses == layout.passes)
        }
    }

    @Test(.requiresGPU) func `E-TILE-3 control tiles in their neighbours' colours are caught inside and on the edges`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        for kind in CorpusProjection.allCases {
            // At zoom 1 and half a pixel the lattice lines of every test projection run through pixel centres.
            let clean = try Self.bleed(renderer, kind, zoom: 1, x: 0.5, y: 0.5)
            #expect(clean.foreign == 0 && clean.strayed == 0 && clean.edge > 50 && clean.judged > 3000, "\(kind): \(clean)")
            // Every tile in the colour of the tile three further along i, which is no neighbour's across an edge:
            // inside a tile it is foreign, and on an edge it is the colour of neither tile that meets there.
            let shifted = try Self.bleed(renderer, kind, zoom: 1, x: 0.5, y: 0.5) { i, j in .color(Self.flat(i + 3, j)) }
            #expect(shifted.foreign == shifted.judged && shifted.judged == clean.judged && shifted.edge == clean.edge, "\(kind)")
            #expect(shifted.strayed > shifted.edge / 2, "\(kind): \(shifted.strayed) of \(shifted.edge)")
        }
    }

    static func page(_ kind: CorpusProjection) -> TextureID {
        TextureID("tiles/\(kind.rawValue)")
    }

    /// One page per projection holding the six flat colours as six regions of a tile's box, side by side with no
    /// gutter: every region's neighbours in the page are other tiles' colours.
    static func atlasRenderer(_ restrictions: GPURestrictions) async throws -> OffscreenRenderer {
        let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
        for kind in CorpusProjection.allCases {
            let width = kind.tileWidth, height = kind.tileHeight
            let image = try TextureFixtures.image(width: width * 3, height: height * 2) { x, y in SyntheticCorpus.saturated[x / width + 3 * (y / height)] }
            let regions = (0..<6).map { TextureRegion(name: "c\($0)", x: $0 % 3 * width, y: $0 / 3 * height, width: width, height: height) }
            _ = try await renderer.textures.load(page(kind), from: .bytes(KTX2File(levels: [image], regions: regions).encode()))
        }
        return renderer
    }

    static func region(_ kind: CorpusProjection) -> (Int, Int) -> Quad.Fill {
        { i, j in .region(page(kind), "c\((i + 2 * j) % 6)", .linear) }
    }

    @Test(.requiresGPU) func `E-TILE-3 tiles from neighbouring regions of one page keep their colour`() async throws {
        for layout in bothPassLayouts {
            let renderer = try await Self.atlasRenderer(layout.restrictions)
            for kind in CorpusProjection.allCases {
                var judged = 0
                for (index, zoom) in Self.zooms.enumerated() where index % 8 == 0 {
                    let offset = Self.offset(index * 3)
                    let result = try Self.bleed(renderer, kind, zoom: zoom, x: offset.x, y: offset.y, tolerance: 1, fill: Self.region(kind))
                    #expect(result.foreign == 0 && result.strayed == 0, "\(kind) zoom \(zoom) offset \(offset) \(layout.restrictions)")
                    judged += result.judged
                }
                #expect(judged > 25 * 3000, "\(kind)")
                // 36 tiles of one page are one draw.
                #expect(renderer.counters.draws == 2 && renderer.counters.textureBinds == 1 && renderer.counters.renderPasses == layout.passes)
            }
        }
    }

    @Test(.requiresGPU) func `E-TILE-3 control without the region clamp a neighbour's colour appears`() async throws {
        let renderer = try await Self.atlasRenderer(.none)
        var unclamped = RenderOptions()
        unclamped.controls.regionClamp = false
        let clean = try Self.bleed(renderer, .orthogonal, zoom: 2.5, x: 0.3, y: 0.3, tolerance: 1, fill: Self.region(.orthogonal))
        let bled = try Self.bleed(renderer, .orthogonal, zoom: 2.5, x: 0.3, y: 0.3, options: unclamped, tolerance: 1, fill: Self.region(.orthogonal))
        #expect(clean.foreign == 0 && clean.judged > 3000)
        #expect(bled.foreign > 0 && bled.judged == clean.judged)
    }

    @Test(.requiresGPU) func `E-TILE-3 control with vertices snapped per tile a pixel takes a neighbour's colour`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        var broken = RenderOptions()
        broken.controls.sharedTileVertices = false
        for kind in CorpusProjection.allCases {
            // Snapped tiles overlap, and the tile drawn later takes the pixels of the one under it. On a square
            // grid the later tile in row order happens to be the pixel's own, so the tiles are submitted last first.
            var taken = 0
            for (index, zoom) in Self.zooms.enumerated() where taken == 0 {
                let offset = Self.offset(index)
                taken = try Self.bleed(renderer, kind, zoom: zoom, x: offset.x, y: offset.y, options: broken, reversed: true).taken
            }
            #expect(taken > 0, "\(kind)")
            // With the vertices shared, the same order shows no pixel of another tile's colour.
            #expect(try Self.bleed(renderer, kind, zoom: 1.013, x: 0.1, y: 0, reversed: true).taken == 0)
        }
    }

    @Test(.requiresGPU) func `E-RPT-8 the id map names the tile a pixel shows`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeCapturingRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for kind in CorpusProjection.allCases {
                let start = kind == .orthogonal ? WorldPoint(x: 8.3, y: 6.6) : WorldPoint(x: 104.3, y: 6.6)
                let projection = try Self.projection(kind, zoom: 1.37, origin: start)
                // Every second tile under an overlay and every third on its way to another colour: the id is the tile's.
                let tiles = Self.map(4, 4) { i, j in
                    Tile(
                        at: LatticePoint(i: i, j: j), fill: .color(Self.flat(i, j)),
                        crossfade: (i + j) % 3 == 0 ? Tile.Crossfade(to: .color(.white), progress: 0.5) : nil,
                        overlay: (i + j) % 2 == 0 ? .color(RGBA8(0, 0, 64, 64)) : nil)
                }
                let capture = try renderer.capture(FrameDescription(clearColor: .black, projection: projection, tiles: tiles), target: Self.target)
                let lattice = Lattice(projection, width: 4, height: 4)
                var judged = 0, wrong = 0
                for y in 0..<Self.target.height {
                    for x in 0..<Self.target.width {
                        let id = capture.idImage[x, y].map(IDColor.id(of:))
                        if let tile = lattice.tile(x: x, y: y) {
                            judged += 1
                            if id != tile.j * 4 + tile.i + 1 { wrong += 1 }
                        } else if lattice.side(x: x, y: y) == -1, id != 0 {
                            wrong += 1
                        }
                    }
                }
                #expect(wrong == 0 && judged > 3000, "\(kind) \(restrictions)")
                #expect(capture.drawList.drawables.map(\.source) == (0..<16).map { DrawList.Source.tile($0) })
            }
        }
    }

    // MARK: E-TILE-4

    static let overlayTexture: TextureID = "overlay"

    /// A synthetic overlay the size of a tile's box: bands of nothing, half and full coverage of one colour.
    static func overlayImage(_ kind: CorpusProjection) throws -> PixelImage {
        try TextureFixtures.image(width: kind.tileWidth, height: kind.tileHeight) { x, y in
            RGBA8(255, 220, 60, [0, 128, 255][(x / 4 + y / 4) % 3]).premultiplied()
        }
    }

    static func carries(_ number: Int) -> Bool {
        number % 4 == 0 || number == 2
    }

    /// What `desaturate` and `dim` make of a colour, in linear light, as `shade` does it.
    static func shaded(_ color: RGBA8, desaturate: Float, dim: Float) -> RGBA8 {
        let linear = [color.r, color.g, color.b].map { SRGB.linear(fromByte: $0) }
        let luminance = 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        let out = linear.map { SRGB.byte(fromLinear: ($0 + (luminance - $0) * desaturate) * (1 - dim)) }
        return RGBA8(out[0], out[1], out[2], color.a)
    }

    /// Whether `image` is `expected` within one step everywhere, and exactly where `exact` says.
    static func matches(_ image: PixelImage, _ expected: PixelImage, kind: CorpusProjection, exactOn exact: (Int) -> Bool) throws -> Bool {
        guard try NearExact.compare(image, expected, tolerance: oneStep).passed else { return false }
        for y in 0..<target.height {
            for x in 0..<target.width {
                let number = hit(kind, x: x, y: y)?.number
                if number.map(exact) ?? true, image[x, y] != expected[x, y] { return false }
            }
        }
        return true
    }

    @Test(.requiresGPU) func `E-TILE-4 an overlay matches its reference on the tiles that carry it and nowhere else`() async throws {
        for layout in bothPassLayouts {
            let renderer = try await Self.numberedRenderer(layout.restrictions)
            for kind in CorpusProjection.allCases {
                let images = try Self.numberedImages(kind)
                let overlay = try Self.overlayImage(kind)
                try renderer.setTexture(Self.overlayTexture, image: overlay)
                let frame = try Self.numbered(kind) { at, number in
                    Tile(at: at, fill: .texture(Self.tileTexture(number, kind)), overlay: Self.carries(number) ? .texture(Self.overlayTexture) : nil)
                }
                // The overlay over the ground, composited here in linear light, on the tiles that carry it.
                var blended = 0
                let expected = try Self.reference(kind) { number, x, y in
                    let below = try #require(images[number][x, y])
                    guard Self.carries(number) else { return below }
                    let above = try #require(overlay[x, y])
                    if above.a == 128 { blended += 1 }
                    return above.composited(over: below)
                }
                #expect(blended > 500, "\(kind)")
                let image = try renderer.render(frame, target: Self.target)
                // Within one step where the overlay lies, and the plain ground, bit for bit, everywhere else.
                #expect(try Self.matches(image, expected.image, kind: kind) { !Self.carries($0) }, "\(kind) \(layout.restrictions)")
                let plain = try Self.reference(kind) { number, x, y in try #require(images[number][x, y]) }
                #expect(try !matchesExactly(image, plain.image))
                // Nine grounds, then four overlays: two draws and the final stage.
                #expect(renderer.counters.draws == 3 && renderer.counters.instances == 13 && renderer.counters.renderPasses == layout.passes)
            }
        }
    }

    @Test(.requiresGPU) func `E-TILE-4 control the overlay on another tile fails the comparison`() async throws {
        let renderer = try await Self.numberedRenderer(.none)
        for kind in CorpusProjection.allCases {
            let images = try Self.numberedImages(kind)
            let overlay = try Self.overlayImage(kind)
            try renderer.setTexture(Self.overlayTexture, image: overlay)
            let expected = try Self.reference(kind) { number, x, y in
                let below = try #require(images[number][x, y])
                return Self.carries(number) ? try #require(overlay[x, y]).composited(over: below) : below
            }
            // The overlay one tile further: the same four overlays, on tiles that should not carry one.
            let moved = try Self.numbered(kind) { at, number in
                Tile(at: at, fill: .texture(Self.tileTexture(number, kind)), overlay: Self.carries((number + 8) % 9) ? .texture(Self.overlayTexture) : nil)
            }
            #expect(try !Self.matches(try renderer.render(moved, target: Self.target), expected.image, kind: kind) { !Self.carries($0) }, "\(kind)")
            #expect(try !NearExact.compare(try renderer.render(moved, target: Self.target), expected.image, tolerance: Self.oneStep).passed)
            // Without any overlay it fails too, and with them in place it passes.
            let none = try Self.numbered(kind) { at, number in Tile(at: at, fill: .texture(Self.tileTexture(number, kind))) }
            #expect(try !NearExact.compare(try renderer.render(none, target: Self.target), expected.image, tolerance: Self.oneStep).passed)
            let placed = try Self.numbered(kind) { at, number in
                Tile(at: at, fill: .texture(Self.tileTexture(number, kind)), overlay: Self.carries(number) ? .texture(Self.overlayTexture) : nil)
            }
            #expect(try NearExact.compare(try renderer.render(placed, target: Self.target), expected.image, tolerance: Self.oneStep).passed)
        }
    }

    /// The dim and the desaturation of tile `number` of the numbered map: three tiles have one, six none.
    static func dressing(_ number: Int) -> (desaturate: Float, dim: Float) {
        switch number {
        case 4: (0, 0.5)
        case 6: (1, 0)
        case 5: (0.25, 0.75)
        default: (0, 0)
        }
    }

    static func dressed(_ kind: CorpusProjection, _ dressing: @escaping (Int) -> (desaturate: Float, dim: Float)) throws -> FrameDescription {
        try numbered(kind) { at, number in
            Tile(at: at, fill: .texture(tileTexture(number, kind)), desaturate: dressing(number).desaturate, dim: dressing(number).dim)
        }
    }

    @Test(.requiresGPU) func `E-TILE-4 dim and desaturate change their tile and no other`() async throws {
        // The arithmetic of the reference: a dim of a half is half the light, a full desaturation the luminance.
        #expect(Self.shaded(RGBA8(255, 255, 255), desaturate: 0, dim: 0.5) == RGBA8(188, 188, 188))
        #expect(Self.shaded(RGBA8(255, 0, 0), desaturate: 1, dim: 0) == RGBA8(127, 127, 127))
        #expect(Self.shaded(RGBA8(160, 40, 40), desaturate: 0, dim: 0) == RGBA8(160, 40, 40))
        for layout in bothPassLayouts {
            let renderer = try await Self.numberedRenderer(layout.restrictions)
            for kind in CorpusProjection.allCases {
                let images = try Self.numberedImages(kind)
                var changed = 0
                let expected = try Self.reference(kind) { number, x, y in
                    let texel = try #require(images[number][x, y])
                    let shaded = Self.shaded(texel, desaturate: Self.dressing(number).desaturate, dim: Self.dressing(number).dim)
                    if shaded != texel { changed += 1 }
                    return shaded
                }
                #expect(changed > 3 * 400, "\(kind)")
                let image = try renderer.render(try Self.dressed(kind, Self.dressing), target: Self.target)
                // Within one step on the three tiles, and every other tile as the plain map draws it, bit for bit.
                #expect(try Self.matches(image, expected.image, kind: kind) { Self.dressing($0) == (0, 0) }, "\(kind) \(layout.restrictions)")
                let plain = try renderer.render(try Self.dressed(kind) { _ in (0, 0) }, target: Self.target)
                #expect(try Self.matches(plain, try Self.reference(kind) { number, x, y in try #require(images[number][x, y]) }.image, kind: kind) { _ in true })
                // It is per-tile data in one draw: nine instances, one draw and the final stage.
                #expect(renderer.counters.draws == 2 && renderer.counters.instances == 9 && renderer.counters.renderPasses == layout.passes)
            }
        }
    }

    @Test(.requiresGPU) func `E-TILE-4 control without the dim the comparison fails`() async throws {
        let renderer = try await Self.numberedRenderer(.none)
        for kind in CorpusProjection.allCases {
            let images = try Self.numberedImages(kind)
            let expected = try Self.reference(kind) { number, x, y in
                Self.shaded(try #require(images[number][x, y]), desaturate: Self.dressing(number).desaturate, dim: Self.dressing(number).dim)
            }
            // The plain map, each value dropped on its own, and the three on the wrong tiles.
            let controls: [(String, (Int) -> (desaturate: Float, dim: Float))] = [
                ("plain", { _ in (0, 0) }), ("no dim", { (Self.dressing($0).desaturate, 0) }), ("no desaturation", { (0, Self.dressing($0).dim) }),
                ("another tile", { Self.dressing(($0 + 1) % 9) }),
            ]
            for (name, dressing) in controls {
                let image = try renderer.render(try Self.dressed(kind, dressing), target: Self.target)
                #expect(try !NearExact.compare(image, expected.image, tolerance: Self.oneStep).passed, "\(kind) \(name)")
            }
            #expect(try NearExact.compare(try renderer.render(try Self.dressed(kind, Self.dressing), target: Self.target), expected.image, tolerance: Self.oneStep).passed)
        }
    }

    // MARK: E-TILE-5

    /// The numbered map with every tile on its way from its own texture to the one nine further.
    static func fading(_ kind: CorpusProjection, progress: Float) throws -> FrameDescription {
        try numbered(kind) { at, number in
            Tile(at: at, fill: .texture(tileTexture(number, kind)), crossfade: Tile.Crossfade(to: .texture(tileTexture(number + 9, kind)), progress: progress))
        }
    }

    /// The mix of two colours at `progress`, in linear light or (the control) on the encoded bytes.
    static func mixed(_ from: RGBA8, _ to: RGBA8, _ progress: Float, linear: Bool = true) -> RGBA8 {
        func channel(_ a: UInt8, _ b: UInt8) -> UInt8 {
            guard linear else { return UInt8((Float(a) * (1 - progress) + Float(b) * progress).rounded()) }
            return SRGB.byte(fromLinear: SRGB.linear(fromByte: a) * (1 - progress) + SRGB.linear(fromByte: b) * progress)
        }
        // Coverage is not light: it mixes as it is.
        let alpha = UInt8((Float(from.a) * (1 - progress) + Float(to.a) * progress).rounded())
        return RGBA8(channel(from.r, to.r), channel(from.g, to.g), channel(from.b, to.b), alpha)
    }

    @Test(.requiresGPU) func `E-TILE-5 a crossfade at 0, 0.5 and 1 matches its references`() async throws {
        #expect(Self.mixed(RGBA8(160, 40, 40), RGBA8(40, 160, 40), 0.5) == RGBA8(120, 120, 40))
        for layout in bothPassLayouts {
            let renderer = try await Self.numberedRenderer(layout.restrictions)
            for kind in CorpusProjection.allCases {
                let images = try Self.numberedImages(kind)
                let first = try Self.reference(kind) { number, x, y in try #require(images[number][x, y]) }
                let second = try Self.reference(kind) { number, x, y in try #require(images[number + 9][x, y]) }
                #expect(first.image != second.image)
                // At 0 the first texture, at 1 the second, each bit for bit.
                #expect(try matchesExactly(try renderer.render(try Self.fading(kind, progress: 0), target: Self.target), first.image), "\(kind) \(layout.restrictions)")
                #expect(renderer.counters.instances == 9)
                #expect(try matchesExactly(try renderer.render(try Self.fading(kind, progress: 1), target: Self.target), second.image), "\(kind) \(layout.restrictions)")
                #expect(renderer.counters.instances == 18 && renderer.counters.draws == 3)
                // Between them the mix in linear light, within one step: a half, and a quarter on the way there.
                for progress: Float in [0.5, 0.25] {
                    let expected = try Self.reference(kind) { number, x, y in
                        Self.mixed(try #require(images[number][x, y]), try #require(images[number + 9][x, y]), progress)
                    }
                    let image = try renderer.render(try Self.fading(kind, progress: progress), target: Self.target)
                    #expect(try NearExact.compare(image, expected.image, tolerance: Self.oneStep).passed, "\(kind) at \(progress) \(layout.restrictions)")
                    #expect(try !matchesExactly(image, first.image) && !matchesExactly(image, second.image))
                }
                #expect(renderer.counters.renderPasses == layout.passes)
            }
        }
    }

    @Test(.requiresGPU) func `E-TILE-5 control a crossfade mixed in display values fails the comparison`() async throws {
        let renderer = try await Self.numberedRenderer(.none)
        for kind in CorpusProjection.allCases {
            let images = try Self.numberedImages(kind)
            let image = try renderer.render(try Self.fading(kind, progress: 0.5), target: Self.target)
            // The average of the encoded bytes is another picture than the mix of the light.
            let display = try Self.reference(kind) { number, x, y in
                Self.mixed(try #require(images[number][x, y]), try #require(images[number + 9][x, y]), 0.5, linear: false)
            }
            #expect(try !NearExact.compare(image, display.image, tolerance: Self.oneStep).passed, "\(kind)")
            let linear = try Self.reference(kind) { number, x, y in
                Self.mixed(try #require(images[number][x, y]), try #require(images[number + 9][x, y]), 0.5)
            }
            #expect(try NearExact.compare(image, linear.image, tolerance: Self.oneStep).passed, "\(kind)")
        }
    }

    @Test(.requiresGPU) func `E-TILE-5 control at another progress fails the comparison`() async throws {
        let renderer = try await Self.numberedRenderer(.none)
        for kind in CorpusProjection.allCases {
            let images = try Self.numberedImages(kind)
            let half = try Self.reference(kind) { number, x, y in
                Self.mixed(try #require(images[number][x, y]), try #require(images[number + 9][x, y]), 0.5)
            }
            for progress: Float in [0, 0.25, 0.75, 1] {
                let image = try renderer.render(try Self.fading(kind, progress: progress), target: Self.target)
                #expect(try !NearExact.compare(image, half.image, tolerance: Self.oneStep).passed, "\(kind) at \(progress)")
            }
            // The two textures the wrong way round are not the fade either, away from its middle.
            let quarter = try Self.reference(kind) { number, x, y in
                Self.mixed(try #require(images[number][x, y]), try #require(images[number + 9][x, y]), 0.25)
            }
            let reversed = try Self.numbered(kind) { at, number in
                Tile(at: at, fill: .texture(Self.tileTexture(number + 9, kind)), crossfade: Tile.Crossfade(to: .texture(Self.tileTexture(number, kind)), progress: 0.25))
            }
            #expect(try !NearExact.compare(try renderer.render(reversed, target: Self.target), quarter.image, tolerance: Self.oneStep).passed, "\(kind)")
            #expect(try NearExact.compare(try renderer.render(try Self.fading(kind, progress: 0.25), target: Self.target), quarter.image, tolerance: Self.oneStep).passed)
        }
    }
}
