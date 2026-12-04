#if os(macOS)
import Foundation
import Testing

/// E-GATE-5: `python3 -I scripts/harness.py` runs the `hearth-harness` the gate's build step left, and only while
/// it is the build of the checkout's sources. Every test runs a copy of the script in a git repository of its
/// own. `swift` there is a stand-in that answers the build-path query, and the binary is a stand-in that records
/// its arguments, its folder and its environment and exits as told, so no test builds or runs the real tool.
@Suite struct HarnessWrapperTests {
    static let tail = "; run scripts/gate fast: its build step builds hearth-harness and records the build. Nothing was run.\n"
    static let binary = ".build/out/Products/Debug/hearth-harness"
    static let older = "harness: \(binary) is older than the checkout: Sources/, Package.swift or Package.resolved "
        + "changed since the gate's build step built it" + tail
    static let unrecorded = "harness: \(binary) has no build record of the gate's" + tail
    static let rebundled = "harness: a resource bundle beside \(binary) (its shaders, its schemas) is not the one the "
        + "gate's build step recorded: something built it again" + tail

    // MARK: happy

    @Test func `E-GATE-5 the wrapper runs the recorded build and hands vendor's arguments through unchanged`() throws {
        let repo = try WrapperRepo("vendor")
        defer { repo.remove() }
        try repo.record()
        // HE-113's call: the export is a sibling checkout, the tier and the views are scratch folders here.
        let arguments = [
            "vendor", "--export", repo.outside.appendingPathComponent("corpus/1.9.1").path,
            "--tier", ".build/tickets/HE-113-vendor/tier", "--views", ".build/tickets/HE-113-vendor/views",
        ]

        let ran = try repo.wrapper(arguments)

        #expect(ran.code == 0)
        #expect(repo.called == arguments)
        #expect(ran.output == "{\"result\": \"stand-in\"}\n")
        #expect(ran.error == "stand-in stderr\n")
    }

    @Test func `E-GATE-5 the exit code of the harness is the wrapper's`() throws {
        let repo = try WrapperRepo("codes")
        defer { repo.remove() }
        try repo.record()

        for code in [0, 1, 2, 3, 255] as [Int32] {
            try repo.write("\(code)\n", to: "\(WrapperRepo.products)/exit.code")
            #expect(try repo.wrapper(["verify"]).code == code)
        }
    }

    @Test func `E-GATE-5 a commit that touches no source leaves the build current`() throws {
        let repo = try WrapperRepo("docs")
        defer { repo.remove() }
        // The sources that are built are not committed yet: the order of work is edit then gate then commit.
        try repo.write("let a = 2\n", to: "Sources/E/A.swift")
        try repo.record()

        try repo.git(["commit", "--quiet", "-m", "what was built", "Sources/E/A.swift"])
        #expect(try repo.wrapper(["render"]).code == 0)
        try repo.write("Words.\n", to: "docs/a.md")
        try repo.write("// a test\n", to: "Tests/T/T.swift")
        try repo.git(["commit", "--quiet", "-m", "docs and tests", "docs/a.md", "Tests/T/T.swift"])
        let ran = try repo.wrapper(["render"])

        #expect(ran.code == 0)
        #expect(ran.error == "stand-in stderr\n")
        #expect(repo.called == ["render"])
    }

    @Test func `E-GATE-5 the script's self-test passes`() throws {
        let result = try Repo.script("harness.py", ["--self-test"])
        let last = result.output.split(separator: "\n").last.map(String.init) ?? ""
        let counts = last.replacingOccurrences(of: "harness self-test: ", with: "").split(separator: "/").map { Int($0) }

        #expect(result.code == 0)
        #expect(!result.output.contains("FAIL"))
        #expect(counts.count == 2)
        #expect(counts.first == counts.last)
        #expect((counts.first.flatMap { $0 } ?? 0) > 0)
    }

