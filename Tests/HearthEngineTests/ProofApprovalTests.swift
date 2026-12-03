import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// What the proof tests build: a folder of stored references, and approval records as `scripts/references.py
/// decide` writes them. The records here are fixtures in a scratch folder; no test writes one into the checkout.
enum ProofFixtures {
    static func folder(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hearth-proof-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A small opaque image of one colour, and its stored bytes.
    static func stored(_ color: RGBA8) throws -> Data {
        Data(PNGEncoder.encode(try PixelImage(width: 4, height: 3, filledWith: color)))
    }

    /// Writes `bytes` as `name` into `folder` and returns the file.
    @discardableResult static func put(_ bytes: Data, _ name: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url)
        return url
    }

    /// The members of a record for an image of these bytes at this path, as the writer fills them.
    static func members(image: String, bytes: Data) -> [String: SceneJSON] {
        [
            "schema": .string(ReferenceApproval.schema), "image": .string(image), "sha256": .string(ReferenceView.sha256(bytes)),
            "approved_by": .string("owner"), "approved_at": .string("2026-12-02T08:00:00Z"),
            "gallery_row": .string("HE-7-E-TEX-1-a"), "gallery": .string("https://example.invalid/gallery"), "round": .int(1),
        ]
    }

    static func record(_ members: [String: SceneJSON]) -> Data {
        Data(SceneJSON.object(members).written())
    }

    /// A reference `name` of `color` in `folder` with a record that approves exactly those bytes.
    @discardableResult static func approved(_ name: String, _ color: RGBA8, in folder: URL, as path: String? = nil) throws -> URL {
        let bytes = try stored(color)
        let url = try put(bytes, name, in: folder)
        try put(record(members(image: path ?? "Tests/References/\(name)", bytes: bytes)), name + ReferenceApproval.suffix, in: folder)
        return url
    }
}

/// E-PROOF-1: a stored reference is approved only by a record that carries the hash of its bytes.
@Suite struct ProofApprovalTests {
    // MARK: happy

    @Test func `E-PROOF-1 a reference with a record whose hash matches is approved`() throws {
        let folder = try ProofFixtures.folder("approved")
        let bytes = try ProofFixtures.stored(.red)
        let image = try ProofFixtures.approved("a.png", .red, in: folder)

        let status = ReferenceApproval.status(of: image)
        guard case .approved(let record) = status else {
            Issue.record("expected approved, got \(status)")
            return
        }
        #expect(status.isApproved && status.reason == nil)
        #expect(record.image == "Tests/References/a.png" && record.sha256 == ReferenceView.sha256(bytes))
        #expect(record.approvedBy == "owner" && record.approvedAt == "2026-12-02T08:00:00Z")
        #expect(record.galleryRow == "HE-7-E-TEX-1-a" && record.gallery == "https://example.invalid/gallery" && record.round == 1)
        #expect(ReferenceApproval.record(for: image).lastPathComponent == "a.png.approval.json")
        #expect(ReferenceApproval.schema == "hearth.reference-approval/1" && ReferenceApproval.suffix == ".approval.json")

        let audit = try ReferenceApproval.audit(folder: folder, as: "Tests/References")
        #expect(audit.references == [ReferenceApproval.Audited(file: "Tests/References/a.png", sha256: ReferenceView.sha256(bytes), status: status)])
        #expect(audit.unapproved.isEmpty && audit.orphans.isEmpty && audit.refusals.isEmpty)
    }

    // MARK: unhappy

    @Test func `E-PROOF-1 a reference added without a record is not approved and is named`() throws {
        let folder = try ProofFixtures.folder("added")
        try ProofFixtures.approved("a.png", .red, in: folder)
        let added = try ProofFixtures.put(try ProofFixtures.stored(.green), "sub/b.png", in: folder)

        #expect(ReferenceApproval.status(of: added) == .unapproved("no approval record (b.png.approval.json)"))
        let audit = try ReferenceApproval.audit(folder: folder, as: "Tests/References")
        #expect(audit.references.map(\.file) == ["Tests/References/a.png", "Tests/References/sub/b.png"])
        #expect(audit.unapproved.map(\.file) == ["Tests/References/sub/b.png"])
        #expect(audit.refusals == ["Tests/References/sub/b.png: no approval record (b.png.approval.json)"])
    }

