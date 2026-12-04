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
}
#endif
