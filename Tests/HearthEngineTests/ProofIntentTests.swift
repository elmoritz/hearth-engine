import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// E-PROOF-4: a scene's intent as statements, each held to a frame report. A false one fails and quotes itself.
@Suite struct ProofIntentTests {
    /// Four opaque sprites: 1 lies over a corner of 0, 3 covers 2 whole, nothing touches the left edge.
    static let rects: [ReportObservedTests.Rect] = [(4, 4, 12, 12), (10, 10, 12, 12), (30, 4, 6, 6), (30, 4, 6, 6)]

    /// The report of `rects` with nothing observed.
    static func intended(_ rects: [ReportObservedTests.Rect] = rects) throws -> FrameReport {
        try ReportObservedTests.report(rects)
    }

    /// The same report with its observed half measured from a CPU-drawn id map, and the region at (`x`, 0) of
    /// 4 by 4 pixels measured on a picture whose every pixel is `low`, but for one that is `high`.
    static func observed(
        _ rects: [ReportObservedTests.Rect] = rects, regionAt x: Int = 0, low: RGBA8 = ReportFixtures.clear, high: RGBA8? = nil
    ) throws -> FrameReport {
        var report = try ReportFixtures.observed(try intended(rects))
        var picture = try PixelImage(width: report.scene.target.width, height: report.scene.target.height, filledWith: low)
        picture.set(x: x + 1, y: 2, to: high ?? low)
        report.observed?.regions.append(try ObservedReport.region(x: x, y: 0, width: 4, height: 4, image: picture))
        return report
    }

    static let clearRegion = IntentStatement.regionColor(x: 0, y: 0, width: 4, height: 4, ReportFixtures.clear, tolerance: 0)

    // MARK: happy

    @Test func `E-PROOF-4 the four statements hold on a report they are true of`() throws {
        let report = try Self.observed()
        #expect(report.intended.sceneDraws == 1)
        let statements: [IntentStatement] = [
            .inFront("sprite:1", of: "sprite:0"), .inFront("sprite:3", of: "sprite:2"), .visible("sprite:0"), .visible("sprite:3"),
            Self.clearRegion, .draws(atMost: 1), .draws(atMost: 8),
        ]
        for statement in statements {
            #expect(statement.evaluate(report) == .holds, "\(statement.text)")
        }
        let verdicts = report.verdicts(of: statements)
        #expect(verdicts.map(\.statement) == statements && verdicts.allSatisfy { $0.verdict == .holds })
        #expect(report.verdicts(of: []).isEmpty)
    }

