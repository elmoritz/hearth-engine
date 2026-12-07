import Foundation

/// One rendering of a scene: a frame description and the target it is drawn into. The target travels with the
/// frame because a replay needs its size and format to give the same pixels (D18).
public struct SceneView: Sendable, Hashable {
    /// Unique among a scene's views and not empty: the harness and the viewer pick a view by it.
    public var name: String
    public var target: RenderTarget
    public var frame: FrameDescription

    public init(name: String, target: RenderTarget, frame: FrameDescription) {
        self.name = name
        self.target = target
        self.frame = frame
    }
}

/// A tile layer of a scene. Versions 1 and 2 of the format name their layers and hold nothing else: the list is
/// there so that more than one layer is not a format break (D24); the layer's contents (D16) arrive as a later
/// version.
public struct SceneTileLayer: Sendable, Hashable {
    /// Unique among a scene's layers and not empty.
    public var name: String

    public init(name: String) {
        self.name = name
    }
}

/// A scene file: the serialised frame description of D18, in a stable, versioned and deterministic format, so a
/// frame built anywhere (a Simulator test, a device, a bug report) replays on the Mac reference path.
///
/// The bytes are UTF-8 JSON with one fixed spelling (E-SER-3): keys sorted at every level, two-space indent, a
/// container that is empty or holds only scalars on one line, `Float` values as their shortest round-trip decimal
/// (`64`, `0.5`). Encode, decode, encode is byte-identical (E-SER-1). Reading accepts any layout and key order but
/// nothing the format does not define. Textures are named, never embedded.
///
/// Encoding and decoding check the same rules, so whatever encodes decodes: names not empty and unique among the
/// views and among the layers, target sides in `1...PixelImage.maximumDimension`, every quad's rectangle and every
/// number of a sprite finite (JSON has no NaN or infinity). Anything else a frame holds is written as it is (a
/// value outside `0...1`, a sprite's slots whether they resolve or not), so a replay meets the renderer's own
/// clamp or refusal.
///
/// Names and texture names are `String`s, so equality, and the uniqueness of names, is Unicode canonical
/// equivalence: `"\u{E9}"` and `"e\u{301}"` are one name. The bytes follow the scalars, so two scenes that are `==`
/// can still encode differently; one value always encodes to the same bytes (E-SER-3).
public struct SceneFile: Sendable, Hashable {
    /// The `format` member of every scene file.
    public static let format = "hearth-scene"
    /// The version this build writes. Version 2 adds region fills (`Quad.Fill.region`) to version 1, which reads
    /// as HE-21 wrote it; version 3 adds a frame's sprites (`FrameDescription.sprites`, HE-4) to version 2;
    /// version 4 adds a sprite's `canvas` and `mirrorAxis` and a layer's `pose` (HE-5) to version 3, whose sprites
    /// read as they did: no canvas, not mirrored, every layer at rest; version 5 adds a sprite's `order` and a
    /// cell's `row` and `rows` (HE-6) to version 4, whose sprites read as they did: no order key, cells of one row;
    /// version 6 adds a frame's `projection` and a sprite's `grid` point (HE-22) and lets an order's `depth` be
    /// `null`, the projection's depth of the grid point. A frame of version 5 has no projection, its sprites no
    /// grid point, and every order key a depth; version 7 adds a frame's `tiles` (`FrameDescription.tiles`, HE-7)
    /// to version 6, whose frames read as they did: no tile; version 8 adds a frame's `camera`
    /// (`FrameDescription.camera`, HE-8) and a sprite's `space` to version 7, whose frames read as they did: no
    /// camera, every sprite in the world; version 9 adds a tile's `level` and `cliff` (HE-23) to version 8, whose
    /// tiles read as they did: on the ground, without a cliff; version 10 adds a sprite's sort `box` (HE-24) to
    /// version 9, whose sprites read as they did: without a box.
    public static let version = 10
    /// The versions this build reads (E-SER-2). Each has a fixture in the tests that must keep decoding.
    /// Colour bytes are read as written in every version and mean what an `RGBA8` means today: a file written
    /// before HE-3 is not converted on read (Decisions D18 amendment, E-SER-4).
    public static let supportedVersions: ClosedRange<Int> = 1...version

    public var layers: [SceneTileLayer]
    public var views: [SceneView]

    public init(layers: [SceneTileLayer] = [], views: [SceneView] = []) {
        self.layers = layers
        self.views = views
    }

    /// A scene of one view and no layers.
    public init(view: SceneView) {
        self.init(views: [view])
    }

    /// Decodes a scene file. Throws `unsupportedSceneVersion` for a version outside `supportedVersions`, and
    /// `invalidSceneFile` for anything else that is not a scene file of its version.
    public init(data: Data) throws(EngineError) {
        self = try SceneFileCodec.decode([UInt8](data))
    }

    /// The canonical bytes of this scene. Throws `invalidSceneFile` for a scene the format cannot hold.
    public func encoded() throws(EngineError) -> Data {
        try validate()
        return Data(SceneFileCodec.encode(self).written())
    }

    /// The view called `name`, if there is one.
    public func view(named name: String) -> SceneView? {
        views.first { $0.name == name }
    }

