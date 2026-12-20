#if os(macOS)
import Foundation
import Testing

/// E-GATE-10 (HE-169): an xunit file that does not parse is an error naming the file and the parser's message,
/// never a run of zero tests. On HE-148 a test whose raw name held `tile:<index>` passed, Swift Testing wrote the
/// name into the `name` attribute unescaped, and the gate's reader swallowed the parse error: `tests=0` and every id
/// unproven. The gate's reader is checked by its self-test (found here by name and run); the trace and the lint are
/// run here on files of their own. Fixture names that a lint must catch are assembled at run time, so this file
/// stays clean itself.
@Suite struct UnreadableResultsTests {
    static let tick = "\u{60}"

    /// An xunit file of one passed test whose raw name is `name`, written as Swift Testing writes it: the name
    /// unescaped in the attribute, on the second line, after the XML declaration.
    static func results(named name: String) -> String {
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
            + "<testsuites><testsuite name=\"TestResults\"><testcase classname=\"T.S\" name=\"\(tick)\(name)\(tick)()\"/>"
            + "</testsuite></testsuites>\n"
    }

    /// What the trace says of a file that does not parse, at `column` of line 2.
    static func unreadable(_ path: String, column: Int) -> String {
        "trace: FAIL \(path):2: does not parse as XML: not well-formed (invalid token): line 2, column \(column); "
            + "none of its tests is counted"
    }

    static let counted = "trace: 1 tests: 1 passed, 0 failed, 0 skipped; 0 catalogue ids have a test"

    static let gateChecks = [
        "E-GATE-10 a testcase name with a bare < raises an error naming the file, its line and the parser's message",
        "E-GATE-10 the test step is red on unparsable results and its line names the file",
        "E-GATE-10 a bare & or quote raises the same error, and a > parses",
        "E-GATE-10 results that do not parse make a run whose swift test exited 0 red, with no tests and the file's line",
        "E-GATE-10 a red swift test whose results do not parse keeps its exit code and names the file",
        "E-GATE-10 a well-formed file, an absent one and an empty one read as before",
        "E-GATE-10 control the reader before HE-169 reads the bad file as zero tests",
    ]

    // MARK: the gate's reader

    @Test func `E-GATE-10 the gate's self-test reads an unparsable xunit file as an error naming the file and its line`() throws {
        let gate = try Repo.read("scripts/gate")
        for check in Self.gateChecks {
            #expect(gate.contains("(\"\(check)\""), "\(check)")
        }
        let tested = try Repo.script("gate", ["--self-test"])
        #expect(tested.code == 0, "\(tested.output)")
        #expect(!tested.output.contains("FAIL"), "\(tested.output)")
    }

    @Test func `E-GATE-10 every step that runs the suite reads its results through the reader that fails on a bad file`() throws {
        let gate = try Repo.read("scripts/gate")
        let start = try #require(gate.range(of: "    def swift_test(self, name, extra=(), env=None, scratch=None):"))
        let end = try #require(gate.range(of: "\n\n\n", range: start.upperBound..<gate.endIndex))
        let body = gate[start.upperBound..<end.lowerBound]
        #expect(body.contains("code, res, fails = test_results(code, xunit_files(x))"))
        #expect(!body.contains("xunit(xunit_files(x))"))
        // The swallowing reader stands once, in the self-test's control, after the self-test begins.
        let swallow = "except ET.ParseError:"
        #expect(gate.components(separatedBy: swallow).count == 2)
        let control = try #require(gate.range(of: swallow))
        #expect(control.lowerBound > (try #require(gate.range(of: "def self_test():"))).lowerBound)
        // The four steps that run the suite all go through swift_test.
        for step in ["\"test\", [", "\"validation\", [", "\"repeat\", [", "\"tsan\", ["] {
            #expect(gate.contains("r.swift_test(" + step), "\(step)")
        }
    }

    // MARK: the trace

    @Test func `E-GATE-10 the trace on results with a bare angle bracket in a test name exits 1 naming the file, its line and the parser's message`() throws {
        let check = try DoneCheck("unreadable-angle", tests: [])
        defer { check.remove() }
        let bad = try check.write(Self.results(named: "tile:<index>"), to: "bad.xml")

        let ran = try check.trace(["--catalogue", check.head.path, "--xunit", bad.path])

        #expect(ran.code == 1)
        #expect(ran.output.hasPrefix(Self.unreadable(bad.path, column: 80) + "\n"), "\(ran.output)")
        #expect(ran.output.contains("trace: 0 tests: 0 passed, 0 failed, 0 skipped"), "\(ran.output)")
        #expect(!ran.output.contains("Traceback"), "\(ran.output)")
    }

