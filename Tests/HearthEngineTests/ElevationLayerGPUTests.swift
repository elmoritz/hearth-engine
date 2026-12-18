import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-ELEV-4 on a real device (HE-147): what a tile blends over its ground, and what an overlay layer blends over
/// the ground, shows only where the view ray meets that top first. Every pixel is judged against the scan of
/// `ElevationGPUTests.Terrace` with the layers composited over the surface it finds, in the test's own
/// arithmetic; a negative control breaks the depth test and the one ground order in turn.
@Suite struct ElevationLayerGPUTests {
    typealias Terrace = ElevationGPUTests.Terrace
    typealias Surface = ElevationGPUTests.Surface

    static let target = ElevationGPUTests.target
    static let crossColor = RGBA8(250, 40, 40)
    static let overlayColor = RGBA8(0, 64, 96, 128)

    static var noDepth: RenderOptions {
        var options = RenderOptions()
        options.controls.tileDepth = false
        return options
    }

    /// One renderer per pass layout, and the passes a frame takes on it.
    static func renderers() async throws -> [(renderer: OffscreenRenderer, passes: Int)] {
        var out = [(renderer: OffscreenRenderer, passes: Int)]()
        // lint:allow pass-count - renders nothing; `render(_:_:options:)` asserts each frame's pass count
        for (restrictions, passes) in bothPassLayouts {
            out.append((try await HarnessGPU.makeRenderer(restrictions: restrictions), passes))
        }
        return out
    }

    /// `frame` rendered, and the passes it took on its layout checked.
    static func render(
        _ frame: FrameDescription, _ on: (renderer: OffscreenRenderer, passes: Int), options: RenderOptions = RenderOptions()
    ) throws -> PixelImage {
        let image = try on.renderer.render(frame, target: target, options: options)
        #expect(on.renderer.counters.renderPasses == on.passes)
        return image
    }

    /// What tile (i, j) of the dressed map blends: a crossfade at `progress` on every other tile, an overlay on
    /// two tiles of three, both on a third of them, neither on a sixth.
    static func dress(_ i: Int, _ j: Int, progress: Float = 0.5) -> (crossfade: Tile.Crossfade?, overlay: Quad.Fill?) {
        ((i + j) % 2 == 0 ? Tile.Crossfade(to: .color(crossColor), progress: progress) : nil, (i + 2 * j) % 3 != 0 ? .color(overlayColor) : nil)
    }

    /// The 6x6 terrace of E-ELEV-2 with its layers.
    static func dressed(progress: (Int, Int) -> Float = { _, _ in 0.5 }) -> [Tile] {
        ElevationGPUTests.stepTiles().map { tile in
            var layered = tile
            (layered.crossfade, layered.overlay) = dress(tile.at.i, tile.at.j, progress: progress(tile.at.i, tile.at.j))
            return layered
        }
    }

    /// What the dressed map's tile (i, j) blends: the crossfade target at its progress, then the overlay.
    static func blends(_ i: Int, _ j: Int, progress: Double = 0.5) -> [(color: RGBA8, weight: Double)] {
        let look = dress(i, j)
        return (look.crossfade.map { _ in [(crossColor, progress)] } ?? []) + (look.overlay.map { _ in [(overlayColor, 1.0)] } ?? [])
    }

    /// An overlay layer's tile as the test sees it: its cell, its level and its colour.
    struct Floating: Equatable, Sendable {
        var i: Int
        var j: Int
        var level: Int
        var color: RGBA8
    }

    /// The surface the ray through a point meets first and the overlay tiles (indices into the frame's list) it
    /// meets before it, in the order they are drawn.
    struct Key: Hashable, Sendable {
        var surface: Surface?
        var floating: [Int]
    }

    /// The scan of one frame, made once and judged against as often as wanted: per pixel the key at its centre,
    /// the other keys around it where they are not all that one, and whether an overlay tile lies in its ray
    /// behind the map.
    struct Keys: Sendable {
        var here: [Key]
        var near: [[Key]?]
        var hidden: [Bool]

        init(_ map: Terrace, floating: [Floating] = [], width: Int = ElevationLayerGPUTests.target.width, height: Int = ElevationLayerGPUTests.target.height) {
            func key(_ world: WorldPoint) -> (key: Key, hidden: Bool) {
                let hit = map.hit(at: world)
                let ground = map.projection.gridPoint(at: world)
                // The ray meets the plane of a tile's level over `ground - level * (a, b)`, and the tile shows there
                // unless the map is met at a greater height, nearer the viewer (equal: on its own top).
                var shown = [Int](), hidden = false
                for (index, tile) in floating.enumerated() {
                    let h = Double(tile.level), i = ground.i - h * map.a, j = ground.j - h * map.b
                    guard i > Double(tile.i) && i < Double(tile.i + 1) && j > Double(tile.j) && j < Double(tile.j + 1) else { continue }
                    if h >= hit.height - 1e-9 { shown.append(index) } else { hidden = true }
                }
                return (Key(surface: hit.surface, floating: shown), hidden)
            }
            here = []
            near = []
            hidden = []
            for y in 0..<height {
                for x in 0..<width {
                    let centre = WorldPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                    let middle = key(centre)
                    var around = [Key]()
                    for point in Terrace.around(centre) {
                        let other = key(point).key
                        if other != middle.key && !around.contains(other) { around.append(other) }
                    }
                    here.append(middle.key)
                    near.append(around.isEmpty ? nil : around)
                    hidden.append(middle.hidden)
                }
            }
        }
    }

