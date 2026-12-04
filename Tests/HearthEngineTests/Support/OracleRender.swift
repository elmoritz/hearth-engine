#if os(macOS)
import Foundation

@testable import HearthEngine
@testable import HearthHarness

/// The two answers of Decisions D1, as the Blender oracle (E-COL-5) measures them: where a frame is composited.
///
/// The product is `.linearLight` (provisional). `.displayValues` is drawn for the measurement only, through what
/// the engine already has: pages flagged linear, so their bytes are read as they are, and the output encode
/// off (`RenderOptions.Controls`). It lives in the test target because D1 is open: when it is decided the case
/// that lost is deleted here, and the engine has no second space to remove.
enum CompositingOption: String, CaseIterable, Sendable {
    /// D1-A: colours are decoded, composited in linear light and encoded once.
    case linearLight = "A"
    /// D1-B: the encoded bytes are composited as they are.
    case displayValues = "B"

    var space: String {
        switch self {
        case .linearLight: "linear light"
        case .displayValues: "display values"
        }
    }

    /// A straight colour in the form this option composites and reads back. A's is the engine's
    /// `RGBA8.premultiplied()`; B's multiplies the encoded bytes, which is pitfall 2.9 as a rule of its own.
    func premultiplied(_ straight: RGBA8) -> RGBA8 {
        switch self {
        case .linearLight:
            return straight.premultiplied()
        case .displayValues:
            func channel(_ value: UInt8) -> UInt8 {
                UInt8((Double(value) * Double(straight.a) / 255).rounded())
            }
            return RGBA8(channel(straight.r), channel(straight.g), channel(straight.b), straight.a)
        }
    }

    /// A straight image premultiplied pixel by pixel.
    func premultiplied(_ straight: PixelImage) -> PixelImage {
        var out = straight
        for y in 0..<straight.height {
            for x in 0..<straight.width {
                // An opaque pixel is itself under either rule; most of an image is opaque or clear.
                if let pixel = straight[x, y], pixel.a != 255 {
                    out.set(x: x, y: y, to: premultiplied(pixel))
                }
            }
        }
        return out
    }

    /// `pixel` over `background`, both in this option's premultiplied form, by this option's rule. A's is the
    /// harness's `composited(over:)`; B's is `rgb + (1 - a) * background` on the bytes, clamped as the target
    /// clamps (a glow holds light beyond its coverage).
    func composited(_ pixel: RGBA8, over background: RGBA8) -> RGBA8 {
        switch self {
        case .linearLight:
            return pixel.composited(over: background)
        case .displayValues:
            let rest = 1 - Double(pixel.a) / 255
            func channel(_ source: UInt8, _ below: UInt8) -> UInt8 {
                UInt8(min(255, (Double(source) + rest * Double(below)).rounded()))
            }
            return RGBA8(
                channel(pixel.r, background.r), channel(pixel.g, background.g), channel(pixel.b, background.b),
                UInt8((Double(pixel.a) + rest * Double(background.a)).rounded()))
        }
    }

    /// An image over a field of `background`, pixel by pixel.
    func composited(_ image: PixelImage, over background: RGBA8) -> PixelImage {
        var out = image
        for y in 0..<image.height {
            for x in 0..<image.width {
                // Under either rule an opaque pixel covers and a clear one leaves the background as it is; most
                // of a sprite's canvas is one or the other.
                if let pixel = image[x, y], pixel.a != 255 {
                    out.set(x: x, y: y, to: pixel == .clear ? background : composited(pixel, over: background))
                }
            }
        }
        return out
    }

    /// Straight texels as the page this option samples: sRGB under A (decoded before the multiply by alpha),
    /// linear under B (read as they are). The bytes are the same.
    func page(_ straight: PixelImage) -> TextureSource {
        .bytes(KTX2File(colorSpace: self == .linearLight ? .sRGB : .linear, alpha: .straight, levels: [straight]).encode())
    }

    /// The product's options under A; under B the scene is written to the target as it is.
    var renderOptions: RenderOptions {
        var options = RenderOptions()
        options.controls.outputEncode = self == .linearLight
        return options
    }
}

/// A frame drawn under an answer of D1.
enum OracleRender {
    /// `frame` drawn by a renderer of its own that holds `pages` (straight texels by texture name) as this
    /// option's pages. Under B every colour of the frame must come from a page: a solid colour and a clear
    /// colour other than black or clear are decoded on their way into the scene.
    static func render(
        _ frame: FrameDescription, target: RenderTarget, pages: [String: PixelImage], option: CompositingOption,
        restrictions: GPURestrictions = .none
    ) async throws -> (image: PixelImage, counters: GPUCounters) {
        let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
        for (name, texels) in pages.sorted(by: { $0.key < $1.key }) {
            _ = try await renderer.textures.load(TextureID(name), from: option.page(texels))
        }
        let image = try renderer.render(frame, target: target, options: option.renderOptions)
        return (image, renderer.counters)
    }
}

/// One oracle scene drawn under one answer of D1 and compared with Blender's render of it.
struct OracleMeasurement: Sendable, Equatable {
    var scene: String
    var option: CompositingOption
    /// FLIP at `OracleComparison.pixelsPerDegree`.
    var mean: Double
    var percentile99: Double
    /// Pixels by their largest channel difference (alpha included): equal, up to 2/255, up to 8, up to 24, more.
    var histogram: [Int]

    /// Whether it meets the catalogue's thresholds.
    var meets: Bool {
        mean <= OracleComparison.threshold.mean && percentile99 <= OracleComparison.threshold.percentile99
    }
}