    @Test func `E-GATE-10 a bare ampersand or quote in a test name fails the trace the same way`() throws {
        let check = try DoneCheck("unreadable-amp", tests: [])
        defer { check.remove() }
        let amp = try check.write(Self.results(named: "a & b"), to: "amp.xml")
        let quote = try check.write(Self.results(named: "say \"hi\""), to: "quote.xml")

        let ran = try check.trace(["--catalogue", check.head.path, "--xunit", amp.path, quote.path])

        #expect(ran.code == 1)
        let lines = ran.output.split(separator: "\n").map(String.init)
        #expect(Array(lines.prefix(2)) == [Self.unreadable(amp.path, column: 78), Self.unreadable(quote.path, column: 80)], "\(ran.output)")
        #expect(!ran.output.contains("Traceback"), "\(ran.output)")
    }

    @Test func `E-GATE-10 the trace counts a readable file beside an unreadable one, and passes absent and empty files as before`() throws {
        let check = try DoneCheck("unreadable-mixed", tests: [])
        defer { check.remove() }
        let bad = try check.write(Self.results(named: "tile:<index>"), to: "bad.xml")
        let good = try check.write(Self.results(named: "tile index"), to: "good.xml")
        let empty = try check.write("", to: "empty.xml")
        let absent = check.url.appendingPathComponent("absent.xml")

        let mixed = try check.trace(["--catalogue", check.head.path, "--xunit", bad.path, good.path])
        #expect(mixed.code == 1)
        #expect(mixed.output == Self.unreadable(bad.path, column: 80) + "\n" + Self.counted + "\n", "\(mixed.output)")

        let readable = try check.trace(["--catalogue", check.head.path, "--xunit", good.path, absent.path, empty.path])
        #expect(readable.code == 0)
        #expect(readable.output == Self.counted + "\n", "\(readable.output)")
    }

    @Test func `E-GATE-10 a closing angle bracket parses and is counted, so only the lint catches it`() throws {
        let check = try DoneCheck("unreadable-closing", tests: [])
        defer { check.remove() }
        let closing = try check.write(Self.results(named: "a > b"), to: "closing.xml")

        let ran = try check.trace(["--catalogue", check.head.path, "--xunit", closing.path])

        #expect(ran.code == 0)
        #expect(ran.output == Self.counted + "\n", "\(ran.output)")
    }

    // MARK: the lint

    /// A declaration of a test function whose raw name is `name`; the keyword and the ticks are put in at run time.
    static func declared(_ name: String, attribute: String = "@Test ") -> String {
        "\(attribute)\("func") \(tick)\(name)\(tick)() {}"
    }

    @Test func `E-GATE-10 the test-name lint fails a test function whose raw name holds an angle bracket, ampersand or quote`() throws {
        let hits = try Repo.lint(fixture: "test-name", [
            "Tests/EngineTests/T.swift": [
                Self.declared("E-X-1 tile:<index> reads back"),
                Self.declared("E-X-2 a -> b"),
                Self.declared("E-X-3 this & that"),
                "    " + Self.declared("E-X-4 the \"quoted\" one", attribute: "@Test(.requiresGPU) "),
            ]
        ])
        #expect(hits == [
            "Tests/EngineTests/T.swift:1: [test-name]", "Tests/EngineTests/T.swift:2: [test-name]",
            "Tests/EngineTests/T.swift:3: [test-name]", "Tests/EngineTests/T.swift:4: [test-name]",
        ])
    }

    @Test func `E-GATE-10 the test-name lint reads function declarations under Tests only`() throws {
        let marker = "lint:allow " + "test-name"
        let hits = try Repo.lint(fixture: "test-name-edge", [
            "Sources/Engine/A.swift": [Self.declared("tile:<index>", attribute: "")],
            "Tests/EngineTests/T.swift": [
                "// " + Self.declared("tile:<index> in a comment"),
                "@Test(\"display <name> & more\") func plain() {}",
                "let r = \(Self.tick)tile:<index>\(Self.tick)()",
                Self.declared("E-X-1 a plain raw name: with (parentheses), a colon - and a dash"),
                Self.declared("E-X-2 tile:<index>") + " // \(marker) - a fixture",
                // A marker without a reason lets nothing through.
                "// \(marker)",
                Self.declared("E-X-3 no reason <"),
            ],
        ])
        #expect(hits == ["Tests/EngineTests/T.swift:7: [test-name]"])
    }

    @Test func `E-GATE-10 the tree's test names hold none of the four characters`() throws {
        #expect(try Repo.lintTree().filter { $0.contains("[test-name]") } == [])
        let rules = try Repo.script("lint.py", ["--rules"])
        #expect(rules.output.contains("test-name      E-GATE-10"), "\(rules.output)")
    }
}
#endif
