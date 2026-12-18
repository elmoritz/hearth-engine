import Foundation
import HearthEngine

/// Queries on a report's intended half (E-RPT-7), in target pixels: a drawable is where its draws' quads are, no
/// slop, no hit shape. What the consumer's hits answer is the engine's `Picking`, which `hearth-harness pick` asks
/// beside these when the frame is at hand (HE-146); a report holds the hits but is no second picker.
extension FrameReport {
    /// The drawable of this id, culled or not.
    public func entry(id: String) -> IntendedReport.Drawable? {
        intended.drawables.first { $0.id == id }
    }

    /// The drawables with a draw covering the point, the front one first. A culled drawable is under no point.
    public func entries(atX x: Float, y: Float) -> [IntendedReport.Drawable] {
        intended.drawables.reversed().filter { drawable in
            !drawable.culled && drawable.quads.contains { QuadGeometry.contains($0, x: x, y: y) }
        }
    }

    /// The drawables whose bounds overlap the rectangle with an area, the front one first. A culled drawable is
    /// in no region; a rectangle without area holds none.
    public func entries(in rect: PixelRect) -> [IntendedReport.Drawable] {
        intended.drawables.reversed().filter { drawable in
            guard !drawable.culled, let bounds = drawable.bounds else { return false }
            return min(bounds.maxX, rect.x + rect.width) > max(bounds.minX, rect.x)
                && min(bounds.maxY, rect.y + rect.height) > max(bounds.minY, rect.y)
        }
    }

    /// What the observed half says of the drawable of this id, when there is one.
    public func observation(id: String) -> ObservedReport.Drawable? {
        observed?.drawables.first { $0.id == id }
    }
}

/// A report in at most 64 KB, whatever the scene (E-RPT-7): counts, and lists of at most `listLimit` entries
/// that say how many they left out. A texture name is cut at `nameLimit` scalars and marked.
public struct ReportSummary: Sendable, Equatable {
    public static let format = "hearth.frame-report-summary"
    /// Version 2 (report version 4, HE-146) adds the scene's camera, which the summary's scene spells as the
    /// report's does, and the frame's layers with their counts.
    public static let version = 2
    /// The catalogue's bound on the encoded summary.
    public static let byteLimit = 65_536
    public static let listLimit = 16
    public static let nameLimit = 64

    /// A list cut to `listLimit` entries.
    public struct Capped<Element: Sendable & Equatable>: Sendable, Equatable {
        public var listed: [Element]
        public var omitted: Int

        public init(_ all: [Element]) {
            listed = Array(all.prefix(ReportSummary.listLimit))
            omitted = all.count - listed.count
        }
    }

    public struct Band: Sendable, Equatable {
        /// The band of the order key; nil for drawables without a key.
        public var band: Int?
        public var drawables: Int
    }

    public struct Texture: Sendable, Equatable {
        public var name: String
        public var truncated: Bool
        public var draws: Int
    }

    public struct Hidden: Sendable, Equatable {
        public var id: String
        public var hidden: Double
    }

    public var scene: FrameReport.Scene
    public var observed: Bool
    public var drawables: Int
    public var layers: Int
    public var absentLayers: Int
    public var draws: Int
    public var batchCount: Int
    /// Drawables with visible pixels; nil without an observed half.
    public var visible: Int?
    /// Culled drawables by reason, in `CulledReason.allCases` order.
    public var culled: [Int]
    /// The frame's layers, ground and overlay, with what the engine walked and culled of each.
    public var tileLayers: Capped<IntendedReport.LayerCulling>
    public var overlayLayers: Capped<IntendedReport.LayerCulling>
    /// Drawables per band, unkeyed first, then by band.
    public var bands: Capped<Band>
    /// Textures by the draws that sample them, the most first, then by name.
    public var textures: Capped<Texture>
    public var batches: Capped<IntendedReport.Batch>
    /// The drawables hidden the most, then in draw order. Empty without an observed half.
    public var mostHidden: Capped<Hidden>

