/// What is wrong with a sprite (`EngineError.invalidSprite`).
public enum SpriteFault: Error, Sendable, Equatable, CustomStringConvertible {
    /// The rectangle is not finite, as given or once moved to the sprite's grid point.
    case rectNotFinite
    /// A value is NaN or infinite. The text names it: `alpha`, `mode.desaturated.amount`, `mode.desaturated.dim`,
    /// `stack[2].layer.intensity`, `inserts[0].layer.intensity`, `canvas.width`, `canvas.height`, `mirrorAxis`,
    /// `stack[2].layer.pose.turned.degrees`, `inserts[0].layer.pose.turned.pivot.x`, `order.depth`, `grid.i`,
    /// `grid.j`, `grid.h`, `box.min.i` to `box.max.h`.
    case valueNotFinite(String)
    /// The stack declares this slot more than once.
    case duplicateSlot(String)
    /// An insert names a slot the stack does not declare.
    case unknownSlot(String)
    /// The canvas has a side that is not positive.
    case canvasNotPositive
    /// A layer's cell is not one of its sheet's: `column` outside `0..<count`, or a `count` below 1.
    case cellOutOfRange(column: Int, count: Int)
    /// A layer's sheet is `width` texels wide, which `count` columns do not divide.
    case sheetNotDivisible(width: Int, count: Int)
    /// A layer's sheet is a trimmed region: its columns are columns of a canvas the page does not hold.
    case sheetTrimmed
    /// A layer would be drawn with a corner at a position that is not finite: every value is finite, but the
    /// pivot, the canvas's scale and the mirror axis together put the corner past the largest `Float`. `layer`
    /// is its place among the layers the sprite draws, bottom first, inserts at their slots. A sprite without
    /// area has no corners and is not refused for them.
    case positionNotFinite(layer: Int)
    /// The sprite has the same order key as the sprite at this index of the frame, so nothing says which is
    /// drawn on top (E-SORT-2). The error names the later of the two.
    case duplicateOrder(of: Int)
    /// A layer's cell is not in one of its sheet's rows: `row` outside `0..<rows`, or `rows` below 1.
    case rowOutOfRange(row: Int, rows: Int)
    /// A layer's sheet is `height` texels high, which `rows` rows do not divide.
    case sheetRowsNotDivisible(height: Int, rows: Int)
    /// The sprite has a grid point and the frame no projection to place it with (E-GRID-3).
    case gridWithoutProjection
    /// The sprite's order key leaves its depth to the grid, and the sprite has no grid point or the frame no
    /// projection (E-GRID-5).
    case depthWithoutGrid
    /// The sprite is in screen space and has a grid point: the grid is the world's (E-CAM-4).
    case gridInScreenSpace
    /// The sprite has a sort box and no order key: a box places a sprite among the keyed ones (D14, E-SORT-3).
    case boxWithoutOrder
    /// The sprite has a sort box and no grid point, or the frame no projection: a box is in grid units (D14).
    case boxWithoutGrid
    /// The sprite's sort box has its minimum above its maximum along this axis: `i`, `j` or `h`.
    case boxInverted(axis: String)

    public var description: String {
        switch self {
        case .boxWithoutOrder: "it has a sort box and no order key"
        case .boxWithoutGrid: "it has a sort box, and no grid point or the frame no projection"
        case .boxInverted(let axis): "its sort box's minimum \(axis) is above its maximum"
        case .gridInScreenSpace: "it is in screen space and has a grid point"
        case .gridWithoutProjection: "it has a grid point and the frame has no projection"
        case .depthWithoutGrid: "its order key has no depth, and it has no grid point or the frame no projection"
        case .rectNotFinite: "its rectangle is not finite"
        case .valueNotFinite(let what): "its \(what) is not finite"
        case .duplicateSlot(let name): "slot '\(name)' is declared twice"
        case .unknownSlot(let name): "an insert names slot '\(name)', which the stack does not declare"
        case .canvasNotPositive: "its canvas has a side that is not positive"
        case .cellOutOfRange(let column, let count): "column \(column) is not one of a sheet of \(count)"
        case .sheetNotDivisible(let width, let count): "a sheet \(width) texels wide does not divide into \(count) columns"
        case .sheetTrimmed: "a sheet cannot be a trimmed region"
        case .positionNotFinite(let layer): "layer \(layer) is drawn at a position that is not finite"
        case .duplicateOrder(let other): "its order key is sprite \(other)'s"
        case .rowOutOfRange(let row, let rows): "row \(row) is not one of a sheet of \(rows)"
        case .sheetRowsNotDivisible(let height, let rows): "a sheet \(height) texels high does not divide into \(rows) rows"
        }
    }
}

