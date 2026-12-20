import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-ELEV-5 on a real device (HE-155): a sprite on the grid of a raised frame is covered by a nearer raised tile
/// where its model, its box's entry along the view ray or its L-shaped card, lies behind the ground the ray meets
/// first. Every pixel is judged against the scan of `ElevationGPUTests.Terrace` and the test's own model of each
/// sprite in `Double`; a negative control draws every sprite at the nearest depth, as before HE-155.
@Suite struct ElevationSpriteGPUTests {
    typealias Terrace = ElevationGPUTests.Terrace
    typealias Surface = ElevationGPUTests.Surface

    static let target = ElevationGPUTests.target
    static let bias = 1.0 / 64

    /// A sprite's model as the test sees it: its box where the view ray meets it, else the card, upright through
    /// the grid point (or the footprint's centre of a box) along the screen's horizontal, its foot on the plane of
    /// its base. Heights are absolute: the grid point's plus the model's.
    struct Model {
        var grid: GridPoint
        var box: SortBox?

        /// `a` and `b` of `k = a*i + b*j`, solved here as `Terrace` solves them.
        static func view(_ projection: GridProjection) -> (a: Double, b: Double) {
            let area = projection.i.x * projection.j.y - projection.i.y * projection.j.x
            return (
                (projection.k.x * projection.j.y - projection.k.y * projection.j.x) / area,
                (projection.k.y * projection.i.x - projection.k.x * projection.i.y) / area
            )
        }

        /// Where the ray through `world` is on the grid point's plane, relative to the grid point.
        func offset(_ world: WorldPoint, _ projection: GridProjection) -> (i: Double, j: Double) {
            let ground = projection.gridPoint(at: world, height: grid.h)
            return (ground.i - grid.i, ground.j - grid.j)
        }

        /// The height at which the ray meets the card: the vertical plane through the card's axis along the
        /// screen's horizontal, `(p - c) . (i.y, j.y) = 0` in grid terms, or its foot where that lies below it.
        /// `centred` off is the card through the grid point, the form a boxed sprite does not have (the control).
        func card(at world: WorldPoint, on projection: GridProjection, centred: Bool = true) -> Double {
            let (a, b) = Model.view(projection)
            let g = offset(world, projection)
            let foot = box?.min.h ?? 0
            let ci = centred ? box.map { ($0.min.i + $0.max.i) / 2 } ?? 0 : 0
            let cj = centred ? box.map { ($0.min.j + $0.max.j) / 2 } ?? 0 : 0
            let rise = a * projection.i.y + b * projection.j.y
            guard rise != 0 else { return grid.h + foot }
            return grid.h + max(((g.i - ci) * projection.i.y + (g.j - cj) * projection.j.y) / rise, foot)
        }

        /// The greatest height at which the ray is inside the box, by the slab method; nil where it misses it.
        func boxEntry(at world: WorldPoint, on projection: GridProjection) -> Double? {
            guard let box else { return nil }
            let (a, b) = Model.view(projection)
            let g = offset(world, projection)
            var low = box.min.h, high = box.max.h
            func clip(_ ground: Double, _ step: Double, _ from: Double, _ to: Double) {
                guard step != 0 else {
                    if ground < from || ground > to { high = -.infinity }
                    return
                }
                let first = (ground - from) / step, second = (ground - to) / step
                low = max(low, min(first, second))
                high = min(high, max(first, second))
            }
            clip(g.i, a, box.min.i, box.max.i)
            clip(g.j, b, box.min.j, box.max.j)
            return low <= high ? grid.h + high : nil
        }

        /// The same found by sampling the ray every 2e-3 height units from the box's top down: the brute force.
        func sampledBox(at world: WorldPoint, on projection: GridProjection) -> Double? {
            guard let box else { return nil }
            let (a, b) = Model.view(projection)
            let g = offset(world, projection)
            var t = box.max.h
            while t >= box.min.h - 1e-12 {
                let i = g.i - a * t, j = g.j - b * t
                if i >= box.min.i && i <= box.max.i && j >= box.min.j && j <= box.max.j { return grid.h + t }
                t -= 2e-3
            }
            return nil
        }

        func height(at world: WorldPoint, on projection: GridProjection, centred: Bool = true) -> Double {
            boxEntry(at: world, on: projection) ?? card(at: world, on: projection, centred: centred)
        }
    }

    /// One sprite of a test frame: the sprite, its model and its colour.
    struct Placed {
        var sprite: Sprite
        var model: Model
        var color: RGBA8
    }

    static func color(_ n: Int) -> RGBA8 {
        RGBA8(255, UInt8(40 * n), UInt8(100 + n))
    }

