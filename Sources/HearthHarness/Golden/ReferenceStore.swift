import Foundation
import HearthEngine

/// What `ReferenceStore.record` left: what a ticket's Evidence lists under *References*.
public struct StoredReference: Sendable, Equatable {
    /// The stored reference, `<stem>.png` in the store's reference folder.
    public let file: URL
    /// SHA-256 of that file's bytes, lowercase hex: the hash a gallery row and an approval record carry.
    public let sha256: String
    /// Its view (`ReferenceView.write`); `view.view` is what a gallery manifest names as `view`.
    public let view: ReferenceViewFiles
}

/// What `ReferenceStore.writeBaseDiff` left for a reference that changed: what its gallery manifest entry names
/// beside the candidate.
public struct BaseDifference: Sendable, Equatable {
    /// The view of the image at the base; `view.view` is what the manifest names as `old_view`.
    public let view: ReferenceViewFiles
    /// The difference map of the new image from the old one, `<stem>.at-base.diff.png` in the view folder: what
    /// the manifest names as `diff`.
    public let diff: URL
    /// Whether the new image is within the tier of the old one. The map is written either way.
    public let passed: Bool
    /// The measured values, as a comparison on that tier reports them.
    public let summary: String
}

/// Where stored reference images are written and read: the one way in and the one way out (E-GOLD-8).
///
/// A stored reference is the premultiplied readback, encoded by `PNGEncoder` (HE-66, Owner decision). `record`
/// writes that file and its view; `read` gives the image back; `writeBaseView` writes the view of the image a
/// changed reference replaced, and `writeBaseDiff` that view with the difference of the two images (HE-86).
/// Recording approves nothing: the file is a candidate until the owner approves it in the gallery (D22 rule 1).
///
/// The files a failed comparison leaves (`<stem>.actual.png`, `<stem>.expected.png`) are straight alpha, a
/// composite (`<stem>.over-RRGGBB.png`) is opaque and a difference map (`<stem>.diff.png`, `<stem>.flip.png`) is
/// a measurement: none is the image, and no function here takes or gives a
/// name that ends like one of them. Nor one that ends `.at-base`, the stem of a base view: the views of `x` at
/// the base and of a reference `x.at-base` would be the same files.
public struct ReferenceStore: Sendable, Equatable {
    /// The view folder by convention, relative to the repository: outside `Tests/`, a build product.
    public static let viewFolder = ".build/reference-views"

    /// The folder the stored references lie in, under `Tests/`.
    public let references: URL
    /// The folder their views are written to.
    public let views: URL

    public init(references: URL, views: URL) {
        self.references = references
        self.views = views
    }

    /// The store for `folder` (a path relative to `repository`), with its views in `viewFolder`.
    public init(repository: URL, folder: String) {
        self.init(
            references: repository.appendingPathComponent(folder), views: repository.appendingPathComponent(Self.viewFolder))
    }

    /// Stores `image` as `<stem>.png` in the reference folder, `PNGEncoder.encode(image)` byte for byte, and writes
    /// its view (`ReferenceView.write`) into the view folder. `image` is the readback as the engine composites it,
    /// premultiplied: nothing here converts it. The stem is the name's file-safe form, as a comparison makes it.
    ///
    /// A file of that name is replaced. The view is written first: when the stored file cannot be written, what is
    /// left is a build product, and never a reference under `Tests/` without its view.
    ///
    /// Throws `evidenceName`, writing nothing, for a name that ends like a comparison's or a view's file
    /// (`isEvidenceName`: `.actual`, `.expected`, `.diff`, `.flip`, `.over-RRGGBB`, `.at-base`), and
    /// `artifactWriteFailed` when a folder cannot be written.
    public func record(_ image: PixelImage, name: String) throws(GoldenError) -> StoredReference {
        let stem = try Self.stem(name)
        let encoded = PNGEncoder.encode(image)
        let view = try ReferenceView.write(image, storedAs: encoded, name: stem, to: views)
        let file = references.appendingPathComponent("\(stem).png")
        do {
            try FileManager.default.createDirectory(at: references, withIntermediateDirectories: true)
            try Data(encoded).write(to: file)
        } catch {
            throw .artifactWriteFailed("\(references.path): \(error.localizedDescription)")
        }
        return StoredReference(file: file, sha256: ReferenceView.sha256(encoded), view: view)
    }

    /// The image stored as `<stem>.png`, as it was recorded: premultiplied, every pixel as the file holds it.
    ///
    /// Throws `evidenceName` for a name `record` refuses, `referenceReadFailed` when the file cannot be read and
    /// `unreadableReference` when it is not what `PNGEncoder` writes.
    public func read(name: String) throws(GoldenError) -> PixelImage {
        let stem = try Self.stem(name)
        let file = references.appendingPathComponent("\(stem).png")
        let stored: Data
        do {
            stored = try Data(contentsOf: file)
        } catch {
            throw .referenceReadFailed("\(file.path): \(error.localizedDescription)")
        }
        return try Self.image(stored, file: file.lastPathComponent)
    }

