import CryptoKit
import Foundation
import HearthEngine

extension RGBA8 {
    /// `self` drawn over `background` as the engine draws it: premultiplied-over in linear light, encoded once.
    /// Both are colours the engine draws or reads back (sRGB-encoded, premultiplied in linear light).
    ///
    /// Over an opaque background the result is opaque, so no viewer has an alpha left to blend: a browser blends
    /// encoded values, which shows a partly transparent pixel darker than the engine draws it.
    public func composited(over background: RGBA8) -> RGBA8 {
        let coverage = Float(a) / 255
        let rest = 1 - coverage
        func channel(_ source: UInt8, _ below: UInt8) -> UInt8 {
            SRGB.byte(fromLinear: SRGB.linear(fromByte: source) + rest * SRGB.linear(fromByte: below))
        }
        let alpha = coverage + rest * (Float(background.a) / 255)
        return RGBA8(
            channel(r, background.r), channel(g, background.g), channel(b, background.b), UInt8((alpha * 255).rounded()))
    }
}

extension PixelImage {
    /// Whether every pixel has alpha 255.
    public var isOpaque: Bool {
        stride(from: 3, to: bytes.count, by: 4).allSatisfy { bytes[$0] == 255 }
    }

    /// The image drawn over a field of `background`, pixel by pixel (`RGBA8.composited(over:)`).
    public func composited(over background: RGBA8) -> PixelImage {
        var view = self
        for y in 0..<height {
            for x in 0..<width {
                if let pixel = self[x, y] {
                    view.set(x: x, y: y, to: pixel.composited(over: background))
                }
            }
        }
        return view
    }
}

/// A background a partly transparent reference is shown on to the person who approves it (HE-66).
public struct ReviewBackground: Sendable, Equatable {
    /// Opaque.
    public let color: RGBA8

    public init(_ r: UInt8, _ g: UInt8, _ b: UInt8) {
        color = RGBA8(r, g, b)
    }

    /// `#RRGGBB`, upper case.
    public var hex: String { "#" + hexDigits([color.r, color.g, color.b], uppercase: true) }

    /// What the review sheet says beside the image: `over #RRGGBB`.
    public var label: String { "over \(hex)" }

    public static let dark = ReviewBackground(0x1E, 0x23, 0x2B)
    public static let light = ReviewBackground(0xF3, 0xF2, 0xEE)
    /// The two the owner is shown, dark first. `scripts/references.py` refuses a view that holds others.
    public static let declared = [dark, light]
}

/// The files `ReferenceView.write` left.
public struct ReferenceViewFiles: Sendable, Equatable {
    /// The view file a gallery manifest names as `view`.
    public let view: URL
    /// The composites, in the order of `ReviewBackground.declared`. Empty for an opaque image.
    public let composites: [URL]
}

/// What the owner is shown of a stored reference image (D22 rule 1, HE-66).
///
/// An opaque reference is shown as stored. A partly transparent one is shown as two opaque composites, over
/// `ReviewBackground.dark` and `.light`: what the engine draws, whatever the viewer does with alpha. The view
/// file binds them to the stored file by its hash, and that hash stays the only one a gallery row and an
/// approval record carry. The stored file is the premultiplied readback, encoded; `write` makes a view for no
/// other bytes. A composite is a picture for a person and never a reference.
public enum ReferenceView {
    public static let schema = "hearth.reference-view/1"

    /// Writes the view of the reference stored as `reference` (the file's bytes), whose pixels as the engine
    /// composites them (the premultiplied readback) are `image`: `<stem>.view.json` and, unless the image is
    /// opaque, one `<stem>.over-RRGGBB.png` per declared background. `directory` lies outside `Tests/`.
    ///
    /// A stored reference is `PNGEncoder.encode(image)`, byte for byte (HE-66, Owner decision). For any other
    /// `reference` (a stale file beside a fresh render, the straight-alpha view, a composite) this throws
    /// `referenceMismatch` and writes nothing: a view shows the image whose hash it names, or does not exist.
    public static func write(
        _ image: PixelImage, storedAs reference: some DataProtocol, name: String, to directory: URL
    ) throws(GoldenError) -> ReferenceViewFiles {
        try write(image, storedAs: reference, name: name, to: directory, difference: nil)
    }

