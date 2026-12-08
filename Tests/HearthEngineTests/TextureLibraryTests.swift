import Foundation
@testable import HearthEngine
import HearthHarness
import os
import Testing

/// The library over a hand-driven back end: residency, frames, preload, replace, budget and purge. No GPU.
@Suite struct TextureLibraryTests {
    static let target = RenderTarget(width: 16, height: 16)

    /// A one-level 4x4 RGBA8 container in `color` (64 bytes on the fake).
    static func flat(_ color: RGBA8, _ width: Int = 4, _ height: Int = 4, regions: [TextureRegion] = []) throws -> TextureSource {
        .bytes(try TextureFixtures.flatLevels(width: width, height: height, levels: 1, regions: regions) { _ in color })
    }

    static func plan(_ library: TextureLibrary, _ quads: [Quad], _ options: RenderOptions = RenderOptions()) throws -> FramePlan {
        let frame = FrameDescription(quads: quads)
        let table = library.pin()
        let plan = try FramePlan(frame: frame, target: target, options: options, table: table)
        library.recordUse(plan.used, of: table)
        return plan
    }

    static func quad(_ id: TextureID) -> Quad {
        Quad(x: 0, y: 0, width: 4, height: 4, texture: id)
    }

    /// Whether `table` holds `id` resident, and its page.
    static func page(_ table: TextureTable, _ id: TextureID) -> (any TexturePage)? {
        if case .resident(_, let resident) = table.lookup(id) { resident.page } else { nil }
    }

    final class Recorder: Sendable {
        private let values = OSAllocatedUnfairLock(initialState: [Double]())
        func record(_ value: Double) { values.withLock { $0.append(value) } }
        var all: [Double] { values.withLock { $0 } }
    }

    // MARK: E-TEX-5

    @Test func `E-TEX-5 a frame during a pending load draws without it`() async throws {
        let gate = Gate()
        let (library, backend) = TextureLibrary.fake(.init(gate: gate))
        let source = try Self.flat(.red)
        let load = Task { try await library.load("late", from: source) }
        await gate.arrived(1)
        let during = try Self.plan(library, [Self.quad("late"), Quad(x: 4, y: 0, width: 1, height: 1, color: .blue)])
        #expect(during.draws == [FramePlan.Draw(firstVertex: 0, source: .color(.blue), blend: .opaque)])
        #expect(during.nonResident == ["late"])
        #expect(library.usage.pendingCount == 1 && library.usage.residentCount == 0)
        gate.open()
        let info = try await load.value
        #expect(info.width == 4 && info.levelCount == 1)
        let after = try Self.plan(library, [Self.quad("late")])
        #expect(after.draws.count == 1 && after.nonResident.isEmpty)
        #expect(backend.uploads.count == 1)
    }

    @MainActor
    @Test func `E-TEX-5 decode and upload run off the main thread`() async throws {
        let (library, backend) = TextureLibrary.fake()
        _ = try await library.load("a", from: try Self.flat(.red))
        let uploads = backend.uploads
        #expect(uploads.count == 1)
        #expect(uploads.allSatisfy { !$0.onMainThread })
    }

    @Test func `E-TEX-5 the caller's placeholder is drawn`() async throws {
        let gate = Gate()
        let (library, _) = TextureLibrary.fake(.init(gate: gate))
        let load = Task { try await library.load("late", from: try Self.flat(.red)) }
        await gate.arrived(1)
        let plan = try Self.plan(library, [Self.quad("late"), Self.quad("late")], RenderOptions(nonResident: .placeholder(.green)))
        #expect(plan.draws == [FramePlan.Draw(firstVertex: 0, source: .color(.green), blend: .opaque), FramePlan.Draw(firstVertex: 6, source: .color(.green), blend: .opaque)])
        #expect(plan.nonResident == ["late"])
        #expect(RenderOptions().nonResident == .drawNothing)
        gate.open()
        _ = try await load.value
    }