    /// The rules both directions check.
    func validate() throws(EngineError) {
        try Self.checkNames(layers.map(\.name), list: "layers")
        try Self.checkNames(views.map(\.name), list: "views")
        let sides = 1...PixelImage.maximumDimension
        for (viewIndex, view) in views.enumerated() {
            let path = "views[\(viewIndex)]"
            guard sides.contains(view.target.width) else {
                throw .invalidSceneFile(path: "\(path).target.width", reason: "\(view.target.width) is outside \(sides)")
            }
            guard sides.contains(view.target.height) else {
                throw .invalidSceneFile(path: "\(path).target.height", reason: "\(view.target.height) is outside \(sides)")
            }
            for (quadIndex, quad) in view.frame.quads.enumerated() {
                let rect = quad.rect
                for (field, value) in [("x", rect.x), ("y", rect.y), ("width", rect.width), ("height", rect.height)]
                where !value.isFinite {
                    throw .invalidSceneFile(path: "\(path).frame.quads[\(quadIndex)].rect.\(field)", reason: "not a finite number")
                }
            }
            // A sprite's slots are written as they are (a replay meets the renderer's refusal); its numbers must
            // be ones JSON can hold.
            for (spriteIndex, sprite) in view.frame.sprites.enumerated() {
                let rect = sprite.rect
                let values = [("rect.x", rect.x), ("rect.y", rect.y), ("rect.width", rect.width), ("rect.height", rect.height)]
                    + sprite.unitValues.map { ($0.name, $0.value) } + sprite.placementValues.map { ($0.name, $0.value) }
                for (field, value) in values where !value.isFinite {
                    throw .invalidSceneFile(path: "\(path).frame.sprites[\(spriteIndex)].\(field)", reason: "not a finite number")
                }
                try sprite.eachGridValue { (field, value) throws(EngineError) in
                    guard value.isFinite else {
                        throw .invalidSceneFile(path: "\(path).frame.sprites[\(spriteIndex)].\(field)", reason: "not a finite number")
                    }
                }
                try sprite.eachBoxValue { (field, value) throws(EngineError) in
                    guard value.isFinite else {
                        throw .invalidSceneFile(path: "\(path).frame.sprites[\(spriteIndex)].\(field)", reason: "not a finite number")
                    }
                }
            }
            for (tileIndex, tile) in view.frame.tiles.enumerated() {
                try tile.eachValue { (field, value) throws(EngineError) in
                    guard value.isFinite else {
                        throw .invalidSceneFile(path: "\(path).frame.tiles[\(tileIndex)].\(field)", reason: "not a finite number")
                    }
                }
            }
            // A retained layer's content is a later version's (D16): refused, never dropped.
            guard view.frame.tileLayers.isEmpty else {
                throw .invalidSceneFile(
                    path: "\(path).frame.tileLayers",
                    reason: "retained tile layers are not written by version \(SceneFile.version); draw their tiles as frame.tiles")
            }
            guard view.frame.overlayLayers.isEmpty else {
                throw .invalidSceneFile(
                    path: "\(path).frame.overlayLayers",
                    reason: "overlay tile layers are not written by version \(SceneFile.version)")
            }
            // Bars (E-SHAPE-1) are a later version's: refused, never dropped.
            guard view.frame.bars.isEmpty else {
                throw .invalidSceneFile(path: "\(path).frame.bars", reason: "bars are not written by version \(SceneFile.version)")
            }
            // A consumer's id and hit shape (D17) are a later version's too: refused, never dropped.
            let hit = "a hit is not written by version \(SceneFile.version)"
            if let quad = view.frame.quads.firstIndex(where: { $0.hit != nil }) {
                throw .invalidSceneFile(path: "\(path).frame.quads[\(quad)].hit", reason: hit)
            }
            if let sprite = view.frame.sprites.firstIndex(where: { $0.hit != nil }) {
                throw .invalidSceneFile(path: "\(path).frame.sprites[\(sprite)].hit", reason: hit)
            }
        }
    }

    private static func checkNames(_ names: [String], list: String) throws(EngineError) {
        var seen = Set<String>()
        for (index, name) in names.enumerated() {
            guard !name.isEmpty else { throw .invalidSceneFile(path: "\(list)[\(index)].name", reason: "empty") }
            guard seen.insert(name).inserted else {
                throw .invalidSceneFile(path: "\(list)[\(index)].name", reason: "duplicate name \"\(name)\"")
            }
        }
    }
}

extension PixelFormat {
    /// The spelling in a scene file.
    var sceneName: String {
        switch self {
        case .rgba8Unorm: "rgba8Unorm"
        case .bgra8Unorm: "bgra8Unorm"
        case .rgba16Float: "rgba16Float"
        }
    }
}

extension Sampling {
    /// The spelling in a scene file.
    var sceneName: String {
        switch self {
        case .nearest: "nearest"
        case .linear: "linear"
        }
    }
}

extension Quad.Blend {
    /// The spelling in a scene file.
    var sceneName: String {
        switch self {
        case .opaque: "opaque"
        case .premultipliedOver: "premultipliedOver"
        }
    }
}

