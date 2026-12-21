import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// The tool installs every texture a scene file's frame names, the tiles' and the layers' too (E-RPT-14, HE-167).
@Suite struct ReportToolTextureTests {
    typealias Ran = ReportToolTests.Ran

    /// The corpus page `tiles/flat/<number>`.
    static func page(_ number: Int) -> TextureID {
        TextureID(HarnessScene.tilesFlatPage(number))
    }

    /// The page sizes the corpus holds, by name.
    static func corpusWidths() throws -> [String: Int] {
        var widths = [String: Int]()
        for entry in try HarnessScene.catalogue().flatMap(\.textures) {
            widths[entry.name] = entry.image.width
        }
        return widths
    }

    /// A frame on `tiles-flat`'s projection: loose `tile:0` at (0, 0) whose ground is page 0; loose `tile:1` at
    /// (1, 1), raised one level, a colour ground in a crossfade to page 1 with page 2 as its overlay and page 3 as
    /// its cliff; and one ground layer whose one tile at (2, 2) is page 4. Five textures, all the corpus's, none
    /// named by a quad or a sprite.
    static func fiveTextures() throws -> (frame: FrameDescription, target: RenderTarget) {
        let parts = try HarnessScene.tilesFlatParts()
        let layer = TileLayer(bounds: GridBounds(i: 0...3, j: 0...3))
        try layer.edit(setting: [Tile(at: LatticePoint(i: 2, j: 2), fill: .texture(page(4)))])
        let tiles = [
            Tile(at: LatticePoint(i: 0, j: 0), fill: .texture(page(0))),
            Tile(
                at: LatticePoint(i: 1, j: 1), fill: .color(.white), crossfade: Tile.Crossfade(to: .texture(page(1)), progress: 0.5),
                overlay: .texture(page(2)), level: 1, cliff: .texture(page(3))),
        ]
        let frame = FrameDescription(
            clearColor: HarnessScene.tilesGround, projection: parts.lattice, tiles: tiles, tileLayers: [layer.snapshot()])
        return (frame, parts.target)
    }

    /// Every texture the report's draws sample, with the width of the page each samples.
    static func sampled(_ report: FrameReport) -> [String: Set<Int>] {
        var sampled = [String: Set<Int>]()
        for drawable in report.intended.drawables {
            for layer in drawable.layers {
                if let texture = layer.draw?.texture {
                    sampled[texture.name, default: []].insert(texture.pageWidth)
                }
            }
        }
        return sampled
    }

    /// The report a `report` or `render` run answered with or wrote.
    static func report(of ran: Ran) throws -> FrameReport {
        try FrameReport(data: Data(SceneJSON.object(Ran.object(ran.result["report"])).written()))
    }

    static let five = (0..<5).map { page($0).name }

    // MARK: E-RPT-14

    @Test(.requiresGPU) func `E-RPT-14 render of a scene file installs the five textures its tiles name`() async throws {
        let (frame, target) = try Self.fiveTextures()
        let scene = try ReportToolTests.sceneFile(frame, target: target, in: "five-render")
        let out = scene.deletingLastPathComponent().appendingPathComponent("out")
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        let ran = try await ReportToolTests.run(
            ["render", "--scene", scene.path, "--out", out.path], gpu: HarnessGPU.current, renderer: renderer)
        #expect(ran.code == 0, "\(ran.message)")
        #expect(ran.outputs.map(\.file) == ["scene-main.png", "scene-main.ids.png", "scene-main.report.json"])
        let report = try FrameReport(data: try Data(contentsOf: out.appendingPathComponent("scene-main.report.json")))
        let widths = try Self.corpusWidths()
        let sampled = Self.sampled(report)
        #expect(Set(sampled.keys) == Set(Self.five))
        for name in Self.five {
            #expect(sampled[name] == [widths[name] ?? -1], "\(name)")
        }
        #expect(report.intended.drawables.allSatisfy { $0.layers.allSatisfy { $0.substitute == nil } })
        let visible = Dictionary(uniqueKeysWithValues: (report.observed?.drawables ?? []).map { ($0.id, $0.visiblePixels) })
        for id in ["tile:0", "tile:1", "layer:0:2,2"] {
            #expect((visible[id] ?? 0) > 0, "\(id)")
        }
    }

