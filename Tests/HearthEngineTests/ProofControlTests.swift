import Foundation
import HearthEngine
import HearthHarness
import Testing

/// E-PROOF-3: every golden test has a negative control. The static half is the trace's rule over the test
/// sources; the golden half is `GoldenCheck.control`, the comparison run on the feature broken, which must fail.
@Suite struct ProofControlTests {
    static let clear = RGBA8(10, 20, 30)
    static let target = RenderTarget(width: 16, height: 16)

    /// A red quad at (`x`, 9), and the image it must give.
    static func frame(x: Float) -> FrameDescription {
        FrameDescription(clearColor: clear, quads: [Quad(x: x, y: 9, width: 4, height: 2, color: .red)])
    }

    static func expected() throws -> PixelImage {
        try expectedImage(width: 16, height: 16, clear: clear) { x, y in (5..<9).contains(x) && (9..<11).contains(y) ? .red : nil }
    }

    // MARK: G

    @Test(.requiresGPU) func `E-PROOF-3 a control run with the feature broken fails the comparison and so holds`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let expected = try Self.expected()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hearth-control-\(UUID().uuidString)")
        // The golden test: the quad where it belongs.
        let golden = try GoldenCheck.check(
            try renderer.render(Self.frame(x: 5), target: Self.target), against: expected, tier: .nearExact(.exact), name: "quad",
            artifactDirectory: folder)
        #expect(golden.passed)

