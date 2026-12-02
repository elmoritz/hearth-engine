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

/// Where stored reference images are written and read: the one way in and the one way out (E-GOLD-8).
///
/// A stored reference is the premultiplied readback, encoded by `PNGEncoder` (HE-66, Owner decision). `record`
/// writes that file and its view; `read` gives the image back; `writeBaseView` writes the view of the image a
/// changed reference replaced. Recording approves nothing: the file is a candidate until the owner approves it
/// in the gallery (D22 rule 1).
///
/// The files a failed comparison leaves (`<stem>.actual.png`, `<stem>.expected.png`) are straight alpha and a
/// composite (`<stem>.over-RRGGBB.png`) is opaque: neither is the image, and no function here takes or gives a
/// name that ends like one of them.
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

    /// Stores `image` (the premultiplied readback) as `<stem>.png` and writes its view.
    public func record(_ image: PixelImage, name: String) throws(GoldenError) -> StoredReference {
        throw .evidenceName(name)
    }

    /// The image stored as `<stem>.png`, as it was recorded.
    public func read(name: String) throws(GoldenError) -> PixelImage {
        throw .evidenceName(name)
    }

    /// Writes the view of the image a changed reference had at the base, from that file's bytes.
    public func writeBaseView(of stored: some DataProtocol, name: String) throws(GoldenError) -> ReferenceViewFiles {
        throw .evidenceName(name)
    }

    /// Whether a file stem names evidence of a comparison or a composite instead of a reference.
    static func isEvidenceName(_ stem: String) -> Bool {
        false
    }
}
