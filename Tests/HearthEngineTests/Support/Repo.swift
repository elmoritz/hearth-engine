#if os(macOS)
import Foundation

@testable import HearthHarness

/// The checkout this test file was compiled from, and the tools the static rules are written in.
enum Repo {
    static let root: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The vendored oracle tier (D21 amendment, E-CORPUS-3): the one folder that holds binary assets.
    static let oracleFolder = "Tests/HearthEngineTests/Oracle"

    static func read(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// Runs a repo script with `python3 -I` and returns its exit code and output.
    static func script(_ name: String, _ arguments: [String] = []) throws -> (code: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-I", root.appendingPathComponent("scripts/\(name)").path] + arguments
        process.currentDirectoryURL = root
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// Runs `git` with `arguments` in `directory` and returns what it printed, or `nil` when it failed.
    static func git(_ arguments: [String], in directory: URL = root) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git"] + arguments
        process.currentDirectoryURL = directory
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }

    /// The bytes `path` (relative to the checkout) had where this branch left `main`: the base a changed
    /// reference is shown against in the gallery (`old_view`, `diff`). `nil` when there is no `main` to ask,
    /// and when the file was not there. On `main` itself the base is the head, so nothing has changed.
    static func bytesAtBase(_ path: String, in directory: URL = root, trunk: String = "main") -> Data? {
        guard let base = git(["merge-base", trunk, "HEAD"], in: directory) else { return nil }
        let revision = String(decoding: base, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return git(["show", "\(revision):\(path)"], in: directory)
    }

    /// Lints a throwaway tree holding `files` (path to lines) and returns the hits as `path:line: [rule]`.
    static func lint(fixture name: String, _ files: [String: [String]]) throws -> [String] {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("hearth-lint-\(name)-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.removeItem(at: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        for (path, lines) in files {
            let url = directory.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        }
        return hits(try script("lint.py", ["--root", directory.path]).output)
    }

    /// The lint's hits on this checkout.
    static func lintTree() throws -> [String] {
        hits(try script("lint.py").output)
    }

    private static func hits(_ output: String) -> [String] {
        output.split(separator: "\n").compactMap { line in
            guard let end = line.range(of: "]") else { return nil }
            return line.contains(": [") ? String(line[..<end.upperBound]) : nil
        }
    }

    /// Every file under `Sources/` and `Tests/`, relative to the root.
    static func sourceFiles() -> [String] {
        var out = [String]()
        for top in ["Sources", "Tests"] {
            let base = root.appendingPathComponent(top)
            guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.isRegularFileKey]) else {
                continue
            }
            for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                out.append(top + String(url.path.dropFirst(base.path.count)))
            }
        }
        return out.sorted()
    }

    /// Paths that hold image or texture data. The synthetic tier may have none (E-CORPUS-1).
    static func binaryAssets(in paths: [String]) -> [String] {
        let extensions: Set<String> = [
            "png", "jpg", "jpeg", "heic", "tga", "tif", "tiff", "bmp", "gif", "webp", "exr", "hdr", "ktx", "ktx2",
            "astc", "pvr", "dds", "raw", "bin",
        ]
        return paths.filter { extensions.contains(URL(fileURLWithPath: $0).pathExtension.lowercased()) }
    }

    /// Those of `paths` that are a stored reference of the engine (E-GOLD-10): `<name>.png` directly in the folder
    /// of a GPU family under `ReferenceStore.engineFolder`, which `ReferenceStore.read` gives back as an image
    /// under that name. A reference of a synthetic scene is a render, not a corpus asset (E-CORPUS-1); anything
    /// else in or beside those folders is still a stray.
    static func engineReferences(in paths: [String], root: URL = root) -> [String] {
        paths.filter { path in
            let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            let folder = ReferenceStore.engineFolder.split(separator: "/").map(String.init)
            guard parts.count == folder.count + 2, Array(parts.prefix(folder.count)) == folder, let file = parts.last, file.hasSuffix(".png") else {
                return false
            }
            let family = parts[folder.count]
            let name = String(file.dropLast(4))
            // The folder is a family's own name, and the file the one the store reads under its name.
            guard family.hasPrefix("apple-"), (try? GPUFamily(deviceName: "Apple \(family.dropFirst(6).uppercased())").name) == family,
                (try? ReferenceStore.stem(name)) == name
            else {
                return false
            }
            let store = ReferenceStore(references: root.appendingPathComponent("\(ReferenceStore.engineFolder)/\(family)"), views: root)
            return (try? store.read(name: name)) != nil
        }
    }
}
#endif
