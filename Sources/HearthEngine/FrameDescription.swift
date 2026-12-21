/// The name a frame uses for a texture held by the renderer.
public struct TextureID: Sendable, Hashable, ExpressibleByStringLiteral {
    public let name: String

    public init(_ name: String) {
        self.name = name
    }

    public init(stringLiteral value: String) {
        self.name = value
    }
}

/// A rectangle in target pixels: origin at the top-left corner of the target, y down.
public struct PixelRect: Sendable, Hashable {
    public var x: Float
    public var y: Float
    public var width: Float
    public var height: Float

    public init(x: Float, y: Float, width: Float, height: Float) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// Whether its origin and its far corner are finite: the rule a sprite's rectangle is held to.
    var isFinite: Bool {
        x.isFinite && y.isFinite && (x + width).isFinite && (y + height).isFinite
    }
}

/// How a texture is filtered.
public enum Sampling: Sendable, Hashable, CaseIterable {
    /// Nearest texel, nearest level.
    case nearest
    /// Linear within a level and between levels (trilinear).
    case linear
}

/// An axis-aligned rectangle filled with a colour, a whole texture or a named region of one.
///
/// A colour is sRGB-encoded and premultiplied in linear light (`RGBA8.premultiplied()` makes one from a straight
/// colour); it is decoded into the scene, which is composited in linear light and encoded once by the final stage
/// (Decisions D1, provisional; `ColorPipeline`). An opaque quad therefore reads back the bytes it was given. A
/// texture leaves the sampling stage premultiplied linear as its flags say (`TexturePolicy.sampling`). A
/// pixel is covered when its centre lies inside the rectangle. A quad whose width or height is not positive covers
/// nothing. `blend` says how it meets what is under it (E-PASS-3).
public struct Quad: Sendable, Hashable {
    public enum Fill: Sendable, Hashable {
        case color(RGBA8)
        /// The whole texture, stretched over the rectangle with nearest sampling.
        case texture(TextureID)
        /// The named region of a texture, stretched over the rectangle. The level of detail follows the scale and
        /// stops at the deepest level the region is aligned to; sampling never reaches a texel outside the
        /// region (E-TEX-3). A trimmed region draws into the part of the rectangle its trim describes, so the
        /// rectangle is the cell's full canvas (E-TEX-4).
        case region(TextureID, String, Sampling)
    }

    /// How a quad is written. Opaque quads come first in a frame (the ground), blended ones after.
    public enum Blend: Sendable, Hashable, CaseIterable {
        /// Blending off: the quad's values replace what is there. The default.
        case opaque
        /// Premultiplied source over: `source + destination * (1 - source alpha)`.
        case premultipliedOver
    }

    public var rect: PixelRect
    public var fill: Fill
    public var blend: Blend
    /// The consumer's id and where the quad can be hit, its canvas being its rectangle's size (D17, E-PICK-7).
    /// `nil` is a quad no pick query returns.
    public var hit: Hit?

    public init(rect: PixelRect, fill: Fill, blend: Blend = .opaque) {
        self.rect = rect
        self.fill = fill
        self.blend = blend
    }

    public init(x: Float, y: Float, width: Float, height: Float, color: RGBA8, blend: Blend = .opaque) {
        self.init(rect: PixelRect(x: x, y: y, width: width, height: height), fill: .color(color), blend: blend)
    }

    public init(x: Float, y: Float, width: Float, height: Float, texture: TextureID, blend: Blend = .opaque) {
        self.init(rect: PixelRect(x: x, y: y, width: width, height: height), fill: .texture(texture), blend: blend)
    }

    public init(
        x: Float, y: Float, width: Float, height: Float, texture: TextureID, region: String, sampling: Sampling = .linear,
        blend: Blend = .opaque
    ) {
        self.init(
            rect: PixelRect(x: x, y: y, width: width, height: height), fill: .region(texture, region, sampling),
            blend: blend)
    }
}

/// A point on a sprite's canvas: canvas pixels from the top-left corner, y down (E-XF-1).
public struct CanvasPoint: Sendable, Hashable {
    public var x: Float
    public var y: Float

    public init(x: Float, y: Float) {
        self.x = x
        self.y = y
    }
}

/// The size of a sprite's canvas in canvas pixels: the units its pivots and its mirror axis are given in.
public struct CanvasSize: Sendable, Hashable {
    public var width: Float
    public var height: Float

    public init(width: Float, height: Float) {
        self.width = width
        self.height = height
    }
}

/// One layer of a sprite: a fill over the sprite's rectangle.
///
/// Every layer meets what is under it through the one premultiplied blend state (`one`, `oneMinusSourceAlpha`,
/// E-BLEND-2). What differs is what the layer outputs: a surface its premultiplied colour and coverage, a glow its
/// light with alpha 0, which under that state is pure addition.
public struct SpriteLayer: Sendable, Hashable {
    public enum Kind: Sendable, Hashable, CaseIterable {
        /// Outputs (rgb, a): covers what is under it by its alpha.
        case surface
        /// Outputs (light, 0): added to what is under it. The order among glows does not matter.
        case glow
    }

