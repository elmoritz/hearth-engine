import Foundation
@testable import HearthEngine
import HearthHarness
import Testing

/// What the budget evicted and has not been reported yet (E-MEM-7, HE-68): the registry alone and the library
/// over a hand-driven back end. The loop's half, the event, is in `LoopTextureTests`. No GPU.
@Suite struct TextureEvictionTests {
    typealias Library = TextureLibraryTests
    typealias Warning = TextureWarningTests

    /// Lands a page of `bytes` for each of `ids`, in that order, as loads do.
    static func land(_ ids: [TextureID], bytes: Int = 64, in registry: inout TextureRegistry, _ census: PageCensus) throws {
        for id in ids {
            let landed = try Warning.land(id, bytes: bytes, in: &registry, census)
            #expect(landed, "\(id.name) did not land")
        }
    }

    /// A registry in which loads of `ids`, in that order and of 64 bytes each, have landed.
    static func registry(budget: Int, landing ids: [TextureID], _ census: PageCensus) throws -> TextureRegistry {
        var registry = TextureRegistry(budget: budget)
        try land(ids, in: &registry, census)
        return registry
    }

    /// The error `admit` throws for a page of `bytes` under a fresh load of `id`, or `nil` when it admits.
    static func refusal(_ id: TextureID, bytes: Int, in registry: inout TextureRegistry) throws -> EngineError? {
        guard case .start(let token) = try registry.begin(id, sourceURL: nil, kind: .load) else {
            Issue.record("the load of \(id.name) did not start")
            return nil
        }
        do {
            _ = try registry.admit(id, token: token, bytes: bytes)
            return nil
        } catch {
            registry.fail(id, token: token, error)
            return error
        }
    }

    /// Whether a `kind` of `id` starts in `registry`.
    static func starts(_ kind: TextureRegistry.Kind, of id: TextureID, in registry: inout TextureRegistry) throws -> Bool {
        if case .start = try registry.begin(id, sourceURL: nil, kind: kind) { true } else { false }
    }

    /// Two takes in a row.
    static func takeTwice(_ registry: inout TextureRegistry) -> [[TextureID]] {
        let first = registry.takeEvictions()
        return [first, registry.takeEvictions()]
    }

    // MARK: E-MEM-7, the registry

    @Test func `E-MEM-7 the registry lists what a load evicted once, in name order`() throws {
        let census = PageCensus()
        var registry = try Self.registry(budget: 128, landing: ["a", "b"], census)
        #expect(registry.evictedUnreported.isEmpty)
        try Self.land(["c"], in: &registry, census)
        // The least recently used went, as E-MEM-1 says, and is the one listed.
        #expect(registry.resident("a") == nil && registry.resident("b") != nil && registry.bytes == 128)
        #expect(registry.evictedUnreported == ["a"])
        let publishes = registry.publishes
        let first = registry.takeEvictions()
        #expect(first == ["a"])
        #expect(registry.evictedUnreported.isEmpty && registry.publishes == publishes)
        let second = registry.takeEvictions()
        #expect(second == [])

        // Two victims of one load, the older one later by name: the list is in name order, not eviction order.
        var two = try Self.registry(budget: 128, landing: ["z", "y"], census)
        try Self.land(["big"], bytes: 128, in: &two, census)
        #expect(two.resident("z") == nil && two.resident("y") == nil && two.bytes == 128)
        let takes = Self.takeTwice(&two)
        #expect(takes == [["y", "z"], []])
    }

    @Test func `E-MEM-7 no page, one page, and the budget's boundary`() throws {
        let census = PageCensus()
        var empty = TextureRegistry(budget: 64)
        let nothing = Self.takeTwice(&empty)
        #expect(nothing == [[], []])
        // A page that fits exactly evicts nothing.
        var exact = try Self.registry(budget: 64, landing: ["a"], census)
        #expect(exact.evictedUnreported.isEmpty)
        let none = exact.takeEvictions()
        #expect(none == [])
        // One byte more than the room evicts.
        try Self.land(["b"], bytes: 1, in: &exact, census)
        #expect(exact.resident("a") == nil && exact.bytes == 1)
        let one = exact.takeEvictions()
        #expect(one == ["a"])
        // Beside a page with room to spare nothing goes.
        try Self.land(["c"], bytes: 63, in: &exact, census)
        let spare = exact.takeEvictions()
        #expect(exact.bytes == 64 && spare == [])
    }

