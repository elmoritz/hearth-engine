import Foundation
import HearthEngine

/// The thresholds of the art-level tier: the mean FLIP error and a cap on its 99th percentile.
public struct FLIPThreshold: Sendable, Equatable {
    public var mean: Double
    public var percentile99: Double

    public init(mean: Double, percentile99: Double) {
        self.mean = mean
        self.percentile99 = percentile99
    }
}

public struct FLIPResult: Sendable, Equatable {
    public let width: Int
    public let height: Int
    /// The error per pixel, in `[0, 1]`, row-major.
    public let map: [Double]
    public let mean: Double
    /// Nearest-rank 99th percentile of `map`.
    public let percentile99: Double
    /// `map` as a grey image: the artifact kept on failure.
    public let mapImage: PixelImage

    public func passes(_ threshold: FLIPThreshold) -> Bool {
        mean <= threshold.mean && percentile99 <= threshold.percentile99
    }
}

/// LDR-FLIP (Andersson et al., "FLIP: A Difference Evaluator for Alternating Images", 2020), implemented from the
/// paper: a contrast-sensitivity filter in an opponent space, a Hunt-adjusted HyAB colour difference, and an edge
/// and point feature difference that amplifies it.
///
/// The RGB channels are read as sRGB display values; alpha is ignored. Borders replicate the edge pixel.
public enum FLIP {
    /// The viewing condition of the paper: a 0.7 m wide, 3840 px monitor seen from 0.7 m.
    public static let referencePixelsPerDegree = pixelsPerDegree(distanceMetres: 0.7, pixelsPerMetre: 3840 / 0.7)

    /// The viewing conditions the filters are defined for. Below it the kernels degenerate (at 0 every image
    /// filters to black and nothing can fail); above it they outgrow any image the engine can hold.
    public static let supportedPixelsPerDegree: ClosedRange<Double> = 1...1024

    /// Throws `invalidPixelsPerDegree` for a value outside `supportedPixelsPerDegree`; NaN is outside it.
    static func requireSupported(pixelsPerDegree: Double) throws(GoldenError) {
        guard supportedPixelsPerDegree.contains(pixelsPerDegree) else {
            throw .invalidPixelsPerDegree("\(pixelsPerDegree)")
        }
    }

    public static func pixelsPerDegree(distanceMetres: Double, pixelsPerMetre: Double) -> Double {
        distanceMetres * pixelsPerMetre * Double.pi / 180
    }

    public static func compare(
        _ actual: PixelImage,
        _ expected: PixelImage,
        pixelsPerDegree: Double = referencePixelsPerDegree
    ) throws(GoldenError) -> FLIPResult {
        try requireSupported(pixelsPerDegree: pixelsPerDegree)
        try NearExact.requireSameSize(actual, expected)
        let width = actual.width
        let height = actual.height
        let count = actual.pixelCount
        let reference = opponent(expected)
        let test = opponent(actual)

        // Colour pipeline. The filters are applied separably: the same sums as `convolve` with the dense kernels,
        // at a twentieth of the multiplications on an image the size of an oracle scene.
        let filters = separableSpatialFilters(pixelsPerDegree)
        // The per-pixel stages read their planes through raw buffers, for the reason `filter` gives.
        var buffers = [UnsafeMutablePointer<Double>]()
        defer {
            for buffer in buffers {
                buffer.deallocate()
            }
        }
        func raw(_ plane: [Double]) -> UnsafeMutablePointer<Double> {
            let buffer = UnsafeMutablePointer<Double>.allocate(capacity: count)
            buffer.initialize(from: plane, count: count)
            buffers.append(buffer)
            return buffer
        }
        let r0 = raw(filter(reference[0], width, height, filters[0]))
        let r1 = raw(filter(reference[1], width, height, filters[1]))
        let r2 = raw(filter(reference[2], width, height, filters[2]))
        let t0 = raw(filter(test[0], width, height, filters[0]))
        let t1 = raw(filter(test[1], width, height, filters[1]))
        let t2 = raw(filter(test[2], width, height, filters[2]))
        let maximum = pow(hyab(hunt(lab(linear: (0, 1, 0))), hunt(lab(linear: (0, 0, 1)))), colourExponent)
        // The colour error per pixel, written over the first plane once it has been read.
        var i = 0
        while i < count {
            let r = hunt(lab(linear: clampedLinear(r0[i], r1[i], r2[i])))
            let t = hunt(lab(linear: clampedLinear(t0[i], t1[i], t2[i])))
            r0[i] = redistribute(pow(hyab(r, t), colourExponent), maximum: maximum)
            i += 1
        }
        let colour = r0

        // Feature pipeline, on the unfiltered achromatic channel scaled to [0, 1].
        let detectors = separableFeatureDetectors(pixelsPerDegree)
        let referenceLuma = reference[0].map { ($0 + 16) / 116 }
        let testLuma = test[0].map { ($0 + 16) / 116 }
        func magnitude(_ luma: [Double], _ filters: (x: SeparableFilter, y: SeparableFilter)) -> UnsafeMutablePointer<Double> {
            let dx = raw(filter(luma, width, height, filters.x))
            let dy = raw(filter(luma, width, height, filters.y))
            var i = 0
            while i < count {
                dx[i] = (dx[i] * dx[i] + dy[i] * dy[i]).squareRoot()
                i += 1
            }
            return dx
        }
        let referenceEdges = magnitude(referenceLuma, detectors.edge)
        let testEdges = magnitude(testLuma, detectors.edge)
        let referencePoints = magnitude(referenceLuma, detectors.point)
        let testPoints = magnitude(testLuma, detectors.point)

        let errors = raw([Double](repeating: 0, count: count))
        var image = expected
        var total = 0.0
        i = 0
        while i < count {
            let difference = max(abs(referenceEdges[i] - testEdges[i]), abs(referencePoints[i] - testPoints[i]))
            let feature = min(1, pow(difference / 2.0.squareRoot(), featureExponent))
            let error = min(1, max(0, pow(colour[i], 1 - feature)))
            errors[i] = error
            total += error
            let grey = UInt8((error * 255).rounded())
            image.set(x: i % width, y: i / width, to: RGBA8(grey, grey, grey))
            i += 1
        }
        let map = [Double](UnsafeBufferPointer(start: errors, count: count))
        let sorted = map.sorted()
        let rank = (count * 99 + 99) / 100  // nearest rank: the smallest value with 99% of the values at or below it
        return FLIPResult(
            width: width, height: height, map: map, mean: total / Double(count),
            percentile99: sorted[max(0, rank - 1)], mapImage: image)
    }