    /// Where a layer is in its motion: a moving part is a layer whose pose changes with time. The engine holds
    /// no time; `PartMotion.pose(at:pivot:)` gives the pose of a spin, a sway or a flipbook at one.
    public enum Pose: Sendable, Hashable {
        /// The layer as it is.
        case rest
        /// Turned by `degrees`, counter-clockwise on screen, about `pivot` on the sprite's canvas (E-XF-1, -2).
        /// The turn happens on the canvas, which is then scaled into the sprite's rectangle: with one scale on
        /// both axes a part keeps its silhouette at every angle (E-XF-8). Values that are not finite are refused.
        case turned(degrees: Float, pivot: CanvasPoint)
        /// One cell of a fill that is a sheet of `count` equal columns and `rows` equal rows, drawn over the whole
        /// rectangle: a flipbook's frame, never rotated (E-XF-4), and with rows a character sheet's frame and
        /// facing (E-RIG-1). `column` is in `0..<count` and `row` in `0..<rows`; a strip has one row. Sampling
        /// stays inside the cell. A colour has no cells and draws as it is.
        case cell(column: Int, count: Int, row: Int = 0, rows: Int = 1)
    }

    public var fill: Quad.Fill
    public var kind: Kind
    /// How much of the layer there is: 0 is the layer absent, 1 the layer, a half its linear half (E-BLEND-3).
    /// Clamped to `0...1`; a value that is not finite is refused (`SpriteFault.valueNotFinite`).
    public var intensity: Float
    public var pose: Pose

    public init(fill: Quad.Fill, kind: Kind = .surface, intensity: Float = 1, pose: Pose = .rest) {
        self.fill = fill
        self.kind = kind
        self.intensity = intensity
        self.pose = pose
    }
}

/// A stack of layers over one rectangle, drawn bottom to top in declared order (E-BLEND-1).
///
/// `rect` is the canvas every layer shares: a trimmed region draws into the part of it its trim describes, as in a
/// `Quad`. A `.slot` in the stack is a named place between two declared layers; `inserts` puts extra layers
/// there (E-BLEND-6). A slot nothing is inserted into draws nothing, so a sprite with a slot and one without render
/// the same bytes.
///
/// `tint`, `alpha` and `mode` apply to every layer of this instance. Colours follow the engine's one convention
/// (sRGB-encoded, premultiplied in linear light), and everything is computed in linear light: a layer's output
/// is first what its kind says, then what `mode` makes of it, then multiplied on all four channels by the tint,
/// `alpha` and the layer's `intensity`.
public struct Sprite: Sendable, Hashable {
    public enum Element: Sendable, Hashable {
        case layer(SpriteLayer)
        /// A named place for inserted layers. A name appears once in a stack.
        case slot(String)
    }

    /// An extra layer for a named slot. Several inserts into one slot draw in the order given.
    public struct Insert: Sendable, Hashable {
        public var slot: String
        public var layer: SpriteLayer

        public init(slot: String, layer: SpriteLayer) {
            self.slot = slot
            self.layer = layer
        }
    }

    /// What the instance does to the colour of its layers (E-BLEND-7). Coverage is never changed.
    public enum FillMode: Sendable, Hashable {
        /// The layers as they are.
        case plain
        /// Every surface layer's colour replaced by this one, its alpha kept: output `colour * layer alpha`, so
        /// an opaque colour keeps the sprite's alpha exactly. A glow has no coverage and draws nothing.
        case silhouette(RGBA8)
        /// `amount` moves each layer's colour toward its luminance in linear light (Rec. 709 weights): 0 is the
        /// colour, 1 the luminance. `dim` then scales the light by `1 - dim` and keeps alpha. Both are clamped
        /// to `0...1`; a value that is not finite is refused.
        case desaturated(amount: Float, dim: Float)
    }

