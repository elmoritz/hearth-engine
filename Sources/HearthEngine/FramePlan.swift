import Foundation

/// A validated frame, ready for any GPU back end: what to clear with, one draw per visible quad or layer in draw
/// order, opaque draws first, and the batches that draw them instanced (E-BATCH-1).
///
/// Building a plan is pure, so every refusal (target size, format, a quad that is not finite, a sprite's layer
/// drawn where no `Float` reaches, a missing texture or region) is decided on the CPU, before a Metal call exists that validation could object to. A plan reads one
/// pinned `TextureTable` and nothing else, and resolves each `TextureID` once to a slot (no string lookup in the
/// back end).
struct FramePlan {
    enum Source: Equatable {
        case color(RGBA8)
        case texture(slot: Int, TexturedDraw)
        /// A bar between its ends (E-SHAPE-2): `fill` left of the edge its place's uv measure from, `track`
        /// right of it, mixed on the pixel the edge crosses. It samples nothing, so it draws in either stage.
        /// With a `shape` (E-SHAPE-6, -7) it is a bar of rounded, soft ends at any fraction, and its place's uv
        /// are the pixel's position in the bar.
        case bar(fill: RGBA8, track: RGBA8, shape: BarShape? = nil)

        /// A textured source, for what depends only on the kind of source (the pipeline key).
        static let anyTexture = Source.texture(
            slot: 0, TexturedDraw(clampMin: .zero, clampMax: .one, lod: 0, linear: false, multiplyAlpha: false))
    }

    /// The outline of a bar whose ends are not square (E-SHAPE-6, -7), in device pixels: what the shader needs
    /// besides the pixel's position in the bar.
    struct BarShape: Equatable {
        /// The bar's width and height.
        var size: SIMD2<Float>
        /// Where the fill ends, from the bar's left: `fraction * width`.
        var edge: Float
        /// The corners' radius, at most half the shorter side.
        var radius: Float
        /// The width of the coverage ramp across the outline; 0 is a hard edge.
        var edgeWidth: Float
    }

    /// How a textured draw samples: one textured path for every texture, carried per instance.
    struct TexturedDraw: Equatable {
        /// The uv rectangle sampling is clamped to: the region inset by half a texel of the coarsest level read.
        var clampMin: SIMD2<Float>
        var clampMax: SIMD2<Float>
        /// The level of detail, from the scale, clamped to `0...maxLevel` of the region.
        var lod: Float
        var linear: Bool
        var multiplyAlpha: Bool
    }

    /// What a draw does to its source's colour before it is blended, in linear light (E-BLEND-2, -3, -5, -7),
    /// carried per instance. The shader's `shade` reads it in this
    /// order: a glow drops its alpha; a silhouette becomes `flat * alpha`, anything else moves toward its
    /// luminance by `desaturate`; the result is multiplied by `multiplier` on all four channels.
    struct Shading: Equatable {
        /// Tint, instance alpha and layer intensity (and dim, on rgb) as one premultiplied factor.
        var multiplier: SIMD4<Float>
        /// The silhouette's colour as the scene holds it.
        var flat: SIMD4<Float>
        var desaturate: Float
        var silhouette: Bool
        var glow: Bool

        /// A quad's shading: the source as it is. Multiplying by 1 and mixing by 0 are exact.
        static let identity = Shading(multiplier: .one, flat: .zero, desaturate: 0, silhouette: false, glow: false)
    }

    /// How `layer` of `sprite` is shaded, or nil for a layer that is absent: nothing of it left by alpha and
    /// intensity (E-BLEND-3, -5), or a glow under a silhouette, which has no coverage to fill (E-BLEND-7). The
    /// sprite's values are finite (`Sprite.checkedLayers`).
    static func shading(of layer: SpriteLayer, in sprite: Sprite) -> Shading? {
        let presence = Sprite.unit(sprite.alpha) * Sprite.unit(layer.intensity)
        guard presence > 0 else { return nil }
        var shading = Shading.identity
        shading.multiplier = ColorPipeline.sceneColor(sprite.tint) * presence
        shading.glow = layer.kind == .glow
        switch sprite.mode {
        case .plain:
            break
        case .silhouette(let color):
            guard layer.kind == .surface else { return nil }
            shading.silhouette = true
            shading.flat = ColorPipeline.sceneColor(color)
        case .desaturated(let amount, let dim):
            shading.desaturate = Sprite.unit(amount)
            let light = 1 - Sprite.unit(dim)
            shading.multiplier *= SIMD4(light, light, light, 1)
        }
        return shading
    }

    /// What one visible quad or layer draws. Its place is `places` at the same index.
    struct Draw: Equatable {
        var source: Source
        var blend: Quad.Blend
        var shading = Shading.identity
        /// Whether the draw writes the depth its place carries (E-PASS-3): a ground top or cliff face of a frame
        /// that plans depth. Every other draw of such a frame is tested against it and writes none.
        var writesDepth = false
        /// Whether the draw's fragments carry their own depth (E-ELEV-5): a draw of the sprite range of a frame
        /// that plans depth and holds a sprite on the grid, whose depth form is `spriteDepths` at its place in
        /// that range.
        var fragmentDepth = false
    }

    /// Where a draw lands: its four corners in target pixels, as they are rasterised, and the uv rectangle
    /// (u0, v0, u1, v1) whose corners stay with them. Corners, not an origin and two edges: these are the
    /// `Float`s `SpriteTransform` produced, and rebuilding the far corner in the shader could move it by an ulp.
    struct Placement: Equatable {
        var topLeft: SIMD2<Float>
        var topRight: SIMD2<Float>
        var bottomLeft: SIMD2<Float>
        var bottomRight: SIMD2<Float>
        var uv: SIMD4<Float>
        /// Whether the uv rectangle lies over the bounding box of the four corners instead of on the corners
        /// themselves: a tile, whose art is screen-aligned while its outline is not (D6). A vertex then takes its
        /// uv from where it is in that box.
        var boxed = false
        /// The depth of each corner, in the order above (top-left, top-right, bottom-left, bottom-right), for a
        /// tile's draw on a frame that plans depth (`FramePlan.depthRange`); nil for every other draw, which is
        /// rasterised at depth 0, the nearest, and so passes every test (E-ELEV-4).
        var depth: SIMD4<Float>?
    }

    /// The four vertices of a tile as they are rasterised, in the outline's order, and the box around them: the
    /// rectangle the tile's fills are laid over.
    struct Corners: Equatable {
        var first: SIMD2<Float>
        var second: SIMD2<Float>
        var third: SIMD2<Float>
        var fourth: SIMD2<Float>
        /// The depth of each vertex in the same order (`FramePlan.depths`), 0 on a frame that plans none.
        var depth = SIMD4<Float>.zero

        static let zero = Corners(first: .zero, second: .zero, third: .zero, fourth: .zero)

        /// The least and the greatest coordinates of the four vertices: the corners of the box the shader
        /// measures a boxed vertex in.
        var low: SIMD2<Float> { pointwiseMin(pointwiseMin(first, second), pointwiseMin(third, fourth)) }
        var high: SIMD2<Float> { pointwiseMax(pointwiseMax(first, second), pointwiseMax(third, fourth)) }

        var box: PixelRect {
            let low = low
            let high = high
            return PixelRect(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y)
        }

        /// The vertex at `index` of the outline, counted around it: the fourth is followed by the first.
        func vertex(_ index: Int) -> SIMD2<Float> {
            switch index & 3 {
            case 0: first
            case 1: second
            case 2: third
            default: fourth
            }
        }

        /// The depth of the vertex at `index`, counted as `vertex(_:)` counts.
        func depth(_ index: Int) -> Float {
            depth[index & 3]
        }

        /// The corners of one face of a level step: `upper`'s edge from `edge` to the next vertex, then the same
        /// edge of `lower` back, each vertex with its depth (E-ELEV-2, -4).
        static func face(_ edge: Int, upper: Corners, lower: Corners) -> Corners {
            Corners(
                first: upper.vertex(edge), second: upper.vertex(edge + 1), third: lower.vertex(edge + 1),
                fourth: lower.vertex(edge),
                depth: SIMD4(upper.depth(edge), upper.depth(edge + 1), lower.depth(edge + 1), lower.depth(edge)))
        }

        /// The box around these vertices and `other`'s: one level step of a tile, its outline at two
        /// neighbouring levels, which is what a cliff's art is laid over (E-ELEV-2).
        func box(with other: Corners) -> PixelRect {
            let low = pointwiseMin(low, other.low)
            let high = pointwiseMax(high, other.high)
            return PixelRect(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y)
        }

        /// Whether every vertex and the box's extent are finite: two finite vertices of opposite signs can lie
        /// further apart than the largest `Float`, and the uv of a vertex are divided by that extent.
        var isFinite: Bool {
            func finite(_ point: SIMD2<Float>) -> Bool { point.x.isFinite && point.y.isFinite }
            let box = box
            return finite(first) && finite(second) && finite(third) && finite(fourth) && box.width.isFinite
                && box.height.isFinite
        }
    }

    /// Where `tile` of `projection` is drawn (E-TILE-1). A vertex is the tile's lattice point plus the outline's
    /// through `GridProjection.tileVertex`, narrowed once: the vertices two tiles share are the same `Float`s,
    /// so the rasteriser gives every pixel between them to exactly one (D7, E-GRID-2). `projection.outline` has
    /// four vertices, convex and in perimeter order. With `shared` off (the tile tests' control) each tile snaps its own anchor and its own
    /// edges to whole pixels, and neighbours no longer agree. Under a `camera` a vertex is that world point
    /// through the camera, still narrowed once: one function of the same integers, so the vertices two tiles
    /// share stay the same `Float`s at any zoom and pan (E-CAM-3). At a `level` every vertex is the lattice
    /// point `(i, j, level)`, lifted along the projection's `k` inside the same transform (E-ELEV-1): tiles of
    /// one level share their vertices as flat ones do, and level 0 is the flat tile bit for bit (E-ELEV-3). In a
    /// `depth` range each vertex also carries its depth (`depths(of:on:level:in:)`, E-ELEV-4).
    static func corners(
        of tile: LatticePoint, on projection: GridProjection, level: Int = 0, shared: Bool = true, camera: Camera? = nil,
        precise: Bool = true, depth: DepthRange? = nil
    ) -> Corners {
        func vertex(_ index: Int) -> SIMD2<Float> {
            let offset = projection.outline[index]
            var world = projection.tileVertex(tile, offset, level: level)
            if !shared {
                let anchor = projection.tileVertex(tile, LatticePoint(i: 0, j: 0), level: level)
                let x = Double(offset.i) * projection.i.x + Double(offset.j) * projection.j.x
                let y = Double(offset.i) * projection.i.y + Double(offset.j) * projection.j.y
                world = WorldPoint(x: anchor.x.rounded() + x.rounded(), y: anchor.y.rounded() + y.rounded())
            }
            guard let camera else { return SIMD2(Float(world.x), Float(world.y)) }
            guard precise else {
                // E-LAYER-6's control: the world point narrowed first and the camera's map in Float.
                let scale = Float(camera.scale), display = Float(camera.pixelsPerPoint)
                return SIMD2(
                    (Float(camera.translation.x) + Float(world.x) * scale) * display,
                    (Float(camera.translation.y) + Float(world.y) * scale) * display)
            }
            let pixel = camera.pixel(of: world)
            return SIMD2(Float(pixel.x), Float(pixel.y))
        }
        var corners = Corners(first: vertex(0), second: vertex(1), third: vertex(2), fourth: vertex(3))
        if let depth {
            corners.depth = FramePlan.depths(of: tile, on: projection, level: level, in: depth)
        }
        return corners
    }

