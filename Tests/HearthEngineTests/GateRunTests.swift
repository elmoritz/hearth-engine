#if os(macOS)
import Foundation
import Testing

/// E-GATE-1: what `scripts/gate` says about its own runs. Every test starts runs of the `idle` tier (no steps; a
/// run ends when its `release` file exists) in a gate home of its own, so none meets the lock of the gate run
/// these tests are part of. Nothing here waits on time: a wait is a blocking read of a pipe or a `--wait`.
@Suite struct GateRunTests {
    // MARK: happy

    @Test func `E-GATE-1 a run outlives the stop of its starter and its group and its descendants`() throws {
        let home = try GateHome("outlives")
        defer { home.remove() }
        let starter = try home.start()
        let run = try home.run(of: starter)

        starter.stop()

        #expect(run.isAlive)
        try run.release()
        let waited = try run.wait()
        #expect(waited.code == 0)
        #expect(waited.output.contains("gate: idle run at"))
        #expect(waited.lastLine.hasPrefix("gate: exit 0 tier=idle "))
        #expect(run.exitText == "0\n")
    }

    @Test func `E-GATE-1 a starter left alone returns the run's result and prints its output`() throws {
        let home = try GateHome("alone")
        defer { home.remove() }
        let starter = try home.start()
        let run = try home.run(of: starter)

        try run.release()
        let rest = starter.finish()

        #expect(rest.code == 0)
        #expect(starter.firstLine.hasPrefix("gate: idle run at"))
        #expect(rest.output.contains("idle       ok   released"))
        #expect(rest.lastLine.hasPrefix("gate: exit 0 tier=idle "))
        #expect(run.exitText == "0\n")
    }

    @Test func `E-GATE-1 the run has launchd as parent and leads its own group`() throws {
        let home = try GateHome("parent")
        defer { home.remove() }
        let starter = try home.start()
        let run = try home.run(of: starter)

        let table = try GateProbe.processTable()
        let row = try #require(table.first { $0.pid == run.pid })
        #expect(row.parent == 1)
        #expect(row.group == run.pid)
        #expect(GateProbe.descendants(of: starter.pid, in: table) == [])

        try run.release()
        #expect(starter.finish().code == 0)
    }

    // MARK: unhappy

    @Test func `E-GATE-1 wait answers 3 for a run that was killed itself`() throws {
        let home = try GateHome("killed")
        defer { home.remove() }
        let starter = try home.start()
        let run = try home.run(of: starter)

        kill(run.pid, SIGKILL)
        let rest = starter.finish()
        let waited = try run.wait()

        #expect(rest.code == 3)
        #expect(waited.code == 3)
        #expect(waited.lastLine.contains("ended without a result"))
        #expect(run.exitText == nil)
    }

    @Test func `E-GATE-1 wait answers 3 where there is no run`() throws {
        let home = try GateHome("norun")
        defer { home.remove() }
        let waited = try GateRun(directory: home.url, pid: 0).wait()
        #expect(waited.code == 3)
        #expect(waited.lastLine.hasPrefix("gate: exit 3 no run at"))
    }

    @Test func `E-GATE-1 a second run in one home exits 2 for its starter and for wait`() throws {
        let home = try GateHome("second")
        defer { home.remove() }
        let first = try home.start()
        let firstRun = try home.run(of: first)

        let second = try home.start()
        let refused = second.finish()
        let secondDirectory = try #require(try home.runDirectories().first { $0 != firstRun.directory })
        let secondRun = GateRun(directory: secondDirectory, pid: 0)

        #expect(refused.code == 2)
        #expect(second.firstLine.hasPrefix("gate: exit 2 another gate (pid \(firstRun.pid))"))
        #expect(secondRun.exitText == "2\n")
        #expect(try secondRun.wait().code == 2)

        try firstRun.release()
        #expect(first.finish().code == 0)
        #expect(firstRun.exitText == "0\n")
    }

