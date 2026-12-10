#if os(macOS)
import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// E-GOLD-11: the catalogue's tile scenes (HE-148) against their stored references, in the folder of this GPU's
/// family, and against composites computed here, which are the judges that need no reference (test rule 4).
/// The references are candidates until the owner approves them. With them, what the scenes' statements
/// (E-PROOF-4) and id maps (E-RPT-8) say of the rendered frames.
@Suite struct TileSceneGPUTests {
    static let names = ["tiles-flat", "tiles-terrace"]
    /// What a frame of each scene costs at time 0: draws with the final stage, instances and texture binds.
    /// The flat scene: sixteen grounds in one draw, the fade's target and three overlays in a second. The
    /// terrace: 36 tops and two faces per level of 40 levels, one draw.
    static let costs = [(draws: 3, instances: 20, textureBinds: 17), (draws: 2, instances: 116, textureBinds: 0)]

    static func scene(_ name: String) throws -> HarnessScene {
        try name == "tiles-flat" ? HarnessScene.tilesFlat() : HarnessScene.tilesTerrace()
    }

    static func renderer(_ scene: HarnessScene, _ restrictions: GPURestrictions = .none) async throws -> OffscreenRenderer {
        let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
        try scene.load(into: renderer)
        return renderer
    }

    static func stored(_ name: String, _ renderer: OffscreenRenderer) throws -> PixelImage {
        try EngineReference.store(deviceName: renderer.deviceName).read(name: EngineReference.tileSceneName(name))
    }

    // MARK: the composites

    /// The terrace as the test's own arithmetic sees it: per pixel the surface the view ray through its centre
    /// meets first (`ElevationGPUTests.Terrace`, the scan of E-ELEV-2), in that surface's colour written out
    /// again, over the clear colour.
    struct Scan {
        var image: PixelImage
        /// Row by row, the surface at each pixel centre; nil where the ray meets no tile.
        var surfaces: [ElevationGPUTests.Surface?]
        var tops = 0
        var cliffs = 0
        var clear = 0
        /// Pixel centres with another surface within 1/8 px: counted only when asked for.
        var unsure = 0
    }

    static func terraceComposite(levels: [[Int]] = TileSceneTests.levels, ring: Bool = false) throws -> Scan {
        let projection = try CorpusProjection.diamond2to1.grid(origin: WorldPoint(x: 208, y: 16))
        let map = ElevationGPUTests.Terrace(projection, width: 6, height: 6) { levels[$1][$0] }
        var scan = Scan(image: try PixelImage(width: 416, height: 224, filledWith: TileSceneTests.ground), surfaces: [])
        for y in 0..<224 {
            for x in 0..<416 {
                let centre = WorldPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                let here = map.surface(at: centre)
                scan.surfaces.append(here)
                if ring, !ElevationGPUTests.Terrace.around(centre).allSatisfy({ map.surface(at: $0) == here }) {
                    scan.unsure += 1
                }
                guard let here else {
                    scan.clear += 1
                    continue
                }
                if here.top {
                    scan.tops += 1
                    scan.image.set(x: x, y: y, to: RGBA8(UInt8(60 + 30 * here.i), UInt8(250 - 30 * here.j), 200))
                } else {
                    scan.cliffs += 1
                    scan.image.set(x: x, y: y, to: RGBA8(UInt8(40 + 20 * here.i), UInt8(40 + 20 * here.j), 30))
                }
            }
        }
        return scan
    }

