import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// The conversion of E-CORPUS-3 against an export made in the test: `OracleSources`, `OracleTier.reference`,
/// `OracleTier.vendor` and the tool's `vendor` command. The vendored tier itself is `OracleCorpusTests`.
@Suite struct OracleTierTests {
    static let stamp = "9.9.9 0123456789abcdef0123456789abcdef01234567"
    static let sources = ["art/one/left.png", "art/two/right.png"]

    /// Two pages of 4x2, straight alpha. `left` covers its two left columns and `right` its two right ones, so
    /// their rectangles can lie on each other while their covered pixels do not. Each holds a clear texel with
    /// colour, and `left` one at alpha 1.
    static func pages() throws -> (left: PixelImage, right: PixelImage) {
        (
            try PixelImage(width: 4, height: 2, bytes: [
                200, 100, 50, 255, 10, 20, 30, 128, 9, 9, 9, 0, 0, 0, 0, 0,
                255, 255, 255, 1, 0, 0, 0, 255, 0, 0, 0, 0, 77, 0, 0, 0,
            ]),
            try PixelImage(width: 4, height: 2, bytes: [
                0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 3, 255, 250, 240, 230, 64,
                5, 5, 5, 0, 0, 0, 0, 0, 90, 90, 90, 200, 255, 0, 0, 255,
            ])
        )
    }

    /// An export, a tier with its pin and listing, and a folder for views, in a fresh directory.
    struct Fixture {
        let root: URL
        let hashes: [String]

        var export: URL { root.appendingPathComponent("export") }
        var tier: URL { root.appendingPathComponent("tier") }
        var views: URL { root.appendingPathComponent("views") }

        func vendor() throws(HarnessError) -> OracleTier.Vendored {
            try OracleTier.vendor(export: export, tier: tier, views: views)
        }

        func tierFiles() throws -> [String] {
            try ReportToolTests.files(in: tier)
        }

        func write(listing: SceneJSON) throws {
            try Data(listing.written()).write(to: tier.appendingPathComponent(OracleTier.listingFile))
        }

        /// The listing's bytes as they lie in the tier.
        func listed() throws -> Data {
            try Data(contentsOf: tier.appendingPathComponent(OracleTier.listingFile))
        }

        func write(index: SceneJSON) throws {
            try Data(index.written()).write(to: export.appendingPathComponent(OracleTier.indexFile))
        }

        /// The listing with the value at `path` changed.
        func edit(_ path: String, _ change: (SceneJSON?) -> SceneJSON?) throws {
            let url = tier.appendingPathComponent(OracleTier.listingFile)
            try ReportFixtures.edited(try Data(contentsOf: url), path, change).write(to: url)
        }
    }

    /// The export's index as its tool writes one: more than the reader takes.
    static func index(_ hashes: [String], stamp: String = stamp, dirty: Bool = false) -> SceneJSON {
        let parts = stamp.split(separator: " ").map(String.init)
        return .object([
            "kit_version": .string(parts[0]), "commit": .string(parts[1]), "dirty": .bool(dirty),
            "entries": .array(zip(sources, hashes).map { source, hash in
                .object([
                    "name": .string("entry"), "variant": .string("default"), "feature": .string("what it exercises"),
                    "files": .array([
                        .object(["path": .string(source), "sha256": .string(hash)]),
                        .object(["path": .string(source + ".txt"), "sha256": .string(String(repeating: "0", count: 64))]),
                    ]),
                ])
            }),
        ])
    }

    static func part(_ container: String, _ x: Int, _ y: Int) -> SceneJSON {
        .object(["container": .string(container), "x": .int(x), "y": .int(y)])
    }

    /// The listing: two containers, `pair` (both pages at the origin) and `wide` (the second page in the last
    /// columns and rows of a 9x3 canvas). `vendored` is the section the conversion writes, as file and hash:
    /// empty in a listing nothing was converted from yet.
    static func listing(_ hashes: [String], vendored: [(String, String)] = []) -> SceneJSON {
        .object([
            "format": .string("hearth.oracle-sources"), "version": .int(2),
            "vendored": .array(vendored.map { .object(["file": .string($0.0), "sha256": .string($0.1)]) }),
            "containers": .array([
                .object(["file": .string("left.ktx2"), "source": .string(sources[0]), "sha256": .string(hashes[0])]),
                .object(["file": .string("right.ktx2"), "source": .string(sources[1]), "sha256": .string(hashes[1])]),
            ]),
            "references": .array([
                .object([
                    "name": .string("pair"), "width": .int(4), "height": .int(2),
                    "parts": .array([part("left.ktx2", 0, 0), part("right.ktx2", 0, 0)]),
                ]),
                .object([
                    "name": .string("wide"), "width": .int(9), "height": .int(3),
                    "parts": .array([part("left.ktx2", 0, 0), part("right.ktx2", 5, 1)]),
                ]),
            ]),
        ])
    }

    static func fixture(_ name: String, pinned: String = stamp + "\n", dirty: Bool = false) throws -> Fixture {
        let root = try ReportFixtures.directory("oracle-\(name)")
        let (left, right) = try pages()
        let files = [try CompressedPNG.encode(left, filters: [4, 1], ancillary: true), try CompressedPNG.encode(right, filters: [3, 2], split: 5)]
        let fixture = Fixture(root: root, hashes: files.map { ReferenceView.sha256($0) })
        for (source, bytes) in zip(sources, files) {
            let url = fixture.export.appendingPathComponent(source)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(bytes).write(to: url)
        }
        try FileManager.default.createDirectory(at: fixture.tier, withIntermediateDirectories: true)
        try fixture.write(index: index(fixture.hashes, dirty: dirty))
        try Data(pinned.utf8).write(to: fixture.tier.appendingPathComponent(OracleTier.stampFile))
        try fixture.write(listing: listing(fixture.hashes))
        return fixture
    }

