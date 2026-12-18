import Foundation
import HearthEngine

extension FrameReport {
    /// The canonical bytes of the report: the scene file's JSON spelling (keys sorted, one layout, shortest
    /// round-trip numbers), so one report always encodes to the same bytes (E-RPT-2). Throws `invalidReport`
    /// for a report holding a number JSON cannot (NaN, infinity), with its path.
    public func encoded() throws(HarnessError) -> Data {
        try Self.written(FrameReportCodec.encode(self))
    }

    /// The canonical bytes of the report without its observed half: the scene and what it is meant to draw.
    /// The same on any device and on none.
    public func intendedBytes() throws(HarnessError) -> Data {
        try Self.written(.object(["scene": FrameReportCodec.encode(scene), "intended": FrameReportCodec.encode(intended)]))
    }

    /// Reads a report. The format, then the version (one outside `supportedVersions` is
    /// `unsupportedReportVersion`, whatever the body), then the body of that version: unknown, missing and
    /// duplicate keys and wrong types are `invalidReport` with the path.
    public init(data: Data) throws(HarnessError) {
        self = try HarnessError.reading { () throws(EngineError) in
            SceneValue(json: try SceneJSON.parse([UInt8](data)), path: "")
        }.report()
    }

    static func written(_ json: SceneJSON) throws(HarnessError) -> Data {
        if let path = FrameReportCodec.unwritable(json, path: "") {
            throw .invalidReport(path: path, reason: "not a finite number")
        }
        return Data(json.written())
    }
}

private extension SceneValue {
    func report() throws(HarnessError) -> FrameReport {
        let found = try HarnessError.reading { () throws(EngineError) -> (SceneMembers, Int) in
            let members = try self.members()
            guard let format = members["format"] else { throw child("format").failure("missing") }
            guard try format.string() == FrameReport.format else {
                throw format.failure("expected \"\(FrameReport.format)\"")
            }
            guard let version = members["version"] else { throw child("version").failure("missing") }
            return (members, try version.int())
        }
        guard FrameReport.supportedVersions.contains(found.1) else { throw .unsupportedReportVersion(found.1) }
        let report = try HarnessError.reading { () throws(EngineError) in try FrameReportCodec.decode(self, version: found.1) }
        try FrameReportCodec.check(report)
        return report
    }
}

/// The mapping between `FrameReport` and its JSON. Fills, poses, modes, rectangles and colours are spelled as a
/// scene file of version 5 spells them (`SceneSpelling`).
enum FrameReportCodec {
    // MARK: Writing

    static func encode(_ report: FrameReport) -> SceneJSON {
        .object([
            "format": .string(FrameReport.format),
            "version": .int(FrameReport.version),
            "scene": encode(report.scene),
            "intended": encode(report.intended),
            "observed": report.observed.map(encode) ?? .null,
        ])
    }

    static func encode(_ scene: FrameReport.Scene) -> SceneJSON {
        var members = sceneMembers(scene)
        // Since version 4 (HE-146), as the scene file writes it.
        members["camera"] = scene.camera.map(SceneSpelling.camera) ?? .null
        return .object(members)
    }

    /// The scene as the summary writes it: without the camera, which the summary of version 1 does not hold.
    static func encodeForSummary(_ scene: FrameReport.Scene) -> SceneJSON {
        .object(sceneMembers(scene))
    }

    private static func sceneMembers(_ scene: FrameReport.Scene) -> [String: SceneJSON] {
        [
            "name": .string(scene.name),
            "view": .string(scene.view),
            "source": .string(scene.source.rawValue),
            "time": scene.time.map { .double($0) } ?? .null,
            "target": .object([
                "format": .string(SceneSpelling.format(scene.target.format)), "width": .int(scene.target.width),
                "height": .int(scene.target.height),
            ]),
            "sha256": .string(scene.sha256),
        ]
    }

    /// A layer's counts: the tiles it holds, those listed and those culled.
    static func encode(_ layer: IntendedReport.LayerCulling) -> SceneJSON {
        .object(["tiles": .int(layer.tiles), "listed": .int(layer.listed), "culled": .int(layer.culled)])
    }

