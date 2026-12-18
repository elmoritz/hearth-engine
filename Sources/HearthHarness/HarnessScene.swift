import Foundation
import HearthEngine

/// A named scene: the textures it needs and its frame as a function of an injected time.
///
/// One catalogue of these feeds the tests today and the viewer, the Previews and the benchmark app later (D19).
public struct HarnessScene: Sendable {
    /// The most state changes a frame of a scene may cost (E-BATCH-2): draw calls with the final stage, texture
    /// binds and pipeline binds, as `GPUCounters` reports them. A scene that needs more says so here, in a diff.
    public struct Budget: Sendable, Hashable {
        public var draws: Int
        public var textureBinds: Int
        public var pipelineBinds: Int

        public init(draws: Int, textureBinds: Int, pipelineBinds: Int) {
            self.draws = draws
            self.textureBinds = textureBinds
            self.pipelineBinds = pipelineBinds
        }

        /// Whether a frame that cost `counters` is within the budget.
        public func holds(_ counters: GPUCounters) -> Bool {
            counters.draws <= draws && counters.textureBinds <= textureBinds && counters.pipelineBinds <= pipelineBinds
        }
    }

    public let name: String
    public let target: RenderTarget
    public let textures: [CorpusEntry]
    public let budget: Budget
    /// What the scene is meant to show at every time, as statements its frame report is held to (D22 rule 4,
    /// E-PROOF-4). A scene that shows something a statement can say, says it here.
    public let intent: [IntentStatement]
    public let frame: @Sendable (EngineTime) -> FrameDescription

    public init(
        name: String, target: RenderTarget, textures: [CorpusEntry], budget: Budget, intent: [IntentStatement] = [],
        frame: @escaping @Sendable (EngineTime) -> FrameDescription
    ) {
        self.name = name
        self.target = target
        self.textures = textures
        self.budget = budget
        self.intent = intent
        self.frame = frame
    }

    /// Registers the scene's textures with `renderer`. Once per renderer is enough.
    public func load(into renderer: OffscreenRenderer) throws(EngineError) {
        for entry in textures {
            try renderer.setTexture(entry.textureID, image: entry.image)
        }
    }

    public func render(at time: EngineTime, with renderer: OffscreenRenderer) throws(EngineError) -> PixelImage {
        try renderer.render(frame(time), target: target)
    }

    /// Every scene, registered once.
    public static func catalogue() throws(EngineError) -> [HarnessScene] {
        var scenes = [try postcard(), bars, try overlay(), try parts(), try depth()]
        for projection in CorpusProjection.allCases {
            scenes.append(try grid(projection))
        }
        scenes += [try tilesFlat(), try tilesTerrace(), try tilesFlatLayered()]
        return scenes
    }

    /// The projection of the tile scenes: the 2:1 diamond. The three test projections have their tile tests
    /// (E-TILE-1..5, E-ELEV-1..3); a scene is there to be rendered by hand and looked at, one picture each.
    public static let tilesProjection = CorpusProjection.diamond2to1
    /// The clear colour of the tile scenes, the catalogue's usual one. No tile surface of either scene has it.
    public static let tilesGround = RGBA8(24, 32, 56)

    /// Where lattice (0, 0) lies in the target of a tile scene of `side` by `side` tiles, and the target: the
    /// map on the ground 16 pixels inside every edge. A tile raised by `level` stays under the top edge while
    /// `level` is at most `i + j`, which the terrace's map keeps.
    static func tilesLayout(side: Int) -> (origin: (x: Int, y: Int), target: RenderTarget) {
        let kind = tilesProjection
        return ((side * kind.tileWidth / 2 + 16, 16), RenderTarget(width: side * kind.tileWidth + 32, height: side * kind.tileHeight + 32))
    }

    /// The side of `tiles-flat`'s ground, in tiles.
    public static let tilesFlatSide = 4
    /// The overlay of `tiles-flat`: a colour at alpha 0.5, premultiplied.
    public static let tilesFlatOverlay = RGBA8(255, 220, 60, 128).premultiplied()
    /// The tiles of `tiles-flat` that carry the overlay. No two of them touch, not even at a corner.
    public static let tilesFlatOverlaid = [LatticePoint(i: 0, j: 0), LatticePoint(i: 3, j: 1), LatticePoint(i: 1, j: 3)]
    /// The tile of `tiles-flat` that is in a crossfade, and the number of the tile it fades to.
    public static let tilesFlatFading = LatticePoint(i: 1, j: 1)
    public static let tilesFlatFadeTo = 16
    /// The tile of `tiles-flat` that is dimmed, and by how much.
    public static let tilesFlatDimmed = LatticePoint(i: 2, j: 2)
    public static let tilesFlatDim: Float = 0.5