extension Sprite.Space {
    /// The spelling in a scene file.
    var sceneName: String {
        switch self {
        case .world: "world"
        case .screen: "screen"
        }
    }
}

extension SpriteLayer.Kind {
    /// The spelling in a scene file.
    var sceneName: String {
        switch self {
        case .surface: "surface"
        case .glow: "glow"
        }
    }
}

/// The mapping between `SceneFile` and its JSON, by version.
enum SceneFileCodec {
    static func encode(_ scene: SceneFile) -> SceneJSON {
        .object([
            "format": .string(SceneFile.format),
            "version": .int(SceneFile.version),
            "layers": .array(scene.layers.map { .object(["name": .string($0.name)]) }),
            "views": .array(scene.views.map(encode)),
        ])
    }

    private static func encode(_ view: SceneView) -> SceneJSON {
        .object([
            "name": .string(view.name),
            "target": .object([
                "format": .string(view.target.format.sceneName),
                "width": .int(view.target.width),
                "height": .int(view.target.height),
            ]),
            "frame": .object([
                "camera": view.frame.camera.map(encode) ?? .null,
                "clearColor": encode(view.frame.clearColor),
                "projection": view.frame.projection.map(encode) ?? .null,
                "quads": .array(view.frame.quads.map(encode)),
                "sprites": .array(view.frame.sprites.map(encode)),
                "tiles": .array(view.frame.tiles.map(encode)),
            ]),
        ])
    }

    /// A camera: its scale, its translation as `[x, y]` and the display's pixels per point. `Double`s, written
    /// whole and never narrowed.
    static func encode(_ camera: Camera) -> SceneJSON {
        .object([
            "pixelsPerPoint": .double(camera.pixelsPerPoint), "scale": .double(camera.scale),
            "translation": .array([.double(camera.translation.x), .double(camera.translation.y)]),
        ])
    }

    /// A tile: its lattice point as `[i, j]`, its fills spelled as a quad's, and `null` for the crossfade, the
    /// overlay or the cliff it does not have. Its level is written as it is, in the engine's range or not.
    private static func encode(_ tile: Tile) -> SceneJSON {
        let crossfade: SceneJSON =
            if let fade = tile.crossfade {
                .object(["progress": .float(fade.progress), "to": encode(fade.to)])
            } else {
                .null
            }
        return .object([
            "at": .array([.int(tile.at.i), .int(tile.at.j)]),
            "cliff": tile.cliff.map(encode) ?? .null,
            "crossfade": crossfade,
            "desaturate": .float(tile.desaturate),
            "dim": .float(tile.dim),
            "fill": encode(tile.fill),
            "level": .int(tile.level),
            "overlay": tile.overlay.map(encode) ?? .null,
        ])
    }

    /// A projection: each vector and the origin as `[x, y]`, the outline as a list of `[i, j]`. The numbers are
    /// `Double`s, written whole and never narrowed.
    static func encode(_ projection: GridProjection) -> SceneJSON {
        func pair(_ point: WorldPoint) -> SceneJSON {
            .array([.double(point.x), .double(point.y)])
        }
        return .object([
            "i": pair(projection.i), "j": pair(projection.j), "k": pair(projection.k), "origin": pair(projection.origin),
            "outline": .array(projection.outline.map { .array([.int($0.i), .int($0.j)]) }),
        ])
    }

    static func encode(_ point: GridPoint) -> SceneJSON {
        .object(["h": .double(point.h), "i": .double(point.i), "j": .double(point.j)])
    }

    static func encode(_ mode: Sprite.FillMode) -> SceneJSON {
        switch mode {
        case .plain: .object(["plain": .object([:])])
        case .silhouette(let color): .object(["silhouette": encode(color)])
        case .desaturated(let amount, let dim):
            .object(["desaturated": .object(["amount": .float(amount), "dim": .float(dim)])])
        }
    }

    static func encode(_ pose: SpriteLayer.Pose) -> SceneJSON {
        switch pose {
        case .rest: .object(["rest": .object([:])])
        case .turned(let degrees, let pivot):
            .object(["turned": .object([
                "degrees": .float(degrees), "pivot": .object(["x": .float(pivot.x), "y": .float(pivot.y)]),
            ])])
        case .cell(let column, let count, let row, let rows):
            .object(["cell": .object([
                "column": .int(column), "count": .int(count), "row": .int(row), "rows": .int(rows),
            ])])
        }
    }

