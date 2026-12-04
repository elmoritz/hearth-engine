import Foundation

/// The GPU family a stored engine reference belongs to: the folder its file lies in (E-GOLD-10).
///
/// Apple does not guarantee the same numbers on two devices, so an engine reference is kept per family and
/// compared only on that family (*Golden-image method*). The family is the chip generation, read from the device's
/// name: `Apple M1`, `Apple M1 Pro` and `Apple M1 Max` are `apple-m1`. That is finer than Metal's own families
/// (an M2 and an A15 are both Apple8), which errs toward one more folder and never toward a comparison across
/// two GPUs. It is read from the name and not asked of the device: the harness names no Metal family (lint
/// `family`).
///
/// A device that is no Apple chip generation has no family: the Simulator (`Apple iOS simulator GPU`), a
/// paravirtual device, another vendor's GPU. Such a device can have no reference folder, which is how the
/// Simulator is never a source of references (E-SIM-2).
public struct GPUFamily: Sendable, Hashable {
    /// The family's folder name: `apple-`, then the generation in lower case (`apple-m1`, `apple-a15`).
    public let name: String

    /// The family of the device named `deviceName` (`MTLDevice.name`): `Apple`, then a generation that is `A` or
    /// `M` and digits, then anything (`Pro`, `Max`, `GPU`), separated by single spaces.
    ///
    /// Throws `unknownGPUFamily` with the name for every other name.
    public init(deviceName: String) throws(GoldenError) {
        let words = deviceName.split(separator: " ", omittingEmptySubsequences: false)
        guard words.count >= 2, words[0] == "Apple", let series = words[1].first, series == "A" || series == "M" else {
            throw .unknownGPUFamily(deviceName)
        }
        let number = words[1].dropFirst()
        guard !number.isEmpty, number.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw .unknownGPUFamily(deviceName)
        }
        name = "apple-\(words[1].lowercased())"
    }
}

extension ReferenceStore {
    /// Where the engine's own stored references lie, relative to the repository: one folder per GPU family.
    public static let engineFolder = "Tests/HearthEngineTests/References"

    /// The store of the engine references of `family`: `engineFolder/<family>` under `repository`, with its views
    /// in `viewFolder`.
    ///
    /// Throws `referenceFolderMissing` with the folder, relative to the repository, when there is no such folder:
    /// a GPU nobody recorded references on has none to be held to, and a run on it fails rather than skips
    /// (E-PROOF-2). The folder is never made here: a new family is added by hand.
    public init(repository: URL, family: GPUFamily) throws(GoldenError) {
        let folder = "\(Self.engineFolder)/\(family.name)"
        // A file of the family's name is not its folder; what cannot be asked (nothing there) is not one either.
        let values = try? repository.appendingPathComponent(folder).resourceValues(forKeys: [.isDirectoryKey])
        guard values?.isDirectory == true else { throw .referenceFolderMissing(folder) }
        self.init(repository: repository, folder: folder)
    }
}
