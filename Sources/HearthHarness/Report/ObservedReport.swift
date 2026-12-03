import Foundation
import HearthEngine

/// The id map of a frame: per pixel the `mapId` of the topmost drawable, 0 where there is none. It is the id
/// image of a capture (`IDColor`), and is stored as that image.
public struct IDMap: Sendable, Equatable {
    public let width: Int
    public let height: Int
    /// Row-major, top row first.
    public let ids: [Int]

    /// Reads an id image: each pixel's 24-bit id.
    public init(image: PixelImage) {
        width = image.width
        height = image.height
        let bytes = image.bytes
        ids = stride(from: 0, to: bytes.count, by: 4).map { offset in
            IDColor.id(of: RGBA8(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3]))
        }
    }

    /// The id at a pixel, or nil outside the map.
    public subscript(x: Int, y: Int) -> Int? {
        guard x >= 0, x < width, y >= 0, y < height else { return nil }
        return ids[y * width + x]
    }
}

/// Where a point lies against the quads the engine rasterises.
public enum QuadGeometry {
    /// Whether the point is covered by a quad given as its corners top-left, top-right, bottom-left,
    /// bottom-right, drawn as the two triangles the engine draws. An axis-aligned quad (mirrored or not) follows
    /// the rasteriser's rule: its left and top edges are inside, its right and bottom edges are not. A turned one
    /// counts a point on an edge as inside.
    public static func contains(_ quad: [IntendedReport.Point], x: Float, y: Float) -> Bool {
        guard quad.count == 4 else { return false }
        let (a, b, c, d) = (quad[0], quad[1], quad[2], quad[3])
        if a.y == b.y, c.y == d.y, a.x == c.x, b.x == d.x {
            return x >= min(a.x, b.x) && x < max(a.x, b.x) && y >= min(a.y, c.y) && y < max(a.y, c.y)
        }
        return inside(a, b, c, x, y) || inside(b, d, c, x, y)
    }

    private static func inside(
        _ a: IntendedReport.Point, _ b: IntendedReport.Point, _ c: IntendedReport.Point, _ x: Float, _ y: Float
    ) -> Bool {
        func edge(_ p: IntendedReport.Point, _ q: IntendedReport.Point) -> Double {
            (Double(q.x) - Double(p.x)) * (Double(y) - Double(p.y)) - (Double(q.y) - Double(p.y)) * (Double(x) - Double(p.x))
        }
        let (e0, e1, e2) = (edge(a, b), edge(b, c), edge(c, a))
        return (e0 >= 0 && e1 >= 0 && e2 >= 0) || (e0 <= 0 && e1 <= 0 && e2 <= 0)
    }
}

/// A box of whole pixels, both ends included.
public struct PixelBox: Sendable, Equatable {
    public var minX: Int
    public var minY: Int
    public var maxX: Int
    public var maxY: Int

    public init(minX: Int, minY: Int, maxX: Int, maxY: Int) {
        self.minX = minX
        self.minY = minY
        self.maxX = maxX
        self.maxY = maxY
    }

    mutating func include(x: Int, y: Int) {
        minX = min(minX, x)
        minY = min(minY, y)
        maxX = max(maxX, x)
        maxY = max(maxY, y)
    }
}

/// The observed half: what the id map and the image say the frame drew (E-RPT-4, -5, -6). Everything in it is
/// measured on the CPU from those two, so each rule is tested on a synthetic map and proven on a real one.
public struct ObservedReport: Sendable, Equatable {
    /// A file written beside the report, by name, and the SHA-256 of its bytes.
    public struct File: Sendable, Equatable {
        public var file: String
        public var sha256: String

        public init(file: String, sha256: String) {
            self.file = file
            self.sha256 = sha256
        }
    }

    /// What the frame cost, as `GPUCounters` counted it.
    public struct Counters: Sendable, Equatable {
        public var renderPasses: Int
        public var draws: Int
        public var instances: Int
        public var pipelineBinds: Int
        public var textureBinds: Int

        public init(renderPasses: Int, draws: Int, instances: Int, pipelineBinds: Int, textureBinds: Int) {
            self.renderPasses = renderPasses
            self.draws = draws
            self.instances = instances
            self.pipelineBinds = pipelineBinds
            self.textureBinds = textureBinds
        }

        public init(_ counters: GPUCounters) {
            self.init(
                renderPasses: counters.renderPasses, draws: counters.draws, instances: counters.instances,
                pipelineBinds: counters.pipelineBinds, textureBinds: counters.textureBinds)
        }
    }

    public struct Occluder: Sendable, Equatable {
        public var id: String
        public var pixels: Int