    /// A boxed sprite at `grid`: its rectangle the box's outline on screen and `overhang` pixels around it.
    static func boxed(_ n: Int, _ grid: GridPoint, _ box: SortBox, overhang: Double = 2, on projection: GridProjection) -> Placed {
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        let origin = projection.worldPoint(of: GridPoint(i: 0, j: 0))
        for corner in 0..<8 {
            let point = GridPoint(
                i: corner & 1 == 0 ? box.min.i : box.max.i, j: corner & 2 == 0 ? box.min.j : box.max.j, h: corner & 4 == 0 ? box.min.h : box.max.h)
            let world = projection.worldPoint(of: point)
            minX = min(minX, world.x - origin.x)
            maxX = max(maxX, world.x - origin.x)
            minY = min(minY, world.y - origin.y)
            maxY = max(maxY, world.y - origin.y)
        }
        let rect = PixelRect(x: Float(minX - overhang), y: Float(minY - overhang), width: Float(maxX - minX + 2 * overhang), height: Float(maxY - minY + 2 * overhang))
        let sprite = Sprite(rect: rect, layers: [SpriteLayer(fill: .color(color(n)))], order: SpriteOrder(id: n), grid: grid, box: box, hit: Hit(id: PickID(UInt64(100 + n))))
        return Placed(sprite: sprite, model: Model(grid: grid, box: box), color: color(n))
    }

    /// A sprite without a box at `grid`: `width` tiles wide and `levels` height units tall above its foot.
    /// `below` height units of its art lie under its foot, on the foot's plane.
    static func card(_ n: Int, _ grid: GridPoint, width: Double = 0.4, levels: Double = 1.8, below: Double = 0, on projection: GridProjection) -> Placed {
        let w = width * (abs(projection.i.x) + abs(projection.j.x)), h = levels * abs(projection.k.y), under = below * abs(projection.k.y)
        let sprite = Sprite(
            rect: PixelRect(x: Float(-w / 2), y: Float(-h), width: Float(w), height: Float(h + under)), layers: [SpriteLayer(fill: .color(color(n)))],
            order: SpriteOrder(id: n), grid: grid, hit: Hit(id: PickID(UInt64(100 + n))))
        return Placed(sprite: sprite, model: Model(grid: grid, box: nil), color: color(n))
    }

    /// The sprites behind a step and the boxless one (frame one): a box on a lower tile behind a step, its art
    /// wider than its box; a box standing half behind a cliff; a sprite without a box behind a step.
    static func behind(_ projection: GridProjection) -> [Placed] {
        [
            boxed(0, GridPoint(i: 0.25, j: 1.25), SortBox(footprintI: 0.5, footprintJ: 0.5, height: 2), overhang: 6, on: projection),
            boxed(1, GridPoint(i: 2.75, j: 2.25), SortBox(footprintI: 0.5, footprintJ: 0.5, height: 1.5), on: projection),
            card(2, GridPoint(i: 1.5, j: 0.5), on: projection),
        ]
    }

    /// Frame two: a box on a terrace top behind a higher step, a box on a raised top and a sprite without a box
    /// in front of a step.
    static func onTop(_ projection: GridProjection) -> [Placed] {
        [
            boxed(3, GridPoint(i: 0.3, j: 2.3, h: 1), SortBox(footprintI: 0.4, footprintJ: 0.4, height: 2.5), on: projection),
            boxed(4, GridPoint(i: 4.25, j: 0.25, h: 3), SortBox(footprintI: 0.5, footprintJ: 0.5, height: 1), on: projection),
            card(5, GridPoint(i: 4.2, j: 2.3), width: 0.3, levels: 1.5, on: projection),
        ]
    }

    static func frame(_ projection: GridProjection, _ placed: [Placed], camera: Camera? = nil, tiles: [Tile] = ElevationGPUTests.stepTiles()) -> FrameDescription {
        FrameDescription(clearColor: .black, sprites: placed.map(\.sprite), projection: projection, tiles: tiles, camera: camera)
    }

    /// What a ray shows: the surface it meets first and the sprite shown over it (-1 where two are).
    struct Key: Hashable {
        var surface: Surface?
        var sprite: Int?
    }

    /// The scan of one frame: the terrace and the sprites in world space, and how a target pixel maps to it.
    struct Scan {
        var map: Terrace
        var placed: [Placed]
        var camera: Camera?
        var centred = true

        var along: Double { 1 + map.a * map.a + map.b * map.b }

        func world(_ x: Double, _ y: Double) -> WorldPoint {
            guard let camera else { return WorldPoint(x: x, y: y) }
            return camera.worldPoint(at: ViewPoint(x: x / camera.pixelsPerPoint, y: y / camera.pixelsPerPoint))
        }

        func inside(_ n: Int, _ world: WorldPoint) -> Bool {
            let rect = placed[n].sprite.rect, anchor = map.projection.worldPoint(of: placed[n].model.grid)
            let x = world.x - anchor.x - Double(rect.x), y = world.y - anchor.y - Double(rect.y)
            return x > 0 && y > 0 && x < Double(rect.width) && y < Double(rect.height)
        }

        /// Whether sprite `n` shows at `world` against the ground: no ground on the ray, or its model at least as
        /// near as the ground less the bias.
        func shows(_ n: Int, _ world: WorldPoint, _ ground: (surface: Surface?, height: Double)) -> Bool {
            guard ground.surface != nil else { return true }
            return (placed[n].model.height(at: world, on: map.projection, centred: centred) - ground.height) * along + ElevationSpriteGPUTests.bias >= 0
        }

