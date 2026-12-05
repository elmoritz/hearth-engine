import Foundation
import HearthEngine
import Testing

@testable import HearthHarness

/// E-CORPUS-1: the synthetic tier is code, and the same code gives the same bytes.
@Suite struct CorpusTests {
    @Test func `E-CORPUS-1 two generations are byte-identical`() throws {
        let first = try SyntheticCorpus.generate()
        let second = try SyntheticCorpus.generate()
        #expect(SyntheticCorpus.serialize(first) == SyntheticCorpus.serialize(second))
        #expect(first == second)
        #expect(Set(first.map(\.name)).count == first.count)
        #expect(first.count == 6 + 3 * SyntheticCorpus.tilesPerProjection + 3 * SyntheticCorpus.boxes.count + 1)
        #expect(first.count == 43 && SyntheticCorpus.boxes.count == 3)
        #expect(first.first?.name == "flat/white" && first.last?.name == "sheet/numbered")
        #expect(first[33].name == "box/diamond48x28/1x1x1" && first[41].name == "box/orthogonal/1x3x2")
        #expect(first[33].image == (try SyntheticCorpus.box(footprint: (1, 1), height: 1, projection: .diamond48x28).image))
        #expect(first[6].name == "tile/diamond48x28/0" && first[6].textureID == TextureID("tile/diamond48x28/0"))
        // The serialised form is the name, the size and the pixels of every entry, in order.
        let tiny = [CorpusEntry(name: "ab", image: try PixelImage(width: 2, height: 1, bytes: [1, 2, 3, 4, 5, 6, 7, 8]))]
        #expect(SyntheticCorpus.serialize(tiny) == [2, 0, 0, 0, 97, 98, 2, 0, 0, 0, 1, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8])
        #expect(SyntheticCorpus.serialize([]) == [])
        let wide = [CorpusEntry(name: "", image: try PixelImage(width: 258, height: 1, filledWith: .clear))]
        #expect(Array(SyntheticCorpus.serialize(wide)[0..<12]) == [0, 0, 0, 0, 2, 1, 0, 0, 1, 0, 0, 0])
    }

    @Test func `E-CORPUS-1 negative control a changed entry changes the bytes`() throws {
        let entries = try SyntheticCorpus.generate()
        let bytes = SyntheticCorpus.serialize(entries)
        for index in [0, entries.count / 2, entries.count - 1] {
            var changed = entries
            var image = changed[index].image
            let old = try #require(image[0, 0])
            image.set(x: 0, y: 0, to: RGBA8(old.r ^ 1, old.g, old.b, old.a))
            changed[index] = CorpusEntry(name: changed[index].name, image: image)
            #expect(SyntheticCorpus.serialize(changed) != bytes)
        }
        var renamed = entries
        renamed[3] = CorpusEntry(name: "ramp/other", image: renamed[3].image)
        #expect(SyntheticCorpus.serialize(renamed) != bytes)
        #expect(SyntheticCorpus.serialize(Array(entries.reversed())) != bytes)
        // A tile differs from its neighbour in number, and from the same number on another projection.
        #expect(try SyntheticCorpus.numberedTile(1, projection: .orthogonal) != SyntheticCorpus.numberedTile(2, projection: .orthogonal))
        #expect(try SyntheticCorpus.numberedTile(1, projection: .diamond2to1).width != SyntheticCorpus.numberedTile(1, projection: .diamond48x28).width)
    }

    #if os(macOS)
    @Test func `E-CORPUS-1 the repo holds no binary asset for the synthetic tier`() {
        let files = Repo.sourceFiles()
        #expect(files.contains("Sources/HearthHarness/Corpus/SyntheticCorpus.swift"))
        #expect(files.contains("Tests/HearthEngineTests/CorpusTests.swift"))
        // The art tier's oracle part is vendored (D21 amendment, HE-35): its containers and references are the
        // binary assets there are, all in one folder, and E-CORPUS-3 says what may lie in it. Nothing else.
        // A stored reference of the engine (HE-106) is a render of a synthetic scene, not an asset of the tier:
        // a PNG the reference store reads, in its GPU family's folder (E-GOLD-10), and nowhere else.
        let references = Repo.engineReferences(in: files)
        #expect(Repo.binaryAssets(in: files).filter { !$0.hasPrefix(Repo.oracleFolder + "/") && !references.contains($0) } == [])
        #expect(references.allSatisfy { $0.hasPrefix("Tests/HearthEngineTests/References/apple-") && $0.hasSuffix(".png") })
        #expect(Repo.binaryAssets(in: files).allSatisfy { $0.hasSuffix(".ktx2") || $0.hasSuffix(".png") })
        // A binary asset beside the folder, or in one whose name only starts like it, is still one.
        let strays = [Repo.oracleFolder + ".png", Repo.oracleFolder + "2/a.ktx2", "Tests/HearthEngineTests/a.png", Repo.oracleFolder + "/a.png"]
        #expect(Repo.binaryAssets(in: strays).filter { !$0.hasPrefix(Repo.oracleFolder + "/") } == Array(strays.dropLast()))
    }

    @Test func `E-CORPUS-1 the binary-asset check flags an image file`() {
        let fixture = [
            "Sources/HearthHarness/Corpus/SyntheticCorpus.swift", "Tests/Corpus/tile.png", "Tests/Corpus/TILE.KTX2",
            "Sources/HearthEngine/Shaders/Quad.metal", "Tests/Corpus/sheet.astc", "Tests/Corpus/png", "Tests/Corpus/ramp.bin",
        ]
        #expect(Repo.binaryAssets(in: fixture) == ["Tests/Corpus/tile.png", "Tests/Corpus/TILE.KTX2", "Tests/Corpus/sheet.astc", "Tests/Corpus/ramp.bin"])
        #expect(Repo.binaryAssets(in: []) == [])
    }