    /// The order a frame's tiles are drawn in once one of them is raised (E-ELEV-2): far to near, by
    /// `GridProjection.depth(of:)` of each tile's lattice point on the ground, ties in the order given. A raised
    /// tile covers what is behind it and nothing in front of it, and tiles of one depth do not overlap, so
    /// drawn this way every tile's top and cliff are covered by exactly the tiles nearer the viewer. Pure, and
    /// independent of how the tiles were submitted but for ties. Nil for tiles that are all on the ground,
    /// which are drawn in the order given (E-ELEV-3). Two arrays the length of the tiles and nothing more:
    /// depth, then index, is a strict total order, so the frame's own sort orders it without a buffer whose
    /// number grows with the map (`SpriteOrder.sort`, E-BATCH-6).
    static func tileOrder(of tiles: [Tile], on projection: GridProjection) -> [Int]? {
        tileOrder(layers: [], ends: [], raised: [], loose: tiles, on: projection)
    }

    /// The order of a frame's walk over its layers' visible tiles (`layers`, layer by layer, each ending at its
    /// entry of `ends`) and then its loose tiles. A layer is raised when `raised` says it holds a raised tile
    /// anywhere, visible or not, so that culling only filters the order (E-LAYER-4); the loose tiles once one of
    /// them is raised. Places are counted over the layers' tiles and then the loose ones.
    ///
    /// `across` (the ground, HE-147): once any group is raised every place of the frame is in one far to near
    /// order, depth then place, as if all were loose tiles listed layer by layer and then loose (E-LAYER-1,
    /// E-ELEV-4): a nearer tile of an earlier group covers a raised tile of a later one, and of two places on one
    /// lattice point the later is drawn last. Otherwise (the overlay layers, and the ground in E-ELEV-4's control)
    /// each group in its own order and the groups in turn (D24): a raised group far to near, any other as walked
    /// or as given. Nil when nothing is ordered. Per frame: the order, the depths and one array per ordered
    /// group, never one per tile.
    static func tileOrder(
        layers: [Tile], ends: [Int], raised: [Bool], loose: [Tile], across: Bool = false, on projection: GridProjection
    ) -> [Int]? {
        let total = layers.count + loose.count
        func tile(_ place: Int) -> Tile {
            place < layers.count ? layers[place] : loose[place - layers.count]
        }
        func depth(_ place: Int) -> Double {
            let at = tile(place).at
            return projection.depth(of: GridPoint(i: Double(at.i), j: Double(at.j)))
        }
        if across {
            let any = ends.indices.contains { $0 < raised.count && raised[$0] } || loose.contains { $0.level != 0 }
            guard any else { return nil }
            var order = Array(0..<total)
            let depths = order.map(depth)
            SpriteOrder.sort(&order) { depths[$0] != depths[$1] ? depths[$0] < depths[$1] : $0 < $1 }
            return order
        }
        var order: [Int]?
        var depths = [Double]()
        var start = 0
        // The groups end at `ends` and then at `total`, read in place: a frame of flat loose tiles allocates nothing.
        for group in 0...ends.count {
            let end = group < ends.count ? ends[group] : total
            defer { start = end }
            // A layer's group is `raised`'s to decide; the loose tiles' (the group after the last end) their own.
            let ordered = group < ends.count && group < raised.count ? raised[group] : (start..<end).contains { tile($0).level != 0 }
            guard ordered else { continue }
            if order == nil {
                order = Array(0..<total)
                depths = (0..<total).map(depth)
            }
            var group = Array(start..<end)
            SpriteOrder.sort(&group) { depths[$0] != depths[$1] ? depths[$0] < depths[$1] : $0 < $1 }
            order?.replaceSubrange(start..<end, with: group)
        }
        return order
    }

    /// The most draws `tile` is on a projection with `cliffEdges` edges facing the viewer: its ground, its
    /// crossfade target, its overlay and one face per level step and facing edge. What the plan reserves; a
    /// level outside its range, which the plan refuses later, reserves as the nearest end of the range.
    static func drawCount(of tile: Tile, cliffEdges: Int) -> Int {
        let steps = min(max(tile.cliffSteps, 0), Tile.maximumLevel)
        return 1 + (tile.crossfade == nil ? 0 : 1) + (tile.overlay == nil ? 0 : 1) + steps * cliffEdges
    }

    /// The part of the uv rectangle `uv`, which lies over `slab`, that the box from `low` to `high` takes of
    /// it: what a cliff face shows of the art laid over its level step (E-ELEV-2). An axis the slab has no
    /// extent on shows the rectangle's start.
    static func part(of uv: SIMD4<Float>, over slab: PixelRect, low: SIMD2<Float>, high: SIMD2<Float>) -> SIMD4<Float> {
        func along(_ start: Float, _ end: Float, _ origin: Float, _ extent: Float, _ from: Float, _ to: Float) -> SIMD2<Float> {
            guard extent > 0 else { return SIMD2(start, start) }
            return SIMD2(start + (from - origin) / extent * (end - start), start + (to - origin) / extent * (end - start))
        }
        let u = along(uv.x, uv.z, slab.x, slab.width, low.x, high.x)
        let v = along(uv.y, uv.w, slab.y, slab.height, low.y, high.y)
        return SIMD4(u.x, v.x, u.y, v.y)
    }

    /// How every layer of `tile` is shaded (E-TILE-4): toward its luminance by `desaturate`, its light times
    /// `1 - dim`, alpha kept. Both clamp to `0...1`; with both 0 it is the identity, bit for bit.
    static func shading(of tile: Tile) -> Shading {
        var shading = Shading.identity
        shading.desaturate = Sprite.unit(tile.desaturate)
        let light = 1 - Sprite.unit(tile.dim)
        shading.multiplier = SIMD4(light, light, light, 1)
        return shading
    }

    /// Where a bar's rectangle lands in the target (E-SHAPE-1): `rect`, in view points, laid out from where the
    /// world point `anchor` is in the view, times the display scale. Computed in `Double` and narrowed once.
    /// The camera's scale moves the anchor and never the size. Without a camera the world is target pixels and
    /// a point is a pixel.
    static func barRect(_ rect: PixelRect, at anchor: WorldPoint, camera: Camera?) -> PixelRect {
        let view = camera?.viewPoint(of: anchor) ?? ViewPoint(x: anchor.x, y: anchor.y)
        let display = camera?.pixelsPerPoint ?? 1
        return PixelRect(
            x: Float((view.x + Double(rect.x)) * display), y: Float((view.y + Double(rect.y)) * display),
            width: Float(Double(rect.width) * display), height: Float(Double(rect.height) * display))
    }

    /// One instanced draw: a run of draws of one blend whose textures fit the bound set (D15).
    struct Batch: Equatable {
        var draws: Range<Int>
        var blend: Quad.Blend
        /// The table slots of the pages the batch binds, in the order first used: a draw's slot index is its
        /// page's place here.
        var textures: [Int]
        /// Whether the batch's draws write depth (`Draw.writesDepth`): the ground of a frame that plans depth.
        var writesDepth = false
        /// Whether the batch's draws carry their own depth (`Draw.fragmentDepth`): a sprite range's.
        var fragmentDepth = false

        /// A batch with a page uses the textured stage, where a colour draws as its colour; one without, the solid.
        var stage: PipelineKey.Stage { textures.isEmpty ? .solid : .textured }
    }

    /// The draws of one sprite, in draw order: what a frame report needs to name a draw's sprite (#27). The range
    /// is empty for a sprite with nothing to draw.
    struct SpriteSpan: Equatable {
        /// The sprite's index in `FrameDescription.sprites`.
        var sprite: Int
        var draws: Range<Int>
    }

    /// The length of the shader's texture array, and so the most pages one draw can bind (D15). Provisional: the
    /// floor device fixes it (D-BATCH-1).
    static let textureSetCapacity = 16
    static let verticesPerInstance = 6

    /// One draw as the shader reads it (`Instance` in `Quad.metal`): 128 bytes. `layer` is D15's array-layer
    /// byte; `mask` and `reserved` are D24's room for a mask slot and a per-instance colour. All three are 0 and
    /// nothing reads them.
    struct Instance: Equatable {
        static let linear: UInt8 = 1
        static let multiplyAlpha: UInt8 = 2
        static let silhouette: UInt8 = 4
        static let glow: UInt8 = 8
        static let textured: UInt8 = 16
        static let boxed: UInt8 = 32
        /// A bar (E-SHAPE-2): `color` is its fill, `flat` its track, and `uv.x` counts device pixels from the
        /// fill's edge. A bar with a shape (E-SHAPE-6, -7) carries its width, height, edge and radius in `clamp`
        /// and its edge width in `lod`, which no instance without a texture reads otherwise, and its uv are the
        /// pixel's position in the bar; a square bar keeps the default `clamp`, whose `x` is 0, and the shader
        /// tells the two apart by that.
        static let bar: UInt8 = 64
        /// A tile's draw on a frame that plans depth (E-ELEV-4): `flat` holds the depth of its four corners in
        /// the order of the corners above. A tile's draw is never a silhouette and never a bar, the two other
        /// readers of `flat`.
        static let depth: UInt8 = 128

        var topLeft: SIMD2<Float>
        var topRight: SIMD2<Float>
        var bottomLeft: SIMD2<Float>
        var bottomRight: SIMD2<Float>
        var uv: SIMD4<Float>
        /// The clamp rectangle: minimum u, v, then maximum u, v.
        var clamp = SIMD4<Float>(0, 0, 1, 1)
        var multiplier: SIMD4<Float>
        var flat: SIMD4<Float>
        /// The source of an instance without a texture, as the scene holds it.
        var color = SIMD4<Float>.zero
        var lod: Float = 0
        var desaturate: Float
        /// The index into the batch's bound set.
        var slot: UInt8 = 0
        var layer: UInt8 = 0
        var flags: UInt8 = 0
        var mask: UInt8 = 0
        var reserved: UInt32 = 0

