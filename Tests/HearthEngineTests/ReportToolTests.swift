import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness
@testable import hearth_harness

/// The harness tool, in process: each command's answer, exit code and files (E-RPT-9), and the rows of the other
/// report ids that go through it.
@Suite struct ReportToolTests {
    /// What a command printed, read back.
    struct Ran {
        let code: Int32
        let bytes: Data
        let json: [String: SceneJSON]

        var ok: Bool { json["ok"] == .bool(true) }
        var command: String? { Self.string(json["command"]) }
        var result: [String: SceneJSON] { Self.object(json["result"]) }
        var errorCode: String? { Self.string(Self.object(json["error"])["code"]) }
        var message: String { Self.string(Self.object(json["error"])["message"]) ?? "" }
        var outputs: [(file: String, sha256: String)] {
            Self.array(json["outputs"]).map { (Self.string(Self.object($0)["file"]) ?? "", Self.string(Self.object($0)["sha256"]) ?? "") }
        }

        static func object(_ json: SceneJSON?) -> [String: SceneJSON] {
            if case .object(let members)? = json { members } else { [:] }
        }

        static func array(_ json: SceneJSON?) -> [SceneJSON] {
            if case .array(let elements)? = json { elements } else { [] }
        }

        static func string(_ json: SceneJSON?) -> String? {
            if case .string(let text)? = json { text } else { nil }
        }

        static func int(_ json: SceneJSON?) -> Int? {
            if case .number(let text)? = json { Int(text) } else { nil }
        }

        /// The checks of a `verify`, by name: nil for one that passed, its detail for one that failed.
        var checks: [String: String?] {
            Dictionary(uniqueKeysWithValues: Self.array(result["checks"]).map { check in
                (Self.string(Self.object(check)["name"]) ?? "", Self.string(Self.object(check)["detail"]))
            })
        }
    }

    static let schema = Result { try ReportSchema.parse(try ReportSchema.data()) }

    /// Runs the tool. Whatever it prints is one object of the published shape, in the canonical spelling.
    /// `renderer` is a capturing renderer the test warmed once: a test that draws several frames and only reads
    /// what they show hands it to every run, since each run would otherwise warm twelve pipelines of its own.
    static func run(
        _ arguments: [String], gpu: HarnessGPU.Availability = ReportFixtures.noGPU, renderer: OffscreenRenderer? = nil
    ) async throws -> Ran {
        let result = await HarnessTool.run(arguments, gpu: gpu, renderer: renderer)
        try ReportSchema.validate(result.output, as: .toolOutput, schema: try schema.get())
        let json = try SceneJSON.parse([UInt8](result.output))
        #expect(Data(json.written()) == result.output, "the output is not canonical")
        let ran = Ran(code: result.exitCode, bytes: result.output, json: Ran.object(json))
        #expect(ran.ok == (ran.code == 0) && ran.ok == (ran.json["error"] == .null))
        #expect(ran.command == (arguments.first ?? ""))
        return ran
    }

    /// A scene file of `frame` in a fresh directory.
    static func sceneFile(
        _ frame: FrameDescription, views: [String] = ["main"], target: RenderTarget = ReportObservedTests.target, in name: String
    ) throws -> URL {
        let directory = try ReportFixtures.directory(name)
        let url = directory.appendingPathComponent("scene.json")
        try SceneFile(views: views.map { SceneView(name: $0, target: target, frame: frame) }).encoded().write(to: url)
        return url
    }

    /// What `render` leaves, made with no device: the report of `rects` with an observed half measured from a
    /// CPU-drawn id map, and the two images beside it.
    static func rendered(_ rects: [ReportObservedTests.Rect], in name: String) throws -> (directory: URL, report: URL, value: FrameReport) {
        let directory = try ReportFixtures.directory(name)
        var report = try ReportObservedTests.report(rects)
        let idImage = try ReportFixtures.idImage(report.intended, target: report.scene.target)
        let image = try PixelImage(width: report.scene.target.width, height: report.scene.target.height, filledWith: ReportFixtures.clear)
        report.observed = try ObservedReport.measure(
            scene: report.scene, intended: report.intended, idImage: idImage, image: image, gpu: "cpu",
            counters: ObservedReport.Counters(GPUCounters()), files: ObservedReport.files(stem: "frame", image: image, idImage: idImage))
        try Data(PNGEncoder.encode(image)).write(to: directory.appendingPathComponent("frame.png"))
        try Data(PNGEncoder.encode(idImage)).write(to: directory.appendingPathComponent("frame.ids.png"))
        let url = directory.appendingPathComponent("frame.report.json")
        try report.encoded().write(to: url)
        return (directory, url, report)
    }

    static func files(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }

    static let stack: [ReportObservedTests.Rect] = [(4, 4, 12, 12), (10, 10, 12, 12), (30, 4, 6, 6)]

    /// A SHA-256 as the harness writes one: 64 hexadecimal digits.
    static let hashShape = "[0-9a-fA-F]{64}"

    /// The first thing in `text` shaped like a date (a year from 1900 to 2099, a month and a day, with `-` or `/`
    /// between them or run together) or, when there is none, like a time of day (`hh:mm`). Hashes are left out
    /// first: 64 digits that mean nothing, of which any eight can look like a date. Digits after a decimal point
    /// and digits inside a longer number are not a date.
    static func dateShape(in text: String) -> String? {
        let plain = text.replacingOccurrences(of: hashShape, with: "#", options: .regularExpression)
        let date = "(?<![0-9.])(19|20)[0-9]{2}([-/]?)(0[1-9]|1[0-2])\\2(0[1-9]|[12][0-9]|3[01])(?![0-9]|\\.[0-9])"
        let time = "(?<![0-9])([01][0-9]|2[0-3]):[0-5][0-9]"
        for shape in [date, time] {
            if let found = plain.range(of: shape, options: .regularExpression) {
                return String(plain[found])
            }
        }
        return nil
    }

    // MARK: E-RPT-9

