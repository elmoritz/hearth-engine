#if os(macOS)
import Foundation
import Testing

/// E-GATE-7: a mutant whose test run the case limit stopped is no kill. Every test runs a copy of
/// `scripts/mutate.py` in a git repository of its own (`MutationRepo`), with a stand-in `swift` that answers a
/// mutated tree apart from the unmutated one: it fails, passes, does not build, or never ends by itself, so that
/// only the script's limit ends it. No real build is started.
@Suite struct MutationTimeoutTests {
    static let green = (code: 0, output: "Test run with 19 tests in 2 suites passed after 0.5 seconds.\n")
    static let nothingJudged =
        "mutate: no mutant was judged: every one that built was stopped by the case limit, "
        + "so this run shows nothing about the changed lines"
    static let noneTested =
        "mutate: no mutant was judged: none got as far as its tests, so this run shows nothing about the changed lines"
    static let timeoutOfTheOneLine =
        "TIMEOUT Sources/E/A.swift:2 [< to <=] `if x < lo { return lo }` -> `if x <= lo { return lo }`"

    /// Two changed lines with one mutant each: `x <= lo` on line 2 and `x >= hi` on line 3.
    static let twoLines = MutationRepo.Change(
        path: "Sources/E/A.swift", base: "func clamp(_ x: Int, _ lo: Int, _ hi: Int) -> Int {\n    return x\n}\n",
        head: "func clamp(_ x: Int, _ lo: Int, _ hi: Int) -> Int {\n    if x < lo { return lo }\n    if x > hi { return hi }\n"
            + "    return x\n}\n")

    /// Twelve changed lines with two mutants each: lines 2 to 7 of a file that was there, and a new file of six.
    static let twelveLines = [
        MutationRepo.Change(
            path: "Sources/E/A.swift", base: "func a(_ x: Int) -> Int {\n    return x\n}\n",
            head: "func a(_ x: Int) -> Int {\n" + (10..<16).map { "    if x < \($0) { return \($0) }\n" }.joined()
                + "    return x\n}\n"),
        MutationRepo.Change(
            path: "Sources/E/B.swift", base: nil, head: (20..<26).map { "let b\($0) = c < \($0)\n" }.joined()),
    ]

    struct Report: Decodable {
        struct Mutant: Decodable, Equatable {
            let file: String
            let line: Int
            let `operator`: String
            let state: String
        }

        let possible: Int
        let results: [Mutant]
    }

    static func report(_ file: URL) throws -> Report {
        try JSONDecoder().decode(Report.self, from: Data(contentsOf: file))
    }

    static func lines(_ output: String) -> [String] {
        output.split(separator: "\n").map(String.init)
    }

    // MARK: happy

