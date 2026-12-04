import Foundation
import HearthEngine

/// Why the conversion of an art export into the oracle tier was refused (E-CORPUS-3).
public enum OracleFault: Error, Sendable, Equatable {
    /// `file` (the tier's listing or the export's index) is not what its reader takes: `path` names the value.
    case listing(file: String, path: String, reason: String)
    /// The tier's pin is not the export's stamp: the text of the tier's stamp file, and the export's version and
    /// commit.
    case stamp(tier: String, export: String)
    /// The export was built from a tree with uncommitted changes: its commit does not say what is in it.
    case dirtyExport
    /// A listed source the export's index does not hold.
    case notInExport(String)
    /// A source's SHA-256 is not the one the export's index gives it: `found` is the listing's, or the file's.
    case hash(source: String, expected: String, found: String)
    /// A source that is not an 8-bit RGBA PNG.
    case png(source: String, PNGFault)
    /// A reference whose sides are outside what an image holds.
    case size(reference: String, width: Int, height: Int)
    /// A reference laid out from a container the listing does not convert.
    case unknownContainer(reference: String, container: String)
    /// A part that does not lie inside its reference.
    case outside(reference: String, container: String)
    /// Two parts both cover this pixel of a reference. A reference is laid out, never composited: what two
    /// renders look like on top of each other is the question the oracle is there to answer.
    case overlap(reference: String, x: Int, y: Int)

    public var message: String {
        switch self {
        case .listing(let file, let path, let reason): "\(file) at \(path): \(reason)"
        case .stamp(let tier, let export): "the tier is pinned to '\(tier)' and the export is '\(export)'"
        case .dirtyExport: "the export was built from a tree with uncommitted changes"
        case .notInExport(let source): "the export does not list \(source)"
        case .hash(let source, let expected, let found): "\(source) hashes to \(found) where the export says \(expected)"
        case .png(let source, let fault): "\(source) is not an 8-bit RGBA PNG: \(fault)"
        case .size(let reference, let width, let height): "reference \(reference) is \(width)x\(height)"
        case .unknownContainer(let reference, let container): "reference \(reference) names \(container), which is not converted"
        case .outside(let reference, let container): "\(container) does not lie inside reference \(reference)"
        case .overlap(let reference, let x, let y): "two parts of reference \(reference) both cover (\(x), \(y))"
        }
    }
}

/// The listing of the oracle tier, `sources.json`: which file of the export each container was converted from,
/// with that file's SHA-256 as the export's index gives it, and how each reference is laid out from the
/// containers. Those two lists are written by hand, and `OracleTier.vendor` holds them to the export. The third,
/// `vendored`, is the conversion's: the SHA-256 of each container it wrote (HE-113).
public struct OracleSources: Sendable, Equatable {
    public static let format = "hearth.oracle-sources"
    /// Version 2 added `vendored`. Version 1 is not read: the one listing there is was rewritten with it.
    public static let version = 2

    /// A container (`file`, a plain `<name>.ktx2`) and the export's file it holds the pixels of.
    public struct Container: Sendable, Equatable {
        public var file: String
        /// The path inside the export, with `/` between its parts.
        public var source: String
        /// SHA-256 of the source file, lowercase hex.
        public var sha256: String

        public init(file: String, source: String, sha256: String) {
            self.file = file
            self.source = source
            self.sha256 = sha256
        }
    }

    /// A container's image with its top-left corner at a pixel of a reference.
    public struct Part: Sendable, Equatable {
        public var container: String
        public var x: Int
        public var y: Int

        public init(container: String, x: Int, y: Int) {
            self.container = container
            self.x = x
            self.y = y
        }
    }

    /// A reference image: its name (the stored file is `<name>.png`), its size and its parts.
    public struct Reference: Sendable, Equatable {
        public var name: String
        public var width: Int
        public var height: Int
        public var parts: [Part]

        public init(name: String, width: Int, height: Int, parts: [Part]) {
            self.name = name
            self.width = width
            self.height = height
            self.parts = parts
        }
    }

    public var containers: [Container]
    public var references: [Reference]
    /// What the last conversion wrote: per container file the SHA-256 of its bytes. Empty in a listing nothing
    /// was converted from yet. `OracleTier.vendor` reads none of it and replaces it whole.
    public var vendored: [ObservedReport.File]

    public init(containers: [Container], references: [Reference], vendored: [ObservedReport.File] = []) {
        self.containers = containers
        self.references = references
        self.vendored = vendored
    }

    /// Whether `bytes` are the container the conversion recorded as `file`: their SHA-256 is the one `vendored`
    /// gives that name. A file the section does not name is not held, whatever its bytes.
    public func holds(_ bytes: Data, as file: String) -> Bool {
        let hash = ReferenceView.sha256(bytes)
        return vendored.contains { $0.file == file && $0.sha256 == hash }
    }