    /// How far `tiles-flat`'s crossfade is at `time`: a triangle wave of four seconds that is half way at time
    /// 0, at its target at 1, half way back at 2 and at its own ground at 3.
    public static func tilesFlatProgress(at time: EngineTime) -> Float {
        // The distance round the loop from the quarter where the wave peaks, at most a half, doubled.
        Float(2 * abs(0.5 - abs(time.phase(period: 4) - 0.25)))
    }

    /// The name of the page of numbered tile `number` in `tiles-flat`.
    public static func tilesFlatPage(_ number: Int) -> String {
        "tiles/flat/\(number)"
    }

    /// The first tiles of the catalogue: a 4x4 ground of numbered tiles on the 2:1 diamond, tile (i, j) the
    /// frame's tile `j * 4 + i` with that number. Three tiles that do not touch carry a colour overlay at alpha
    /// 0.5, one is dimmed and one is in a crossfade to another numbered tile, its progress a function of the
    /// time (`tilesFlatProgress(at:)`). Tiles only: no quad, sprite, bar or layer.
    ///
    /// Sixteen pages are one bound set, so the ground is one opaque draw; the crossfade's target and the
    /// overlays are a second.
    public static func tilesFlat() throws(EngineError) -> HarnessScene {
        let parts = try tilesFlatParts()
        let ground = parts.ground
        let intent = parts.regions + ground.indices.map { IntentStatement.visible("tile:\($0)") } + [.draws(atMost: 2)]
        let fading = tilesFlatFading.j * tilesFlatSide + tilesFlatFading.i
        let budget = Budget(draws: 3, textureBinds: 17, pipelineBinds: 3)
        let lattice = parts.lattice
        return HarnessScene(name: "tiles-flat", target: parts.target, textures: parts.textures, budget: budget, intent: intent) {
            [ground] time in
            var tiles = ground
            tiles[fading].crossfade = tilesFlatCrossfade(at: time)
            return FrameDescription(clearColor: tilesGround, projection: lattice, tiles: tiles)
        }
    }

    /// The crossfade of `tiles-flat`'s fading tile at `time`.
    static func tilesFlatCrossfade(at time: EngineTime) -> Tile.Crossfade {
        Tile.Crossfade(to: .texture(TextureID(tilesFlatPage(tilesFlatFadeTo))), progress: tilesFlatProgress(at: time))
    }

    /// What `tiles-flat` and its layered twin share: the target, the projection, the pages, the 16 tiles with
    /// their overlays and dim but no crossfade, row by row, and the statements on the overlays' colours.
    static func tilesFlatParts() throws(EngineError) -> (
        target: RenderTarget, lattice: GridProjection, textures: [CorpusEntry], ground: [Tile], regions: [IntentStatement]
    ) {
        let kind = tilesProjection
        let side = tilesFlatSide
        let (origin, target) = tilesLayout(side: side)
        let lattice = try kind.grid(origin: WorldPoint(x: Double(origin.x), y: Double(origin.y)))
        var textures = [CorpusEntry]()
        for number in Array(0..<side * side) + [tilesFlatFadeTo] {
            textures.append(CorpusEntry(name: tilesFlatPage(number), image: try SyntheticCorpus.numberedTile(number, projection: kind)))
        }
        var ground = [Tile]()
        var regions = [IntentStatement]()
        for j in 0..<side {
            for i in 0..<side {
                let at = LatticePoint(i: i, j: j)
                let number = j * side + i
                let overlaid = tilesFlatOverlaid.contains(at)
                ground.append(
                    Tile(
                        at: at, fill: .texture(TextureID(tilesFlatPage(number))), overlay: overlaid ? .color(tilesFlatOverlay) : nil,
                        dim: at == tilesFlatDimmed ? tilesFlatDim : 0))
                if overlaid {
                    // The overlay over the tile's own colour, where the tile shows nothing else: on its centre
                    // line, between its top corner and its digits.
                    let region = tilesFlatRegion(of: at)
                    let shown = tilesFlatOverlay.composited(over: SyntheticCorpus.muted[number % SyntheticCorpus.muted.count])
                    regions.append(.regionColor(x: region.x, y: region.y, width: region.width, height: region.height, shown, tolerance: 1))
                }
            }
        }
        return (target, lattice, textures, ground, regions)
    }

