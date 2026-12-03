import Foundation

/// A validated frame, ready for any GPU back end: what to clear with, the vertices and one draw per visible quad,
/// opaque draws first.
///
/// Building a plan is pure, so every refusal (target size, format, a quad that is not finite, a sprite's layer
/// drawn where no `Float` reaches, a missing texture or region) is decided on the CPU, before a Metal call exists that validation could object to. A plan reads one
/// pinned `TextureTable` and nothing else, and resolves each `TextureID` once to a slot (no string lookup in the
/// back end).
struct FramePlan {
    enum Source: Equatable {
        case color(RGBA8)
        case texture(slot: Int, TexturedDraw)

        /// A textured source, for what depends only on the kind of source (the pipeline key).
        static let anyTexture = Source.texture(
            slot: 0, TexturedDraw(clampMin: .zero, clampMax: .one, lod: 0, linear: false, multiplyAlpha: false))
    }

    /// Per-draw sampling data (per instance once quads are batched, #6): one textured path for every texture.
    struct TexturedDraw: Equatable {
        /// The uv rectangle sampling is clamped to: the region inset by half a texel of the coarsest level read.
        var clampMin: SIMD2<Float>
        var clampMax: SIMD2<Float>
        /// The level of detail, from the scale, clamped to `0...maxLevel` of the region.
        var lod: Float
        var linear: Bool
        var multiplyAlpha: Bool
    }

    /// What a draw does to its source's colour before it is blended, in linear light (E-BLEND-2, -3, -5, -7):
    /// per-draw data today, per instance once quads are batched (#6). The shader's `shade` reads it in this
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

    struct Draw: Equatable {
        /// Index of the first of this quad's six vertices.
        var firstVertex: Int
        var source: Source
        var blend: Quad.Blend
        var shading = Shading.identity
    }

    /// Floats per vertex: position x, y in target pixels, then texture u, v.
    static let floatsPerVertex = 4
    static let verticesPerQuad = 6

    let table: TextureTable
    var clearColor: RGBA8
    var vertices: [Float] = []
    var draws: [Draw] = []
    /// Known textures the frame named that were not resident, in the order first named. The frame loop (#9)
    /// decides whether to load them.
    var nonResident: [TextureID] = []
    /// What the final stage does to the scene: `ColorPipeline.output`, or nothing in a negative control.
    let output: OutputTransfer

    /// The ids `frame` names: what a pin records as used.
    static func named(_ frame: FrameDescription) -> Set<TextureID> {
        var fills = frame.quads.map(\.fill)
        for sprite in frame.sprites {
            for case .layer(let layer) in sprite.stack {
                fills.append(layer.fill)
            }
            fills += sprite.inserts.map(\.layer.fill)
        }
        return Set(fills.compactMap { fill in
            switch fill {
            case .color: nil
            case .texture(let id), .region(let id, _, _): id
            }
        })
    }

    init(
        frame: FrameDescription,
        target: RenderTarget,
        options: RenderOptions,
        maxTextureSide: Int = PixelImage.maximumDimension,
        table: TextureTable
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
        var blended = false
        for (index, quad) in frame.quads.enumerated() {
            let rect = quad.rect
            guard rect.x.isFinite, rect.y.isFinite, (rect.x + rect.width).isFinite, (rect.y + rect.height).isFinite else {
                throw .invalidQuad(index: index)
            }
            // The order rule is on the description, not on what is visible: a culled quad breaks it too.
            if quad.blend == .opaque && blended {
                throw .opaqueAfterBlended(index: index)
            }
            blended = blended || quad.blend != .opaque
            guard rect.width > 0, rect.height > 0 else { continue }
            try append(quad.fill, rect, Style(blend: quad.blend, shading: .identity), options)
        }
        // Sprites after every quad, each one's layers bottom first, all through the one blend state: a glow is
        // the same pipeline writing alpha 0 (E-BLEND-2).
        for (index, sprite) in frame.sprites.enumerated() {
            let layers: [SpriteLayer]
            do throws(SpriteFault) {
                layers = try sprite.checkedLayers()
            } catch {
                throw .invalidSprite(index: index, error)
            }
            guard sprite.rect.width > 0, sprite.rect.height > 0 else { continue }
            for (position, layer) in layers.enumerated() {
                // The layer's pose and the instance's mirror move the corners of its quad and nothing else: the
                // level of detail, the clamp and the shading are the rest pose's (E-XF-1, -6, -8). Where they move
                // them is a rule on the description, like a finite rectangle: asked of a layer whether or not it
                // draws, so a frame is not refused only once a texture has arrived or a fade has begun.
                let transform = SpriteTransform(pose: layer.pose, in: sprite)
                guard transform.isFinite(over: sprite.rect) else {
                    throw .invalidSprite(index: index, .positionNotFinite(layer: position))
                }
                guard let shading = FramePlan.shading(of: layer, in: sprite) else { continue }
                var style = Style(blend: .premultipliedOver, shading: shading, transform: transform)
                if case .cell(let column, let count) = layer.pose {
                    style.cell = Cell(column: column, count: count, sprite: index)
                }
                try append(layer.fill, sprite.rect, style, options)
            }
        }
    }

