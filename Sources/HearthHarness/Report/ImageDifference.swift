import HearthEngine

/// Which tolerance judges a difference.
public enum DifferenceTier: Sendable, Equatable {
    /// No difference at all.
    case exact
    /// The catalogue's near-exact rule: 2/255 on 99.9% of pixels, 8/255 on all.
    case near
    /// FLIP's mean and 99th percentile against the caller's limits, at the paper's viewing condition.
    case flip(FLIPThreshold)

    public var name: String {
        switch self {
        case .exact: "exact"
        case .near: "near"
        case .flip: "flip"
        }
    }

    /// The per-channel difference above which a pixel belongs to a region: the tier's typical delta (the
    /// near-exact one on the FLIP tier, which has none of its own).
    public var regionDelta: Int {
        self == .exact ? NearExactTolerance.exact.typicalDelta : NearExactTolerance.catalogue.typicalDelta
    }
}

/// What two images of one size differ by: the near-exact numbers, FLIP's mean and 99th percentile, and where
/// the worst differences are (E-RPT-6).
public struct ImageDifference: Sendable, Equatable {
    /// A connected group of pixels over the tier's typical delta.
    public struct Region: Sendable, Equatable {
        public var box: PixelBox
        public var pixels: Int
        /// The largest per-channel difference inside it.
        public var maximumDelta: Int

        public init(box: PixelBox, pixels: Int, maximumDelta: Int) {
            self.box = box
            self.pixels = pixels
            self.maximumDelta = maximumDelta
        }
    }

    /// The most regions a difference lists.
    public static let regionLimit = 8

    public var tier: String
    public var passed: Bool
    public var pixelCount: Int
    public var pixelsOverTypical: Int
    public var maximumDelta: Int
    public var flipMean: Double
    public var flipPercentile99: Double
    /// The worst regions: by largest difference, then by size, then top row first and left first.
    public var regions: [Region]
    /// How many further regions there are.
    public var omittedRegions: Int

    public init(
        tier: String, passed: Bool, pixelCount: Int, pixelsOverTypical: Int, maximumDelta: Int, flipMean: Double,
        flipPercentile99: Double, regions: [Region], omittedRegions: Int
    ) {
        self.tier = tier
        self.passed = passed
        self.pixelCount = pixelCount
        self.pixelsOverTypical = pixelsOverTypical
        self.maximumDelta = maximumDelta
        self.flipMean = flipMean
        self.flipPercentile99 = flipPercentile99
        self.regions = regions
        self.omittedRegions = omittedRegions
    }

    /// Compares `actual` with `reference`. Throws `GoldenError.sizeMismatch` for images of two sizes.
    public static func compare(
        _ actual: PixelImage, _ reference: PixelImage, tier: DifferenceTier
    ) throws(GoldenError) -> ImageDifference {
        let tolerance: NearExactTolerance = tier == .exact ? .exact : .catalogue
        let near = try NearExact.compare(actual, reference, tolerance: tolerance)
        let flip = try FLIP.compare(actual, reference)
        var passed = near.passed
        if case .flip(let threshold) = tier {
            passed = flip.passes(threshold)
        }
        let found = regions(actual, reference, over: tier.regionDelta)
        return ImageDifference(
            tier: tier.name, passed: passed, pixelCount: near.pixelCount, pixelsOverTypical: near.pixelsOverTypical,
            maximumDelta: near.maximumDelta, flipMean: flip.mean, flipPercentile99: flip.percentile99,
            regions: Array(found.prefix(regionLimit)), omittedRegions: max(0, found.count - regionLimit))
    }

    /// Every 8-connected group of pixels whose largest channel difference is over `delta`, ranked: largest
    /// difference first, then most pixels, then top row first and left first. The images are of one size.
    static func regions(_ actual: PixelImage, _ reference: PixelImage, over delta: Int) -> [Region] {
        let (width, height) = (actual.width, actual.height)
        let (a, e) = (actual.bytes, reference.bytes)
        var deltas = [Int](repeating: 0, count: width * height)
        for pixel in deltas.indices {
            for channel in 0..<4 {
                deltas[pixel] = max(deltas[pixel], abs(Int(a[pixel * 4 + channel]) - Int(e[pixel * 4 + channel])))
            }
        }
        var seen = [Bool](repeating: false, count: deltas.count)
        var found = [Region]()
        var stack = [Int]()
        for start in deltas.indices where deltas[start] > delta && !seen[start] {
            var region = Region(
                box: PixelBox(minX: start % width, minY: start / width, maxX: start % width, maxY: start / width),
                pixels: 0, maximumDelta: 0)
            seen[start] = true
            stack.append(start)
            while let pixel = stack.popLast() {
                let (x, y) = (pixel % width, pixel / width)
                region.pixels += 1
                region.maximumDelta = max(region.maximumDelta, deltas[pixel])
                region.box.include(x: x, y: y)
                for ny in max(0, y - 1)...min(height - 1, y + 1) {
                    for nx in max(0, x - 1)...min(width - 1, x + 1) {
                        let neighbour = ny * width + nx
                        if deltas[neighbour] > delta && !seen[neighbour] {
                            seen[neighbour] = true
                            stack.append(neighbour)
                        }
                    }
                }
            }
            found.append(region)
        }
        return found.sorted { a, b in
            if a.maximumDelta != b.maximumDelta { return a.maximumDelta > b.maximumDelta }
            if a.pixels != b.pixels { return a.pixels > b.pixels }
            if a.box.minY != b.box.minY { return a.box.minY < b.box.minY }
            return a.box.minX < b.box.minX
        }
    }
}
