#if os(macOS)
import Foundation
import HearthEngine

@testable import HearthHarness

/// The engine's own stored references as a golden test meets them (E-GOLD-9, E-GOLD-10): in the folder of the
/// GPU family the test runs on, read through `ReferenceStore`, and recorded through it as a candidate when a
/// family's folder does not hold one yet.
///
/// Nothing here approves a reference or writes an approval record: a recorded file is a candidate until the
/// owner decides (D22 rule 1), and the run that recorded it is not a pass.
enum EngineReference {
    enum Outcome: Equatable {
        /// The reference as it is stored, with its view written again (a view is a build product).
        case stored(PixelImage, StoredReference)
        /// There was none: the candidate was recorded. The test that asked fails.
        case recorded(StoredReference)
    }

    /// The store of the family of the GPU named `deviceName`, in `repository`. Throws `unknownGPUFamily` for a
    /// GPU without a family and `referenceFolderMissing` for a family nobody recorded references on.
    static func store(deviceName: String, repository: URL = Repo.root) throws -> ReferenceStore {
        try ReferenceStore(repository: repository, family: try GPUFamily(deviceName: deviceName))
    }

    /// The reference named `name` in `store`, or `candidate` recorded under that name when the folder has no
    /// such file. `candidate` must be the render of the reference path: the single pass on a real GPU.
    static func resolve(name: String, candidate: PixelImage, in store: ReferenceStore) throws -> Outcome {
        let stem = try ReferenceStore.stem(name)
        let file = store.references.appendingPathComponent("\(stem).png")
        guard FileManager.default.fileExists(atPath: file.path) else {
            return .recorded(try store.record(candidate, name: name))
        }
        let image = try store.read(name: name)
        let bytes = [UInt8](try Data(contentsOf: file))
        let view = try ReferenceView.write(image, storedAs: bytes, name: stem, to: store.views)
        return .stored(image, StoredReference(file: file, sha256: ReferenceView.sha256(bytes), view: view))
    }

    /// What a gallery manifest names for a stored reference that changed since the base: the view of the image
    /// at the base (`old_view`) and the difference map (`diff`), written by `ReferenceStore.writeBaseDiff` on
    /// `tier`, the tier the reference's test compares on. `base` is the bytes the file had at the base, as
    /// `Repo.bytesAtBase` reads them. `nil`, and nothing written, when the file was not there at the base (a
    /// new reference) or held the bytes it holds now (an unchanged one): neither has a difference.
    ///
    /// Like a view, the two files are build products: every run that finds a changed reference writes them again.
    static func baseDifference(name: String, tier: GoldenTier, base: Data?, in store: ReferenceStore) throws -> BaseDifference? {
        let file = store.references.appendingPathComponent("\(try ReferenceStore.stem(name)).png")
        guard let base, base != (try Data(contentsOf: file)) else { return nil }
        return try store.writeBaseDiff(of: base, against: try store.read(name: name), tier: tier, name: name)
    }

    /// The names of the grid scenes' stored references by projection (E-GOLD-9).
    static func gridName(_ projection: CorpusProjection) -> String {
        "E-GOLD-9 grid-\(projection.rawValue)"
    }

    /// The name of a tile scene's stored reference by the scene's name, `tiles-flat` or `tiles-terrace`
    /// (E-GOLD-11): the file is `E-GOLD-11-<scene>.png`.
    static func tileSceneName(_ scene: String) -> String {
        "E-GOLD-11 \(scene)"
    }

    /// Writes the annotated companion of every grid scene's stored reference in `store` (`GridSceneSheet`), as
    /// `<stem>.annotated.png` in the view folder, and returns the files in the order of the projections. Each
    /// is made from the stored files' own pixels: a picture for the person who reviews the reference, which the
    /// gallery shows as the row's render under `GridSceneSheet.label`. It is not a reference, lies outside
    /// `Tests/` and is compared by nothing.
    ///
    /// Throws what `ReferenceStore.read` throws when one of the three references is not stored yet: a diamond
    /// view's sheet shows the orthogonal reference beside it.
    static func writeGridSheets(in store: ReferenceStore) throws -> [URL] {
        let front = try store.read(name: gridName(.orthogonal))
        var files = [URL]()
        for projection in CorpusProjection.allCases {
            let reference = try store.read(name: gridName(projection))
            let sheet = try GridSceneSheet.sheet(projection, reference: reference, front: projection == .orthogonal ? nil : front)
            let file = store.views.appendingPathComponent("\(try ReferenceStore.stem(gridName(projection))).\(GridSceneSheet.suffix).png")
            try FileManager.default.createDirectory(at: store.views, withIntermediateDirectories: true)
            try Data(PNGEncoder.encode(sheet)).write(to: file)
            files.append(file)
        }
        return files
    }
}
#endif