        init(_ draw: Draw, _ place: Placement, slot: UInt8) {
            topLeft = place.topLeft
            topRight = place.topRight
            bottomLeft = place.bottomLeft
            bottomRight = place.bottomRight
            uv = place.uv
            multiplier = draw.shading.multiplier
            flat = draw.shading.flat
            desaturate = draw.shading.desaturate
            if draw.shading.silhouette { flags |= Instance.silhouette }
            if draw.shading.glow { flags |= Instance.glow }
            if place.boxed { flags |= Instance.boxed }
            switch draw.source {
            case .color(let value):
                color = ColorPipeline.sceneColor(value)
            case .bar(let fill, let track, let shape):
                color = ColorPipeline.sceneColor(fill)
                flat = ColorPipeline.sceneColor(track)
                flags |= Instance.bar
                if let shape {
                    clamp = SIMD4(shape.size.x, shape.size.y, shape.edge, shape.radius)
                    lod = shape.edgeWidth
                }
            case .texture(_, let textured):
                self.slot = slot
                clamp = SIMD4(textured.clampMin.x, textured.clampMin.y, textured.clampMax.x, textured.clampMax.y)
                lod = textured.lod
                flags |= Instance.textured
                if textured.linear { flags |= Instance.linear }
                if textured.multiplyAlpha { flags |= Instance.multiplyAlpha }
            }
            if let depth = place.depth {
                flat = depth
                flags |= Instance.depth
            }
        }
    }

    let table: TextureTable
    var clearColor: RGBA8
    /// One per visible quad or layer, in draw order; `places` runs beside it.
    var draws: [Draw] = []
    var places: [Placement] = []
    /// The instanced draws, in order: a partition of `draws`.
    var batches: [Batch] = []
    /// The depth range of a frame whose ground is ordered far to near (E-ELEV-4, E-PASS-3): its tiles' draws carry
    /// corner depths, its ground writes them and everything after is tested against them. Nil for every other
    /// frame, whose plan is the one it always had and whose encode sets no depth state.
    private(set) var depthRange: DepthRange?
    /// The depth forms of the draws from `spriteDepthStart` to the last (E-ELEV-5): on a frame that plans depth
    /// and holds a world sprite with a grid point, one per draw of its sprites, bars and screen sprites, which are
    /// then tested at the depth of their model's point and not at 0. Empty, with `spriteDepthStart` and
    /// `spriteDepthFrame` nil, for every other frame, whose plan is the one HE-147 left it.
    private(set) var spriteDepths: [SpriteDepth] = []
    private(set) var spriteDepthStart: Int?
    private(set) var spriteDepthFrame: SpriteDepthFrame?
    /// One per sprite of the frame, in draw order.
    var sprites: [SpriteSpan] = []
    /// The cycles of the box sort's relation the order broke (E-SORT-8), by band and then ids; empty for a
    /// frame without one. The frame loop reports them (`EngineWarning.sortCycle`).
    var sortCycles: [SortCycle] = []
    /// Whether an instance carries its slot index. Off only in E-BATCH-4's control.
    let slotIndexed: Bool
    /// Known textures the frame named that were not resident, in the order first named. The frame loop (#9)
    /// decides whether to load them.
    var nonResident: [TextureID] = []
    /// What the final stage does to the scene: `ColorPipeline.output`, or nothing in a negative control.
    let output: OutputTransfer

    /// The slots of `table` the frame named, drawn or not (a faded layer, a quad without area, a page still
    /// loading): what the library records as used once the plan is built (E-MEM-3).
    var used: SlotSet
    /// What building the plan cost in lookups by name (E-BATCH-6): one of an id per textured fill, one of a region
    /// per region fill of a resident page, and none after that: draws and batches hold slots.
    struct Stats: Equatable {
        var idLookups = 0
        var regionLookups = 0
    }
    var stats = Stats()
    /// What the plan's tile walks cost (E-LAYER-12): the layer tiles gathered into arrays, ground and overlay,
    /// and the places put through `tileOrder`. Both 0 on a frame a warm `LayerCache` keeps whole.
    struct WalkStats: Equatable {
        var gathered = 0
        var ordered = 0
    }
    var walkStats = WalkStats()

    /// What became of every quad and every walked layer, written by the plan's own walk at the places that
    /// decide it, so a frame report cannot re-derive the walk and disagree with it (E-RPT-3). Only a plan asked
    /// to record holds one: the frame path builds none.
    struct Trace: Equatable {
        typealias Absence = DrawList.Absence
        typealias Substitute = DrawList.Substitute

        /// The rectangle of its page a draw samples, in texels: the whole page, a region or a cell.
        struct Shown: Equatable {
            var slot: Int
            var x: Int
            var y: Int
            var width: Int
            var height: Int
            var pageWidth: Int
            var pageHeight: Int
        }

        enum Outcome: Equatable {
            case drawn(draw: Int, shown: Shown?, substitute: Substitute?)
            case absent(Absence)
        }

        /// One per quad of the description, in its order.
        var quads: [Outcome] = []
        /// One list per entry of `FramePlan.sprites`, one outcome per layer `Sprite.eachLayer` visits.
        var sprites: [[Outcome]] = []
        /// One list per tile of the description, in its order, whatever order the tiles are drawn in: the
        /// ground, then the faces of its cliff from the top down (E-ELEV-2), then the crossfade target and the
        /// overlay of a tile that has them.
        var tiles: [[Outcome]] = []

        /// A visible tile of a retained layer: the layer's place in `FrameDescription.tileLayers`, the tile as the
        /// walk read it, and its outcomes as a loose tile's.
        struct LayerTile: Equatable {
            var layer: Int
            var tile: Tile
            var outcomes: [Outcome] = []
        }

        /// The visible tiles of the frame's layers in walk order (layer by layer, rows ascending, `i` ascending),
        /// whatever order they are drawn in; a culled tile has none (E-LAYER-4).
        var layerTiles: [LayerTile] = []
        /// The visible tiles of the frame's overlay layers in walk order, as `layerTiles` holds the ground's:
        /// `layer` is the layer's place in `FrameDescription.overlayLayers`, and the outcomes are the fill's,
        /// then the crossfade target's and the overlay's of a tile that has them (E-LAYER-8).
        var overlayTiles: [LayerTile] = []
        /// One per bar of the description, in its order: its draw, or absent for a bar without area.
        var bars: [Outcome] = []
        #if DEBUG
        /// One per debug shape of the description, in its order: the range of its draws, empty for a shape that
        /// draws nothing (E-DBG-1).
        var debugShapes: [Range<Int>] = []
        #endif
    }

    /// What the frame's pick queries read (D17, E-PICK-1..7): its pickable quads and sprites in draw order with
    /// where each landed, and the tile walk's own places and order. Written by the walks below, so it is the
    /// frame's draw order by construction; a frame without a hit adds nothing to the frame path but its tile
    /// arrays, which are held, not copied.
    private(set) var picking = Picking()
    /// The recording, for a plan built with `recording: true`.
    private(set) var trace: Trace?
    /// The visible tiles of the frame's layers, layer by layer in walk order: the first places of the tile walk,
    /// the loose tiles following them. Empty for a frame without a layer tile.
    private var layerTiles: [Tile] = []
    /// Where each layer's tiles end in `layerTiles`, one per entry of `FrameDescription.tileLayers`.
    private var layerEnds: [Int] = []
    /// How many places the ground's tile walk has: the layers' visible tiles and the loose tiles. A place from
    /// here on is a tile of `overlayTiles`.
    private var groundPlaces = 0
    /// The visible tiles of the frame's overlay layers, layer by layer in walk order, and where each layer's
    /// end (E-LAYER-8, -9). Empty for a frame without an overlay tile. They are no part of the ground's walk:
    /// the tile query (`Picking`) does not see them.
    private var overlayTiles: [Tile] = []
    private var overlayEnds: [Int] = []
    /// What the fill being planned turned into. Plain values, written whether or not a trace is kept: no branch
    /// and no allocation on the frame path.
    private var outcome = Trace.Outcome.absent(.noArea)