    @Test(.requiresGPU) func `E-PROOF-4 the statements of each catalogue scene hold on its rendered report`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        let scenes = try HarnessScene.catalogue()
        for scene in scenes {
            for time in [0, 0.75, 3.3, 1999.99] {
                let frame = try await ReportFixtures.catalogue(scene.name, time: time, gpu: HarnessGPU.current, renderer: renderer)
                #expect(frame.report.observed != nil)
                for (statement, verdict) in frame.report.verdicts(of: scene.intent) {
                    #expect(verdict == .holds, "\(scene.name) at \(time): \(verdict)")
                    // The control on the same report: turned round, an in-front-of statement is false.
                    if case .inFront(let front, let back) = statement {
                        let reversed = IntentStatement.inFront(back, of: front)
                        #expect(reversed.evaluate(frame.report) == .fails("\(back) is in front of \(front): \(back) is drawn before \(front)"))
                    }
                }
                // Each region a statement names was measured with the frame.
                let regions = scene.intent.filter { if case .regionColor = $0 { true } else { false } }
                #expect(frame.report.observed?.regions.count == regions.count)
            }
        }
        // The scenes say what they show: between them, one statement of each kind at least.
        let all = scenes.flatMap(\.intent)
        #expect(all.contains { if case .inFront = $0 { true } else { false } })
        #expect(all.contains { if case .visible = $0 { true } else { false } })
        #expect(all.contains { if case .regionColor = $0 { true } else { false } })
        #expect(all.contains { if case .draws = $0 { true } else { false } })
        #expect(scenes.first { $0.name == "depth" }?.intent.count == 5 && scenes.first { $0.name == "bars" }?.intent.count == 4)
        #expect(scenes.first { $0.name == "parts" }?.intent == [])
        // The tile scenes (HE-148): three regions, sixteen tiles and the draws; three steps, three tiles and the draw.
        #expect(scenes.first { $0.name == "tiles-flat" }?.intent.count == 20 && scenes.first { $0.name == "tiles-terrace" }?.intent.count == 7)
        // Their layered twin (HE-146): the three regions, twelve uncovered ground tiles and the loose one, each
        // overlay tile visible and in front of its ground tile, and the draws.
        #expect(scenes.first { $0.name == "tiles-flat-layered" }?.intent.count == 3 + 12 + 1 + 6 + 1)
    }

    // MARK: unhappy

    @Test func `E-PROOF-4 a false statement fails and quotes itself`() throws {
        let report = try Self.observed()
        let red = IntentStatement.regionColor(x: 0, y: 0, width: 4, height: 4, .red, tolerance: 0)
        let cases: [(IntentStatement, String)] = [
            (.inFront("sprite:0", of: "sprite:1"), "sprite:0 is in front of sprite:1: sprite:0 is drawn before sprite:1"),
            (.inFront("sprite:0", of: "sprite:0"), "sprite:0 is in front of sprite:0: sprite:0 is drawn before sprite:0"),
            (.inFront("sprite:2", of: "sprite:0"), "sprite:2 is in front of sprite:0: sprite:2 hides no pixel of sprite:0"),
            (.visible("sprite:2"), "sprite:2 is visible: no pixel of the id map names sprite:2"),
            (red, "region 0,0 4x4 is #FF0000FF within 0: its colours run from #182038FF to #182038FF"),
            (.draws(atMost: 0), "at most 0 scene draws: the scene costs 1"),
        ]
        for (statement, message) in cases {
            #expect(statement.evaluate(report) == .fails(message))
            #expect(message.hasPrefix(statement.text + ": "))
        }
    }

    @Test func `E-PROOF-4 a statement about a drawable the report does not hold fails`() throws {
        for report in [try Self.observed(), try Self.intended()] {
            #expect(IntentStatement.inFront("sprite:9", of: "sprite:0").evaluate(report)
                == .fails("sprite:9 is in front of sprite:0: the report holds no drawable 'sprite:9'"))
            #expect(IntentStatement.inFront("sprite:1", of: "quad:0").evaluate(report)
                == .fails("sprite:1 is in front of quad:0: the report holds no drawable 'quad:0'"))
            #expect(IntentStatement.visible("").evaluate(report) == .fails(" is visible: the report holds no drawable ''"))
        }
    }

    // MARK: edge

    @Test func `E-PROOF-4 without an observed half visible and region colour are unevaluated and the draw order decides in front of`() throws {
        let report = try Self.intended()
        #expect(report.observed == nil)
        #expect(IntentStatement.visible("sprite:0").evaluate(report) == .unevaluated("sprite:0 is visible: the report has no observed half"))
        // Not even a sprite that would be hidden is called invisible: nothing was observed.
        #expect(IntentStatement.visible("sprite:2").evaluate(report) == .unevaluated("sprite:2 is visible: the report has no observed half"))
        #expect(Self.clearRegion.evaluate(report) == .unevaluated("region 0,0 4x4 is #182038FF within 0: the report has no observed half"))
        // The intended half says what is drawn after what, and what the scene costs.
        #expect(IntentStatement.inFront("sprite:1", of: "sprite:0").evaluate(report) == .holds)
        #expect(IntentStatement.inFront("sprite:2", of: "sprite:0").evaluate(report) == .holds)
        #expect(IntentStatement.inFront("sprite:0", of: "sprite:1").evaluate(report)
            == .fails("sprite:0 is in front of sprite:1: sprite:0 is drawn before sprite:1"))
        #expect(IntentStatement.draws(atMost: 1).evaluate(report) == .holds)
        #expect(IntentStatement.draws(atMost: 0).evaluate(report) == .fails("at most 0 scene draws: the scene costs 1"))
    }

    @Test func `E-PROOF-4 the boundaries of each statement`() throws {
        // Draws: exactly the count holds, one fewer does not; an empty frame costs none.
        let report = try Self.observed()
        #expect(IntentStatement.draws(atMost: report.intended.sceneDraws).evaluate(report) == .holds)
        #expect(IntentStatement.draws(atMost: report.intended.sceneDraws - 1).evaluate(report) != .holds)
        let empty = try Self.intended([])
        #expect(IntentStatement.draws(atMost: 0).evaluate(empty) == .holds)
        #expect(IntentStatement.draws(atMost: -1).evaluate(empty) == .fails("at most -1 scene draws: the scene costs 0"))

        // Visible and in front of: one pixel is enough, none is not.
        let sliver = try Self.observed([(30, 4, 2, 1), (31, 4, 1, 1)])
        #expect(sliver.observation(id: "sprite:0")?.visiblePixels == 1)
        #expect(IntentStatement.visible("sprite:0").evaluate(sliver) == .holds)
        #expect(IntentStatement.inFront("sprite:1", of: "sprite:0").evaluate(sliver) == .holds)
        let apart = try Self.observed([(30, 4, 1, 1), (31, 4, 1, 1)])
        #expect(IntentStatement.inFront("sprite:1", of: "sprite:0").evaluate(apart)
            == .fails("sprite:1 is in front of sprite:0: sprite:1 hides no pixel of sprite:0"))
        let covered = try Self.observed([(30, 4, 1, 1), (30, 4, 1, 1)])
        #expect(IntentStatement.visible("sprite:0").evaluate(covered) != .holds)

        // Region colour: every pixel within the tolerance on every channel, the least and the greatest alike.
        for channel in 0..<4 {
            func color(_ value: UInt8) -> RGBA8 {
                var parts: [UInt8] = [50, 60, 70, 80]
                parts[channel] = value
                return RGBA8(parts[0], parts[1], parts[2], parts[3])
            }
            let spread = try Self.observed(low: color(100), high: color(104))
            func verdict(_ wanted: UInt8, _ tolerance: Int) -> IntentStatement.Verdict {
                IntentStatement.regionColor(x: 0, y: 0, width: 4, height: 4, color(wanted), tolerance: tolerance).evaluate(spread)
            }
            #expect(verdict(102, 2) == .holds)
            #expect(verdict(102, 1) != .holds)
            #expect(verdict(100, 4) == .holds && verdict(104, 4) == .holds)
            #expect(verdict(100, 3) != .holds && verdict(104, 3) != .holds)
            #expect(verdict(101, 3) == .holds && verdict(101, 2) != .holds)
        }
        // The extremes of a byte do not wrap.
        let black = try Self.observed(low: .black)
        #expect(IntentStatement.regionColor(x: 0, y: 0, width: 4, height: 4, .white, tolerance: 254).evaluate(black) != .holds)
        #expect(IntentStatement.regionColor(x: 0, y: 0, width: 4, height: 4, .white, tolerance: 255).evaluate(black) == .holds)
    }

    @Test func `E-PROOF-4 a region that was not measured is unevaluated`() throws {
        // The report measured the region at 0,0 and no other: a statement about another rectangle is not borne out.
        let report = try Self.observed()
        for (x, y, width, height) in [(1, 0, 4, 4), (0, 1, 4, 4), (0, 0, 5, 4), (0, 0, 4, 3)] {
            let statement = IntentStatement.regionColor(x: x, y: y, width: width, height: height, ReportFixtures.clear, tolerance: 0)
            #expect(statement.evaluate(report) == .unevaluated("\(statement.text): the report measured no such region"))
        }
        // The first region of that rectangle is the one read.
        #expect(Self.clearRegion.evaluate(report) == .holds)
        // A region the target cuts is measured clipped, so the statement about the whole rectangle stays open.
        let cut = try Self.observed(regionAt: 46)
        #expect(cut.observed?.regions.last?.width == 2)
        #expect(IntentStatement.regionColor(x: 46, y: 0, width: 4, height: 4, ReportFixtures.clear, tolerance: 0).evaluate(cut)
            == .unevaluated("region 46,0 4x4 is #182038FF within 0: the report measured no such region"))
    }

    @Test(.requiresGPU) func `E-PROOF-4 a statement whose region leaves the target fails the render`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        var loaded = try HarnessTool.scene(try ToolArguments(["report", "--catalogue", "bars"]))
        #expect(loaded.intent == HarnessScene.bars.intent)
        loaded.intent = [.regionColor(x: 64, y: 0, width: 4, height: 4, .red, tolerance: 0)]
        let device = HarnessTool.Device(gpu: HarnessGPU.current, renderer: renderer)
        await #expect(throws: HarnessError.outsideTarget("region (64, 0, 4, 4)")) {
            try await HarnessTool.frame(loaded, device, needsGPU: true, stem: "bars")
        }
        // Statements that name no region measure none.
        loaded.intent = [.visible("quad:0"), .draws(atMost: 1)]
        #expect(try await HarnessTool.frame(loaded, device, needsGPU: true, stem: "bars").report.observed?.regions == [])
    }

    @Test func `E-PROOF-4 each statement reads as a sentence`() {
        #expect(IntentStatement.inFront("sprite:5", of: "sprite:6").text == "sprite:5 is in front of sprite:6")
        #expect(IntentStatement.visible("quad:0").text == "quad:0 is visible")
        #expect(IntentStatement.regionColor(x: 32, y: 0, width: 16, height: 12, .blue, tolerance: 0).text
            == "region 32,0 16x12 is #0000FFFF within 0")
        #expect(IntentStatement.regionColor(x: -1, y: 2, width: 3, height: 4, RGBA8(1, 35, 171, 9), tolerance: 12).text
            == "region -1,2 3x4 is #0123AB09 within 12")
        #expect(IntentStatement.draws(atMost: 3).text == "at most 3 scene draws")
        #expect(IntentStatement.spelled(RGBA8(255, 16, 15, 0)) == "#FF100F00")
    }
}
