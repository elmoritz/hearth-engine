import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// The proof rules through the harness tool: the approval check and what `diff` says of its reference
/// (E-PROOF-1), the receipt of a run and the done-check on it (E-PROOF-2, E-HAR-5), and the statements of a
/// catalogue scene at `verify` (E-PROOF-4).
@Suite struct ProofToolTests {
    typealias Ran = ReportToolTests.Ran

    static func run(_ arguments: [String], gpu: HarnessGPU.Availability = ReportFixtures.noGPU, renderer: OffscreenRenderer? = nil) async throws -> Ran {
        try await ReportToolTests.run(arguments, gpu: gpu, renderer: renderer)
    }

    static func strings(_ json: SceneJSON?) -> [String] {
        Ran.array(json).compactMap { Ran.string($0) }
    }

    /// The results of a run as the gate writes them.
    static func results(_ tests: [(String, String)], in folder: URL) throws -> URL {
        let members = Dictionary(uniqueKeysWithValues: tests.map { ($0.0, SceneJSON.string($0.1)) })
        return try ProofFixtures.put(Data(SceneJSON.object(["tests": .object(members)]).written()), "results.json", in: folder)
    }

    /// A reference in `folder` approved at the path an audit of that folder calls it by: the folder's own path.
    @discardableResult static func approved(_ name: String, _ color: RGBA8, in folder: URL) throws -> URL {
        try ProofFixtures.approved(name, color, in: folder, as: "\(folder.path)/\(name)")
    }

    static let passing: [(String, String)] = [
        ("T.A.`E-HAR-1 a red quad reads back where placed`()", "passed"), ("T.A.`E-HAR-2 time is injected`()", "passed"),
        ("T.A.plain()", "passed"),
    ]

    // MARK: E-PROOF-1

    @Test func `E-PROOF-1 the check passes a tree whose references all have matching records`() async throws {
        let folder = try ProofFixtures.folder("tree")
        try Self.approved("a.png", .red, in: folder)
        try Self.approved("gpu/b.png", .green, in: folder)

        let ran = try await Self.run(["verify", "--references", folder.path])

        #expect(ran.code == 0 && ran.ok)
        let listed = Ran.array(ran.result["references"]).map(Ran.object)
        #expect(listed.map { Ran.string($0["file"]) } == ["\(folder.path)/a.png", "\(folder.path)/gpu/b.png"])
        #expect(listed.allSatisfy { $0["approved"] == .bool(true) && $0["detail"] == .null })
        #expect(Ran.string(listed[0]["sha256"]) == ReferenceView.sha256(try ProofFixtures.stored(.red)))
        #expect(ran.result["orphans"] == .array([]))
        // A trailing separator names the same folder; an empty tree has nothing unapproved.
        #expect(try await Self.run(["verify", "--references", folder.path + "/"]).bytes == ran.bytes)
        let empty = try await Self.run(["verify", "--references", try ProofFixtures.folder("empty").path])
        #expect(empty.code == 0 && empty.result["references"] == .array([]))
    }

