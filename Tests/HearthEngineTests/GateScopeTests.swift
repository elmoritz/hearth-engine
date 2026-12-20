#if os(macOS)
import Foundation
import Testing

/// E-GATE-11 (HE-184): a full run with a base runs what its diff from the base asks, by the table `PATH_CLASSES` in
/// `scripts/gate`. A docs-only head is proven by the newest green full run of every step that covers it, a
/// scripts-only head runs the fast steps and the self-tests, a code path runs every step, and a run of fewer steps is
/// no baseline. The decisions are checked by the script's self-test on a stand-in tree and a stand-in directory of
/// runs; this test finds each check there, runs the self-test, and reads the run for the wiring.
@Suite struct GateScopeTests {
    static let checks = [
        // The table and the classes.
        "E-GATE-11 the path classes are Sources/, Tests/, Apps/ and Package.swift as code and scripts/ as scripts",
        "E-GATE-11 docs alone are docs, a scripts path makes scripts and a code path makes all",
        "E-GATE-11 an empty diff is docs; a path that only starts like a class is not of it",
        // The decision on a stand-in tree.
        "E-GATE-11 on a stand-in tree a docs commit is proven by the base's run, a scripts commit is scripts and a Sources commit is every step",
        "E-GATE-11 a docs-only head with no green full run of every step that covers it runs every step",
        "E-GATE-11 a run without a base, on main, on a dirty tree or against a base git cannot read keeps every step",
        "E-GATE-11 the proof is the newest run that covers the head, and an older run of every step without a scope still counts",
        "E-GATE-11 a scripts diff with a path a step or a test reads, docs/perf/ or a new top-level path, runs every step",
        // No baseline of fewer steps.
        "E-GATE-11 a run of fewer steps is no baseline: covers refuses it without a ticket and accepts it for its own ticket",
        "E-GATE-11 a docs-only run's meta.txt as run() writes it is covered for its own ticket and refused without one",
        // The steps, against recorders; the run of every step is the control.
        "E-GATE-11 a scripts-only full run runs lint, selftest and the fast steps and skips validation to perf with the reason",
        "E-GATE-11 a docs-only full run lints, traces the ticket over the proof's results, writes its own receipt from them and skips the rest naming the proof",
    ]

    @Test func `E-GATE-11 the gate's self-test decides the scope of a full run by its diff and holds the table of path classes`() throws {
        let gate = try Repo.read("scripts/gate")
        for check in Self.checks {
            #expect(gate.contains("(\"\(check)\""), "\(check)")
        }
        #expect(gate.contains("        checks += scope_checks(tmp, Noted)\n"))

        let tested = try Repo.script("gate", ["--self-test"])
        #expect(tested.code == 0, "\(tested.output)")
        #expect(!tested.output.contains("FAIL"), "\(tested.output)")
    }

    @Test func `E-GATE-11 a full run decides its scope before its steps and records it where covers reads it`() throws {
        let gate = try Repo.read("scripts/gate")
        let start = try #require(gate.range(of: "def run(tier, ticket, base, run_dir):"))
        let end = try #require(gate.range(of: "\n\n\n", range: start.upperBound..<gate.endIndex))
        let run = gate[start.upperBound..<end.lowerBound]
        #expect(run.contains("scope, proof, said = scope_of(base, r.start[1], tree, head) if tier == \"full\" else (\"all\", None, None)"))
        // run_meta and scope_entry are what the self-test reads back through covers.
        #expect(run.contains("f.write(run_meta(head, tree, tier, base, ticket, gpu, started, scope, proof))"))
        #expect(run.contains("r.summary[\"scope\"] = scope_entry(scope, proof)"))
        #expect(run.contains("steps(r, tier, gpu, scope, proof)"))
        // The scope is decided once the run has recorded where the checkout is (E-GATE-4).
        let recorded = try #require(run.range(of: "r.start = checkout()"))
        let decided = try #require(run.range(of: "scope_of("))
        #expect(recorded.lowerBound < decided.lowerBound)

        let covers = try #require(gate.range(of: "def covers(run_dir, rev, ticket, changed=None, root=ROOT):"))
        let coversEnd = try #require(gate.range(of: "\n\n\n", range: covers.upperBound..<gate.endIndex))
        let body = gate[covers.upperBound..<coversEnd.lowerBound]
        #expect(body.contains("scope = m.get(\"scope\") or \"all\""))
        #expect(body.contains("if scope != \"all\" and not ticket:"))
    }
}
#endif