    @Test func `E-GATE-5 the gate's build step records the build and its receipt step uses the same lookup`() throws {
        // The gate's self-test runs the build step with its build and scripts/harness.py swapped for stand-ins:
        // these rows execute the wiring, and this test holds that they are there and pass.
        let gate = try Repo.read("scripts/gate")
        for row in [
            "the build step runs its one build inside the record of scripts/harness.py, after the toolchain check",
            "a red build is handed back through the record as it is and fails the step",
            "a build without a toolchain is infrastructure, and a missing Metal Toolchain builds and records nothing",
            "the binary of the receipt step is the one scripts/harness.py finds in this checkout",
        ] {
            #expect(gate.contains("(\"\(row)\""), "\(row)")
        }
        let tested = try Repo.script("gate", ["--self-test"])
        #expect(tested.code == 0 && !tested.output.contains("FAIL"), "\(tested.output)")
        // One lookup of the binary, the wrapper's: the gate asks no build path of its own.
        #expect(!gate.contains("--show-bin-path"))
    }

    // MARK: unhappy

    @Test func `E-GATE-5 no binary is refused naming the gate step and nothing runs`() throws {
        let repo = try WrapperRepo("absent")
        defer { repo.remove() }
        try repo.record()
        let other = repo.url.appendingPathComponent(".build/elsewhere").path
        try repo.write(other + "\n", to: "\(WrapperRepo.standIn)/bin.txt")

        let ran = try repo.wrapper(["vendor"])

        #expect(ran.code == 69)
        #expect(ran.error == "harness: there is no .build/elsewhere/hearth-harness" + Self.tail)
        #expect(ran.error.contains("scripts/gate fast") && ran.error.contains("build step"))
        #expect(ran.output.isEmpty)
        #expect(repo.called == nil)
    }

    @Test func `E-GATE-5 a binary without a build record is refused`() throws {
        let repo = try WrapperRepo("unrecorded")
        defer { repo.remove() }

        let ran = try repo.wrapper(["vendor"])

        #expect(ran.code == 69)
        #expect(ran.error == Self.unrecorded)
        #expect(ran.output.isEmpty)
        #expect(repo.called == nil)
        // The control: the same binary runs once the gate's build step has recorded it.
        try repo.record()
        #expect(try repo.wrapper(["vendor"]).code == 0)
    }

    @Test func `E-GATE-5 a commit that changes a source makes the build older than the checkout`() throws {
        let repo = try WrapperRepo("commit")
        defer { repo.remove() }
        try repo.record()
        try repo.write("let a = 2\n", to: "Sources/E/A.swift")
        try repo.git(["commit", "--quiet", "-m", "code", "Sources/E/A.swift"])

        let ran = try repo.wrapper(["vendor"])

        #expect(ran.code == 69)
        #expect(ran.error == Self.older)
        #expect(ran.output.isEmpty)
        #expect(repo.called == nil)
    }

    @Test func `E-GATE-5 an uncommitted edit and a new source and a deleted source and a changed manifest each refuse`() throws {
        let changes: [(String, (WrapperRepo) throws -> Void)] = [
            ("edit", { try $0.write("let a = 1 \n", to: "Sources/E/A.swift") }),
            ("new", { try $0.write("let b = 1\n", to: "Sources/E/B.swift") }),
            ("deleted", { try FileManager.default.removeItem(at: $0.url.appendingPathComponent("Sources/E/A.swift")) }),
            ("renamed", {
                try FileManager.default.moveItem(
                    at: $0.url.appendingPathComponent("Sources/E/A.swift"), to: $0.url.appendingPathComponent("Sources/E/C.swift"))
            }),
            ("manifest", { try $0.write("// swift-tools-version: 6.1\n", to: "Package.swift") }),
            ("resolved", { try $0.write("{}\n", to: "Package.resolved") }),
        ]
        for (name, change) in changes {
            let repo = try WrapperRepo("dirty-\(name)")
            defer { repo.remove() }
            try repo.record()
            #expect(try repo.wrapper(["render"]).code == 0, "\(name)")
            try repo.forget()
            try change(repo)

            let ran = try repo.wrapper(["render"])

            #expect(ran.code == 69, "\(name)")
            #expect(ran.error == Self.older, "\(name)")
            #expect(repo.called == nil, "\(name)")
        }
    }

    @Test func `E-GATE-5 a binary built again since the record is refused`() throws {
        let repo = try WrapperRepo("rebuilt")
        defer { repo.remove() }
        try repo.record()
        // What a mutant's build or a build by hand leaves: other bytes under the same name.
        try repo.installBinary(extra: "# built again\n")

        let ran = try repo.wrapper(["vendor"])

        #expect(ran.code == 69)
        #expect(ran.error == "harness: \(Self.binary) was built again since the gate's build step recorded it" + Self.tail)
        #expect(ran.output.isEmpty)
        #expect(repo.called == nil)
    }