    /// `tiles-flat` drawn through retained layers (HE-146): its fifteen still tiles as one tile layer, their
    /// overlays as one overlay layer of the same colour (E-LAYER-8), and the tile in a crossfade, whose progress
    /// follows the time, as the one loose tile. It renders the bytes of `tiles-flat` at every time (E-LAYER-1,
    /// E-LAYER-8), so it has no reference of its own. Its report lists `layer:0:<i>,<j>`, `tile:0` and
    /// `overlay:0:<i>,<j>` drawables.
    ///
    /// Both layers are made once, here: a snapshot is equal only to itself, and a scene is one function of its
    /// time (E-HAR-2).
    public static func tilesFlatLayered() throws(EngineError) -> HarnessScene {
        let parts = try tilesFlatParts()
        let side = tilesFlatSide
        let bounds = GridBounds(i: 0...side - 1, j: 0...side - 1)
        var still = parts.ground
        let fading = still.remove(at: tilesFlatFading.j * side + tilesFlatFading.i)
        let overlays = still.compactMap { tile in tile.overlay.map { Tile(at: tile.at, fill: $0) } }
        let groundLayer = try TileLayer(bounds: bounds).edit(setting: still.map { tile in
            var plain = tile
            plain.overlay = nil
            return plain
        })
        let overlayLayer = try TileLayer(bounds: bounds).edit(setting: overlays)
        // An overlay tile covers its ground tile's whole outline, so that ground tile is behind it rather than
        // visible; every other ground tile, the loose tile and each overlay tile is visible.
        func name(_ list: String, _ at: LatticePoint) -> String { "\(list):0:\(at.i),\(at.j)" }
        let shown = still.filter { $0.overlay == nil }.map { IntentStatement.visible(name("layer", $0.at)) }
        let covered = overlays.flatMap { tile -> [IntentStatement] in
            [.visible(name("overlay", tile.at)), .inFront(name("overlay", tile.at), of: name("layer", tile.at))]
        }
        let intent = parts.regions + shown + [.visible("tile:0")] + covered + [.draws(atMost: 2)]
        let budget = Budget(draws: 3, textureBinds: 17, pipelineBinds: 3)
        let lattice = parts.lattice
        return HarnessScene(
            name: "tiles-flat-layered", target: parts.target, textures: parts.textures, budget: budget, intent: intent
        ) { time in
            var loose = fading
            loose.crossfade = tilesFlatCrossfade(at: time)
            return FrameDescription(
                clearColor: tilesGround, projection: lattice, tiles: [loose], tileLayers: [groundLayer], overlayLayers: [overlayLayer])
        }
    }

    /// The rectangle of `tiles-flat`'s target in which the tile at `at` shows its ground colour and nothing
    /// else: eight by four pixels on the tile's vertical centre line, four rows under its top corner, inside
    /// the outline and above the digits of its number.
    public static func tilesFlatRegion(of at: LatticePoint) -> (x: Int, y: Int, width: Int, height: Int) {
        let kind = tilesProjection
        let origin = tilesLayout(side: tilesFlatSide).origin
        return (origin.x + at.i * kind.axisI.x + at.j * kind.axisJ.x - 4, origin.y + at.i * kind.axisI.y + at.j * kind.axisJ.y + 4, 8, 4)
    }

    /// The levels of `tiles-terrace`, `terraceLevels[j][i]` that of tile (i, j): a 6x6 map with steps of one
    /// to three levels in every direction, a pit, a ridge and single raised tiles. E-ELEV-2 judges the same map.
    public static let terraceLevels: [[Int]] = [
        [0, 0, 1, 1, 3, 0],
        [0, 2, 2, 1, 3, 0],
        [1, 2, 0, 0, 0, 1],
        [3, 3, 0, 2, 1, 1],
        [0, 3, 1, 2, 0, 0],
        [1, 0, 0, 3, 2, 1],
    ]

    /// The colour of the top of the terrace's tile (i, j). No two surfaces of the map share a colour, so a
    /// pixel of a render names the surface it shows. Outside the map the bytes wrap.
    public static func terraceTopColor(_ i: Int, _ j: Int) -> RGBA8 {
        RGBA8(UInt8(truncatingIfNeeded: 60 &+ 30 &* i), UInt8(truncatingIfNeeded: 250 &- 30 &* j), 200)
    }

    /// The colour of the cliff of the terrace's tile (i, j), every face of it.
    public static func terraceCliffColor(_ i: Int, _ j: Int) -> RGBA8 {
        RGBA8(UInt8(truncatingIfNeeded: 40 &+ 20 &* i), UInt8(truncatingIfNeeded: 40 &+ 20 &* j), 30)
    }

    /// The terrace's 36 tiles row by row, tile (i, j) the `j * 6 + i`th: its top in its colour at its level,
    /// and with `cliffs` its cliff in its own colour (without them the steps show what is behind, the controls').
    public static func terraceTiles(cliffs: Bool = true) -> [Tile] {
        var tiles = [Tile]()
        for (j, row) in terraceLevels.enumerated() {
            for (i, level) in row.enumerated() {
                tiles.append(
                    Tile(
                        at: LatticePoint(i: i, j: j), fill: .color(terraceTopColor(i, j)), level: level,
                        cliff: cliffs ? .color(terraceCliffColor(i, j)) : nil))
            }
        }
        return tiles
    }

    /// The tile of `tiles-terrace` whose light follows the time: the nearest one.
    public static let terraceLit = LatticePoint(i: 5, j: 5)

    /// How much `terraceLit` is dimmed at `time`: nothing at time 0, rising to a half over four seconds.
    public static func terraceDim(at time: EngineTime) -> Float {
        Float(0.5 * time.phase(period: 4))
    }

