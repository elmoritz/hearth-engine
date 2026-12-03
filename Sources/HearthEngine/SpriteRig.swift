/// A layered character: sheets of one grid drawn back to front, every one showing the same cell (E-RIG-1).
///
/// A rig is a way to write a `Sprite`, not another thing the engine draws: `sprite` is the whole of it. Every
/// layer's sheet is read as `columns` by `rows` cells, and all of them show cell (`column`, `row`): the column is
/// the animation's frame, the row the facing. That they agree is true by construction, since the rig holds one
/// column and one row. Swapping a layer's sheet (another mouth, another hat) changes that layer's fill and nothing
/// else, so the frame carries on (E-RIG-2). The sheets may differ in size; each must divide into the grid.
///
/// What applies to a sprite applies to the whole rig: `mirrorAxis` flips every layer about one line of the canvas
/// (E-RIG-3), `tint`, `alpha` and `mode` reach every layer, and `order` places the rig among the other sprites
/// with its layers together. The engine sets no limit on the number of layers.
public struct SpriteRig: Sendable, Hashable {
    /// One sheet of a rig.
    public struct Layer: Sendable, Hashable {
        /// The sheet: a texture or a region of one, of the rig's grid.
        public var sheet: Quad.Fill
        public var kind: SpriteLayer.Kind
        /// How much of this layer there is, clamped to `0...1`: the layer's own fade, apart from the rig's.
        public var alpha: Float

        public init(sheet: Quad.Fill, kind: SpriteLayer.Kind = .surface, alpha: Float = 1) {
            self.sheet = sheet
            self.kind = kind
            self.alpha = alpha
        }
    }

    public var rect: PixelRect
    /// The grid every sheet is read as.
    public var columns: Int
    public var rows: Int
    /// The frame of the animation, in `0..<columns`: `PartMotion.frames(count:period:).column(at:)` gives one.
    public var column: Int
    /// The facing, in `0..<rows`.
    public var row: Int
    /// The sheets, back to front.
    public var layers: [Layer]
    public var canvas: CanvasSize?
    public var mirrorAxis: Float?
    public var tint: RGBA8
    public var alpha: Float
    public var mode: Sprite.FillMode
    public var order: SpriteOrder?

    public init(
        rect: PixelRect, columns: Int, rows: Int = 1, column: Int = 0, row: Int = 0, layers: [Layer],
        canvas: CanvasSize? = nil, mirrorAxis: Float? = nil, tint: RGBA8 = .white, alpha: Float = 1,
        mode: Sprite.FillMode = .plain, order: SpriteOrder? = nil
    ) {
        self.rect = rect
        self.columns = columns
        self.rows = rows
        self.column = column
        self.row = row
        self.layers = layers
        self.canvas = canvas
        self.mirrorAxis = mirrorAxis
        self.tint = tint
        self.alpha = alpha
        self.mode = mode
        self.order = order
    }

    /// The rig as the frame holds it: one sprite, a layer per sheet, each in the rig's cell. A cell outside the
    /// grid and a sheet the grid does not divide are refused when the frame is drawn, as for any sprite.
    public var sprite: Sprite {
        let pose = SpriteLayer.Pose.cell(column: column, count: columns, row: row, rows: rows)
        return Sprite(
            rect: rect,
            layers: layers.map { SpriteLayer(fill: $0.sheet, kind: $0.kind, intensity: $0.alpha, pose: pose) },
            tint: tint, alpha: alpha, mode: mode, canvas: canvas, mirrorAxis: mirrorAxis, order: order)
    }
}
