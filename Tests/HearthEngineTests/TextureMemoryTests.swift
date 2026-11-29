import Foundation
@testable import HearthEngine
import HearthHarness
import Testing

/// Leaks and purges on a real device. Footprint readings run in a child process of their own (an exit test), so
/// other suites running in parallel cannot move them (E-MEM-2, E-MEM-3, E-TEX-11).
@Suite struct TextureMemoryTests {
    /// Four 512 x 512 RGBA8 pages with full mip chains, about 1.3 MiB each.
    static func fixtureSet() throws -> [TextureSet.Member] {
        try (0..<4).map { index in
            let data = try TextureFixtures.flatLevels(width: 512, height: 512) { level in RGBA8(UInt8(index * 60), UInt8(level * 20), 7, 255) }
            return TextureSet.Member(TextureID("m\(index)"), .bytes(data))
        }
    }

    static let frame = FrameDescription(quads: (0..<4).map { Quad(x: Float($0 * 4), y: 0, width: 4, height: 4, texture: TextureID("m\($0)")) })
    static let target = RenderTarget(width: 16, height: 4)

    /// Twenty load, draw, unload cycles; the footprint after each unload, or `nil` without a device.
    static func cycleFootprints(retaining: Bool) async -> [UInt64]? {
        guard let renderer = try? await TextureGPUTests.renderer(), let members = try? fixtureSet() else { return nil }
        var retained = [any TexturePage]()
        var readings = [UInt64]()
        for _ in 0..<20 {
            for member in members {
                guard (try? await renderer.textures.load(member.id, from: member.source)) != nil else { return nil }
            }
            autoreleasepool {
                _ = try? renderer.render(frame, target: target)
            }
            if retaining, let page = renderer.textures.registry.resident("m0")?.page {
                retained.append(page)
            }
            for member in members {
                renderer.textures.unload(member.id)
            }
            guard let reading = Footprint.current() else { return nil }
            readings.append(reading)
        }
        _ = retained.count
        return readings
    }

    /// The absolute floor of the footprint limit (owner decision on #2, 2026-11-29).
    static let footprintFloor: UInt64 = 2 << 20

    /// Whether every reading lies within 2% or 2 MiB of the first, whichever is larger, in either direction
    /// (E-MEM-2, E-TEX-11). Integer arithmetic, so the boundary is exact.
    static func withinFootprintLimit(_ readings: [UInt64]) -> Bool {
        guard let first = readings.first else { return false }
        return readings.allSatisfy { reading in
            let change = reading > first ? reading - first : first - reading
            return change <= footprintFloor || change * 50 <= first
        }
    }

    // MARK: E-MEM-2

    @Test(.requiresGPU) func `E-MEM-2 live textures return to baseline over 20 cycles`() async throws {
        let renderer = try await TextureGPUTests.renderer()
        let members = try Self.fixtureSet()
        let baseline = renderer.pages.census.live
        for _ in 0..<20 {
            for member in members {
                _ = try await renderer.textures.load(member.id, from: member.source)
            }
            try autoreleasepool {
                _ = try renderer.render(Self.frame, target: Self.target)
            }
            for member in members {
                renderer.textures.unload(member.id)
            }
            #expect(renderer.pages.census.live == baseline)
            #expect(renderer.textures.usage.bytes == 0)
        }
    }

    @Test(.requiresGPU) func `E-MEM-2 footprint stays within 2 percent or 2 MiB of cycle 1`() async {
        // The child always exits cleanly and prints its verdict, so the readings reach the log when it fails too.
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
            guard let readings = await TextureMemoryTests.cycleFootprints(retaining: false) else { exit(2) }
            let verdict = TextureMemoryTests.withinFootprintLimit(readings) ? "within" : "outside"
            print("E-MEM-2 phys_footprint after each unload: \(readings), \(verdict) 2% or 2 MiB of cycle 1")
            exit(0)
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        print(output)
        #expect(output.contains(" within 2% or 2 MiB of cycle 1"))
    }

