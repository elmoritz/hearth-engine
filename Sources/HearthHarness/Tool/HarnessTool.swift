import Foundation
import HearthEngine

/// What a harness command leaves: its exit code and the one JSON object it prints.
public struct HarnessResult: Sendable, Equatable {
    /// 0 done; 1 what was asked failed; 2 a usage error or input that cannot be read; 3 a GPU is needed and
    /// there is none.
    public let exitCode: Int32
    /// Canonical JSON: `command`, `ok`, `error` (`null`, or `code` and `message`), `outputs` (the files written,
    /// by name, with their SHA-256) and `result` (`ReportSchema.Definition.toolOutput`).
    public let output: Data
}

/// The headless harness of D22 as a function: `hearth-harness <command>` calls `run` and prints what it returns.
///
/// - `render`: a scene into `--out DIR` as `<stem>.png` (the readback), `<stem>.ids.png` (the id map) and
///   `<stem>.report.json`. Needs a GPU.
/// - `report`: the report of a scene, or of `--from REPORT`. Without a GPU it holds the intended half and
///   `observed: null`. `--probe x,y`, `--region x,y,w,h` and `--reference PNG` add to the observed half and need
///   a GPU; `--id`, `--at x,y`, `--in x,y,w,h` and `--summary` answer queries; `--out FILE` writes the report.
/// - `pick`: the drawables under `--at x,y`, front first, and the id map's topmost where there is a map.
/// - `probe`: a pixel (`--at`) or a region (`--region`) of `--image PNG`, or of a scene rendered now.
/// - `diff`: `--actual PNG --reference PNG [--tier exact|near|flip --mean M --p99 P]`.
/// - `verify`: `--from REPORT [--intended-only]`: the schema, the reader, the hashes of the files beside it,
///   every id of the map in the report, observed inside intended.
///
/// A scene is `--scene FILE [--view NAME]`, rendered as written, with its textures from `--textures DIR`
/// (`<name>.ktx2`) and then from the synthetic corpus by name; or `--catalogue NAME [--time SECONDS]`. The tool
/// reads no clock and writes no date, host or path into anything.
public enum HarnessTool {
    public static func run(
        _ arguments: [String], gpu: HarnessGPU.Availability = HarnessGPU.current
    ) async -> HarnessResult {
        await run(arguments, gpu: gpu, renderer: nil)
    }

    /// `run` for a caller in this process that runs more than one command: `renderer`, a capturing renderer it
    /// warmed once (`HarnessGPU.makeCapturingRenderer`), draws in place of one made and warmed per command. The
    /// scene's textures are installed into it under their names, replacing what was there, and stay; whatever
    /// else it holds is the caller's. It is used only where `gpu` has a device.
    static func run(_ arguments: [String], gpu: HarnessGPU.Availability, renderer: OffscreenRenderer?) async -> HarnessResult {
        var outcome = Outcome()
        do throws(HarnessError) {
            outcome = try await perform(try ToolArguments(arguments), Device(gpu: gpu, renderer: renderer))
        } catch {
            outcome.failure = error
        }
        let error: SceneJSON =
            if let failure = outcome.failure {
                .object(["code": .string(failure.code), "message": .string(failure.message)])
            } else {
                .null
            }
        let json = SceneJSON.object([
            "command": .string(arguments.first ?? ""),
            "ok": .bool(outcome.failure == nil),
            "error": error,
            "outputs": .array(outcome.outputs.map(FrameReportCodec.encode)),
            "result": outcome.result.map { .object($0) } ?? .null,
        ])
        return HarnessResult(exitCode: outcome.failure?.exitCode ?? 0, output: Data(json.written()))
    }

    /// What a command did. A failure that still has something to show (a difference over its tolerance, the
    /// checks of a failed verification) keeps its `result`.
    struct Outcome {
        var outputs: [ObservedReport.File] = []
        var result: [String: SceneJSON]?
        var failure: HarnessError?
    }

    /// What a command draws with: whether there is a device, and a renderer the caller already warmed on it.
    struct Device {
        var gpu: HarnessGPU.Availability
        var renderer: OffscreenRenderer?
    }

