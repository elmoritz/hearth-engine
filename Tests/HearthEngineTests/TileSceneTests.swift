import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// The catalogue's tile scenes (HE-148) without a device: what `tiles-flat` and `tiles-terrace` hold, how their
/// animated values follow the injected time, what their frame reports list and what their statements say.
/// Their pixels are `TileSceneGPUTests`'.
@Suite struct TileSceneTests {
    /// The terrace's levels, written out again: `levels[j][i]`.
    static let levels: [[Int]] = [
        [0, 0, 1, 1, 3, 0],
        [0, 2, 2, 1, 3, 0],
        [1, 2, 0, 0, 0, 1],
        [3, 3, 0, 2, 1, 1],
        [0, 3, 1, 2, 0, 0],
        [1, 0, 0, 3, 2, 1],
    ]

    static let ground = RGBA8(24, 32, 56)
    /// The outline's box of a tile of the 2:1 diamond, relative to its lattice point.
    static let box = PixelRect(x: -32, y: 0, width: 64, height: 32)

    /// Whether every channel of `a`, its alpha too, is within `steps` of `b`'s.
    static func within(_ steps: Int, _ a: RGBA8, _ b: RGBA8) -> Bool {
        zip([a.r, a.g, a.b, a.a], [b.r, b.g, b.b, b.a]).allSatisfy { abs(Int($0) - Int($1)) <= steps }
    }

    static func library(_ scene: HarnessScene) throws -> TextureLibrary {
        let library = TextureLibrary.described()
        for entry in scene.textures {
            try library.install(entry.textureID, image: entry.image)
        }
        return library
    }

    /// The intended report of `scene` at `seconds`, with no device.
    static func report(_ scene: HarnessScene, at seconds: Double = 0) throws -> FrameReport {
        try ReportFixtures.report(scene.frame(EngineTime(seconds: seconds)), target: scene.target, try library(scene))
    }

    /// A time on a grid of 64ths of a second, so that a time some whole seconds later is exact too.
    static func time(_ random: inout SplitMix64) -> Double {
        Double(Int.random(in: -86_400 * 64...2_592_000 * 64, using: &random)) / 64
    }

    // MARK: E-GOLD-11, the scenes' data

