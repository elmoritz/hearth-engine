import Foundation

@testable import HearthEngine
@testable import HearthHarness

extension ReportFixtures {
    /// A machine without a Metal device, as the harness sees one.
    static let noGPU = HarnessGPU.probe(environment: [HarnessGPU.noGPUVariable: "1"])

    /// The intended half of `frame` against `library`, with no device.
    static func report(
        _ frame: FrameDescription, options: RenderOptions = RenderOptions(), target: RenderTarget = target,
        time: Double? = nil, _ library: TextureLibrary
    ) throws -> FrameReport {
        let list = try DrawList(frame: frame, target: target, options: options, textures: library)
        // A frame with a substitute or a NaN is still described; its scene hash is of what can be written.
        let scene = FrameReport.Scene(name: "fixture", view: "main", source: .catalogue, time: time, target: target, sha256: "0")
        return FrameReport(scene: scene, intended: IntendedReport(list, target: target))
    }

    /// The frame of a catalogue scene as the tool holds it: described with no device, drawn with one. `renderer`
    /// is a capturing renderer the test warmed once, for a test that draws more than one frame.
    static func catalogue(
        _ name: String, time: Double, gpu: HarnessGPU.Availability = noGPU, renderer: OffscreenRenderer? = nil
    ) async throws -> HarnessTool.Frame {
        let arguments = try ToolArguments(["report", "--catalogue", name, "--time", "\(time)"])
        let device = HarnessTool.Device(gpu: gpu, renderer: renderer)
        return try await HarnessTool.frame(try HarnessTool.scene(arguments), device, needsGPU: false, stem: name)
    }

    /// An id image drawn on the CPU: every surface quad of every drawable, in draw order, the later on top.
    static func idImage(_ intended: IntendedReport, target: RenderTarget = target) throws -> PixelImage {
        var image = try PixelImage(width: target.width, height: target.height, filledWith: .clear)
        for drawable in intended.drawables {
            let quads = drawable.layers.compactMap { $0.kind == .glow ? nil : $0.draw?.quad }
            guard let color = IDColor.color(of: drawable.mapId) else { continue }
            for quad in quads {
                // Only the pixels the quad's box can reach: the suite draws thousands of these.
                let xs = quad.map(\.x)
                let ys = quad.map(\.y)
                let columns = ObservedReport.clipped(xs.min() ?? 0, xs.max() ?? 0, limit: target.width)
                for y in ObservedReport.clipped(ys.min() ?? 0, ys.max() ?? 0, limit: target.height) {
                    for x in columns where QuadGeometry.contains(quad, x: Float(x) + 0.5, y: Float(y) + 0.5) {
                        image.set(x: x, y: y, to: color)
                    }
                }
            }
        }
        return image
    }

    /// `report` with an observed half measured from a CPU-drawn id image and a flat picture.
    static func observed(_ report: FrameReport) throws -> FrameReport {
        var measured = report
        let target = report.scene.target
        measured.observed = try ObservedReport.measure(
            scene: report.scene, intended: report.intended, idImage: try idImage(report.intended, target: target),
            image: try PixelImage(width: target.width, height: target.height, filledWith: clear), gpu: "cpu",
            counters: ObservedReport.Counters(GPUCounters()), files: files("fixture"))
        return measured
    }

    /// The two file entries of a measurement nobody stores: named, and hashed as nothing.
    static func files(_ stem: String) -> (image: ObservedReport.File, idMap: ObservedReport.File) {
        (ObservedReport.File(file: "\(stem).png", sha256: "0"), ObservedReport.File(file: "\(stem).ids.png", sha256: "0"))
    }

    /// `json` with the value at `path` replaced by what `change` makes of it; nil removes a member. A path
    /// element is a key, or an index into an array.
    static func edit(_ json: SceneJSON, _ path: ArraySlice<String>, _ change: (SceneJSON?) -> SceneJSON?) -> SceneJSON {
        guard let head = path.first else { return change(json) ?? .null }
        switch json {
        case .object(var members):
            if path.count == 1 {
                members[head] = change(members[head])
            } else if let member = members[head] {
                members[head] = edit(member, path.dropFirst(), change)
            }
            return .object(members)
        case .array(var elements):
            if let index = Int(head), elements.indices.contains(index) {
                elements[index] = edit(elements[index], path.dropFirst(), change)
            }
            return .array(elements)
        default:
            return json
        }
    }

    /// The bytes of a document with one value changed.
    static func edited(_ document: Data, _ path: String, _ change: (SceneJSON?) -> SceneJSON?) throws -> Data {
        let json = try SceneJSON.parse([UInt8](document))
        return Data(edit(json, ArraySlice(path.split(separator: "/").map(String.init)), change).written())
    }

    /// A report of version 4 written as one of `version`, 1 to 3: the keys version 4 added (`scene.camera`,
    /// `intended.tileLayers` and `overlayLayers`, each drawable's `hit` and `space`) removed and the version
    /// changed. What an earlier version cannot hold besides (a layer tile, a grid point in version 1) stays, for
    /// the reader to refuse.
    static func downgraded(_ document: Data, to version: Int) throws -> Data {
        guard case .object(var root) = try SceneJSON.parse([UInt8](document)), case .object(var scene)? = root["scene"],
            case .object(var intended)? = root["intended"], case .array(let drawables)? = intended["drawables"]
        else { throw HarnessError.invalidReport(path: "file", reason: "not a report") }
        scene["camera"] = nil
        intended["tileLayers"] = nil
        intended["overlayLayers"] = nil
        intended["drawables"] = .array(drawables.map { drawable in
            guard case .object(var members) = drawable else { return drawable }
            members["hit"] = nil
            members["space"] = nil
            return .object(members)
        })
        root["scene"] = .object(scene)
        root["intended"] = .object(intended)
        root["version"] = .int(version)
        return Data(SceneJSON.object(root).written())
    }

