// swift-tools-version: 6.2
import PackageDescription

// E-API-1: Swift 6 language mode and warnings as errors on every target; no dependencies.
let strict: [SwiftSetting] = [.swiftLanguageMode(.v6), .treatAllWarnings(as: .error)]
// E-DBG-4: the debug report and capture of a running host (HE-89) exist in debug builds only. The test target has it
// too: the perf step builds the tests in release, where what names the debug API must be compiled out with it.
let debugReport: [SwiftSetting] = [.define("HEARTH_DEBUG_REPORT", .when(configuration: .debug))]

let package = Package(
    name: "HearthEngine",
    platforms: [.iOS("26.4"), .macOS(.v14)],
    products: [
        .library(name: "HearthEngine", targets: ["HearthEngine"]),
        .library(name: "HearthGrid", targets: ["HearthGrid"]),
        .library(name: "HearthHarness", targets: ["HearthHarness"]),
        .library(name: "HearthHost", targets: ["HearthHost"]),
    ],
    dependencies: [],
    targets: [
        // D26, E-API-5: grid logic a simulation imports without the renderer. No dependency and no import.
        .target(name: "HearthGrid", swiftSettings: strict),
        .target(
            name: "HearthEngine", dependencies: ["HearthGrid"], resources: [.process("Shaders")],
            swiftSettings: debugReport + strict),
        // D19 amendment, E-HOST-1: the AppKit host view of a macOS shell, beside the engine. macOS only: on iOS the
        // module is empty.
        .target(name: "HearthHost", dependencies: ["HearthEngine"], swiftSettings: strict),
        .target(
            name: "HearthHarness", dependencies: ["HearthEngine"],
            // E-RPT-1: the published schema of the frame report, one file per version, each the one copy.
            resources: [
                .copy("Report/frame-report-1.schema.json"), .copy("Report/frame-report-2.schema.json"),
                .copy("Report/frame-report-3.schema.json"), .copy("Report/frame-report-4.schema.json"),
            ],
            swiftSettings: debugReport + strict),
        // D22: the headless harness as a command; `HarnessTool.run` in HearthHarness holds everything it does.
        .executableTarget(name: "hearth-harness", dependencies: ["HearthHarness"], swiftSettings: strict),
        .testTarget(
            name: "HearthEngineTests",
            dependencies: ["HearthEngine", "HearthGrid", "HearthHarness", "HearthHost", "hearth-harness"],
            // E-GOLD-10: the engine's stored references, per GPU family, are read and recorded in the checkout
            // (`ReferenceStore`), not from the bundle.
            // E-TRACE-3: the pinned mover trace and the README that names its source and hash are read in the
            // checkout too.
            exclude: ["References", "Traces"],
            // E-SER-2: a scene file of every version this build reads. E-CORPUS-3: the vendored oracle tier.
            resources: [.copy("Fixtures"), .copy("Oracle")], swiftSettings: debugReport + strict),
    ]
)
