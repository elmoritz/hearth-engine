import Foundation
import HearthEngine

/// The frame report of D22: what a frame is meant to draw (`intended`, which needs no GPU) and what it drew
/// (`observed`, measured from the id map and the image). Published as `hearth.frame-report` version 3
/// (`ReportSchema`, `docs/schema/frame-report.md`).
///
/// A report holds no date, commit, host name or path: it is a function of a scene and a time, so two runs give
/// the same bytes (E-RPT-2). It is evidence a test reads, never something a person approves.
public struct FrameReport: Sendable, Equatable {
    public static let format = "hearth.frame-report"
    /// The version this build writes. Version 2 (HE-22) adds a drawable's grid point, `null` in version 1, and
    /// lets an order key's depth be `null`: the grid's. Version 3 (HE-24) fills a sprite's `sortBox`, `null` in
    /// versions 1 and 2.
    public static let version = 3
    /// The versions this build reads. A report of version 1 reads as it did: no drawable on the grid; one of
    /// version 2 has no sort box.
    public static let supportedVersions: ClosedRange<Int> = 1...3

    public enum Source: String, Sendable, Equatable, CaseIterable {
        /// A scene of `HarnessScene.catalogue()`, evaluated at `time`.
        case catalogue
        /// A view of a scene file: rendered as written, with no time.
        case file
    }

    /// Which frame the report is of.
    public struct Scene: Sendable, Equatable {
        public var name: String
        public var view: String
        public var source: Source
        /// The time the scene was evaluated at; nil for a scene file, which holds one frame.
        public var time: Double?
        public var target: RenderTarget
        /// SHA-256 of the frame as a scene file of one view, canonically encoded: the same on any machine.
        public var sha256: String

        public init(name: String, view: String, source: Source, time: Double?, target: RenderTarget, sha256: String) {
            self.name = name
            self.view = view
            self.source = source
            self.time = time
            self.target = target
            self.sha256 = sha256
        }
    }

    public var scene: Scene
    public var intended: IntendedReport
    /// Nil where there was no device.
    public var observed: ObservedReport?

    public init(scene: Scene, intended: IntendedReport, observed: ObservedReport? = nil) {
        self.scene = scene
        self.intended = intended
        self.observed = observed
    }

    /// The scene entry of `frame`: its hash is that of the frame as a scene file of one view.
    public static func scene(
        name: String, view: String, source: Source, time: Double?, target: RenderTarget, frame: FrameDescription
    ) throws(HarnessError) -> Scene {
        let file = SceneFile(view: SceneView(name: view, target: target, frame: frame))
        let bytes = try HarnessError.engine { () throws(EngineError) in try file.encoded() }
        return Scene(name: name, view: view, source: source, time: time, target: target, sha256: ReferenceView.sha256(bytes))
    }
}

/// The intended half: one entry per drawable in draw order, and the batches that draw them. It is the engine's
/// draw list (`DrawList`) with each drawable named and bounded, so it is the same on any device and on none
/// (E-RPT-3).
public struct IntendedReport: Sendable, Equatable {
    public struct Point: Sendable, Equatable {
        public var x: Float
        public var y: Float

        public init(x: Float, y: Float) {
            self.x = x
            self.y = y
        }
    }

    /// An axis-aligned box in target pixels.
    public struct Bounds: Sendable, Equatable {
        public var minX: Float
        public var minY: Float
        public var maxX: Float
        public var maxY: Float

        public init(minX: Float, minY: Float, maxX: Float, maxY: Float) {
            self.minX = minX
            self.minY = minY
            self.maxX = maxX
            self.maxY = maxY
        }

        /// The smallest box holding every point; nil for none.
        public init?(of points: [Point]) {
            guard let first = points.first else { return nil }
            self.init(minX: first.x, minY: first.y, maxX: first.x, maxY: first.y)
            for point in points.dropFirst() {
                minX = min(minX, point.x)
                minY = min(minY, point.y)
                maxX = max(maxX, point.x)
                maxY = max(maxY, point.y)
            }
        }
    }

    /// The rectangle of a page a draw samples, in texels, and the page's size.
    public struct Texture: Sendable, Equatable {
        public var name: String
        public var x: Int
        public var y: Int
        public var width: Int
        public var height: Int
        public var pageWidth: Int
        public var pageHeight: Int