        // Its control: the quad one pixel off, each way. The comparison fails, so the control holds.
        for x in [Float(4), 6] {
            let broken = try renderer.render(Self.frame(x: x), target: Self.target)
            let control = try GoldenCheck.control(broken, against: expected, tier: .nearExact(.exact), breaking: "the quad drawn at x \(x)")
            #expect(control.passed, "\(control.summary)")
            #expect(control.summary.hasPrefix("control (the quad drawn at x \(x)) fails the comparison, as it must: near-exact: largest difference "))
            #expect(control.artifacts.isEmpty)
        }
    }

    @Test(.requiresGPU) func `E-PROOF-3 control a control that still matches is reported as proving nothing`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let expected = try Self.expected()
        // The "broken" render is the working one: a control that cannot fail.
        let unbroken = try renderer.render(Self.frame(x: 5), target: Self.target)
        let control = try GoldenCheck.control(unbroken, against: expected, tier: .nearExact(.exact), breaking: "nothing")
        #expect(!control.passed)
        #expect(control.summary == "control (nothing) still passes the comparison, which therefore proves nothing: "
            + "near-exact: largest difference 0/255, 0 of 256 pixels over 0/255")
        #expect(control.artifacts.isEmpty)
    }

    // MARK: unhappy

    @Test func `E-PROOF-3 a control that does not say how the feature is broken is refused`() throws {
        let image = try PixelImage(width: 2, height: 2, filledWith: .red)
        let other = try PixelImage(width: 2, height: 2, filledWith: .green)
        for how in ["", " ", "\n\t "] {
            #expect(throws: GoldenError.undeclaredControl) {
                try GoldenCheck.control(other, against: image, tier: .nearExact(.exact), breaking: how)
            }
        }
        // One word is a declaration.
        #expect(try GoldenCheck.control(other, against: image, tier: .nearExact(.exact), breaking: "green").passed)
        // What the comparison refuses, the control refuses: it is the same comparison.
        let wide = try PixelImage(width: 3, height: 2, filledWith: .red)
        #expect(throws: GoldenError.sizeMismatch(actualWidth: 3, actualHeight: 2, expectedWidth: 2, expectedHeight: 2)) {
            try GoldenCheck.control(wide, against: image, tier: .nearExact(.exact), breaking: "another size")
        }
        #expect(throws: GoldenError.self) {
            try GoldenCheck.control(other, against: image, tier: .flip(FLIPThreshold(mean: 0, percentile99: 0), pixelsPerDegree: 0), breaking: "x")
        }
    }

    // MARK: edge

    @Test func `E-PROOF-3 a control on the FLIP tier and at the exact tolerance`() throws {
        // The boundary of the near-exact tier: a difference of exactly the tolerance still matches, so a control
        // that differs by no more does not hold; one step more and it does.
        let base = try PixelImage(width: 8, height: 8, filledWith: RGBA8(100, 100, 100))
        let within = try PixelImage(width: 8, height: 8, filledWith: RGBA8(102, 100, 100))
        let beyond = try PixelImage(width: 8, height: 8, filledWith: RGBA8(103, 100, 100))
        let tier = GoldenTier.nearExact(.catalogue)
        #expect(try !GoldenCheck.control(within, against: base, tier: tier, breaking: "two steps lighter").passed)
        #expect(try GoldenCheck.control(beyond, against: base, tier: tier, breaking: "three steps lighter").passed)
        #expect(try !GoldenCheck.control(base, against: base, tier: tier, breaking: "the same image").passed)

        // The FLIP tier: the same rule on its threshold.
        let dark = try PixelImage(width: 32, height: 32, filledWith: .black)
        let light = try PixelImage(width: 32, height: 32, filledWith: .white)
        let strict = GoldenTier.flip(FLIPThreshold(mean: 0.01, percentile99: 0.05), pixelsPerDegree: 67)
        let broken = try GoldenCheck.control(light, against: dark, tier: strict, breaking: "white for black")
        #expect(broken.passed && broken.summary.hasPrefix("control (white for black) fails the comparison, as it must: FLIP: mean "))
        #expect(try !GoldenCheck.control(dark, against: dark, tier: strict, breaking: "the same image").passed)
        // A threshold nothing exceeds makes every control worthless, and the outcome says so.
        let lax = GoldenTier.flip(FLIPThreshold(mean: 1, percentile99: 1), pixelsPerDegree: 67)
        #expect(try !GoldenCheck.control(light, against: dark, tier: lax, breaking: "white for black").passed)
    }

    @Test func `E-PROOF-3 a control leaves no evidence files`() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hearth-control-\(UUID().uuidString)")
        let image = try PixelImage(width: 2, height: 2, filledWith: .red)
        let other = try PixelImage(width: 2, height: 2, filledWith: .green)
        // The comparison a control makes is `check`'s: the same verdict and the same numbers.
        let checked = try GoldenCheck.check(other, against: image, tier: .nearExact(.exact), name: "pair", artifactDirectory: folder)
        let control = try GoldenCheck.control(other, against: image, tier: .nearExact(.exact), breaking: "green for red")
        #expect(!checked.passed && control.passed)
        #expect(control.summary.hasSuffix(": " + checked.summary))
        #expect(checked.artifacts.map(\.lastPathComponent) == ["pair.actual.png", "pair.expected.png", "pair.diff.png"])
        #expect(control.artifacts.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 3)
    }

    // MARK: S

    #if os(macOS)
    /// Runs the trace on a fixture: a catalogue of `rows` (id and kind) and one test file of `tests` (function names).
    static func trace(_ name: String, rows: [(String, String)], tests: [String]) throws -> (code: Int32, output: String) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hearth-controls-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Tests"), withIntermediateDirectories: true)
        let table = ["## E. Engine suite", "", "| Id | Requirement | Kind | Pass |", "|---|---|---|---|"]
            + rows.map { "| \($0.0) | r | \($0.1) | p |" }
        try (table.joined(separator: "\n") + "\n").write(to: folder.appendingPathComponent("catalogue.md"), atomically: true, encoding: .utf8)
        let source = tests.map { "    @Test func \($0)() {}" }.joined(separator: "\n")
        try ("struct T {\n\(source)\n}\n").write(to: folder.appendingPathComponent("Tests/T.swift"), atomically: true, encoding: .utf8)
        return try Repo.script("catalogue.py", [
            "trace", "--catalogue", folder.appendingPathComponent("catalogue.md").path, "--tests", folder.appendingPathComponent("Tests").path,
        ])
    }

    static func missing(_ id: String) -> String {
        "trace: FAIL \(id) has golden tests and no negative control: no test is named '\(id) control <how the feature is broken>' (E-PROOF-3)"
    }

    @Test func `E-PROOF-3 every golden id of the suite has a test named as its control`() throws {
        let traced = try Repo.script("catalogue.py", ["trace"])
        #expect(traced.code == 0, "\(traced.output)")
        #expect(!traced.output.contains("no negative control"))
        // The gate runs this trace on every run, so the rule holds for every ticket after this one.
        let gate = try Repo.read("scripts/gate")
        #expect(gate.contains("os.path.join(ROOT, \"scripts\", \"catalogue.py\"), \"trace\","))
    }

    @Test func `E-PROOF-3 a golden id without a control test fails the trace`() throws {
        let rows = [("E-HAR-1", "G"), ("E-TEX-1", "P+G"), ("E-RPT-4", "G+R")]
        let happy = ["`E-HAR-1 a red quad reads back`", "`E-TEX-1 a page is sampled`", "`E-RPT-4 the box lies inside the quad`"]
        let without = try Self.trace("without", rows: rows, tests: happy)
        #expect(without.code == 1)
        for id in ["E-HAR-1", "E-TEX-1", "E-RPT-4"] {
            #expect(without.output.contains(Self.missing(id)))
        }
        // With a control for two of the three, the third is still named, and it alone.
        let partly = try Self.trace("partly", rows: rows, tests: happy + [
            "`E-HAR-1 negative control a quad one pixel off fails`", "`E-TEX-1 control the colour-space flag flipped fails`",
        ])
        #expect(partly.code == 1)
        #expect(partly.output.contains(Self.missing("E-RPT-4")) && !partly.output.contains(Self.missing("E-HAR-1"))
            && !partly.output.contains(Self.missing("E-TEX-1")))
        let all = try Self.trace("all", rows: rows, tests: happy + [
            "`E-HAR-1 negative control a quad one pixel off fails`", "`E-TEX-1 control the colour-space flag flipped fails`",
            "`E-RPT-4 control a report of another frame does not agree`",
        ])
        #expect(all.code == 0, "\(all.output)")
    }

    @Test func `E-PROOF-3 the control rule takes both name forms and leaves pure and untested ids alone`() throws {
        let rows = [("E-HAR-1", "G"), ("E-HAR-2", "P+S"), ("E-TEX-3", "G"), ("E-TEX-4", "G"), ("E-QUAL-7", "M"), ("E-COL-1", "G")]
        // Underscores, one control named for two ids, a pure id and a device id without one, a golden id nobody tests.
        let passing = try Self.trace("forms", rows: rows, tests: [
            "E_HAR_1_redQuad", "E_HAR_1_control_quadOnePixelOff", "`E-HAR-2 time is injected`",
            "`E-TEX-3 a region is clamped`", "`E-TEX-4 a trimmed region renders as its canvas`",
            "`E-TEX-3 and E-TEX-4 negative control without the clamp or the trim the neighbour shows`", "`E-QUAL-7 no banding`",
        ])
        #expect(passing.code == 0, "\(passing.output)")
        // The word alone, the word later in the name, and a longer word are no declaration.
        for name in ["`E-COL-1 control`", "`E-COL-1 the transfer unless a control turns it off`", "`E-COL-1 controls the encode`", "`control E-COL-1 x`"] {
            let traced = try Self.trace("undeclared", rows: rows, tests: ["`E-COL-1 a ramp`", name])
            #expect(traced.code == 1 && traced.output.contains(Self.missing("E-COL-1")), "\(name): \(traced.output)")
        }
        // No test at all: nothing to control, and nothing reported.
        let empty = try Self.trace("empty", rows: rows, tests: [])
        #expect(empty.code == 0 && !empty.output.contains("no negative control"))
    }
    #endif
}
