import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// The frame report as a value: its schema, its reader and writer, its determinism, and the intended half with no
/// device (E-RPT-1, -2, -3).
@Suite struct ReportModelTests {
    static let times: [Double] = [0, 0.5, 7.25]

    static func schema() throws -> SceneJSON {
        try ReportSchema.parse(try ReportSchema.data())
    }

    /// A report with everything in it: sprites and quads, a substitute, an absent layer, and an observed half
    /// with a probe, a region and a difference.
    static func full() async throws -> FrameReport {
        let library = try await ReportFixtures.library()
        let options = RenderOptions(missingTexture: .fallback, nonResident: .placeholder(.blue))
        let frame = FrameDescription(clearColor: ReportFixtures.clear, quads: [
            Quad(x: 2, y: 2, width: 20, height: 20, texture: "a"),
            Quad(x: 30, y: 2, width: 8, height: 8, texture: "pending", blend: .premultipliedOver),
        ], sprites: [
            Sprite(
                rect: PixelRect(x: 10.5, y: 10.25, width: 16, height: 16),
                stack: [.layer(SpriteLayer(fill: .region("atlas", "green", .linear))), .slot("top")],
                inserts: [Sprite.Insert(slot: "top", layer: SpriteLayer(fill: .color(.red), kind: .glow, intensity: 0.5))],
                tint: RGBA8(200, 100, 50), alpha: 0.75, mode: .desaturated(amount: 0.5, dim: 0.25),
                canvas: CanvasSize(width: 32, height: 32), mirrorAxis: 4, order: SpriteOrder(band: 3, depth: 1.5, id: 9, part: 2)),
            Sprite(
                rect: PixelRect(x: 40, y: 20, width: 8, height: 8),
                layers: [
                    SpriteLayer(fill: .texture("sheet"), pose: .cell(column: 1, count: 4, row: 1, rows: 2)),
                    SpriteLayer(fill: .texture("soft"), intensity: 0, pose: .turned(degrees: 30, pivot: CanvasPoint(x: 1, y: 2))),
                ], mode: .silhouette(.green), order: SpriteOrder(band: 3, depth: 2, id: 10)),
        ])
        var report = try ReportFixtures.observed(try ReportFixtures.report(frame, options: options, time: 0.1, library))
        // The pictures are small: what a probe, a region and a difference hold does not depend on their size.
        let image = try PixelImage(width: 8, height: 8, filledWith: .red)
        var other = image
        other.set(x: 3, y: 4, to: RGBA8(200, 0, 0))
        report.observed?.probes = [try ObservedReport.probe(x: 3, y: 3, image: image, idImage: try ReportFixtures.idImage(report.intended), intended: report.intended)]
        report.observed?.regions = [try ObservedReport.region(x: 0, y: 0, width: 4, height: 6, image: other)]
        report.observed?.difference = try ImageDifference.compare(other, image, tier: .near)
        return report
    }

    /// `full()`, made once: several tests start from it.
    static let shared = Task { try await full() }

    // MARK: E-RPT-1

    @Test func `E-RPT-1 every report of the catalogue scenes validates against the published schema`() async throws {
        let schema = try Self.schema()
        for scene in try HarnessScene.catalogue() {
            for time in Self.times {
                let report = try await ReportFixtures.catalogue(scene.name, time: time).report
                #expect(report.observed == nil && report.scene.time == time && report.scene.name == scene.name)
                let frame = scene.frame(EngineTime(seconds: time))
                // Every loose drawable, and every tile of a layer the engine walked (HE-146).
                let listed = (report.intended.tileLayers + report.intended.overlayLayers).reduce(0) { $0 + $1.listed }
                #expect(report.intended.tileLayers.count == frame.tileLayers.count && report.intended.overlayLayers.count == frame.overlayLayers.count)
                #expect(report.intended.drawables.count == frame.tiles.count + frame.quads.count + frame.sprites.count + frame.bars.count + listed)
                try ReportSchema.validate(try report.encoded(), as: .report, schema: schema)
                try ReportSchema.validate(try ReportFixtures.observed(report).encoded(), as: .report, schema: schema)
            }
        }
        // The public entry reads the bundled schema itself.
        try ReportSchema.validate(try await Self.shared.value.encoded())
    }

    @Test func `E-RPT-1 a report encodes decodes and encodes to the same bytes`() async throws {
        let report = try await Self.shared.value
        let bytes = try report.encoded()
        let decoded = try FrameReport(data: bytes)
        #expect(decoded == report)
        #expect(try decoded.encoded() == bytes)
        #expect(bytes.last == 0x0A && bytes.starts(with: Array("{\n  \"format\": \"hearth.frame-report\"".utf8)))
        // Each part of the fixture is there to be carried.
        let sprite = decoded.intended.drawables[2]
        #expect(sprite.id == "sprite:0" && sprite.mapId == 3 && sprite.order == SpriteOrder(band: 3, depth: 1.5, id: 9, part: 2))
        #expect(sprite.canvas == CanvasSize(width: 32, height: 32) && sprite.mirrorAxis == 4 && sprite.alpha == 0.75)
        #expect(sprite.tint == RGBA8(200, 100, 50) && sprite.mode == .desaturated(amount: 0.5, dim: 0.25))
        #expect(sprite.layers.map(\.kind) == [.surface, .glow] && sprite.layers[1].intensity == 0.5)
        #expect(decoded.intended.drawables[1].layers[0].substitute == .placeholder)
        #expect(decoded.intended.drawables[1].layers[0].draw?.color == .blue)
        #expect(decoded.intended.drawables[3].layers[1].reason == .faded && decoded.intended.drawables[3].layers[1].draw == nil)
        #expect(decoded.intended.drawables[3].layers[0].pose == .cell(column: 1, count: 4, row: 1, rows: 2))
        #expect(decoded.intended.drawables[3].layers[1].pose == .turned(degrees: 30, pivot: CanvasPoint(x: 1, y: 2)))
        #expect(decoded.intended.drawables[0].layers[0].draw?.texture == IntendedReport.Texture(name: "a", x: 0, y: 0, width: 16, height: 16, pageWidth: 16, pageHeight: 16))
        #expect(decoded.intended.batches.count == decoded.intended.sceneDraws && decoded.intended.sceneDraws >= 2)
        #expect(decoded.observed?.probes.count == 1 && decoded.observed?.regions.count == 1)
        #expect(decoded.observed?.difference?.regions == [ImageDifference.Region(box: PixelBox(minX: 3, minY: 4, maxX: 3, maxY: 4), pixels: 1, maximumDelta: 55)])
        #expect(decoded.observed?.regions[0].uniform == false && decoded.observed?.regions[0].min == RGBA8(200, 0, 0))
        #expect(decoded.observed?.regions[0].pixels == 24 && decoded.observed?.probes[0].color == .red)
        #expect(decoded.observed?.gpu == "cpu" && decoded.observed?.image.file == "fixture.png" && decoded.observed?.idMap.file == "fixture.ids.png")
    }

    @Test func `E-RPT-1 the schema file names the version the writer writes`() throws {
        guard case .object(let schema) = try Self.schema(), case .object(let properties)? = schema["properties"] else {
            Issue.record("the schema is not an object with properties")
            return
        }
        #expect(properties["version"] == .object(["const": .int(FrameReport.version)]))
        #expect(properties["format"] == .object(["const": .string(FrameReport.format)]))
        guard case .string(let id)? = schema["$id"] else {
            Issue.record("the schema has no $id")
            return
        }
        #expect(id.hasSuffix("frame-report-\(FrameReport.version)"))
        #expect(FrameReport.version == 4 && FrameReport.supportedVersions == 1...4 && FrameReport.format == "hearth.frame-report")
        // The published copy is the one in the target: the docs point at it and hold none.
        let page = try Repo.read("docs/schema/frame-report.md")
        for version in FrameReport.supportedVersions {
            #expect(page.contains("Sources/HearthHarness/Report/frame-report-\(version).schema.json"), "version \(version)")
        }
        #expect(page.contains("`hearth.frame-report`, version \(FrameReport.version) "))
    }