    /// The column of a sheet a layer draws (E-XF-4), and the sprite to name when the sheet refuses it.
    private struct Cell {
        var column: Int
        var count: Int
        var sprite: Int
    }

    /// How a fill is written, whatever it turns out to draw: its blend and its shading, and for a sprite's layer
    /// where its rest rectangle goes and which cell of its texture it shows. A quad has neither.
    private struct Style {
        var blend: Quad.Blend
        var shading: Shading
        var transform: SpriteTransform?
        var cell: Cell?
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
            guard let region = resident.info.regions[name] else {
                guard options.missingTexture == .fallback else { throw .missingRegion(id, name) }
                append(rect, color: RenderOptions.fallbackColor, style)
                return
            }
            append(rect, slot: slot, resident.info, try shown(of: region, style), sampling, style, options)
        }
    }

    /// What of `region` a draw shows: all of it, or the cell its layer's pose names.
    private func shown(of region: TextureRegion, _ style: Style) throws(EngineError) -> TextureRegion {
        guard let cell = style.cell else { return region }
        do throws(SpriteFault) {
            return try FramePlan.column(cell.column, of: cell.count, in: region)
        } catch {
            throw .invalidSprite(index: cell.sprite, error)
        }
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
        switch table.lookup(id) {
        case .resident(let slot, let resident):
            return (slot, resident)
        case .nonResident:
            if !nonResident.contains(id) {
                nonResident.append(id)
            }
            if case .placeholder(let color) = options.nonResident {
                append(rect, color: color, style)
            }
            return nil
        case .unknown:
            guard options.missingTexture == .fallback else { throw .missingTexture(id) }
            append(rect, color: RenderOptions.fallbackColor, style)
            return nil
        }
    }

    private mutating func append(_ rect: PixelRect, color: RGBA8, _ style: Style) {
        draws.append(Draw(
            firstVertex: vertices.count / FramePlan.floatsPerVertex, source: .color(color), blend: style.blend,
            shading: style.shading))
        appendQuad(
            left: rect.x, top: rect.y, right: rect.x + rect.width, bottom: rect.y + rect.height, uv: SIMD4(0, 0, 1, 1),
            style.transform)
    }

    private mutating func append(
        _ rect: PixelRect, slot: Int, _ info: TextureInfo, _ region: TextureRegion, _ sampling: Sampling,
        _ style: Style, _ options: RenderOptions
    ) {
        let geometry = FramePlan.geometry(rect, info, region, sampling, regionClamp: options.controls.regionClamp)
        draws.append(Draw(
            firstVertex: vertices.count / FramePlan.floatsPerVertex, source: .texture(slot: slot, geometry.draw),
            blend: style.blend, shading: style.shading))
        appendQuad(
            left: geometry.left, top: geometry.top, right: geometry.right, bottom: geometry.bottom, uv: geometry.uv,
            style.transform)
    }

    /// Two triangles over the rectangle, its corners moved by `transform` when there is one. The uv stay with
    /// their corners, so a turned or mirrored layer shows the same texels, elsewhere.
    private mutating func appendQuad(
        left: Float, top: Float, right: Float, bottom: Float, uv: SIMD4<Float>, _ transform: SpriteTransform?
    ) {
        let (u0, v0, u1, v1) = (uv.x, uv.y, uv.z, uv.w)
        var topLeft = SIMD2(left, top)
        var topRight = SIMD2(right, top)
        var bottomLeft = SIMD2(left, bottom)
        var bottomRight = SIMD2(right, bottom)
        if let transform {
            topLeft = transform.apply(topLeft)
            topRight = transform.apply(topRight)
            bottomLeft = transform.apply(bottomLeft)
            bottomRight = transform.apply(bottomRight)
        }
        vertices += [
            topLeft.x, topLeft.y, u0, v0,
            topRight.x, topRight.y, u1, v0,
            bottomLeft.x, bottomLeft.y, u0, v1,
            topRight.x, topRight.y, u1, v0,
            bottomRight.x, bottomRight.y, u1, v1,
            bottomLeft.x, bottomLeft.y, u0, v1,
        ]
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
            left = rect.x + rect.width * Float(trim.offsetX) / canvasWidth
            top = rect.y + rect.height * Float(trim.offsetY) / canvasHeight
            right = rect.x + rect.width * Float(trim.offsetX + region.width) / canvasWidth
            bottom = rect.y + rect.height * Float(trim.offsetY + region.height) / canvasHeight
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
