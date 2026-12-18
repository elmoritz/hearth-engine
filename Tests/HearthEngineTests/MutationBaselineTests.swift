#if os(macOS)
import Foundation
import Testing

/// E-GATE-2: what the mutation step says when its unmutated run is red. Every test runs a copy of
/// `scripts/mutate.py` in a git repository of its own, with a stand-in `swift` first on `PATH` that prints a
/// fixture and exits as told, so the baseline in `run` is the code under test and no real build is started.
/// The fixtures' wording is Swift Testing's, copied from a red run of this suite; the test and the file they
/// name exist nowhere in it, so an expectation that fails here prints no real test's name into a log.
@Suite struct MutationBaselineTests {
    static let flaky = "a stand-in test that fails in no suite"
    static let place = "NoSuchStandInTests.swift:212:9"
    static let message = "Expectation failed: (measured → 4096) == (expected → 0)"
    static let head = "mutate: the unmutated tests do not pass; fix that first"

    // MARK: happy

    @Test func `E-GATE-2 a red baseline names the failed test and keeps the whole output`() throws {
        let red = RedRun.oneIssueTwentyFromTheEnd
        let repo = try MutationRepo("names", test: (1, red.output))
        defer { repo.remove() }
        let kept = repo.url.appendingPathComponent("run/mutation-baseline.log")

        let result = try repo.mutate(["--baseline-out", kept.path])

        #expect(result.code == 1)
        #expect(
            result.output == """
                \(Self.head)
                mutate: the whole output is in \(kept.path)
                mutate: 1 test failed:
                  Test "\(Self.flaky)": 1 issue, first at \(Self.place): \(Self.message)
                \(red.closing)

                """)
        #expect(
            try String(contentsOf: kept, encoding: .utf8) == """
                $ swift build --build-tests --enable-code-coverage
                \(MutationRepo.greenBuild)
                [exit 0]
                $ swift test --skip-build
                \(red.output)
                [exit 1]

                """)
        #expect(repo.calls == ["build", "test"])
    }

    @Test func `E-GATE-2 a green baseline writes nothing and the mutants run as before`() throws {
        let repo = try MutationRepo("green", test: (0, "Test run with 19 tests in 2 suites passed after 0.5 seconds.\n"))
        defer { repo.remove() }
        let kept = repo.url.appendingPathComponent("run/mutation-baseline.log")
        let before = repo.url.appendingPathComponent("run/before.json")
        let after = repo.url.appendingPathComponent("run/after.json")

        let plain = try repo.mutate(["--out", before.path])
        let withOption = try repo.mutate(["--out", after.path, "--baseline-out", kept.path])

        let survivor = "SURVIVED Sources/E/A.swift:2 [< to <=] `if x < lo { return lo }` -> `if x <= lo { return lo }`"
        for result in [plain, withOption] {
            let lines = result.output.split(separator: "\n").map(String.init)
            #expect(result.code == 0)
            #expect(lines.count == 2)
            #expect(lines.first?.hasPrefix("mutation: 1 of 1 possible mutants run (1 planned, ") == true)
            #expect(lines.first?.contains("s): 0 killed, 1 survived, 0 timed out, 0 invalid; case limit 60.0s (2 x the unmutated run's ") == true)
            #expect(lines.last == survivor)
        }
        #expect(!FileManager.default.fileExists(atPath: kept.path))
        #expect(try Data(contentsOf: before) == Data(contentsOf: after))
        #expect(try String(contentsOf: after, encoding: .utf8).contains("\"state\": \"survived\""))
    }

    @Test func `E-GATE-2 the script's self-test passes with its baseline checks`() throws {
        let result = try Repo.script("mutate.py", ["--self-test"])
        let last = result.output.split(separator: "\n").last.map(String.init) ?? ""
        let counts = last.replacingOccurrences(of: "mutate self-test: ", with: "").split(separator: "/").map { Int($0) }

        #expect(result.code == 0)
        #expect(!result.output.contains("FAIL"))
        #expect(counts.count == 2)
        #expect(counts.first == counts.last)
        // Sixteen checks were there before this row; the rest are the baseline's.
        #expect((counts.first.flatMap { $0 } ?? 0) > 16)
    }

    // MARK: unhappy

    @Test func `E-GATE-2 a build failure keeps its output and says the tests do not build`() throws {
        let broken = """
            Compiling HearthEngine A.swift
            Sources/E/A.swift:2:17: error: cannot find 'lo' in scope
            Sources/E/A.swift:2:17: error: cannot find 'lo' in scope
            error: fatalError

            """
        let repo = try MutationRepo("build", build: (1, broken), test: (0, "never run\n"))
        defer { repo.remove() }
        let kept = repo.url.appendingPathComponent("run/mutation-baseline.log")

        let result = try repo.mutate(["--baseline-out", kept.path])

        #expect(result.code == 1)
        #expect(
            result.output == """
                mutate: the unmutated tests do not build; fix that first
                mutate: the whole output is in \(kept.path)
                Sources/E/A.swift:2:17: error: cannot find 'lo' in scope
                error: fatalError

                """)
        #expect(
            try String(contentsOf: kept, encoding: .utf8)
                == "$ swift build --build-tests --enable-code-coverage\n\(broken)\n[exit 1]\n")
        #expect(repo.calls == ["build"])
    }

    @Test func `E-GATE-2 a red baseline without the option still names the test and writes no file`() throws {
        let red = RedRun.oneIssueTwentyFromTheEnd
        let repo = try MutationRepo("optionless", test: (1, red.output))
        defer { repo.remove() }
        let before = try repo.files()

        let result = try repo.mutate([])

        #expect(result.code == 1)
        #expect(
            result.output == """
                \(Self.head)
                mutate: the whole output was not kept; pass --baseline-out FILE to keep it
                mutate: 1 test failed:
                  Test "\(Self.flaky)": 1 issue, first at \(Self.place): \(Self.message)
                \(red.closing)

                """)
        #expect(try repo.files() == before)
    }

    @Test func `E-GATE-2 a red run that names no test falls back to the last eight lines`() throws {
        let crash = (1...12).map { "crash line \($0)" }.joined(separator: "\n") + "\n"
        let repo = try MutationRepo("crash", test: (1, crash))
        defer { repo.remove() }
        let kept = repo.url.appendingPathComponent("run/mutation-baseline.log")

        let result = try repo.mutate(["--baseline-out", kept.path])

        #expect(result.code == 1)
        #expect(
            result.output
                == (["\(Self.head)", "mutate: the whole output is in \(kept.path)"] + (5...12).map { "crash line \($0)" })
                .joined(separator: "\n") + "\n")
        #expect(try String(contentsOf: kept, encoding: .utf8).contains("crash line 1\n"))
    }

    @Test func `E-GATE-2 an output that cannot be kept is said and the test is still named`() throws {
        let red = RedRun.oneIssueTwentyFromTheEnd
        let repo = try MutationRepo("unwritable", test: (1, red.output))
        defer { repo.remove() }
        // Below a file: the folder cannot be made.
        let kept = repo.url.appendingPathComponent("stand-in/swift/below/mutation-baseline.log")

        let result = try repo.mutate(["--baseline-out", kept.path])

        #expect(result.code == 1)
        #expect(
            result.output == """
                \(Self.head)
                mutate: the whole output could not be kept in \(kept.path): NotADirectoryError
                mutate: 1 test failed:
                  Test "\(Self.flaky)": 1 issue, first at \(Self.place): \(Self.message)
                \(red.closing)

                """)
    }

    @Test func `E-GATE-2 a run that died after a failure ends at its error line, not as an ordinary failure`() throws {
        let died = [
            RedRun.symbol + "Test run started.",
            RedRun.issue(Self.flaky, place: Self.place, message: Self.message),
            RedRun.symbol + "Test \"E-HAR-1 a passing test 0\" passed after 0.001 seconds.",
            "error: Exited with unexpected signal code 11",
            "",
        ].joined(separator: "\n")
        let repo = try MutationRepo("died", test: (1, died))
        defer { repo.remove() }

        let result = try repo.mutate([])

        #expect(result.code == 1)
        #expect(
            result.output == """
                \(Self.head)
                mutate: the whole output was not kept; pass --baseline-out FILE to keep it
                mutate: 1 test failed:
                  Test "\(Self.flaky)": 1 issue, first at \(Self.place): \(Self.message)
                mutate: the run did not end; its output ends: error: Exited with unexpected signal code 11

                """)
    }

    @Test func `E-GATE-2 a suite's line and a detail line that quotes a failure name no test`() throws {
        let failing = [
            RedRun.issue(Self.flaky, place: Self.place, message: Self.message),
            "\u{100135}  line → \"Test \"E-SORT-1 quoted in a detail\" recorded an issue at Quoted.swift:1:1: no\"",
            RedRun.symbol + "Test \"\(Self.flaky)\" failed after 0.104 seconds with 1 issue.",
            RedRun.symbol + "Suite \"Golden Test Suite\" failed after 0.200 seconds with 1 issue.",
        ]
        let red = RedRun(failing: failing, passed: 2, closing: "Test run with 3 tests in 1 suite failed after 0.300 seconds with 1 issue.")
        let repo = try MutationRepo("anchored", test: (1, red.output))
        defer { repo.remove() }

        let result = try repo.mutate([])

        #expect(
            result.output == """
                \(Self.head)
                mutate: the whole output was not kept; pass --baseline-out FILE to keep it
                mutate: 1 test failed:
                  Test "\(Self.flaky)": 1 issue, first at \(Self.place): \(Self.message)
                \(red.closing)

                """)
    }

    // MARK: edge

    /// The negative control: what the script printed before this row, on the same output.
    @Test func `E-GATE-2 the old tail of eight does not hold the failing line`() throws {
        let red = RedRun.oneIssueTwentyFromTheEnd
        let lines = red.output.split(separator: "\n").map(String.init)
        let repo = try MutationRepo("control", test: (1, red.output))
        defer { repo.remove() }

        let result = try repo.mutate([])

        #expect(lines[lines.count - 20].contains("Test \"\(Self.flaky)\" recorded an issue"))
        let oldPrint = lines.suffix(8).joined(separator: "\n")
        #expect(!oldPrint.contains(Self.flaky))
        #expect(result.output.contains(Self.flaky))
    }

    @Test func `E-GATE-2 many issues of one test are one line with a count and the ninth test is counted not listed`() throws {
        let names = (1...9).map { "E-SORT-\($0) a test" }
        var failing = (1...3).map { RedRun.issue(names[0], place: "A.swift:\($0):1", message: "issue \($0)") }
        failing += names.dropFirst().map { RedRun.issue($0, place: "B.swift:7:3", message: "Expectation failed: a == b") }
        let red = RedRun(failing: failing, passed: 30, closing: "Test run with 39 tests in 3 suites failed after 1.250 seconds with 11 issues.")
        let repo = try MutationRepo("many", test: (1, red.output))
        defer { repo.remove() }
        let kept = repo.url.appendingPathComponent("run/mutation-baseline.log")

        let result = try repo.mutate(["--baseline-out", kept.path])

        var expected = [Self.head, "mutate: the whole output is in \(kept.path)", "mutate: 9 tests failed:"]
        expected.append("  Test \"\(names[0])\": 3 issues, first at A.swift:1:1: issue 1")
        expected += names[1...7].map { "  Test \"\($0)\": 1 issue, first at B.swift:7:3: Expectation failed: a == b" }
        expected += ["  ... and 1 more", red.closing]
        #expect(result.output == expected.joined(separator: "\n") + "\n")
        // The gate prints twelve lines under a failed step's head line.
        #expect(expected.count - 1 == 12)
    }

    @Test func `E-GATE-2 a parameterised test and a test that only failed are named once each`() throws {
        let failing = [
            RedRun.symbol + "Test \"E-SORT-2 order holds\" recorded an issue with 1 argument value → 3 at Sort.swift:4:5: "
                + "Expectation failed: a < b",
            RedRun.symbol + "Test \"E-SORT-2 order holds\" failed after 0.100 seconds with 1 issue.",
            RedRun.symbol + "Test \"E-TIME-1 a \"quoted\" name\" failed after 60.000 seconds with 1 issue.",
            RedRun.symbol + "Test redQuad() recorded an issue at Quad.swift:9:9: Caught error: .noDevice",
        ]
        let red = RedRun(failing: failing, passed: 2, closing: "Test run with 5 tests in 1 suite failed after 60.100 seconds with 3 issues.")
        let repo = try MutationRepo("forms", test: (1, red.output))
        defer { repo.remove() }

        let result = try repo.mutate([])

        #expect(
            result.output == """
                \(Self.head)
                mutate: the whole output was not kept; pass --baseline-out FILE to keep it
                mutate: 3 tests failed:
                  Test "E-SORT-2 order holds": 1 issue, first with 1 argument value → 3 at Sort.swift:4:5: Expectation failed: a < b
                  Test "E-TIME-1 a "quoted" name": failed, no issue line
                  Test redQuad(): 1 issue, first at Quad.swift:9:9: Caught error: .noDevice
                \(red.closing)

                """)
    }
}