    static func perform(_ arguments: ToolArguments, _ gpu: Device) async throws(HarnessError) -> Outcome {
        switch arguments.command {
        case .render: try await render(arguments, gpu)
        case .report: try await report(arguments, gpu)
        case .pick: try await pick(arguments, gpu)
        case .probe: try await probe(arguments, gpu)
        case .diff: try diff(arguments)
        case .verify: try verify(arguments)
        }
    }

    // MARK: Scenes

    /// A frame to draw and what it needs.
    struct LoadedScene {
        var scene: FrameReport.Scene
        var frame: FrameDescription
        var images: [(TextureID, PixelImage)] = []
        var containers: [(TextureID, URL)] = []
    }

    /// The scene the flags name.
    static func scene(_ arguments: ToolArguments) throws(HarnessError) -> LoadedScene {
        switch (arguments["scene"], arguments["catalogue"]) {
        case (nil, nil): throw .usage("\(arguments.command.rawValue) needs --scene or --catalogue")
        case (.some, .some): throw .usage("--scene and --catalogue are two scenes; give one")
        case (nil, .some(let name)): return try catalogueScene(name, arguments)
        case (.some(let path), nil): return try fileScene(path, arguments)
        }
    }

    static func catalogueScene(_ name: String, _ arguments: ToolArguments) throws(HarnessError) -> LoadedScene {
        if let foreign = arguments.given(["view", "textures"]).first {
            throw .usage("--\(foreign) belongs to --scene")
        }
        let scenes = try HarnessError.engine { () throws(EngineError) in try HarnessScene.catalogue() }
        guard let found = scenes.first(where: { $0.name == name }) else {
            throw .usage("no catalogue scene '\(name)'; one of \(scenes.map(\.name).joined(separator: ", "))")
        }
        let time = try arguments.numbers("time", count: 1)?[0] ?? 0
        let frame = found.frame(EngineTime(seconds: time))
        return LoadedScene(
            scene: try FrameReport.scene(name: name, view: "main", source: .catalogue, time: time, target: found.target, frame: frame),
            frame: frame, images: found.textures.map { ($0.textureID, $0.image) })
    }