    // MARK: Constants of the paper

    static let colourExponent = 0.7
    static let featureExponent = 0.5
    static let colourKnee = 0.4
    static let colourKneeTarget = 0.95
    static let featureWidthDegrees = 0.082

    // MARK: Colour spaces

    /// Linear RGB to CIE XYZ (D65), the matrix of the reference implementation.
    static let toXYZ: [[Double]] = [
        [10_135_552.0 / 24_577_794.0, 8_788_810.0 / 24_577_794.0, 4_435_075.0 / 24_577_794.0],
        [2_613_072.0 / 12_288_897.0, 8_788_810.0 / 12_288_897.0, 887_015.0 / 12_288_897.0],
        [1_425_312.0 / 73_733_382.0, 8_788_810.0 / 73_733_382.0, 70_074_185.0 / 73_733_382.0],
    ]
    static let fromXYZ: [[Double]] = inverse(toXYZ)
    /// XYZ of linear white: what every XYZ value is normalised by.
    static let white: [Double] = toXYZ.map { $0[0] + $0[1] + $0[2] }
    static let linearFromSRGB: [Double] = (0..<256).map { value in
        let c = Double(value) / 255
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    static func inverse(_ m: [[Double]]) -> [[Double]] {
        let a = m[0][0], b = m[0][1], c = m[0][2]
        let d = m[1][0], e = m[1][1], f = m[1][2]
        let g = m[2][0], h = m[2][1], i = m[2][2]
        let determinant = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
        return [
            [(e * i - f * h) / determinant, (c * h - b * i) / determinant, (b * f - c * e) / determinant],
            [(f * g - d * i) / determinant, (a * i - c * g) / determinant, (c * d - a * f) / determinant],
            [(d * h - e * g) / determinant, (b * g - a * h) / determinant, (a * e - b * d) / determinant],
        ]
    }

    /// A 3x3 matrix, row by row, and a triple: the forms the per-pixel code reads. Unoptimised, an element of an
    /// array of arrays costs two calls, and a megapixel comparison reads these matrices sixty million times.
    typealias Matrix = (Double, Double, Double, Double, Double, Double, Double, Double, Double)

    static func rows(_ m: [[Double]]) -> Matrix {
        (m[0][0], m[0][1], m[0][2], m[1][0], m[1][1], m[1][2], m[2][0], m[2][1], m[2][2])
    }

    static let toXYZRows = rows(toXYZ)
    static let fromXYZRows = rows(fromXYZ)
    static let whitePoint = (white[0], white[1], white[2])

    static func multiply(_ m: [[Double]], _ v: (Double, Double, Double)) -> (Double, Double, Double) {
        multiply(rows(m), v)
    }

    static func multiply(_ m: Matrix, _ v: (Double, Double, Double)) -> (Double, Double, Double) {
        (m.0 * v.0 + m.1 * v.1 + m.2 * v.2, m.3 * v.0 + m.4 * v.1 + m.5 * v.2, m.6 * v.0 + m.7 * v.1 + m.8 * v.2)
    }

    /// The image as three planes of the opponent space YCxCz.
    static func opponent(_ image: PixelImage) -> [[Double]] {
        let count = image.pixelCount
        let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: count * 4)
        let table = UnsafeMutablePointer<Double>.allocate(capacity: 256)
        let planes = UnsafeMutablePointer<Double>.allocate(capacity: count * 3)
        defer {
            bytes.deallocate()
            table.deallocate()
            planes.deallocate()
        }
        bytes.initialize(from: image.bytes, count: count * 4)
        table.initialize(from: linearFromSRGB, count: 256)
        let matrix = toXYZRows
        let white = whitePoint
        var i = 0
        while i < count {
            let xyz = multiply(matrix, (table[Int(bytes[i * 4])], table[Int(bytes[i * 4 + 1])], table[Int(bytes[i * 4 + 2])]))
            let x = xyz.0 / white.0, y = xyz.1 / white.1, z = xyz.2 / white.2
            planes[i] = 116 * y - 16
            planes[count + i] = 500 * (x - y)
            planes[2 * count + i] = 200 * (y - z)
            i += 1
        }
        return (0..<3).map { [Double](UnsafeBufferPointer(start: planes + $0 * count, count: count)) }
    }

