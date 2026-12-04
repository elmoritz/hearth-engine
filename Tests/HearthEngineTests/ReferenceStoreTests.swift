import Foundation
import HearthEngine
import Testing

@testable import HearthHarness

/// E-GOLD-8: a stored reference is written and read by one pair of harness functions (HE-75). `record` writes
/// the premultiplied readback and its view, `read` gives it back, and the files a comparison leaves for a person
/// (`.actual.png`, `.expected.png`, a composite) cannot become a reference through either.
@Suite struct ReferenceStoreTests {
    static let folder = "Tests/HearthEngineTests/References/apple-m"

    /// A repository root that does not exist yet.
    static func scratch(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("hearth-store-\(name)-\(ProcessInfo.processInfo.processIdentifier)")
    }

    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    static func bytes(_ url: URL) throws -> [UInt8] {
        [UInt8](try Data(contentsOf: url))
    }

    /// `ReferenceViewTests.edges()` (opaque, half-transparent, clear and faint pixels) with the two things straight
    /// alpha cannot hold: a colour under alpha 0 and light beyond its alpha.
    static func mixed() throws -> PixelImage {
        var image = try ReferenceViewTests.edges()
        image.set(x: 1, y: 0, to: RGBA8(200, 100, 50, 0))
        image.set(x: 2, y: 0, to: RGBA8(255, 255, 255, 1))
        return image
    }

    // MARK: files written by hand, one fault each

    static func file(_ chunks: [(type: String, payload: [UInt8])]) -> [UInt8] {
        PNGEncoder.signature + chunks.flatMap { PNGEncoder.chunk($0.type, $0.payload) }
    }

    static func header(_ width: UInt32, _ height: UInt32, _ format: [UInt8] = [8, 6, 0, 0, 0]) -> [UInt8] {
        PNGEncoder.bigEndian(width) + PNGEncoder.bigEndian(height) + format
    }

    /// A zlib stream of stored blocks holding `raw`, split at `lengths` (one block by default); `flags` replaces
    /// the blocks' header bytes and `nlen` the complement of the first block's length.
    static func zlib(_ raw: [UInt8], blocks lengths: [Int]? = nil, flags: [UInt8]? = nil, nlen: Int? = nil, adler: UInt32? = nil) -> [UInt8] {
        let lengths = lengths ?? [raw.count]
        var data: [UInt8] = [0x78, 0x01]
        var offset = 0
        for (index, length) in lengths.enumerated() {
            data.append(flags?[index] ?? (index == lengths.count - 1 ? 1 : 0))
            let inverse = index == 0 ? (nlen ?? ~length) : ~length
            data += [UInt8(length & 0xff), UInt8(length >> 8), UInt8(inverse & 0xff), UInt8((inverse >> 8) & 0xff)]
            let end = min(raw.count, offset + length)
            data += raw[min(offset, end)..<end]
            offset = end
        }
        return data + PNGEncoder.bigEndian(adler ?? PNGEncoder.adler32(raw))
    }

    /// One pixel, (10, 20, 30, 40): a filter byte and four bytes.
    static let row: [UInt8] = [0, 10, 20, 30, 40]

    static func onePixel(header: [UInt8]? = nil, data: [UInt8]? = nil) -> [UInt8] {
        file([("IHDR", header ?? Self.header(1, 1)), ("IDAT", data ?? zlib(row)), ("IEND", [])])
    }

    /// The same pixel as zlib compresses it (`zlib.compress(..., 9)` of Python 3, written out here): a PNG any
    /// viewer opens and the harness never wrote.
    static let compressed: [UInt8] = [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01,
        0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41,
        0x54, 0x78, 0xDA, 0x63, 0xE0, 0x12, 0x91, 0xD3, 0x00, 0x00, 0x00, 0xCD, 0x00, 0x65, 0xB5, 0xC7, 0x96, 0x52, 0x00, 0x00,
        0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
    ]

    static func changed(_ png: [UInt8], at index: Int, by mask: UInt8 = 1) -> [UInt8] {
        var out = png
        out[index] ^= mask
        return out
    }

    // MARK: happy