    private static func encode(_ sprite: Sprite) -> SceneJSON {
        let mode = encode(sprite.mode)
        let canvas: SceneJSON =
            if let size = sprite.canvas {
                .object(["height": .float(size.height), "width": .float(size.width)])
            } else {
                .null
            }
        let order: SceneJSON =
            if let key = sprite.order {
                .object([
                    "band": .int(key.band), "depth": key.depth.map { .float($0) } ?? .null, "id": .int(key.id),
                    "part": .int(key.part),
                ])
            } else {
                .null
            }
        // A box's two corners as `[i, j, h]`, written whole.
        let box: SceneJSON =
            if let box = sprite.box {
                .object([
                    "max": .array([.double(box.max.i), .double(box.max.j), .double(box.max.h)]),
                    "min": .array([.double(box.min.i), .double(box.min.j), .double(box.min.h)]),
                ])
            } else {
                .null
            }
        return .object([
            "alpha": .float(sprite.alpha),
            "box": box,
            "canvas": canvas,
            "grid": sprite.grid.map(encode) ?? .null,
            "order": order,
            "mirrorAxis": sprite.mirrorAxis.map { .float($0) } ?? .null,
            "inserts": .array(sprite.inserts.map { .object(["layer": encode($0.layer), "slot": .string($0.slot)]) }),
            "mode": mode,
            "rect": encode(sprite.rect),
            "space": .string(sprite.space.sceneName),
            "stack": .array(sprite.stack.map { element in
                switch element {
                case .layer(let layer): .object(["layer": encode(layer)])
                case .slot(let name): .object(["slot": .string(name)])
                }
            }),
            "tint": encode(sprite.tint),
        ])
    }

    private static func encode(_ layer: SpriteLayer) -> SceneJSON {
        .object([
            "fill": encode(layer.fill), "intensity": .float(layer.intensity), "kind": .string(layer.kind.sceneName),
            "pose": encode(layer.pose),
        ])
    }

    static func encode(_ rect: PixelRect) -> SceneJSON {
        .object(["x": .float(rect.x), "y": .float(rect.y), "width": .float(rect.width), "height": .float(rect.height)])
    }

    static func encode(_ fill: Quad.Fill) -> SceneJSON {
        switch fill {
        case .color(let color): .object(["color": encode(color)])
        case .texture(let id): .object(["texture": .string(id.name)])
        case .region(let id, let name, let sampling):
            .object(["region": .object([
                "name": .string(name), "sampling": .string(sampling.sceneName), "texture": .string(id.name),
            ])])
        }
    }

    static func encode(_ color: RGBA8) -> SceneJSON {
        .array([color.r, color.g, color.b, color.a].map { .int(Int($0)) })
    }

    private static func encode(_ quad: Quad) -> SceneJSON {
        .object(["blend": .string(quad.blend.sceneName), "fill": encode(quad.fill), "rect": encode(quad.rect)])
    }

    static func decode(_ bytes: [UInt8]) throws(EngineError) -> SceneFile {
        let root = SceneValue(json: try SceneJSON.parse(bytes), path: "")
        let members = try root.members()
        // The format, then the version, then the body: a newer file is refused by its version whatever its body.
        guard let format = members["format"] else { throw root.child("format").failure("missing") }
        guard try format.string() == SceneFile.format else {
            throw format.failure("expected \"\(SceneFile.format)\"")
        }
        guard let version = members["version"] else { throw root.child("version").failure("missing") }
        let number = try version.int()
        guard SceneFile.supportedVersions.contains(number) else { throw .unsupportedSceneVersion(number) }
        let scene = try decodeBody(root, version: number)
        try scene.validate()
        return scene
    }

    /// The versions share their shape; a fill of version 1 is a colour or a texture, version 2 adds a region, and
    /// version 3 a frame's sprites, version 4 a sprite's canvas and mirror axis and a layer's pose.
    private static func decodeBody(_ root: SceneValue, version: Int) throws(EngineError) -> SceneFile {
        let members = try root.members(exactly: ["format", "version", "layers", "views"])
        var layers = [SceneTileLayer]()
        for layer in try members.value("layers").elements() {
            layers.append(SceneTileLayer(name: try layer.members(exactly: ["name"]).value("name").string()))
        }
        var views = [SceneView]()
        for view in try members.value("views").elements() {
            views.append(try decodeView(view, version: version))
        }
        return SceneFile(layers: layers, views: views)
    }

    private static func decodeView(_ value: SceneValue, version: Int) throws(EngineError) -> SceneView {
        let members = try value.members(exactly: ["name", "target", "frame"])
        let target = try members.value("target").members(exactly: ["format", "width", "height"])
        let formatValue = try target.value("format")
        let formatName = try formatValue.string()
        guard let format = PixelFormat.allCases.first(where: { $0.sceneName == formatName }) else {
            throw formatValue.failure("unknown pixel format \"\(formatName)\"")
        }
        // A frame of version 1 or 2 has no sprites, and says so by not having the key.
        let hasSprites = version >= 3
        // A frame of version 5 or earlier has no projection.
        let onGrid = version >= 6
        var frameKeys: Set<String> = hasSprites ? ["clearColor", "quads", "sprites"] : ["clearColor", "quads"]
        if onGrid { frameKeys.insert("projection") }
        // A frame of version 6 or earlier has no tiles.
        let tiled = version >= 7
        if tiled { frameKeys.insert("tiles") }
        // A frame of version 7 or earlier has no camera.
        let filmed = version >= 8
        if filmed { frameKeys.insert("camera") }
        let frame = try members.value("frame").members(exactly: frameKeys)
        var camera: Camera?
        if filmed {
            let cameraValue = try frame.value("camera")
            if !cameraValue.isNull {
                camera = try decodeCamera(cameraValue)
            }
        }
        var projection: GridProjection?
        if onGrid {
            let projectionValue = try frame.value("projection")
            if !projectionValue.isNull {
                projection = try decodeProjection(projectionValue)
            }
        }
        var quads = [Quad]()
        for quad in try frame.value("quads").elements() {
            quads.append(try decodeQuad(quad, version: version))
        }
        var sprites = [Sprite]()
        if hasSprites {
            for sprite in try frame.value("sprites").elements() {
                sprites.append(try decodeSprite(sprite, version: version))
            }
        }
        var tiles = [Tile]()
        if tiled {
            for tile in try frame.value("tiles").elements() {
                tiles.append(try decodeTile(tile, version: version))
            }
        }
        return SceneView(
            name: try members.value("name").string(),
            target: RenderTarget(width: try target.value("width").int(), height: try target.value("height").int(), format: format),
            frame: FrameDescription(
                clearColor: try decodeColor(try frame.value("clearColor")), quads: quads, sprites: sprites, projection: projection,
                tiles: tiles, camera: camera))
    }

