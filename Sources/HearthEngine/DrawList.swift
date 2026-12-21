/// What a frame draws, in draw order: every quad and every sprite of a description with what became of each of
/// its layers, every draw with the four corners that are rasterised, and the batches that draw them (D17's draw
/// list; the intended half of a frame report, E-RPT-3).
///
/// It is the plan's own recording (`FramePlan.Trace`) read beside the description, so it cannot disagree with
/// what is drawn. Textures are named by `TextureID`, never by slot, and nothing of a device is in it: the same
/// value comes out on any GPU and on none.
package struct DrawList: Sendable, Hashable {
    /// Where a drawable comes from: its index in `FrameDescription.tiles`, `.quads` or `.sprites`, or for a
    /// visible tile of a retained layer (HE-25) the layer's place in `FrameDescription.tileLayers` and the
    /// tile's lattice point, as `EngineError.invalidLayerTile` names it.
    package enum Source: Sendable, Hashable {
        case quad(Int)
        case sprite(Int)
        case tile(Int)
        case layerTile(layer: Int, at: LatticePoint)
        /// A visible tile of an overlay layer (HE-42): the layer's place in `FrameDescription.overlayLayers`
        /// and the tile's lattice point, as `EngineError.invalidOverlayTile` names it.
        case overlayTile(layer: Int, at: LatticePoint)
        /// A bar (HE-15): its index in `FrameDescription.bars`.
        case bar(Int)
        #if DEBUG
        /// A debug shape (HE-12, debug builds only): its index in `FrameDescription.debugShapes`.
        case debug(Int)
        #endif
    }

    /// Why a layer left no draw.
    package enum Absence: String, Sendable, Hashable, CaseIterable {
        /// The quad or the sprite has no area.
        case noArea
        /// Alpha times intensity left nothing of the layer.
        case faded
        /// A glow under a silhouette: no coverage to fill.
        case glowUnderSilhouette
        /// The texture is known and not resident, and the options draw nothing for it.
        case notResident
    }

    /// What was drawn in place of a texture.
    package enum Substitute: String, Sendable, Hashable, CaseIterable {
        /// The colour the options name for a texture that is not resident.
        case placeholder
        /// `RenderOptions.fallbackColor`, for a texture or region the table does not know.
        case fallback
    }

    package enum Outcome: Sendable, Hashable {
        /// The layer is draw `draw` of `draws`.
        case drawn(draw: Int, substitute: Substitute?)
        case absent(Absence)
    }

    /// The rectangle of a page a draw samples, in texels: the whole page, a region or a cell.
    package struct Shown: Sendable, Hashable {
        package var texture: TextureID
        package var x: Int
        package var y: Int
        package var width: Int
        package var height: Int
        package var pageWidth: Int
        package var pageHeight: Int
    }

    /// One layer of a drawable as the description holds it, and what became of it. A quad is one surface layer.
    package struct Layer: Sendable, Hashable {
        package var fill: Quad.Fill
        package var kind: SpriteLayer.Kind
        package var intensity: Float
        package var pose: SpriteLayer.Pose
        package var outcome: Outcome
    }

    package struct Drawable: Sendable, Hashable {
        package var source: Source
        package var order: SpriteOrder?
        package var rect: PixelRect
        package var canvas: CanvasSize?
        package var mirrorAxis: Float?
        package var tint: RGBA8
        package var alpha: Float
        package var mode: Sprite.FillMode
        package var layers: [Layer]
        /// The sprite's grid point as the description holds it; nil for a quad and a sprite in world points.
        /// `rect` is the description's too, relative to this point; the draws' corners are where it lands.
        /// A tile stands at its lattice point, at the height of its level, and its `rect` is the box of the
        /// projection's outline relative to that point: what its ground's fills are laid over. Its layers are
        /// the ground, the faces of its cliff from the top down, the crossfade target and the overlay.
        package var grid: GridPoint?
        /// The sprite's sort box as the description holds it, relative to `grid` (HE-24); nil for a sprite without
        /// one, a quad and a tile.
        package var box: SortBox?
        /// The consumer's hit as the description holds it (`Quad.hit`, `Sprite.hit`, HE-26); nil for a drawable
        /// without one, a tile of any kind and a bar.
        package var hit: Hit?
        /// The sprite's space; `.world` for every other drawable.
        package var space: Sprite.Space = .world
    }

    /// A layer of the frame's `tileLayers` or `overlayLayers` as the plan walked it (HE-146): the tiles its
    /// snapshot holds and how many of them the plan walked and listed. The rest were culled.
    package struct LayerCount: Sendable, Hashable {
        package var tiles: Int
        package var listed: Int
    }

    package struct Point: Sendable, Hashable {
        package var x: Float
        package var y: Float
    }

    package struct Draw: Sendable, Hashable {
        /// Top-left, top-right, bottom-left, bottom-right in target pixels: the `Float`s that are rasterised.
        package var corners: [Point]
        package var blend: Quad.Blend
        /// The index of its batch in `batches`.
        package var batch: Int
        /// What it samples; nil for a colour.
        package var shown: Shown?
        /// Its colour when it samples nothing: the fill's, or the substitute's.
        package var color: RGBA8?
    }

    package struct Batch: Sendable, Hashable {
        package var draws: Range<Int>
        package var blend: Quad.Blend
        /// Whether it uses the textured stage.
        package var textured: Bool
        /// Its pages in the order first used.
        package var textures: [TextureID]
    }

    /// The visible tiles of the retained layers, layer by layer in walk order (rows ascending, `i` ascending; a
    /// culled tile is not listed), then the loose tiles in the order given (the draws of either are far to near
    /// once one of their group is raised), then the visible tiles of the overlay layers, layer by layer in walk
    /// order, then quads in the order given, then sprites in draw order, then bars in the order given (their
    /// draws lie between the world sprites' and the screen sprites'), then in a debug build the debug shapes in
    /// the order given (the frame's last draws).
    package var drawables: [Drawable]
    package var draws: [Draw]
    package var batches: [Batch]
    /// One entry per place in `FrameDescription.tileLayers`, and one per place in `overlayLayers`: the snapshot's
    /// tile count and the drawables of that layer in `drawables`. No state of the plan beyond its walk.
    package var tileLayers: [LayerCount]
    package var overlayLayers: [LayerCount]
    /// The plan's own pick queries (`FramePlan.picking`), so the frame a list describes answers them as the frame
    /// that was drawn does.
    package var picking: Picking

    /// The draw list of `frame` against what `textures` holds now, with no device: a plan against the pinned
    /// table, at the largest target any device takes. Describing a frame is not a use: the library's LRU order
    /// and what `purge(.unused)` keeps are untouched. Throws what a render of the frame would throw before any
    /// GPU call.
    package init(
        frame: FrameDescription, target: RenderTarget, options: RenderOptions = RenderOptions(), textures: TextureLibrary
    ) throws(EngineError) {
        let plan = try FramePlan(frame: frame, target: target, options: options, table: textures.pin(), recording: true)
        self.init(plan: plan, frame: frame)
    }

    /// The list of a plan built with `recording: true` from `frame`.
    init(plan: FramePlan, frame: FrameDescription) {
        let trace = plan.trace ?? FramePlan.Trace()  // cov:allow - both callers build the plan recording
        var batchOf = [Int](repeating: 0, count: plan.draws.count)
        for (index, batch) in plan.batches.enumerated() {
            for draw in batch.draws {
                batchOf[draw] = index
            }
        }
        var draws = plan.draws.indices.map { index -> Draw in
            let place = plan.places[index]
            var color: RGBA8?
            switch plan.draws[index].source {
            case .color(let value): color = value
            // A bar's draw is said by its fill; its track and its fraction are not in the list.
            case .bar(let fill, _, _): color = fill
            case .texture: break
            }
            return Draw(
                corners: [place.topLeft, place.topRight, place.bottomLeft, place.bottomRight].map { Point(x: $0.x, y: $0.y) },
                blend: plan.draws[index].blend, batch: batchOf[index], shown: nil, color: color)
        }
        func outcome(_ traced: FramePlan.Trace.Outcome) -> Outcome {
            switch traced {
            case .absent(let reason):
                return .absent(reason)
            case .drawn(let draw, let shown, let substitute):
                if let shown {
                    draws[draw].shown = Shown(
                        texture: plan.table.ids[shown.slot], x: shown.x, y: shown.y, width: shown.width,
                        height: shown.height, pageWidth: shown.pageWidth, pageHeight: shown.pageHeight)
                }
                return .drawn(draw: draw, substitute: substitute)
            }
        }
        var drawables = [Drawable]()
        // A tile is its ground, its crossfade target at its progress and its overlay, as the plan walked them. Its
        // dim and desaturate are said as the mode they shade its layers with. A plan with tiles had a projection.
        if let projection = frame.projection {
            let box = DrawList.outlineBox(of: projection)
            func drawable(_ source: Source, _ tile: Tile, _ outcomes: [FramePlan.Trace.Outcome]) -> Drawable {
                var blended = [(Quad.Fill, Float)]()
                if let crossfade = tile.crossfade { blended.append((crossfade.to, crossfade.progress)) }
                if let overlay = tile.overlay { blended.append((overlay, 1)) }
                // Between the ground and what the tile blends, the plan walked the faces of its cliff, one per
                // level step and facing edge from the top down (E-ELEV-2): each is a layer of the cliff's art.
                var fills: [(Quad.Fill, Float)] = [(tile.fill, 1)]
                if let cliff = tile.cliff {
                    fills += outcomes.dropFirst().dropLast(blended.count).map { _ in (cliff, 1) }
                }
                fills += blended
                let layers = zip(fills, outcomes).map { fill, traced in
                    Layer(fill: fill.0, kind: .surface, intensity: fill.1, pose: .rest, outcome: outcome(traced))
                }
                let plain = tile.desaturate == 0 && tile.dim == 0
                return Drawable(
                    source: source, order: nil, rect: box, canvas: nil, mirrorAxis: nil, tint: .white, alpha: 1,
                    mode: plain ? .plain : .desaturated(amount: tile.desaturate, dim: tile.dim), layers: layers,
                    grid: GridPoint(i: Double(tile.at.i), j: Double(tile.at.j), h: Double(tile.level)))
            }
            // The layers' visible tiles first, as the plan walked them (HE-25): a layer tile is a tile.
            for traced in trace.layerTiles {
                drawables.append(drawable(.layerTile(layer: traced.layer, at: traced.tile.at), traced.tile, traced.outcomes))
            }
            for (index, (tile, outcomes)) in zip(frame.tiles, trace.tiles).enumerated() {
                drawables.append(drawable(.tile(index), tile, outcomes))
            }
            // An overlay tile is its fill, its crossfade target and its overlay, all blended; it has no faces.
            for traced in trace.overlayTiles {
                drawables.append(drawable(.overlayTile(layer: traced.layer, at: traced.tile.at), traced.tile, traced.outcomes))
            }
        }
        for (index, (quad, traced)) in zip(frame.quads, trace.quads).enumerated() {
            let layer = Layer(fill: quad.fill, kind: .surface, intensity: 1, pose: .rest, outcome: outcome(traced))
            drawables.append(Drawable(
                source: .quad(index), order: nil, rect: quad.rect, canvas: nil, mirrorAxis: nil, tint: .white, alpha: 1,
                mode: .plain, layers: [layer], grid: nil, hit: quad.hit))
        }
        for (span, outcomes) in zip(plan.sprites, trace.sprites) {
            let sprite = frame.sprites[span.sprite]
            var layers = [Layer]()
            var place = 0
            sprite.eachLayer { layer in
                layers.append(Layer(
                    fill: layer.fill, kind: layer.kind, intensity: layer.intensity, pose: layer.pose,
                    outcome: outcome(outcomes[place])))
                place += 1
            }
            drawables.append(Drawable(
                source: .sprite(span.sprite), order: sprite.order, rect: sprite.rect, canvas: sprite.canvas,
                mirrorAxis: sprite.mirrorAxis, tint: sprite.tint, alpha: sprite.alpha, mode: sprite.mode, layers: layers,
                grid: sprite.grid, box: sprite.box, hit: sprite.hit, space: sprite.space))
        }
        // A bar is one surface layer of its fill colour: its rectangle as the description holds it, in points
        // from its anchor, and its grid point when it is anchored on one.
        for (index, (bar, traced)) in zip(frame.bars, trace.bars).enumerated() {
            let layer = Layer(fill: .color(bar.fill), kind: .surface, intensity: 1, pose: .rest, outcome: outcome(traced))
            var grid: GridPoint?
            if case .grid(let point) = bar.anchor {
                grid = point
            }
            drawables.append(Drawable(
                source: .bar(index), order: nil, rect: bar.rect, canvas: nil, mirrorAxis: nil, tint: .white, alpha: 1,
                mode: .plain, layers: [layer], grid: grid))
        }
        #if DEBUG
        // A debug shape is one surface layer of its colour per draw, and one absent layer for a shape that draws
        // nothing; its rectangle is the bounds of its points as the description holds them, in its space. No hit.
        for (index, (shape, span)) in zip(frame.debugShapes, trace.debugShapes).enumerated() {
            let fill = Quad.Fill.color(shape.color)
            var layers = span.map { Layer(fill: fill, kind: .surface, intensity: 1, pose: .rest, outcome: .drawn(draw: $0, substitute: nil)) }
            if layers.isEmpty {
                layers = [Layer(fill: fill, kind: .surface, intensity: 1, pose: .rest, outcome: .absent(.noArea))]
            }
            drawables.append(Drawable(
                source: .debug(index), order: nil, rect: DrawList.bounds(of: shape), canvas: nil, mirrorAxis: nil, tint: .white,
                alpha: 1, mode: .plain, layers: layers, grid: nil, space: shape.space))
        }
        #endif
        // Each layer's tiles as its snapshot holds them and as the plan listed them: what the walk culled is the
        // difference (HE-146).
        func counts(_ snapshots: [TileLayer.Snapshot], _ listed: [Int]) -> [LayerCount] {
            var per = [Int](repeating: 0, count: snapshots.count)
            for layer in listed {
                per[layer] += 1
            }
            return zip(snapshots, per).map { LayerCount(tiles: $0.tileCount, listed: $1) }
        }
        tileLayers = counts(frame.tileLayers, trace.layerTiles.map(\.layer))
        overlayLayers = counts(frame.overlayLayers, trace.overlayTiles.map(\.layer))
        picking = plan.picking
        self.drawables = drawables
        self.draws = draws
        batches = plan.batches.map { batch in
            Batch(
                draws: batch.draws, blend: batch.blend, textured: batch.stage == .textured,
                textures: batch.textures.map { plan.table.ids[$0] })
        }
    }

    /// The box of `projection`'s tile outline relative to a tile's lattice point, in target pixels: the rectangle
    /// a tile's fills are laid over, wherever the tile is.
    static func outlineBox(of projection: GridProjection) -> PixelRect {
        let xs = projection.outline.map { Double($0.i) * projection.i.x + Double($0.j) * projection.j.x }
        let ys = projection.outline.map { Double($0.i) * projection.i.y + Double($0.j) * projection.j.y }
        // A projection's outline is never empty.
        let left = xs.min() ?? 0, top = ys.min() ?? 0
        return PixelRect(
            x: Float(left), y: Float(top), width: Float((xs.max() ?? 0) - left), height: Float((ys.max() ?? 0) - top))
    }

    #if DEBUG
    /// The rectangle a debug shape's points span, in its space, as the description holds them: the two ends of a
    /// line, the diamond's or the ellipse's box, the rectangle the right way round.
    static func bounds(of shape: DebugShape) -> PixelRect {
        let (x0, y0, x1, y1): (Double, Double, Double, Double)
        switch shape.form {
        case .line(let from, let to):
            (x0, y0, x1, y1) = (from.x, from.y, to.x, to.y)
        case .diamond(let center, let size):
            (x0, y0, x1, y1) = (center.x - size.x / 2, center.y - size.y / 2, center.x + size.x / 2, center.y + size.y / 2)
        case .ellipse(let rect), .rect(let rect, _):
            (x0, y0, x1, y1) = (rect.minX, rect.minY, rect.maxX, rect.maxY)
        }
        let (left, top) = (Swift.min(x0, x1), Swift.min(y0, y1))
        return PixelRect(x: Float(left), y: Float(top), width: Float(Swift.max(x0, x1) - left), height: Float(Swift.max(y0, y1) - top))
    }
    #endif

    /// The id of each draw's drawable in an id map: its drawable's place in `drawables` plus 1, since 0 is
    /// "nothing here". One per draw, in draw order.
    package var mapIDs: [UInt32] {
        var ids = [UInt32](repeating: 0, count: draws.count)
        for (index, drawable) in drawables.enumerated() {
            for layer in drawable.layers {
                if case .drawn(let draw, _) = layer.outcome {
                    ids[draw] = UInt32(index + 1)
                }
            }
        }
        return ids
    }
}

/// How a drawable's id is written into the id image: 24 bits in red (low), green and blue, alpha 255. 0 is a
/// pixel nothing covers, which reads back as the cleared `(0, 0, 0, 0)`.
package enum IDColor {
    /// The largest id an id image holds.
    package static let maximum = 0xFF_FFFF

    /// The colour of `id`, or nil outside `1...maximum`.
    package static func color(of id: Int) -> RGBA8? {
        guard id >= 1, id <= maximum else { return nil }
        return RGBA8(UInt8(id & 0xFF), UInt8((id >> 8) & 0xFF), UInt8((id >> 16) & 0xFF), 255)
    }

    /// The id a pixel of an id image holds; 0 for a cleared one.
    package static func id(of color: RGBA8) -> Int {
        Int(color.r) | Int(color.g) << 8 | Int(color.b) << 16
    }

    /// Refuses a frame with more drawables than ids, before any GPU call.
    static func check(drawables: Int) throws(EngineError) {
        guard drawables <= maximum else { throw .idMapOverflow(drawables: drawables, limit: maximum) }
    }
}