    /// The two references of the fixture, painted here pixel by pixel.
    static func expected() throws -> (pair: PixelImage, wide: PixelImage) {
        let (left, right) = try pages()
        let pair = try expectedImage(width: 4, height: 2) { x, y in (x < 2 ? left[x, y] : right[x, y])?.premultiplied() }
        let wide = try expectedImage(width: 9, height: 3) { x, y in
            if x < 2, y < 2 { return left[x, y]?.premultiplied() }
            return x >= 7 && y >= 1 ? right[x - 5, y - 1]?.premultiplied() : nil
        }
        return (pair, wide)
    }

    static let untouched = [OracleTier.stampFile, OracleTier.listingFile]

    // MARK: happy

    @Test func `E-CORPUS-3 vendor converts a pinned export into containers and references`() throws {
        let fixture = try Self.fixture("happy")
        let (left, right) = try Self.pages()
        let done = try fixture.vendor()
        #expect(done.stamp == Self.stamp)
        #expect(try fixture.tierFiles() == ["KIT_VERSION", "left.ktx2", "pair.png", "right.ktx2", "sources.json", "wide.png"])

        // A container is the harness's writer over the PNG's pixels, as they are: straight alpha, sRGB, one level.
        #expect(done.containers.map(\.file) == ["left.ktx2", "right.ktx2"])
        for (file, image) in zip(done.containers, [left, right]) {
            let bytes = try Data(contentsOf: fixture.tier.appendingPathComponent(file.file))
            #expect(bytes == KTX2File(colorSpace: .sRGB, alpha: .straight, levels: [image]).encode() && bytes == OracleTier.container(image))
            #expect(file.sha256 == ReferenceView.sha256(bytes))
            let container = try TextureContainer(data: bytes)
            #expect(container.width == 4 && container.height == 2 && container.encoding == .rgba8 && container.colorSpace == .sRGB)
            #expect(container.alpha == .straight && container.levelCount == 1 && container.regions.isEmpty)
            #expect([UInt8](container.data[container.levels[0]]) == image.bytes)
        }
        // A premultiplied container would hold other bytes: the form is part of what is vendored.
        #expect(OracleTier.container(left) != KTX2File(colorSpace: .sRGB, alpha: .premultiplied, levels: [left]).encode())
        #expect(OracleTier.container(left) != KTX2File(colorSpace: .linear, alpha: .straight, levels: [left]).encode())

        // A reference is the layout, premultiplied as the engine holds a colour, stored by the reference store.
        let store = ReferenceStore(references: fixture.tier, views: fixture.views)
        let expected = try Self.expected()
        #expect(try store.read(name: "pair") == expected.pair)
        #expect(try store.read(name: "wide") == expected.wide)
        #expect(expected.pair[1, 0] == RGBA8(10, 20, 30, 128).premultiplied() && expected.pair[1, 0] != RGBA8(10, 20, 30, 128))
        #expect(done.references.map(\.file.lastPathComponent) == ["pair.png", "wide.png"])
        for reference in done.references {
            #expect(reference.sha256 == ReferenceView.sha256(try Data(contentsOf: reference.file)))
            #expect(FileManager.default.fileExists(atPath: reference.view.view.path) && reference.view.composites.count == 2)
            #expect(reference.view.view.deletingLastPathComponent().path == fixture.views.path)
        }

        // The same export and listing give the same bytes.
        let names = try fixture.tierFiles()
        let first = try names.map { try Data(contentsOf: fixture.tier.appendingPathComponent($0)) }
        #expect(try fixture.vendor() == done)
        #expect(try names.map { try Data(contentsOf: fixture.tier.appendingPathComponent($0)) } == first)
        #expect(try fixture.tierFiles() == names)
    }

    @Test func `E-CORPUS-3 vendor records the hash of each container it wrote`() throws {
        let fixture = try Self.fixture("recorded")
        let before = try OracleSources(data: try fixture.listed())
        #expect(before.vendored.isEmpty && before.containers.count == 2 && before.references.count == 2)
        let done = try fixture.vendor()

        // The listing names each container with the hash of the file beside it, and holds those bytes.
        let bytes = try fixture.listed()
        let after = try OracleSources(data: bytes)
        #expect(after.vendored == done.containers && after.vendored.map(\.file) == ["left.ktx2", "right.ktx2"])
        for entry in after.vendored {
            let file = try Data(contentsOf: fixture.tier.appendingPathComponent(entry.file))
            #expect(entry.sha256 == ReferenceView.sha256(file), "\(entry.file)")
            #expect(after.holds(file, as: entry.file), "\(entry.file)")
        }
        #expect(!after.holds(try Data(contentsOf: fixture.tier.appendingPathComponent("left.ktx2")), as: "right.ktx2"))
        // What was written by hand is as it was, and the file is in the listing's one spelling.
        #expect(after.containers == before.containers && after.references == before.references)
        #expect(bytes == after.encoded() && bytes != Data(Self.listing(fixture.hashes).written()))
        #expect(bytes == Data(Self.listing(fixture.hashes, vendored: done.containers.map { ($0.file, $0.sha256) }).written()))
        #expect(done.listing == ObservedReport.File(file: "sources.json", sha256: ReferenceView.sha256(bytes)))

        // A section an earlier conversion left is replaced whole: a hash of other bytes, a file no longer listed.
        let other = String(repeating: "ab", count: 32)
        let stale = try Self.fixture("stale")
        try stale.write(listing: Self.listing(stale.hashes, vendored: [("right.ktx2", other), ("gone.ktx2", other), ("left.ktx2", other)]))
        #expect(try stale.vendor().containers == done.containers)
        #expect(try stale.listed() == bytes)
        // And written again it is the same file.
        #expect(try stale.vendor().listing == done.listing)
        #expect(try stale.listed() == bytes)
    }

    @Test func `E-CORPUS-3 the vendor command prints what it wrote`() async throws {
        let fixture = try Self.fixture("command")
        let ran = try await ReportToolTests.run(["vendor", "--export", fixture.export.path, "--tier", fixture.tier.path, "--views", fixture.views.path])
        #expect(ran.code == 0 && ran.ok && ran.command == "vendor")
        #expect(ran.outputs.map(\.file) == ["left.ktx2", "right.ktx2", "sources.json", "pair.png", "wide.png"])
        for output in ran.outputs {
            #expect(output.sha256 == ReferenceView.sha256(try Data(contentsOf: fixture.tier.appendingPathComponent(output.file))), "\(output.file)")
        }
        #expect(ran.result["kit"] == .string(Self.stamp) && ran.result["containers"] == .int(2))
        #expect(ran.result["views"] == .array([.string("pair.view.json"), .string("wide.view.json")]))
        #expect(Set(ran.result.keys) == ["kit", "containers", "views"])
        #expect(try ReportToolTests.files(in: fixture.views).filter { $0.hasSuffix(".view.json") } == ["pair.view.json", "wide.view.json"])
    }

