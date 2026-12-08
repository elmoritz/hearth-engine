import Foundation
@testable import HearthEngine
import HearthHarness
import Testing

/// What a memory warning keeps (E-MEM-6, HE-70): pages no frame has named yet, and the last frame's. The library
/// over a hand-driven back end and the registry alone; the loop's half is in `LoopTextureTests`. No GPU.
@Suite struct TextureWarningTests {
    typealias Library = TextureLibraryTests

    /// Three members: m1 and m3 are 4x4 (64 bytes on the fake), m2 is 8x8 (256), so a purge says which it took.
    static func members() throws -> [TextureSet.Member] {
        [
            TextureSet.Member("m1", try Library.flat(.red)), TextureSet.Member("m2", try Library.flat(.green, 8, 8)),
            TextureSet.Member("m3", try Library.flat(.blue)),
        ]
    }

    /// Starts a preload of the three members and returns once two have landed and the third's upload waits at
    /// `gate`. `holdThird` is called between the second landing and the third load, and makes the back end's
    /// uploads wait at the gate from then on.
    static func startPreload(
        _ library: TextureLibrary, gate: Gate, progress: Library.Recorder = Library.Recorder(),
        holdThird: @escaping @Sendable () -> Void
    ) async throws -> Task<PreloadResult, Never> {
        let set = TextureSet(name: "loading", members: try members())
        let task = Task {
            await library.preload(set) { value in
                progress.record(value)
                if value == 2.0 / 3 { holdThird() }
            }
        }
        await gate.arrived(1)
        return task
    }

    static func startPreload(
        _ library: TextureLibrary, _ backend: FakePageBackend, gate: Gate, progress: Library.Recorder = Library.Recorder()
    ) async throws -> Task<PreloadResult, Never> {
        try await startPreload(library, gate: gate, progress: progress) { backend.change { $0.gate = gate } }
    }

    // MARK: E-MEM-6

    @Test func `E-MEM-6 a warning during a preload keeps the members already landed`() async throws {
        let gate = Gate()
        let (library, backend) = TextureLibrary.fake()
        let preload = try await Self.startPreload(library, backend, gate: gate)
        #expect(library.usage.residentCount == 2 && library.usage.pendingCount == 1)
        #expect(library.registry.lastUsed.isEmpty)
        let publishes = library.publishes
        // The third member's page is admitted and counted while it uploads.
        #expect(library.usage.bytes == 64 + 256 + 64)
        #expect(library.purge(.unused) == 0)
        #expect(library.publishes == publishes && library.usage.bytes == 64 + 256 + 64)
        #expect(library.info("m1") != nil && library.info("m2") != nil && library.usage.residentCount == 2)
        #expect(backend.census.live == 3 && backend.cachePurges == 1)
        gate.open()
        let result = await preload.value
        #expect(result == PreloadResult(resident: ["m1", "m2", "m3"], failures: [:]))
        _ = try Library.plan(library, [Library.quad("m1"), Library.quad("m2")])
        _ = try Library.plan(library, [Library.quad("m1")])
        // Member 2 was named and the last frame did not name it; 1 is the last frame's, 3 was never named.
        #expect(library.purge(.unused) == 256)
        #expect(library.info("m1") != nil && library.info("m2") == nil && library.info("m3") != nil)
        #expect(library.usage.bytes == 128 && library.usage.residentCount == 2 && backend.census.live == 2)
        #expect(library.purge(.all) == 128)
        #expect(library.usage.bytes == 0 && library.usage.residentCount == 0 && backend.census.live == 0)
    }

    static func resident(_ id: TextureID, bytes: Int, _ census: PageCensus) -> ResidentTexture {
        let spec = TextureSpec(purpose: .page, format: .rgba8, width: 1, height: 1, levelCount: 1, usage: .shaderRead, storage: .private)
        let info = TextureInfo(
            id: id, width: 1, height: 1, levelCount: 1, encoding: .rgba8, colorSpace: .linear, alpha: .premultiplied,
            regions: [:], bytes: bytes)
        return ResidentTexture(page: FakePage(spec: spec, allocatedSize: bytes, census: census), info: info)
    }

    /// Lands a page of `bytes` for `id` in `registry`, as a load does. `false` when nothing was started.
    @discardableResult
    static func land(_ id: TextureID, bytes: Int, in registry: inout TextureRegistry, _ census: PageCensus) throws -> Bool {
        guard case .start(let token) = try registry.begin(id, sourceURL: nil, kind: .load) else { return false }
        guard try registry.admit(id, token: token, bytes: bytes) else { return false }
        return registry.complete(id, token: token, resident(id, bytes: bytes, census))
    }