        public init(id: String, pixels: Int) {
            self.id = id
            self.pixels = pixels
        }
    }

    public struct Drawable: Sendable, Equatable {
        public var id: String
        /// Pixels of the id map that name it.
        public var visiblePixels: Int
        /// The box of those pixels; nil when there is none.
        public var bounds: PixelBox?
        /// Pixel centres on the target inside the quads of its drawn layers that are not glows.
        public var footprintPixels: Int
        /// The fraction of the footprint where the id map names a later drawable; nil without a footprint. An
        /// upper bound for a sprite with transparent texels inside its quad: a transparent corner under a later
        /// sprite counts as hidden.
        public var hidden: Double?
        /// Who hides it, the most pixels first, then in draw order.
        public var hiddenBy: [Occluder]

        public init(id: String, visiblePixels: Int, bounds: PixelBox?, footprintPixels: Int, hidden: Double?, hiddenBy: [Occluder]) {
            self.id = id
            self.visiblePixels = visiblePixels
            self.bounds = bounds
            self.footprintPixels = footprintPixels
            self.hidden = hidden
            self.hiddenBy = hiddenBy
        }
    }

    /// One pixel of the framebuffer, exactly as read back, and the drawable the id map names there.
    public struct Probe: Sendable, Equatable {
        public var x: Int
        public var y: Int
        public var color: RGBA8
        public var id: String?

        public init(x: Int, y: Int, color: RGBA8, id: String?) {
            self.x = x
            self.y = y
            self.color = color
            self.id = id
        }
    }

    /// The colours of a rectangle of the framebuffer, clipped to the target.
    public struct Region: Sendable, Equatable {
        public var x: Int
        public var y: Int
        public var width: Int
        public var height: Int
        public var pixels: Int
        /// The least and the greatest value of each channel.
        public var min: RGBA8
        public var max: RGBA8
        /// The mean of each channel, in bytes.
        public var mean: [Double]
        /// Whether every pixel is one colour.
        public var uniform: Bool