    @Test func `E-GATE-1 the idle tier is refused without a test home`() throws {
        let starter = try GateProbe.start(home: nil)
        let refused = starter.finish()
        #expect(refused.code == 64)
        // The refusal is all it prints: no run's first line, so none was started in the checkout's own home.
        #expect(
            starter.firstLine + refused.output
                == "gate: the idle tier is the gate's own test (E-GATE-1) and runs only under GATE_HOME\n")
    }

    @Test func `E-GATE-1 a starter that cannot open its pipe exits 3 and says why`() throws {
        let home = try GateHome("pipeless")
        defer { home.remove() }
        // Four descriptors: one is free beside the standard streams, and the starter's pipe needs two.
        let starter = try GateProbe.spawn(["idle"], home: home.url, ownGroup: true, descriptors: 4)
        let rest = starter.finish()
        let output = starter.firstLine + rest.output

        #expect(rest.code == 3)
        #expect(output.hasPrefix("gate: exit 3 the run at "))
        #expect(output.contains("could not be started: pipe failed: [Errno 24]"))
        #expect(!output.contains("Traceback"))
        let directory = try #require(try home.runDirectories().first)
        #expect(GateRun(directory: directory, pid: 0).exitText == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("pid.txt").path))
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("out.txt").path))
    }

    @Test func `E-GATE-1 a starter whose child cannot record the run exits 3 and leaves no run`() throws {
        let home = try GateHome("recordless")
        defer { home.remove() }
        // No file may grow: the run starts (out.txt is opened, not written) and its pid cannot be written.
        let starter = try GateProbe.spawn(["idle"], home: home.url, ownGroup: true, growless: true)
        let rest = starter.finish()
        let output = starter.firstLine + rest.output

        #expect(rest.code == 3)
        #expect(output.hasPrefix("gate: exit 3 the run at "))
        #expect(output.contains("could not be started: OSError: [Errno 27]"))
        #expect(!output.contains("Traceback"))
        let directory = try #require(try home.runDirectories().first)
        #expect(GateRun(directory: directory, pid: 0).exitText == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("pid.txt").path))
        // out.txt exists, so the run was started; no process is left that names this home.
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("out.txt").path))
        #expect(try GateProbe.commands(naming: home.url.lastPathComponent) == [])
    }

    @Test func `E-GATE-1 a starter that cannot fork exits 3 and says why`() throws {
        let home = try GateHome("forkless")
        defer { home.remove() }
        let starter = try GateProbe.spawn(["idle"], home: home.url, ownGroup: true, forkless: true)
        let rest = starter.finish()
        let output = starter.firstLine + rest.output

        #expect(rest.code == 3)
        #expect(output.hasPrefix("gate: exit 3 the run at "))
        #expect(output.contains("could not be started: fork failed: "))
        #expect(!output.contains("Traceback"))
        let directory = try #require(try home.runDirectories().first)
        #expect(GateRun(directory: directory, pid: 0).exitText == nil)
    }

    @Test func `E-GATE-1 a starter whose child cannot start the run exits 3 and says why`() throws {
        let home = try GateHome("startless")
        defer { home.remove() }
        // Five descriptors: the starter's pipe fits beside the standard streams, the child's /dev/null does not.
        let starter = try GateProbe.spawn(["idle"], home: home.url, ownGroup: true, descriptors: 5)
        let rest = starter.finish()
        let output = starter.firstLine + rest.output

        #expect(rest.code == 3)
        #expect(output.hasPrefix("gate: exit 3 the run at "))
        #expect(output.contains("could not be started: OSError: [Errno 24]"))
        #expect(!output.contains("fork failed"))
        #expect(!output.contains("Traceback"))
        let directory = try #require(try home.runDirectories().first)
        #expect(GateRun(directory: directory, pid: 0).exitText == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("pid.txt").path))
    }

    @Test func `E-GATE-1 a run that cannot write its result has printed its last line and wait answers 3`() throws {
        let home = try GateHome("unwritable")
        defer { home.remove() }
        let starter = try home.start()
        let run = try home.run(of: starter)
        // A directory where exit.txt belongs: the result cannot be written, so what is there was done before it.
        let blocked = run.directory.appendingPathComponent("exit.txt")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)

        try run.release()
        let rest = starter.finish()
        let waited = try run.wait()

        #expect(rest.code == 3)
        #expect(waited.code == 3)
        #expect(waited.output.contains("\ngate: exit 0 tier=idle "))
        #expect(waited.lastLine.contains("ended without a result"))
        #expect(run.exitText == nil)
    }

    @Test func `E-GATE-1 fast and full are refused under a test home`() throws {
        let home = try GateHome("realtier")
        defer { home.remove() }
        for tier in ["fast", "full"] {
            let starter = try GateProbe.spawn([tier], home: home.url, ownGroup: false)
            let refused = starter.finish()
            #expect(refused.code == 64)
            #expect(starter.firstLine.contains("GATE_HOME is for the idle tier only; a \(tier) run"))
        }
        #expect(try home.runDirectories() == [])
        #expect(!FileManager.default.fileExists(atPath: home.url.appendingPathComponent("lock").path))
    }

    @Test func `E-GATE-1 an idle run never covers a head`() throws {
        let home = try GateHome("covers")
        defer { home.remove() }
        let starter = try home.start()
        let run = try home.run(of: starter)
        try run.release()
        #expect(starter.finish().code == 0)

        let covers = try Repo.script("gate", ["--covers", run.directory.path])
        #expect(covers.code == 1)
        #expect(covers.output.contains("that run was tier=idle"))
    }

    // MARK: edge

    @Test func `E-GATE-1 a hangup does not end the run`() throws {
        let home = try GateHome("hangup")
        defer { home.remove() }
        let starter = try home.start()
        let run = try home.run(of: starter)

        starter.stop()
        kill(run.pid, SIGHUP)
        try run.release()
        let waited = try run.wait()

        #expect(waited.code == 0)
        #expect(run.exitText == "0\n")
    }

    @Test func `E-GATE-1 wait returns a red result as it is`() throws {
        let home = try GateHome("red")
        defer { home.remove() }
        let starter = try home.start()
        let run = try home.run(of: starter)

        starter.stop()
        try run.release(red: true)
        let waited = try run.wait()

        #expect(waited.code == 1)
        #expect(waited.lastLine.hasPrefix("gate: exit 1 tier=idle "))
        #expect(run.exitText == "1\n")
    }

    @Test func `E-GATE-1 a wait started while the run goes on returns when it ends`() throws {
        let home = try GateHome("waiting")
        defer { home.remove() }
        let starter = try home.start()
        let run = try home.run(of: starter)
        starter.stop()

        // The waiter has printed the run's first line, so it is following a run that has not ended.
        let waiter = try GateProbe.spawn(["--wait", run.directory.path], home: nil, ownGroup: false)
        #expect(waiter.firstLine.hasPrefix("gate: idle run at"))
        #expect(run.exitText == nil)
        try run.release()
        let rest = waiter.finish()

        #expect(rest.code == 0)
        #expect(rest.lastLine.hasPrefix("gate: exit 0 tier=idle "))
    }

    @Test func `E-GATE-1 an idle run nobody releases ends with exit 3`() throws {
        let home = try GateHome("unreleased")
        defer { home.remove() }
        let starter = try home.start(environment: ["GATE_IDLE_SECONDS": "0"])
        let rest = starter.finish()
        let directory = try #require(try home.runDirectories().first)

        #expect(rest.code == 3)
        #expect((starter.firstLine + rest.output).contains("nobody released the run"))
        #expect(GateRun(directory: directory, pid: 0).exitText == "3\n")
    }
}