    /// One YCxCz value back in linear RGB, clamped to `[0, 1]`.
    static func clampedLinear(_ luma: Double, _ cx: Double, _ cz: Double) -> (Double, Double, Double) {
        let white = whitePoint
        let y = (luma + 16) / 116
        let x = cx / 500 + y
        let z = y - cz / 200
        let rgb = multiply(fromXYZRows, (x * white.0, y * white.1, z * white.2))
        return (min(1, max(0, rgb.0)), min(1, max(0, rgb.1)), min(1, max(0, rgb.2)))
    }

    static func lab(linear rgb: (Double, Double, Double)) -> (Double, Double, Double) {
        let white = whitePoint
        let xyz = multiply(toXYZRows, rgb)
        func f(_ t: Double) -> Double {
            let delta = 6.0 / 29.0
            return t > delta * delta * delta ? cbrt(t) : t / (3 * delta * delta) + 4.0 / 29.0
        }
        let x = f(xyz.0 / white.0), y = f(xyz.1 / white.1), z = f(xyz.2 / white.2)
        return (116 * y - 16, 500 * (x - y), 200 * (y - z))
    }

    /// The Hunt effect: chroma scales with lightness.
    static func hunt(_ lab: (Double, Double, Double)) -> (Double, Double, Double) {
        (lab.0, 0.01 * lab.0 * lab.1, 0.01 * lab.0 * lab.2)
    }

    static func hyab(_ p: (Double, Double, Double), _ q: (Double, Double, Double)) -> Double {
        let da = p.1 - q.1
        let db = p.2 - q.2
        return abs(p.0 - q.0) + (da * da + db * db).squareRoot()
    }

    /// Maps `[0, maximum]` to `[0, 1]`, giving most of the range to the errors below the knee.
    static func redistribute(_ error: Double, maximum: Double) -> Double {
        let knee = colourKnee * maximum
        if error < knee {
            return colourKneeTarget / knee * error
        }
        return colourKneeTarget + (error - knee) / (maximum - knee) * (1 - colourKneeTarget)
    }

    // MARK: Filters

    /// The contrast sensitivity functions' parameters (a1, b1, a2, b2): achromatic, red-green, blue-yellow.
    static let spatialParameters: [(Double, Double, Double, Double)] = [
        (1, 0.0047, 0, 1e-5), (1, 0.0053, 0, 1e-5), (34.1, 0.04, 13.5, 0.025),
    ]

    /// Three standard deviations of the widest of them, in pixels.
    static func spatialRadius(_ pixelsPerDegree: Double) -> Int {
        Int((3 * (0.04 / (2 * Double.pi * Double.pi)).squareRoot() * pixelsPerDegree).rounded(.up))
    }