    @Test func `E-GOLD-8 recording writes the encoding its view and returns path hash and view`() throws {
        let root = Self.scratch("record")
        try? FileManager.default.removeItem(at: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReferenceStore(repository: root, folder: Self.folder)
        #expect(ReferenceStore.viewFolder == ".build/reference-views")
        #expect(store.references == root.appendingPathComponent("Tests/HearthEngineTests/References/apple-m"))
        #expect(store.views == root.appendingPathComponent(".build/reference-views"))
        #expect(store == ReferenceStore(references: store.references, views: store.views))
        #expect(store != ReferenceStore(references: store.views, views: store.references))

        let image = try ReferenceViewTests.edges()
        let stored = try store.record(image, name: "E-ALPHA-1 edge")

        // The stored file: the image as it is (premultiplied), encoded, and nothing else in the folder.
        #expect(stored.file == store.references.appendingPathComponent("E-ALPHA-1-edge.png"))
        let written = try Self.bytes(stored.file)
        #expect(written == PNGEncoder.encode(image))
        #expect(written != PNGEncoder.encode(image.unpremultiplied()))
        #expect(try ReferenceViewTests.names(in: store.references) == ["E-ALPHA-1-edge.png"])
        // The hash Evidence lists is the stored file's, as `shasum -a 256` prints it.
        #expect(stored.sha256 == ReferenceView.sha256(written) && stored.sha256.count == 64)

        // The view: what `ReferenceView.write` leaves for those bytes, in the view folder.
        #expect(stored.view == ReferenceViewFiles(
            view: store.views.appendingPathComponent("E-ALPHA-1-edge.view.json"),
            composites: [
                store.views.appendingPathComponent("E-ALPHA-1-edge.over-1E232B.png"),
                store.views.appendingPathComponent("E-ALPHA-1-edge.over-F3F2EE.png"),
            ]))
        #expect(try ReferenceViewTests.names(in: store.views) == [
            "E-ALPHA-1-edge.over-1E232B.png", "E-ALPHA-1-edge.over-F3F2EE.png", "E-ALPHA-1-edge.view.json",
        ])
        let other = root.appendingPathComponent("by-hand")
        let byHand = try ReferenceView.write(image, storedAs: written, name: "E-ALPHA-1 edge", to: other)
        #expect(try Data(contentsOf: stored.view.view) == Data(contentsOf: byHand.view))
        #expect(try String(contentsOf: stored.view.view, encoding: .utf8).contains("\"reference_sha256\": \"\(stored.sha256)\""))
        #expect(try PNGDecoder.decode(try Self.bytes(stored.view.composites[0])) == image.composited(over: ReviewBackground.dark.color))
        #expect(try PNGDecoder.decode(try Self.bytes(stored.view.composites[1])) == image.composited(over: ReviewBackground.light.color))

        // An opaque image: the stored file and the view file alone.
        let solid = try PixelImage(width: 2, height: 2, filledWith: RGBA8(10, 200, 30))
        let opaque = try store.record(solid, name: "solid")
        #expect(opaque.file == store.references.appendingPathComponent("solid.png"))
        #expect(opaque.view == ReferenceViewFiles(view: store.views.appendingPathComponent("solid.view.json"), composites: []))
        #expect(try Self.bytes(opaque.file) == PNGEncoder.encode(solid))
        #expect(opaque.sha256 == ReferenceView.sha256(PNGEncoder.encode(solid)) && opaque.sha256 != stored.sha256)
        #expect(try ReferenceViewTests.names(in: store.references) == ["E-ALPHA-1-edge.png", "solid.png"])
    }

    @Test func `E-GOLD-8 reading gives the premultiplied image back for opaque partly transparent and alpha 0 pixels`() throws {
        let root = Self.scratch("read")
        try? FileManager.default.removeItem(at: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReferenceStore(repository: root, folder: Self.folder)
        let image = try Self.mixed()
        _ = try store.record(image, name: "mixed")

        // Another value over the same folders: the store holds no state but the two paths.
        let read = try ReferenceStore(references: store.references, views: store.views).read(name: "mixed")
        #expect(read == image)
        #expect(read.width == 3 && read.height == 5)
        for y in 0..<5 {
            for x in 0..<3 {
                #expect(read[x, y] == image[x, y] && read[x, y] != nil, "\(x),\(y)")
            }
        }
        // Opaque, partly transparent, and the pixels straight alpha cannot hold: all as recorded.
        #expect(read[0, 0] == .white && read[1, 1] == ReferenceViewTests.halfWhite && read[1, 2] == RGBA8(188, 0, 0, 128))
        #expect(read[2, 4] == .clear && read[1, 0] == RGBA8(200, 100, 50, 0) && read[2, 0] == RGBA8(255, 255, 255, 1))
        // Nothing was un-premultiplied on the way in or out.
        #expect(read != image.unpremultiplied() && image.unpremultiplied()[1, 1] == RGBA8(255, 255, 255, 128))
        #expect(image.unpremultiplied()[1, 0] == .clear)
    }

    @Test func `E-GOLD-8 the view of the image at the base is written from the old file's bytes`() throws {
        let root = Self.scratch("base")
        try? FileManager.default.removeItem(at: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReferenceStore(repository: root, folder: Self.folder)
        let old = try Self.mixed()
        var new = old
        new.set(x: 1, y: 3, to: RGBA8(0, 0, 188, 128))

        let first = try store.record(old, name: "E-ALPHA-1 edge")
        let oldBytes = try Data(contentsOf: first.file)
        let second = try store.record(new, name: "E-ALPHA-1 edge")
        #expect(second.file == first.file && second.sha256 != first.sha256)
        let current = try ([second.view.view] + second.view.composites).map { try Data(contentsOf: $0) }

        let base = try store.writeBaseView(of: oldBytes, name: "E-ALPHA-1 edge")

        #expect(base == ReferenceViewFiles(
            view: store.views.appendingPathComponent("E-ALPHA-1-edge.at-base.view.json"),
            composites: [
                store.views.appendingPathComponent("E-ALPHA-1-edge.at-base.over-1E232B.png"),
                store.views.appendingPathComponent("E-ALPHA-1-edge.at-base.over-F3F2EE.png"),
            ]))
        // It names the old file's hash and shows the old image, as `ReferenceView.write` makes it for those bytes.
        let other = root.appendingPathComponent("by-hand")
        let byHand = try ReferenceView.write(old, storedAs: oldBytes, name: "E-ALPHA-1-edge.at-base", to: other)
        #expect(try Data(contentsOf: base.view) == Data(contentsOf: byHand.view))
        #expect(try String(contentsOf: base.view, encoding: .utf8).contains("\"reference_sha256\": \"\(first.sha256)\""))
        #expect(try PNGDecoder.decode(try Self.bytes(base.composites[0])) == old.composited(over: ReviewBackground.dark.color))
        #expect(try PNGDecoder.decode(try Self.bytes(base.composites[1])) == old.composited(over: ReviewBackground.light.color))
        #expect(try PNGDecoder.decode(try Self.bytes(base.composites[0])) != new.composited(over: ReviewBackground.dark.color))
        // The candidate's own view and the stored file are as they were.
        #expect(try ([second.view.view] + second.view.composites).map { try Data(contentsOf: $0) } == current)
        #expect(try Self.bytes(second.file) == PNGEncoder.encode(new))
        #expect(try ReferenceViewTests.names(in: store.references) == ["E-ALPHA-1-edge.png"])
        // The bytes as an array, the way a process's output arrives.
        #expect(try store.writeBaseView(of: [UInt8](oldBytes), name: "E-ALPHA-1 edge") == base)
        // No reference is named like a base view: its own view would be written over this one.
        let baseView = try ([base.view] + base.composites).map { try Data(contentsOf: $0) }
        #expect(throws: GoldenError.evidenceName("E-ALPHA-1-edge.at-base")) { try store.record(new, name: "E-ALPHA-1 edge.at-base") }
        #expect(throws: GoldenError.evidenceName("E-ALPHA-1-edge.at-base")) { try store.read(name: "E-ALPHA-1 edge.at-base") }
        #expect(throws: GoldenError.evidenceName("E-ALPHA-1-edge.at-base")) {
            try store.writeBaseView(of: oldBytes, name: "E-ALPHA-1 edge.at-base")
        }
        #expect(try ([base.view] + base.composites).map { try Data(contentsOf: $0) } == baseView)
        #expect(try ReferenceViewTests.names(in: store.references) == ["E-ALPHA-1-edge.png"])
        #expect(try ReferenceViewTests.names(in: store.views).filter { $0.contains("at-base.at-base") }.isEmpty)

        // An opaque image at the base: its view file alone.
        let solid = try PixelImage(width: 2, height: 2, filledWith: RGBA8(10, 200, 30))
        let opaque = try store.writeBaseView(of: PNGEncoder.encode(solid), name: "solid")
        #expect(opaque == ReferenceViewFiles(view: store.views.appendingPathComponent("solid.at-base.view.json"), composites: []))

        // Old bytes the harness never wrote have no view: a typed error naming the file, nothing written.
        #expect(throws: GoldenError.unreadableReference("other.png", .zlibHeader)) {
            try store.writeBaseView(of: Self.compressed, name: "other")
        }
        #expect(throws: GoldenError.unreadableReference("other.png", .signature)) {
            try store.writeBaseView(of: Data(), name: "other")
        }
        #expect(try ReferenceViewTests.names(in: store.views).filter { $0.hasPrefix("other") }.isEmpty)
    }

    /// What a view file says, as JSON.
    static func view(_ url: URL) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    @Test func `E-GOLD-8 the difference of the image at the base is written with its view and bound to both images`() throws {
        let root = Self.scratch("diff")
        try? FileManager.default.removeItem(at: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReferenceStore(repository: root, folder: Self.folder)
        let old = try Self.mixed()
        // One channel of one pixel by 2/255: the reference changed in bytes and is within the catalogue's tier.
        var new = old
        new.set(x: 1, y: 3, to: RGBA8(190, 188, 188, 128))
        let tier = GoldenTier.nearExact(.catalogue)
        #expect(try GoldenCheck.check(new, against: old, tier: tier, name: "x", artifactDirectory: root).artifacts.isEmpty)

        let first = try store.record(old, name: "E-ALPHA-1 edge")
        let oldBytes = try Data(contentsOf: first.file)
        let second = try store.record(new, name: "E-ALPHA-1 edge")
        #expect(second.sha256 != first.sha256)
        let current = try ([second.file, second.view.view] + second.view.composites).map { try Data(contentsOf: $0) }

        let base = try store.writeBaseDiff(of: oldBytes, against: new, tier: tier, name: "E-ALPHA-1 edge")

        // The view of the image at the base, as `writeBaseView` names it, and the map beside it.
        #expect(base.view == ReferenceViewFiles(
            view: store.views.appendingPathComponent("E-ALPHA-1-edge.at-base.view.json"),
            composites: [
                store.views.appendingPathComponent("E-ALPHA-1-edge.at-base.over-1E232B.png"),
                store.views.appendingPathComponent("E-ALPHA-1-edge.at-base.over-F3F2EE.png"),
            ]))
        #expect(base.diff == store.views.appendingPathComponent("E-ALPHA-1-edge.at-base.diff.png"))
        #expect(base.passed)
        #expect(base.summary == "near-exact: largest difference 2/255, 0 of 15 pixels over 2/255")
        #expect(try ReferenceViewTests.names(in: store.views) == [
            "E-ALPHA-1-edge.at-base.diff.png", "E-ALPHA-1-edge.at-base.over-1E232B.png", "E-ALPHA-1-edge.at-base.over-F3F2EE.png",
            "E-ALPHA-1-edge.at-base.view.json", "E-ALPHA-1-edge.over-1E232B.png", "E-ALPHA-1-edge.over-F3F2EE.png",
            "E-ALPHA-1-edge.view.json",
        ])

        // The map: the difference of the two images, 2/255 shown as 32, opaque; not either image.
        let written = try Self.bytes(base.diff)
        let map = try PNGDecoder.decode(written)
        var expected = try PixelImage(width: 3, height: 5, filledWith: RGBA8(0, 0, 0))
        expected.set(x: 1, y: 3, to: RGBA8(32, 32, 32))
        #expect(map == expected && map.isOpaque)
        #expect(try map == NearExact.differenceMap(new, old))
        #expect(written == PNGEncoder.encode(expected))

        // The view: the base view, and one entry more that names the map, its hash and the candidate's.
        let byHand = try ReferenceView.write(old, storedAs: oldBytes, name: "E-ALPHA-1-edge.at-base", to: root.appendingPathComponent("by-hand"))
        let plain = try String(contentsOf: byHand.view, encoding: .utf8)
        let text = try String(contentsOf: base.view.view, encoding: .utf8)
        let entry = "  \"diff\": {\"candidate_sha256\": \"\(second.sha256)\", \"file\": \"E-ALPHA-1-edge.at-base.diff.png\", "
            + "\"sha256\": \"\(ReferenceView.sha256(written))\"},\n"
        #expect(!plain.contains("diff") && plain.contains("  ],\n  \"opaque\": false,\n"))
        #expect(text == plain.replacingOccurrences(of: "  ],\n  \"opaque\"", with: "  ],\n\(entry)  \"opaque\""))
        let read = try Self.view(base.view.view)
        #expect(read["diff"] as? [String: String] == [
            "candidate_sha256": second.sha256, "file": "E-ALPHA-1-edge.at-base.diff.png", "sha256": ReferenceView.sha256(written),
        ])
        #expect(read["reference_sha256"] as? String == first.sha256 && read["schema"] as? String == "hearth.reference-view/1")
        #expect(Set(read.keys) == ["composites", "diff", "opaque", "reference_sha256", "schema"])
        #expect(try PNGDecoder.decode(try Self.bytes(base.view.composites[0])) == old.composited(over: ReviewBackground.dark.color))
        #expect(try PNGDecoder.decode(try Self.bytes(base.view.composites[1])) == old.composited(over: ReviewBackground.light.color))

        // The candidate's file and view are as they were, and nothing else lies under `Tests/`.
        #expect(try ([second.file, second.view.view] + second.view.composites).map { try Data(contentsOf: $0) } == current)
        #expect(try ReferenceViewTests.names(in: store.references) == ["E-ALPHA-1-edge.png"])

        // Again, the bytes as an array: the same files. Against another candidate: another map and another hash.
        #expect(try store.writeBaseDiff(of: [UInt8](oldBytes), against: new, tier: tier, name: "E-ALPHA-1 edge") == base)
        #expect(try String(contentsOf: base.view.view, encoding: .utf8) == text)
        var third = old
        third.set(x: 0, y: 0, to: RGBA8(255, 255, 250))
        let other = try store.writeBaseDiff(of: oldBytes, against: third, tier: tier, name: "E-ALPHA-1 edge")
        // One pixel of fifteen over 2/255 is more than the tier's one in a thousand: not passed, and written.
        #expect(other.view == base.view && other.diff == base.diff && !other.passed)
        #expect(other.summary == "near-exact: largest difference 5/255, 1 of 15 pixels over 2/255")
        let thirdHash = ReferenceView.sha256(PNGEncoder.encode(third))
        let replaced = try #require(try Self.view(base.view.view)["diff"] as? [String: String])
        #expect(replaced["candidate_sha256"] == thirdHash && thirdHash != second.sha256)
        #expect(replaced["sha256"] == ReferenceView.sha256(try Self.bytes(base.diff)) && replaced["sha256"] != ReferenceView.sha256(written))
        #expect(try PNGDecoder.decode(try Self.bytes(base.diff))[0, 0] == RGBA8(80, 80, 80))

        // The view alone, written afterwards, records no difference: `stage` refuses it for a changed reference.
        _ = try store.writeBaseView(of: oldBytes, name: "E-ALPHA-1 edge")
        #expect(try String(contentsOf: base.view.view, encoding: .utf8) == plain)

        // An opaque image at the base: the view file and the map, no composite. One pixel is an image too.
        let solid = try PixelImage(width: 1, height: 1, filledWith: RGBA8(10, 200, 30))
        let opaque = try store.writeBaseDiff(of: PNGEncoder.encode(solid), against: solid, tier: tier, name: "solid")
        #expect(opaque.view == ReferenceViewFiles(view: store.views.appendingPathComponent("solid.at-base.view.json"), composites: []))
        #expect(opaque.diff == store.views.appendingPathComponent("solid.at-base.diff.png") && opaque.passed)
        #expect(try ReferenceViewTests.names(in: store.views).filter { $0.hasPrefix("solid") } == ["solid.at-base.diff.png", "solid.at-base.view.json"])
        #expect(try PNGDecoder.decode(try Self.bytes(opaque.diff)) == PixelImage(width: 1, height: 1, filledWith: RGBA8(0, 0, 0)))
        // Nothing changed: the candidate the view names is the image at the base.
        let same = try #require(try Self.view(opaque.view.view)["diff"] as? [String: String])
        #expect(same["candidate_sha256"] == ReferenceView.sha256(PNGEncoder.encode(solid)))
        #expect(try Self.view(opaque.view.view)["reference_sha256"] as? String == same["candidate_sha256"])
    }

    @Test func `E-GOLD-8 the difference follows the tier and a failing comparison is written all the same`() throws {
        let root = Self.scratch("tier")
        try? FileManager.default.removeItem(at: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReferenceStore(repository: root, folder: Self.folder)
        let old = try GoldenTests.noise(16, 16, seed: 86)
        var new = old
        for (x, y) in [(3, 3), (4, 3), (12, 9)] {
            let pixel = try #require(old[x, y])
            new.set(x: x, y: y, to: RGBA8(255 - pixel.r, 255 - pixel.g, 255 - pixel.b, pixel.a))
        }
        let stored = PNGEncoder.encode(old)
        func map(_ difference: BaseDifference) throws -> PixelImage {
            try PNGDecoder.decode(try Self.bytes(difference.diff))
        }

        // The FLIP tier: the FLIP map of the new image against the old one, under the same name.
        let measured = try FLIP.compare(new, old, pixelsPerDegree: 67)
        let loose = FLIPThreshold(mean: 1, percentile99: 1)
        let flip = try store.writeBaseDiff(of: stored, against: new, tier: .flip(loose, pixelsPerDegree: 67), name: "noise")
        #expect(flip.diff == store.views.appendingPathComponent("noise.at-base.diff.png"))
        #expect(try map(flip) == measured.mapImage)
        #expect(try map(flip) != NearExact.differenceMap(new, old))
        #expect(try map(flip).isOpaque)
        #expect(flip.passed && measured.mean > 0)
        #expect(flip.summary == "FLIP: mean \(measured.mean) (limit \(loose.mean)), 99th percentile \(measured.percentile99) (limit \(loose.percentile99))")
        // Another viewing condition is another map.
        let near = try store.writeBaseDiff(of: stored, against: new, tier: .flip(loose, pixelsPerDegree: 20), name: "noise")
        #expect(try map(near) == FLIP.compare(new, old, pixelsPerDegree: 20).mapImage)
        #expect(try map(near) != measured.mapImage)

        // Over the tier's limit: not passed, and the same map written, with its record.
        let none = FLIPThreshold(mean: 0, percentile99: 0)
        let tight = try store.writeBaseDiff(of: stored, against: new, tier: .flip(none, pixelsPerDegree: 67), name: "noise")
        #expect(!tight.passed && tight.diff == flip.diff && tight.view == flip.view)
        #expect(try map(tight) == measured.mapImage)
        let record = try #require(try Self.view(tight.view.view)["diff"] as? [String: String])
        #expect(record == [
            "candidate_sha256": ReferenceView.sha256(PNGEncoder.encode(new)), "file": "noise.at-base.diff.png",
            "sha256": ReferenceView.sha256(PNGEncoder.encode(measured.mapImage)),
        ])

        // The near-exact tier on the same pair: the grey map, whether the comparison passes or not.
        let exact = try store.writeBaseDiff(of: stored, against: new, tier: .nearExact(.exact), name: "noise")
        #expect(!exact.passed && exact.summary.hasSuffix(", 3 of 256 pixels over 0/255"))
        #expect(try map(exact) == NearExact.differenceMap(new, old))
        let wide = NearExactTolerance(typicalDelta: 255, typicalPerMille: 0, maximumDelta: 255)
        let lenient = try store.writeBaseDiff(of: stored, against: new, tier: .nearExact(wide), name: "noise")
        #expect(lenient.passed && lenient.summary.hasSuffix(", 0 of 256 pixels over 255/255"))
        #expect(try map(lenient) == map(exact))

        // The same image on both sides: a black map, and passed on the tier that allows no difference.
        let same = try store.writeBaseDiff(of: stored, against: old, tier: .nearExact(.exact), name: "noise")
        #expect(same.passed && same.summary == "near-exact: largest difference 0/255, 0 of 256 pixels over 0/255")
        #expect(try map(same) == PixelImage(width: 16, height: 16, filledWith: RGBA8(0, 0, 0)))
    }

    @Test func `E-GOLD-8 every base difference is the map of its two images and names both`() throws {
        let root = Self.scratch("maps")
        try? FileManager.default.removeItem(at: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReferenceStore(repository: root, folder: Self.folder)
        var random = SplitMix64(seed: 86)
        var passed = 0
        for index in 0..<1000 {
            let width = Int.random(in: 1...6, using: &random)
            let height = Int.random(in: 1...6, using: &random)
            let bytes = (0..<(width * height * 4)).map { _ in UInt8.random(in: 0...255, using: &random) }
            let old = try PixelImage(width: width, height: height, bytes: bytes)
            // None to three bytes moved by up to 12: within the tier, over its typical limit, or over its largest.
            var changed = bytes
            for _ in 0..<Int.random(in: 0...3, using: &random) {
                let position = Int.random(in: 0..<changed.count, using: &random)
                changed[position] = UInt8(clamping: Int(changed[position]) + Int.random(in: -12...12, using: &random))
            }
            let new = try PixelImage(width: width, height: height, bytes: changed)
            let stored = PNGEncoder.encode(old)

            let base = try store.writeBaseDiff(of: stored, against: new, tier: .nearExact(.catalogue), name: "pair")

            let written = try Self.bytes(base.diff)
            let map = try PNGDecoder.decode(written)
            #expect(try map == NearExact.differenceMap(new, old), "case \(index)")
            #expect(map.isOpaque && map.width == width && map.height == height, "case \(index)")
            #expect(try base.passed == NearExact.compare(new, old).passed, "case \(index)")
            passed += base.passed ? 1 : 0
            let view = try Self.view(base.view.view)
            #expect(view["diff"] as? [String: String] == [
                "candidate_sha256": ReferenceView.sha256(PNGEncoder.encode(new)), "file": "pair.at-base.diff.png",
                "sha256": ReferenceView.sha256(written),
            ], "case \(index)")
            #expect(view["reference_sha256"] as? String == ReferenceView.sha256(stored), "case \(index)")
        }
        // Both verdicts were seen: the map does not depend on it.
        #expect(passed > 100 && passed < 900, "\(passed)")
    }

    // MARK: unhappy

    @Test func `E-GOLD-8 a base difference that cannot be made is a typed error and nothing is written`() throws {
        let root = Self.scratch("no-diff")
        try? FileManager.default.removeItem(at: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReferenceStore(repository: root, folder: Self.folder)
        let old = try Self.mixed()
        let stored = PNGEncoder.encode(old)
        let near = GoldenTier.nearExact(.catalogue)
        let flip = GoldenTier.flip(FLIPThreshold(mean: 1, percentile99: 1), pixelsPerDegree: 67)

        // Two images of different sizes have no map, on either tier, whichever side differs.
        for (width, height) in [(2, 2), (3, 4), (4, 5), (5, 3)] {
            let other = try PixelImage(width: width, height: height, filledWith: .white)
            let mismatch = GoldenError.sizeMismatch(actualWidth: width, actualHeight: height, expectedWidth: 3, expectedHeight: 5)
            #expect(throws: mismatch, "\(width)x\(height)") { try store.writeBaseDiff(of: stored, against: other, tier: near, name: "x") }
            #expect(throws: mismatch, "\(width)x\(height)") { try store.writeBaseDiff(of: stored, against: other, tier: flip, name: "x") }
        }
        // Old bytes the harness never wrote: the file's name and the reader's reason, before anything is measured.
        let small = try PixelImage(width: 2, height: 2, filledWith: .white)
        #expect(throws: GoldenError.unreadableReference("x.png", .zlibHeader)) {
            try store.writeBaseDiff(of: Self.compressed, against: old, tier: near, name: "x")
        }
        #expect(throws: GoldenError.unreadableReference("x.png", .signature)) {
            try store.writeBaseDiff(of: Data(), against: small, tier: near, name: "x")
        }
        // A name the store refuses, before the bytes are read.
        for name in ["x.at-base", "x.diff", "x.flip.png", "x.actual", "x.over-1E232B"] {
            #expect(throws: GoldenError.evidenceName(name), "\(name)") {
                try store.writeBaseDiff(of: Self.compressed, against: old, tier: near, name: name)
            }
        }
        // A viewing condition the FLIP filters are not defined for: the value, and the edges of the range hold.
        for (value, text) in [(0.0, "0.0"), (0.999, "0.999"), (1024.5, "1024.5"), (Double.nan, "nan"), (-Double.infinity, "-inf")] {
            #expect(throws: GoldenError.invalidPixelsPerDegree(text)) {
                try store.writeBaseDiff(of: stored, against: old, tier: .flip(FLIPThreshold(mean: 1, percentile99: 1), pixelsPerDegree: value), name: "x")
            }
        }
        // Not one folder was made for any of these.
        #expect(!Self.exists(root))

        // A file where the view folder should be: the error names that folder, and neither map nor view exists.
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data([1]).write(to: root.appendingPathComponent(".build"))
        do {
            _ = try store.writeBaseDiff(of: stored, against: old, tier: near, name: "blocked")
            Issue.record("writing a difference into a file must fail")
        } catch GoldenError.artifactWriteFailed(let message) {
            #expect(message.hasPrefix(store.views.path + ": "))
        }
        #expect(try Data(contentsOf: root.appendingPathComponent(".build")) == Data([1]))
        #expect(try ReferenceViewTests.names(in: root) == [".build"])
    }

    @Test func `E-GOLD-8 a name ending actual expected or over-hex is refused and nothing is written`() throws {
        let root = Self.scratch("names")
        try? FileManager.default.removeItem(at: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReferenceStore(repository: root, folder: Self.folder)
        let image = try Self.mixed()
        let names = [
            "x.actual", "x.expected", "x.over-1E232B", "x.over-F3F2EE", "x.actual.png", "x.expected.png", "x.over-1E232B.png",
            "E-ALPHA-1 edge/apple-m.actual", "actual", "expected.png", "x.at-base", "x.at-base.png",
            "x.diff", "x.flip", "x.diff.png", "x.flip.png", "x.at-base.diff", "flip",
        ]
        for name in names {
            let refusal = GoldenError.evidenceName(GoldenCheck.fileStem(name))
            #expect(throws: refusal, "\(name)") { try store.record(image, name: name) }
            #expect(throws: refusal, "\(name)") { try store.read(name: name) }
            #expect(throws: refusal, "\(name)") { try store.writeBaseView(of: PNGEncoder.encode(image), name: name) }
            #expect(throws: refusal, "\(name)") {
                try store.writeBaseDiff(of: PNGEncoder.encode(image), against: image, tier: .nearExact(.catalogue), name: name)
            }
        }
        #expect(GoldenCheck.fileStem("E-ALPHA-1 edge/apple-m.actual") == "E-ALPHA-1-edge-apple-m.actual")
        // Refused before a folder exists.
        #expect(!Self.exists(root))
    }

    @Test func `E-GOLD-8 control actual.png from a failed comparison is refused and read as a reference is not the image`() throws {
        let root = Self.scratch("control")
        try? FileManager.default.removeItem(at: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReferenceStore(repository: root, folder: Self.folder)
        let actual = try Self.mixed()
        let expected = try PixelImage(width: 3, height: 5, filledWith: ReferenceViewTests.halfWhite)

        let outcome = try GoldenCheck.check(
            actual, against: expected, tier: .nearExact(.exact), name: "E-ALPHA-1 edge", artifactDirectory: root.appendingPathComponent("evidence"))
        try #require(!outcome.passed && outcome.artifacts.count == 3)
        #expect(outcome.artifacts.map(\.lastPathComponent) == ["E-ALPHA-1-edge.actual.png", "E-ALPHA-1-edge.expected.png", "E-ALPHA-1-edge.diff.png"])

        // What a failed comparison leaves is the straight-alpha picture, not the image that was compared.
        let evidence = try Self.bytes(outcome.artifacts[0])
        let decoded = try PNGDecoder.decode(evidence)
        #expect(decoded == actual.unpremultiplied() && decoded != actual)
        #expect(decoded[1, 1] == RGBA8(255, 255, 255, 128) && actual[1, 1] == RGBA8(188, 188, 188, 128))
        #expect(decoded[1, 0] == .clear && actual[1, 0] == RGBA8(200, 100, 50, 0))

        // Recorded under the name it has, with or without the extension: refused, and nothing is written. The
        // difference map too (HE-86): it is a measurement of two images and neither of them.
        for artifact in outcome.artifacts {
            let file = artifact.lastPathComponent
            let stem = String(file.dropLast(4))
            let pixels = try PNGDecoder.decode(try Self.bytes(artifact))
            #expect(throws: GoldenError.evidenceName(stem)) { try store.record(pixels, name: stem) }
            #expect(throws: GoldenError.evidenceName(file)) { try store.record(pixels, name: file) }
        }
        #expect(!Self.exists(store.references) && !Self.exists(store.views))

        // Copied into the folder by hand under its own name: the store does not read it as a reference.
        try FileManager.default.createDirectory(at: store.references, withIntermediateDirectories: true)
        try Data(evidence).write(to: store.references.appendingPathComponent("E-ALPHA-1-edge.actual.png"))
        #expect(throws: GoldenError.evidenceName("E-ALPHA-1-edge.actual")) { try store.read(name: "E-ALPHA-1-edge.actual") }
        // Renamed by hand, the way this ticket closes: it reads, and it is not the image back.
        try Data(evidence).write(to: store.references.appendingPathComponent("copied.png"))
        #expect(try store.read(name: "copied") == actual.unpremultiplied())
        #expect(try store.read(name: "copied") != actual)

        // The pair, given the image: the image back, and another file than the evidence.
        let stored = try store.record(actual, name: "E-ALPHA-1 edge")
        #expect(try store.read(name: "E-ALPHA-1 edge") == actual)
        #expect(stored.sha256 != ReferenceView.sha256(evidence))
        #expect(stored.file.lastPathComponent == "E-ALPHA-1-edge.png")
    }

    @Test func `E-GOLD-8 a file that is not what the encoder writes is a typed error`() throws {
        let pixel = try PixelImage(width: 1, height: 1, bytes: [10, 20, 30, 40])
        let good = Self.onePixel()
        // The parts written here are the encoder's file: each case below differs from it in one thing.
        #expect(good == PNGEncoder.encode(pixel))
        #expect(try PNGDecoder.decode(good) == pixel)
        let tall: [UInt8] = Self.row + [0, 50, 60, 70, 80]
        #expect(try PNGDecoder.decode(Self.onePixel(header: Self.header(1, 2), data: Self.zlib(tall)))[0, 1] == RGBA8(50, 60, 70, 80))

        let chunks = ["IHDR", "IDAT", "IEND"]
        let idat = Self.zlib(Self.row)
        let deflated: [UInt8] = [0x63, 0xE0, 0x12, 0x91, 0xD3, 0x00, 0x00]
        let cases: [(what: String, png: [UInt8], fault: PNGFault)] = [
            ("nothing", [], .signature),
            ("seven bytes", Array(good[0..<7]), .signature),
            ("the first byte changed", Self.changed(good, at: 0), .signature),
            ("the last signature byte changed", Self.changed(good, at: 7), .signature),
            ("the signature alone", Array(good[0..<8]), .chunkLayout([])),
            ("cut inside a chunk's length and type", Array(good[0..<19]), .truncated),
            ("cut inside a chunk's payload", Array(good[0..<20]), .truncated),
            ("cut one byte short", Array(good.dropLast()), .truncated),
            ("cut before IEND's checksum", Array(good.dropLast(4)), .truncated),
            ("a length past the end", Array(good[0..<8]) + [0xFF, 0xFF, 0xFF, 0xFF] + Array(good[12...]), .truncated),
            ("one byte after IEND", good + [0], .truncated),
            ("IHDR's checksum changed", Self.changed(good, at: 29), .checksum(chunk: "IHDR")),
            ("a pixel changed under IDAT's checksum", Self.changed(good, at: 50), .checksum(chunk: "IDAT")),
            ("the last byte changed", Self.changed(good, at: good.count - 1), .checksum(chunk: "IEND")),
            ("a text chunk", Self.file([("IHDR", Self.header(1, 1)), ("tEXt", Array("a\0b".utf8)), ("IDAT", idat), ("IEND", [])]),
             .chunkLayout(["IHDR", "tEXt", "IDAT", "IEND"])),
            ("two data chunks", Self.file([("IHDR", Self.header(1, 1)), ("IDAT", Array(idat[0..<6])), ("IDAT", Array(idat[6...])), ("IEND", [])]),
             .chunkLayout(["IHDR", "IDAT", "IDAT", "IEND"])),
            ("no end chunk", Self.file([("IHDR", Self.header(1, 1)), ("IDAT", idat)]), .chunkLayout(["IHDR", "IDAT"])),
            ("a second end chunk", good + PNGEncoder.chunk("IEND", []), .chunkLayout(["IHDR", "IDAT", "IEND", "IEND"])),
            ("the header second", Self.file([("IDAT", idat), ("IHDR", Self.header(1, 1)), ("IEND", [])]), .chunkLayout(["IDAT", "IHDR", "IEND"])),
            ("a header of 12 bytes", Self.onePixel(header: Array(Self.header(1, 1).dropLast())), .chunkLayout(chunks)),
            ("a header of 14 bytes", Self.onePixel(header: Self.header(1, 1) + [0]), .chunkLayout(chunks)),
            ("an end chunk that holds a byte", Self.file([("IHDR", Self.header(1, 1)), ("IDAT", idat), ("IEND", [0])]), .chunkLayout(chunks)),
            ("RGB without alpha", Self.onePixel(header: Self.header(1, 1, [8, 2, 0, 0, 0]), data: Self.zlib([0, 10, 20, 30])), .format([8, 2, 0, 0, 0])),
            ("a palette", Self.onePixel(header: Self.header(1, 1, [8, 3, 0, 0, 0])), .format([8, 3, 0, 0, 0])),
            ("16 bits per channel", Self.onePixel(header: Self.header(1, 1, [16, 6, 0, 0, 0])), .format([16, 6, 0, 0, 0])),
            ("another compression method", Self.onePixel(header: Self.header(1, 1, [8, 6, 1, 0, 0])), .format([8, 6, 1, 0, 0])),
            ("another filter method", Self.onePixel(header: Self.header(1, 1, [8, 6, 0, 1, 0])), .format([8, 6, 0, 1, 0])),
            ("interlaced", Self.onePixel(header: Self.header(1, 1, [8, 6, 0, 0, 1])), .format([8, 6, 0, 0, 1])),
            ("no width", Self.onePixel(header: Self.header(0, 1)), .size(width: 0, height: 1)),
            ("no height", Self.onePixel(header: Self.header(1, 0)), .size(width: 1, height: 0)),
            ("one past the widest", Self.onePixel(header: Self.header(16385, 1)), .size(width: 16385, height: 1)),
            ("one past the tallest", Self.onePixel(header: Self.header(1, 16385)), .size(width: 1, height: 16385)),
            ("the largest sides a header can name", Self.onePixel(header: Self.header(.max, .max)), .size(width: 4_294_967_295, height: 4_294_967_295)),
            ("compressed by zlib", Self.compressed, .zlibHeader),
            ("no data", Self.onePixel(data: []), .zlibHeader),
            ("one byte of data", Self.onePixel(data: [0x78]), .zlibHeader),
            ("zlib's default level", Self.onePixel(data: [0x78, 0x9C] + Array(idat[2...])), .zlibHeader),
            ("another window", Self.onePixel(data: [0x68, 0x01] + Array(idat[2...])), .zlibHeader),
            ("a fixed-Huffman block", Self.onePixel(data: [0x78, 0x01] + deflated + Array(idat.suffix(4))), .compressedBlock),
            ("a block of type 1 that is not the last", Self.onePixel(data: Self.zlib(Self.row, flags: [2])), .compressedBlock),
            ("a reserved bit in a block's header", Self.onePixel(data: Self.zlib(Self.row, flags: [0x81])), .compressedBlock),
            // The data ends on the block's fifth header byte: the header is whole, so the block type is what is judged.
            ("a compressed block's header at the very end", Self.onePixel(data: [0x78, 0x01, 2, 0, 0, 0xFF, 0xFF]), .compressedBlock),
            ("a stored block's header at the very end", Self.onePixel(data: [0x78, 0x01, 1, 0, 0, 0xFF, 0xFF]), .deflate),
            ("a compressed block's header one byte short", Self.onePixel(data: [0x78, 0x01, 2, 0, 0, 0xFF]), .deflate),
            ("the zlib header alone", Self.onePixel(data: [0x78, 0x01]), .deflate),
            ("a block cut in its header", Self.onePixel(data: [0x78, 0x01, 1, 5, 0, 0xFA]), .deflate),
            ("a length and its complement that disagree", Self.onePixel(data: Self.zlib(Self.row, nlen: ~4)), .deflate),
            ("a block longer than the data", Self.onePixel(data: Self.zlib(Self.row, blocks: [20])), .deflate),
            ("no last block", Self.onePixel(data: Self.zlib(Self.row, flags: [0])), .deflate),
            ("a byte after the checksum", Self.onePixel(data: idat + [0]), .deflate),
            ("a checksum of three bytes", Self.onePixel(data: Array(idat.dropLast())), .deflate),
            ("no checksum", Self.onePixel(data: Array(idat.dropLast(4))), .deflate),
            ("another Adler-32", Self.onePixel(data: Self.zlib(Self.row, adler: PNGEncoder.adler32(Self.row) ^ 1)), .adler),
            ("a row short", Self.onePixel(header: Self.header(1, 2)), .scanlines),
            ("a pixel short", Self.onePixel(header: Self.header(2, 1)), .scanlines),
            ("a row too many", Self.onePixel(data: Self.zlib(tall)), .scanlines),
            ("a byte too many", Self.onePixel(data: Self.zlib(Self.row + [0])), .scanlines),
            ("no rows", Self.onePixel(data: Self.zlib([])), .scanlines),
            ("a filtered first row", Self.onePixel(data: Self.zlib([1, 10, 20, 30, 40])), .filter(row: 0)),
            ("a filtered second row", Self.onePixel(header: Self.header(1, 2), data: Self.zlib(Self.row + [2, 50, 60, 70, 80])), .filter(row: 1)),
            ("two blocks where the encoder writes one", Self.onePixel(data: Self.zlib(Self.row, blocks: [3, 2])), .notCanonical),
            ("an empty last block", Self.onePixel(data: Self.zlib(Self.row, blocks: [5, 0])), .notCanonical),
            ("an empty first block", Self.onePixel(data: Self.zlib(Self.row, blocks: [0, 5])), .notCanonical),
        ]
        for (what, png, fault) in cases {
            #expect(png != good, "\(what)")
            #expect(throws: fault, "\(what)") { try PNGDecoder.decode(png) }
        }
        // Every fault the reader has is thrown above.
        let thrown = Set(cases.map { String(describing: $0.fault).prefix { $0 != "(" } })
        #expect(thrown == [
            "signature", "truncated", "checksum", "chunkLayout", "format", "size", "zlibHeader", "compressedBlock", "deflate", "adler",
            "scanlines", "filter", "notCanonical",
        ])

        // Through the store: the file's name and the reader's reason, for a file put in the folder by other means.
        let root = Self.scratch("faults")
        try? FileManager.default.removeItem(at: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReferenceStore(repository: root, folder: Self.folder)
        try FileManager.default.createDirectory(at: store.references, withIntermediateDirectories: true)
        let rgb = Self.onePixel(header: Self.header(1, 1, [8, 2, 0, 0, 0]), data: Self.zlib([0, 10, 20, 30]))
        let foreign: [(name: String, png: [UInt8], fault: PNGFault)] = [
            ("exported", Self.compressed, .zlibHeader), ("rgb", rgb, .format([8, 2, 0, 0, 0])), ("empty", [], .signature),
        ]
        for (name, png, fault) in foreign {
            try Data(png).write(to: store.references.appendingPathComponent("\(name).png"))
            #expect(throws: GoldenError.unreadableReference("\(name).png", fault)) { try store.read(name: name) }
        }
        try Data(good).write(to: store.references.appendingPathComponent("good.png"))
        #expect(try store.read(name: "good") == pixel)
    }

    @Test func `E-GOLD-8 a missing reference and folders that cannot be written are typed errors`() throws {
        let root = Self.scratch("blocked")
        try? FileManager.default.removeItem(at: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReferenceStore(repository: root, folder: Self.folder)
        let image = try Self.mixed()

        // Nothing stored yet, with and without the folder.
        for _ in 0..<2 {
            do {
                _ = try store.read(name: "absent")
                Issue.record("reading a file that is not there must fail")
            } catch GoldenError.referenceReadFailed(let message) {
                #expect(message.hasPrefix(store.references.appendingPathComponent("absent.png").path + ": "))
            }
            try FileManager.default.createDirectory(at: store.references, withIntermediateDirectories: true)
        }
        try FileManager.default.removeItem(at: root)

        // A file where the view folder should be: nothing is stored without its view.
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data([1]).write(to: root.appendingPathComponent(".build"))
        do {
            _ = try store.record(image, name: "blocked")
            Issue.record("writing a view into a file must fail")
        } catch GoldenError.artifactWriteFailed(let message) {
            #expect(message.hasPrefix(store.views.path + ": "))
        }
        #expect(!Self.exists(root.appendingPathComponent("Tests")))
        #expect(try Data(contentsOf: root.appendingPathComponent(".build")) == Data([1]))
        try FileManager.default.removeItem(at: root)

        // A file where the reference folder should be: the error names that folder, and the file is left as it was.
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data([1]).write(to: root.appendingPathComponent("Tests"))
        do {
            _ = try store.record(image, name: "blocked")
            Issue.record("writing a reference into a file must fail")
        } catch GoldenError.artifactWriteFailed(let message) {
            #expect(message.hasPrefix(store.references.path + ": "))
        }
        #expect(try Data(contentsOf: root.appendingPathComponent("Tests")) == Data([1]))
    }

    // MARK: edge

    @Test func `E-GOLD-8 every prefix of a file and the empty file are typed errors`() throws {
        for image in [try PixelImage(width: 1, height: 1, bytes: [10, 20, 30, 40]), try Self.mixed()] {
            let png = PNGEncoder.encode(image)
            var decoded = [Int]()
            for count in 0..<png.count {
                do {
                    _ = try PNGDecoder.decode(Array(png[0..<count]))
                    decoded.append(count)
                } catch {
                }
            }
            #expect(decoded.isEmpty, "a prefix of \(decoded) bytes decoded")
            #expect(try PNGDecoder.decode(png) == image)
        }
    }

    @Test func `E-GOLD-8 names at the boundary of the rule`() throws {
        let root = Self.scratch("boundary")
        try? FileManager.default.removeItem(at: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReferenceStore(repository: root, folder: Self.folder)
        let image = try PixelImage(width: 1, height: 1, filledWith: .white)

        // One character away from an evidence name on each side: a reference like any other.
        let accepted = [
            "x.over-1E232", "x.over-1E232B7", "x.over-1E232G", "x.over-", "x.over", "x.overlay", "over-1E232B-x", "x.over_1E232B",
            "actually", "x.actual.v2", "x.actualx", "xactual", "x-actual", "x.expected-", "unexpected", "x.png", "png",
            "x.at-bas", "x.at-base2", "x.at_base", "x.atbase", "x-at-base", "at-base-x", "x.at-base.v2", "x.base",
            "x.dif", "x.diffs", "x.diff.v2", "x-diff", "diff-x", "xdiff", "x.fli", "x.flipped", "x.flip.v2", "x-flip", "x.at-base.diff2",
        ]
        for name in accepted {
            #expect(!ReferenceStore.isEvidenceName(name), "\(name)")
            #expect(try store.record(image, name: name).file.lastPathComponent == "\(name).png", "\(name)")
            #expect(try store.read(name: name) == image, "\(name)")
        }
        // Any case, with the extension once or twice, and with nothing in front.
        let refused = [
            "x.actual", "x.ACTUAL", "x.Actual.PNG", "x.actual.png.png", "x..actual", ".actual", "actual", "x.expected", "x.EXPECTED.png",
            "expected", "x.over-1E232B", "x.over-f3f2ee", "x.OVER-000000", "over-abcdef", "x.over-09AFaf.png",
            "x.at-base", "x.AT-BASE", "x.At-Base.png", "at-base", "x..at-base",
            // The difference maps: a failed comparison's on either tier, and the one of a base view.
            "x.diff", "x.DIFF", "x.Diff.png", "diff", "x..diff", "x.flip", "x.FLIP.png", "flip", "x.at-base.diff", "x.at-base.diff.png",
        ]
        for name in refused {
            #expect(ReferenceStore.isEvidenceName(name), "\(name)")
            #expect(throws: GoldenError.evidenceName(name), "\(name)") { try store.record(image, name: name) }
        }
        #expect(!ReferenceStore.isEvidenceName(""))
        #expect(try ReferenceViewTests.names(in: store.references).count == accepted.count)

        // A name with nothing a file may hold falls back to the comparison's stem, as its view does.
        let unnamed = try store.record(image, name: "")
        #expect(unnamed.file.lastPathComponent == "golden.png" && unnamed.view.view.lastPathComponent == "golden.view.json")
        #expect(try store.read(name: "") == image)
        #expect(try store.writeBaseView(of: PNGEncoder.encode(image), name: "").view.lastPathComponent == "golden.at-base.view.json")
        // The stem is what is judged: a path separator becomes `-` and does not hide the ending.
        #expect(throws: GoldenError.evidenceName("a-b.expected")) { try store.record(image, name: "a/b.expected") }
    }

    @Test func `E-GOLD-8 one pixel the widest row and the block boundary round trip and a second recording replaces the first`() throws {
        let root = Self.scratch("sizes")
        try? FileManager.default.removeItem(at: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReferenceStore(repository: root, folder: Self.folder)
        // 16383 pixels fill one stored block to two bytes short; a 16384-wide row is 65537 bytes and takes two.
        for (width, height, seed) in [(1, 1, 1), (16383, 1, 2), (16384, 1, 3), (1, 16384, 4), (3, 5, 5), (257, 129, 6)] {
            let image = try GoldenTests.noise(width, height, seed: UInt64(seed))
            let stored = try store.record(image, name: "noise-\(width)x\(height)")
            #expect(try store.read(name: "noise-\(width)x\(height)") == image, "\(width)x\(height)")
            #expect(try PNGDecoder.decode(try Self.bytes(stored.file)) == image, "\(width)x\(height)")
        }

        // Twice the same image: the same bytes, hash and view. Another image under the name: it replaces both.
        let one = try Self.mixed()
        let first = try store.record(one, name: "again")
        let before = try ([first.file, first.view.view] + first.view.composites).map { try Data(contentsOf: $0) }
        let second = try store.record(one, name: "again")
        #expect(second == first)
        #expect(try ([second.file, second.view.view] + second.view.composites).map { try Data(contentsOf: $0) } == before)

        let other = try PixelImage(width: 3, height: 5, filledWith: RGBA8(0, 0, 0, 128))
        let replaced = try store.record(other, name: "again")
        #expect(replaced.file == first.file && replaced.sha256 != first.sha256)
        #expect(try store.read(name: "again") == other)
        #expect(try String(contentsOf: replaced.view.view, encoding: .utf8).contains("\"reference_sha256\": \"\(replaced.sha256)\""))
        #expect(try store.record(one, name: "again") == first)
    }

    // MARK: properties

    @Test func `E-GOLD-8 every image decodes to itself and every changed byte is refused`() throws {
        var random = SplitMix64(seed: 75)
        var guessed = [String]()
        for index in 0..<1000 {
            let width = Int.random(in: 1...6, using: &random)
            let height = Int.random(in: 1...6, using: &random)
            let image = try PixelImage(
                width: width, height: height, bytes: (0..<(width * height * 4)).map { _ in UInt8.random(in: 0...255, using: &random) })
            let png = PNGEncoder.encode(image)
            let decoded = try PNGDecoder.decode(png)
            #expect(decoded == image)
            #expect(PNGEncoder.encode(decoded) == png)

            // One byte changed, anywhere in the file: refused, whatever it was.
            let position = Int.random(in: 0..<png.count, using: &random)
            let damaged = Self.changed(png, at: position, by: UInt8.random(in: 1...255, using: &random))
            do {
                _ = try PNGDecoder.decode(damaged)
                guessed.append("case \(index), byte \(position) of \(png.count)")
            } catch {
            }
        }
        #expect(guessed.isEmpty, "\(guessed.prefix(3))")
    }

    @Test func `E-GOLD-8 every byte of a small file changed in every way is refused`() throws {
        // Two encodings swept whole: every position against every one of the 255 ways a byte can differ.
        let images = [try PixelImage(width: 1, height: 1, bytes: [10, 20, 30, 40]), try GoldenTests.noise(2, 2, seed: 77)]
        for image in images {
            let png = PNGEncoder.encode(image)
            // Signature, IHDR, IDAT (zlib header, one block header, the rows, Adler-32) and IEND, twelve bytes a chunk.
            #expect(png.count == 8 + 25 + (12 + 2 + 5 + image.height * (image.width * 4 + 1) + 4) + 12)
            var guessed = [String]()
            var refused = 0
            for position in 0..<png.count {
                for mask in UInt8(1)...UInt8(255) {
                    let damaged = Self.changed(png, at: position, by: mask)
                    do {
                        _ = try PNGDecoder.decode(damaged)
                        guessed.append("byte \(position) ^ \(mask)")
                    } catch {
                        refused += 1
                    }
                }
            }
            #expect(guessed.isEmpty, "\(image.width)x\(image.height): \(guessed.prefix(3))")
            #expect(refused == png.count * 255, "\(image.width)x\(image.height)")
            #expect(try PNGDecoder.decode(png) == image)
        }
    }

    @Test func `E-GOLD-8 no name a comparison or a view writes is a reference name`() {
        var random = SplitMix64(seed: 76)
        let letters = Array("abcXYZ019-_.")
        let hex = Array("0123456789abcdefABCDEF")
        for _ in 0..<1000 {
            let name = String((0..<Int.random(in: 1...12, using: &random)).map { _ in letters[Int.random(in: 0..<letters.count, using: &random)] })
            let stem = GoldenCheck.fileStem(name)
            let colour = String((0..<6).map { _ in hex[Int.random(in: 0..<hex.count, using: &random)] })
            // The files `GoldenCheck` and `ReferenceView.write` leave for this name, with and without `.png`.
            // And the stem `writeBaseView` gives the view of the image at the base, with that view's composites.
            // And the difference maps: `GoldenCheck`'s on either tier and the one `writeBaseDiff` writes.
            let maps = ["\(stem).diff", "\(stem).flip", "\(stem).at-base.diff"]
            for evidence in ["\(stem).actual", "\(stem).expected", "\(stem).over-\(colour)", "\(stem).at-base", "\(stem).at-base.over-\(colour)"] + maps {
                #expect(ReferenceStore.isEvidenceName(evidence), "\(evidence)")
                #expect(ReferenceStore.isEvidenceName(evidence + ".png"), "\(evidence).png")
                // One more letter and it is a name like any other.
                #expect(!ReferenceStore.isEvidenceName(evidence + "x"), "\(evidence)x")
            }
            // What follows the last dot decides, and nothing before it.
            #expect(!ReferenceStore.isEvidenceName("\(stem).reference"), "\(stem)")
            #expect(!ReferenceStore.isEvidenceName("actual.\(stem).reference"), "\(stem)")
            #expect(ReferenceStore.isEvidenceName(stem) == ReferenceStore.isEvidenceName("prefix.\(stem)"), "\(stem)")
        }
    }
}

#if os(macOS)
/// E-GOLD-8 across the seam: a reference that changed is recorded through the store, the view of the image at
/// the base is written from the old file's bytes, and `scripts/references.py stage` takes it as `old_view`.
@Suite struct ReferenceStoreStagingTests {
    @Test func `E-GOLD-8 a changed reference recorded through the store stages with its old view`() throws {
        let checkout = try ScratchCheckout("store-changed")
        defer { checkout.remove() }
        let store = ReferenceStore(repository: checkout.root, folder: ReferenceStagingTests.references)
        let old = try ReferenceStagingTests.edge()
        var new = old
        new.set(x: 1, y: 0, to: RGBA8(188, 0, 0, 128))

        let first = try store.record(old, name: "E-ALPHA-1-edge")
        try checkout.commit("the reference at the base")
        // The file as it lies at the base, before the new image replaces it.
        let atBase = try Data(contentsOf: first.file)
        let second = try store.record(new, name: "E-ALPHA-1-edge")
        let base = try store.writeBaseView(of: atBase, name: "E-ALPHA-1-edge")

        var entry = [
            "path": "\(ReferenceStagingTests.references)/E-ALPHA-1-edge.png", "catalogue_id": "E-ALPHA-1", "variant": "edge",
            "gpu_family": "apple-m", "intent": "A soft edge without a halo.",
            "view": "\(ReferenceStore.viewFolder)/\(second.view.view.lastPathComponent)",
        ]
        let staged = checkout.root.appendingPathComponent(".build/staged")
        func stage() throws -> (code: Int32, output: String) {
            let manifest = try checkout.writeJSON(".build/manifest.json", [entry])
            return try checkout.references(["stage", "--ticket", "7", "--base", "main", "--manifest", manifest.path, "--out", staged.path])
        }

        // The control: the reference changed since the base, and without the old view nothing is staged.
        let refused = try stage()
        #expect(refused.code == 2)
        #expect(refused.output == "references: manifest entry 0: old_view: no view file named (ReferenceStore in the harness writes one)\n")
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        // The candidate's own view is not the old one: it names the new bytes.
        entry["old_view"] = entry["view"]
        #expect(try stage().output == "references: manifest entry 0: old_view: made for another image (reference_sha256)\n")

        entry["old_view"] = "\(ReferenceStore.viewFolder)/\(base.view.lastPathComponent)"
        // A changed reference goes to the owner with its diff (D22 rule 1, HE-81): without one nothing is staged.
        let undiffed = try stage()
        #expect(undiffed.code == 2)
        #expect(undiffed.output == "references: manifest entry 0: diff: a changed reference names no diff (D22 rule 1)\n")
        #expect(!FileManager.default.fileExists(atPath: staged.path))

        // The diff is the store's too (HE-86): the base view written with the difference of the two images. This
        // pair is over the catalogue's tier, and the map is written and staged all the same.
        let difference = try store.writeBaseDiff(of: atBase, against: new, tier: .nearExact(.catalogue), name: "E-ALPHA-1-edge")
        #expect(difference.view == base && !difference.passed)
        entry["diff"] = "\(ReferenceStore.viewFolder)/\(difference.diff.lastPathComponent)"
        let result = try stage()
        #expect(result.code == 0, "\(result.output)")
        let plan = try #require(try JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [[String: Any]])
        try #require(plan.count == 1)
        #expect(plan[0]["changed"] as? Bool == true)
        #expect(plan[0]["sha256"] as? String == second.sha256 && second.sha256 != first.sha256)
        let uploads = try #require(plan[0]["uploads"] as? [String: String])
        #expect(uploads.keys.sorted() == ["diff_url", "old_reference_light_url", "old_reference_url", "reference_light_url", "reference_url"])
        func picture(_ field: String) throws -> PixelImage {
            try PNGDecoder.decode([UInt8](try Data(contentsOf: URL(fileURLWithPath: try #require(uploads[field])))))
        }
        #expect(try picture("old_reference_url") == old.composited(over: ReviewBackground.dark.color))
        #expect(try picture("old_reference_light_url") == old.composited(over: ReviewBackground.light.color))
        #expect(try picture("reference_url") == new.composited(over: ReviewBackground.dark.color))
        #expect(try picture("reference_light_url") == new.composited(over: ReviewBackground.light.color))
        #expect(try picture("old_reference_url") != picture("reference_url"))
        #expect(try picture("diff_url") == NearExact.differenceMap(new, old))
        #expect(plan[0]["labels"] as? [String: String] == [
            "reference_label": "over #1E232B", "reference_light_label": "over #F3F2EE",
            "old_reference_label": "over #1E232B", "old_reference_light_label": "over #F3F2EE",
        ])
    }

    /// A reference recorded and committed, then recorded again within the catalogue's tier of itself: one channel
    /// of one pixel moved by 2/255. The base view is written with its difference, and the entry names both.
    struct Changed {
        let checkout: ScratchCheckout
        let store: ReferenceStore
        let old: PixelImage
        let new: PixelImage
        /// The stored file as it lies at the base.
        let atBase: Data
        let candidate: StoredReference
        let difference: BaseDifference
        var entry: [String: String]
        var staged: URL { checkout.root.appendingPathComponent(".build/staged") }

        static let name = "E-ALPHA-1-edge"
        static let tier = GoldenTier.nearExact(.catalogue)

        init(_ scratch: String) throws {
            checkout = try ScratchCheckout(scratch)
            store = ReferenceStore(repository: checkout.root, folder: ReferenceStagingTests.references)
            old = try ReferenceStagingTests.edge()
            var moved = old
            moved.set(x: 0, y: 0, to: RGBA8(190, 188, 188, 128))
            new = moved
            let first = try store.record(old, name: Self.name)
            // A second reference that stays as it is.
            _ = try store.record(try PixelImage(width: 2, height: 2, filledWith: RGBA8(10, 200, 30)), name: "E-ALPHA-1-solid")
            try checkout.commit("the references at the base")
            atBase = try Data(contentsOf: first.file)
            candidate = try store.record(new, name: Self.name)
            difference = try store.writeBaseDiff(of: atBase, against: new, tier: Self.tier, name: Self.name)
            entry = [
                "path": "\(ReferenceStagingTests.references)/\(Self.name).png", "catalogue_id": "E-ALPHA-1", "variant": "edge",
                "gpu_family": "apple-m", "intent": "A soft edge without a halo.",
                "view": "\(ReferenceStore.viewFolder)/\(candidate.view.view.lastPathComponent)",
                "old_view": "\(ReferenceStore.viewFolder)/\(difference.view.view.lastPathComponent)",
                "diff": "\(ReferenceStore.viewFolder)/\(difference.diff.lastPathComponent)",
            ]
        }

        func stage(_ entry: [String: String]) throws -> (code: Int32, output: String) {
            let manifest = try checkout.writeJSON(".build/manifest.json", [entry])
            return try checkout.references(["stage", "--ticket", "7", "--base", "main", "--manifest", manifest.path, "--out", staged.path])
        }

        /// Why `stage` refuses `entry`, having staged nothing.
        func refusal(_ entry: [String: String]) throws -> String {
            let result = try stage(entry)
            #expect(result.code == 2, "\(result.output)")
            #expect(!FileManager.default.fileExists(atPath: staged.path))
            return result.output
        }
    }

    @Test func `E-GOLD-8 a changed reference that still passes its tier is staged with the difference of the image at the base`() throws {
        let changed = try Changed("store-diff")
        defer { changed.checkout.remove() }
        let (old, new) = (changed.old, changed.new)

        // The reference changed in bytes and its comparison passes: no failed comparison left a map of it.
        #expect(changed.candidate.sha256 != ReferenceView.sha256(changed.atBase))
        let comparison = try GoldenCheck.check(new, against: old, tier: Changed.tier, name: Changed.name, artifactDirectory: changed.staged)
        #expect(comparison.passed && comparison.artifacts.isEmpty && changed.difference.passed)

        let result = try changed.stage(changed.entry)
        #expect(result.code == 0, "\(result.output)")
        let plan = try #require(try JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [[String: Any]])
        try #require(plan.count == 1)
        #expect(plan[0]["changed"] as? Bool == true)
        #expect(plan[0]["sha256"] as? String == changed.candidate.sha256)
        let uploads = try #require(plan[0]["uploads"] as? [String: String])
        #expect(uploads.keys.sorted() == ["diff_url", "old_reference_light_url", "old_reference_url", "reference_light_url", "reference_url"])
        #expect(uploads["diff_url"] == changed.staged.appendingPathComponent("HE-7-E-ALPHA-1-edge.diff.png").path)

        // What is uploaded as the diff decodes to the difference map of the two images: 2/255 shown as 32 where
        // the pixel moved, black everywhere else, opaque.
        let staged = try Data(contentsOf: URL(fileURLWithPath: try #require(uploads["diff_url"])))
        let map = try PNGDecoder.decode([UInt8](staged))
        #expect(try map == NearExact.differenceMap(new, old))
        var expected = try PixelImage(width: 2, height: 2, filledWith: RGBA8(0, 0, 0))
        expected.set(x: 0, y: 0, to: RGBA8(32, 32, 32))
        #expect(map == expected && map.isOpaque)
        #expect(try staged == Data(contentsOf: changed.difference.diff))
        // And the two images it is the difference of are the ones beside it.
        func picture(_ field: String) throws -> PixelImage {
            try PNGDecoder.decode([UInt8](try Data(contentsOf: URL(fileURLWithPath: try #require(uploads[field])))))
        }
        #expect(try picture("old_reference_url") == old.composited(over: ReviewBackground.dark.color))
        #expect(try picture("reference_url") == new.composited(over: ReviewBackground.dark.color))

        // A copy of the map elsewhere in the checkout is the same difference: the bytes are held, not the name.
        try changed.checkout.write(".build/copy.png", staged)
        var copied = changed.entry
        copied["diff"] = ".build/copy.png"
        #expect(try changed.stage(copied).code == 0)
    }

    @Test func `E-GOLD-8 control the new image's composite named as the diff is refused`() throws {
        var changed = try Changed("store-diff-control")
        defer { changed.checkout.remove() }
        let checkout = changed.checkout
        let map = "E-ALPHA-1-edge.at-base.diff.png"

        // Any picture stood in for the diff before HE-86, and this manifest was staged: the new image, composited.
        try checkout.write(".build/diff.png", Data(PNGEncoder.encode(changed.new.composited(over: ReviewBackground.dark.color))))
        var composite = changed.entry
        composite["diff"] = ".build/diff.png"
        #expect(try changed.refusal(composite) == "references: manifest entry 0: diff: not the difference the old view records (\(map))\n")
        // So is the map of another pair, and no diff at all.
        try checkout.write(".build/other.png", Data(PNGEncoder.encode(try NearExact.differenceMap(changed.old, changed.old))))
        composite["diff"] = ".build/other.png"
        #expect(try changed.refusal(composite) == "references: manifest entry 0: diff: not the difference the old view records (\(map))\n")
        composite["diff"] = nil
        #expect(try changed.refusal(composite) == "references: manifest entry 0: diff: a changed reference names no diff (D22 rule 1)\n")

        // A diff named for a reference that did not change: there is no old image it could be the difference from.
        let solid = try changed.store.record(try PixelImage(width: 2, height: 2, filledWith: RGBA8(10, 200, 30)), name: "E-ALPHA-1-solid")
        var unchanged = changed.entry
        unchanged["path"] = "\(ReferenceStagingTests.references)/E-ALPHA-1-solid.png"
        unchanged["variant"] = "solid"
        unchanged["view"] = "\(ReferenceStore.viewFolder)/\(solid.view.view.lastPathComponent)"
        #expect(try changed.refusal(unchanged) == "references: manifest entry 0: diff: named for a reference with no other image at the base\n")
        unchanged["diff"] = nil
        #expect(try changed.stage(unchanged).code == 0)
        try FileManager.default.removeItem(at: changed.staged)

        // The candidate recorded again after its difference was written: the map is of another image.
        var again = changed.new
        again.set(x: 1, y: 1, to: RGBA8(255, 255, 254))
        _ = try changed.store.record(again, name: Changed.name)
        #expect(try changed.refusal(changed.entry) == "references: manifest entry 0: diff: made against another image (candidate_sha256)\n")
        // Written again for that candidate, it is staged.
        _ = try changed.store.writeBaseDiff(of: changed.atBase, against: again, tier: Changed.tier, name: Changed.name)
        #expect(try changed.stage(changed.entry).code == 0)
        try FileManager.default.removeItem(at: changed.staged)

        // The map replaced after the view was written: not the file the view names.
        let honest = try Data(contentsOf: changed.difference.diff)
        try Data(PNGEncoder.encode(again.composited(over: ReviewBackground.dark.color))).write(to: changed.difference.diff)
        #expect(try changed.refusal(changed.entry)
            == "references: manifest entry 0: old_view: diff \(map): not the file the view was written with (sha256)\n")
        try honest.write(to: changed.difference.diff)
        #expect(try changed.stage(changed.entry).code == 0)
        try FileManager.default.removeItem(at: changed.staged)

        // The base view alone, as `writeBaseView` leaves it, records no difference: the map beside it is unbound.
        _ = try changed.store.writeBaseView(of: changed.atBase, name: Changed.name)
        #expect(try changed.refusal(changed.entry)
            == "references: manifest entry 0: diff: the old view records no difference (ReferenceStore.writeBaseDiff in the harness writes one)\n")
        changed.entry["diff"] = nil
        #expect(try changed.refusal(changed.entry) == "references: manifest entry 0: diff: a changed reference names no diff (D22 rule 1)\n")
    }
}
#endif