    @Test func `E-CORPUS-1 only a reference the store reads in a family's folder is not a binary asset`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("hearth-corpus-references-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.removeItem(at: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let image = try PixelImage(width: 2, height: 1, bytes: [1, 2, 3, 255, 4, 5, 6, 255])
        let png = Data(PNGEncoder.encode(image))
        let folder = "Tests/HearthEngineTests/References"
        let files: [(path: String, bytes: Data)] = [
            // The one reference: what the store wrote, in a family's folder.
            ("\(folder)/apple-m1/E-GOLD-9-grid.png", png),
            // Not what the store writes: other bytes, a truncated file, a texture, another extension's case.
            ("\(folder)/apple-m1/photo.png", Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])),
            ("\(folder)/apple-m1/cut.png", png.dropLast(1)),
            ("\(folder)/apple-m1/page.ktx2", png),
            ("\(folder)/apple-m1/upper.PNG", png),
            // Evidence of a comparison, and a name the store would spell otherwise.
            ("\(folder)/apple-m1/E-GOLD-9-grid.actual.png", png),
            ("\(folder)/apple-m1/two words.png", png),
            // Not in a family's folder: beside them, below one, in a folder that is no family's, beside the tree.
            ("\(folder)/loose.png", png),
            ("\(folder)/apple-m1/deeper/a.png", png),
            ("\(folder)/simulator/a.png", png),
            ("\(folder)/apple-iOS/a.png", png),
            ("\(folder)/Apple-M1/a.png", png),
            ("\(folder)2/apple-m1/a.png", png),
            ("Tests/HearthEngineTests/apple-m1/a.png", png),
            ("Sources/HearthHarness/References/apple-m1/a.png", png),
        ]
        for file in files {
            let url = root.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.bytes.write(to: url)
        }
        let paths = files.map(\.path)
        #expect(Repo.binaryAssets(in: paths) == paths)
        #expect(Repo.engineReferences(in: paths, root: root) == ["\(folder)/apple-m1/E-GOLD-9-grid.png"])
        // A path that names a reference no file is behind is none, and no path is none.
        #expect(Repo.engineReferences(in: ["\(folder)/apple-m1/absent.png"], root: root) == [])
        #expect(Repo.engineReferences(in: [], root: root) == [])
        // In another family's folder the same file is that family's reference.
        let other = root.appendingPathComponent("\(folder)/apple-a15/E-GOLD-9-grid.png")
        try FileManager.default.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: other)
        #expect(Repo.engineReferences(in: paths + ["\(folder)/apple-a15/E-GOLD-9-grid.png"], root: root).count == 2)
    }
    #endif

    @Test func `E-CORPUS-1 ramps tiles and sheets hold their analytic values`() throws {
        // Flat.
        #expect(try SyntheticCorpus.flat(RGBA8(1, 2, 3, 4), width: 3, height: 2) == PixelImage(width: 3, height: 2, bytes: (0..<6).flatMap { _ in [UInt8(1), 2, 3, 4] }))

        // Ramps: 0 at the first step, 255 at the last, linear between.
        #expect(SyntheticCorpus.ramp(0, 256) == 0 && SyntheticCorpus.ramp(128, 256) == 128 && SyntheticCorpus.ramp(255, 256) == 255)
        #expect(SyntheticCorpus.ramp(0, 2) == 0 && SyntheticCorpus.ramp(1, 2) == 255 && SyntheticCorpus.ramp(1, 3) == 127 && SyntheticCorpus.ramp(0, 1) == 255)
        let alpha = try SyntheticCorpus.alphaRamp(width: 256, height: 8)
        for x in [0, 1, 100, 255] {
            #expect(alpha[x, 0] == RGBA8(255, 255, 255, UInt8(x)) && alpha[x, 7] == RGBA8(255, 255, 255, UInt8(x)))
        }
        #expect(try SyntheticCorpus.alphaRamp(width: 3, height: 1, color: RGBA8(9, 8, 7)).bytes == [9, 8, 7, 0, 9, 8, 7, 127, 9, 8, 7, 255])
        let colour = try SyntheticCorpus.colourRamp(width: 64, height: 64)
        #expect(colour[0, 0] == RGBA8(0, 0, 255) && colour[63, 0] == RGBA8(255, 0, 0) && colour[0, 63] == RGBA8(0, 255, 255) && colour[63, 63] == RGBA8(255, 255, 0))
        #expect(colour[21, 42] == RGBA8(85, 170, 170))
        #expect(try SyntheticCorpus.colourRamp(width: 1, height: 1).bytes == [255, 255, 0, 255])

        // Saturated neighbours: every cell is one flat saturated colour and differs from the cells beside and below it.
        let cells = try SyntheticCorpus.saturatedNeighbours(cell: 8, columns: 6, rows: 4)
        #expect(cells.width == 48 && cells.height == 32)
        #expect(cells[0, 0] == RGBA8(255, 0, 0) && cells[7, 7] == RGBA8(255, 0, 0) && cells[8, 0] == RGBA8(0, 255, 255) && cells[0, 8] == RGBA8(0, 255, 0))
        for row in 0..<4 {
            for column in 0..<6 {
                let here = try #require(cells[column * 8, row * 8])
                #expect(SyntheticCorpus.saturated.contains(here))
                #expect(cells[column * 8 + 7, row * 8 + 7] == here)
                if column < 5 { #expect(cells[column * 8 + 8, row * 8] != here) }
                if row < 3 { #expect(cells[column * 8, row * 8 + 8] != here) }
            }
        }
        #expect(Set(SyntheticCorpus.saturated).count == 6 && Set(SyntheticCorpus.muted).count == 6)

        // Tiles on the three projections.
        #expect(CorpusProjection.allCases.map { [$0.tileWidth, $0.tileHeight] } == [[48, 28], [64, 32], [32, 32]])
        func span(_ projection: CorpusProjection, row: Int) -> [Int] {
            (0..<projection.tileWidth).filter { projection.covers(x: $0, y: row) }
        }
        // (48, 28): the top row holds the two centre pixels; the two middle rows run from 1 to 46.
        #expect(span(.diamond48x28, row: 0) == [23, 24] && span(.diamond48x28, row: 27) == [23, 24])
        #expect(span(.diamond48x28, row: 13) == Array(1...46) && span(.diamond48x28, row: 14) == Array(1...46))
        // 2:1: each row is four pixels wider than the one above it, from 2 at the tip to 62 in the middle.
        #expect(span(.diamond2to1, row: 0) == [31, 32] && span(.diamond2to1, row: 1) == Array(29...34))
        #expect(span(.diamond2to1, row: 15) == Array(1...62) && span(.diamond2to1, row: 16) == Array(1...62) && span(.diamond2to1, row: 31) == [31, 32])
        #expect(span(.orthogonal, row: 0) == Array(0...31) && span(.orthogonal, row: 31) == Array(0...31))
        for projection in CorpusProjection.allCases {
            let w = projection.tileWidth, h = projection.tileHeight
            for (x, y) in [(-1, 0), (0, -1), (w, 0), (0, h)] {
                #expect(!projection.covers(x: x, y: y))
            }
            // The footprint is symmetric left to right and top to bottom, and the tile is clear outside it.
            let tile = try SyntheticCorpus.numberedTile(4, projection: projection)
            #expect(tile.width == w && tile.height == h)
            for y in 0..<h {
                for x in 0..<w {
                    #expect(projection.covers(x: x, y: y) == projection.covers(x: w - 1 - x, y: h - 1 - y))
                    #expect(projection.covers(x: x, y: y) == projection.covers(x: w - 1 - x, y: y))
                    #expect((tile[x, y] == .clear) == !projection.covers(x: x, y: y))
                }
            }
            #expect(tile[w / 2, 1] == SyntheticCorpus.muted[4])
            #expect(try SyntheticCorpus.numberedTile(-4, projection: projection) == tile)
            #expect(try SyntheticCorpus.numberedTile(6, projection: projection)[w / 2, 1] == SyntheticCorpus.muted[0])
        }

        // The sheet: a black frame around every cell, the cell's colour inside, its number in the middle.
        let sheet = try SyntheticCorpus.numberedSheet(columns: 4, rows: 2, cellWidth: 32, cellHeight: 32)
        #expect(sheet.width == 128 && sheet.height == 64)
        #expect(sheet[0, 0] == .black && sheet[1, 1] == SyntheticCorpus.muted[0] && sheet[30, 30] == SyntheticCorpus.muted[0] && sheet[31, 31] == .black)
        #expect(sheet[32, 0] == .black && sheet[33, 1] == SyntheticCorpus.muted[1] && sheet[97, 33] == SyntheticCorpus.muted[1] && sheet[126, 62] == SyntheticCorpus.muted[1])
        #expect(sheet[127, 63] == .black && sheet[1, 33] == SyntheticCorpus.muted[4])
        // Each cell shows its own index: cut out, it equals a cell drawn alone.
        for index in 0..<8 {
            var alone = try PixelImage(width: 32, height: 32, filledWith: .black)
            var cell = alone
            for y in 0..<32 {
                for x in 0..<32 {
                    cell.set(x: x, y: y, to: try #require(sheet[(index % 4) * 32 + x, (index / 4) * 32 + y]))
                    if (1..<31).contains(x) && (1..<31).contains(y) { alone.set(x: x, y: y, to: SyntheticCorpus.muted[index % 6]) }
                }
            }
            SyntheticCorpus.draw(index, into: &alone, originX: 0, originY: 0, width: 32, height: 32, scale: 2)
            #expect(cell == alone)
        }
        #expect(try SyntheticCorpus.numberedSheet(columns: 1, rows: 1, cellWidth: 1, cellHeight: 1).bytes == [0, 0, 0, 255])
        // A cell too small for its number keeps its border and never bleeds into its neighbour: of a 3x3 cell only
        // the centre pixel is inside, and it shows what the centred glyph has there (nothing for 0, a stroke for 1).
        let small = try SyntheticCorpus.numberedSheet(columns: 2, rows: 1, cellWidth: 3, cellHeight: 3)
        #expect(small == (try expectedImage(width: 6, height: 3, clear: .black) { x, y in
            y == 1 && x == 1 ? SyntheticCorpus.muted[0] : (y == 1 && x == 4 ? .white : nil)
        }))
        // The box clips on each of its four sides, with and without an inset.
        var clipped = try PixelImage(width: 12, height: 12, filledWith: .black)
        SyntheticCorpus.draw(8, into: &clipped, originX: 4, originY: 4, width: 4, height: 4, scale: 2)
        var inset = try PixelImage(width: 12, height: 12, filledWith: .black)
        SyntheticCorpus.draw(8, into: &inset, originX: 4, originY: 4, width: 4, height: 4, scale: 2, inset: 1)
        var empty = inset
        SyntheticCorpus.draw(8, into: &empty, originX: 4, originY: 4, width: 4, height: 4, scale: 2, inset: 2)
        SyntheticCorpus.draw(8, into: &empty, originX: 4, originY: 4, width: 4, height: 4, scale: 2, inset: 3)
        #expect(empty == inset)
        // 8 at scale 2 is 6x10, centred on the 4x4 box at (4, 4): left 3, top 1. Rows 5 and 6 are the glyph's
        // middle bar (all on); rows 4 and 7 are its sides (on, off, on).
        for y in 0..<12 {
            for x in 0..<12 {
                let inBox = (4..<8).contains(x) && (4..<8).contains(y)
                let lit = y == 5 || y == 6 || (x - 3) / 2 != 1
                #expect((clipped[x, y] == .white) == (inBox && lit))
                let inInset = (5..<7).contains(x) && (5..<7).contains(y)
                #expect((inset[x, y] == .white) == (inInset && lit))
            }
        }
    }

    @Test func `E-CORPUS-1 boxes hold their analytic extents on each projection`() throws {
        // The image is the bounding box of the eight projected corners, and the anchor the ground corner in it.
        // (48, 28) diamond: i (24, 14), j (-24, 14), height 14 up. 2:1: i (32, 16), j (-32, 16), 16 up.
        // Orthogonal: i (32, 0), j (0, 32), 16 up.
        let extents: [(CorpusProjection, Int, Int, Int, width: Int, height: Int, anchorX: Int, anchorY: Int)] = [
            (.diamond48x28, 1, 1, 1, 48, 42, 24, 14), (.diamond48x28, 2, 2, 1, 96, 70, 48, 14), (.diamond48x28, 1, 3, 2, 96, 84, 72, 28),
            (.diamond48x28, 1, 1, 0, 48, 28, 24, 0), (.diamond2to1, 1, 1, 1, 64, 48, 32, 16), (.diamond2to1, 2, 2, 1, 128, 80, 64, 16),
            (.diamond2to1, 1, 3, 2, 128, 96, 96, 32), (.orthogonal, 1, 1, 1, 32, 48, 0, 16), (.orthogonal, 2, 2, 1, 64, 80, 0, 16),
            (.orthogonal, 1, 3, 2, 32, 128, 0, 32), (.orthogonal, 3, 1, 0, 96, 32, 0, 0),
        ]
        let faces = [SyntheticCorpus.boxTop, SyntheticCorpus.boxSideI, SyntheticCorpus.boxSideJ]
        #expect(Set(faces).count == 3 && faces.allSatisfy { $0.a == 255 })
        for (projection, i, j, h, width, height, anchorX, anchorY) in extents {
            let box = try SyntheticCorpus.box(footprint: (i, j), height: h, projection: projection)
            let image = box.image
            #expect(image.width == width && image.height == height, "\(projection) \(i)x\(j)x\(h)")
            #expect(box.anchorX == anchorX && box.anchorY == anchorY, "\(projection) \(i)x\(j)x\(h)")
            // The same numbers from the engine's projection: the box of the eight corners.
            let grid = try projection.grid()
            var corners = [WorldPoint]()
            for a in [0, i] {
                for b in [0, j] {
                    for c in [0, h] {
                        corners.append(grid.worldPoint(of: GridPoint(i: Double(a), j: Double(b), h: Double(c))))
                    }
                }
            }
            let (minX, maxX) = (corners.map(\.x).min() ?? 0, corners.map(\.x).max() ?? 0)
            let (minY, maxY) = (corners.map(\.y).min() ?? 0, corners.map(\.y).max() ?? 0)
            #expect(Double(width) == maxX - minX && Double(height) == maxY - minY && Double(anchorX) == -minX && Double(anchorY) == -minY)
            // Every pixel is clear or one face's colour; the faces reach every edge of the image.
            var counts = [RGBA8: Int]()
            var columns = Set<Int>(), rows = Set<Int>()
            for y in 0..<height {
                for x in 0..<width {
                    let pixel = try #require(image[x, y])
                    counts[pixel, default: 0] += 1
                    if pixel != .clear {
                        columns.insert(x)
                        rows.insert(y)
                    }
                }
            }
            #expect(Set(counts.keys).isSubset(of: Set(faces + [.clear])))
            // A diamond's side tips lie between two pixel centres, so a footprint alone misses its outer columns.
            #expect(columns.isSuperset(of: 1..<(width - 1)) && rows == Set(0..<height), "\(projection) \(i)x\(j)x\(h)")
            #expect(h == 0 || columns == Set(0..<width), "\(projection) \(i)x\(j)x\(h)")
            // Each face has its area: the product of its two edges, to within the pixels its outline crosses.
            let (a, b, c) = (projection.axisI, projection.axisJ, projection.axisK)
            func cross(_ u: (x: Int, y: Int), _ v: (x: Int, y: Int)) -> Int { abs(u.x * v.y - u.y * v.x) }
            let slack = 2 * (width + height)
            #expect(abs((counts[SyntheticCorpus.boxTop] ?? 0) - i * j * cross(a, b)) <= slack, "\(projection) \(i)x\(j)x\(h) top")
            #expect(abs((counts[SyntheticCorpus.boxSideI] ?? 0) - j * h * cross(b, c)) <= slack, "\(projection) \(i)x\(j)x\(h) i")
            #expect(abs((counts[SyntheticCorpus.boxSideJ] ?? 0) - i * h * cross(a, c)) <= slack, "\(projection) \(i)x\(j)x\(h) j")
            // The face under a grid position is the face the projection puts there.
            func pixel(_ point: GridPoint) -> RGBA8? {
                let world = grid.worldPoint(of: point)
                return image[Int((world.x + Double(anchorX)).rounded(.down)), Int((world.y + Double(anchorY)).rounded(.down))]
            }
            #expect(pixel(GridPoint(i: Double(i) / 2, j: Double(j) / 2, h: Double(h))) == SyntheticCorpus.boxTop)
            if h > 0 {
                #expect(pixel(GridPoint(i: Double(i) / 2, j: Double(j), h: Double(h) / 2)) == SyntheticCorpus.boxSideJ)
                if projection != .orthogonal {
                    #expect(pixel(GridPoint(i: Double(i), j: Double(j) / 2, h: Double(h) / 2)) == SyntheticCorpus.boxSideI)
                }
            }
        }
        // Known pixels of the unit box on the (48, 28) diamond: the top's tip, the two sides, the clear corners.
        let unit = try SyntheticCorpus.box(footprint: (1, 1), height: 1, projection: .diamond48x28).image
        #expect(unit[23, 0] == SyntheticCorpus.boxTop && unit[24, 0] == SyntheticCorpus.boxTop && unit[22, 0] == .clear && unit[25, 0] == .clear)
        #expect(unit[24, 14] == SyntheticCorpus.boxTop && unit[36, 28] == SyntheticCorpus.boxSideI && unit[12, 28] == SyntheticCorpus.boxSideJ)
        #expect(unit[0, 0] == .clear && unit[47, 0] == .clear && unit[0, 41] == .clear && unit[47, 41] == .clear)
        #expect(unit[0, 20] == SyntheticCorpus.boxSideJ && unit[47, 20] == SyntheticCorpus.boxSideI && unit[24, 41] == SyntheticCorpus.boxSideI && unit[23, 41] == SyntheticCorpus.boxSideJ)
        // On the orthogonal grid the box is seen from the front: its top over one side, and no pixel clear.
        let front = try SyntheticCorpus.box(footprint: (1, 1), height: 1, projection: .orthogonal).image
        #expect(front == (try expectedImage(width: 32, height: 48) { _, y in y < 32 ? SyntheticCorpus.boxTop : SyntheticCorpus.boxSideJ }))
        // A box of height 0 is its footprint: the tile's own diamond, edges included.
        let flat = try SyntheticCorpus.box(footprint: (1, 1), height: 0, projection: .diamond48x28)
        for y in 0..<28 {
            for x in 0..<48 {
                #expect((flat.image[x, y] == SyntheticCorpus.boxTop) == CorpusProjection.diamond48x28.covers(x: x, y: y), "\(x), \(y)")
            }
        }
        #expect(SyntheticCorpus.boxName(i: 2, j: 3, height: 4, .diamond2to1) == "box/diamond2to1/2x3x4")
        #expect(CorpusBox(image: front, anchorX: 0, anchorY: 16) == (try SyntheticCorpus.box(footprint: (1, 1), height: 1, projection: .orthogonal)))
        // A different footprint, height or projection is a different image.
        #expect(try SyntheticCorpus.box(footprint: (2, 1), height: 1, projection: .diamond2to1) != SyntheticCorpus.box(footprint: (1, 2), height: 1, projection: .diamond2to1))
        #expect(try SyntheticCorpus.box(footprint: (1, 1), height: 2, projection: .orthogonal).image.height == 64)
    }

    @Test func `E-CORPUS-1 a painted box has the corpus box's shape and an edge around every face`() throws {
        let hue = RGBA8(230, 159, 0)
        let paint = BoxPaint.shaded(hue)
        // The shades, by hand: three quarters, half and a quarter of each channel, rounded down, opaque.
        #expect(paint == BoxPaint(top: hue, sideI: RGBA8(172, 119, 0), sideJ: RGBA8(115, 79, 0), edge: RGBA8(57, 39, 0)))
        #expect(BoxPaint.shaded(.white) == BoxPaint(top: .white, sideI: RGBA8(191, 191, 191), sideJ: RGBA8(127, 127, 127), edge: RGBA8(63, 63, 63)))
        #expect(BoxPaint.shaded(RGBA8(3, 2, 1, 0)) == BoxPaint(top: RGBA8(3, 2, 1), sideI: RGBA8(2, 1, 0), sideJ: RGBA8(1, 1, 0), edge: RGBA8(0, 0, 0)))
        #expect(BoxPaint.shaded(.black) == BoxPaint(top: .black, sideI: .black, sideJ: .black, edge: .black))
        // The corpus's own paint is the three flat faces and no edge, and it is what a box is drawn in unasked.
        #expect(BoxPaint.corpus == BoxPaint(top: SyntheticCorpus.boxTop, sideI: SyntheticCorpus.boxSideI, sideJ: SyntheticCorpus.boxSideJ) && BoxPaint.corpus.edge == nil)
        let flatColours = [SyntheticCorpus.boxTop: paint.top, SyntheticCorpus.boxSideI: paint.sideI, SyntheticCorpus.boxSideJ: paint.sideJ, RGBA8.clear: RGBA8.clear]
        var unedged = paint
        unedged.edge = nil
        for projection in CorpusProjection.allCases {
            for size in SyntheticCorpus.boxes + [(1, 1, 0), (3, 1, 4)] {
                let flat = try SyntheticCorpus.box(footprint: (size.0, size.1), height: size.2, projection: projection)
                #expect(flat == (try SyntheticCorpus.box(footprint: (size.0, size.1), height: size.2, projection: projection, paint: .corpus)))
                let painted = try SyntheticCorpus.box(footprint: (size.0, size.1), height: size.2, projection: projection, paint: paint)
                let plain = try SyntheticCorpus.box(footprint: (size.0, size.1), height: size.2, projection: projection, paint: unedged)
                #expect(painted.anchorX == flat.anchorX && painted.anchorY == flat.anchorY && plain.anchorX == flat.anchorX)
                let (image, width, height) = (painted.image, flat.image.width, flat.image.height)
                #expect(image.width == width && image.height == height)
                var edges = 0
                for y in 0..<height {
                    for x in 0..<width {
                        let was = try #require(flat.image[x, y])
                        let now = try #require(image[x, y])
                        // Without an edge every face is its paint's colour, pixel for pixel.
                        #expect(plain.image[x, y] == flatColours[was], "\(projection) \(size) at \(x), \(y)")
                        // With one, the same pixels are covered, and each is its face's colour or the edge's.
                        #expect(now == flatColours[was] || (now == paint.edge && was != .clear), "\(projection) \(size) at \(x), \(y)")
                        edges += now == paint.edge ? 1 : 0
                        // The outline is closed: a covered pixel beside a clear one, or on the image's side, is edge.
                        let beside = [flat.image[x - 1, y], flat.image[x + 1, y], flat.image[x, y - 1], flat.image[x, y + 1]]
                        if was != .clear, beside.contains(where: { $0 == nil || $0 == .clear }) {
                            #expect(now == paint.edge, "\(projection) \(size) at \(x), \(y)")
                        }
                    }
                }
                // An edge is a line: it grows with the outline, not with the area.
                #expect(edges >= width && edges <= 8 * (width + height), "\(projection) \(size): \(edges)")
            }
        }
        // Seen from the front the unit box is its top over one side, each inside a one-pixel border.
        let front = try SyntheticCorpus.box(footprint: (1, 1), height: 1, projection: .orthogonal, paint: paint).image
        #expect(front == (try expectedImage(width: 32, height: 48) { x, y in
            x == 0 || x == 31 || y == 0 || y == 31 || y == 32 || y == 47 ? paint.edge : (y < 32 ? paint.top : paint.sideJ)
        }))
        // On the (48, 28) diamond: the top's tip and the outermost pixel of each side are edge, the middles are not.
        let unit = try SyntheticCorpus.box(footprint: (1, 1), height: 1, projection: .diamond48x28, paint: paint).image
        #expect(unit[23, 0] == paint.edge && unit[24, 0] == paint.edge && unit[0, 20] == paint.edge && unit[47, 20] == paint.edge)
        #expect(unit[24, 7] == paint.top && unit[36, 30] == paint.sideI && unit[12, 30] == paint.sideJ && unit[22, 0] == .clear)
        // The faces' own edge bands, on a square: one pixel on every side, at either winding.
        var image = try PixelImage(width: 6, height: 6, filledWith: .clear)
        SyntheticCorpus.fill(&image, (1, 1), origin: (0, 0), (4, 0), (0, 4), .red, edge: .blue)
        let ringed = try expectedImage(width: 6, height: 6) { x, y in
            guard (1...4).contains(x), (1...4).contains(y) else { return nil }
            return x == 1 || x == 4 || y == 1 || y == 4 ? .blue : .red
        }
        #expect(image == ringed)
        var mirrored = try PixelImage(width: 6, height: 6, filledWith: .clear)
        SyntheticCorpus.fill(&mirrored, (1, 1), origin: (4, 4), (0, -4), (-4, 0), .red, edge: .blue)
        #expect(mirrored == ringed)
        // A sheared face, 6 across and (4, 4) down: its top and bottom rows are edge, and in the two rows
        // between only the first and the last pixel are. The second pixel of such a row lies exactly one band
        // (a whole pixel along the slanted side) inside, and the last but one exactly one band from the far
        // side: both are the face's colour, so the band is a pixel and not two.
        var sheared = try PixelImage(width: 10, height: 4, filledWith: .clear)
        SyntheticCorpus.fill(&sheared, (0, 0), origin: (0, 0), (6, 0), (4, 4), .red, edge: .blue)
        #expect(sheared == (try expectedImage(width: 10, height: 4) { x, y in
            guard (y...(y + 6)).contains(x) else { return nil }
            return y == 0 || y == 3 || x == y || x == y + 6 ? .blue : .red
        }))
        // A face too small to have an inside is all edge.
        var small = try PixelImage(width: 2, height: 2, filledWith: .clear)
        SyntheticCorpus.fill(&small, (0, 0), origin: (0, 0), (2, 0), (0, 2), .red, edge: .blue)
        #expect(small == (try PixelImage(width: 2, height: 2, filledWith: .blue)))
    }

    @Test func `E-CORPUS-1 lattice lines follow each projection's tiles from the origin`() throws {
        let color = RGBA8(44, 56, 88)
        // The orthogonal grid: every 32nd column and row, counted from the origin, also left of and above it.
        let square = try SyntheticCorpus.latticeLines(.orthogonal, origin: (5, 40), width: 70, height: 80, color: color)
        #expect(square == (try expectedImage(width: 70, height: 80) { x, y in (x - 5) % 32 == 0 || (y - 40 + 64) % 32 == 0 ? color : nil }))
        #expect(square[5, 0] == color && square[37, 1] == color && square[69, 79] == color && square[4, 9] == .clear && square[0, 8] == color)
        for projection in [CorpusProjection.diamond48x28, .diamond2to1] {
            let (tileWidth, tileHeight) = (projection.tileWidth, projection.tileHeight)
            let (width, height) = (3 * tileWidth, 4 * tileHeight)
            let lines = try SyntheticCorpus.latticeLines(projection, origin: (tileWidth, tileHeight), width: width, height: height, color: color)
            var count = 0
            for y in 0..<height {
                for x in 0..<width {
                    let pixel = try #require(lines[x, y])
                    #expect(pixel == color || pixel == .clear)
                    count += pixel == color ? 1 : 0
                    // The lattice repeats every tile across and every tile down.
                    if x + tileWidth < width { #expect(lines[x + tileWidth, y] == pixel, "\(projection) \(x), \(y)") }
                    if y + tileHeight < height { #expect(lines[x, y + tileHeight] == pixel, "\(projection) \(x), \(y)") }
                }
            }
            // Two lines cross every column once per tile height, each one pixel thick there; they share the
            // pixels where they cross.
            for x in 0..<width {
                let column = (0..<height).filter { lines[x, $0] == color }.count
                #expect(column <= 8 && column >= 4, "\(projection) column \(x): \(column)")
            }
            #expect(count * 4 < width * height && count >= 4 * width)
            // The origin's own pixel is where the lines of `i` 0 and `j` 0 meet; the tile's middle is free.
            #expect(lines[tileWidth, tileHeight] == color && lines[tileWidth - 1, tileHeight] == color)
            #expect(lines[tileWidth, tileHeight + tileHeight / 2] == .clear && lines[tileWidth, tileHeight + 1] == .clear)
            // Moving the origin moves the picture with it.
            let moved = try SyntheticCorpus.latticeLines(projection, origin: (tileWidth + 3, tileHeight + 5), width: width, height: height, color: color)
            #expect(moved[20 + 3, 9 + 5] == lines[20, 9] && moved[tileWidth + 3, tileHeight + 5] == color && moved != lines)
        }
        // The (48, 28) diamond's line of `i` 0, by hand: from the origin's pixel down to the left, the first
        // pixel whose centre is on or below 14 x + 24 y = 0, so 7 rows for every 12 columns; the last column is
        // the line of `j` 0 setting out to the right.
        let diamond = try SyntheticCorpus.latticeLines(.diamond48x28, origin: (24, 0), width: 26, height: 15, color: .red)
        #expect((0..<26).map { x in (0..<15).first { diamond[x, $0] == .red } } == [
            14, 13, 13, 12, 11, 11, 10, 10, 9, 8, 8, 7, 7, 6, 6, 5, 4, 4, 3, 3, 2, 1, 1, 0, 0, 1,
        ])
        // One pixel is a lattice of its own; a size no image has is refused with the size.
        #expect(try SyntheticCorpus.latticeLines(.orthogonal, origin: (0, 0), width: 1, height: 1, color: .red) == PixelImage(width: 1, height: 1, filledWith: .red))
        #expect(try SyntheticCorpus.latticeLines(.orthogonal, origin: (1, 1), width: 1, height: 1, color: .red) == PixelImage(width: 1, height: 1, filledWith: .clear))
        for (width, height) in [(0, 4), (4, 0), (-1, 4), (16385, 1)] {
            #expect(throws: EngineError.malformedAssetHeader(width: width, height: height, byteCount: 0)) {
                try SyntheticCorpus.latticeLines(.diamond2to1, origin: (0, 0), width: width, height: height, color: .red)
            }
        }
    }

    @Test func `E-CORPUS-1 a box of no size or too large is refused`() throws {
        for (i, j) in [(0, 1), (1, 0), (-1, 1), (1, -3), (16385, 1), (1, 16385), (Int.max, Int.max), (Int.min, 1)] {
            #expect(throws: EngineError.malformedAssetHeader(width: i, height: j, byteCount: 0)) {
                try SyntheticCorpus.box(footprint: (i, j), height: 1, projection: .orthogonal)
            }
        }
        for height in [-1, 16385, Int.max, Int.min] {
            #expect(throws: EngineError.malformedAssetHeader(width: 0, height: height, byteCount: 0)) {
                try SyntheticCorpus.box(footprint: (1, 1), height: height, projection: .diamond48x28)
            }
        }
        // Sides in range whose image is not: the image's own refusal, with its size.
        #expect(throws: EngineError.malformedAssetHeader(width: 32 * 513, height: 32 + 16, byteCount: 0)) {
            try SyntheticCorpus.box(footprint: (513, 1), height: 1, projection: .orthogonal)
        }
        #expect(throws: EngineError.malformedAssetHeader(width: 32, height: 32 + 16 * 16384, byteCount: 0)) {
            try SyntheticCorpus.box(footprint: (1, 1), height: 16384, projection: .orthogonal)
        }
        // The largest that fits.
        #expect(try SyntheticCorpus.box(footprint: (512, 1), height: 0, projection: .orthogonal).image.width == 16384)
        // A face without area fills nothing; a face is filled edges included.
        var image = try PixelImage(width: 4, height: 4, filledWith: .clear)
        SyntheticCorpus.fill(&image, (0, 0), origin: (0, 0), (2, 0), (4, 0), .red)
        SyntheticCorpus.fill(&image, (0, 0), origin: (0, 0), (0, 0), (0, 4), .red)
        #expect(image == (try PixelImage(width: 4, height: 4, filledWith: .clear)))
        SyntheticCorpus.fill(&image, (1, 1), origin: (0, 0), (2, 0), (0, 2), .red)
        #expect(image == (try expectedImage(width: 4, height: 4) { x, y in (1...2).contains(x) && (1...2).contains(y) ? .red : nil }))
        // The same face with its edges the other way round.
        var mirrored = try PixelImage(width: 4, height: 4, filledWith: .clear)
        SyntheticCorpus.fill(&mirrored, (1, 1), origin: (2, 0), (-2, 0), (0, 2), .red)
        #expect(mirrored == image)
        SyntheticCorpus.fill(&mirrored, (1, 1), origin: (2, 2), (0, -2), (-2, 0), .blue)
        #expect(mirrored == (try expectedImage(width: 4, height: 4) { x, y in (1...2).contains(x) && (1...2).contains(y) ? .blue : nil }))
    }

    @Test func `E-CORPUS-1 numbers render distinctly from 0 to 9 and with several digits`() throws {
        func drawn(_ number: Int, width: Int = 16, height: Int = 7, scale: Int = 1) throws -> PixelImage {
            var image = try PixelImage(width: width, height: height, filledWith: .black)
            SyntheticCorpus.draw(number, into: &image, originX: 0, originY: 0, width: width, height: height, scale: scale)
            return image
        }
        func rows(_ image: PixelImage) -> [String] {
            (0..<image.height).map { y in (0..<image.width).map { image[$0, y] == .white ? "#" : "." }.joined() }
        }
        #expect(Set(try (0...9).map { try drawn($0) }).count == 10)
        #expect(SyntheticCorpus.glyphs.count == 10 && SyntheticCorpus.glyphs.allSatisfy { $0.count == 5 && $0.allSatisfy { $0 < 8 } })
        // One digit, centred in 16x7: three columns starting at (16 - 3) / 2 = 6, five rows starting at 1.
        #expect(rows(try drawn(7)) == [
            "................", "......###.......", "........#.......", "........#.......", "........#.......", "........#.......", "................",
        ])
        #expect(rows(try drawn(1, width: 5, height: 5)) == ["..#..", ".##..", "..#..", "..#..", ".###."])
        // Two digits with one column between them: seven columns starting at (16 - 7) / 2 = 4.
        #expect(rows(try drawn(10)) == [
            "................", ".....#..###.....", "....##..#.#.....", ".....#..#.#.....", ".....#..#.#.....", "....###.###.....", "................",
        ])
        #expect(try drawn(99) != drawn(9) && drawn(-10) == drawn(10) && drawn(0) != drawn(8))
        // At scale 2 every glyph pixel is a 2x2 block.
        let big = try drawn(1, width: 6, height: 10, scale: 2)
        #expect(rows(big) == ["..##..", "..##..", "####..", "####..", "..##..", "..##..", "..##..", "..##..", "######", "######"])
        // Text wider than its box is clipped, never an error.
        #expect(rows(try drawn(123456, width: 4, height: 5)).allSatisfy { $0.count == 4 })
    }

    @Test func `E-CORPUS-1 generation is deterministic and sized as declared over 1000 seeded parameters`() throws {
        var random = SplitMix64(seed: 0x4845_0005)
        for _ in 0..<1000 {
            let width = Int.random(in: 1...24, using: &random), height = Int.random(in: 1...24, using: &random)
            let number = Int.random(in: -99...999, using: &random)
            let projection = try #require(CorpusProjection.allCases.randomElement(using: &random))
            let columns = Int.random(in: 1...4, using: &random), rows = Int.random(in: 1...4, using: &random)

            let images = [
                try SyntheticCorpus.alphaRamp(width: width, height: height), try SyntheticCorpus.colourRamp(width: width, height: height),
                try SyntheticCorpus.saturatedNeighbours(cell: width, columns: columns, rows: rows),
                try SyntheticCorpus.numberedSheet(columns: columns, rows: rows, cellWidth: width, cellHeight: height),
                try SyntheticCorpus.numberedTile(number, projection: projection),
            ]
            let again = [
                try SyntheticCorpus.alphaRamp(width: width, height: height), try SyntheticCorpus.colourRamp(width: width, height: height),
                try SyntheticCorpus.saturatedNeighbours(cell: width, columns: columns, rows: rows),
                try SyntheticCorpus.numberedSheet(columns: columns, rows: rows, cellWidth: width, cellHeight: height),
                try SyntheticCorpus.numberedTile(number, projection: projection),
            ]
            #expect(images == again)
            #expect(images.map(\.width) == [width, width, width * columns, width * columns, projection.tileWidth])
            #expect(images.map(\.height) == [height, height, width * rows, height * rows, projection.tileHeight])
            #expect(images.allSatisfy { $0.bytes.count == $0.width * $0.height * 4 })
        }
    }

    @Test func `E-CORPUS-1 a generator refuses a size it cannot make`() throws {
        #expect(throws: EngineError.malformedAssetHeader(width: 0, height: 4, byteCount: 0)) { try SyntheticCorpus.flat(.red, width: 0, height: 4) }
        #expect(throws: EngineError.malformedAssetHeader(width: 4, height: 0, byteCount: 0)) { try SyntheticCorpus.alphaRamp(width: 4, height: 0) }
        #expect(throws: EngineError.malformedAssetHeader(width: -1, height: 4, byteCount: 0)) { try SyntheticCorpus.colourRamp(width: -1, height: 4) }
        for (cell, columns, rows) in [(0, 2, 2), (2, 0, 2), (2, 2, 0), (-1, 2, 2)] {
            #expect(throws: EngineError.malformedAssetHeader(width: cell * columns, height: cell * rows, byteCount: 0)) {
                try SyntheticCorpus.saturatedNeighbours(cell: cell, columns: columns, rows: rows)
            }
        }
        for (columns, rows, width, height) in [(0, 1, 4, 4), (1, 0, 4, 4), (1, 1, 0, 4), (1, 1, 4, 0)] {
            #expect(throws: EngineError.malformedAssetHeader(width: columns * width, height: rows * height, byteCount: 0)) {
                try SyntheticCorpus.numberedSheet(columns: columns, rows: rows, cellWidth: width, cellHeight: height)
            }
        }
        // Factors are refused before they are multiplied: the largest integers throw instead of overflowing, and
        // the error reports the product clamped to what an Int holds.
        #expect(throws: EngineError.malformedAssetHeader(width: Int.max, height: Int.max, byteCount: 0)) { try SyntheticCorpus.saturatedNeighbours(cell: Int.max, columns: 2, rows: 2) }
        #expect(throws: EngineError.malformedAssetHeader(width: 2, height: Int.max, byteCount: 0)) { try SyntheticCorpus.saturatedNeighbours(cell: 1, columns: 2, rows: Int.max) }
        #expect(throws: EngineError.malformedAssetHeader(width: Int.max, height: 4, byteCount: 0)) { try SyntheticCorpus.saturatedNeighbours(cell: 2, columns: Int.max, rows: 2) }
        #expect(throws: EngineError.malformedAssetHeader(width: Int.max, height: Int.max, byteCount: 0)) {
            try SyntheticCorpus.numberedSheet(columns: Int.max, rows: Int.max, cellWidth: Int.max, cellHeight: Int.max)
        }
        #expect(throws: EngineError.malformedAssetHeader(width: Int.min, height: 4, byteCount: 0)) {
            try SyntheticCorpus.numberedSheet(columns: Int.min, rows: 1, cellWidth: 2, cellHeight: 4)
        }
        #expect(throws: EngineError.malformedAssetHeader(width: 4, height: Int.max, byteCount: 0)) {
            try SyntheticCorpus.numberedSheet(columns: 1, rows: 3, cellWidth: 4, cellHeight: Int.max)
        }
        #expect(throws: EngineError.malformedAssetHeader(width: 4, height: Int.max, byteCount: 0)) {
            try SyntheticCorpus.numberedSheet(columns: 1, rows: Int.max, cellWidth: 4, cellHeight: 3)
        }
        #expect(throws: EngineError.malformedAssetHeader(width: Int.max, height: 4, byteCount: 0)) {
            try SyntheticCorpus.numberedSheet(columns: 1, rows: 1, cellWidth: Int.max, cellHeight: 4)
        }
        #expect(SyntheticCorpus.product(3, 4) == 12 && SyntheticCorpus.product(-3, 4) == -12)
        #expect(SyntheticCorpus.product(Int.min, 2) == Int.min && SyntheticCorpus.product(2, Int.min) == Int.min)
        #expect(SyntheticCorpus.product(Int.min, -2) == Int.max && SyntheticCorpus.product(Int.max, 2) == Int.max)
        #expect(SyntheticCorpus.sides == 1...16384)
        // Each factor may be the maximum on its own, as long as the side is not past it.
        #expect(try SyntheticCorpus.saturatedNeighbours(cell: 1, columns: 16384, rows: 1).width == 16384)
        #expect(try SyntheticCorpus.numberedSheet(columns: 1, rows: 16384, cellWidth: 1, cellHeight: 1).height == 16384)
        #expect(try SyntheticCorpus.numberedSheet(columns: 16384, rows: 1, cellWidth: 1, cellHeight: 1).width == 16384)
        #expect(try SyntheticCorpus.numberedSheet(columns: 1, rows: 1, cellWidth: 16384, cellHeight: 1).width == 16384)
        #expect(try SyntheticCorpus.numberedSheet(columns: 1, rows: 1, cellWidth: 1, cellHeight: 16384).height == 16384)
        // Cells are square, so a cell past the maximum is too large on both sides.
        #expect(throws: EngineError.malformedAssetHeader(width: 16385, height: 16385, byteCount: 0)) { try SyntheticCorpus.saturatedNeighbours(cell: 16385, columns: 1, rows: 1) }
        #expect(throws: EngineError.malformedAssetHeader(width: 16385, height: 1, byteCount: 0)) { try SyntheticCorpus.numberedSheet(columns: 1, rows: 1, cellWidth: 16385, cellHeight: 1) }
    }
}
