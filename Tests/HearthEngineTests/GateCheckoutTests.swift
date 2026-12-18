#if os(macOS)
import Foundation
import Testing

/// E-GATE-4: a gate run whose checkout moved under it is not proof. Every test runs a copy of `scripts/gate` in a
/// git repository of its own, so that repository is the checkout the run watches and the one the test moves; the
/// checkout these tests are built from is never switched. The copy's `full` tier needs no package: lint and
/// selftest run and the rest skip. `scripts/lint.py` there is a stand-in that waits for a file, which holds the
/// run in its first step. Nothing waits on time: the starter's first line is printed after the run has recorded
/// where the checkout is, and the rest is the starter's end.
@Suite struct GateCheckoutTests {
    // MARK: happy

    @Test func `E-GATE-4 a run whose checkout was switched ends with exit 3 and names both heads`() throws {
        let repo = try GateRepo("switched")
        defer { repo.remove() }
        let main = try repo.head("main")
        let other = try repo.head("other")
        let starter = try repo.start()
        #expect(starter.firstLine.hasPrefix("gate: full run at .build/gate/"))
        #expect(starter.firstLine.hasSuffix("head \(main), tree clean\n"))

        try repo.git(["switch", "--quiet", "other"])
        try repo.release()
        let rest = starter.finish()
        let run = try repo.run()

        #expect(rest.code == 3)
        let said = "the checkout moved under this run: it started at \(main) on main and is now at \(other) on other"
        #expect(rest.output.contains("checkout   FAIL \(said)\n"))
        // The run stopped at the step it moved under: the selftest step and the skips never ran.
        #expect(!rest.output.contains("selftest"))
        #expect(!rest.output.contains("skip"))
        #expect(rest.lastLine.hasPrefix("gate: exit 3 tier=full head=\(main) tree=clean "))
        #expect(run.exitText == "3\n")
        #expect(try repo.gate(["--wait", run.directory.path]).code == 3)
        #expect(!FileManager.default.fileExists(atPath: repo.url.appendingPathComponent(".build/gate/lock").path))
    }

    @Test func `E-GATE-4 covers refuses the run whose checkout was switched and says why`() throws {
        let repo = try GateRepo("refused")
        defer { repo.remove() }
        let main = try repo.head("main")
        let other = try repo.head("other")
        let run = try repo.finishedRun { try repo.git(["switch", "--quiet", "other"]) }
        let what = "it started at \(main) on main and is now at \(other) on other"
        let started = try repo.fullHead("main")

        let covers = try repo.gate(["--covers", run.directory.path, "main"])

        #expect(covers.code == 1)
        #expect(covers.output == "gate: the checkout moved under that run: \(what)\n")
        let meta = try String(contentsOf: run.directory.appendingPathComponent("meta.txt"), encoding: .utf8)
        #expect(meta.split(separator: "\n").filter { $0.hasPrefix("moved=") } == ["moved=\(what)"])
        let summary = try GateRepo.summary(of: run)
        #expect(summary["moved"] as? String == what)
        #expect(summary["exit"] as? Int == 3)
        #expect(summary["head"] as? String == started)
    }

    @Test func `E-GATE-4 control the same run with the checkout untouched is covered`() throws {
        let repo = try GateRepo("untouched")
        defer { repo.remove() }
        let main = try repo.head("main")
        let starter = try repo.start()

        try repo.release()
        let rest = starter.finish()
        let run = try repo.run()

        #expect(rest.code == 0)
        #expect(!rest.output.contains("checkout"))
        // The copy's gate and its proctree.py (HE-157).
        #expect(rest.output.contains("selftest   ok   2 script(s)"))
        #expect(rest.lastLine.hasPrefix("gate: exit 0 tier=full head=\(main) tree=clean "))
        #expect(run.exitText == "0\n")
        let meta = try String(contentsOf: run.directory.appendingPathComponent("meta.txt"), encoding: .utf8)
        #expect(!meta.contains("moved="))
        #expect(try GateRepo.summary(of: run)["moved"] == nil)
        let covers = try repo.gate(["--covers", run.directory.path])
        #expect(covers.code == 0)
        #expect(covers.output == "gate: covered: 0 docs-only path(s) changed since \(main)\n")
    }

    // MARK: unhappy

