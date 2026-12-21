#if os(macOS)
import Foundation
import HearthHarness
import Testing

/// The catalogue's S-kind rules: package settings, lints and the toolchain check, exercised as tests so the
/// trace sees them. Fixture text that a lint must catch is assembled from pieces, so this file stays clean itself.
@Suite struct StaticRuleTests {
    // MARK: E-API-1

    @Test func `E-API-1 Package.swift sets Swift 6 and warnings as errors and has no dependencies`() throws {
        let manifest = try Repo.read("Package.swift")
        #expect(manifest.hasPrefix("// swift-tools-version: 6."))
        #expect(manifest.contains("let strict: [SwiftSetting] = [.swiftLanguageMode(.v6), .treatAllWarnings(as: .error)]"))
        #expect(manifest.contains("dependencies: [],"))
        #expect(!manifest.contains(".package" + "("))
        #expect(!manifest.contains("unsafeFlags"))
        #expect(try Repo.lintTree().filter { $0.contains("[deps]") || $0.contains("[concurrency]") } == [])
    }

    @Test func `E-API-1 every target carries the shared settings`() throws {
        let manifest = try Repo.read("Package.swift")
        let targets = manifest.components(separatedBy: ".target(").count - 1
            + manifest.components(separatedBy: ".testTarget(").count - 1
            + manifest.components(separatedBy: ".executableTarget(").count - 1
        // The shared settings alone, or after the debug report's switch (HE-89, E-DBG-4), which adds a define only.
        let settings = manifest.components(separatedBy: "swiftSettings: strict)").count - 1
            + manifest.components(separatedBy: "swiftSettings: debugReport + strict)").count - 1
        #expect(targets == 6)
        #expect(settings == targets)
    }

    @Test func `E-API-1 the deps and concurrency lints fail on a dependency and on an escape`() throws {
        let hits = try Repo.lint(fixture: "api", [
            "Package.swift": ["let d = [.package" + "(url: \"https://example.com/x\", from: \"1.0.0\")]"],
            "Sources/Engine/A.swift": [
                "final class A: @unchecked" + " Sendable {}",
                "nonisolated" + "(unsafe) var shared = 0",
                "final class B: Sendable {}",
            ],
        ])
        #expect(hits == ["Package.swift:1: [deps]", "Sources/Engine/A.swift:1: [concurrency]", "Sources/Engine/A.swift:2: [concurrency]"])
    }

    // MARK: E-HOST-1, the static half: what each library may import