    @Test func `E-RPT-1 version 2 is published and version 1 still reads`() async throws {
        // One schema file per version the reader reads, each naming its version.
        for version in FrameReport.supportedVersions {
            guard case .object(let top) = try ReportSchema.parse(try ReportSchema.data(version: version)),
                case .object(let properties)? = top["properties"], case .string(let id)? = top["$id"]
            else {
                Issue.record("the schema of version \(version) is not an object with properties and an $id")
                continue
            }
            #expect(properties["version"] == .object(["const": .int(version)]) && id.hasSuffix("frame-report-\(version)"))
        }
        #expect(try ReportSchema.data() == (try ReportSchema.data(version: 4)))
        #expect(try ReportSchema.data(version: 1) != (try ReportSchema.data(version: 2)))
        #expect(try ReportSchema.data(version: 2) != (try ReportSchema.data(version: 3)))
        #expect(try ReportSchema.data(version: 3) != (try ReportSchema.data(version: 4)))
        for version in [0, 5, -1, Int.max] {
            #expect(throws: HarnessError.unsupportedReportVersion(version)) { try ReportSchema.data(version: version) }
        }
        let first = try ReportSchema.parse(try ReportSchema.data(version: 1)), second = try Self.schema()
        func refusal(_ document: Data, _ schema: SceneJSON) -> String? {
            do {
                try ReportSchema.validate(document, as: .report, schema: schema)
                return nil
            } catch HarnessError.invalidReport(let path, let reason) {
                return "\(path): \(reason)"
            } catch {
                return "\(error)"
            }
        }
        func unread(_ document: Data) -> String? {
            do {
                _ = try FrameReport(data: document)
                return nil
            } catch HarnessError.invalidReport(let path, let reason) {
                return "\(path): \(reason)"
            } catch {
                return "\(error)"
            }
        }
        // The fixture holds nothing of versions 2 to 4: without version 4's keys and under version 1's number it
        // is a version 1 report.
        let report = try await Self.shared.value
        let bytes = try report.encoded()
        let old = try ReportFixtures.downgraded(bytes, to: 1)
        #expect(refusal(old, first) == nil && refusal(bytes, second) == nil)
        // Each schema refuses the other's: version 4's keys are missing from the one, unknown to the other.
        #expect(refusal(old, second) == "intended.drawables[0].hit: missing" && refusal(bytes, first) == "intended.overlayLayers: unknown key")
        #expect(refusal(try ReportFixtures.edited(bytes, "version") { _ in .int(1) }, second) == "version: not the value required")
        // It reads as the same report, and is written back as the current version.
        #expect(try FrameReport(data: old) == report)
        #expect(try FrameReport(data: old).encoded() == bytes)
        // What only version 2 holds is refused in version 1, by the reader and by its schema.
        let drawable = "intended/drawables/2", place = "intended.drawables[2]"
        let point = SceneJSON.object(["h": .int(1), "i": .number("2.5"), "j": .int(-3)])
        let oldOnGrid = try ReportFixtures.edited(old, "\(drawable)/grid") { _ in point }
        #expect(unread(oldOnGrid) == "\(place).grid: expected null in version 1" && refusal(oldOnGrid, first) == "\(place).grid: expected null")
        let oldNoDepth = try ReportFixtures.edited(old, "\(drawable)/order/depth") { _ in .null }
        #expect(unread(oldNoDepth) == "\(place).order.depth: expected a number" && refusal(oldNoDepth, first) == "\(place).order.depth: expected number")
        // In version 2 both are read, validate and are written back as they were.
        let onGrid = try ReportFixtures.edited(bytes, "\(drawable)/grid") { _ in point }
        #expect(refusal(onGrid, second) == nil)
        #expect(try FrameReport(data: onGrid).intended.drawables[2].grid == GridPoint(i: 2.5, j: -3, h: 1))
        #expect(try FrameReport(data: onGrid).encoded() == onGrid)
        let noDepth = try ReportFixtures.edited(bytes, "\(drawable)/order/depth") { _ in .null }
        #expect(refusal(noDepth, second) == nil)
        #expect(try FrameReport(data: noDepth).intended.drawables[2].order == SpriteOrder(band: 3, id: 9, part: 2))
        #expect(try FrameReport(data: noDepth).encoded() == noDepth)
        #expect(report.intended.drawables.allSatisfy { $0.grid == nil })
        // A grid point is three numbers by key, in the reader and in the schema.
        func grid(_ value: SceneJSON) throws -> Data {
            try ReportFixtures.edited(bytes, "\(drawable)/grid") { _ in value }
        }
        for key in ["h", "i", "j"] {
            var members: [String: SceneJSON] = ["h": .int(1), "i": .int(2), "j": .int(3)]
            members[key] = nil
            #expect(unread(try grid(.object(members))) == "\(place).grid.\(key): missing")
            #expect(refusal(try grid(.object(members)), second) == "\(place).grid.\(key): missing")
            members[key] = .string("1")
            #expect(unread(try grid(.object(members))) == "\(place).grid.\(key): expected a number")
            #expect(refusal(try grid(.object(members)), second) == "\(place).grid.\(key): expected number")
        }
        let extra = SceneJSON.object(["h": .int(1), "i": .int(2), "j": .int(3), "k": .int(4)])
        #expect(unread(try grid(extra)) == "\(place).grid.k: unknown key")
        #expect(refusal(try grid(extra), second) == "\(place).grid.k: unknown key")
        #expect(unread(try grid(.array([]))) == "\(place).grid: expected an object")
        #expect(refusal(try grid(.array([])), second) == "\(place).grid: expected one of object, null")
        #expect(unread(try grid(.object(["h": .int(1), "i": .number("1e999"), "j": .int(3)]))) == "\(place).grid.i: 1e999 is not a finite Double")
    }