    @Test(.requiresGPU) func `E-MEM-2 control a retained page is seen`() async throws {
        let renderer = try await TextureGPUTests.renderer()
        let members = try Self.fixtureSet()
        var retained = [any TexturePage]()
        for _ in 0..<3 {
            for member in members {
                _ = try await renderer.textures.load(member.id, from: member.source)
            }
            if let page = renderer.textures.registry.resident("m0")?.page {
                retained.append(page)
            }
            for member in members {
                renderer.textures.unload(member.id)
            }
        }
        #expect(renderer.pages.census.live == 3)
        retained.removeAll()
        #expect(renderer.pages.census.live == 0)
        let result = await #expect(processExitsWith: .failure, observing: [\.standardOutputContent]) {
            guard let readings = await TextureMemoryTests.cycleFootprints(retaining: true) else { exit(0) }
            print("E-MEM-2 control phys_footprint after each unload: \(readings)")
            exit(TextureMemoryTests.withinFootprintLimit(readings) ? 0 : 1)
        }
        print(String(decoding: result?.standardOutputContent ?? [], as: UTF8.self))
    }

    // MARK: E-MEM-3

    @Test(.requiresGPU) func `E-MEM-3 a purge drops the accounted bytes and the next frame renders`() async throws {
        let renderer = try await TextureGPUTests.renderer()
        for member in try Self.fixtureSet() {
            _ = try await renderer.textures.load(member.id, from: member.source)
        }
        _ = try await renderer.textures.load("used", from: try TextureGPUTests.flat(.green))
        let frame = FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: "used")])
        let before = try renderer.render(frame, target: RenderTarget(width: 4, height: 4))
        let total = renderer.textures.usage.bytes
        let used = try #require(renderer.textures.info("used")?.bytes)
        #expect(renderer.textures.purge(.unused) == total - used)
        #expect(renderer.textures.usage.bytes == used && renderer.textures.usage.residentCount == 1)
        #expect(try renderer.render(frame, target: RenderTarget(width: 4, height: 4)) == before)
    }

    @Test(.requiresGPU) func `E-MEM-3 purge all, the next frame draws placeholders on the GPU`() async throws {
        let renderer = try await TextureGPUTests.renderer()
        for member in try Self.fixtureSet() {
            _ = try await renderer.textures.load(member.id, from: member.source)
        }
        try autoreleasepool {
            _ = try renderer.render(Self.frame, target: Self.target)
        }
        #expect(renderer.pages.idleStagingBytes > 0)
        renderer.textures.purge(.all)
        #expect(renderer.pages.idleStagingBytes == 0)
        #expect(renderer.textures.usage.bytes == 0)
        #expect(renderer.pages.census.live == 0)
        let image = try renderer.render(Self.frame, target: Self.target, options: RenderOptions(nonResident: .placeholder(.magenta)))
        #expect(image == (try PixelImage(width: 16, height: 4, filledWith: .magenta)))
    }

    static func purgeDrop() async -> (drop: Int64, accounted: Int)? {
        guard let renderer = try? await TextureGPUTests.renderer() else { return nil }
        for index in 0..<4 {
            guard let data = try? TextureFixtures.flatLevels(width: 2048, height: 2048, levels: 1, { _ in RGBA8(UInt8(index), 1, 2, 255) }),
                  (try? await renderer.textures.load(TextureID("big\(index)"), from: .bytes(data))) != nil
            else { return nil }
        }
        let accounted = renderer.textures.usage.bytes
        guard let before = Footprint.current() else { return nil }
        renderer.textures.purge(.all)
        guard renderer.pages.idleStagingBytes == 0 else { return nil }
        // The next frame renders (placeholders allowed); the reading is taken after it.
        guard (try? renderer.render(FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: "big0")]), target: RenderTarget(width: 4, height: 4))) != nil,
              let after = Footprint.current()
        else { return nil }
        return (Int64(before) - Int64(after), accounted)
    }

    @Test(.requiresGPU) func `E-MEM-3 the footprint drops`() async {
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
            guard let (drop, accounted) = await TextureMemoryTests.purgeDrop() else { exit(2) }
            print("E-MEM-3 purge of \(accounted) accounted bytes dropped phys_footprint by \(drop)")
            exit(accounted >= 64 << 20 && drop > 0 ? 0 : 1)
        }
        print(String(decoding: result?.standardOutputContent ?? [], as: UTF8.self))
    }

    // MARK: E-TEX-11

    /// The warm-up the footprint baseline of E-TEX-11 waits for (owner decision on #2): the driver and the
    /// concurrency runtime settle over the first few replaces, about three pages' worth, and stay flat after.
    static let replaceWarmup = 5

    /// The reading after replace `replaceWarmup` and the reading after the last replace, or `nil` when there are
    /// fewer readings than the warm-up.
    static func steadyState(_ readings: [UInt64]) -> (baseline: UInt64, last: UInt64)? {
        guard readings.count >= replaceWarmup, let last = readings.last else { return nil }
        return (readings[replaceWarmup - 1], last)
    }

    /// The footprint after each of 100 replaces of one 256 x 256 page, or `nil` without a device. `retaining`
    /// keeps every replaced page alive: the negative control.
    static func replaceFootprints(retaining: Bool) async -> [UInt64]? {
        guard let renderer = try? await TextureGPUTests.renderer() else { return nil }
        // Fixtures are made before the first reading: the measurement is of the engine, not of the test's arrays.
        guard let red = try? TextureFixtures.flatLevels(width: 256, height: 256, { _ in .red }),
              let blue = try? TextureFixtures.flatLevels(width: 256, height: 256, { _ in .blue })
        else { return nil }
        guard (try? await renderer.textures.load("a", from: .bytes(red))) != nil else { return nil }
        var retained = [any TexturePage]()
        var readings = [UInt64]()
        for cycle in 1...100 {
            if retaining, let page = renderer.textures.registry.resident("a")?.page {
                retained.append(page)
            }
            guard (try? await renderer.textures.replace("a", with: .bytes(cycle % 2 == 0 ? red : blue))) != nil else { return nil }
            autoreleasepool {
                _ = try? renderer.render(FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: "a")]), target: RenderTarget(width: 4, height: 4))
            }
            guard let reading = Footprint.current() else { return nil }
            readings.append(reading)
        }
        _ = retained.count
        return readings
    }

    @Test(.requiresGPU) func `E-TEX-11 100 replaces leave the footprint at baseline`() async {
        // The child always exits cleanly and prints its verdict, so the readings reach the log when it fails too.
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
            guard let readings = await TextureMemoryTests.replaceFootprints(retaining: false),
                  let (baseline, last) = TextureMemoryTests.steadyState(readings)
            else { exit(2) }
            let verdict = TextureMemoryTests.withinFootprintLimit([baseline, last]) ? "within" : "outside"
            print("E-TEX-11 phys_footprint after each replace: \(readings)")
            print("E-TEX-11 replace 5 to 100: \(baseline) to \(last), \(verdict) 2% or 2 MiB")
            exit(0)
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        print(output)
        #expect(output.contains(" within 2% or 2 MiB"))
    }

    @Test(.requiresGPU) func `E-TEX-11 control a page retained per replace is seen`() async {
        let result = await #expect(processExitsWith: .failure, observing: [\.standardOutputContent]) {
            guard let readings = await TextureMemoryTests.replaceFootprints(retaining: true),
                  let (baseline, last) = TextureMemoryTests.steadyState(readings)
            else { exit(0) }
            print("E-TEX-11 control phys_footprint after replace 5: \(baseline), 100: \(last)")
            exit(TextureMemoryTests.withinFootprintLimit([baseline, last]) ? 0 : 1)
        }
        print(String(decoding: result?.standardOutputContent ?? [], as: UTF8.self))
    }

    @Test func `E-TEX-11 the footprint baseline is the reading after replace 5`() throws {
        let mib: UInt64 = 1 << 20
        // A warm-up in replaces 1 to 4 is not held against the engine; growth after replace 5 is.
        let warming: [UInt64] = [18 * mib, 21 * mib, 22 * mib, 23 * mib] + Array(repeating: 24 * mib, count: 96)
        let (baseline, last) = try #require(Self.steadyState(warming))
        #expect(baseline == 24 * mib && last == 24 * mib && Self.withinFootprintLimit([baseline, last]))
        #expect(!Self.withinFootprintLimit([warming[0], last]))
        let growing: [UInt64] = Array(repeating: 20 * mib, count: 5) + (1...95).map { 20 * mib + UInt64($0) * mib / 30 }
        let (from, to) = try #require(Self.steadyState(growing))
        #expect(from == 20 * mib && to > 23 * mib && !Self.withinFootprintLimit([from, to]))
        // Fewer readings than the warm-up give no baseline; exactly five compare reading 5 with itself.
        #expect(Self.steadyState([1, 2, 3, 4]) == nil && Self.steadyState([]) == nil)
        let five = try #require(Self.steadyState([1, 2, 3, 4, 9]))
        #expect(five.baseline == 9 && five.last == 9)
    }

    @Test func `E-MEM-2 the footprint limit is 2 percent or 2 MiB, whichever is larger`() {
        let mib: UInt64 = 1 << 20
        // Below 100 MiB the 2 MiB floor is the limit, on both sides of the baseline.
        for base in [0, 1, 20 * mib, 100 * mib - 50] as [UInt64] {
            #expect(Self.withinFootprintLimit([base, base + 2 * mib]))
            #expect(!Self.withinFootprintLimit([base, base + 2 * mib + 1]))
            if base >= 2 * mib + 1 {
                #expect(Self.withinFootprintLimit([base, base - 2 * mib]))
                #expect(!Self.withinFootprintLimit([base, base - 2 * mib - 1]))
            }
        }
        // At 100 MiB the two limits meet; above it 2% is the larger, on both sides.
        #expect(Self.withinFootprintLimit([100 * mib, 102 * mib]) && !Self.withinFootprintLimit([100 * mib, 102 * mib + 1]))
        let base: UInt64 = 500 * mib
        #expect(Self.withinFootprintLimit([base, base + 10 * mib]) && !Self.withinFootprintLimit([base, base + 10 * mib + 1]))
        #expect(Self.withinFootprintLimit([base, base - 10 * mib]) && !Self.withinFootprintLimit([base, base - 10 * mib - 1]))
        // Every reading is held to the first, not only the last; no readings is no verdict.
        #expect(!Self.withinFootprintLimit([base, base + 11 * mib, base]))
        #expect(Self.withinFootprintLimit([base]))
        #expect(!Self.withinFootprintLimit([]))
    }
}
