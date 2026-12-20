#if os(macOS)
import Foundation
import Testing

/// E-GATE-3: the done-check judges the ids a ticket's *Must pass* names against the catalogue at the head, not a
/// list written before the branch existed. Every test runs `scripts/catalogue.py trace` on a folder of its own:
/// a catalogue as it was before the branch, the same catalogue with the row the branch adds, a ticket body, test
/// sources and results. The ticket is read from a file (`--body`), so no test asks the tracker for it.
@Suite struct DoneCheckTests {
    /// The row the branch adds, and what the trace says of an id that is no row.
    static let added = "E-NEW-1"
    static func notARow(_ id: String) -> String {
        "trace: FAIL \(id) is named in Must pass and is not a row of the catalogue at the head"
    }

    /// *Must pass* names an old row, the branch's row and, in an aside, a row that is another ticket's.
    static let body = """
        ## Goal

        E-HAR-9 is named here and is no ask.

        ## Must pass

        E-HAR-1 and the row to add, \(added) (E-HAR-2 moved to another ticket; E-NOPE-9 was dropped).

        ## Done when

        D-PACE-1 holds.

        """

    // MARK: happy

    @Test func `E-GATE-3 a row the branch adds is counted when its test passed`() throws {
        let check = try DoneCheck("counted", tests: ["E-HAR-1 a", "E-NEW-1 b"])
        defer { check.remove() }
        let results = try check.results([("E-HAR-1 a", .passed), ("E-NEW-1 b", .passed)])

        let ran = try check.trace(["--ticket", "83", "--body", check.body.path, "--catalogue", check.head.path, "--xunit", results.path])

        #expect(ran.code == 0)
        #expect(
            ran.output == """
                trace: 2 tests: 2 passed, 0 failed, 0 skipped; 2 catalogue ids have a test
                trace: all 2 local ids passed, none skipped

                """)
        #expect(try check.judged() == "E-HAR-1 local\nE-NEW-1 local\n")
    }

    @Test func `E-GATE-3 a ticket whose ids are all rows already gets the result its ids file gave`() throws {
        let check = try DoneCheck(
            "unchanged", body: "## Must pass\n\nE-HAR-1..2, D-PACE-1\n", tests: ["E-HAR-1 a", "E-HAR-2 b"])
        defer { check.remove() }
        let written = try check.write("E-HAR-1 local\nE-HAR-2 local\nD-PACE-1 device\n", to: "before-ids.txt")
        let green = try check.results([("E-HAR-1 a", .passed), ("E-HAR-2 b", .passed)], name: "green.xml")
        let red = try check.results([("E-HAR-1 a", .passed), ("E-HAR-2 b", .failed)], name: "red.xml")

        for (results, code) in [(green, Int32(0)), (red, Int32(1))] {
            let atHead = try check.trace(
                ["--ticket", "83", "--body", check.body.path, "--catalogue", check.head.path, "--xunit", results.path])
            // The list the trace judged is the list `brief` wrote.
            #expect(try check.judged() == "E-HAR-1 local\nE-HAR-2 local\nD-PACE-1 device\n")
            let fromFile = try check.trace(["--ids-file", written.path, "--catalogue", check.head.path, "--xunit", results.path])

            #expect(atHead.code == code && fromFile.code == code)
            #expect(atHead.output == fromFile.output)
            #expect(atHead.output.contains("trace: device ids, not provable here: D-PACE-1\n"))
            #expect(atHead.output.contains("trace: all 2 local ids passed, none skipped\n") == (code == 0))
            #expect(atHead.output.contains("trace: FAIL E-HAR-2 failed (`E-HAR-2 b`())\n") == (code == 1))
        }
    }

    // MARK: unhappy

    @Test func `E-GATE-3 a row at the head with no test fails the done-check and names the id`() throws {
        let check = try DoneCheck("untested", tests: ["E-HAR-1 a"])
        defer { check.remove() }
        let results = try check.results([("E-HAR-1 a", .passed)])

        let ran = try check.trace(["--ticket", "83", "--body", check.body.path, "--catalogue", check.head.path, "--xunit", results.path])

        #expect(ran.code == 1)
        #expect(
            ran.output == """
                trace: 1 tests: 1 passed, 0 failed, 0 skipped; 1 catalogue ids have a test
                trace: FAIL E-NEW-1 missing

                """)
        #expect(try check.judged() == "E-HAR-1 local\nE-NEW-1 local\n")

        // Read from the sources alone (no results), the row still has no test.
        let sources = try check.trace(["--ticket", "83", "--body", check.body.path, "--catalogue", check.head.path])
        #expect(sources.code == 1)
        #expect(sources.output.hasPrefix("trace: FAIL E-NEW-1 has no test\n"))
        #expect(sources.output.hasSuffix("; 1 of the ticket's 2 local ids\n"))
    }

    @Test func `E-GATE-3 an id that is no row at the head fails the done-check and names the id`() throws {
        let check = try DoneCheck("unknown", tests: ["E-HAR-1 a"])
        defer { check.remove() }
        let results = try check.results([("E-HAR-1 a", .passed)])

        let ran = try check.trace(["--ticket", "83", "--body", check.body.path, "--catalogue", check.before.path, "--xunit", results.path])

        #expect(ran.code == 1)
        #expect(
            ran.output == """
                \(Self.notARow(Self.added))
                trace: 1 tests: 1 passed, 0 failed, 0 skipped; 1 catalogue ids have a test

                """)
        #expect(try check.judged() == "E-HAR-1 local\nE-NEW-1 unknown\n")

        // Without results the check is the same: the sources hold a test for every row asked, and it still fails.
        let sources = try check.trace(["--ticket", "83", "--body", check.body.path, "--catalogue", check.before.path])
        #expect(sources.code == 1)
        #expect(sources.output.hasPrefix(Self.notARow(Self.added) + "\n"))
        #expect(sources.output.hasSuffix("; 1 of the ticket's 1 local ids\n"))
    }

    @Test func `E-GATE-3 a failed or skipped test of the branch's row fails the done-check`() throws {
        let check = try DoneCheck("red", tests: ["E-HAR-1 a", "E-NEW-1 b"])
        defer { check.remove() }
        let failed = try check.results([("E-HAR-1 a", .passed), ("E-NEW-1 b", .failed)], name: "failed.xml")
        let skipped = try check.results([("E-HAR-1 a", .passed), ("E-NEW-1 b", .skipped)], name: "skipped.xml")
        let absent = try check.results([("E-HAR-1 a", .passed)], name: "absent.xml")
        let arguments = ["--ticket", "83", "--body", check.body.path, "--catalogue", check.head.path, "--xunit"]

        let red = try check.trace(arguments + [failed.path])
        let skip = try check.trace(arguments + [skipped.path])
        let notRun = try check.trace(arguments + [absent.path])

        #expect(red.code == 1 && skip.code == 1 && notRun.code == 1)
        #expect(red.output.contains("trace: FAIL E-NEW-1 failed (`E-NEW-1 b`())\n"))
        #expect(skip.output.contains("trace: FAIL E-NEW-1 skipped (`E-NEW-1 b`())\n"))
        // A test that exists in the sources and is in no result did not run: that is not passed either.
        #expect(notRun.output.contains("trace: FAIL E-NEW-1 not-run\n"))
        for output in [red.output, skip.output, notRun.output] {
            #expect(!output.contains("local ids passed"))
        }
    }

    @Test func `E-GATE-3 a body that cannot be read is exit 2 and writes no ids`() throws {
        let check = try DoneCheck("unread", tests: ["E-HAR-1 a"])
        defer { check.remove() }
        let nowhere = check.url.appendingPathComponent("no-such-body.md").path

        let ran = try check.trace(["--ticket", "83", "--body", nowhere, "--catalogue", check.head.path])

        #expect(ran.code == 2)
        #expect(ran.output == "catalogue: cannot read the ticket body \(nowhere): No such file or directory\n")
        #expect(!FileManager.default.fileExists(atPath: check.ids.path))
    }

    @Test func `E-GATE-3 ids that cannot be written and two sources of ids are exit 2`() throws {
        let check = try DoneCheck("usage", tests: ["E-HAR-1 a"])
        defer { check.remove() }
        let written = try check.write("E-HAR-1 local\n", to: "before-ids.txt")
        let nowhere = check.url.appendingPathComponent("no-such-folder/ids.txt").path
        let run = { (arguments: [String]) in
            try Repo.script("catalogue.py", ["trace", "--tests", check.url.appendingPathComponent("Tests").path] + arguments)
        }

        let unwritable = try run(["--ticket", "83", "--body", check.body.path, "--catalogue", check.head.path, "--ids-out", nowhere])
        let twoSources = try run(["--ticket", "83", "--body", check.body.path, "--ids-file", written.path])
        let bodyAlone = try run(["--body", check.body.path, "--ids-file", written.path])
        let outAlone = try run(["--ids-out", check.ids.path])

        #expect(unwritable.code == 2)
        #expect(unwritable.output == "catalogue: cannot write the ids to \(nowhere): No such file or directory\n")
        #expect(twoSources.code == 2)
        #expect(twoSources.output == "catalogue: --ticket and --ids-file are two sources of ids; give one\n")
        for ran in [bodyAlone, outAlone] {
            #expect(ran.code == 2)
            #expect(ran.output == "catalogue: --body and --ids-out go with --ticket\n")
        }
        #expect(!FileManager.default.fileExists(atPath: check.ids.path))
    }

    // MARK: edge

    @Test func `E-GATE-3 an id in a parenthesised aside stays an aside`() throws {
        // No test names the row in the aside, and the other id of the aside is no row: neither is asked for.
        let check = try DoneCheck("aside", tests: ["E-HAR-1 a", "E-NEW-1 b"])
        defer { check.remove() }
        let results = try check.results([("E-HAR-1 a", .passed), ("E-NEW-1 b", .passed)])

        let ran = try check.trace(["--ticket", "83", "--body", check.body.path, "--catalogue", check.head.path, "--xunit", results.path])

        #expect(ran.code == 0)
        #expect(!ran.output.contains("E-HAR-2") && !ran.output.contains("E-NOPE-9"))
        let judged = try check.judged()
        #expect(!judged.contains("E-HAR-2") && !judged.contains("E-NOPE-9"))
        // Ids named under other headings are no asks either.
        #expect(!judged.contains("E-HAR-9") && !judged.contains("D-PACE-1"))

        // The same two ids outside the parentheses are asks: one has no test, the other is no row.
        let asked = try check.write("## Must pass\n\nE-HAR-1, \(Self.added), E-HAR-2, E-NOPE-9\n", to: "asked.md")
        let strict = try check.trace(["--ticket", "83", "--body", asked.path, "--catalogue", check.head.path, "--xunit", results.path])
        #expect(strict.code == 1)
        #expect(strict.output.contains(Self.notARow("E-NOPE-9") + "\n"))
        #expect(strict.output.contains("trace: FAIL E-HAR-2 missing\n"))
        #expect(try check.judged() == "E-HAR-1 local\nE-HAR-2 local\nE-NEW-1 local\nE-NOPE-9 unknown\n")
    }

    @Test func `E-GATE-3 a device id is listed and not counted and an unknown one with the device prefix still fails`() throws {
        let check = try DoneCheck("device", body: "## Must pass\n\nE-HAR-1, D-PACE-1\n", tests: ["E-HAR-1 a"])
        defer { check.remove() }
        let results = try check.results([("E-HAR-1 a", .passed)])
        let unknown = try check.write("## Must pass\n\nE-HAR-1, D-PACE-1, D-NOPE-1\n", to: "unknown-device.md")
        let arguments = ["--catalogue", check.head.path, "--xunit", results.path, "--ticket", "83", "--body"]

        let listed = try check.trace(arguments + [check.body.path])
        let listedIds = try check.judged()
        let failing = try check.trace(arguments + [unknown.path])

        #expect(listed.code == 0)
        #expect(
            listed.output == """
                trace: 1 tests: 1 passed, 0 failed, 0 skipped; 1 catalogue ids have a test
                trace: all 1 local ids passed, none skipped
                trace: device ids, not provable here: D-PACE-1

                """)
        #expect(listedIds == "E-HAR-1 local\nD-PACE-1 device\n")
        #expect(failing.code == 1)
        #expect(failing.output.hasPrefix(Self.notARow("D-NOPE-1") + "\n"))
        #expect(try check.judged() == "E-HAR-1 local\nD-PACE-1 device\nD-NOPE-1 unknown\n")
    }

    @Test func `E-GATE-3 a ticket that names no id passes with nothing to count`() throws {
        let check = try DoneCheck("none", body: "## Must pass\n\nNothing from the catalogue.\n", tests: ["E-HAR-1 a"])
        defer { check.remove() }
        let results = try check.results([("E-HAR-1 a", .passed)])
        let headless = try check.write("## Goal\n\n\(Self.added) is named and there is no such heading.\n", to: "headless.md")

        for body in [check.body, headless] {
            let ran = try check.trace(["--ticket", "83", "--body", body.path, "--catalogue", check.before.path, "--xunit", results.path])

            #expect(ran.code == 0)
            #expect(ran.output == "trace: 1 tests: 1 passed, 0 failed, 0 skipped; 1 catalogue ids have a test\n")
            #expect(try check.judged() == "")
        }
    }

    // MARK: negative control

    @Test func `E-GATE-3 control the ids file written before the branch reports all passed on the same run`() throws {
        // The run of HE-75: the branch added a row and no test of it passed.
        let check = try DoneCheck("control", tests: ["E-HAR-1 a"])
        defer { check.remove() }
        let results = try check.results([("E-HAR-1 a", .passed)])
        // What `brief` wrote from the catalogue before the branch: the rows of that moment, and nothing unknown.
        let stale = try check.write("E-HAR-1 local\n", to: "before-ids.txt")

        let old = try check.trace(["--ids-file", stale.path, "--catalogue", check.head.path, "--xunit", results.path])
        let atHead = try check.trace(["--ticket", "83", "--body", check.body.path, "--catalogue", check.head.path, "--xunit", results.path])

        #expect(old.code == 0)
        #expect(
            old.output == """
                trace: 1 tests: 1 passed, 0 failed, 0 skipped; 1 catalogue ids have a test
                trace: all 1 local ids passed, none skipped

                """)
        #expect(atHead.code == 1)
        #expect(atHead.output.contains("trace: FAIL E-NEW-1 missing\n"))
    }

    // MARK: the gate

    @Test func `E-GATE-3 the gate's done-check takes its ids from the ticket at the head`() throws {
        let gate = try Repo.read("scripts/gate")
        // No step reads the list `brief` wrote before the branch.
        #expect(!gate.contains("HE-%s-ids.txt"))
        let body = { (name: String) throws -> Substring in
            let start = try #require(gate.range(of: "def \(name)("))
            let end = try #require(gate.range(of: "\n\n\n", range: start.upperBound..<gate.endIndex))
            return gate[start.upperBound..<end.lowerBound]
        }
        // The trace derives them and leaves them in the run; the receipt requires what that trace judged.
        #expect(try body("step_trace").contains("sh(trace_command(r.dir, r.ticket), r.log(\"trace\"), timeout=TRACE_SECONDS)"))
        #expect(try body("step_trace").contains("trace_note(code, out, r.ticket, judged_count(ids_at_head(r.dir)))"))
        // A ticket the tracker did not return is the infrastructure's: the step says so and the run exits 3.
        #expect(try body("step_trace").contains("return \"infra\" if trace_infra(code, r.ticket) else None"))
        #expect(try body("trace_infra").contains("return bool(ticket) and code not in (0, 1)"))
        #expect(try body("steps").contains("infra = step_trace(r) == \"infra\"\n            if infra:\n                code = 3\n"))
        #expect(try body("run").contains("code = exit_code(idle(r) if tier == \"idle\" else steps(r, tier, gpu, scope, proof), r.failed)"))
        #expect(try body("exit_code").contains("return 1 if code == 0 and failed else code"))
        #expect(gate.contains("\nTRACE_SECONDS = 300\n"))
        for name in ["step_trace", "trace_command", "step_receipt", "receipt_ids"] {
            #expect(try !body(name).contains("ids-file") && !body(name).contains(".build"), "\(name)")
        }
        #expect(try body("trace_command").contains("[\"--ticket\", str(ticket), \"--ids-out\", ids_at_head(run_dir)]"))
        #expect(try body("step_receipt").contains("ids, owed = receipt_ids(r.dir, r.ticket)"))
        #expect(try body("receipt_ids").contains("ids_at_head(run_dir)"))
        for row in ["the trace of a ticket's run derives the ids at the head and writes them into the run",
                    "the trace of a run without a ticket names no ticket and writes no ids",
                    "a trace that could not read the ticket fails and says so",
                    "a green trace is ok and a red one fails with its lines",
                    "a ticket's receipt requires the local and the unknown ids the trace judged, not the device ids",
                    "a ticket's run whose trace left no ids fails the receipt step though the harness accepted the receipt",
                    "a ticket's run whose trace left no ids is owed them, which is not the same as none",
                    "the receipt step hands the harness the ids of the run's own list",
                    "the receipt step of a run without a ticket asks for no ids and says no done-check",
                    "a run without a ticket requires no ids and needs no list",
                    "a ticket's run whose trace could not get the ticket ends with exit 3 and names the ids it has not got",
                    "a ticket's trace cut off at the step's time limit ends the run with exit 3 as well",
                    "a plain trace failure of a ticket's run ends the run with exit 1, and a green trace with 0",
                    "a run without a ticket whose trace did not run ends with exit 1: nothing outside the checkout was asked",
                    "a ticket's trace that judged no id says 0 ids, green or red",
                    "the ids a trace judged are counted with the device and the unknown ones; no list is not an empty list",
                    "only a ticket's trace that exits neither 0 nor 1 is the infrastructure's",
                    "a full run goes on after its receipt only when the tests were green and the ticket was read",
                    "a run's exit code is 3 when its steps said infrastructure, whatever failed, and 1 for a failed step"] {
            #expect(gate.contains("(\"\(row)\""), "\(row)")
        }
        let catalogue = try Repo.read("scripts/catalogue.py")
        // The tracker call is bounded, shorter than the step that waits for it.
        #expect(catalogue.contains("\nTICKET_SECONDS = 120\n"))
        #expect(catalogue.contains("capture_output=True, text=True, timeout=seconds)"))
        for row in ["the ids a trace judged are written one per line with their kind",
                    "a trace of a ticket fails on an id that is no row and names it, with and without results",
                    "a trace of a ticket whose ids are rows with passing tests passes and says so",
                    "an id in an aside is neither asked nor unknown",
                    "a tracker that answers gives the ticket's body",
                    "a tracker that fails is exit 2 and says what it said",
                    "a tracker that gives no answer in time is exit 2 and not waited for"] {
            #expect(catalogue.contains("(\"\(row)\""), "\(row)")
        }
        for script in ["gate", "catalogue.py"] {
            let tested = try Repo.script(script, ["--self-test"])
            #expect(tested.code == 0 && !tested.output.contains("FAIL"), "\(script): \(tested.output)")
        }
    }
}

