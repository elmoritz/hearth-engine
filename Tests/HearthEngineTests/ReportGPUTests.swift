import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// The observed half on a real id map and a real image (E-RPT-4, -5, -6, -8), each golden row beside its
/// negative control.
@Suite struct ReportGPUTests {
    static let target = RenderTarget(width: 64, height: 48)
    static let clear = RGBA8(24, 32, 56)

    /// A capture as a report: the intended half of the frame and the observed half measured from its pixels.
    static func observe(
        _ renderer: OffscreenRenderer, _ frame: FrameDescription, target: RenderTarget = target, options: RenderOptions = RenderOptions(),
        intended other: IntendedReport? = nil
    ) throws -> (report: FrameReport, capture: FrameCapture) {
        let capture = try renderer.capture(frame, target: target, options: options)
        let intended = try other ?? IntendedReport(capture.drawList, target: target)
        let scene = FrameReport.Scene(name: "gpu", view: "main", source: .catalogue, time: 0, target: target, sha256: "0")
        let observed = try ObservedReport.measure(
            scene: scene, intended: intended, idImage: capture.idImage, image: capture.image, gpu: renderer.deviceName,
            counters: ObservedReport.Counters(capture.counters), files: ReportFixtures.files("gpu"))
        return (FrameReport(scene: scene, intended: intended, observed: observed), capture)
    }

    static func sprite(_ x: Float, _ y: Float, _ width: Float, _ height: Float, _ color: RGBA8 = .red, alpha: Float = 1) -> Sprite {
        Sprite(rect: PixelRect(x: x, y: y, width: width, height: height), layers: [SpriteLayer(fill: .color(color))], alpha: alpha)
    }

    static func frame(_ sprites: [Sprite]) -> FrameDescription {
        FrameDescription(clearColor: clear, sprites: sprites)
    }

    // MARK: E-RPT-4