    /// A terrace to look at: the 6x6 map of `terraceLevels` on the 2:1 diamond, every top and every cliff in a
    /// colour of its own, tile (i, j) the frame's tile `j * 6 + i`. Tiles only, so nothing blended stands
    /// behind a raised tile. Tops and faces are colours: one opaque draw.
    ///
    /// The map stands still. A catalogue scene is a function of its time (E-HAR-2), so one tile's `dim`
    /// follows it (`terraceLit`, `terraceDim(at:)`), and is 0 at time 0: the picture of time 0 is the map in
    /// its colours and nothing else.
    public static func tilesTerrace() throws(EngineError) -> HarnessScene {
        let side = terraceLevels.count
        let (origin, target) = tilesLayout(side: side)
        let lattice = try tilesProjection.grid(origin: WorldPoint(x: Double(origin.x), y: Double(origin.y)))
        let ground = terraceTiles()
        let lit = terraceLit.j * side + terraceLit.i
        // A tile three levels up hides the tile a step behind it on both axes: the whole top of one that is one
        // level up, part of the cliff of one as high as itself. By their places in the frame: tile (4, 1) over
        // (3, 0), (1, 4) over (0, 3) and (3, 5) over (2, 4). The far corner tile is not among the visible ones:
        // the top of (1, 1), two levels up, lies exactly over it.
        let intent: [IntentStatement] = [
            .inFront("tile:10", of: "tile:3"), .inFront("tile:25", of: "tile:18"), .inFront("tile:33", of: "tile:26"),
            .visible("tile:5"), .visible("tile:10"), .visible("tile:35"), .draws(atMost: 1),
        ]
        let budget = Budget(draws: 2, textureBinds: 0, pipelineBinds: 2)
        return HarnessScene(name: "tiles-terrace", target: target, textures: [], budget: budget, intent: intent) { [ground] time in
            var tiles = ground
            tiles[lit].dim = terraceDim(at: time)
            return FrameDescription(clearColor: tilesGround, projection: lattice, tiles: tiles)
        }
    }

    /// A box of the grid scenes: its footprint and height (one of `SyntheticCorpus.boxes`), the grid point its
    /// ground corner stands on, the id of its order key and the hue it is painted in.
    public struct GridBox: Sendable, Equatable {
        public let i: Int
        public let j: Int
        public let height: Int
        public let at: GridPoint
        public let id: Int
        /// The colour of its top. No two boxes share one, so a pixel of a render names its box.
        public let hue: RGBA8

        /// What the box is drawn in: its hue on top, two shades of it on the sides and a darker edge.
        public var paint: BoxPaint { .shaded(hue) }
    }

    /// The boxes of every grid scene, as they are submitted: nearest first. A 2x2 with a 1x1 on both diagonals
    /// and a 1x3 wall with a 1x1 in front of it and behind it (E-SORT-3's named cases that need no box sort).
    ///
    /// Each has a hue of its own, six of the eight colours of the Okabe-Ito palette, which a reader with any
    /// common colour-vision deficiency tells apart: without them two boxes that touch read as one shape and a
    /// tall box as two stacked ones (the owner's review of the first references, HE-106). Black is no hue and
    /// yellow is the marker's.
    public static let gridBoxes = [
        GridBox(i: 1, j: 1, height: 1, at: GridPoint(i: 5, j: 5), id: 6, hue: RGBA8(0, 114, 178)),
        GridBox(i: 2, j: 2, height: 1, at: GridPoint(i: 3, j: 3), id: 5, hue: RGBA8(204, 121, 167)),
        GridBox(i: 1, j: 1, height: 1, at: GridPoint(i: 2, j: 2), id: 4, hue: RGBA8(0, 158, 115)),
        GridBox(i: 1, j: 1, height: 1, at: GridPoint(i: 2, j: 1), id: 3, hue: RGBA8(213, 94, 0)),
        GridBox(i: 1, j: 3, height: 2, at: GridPoint(i: 1, j: 0), id: 2, hue: RGBA8(86, 180, 233)),
        GridBox(i: 1, j: 1, height: 1, at: GridPoint(i: 0, j: 0), id: 1, hue: RGBA8(230, 159, 0)),
    ]

    /// The id of the grid scenes' marker: above every box's, so that it is on top of a box at its own depth.
    public static let gridMarkerID = 7
    /// The colour of the grid scenes' marker: no face of a box and not the ground.
    public static let gridMarkerColor = RGBA8(255, 220, 60)
    /// The ground of the grid scenes: their clear colour.
    public static let gridGround = RGBA8(24, 32, 56)
    /// The colour of the lattice lines on that ground: the same blue, a little lighter, so they stay faint.
    public static let gridLine = RGBA8(44, 56, 88)
    /// The band of the ground's lines: under band 0, where everything that stands on the grid is ordered.
    public static let gridGroundBand = -1

