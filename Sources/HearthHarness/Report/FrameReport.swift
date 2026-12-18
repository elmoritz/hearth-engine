import Foundation
import HearthEngine

/// The frame report of D22: what a frame is meant to draw (`intended`, which needs no GPU) and what it drew
/// (`observed`, measured from the id map and the image). Published as `hearth.frame-report` version 4
/// (`ReportSchema`, `docs/schema/frame-report.md`).
///
/// A report holds no date, commit, host name or path: it is a function of a scene and a time, so two runs give
/// the same bytes (E-RPT-2). It is evidence a test reads, never something a person approves.
public struct FrameReport: Sendable, Equatable {
    public static let format = "hearth.frame-report"
    /// The version this build writes. Version 2 (HE-22) adds a drawable's grid point, `null` in version 1, and
    /// lets an order key's depth be `null`: the grid's. Version 3 (HE-24) fills a sprite's `sortBox`, `null` in
    /// versions 1 and 2. Version 4 (HE-146) adds the tiles of retained and overlay layers (`layer:` and
    /// `overlay:` ids) with each layer's counts, a drawable's `hit` and `space`, the frame's `camera` and the
    /// source `live`.
    public static let version = 4
    /// The versions this build reads. A report of version 1 reads as it did: no drawable on the grid; one of
    /// version 2 has no sort box; one of version 3 no camera, no hit, every drawable in the world and no layer.
    public static let supportedVersions: ClosedRange<Int> = 1...4

    public enum Source: String, Sendable, Equatable, CaseIterable {
        /// A scene of `HarnessScene.catalogue()`, evaluated at `time`.
        case catalogue
        /// A view of a scene file: rendered as written, with no time.
        case file
        /// A frame a running renderer presented (version 4, reserved for #89; nothing in this build writes it).
        case live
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
        /// The frame's camera (version 4, HE-146); nil for a frame in target pixels.
        public var camera: Camera?