    public var rect: PixelRect
    /// Layers and slots, bottom first.
    public var stack: [Element]
    public var inserts: [Insert]
    /// Multiplies every layer; `.white` is the identity (E-BLEND-5). A placement ghost, something shown where
    /// it is not yet, is its sprite with a tint and an `alpha` and nothing else changed (E-SHAPE-4): it keeps
    /// its `order`, `grid` and `box`, so it is sorted where the thing itself will stand.
    public var tint: RGBA8
    /// The instance's opacity, clamped to `0...1`: 0 draws nothing. A value that is not finite is refused.
    ///
    /// The fade is per layer, not of the composited stack: every layer is multiplied by `alpha` and then blended,
    /// so a half-faded sprite of several layers shows its lower layers through its upper ones. Fading the stack
    /// as one image needs an offscreen composite, which this type does not do.
    public var alpha: Float
    public var mode: FillMode
    /// The canvas `rect` shows, in canvas pixels: what a pivot and `mirrorAxis` are measured in. `nil` is the
    /// rectangle's own size, one canvas pixel per target pixel. Both sides are finite and positive, or the sprite
    /// is refused (`SpriteFault.valueNotFinite`, `.canvasNotPositive`).
    public var canvas: CanvasSize?
    /// Mirrors the instance about the vertical line at this canvas x, the anchor's (E-XF-6): what is `d` canvas
    /// pixels left of the line is drawn `d` right of it, so the line stays where it is and the sprite leaves its
    /// rectangle unless the line is the canvas's middle. It applies to every layer after its pose: a glow flips
    /// with its surface, and a part that turns counter-clockwise turns clockwise. `nil` is not mirrored. An axis
    /// (or a pivot) so far out that a corner lands past the largest `Float` is refused
    /// (`SpriteFault.positionNotFinite`).
    public var mirrorAxis: Float?
    /// Where the sprite is drawn among the others (E-SORT-1). `nil` is the order given: sprites without a key
    /// are drawn first, in the order they appear in the frame, and the keyed ones after them, by the key alone.
    /// A sprite's layers stay together whatever its place.
    public var order: SpriteOrder?
    /// Where on the frame's grid the sprite stands (E-GRID-3). `nil` is a sprite placed in world points: `rect`
    /// is where it is drawn. With a grid point `rect` is relative to it: the sprite is drawn at
    /// `projection.placed(rect, at: grid)`, its rectangle moved by where the frame's projection puts the point,
    /// so `rect.x` and `rect.y` say where the sprite's canvas sits against its foot. A grid point in a frame
    /// without a projection is refused (`SpriteFault.gridWithoutProjection`).
    public var grid: GridPoint?
    /// The space the sprite takes up on the grid, relative to `grid` as `rect` is, for the box sort (D14,
    /// E-SORT-3). `nil` is a sprite ordered by its key alone. Within its band a boxed sprite is drawn after
    /// every boxed sprite whose box its own is in front of, whatever the keys say; the key orders the rest. A
    /// box needs a key (`SpriteFault.boxWithoutOrder`), a grid point and a frame projection (`.boxWithoutGrid`).
    public var box: SortBox?
    /// Which space `rect` is in under the frame's camera (E-CAM-4). `.world`, the default, goes through the
    /// camera. `.screen` ignores its scale and translation: `rect` is view points from the view's top-left
    /// corner, scaled by the display alone, and the sprite is drawn after every world sprite, the screen sprites
    /// among themselves in the order the world's are. A tint or a vignette over the scene is such a sprite. In a
    /// frame without a camera both spaces are target pixels and only the order differs. A screen sprite has no
    /// grid point (`SpriteFault.gridInScreenSpace`).
    public var space: Space
    /// The consumer's id and where the sprite can be hit, in canvas pixels, following its placement, mirror and
    /// the camera (D17, E-PICK-6, -7). `nil` is a sprite no pick query returns. A layer's turn does not move it:
    /// the shape is the sprite's.
    public var hit: Hit?

    /// The space a sprite's rectangle is in.
    public enum Space: Sendable, Hashable, CaseIterable {
        /// World units, through the frame's camera.
        case world
        /// View points, whatever the camera's zoom and pan.
        case screen
    }

    public init(
        rect: PixelRect, stack: [Element], inserts: [Insert] = [], tint: RGBA8 = .white, alpha: Float = 1,
        mode: FillMode = .plain, canvas: CanvasSize? = nil, mirrorAxis: Float? = nil, order: SpriteOrder? = nil,
        grid: GridPoint? = nil, box: SortBox? = nil, space: Space = .world, hit: Hit? = nil
    ) {
        self.hit = hit
        self.space = space
        self.box = box
        self.rect = rect
        self.stack = stack
        self.inserts = inserts
        self.tint = tint
        self.alpha = alpha
        self.mode = mode
        self.canvas = canvas
        self.mirrorAxis = mirrorAxis
        self.order = order
        self.grid = grid
    }

    /// A sprite of layers only, bottom first.
    public init(
        rect: PixelRect, layers: [SpriteLayer], tint: RGBA8 = .white, alpha: Float = 1, mode: FillMode = .plain,
        canvas: CanvasSize? = nil, mirrorAxis: Float? = nil, order: SpriteOrder? = nil, grid: GridPoint? = nil,
        box: SortBox? = nil, space: Space = .world, hit: Hit? = nil
    ) {
        self.init(
            rect: rect, stack: layers.map { .layer($0) }, tint: tint, alpha: alpha, mode: mode, canvas: canvas,
            mirrorAxis: mirrorAxis, order: order, grid: grid, box: box, space: space, hit: hit)
    }