    @Test func `E-GATE-5 a resource bundle changed since the record is refused and nothing runs`() throws {
        // What the binary loads at run time lies in the bundles beside it, and a build can change one and leave
        // the binary as it was: a shader mutant whose sources were put back, a build by hand of an edit that was
        // then taken back. The binary's hash and the sources' digest both still match the record.
        let files = FileManager.default
        let changes: [(String, (URL) throws -> Void)] = [
            ("shader library", { try "a mutant's shaders\n".write(to: $0.appendingPathComponent(WrapperRepo.library), atomically: true, encoding: .utf8) }),
            ("new resource", { try "{}\n".write(to: $0.appendingPathComponent(WrapperRepo.resources + "/more.json"), atomically: true, encoding: .utf8) }),
            ("deleted resource", { try files.removeItem(at: $0.appendingPathComponent(WrapperRepo.library)) }),
            ("new bundle", {
                let bundle = $0.appendingPathComponent(WrapperRepo.products + "/HearthEngine_HearthHarness.bundle/Contents/Resources")
                try files.createDirectory(at: bundle, withIntermediateDirectories: true)
                try "{}\n".write(to: bundle.appendingPathComponent("frame-report-1.schema.json"), atomically: true, encoding: .utf8)
            }),
        ]
        for (name, change) in changes {
            let repo = try WrapperRepo("bundle-\(name.replacingOccurrences(of: " ", with: "-"))")
            defer { repo.remove() }
            try repo.record()
            #expect(try repo.wrapper(["render"]).code == 0, "\(name)")
            try repo.forget()
            let binary = try Data(contentsOf: repo.url.appendingPathComponent(Self.binary))
            try change(repo.url)

            let ran = try repo.wrapper(["render"])

            #expect(ran.code == 69, "\(name)")
            #expect(ran.error == Self.rebundled, "\(name)")
            #expect(ran.output.isEmpty, "\(name)")
            #expect(repo.called == nil, "\(name)")
            // The control: the binary is the recorded file still, so only the bundle refused it.
            #expect(try Data(contentsOf: repo.url.appendingPathComponent(Self.binary)) == binary, "\(name)")
        }
    }

    @Test func `E-GATE-5 a build record that cannot be read is refused`() throws {
        let repo = try WrapperRepo("record")
        defer { repo.remove() }
        try repo.record()
        let record = "\(Self.binary).gate-build.json"
        let good = try String(contentsOf: repo.url.appendingPathComponent(record), encoding: .utf8)
        #expect(good.contains("\"schema\": \"hearth.gate-build/1\""))
        let fields = try JSONSerialization.jsonObject(with: Data(good.utf8)) as? [String: String]
        #expect(fields.map { Set($0.keys) } == ["schema", "binary", "bundles", "sources"])
        #expect(fields?.filter { $0.key != "schema" }.values.allSatisfy { $0.count == 64 } == true)
        #expect(!FileManager.default.fileExists(atPath: repo.url.appendingPathComponent(record + ".writing").path))
        let digest = String(repeating: "0", count: 64)
        let bad = [
            "not json", "[1, 2]", "", good.replacingOccurrences(of: "hearth.gate-build/1", with: "hearth.gate-build/2"),
            "{\"schema\": \"hearth.gate-build/1\", \"binary\": 7, \"sources\": \"\(digest)\"}",
            "{\"schema\": \"hearth.gate-build/1\", \"binary\": \"\(digest)\"}",
            // A record of the binary and the sources alone says nothing of the bundles: it is none.
            "{\"schema\": \"hearth.gate-build/1\", \"binary\": \"\(digest)\", \"sources\": \"\(digest)\"}",
        ]

        for text in bad {
            try repo.write(text, to: record)
            let ran = try repo.wrapper(["vendor"])
            #expect(ran.code == 69, "\(text)")
            #expect(ran.error == Self.unrecorded, "\(text)")
            #expect(repo.called == nil, "\(text)")
        }
        // The control: the record as it was written reads.
        try repo.write(good, to: record)
        #expect(try repo.wrapper(["vendor"]).code == 0)
    }