    init(
        frame: FrameDescription,
        target: RenderTarget,
        options: RenderOptions,
        maxTextureSide: Int = PixelImage.maximumDimension,
        table: TextureTable,
        sortCache: BoxSort.Cache? = nil,
        layerCache: LayerCache? = nil,
        recording: Bool = false,
        phases: FramePhaseMark? = nil
    ) throws(EngineError) {
        let sides = 1...Swift.min(maxTextureSide, PixelImage.maximumDimension)
        guard sides.contains(target.width), sides.contains(target.height) else {
            throw .invalidTargetSize(width: target.width, height: target.height)
        }
        guard target.format.isEightBit else {
            throw .unsupportedFormat(target.format)
        }
        self.table = table
        clearColor = frame.clearColor
        output = options.controls.outputEncode ? ColorPipeline.output : .identity
        slotIndexed = options.controls.slotIndex
        used = SlotSet(count: table.slots.count)
        if recording {
            trace = Trace()
        }
        // Room for every quad and every layer at once: planning allocates per frame, never per quad (E-BATCH-6).
        var capacity = frame.quads.count + frame.bars.count
        for sprite in frame.sprites {
            capacity += sprite.stack.count + sprite.inserts.count
        }
        #if DEBUG
        for shape in frame.debugShapes {
            capacity += FramePlan.debugDrawCount(of: shape, camera: frame.camera)
        }
        #endif
        // The visible tiles of the frame's retained layers, layer by layer (D16, E-LAYER-4): read from each
        // pinned snapshot here, once, and from then on walked as loose tiles are. A frame without a layer tile
        // takes no step of this. The caller's cache, where it has one, hands a frame whose layers, projection,
        // camera and target are the kept ones the tiles and the order it kept (E-LAYER-12).
        var keptOrder: [Int]??
        if let first = frame.tileLayers.firstIndex(where: { $0.tileCount > 0 }) {
            let entry = try FramePlan.gather(
                frame.tileLayers, overlay: false, frame, target: target, first: first, options, cache: layerCache,
                stats: &walkStats)
            (layerTiles, layerEnds, keptOrder) = (entry.tiles, entry.ends, entry.order)
        } else {
            layerCache?.keep(nil, overlay: false)
        }
        let walked = layerTiles.count + frame.tiles.count
        groundPlaces = walked
        if walked > 0 {
            // A layer tile is here only once its layer passed these (`gather`): what fails is loose.
            guard let projection = frame.projection else { throw .invalidTile(index: 0, .withoutProjection) }
            guard projection.outline.count == 4 else {
                throw .invalidTile(index: 0, .outlineNotQuadrilateral(vertices: projection.outline.count))
            }
            // Two triangles along one diagonal are the outline only when it is convex and in perimeter order:
            // around a reflex vertex or a crossing they would draw outside it, twice over, and leave holes.
            guard projection.outlineTurnsOneWay else { throw .invalidTile(index: 0, .outlineNotConvex) }
        }
        // The visible tiles of the overlay layers, read the same way and kept apart (E-LAYER-8): they are drawn
        // after the ground, so what the ground refuses about the projection is refused first. A frame without
        // an overlay tile takes no step of this (E-LAYER-10).
        var keptOverlayOrder: [Int]??
        if let first = frame.overlayLayers.firstIndex(where: { $0.tileCount > 0 }) {
            let entry = try FramePlan.gather(
                frame.overlayLayers, overlay: true, frame, target: target, first: first, options, cache: layerCache,
                stats: &walkStats)
            (overlayTiles, overlayEnds, keptOverlayOrder) = (entry.tiles, entry.ends, entry.order)
        } else {
            layerCache?.keep(nil, overlay: true)
        }
        // Which sides of a raised tile face the viewer is the projection's, found once (E-ELEV-2). A frame
        // without a cliff to draw asks nothing.
        var cliffEdges = [Int]()
        if let projection = frame.projection,
            frame.tiles.contains(where: { $0.cliffSteps > 0 }) || layerTiles.contains(where: { $0.cliffSteps > 0 })
        {
            cliffEdges = projection.cliffEdges
        }
        for tile in layerTiles {
            capacity += FramePlan.drawCount(of: tile, cliffEdges: cliffEdges.count)
        }
        for tile in frame.tiles {
            capacity += FramePlan.drawCount(of: tile, cliffEdges: cliffEdges.count)
        }
        // An overlay tile draws its fill and what it blends, and no cliff.
        for tile in overlayTiles {
            capacity += FramePlan.drawCount(of: tile, cliffEdges: 0)
        }
        draws.reserveCapacity(capacity)
        places.reserveCapacity(capacity)
        // Room for every pickable drawable at once, and only in a frame that has one.
        if frame.quads.contains(where: { $0.hit != nil }) || frame.sprites.contains(where: { $0.hit != nil }) {
            picking.entries.reserveCapacity(frame.quads.count + frame.sprites.count)
        }
        // The ground first: every tile's opaque fill, the layers' visible tiles and then the loose ones in the
        // order given, each on the four vertices of its outline (E-TILE-1, E-LAYER-1). A frame without tiles
        // takes no step of this.
        var tileCorners = [Corners]()
        var tileOrder: [Int]?
        if walked > 0, let projection = frame.projection {
            // Once a tile is raised the tiles are drawn far to near, each one's top and cliff together, so that
            // a nearer tile covers the cliff of the one behind it (E-ELEV-2). Tiles all on the ground keep
            // the order given and take no step of this (E-ELEV-3). The layers' tiles and the loose ones are
            // then one order across the groups (E-LAYER-1, E-ELEV-4), a layer raised by whether it holds a
            // raised tile anywhere, so that what a camera culls never changes the order of what it keeps
            // (E-LAYER-4). A tile is refused as it is drawn, so of several faulty tiles the first drawn is the
            // one named (`EngineError.invalidTile`, `.invalidLayerTile`). The order of the layers' tiles alone is
            // the cache's to keep (E-LAYER-12); loose tiles are no part of its key, so a frame with them orders anew.
            if frame.tiles.isEmpty, let kept = keptOrder {
                tileOrder = kept
            } else {
                tileOrder = FramePlan.tileOrder(
                    layers: layerTiles, ends: layerEnds, raised: frame.tileLayers.map { $0.maxLevel > 0 }, loose: frame.tiles,
                    across: options.controls.groundOrderAcrossGroups, on: projection)
                walkStats.ordered += walked
                if frame.tiles.isEmpty {
                    layerCache?.keep(order: tileOrder, overlay: false)
                }
            }
            // An ordered ground writes the depth of what it shows, and what the tiles blend is tested against it,
            // so a layer behind a nearer raised tile is hidden by it (E-ELEV-4). A flat frame plans none.
            if tileOrder != nil, options.controls.tileDepth {
                depthRange = FramePlan.depthRange(ground: layerTiles, loose: frame.tiles, on: projection)
            }
            tileCorners = [Corners](repeating: .zero, count: walked)
            trace?.tiles = [[Trace.Outcome]](repeating: [], count: frame.tiles.count)
            if trace != nil {
                let traced = layerTiles.indices.map { Trace.LayerTile(layer: FramePlan.layer(of: $0, in: layerEnds), tile: layerTiles[$0]) }
                trace?.layerTiles = traced
            }
            for position in 0..<walked {
                let index = tileOrder?[position] ?? position
                let tile = index < layerTiles.count ? layerTiles[index] : frame.tiles[index - layerTiles.count]
                // A layer's tiles passed `Tile.check()` when they were set (`TileLayer.edit`), as `appendOverlays`
                // relies on too: only a loose tile is checked here.
                if index >= layerTiles.count {
                    do throws(TileFault) {
                        try tile.check()
                    } catch {
                        throw refusal(index, error)
                    }
                }
                let corners = FramePlan.corners(
                    of: tile.at, on: projection, level: tile.level, shared: options.controls.sharedTileVertices,
                    camera: frame.camera, precise: options.controls.cameraInDouble, depth: depthRange)
                // Finite numbers can still project past the largest Float, or further apart than it.
                guard corners.isFinite else { throw refusal(index, .positionNotFinite) }
                tileCorners[index] = corners
                var style = Style(blend: .opaque, shading: FramePlan.shading(of: tile), corners: corners, tile: index)
                style.writesDepth = depthRange != nil
                try append(tile.fill, corners.box, style, options)
                record(tile: index)
                if let cliff = tile.cliff {
                    try appendCliff(cliff, of: tile, at: index, under: corners, on: projection, cliffEdges, frame.camera, options)
                }
            }
        }
        // What the tiles blend over their ground follows the last opaque quad, so that every opaque draw of the
        // frame still comes before every blended one (E-PASS-3).
        var tileLayersPending = walked > 0 || !overlayTiles.isEmpty
        var blended = false
        for (index, quad) in frame.quads.enumerated() {
            // A quad is in the world: under a camera its rectangle is mapped once, here (E-CAM-3). What is not
            // finite stays so through the map, and finite numbers the map takes past a Float are refused alike.
            let rect = frame.camera?.pixelRect(quad.rect) ?? quad.rect
            guard rect.x.isFinite, rect.y.isFinite, (rect.x + rect.width).isFinite, (rect.y + rect.height).isFinite else {
                throw .invalidQuad(index: index)
            }
            if let hit = quad.hit, !hit.isFinite {
                throw .invalidQuad(index: index)
            }
            // The order rule is on the description, not on what is visible: a culled quad breaks it too.
            if quad.blend == .opaque && blended {
                throw .opaqueAfterBlended(index: index)
            }
            blended = blended || quad.blend != .opaque
            if blended && tileLayersPending {
                tileLayersPending = false
                try appendTileLayers(frame, tileCorners, tileOrder, options, overlayOrder: keptOverlayOrder, cache: layerCache)
            }
            guard rect.width > 0, rect.height > 0 else {
                mark(quad.fill)
                trace?.quads.append(.absent(.noArea))
                continue
            }
            // A quad's canvas is its rectangle in the units it was given in; under a camera the map is the
            // camera's scale.
            if let hit = quad.hit {
                picking.entries.append(Picking.Entry(
                    hit: hit, canvasWidth: Double(quad.rect.width), canvasHeight: Double(quad.rect.height),
                    ax: Double(rect.width) / Double(quad.rect.width), bx: Double(rect.x),
                    ay: Double(rect.height) / Double(quad.rect.height), by: Double(rect.y)))
            }
            try append(quad.fill, rect, Style(blend: quad.blend, shading: .identity), options)
            trace?.quads.append(outcome)
        }
        if tileLayersPending {
            try appendTileLayers(frame, tileCorners, tileOrder, options, overlayOrder: keptOverlayOrder, cache: layerCache)
        }
        // Sprites after every quad, each one's layers bottom first, all through the one blend state: a glow is
        // the same pipeline writing alpha 0 (E-BLEND-2).
        // A frame without a key sorts nothing and is drawn in the order given (E-SORT-1).
        // Within a band a boxed sprite follows every boxed sprite its box is in front of (D14, E-SORT-3); a
        // frame without a box takes no step of that. The caller's cache, where it has one, spares the boxes that
        // stand where the frame before had them their pair tests and changes nothing of the order (E-SORT-9).
        // The frame path's hook is told where the sort begins and ends, and sees nothing of the frame (E-BENCH-10).
        phases?(.sortBegins)
        var order: [Int]?
        if frame.sprites.contains(where: { $0.order != nil }) {
            let sorted = try SpriteOrder.sorted(
                of: frame.sprites, projection: frame.projection, tieBreak: options.controls.orderTieBreak,
                boxSort: options.controls.boxSort, cache: sortCache)
            order = sorted.order
            sortCycles = sorted.cycles
        }
        // Screen sprites follow every world sprite, each group in the order it had (E-CAM-4). A frame without
        // one takes no step of this.
        if frame.sprites.contains(where: { $0.space == .screen }) {
            let given = order ?? Array(frame.sprites.indices)
            order = given.filter { frame.sprites[$0].space == .world } + given.filter { frame.sprites[$0].space == .screen }
        }
        phases?(.sorted)
        sprites.reserveCapacity(frame.sprites.count)
        // On a frame that plans depth a sprite on the grid is hidden where a nearer raised tile stands in front of
        // its model (E-ELEV-5): from the first sprite draw to the frame's last draw every draw carries a depth
        // form, the bars and screen sprites theirs at the nearest depth, so the run is one batch. A frame without a
        // world sprite on the grid takes no step of this and plans what HE-147 left it.
        if let range = depthRange, let projection = frame.projection, options.controls.spriteDepth,
            frame.sprites.contains(where: { $0.grid != nil })
        {
            spriteDepthStart = draws.count
            spriteDepthFrame = SpriteDepthFrame(projection: projection, camera: frame.camera, range: range)
            spriteDepths.reserveCapacity(capacity - draws.count)
        }
        // Bars are a band between the two (E-SHAPE-3): after the last world sprite, before the first screen
        // sprite. A frame without bars takes no step of this (E-SHAPE-5).
        var barsPending = !frame.bars.isEmpty
        for position in frame.sprites.indices {
            let index = order?[position] ?? position
            var sprite = frame.sprites[index]
            if barsPending && sprite.space == .screen {
                barsPending = false
                try appendBars(frame)
                fillSpriteDepths(.nearest)
            }
            do throws(SpriteFault) {
                try sprite.check()
            } catch {
                throw .invalidSprite(index: index, error)
            }
            if let hit = sprite.hit, !hit.isFinite {
                throw .invalidSprite(index: index, .valueNotFinite("hit"))
            }
            // A sprite on the grid is the same sprite with its rectangle moved to where the projection puts its
            // grid point (E-GRID-3): everything below reads the moved rectangle and knows no grid. A frame
            // without grid points takes no step of this (E-GRID-6).
            var anchor = WorldPoint.zero
            if let grid = sprite.grid {
                guard let projection = frame.projection else {
                    throw .invalidSprite(index: index, .gridWithoutProjection)
                }
                if options.controls.gridPlacement {
                    if frame.camera == nil {
                        sprite.rect = projection.placed(sprite.rect, at: grid)
                    } else {
                        // Under a camera the grid point stays a world point until the one map below.
                        anchor = projection.worldPoint(of: grid)
                    }
                }
                // Finite numbers can still project past the largest Float.
                guard sprite.rect.isFinite else { throw .invalidSprite(index: index, .rectNotFinite) }
            }
            // Under a camera the rectangle is world units, or view points for a screen sprite: it becomes target
            // pixels here, once (E-CAM-3, -4), and everything below reads the mapped rectangle and knows no
            // camera. A canvas left to the rectangle's size is that size in the units it was given in, so a
            // pivot keeps its place on the sprite at any zoom.
            if let camera = frame.camera {
                if sprite.canvas == nil {
                    sprite.canvas = CanvasSize(width: sprite.rect.width, height: sprite.rect.height)
                }
                sprite.rect = camera.pixelRect(sprite.rect, at: anchor, in: sprite.space)
                guard sprite.rect.isFinite else { throw .invalidSprite(index: index, .rectNotFinite) }
            }
            let first = draws.count
            let visible = sprite.rect.width > 0 && sprite.rect.height > 0
            // The hit follows the canvas into the final rectangle and the mirror, as `SpriteTransform` places a
            // layer at rest (E-PICK-6). A sprite without area is drawn nowhere and has no entry.
            if visible, let hit = sprite.hit {
                let rect = sprite.rect
                let canvasWidth = Double(sprite.canvas?.width ?? rect.width)
                let canvasHeight = Double(sprite.canvas?.height ?? rect.height)
                var ax = Double(rect.width) / canvasWidth
                var bx = Double(rect.x)
                if let axis = sprite.mirrorAxis {
                    let line = Double(rect.x) + Double(axis) * ax
                    ax = -ax
                    bx = 2 * line - bx
                }
                picking.entries.append(Picking.Entry(
                    hit: hit, canvasWidth: canvasWidth, canvasHeight: canvasHeight, ax: ax, bx: bx,
                    ay: Double(rect.height) / canvasHeight, by: Double(rect.y)))
            }
            // The layers are walked in place, bottom first: no list of them is built (E-BATCH-6).
            var place = 0
            trace?.sprites.append([])
            try sprite.eachLayer { (layer) throws(EngineError) in
                defer {
                    place += 1
                    trace?.sprites[sprites.count].append(outcome)
                }
                // A sprite without area has no corners and draws nothing; what it names is still in use.
                guard visible else {
                    mark(layer.fill)
                    outcome = .absent(.noArea)
                    return
                }
                // The layer's pose and the instance's mirror move the corners of its quad and nothing else: the
                // level of detail, the clamp and the shading are the rest pose's (E-XF-1, -6, -8). Where they move
                // them is a rule on the description, like a finite rectangle: asked of a layer whether or not it
                // draws, so a frame is not refused only once a texture has arrived or a fade has begun.
                let transform = SpriteTransform(pose: layer.pose, in: sprite)
                guard transform.isFinite(over: sprite.rect) else {
                    throw .invalidSprite(index: index, .positionNotFinite(layer: place))
                }
                guard let shading = FramePlan.shading(of: layer, in: sprite) else {
                    mark(layer.fill)
                    let presence = Sprite.unit(sprite.alpha) * Sprite.unit(layer.intensity)
                    outcome = .absent(presence > 0 ? .glowUnderSilhouette : .faded)
                    return
                }
                var style = Style(blend: .premultipliedOver, shading: shading, transform: transform)
                if case .cell(let column, let count, let row, let rows) = layer.pose {
                    style.cell = Cell(column: column, count: count, row: row, rows: rows, sprite: index)
                }
                try append(layer.fill, sprite.rect, style, options)
            }
            // Every layer of a sprite has its sprite's form: its glow, its parts and its mirror included.
            if let range = depthRange, let projection = frame.projection, spriteDepthStart != nil {
                fillSpriteDepths(sprite.grid.map {
                    .form(grid: $0, box: sprite.box, projection: projection, camera: frame.camera, range: range)
                } ?? .nearest)
            }
            sprites.append(SpriteSpan(sprite: index, draws: first..<draws.count))
        }
        if barsPending {
            try appendBars(frame)
            fillSpriteDepths(.nearest)
        }
        #if DEBUG
        // Debug shapes are the top band, over the screen sprites and the bars (E-DBG-1): the frame's last draws, at
        // the nearest depth on a frame that plans sprite depth. A frame without one takes no step of this.
        if !frame.debugShapes.isEmpty {
            let spans = try appendDebugShapes(frame, mapped: options.controls.debugShapeCamera, spans: trace != nil)
            trace?.debugShapes = spans
            fillSpriteDepths(.nearest)
        }
        #endif
        if let start = spriteDepthStart {
            // A range with no draw (sprites without area) is no range: the plan is the one without it.
            if spriteDepths.isEmpty {
                spriteDepthStart = nil
                spriteDepthFrame = nil
            }
            for index in start..<draws.count {
                draws[index].fragmentDepth = true
            }
        }
        // The tile query reads the walk's own places and order, held as they are (E-PICK-3).
        picking.scale = frame.camera?.pixelsPerPoint ?? 1
        picking.camera = frame.camera
        picking.projection = frame.projection
        picking.layerTiles = layerTiles
        picking.layerEnds = layerEnds
        picking.loose = frame.tiles
        picking.order = tileOrder
        picking.cliffs = !cliffEdges.isEmpty
        batches = FramePlan.batches(
            of: draws, limit: options.controls.batchTextures, instancesPerDraw: options.controls.instancesPerDraw)
    }