    /// Calls `body` with the three numbers of the grid point, named as a fault and a scene file's path name
    /// them; nothing for a sprite placed in world points. It allocates nothing.
    func eachGridValue<Failure: Error>(_ body: (String, Double) throws(Failure) -> Void) throws(Failure) {
        guard let grid else { return }
        try body("grid.i", grid.i)
        try body("grid.j", grid.j)
        try body("grid.h", grid.h)
    }

    /// Calls `body` with the six numbers of the sort box, `min` then `max`, each `i`, `j`, `h`, named as a fault
    /// and a scene file's path name them; nothing for a sprite without a box. It allocates nothing.
    func eachBoxValue<Failure: Error>(_ body: (String, Double) throws(Failure) -> Void) throws(Failure) {
        guard let box else { return }
        try body("box.min.i", box.min.i)
        try body("box.min.j", box.min.j)
        try body("box.min.h", box.min.h)
        try body("box.max.i", box.max.i)
        try body("box.max.j", box.max.j)
        try body("box.max.h", box.max.h)
    }

    /// The sort box and the grid point it stands on, `nil` for a sprite without a box: the rules on a box that
    /// the sprite alone decides. Throws `valueNotFinite` for a number of the box or of the grid point,
    /// `boxInverted` for a minimum above its maximum, `boxWithoutOrder` for a sprite without a key and
    /// `boxWithoutGrid` for one without a grid point. Whether the frame has a projection is the sort's to ask.
    func checkedBox() throws(SpriteFault) -> (box: SortBox, grid: GridPoint)? {
        guard let box else { return nil }
        try eachBoxValue { (name, value) throws(SpriteFault) in
            guard value.isFinite else { throw .valueNotFinite(name) }
        }
        guard box.min.i <= box.max.i else { throw .boxInverted(axis: "i") }
        guard box.min.j <= box.max.j else { throw .boxInverted(axis: "j") }
        guard box.min.h <= box.max.h else { throw .boxInverted(axis: "h") }
        guard order != nil else { throw .boxWithoutOrder }
        guard let grid else { throw .boxWithoutGrid }
        try eachGridValue { (name, value) throws(SpriteFault) in
            guard value.isFinite else { throw .valueNotFinite(name) }
        }
        return (box, grid)
    }

    /// Calls `body` with every layer this sprite draws, bottom first: the declared ones with every insert at its
    /// slot. The one walk of a sprite's layers: it builds nothing, so a frame costs no array per sprite
    /// (E-BATCH-6). An insert whose slot the stack does not declare is not visited; `checkSlots` refuses it.
    func eachLayer<Failure: Error>(_ body: (SpriteLayer) throws(Failure) -> Void) throws(Failure) {
        for element in stack {
            switch element {
            case .layer(let layer):
                try body(layer)
            case .slot(let name):
                for insert in inserts where insert.slot == name {
                    try body(insert.layer)
                }
            }
        }
    }

    /// The rules on slots: throws for a slot declared twice, then for the first insert whose slot the stack does
    /// not declare. Builds no set: a sprite has a handful of slots.
    func checkSlots() throws(SpriteFault) {
        for (index, element) in stack.enumerated() {
            guard case .slot(let name) = element else { continue }
            for case .slot(let earlier) in stack[..<index] where earlier == name {
                throw .duplicateSlot(name)
            }
        }
        for insert in inserts {
            let declared = stack.contains { element in
                if case .slot(let name) = element { name == insert.slot } else { false }
            }
            guard declared else { throw .unknownSlot(insert.slot) }
        }
    }

    /// The layers this sprite draws, bottom first, as a list: `eachLayer` after `checkSlots`. Pure. For a scene
    /// file and the tests; a frame walks the layers in place.
    func resolvedLayers() throws(SpriteFault) -> [SpriteLayer] {
        try checkSlots()
        var layers = [SpriteLayer]()
        layers.reserveCapacity(stack.count + inserts.count)
        eachLayer { layers.append($0) }
        return layers
    }

    /// A place in a sprite that holds a value clamped to `0...1`. A plain value: its name is a `String` built only
    /// when asked for, which the frame path does only to throw.
    enum UnitValue: Sendable, Hashable {
        case alpha
        case desaturatedAmount
        case desaturatedDim
        /// The intensity of the layer at this index of `stack`.
        case layerIntensity(Int)
        /// The intensity of the layer of the insert at this index of `inserts`.
        case insertIntensity(Int)

        /// The name a fault and a scene file's path give the value.
        var name: String {
            switch self {
            case .alpha: "alpha"
            case .desaturatedAmount: "mode.desaturated.amount"
            case .desaturatedDim: "mode.desaturated.dim"
            case .layerIntensity(let index): "stack[\(index)].layer.intensity"
            case .insertIntensity(let index): "inserts[\(index)].layer.intensity"
            }
        }
    }