/// The output of a red `swift test`, as Swift Testing prints it.
struct RedRun {
    /// The SF Symbols character Swift Testing puts before a line on macOS, and its two spaces.
    static let symbol = "\u{100884}  "

    let output: String
    let closing: String

    init(failing: [String], passed: Int, closing: String) {
        var lines = [Self.symbol + "Test run started."]
        lines += failing
        lines += (0..<passed).map { Self.symbol + "Test \"E-HAR-1 a passing test \($0)\" passed after 0.001 seconds." }
        lines.append(Self.symbol + closing)
        self.output = lines.joined(separator: "\n") + "\n"
        self.closing = closing
    }

    static func issue(_ name: String, place: String, message: String) -> String {
        symbol + "Test \"\(name)\" recorded an issue at \(place): \(message)"
    }

    /// One issue of one test, 20 lines from the end: the HE-66 run, where the last eight lines named nothing.
    static var oneIssueTwentyFromTheEnd: RedRun {
        let name = MutationBaselineTests.flaky
        return RedRun(
            failing: [
                issue(name, place: MutationBaselineTests.place, message: MutationBaselineTests.message),
                symbol + "Test \"\(name)\" failed after 0.104 seconds with 1 issue.",
            ],
            passed: 17, closing: "Test run with 19 tests in 2 suites failed after 0.500 seconds with 1 issue.")
    }
}

