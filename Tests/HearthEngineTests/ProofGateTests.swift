#if os(macOS)
import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// E-PROOF-2 at the gate: every run that ran the tests writes its receipt through the harness, and the
/// done-check of a ticket's run is the harness's verdict on it.
@Suite struct ProofGateTests {
    @Test func `E-PROOF-2 the gate writes a receipt on every run and its done-check reads it`() throws {
        let gate = try Repo.read("scripts/gate")
        // A step of both tiers, straight after the trace, in the list and in the order the run takes.
        #expect(gate.contains("STEPS_FAST = [\"lint\", \"build\", \"test\", \"trace\", \"receipt\"]"))
        #expect(gate.contains("STEPS_FULL = [\"lint\", \"selftest\", \"build\", \"test\", \"trace\", \"receipt\", \"validation\","))
        let steps = try #require(gate.range(of: "def steps(r, tier, gpu, scope=\"all\", proof=None):"))
        let trace = try #require(gate.range(of: "step_trace(r)", range: steps.upperBound..<gate.endIndex))
        let receipt = try #require(gate.range(of: "step_receipt(r, harness_binary())", range: trace.upperBound..<gate.endIndex))
        let full = try #require(gate.range(of: "if tier == \"full\":", range: trace.upperBound..<gate.endIndex))
        // Before the branch on the tier and on a green test step: a fast run and a red run leave one too.
        #expect(receipt.lowerBound < full.lowerBound)
        // What a red test step skips is the list the self-test pins, and the receipt is not in it.
        let skipped = try #require(gate.range(of: "for s in after_red_tests(tier):", range: full.upperBound..<gate.endIndex))
        #expect(gate[skipped.upperBound...].hasPrefix("\n                        r.note(s, \"skip\", why)"))
        // The reason is skip_reason's, and red tests are its first answer (HE-83: the other is an unread ticket).
        let reason = try #require(gate.range(of: "why = skip_reason(green, infra)", range: full.upperBound..<skipped.lowerBound))
        #expect(reason.lowerBound > receipt.upperBound)
        #expect(gate.contains("    if not green:\n        return \"the test step failed\"\n"))
        // The receipt is the harness's, the ids are the ticket's, and a rejection fails a ticket's run.
        let step = try #require(gate.range(of: "def step_receipt(r, binary):"))
        let end = try #require(gate.range(of: "\n\n\n", range: step.upperBound..<gate.endIndex))
        let body = gate[step.upperBound..<end.lowerBound]
        #expect(body.contains("receipt_command(binary, r.dir, r.head, r.tree, ids)"))
        // The ticket's ids are the ones the trace of the same run judged at the head (E-GATE-3, HE-83).
        #expect(body.contains("ids, owed = receipt_ids(r.dir, r.ticket)"))
        #expect(gate.contains("    return local_ids(path), None"))
        #expect(body.contains("receipt_note(code, out, bool(r.ticket))"))
        #expect(gate.contains("return (\"FAIL\" if ticket else \"warn\"), error, lines, unapproved"))
        // Its rows of the self-test, and the self-test itself.
        for row in ["a rejected receipt fails a ticket's run and quotes the harness", "a complete receipt is ok",
                    "a rejected receipt warns on a run without a ticket",
                    "a receipt that could not be written fails with or without a ticket",
                    "a harness that printed no object fails and shows what it printed",
                    "a red test step of a full run skips exactly validation to perf: trace and receipt still run",
                    "a full run goes on after its receipt only when the tests were green and the ticket was read",
                    "a build that left no harness fails the receipt step, and nothing is written or recorded for it",
                    "the receipt command never requires approval: a candidate lands and waits"] {
            #expect(gate.contains("(\"\(row)\""), "\(row)")
        }
        let tested = try Repo.script("gate", ["--self-test"])
        #expect(tested.code == 0 && !tested.output.contains("FAIL"), "\(tested.output)")
    }

    @Test func `E-PROOF-2 the gate's command is one the harness takes and its answer is what the gate reads`() async throws {
        // The argument list the gate's self-test pins for a ticket's run on a dirty tree, with this test's files.
        let folder = try ProofFixtures.folder("gate")
        let references = try ProofFixtures.folder("gate-references")
        try ProofFixtures.put(try ProofFixtures.stored(.red), "candidate.png", in: references)
        let results = try ProofToolTests.results(ProofToolTests.passing, in: folder)
        let receipt = folder.appendingPathComponent("receipt.json")
        let arguments = [
            "verify", "--results", results.path, "--receipt", receipt.path, "--commit", "abc123-dirty", "--references", references.path,
            "--ids", "E-HAR-1,E-HAR-2",
        ]
        let gate = try Repo.read("scripts/gate")
        for flag in ["--results", "--receipt", "--commit", "--references", "--ids"] {
            #expect(gate.contains("\"\(flag)\""), "\(flag)")
        }

        let ran = try await ProofToolTests.run(arguments)

        // Without a device here the receipt is rejected (exit 1, never a usage error), and it is written.
        #expect(ran.code == 1 && ran.errorCode == "receiptIncomplete")
        #expect(try Receipt(data: try Data(contentsOf: receipt)).commit == "abc123-dirty")
        // What `receipt_note` reads: `error.message`, `result.passed` as a number, `result.unapproved` as paths.
        #expect(ran.message.hasPrefix("the receipt is rejected: it ran on no GPU"))
        #expect(ran.result["passed"] == .int(2))
        #expect(ProofToolTests.strings(ran.result["unapproved"]) == ["\(references.path)/candidate.png"])
    }
}
#endif