    @Test func `E-GATE-4 a commit made under the run ends it with exit 3`() throws {
        let repo = try GateRepo("commit")
        defer { repo.remove() }
        let before = try repo.head("main")
        var after = ""
        let run = try repo.finishedRun {
            try repo.write("a line\n", to: "NOTES.md")
            try repo.git(["add", "NOTES.md"])
            try repo.git(["commit", "--quiet", "-m", "notes"])
            after = try repo.head("main")
        }

        #expect(after != before)
        #expect(run.exitText == "3\n")
        let said = "the checkout moved under this run: it started at \(before) on main and is now at \(after) on main"
        #expect(try run.output().contains("checkout   FAIL \(said)\n"))
        // The commit touches a docs-only path, which a finished run would still cover: this one never finished.
        let covers = try repo.gate(["--covers", run.directory.path])
        #expect(covers.code == 1)
        #expect(covers.output.contains("the checkout moved under that run"))
    }

    @Test func `E-GATE-4 another branch at the same commit ends the run with exit 3`() throws {
        let repo = try GateRepo("twin")
        defer { repo.remove() }
        let main = try repo.head("main")
        let run = try repo.finishedRun { try repo.git(["switch", "--quiet", "twin"]) }

        #expect(try repo.head("twin") == main)
        #expect(run.exitText == "3\n")
        let said = "the checkout moved under this run: it started at \(main) on main and is now at \(main) on twin"
        #expect(try run.output().contains("checkout   FAIL \(said)\n"))
        #expect(try repo.gate(["--covers", run.directory.path]).code == 1)
    }

    @Test func `E-GATE-4 a checkout that was moved and put back ends the run with exit 3`() throws {
        let repo = try GateRepo("roundtrip")
        defer { repo.remove() }
        let main = try repo.head("main")
        let run = try repo.finishedRun {
            try repo.git(["switch", "--quiet", "other"])
            try repo.git(["switch", "--quiet", "main"])
        }

        #expect(run.exitText == "3\n")
        let what = "it was moved and put back to \(main) on main: its reflog now ends with "
            + "\"checkout: moving from other to main\""
        #expect(try run.output().contains("checkout   FAIL the checkout moved under this run: \(what)\n"))
        let covers = try repo.gate(["--covers", run.directory.path])
        #expect(covers.code == 1)
        #expect(covers.output == "gate: the checkout moved under that run: \(what)\n")
    }

    @Test func `E-GATE-4 covers refuses a recorded move whatever the exit code says`() throws {
        let repo = try GateRepo("recorded")
        defer { repo.remove() }
        let moved = try repo.finishedRun { try repo.git(["switch", "--quiet", "twin"]) }
        // Back where the run started, and its result rewritten to green: only the recorded move is left.
        try repo.git(["switch", "--quiet", "main"])
        try "0\n".write(to: moved.directory.appendingPathComponent("exit.txt"), atomically: true, encoding: .utf8)

        let covers = try repo.gate(["--covers", moved.directory.path])

        #expect(covers.code == 1)
        #expect(covers.output.hasPrefix("gate: the checkout moved under that run: it started at "))
    }

    @Test func `E-GATE-4 covers refuses a green run once a move is recorded in it`() throws {
        let repo = try GateRepo("appended")
        defer { repo.remove() }
        let run = try repo.finishedRun {}
        #expect(try repo.gate(["--covers", run.directory.path]).code == 0)
        let metaFile = run.directory.appendingPathComponent("meta.txt")
        let meta = try String(contentsOf: metaFile, encoding: .utf8)
        try (meta + "moved=it was said so\n").write(to: metaFile, atomically: true, encoding: .utf8)

        let covers = try repo.gate(["--covers", run.directory.path])

        #expect(covers.code == 1)
        #expect(covers.output == "gate: the checkout moved under that run: it was said so\n")
    }

    // MARK: edge

    @Test func `E-GATE-4 a detached head at the same commit counts as moved`() throws {
        let repo = try GateRepo("detached")
        defer { repo.remove() }
        let main = try repo.head("main")
        let run = try repo.finishedRun { try repo.git(["switch", "--quiet", "--detach"]) }

        #expect(run.exitText == "3\n")
        let said = "the checkout moved under this run: it started at \(main) on main and is now at \(main) on no branch"
        #expect(try run.output().contains("checkout   FAIL \(said)\n"))
    }