    @Test func `E-GOLD-11 the tile scenes hold tiles only on the 2 to 1 diamond and fit their targets`() throws {
        let flat = try HarnessScene.tilesFlat()
        #expect(flat.name == "tiles-flat" && flat.target == RenderTarget(width: 288, height: 160))
        #expect(flat.budget == HarnessScene.Budget(draws: 3, textureBinds: 17, pipelineBinds: 3))
        let frame = flat.frame(.zero)
        #expect(frame.quads.isEmpty && frame.sprites.isEmpty && frame.bars.isEmpty && frame.tileLayers.isEmpty && frame.overlayLayers.isEmpty)
        #expect(frame.camera == nil && frame.clearColor == Self.ground)
        #expect(frame.projection == (try CorpusProjection.diamond2to1.grid(origin: WorldPoint(x: 144, y: 16))))
        // Sixteen tiles row by row, each on the ground with the page of its number.
        #expect(frame.tiles.map(\.at) == (0..<16).map { LatticePoint(i: $0 % 4, j: $0 / 4) })
        for (number, tile) in frame.tiles.enumerated() {
            #expect(tile.fill == .texture(TextureID("tiles/flat/\(number)")) && tile.level == 0 && tile.cliff == nil && tile.desaturate == 0)
        }
        // Seventeen pages: the sixteen numbers and the one the fading tile is on its way to, in another colour.
        #expect(flat.textures.map(\.name) == (0...16).map { "tiles/flat/\($0)" })
        for (number, entry) in flat.textures.enumerated() {
            #expect(entry.image == (try SyntheticCorpus.numberedTile(number, projection: .diamond2to1)))
        }
        #expect(flat.textures[16].image[20, 16] == RGBA8(160, 40, 160) && flat.textures[5].image[20, 16] == RGBA8(40, 160, 160))
        // The overlay on three tiles, no two of which touch, not even at a corner.
        let overlaid = frame.tiles.indices.filter { frame.tiles[$0].overlay != nil }
        #expect(overlaid == [0, 7, 13])
        #expect(HarnessScene.tilesFlatOverlaid == [LatticePoint(i: 0, j: 0), LatticePoint(i: 3, j: 1), LatticePoint(i: 1, j: 3)])
        #expect(HarnessScene.tilesFlatOverlay == RGBA8(255, 220, 60, 128).premultiplied() && HarnessScene.tilesFlatOverlay.a == 128)
        #expect(overlaid.allSatisfy { frame.tiles[$0].overlay == .color(HarnessScene.tilesFlatOverlay) })
        for a in HarnessScene.tilesFlatOverlaid {
            for b in HarnessScene.tilesFlatOverlaid where a != b {
                #expect(max(abs(a.i - b.i), abs(a.j - b.j)) >= 2, "\(a) \(b)")
            }
        }
        // One tile in a crossfade, half way at time 0, and one dimmed by a half: neither carries the overlay.
        #expect(frame.tiles.indices.filter { frame.tiles[$0].crossfade != nil } == [5])
        #expect(frame.tiles[5].crossfade == Tile.Crossfade(to: .texture("tiles/flat/16"), progress: 0.5))
        #expect(frame.tiles.indices.filter { frame.tiles[$0].dim != 0 } == [10] && frame.tiles[10].dim == 0.5)
        #expect(HarnessScene.tilesFlatFading == LatticePoint(i: 1, j: 1) && HarnessScene.tilesFlatDimmed == LatticePoint(i: 2, j: 2))

        let terrace = try HarnessScene.tilesTerrace()
        #expect(terrace.name == "tiles-terrace" && terrace.target == RenderTarget(width: 416, height: 224) && terrace.textures.isEmpty)
        #expect(terrace.budget == HarnessScene.Budget(draws: 2, textureBinds: 0, pipelineBinds: 2))
        let steps = terrace.frame(.zero)
        #expect(steps.quads.isEmpty && steps.sprites.isEmpty && steps.bars.isEmpty && steps.tileLayers.isEmpty && steps.overlayLayers.isEmpty)
        #expect(steps.camera == nil && steps.clearColor == Self.ground)
        #expect(steps.projection == (try CorpusProjection.diamond2to1.grid(origin: WorldPoint(x: 208, y: 16))))
        // The map and its colours, written out again: 36 tiles row by row, each top and each cliff its own.
        #expect(HarnessScene.terraceLevels == Self.levels)
        #expect(steps.tiles.count == 36)
        var colours = Set<RGBA8>()
        for (number, tile) in steps.tiles.enumerated() {
            let (i, j) = (number % 6, number / 6)
            let top = RGBA8(UInt8(60 + 30 * i), UInt8(250 - 30 * j), 200)
            let cliff = RGBA8(UInt8(40 + 20 * i), UInt8(40 + 20 * j), 30)
            #expect(tile == Tile(at: LatticePoint(i: i, j: j), fill: .color(top), level: Self.levels[j][i], cliff: .color(cliff)), "\(i), \(j)")
            // A raised tile stays under the top edge of the target: no higher than it is far.
            #expect(tile.level <= i + j, "\(i), \(j)")
            colours.formUnion([top, cliff])
        }
        #expect(colours.count == 72 && !colours.contains(Self.ground) && colours.allSatisfy { $0.a == 255 })
        #expect(Set(Self.levels.flatMap { $0 }) == [0, 1, 2, 3] && Self.levels.flatMap { $0 }.reduce(0, +) == 40)
        // Without its cliffs it is the same tiles with no cliff: the controls' map.
        let bare = HarnessScene.terraceTiles(cliffs: false)
        #expect(bare.allSatisfy { $0.cliff == nil } && bare.map(\.level) == steps.tiles.map(\.level) && bare.map(\.fill) == steps.tiles.map(\.fill))
        #expect(HarnessScene.terraceTiles() == steps.tiles)
        // The colours of a point outside the map wrap: no trap at any `Int`.
        #expect(HarnessScene.terraceTopColor(7, 9) == RGBA8(14, 236, 200) && HarnessScene.terraceCliffColor(11, 12) == RGBA8(4, 24, 30))
        #expect(HarnessScene.terraceTopColor(.max, .min).b == 200 && HarnessScene.terraceCliffColor(.min, .max).b == 30)

        // Both lie inside their targets, 16 pixels in from every edge, at any time; nothing is culled.
        for scene in [flat, terrace] {
            for seconds in [0, 0.5, 1, 3, 3.9] {
                let drawables = try Self.report(scene, at: seconds).intended.drawables
                #expect(drawables.allSatisfy { !$0.culled })
                let bounds = drawables.compactMap(\.bounds)
                #expect(bounds.count == drawables.count)
                #expect(bounds.map(\.minX).min() == 16 && bounds.map(\.minY).min() == 16, "\(scene.name)")
                #expect(bounds.map(\.maxX).max() == Float(scene.target.width - 16) && bounds.map(\.maxY).max() == Float(scene.target.height - 16), "\(scene.name)")
            }
        }
    }