    @Test func `E-MEM-7 a load that does not fit evicts nothing and lists nothing`() throws {
        let census = PageCensus()
        // A page beyond the budget.
        var registry = try Self.registry(budget: 100, landing: ["a"], census)
        let beyond = try Self.refusal("big", bytes: 256, in: &registry)
        #expect(beyond == .textureOverBudget(id: "big", bytes: 256, budget: 100))
        #expect(registry.resident("a") != nil && registry.evictedUnreported.isEmpty)
        // A page that would fit the budget but not beside a load still uploading: the resident it would have
        // taken stays, and is not listed.
        var busy = try Self.registry(budget: 128, landing: ["resident"], census)
        guard case .start(let token) = try busy.begin("pending", sourceURL: nil, kind: .load) else {
            Issue.record("the pending load did not start")
            return
        }
        let admitted = try busy.admit("pending", token: token, bytes: 64)
        #expect(admitted)
        let beside = try Self.refusal("big", bytes: 128, in: &busy)
        #expect(beside == .textureOverBudget(id: "big", bytes: 128, budget: 128))
        #expect(busy.resident("resident") != nil && busy.bytes == 128)
        #expect(busy.evictedUnreported.isEmpty)
        let taken = busy.takeEvictions()
        #expect(taken == [])
    }

    @Test func `E-MEM-7 an id whose load or replace has started, or that was unloaded, is not listed`() throws {
        let census = PageCensus()
        var listed = try Self.registry(budget: 128, landing: ["a", "b"], census)
        try Self.land(["big"], bytes: 128, in: &listed, census)
        #expect(listed.evictedUnreported == ["a", "b"])

        // A load of the evicted id has started: not landed, and no longer news.
        var loading = listed
        let loads = try Self.starts(.load, of: "a", in: &loading)
        #expect(loads && loading.evictedUnreported == ["b"] && loading.resident("a") == nil)

        var replacing = listed
        let replaces = try Self.starts(.replace, of: "a", in: &replacing)
        #expect(replaces && replacing.evictedUnreported == ["b"])

        var installing = listed
        let installs = try Self.starts(.install, of: "b", in: &installing)
        #expect(installs && installing.evictedUnreported == ["a"])

        var unloading = listed
        unloading.unload("a")
        #expect(unloading.evictedUnreported == ["b"])
        unloading.unload("b")
        let nothing = unloading.takeEvictions()
        #expect(nothing == [])
        // Unloading an id nobody knows, or one that is resident, takes nothing from the list.
        var others = listed
        others.unload("absent")
        others.unload("big")
        #expect(others.evictedUnreported == ["a", "b"])

        // A load of an id that is resident starts nothing and changes nothing.
        let again = try Self.starts(.load, of: "big", in: &listed)
        let takes = Self.takeTwice(&listed)
        #expect(!again && takes == [["a", "b"], []])
    }

    @Test func `E-MEM-7 a replace in flight when its id is evicted`() throws {
        let census = PageCensus()
        var registry = try Self.registry(budget: 192, landing: ["x", "w"], census)
        // The replacement of "x" is admitted beside the page it replaces, and uploads.
        guard case .start(let token) = try registry.begin("x", sourceURL: nil, kind: .replace) else {
            Issue.record("the replace did not start")
            return
        }
        let admitted = try registry.admit("x", token: token, bytes: 64)
        #expect(admitted && registry.bytes == 192 && registry.evictedUnreported.isEmpty)
        // Another load evicts the old page of "x" meanwhile.
        try Self.land(["y"], in: &registry, census)
        #expect(registry.resident("x") == nil && registry.evictedUnreported == ["x"])

        // The replace lands: "x" is resident again and its eviction is not reported.
        var landed = registry
        let lands = landed.complete("x", token: token, Warning.resident("x", bytes: 64, census))
        #expect(lands && landed.resident("x") != nil && landed.bytes == 192)
        #expect(landed.evictedUnreported.isEmpty)
        let afterLanding = landed.takeEvictions()
        #expect(afterLanding == [])

        // The replace fails: "x" stays evicted and is reported.
        var failed = registry
        failed.fail("x", token: token, .gpuFailure("upload"))
        #expect(failed.resident("x") == nil && failed.bytes == 128)
        let afterFailing = Self.takeTwice(&failed)
        #expect(afterFailing == [["x"], []])

        // A completion under a token that is not the id's lands nothing and takes nothing from the list.
        var superseded = registry
        let other = superseded.complete("x", token: token + 1000, Warning.resident("x", bytes: 64, census))
        #expect(!other && superseded.resident("x") == nil && superseded.evictedUnreported == ["x"])
    }

    @Test func `E-MEM-7 a purge lists nothing and keeps what the budget evicted`() throws {
        let census = PageCensus()
        var registry = try Self.registry(budget: .max, landing: ["a", "b"], census)
        _ = registry.pin(naming: ["a", "b"])
        _ = registry.pin(naming: ["a"])
        let unused = registry.purge(.unused)
        #expect(unused == 64 && registry.resident("b") == nil && registry.evictedUnreported.isEmpty)
        let all = registry.purge(.all)
        #expect(all == 64 && registry.residentCount == 0 && registry.evictedUnreported.isEmpty)
        let taken = registry.takeEvictions()
        #expect(taken == [])

        // What the budget evicted before a purge is still owed its report, and the purged page beside it is not.
        var small = try Self.registry(budget: 64, landing: ["a", "b"], census)
        #expect(small.evictedUnreported == ["a"])
        let purged = small.purge(.all)
        #expect(purged == 64 && small.residentCount == 0)
        let owed = Self.takeTwice(&small)
        #expect(owed == [["a"], []])
    }

