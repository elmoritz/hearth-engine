import Foundation
import HearthEngine
import Testing

@testable import HearthHarness

/// E-GOLD-10: an engine reference lies in the folder of the GPU family it was rendered on. The family is read
/// from the device's name, a device that is no Apple chip generation has none, and a family without its folder
/// is refused by name.
@Suite struct GPUFamilyTests {
    static func scratch(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("hearth-family-\(name)-\(ProcessInfo.processInfo.processIdentifier)")
    }

    // MARK: happy

    @Test func `E-GOLD-10 a device name gives its family`() throws {
        let families = [
            ("Apple M1", "apple-m1"), ("Apple M1 Pro", "apple-m1"), ("Apple M1 Max", "apple-m1"), ("Apple M1 Ultra", "apple-m1"),
            ("Apple M2", "apple-m2"), ("Apple M4 Max", "apple-m4"), ("Apple A15 GPU", "apple-a15"), ("Apple A18 Pro GPU", "apple-a18"),
            ("Apple M10", "apple-m10"), ("Apple A9 ", "apple-a9"),
        ]
        for (device, family) in families {
            #expect(try GPUFamily(deviceName: device).name == family, "\(device)")
        }
        // The variants of one generation are one family, and two generations are two.
        #expect(try GPUFamily(deviceName: "Apple M1 Pro") == GPUFamily(deviceName: "Apple M1 Max"))
        #expect(try GPUFamily(deviceName: "Apple M1") != GPUFamily(deviceName: "Apple M2"))
        #expect(try GPUFamily(deviceName: "Apple M1") != GPUFamily(deviceName: "Apple A1"))
        // This process's GPU, where there is one, is a GPU references are recorded on.
        if let device = HarnessGPU.current.device {
            #expect(throws: Never.self, "\(device.name)") { try GPUFamily(deviceName: device.name) }
        }
    }

