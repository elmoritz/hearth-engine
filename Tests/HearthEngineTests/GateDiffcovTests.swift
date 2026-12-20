#if os(macOS)
import Foundation
import Testing

/// E-GATE-9 (HE-165): the diffcov step judges a changed file the coverage report does not list by its lines that
/// could execute. The decision is `diffcov_note` in `scripts/gate`, checked by the script's self-test on sources
/// of its own; this test finds each check there, runs the self-test, and finds the step deciding through it.
@Suite struct GateDiffcovTests {
    static let rows = [
        // Pass: comment lines and a re-export (HearthGrid.swift as HE-138 changed it), and the marker.
        "E-GATE-9 a file of comments and a re-export that no report lists passes",
        "E-GATE-9 a declaration marked cov:allow passes, on its line or the line after the marker",
        // Fail: a line that could execute, and a declaration without the marker.
        "E-GATE-9 a function body line in a file no report lists fails and is named",
        "E-GATE-9 a declaration without the marker still fails: an enum case could hold a body",
        "E-GATE-9 code after a closing block comment and a line with an attribute and a declaration can execute",
        // Edges of the line rule, of the change and of the listed branch.
        "E-GATE-9 block comments nest and cover their lines; a /* inside a line does not open one",
        "E-GATE-9 imports with attributes, modifiers, kinds and trailing comments are quiet, importantThing is not",
        "E-GATE-9 changed lines past the end of the file and an empty change pass",
        "E-GATE-9 a file the report lists is judged by its counts as before, with cov:allow lines left out",
        "E-GATE-9 a file that cannot be read is left out",
        // Negative control: the rule before HE-165 fails the first two.
        "E-GATE-9 control the old rule fails the comment-and-import file and the cov:allow file",
    ]

    @Test func `E-GATE-9 the gate's self-test judges a file the coverage report does not list by its lines that could execute`() throws {
        let gate = try Repo.read("scripts/gate")
        for row in Self.rows {
            #expect(gate.contains("(\"\(row)\""), "\(row)")
        }
        #expect(gate.contains("    checks += diffcov_checks()\n"))

        let tested = try Repo.script("gate", ["--self-test"])
        #expect(tested.code == 0, "\(tested.output)")
        #expect(!tested.output.contains("FAIL"), "\(tested.output)")
    }

    @Test func `E-GATE-9 the diffcov step decides through the note the self-test checks, and the old rule is gone`() throws {
        let gate = try Repo.read("scripts/gate")
        let step = try #require(gate.range(of: "def step_diffcov(r):"))
        let end = try #require(gate.range(of: "\n\n\n", range: step.upperBound..<gate.endIndex))
        let body = gate[step.upperBound..<end.lowerBound]
        #expect(body.contains("status, detail, lines, summary = diffcov_note(changed, cov, read_lines, "))
        #expect(body.contains("r.summary[\"diffcov\"] = summary"))
        #expect(body.contains("r.note(\"diffcov\", status, detail, lines)"))
        // The rule before HE-165 sits only in the self-test's control, never in a step.
        let old = "any(src[n - 1].strip() for n in nums if n <= len(src))"
        #expect(gate.components(separatedBy: old).count == 2)
        let control = try #require(gate.range(of: "old_rule = lambda src, nums: " + old))
        #expect(control.lowerBound > (try #require(gate.range(of: "def diffcov_checks():"))).lowerBound)
    }
}
#endif
