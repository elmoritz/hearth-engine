import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// E-PROOF-2: the receipt of a run, as a value and as its file. Skipped is not passed.
@Suite struct ProofReceiptTests {
    static let gpu = "Apple M1 Pro"

    /// A run of four tests on a GPU, all passed, with one stored reference.
    static func complete() -> Receipt {
        var receipt = Receipt(gpu: gpu, commit: "c569e5a")
        receipt.record(test: "T.S.`E-HAR-1 a red quad reads back where placed`()", .passed)
        receipt.record(test: "T.S.`E-HAR-1 negative control a quad one pixel off`()", .passed)
        receipt.record(test: "T.S.E_HAR_2_timeIsInjected()", .passed)
        receipt.record(test: "T.S.plain()", .passed)
        receipt.references = [Receipt.Reference(file: "Tests/References/a.png", sha256: String(repeating: "a", count: 64), approved: true)]
        return receipt
    }

    static func json(_ data: Data) throws -> [String: SceneJSON] {
        guard case .object(let members) = try SceneJSON.parse([UInt8](data)) else { return [:] }
        return members
    }

    // MARK: happy

    @Test func `E-PROOF-2 a receipt holds the commit the GPU the ids passed and skipped and the image hashes`() throws {
        var receipt = Self.complete()
        receipt.record(test: "T.G.`E-TEX-3 a region is clamped`()", .skipped)
        receipt.references.append(Receipt.Reference(file: "Tests/References/b.png", sha256: String(repeating: "b", count: 64), approved: false))

        let file = try Self.json(receipt.encoded())

        #expect(Set(file.keys) == ["format", "version", "commit", "gpu", "complete", "ids", "tests", "references"])
        #expect(file["format"] == .string("hearth.receipt") && file["version"] == .int(1))
        #expect(file["commit"] == .string("c569e5a") && file["gpu"] == .string("Apple M1 Pro"))
        #expect(file["ids"] == .object([
            "passed": .array([.string("E-HAR-1"), .string("E-HAR-2")]), "skipped": .array([.string("E-TEX-3")]), "failed": .array([]),
        ]))
        #expect(file["tests"] == .object(["passed": .int(4), "skipped": .int(1), "failed": .int(0)]))
        #expect(file["references"] == .array([
            .object(["file": .string("Tests/References/a.png"), "sha256": .string(String(repeating: "a", count: 64)), "approved": .bool(true)]),
            .object(["file": .string("Tests/References/b.png"), "sha256": .string(String(repeating: "b", count: 64)), "approved": .bool(false)]),
        ]))
        #expect(file["complete"] == .bool(false))
        #expect(try Self.json(Self.complete().encoded())["complete"] == .bool(true))
        #expect(Receipt.format == "hearth.receipt" && Receipt.version == 1)
    }

    @Test func `E-PROOF-2 a receipt written is read back equal and its bytes are canonical`() throws {
        var failed = Self.complete()
        failed.record(test: "T.S.`E-HAR-3 a hash is stable`()", .failed)
        for receipt in [Self.complete(), failed, Receipt(gpu: nil), Receipt.skippingGPUSuite(ids: ["E-HAR-1", "E-VAL-1"])] {
            let bytes = receipt.encoded()
            #expect(try Receipt(data: bytes) == receipt)
            #expect(Data(try SceneJSON.parse([UInt8](bytes)).written()) == bytes)
            #expect(receipt.encoded() == bytes)
        }
        // No date, host or path of its own: the bytes are a function of the receipt.
        let text = String(decoding: Self.complete().encoded(), as: UTF8.self)
        #expect(ReportToolTests.dateShape(in: text) == nil)
    }

    // MARK: unhappy

    @Test func `E-PROOF-2 a receipt with any skip is marked incomplete and the done-check rejects it`() throws {
        var receipt = Self.complete()
        #expect(receipt.isComplete && receipt.rejection() == nil)
        receipt.record(test: "T.G.`E-TEX-3 a region is clamped`()", .skipped)

        #expect(!receipt.isComplete)
        #expect(receipt.skippedIDs == ["E-TEX-3"] && receipt.passedIDs == ["E-HAR-1", "E-HAR-2"])
        #expect(receipt.rejection() == "1 test(s) skipped, which is not passed: E-TEX-3")
        #expect(try Self.json(receipt.encoded())["complete"] == .bool(false))
        // One skipped test of an id that another test passed: the id is skipped, not passed.
        var shared = Self.complete()
        shared.record(test: "T.G.`E-HAR-1 on the GPU`()", .skipped)
        #expect(shared.skippedIDs == ["E-HAR-1"] && shared.passedIDs == ["E-HAR-2"] && !shared.isComplete)
    }

    @Test func `E-PROOF-2 the done-check rejects a failed test a missing GPU and a required id that did not pass`() {
        var failed = Self.complete()
        failed.record(test: "T.S.`E-HAR-3 a hash is stable`()", .failed)
        #expect(!failed.isComplete && failed.failedIDs == ["E-HAR-3"])
        #expect(failed.rejection() == "1 test(s) failed: E-HAR-3")

        var noGPU = Receipt(gpu: nil, commit: "c569e5a")
        noGPU.record(test: "`E-HAR-2 time is injected`()", .passed)
        #expect(!noGPU.isComplete && noGPU.rejection() == "it ran on no GPU")

        // A complete receipt is still rejected for a ticket whose id it did not run, or did not pass.
        let complete = Self.complete()
        #expect(complete.rejection(requiring: ["E-HAR-1", "E-HAR-2"]) == nil)
        #expect(complete.rejection(requiring: ["E-HAR-1", "E-PROOF-2"]) == "required and not passed: E-PROOF-2")
        #expect(failed.rejection(requiring: ["E-HAR-3", "E-HAR-1", "E-GOLD-1"])
            == "1 test(s) failed: E-HAR-3; required and not passed: E-HAR-3, E-GOLD-1")
        // Everything at once, each reason named.
        var worst = Receipt(gpu: nil)
        #expect(worst.rejection() == "it ran on no GPU; it ran no catalogue id")
        worst.record(test: "`E-HAR-1 a`()", .skipped)
        worst.record(test: "`E-HAR-2 b`()", .failed)
        #expect(worst.rejection() == "it ran on no GPU; 1 test(s) skipped, which is not passed: E-HAR-1; 1 test(s) failed: E-HAR-2")
    }

    @Test func `E-PROOF-2 a receipt whose complete mark was edited is refused`() throws {
        var skipped = Self.complete()
        skipped.record(test: "T.G.`E-TEX-3 a region is clamped`()", .skipped)
        func refusal(_ document: Data, _ path: String, _ change: (SceneJSON?) -> SceneJSON?) -> String? {
            do {
                _ = try Receipt(data: try ReportFixtures.edited(document, path, change))
                return nil
            } catch let error as HarnessError {
                return error.message
            } catch {
                return "\(error)"
            }
        }
        // The mark is derived: true over a skip, or false over a complete run, is not a receipt.
        #expect(refusal(skipped.encoded(), "complete") { _ in .bool(true) }
            == "invalid receipt at complete: the receipt says true and its content says false")
        #expect(refusal(Self.complete().encoded(), "complete") { _ in .bool(false) }
            == "invalid receipt at complete: the receipt says false and its content says true")
        let good = Self.complete().encoded()
        #expect(refusal(good, "complete") { $0 } == nil)
        #expect(refusal(good, "format") { _ in .string("hearth.frame-report") } == "invalid receipt at format: expected \"hearth.receipt\"")
        #expect(refusal(good, "version") { _ in .int(2) } == "invalid receipt at version: expected 1")
        #expect(refusal(good, "version") { _ in .string("1") } == "invalid receipt at version: expected an integer")
        for key in ["format", "version", "commit", "gpu", "complete", "ids", "tests", "references"] {
            #expect(refusal(good, key) { _ in nil } == "invalid receipt at \(key): missing")
        }
        #expect(refusal(good, "date") { _ in .string("2026-12-03") } == "invalid receipt at date: unknown key")
        #expect(refusal(good, "gpu") { _ in .int(1) } == "invalid receipt at gpu: expected a string")
        #expect(refusal(good, "commit") { _ in .bool(true) } == "invalid receipt at commit: expected a string")
        #expect(refusal(good, "ids/skipped") { _ in nil } == "invalid receipt at ids.skipped: missing")
        #expect(refusal(good, "ids/other") { _ in .array([]) } == "invalid receipt at ids.other: unknown key")
        #expect(refusal(good, "ids/passed") { _ in .string("E-HAR-1") } == "invalid receipt at ids.passed: expected an array")
        #expect(refusal(good, "ids/passed/0") { _ in .int(1) } == "invalid receipt at ids.passed[0]: expected a string")
        // An id cannot have passed and been skipped: it is listed once.
        #expect(refusal(good, "ids/skipped") { _ in .array([.string("E-HAR-1")]) } == "invalid receipt at ids.skipped[0]: E-HAR-1 is listed twice")
        #expect(refusal(good, "ids/passed") { _ in .array([.string("E-HAR-1"), .string("E-HAR-1")]) }
            == "invalid receipt at ids.passed[1]: E-HAR-1 is listed twice")
        #expect(refusal(good, "tests/passed") { _ in .int(-1) } == "invalid receipt at tests.passed: -1 is below zero")
        #expect(refusal(good, "tests/failed") { _ in .string("0") } == "invalid receipt at tests.failed: expected an integer")
        #expect(refusal(good, "tests/skipped") { _ in nil } == "invalid receipt at tests.skipped: missing")
        #expect(refusal(good, "references/0/approved") { _ in .string("yes") } == "invalid receipt at references[0].approved: expected true or false")
        #expect(refusal(good, "references/0/sha256") { _ in nil } == "invalid receipt at references[0].sha256: missing")
        #expect(refusal(good, "references/0/note") { _ in .null } == "invalid receipt at references[0].note: unknown key")
        #expect(refusal(good, "references") { _ in .object([:]) } == "invalid receipt at references: expected an array")
        // Bytes that are not JSON, and JSON that is not an object.
        #expect(throws: HarnessError.self) { try Receipt(data: Data("{".utf8)) }
        #expect(throws: HarnessError.invalidReceipt(path: "file", reason: "expected an object")) { try Receipt(data: Data("[]".utf8)) }
        #expect(HarnessError.invalidReceipt(path: "a", reason: "b").exitCode == 2)
    }

    @Test func `E-PROOF-2 results that are not the results of a run are refused`() throws {
        func results(_ text: String) throws -> Receipt { try Receipt(results: Data(text.utf8), gpu: Self.gpu, commit: "c") }
        let good = try results("{\"tests\": {\"T.`E-HAR-1 a`()\": \"passed\", \"T.`E-HAR-2 b`()\": \"skipped\", \"T.c()\": \"failed\"}}")
        #expect(good.passedIDs == ["E-HAR-1"] && good.skippedIDs == ["E-HAR-2"] && good.failedIDs == [])
        #expect(good.tests == Receipt.Counts(passed: 1, skipped: 1, failed: 1) && good.gpu == Self.gpu && good.commit == "c")
        let refused: [(String, HarnessError)] = [
            ("{\"tests\": {\"T.a()\": \"ok\"}}", .invalidReceipt(path: "results: tests.T.a()", reason: "expected passed, skipped or failed")),
            ("{\"tests\": {\"T.a()\": true}}", .invalidReceipt(path: "results: tests.T.a()", reason: "expected a string")),
            ("{\"tests\": []}", .invalidReceipt(path: "results: tests", reason: "expected an object")),
            ("{}", .invalidReceipt(path: "results: tests", reason: "missing")),
            ("{\"tests\": {}, \"more\": 1}", .invalidReceipt(path: "results: more", reason: "unknown key")),
            ("[]", .invalidReceipt(path: "results: file", reason: "expected an object")),
        ]
        for (text, error) in refused {
            #expect(throws: error) { try results(text) }
        }
        #expect(throws: HarnessError.self) { try results("{\"tests\": ") }
    }

    // MARK: edge

    @Test func `E-PROOF-2 ids come from test names as the trace takes them`() {
        #expect(Receipt.ids(inTestName: "`E-HAR-1 red quad`") == ["E-HAR-1"])
        #expect(Receipt.ids(inTestName: "e_har_5_gpuSkipped") == ["E-HAR-5"])
        #expect(Receipt.ids(inTestName: "E_HAR_1_and_E_HAR_12") == ["E-HAR-1", "E-HAR-12"])
        #expect(Receipt.ids(inTestName: "clampHigh") == [])
        #expect(Receipt.ids(inTestName: "") == [])
        // Sorted by letter, section and number, each once; every letter of the catalogue.
        #expect(Receipt.ids(inTestName: "E-TEX-10 and E-TEX-9 and B-TOOL-1 and E-TEX-9") == ["B-TOOL-1", "E-TEX-9", "E-TEX-10"])
        #expect(Receipt.ids(inTestName: "D-PACE-1 K-LINT-2 C-MAN-3 U-SIM-4") == ["C-MAN-3", "D-PACE-1", "K-LINT-2", "U-SIM-4"])
        // What is not an id: another letter, no number, no section, a longer word, a number that runs on.
        for name in ["X-HAR-1", "E-HAR", "E-HAR-", "E--1", "E-1-2", "THE-HAR-1", "E-HAR-1a", "E-H4R-1", "E", "E-", "-HAR-1"] {
            #expect(Receipt.ids(inTestName: name) == [], "\(name)")
        }
        // An id at the very end, after punctuation, and inside a suite's path.
        #expect(Receipt.ids(inTestName: "Suite.`the rule of (E-HAR-4)`()") == ["E-HAR-4"])
        #expect(Receipt.ids(inTestName: "x E-HAR-4") == ["E-HAR-4"])

        // An id with several tests keeps its worst outcome, in either order; a test of two ids counts once.
        var receipt = Receipt(gpu: Self.gpu)
        receipt.record(test: "`E-HAR-1 and E-HAR-2 together`()", .passed)
        receipt.record(test: "`E-HAR-1 alone`()", .failed)
        receipt.record(test: "`E-HAR-1 again`()", .skipped)
        #expect(receipt.failedIDs == ["E-HAR-1"] && receipt.passedIDs == ["E-HAR-2"] && receipt.skippedIDs == [])
        #expect(receipt.tests == Receipt.Counts(passed: 1, skipped: 1, failed: 1))
        #expect(Receipt.Outcome.allCases.map(\.name) == ["passed", "skipped", "failed"])
        #expect(Receipt.Outcome(name: "skipped") == .skipped && Receipt.Outcome(name: "Passed") == nil)
    }

    @Test func `E-PROOF-2 an empty run and a run of tests without ids are incomplete`() throws {
        let empty = Receipt(gpu: Self.gpu, commit: "c")
        #expect(!empty.isComplete && empty.rejection() == "it ran no catalogue id")
        #expect(try Self.json(empty.encoded())["complete"] == .bool(false))
        #expect(try Receipt(results: Data("{\"tests\": {}}".utf8), gpu: Self.gpu, commit: "c") == empty)

        var plain = empty
        plain.record(test: "T.S.plain()", .passed)
        #expect(!plain.isComplete && plain.tests.passed == 1 && plain.rejection() == "it ran no catalogue id")
        // One id is enough.
        plain.record(test: "`E-HAR-2 a`()", .passed)
        #expect(plain.isComplete)
    }

    @Test func `E-PROOF-2 a skipped or failed test without an id still marks the receipt incomplete`() throws {
        var skipped = Self.complete()
        skipped.record(test: "T.S.plain()", .skipped)
        #expect(!skipped.isComplete && skipped.skippedIDs == [])
        #expect(skipped.rejection() == "1 test(s) skipped, which is not passed")
        #expect(try Self.json(skipped.encoded())["complete"] == .bool(false))

        var failed = Self.complete()
        failed.record(test: "T.S.plain()", .failed)
        #expect(!failed.isComplete && failed.failedIDs == [] && failed.rejection() == "1 test(s) failed")
        // A receipt's file says the same after a round trip.
        #expect(try Receipt(data: skipped.encoded()).isComplete == false)
        #expect(try Receipt(data: failed.encoded()).isComplete == false)
    }

    @Test func `E-PROOF-2 property a receipt round-trips and is complete exactly when it has a GPU an id and no skip or failure`() throws {
        var rng = SplitMix64(seed: 0x28_0002)
        var complete = 0
        for _ in 0..<1000 {
            var receipt = Receipt(gpu: Int.random(in: 0..<4, using: &rng) == 0 ? nil : "gpu", commit: Bool.random(using: &rng) ? "c" : nil)
            var outcomes = [Receipt.Outcome]()
            var withID = false
            for index in 0..<Int.random(in: 0...6, using: &rng) {
                // Mostly passes, so that complete receipts are common enough to be checked.
                let outcome: Receipt.Outcome = [.passed, .passed, .passed, .passed, .passed, .skipped, .failed][Int.random(in: 0..<7, using: &rng)]
                let named = Int.random(in: 0..<4, using: &rng) != 0
                receipt.record(test: named ? "`E-HAR-\(Int.random(in: 1...3, using: &rng)) case \(index)`()" : "plain\(index)()", outcome)
                outcomes.append(outcome)
                withID = withID || named
            }
            let expected = receipt.gpu != nil && withID && outcomes.allSatisfy { $0 == .passed }
            #expect(receipt.isComplete == expected)
            #expect((receipt.rejection() == nil) == expected)
            #expect(receipt.tests.passed + receipt.tests.skipped + receipt.tests.failed == outcomes.count)
            let read = try Receipt(data: receipt.encoded())
            #expect(read == receipt && read.isComplete == expected)
            complete += expected ? 1 : 0
        }
        #expect(complete > 100 && complete < 900)
    }
}