    /// The contrast sensitivity functions as normalised kernels: achromatic, red-green, blue-yellow.
    static func spatialFilters(_ pixelsPerDegree: Double) -> (kernels: [[Double]], radius: Int) {
        let radius = spatialRadius(pixelsPerDegree)
        let side = 2 * radius + 1
        var kernels = [[Double]]()
        for (a1, b1, a2, b2) in spatialParameters {
            var kernel = [Double](repeating: 0, count: side * side)
            var sum = 0.0
            for y in -radius...radius {
                for x in -radius...radius {
                    let d2 = Double(x * x + y * y) / (pixelsPerDegree * pixelsPerDegree)
                    let value = a1 * (Double.pi / b1).squareRoot() * exp(-Double.pi * Double.pi * d2 / b1)
                        + a2 * (Double.pi / b2).squareRoot() * exp(-Double.pi * Double.pi * d2 / b2)
                    kernel[(y + radius) * side + x + radius] = value
                    sum += value
                }
            }
            kernels.append(kernel.map { $0 / sum })
        }
        return (kernels, radius)
    }

    /// First (edge) and second (point) derivatives of a Gaussian, in x and in y. In each kernel the positive
    /// weights sum to 1 and the negative ones to -1.
    static func featureDetectors(
        _ pixelsPerDegree: Double
    ) -> (edge: (x: [Double], y: [Double]), point: (x: [Double], y: [Double]), radius: Int) {
        let deviation = 0.5 * featureWidthDegrees * pixelsPerDegree
        let radius = Int((3 * deviation).rounded(.up))
        let side = 2 * radius + 1
        func kernel(_ weight: (Double, Double) -> Double) -> [Double] {
            var values = [Double](repeating: 0, count: side * side)
            var positive = 0.0
            var negative = 0.0
            for y in -radius...radius {
                for x in -radius...radius {
                    let gauss = exp(-Double(x * x + y * y) / (2 * deviation * deviation))
                    let value = weight(Double(x), Double(y)) * gauss
                    values[(y + radius) * side + x + radius] = value
                    if value > 0 {
                        positive += value
                    } else {
                        negative -= value
                    }
                }
            }
            return values.map { $0 > 0 ? $0 / positive : ($0 < 0 ? $0 / negative : 0) }
        }
        let variance = deviation * deviation
        return (
            edge: (kernel { x, _ in -x }, kernel { _, y in -y }),
            point: (kernel { x, _ in x * x / variance - 1 }, kernel { _, y in y * y / variance - 1 }),
            radius: radius
        )
    }

    // MARK: Separable filtering

    /// A filter as a sum of terms, each a kernel along x times a kernel along y (both `2 * radius + 1` long):
    /// the dense kernel at (x, y) is the sum of `term.x[x] * term.y[y]`.
    struct SeparableFilter: Equatable {
        struct Term: Equatable {
            var x: [Double]
            var y: [Double]
        }

        var terms: [Term]
        var radius: Int
    }

    /// `spatialFilters` in separable form, per channel. A contrast sensitivity function is one Gaussian or the
    /// sum of two, and a Gaussian of the distance is a Gaussian of x times one of y; the normalisation of the
    /// dense kernel (its sum) goes into each term's x half.
    static func separableSpatialFilters(_ pixelsPerDegree: Double) -> [SeparableFilter] {
        let radius = spatialRadius(pixelsPerDegree)
        return spatialParameters.map { a1, b1, a2, b2 in
            var parts = [(weight: Double, gauss: [Double], sum: Double)]()
            for (a, b) in [(a1, b1), (a2, b2)] where a != 0 {
                let gauss = (-radius...radius).map { x in
                    exp(-Double.pi * Double.pi * Double(x * x) / (pixelsPerDegree * pixelsPerDegree) / b)
                }
                parts.append((a * (Double.pi / b).squareRoot(), gauss, gauss.reduce(0, +)))
            }
            let total = parts.reduce(0) { $0 + $1.weight * $1.sum * $1.sum }
            return SeparableFilter(
                terms: parts.map { part in
                    SeparableFilter.Term(x: part.gauss.map { $0 * part.weight / total }, y: part.gauss)
                },
                radius: radius)
        }
    }