    /// A hit: the id as a decimal string and the shape as a scene file of version 11 spells them, and the mask's
    /// size.
    static func encode(_ hit: IntendedReport.Hit) -> SceneJSON {
        .object([
            "id": SceneSpelling.hitID(hit.id), "shape": SceneSpelling.hitShape(hit.shape),
            "mask": hit.mask.map { .object(["width": .int($0.width), "height": .int($0.height)]) } ?? .null,
        ])
    }

    static func encode(_ intended: IntendedReport) -> SceneJSON {
        .object([
            "tileLayers": .array(intended.tileLayers.map(encode)),
            "overlayLayers": .array(intended.overlayLayers.map(encode)),
            "drawables": .array(intended.drawables.map(encode)),
            "batches": .array(intended.batches.map { batch in
                .object([
                    "first": .int(batch.first), "count": .int(batch.count), "blend": .string(SceneSpelling.blend(batch.blend)),
                    "stage": .string(batch.textured ? "textured" : "solid"), "textures": .array(batch.textures.map { .string($0) }),
                ])
            }),
            "sceneDraws": .int(intended.sceneDraws),
        ])
    }

    static func encode(_ drawable: IntendedReport.Drawable) -> SceneJSON {
        let order: SceneJSON =
            if let key = drawable.order {
                .object([
                    "band": .int(key.band), "depth": key.depth.map { .float($0) } ?? .null, "id": .int(key.id),
                    "part": .int(key.part),
                ])
            } else {
                .null
            }
        let bounds: SceneJSON =
            if let box = drawable.bounds {
                .object(["minX": .float(box.minX), "minY": .float(box.minY), "maxX": .float(box.maxX), "maxY": .float(box.maxY)])
            } else {
                .null
            }
        return .object([
            "id": .string(drawable.id),
            "mapId": .int(drawable.mapId),
            "order": order,
            "rect": SceneSpelling.rect(drawable.rect),
            "canvas": drawable.canvas.map { .object(["height": .float($0.height), "width": .float($0.width)]) } ?? .null,
            "mirrorAxis": drawable.mirrorAxis.map { .float($0) } ?? .null,
            "tint": SceneSpelling.color(drawable.tint),
            "alpha": .float(drawable.alpha),
            "mode": SceneSpelling.mode(drawable.mode),
            // A grid point since version 2 (HE-22), null without one; a sort box since version 3 (HE-24).
            "grid": drawable.grid.map(point) ?? .null,
            "sortBox": drawable.sortBox.map { .object(["max": point($0.max), "min": point($0.min)]) } ?? .null,
            // The consumer's hit and the space since version 4 (HE-146).
            "hit": drawable.hit.map(encode) ?? .null,
            "space": .string(SceneSpelling.space(drawable.space)),
            "bounds": bounds,
            "culled": .bool(drawable.culled),
            "culledReason": drawable.culledReason.map { .string($0.rawValue) } ?? .null,
            "layers": .array(drawable.layers.map(encode)),
        ])
    }

    /// A grid point as `h`, `i`, `j`, each a `Double` written whole.
    static func point(_ point: GridPoint) -> SceneJSON {
        .object(["h": .double(point.h), "i": .double(point.i), "j": .double(point.j)])
    }

    static func encode(_ layer: IntendedReport.Layer) -> SceneJSON {
        var draw = SceneJSON.null
        if let drawn = layer.draw {
            let texture: SceneJSON =
                if let shown = drawn.texture {
                    .object([
                        "name": .string(shown.name), "x": .int(shown.x), "y": .int(shown.y), "width": .int(shown.width),
                        "height": .int(shown.height), "pageWidth": .int(shown.pageWidth), "pageHeight": .int(shown.pageHeight),
                    ])
                } else {
                    .null
                }
            draw = .object([
                "index": .int(drawn.index),
                "batch": .int(drawn.batch),
                "quad": .array(drawn.quad.map { .array([.float($0.x), .float($0.y)]) }),
                "texture": texture,
                "color": drawn.color.map(SceneSpelling.color) ?? .null,
                "blend": .string(SceneSpelling.blend(drawn.blend)),
            ])
        }
        return .object([
            "kind": .string(SceneSpelling.kind(layer.kind)),
            "intensity": .float(layer.intensity),
            "fill": SceneSpelling.fill(layer.fill),
            "pose": SceneSpelling.pose(layer.pose),
            "state": .string(layer.draw == nil ? "absent" : "drawn"),
            "reason": layer.reason.map { .string($0.rawValue) } ?? .null,
            "substitute": layer.substitute.map { .string($0.rawValue) } ?? .null,
            "draw": draw,
        ])
    }

