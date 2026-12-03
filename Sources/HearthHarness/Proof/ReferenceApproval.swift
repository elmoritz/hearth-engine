import Foundation
import HearthEngine

/// The owner's approval of one stored reference image (D22 rule 1, E-PROOF-1): the record
/// `scripts/references.py decide` writes beside the image, from a row the owner approved in the review gallery.
///
/// The harness reads a record and never writes one. A reference is approved only when the record beside it
/// reads, names it and carries the SHA-256 of its bytes: a candidate, a reference changed since its approval and
/// a file copied in by hand have no record under their hash.
public struct ReferenceApproval: Sendable, Equatable {
    /// The `schema` of a record this build reads.
    public static let schema = "hearth.reference-approval/1"
    /// What a record's file name adds to its image's: `<image>.approval.json`.
    public static let suffix = ".approval.json"

    /// The image's path in the repository, as the gallery row named it.
    public let image: String
    /// SHA-256 of the image the owner saw, lowercase hex.
    public let sha256: String
    public let approvedBy: String
    public let approvedAt: String
    public let galleryRow: String?
    public let gallery: String?
    public let round: Int?

    /// Whether a stored reference has the owner's approval, and why not when it has none.
    public enum Status: Sendable, Equatable {
        case approved(ReferenceApproval)
        case unapproved(String)

        public var isApproved: Bool {
            if case .approved = self { true } else { false }
        }

        /// Why the reference is not approved; nil when it is.
        public var reason: String? {
            if case .unapproved(let why) = self { why } else { nil }
        }
    }

    /// One stored reference as an audit found it: its path, the hash of its bytes and its status.
    public struct Audited: Sendable, Equatable {
        public let file: String
        public let sha256: String
        public let status: Status
    }

    /// Every reference under a folder, and the records there that have no image.
    public struct Audit: Sendable, Equatable {
        /// Sorted by path.
        public let references: [Audited]
        /// Records whose image is not there, sorted.
        public let orphans: [String]

        public var unapproved: [Audited] { references.filter { !$0.status.isApproved } }

        /// What keeps the tree from being approved, one line per reference and per orphan; empty when nothing does.
        public var refusals: [String] {
            unapproved.map { "\($0.file): \($0.status.reason ?? "")" } + orphans.map { "\($0): a record without its image" }
        }
    }

    /// The record of the image at `image`: the file beside it.
    public static func record(for image: URL) -> URL {
        image.deletingLastPathComponent().appendingPathComponent(image.lastPathComponent + suffix)
    }

    /// The status of the stored reference at `image`, read with the record beside it. `path` is the image's path
    /// in the repository when the caller knows it (see `status(of:named:at:record:)`).
    public static func status(of image: URL, at path: String? = nil) -> Status {
        guard let bytes = try? Data(contentsOf: image) else { return .unapproved("the image cannot be read") }
        return status(of: bytes, named: image.lastPathComponent, at: path, record: try? Data(contentsOf: record(for: image)))
    }

    /// The status of an image of these bytes and this file name, given the bytes of its record (nil: none).
    /// Approved only when the record reads, is of `schema`, is of this image, has an approver and a time, and its
    /// `sha256` is the hash of `image`. Hashes compare without regard to case, as the writer's do.
    ///
    /// A record is of this image when its `image` is `path`, the image's path in the repository: the owner
    /// approved the image at that path, so a copy of image and record in another folder (another GPU family's,
    /// D8) is not approved. A caller that has only a file and not its place in the repository passes no `path`,
    /// and the record's `image` need only end in the file name.
    public static func status(of image: some DataProtocol, named file: String, at path: String? = nil, record: Data?) -> Status {
        guard let record else { return .unapproved("no approval record (\(file)\(suffix))") }
        let approval: ReferenceApproval
        do throws(Refusal) {
            approval = try ReferenceApproval(record: record)
        } catch {
            return .unapproved(error.reason)
        }
        if let path {
            guard approval.image == path else {
                return .unapproved("the record is of the image at another path (\(approval.image))")
            }
        } else {
            guard approval.image.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) == file else {
                return .unapproved("the record is of another image (\(approval.image))")
            }
        }
        let hash = ReferenceView.sha256(image)
        guard approval.sha256.trimmingCharacters(in: .whitespaces).lowercased() == hash else {
            return .unapproved("the record approves another image: its sha256 is \(approval.sha256), the image's is \(hash)")
        }
        return .approved(approval)
    }

    /// Every `.png` under `folder`, at any depth, with its status, named `<prefix>/<path below the folder>`; and
    /// every record there without its image. A file a comparison left in the folder is a `.png` like any other:
    /// it has no record and is listed unapproved. A record approves only the image at the path it names, so
    /// `prefix` is the folder as the records name it: its path from the repository root. Throws `readFailed`
    /// when the folder cannot be listed.
    public static func audit(folder: URL, as prefix: String) throws(HarnessError) -> Audit {
        let paths: [String]
        do {
            paths = try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted()
        } catch {
            throw .readFailed("\(folder.lastPathComponent): \(error.localizedDescription)")
        }
        let present = Set(paths)
        var references = [Audited]()
        var orphans = [String]()
        for path in paths {
            if path.hasSuffix(suffix) {
                if !present.contains(String(path.dropLast(suffix.count))) {
                    orphans.append("\(prefix)/\(path)")
                }
                continue
            }
            guard path.hasSuffix(".png") else { continue }
            let url = folder.appendingPathComponent(path)
            let bytes = (try? Data(contentsOf: url)) ?? Data()
            let named = "\(prefix)/\(path)"
            references.append(Audited(file: named, sha256: ReferenceView.sha256(bytes), status: status(of: url, at: named)))
        }
        return Audit(references: references, orphans: orphans)
    }

    /// Why a record is not one: the reason a status carries.
    struct Refusal: Error, Equatable {
        let reason: String
    }

    /// Reads a record. Unknown, missing and duplicate keys, wrong types and another schema are refused.
    init(record: Data) throws(Refusal) {
        do throws(EngineError) {
            let members = try SceneValue(json: try SceneJSON.parse([UInt8](record)), path: "").members(exactly: [
                "schema", "image", "sha256", "approved_by", "approved_at", "gallery_row", "gallery", "round",
            ])
            func text(_ key: String) throws(EngineError) -> String {
                let value = try members.value(key)
                let text = try value.string()
                guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { throw value.failure("empty") }
                return text
            }
            func optional(_ key: String) throws(EngineError) -> String? {
                guard let value = members[key], !value.isNull else { return nil }
                return try value.string()
            }
            let schema = try members.value("schema")
            guard try schema.string() == Self.schema else { throw schema.failure("expected \"\(Self.schema)\"") }
            image = try text("image")
            sha256 = try text("sha256")
            approvedBy = try text("approved_by")
            approvedAt = try text("approved_at")
            galleryRow = try optional("gallery_row")
            gallery = try optional("gallery")
            if let value = members["round"], !value.isNull {
                round = try value.int()
            } else {
                round = nil
            }
        } catch .invalidSceneFile(let path, let reason) {
            throw Refusal(reason: "the approval record is not one: \(path): \(reason)")
        } catch {
            throw Refusal(reason: "the approval record is not one: \(error)")  // cov:allow - the JSON reader throws nothing but invalidSceneFile
        }
    }
}