    @Test func `E-PROOF-1 a reference added without a record fails the check and is named`() async throws {
        let folder = try ProofFixtures.folder("candidate")
        try Self.approved("a.png", .red, in: folder)
        try ProofFixtures.put(try ProofFixtures.stored(.green), "b.png", in: folder)

        let ran = try await Self.run(["verify", "--references", folder.path])

        #expect(ran.code == 1 && ran.errorCode == "referenceNotApproved")
        #expect(ran.message == "not approved: \(folder.path)/b.png: no approval record (b.png.approval.json)")
        let listed = Ran.array(ran.result["references"]).map(Ran.object)
        #expect(listed.map { $0["approved"] } == [.bool(true), .bool(false)])
        #expect(listed[1]["detail"] == .string("no approval record (b.png.approval.json)"))

        // The approved image and its record, copied into another folder of the tree: approved where the owner saw it only.
        let copies = try ProofFixtures.folder("copies")
        let image = try Self.approved("apple-m1/a.png", .red, in: copies)
        #expect(try await Self.run(["verify", "--references", copies.path]).code == 0)
        let copy = try ProofFixtures.put(try Data(contentsOf: image), "apple-m2/a.png", in: copies)
        try FileManager.default.copyItem(at: ReferenceApproval.record(for: image), to: ReferenceApproval.record(for: copy))
        let copied = try await Self.run(["verify", "--references", copies.path])
        #expect(copied.code == 1 && copied.errorCode == "referenceNotApproved")
        #expect(copied.message == "not approved: \(copies.path)/apple-m2/a.png: the record is of the image at another path (\(copies.path)/apple-m1/a.png)")
        #expect(Ran.array(copied.result["references"]).map { Ran.object($0)["approved"] } == [.bool(true), .bool(false)])
    }

    @Test func `E-PROOF-1 a reference changed after its approval and a record without its image fail the check`() async throws {
        let folder = try ProofFixtures.folder("stale")
        let image = try Self.approved("a.png", .red, in: folder)
        #expect(try await Self.run(["verify", "--references", folder.path]).code == 0)
        // The commit that changes the reference and leaves the record of the image it replaced.
        try ProofFixtures.stored(.blue).write(to: image)
        let changed = try await Self.run(["verify", "--references", folder.path])
        #expect(changed.code == 1 && changed.errorCode == "referenceNotApproved")
        #expect(changed.message.hasPrefix("not approved: \(folder.path)/a.png: the record approves another image: its sha256 is "))

        // The image gone and its record left: nothing it could be the record of.
        try FileManager.default.removeItem(at: image)
        let orphaned = try await Self.run(["verify", "--references", folder.path])
        #expect(orphaned.code == 1 && orphaned.message == "not approved: \(folder.path)/a.png.approval.json: a record without its image")
        #expect(Self.strings(orphaned.result["orphans"]) == ["\(folder.path)/a.png.approval.json"])

        // What is not a folder, and flags of the other kinds of verification.
        let absent = try await Self.run(["verify", "--references", folder.appendingPathComponent("absent").path])
        #expect(absent.code == 2 && absent.errorCode == "readFailed")
        let usage: [([String], String)] = [
            (["verify", "--references", folder.path, "--ids", "E-HAR-1"], "usage: --ids does not go with the approval check"),
            (["verify", "--references", folder.path, "--intended-only"], "usage: --intended-only does not go with the approval check"),
            (["verify", "--references", folder.path, "--from", "r.json"], "usage: --from does not go with the approval check"),
            (["verify", "--commit", "abc"], "usage: --commit does not go with a frame report"),
        ]
        for (arguments, message) in usage {
            let ran = try await Self.run(arguments)
            #expect(ran.code == 2 && ran.message == message, "\(arguments)")
        }
    }