    static func encode(_ box: PixelBox) -> [String: SceneJSON] {
        ["minX": .int(box.minX), "minY": .int(box.minY), "maxX": .int(box.maxX), "maxY": .int(box.maxY)]
    }

    static func encode(_ file: ObservedReport.File) -> SceneJSON {
        .object(["file": .string(file.file), "sha256": .string(file.sha256)])
    }

    static func encode(_ probe: ObservedReport.Probe) -> SceneJSON {
        .object([
            "x": .int(probe.x), "y": .int(probe.y), "color": SceneSpelling.color(probe.color),
            "id": probe.id.map { .string($0) } ?? .null,
        ])
    }

    static func encode(_ region: ObservedReport.Region) -> SceneJSON {
        .object([
            "x": .int(region.x), "y": .int(region.y), "width": .int(region.width), "height": .int(region.height),
            "pixels": .int(region.pixels), "min": SceneSpelling.color(region.min), "max": SceneSpelling.color(region.max),
            "mean": .array(region.mean.map { .double($0) }), "uniform": .bool(region.uniform),
        ])
    }

    static func encode(_ difference: ImageDifference) -> SceneJSON {
        .object([
            "tier": .string(difference.tier),
            "passed": .bool(difference.passed),
            "pixelCount": .int(difference.pixelCount),
            "pixelsOverTypical": .int(difference.pixelsOverTypical),
            "maximumDelta": .int(difference.maximumDelta),
            "flipMean": .double(difference.flipMean),
            "flipPercentile99": .double(difference.flipPercentile99),
            "regions": .array(difference.regions.map { region in
                var members = encode(region.box)
                members["pixels"] = .int(region.pixels)
                members["maximumDelta"] = .int(region.maximumDelta)
                return .object(members)
            }),
            "omittedRegions": .int(difference.omittedRegions),
        ])
    }

    static func encode(_ drawable: ObservedReport.Drawable) -> SceneJSON {
        .object([
            "id": .string(drawable.id),
            "visiblePixels": .int(drawable.visiblePixels),
            "bounds": drawable.bounds.map { .object(encode($0)) } ?? .null,
            "footprintPixels": .int(drawable.footprintPixels),
            "hidden": drawable.hidden.map { .double($0) } ?? .null,
            "hiddenBy": .array(drawable.hiddenBy.map { .object(["id": .string($0.id), "pixels": .int($0.pixels)]) }),
        ])
    }

    static func encode(_ observed: ObservedReport) -> SceneJSON {
        let counters = observed.counters
        return .object([
            "gpu": .string(observed.gpu),
            "image": encode(observed.image),
            "idMap": encode(observed.idMap),
            "counters": .object([
                "renderPasses": .int(counters.renderPasses), "draws": .int(counters.draws), "instances": .int(counters.instances),
                "pipelineBinds": .int(counters.pipelineBinds), "textureBinds": .int(counters.textureBinds),
            ]),
            "drawables": .array(observed.drawables.map(encode)),
            "probes": .array(observed.probes.map(encode)),
            "regions": .array(observed.regions.map(encode)),
            "difference": observed.difference.map(encode) ?? .null,
        ])
    }

    /// The path of the first number in `json` that JSON cannot hold, or nil.
    static func unwritable(_ json: SceneJSON, path: String) -> String? {
        switch json {
        case .number(let text):
            return text.contains("n") ? (path.isEmpty ? "file" : path) : nil
        case .array(let elements):
            for (index, element) in elements.enumerated() {
                if let found = unwritable(element, path: "\(path)[\(index)]") { return found }
            }
            return nil
        case .object(let members):
            for key in members.keys.sorted(by: SceneJSON.keyPrecedes) {
                if let value = members[key], let found = unwritable(value, path: path.isEmpty ? key : "\(path).\(key)") {
                    return found
                }
            }
            return nil
        case .string, .bool, .null:
            return nil
        }
    }

    // MARK: Reading