    @Test func `E-MEM-6 control without the named term a warning releases the landed members`() throws {
        let census = PageCensus()
        var registry = TextureRegistry(budget: .max)
        let landed = [try Self.land("m1", bytes: 64, in: &registry, census), try Self.land("m2", bytes: 256, in: &registry, census)]
        #expect(landed == [true, true])
        // The third member is in its upload: known and pending.
        guard case .start = try registry.begin("m3", sourceURL: nil, kind: .load) else {
            Issue.record("the third member did not start")
            return
        }
        #expect(registry.controls.keepsUnnamed)
        var broken = registry
        broken.controls.keepsUnnamed = false
        // The rule before HE-70: nothing in the last frame's set, so the warning takes both landed members.
        let without = broken.purge(.unused)
        #expect(without == 64 + 256)
        #expect(broken.resident("m1") == nil && broken.resident("m2") == nil && broken.residentCount == 0)
        // The same registry with the rule on releases nothing.
        let with = registry.purge(.unused)
        #expect(with == 0)
        #expect(registry.resident("m1") != nil && registry.resident("m2") != nil && registry.residentCount == 2)
    }

    @Test func `E-MEM-6 a refused frame does not shrink the kept set`() async throws {
        let (library, _) = TextureLibrary.fake()
        _ = try await library.load("a", from: try Library.flat(.red))
        _ = try await library.load("b", from: try Library.flat(.green, 8, 8))
        _ = try await library.load("c", from: try Library.flat(.blue))
        _ = try Library.plan(library, [Library.quad("a"), Library.quad("b")])
        _ = try Library.plan(library, [Library.quad("a")])
        #expect(library.registry.lastUsed == ["a"])
        // A frame that names b and c and an id nobody knows is refused, and records nothing.
        #expect(throws: EngineError.missingTexture("absent")) {
            try Library.plan(library, [Library.quad("b"), Library.quad("c"), Library.quad("absent")])
        }
        #expect(library.registry.lastUsed == ["a"])
        #expect(library.registry.entries["c"]?.named == false && library.registry.entries["b"]?.named == true)
        // The warning keeps the last drawn frame's page and the page no drawn frame named, and takes b.
        #expect(library.purge(.unused) == 256)
        #expect(library.info("a") != nil && library.info("b") == nil && library.info("c") != nil)
        // The refused frame did not name c either: a later frame without it leaves it kept.
        _ = try Library.plan(library, [Library.quad("a")])
        #expect(library.purge(.unused) == 0 && library.info("c") != nil)
    }

    @Test func `E-MEM-6 a preload with a failing member keeps the landed ones through a warning`() async throws {
        let (library, _) = TextureLibrary.fake()
        let members = [
            TextureSet.Member("good1", try Library.flat(.red)), TextureSet.Member("broken", .bytes(Data([0]))),
            TextureSet.Member("good2", try Library.flat(.blue)),
        ]
        let result = await library.preload(TextureSet(name: "set", members: members)) { _ in }
        #expect(result.failures == ["broken": .malformedContainer(.truncated)] && result.resident == ["good1", "good2"])
        #expect(library.purge(.unused) == 0)
        #expect(library.info("good1") != nil && library.info("good2") != nil && library.info("broken") == nil)
        #expect(library.usage.bytes == 128 && library.usage.residentCount == 2)
    }

    @Test func `E-MEM-6 critical pressure during a preload releases the landed members and the rest still lands`() async throws {
        let gate = Gate()
        let (library, backend) = TextureLibrary.fake()
        let preload = try await Self.startPreload(library, backend, gate: gate)
        #expect(library.purge(.all) == 64 + 256)
        // What is left is the page of the load still running.
        #expect(library.usage.residentCount == 0 && library.usage.pendingCount == 1 && library.usage.bytes == 64)
        gate.open()
        let result = await preload.value
        #expect(result == PreloadResult(resident: ["m3"], failures: [:]))
        #expect(library.purge(.unused) == 0 && library.info("m3") != nil)
        #expect(library.usage.bytes == 64 && backend.census.live == 1)
    }

    @Test func `E-MEM-6 a page that lands again is one no frame has named`() async throws {
        // Replaced: the new page is kept though the last frame did not name its id.
        let (library, backend) = TextureLibrary.fake()
        _ = try await library.load("a", from: try Library.flat(.red))
        _ = try await library.load("b", from: try Library.flat(.red))
        _ = try Library.plan(library, [Library.quad("a"), Library.quad("b")])
        _ = try Library.plan(library, [Library.quad("b")])
        #expect(library.registry.entries["a"]?.named == true)
        _ = try await library.replace("a", with: try Library.flat(.blue, 8, 8))
        #expect(library.registry.entries["a"]?.named == false)
        #expect(library.purge(.unused) == 0 && library.info("a")?.bytes == 256)
        // Named again and then not: released.
        _ = try Library.plan(library, [Library.quad("a")])
        _ = try Library.plan(library, [Library.quad("b")])
        #expect(library.purge(.unused) == 256 && library.info("a") == nil && library.info("b") != nil)

        // A failed replace lands nothing: the old page is still the one a frame named.
        _ = try Library.plan(library, [])
        backend.change { $0.failUploads = true }
        await #expect(throws: EngineError.gpuFailure("texture upload: refused by the fake")) {
            _ = try await library.replace("b", with: try Library.flat(.blue))
        }
        #expect(library.registry.entries["b"]?.named == true)
        #expect(library.purge(.unused) == 64 && library.info("b") == nil)

        // Purged at `.all` and loaded again.
        let (purged, _) = TextureLibrary.fake()
        _ = try await purged.load("a", from: try Library.flat(.red))
        _ = try Library.plan(purged, [Library.quad("a")])
        #expect(purged.purge(.all) == 64)
        _ = try await purged.load("a", from: try Library.flat(.red))
        _ = try Library.plan(purged, [])
        #expect(purged.registry.lastUsed.isEmpty && purged.purge(.unused) == 0 && purged.info("a") != nil)

        // Evicted for the budget and loaded again.
        let (small, _) = TextureLibrary.fake(budget: 64)
        _ = try await small.load("a", from: try Library.flat(.red))
        _ = try Library.plan(small, [Library.quad("a")])
        _ = try await small.load("b", from: try Library.flat(.red))
        #expect(small.info("a") == nil)
        _ = try await small.load("a", from: try Library.flat(.red))
        _ = try Library.plan(small, [])
        #expect(small.purge(.unused) == 0 && small.info("a") != nil)
    }

    @Test func `E-MEM-6 a frame naming a pending id does not name the page that lands`() async throws {
        let gate = Gate()
        let (library, _) = TextureLibrary.fake(.init(gate: gate))
        let source = try Library.flat(.red)
        let load = Task { try await library.load("late", from: source) }
        await gate.arrived(1)
        let during = try Library.plan(library, [Library.quad("late")])
        #expect(during.nonResident == ["late"] && library.registry.lastUsed == ["late"])
        gate.open()
        _ = try await load.value
        #expect(library.registry.entries["late"]?.named == false)
        // A frame that names nothing: the page that landed after the naming frame is still kept.
        _ = try Library.plan(library, [])
        #expect(library.purge(.unused) == 0 && library.info("late") != nil)
        // Named once resident, and not by the last frame: released.
        _ = try Library.plan(library, [Library.quad("late")])
        _ = try Library.plan(library, [])
        #expect(library.purge(.unused) == 64 && library.info("late") == nil)
    }

    @Test func `E-MEM-6 no page, one page, every page named, and a warning twice`() async throws {
        let (library, _) = TextureLibrary.fake()
        #expect(library.purge(.unused) == 0)
        _ = try await library.load("a", from: try Library.flat(.red))
        #expect(library.purge(.unused) == 0 && library.info("a") != nil)
        _ = try Library.plan(library, [Library.quad("a")])
        #expect(library.purge(.unused) == 0 && library.info("a") != nil)
        _ = try Library.plan(library, [])
        let publishes = library.publishes
        #expect(library.purge(.unused) == 64 && library.publishes == publishes + 1)
        #expect(library.purge(.unused) == 0 && library.publishes == publishes + 1)
        // Every page named and none by the last frame: a warning takes them all, as `.all` would.
        let ids = (0..<5).map { TextureID("t\($0)") }
        for id in ids {
            _ = try await library.load(id, from: try Library.flat(.red))
        }
        _ = try Library.plan(library, ids.map { Library.quad($0) })
        _ = try Library.plan(library, [])
        #expect(library.purge(.unused) == 5 * 64 && library.usage.residentCount == 0 && library.usage.bytes == 0)
    }

    /// What the property holds the registry to, written apart from it: the residents and their sizes, the ids a
    /// frame has named since their page landed, and the last recorded frame's ids.
    struct Model {
        var sizes: [TextureID: Int] = [:]
        var known = Set<TextureID>()
        var named = Set<TextureID>()
        var last = Set<TextureID>()

        var unused: [TextureID] { sizes.keys.filter { named.contains($0) && !last.contains($0) } }
    }

    @Test func `E-MEM-6 the kept set matches a model over 1000 seeded sequences`() throws {
        let census = PageCensus()
        let ids = (0..<5).map { TextureID("t\($0)") }
        var warnings = 0
        var released = 0
        var keptUnnamed = 0
        for seed in 0..<1000 {
            var random = SplitMix64(seed: 0x70_0000 + UInt64(seed))
            // Every other seed has a budget tight enough to evict.
            var registry = TextureRegistry(budget: seed % 2 == 0 ? .max : Int.random(in: 30...90, using: &random))
            var model = Model()
            var older = registry.table
            for step in 0..<40 {
                let id = ids[Int.random(in: 0..<ids.count, using: &random)]
                let size = Int.random(in: 1...30, using: &random)
                switch Int.random(in: 0..<9, using: &random) {
                case 0, 1, 2:
                    // A load, or a replace of a known id; one in four fails in its upload.
                    let kind: TextureRegistry.Kind = model.known.contains(id) && Bool.random(using: &random) ? .replace : .load
                    let fails = Int.random(in: 0..<4, using: &random) == 0
                    guard case .start(let token) = try registry.begin(id, sourceURL: nil, kind: kind) else { break }
                    model.known.insert(id)
                    do {
                        guard try registry.admit(id, token: token, bytes: size) else { break }
                    } catch {
                        registry.fail(id, token: token, error)
                        break
                    }
                    // What the budget evicted is the registry's to choose (E-MEM-1); the model follows it.
                    model.sizes = model.sizes.filter { registry.resident($0.key) != nil }
                    if fails {
                        registry.fail(id, token: token, .gpuFailure("upload"))
                    } else {
                        let landed = registry.complete(id, token: token, Self.resident(id, bytes: size, census))
                        #expect(landed, "seed \(seed) step \(step)")
                        model.sizes[id] = size
                        model.named.remove(id)
                    }
                case 3, 4:
                    // A frame naming a subset, planned against the table as it is or as it was.
                    let chosen = Set(ids.filter { _ in Bool.random(using: &random) })
                    let table = Bool.random(using: &random) ? registry.table : older
                    registry.recordUse(table.slots(of: chosen), of: table)
                    let recorded = chosen.filter { table.index[$0] != nil && model.known.contains($0) }
                    model.last = recorded
                    model.named.formUnion(recorded)
                case 5:
                    older = registry.table
                case 6:
                    registry.unload(id)
                    model.sizes[id] = nil
                    model.known.remove(id)
                    model.named.remove(id)
                    model.last.remove(id)
                case 7:
                    let victims = model.unused
                    let expected = victims.reduce(0) { $0 + (model.sizes[$1] ?? 0) }
                    keptUnnamed += model.sizes.keys.filter { !model.named.contains($0) && !model.last.contains($0) }.count
                    let freed = registry.purge(.unused)
                    #expect(freed == expected, "seed \(seed) step \(step)")
                    for victim in victims { model.sizes[victim] = nil }
                    warnings += 1
                    released += expected
                default:
                    let freed = registry.purge(.all)
                    #expect(freed == model.sizes.values.reduce(0, +), "seed \(seed) step \(step)")
                    model.sizes = [:]
                }
                let residents = registry.entries.reduce(into: [TextureID: Int]()) { out, item in
                    if case .resident(let resident) = item.value.state { out[item.key] = resident.page.allocatedSize }
                }
                #expect(residents == model.sizes, "seed \(seed) step \(step)")
                let named = Set(registry.entries.filter { $0.value.named && residents[$0.key] != nil }.keys)
                #expect(named == model.named.intersection(model.sizes.keys), "seed \(seed) step \(step)")
                #expect(registry.bytes == model.sizes.values.reduce(0, +), "seed \(seed) step \(step)")
            }
        }
        // The sequences reach every case of the rule: warnings that release, and unnamed pages a warning kept.
        #expect(warnings > 1000 && released > 0 && keptUnnamed > 1000)
    }

    // MARK: E-TEX-8

    @Test func `E-TEX-8 a warning during a preload leaves progress monotonic and completion once`() async throws {
        let gate = Gate()
        let (library, backend) = TextureLibrary.fake()
        let progress = Library.Recorder()
        let preload = try await Self.startPreload(library, backend, gate: gate, progress: progress)
        #expect(progress.all == [0, 1.0 / 3, 2.0 / 3])
        #expect(library.purge(.unused) == 0)
        gate.open()
        let result = await preload.value
        #expect(progress.all == [0, 1.0 / 3, 2.0 / 3, 1])
        #expect(zip(progress.all, progress.all.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(result == PreloadResult(resident: ["m1", "m2", "m3"], failures: [:]))
        #expect(backend.uploads.count == 3)
        // After completion a frame naming the set uploads nothing: the warning took none of it.
        let plan = try Library.plan(library, ["m1", "m2", "m3"].map { Library.quad($0) })
        #expect(plan.draws.count == 3 && plan.nonResident.isEmpty && backend.uploads.count == 3)
    }
}