    @Test func `E-GATE-5 a build path that cannot be asked is refused`() throws {
        let repo = try WrapperRepo("path")
        defer { repo.remove() }
        try repo.record()

        try repo.write("1\n", to: "\(WrapperRepo.standIn)/bin.code")
        let failed = try repo.wrapper(["vendor"])
        try repo.write("0\n", to: "\(WrapperRepo.standIn)/bin.code")
        try repo.write("\n", to: "\(WrapperRepo.standIn)/bin.txt")
        let silent = try repo.wrapper(["vendor"])

        #expect(failed.code == 69)
        #expect(failed.error == "harness: swift build --show-bin-path gave no build path (exit 1)" + Self.tail)
        #expect(silent.code == 69)
        #expect(silent.error == "harness: swift build --show-bin-path gave no build path (exit 0)" + Self.tail)
        #expect(failed.output.isEmpty && silent.output.isEmpty)
        #expect(repo.called == nil)
    }

    @Test func `E-GATE-5 a binary that cannot be started is refused and says so`() throws {
        let repo = try WrapperRepo("mode")
        defer { repo.remove() }
        try repo.record()
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644], ofItemAtPath: repo.url.appendingPathComponent(Self.binary).path)

        let ran = try repo.wrapper(["vendor"])

        #expect(ran.code == 69)
        #expect(ran.error == "harness: \(Self.binary) could not be started (PermissionError)" + Self.tail)
        #expect(ran.output.isEmpty)
        #expect(repo.called == nil)
    }

    // MARK: edge

    @Test func `E-GATE-5 arguments that are no subcommand are passed through and not interpreted`() throws {
        let repo = try WrapperRepo("arguments")
        defer { repo.remove() }
        try repo.record()
        let lists: [[String]] = [
            [], ["-h"], ["--help"], ["--self-test", "render"], ["render", "--self-test"], [""], ["--self-test", ""],
            ["a b", "it's", "\"q\"", "*", "line\nbreak", "--", "$HOME", "ü"],
        ]

        for arguments in lists {
            try repo.forget()
            let ran = try repo.wrapper(arguments)
            #expect(ran.code == 0, "\(arguments)")
            #expect(repo.called == arguments, "\(arguments)")
        }
    }

    @Test func `E-GATE-5 the self-test form runs the self-test and never the binary`() throws {
        let repo = try WrapperRepo("selftest")
        defer { repo.remove() }
        try repo.record()

        let ran = try repo.wrapper(["--self-test"])

        #expect(ran.code == 0)
        #expect(ran.output.split(separator: "\n").last?.hasPrefix("harness self-test: ") == true)
        #expect(repo.called == nil)
    }

    @Test func `E-GATE-5 a switch to other sources refuses and the switch back runs again`() throws {
        let repo = try WrapperRepo("switch")
        defer { repo.remove() }
        try repo.git(["switch", "--quiet", "-c", "other"])
        try repo.write("let a = 2\n", to: "Sources/E/A.swift")
        try repo.git(["commit", "--quiet", "-m", "code", "Sources/E/A.swift"])
        try repo.git(["switch", "--quiet", "main"])
        try repo.record()

        try repo.git(["switch", "--quiet", "other"])
        let away = try repo.wrapper(["render"])
        #expect(away.code == 69)
        #expect(away.error == Self.older)
        #expect(repo.called == nil)

        // The record is of content, not of time: the binary is the build of these sources again.
        try repo.git(["switch", "--quiet", "main"])
        let back = try repo.wrapper(["render"])
        #expect(back.code == 0)
        #expect(repo.called == ["render"])
    }

    @Test func `E-GATE-5 the binary runs in the caller's folder and its coverage counters go under the build folder`() throws {
        let repo = try WrapperRepo("folder")
        defer { repo.remove() }
        try repo.record()
        let products = repo.url.appendingPathComponent(WrapperRepo.products)
        let read: (String) throws -> String = { try String(contentsOf: products.appendingPathComponent($0), encoding: .utf8) }

        #expect(try repo.wrapper(["render"], in: repo.outside).code == 0)
        let folder = URL(fileURLWithPath: try read("cwd.txt").trimmingCharacters(in: .newlines))
        #expect(folder.resolvingSymlinksInPath().path == repo.outside.resolvingSymlinksInPath().path)
        #expect(try read("profile.txt") == repo.url.appendingPathComponent(".build/harness.profraw").path)
        // No counters file was left where the caller stood.
        #expect(try FileManager.default.contentsOfDirectory(atPath: repo.outside.path).isEmpty)

        #expect(try repo.wrapper(["render"], environment: ["LLVM_PROFILE_FILE": "/tmp/the-caller's.profraw"]).code == 0)
        #expect(try read("profile.txt") == "/tmp/the-caller's.profraw")
    }

    @Test func `E-GATE-5 a bundle put back as it was recorded runs again and what else lies beside the binary is not asked`() throws {
        let repo = try WrapperRepo("beside")
        defer { repo.remove() }
        try repo.record()

        // The record is of content: the recorded shader library written again is the recorded one.
        try repo.write("a mutant's shaders\n", to: WrapperRepo.library)
        #expect(try repo.wrapper(["render"]).code == 69)
        #expect(repo.called == nil)
        try repo.write("shaders\n", to: WrapperRepo.library)
        #expect(try repo.wrapper(["render"]).code == 0)
        #expect(repo.called == ["render"])

        // What the binary does not load: the objects and the coverage data of the build, and a dotfile in a bundle.
        try repo.forget()
        try repo.write("object\n", to: "\(WrapperRepo.products)/HearthEngine.o")
        try FileManager.default.createDirectory(
            at: repo.url.appendingPathComponent("\(WrapperRepo.products)/codecov"), withIntermediateDirectories: true)
        try repo.write("counters\n", to: "\(WrapperRepo.products)/codecov/default.profdata")
        try repo.write("finder\n", to: "\(WrapperRepo.resources)/.DS_Store")
        let ran = try repo.wrapper(["render"])

        #expect(ran.code == 0)
        #expect(repo.called == ["render"])
    }

    @Test func `E-GATE-5 a dotfile under Sources leaves the build current`() throws {
        let repo = try WrapperRepo("dotfile")
        defer { repo.remove() }
        try repo.record()
        try repo.write("finder\n", to: "Sources/E/.DS_Store")
        try FileManager.default.createDirectory(
            at: repo.url.appendingPathComponent("Sources/.cache"), withIntermediateDirectories: true)
        try repo.write("let hidden = 1\n", to: "Sources/.cache/H.swift")

        #expect(try repo.wrapper(["render"]).code == 0)
        #expect(repo.called == ["render"])
    }
}

