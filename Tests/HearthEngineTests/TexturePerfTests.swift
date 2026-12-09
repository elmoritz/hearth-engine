import Foundation
@testable import HearthEngine
import HearthHarness
import Testing

/// Count probes for the numbers the texture rows state (Test rule 10). Each prints `PERF <key> <value> n count`.
@Suite struct TexturePerfTests {
    static func probe(_ key: String, _ value: Int) {
        print("PERF \(key) \(value) n count")
    }

    @Test func `Perf E-TEX-5 table publishes per idle frame`() async throws {
        let (library, _) = TextureLibrary.fake()
        for index in 0..<3 {
            _ = try await library.load(TextureID("t\(index)"), from: try TextureLibraryTests.flat(.red))
        }
        let before = library.publishes
        for _ in 0..<10 {
            _ = try TextureLibraryTests.plan(library, (0..<3).map { TextureLibraryTests.quad(TextureID("t\($0)")) })
        }
        let publishes = library.publishes - before
        Self.probe("frame.table_publishes", publishes)
        #expect(publishes == 0)
    }

    @Test(.requiresGPU) func `Perf E-TEX-6 bytes staged per load`() async throws {
        let renderer = try await TextureGPUTests.renderer()
        let file = try TextureFixtures.flatLevels(width: 64, height: 64) { _ in .red }
        let before = renderer.pages.stagedBytes
        _ = try await renderer.textures.load("a", from: .bytes(file))
        let staged = renderer.pages.stagedBytes - before
        Self.probe("textures.staged_bytes_fixture", staged)
        #expect(staged == (0..<7).reduce(0) { $0 + max(1, 64 >> $1) * max(1, 64 >> $1) * 4 })
    }

    @Test func `Perf E-TEX-8 uploads per member and after completion`() async throws {
        let (library, backend) = TextureLibrary.fake()
        let members = try (0..<5).map { TextureSet.Member(TextureID("m\($0)"), try TextureLibraryTests.flat(.red)) }
        _ = await library.preload(TextureSet(name: "s", members: members)) { _ in }
        let perMember = backend.uploads.count / members.count
        let before = backend.uploads.count
        for _ in 0..<10 {
            _ = try TextureLibraryTests.plan(library, members.map { TextureLibraryTests.quad($0.id) })
        }
        _ = await library.preload(TextureSet(name: "s", members: members)) { _ in }
        let after = backend.uploads.count - before
        Self.probe("preload.uploads_per_member", perMember)
        Self.probe("preload.uploads_after_completion", after)
        #expect(perMember == 1 && backend.uploads.count == 5 && after == 0)
    }

    @Test(.requiresGPU) func `Perf E-MEM-5 idle staging bytes after a preload of the largest page`() async throws {
        let left = try await TextureMemoryTests.preloadLargest()
        Self.probe("staging.preload_largest_side", left.side)
        Self.probe("staging.idle_bytes_after_preload", left.idle)
        #expect(left.side == 8192 && left.idle == 0 && left.resident == 3)
    }

    @Test(.requiresGPU) func `Perf E-MEM-5 staging buffers made by two equal loads`() async throws {
        // With nothing in flight each load makes its buffer.
        let apart = try await TextureGPUTests.renderer()
        _ = try await apart.textures.load("a", from: try TextureMemoryTests.mid(.red))
        _ = try await apart.textures.load("b", from: try TextureMemoryTests.mid(.blue))
        Self.probe("staging.allocations_two_loads_apart", apart.pages.stagingAllocations)
        // Beside an upload held in flight the second takes the buffer the first returned.
        let hold = UploadHold()
        let beside = try await TextureGPUTests.renderer(controls: .init(beforeCommit: hold.beforeCommit))
        hold.arm()
        let held = Task { [textures = beside.textures] in try await textures.load("held", from: try TextureGPUTests.flat(.green)) }
        await hold.gate.arrived(1)
        let before = beside.pages.stagingAllocations
        _ = try await beside.textures.load("a", from: try TextureMemoryTests.mid(.red))
        _ = try await beside.textures.load("b", from: try TextureMemoryTests.mid(.blue))
        let made = beside.pages.stagingAllocations - before
        hold.gate.open()
        _ = try await held.value
        Self.probe("staging.allocations_two_loads_beside_one_in_flight", made)
        #expect(apart.pages.stagingAllocations == 2 && made == 1 && before == 1)
    }

    @MainActor
    @Test func `Perf E-LIFE-5 uploads of a background preload before and after the return`() async throws {
        let rig = LoopRig()
        let textures = rig.loop.textures
        let waits = textures.watchUploadWaits()
        let members = try (0..<2).map { TextureSet.Member(TextureID("m\($0)"), try TextureLibraryTests.flat(.red)) }
        rig.loop.lifecycle = .background
        let preload = Task {
            defer { waits.arrive() }
            return await textures.preload(TextureSet(name: "s", members: members)) { _ in }
        }
        await waits.arrived(1)
        let away = rig.submitter.pages.uploads.count
        try #require(UploadLifecycleTests.parked(textures))
        rig.loop.lifecycle = .active
        let result = await preload.value
        let back = rig.submitter.pages.uploads.count
        Self.probe("lifecycle.uploads_in_background", away)
        Self.probe("lifecycle.uploads_after_return", back)
        #expect(away == 0 && back == 2 && result.resident.count == 2 && result.failures.isEmpty)
    }

    @MainActor
    @Test(.requiresGPU) func `Perf E-LIFE-6 repeats of an upload that lost the GPU`() async throws {
        let (rig, load) = try await UploadLifecycleTests.firstCommit(reported: .failed(.notPermitted))
        try #require(UploadLifecycleTests.parked(rig.loop.textures))
        rig.loop.lifecycle = .background
        rig.loop.lifecycle = .active
        _ = try await load.value
        let repeats = rig.pages.uploadCommits - 1
        Self.probe("lifecycle.upload_repeats_after_gpu_loss", repeats)
        #expect(repeats == 1 && rig.loop.textures.info("a") != nil)
    }

    @Test(.requiresGPU) func `Perf E-TEX-11 live pages after 100 replaces`() async throws {
        let renderer = try await TextureGPUTests.renderer()
        _ = try await renderer.textures.load("a", from: try TextureGPUTests.flat(.red))
        for cycle in 0..<100 {
            _ = try await renderer.textures.replace("a", with: try TextureGPUTests.flat(RGBA8(UInt8(cycle), 0, 0)))
        }
        let live = renderer.pages.census.live
        Self.probe("replace.live_pages_after_100", live)
        #expect(live == 1)
    }

    @Test(.requiresGPU) func `Perf E-MEM-2 live pages after 20 cycles`() async throws {
        let renderer = try await TextureGPUTests.renderer()
        for _ in 0..<20 {
            for index in 0..<3 {
                _ = try await renderer.textures.load(TextureID("t\(index)"), from: try TextureGPUTests.flat(.red, 16, 16))
            }
            for index in 0..<3 {
                renderer.textures.unload(TextureID("t\(index)"))
            }
        }
        let live = renderer.pages.census.live
        Self.probe("textures.live_pages_after_20_cycles", live)
        #expect(live == 0)
    }
}