    /// The listing as its file: the canonical JSON of the scene file's writer, so one listing is one sequence
    /// of bytes and the reader takes whatever this wrote from a listing it read.
    func encoded() -> Data {
        let json = SceneJSON.object([
            "format": .string(Self.format), "version": .int(Self.version),
            "containers": .array(containers.map {
                .object(["file": .string($0.file), "source": .string($0.source), "sha256": .string($0.sha256)])
            }),
            "references": .array(references.map { reference in
                .object([
                    "name": .string(reference.name), "width": .int(reference.width), "height": .int(reference.height),
                    "parts": .array(reference.parts.map {
                        .object(["container": .string($0.container), "x": .int($0.x), "y": .int($0.y)])
                    }),
                ])
            }),
            "vendored": .array(vendored.map { .object(["file": .string($0.file), "sha256": .string($0.sha256)]) }),
        ])
        return Data(json.written())
    }

    /// The name of a container file at `value`: a plain `<name>.ktx2` that `listed` does not hold yet.
    private static func containerFile(_ value: SceneValue, listed: [String]) throws(EngineError) -> String {
        let name = try value.string()
        guard name.hasSuffix(".ktx2"), Self.isStem(String(name.dropLast(5))) else {
            throw value.failure("a container is <name>.ktx2, its name of letters, digits, '-', '_' and '.'")
        }
        guard !listed.contains(name) else { throw value.failure("\(name) is listed twice") }
        return name
    }

    /// The SHA-256 at `value`, as the harness writes one.
    private static func digest(_ value: SceneValue) throws(EngineError) -> String {
        let digits = try value.string()
        guard digits.count == 64, digits.allSatisfy({ "0123456789abcdef".contains($0) }) else {
            throw value.failure("expected 64 lowercase hex digits")
        }
        return digits
    }

    /// Reads a listing: the format, then the version, then the body. Unknown, missing and duplicate keys and
    /// wrong types are refused with their path, and so is a name that could leave its folder or be taken for
    /// something else: a container that is not a plain `<name>.ktx2`, a source that is not a relative path to a
    /// `.png`, a hash that is not 64 lowercase hex digits, a reference whose name is not a file stem or ends
    /// like evidence, and a container, a reference or a vendored file listed twice. A vendored file is held to
    /// its shape and not to the list of containers: the section is what the last conversion left, and a listing
    /// edited since must still read for the next one to replace it.
    public init(data: Data) throws(HarnessError) {
        self = try OracleTier.reading(OracleTier.listingFile) { () throws(EngineError) -> OracleSources in
            let root = SceneValue(json: try SceneJSON.parse([UInt8](data)), path: "")
            let members = try root.members(exactly: ["format", "version", "containers", "references", "vendored"])
            let format = try members.value("format")
            guard try format.string() == Self.format else { throw format.failure("expected \"\(Self.format)\"") }
            let version = try members.value("version")
            guard try version.int() == Self.version else { throw version.failure("expected \(Self.version)") }

            var containers = [Container]()
            for element in try members.value("containers").elements() {
                let entry = try element.members(exactly: ["file", "source", "sha256"])
                let name = try Self.containerFile(try entry.value("file"), listed: containers.map(\.file))
                let source = try entry.value("source")
                let path = try source.string()
                let parts = path.split(separator: "/", omittingEmptySubsequences: false)
                guard path.hasSuffix(".png"), !parts.contains(""), !parts.contains("."), !parts.contains("..") else {
                    throw source.failure("a source is a relative path to a .png inside the export")
                }
                containers.append(Container(file: name, source: path, sha256: try Self.digest(try entry.value("sha256"))))
            }

            var vendored = [ObservedReport.File]()
            for element in try members.value("vendored").elements() {
                let entry = try element.members(exactly: ["file", "sha256"])
                let name = try Self.containerFile(try entry.value("file"), listed: vendored.map(\.file))
                vendored.append(ObservedReport.File(file: name, sha256: try Self.digest(try entry.value("sha256"))))
            }

            var references = [Reference]()
            for element in try members.value("references").elements() {
                let entry = try element.members(exactly: ["name", "width", "height", "parts"])
                let value = try entry.value("name")
                let name = try value.string()
                guard Self.isStem(name), !ReferenceStore.isEvidenceName(name) else {
                    throw value.failure("a reference's name is a file stem that does not end like evidence")
                }
                guard !references.contains(where: { $0.name == name }) else { throw value.failure("\(name) is listed twice") }
                var parts = [Part]()
                for part in try entry.value("parts").elements() {
                    let place = try part.members(exactly: ["container", "x", "y"])
                    parts.append(Part(
                        container: try place.value("container").string(), x: try place.value("x").int(),
                        y: try place.value("y").int()))
                }
                references.append(Reference(
                    name: name, width: try entry.value("width").int(), height: try entry.value("height").int(), parts: parts))
            }
            return OracleSources(containers: containers, references: references, vendored: vendored)
        }
    }