    @Test func `E-GATE-7 a mutant the tests fail on is killed and one they pass on survives, counted apart`() throws {
        let repo = try MutationRepo(
            "apart", test: Self.green, changes: [Self.twoLines],
            rules: [.init(command: "test", needle: "x >= hi", answer: .exit(1))])
        defer { repo.remove() }
        let out = repo.url.appendingPathComponent("run/mutation.json")

        let result = try repo.mutate(["--out", out.path])

        let lines = Self.lines(result.output)
        #expect(result.code == 0)
        #expect(lines.count == 2)
        #expect(lines.first?.hasPrefix("mutation: 2 of 2 possible mutants run (2 planned, ") == true)
        #expect(
            lines.first?.contains("s): 1 killed, 1 survived, 0 timed out, 0 invalid; case limit 60.0s (2 x the unmutated run's ")
                == true)
        #expect(lines.last == "SURVIVED Sources/E/A.swift:2 [< to <=] `if x < lo { return lo }` -> `if x <= lo { return lo }`")
        #expect(
            try Self.report(out).results == [
                .init(file: "Sources/E/A.swift", line: 3, operator: "> to >=", state: "killed"),
                .init(file: "Sources/E/A.swift", line: 2, operator: "< to <=", state: "survived"),
            ])
        #expect(try repo.text("Sources/E/A.swift") == Self.twoLines.head)
    }

    @Test func `E-GATE-7 three mutants of a twelve-line diff are its middle and the middles of its halves`() throws {
        let repo = try MutationRepo("spread", test: Self.green, changes: Self.twelveLines)
        defer { repo.remove() }
        let three = repo.url.appendingPathComponent("run/three.json")
        let all = repo.url.appendingPathComponent("run/all.json")

        let result = try repo.mutate(["--max", "3", "--out", three.path])
        let whole = try repo.mutate(["--max", "24", "--out", all.path])

        #expect(result.code == 0)
        #expect(Self.lines(result.output).first?.hasPrefix("mutation: 3 of 24 possible mutants run (3 planned, ") == true)
        let picked = try Self.report(three).results
        // The twelve lines in file and line order are A:2...7 then B:1...6; the 7th, the 4th and the 10th of them.
        #expect(
            picked == [
                .init(file: "Sources/E/B.swift", line: 1, operator: "< to <=", state: "survived"),
                .init(file: "Sources/E/A.swift", line: 5, operator: "< to <=", state: "survived"),
                .init(file: "Sources/E/B.swift", line: 4, operator: "< to <=", state: "survived"),
            ])
        // What the plan was before this row ran first: the first lines of the first file.
        #expect(!picked.contains { $0.file == "Sources/E/A.swift" && $0.line < 5 })
        #expect(try Self.report(three).possible == 24)

        // A longer plan starts with the shorter one, reaches every line once, and only then takes second mutants.
        let every = try Self.report(all).results
        #expect(whole.code == 0)
        #expect(every.count == 24)
        #expect(Array(every.prefix(3)) == picked)
        #expect(Set(every.prefix(12).map { "\($0.file):\($0.line)" }).count == 12)
        #expect(Set(every.prefix(12).map(\.operator)) == ["< to <="])
        #expect(Set(every.suffix(12).map(\.operator)) == ["int literal plus one"])
    }

    @Test func `E-GATE-7 the script's self-test passes with its timeout, limit and spread checks`() throws {
        let result = try Repo.script("mutate.py", ["--self-test"])
        let last = Self.lines(result.output).last ?? ""
        let counts = last.replacingOccurrences(of: "mutate self-test: ", with: "").split(separator: "/").map { Int($0) }

        #expect(result.code == 0)
        #expect(!result.output.contains("FAIL"))
        #expect(counts.count == 2)
        #expect(counts.first == counts.last)
        // 78 checks as of this row: the 40 there were, one more on a stopped baseline and the 37 of `timeout_checks`.
        #expect((counts.first.flatMap { $0 } ?? 0) >= 78)
    }

    // MARK: unhappy

    @Test func `E-GATE-7 a mutant stopped by the limit is a timeout and a run of only timeouts exits 2`() throws {
        let repo = try MutationRepo(
            "stopped", test: Self.green, rules: [.init(command: "test", needle: "x <= lo", answer: .hang)])
        defer { repo.remove() }
        let out = repo.url.appendingPathComponent("run/mutation.json")

        let result = try repo.mutate(["--case-floor", "1", "--out", out.path])

        let lines = Self.lines(result.output)
        #expect(result.code == 2)
        #expect(lines.count == 3)
        #expect(lines.first?.hasPrefix("mutation: 1 of 1 possible mutants run (1 planned, ") == true)
        #expect(lines.first?.contains("s): 0 killed, 0 survived, 1 timed out, 0 invalid; case limit ") == true)
        #expect(lines.dropFirst().first == Self.timeoutOfTheOneLine)
        #expect(lines.last == Self.nothingJudged)
        #expect(
            try Self.report(out).results == [.init(file: "Sources/E/A.swift", line: 2, operator: "< to <=", state: "timeout")])
        #expect(try String(contentsOf: out, encoding: .utf8).contains("killed") == false)
        // The tree is as committed, and the build after the last mutant ran.
        #expect(try repo.text("Sources/E/A.swift") == MutationRepo.Change.oneLine.head)
        #expect(repo.calls == ["build", "test", "build", "test", "build"])
    }

    @Test func `E-GATE-7 a timeout beside a kill is reported and the run exits 0`() throws {
        let repo = try MutationRepo(
            "beside", test: Self.green, changes: [Self.twoLines],
            rules: [
                .init(command: "test", needle: "x >= hi", answer: .hang),
                .init(command: "test", needle: "x <= lo", answer: .exit(1)),
            ])
        defer { repo.remove() }

        // Five seconds: the limit must stop the run that hangs and never the one that fails at once. The margin is
        // the five seconds less what a `sh` that greps one file and exits takes, some milliseconds on an idle
        // machine. A machine loaded enough to stretch that past five seconds turns this test red (the kill
        // would read `2 timed out` and exit 2), never green by accident; a longer floor is that much test time.
        let result = try repo.mutate(["--case-floor", "5"])

        let lines = Self.lines(result.output)
        #expect(result.code == 0)
        #expect(lines.count == 2)
        #expect(lines.first?.contains("s): 1 killed, 0 survived, 1 timed out, 0 invalid; case limit ") == true)
        #expect(lines.last == "TIMEOUT Sources/E/A.swift:3 [> to >=] `if x > hi { return hi }` -> `if x >= hi { return hi }`")
        #expect(!result.output.contains("no mutant was judged"))
    }

    @Test(arguments: [
        (["--case-factor", "0.5"], "mutate: --case-factor must be a number of at least 1 (the case limit is that many times the unmutated run)"),
        (["--case-factor", "nan"], "mutate: --case-factor must be a number of at least 1 (the case limit is that many times the unmutated run)"),
        (["--case-floor", "-1"], "mutate: --case-floor must be a number of seconds, 0 or more"),
        (["--baseline-seconds", "0"], "mutate: --baseline-seconds must be a number of seconds above 0 (it limits the unmutated test run and each mutant's build)"),
        (["--baseline-seconds", "-5"], "mutate: --baseline-seconds must be a number of seconds above 0 (it limits the unmutated test run and each mutant's build)"),
    ])
    func `E-GATE-7 a factor below one, a floor below zero and a baseline limit of no seconds are refused before anything is built`(
        options: [String], said: String
    ) throws {
        let repo = try MutationRepo("refused\(options[1])", test: Self.green)
        defer { repo.remove() }

        let result = try repo.mutate(options)

        #expect(result.code == 1)
        #expect(result.output == said + "\n")
        #expect(repo.calls == [])
    }

    @Test func `E-GATE-7 an unmutated run that outlasts the baseline limit ends the script, said as stopped and not as red`() throws {
        // The unmutated tests take three seconds and may take one.
        let repo = try MutationRepo("baseline-limit", test: Self.green, testSeconds: 3)
        defer { repo.remove() }

        let result = try repo.mutate(["--baseline-seconds", "1"])

        #expect(result.code == 1)
        #expect(
            Self.lines(result.output) == [
                "mutate: the unmutated tests do not end within --baseline-seconds; fix that first",
                "mutate: the whole output was not kept; pass --baseline-out FILE to keep it",
                "mutate: the unmutated test run was stopped after 1 s",
            ])
        // No mutant was built: the stand-in saw the unmutated build and the run that was stopped.
        #expect(repo.calls == ["build", "test"])
        #expect(try repo.text("Sources/E/A.swift") == MutationRepo.Change.oneLine.head)
    }

    @Test func `E-GATE-7 a mutant whose build the baseline limit stopped is invalid and the run says that none was tested`() throws {
        let repo = try MutationRepo(
            "build-limit", test: Self.green, rules: [.init(command: "build", needle: "x <= lo", answer: .hang)])
        defer { repo.remove() }

        let result = try repo.mutate(["--baseline-seconds", "2"])

        let lines = Self.lines(result.output)
        #expect(result.code == 0)
        #expect(lines.count == 2)
        #expect(lines.first?.contains("s): 0 killed, 0 survived, 0 timed out, 1 invalid; case limit 60.0s ") == true)
        #expect(lines.last == Self.noneTested)
        // The mutant's tests were not run.
        #expect(repo.calls == ["build", "test", "build", "build"])
        // The build's limit is `--baseline-seconds`, two seconds, and not the case limit of sixty: the head line's
        // own time for the mutants says which of the two stopped it.
        let took = (lines.first ?? "").components(separatedBy: "(1 planned, ").last?.components(separatedBy: "s): ").first
        let seconds = Int(took ?? "") ?? -1
        #expect(seconds >= 2)
        #expect(seconds < 30)
    }

    // MARK: edge

    @Test func `E-GATE-7 the limit follows the unmutated run of the same selection and the floor holds below it`() throws {
        // An unmutated run of one second, so three times it is a number the head line can show.
        let slow = try MutationRepo("follows", test: Self.green, testSeconds: 1)
        defer { slow.remove() }
        let quick = try MutationRepo("floor", test: Self.green)
        defer { quick.remove() }

        let followed = try slow.mutate(["--case-factor", "3", "--case-floor", "0", "--filter", "StandIn"])
        let floored = try quick.mutate(["--case-floor", "30"])

        let said = (Self.lines(followed.output).first ?? "").components(separatedBy: "; case limit ").last ?? ""
        let numbers = said.components(separatedBy: "s (3 x the unmutated run's ")
        let limit = Double(numbers.first ?? "") ?? -1
        let unmutated = Double((numbers.last ?? "").replacingOccurrences(of: "s)", with: "")) ?? -1
        // The mutant's run takes the one second of the unmutated one and its limit is three: it ends and passes.
        // Stopped at the limit it would read `1 timed out` and exit 2.
        #expect(followed.code == 0)
        #expect(Self.lines(followed.output).first?.contains("s): 0 killed, 1 survived, 0 timed out, 0 invalid; case limit ") == true)
        #expect(numbers.count == 2)
        #expect(unmutated >= 1.0)
        #expect(limit >= 3.0)
        // Both are printed to a tenth of a second.
        #expect(abs(limit - 3 * unmutated) <= 0.21)
        // The run that was timed and the mutant's run are one command, filter and all.
        let build = "build --build-tests --enable-code-coverage"
        let test = "test --skip-build --filter StandIn"
        #expect(slow.arguments == [build, test, build, test, build])

        #expect(floored.code == 0)
        #expect(Self.lines(floored.output).first?.contains("; case limit 30.0s (2 x the unmutated run's ") == true)
    }

    /// The negative control: the script with a timeout read as a kill again, which is what it did until HE-156.
    @Test func `E-GATE-7 control a stopped mutant counts as killed when the limit's code is read as a failure`() throws {
        let repo = try MutationRepo(
            "control-old-rule", test: Self.green, rules: [.init(command: "test", needle: "x <= lo", answer: .hang)])
        defer { repo.remove() }
        try repo.breakScript(replacing: "return \"timeout\" if code == TIMED_OUT else \"killed\"", with: "return \"killed\"")

        let result = try repo.mutate(["--case-floor", "1"])

        let lines = Self.lines(result.output)
        #expect(result.code == 0)
        #expect(lines.count == 1)
        #expect(lines.first?.contains("s): 1 killed, 0 survived, 0 timed out, 0 invalid; case limit ") == true)
        #expect(!result.output.contains("TIMEOUT"))
    }

    @Test func `E-GATE-7 a mutant that does not build is invalid and a run of only those exits 0 and says that none was tested`() throws {
        let repo = try MutationRepo(
            "invalid", test: Self.green, rules: [.init(command: "build", needle: "x <= lo", answer: .exit(1))])
        defer { repo.remove() }

        let result = try repo.mutate([])

        let lines = Self.lines(result.output)
        #expect(result.code == 0)
        #expect(lines.count == 2)
        #expect(lines.first?.contains("s): 0 killed, 0 survived, 0 timed out, 1 invalid; case limit 60.0s ") == true)
        #expect(lines.last == Self.noneTested)
        // The unmutated build and tests, the mutant's build, which fails, and the build that follows the last mutant.
        #expect(repo.calls == ["build", "test", "build", "build"])
    }
}
#endif