    /// Every catalogue scene at each of `times`, drawn by one renderer and measured.
    static func catalogue(_ times: [Double], _ body: (HarnessScene, Double, FrameReport, FrameCapture) throws -> Void) async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        for scene in try HarnessScene.catalogue() {
            try scene.load(into: renderer)
            for time in times {
                let (report, capture) = try observe(renderer, scene.frame(EngineTime(seconds: time)), target: scene.target)
                try body(scene, time, report, capture)
            }
        }
    }

    @Test(.requiresGPU) func `E-RPT-4 the observed box of every visible sprite lies inside its intended quad`() async throws {
        var visible = 0
        try await Self.catalogue([0, 0.5, 1.3, 2.25, 7.25]) { scene, time, report, _ in
            let observed = try #require(report.observed)
            #expect(report.disagreements().isEmpty, "\(scene.name) at \(time): \(report.disagreements())")
            // Stated again here, in the test's own words: inside the quad's box rounded outward.
            for (drawable, seen) in zip(report.intended.drawables, observed.drawables) where seen.visiblePixels > 0 {
                let (box, bounds) = (try #require(seen.bounds), try #require(drawable.bounds))
                #expect(Float(box.minX) >= bounds.minX.rounded(.down) && Float(box.maxX) < bounds.maxX.rounded(.up), "\(scene.name) \(drawable.id)")
                #expect(Float(box.minY) >= bounds.minY.rounded(.down) && Float(box.maxY) < bounds.maxY.rounded(.up), "\(scene.name) \(drawable.id)")
                #expect(seen.visiblePixels <= (box.maxX - box.minX + 1) * (box.maxY - box.minY + 1))
                visible += 1
            }
        }
        #expect(visible > 150)
    }

    /// Opaque full-quad sprites, none overlapping: whole and fractional positions, mirrored, a cell, a quarter turn.
    static func opaque() -> [Sprite] {
        [
            sprite(2, 2, 10, 8), sprite(20.5, 2.25, 9.5, 7.75), sprite(40.49, 2.51, 6.02, 6.98),
            Sprite(rect: PixelRect(x: 2, y: 16, width: 12, height: 8), layers: [SpriteLayer(fill: .color(.green))], mirrorAxis: 6),
            Sprite(rect: PixelRect(x: 20, y: 16, width: 8, height: 8), layers: [SpriteLayer(fill: .texture("flat"), pose: .cell(column: 1, count: 4, row: 1, rows: 2))]),
            Sprite(
                rect: PixelRect(x: 40, y: 16, width: 12, height: 6),
                layers: [SpriteLayer(fill: .color(.blue), pose: .turned(degrees: 90, pivot: CanvasPoint(x: 6, y: 3)))]),
            Sprite(rect: PixelRect(x: 2, y: 34, width: 16, height: 8), layers: [SpriteLayer(fill: .texture("flat"))], tint: RGBA8(200, 100, 50)),
            // Turned and mirrored: its corners run the other way round.
            Sprite(
                rect: PixelRect(x: 24, y: 34, width: 12, height: 6),
                layers: [SpriteLayer(fill: .color(.white), pose: .turned(degrees: 90, pivot: CanvasPoint(x: 6, y: 3)))], mirrorAxis: 6),
        ]
    }

    @Test(.requiresGPU) func `E-RPT-1 every report drawn on the GPU validates and round-trips`() async throws {
        try await Self.catalogue([0, 0.5, 7.25]) { scene, time, report, _ in
            let bytes = try report.encoded()
            try ReportSchema.validate(bytes)
            #expect(try FrameReport(data: bytes) == report && report.observed != nil, "\(scene.name) at \(time)")
            try ReportSchema.validate(ReportSummary(report).encoded(), as: .summary)
            // What the frame cost is in it, and within the scene's budget.
            let counters = try #require(report.observed?.counters)
            #expect(counters.draws <= scene.budget.draws && counters.draws == report.intended.sceneDraws + 1, "\(scene.name)")
            #expect(counters.instances == report.intended.drawables.reduce(0) { $0 + $1.quads.count })
        }
    }

    @Test(.requiresGPU) func `E-RPT-4 opaque full-quad sprites equal their quad within 1 px`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeCapturingRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            try renderer.setTexture("flat", image: try SyntheticCorpus.flat(.white, width: 16, height: 8))
            let report = try Self.observe(renderer, Self.frame(Self.opaque())).report
            #expect(report.disagreements().isEmpty)
            for (drawable, seen) in zip(report.intended.drawables, try #require(report.observed).drawables) {
                let (box, bounds) = (try #require(seen.bounds), try #require(drawable.bounds))
                #expect(abs(Float(box.minX) - bounds.minX) <= 1 && abs(Float(box.maxX + 1) - bounds.maxX) <= 1, "\(drawable.id) \(box) \(bounds)")
                #expect(abs(Float(box.minY) - bounds.minY) <= 1 && abs(Float(box.maxY + 1) - bounds.maxY) <= 1, "\(drawable.id) \(box) \(bounds)")
                // Nothing overlaps: what is seen of each is all of it.
                #expect(seen.visiblePixels == seen.footprintPixels && seen.hidden == 0 && seen.hiddenBy.isEmpty, "\(drawable.id)")
            }
            // Whole-pixel quads are seen exactly.
            #expect(report.observed?.drawables[0].bounds == PixelBox(minX: 2, minY: 2, maxX: 11, maxY: 9))
            #expect(report.observed?.drawables[3].bounds == PixelBox(minX: 2, minY: 16, maxX: 13, maxY: 23))
            #expect(report.observed?.drawables[5].bounds == PixelBox(minX: 43, minY: 13, maxX: 48, maxY: 24))
        }
    }

    @Test(.requiresGPU) func `E-RPT-4 control a report of another frame does not agree`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        try renderer.setTexture("flat", image: try SyntheticCorpus.flat(.white, width: 16, height: 8))
        // The intended half of the frame with one sprite moved by 3 px, against what the original drew.
        var moved = Self.opaque()
        moved[1].rect.x += 3
        let other = try IntendedReport(try DrawList(frame: Self.frame(moved), target: Self.target, textures: renderer.textures), target: Self.target)
        let report = try Self.observe(renderer, Self.frame(Self.opaque()), intended: other).report
        #expect(report.disagreements() == ["sprite:1"])
        // And the same check passes on the frame's own intended half: it is the 3 px that it sees.
        #expect(try Self.observe(renderer, Self.frame(moved), intended: other).report.disagreements().isEmpty)
    }

    @Test(.requiresGPU) func `E-RPT-4 sprites at the edges of what can be seen`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        try renderer.setTexture("nothing", image: try PixelImage(width: 4, height: 4, filledWith: .clear))
        let frame = Self.frame([
            // Half off the left and the top edge; one pixel; a transparent texture; a glow alone.
            Self.sprite(-6, -4, 12, 8), Self.sprite(30, 30, 1, 1),
            Sprite(rect: PixelRect(x: 40, y: 2, width: 8, height: 8), layers: [SpriteLayer(fill: .texture("nothing"))]),
            Sprite(rect: PixelRect(x: 40, y: 20, width: 8, height: 8), layers: [SpriteLayer(fill: .color(.red), kind: .glow)]),
            // A soft-edged sprite magnified with linear sampling: what is seen stays inside its quad.
            Sprite(rect: PixelRect(x: 4.5, y: 20.5, width: 20.4, height: 20.4), layers: [SpriteLayer(fill: .region("soft-page", "all", .linear))]),
        ])
        _ = try await renderer.textures.load("soft-page", from: .bytes(try TextureFixtures.alphaPage(try TextureFixtures.square(size: 16, margin: 3, color: .red), levels: 1)))
        let report = try Self.observe(renderer, frame).report
        let observed = try #require(report.observed)
        #expect(report.disagreements().isEmpty)
        #expect(observed.drawables[0].bounds == PixelBox(minX: 0, minY: 0, maxX: 5, maxY: 3) && observed.drawables[0].visiblePixels == 24)
        #expect(observed.drawables[0].footprintPixels == 24 && report.intended.drawables[0].bounds?.minX == -6)
        #expect(observed.drawables[1].bounds == PixelBox(minX: 30, minY: 30, maxX: 30, maxY: 30) && observed.drawables[1].visiblePixels == 1)
        // Nothing of these two is seen: no box, and nothing to disagree with. The glow lit pixels and owns none.
        #expect(observed.drawables[2].visiblePixels == 0 && observed.drawables[2].bounds == nil && observed.drawables[2].footprintPixels == 64)
        #expect(observed.drawables[3].visiblePixels == 0 && observed.drawables[3].bounds == nil && observed.drawables[3].footprintPixels == 0)
        #expect(observed.drawables[4].visiblePixels > 100 && observed.drawables[4].visiblePixels < observed.drawables[4].footprintPixels)
        // A sprite covering the whole target is seen as the target.
        let whole = try Self.observe(renderer, Self.frame([Self.sprite(0, 0, 64, 48)])).report
        #expect(whole.observed?.drawables[0].bounds == PixelBox(minX: 0, minY: 0, maxX: 63, maxY: 47))
        #expect(whole.observed?.drawables[0].visiblePixels == 64 * 48 && whole.disagreements().isEmpty)
    }

    // MARK: E-RPT-5

    /// B is 16x16; A, drawn after it, is 8x8 over its corner.
    static func quarter(alpha: Float = 1) -> [Sprite] {
        [sprite(8, 8, 16, 16, .blue), sprite(16, 16, 8, 8, .red, alpha: alpha)]
    }

    @Test(.requiresGPU) func `E-RPT-5 A hides a quarter of B`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeCapturingRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let observed = try #require(try Self.observe(renderer, Self.frame(Self.quarter())).report.observed)
            let hidden = try #require(observed.drawables[0].hidden)
            #expect(abs(hidden - 0.25) <= 0.01)
            #expect(observed.drawables[0].hiddenBy == [ObservedReport.Occluder(id: "sprite:1", pixels: 64)])
            #expect(observed.drawables[0].visiblePixels == 192 && observed.drawables[0].footprintPixels == 256)
            #expect(observed.drawables[1].hidden == 0 && observed.drawables[1].hiddenBy.isEmpty && observed.drawables[1].visiblePixels == 64)
        }
    }

    @Test(.requiresGPU) func `E-RPT-5 control the id map of the frame without A reports nothing hidden`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        // The same intended half, B and A, measured against what the frame without A drew.
        let intended = try IntendedReport(try DrawList(frame: Self.frame(Self.quarter()), target: Self.target, textures: renderer.textures), target: Self.target)
        let without = try Self.observe(renderer, Self.frame([Self.quarter()[0]]), intended: intended).report
        let hidden = try #require(without.observed?.drawables[0].hidden)
        #expect(hidden == 0 && !(abs(hidden - 0.25) <= 0.01))
        #expect(without.observed?.drawables[0].hiddenBy == [] && without.observed?.drawables[1].visiblePixels == 0)
    }

    @Test(.requiresGPU) func `E-RPT-5 a fully hidden sprite reports 0 visible pixels`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        let frame = Self.frame([Self.sprite(10, 10, 6, 6, .green), Self.sprite(8, 8, 16, 16, .red)])
        let observed = try #require(try Self.observe(renderer, frame).report.observed)
        #expect(observed.drawables[0].visiblePixels == 0 && observed.drawables[0].bounds == nil && observed.drawables[0].hidden == 1)
        #expect(observed.drawables[0].hiddenBy == [ObservedReport.Occluder(id: "sprite:1", pixels: 36)])
        // What is behind does not hide what is in front of it.
        #expect(observed.drawables[1].hidden == 0 && observed.drawables[1].visiblePixels == 256)
    }

    @Test(.requiresGPU) func `E-RPT-5 two sprites hide parts of one`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        let frame = Self.frame([
            Self.sprite(0, 0, 16, 16, .blue), Self.sprite(0, 0, 2, 2), Self.sprite(4, 4, 4, 4), Self.sprite(10, 10, 2, 2),
        ])
        let observed = try #require(try Self.observe(renderer, frame).report.observed)
        // The larger first; equal counts in draw order; the parts sum to the whole.
        #expect(observed.drawables[0].hiddenBy == [
            ObservedReport.Occluder(id: "sprite:2", pixels: 16), ObservedReport.Occluder(id: "sprite:1", pixels: 4),
            ObservedReport.Occluder(id: "sprite:3", pixels: 4),
        ])
        #expect(observed.drawables[0].hidden == 24.0 / 256 && observed.drawables[0].visiblePixels == 232)
    }

    @Test(.requiresGPU) func `E-RPT-5 a half-transparent sprite in front hides and a glow does not`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        let half = try #require(try Self.observe(renderer, Self.frame(Self.quarter(alpha: 0.5))).report.observed)
        #expect(half.drawables[0].hidden == 0.25 && half.drawables[0].hiddenBy.map(\.id) == ["sprite:1"])
        var lit = Self.quarter()
        lit[1] = Sprite(rect: lit[1].rect, layers: [SpriteLayer(fill: .color(RGBA8(96, 80, 0)), kind: .glow)])
        let (glow, capture) = try Self.observe(renderer, Self.frame(lit))
        #expect(glow.observed?.drawables[0].hidden == 0 && glow.observed?.drawables[0].hiddenBy == [] && glow.observed?.drawables[1].visiblePixels == 0)
        // The glow did draw: the pixels under it are lit, and still B's.
        #expect(capture.image[18, 18] != capture.image[10, 10] && capture.image[10, 10] == .blue)
    }

    @Test(.requiresGPU) func `E-RPT-5 a sprite too faint to change the alpha byte hides nothing`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        // Over nothing but the clear colour's transparency, so the target's alpha byte is the sprite's own.
        func alone(_ alpha: Float) throws -> PixelImage {
            try renderer.render(FrameDescription(clearColor: .clear, sprites: [Self.sprite(0, 0, 2, 2, .white, alpha: alpha)]), target: RenderTarget(width: 2, height: 2))
        }
        // Alpha 0.001 is under half a step of the framebuffer; 0.002 and 1/255 are over it.
        for (alpha, owns) in [(Float(0.001), false), (0.0019, false), (0.002, true), (1.0 / 255, true), (0.0001, false)] {
            let observed = try #require(try Self.observe(renderer, Self.frame(Self.quarter(alpha: alpha))).report.observed)
            #expect(observed.drawables[0].hidden == (owns ? 0.25 : 0), "alpha \(alpha)")
            #expect(observed.drawables[1].visiblePixels == (owns ? 64 : 0), "alpha \(alpha)")
            #expect(observed.drawables[0].visiblePixels == (owns ? 192 : 256), "alpha \(alpha)")
            // The rule is the framebuffer's own: the sprite owns a pixel exactly when its alpha byte is not 0.
            #expect(((try alone(alpha))[0, 0]?.a ?? 0 > 0) == owns, "alpha \(alpha)")
        }
    }

    @Test(.requiresGPU) func `E-RPT-5 the depth scene the front building hides the rear one`() async throws {
        let report = try await ReportFixtures.catalogue("depth", time: 0, gpu: HarnessGPU.current).report
        let observed = try #require(report.observed)
        // The rear building (sprite:6, drawn first) is hidden by the one in front of it (sprite:5), not the reverse.
        let rear = try #require(report.observation(id: "sprite:6"))
        let front = try #require(report.observation(id: "sprite:5"))
        #expect(rear.hiddenBy.map(\.id).contains("sprite:5") && (rear.hidden ?? 0) > 0.2 && (rear.hidden ?? 1) < 0.6)
        #expect(!front.hiddenBy.map(\.id).contains("sprite:6"))
        #expect(observed.drawables.map(\.id) == report.intended.drawables.map(\.id))
        // The animal walks between the fence's two slices: the front slice hides part of it, it hides part of the back one.
        #expect(try #require(report.observation(id: "sprite:2")).hiddenBy.map(\.id) == ["sprite:1"])
        #expect(try #require(report.observation(id: "sprite:3")).hiddenBy.map(\.id).contains("sprite:2"))
    }

    // MARK: E-RPT-6

    @Test(.requiresGPU) func `E-RPT-6 a probe returns the framebuffer value exactly`() async throws {
        let frame = try await ReportFixtures.catalogue("overlay", time: 1, gpu: HarnessGPU.current)
        let image = try #require(frame.image)
        // The same frame from a renderer of its own: what a probe must return.
        let renderer = try await HarnessGPU.makeRenderer()
        let overlay = try HarnessScene.overlay()
        try overlay.load(into: renderer)
        let rendered = try overlay.render(at: EngineTime(seconds: 1), with: renderer)
        var rng = SplitMix64(seed: 6)
        var transparent = 0
        for _ in 0..<1000 {
            let (x, y) = (Int.random(in: 0..<256, using: &rng), Int.random(in: 0..<96, using: &rng))
            let probe = try ObservedReport.probe(x: x, y: y, image: image, idImage: frame.idImage, intended: frame.report.intended)
            #expect(probe.color == rendered[x, y] && probe.x == x && probe.y == y, "(\(x), \(y))")
            transparent += probe.id == nil ? 1 : 0
        }
        #expect(transparent > 100 && transparent < 900)
        // Through the tool, at the four corners and a few points between: one capturing renderer for the eight
        // runs, and not the one `rendered` came from.
        let capturing = try await HarnessGPU.makeCapturingRenderer()
        for (x, y) in [(0, 0), (255, 0), (0, 95), (255, 95), (130, 14), (10, 80), (84, 12)] {
            let ran = try await ReportToolTests.run(
                ["probe", "--catalogue", "overlay", "--time", "1", "--at", "\(x),\(y)"], gpu: HarnessGPU.current, renderer: capturing)
            let color = try #require(rendered[x, y])
            #expect(ReportToolTests.Ran.object(ran.result["probe"])["color"] == SceneSpelling.color(color), "(\(x), \(y))")
        }
        // In a report, with the drawable under it.
        let ran = try await ReportToolTests.run(
            ["report", "--catalogue", "overlay", "--time", "1", "--probe", "130,14", "--region", "0,0,4,4"], gpu: HarnessGPU.current,
            renderer: capturing)
        let observed = ReportToolTests.Ran.object(ReportToolTests.Ran.object(ran.result["report"])["observed"])
        #expect(ReportToolTests.Ran.array(observed["probes"]) == [FrameReportCodec.encode(ObservedReport.Probe(x: 130, y: 14, color: try #require(rendered[130, 14]), id: "quad:3"))])
        #expect(ReportToolTests.Ran.array(observed["regions"]).count == 1)
    }

    @Test(.requiresGPU) func `E-RPT-6 control the straight-alpha view of a pixel is not the framebuffer value`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        let frame = FrameDescription(clearColor: .clear, quads: [
            Quad(x: 0, y: 0, width: 2, height: 2, color: RGBA8(255, 255, 255, 128).premultiplied(), blend: .premultipliedOver),
        ])
        let capture = try renderer.capture(frame, target: RenderTarget(width: 2, height: 2))
        let probe = try ObservedReport.probe(x: 1, y: 1, image: capture.image, idImage: capture.idImage, intended: nil)
        // The readback is premultiplied; the picture a person opens is not. The probe is the readback.
        #expect(probe.color == capture.image[1, 1] && probe.color.a == 128 && probe.color.r < 200)
        #expect(probe.color != capture.image.unpremultiplied()[1, 1] && capture.image.unpremultiplied()[1, 1]?.r == 255)
    }

    @Test(.requiresGPU) func `E-RPT-6 a region reports its colours`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        let image = try #require(try await ReportFixtures.catalogue("overlay", time: 1, gpu: HarnessGPU.current, renderer: renderer).image)
        // The chart is drawn 1:1 at the origin: swatch i is the 4x4 cell at column i % 16, row i / 16.
        let (first, second) = (SyntheticCorpus.swatches[0], SyntheticCorpus.swatches[1])
        let one = try ObservedReport.region(x: 0, y: 0, width: 4, height: 4, image: image)
        #expect(one.uniform && one.min == first && one.max == first && one.pixels == 16)
        #expect(one.mean == [Double(first.r), Double(first.g), Double(first.b), Double(first.a)])
        let two = try ObservedReport.region(x: 2, y: 0, width: 4, height: 2, image: image)
        #expect(!two.uniform && two.pixels == 8 && first != second)
        #expect(two.min == RGBA8(min(first.r, second.r), min(first.g, second.g), min(first.b, second.b), min(first.a, second.a)))
        #expect(two.max == RGBA8(max(first.r, second.r), max(first.g, second.g), max(first.b, second.b), max(first.a, second.a)))
        #expect(two.mean[0] == (Double(first.r) + Double(second.r)) / 2)
        // The whole target, and through the tool.
        let whole = try ObservedReport.region(x: 0, y: 0, width: 256, height: 96, image: image)
        #expect(whole.pixels == 256 * 96 && !whole.uniform)
        let ran = try await ReportToolTests.run(
            ["probe", "--catalogue", "overlay", "--time", "1", "--region", "2,0,4,2"], gpu: HarnessGPU.current, renderer: renderer)
        #expect(ran.result["region"] == FrameReportCodec.encode(two))
    }

    @Test(.requiresGPU) func `E-RPT-6 a report holds the difference from a reference`() async throws {
        let directory = try ReportFixtures.directory("reference")
        let gpu = HarnessGPU.current
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        #expect(try await ReportToolTests.run(["render", "--catalogue", "bars", "--time", "0.5", "--out", directory.path, "--stem", "bars"], gpu: gpu, renderer: renderer).code == 0)
        let reference = directory.appendingPathComponent("bars.png").path
        // The same frame against its own picture: no difference. Half a second later the black bar has moved.
        let same = try await ReportToolTests.run(["report", "--catalogue", "bars", "--time", "0.5", "--reference", reference], gpu: gpu, renderer: renderer)
        let unchanged = ReportToolTests.Ran.object(ReportToolTests.Ran.object(ReportToolTests.Ran.object(same.result["report"])["observed"])["difference"])
        #expect(same.code == 0 && unchanged["passed"] == .bool(true) && unchanged["regions"] == .array([]) && unchanged["maximumDelta"] == .int(0))
        let later = try await ReportToolTests.run(["report", "--catalogue", "bars", "--time", "1", "--reference", reference], gpu: gpu, renderer: renderer)
        let moved = ReportToolTests.Ran.object(ReportToolTests.Ran.object(ReportToolTests.Ran.object(later.result["report"])["observed"])["difference"])
        // The bar is 4x8: where it was and where it is now, two regions of 32 pixels.
        #expect(later.code == 0 && moved["passed"] == .bool(false) && moved["pixelsOverTypical"] == .int(64))
        #expect(ReportToolTests.Ran.array(moved["regions"]).count == 2 && moved["maximumDelta"] == .int(255))
        // Evidence is not a reference, here as in diff.
        try FileManager.default.copyItem(atPath: reference, toPath: directory.appendingPathComponent("bars.actual.png").path)
        let evidence = try await ReportToolTests.run(["report", "--catalogue", "bars", "--reference", directory.appendingPathComponent("bars.actual.png").path], gpu: gpu, renderer: renderer)
        #expect(evidence.code == 2 && evidence.errorCode == "golden")
    }

    // MARK: E-RPT-8

    @Test(.requiresGPU) func `E-RPT-8 every id in the map has a report entry and the legend is complete`() async throws {
        try await Self.catalogue([0, 1.3, 7.25]) { scene, time, report, capture in
            let map = IDMap(image: capture.idImage)
            let drawables = report.intended.drawables
            let observed = try #require(report.observed)
            // Every id in the map is a drawable's.
            let ids = Set(map.ids).subtracting([0])
            #expect(ids.allSatisfy { $0 >= 1 && $0 <= drawables.count }, "\(scene.name) at \(time)")
            // The legend: ids 1...n without a gap, one per drawable, visible or not.
            #expect(drawables.map(\.mapId) == Array(1...max(drawables.count, 1)).prefix(drawables.count).map { $0 })
            #expect(Set(drawables.map(\.id)).count == drawables.count)
            // Exactly the drawables with visible pixels appear in the map.
            #expect(ids == Set(zip(drawables, observed.drawables).filter { $0.1.visiblePixels > 0 }.map(\.0.mapId)), "\(scene.name) at \(time)")
            #expect(observed.drawables.reduce(0) { $0 + $1.visiblePixels } == map.ids.filter { $0 != 0 }.count)
            #expect(!ids.isEmpty)
        }
    }

    @Test(.requiresGPU) func `E-RPT-8 control ids written one too high are caught`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        let frame = Self.frame(Self.quarter())
        #expect(try Self.observe(renderer, frame).report.observed?.drawables.map(\.visiblePixels) == [192, 64])
        // The control: every id plus 1. The map then holds an id the report has no entry for.
        var options = RenderOptions()
        options.controls.idOffset = 1
        #expect(throws: HarnessError.unknownMapID(3)) { try Self.observe(renderer, frame, options: options) }
        let high = IDMap(image: try renderer.capture(frame, target: Self.target, options: options).idImage)
        #expect(Set(high.ids) == [0, 2, 3])
    }
}