    /// Calls `body` with every value of this sprite that is clamped to `0...1` and must be finite: alpha, the
    /// mode's, the stack's layers, the inserts'. The one list of them; it allocates nothing.
    func eachUnitValue<Failure: Error>(_ body: (UnitValue, Float) throws(Failure) -> Void) throws(Failure) {
        try body(.alpha, alpha)
        if case .desaturated(let amount, let dim) = mode {
            try body(.desaturatedAmount, amount)
            try body(.desaturatedDim, dim)
        }
        for (index, element) in stack.enumerated() {
            if case .layer(let layer) = element { try body(.layerIntensity(index), layer.intensity) }
        }
        for (index, insert) in inserts.enumerated() {
            try body(.insertIntensity(index), insert.layer.intensity)
        }
    }

    /// `eachUnitValue` as a list with every name built: for a scene file's validation, not for a frame.
    var unitValues: [(name: String, value: Float)] {
        var values = [(name: String, value: Float)]()
        eachUnitValue { place, value in values.append((name: place.name, value: value)) }
        return values
    }

    /// A number of a turned pose.
    enum PoseValue: String, Sendable, Hashable {
        case degrees = "degrees"
        case pivotX = "pivot.x"
        case pivotY = "pivot.y"
    }

    /// A place in a sprite that holds a number of where it is drawn: finite, never clamped. Like `UnitValue`, a
    /// plain value whose name is built only when asked for.
    enum PlacementValue: Sendable, Hashable {
        case canvasWidth
        case canvasHeight
        case mirrorAxis
        case orderDepth
        /// A number of the pose of the layer at this index of `stack`.
        case layerPose(Int, PoseValue)
        /// A number of the pose of the layer of the insert at this index of `inserts`.
        case insertPose(Int, PoseValue)

        /// The name a fault and a scene file's path give the value.
        var name: String {
            switch self {
            case .canvasWidth: "canvas.width"
            case .canvasHeight: "canvas.height"
            case .mirrorAxis: "mirrorAxis"
            case .orderDepth: "order.depth"
            case .layerPose(let index, let value): "stack[\(index)].layer.pose.turned.\(value.rawValue)"
            case .insertPose(let index, let value): "inserts[\(index)].layer.pose.turned.\(value.rawValue)"
            }
        }
    }

    /// Calls `body` with every number of this sprite's placement that must be finite: the canvas, the mirror axis
    /// and each turned layer's angle and pivot, the stack's and then the inserts'. A resting layer and a cell
    /// hold none. The one list of them; it allocates nothing.
    func eachPlacementValue<Failure: Error>(_ body: (PlacementValue, Float) throws(Failure) -> Void) throws(Failure) {
        if let canvas {
            try body(.canvasWidth, canvas.width)
            try body(.canvasHeight, canvas.height)
        }
        if let mirrorAxis {
            try body(.mirrorAxis, mirrorAxis)
        }
        if let depth = order?.depth {
            try body(.orderDepth, depth)
        }
        for (index, element) in stack.enumerated() {
            if case .layer(let layer) = element, case .turned(let degrees, let pivot) = layer.pose {
                try body(.layerPose(index, .degrees), degrees)
                try body(.layerPose(index, .pivotX), pivot.x)
                try body(.layerPose(index, .pivotY), pivot.y)
            }
        }
        for (index, insert) in inserts.enumerated() {
            if case .turned(let degrees, let pivot) = insert.layer.pose {
                try body(.insertPose(index, .degrees), degrees)
                try body(.insertPose(index, .pivotX), pivot.x)
                try body(.insertPose(index, .pivotY), pivot.y)
            }
        }
    }

    /// `eachPlacementValue` as a list with every name built: for a scene file's validation, not for a frame.
    var placementValues: [(name: String, value: Float)] {
        var values = [(name: String, value: Float)]()
        eachPlacementValue { place, value in values.append((name: place.name, value: value)) }
        return values
    }

    /// The layers to draw as a list, after `check`.
    func checkedLayers() throws(SpriteFault) -> [SpriteLayer] {
        try check()
        return try resolvedLayers()
    }