    /// Whether `name` is a file stem as the harness writes one: not empty, and letters, digits, `-`, `_`, `.` only.
    static func isStem(_ name: String) -> Bool {
        GoldenCheck.fileStem(name) == name
    }
}

/// The oracle tier of the conformance corpus (D21 amendment): containers converted from a pinned art export and
/// references laid out from them, beside scene files written by hand.
///
/// `vendor` is the conversion. It reads the export's index (its stamp and the SHA-256 of every file), never a
/// manifest of the tool that made the export: which layers a scene stacks and where is in the scene files, put
/// there by whoever wrote them.
public enum OracleTier {
    /// The tier's pin: the export's version and commit, separated by a space, and a newline.
    public static let stampFile = "KIT_VERSION"
    /// The tier's listing (`OracleSources`).
    public static let listingFile = "sources.json"
    /// The export's index.
    public static let indexFile = "corpus.json"

    /// What an export's index says of it.
    struct Index: Equatable {
        /// Its version and its commit, separated by a space.
        var stamp: String
        var dirty: Bool
        /// SHA-256 by path.
        var hashes: [String: String]
    }

    /// What `vendor` wrote.
    public struct Vendored: Sendable, Equatable {
        /// The stamp the tier and the export agree on.
        public let stamp: String
        /// The containers, by file name, with the SHA-256 of each.
        public let containers: [ObservedReport.File]
        /// The listing as it was written, with those containers as its `vendored` section, and its SHA-256.
        public let listing: ObservedReport.File
        /// The references as `ReferenceStore.record` left them: candidates, each with its view.
        public let references: [StoredReference]
    }

    /// Runs `body`, a reader over the shared JSON reader, and names `file` in what it refuses.
    static func reading<T>(_ file: String, _ body: () throws(EngineError) -> T) throws(HarnessError) -> T {
        do {
            return try body()
        } catch .invalidSceneFile(let path, let reason) {
            throw .oracle(.listing(file: file, path: path, reason: reason))
        } catch {
            throw .engine(error)  // cov:allow - the JSON reader throws nothing but invalidSceneFile
        }
    }

    /// Reads an export's index: `kit_version`, `commit`, `dirty` and, per entry, its files with `path` and
    /// `sha256`. Whatever else it holds is not read.
    static func index(_ data: Data) throws(HarnessError) -> Index {
        try reading(indexFile) { () throws(EngineError) -> Index in
            let members = try SceneValue(json: try SceneJSON.parse([UInt8](data)), path: "").members()
            var index = Index(
                stamp: "\(try members.value("kit_version").string()) \(try members.value("commit").string())",
                dirty: try members.value("dirty").bool(), hashes: [:])
            for entry in try members.value("entries").elements() {
                for file in try entry.members().value("files").elements() {
                    let fields = try file.members()
                    index.hashes[try fields.value("path").string()] = try fields.value("sha256").string()
                }
            }
            return index
        }
    }

    /// The container of a converted image: RGBA8, sRGB, straight alpha, one level, no region, written by the
    /// harness's container writer. The texels are the image's bytes: nothing is rounded before the engine
    /// samples them, and the engine multiplies by alpha after sampling (`TexturePolicy.sampling`). Such a page
    /// is drawn one texel per pixel; it has no mips and is not for filtered use.
    public static func container(_ image: PixelImage) -> Data {
        KTX2File(colorSpace: .sRGB, alpha: .straight, levels: [image]).encode()
    }

    /// A reference laid out from `pages` (straight alpha, by container file) and premultiplied as the engine
    /// holds a colour (`RGBA8.premultiplied()`): `layout` in the form a readback has.
    public static func reference(
        _ reference: OracleSources.Reference, pages: [String: PixelImage]
    ) throws(HarnessError) -> PixelImage {
        var image = try layout(reference, pages: pages)
        for y in 0..<image.height {
            for x in 0..<image.width {
                if let pixel = image[x, y] {
                    image.set(x: x, y: y, to: pixel.premultiplied())
                }
            }
        }
        return image
    }