    /// The instanced draws of `draws`: maximal runs, in order, of one blend and one depth write whose pages fit a
    /// set of `limit` (E-BATCH-1, -5, E-PASS-3). A run ends where the blend or `writesDepth` changes, where a draw needs a page that would be one more
    /// than the limit, or after `instancesPerDraw` draws. A function of the draws in their order and of nothing
    /// else, so the split does not depend on slot numbers or on how the frame was submitted. `limit` is clamped
    /// to `1...textureSetCapacity`, `instancesPerDraw` to at least 1.
    static func batches(of draws: [Draw], limit: Int, instancesPerDraw: Int = .max) -> [Batch] {
        let limit = min(max(limit, 1), textureSetCapacity)
        let length = max(instancesPerDraw, 1)
        var batches = [Batch]()
        var start = 0
        var set = [Int]()
        for (index, draw) in draws.enumerated() {
            var page: Int?
            if case .texture(let slot, _) = draw.source, !set.contains(slot) {
                page = slot
            }
            if index > start {
                let overflows = page != nil && set.count == limit
                let state = draw.blend != draws[start].blend || draw.writesDepth != draws[start].writesDepth
                    || draw.fragmentDepth != draws[start].fragmentDepth
                if overflows || state || index - start == length {
                    batches.append(Batch(
                        draws: start..<index, blend: draws[start].blend, textures: set, writesDepth: draws[start].writesDepth,
                        fragmentDepth: draws[start].fragmentDepth))
                    start = index
                    set.removeAll(keepingCapacity: true)
                    if case .texture(let slot, _) = draw.source {
                        page = slot
                    }
                }
            }
            if let page {
                set.append(page)
            }
        }
        if start < draws.count {
            batches.append(Batch(
                draws: start..<draws.count, blend: draws[start].blend, textures: set, writesDepth: draws[start].writesDepth,
                fragmentDepth: draws[start].fragmentDepth))
        }
        return batches
    }

    /// Where the depth forms start in the bytes `write(to:)` writes: after the last instance, which is a multiple
    /// of the 16 bytes a form is aligned to.
    var spriteDepthOffset: Int { draws.count * MemoryLayout<Instance>.stride }

    /// The bytes `write(to:)` needs: the instances, then the depth forms (E-ELEV-5), so one buffer holds both.
    var instanceBytes: Int { spriteDepthOffset + spriteDepths.count * MemoryLayout<SpriteDepth>.stride }

    /// Writes every draw as an `Instance`, in draw order, each with its place in its batch's set, and then the
    /// depth forms in order. `memory` holds at least `instanceBytes`; a shorter one is left as it is.
    func write(to memory: UnsafeMutableRawBufferPointer) {
        guard memory.count >= instanceBytes else { return }
        for batch in batches {
            for index in batch.draws {
                memory.storeBytes(
                    of: instance(index, in: batch), toByteOffset: index * MemoryLayout<Instance>.stride, as: Instance.self)
            }
        }
        for (index, form) in spriteDepths.enumerated() {
            memory.storeBytes(
                of: form, toByteOffset: spriteDepthOffset + index * MemoryLayout<SpriteDepth>.stride, as: SpriteDepth.self)
        }
    }

    /// Draw `index` as the shader reads it inside `batch`.
    func instance(_ index: Int, in batch: Batch) -> Instance {
        var slot = 0
        if slotIndexed, case .texture(let page, _) = draws[index].source {
            slot = batch.textures.firstIndex(of: page) ?? 0
        }
        return Instance(draws[index], places[index], slot: UInt8(truncatingIfNeeded: slot))
    }

    /// Every instance, in draw order: what `write(to:)` writes.
    var instances: [Instance] {
        batches.flatMap { batch in batch.draws.map { instance($0, in: batch) } }
    }

    /// The cell of a sheet a layer draws (E-XF-4, E-RIG-1), and the sprite to name when the sheet refuses it.
    private struct Cell {
        var column: Int
        var count: Int
        var row: Int
        var rows: Int
        var sprite: Int
    }

    /// How a fill is written, whatever it turns out to draw: its blend and its shading, and for a sprite's layer
    /// where its rest rectangle goes and which cell of its texture it shows. A quad has neither. A tile's fill
    /// has the tile's four corners, which it is drawn on in place of its rectangle's, and the tile's place in the
    /// walk (`refusal`) to name when the fill is refused.
    private struct Style {
        var blend: Quad.Blend
        var shading: Shading
        var transform: SpriteTransform?
        var cell: Cell?
        var corners: Corners?
        var tile: Int?
        /// For a cliff face: the box of its level step, which its fill is laid over in place of the box of
        /// its own corners.
        var slab: PixelRect?
        /// A ground top or cliff face of a frame that plans depth (`Draw.writesDepth`).
        var writesDepth = false
    }

