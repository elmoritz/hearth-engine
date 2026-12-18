#if os(macOS)
import Foundation
import Testing

/// E-GATE-8 (HE-157): a command the gate or the mutation step stops at its limit takes its whole process tree with
/// it, and a gate run stops what an earlier one left in its checkout. The mutation tests run a copy of
/// `scripts/mutate.py` (`MutationRepo`) whose stand-in test run never ends and has a child that ignores SIGTERM and
/// allocates in a loop, the shape of a `swift test` and its `swiftpm-testing-helper`; the gate test runs a copy of
/// `scripts/gate` (`GateRepo`) in a checkout where a process was left behind. Whether a process is alive is asked
/// of `ps` after the script returned; a zombie is dead.
@Suite struct ProcessGroupTests {
    static let tests = (code: 0, output: "Test run with 19 tests in 2 suites passed after 0.5 seconds.\n")

    /// The two pids the stand-in's fixture wrote: its own and its child's.
    static func pids(_ repo: MutationRepo) throws -> [Int32] {
        try repo.text("stand-in/hang.pids").split(separator: " ").compactMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    // MARK: happy

    @Test func `E-GATE-8 a mutant whose tests hang with a child that ignores SIGTERM leaves neither process behind`() throws {
        let repo = try MutationRepo(
            "tree", test: Self.tests, rules: [.init(command: "test", needle: "x <= lo", answer: .hangWithChild)])
        defer { repo.remove() }

        let result = try repo.mutate(["--case-floor", "1"])

        let pids = try Self.pids(repo)
        defer { Processes.kill(pids) }
        #expect(result.code == 2)
        #expect(result.output.contains(
            "\nTIMEOUT Sources/E/A.swift:2 [< to <=] `if x < lo { return lo }` -> `if x <= lo { return lo }`\n"))
        #expect(pids.count == 2)
        #expect(Processes.alive(pids) == [])
    }

    @Test func `E-GATE-8 the start of a gate run reports and stops an orphan left in its checkout`() throws {
        let repo = try GateRepo("orphan")
        defer { repo.remove() }
        let orphan = try Processes.orphan(in: repo.url, marked: true)
        // The shape of a `scripts/gate` started through `loop-log --pid`: a launchd child working here, unmarked.
        let bystander = try Processes.orphan(in: repo.url, marked: false)
        defer { Processes.kill([orphan, bystander]) }
        #expect(Processes.alive([orphan, bystander]) == [orphan, bystander])

        let run = try repo.finishedRun {}

        let lines = try run.output().split(separator: "\n").map(String.init)
        #expect(run.exitText == "0\n")
        #expect(lines.first?.hasPrefix("gate: full run at .build/gate/") == true)
        let said = lines.dropFirst().first ?? ""
        #expect(said.hasPrefix("orphans    warn stopped 1 process(es) left in this checkout, at the run's start: pid \(orphan) ("))
        #expect(said.hasSuffix(", marked)"))
        #expect(!said.contains("\(bystander)"))
        #expect(lines.filter { $0.hasPrefix("orphans") }.count == 1)
        let summary = try GateRepo.summary(of: run)
        let orphans = try #require(summary["orphans"] as? [String: Any])
        let start = try #require(orphans["start"] as? [[String: Any]])
        #expect(start.map { $0["pid"] as? Int } == [Int(orphan)])
        #expect(start.map { $0["why"] as? String } == ["marked"])
        #expect((orphans["end"] as? [Any])?.isEmpty == true)
        // The marked one is gone; the unmarked one is left alone.
        #expect(Processes.alive([orphan, bystander]) == [bystander])
    }

    @Test func `E-GATE-8 the self-tests of the process runner and the doctor pass`() throws {
        for (script, said) in [("proctree.py", "proctree self-test: "), ("loop-doctor", "loop-doctor self-test: ")] {
            let result = try Repo.script(script, ["--self-test"])
            let last = result.output.split(separator: "\n").last.map(String.init) ?? ""
            let counts = last.replacingOccurrences(of: said, with: "").split(separator: "/").map { Int($0) }

            #expect(result.code == 0, "\(script): \(result.output)")
            #expect(!result.output.contains("FAIL"))
            #expect(counts.count == 2)
            #expect(counts.first == counts.last)
            #expect((counts.first.flatMap { $0 } ?? 0) > 0)
        }
    }

    // MARK: unhappy

    /// The negative control: `mutate.py` with `sh` as it was until HE-157, whose limit kills the direct child alone.
    @Test func `E-GATE-8 control the old runner leaves the child that ignores SIGTERM alive`() throws {
        let repo = try MutationRepo(
            "control-old-runner", test: Self.tests, rules: [.init(command: "test", needle: "x <= lo", answer: .hangWithChild)])
        defer { repo.remove() }
        try repo.breakScript(
            replacing: "    code, out, timed_out = proctree.run(cmd, cwd=cwd, timeout=timeout)\n"
                + "    return (TIMED_OUT, \"timeout\") if timed_out else (code, out)\n",
            with: "    try:\n"
                + "        r = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=timeout)\n"
                + "        return r.returncode, r.stdout + r.stderr\n"
                + "    except subprocess.TimeoutExpired:\n"
                + "        return TIMED_OUT, \"timeout\"\n")

        let result = try repo.mutate(["--case-floor", "1"])

        let pids = try Self.pids(repo)
        defer { Processes.kill(pids) }
        #expect(result.code == 2)
        #expect(pids.count == 2)
        // The stand-in the limit killed is gone; its child, which ignores SIGTERM, lives on.
        #expect(Processes.alive(pids) == Array(pids.dropFirst()))
    }
}

/// Processes of the tests: which of some pids are alive, and orphans to leave in a folder.
enum Processes {
    /// Those of `pids` that are alive by `ps`, in the order given; a zombie is not.
    static func alive(_ pids: [Int32]) -> [Int32] {
        let text = run(["ps", "-axo", "pid=,stat="])
        var living = Set<Int32>()
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: " ")
            if fields.count == 2, let pid = Int32(fields[0]), !fields[1].hasPrefix("Z") {
                living.insert(pid)
            }
        }
        return pids.filter { living.contains($0) }
    }

    /// Starts a sleeping process in `folder` whose parent is gone (`proctree.spawn_orphan`), with the gate's mark for
    /// that folder or without it. -> its pid.
    static func orphan(in folder: URL, marked: Bool) throws -> Int32 {
        let code = "import sys; sys.path.insert(0, sys.argv[1]); import proctree; "
            + "print(proctree.spawn_orphan(sys.argv[2], mark=sys.argv[2] if sys.argv[3] == 'yes' else None))"
        let said = run(["python3", "-I", "-B", "-c", code, Repo.root.appendingPathComponent("scripts").path, folder.path,
                        marked ? "yes" : "no"])
        return try #require(Int32(said.trimmingCharacters(in: .whitespacesAndNewlines)), "spawn_orphan said: \(said)")
    }

    static func kill(_ pids: [Int32]) {
        for pid in pids where pid > 1 {
            Darwin.kill(pid, SIGKILL)
        }
    }

    private static func run(_ command: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = command
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
#endif