    @Test func `E-PROOF-1 diff says whether its reference is approved and --approved refuses a candidate`() async throws {
        let folder = try ProofFixtures.folder("diff")
        let approved = try ProofFixtures.approved("a.png", .red, in: folder)
        let candidate = try ProofFixtures.put(try ProofFixtures.stored(.red), "b.png", in: folder)

        // An approved reference: said so, with its hash, and `--approved` changes nothing.
        let plain = try await Self.run(["diff", "--actual", candidate.path, "--reference", approved.path])
        #expect(plain.code == 0)
        #expect(plain.result["reference"] == .object([
            "sha256": .string(ReferenceView.sha256(try ProofFixtures.stored(.red))), "approved": .bool(true), "detail": .null,
        ]))
        let required = try await Self.run(["diff", "--actual", candidate.path, "--reference", approved.path, "--approved"])
        #expect(required.code == 0 && required.result == plain.result)

        // A candidate is compared and reported as what it is; where approval is required it is refused.
        let lenient = try await Self.run(["diff", "--actual", approved.path, "--reference", candidate.path])
        #expect(lenient.code == 0)
        #expect(Ran.object(lenient.result["reference"])["approved"] == .bool(false))
        #expect(Ran.object(lenient.result["reference"])["detail"] == .string("no approval record (b.png.approval.json)"))
        let strict = try await Self.run(["diff", "--actual", approved.path, "--reference", candidate.path, "--approved"])
        #expect(strict.code == 1 && strict.errorCode == "referenceNotApproved")
        #expect(strict.message == "not approved: b.png: no approval record (b.png.approval.json)")
        #expect(strict.json["result"] == .null)
        // A difference over the tolerance against an approved reference is still a difference.
        let other = try ProofFixtures.put(try ProofFixtures.stored(.green), "c.png", in: folder)
        let differs = try await Self.run(["diff", "--actual", other.path, "--reference", approved.path, "--approved", "--tier", "exact"])
        #expect(differs.code == 1 && differs.errorCode == "differenceOverTolerance")
        #expect(Ran.object(differs.result["reference"])["approved"] == .bool(true))
        // `report` takes the switch only with a reference.
        let alone = try await Self.run(["report", "--catalogue", "bars", "--approved"])
        #expect(alone.code == 2 && alone.message == "usage: --approved is of --reference")
    }

    @Test(.requiresGPU) func `E-PROOF-1 report says whether the reference it measured against is approved`() async throws {
        let folder = try ProofFixtures.folder("report")
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        let gpu = HarnessGPU.current
        try #require(try await Self.run(["render", "--catalogue", "bars", "--out", folder.path, "--stem", "bars"], gpu: gpu, renderer: renderer).code == 0)
        let reference = folder.appendingPathComponent("bars.png")

        let candidate = try await Self.run(["report", "--catalogue", "bars", "--reference", reference.path, "--summary"], gpu: gpu, renderer: renderer)
        #expect(candidate.code == 0 && Ran.object(candidate.result["reference"])["approved"] == .bool(false))
        let refused = try await Self.run(
            ["report", "--catalogue", "bars", "--reference", reference.path, "--summary", "--approved"], gpu: gpu, renderer: renderer)
        #expect(refused.code == 1 && refused.errorCode == "referenceNotApproved")

        let bytes = try Data(contentsOf: reference)
        try ProofFixtures.put(
            ProofFixtures.record(ProofFixtures.members(image: "Tests/References/bars.png", bytes: bytes)), "bars.png.approval.json", in: folder)
        let approved = try await Self.run(
            ["report", "--catalogue", "bars", "--reference", reference.path, "--summary", "--approved"], gpu: gpu, renderer: renderer)
        #expect(approved.code == 0 && Ran.object(approved.result["reference"])["approved"] == .bool(true))
        // Without a reference a report says nothing of one.
        #expect(try await Self.run(["report", "--catalogue", "bars", "--summary"], gpu: gpu, renderer: renderer).result["reference"] == nil)
    }

    // MARK: E-PROOF-2

    @Test(.requiresGPU) func `E-PROOF-2 verify writes the receipt of a run and accepts a complete one`() async throws {
        let folder = try ProofFixtures.folder("run")
        let references = try ProofFixtures.folder("run-references")
        try Self.approved("a.png", .red, in: references)
        try ProofFixtures.put(try ProofFixtures.stored(.green), "b.png", in: references)
        let results = try Self.results(Self.passing, in: folder)
        let file = folder.appendingPathComponent("out/receipt.json")
        let device = try #require(HarnessGPU.current.device)

        let ran = try await Self.run([
            "verify", "--results", results.path, "--receipt", file.path, "--commit", "c569e5a", "--references", references.path,
            "--ids", "E-HAR-1,E-HAR-2",
        ], gpu: HarnessGPU.current)

        #expect(ran.code == 0 && ran.ok)
        let written = try Data(contentsOf: file)
        #expect(ran.outputs.map(\.file) == ["receipt.json"] && ran.outputs.first?.sha256 == ReferenceView.sha256(written))
        let receipt = try Receipt(data: written)
        #expect(receipt.isComplete && receipt.commit == "c569e5a" && receipt.gpu == device.name)
        #expect(receipt.passedIDs == ["E-HAR-1", "E-HAR-2"] && receipt.tests == Receipt.Counts(passed: 3))
        // The image hashes: every stored reference, approved or not. A candidate does not make the run incomplete.
        #expect(receipt.references == [
            Receipt.Reference(file: "\(references.path)/a.png", sha256: ReferenceView.sha256(try ProofFixtures.stored(.red)), approved: true),
            Receipt.Reference(file: "\(references.path)/b.png", sha256: ReferenceView.sha256(try ProofFixtures.stored(.green)), approved: false),
        ])
        #expect(ran.result["complete"] == .bool(true) && ran.result["commit"] == .string("c569e5a"))
        #expect(ran.result["gpu"] == .string(device.name) && ran.result["passed"] == .int(2))
        #expect(ran.result["skipped"] == .array([]) && ran.result["failed"] == .array([]))
        #expect(Self.strings(ran.result["unapproved"]) == ["\(references.path)/b.png"])

        // The same receipt, read: the done-check on a file that exists.
        let read = try await Self.run(["verify", "--receipt", file.path, "--ids", "E-HAR-1"])
        #expect(read.code == 0 && read.outputs.isEmpty && read.result == ran.result)
        // An id the ticket must pass and the run did not have.
        let owed = try await Self.run(["verify", "--receipt", file.path, "--ids", "E-HAR-1,E-PROOF-2"])
        #expect(owed.code == 1 && owed.errorCode == "receiptIncomplete")
        #expect(owed.message == "the receipt is rejected: required and not passed: E-PROOF-2")
    }

    @Test func `E-PROOF-2 a receipt with any skip is written marked incomplete and the done-check rejects it`() async throws {
        let folder = try ProofFixtures.folder("skip")
        // A complete receipt as a file, so that the skip is the only thing wrong with the next one.
        var receipt = ProofReceiptTests.complete()
        let good = try ProofFixtures.put(receipt.encoded(), "good.json", in: folder)
        let accepted = try await Self.run(["verify", "--receipt", good.path, "--ids", "E-HAR-1,E-HAR-2"])
        #expect(accepted.code == 0 && accepted.result["complete"] == .bool(true))
        #expect(accepted.result["gpu"] == .string("Apple M1 Pro") && accepted.result["unapproved"] == .array([]))

        receipt.record(test: "T.G.`E-TEX-3 a region is clamped`()", .skipped)
        let skipped = try ProofFixtures.put(receipt.encoded(), "skipped.json", in: folder)
        let rejected = try await Self.run(["verify", "--receipt", skipped.path])
        #expect(rejected.code == 1 && rejected.errorCode == "receiptIncomplete")
        #expect(rejected.message == "the receipt is rejected: 1 test(s) skipped, which is not passed: E-TEX-3")
        #expect(rejected.result["complete"] == .bool(false) && Self.strings(rejected.result["skipped"]) == ["E-TEX-3"])

        // The mark edited to true: not a receipt, whatever it says.
        let forged = try ProofFixtures.put(try ReportFixtures.edited(receipt.encoded(), "complete") { _ in .bool(true) }, "forged.json", in: folder)
        let refused = try await Self.run(["verify", "--receipt", forged.path])
        #expect(refused.code == 2 && refused.errorCode == "invalidReceipt")
        #expect(refused.message == "invalid receipt at complete: the receipt says true and its content says false")

        // A failed test, from results: the receipt is written all the same, and rejected.
        let results = try Self.results(Self.passing + [("T.A.`E-HAR-3 a hash is stable`()", "failed")], in: folder)
        let file = folder.appendingPathComponent("failed.json")
        let failed = try await Self.run(["verify", "--results", results.path, "--receipt", file.path, "--commit", "c569e5a"])
        #expect(failed.code == 1 && failed.errorCode == "receiptIncomplete" && Self.strings(failed.result["failed"]) == ["E-HAR-3"])
        #expect(failed.message.contains("1 test(s) failed: E-HAR-3"))
        #expect(try Receipt(data: try Data(contentsOf: file)).failedIDs == ["E-HAR-3"])
        #expect(failed.outputs.map(\.file) == ["failed.json"])
    }

    @Test func `E-PROOF-2 results a receipt or flags that cannot be used are refused`() async throws {
        let folder = try ProofFixtures.folder("refused")
        let results = try Self.results(Self.passing, in: folder)
        let file = folder.appendingPathComponent("receipt.json").path
        let odd = try ProofFixtures.put(Data("{\"tests\": {\"T.a()\": \"ok\"}}".utf8), "odd.json", in: folder)
        let cases: [([String], Int32, String)] = [
            (["verify", "--results", results.path], 2, "usage: verify needs --receipt"),
            (["verify", "--results", results.path, "--receipt", file], 2, "usage: verify needs --commit"),
            (["verify", "--results", results.path, "--receipt", file, "--commit", " "], 2, "usage: --commit names no commit"),
            (["verify", "--results", results.path, "--receipt", file, "--commit", "c", "--from", "r.json"], 2,
             "usage: --from does not go with the results of a run"),
            (["verify", "--results", results.path, "--receipt", file, "--commit", "c", "--intended-only"], 2,
             "usage: --intended-only does not go with the results of a run"),
            (["verify", "--receipt", file, "--commit", "c"], 2, "usage: --commit does not go with a receipt that is read"),
            (["verify", "--receipt", file, "--references", folder.path], 2, "usage: --references does not go with a receipt that is read"),
            (["verify", "--results", odd.path, "--receipt", file, "--commit", "c"], 2,
             "invalid receipt at results: tests.T.a(): expected passed, skipped or failed"),
            (["verify", "--results", results.path, "--receipt", file, "--commit", "c", "--references", folder.path + "/absent"], 2, "cannot read absent: "),
            (["verify", "--results", folder.path + "/absent.json", "--receipt", file, "--commit", "c"], 2, "cannot read absent.json: "),
            (["verify", "--receipt", folder.path + "/absent.json"], 2, "cannot read absent.json: "),
            (["verify", "--receipt", results.path], 2, "invalid receipt at format: missing"),
            (["verify", "--receipt", odd.path, "--ids", "E-HAR-1"], 2, "invalid receipt at format: missing"),
        ]
        for (arguments, code, message) in cases {
            let ran = try await Self.run(arguments)
            #expect(ran.code == code && ran.message.hasPrefix(message), "\(arguments): \(ran.message)")
            // Nothing refused left a receipt behind.
            #expect(!FileManager.default.fileExists(atPath: file), "\(arguments)")
        }
        // `--ids` takes catalogue ids and nothing else.
        for ids in ["E-HAR-1,x", "E-HAR-1,", "", "e-har-1", "E-HAR-1 E-HAR-2", "E-HAR-1;E-HAR-2"] {
            let ran = try await Self.run(["verify", "--results", results.path, "--receipt", file, "--commit", "c", "--ids", ids])
            #expect(ran.code == 2 && ran.message.hasPrefix("usage: --ids takes catalogue ids separated by commas, not '"), "\(ids)")
        }
        // A receipt that cannot be written where it is asked for.
        let blocked = try await Self.run(["verify", "--results", results.path, "--receipt", results.path + "/receipt.json", "--commit", "c"])
        #expect(blocked.code == 2 && blocked.errorCode == "writeFailed")
    }

    // MARK: E-HAR-5

    @Test func `E-HAR-5 without a device the receipt file lists every skipped id and is marked incomplete`() async throws {
        let folder = try ProofFixtures.folder("nodevice")
        // What a run without a Metal device reports: the pure tests pass, every GPU test is skipped.
        let results = try Self.results([
            ("T.P.`E-HAR-2 time is injected`()", "passed"), ("T.P.`E-HAR-4 a typed error`()", "passed"),
            ("T.G.`E-HAR-1 a red quad reads back where placed`()", "skipped"), ("T.G.`E-TEX-3 a region is clamped`()", "skipped"),
            ("T.G.`E-TEX-3 control without the region clamp foreign colour appears`()", "skipped"),
            ("T.G.`E-VAL-1 every harness scene renders under validation`()", "skipped"),
        ], in: folder)
        let file = folder.appendingPathComponent("receipt.json")

        let ran = try await Self.run(["verify", "--results", results.path, "--receipt", file.path, "--commit", "c569e5a"], gpu: ReportFixtures.noGPU)

        #expect(ran.code == 1 && ran.errorCode == "receiptIncomplete")
        #expect(ran.message == "the receipt is rejected: it ran on no GPU; 4 test(s) skipped, which is not passed: E-HAR-1, E-TEX-3, E-VAL-1")
        let written = try ProofReceiptTests.json(try Data(contentsOf: file))
        #expect(written["gpu"] == .null && written["complete"] == .bool(false))
        #expect(written["ids"] == .object([
            "passed": .array([.string("E-HAR-2"), .string("E-HAR-4")]),
            "skipped": .array([.string("E-HAR-1"), .string("E-TEX-3"), .string("E-VAL-1")]), "failed": .array([]),
        ]))
        #expect(written["tests"] == .object(["passed": .int(2), "skipped": .int(4), "failed": .int(0)]))
        #expect(written["references"] == .array([]))
        #expect(ran.result["gpu"] == .null && Self.strings(ran.result["skipped"]) == ["E-HAR-1", "E-TEX-3", "E-VAL-1"])
        // Skipped, not failed: no id is listed as failed, and the pure ids did pass.
        #expect(ran.result["failed"] == .array([]) && ran.result["passed"] == .int(2))
    }

    // MARK: E-PROOF-4

    @Test(.requiresGPU) func `E-PROOF-4 verify checks a catalogue scene's statements`() async throws {
        let folder = try ProofFixtures.folder("intent")
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        let gpu = HarnessGPU.current
        for (scene, count) in [("depth", 5), ("bars", 4)] {
            try #require(try await Self.run(["render", "--catalogue", scene, "--time", "1.25", "--out", folder.path], gpu: gpu, renderer: renderer).code == 0)
            let ran = try await Self.run(["verify", "--from", folder.appendingPathComponent("\(scene)-main.report.json").path])
            #expect(ran.code == 0, "\(ran.message)")
            #expect(ran.checks.keys.contains("intent") && ran.checks["intent"] == .some(nil))
            let intent = Ran.array(ran.result["intent"]).map(Ran.object)
            #expect(intent.count == count && intent.allSatisfy { $0["holds"] == .bool(true) && $0["detail"] == .null })
            #expect(intent.compactMap { Ran.string($0["statement"]) } == (try HarnessScene.catalogue().first { $0.name == scene }?.intent.map(\.text)))
        }
        // A scene that carries no statement has no such check.
        try #require(try await Self.run(["render", "--catalogue", "parts", "--out", folder.path], gpu: gpu, renderer: renderer).code == 0)
        let parts = try await Self.run(["verify", "--from", folder.appendingPathComponent("parts-main.report.json").path])
        #expect(parts.code == 0 && !parts.checks.keys.contains("intent") && parts.result["intent"] == nil)
        #expect(!Self.strings(parts.result["skipped"]).contains("intent"))
    }

    /// A scene file named as the catalogue scene `name` is: one green quad over the whole target, of which the
    /// catalogue scene's statements are not true.
    static func sceneFile(named name: String, in folder: URL) throws -> URL {
        let scene = try #require(try HarnessScene.catalogue().first { $0.name == name })
        #expect(!scene.intent.isEmpty)
        let target = scene.target
        let frame = FrameDescription(clearColor: .black, quads: [Quad(x: 0, y: 0, width: Float(target.width), height: Float(target.height), color: .green)])
        return try ProofFixtures.put(try SceneFile(views: [SceneView(name: "main", target: target, frame: frame)]).encoded(), "\(name).json", in: folder)
    }

    @Test(.requiresGPU) func `E-PROOF-4 a rendered scene file named as a catalogue scene is not held to that scene's statements`() async throws {
        let folder = try ProofFixtures.folder("file-rendered")
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        for name in ["bars", "depth"] {
            let scene = try Self.sceneFile(named: name, in: folder)
            try #require(try await Self.run(["render", "--scene", scene.path, "--out", folder.path], gpu: HarnessGPU.current, renderer: renderer).code == 0)
            let report = folder.appendingPathComponent("\(name)-main.report.json")
            let read = try FrameReport(data: try Data(contentsOf: report))
            #expect(read.scene.name == name && read.scene.source == .file && read.observed != nil)

            let ran = try await Self.run(["verify", "--from", report.path])

            #expect(ran.code == 0 && ran.ok, "\(name): \(ran.message)")
            #expect(Set(ran.checks.keys) == ["schema", "reader", "hashes", "idMapInReport", "observedInsideIntended"], "\(name)")
            #expect(ran.result["skipped"] == .array([]) && ran.result["intent"] == nil, "\(name)")
        }
    }

    @Test func `E-PROOF-4 a report of a scene file or of an unknown catalogue name has no statements to check`() async throws {
        let folder = try ProofFixtures.folder("file-reported")
        let measured = ["hashes", "idMapInReport", "observedInsideIntended"]
        // A scene file called what a catalogue scene is called: its report says `file`, and no statement is the file's.
        for name in ["bars", "depth"] {
            let scene = try Self.sceneFile(named: name, in: folder)
            let report = folder.appendingPathComponent("\(name).report.json")
            try #require(try await Self.run(["report", "--scene", scene.path, "--out", report.path]).code == 0)
            let read = try FrameReport(data: try Data(contentsOf: report))
            #expect(read.scene.name == name && read.scene.source == .file)

            let ran = try await Self.run(["verify", "--from", report.path, "--intended-only"])

            #expect(ran.code == 0 && ran.ok, "\(name): \(ran.message)")
            #expect(Set(ran.checks.keys) == ["schema", "reader"] && Self.strings(ran.result["skipped"]) == measured, "\(name)")
            #expect(ran.result["intent"] == nil, "\(name)")
        }

        // A catalogue report whose scene no catalogue has: nothing to hold it to, and that is not a failure.
        let report = folder.appendingPathComponent("catalogue.report.json")
        try #require(try await Self.run(["report", "--catalogue", "depth", "--out", report.path]).code == 0)
        let known = try await Self.run(["verify", "--from", report.path, "--intended-only"])
        #expect(known.code == 0 && known.result["intent"] != nil && Self.strings(known.result["skipped"]) == measured + ["intent"])
        try ReportFixtures.edited(try Data(contentsOf: report), "scene/name") { _ in .string("nowhere") }.write(to: report)
        let read = try FrameReport(data: try Data(contentsOf: report))
        #expect(read.scene.name == "nowhere" && read.scene.source == .catalogue)

        let unknown = try await Self.run(["verify", "--from", report.path, "--intended-only"])

        #expect(unknown.code == 0 && unknown.ok, "\(unknown.message)")
        #expect(Set(unknown.checks.keys) == ["schema", "reader"] && Self.strings(unknown.result["skipped"]) == measured)
        #expect(unknown.result["intent"] == nil)
    }

    @Test(.requiresGPU) func `E-PROOF-4 verify fails on a false statement and quotes it`() async throws {
        let folder = try ProofFixtures.folder("false")
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        try #require(try await Self.run(["render", "--catalogue", "bars", "--out", folder.path], gpu: HarnessGPU.current, renderer: renderer).code == 0)
        let report = folder.appendingPathComponent("bars-main.report.json")
        #expect(try await Self.run(["verify", "--from", report.path]).code == 0)

        // The report of a frame whose red bar is not red: the region the statement names, measured green.
        let original = try Data(contentsOf: report)
        var edited = try ReportFixtures.edited(original, "observed/regions/0/min") { _ in SceneSpelling.color(.green) }
        edited = try ReportFixtures.edited(edited, "observed/regions/0/max") { _ in SceneSpelling.color(.green) }
        try edited.write(to: report)
        let ran = try await Self.run(["verify", "--from", report.path])

        #expect(ran.code == 1 && ran.errorCode == "verificationFailed" && ran.message == "failed checks: intent")
        let quoted = "region 0,0 16x12 is #FF0000FF within 0: its colours run from #00FF00FF to #00FF00FF"
        #expect(ran.checks["intent"] == .some(quoted))
        let intent = Ran.array(ran.result["intent"]).map(Ran.object)
        #expect(intent.map { $0["holds"] } == [.bool(false), .bool(true), .bool(true), .bool(true)])
        #expect(intent[0]["statement"] == .string("region 0,0 16x12 is #FF0000FF within 0") && intent[0]["detail"] == .string(quoted))

        // Two false statements are both quoted.
        var both = try ReportFixtures.edited(edited, "observed/drawables/0/visiblePixels") { _ in .int(0) }
        both = try ReportFixtures.edited(both, "observed/drawables/0/bounds") { _ in .null }
        try both.write(to: report)
        let twice = try await Self.run(["verify", "--from", report.path])
        #expect(twice.code == 1)
        #expect(twice.checks["intent"] == .some(quoted + "; quad:0 is visible: no pixel of the id map names quad:0"))
    }

    @Test func `E-PROOF-4 without an observed half the statements that need it are skipped not passed`() async throws {
        let folder = try ProofFixtures.folder("intended")
        let report = folder.appendingPathComponent("depth.report.json")
        try #require(try await Self.run(["report", "--catalogue", "depth", "--out", report.path]).code == 0)

        let lenient = try await Self.run(["verify", "--from", report.path, "--intended-only"])
        #expect(lenient.code == 0)
        #expect(Self.strings(lenient.result["skipped"]).contains("intent") && !lenient.checks.keys.contains("intent"))
        let intent = Ran.array(lenient.result["intent"]).map(Ran.object)
        // The draw order and the draw count are borne out by the intended half; what is visible is not.
        #expect(intent.map { $0["holds"] } == [.bool(true), .bool(true), .null, .null, .bool(true)])
        #expect(intent[2]["detail"] == .string("sprite:6 is visible: the report has no observed half"))
        // Without the switch the missing half is a failure, as it was.
        let strict = try await Self.run(["verify", "--from", report.path])
        #expect(strict.code == 1 && strict.message == "failed checks: observed")

        // A statement the intended half proves false fails with or without the switch: the scene costing two draws.
        let costly = try ReportFixtures.edited(try Data(contentsOf: report), "intended/sceneDraws") { _ in .int(2) }
        let batches = try ReportFixtures.edited(costly, "intended/batches") { batches in
            guard case .array(let elements)? = batches else { return batches }
            return .array(elements + elements)
        }
        try batches.write(to: report)
        for arguments in [["verify", "--from", report.path, "--intended-only"], ["verify", "--from", report.path]] {
            let ran = try await Self.run(arguments)
            #expect(ran.code == 1 && ran.checks["intent"] == .some("at most 1 scene draws: the scene costs 2"), "\(ran.message) \(ran.checks)")
        }
    }
}