    @Test func `E-MEM-7 control without clearing the list the second take repeats it`() throws {
        let census = PageCensus()
        var registry = try Self.registry(budget: 64, landing: ["a", "b"], census)
        #expect(registry.controls.clearsEvictions)
        var broken = registry
        broken.controls.clearsEvictions = false
        let repeated = Self.takeTwice(&broken)
        #expect(repeated == [["a"], ["a"]])
        // The same registry as the product has it hands the eviction out once.
        let once = Self.takeTwice(&registry)
        #expect(once == [["a"], []])
    }

    @Test func `E-MEM-7 the list matches a model over 1000 seeded sequences`() throws {
        let census = PageCensus()
        let ids = (0..<5).map { TextureID("t\($0)") }
        var taken = 0
        var several = 0
        var overtaken = 0
        var forgotten = 0
        for seed in 0..<1000 {
            var random = SplitMix64(seed: 0x68_0000 + UInt64(seed))
            var registry = TextureRegistry(budget: Int.random(in: 30...90, using: &random))
            // The ids owed a report, kept apart from the registry.
            var model = Set<TextureID>()
            for step in 0..<40 {
                let id = ids[Int.random(in: 0..<ids.count, using: &random)]
                let size = Int.random(in: 1...30, using: &random)
                switch Int.random(in: 0..<9, using: &random) {
                case 0, 1, 2, 3:
                    // A load, or a replace of a known id; one in four fails in its upload.
                    let replaces = Bool.random(using: &random)
                    let fails = Int.random(in: 0..<4, using: &random) == 0
                    let kind: TextureRegistry.Kind = registry.entries[id] != nil && replaces ? .replace : .load
                    guard case .start(let token) = try registry.begin(id, sourceURL: nil, kind: kind) else {
                        // Nothing started: the id is resident, so it was never owed a report.
                        #expect(!model.contains(id), "seed \(seed) step \(step)")
                        break
                    }
                    if model.remove(id) != nil { overtaken += 1 }
                    let before = ids.filter { $0 != id && registry.resident($0) != nil }
                    do {
                        guard try registry.admit(id, token: token, bytes: size) else { break }
                    } catch {
                        registry.fail(id, token: token, error)
                        #expect(before.allSatisfy { registry.resident($0) != nil }, "seed \(seed) step \(step)")
                        break
                    }
                    // Which residents the budget took is the registry's to choose (E-MEM-1); each is owed a report.
                    model.formUnion(before.filter { registry.resident($0) == nil })
                    if fails {
                        registry.fail(id, token: token, .gpuFailure("upload"))
                    } else {
                        let landed = registry.complete(id, token: token, Warning.resident(id, bytes: size, census))
                        #expect(landed, "seed \(seed) step \(step)")
                    }
                case 4:
                    registry.unload(id)
                    if model.remove(id) != nil { forgotten += 1 }
                case 5:
                    _ = registry.pin(naming: Set(ids.filter { _ in Bool.random(using: &random) }))
                case 6:
                    // A purge is reported by its own event: it adds nothing and takes nothing.
                    _ = registry.purge(Bool.random(using: &random) ? .all : .unused)
                default:
                    let expected = model.sorted { $0.name < $1.name }
                    let got = registry.takeEvictions()
                    #expect(got == expected, "seed \(seed) step \(step)")
                    taken += expected.isEmpty ? 0 : 1
                    several += expected.count > 1 ? 1 : 0
                    model.removeAll()
                }
                #expect(registry.evictedUnreported == model, "seed \(seed) step \(step)")
                let evicted = registry.evictedUnreported.allSatisfy { id in
                    if case .evicted = registry.entries[id]?.state { true } else { false }
                }
                #expect(evicted, "seed \(seed) step \(step)")
            }
        }
        // The sequences reach every case: lists of one and of several ids, ids overtaken by a load and unloaded.
        #expect(taken > 0 && several > 0 && overtaken > 0 && forgotten > 0)
    }

    // MARK: E-MEM-7, the library

    @Test func `E-MEM-7 the library hands out its evictions once`() async throws {
        let (library, _) = TextureLibrary.fake(budget: 128)
        #expect(library.takeEvictions() == [])
        for id in ["a", "b", "c"] {
            _ = try await library.load(TextureID(id), from: try Library.flat(.red))
        }
        #expect(library.info("a") == nil)
        #expect(library.takeEvictions() == ["a"])
        #expect(library.takeEvictions() == [])
        // "a" comes back and takes "b" with it; unloading "b" before anyone asks leaves nothing to report.
        _ = try await library.load("a", from: try Library.flat(.red))
        #expect(library.registry.evictedUnreported == ["b"])
        library.unload("b")
        #expect(library.takeEvictions() == [])
    }
}