    static func terrace(_ projection: GridProjection) -> Terrace {
        Terrace(projection, width: 6, height: 6) { ElevationGPUTests.small[$1][$0] }
    }

    /// The scan of the plain 6x6 terrace at every placement of E-ELEV-2, by projection: made once for every test
    /// that judges a frame of the map with no overlay layer.
    static let plain: [[Keys]] = CorpusProjection.allCases.map { kind in
        ElevationGPUTests.stepCases.compactMap { place in
            (try? ElevationGPUTests.stepProjection(kind, place)).map { Keys(terrace($0)) }
        }
    }

    static func plainKeys(_ kind: Int, _ place: Int) throws -> Keys {
        let row = try #require(plain.indices.contains(kind) ? plain[kind] : nil)
        return try #require(row.indices.contains(place) ? row[place] : nil)
    }

    /// The colours of a frame as the test's arithmetic sees them: what each top blends in order (a fill
    /// premultiplied by its weight), the colour of each top, and the overlay layers' tiles in the order drawn.
    struct Look {
        var blends: (Int, Int) -> [(color: RGBA8, weight: Double)] = { ElevationLayerGPUTests.blends($0, $1) }
        var ground: (Int, Int) -> RGBA8 = { ElevationGPUTests.topColor($0, $1) }
        var floating: [Floating] = []

        /// The colour a key shows, and whether anything blended is in it.
        func color(of key: Key) -> (color: RGBA8, blended: Bool) {
            var steps = [(color: RGBA8, weight: Double)]()
            var base = RGBA8.black
            if let surface = key.surface {
                base = surface.top ? ground(surface.i, surface.j) : ElevationGPUTests.cliffColor(surface.i, surface.j)
                if surface.top { steps = blends(surface.i, surface.j) }
            }
            steps += key.floating.map { (floating[$0].color, 1) }
            guard !steps.isEmpty else { return (base, false) }
            var light = SpriteReference.decode(base)
            for step in steps {
                light = SpriteReference.over(SpriteReference.decode(step.color) * step.weight, light)
            }
            return (SpriteReference.encode(light), true)
        }
    }

    struct Judged {
        var judged = 0
        var wrong = 0
        var strayed = 0
        /// Judged pixels on a top with something blended over it, on a cliff, on nothing at all.
        var blended = 0
        var cliffs = 0
        var clear = 0
        /// Judged pixels that show an overlay tile over nothing of the map.
        var alone = 0
        /// Judged pixels whose ray passes through an overlay tile's cell at its level behind the map.
        var hiddenFloating = 0
    }

    /// How `image` compares with the scan: a pixel the scan is sure of (the same key at the centre and all around
    /// it) is its key's colour, exactly for an opaque surface and within 1/255 where something is blended; a pixel
    /// near an edge is one of the colours that meet there.
    static func judge(_ image: PixelImage, _ keys: Keys, _ look: Look = Look()) throws -> Judged {
        var result = Judged()
        var colors = [Key: (color: RGBA8, blended: Bool)]()
        func color(_ key: Key) -> (color: RGBA8, blended: Bool) {
            if let known = colors[key] { return known }
            let made = look.color(of: key)
            colors[key] = made
            return made
        }
        func close(_ a: RGBA8, _ b: (color: RGBA8, blended: Bool)) -> Bool {
            let tolerance = b.blended ? 1 : 0
            return abs(Int(a.r) - Int(b.color.r)) <= tolerance && abs(Int(a.g) - Int(b.color.g)) <= tolerance
                && abs(Int(a.b) - Int(b.color.b)) <= tolerance && a.a == b.color.a
        }
        try #require(keys.here.count == image.width * image.height)
        for y in 0..<image.height {
            for x in 0..<image.width {
                let pixel = try #require(image[x, y])
                let index = y * image.width + x
                let here = keys.here[index]
                let expected = color(here)
                if let near = keys.near[index] {
                    if !close(pixel, expected) && !near.contains(where: { close(pixel, color($0)) }) { result.strayed += 1 }
                    continue
                }
                result.judged += 1
                if !close(pixel, expected) { result.wrong += 1 }
                if expected.blended { result.blended += 1 }
                if let surface = here.surface, !surface.top { result.cliffs += 1 }
                if here.surface == nil {
                    if here.floating.isEmpty { result.clear += 1 } else { result.alone += 1 }
                }
                if keys.hidden[index] { result.hiddenFloating += 1 }
            }
        }
        return result
    }