    /// The body of a report of `version`, one of `FrameReport.supportedVersions`. The versions share their shape:
    /// version 1 holds no grid point and every order key a depth; version 3 and earlier have no `camera`, `hit`,
    /// `space`, `tileLayers` or `overlayLayers` key, no layer tile and no `live` source.
    static func decode(_ root: SceneValue, version: Int) throws(EngineError) -> FrameReport {
        let members = try root.members(exactly: ["format", "version", "scene", "intended", "observed"])
        let observedValue = try members.value("observed")
        return FrameReport(
            scene: try decodeScene(try members.value("scene"), version: version),
            intended: try decodeIntended(try members.value("intended"), version: version),
            observed: observedValue.isNull ? nil : try decodeObserved(observedValue))
    }

    /// What version 4 adds (HE-146).
    private static let layered = 4

    /// `value` unless it is `null`.
    private static func optional(_ value: SceneValue) -> SceneValue? {
        value.isNull ? nil : value
    }

    /// A raw-valued case spelled as its raw value.
    private static func named<Value: RawRepresentable & CaseIterable>(
        _ value: SceneValue, _ what: String
    ) throws(EngineError) -> Value where Value.RawValue == String {
        try SceneSpelling.named(value, what) { $0.rawValue }
    }

    private static func decodeScene(_ value: SceneValue, version: Int) throws(EngineError) -> FrameReport.Scene {
        var keys: Set<String> = ["name", "view", "source", "time", "target", "sha256"]
        if version >= layered { keys.insert("camera") }
        let members = try value.members(exactly: keys)
        let target = try members.value("target").members(exactly: ["format", "width", "height"])
        let sourceValue = try members.value("source")
        let source: FrameReport.Source = try named(sourceValue, "source")
        guard source != .live || version >= layered else { throw sourceValue.failure("unknown source \"live\" in version \(version)") }
        var camera: Camera?
        if version >= layered, let filmed = optional(try members.value("camera")) {
            camera = try SceneSpelling.camera(filmed)
        }
        return FrameReport.Scene(
            name: try members.value("name").string(), view: try members.value("view").string(), source: source,
            time: try optional(try members.value("time"))?.double(),
            target: RenderTarget(
                width: try target.value("width").int(), height: try target.value("height").int(),
                format: try SceneSpelling.named(try target.value("format"), "pixel format", SceneSpelling.format)),
            sha256: try members.value("sha256").string(), camera: camera)
    }

    /// A layer's counts: `tiles` from 0, `listed` from 0 to `tiles` and `culled` the difference, each held before
    /// the next is computed from it.
    private static func decodeLayer(counts value: SceneValue) throws(EngineError) -> IntendedReport.LayerCulling {
        let members = try value.members(exactly: ["tiles", "listed", "culled"])
        let tilesValue = try members.value("tiles"), listedValue = try members.value("listed")
        let tiles = try tilesValue.int(), listed = try listedValue.int()
        guard tiles >= 0 else { throw tilesValue.failure("\(tiles) is not a count") }
        guard (0...tiles).contains(listed) else { throw listedValue.failure("\(listed) is outside 0...\(tiles), the layer's tiles") }
        let culledValue = try members.value("culled")
        guard try culledValue.int() == tiles - listed else { throw culledValue.failure("expected \(tiles - listed), tiles - listed") }
        return IntendedReport.LayerCulling(tiles: tiles, listed: listed)
    }

    private static func decodeIntended(_ value: SceneValue, version: Int) throws(EngineError) -> IntendedReport {
        var keys: Set<String> = ["drawables", "batches", "sceneDraws"]
        if version >= layered { keys.formUnion(["tileLayers", "overlayLayers"]) }
        let members = try value.members(exactly: keys)
        var layers = (ground: [IntendedReport.LayerCulling](), overlays: [IntendedReport.LayerCulling]())
        if version >= layered {
            for counts in try members.value("tileLayers").elements() {
                layers.ground.append(try decodeLayer(counts: counts))
            }
            for counts in try members.value("overlayLayers").elements() {
                layers.overlays.append(try decodeLayer(counts: counts))
            }
        }
        var drawables = [IntendedReport.Drawable]()
        for drawable in try members.value("drawables").elements() {
            drawables.append(try decodeDrawable(drawable, version: version))
        }
        var batches = [IntendedReport.Batch]()
        for batch in try members.value("batches").elements() {
            let content = try batch.members(exactly: ["first", "count", "blend", "stage", "textures"])
            var textures = [String]()
            for texture in try content.value("textures").elements() {
                textures.append(try texture.string())
            }
            let stageValue = try content.value("stage")
            let stage = try stageValue.string()
            guard stage == "solid" || stage == "textured" else { throw stageValue.failure("unknown stage \"\(stage)\"") }
            batches.append(IntendedReport.Batch(
                first: try content.value("first").int(), count: try content.value("count").int(),
                blend: try SceneSpelling.named(try content.value("blend"), "blend", SceneSpelling.blend),
                textured: stage == "textured", textures: textures))
        }
        let sceneDraws = try members.value("sceneDraws")
        guard try sceneDraws.int() == batches.count else { throw sceneDraws.failure("expected \(batches.count), one per batch") }
        return IntendedReport(drawables: drawables, batches: batches, tileLayers: layers.ground, overlayLayers: layers.overlays)
    }