    @Test(.requiresGPU) func `E-RPT-9 each command succeeds with exit 0 and one JSON object`() async throws {
        let directory = try ReportFixtures.directory("commands")
        let gpu = HarnessGPU.current
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        let render = try await Self.run(["render", "--catalogue", "depth", "--time", "0.5", "--out", directory.path], gpu: gpu, renderer: renderer)
        let image = directory.appendingPathComponent("depth-main.png").path
        let report = directory.appendingPathComponent("depth-main.report.json").path
        let others = [
            try await Self.run(["report", "--catalogue", "depth", "--time", "0.5"], gpu: gpu, renderer: renderer),
            try await Self.run(["pick", "--catalogue", "depth", "--at", "20,20"], gpu: gpu, renderer: renderer),
            try await Self.run(["probe", "--catalogue", "depth", "--at", "20,20"], gpu: gpu, renderer: renderer),
            try await Self.run(["diff", "--actual", image, "--reference", image], gpu: gpu),
            try await Self.run(["verify", "--from", report], gpu: gpu),
        ]
        for ran in [render] + others {
            #expect(ran.code == 0 && ran.ok && ran.errorCode == nil && ran.json["error"] == .null, "\(ran.command ?? "") \(ran.message)")
            #expect(Set(ran.json.keys) == ["command", "ok", "error", "outputs", "result"])
        }
        #expect(([render] + others).map(\.command) == ["render", "report", "pick", "probe", "diff", "verify"])
        // `vendor` is the seventh (HE-35); it draws nothing, and its own rows are in `OracleTierTests`.
        #expect(ToolArguments.Command.allCases.map(\.rawValue) == ["render", "report", "pick", "probe", "diff", "verify", "vendor"])
        // What each answered.
        #expect(Ran.int(render.result["drawables"]) == 7 && Ran.int(render.result["sceneDraws"]) == 1 && (Ran.int(render.result["visible"]) ?? 0) >= 6)
        #expect(others[0].result["observed"] == .bool(true) && Ran.object(others[0].result["report"])["format"] == .string("hearth.frame-report"))
        #expect(others[1].result["topmost"] == .string("sprite:6") && others[1].result["entries"] == .array([.string("sprite:5"), .string("sprite:6")]))
        #expect(Ran.object(others[2].result["probe"])["id"] == .string("sprite:6"))
        #expect(Ran.object(others[3].result["difference"])["passed"] == .bool(true))
        // `intent`: the depth scene carries statements, and verify holds its report to them (E-PROOF-4, HE-28).
        #expect(others[4].checks == [
            "schema": nil, "reader": nil, "hashes": nil, "idMapInReport": nil, "observedInsideIntended": nil, "intent": nil,
        ])
        #expect(others[4].result["skipped"] == .array([]))
    }

    @Test(.requiresGPU) func `E-RPT-9 render writes the PNG the id map and the report it names`() async throws {
        let directory = try ReportFixtures.directory("render")
        let ran = try await Self.run(["render", "--catalogue", "overlay", "--time", "1", "--out", directory.path, "--stem", "shot"], gpu: HarnessGPU.current)
        #expect(ran.code == 0, "\(ran.message)")
        #expect(ran.outputs.map(\.file) == ["shot.png", "shot.ids.png", "shot.report.json"])
        #expect(try Self.files(in: directory) == ["shot.ids.png", "shot.png", "shot.report.json"])
        for output in ran.outputs {
            let bytes = try Data(contentsOf: directory.appendingPathComponent(output.file))
            #expect(ReferenceView.sha256(bytes) == output.sha256 && output.sha256.count == 64)
        }
        // The PNG is the readback, the report validates and names the two images by their hashes.
        let renderer = try await HarnessGPU.makeRenderer()
        let overlay = try HarnessScene.overlay()
        try overlay.load(into: renderer)
        let image = try PNGDecoder.decode([UInt8](try Data(contentsOf: directory.appendingPathComponent("shot.png"))))
        #expect(image == (try overlay.render(at: EngineTime(seconds: 1), with: renderer)))
        let bytes = try Data(contentsOf: directory.appendingPathComponent("shot.report.json"))
        try ReportSchema.validate(bytes)
        let report = try FrameReport(data: bytes)
        #expect(report.observed?.image == ObservedReport.File(file: "shot.png", sha256: ran.outputs[0].sha256))
        #expect(report.observed?.idMap == ObservedReport.File(file: "shot.ids.png", sha256: ran.outputs[1].sha256))
        #expect(report.observed?.gpu == renderer.deviceName && report.scene.name == "overlay" && report.scene.time == 1)
        #expect(overlay.budget.draws == report.observed?.counters.draws && report.observed?.counters.renderPasses == 1)
        let map = IDMap(image: try PNGDecoder.decode([UInt8](try Data(contentsOf: directory.appendingPathComponent("shot.ids.png")))))
        #expect(map.width == 256 && map.height == 96 && Set(map.ids).count > 5)
    }

    @Test func `E-RPT-9 report without a device succeeds with the intended half`() async throws {
        let directory = try ReportFixtures.directory("intended")
        let out = directory.appendingPathComponent("depth.report.json")
        let ran = try await Self.run(["report", "--catalogue", "depth", "--time", "0.5", "--out", out.path])
        #expect(ran.code == 0 && ran.result["observed"] == .bool(false) && ran.result["report"] == nil)
        #expect(try ran.outputs.map(\.file) == ["depth.report.json"] && Self.files(in: directory) == ["depth.report.json"])
        let bytes = try Data(contentsOf: out)
        #expect(ReferenceView.sha256(bytes) == ran.outputs[0].sha256)
        let report = try FrameReport(data: bytes)
        #expect(report.observed == nil && report.intended.drawables.count == 7 && report.scene.time == 0.5 && report.scene.source == .catalogue)
        // With nowhere to write and nothing asked, the report itself is the answer.
        let inline = try await Self.run(["report", "--catalogue", "depth", "--time", "0.5"])
        #expect(inline.outputs.isEmpty && Data(SceneJSON.object(Ran.object(inline.result["report"])).written()) == bytes)
        // A query answers in place of the whole report.
        let asked = try await Self.run(["report", "--catalogue", "depth", "--time", "0.5", "--summary"])
        #expect(asked.result["report"] == nil && Ran.object(asked.result["summary"])["format"] == .string("hearth.frame-report-summary"))
    }

    @Test func `E-RPT-9 each command exits non-zero on failure and still writes structured output`() async throws {
        let missing = try Self.sceneFile(FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: "nowhere")]), in: "missing")
        let key = SpriteOrder(depth: 1, id: 1)
        let twins = FrameDescription(sprites: (0..<2).map { _ in Sprite(rect: DrawListTests.unit, layers: [SpriteLayer(fill: .color(.red))], order: key) })
        let refused = try Self.sceneFile(twins, in: "refused")
        let (directory, report, _) = try Self.rendered(Self.stack, in: "failing")
        let png = directory.appendingPathComponent("frame.png")
        var other = try PixelImage(width: 48, height: 32, filledWith: ReportFixtures.clear)
        other.set(x: 5, y: 5, to: .white)
        let changed = directory.appendingPathComponent("changed.png")
        try Data(PNGEncoder.encode(other)).write(to: changed)
        // A report whose first drawable is seen where it is not meant to be.
        let moved = directory.appendingPathComponent("moved.report.json")
        try ReportFixtures.edited(try Data(contentsOf: report), "intended/drawables/0/bounds/maxX") { _ in .int(9) }.write(to: moved)
        let failures: [([String], String, String)] = [
            (["report", "--scene", missing.path], "engine", "missing texture 'nowhere'"),
            (["report", "--scene", refused.path], "engine", "sprite 1: its order key is sprite 0's"),
            (["pick", "--from", report.path, "--at", "48,3"], "outsideTarget", "point (48.0, 3.0) is outside the target"),
            (["pick", "--from", report.path, "--at", "3,-0.5"], "outsideTarget", "point (3.0, -0.5) is outside the target"),
            (["pick", "--from", report.path, "--at", "3,32"], "outsideTarget", "point (3.0, 32.0) is outside the target"),
            (["pick", "--from", report.path, "--at", "-1,3"], "outsideTarget", "point (-1.0, 3.0) is outside the target"),
            (["probe", "--image", png.path, "--at", "48,0"], "outsideTarget", "pixel (48, 0) is outside the target"),
            (["probe", "--image", png.path, "--region", "48,0,2,2"], "outsideTarget", "region (48, 0, 2, 2) is outside the target"),
            (["diff", "--actual", changed.path, "--reference", png.path, "--tier", "exact"], "differenceOverTolerance", ""),
            (["verify", "--from", moved.path], "verificationFailed", "failed checks: observedInsideIntended"),
            (["report", "--from", report.path, "--id", "sprite:99"], "unknownID", "the report holds no drawable 'sprite:99'"),
        ]
        for (arguments, code, message) in failures {
            let ran = try await Self.run(arguments)
            #expect(ran.code == 1 && !ran.ok && ran.errorCode == code, "\(arguments): \(ran.message)")
            #expect(message.isEmpty || ran.message == message, "\(arguments): \(ran.message)")
        }
        // A failure that has something to show still shows it.
        let diff = try await Self.run(["diff", "--actual", changed.path, "--reference", png.path])
        #expect(diff.code == 1 && Ran.int(Ran.object(diff.result["difference"])["pixelsOverTypical"]) == 1)
        #expect(diff.message.hasPrefix("the difference is over the tolerance: largest 231/255, 1 of 1536 pixels over 2/255, FLIP mean "))
        let verify = try await Self.run(["verify", "--from", moved.path])
        #expect(verify.checks["observedInsideIntended"] == "failed checks: sprite:0" && verify.checks["hashes"] == .some(nil))
        // Nothing was written by any of them.
        #expect(try Self.files(in: directory) == ["changed.png", "frame.ids.png", "frame.png", "frame.report.json", "moved.report.json"])
    }

    @Test(.requiresGPU) func `E-RPT-9 a render and a probe that fail exit 1 and write nothing`() async throws {
        let missing = try Self.sceneFile(FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: "nowhere")]), in: "render-missing")
        let directory = missing.deletingLastPathComponent().appendingPathComponent("out")
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        let render = try await Self.run(["render", "--scene", missing.path, "--out", directory.path], gpu: HarnessGPU.current, renderer: renderer)
        #expect(render.code == 1 && render.errorCode == "engine" && render.message == "missing texture 'nowhere'" && render.outputs.isEmpty)
        // A failed render leaves no partial files: not even the directory.
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        let probe = try await Self.run(["probe", "--catalogue", "bars", "--at", "64,0"], gpu: HarnessGPU.current, renderer: renderer)
        #expect(probe.code == 1 && probe.errorCode == "outsideTarget" && probe.message == "pixel (64, 0) is outside the target")
        // A directory that cannot be made: the name is a file's.
        let blocked = missing.deletingLastPathComponent().appendingPathComponent("blocked")
        try Data("x".utf8).write(to: blocked)
        let unwritable = try await Self.run(["render", "--catalogue", "bars", "--out", blocked.path], gpu: HarnessGPU.current, renderer: renderer)
        #expect(unwritable.code == 2 && unwritable.errorCode == "writeFailed" && unwritable.message.hasPrefix("cannot write blocked: "))
        #expect(try Data(contentsOf: blocked) == Data("x".utf8))
        // A render over the files of an earlier one that cannot finish leaves them as they were: the report's
        // name is a directory's, so neither picture takes its name.
        let kept = missing.deletingLastPathComponent().appendingPathComponent("kept")
        #expect(try await Self.run(["render", "--catalogue", "bars", "--out", kept.path, "--stem", "shot"], gpu: HarnessGPU.current, renderer: renderer).code == 0)
        let before = try Data(contentsOf: kept.appendingPathComponent("shot.png"))
        try FileManager.default.removeItem(at: kept.appendingPathComponent("shot.report.json"))
        try FileManager.default.createDirectory(at: kept.appendingPathComponent("shot.report.json"), withIntermediateDirectories: false)
        let over = try await Self.run(["render", "--catalogue", "bars", "--time", "1", "--out", kept.path, "--stem", "shot"], gpu: HarnessGPU.current, renderer: renderer)
        #expect(over.code == 2 && over.errorCode == "writeFailed" && over.outputs.isEmpty, "\(over.message)")
        #expect(over.message == "cannot write kept: shot.report.json is a directory")
        #expect(try Data(contentsOf: kept.appendingPathComponent("shot.png")) == before)
        #expect(try Self.files(in: kept) == ["shot.ids.png", "shot.png", "shot.report.json"])
    }

    @Test func `E-RPT-9 the command prints what the tool returns and exits with its code`() async throws {
        let (_, report, _) = try Self.rendered(Self.stack, in: "command")
        let cases: [([String], Int32)] = [
            (["verify", "--from", report.path], 0), (["pick", "--from", report.path, "--at", "99,0"], 1), (["verify"], 2), ([], 2),
            (["render", "--catalogue", "bars", "--out", "x"], 3),
        ]
        for (arguments, code) in cases {
            // A process's first argument is its own name; the rest is the tool's.
            let answer = await HarnessCommand.run(["hearth-harness"] + arguments, gpu: ReportFixtures.noGPU)
            #expect(answer == (await HarnessTool.run(arguments, gpu: ReportFixtures.noGPU)) && answer.exitCode == code, "\(arguments)")
        }
        // Nothing at all, not even a name, is no command.
        #expect(await HarnessCommand.run([], gpu: ReportFixtures.noGPU).exitCode == 2)
        let named = try SceneJSON.parse([UInt8](await HarnessCommand.run(["verify", "pick"], gpu: ReportFixtures.noGPU).output))
        #expect(Ran.object(named)["command"] == .string("pick"))
    }

    @Test func `E-RPT-9 files are written all or none`() throws {
        let directory = try ReportFixtures.directory("write")
        let out = directory.appendingPathComponent("out")
        let written = try HarnessTool.write([("a.txt", Data("a".utf8)), ("b.txt", Data("bb".utf8))], to: out)
        #expect(written == [
            ObservedReport.File(file: "a.txt", sha256: ReferenceView.sha256(Data("a".utf8))),
            ObservedReport.File(file: "b.txt", sha256: ReferenceView.sha256(Data("bb".utf8))),
        ])
        #expect(try Self.files(in: out) == ["a.txt", "b.txt"] && (try Data(contentsOf: out.appendingPathComponent("b.txt"))) == Data("bb".utf8))
        // The third file cannot be written (its folder does not exist): the two before it are taken away again.
        let partial = directory.appendingPathComponent("partial")
        #expect(throws: HarnessError.self) {
            try HarnessTool.write([("c.txt", Data("c".utf8)), ("d.txt", Data("d".utf8)), ("missing/e.txt", Data("e".utf8))], to: partial)
        }
        #expect(try Self.files(in: partial).isEmpty)
        // What was there before is not the tool's to remove.
        #expect(try Self.files(in: out) == ["a.txt", "b.txt"])
        // Nor to change: a write over two earlier files that fails at its third leaves both as they were, and
        // nothing held beside them.
        #expect(throws: HarnessError.self) {
            try HarnessTool.write([("a.txt", Data("new".utf8)), ("b.txt", Data("new".utf8)), ("missing/e.txt", Data("e".utf8))], to: out)
        }
        #expect(try Self.files(in: out) == ["a.txt", "b.txt"])
        #expect(try Data(contentsOf: out.appendingPathComponent("a.txt")) == Data("a".utf8))
        #expect(try Data(contentsOf: out.appendingPathComponent("b.txt")) == Data("bb".utf8))
        // A name that is a directory's is refused before any file takes its name, wherever it stands in the list.
        try FileManager.default.createDirectory(at: out.appendingPathComponent("folder"), withIntermediateDirectories: false)
        for names in [["a.txt", "folder"], ["folder", "a.txt"]] {
            #expect(throws: HarnessError.writeFailed("out: folder is a directory")) {
                try HarnessTool.write(names.map { ($0, Data("new".utf8)) }, to: out)
            }
            #expect(try Self.files(in: out) == ["a.txt", "b.txt", "folder"])
            #expect(try Data(contentsOf: out.appendingPathComponent("a.txt")) == Data("a".utf8))
        }
        // A write that succeeds replaces what was there and leaves nothing held beside it; a file left held by
        // a run that was killed is written over and gone. No files is no files.
        try Data("stale".utf8).write(to: out.appendingPathComponent("a.txt" + HarnessTool.stagingSuffix))
        #expect(try HarnessTool.write([("a.txt", Data("new".utf8))], to: out).map(\.file) == ["a.txt"])
        #expect(try Data(contentsOf: out.appendingPathComponent("a.txt")) == Data("new".utf8))
        #expect(try Self.files(in: out) == ["a.txt", "b.txt", "folder"] && HarnessTool.stagingSuffix == ".writing")
        #expect(try HarnessTool.write([], to: out).isEmpty && Self.files(in: out) == ["a.txt", "b.txt", "folder"])
    }

    @Test func `E-RPT-9 a report that names a file outside its folder is not followed`() async throws {
        let (directory, report, _) = try Self.rendered(Self.stack, in: "outside")
        // A real id map one folder up, so that only its name stands between it and the reader.
        let above = directory.deletingLastPathComponent().appendingPathComponent("\(directory.lastPathComponent).ids.png")
        try FileManager.default.copyItem(at: directory.appendingPathComponent("frame.ids.png"), to: above)
        let hash = ReferenceView.sha256(try Data(contentsOf: above))
        let skipped = SceneJSON.array(["hashes", "idMapInReport", "observedInsideIntended"].map { .string($0) })
        for (member, name) in [("idMap", "../\(above.lastPathComponent)"), ("image", "../\(above.lastPathComponent)"), ("idMap", above.path)] {
            let named = directory.appendingPathComponent("named.report.json")
            // The hash is the file's own, so a reader that followed the name would find nothing wrong with it.
            var bytes = try ReportFixtures.edited(try Data(contentsOf: report), "observed/\(member)/file") { _ in .string(name) }
            bytes = try ReportFixtures.edited(bytes, "observed/\(member)/sha256") { _ in .string(hash) }
            try bytes.write(to: named)
            let refusal = "invalid frame report at observed.\(member).file: expected a file name of letters, digits, '-', '_' and '.', beside the report"
            let pick = try await Self.run(["pick", "--from", named.path, "--at", "12,12"])
            #expect(pick.code == 2 && pick.errorCode == "invalidReport" && pick.message == refusal, "\(name): \(pick.message)")
            let query = try await Self.run(["report", "--from", named.path, "--summary"])
            #expect(query.code == 2 && query.errorCode == "invalidReport" && query.json["result"] == .null, "\(name)")
            // verify fails at the reader and runs none of the checks that open a file.
            let verify = try await Self.run(["verify", "--from", named.path])
            #expect(verify.code == 1 && verify.message == "failed checks: reader", "\(name): \(verify.message)")
            #expect(verify.checks == ["schema": nil, "reader": refusal] && verify.result["skipped"] == skipped)
        }
        // The same map under a plain name beside the report is read.
        try FileManager.default.copyItem(at: above, to: directory.appendingPathComponent("copy.ids.png"))
        let beside = directory.appendingPathComponent("beside.report.json")
        try ReportFixtures.edited(try Data(contentsOf: report), "observed/idMap/file") { _ in .string("copy.ids.png") }.write(to: beside)
        #expect(try await Self.run(["verify", "--from", beside.path]).code == 0)
        #expect(try await Self.run(["pick", "--from", beside.path, "--at", "12,12"]).result["topmost"] == .string("sprite:1"))
    }

    @Test(.requiresGPU) func `E-RPT-9 a renderer the caller warmed draws its commands and is not asked without a device`() async throws {
        let gpu = HarnessGPU.current
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        let warmed = renderer.counters
        #expect(warmed.draws == 0 && warmed.pipelinesCreated > 0 && renderer.textures.info("depth/animal") == nil)
        // Without it the tool warms a renderer of its own and this one is left alone.
        let arguments = ["report", "--catalogue", "depth", "--time", "0.5"]
        let own = try await Self.run(arguments, gpu: gpu)
        #expect(own.code == 0 && renderer.counters == warmed && renderer.textures.info("depth/animal") == nil)
        // With it the frame is drawn on it, nothing more is built, and the answer is the same bytes.
        let handed = try await Self.run(arguments, gpu: gpu, renderer: renderer)
        #expect(handed.bytes == own.bytes && renderer.counters.draws > 0 && renderer.counters.pipelinesCreated == warmed.pipelinesCreated)
        #expect(renderer.textures.info("depth/animal") != nil)
        // A second command on it, and another scene after that, answer as a fresh renderer does: a run carries
        // nothing into the next but the textures under their names.
        #expect(try await Self.run(arguments, gpu: gpu, renderer: renderer).bytes == own.bytes)
        let bars = ["report", "--catalogue", "bars", "--time", "1", "--probe", "3,3"]
        #expect(try await Self.run(bars, gpu: gpu, renderer: renderer).bytes == (try await Self.run(bars, gpu: gpu).bytes))
        #expect(try await Self.run(arguments, gpu: gpu, renderer: renderer).bytes == own.bytes)
        // Without a device it is not asked: the report is described, and what needs a device still exits 3.
        let drawn = renderer.counters
        let described = try await Self.run(arguments, renderer: renderer)
        #expect(described.code == 0 && described.result["observed"] == .bool(false) && renderer.counters == drawn)
        #expect(try await Self.run(["probe", "--catalogue", "depth", "--at", "1,1"], renderer: renderer).code == 3)
        #expect(renderer.counters == drawn)
    }

    @Test func `E-RPT-9 pick on a report without an observed half has no topmost`() async throws {
        let directory = try ReportFixtures.directory("pick-intended")
        let out = directory.appendingPathComponent("depth.report.json")
        #expect(try await Self.run(["report", "--catalogue", "depth", "--out", out.path]).code == 0)
        let pick = try await Self.run(["pick", "--from", out.path, "--at", "20,20"])
        #expect(pick.code == 0 && pick.result["topmost"] == .null && pick.result["observed"] == .bool(false))
        #expect(pick.result["entries"] == .array([.string("sprite:5"), .string("sprite:6")]))
        // Queries on it answer with the intended entry and no observation.
        let entry = try await Self.run(["report", "--from", out.path, "--id", "sprite:5"])
        #expect(entry.result["observed"] == .bool(false) && Ran.object(entry.result["entry"])["observed"] == .null)
    }

    @Test func `E-RPT-9 usage errors exit 2`() async throws {
        let scene = try Self.sceneFile(FrameDescription(), in: "usage")
        let two = try Self.sceneFile(FrameDescription(), views: ["day", "night"], in: "usage-two")
        let (_, report, _) = try Self.rendered(Self.stack, in: "usage-report")
        let cases: [([String], String)] = [
            ([], "usage: no command; one of render, report, pick, probe, diff, verify, vendor"),
            (["paint"], "usage: unknown command 'paint'; one of render, report, pick, probe, diff, verify, vendor"),
            (["report", "--colour", "red"], "usage: report takes no --colour"),
            (["verify", "--summary"], "usage: verify takes no --summary"),
            (["report", "depth"], "usage: 'depth' is not a flag"),
            (["report", "--catalogue"], "usage: --catalogue needs a value"),
            (["report", "--catalogue", "depth", "--catalogue", "bars"], "usage: --catalogue is given twice"),
            (["report", "--summary", "--summary", "--catalogue", "depth"], "usage: --summary is given twice"),
            (["report", "--catalogue", "depth", "--scene", scene.path], "usage: --scene and --catalogue are two scenes; give one"),
            (["report"], "usage: report needs --scene or --catalogue"),
            (["render", "--out", "x"], "usage: render needs --scene or --catalogue"),
            (["render", "--catalogue", "depth"], "usage: render needs --out"),
            (["report", "--scene", scene.path, "--time", "1"], "usage: --time belongs to --catalogue; a scene file has no time"),
            (["report", "--catalogue", "depth", "--time", "soon"], "usage: --time takes 1 finite numbers separated by commas, not 'soon'"),
            (["report", "--catalogue", "depth", "--time", "nan"], "usage: --time takes 1 finite numbers separated by commas, not 'nan'"),
            (["report", "--catalogue", "depth", "--time", "inf"], "usage: --time takes 1 finite numbers separated by commas, not 'inf'"),
            (["report", "--catalogue", "depth", "--time", "1,2"], "usage: --time takes 1 finite numbers separated by commas, not '1,2'"),
            (["report", "--catalogue", "nowhere"], "usage: no catalogue scene 'nowhere'; one of postcard, bars, overlay, parts, depth, grid-diamond48x28, grid-diamond2to1, grid-orthogonal, tiles-flat, tiles-terrace, tiles-flat-layered"),
            (["report", "--catalogue", "depth", "--view", "main"], "usage: --view belongs to --scene"),
            (["report", "--catalogue", "depth", "--textures", "x"], "usage: --textures belongs to --scene"),
            (["report", "--scene", scene.path, "--view", "night"], "usage: no view 'night'; the file has main"),
            (["report", "--scene", two.path], "usage: the file has 2 views (day, night); give --view"),
            (["report", "--catalogue", "depth", "--stem", "a/b"], "usage: --stem holds letters, digits, '-', '_' and '.' only"),
            (["report", "--catalogue", "depth", "--stem", ""], "usage: --stem holds letters, digits, '-', '_' and '.' only"),
            (["report", "--from", report.path, "--catalogue", "depth"], "usage: --catalogue names a scene and --from a report; give one"),
            (["report", "--from", report.path, "--stem", "x"], "usage: --stem names a scene and --from a report; give one"),
            (["report", "--from", report.path, "--probe", "1,1"], "usage: --probe measures a frame; a report read with --from is not rendered again"),
            (["report", "--from", report.path, "--region", "1,1,2,2"], "usage: --region measures a frame; a report read with --from is not rendered again"),
            (["report", "--from", report.path, "--reference", "x.png"], "usage: --reference measures a frame; a report read with --from is not rendered again"),
            (["report", "--from", report.path, "--id"], "usage: --id needs a value"),
            (["report", "--from", report.path, "--at", "3"], "usage: --at takes 2 finite numbers separated by commas, not '3'"),
            (["report", "--from", report.path, "--at", "3,"], "usage: --at takes 2 finite numbers separated by commas, not '3,'"),
            (["report", "--from", report.path, "--at", "3,x"], "usage: --at takes 2 finite numbers separated by commas, not '3,x'"),
            (["report", "--from", report.path, "--in", "1,2,3"], "usage: --in takes 4 finite numbers separated by commas, not '1,2,3'"),
            (["report", "--from", report.path, "--in", "1,2,0,3"], "usage: --in has no area"),
            (["report", "--from", report.path, "--in", "1,2,3,0"], "usage: --in has no area"),
            (["report", "--catalogue", "depth", "--region", "1,2,0,3"], "usage: --region has no area"),
            (["report", "--catalogue", "depth", "--region", "1,2,3,-1"], "usage: --region has no area"),
            (["report", "--catalogue", "depth", "--probe", "1.5,2"], "usage: --probe takes 2 integers separated by commas, not '1.5,2'"),
            (["report", "--catalogue", "depth", "--probe", "1"], "usage: --probe takes 2 integers separated by commas, not '1'"),
            (["pick", "--from", report.path], "usage: pick needs --at x,y"),
            (["probe", "--image", "x.png"], "usage: probe needs one of --at x,y and --region x,y,w,h"),
            (["probe", "--image", "x.png", "--at", "1,1", "--region", "1,1,2,2"], "usage: probe needs one of --at x,y and --region x,y,w,h"),
            (["probe", "--image", "x.png", "--catalogue", "bars", "--at", "1,1"], "usage: --catalogue names a scene and --image a picture; give one"),
            (["probe", "--at", "1,1"], "usage: probe needs --scene or --catalogue"),
            (["diff", "--actual", "a.png"], "usage: diff needs --reference"),
            (["diff", "--reference", "a.png"], "usage: diff needs --actual"),
            (["diff", "--actual", "a.png", "--reference", "b.png", "--tier", "psnr"], "usage: no tier 'psnr'; one of exact, near, flip"),
            (["diff", "--actual", "a.png", "--reference", "b.png", "--tier", "flip"], "usage: --tier flip needs --mean and --p99"),
            (["diff", "--actual", "a.png", "--reference", "b.png", "--tier", "flip", "--mean", "0.1"], "usage: --tier flip needs --mean and --p99"),
            (["diff", "--actual", "a.png", "--reference", "b.png", "--mean", "0.1"], "usage: --mean belongs to --tier flip"),
            (["diff", "--actual", "a.png", "--reference", "b.png", "--tier", "exact", "--p99", "0.1"], "usage: --p99 belongs to --tier flip"),
            (["verify"], "usage: verify needs --from"),
        ]
        for (arguments, message) in cases {
            let ran = try await Self.run(arguments)
            #expect(ran.code == 2 && ran.errorCode == "usage" && ran.message == message, "\(arguments): \(ran.message)")
            #expect(ran.json["result"] == .null && ran.outputs.isEmpty)
        }
    }

    @Test func `E-RPT-9 unreadable input exits 2`() async throws {
        let directory = try ReportFixtures.directory("unreadable")
        func file(_ name: String, _ text: String) throws -> String {
            let url = directory.appendingPathComponent(name)
            try Data(text.utf8).write(to: url)
            return url.path
        }
        let (_, report, _) = try Self.rendered(Self.stack, in: "unreadable-report")
        let future = try file("future.report.json", String(decoding: try ReportFixtures.edited(try Data(contentsOf: report), "version") { _ in .int(FrameReport.version + 1) }, as: UTF8.self))
        let cases: [([String], String, String)] = [
            (["report", "--scene", directory.appendingPathComponent("absent.json").path], "readFailed", "cannot read absent.json: "),
            (["report", "--scene", try file("not.json", "{\"format\": \"other\"}")], "engine", "invalid scene file at format: expected \"hearth-scene\""),
            (["report", "--scene", try file("new.json", "{\"format\": \"hearth-scene\", \"version\": 99}")], "engine", "unsupported scene file version 99"),
            (["report", "--from", future], "unsupportedReportVersion", "unsupported frame report version \(FrameReport.version + 1)"),
            (["verify", "--from", directory.appendingPathComponent("absent.report.json").path], "readFailed", "cannot read absent.report.json: "),
            (["pick", "--from", try file("bad.report.json", "[]"), "--at", "1,1"], "invalidReport", "invalid frame report at file: expected an object"),
            (["probe", "--image", try file("text.png", "not a png"), "--at", "0,0"], "png", "text.png is not a PNG the harness wrote: signature"),
            (["probe", "--image", directory.appendingPathComponent("absent.png").path, "--at", "0,0"], "readFailed", "cannot read absent.png: "),
            (["report", "--catalogue", "bars", "--out", try file("blocked", "x") + "/report.json"], "writeFailed", "cannot write blocked: "),
        ]
        for (arguments, code, message) in cases {
            let ran = try await Self.run(arguments)
            #expect(ran.code == 2 && ran.errorCode == code && ran.message.hasPrefix(message), "\(arguments): \(ran.message)")
        }
    }

    @Test func `E-RPT-9 a command that needs a GPU exits 3 without one`() async throws {
        let directory = try ReportFixtures.directory("no-gpu")
        let out = directory.appendingPathComponent("out")
        let scene = try Self.sceneFile(FrameDescription(), in: "no-gpu-scene")
        let reference = directory.appendingPathComponent("reference.png")
        try Data(PNGEncoder.encode(try PixelImage(width: 64, height: 32, filledWith: .black))).write(to: reference)
        let report = directory.appendingPathComponent("r.json")
        let needing: [[String]] = [
            ["render", "--catalogue", "bars", "--out", out.path],
            ["render", "--scene", scene.path, "--out", out.path],
            ["probe", "--catalogue", "bars", "--at", "1,1"],
            ["probe", "--scene", scene.path, "--region", "0,0,2,2"],
            ["report", "--catalogue", "bars", "--probe", "1,1", "--out", report.path],
            ["report", "--catalogue", "bars", "--region", "0,0,2,2", "--out", report.path],
            ["report", "--catalogue", "bars", "--reference", reference.path, "--out", report.path],
            ["report", "--scene", scene.path, "--probe", "1,1", "--summary"],
        ]
        for arguments in needing {
            let ran = try await Self.run(arguments)
            #expect(ran.code == 3 && ran.errorCode == "noGPU" && !ran.ok, "\(arguments): \(ran.message)")
            #expect(ran.message == "this command needs a Metal device and there is none" && ran.outputs.isEmpty && ran.json["result"] == .null)
        }
        // Nothing was written: not the directory, not the report.
        #expect(try Self.files(in: directory) == ["reference.png"])
        // What needs no device has none to miss: a report read from its file answers every query.
        let (_, stored, _) = try Self.rendered(Self.stack, in: "no-gpu-report")
        for query in [["--id", "sprite:1"], ["--at", "12,12"], ["--in", "0,0,48,32"], ["--summary"], []] {
            let ran = try await Self.run(["report", "--from", stored.path] + query)
            #expect(ran.code == 0 && ran.result["observed"] == .bool(true), "\(query): \(ran.message)")
        }
        #expect(try await Self.run(["pick", "--from", stored.path, "--at", "12,12"]).code == 0)
        #expect(try await Self.run(["verify", "--from", stored.path]).code == 0)
        // A usage error is a usage error with or without a device: the flag is refused before one is asked for.
        #expect(try await Self.run(["report", "--from", stored.path, "--probe", "1,1"]).code == 2)
        #expect(ReportFixtures.noGPU.device == nil && !ReportFixtures.noGPU.isAvailable)
    }

    @Test func `E-RPT-9 a texture name that leaves the textures directory is refused`() async throws {
        let textures = try ReportFixtures.directory("textures")
        for name in ["../x", "/etc/x", "a/../../x", "a//b", "./a", "a/."] {
            let scene = try Self.sceneFile(FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: TextureID(name))]), in: "unsafe")
            let ran = try await Self.run(["report", "--scene", scene.path, "--textures", textures.path])
            #expect(ran.code == 2 && ran.errorCode == "unsafeTextureName", "\(name): \(ran.message)")
            #expect(ran.message == "texture name '\(name)' leaves the textures directory")
        }
        // Without a directory no name is joined to one: the engine refuses the frame for the texture it lacks.
        let scene = try Self.sceneFile(FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: "../x")]), in: "unsafe")
        let ran = try await Self.run(["report", "--scene", scene.path])
        #expect(ran.code == 1 && ran.message == "missing texture '../x'")
        #expect(try Self.files(in: textures).isEmpty)
    }

    @Test func `E-RPT-9 textures come from the directory before the corpus`() async throws {
        let textures = try ReportFixtures.directory("textures-first")
        let frame = FrameDescription(
            quads: [Quad(x: 0, y: 0, width: 8, height: 8, texture: "depth/animal"), Quad(x: 8, y: 0, width: 8, height: 8, texture: "depth/coat")],
            sprites: [
                Sprite(
                    rect: PixelRect(x: 16, y: 0, width: 8, height: 8), stack: [.slot("s"), .layer(SpriteLayer(fill: .color(.red)))],
                    inserts: [Sprite.Insert(slot: "s", layer: SpriteLayer(fill: .region("depth/animal", "green", .nearest)))]),
            ])
        let scene = try Self.sceneFile(frame, in: "textures-scene")
        func sizes(_ arguments: [String]) async throws -> [Int?] {
            let ran = try await Self.run(["report", "--scene", scene.path] + arguments)
            #expect(ran.code == 0, "\(ran.message)")
            let bytes = Data(SceneJSON.object(Ran.object(ran.result["report"])).written())
            return try FrameReport(data: bytes).intended.drawables.map { $0.layers[0].draw?.texture?.pageWidth }
        }
        // From the corpus: the animal is 8 wide and has no region, so the sprite's insert cannot be drawn.
        let corpus = try await Self.run(["report", "--scene", scene.path])
        #expect(corpus.code == 1 && corpus.message == "texture 'depth/animal' has no region 'green'")
        // From the directory: the 64-wide atlas under the animal's name; the coat still from the corpus.
        try FileManager.default.createDirectory(at: textures.appendingPathComponent("depth"), withIntermediateDirectories: true)
        try TextureFixtures.neighbourAtlas().write(to: textures.appendingPathComponent("depth/animal.ktx2"))
        #expect(try await sizes(["--textures", textures.path]) == [64, 32, 64])
        // A container that is not one is the engine's refusal, exit 1.
        try Data("not ktx2".utf8).write(to: textures.appendingPathComponent("depth/coat.ktx2"))
        let broken = try await Self.run(["report", "--scene", scene.path, "--textures", textures.path])
        #expect(broken.code == 1 && broken.errorCode == "engine" && broken.message.hasPrefix("malformed texture container"))
    }

    @Test func `E-RPT-9 a scene file of one view needs no view and of two it does`() async throws {
        let frame = FrameDescription(quads: [Quad(x: 1, y: 2, width: 3, height: 4, color: .red)])
        let one = try Self.sceneFile(frame, in: "one-view")
        let single = try await Self.run(["report", "--scene", one.path, "--id", "quad:0"])
        #expect(single.code == 0 && Ran.object(Ran.object(single.result["entry"])["intended"])["id"] == .string("quad:0"))
        #expect(Ran.object(single.result["entry"])["observed"] == .null)
        let named = try await Self.run(["report", "--scene", one.path, "--view", "main"])
        let scene = Ran.object(Ran.object(named.result["report"])["scene"])
        #expect(scene["name"] == .string("scene") && scene["view"] == .string("main") && scene["source"] == .string("file") && scene["time"] == .null)
        let two = try Self.sceneFile(frame, views: ["day", "night"], in: "two-views")
        let night = try await Self.run(["report", "--scene", two.path, "--view", "night"])
        #expect(night.code == 0 && Ran.object(Ran.object(night.result["report"])["scene"])["view"] == .string("night"))
        #expect(try await Self.run(["report", "--scene", two.path]).code == 2)
    }

    @Test func `E-RPT-9 verify without an observed half`() async throws {
        let directory = try ReportFixtures.directory("verify-intended")
        let out = directory.appendingPathComponent("bars.report.json")
        #expect(try await Self.run(["report", "--catalogue", "bars", "--out", out.path]).code == 0)
        // Skipped is not passed.
        let strict = try await Self.run(["verify", "--from", out.path])
        #expect(strict.code == 1 && strict.errorCode == "verificationFailed" && strict.message == "failed checks: observed")
        #expect(strict.checks["observed"] == "the report has no observed half; --intended-only accepts that")
        #expect(strict.checks["schema"] == .some(nil) && strict.checks["reader"] == .some(nil) && strict.checks.count == 3)
        let skipped = SceneJSON.array(["hashes", "idMapInReport", "observedInsideIntended"].map { .string($0) })
        // The scene's statements about colours and what is visible need the observed half too (E-PROOF-4, HE-28).
        let unobserved = SceneJSON.array(["hashes", "idMapInReport", "observedInsideIntended", "intent"].map { .string($0) })
        #expect(strict.result["skipped"] == unobserved)
        let lenient = try await Self.run(["verify", "--from", out.path, "--intended-only"])
        #expect(lenient.code == 0 && lenient.checks == ["schema": nil, "reader": nil] && lenient.result["skipped"] == unobserved)
        // A file that is not a report fails the two checks that can run, with or without the switch.
        let broken = directory.appendingPathComponent("broken.report.json")
        try ReportFixtures.edited(try Data(contentsOf: out), "scene/name") { _ in .int(3) }.write(to: broken)
        for arguments in [["verify", "--from", broken.path], ["verify", "--from", broken.path, "--intended-only"]] {
            let ran = try await Self.run(arguments)
            #expect(ran.code == 1 && ran.message == "failed checks: schema, reader" && ran.result["skipped"] == skipped)
            #expect(ran.checks["schema"] == "invalid frame report at scene.name: expected string")
            #expect(ran.checks["reader"] == "invalid frame report at scene.name: expected a string")
        }
    }

    @Test func `E-RPT-9 the output is canonical`() async throws {
        let (_, report, _) = try Self.rendered(Self.stack, in: "canonical")
        let commands: [[String]] = [
            ["report", "--catalogue", "parts", "--time", "2.25"], ["report", "--from", report.path, "--summary"],
            ["pick", "--from", report.path, "--at", "12,12"], ["verify", "--from", report.path], ["verify"], ["nothing"],
            ["probe", "--image", report.deletingLastPathComponent().appendingPathComponent("frame.png").path, "--region", "0,0,4,4"],
        ]
        for arguments in commands {
            // `run` holds every output to the canonical spelling; here, that a second run prints the same bytes.
            let first = try await Self.run(arguments)
            let second = try await Self.run(arguments)
            #expect(first.bytes == second.bytes && first.code == second.code, "\(arguments)")
            #expect(first.bytes.last == 0x0A && first.bytes.first == 0x7B)
        }
        // Keys in byte order, as the scene file's writer sorts them.
        let text = String(decoding: try await Self.run(["verify"]).bytes, as: UTF8.self)
        let keys = ["\"command\"", "\"error\"", "\"ok\"", "\"outputs\"", "\"result\""].compactMap { text.range(of: $0)?.lowerBound }
        #expect(keys.count == 5 && keys == keys.sorted())
    }

    @Test func `E-RPT-9 every HarnessError has a code an exit code and a message`() {
        let all: [HarnessError] = [
            .invalidReport(path: "a", reason: "b"), .unsupportedReportVersion(2),
            .sizeMismatch(width: 1, height: 2, expectedWidth: 3, expectedHeight: 4), .unknownMapID(5), .outsideTarget("pixel (1, 2)"),
            .unknownID("quad:1"), .usage("why"), .noGPU, .readFailed("f"), .writeFailed("d"), .unsafeTextureName("../x"),
            .differenceOverTolerance("v"), .verificationFailed(["schema", "hashes"]), .engine(.noDevice),
            .golden(.evidenceName("x.actual")), .png("x.png", .signature), .invalidReceipt(path: "ids", reason: "missing"),
            .receiptIncomplete("1 test(s) skipped"), .referenceNotApproved("a.png: no approval record"), .oracle(.dirtyExport),
        ]
        var codes = [String]()
        for error in all {
            // Exhaustive: a new case does not compile until it is listed here and above.
            switch error {
            case .invalidReport, .unsupportedReportVersion, .sizeMismatch, .unknownMapID, .outsideTarget, .unknownID, .usage, .noGPU,
                .readFailed, .writeFailed, .unsafeTextureName, .differenceOverTolerance, .verificationFailed, .engine, .golden, .png,
                .invalidReceipt, .receiptIncomplete, .referenceNotApproved, .oracle:
                codes.append(error.code)
            }
            #expect(!error.message.isEmpty && [1, 2, 3].contains(error.exitCode))
        }
        #expect(codes == [
            "invalidReport", "unsupportedReportVersion", "sizeMismatch", "unknownMapID", "outsideTarget", "unknownID", "usage", "noGPU",
            "readFailed", "writeFailed", "unsafeTextureName", "differenceOverTolerance", "verificationFailed", "engine", "golden", "png",
            "invalidReceipt", "receiptIncomplete", "referenceNotApproved", "oracle",
        ])
        #expect(Set(codes).count == all.count)
        #expect(all.map(\.exitCode) == [2, 2, 1, 1, 1, 1, 2, 3, 2, 2, 2, 1, 1, 1, 2, 2, 2, 1, 1, 2])
        #expect(all.map(\.message) == [
            "invalid frame report at a: b", "unsupported frame report version 2", "1x2 where the target is 3x4",
            "the id map holds id 5, which the report has no drawable for", "pixel (1, 2) is outside the target",
            "the report holds no drawable 'quad:1'", "usage: why", "this command needs a Metal device and there is none",
            "cannot read f", "cannot write d", "texture name '../x' leaves the textures directory",
            "the difference is over the tolerance: v", "failed checks: schema, hashes", "no Metal device",
            "\(GoldenError.evidenceName("x.actual"))", "x.png is not a PNG the harness wrote: signature",
            "invalid receipt at ids: missing", "the receipt is rejected: 1 test(s) skipped", "not approved: a.png: no approval record",
            "the oracle tier is not vendored: the export was built from a tree with uncommitted changes",
        ])
        // Which of the engine's and the comparison's refusals are unreadable input, and which a failure of what was asked.
        #expect(HarnessError.engine(.invalidSceneFile(path: "p", reason: "r")).exitCode == 2 && HarnessError.engine(.unsupportedSceneVersion(9)).exitCode == 2)
        #expect(HarnessError.engine(.missingTexture("t")).exitCode == 1 && HarnessError.engine(.gpuFailure("g")).exitCode == 1)
        #expect(HarnessError.golden(.referenceReadFailed("f")).exitCode == 2 && HarnessError.golden(.unreadableReference("f", .truncated)).exitCode == 2)
        #expect(HarnessError.golden(.sizeMismatch(actualWidth: 1, actualHeight: 1, expectedWidth: 2, expectedHeight: 2)).exitCode == 1)
        #expect(HarnessError.golden(.artifactWriteFailed("d")).exitCode == 1)
    }

    // MARK: E-RPT-2 through the tool

    @Test func `E-RPT-2 two runs of one scene file give one report`() async throws {
        let frame = try HarnessScene.depth().frame(EngineTime(seconds: 0.75))
        let scene = try Self.sceneFile(frame, target: RenderTarget(width: 128, height: 64), in: "file-twice")
        let first = try await Self.run(["report", "--scene", scene.path])
        let second = try await Self.run(["report", "--scene", scene.path])
        #expect(first.code == 0 && first.bytes == second.bytes, "\(first.message)")
        // The same frame from the catalogue is the same intended half, but for where it came from.
        let report = try FrameReport(data: Data(SceneJSON.object(Ran.object(first.result["report"])).written()))
        let catalogue = try await ReportFixtures.catalogue("depth", time: 0.75).report
        #expect(report.intended == catalogue.intended && report.scene.sha256 == catalogue.scene.sha256)
        #expect(report.scene.source == .file && report.scene.time == nil && catalogue.scene.time == 0.75)
        #expect(try report.intendedBytes() != (try catalogue.intendedBytes()))
        // Another copy of the file, elsewhere and in another layout, is the same scene.
        let copy = try ReportFixtures.directory("file-copy").appendingPathComponent("scene.json")
        try Data((String(decoding: try Data(contentsOf: scene), as: UTF8.self) + "\n\n").utf8).write(to: copy)
        #expect(try await Self.run(["report", "--scene", copy.path]).bytes == first.bytes)
    }

    @Test func `E-RPT-2 times 0 negative and very large`() async throws {
        var seen = Set<Data>()
        for time in ["0", "-3.5", "1e12", "1000000000000.5", "0.1"] {
            let first = try await Self.run(["report", "--catalogue", "depth", "--time", time])
            let second = try await Self.run(["report", "--catalogue", "depth", "--time", time])
            #expect(first.code == 0 && first.bytes == second.bytes, "\(time): \(first.message)")
            let written = Ran.object(Ran.object(first.result["report"])["scene"])["time"]
            #expect(written == .double(try #require(Double(time))), "\(time)")
            seen.insert(first.bytes)
        }
        #expect(seen.count == 5)
        // No time is time 0.
        let none = try await Self.run(["report", "--catalogue", "depth"])
        #expect(none.bytes == (try await Self.run(["report", "--catalogue", "depth", "--time", "0"]).bytes))
        for time in ["nan", "inf", "-inf", "infinity"] {
            #expect(try await Self.run(["report", "--catalogue", "depth", "--time", time]).code == 2)
        }
    }

    @Test(.requiresGPU) func `E-RPT-2 two runs on one GPU give one observed half`() async throws {
        let first = try ReportFixtures.directory("run-one")
        let second = try ReportFixtures.directory("another-run-entirely")
        for scene in ["depth", "overlay"] {
            for directory in [first, second] {
                let ran = try await Self.run(["render", "--catalogue", scene, "--time", "1.5", "--out", directory.path], gpu: HarnessGPU.current)
                #expect(ran.code == 0, "\(ran.message)")
            }
            for name in ["\(scene)-main.png", "\(scene)-main.ids.png", "\(scene)-main.report.json"] {
                let a = try Data(contentsOf: first.appendingPathComponent(name))
                #expect(a == (try Data(contentsOf: second.appendingPathComponent(name))), "\(name)")
            }
            // No path in the report: neither directory's name, nor the folder both lie in.
            let text = String(decoding: try Data(contentsOf: first.appendingPathComponent("\(scene)-main.report.json")), as: UTF8.self)
            #expect(!text.contains(first.lastPathComponent) && !text.contains(second.lastPathComponent))
            #expect(!text.contains("hearth-report-") && !text.contains("/var/") && !text.contains("/Users/") && !text.contains("/private/"))
        }
    }

    @Test(.requiresGPU) func `E-RPT-2 the report holds no path date or host`() async throws {
        let directory = try ReportFixtures.directory("no-path")
        let ran = try await Self.run(["render", "--catalogue", "parts", "--time", "1", "--out", directory.path], gpu: HarnessGPU.current)
        let printed = String(decoding: ran.bytes, as: UTF8.self)
        let report = String(decoding: try Data(contentsOf: directory.appendingPathComponent("parts-main.report.json")), as: UTF8.self)
        for text in [printed, report] {
            #expect(!text.contains(directory.lastPathComponent) && !text.contains(NSTemporaryDirectory()) && !text.contains(NSUserName()))
            #expect(!text.contains(ProcessInfo.processInfo.hostName))
            #expect(Self.dateShape(in: text) == nil, "a date or a time of day")
            // The hashes are in it, and are what the search leaves out.
            #expect(text.range(of: Self.hashShape, options: .regularExpression) != nil)
        }
        // The control: the search finds each shape of a date in text like the report's, and none in a hash.
        let shapes = [
            ("2026-12-03", "2026-12-03"), ("2026/12/03", "2026/12/03"), ("20261203", "20261203"), ("20261203T141813", "20261203"),
            ("1999-01-31", "1999-01-31"), ("2026-12-03T14:18:13Z", "2026-12-03"), ("14:18:13", "14:18"), ("09:05", "09:05"),
        ]
        for (dated, found) in shapes {
            #expect(Self.dateShape(in: "{\"gpu\": \"Apple M1 Pro\", \"at\": \"\(dated)\", \"x\": 12.5}") == found, "\(dated)")
        }
        let digits = String(String(repeating: "2026120314181320261203", count: 3).prefix(64))
        let plain = [
            "\"sha256\": \"\(digits)\"", "\"x\": 0.20261203", "\"id\": \"sprite:6\"", "[202, 20, 26]", "\"mean\": 20261203.5", "2026-13-03",
            "2026-12-32", "2026-12/03", "120261203", "202612031", "\"x\": 12", "24:00", "",
        ]
        for text in plain {
            #expect(Self.dateShape(in: text) == nil, "\(text)")
        }
        // A hash with a date beside it hides only itself.
        #expect(Self.dateShape(in: "\(digits) 2026-12-03") == "2026-12-03")
        // The one thing of the machine in it is the GPU's name, in the observed half only.
        let decoded = try FrameReport(data: Data(report.utf8))
        #expect(decoded.observed?.gpu == HarnessGPU.current.device?.name)
        #expect(!String(decoding: try decoded.intendedBytes(), as: UTF8.self).contains(try #require(decoded.observed?.gpu)))
    }

    @Test(.requiresGPU) func `E-RPT-2 the intended half with a device is the one without`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        for scene in try HarnessScene.catalogue() {
            for time in [0, 1.5] {
                let with = try await ReportFixtures.catalogue(scene.name, time: time, gpu: HarnessGPU.current, renderer: renderer)
                let without = try await ReportFixtures.catalogue(scene.name, time: time)
                #expect(with.report.observed != nil && without.report.observed == nil && with.image != nil && with.idImage != nil)
                #expect(try with.report.intendedBytes() == (try without.report.intendedBytes()), "\(scene.name) at \(time)")
            }
        }
    }

    // MARK: E-RPT-4, -6, -7, -8 through the tool

    @Test func `E-RPT-4 verify fails on a report whose observed box leaves its quad`() async throws {
        let (directory, report, value) = try Self.rendered(Self.stack, in: "verify-moved")
        #expect(try await Self.run(["verify", "--from", report.path]).code == 0)
        // The same observation against a quad three pixels to the right: sprite 2 is seen left of where it is meant.
        var moved = value
        moved.intended.drawables[2].bounds?.minX += 3
        moved.intended.drawables[2].bounds?.maxX += 3
        let other = directory.appendingPathComponent("moved.report.json")
        try moved.encoded().write(to: other)
        let ran = try await Self.run(["verify", "--from", other.path])
        #expect(ran.code == 1 && ran.errorCode == "verificationFailed" && ran.message == "failed checks: observedInsideIntended")
        #expect(ran.checks["observedInsideIntended"] == "failed checks: sprite:2")
        #expect(ran.checks["hashes"] == .some(nil) && ran.checks["idMapInReport"] == .some(nil) && ran.checks.count == 5)
    }

    @Test func `E-RPT-8 verify refuses an id map that is not the one of the report`() async throws {
        let (directory, report, value) = try Self.rendered(Self.stack, in: "verify-map")
        let map = directory.appendingPathComponent("frame.ids.png")
        let original = try Data(contentsOf: map)
        // Another frame's map, of the right size: the hash says it is not this report's.
        let other = try ReportFixtures.idImage(try ReportObservedTests.report([(0, 0, 8, 8)]).intended, target: value.scene.target)
        try Data(PNGEncoder.encode(other)).write(to: map)
        var ran = try await Self.run(["verify", "--from", report.path])
        #expect(ran.code == 1 && ran.message == "failed checks: hashes")
        #expect(ran.checks["hashes"]??.hasPrefix("invalid frame report at observed.idMap.sha256: frame.ids.png beside the report hashes to ") == true)
        // A map holding an id the report has no entry for: every id one too high.
        let high = try ReportObservedTests.image(IDMap(image: try PNGDecoder.decode([UInt8](original))).ids.map { $0 == 0 ? 0 : $0 + 1 }, target: value.scene.target)
        try Data(PNGEncoder.encode(high)).write(to: map)
        ran = try await Self.run(["verify", "--from", report.path])
        #expect(ran.code == 1 && ran.message == "failed checks: hashes, idMapInReport")
        #expect(ran.checks["idMapInReport"] == "the id map holds id 4, which the report has no drawable for")
        // A map of another size, one that is not a PNG, and none at all.
        try Data(PNGEncoder.encode(try PixelImage(width: 4, height: 4, filledWith: .clear))).write(to: map)
        ran = try await Self.run(["verify", "--from", report.path])
        #expect(ran.checks["idMapInReport"] == "4x4 where the target is 48x32")
        try Data("not a png".utf8).write(to: map)
        ran = try await Self.run(["verify", "--from", report.path])
        #expect(ran.checks["idMapInReport"] == "frame.ids.png is not a PNG the harness wrote: signature")
        try FileManager.default.removeItem(at: map)
        ran = try await Self.run(["verify", "--from", report.path])
        #expect(ran.code == 1 && ran.checks["hashes"]??.hasPrefix("cannot read frame.ids.png: ") == true)
        // The image is held to its hash as the map is.
        try original.write(to: map)
        #expect(try await Self.run(["verify", "--from", report.path]).code == 0)
        try Data(PNGEncoder.encode(try PixelImage(width: 48, height: 32, filledWith: .red))).write(to: directory.appendingPathComponent("frame.png"))
        ran = try await Self.run(["verify", "--from", report.path])
        #expect(ran.message == "failed checks: hashes" && ran.checks["hashes"]??.contains("observed.image.sha256: frame.png") == true)
    }

    @Test func `E-RPT-7 the tool answers queries by id point and region`() async throws {
        let (_, report, _) = try Self.rendered(Self.stack, in: "queries")
        func ids(_ json: SceneJSON?) -> [SceneJSON?] {
            Ran.array(json).map { Ran.object(Ran.object($0)["intended"])["id"] }
        }
        let byID = try await Self.run(["report", "--from", report.path, "--id", "sprite:1"])
        #expect(Ran.object(Ran.object(byID.result["entry"])["intended"])["mapId"] == .int(2))
        #expect(Ran.object(Ran.object(byID.result["entry"])["observed"])["id"] == .string("sprite:1"))
        let at = try await Self.run(["report", "--from", report.path, "--at", "12.5,12.5"])
        #expect(ids(at.result["at"]) == [.string("sprite:1"), .string("sprite:0")] && at.result["report"] == nil)
        let within = try await Self.run(["report", "--from", report.path, "--in", "28,0,10,10", "--at", "40,30"])
        #expect(ids(within.result["in"]) == [.string("sprite:2")] && ids(within.result["at"]).isEmpty && within.result["at"] == .array([]))
        // pick: the entries under the point, and the map's topmost, read from the file beside the report.
        let pick = try await Self.run(["pick", "--from", report.path, "--at", "12.5,12.5"])
        #expect(pick.result["entries"] == .array([.string("sprite:1"), .string("sprite:0")]) && pick.result["topmost"] == .string("sprite:1"))
        #expect(pick.result["observed"] == .bool(true))
        let nothing = try await Self.run(["pick", "--from", report.path, "--at", "40,30"])
        #expect(nothing.result["entries"] == .array([]) && nothing.result["topmost"] == .null)
        let edge = try await Self.run(["pick", "--from", report.path, "--at", "47.9,31.9"])
        #expect(edge.code == 0)
        // Without a map there is no topmost, and pick says it looked at none.
        let described = try await Self.run(["pick", "--catalogue", "depth", "--at", "20,20"])
        #expect(described.result["entries"] == .array([.string("sprite:5"), .string("sprite:6")]) && described.result["topmost"] == .null)
        #expect(described.result["observed"] == .bool(false))
        // A map with an id the report lacks is refused by pick as by measure; a missing map cannot be read.
        let map = report.deletingLastPathComponent().appendingPathComponent("frame.ids.png")
        try Data(PNGEncoder.encode(try ReportObservedTests.image([Int](repeating: 9, count: 48 * 32)))).write(to: map)
        let foreign = try await Self.run(["pick", "--from", report.path, "--at", "1,1"])
        #expect(foreign.code == 1 && foreign.errorCode == "unknownMapID")
        try FileManager.default.removeItem(at: map)
        #expect(try await Self.run(["pick", "--from", report.path, "--at", "1,1"]).errorCode == "readFailed")
    }

    @Test func `E-RPT-6 a file that is not a PNG of the harness is refused`() async throws {
        let directory = try ReportFixtures.directory("png")
        let image = try ReportObservedTests.canvas()
        let good = directory.appendingPathComponent("good.png")
        let bytes = PNGEncoder.encode(image)
        try Data(bytes).write(to: good)
        func write(_ name: String, _ data: [UInt8]) throws -> String {
            let url = directory.appendingPathComponent(name)
            try Data(data).write(to: url)
            return url.path
        }
        let truncated = try write("truncated.png", Array(bytes.dropLast(20)))
        var flipped = bytes
        flipped[bytes.count - 30] ^= 0xFF
        let corrupt = try write("corrupt.png", flipped)
        // As the actual image the reader's fault is the answer; as the reference, the store's refusal carrying it.
        for path in [truncated, corrupt, try write("empty.png", [])] {
            let actual = try await Self.run(["diff", "--actual", path, "--reference", good.path])
            #expect(actual.code == 2 && actual.errorCode == "png", "\(path): \(actual.message)")
            let reference = try await Self.run(["diff", "--actual", good.path, "--reference", path])
            #expect(reference.code == 2 && reference.errorCode == "golden", "\(path): \(reference.message)")
        }
        // A reference is read the one way a reference is read: evidence of a comparison is not one, under any of its names.
        for name in ["shot.actual.png", "shot.expected.png", "shot.over-1E232B.png", "shot.ACTUAL.png", "shot.at-base.png", "shot.diff.png", "shot.flip.png"] {
            let evidence = try write(name, bytes)
            let ran = try await Self.run(["diff", "--actual", good.path, "--reference", evidence])
            #expect(ran.code == 2 && ran.errorCode == "golden", "\(name): \(ran.message)")
            #expect(ran.message == "\(GoldenError.evidenceName(String(name.dropLast(4))))")
            // As the actual image the same file is what it is: pixels.
            #expect(try await Self.run(["diff", "--actual", evidence, "--reference", good.path]).code == 0)
        }
        let absent = try await Self.run(["diff", "--actual", good.path, "--reference", directory.appendingPathComponent("absent.png").path])
        #expect(absent.code == 2 && absent.errorCode == "golden")
        for name in ["reference.dat", "refe rence.png", "reference"] {
            let ran = try await Self.run(["diff", "--actual", good.path, "--reference", try write(name, bytes)])
            #expect(ran.code == 2 && ran.message == "usage: a reference is <name>.png, its name of letters, digits, '-', '_' and '.'")
        }
        // Images of two sizes do not diff: the comparison's own error, exit 1.
        let small = try write("small.png", PNGEncoder.encode(try ReportObservedTests.canvas(16, 16)))
        let sizes = try await Self.run(["diff", "--actual", good.path, "--reference", small])
        #expect(sizes.code == 1 && sizes.errorCode == "golden" && sizes.json["result"] == .null)
        #expect(sizes.message == "\(GoldenError.sizeMismatch(actualWidth: 32, actualHeight: 16, expectedWidth: 16, expectedHeight: 16))")
    }

    @Test func `E-RPT-6 the tool probes a picture and diffs by tier`() async throws {
        let directory = try ReportFixtures.directory("probe")
        let reference = try ReportObservedTests.canvas()
        let actual = ReportObservedTests.planted(reference, [((2, 2, 4, 4), 40), ((20, 8, 2, 6), 10)])
        let (a, r) = (directory.appendingPathComponent("a.png"), directory.appendingPathComponent("r.png"))
        try Data(PNGEncoder.encode(actual)).write(to: a)
        try Data(PNGEncoder.encode(reference)).write(to: r)
        let probe = try await Self.run(["probe", "--image", a.path, "--at", "3,3"])
        #expect(probe.result["probe"] == FrameReportCodec.encode(ObservedReport.Probe(x: 3, y: 3, color: RGBA8(103, 143, 100), id: nil)))
        let region = try await Self.run(["probe", "--image", r.path, "--region", "30,14,10,10"])
        #expect(region.result["region"] == FrameReportCodec.encode(try ObservedReport.region(x: 30, y: 14, width: 2, height: 2, image: reference)))
        let expected = try ImageDifference.compare(actual, reference, tier: .near)
        let near = try await Self.run(["diff", "--actual", a.path, "--reference", r.path])
        #expect(near.code == 1 && near.result["difference"] == FrameReportCodec.encode(expected) && expected.regions.count == 2)
        let same = try await Self.run(["diff", "--actual", r.path, "--reference", r.path, "--tier", "exact"])
        #expect(same.code == 0 && Ran.object(same.result["difference"])["tier"] == .string("exact"))
        // FLIP by the caller's limits: loose passes, tight fails, and says the tier.
        let loose = try await Self.run(["diff", "--actual", a.path, "--reference", r.path, "--tier", "flip", "--mean", "1", "--p99", "1"])
        #expect(loose.code == 0 && Ran.object(loose.result["difference"])["tier"] == .string("flip"))
        let tight = try await Self.run(["diff", "--actual", a.path, "--reference", r.path, "--tier", "flip", "--mean", "0", "--p99", "1"])
        #expect(tight.code == 1 && tight.errorCode == "differenceOverTolerance")
        #expect(try await Self.run(["diff", "--actual", a.path, "--reference", r.path, "--tier", "near"]).bytes == near.bytes)
    }
}
