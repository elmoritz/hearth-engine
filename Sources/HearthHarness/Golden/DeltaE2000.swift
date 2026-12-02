import Foundation
import HearthEngine

/// CIEDE2000, the colour difference the catalogue judges colour neutrality by (E-COL-2).
///
/// The formula of Sharma, Wu and Dalal (2005), with unit weights. Bytes are read as sRGB display values and
/// taken to CIE L*a*b* against the white of the sRGB matrix (D65); alpha is ignored.
public enum DeltaE2000 {
    public struct Lab: Sendable, Equatable {
        public var l: Double
        public var a: Double
        public var b: Double

        public init(l: Double, a: Double, b: Double) {
            self.l = l
            self.a = a
            self.b = b
        }
    }

    /// What two images differ by, pixel for pixel.
    public struct Result: Sendable, Equatable {
        public let maximum: Double
        public let mean: Double
        /// The first pixel with the largest difference.
        public let worstX: Int
        public let worstY: Int

        public init(maximum: Double, mean: Double, worstX: Int, worstY: Int) {
            self.maximum = maximum
            self.mean = mean
            self.worstX = worstX
            self.worstY = worstY
        }
    }

    public static func lab(_ color: RGBA8) -> Lab {
        let table = FLIP.linearFromSRGB
        let value = FLIP.lab(linear: (table[Int(color.r)], table[Int(color.g)], table[Int(color.b)]))
        return Lab(l: value.0, a: value.1, b: value.2)
    }

    public static func difference(_ first: RGBA8, _ second: RGBA8) -> Double {
        difference(lab(first), lab(second))
    }

    public static func difference(_ first: Lab, _ second: Lab) -> Double {
        let chroma1 = (first.a * first.a + first.b * first.b).squareRoot()
        let chroma2 = (second.a * second.a + second.b * second.b).squareRoot()
        let meanChroma7 = pow((chroma1 + chroma2) / 2, 7)
        let g = 0.5 * (1 - (meanChroma7 / (meanChroma7 + pow(25, 7))).squareRoot())
        let a1 = (1 + g) * first.a
        let a2 = (1 + g) * second.a
        let c1 = (a1 * a1 + first.b * first.b).squareRoot()
        let c2 = (a2 * a2 + second.b * second.b).squareRoot()
        let h1 = hue(first.b, a1)
        let h2 = hue(second.b, a2)
        let achromatic = c1 * c2 == 0

        let deltaL = second.l - first.l
        let deltaC = c2 - c1
        var deltaHue = 0.0
        if !achromatic {
            deltaHue = h2 - h1
            if deltaHue > 180 {
                deltaHue -= 360
            } else if deltaHue < -180 {
                deltaHue += 360
            }
        }
        let deltaH = 2 * (c1 * c2).squareRoot() * sin(radians(deltaHue / 2))

        let meanL = (first.l + second.l) / 2
        let meanC = (c1 + c2) / 2
        var meanHue = h1 + h2
        if !achromatic {
            if abs(h1 - h2) <= 180 {
                meanHue = (h1 + h2) / 2
            } else if h1 + h2 < 360 {
                meanHue = (h1 + h2 + 360) / 2
            } else {
                meanHue = (h1 + h2 - 360) / 2
            }
        }
        let t = 1 - 0.17 * cos(radians(meanHue - 30)) + 0.24 * cos(radians(2 * meanHue))
            + 0.32 * cos(radians(3 * meanHue + 6)) - 0.20 * cos(radians(4 * meanHue - 63))
        let deltaTheta = 30 * exp(-pow((meanHue - 275) / 25, 2))
        let meanC7 = pow(meanC, 7)
        let rc = 2 * (meanC7 / (meanC7 + pow(25, 7))).squareRoot()
        let lightness = (meanL - 50) * (meanL - 50)
        let sl = 1 + 0.015 * lightness / (20 + lightness).squareRoot()
        let sc = 1 + 0.045 * meanC
        let sh = 1 + 0.015 * meanC * t
        let rt = -sin(radians(2 * deltaTheta)) * rc
        let l = deltaL / sl
        let c = deltaC / sc
        let h = deltaH / sh
        return max(0, l * l + c * c + h * h + rt * c * h).squareRoot()
    }

    /// The differences of two images of one size. Throws `sizeMismatch` otherwise.
    public static func compare(_ actual: PixelImage, _ expected: PixelImage) throws(GoldenError) -> Result {
        guard actual.width == expected.width, actual.height == expected.height else {
            throw .sizeMismatch(
                actualWidth: actual.width, actualHeight: actual.height, expectedWidth: expected.width,
                expectedHeight: expected.height)
        }
        var maximum = 0.0
        var sum = 0.0
        var worst = 0
        let a = actual.bytes
        let e = expected.bytes
        for pixel in 0..<actual.pixelCount {
            let i = pixel * 4
            // Equal bytes are equal colours: most pixels of a neutral pipeline take this path.
            guard a[i] != e[i] || a[i + 1] != e[i + 1] || a[i + 2] != e[i + 2] else { continue }
            let value = difference(RGBA8(a[i], a[i + 1], a[i + 2]), RGBA8(e[i], e[i + 1], e[i + 2]))
            sum += value
            if value > maximum {
                maximum = value
                worst = pixel
            }
        }
        return Result(
            maximum: maximum, mean: sum / Double(actual.pixelCount), worstX: worst % actual.width,
            worstY: worst / actual.width)
    }

    /// The hue angle in degrees, in `0..<360`; 0 for a colour without chroma.
    private static func hue(_ b: Double, _ a: Double) -> Double {
        guard a != 0 || b != 0 else { return 0 }
        let degrees = atan2(b, a) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }

    private static func radians(_ degrees: Double) -> Double {
        degrees * .pi / 180
    }
}