    @Test func `E-GOLD-10 the family's store is its folder under the engine references`() throws {
        let root = Self.scratch("store")
        try? FileManager.default.removeItem(at: root)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(ReferenceStore.engineFolder == "Tests/HearthEngineTests/References")
        let family = try GPUFamily(deviceName: "Apple M1 Pro")
        let folder = root.appendingPathComponent("Tests/HearthEngineTests/References/apple-m1")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let store = try ReferenceStore(repository: root, family: family)
        #expect(store == ReferenceStore(repository: root, folder: "Tests/HearthEngineTests/References/apple-m1"))
        #expect(store.references.path == folder.path && store.views.path == root.appendingPathComponent(".build/reference-views").path)
        // It is a store like any other: what is recorded through it is read back from the family's folder.
        let image = try PixelImage(width: 3, height: 2, filledWith: RGBA8(10, 200, 30))
        let stored = try store.record(image, name: "E-GOLD-9 grid")
        #expect(stored.file.path == folder.appendingPathComponent("E-GOLD-9-grid.png").path)
        #expect(try ReferenceStore(repository: root, family: family).read(name: "E-GOLD-9 grid") == image)
        // Another family of the same repository is another folder, and has none here.
        #expect(throws: GoldenError.referenceFolderMissing("Tests/HearthEngineTests/References/apple-m2")) {
            try ReferenceStore(repository: root, family: try GPUFamily(deviceName: "Apple M2"))
        }
    }

    // MARK: unhappy

    @Test func `E-GOLD-10 a name that is no Apple chip generation has no family`() {
        let names = [
            "Apple iOS simulator GPU", "Apple Paravirtual device", "Intel(R) Iris(TM) Plus Graphics 655", "AMD Radeon Pro 5500M",
            "Apple", "Apple ", "Apple M", "Apple A", "Apple MX", "Apple M1x", "Apple M1-Pro", "Apple Mx1", "Apple B1", "Apple 1",
            "apple m1", "APPLE M1", "Apple m1", "M1", "M1 Pro", "Apple  M1", " Apple M1", "AppleM1", "Apple\tM1", "Apple M\u{0661}",
            "Apple M1\u{0301}", "",
        ]
        for name in names {
            #expect(throws: GoldenError.unknownGPUFamily(name), "\(name)") { try GPUFamily(deviceName: name) }
        }
    }

    @Test func `E-GOLD-10 a family without its folder is refused by name`() throws {
        let root = Self.scratch("missing")
        try? FileManager.default.removeItem(at: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let family = try GPUFamily(deviceName: "Apple M9 Max")
        let refusal = GoldenError.referenceFolderMissing("Tests/HearthEngineTests/References/apple-m9")
        // No repository at all, then a repository with another family's folder.
        #expect(throws: refusal) { try ReferenceStore(repository: root, family: family) }
        let references = root.appendingPathComponent(ReferenceStore.engineFolder)
        try FileManager.default.createDirectory(at: references.appendingPathComponent("apple-m1"), withIntermediateDirectories: true)
        #expect(throws: refusal) { try ReferenceStore(repository: root, family: family) }
        // Refusing made nothing: the folder is added by hand, never on the spot.
        #expect(try FileManager.default.contentsOfDirectory(atPath: references.path) == ["apple-m1"])
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(ReferenceStore.viewFolder).path))
        // A file of the family's name is not its folder.
        try Data([1]).write(to: references.appendingPathComponent("apple-m9"))
        #expect(throws: refusal) { try ReferenceStore(repository: root, family: family) }
        // The folder, once it is there, is the store.
        try FileManager.default.removeItem(at: references.appendingPathComponent("apple-m9"))
        try FileManager.default.createDirectory(at: references.appendingPathComponent("apple-m9"), withIntermediateDirectories: true)
        #expect(try ReferenceStore(repository: root, family: family).references.path == references.appendingPathComponent("apple-m9").path)
    }

    // MARK: edge

    @Test func `E-GOLD-10 the family is the generation whatever follows it over 1000 seeded names`() throws {
        var random = SplitMix64(seed: 0x4845_006A)
        let suffixes = ["Pro", "Max", "Ultra", "GPU", "Bionic", "", "X", "2"]
        let safe = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
        for _ in 0..<1000 {
            let series = Bool.random(using: &random) ? "A" : "M"
            let number = Int.random(in: 1...99, using: &random)
            var device = "Apple \(series)\(number)"
            for _ in 0..<Int.random(in: 0...3, using: &random) {
                device += " " + (try #require(suffixes.randomElement(using: &random)))
            }
            let family = try GPUFamily(deviceName: device)
            #expect(family.name == "apple-\(series.lowercased())\(number)", "\(device)")
            // A folder name: lower case, no separator, nothing a file system folds or refuses.
            #expect(family.name.allSatisfy { safe.contains($0) })
            // The same name without its generation's number, or with a letter in it, has none.
            #expect(throws: GoldenError.unknownGPUFamily("Apple \(series)")) { try GPUFamily(deviceName: "Apple \(series)") }
            #expect(throws: GoldenError.unknownGPUFamily("Apple \(series)\(number)b")) { try GPUFamily(deviceName: "Apple \(series)\(number)b") }
        }
        // The digits are kept as written: a leading zero and a number no integer holds.
        #expect(try GPUFamily(deviceName: "Apple M01").name == "apple-m01")
        #expect(try GPUFamily(deviceName: "Apple A123456789012345678901234567890 GPU").name == "apple-a123456789012345678901234567890")
        #expect(try GPUFamily(deviceName: "Apple M0").name == "apple-m0")
    }

    #if os(macOS)
    @Test func `E-GOLD-10 the Simulator has no reference folder`() throws {
        // E-SIM-2: a reference's GPU is its folder's name, and the Simulator's GPU has no family to name one.
        #expect(throws: GoldenError.unknownGPUFamily("Apple iOS simulator GPU")) { try GPUFamily(deviceName: "Apple iOS simulator GPU") }
        let references = Repo.root.appendingPathComponent(ReferenceStore.engineFolder)
        let folders = try FileManager.default.contentsOfDirectory(atPath: references.path).filter { !$0.hasPrefix(".") }
        #expect(!folders.isEmpty)
        for folder in folders {
            // Every folder is a family's: `apple-`, a generation letter and its number.
            let generation = folder.dropFirst("apple-".count)
            #expect(folder.hasPrefix("apple-") && !folder.lowercased().contains("simulator"), "\(folder)")
            #expect(try GPUFamily(deviceName: "Apple \(generation.uppercased())").name == folder, "\(folder)")
        }
    }
    #endif
}
