import Foundation
import HearthEngine

/// Which tier of the golden-image method judges a comparison.
public enum GoldenTier: Sendable, Equatable {
    /// Analytic and same-configuration tests.
    case nearExact(NearExactTolerance)
    /// Art-level and cross-configuration tests.
    case flip(FLIPThreshold, pixelsPerDegree: Double)
}

public struct GoldenOutcome: Sendable, Equatable {
    public let passed: Bool
    /// The measured values, for the failure message.
    public let summary: String
    /// The files written. Empty when the comparison passed.
    public let artifacts: [URL]
}

/// One golden comparison. A failure leaves the actual image, the expected one and the difference map (the FLIP
/// map on the FLIP tier) as PNG files in the directory the caller names; a pass writes nothing.
///
/// The comparison reads the images as they are (premultiplied readbacks). The two image files are for a person,
/// so they are written in straight alpha (`PixelImage.unpremultiplied()`): they are not the compared bytes.
public enum GoldenCheck {
    public static func check(
        _ actual: PixelImage,
        against expected: PixelImage,
        tier: GoldenTier,
        name: String,
        artifactDirectory: URL
    ) throws(GoldenError) -> GoldenOutcome {
        let (passed, summary, map, mapSuffix) = try measure(actual, against: expected, tier: tier)
        if passed {
            return GoldenOutcome(passed: true, summary: summary, artifacts: [])
        }
        let stem = fileStem(name)
        var written = [URL]()
        do {
            try FileManager.default.createDirectory(at: artifactDirectory, withIntermediateDirectories: true)
            // The two images in straight alpha, as PNG defines it; the map is data and opaque.
            let files = [("actual", actual.unpremultiplied()), ("expected", expected.unpremultiplied()), (mapSuffix, map)]
            for (suffix, image) in files {
                let url = artifactDirectory.appendingPathComponent("\(stem).\(suffix).png")
                try Data(PNGEncoder.encode(image)).write(to: url)
                written.append(url)
            }
        } catch {
            throw .artifactWriteFailed("\(artifactDirectory.path): \(error.localizedDescription)")
        }
        return GoldenOutcome(passed: false, summary: summary, artifacts: written)
    }

    /// The negative control of a golden test (D22 rule 3, E-PROOF-3): the comparison `check` makes, run on an
    /// image rendered with the feature broken. `how` declares how it was broken and is quoted in the summary.
    ///
    /// The outcome passes only when the comparison fails: a broken feature the comparison cannot tell from the
    /// working one proves that the golden test proves nothing. A control's failed comparison is what was asked
    /// for, so no evidence file is written. Throws `undeclaredControl` when `how` says nothing, and whatever the
    /// comparison throws.
    public static func control(
        _ broken: PixelImage,
        against expected: PixelImage,
        tier: GoldenTier,
        breaking how: String
    ) throws(GoldenError) -> GoldenOutcome {
        guard how.contains(where: { !$0.isWhitespace }) else { throw .undeclaredControl }
        let measured = try measure(broken, against: expected, tier: tier)
        let verdict = measured.passed ? "still passes the comparison, which therefore proves nothing" : "fails the comparison, as it must"
        return GoldenOutcome(passed: !measured.passed, summary: "control (\(how)) \(verdict): \(measured.summary)", artifacts: [])
    }

    /// One comparison on its tier: whether it passed, the measured values and the difference map with the
    /// suffix its file gets.
    static func measure(
        _ actual: PixelImage, against expected: PixelImage, tier: GoldenTier
    ) throws(GoldenError) -> (passed: Bool, summary: String, map: PixelImage, mapSuffix: String) {
        switch tier {
        case .nearExact(let tolerance):
            let result = try NearExact.compare(actual, expected, tolerance: tolerance)
            let summary = "near-exact: largest difference \(result.maximumDelta)/255, "
                + "\(result.pixelsOverTypical) of \(result.pixelCount) pixels over \(tolerance.typicalDelta)/255"
            return (result.passed, summary, try NearExact.differenceMap(actual, expected), "diff")
        case .flip(let threshold, let pixelsPerDegree):
            let result = try FLIP.compare(actual, expected, pixelsPerDegree: pixelsPerDegree)
            let summary = "FLIP: mean \(result.mean) (limit \(threshold.mean)), "
                + "99th percentile \(result.percentile99) (limit \(threshold.percentile99))"
            return (result.passes(threshold), summary, result.mapImage, "flip")
        }
    }

    /// A file name made of the name's ASCII letters, digits, `-`, `_` and `.`; anything else becomes `-`.
    static func fileStem(_ name: String) -> String {
        let safe = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        let kept = String(name.map { safe.contains($0) ? $0 : "-" })
        return kept.isEmpty ? "golden" : kept
    }
}