    @Test func `E-TEX-5 a failed load leaves the id non-resident and throws`() async throws {
        let (library, backend) = TextureLibrary.fake(.init(refuseAllocation: true))
        await #expect(throws: EngineError.gpuFailure("texture page: the device returned nothing")) {
            _ = try await library.load("a", from: try Self.flat(.red))
        }
        #expect(try Self.plan(library, [Self.quad("a")]).nonResident == ["a"])
        backend.change { $0.refuseAllocation = false; $0.failUploads = true }
        await #expect(throws: EngineError.gpuFailure("texture upload: refused by the fake")) {
            _ = try await library.load("a", from: try Self.flat(.red))
        }
        #expect(try Self.plan(library, [Self.quad("a")]).draws.isEmpty)
        #expect(library.usage.bytes == 0 && library.usage.residentCount == 0)
        #expect(backend.census.live == 0)
        backend.change { $0.failUploads = false }
        _ = try await library.load("a", from: try Self.flat(.red))
        #expect(try Self.plan(library, [Self.quad("a")]).draws.count == 1)
        #expect(library.usage.bytes == 64)
    }

    @Test func `E-TEX-5 an id never requested still throws missingTexture`() async throws {
        let (library, _) = TextureLibrary.fake()
        _ = try await library.load("a", from: try Self.flat(.red))
        #expect(throws: EngineError.missingTexture("b")) { try Self.plan(library, [Self.quad("a"), Self.quad("b")]) }
        let fallback = try Self.plan(library, [Self.quad("b")], RenderOptions(missingTexture: .fallback))
        #expect(fallback.draws == [FramePlan.Draw(firstVertex: 0, source: .color(RenderOptions.fallbackColor), blend: .opaque)])
        #expect(fallback.nonResident.isEmpty)
    }

    @Test func `E-TEX-5 the frame that pinned before the fence does not see the texture`() async throws {
        let gate = Gate()
        let (library, _) = TextureLibrary.fake(.init(gate: gate))
        let load = Task { try await library.load("a", from: try Self.flat(.red)) }
        await gate.arrived(1)
        let pinned = library.pin(naming: ["a"])
        gate.open()
        _ = try await load.value
        #expect(Self.page(pinned, "a") == nil)
        #expect(try FramePlan(frame: FrameDescription(quads: [Self.quad("a")]), target: Self.target, options: RenderOptions(), table: pinned).draws.isEmpty)
        #expect(Self.page(library.pin(naming: ["a"]), "a") != nil)
    }

    @Test func `E-TEX-5 two loads of one id`() async throws {
        let gate = Gate()
        let joins = Gate()
        let (library, backend) = TextureLibrary.fake(.init(gate: gate), joins: joins)
        let source = try Self.flat(.red)
        let first = Task { try await library.load("a", from: source) }
        await gate.arrived(1)
        let second = Task { try await library.load("a", from: source) }
        await joins.arrived(1)
        gate.open()
        let (a, b) = (try await first.value, try await second.value)
        #expect(a == b)
        #expect(backend.uploads.count == 1)
        // Once resident, a load is answered without an upload.
        #expect(try await library.load("a", from: source) == a)
        #expect(backend.uploads.count == 1)
    }

    /// Holds the synchronous install that makes the fake's first page until `release` is signalled: by the next
    /// page made, a load joining, or the overlapping load ending. On a regression the test fails instead of hanging.
    static func holdInstall(_ backend: FakePageBackend, release: DispatchSemaphore, _ body: @escaping @Sendable () -> Void) {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        backend.change {
            $0.onMakePage = {
                let now = calls.withLock { count in
                    count += 1
                    return count
                }
                if now == 1 {
                    body()
                    release.wait()
                } else {
                    release.signal()
                }
            }
        }
    }

    /// A library over `backend` whose joins signal `release`.
    static func library(_ backend: FakePageBackend, release: DispatchSemaphore) -> TextureLibrary {
        TextureLibrary(backend: backend, budget: .max, onJoin: { _ in release.signal() })
    }

    @Test func `E-TEX-5 a load that meets a synchronous install supersedes it`() async throws {
        let release = DispatchSemaphore(value: 0)
        let backend = FakePageBackend()
        let library = Self.library(backend, release: release)
        let blue = try TextureContainer(data: TextureFixtures.flatLevels(width: 4, height: 4, levels: 1) { _ in .blue })
        let red = try Self.flat(.red, 8, 8)
        let load = OSAllocatedUnfairLock<Task<TextureInfo, any Error>?>(initialState: nil)
        // The install's page is made and held until the load, started then, has made its own.
        Self.holdInstall(backend, release: release) {
            load.withLock {
                $0 = Task {
                    defer { release.signal() }
                    return try await library.load("a", from: red)
                }
            }
        }
        try await Task.detached { try library.install("a", blue) }.value
        let info = try await #require(load.withLock { $0 }).value
        // The later call wins: the load's 8x8 page is resident, the install's page was dropped unaccounted.
        #expect(info.width == 8 && library.info("a")?.width == 8)
        #expect(backend.uploads.count == 1 && backend.census.live == 1)
        #expect(library.usage.bytes == 8 * 8 * 4 && library.usage.pendingCount == 0)
    }

    @Test func `E-TEX-5 a load that meets an install which superseded a load runs its own`() async throws {
        let gate = Gate()
        let release = DispatchSemaphore(value: 0)
        let backend = FakePageBackend(.init(gate: gate))
        let library = Self.library(backend, release: release)
        let first = Task { try await library.load("a", from: try Self.flat(.red)) }
        await gate.arrived(1)
        // The install supersedes the first load; a load during the install finds the first load's task, which is
        // no longer the entry's, and starts its own rather than joining a load that will land nowhere.
        let blue = try TextureContainer(data: TextureFixtures.flatLevels(width: 4, height: 4, levels: 1) { _ in .blue })
        let green = try Self.flat(.green, 2, 2)
        let third = OSAllocatedUnfairLock<Task<TextureInfo, any Error>?>(initialState: nil)
        Self.holdInstall(backend, release: release) {
            third.withLock { $0 = Task { try await library.load("a", from: green) } }
        }
        try await Task.detached { try library.install("a", blue) }.value
        gate.open()
        _ = try await first.value
        let info = try await #require(third.withLock { $0 }).value
        #expect(info.width == 2 && library.info("a")?.width == 2)
        #expect(library.usage.bytes == 2 * 2 * 4 && library.usage.pendingCount == 0)
        #expect(backend.census.live == 1)
    }

    @Test func `E-TEX-5 an unload during a synchronous install drops it`() async throws {
        let release = DispatchSemaphore(value: 1)
        let backend = FakePageBackend()
        let library = Self.library(backend, release: release)
        Self.holdInstall(backend, release: release) { library.unload("a") }
        let blue = try TextureContainer(data: TextureFixtures.flatLevels(width: 4, height: 4, levels: 1) { _ in .blue })
        try library.install("a", blue)
        #expect(library.info("a") == nil && library.registry.entries["a"] == nil)
        #expect(backend.uploads.isEmpty && backend.census.live == 0 && library.usage.bytes == 0)
    }

    @Test func `E-TEX-5 unload during a pending load`() async throws {
        let gate = Gate()
        let (library, backend) = TextureLibrary.fake(.init(gate: gate))
        let load = Task { try await library.load("a", from: try Self.flat(.red)) }
        await gate.arrived(1)
        #expect(library.usage.bytes == 64)
        library.unload("a")
        gate.open()
        _ = try await load.value
        #expect(library.usage == TextureUsage(bytes: 0, layerBytes: 0, budget: .max, residentCount: 0, pendingCount: 0))
        #expect(throws: EngineError.missingTexture("a")) { try Self.plan(library, [Self.quad("a")]) }
        #expect(backend.census.live == 0)
    }

    @Test func `E-HAR-4 ASTC on a device without it throws unsupportedTextureEncoding`() async throws {
        let (library, backend) = TextureLibrary.fake(.init(supportsASTC: false))
        let file = KTX2File(encoding: .astc4x4, colorSpace: .linear, alpha: .premultiplied, width: 4, height: 4, levels: [ASTCBlock.constant(.red)])
        await #expect(throws: EngineError.unsupportedTextureEncoding(.astc4x4)) {
            _ = try await library.load("a", from: .bytes(file.encode()))
        }
        #expect(backend.specs.isEmpty)
    }

    @Test func `E-HAR-4 a malformed container fails the load with its fault`() async throws {
        let (library, backend) = TextureLibrary.fake()
        await #expect(throws: EngineError.malformedContainer(.truncated)) {
            _ = try await library.load("a", from: .bytes(Data([1, 2, 3])))
        }
        #expect(backend.specs.isEmpty && backend.census.total == 0)
    }

    // MARK: E-TEX-6, the library half

    @Test func `E-TEX-6 a failed upload command buffer is a typed error`() async throws {
        let (library, backend) = TextureLibrary.fake(.init(failUploads: true))
        await #expect(throws: EngineError.gpuFailure("texture upload: refused by the fake")) {
            _ = try await library.load("a", from: try Self.flat(.red))
        }
        #expect(library.usage.bytes == 0 && library.usage.residentCount == 0)
        #expect(backend.census.total == 1 && backend.census.live == 0)
        guard case .failed(let error) = library.registry.entries["a"]?.state else {
            Issue.record("a failed upload does not leave the entry failed")
            return
        }
        #expect(error == .gpuFailure("texture upload: refused by the fake"))
    }

    @Test func `E-TEX-6 a texture is not visible before its fence`() async throws {
        let gate = Gate()
        let (library, _) = TextureLibrary.fake(.init(gate: gate))
        let load = Task { try await library.load("a", from: try Self.flat(.red)) }
        await gate.arrived(1)
        // Allocated and accounted, but not in the table until the upload completed.
        #expect(library.usage.bytes == 64)
        #expect(Self.page(library.registry.table, "a") == nil)
        gate.open()
        _ = try await load.value
        #expect(Self.page(library.registry.table, "a") != nil)
    }

    // MARK: E-TEX-8

    @Test func `E-TEX-8 progress runs from 0 to 1 and never falls`() async throws {
        let (library, _) = TextureLibrary.fake()
        let recorder = Recorder()
        let members = try (0..<5).map { TextureSet.Member(TextureID("m\($0)"), try Self.flat(RGBA8(UInt8($0), 0, 0))) }
        let result = await library.preload(TextureSet(name: "village", members: members)) { recorder.record($0) }
        #expect(recorder.all == [0, 0.2, 0.4, 0.6, 0.8, 1])
        #expect(zip(recorder.all, recorder.all.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(recorder.all.filter { $0 == 1 }.count == 1)
        #expect(result == PreloadResult(resident: members.map(\.id), failures: [:]))
    }

    @Test func `E-TEX-8 no upload after completion`() async throws {
        let (library, backend) = TextureLibrary.fake()
        let members = try (0..<4).map { TextureSet.Member(TextureID("m\($0)"), try Self.flat(.white)) }
        _ = await library.preload(TextureSet(name: "set", members: members)) { _ in }
        let uploads = backend.uploads.count
        #expect(uploads == 4)
        for _ in 0..<10 {
            let plan = try Self.plan(library, members.map { Self.quad($0.id) })
            #expect(plan.draws.count == 4 && plan.nonResident.isEmpty)
        }
        #expect(backend.uploads.count == uploads)
    }

    @Test func `E-TEX-8 a failing member is reported and the rest load`() async throws {
        let (library, _) = TextureLibrary.fake(.init(supportsASTC: false))
        let astc = KTX2File(encoding: .astc4x4, colorSpace: .linear, alpha: .premultiplied, width: 4, height: 4, levels: [ASTCBlock.constant(.red)])
        let members = [
            TextureSet.Member("good1", try Self.flat(.red)), TextureSet.Member("broken", .bytes(Data([0]))),
            TextureSet.Member("refused", .bytes(astc.encode())), TextureSet.Member("good2", try Self.flat(.blue)),
        ]
        let recorder = Recorder()
        let result = await library.preload(TextureSet(name: "set", members: members)) { recorder.record($0) }
        #expect(recorder.all == [0, 0.25, 0.5, 0.75, 1])
        #expect(result.failures == ["broken": .malformedContainer(.truncated), "refused": .unsupportedTextureEncoding(.astc4x4)])
        #expect(result.resident == ["good1", "good2"])
    }

    @Test func `E-TEX-8 an empty set, a set of one, a member listed twice`() async throws {
        let (library, backend) = TextureLibrary.fake()
        let empty = Recorder()
        let none = await library.preload(TextureSet(name: "empty", members: [])) { empty.record($0) }
        #expect(empty.all == [0, 1])
        #expect(none == PreloadResult(resident: [], failures: [:]))
        let one = Recorder()
        _ = await library.preload(TextureSet(name: "one", members: [TextureSet.Member("a", try Self.flat(.red))])) { one.record($0) }
        #expect(one.all == [0, 1])
        let twice = Recorder()
        let member = TextureSet.Member("b", try Self.flat(.red))
        let result = await library.preload(TextureSet(name: "twice", members: [member, member])) { twice.record($0) }
        #expect(twice.all == [0, 1])
        #expect(result.resident == ["b"])
        #expect(backend.uploads.count == 2)
    }

    @Test func `E-TEX-8 a member already resident`() async throws {
        let (library, backend) = TextureLibrary.fake()
        _ = try await library.load("a", from: try Self.flat(.red))
        let recorder = Recorder()
        let result = await library.preload(TextureSet(name: "set", members: [TextureSet.Member("a", try Self.flat(.red)), TextureSet.Member("b", try Self.flat(.red))])) { recorder.record($0) }
        #expect(recorder.all == [0, 0.5, 1])
        #expect(result.resident == ["a", "b"])
        #expect(backend.uploads.count == 2)
    }

    @Test func `E-TEX-8 a set larger than the budget`() async throws {
        let (library, _) = TextureLibrary.fake(budget: 128)
        let members = try (0..<4).map { TextureSet.Member(TextureID("m\($0)"), try Self.flat(.red)) }
        let result = await library.preload(TextureSet(name: "big", members: members)) { _ in }
        #expect(result.resident == ["m2", "m3"])
        #expect(result.failures.isEmpty)
        #expect(library.usage.bytes == 128)
    }

    // MARK: E-TEX-10

    @Test func `E-TEX-10 the same in the registry`() async throws {
        let (library, backend) = TextureLibrary.fake()
        _ = try await library.load("a", from: try Self.flat(.red))
        let inFlight = library.pin(naming: ["a"])
        weak let old = Self.page(inFlight, "a") as? FakePage
        let info = try await library.replace("a", with: try Self.flat(.blue, 8, 8))
        #expect(info.width == 8)
        #expect(old != nil)
        #expect(Self.page(inFlight, "a") === old)
        let next = library.pin(naming: ["a"])
        #expect(Self.page(next, "a") !== old)
        #expect(library.info("a")?.width == 8)
        #expect(backend.census.live == 2)
        _ = consume inFlight
        #expect(old == nil)
        #expect(backend.census.live == 1)
    }

    @Test func `E-TEX-10 replacing an unknown id throws missingTexture`() async throws {
        let (library, backend) = TextureLibrary.fake()
        await #expect(throws: EngineError.missingTexture("ghost")) {
            _ = try await library.replace("ghost", with: try Self.flat(.red))
        }
        #expect(backend.census.total == 0)
        #expect(library.registry.entries.isEmpty)
    }

    @Test func `E-TEX-10 a replacement with other regions`() async throws {
        let (library, _) = TextureLibrary.fake()
        _ = try await library.load("a", from: try Self.flat(.red, regions: [TextureRegion(name: "r", x: 0, y: 0, width: 2, height: 2)]))
        let frame = FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: "a", region: "r")])
        let inFlight = library.pin(naming: ["a"])
        _ = try await library.replace("a", with: try Self.flat(.red, regions: [TextureRegion(name: "s", x: 0, y: 0, width: 2, height: 2)]))
        #expect(try FramePlan(frame: frame, target: Self.target, options: RenderOptions(), table: inFlight).draws.count == 1)
        #expect(throws: EngineError.missingRegion("a", "r")) {
            try FramePlan(frame: frame, target: Self.target, options: RenderOptions(), table: library.pin(naming: ["a"]))
        }
    }

    @Test func `E-TEX-10 two replaces in a row, and a replace of a pending or evicted id`() async throws {
        let gate = Gate()
        let (library, backend) = TextureLibrary.fake(budget: 128, .init(gate: gate))
        // A replace issued while the first load is still uploading supersedes it.
        let load = Task { try await library.load("a", from: try Self.flat(.red)) }
        await gate.arrived(1)
        let replace = Task { try await library.replace("a", with: try Self.flat(.green)) }
        await gate.arrived(2)
        gate.open()
        _ = try await load.value
        _ = try await replace.value
        #expect(library.usage.residentCount == 1 && library.usage.bytes == 64)
        _ = try await library.replace("a", with: try Self.flat(.blue))
        _ = try await library.replace("a", with: try Self.flat(.white))
        #expect(backend.census.live == 1)
        // Evict "a" by filling the budget with "b" and "c", then replace the evicted id.
        _ = try await library.load("b", from: try Self.flat(.red))
        _ = try await library.load("c", from: try Self.flat(.red))
        #expect(library.info("a") == nil)
        library.unload("b")
        library.unload("c")
        _ = try await library.replace("a", with: try Self.flat(.red))
        #expect(library.info("a") != nil)
        #expect(backend.census.live == 1)
    }

    @Test func `E-TEX-10 a replacement of another size and encoding`() async throws {
        let (library, _) = TextureLibrary.fake()
        _ = try await library.load("a", from: try Self.flat(.red, 8, 8))
        #expect(library.usage.bytes == 256)
        let astc = KTX2File(encoding: .astc4x4, colorSpace: .sRGB, alpha: .straight, width: 8, height: 4, levels: [ASTCBlock.level(width: 8, height: 4) { _, _ in .red }])
        let info = try await library.replace("a", with: .bytes(astc.encode()))
        #expect(info.encoding == .astc4x4 && info.colorSpace == .sRGB && info.alpha == .straight)
        #expect(library.usage.bytes == 32)
    }

    // MARK: E-TEX-11

    @Test func `E-TEX-11 every way a replacement fails keeps the old resource`() async throws {
        let (library, backend) = TextureLibrary.fake(budget: 1000)
        let old = try await library.load("a", from: try Self.flat(.red))
        let failures: [(String, TextureSource, @Sendable (inout FakePageBackend.Behaviour) -> Void, EngineError)] = [
            ("malformed", .bytes(Data([1])), { _ in }, .malformedContainer(.truncated)),
            ("over budget", try Self.flat(.red, 32, 32), { _ in }, .textureOverBudget(id: "a", bytes: 4096, budget: 1000)),
            ("page too large", .bytes(KTX2File(encoding: .rgba8, colorSpace: .linear, alpha: .premultiplied, width: 8193, height: 1, levels: [[]]).encode()), { _ in }, .texturePageTooLarge(width: 8193, height: 1)),
            ("allocation refused", try Self.flat(.blue), { $0.refuseAllocation = true }, .gpuFailure("texture page: the device returned nothing")),
            ("upload failed", try Self.flat(.blue), { $0.failUploads = true }, .gpuFailure("texture upload: refused by the fake")),
        ]
        for (name, source, behaviour, error) in failures {
            backend.change(behaviour)
            await #expect(throws: error, "\(name)") {
                _ = try await library.replace("a", with: source)
            }
            backend.change { $0 = FakePageBackend.Behaviour() }
            #expect(library.info("a") == old, "\(name)")
            #expect(library.usage.bytes == 64, "\(name)")
            #expect(backend.census.live == 1, "\(name)")
            #expect(try Self.plan(library, [Self.quad("a")]).draws.count == 1, "\(name)")
        }
    }

    @Test func `E-TEX-11 a failed replace then a good one`() async throws {
        let (library, backend) = TextureLibrary.fake()
        _ = try await library.load("a", from: try Self.flat(.red))
        await #expect(throws: EngineError.malformedContainer(.truncated)) { _ = try await library.replace("a", with: .bytes(Data())) }
        let info = try await library.replace("a", with: try Self.flat(.blue, 2, 2))
        #expect(library.info("a") == info)
        #expect(backend.census.live == 1)
        #expect(library.usage.bytes == 16)
    }

    @Test func `E-TEX-11 a failed replace while a frame is in flight`() async throws {
        let (library, _) = TextureLibrary.fake()
        _ = try await library.load("a", from: try Self.flat(.red))
        let inFlight = library.pin(naming: ["a"])
        let before = Self.page(inFlight, "a")
        await #expect(throws: EngineError.malformedContainer(.truncated)) { _ = try await library.replace("a", with: .bytes(Data([0]))) }
        #expect(Self.page(inFlight, "a") === before)
        #expect(Self.page(library.pin(naming: ["a"]), "a") === before)
    }

    // MARK: E-MEM-1

    @Test func `E-MEM-1 the total is the sum of allocated sizes`() async throws {
        let (library, _) = TextureLibrary.fake(.init(allocatedSize: { $0.width * 1000 + 16384 }))
        for (index, width) in [1, 4, 16].enumerated() {
            _ = try await library.load(TextureID("t\(index)"), from: try Self.flat(.red, width, 4))
        }
        #expect(library.usage.bytes == 21000 + 3 * 16384)
        #expect(library.usage.residentCount == 3)
        #expect(library.info("t2")?.bytes == 32384)
    }

    @Test func `E-MEM-1 a load beyond the budget evicts the least recently used`() async throws {
        let (library, _) = TextureLibrary.fake(budget: 192)
        for id in ["A", "B", "C"] {
            _ = try await library.load(TextureID(id), from: try Self.flat(.red))
        }
        _ = try Self.plan(library, [Self.quad("A")])
        _ = try await library.load("D", from: try Self.flat(.red))
        #expect(library.info("B") == nil)
        #expect(library.info("A") != nil && library.info("C") != nil && library.info("D") != nil)
        _ = try await library.load("E", from: try Self.flat(.red))
        #expect(library.info("C") == nil && library.info("A") != nil)
        #expect(library.usage.bytes == 192)
    }

    @Test func `E-MEM-1 a page larger than the budget throws and evicts nothing`() async throws {
        let (library, _) = TextureLibrary.fake(budget: 100)
        _ = try await library.load("a", from: try Self.flat(.red))
        await #expect(throws: EngineError.textureOverBudget(id: "big", bytes: 256, budget: 100)) {
            _ = try await library.load("big", from: try Self.flat(.red, 8, 8))
        }
        #expect(library.info("a") != nil && library.usage.bytes == 64)
    }

    @Test func `E-MEM-1 a page that cannot fit beside pending loads throws and evicts nothing`() async throws {
        let gate = Gate()
        let (library, backend) = TextureLibrary.fake(budget: 128)
        _ = try await library.load("resident", from: try Self.flat(.red))
        backend.change { $0.gate = gate }
        let pending = Task { try await library.load("pending", from: try Self.flat(.red)) }
        await gate.arrived(1)
        backend.change { $0.gate = nil }
        // 64 pending bytes cannot be evicted: 128 more do not fit even with the resident page gone.
        await #expect(throws: EngineError.textureOverBudget(id: "big", bytes: 128, budget: 128)) {
            _ = try await library.load("big", from: try Self.flat(.red, 8, 4))
        }
        #expect(library.info("resident") != nil)
        #expect(library.usage.bytes == 128)
        gate.open()
        _ = try await pending.value
    }

    @Test func `E-MEM-1 exactly the budget fits, one byte more evicts`() async throws {
        let (exact, _) = TextureLibrary.fake(budget: 128)
        _ = try await exact.load("a", from: try Self.flat(.red))
        _ = try await exact.load("b", from: try Self.flat(.red))
        #expect(exact.usage.residentCount == 2 && exact.usage.bytes == 128)
        let (short, _) = TextureLibrary.fake(budget: 127)
        _ = try await short.load("a", from: try Self.flat(.red))
        _ = try await short.load("b", from: try Self.flat(.red))
        #expect(short.usage.residentCount == 1 && short.info("a") == nil && short.usage.bytes == 64)
    }

    @Test func `E-MEM-1 budget zero, one resident, unload of the last`() async throws {
        let (zero, _) = TextureLibrary.fake(budget: 0)
        await #expect(throws: EngineError.textureOverBudget(id: "a", bytes: 64, budget: 0)) {
            _ = try await zero.load("a", from: try Self.flat(.red))
        }
        let (negative, _) = TextureLibrary.fake(budget: -5)
        #expect(negative.usage.budget == 0)
        let (library, backend) = TextureLibrary.fake()
        _ = try await library.load("a", from: try Self.flat(.red))
        #expect(library.usage.bytes == 64)
        library.unload("a")
        #expect(library.usage.bytes == 0 && backend.census.live == 0)
    }

    @Test func `E-MEM-1 an evicted id is non-resident and comes back by load`() async throws {
        let (library, _) = TextureLibrary.fake(budget: 64)
        _ = try await library.load("a", from: try Self.flat(.red))
        _ = try await library.load("b", from: try Self.flat(.red))
        let plan = try Self.plan(library, [Self.quad("a")])
        #expect(plan.draws.isEmpty && plan.nonResident == ["a"])
        _ = try await library.load("a", from: try Self.flat(.red))
        #expect(try Self.plan(library, [Self.quad("a")]).draws.count == 1)
    }

    @Test func `E-MEM-1 a page pinned by a frame in flight can be evicted`() async throws {
        let (library, backend) = TextureLibrary.fake(budget: 64)
        _ = try await library.load("a", from: try Self.flat(.red))
        let inFlight = library.pin(naming: ["a"])
        _ = try await library.load("b", from: try Self.flat(.red))
        #expect(library.usage.bytes == 64 && library.info("a") == nil)
        #expect(Self.page(inFlight, "a") != nil)
        #expect(backend.census.live == 2)
        _ = consume inFlight
        #expect(backend.census.live == 1)
    }

    /// One event of the accounting property, drawn before it is applied so it can be applied to two registries.
    struct AccountingEvent {
        var id: Int
        var op: Int
        var replace: Bool
        var size: Int
        var purgeAll: Bool
    }

    /// Applies `event` to `registry`, naming id `i` as `name(i)`, and checks the per-event invariants.
    static func apply(_ event: AccountingEvent, to registry: inout TextureRegistry, name: (Int) -> TextureID, census: PageCensus) {
        let id = name(event.id)
        switch event.op {
        case 0, 1, 2:
            let kind: TextureRegistry.Kind = registry.entries[id] != nil && event.replace ? .replace : .load
            guard case .start(let token) = (try? registry.begin(id, sourceURL: nil, kind: kind)) else { break }
            let residents = registry.entries.compactMap { key, entry -> (TextureID, UInt64)? in
                if key != id, case .resident = entry.state { (key, entry.lastUse) } else { nil }
            }
            let before = Set(residents.map(\.0))
            do {
                guard try registry.admit(id, token: token, bytes: event.size) else { break }
            } catch {
                registry.fail(id, token: token, error)
                #expect(Set(registry.entries.compactMap { key, entry in if case .resident = entry.state { key } else { nil } }).isSuperset(of: before))
                break
            }
            let evicted = before.filter { registry.resident($0) == nil }
            let kept = before.subtracting(evicted)
            let oldestKept = residents.filter { kept.contains($0.0) }.map(\.1).min() ?? .max
            #expect(residents.filter { evicted.contains($0.0) }.allSatisfy { $0.1 < oldestKept })
            let spec = TextureSpec(purpose: .page, format: .rgba8, width: 1, height: 1, levelCount: 1, usage: .shaderRead, storage: .private)
            let info = TextureInfo(id: id, width: 1, height: 1, levelCount: 1, encoding: .rgba8, colorSpace: .linear, alpha: .premultiplied, regions: [:], bytes: event.size)
            _ = registry.complete(id, token: token, ResidentTexture(page: FakePage(spec: spec, allocatedSize: event.size, census: census), info: info))
        case 3:
            _ = registry.pin(naming: [id])
        case 4:
            registry.unload(id)
        default:
            _ = registry.purge(event.purgeAll ? .all : .unused)
        }
        let sum = registry.entries.values.reduce(0) { total, entry in
            if case .resident(let resident) = entry.state { total + resident.page.allocatedSize } else { total }
        }
        #expect(registry.bytes == sum)
        #expect(registry.bytes <= registry.budget)
        #expect(registry.table.index.count == registry.entries.count)
    }

    @Test func `E-MEM-1 accounting`() {
        var random = SplitMix64(seed: 0x3E31)
        let census = PageCensus()
        for _ in 0..<1000 {
            let budget = Int.random(in: 0...6, using: &random) * 10
            var registry = TextureRegistry(budget: budget)
            // The same events under other names, so the table's slots are numbered differently: the outcome must
            // not depend on the numbering.
            var renamed = TextureRegistry(budget: budget)
            let permutation = Array(0..<6).shuffled(using: &random)
            func residents(_ registry: TextureRegistry) -> [TextureID: Int] {
                registry.entries.reduce(into: [:]) { out, item in
                    if case .resident(let resident) = item.value.state { out[item.key] = resident.page.allocatedSize }
                }
            }
            for _ in 0..<40 {
                let event = AccountingEvent(
                    id: Int.random(in: 0..<6, using: &random), op: Int.random(in: 0..<6, using: &random),
                    replace: Bool.random(using: &random), size: Int.random(in: 1...30, using: &random),
                    purgeAll: Bool.random(using: &random))
                Self.apply(event, to: &registry, name: { TextureID("t\($0)") }, census: census)
                Self.apply(event, to: &renamed, name: { TextureID("u\(permutation[$0])") }, census: census)
                #expect(registry.bytes == renamed.bytes)
                let mapped = Dictionary(uniqueKeysWithValues: residents(registry).map { key, value in
                    (TextureID("u\(permutation[Int(key.name.dropFirst())!])"), value)
                })
                #expect(mapped == residents(renamed))
            }
        }
    }

    // MARK: E-MEM-2

    @Test func `E-MEM-2 live pages return to baseline over 20 cycles`() async throws {
        let (library, backend) = TextureLibrary.fake()
        for cycle in 0..<20 {
            for index in 0..<3 {
                _ = try await library.load(TextureID("t\(index)"), from: try Self.flat(.red, 4 + cycle, 4))
            }
            _ = try await library.replace("t0", with: try Self.flat(.blue))
            for index in 0..<3 {
                library.unload(TextureID("t\(index)"))
            }
            #expect(backend.census.live == 0)
            #expect(library.usage.bytes == 0)
        }
    }

    @Test func `E-MEM-2 cycles with a failing member do not leak`() async throws {
        let (library, backend) = TextureLibrary.fake()
        for _ in 0..<20 {
            let set = TextureSet(name: "s", members: [TextureSet.Member("good", try Self.flat(.red)), TextureSet.Member("bad", .bytes(Data([7])))])
            let result = await library.preload(set) { _ in }
            #expect(result.failures.keys.sorted { $0.name < $1.name } == ["bad"])
            library.unload("good")
            library.unload("bad")
            #expect(backend.census.live == 0)
        }
        #expect(library.registry.entries.isEmpty)
    }

    @Test func `E-MEM-2 unload of an unknown, pending and evicted id`() async throws {
        let gate = Gate()
        let (library, backend) = TextureLibrary.fake(budget: 64, .init(gate: gate))
        backend.change { $0.gate = nil }
        _ = try await library.load("a", from: try Self.flat(.red))
        _ = try await library.load("b", from: try Self.flat(.red))
        let publishes = library.publishes
        library.unload("unknown")
        #expect(library.publishes == publishes)
        library.unload("a")
        #expect(library.registry.entries["a"] == nil)
        backend.change { $0.gate = gate }
        let pending = Task { try await library.load("c", from: try Self.flat(.red)) }
        await gate.arrived(1)
        library.unload("c")
        gate.open()
        _ = try? await pending.value
        // "c" evicted "b" when it was admitted, and was unloaded before it landed.
        #expect(library.usage.bytes == 0)
        #expect(backend.census.live == 0)
    }

    @Test func `E-MEM-2 a load unloaded before its page is admitted lands nowhere`() async throws {
        let (library, backend) = TextureLibrary.fake()
        backend.change { $0.onMakePage = { library.unload("a") } }
        let info = try await library.load("a", from: try Self.flat(.red))
        #expect(info.id == "a" && info.width == 4)
        #expect(library.info("a") == nil && library.registry.entries["a"] == nil)
        #expect(backend.uploads.isEmpty)
        #expect(library.usage.bytes == 0 && library.usage.pendingCount == 0)
        #expect(backend.census.live == 0)
        backend.change { $0.onMakePage = nil }
        _ = try await library.load("a", from: try Self.flat(.red))
        #expect(library.info("a") != nil && backend.uploads.count == 1)
    }

    @Test func `E-MEM-2 the registry forgets an unloaded source`() async throws {
        let (library, _) = TextureLibrary.fake()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hearth-mem2-\(UUID().uuidString).ktx2")
        try TextureFixtures.flatLevels(width: 4, height: 4, levels: 1) { _ in .red }.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        for cycle in 0..<20 {
            _ = try await library.load(TextureID("c\(cycle)"), from: .file(url))
            library.unload(TextureID("c\(cycle)"))
            #expect(library.registry.entries.isEmpty)
            #expect(library.registry.table.slots.isEmpty)
        }
    }

    // MARK: E-MEM-3

    @Test func `E-MEM-3 a purge of unused textures keeps the last frame's`() async throws {
        let (library, backend) = TextureLibrary.fake()
        for index in 0..<5 {
            _ = try await library.load(TextureID("t\(index)"), from: try Self.flat(.red))
        }
        // Every page has been drawn; the last frame draws one. (A page no frame has named is kept: E-MEM-6.)
        _ = try Self.plan(library, (0..<5).map { Self.quad(TextureID("t\($0)")) })
        let before = try Self.plan(library, [Self.quad("t2")])
        #expect(library.purge(.unused) == 4 * 64)
        #expect(library.usage.bytes == 64 && library.usage.residentCount == 1)
        let after = try Self.plan(library, [Self.quad("t2")])
        #expect(after.draws == before.draws && after.vertices == before.vertices)
        // The earlier frame still holds the purged pages; they go when it does.
        #expect(backend.census.live == 5)
        _ = consume before
        #expect(backend.census.live == 1)
    }

    @Test func `E-MEM-3 purge all, the next frame draws placeholders`() async throws {
        let (library, backend) = TextureLibrary.fake()
        for index in 0..<3 {
            _ = try await library.load(TextureID("t\(index)"), from: try Self.flat(.red))
        }
        #expect(library.purge(.all) == 192)
        #expect(library.usage.bytes == 0 && backend.census.live == 0)
        let plan = try Self.plan(library, (0..<3).map { Self.quad(TextureID("t\($0)")) }, RenderOptions(nonResident: .placeholder(.white)))
        #expect(plan.draws.map(\.source) == [.color(.white), .color(.white), .color(.white)])
        #expect(plan.nonResident == ["t0", "t1", "t2"])
    }

    @Test func `E-MEM-3 a purge during a pending load and during a frame in flight`() async throws {
        let gate = Gate()
        let (library, backend) = TextureLibrary.fake(.init(gate: gate))
        backend.change { $0.gate = nil }
        _ = try await library.load("a", from: try Self.flat(.red))
        let inFlight = library.pin(naming: ["a"])
        backend.change { $0.gate = gate }
        let pending = Task { try await library.load("b", from: try Self.flat(.red)) }
        await gate.arrived(1)
        #expect(library.purge(.all) == 64)
        #expect(Self.page(inFlight, "a") != nil)
        gate.open()
        _ = try await pending.value
        #expect(library.info("b") != nil && library.usage.bytes == 64)
    }

    @Test func `E-MEM-3 purging an empty library, purging twice`() async throws {
        let (library, backend) = TextureLibrary.fake()
        #expect(library.purge(.all) == 0)
        #expect(library.purge(.unused) == 0)
        _ = try await library.load("a", from: try Self.flat(.red))
        let publishes = library.publishes
        #expect(library.purge(.all) == 64)
        #expect(library.purge(.all) == 0)
        #expect(library.publishes == publishes + 1)
        // Every purge also releases the back end's caches.
        #expect(backend.cachePurges == 4)
    }

    @Test func `E-MEM-3 no bytes source is retained`() async throws {
        let (library, _) = TextureLibrary.fake(budget: 64)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hearth-mem3-\(UUID().uuidString).ktx2")
        try TextureFixtures.flatLevels(width: 4, height: 4, levels: 1) { _ in .red }.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try await library.load("bytes", from: try Self.flat(.red))
        #expect(library.registry.entries["bytes"]?.sourceURL == nil)
        _ = try await library.load("file", from: .file(url))
        #expect(library.registry.entries["file"]?.sourceURL == url)
        // "bytes" was evicted by "file"; purge the rest.
        library.purge(.all)
        #expect(library.registry.entries["bytes"]?.sourceURL == nil)
        #expect(library.registry.entries["file"]?.sourceURL == url)
        #expect(library.usage.bytes == 0)
    }

    @Test func `E-MEM-3 purged textures come back`() async throws {
        let (library, _) = TextureLibrary.fake()
        let set = TextureSet(name: "s", members: try (0..<3).map { TextureSet.Member(TextureID("t\($0)"), try Self.flat(.red)) })
        _ = await library.preload(set) { _ in }
        library.purge(.all)
        let result = await library.preload(set) { _ in }
        #expect(result.resident == ["t0", "t1", "t2"])
        library.purge(.all)
        _ = try await library.load("t1", from: set.members[1].source)
        #expect(library.usage.residentCount == 1)
    }
}