/// A gate home in the temporary directory, removed with whatever still runs in it.
struct GateHome {
    let url: URL

    init(_ name: String) throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("hearth-gate-\(name)-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func start(environment: [String: String] = [:]) throws -> GateProbe.Spawned {
        try GateProbe.start(home: url, environment: environment)
    }

    /// The run directories in this home, oldest first.
    func runDirectories() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            .filter { $0.hasDirectoryPath }
            .map { $0.resolvingSymlinksInPath() }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// The run a starter that has printed its first line is following: the newest in this home.
    func run(of starter: GateProbe.Spawned) throws -> GateRun {
        #expect(starter.firstLine.hasPrefix("gate: idle run at"))
        let directory = try #require(try runDirectories().last)
        let text = try String(contentsOf: directory.appendingPathComponent("pid.txt"), encoding: .utf8)
        let pid = try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        return GateRun(directory: directory, pid: pid)
    }

    func remove() {
        for directory in (try? runDirectories()) ?? [] {
            // A run with a result has ended, and its pid may be another process's by now.
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent("exit.txt").path) {
                continue
            }
            let text = (try? String(contentsOf: directory.appendingPathComponent("pid.txt"), encoding: .utf8)) ?? ""
            if let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 {
                kill(pid, SIGKILL)
            }
        }
        try? FileManager.default.removeItem(at: url)
    }
}

/// One run: its directory and the pid in its `pid.txt`.
struct GateRun {
    let directory: URL
    let pid: Int32

    var isAlive: Bool { kill(pid, 0) == 0 }