    /// A camera is read as it is written and then held to the engine's own rules: one the engine would refuse
    /// (a scale of 0) is refused here, at its path.
    private static func decodeCamera(_ value: SceneValue) throws(EngineError) -> Camera {
        let members = try value.members(exactly: ["pixelsPerPoint", "scale", "translation"])
        let translationValue = try members.value("translation")
        let translation = try translationValue.elements()
        guard translation.count == 2 else { throw translationValue.failure("expected x and y") }
        let scale = try members.value("scale").double()
        let point = ViewPoint(x: try translation[0].double(), y: try translation[1].double())
        let pixelsPerPoint = try members.value("pixelsPerPoint").double()
        do throws(EngineError) {
            return try Camera(scale: scale, translation: point, pixelsPerPoint: pixelsPerPoint)
        } catch {
            throw value.failure("\(error)")
        }
    }

    private static func decodeTile(_ value: SceneValue, version: Int) throws(EngineError) -> Tile {
        // A tile of version 7 or 8 lies on the ground and has no cliff, and says so by not having the keys.
        let raised = version >= 9
        let flatKeys: Set<String> = ["at", "crossfade", "desaturate", "dim", "fill", "overlay"]
        let members = try value.members(exactly: raised ? flatKeys.union(["cliff", "level"]) : flatKeys)
        var level = 0
        var cliff: Quad.Fill?
        if raised {
            let cliffValue = try members.value("cliff")
            if !cliffValue.isNull {
                cliff = try decodeFill(cliffValue, version: version)
            }
            level = try members.value("level").int()
        }
        let atValue = try members.value("at")
        let at = try atValue.elements()
        guard at.count == 2 else { throw atValue.failure("expected i and j") }
        var crossfade: Tile.Crossfade?
        let fadeValue = try members.value("crossfade")
        if !fadeValue.isNull {
            let fade = try fadeValue.members(exactly: ["progress", "to"])
            crossfade = Tile.Crossfade(
                to: try decodeFill(try fade.value("to"), version: version), progress: try fade.value("progress").float())
        }
        let overlayValue = try members.value("overlay")
        return Tile(
            at: LatticePoint(i: try at[0].int(), j: try at[1].int()),
            fill: try decodeFill(try members.value("fill"), version: version), crossfade: crossfade,
            overlay: overlayValue.isNull ? nil : try decodeFill(overlayValue, version: version),
            desaturate: try members.value("desaturate").float(), dim: try members.value("dim").float(), level: level,
            cliff: cliff)
    }

    /// A projection is read as it is written and then held to the engine's own rules: one the engine would
    /// refuse (axes that do not span the plane, an outline of two vertices) is refused here, at its path.
    private static func decodeProjection(_ value: SceneValue) throws(EngineError) -> GridProjection {
        let members = try value.members(exactly: ["i", "j", "k", "origin", "outline"])
        func pair(_ key: String) throws(EngineError) -> WorldPoint {
            let pairValue = try members.value(key)
            let elements = try pairValue.elements()
            guard elements.count == 2 else { throw pairValue.failure("expected x and y") }
            return WorldPoint(x: try elements[0].double(), y: try elements[1].double())
        }
        var outline = [LatticePoint]()
        for vertex in try members.value("outline").elements() {
            let elements = try vertex.elements()
            guard elements.count == 2 else { throw vertex.failure("expected i and j") }
            outline.append(LatticePoint(i: try elements[0].int(), j: try elements[1].int()))
        }
        let i = try pair("i"), j = try pair("j"), k = try pair("k"), origin = try pair("origin")
        do throws(EngineError) {
            return try GridProjection(i: i, j: j, k: k, origin: origin, outline: outline)
        } catch {
            throw value.failure("\(error)")
        }
    }

    private static func decodeGridPoint(_ value: SceneValue) throws(EngineError) -> GridPoint {
        let members = try value.members(exactly: ["h", "i", "j"])
        return GridPoint(i: try members.value("i").double(), j: try members.value("j").double(), h: try members.value("h").double())
    }