    /// A hit: an id in the scene file's one decimal spelling, a shape as it spells one, and a mask's size with
    /// each side in `1...PixelImage.maximumDimension`.
    private static func decodeHit(_ value: SceneValue) throws(EngineError) -> IntendedReport.Hit {
        let members = try value.members(exactly: ["id", "shape", "mask"])
        var mask: IntendedReport.Hit.MaskSize?
        if let size = try optional(try members.value("mask"))?.members(exactly: ["width", "height"]) {
            let sides = 1...PixelImage.maximumDimension
            var found = [Int]()
            for key in ["width", "height"] {
                let side = try size.value(key)
                let length = try side.int()
                guard sides.contains(length) else { throw side.failure("\(length) is outside \(sides)") }
                found.append(length)
            }
            mask = IntendedReport.Hit.MaskSize(width: found[0], height: found[1])
        }
        return IntendedReport.Hit(
            id: try SceneSpelling.hitID(try members.value("id")), shape: try SceneSpelling.hitShape(try members.value("shape")),
            mask: mask)
    }

    private static func decodeDrawable(_ value: SceneValue, version: Int) throws(EngineError) -> IntendedReport.Drawable {
        var keys: Set<String> = [
            "id", "mapId", "order", "rect", "canvas", "mirrorAxis", "tint", "alpha", "mode", "grid", "sortBox", "bounds",
            "culled", "culledReason", "layers",
        ]
        if version >= layered { keys.formUnion(["hit", "space"]) }
        let members = try value.members(exactly: keys)
        // A layer tile's id is version 4's, and is then of its one form.
        let idValue = try members.value("id")
        let id = try idValue.string()
        if id.hasPrefix("layer:") || id.hasPrefix("overlay:") {
            guard version >= layered else { throw idValue.failure("a layer tile's id is version \(layered)'s, not \(version)'s") }
            guard ReportID(id)?.layerTile != nil else { throw idValue.failure("expected layer:<n>:<i>,<j> or overlay:<n>:<i>,<j>") }
        }
        var hit: IntendedReport.Hit?
        var space = Sprite.Space.world
        if version >= layered {
            if let hitValue = optional(try members.value("hit")) {
                hit = try decodeHit(hitValue)
            }
            space = try SceneSpelling.named(try members.value("space"), "space", SceneSpelling.space)
        }
        // The grid point is version 2's, the sort box version 3's.
        let onGrid = version >= 2
        let gridValue = try members.value("grid")
        var grid: GridPoint?
        if onGrid, let point = optional(gridValue) {
            grid = try decodePoint(point)
        }
        guard onGrid || gridValue.isNull else { throw gridValue.failure("expected null in version \(version)") }
        let boxed = version >= 3
        let sortBoxValue = try members.value("sortBox")
        var sortBox: SortBox?
        if boxed, let corners = try optional(sortBoxValue)?.members(exactly: ["max", "min"]) {
            sortBox = SortBox(min: try decodePoint(try corners.value("min")), max: try decodePoint(try corners.value("max")))
        }
        guard boxed || sortBoxValue.isNull else { throw sortBoxValue.failure("expected null in version \(version)") }
        var order: SpriteOrder?
        if let key = try optional(try members.value("order"))?.members(exactly: ["band", "depth", "id", "part"]) {
            // A depth left to the grid is version 2's too.
            let depthValue = try key.value("depth")
            var depth: Float?
            if !(onGrid && depthValue.isNull) {
                depth = try depthValue.float()
            }
            order = SpriteOrder(
                band: try key.value("band").int(), depth: depth, id: try key.value("id").int(), part: try key.value("part").int())
        }
        var canvas: CanvasSize?
        if let size = try optional(try members.value("canvas"))?.members(exactly: ["height", "width"]) {
            canvas = CanvasSize(width: try size.value("width").float(), height: try size.value("height").float())
        }
        var bounds: IntendedReport.Bounds?
        if let box = try optional(try members.value("bounds"))?.members(exactly: ["minX", "minY", "maxX", "maxY"]) {
            bounds = IntendedReport.Bounds(
                minX: try box.value("minX").float(), minY: try box.value("minY").float(), maxX: try box.value("maxX").float(),
                maxY: try box.value("maxY").float())
        }
        var culledReason: IntendedReport.CulledReason?
        if let reason = optional(try members.value("culledReason")) {
            culledReason = try named(reason, "culled reason")
        }
        let culled = try members.value("culled")
        guard try culled.bool() == (culledReason != nil) else { throw culled.failure("disagrees with culledReason") }
        var layers = [IntendedReport.Layer]()
        for layer in try members.value("layers").elements() {
            layers.append(try decodeLayer(layer))
        }
        return IntendedReport.Drawable(
            id: id, mapId: try members.value("mapId").int(), order: order,
            rect: try SceneSpelling.rect(try members.value("rect")), canvas: canvas,
            mirrorAxis: try optional(try members.value("mirrorAxis"))?.float(),
            tint: try SceneSpelling.color(try members.value("tint")), alpha: try members.value("alpha").float(),
            mode: try SceneSpelling.mode(try members.value("mode")), bounds: bounds, culledReason: culledReason, layers: layers,
            grid: grid, sortBox: sortBox, hit: hit, space: space)
    }