/// Every way the engine refuses a request. The engine throws one of these and never crashes (E-HAR-4).
public enum EngineError: Error, Sendable, Equatable, CustomStringConvertible {
    /// No Metal device: a hosted runner, or a caller that passed `nil`.
    case noDevice
    /// A frame names a texture the renderer does not hold and the caller did not ask for a fallback.
    case missingTexture(TextureID)
    /// An asset's header contradicts itself or its payload.
    case malformedAssetHeader(width: Int, height: Int, byteCount: Int)
    /// A pixel format this path cannot produce or read back.
    case unsupportedFormat(PixelFormat)
    /// A render target smaller than 1 or larger than the device's texture limit on a side.
    case invalidTargetSize(width: Int, height: Int)
    /// The quad at this index of the frame has a rectangle that is not finite.
    case invalidQuad(index: Int)
    /// An opaque quad follows a blended one: the ground is drawn first, blended content after (E-PASS-3).
    case opaqueAfterBlended(index: Int)
    /// A texture larger on a side than this device's probed limit (E-API-3).
    case textureTooLarge(width: Int, height: Int, limit: Int)
    /// Metal refused an allocation or a command buffer. The text names what was asked for.
    case gpuFailure(String)
    /// A scene file that cannot be read, or a scene that cannot be written: `path` names the value
    /// (`views[0].frame.quads[3].rect.x`), or the byte where the text stops being JSON (`byte 17`).
    case invalidSceneFile(path: String, reason: String)
    /// A scene file of a version this build does not read (`SceneFile.supportedVersions`).
    case unsupportedSceneVersion(Int)
    /// A texture container that breaks the KTX2 subset of D6, with the field at fault.
    case malformedContainer(ContainerFault)
    /// A texture page wider or taller than `TextureContainer.maximumPageDimension` (D18, E-TEX-9).
    case texturePageTooLarge(width: Int, height: Int)
    /// A page larger than the whole texture budget, or one that does not fit beside textures that cannot be
    /// evicted (pending loads) (E-MEM-1). `budget` is the room the page was judged against: the texture budget
    /// less the bytes of the retained tile layers accounted in it, never below 0 (E-LAYER-5); without layers, the
    /// whole budget.
    case textureOverBudget(id: TextureID, bytes: Int, budget: Int)
    /// A frame names a region the texture does not have and the caller did not ask for a fallback.
    case missingRegion(TextureID, String)
    /// A texture descriptor the policy refuses (E-TEX-7, E-TEX-9). The text names the reason.
    case textureDescriptorRefused(String)
    /// A texture source that could not be read. The text names it.
    case unreadableAsset(String)
    /// A page encoding this device cannot sample (ASTC where the device lacks it), probed by creating a page.
    case unsupportedTextureEncoding(TextureEncoding)
    /// The sprite at this index of the frame cannot be drawn: a value that is not finite, or slots that do not
    /// resolve (E-BLEND-6).
    case invalidSprite(index: Int, SpriteFault)
    /// A frame captured with its id map holds more drawables than the map has ids for (24 bits).
    case idMapOverflow(drawables: Int, limit: Int)
    /// A grid projection that cannot exist, or a camera or padding handed to one that is not finite (E-GRID-1, -4).
    case invalidGrid(GridFault)
    /// A frame submitted on screen while `limit` frames are in flight: each holds one of the submitter's instance
    /// buffers until its command buffer completes, and none is free (E-API-4). The frame loop never submits past
    /// that number, so it is a caller of the submitter that sees this.
    case framesInFlight(limit: Int)
    /// The tile at this index of the frame cannot be drawn: no projection or one whose outline is not four
    /// vertices, a value that is not finite, a vertex past a `Float`, a trimmed fill (E-TILE-1..5), a level
    /// outside its range (E-ELEV-1). The index is the tile's in `FrameDescription.tiles`. Of several faulty
    /// tiles the one named is the first that is drawn: the lowest index in a frame on the ground, and the
    /// farthest, ties by the lower index, in a frame with a raised tile, whose tiles are drawn far to near.
    case invalidTile(index: Int, TileFault)
    /// A camera that cannot exist: a value that is not finite, or a scale nothing maps back through (E-CAM-1).
    case invalidCamera(CameraFault)
    /// An edit of a tile layer that is refused whole: a tile that breaks a rule of `Tile`, or one outside the
    /// layer's bounds (E-LAYER-2). Nothing of the edit is applied.
    case invalidLayerEdit(TileLayerFault)
    /// A tile of the layer at this place in `FrameDescription.tileLayers`, at this lattice point, cannot be
    /// drawn: the faults of `invalidTile`, for a tile that has no index in `FrameDescription.tiles`. Of several
    /// faulty tiles the first drawn is named, as for loose tiles; a layer on a frame without a usable projection
    /// names its first tile row by row.
    case invalidLayerTile(layer: Int, at: LatticePoint, TileFault)
    /// A tile of the layer at this place in `FrameDescription.overlayLayers`, at this lattice point, cannot be
    /// drawn: the faults of `invalidLayerTile`, for a tile of an overlay layer (E-LAYER-8). The ground is drawn
    /// first, so a faulty ground tile is named before any overlay tile; of several faulty overlay tiles the
    /// first drawn is named, and overlay layers on a frame without a usable projection name the first tile, row
    /// by row, of the first of them that holds one.
    case invalidOverlayTile(layer: Int, at: LatticePoint, TileFault)
    /// The bar at this index of `FrameDescription.bars` cannot be drawn: a value that is not finite, a grid
    /// anchor in a frame without a projection, or a rectangle the camera takes past a `Float` (E-SHAPE-1). Bars
    /// are checked as they are drawn, after every world sprite and before the screen sprites.
    case invalidBar(index: Int, BarFault)
    /// The frame's ground layers show more tiles than `RenderOptions.visibleTileLimit` (E-LAYER-7): refused
    /// before the plan reserves anything for them. `limit` is the ceiling as read (never below 0); `count` is the
    /// tiles counted when the walk stopped, the first one past the ceiling, so `limit + 1`: the walk counts no
    /// further, and a camera that keeps moving past the ceiling is one refusal.
    case tooManyVisibleTiles(count: Int, limit: Int)
    /// The same for the frame's overlay layers and `RenderOptions.visibleOverlayTileLimit` (E-LAYER-7, -8). The
    /// ground is gathered first, so a frame past both ceilings is refused with `tooManyVisibleTiles`.
    case tooManyVisibleOverlayTiles(count: Int, limit: Int)
    #if DEBUG
    /// The debug shape at this index of `FrameDescription.debugShapes` cannot be drawn (E-DBG-1, debug builds only):
    /// `reason` names a number that is not finite (`line.from.x`, `diamond.size.y`, `ellipse.minX`, `rect.maxY`,
    /// `width`), or is `position` for a corner the camera takes past a `Float`. Shapes are checked as they are
    /// drawn, after everything else the frame holds.
    case invalidDebugShape(index: Int, reason: String)
    #endif