    private static func decodeQuad(_ value: SceneValue, version: Int) throws(EngineError) -> Quad {
        let members = try value.members(exactly: ["blend", "fill", "rect"])
        let blendValue = try members.value("blend")
        let blendName = try blendValue.string()
        guard let blend = Quad.Blend.allCases.first(where: { $0.sceneName == blendName }) else {
            throw blendValue.failure("unknown blend \"\(blendName)\"")
        }
        let fill = try decodeFill(try members.value("fill"), version: version)
        return Quad(rect: try decodeRect(try members.value("rect")), fill: fill, blend: blend)
    }

    private static func decodeSprite(_ value: SceneValue, version: Int) throws(EngineError) -> Sprite {
        // A sprite of version 3 has no canvas and no mirror axis, and says so by not having the keys.
        let placed = version >= 4
        // A sprite of version 3 or 4 has no order key: it is drawn in the order given.
        let ordered = version >= 5
        var keys: Set<String> = ["alpha", "inserts", "mode", "rect", "stack", "tint"]
        if placed { keys.formUnion(["canvas", "mirrorAxis"]) }
        if ordered { keys.insert("order") }
        // A sprite of version 5 or earlier has no grid point, and its order key always a depth.
        let onGrid = version >= 6
        if onGrid { keys.insert("grid") }
        // A sprite of version 7 or earlier is in the world, and says so by not having the key.
        let spaced = version >= 8
        if spaced { keys.insert("space") }
        // A sprite of version 9 or earlier has no sort box.
        let boxed = version >= 10
        if boxed { keys.insert("box") }
        let members = try value.members(exactly: keys)
        var box: SortBox?
        if boxed {
            let boxValue = try members.value("box")
            if !boxValue.isNull {
                let corners = try boxValue.members(exactly: ["max", "min"])
                func corner(_ key: String) throws(EngineError) -> GridPoint {
                    let cornerValue = try corners.value(key)
                    let elements = try cornerValue.elements()
                    guard elements.count == 3 else { throw cornerValue.failure("expected i, j and h") }
                    return GridPoint(i: try elements[0].double(), j: try elements[1].double(), h: try elements[2].double())
                }
                box = SortBox(min: try corner("min"), max: try corner("max"))
            }
        }
        var space = Sprite.Space.world
        if spaced {
            space = try SceneSpelling.named(try members.value("space"), "space") { (space: Sprite.Space) in space.sceneName }
        }
        var order: SpriteOrder?
        if ordered {
            let orderValue = try members.value("order")
            if !orderValue.isNull {
                let key = try orderValue.members(exactly: ["band", "depth", "id", "part"])
                let depthValue = try key.value("depth")
                var depth: Float?
                if !(onGrid && depthValue.isNull) {
                    depth = try depthValue.float()
                }
                order = SpriteOrder(
                    band: try key.value("band").int(), depth: depth, id: try key.value("id").int(),
                    part: try key.value("part").int())
            }
        }
        var grid: GridPoint?
        if onGrid {
            let gridValue = try members.value("grid")
            if !gridValue.isNull {
                grid = try decodeGridPoint(gridValue)
            }
        }
        var canvas: CanvasSize?
        var mirrorAxis: Float?
        if placed {
            let canvasValue = try members.value("canvas")
            if !canvasValue.isNull {
                let size = try canvasValue.members(exactly: ["height", "width"])
                canvas = CanvasSize(width: try size.value("width").float(), height: try size.value("height").float())
            }
            let axisValue = try members.value("mirrorAxis")
            if !axisValue.isNull {
                mirrorAxis = try axisValue.float()
            }
        }
        var stack = [Sprite.Element]()
        for element in try members.value("stack").elements() {
            let content = try element.members()
            if content.members.count == 1, let layer = content["layer"] {
                stack.append(.layer(try decodeLayer(layer, version: version)))
            } else if content.members.count == 1, let slot = content["slot"] {
                stack.append(.slot(try slot.string()))
            } else {
                throw element.failure("expected exactly one of \"layer\" and \"slot\"")
            }
        }
        var inserts = [Sprite.Insert]()
        for insert in try members.value("inserts").elements() {
            let content = try insert.members(exactly: ["layer", "slot"])
            inserts.append(Sprite.Insert(
                slot: try content.value("slot").string(), layer: try decodeLayer(try content.value("layer"), version: version)))
        }
        return Sprite(
            rect: try decodeRect(try members.value("rect")), stack: stack, inserts: inserts,
            tint: try decodeColor(try members.value("tint")), alpha: try members.value("alpha").float(),
            mode: try decodeMode(try members.value("mode")), canvas: canvas, mirrorAxis: mirrorAxis, order: order, grid: grid,
            box: box, space: space)
    }

    private static func decodeLayer(_ value: SceneValue, version: Int) throws(EngineError) -> SpriteLayer {
        // A layer of version 3 rests, and says so by not having the key.
        let posed = version >= 4
        let members = try value.members(exactly: posed ? ["fill", "intensity", "kind", "pose"] : ["fill", "intensity", "kind"])
        let kindValue = try members.value("kind")
        let kindName = try kindValue.string()
        guard let kind = SpriteLayer.Kind.allCases.first(where: { $0.sceneName == kindName }) else {
            throw kindValue.failure("unknown kind \"\(kindName)\"")
        }
        return SpriteLayer(
            fill: try decodeFill(try members.value("fill"), version: version), kind: kind,
            intensity: try members.value("intensity").float(),
            pose: posed ? try decodePose(try members.value("pose"), version: version) : .rest)
    }

