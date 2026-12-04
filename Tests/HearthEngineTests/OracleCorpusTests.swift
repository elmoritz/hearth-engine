#if os(macOS)
import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// The vendored oracle tier (D21 amendment, E-CORPUS-3): what lies in `Tests/HearthEngineTests/Oracle`, held to
/// its pin, to its listing and to itself, and the three scenes drawn from it. The conversion that wrote it is
/// `OracleTierTests`.
@Suite struct OracleCorpusTests {
    static let tier = Repo.root.appendingPathComponent(Repo.oracleFolder)
    static let scenes = ["oracle-glow", "oracle-buildings", "oracle-tiles"]
    static let containers = [
        "bakery-base.ktx2", "bakery-glow.ktx2", "bakery-smoke.ktx2", "bakery.ktx2", "grass.ktx2", "plot-available.ktx2",
        "plot-locked.ktx2", "windmill.ktx2",
    ]

    /// The names of the tier's files, without the approval records the owner's decision adds beside a reference.
    static func files(in folder: URL = tier) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasSuffix(".png.approval.json") }.sorted()
    }

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: tier.appendingPathComponent(name))
    }

    // Read once: a reference of a megapixel is checked byte for byte when it is read.
    static let listing = Result { try OracleSources(data: try data(OracleTier.listingFile)) }
    static let pages = Result {
        try Dictionary(uniqueKeysWithValues: containers.map { name in
            let container = try TextureContainer(data: try data(name))
            return (name, try PixelImage(width: container.width, height: container.height, bytes: [UInt8](container.data[container.levels[0]])))
        })
    }
    static let references = Result {
        try Dictionary(uniqueKeysWithValues: scenes.map { name in
            (name, try ReferenceStore(references: tier, views: tier).read(name: name))
        })
    }

    static func scene(_ name: String) throws -> SceneView {
        let file = try SceneFile(data: try data("\(name).json"))
        return try #require(file.views.first)
    }

    /// The textures a frame names, in the order it names them.
    static func textures(of frame: FrameDescription) -> [String] {
        var fills = frame.quads.map(\.fill)
        for sprite in frame.sprites {
            fills += sprite.stack.compactMap { element in
                if case .layer(let layer) = element { layer.fill } else { nil }
            }
            fills += sprite.inserts.map(\.layer.fill)
        }
        var names = [String]()
        for fill in fills {
            switch fill {
            case .color: break
            case .texture(let id), .region(let id, _, _):
                if !names.contains(id.name) { names.append(id.name) }
            }
        }
        return names
    }

    /// A scene drawn from the tier's containers and nothing else, and what the frame cost.
    static func render(_ view: SceneView) async throws -> (image: PixelImage, counters: GPUCounters) {
        let renderer = try await HarnessGPU.makeRenderer()
        for name in textures(of: view.frame) {
            _ = try await renderer.textures.load(TextureID(name), from: .file(tier.appendingPathComponent("\(name).ktx2")))
        }
        let image = try renderer.render(view.frame, target: view.target)
        return (image, renderer.counters)
    }

    // MARK: static

    @Test func `E-CORPUS-3 the vendored tier is pinned to kit 1.9.1 at 8c66f744`() throws {
        let stamp = try Self.data(OracleTier.stampFile)
        #expect(String(decoding: stamp, as: UTF8.self) == "1.9.1 8c66f744cc5ead729b7503e7d353c7804389c93b\n")
        #expect(OracleTier.stampFile == "KIT_VERSION" && OracleTier.listingFile == "sources.json" && OracleTier.indexFile == "corpus.json")
        // The folder is a resource of the test target, declared in the manifest: the bundle holds the same files.
        #expect(try Repo.read("Package.swift").contains(".copy(\"Oracle\")"))
        let bundled = try #require(Bundle.module.url(forResource: "Oracle", withExtension: nil))
        #expect(try Self.files(in: bundled) == Self.files())
        #expect(try Data(contentsOf: bundled.appendingPathComponent(OracleTier.stampFile)) == stamp)
    }

    @Test func `E-CORPUS-3 every vendored file is an engine format or a reference`() throws {
        let files = try Self.files()
        #expect(files == (["KIT_VERSION", "sources.json"] + Self.containers + Self.scenes.flatMap { ["\($0).json", "\($0).png"] }).sorted())
        let store = ReferenceStore(references: Self.tier, views: Self.tier)
        for name in files where name != OracleTier.stampFile && name != OracleTier.listingFile {
            switch URL(fileURLWithPath: name).pathExtension {
            case "ktx2":
                // A container the engine reads, in the one form the conversion writes: the harness's writer over
                // the pixels it holds.
                let bytes = try Self.data(name)
                let container = try TextureContainer(data: bytes)
                #expect(container.encoding == .rgba8 && container.colorSpace == .sRGB && container.alpha == .straight, "\(name)")
                #expect(container.levelCount == 1 && container.regions.isEmpty, "\(name)")
                #expect(bytes == OracleTier.container(try #require(try Self.pages.get()[name])), "\(name)")
            case "json":
                #expect(throws: Never.self, "\(name)") { try SceneFile(data: try Self.data(name)) }
            case "png":
                #expect(throws: Never.self, "\(name)") { try store.read(name: String(name.dropLast(4))) }
            default:
                Issue.record("\(name) is neither an engine format nor a reference")
            }
        }
        // An approval record lies beside its image and nowhere else.
        for record in try FileManager.default.contentsOfDirectory(atPath: Self.tier.path) where record.hasSuffix(".approval.json") {
            #expect(files.contains(String(record.dropLast(".approval.json".count))), "\(record)")
        }
        // No other folder of the sources and tests holds an image or a texture, but for the engine's own stored
        // references (HE-106): PNGs the reference store reads, each in its GPU family's folder (E-GOLD-10).
        let sources = Repo.sourceFiles()
        let references = Repo.engineReferences(in: sources)
        #expect(references.allSatisfy { !$0.hasPrefix(Repo.oracleFolder + "/") })
        #expect(Repo.binaryAssets(in: sources).filter { !references.contains($0) } == files.filter { $0.hasSuffix(".ktx2") || $0.hasSuffix(".png") }.map { "\(Repo.oracleFolder)/\($0)" })
    }

    @Test func `E-CORPUS-3 each container is listed once with its source and that source's SHA-256`() throws {
        let listing = try Self.listing.get()
        #expect(listing.containers.map(\.file).sorted() == Self.containers)
        #expect(Set(listing.containers.map(\.source)).count == Self.containers.count)
        #expect(Set(listing.containers.map(\.sha256)).count == Self.containers.count)
        for container in listing.containers {
            // A path of the export: entry, variant, file. The reader has held the hash to 64 lowercase hex digits.
            #expect(container.source.split(separator: "/").count == 3 && container.source.hasSuffix(".png"), "\(container.source)")
            #expect(container.sha256.count == 64 && container.sha256.allSatisfy { $0.isHexDigit && !$0.isUppercase }, "\(container.file)")
        }
        #expect(listing.references.map(\.name) == Self.scenes)
        for reference in listing.references {
            #expect(!reference.parts.isEmpty && reference.parts.allSatisfy { Self.containers.contains($0.container) }, "\(reference.name)")
        }
    }

    @Test func `E-CORPUS-3 each vendored container matches the hash vendor recorded`() throws {
        let listing = try Self.listing.get()
        // Every container in the folder, whether a listing or a test names it or not.
        let found = try Self.files().filter { $0.hasSuffix(".ktx2") }
        #expect(found == Self.containers)
        for name in found {
            #expect(listing.holds(try Self.data(name), as: name), "\(name) is not the bytes vendor recorded")
        }
        // The section names the containers and nothing else, each once, in the order they are listed.
        #expect(listing.vendored.map(\.file) == listing.containers.map(\.file))
        #expect(listing.vendored.count == Self.containers.count)
        // Eight images, eight containers: no hash twice, and none is a source's.
        #expect(Set(listing.vendored.map(\.sha256) + listing.containers.map(\.sha256)).count == 2 * Self.containers.count)
        // The listing is the file `vendor` writes, byte for byte: its one spelling.
        #expect(try Self.data(OracleTier.listingFile) == listing.encoded())
    }

    @Test func `E-CORPUS-3 control one texel of bakery-glow changed is not the container vendor recorded`() throws {
        let listing = try Self.listing.get()
        let name = "bakery-glow.ktx2"
        let stored = try Self.data(name)
        #expect(listing.holds(stored, as: name))

        // One channel of the first texel, by one step.
        let texels = try TextureContainer(data: stored).levels[0]
        var changed = stored
        changed[texels.lowerBound] ^= 1
        #expect(changed.count == stored.count && zip(changed, stored).filter { $0 != $1 }.count == 1)
        // What the tier was held to before sees nothing: it is a container the engine reads, of the form the
        // conversion writes, and the harness's writer over its own pixels.
        let container = try TextureContainer(data: changed)
        #expect(container.encoding == .rgba8 && container.colorSpace == .sRGB && container.alpha == .straight && container.levelCount == 1)
        let image = try PixelImage(width: container.width, height: container.height, bytes: [UInt8](container.data[container.levels[0]]))
        #expect(changed == OracleTier.container(image))
        #expect(image != (try #require(try Self.pages.get()[name])))
        // The recorded hash does.
        #expect(!listing.holds(changed, as: name), "a changed texel went unnoticed")

        // And the last texel, and a container under the name of another.
        var last = stored
        last[texels.upperBound - 1] ^= 0x80
        #expect(!listing.holds(last, as: name))
        #expect(!listing.holds(stored, as: "bakery-base.ktx2") && !listing.holds(stored, as: "bakery-glow") && !listing.holds(stored, as: "unlisted.ktx2"))
    }

    @Test func `E-CORPUS-3 each reference is the layout of the vendored containers premultiplied`() throws {
        let listing = try Self.listing.get()
        let pages = try Self.pages.get()
        let references = try Self.references.get()
        for reference in listing.references {
            let stored = try #require(references[reference.name])
            #expect(try OracleTier.reference(reference, pages: pages) == stored, "\(reference.name)")
            #expect(stored.width == reference.width && stored.height == reference.height)
        }
        // The layouts as the scenes need them: one render, two side by side, three on the diamond.
        #expect(listing.references.map { [$0.width, $0.height] } == [[512, 1024], [1024, 1024], [192, 84]])
        #expect(listing.references.map { $0.parts.map { [$0.x, $0.y] } } == [[[0, 0]], [[0, 0], [512, 0]], [[48, 0], [96, 28], [0, 28]]])
        // Blender's soft edges are in them: a reference is not a mask.
        let glow = try #require(references["oracle-glow"])
        #expect(!glow.isOpaque && stride(from: 3, to: glow.bytes.count, by: 4).contains { (1...254).contains(glow.bytes[$0]) })
    }

    @Test func `E-CORPUS-3 the scenes are canonical scene files that name only vendored textures`() throws {
        let listing = try Self.listing.get()
        var named = Set<String>()
        for (name, reference) in zip(Self.scenes, listing.references) {
            let bytes = try Self.data("\(name).json")
            let file = try SceneFile(data: bytes)
            #expect(try file.encoded() == bytes, "\(name) is not in the canonical spelling")
            #expect(file.views.count == 1 && file.layers.isEmpty, "\(name)")
            let view = try Self.scene(name)
            // Device pixel size: the target is the reference's, in the reference path's format, over nothing.
            #expect(view.name == "main" && view.target == RenderTarget(width: reference.width, height: reference.height), "\(name)")
            #expect(view.frame.clearColor == .clear, "\(name)")
            let textures = Self.textures(of: view.frame)
            #expect(textures.allSatisfy { Self.containers.contains("\($0).ktx2") }, "\(name): \(textures)")
            named.formUnion(textures)
        }
        // Every container is drawn by a scene.
        #expect(named.map { "\($0).ktx2" }.sorted() == Self.containers)

        // What the three hold: one glow over its base under the smoke, two buildings, three tiles on the grid.
        let glow = try Self.scene("oracle-glow").frame
        #expect(glow.quads.isEmpty && glow.sprites.count == 1 && glow.projection == nil)
        let kinds = glow.sprites[0].stack.map { element -> SpriteLayer.Kind? in
            if case .layer(let layer) = element { layer.kind } else { nil }
        }
        #expect(kinds == [.surface, .glow, .surface] && Self.textures(of: glow) == ["bakery-base", "bakery-glow", "bakery-smoke"])
        let buildings = try Self.scene("oracle-buildings").frame
        #expect(buildings.quads.count == 2 && buildings.sprites.isEmpty && Self.textures(of: buildings) == ["windmill", "bakery"])
        #expect(buildings.quads.allSatisfy { $0.blend == .premultipliedOver })
        let tiles = try Self.scene("oracle-tiles").frame
        #expect(tiles.quads.isEmpty && tiles.sprites.count == 3 && tiles.projection != nil)
        #expect(tiles.sprites.map(\.grid) == [GridPoint(i: 0, j: 0), GridPoint(i: 1, j: 0), GridPoint(i: 0, j: 1)])
        #expect(Self.textures(of: tiles) == ["grass", "plot-locked", "plot-available"])
    }

    @Test func `E-CORPUS-2 the vendored tier holds no kit manifest`() throws {
        let manifests = ["layers", "tile", "sheet"].map { $0 + ".json" }
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.tier.path)
        #expect(files.filter { manifests.contains($0) } == [])
        let listing = try Self.listing.get()
        #expect(listing.containers.filter { container in manifests.contains { container.source.hasSuffix($0) } } == [])
        // The check finds one: a manifest beside the containers, or one listed as a source, would be seen.
        #expect((files + ["tile" + ".json"]).filter { manifests.contains($0) } == ["tile" + ".json"])
    }

    // MARK: drawn

    @Test(.requiresGPU) func `E-CORPUS-3 the three oracle scenes render from the vendored containers`() async throws {
        let references = try Self.references.get()
        let directory = try ReportFixtures.directory("oracle-scenes")
        var instances = [Int]()
        for name in Self.scenes {
            let view = try Self.scene(name)
            let drawn = try await Self.render(view)
            let reference = try #require(references[name])
            #expect(drawn.image.width == reference.width && drawn.image.height == reference.height, "\(name)")
            // The reference path, and one batch: one draw call for the scene and one for the final stage.
            #expect(drawn.counters.renderPasses == 1 && drawn.counters.draws == 2, "\(name): \(drawn.counters)")
            instances.append(drawn.counters.instances)
            // The glow scene composites, and how its composite compares with Blender's in each compositing space
            // is E-COL-5 (`OracleColorTests`): it is drawn here and not judged. The other two composite nothing,
            // so each pixel is one Blender pixel through the texture path.
            guard name != "oracle-glow" else {
                let nothing = try PixelImage(width: reference.width, height: reference.height, filledWith: .clear)
                #expect(!drawn.image.isOpaque && drawn.image != nothing)
                continue
            }
            let outcome = try GoldenCheck.check(drawn.image, against: reference, tier: .nearExact(.catalogue), name: "E-CORPUS-3 \(name)", artifactDirectory: directory)
            #expect(outcome.passed, "\(name): \(outcome.summary)")
        }
        #expect(instances == [3, 2, 3])
    }

    @Test(.requiresGPU) func `E-CORPUS-3 control the two buildings swapped do not match the reference`() async throws {
        let reference = try #require(try Self.references.get()["oracle-buildings"])
        var view = try Self.scene("oracle-buildings")
        view.frame.quads.swapAt(0, 1)
        let (first, second) = (view.frame.quads[0].rect, view.frame.quads[1].rect)
        view.frame.quads[0].rect = second
        view.frame.quads[1].rect = first
        // Still the scene: the two quads in their places, each with the other's texture.
        #expect(Self.textures(of: view.frame) == ["bakery", "windmill"] && view.frame.quads.map(\.rect.x) == [0, 512])
        let drawn = try await Self.render(view)
        let outcome = try GoldenCheck.control(drawn.image, against: reference, tier: .nearExact(.catalogue), breaking: "the two buildings exchanged")
        #expect(outcome.passed, "\(outcome.summary)")
    }
}
#endif