    var exitText: String? {
        try? String(contentsOf: directory.appendingPathComponent("exit.txt"), encoding: .utf8)
    }

    func release(red: Bool = false) throws {
        try (red ? "1\n" : "").write(to: directory.appendingPathComponent("release"), atomically: true, encoding: .utf8)
    }

    func wait() throws -> GateProbe.Result {
        let result = try Repo.script("gate", ["--wait", directory.path])
        return GateProbe.Result(code: result.code, output: result.output)
    }
}

enum GateProbe {
    struct Result {
        let code: Int32
        let output: String

        var lastLine: String { output.split(separator: "\n").last.map(String.init) ?? "" }
    }

    /// A started `scripts/gate` whose first chunk of output has been read.
    struct Spawned {
        let process: Process
        let pipe: Pipe
        let firstLine: String

        var pid: Int32 { process.processIdentifier }

        /// What a stopped tool call does to the call's processes: the group and everything that descends from it.
        func stop() {
            let victims = (try? GateProbe.descendants(of: pid, in: GateProbe.processTable())) ?? []
            kill(-pid, SIGKILL)
            for victim in victims {
                kill(victim, SIGKILL)
            }
            process.waitUntilExit()
        }

        /// Reads the rest of the output and the exit code.
        func finish() -> Result {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return Result(code: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
        }
    }

    /// Starts `scripts/gate idle` as a tool call would: a process that leads a group of its own.
    static func start(home: URL?, environment: [String: String] = [:]) throws -> Spawned {
        try spawn(["idle"], home: home, environment: environment, ownGroup: true)
    }

    /// `forkless` starts the gate under a process limit of one, so its own fork fails (EAGAIN). `descriptors`
    /// starts it with only its standard streams open and that limit on open files (EMFILE beyond it). `growless`
    /// starts it under a file size limit of zero, so a file can be created and not written (EFBIG).
    static func spawn(
        _ arguments: [String], home: URL?, environment: [String: String] = [:], ownGroup: Bool, forkless: Bool = false,
        descriptors: Int? = nil, growless: Bool = false
    ) throws -> Spawned {
        let gate = Repo.root.appendingPathComponent("scripts/gate").path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        // The process leads a group and then becomes the gate itself, so its pid is also its group.
        let limit = "import resource as r; r.setrlimit(r.RLIMIT_NPROC, (1, r.getrlimit(r.RLIMIT_NPROC)[1])); "
        let files = descriptors.map {
            "import os, resource as r; os.closerange(3, 256); "
                + "r.setrlimit(r.RLIMIT_NOFILE, (\($0), r.getrlimit(r.RLIMIT_NOFILE)[1])); "
        }
        let size = "import resource as r; r.setrlimit(r.RLIMIT_FSIZE, (0, r.getrlimit(r.RLIMIT_FSIZE)[1])); "
        let lead = (forkless ? limit : "") + (files ?? "") + (growless ? size : "")
            + "import os, sys; os.setpgid(0, 0); os.execv(sys.executable, [sys.executable, '-I'] + sys.argv[1:])"
        process.arguments = ["python3", "-I"] + (ownGroup ? ["-c", lead] : []) + [gate] + arguments
        process.currentDirectoryURL = Repo.root
        var all = ProcessInfo.processInfo.environment
        all["GATE_HOME"] = home?.path
        all.merge(environment) { _, new in new }
        process.environment = all
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let first = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self)
        return Spawned(process: process, pipe: pipe, firstLine: first)
    }

    struct Row: Equatable {
        let pid: Int32
        let parent: Int32
        let group: Int32
    }

    static func processTable() throws -> [Row] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axo", "pid=,ppid=,pgid="]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ").compactMap { Int32($0) }
            return fields.count == 3 ? Row(pid: fields[0], parent: fields[1], group: fields[2]) : nil
        }
    }

    /// The command lines of the running processes that hold `text`.
    static func commands(naming text: String) throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axww", "-o", "command="]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
            .filter { $0.contains(text) }
    }

    /// Every process below `root` in the parent chain, by pid.
    static func descendants(of root: Int32, in table: [Row]) -> [Int32] {
        var found = [Int32]()
        var frontier = [root]
        while let parent = frontier.popLast() {
            let children = table.filter { $0.parent == parent && $0.pid != parent }.map(\.pid)
            found += children
            frontier += children
        }
        return found.sorted()
    }
}
#endif