    /// The cliff of a raised tile (E-ELEV-2): for each level step from the top down and each outline edge
    /// that faces the viewer, one opaque draw on the edge's two vertices at the step's upper level and at its
    /// lower one. All four are lattice points `(i, j, level)` through the one transform, so a face shares its
    /// upper edge with the top or the face above, its lower edge with the face below, and its sides with the
    /// faces of the next edge and of a neighbour, bit for bit. `cliff` is laid over the box of the whole step.
    /// A tile on the ground, and one on a projection no side of which faces the viewer, draws none: its art
    /// is still in use.
    private mutating func appendCliff(
        _ cliff: Quad.Fill, of tile: Tile, at index: Int, under top: Corners, on projection: GridProjection,
        _ edges: [Int], _ camera: Camera?, _ options: RenderOptions
    ) throws(EngineError) {
        guard tile.level > 0, !edges.isEmpty else {
            mark(cliff)
            return
        }
        var style = Style(blend: .opaque, shading: FramePlan.shading(of: tile), tile: index)
        style.writesDepth = depthRange != nil
        var upper = top
        for level in stride(from: tile.level - 1, through: 0, by: -1) {
            let lower = FramePlan.corners(
                of: tile.at, on: projection, level: level, shared: options.controls.sharedTileVertices, camera: camera,
                precise: options.controls.cameraInDouble, depth: depthRange)
            let slab = upper.box(with: lower)
            // The box holds every vertex of both levels, so its extent is finite exactly when they all are and
            // none lies further from another than the largest Float.
            guard slab.width.isFinite, slab.height.isFinite else {
                throw refusal(index, .positionNotFinite)
            }
            style.slab = slab
            for edge in edges {
                style.corners = Corners.face(edge, upper: upper, lower: lower)
                try append(cliff, slab, style, options)
                record(tile: index)
            }
            upper = lower
        }
    }

    /// `gather` through `cache` (E-LAYER-12): the kept entry when its key is this frame's, with no tile
    /// gathered; otherwise the walk's, kept in place of what the cache held and counted in `stats`. A refused
    /// walk keeps nothing.
    private static func gather(
        _ snapshots: [TileLayer.Snapshot], overlay: Bool, _ frame: FrameDescription, target: RenderTarget, first: Int,
        _ options: RenderOptions, cache: LayerCache?, stats: inout WalkStats
    ) throws(EngineError) -> LayerCache.Entry {
        let key = LayerCache.Key(
            layers: snapshots, projection: frame.projection, camera: frame.camera, target: target, controls: options.controls,
            limit: options.visibleLimit(overlay: overlay))
        if let kept = cache?.entry(for: key, overlay: overlay) {
            return kept
        }
        let (tiles, ends) = try gather(snapshots, overlay: overlay, frame, target: target, first: first, options)
        stats.gathered += tiles.count
        let entry = LayerCache.Entry(key: key, tiles: tiles, ends: ends)
        cache?.keep(entry, overlay: overlay)
        return entry
    }

    /// The visible tiles of `snapshots`, the frame's ground layers or with `overlay` its overlay layers, layer
    /// by layer, with where each layer's end (E-LAYER-1, -4, -8). `first` is the first layer that holds a tile:
    /// a frame without a usable projection is refused naming its first tile row by row
    /// (`invalidLayerTile`, or `invalidOverlayTile` for an overlay layer). A layer's tiles are walked row by
    /// row over the
    /// runs `GridProjection.eachVisibleRow` gives for the target's rectangle in the world (`Camera.visibleWorld`,
    /// or the target itself without a camera), every tile's box raised by the layer's highest level along `k`,
    /// within the rows and columns the layer's chunks span; a chunk no run reaches is never looked up. The
    /// tiles are counted first, so the array is made once at its size: per frame, never per tile. The count
    /// stops at the first tile past the walk's ceiling (`RenderOptions.visibleTileLimit`, or
    /// `visibleOverlayTileLimit` with `overlay`), and such a walk is refused before anything is reserved
    /// (`tooManyVisibleTiles`, `tooManyVisibleOverlayTiles`; E-LAYER-7).
    private static func gather(
        _ snapshots: [TileLayer.Snapshot], overlay: Bool, _ frame: FrameDescription, target: RenderTarget, first: Int,
        _ options: RenderOptions
    ) throws(EngineError) -> (tiles: [Tile], ends: [Int]) {
        let firstTile = snapshots[first].storage.first ?? LatticePoint(i: 0, j: 0)  // cov:allow - a layer with a tile has a first one
        func refused(_ fault: TileFault) -> EngineError {
            overlay ? .invalidOverlayTile(layer: first, at: firstTile, fault) : .invalidLayerTile(layer: first, at: firstTile, fault)
        }
        guard let projection = frame.projection else { throw refused(.withoutProjection) }
        guard projection.outline.count == 4 else {
            throw refused(.outlineNotQuadrilateral(vertices: projection.outline.count))
        }
        guard projection.outlineTurnsOneWay else { throw refused(.outlineNotConvex) }
        var rect: WorldRect?
        if options.controls.layerCulling {
            if let camera = frame.camera {
                rect = camera.visibleWorld(
                    width: Double(target.width) / camera.pixelsPerPoint, height: Double(target.height) / camera.pixelsPerPoint)
            } else {
                rect = WorldRect(minX: 0, minY: 0, maxX: Double(target.width), maxY: Double(target.height))
            }
        }
        let limit = options.visibleLimit(overlay: overlay)
        var count = 0
        for snapshot in snapshots where count <= limit {
            count = try FramePlan.count(snapshot, on: projection, in: rect, options, from: count, past: limit)
        }
        guard count <= limit else {
            throw overlay ? .tooManyVisibleOverlayTiles(count: count, limit: limit) : .tooManyVisibleTiles(count: count, limit: limit)
        }
        var tiles = [Tile]()
        var ends = [Int]()
        tiles.reserveCapacity(count)
        ends.reserveCapacity(snapshots.count)
        for snapshot in snapshots {
            try FramePlan.walk(snapshot, on: projection, in: rect, options) { tiles.append($0) }
            ends.append(tiles.count)
        }
        return (tiles, ends)
    }

    /// Calls `body` with every tile of `snapshot` whose box, raised by the snapshot's highest level, meets
    /// `rect`, rows ascending and `i` ascending; with every tile of the snapshot for no `rect` (the
    /// draw-everything reference of E-LAYER-4). A tile's lattice point is its chunk's origin plus its cell.
    static func walk(
        _ snapshot: TileLayer.Snapshot, on projection: GridProjection, in rect: WorldRect?, _ options: RenderOptions,
        _ body: (Tile) -> Void
    ) throws(EngineError) {
        let placed = options.controls.chunkOrigin
        try eachCell(snapshot, on: projection, in: rect, options) { chunk, cell, address in
            if let tile = chunk.tile(cell, origin: placed ? address.origin : LatticePoint(i: 0, j: 0)) {
                body(tile)
            }
            return true
        }
    }

    /// `from` plus the number of tiles `walk` calls its body with, the count stopping at the first tile past
    /// `limit` (E-LAYER-7): exact up to `limit`, and `limit + 1` for any walk past it, which then reads no further
    /// cell. Reads each cell's look and builds no `Tile`. It reads every cell `eachCell` visits, the empty ones of
    /// present chunks too, so a walk reads at most the ceiling's tiles plus the empty cells visited before the stop:
    /// a sparse layer whose chunks span the view can read every visible cell and still not reach the ceiling.
    static func count(
        _ snapshot: TileLayer.Snapshot, on projection: GridProjection, in rect: WorldRect?, _ options: RenderOptions,
        from: Int, past limit: Int
    ) throws(EngineError) -> Int {
        var count = from
        try eachCell(snapshot, on: projection, in: rect, options) { chunk, cell, _ in
            if chunk.cells[cell] != 0 {
                count += 1
            }
            return count <= limit
        }
        return count
    }

    /// Calls `body` with every cell of a present chunk `walk` visits, in its order: the chunk, the cell (row by row
    /// in the chunk) and the chunk's address. Stops for good once `body` returns false: no further cell is read and
    /// no further row is computed. Allocates nothing: the stop travels as `run`'s result, not as a variable it
    /// captures (a captured variable of a local function is a heap box in a debug build).
    private static func eachCell(
        _ snapshot: TileLayer.Snapshot, on projection: GridProjection, in rect: WorldRect?, _ options: RenderOptions,
        _ body: (TileLayer.Chunk, Int, ChunkAddress) -> Bool
    ) throws(EngineError) {
        let storage = snapshot.storage
        guard let span = storage.span else { return }
        let shift = TileLayer.chunkShift
        let last = TileLayer.chunkSide - 1
        // False once `body` said stop.
        func run(_ j: Int, _ run: ClosedRange<Int>) -> Bool {
            let row = j >> shift
            let local = (j & last) << shift
            for column in (run.lowerBound >> shift)...(run.upperBound >> shift) {
                let address = ChunkAddress(i: column, j: row)
                guard let chunk = storage.chunks[address] else { continue }
                let start = max(run.lowerBound, column << shift)
                let end = min(run.upperBound, (column << shift) + last)
                for i in start...end {
                    guard body(chunk, local | (i & last), address) else { return false }
                }
            }
            return true
        }
        // The chunks lie inside the layer's bounds, so the rows and columns they span are where tiles can be.
        guard let rect else {
            for j in span.j {
                guard run(j, span.i) else { return }
            }
            return
        }
        let padding = GridPadding(maxHeight: options.controls.layerElevationPadding ? Double(storage.maxLevel) : 0)
        try projection.eachVisibleRow(in: rect, padding: padding, within: span, run)
    }

    /// The layer whose tiles hold place `place` of a list of layers' tiles that end at `ends`.
    private static func layer(of place: Int, in ends: [Int]) -> Int {
        ends.firstIndex { $0 > place } ?? ends.count - 1  // cov:allow - every place lies before the last end
    }

    /// The refusal of the tile at place `place` of the walk: a layer tile by its layer and lattice point, a
    /// loose one by its index in `FrameDescription.tiles`, and past the ground's places an overlay tile by its
    /// overlay layer and lattice point.
    private func refusal(_ place: Int, _ fault: TileFault) -> EngineError {
        guard place < groundPlaces else {
            let index = place - groundPlaces
            return .invalidOverlayTile(layer: FramePlan.layer(of: index, in: overlayEnds), at: overlayTiles[index].at, fault)
        }
        guard place < layerTiles.count else { return .invalidTile(index: place - layerTiles.count, fault) }
        return .invalidLayerTile(layer: FramePlan.layer(of: place, in: layerEnds), at: layerTiles[place].at, fault)
    }