    /// The difference map a base view records (`ReferenceStore.writeBaseDiff`): the file it is written to beside
    /// the view, its bytes, and the SHA-256 of the stored file of the candidate it was measured against.
    struct Difference {
        let file: String
        let png: [UInt8]
        let candidateHash: String
    }

    /// `write`, and with a `difference` also its file and the view's `diff` entry, which names that file, its
    /// hash and the candidate's: the view then binds the map to the two images it is the difference of. The view
    /// file is written last, so a view never names a file that is not there.
    static func write(
        _ image: PixelImage, storedAs reference: some DataProtocol, name: String, to directory: URL, difference: Difference?
    ) throws(GoldenError) -> ReferenceViewFiles {
        let encoded = PNGEncoder.encode(image)
        guard reference.elementsEqual(encoded) else {
            throw .referenceMismatch(stored: sha256(reference), encoded: sha256(encoded))
        }
        let stem = GoldenCheck.fileStem(name)
        let backgrounds = image.isOpaque ? [] : ReviewBackground.declared
        let composites = backgrounds.map { background in
            Composite(
                background: background, file: "\(stem).over-\(background.hex.dropFirst()).png",
                png: PNGEncoder.encode(image.composited(over: background.color)))
        }
        let text = viewText(referenceHash: sha256(reference), composites: composites, difference: difference)
        let view = directory.appendingPathComponent("\(stem).view.json")
        var written = [URL]()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for composite in composites {
                let url = directory.appendingPathComponent(composite.file)
                try Data(composite.png).write(to: url)
                written.append(url)
            }
            if let difference {
                try Data(difference.png).write(to: directory.appendingPathComponent(difference.file))
            }
            try Data(text.utf8).write(to: view)
        } catch {
            throw .artifactWriteFailed("\(directory.path): \(error.localizedDescription)")
        }
        return ReferenceViewFiles(view: view, composites: written)
    }

    struct Composite {
        let background: ReviewBackground
        let file: String
        let png: [UInt8]
    }

    /// The view file: JSON with one spelling, keys sorted. Every value is ASCII without a quote or a backslash
    /// (hex digits, a file stem, `#`), so nothing needs escaping. `diff` is there only for a base view written
    /// with its difference; `scripts/references.py stage` holds a changed reference's diff to it.
    static func viewText(referenceHash: String, composites: [Composite], difference: Difference? = nil) -> String {
        let entries = composites.map { composite in
            "    {\"background\": \"\(composite.background.hex)\", \"file\": \"\(composite.file)\", "
                + "\"sha256\": \"\(sha256(composite.png))\"}"
        }
        let list = entries.isEmpty ? "[]" : "[\n" + entries.joined(separator: ",\n") + "\n  ]"
        let diff = difference.map { difference in
            "  \"diff\": {\"candidate_sha256\": \"\(difference.candidateHash)\", \"file\": \"\(difference.file)\", "
                + "\"sha256\": \"\(sha256(difference.png))\"},\n"
        }
        return "{\n  \"composites\": \(list),\n\(diff ?? "")  \"opaque\": \(composites.isEmpty),\n"
            + "  \"reference_sha256\": \"\(referenceHash)\",\n  \"schema\": \"\(schema)\"\n}\n"
    }

    /// SHA-256 of a file's bytes, as lowercase hex: what `shasum -a 256` prints.
    static func sha256(_ bytes: some DataProtocol) -> String {
        hexDigits(SHA256.hash(data: bytes), uppercase: false)
    }
}

private func hexDigits(_ bytes: some Sequence<UInt8>, uppercase: Bool) -> String {
    let digits = Array(uppercase ? "0123456789ABCDEF" : "0123456789abcdef")
    return String(bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0f)]] })
}