    @Test func `E-GATE-4 a run on a detached head that stays there is covered`() throws {
        let repo = try GateRepo("staysdetached")
        defer { repo.remove() }
        try repo.git(["switch", "--quiet", "--detach"])
        let run = try repo.finishedRun {}

        #expect(run.exitText == "0\n")
        let printed = try run.output()
        #expect(!printed.contains("checkout"))
        #expect(try repo.gate(["--covers", run.directory.path]).code == 0)
    }

    @Test func `E-GATE-4 a checkout that moves after the run ended does not void it`() throws {
        let repo = try GateRepo("afterwards")
        defer { repo.remove() }
        let run = try repo.finishedRun {}
        #expect(run.exitText == "0\n")

        try repo.git(["switch", "--quiet", "other"])

        // The run still proves the head it ran on; whether it proves another is the diff's to say, as before.
        let same = try repo.gate(["--covers", run.directory.path, "main"])
        #expect(same.code == 0)
        let moved = try repo.gate(["--covers", run.directory.path])
        #expect(moved.code == 1)
        #expect(moved.output == "gate: changed since: Sources/A.swift\n")
    }

    @Test func `E-GATE-4 a repository without a reflog is watched by head and branch`() throws {
        let quiet = try GateRepo("noreflog-quiet", reflog: false)
        defer { quiet.remove() }
        let untouched = try quiet.finishedRun {}
        #expect(!FileManager.default.fileExists(atPath: quiet.url.appendingPathComponent(".git/logs/HEAD").path))
        #expect(untouched.exitText == "0\n")
        #expect(try quiet.gate(["--covers", untouched.directory.path]).code == 0)

        let repo = try GateRepo("noreflog-moved", reflog: false)
        defer { repo.remove() }
        let main = try repo.head("main")
        let other = try repo.head("other")
        let run = try repo.finishedRun { try repo.git(["switch", "--quiet", "other"]) }
        #expect(run.exitText == "3\n")
        let said = "the checkout moved under this run: it started at \(main) on main and is now at \(other) on other"
        #expect(try run.output().contains("checkout   FAIL \(said)\n"))
    }

    @Test func `E-GATE-4 the script's self-test passes with its checkout checks`() throws {
        let result = try Repo.script("gate", ["--self-test"])
        let last = result.output.split(separator: "\n").last.map(String.init) ?? ""
        let counts = last.replacingOccurrences(of: "gate self-test: ", with: "").split(separator: "/").map { Int($0) }

        #expect(result.code == 0)
        #expect(!result.output.contains("FAIL"))
        #expect(counts.count == 2)
        #expect(counts.first == counts.last)
        // Sixty-eight checks were there before this row; the rest are the checkout's.
        #expect((counts.first.flatMap { $0 } ?? 0) > 68)
    }
}

/// A git repository in the temporary directory that is a checkout for a copy of `scripts/gate`: `main`, `twin`
/// at the same commit, and `other` one commit on with a file under `Sources/`. `scripts/lint.py` is a stand-in
/// that returns once it gets the lock on `.build/hold-lint`, which this value holds until `release()`.
struct GateRepo {
    let url: URL
    private let hold: Int32