    /// Gives every draw appended since the last form `form`, in a plan with a sprite range; nothing in another.
    private mutating func fillSpriteDepths(_ form: SpriteDepth) {
        guard let start = spriteDepthStart else { return }
        while start + spriteDepths.count < draws.count {
            spriteDepths.append(form)
        }
    }

    /// Records the outcome just decided as the next of the tile at place `place` of the walk, in a plan that
    /// keeps a trace.
    private mutating func record(tile place: Int) {
        if place >= groundPlaces {
            trace?.overlayTiles[place - groundPlaces].outcomes.append(outcome)
        } else if place < layerTiles.count {
            trace?.layerTiles[place].outcomes.append(outcome)
        } else {
            trace?.tiles[place - layerTiles.count].append(outcome)
        }
    }

    /// What the tiles blend over their ground, tile by tile in the order their grounds were drawn in: the
    /// crossfade target at its progress (E-TILE-5), then the overlay (E-TILE-4), each on the corners its ground
    /// was drawn on. Then the frame's overlay layers (E-LAYER-9). The ground's places: the layers' tiles, then
    /// the frame's loose ones. `overlayOrder` is the overlay walk's order where `cache` kept it (E-LAYER-12).
    private mutating func appendTileLayers(
        _ frame: FrameDescription, _ corners: [Corners], _ order: [Int]?, _ options: RenderOptions,
        overlayOrder: [Int]??, cache: LayerCache?
    ) throws(EngineError) {
        for position in 0..<groundPlaces {
            let index = order?[position] ?? position
            let tile = index < layerTiles.count ? layerTiles[index] : frame.tiles[index - layerTiles.count]
            try appendBlended(of: tile, on: corners[index], at: index, options)
        }
        // Overlay tiles exist only on a projection `gather` accepted.
        if !overlayTiles.isEmpty, let projection = frame.projection {
            try appendOverlays(frame, on: projection, options, kept: overlayOrder, cache: cache)
        }
    }

    /// What one tile blends over its fill, on `corners`: the crossfade target at its progress, then the overlay.
    /// A target at progress 0 is absent: no draw, its texture still in use. `place` is the tile's in the walk.
    private mutating func appendBlended(
        of tile: Tile, on corners: Corners, at place: Int, _ options: RenderOptions
    ) throws(EngineError) {
        let style = Style(blend: .premultipliedOver, shading: FramePlan.shading(of: tile), corners: corners, tile: place)
        if let crossfade = tile.crossfade {
            let progress = tile.progress
            if progress > 0 {
                var fading = style
                fading.shading.multiplier *= progress
                try append(crossfade.to, corners.box, fading, options)
            } else {
                mark(crossfade.to)
                outcome = .absent(.faded)
            }
            record(tile: place)
        }
        if let overlay = tile.overlay {
            try append(overlay, corners.box, style, options)
            record(tile: place)
        }
    }

    /// The frame's overlay layers (E-LAYER-8, -9): layer by layer in list order, each layer's visible tiles as
    /// walked, or far to near once the layer holds a raised tile anywhere (`tileOrder`, a layer a group). A
    /// tile is its fill, blended premultiplied source over on the corners a ground tile at that lattice point
    /// and level has, through the one corner function, so an overlay's edge is the ground tile's edge bit for
    /// bit; then what the tile blends. Its cliff art is not drawn and stays in use. A layer's tiles passed
    /// `Tile.check()` when they were set (`TileLayer.edit`), so what is refused here is where a tile lands and
    /// what its fills name. The order is `kept` where the cache kept it, and otherwise found and kept in `cache`.
    private mutating func appendOverlays(
        _ frame: FrameDescription, on projection: GridProjection, _ options: RenderOptions, kept: [Int]??,
        cache: LayerCache?
    ) throws(EngineError) {
        let order: [Int]?
        if let kept {
            order = kept
        } else {
            order = FramePlan.tileOrder(
                layers: overlayTiles, ends: overlayEnds, raised: frame.overlayLayers.map { $0.maxLevel > 0 }, loose: [],
                on: projection)
            walkStats.ordered += overlayTiles.count
            cache?.keep(order: order, overlay: true)
        }
        if trace != nil {
            let traced = overlayTiles.indices.map {
                Trace.LayerTile(layer: FramePlan.layer(of: $0, in: overlayEnds), tile: overlayTiles[$0])
            }
            trace?.overlayTiles = traced
        }
        for position in overlayTiles.indices {
            let index = order?[position] ?? position
            let tile = overlayTiles[index]
            let place = groundPlaces + index
            let corners = FramePlan.corners(
                of: tile.at, on: projection, level: tile.level, shared: options.controls.sharedTileVertices,
                camera: frame.camera, precise: options.controls.cameraInDouble, depth: depthRange)
            guard corners.isFinite else { throw refusal(place, .positionNotFinite) }
            let style = Style(
                blend: .premultipliedOver, shading: FramePlan.shading(of: tile), corners: corners, tile: place)
            try append(tile.fill, corners.box, style, options)
            record(tile: place)
            if let cliff = tile.cliff {
                mark(cliff)
            }
            try appendBlended(of: tile, on: corners, at: place, options)
        }
    }

    /// The frame's bars, in list order (E-SHAPE-1..3, -6, -7): each one blended instance. A bar whose ends are
    /// square (`barShape` is nil) is HE-15's, on the rectangle `barRect` gives it: between its ends a
    /// `Source.bar` whose uv count device pixels from the fill's edge, `fraction * width`, which is all the
    /// shader needs to mix the pixel the edge crosses, and at fraction 0 and at 1 its track or its fill as a
    /// colour is drawn, so no pixel of a full bar is mixed, wherever its edges fall between pixels. A bar with a
    /// shape is a `Source.bar` carrying it at every fraction, 0 and 1 included, so it keeps its outline: its quad
    /// is that rectangle widened by half the edge width on every side, where the ramp reaches, and its uv are the
    /// pixel's place in the bar. A bar without area draws nothing.
    private mutating func appendBars(_ frame: FrameDescription) throws(EngineError) {
        for (index, bar) in frame.bars.enumerated() {
            do throws(BarFault) {
                try bar.check()
            } catch {
                throw .invalidBar(index: index, error)
            }
            let anchor: WorldPoint
            switch bar.anchor {
            case .world(let point):
                anchor = point
            case .grid(let point):
                guard let projection = frame.projection else { throw .invalidBar(index: index, .gridWithoutProjection) }
                anchor = projection.worldPoint(of: point)
            }
            // Finite numbers can still land past the largest Float.
            let rect = FramePlan.barRect(bar.rect, at: anchor, camera: frame.camera)
            guard rect.isFinite else { throw .invalidBar(index: index, .rectNotFinite) }
            guard rect.width > 0, rect.height > 0 else {
                trace?.bars.append(.absent(.noArea))
                continue
            }
            let fraction = Sprite.unit(bar.fraction)
            var source = Source.bar(fill: bar.fill, track: bar.track)
            var uv = SIMD4<Float>(0, 0, 1, 1)
            var quad = rect
            if let shape = FramePlan.barShape(bar.ends, of: rect, fraction: fraction, camera: frame.camera) {
                // Soft ends (E-SHAPE-6, -7): the ramp reaches half the edge width outside the outline, so the
                // quad is that much larger on every side, and the uv are the pixel's place in the bar.
                let pad = shape.edgeWidth / 2
                quad = PixelRect(x: rect.x - pad, y: rect.y - pad, width: rect.width + 2 * pad, height: rect.height + 2 * pad)
                guard quad.isFinite else { throw .invalidBar(index: index, .rectNotFinite) }
                source = .bar(fill: bar.fill, track: bar.track, shape: shape)
                uv = SIMD4(-pad, -pad, rect.width + pad, rect.height + pad)
            } else if fraction <= 0 {
                source = .color(bar.track)
            } else if fraction >= 1 {
                source = .color(bar.fill)
            } else {
                let edge = fraction * rect.width
                uv = SIMD4(-edge, 0, rect.width - edge, 1)
            }
            trace?.bars.append(.drawn(draw: draws.count, shown: nil, substitute: nil))
            draws.append(Draw(source: source, blend: .premultipliedOver))
            let (right, bottom) = (quad.x + quad.width, quad.y + quad.height)
            places.append(Placement(
                topLeft: SIMD2(quad.x, quad.y), topRight: SIMD2(right, quad.y), bottomLeft: SIMD2(quad.x, bottom),
                bottomRight: SIMD2(right, bottom), uv: uv))
        }
    }

    /// The shape of a bar whose `ends` are not square once placed (E-SHAPE-7), on `rect` in target pixels: the
    /// radius in device pixels held to half the shorter side, the edge width to the shorter side or 1 pixel,
    /// whichever is more, a negative radius or edge width as 0. Nil when both come to 0: the bar is HE-15's, bit
    /// for bit. The values are finite (`Bar.check`). The edge width's hold bounds the quad: a wider ramp only
    /// spreads a bar already all ramp, and would blend over the target around it (a finite 1e30 over all of it).
    static func barShape(_ ends: Bar.Ends, of rect: PixelRect, fraction: Float, camera: Camera?) -> BarShape? {
        let display = camera?.pixelsPerPoint ?? 1
        let shorter = min(rect.width, rect.height)
        let radius = Float(min(max(Double(ends.radius), 0) * display, Double(shorter) / 2))
        let edgeWidth = min(max(ends.edgeWidth, 0), max(1, shorter))
        guard radius > 0 || edgeWidth > 0 else { return nil }
        return BarShape(size: SIMD2(rect.width, rect.height), edge: fraction * rect.width, radius: radius, edgeWidth: edgeWidth)
    }

    /// Records that the frame names `fill`'s texture, for a fill that draws nothing: the one lookup of its id.
    /// An id the table does not know is nobody's use and no error here: what is not drawn is not refused.
    private mutating func mark(_ fill: Quad.Fill) {
        switch fill {
        case .color:
            break
        case .texture(let id), .region(let id, _, _):
            stats.idLookups += 1
            if let slot = table.index[id] {
                used.insert(slot)
            }
        }
    }

    /// One draw of `fill` over `rect`, or what the options say for a texture that is missing or not resident.
    private mutating func append(
        _ fill: Quad.Fill, _ rect: PixelRect, _ style: Style, _ options: RenderOptions
    ) throws(EngineError) {
        switch fill {
        case .color(let color):
            append(rect, color: color, style)
        case .texture(let id):
            guard let (slot, resident) = try resolve(id, rect, style, options) else { return }
            let page = TextureRegion(name: "", x: 0, y: 0, width: resident.info.width, height: resident.info.height)
            append(rect, slot: slot, resident.info, try shown(of: page, style), .nearest, style, options)
        case .region(let id, let name, let sampling):
            guard let (slot, resident) = try resolve(id, rect, style, options) else { return }
            stats.regionLookups += 1
            guard let region = resident.info.regions[name] else {
                guard options.missingTexture == .fallback else { throw .missingRegion(id, name) }
                append(rect, color: RenderOptions.fallbackColor, style, substitute: .fallback)
                return
            }
            append(rect, slot: slot, resident.info, try shown(of: region, style), sampling, style, options)
        }
    }