    // MARK: E-HAR-2

    @Test func `E-HAR-2 the tile scenes' animated values are functions of the injected time`() throws {
        func progress(_ seconds: Double) -> Float { HarnessScene.tilesFlatProgress(at: EngineTime(seconds: seconds)) }
        func dim(_ seconds: Double) -> Float { HarnessScene.terraceDim(at: EngineTime(seconds: seconds)) }
        // The crossfade: half way at 0, at its target at 1, half way back at 2, at its own ground at 3.
        #expect([0, 1, 2, 3, 4].map(progress) == [0.5, 1, 0.5, 0, 0.5])
        #expect([0.5, 1.5, 2.5, 3.5, 0.25, 2.75].map(progress) == [0.75, 0.75, 0.25, 0.25, 0.625, 0.125])
        // Before time 0, thirty days on, and at times without a phase, which are time 0.
        #expect(progress(-3) == 1 && progress(-1) == 0 && progress(-0.5) == 0.25 && progress(2_592_000) == 0.5 && progress(2_592_001) == 1)
        #expect([Double.nan, .infinity, -.infinity].map(progress) == [0.5, 0.5, 0.5])
        // The terrace's light: nothing at 0, an eighth more each second, never a half.
        #expect([0, 1, 2, 3, 4, 0.5].map(dim) == [0, 0.125, 0.25, 0.375, 0, 0.0625])
        #expect(dim(-3) == 0.125 && dim(2_592_000) == 0 && dim(3.999) < 0.5 && dim(3.999) > 0.499)
        #expect([Double.nan, .infinity, -.infinity].map(dim) == [0, 0, 0])

        var random = SplitMix64(seed: 0x4845_0148)
        let flat = try HarnessScene.tilesFlat()
        let terrace = try HarnessScene.tilesTerrace()
        let (flatStart, terraceStart) = (flat.frame(.zero), terrace.frame(.zero))
        var values = Set<Float>()
        for _ in 0..<1000 {
            let seconds = Self.time(&random)
            let (now, light) = (progress(seconds), dim(seconds))
            #expect(now >= 0 && now <= 1 && light >= 0 && light < 0.5, "\(seconds)")
            // A period on it is the same value; half a period on the crossfade is as far from the other end.
            #expect(progress(seconds + 4) == now && dim(seconds + 4) == light, "\(seconds)")
            #expect(progress(seconds + 2) == 1 - now, "\(seconds)")
            // A second on the light is an eighth more, or back at the start of its rise.
            #expect(dim(seconds + 1) == light + 0.125 || dim(seconds + 1) == light - 0.375, "\(seconds)")
            values.insert(now)
            // The frames hold these values, on the fading tile and on the lit one, and differ in nothing else.
            var fading = flat.frame(EngineTime(seconds: seconds))
            #expect(fading.tiles[5].crossfade?.progress == now)
            fading.tiles[5].crossfade?.progress = 0.5
            #expect(fading == flatStart)
            var lit = terrace.frame(EngineTime(seconds: seconds))
            #expect(lit.tiles[35].dim == light)
            lit.tiles[35].dim = 0
            #expect(lit == terraceStart)
        }
        // 256 phases on this grid of times, and the wave takes each of its values twice: 129 values at most.
        #expect(values.count > 100 && values.count <= 129)
        #expect(HarnessScene.terraceLit == LatticePoint(i: 5, j: 5) && terraceStart.tiles.allSatisfy { $0.dim == 0 && $0.desaturate == 0 })
    }