    init(_ name: String, reflog: Bool = true) throws {
        let files = FileManager.default
        url = files.temporaryDirectory
            .appendingPathComponent("hearth-gate-checkout-\(name)-\(ProcessInfo.processInfo.processIdentifier)")
        try? files.removeItem(at: url)
        try files.createDirectory(at: url.appendingPathComponent("scripts"), withIntermediateDirectories: true)
        // The gate runs every command through `proctree.py` beside it (HE-157).
        for script in ["gate", "proctree.py"] {
            try files.copyItem(
                at: Repo.root.appendingPathComponent("scripts/\(script)"), to: url.appendingPathComponent("scripts/\(script)"))
        }
        try files.createDirectory(at: url.appendingPathComponent(".build"), withIntermediateDirectories: true)
        hold = open(url.appendingPathComponent(".build/hold-lint").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        #expect(hold >= 0)
        #expect(flock(hold, LOCK_EX) == 0)
        // The stand-in waits for a lock this process holds: no polling, and a test that died has let go of it.
        let lint = """
            import fcntl, os
            hold = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), ".build", "hold-lint")
            with open(hold) as f:
                fcntl.flock(f, fcntl.LOCK_EX)

            """
        try write(lint, to: "scripts/lint.py")
        try write(".build/\n", to: ".gitignore")
        try write("A checkout for the gate's own tests.\n", to: "README.md")
        try git(["init", "--quiet", "--initial-branch=main"])
        try git(["add", ".gitignore", "README.md", "scripts"])
        try git(["commit", "--quiet", "-m", "base"])
        try git(["branch", "twin"])
        try git(["switch", "--quiet", "-c", "other"])
        try files.createDirectory(at: url.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        try write("let a = 1\n", to: "Sources/A.swift")
        try git(["add", "Sources"])
        try git(["commit", "--quiet", "-m", "code"])
        try git(["switch", "--quiet", "main"])
        if !reflog {
            try git(["config", "core.logAllRefUpdates", "false"])
            try files.removeItem(at: url.appendingPathComponent(".git/logs"))
        }
    }

    /// The first nine characters of the commit `revision` names: what the gate prints of a head.
    func head(_ revision: String) throws -> String {
        String(try fullHead(revision).prefix(9))
    }

    func fullHead(_ revision: String) throws -> String {
        let result = try run(["git", "rev-parse", revision])
        #expect(result.code == 0, "git rev-parse \(revision): \(result.output)")
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Starts `scripts/gate full` of the copy; returns once the run has printed its first line.
    func start() throws -> GateProbe.Spawned {
        let process = try process(["python3", "-I", url.appendingPathComponent("scripts/gate").path, "full"])
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let first = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self)
        return GateProbe.Spawned(process: process, pipe: pipe, firstLine: first)
    }

    /// Lets the stand-in lint step return.
    func release() throws {
        #expect(flock(hold, LOCK_UN) == 0)
    }

    /// The one run of this repository.
    func run() throws -> GateRun {
        let home = url.appendingPathComponent(".build/gate")
        let directories = try FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)
            .filter { $0.hasDirectoryPath }
        #expect(directories.count == 1)
        let directory = try #require(directories.first)
        let text = try String(contentsOf: directory.appendingPathComponent("pid.txt"), encoding: .utf8)
        let pid = try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        return GateRun(directory: directory.resolvingSymlinksInPath(), pid: pid)
    }

    /// A run that was held in its first step while `held` ran, then released and followed to its end.
    func finishedRun(while held: () throws -> Void) throws -> GateRun {
        let starter = try start()
        #expect(starter.firstLine.hasPrefix("gate: full run at .build/gate/"))
        try held()
        try release()
        _ = starter.finish()
        return try run()
    }

    /// Runs the copy of `scripts/gate` with `arguments` in this repository.
    func gate(_ arguments: [String]) throws -> GateProbe.Result {
        let result = try run(["python3", "-I", url.appendingPathComponent("scripts/gate").path] + arguments)
        return GateProbe.Result(code: result.code, output: result.output)
    }

    func git(_ arguments: [String]) throws {
        let identity = ["-c", "user.name=hearth", "-c", "user.email=hearth@example.invalid", "-c", "commit.gpgsign=false"]
        let result = try run(["git"] + identity + arguments)
        #expect(result.code == 0, "git \(arguments.joined(separator: " ")): \(result.output)")
    }

    func write(_ text: String, to path: String) throws {
        try text.write(to: url.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }

    static func summary(of run: GateRun) throws -> [String: Any] {
        let data = try Data(contentsOf: run.directory.appendingPathComponent("summary.json"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func remove() {
        close(hold)
        let home = url.appendingPathComponent(".build/gate")
        for directory in (try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? [] {
            // A run with a result has ended, and its pid may be another process's by now.
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent("exit.txt").path) {
                continue
            }
            let text = (try? String(contentsOf: directory.appendingPathComponent("pid.txt"), encoding: .utf8)) ?? ""
            if let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 {
                kill(-pid, SIGKILL)
            }
        }
        try? FileManager.default.removeItem(at: url)
    }

    private func process(_ command: [String]) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = command
        process.currentDirectoryURL = url
        var environment = ProcessInfo.processInfo.environment
        // The copy's runs and lock are its own repository's; the owner's git configuration has no part in it.
        environment["GATE_HOME"] = nil
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        process.environment = environment
        return process
    }

    private func run(_ command: [String]) throws -> (code: Int32, output: String) {
        let process = try process(command)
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

extension GateRun {
    /// What the run printed, from its `out.txt`.
    func output() throws -> String {
        try String(contentsOf: directory.appendingPathComponent("out.txt"), encoding: .utf8)
    }
}
#endif