    static func decodePose(_ value: SceneValue, version: Int) throws(EngineError) -> SpriteLayer.Pose {
        let members = try value.members()
        if members.members.count == 1, let rest = members["rest"] {
            _ = try rest.members(exactly: [])
            return .rest
        }
        if members.members.count == 1, let turned = members["turned"] {
            let content = try turned.members(exactly: ["degrees", "pivot"])
            let pivot = try content.value("pivot").members(exactly: ["x", "y"])
            return .turned(
                degrees: try content.value("degrees").float(),
                pivot: CanvasPoint(x: try pivot.value("x").float(), y: try pivot.value("y").float()))
        }
        if members.members.count == 1, let cell = members["cell"] {
            // A cell of version 4 is a column of a strip: one row, and no keys for it.
            guard version >= 5 else {
                let content = try cell.members(exactly: ["column", "count"])
                return .cell(column: try content.value("column").int(), count: try content.value("count").int())
            }
            let content = try cell.members(exactly: ["column", "count", "row", "rows"])
            return .cell(
                column: try content.value("column").int(), count: try content.value("count").int(),
                row: try content.value("row").int(), rows: try content.value("rows").int())
        }
        throw value.failure("expected exactly one of \"rest\", \"turned\" and \"cell\"")
    }

    static func decodeMode(_ value: SceneValue) throws(EngineError) -> Sprite.FillMode {
        let members = try value.members()
        if members.members.count == 1, let plain = members["plain"] {
            _ = try plain.members(exactly: [])
            return .plain
        }
        if members.members.count == 1, let color = members["silhouette"] {
            return .silhouette(try decodeColor(color))
        }
        if members.members.count == 1, let desaturated = members["desaturated"] {
            let content = try desaturated.members(exactly: ["amount", "dim"])
            return .desaturated(amount: try content.value("amount").float(), dim: try content.value("dim").float())
        }
        throw value.failure("expected exactly one of \"plain\", \"silhouette\" and \"desaturated\"")
    }

    static func decodeRect(_ value: SceneValue) throws(EngineError) -> PixelRect {
        let rect = try value.members(exactly: ["x", "y", "width", "height"])
        return PixelRect(
            x: try rect.value("x").float(), y: try rect.value("y").float(),
            width: try rect.value("width").float(), height: try rect.value("height").float())
    }

    static func decodeFill(_ fillValue: SceneValue, version: Int) throws(EngineError) -> Quad.Fill {
        let fillMembers = try fillValue.members()
        let fill: Quad.Fill
        let kinds = version == 1 ? ["color", "texture"] : ["color", "texture", "region"]
        guard fillMembers.members.count == 1, let kind = kinds.first(where: { fillMembers.members[$0] != nil }),
            let content = fillMembers.members[kind]
        else {
            throw fillValue.failure(
                version == 1
                    ? "expected exactly one of \"color\" and \"texture\""
                    : "expected exactly one of \"color\", \"texture\" and \"region\"")
        }
        switch kind {
        case "color": fill = .color(try decodeColor(content))
        case "texture": fill = .texture(TextureID(try content.string()))
        default: fill = try decodeRegion(content)
        }
        return fill
    }

    private static func decodeRegion(_ value: SceneValue) throws(EngineError) -> Quad.Fill {
        let members = try value.members(exactly: ["name", "sampling", "texture"])
        let samplingValue = try members.value("sampling")
        let samplingName = try samplingValue.string()
        guard let sampling = Sampling.allCases.first(where: { $0.sceneName == samplingName }) else {
            throw samplingValue.failure("unknown sampling \"\(samplingName)\"")
        }
        return .region(TextureID(try members.value("texture").string()), try members.value("name").string(), sampling)
    }

    static func decodeColor(_ value: SceneValue) throws(EngineError) -> RGBA8 {
        let elements = try value.elements()
        guard elements.count == 4 else { throw value.failure("expected 4 components, found \(elements.count)") }
        var components = [UInt8]()
        for element in elements {
            let component = try element.int()
            guard let byte = UInt8(exactly: component) else { throw element.failure("\(component) is outside 0...255") }
            components.append(byte)
        }
        return RGBA8(components[0], components[1], components[2], components[3])
    }
}