    /// Where grid (0, 0, 0) lies in a grid scene's target, and the target: the boxes 16 pixels inside its left
    /// and top edge.
    static func gridLayout(_ projection: CorpusProjection) -> (origin: (x: Int, y: Int), target: RenderTarget) {
        switch projection {
        case .diamond48x28: ((64, 30), RenderTarget(width: 160, height: 216))
        case .diamond2to1: ((80, 32), RenderTarget(width: 200, height: 240))
        case .orthogonal: ((16, 48), RenderTarget(width: 224, height: 256))
        }
    }

    /// Where the grid scenes' marker stands at `time`: it walks the free row `j = 2` from `i = 3` to `i = 5`
    /// once every four seconds.
    public static func gridMarker(at time: EngineTime) -> GridPoint {
        GridPoint(i: 3 + 2 * time.phase(period: 4), j: 2)
    }

    /// What stands on a grid: boxes of the corpus's shapes at grid points of `projection`, a marker walking a
    /// free row, and the lattice's lines on the ground under them. The same points on each of the three test
    /// projections, so the projection is all that differs between the three scenes.
    ///
    /// Every sprite stands on its grid point (`Sprite.grid`, its rectangle relative to it) and has a key without
    /// a depth, so the order is the projection's (`GridProjection.depth(of:)`, E-GRID-5); they are submitted
    /// nearest first, so the keys, not the list, say what is on top. The points are chosen so that the depth of
    /// a box's ground corner orders every pair that overlaps on screen; the box sort (#24) is what orders boxes
    /// in general. The ground's lines are one sprite of the target's size on grid (0, 0, 0), in a band of its
    /// own under everything else. Each box is a page of its own, painted in its hue with a darker edge
    /// (`GridBox.paint`): synthetic textures of this scene, not entries of the corpus. Everything is blended,
    /// seven pages: one draw.
    public static func grid(_ projection: CorpusProjection) throws(EngineError) -> HarnessScene {
        let (origin, target) = gridLayout(projection)
        let lattice = try projection.grid(origin: WorldPoint(x: Double(origin.x), y: Double(origin.y)))
        var textures = [CorpusEntry]()
        var boxes = [Sprite]()
        for box in gridBoxes {
            // The scene's own name, as every scene names its pages: one page per box, since each has its paint.
            let name = "grid/\(projection.rawValue)/\(box.id)-\(box.i)x\(box.j)x\(box.height)"
            let drawn = try SyntheticCorpus.box(footprint: (box.i, box.j), height: box.height, projection: projection, paint: box.paint)
            textures.append(CorpusEntry(name: name, image: drawn.image))
            // The image's ground corner on the grid point: the rectangle is relative to it.
            let rect = PixelRect(
                x: Float(-drawn.anchorX), y: Float(-drawn.anchorY), width: Float(drawn.image.width), height: Float(drawn.image.height))
            boxes.append(
                Sprite(rect: rect, layers: [SpriteLayer(fill: .texture(TextureID(name)))], order: SpriteOrder(id: box.id), grid: box.at))
        }
        // The ground: the lattice's lines over the whole target, its pixel at the origin on grid (0, 0, 0).
        let groundName = "grid/\(projection.rawValue)/ground"
        textures.append(
            CorpusEntry(
                name: groundName,
                image: try SyntheticCorpus.latticeLines(projection, origin: origin, width: target.width, height: target.height, color: gridLine)))
        let ground = Sprite(
            rect: PixelRect(x: Float(-origin.x), y: Float(-origin.y), width: Float(target.width), height: Float(target.height)),
            layers: [SpriteLayer(fill: .texture(TextureID(groundName)))], order: SpriteOrder(band: gridGroundBand, id: 0),
            grid: GridPoint(i: 0, j: 0))
        // By place in the frame: the marker is sprite 0, the boxes follow as `gridBoxes` lists them and the
        // ground is last.
        var intent: [IntentStatement] = [.inFront("sprite:3", of: "sprite:4")]
        if projection != .orthogonal {
            // On a diamond the wall hides part of the hut behind it and the 2x2 part of the hut on its far
            // diagonal; seen from the front, as on the orthogonal grid, those stand side by side.
            intent += [
                .inFront("sprite:1", of: "sprite:2"), .inFront("sprite:2", of: "sprite:3"), .inFront("sprite:4", of: "sprite:5"),
                .inFront("sprite:5", of: "sprite:6"),
            ]
        }
        intent += (0...gridBoxes.count + 1).map { IntentStatement.visible("sprite:\($0)") }
        intent.append(.draws(atMost: 1))
        let budget = Budget(draws: 2, textureBinds: 7, pipelineBinds: 2)
        return HarnessScene(
            name: "grid-\(projection.rawValue)", target: target, textures: textures, budget: budget, intent: intent
        ) { [boxes, ground] time in
            let marker = Sprite(
                rect: PixelRect(x: -4, y: -8, width: 8, height: 8), layers: [SpriteLayer(fill: .color(gridMarkerColor))],
                order: SpriteOrder(id: gridMarkerID), grid: gridMarker(at: time))
            return FrameDescription(clearColor: gridGround, sprites: [marker] + boxes + [ground], projection: lattice)
        }
    }