    /// Every rule on the description: a finite rectangle, finite values, a canvas with an area, a sort box with a
    /// key and a grid point (`checkedBox`), slots that resolve, cells inside their sheet. A sprite that passes
    /// costs no name and no allocation: a name is built only for the value that is refused.
    func check() throws(SpriteFault) {
        guard rect.isFinite else { throw .rectNotFinite }
        try eachUnitValue { (place, value) throws(SpriteFault) in
            guard value.isFinite else { throw .valueNotFinite(place.name) }
        }
        try eachPlacementValue { (place, value) throws(SpriteFault) in
            guard value.isFinite else { throw .valueNotFinite(place.name) }
        }
        try eachGridValue { (name, value) throws(SpriteFault) in
            guard value.isFinite else { throw .valueNotFinite(name) }
        }
        // The grid is the world's: a sprite in view points stands on no tile.
        guard space == .world || grid == nil else { throw .gridInScreenSpace }
        _ = try checkedBox()
        if let canvas {
            guard canvas.width > 0, canvas.height > 0 else { throw .canvasNotPositive }
        }
        try checkSlots()
        try eachLayer { (layer) throws(SpriteFault) in
            if case .cell(let column, let count, let row, let rows) = layer.pose {
                guard column >= 0, column < count else { throw .cellOutOfRange(column: column, count: count) }
                guard row >= 0, row < rows else { throw .rowOutOfRange(row: row, rows: rows) }
            }
        }
    }

    /// A finite value from outside, clamped to `0...1`.
    static func unit(_ value: Float) -> Float {
        min(max(value, 0), 1)
    }
}

/// Everything one frame draws: an immutable value with no closures and no GPU objects (invariant 2), so it can
/// cross threads and be serialised (E-API-2). Quads are drawn in order: every opaque quad before every blended one
/// (E-PASS-3); a later opaque quad overwrites an earlier one. Sprites are drawn after every quad, in order, each
/// one's layers bottom first. Tiles are the ground under all of it: every tile's ground is drawn before the first
/// quad, and the tiles' crossfade targets and overlays after the last opaque quad, before anything else blended.
/// Overlay layers (`overlayLayers`, E-LAYER-9) follow those, in list order, still before every blended quad. Once a
/// ground tile is raised the ground also records how near what it shows is, and what the tiles and the overlay
/// layers blend shows only where its own top is not behind a nearer tile (E-ELEV-4).
/// Bars (`bars`, E-SHAPE-3) are drawn after the sprites in world space and before those in screen space.
public struct FrameDescription: Sendable, Hashable {
    public var clearColor: RGBA8
    public var quads: [Quad]
    public var sprites: [Sprite]
    /// Bars over the world (E-SHAPE-1..3): each anchored in the world and sized in view points, drawn in the
    /// order of this list after every sprite in world space and before every sprite in screen space. An empty
    /// list takes no step of any of this (E-SHAPE-5).
    public var bars: [Bar]
    /// The grid the frame's tiles lie on and its sprites may stand on (D12): what gives a tile its outline,
    /// places a sprite with a `grid` point and gives a key without a depth its depth. `nil` is a frame in world
    /// points only, which reaches no grid code (E-GRID-6).
    public var projection: GridProjection?
    /// The ground, tile by tile, on the frame's projection (E-TILE-1). A later tile on the same lattice point
    /// overwrites an earlier one. A frame without tiles takes no step of the tile path. Once a tile is raised
    /// (`Tile.level`) the tiles are drawn far to near instead of in the order given, ties in that order (E-ELEV-2),
    /// and are checked as they are drawn: of several faulty tiles the first drawn is named. Raised tiles hide
    /// tiles and what tiles blend (E-ELEV-4): quads and sprites are drawn after every tile, in front of a raised
    /// tile or behind it.
    public var tiles: [Tile]
    /// Retained tile layers (D16, E-LAYER-1..7), each a version of a `TileLayer` pinned for this frame: an edit
    /// made after the description was built cannot change it. A layer's tiles lie on the frame's projection and
    /// are drawn as the same tiles in `tiles` would be, through the same corner function and shading; only those
    /// whose box, raised by the layer's highest level, meets the target are walked (culling, E-LAYER-4). The
    /// grounds are drawn layer by layer in the order of this list and then the loose tiles; once any of them is
    /// raised (a layer that holds a raised tile anywhere, or a raised loose tile) every ground of the frame is
    /// drawn in one far to near order instead, by depth and then in that order, as the same tiles all loose
    /// would be (E-LAYER-1, E-ELEV-4). Of two grounds on one lattice point the later in that order is drawn last
    /// and covers the other, whatever their levels, as a later loose tile does (what the covered one blends still
    /// shows where its own top would lie nearer than the later ground). What they blend follows the last
    /// opaque quad in the same order (E-PASS-3). An empty list, or empty layers, take no step of any of this.
    public var tileLayers: [TileLayer.Snapshot]
    /// Tile layers drawn over the ground instead of as it (E-LAYER-8..10): a placement grid, a highlight, a dim.
    /// Each is a pinned version of a `TileLayer` like those of `tileLayers`, culled the same way. A tile of an
    /// overlay layer has no ground: its `fill` is blended over what the frame drew before, premultiplied source
    /// over, on the tile's own outline at its level, so a `.color` fill is a colour and an alpha per tile. Its
    /// crossfade target and its `overlay` follow it, `dim` and `desaturate` shade all three, and its `cliff` art
    /// is not drawn. The layers are drawn in the order of this list, each one's tiles as walked (far to near
    /// once the layer holds a raised tile), after every ground, every opaque quad and what the ground's tiles
    /// blend, and before every blended quad and every sprite (E-PASS-3). The ground pass is the one a frame
    /// without overlays has, draw for draw. `Picking.tile(at:)` answers for the ground and knows no overlay. An
    /// empty list, or empty layers, take no step of any of this.
    public var overlayLayers: [TileLayer.Snapshot]
    /// Where the world is on screen (E-CAM-1). `nil` is a frame in target pixels: nothing of it goes through a
    /// camera. With one, the frame's tiles, quads and sprites are in world units and are drawn at
    /// `(translation + world * scale) * pixelsPerPoint`; a sprite in `Sprite.Space.screen` is in view points.
    /// The frame draws the camera it is given: a camera at rest is written as `camera.settled()`, and nothing
    /// is rounded for one in motion (E-CAM-5).
    public var camera: Camera?
    #if DEBUG
    /// Debug drawing over everything (E-DBG-1, HE-12), in debug builds only: lines, outlined diamonds, ellipses and
    /// rectangles, drawn in list order as the frame's last draws, after the screen sprites and the bars, so an
    /// overlay is never hidden. `DebugShapes.wireframe(of:boxes:hits:width:)` writes the sort boxes and hit shapes
    /// of a frame as such shapes (E-DBG-2). Picking knows none of them, and a scene file holds none: a frame with
    /// one is refused by `SceneFile.encoded()`. An empty list takes no step of any of this.
    public var debugShapes: [DebugShape] = []
    #endif

