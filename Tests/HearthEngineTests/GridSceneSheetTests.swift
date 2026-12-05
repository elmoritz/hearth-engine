#if os(macOS)
import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// E-GOLD-9: what the owner is given beside a grid scene's stored reference (HE-106). The annotated sheet is a
/// reading aid made from the reference's own pixels, and the base view and difference map are what a changed
/// reference is shown against. None of them is a reference, and no test compares a render with one: these tests
/// hold the makers to what they are made from.
@Suite struct GridSceneSheetTests {
    /// The picture a grid scene's reference holds, computed without a device (`GridSceneGPUTests.composite`).
    static func reference(_ projection: CorpusProjection) throws -> PixelImage {
        try GridSceneGPUTests.composite(projection, second: 0)
    }

    static func rows(_ image: PixelImage, _ ink: RGBA8) -> [String] {
        (0..<image.height).map { y in (0..<image.width).map { image[$0, y] == ink ? "#" : "." }.joined() }
    }

    static func temporary(_ name: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("hearth-\(name)-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.removeItem(at: root)
        return root
    }

    // MARK: the sheet

    @Test func `E-GOLD-9 the annotated sheet shows the reference with a number on every box and a legend`() throws {
        let front = try Self.reference(.orthogonal)
        let dark = RGBA8(0x1E, 0x23, 0x2B)
        for projection in CorpusProjection.allCases {
            let reference = try Self.reference(projection)
            let sheet = try GridSceneSheet.sheet(projection, reference: reference, front: projection == .orthogonal ? nil : front)
            // Made from the reference and the scene's data alone: the same sheet every time.
            #expect(sheet == (try GridSceneSheet.sheet(projection, reference: reference, front: projection == .orthogonal ? nil : front)))
            #expect(sheet.isOpaque && sheet[0, 0] == dark && sheet[sheet.width - 1, sheet.height - 1] == dark)
            // The pictures: the reference first and, beside a diamond view, the scene from the front. Each in a
            // one-pixel frame, its top-left at (9, 27): the margin, a title's height and the frame.
            let pictures = projection == .orthogonal ? [reference] : [reference, front]
            var left = 8
            for picture in pictures {
                #expect(sheet[left, 26] == GridSceneSheet.frame && sheet[left + picture.width + 1, 26 + picture.height + 1] == GridSceneSheet.frame)
                var changed = 0
                for y in 0..<picture.height {
                    for x in 0..<picture.width {
                        let shown = try #require(sheet[left + 1 + x, 27 + y])
                        if shown != picture[x, y] {
                            // The only pixels laid over a reference are the number plates: black, white digits.
                            #expect(shown == .black || shown == .white, "\(projection) at \(x), \(y)")
                            changed += 1
                        }
                    }
                }
                // Six plates of 7 by 9, none over another.
                #expect(changed == 6 * 63, "\(projection): \(changed)")
                left += picture.width + 2 + 8
            }
            #expect(sheet.width >= 16 + pictures.map { $0.width + 2 }.reduce(0, +) + 8 * (pictures.count - 1))
            // The legend, under the taller picture: a header, a row per box with its top's colour as the swatch,
            // the marker in its own colour, and the note on the height unit. Nine rows of 18.
            let legendTop = 26 + (pictures.map(\.height).max() ?? 0) + 2 + 8
            #expect(sheet.height == legendTop + 9 * 18 + 8)
            let hues = HarnessScene.gridBoxes.reversed().map(\.hue)
            #expect(hues.first == RGBA8(230, 159, 0) && hues.last == RGBA8(0, 114, 178))
            for (index, hue) in hues.enumerated() {
                let top = legendTop + (index + 1) * 18
                #expect(sheet[8, top] == hue && sheet[21, top + 13] == hue && sheet[22, top] == dark && sheet[8, top + 14] == dark, "\(projection) box \(index + 1)")
            }
            #expect(sheet[8, legendTop + 7 * 18] == RGBA8(255, 220, 60) && sheet[8, legendTop] == dark && sheet[8, legendTop + 8 * 18] == dark)
            // The text is there, in the light ink: every row has some, right of where a swatch goes.
            for row in 0..<9 {
                let inked = (0..<14).contains { y in (28..<sheet.width).contains { sheet[$0, legendTop + row * 18 + y] == GridSceneSheet.ink } }
                #expect(inked, "\(projection) row \(row)")
            }
            // And the titles above the pictures.
            #expect((8..<sheet.width).contains { x in (8..<22).contains { sheet[x, $0] == GridSceneSheet.ink } })
        }
        // The diamond views are wide enough for both pictures; the front view alone is as wide as its legend.
        let alone = try GridSceneSheet.sheet(.orthogonal, reference: front, front: nil)
        let beside = try GridSceneSheet.sheet(.diamond2to1, reference: try Self.reference(.diamond2to1), front: front)
        #expect(beside.width == 16 + 202 + 8 + 226 && beside.height == alone.height && alone.width > 16 + 226)
    }

    @Test func `E-GOLD-9 the sheet's numbers lie on what shows of each box's top`() throws {
        for projection in CorpusProjection.allCases {
            let reference = try Self.reference(projection)
            let drawn = GridSceneSheet.numbered(reference)
            #expect(drawn.hidden.isEmpty, "\(projection)")
            for box in HarnessScene.gridBoxes {
                // Every box shows enough of its top for its plate, the half-hidden hut behind the wall too: the
                // plate lies wholly on that box's own colour in the reference.
                let place = try #require(GridSceneSheet.platePlace(on: box.hue, in: reference, width: 7, height: 9))
                for y in 0..<9 {
                    for x in 0..<7 {
                        #expect(reference[place.x + x, place.y + y] == box.hue, "\(projection) box \(box.id)")
                    }
                }
                // The plate: black, with the box's number in white, one pixel in.
                var plate = try PixelImage(width: 7, height: 9, filledWith: .black)
                ReviewText.draw(String(box.id), into: &plate, x: 1, y: 1, scale: 1, color: .white)
                for y in 0..<9 {
                    for x in 0..<7 {
                        #expect(drawn.image[place.x + x, place.y + y] == plate[x, y], "\(projection) box \(box.id)")
                    }
                }
            }
        }
        // The legend names every box by that number, with its size and grid point, and the marker.
        let legend = GridSceneSheet.legend(hidden: [])
        #expect(legend.map(\.text) == [
            ["box", "w x l x h", "grid (i,j)"], ["1", "1x1x1", "(0,0)"], ["2", "1x3x2", "(1,0)"], ["3", "1x1x1", "(2,1)"], ["4", "1x1x1", "(2,2)"],
            ["5", "2x2x1", "(3,3)"], ["6", "1x1x1", "(5,5)"], ["marker", "at time 0", "(3,2)"], ["h counts half tiles"],
        ])
        #expect(legend.map(\.swatch) == [nil] + HarnessScene.gridBoxes.reversed().map(\.hue) + [HarnessScene.gridMarkerColor, nil])
        // Every character of the sheet's text has a glyph, or is a space.
        let titles = CorpusProjection.allCases.map(\.rawValue) + ["front (orthogonal)"]
        for character in (legend.flatMap(\.text) + titles + ["(0,0) hidden"]).joined() where character != " " {
            #expect(ReviewText.glyphs[character] != nil, "\(character)")
        }
        #expect(GridSceneSheet.label == "annotated for review" && GridSceneSheet.suffix == "annotated")
        // The sheet's own colours: the dark review background, the light one as ink, a grey frame between the
        // two, black plates. None is a colour of the scene, so nothing of the sheet reads as part of a reference.
        let own = [GridSceneSheet.background, GridSceneSheet.ink, GridSceneSheet.frame, GridSceneSheet.plate]
        #expect(own == [RGBA8(0x1E, 0x23, 0x2B), RGBA8(0xF3, 0xF2, 0xEE), RGBA8(96, 104, 120), RGBA8(0, 0, 0)])
        let scene = HarnessScene.gridBoxes.flatMap { [$0.paint.top, $0.paint.sideI, $0.paint.sideJ, $0.paint.edge ?? .clear] }
            + [HarnessScene.gridMarkerColor, HarnessScene.gridGround, HarnessScene.gridLine]
        #expect(own.allSatisfy { !scene.contains($0) })
        #expect(GridSceneSheet.margin == 8 && GridSceneSheet.gap == 8 && GridSceneSheet.textScale == 2 && GridSceneSheet.rowHeight == 18)
        #expect(GridSceneSheet.columns == [0, 8, 19])
    }

    @Test func `E-GOLD-9 a box of which nothing shows gets no number and the legend says so`() throws {
        // The rear hut painted out of the picture: nothing of its top's colour is left.
        let whole = try Self.reference(.diamond48x28)
        let hut = RGBA8(230, 159, 0)
        var without = whole
        for y in 0..<whole.height {
            for x in 0..<whole.width where whole[x, y] == hut {
                without.set(x: x, y: y, to: RGBA8(24, 32, 56))
            }
        }
        let drawn = GridSceneSheet.numbered(without)
        #expect(drawn.hidden == [1])
        #expect(Self.place(on: hut, in: without, width: 7, height: 9) == nil)
        // Five plates, where there were six.
        func plates(_ image: PixelImage, from picture: PixelImage) -> Int {
            (0..<image.height).reduce(0) { sum, y in sum + (0..<image.width).filter { image[$0, y] != picture[$0, y] }.count }
        }
        #expect(plates(drawn.image, from: without) == 5 * 63 && plates(GridSceneSheet.numbered(whole).image, from: whole) == 6 * 63)
        let legend = GridSceneSheet.legend(hidden: [1, 6])
        #expect(legend[1].text == ["1", "1x1x1", "(0,0) hidden"] && legend[2].text == ["2", "1x3x2", "(1,0)"] && legend[6].text == ["6", "1x1x1", "(5,5) hidden"])
        // The sheet's legend speaks of the reference it is for, not of the front view beside it.
        let front = try Self.reference(.orthogonal)
        let sheet = try GridSceneSheet.sheet(.diamond48x28, reference: without, front: front)
        let other = try GridSceneSheet.sheet(.diamond48x28, reference: whole, front: front)
        #expect(sheet.width == other.width && sheet.height == other.height && sheet != other)
        let legendTop = 26 + 258 + 8
        // "hidden" is written after the grid point of box 1 and of no other box.
        func inked(_ image: PixelImage, row: Int) -> Int {
            (0..<14).reduce(0) { sum, y in sum + (340..<image.width).filter { image[$0, legendTop + row * 18 + y] == GridSceneSheet.ink }.count }
        }
        #expect(inked(sheet, row: 1) > 0 && inked(other, row: 1) == 0 && inked(sheet, row: 2) == 0)
        // A picture where a box shows and leaves no room for a plate: the plate is centred on what shows.
        var sliver = try PixelImage(width: 20, height: 20, filledWith: .black)
        for y in 10...12 {
            for x in 10...12 {
                sliver.set(x: x, y: y, to: hut)
            }
        }
        #expect(Self.place(on: hut, in: sliver, width: 7, height: 9) == [8, 7])
    }

    /// `GridSceneSheet.platePlace` as a list, x then y.
    static func place(on hue: RGBA8, in image: PixelImage, width: Int, height: Int) -> [Int]? {
        GridSceneSheet.platePlace(on: hue, in: image, width: width, height: height).map { [$0.x, $0.y] }
    }

    @Test func `E-GOLD-9 a plate goes where it fits nearest the middle of what shows`() throws {
        let hue = RGBA8.red
        // A field of the colour: the plate in the middle; of the four places equally near, the first by rows.
        let field = try PixelImage(width: 20, height: 20, filledWith: hue)
        #expect(Self.place(on: hue, in: field, width: 7, height: 9) == [6, 5])
        #expect(Self.place(on: hue, in: field, width: 20, height: 20) == [0, 0])
        #expect(Self.place(on: hue, in: field, width: 2, height: 2) == [9, 9])
        // An L, a column of 10 on the left and a row of 10 along the bottom: the middle of what shows, (11, 19),
        // is off the colour, and the plate goes where it lies wholly on it, nearest that: in the column, its
        // centre (6.5, 18.5) at 4.5 and 0.5 away, the upper of the two rows equally near.
        let bent = try expectedImage(width: 30, height: 30, clear: .black) { x, y in x < 10 || y >= 20 ? hue : nil }
        #expect(Self.place(on: hue, in: bent, width: 7, height: 9) == [3, 14])
        // One pixel off the colour anywhere under the plate, and that place is not taken.
        var holed = field
        holed.set(x: 9, y: 9, to: .black)
        let moved = try #require(Self.place(on: hue, in: holed, width: 7, height: 9))
        #expect(!((moved[0]...(moved[0] + 6)).contains(9) && (moved[1]...(moved[1] + 8)).contains(9)) && moved != [6, 5])
        // A picture smaller than the plate has no place where it fits: centred on what shows, off the picture.
        let tiny = try PixelImage(width: 5, height: 5, filledWith: hue)
        #expect(Self.place(on: hue, in: tiny, width: 7, height: 9) == [-1, -2])
        // A plate exactly the picture's size fits once; one pixel wider does not.
        #expect(Self.place(on: hue, in: tiny, width: 5, height: 5) == [0, 0])
        #expect(Self.place(on: hue, in: tiny, width: 6, height: 5) == [-1, 0])
        // Nothing of the colour: no place. Another colour's pixels do not count.
        #expect(Self.place(on: .blue, in: field, width: 7, height: 9) == nil)
        // Over 1000 seeded pictures the place is the same asked twice, and where the plate fits it is on the colour.
        var random = SplitMix64(seed: 0x106_5EE7)
        for _ in 0..<1000 {
            let (width, height) = (Int.random(in: 1...24, using: &random), Int.random(in: 1...24, using: &random))
            let (left, top) = (Int.random(in: 0..<width, using: &random), Int.random(in: 0..<height, using: &random))
            let (right, bottom) = (Int.random(in: left..<width, using: &random), Int.random(in: top..<height, using: &random))
            let picture = try expectedImage(width: width, height: height, clear: .black) { x, y in
                (left...right).contains(x) && (top...bottom).contains(y) ? hue : nil
            }
            let (plateWidth, plateHeight) = (Int.random(in: 1...9, using: &random), Int.random(in: 1...9, using: &random))
            let found = try #require(Self.place(on: hue, in: picture, width: plateWidth, height: plateHeight))
            #expect(found == Self.place(on: hue, in: picture, width: plateWidth, height: plateHeight))
            if right - left + 1 >= plateWidth, bottom - top + 1 >= plateHeight {
                #expect(found[0] >= left && found[0] + plateWidth - 1 <= right && found[1] >= top && found[1] + plateHeight - 1 <= bottom)
                // As near the middle of the rectangle as a whole pixel allows.
                #expect(abs(2 * found[0] + plateWidth - (left + right + 1)) <= 1 && abs(2 * found[1] + plateHeight - (top + bottom + 1)) <= 1)
            } else {
                #expect(found == [(left + right) / 2 - plateWidth / 2, (top + bottom) / 2 - plateHeight / 2])
            }
        }
    }

    @Test func `E-GOLD-9 a sheet is refused for a picture that is not its scene's reference`() throws {
        let front = try Self.reference(.orthogonal)
        let diamond = try Self.reference(.diamond48x28)
        // A reference of another scene's size, and a front view that is not the orthogonal scene's.
        #expect(throws: EngineError.malformedAssetHeader(width: 224, height: 256, byteCount: 0)) {
            try GridSceneSheet.sheet(.diamond48x28, reference: front, front: front)
        }
        #expect(throws: EngineError.malformedAssetHeader(width: 160, height: 216, byteCount: 0)) {
            try GridSceneSheet.sheet(.diamond48x28, reference: diamond, front: diamond)
        }
        #expect(throws: EngineError.malformedAssetHeader(width: 160, height: 216, byteCount: 0)) {
            try GridSceneSheet.sheet(.orthogonal, reference: diamond, front: nil)
        }
        for (width, height) in [(159, 216), (160, 217), (1, 1)] {
            let odd = try PixelImage(width: width, height: height, filledWith: .black)
            #expect(throws: EngineError.malformedAssetHeader(width: width, height: height, byteCount: 0)) {
                try GridSceneSheet.sheet(.diamond48x28, reference: odd, front: front)
            }
        }
        // A picture of the right size that holds none of the scene: a sheet without numbers, every box hidden.
        let blank = try PixelImage(width: 160, height: 216, filledWith: RGBA8(24, 32, 56))
        #expect(GridSceneSheet.numbered(blank).hidden == [1, 2, 3, 4, 5, 6] && GridSceneSheet.numbered(blank).image == blank)
        #expect(throws: Never.self) { try GridSceneSheet.sheet(.diamond48x28, reference: blank, front: front) }
    }

    // MARK: the text

    @Test func `E-GOLD-9 the sheet's text draws five by seven glyphs at a scale`() throws {
        func drawn(_ text: String, width: Int, height: Int = 7, x: Int = 0, y: Int = 0, scale: Int = 1) throws -> [String] {
            var image = try PixelImage(width: width, height: height, filledWith: .black)
            ReviewText.draw(text, into: &image, x: x, y: y, scale: scale, color: .white)
            return Self.rows(image, .white)
        }
        #expect(try drawn("1", width: 5) == ["..#..", ".##..", "..#..", "..#..", "..#..", "..#..", ".###."])
        #expect(try drawn("x", width: 5) == [".....", ".....", "#...#", ".#.#.", "..#..", ".#.#.", "#...#"])
        // The next character starts six pixels on; a character without a glyph takes its place and draws nothing.
        let one = try drawn("1", width: 5)
        #expect(try drawn("1 1", width: 17) == one.map { $0 + "......." + $0 })
        #expect(try drawn("11", width: 11) == one.map { $0 + "." + $0 })
        #expect(try drawn("1?1", width: 17) == drawn("1 1", width: 17) && drawn("A", width: 5) == drawn("", width: 5))
        // At scale 2 every glyph pixel is a 2 by 2 block, and the advance is twelve.
        let big = try drawn("-", width: 10, height: 14, scale: 2)
        #expect(big == (0..<14).map { (6...7).contains($0) ? "##########" : ".........." })
        #expect(try drawn("--", width: 22, height: 14, scale: 2)[6] == "##########..##########")
        // Placed at an offset, and clipped at the picture's side without an error.
        #expect(try drawn("-", width: 8, x: 2, y: 1) == ["........", "........", "........", "........", "..#####.", "........", "........"])
        #expect(try drawn("-", width: 4, x: 2) == ["....", "....", "....", "..##", "....", "....", "...."])
        #expect(try drawn("-", width: 4, x: -3) == ["....", "....", "....", "##..", "....", "....", "...."])
        #expect(try drawn("8", width: 5, y: -20) == drawn("", width: 5))
        // Widths: the characters' places less the gap after the last.
        #expect(ReviewText.width(of: "", scale: 1) == 0 && ReviewText.width(of: "", scale: 3) == 0 && ReviewText.width(of: "1", scale: 1) == 5)
        #expect(ReviewText.width(of: "ab", scale: 1) == 11 && ReviewText.width(of: "ab", scale: 2) == 22 && ReviewText.width(of: "1x1x1", scale: 2) == 58)
        // The face: 42 glyphs of seven rows of five bits, no two alike, none empty.
        #expect(ReviewText.glyphs.count == 42 && ReviewText.glyphs.values.allSatisfy { $0.count == 7 && $0.allSatisfy { $0 < 32 } })
        #expect(Set(ReviewText.glyphs.values).count == 42 && ReviewText.glyphs.values.allSatisfy { $0.contains { $0 != 0 } })
        #expect("abcdefghijklmnopqrstuvwxyz0123456789(),.:-".allSatisfy { ReviewText.glyphs[$0] != nil })
        #expect(ReviewText.glyphWidth == 5 && ReviewText.glyphHeight == 7 && ReviewText.advance == 6)
    }

    // MARK: the files

    @Test func `E-GOLD-9 each stored reference gets its annotated sheet beside its view and nowhere under Tests`() throws {
        let root = try Self.temporary("grid-sheets")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Tests/HearthEngineTests/References/apple-m1")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = try EngineReference.store(deviceName: "Apple M1", repository: root)
        // Without the three references there is no sheet, and nothing is written.
        #expect(throws: GoldenError.self) { try EngineReference.writeGridSheets(in: store) }
        for projection in [CorpusProjection.diamond48x28, .diamond2to1] {
            _ = try store.record(try Self.reference(projection), name: EngineReference.gridName(projection))
        }
        #expect(throws: GoldenError.self) { try EngineReference.writeGridSheets(in: store) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.views.path).allSatisfy { !$0.contains("annotated") })
        _ = try store.record(try Self.reference(.orthogonal), name: EngineReference.gridName(.orthogonal))
        let stored = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()

        let sheets = try EngineReference.writeGridSheets(in: store)
        #expect(sheets == CorpusProjection.allCases.map { store.views.appendingPathComponent("E-GOLD-9-grid-\($0.rawValue).annotated.png") })
        let front = try Self.reference(.orthogonal)
        for (projection, file) in zip(CorpusProjection.allCases, sheets) {
            // The file is the sheet of the stored reference, as the harness encodes any picture.
            let expected = try GridSceneSheet.sheet(projection, reference: try Self.reference(projection), front: projection == .orthogonal ? nil : front)
            #expect([UInt8](try Data(contentsOf: file)) == PNGEncoder.encode(expected), "\(projection)")
        }
        // Written again, the same bytes; the reference folder holds the three references and nothing else.
        let first = try sheets.map { try Data(contentsOf: $0) }
        #expect(try EngineReference.writeGridSheets(in: store) == sheets && sheets.map { try Data(contentsOf: $0) } == first)
        #expect(Set(first).count == 3)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == stored && stored.count == 3)
        // A sheet is made from the stored file: another reference, another sheet.
        _ = try store.record(try GridSceneGPUTests.composite(.orthogonal, second: 2), name: EngineReference.gridName(.orthogonal))
        _ = try EngineReference.writeGridSheets(in: store)
        #expect(try sheets.map { try Data(contentsOf: $0) }.allSatisfy { !first.contains($0) })
        #expect(EngineReference.gridName(.diamond2to1) == "E-GOLD-9 grid-diamond2to1")
    }

    @Test func `E-GOLD-9 a reference that changed since the base gets the base's view and the difference`() throws {
        let root = try Self.temporary("grid-base")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Tests/HearthEngineTests/References/apple-m1")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = try EngineReference.store(deviceName: "Apple M1", repository: root)
        let name = EngineReference.gridName(.orthogonal)
        let now = try Self.reference(.orthogonal)
        let candidate = try store.record(now, name: name)
        let tier = GoldenTier.nearExact(.catalogue)
        func views() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: store.views.path).sorted() }
        let before = try views()

        // New since the base, or the same bytes as there: no difference, and nothing written.
        #expect(try EngineReference.baseDifference(name: name, tier: tier, base: nil, in: store) == nil)
        #expect(try EngineReference.baseDifference(name: name, tier: tier, base: Data(PNGEncoder.encode(now)), in: store) == nil)
        #expect(try views() == before)

        // Other bytes at the base: the base's view and the map of the two, bound to the candidate's hash.
        let old = try GridSceneGPUTests.composite(.orthogonal, second: 1)
        let oldBytes = Data(PNGEncoder.encode(old))
        let difference = try #require(try EngineReference.baseDifference(name: name, tier: tier, base: oldBytes, in: store))
        #expect(difference == (try store.writeBaseDiff(of: oldBytes, against: now, tier: tier, name: name)))
        #expect(!difference.passed)
        #expect(difference.view.view == store.views.appendingPathComponent("E-GOLD-9-grid-orthogonal.at-base.view.json"))
        #expect(difference.diff == store.views.appendingPathComponent("E-GOLD-9-grid-orthogonal.at-base.diff.png"))
        let view = try String(contentsOf: difference.view.view, encoding: .utf8)
        #expect(view.contains("\"candidate_sha256\": \"\(candidate.sha256)\"") && view.contains("\"reference_sha256\": \"\(ReferenceView.sha256(oldBytes))\""))
        #expect(try views() == (before + ["E-GOLD-9-grid-orthogonal.at-base.diff.png", "E-GOLD-9-grid-orthogonal.at-base.view.json"]).sorted())
        // A reference that changed in bytes and is still within the tier has its map too.
        var near = now
        near.set(x: 0, y: 0, to: RGBA8(25, 32, 56))
        let close = try #require(try EngineReference.baseDifference(name: name, tier: tier, base: Data(PNGEncoder.encode(near)), in: store))
        #expect(close.passed)

        // Bytes at the base that are no reference of the harness, or of another size, have no difference: typed.
        #expect(throws: GoldenError.self) { try EngineReference.baseDifference(name: name, tier: tier, base: Data([1, 2, 3]), in: store) }
        let small = Data(PNGEncoder.encode(try PixelImage(width: 2, height: 2, filledWith: .black)))
        #expect(throws: GoldenError.sizeMismatch(actualWidth: 224, actualHeight: 256, expectedWidth: 2, expectedHeight: 2)) {
            try EngineReference.baseDifference(name: name, tier: tier, base: small, in: store)
        }
        // A reference that is not stored cannot have changed: the read fails, as any read of it does.
        #expect(throws: (any Error).self) { try EngineReference.baseDifference(name: "E-GOLD-9 absent", tier: tier, base: oldBytes, in: store) }
        #expect(throws: GoldenError.evidenceName("x.diff")) { try EngineReference.baseDifference(name: "x.diff", tier: tier, base: oldBytes, in: store) }
    }

    @Test func `E-GOLD-9 the base of a reference is read from where the branch left main`() throws {
        // In this checkout: a file every commit has, a path none has, and a trunk that does not exist.
        let manifest = try #require(Repo.bytesAtBase("Package.swift"))
        #expect(String(decoding: manifest, as: UTF8.self).contains("HearthEngine"))
        #expect(Repo.bytesAtBase("Tests/HearthEngineTests/References/apple-m1/absent.png") == nil)
        #expect(Repo.bytesAtBase("Package.swift", trunk: "no-such-branch-106") == nil)
        #expect(Repo.git(["rev-parse", "--is-inside-work-tree"]).map { String(decoding: $0, as: UTF8.self) } == "true\n")
        #expect(Repo.git(["no-such-command"]) == nil)
        // The base is one commit: the one both this head and main descend from.
        let base = try #require(Repo.git(["merge-base", "main", "HEAD"]).map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) })
        #expect(base.count == 40 && Repo.git(["show", "\(base):Package.swift"]) == manifest)
        #expect(Repo.git(["merge-base", "--is-ancestor", base, "HEAD"]) != nil && Repo.git(["merge-base", "--is-ancestor", base, "main"]) != nil)
        // Outside a checkout there is no base to read.
        let outside = try Self.temporary("no-repository")
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        #expect(Repo.bytesAtBase("Package.swift", in: outside) == nil && Repo.git(["rev-parse", "HEAD"], in: outside) == nil)
        // A folder that is not there cannot be asked at all.
        #expect(Repo.git(["rev-parse", "HEAD"], in: outside.appendingPathComponent("absent")) == nil)
    }
}
#endif