/// The spellings a frame report shares with a scene file (#27): a report of version 1 writes and reads fills,
/// poses, modes, rectangles and colours as a scene file of `version` does. A later scene version that spells one
/// of them differently leaves these as they are, or the report gets a version of its own.
package enum SceneSpelling {
    package static let version = 5

    package static func fill(_ fill: Quad.Fill) -> SceneJSON { SceneFileCodec.encode(fill) }
    package static func pose(_ pose: SpriteLayer.Pose) -> SceneJSON { SceneFileCodec.encode(pose) }
    package static func mode(_ mode: Sprite.FillMode) -> SceneJSON { SceneFileCodec.encode(mode) }
    package static func rect(_ rect: PixelRect) -> SceneJSON { SceneFileCodec.encode(rect) }
    package static func color(_ color: RGBA8) -> SceneJSON { SceneFileCodec.encode(color) }
    package static func kind(_ kind: SpriteLayer.Kind) -> String { kind.sceneName }
    package static func blend(_ blend: Quad.Blend) -> String { blend.sceneName }
    package static func format(_ format: PixelFormat) -> String { format.sceneName }

    package static func fill(_ value: SceneValue) throws(EngineError) -> Quad.Fill {
        try SceneFileCodec.decodeFill(value, version: version)
    }

    package static func pose(_ value: SceneValue) throws(EngineError) -> SpriteLayer.Pose {
        try SceneFileCodec.decodePose(value, version: version)
    }

    package static func mode(_ value: SceneValue) throws(EngineError) -> Sprite.FillMode {
        try SceneFileCodec.decodeMode(value)
    }

    package static func rect(_ value: SceneValue) throws(EngineError) -> PixelRect {
        try SceneFileCodec.decodeRect(value)
    }

    package static func color(_ value: SceneValue) throws(EngineError) -> RGBA8 {
        try SceneFileCodec.decodeColor(value)
    }

    /// The case of `Value` spelled `name` by `spelling`, or the refusal of `value` naming what was expected.
    package static func named<Value: CaseIterable>(
        _ value: SceneValue, _ what: String, _ spelling: (Value) -> String
    ) throws(EngineError) -> Value {
        let name = try value.string()
        guard let found = Value.allCases.first(where: { spelling($0) == name }) else {
            throw value.failure("unknown \(what) \"\(name)\"")
        }
        return found
    }
}

/// A JSON value and where it sits in the file, so every refusal names its path.
package struct SceneValue {
    package let json: SceneJSON
    package let path: String

    package init(json: SceneJSON, path: String) {
        self.json = json
        self.path = path
    }

    package func failure(_ reason: String) -> EngineError {
        .invalidSceneFile(path: path.isEmpty ? "file" : path, reason: reason)
    }

    package func child(_ key: String) -> SceneValue {
        SceneValue(json: .null, path: path.isEmpty ? key : "\(path).\(key)")
    }

    /// An object's members, keyed and each with its own path.
    package func members() throws(EngineError) -> SceneMembers {
        guard case .object(let members) = json else { throw failure("expected an object") }
        var out = [String: SceneValue]()
        for (key, value) in members {
            out[key] = SceneValue(json: value, path: child(key).path)
        }
        return SceneMembers(owner: self, members: out)
    }

    /// An object's members, which must be exactly `keys`: an unknown key is refused rather than dropped, so a
    /// re-encode never loses what the file said.
    package func members(exactly keys: Set<String>) throws(EngineError) -> SceneMembers {
        let found = try members()
        if let unknown = found.members.keys.filter({ !keys.contains($0) }).min(by: SceneJSON.keyPrecedes) {
            throw child(unknown).failure("unknown key")
        }
        return found
    }

    package func elements() throws(EngineError) -> [SceneValue] {
        guard case .array(let elements) = json else { throw failure("expected an array") }
        return elements.enumerated().map { SceneValue(json: $1, path: "\(path)[\($0)]") }
    }

    /// Whether the value is `null`: how the file says an optional value is absent.
    package var isNull: Bool {
        json == .null
    }

    package func string() throws(EngineError) -> String {
        guard case .string(let text) = json else { throw failure("expected a string") }
        return text
    }

    package func bool() throws(EngineError) -> Bool {
        guard case .bool(let value) = json else { throw failure("expected true or false") }
        return value
    }

    /// A number that reads as a finite `Double`, converted once from its text (correctly rounded): a time, a
    /// mean, a fraction. What `SceneJSON.double` wrote reads back as the same bits.
    package func double() throws(EngineError) -> Double {
        guard case .number(let text) = json else { throw failure("expected a number") }
        guard let value = Double(text), value.isFinite else { throw failure("\(text) is not a finite Double") }
        return value
    }

    /// A number written without a fraction or an exponent, in `Int`'s range.
    package func int() throws(EngineError) -> Int {
        guard case .number(let text) = json else { throw failure("expected an integer") }
        guard !text.contains(where: { $0 == "." || $0 == "e" || $0 == "E" }) else {
            throw failure("expected an integer, found \(text)")
        }
        guard let value = Int(text) else { throw failure("\(text) is outside the integer range") }
        return value
    }

    /// A number that reads as a finite `Float`, converted once from its text (correctly rounded).
    package func float() throws(EngineError) -> Float {
        guard case .number(let text) = json else { throw failure("expected a number") }
        guard let value = Float(text), value.isFinite else { throw failure("\(text) is not a finite Float") }
        return value
    }
}

/// An object's members with their paths.
package struct SceneMembers {
    package let owner: SceneValue
    package let members: [String: SceneValue]

    /// The member called `key`; a missing one is refused with its path.
    package func value(_ key: String) throws(EngineError) -> SceneValue {
        guard let value = members[key] else { throw owner.child(key).failure("missing") }
        return value
    }

    package subscript(key: String) -> SceneValue? {
        members[key]
    }
}