/// A folder holding what one done-check reads: two catalogues, a ticket body, test sources and results.
struct DoneCheck {
    enum Outcome {
        case passed, failed, skipped
    }

    static let rows = """
        ## E. Engine suite

        ### E-HAR: harness

        | Id | Requirement | Kind | Pass |
        |---|---|---|---|
        | E-HAR-1 | Headless | P | reads back |
        | E-HAR-2 | Time | P+S | identical |

        """
    static let addedRow = "| E-NEW-1 | The row the branch adds | S | holds |\n"
    static let deviceRows = """

        ## D. Device suite

        | Id | Requirement | Kind | Pass |
        |---|---|---|---|
        | D-PACE-1 | Pace | M | on device |

        """

    let url: URL
    /// The catalogue the ids file was written from, and the catalogue with the branch's row.
    let before: URL
    let head: URL
    let body: URL
    /// Where `trace` is told to write the ids it judged.
    let ids: URL

    /// `tests` are the names of the test functions the sources hold.
    init(_ name: String, body: String = DoneCheckTests.body, tests: [String]) throws {
        let files = FileManager.default
        url = files.temporaryDirectory
            .appendingPathComponent("hearth-done-check-\(name)-\(ProcessInfo.processInfo.processIdentifier)")
        try? files.removeItem(at: url)
        try files.createDirectory(at: url.appendingPathComponent("Tests"), withIntermediateDirectories: true)
        before = url.appendingPathComponent("catalogue-before.md")
        head = url.appendingPathComponent("catalogue-head.md")
        self.body = url.appendingPathComponent("body.md")
        ids = url.appendingPathComponent("ids.txt")
        try (Self.rows + Self.deviceRows).write(to: before, atomically: true, encoding: .utf8)
        try (Self.rows + Self.addedRow + Self.deviceRows).write(to: head, atomically: true, encoding: .utf8)
        try body.write(to: self.body, atomically: true, encoding: .utf8)
        // The keyword is put in at run time, so the trace of this repository reads no test of these names here.
        let keyword = "func"
        let source = tests.map { "@Test \(keyword) `\($0)`() {}\n" }.joined()
        try source.write(to: url.appendingPathComponent("Tests/FixtureTests.swift"), atomically: true, encoding: .utf8)
    }