        public init(x: Int, y: Int, width: Int, height: Int, pixels: Int, min: RGBA8, max: RGBA8, mean: [Double], uniform: Bool) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.pixels = pixels
            self.min = min
            self.max = max
            self.mean = mean
            self.uniform = uniform
        }
    }

    /// The device the frame was drawn on.
    public var gpu: String
    public var image: File
    public var idMap: File
    public var counters: Counters
    /// One per drawable of the intended half, in its order.
    public var drawables: [Drawable]
    public var probes: [Probe]
    public var regions: [Region]
    public var difference: ImageDifference?

    public init(
        gpu: String, image: File, idMap: File, counters: Counters, drawables: [Drawable], probes: [Probe] = [],
        regions: [Region] = [], difference: ImageDifference? = nil
    ) {
        self.gpu = gpu
        self.image = image
        self.idMap = idMap
        self.counters = counters
        self.drawables = drawables
        self.probes = probes
        self.regions = regions
        self.difference = difference
    }

    /// The two files of a frame as a report names them: `<stem>.png` and `<stem>.ids.png`, each with the hash
    /// of the image as `PNGEncoder` writes it.
    public static func files(stem: String, image: PixelImage, idImage: PixelImage) -> (image: File, idMap: File) {
        (
            File(file: "\(stem).png", sha256: ReferenceView.sha256(PNGEncoder.encode(image))),
            File(file: "\(stem).ids.png", sha256: ReferenceView.sha256(PNGEncoder.encode(idImage)))
        )
    }

    /// Measures a frame: per drawable its visible pixels and their box, its footprint and who hides how much of
    /// it. `files` are the two images as they are stored beside the report (`files(stem:image:idImage:)`).
    ///
    /// Throws `sizeMismatch` when the map or the image is not the target's size, and `unknownMapID` for an id
    /// the intended half has no drawable for.
    public static func measure(
        scene: FrameReport.Scene, intended: IntendedReport, idImage: PixelImage, image: PixelImage, gpu: String,
        counters: Counters, files: (image: File, idMap: File)
    ) throws(HarnessError) -> ObservedReport {
        let (width, height) = (scene.target.width, scene.target.height)
        for candidate in [idImage, image] where candidate.width != width || candidate.height != height {
            throw .sizeMismatch(width: candidate.width, height: candidate.height, expectedWidth: width, expectedHeight: height)
        }
        let map = IDMap(image: idImage)
        let count = intended.drawables.count
        var visible = [Int](repeating: 0, count: count)
        var boxes = [PixelBox?](repeating: nil, count: count)
        for (pixel, id) in map.ids.enumerated() where id != 0 {
            guard id <= count else { throw .unknownMapID(id) }
            let (x, y) = (pixel % width, pixel / width)
            visible[id - 1] += 1
            if boxes[id - 1] == nil {
                boxes[id - 1] = PixelBox(minX: x, minY: y, maxX: x, maxY: y)
            }
            boxes[id - 1]?.include(x: x, y: y)
        }
        var drawables = [Drawable]()
        for (index, drawable) in intended.drawables.enumerated() {
            // The footprint: where its surfaces are drawn. A glow covers nothing and has none.
            let quads = drawable.layers.compactMap { $0.kind == .glow ? nil : $0.draw?.quad }
            var footprint = 0
            var hiders = [Int: Int]()
            if let bounds = IntendedReport.Bounds(of: quads.flatMap { $0 }) {
                let columns = clipped(bounds.minX, bounds.maxX, limit: width)
                let rows = clipped(bounds.minY, bounds.maxY, limit: height)
                for y in rows {
                    for x in columns where quads.contains(where: { QuadGeometry.contains($0, x: Float(x) + 0.5, y: Float(y) + 0.5) }) {
                        footprint += 1
                        let top = map.ids[y * width + x]
                        if top > drawable.mapId {
                            hiders[top, default: 0] += 1
                        }
                    }
                }
            }
            let hiddenBy = hiders.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .map { Occluder(id: intended.drawables[$0.key - 1].id, pixels: $0.value) }
            let hidden = footprint == 0 ? nil : Double(hiders.values.reduce(0, +)) / Double(footprint)
            drawables.append(Drawable(
                id: drawable.id, visiblePixels: visible[index], bounds: boxes[index], footprintPixels: footprint,
                hidden: hidden, hiddenBy: hiddenBy))
        }
        return ObservedReport(gpu: gpu, image: files.image, idMap: files.idMap, counters: counters, drawables: drawables)
    }

    /// The pixels of one axis whose centres can lie between `low` and `high`, inside `0..<limit`.
    static func clipped(_ low: Float, _ high: Float, limit: Int) -> Range<Int> {
        let first = Int(max(0, min(Float(limit), low.rounded(.down))))
        let last = Int(max(0, min(Float(limit), high.rounded(.up))))
        return first..<max(first, last)
    }

    /// The part of `start..<start + length` inside `0..<limit`, for any integers: a sum past `Int`'s range is
    /// the end of the axis it runs toward, never a trap.
    static func span(from start: Int, length: Int, limit: Int) -> Range<Int> {
        let low = min(max(start, 0), limit)
        let (end, overflow) = start.addingReportingOverflow(length)
        let high = overflow ? (length > 0 ? limit : 0) : min(max(end, 0), limit)
        return low..<max(low, high)
    }

    /// The pixel of `image` at (`x`, `y`) exactly as it is, and the drawable `idImage` names there.
    public static func probe(
        x: Int, y: Int, image: PixelImage, idImage: PixelImage?, intended: IntendedReport?
    ) throws(HarnessError) -> Probe {
        guard let color = image[x, y] else { throw .outsideTarget("pixel (\(x), \(y))") }
        var id: String?
        if let idImage, let intended, let top = IDMap(image: idImage)[x, y], top >= 1, top <= intended.drawables.count {
            id = intended.drawables[top - 1].id
        }
        return Probe(x: x, y: y, color: color, id: id)
    }

    /// The colours of the rectangle at (`x`, `y`) of `width` by `height` pixels, clipped to the image.
    public static func region(x: Int, y: Int, width: Int, height: Int, image: PixelImage) throws(HarnessError) -> Region {
        let columns = span(from: x, length: width, limit: image.width)
        let rows = span(from: y, length: height, limit: image.height)
        guard !columns.isEmpty, !rows.isEmpty else {
            throw .outsideTarget("region (\(x), \(y), \(width), \(height))")
        }
        var low = [UInt8](repeating: 255, count: 4)
        var high = [UInt8](repeating: 0, count: 4)
        var sums = [Int](repeating: 0, count: 4)
        let bytes = image.bytes
        for row in rows {
            for column in columns {
                for channel in 0..<4 {
                    let value = bytes[(row * image.width + column) * 4 + channel]
                    low[channel] = min(low[channel], value)
                    high[channel] = max(high[channel], value)
                    sums[channel] += Int(value)
                }
            }
        }
        let pixels = columns.count * rows.count
        return Region(
            x: columns.lowerBound, y: rows.lowerBound, width: columns.count, height: rows.count, pixels: pixels,
            min: RGBA8(low[0], low[1], low[2], low[3]), max: RGBA8(high[0], high[1], high[2], high[3]),
            mean: sums.map { Double($0) / Double(pixels) }, uniform: low == high)
    }
}