    /// The flipbook of `depth`'s rig: the four columns of its sheets, once a second.
    public static let depthWalk = PartMotion.frames(count: 4, period: 1)

    /// What is ordered: every sprite has a key and they are submitted out of order. A rear building whose
    /// glow a front building hides, a third building at the front one's depth (the id decides), a fence in two
    /// slices of one page with an animal walking between them, and a rig of two sheets that turns to face the
    /// other way every two seconds. Everything is blended, five pages: one draw.
    public static func depth() throws(EngineError) -> HarnessScene {
        let building = try TextureFixtures.premultiplied(try TextureFixtures.square(size: 24, margin: 3, color: RGBA8(150, 110, 80)))
        let animal = try TextureFixtures.premultiplied(try TextureFixtures.square(size: 8, margin: 1, color: RGBA8(240, 240, 230)))
        // One page, two slices: the back edge of the fence in the left half, the front edge in the right.
        let fence = try TextureFixtures.image(width: 64, height: 24) { x, y in
            let rail = x < 32 ? y < 12 && (y % 6 < 2 || x % 8 < 2) : y >= 12 && (y % 6 < 2 || x % 8 < 2)
            return rail ? RGBA8(120, 80, 40) : .clear
        }
        let coat = try TextureFixtures.image(width: 32, height: 16) { x, y in
            (x % 8 + y % 8) % 3 == 0 ? RGBA8(200, 40, 40, 128).premultiplied() : .clear
        }
        let textures = [
            CorpusEntry(name: "depth/building", image: building), CorpusEntry(name: "depth/animal", image: animal),
            CorpusEntry(name: "depth/fence", image: fence),
            CorpusEntry(name: "depth/body", image: try SyntheticCorpus.numberedSheet(columns: 4, rows: 2, cellWidth: 8, cellHeight: 8)),
            CorpusEntry(name: "depth/coat", image: coat),
        ]
        let budget = Budget(draws: 2, textureBinds: 5, pipelineBinds: 2)
        // The buildings by their place in the list below: the keys put 4 over 5 (one depth, the greater id) and
        // 5 over 6, the rear one, whatever the order they are submitted in.
        let intent: [IntentStatement] = [
            .inFront("sprite:5", of: "sprite:6"), .inFront("sprite:4", of: "sprite:5"), .visible("sprite:6"), .visible("sprite:0"),
            .draws(atMost: 1),
        ]
        return HarnessScene(
            name: "depth", target: RenderTarget(width: 128, height: 64), textures: textures, budget: budget, intent: intent
        ) { time in
            func building(x: Float, depth: Float, id: Int, light: Float) -> Sprite {
                Sprite(
                    rect: PixelRect(x: x, y: 8, width: 24, height: 24),
                    layers: [
                        SpriteLayer(fill: .texture("depth/building")),
                        SpriteLayer(fill: .color(RGBA8(96, 80, 0)), kind: .glow, intensity: light),
                    ],
                    order: SpriteOrder(band: 10, depth: depth, id: id))
            }
            func slice(_ column: Int, depth: Float) -> Sprite {
                Sprite(
                    rect: PixelRect(x: 72, y: 8, width: 32, height: 24),
                    layers: [SpriteLayer(fill: .texture("depth/fence"), pose: .cell(column: column, count: 2))],
                    order: SpriteOrder(band: 10, depth: depth, id: 10, part: column))
            }
            let walk = Float(time.phase(period: 4) * 16)
            let rig = SpriteRig(
                rect: PixelRect(x: 56, y: 40, width: 16, height: 16), columns: 4, rows: 2, column: depthWalk.column(at: time),
                row: time.phase(period: 4) < 0.5 ? 0 : 1,
                layers: [SpriteRig.Layer(sheet: .texture("depth/body")), SpriteRig.Layer(sheet: .texture("depth/coat"), alpha: 0.75)],
                order: SpriteOrder(band: 10, depth: 6, id: 20))
            // Submitted nearest first: the keys, not this list, say what is on top.
            return FrameDescription(clearColor: RGBA8(24, 32, 56), sprites: [
                rig.sprite,
                slice(1, depth: 5),
                Sprite(
                    rect: PixelRect(x: 76 + walk, y: 16, width: 8, height: 8), layers: [SpriteLayer(fill: .texture("depth/animal"))],
                    order: SpriteOrder(band: 10, depth: 4, id: 11)),
                slice(0, depth: 3),
                building(x: 36, depth: 2, id: 3, light: 0),
                building(x: 20, depth: 2, id: 2, light: 0.5),
                building(x: 8, depth: 1, id: 1, light: Float(0.5 + 0.5 * time.phase(period: 2))),
            ])
        }
    }