        public init(name: String, x: Int, y: Int, width: Int, height: Int, pageWidth: Int, pageHeight: Int) {
            self.name = name
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.pageWidth = pageWidth
            self.pageHeight = pageHeight
        }
    }

    public struct Draw: Sendable, Equatable {
        /// The draw's place in the frame's draw order.
        public var index: Int
        /// The index of its batch in `batches`.
        public var batch: Int
        /// The four corners that are rasterised: top-left, top-right, bottom-left, bottom-right.
        public var quad: [Point]
        /// What it samples; nil for a colour.
        public var texture: Texture?
        /// Its colour when it samples nothing: the fill's, or the substitute's.
        public var color: RGBA8?
        public var blend: Quad.Blend

        public init(index: Int, batch: Int, quad: [Point], texture: Texture?, color: RGBA8?, blend: Quad.Blend) {
            self.index = index
            self.batch = batch
            self.quad = quad
            self.texture = texture
            self.color = color
            self.blend = blend
        }
    }

    /// Why a layer left no draw.
    public enum Reason: String, Sendable, Equatable, CaseIterable {
        case noArea
        case faded
        case glowUnderSilhouette
        case notResident
    }

    /// What was drawn in place of a texture.
    public enum Substitute: String, Sendable, Equatable, CaseIterable {
        case placeholder
        case fallback
    }

    /// One layer as the description holds it (its pose is its animation state) and what became of it: drawn,
    /// with its draw, or absent, with the reason.
    public struct Layer: Sendable, Equatable {
        public var kind: SpriteLayer.Kind
        public var intensity: Float
        public var fill: Quad.Fill
        public var pose: SpriteLayer.Pose
        public var reason: Reason?
        public var substitute: Substitute?
        public var draw: Draw?

        public init(
            kind: SpriteLayer.Kind, intensity: Float, fill: Quad.Fill, pose: SpriteLayer.Pose, reason: Reason?,
            substitute: Substitute?, draw: Draw?
        ) {
            self.kind = kind
            self.intensity = intensity
            self.fill = fill
            self.pose = pose
            self.reason = reason
            self.substitute = substitute
            self.draw = draw
        }
    }

    /// Why a drawable leaves nothing on the target.
    public enum CulledReason: String, Sendable, Equatable, CaseIterable {
        /// Its rectangle has no area.
        case noArea
        /// None of its layers is drawn.
        case nothingDrawn
        /// Its bounds lie outside the target.
        case offTarget
    }

    public struct Drawable: Sendable, Equatable {
        /// `tile:<index>`, `quad:<index>`, `sprite:<index>` or `bar:<index>` (HE-15): its place in the
        /// description, stable under a change of draw order.
        public var id: String
        /// Its id in the id map: its place in draw order plus 1.
        public var mapId: Int
        public var order: SpriteOrder?
        public var rect: PixelRect
        public var canvas: CanvasSize?
        public var mirrorAxis: Float?
        public var tint: RGBA8
        public var alpha: Float
        public var mode: Sprite.FillMode
        /// The box of its draws' corners; nil without a draw.
        public var bounds: Bounds?
        public var culledReason: CulledReason?
        public var layers: [Layer]
        /// Where the sprite stands on the frame's grid; nil for a quad and for a sprite placed in world points.
        /// With a grid point `rect` is relative to it, as the description holds it; `bounds` and every draw's
        /// quad are where it is drawn. A tile's is its lattice point at the height of its level (0 on the
        /// ground), and its `rect` the box of the tile outline relative to the lattice point.
        public var grid: GridPoint?
        /// The sprite's sort box as the description holds it, relative to `grid` as `rect` is (version 3, HE-24);
        /// nil for a sprite without one, a quad and a tile.
        public var sortBox: SortBox?

        public var culled: Bool { culledReason != nil }

        public init(
            id: String, mapId: Int, order: SpriteOrder?, rect: PixelRect, canvas: CanvasSize?, mirrorAxis: Float?,
            tint: RGBA8, alpha: Float, mode: Sprite.FillMode, bounds: Bounds?, culledReason: CulledReason?, layers: [Layer],
            grid: GridPoint? = nil, sortBox: SortBox? = nil
        ) {
            self.grid = grid
            self.sortBox = sortBox
            self.id = id
            self.mapId = mapId
            self.order = order
            self.rect = rect
            self.canvas = canvas
            self.mirrorAxis = mirrorAxis
            self.tint = tint
            self.alpha = alpha
            self.mode = mode
            self.bounds = bounds
            self.culledReason = culledReason
            self.layers = layers
        }