/// A git repository in the temporary directory with changed, mutable lines under `Sources/` (one, unless the
/// test names its own files), a copy of `scripts/mutate.py`, and a stand-in `swift` that answers `build` and
/// `test` from files: the same answer every time, unless a rule names a text only a mutant puts into the sources.
struct MutationRepo {
    static let greenBuild = "Building for debugging...\nBuild complete! (0.10s)\n"

    /// A file under `Sources/` at the base (nil: it is new at the head) and at the head.
    struct Change {
        let path: String
        let base: String?
        let head: String

        /// One changed line with one mutant, `< to <=`.
        static let oneLine = Change(
            path: "Sources/E/A.swift", base: "func clamp(_ x: Int, _ lo: Int) -> Int {\n    return x\n}\n",
            head: "func clamp(_ x: Int, _ lo: Int) -> Int {\n    if x < lo { return lo }\n    return x\n}\n")
    }

    /// What the stand-in does for `command` (`build` or `test`) while some source holds `needle`, which is text a
    /// mutant writes and the unmutated sources do not hold: it exits with a code, or never ends by itself.
    struct Rule {
        enum Answer: Equatable {
            case exit(Int)
            case hang
            /// Never ends by itself, and has a child that ignores SIGTERM and allocates in a loop (proctree.py's
            /// fixture, E-GATE-8): the shape of a `swift test` with its `swiftpm-testing-helper`. The two pids are
            /// in `stand-in/hang.pids` once both run.
            case hangWithChild
        }