    // MARK: unhappy

    @Test func `E-CORPUS-3 the vendor command refuses its usage errors`() async throws {
        let fixture = try Self.fixture("usage", dirty: true)
        let (export, tier, views) = (fixture.export.path, fixture.tier.path, fixture.views.path)
        let refusals: [([String], String)] = [
            (["vendor"], "usage: vendor needs --export"),
            (["vendor", "--tier", tier, "--views", views], "usage: vendor needs --export"),
            (["vendor", "--export", export, "--views", views], "usage: vendor needs --tier"),
            (["vendor", "--export", export, "--tier", tier], "usage: vendor needs --views"),
            (["vendor", "--export", export, "--tier", tier, "--views", views, "--scene", "s.json"], "usage: vendor takes no --scene"),
            (["vendor", "--export", export, "--tier", tier, "--views"], "usage: --views needs a value"),
            (["render", "--export", export], "usage: render takes no --export"),
        ]
        for (arguments, message) in refusals {
            let ran = try await ReportToolTests.run(arguments)
            #expect(ran.code == 2 && ran.errorCode == "usage" && ran.message == message, "\(arguments)")
        }
        // What the conversion refuses is input that cannot be used: exit 2, its own code, and the reason.
        let ran = try await ReportToolTests.run(["vendor", "--export", export, "--tier", tier, "--views", views])
        #expect(ran.code == 2 && ran.errorCode == "oracle" && ran.outputs.isEmpty && ran.json["result"] == .null)
        #expect(ran.message == "the oracle tier is not vendored: the export was built from a tree with uncommitted changes")
        #expect(try fixture.tierFiles() == Self.untouched)
    }

    @Test func `E-CORPUS-3 vendor refuses an export that is not the pin`() throws {
        let commit = "0123456789abcdef0123456789abcdef01234567"
        for pinned in ["9.9.8 \(commit)\n", "9.9.9 1123456789abcdef0123456789abcdef01234567\n", Self.stamp, Self.stamp + "\n\n", " " + Self.stamp + "\n", ""] {
            let fixture = try Self.fixture("pin")
            try Data(pinned.utf8).write(to: fixture.tier.appendingPathComponent(OracleTier.stampFile))
            #expect(throws: HarnessError.oracle(.stamp(tier: pinned, export: Self.stamp)), "\(pinned)") { try fixture.vendor() }
            #expect(try fixture.tierFiles() == Self.untouched)
        }
        // The export's stamp is its version and its commit: an export of another commit is another export.
        let moved = try Self.fixture("pin-export")
        try moved.write(index: Self.index(moved.hashes, stamp: "9.9.9 ffffffffffffffffffffffffffffffffffffffff"))
        #expect(throws: HarnessError.oracle(.stamp(tier: Self.stamp + "\n", export: "9.9.9 ffffffffffffffffffffffffffffffffffffffff"))) {
            try moved.vendor()
        }