    // MARK: E-RPT-3

    // The name holds no angle bracket: the results file of the test run is XML and does not escape one.
    @Test func `E-RPT-3 with a nil device the tile scenes list their tiles by index in the order given`() async throws {
        // The flat scene: sixteen tiles, each on its lattice point on the ground, its rectangle the outline's box.
        let flat = try await ReportFixtures.catalogue("tiles-flat", time: 0)
        #expect(flat.image == nil && flat.idImage == nil && flat.report.observed == nil)
        var drawables = flat.report.intended.drawables
        #expect(drawables.map(\.id) == (0..<16).map { "tile:\($0)" } && drawables.map(\.mapId) == Array(1...16))
        var points: [GridPoint?] = (0..<16).map { number in GridPoint(i: Double(number % 4), j: Double(number / 4)) }
        #expect(drawables.map(\.grid) == points)
        #expect(drawables.allSatisfy { $0.rect == Self.box && $0.order == nil && $0.sortBox == nil })
        #expect(drawables.allSatisfy { $0.tint == .white && $0.alpha == 1 && !$0.culled })
        // The grounds are the first sixteen draws, in the order given, each the whole of its page, opaque.
        for (number, drawable) in drawables.enumerated() {
            let draw = try #require(drawable.layers[0].draw)
            #expect(draw.index == number && draw.batch == 0 && draw.blend == .opaque && draw.color == nil)
            #expect(draw.texture == IntendedReport.Texture(name: "tiles/flat/\(number)", x: 0, y: 0, width: 64, height: 32, pageWidth: 64, pageHeight: 32))
            #expect(drawable.layers[0].fill == .texture(TextureID("tiles/flat/\(number)")) && drawable.layers[0].intensity == 1)
            // Where the tile lies: its outline's box from its lattice point.
            let x = Float(144 + (number % 4 - number / 4) * 32)
            let y = Float(16 + (number % 4 + number / 4) * 16)
            let corners: Set<[Float]> = [[x, y], [x + 32, y + 16], [x - 32, y + 16], [x, y + 32]]
            let drawn = Set(draw.quad.map { point -> [Float] in [point.x, point.y] })
            #expect(drawn == corners, "tile \(number)")
        }
        // A tile's layers: the ground, then the crossfade target at its progress, then the overlay.
        #expect(drawables.map(\.layers.count) == [2, 1, 1, 1, 1, 2, 1, 2, 1, 1, 1, 1, 1, 2, 1, 1])
        let target = drawables[5].layers[1]
        #expect(target.fill == .texture("tiles/flat/16") && target.intensity == 0.5 && target.kind == .surface && target.reason == nil)
        #expect(target.draw?.texture?.name == "tiles/flat/16" && target.draw?.blend == .premultipliedOver && target.draw?.batch == 1)
        #expect(target.draw?.quad == drawables[5].layers[0].draw?.quad)
        for number in [0, 7, 13] {
            let overlay = drawables[number].layers[1]
            #expect(overlay.fill == .color(HarnessScene.tilesFlatOverlay) && overlay.intensity == 1 && overlay.draw?.texture == nil)
            #expect(overlay.draw?.color == HarnessScene.tilesFlatOverlay && overlay.draw?.blend == .premultipliedOver && overlay.draw?.batch == 1)
            #expect(overlay.draw?.quad == drawables[number].layers[0].draw?.quad)
        }
        // What is blended follows every ground, tile by tile: draws 16 to 19.
        let blended: [Int?] = [0, 5, 7, 13].map { number in drawables[number].layers[1].draw?.index }
        #expect(blended == [16, 17, 18, 19])
        // The dim is said as the mode it shades the tile's layers with.
        var modes = [Sprite.FillMode](repeating: .plain, count: 16)
        modes[10] = .desaturated(amount: 0, dim: 0.5)
        #expect(drawables.map(\.mode) == modes)
        // Sixteen pages in one opaque draw, and the fade's target with the overlays in a second.
        let batches = flat.report.intended.batches
        #expect(batches.count == 2 && flat.report.intended.sceneDraws == 2)
        #expect(batches[0].first == 0 && batches[0].count == 16 && batches[0].blend == .opaque && batches[0].textured)
        #expect(batches[0].textures == (0..<16).map { "tiles/flat/\($0)" })
        #expect(batches[1].first == 16 && batches[1].count == 4 && batches[1].blend == .premultipliedOver && batches[1].textures == ["tiles/flat/16"])

        // The terrace: 36 tiles listed in the order given, whatever order they are drawn in, each at its level.
        let terrace = try await ReportFixtures.catalogue("tiles-terrace", time: 0)
        #expect(terrace.report.observed == nil)
        drawables = terrace.report.intended.drawables
        #expect(drawables.map(\.id) == (0..<36).map { "tile:\($0)" } && drawables.map(\.mapId) == Array(1...36))
        points = (0..<36).map { number in
            GridPoint(i: Double(number % 6), j: Double(number / 6), h: Double(Self.levels[number / 6][number % 6]))
        }
        #expect(drawables.map(\.grid) == points)
        #expect(drawables.allSatisfy { $0.rect == Self.box && $0.mode == .plain && $0.sortBox == nil && !$0.culled })
        var firsts = [(depth: Int, draw: Int)]()
        for (number, drawable) in drawables.enumerated() {
            let (i, j) = (number % 6, number / 6)
            let level = Self.levels[j][i]
            // The top, then two faces of the cliff per level: the two edges of a diamond that face the viewer.
            #expect(drawable.layers.count == 1 + 2 * level, "\(i), \(j)")
            let top = RGBA8(UInt8(60 + 30 * i), UInt8(250 - 30 * j), 200)
            let cliff = RGBA8(UInt8(40 + 20 * i), UInt8(40 + 20 * j), 30)
            let fills: [Quad.Fill] = [.color(top)] + [Quad.Fill](repeating: .color(cliff), count: 2 * level)
            let colors: [RGBA8?] = [top] + [RGBA8?](repeating: cliff, count: 2 * level)
            #expect(drawable.layers.map(\.fill) == fills)
            #expect(drawable.layers.map { $0.draw?.color } == colors)
            let indices = drawable.layers.compactMap { $0.draw?.index }
            // A tile's top and faces are drawn together, one after the other.
            let first = try #require(indices.first)
            #expect(indices == Array(first...first + 2 * level))
            #expect(drawable.layers.allSatisfy { $0.draw?.blend == .opaque && $0.draw?.batch == 0 && $0.draw?.texture == nil })
            firsts.append((i + j, first))
        }
        // Drawn far to near: by the depth of the lattice point, ties in the order given. Not the order given.
        let drawn = firsts.indices.sorted { firsts[$0].draw < firsts[$1].draw }
        let farToNear = firsts.indices.sorted { a, b in
            firsts[a].depth != firsts[b].depth ? firsts[a].depth < firsts[b].depth : a < b
        }
        #expect(drawn == farToNear)
        #expect(drawn != Array(0..<36) && drawn.first == 0 && drawn.last == 35 && drawn[1] == 1 && drawn[2] == 6)
        // Tile (4, 1), three levels up: from its top's far corner 48 px over the ground to its ground's near corner.
        #expect(drawables[10].bounds == IntendedReport.Bounds(minX: 272, minY: 48, maxX: 336, maxY: 128))
        #expect(drawables[0].bounds == IntendedReport.Bounds(minX: 176, minY: 16, maxX: 240, maxY: 48))
        // 36 tops and 80 faces, all colours: one opaque draw.
        #expect(terrace.report.intended.batches == [IntendedReport.Batch(first: 0, count: 116, blend: .opaque, textured: false, textures: [])])
        // At another time the lit tile says its dim, and nothing else changed.
        let later = try await ReportFixtures.catalogue("tiles-terrace", time: 2).report.intended
        #expect(later.drawables[35].mode == .desaturated(amount: 0, dim: 0.25))
        var undone = later
        undone.drawables[35].mode = .plain
        #expect(undone == terrace.report.intended)
    }