    @Test func `E-HOST-1 the import lints fail on AppKit in the engine and on Metal in the host`() throws {
        let hits = try Repo.lint(fixture: "imports", [
            "Sources/HearthEngine/A.swift": ["import AppKit", "  import UIKit", "@testable import HearthHarness", "import class AppKit.NSView"],
            "Sources/HearthHost/B.swift": ["import Metal", "import HearthHarness", "@_exported import Foundation", "import HearthGrid"],
        ])
        #expect(hits == [
            "Sources/HearthEngine/A.swift:1: [engine-imports]", "Sources/HearthEngine/A.swift:2: [engine-imports]",
            "Sources/HearthEngine/A.swift:3: [engine-imports]", "Sources/HearthEngine/A.swift:4: [engine-imports]",
            "Sources/HearthHost/B.swift:1: [host-imports]", "Sources/HearthHost/B.swift:2: [host-imports]",
            "Sources/HearthHost/B.swift:3: [host-imports]", "Sources/HearthHost/B.swift:4: [host-imports]",
        ])
    }

    @Test func `E-HOST-1 the import lints pass the allowed modules submodules and comments`() throws {
        let hits = try Repo.lint(fixture: "imports-edge", [
            "Sources/HearthEngine/A.swift": [
                "import Foundation", "import Metal", "import QuartzCore", "import os.log", "import Dispatch",
                "import struct Foundation.URL", "// import AppKit", "let importer = 1", "import HearthGrid",
                "@_exported import HearthGrid",
            ],
            "Sources/HearthHost/B.swift": ["#if os(macOS)", "import AppKit", "import HearthEngine", "#endif"],
            "Sources/HearthHarness/C.swift": ["import CryptoKit", "import AppKit"],
            "Tests/EngineTests/T.swift": ["import AppKit", "@testable import HearthHost"],
        ])
        #expect(hits == [])
    }

    @Test func `E-HOST-1 the import lints pass the tree`() throws {
        #expect(try Repo.lintTree().filter { $0.contains("[engine-imports]") || $0.contains("[host-imports]") } == [])
        // The lints read the two libraries the module map draws a line around, and the host library exists.
        #expect(Repo.sourceFiles().contains { $0.hasPrefix("Sources/HearthEngine/") && $0.hasSuffix(".swift") })
        #expect(Repo.sourceFiles().contains { $0.hasPrefix("Sources/HearthHost/") && $0.hasSuffix(".swift") })
    }

    // MARK: E-API-5: HearthGrid is a library of its own that imports nothing

    /// Whether `manifest` vends the `HearthGrid` library product and declares its target without a dependency:
    /// the target's own text, from its name to the end of its line, names none.
    static func vendsGridAlone(_ manifest: String) -> Bool {
        guard manifest.contains(".library(name: \"HearthGrid\", targets: [\"HearthGrid\"])"),
            let start = manifest.range(of: ".target(name: \"HearthGrid\"")
        else {
            return false
        }
        let declaration = manifest[start.lowerBound...].prefix { $0 != "\n" }
        return declaration.hasSuffix("swiftSettings: strict),") && !declaration.contains("dependencies")
    }

    @Test func `E-API-5 Package.swift vends HearthGrid as a library product and a target without dependencies`() throws {
        let manifest = try Repo.read("Package.swift")
        #expect(Self.vendsGridAlone(manifest))
        #expect(manifest.contains(".target(name: \"HearthGrid\", swiftSettings: strict),"))
        // The engine is built on it, and the tests reach its internals.
        #expect(manifest.contains("name: \"HearthEngine\", dependencies: [\"HearthGrid\"],"))
        #expect(manifest.contains("dependencies: [\"HearthEngine\", \"HearthGrid\", \"HearthHarness\", \"HearthHost\", \"hearth-harness\"],"))
    }

    @Test func `E-API-5 control a HearthGrid target with a dependency fails the manifest check`() {
        let product = ".library(name: \"HearthGrid\", targets: [\"HearthGrid\"]),\n"
        let alone = "        .target(name: \"HearthGrid\", swiftSettings: strict),\n"
        #expect(Self.vendsGridAlone(product + alone))
        #expect(!Self.vendsGridAlone(product + "        .target(name: \"HearthGrid\", dependencies: [\"HearthEngine\"], swiftSettings: strict),\n"))
        // A declaration that goes on past its line is not the one the check knows.
        #expect(!Self.vendsGridAlone(product + "        .target(name: \"HearthGrid\",\n            dependencies: [\"HearthEngine\"], swiftSettings: strict),\n"))
        #expect(!Self.vendsGridAlone(alone))
        #expect(!Self.vendsGridAlone(product))
        #expect(!Self.vendsGridAlone(""))
    }

    @Test func `E-API-5 the grid-imports lint passes the tree and HearthGrid has sources`() throws {
        #expect(try Repo.lintTree().filter { $0.contains("[grid-imports]") } == [])
        #expect(Repo.sourceFiles().contains { $0.hasPrefix("Sources/HearthGrid/") && $0.hasSuffix(".swift") })
    }

    @Test func `E-API-5 the engine re-exports HearthGrid from one file`() throws {
        var imports = [String]()
        for path in Repo.sourceFiles() where path.hasPrefix("Sources/HearthEngine/") && path.hasSuffix(".swift") {
            for line in try Repo.read(path).split(separator: "\n") where line.contains("import HearthGrid") && !line.hasPrefix("//") {
                imports.append("\(path): \(line)")
            }
        }
        #expect(imports == ["Sources/HearthEngine/HearthGrid.swift: @_exported import HearthGrid"])
    }

    @Test func `E-API-5 control an import under Sources/HearthGrid fails the grid-imports lint`() throws {
        let hits = try Repo.lint(fixture: "grid-imports", [
            "Sources/HearthGrid/A.swift": [
                "import Foundation", "import Metal", "@_exported import HearthEngine", "import struct Foundation.URL", "  import Swift",
            ],
        ])
        #expect(hits == (1...5).map { "Sources/HearthGrid/A.swift:\($0): [grid-imports]" })
    }

    @Test func `E-API-5 a comment a name and the same imports in another target are no hits`() throws {
        let hits = try Repo.lint(fixture: "grid-imports-edge", [
            "Sources/HearthGrid/A.swift": ["// import Metal", "let importer = 1", "public struct A: Sendable {}"],
            "Sources/HearthGrid/Empty.swift": [],
            "Sources/HearthEngine/B.swift": ["import Metal", "import Foundation"],
            "Sources/HearthGridTools/C.swift": ["import Foundation"],
            "Tests/EngineTests/T.swift": ["@testable import HearthGrid", "import Foundation"],
        ])
        #expect(hits == [])
    }

    // MARK: E-HAR-2, the lint half

    @Test func `E-HAR-2 the clock lint fails on each clock read the catalogue names`() throws {
        let reads = ["let a = Date" + "()", "let b = CACurrent" + "MediaTime()", "let c = mach_absolute" + "_time()"]
        let hits = try Repo.lint(fixture: "clock", ["Sources/Engine/A.swift": reads, "Tests/EngineTests/T.swift": reads])
        #expect(hits == [
            "Sources/Engine/A.swift:1: [clock]", "Sources/Engine/A.swift:2: [clock]", "Sources/Engine/A.swift:3: [clock]",
            "Tests/EngineTests/T.swift:1: [clock]", "Tests/EngineTests/T.swift:2: [clock]", "Tests/EngineTests/T.swift:3: [clock]",
        ])
    }

    @Test func `E-HAR-2 the clock lint exempts only the display-link adapter and the tree is clean`() throws {
        let read = "let t = CACurrent" + "MediaTime()"
        let hits = try Repo.lint(fixture: "clock-exempt", [
            "Sources/Engine/DisplayLinkAdapter.swift": [read],
            "Sources/Engine/Other.swift": ["// " + read, "let d = Date(timeIntervalSince1970: 0)", read],
        ])
        #expect(hits == ["Sources/Engine/Other.swift:3: [clock]"])
        #expect(try Repo.lintTree().filter { $0.contains("[clock]") || $0.contains("[sleep]") } == [])
    }

    // MARK: E-GATE-6, the lint half: where a test reads the machine's clock

    static let clockRead = "let clock = Continuous" + "Clock()"
    static let clockMarker = "lint:allow " + "clock"
    static let probeMarker = "lint:allow " + "time-probe"
    static let markedRead = "\(clockRead)  // \(clockMarker) - a PERF time probe"

    @Test func `E-GATE-6 the time-probe lint fails on a marked clock read in a test outside the helper`() throws {
        let hits = try Repo.lint(fixture: "time-probe", [
            "Tests/EngineTests/T.swift": [Self.markedRead],
            // The helper's own read, and a marked read that is no test's.
            "Tests/EngineTests/Support/TimeProbe.swift": [Self.markedRead],
            "Sources/Engine/A.swift": [Self.markedRead],
        ])
        #expect(hits == ["Tests/EngineTests/T.swift:1: [time-probe]"])
    }

    @Test func `E-GATE-6 a probe put back to the mean of one region fails the time-probe lint`() throws {
        // The form the probes had before HE-140, as it stood in a test file.
        let hits = try Repo.lint(fixture: "time-probe-mean", [
            "Tests/EngineTests/T.swift": [
                "func time() throws -> Double {",
                "    " + Self.markedRead,
                "    let elapsed = try clock.measure { for _ in 0..<10 { _ = try sort() } }",
                "    return milliseconds(elapsed) / 10",
                "}",
                "print(\"PERF sort.time_300_boxes \\(try time()) ms time\")",
            ]
        ])
        #expect(hits == ["Tests/EngineTests/T.swift:2: [time-probe]"])
    }

    @Test func `E-GATE-6 the time-probe lint reads the markers of the line and of the line above only`() throws {
        let hits = try Repo.lint(fixture: "time-probe-edge", [
            "Tests/EngineTests/T.swift": [
                // 1, 2: another form, saying why, the rule's marker on the line above.
                "// \(Self.probeMarker) - a least per frame, not one number", Self.markedRead,
                // 3, 4: the two markers the other way round.
                "// \(Self.clockMarker) - a PERF time probe", "\(Self.clockRead)  // \(Self.probeMarker) - a ratio of two leasts",
                "let between = 1",
                // 6, 7: the rule's marker without a reason.
                "// \(Self.probeMarker)", Self.markedRead,
                "let apart = 1",
                // 9, 10, 11: a marker two lines above is none.
                "// \(Self.probeMarker) - too far above", "let other = 1", Self.markedRead,
                "let after = 1",
                // 13: a read with no marker is the clock rule's alone, and so is one whose marker has no reason (15).
                Self.clockRead, "let again = 1", "\(Self.clockRead)  // \(Self.clockMarker)",
                "let last = 1",
                // 17: a read in a comment is none.
                "// \(Self.markedRead)",
            ],
            // Only the helper's file under a Support folder is the helper.
            "Tests/EngineTests/TimeProbe.swift": [Self.markedRead],
            "Tests/EngineTests/Support/Other.swift": [Self.markedRead],
        ])
        #expect(hits == [
            "Tests/EngineTests/Support/Other.swift:1: [time-probe]",
            "Tests/EngineTests/T.swift:7: [time-probe]", "Tests/EngineTests/T.swift:11: [time-probe]",
            "Tests/EngineTests/T.swift:13: [clock]", "Tests/EngineTests/T.swift:15: [clock]",
            "Tests/EngineTests/TimeProbe.swift:1: [time-probe]",
        ])
    }

    @Test func `E-GATE-6 the tree's tests read the clock in the helper, but for the three that say why`() throws {
        #expect(try Repo.lintTree().filter { $0.contains("[time-probe]") } == [])
        var reads = [String]()
        var marked = [String]()
        for path in Repo.sourceFiles() where path.hasPrefix("Tests/") && path.hasSuffix(".swift") {
            let lines = try Repo.read(path).components(separatedBy: "\n")
            reads += lines.filter { $0.contains(Self.clockMarker) }.map { _ in path }
            marked += lines.filter { $0.contains(Self.probeMarker) }.map { _ in path }
        }
        // Not one number each: a least per frame of the pinned trace's sort, a least per frame and phase of its frame
        // path (HE-182), and a ratio of two leasts.
        let others = [
            "Tests/HearthEngineTests/BoxSortTraceTests.swift", "Tests/HearthEngineTests/FramePhaseGPUTests.swift",
            "Tests/HearthEngineTests/LoopTests.swift",
        ]
        #expect(marked == others)
        // Every clock read a test makes: those two, and the helper's one.
        #expect(reads == others + ["Tests/HearthEngineTests/Support/TimeProbe.swift"])
    }

    // MARK: E-CORPUS-2

    @Test func `E-CORPUS-2 the manifest lint finds a reader of each kit manifest`() throws {
        let readers = ["layers", "tile", "sheet"].map { "let url = kit.appendingPathComponent(\"" + $0 + ".json\")" }
        let hits = try Repo.lint(fixture: "manifest", ["Sources/Engine/A.swift": readers, "Tests/EngineTests/T.swift": readers])
        #expect(hits == [
            "Sources/Engine/A.swift:1: [manifest]", "Sources/Engine/A.swift:2: [manifest]", "Sources/Engine/A.swift:3: [manifest]",
            "Tests/EngineTests/T.swift:1: [manifest]", "Tests/EngineTests/T.swift:2: [manifest]", "Tests/EngineTests/T.swift:3: [manifest]",
        ])
    }

    @Test func `E-CORPUS-2 the tree has no kit manifest reader`() throws {
        #expect(try Repo.lintTree().filter { $0.contains("[manifest]") } == [])
    }

    @Test func `E-CORPUS-2 a comment another json name and a doc are not hits`() throws {
        let name = "tile" + ".json"
        let hits = try Repo.lint(fixture: "manifest-edge", [
            "Sources/Engine/A.swift": ["// the kit writes " + name, "let scene = \"scene.json\"", "let x = \"subtile" + ".json\""],
            "docs/x.md": ["the kit writes " + name],
            "scripts/tool.py": ["open('" + name + "')"],
        ])
        #expect(hits == [])
    }

    // MARK: E-TIME-1, the lint half

    @Test func `E-TIME-1 the half-time lint fails on half time in a shader`() throws {
        let hits = try Repo.lint(fixture: "half-time", [
            "Sources/Engine/S.metal": ["ha" + "lf time = u.time;", "ha" + "lf u_time = 0;", "ha" + "lf4 timeScale = 1;",
                                       "float x = ha" + "lf(u.time) * 2;"],
        ])
        #expect(hits == ["Sources/Engine/S.metal:1: [half-time]", "Sources/Engine/S.metal:2: [half-time]",
                         "Sources/Engine/S.metal:3: [half-time]", "Sources/Engine/S.metal:4: [half-time]"])
    }

    @Test func `E-TIME-1 the half-time lint passes float time and the tree is clean`() throws {
        let hits = try Repo.lint(fixture: "half-time-edge", [
            "Sources/Engine/S.metal": ["float time = u.time;", "half alpha = 1;", "// ha" + "lf time in a comment",
                                       "half4 c = half4(color);"],
            "Sources/Engine/A.swift": ["let note = \"ha" + "lf time\""],
        ])
        #expect(hits == [])
        #expect(try Repo.lintTree().filter { $0.contains("[half-time]") } == [])
    }

    // MARK: E-API-3, the static half

    @Test func `E-API-3 the metal4 family astc-hdr and argbuf-tier2 lints fail on their fixtures`() throws {
        let hits = try Repo.lint(fixture: "floor", [
            "Sources/Engine/A.swift": [
                "let q: MTL4" + "CommandQueue",
                "if d.supports" + "Family(.apple5) {}",
                "let f = MTLPixelFormat.astc_4x4" + "_hdr",
                "if d.argumentBuffersSupport == .tier" + "2 {}",
            ],
            "Sources/Engine/S.metal": ["constexpr auto f = astc_6x6" + "_hdr;"],
        ])
        #expect(hits == [
            "Sources/Engine/A.swift:1: [metal4]", "Sources/Engine/A.swift:2: [family]",
            "Sources/Engine/A.swift:3: [astc-hdr]", "Sources/Engine/A.swift:4: [argbuf-tier2]",
            "Sources/Engine/S.metal:1: [astc-hdr]",
        ])
    }

    @Test func `E-API-3 the floor lints pass ldr astc and the tree is clean`() throws {
        let hits = try Repo.lint(fixture: "floor-edge", [
            "Sources/Engine/A.swift": [
                "let f = MTLPixelFormat.astc_4x4_ldr", "if d.argumentBuffersSupport == .tier1 {}",
                "// astc_4x4" + "_hdr is above the floor",
            ],
        ])
        #expect(hits == [])
        let floor = ["[metal4]", "[family]", "[astc-hdr]", "[argbuf-tier2]"]
        #expect(try Repo.lintTree().filter { hit in floor.contains { hit.contains($0) } } == [])
    }

    // MARK: E-TEX-1, E-TEX-2, E-TEX-6, E-TEX-7: texture lints

    @Test func `E-TEX-1 the loader lint fires on image-framework loaders`() throws {
        let loaders = ["let i = UI" + "Image(data: d)", "let n = NS" + "Image(data: d)", "let s = CGImageSource" + "CreateWithData(d, nil)", "let l = MTKTexture" + "Loader(device: d)"]
        let hits = try Repo.lint(fixture: "loader", ["Sources/Engine/A.swift": loaders, "Tests/EngineTests/T.swift": loaders])
        #expect(hits == ["Sources/Engine/A.swift:1: [loader]", "Sources/Engine/A.swift:2: [loader]", "Sources/Engine/A.swift:3: [loader]", "Sources/Engine/A.swift:4: [loader]"])
        #expect(try Repo.lintTree().filter { $0.contains("[loader]") } == [])
    }

    @Test func `E-TEX-2 the mips lint fires on generateMipmaps`() throws {
        let hits = try Repo.lint(fixture: "mips", ["Sources/Engine/A.swift": ["blit.generate" + "Mipmaps(for: t)", "// generate" + "Mipmaps is never called"]])
        #expect(hits == ["Sources/Engine/A.swift:1: [mips]"])
        #expect(try Repo.lintTree().filter { $0.contains("[mips]") } == [])
    }

    @Test func `E-TEX-7 textures are created in one place`() throws {
        let create = "let t = device.make" + "Texture(descriptor: d)"
        let hits = try Repo.lint(fixture: "texture-create", [
            "Sources/Engine/A.swift": [create, "d.usage = [.shaderRead, .shader" + "Write]", "d.usage = .pixelFormat" + "View", "d.usage = .un" + "known", "t.re" + "place(region: r, mipmapLevel: 0, withBytes: p, bytesPerRow: 4)"],
            "Sources/Engine/GPU/TextureDoor.swift": [create],
            "Sources/Engine/GPU/TexturePolicy.swift": ["static let shader" + "Write = TextureUsageFlags(rawValue: 4)"],
        ])
        #expect(hits == [
            "Sources/Engine/A.swift:1: [texture-create]", "Sources/Engine/A.swift:2: [texture-usage]", "Sources/Engine/A.swift:3: [texture-usage]",
            "Sources/Engine/A.swift:4: [texture-usage]", "Sources/Engine/A.swift:5: [texture-replace]",
        ])
        let tree = try Repo.lintTree()
        #expect(tree.filter { $0.contains("[texture-") } == [])
        // The door is the one file that creates textures.
        let creators = Repo.sourceFiles().filter { $0.hasPrefix("Sources/") && $0.hasSuffix(".swift") }.filter { path in
            ((try? Repo.read(path)) ?? "").contains("make" + "Texture(descriptor:")
        }
        #expect(creators == ["Sources/HearthEngine/GPU/TextureDoor.swift"])
    }

    @Test func `E-API-1 the concurrency lint fires on unchecked lock state and allows only MetalHandle`() throws {
        let hits = try Repo.lint(fixture: "unchecked-lock", ["Sources/Engine/A.swift": ["let l = OSAllocatedUnfairLock(unchecked" + "State: x)", "let v = l.withLock" + "Unchecked { $0 }"]])
        #expect(hits == ["Sources/Engine/A.swift:1: [concurrency]", "Sources/Engine/A.swift:2: [concurrency]"])
        let markers = Repo.sourceFiles().filter { $0.hasPrefix("Sources/") }.filter { path in
            ((try? Repo.read(path)) ?? "").contains("lint:allow " + "concurrency")
        }
        #expect(markers == ["Sources/HearthEngine/GPU/MetalHandle.swift"])
    }

    // MARK: E-COL-4, the static half

    @Test func `E-COL-4 the wide-colour lint flags EDR and extended-range API`() throws {
        let hits = try Repo.lint(fixture: "wide-colour", [
            "Sources/Engine/A.swift": [
                "layer.wantsExtendedDynamicRange" + "Content = true",
                "layer.colorspace = CGColorSpace(name: CGColorSpace.extended" + "SRGB)",
                "layer.colorspace = CGColorSpace(name: CGColorSpace.extended" + "LinearSRGB)",
                "layer.colorspace = CGColorSpace(name: CGColorSpace.display" + "P3)",
                "layer.pixelFormat = .bgr10" + "_xr",
                "layer.pixelFormat = .bgra10" + "_xr_srgb",
                "layer.edrMetadata = CAEDR" + "Metadata.hlg",
                "let pq = CGColorSpace.itur_2100" + "_PQ",
            ],
            "Sources/Engine/S.metal": ["// nothing to flag", "float3 c = extended" + "Linear(color);"],
        ])
        #expect(hits == (1...8).map { "Sources/Engine/A.swift:\($0): [wide-colour]" } + ["Sources/Engine/S.metal:2: [wide-colour]"])
    }

    @Test func `E-COL-4 the wide-colour lint passes the engine's own configuration and the tree is clean`() throws {
        let hits = try Repo.lint(fixture: "wide-colour-edge", [
            "Sources/Engine/A.swift": [
                "layer.wantsExtendedDynamicRangeContent = false",
                "layer.wantsExtendedDynamicRangeContent = wantsExtendedDynamicRange",
                "layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)",
                "layer.pixelFormat = .bgra8Unorm",
                "// display" + "P3 and bgr10" + "_xr wait for a later version",
            ],
            "Tests/EngineTests/T.swift": ["let p3 = CGColorSpace(name: CGColorSpace.display" + "P3)"],
        ])
        #expect(hits == [])
        #expect(try Repo.lintTree().filter { $0.contains("[wide-colour]") } == [])
    }

    // MARK: E-PASS-5: a test on both pass layouts is held to the pass count of each

    /// The one list's name and the two layouts as a literal, in pieces: this file is linted too.
    static let passList = "both" + "PassLayouts"
    static let passLiteral = "[GPURestrictions" + ".none, .floor]"
    static let passAssertion = "    #expect(renderer.counters.renderPasses == layout.passes)"

    @Test func `E-PASS-5 the pass-count lint passes a loop over bothPassLayouts that names renderPasses`() throws {
        let hits = try Repo.lint(fixture: "pass-count", [
            "Tests/EngineTests/T.swift": [
                "for layout in \(Self.passList) {", "    render(layout.restrictions)", Self.passAssertion, "}",
                // The destructured form, and the assertion in a loop of the body.
                "for (restrictions, passes) in \(Self.passList) {", "", "    for format in formats {",
                "        #expect(renderer.counters.renderPasses == passes)", "    }", "}",
                // On the header's own line.
                "for layout in \(Self.passList) { #expect(counters.renderPasses == layout.passes) }",
                // The list read without being iterated.
                "let single = try #require(\(Self.passList).first)",
            ],
        ])
        #expect(hits == [])
    }

    @Test func `E-PASS-5 control a fixture with the literal list fails the check`() throws {
        let lines = [
            "for restrictions in \(Self.passLiteral) {",
            "static let layouts: [GPURestrictions] = [" + ".none, .floor]",
            "for (restrictions, layout) in [(GPURestrictions" + ".none, PassLayout.singlePass), (.floor, .twoPass)] {",
            "static let layouts: [(GPURestrictions, PassLayout)] = [(" + ".none, .singlePass), (.floor, .twoPass)]",
        ]
        let hits = try Repo.lint(fixture: "pass-count-control", ["Tests/EngineTests/T.swift": lines, "Sources/Engine/A.swift": lines])
        // Each form on its line, in a test file; the rule reads no source of the engine.
        #expect(hits == (1...4).map { "Tests/EngineTests/T.swift:\($0): [pass-count]" })
    }

    @Test func `E-PASS-5 the pass-count lint fails on a loop over bothPassLayouts without renderPasses`() throws {
        let hits = try Repo.lint(fixture: "pass-count-loop", [
            "Tests/EngineTests/T.swift": [
                "for layout in \(Self.passList) {", "    render(layout.restrictions)", "}",
                "    for (restrictions, _) in \(Self.passList) {", "        render(restrictions)", "    }",
                // The list under another name would be iterated unseen.
                "static let layouts = " + Self.passList,
            ],
        ])
        #expect(hits == ["Tests/EngineTests/T.swift:1: [pass-count]", "Tests/EngineTests/T.swift:4: [pass-count]", "Tests/EngineTests/T.swift:7: [pass-count]"])
    }

    @Test func `E-PASS-5 renderPasses after the loop or in a comment does not count and a comparison is no list`() throws {
        let hits = try Repo.lint(fixture: "pass-count-edge", [
            "Tests/EngineTests/T.swift": [
                // After the closing brace.
                "for layout in \(Self.passList) {", "    render(layout.restrictions)", "}", "#expect(renderer.counters.renderPasses == 1)",
                // In a comment of the body only.
                "for layout in \(Self.passList) {", "    // renderPasses is not asserted here", "    render(layout.restrictions)", "}",
                // A comparison with the two layouts, and a list of one.
                "#expect(list.map(\\.restrictions) == [" + ".none, .floor])", "let one = [GPURestrictions" + ".none]",
                // An empty body, and a loop the file ends in.
                "for layout in \(Self.passList) {}",
                "for layout in \(Self.passList) {",
            ],
        ])
        #expect(hits == [1, 5, 11, 12].map { "Tests/EngineTests/T.swift:\($0): [pass-count]" })
    }

    @Test func `E-PASS-5 a marker needs its reason`() throws {
        let marker = "// lint:allow " + "pass-count"
        let hits = try Repo.lint(fixture: "pass-count-marker", [
            "Tests/EngineTests/T.swift": [
                marker + " - no frame is rendered", "for layout in \(Self.passList) {", "}",
                "let list = \(Self.passLiteral) " + marker + " - the one definition", "let other = 1",
                "for layout in \(Self.passList) { " + marker, "}",
                "let list = \(Self.passLiteral) " + marker,
            ],
        ])
        #expect(hits == ["Tests/EngineTests/T.swift:6: [pass-count]", "Tests/EngineTests/T.swift:8: [pass-count]"])
    }

    @Test func `E-PASS-5 the pass-count lint passes a parameterized test and a forEach that name renderPasses`() throws {
        let hits = try Repo.lint(fixture: "pass-count-forms", [
            "Tests/EngineTests/T.swift": [
                // The attribute on its own line, on the line of the function, and broken across lines.
                "@Test(.requiresGPU, arguments: \(Self.passList))", "func a(layout: Layout) async throws {", "    render(layout.restrictions)",
                Self.passAssertion, "}",
                "@Test(arguments: \(Self.passList)) func b(layout: Layout) throws {", Self.passAssertion, "}",
                "@Test(", "    .requiresGPU,", "    arguments: \(Self.passList)", ")", "func c(layout: Layout) async throws {", Self.passAssertion, "}",
                // The function four lines below its attribute, which is as far as the rule looks for it.
                "@Test(arguments: \(Self.passList))", "@MainActor", "@available(macOS 14, *)", "nonisolated", "func d(layout: Layout) throws {",
                Self.passAssertion, "}",
                // A closure over the list, on lines of its own and on the header's.
                "\(Self.passList).forEach { layout in", "    render(layout.restrictions)", Self.passAssertion, "}",
                "\(Self.passList).forEach { #expect(render($0).counters.renderPasses == $0.passes) }",
                // One element or a number of the list bound, which is no list.
                "let single = \(Self.passList).first", "let last = \(Self.passList).last", "let count = \(Self.passList).count",
                "let none = \(Self.passList).isEmpty", "let two = \(Self.passList)[1]",
                // Comparisons, with the literal and with the list.
                "#expect(layouts != [" + ".none, .floor])", "#expect(layouts == [GPURestrictions" + ".floor, .none])",
                "#expect(layouts == \(Self.passList))", "#expect(layouts != \(Self.passList))",
            ],
        ])
        #expect(hits == [])
    }

    @Test func `E-PASS-5 control the literal list fails in every form that iterates it and in either order`() throws {
        let hits = try Repo.lint(fixture: "pass-count-literal-forms", [
            "Tests/EngineTests/T.swift": [
                "@Test(.requiresGPU, arguments: \(Self.passLiteral))", "func a(restrictions: GPURestrictions) async throws {", "}",
                "[" + ".none, .floor].forEach { render($0) }",
                // The fallback first: bare, qualified and in tuples.
                "for restrictions in [GPURestrictions" + ".floor, .none] {",
                "let layouts = [" + ".floor, GPURestrictions.none]",
                "run(on: [(GPURestrictions" + ".floor, 2), (.none, 1)])",
                "return [" + ".none, .floor]",
            ],
        ])
        #expect(hits == [1, 4, 5, 6, 7, 8].map { "Tests/EngineTests/T.swift:\($0): [pass-count]" })
    }

    @Test func `E-PASS-5 the pass-count lint fails on a parameterized test or a forEach over bothPassLayouts without renderPasses`() throws {
        let hits = try Repo.lint(fixture: "pass-count-forms-control", [
            "Tests/EngineTests/T.swift": [
                "@Test(.requiresGPU, arguments: \(Self.passList))", "func a(layout: Layout) async throws {", "    render(layout.restrictions)", "}",
                "@Test(arguments: \(Self.passList)) func b(layout: Layout) throws {", "    render(layout.restrictions)", "}",
                "\(Self.passList).forEach { layout in", "    render(layout.restrictions)", "}",
                "\(Self.passList).reversed().forEach { render($0.restrictions) }",
                // The list bound through a member that yields a list.
                "let layouts = \(Self.passList).reversed()", "let kept = \(Self.passList).filter { $0.passes == 1 }",
                "let copy = \(Self.passList).map { $0 }",
                // The counter in the test's name is no assertion, and neither is one after the test.
                "@Test(arguments: \(Self.passList)) func `renderPasses is held`(layout: Layout) throws {", "    render(layout.restrictions)", "}",
                "#expect(renderer.counters.renderPasses == 1)",
                // A function five lines below its attribute is out of the rule's reach, whatever its body names.
                "@Test(arguments: \(Self.passList))", "@MainActor", "@available(macOS 14, *)", "nonisolated", "// and a comment",
                "func c(layout: Layout) throws {", Self.passAssertion, "}",
                // An attribute no function follows.
                "@Test(arguments: \(Self.passList))",
            ],
        ])
        #expect(hits == [1, 5, 8, 11, 12, 13, 14, 15, 19, 27].map { "Tests/EngineTests/T.swift:\($0): [pass-count]" })
    }

    @Test func `E-PASS-5 the tree holds every loop over both pass layouts to its pass count`() throws {
        #expect(try Repo.lintTree().filter { $0.contains("[pass-count]") } == [])
        // The rule has loops to read, and the two layouts are written down once.
        var loops = 0
        var marked = [String]()
        for path in Repo.sourceFiles() where path.hasPrefix("Tests/") && path.hasSuffix(".swift") {
            let lines = try Repo.read(path).components(separatedBy: "\n")
            loops += lines.filter { $0.contains(" in " + Self.passList) }.count
            marked += lines.filter { $0.contains("lint:allow " + "pass-count") }.map { _ in path }
        }
        #expect(loops >= 100)
        #expect(marked == Self.passMarkers)
    }

    /// The files that carry a `pass-count` marker, once per marker: the definition of the list, and each loop that
    /// renders no frame and so has no pass count.
    static let passMarkers = [
        // E-ELEV-4's renderers and E-RPT-8's capturing ones (HE-147): made in the loop, each frame they render
        // asserts its layout's pass count where it is rendered.
        "Tests/HearthEngineTests/ElevationLayerGPUTests.swift", "Tests/HearthEngineTests/ElevationLayerGPUTests.swift",
        // The on-screen warm-up probe: no frame is submitted.
        "Tests/HearthEngineTests/LoopGPUTests.swift",
        // E-PSO-2's warmed set and its probe, E-PSO-3's failing init and its build count: no frame is rendered.
        "Tests/HearthEngineTests/PipelineTests.swift", "Tests/HearthEngineTests/PipelineTests.swift",
        "Tests/HearthEngineTests/PipelineTests.swift", "Tests/HearthEngineTests/PipelineTests.swift",
        "Tests/HearthEngineTests/Support/GPU.swift",
    ]

    // MARK: E-VAL-1, the control of the validation step

    @Test func `E-VAL-1 control a validation message or a missing banner fails the gate's validation step`() throws {
        // The golden half of E-VAL-1 is the suite under the validation layers with zero messages. What breaks it is
        // a message, or a layer that was never on: the step must fail for both, and the gate's self-test feeds its
        // reader exactly those outputs.
        let gate = try Repo.read("scripts/gate")
        let start = try #require(gate.range(of: "def step_validation(r):"))
        let end = try #require(gate.range(of: "\ndef ", range: start.upperBound..<gate.endIndex))
        let step = gate[start.upperBound..<end.lowerBound]
        #expect(step.contains("msgs, on = validation_messages(out)"))
        #expect(step.contains("if layer not in on:") && step.contains("did not take effect, so that half was not validated"))
        #expect(step.contains("bad = code != 0 or msgs") && step.contains("\"FAIL\" if bad else \"ok\""))
        for row in ["validation messages are counted", "no banner means not validated", "the GPU banner alone is not the API layer",
                    "the API banner alone is not shader validation"] {
            #expect(gate.contains("(\"\(row)\", validation_messages("), "\(row)")
        }
        let tested = try Repo.script("gate", ["--self-test"])
        #expect(tested.code == 0, "\(tested.output)")
        #expect(!tested.output.contains("FAIL"))
    }

    // MARK: E-DBG-4, the debug report and capture of a running host are compiled out of release builds (HE-89)

    /// The setting `Package.swift` defines the switch with: for debug builds only.
    static let debugReportSetting =
        "let debugReport: [SwiftSetting] = [.define(\"HEARTH_DEBUG_REPORT\", .when(configuration: .debug))]"

    /// The targets of `manifest` whose declaration names the `debugReport` setting, in declaration order.
    static func targetsWithDebugReport(_ manifest: String) -> [String] {
        let starts = manifest.ranges(of: /\.(?:target|testTarget|executableTarget)\(/).map(\.lowerBound)
        return starts.enumerated().compactMap { index, start in
            let end = index + 1 < starts.count ? starts[index + 1] : manifest.endIndex
            let declaration = manifest[start..<end]
            guard declaration.contains("debugReport"), let name = declaration.firstMatch(of: /name: "([^"]+)"/) else { return nil }
            return String(name.1)
        }
    }

    /// Whether `manifest` defines `HEARTH_DEBUG_REPORT` once, in the setting that holds it to debug builds, and hands
    /// that setting to the engine, the harness and the test target and nothing else.
    static func definesDebugReportForDebugOnly(_ manifest: String) -> Bool {
        manifest.contains(debugReportSetting) && manifest.components(separatedBy: "HEARTH_DEBUG_REPORT").count == 2
            && targetsWithDebugReport(manifest) == ["HearthEngine", "HearthHarness", "HearthEngineTests"]
    }

    @Test func `E-DBG-4 Package.swift defines the debug report switch for debug builds only`() throws {
        let manifest = try Repo.read("Package.swift")
        #expect(Self.definesDebugReportForDebugOnly(manifest))
        // Each of the three takes it with the shared settings, which E-API-1 counts.
        #expect(manifest.components(separatedBy: "swiftSettings: debugReport + strict)").count - 1 == 3)
    }

    @Test func `E-DBG-4 control a define without its debug condition fails the manifest check`() throws {
        let manifest = try Repo.read("Package.swift")
        let unconditioned = manifest.replacingOccurrences(of: ", .when(configuration: .debug))]", with: ")]")
        #expect(unconditioned != manifest && !Self.definesDebugReportForDebugOnly(unconditioned))
        let release = manifest.replacingOccurrences(of: ".when(configuration: .debug)", with: ".when(configuration: .release)")
        #expect(release != manifest && !Self.definesDebugReportForDebugOnly(release))
        // A second define of the name, unconditioned, beside the right one.
        let twice = manifest.replacingOccurrences(of: "let strict: [SwiftSetting] = [", with: "let strict: [SwiftSetting] = [.define(\"HEARTH_DEBUG_REPORT\"), ")
        #expect(twice != manifest && !Self.definesDebugReportForDebugOnly(twice))
        // The host and the command get none of it, and every one of the three needs it.
        let host = manifest.replacingOccurrences(of: "dependencies: [\"HearthEngine\"], swiftSettings: strict)", with: "dependencies: [\"HearthEngine\"], swiftSettings: debugReport + strict)")
        #expect(host != manifest && !Self.definesDebugReportForDebugOnly(host))
        let tests = manifest.replacingOccurrences(of: "resources: [.copy(\"Fixtures\"), .copy(\"Oracle\")], swiftSettings: debugReport + strict)", with: "resources: [.copy(\"Fixtures\"), .copy(\"Oracle\")], swiftSettings: strict)")
        #expect(tests != manifest && !Self.definesDebugReportForDebugOnly(tests))
        #expect(Self.targetsWithDebugReport("") == [] && !Self.definesDebugReportForDebugOnly(""))
    }

    /// The names a release build does not have, as fixture text: assembled, so this file passes the lint itself.
    static let debugNames = (recording: "loop.debug" + "Recording = true", frame: "let f: Debug" + "Frame? = loop.debug" + "Frame",
                             capture: "loop.capture" + "NextFrame { _ in }", report: "let r = try FrameReport(" + "presented: f, name: n, view: v)")

    @Test func `E-DBG-4 the debug-report lint fails a use outside the guard`() throws {
        let names = Self.debugNames
        let hits = try Repo.lint(fixture: "debug-report", [
            "Sources/HearthEngine/A.swift": [
                names.recording, "#if HEARTH_DEBUG_REPORT", "#else", names.capture, "#endif", "#if !HEARTH_DEBUG_REPORT", names.frame,
                "#endif", "#if DEBUG", names.report, "#endif", "#if HEARTH_DEBUG_REPORT || os(macOS)", names.recording, "#endif",
                "#if HEARTH_DEBUG_REPORT", "#endif", names.frame,
            ],
            "Tests/EngineTests/T.swift": [names.recording, names.frame, names.capture, names.report],
        ])
        #expect(hits == [
            "Sources/HearthEngine/A.swift:1: [debug-report]", "Sources/HearthEngine/A.swift:4: [debug-report]",
            "Sources/HearthEngine/A.swift:7: [debug-report]", "Sources/HearthEngine/A.swift:10: [debug-report]",
            "Sources/HearthEngine/A.swift:13: [debug-report]", "Sources/HearthEngine/A.swift:17: [debug-report]",
            "Tests/EngineTests/T.swift:1: [debug-report]", "Tests/EngineTests/T.swift:2: [debug-report]",
            "Tests/EngineTests/T.swift:3: [debug-report]", "Tests/EngineTests/T.swift:4: [debug-report]",
        ])
    }

    // MARK: E-DBG-1, -2, debug drawing is compiled out of release builds (HE-12)

    /// The debug folder's names as fixture text: assembled, so this file passes the lint itself.
    static let shapeNames = (type: "public struct Debug" + "Shape: Sendable {}", field: "public var debug" + "Shapes: [Debug" + "Shape] = []",
                             wireframe: "let w = Debug" + "Shapes.wireframe(of: f, boxes: .red, hits: .blue)")

    @Test func `E-DBG-1 the debug-gated lint fails an unguarded debug file and a name outside the guard`() throws {
        let names = Self.shapeNames
        let hits = try Repo.lint(fixture: "debug-gated", [
            "Sources/HearthEngine/Debug/Guarded.swift": ["/// The shapes.", "#if DEBUG", "import Foundation", names.type, "#endif"],
            "Sources/HearthEngine/Debug/Half.swift": ["import Foundation", "#if DEBUG", names.type, "#else", "let x = 1", "#endif", "let y = 2"],
            "Sources/HearthEngine/Frame.swift": [names.field, "#if DEBUG", names.field, "#endif", "#if !DEBUG", names.wireframe, "#endif", "#if DEBUG || os(iOS)", names.field, "#endif"],
            "Tests/EngineTests/T.swift": [names.wireframe, "#if DEBUG && os(macOS)", names.wireframe, "#endif"],
        ])
        #expect(hits == [
            "Sources/HearthEngine/Debug/Half.swift:1: [debug-gated]", "Sources/HearthEngine/Debug/Half.swift:5: [debug-gated]",
            "Sources/HearthEngine/Debug/Half.swift:7: [debug-gated]",
            "Sources/HearthEngine/Frame.swift:1: [debug-gated]", "Sources/HearthEngine/Frame.swift:6: [debug-gated]",
            "Sources/HearthEngine/Frame.swift:9: [debug-gated]", "Tests/EngineTests/T.swift:1: [debug-gated]",
        ])
    }

    @Test func `E-DBG-1 control an unguarded type in the debug folder fails the lint`() throws {
        let hits = try Repo.lint(fixture: "debug-gated-control", [
            "Sources/HearthEngine/Debug/Bare.swift": ["import Foundation", "struct Plain {}"],
        ])
        #expect(hits == ["Sources/HearthEngine/Debug/Bare.swift:1: [debug-gated]", "Sources/HearthEngine/Debug/Bare.swift:2: [debug-gated]"])
    }

    @Test func `E-DBG-1 the debug-gated lint passes the tree`() throws {
        #expect(try Repo.lintTree().filter { $0.contains("[debug-gated]") } == [])
        // The rule has something to read: the folder holds the shape and its walk, and the field is outside it.
        let folder = Repo.sourceFiles().filter { $0.hasPrefix("Sources/HearthEngine/Debug/") && $0.hasSuffix(".swift") }
        #expect(folder.count >= 2)
        let sources = Repo.sourceFiles().filter { $0.hasPrefix("Sources/") && $0.hasSuffix(".swift") }
        let declarations = [
            ("public struct Debug" + "Shape: Sendable, Hashable", "Sources/HearthEngine/Debug/"),
            ("public var debug" + "Shapes: [Debug" + "Shape]", "Sources/HearthEngine/FrameDescription.swift"),
        ]
        for (declaration, place) in declarations {
            let found = sources.filter { ((try? Repo.read($0)) ?? "").contains(declaration) }
            #expect(found.count == 1 && found.allSatisfy { $0.hasPrefix(place) }, "\(declaration): \(found)")
        }
    }

    @Test func `E-DBG-2 the wireframe lives in the guarded folder`() throws {
        let sources = Repo.sourceFiles().filter { $0.hasPrefix("Sources/") && $0.hasSuffix(".swift") }
        let found = sources.filter { ((try? Repo.read($0)) ?? "").contains("public static func wire" + "frame(") }
        let path = "Sources/HearthEngine/Debug/Debug" + "Shapes.swift"
        #expect(found == [path])
        // Wrapped whole: its first code line opens the guard and its last closes it.
        let lines = try Repo.read(path).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let code = lines.filter { !$0.isEmpty && !$0.hasPrefix("//") }
        #expect(code.first == "#if DEBUG" && code.last == "#endif")
    }

    @Test func `E-DBG-4 the debug-report lint passes the tree`() throws {
        #expect(try Repo.lintTree().filter { $0.contains("[debug-report]") } == [])
        // The rule has something to read: each name is declared under Sources/.
        let sources = Repo.sourceFiles().filter { $0.hasPrefix("Sources/") && $0.hasSuffix(".swift") }
        let declarations = [
            "public var debug" + "Recording = false", "public private(set) var debug" + "Frame: Debug" + "Frame?",
            "public func capture" + "NextFrame(", "public struct Debug" + "Frame: Sendable, Hashable",
            "public init(" + "presented: Debug" + "Frame, name: String, view: String)",
        ]
        for declaration in declarations {
            #expect(sources.filter { ((try? Repo.read($0)) ?? "").contains(declaration) }.count == 1, "\(declaration)")
        }
    }

    @Test func `E-DBG-4 the debug-report lint passes guarded nested and commented uses`() throws {
        let names = Self.debugNames
        let hits = try Repo.lint(fixture: "debug-report-edge", [
            "Sources/HearthEngine/A.swift": [
                "#if HEARTH_DEBUG_REPORT", names.recording, "#if os(iOS)", names.frame, "#else", names.capture, "#endif", names.report,
                "#endif", "#if HEARTH_DEBUG_REPORT && os(macOS)", names.recording, "#endif", "#if (HEARTH_DEBUG_REPORT)", names.frame,
                "#endif", "#if os(iOS)", "#elseif HEARTH_DEBUG_REPORT", names.capture, "#endif",
                "// " + names.recording, "/// " + names.frame, "/*", names.capture, "*/", "let debug" + "Recordings = 1",
                names.recording + " // lint:allow debug-report - a fixture",
            ],
            // Another language, and a document, are not read.
            "scripts/x.py": [names.recording], "docs/x.md": [names.capture],
        ])
        #expect(hits == [])
        let unexplained = try Repo.lint(fixture: "debug-report-marker", ["Tests/EngineTests/T.swift": [names.capture + " // lint:allow debug-report"]])
        #expect(unexplained == ["Tests/EngineTests/T.swift:1: [debug-report]"])
    }

    @Test func `E-DBG-4 the gate's full tier runs the release step and its self-test passes`() throws {
        let gate = try Repo.read("scripts/gate")
        #expect(gate.contains("\"tsan\", \"ios\",\n              \"release\", \"diffcov\", \"mutation\", \"perf\"]"))
        #expect(gate.contains("step_ios, step_release, step_diffcov"))
        let start = try #require(gate.range(of: "def step_release(r):"))
        let end = try #require(gate.range(of: "\ndef ", range: start.upperBound..<gate.endIndex))
        let step = gate[start.upperBound..<end.lowerBound]
        #expect(step.contains("[\"swift\", \"build\", \"-c\", \"release\", \"--target\", \"HearthHarness\"]"))
        #expect(step.contains("harness_script().build_path(ROOT)") && step.contains("(\"release\", release_products(debug))") && step.contains("[\"nm\", \"-j\"] + files"))
        #expect(step.contains("release_note(objects, found)") && step.contains("r.note(\"release\", status, detail, lines"))
        // What it looks for is what the lint reads and the debug build declares.
        let names: [String] = ["debug" + "Recording", "debug" + "Frame", "Debug" + "Frame", "capture" + "NextFrame", "init(" + "presented:"]
        let declared: String = "DEBUG_ONLY_SYMBOLS = (" + names.map { "\"\($0)\"" }.joined(separator: ", ") + ")"
        #expect(gate.contains(declared))
        // Read demangled, without nm's object lines: a mangled name abbreviates words, and the object of the debug
        // frame's source file is in both builds.
        #expect(step.contains("symbol_names(sh([\"nm\", \"-j\"] + files)[1])") && step.contains("debug_symbols(demangled(names))"))
        #expect(gate.contains("sh([\"swift\", \"demangle\", \"--compact\"]"))
        let objectName: String = names[2] + ".o"
        let rows: [String] = ["a debug-only symbol in the release objects fails the step", "a scan that finds nothing in the debug objects fails the step",
                    "a module without objects fails the step", "debug_symbols reads demangled names",
                    "symbol_names drops nm's object lines, which name a " + objectName + " in every build",
                    "module_objects lists each library's objects, nested too, and nothing else",
                    "module_objects reads swift-build's intermediates of the configuration, the module's only"]
        for row in rows {
            #expect(gate.contains("\"E-DBG-4 \(row)\""), "\(row)")
        }
        let tested = try Repo.script("gate", ["--self-test"])
        #expect(tested.code == 0 && !tested.output.contains("FAIL"), "\(tested.output)")
    }

    // MARK: B-TOOL-1

    @Test func `B-TOOL-1 the check passes where the Metal Toolchain is installed`() throws {
        let result = try Repo.script("metal-toolchain")
        #expect(result.code == 0)
        #expect(result.output.contains("metal-toolchain: installed"))
    }

    @Test func `B-TOOL-1 a missing toolchain fails with the install command`() throws {
        let result = try Repo.script("metal-toolchain", ["--xcrun", "/usr/bin/false"])
        #expect(result.code == 1)
        #expect(result.output.contains("xcodebuild -downloadComponent metalToolchain"))
    }

    @Test func `B-TOOL-1 a missing xcrun fails the same way and the gate checks before it builds`() throws {
        let result = try Repo.script("metal-toolchain", ["--xcrun", "/nonexistent/xcrun"])
        #expect(result.code == 1)
        #expect(result.output.contains("xcodebuild -downloadComponent metalToolchain"))

        let gate = try Repo.read("scripts/gate")
        let build = try #require(gate.range(of: "def step_build(r):"))
        let check = try #require(gate.range(of: "\"scripts\", \"metal-toolchain\")", range: build.upperBound..<gate.endIndex))
        let compile = try #require(gate.range(of: "[\"swift\", \"build\"", range: build.upperBound..<gate.endIndex))
        #expect(check.lowerBound < compile.lowerBound)
        let between = gate[check.upperBound..<compile.lowerBound]
        #expect(between.contains("return \"infra\""))
    }

    // MARK: B-HOST-1, the device runner (HE-133)

    @Test func `B-HOST-1 the device runner's project names the package its source and the pinned trace and the gate builds it`() throws {
        let project = try Repo.read(RunnerProject.file)
        // The package by a local reference, and the two libraries the shell imports as its products.
        #expect(project.contains("isa = XCLocalSwiftPackageReference;\n\t\t\trelativePath = ../..;"))
        #expect(RunnerProject.values(of: "productName", in: project, section: "XCSwiftPackageProductDependency") == ["HearthHarness", "HearthEngine"])
        #expect(RunnerProject.count("isa = XCRemoteSwiftPackageReference", in: project) == 0)
        // One source of the app and one of its UI test (HE-158), and one resource, the trace where the tests pin
        // it: a reference, not a copy.
        let references = RunnerProject.references(in: project)
        #expect(references.map(\.path) == ["App/RunnerApp.swift", "../../Tests/HearthEngineTests/Traces/peak-wave.json", "UITests/RunnerUITests.swift"])
        #expect(RunnerProject.count("in Sources */ = {isa = PBXBuildFile;", in: project) == 2)
        #expect(RunnerProject.count("RunnerApp.swift in Sources */ = {isa = PBXBuildFile;", in: project) == 1)
        #expect(RunnerProject.count("RunnerUITests.swift in Sources */ = {isa = PBXBuildFile;", in: project) == 1)
        #expect(RunnerProject.count("in Resources */ = {isa = PBXBuildFile;", in: project) == 1)
        #expect(RunnerProject.count("peak-wave.json in Resources */ = {isa = PBXBuildFile;", in: project) == 1)
        let trace = RunnerProject.resolved(references[1].path)
        #expect(trace.path == Repo.root.appendingPathComponent("Tests/HearthEngineTests/Traces/peak-wave.json").standardizedFileURL.path)
        // Swift 6 in both configurations of both targets, on the package's own iOS floor (set once for the
        // project), the app as an application.
        #expect(RunnerProject.count("SWIFT_VERSION = 6.0;", in: project) == 4)
        #expect(RunnerProject.count("IPHONEOS_DEPLOYMENT_TARGET = 26.4;", in: project) == 2)
        #expect(try Repo.read("Package.swift").contains(".iOS(\"26.4\")"))
        #expect(project.contains("productType = \"com.apple.product-type.application\";"))
        // The shared scheme is the target's and runs the optimised build: what is measured is what ships.
        let scheme = try Repo.read(RunnerProject.folder + "/DeviceRunner.xcodeproj/xcshareddata/xcschemes/DeviceRunner.xcscheme")
        #expect(project.contains("DC0000000000000000000001 /* DeviceRunner */ = {\n\t\t\tisa = PBXNativeTarget;"))
        #expect(RunnerProject.count("BlueprintIdentifier = \"DC0000000000000000000001\"", in: scheme) == 3)
        #expect(scheme.contains("<LaunchAction\n      buildConfiguration = \"Release\""))
        // The gate's ios step builds that project and that scheme, after the package's.
        let gate = try Repo.read("scripts/gate")
        #expect(gate.contains("RUNNER = os.path.join(\"Apps\", \"DeviceRunner\", \"DeviceRunner.xcodeproj\")"))
        #expect(gate.contains("RUNNER_SCHEME = \"DeviceRunner\""))
        let start = try #require(gate.range(of: "def step_ios(r):"))
        let end = try #require(gate.range(of: "\ndef ", range: start.upperBound..<gate.endIndex))
        let step = gate[start.upperBound..<end.lowerBound]
        let package = try #require(step.range(of: "\"-scheme\", scheme, \"-destination\", \"generic/platform=iOS\""))
        let runner = try #require(step.range(of: "listing, build = runner_commands()"))
        #expect(package.lowerBound < runner.lowerBound)
        #expect(step[runner.upperBound...].contains("if not runner_listed(code, out):"))
        #expect(step[runner.upperBound...].contains("code, out = sh(build, r.log(\"ios\"), timeout=3600)"))
        // That build is for testing: the app and its UI test target (HE-158).
        #expect(gate.contains("[\"xcodebuild\", \"build-for-testing\", \"-project\", project, \"-scheme\", RUNNER_SCHEME,"))
        #expect(gate.contains("STEPS_FULL = [\"lint\", \"selftest\", \"build\", \"test\", \"trace\", \"receipt\", \"validation\", \"repeat\", \"tsan\", \"ios\","))
    }

    @Test func `B-HOST-1 every file the runner's project names exists`() throws {
        let project = try Repo.read(RunnerProject.file)
        let references = RunnerProject.references(in: project)
        #expect(references.count == 3)
        for reference in references {
            #expect(FileManager.default.fileExists(atPath: RunnerProject.resolved(reference.path).path), "\(reference.path)")
            // Each is found from the project's own folder, whatever the group it is listed in.
            #expect(["\"<group>\"", "SOURCE_ROOT"].contains(reference.tree), "\(reference.path)")
        }
        // The two file references that are no file of the checkout are the products: the app and the UI test.
        #expect(RunnerProject.count("isa = PBXFileReference;", in: project) == 5)
        #expect(RunnerProject.count("path = DeviceRunner.app; sourceTree = BUILT_PRODUCTS_DIR;", in: project) == 1)
        #expect(RunnerProject.count("path = DeviceRunnerUITests.xctest; sourceTree = BUILT_PRODUCTS_DIR;", in: project) == 1)
        // And the runner has no source the project does not build: the shell's and the UI test's.
        #expect(RunnerProject.sources() == ["App/RunnerApp.swift", "UITests/RunnerUITests.swift"])
        // A path that is not there is seen: the check is of the file, not of the text.
        #expect(!FileManager.default.fileExists(atPath: RunnerProject.resolved("App/Absent.swift").path))
    }

    @Test func `B-HOST-1 the runner's shell holds the one clock read and the sources hold none`() throws {
        // What a clock read is, is the clock lint's to say: the shell's text is linted as if it lay under Sources/.
        let shell = try Repo.read(RunnerProject.folder + "/App/RunnerApp.swift").components(separatedBy: "\n")
        let hits = try Repo.lint(fixture: "runner-shell", ["Sources/Shell/RunnerApp.swift": shell])
            .filter { $0.contains("[clock]") || $0.contains("[sleep]") }
        #expect(hits.count == 1)
        let hit = try #require(hits.first)
        #expect(hit.hasSuffix(": [clock]"))
        // It is the stopwatch handed to the run, and nothing else.
        let line = try #require(Int(hit.dropFirst("Sources/Shell/RunnerApp.swift:".count).prefix { $0.isNumber }))
        #expect(shell[line - 1].contains("stopwatch: { Dispatch" + "Time.now().uptimeNanoseconds }"))
        // A second read in the shell would be a second hit.
        let twice = try Repo.lint(fixture: "runner-shell-twice", ["Sources/Shell/RunnerApp.swift": shell + ["let t = CACurrent" + "MediaTime()"]])
        #expect(twice.filter { $0.contains("[clock]") }.count == 2)
        // The engine and the harness read none, and none is let through by a marker.
        #expect(try Repo.lintTree().filter { $0.contains("[clock]") } == [])
        let marker = "lint:allow " + "clock"
        for path in Repo.sourceFiles() where path.hasPrefix("Sources/") && path.hasSuffix(".swift") {
            #expect(try !Repo.read(path).contains(marker), "\(path)")
        }
    }

    @Test func `B-HOST-1 the UI test target tests the app in Release`() throws {
        let project = try Repo.read(RunnerProject.file)
        // A UI testing bundle of the app, built after it.
        #expect(RunnerProject.count("productType = \"com.apple.product-type.bundle.ui-testing\";", in: project) == 1)
        #expect(project.contains("DC0000000000000000000002 /* DeviceRunnerUITests */ = {\n\t\t\tisa = PBXNativeTarget;"))
        #expect(RunnerProject.count("TEST_TARGET_NAME = DeviceRunner;", in: project) == 2)
        #expect(RunnerProject.values(of: "remoteGlobalIDString", in: project, section: "PBXContainerItemProxy") == ["DC0000000000000000000001"])
        #expect(RunnerProject.values(of: "target", in: project, section: "PBXTargetDependency") == ["DC0000000000000000000001 /* DeviceRunner */"])
        // It takes no package product: it launches the app and reads its screen, nothing more.
        #expect(RunnerProject.count("packageProductDependencies", in: project) == 1)
        // The scheme builds it for testing and its Test action runs it in Release: what is measured is what ships.
        let scheme = try Repo.read(RunnerProject.folder + "/DeviceRunner.xcodeproj/xcshareddata/xcschemes/DeviceRunner.xcscheme")
        #expect(scheme.contains("<TestAction\n      buildConfiguration = \"Release\""))
        #expect(RunnerProject.count("BlueprintIdentifier = \"DC0000000000000000000002\"", in: scheme) == 2)
        #expect(RunnerProject.count("<TestableReference", in: scheme) == 1)
        #expect(RunnerProject.count("buildForTesting = \"YES\"", in: scheme) == 2)
        // Two tests: one launches the app and waits, the carrier (E-BENCH-8, HE-176) launches nothing.
        let test = try Repo.read(RunnerProject.folder + "/UITests/RunnerUITests.swift")
        #expect(RunnerProject.count("func test", in: test) == 2)
        #expect(RunnerProject.count("app.launch()", in: test) == 1)
        #expect(test.contains("waitForExistence(timeout: Self.limit - Self.silence)"))
        #expect(test.contains("static let limit: TimeInterval = 15 * 60\n"))
    }

    @Test func `B-HOST-1 the UI test makes no query between the launch and a sleep covering the run`() throws {
        let test = try Repo.read(RunnerProject.folder + "/UITests/RunnerUITests.swift")
        // The launch, then the sleep, nothing between (HE-164): XCUITest answers a query by snapshots the app
        // serves on its main thread, the frame loop's.
        #expect(RunnerProject.silentWindow(in: test))
        // The sleep covers the run's known length, the warm-up and the measured seconds of the configuration the
        // shell runs, plus a stated margin for the launch, the sheets' load and the sort pass.
        let configuration = DeviceRun.Configuration()
        #expect(test.contains("static let run: TimeInterval = \(Int(configuration.warmupSeconds)) + \(Int(configuration.displaySeconds))\n"))
        #expect(Double(Int(configuration.warmupSeconds)) == configuration.warmupSeconds)
        #expect(Double(Int(configuration.displaySeconds)) == configuration.displaySeconds)
        let margin = try #require(RunnerProject.constant("margin", in: test))
        #expect(margin >= 60)
        #expect(test.contains("static let silence = run + margin\n"))
        let limit = try #require(RunnerProject.constant("limit", in: test))
        #expect(limit == 15 * 60)
        #expect(Double(Int(configuration.warmupSeconds + configuration.displaySeconds)) + margin < limit)
        // After the sleep the first query is one snapshot; only a run not ended by then is waited for, for the
        // rest of the limit, and that run fails the measuring test: its window may have been polled.
        let sleep = try #require(test.range(of: RunnerProject.sleepCall))
        let snapshot = try #require(test.range(of: "let ended = status.exists\n"))
        let wait = try #require(test.range(of: "ended || status.waitForExistence(timeout: Self.limit - Self.silence)"))
        #expect(sleep.upperBound < snapshot.lowerBound && snapshot.upperBound < wait.lowerBound)
        #expect(test.contains("XCTAssertTrue(ended, "))
        #expect(RunnerProject.count("waitForExistence", in: test) == 1)
        #expect(RunnerProject.count(RunnerProject.sleepCall, in: test) == 1)
    }

    @Test func `B-HOST-1 control a measuring test that queries before its sleep is caught`() throws {
        let test = try Repo.read(RunnerProject.folder + "/UITests/RunnerUITests.swift")
        let launch = "app.launch()\n"
        #expect(test.contains(launch))
        let waitFirst = test.replacingOccurrences(
            of: launch, with: launch + "        _ = app.staticTexts[Self.end].waitForExistence(timeout: Self.limit)\n")
        let existsFirst = test.replacingOccurrences(of: launch, with: launch + "        _ = app.staticTexts[Self.end].exists\n")
        let queryBeforeLaunch = test.replacingOccurrences(
            of: "let app = XCUIApplication()\n", with: "let app = XCUIApplication()\n        _ = app.windows.count\n")
        let noSleep = test.replacingOccurrences(of: RunnerProject.sleepCall, with: "")
        let otherSleep = test.replacingOccurrences(of: RunnerProject.sleepCall, with: RunnerProject.sleepCall.replacingOccurrences(of: "Self.silence", with: "Self.limit"))
        let literalSleep = test.replacingOccurrences(of: RunnerProject.sleepCall, with: RunnerProject.sleepCall.replacingOccurrences(of: "Self.silence", with: "62"))
        let commented = test.replacingOccurrences(of: launch, with: launch + "        // status.waitForExistence(timeout: 1)\n")
        let noMeasuring = test.replacingOccurrences(of: "func testTheRunReachesItsEnd()", with: "func testOther()")
        for (name, text) in [
            ("wait first", waitFirst), ("exists first", existsFirst), ("query before launch", queryBeforeLaunch), ("no sleep", noSleep),
            ("sleep of the limit", otherSleep), ("sleep of a literal", literalSleep), ("a commented query", commented),
            ("no measuring test", noMeasuring),
        ] {
            #expect(text != test, "\(name)")
            #expect(!RunnerProject.silentWindow(in: text), "\(name)")
        }
        // A blank line between the launch and the sleep is no query.
        #expect(RunnerProject.silentWindow(in: test.replacingOccurrences(of: launch, with: launch + "\n")))
        // A constant that is not a number, or not there, has no value; a product is multiplied out.
        #expect(RunnerProject.constant("limit", in: "static let limit: TimeInterval = 15 * x\n") == nil)
        #expect(RunnerProject.constant("margin", in: "static let limit: TimeInterval = 15 * 60\n") == nil)
        #expect(RunnerProject.constant("limit", in: "    static let limit: TimeInterval = 2 * 3 * 5\n") == 30)
    }

    @Test func `B-HOST-1 the shell hides the status overlay from before the warm-up until onFinished`() throws {
        let shell = try Repo.read(RunnerProject.folder + "/App/RunnerApp.swift")
        #expect(RunnerProject.overlayHidden(in: shell))
        // The status is still the one element the UI test reads once the run has ended.
        #expect(RunnerProject.count("Text(", in: shell) == 1)
        #expect(shell.contains("@Published var overlay = true\n"))
    }

    @Test func `B-HOST-1 control a shell that keeps or never restores the overlay is caught`() throws {
        let shell = try Repo.read(RunnerProject.folder + "/App/RunnerApp.swift")
        let hide = "            overlay = false\n"
        let restore = "        overlay = true\n"
        let end = "        identifier = DeviceRunReport.consoleEnd\n"
        let start = "            let run = try await DeviceRun.start(\n"
        let shown = "                if model.overlay {\n"
        #expect(shell.contains(hide) && shell.contains(restore) && shell.contains(end) && shell.contains(start) && shell.contains(shown))
        let neverHidden = shell.replacingOccurrences(of: hide, with: "")
        let neverRestored = shell.replacingOccurrences(of: restore, with: "")
        let alwaysBuilt = shell.replacingOccurrences(of: shown, with: "                if true {\n")
        let hiddenEarly = shell.replacingOccurrences(of: hide, with: "").replacingOccurrences(of: start, with: hide + start)
        let hiddenOnFault = shell.replacingOccurrences(
            of: "            identifier = Self.faultIdentifier\n", with: "            identifier = Self.faultIdentifier\n" + hide)
        let restoredLate = shell.replacingOccurrences(of: restore, with: "").replacingOccurrences(of: end, with: end + restore)
        let startsHidden = shell.replacingOccurrences(of: "@Published var overlay = true\n", with: "@Published var overlay = false\n")
        let caught = "        } catch let fault as DeviceRunFault {\n"
        let hiddenAfterTheCatch = shell.replacingOccurrences(of: hide, with: "").replacingOccurrences(of: caught, with: caught + hide)
        let restoredInTheStart = shell.replacingOccurrences(of: restore, with: "").replacingOccurrences(of: hide, with: hide + "            overlay = true\n")
        let somethingElseShown = shell.replacingOccurrences(of: shown, with: shown + "                    EmptyView()\n")
        for (name, text) in [
            ("never hidden", neverHidden), ("never restored", neverRestored), ("always built", alwaysBuilt), ("hidden before the run", hiddenEarly),
            ("hidden on a fault", hiddenOnFault), ("restored after the end marker", restoredLate), ("starts hidden", startsHidden),
            ("hidden after the catch", hiddenAfterTheCatch), ("restored in the start", restoredInTheStart), ("something else shown", somethingElseShown),
        ] {
            #expect(text != shell, "\(name)")
            #expect(!RunnerProject.overlayHidden(in: text), "\(name)")
        }
    }

    @Test func `B-HOST-1 nothing in the gate reaches the network`() throws {
        // The gate's one way to the device-run script is the selftest step's --self-test, which calls nothing
        // (E-BENCH-7); it names no tool, host or file a network call or its credentials would need.
        let gate = try Repo.read("scripts/gate").lowercased()
        for word in ["curl", "http", "testingbot", "urllib", "socket", "device-run", "wget", "nscurl"] {
            #expect(!gate.contains(word), "\(word)")
        }
        // The check would see one.
        #expect(("x = sh([\"curl\", url])").lowercased().contains("curl"))
    }
}