        let command: String
        let needle: String
        let answer: Answer
    }

    let url: URL

    init(
        _ name: String, build: (code: Int, output: String) = (0, greenBuild), test: (code: Int, output: String),
        changes: [Change] = [.oneLine], rules: [Rule] = [], testSeconds: Int = 0
    ) throws {
        let files = FileManager.default
        url = files.temporaryDirectory
            .appendingPathComponent("hearth-mutate-\(name)-\(ProcessInfo.processInfo.processIdentifier)")
        try? files.removeItem(at: url)
        for folder in ["Sources/E", "scripts", "stand-in"] {
            try files.createDirectory(at: url.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        // The script runs every command through `proctree.py` beside it (HE-157).
        for script in ["mutate.py", "proctree.py"] {
            try files.copyItem(
                at: Repo.root.appendingPathComponent("scripts/\(script)"), to: url.appendingPathComponent("scripts/\(script)"))
        }
        try write("// swift-tools-version: 6.0\n", to: "Package.swift")
        for change in changes {
            try write(change.base ?? "", to: change.path)
        }
        try git(["init", "--quiet"])
        try git(["add", "Package.swift"] + changes.filter { $0.base != nil }.map(\.path))
        try git(["commit", "--quiet", "-m", "base"])
        for change in changes {
            try write(change.head, to: change.path)
        }
        try git(["add"] + changes.map(\.path))
        try git(["commit", "--quiet", "-m", "change"])

        // The stand-in records its first argument (and all of them, in `arguments.txt`). While a source holds the
        // needle of a rule of that sub-command it answers as the rule says; `hang` never ends by itself, so only
        // the caller's limit ends it. Otherwise it waits `<argument>.seconds` when that file exists, and answers
        // from `<argument>.txt` and `<argument>.code`.
        let script = """
            #!/bin/sh
            here="$(dirname "$0")"
            echo "$1" >> "$here/calls.txt"
            echo "$*" >> "$here/arguments.txt"
            if [ -f "$here/$1.rules" ]; then
                while IFS='|' read -r needle answer; do
                    if grep -rqF -- "$needle" Sources; then
                        if [ "$answer" = hang ]; then exec sleep 120; fi
                        if [ "$answer" = hangWithChild ]; then
                            exec python3 -I -B -c 'import os, sys; sys.path.insert(0, "scripts"); import proctree; c = proctree.fixture_command(sys.argv[1]); os.execv(c[0], c)' "$here/hang.pids"
                        fi
                        echo "the stand-in met: $needle"
                        exit "$answer"
                    fi
                done < "$here/$1.rules"
            fi
            if [ -f "$here/$1.seconds" ]; then sleep "$(cat "$here/$1.seconds")"; fi
            cat "$here/$1.txt"
            exit "$(cat "$here/$1.code")"

            """
        try write(script, to: "stand-in/swift")
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.appendingPathComponent("stand-in/swift").path)
        try write(build.output, to: "stand-in/build.txt")
        try write("\(build.code)\n", to: "stand-in/build.code")
        try write(test.output, to: "stand-in/test.txt")
        try write("\(test.code)\n", to: "stand-in/test.code")
        for command in Set(rules.map(\.command)) {
            let lines = rules.filter { $0.command == command }.map { rule -> String in
                switch rule.answer {
                case .exit(let code): "\(rule.needle)|\(code)"
                case .hang: "\(rule.needle)|hang"
                case .hangWithChild: "\(rule.needle)|hangWithChild"
                }
            }
            try write(lines.joined(separator: "\n") + "\n", to: "stand-in/\(command).rules")
        }
        if testSeconds > 0 {
            try write("\(testSeconds)\n", to: "stand-in/test.seconds")
        }
    }

    /// Replaces `text`, which must be there once, in the copy of the script: how a control breaks the feature.
    func breakScript(replacing text: String, with broken: String) throws {
        let script = url.appendingPathComponent("scripts/mutate.py")
        let source = try String(contentsOf: script, encoding: .utf8)
        #expect(source.components(separatedBy: text).count == 2, "the script holds `\(text)` once")
        try source.replacingOccurrences(of: text, with: broken).write(to: script, atomically: true, encoding: .utf8)
    }

    /// The text of a file of the repository as it is now.
    func text(_ path: String) throws -> String {
        try String(contentsOf: url.appendingPathComponent(path), encoding: .utf8)
    }

    /// Every call of the stand-in `swift` with all its arguments, in order.
    var arguments: [String] {
        let text = (try? String(contentsOf: url.appendingPathComponent("stand-in/arguments.txt"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    /// Runs the copy of `mutate.py` over the one changed line, with the stand-in `swift` first on `PATH`.
    func mutate(_ arguments: [String]) throws -> (code: Int32, output: String) {
        try run(["python3", "-I", url.appendingPathComponent("scripts/mutate.py").path, "--base", "HEAD~1"] + arguments)
    }

    /// The sub-commands the stand-in `swift` was called with, in order.
    var calls: [String] {
        let text = (try? String(contentsOf: url.appendingPathComponent("stand-in/calls.txt"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
    }

    /// Every path below the repository except git's own and the stand-in's call record.
    func files() throws -> [String] {
        let all = try FileManager.default.subpathsOfDirectory(atPath: url.path)
        return all.filter { !$0.hasPrefix(".git") && $0 != "stand-in/calls.txt" && $0 != "stand-in/arguments.txt" }.sorted()
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    private func write(_ text: String, to path: String) throws {
        try text.write(to: url.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }

    private func git(_ arguments: [String]) throws {
        let identity = ["-c", "user.name=hearth", "-c", "user.email=hearth@example.invalid", "-c", "commit.gpgsign=false"]
        let result = try run(["git"] + identity + arguments)
        #expect(result.code == 0, "git \(arguments.joined(separator: " ")): \(result.output)")
    }

    private func run(_ command: [String]) throws -> (code: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = command
        process.currentDirectoryURL = url
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = url.appendingPathComponent("stand-in").path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        // The owner's git configuration (hooks, signing, templates) has no part in a test's repository.
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        process.environment = environment
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
#endif