        /// The corners of every draw of this drawable, layer by layer.
        public var quads: [[Point]] { layers.compactMap { $0.draw?.quad } }
    }

    public struct Batch: Sendable, Equatable {
        /// Its first draw and how many it holds.
        public var first: Int
        public var count: Int
        public var blend: Quad.Blend
        /// Whether it uses the textured stage.
        public var textured: Bool
        /// Its pages in the order first used.
        public var textures: [String]

        public init(first: Int, count: Int, blend: Quad.Blend, textured: Bool, textures: [String]) {
            self.first = first
            self.count = count
            self.blend = blend
            self.textured = textured
            self.textures = textures
        }
    }

    public var drawables: [Drawable]
    public var batches: [Batch]

    /// The draw calls the scene costs, the final stage not counted: one per batch.
    public var sceneDraws: Int { batches.count }

    public init(drawables: [Drawable], batches: [Batch]) {
        self.drawables = drawables
        self.batches = batches
    }

    /// The intended half of a frame drawn into a target of this size. Throws `layersNotDescribed` for a list with
    /// a visible tile of a retained layer, the ground's or an overlay's (HE-42): a drawable is named by its place
    /// in the description, which such a tile has none of, until a later version of the report says layer tiles
    /// (HE-25).
    package init(_ list: DrawList, target: RenderTarget) throws(EngineError) {
        var drawables = [Drawable]()
        for (place, drawable) in list.drawables.enumerated() {
            let layers = drawable.layers.map { layer -> Layer in
                var reason: Reason?
                var substitute: Substitute?
                var draw: Draw?
                switch layer.outcome {
                case .absent(let why):
                    reason = Reason(rawValue: why.rawValue)
                case .drawn(let index, let replaced):
                    let drawn = list.draws[index]
                    substitute = replaced.flatMap { Substitute(rawValue: $0.rawValue) }
                    draw = Draw(
                        index: index, batch: drawn.batch, quad: drawn.corners.map { Point(x: $0.x, y: $0.y) },
                        texture: drawn.shown.map {
                            Texture(
                                name: $0.texture.name, x: $0.x, y: $0.y, width: $0.width, height: $0.height,
                                pageWidth: $0.pageWidth, pageHeight: $0.pageHeight)
                        },
                        color: drawn.color, blend: drawn.blend)
                }
                return Layer(
                    kind: layer.kind, intensity: layer.intensity, fill: layer.fill, pose: layer.pose, reason: reason,
                    substitute: substitute, draw: draw)
            }
            let id: String
            switch drawable.source {
            case .quad(let index): id = "quad:\(index)"
            case .sprite(let index): id = "sprite:\(index)"
            case .tile(let index): id = "tile:\(index)"
            case .bar(let index): id = "bar:\(index)"
            case .layerTile, .overlayTile: throw .layersNotDescribed
            }
            let bounds = Bounds(of: layers.compactMap { $0.draw?.quad }.flatMap { $0 })
            drawables.append(Drawable(
                id: id, mapId: place + 1, order: drawable.order, rect: drawable.rect, canvas: drawable.canvas,
                mirrorAxis: drawable.mirrorAxis, tint: drawable.tint, alpha: drawable.alpha, mode: drawable.mode,
                bounds: bounds, culledReason: Self.culled(rect: drawable.rect, bounds: bounds, target: target), layers: layers,
                grid: drawable.grid, sortBox: drawable.box))
        }
        self.drawables = drawables
        batches = list.batches.map { batch in
            Batch(
                first: batch.draws.lowerBound, count: batch.draws.count, blend: batch.blend, textured: batch.textured,
                textures: batch.textures.map(\.name))
        }
    }

    /// Why a drawable of this rectangle and these bounds leaves nothing on the target, or nil when it may. The
    /// engine culls nothing yet (#25): this is what the description and the geometry say.
    public static func culled(rect: PixelRect, bounds: Bounds?, target: RenderTarget) -> CulledReason? {
        guard rect.width > 0, rect.height > 0 else { return .noArea }
        guard let bounds else { return .nothingDrawn }
        let off = bounds.maxX <= 0 || bounds.maxY <= 0 || bounds.minX >= Float(target.width) || bounds.minY >= Float(target.height)
        return off ? .offTarget : nil
    }
}