    /// The flat scene laid out in integers: every pixel from the one numbered tile whose footprint holds it,
    /// with the fading tile mixed towards tile 16 at `progress`, the dimmed tile at half its light and the
    /// overlay composited over the tiles of `overlaid`, each in linear light. `exact` says where nothing is
    /// mixed: there the render must be these bytes, elsewhere within one step of them.
    static func flatComposite(
        progress: Float, overlaid: [LatticePoint] = [LatticePoint(i: 0, j: 0), LatticePoint(i: 3, j: 1), LatticePoint(i: 1, j: 3)]
    ) throws -> (image: PixelImage, exact: [Bool], covered: Int) {
        let kind = CorpusProjection.diamond2to1
        let pages = try (0...16).map { try SyntheticCorpus.numberedTile($0, projection: kind) }
        let overlay = RGBA8(255, 220, 60, 128).premultiplied()
        var image = try PixelImage(width: 288, height: 160, filledWith: TileSceneTests.ground)
        var exact = [Bool](repeating: true, count: 288 * 160)
        var covered = 0
        for y in 0..<160 {
            for x in 0..<288 {
                for number in 0..<16 {
                    let (i, j) = (number % 4, number / 4)
                    let (left, top) = (144 + (i - j) * 32 - 32, 16 + (i + j) * 16)
                    guard kind.covers(x: x - left, y: y - top) else { continue }
                    var color = try #require(pages[number][x - left, y - top])
                    var mixed = false
                    if number == 5 {
                        color = TileGPUTests.mixed(color, try #require(pages[16][x - left, y - top]), progress)
                        mixed = progress > 0 && progress < 1
                    }
                    if number == 10 {
                        color = TileGPUTests.shaded(color, desaturate: 0, dim: 0.5)
                        mixed = true
                    }
                    if overlaid.contains(LatticePoint(i: i, j: j)) {
                        color = overlay.composited(over: color)
                        mixed = true
                    }
                    image.set(x: x, y: y, to: color)
                    exact[y * 288 + x] = !mixed
                    covered += 1
                }
            }
        }
        return (image, exact, covered)
    }

    /// Whether `image` is the flat composite: within one step of a byte everywhere and exactly it where
    /// nothing is mixed.
    static func matches(_ image: PixelImage, _ expected: (image: PixelImage, exact: [Bool], covered: Int)) throws -> Bool {
        guard try NearExact.compare(image, expected.image, tolerance: TileGPUTests.oneStep).passed else { return false }
        for (pixel, exact) in expected.exact.enumerated() where exact {
            if image[pixel % 288, pixel / 288] != expected.image[pixel % 288, pixel / 288] { return false }
        }
        return true
    }

    /// The flat scene's frame at `time` with every overlay moved one tile along `i`, round the row's end.
    static func overlaysMoved(_ scene: HarnessScene, at time: EngineTime = .zero) -> (frame: FrameDescription, overlaid: [LatticePoint]) {
        var frame = scene.frame(time)
        let moved = HarnessScene.tilesFlatOverlaid.map { LatticePoint(i: ($0.i + 1) % 4, j: $0.j) }
        for index in frame.tiles.indices {
            frame.tiles[index].overlay = moved.contains(frame.tiles[index].at) ? .color(HarnessScene.tilesFlatOverlay) : nil
        }
        return (frame, moved)
    }

    // MARK: happy

    @Test(.requiresGPU) func `E-GOLD-11 each tile scene matches its stored reference within its budget`() async throws {
        let directory = try ReportFixtures.directory("tile-scene-golden")
        defer { try? FileManager.default.removeItem(at: directory) }
        for (name, cost) in zip(Self.names, Self.costs) {
            let scene = try Self.scene(name)
            // The reference path: the single pass on a real GPU. Only its render is ever recorded.
            let single = try await Self.renderer(scene)
            let image = try scene.render(at: .zero, with: single)
            #expect(single.counters.renderPasses == 1 && single.capabilities.passLayout == .singlePass, "\(name)")
            #expect(scene.budget.holds(single.counters), "\(name): \(single.counters)")
            #expect(single.counters.draws == cost.draws && single.counters.instances == cost.instances && single.counters.textureBinds == cost.textureBinds, "\(name): \(single.counters)")

            let store = try EngineReference.store(deviceName: single.deviceName)
            let reference: PixelImage
            switch try EngineReference.resolve(name: EngineReference.tileSceneName(name), candidate: image, in: store) {
            case .recorded(let candidate):
                Issue.record("\(candidate.file.path) was missing and is recorded as a candidate: a reference recorded in a run is not a pass of that run")
                continue
            case .stored(let stored, let file):
                reference = stored
                // Its view is there for the gallery, made from the stored bytes.
                let view = try String(contentsOf: file.view.view, encoding: .utf8)
                #expect(view.contains("\"reference_sha256\": \"\(file.sha256)\""), "\(name)")
                #expect(file.view.view == store.views.appendingPathComponent("E-GOLD-11-\(name).view.json"))
                // The file lies in the folder of this GPU's family.
                let family = try GPUFamily(deviceName: single.deviceName).name
                let path = "Tests/HearthEngineTests/References/\(family)/E-GOLD-11-\(name).png"
                #expect(file.file == Repo.root.appendingPathComponent(path))
                // A reference that changed since the branch left main is shown to the owner beside the image it
                // replaces: the base's view and the difference map are written again, on this test's tier.
                if let difference = try EngineReference.baseDifference(
                    name: EngineReference.tileSceneName(name), tier: .nearExact(.catalogue), base: Repo.bytesAtBase(path), in: store)
                {
                    let view = try String(contentsOf: difference.view.view, encoding: .utf8)
                    #expect(view.contains("\"candidate_sha256\": \"\(file.sha256)\"") && !view.contains("\"reference_sha256\": \"\(file.sha256)\""))
                    #expect(FileManager.default.fileExists(atPath: difference.diff.path))
                }
            }
            let tier = GoldenTier.nearExact(.catalogue)
            let outcome = try GoldenCheck.check(image, against: reference, tier: tier, name: EngineReference.tileSceneName(name), artifactDirectory: directory)
            #expect(outcome.passed, "\(name): \(outcome.summary)")

            // The two-pass fallback against the same file (the reference is never recorded from it).
            let fallback = try await Self.renderer(scene, .floor)
            let second = try scene.render(at: .zero, with: fallback)
            #expect(fallback.counters.renderPasses == 2 && scene.budget.holds(fallback.counters), "\(name): \(fallback.counters)")
            #expect(fallback.counters.draws == cost.draws && fallback.counters.instances == cost.instances, "\(name): \(fallback.counters)")
            let other = try GoldenCheck.check(second, against: reference, tier: tier, name: EngineReference.tileSceneName(name) + " two-pass", artifactDirectory: directory)
            #expect(other.passed, "\(name) two-pass: \(other.summary)")
        }
    }

    @Test(.requiresGPU) func `E-GOLD-11 the terrace equals the composite computed from the levels and the surface colours`() async throws {
        let scene = try HarnessScene.tilesTerrace()
        let expected = try Self.terraceComposite(ring: true)
        // At a whole-pixel origin on the 2:1 diamond no pixel centre is within 1/8 px of an edge: the scan is
        // sure of every pixel, so the composite is the whole picture.
        #expect(expected.unsure == 0 && expected.tops + expected.cliffs + expected.clear == 416 * 224)
        // The tops show most of the map's 36 half-rectangles of 64 by 32, the cliffs a part as large as a few
        // tiles, and the clear colour the rest of the target.
        #expect(expected.tops > 20_000 && expected.tops < 36 * 1024 && expected.cliffs > 4_000 && expected.clear > 40_000, "\(expected.tops) \(expected.cliffs) \(expected.clear)")
        // Every surface the scan finds is in the picture in its own colour; of the 72, the ones wholly hidden are not.
        #expect(Set(expected.surfaces.compactMap { $0 }).count > 40)
        for (restrictions, passes) in bothPassLayouts {
            let renderer = try await Self.renderer(scene, restrictions)
            let image = try scene.render(at: .zero, with: renderer)
            #expect(try matchesExactly(image, expected.image), "\(passes) passes")
            #expect(image.sha256 == expected.image.sha256)
            #expect(renderer.counters.renderPasses == passes && renderer.counters.instances == 116)
            // A whole period later it is the first picture again.
            #expect(try scene.render(at: EngineTime(seconds: 4), with: renderer) == expected.image)
            // At another time the nearest tile is dimmed, its top and its cliff, and no other pixel changed.
            let later = try scene.render(at: EngineTime(seconds: 2), with: renderer)
            var dimmed = 0, wrong = 0
            for (pixel, surface) in expected.surfaces.enumerated() {
                let changed = later[pixel % 416, pixel / 416] != expected.image[pixel % 416, pixel / 416]
                let lit = surface?.i == 5 && surface?.j == 5
                if changed != lit { wrong += 1 }
                if lit { dimmed += 1 }
            }
            #expect(wrong == 0 && dimmed > 1024, "\(passes) passes: \(wrong) of \(dimmed)")
            // A quarter less light, as E-TILE-4 shades a colour: on the top and on the cliff.
            // The middle of its top, 16 px over the middle of its ground, and of its cliff under that.
            let (top, cliff) = (TileGPUTests.shaded(RGBA8(210, 100, 200), desaturate: 0, dim: 0.25), TileGPUTests.shaded(RGBA8(140, 140, 30), desaturate: 0, dim: 0.25))
            let (seenTop, seenCliff) = (try #require(later[208, 176]), try #require(later[208, 200]))
            #expect(TileSceneTests.within(1, seenTop, top) && TileSceneTests.within(1, seenCliff, cliff), "\(passes) passes: \(seenTop) \(seenCliff)")
            #expect(top != RGBA8(210, 100, 200) && cliff != RGBA8(140, 140, 30))
            #expect(expected.image[208, 176] == RGBA8(210, 100, 200) && expected.surfaces[176 * 416 + 208] == ElevationGPUTests.Surface(i: 5, j: 5, top: true))
            #expect(expected.image[208, 200] == RGBA8(140, 140, 30) && expected.surfaces[200 * 416 + 208] == ElevationGPUTests.Surface(i: 5, j: 5, top: false))
        }
    }

    @Test(.requiresGPU) func `E-GOLD-11 the flat tile scene is the composite of its tiles`() async throws {
        let scene = try HarnessScene.tilesFlat()
        // The composite itself: sixteen footprints of 1024 pixels, and five tiles where something is mixed.
        let half = try Self.flatComposite(progress: 0.5)
        #expect(half.covered == 16 * 1024 && half.exact.filter { !$0 }.count == 5 * 1024)
        #expect(try Self.flatComposite(progress: 1).exact.filter { !$0 }.count == 4 * 1024)
        for (restrictions, passes) in bothPassLayouts {
            let renderer = try await Self.renderer(scene, restrictions)
            // Times 0, 1, 3 and 3.5: the crossfade half way, at its target, at its ground and a quarter in.
            for (seconds, progress, instances) in [(0.0, Float(0.5), 20), (1, 1, 20), (3, 0, 19), (3.5, 0.25, 20)] {
                let image = try scene.render(at: EngineTime(seconds: seconds), with: renderer)
                let expected = try Self.flatComposite(progress: progress)
                #expect(try Self.matches(image, expected), "at \(seconds) on \(passes) passes")
                #expect(renderer.counters.renderPasses == passes && renderer.counters.instances == instances && renderer.counters.draws == 3)
                // And not the composite of another progress, nor of the overlays on other tiles.
                #expect(try !Self.matches(image, try Self.flatComposite(progress: progress == 1 ? 0.5 : 1)), "at \(seconds)")
                #expect(try !Self.matches(image, try Self.flatComposite(progress: progress, overlaid: Self.overlaysMoved(scene).overlaid)), "at \(seconds)")
            }
            // Under the overlay the ground shows through: neither the plain tile nor the overlay alone.
            let image = try scene.render(at: .zero, with: renderer)
            #expect(image[142, 22] != RGBA8(160, 40, 40) && image[142, 22] != HarnessScene.tilesFlatOverlay && image[142, 22]?.a == 255)
            // The clear colour in a corner and the plain second tile in its own green.
            #expect(image[0, 0] == TileSceneTests.ground && image[150, 48] == RGBA8(40, 160, 40))
        }
    }

    // MARK: controls

    @Test(.requiresGPU) func `E-GOLD-11 control the terrace without its cliff faces does not match its reference`() async throws {
        let scene = try HarnessScene.tilesTerrace()
        let renderer = try await Self.renderer(scene)
        let reference = try Self.stored("tiles-terrace", renderer)
        var bare = scene.frame(.zero)
        bare.tiles = HarnessScene.terraceTiles(cliffs: false)
        let image = try renderer.render(bare, target: scene.target)
        // The tops alone: 36 instances, and the steps show what is behind them.
        #expect(renderer.counters.instances == 36)
        let control = try GoldenCheck.control(image, against: reference, tier: .nearExact(.catalogue), breaking: "the terrace's cliff faces left out")
        #expect(control.passed, "\(control.summary)")
        #expect(try !matchesExactly(image, try Self.terraceComposite().image))
        // The control differs from the happy case in the cliffs alone.
        let whole = try GoldenCheck.check(
            try scene.render(at: .zero, with: renderer), against: reference, tier: .nearExact(.catalogue), name: "control",
            artifactDirectory: FileManager.default.temporaryDirectory)
        #expect(whole.passed && renderer.counters.instances == 116)
    }

    @Test(.requiresGPU) func `E-GOLD-11 control the flat scene with every overlay moved one tile along i does not match its reference`() async throws {
        let scene = try HarnessScene.tilesFlat()
        let renderer = try await Self.renderer(scene)
        let reference = try Self.stored("tiles-flat", renderer)
        let moved = Self.overlaysMoved(scene)
        #expect(moved.overlaid == [LatticePoint(i: 1, j: 0), LatticePoint(i: 0, j: 1), LatticePoint(i: 2, j: 3)])
        // The same three overlays, on three tiles that should carry none: the frame differs in them alone.
        #expect(moved.frame.tiles.indices.filter { moved.frame.tiles[$0] != scene.frame(.zero).tiles[$0] } == [0, 1, 4, 7, 13, 14])
        let image = try renderer.render(moved.frame, target: scene.target)
        #expect(renderer.counters.instances == 20)
        let control = try GoldenCheck.control(image, against: reference, tier: .nearExact(.catalogue), breaking: "every overlay one tile along i")
        #expect(control.passed, "\(control.summary)")
        #expect(try Self.matches(image, try Self.flatComposite(progress: 0.5, overlaid: moved.overlaid)))
        // The control differs from the happy case in the overlays' tiles alone.
        let placed = try GoldenCheck.check(
            try scene.render(at: .zero, with: renderer), against: reference, tier: .nearExact(.catalogue), name: "control",
            artifactDirectory: FileManager.default.temporaryDirectory)
        #expect(placed.passed)
    }

    @Test(.requiresGPU) func `E-GOLD-11 control the flat scene at time 1 does not match its reference`() async throws {
        let scene = try HarnessScene.tilesFlat()
        let renderer = try await Self.renderer(scene)
        let reference = try Self.stored("tiles-flat", renderer)
        // The other values of the crossfade: at its target, at its ground, and a quarter of the way.
        for seconds in [1, 3, 0.5, 3.5] {
            let later = try scene.render(at: EngineTime(seconds: seconds), with: renderer)
            let control = try GoldenCheck.control(later, against: reference, tier: .nearExact(.catalogue), breaking: "the crossfade \(seconds) s on")
            #expect(control.passed, "at \(seconds): \(control.summary)")
        }
        // A whole period on it is the reference's picture again.
        let again = try GoldenCheck.check(
            try scene.render(at: EngineTime(seconds: 4), with: renderer), against: reference, tier: .nearExact(.catalogue), name: "control",
            artifactDirectory: FileManager.default.temporaryDirectory)
        #expect(again.passed)
        // One scene's render is not held to the other's reference: they are not of one size.
        let terrace = try Self.stored("tiles-terrace", renderer)
        #expect(throws: GoldenError.self) {
            try GoldenCheck.control(try scene.render(at: .zero, with: renderer), against: terrace, tier: .nearExact(.catalogue), breaking: "another scene")
        }
    }

    // MARK: E-PROOF-4 and E-RPT-8 on the rendered frames

    /// The report of `frame` drawn by `renderer`, with the regions `statements` name measured on its picture.
    static func observed(_ renderer: OffscreenRenderer, _ frame: FrameDescription, _ scene: HarnessScene) throws -> FrameReport {
        var (report, capture) = try ReportGPUTests.observe(renderer, frame, target: scene.target)
        for case .regionColor(let x, let y, let width, let height, _, _) in scene.intent {
            report.observed?.regions.append(try ObservedReport.region(x: x, y: y, width: width, height: height, image: capture.image))
        }
        return report
    }

    @Test(.requiresGPU) func `E-PROOF-4 a tile scene that breaks its intent fails its statements`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        let flat = try HarnessScene.tilesFlat()
        try flat.load(into: renderer)
        // As the scene is, every statement holds, and each region is the overlay over its tile's ground: half
        // the yellow and half the ground in linear light, by hand, within one step on every pixel.
        let whole = try Self.observed(renderer, flat.frame(.zero), flat)
        #expect(whole.verdicts(of: flat.intent).allSatisfy { $0.verdict == .holds })
        let byHand = [RGBA8(215, 164, 51), RGBA8(190, 193, 51), RGBA8(190, 193, 51)]
        let regions = try #require(whole.observed?.regions)
        #expect(regions.count == 3)
        for (region, wanted) in zip(regions, byHand) {
            #expect(TileSceneTests.within(1, region.min, wanted) && TileSceneTests.within(1, region.max, wanted), "\(region.x), \(region.y): \(region.min) to \(region.max)")
        }
        // With every overlay one tile along, each region shows its tile's plain ground, and its statement says so.
        let moved = try Self.observed(renderer, Self.overlaysMoved(flat).frame, flat)
        let grounds = ["#A02828FF", "#28A028FF", "#28A028FF"]
        for (index, (statement, verdict)) in moved.verdicts(of: Array(flat.intent.prefix(3))).enumerated() {
            #expect(verdict == .fails("\(statement.text): its colours run from \(grounds[index]) to \(grounds[index])"))
        }
        // The rest of the scene's intent is untouched by that: the tiles are visible and it is two draws.
        #expect(moved.verdicts(of: Array(flat.intent.dropFirst(3))).allSatisfy { $0.verdict == .holds })
        #expect(IntentStatement.draws(atMost: 1).evaluate(whole) == .fails("at most 1 scene draws: the scene costs 2"))

        // The terrace: with the tile three levels up at (4, 1) on the ground, it hides nothing of the tile behind it.
        let terrace = try HarnessScene.tilesTerrace()
        let steps = try Self.observed(renderer, terrace.frame(.zero), terrace)
        #expect(steps.verdicts(of: terrace.intent).allSatisfy { $0.verdict == .holds })
        // What the statements rest on: the nearer tile covers the whole top of the farther one or part of its cliff.
        #expect(steps.observation(id: "tile:3")?.visiblePixels == 0 && steps.observation(id: "tile:3")?.hiddenBy.first?.id == "tile:10")
        // A statement the scene does not make, because it is false: the far corner tile lies under the top of
        // (1, 1), which is two levels up and so one tile back.
        #expect(IntentStatement.visible("tile:0").evaluate(steps) == .fails("tile:0 is visible: no pixel of the id map names tile:0"))
        #expect(steps.observation(id: "tile:0")?.hiddenBy.map(\.id) == ["tile:7"])
        #expect(steps.observation(id: "tile:26")?.hiddenBy.contains { $0.id == "tile:33" && $0.pixels >= 1024 } == true)
        #expect(steps.observation(id: "tile:18")?.hiddenBy.contains { $0.id == "tile:25" && $0.pixels > 100 } == true)
        var lowered = terrace.frame(.zero)
        lowered.tiles[10].level = 0
        let flatter = try Self.observed(renderer, lowered, terrace)
        #expect(IntentStatement.inFront("tile:10", of: "tile:3").evaluate(flatter) == .fails("tile:10 is in front of tile:3: tile:10 hides no pixel of tile:3"))
        #expect(IntentStatement.visible("tile:3").evaluate(flatter) == .holds)
        #expect(IntentStatement.inFront("tile:25", of: "tile:18").evaluate(flatter) == .holds)
        #expect(IntentStatement.draws(atMost: 0).evaluate(steps) == .fails("at most 0 scene draws: the scene costs 1"))
    }