        func key(_ world: WorldPoint) -> Key {
            let ground = map.hit(at: world)
            var shown: Int?
            for n in placed.indices where inside(n, world) && shows(n, world, ground) {
                shown = shown == nil ? n : -1
            }
            return Key(surface: ground.surface, sprite: shown)
        }

        func color(_ key: Key) -> RGBA8 {
            if let sprite = key.sprite, sprite >= 0 { return placed[sprite].color }
            return ElevationGPUTests.color(of: key.surface)
        }
    }

    struct Judged {
        var judged = 0
        var wrong = 0
        var strayed = 0
        /// Per sprite: judged pixels inside its rectangle that show it, and that the ground hides.
        var shown: [Int]
        var hidden: [Int]
    }

    /// How `image` compares with the scan: a pixel the scan is sure of (one key at the centre and all around it)
    /// is its key's colour exactly; a pixel near an edge or a cut is one of the colours that meet there.
    static func judge(_ image: PixelImage, _ scan: Scan) throws -> Judged {
        var result = Judged(shown: scan.placed.map { _ in 0 }, hidden: scan.placed.map { _ in 0 })
        for y in 0..<image.height {
            for x in 0..<image.width {
                let pixel = try #require(image[x, y])
                let centre = scan.world(Double(x) + 0.5, Double(y) + 0.5)
                let here = scan.key(centre)
                let near = Terrace.ring.map { scan.key(scan.world(Double(x) + 0.5 + $0.x, Double(y) + 0.5 + $0.y)) }
                guard here.sprite != -1, near.allSatisfy({ $0 == here }) else {
                    if pixel != scan.color(here) && !near.contains(where: { pixel == scan.color($0) }) { result.strayed += 1 }
                    continue
                }
                result.judged += 1
                if pixel != scan.color(here) { result.wrong += 1 }
                for n in scan.placed.indices where scan.inside(n, centre) {
                    if here.sprite == n { result.shown[n] += 1 } else { result.hidden[n] += 1 }
                }
            }
        }
        return result
    }

    static func scan(_ projection: GridProjection, _ placed: [Placed], camera: Camera? = nil) -> Scan {
        Scan(map: ElevationLayerGPUTests.terrace(projection), placed: placed, camera: camera)
    }

    static let places = [0, 3]

    // MARK: The row