    @Test func `E-PROOF-1 a reference changed after its approval is not approved`() throws {
        let folder = try ProofFixtures.folder("changed")
        let image = try ProofFixtures.approved("a.png", .red, in: folder)
        let old = ReferenceView.sha256(try ProofFixtures.stored(.red))
        var bytes = try Data(contentsOf: image)
        // One byte of the image: the record still names the hash the owner saw.
        bytes[bytes.count - 20] ^= 1
        try bytes.write(to: image)

        let new = ReferenceView.sha256(bytes)
        #expect(old != new)
        #expect(ReferenceApproval.status(of: image) == .unapproved(
            "the record approves another image: its sha256 is \(old), the image's is \(new)"))
        // The record of one reference approves no other, whatever it is called.
        let other = try ProofFixtures.put(try ProofFixtures.stored(.green), "b.png", in: folder)
        try FileManager.default.copyItem(at: ReferenceApproval.record(for: image), to: ReferenceApproval.record(for: other))
        #expect(ReferenceApproval.status(of: other) == .unapproved("the record is of another image (Tests/References/a.png)"))
    }

    @Test func `E-PROOF-1 a reference copied with its record into another folder is not approved there`() throws {
        let folder = try ProofFixtures.folder("copied")
        let image = try ProofFixtures.approved("apple-m1/a.png", .red, in: folder)
        // The owner approved the image at that path. The same bytes and the same record in the next GPU family's folder.
        let copy = try ProofFixtures.put(try Data(contentsOf: image), "apple-m2/a.png", in: folder)
        try FileManager.default.copyItem(at: ReferenceApproval.record(for: image), to: ReferenceApproval.record(for: copy))
        let hash = ReferenceView.sha256(try ProofFixtures.stored(.red))
        let elsewhere = "the record is of the image at another path (Tests/References/apple-m1/a.png)"

        let audit = try ReferenceApproval.audit(folder: folder, as: "Tests/References")
        #expect(audit.references.map(\.file) == ["Tests/References/apple-m1/a.png", "Tests/References/apple-m2/a.png"])
        #expect(audit.references.map(\.sha256) == [hash, hash])
        #expect(audit.references[0].status.isApproved)
        #expect(audit.references[1].status == .unapproved(elsewhere))
        #expect(audit.refusals == ["Tests/References/apple-m2/a.png: \(elsewhere)"])
        #expect(ReferenceApproval.status(of: copy, at: "Tests/References/apple-m2/a.png") == .unapproved(elsewhere))
        #expect(ReferenceApproval.status(of: image, at: "Tests/References/apple-m1/a.png").isApproved)

        // The path is compared whole and as written: a folder named otherwise than its records name it approves nothing.
        for prefix in ["References", "./Tests/References", "/Tests/References", "tests/References", "Tests/References/apple-m1"] {
            let other = try ReferenceApproval.audit(folder: folder, as: prefix)
            #expect(other.unapproved.map(\.file) == ["\(prefix)/apple-m1/a.png", "\(prefix)/apple-m2/a.png"], "\(prefix)")
        }
        let bytes = try ProofFixtures.stored(.red)
        let record = ProofFixtures.record(ProofFixtures.members(image: "Tests/References/a.png", bytes: bytes))
        for path in ["References/a.png", "a.png", "Tests/References/a.png/", "Tests/References/a.pn", "Tests/References/b/a.png"] {
            #expect(ReferenceApproval.status(of: bytes, named: "a.png", at: path, record: record)
                == .unapproved("the record is of the image at another path (Tests/References/a.png)"), "\(path)")
        }
        #expect(ReferenceApproval.status(of: bytes, named: "a.png", at: "Tests/References/a.png", record: record).isApproved)
        // The hash still decides at the right path, and the path does not stand in for a record.
        #expect(ReferenceApproval.status(of: try ProofFixtures.stored(.green), named: "a.png", at: "Tests/References/a.png", record: record)
            .reason?.hasPrefix("the record approves another image: ") == true)
        #expect(ReferenceApproval.status(of: bytes, named: "a.png", at: "Tests/References/a.png", record: nil)
            == .unapproved("no approval record (a.png.approval.json)"))
        // A caller with a file and no place in the repository: the record need only end in the file's name.
        #expect(ReferenceApproval.status(of: copy).isApproved)
    }

    @Test func `E-PROOF-1 a record of another schema another file or without its approver approves nothing`() throws {
        let bytes = try ProofFixtures.stored(.red)
        let good = ProofFixtures.members(image: "Tests/References/a.png", bytes: bytes)
        func reason(_ change: (inout [String: SceneJSON]) -> Void) -> String? {
            var members = good
            change(&members)
            return ReferenceApproval.status(of: bytes, named: "a.png", record: ProofFixtures.record(members)).reason
        }
        let prefix = "the approval record is not one: "
        #expect(reason { _ in } == nil)
        #expect(reason { $0["schema"] = .string("hearth.reference-approval/2") } == prefix + "schema: expected \"hearth.reference-approval/1\"")
        #expect(reason { $0["schema"] = nil } == prefix + "schema: missing")
        #expect(reason { $0["image"] = .string("Tests/References/b.png") } == "the record is of another image (Tests/References/b.png)")
        #expect(reason { $0["image"] = .string("Tests/References/a.png/") } == "the record is of another image (Tests/References/a.png/)")
        for key in ["image", "sha256", "approved_by", "approved_at"] {
            #expect(reason { $0[key] = nil } == prefix + "\(key): missing")
            #expect(reason { $0[key] = .string(" ") } == prefix + "\(key): empty")
            #expect(reason { $0[key] = .int(7) } == prefix + "\(key): expected a string")
        }
        #expect(reason { $0["approved"] = .bool(true) } == prefix + "approved: unknown key")
        #expect(reason { $0["round"] = .string("1") } == prefix + "round: expected an integer")
        #expect(reason { $0["gallery"] = .int(1) } == prefix + "gallery: expected a string")
        // What the writer may leave out or write as null is not what approves.
        #expect(reason { $0["round"] = .null; $0["gallery_row"] = nil; $0["gallery"] = .null } == nil)
        let bare = try #require(try? ReferenceApproval(record: ProofFixtures.record(good.filter { !["round", "gallery_row", "gallery"].contains($0.key) })))
        #expect(bare.round == nil && bare.galleryRow == nil && bare.gallery == nil)
    }

    @Test func `E-PROOF-1 a failed comparison's file renamed by hand has no record under its hash`() throws {
        let folder = try ProofFixtures.folder("renamed")
        // A partly transparent reference, approved, and a render that misses it: the comparison leaves evidence.
        let half = RGBA8(255, 255, 255, 128).premultiplied()
        let reference = try PixelImage(width: 4, height: 3, filledWith: half)
        let stored = Data(PNGEncoder.encode(reference))
        let image = try ProofFixtures.put(stored, "E-ALPHA-1-edge.png", in: folder)
        try ProofFixtures.put(
            ProofFixtures.record(ProofFixtures.members(image: "Tests/References/E-ALPHA-1-edge.png", bytes: stored)),
            "E-ALPHA-1-edge.png.approval.json", in: folder)
        #expect(ReferenceApproval.status(of: image).isApproved)
        let outcome = try GoldenCheck.check(
            try PixelImage(width: 4, height: 3, filledWith: .clear), against: reference, tier: .nearExact(.exact),
            name: "E-ALPHA-1-edge", artifactDirectory: folder.appendingPathComponent("evidence"))
        let expected = try #require(outcome.artifacts.first { $0.lastPathComponent == "E-ALPHA-1-edge.expected.png" })

        // HE-75: copied in under another name, the store reads it without complaint, as another image.
        let copied = folder.appendingPathComponent("copied.png")
        try FileManager.default.copyItem(at: expected, to: copied)
        #expect(try ReferenceStore(references: folder, views: folder).read(name: "copied") != reference)
        // Nothing approves it: it has no record, and the record of the reference it was made from is of other bytes.
        #expect(ReferenceApproval.status(of: copied) == .unapproved("no approval record (copied.png.approval.json)"))
        var members = ProofFixtures.members(image: "Tests/References/copied.png", bytes: stored)
        try ProofFixtures.put(ProofFixtures.record(members), "copied.png.approval.json", in: folder)
        #expect(ReferenceApproval.status(of: copied).reason?.hasPrefix("the record approves another image: ") == true)
        // The control: a record of its own hash would approve it, which is why only the owner's decision writes one.
        members["sha256"] = .string(ReferenceView.sha256(try Data(contentsOf: copied)))
        try ProofFixtures.put(ProofFixtures.record(members), "copied.png.approval.json", in: folder)
        #expect(ReferenceApproval.status(of: copied).isApproved)
    }

    // MARK: edge

    @Test func `E-PROOF-1 a record that is not JSON not an object or holds wrong types is a reason and never a crash`() throws {
        let bytes = try ProofFixtures.stored(.red)
        let good = ProofFixtures.record(ProofFixtures.members(image: "a.png", bytes: bytes))
        #expect(ReferenceApproval.status(of: bytes, named: "a.png", record: good).isApproved)
        // Every proper prefix of a record is refused with a reason.
        for length in 0..<good.count - 1 {
            let status = ReferenceApproval.status(of: bytes, named: "a.png", record: good.prefix(length))
            #expect(status.reason?.hasPrefix("the approval record is not one: ") == true, "prefix of \(length) bytes")
        }
        let odd: [String] = [
            "", "[]", "null", "7", "\"hearth.reference-approval/1\"", "{}", "{\"schema\": \"hearth.reference-approval/1\"}",
            "{\"schema\": \"hearth.reference-approval/1\", \"schema\": \"hearth.reference-approval/1\"}",
            String(repeating: "[", count: 64),
        ]
        for text in odd {
            let status = ReferenceApproval.status(of: bytes, named: "a.png", record: Data(text.utf8))
            #expect(status.reason?.hasPrefix("the approval record is not one: ") == true, "\(text)")
        }
        #expect(ReferenceApproval.status(of: bytes, named: "a.png", record: Data("[]".utf8))
            == .unapproved("the approval record is not one: file: expected an object"))
    }

    @Test func `E-PROOF-1 an empty folder passes a record without an image is named and hashes compare in either case`() throws {
        let folder = try ProofFixtures.folder("edges")
        let empty = try ReferenceApproval.audit(folder: folder, as: "Tests")
        #expect(empty.references.isEmpty && empty.orphans.isEmpty && empty.refusals.isEmpty)

        // A record whose image is gone, a file that is no PNG, and a hash written in capitals.
        let bytes = try ProofFixtures.stored(.blue)
        try ProofFixtures.put(ProofFixtures.record(ProofFixtures.members(image: "Tests/gone.png", bytes: bytes)), "gone.png.approval.json", in: folder)
        try ProofFixtures.put(Data("notes".utf8), "notes.txt", in: folder)
        var members = ProofFixtures.members(image: "Tests/c.png", bytes: bytes)
        members["sha256"] = .string(" " + ReferenceView.sha256(bytes).uppercased() + " ")
        let image = try ProofFixtures.put(bytes, "c.png", in: folder)
        try ProofFixtures.put(ProofFixtures.record(members), "c.png.approval.json", in: folder)

        #expect(ReferenceApproval.status(of: image).isApproved)
        let audit = try ReferenceApproval.audit(folder: folder, as: "Tests")
        #expect(audit.references.map(\.file) == ["Tests/c.png"])
        #expect(audit.orphans == ["Tests/gone.png.approval.json"])
        #expect(audit.refusals == ["Tests/gone.png.approval.json: a record without its image"])

        // A file that is not there, and a folder that is not there.
        #expect(ReferenceApproval.status(of: folder.appendingPathComponent("absent.png")) == .unapproved("the image cannot be read"))
        do throws(HarnessError) {
            _ = try ReferenceApproval.audit(folder: folder.appendingPathComponent("absent"), as: "Tests")
            Issue.record("a folder that is not there was audited")
        } catch {
            #expect(error.code == "readFailed" && error.message.hasPrefix("cannot read absent: "))
        }
    }

    #if os(macOS)
    @Test func `E-PROOF-1 a record written by references.py decide is read as approved`() throws {
        // The one writer of a record, run on a fixture checkout: what it writes is what the harness reads.
        let root = try ProofFixtures.folder("decide")
        let bytes = try ProofFixtures.stored(.green)
        let image = try ProofFixtures.put(bytes, "Tests/References/E-TEX-1-a.png", in: root)
        let hash = ReferenceView.sha256(bytes)
        let row: [String: SceneJSON] = [
            "id": .string("HE-7-E-TEX-1-a"), "ticket": .string("HE-7"), "status": .string("approved"), "round": .int(2),
            "path": .string("Tests/References/E-TEX-1-a.png"), "sha256": .string(hash), "decided_sha256": .string(hash),
            "decided_by": .string("owner"), "decided_at": .string("2026-12-02T08:00:00Z"),
        ]
        let rows = try ProofFixtures.put(Data(SceneJSON.array([.object(row)]).written()), "rows.json", in: root)
        #expect(!ReferenceApproval.status(of: image).isApproved)

        let decided = try Repo.script("references.py", ["decide", "--rows", rows.path, "--root", root.path])

        #expect(decided.code == 0, "\(decided.output)")
        guard case .approved(let record) = ReferenceApproval.status(of: image) else {
            Issue.record("the writer's record does not approve: \(ReferenceApproval.status(of: image))")
            return
        }
        #expect(record.image == "Tests/References/E-TEX-1-a.png" && record.sha256 == hash && record.round == 2)
        #expect(record.approvedBy == "owner" && record.galleryRow == "HE-7-E-TEX-1-a")
        // The writer's constants are the reader's.
        let script = try Repo.read("scripts/references.py")
        #expect(script.contains("SCHEMA = \"\(ReferenceApproval.schema)\"") && script.contains("RECORD_SUFFIX = \"\(ReferenceApproval.suffix)\""))
        // An image that changes after the decision is no longer the one the record approves.
        try ProofFixtures.put(try ProofFixtures.stored(.red), "Tests/References/E-TEX-1-a.png", in: root)
        #expect(!ReferenceApproval.status(of: image).isApproved)
    }

    @Test func `E-PROOF-1 the harness writes no approval record`() throws {
        // Reading a record is `ReferenceApproval`'s; no source file of the engine or the harness writes one.
        let sources = Repo.sourceFiles().filter { $0.hasPrefix("Sources/") && $0.hasSuffix(".swift") }
        let naming = try sources.filter { try Repo.read($0).contains("approval.json") || (try Repo.read($0).contains("approved_by")) }
        #expect(naming == ["Sources/HearthHarness/Proof/ReferenceApproval.swift"])
        let reader = try Repo.read("Sources/HearthHarness/Proof/ReferenceApproval.swift")
        #expect(!reader.contains(".write(") && !reader.contains("createFile") && !reader.contains("FileHandle"))
        // No record in this checkout is left without its image.
        #expect(try ReferenceApproval.audit(folder: Repo.root.appendingPathComponent("Tests"), as: "Tests").orphans == [])
    }
    #endif
}