    @Test(.requiresGPU) func `E-RPT-8 a tile scene's id map names the tile each pixel shows`() async throws {
        let expected = try Self.terraceComposite()
        let footprints = try Self.flatComposite(progress: 0.5)
        for (restrictions, passes) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeCapturingRenderer(restrictions: restrictions)
            // The terrace: the tile whose top or cliff the scan finds at the pixel, by its place in the frame
            // plus one, and nothing on the clear colour. A tile drawn early and listed late is still its own.
            let terrace = try HarnessScene.tilesTerrace()
            let steps = try renderer.capture(terrace.frame(.zero), target: terrace.target)
            let owners: [Int] = expected.surfaces.map { surface in surface.map { $0.j * 6 + $0.i + 1 } ?? 0 }
            #expect(IDMap(image: steps.idImage).ids == owners, "\(passes) passes")
            #expect(renderer.counters.renderPasses == passes)
            // The flat scene: the tile whose footprint holds the pixel, under its overlay and its fade alike.
            let flat = try HarnessScene.tilesFlat()
            try flat.load(into: renderer)
            let ground = try renderer.capture(flat.frame(.zero), target: flat.target)
            let ids = IDMap(image: ground.idImage).ids
            var named = Set<Int>(), wrong = 0
            for y in 0..<160 {
                for x in 0..<288 {
                    var tile = 0
                    for number in 0..<16 where CorpusProjection.diamond2to1.covers(x: x - 112 - (number % 4 - number / 4) * 32, y: y - 16 - (number % 4 + number / 4) * 16) {
                        tile = number + 1
                    }
                    if ids[y * 288 + x] != tile { wrong += 1 }
                    named.insert(tile)
                }
            }
            #expect(wrong == 0 && named == Set(0...16), "\(passes) passes: \(wrong)")
            #expect(ids.filter { $0 != 0 }.count == footprints.covered && renderer.counters.renderPasses == passes)
        }
    }

    // MARK: without a device

    @Test func `E-GOLD-11 a tile scene's reference that is missing is recorded as a candidate and is not a pass`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("hearth-tile-scene-reference-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.removeItem(at: root)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(Self.names.map(EngineReference.tileSceneName) == ["E-GOLD-11 tiles-flat", "E-GOLD-11 tiles-terrace"])
        // A family without a folder: a typed error, and nothing is written.
        #expect(throws: GoldenError.referenceFolderMissing("Tests/HearthEngineTests/References/apple-m1")) {
            try EngineReference.store(deviceName: "Apple M1 Pro", repository: root)
        }
        #expect(!FileManager.default.fileExists(atPath: root.path))
        let folder = root.appendingPathComponent("Tests/HearthEngineTests/References/apple-m1")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = try EngineReference.store(deviceName: "Apple M1 Pro", repository: root)
        let images = [try Self.flatComposite(progress: 0.5).image, try Self.terraceComposite().image]
        for (name, image) in zip(Self.names, images) {
            // The folder holds no such file: the candidate is recorded, with its view, and said to be new.
            guard case .recorded(let candidate) = try EngineReference.resolve(name: EngineReference.tileSceneName(name), candidate: image, in: store) else {
                Issue.record("a missing reference was not recorded")
                continue
            }
            #expect(candidate.file == folder.appendingPathComponent("E-GOLD-11-\(name).png"))
            #expect([UInt8](try Data(contentsOf: candidate.file)) == PNGEncoder.encode(image))
            #expect(candidate.sha256 == ReferenceView.sha256(PNGEncoder.encode(image)))
            // No approval record: recording approves nothing.
            #expect(!ReferenceApproval.status(of: candidate.file).isApproved)
            // The next run finds it and never replaces it with a later render.
            let other = try Self.flatComposite(progress: 1).image
            #expect(try EngineReference.resolve(name: EngineReference.tileSceneName(name), candidate: other, in: store) == .stored(image, candidate))
            #expect(try store.read(name: EngineReference.tileSceneName(name)) == image && image != other)
            // New since the base: no difference to show.
            #expect(try EngineReference.baseDifference(name: EngineReference.tileSceneName(name), tier: .nearExact(.catalogue), base: nil, in: store) == nil)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["E-GOLD-11-tiles-flat.png", "E-GOLD-11-tiles-terrace.png"])
        // Evidence of a comparison is no reference's name.
        #expect(throws: GoldenError.evidenceName("E-GOLD-11-tiles-flat.actual")) {
            try EngineReference.resolve(name: "E-GOLD-11 tiles-flat.actual", candidate: images[0], in: store)
        }
    }

    @Test func `E-GOLD-11 the stored references are opaque of their scene's size and within the tier of the composite`() throws {
        let references = Repo.root.appendingPathComponent(ReferenceStore.engineFolder)
        let families = try FileManager.default.contentsOfDirectory(atPath: references.path).filter { !$0.hasPrefix(".") }.sorted()
        #expect(families.contains("apple-m1"))
        let flat = try Self.flatComposite(progress: 0.5)
        let terrace = try Self.terraceComposite()
        // The pictures of the scenes broken: the crossfade at its target, the overlays one tile along, and the
        // terrace on the levels of the map turned over.
        let scene = try HarnessScene.tilesFlat()
        let atTarget = try Self.flatComposite(progress: 1).image
        let moved = try Self.flatComposite(progress: 0.5, overlaid: Self.overlaysMoved(scene).overlaid).image
        let turned = try Self.terraceComposite(levels: (0..<6).map { j in (0..<6).map { i in TileSceneTests.levels[i][j] } }).image
        #expect(turned != terrace.image && atTarget != flat.image && moved != flat.image)
        for family in families {
            let store = ReferenceStore(repository: Repo.root, folder: "\(ReferenceStore.engineFolder)/\(family)")
            let ground = try store.read(name: EngineReference.tileSceneName("tiles-flat"))
            let steps = try store.read(name: EngineReference.tileSceneName("tiles-terrace"))
            #expect(ground.width == 288 && ground.height == 160 && ground.isOpaque, "\(family)")
            #expect(steps.width == 416 && steps.height == 224 && steps.isOpaque, "\(family)")
            #expect(ground.sha256 != steps.sha256)
            // The judges that need no GPU: each reference is its composite, within the tier it is compared on.
            #expect(try NearExact.compare(ground, flat.image, tolerance: .catalogue).passed, "\(family)")
            #expect(try NearExact.compare(steps, terrace.image, tolerance: .catalogue).passed, "\(family)")
            // And not the picture of a scene that is broken.
            #expect(try !NearExact.compare(ground, atTarget, tolerance: .catalogue).passed, "\(family)")
            #expect(try !NearExact.compare(ground, moved, tolerance: .catalogue).passed, "\(family)")
            #expect(try !NearExact.compare(steps, turned, tolerance: .catalogue).passed, "\(family)")
        }
    }
}
#endif