    private static func decodePoint(_ value: SceneValue) throws(EngineError) -> GridPoint {
        let point = try value.members(exactly: ["h", "i", "j"])
        return GridPoint(i: try point.value("i").double(), j: try point.value("j").double(), h: try point.value("h").double())
    }

    private static func decodeLayer(_ value: SceneValue) throws(EngineError) -> IntendedReport.Layer {
        let members = try value.members(exactly: ["kind", "intensity", "fill", "pose", "state", "reason", "substitute", "draw"])
        var draw: IntendedReport.Draw?
        if let drawn = try optional(try members.value("draw"))?.members(exactly: ["index", "batch", "quad", "texture", "color", "blend"]) {
            let quadValue = try drawn.value("quad")
            var quad = [IntendedReport.Point]()
            for corner in try quadValue.elements() {
                let pair = try corner.elements()
                guard pair.count == 2 else { throw corner.failure("expected x and y") }
                quad.append(IntendedReport.Point(x: try pair[0].float(), y: try pair[1].float()))
            }
            guard quad.count == 4 else { throw quadValue.failure("expected 4 corners, found \(quad.count)") }
            var texture: IntendedReport.Texture?
            if let shown = try optional(try drawn.value("texture"))?.members(
                exactly: ["name", "x", "y", "width", "height", "pageWidth", "pageHeight"])
            {
                texture = IntendedReport.Texture(
                    name: try shown.value("name").string(), x: try shown.value("x").int(), y: try shown.value("y").int(),
                    width: try shown.value("width").int(), height: try shown.value("height").int(),
                    pageWidth: try shown.value("pageWidth").int(), pageHeight: try shown.value("pageHeight").int())
            }
            var color: RGBA8?
            if let value = optional(try drawn.value("color")) {
                color = try SceneSpelling.color(value)
            }
            draw = IntendedReport.Draw(
                index: try drawn.value("index").int(), batch: try drawn.value("batch").int(), quad: quad, texture: texture,
                color: color,
                blend: try SceneSpelling.named(try drawn.value("blend"), "blend", SceneSpelling.blend))
        }
        var reason: IntendedReport.Reason?
        if let why = optional(try members.value("reason")) {
            reason = try named(why, "reason")
        }
        var substitute: IntendedReport.Substitute?
        if let replaced = optional(try members.value("substitute")) {
            substitute = try named(replaced, "substitute")
        }
        // The state says again what `draw` and `reason` say: a drawn layer has a draw and no reason, an absent
        // one a reason and no draw.
        let stateValue = try members.value("state")
        let state = try stateValue.string()
        guard state == (draw == nil ? "absent" : "drawn"), (draw == nil) == (reason != nil) else {
            throw stateValue.failure("disagrees with draw and reason")
        }
        return IntendedReport.Layer(
            kind: try SceneSpelling.named(try members.value("kind"), "kind", SceneSpelling.kind),
            intensity: try members.value("intensity").float(), fill: try SceneSpelling.fill(try members.value("fill")),
            pose: try SceneSpelling.pose(try members.value("pose")), reason: reason, substitute: substitute, draw: draw)
    }