    /// The spin of `parts`: one turn in nine seconds.
    public static let partsSpin = PartMotion.spin(degreesPerSecond: 40)
    /// The sway of `parts`: ten degrees either way, every three seconds, starting at rest.
    public static let partsSway = PartMotion.sway(amplitudeDegrees: 10, period: 3, phase: 0)
    /// The flipbook of `parts`: the eight cells of its sheet, once a second.
    public static let partsFlipbook = PartMotion.frames(count: 8, period: 1)

    /// What moves: a blade that spins about its centre, one that sways about a point near its foot, a flipbook
    /// of the 8-cell numbered sheet, and the same flipbook mirrored in place. Every pose is `PartMotion` at the
    /// injected time; the blades never reach the flipbooks' corner.
    public static func parts() throws(EngineError) -> HarnessScene {
        let blade = try TextureFixtures.premultiplied(try TextureFixtures.square(size: 32, margin: 6, color: RGBA8(220, 180, 60)))
        let textures = [
            CorpusEntry(name: "parts/blade", image: blade),
            CorpusEntry(name: "parts/sheet", image: try SyntheticCorpus.numberedSheet(columns: 8, rows: 1, cellWidth: 16, cellHeight: 16)),
        ]
        let budget = Budget(draws: 2, textureBinds: 2, pipelineBinds: 2)
        return HarnessScene(name: "parts", target: RenderTarget(width: 128, height: 64), textures: textures, budget: budget) { time in
            let cell = SpriteLayer(fill: .texture("parts/sheet"), pose: partsFlipbook.pose(at: time, pivot: CanvasPoint(x: 0, y: 0)))
            return FrameDescription(clearColor: RGBA8(24, 32, 56), sprites: [
                Sprite(
                    rect: PixelRect(x: 8, y: 16, width: 32, height: 32),
                    layers: [SpriteLayer(fill: .texture("parts/blade"), pose: partsSpin.pose(at: time, pivot: CanvasPoint(x: 16, y: 16)))]),
                Sprite(
                    rect: PixelRect(x: 52, y: 16, width: 32, height: 32),
                    layers: [SpriteLayer(fill: .texture("parts/blade"), pose: partsSway.pose(at: time, pivot: CanvasPoint(x: 16, y: 28)))]),
                Sprite(rect: PixelRect(x: 96, y: 8, width: 16, height: 16), layers: [cell]),
                Sprite(rect: PixelRect(x: 96, y: 36, width: 16, height: 16), layers: [cell], mirrorAxis: 8),
            ])
        }
    }

    /// What is blended: the swatch chart as the ground truth of colour, then an alpha ramp, a soft-edged sprite
    /// at half a pixel and magnified, a half-transparent bar that moves with time, a light (alpha 0, added) and
    /// three sprites (layers with a slot and a glow, a silhouette, a tinted, faded and desaturated one), all over
    /// mid-grey. The postcard stays opaque, so a test can still add an opaque quad to it.
    public static func overlay() throws(EngineError) -> HarnessScene {
        let ramp = try TextureFixtures.premultiplied(try SyntheticCorpus.alphaRamp(width: 256, height: 8))
        let sprite = try TextureFixtures.premultiplied(try TextureFixtures.square(size: 16, margin: 3, color: .red))
        let textures = [
            CorpusEntry(name: "overlay/chart", image: try SyntheticCorpus.swatchChart()),
            CorpusEntry(name: "overlay/ramp", image: ramp),
            CorpusEntry(name: "overlay/sprite", image: sprite),
        ]
        // The opaque chart, everything blended in one draw, the final stage.
        let budget = Budget(draws: 3, textureBinds: 3, pipelineBinds: 3)
        return HarnessScene(name: "overlay", target: RenderTarget(width: 256, height: 96), textures: textures, budget: budget) { time in
            let slide = Float(time.phase(period: 4) * 256)
            return FrameDescription(clearColor: RGBA8(128, 128, 128), quads: [
                Quad(x: 0, y: 0, width: 64, height: 68, texture: "overlay/chart"),
                Quad(x: 0, y: 76, width: 256, height: 8, texture: "overlay/ramp", blend: .premultipliedOver),
                Quad(x: 80.5, y: 8.5, width: 27.2, height: 27.2, texture: "overlay/sprite", blend: .premultipliedOver),
                Quad(x: 120, y: 8, width: 16, height: 16, texture: "overlay/sprite", blend: .premultipliedOver),
                Quad(
                    x: slide - 8, y: 40, width: 16, height: 48, color: RGBA8(255, 255, 255, 128).premultiplied(),
                    blend: .premultipliedOver),
                Quad(x: 160, y: 8, width: 32, height: 32, color: RGBA8(96, 80, 0, 0), blend: .premultipliedOver),
            ], sprites: [
                // A layered sprite: a trim inserted between the base and a glow whose intensity follows the time.
                Sprite(
                    rect: PixelRect(x: 208, y: 8, width: 16, height: 16),
                    stack: [
                        .layer(SpriteLayer(fill: .texture("overlay/sprite"))), .slot("trim"),
                        .layer(SpriteLayer(fill: .color(RGBA8(96, 80, 0)), kind: .glow, intensity: Float(time.phase(period: 4)))),
                    ],
                    inserts: [
                        Sprite.Insert(slot: "trim", layer: SpriteLayer(fill: .color(RGBA8(255, 255, 255, 128).premultiplied())))
                    ]),
                // The same sprite as a silhouette, and tinted and half faded.
                Sprite(
                    rect: PixelRect(x: 232, y: 8, width: 16, height: 16),
                    layers: [SpriteLayer(fill: .texture("overlay/sprite"))], mode: .silhouette(RGBA8(24, 32, 56))),
                Sprite(
                    rect: PixelRect(x: 232, y: 24, width: 16, height: 16),
                    layers: [SpriteLayer(fill: .texture("overlay/sprite"))], tint: RGBA8(200, 100, 50), alpha: 0.5,
                    mode: .desaturated(amount: 1, dim: 0)),
            ])
        }
    }