    /// What of `region` a draw shows: all of it, or the cell its layer's pose names.
    private func shown(of region: TextureRegion, _ style: Style) throws(EngineError) -> TextureRegion {
        // A tile's fill is laid over the tile's whole box: a trimmed region holds only part of its canvas.
        if let tile = style.tile, region.trim != nil {
            throw refusal(tile, .regionTrimmed)
        }
        guard let cell = style.cell else { return region }
        do throws(SpriteFault) {
            return try FramePlan.cell(column: cell.column, of: cell.count, row: cell.row, of: cell.rows, in: region)
        } catch {
            throw .invalidSprite(index: cell.sprite, error)
        }
    }

    /// The cell at `column` and `row` of `region` read as a sheet of `count` equal columns and `rows` equal rows
    /// (E-RIG-1): `column(_:of:in:)`, then that row of it. Refuses what a column refuses, and a sheet whose height
    /// the rows do not divide. `row` is in `0..<rows` (`Sprite.check`).
    static func cell(
        column: Int, of count: Int, row: Int, of rows: Int, in region: TextureRegion
    ) throws(SpriteFault) -> TextureRegion {
        let strip = try FramePlan.column(column, of: count, in: region)
        guard rows > 0, strip.height % rows == 0 else {
            throw .sheetRowsNotDivisible(height: strip.height, rows: rows)
        }
        let height = strip.height / rows
        return TextureRegion(name: strip.name, x: strip.x, y: strip.y + row * height, width: strip.width, height: height)
    }

    /// Column `column` of `region` read as a sheet of `count` equal columns: a region of its own, so the geometry
    /// clamps sampling to the cell and stops the level of detail where the cell is aligned. Refuses a sheet whose
    /// width the columns do not divide, and a trimmed one. `column` is in `0..<count` (`Sprite.checkedLayers`).
    static func column(_ column: Int, of count: Int, in region: TextureRegion) throws(SpriteFault) -> TextureRegion {
        guard region.trim == nil else { throw .sheetTrimmed }
        guard count > 0, region.width % count == 0 else {
            throw .sheetNotDivisible(width: region.width, count: count)
        }
        let width = region.width / count
        return TextureRegion(
            name: region.name, x: region.x + column * width, y: region.y, width: width, height: region.height)
    }

    /// The resident texture of `id`, or `nil` after drawing what the options say for a missing or non-resident one.
    private mutating func resolve(
        _ id: TextureID, _ rect: PixelRect, _ style: Style, _ options: RenderOptions
    ) throws(EngineError) -> (Int, ResidentTexture)? {
        stats.idLookups += 1
        switch table.lookup(id) {
        case .resident(let slot, let resident):
            used.insert(slot)
            return (slot, resident)
        case .nonResident(let slot):
            used.insert(slot)
            if !nonResident.contains(id) {
                nonResident.append(id)
            }
            outcome = .absent(.notResident)
            if case .placeholder(let color) = options.nonResident {
                append(rect, color: color, style, substitute: .placeholder)
            }
            return nil
        case .unknown:
            guard options.missingTexture == .fallback else { throw .missingTexture(id) }
            append(rect, color: RenderOptions.fallbackColor, style, substitute: .fallback)
            return nil
        }
    }

    private mutating func append(
        _ rect: PixelRect, color: RGBA8, _ style: Style, substitute: Trace.Substitute? = nil
    ) {
        outcome = .drawn(draw: draws.count, shown: nil, substitute: substitute)
        draws.append(Draw(source: .color(color), blend: style.blend, shading: style.shading, writesDepth: style.writesDepth))
        appendQuad(
            left: rect.x, top: rect.y, right: rect.x + rect.width, bottom: rect.y + rect.height, uv: SIMD4(0, 0, 1, 1),
            style)
    }

    private mutating func append(
        _ rect: PixelRect, slot: Int, _ info: TextureInfo, _ region: TextureRegion, _ sampling: Sampling,
        _ style: Style, _ options: RenderOptions
    ) {
        let geometry = FramePlan.geometry(rect, info, region, sampling, regionClamp: options.controls.regionClamp)
        let shown = Trace.Shown(
            slot: slot, x: region.x, y: region.y, width: region.width, height: region.height, pageWidth: info.width,
            pageHeight: info.height)
        outcome = .drawn(draw: draws.count, shown: shown, substitute: nil)
        draws.append(Draw(
            source: .texture(slot: slot, geometry.draw), blend: style.blend, shading: style.shading,
            writesDepth: style.writesDepth))
        appendQuad(
            left: geometry.left, top: geometry.top, right: geometry.right, bottom: geometry.bottom, uv: geometry.uv,
            style)
    }

    /// The place of the draw just appended: the rectangle's corners, moved by the style's transform when there
    /// is one. The uv stay with their corners, so a turned or mirrored layer shows the same texels, elsewhere.
    /// A tile's draw lands on the tile's corners instead, around its outline (the diagonal the two triangles
    /// share runs from the second vertex to the fourth), with the uv rectangle over their box and, on a frame
    /// that plans depth, each corner's depth beside it.
    private mutating func appendQuad(
        left: Float, top: Float, right: Float, bottom: Float, uv: SIMD4<Float>, _ style: Style
    ) {
        if let corners = style.corners {
            // A cliff face's fill lies over its level step's box, of which the face's own box is a part.
            let shown = style.slab.map { FramePlan.part(of: uv, over: $0, low: corners.low, high: corners.high) } ?? uv
            let d = corners.depth
            places.append(Placement(
                topLeft: corners.first, topRight: corners.second, bottomLeft: corners.fourth, bottomRight: corners.third,
                uv: shown, boxed: true, depth: depthRange == nil ? nil : SIMD4(d[0], d[1], d[3], d[2])))
            return
        }
        var topLeft = SIMD2(left, top)
        var topRight = SIMD2(right, top)
        var bottomLeft = SIMD2(left, bottom)
        var bottomRight = SIMD2(right, bottom)
        if let transform = style.transform {
            topLeft = transform.apply(topLeft)
            topRight = transform.apply(topRight)
            bottomLeft = transform.apply(bottomLeft)
            bottomRight = transform.apply(bottomRight)
        }
        places.append(Placement(
            topLeft: topLeft, topRight: topRight, bottomLeft: bottomLeft, bottomRight: bottomRight, uv: uv))
    }

    struct Geometry: Equatable {
        var left: Float
        var top: Float
        var right: Float
        var bottom: Float
        /// u0, v0, u1, v1: the region's rectangle over the page.
        var uv: SIMD4<Float>
        var draw: TexturedDraw
    }

    /// How far inside a region, in level-0 texels per axis, sampling is clamped.
    ///
    /// Linear: half a texel of the coarsest level the trilinear footprint reads (`ceil(lod)`), so no footprint
    /// reaches past the region. Nearest: half a level-0 texel at every level. A nearest read at level L takes the
    /// texel the coordinate falls in, and the region lies on level L's grid for every L up to its `maxLevel`, so any
    /// coordinate strictly inside it reads one of its own texels; a deeper inset would drop the outer texel ring of
    /// the level read. Either inset is capped at half the region on its axis, so the clamp never inverts (a 4x1 page
    /// drawn whole at level 2 clamps y to the middle row).
    static func clampInset(lod: Float, sampling: Sampling, width: Float, height: Float) -> SIMD2<Float> {
        let inset: Float =
            switch sampling {
            case .linear: 0.5 * Float(1 << Int(lod.rounded(.up)))
            case .nearest: 0.5
            }
        return SIMD2(min(inset, width / 2), min(inset, height / 2))
    }

    /// Where a region lands in `rect` and how it is sampled. `rect` is the cell's full canvas: a trimmed region
    /// draws into the part its trim describes. The level of detail is computed here from the canvas size, so a
    /// trimmed cell and its full-canvas original get the same level (E-TEX-4).
    static func geometry(
        _ rect: PixelRect, _ info: TextureInfo, _ region: TextureRegion, _ sampling: Sampling, regionClamp: Bool
    ) -> Geometry {
        let canvasWidth = Float(region.trim?.sourceWidth ?? region.width)
        let canvasHeight = Float(region.trim?.sourceHeight ?? region.height)
        var left = rect.x
        var top = rect.y
        var right = rect.x + rect.width
        var bottom = rect.y + rect.height
        if let trim = region.trim {
            // Each edge is the rectangle's origin plus a share of its side. The share is formed in Double, where
            // the side times the offset cannot overflow, and lies in 0...side (a trim lies inside its canvas), so
            // every edge lies inside the rectangle and is finite whenever the rectangle's far corner is (E-TEX-12).
            // On whole-pixel sides and offsets the Float product was exact, so the edges are as before (E-TEX-4).
            func share(_ side: Float, _ offset: Int, _ canvas: Float) -> Float {
                Float(Double(side) * Double(offset) / Double(canvas))
            }
            left = rect.x + share(rect.width, trim.offsetX, canvasWidth)
            top = rect.y + share(rect.height, trim.offsetY, canvasHeight)
            right = rect.x + share(rect.width, trim.offsetX + region.width, canvasWidth)
            bottom = rect.y + share(rect.height, trim.offsetY + region.height, canvasHeight)
        }
        let pageWidth = Float(info.width)
        let pageHeight = Float(info.height)
        let maxLevel = TextureContainer.maxLevel(of: region, width: info.width, height: info.height, levelCount: info.levelCount)
        let scale = max(canvasWidth / rect.width, canvasHeight / rect.height)
        let lod = min(max(log2(scale), 0), Float(maxLevel))
        let x = Float(region.x)
        let y = Float(region.y)
        let w = Float(region.width)
        let h = Float(region.height)
        let inset = clampInset(lod: lod, sampling: sampling, width: w, height: h)
        let draw = TexturedDraw(
            clampMin: regionClamp ? SIMD2((x + inset.x) / pageWidth, (y + inset.y) / pageHeight) : SIMD2(0, 0),
            clampMax: regionClamp ? SIMD2((x + w - inset.x) / pageWidth, (y + h - inset.y) / pageHeight) : SIMD2(1, 1),
            lod: lod, linear: sampling == .linear,
            multiplyAlpha: TexturePolicy.sampling(info.encoding, info.colorSpace, info.alpha).multiplyAlpha)
        return Geometry(
            left: left, top: top, right: right, bottom: bottom,
            uv: SIMD4(x / pageWidth, y / pageHeight, (x + w) / pageWidth, (y + h) / pageHeight), draw: draw)
    }
}