    private static func decodeBox(_ members: SceneMembers) throws(EngineError) -> PixelBox {
        PixelBox(
            minX: try members.value("minX").int(), minY: try members.value("minY").int(), maxX: try members.value("maxX").int(),
            maxY: try members.value("maxY").int())
    }

    /// A file beside the report. Whoever reads the report joins the name to the report's folder, and a report
    /// can be written by hand: a name that is not a plain file name (a separator, `..`) is refused here, so no
    /// reader opens or hashes a file anywhere else.
    private static func decodeFile(_ value: SceneValue) throws(EngineError) -> ObservedReport.File {
        let members = try value.members(exactly: ["file", "sha256"])
        let nameValue = try members.value("file")
        let name = try nameValue.string()
        guard GoldenCheck.fileStem(name) == name, name != ".", name != ".." else {
            throw nameValue.failure("expected a file name of letters, digits, '-', '_' and '.', beside the report")
        }
        return ObservedReport.File(file: name, sha256: try members.value("sha256").string())
    }

    private static func decodeObserved(_ value: SceneValue) throws(EngineError) -> ObservedReport {
        let members = try value.members(exactly: ["gpu", "image", "idMap", "counters", "drawables", "probes", "regions", "difference"])
        let counters = try members.value("counters").members(
            exactly: ["renderPasses", "draws", "instances", "pipelineBinds", "textureBinds"])
        var drawables = [ObservedReport.Drawable]()
        for drawable in try members.value("drawables").elements() {
            let content = try drawable.members(exactly: ["id", "visiblePixels", "bounds", "footprintPixels", "hidden", "hiddenBy"])
            var hiddenBy = [ObservedReport.Occluder]()
            for occluder in try content.value("hiddenBy").elements() {
                let pair = try occluder.members(exactly: ["id", "pixels"])
                hiddenBy.append(ObservedReport.Occluder(id: try pair.value("id").string(), pixels: try pair.value("pixels").int()))
            }
            var bounds: PixelBox?
            if let box = try optional(try content.value("bounds"))?.members(exactly: ["minX", "minY", "maxX", "maxY"]) {
                bounds = try decodeBox(box)
            }
            drawables.append(ObservedReport.Drawable(
                id: try content.value("id").string(), visiblePixels: try content.value("visiblePixels").int(), bounds: bounds,
                footprintPixels: try content.value("footprintPixels").int(),
                hidden: try optional(try content.value("hidden"))?.double(), hiddenBy: hiddenBy))
        }
        var probes = [ObservedReport.Probe]()
        for probe in try members.value("probes").elements() {
            let content = try probe.members(exactly: ["x", "y", "color", "id"])
            probes.append(ObservedReport.Probe(
                x: try content.value("x").int(), y: try content.value("y").int(),
                color: try SceneSpelling.color(try content.value("color")), id: try optional(try content.value("id"))?.string()))
        }
        var regions = [ObservedReport.Region]()
        for region in try members.value("regions").elements() {
            let content = try region.members(exactly: ["x", "y", "width", "height", "pixels", "min", "max", "mean", "uniform"])
            let meanValue = try content.value("mean")
            var mean = [Double]()
            for channel in try meanValue.elements() {
                mean.append(try channel.double())
            }
            guard mean.count == 4 else { throw meanValue.failure("expected 4 channels, found \(mean.count)") }
            regions.append(ObservedReport.Region(
                x: try content.value("x").int(), y: try content.value("y").int(), width: try content.value("width").int(),
                height: try content.value("height").int(), pixels: try content.value("pixels").int(),
                min: try SceneSpelling.color(try content.value("min")), max: try SceneSpelling.color(try content.value("max")),
                mean: mean, uniform: try content.value("uniform").bool()))
        }
        var difference: ImageDifference?
        if let content = try optional(try members.value("difference"))?.members(exactly: [
            "tier", "passed", "pixelCount", "pixelsOverTypical", "maximumDelta", "flipMean", "flipPercentile99", "regions",
            "omittedRegions",
        ]) {
            var found = [ImageDifference.Region]()
            for region in try content.value("regions").elements() {
                let box = try region.members(exactly: ["minX", "minY", "maxX", "maxY", "pixels", "maximumDelta"])
                found.append(ImageDifference.Region(
                    box: try decodeBox(box), pixels: try box.value("pixels").int(), maximumDelta: try box.value("maximumDelta").int()))
            }
            let tierValue = try content.value("tier")
            let tier = try tierValue.string()
            guard ["exact", "near", "flip"].contains(tier) else { throw tierValue.failure("unknown tier \"\(tier)\"") }
            difference = ImageDifference(
                tier: tier, passed: try content.value("passed").bool(), pixelCount: try content.value("pixelCount").int(),
                pixelsOverTypical: try content.value("pixelsOverTypical").int(), maximumDelta: try content.value("maximumDelta").int(),
                flipMean: try content.value("flipMean").double(), flipPercentile99: try content.value("flipPercentile99").double(),
                regions: found, omittedRegions: try content.value("omittedRegions").int())
        }
        return ObservedReport(
            gpu: try members.value("gpu").string(), image: try decodeFile(try members.value("image")),
            idMap: try decodeFile(try members.value("idMap")),
            counters: ObservedReport.Counters(
                renderPasses: try counters.value("renderPasses").int(), draws: try counters.value("draws").int(),
                instances: try counters.value("instances").int(), pipelineBinds: try counters.value("pipelineBinds").int(),
                textureBinds: try counters.value("textureBinds").int()),
            drawables: drawables, probes: probes, regions: regions, difference: difference)
    }