    /// A fresh directory for one test.
    static func directory(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hearth-report-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// The textures and the seeded frames of the draw-list and frame-report tests (E-RPT).
enum ReportFixtures {
    static let target = RenderTarget(width: 96, height: 64)
    static let clear = RGBA8(24, 32, 56)

    /// `a`: 16x16, opaque. `soft`: 8x8, an opaque square inside a transparent margin of 2. `sheet`: 32x16, four
    /// columns and two rows of 8x8 cells.
    static func images() throws -> [(TextureID, PixelImage)] {
        [
            ("a", try SyntheticCorpus.flat(RGBA8(200, 120, 40), width: 16, height: 16)),
            ("soft", try TextureFixtures.premultiplied(try TextureFixtures.square(size: 8, margin: 2, color: .green))),
            ("sheet", try SyntheticCorpus.numberedSheet(columns: 4, rows: 2, cellWidth: 8, cellHeight: 8)),
        ]
    }

    /// `atlas`: 64x64 with regions `green`, `unaligned` and `page`. `trimmed`: the trimmed sheet, regions
    /// `cell0`...`cell7`.
    static func containers() throws -> [(TextureID, Data)] {
        [("atlas", try TextureFixtures.neighbourAtlas()), ("trimmed", try TextureFixtures.sheet().trimmed)]
    }

    /// Fills `library` with the fixtures, and with `pending`: an id that is known and not resident.
    static func fill(_ library: TextureLibrary) async throws {
        for (id, image) in try images() {
            try library.install(id, image: image)
        }
        for (id, data) in try containers() {
            _ = try await library.load(id, from: .bytes(data))
        }
        _ = try? await library.load("pending", from: .bytes(Data()))
    }

    /// A library with no device holding the fixtures.
    static func library() async throws -> TextureLibrary {
        let library = TextureLibrary.described()
        try await fill(library)
        return library
    }

    /// A frame nothing refuses, with every kind of fill, pose, mode and outcome in it, and the options it is
    /// planned with.
    static func frame(_ rng: inout SplitMix64) -> (FrameDescription, RenderOptions) {
        func int(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &rng) }
        func float(_ range: ClosedRange<Float>) -> Float { Float(int(Int(range.lowerBound * 4)...Int(range.upperBound * 4))) / 4 }
        func color() -> RGBA8 { RGBA8(UInt8(int(0...255)), UInt8(int(0...255)), UInt8(int(0...255))) }
        func rect() -> PixelRect {
            PixelRect(x: float(-8...88), y: float(-8...56), width: int(0...7) == 0 ? 0 : float(1...40), height: float(1...40))
        }
        func fill() -> Quad.Fill {
            switch int(0...8) {
            case 0: .texture("a")
            case 1: .texture("soft")
            case 2: .texture("pending")
            case 3: .texture("nowhere")
            case 4: .region("atlas", "green", int(0...1) == 0 ? .linear : .nearest)
            case 5: .region("atlas", "nowhere", .linear)
            case 6: .region("trimmed", "cell\(int(0...7))", .linear)
            default: .color(color())
            }
        }
        func layer() -> SpriteLayer {
            let pose: SpriteLayer.Pose
            var content = fill()
            switch int(0...3) {
            case 0: pose = .turned(degrees: float(-180...180), pivot: CanvasPoint(x: float(0...16), y: float(0...16)))
            case 1:
                pose = .cell(column: int(0...3), count: 4, row: int(0...1), rows: 2)
                content = int(0...2) == 0 ? .color(color()) : .texture("sheet")
            default: pose = .rest
            }
            return SpriteLayer(
                fill: content, kind: int(0...3) == 0 ? .glow : .surface, intensity: [0, 0.5, 1, 1][int(0...3)], pose: pose)
        }
        var quads = [Quad]()
        let opaque = int(0...3)
        for index in 0..<int(0...5) {
            quads.append(Quad(rect: rect(), fill: fill(), blend: index < opaque ? .opaque : .premultipliedOver))
        }
        var sprites = [Sprite]()
        for index in 0..<int(0...6) {
            let mode: Sprite.FillMode =
                switch int(0...3) {
                case 0: .silhouette(color())
                case 1: .desaturated(amount: 0.5, dim: 0.25)
                default: .plain
                }
            sprites.append(Sprite(
                rect: rect(), layers: (0..<int(1...3)).map { _ in layer() }, tint: color(), alpha: [0, 0.5, 1, 1][int(0...3)],
                mode: mode, canvas: int(0...3) == 0 ? CanvasSize(width: 16, height: 16) : nil,
                mirrorAxis: int(0...3) == 0 ? float(0...16) : nil,
                order: int(0...1) == 0 ? nil : SpriteOrder(band: int(0...2), depth: float(0...8), id: index)))
        }
        let options = RenderOptions(
            missingTexture: .fallback, nonResident: int(0...1) == 0 ? .drawNothing : .placeholder(color()))
        return (FrameDescription(clearColor: clear, quads: quads, sprites: sprites), options)
    }
}