/// The comparison of E-COL-5, its report and the sheets the owner is shown.
enum OracleComparison {
    /// The catalogue's thresholds, quoted once: FLIP mean at most 0.02, 99th percentile at most 0.15 (proposed).
    static let threshold = FLIPThreshold(mean: 0.02, percentile99: 0.15)
    /// The viewing condition of the paper, which is also the phone floor's at 30 cm (E-GOLD-6).
    static let pixelsPerDegree = FLIP.referencePixelsPerDegree
    static let histogramBounds = [0, 2, 8, 24]
    static let histogramKeys = ["exact", "within2", "within8", "within24", "over24"]

    /// A stored reference as a report names it: never approved by anything but its record (E-PROOF-1).
    struct Stored: Sendable, Equatable {
        var file: String
        var sha256: String
        var approved: Bool
    }

    /// One scene of a report: its size, its stored reference and what was measured under each option.
    struct Scene: Sendable, Equatable {
        var name: String
        var width: Int
        var height: Int
        var reference: Stored
        var answers: [OracleMeasurement]
    }

    /// The stored reference at `path` under `root`: its hash, and whether `ReferenceApproval` finds it approved.
    static func stored(_ path: String, under root: URL) throws -> Stored {
        let url = root.appendingPathComponent(path)
        return Stored(
            file: path, sha256: ReferenceView.sha256(try Data(contentsOf: url)),
            approved: ReferenceApproval.status(of: url, at: path).isApproved)
    }

    static func histogram(_ rendered: PixelImage, _ reference: PixelImage) -> [Int] {
        var counts = [Int](repeating: 0, count: histogramBounds.count + 1)
        let (a, b) = (rendered.bytes, reference.bytes)
        for pixel in 0..<min(a.count, b.count) / 4 {
            var largest = 0
            for channel in 0..<4 {
                largest = max(largest, abs(Int(a[pixel * 4 + channel]) - Int(b[pixel * 4 + channel])))
            }
            counts[histogramBounds.firstIndex { largest <= $0 } ?? histogramBounds.count] += 1
        }
        return counts
    }

    /// `rendered` against `reference`, both in `option`'s premultiplied form: FLIP reads their rgb, which is
    /// each over black by that option's rule. Throws `GoldenError.sizeMismatch` for images of two sizes.
    static func measure(
        scene: String, option: CompositingOption, rendered: PixelImage, reference: PixelImage
    ) throws -> (measurement: OracleMeasurement, map: PixelImage) {
        let result = try FLIP.compare(rendered, reference, pixelsPerDegree: pixelsPerDegree)
        let measurement = OracleMeasurement(
            scene: scene, option: option, mean: result.mean, percentile99: result.percentile99,
            histogram: histogram(rendered, reference))
        return (measurement, result.mapImage)
    }

    /// The measurement as a file: canonical JSON through the scene file's writer, no date and no host. It has
    /// no reader: it is evidence for a person and for the ticket that follows D1.
    static func report(kit: String, scenes: [Scene]) -> [UInt8] {
        SceneJSON.object([
            "id": .string("E-COL-5"),
            "kit": .string(kit),
            "pixelsPerDegree": .double(pixelsPerDegree),
            "thresholds": .object(["mean": .double(threshold.mean), "percentile99": .double(threshold.percentile99)]),
            "scenes": .array(scenes.map { scene in
                .object([
                    "name": .string(scene.name),
                    "width": .int(scene.width),
                    "height": .int(scene.height),
                    "reference": .object([
                        "file": .string(scene.reference.file), "sha256": .string(scene.reference.sha256),
                        "approved": .bool(scene.reference.approved),
                    ]),
                    "answers": .array(scene.answers.map { answer in
                        .object([
                            "answer": .string(answer.option.rawValue),
                            "space": .string(answer.option.space),
                            "mean": .double(answer.mean),
                            "percentile99": .double(answer.percentile99),
                            "meets": .bool(answer.meets),
                            "histogram": .object(Dictionary(uniqueKeysWithValues: zip(histogramKeys, answer.histogram.map { SceneJSON.int($0) }))),
                        ])
                    }),
                ])
            }),
        ]).written()
    }

    /// One row of a sheet: what Blender rendered, what the engine drew and where they differ, under one option.
    struct Row: Sendable {
        var option: CompositingOption
        /// Both in the option's premultiplied form.
        var reference: PixelImage
        var rendered: PixelImage
        /// The FLIP map, opaque.
        var map: PixelImage
    }

    /// The comparison as one opaque picture over `background`: a row per option, and in it the reference, the
    /// render and the FLIP map side by side. Each row is composited by its own option's rule: what Blender's
    /// straight pixels look like over a background differs by rule, and that difference is D1, so there is no
    /// panel the rows could share. Throws `GoldenError.sizeMismatch` unless every panel has one size.
    static func sheet(_ rows: [Row], over background: ReviewBackground) throws -> PixelImage {
        // No row is no picture: an image has no side of 0, and its initialiser says so.
        let (width, height) = (rows.first?.reference.width ?? 0, rows.first?.reference.height ?? 0)
        var bytes = [UInt8]()
        bytes.reserveCapacity(width * 3 * height * rows.count * 4)
        for row in rows {
            let panels = [
                row.option.composited(row.reference, over: background.color),
                row.option.composited(row.rendered, over: background.color), row.map,
            ]
            for panel in panels {
                try NearExact.requireSameSize(panel, rows[0].reference)
            }
            for y in 0..<height {
                for panel in panels {
                    bytes += panel.bytes[(y * width * 4)..<((y + 1) * width * 4)]
                }
            }
        }
        return try PixelImage(width: width * 3, height: height * rows.count, bytes: bytes)
    }
}
#endif