    public var description: String {
        switch self {
        #if DEBUG
        case .invalidDebugShape(let index, let reason):
            reason == "position" ? "debug shape \(index) is drawn at a position that is not finite" : "debug shape \(index): its \(reason) is not finite"
        #endif
        case .tooManyVisibleTiles(let count, let limit):
            "the ground layers show at least \(count) tiles; the visible-tile limit is \(limit)"
        case .tooManyVisibleOverlayTiles(let count, let limit):
            "the overlay layers show at least \(count) tiles; the visible overlay-tile limit is \(limit)"
        case .invalidBar(let index, let fault):
            "bar \(index): \(fault)"
        case .invalidLayerEdit(let fault):
            "layer edit refused: \(fault)"
        case .invalidLayerTile(let layer, let at, let fault):
            "tile (\(at.i), \(at.j)) of layer \(layer): \(fault)"
        case .invalidOverlayTile(let layer, let at, let fault):
            "tile (\(at.i), \(at.j)) of overlay layer \(layer): \(fault)"
        case .invalidCamera(let fault):
            "invalid camera: \(fault)"
        case .invalidTile(let index, let fault):
            "tile \(index): \(fault)"
        case .framesInFlight(let limit):
            "\(limit) frames are in flight, which is every instance buffer the submitter has"
        case .invalidGrid(let fault):
            "invalid grid: \(fault)"
        case .idMapOverflow(let drawables, let limit):
            "\(drawables) drawables; an id map holds \(limit)"
        case .noDevice:
            "no Metal device"
        case .missingTexture(let id):
            "missing texture '\(id.name)'"
        case .malformedAssetHeader(let width, let height, let byteCount):
            "malformed asset header: \(width)x\(height) with \(byteCount) bytes"
        case .unsupportedFormat(let format):
            "unsupported format \(format)"
        case .invalidTargetSize(let width, let height):
            "invalid target size \(width)x\(height)"
        case .invalidQuad(let index):
            "quad \(index) has a rectangle that is not finite"
        case .opaqueAfterBlended(let index):
            "quad \(index) is opaque but follows a blended quad"
        case .textureTooLarge(let width, let height, let limit):
            "texture \(width)x\(height) exceeds this device's limit of \(limit)"
        case .gpuFailure(let what):
            "GPU failure: \(what)"
        case .invalidSceneFile(let path, let reason):
            "invalid scene file at \(path): \(reason)"
        case .unsupportedSceneVersion(let version):
            "unsupported scene file version \(version)"
        case .malformedContainer(let fault):
            "malformed texture container: \(fault)"
        case .texturePageTooLarge(let width, let height):
            "texture page \(width)x\(height) is larger than \(TextureContainer.maximumPageDimension) on a side"
        case .textureOverBudget(let id, let bytes, let budget):
            "texture '\(id.name)' needs \(bytes) bytes; the room for textures is \(budget)"
        case .missingRegion(let id, let name):
            "texture '\(id.name)' has no region '\(name)'"
        case .textureDescriptorRefused(let why):
            "texture descriptor refused: \(why)"
        case .unreadableAsset(let what):
            "unreadable asset: \(what)"
        case .unsupportedTextureEncoding(let encoding):
            "unsupported texture encoding \(encoding)"
        case .invalidSprite(let index, let fault):
            "sprite \(index): \(fault)"
        }
    }
}