    @Test func `E-RPT-14 report of the scene file without a device installs the five textures`() async throws {
        let (frame, target) = try Self.fiveTextures()
        let scene = try ReportToolTests.sceneFile(frame, target: target, in: "five-report")
        let ran = try await ReportToolTests.run(["report", "--scene", scene.path])
        #expect(ran.code == 0, "\(ran.message)")
        let report = try Self.report(of: ran)
        let widths = try Self.corpusWidths()
        let sampled = Self.sampled(report)
        #expect(Set(sampled.keys) == Set(Self.five))
        for name in Self.five {
            #expect(sampled[name] == [widths[name] ?? -1], "\(name)")
        }
        #expect(report.intended.drawables.allSatisfy { $0.layers.allSatisfy { $0.substitute == nil } })
        #expect(report.intended.drawables.map(\.id) == ["layer:0:2,2", "tile:0", "tile:1"])
    }

    @Test func `E-RPT-14 a tile texture nobody holds still fails with missingTexture`() async throws {
        let parts = try HarnessScene.tilesFlatParts()
        let loose = FrameDescription(projection: parts.lattice, tiles: [Tile(at: LatticePoint(i: 0, j: 0), fill: .texture("nowhere"))])
        let layer = TileLayer(bounds: GridBounds(i: 0...3, j: 0...3))
        // A cliff draws only on a raised tile; at level 0 the engine would never ask for it.
        try layer.edit(setting: [Tile(at: LatticePoint(i: 1, j: 0), fill: .color(.red), level: 1, cliff: .texture("nowhere"))])
        let layered = FrameDescription(projection: parts.lattice, tileLayers: [layer.snapshot()])
        for (name, frame) in [("loose", loose), ("layered", layered)] {
            let scene = try ReportToolTests.sceneFile(frame, target: parts.target, in: "nowhere-\(name)")
            let ran = try await ReportToolTests.run(["report", "--scene", scene.path])
            #expect(ran.code == 1 && ran.errorCode == "engine" && ran.message == "missing texture 'nowhere'", "\(name): \(ran.message)")
            let textures = scene.deletingLastPathComponent().appendingPathComponent("textures")
            try FileManager.default.createDirectory(at: textures, withIntermediateDirectories: true)
            let directory = try await ReportToolTests.run(["report", "--scene", scene.path, "--textures", textures.path])
            #expect(directory.code == 1 && directory.message == "missing texture 'nowhere'", "\(name): \(directory.message)")
        }
    }