/// A git repository in the temporary directory that is a checkout for a copy of `scripts/harness.py`: one source,
/// a manifest, a document and a test file, committed on `main`. Under `.build/` (ignored) are a stand-in `swift`
/// and, where it says the products are, a stand-in `hearth-harness`. `outside` is an empty folder beside it.
struct WrapperRepo {
    static let standIn = ".build/stand-in"
    static let products = ".build/out/Products/Debug"
    /// The engine's resource bundle beside the binary, as the build lays it out, and the shader library in it.
    static let resources = products + "/HearthEngine_HearthEngine.bundle/Contents/Resources"
    static let library = resources + "/default.metallib"

    let url: URL
    let outside: URL

    init(_ name: String) throws {
        let files = FileManager.default
        let base = "hearth-wrapper-\(name)-\(ProcessInfo.processInfo.processIdentifier)"
        url = files.temporaryDirectory.appendingPathComponent(base)
        outside = files.temporaryDirectory.appendingPathComponent(base + "-outside")
        remove()
        for folder in ["scripts", "Sources/E", "Tests/T", "docs", Self.standIn, Self.resources] {
            try files.createDirectory(at: url.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try files.createDirectory(at: outside, withIntermediateDirectories: true)
        try files.copyItem(
            at: Repo.root.appendingPathComponent("scripts/harness.py"), to: url.appendingPathComponent("scripts/harness.py"))
        try write("// swift-tools-version: 6.0\n", to: "Package.swift")
        try write("let a = 1\n", to: "Sources/E/A.swift")
        try write("// no test\n", to: "Tests/T/T.swift")
        try write("A checkout for the wrapper's own tests.\n", to: "docs/a.md")
        try write(".build/\n", to: ".gitignore")
        try git(["init", "--quiet", "--initial-branch=main"])
        try git(["add", ".gitignore", "Package.swift", "Sources", "Tests", "docs", "scripts"])
        try git(["commit", "--quiet", "-m", "base"])

        // The stand-in answers the build-path query from `bin.txt` and `bin.code`, and nothing else.
        let swift = """
            #!/bin/sh
            here="$(dirname "$0")"
            if [ "$1 $2" = "build --show-bin-path" ]; then
                cat "$here/bin.txt"
                exit "$(cat "$here/bin.code")"
            fi
            exit 64

            """
        try write(swift, to: "\(Self.standIn)/swift")
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.appendingPathComponent("\(Self.standIn)/swift").path)
        try write(url.appendingPathComponent(Self.products).path + "\n", to: "\(Self.standIn)/bin.txt")
        try write("0\n", to: "\(Self.standIn)/bin.code")
        try installBinary()
        try write("0\n", to: "\(Self.products)/exit.code")
        try write("shaders\n", to: Self.library)
    }

    /// Writes the stand-in `hearth-harness`: it records its arguments (each ended by a NUL), its folder and where
    /// its coverage counters would go, prints a line on each stream and exits with the code in `exit.code`.
    func installBinary(extra: String = "") throws {
        let script = """
            #!/bin/sh
            here="$(dirname "$0")"
            : > "$here/called.txt"
            for a in "$@"; do printf '%s\\0' "$a" >> "$here/called.txt"; done
            pwd > "$here/cwd.txt"
            printf '%s' "$LLVM_PROFILE_FILE" > "$here/profile.txt"
            echo '{"result": "stand-in"}'
            echo "stand-in stderr" >&2
            exit "$(cat "$here/exit.code")"

            """
        let path = "\(Self.products)/hearth-harness"
        try write(script + extra, to: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.appendingPathComponent(path).path)
    }

    /// Records the binary as the gate's build step does: through `recorded_build` of the copy, around a build
    /// that is green. Nothing on the script's command line writes a record.
    func record() throws {
        let code = """
            import sys
            sys.dont_write_bytecode = True
            sys.path.insert(0, "scripts")
            import harness
            sys.exit(harness.recorded_build(lambda: (0, ""), ".")[0])
            """
        let result = try run(["python3", "-I", "-c", code])
        #expect(result.code == 0, "recorded_build: \(result.output)\(result.error)")
    }

    /// Runs the copy of the script as an agent does, from the repository's root unless `folder` says otherwise.
    func wrapper(
        _ arguments: [String], in folder: URL? = nil, environment: [String: String] = [:]
    ) throws -> (code: Int32, output: String, error: String) {
        try run(["python3", "-I", url.appendingPathComponent("scripts/harness.py").path] + arguments, in: folder, environment: environment)
    }

    /// The arguments the stand-in binary was last called with, or `nil` when it has not been called since
    /// `forget()` or at all.
    var called: [String]? {
        guard let data = try? Data(contentsOf: url.appendingPathComponent("\(Self.products)/called.txt")) else { return nil }
        return data.split(separator: 0, omittingEmptySubsequences: false).dropLast().map { String(decoding: $0, as: UTF8.self) }
    }

    /// Forgets the last call of the stand-in binary.
    func forget() throws {
        let record = url.appendingPathComponent("\(Self.products)/called.txt")
        if FileManager.default.fileExists(atPath: record.path) {
            try FileManager.default.removeItem(at: record)
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: outside)
    }

    func write(_ text: String, to path: String) throws {
        try text.write(to: url.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }

    func git(_ arguments: [String]) throws {
        let identity = ["-c", "user.name=hearth", "-c", "user.email=hearth@example.invalid", "-c", "commit.gpgsign=false"]
        let result = try run(["git"] + identity + arguments)
        #expect(result.code == 0, "git \(arguments.joined(separator: " ")): \(result.output)\(result.error)")
    }

    private func run(
        _ command: [String], in folder: URL? = nil, environment extra: [String: String] = [:]
    ) throws -> (code: Int32, output: String, error: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = command
        process.currentDirectoryURL = folder ?? url
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = url.appendingPathComponent(Self.standIn).path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        // The owner's git configuration (hooks, signing, templates) has no part in a test's repository, and the
        // test process's own counters file is not the wrapper's caller's.
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["LLVM_PROFILE_FILE"] = nil
        environment.merge(extra) { _, new in new }
        process.environment = environment
        let output = Pipe()
        let error = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = error
        try process.run()
        let said = output.fileHandleForReading.readDataToEndOfFile()
        let complained = error.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: said, as: UTF8.self), String(decoding: complained, as: UTF8.self))
    }
}
#endif