    /// The layout of a reference in straight alpha, as the export holds its pixels: each part's covered pixels
    /// copied to its place, the rest clear. A pixel is covered where its alpha is not 0. Nothing is composited:
    /// a pixel two parts both cover is `overlap`, while parts whose rectangles overlap and whose covered pixels
    /// do not lay out. How a straight pixel is premultiplied is the compositing space's rule (D1), so the
    /// comparison that measures another space (E-COL-5) starts from here and not from `reference`.
    static func layout(
        _ reference: OracleSources.Reference, pages: [String: PixelImage]
    ) throws(HarnessError) -> PixelImage {
        let sides = 1...PixelImage.maximumDimension
        guard sides.contains(reference.width), sides.contains(reference.height) else {
            throw .oracle(.size(reference: reference.name, width: reference.width, height: reference.height))
        }
        var bytes = [UInt8](repeating: 0, count: reference.width * reference.height * 4)
        for part in reference.parts {
            guard let page = pages[part.container] else {
                throw .oracle(.unknownContainer(reference: reference.name, container: part.container))
            }
            // Compared by subtraction: a place read from a file can be any integer.
            guard part.x >= 0, part.y >= 0, part.x <= reference.width - page.width, part.y <= reference.height - page.height else {
                throw .oracle(.outside(reference: reference.name, container: part.container))
            }
            for y in 0..<page.height {
                for x in 0..<page.width {
                    let from = (y * page.width + x) * 4
                    guard page.bytes[from + 3] != 0 else { continue }
                    let to = ((part.y + y) * reference.width + part.x + x) * 4
                    guard bytes[to + 3] == 0 else {
                        throw .oracle(.overlap(reference: reference.name, x: part.x + x, y: part.y + y))
                    }
                    bytes.replaceSubrange(to..<(to + 4), with: page.bytes[from..<(from + 4)])
                }
            }
        }
        do {
            return try PixelImage(width: reference.width, height: reference.height, bytes: bytes)
        } catch {
            throw .engine(error)  // cov:allow - the sides were checked above and the bytes counted from them
        }
    }

    /// Converts the export at `export` into the tier at `tier`, which holds its pin (`KIT_VERSION`) and its
    /// listing (`sources.json`): one container per listed source, and every listed reference recorded through
    /// `ReferenceStore` with its view in `views`. Recording approves nothing (D22 rule 1). The listing is written
    /// back in its canonical spelling with the SHA-256 of each container as its `vendored` section, so the tier
    /// says which bytes the conversion wrote and a test holds every container to them (`OracleSources.holds`).
    ///
    /// The tier's pin must be the export's stamp and the export clean; every source must be listed by the
    /// export's index with the hash the listing gives it, and the file's bytes must have that hash. Everything
    /// is converted and laid out before anything is written, so a refusal leaves the tier as it was. The same
    /// export and listing give the same bytes.
    public static func vendor(export: URL, tier: URL, views: URL) throws(HarnessError) -> Vendored {
        let index = try Self.index(try HarnessTool.read(export.appendingPathComponent(indexFile)))
        let pinned = String(decoding: try HarnessTool.read(tier.appendingPathComponent(stampFile)), as: UTF8.self)
        guard pinned == index.stamp + "\n" else { throw .oracle(.stamp(tier: pinned, export: index.stamp)) }
        guard !index.dirty else { throw .oracle(.dirtyExport) }
        let sources = try OracleSources(data: try HarnessTool.read(tier.appendingPathComponent(listingFile)))

        var pages = [String: PixelImage]()
        var files = [(name: String, bytes: Data)]()
        for container in sources.containers {
            guard let vouched = index.hashes[container.source] else { throw .oracle(.notInExport(container.source)) }
            guard container.sha256 == vouched else {
                throw .oracle(.hash(source: container.source, expected: vouched, found: container.sha256))
            }
            let bytes = try HarnessTool.read(export.appendingPathComponent(container.source))
            let found = ReferenceView.sha256(bytes)
            guard found == vouched else { throw .oracle(.hash(source: container.source, expected: vouched, found: found)) }
            let image: PixelImage
            do throws(PNGFault) {
                image = try ForeignPNG.decode([UInt8](bytes))
            } catch {
                throw .oracle(.png(source: container.source, error))
            }
            pages[container.file] = image
            files.append((container.file, Self.container(image)))
        }
        var images = [PixelImage]()
        for reference in sources.references {
            images.append(try Self.reference(reference, pages: pages))
        }

        // The listing goes out with the containers it records, all or none: the section an earlier conversion
        // left is not read, and no hash is ever recorded of a file that is not beside the listing.
        var listing = sources
        listing.vendored = files.map { ObservedReport.File(file: $0.name, sha256: ReferenceView.sha256($0.bytes)) }
        let encoded = listing.encoded()
        _ = try HarnessTool.write(files + [(name: listingFile, bytes: encoded)], to: tier)
        let store = ReferenceStore(references: tier, views: views)
        var references = [StoredReference]()
        for (reference, image) in zip(sources.references, images) {
            do throws(GoldenError) {
                references.append(try store.record(image, name: reference.name))
            } catch {
                throw .golden(error)
            }
        }
        return Vendored(
            stamp: index.stamp, containers: listing.vendored,
            listing: ObservedReport.File(file: listingFile, sha256: ReferenceView.sha256(encoded)), references: references)
    }
}