        public init(
            name: String, view: String, source: Source, time: Double?, target: RenderTarget, sha256: String, camera: Camera? = nil
        ) {
            self.name = name
            self.view = view
            self.source = source
            self.time = time
            self.target = target
            self.sha256 = sha256
            self.camera = camera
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
        return Scene(
            name: name, view: view, source: source, time: time, target: target, sha256: ReferenceView.sha256(bytes),
            camera: frame.camera)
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

    /// The consumer's hit of a quad or a sprite as the report holds it (version 4, HE-146): its id, its shape and
    /// its mask's size. A mask's bits are the asset's and are not in the report.
    public struct Hit: Sendable, Equatable {
        public struct MaskSize: Sendable, Equatable {
            public var width: Int
            public var height: Int

            public init(width: Int, height: Int) {
                self.width = width
                self.height = height
            }
        }

        public var id: PickID
        public var shape: HitShape
        public var mask: MaskSize?

        public init(id: PickID, shape: HitShape, mask: MaskSize? = nil) {
            self.id = id
            self.shape = shape
            self.mask = mask
        }

        /// The report's account of `hit`.
        public init(_ hit: HearthEngine.Hit) {
            self.init(id: hit.id, shape: hit.shape, mask: hit.mask.map { MaskSize(width: $0.width, height: $0.height) })
        }
    }

    /// A layer of the frame's `tileLayers` or `overlayLayers` and what the engine's culling made of it (version 4,
    /// HE-146): the tiles its snapshot holds and how many of them were walked and listed as drawables. With layer
    /// culling off every tile is listed.
    public struct LayerCulling: Sendable, Equatable {
        public var tiles: Int
        public var listed: Int

        /// The tiles the engine did not walk.
        public var culled: Int { tiles - listed }

        public init(tiles: Int, listed: Int) {
            self.tiles = tiles
            self.listed = listed
        }
    }

    public struct Drawable: Sendable, Equatable {
        /// `tile:<index>`, `quad:<index>`, `sprite:<index>` or `bar:<index>` (HE-15): its place in the
        /// description, stable under a change of draw order; for a tile of a retained or an overlay layer
        /// (version 4, HE-146) `layer:<n>:<i>,<j>` or `overlay:<n>:<i>,<j>`, its layer's place in the frame's list
        /// and its lattice point.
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
        /// The consumer's hit (version 4, HE-146); nil for a drawable without one, a tile of any kind and a bar.
        public var hit: Hit?
        /// The sprite's space (version 4, HE-146); `.world` for every other drawable.
        public var space: Sprite.Space

        public var culled: Bool { culledReason != nil }

        public init(
            id: String, mapId: Int, order: SpriteOrder?, rect: PixelRect, canvas: CanvasSize?, mirrorAxis: Float?,
            tint: RGBA8, alpha: Float, mode: Sprite.FillMode, bounds: Bounds?, culledReason: CulledReason?, layers: [Layer],
            grid: GridPoint? = nil, sortBox: SortBox? = nil, hit: Hit? = nil, space: Sprite.Space = .world
        ) {
            self.grid = grid
            self.sortBox = sortBox
            self.hit = hit
            self.space = space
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
    /// One entry per place in the frame's `tileLayers` and one per place in its `overlayLayers` (version 4,
    /// HE-146); empty in a report of an earlier version.
    public var tileLayers: [LayerCulling]
    public var overlayLayers: [LayerCulling]

    /// The draw calls the scene costs, the final stage not counted: one per batch.
    public var sceneDraws: Int { batches.count }

    public init(drawables: [Drawable], batches: [Batch], tileLayers: [LayerCulling] = [], overlayLayers: [LayerCulling] = []) {
        self.drawables = drawables
        self.batches = batches
        self.tileLayers = tileLayers
        self.overlayLayers = overlayLayers
    }

    /// The intended half of a frame drawn into a target of this size. Every drawable of the list is named: a tile
    /// of a retained or an overlay layer by its layer's place and its lattice point (HE-146), since it has no
    /// place in the description of its own.
    package init(_ list: DrawList, target: RenderTarget) {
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
            let bounds = Bounds(of: layers.compactMap { $0.draw?.quad }.flatMap { $0 })
            drawables.append(Drawable(
                id: ReportID(drawable.source).text, mapId: place + 1, order: drawable.order, rect: drawable.rect,
                canvas: drawable.canvas, mirrorAxis: drawable.mirrorAxis, tint: drawable.tint, alpha: drawable.alpha,
                mode: drawable.mode, bounds: bounds, culledReason: Self.culled(rect: drawable.rect, bounds: bounds, target: target),
                layers: layers, grid: drawable.grid, sortBox: drawable.box, hit: drawable.hit.map(Hit.init), space: drawable.space))
        }
        self.drawables = drawables
        tileLayers = list.tileLayers.map { LayerCulling(tiles: $0.tiles, listed: $0.listed) }
        overlayLayers = list.overlayLayers.map { LayerCulling(tiles: $0.tiles, listed: $0.listed) }
        batches = list.batches.map { batch in
            Batch(
                first: batch.draws.lowerBound, count: batch.draws.count, blend: batch.blend, textured: batch.textured,
                textures: batch.textures.map(\.name))
        }
    }

    /// Why a drawable of this rectangle and these bounds leaves nothing on the target, or nil when it may: what the
    /// description and the geometry say, for every drawable. The engine culls the tiles of layers it does not walk
    /// (HE-25), and those are not drawables: `tileLayers` and `overlayLayers` count them. A listed layer tile was
    /// walked, so only the geometry can say it leaves nothing; loose content is not culled by the engine.
    public static func culled(rect: PixelRect, bounds: Bounds?, target: RenderTarget) -> CulledReason? {
        guard rect.width > 0, rect.height > 0 else { return .noArea }
        guard let bounds else { return .nothingDrawn }
        let off = bounds.maxX <= 0 || bounds.maxY <= 0 || bounds.minX >= Float(target.width) || bounds.minY >= Float(target.height)
        return off ? .offTarget : nil
    }
}