    static func frame(_ projection: GridProjection, _ tiles: [Tile], layers: [TileLayer.Snapshot] = [], overlays: [TileLayer.Snapshot] = []) -> FrameDescription {
        FrameDescription(clearColor: .black, projection: projection, tiles: tiles, tileLayers: layers, overlayLayers: overlays)
    }

    // MARK: The row

    @Test(.requiresGPU) func `E-ELEV-4 a tile's crossfade target and overlay do not show through a nearer raised tile`() async throws {
        let renderers = try await Self.renderers()
        for (k, kind) in CorpusProjection.allCases.enumerated() {
            var blended = 0, cliffs = 0, clear = 0
            for (p, place) in ElevationGPUTests.stepCases.enumerated() {
                let projection = try ElevationGPUTests.stepProjection(kind, place)
                let keys = try Self.plainKeys(k, p)
                for on in renderers {
                    let result = try Self.judge(try Self.render(Self.frame(projection, Self.dressed()), on), keys)
                    #expect(result.wrong == 0 && result.strayed == 0, "\(kind) \(place) in \(on.passes): \(result)")
                    blended += result.blended
                    cliffs += result.cliffs
                    clear += result.clear
                }
            }
            // Tops with layers, cliffs in front of them and the clear colour around the map, all judged.
            #expect(blended > 2 * 40_000 && cliffs > 2 * 10_000 && clear > 2 * 50_000, "\(kind): \(blended) blended, \(cliffs) cliffs, \(clear) clear")
        }
    }