    @Test func `E-RPT-3 a tile scene without its projection has no report`() throws {
        for scene in [try HarnessScene.tilesFlat(), try HarnessScene.tilesTerrace()] {
            let library = try Self.library(scene)
            let frame = scene.frame(.zero)
            #expect(throws: Never.self) { try ReportFixtures.report(frame, target: scene.target, library) }
            var bare = frame
            bare.projection = nil
            #expect(throws: EngineError.invalidTile(index: 0, .withoutProjection), "\(scene.name)") {
                try ReportFixtures.report(bare, target: scene.target, library)
            }
        }
    }

    @Test func `E-RPT-3 a tile scene's crossfade target is listed at every progress and drawn where it shows`() async throws {
        // Time 3: progress 0. The target is listed, faded, and leaves no draw; the overlays are the second draw.
        let gone = try await ReportFixtures.catalogue("tiles-flat", time: 3).report.intended
        #expect(gone.drawables[5].layers.count == 2 && gone.drawables[5].layers[1].intensity == 0)
        #expect(gone.drawables[5].layers[1].reason == .faded && gone.drawables[5].layers[1].draw == nil)
        #expect(gone.drawables[5].layers[1].fill == .texture("tiles/flat/16"))
        #expect(gone.batches.count == 2 && gone.batches[1].count == 3 && gone.batches[1].textures == [] && gone.batches[0].count == 16)
        // Times 0.5 and 1: progress 0.75 and 1. Drawn over its ground, which is still the first draw's.
        for (seconds, progress) in [(0.5, Float(0.75)), (1, 1), (2, 0.5), (3.5, 0.25)] {
            let shown = try await ReportFixtures.catalogue("tiles-flat", time: seconds).report.intended
            #expect(shown.drawables[5].layers[1].intensity == progress && shown.drawables[5].layers[1].reason == nil, "\(seconds)")
            #expect(shown.drawables[5].layers[1].draw?.index == 17 && shown.drawables[5].layers[0].draw?.index == 5, "\(seconds)")
            #expect(shown.batches.count == 2 && shown.batches[1].count == 4 && shown.batches[1].textures == ["tiles/flat/16"], "\(seconds)")
        }
    }

    // MARK: E-PROOF-4

    @Test func `E-PROOF-4 the tile scenes say where the overlays lie and which step covers which`() throws {
        // The flat scene: a region per overlaid tile, on its centre line four rows under its top corner, where
        // it shows its ground under the overlay and no digit. The colours by hand: half the overlay's yellow
        // (255, 220, 60) and half the tile's ground, mixed in linear light.
        let flat = try HarnessScene.tilesFlat()
        let regions = flat.intent.prefix(3)
        let expected: [(x: Int, y: Int, color: RGBA8)] = [(140, 20, RGBA8(215, 164, 51)), (204, 84, RGBA8(190, 193, 51)), (76, 84, RGBA8(190, 193, 51))]
        for (statement, wanted) in zip(regions, expected) {
            guard case .regionColor(let x, let y, let width, let height, let color, let tolerance) = statement else {
                Issue.record("\(statement.text) is no region statement")
                continue
            }
            #expect(x == wanted.x && y == wanted.y && width == 8 && height == 4 && tolerance == 1, "\(statement.text)")
            #expect(Self.within(1, color, wanted.color), "\(statement.text)")
        }
        // The grounds under the overlays: tiles 0, 7 and 13 are the first and twice the second muted colour.
        #expect([0, 7, 13].map { SyntheticCorpus.muted[$0 % 6] } == [RGBA8(160, 40, 40), RGBA8(40, 160, 40), RGBA8(40, 160, 40)])
        // Every pixel of a region is its tile's ground: inside the outline and over no digit.
        for (index, at) in HarnessScene.tilesFlatOverlaid.enumerated() {
            let region = HarnessScene.tilesFlatRegion(of: at)
            #expect(region.x == expected[index].x && region.y == expected[index].y && region.width == 8 && region.height == 4)
            let page = flat.textures[at.j * 4 + at.i].image
            let left = 144 + (at.i - at.j) * 32 - 32, top = 16 + (at.i + at.j) * 16
            for y in region.y..<region.y + region.height {
                for x in region.x..<region.x + region.width {
                    #expect(CorpusProjection.diamond2to1.covers(x: x - left, y: y - top))
                    #expect(page[x - left, y - top] == SyntheticCorpus.muted[(at.j * 4 + at.i) % 6], "\(at) \(x), \(y)")
                }
            }
        }
        #expect(Array(flat.intent.dropFirst(3)) == (0..<16).map { IntentStatement.visible("tile:\($0)") } + [.draws(atMost: 2)])
        #expect(flat.budget.draws - 1 == 2)

        // The terrace: three tiles three levels up, each in front of a tile a step behind it; one draw.
        let terrace = try HarnessScene.tilesTerrace()
        #expect(terrace.intent == [
            .inFront("tile:10", of: "tile:3"), .inFront("tile:25", of: "tile:18"), .inFront("tile:33", of: "tile:26"),
            .visible("tile:5"), .visible("tile:10"), .visible("tile:35"), .draws(atMost: 1),
        ])
        for (front, back) in [(10, 3), (25, 18), (33, 26)] {
            #expect(Self.levels[front / 6][front % 6] == 3, "tile \(front)")
            // Nearer on both axes or level on one, and at least as high: the farther tile is behind it.
            #expect(front % 6 >= back % 6 && front / 6 >= back / 6 && Self.levels[front / 6][front % 6] >= Self.levels[back / 6][back % 6])
        }
        #expect(terrace.budget.draws - 1 == 1)
    }

    @Test func `E-PROOF-4 without a device a tile scene's order decides in front of and the regions are unevaluated`() async throws {
        for name in ["tiles-flat", "tiles-terrace"] {
            let scene = try #require(try HarnessScene.catalogue().first { $0.name == name })
            let report = try await ReportFixtures.catalogue(name, time: 0.75).report
            #expect(report.observed == nil)
            var kinds = Set<String>()
            for (statement, verdict) in report.verdicts(of: scene.intent) {
                switch statement {
                case .inFront(let front, let back):
                    // The order given decides: the nearer tile is the later one of the list.
                    #expect(verdict == .holds, "\(statement.text)")
                    #expect(IntentStatement.inFront(back, of: front).evaluate(report) == .fails("\(back) is in front of \(front): \(back) is drawn before \(front)"))
                    kinds.insert("inFront")
                case .visible:
                    #expect(verdict == .unevaluated("\(statement.text): the report has no observed half"))
                    kinds.insert("visible")
                case .regionColor:
                    #expect(verdict == .unevaluated("\(statement.text): the report has no observed half"))
                    kinds.insert("regionColor")
                case .draws(let limit):
                    #expect(verdict == .holds && report.intended.sceneDraws == limit, "\(name)")
                    #expect(IntentStatement.draws(atMost: limit - 1).evaluate(report) == .fails("at most \(limit - 1) scene draws: the scene costs \(limit)"))
                    kinds.insert("draws")
                }
            }
            #expect(kinds == (name == "tiles-flat" ? ["visible", "regionColor", "draws"] : ["inFront", "visible", "draws"]), "\(name)")
            // A tile the report does not hold is no statement's subject.
            #expect(IntentStatement.inFront("tile:36", of: "tile:0").evaluate(report) == .fails("tile:36 is in front of tile:0: the report holds no drawable 'tile:36'"))
        }
    }
}