    public init(_ report: FrameReport) {
        let all = report.intended.drawables
        // Every string a summary holds is bounded, the scene's too.
        scene = report.scene
        scene.name = Self.cut(scene.name)
        scene.view = Self.cut(scene.view)
        scene.sha256 = Self.cut(scene.sha256)
        observed = report.observed != nil
        drawables = all.count
        layers = all.reduce(0) { $0 + $1.layers.count }
        let drawn = all.flatMap { $0.layers.compactMap(\.draw) }
        draws = drawn.count
        absentLayers = layers - draws
        batchCount = report.intended.batches.count
        visible = report.observed.map { $0.drawables.filter { $0.visiblePixels > 0 }.count }
        culled = IntendedReport.CulledReason.allCases.map { reason in all.filter { $0.culledReason == reason }.count }
        tileLayers = Capped(report.intended.tileLayers)
        overlayLayers = Capped(report.intended.overlayLayers)
        var perBand = [Int?: Int]()
        for drawable in all {
            perBand[drawable.order?.band, default: 0] += 1
        }
        // Unkeyed drawables first, then the bands in order: nil sorts below every band.
        bands = Capped(perBand.sorted { ($0.key ?? .min, $0.key == nil ? 0 : 1) < ($1.key ?? .min, $1.key == nil ? 0 : 1) }
            .map { Band(band: $0.key, drawables: $0.value) })
        var perTexture = [String: Int]()
        for draw in drawn {
            if let texture = draw.texture {
                perTexture[texture.name, default: 0] += 1
            }
        }
        textures = Capped(perTexture.sorted { $0.value != $1.value ? $0.value > $1.value : SceneJSON.keyPrecedes($0.key, $1.key) }
            .map { entry in
                Texture(
                    name: Self.cut(entry.key), truncated: entry.key.unicodeScalars.count > ReportSummary.nameLimit,
                    draws: entry.value)
            })
        batches = Capped(report.intended.batches)
        let hidden = (report.observed?.drawables ?? []).enumerated().compactMap { index, drawable -> (Int, Hidden)? in
            guard let fraction = drawable.hidden, fraction > 0 else { return nil }
            return (index, Hidden(id: Self.cut(drawable.id), hidden: fraction))
        }
        mostHidden = Capped(hidden.sorted { $0.1.hidden != $1.1.hidden ? $0.1.hidden > $1.1.hidden : $0.0 < $1.0 }.map(\.1))
    }

    /// The first `nameLimit` scalars of `text`.
    static func cut(_ text: String) -> String {
        var kept = String.UnicodeScalarView()
        kept.append(contentsOf: text.unicodeScalars.prefix(nameLimit))
        return String(kept)
    }

    /// The canonical bytes: at most `byteLimit`, for any report.
    public func encoded() -> Data {
        func capped<Element>(_ list: Capped<Element>, _ element: (Element) -> SceneJSON) -> SceneJSON {
            .object(["listed": .array(list.listed.map(element)), "omitted": .int(list.omitted)])
        }
        let reasons = IntendedReport.CulledReason.allCases
        let json = SceneJSON.object([
            "format": .string(ReportSummary.format),
            "version": .int(ReportSummary.version),
            "scene": FrameReportCodec.encode(scene),
            "observed": .bool(observed),
            "counts": .object([
                "drawables": .int(drawables), "layers": .int(layers), "absentLayers": .int(absentLayers), "draws": .int(draws),
                "batches": .int(batchCount), "visible": visible.map { .int($0) } ?? .null,
            ]),
            "culled": .object(Dictionary(uniqueKeysWithValues: zip(reasons, culled).map { ($0.rawValue, SceneJSON.int($1)) })),
            "tileLayers": capped(tileLayers, FrameReportCodec.encode),
            "overlayLayers": capped(overlayLayers, FrameReportCodec.encode),
            "bands": capped(bands) { .object(["band": $0.band.map { .int($0) } ?? .null, "drawables": .int($0.drawables)]) },
            "textures": capped(textures) {
                .object(["name": .string($0.name), "truncated": .bool($0.truncated), "draws": .int($0.draws)])
            },
            "batches": capped(batches) {
                .object([
                    "first": .int($0.first), "count": .int($0.count), "blend": .string(SceneSpelling.blend($0.blend)),
                    "stage": .string($0.textured ? "textured" : "solid"), "textures": .int($0.textures.count),
                ])
            },
            "mostHidden": capped(mostHidden) { .object(["id": .string($0.id), "hidden": .double($0.hidden)]) },
        ])
        return Data(json.written())
    }
}