    @Test(.requiresGPU) func `E-ELEV-4 control with the depth test off the layers behind a step show through`() async throws {
        let on = try #require(try await Self.renderers().first)
        for (k, kind) in CorpusProjection.allCases.enumerated() {
            for p in [0, 3] {
                let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[p])
                let keys = try Self.plainKeys(k, p)
                let frame = Self.frame(projection, Self.dressed())
                // Today's order without the depth: what a tile blends is drawn over every nearer tile in its way.
                let broken = try Self.judge(try Self.render(frame, on, options: Self.noDepth), keys)
                #expect(broken.wrong > 500, "\(kind) \(p): \(broken)")
                // The control differs from the happy case in that alone.
                let held = try Self.judge(try Self.render(frame, on), keys)
                #expect(held.wrong == 0 && held.strayed == 0, "\(kind) \(p): \(held)")
            }
        }
    }

    @Test(.requiresGPU) func `E-ELEV-4 an overlay layer's tiles are hidden behind a nearer raised tile`() async throws {
        let first = RGBA8(0, 80, 0, 128), second = RGBA8(60, 0, 60, 96)
        // The first layer on two tiles of three, the second on every third, each tile at its ground's level.
        func layer(_ color: RGBA8, _ on: (Int, Int) -> Bool) -> [Floating] {
            (0..<36).filter { on($0 % 6, $0 / 6) }.map { Floating(i: $0 % 6, j: $0 / 6, level: ElevationGPUTests.small[$0 / 6][$0 % 6], color: color) }
        }
        let a = layer(first) { ($0 + $1) % 3 != 0 }, b = layer(second) { ($0 * $1) % 3 == 0 }
        func snapshot(_ tiles: [Floating]) throws -> TileLayer.Snapshot {
            try LayerPlanTests.snapshot(tiles.map { Tile(at: LatticePoint(i: $0.i, j: $0.j), fill: .color($0.color), level: $0.level) })
        }
        let overlays = [try snapshot(a), try snapshot(b)]
        // The second composited over the first where both are, over the top the ray meets first.
        let look = Look(blends: { _, _ in [] }, floating: a + b)
        let renderers = try await Self.renderers()
        for kind in CorpusProjection.allCases {
            var blended = 0
            for (p, place) in ElevationGPUTests.stepCases.enumerated() {
                let projection = try ElevationGPUTests.stepProjection(kind, place)
                let keys = Keys(Self.terrace(projection), floating: a + b)
                for on in renderers {
                    let result = try Self.judge(try Self.render(Self.frame(projection, ElevationGPUTests.stepTiles(), overlays: overlays), on), keys, look)
                    #expect(result.wrong == 0 && result.strayed == 0, "\(kind) \(place) in \(on.passes): \(result)")
                    blended += result.blended
                    // The list reversed is another picture.
                    if p == 0 {
                        let reversed = try Self.render(Self.frame(projection, ElevationGPUTests.stepTiles(), overlays: overlays.reversed()), on)
                        #expect(try Self.judge(reversed, keys, look).wrong > 100, "\(kind)")
                    }
                }
            }
            #expect(blended > 2 * 40_000, "\(kind): \(blended)")
        }
    }

    @Test(.requiresGPU) func `E-ELEV-4 half the map as a layer and half loose is the same picture`() async throws {
        var random = SplitMix64(seed: 0xE1E7_0147)
        let tiles = Self.dressed()
        // The tiles listed as the walk lists a layer's: row by row.
        let walked = { (list: [Tile]) in list.sorted { ($0.at.j, $0.at.i) < ($1.at.j, $1.at.i) } }
        let renderers = try await Self.renderers()
        for (k, kind) in CorpusProjection.allCases.enumerated() {
            for p in [1, 4] {
                let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[p])
                let keys = try Self.plainKeys(k, p)
                // By halves, by a checkerboard, and at random with the loose ones shuffled.
                let drawn = tiles.map { _ in Bool.random(using: &random) }
                let splits: [[Bool]] = [tiles.map { $0.at.j < 3 }, tiles.map { ($0.at.i + $0.at.j) % 2 == 0 }, drawn]
                for (s, split) in splits.enumerated() {
                    let layered = tiles.indices.filter { split[$0] }.map { tiles[$0] }
                    let rest = tiles.indices.filter { !split[$0] }.map { tiles[$0] }.shuffled(using: &random)
                    #expect(layered.count + rest.count == tiles.count && !layered.isEmpty && !rest.isEmpty)
                    let frame = Self.frame(projection, rest, layers: [try LayerPlanTests.snapshot(layered)])
                    // E-LAYER-1's equivalent: the same tiles loose, the layer's as walked and then the loose ones.
                    let loose = Self.frame(projection, walked(layered) + rest)
                    for on in renderers {
                        let image = try Self.render(frame, on), expected = try Self.render(loose, on)
                        #expect(image.bytes == expected.bytes && image.sha256 == expected.sha256, "\(kind) \(p) split \(s) in \(on.passes)")
                        let result = try Self.judge(image, keys)
                        #expect(result.wrong == 0 && result.strayed == 0, "\(kind) \(p) split \(s) in \(on.passes): \(result)")
                    }
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-ELEV-4 control with each group ordered in itself a nearer tile of the earlier group is painted over`() async throws {
        var grouped = RenderOptions()
        grouped.controls.groundOrderAcrossGroups = false
        let on = try #require(try await Self.renderers().first)
        let tiles = Self.dressed()
        for (k, kind) in CorpusProjection.allCases.enumerated() {
            let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[3])
            let keys = try Self.plainKeys(k, 3)
            // The layer holds the nearer half: each group far to near in itself, the far loose tiles come after it.
            let frame = Self.frame(projection, tiles.filter { $0.at.i + $0.at.j < 5 }, layers: [try LayerPlanTests.snapshot(tiles.filter { $0.at.i + $0.at.j >= 5 })])
            let broken = try Self.judge(try Self.render(frame, on, options: grouped), keys)
            #expect(broken.wrong > 500, "\(kind): \(broken)")
            let held = try Self.judge(try Self.render(frame, on), keys)
            #expect(held.wrong == 0 && held.strayed == 0, "\(kind): \(held)")
        }
    }

    // MARK: Every scene pipeline

    static let groundTexture = TextureID("depth/ground")
    static let crossTexture = TextureID("depth/cross")
    static let overlayTexture = TextureID("depth/overlay")
    static let groundTexel = RGBA8(90, 90, 200)

    @Test(.requiresGPU) func `E-ELEV-4 a layer passes on its own ground through every scene pipeline`() async throws {
        let renderers = try await Self.renderers()
        for on in renderers {
            for (id, texel) in [(Self.groundTexture, Self.groundTexel), (Self.crossTexture, Self.crossColor), (Self.overlayTexture, Self.overlayColor)] {
                try on.renderer.setTexture(id, image: try PixelImage(width: 4, height: 4, filledWith: texel))
            }
        }
        // Every top with a crossfade at 0.5 and an overlay.
        let every = { (_: Int, _: Int) -> [(color: RGBA8, weight: Double)] in [(Self.crossColor, 0.5), (Self.overlayColor, 1)] }
        // A textured ground under colour layers: the textured stage writes, the solid one is tested.
        let texturedGround = ElevationGPUTests.stepTiles().map { tile -> Tile in
            var dressed = tile
            dressed.fill = .texture(Self.groundTexture)
            dressed.crossfade = Tile.Crossfade(to: .color(Self.crossColor), progress: 0.5)
            dressed.overlay = .color(Self.overlayColor)
            return dressed
        }
        // A colour ground under textured layers: the solid stage writes, the textured one is tested.
        let texturedLayers = ElevationGPUTests.stepTiles().map { tile -> Tile in
            var dressed = tile
            dressed.crossfade = Tile.Crossfade(to: .texture(Self.crossTexture), progress: 0.5)
            dressed.overlay = .texture(Self.overlayTexture)
            return dressed
        }
        for (k, kind) in CorpusProjection.allCases.enumerated() {
            for (p, place) in ElevationGPUTests.stepCases.enumerated() {
                let projection = try ElevationGPUTests.stepProjection(kind, place)
                let keys = try Self.plainKeys(k, p)
                for on in renderers {
                    let first = try Self.judge(try Self.render(Self.frame(projection, texturedGround), on), keys, Look(blends: every, ground: { _, _ in Self.groundTexel }))
                    #expect(first.wrong == 0 && first.strayed == 0 && first.blended > 3_000, "\(kind) \(place) in \(on.passes): \(first)")
                    let second = try Self.judge(try Self.render(Self.frame(projection, texturedLayers), on), keys, Look(blends: every))
                    #expect(second.wrong == 0 && second.strayed == 0 && second.blended > 3_000, "\(kind) \(place) in \(on.passes): \(second)")
                }
            }
        }
    }

    // MARK: Edges

    @Test(.requiresGPU) func `E-ELEV-4 a quad a sprite and a bar on a raised frame are drawn as before`() async throws {
        let renderers = try await Self.renderers()
        for kind in CorpusProjection.allCases {
            let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[2])
            var frame = Self.frame(projection, ElevationGPUTests.stepTiles())
            frame.quads = [
                Quad(x: 100, y: 40, width: 30, height: 30, color: .red),
                Quad(x: 120, y: 60, width: 30, height: 30, color: RGBA8(0, 0, 100, 128), blend: .premultipliedOver),
            ]
            frame.sprites = [Sprite(rect: PixelRect(x: -8, y: -16, width: 16, height: 16), layers: [SpriteLayer(fill: .color(.green))], grid: GridPoint(i: 1, j: 1))]
            frame.bars = [Bar(anchor: .grid(GridPoint(i: 2, j: 0)), rect: PixelRect(x: -10, y: -4, width: 20, height: 4), fraction: 0.3, fill: .green, track: .red)]
            for on in renderers {
                // Every one of them is nearer than any tile: over the terrace wherever it stands, as before HE-147.
                let image = try Self.render(frame, on)
                #expect(image.bytes == (try Self.render(frame, on, options: Self.noDepth)).bytes, "\(kind) in \(on.passes)")
                #expect(image[115, 50] == .red && image[110, 120] != .red, "\(kind)")
            }
        }
    }

    @Test(.requiresGPU) func `E-ELEV-4 an overlay tile off the ground, under it and over it`() async throws {
        let color = RGBA8(0, 90, 0, 140)
        // Where no ground is; at the ground inside the prism of a tile two levels up; a level and two above tiles
        // on the ground, some behind raised tiles.
        let floating = [
            Floating(i: -1, j: 2, level: 0, color: color), Floating(i: 1, j: 1, level: 0, color: color),
            Floating(i: 2, j: 2, level: 1, color: color), Floating(i: 0, j: 0, level: 1, color: color), Floating(i: 2, j: 3, level: 2, color: color),
        ]
        #expect(ElevationGPUTests.small[1][1] == 2 && ElevationGPUTests.small[2][2] == 0 && ElevationGPUTests.small[0][0] == 0 && ElevationGPUTests.small[3][2] == 0)
        let overlay = try LayerPlanTests.snapshot(floating.map { Tile(at: LatticePoint(i: $0.i, j: $0.j), fill: .color($0.color), level: $0.level) })
        // Every fourth tile crossfades at progress 1: the target alone where its top is seen.
        let progress = { (i: Int, j: Int) -> Float in (i + j) % 4 == 0 ? 1 : 0.5 }
        let tiles = Self.dressed(progress: progress)
        let look = Look(blends: { Self.blends($0, $1, progress: Double(progress($0, $1))) }, floating: floating)
        let renderers = try await Self.renderers()
        for kind in CorpusProjection.allCases {
            var alone = 0, hidden = 0
            for place in ElevationGPUTests.stepCases {
                let projection = try ElevationGPUTests.stepProjection(kind, place)
                let keys = Keys(Self.terrace(projection), floating: floating)
                for on in renderers {
                    let result = try Self.judge(try Self.render(Self.frame(projection, tiles, overlays: [overlay]), on), keys, look)
                    #expect(result.wrong == 0 && result.strayed == 0, "\(kind) \(place) in \(on.passes): \(result)")
                    hidden += result.hiddenFloating
                    alone += result.alone
                }
            }
            // The tile off the ground is drawn over the clear colour; the ones under the map's tops are hidden.
            #expect(hidden > 2 * 3_000 && alone > 2 * 300, "\(kind): \(hidden) hidden, \(alone) alone")
        }
    }

    /// Two overlay tiles outside the ground's depth range on the 6x6 terrace, whose depth runs from 0 to 8 on the
    /// diamonds (`h + (i + j) / 2`) and to 6 on the orthogonal grid (`h + j / 2`): five levels up over (4, 4),
    /// nearer than every ground vertex (z below 0), and on the ground at (-1, -2), off the map behind its
    /// farthest corner (z above 1).
    static let outOfRange = [
        Floating(i: -1, j: -2, level: 0, color: RGBA8(0, 90, 0, 140)), Floating(i: 4, j: 4, level: 5, color: RGBA8(90, 0, 90, 140)),
    ]

    static func outOfRangeFrame(_ projection: GridProjection) throws -> FrameDescription {
        let overlay = try LayerPlanTests.snapshot(outOfRange.map { Tile(at: LatticePoint(i: $0.i, j: $0.j), fill: .color($0.color), level: $0.level) })
        return frame(projection, ElevationGPUTests.stepTiles(), overlays: [overlay])
    }

    /// Of the pixels the scan is sure show overlay tile `index`, how many `image` shows in its key's colour.
    static func shows(_ index: Int, _ image: PixelImage, _ keys: Keys, _ look: Look) throws -> (sure: Int, shown: Int) {
        var sure = 0, shown = 0
        for y in 0..<image.height {
            for x in 0..<image.width {
                let at = y * image.width + x
                guard keys.near[at] == nil, keys.here[at].floating.contains(index) else { continue }
                sure += 1
                let pixel = try #require(image[x, y]), expected = look.color(of: keys.here[at]).color
                if abs(Int(pixel.r) - Int(expected.r)) <= 1 && abs(Int(pixel.g) - Int(expected.g)) <= 1 && abs(Int(pixel.b) - Int(expected.b)) <= 1 && pixel.a == expected.a {
                    shown += 1
                }
            }
        }
        return (sure, shown)
    }

    @Test func `E-ELEV-4 the overlay tiles past the ground's range plan depths below 0 and above 1`() throws {
        for kind in CorpusProjection.allCases {
            var below = 0, above = 0
            for (p, place) in ElevationGPUTests.stepCases.enumerated() {
                let projection = try ElevationGPUTests.stepProjection(kind, place)
                let plan = try FramePlan(frame: try Self.outOfRangeFrame(projection), target: Self.target, options: RenderOptions(), table: .empty)
                // The range is the ground's alone: 8 levels deep on the diamonds, 6 on the orthogonal grid.
                let range = try #require(plan.depthRange)
                #expect(range == FramePlan.depthRange(ground: [], loose: ElevationGPUTests.stepTiles(), on: projection))
                #expect(range.nearest - range.farthest == (kind == .orthogonal ? 6 : 8), "\(kind)")
                // The only draws tested and not written are the overlay layer's: every corner of each past one end.
                let tested = plan.draws.indices.filter { !plan.draws[$0].writesDepth }.compactMap { plan.places[$0].depth }
                #expect(tested.allSatisfy { $0.max() < 0 || $0.min() > 1 }, "\(kind) \(place): \(tested)")
                if p == 0 { #expect(tested.count == 2, "\(kind)") }
                below += tested.filter { $0.max() < 0 }.count
                above += tested.filter { $0.min() > 1 }.count
            }
            #expect(below >= 5 && above >= 5, "\(kind): \(below) below, \(above) above")
        }
    }

    @Test(.requiresGPU) func `E-ELEV-4 an overlay tile past the ground's depth range is clamped, not clipped`() async throws {
        let look = Look(blends: { _, _ in [] }, floating: Self.outOfRange)
        let renderers = try await Self.renderers()
        for kind in CorpusProjection.allCases {
            var sure = [0, 0]
            for place in ElevationGPUTests.stepCases {
                let projection = try ElevationGPUTests.stepProjection(kind, place)
                let keys = Keys(Self.terrace(projection), floating: Self.outOfRange)
                let frame = try Self.outOfRangeFrame(projection)
                for on in renderers {
                    let image = try Self.render(frame, on)
                    let result = try Self.judge(image, keys, look)
                    #expect(result.wrong == 0 && result.strayed == 0, "\(kind) \(place) in \(on.passes): \(result)")
                    for index in Self.outOfRange.indices {
                        let seen = try Self.shows(index, image, keys, look)
                        #expect(seen.shown == seen.sure, "\(kind) \(place) in \(on.passes) tile \(index): \(seen)")
                        sure[index] += seen.sure
                    }
                }
            }
            // Both tiles judged: the far one over the clear colour, the high one over the terrace.
            #expect(sure.allSatisfy { $0 > 2 * 800 }, "\(kind): \(sure)")
        }
    }

    @Test(.requiresGPU) func `E-ELEV-4 control with the depth clipped the overlay tiles past the range are lost`() async throws {
        let look = Look(blends: { _, _ in [] }, floating: Self.outOfRange)
        for on in try await Self.renderers() {
            for kind in CorpusProjection.allCases {
                for p in [0, 3] {
                    let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[p])
                    let keys = Keys(Self.terrace(projection), floating: Self.outOfRange)
                    let frame = try Self.outOfRangeFrame(projection)
                    // Metal's default clip mode drops every fragment of both: the tiles are nowhere.
                    on.renderer.backend.clampsDepth = false
                    let clipped = try Self.render(frame, on)
                    on.renderer.backend.clampsDepth = true
                    for index in Self.outOfRange.indices {
                        let lost = try Self.shows(index, clipped, keys, look)
                        #expect(lost.sure > 100 && lost.shown == 0, "\(kind) \(p) in \(on.passes) tile \(index): \(lost)")
                    }
                    // The control differs from the happy case in that alone.
                    let held = try Self.judge(try Self.render(frame, on), keys, look)
                    #expect(held.wrong == 0 && held.strayed == 0, "\(kind) \(p) in \(on.passes): \(held)")
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-ELEV-4 a map far from the origin keeps its depths apart`() async throws {
        let base = 4088
        let tiles = Self.dressed().map { tile -> Tile in
            var far = tile
            far.at = LatticePoint(i: tile.at.i + base, j: tile.at.j + base)
            return far
        }
        let renderers = try await Self.renderers()
        for (k, kind) in CorpusProjection.allCases.enumerated() {
            for p in [1, 3, 5] {
                let place = ElevationGPUTests.stepCases[p]
                // The map seen from lattice (0, 0) is where the far map is drawn.
                let near = try ElevationGPUTests.stepProjection(kind, place)
                let shift = near.worldPoint(of: LatticePoint(i: base, j: base))
                let far = try ElevationPlanTests.projection(kind, zoom: place.zoom, origin: WorldPoint(x: 2 * near.origin.x - shift.x, y: 2 * near.origin.y - shift.y))
                let keys = try Self.plainKeys(k, p)
                for on in renderers {
                    let result = try Self.judge(try Self.render(Self.frame(far, tiles), on), keys)
                    #expect(result.wrong == 0 && result.strayed == 0 && result.blended > 3_000, "\(kind) \(place) in \(on.passes): \(result)")
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-ELEV-4 a culled frame with layers equals the draw-everything frame`() async throws {
        let snapshot = try LayerPlanTests.terraced(blended: true)
        var random = SplitMix64(seed: 0x1A7E_0147)
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            for kind in CorpusProjection.allCases {
                let projection = try kind.grid()
                var shown = 0
                for index in 0..<3 {
                    let camera = try LayerPlanTests.randomCamera(projection, &random)
                    // Two depth ranges, the culled tiles' and the whole map's: the same bytes.
                    let result = try LayerGPUTests.culledAndWhole(renderer, snapshot, projection, camera)
                    #expect(try matchesExactly(result.culled, result.whole), "\(kind) camera \(index) in \(passCount)")
                    #expect(result.culledInstances < renderer.counters.instances && renderer.counters.renderPasses == passCount)
                    shown += result.culled.bytes.indices.filter { $0 % 4 == 1 && result.culled.bytes[$0] != 0 }.count
                }
                #expect(shown > 1000, "\(kind)")
            }
        }
    }

    // MARK: PERF

    @Test(.requiresGPU) func `Perf E-ELEV-4 a terraced map with a crossfade and an overlay on every tile is two draws`() async throws {
        let renderer = try await ElevationGPUTests.cliffRenderer(.none)
        let projection = try ElevationPlanTests.projection(.diamond48x28, origin: WorldPoint(x: 400, y: 40))
        var tiles = [Tile]()
        for n in 0..<1024 {
            let i = n % 32, j = n / 32
            tiles.append(Tile(
                at: LatticePoint(i: i, j: j), fill: .color(ElevationGPUTests.grey), crossfade: Tile.Crossfade(to: .color(Self.crossColor), progress: 0.5),
                overlay: .color(Self.overlayColor), level: ElevationGPUTests.terrace(i, j), cliff: .texture(ElevationGPUTests.cliff(.diamond48x28))))
        }
        _ = try renderer.render(FrameDescription(clearColor: .magenta, projection: projection, tiles: tiles), target: TileGPUTests.seamTarget)
        // The ground and every face in one batch that writes depth, every layer in one batch tested against it.
        print("PERF draws.terraced32_blended \(renderer.counters.draws - 1) draws count")
        #expect(renderer.counters.draws - 1 == 2 && renderer.counters.instances == 1024 + ElevationGPUTests.faces(.diamond48x28) + 2048)
    }
}

/// The ground's bytes with depth planned (E-ELEV-2), the id map of a layered map (E-RPT-8) and a frame that covers
/// part of its target (E-PASS-2), on a device.
@Suite struct ElevationDepthGPUTests {
    @Test(.requiresGPU) func `E-ELEV-2 the ground's bytes are the same with depth planned and without`() async throws {
        let scene = try HarnessScene.tilesTerrace()
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            // The ground writes what it draws whatever is there: its picture is the one it had (D1 of HE-147).
            for kind in CorpusProjection.allCases {
                for place in ElevationGPUTests.stepCases {
                    let frame = FrameDescription(clearColor: .black, projection: try ElevationGPUTests.stepProjection(kind, place), tiles: ElevationGPUTests.stepTiles())
                    let image = try renderer.render(frame, target: ElevationGPUTests.target)
                    #expect(image.bytes == (try renderer.render(frame, target: ElevationGPUTests.target, options: ElevationLayerGPUTests.noDepth)).bytes, "\(kind) \(place)")
                }
            }
            // The catalogue's terrace, whose reference the owner approved, at three times.
            try scene.load(into: renderer)
            for seconds in [0, 1.1, 3.7] {
                let frame = scene.frame(EngineTime(seconds: seconds))
                let image = try renderer.render(frame, target: scene.target)
                #expect(image.bytes == (try renderer.render(frame, target: scene.target, options: ElevationLayerGPUTests.noDepth)).bytes, "\(seconds)")
            }
            #expect(renderer.counters.renderPasses == passCount, "\(restrictions)")
        }
    }

    @Test(.requiresGPU) func `E-RPT-8 the id map names the nearer tile where it hides a layer`() async throws {
        var renderers = [(renderer: OffscreenRenderer, passes: Int)]()
        // lint:allow pass-count - renders nothing; every capture below asserts its layout's pass count
        for (restrictions, passes) in bothPassLayouts {
            renderers.append((try await HarnessGPU.makeCapturingRenderer(restrictions: restrictions), passes))
        }
        let tiles = ElevationLayerGPUTests.dressed()
        for (k, kind) in CorpusProjection.allCases.enumerated() {
            let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[3])
            let keys = try ElevationLayerGPUTests.plainKeys(k, 3)
            let frame = ElevationLayerGPUTests.frame(projection, tiles)
            for (n, (renderer, passes)) in renderers.enumerated() {
                // Wherever the scan is sure of a surface, the id is that surface's tile.
                func mismatches(_ options: RenderOptions) throws -> (judged: Int, wrong: Int) {
                    let capture = try renderer.capture(frame, target: ElevationGPUTests.target, options: options)
                    // A capture's counters are its frame's: the id pass adds none.
                    #expect(capture.counters.renderPasses == passes)
                    var judged = 0, wrong = 0
                    for y in 0..<capture.idImage.height {
                        for x in 0..<capture.idImage.width {
                            let index = y * capture.idImage.width + x
                            guard keys.near[index] == nil, let here = keys.here[index].surface else { continue }
                            judged += 1
                            let id = IDColor.id(of: try #require(capture.idImage[x, y]))
                            var at: LatticePoint?
                            if id > 0, case .tile(let index) = capture.drawList.drawables[id - 1].source { at = tiles[index].at }
                            if at != LatticePoint(i: here.i, j: here.j) { wrong += 1 }
                        }
                    }
                    return (judged, wrong)
                }
                let held = try mismatches(RenderOptions())
                #expect(held.wrong == 0 && held.judged > 10_000, "\(kind) layout \(n): \(held)")
                // Without the depth the hidden layers own pixels the image gives to the nearer tile.
                #expect(try mismatches(ElevationLayerGPUTests.noDepth).wrong > 200, "\(kind) layout \(n)")
            }
        }
    }

    @Test(.requiresGPU) func `E-RPT-8 the id map names an overlay tile past the ground's depth range, and loses it clipped`() async throws {
        let floating = ElevationLayerGPUTests.outOfRange
        for (restrictions, passes) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeCapturingRenderer(restrictions: restrictions)
            for kind in CorpusProjection.allCases {
                for p in [0, 3] {
                    let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[p])
                    let keys = ElevationLayerGPUTests.Keys(ElevationLayerGPUTests.terrace(projection), floating: floating)
                    let frame = try ElevationLayerGPUTests.outOfRangeFrame(projection)
                    // Wherever the scan is sure of an overlay tile, the id is that tile's.
                    func named() throws -> (sure: Int, named: Int) {
                        let capture = try renderer.capture(frame, target: ElevationGPUTests.target)
                        #expect(capture.counters.renderPasses == passes)
                        var sure = 0, named = 0
                        for y in 0..<capture.idImage.height {
                            for x in 0..<capture.idImage.width {
                                let index = y * capture.idImage.width + x
                                guard keys.near[index] == nil, let last = keys.here[index].floating.last else { continue }
                                sure += 1
                                let id = IDColor.id(of: try #require(capture.idImage[x, y]))
                                let tile = LatticePoint(i: floating[last].i, j: floating[last].j)
                                if id > 0, capture.drawList.drawables[id - 1].source == .overlayTile(layer: 0, at: tile) { named += 1 }
                            }
                        }
                        return (sure, named)
                    }
                    let held = try named()
                    #expect(held.sure > 200 && held.named == held.sure, "\(kind) \(p) in \(passes): \(held)")
                    // Clipped, in the frame and in the id pass: no pixel is the tiles'.
                    renderer.backend.clampsDepth = false
                    let clipped = try named()
                    renderer.backend.clampsDepth = true
                    #expect(clipped.sure == held.sure && clipped.named == 0, "\(kind) \(p) in \(passes): \(clipped)")
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-PASS-2 a raised frame that covers part of the target is defined on both layouts`() async throws {
        let clear = RGBA8(17, 34, 51)
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            for kind in CorpusProjection.allCases {
                let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[0])
                let map = ElevationLayerGPUTests.terrace(projection)
                var frame = ElevationLayerGPUTests.frame(projection, ElevationLayerGPUTests.dressed())
                frame.clearColor = clear
                let image = try renderer.render(frame, target: ElevationGPUTests.target)
                // Every pixel outside the map's outline is the clear colour, under the depth state the layers left.
                var outside = 0
                for y in 0..<image.height {
                    for x in 0..<image.width where map.outside(WorldPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) {
                        outside += 1
                        #expect(image[x, y] == clear, "\(kind) at \(x), \(y)")
                    }
                }
                #expect(outside > 5_000 && renderer.counters.draws == 3, "\(kind): \(outside) outside")
            }
            #expect(renderer.counters.renderPasses == passCount, "\(restrictions)")
        }
    }
}