    /// The smoke-test scene: every part of the synthetic corpus plus three quads driven by time. It grows with
    /// each subsystem the engine gains.
    public static func postcard() throws(EngineError) -> HarnessScene {
        let corpus = try SyntheticCorpus.generate()
        // 21 pages, more than one bound set holds: two draws and the final stage (E-BATCH-1 allows 8).
        let budget = Budget(draws: 3, textureBinds: 21, pipelineBinds: 2)
        return HarnessScene(name: "postcard", target: RenderTarget(width: 256, height: 160), textures: corpus, budget: budget) { time in
            var quads = [
                Quad(x: 0, y: 0, width: 64, height: 64, texture: "ramp/colour"),
                Quad(x: 64, y: 0, width: 48, height: 32, texture: "neighbours/saturated"),
                Quad(x: 112, y: 0, width: 128, height: 64, texture: "sheet/numbered"),
                Quad(x: 0, y: 64, width: 256, height: 8, texture: "ramp/alpha"),
                Quad(x: 64, y: 36, width: 8, height: 8, texture: "flat/white"),
                Quad(x: 76, y: 36, width: 8, height: 8, texture: "flat/black"),
                Quad(x: 88, y: 36, width: 8, height: 8, texture: "flat/red-half"),
            ]
            for row in 0..<3 {
                for column in 0..<3 {
                    let number = row * 3 + column
                    quads.append(
                        Quad(
                            x: Float(72 + (column - row) * 24), y: Float(76 + (column + row) * 14), width: 48,
                            height: 28, texture: TextureID(SyntheticCorpus.tileName(number, .diamond48x28))))
                }
            }
            for index in 0..<3 {
                quads.append(
                    Quad(
                        x: Float(index * 32), y: 128, width: 32, height: 32,
                        texture: TextureID(SyntheticCorpus.tileName(index, .orthogonal))))
            }
            for index in 0..<2 {
                quads.append(
                    Quad(
                        x: 184, y: Float(84 + index * 36), width: 64, height: 32,
                        texture: TextureID(SyntheticCorpus.tileName(index, .diamond2to1))))
            }
            // Three animated values, each a function of the injected time and nothing else.
            let sweep = Float(time.phase(period: 8) * 256)
            quads.append(Quad(x: sweep - 8, y: 72, width: 16, height: 4, color: RGBA8(255, 220, 60)))
            let angle = time.phase(period: 4) * 2 * Double.pi
            quads.append(
                Quad(
                    x: Float(160 + 14 * cos(angle)), y: Float(100 + 14 * sin(angle)), width: 6, height: 6,
                    color: .white))
            quads.append(
                Quad(x: 244, y: 148, width: 8, height: 8, color: time.phase(period: 2) < 0.5 ? .red : .green))
            return FrameDescription(clearColor: RGBA8(24, 32, 56), quads: quads)
        }
    }

    /// Solid colours only: four bars and one that slides across them once every two seconds.
    public static let bars = HarnessScene(
        name: "bars", target: RenderTarget(width: 64, height: 32), textures: [],
        budget: Budget(draws: 2, textureBinds: 0, pipelineBinds: 2),
        // The slider moves through rows 12 to 19 only: above them each bar is its colour, exactly.
        intent: [
            .regionColor(x: 0, y: 0, width: 16, height: 12, .red, tolerance: 0),
            .regionColor(x: 32, y: 0, width: 16, height: 12, .blue, tolerance: 0), .visible("quad:0"), .draws(atMost: 1),
        ]
    ) { time in
        var quads = [Quad]()
        for (index, color) in [RGBA8.red, .green, .blue, .white].enumerated() {
            quads.append(Quad(x: Float(index * 16), y: 0, width: 16, height: 32, color: color))
        }
        quads.append(Quad(x: Float(time.phase(period: 2) * 64), y: 12, width: 4, height: 8, color: .black))
        return FrameDescription(clearColor: .black, quads: quads)
    }
}