    func write(_ text: String, to name: String) throws -> URL {
        let file = url.appendingPathComponent(name)
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    /// An xunit file of the given tests, named as Swift Testing names a raw identifier.
    func results(_ cases: [(name: String, outcome: Outcome)], name: String = "results.xml") throws -> URL {
        let rows = cases.map { test -> String in
            let open = "<testcase classname=\"T.S\" name=\"`\(test.name)`()\""
            switch test.outcome {
            case .passed: return open + "/>"
            case .failed: return open + "><failure message=\"no\"/></testcase>"
            case .skipped: return open + "><skipped/></testcase>"
            }
        }
        return try write("<testsuites><testsuite>\(rows.joined())</testsuite></testsuites>\n", to: name)
    }

    /// `scripts/catalogue.py trace` over this folder's sources, writing the ids it judged to `ids`.
    func trace(_ arguments: [String]) throws -> (code: Int32, output: String) {
        try? FileManager.default.removeItem(at: ids)
        let own = ["trace", "--tests", url.appendingPathComponent("Tests").path]
        return try Repo.script("catalogue.py", own + arguments + (arguments.contains("--ticket") ? ["--ids-out", ids.path] : []))
    }

    /// The ids file the last trace wrote.
    func judged() throws -> String {
        try String(contentsOf: ids, encoding: .utf8)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}
#endif