/// The device runner's Xcode project as text (B-HOST-1): what its file references and settings say.
enum RunnerProject {
    static let folder = "Apps/DeviceRunner"
    static let file = folder + "/DeviceRunner.xcodeproj/project.pbxproj"

    static func count(_ text: String, in project: String) -> Int {
        project.components(separatedBy: text).count - 1
    }

    /// The UI test's sleep through the measured window, assembled so the sleep lint does not read this file.
    static let sleepCall = "Thread." + "sl" + "eep(forTimeInterval: Self.silence)"

    /// The lines of a text, trimmed, without the empty ones.
    static func statements(_ text: Substring) -> [String] {
        text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The measuring test is silent until its sleep (HE-164): from its first line to the sleep it makes the app
    /// and launches it, and nothing else, not even a comment (the check is of the text and errs towards a query).
    static func silentWindow(in test: String) -> Bool {
        guard let start = test.range(of: "func testTheRunReachesItsEnd() throws {"),
            let sleep = test.range(of: sleepCall, range: start.upperBound..<test.endIndex)
        else {
            return false
        }
        return statements(test[start.upperBound..<sleep.lowerBound]) == ["let app = XCUIApplication()", "app.launch()"]
    }

    /// The value of `static let <name>: TimeInterval = <number or product>` in a text.
    static func constant(_ name: String, in text: String) -> Double? {
        let key = "static let \(name): TimeInterval = "
        guard let line = text.components(separatedBy: "\n").first(where: { $0.contains(key) }),
            let value = line.range(of: key).map({ line[$0.upperBound...] })
        else {
            return nil
        }
        let factors = value.components(separatedBy: " * ").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        return factors.contains(nil) ? nil : factors.compactMap { $0 }.reduce(1, *)
    }

    /// The shell hides its status overlay for the warm-up and the measured window (HE-164): the status is built
    /// only while `overlay` holds, which starts true, is set false once in the run's start after `DeviceRun.start`
    /// returned (the warm-up begins with the first frame after it) and true once in `finished()` before the end
    /// identifier, so the UI test finds the status when it reads the end.
    static func overlayHidden(in shell: String) -> Bool {
        guard shell.contains("@Published var overlay = true\n"), let shown = shell.range(of: "if model.overlay {"),
            let text = shell.range(of: "Text(model.status)", range: shown.upperBound..<shell.endIndex),
            statements(shell[shown.upperBound..<text.lowerBound]).isEmpty
        else {
            return false
        }
        let lines = statements(shell[...])
        let hides = lines.indices.filter { lines[$0] == "overlay = false" }
        let restores = lines.indices.filter { lines[$0] == "overlay = true" }
        guard hides.count == 1, restores.count == 1, let hide = hides.first, let restore = restores.first,
            let started = lines.firstIndex(of: "let run = try await DeviceRun.start("),
            let caught = lines.firstIndex(of: "} catch let fault as DeviceRunFault {"),
            let finished = lines.firstIndex(of: "private func finished() {"),
            let end = lines.firstIndex(of: "identifier = DeviceRunReport.consoleEnd")
        else {
            return false
        }
        return started < hide && hide < caught && finished < restore && restore < end
    }

    /// The value of `key = value;` on a line, without its quotes.
    static func value(of key: String, in line: String) -> String? {
        guard let start = line.range(of: key + " = "), let end = line.range(of: ";", range: start.upperBound..<line.endIndex) else {
            return nil
        }
        return String(line[start.upperBound..<end.lowerBound])
    }

    /// Every value of `key` between the section's begin and end comments, in file order.
    static func values(of key: String, in project: String, section: String) -> [String] {
        guard let start = project.range(of: "/* Begin \(section) section */"),
            let end = project.range(of: "/* End \(section) section */", range: start.upperBound..<project.endIndex)
        else {
            return []
        }
        return project[start.upperBound..<end.lowerBound].components(separatedBy: "\n").compactMap { value(of: key, in: $0) }
    }

    /// The file references that name a file of the checkout: every one but the built product.
    static func references(in project: String) -> [(path: String, tree: String)] {
        project.components(separatedBy: "\n").compactMap { line in
            guard line.contains("isa = PBXFileReference;"), let path = value(of: "path", in: line), let tree = value(of: "sourceTree", in: line),
                tree != "BUILT_PRODUCTS_DIR"
            else {
                return nil
            }
            return (path.trimmingCharacters(in: CharacterSet(charactersIn: "\"")), tree)
        }
    }

    /// A path of the project, from the folder the project lies in.
    static func resolved(_ path: String) -> URL {
        Repo.root.appendingPathComponent(folder).appendingPathComponent(path).standardizedFileURL
    }

    /// The Swift files under the runner's folder, relative to it.
    static func sources() -> [String] {
        let base = Repo.root.appendingPathComponent(folder)
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { return [] }
        var out = [String]()
        for case let url as URL in walker where url.pathExtension == "swift" {
            out.append(String(url.standardizedFileURL.path.dropFirst(base.standardizedFileURL.path.count + 1)))
        }
        return out.sorted()
    }
}
#endif