    static func fileScene(_ path: String, _ arguments: ToolArguments) throws(HarnessError) -> LoadedScene {
        // A scene file holds frames, not a function of time: a time would be silently ignored.
        guard arguments["time"] == nil else { throw .usage("--time belongs to --catalogue; a scene file has no time") }
        let url = URL(fileURLWithPath: path)
        let data = try read(url)
        let file = try HarnessError.engine { () throws(EngineError) in try SceneFile(data: data) }
        let names = file.views.map(\.name).joined(separator: ", ")
        let view: SceneView
        if let wanted = arguments["view"] {
            guard let found = file.view(named: wanted) else { throw .usage("no view '\(wanted)'; the file has \(names)") }
            view = found
        } else {
            guard file.views.count == 1 else { throw .usage("the file has \(file.views.count) views (\(names)); give --view") }
            view = file.views[0]
        }
        var loaded = LoadedScene(
            scene: try FrameReport.scene(
                name: url.deletingPathExtension().lastPathComponent, view: view.name, source: .file, time: nil,
                target: view.target, frame: view.frame),
            frame: view.frame)
        var fills = view.frame.quads.map(\.fill)
        for sprite in view.frame.sprites {
            fills += sprite.stack.compactMap { element in
                if case .layer(let layer) = element { layer.fill } else { nil }
            }
            fills += sprite.inserts.map(\.layer.fill)
        }
        var ids = [TextureID]()
        for fill in fills {
            switch fill {
            case .color: break
            case .texture(let id), .region(let id, _, _):
                if !ids.contains(id) { ids.append(id) }
            }
        }
        let directory = arguments["textures"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let corpus = try HarnessError.engine { () throws(EngineError) in try HarnessScene.catalogue().flatMap(\.textures) }
        for id in ids {
            if let directory {
                let parts = id.name.split(separator: "/", omittingEmptySubsequences: false)
                guard !parts.contains(""), !parts.contains(".."), !parts.contains(".") else { throw .unsafeTextureName(id.name) }
                let container = directory.appendingPathComponent("\(id.name).ktx2")
                if FileManager.default.fileExists(atPath: container.path) {
                    loaded.containers.append((id, container))
                    continue
                }
            }
            // A name nobody has is left to the engine, which refuses the frame with `missingTexture`.
            if let entry = corpus.first(where: { $0.textureID == id }) {
                loaded.images.append((id, entry.image))
            }
        }
        return loaded
    }

    static func fill(_ library: TextureLibrary, _ loaded: LoadedScene) async throws(HarnessError) {
        for (id, image) in loaded.images {
            try HarnessError.engine { () throws(EngineError) in try library.install(id, image: image) }
        }
        for (id, url) in loaded.containers {
            do throws(EngineError) {
                _ = try await library.load(id, from: .file(url))
            } catch {
                throw .engine(error)
            }
        }
    }

    /// A frame as the tool holds it: its report and, where there was a device, its pixels and its id image.
    struct Frame {
        var report: FrameReport
        var image: PixelImage?
        var idImage: PixelImage?
    }

    /// Draws `loaded` where there is a device and describes it where there is none; `needsGPU` makes the lack of
    /// one `noGPU` instead.
    static func frame(
        _ loaded: LoadedScene, _ device: Device, needsGPU: Bool, stem: String
    ) async throws(HarnessError) -> Frame {
        let target = loaded.scene.target
        let gpu = device.gpu
        guard gpu.isAvailable else {
            guard !needsGPU else { throw .noGPU }
            let library = TextureLibrary.described()
            try await fill(library, loaded)
            let list = try HarnessError.engine { () throws(EngineError) in
                try DrawList(frame: loaded.frame, target: target, textures: library)
            }
            return Frame(report: FrameReport(scene: loaded.scene, intended: IntendedReport(list, target: target)))
        }
        let renderer: OffscreenRenderer
        if let warmed = device.renderer {
            renderer = warmed
        } else {
            do throws(EngineError) {
                renderer = try await HarnessGPU.makeCapturingRenderer(gpu)
            } catch {
                throw .engine(error)  // cov:allow - with a device the warm-up does not fail from a test
            }
        }
        try await fill(renderer.textures, loaded)
        let capture = try HarnessError.engine { () throws(EngineError) in try renderer.capture(loaded.frame, target: target) }
        let intended = IntendedReport(capture.drawList, target: target)
        let observed = try ObservedReport.measure(
            scene: loaded.scene, intended: intended, idImage: capture.idImage, image: capture.image, gpu: renderer.deviceName,
            counters: ObservedReport.Counters(capture.counters),
            files: ObservedReport.files(stem: stem, image: capture.image, idImage: capture.idImage))
        return Frame(
            report: FrameReport(scene: loaded.scene, intended: intended, observed: observed), image: capture.image,
            idImage: capture.idImage)
    }

    /// The file stem a scene's files get: `--stem`, or the scene and its view.
    static func stem(_ arguments: ToolArguments, _ scene: FrameReport.Scene) throws(HarnessError) -> String {
        guard let given = arguments["stem"] else { return GoldenCheck.fileStem("\(scene.name)-\(scene.view)") }
        guard !given.isEmpty, GoldenCheck.fileStem(given) == given else {
            throw .usage("--stem holds letters, digits, '-', '_' and '.' only")
        }
        return given
    }

    // MARK: Files

    static func read(_ url: URL) throws(HarnessError) -> Data {
        do {
            return try Data(contentsOf: url)
        } catch {
            throw .readFailed("\(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// A PNG the harness wrote, as its image.
    static func png(_ url: URL) throws(HarnessError) -> PixelImage {
        let bytes = try read(url)
        do throws(PNGFault) {
            return try PNGDecoder.decode([UInt8](bytes))
        } catch {
            throw .png(url.lastPathComponent, error)
        }
    }

    /// A stored reference, read the one way a reference is read: `ReferenceStore.read` (E-GOLD-8), which
    /// refuses the names of a comparison's evidence. The approval check of E-PROOF-1 joins at this call.
    static func reference(_ path: String) throws(HarnessError) -> PixelImage {
        let url = URL(fileURLWithPath: path)
        let name = url.deletingPathExtension().lastPathComponent
        guard url.pathExtension == "png", GoldenCheck.fileStem(name) == name else {
            throw .usage("a reference is <name>.png, its name of letters, digits, '-', '_' and '.'")
        }
        let folder = url.deletingLastPathComponent()
        do throws(GoldenError) {
            return try ReferenceStore(references: folder, views: folder).read(name: name)
        } catch {
            throw .golden(error)
        }
    }

    /// Why `write` refuses a name: a file cannot take the name of a directory.
    struct NameOfDirectory: LocalizedError {
        let name: String
        var errorDescription: String? { "\(name) is a directory" }
    }

    /// What a file is called while `write` holds it beside its name.
    static let stagingSuffix = ".writing"

    /// Writes `files` into `directory`, all or none. Each is first written beside its name (`<name>.writing`) and
    /// takes its name, replacing what was there, only when every one is written: a file that cannot be written
    /// leaves the directory's files as they were, those of an earlier run included. A name that is a directory's
    /// is refused before any file takes its name.
    static func write(_ files: [(name: String, bytes: Data)], to directory: URL) throws(HarnessError) -> [ObservedReport.File] {
        var staged = [(held: URL, name: URL)]()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for file in files {
                let url = directory.appendingPathComponent(file.name)
                var isDirectory: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                    throw NameOfDirectory(name: file.name)
                }
                let held = directory.appendingPathComponent(file.name + stagingSuffix)
                staged.append((held, url))
                try file.bytes.write(to: held)
            }
            for (held, name) in staged {
                // rename(2) replaces a file in one step: a reader sees the old file or the new one.
                guard rename(held.path, name.path) == 0 else {
                    throw CocoaError(.fileWriteUnknown)  // cov:allow - both are files of one directory, written a moment ago
                }
            }
        } catch {
            for (held, _) in staged {
                try? FileManager.default.removeItem(at: held)
            }
            throw .writeFailed("\(directory.lastPathComponent): \(error.localizedDescription)")
        }
        return files.map { ObservedReport.File(file: $0.name, sha256: ReferenceView.sha256($0.bytes)) }
    }

    // MARK: Commands

    static func render(_ arguments: ToolArguments, _ gpu: Device) async throws(HarnessError) -> Outcome {
        let directory = URL(fileURLWithPath: try arguments.required("out"), isDirectory: true)
        let loaded = try scene(arguments)
        let name = try stem(arguments, loaded.scene)
        let drawn = try await frame(loaded, gpu, needsGPU: true, stem: name)
        var files = [(name: String, bytes: Data)]()
        if let image = drawn.image, let idImage = drawn.idImage {
            files = [("\(name).png", Data(PNGEncoder.encode(image))), ("\(name).ids.png", Data(PNGEncoder.encode(idImage)))]
        }
        files.append(("\(name).report.json", try drawn.report.encoded()))
        let summary = ReportSummary(drawn.report)
        return Outcome(
            outputs: try write(files, to: directory),
            result: [
                "drawables": .int(summary.drawables), "draws": .int(summary.draws), "sceneDraws": .int(summary.batchCount),
                "visible": .int(summary.visible ?? 0),
            ])
    }

    /// The report `--from` names, or the frame of the scene the flags name.
    static func source(
        _ arguments: ToolArguments, _ gpu: Device, needsGPU: Bool
    ) async throws(HarnessError) -> (frame: Frame, folder: URL?) {
        guard let from = arguments["from"] else {
            let loaded = try scene(arguments)
            return (try await frame(loaded, gpu, needsGPU: needsGPU, stem: try stem(arguments, loaded.scene)), nil)
        }
        if let foreign = arguments.given(Array(ToolArguments.Command.sceneFlags).sorted() + ["stem"]).first {
            throw .usage("--\(foreign) names a scene and --from a report; give one")
        }
        let url = URL(fileURLWithPath: from)
        return (Frame(report: try FrameReport(data: try read(url))), url.deletingLastPathComponent())
    }

    static func entry(_ drawable: IntendedReport.Drawable, in report: FrameReport) -> SceneJSON {
        .object([
            "intended": FrameReportCodec.encode(drawable),
            "observed": report.observation(id: drawable.id).map(FrameReportCodec.encode) ?? .null,
        ])
    }

    static func report(_ arguments: ToolArguments, _ gpu: Device) async throws(HarnessError) -> Outcome {
        let measuring = arguments.given(["probe", "region", "reference"])
        if arguments["from"] != nil, let flag = measuring.first {
            throw .usage("--\(flag) measures a frame; a report read with --from is not rendered again")
        }
        let probe = try arguments.integers("probe", count: 2)
        let region = try area(arguments, "region")
        let at = try arguments.numbers("at", count: 2)
        let within = try rectangle(arguments, "in")
        var found = try await source(arguments, gpu, needsGPU: !measuring.isEmpty).frame
        if let image = found.image {
            if let probe {
                found.report.observed?.probes.append(try ObservedReport.probe(
                    x: probe[0], y: probe[1], image: image, idImage: found.idImage, intended: found.report.intended))
            }
            if let region {
                found.report.observed?.regions.append(try ObservedReport.region(
                    x: region[0], y: region[1], width: region[2], height: region[3], image: image))
            }
            if let path = arguments["reference"] {
                let stored = try reference(path)
                found.report.observed?.difference = try golden { () throws(GoldenError) in
                    try ImageDifference.compare(image, stored, tier: .near)
                }
            }
        }
        let report = found.report
        var result: [String: SceneJSON] = ["observed": .bool(report.observed != nil)]
        var asked = false
        if let id = arguments["id"] {
            guard let drawable = report.entry(id: id) else { throw .unknownID(id) }
            result["entry"] = entry(drawable, in: report)
            asked = true
        }
        if let at {
            result["at"] = .array(report.entries(atX: Float(at[0]), y: Float(at[1])).map { entry($0, in: report) })
            asked = true
        }
        if let within {
            result["in"] = .array(report.entries(in: within).map { entry($0, in: report) })
            asked = true
        }
        if arguments.has("summary") {
            result["summary"] = try ReportSchema.parse(ReportSummary(report).encoded())
            asked = true
        }
        let bytes = try report.encoded()
        var outputs = [ObservedReport.File]()
        if let out = arguments["out"] {
            let url = URL(fileURLWithPath: out)
            outputs = try write([(url.lastPathComponent, bytes)], to: url.deletingLastPathComponent())
        } else if !asked {
            // Nothing asked and nowhere to write: the report itself is the answer.
            result["report"] = FrameReportCodec.encode(report)
        }
        return Outcome(outputs: outputs, result: result)
    }

    static func pick(_ arguments: ToolArguments, _ gpu: Device) async throws(HarnessError) -> Outcome {
        guard let at = try arguments.numbers("at", count: 2) else { throw .usage("pick needs --at x,y") }
        let (found, folder) = try await source(arguments, gpu, needsGPU: false)
        let report = found.report
        let (x, y) = (Float(at[0]), Float(at[1]))
        guard x >= 0, y >= 0, x < Float(report.scene.target.width), y < Float(report.scene.target.height) else {
            throw .outsideTarget("point (\(at[0]), \(at[1]))")
        }
        // The map of a frame drawn now, or the one a report names beside itself.
        var idImage = found.idImage
        if let folder, let observed = report.observed {
            idImage = try png(folder.appendingPathComponent(observed.idMap.file))
        }
        var topmost = SceneJSON.null
        if let idImage, let id = IDMap(image: idImage)[Int(x), Int(y)], id != 0 {
            guard id <= report.intended.drawables.count else { throw .unknownMapID(id) }
            topmost = .string(report.intended.drawables[id - 1].id)
        }
        return Outcome(result: [
            "entries": .array(report.entries(atX: x, y: y).map { .string($0.id) }),
            "topmost": topmost,
            "observed": .bool(idImage != nil),
        ])
    }

    /// `--name x,y,w,h` in whole pixels, with an area.
    static func area(_ arguments: ToolArguments, _ name: String) throws(HarnessError) -> [Int]? {
        guard let area = try arguments.integers(name, count: 4) else { return nil }
        guard area[2] > 0, area[3] > 0 else { throw .usage("--\(name) has no area") }
        return area
    }

    /// `--name x,y,w,h` in target pixels, with an area.
    static func rectangle(_ arguments: ToolArguments, _ name: String) throws(HarnessError) -> PixelRect? {
        guard let rect = try arguments.numbers(name, count: 4) else { return nil }
        guard rect[2] > 0, rect[3] > 0 else { throw .usage("--\(name) has no area") }
        return PixelRect(x: Float(rect[0]), y: Float(rect[1]), width: Float(rect[2]), height: Float(rect[3]))
    }

    static func probe(_ arguments: ToolArguments, _ gpu: Device) async throws(HarnessError) -> Outcome {
        let at = try arguments.integers("at", count: 2)
        let region = try area(arguments, "region")
        guard (at == nil) != (region == nil) else { throw .usage("probe needs one of --at x,y and --region x,y,w,h") }
        // A picture has pixels only; a frame drawn now also says whose each pixel is.
        var drawn: Frame?
        let image: PixelImage
        if let path = arguments["image"] {
            if let foreign = arguments.given(Array(ToolArguments.Command.sceneFlags).sorted()).first {
                throw .usage("--\(foreign) names a scene and --image a picture; give one")
            }
            image = try png(URL(fileURLWithPath: path))
        } else {
            let loaded = try scene(arguments)
            let rendered = try await frame(loaded, gpu, needsGPU: true, stem: "probe")
            guard let pixels = rendered.image else { throw .noGPU }  // cov:allow - a frame that needed a GPU has its image
            image = pixels
            drawn = rendered
        }
        if let at {
            let measured = try ObservedReport.probe(
                x: at[0], y: at[1], image: image, idImage: drawn?.idImage, intended: drawn?.report.intended)
            return Outcome(result: ["probe": FrameReportCodec.encode(measured)])
        }
        let box = region ?? [0, 0, 1, 1]  // cov:allow - one of the two is given, checked above
        let measured = try ObservedReport.region(x: box[0], y: box[1], width: box[2], height: box[3], image: image)
        return Outcome(result: ["region": FrameReportCodec.encode(measured)])
    }

    static func golden<T>(_ body: () throws(GoldenError) -> T) throws(HarnessError) -> T {
        do {
            return try body()
        } catch {
            throw .golden(error)
        }
    }

    static func diff(_ arguments: ToolArguments) throws(HarnessError) -> Outcome {
        let tier: DifferenceTier
        switch arguments["tier"] ?? "near" {
        case "exact": tier = .exact
        case "near": tier = .near
        case "flip":
            // The catalogue states FLIP's limits per test, so the caller gives them.
            guard let mean = try arguments.numbers("mean", count: 1), let cap = try arguments.numbers("p99", count: 1) else {
                throw .usage("--tier flip needs --mean and --p99")
            }
            tier = .flip(FLIPThreshold(mean: mean[0], percentile99: cap[0]))
        case let other: throw .usage("no tier '\(other)'; one of exact, near, flip")
        }
        if tier.name != "flip", let foreign = arguments.given(["mean", "p99"]).first {
            throw .usage("--\(foreign) belongs to --tier flip")
        }
        let (actualPath, referencePath) = (try arguments.required("actual"), try arguments.required("reference"))
        let actual = try png(URL(fileURLWithPath: actualPath))
        let stored = try reference(referencePath)
        let difference = try golden { () throws(GoldenError) in try ImageDifference.compare(actual, stored, tier: tier) }
        var outcome = Outcome(result: ["difference": FrameReportCodec.encode(difference)])
        if !difference.passed {
            outcome.failure = .differenceOverTolerance(
                "largest \(difference.maximumDelta)/255, \(difference.pixelsOverTypical) of \(difference.pixelCount) pixels over "
                    + "\(tier.regionDelta)/255, FLIP mean \(difference.flipMean), 99th percentile \(difference.flipPercentile99)")
        }
        return outcome
    }

    /// One check of `verify`: its name, and why it failed when it did.
    struct Check {
        var name: String
        var failure: String?
    }

    static func verify(_ arguments: ToolArguments) throws(HarnessError) -> Outcome {
        let url = URL(fileURLWithPath: try arguments.required("from"))
        let bytes = try read(url)
        var checks = [Check]()
        var skipped = [String]()
        func check(_ name: String, _ body: () throws(HarnessError) -> Void) {
            do throws(HarnessError) {
                try body()
                checks.append(Check(name: name, failure: nil))
            } catch {
                checks.append(Check(name: name, failure: error.message))
            }
        }
        check("schema") { () throws(HarnessError) in try ReportSchema.validate(bytes) }
        var report: FrameReport?
        check("reader") { () throws(HarnessError) in report = try FrameReport(data: bytes) }
        let measured = ["hashes", "idMapInReport", "observedInsideIntended"]
        if let report, let observed = report.observed {
            let folder = url.deletingLastPathComponent()
            check("hashes") { () throws(HarnessError) in
                for (path, file) in [("observed.image", observed.image), ("observed.idMap", observed.idMap)] {
                    let found = ReferenceView.sha256(try read(folder.appendingPathComponent(file.file)))
                    guard found == file.sha256 else {
                        throw .invalidReport(path: "\(path).sha256", reason: "\(file.file) beside the report hashes to \(found)")
                    }
                }
            }
            check("idMapInReport") { () throws(HarnessError) in
                let image = try png(folder.appendingPathComponent(observed.idMap.file))
                let target = report.scene.target
                guard image.width == target.width, image.height == target.height else {
                    throw .sizeMismatch(width: image.width, height: image.height, expectedWidth: target.width, expectedHeight: target.height)
                }
                if let foreign = IDMap(image: image).ids.first(where: { $0 > report.intended.drawables.count }) {
                    throw .unknownMapID(foreign)
                }
            }
            check("observedInsideIntended") { () throws(HarnessError) in
                let outside = report.disagreements()
                guard outside.isEmpty else { throw .verificationFailed(outside) }
            }
        } else if report != nil, arguments.has("intended-only") {
            skipped = measured
        } else if report != nil {
            // Skipped is not passed: a report with nothing observed proves nothing drawn.
            checks.append(Check(name: "observed", failure: "the report has no observed half; --intended-only accepts that"))
            skipped = measured
        } else {
            skipped = measured
        }
        var outcome = Outcome(result: [
            "checks": .array(checks.map { check in
                .object([
                    "name": .string(check.name), "passed": .bool(check.failure == nil),
                    "detail": check.failure.map { .string($0) } ?? .null,
                ])
            }),
            "skipped": .array(skipped.map { .string($0) }),
        ])
        let failed = checks.filter { $0.failure != nil }.map(\.name)
        if !failed.isEmpty {
            outcome.failure = .verificationFailed(failed)
        }
        return outcome
    }
}

extension FrameReport {
    /// The ids of the drawables whose observed box does not lie inside their intended bounds, rounded outward
    /// to whole pixels (E-RPT-4). A drawable nobody sees has no box and agrees. Empty without an observed half.
    public func disagreements() -> [String] {
        guard let observed else { return [] }
        var outside = [String]()
        for (drawable, seen) in zip(intended.drawables, observed.drawables) {
            guard let box = seen.bounds else { continue }
            guard let bounds = drawable.bounds else {
                outside.append(drawable.id)
                continue
            }
            let inside = Float(box.minX) >= bounds.minX.rounded(.down) && Float(box.maxX + 1) <= bounds.maxX.rounded(.up)
                && Float(box.minY) >= bounds.minY.rounded(.down) && Float(box.maxY + 1) <= bounds.maxY.rounded(.up)
            if !inside {
                outside.append(drawable.id)
            }
        }
        return outside
    }
}