        let dirty = try Self.fixture("dirty", dirty: true)
        #expect(throws: HarnessError.oracle(.dirtyExport)) { try dirty.vendor() }
        #expect(try dirty.tierFiles() == Self.untouched)
        // A dirty export of another stamp is refused for its stamp: the pin is read first.
        let both = try Self.fixture("dirty-pin", pinned: "1.0.0 \(commit)\n", dirty: true)
        #expect(throws: HarnessError.oracle(.stamp(tier: "1.0.0 \(commit)\n", export: Self.stamp))) { try both.vendor() }
    }

    @Test func `E-CORPUS-3 vendor refuses a source the export does not vouch for`() throws {
        let other = String(repeating: "ab", count: 32)

        // A source the export's index does not list.
        var fixture = try Self.fixture("unlisted")
        try fixture.edit("containers/1/source") { _ in .string("art/two/other.png") }
        #expect(throws: HarnessError.oracle(.notInExport("art/two/other.png"))) { try fixture.vendor() }
        #expect(try fixture.tierFiles() == Self.untouched)
        #expect(try OracleSources(data: try fixture.listed()).vendored.isEmpty)

        // A hash in the listing that is not the index's.
        fixture = try Self.fixture("listed-hash")
        try fixture.edit("containers/1/sha256") { _ in .string(other) }
        #expect(throws: HarnessError.oracle(.hash(source: Self.sources[1], expected: fixture.hashes[1], found: other))) { try fixture.vendor() }
        #expect(try fixture.tierFiles() == Self.untouched)

        // A file whose bytes are not the hash both give it.
        fixture = try Self.fixture("file-hash")
        let changed = try CompressedPNG.encode(try Self.pages().left, filters: [0])
        try Data(changed).write(to: fixture.export.appendingPathComponent(Self.sources[1]))
        #expect(throws: HarnessError.oracle(.hash(source: Self.sources[1], expected: fixture.hashes[1], found: ReferenceView.sha256(changed)))) {
            try fixture.vendor()
        }
        #expect(try fixture.tierFiles() == Self.untouched)

        // A file with the right hash that is not a PNG, and one of a kind the reader does not take.
        let rgb = CompressedPNG.file([("IHDR", CompressedPNG.header(width: 1, height: 1, format: [8, 2, 0, 0, 0])), ("IDAT", [0x78, 0x9C, 0, 0, 0, 1]), ("IEND", [])])
        for (bytes, fault) in [(Array("not a picture".utf8), PNGFault.signature), (rgb, PNGFault.format([8, 2, 0, 0, 0]))] {
            fixture = try Self.fixture("not-png")
            try Data(bytes).write(to: fixture.export.appendingPathComponent(Self.sources[1]))
            let hashes = [fixture.hashes[0], ReferenceView.sha256(bytes)]
            try fixture.write(index: Self.index(hashes))
            try fixture.write(listing: Self.listing(hashes))
            #expect(throws: HarnessError.oracle(.png(source: Self.sources[1], fault))) { try fixture.vendor() }
            // The first source was converted by then, and nothing of it is left.
            #expect(try fixture.tierFiles() == Self.untouched)
        }

        // Files that are not there.
        for missing in ["export/art/one/left.png", "export/corpus.json", "tier/KIT_VERSION", "tier/sources.json"] {
            fixture = try Self.fixture("missing")
            try FileManager.default.removeItem(at: fixture.root.appendingPathComponent(missing))
            let name = URL(fileURLWithPath: missing).lastPathComponent
            do throws(HarnessError) {
                _ = try fixture.vendor()
                Issue.record("\(missing) is missing and the conversion ran")
            } catch {
                guard case .readFailed(let what) = error else {
                    Issue.record("\(missing): \(error)")
                    continue
                }
                #expect(what.hasPrefix("\(name): "), "\(what)")
            }
            #expect(try fixture.tierFiles().filter { $0.hasSuffix(".ktx2") || $0.hasSuffix(".png") } == [])
        }

        // An index that is not one.
        fixture = try Self.fixture("index")
        let index = Self.index(fixture.hashes)
        for (path, reason) in [("dirty", "missing"), ("kit_version", "missing"), ("commit", "missing"), ("entries", "missing"), ("entries/0/files", "missing"), ("entries/1/files/0/path", "missing"), ("entries/1/files/0/sha256", "missing")] {
            let keys = path.split(separator: "/").map(String.init)
            try fixture.write(index: ReportFixtures.edit(index, ArraySlice(keys)) { _ in nil })
            let named = keys.reduce("") { Int($1) == nil ? ($0.isEmpty ? $1 : "\($0).\($1)") : "\($0)[\($1)]" }
            #expect(throws: HarnessError.oracle(.listing(file: "corpus.json", path: named, reason: reason)), "\(path)") { try fixture.vendor() }
        }
        try fixture.write(index: ReportFixtures.edit(index, ["dirty"]) { _ in .string("no") })
        #expect(throws: HarnessError.oracle(.listing(file: "corpus.json", path: "dirty", reason: "expected true or false"))) { try fixture.vendor() }
        try fixture.write(index: .array([]))
        #expect(throws: HarnessError.oracle(.listing(file: "corpus.json", path: "file", reason: "expected an object"))) { try fixture.vendor() }
        #expect(try fixture.tierFiles() == Self.untouched)
        // The index itself, as its tool writes it, is read: the keys the reader does not take are not refused.
        try fixture.write(index: index)
        #expect(try OracleTier.index(Data(index.written())) == OracleTier.Index(stamp: Self.stamp, dirty: false, hashes: [
            Self.sources[0]: fixture.hashes[0], Self.sources[0] + ".txt": String(repeating: "0", count: 64),
            Self.sources[1]: fixture.hashes[1], Self.sources[1] + ".txt": String(repeating: "0", count: 64),
        ]))
        #expect(try fixture.vendor().containers.count == 2)
    }

    @Test func `E-CORPUS-3 the listing is refused with its path`() throws {
        let hashes = [String(repeating: "1", count: 64), String(repeating: "f", count: 64)]
        let listing = Data(Self.listing(hashes, vendored: [("left.ktx2", hashes[1]), ("right.ktx2", hashes[0])]).written())
        let read = try OracleSources(data: listing)
        #expect(read.vendored == [
            ObservedReport.File(file: "left.ktx2", sha256: hashes[1]), ObservedReport.File(file: "right.ktx2", sha256: hashes[0]),
        ])
        #expect(read.containers == [
            OracleSources.Container(file: "left.ktx2", source: Self.sources[0], sha256: hashes[0]),
            OracleSources.Container(file: "right.ktx2", source: Self.sources[1], sha256: hashes[1]),
        ])
        #expect(read.references == [
            OracleSources.Reference(name: "pair", width: 4, height: 2, parts: [
                OracleSources.Part(container: "left.ktx2", x: 0, y: 0), OracleSources.Part(container: "right.ktx2", x: 0, y: 0),
            ]),
            OracleSources.Reference(name: "wide", width: 9, height: 3, parts: [
                OracleSources.Part(container: "left.ktx2", x: 0, y: 0), OracleSources.Part(container: "right.ktx2", x: 5, y: 1),
            ]),
        ])
        #expect(read == OracleSources(containers: read.containers, references: read.references, vendored: read.vendored))
        // A listing nothing was converted from yet has the section, empty; without an argument that is the value.
        let unconverted = try OracleSources(data: Data(Self.listing(hashes).written()))
        #expect(unconverted == OracleSources(containers: read.containers, references: read.references) && unconverted.vendored.isEmpty)
        #expect(OracleSources.format == "hearth.oracle-sources" && OracleSources.version == 2)

        let container = "a container is <name>.ktx2, its name of letters, digits, '-', '_' and '.'"
        let source = "a source is a relative path to a .png inside the export"
        let digits = "expected 64 lowercase hex digits"
        let name = "a reference's name is a file stem that does not end like evidence"
        let refusals: [(String, SceneJSON?, String, String)] = [
            ("format", .string("hearth.oracle"), "format", "expected \"hearth.oracle-sources\""),
            ("format", .int(1), "format", "expected a string"),
            // Version 1 had no `vendored` section and is not read: the one listing there is was rewritten (HE-113).
            ("version", .int(1), "version", "expected 2"),
            ("version", .int(3), "version", "expected 2"),
            ("version", .int(0), "version", "expected 2"),
            ("vendored", nil, "vendored", "missing"),
            ("vendored", .object([:]), "vendored", "expected an array"),
            ("vendored/0", .string("left.ktx2"), "vendored[0]", "expected an object"),
            ("vendored/0/extra", .null, "vendored[0].extra", "unknown key"),
            ("vendored/0/source", .string("art/one/left.png"), "vendored[0].source", "unknown key"),
            ("vendored/0/file", nil, "vendored[0].file", "missing"),
            ("vendored/0/file", .int(1), "vendored[0].file", "expected a string"),
            ("vendored/0/file", .string("left.png"), "vendored[0].file", container),
            ("vendored/0/file", .string("a/left.ktx2"), "vendored[0].file", container),
            ("vendored/0/file", .string(".ktx2"), "vendored[0].file", container),
            ("vendored/0/file", .string("left.KTX2"), "vendored[0].file", container),
            ("vendored/1/file", .string("left.ktx2"), "vendored[1].file", "left.ktx2 is listed twice"),
            ("vendored/1/sha256", nil, "vendored[1].sha256", "missing"),
            ("vendored/1/sha256", .string(String(repeating: "1", count: 63)), "vendored[1].sha256", digits),
            ("vendored/1/sha256", .string(String(repeating: "1", count: 65)), "vendored[1].sha256", digits),
            ("vendored/1/sha256", .string(String(repeating: "1", count: 63) + "A"), "vendored[1].sha256", digits),
            ("vendored/1/sha256", .string(String(repeating: "1", count: 63) + "g"), "vendored[1].sha256", digits),
            ("vendored/1/sha256", .string(""), "vendored[1].sha256", digits),
            ("extra", .null, "extra", "unknown key"),
            ("format", nil, "format", "missing"),
            ("version", nil, "version", "missing"),
            ("containers", nil, "containers", "missing"),
            ("references", nil, "references", "missing"),
            ("containers", .object([:]), "containers", "expected an array"),
            ("containers/0/extra", .null, "containers[0].extra", "unknown key"),
            ("containers/0/file", nil, "containers[0].file", "missing"),
            ("containers/0/file", .string("left.png"), "containers[0].file", container),
            ("containers/0/file", .string("left.KTX2"), "containers[0].file", container),
            ("containers/0/file", .string("left.ktx2.bak"), "containers[0].file", container),
            ("containers/0/file", .string("ktx2"), "containers[0].file", container),
            ("containers/0/file", .string(".ktx2"), "containers[0].file", container),
            ("containers/0/file", .string("a/left.ktx2"), "containers[0].file", container),
            ("containers/0/file", .string("../left.ktx2"), "containers[0].file", container),
            ("containers/0/file", .string("le ft.ktx2"), "containers[0].file", container),
            ("containers/1/file", .string("left.ktx2"), "containers[1].file", "left.ktx2 is listed twice"),
            ("containers/0/source", nil, "containers[0].source", "missing"),
            ("containers/0/source", .string("/art/one/left.png"), "containers[0].source", source),
            ("containers/0/source", .string("art/../left.png"), "containers[0].source", source),
            ("containers/0/source", .string("../left.png"), "containers[0].source", source),
            ("containers/0/source", .string("art/./left.png"), "containers[0].source", source),
            ("containers/0/source", .string("art//left.png"), "containers[0].source", source),
            ("containers/0/source", .string("art/one/left.jpg"), "containers[0].source", source),
            ("containers/0/source", .string("art/one/left.png/"), "containers[0].source", source),
            ("containers/0/source", .string(""), "containers[0].source", source),
            ("containers/0/sha256", nil, "containers[0].sha256", "missing"),
            ("containers/0/sha256", .string(String(repeating: "1", count: 63)), "containers[0].sha256", digits),
            ("containers/0/sha256", .string(String(repeating: "1", count: 65)), "containers[0].sha256", digits),
            ("containers/0/sha256", .string(String(repeating: "1", count: 63) + "A"), "containers[0].sha256", digits),
            ("containers/0/sha256", .string(String(repeating: "1", count: 63) + "g"), "containers[0].sha256", digits),
            ("containers/0/sha256", .string(""), "containers[0].sha256", digits),
            ("references/0/extra", .null, "references[0].extra", "unknown key"),
            ("references/0/name", .string(""), "references[0].name", name),
            ("references/0/name", .string("a/b"), "references[0].name", name),
            ("references/0/name", .string("pair.actual"), "references[0].name", name),
            ("references/0/name", .string("pair.expected.png"), "references[0].name", name),
            ("references/0/name", .string("pair.over-1E232B"), "references[0].name", name),
            ("references/0/name", .string("pair.at-base"), "references[0].name", name),
            ("references/1/name", .string("pair"), "references[1].name", "pair is listed twice"),
            ("references/0/width", .string("4"), "references[0].width", "expected an integer"),
            ("references/0/height", nil, "references[0].height", "missing"),
            ("references/0/parts", nil, "references[0].parts", "missing"),
            ("references/0/parts/0/extra", .null, "references[0].parts[0].extra", "unknown key"),
            ("references/0/parts/0/container", .int(1), "references[0].parts[0].container", "expected a string"),
            ("references/0/parts/1/x", .number("1.5"), "references[0].parts[1].x", "expected an integer, found 1.5"),
            ("references/0/parts/1/y", nil, "references[0].parts[1].y", "missing"),
        ]
        for (path, value, named, reason) in refusals {
            let edited = try ReportFixtures.edited(listing, path) { _ in value }
            #expect(throws: HarnessError.oracle(.listing(file: "sources.json", path: named, reason: reason)), "\(path) = \(String(describing: value))") {
                try OracleSources(data: edited)
            }
        }
        #expect(throws: HarnessError.oracle(.listing(file: "sources.json", path: "file", reason: "expected an object"))) {
            try OracleSources(data: Data("[]".utf8))
        }
        // Names the reader takes: a stem of letters, digits, '-', '_' and '.', and a source at the export's root.
        var fine = try ReportFixtures.edited(listing, "containers/0/file") { _ in .string("A-b_c.1.ktx2") }
        fine = try ReportFixtures.edited(fine, "containers/0/source") { _ in .string("top.png") }
        fine = try ReportFixtures.edited(fine, "references/0/name") { _ in .string("E-COL-5.glow_2") }
        let taken = try OracleSources(data: fine)
        #expect(taken.containers[0].file == "A-b_c.1.ktx2" && taken.containers[0].source == "top.png" && taken.references[0].name == "E-COL-5.glow_2")
        // The section is what the last conversion left, and the next replaces it: an entry for a file that is no
        // longer a listed container reads, and so do two files with one hash.
        var left = try ReportFixtures.edited(listing, "vendored/0/file") { _ in .string("gone-1.ktx2") }
        left = try ReportFixtures.edited(left, "vendored/1/sha256") { _ in .string(hashes[1]) }
        #expect(try OracleSources(data: left).vendored == [
            ObservedReport.File(file: "gone-1.ktx2", sha256: hashes[1]), ObservedReport.File(file: "right.ktx2", sha256: hashes[1]),
        ])
        // A container and a vendored entry of one name are not "listed twice": the two lists are apart.
        #expect(try OracleSources(data: listing).vendored[0].file == read.containers[0].file)
        // No container, no reference and no entry is a listing too.
        var empty = try ReportFixtures.edited(try ReportFixtures.edited(listing, "containers") { _ in .array([]) }, "references") { _ in .array([]) }
        #expect(try OracleSources(data: empty) == OracleSources(containers: [], references: [], vendored: read.vendored))
        empty = try ReportFixtures.edited(empty, "vendored") { _ in .array([]) }
        #expect(try OracleSources(data: empty) == OracleSources(containers: [], references: []))

        // Through the conversion, a listing that is refused leaves the tier as it was.
        let fixture = try Self.fixture("listing")
        try fixture.edit("references/0/name") { _ in .string("pair.actual") }
        #expect(throws: HarnessError.oracle(.listing(file: "sources.json", path: "references[0].name", reason: name))) { try fixture.vendor() }
        #expect(try fixture.tierFiles() == Self.untouched)
    }

    @Test func `E-CORPUS-3 a reference composites nothing`() throws {
        let (left, right) = try Self.pages()
        let pages = ["left": left, "right": right]
        func reference(_ parts: [(String, Int, Int)], width: Int = 6, height: Int = 2) -> OracleSources.Reference {
            OracleSources.Reference(name: "r", width: width, height: height, parts: parts.map { OracleSources.Part(container: $0.0, x: $0.1, y: $0.2) })
        }
        // Two parts that both cover a pixel: the first such pixel of the later part, in rows.
        #expect(throws: HarnessError.oracle(.overlap(reference: "r", x: 0, y: 0))) { try OracleTier.reference(reference([("left", 0, 0), ("left", 0, 0)]), pages: pages) }
        #expect(throws: HarnessError.oracle(.overlap(reference: "r", x: 2, y: 0))) { try OracleTier.reference(reference([("left", 1, 0), ("left", 2, 0)]), pages: pages) }
        // `right` covers (2, 0) and (3, 0) first, which are free, and then (2, 1), which `left` holds.
        #expect(throws: HarnessError.oracle(.overlap(reference: "r", x: 2, y: 1))) {
            try OracleTier.reference(reference([("left", 2, 1), ("right", 0, 0)], height: 3), pages: pages)
        }
        // Alpha 1 covers: `left` has it at (0, 1), and `right` covers (2, 0), put on it here.
        #expect(throws: HarnessError.oracle(.overlap(reference: "r", x: 2, y: 1))) {
            try OracleTier.reference(reference([("left", 2, 0), ("right", 0, 1)], height: 3), pages: pages)
        }

        // A part that leaves the canvas, by one pixel on each side and by any integer.
        for (x, y) in [(-1, 0), (0, -1), (3, 0), (0, 1), (Int.max, 0), (0, Int.max), (Int.min, 0), (0, Int.min)] {
            #expect(throws: HarnessError.oracle(.outside(reference: "r", container: "left")), "(\(x), \(y))") {
                try OracleTier.reference(reference([("left", x, y)]), pages: pages)
            }
        }
        #expect(throws: HarnessError.oracle(.outside(reference: "r", container: "left"))) {
            try OracleTier.reference(reference([("left", 0, 0)], width: 3), pages: pages)
        }
        #expect(throws: HarnessError.oracle(.unknownContainer(reference: "r", container: "left.ktx2"))) {
            try OracleTier.reference(reference([("left", 0, 0), ("left.ktx2", 0, 0)]), pages: pages)
        }

        // A size no image holds.
        let limit = PixelImage.maximumDimension
        for (width, height) in [(0, 2), (2, 0), (-1, 2), (2, -1), (limit + 1, 2), (2, limit + 1)] {
            #expect(throws: HarnessError.oracle(.size(reference: "r", width: width, height: height)), "\(width)x\(height)") {
                try OracleTier.reference(reference([], width: width, height: height), pages: pages)
            }
        }
        #expect(try OracleTier.reference(reference([], width: limit, height: 1), pages: [:]).width == limit)
    }

    // MARK: edge

    @Test func `E-CORPUS-3 parts may overlap where one of them is clear`() throws {
        let (left, right) = try Self.pages()
        let pages = ["left": left, "right": right]
        let expected = try Self.expected()
        func reference(_ parts: [(String, Int, Int)], width: Int, height: Int) -> OracleSources.Reference {
            OracleSources.Reference(name: "r", width: width, height: height, parts: parts.map { OracleSources.Part(container: $0.0, x: $0.1, y: $0.2) })
        }
        // Both rectangles at the origin: each covers what the other leaves clear. The order does not matter.
        #expect(try OracleTier.reference(reference([("left", 0, 0), ("right", 0, 0)], width: 4, height: 2), pages: pages) == expected.pair)
        #expect(try OracleTier.reference(reference([("right", 0, 0), ("left", 0, 0)], width: 4, height: 2), pages: pages) == expected.pair)
        // A part in the last columns and rows fits.
        #expect(try OracleTier.reference(reference([("left", 0, 0), ("right", 5, 1)], width: 9, height: 3), pages: pages) == expected.wide)
        // No part: a clear image. A clear texel's colour is not copied.
        #expect(try OracleTier.reference(reference([], width: 3, height: 2), pages: pages) == PixelImage(width: 3, height: 2, filledWith: .clear))
        let alone = try OracleTier.reference(reference([("left", 0, 0)], width: 4, height: 2), pages: pages)
        #expect(left[2, 0] == RGBA8(9, 9, 9, 0) && alone[2, 0] == .clear && alone[3, 1] == .clear)
        #expect(alone[0, 1] == RGBA8(255, 255, 255, 1).premultiplied() && alone[0, 1]?.a == 1)
        #expect(alone[0, 0] == RGBA8(200, 100, 50, 255))
        // The layout is the same pixels before they are premultiplied: straight, as the pages hold them, and a
        // clear texel's colour is not copied there either.
        let straight = try OracleTier.layout(reference([("left", 0, 0)], width: 4, height: 2), pages: pages)
        #expect(straight[0, 1] == RGBA8(255, 255, 255, 1) && straight[0, 0] == RGBA8(200, 100, 50, 255) && straight[2, 0] == .clear && straight[3, 1] == .clear)
        #expect(straight != alone)
    }

    @Test func `E-CORPUS-3 a reference of seeded parts is the pixels painted one by one`() throws {
        var random = SplitMix64(seed: 0x0C_0A_C1_E5)
        var laidOut = 0
        var refused = 0
        for index in 0..<1000 {
            let width = Int.random(in: 1...10, using: &random)
            let height = Int.random(in: 1...10, using: &random)
            var pages = [String: PixelImage]()
            var parts = [OracleSources.Part]()
            for part in 0..<Int.random(in: 0...3, using: &random) {
                let (w, h) = (Int.random(in: 1...width, using: &random), Int.random(in: 1...height, using: &random))
                var page = try CompressedPNG.noise(width: w, height: h, seed: random.next())
                // Most texels clear, so that parts often fit beside each other.
                for y in 0..<h {
                    for x in 0..<w {
                        if Int.random(in: 0...2, using: &random) != 0 {
                            page.set(x: x, y: y, to: RGBA8(UInt8.random(in: 0...255, using: &random), 3, 4, 0))
                        }
                    }
                }
                pages["p\(part)"] = page
                parts.append(OracleSources.Part(container: "p\(part)", x: Int.random(in: 0...(width - w), using: &random), y: Int.random(in: 0...(height - h), using: &random)))
            }
            // Painted here: the first covered pixel that lands on a covered one is the refusal.
            var expected = try PixelImage(width: width, height: height, filledWith: .clear)
            var straight = expected
            var overlap: HarnessError?
            paint: for part in parts {
                guard let page = pages[part.container] else { continue }
                for y in 0..<page.height {
                    for x in 0..<page.width {
                        guard let texel = page[x, y], texel.a > 0 else { continue }
                        if expected[part.x + x, part.y + y]?.a != 0 {
                            overlap = .oracle(.overlap(reference: "seeded", x: part.x + x, y: part.y + y))
                            break paint
                        }
                        expected.set(x: part.x + x, y: part.y + y, to: texel.premultiplied())
                        straight.set(x: part.x + x, y: part.y + y, to: texel)
                    }
                }
            }
            let reference = OracleSources.Reference(name: "seeded", width: width, height: height, parts: parts)
            if let overlap {
                refused += 1
                #expect(throws: overlap, "case \(index)") { try OracleTier.reference(reference, pages: pages) }
                #expect(throws: overlap, "case \(index)") { try OracleTier.layout(reference, pages: pages) }
            } else {
                laidOut += 1
                #expect(try OracleTier.reference(reference, pages: pages) == expected, "case \(index)")
                // The layout is those pixels straight, as the pages hold them.
                #expect(try OracleTier.layout(reference, pages: pages) == straight, "case \(index)")
                // Without an overlap the order of the parts is nothing.
                let reversed = OracleSources.Reference(name: "seeded", width: width, height: height, parts: parts.reversed())
                #expect(try OracleTier.reference(reversed, pages: pages) == expected, "case \(index), reversed")
            }
        }
        #expect(laidOut >= 100 && refused >= 100, "\(laidOut) laid out, \(refused) refused")
    }

    @Test func `E-CORPUS-3 vendor leaves nothing behind when it refuses`() throws {
        // The last reference cannot be laid out: both containers were converted and the first reference laid
        // out by then, and none of it is written.
        let fixture = try Self.fixture("late")
        try fixture.edit("references/1/parts/1/x") { _ in .int(6) }
        let listed = try fixture.listed()
        #expect(throws: HarnessError.oracle(.outside(reference: "wide", container: "right.ktx2"))) { try fixture.vendor() }
        #expect(try fixture.tierFiles() == Self.untouched)
        #expect(!FileManager.default.fileExists(atPath: fixture.views.path))
        // The listing is written with the containers or not at all: no hash is recorded of a file that is not there.
        #expect(try fixture.listed() == listed && OracleSources(data: listed).vendored.isEmpty)
        try fixture.edit("references/1/parts/1/x") { _ in .int(0) }
        try fixture.edit("references/1/parts/1/y") { _ in .int(0) }
        try fixture.edit("references/1/parts/0/container") { _ in .string("right.ktx2") }
        #expect(throws: HarnessError.oracle(.overlap(reference: "wide", x: 2, y: 0))) { try fixture.vendor() }
        try fixture.edit("references/1/parts/0/container") { _ in .string("middle.ktx2") }
        #expect(throws: HarnessError.oracle(.unknownContainer(reference: "wide", container: "middle.ktx2"))) { try fixture.vendor() }
        try fixture.edit("references/1/width") { _ in .int(0) }
        #expect(throws: HarnessError.oracle(.size(reference: "wide", width: 0, height: 3))) { try fixture.vendor() }
        #expect(try fixture.tierFiles() == Self.untouched)

        // A view folder that cannot be written is the reference store's refusal, passed on.
        let blocked = try Self.fixture("blocked")
        try Data("a file".utf8).write(to: blocked.views)
        do throws(HarnessError) {
            _ = try blocked.vendor()
            Issue.record("the views were written into a file")
        } catch {
            guard case .golden(.artifactWriteFailed) = error else {
                Issue.record("\(error)")
                return
            }
        }
        #expect(try blocked.tierFiles().filter { $0.hasSuffix(".png") } == [])
        // The containers were written by then, and the listing with them: what it records lies beside it.
        let left = try OracleSources(data: try blocked.listed())
        #expect(left.vendored.map(\.file) == ["left.ktx2", "right.ktx2"])
        for entry in left.vendored {
            #expect(left.holds(try Data(contentsOf: blocked.tier.appendingPathComponent(entry.file)), as: entry.file), "\(entry.file)")
        }
    }

    @Test func `E-CORPUS-3 a listing is written as it reads`() throws {
        let hashes = [String(repeating: "1", count: 64), String(repeating: "f", count: 64)]
        let sections: [[(String, String)]] = [[], [("left.ktx2", hashes[1])], [("right.ktx2", hashes[0]), ("left.ktx2", hashes[1])]]
        for vendored in sections {
            let written = Data(Self.listing(hashes, vendored: vendored).written())
            let read = try OracleSources(data: written)
            // The bytes are the canonical JSON of the scene file's writer, made here member by member.
            #expect(read.encoded() == written, "\(vendored.count) entries")
            #expect(try OracleSources(data: read.encoded()) == read, "\(vendored.count) entries")
            // The order of the entries is the listing's, not the writer's.
            #expect(read.vendored.map(\.file) == vendored.map(\.0))
        }
        let empty = OracleSources(containers: [], references: [])
        let text = """
            {
              "containers": [],
              "format": "hearth.oracle-sources",
              "references": [],
              "vendored": [],
              "version": 2
            }

            """
        #expect(String(decoding: empty.encoded(), as: UTF8.self) == text)
        #expect(try OracleSources(data: empty.encoded()) == empty)
        // A reference without parts is written and read.
        let bare = OracleSources(
            containers: [], references: [OracleSources.Reference(name: "bare", width: 1, height: 2, parts: [])],
            vendored: [ObservedReport.File(file: "a.ktx2", sha256: hashes[0])])
        #expect(try OracleSources(data: bare.encoded()) == bare)
    }

    @Test func `E-CORPUS-3 a listing holds exactly the bytes it recorded`() throws {
        var random = SplitMix64(seed: 0x0113_C0DE)
        let nothing = OracleSources(containers: [], references: [])
        for index in 0..<1000 {
            let bytes = Data((0..<Int.random(in: 1...64, using: &random)).map { _ in UInt8.random(in: 0...255, using: &random) })
            let longer = bytes + [UInt8.random(in: 0...255, using: &random)]
            let listing = OracleSources(containers: [], references: [], vendored: [
                ObservedReport.File(file: "longer.ktx2", sha256: ReferenceView.sha256(longer)),
                ObservedReport.File(file: "page.ktx2", sha256: ReferenceView.sha256(bytes)),
            ])
            #expect(listing.holds(bytes, as: "page.ktx2") && listing.holds(longer, as: "longer.ktx2"), "case \(index)")
            // Bytes recorded under one name are not held under another, listed or not.
            #expect(!listing.holds(bytes, as: "longer.ktx2") && !listing.holds(longer, as: "page.ktx2"), "case \(index)")
            #expect(!listing.holds(bytes, as: "page") && !listing.holds(bytes, as: "PAGE.ktx2") && !listing.holds(bytes, as: ""), "case \(index)")
            // One bit, one byte more or one less: other bytes.
            var flipped = bytes
            flipped[Int.random(in: 0..<bytes.count, using: &random)] ^= UInt8(1) << UInt8.random(in: 0...7, using: &random)
            #expect(!listing.holds(flipped, as: "page.ktx2") && !listing.holds(flipped, as: "longer.ktx2"), "case \(index)")
            #expect(!listing.holds(bytes.dropLast(), as: "page.ktx2") && !listing.holds(longer.dropLast(2), as: "longer.ktx2"), "case \(index)")
            // A listing that recorded nothing holds nothing.
            #expect(!nothing.holds(bytes, as: "page.ktx2"), "case \(index)")
        }
        // No bytes are held only where the hash of no bytes is recorded.
        let none = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        #expect(ReferenceView.sha256(Data()) == none)
        #expect(OracleSources(containers: [], references: [], vendored: [ObservedReport.File(file: "page.ktx2", sha256: none)]).holds(Data(), as: "page.ktx2"))
        #expect(!nothing.holds(Data(), as: "page.ktx2"))
        // A file recorded twice by hand, with two hashes: either is held. The reader refuses such a listing.
        let twice = OracleSources(containers: [], references: [], vendored: [
            ObservedReport.File(file: "page.ktx2", sha256: none), ObservedReport.File(file: "page.ktx2", sha256: String(repeating: "0", count: 64)),
        ])
        #expect(twice.holds(Data(), as: "page.ktx2") && !twice.holds(Data([0]), as: "page.ktx2"))
    }

    @Test func `E-CORPUS-3 every refusal of the conversion says what it refused`() {
        let faults: [(OracleFault, String)] = [
            (.listing(file: "sources.json", path: "containers[0].file", reason: "missing"), "sources.json at containers[0].file: missing"),
            (.stamp(tier: "1.9.0 abc\n", export: "1.9.1 def"), "the tier is pinned to '1.9.0 abc\n' and the export is '1.9.1 def'"),
            (.dirtyExport, "the export was built from a tree with uncommitted changes"),
            (.notInExport("a/b.png"), "the export does not list a/b.png"),
            (.hash(source: "a/b.png", expected: "e", found: "f"), "a/b.png hashes to f where the export says e"),
            (.png(source: "a/b.png", .adler), "a/b.png is not an 8-bit RGBA PNG: adler"),
            (.size(reference: "r", width: 0, height: 7), "reference r is 0x7"),
            (.unknownContainer(reference: "r", container: "c.ktx2"), "reference r names c.ktx2, which is not converted"),
            (.outside(reference: "r", container: "c.ktx2"), "c.ktx2 does not lie inside reference r"),
            (.overlap(reference: "r", x: 3, y: 4), "two parts of reference r both cover (3, 4)"),
        ]
        for (fault, message) in faults {
            #expect(fault.message == message)
            #expect(HarnessError.oracle(fault).message == "the oracle tier is not vendored: " + message)
            #expect(HarnessError.oracle(fault).exitCode == 2 && HarnessError.oracle(fault).code == "oracle")
        }
    }
}