    /// `featureDetectors` in separable form. Each is a polynomial of one axis times a Gaussian of the distance;
    /// its sign is the polynomial's, so normalising the positive and the negative weights of the dense kernel is
    /// normalising them along that axis, times the Gaussian of the other axis normalised to 1.
    static func separableFeatureDetectors(
        _ pixelsPerDegree: Double
    ) -> (edge: (x: SeparableFilter, y: SeparableFilter), point: (x: SeparableFilter, y: SeparableFilter), radius: Int) {
        let deviation = 0.5 * featureWidthDegrees * pixelsPerDegree
        let radius = Int((3 * deviation).rounded(.up))
        let gauss = (-radius...radius).map { exp(-Double($0 * $0) / (2 * deviation * deviation)) }
        let sum = gauss.reduce(0, +)
        let smooth = gauss.map { $0 / sum }
        func pair(_ weight: (Double) -> Double) -> (x: SeparableFilter, y: SeparableFilter) {
            let values = (-radius...radius).map { weight(Double($0)) * gauss[$0 + radius] }
            let positive = values.reduce(0) { $1 > 0 ? $0 + $1 : $0 }
            let negative = values.reduce(0) { $1 < 0 ? $0 - $1 : $0 }
            let along = values.map { $0 > 0 ? $0 / positive : ($0 < 0 ? $0 / negative : 0) }
            return (
                SeparableFilter(terms: [SeparableFilter.Term(x: along, y: smooth)], radius: radius),
                SeparableFilter(terms: [SeparableFilter.Term(x: smooth, y: along)], radius: radius)
            )
        }
        let variance = deviation * deviation
        return (edge: pair { -$0 }, point: pair { $0 * $0 / variance - 1 }, radius: radius)
    }

    /// `plane` filtered by `filter`: per term the rows along x, then the columns along y, added up. The border
    /// replicates the edge pixel on each axis, which is what `convolve` does with the dense kernel, so the two
    /// agree to rounding (the sums are taken in another order).
    ///
    /// The loops run over raw buffers: the gate's tests run unoptimised, where an array subscript costs a call,
    /// and an oracle scene is a megapixel under seven filters.
    static func filter(_ plane: [Double], _ width: Int, _ height: Int, _ filter: SeparableFilter) -> [Double] {
        let radius = filter.radius
        let side = 2 * radius + 1
        let count = width * height
        // What the raw loops below rely on. A plane of another size, or no size, is not filtered.
        guard width > 0, height > 0, radius >= 0, plane.count == count else { return plane }
        let source = UnsafeMutablePointer<Double>.allocate(capacity: count)
        source.initialize(from: plane, count: count)
        let line = UnsafeMutablePointer<Double>.allocate(capacity: width + 2 * radius)
        let rows = UnsafeMutablePointer<Double>.allocate(capacity: count)
        let kernel = UnsafeMutablePointer<Double>.allocate(capacity: side)
        let sums = UnsafeMutablePointer<Double>.allocate(capacity: count)
        defer {
            source.deallocate()
            line.deallocate()
            rows.deallocate()
            kernel.deallocate()
            sums.deallocate()
        }
        sums.initialize(repeating: 0, count: count)
        // A term whose kernels are not `side` long is no term of this filter.
        for term in filter.terms where term.x.count == side && term.y.count == side {
            // Along x: each row with its two ends repeated `radius` times, then the kernel slid over it.
            kernel.initialize(from: term.x, count: side)
            var y = 0
            while y < height {
                let row = y * width
                line.initialize(repeating: source[row], count: radius)
                (line + radius).initialize(from: source + row, count: width)
                (line + radius + width).initialize(repeating: source[row + width - 1], count: radius)
                var x = 0
                while x < width {
                    var sum = 0.0
                    var k = 0
                    while k < side {
                        sum += line[x + k] * kernel[k]
                        k += 1
                    }
                    rows[row + x] = sum
                    x += 1
                }
                y += 1
            }
            // Along y: each output row is the weighted sum of the filtered rows around it, the first and the
            // last standing in for those beyond the image.
            kernel.initialize(from: term.y, count: side)
            y = 0
            while y < height {
                let out = sums + y * width
                var k = 0
                while k < side {
                    let from = rows + min(height - 1, max(0, y + k - radius)) * width
                    let weight = kernel[k]
                    var x = 0
                    while x < width {
                        out[x] += from[x] * weight
                        x += 1
                    }
                    k += 1
                }
                y += 1
            }
        }
        return [Double](UnsafeBufferPointer(start: sums, count: count))
    }

    static func convolve(_ plane: [Double], _ width: Int, _ height: Int, _ kernel: [Double], _ radius: Int) -> [Double] {
        let side = 2 * radius + 1
        var out = [Double](repeating: 0, count: plane.count)
        for y in 0..<height {
            for x in 0..<width {
                var sum = 0.0
                for ky in -radius...radius {
                    let row = min(height - 1, max(0, y + ky)) * width
                    let kernelRow = (ky + radius) * side + radius
                    for kx in -radius...radius {
                        sum += plane[row + min(width - 1, max(0, x + kx))] * kernel[kernelRow + kx]
                    }
                }
                out[y * width + x] = sum
            }
        }
        return out
    }
}