    /// The rules a report holds beyond its shape: the legend is complete (`mapId` is the place in draw order
    /// plus 1 and every id is one drawable's), every layer tile names a layer of the frame's lists and each
    /// layer's `listed` is the number of its tiles listed (HE-146), and an observed half has one entry per
    /// drawable, in order.
    static func check(_ report: FrameReport) throws(HarnessError) {
        var seen = Set<String>()
        let intended = report.intended
        var listed = (ground: [Int](repeating: 0, count: intended.tileLayers.count), overlays: [Int](repeating: 0, count: intended.overlayLayers.count))
        for (index, drawable) in intended.drawables.enumerated() {
            let path = "intended.drawables[\(index)]"
            guard drawable.mapId == index + 1 else {
                throw .invalidReport(path: "\(path).mapId", reason: "expected \(index + 1), the place in draw order plus 1")
            }
            guard seen.insert(drawable.id).inserted else {
                throw .invalidReport(path: "\(path).id", reason: "duplicate id \"\(drawable.id)\"")
            }
            guard let tile = ReportID(drawable.id)?.layerTile else { continue }
            let count = tile.overlay ? listed.overlays.count : listed.ground.count
            guard tile.layer < count else {
                let list = tile.overlay ? "overlayLayers" : "tileLayers"
                throw .invalidReport(path: "\(path).id", reason: "names layer \(tile.layer) of \(count) in \(list)")
            }
            if tile.overlay {
                listed.overlays[tile.layer] += 1
            } else {
                listed.ground[tile.layer] += 1
            }
        }
        for (list, counts, found) in [("tileLayers", intended.tileLayers, listed.ground), ("overlayLayers", intended.overlayLayers, listed.overlays)] {
            for (place, (layer, tiles)) in zip(counts, found).enumerated() where layer.listed != tiles {
                throw .invalidReport(
                    path: "intended.\(list)[\(place)].listed", reason: "expected \(tiles), the drawables that name the layer")
            }
        }
        if let observed = report.observed {
            guard observed.drawables.map(\.id) == report.intended.drawables.map(\.id) else {
                throw .invalidReport(path: "observed.drawables", reason: "not one entry per intended drawable, in its order")
            }
        }
    }
}