    public init(
        clearColor: RGBA8 = .clear, quads: [Quad] = [], sprites: [Sprite] = [], bars: [Bar] = [],
        projection: GridProjection? = nil, tiles: [Tile] = [], tileLayers: [TileLayer.Snapshot] = [],
        overlayLayers: [TileLayer.Snapshot] = [], camera: Camera? = nil
    ) {
        self.bars = bars
        self.overlayLayers = overlayLayers
        self.camera = camera
        self.clearColor = clearColor
        self.quads = quads
        self.sprites = sprites
        self.projection = projection
        self.tiles = tiles
        self.tileLayers = tileLayers
    }
}

/// The offscreen texture a frame is rendered into.
public struct RenderTarget: Sendable, Hashable {
    public var width: Int
    public var height: Int
    public var format: PixelFormat

    public init(width: Int, height: Int, format: PixelFormat = .rgba8Unorm) {
        self.width = width
        self.height = height
        self.format = format
    }
}

/// What the caller asks for beyond the frame itself.
public struct RenderOptions: Sendable, Hashable {
    public enum MissingTexture: Sendable, Hashable {
        /// Throw `EngineError.missingTexture`. The default: a fallback is drawn only when the caller asks (E-HAR-4).
        case throwError
        /// Draw the quad in `RenderOptions.fallbackColor` instead.
        case fallback
    }

    /// The colour of a quad whose texture is missing, when the caller asked for the fallback.
    public static let fallbackColor = RGBA8.magenta

    /// What a quad shows while its texture is known but not resident: pending, evicted, purged or failed (E-TEX-5).
    public enum NonResident: Sendable, Hashable {
        /// The quad draws nothing. The default.
        case drawNothing
        /// The quad is filled with this colour.
        case placeholder(RGBA8)
    }