    @Test(.requiresGPU) func `E-ELEV-5 a sprite behind a nearer raised tile is covered by it`() async throws {
        let renderers = try await ElevationLayerGPUTests.renderers()
        for kind in CorpusProjection.allCases {
            for p in Self.places {
                let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[p])
                for placed in [Self.behind(projection), Self.onTop(projection)] {
                    let scan = Self.scan(projection, placed)
                    for on in renderers {
                        let result = try Self.judge(try ElevationLayerGPUTests.render(Self.frame(projection, placed), on), scan)
                        #expect(result.wrong == 0 && result.strayed == 0, "\(kind) \(p) in \(on.passes): \(result)")
                        // The sprites behind a step: frame one's three and frame two's first, each cut by the ground.
                        for n in (placed[0].color == Self.color(0) ? [0, 1, 2] : [0]) {
                            #expect(result.hidden[n] > 20 && result.shown[n] > 20, "\(kind) \(p) sprite \(n): \(result.shown[n]) shown, \(result.hidden[n]) hidden")
                        }
                    }
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-ELEV-5 a sprite on a raised tile or in front of a step is drawn whole`() async throws {
        let renderers = try await ElevationLayerGPUTests.renderers()
        for kind in CorpusProjection.allCases {
            for p in Self.places {
                let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[p])
                let placed = Self.onTop(projection)
                let scan = Self.scan(projection, placed)
                for on in renderers {
                    let result = try Self.judge(try ElevationLayerGPUTests.render(Self.frame(projection, placed), on), scan)
                    #expect(result.wrong == 0 && result.strayed == 0, "\(kind) \(p) in \(on.passes): \(result)")
                    // The box on the raised top and the sprite in front of the step: nothing of them is hidden.
                    for n in [1, 2] {
                        #expect(result.hidden[n] == 0 && result.shown[n] > 50, "\(kind) \(p) sprite \(n): \(result.shown[n]) shown, \(result.hidden[n]) hidden")
                    }
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-PASS-4 E-ELEV-5 a raised frame with sprites renders the same bytes on both layouts`() async throws {
        let renderers = try await ElevationLayerGPUTests.renderers()
        #expect(renderers.map(\.passes) == [1, 2])
        for kind in CorpusProjection.allCases {
            for (p, place) in ElevationGPUTests.stepCases.enumerated() {
                let projection = try ElevationGPUTests.stepProjection(kind, place)
                for placed in [Self.behind(projection), Self.onTop(projection)] {
                    let images = try renderers.map { try ElevationLayerGPUTests.render(Self.frame(projection, placed), $0) }
                    #expect(images[0].bytes == images[1].bytes, "\(kind) \(p)")
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-PASS-4 control a fallback drawn without the sprites' depth differs from the reference path`() async throws {
        let renderers = try await ElevationLayerGPUTests.renderers()
        var nearest = RenderOptions()
        nearest.controls.spriteDepth = false
        for kind in CorpusProjection.allCases {
            let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[3])
            let frame = Self.frame(projection, Self.behind(projection))
            let reference = try ElevationLayerGPUTests.render(frame, renderers[0])
            // The comparison sees a fallback that loses the sprites' depth, and passes the one that keeps it.
            #expect(try ElevationLayerGPUTests.render(frame, renderers[1], options: nearest).bytes != reference.bytes, "\(kind)")
            #expect(try ElevationLayerGPUTests.render(frame, renderers[1]).bytes == reference.bytes, "\(kind)")
        }
    }

    /// The id map of `placed` against the scan: per sure pixel inside a sprite's rectangle, whether the sprite owns
    /// it exactly where the scan shows it.
    static func ownership(
        _ renderer: OffscreenRenderer, _ projection: GridProjection, _ placed: [Placed], options: RenderOptions = RenderOptions()
    ) throws -> (wrong: Int, hidden: Int, shown: Int, renderPasses: Int) {
        let scan = Self.scan(projection, placed)
        let capture = try renderer.capture(Self.frame(projection, placed), target: Self.target, options: options)
        let ids = IDMapGPUTests.ids(capture.idImage)
        var hidden = 0, shown = 0, wrong = 0
        for y in 0..<Self.target.height {
            for x in 0..<Self.target.width {
                let centre = scan.world(Double(x) + 0.5, Double(y) + 0.5)
                let here = scan.key(centre)
                guard Terrace.ring.allSatisfy({ scan.key(scan.world(Double(x) + 0.5 + $0.x, Double(y) + 0.5 + $0.y)) == here }) else { continue }
                let id = ids[y * Self.target.width + x]
                var owner: Int?
                if id > 0, case .sprite(let index) = capture.drawList.drawables[id - 1].source { owner = index }
                for n in placed.indices where scan.inside(n, centre) {
                    if here.sprite == n {
                        shown += 1
                        if owner != n { wrong += 1 }
                    } else {
                        hidden += 1
                        if owner == n { wrong += 1 }
                    }
                }
            }
        }
        return (wrong, hidden, shown, capture.counters.renderPasses)
    }

    @Test(.requiresGPU) func `E-ELEV-5 the id map gives a hidden sprite no pixel`() async throws {
        for (restrictions, passes) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeCapturingRenderer(restrictions: restrictions)
            for kind in CorpusProjection.allCases {
                let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[3])
                for placed in [Self.behind(projection), Self.onTop(projection)] {
                    let owned = try Self.ownership(renderer, projection, placed)
                    #expect(owned.renderPasses == passes)
                    #expect(owned.wrong == 0 && owned.hidden > 100 && owned.shown > 100, "\(kind) in \(passes): \(owned)")
                }
            }
        }
    }

    // MARK: Textured art and a range of several batches

    /// The name of sprite `n`'s page: one opaque colour, `color(n)`.
    static func page(_ n: Int) -> TextureID {
        TextureID("elev5-\(n)")
    }

    /// Installs the six sprites' pages on `renderer`.
    static func installPages(on renderer: OffscreenRenderer) throws {
        for n in 0..<6 {
            try renderer.setTexture(page(n), image: try TextureFixtures.image(width: 4, height: 4) { _, _ in color(n) })
        }
    }

    /// One renderer per pass layout with the pages installed, and the passes a frame takes on it.
    static func texturedRenderers() async throws -> [(renderer: OffscreenRenderer, passes: Int)] {
        let renderers = try await ElevationLayerGPUTests.renderers()
        for on in renderers {
            try installPages(on: on.renderer)
        }
        return renderers
    }

    /// The same sprites with their art on their pages instead of a colour: what the scan sees is unchanged.
    static func textured(_ placed: [Placed]) throws -> [Placed] {
        try placed.map { one in
            var sprite = one.sprite
            let n = try #require(sprite.order?.id)
            sprite.stack = [.layer(SpriteLayer(fill: .texture(page(n))))]
            return Placed(sprite: sprite, model: one.model, color: one.color)
        }
    }

    /// Every sprite in a batch of its own: one page per batch, or one instance per draw.
    static var split: [RenderOptions] {
        var pages = RenderOptions()
        pages.controls.batchTextures = 1
        var instances = RenderOptions()
        instances.controls.instancesPerDraw = 1
        return [pages, instances]
    }

    @Test(.requiresGPU) func `E-ELEV-5 textured sprites behind a step are covered where the scan says`() async throws {
        let renderers = try await Self.texturedRenderers()
        for kind in CorpusProjection.allCases {
            for p in Self.places {
                let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[p])
                for placed in [try Self.textured(Self.behind(projection)), try Self.textured(Self.onTop(projection))] {
                    let scan = Self.scan(projection, placed)
                    let frame = Self.frame(projection, placed)
                    // The sprite range binds the textured stage: its pages are one batch.
                    let plan = try renderers[0].renderer.plan(frame, target: Self.target)
                    let ranged = plan.batches.filter(\.fragmentDepth)
                    #expect(ranged.count == 1 && ranged.allSatisfy { $0.stage == .textured && $0.textures.count == 3 }, "\(kind) \(p): \(ranged)")
                    var images = [PixelImage]()
                    for on in renderers {
                        let image = try ElevationLayerGPUTests.render(frame, on)
                        images.append(image)
                        let result = try Self.judge(image, scan)
                        #expect(result.wrong == 0 && result.strayed == 0, "\(kind) \(p) in \(on.passes): \(result)")
                        // Frame one's boxed and boxless sprites behind a step, and frame two's box behind one, are cut.
                        for n in (placed[0].color == Self.color(0) ? [0, 1, 2] : [0]) {
                            #expect(result.hidden[n] > 20 && result.shown[n] > 20, "\(kind) \(p) sprite \(n): \(result.shown[n]) shown, \(result.hidden[n]) hidden")
                        }
                    }
                    #expect(images[0].bytes == images[1].bytes, "\(kind) \(p)")
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-ELEV-5 the id map gives a hidden textured sprite no pixel`() async throws {
        for (restrictions, passes) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeCapturingRenderer(restrictions: restrictions)
            try Self.installPages(on: renderer)
            for kind in CorpusProjection.allCases {
                let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[3])
                for placed in [try Self.textured(Self.behind(projection)), try Self.textured(Self.onTop(projection))] {
                    // In one batch, and each sprite in a batch of its own.
                    for options in [RenderOptions()] + Self.split {
                        let owned = try Self.ownership(renderer, projection, placed, options: options)
                        #expect(owned.renderPasses == passes)
                        #expect(owned.wrong == 0 && owned.hidden > 100 && owned.shown > 100, "\(kind) in \(passes): \(owned)")
                    }
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-ELEV-5 a sprite range of several batches reads each batch's own forms`() async throws {
        let renderers = try await Self.texturedRenderers()
        for kind in CorpusProjection.allCases {
            for p in Self.places {
                let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[p])
                // Coloured sprites split by instances; textured ones by pages and by instances.
                let coloured = Self.behind(projection), art = try Self.textured(coloured)
                for (placed, options) in [(coloured, Self.split[1]), (art, Self.split[0]), (art, Self.split[1])] {
                    let scan = Self.scan(projection, placed)
                    let frame = Self.frame(projection, placed)
                    do {
                        // Three sprites behind a step, three batches: the second and third start past the range's first draw.
                        let plan = try renderers[0].renderer.plan(frame, target: Self.target, options: options)
                        let ranged = plan.batches.filter(\.fragmentDepth)
                        #expect(ranged.count == 3 && ranged.first?.draws.lowerBound == plan.spriteDepthStart, "\(kind) \(p): \(plan.batches)")
                        var images = [PixelImage]()
                        for on in renderers {
                            let image = try ElevationLayerGPUTests.render(frame, on, options: options)
                            images.append(image)
                            let result = try Self.judge(image, scan)
                            #expect(result.wrong == 0 && result.strayed == 0, "\(kind) \(p) in \(on.passes): \(result)")
                            for n in [1, 2] {
                                #expect(result.hidden[n] > 20 && result.shown[n] > 20, "\(kind) \(p) sprite \(n): \(result.shown[n]) shown, \(result.hidden[n]) hidden")
                            }
                        }
                        // The split frame is the one-batch frame's bytes.
                        let whole = try ElevationLayerGPUTests.render(frame, renderers[0])
                        #expect(images[0].bytes == images[1].bytes && images[0].bytes == whole.bytes, "\(kind) \(p)")
                    }
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-ELEV-5 control with the sprite's depth forced nearest the sprite is painted over the cliff`() async throws {
        var nearest = RenderOptions()
        nearest.controls.spriteDepth = false
        let on = try #require(try await ElevationLayerGPUTests.renderers().first)
        for kind in CorpusProjection.allCases {
            let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[3])
            let placed = Self.behind(projection)
            let scan = Self.scan(projection, placed)
            // Today's order without the sprites' depth: every sprite over every tile in its way.
            let broken = try Self.judge(try ElevationLayerGPUTests.render(Self.frame(projection, placed), on, options: nearest), scan)
            #expect(broken.wrong > 200, "\(kind): \(broken)")
            // The control differs from the happy case in that alone.
            let held = try Self.judge(try ElevationLayerGPUTests.render(Self.frame(projection, placed), on), scan)
            #expect(held.wrong == 0 && held.strayed == 0, "\(kind): \(held)")
        }
    }

    @Test(.requiresGPU) func `E-ELEV-5 a quad, a bar and a sprite without a grid point stay drawn over terraces`() async throws {
        let renderers = try await ElevationLayerGPUTests.renderers()
        for kind in CorpusProjection.allCases {
            let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[2])
            var frame = ElevationLayerGPUTests.frame(projection, ElevationGPUTests.stepTiles())
            frame.quads = [
                Quad(x: 100, y: 40, width: 30, height: 30, color: .red),
                Quad(x: 120, y: 60, width: 30, height: 30, color: RGBA8(0, 0, 100, 128), blend: .premultipliedOver),
            ]
            frame.sprites = [Sprite(rect: PixelRect(x: 140, y: 70, width: 16, height: 16), layers: [SpriteLayer(fill: .color(.green))])]
            frame.bars = [Bar(anchor: .grid(GridPoint(i: 2, j: 0)), rect: PixelRect(x: -10, y: -4, width: 20, height: 4), fraction: 0.3, fill: .green, track: .red)]
            for on in renderers {
                // Every one of them is nearer than any tile: over the terrace wherever it stands (the stated limit).
                let image = try ElevationLayerGPUTests.render(frame, on)
                #expect(image.bytes == (try ElevationLayerGPUTests.render(frame, on, options: ElevationLayerGPUTests.noDepth)).bytes, "\(kind) in \(on.passes)")
                #expect(image[115, 50] == .red && image[110, 120] != .red && image[148, 78] == .green, "\(kind)")
            }
            // With them a sprite on the grid: they still are, and it is not.
            var mixed = frame
            mixed.sprites.append(Self.card(0, GridPoint(i: 1.5, j: 0.5), on: projection).sprite)
            let plan = try FramePlan(frame: mixed, target: Self.target, options: RenderOptions(), table: .empty)
            let start = try #require(plan.spriteDepthStart)
            #expect(plan.spriteDepths.filter { $0 == .nearest }.count == 2 && plan.spriteDepths.count == plan.draws.count - start)
        }
    }

    /// `count` squares of `side` pixels, apart, whose every pixel centre the scan finds on a cliff face and outside
    /// every sprite of the scan.
    static func cliffSquares(_ scan: Scan, count: Int, side: Int) -> [(x: Int, y: Int)] {
        var found = [(x: Int, y: Int)]()
        for y in stride(from: 0, to: Self.target.height - side, by: 2) {
            for x in stride(from: 0, to: Self.target.width - side, by: 2) where found.count < count {
                guard found.allSatisfy({ abs($0.x - x) > side + 2 || abs($0.y - y) > side + 2 }) else { continue }
                let onCliff = (0..<side * side).allSatisfy { cell in
                    let world = scan.world(Double(x + cell % side) + 0.5, Double(y + cell / side) + 0.5)
                    return scan.map.hit(at: world).surface?.top == false && !scan.placed.indices.contains { scan.inside($0, world) }
                }
                if onCliff { found.append((x, y)) }
            }
        }
        return found
    }

    @Test(.requiresGPU) func `E-ELEV-5 a bar, a sprite without a grid point and a screen sprite in a sprite range stay drawn over a cliff`() async throws {
        let renderers = try await ElevationLayerGPUTests.renderers()
        let side = 4
        for kind in CorpusProjection.allCases {
            let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[0])
            // A sprite on the grid behind a step opens the range; the three after it are in it.
            let grid = [Self.card(0, GridPoint(i: 1.5, j: 0.5), on: projection)]
            let squares = Self.cliffSquares(Self.scan(projection, grid), count: 3, side: side)
            try #require(squares.count == 3, "\(kind): \(squares)")
            func rect(_ n: Int) -> PixelRect {
                PixelRect(x: Float(squares[n].x), y: Float(squares[n].y), width: Float(side), height: Float(side))
            }
            var frame = Self.frame(projection, grid)
            frame.sprites.append(Sprite(rect: rect(0), layers: [SpriteLayer(fill: .color(.blue))]))
            frame.sprites.append(Sprite(rect: rect(1), layers: [SpriteLayer(fill: .color(RGBA8(200, 200, 0)))], space: .screen))
            frame.bars = [Bar(anchor: .world(WorldPoint(x: Double(squares[2].x), y: Double(squares[2].y))), rect: PixelRect(x: 0, y: 0, width: Float(side), height: Float(side)), fraction: 0.5, fill: .green, track: .red)]
            let plan = try FramePlan(frame: frame, target: Self.target, options: RenderOptions(), table: .empty)
            let start = try #require(plan.spriteDepthStart)
            // Every draw of the range but the grid sprite's is at the nearest depth: the shader's kind 0.
            #expect(start + plan.spriteDepths.count == plan.draws.count && plan.spriteDepths.count >= 4)
            #expect(plan.spriteDepths.filter { $0 != .nearest }.count == 1, "\(kind): \(plan.spriteDepths)")
            for on in renderers {
                let image = try ElevationLayerGPUTests.render(frame, on)
                let flat = try ElevationLayerGPUTests.render(frame, on, options: ElevationLayerGPUTests.noDepth)
                for (n, square) in squares.enumerated() {
                    for cell in 0..<side * side {
                        let x = square.x + cell % side, y = square.y + cell / side
                        // Whole over the cliff: the pixels of the render with no depth at all, none the cliff's.
                        let world = WorldPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                        #expect(image[x, y] == flat[x, y] && image[x, y] != ElevationGPUTests.color(of: Self.scan(projection, grid).map.hit(at: world).surface), "\(kind) \(n) at \(x), \(y) in \(on.passes)")
                    }
                }
                // The grid sprite is hidden where the cliff stands in front of it, so the range is in use.
                #expect(image.bytes != flat.bytes, "\(kind) in \(on.passes)")
            }
        }
    }

    // MARK: Edges

    @Test(.requiresGPU) func `E-ELEV-5 under a camera the sprite is covered where the scan says`() async throws {
        let renderers = try await ElevationLayerGPUTests.renderers()
        let camera = try Camera(scale: 0.75, translation: ViewPoint(x: -20.25, y: -10.5), pixelsPerPoint: 2)
        for kind in CorpusProjection.allCases {
            let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[0])
            for placed in [Self.behind(projection), Self.onTop(projection)] {
                let scan = Self.scan(projection, placed, camera: camera)
                for on in renderers {
                    let result = try Self.judge(try ElevationLayerGPUTests.render(Self.frame(projection, placed, camera: camera), on), scan)
                    #expect(result.wrong == 0 && result.strayed == 0, "\(kind) in \(on.passes): \(result)")
                    #expect(result.hidden.reduce(0, +) > 100 && result.shown.reduce(0, +) > 100, "\(kind): \(result)")
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-ELEV-5 the happy frame at lattice 4088 is covered where the scan says`() async throws {
        let base = 4088
        let renderers = try await ElevationLayerGPUTests.renderers()
        for kind in CorpusProjection.allCases {
            for p in [1, 3] {
                let place = ElevationGPUTests.stepCases[p]
                // The map seen from lattice (0, 0) is where the far map is drawn.
                let near = try ElevationGPUTests.stepProjection(kind, place)
                let shift = near.worldPoint(of: LatticePoint(i: base, j: base))
                let far = try ElevationPlanTests.projection(kind, zoom: place.zoom, origin: WorldPoint(x: 2 * near.origin.x - shift.x, y: 2 * near.origin.y - shift.y))
                let tiles = ElevationGPUTests.stepTiles().map { tile -> Tile in
                    var moved = tile
                    moved.at = LatticePoint(i: tile.at.i + base, j: tile.at.j + base)
                    return moved
                }
                for placed in [Self.behind(near), Self.onTop(near)] {
                    let moved = placed.map { one -> Placed in
                        var sprite = one.sprite
                        sprite.grid = sprite.grid.map { GridPoint(i: $0.i + Double(base), j: $0.j + Double(base), h: $0.h) }
                        return Placed(sprite: sprite, model: one.model, color: one.color)
                    }
                    let scan = Self.scan(near, placed)
                    for on in renderers {
                        let result = try Self.judge(try ElevationLayerGPUTests.render(Self.frame(far, moved, tiles: tiles), on), scan)
                        #expect(result.wrong == 0 && result.strayed == 0, "\(kind) \(p) in \(on.passes): \(result)")
                        #expect(result.hidden.reduce(0, +) > 50 && result.shown.reduce(0, +) > 100, "\(kind): \(result)")
                    }
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-ELEV-5 a culled frame with boxed sprites equals the draw-everything frame`() async throws {
        let snapshot = try LayerPlanTests.terraced()
        var random = SplitMix64(seed: 0x1A7E_0155)
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            for kind in CorpusProjection.allCases {
                let projection = try kind.grid()
                // A boxed sprite on every eighth tile of the map, standing on its top.
                var sprites = [Sprite]()
                for n in 0..<1024 {
                    let i = n % 32 * 8 + 3, j = n / 32 * 8 + 5
                    sprites.append(Sprite(
                        rect: PixelRect(x: -10, y: -40, width: 20, height: 44), layers: [SpriteLayer(fill: .color(Self.color(n % 6)))], order: SpriteOrder(id: n),
                        grid: GridPoint(i: Double(i) + 0.25, j: Double(j) + 0.25, h: Double(ElevationGPUTests.terrace(i, j))), box: SortBox(footprintI: 0.5, footprintJ: 0.5, height: 1.5)))
                }
                var shown = 0, ranged = 0
                // Seeded cameras until three are over the map (a random camera is off it as often as not).
                for index in 0..<12 where ranged < 3 {
                    let camera = try LayerPlanTests.randomCamera(projection, &random)
                    let frame = FrameDescription(clearColor: .magenta, sprites: sprites, projection: projection, tileLayers: [snapshot], camera: camera)
                    let culled = try renderer.render(frame, target: LayerPlanTests.cullTarget)
                    let instances = renderer.counters.instances
                    // The whole map is past E-LAYER-7's ceiling: a reference, not a camera, so the ceiling is off.
                    var everything = RenderOptions(visibleTileLimit: .max)
                    everything.controls.layerCulling = false
                    // Two depth ranges, the culled tiles' and the whole map's: the same bytes.
                    let whole = try renderer.render(frame, target: LayerPlanTests.cullTarget, options: everything)
                    #expect(try matchesExactly(culled, whole), "\(kind) camera \(index) in \(passCount)")
                    #expect(instances < renderer.counters.instances && renderer.counters.renderPasses == passCount)
                    // A camera over the map: the culled frame's range is its own, and it has a sprite range.
                    let culledPlan = try renderer.plan(frame, target: LayerPlanTests.cullTarget)
                    let wholePlan = try renderer.plan(frame, target: LayerPlanTests.cullTarget, options: everything)
                    if culledPlan.depthRange != nil {
                        ranged += 1
                        #expect(culledPlan.depthRange != wholePlan.depthRange && culledPlan.spriteDepthStart != nil, "\(kind) camera \(index)")
                    }
                    shown += culled.bytes.indices.filter { $0 % 4 == 0 && culled.bytes[$0] == 255 && culled.bytes[$0 + 2] >= 100 && culled.bytes[$0 + 2] <= 105 }.count
                }
                #expect(shown > 200 && ranged == 3, "\(kind): \(shown) sprite pixels, \(ranged) cameras over the map")
            }
        }
    }

    @Test(.requiresGPU) func `E-ELEV-5 art overhanging a box beside a raised tile is not cut at the outline`() async throws {
        let renderers = try await ElevationLayerGPUTests.renderers()
        for kind in [CorpusProjection.diamond48x28, .diamond2to1] {
            for p in Self.places {
                let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[p])
                // A box on the lower tile (2, 2), a twentieth of a tile in front of the raised (2, 1) and (1, 2), its
                // art 6 px past its outline: the ground behind its outline edge is less than half a level below it
                // along the ray, so a card half a level further back than the box is cut there.
                #expect(ElevationGPUTests.small[2][2] == 0 && ElevationGPUTests.small[1][2] == 2 && ElevationGPUTests.small[2][1] == 2)
                let placed = [Self.boxed(0, GridPoint(i: 2.05, j: 2.05), SortBox(footprintI: 0.5, footprintJ: 0.5, height: 1.5), overhang: 6, on: projection)]
                var scan = Self.scan(projection, placed)
                // The box's right outline edge: its corner of greatest i and least j, from its base to its top.
                let box = try #require(placed[0].model.box), grid = placed[0].model.grid
                let base = projection.worldPoint(of: GridPoint(i: grid.i + box.max.i, j: grid.j + box.min.j, h: grid.h + box.min.h))
                let top = projection.worldPoint(of: GridPoint(i: grid.i + box.max.i, j: grid.j + box.min.j, h: grid.h + box.max.h))
                func verdicts() -> (rows: Int, cut: Int) {
                    var rows = 0, cut = 0
                    for y in stride(from: top.y + 1, through: base.y - 1, by: 0.5) {
                        let inside = scan.key(WorldPoint(x: base.x - 0.3, y: y)), outside = scan.key(WorldPoint(x: base.x + 0.3, y: y))
                        rows += 1
                        if (inside.sprite == 0) != (outside.sprite == 0) { cut += 1 }
                    }
                    return (rows, cut)
                }
                // Across the outline the box and its art show or hide together; with the card through the grid point
                // the art beside the box is cut at another height.
                let held = verdicts()
                #expect(held.rows > 20 && held.cut <= 1, "\(kind) \(p): \(held)")
                scan.centred = false
                #expect(verdicts().cut > 4, "\(kind) \(p)")
                scan.centred = true
                for on in renderers {
                    let result = try Self.judge(try ElevationLayerGPUTests.render(Self.frame(projection, placed), on), scan)
                    #expect(result.wrong == 0 && result.strayed == 0 && result.hidden[0] > 20, "\(kind) \(p) in \(on.passes): \(result)")
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-ELEV-5 a sprite above every tile and one below the map`() async throws {
        let renderers = try await ElevationLayerGPUTests.renderers()
        for kind in CorpusProjection.allCases {
            let projection = try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[0])
            // Seven levels up over the middle of the map: nearer than every ground vertex. Two levels under the
            // ground past its far edge, its art over the edge: farther than every one, held at 1, so shown only
            // where no ground is.
            let placed = [
                Self.card(0, GridPoint(i: 2.5, j: 2.5, h: 7), on: projection),
                Self.card(1, GridPoint(i: 0.5, j: -1, h: -2), width: 0.5, levels: 2, below: 1, on: projection),
            ]
            let plan = try FramePlan(frame: Self.frame(projection, placed), target: Self.target, options: RenderOptions(), table: .empty)
            #expect(plan.spriteDepths.contains { $0.z < 0 } && plan.spriteDepths.contains { $0.z > 1 }, "\(kind): \(plan.spriteDepths.map(\.z))")
            let scan = Self.scan(projection, placed)
            for on in renderers {
                let result = try Self.judge(try ElevationLayerGPUTests.render(Self.frame(projection, placed), on), scan)
                #expect(result.wrong == 0 && result.strayed == 0, "\(kind) in \(on.passes): \(result)")
                #expect(result.hidden[0] == 0 && result.shown[0] > 50, "\(kind): \(result)")
                #expect(result.hidden[1] > 20 && result.shown[1] > 20, "\(kind): \(result)")
            }
        }
    }
}