    /// A frame of two sprites on a grid, the first with a sort box, and its report.
    static func boxedReport() async throws -> (report: FrameReport, box: SortBox) {
        let box = SortBox(min: GridPoint(i: -0.25, j: 0, h: 0), max: GridPoint(i: 1, j: 2.5, h: 3))
        let layers = [SpriteLayer(fill: .color(.red))]
        let rect = PixelRect(x: -4, y: -8, width: 8, height: 8)
        let frame = FrameDescription(
            sprites: [
                Sprite(rect: rect, layers: layers, order: SpriteOrder(id: 1), grid: GridPoint(i: 1, j: 1), box: box),
                Sprite(rect: rect, layers: layers, order: SpriteOrder(id: 2), grid: GridPoint(i: 2, j: 2)),
            ],
            projection: try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 48, y: 16)))
        return (try ReportFixtures.report(frame, try await ReportFixtures.library()), box)
    }

    @Test func `E-RPT-3 a boxed sprite's report names its sort box and round-trips`() async throws {
        let (report, box) = try await Self.boxedReport()
        #expect(report.intended.drawables.map(\.id) == ["sprite:0", "sprite:1"])
        #expect(report.intended.drawables.map(\.sortBox) == [box, nil])
        let bytes = try report.encoded()
        try ReportSchema.validate(bytes, as: .report, schema: try Self.schema())
        #expect(try FrameReport(data: bytes) == report)
        #expect(try FrameReport(data: bytes).encoded() == bytes)
        // Spelled as the grid point is: two corners of three numbers by key, relative to the grid point.
        guard case .object(let root) = try SceneJSON.parse([UInt8](bytes)), case .object(let intended)? = root["intended"],
            case .array(let drawables)? = intended["drawables"], case .object(let first)? = drawables.first,
            case .object(let second)? = drawables.last
        else {
            Issue.record("not a report with two drawables")
            return
        }
        #expect(first["sortBox"] == .object([
            "max": .object(["h": .int(3), "i": .int(1), "j": .number("2.5")]),
            "min": .object(["h": .int(0), "i": .number("-0.25"), "j": .int(0)]),
        ]))
        #expect(second["sortBox"] == .null)
    }

    @Test func `E-RPT-1 a sort box in a version-2 report is refused`() async throws {
        let (report, _) = try await Self.boxedReport()
        let older = try ReportFixtures.downgraded(try report.encoded(), to: 2)
        #expect(throws: HarnessError.invalidReport(path: "intended.drawables[0].sortBox", reason: "expected null in version 2")) {
            try FrameReport(data: older)
        }
        #expect(throws: HarnessError.invalidReport(path: "intended.drawables[0].sortBox", reason: "expected null")) {
            try ReportSchema.validate(older, as: .report, schema: try ReportSchema.parse(try ReportSchema.data(version: 2)))
        }
    }

    @Test func `E-RPT-1 a version-2 report still reads`() async throws {
        let report = try await Self.shared.value
        let older = try ReportFixtures.downgraded(try report.encoded(), to: 2)
        try ReportSchema.validate(older, as: .report, schema: try ReportSchema.parse(try ReportSchema.data(version: 2)))
        let read = try FrameReport(data: older)
        #expect(read == report && read.intended.drawables.allSatisfy { $0.sortBox == nil })
        #expect(try read.encoded() == (try report.encoded()))
    }

    @Test func `E-RPT-1 an unknown version is rejected by the reader`() async throws {
        let bytes = try await Self.shared.value.encoded()
        for version in [0, 5, -1, 1_000_000] {
            let changed = try ReportFixtures.edited(bytes, "version") { _ in .int(version) }
            #expect(throws: HarnessError.unsupportedReportVersion(version)) { try FrameReport(data: changed) }
            // Whatever the body: a newer file is refused by its version, not by what this build cannot read of it.
            let garbage = Data("{\"format\": \"hearth.frame-report\", \"version\": \(version), \"anything\": [1, 2]}".utf8)
            #expect(throws: HarnessError.unsupportedReportVersion(version)) { try FrameReport(data: garbage) }
        }
        #expect(try FrameReport(data: try ReportFixtures.downgraded(bytes, to: 1)).scene.name == "fixture")
    }

    @Test func `E-RPT-1 the reader refuses what the format does not define`() async throws {
        let bytes = try await Self.shared.value.encoded()
        func refused(_ path: String, at place: String, _ reason: String, _ change: @escaping (SceneJSON?) -> SceneJSON?) throws {
            let changed = try ReportFixtures.edited(bytes, path, change)
            #expect(throws: HarnessError.invalidReport(path: place, reason: reason), "\(path)") { try FrameReport(data: changed) }
        }
        let drawable = "intended/drawables/2"
        try refused("format", at: "format", "expected \"hearth.frame-report\"") { _ in .string("hearth-scene") }
        try refused("format", at: "format", "missing") { _ in nil }
        try refused("format", at: "format", "expected a string") { _ in .int(1) }
        try refused("version", at: "version", "missing") { _ in nil }
        try refused("version", at: "version", "expected an integer, found 1.5") { _ in .number("1.5") }
        try refused("version", at: "version", "expected an integer") { _ in .string("1") }
        try refused("scene", at: "scene", "missing") { _ in nil }
        try refused("extra", at: "extra", "unknown key") { _ in .int(1) }
        try refused("scene/extra", at: "scene.extra", "unknown key") { _ in .null }
        try refused("scene/source", at: "scene.source", "unknown source \"disk\"") { _ in .string("disk") }
        try refused("scene/time", at: "scene.time", "expected a number") { _ in .string("0") }
        try refused("scene/target/format", at: "scene.target.format", "unknown pixel format \"rgb\"") { _ in .string("rgb") }
        try refused("observed", at: "observed", "expected an object") { _ in .array([]) }
        try refused("intended/sceneDraws", at: "intended.sceneDraws", "expected 2, one per batch") { _ in .int(7) }
        try refused("intended/batches/0/stage", at: "intended.batches[0].stage", "unknown stage \"final\"") { _ in .string("final") }
        try refused("intended/batches/0/blend", at: "intended.batches[0].blend", "unknown blend \"add\"") { _ in .string("add") }
        try refused("\(drawable)/mapId", at: "intended.drawables[2].mapId", "expected 3, the place in draw order plus 1") { _ in .int(0) }
        try refused("\(drawable)/mapId", at: "intended.drawables[2].mapId", "expected an integer, found 3.0") { _ in .number("3.0") }
        try refused("\(drawable)/id", at: "intended.drawables[2].id", "duplicate id \"quad:0\"") { _ in .string("quad:0") }
        try refused("\(drawable)/grid", at: "intended.drawables[2].grid", "expected an object") { _ in .int(1) }
        try refused("\(drawable)/sortBox", at: "intended.drawables[2].sortBox", "expected an object") { _ in .int(4) }
        try refused("\(drawable)/sortBox", at: "intended.drawables[2].sortBox.min", "missing") { _ in .object([:]) }
        try refused("\(drawable)/sortBox", at: "intended.drawables[2].sortBox.max", "missing") { _ in
            .object(["min": .object(["h": .int(0), "i": .int(0), "j": .int(0)])])
        }
        try refused("\(drawable)/sortBox", at: "intended.drawables[2].sortBox", "missing") { _ in nil }
        try refused("\(drawable)/order/depth", at: "intended.drawables[2].order.depth", "expected a number") { _ in .string("near") }
        try refused("\(drawable)/order/depth", at: "intended.drawables[2].order.depth", "missing") { _ in nil }
        try refused("\(drawable)/grid", at: "intended.drawables[2].grid", "missing") { _ in nil }
        try refused("\(drawable)/culled", at: "intended.drawables[2].culled", "disagrees with culledReason") { _ in .bool(true) }
        try refused("\(drawable)/culled", at: "intended.drawables[2].culled", "expected true or false") { _ in .string("no") }
        try refused("\(drawable)/culledReason", at: "intended.drawables[2].culledReason", "unknown culled reason \"hidden\"") { _ in .string("hidden") }
        try refused("\(drawable)/alpha", at: "intended.drawables[2].alpha", "expected a number") { _ in .null }
        try refused("\(drawable)/tint", at: "intended.drawables[2].tint", "expected 4 components, found 3") { _ in .array([.int(1), .int(2), .int(3)]) }
        try refused("\(drawable)/layers/0/state", at: "intended.drawables[2].layers[0].state", "disagrees with draw and reason") { _ in .string("absent") }
        try refused("\(drawable)/layers/0/reason", at: "intended.drawables[2].layers[0].state", "disagrees with draw and reason") { _ in .string("faded") }
        try refused("\(drawable)/layers/0/reason", at: "intended.drawables[2].layers[0].reason", "unknown reason \"gone\"") { _ in .string("gone") }
        try refused("\(drawable)/layers/0/substitute", at: "intended.drawables[2].layers[0].substitute", "unknown substitute \"x\"") { _ in .string("x") }
        try refused("\(drawable)/layers/0/kind", at: "intended.drawables[2].layers[0].kind", "unknown kind \"shadow\"") { _ in .string("shadow") }
        try refused("\(drawable)/layers/0/draw/quad", at: "intended.drawables[2].layers[0].draw.quad", "expected 4 corners, found 1") { _ in .array([.array([.int(1), .int(2)])]) }
        try refused("\(drawable)/layers/0/draw/quad/0", at: "intended.drawables[2].layers[0].draw.quad[0]", "expected x and y") { _ in .array([.int(1)]) }
        try refused("\(drawable)/layers/0/draw/texture/pageWidth", at: "intended.drawables[2].layers[0].draw.texture.pageWidth", "missing") { _ in nil }
        try refused("observed/drawables", at: "observed.drawables", "not one entry per intended drawable, in its order") { _ in .array([]) }
        try refused("observed/regions/0/mean", at: "observed.regions[0].mean", "expected 4 channels, found 1") { _ in .array([.int(1)]) }
        try refused("observed/difference/tier", at: "observed.difference.tier", "unknown tier \"psnr\"") { _ in .string("psnr") }
        try refused("observed/drawables/0/hidden", at: "observed.drawables[0].hidden", "expected a number") { _ in .bool(false) }
        // A file beside the report is a plain name: nothing that leaves the report's folder, and not the folder.
        let plainName = "expected a file name of letters, digits, '-', '_' and '.', beside the report"
        for name in ["../frame.png", "/etc/hosts", "a/b.png", "..", ".", "", "a b.png", "a\\b.png"] {
            try refused("observed/image/file", at: "observed.image.file", plainName) { _ in .string(name) }
            try refused("observed/idMap/file", at: "observed.idMap.file", plainName) { _ in .string(name) }
        }
        for name in ["...png", "a..b.ids.png", "-", "_.png"] {
            let named = try FrameReport(data: try ReportFixtures.edited(bytes, "observed/idMap/file") { _ in .string(name) })
            #expect(named.observed?.idMap.file == name)
        }
        // Bytes that are not JSON at all, each refused where they stop being it.
        for (text, place, reason) in [
            ("", "byte 0", "unexpected end of file"), ("[1, 2]", "file", "expected an object"),
            ("{\"format\": 1, \"format\": 2}", "byte 14", "duplicate key \"format\""), ("not json", "byte 0", "unexpected character"),
            (String(repeating: "[", count: 33), "byte 32", "nested deeper than 32 levels"),
        ] {
            #expect(throws: HarnessError.invalidReport(path: place, reason: reason)) { try FrameReport(data: Data(text.utf8)) }
        }
        #expect(throws: HarnessError.invalidReport(path: "file", reason: "not valid UTF-8")) { try FrameReport(data: Data([0xFF, 0xFE])) }
    }

    @Test func `E-RPT-1 the schema refuses each planted fault`() async throws {
        let schema = try Self.schema()
        let bytes = try await Self.shared.value.encoded()
        try ReportSchema.validate(bytes, as: .report, schema: schema)
        func refused(_ path: String, at place: String, _ reason: String, _ change: @escaping (SceneJSON?) -> SceneJSON?) throws {
            let changed = try ReportFixtures.edited(bytes, path, change)
            #expect(throws: HarnessError.invalidReport(path: place, reason: reason), "\(path)") {
                try ReportSchema.validate(changed, as: .report, schema: schema)
            }
        }
        let layer = "intended/drawables/2/layers/0"
        try refused("scene", at: "scene", "missing") { _ in nil }
        try refused("extra", at: "extra", "unknown key") { _ in .int(1) }
        try refused("version", at: "version", "not the value required") { _ in .int(1) }
        try refused("version", at: "version", "not the value required") { _ in .int(2) }
        try refused("format", at: "format", "not the value required") { _ in .string("other") }
        try refused("scene/name", at: "scene.name", "expected string") { _ in .int(3) }
        try refused("scene/time", at: "scene.time", "expected one of number, null") { _ in .string("0") }
        try refused("scene/target/width", at: "scene.target.width", "0 where minimum is 1") { _ in .int(0) }
        try refused("scene/target/width", at: "scene.target.width", "expected integer") { _ in .number("1.5") }
        try refused("observed", at: "observed", "matches none of the forms allowed") { _ in .array([]) }
        try refused("observed/gpu", at: "observed.gpu", "missing") { _ in nil }
        try refused("observed/drawables/0/hidden", at: "observed.drawables[0].hidden", "1.5 where maximum is 1") { _ in .number("1.5") }
        try refused("observed/probes/0/color", at: "observed.probes[0].color", "3 elements where minItems is 4") { _ in .array([.int(1), .int(2), .int(3)]) }
        try refused("observed/probes/0/color/0", at: "observed.probes[0].color[0]", "256 where maximum is 255") { _ in .int(256) }
        try refused("intended/drawables/2/mapId", at: "intended.drawables[2].mapId", "0 where minimum is 1") { _ in .int(0) }
        try refused("intended/drawables/2/grid", at: "intended.drawables[2].grid", "expected one of object, null") { _ in .int(4) }
        try refused("intended/drawables/2/sortBox", at: "intended.drawables[2].sortBox", "expected one of object, null") { _ in .int(4) }
        try refused("intended/drawables/2/sortBox", at: "intended.drawables[2].sortBox.min", "missing") { _ in
            .object(["max": .object(["h": .int(1), "i": .int(1), "j": .int(1)])])
        }
        try refused("intended/drawables/2/order/depth", at: "intended.drawables[2].order.depth", "expected one of number, null") { _ in .string("near") }
        try refused("intended/drawables/2/culled", at: "intended.drawables[2].culled", "expected boolean") { _ in .null }
        try refused("\(layer)/state", at: "intended.drawables[2].layers[0].state", "not one of the values allowed") { _ in .string("culled") }
        try refused("\(layer)/reason", at: "intended.drawables[2].layers[0].reason", "not one of the values allowed") { _ in .string("gone") }
        try refused("\(layer)/draw/quad", at: "intended.drawables[2].layers[0].draw.quad", "5 elements where maxItems is 4") { quad in
            if case .array(let corners)? = quad { .array(corners + [corners[0]]) } else { quad }
        }
        try refused("\(layer)/draw/extra", at: "intended.drawables[2].layers[0].draw.extra", "unknown key") { _ in .int(1) }
        try refused("\(layer)/fill", at: "intended.drawables[2].layers[0].fill", "2 members where maxProperties is 1") { _ in
            .object(["color": .array([.int(1), .int(2), .int(3), .int(4)]), "texture": .string("a")])
        }
        try refused("\(layer)/pose", at: "intended.drawables[2].layers[0].pose", "0 members where minProperties is 1") { _ in .object([:]) }
        // The other definitions are held as strictly.
        let summary = ReportSummary(try FrameReport(data: bytes)).encoded()
        try ReportSchema.validate(summary, as: .summary, schema: schema)
        #expect(throws: HarnessError.invalidReport(path: "counts.draws", reason: "missing")) {
            try ReportSchema.validate(try ReportFixtures.edited(summary, "counts/draws") { _ in nil }, as: .summary, schema: schema)
        }
        #expect(throws: HarnessError.invalidReport(path: "format", reason: "unknown key")) {
            try ReportSchema.validate(bytes, as: .toolOutput, schema: schema)
        }
        #expect(ReportSchema.Definition.allCases.map(\.rawValue) == ["report", "summary", "toolOutput"])
    }

    @Test func `E-RPT-1 a report with a value JSON cannot hold is refused when written`() async throws {
        var report = try await Self.shared.value
        report.intended.drawables[0].layers[0].draw?.quad[2].y = .nan
        #expect(throws: HarnessError.invalidReport(path: "intended.drawables[0].layers[0].draw.quad[2][1]", reason: "not a finite number")) {
            try report.encoded()
        }
        #expect(throws: HarnessError.invalidReport(path: "intended.drawables[0].layers[0].draw.quad[2][1]", reason: "not a finite number")) {
            try report.intendedBytes()
        }
        var late = try await Self.shared.value
        late.scene.time = .infinity
        #expect(throws: HarnessError.invalidReport(path: "scene.time", reason: "not a finite number")) { try late.encoded() }
        late.scene.time = -.infinity
        #expect(throws: HarnessError.invalidReport(path: "scene.time", reason: "not a finite number")) { try late.encoded() }
        var hidden = try await Self.shared.value
        hidden.observed?.drawables[1].hidden = .nan
        #expect(throws: HarnessError.invalidReport(path: "observed.drawables[1].hidden", reason: "not a finite number")) {
            try hidden.encoded()
        }
        // The observed half is not the intended bytes' business.
        #expect(try hidden.intendedBytes() == (try await Self.shared.value.intendedBytes()))
        #expect(FrameReportCodec.unwritable(.number("nan"), path: "") == "file" && FrameReportCodec.unwritable(.number("-1.5e+3"), path: "") == nil)
    }

    @Test func `E-RPT-1 the empty frame and the frame of one drawable validate`() async throws {
        let library = try await ReportFixtures.library()
        let schema = try Self.schema()
        let empty = try ReportFixtures.report(FrameDescription(), library)
        #expect(empty.intended.drawables.isEmpty && empty.intended.batches.isEmpty && empty.intended.sceneDraws == 0)
        try ReportSchema.validate(try empty.encoded(), as: .report, schema: schema)
        try ReportSchema.validate(try ReportFixtures.observed(empty).encoded(), as: .report, schema: schema)
        #expect(try FrameReport(data: try empty.encoded()) == empty)
        let one = try ReportFixtures.report(FrameDescription(quads: [Quad(x: 0, y: 0, width: 1, height: 1, color: .red)]), library)
        #expect(one.intended.drawables.map(\.id) == ["quad:0"] && one.intended.batches.count == 1)
        try ReportSchema.validate(try one.encoded(), as: .report, schema: schema)
        #expect(try FrameReport(data: try ReportFixtures.observed(one).encoded()) == (try ReportFixtures.observed(one)))
    }

    @Test func `E-RPT-1 the validator holds each keyword it implements`() throws {
        func check(_ instance: String, _ schema: String) throws {
            let root = try ReportSchema.parse(Data(schema.utf8))
            try ReportSchema.validate(try ReportSchema.parse(Data(instance.utf8)), root, root: root, path: "")
        }
        func refusal(_ instance: String, _ schema: String) -> String? {
            do {
                try check(instance, schema)
                return nil
            } catch HarnessError.invalidReport(let path, let reason) {
                return "\(path): \(reason)"
            } catch {
                return "\(error)"
            }
        }
        let accepted: [(String, String)] = [
            ("{}", "{\"type\": \"object\"}"), ("[]", "{\"type\": \"array\"}"), ("\"a\"", "{\"type\": \"string\"}"),
            ("1.5", "{\"type\": \"number\"}"), ("2", "{\"type\": \"number\"}"), ("2", "{\"type\": \"integer\"}"),
            ("true", "{\"type\": \"boolean\"}"), ("null", "{\"type\": \"null\"}"), ("null", "{\"type\": [\"string\", \"null\"]}"),
            ("{\"a\": 1}", "{\"required\": [\"a\"]}"), ("3", "{\"required\": [\"a\"]}"),
            ("{\"a\": 1}", "{\"properties\": {\"a\": {\"type\": \"integer\"}}, \"additionalProperties\": false}"),
            ("{}", "{\"additionalProperties\": false}"), ("7", "{\"additionalProperties\": false, \"properties\": {\"a\": {}}}"),
            ("[1, 2]", "{\"items\": {\"type\": \"integer\"}}"), ("7", "{\"items\": {\"type\": \"string\"}}"),
            ("\"b\"", "{\"enum\": [\"a\", \"b\", null]}"), ("null", "{\"enum\": [\"a\", null]}"), ("1.0", "{\"enum\": [1]}"),
            ("1", "{\"const\": 1}"), ("1.0", "{\"const\": 1}"), ("\"x\"", "{\"const\": \"x\"}"),
            ("1", "{\"minimum\": 1}"), ("1", "{\"maximum\": 1}"), ("\"x\"", "{\"minimum\": 5, \"maximum\": 0}"),
            ("[1]", "{\"minItems\": 1, \"maxItems\": 1}"), ("3", "{\"minItems\": 1, \"maxItems\": 0}"),
            ("{\"a\": 1}", "{\"minProperties\": 1, \"maxProperties\": 1}"), ("3", "{\"minProperties\": 1, \"maxProperties\": 0}"),
            ("null", "{\"anyOf\": [{\"type\": \"null\"}, {\"type\": \"string\"}]}"), ("\"s\"", "{\"anyOf\": [{\"type\": \"null\"}, {\"type\": \"string\"}]}"),
            ("4", "{\"$ref\": \"#/$defs/n\", \"$defs\": {\"n\": {\"type\": \"integer\"}}}"),
            ("4", "{\"$schema\": \"s\", \"$id\": \"i\", \"title\": \"t\", \"description\": \"d\", \"$defs\": {}}"),
        ]
        for (instance, schema) in accepted {
            #expect(refusal(instance, schema) == nil, "\(instance) against \(schema)")
        }
        let refused: [(String, String, String)] = [
            ("[]", "{\"type\": \"object\"}", "file: expected object"), ("{}", "{\"type\": \"array\"}", "file: expected array"),
            ("1", "{\"type\": \"string\"}", "file: expected string"), ("\"1\"", "{\"type\": \"number\"}", "file: expected number"),
            ("1.5", "{\"type\": \"integer\"}", "file: expected integer"), ("1e3", "{\"type\": \"integer\"}", "file: expected integer"),
            ("0", "{\"type\": \"boolean\"}", "file: expected boolean"), ("false", "{\"type\": \"null\"}", "file: expected null"),
            ("1", "{\"type\": [\"string\", \"null\"]}", "file: expected one of string, null"),
            ("{\"b\": 1}", "{\"required\": [\"a\"]}", "a: missing"),
            ("{\"a\": \"x\"}", "{\"properties\": {\"a\": {\"type\": \"integer\"}}}", "a: expected integer"),
            ("{\"a\": 1, \"b\": 2}", "{\"properties\": {\"a\": {}}, \"additionalProperties\": false}", "b: unknown key"),
            ("{\"a\": 1}", "{\"additionalProperties\": false}", "a: unknown key"),
            ("[1, \"x\"]", "{\"items\": {\"type\": \"integer\"}}", "[1]: expected integer"),
            ("\"c\"", "{\"enum\": [\"a\", \"b\"]}", "file: not one of the values allowed"),
            ("2", "{\"const\": 1}", "file: not the value required"), ("\"1\"", "{\"const\": 1}", "file: not the value required"),
            ("0", "{\"minimum\": 1}", "file: 0 where minimum is 1"), ("2", "{\"maximum\": 1}", "file: 2 where maximum is 1"),
            ("[]", "{\"minItems\": 1}", "file: 0 elements where minItems is 1"),
            ("[1, 2]", "{\"maxItems\": 1}", "file: 2 elements where maxItems is 1"),
            ("{}", "{\"minProperties\": 1}", "file: 0 members where minProperties is 1"),
            ("{\"a\": 1, \"b\": 2}", "{\"maxProperties\": 1}", "file: 2 members where maxProperties is 1"),
            ("1", "{\"anyOf\": [{\"type\": \"null\"}, {\"type\": \"string\"}]}", "file: matches none of the forms allowed"),
            ("{\"a\": 1}", "{\"anyOf\": [{\"type\": \"null\"}, {\"properties\": {\"a\": {\"type\": \"string\"}}}]}", "a: expected string"),
            ("4.5", "{\"$ref\": \"#/$defs/n\", \"$defs\": {\"n\": {\"type\": \"integer\"}}}", "file: expected integer"),
            // A schema the validator cannot read is an error, never a pass.
            ("1", "{\"$ref\": \"#/$defs/missing\", \"$defs\": {}}", "file: the schema refers to #/$defs/missing, which it does not define"),
            ("1", "{\"$ref\": \"other.json\"}", "file: the schema refers to other.json, which it does not define"),
            ("1", "{\"pattern\": \"^a\"}", "file: the schema uses \"pattern\" in a form the validator does not implement"),
            ("1", "{\"additionalProperties\": true}", "file: the schema uses \"additionalProperties\" in a form the validator does not implement"),
            ("1", "{\"type\": 3}", "file: the schema uses \"type\" in a form the validator does not implement"),
            ("1", "{\"anyOf\": [{\"oneOf\": []}]}", "file: the schema uses \"oneOf\" in a form the validator does not implement"),
            ("1", "[]", "file: the schema here is not an object"),
            ("[1]", "{\"items\": 3}", "[0]: the schema here is not an object"),
        ]
        for (instance, schema, expected) in refused {
            #expect(refusal(instance, schema) == expected, "\(instance) against \(schema)")
        }
        // The keywords are applied in their byte order, so which refusal comes first does not depend on a dictionary.
        #expect(ReportSchema.keywords == ReportSchema.keywords.sorted(by: SceneJSON.keyPrecedes) && ReportSchema.keywords.count == 15)
        #expect(refusal("0", "{\"type\": \"string\", \"minimum\": 1}") == "file: 0 where minimum is 1")
        #expect(refusal("0", "{\"pattern\": \"x\", \"type\": \"string\"}") == "file: the schema uses \"pattern\" in a form the validator does not implement")
        #expect(ReportSchema.types(of: .number("-0")) == ["number", "integer"] && ReportSchema.types(of: .number("1E2")) == ["number"])
        #expect(ReportSchema.equal(.number("2"), .number("2.0")) && !ReportSchema.equal(.number("2"), .string("2")))
        #expect(throws: HarnessError.invalidReport(path: "byte 0", reason: "unexpected character")) { try ReportSchema.validate(Data("x".utf8)) }
    }

    /// The reports of 1000 seeded frames with their bytes, every other one with an observed half drawn on the
    /// CPU. Made once: two properties read them.
    static let seededReports = Task { () throws -> [(FrameReport, Data)] in
        let library = try await ReportFixtures.library()
        var reports = [(FrameReport, Data)]()
        for seed in 0..<1000 {
            var rng = SplitMix64(seed: UInt64(seed))
            let (frame, options) = ReportFixtures.frame(&rng)
            var report = try ReportFixtures.report(frame, options: options, time: Double(seed) / 7, library)
            if seed % 2 == 0 {
                report = try ReportFixtures.observed(report)
            }
            reports.append((report, try report.encoded()))
        }
        return reports
    }

    static func seeded(_ body: (FrameReport, Data) throws -> Void) async throws {
        for (report, bytes) in try await seededReports.value {
            try body(report, bytes)
        }
    }

    @Test func `E-RPT-1 any generated report validates and round-trips`() async throws {
        let schema = try Self.schema()
        var layers = 0
        try await Self.seeded { report, bytes in
            try ReportSchema.validate(bytes, as: .report, schema: schema)
            #expect(try FrameReport(data: bytes) == report)
            try ReportSchema.validate(ReportSummary(report).encoded(), as: .summary, schema: schema)
            layers += report.intended.drawables.reduce(0) { $0 + $1.layers.count }
        }
        #expect(layers > 5000)
    }

    // MARK: E-RPT-2

    @Test func `E-RPT-2 encoding does not depend on how the model was built`() async throws {
        try await Self.seeded { report, bytes in
            // A report read back from its bytes was built by the reader, member by member, from a dictionary.
            let decoded = try FrameReport(data: bytes)
            #expect(try decoded.encoded() == bytes)
            #expect(try decoded.intendedBytes() == (try report.intendedBytes()))
        }
    }

    @Test func `E-RPT-2 a time survives the report as a Double`() async throws {
        let library = try await ReportFixtures.library()
        // Neither value is a Float: narrowed on the way, 0.1 comes back as 0.10000000149011612.
        for time in [0.1, 1e12 + 0.5, -3.5, 0, 2_592_000.25, Double.leastNonzeroMagnitude, 1.7976931348623157e308] {
            let report = try ReportFixtures.report(FrameDescription(), time: time, library)
            let decoded = try FrameReport(data: try report.encoded())
            #expect(decoded.scene.time?.bitPattern == time.bitPattern, "\(time)")
            #expect(Double(Float(time)) != time || time == 0 || time == -3.5 || time == 2_592_000.25)
        }
        #expect(SceneJSON.double(0.1) == .number("0.1") && SceneJSON.double(1e12 + 0.5) == .number("1000000000000.5"))
        #expect(SceneJSON.double(64) == .number("64") && SceneJSON.double(-0.0) == .number("-0") && SceneJSON.double(1e21) == .number("1e+21"))
        // The reader takes a number's text to a Double once, and refuses what is not one.
        #expect(try SceneValue(json: .number("0.1"), path: "t").double() == 0.1)
        #expect(throws: EngineError.invalidSceneFile(path: "t", reason: "1e999 is not a finite Double")) {
            try SceneValue(json: .number("1e999"), path: "t").double()
        }
        #expect(throws: EngineError.invalidSceneFile(path: "t", reason: "expected a number")) { try SceneValue(json: .null, path: "t").double() }
        #expect(throws: EngineError.invalidSceneFile(path: "t", reason: "expected true or false")) { try SceneValue(json: .null, path: "t").bool() }
        #expect(try SceneValue(json: .bool(true), path: "t").bool())
        // A file's frame has no time, and says so.
        let untimed = try ReportFixtures.report(FrameDescription(), time: nil, library)
        #expect(try FrameReport(data: try untimed.encoded()).scene.time == nil)
    }

    @Test func `E-RPT-2 a time and the next Double give different intended bytes`() async throws {
        let library = try await ReportFixtures.library()
        for time in [0.1, 1e12 + 0.5, 7.25] {
            let a = try ReportFixtures.report(FrameDescription(), time: time, library)
            let b = try ReportFixtures.report(FrameDescription(), time: time.nextUp, library)
            // The two frames are equal; only the time tells them apart, and a Float could not.
            #expect(a.intended == b.intended && Float(time) == Float(time.nextUp))
            #expect(try a.intendedBytes() != (try b.intendedBytes()))
            #expect(try a.intendedBytes() == (try ReportFixtures.report(FrameDescription(), time: time, library).intendedBytes()))
        }
    }

    @Test func `E-RPT-2 two runs of one scene give one intended half`() async throws {
        for scene in try HarnessScene.catalogue() {
            let first = try await ReportFixtures.catalogue(scene.name, time: 1.5).report
            let second = try await ReportFixtures.catalogue(scene.name, time: 1.5).report
            #expect(try first.intendedBytes() == (try second.intendedBytes()), "\(scene.name)")
            #expect(try first.encoded() == (try second.encoded()), "\(scene.name)")
            #expect(first.scene.sha256.count == 64)
        }
    }

    @Test func `E-RPT-2 a different time gives a different report`() async throws {
        let still = try await ReportFixtures.catalogue("depth", time: 0).report
        let later = try await ReportFixtures.catalogue("depth", time: 1.5).report
        #expect(try still.intendedBytes() != (try later.intendedBytes()))
        #expect(still.intended != later.intended && still.scene.sha256 != later.scene.sha256)
    }

    @Test func `E-RPT-2 textures loaded in another order give the same bytes`() async throws {
        let frame = FrameDescription(quads: [
            Quad(x: 0, y: 0, width: 8, height: 8, texture: "soft"), Quad(x: 8, y: 0, width: 8, height: 8, texture: "a"),
            Quad(x: 16, y: 0, width: 8, height: 8, texture: "sheet"),
        ])
        var expected: Data?
        for (order, extra) in [([0, 1, 2], [String]()), ([2, 1, 0], ["0-first"]), ([1, 2, 0], ["zz-last", "b-between"])] {
            let library = TextureLibrary.described()
            // Other textures in the library move the slots of the ones the frame names.
            for name in extra {
                try library.install(TextureID(name), image: try SyntheticCorpus.flat(.red, width: 2, height: 2))
            }
            let images = try ReportFixtures.images()
            for index in order {
                try library.install(images[index].0, image: images[index].1)
            }
            let bytes = try ReportFixtures.report(frame, library).intendedBytes()
            #expect(expected == nil || expected == bytes)
            expected = bytes
        }
        #expect(String(decoding: try #require(expected), as: UTF8.self).contains("\"textures\": [\"soft\", \"a\", \"sheet\"]"))
    }

    // MARK: E-RPT-3

    @Test func `E-RPT-3 with a nil device the depth scene lists every drawable in draw order`() async throws {
        let frame = try await ReportFixtures.catalogue("depth", time: 0)
        #expect(frame.image == nil && frame.idImage == nil && frame.report.observed == nil)
        let drawables = frame.report.intended.drawables
        // Submitted nearest first; listed by the key: depth 1 to 6, the id deciding between the two at depth 2.
        #expect(drawables.map(\.id) == ["sprite:6", "sprite:5", "sprite:4", "sprite:3", "sprite:2", "sprite:1", "sprite:0"])
        #expect(drawables.map(\.mapId) == [1, 2, 3, 4, 5, 6, 7])
        #expect(drawables.map { $0.order?.depth } == [1, 2, 2, 3, 4, 5, 6] && drawables.map { $0.order?.id } == [1, 2, 3, 10, 11, 10, 20])
        #expect(drawables.allSatisfy { $0.order?.band == 10 && $0.tint == .white && !$0.culled })
        let draws = drawables.flatMap { $0.layers.compactMap(\.draw) }
        #expect(draws.map(\.index) == Array(0..<draws.count) && draws.allSatisfy { $0.batch == 0 && $0.quad.count == 4 })
        // The fence's two slices show the two halves of its page, the rig the cell of its column and row.
        let fence = IntendedReport.Texture(name: "depth/fence", x: 0, y: 0, width: 32, height: 24, pageWidth: 64, pageHeight: 24)
        #expect(drawables[3].layers[0].draw?.texture == fence)
        #expect(drawables[5].layers[0].draw?.texture?.x == 32 && drawables[5].layers[0].draw?.texture?.width == 32)
        #expect(drawables[6].layers.map { $0.draw?.texture?.name } == ["depth/body", "depth/coat"])
        #expect(drawables[6].layers[0].draw?.texture == IntendedReport.Texture(name: "depth/body", x: 0, y: 0, width: 8, height: 8, pageWidth: 32, pageHeight: 16))
        #expect(drawables[6].layers[1].intensity == 0.75)
        // A building's corners are its rectangle's; its unlit glow is listed and absent.
        #expect(drawables[0].layers[0].draw?.quad == [(8, 8), (32, 8), (8, 32), (32, 32)].map { IntendedReport.Point(x: $0.0, y: $0.1) })
        #expect(drawables[0].bounds == IntendedReport.Bounds(minX: 8, minY: 8, maxX: 32, maxY: 32))
        #expect(drawables[2].layers[1].kind == .glow && drawables[2].layers[1].reason == .faded && drawables[2].layers[1].draw == nil)
        #expect(frame.report.intended.batches == [IntendedReport.Batch(
            first: 0, count: draws.count, blend: .premultipliedOver, textured: true,
            textures: ["depth/building", "depth/fence", "depth/animal", "depth/body", "depth/coat"])])
    }

    @Test func `E-RPT-3 every field the catalogue names is present for every drawable`() async throws {
        let drawableKeys: Set<String> = [
            "id", "mapId", "order", "rect", "canvas", "mirrorAxis", "tint", "alpha", "mode", "grid", "sortBox", "hit", "space", "bounds",
            "culled", "culledReason", "layers",
        ]
        var drawn = 0
        var onGrid = 0, inWorld = 0, raised = 0
        for scene in try HarnessScene.catalogue() {
            // The grid scenes (#106) stand every sprite on a grid point and the tile scenes (#148) are tiles,
            // each on its lattice point; no other catalogue scene has a projection.
            let standsOnGrid = scene.name.hasPrefix("grid-") || scene.name.hasPrefix("tiles-")
            #expect((scene.frame(EngineTime(seconds: 0.5)).projection != nil) == standsOnGrid, "\(scene.name)")
            let bytes = try await ReportFixtures.catalogue(scene.name, time: 0.5).report.encoded()
            guard case .object(let root) = try SceneJSON.parse([UInt8](bytes)), case .object(let intended)? = root["intended"],
                case .array(let drawables)? = intended["drawables"], root["observed"] == .null
            else {
                Issue.record("\(scene.name): not a report without an observed half")
                continue
            }
            for case .object(let drawable) in drawables {
                #expect(Set(drawable.keys) == drawableKeys)
                // No catalogue scene has a sort box, and the report says so (a boxed sprite's is asserted in
                // `E-RPT-3 a boxed sprite's report names its sort box and round-trips`); a grid point is three
                // numbers by key for a drawable of a grid scene and null for every other.
                #expect(drawable["sortBox"] == .null)
                // No catalogue scene carries a hit or a screen sprite (version 4's are asserted in the E-RPT-11
                // and E-RPT-12 tests).
                #expect(drawable["hit"] == .null && drawable["space"] == .string("world"), "\(scene.name)")
                if standsOnGrid, case .object(let point)? = drawable["grid"] {
                    // On the ground everywhere but on the terrace, where a tile's height is its level, 1 to 3.
                    #expect(Set(point.keys) == ["h", "i", "j"] && point["j"] != .null, "\(scene.name)")
                    if scene.name == "tiles-terrace", point["h"] != .int(0) {
                        #expect([SceneJSON.int(1), .int(2), .int(3)].contains(point["h"] ?? .null))
                        raised += 1
                    } else {
                        #expect(point["h"] == .int(0), "\(scene.name)")
                    }
                    onGrid += 1
                } else {
                    #expect(drawable["grid"] == .null && !standsOnGrid, "\(scene.name)")
                    inWorld += 1
                }
                guard case .array(let layers)? = drawable["layers"] else { continue }
                for case .object(let layer) in layers {
                    #expect(Set(layer.keys) == ["kind", "intensity", "fill", "pose", "state", "reason", "substitute", "draw"])
                    guard case .object(let draw)? = layer["draw"] else { continue }
                    #expect(Set(draw.keys) == ["index", "batch", "quad", "texture", "color", "blend"])
                    #expect((draw["texture"] == .null) != (draw["color"] == .null))
                    drawn += 1
                }
            }
        }
        #expect(drawn > 40)
        // Eight drawables on each of the three grid scenes, the 16 tiles of `tiles-flat` and the 36 of
        // `tiles-terrace`, of which the 22 that are not on the ground say their level, and the 15 layer tiles, the
        // loose tile and the 3 overlay tiles of `tiles-flat-layered`; and every drawable of the five flat scenes.
        #expect(onGrid == 24 + 16 + 36 + 19 && raised == 22 && inWorld > 40)
    }

    @Test func `E-RPT-3 with a nil device a grid scene lists its boxes by the projection's depth`() async throws {
        // The sprites by their place in the frame: the marker, then the boxes nearest first. Drawn rear first:
        // the hut behind the wall, the wall, the hut in front of it, the hut behind the 2x2, the marker (at
        // time 0 just behind the 2x2 on a diamond, and level with that hut on the orthogonal grid, where the
        // greater id is on top), the 2x2 and the hut in front of it. Under them all the ground's lines, the last
        // sprite of the frame, in its own band.
        let order = ["sprite:7", "sprite:6", "sprite:5", "sprite:4", "sprite:3", "sprite:0", "sprite:2", "sprite:1"]
        let points: [GridPoint?] = [
            GridPoint(i: 0, j: 0), GridPoint(i: 0, j: 0), GridPoint(i: 1, j: 0), GridPoint(i: 2, j: 1), GridPoint(i: 2, j: 2),
            GridPoint(i: 3, j: 2), GridPoint(i: 3, j: 3), GridPoint(i: 5, j: 5),
        ]
        // Where the unit box behind the wall lands: its image's box about the projected origin.
        let rear: [(rect: PixelRect, bounds: IntendedReport.Bounds)] = [
            (PixelRect(x: -24, y: -14, width: 48, height: 42), IntendedReport.Bounds(minX: 40, minY: 16, maxX: 88, maxY: 58)),
            (PixelRect(x: -32, y: -16, width: 64, height: 48), IntendedReport.Bounds(minX: 48, minY: 16, maxX: 112, maxY: 64)),
            (PixelRect(x: 0, y: -16, width: 32, height: 48), IntendedReport.Bounds(minX: 16, minY: 32, maxX: 48, maxY: 80)),
        ]
        for (index, projection) in CorpusProjection.allCases.enumerated() {
            let frame = try await ReportFixtures.catalogue("grid-\(projection.rawValue)", time: 0)
            #expect(frame.image == nil && frame.idImage == nil && frame.report.observed == nil)
            let drawables = frame.report.intended.drawables
            #expect(drawables.map(\.id) == order, "\(projection)")
            #expect(drawables.map(\.mapId) == Array(1...8))
            #expect(drawables.map(\.grid) == points, "\(projection)")
            // The keys are the description's: an id each, the depth left to the grid, the ground in the band below.
            #expect(drawables.map { $0.order?.id } == [0, 1, 2, 3, 4, 7, 5, 6] && drawables.allSatisfy { $0.order?.depth == nil })
            #expect(drawables.map { $0.order?.band } == [-1, 0, 0, 0, 0, 0, 0, 0])
            #expect(drawables.allSatisfy { !$0.culled && $0.layers.count == 1 })
            // The rectangle is relative to the grid point; the bounds are where the box is drawn.
            #expect(drawables[1].rect == rear[index].rect && drawables[1].bounds == rear[index].bounds, "\(projection)")
            #expect(drawables[5].rect == PixelRect(x: -4, y: -8, width: 8, height: 8) && drawables[5].layers[0].draw?.texture == nil)
            // The ground is the target, exactly: its page's corner at the target's.
            let target = try HarnessScene.grid(projection).target
            #expect(drawables[0].bounds == IntendedReport.Bounds(minX: 0, minY: 0, maxX: Float(target.width), maxY: Float(target.height)))
            let draws = drawables.flatMap { $0.layers.compactMap(\.draw) }
            #expect(draws.map(\.index) == Array(0..<8) && draws.allSatisfy { $0.batch == 0 })
            // One batch of the ground's page and the six boxes', in the order first drawn.
            let name = "grid/\(projection.rawValue)/"
            #expect(frame.report.intended.batches == [IntendedReport.Batch(
                first: 0, count: 8, blend: .premultipliedOver, textured: true,
                textures: ["ground", "1-1x1x1", "2-1x3x2", "3-1x1x1", "4-1x1x1", "5-2x2x1", "6-1x1x1"].map { name + $0 })])
        }
    }

    @Test func `E-RPT-3 a grid scene without its projection has no report`() async throws {
        for projection in CorpusProjection.allCases {
            let scene = try HarnessScene.grid(projection)
            let library = TextureLibrary.described()
            for entry in scene.textures {
                try library.install(entry.textureID, image: entry.image)
            }
            let frame = scene.frame(.zero)
            #expect(throws: Never.self) { try ReportFixtures.report(frame, target: scene.target, library) }
            // Without the projection the first sprite's key has no grid to take its depth from.
            var bare = frame
            bare.projection = nil
            #expect(throws: EngineError.invalidSprite(index: 0, .depthWithoutGrid)) { try ReportFixtures.report(bare, target: scene.target, library) }
            // With the projection and one box taken off the grid, that box's key has none.
            var lifted = frame
            lifted.sprites[3].grid = nil
            #expect(throws: EngineError.invalidSprite(index: 3, .depthWithoutGrid)) { try ReportFixtures.report(lifted, target: scene.target, library) }
            // Without its key it is a sprite in world points again, and reports no grid point.
            lifted.sprites[3].order = nil
            let report = try ReportFixtures.report(lifted, target: scene.target, library)
            #expect(report.entry(id: "sprite:3")?.grid == nil && report.intended.drawables.count == 8)
            #expect(report.intended.drawables.filter { $0.id != "sprite:3" }.allSatisfy { $0.grid != nil })
        }
    }

    @Test func `E-RPT-3 a grid scene's marker reports the fractional point of its time`() async throws {
        let times: [(seconds: Double, i: Double)] = [(0, 3), (0.5, 3.25), (1, 3.5), (3, 4.5), (4, 3), (2_592_001, 3.5)]
        for projection in CorpusProjection.allCases {
            for (seconds, i) in times {
                let report = try await ReportFixtures.catalogue("grid-\(projection.rawValue)", time: seconds).report
                let marker = try #require(report.entry(id: "sprite:0"))
                #expect(marker.grid == GridPoint(i: i, j: 2), "\(projection) at \(seconds)")
                #expect(report.intended.drawables.filter { $0.id != "sprite:0" }.compactMap(\.grid) == [GridPoint(i: 0, j: 0)] + HarnessScene.gridBoxes.reversed().map(\.at))
            }
            // Just before the walk starts again: the far end of the row, less a step.
            let late = try await ReportFixtures.catalogue("grid-\(projection.rawValue)", time: 3.999).report
            let point = try #require(late.entry(id: "sprite:0")?.grid)
            #expect(point.i > 4.999 && point.i < 5 && point.j == 2 && point.h == 0)
        }
        // A time without a phase is the walk's start, as for every scene.
        for seconds in [Double.nan, .infinity, -.infinity] {
            #expect(HarnessScene.gridMarker(at: EngineTime(seconds: seconds)) == GridPoint(i: 3, j: 2))
        }
        #expect(HarnessScene.gridMarker(at: EngineTime(seconds: 2)) == GridPoint(i: 4, j: 2))
        // A second before time 0 is three seconds into the walk.
        #expect(HarnessScene.gridMarker(at: EngineTime(seconds: -1)) == GridPoint(i: 4.5, j: 2))
    }

    @Test func `E-RPT-3 a grid sprite's entry holds its grid point without a device`() async throws {
        let library = try await ReportFixtures.library()
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 30, y: 10))
        let foot = PixelRect(x: -4, y: -8, width: 8, height: 8)
        func sprite(_ color: RGBA8, _ order: SpriteOrder?, _ grid: GridPoint?, rect: PixelRect = foot) -> Sprite {
            Sprite(rect: rect, layers: [SpriteLayer(fill: .color(color))], order: order, grid: grid)
        }
        let frame = FrameDescription(
            clearColor: ReportFixtures.clear, quads: [Quad(x: 0, y: 0, width: 4, height: 4, color: .red)],
            sprites: [
                // Depth left to the grid: 1 / 2 + 0.5 / 2 + 1 = 1.75 on this diamond.
                sprite(.green, SpriteOrder(id: 1), GridPoint(i: 1, j: 0.5, h: 1)),
                // In world points, with a depth of its own.
                sprite(.blue, SpriteOrder(depth: 0.5, id: 2), nil, rect: PixelRect(x: 20, y: 20, width: 8, height: 8)),
                // On the grid, with a depth of its own.
                sprite(.white, SpriteOrder(depth: 9, id: 3), GridPoint(i: 0, j: 0)),
                // On the grid without a key, off the target's left edge, and one without area.
                sprite(.black, nil, GridPoint(i: -0.25, j: 2)),
                sprite(.black, nil, GridPoint(i: 1, j: 1, h: 3), rect: PixelRect(x: 0, y: 0, width: 0, height: 8)),
            ], projection: projection)
        let report = try ReportFixtures.report(frame, library)
        #expect(report.observed == nil)
        let drawables = report.intended.drawables
        // Quads, sprites without a key in the order given, then by the key: 0.5, the grid's 1.75, 9.
        #expect(drawables.map(\.id) == ["quad:0", "sprite:3", "sprite:4", "sprite:1", "sprite:0", "sprite:2"])
        #expect(drawables.map(\.grid) == [nil, GridPoint(i: -0.25, j: 2), GridPoint(i: 1, j: 1, h: 3), nil, GridPoint(i: 1, j: 0.5, h: 1), GridPoint(i: 0, j: 0)])
        // The key is the description's: a depth left to the grid is said as none.
        #expect(drawables.map(\.order) == [nil, nil, nil, SpriteOrder(depth: 0.5, id: 2), SpriteOrder(id: 1), SpriteOrder(depth: 9, id: 3)])
        // The rectangle is the description's too, relative to the point; the bounds are where it is drawn.
        #expect(drawables[4].rect == foot && drawables[5].rect == foot && drawables[3].rect == PixelRect(x: 20, y: 20, width: 8, height: 8))
        #expect(drawables[4].bounds == IntendedReport.Bounds(minX: 38, minY: 9, maxX: 46, maxY: 17))
        #expect(drawables[5].bounds == IntendedReport.Bounds(minX: 26, minY: 2, maxX: 34, maxY: 10))
        #expect(drawables[3].bounds == IntendedReport.Bounds(minX: 20, minY: 20, maxX: 28, maxY: 28))
        #expect(drawables[1].bounds == IntendedReport.Bounds(minX: -28, minY: 26.5, maxX: -20, maxY: 34.5))
        #expect(drawables.map(\.culledReason) == [nil, .offTarget, .noArea, nil, nil, nil])
        // The engine's own draw list says the same, and the report is its list.
        let list = try DrawList(frame: frame, target: ReportFixtures.target, textures: library)
        #expect(list.drawables.map(\.grid) == drawables.map(\.grid) && list.drawables[4].rect == foot)
        // As bytes: a grid point by key, null without one, a sort box nobody has, and a null depth.
        let bytes = try report.encoded()
        guard case .object(let root) = try SceneJSON.parse([UInt8](bytes)), case .object(let intended)? = root["intended"],
            case .array(let entries)? = intended["drawables"], case .object(let onGrid) = entries[4], case .object(let quad) = entries[0],
            case .object(let inWorld) = entries[3]
        else {
            Issue.record("not a report of six drawables")
            return
        }
        #expect(onGrid["grid"] == .object(["h": .int(1), "i": .int(1), "j": .number("0.5")]))
        #expect(onGrid["order"] == .object(["band": .int(0), "depth": .null, "id": .int(1), "part": .int(0)]))
        #expect(quad["grid"] == .null && inWorld["grid"] == .null && root["observed"] == .null && root["version"] == .int(FrameReport.version))
        #expect(entries.allSatisfy { entry in
            if case .object(let members) = entry { members["sortBox"] == .null && members["grid"] != nil } else { false }
        })
        try ReportSchema.validate(bytes)
        try ReportSchema.validate(try ReportFixtures.observed(report).encoded())
        #expect(try FrameReport(data: bytes) == report && (try FrameReport(data: bytes).encoded()) == bytes)
        #expect(try report.intendedBytes() == (try ReportFixtures.report(frame, library).intendedBytes()))
        // The scene's hash is of the frame as a scene file, which holds the projection and the points.
        let scene = try FrameReport.scene(name: "grid", view: "main", source: .file, time: nil, target: ReportFixtures.target, frame: frame)
        var flat = frame
        flat.sprites[0].grid = GridPoint(i: 1, j: 0.5, h: 2)
        let other = try FrameReport.scene(name: "grid", view: "main", source: .file, time: nil, target: ReportFixtures.target, frame: flat)
        #expect(scene.sha256.count == 64 && scene.sha256 != other.sha256)
        // A frame the engine refuses has no report: a grid point without a projection, a depth without a point.
        var bare = frame
        bare.projection = nil
        #expect(throws: EngineError.invalidSprite(index: 0, .depthWithoutGrid)) { try ReportFixtures.report(bare, library) }
        bare.sprites[0].order = nil
        #expect(throws: EngineError.invalidSprite(index: 0, .gridWithoutProjection)) { try ReportFixtures.report(bare, library) }
    }

    @Test func `E-RPT-3 a tile's entry holds its lattice point and its layers without a device`() async throws {
        let library = try await ReportFixtures.library()
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 30, y: 10))
        let frame = FrameDescription(
            clearColor: ReportFixtures.clear, quads: [Quad(x: 0, y: 0, width: 4, height: 4, color: .red)],
            sprites: [Sprite(rect: PixelRect(x: -4, y: -8, width: 8, height: 8), layers: [SpriteLayer(fill: .color(.green))], grid: GridPoint(i: 3, j: 1))],
            projection: projection,
            tiles: [
                Tile(at: LatticePoint(i: 0, j: 0), fill: .color(.blue)),
                // Every layer a tile can have, dimmed and desaturated.
                Tile(
                    at: LatticePoint(i: 1, j: 0), fill: .color(.white), crossfade: Tile.Crossfade(to: .color(.black), progress: 0.25),
                    overlay: .color(RGBA8(0, 0, 64, 64)), desaturate: 0.5, dim: 0.75),
                // A crossfade that has not begun, and a tile off the target's left edge.
                Tile(at: LatticePoint(i: 0, j: 1), fill: .color(.red), crossfade: Tile.Crossfade(to: .color(.green), progress: 0)),
                Tile(at: LatticePoint(i: -3, j: 3), fill: .color(.red), dim: 2),
            ])
        let report = try ReportFixtures.report(frame, library)
        #expect(report.observed == nil)
        let drawables = report.intended.drawables
        // Tiles in the order given, then quads, then sprites: the order they are drawn in.
        #expect(drawables.map(\.id) == ["tile:0", "tile:1", "tile:2", "tile:3", "quad:0", "sprite:0"])
        #expect(drawables.map(\.mapId) == [1, 2, 3, 4, 5, 6])
        // A tile stands at its lattice point, at its level (0 for these ground tiles); its rectangle is the outline's box from that point.
        #expect(drawables.map(\.grid) == [GridPoint(i: 0, j: 0), GridPoint(i: 1, j: 0), GridPoint(i: 0, j: 1), GridPoint(i: -3, j: 3), nil, GridPoint(i: 3, j: 1)])
        #expect(drawables.prefix(4).allSatisfy { $0.rect == PixelRect(x: -24, y: 0, width: 48, height: 28) && $0.order == nil && $0.canvas == nil && $0.mirrorAxis == nil })
        #expect(drawables.prefix(4).allSatisfy { $0.tint == .white && $0.alpha == 1 })
        // Dim and desaturation are said as the mode they shade with, as the description holds them.
        #expect(drawables.map(\.mode) == [.plain, .desaturated(amount: 0.5, dim: 0.75), .plain, .desaturated(amount: 0, dim: 2), .plain, .plain])
        // The bounds are where the outline is drawn: the diamond under (30, 10), and its neighbours.
        #expect(drawables[0].bounds == IntendedReport.Bounds(minX: 6, minY: 10, maxX: 54, maxY: 38))
        #expect(drawables[1].bounds == IntendedReport.Bounds(minX: 30, minY: 24, maxX: 78, maxY: 52))
        #expect(drawables[3].bounds == IntendedReport.Bounds(minX: -138, minY: 10, maxX: -90, maxY: 38))
        #expect(drawables.map(\.culledReason) == [nil, nil, nil, .offTarget, nil, nil])
        // Ground, crossfade target at its progress, overlay: each a surface at rest.
        #expect(drawables.map(\.layers.count) == [1, 3, 2, 1, 1, 1])
        let layers = drawables[1].layers
        #expect(layers.map(\.fill) == [.color(.white), .color(.black), .color(RGBA8(0, 0, 64, 64))])
        #expect(layers.map(\.intensity) == [1, 0.25, 1] && layers.allSatisfy { $0.kind == .surface && $0.pose == .rest && $0.reason == nil })
        // Every ground is drawn before anything a tile blends, and the opaque quad between them.
        #expect(layers.map { $0.draw?.index } == [1, 5, 6] && layers.map { $0.draw?.blend } == [.opaque, .premultipliedOver, .premultipliedOver])
        #expect(drawables.map { $0.layers[0].draw?.index } == [0, 1, 2, 3, 4, 7])
        // A draw's quad is the tile's four vertices, the diagonal the triangles share between the second and the third.
        let quad = try #require(layers[0].draw?.quad)
        #expect(quad == [IntendedReport.Point(x: 54, y: 24), IntendedReport.Point(x: 78, y: 38), IntendedReport.Point(x: 30, y: 38), IntendedReport.Point(x: 54, y: 52)])
        #expect(layers[1].draw?.quad == quad && layers[2].draw?.quad == quad)
        // A target at progress 0 is absent, and said to be.
        #expect(drawables[2].layers.map(\.reason) == [nil, .faded] && drawables[2].layers[1].draw == nil && drawables[2].layers[1].intensity == 0)
        #expect(report.intended.batches.map(\.count) == [5, 3] && report.intended.sceneDraws == 2)
        // The engine's own draw list says the same, and the id map's legend follows the drawables.
        let list = try DrawList(frame: frame, target: ReportFixtures.target, textures: library)
        #expect(list.drawables.map(\.source) == [.tile(0), .tile(1), .tile(2), .tile(3), .quad(0), .sprite(0)])
        #expect(list.mapIDs == [1, 2, 3, 4, 5, 2, 2, 6])
        #expect(DrawList.outlineBox(of: projection) == PixelRect(x: -24, y: 0, width: 48, height: 28))
        #expect(DrawList.outlineBox(of: try CorpusProjection.orthogonal.grid(origin: WorldPoint(x: 0.1, y: 7))) == PixelRect(x: 0, y: 0, width: 32, height: 32))
        // As bytes it is a report of version 2: no field is a tile's own.
        let bytes = try report.encoded()
        guard case .object(let root) = try SceneJSON.parse([UInt8](bytes)), case .object(let intended)? = root["intended"],
            case .array(let entries)? = intended["drawables"], case .object(let tile) = entries[1], case .object(let quadEntry) = entries[4]
        else {
            Issue.record("not a report of six drawables")
            return
        }
        #expect(root["version"] == .int(FrameReport.version) && Set(tile.keys) == Set(quadEntry.keys))
        #expect(tile["id"] == .string("tile:1") && tile["grid"] == .object(["h": .int(0), "i": .int(1), "j": .int(0)]) && tile["sortBox"] == .null)
        #expect(tile["mode"] == .object(["desaturated": .object(["amount": .number("0.5"), "dim": .number("0.75")])]))
        try ReportSchema.validate(bytes)
        let observed = try ReportFixtures.observed(report)
        try ReportSchema.validate(try observed.encoded())
        #expect(try FrameReport(data: bytes) == report && (try FrameReport(data: bytes).encoded()) == bytes)
        #expect(try report.intendedBytes() == (try ReportFixtures.report(frame, library).intendedBytes()))
        // Measured from an id image, a tile owns its outline: the first is whole on the target and hidden by nobody.
        let seen = try #require(observed.observed).drawables
        let footprint = (0..<28).reduce(0) { sum, y in sum + (0..<48).filter { CorpusProjection.diamond48x28.covers(x: $0, y: y) }.count }
        #expect(seen[0].visiblePixels == footprint && footprint > 600 && seen[3].visiblePixels == 0 && observed.disagreements().isEmpty)
        // The scene's hash is of the frame as a scene file, which holds the tiles.
        let scene = try FrameReport.scene(name: "tiles", view: "main", source: .file, time: nil, target: ReportFixtures.target, frame: frame)
        var other = frame
        other.tiles[1].dim = 0.5
        #expect(scene.sha256 != (try FrameReport.scene(name: "tiles", view: "main", source: .file, time: nil, target: ReportFixtures.target, frame: other)).sha256)
        // A frame the engine refuses has no report.
        var bare = frame
        bare.projection = nil
        bare.sprites = []
        #expect(throws: EngineError.invalidTile(index: 0, .withoutProjection)) { try ReportFixtures.report(bare, library) }
        // And a frame with a projection and no tile lists none.
        var empty = frame
        empty.tiles = []
        #expect(try ReportFixtures.report(empty, library).intended.drawables.map(\.id) == ["quad:0", "sprite:0"])
    }

    /// What a schema says of a tile's height that it must not (HE-168): each description, at any depth, that holds
    /// "at height 0", and each `grid` property that can hold a point (its type is not `null` alone) whose
    /// description lacks "level". With the number of such `grid`s seen.
    static func heightFaults(_ value: SceneJSON, path: String = "") -> (faults: [String], grids: Int) {
        var faults: [String] = [], grids = 0
        switch value {
        case .object(let members):
            if case .string(let text)? = members["description"], text.contains("at height 0") {
                faults.append("\(path).description: at height 0")
            }
            if case .object(let properties)? = members["properties"], case .object(let grid)? = properties["grid"], grid["type"] != .string("null") {
                grids += 1
                if case .string(let text)? = grid["description"], text.contains("level") {} else { faults.append("\(path).properties.grid: no level") }
            }
            for (key, member) in members.sorted(by: { $0.key < $1.key }) {
                let inner = heightFaults(member, path: "\(path).\(key)")
                faults += inner.faults
                grids += inner.grids
            }
        case .array(let elements):
            for (index, element) in elements.enumerated() {
                let inner = heightFaults(element, path: "\(path)[\(index)]")
                faults += inner.faults
                grids += inner.grids
            }
        default:
            break
        }
        return (faults, grids)
    }

    @Test func `E-RPT-3 every schema file says a tile's grid h is its level`() throws {
        // Every file shipped: a tile's `h` is its level since elevation (HE-23), and no description says otherwise.
        for version in FrameReport.supportedVersions {
            let found = Self.heightFaults(try ReportSchema.parse(try ReportSchema.data(version: version)))
            #expect(found.faults.isEmpty, "version \(version): \(found.faults)")
            // Version 1's `grid` is always null: it holds no point, so no tile's height.
            #expect(found.grids == (version == 1 ? 0 : 1), "version \(version)")
        }
        let first = Self.heightFaults(try ReportSchema.parse(try ReportSchema.data(version: 1)))
        #expect(first.faults.isEmpty && first.grids == 0)
        // The negative control: the sentence version 2 shipped with, put back into the current file.
        let current = String(decoding: try ReportSchema.data(), as: UTF8.self)
        let sentence = "A tile's lattice point, at the height of its level."
        #expect(current.contains(sentence))
        func faults(_ text: String) throws -> [String] {
            Self.heightFaults(try ReportSchema.parse(Data(text.utf8))).faults
        }
        #expect(try faults(current.replacingOccurrences(of: sentence, with: "A tile's lattice point, at height 0.")) == [
            ".$defs.drawable.properties.grid: no level", ".$defs.drawable.properties.grid.description: at height 0",
        ])
        // A grid that names no level is a fault without the phrase, and the phrase is one in any description.
        #expect(try faults(current.replacingOccurrences(of: sentence, with: "A tile's lattice point.")) == [".$defs.drawable.properties.grid: no level"])
        let box = "\"sortBox\": {\n          \"description\": \""
        #expect(current.contains(box))
        #expect(try faults(current.replacingOccurrences(of: box, with: box + "at height 0. ")) == [".$defs.drawable.properties.sortBox.description: at height 0"])
    }

    @Test func `E-RPT-3 the animation state follows the time`() async throws {
        for time in [0, 2.25] {
            let report = try await ReportFixtures.catalogue("parts", time: time).report
            let at = EngineTime(seconds: time)
            #expect(report.scene.time == time)
            #expect(report.intended.drawables[0].layers[0].pose == HarnessScene.partsSpin.pose(at: at, pivot: CanvasPoint(x: 16, y: 16)))
            #expect(report.intended.drawables[1].layers[0].pose == HarnessScene.partsSway.pose(at: at, pivot: CanvasPoint(x: 16, y: 28)))
            let column = HarnessScene.partsFlipbook.column(at: at)
            #expect(report.intended.drawables[2].layers[0].pose == .cell(column: column, count: 8, row: 0, rows: 1))
            #expect(report.intended.drawables[2].layers[0].draw?.texture?.x == column * 16)
            #expect(report.intended.drawables[3].mirrorAxis == 8)
        }
        let spun = try await ReportFixtures.catalogue("parts", time: 2.25).report.intended.drawables[0].layers[0].pose
        #expect(spun == .turned(degrees: 90, pivot: CanvasPoint(x: 16, y: 16)))
    }

    @Test func `E-RPT-3 the culled flag and its reason`() async throws {
        let library = try await ReportFixtures.library()
        func quad(_ x: Float, _ y: Float, _ width: Float = 4, _ height: Float = 4) -> Quad {
            Quad(x: x, y: y, width: width, height: height, color: .red)
        }
        let frame = FrameDescription(quads: [
            quad(0, 0, 0, 4), quad(0, 0, 4, 0), quad(-4, 0), quad(96, 0), quad(0, -4), quad(0, 64),
            quad(-3, 0), quad(95, 0), quad(0, -3), quad(0, 63), quad(-3.999, 0), quad(95.999, 63.999),
        ], sprites: [
            Sprite(rect: DrawListTests.unit, layers: [SpriteLayer(fill: .color(.red), intensity: 0)]),
            Sprite(rect: DrawListTests.unit, layers: []),
            Sprite(rect: PixelRect(x: 0, y: 0, width: 0, height: 0), layers: []),
        ])
        let report = try ReportFixtures.report(frame, library)
        #expect(report.intended.drawables.map(\.culledReason) == [
            .noArea, .noArea, .offTarget, .offTarget, .offTarget, .offTarget, nil, nil, nil, nil, nil, nil, .nothingDrawn, .nothingDrawn,
            .noArea,
        ])
        #expect(report.intended.drawables.map(\.culled) == report.intended.drawables.map { $0.culledReason != nil })
        #expect(report.intended.drawables[0].bounds == nil && report.intended.drawables[2].bounds != nil)
        #expect(IntendedReport.Bounds(of: []) == nil)
        #expect(IntendedReport.CulledReason.allCases.map(\.rawValue) == ["noArea", "nothingDrawn", "offTarget"])
    }

    @Test func `E-RPT-3 a layer that leaves no draw is listed with its reason and a substitute says so`() async throws {
        let library = try await ReportFixtures.library()
        let options = RenderOptions(missingTexture: .fallback, nonResident: .drawNothing)
        let frame = FrameDescription(quads: [
            Quad(x: 0, y: 0, width: 4, height: 4, texture: "pending"), Quad(x: 0, y: 0, width: 4, height: 4, texture: "nowhere"),
            Quad(x: 0, y: 0, width: 4, height: 4, texture: "atlas", region: "nowhere"), Quad(x: 0, y: 0, width: 0, height: 4, color: .red),
        ], sprites: [
            Sprite(
                rect: DrawListTests.unit,
                layers: [SpriteLayer(fill: .color(.red), kind: .glow), SpriteLayer(fill: .color(.red), intensity: 0), SpriteLayer(fill: .texture("a"))],
                mode: .silhouette(.blue)),
        ])
        let report = try ReportFixtures.report(frame, options: options, library)
        let layers = report.intended.drawables.flatMap(\.layers)
        #expect(layers.map(\.reason) == [.notResident, nil, nil, .noArea, .glowUnderSilhouette, .faded, nil])
        #expect(layers.map(\.substitute) == [nil, .fallback, .fallback, nil, nil, nil, nil])
        #expect(layers.map { $0.draw == nil } == [true, false, false, true, true, true, false])
        #expect(layers[1].draw?.color == RenderOptions.fallbackColor && layers[1].draw?.texture == nil)
        #expect(report.intended.drawables.count == 5)
        let placed = try ReportFixtures.report(frame, options: RenderOptions(missingTexture: .fallback, nonResident: .placeholder(.green)), library)
        #expect(placed.intended.drawables[0].layers[0].substitute == .placeholder && placed.intended.drawables[0].layers[0].draw?.color == .green)
        // The spellings are the engine's own: one list, not two that could drift.
        #expect(IntendedReport.Reason.allCases.map(\.rawValue) == DrawList.Absence.allCases.map(\.rawValue))
        #expect(IntendedReport.Substitute.allCases.map(\.rawValue) == DrawList.Substitute.allCases.map(\.rawValue))
        // A frame the engine refuses has no report: the tool says why, with the engine's words.
        let refused = FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: "nowhere")])
        #expect(throws: EngineError.missingTexture("nowhere")) { try ReportFixtures.report(refused, library) }
    }
}