    /// Switches for negative controls. The defaults are the product.
    struct Controls: Sendable, Hashable {
        /// Clamp sampling to the region (E-TEX-3). Off only in that test's control.
        var regionClamp = true
        /// Encode the scene at the final stage (E-COL-1). Off only in the colour tests' controls, where the
        /// scene's linear values are written as they are.
        var outputEncode = true
        /// The most pages one draw binds, clamped to `1...FramePlan.textureSetCapacity` (D15). Lowered by the
        /// split tests, and by the device sweep that fixes the capacity (D-BATCH-1).
        var batchTextures = FramePlan.textureSetCapacity
        /// The most instances one draw holds. 1 is one draw per quad or layer: the reference the batched frame
        /// is held to (E-BATCH-4, -5).
        var instancesPerDraw = Int.max
        /// Each instance selects its page by its slot index (E-BATCH-4). Off only in that test's control, where
        /// every instance reads the first page of its batch.
        var slotIndex = true
        /// A sprite's id and part decide between equal depths (E-SORT-2). Off only in that test's control, where
        /// tied sprites keep the order they were submitted in.
        var orderTieBreak = true
        /// A sprite's sort box orders it among the boxed sprites of its band (E-SORT-3, D14). Off only in that
        /// test's control, where boxes are checked and ignored and the key alone orders the sprites.
        var boxSort = true
        /// A sprite with a grid point is drawn where the projection puts it (E-GRID-3). Off only in that test's
        /// control, where its rectangle is taken as world points.
        var gridPlacement = true
        /// A tile's vertices are its lattice point plus the outline's, through the one transform, so neighbours
        /// share them bit for bit (E-TILE-2, D7). Off only in the controls of the tile tests, where each tile
        /// snaps its own anchor and its own edges to whole pixels, as a tile map of rectangles does.
        var sharedTileVertices = true
        /// A retained layer walks only the tiles whose padded box meets the target (E-LAYER-4). Off only in that
        /// test's reference, the draw-everything frame, where every tile of every layer is walked.
        var layerCulling = true
        /// Culling raises a layer's tile boxes by the layer's highest level along `k` (E-LAYER-4). Off only in
        /// that test's control, where raised tops whose ground is off the target are dropped.
        var layerElevationPadding = true
        /// A layer tile's lattice point is its chunk's origin plus its cell (E-LAYER-1). Off only in that test's
        /// control, where every chunk's tiles are placed as the first chunk's.
        var chunkOrigin = true
        /// Under a camera a vertex is mapped in `Double` and narrowed once (E-LAYER-6). Off only in that test's
        /// control, where the world point is narrowed first and the camera's map is done in `Float`.
        var cameraInDouble = true
        /// A frame whose ground is ordered far to near plans depth: the ground writes it and what the tiles
        /// blend is tested against it (E-ELEV-4, E-PASS-3). Off only in that test's control and its references,
        /// where the frame plans no depth and every blended tile layer paints over the ground, as before HE-147.
        var tileDepth = true
        /// Once a ground tile is raised the layers' tiles and the loose ones are one far to near order (E-LAYER-1,
        /// E-ELEV-4). Off only in E-ELEV-4's control, where each group is ordered in itself and drawn in turn.
        var groundOrderAcrossGroups = true
        /// On a frame that plans depth a sprite with a grid point is tested at the depth of its model's point
        /// along each view ray, so a nearer raised tile hides it (E-ELEV-5). Off only in that test's control,
        /// where every sprite is at the nearest depth and painted over the terrace, as before HE-155.
        var spriteDepth = true
        /// In a capture, draw `i` writes the id of draw `i + idShift` (E-RPT-8). Not 0 only in the control of
        /// "the id map names the drawable the image shows": every id stays in the legend, on the wrong pixels.
        var idShift = 0
        /// Added to every id a capture writes (E-RPT-8). Not 0 only in the control of "every id in the map has
        /// a report entry".
        var idOffset: UInt32 = 0
        #if DEBUG
        /// A debug shape in world space goes through the frame's camera (E-DBG-1). Off only in that test's control,
        /// where its points are taken as target pixels.
        var debugShapeCamera = true
        #endif
    }

    /// The default of `visibleTileLimit`: four times the proposed visible-tile budget of 4,000 (D10, E-LAYER-7).
    public static let defaultVisibleTileLimit = 16_000
    /// The default of `visibleOverlayTileLimit`: four times E-LAYER-7's 8,000 overlay instances, two overlay layers
    /// at full coverage at the budget's minimum zoom.
    public static let defaultVisibleOverlayTileLimit = 32_000

    /// Applies to unknown textures and unknown regions.
    public var missingTexture: MissingTexture
    public var nonResident: NonResident
    /// The most visible tiles a frame's ground layers (`FrameDescription.tileLayers`, all of them together) may
    /// show. A frame past it is refused with `EngineError.tooManyVisibleTiles` before the plan reserves anything
    /// for its tiles (E-LAYER-7): a crash guard for a camera far below the minimum zoom, not a budget, which is
    /// the host's (`GridProjection.minimumScale`). Loose tiles are not counted. Negative reads 0; `Int.max` turns
    /// the ceiling off.
    public var visibleTileLimit: Int
    /// The same ceiling for the overlay layers (`FrameDescription.overlayLayers`, all of them together), counted
    /// apart from the ground as E-LAYER-7 counts them, and refused with `EngineError.tooManyVisibleOverlayTiles`.
    public var visibleOverlayTileLimit: Int
    var controls = Controls()

    public init(
        missingTexture: MissingTexture = .throwError, nonResident: NonResident = .drawNothing,
        visibleTileLimit: Int = RenderOptions.defaultVisibleTileLimit,
        visibleOverlayTileLimit: Int = RenderOptions.defaultVisibleOverlayTileLimit
    ) {
        self.missingTexture = missingTexture
        self.nonResident = nonResident
        self.visibleTileLimit = visibleTileLimit
        self.visibleOverlayTileLimit = visibleOverlayTileLimit
    }

    /// The ceiling of the ground's walk, or with `overlay` of the overlay layers' walk, as the plan reads it:
    /// never below 0.
    func visibleLimit(overlay: Bool) -> Int {
        max(0, overlay ? visibleOverlayTileLimit : visibleTileLimit)
    }
}