    /// Writes the view of the image a changed reference had at the base, from that file's bytes (`git show
    /// <base>:<path>`): `<stem>.at-base.view.json` and its composites in the view folder, which a gallery manifest
    /// names as `old_view`. The bytes are read through `PNGDecoder`, so `ReferenceView.write` accepts them: they
    /// are the encoding of the image it shows.
    ///
    /// Throws `unreadableReference`, writing nothing, for bytes the harness did not write, and `evidenceName` for
    /// a name `record` refuses.
    public func writeBaseView(of stored: some DataProtocol, name: String) throws(GoldenError) -> ReferenceViewFiles {
        let stem = try Self.stem(name)
        let image = try Self.image(stored, file: "\(stem).png")
        return try ReferenceView.write(image, storedAs: stored, name: "\(stem).at-base", to: views)
    }

    /// Writes what a gallery manifest names for a reference that changed: the view of the image at the base
    /// (`writeBaseView`, the manifest's `old_view`) and the difference of `image`, the new reference as it was
    /// recorded, from that image, as `<stem>.at-base.diff.png` beside it (the manifest's `diff`).
    ///
    /// The difference is the comparison's map on `tier`, the tier the reference's test compares on: the grey map
    /// on the near-exact tier, the FLIP map on the FLIP tier. It is written whether the new image is within the
    /// tier or not: a reference that changed in bytes and still passes is the case no failed comparison leaves a
    /// map for, and the owner decides on a changed reference with its difference in front of them (D22 rule 1).
    /// The map is opaque, so no viewer has an alpha to blend.
    ///
    /// The view file records the map: its file, its hash and the hash of the candidate's stored file
    /// (`PNGEncoder.encode(image)`), beside the hash of the old file it already names. `scripts/references.py
    /// stage` holds the manifest's `diff` to that record, so what is uploaded is the difference of these two
    /// images. A candidate recorded again afterwards needs its difference written again.
    ///
    /// Everything is measured before anything is written. Throws what `writeBaseView` throws, `sizeMismatch` when
    /// the two images are not of one size (there is no map of them) and `invalidPixelsPerDegree` for a FLIP tier
    /// outside `FLIP.supportedPixelsPerDegree`.
    public func writeBaseDiff(
        of stored: some DataProtocol, against image: PixelImage, tier: GoldenTier, name: String
    ) throws(GoldenError) -> BaseDifference {
        let stem = try Self.stem(name)
        let old = try Self.image(stored, file: "\(stem).png")
        let measured = try GoldenCheck.measure(image, against: old, tier: tier)
        let file = "\(stem).at-base.diff.png"
        let difference = ReferenceView.Difference(
            file: file, png: PNGEncoder.encode(measured.map), candidateHash: ReferenceView.sha256(PNGEncoder.encode(image)))
        let view = try ReferenceView.write(old, storedAs: stored, name: "\(stem).at-base", to: views, difference: difference)
        return BaseDifference(
            view: view, diff: views.appendingPathComponent(file), passed: measured.passed, summary: measured.summary)
    }

    /// The file stem of a reference named `name`, or `evidenceName`.
    static func stem(_ name: String) throws(GoldenError) -> String {
        let stem = GoldenCheck.fileStem(name)
        guard !isEvidenceName(stem) else { throw .evidenceName(stem) }
        return stem
    }

    /// Whether a file stem ends like something a comparison or a view leaves for a person: its last part, after
    /// any `.png`, is `actual`, `expected`, `diff`, `flip`, `at-base` or `over-` and six hex digits. `.diff` and
    /// `.flip` are the difference maps of a failed comparison, and `.diff` the one `writeBaseDiff` writes: data
    /// about two images, never one of them. `<stem>.at-base` is the stem
    /// `writeBaseView` gives the view of the image at the base: a reference of that name would have its view
    /// written over that one. Case is not held apart: the file system of the development host does not hold it
    /// apart either.
    static func isEvidenceName(_ stem: String) -> Bool {
        var parts = stem.lowercased().split(separator: ".")
        while parts.last == "png" {
            parts.removeLast()
        }
        guard let last = parts.last else { return false }
        if ["actual", "expected", "diff", "flip", "at-base"].contains(last) {
            return true
        }
        let digits = last.dropFirst(5)
        return last.hasPrefix("over-") && digits.count == 6 && digits.allSatisfy { "0123456789abcdef".contains($0) }
    }

    private static func image(_ stored: some DataProtocol, file: String) throws(GoldenError) -> PixelImage {
        do throws(PNGFault) {
            return try PNGDecoder.decode(Array(stored))
        } catch {
            throw .unreadableReference(file, error)
        }
    }
}