    @Test(.requiresGPU) func `E-RPT-14 a render of a tile texture nobody holds fails and writes nothing`() async throws {
        let parts = try HarnessScene.tilesFlatParts()
        let frame = FrameDescription(projection: parts.lattice, tiles: [Tile(at: LatticePoint(i: 0, j: 0), fill: .texture("nowhere"))])
        let scene = try ReportToolTests.sceneFile(frame, target: parts.target, in: "nowhere-render")
        let out = scene.deletingLastPathComponent().appendingPathComponent("out")
        let ran = try await ReportToolTests.run(["render", "--scene", scene.path, "--out", out.path], gpu: HarnessGPU.current)
        #expect(ran.code == 1 && ran.errorCode == "engine" && ran.message == "missing texture 'nowhere'" && ran.outputs.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    @Test func `E-RPT-14 control a walk that skips the tiles leaves the first tile's texture missing`() async throws {
        let (frame, target) = try Self.fiveTextures()
        let scene = try ReportToolTests.sceneFile(frame, target: target, in: "five-control")
        var loaded = try HarnessTool.fileScene(scene.path, try ToolArguments(["report", "--scene", scene.path]))
        #expect(Set(loaded.images.map(\.0.name)) == Set(Self.five))
        // The walk as it was: the quads' fills and the sprites' layers and inserts. This frame has none of them.
        var named = Set(frame.quads.map(\.fill))
        for sprite in frame.sprites {
            for element in sprite.stack {
                if case .layer(let layer) = element { named.insert(layer.fill) }
            }
            for insert in sprite.inserts { named.insert(insert.layer.fill) }
        }
        loaded.images = loaded.images.filter { named.contains(.texture($0.0)) }
        #expect(loaded.images.isEmpty)
        let library = TextureLibrary.described()
        try await HarnessTool.fill(library, loaded)
        #expect(throws: EngineError.missingTexture("tiles/flat/0")) {
            _ = try DrawList(frame: loaded.frame, target: target, textures: library)
        }
    }

    @Test func `E-RPT-14 an overlay layer's palette texture and a container from the directory are installed`() async throws {
        let parts = try HarnessScene.tilesFlatParts()
        let overlay = TileLayer(bounds: GridBounds(i: 0...3, j: 0...3))
        try overlay.edit(setting: [Tile(at: LatticePoint(i: 3, j: 0), fill: .texture("only/here"))])
        let frame = FrameDescription(
            projection: parts.lattice, tiles: [Tile(at: LatticePoint(i: 0, j: 0), fill: .texture(Self.page(0)))],
            overlayLayers: [overlay.snapshot()])
        let scene = try ReportToolTests.sceneFile(frame, target: parts.target, in: "overlay-directory")
        let textures = scene.deletingLastPathComponent().appendingPathComponent("textures")
        try FileManager.default.createDirectory(at: textures.appendingPathComponent("only"), withIntermediateDirectories: true)
        try TextureFixtures.neighbourAtlas().write(to: textures.appendingPathComponent("only/here.ktx2"))
        // Without the directory nobody holds it.
        let corpus = try await ReportToolTests.run(["report", "--scene", scene.path])
        #expect(corpus.code == 1 && corpus.message == "missing texture 'only/here'", "\(corpus.message)")
        let ran = try await ReportToolTests.run(["report", "--scene", scene.path, "--textures", textures.path])
        #expect(ran.code == 0, "\(ran.message)")
        let sampled = Self.sampled(try Self.report(of: ran))
        #expect(sampled == ["only/here": [64], Self.page(0).name: [try Self.corpusWidths()[Self.page(0).name] ?? -1]])
    }

    @Test func `E-RPT-14 a texture named many times is loaded once`() async throws {
        let parts = try HarnessScene.tilesFlatParts()
        let layer = TileLayer(bounds: GridBounds(i: 0...3, j: 0...3))
        try layer.edit(setting: [
            Tile(at: LatticePoint(i: 2, j: 2), fill: .texture(Self.page(0))),
            Tile(at: LatticePoint(i: 3, j: 2), fill: .texture(Self.page(1)), overlay: .texture(Self.page(0))),
        ])
        let highlight = TileLayer(bounds: GridBounds(i: 0...3, j: 0...3))
        try highlight.edit(setting: [Tile(at: LatticePoint(i: 0, j: 3), fill: .texture(Self.page(1)))])
        let frame = FrameDescription(
            quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: Self.page(0))], projection: parts.lattice,
            tiles: [
                Tile(at: LatticePoint(i: 0, j: 0), fill: .texture(Self.page(0)), level: 1, cliff: .texture(Self.page(0))),
                Tile(at: LatticePoint(i: 1, j: 0), fill: .region(Self.page(1), "whole", .nearest)),
            ],
            tileLayers: [layer.snapshot()], overlayLayers: [highlight.snapshot()])
        let scene = try ReportToolTests.sceneFile(frame, target: parts.target, in: "named-twice")
        let loaded = try HarnessTool.fileScene(scene.path, try ToolArguments(["report", "--scene", scene.path]))
        #expect(loaded.images.map(\.0.name) == [Self.page(0).name, Self.page(1).name])
        #expect(loaded.containers.isEmpty)
    }
}
