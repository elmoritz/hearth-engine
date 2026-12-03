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
    /// (E-MEM-2). Integer arithmetic, so the boundary is exact. E-TEX-11 applies the same limit, as
    /// `footprintLimit`, to the two ends of its series through `replaceVerdict`, which may set one step aside.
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

    /// The largest change `withinFootprintLimit` accepts against `baseline`: 2% of it or 2 MiB, whichever is larger.
    static func footprintLimit(_ baseline: UInt64) -> UInt64 {
        max(footprintFloor, baseline / 50)
    }

    /// What a replace series says about the footprint after its warm-up (E-TEX-11).
    enum ReplaceVerdict: Equatable {
        /// The last reading is within the limit of the baseline.
        case flat
        /// It is not, because the reading after replace `replace` rose `bytes` above the highest reading before it;
        /// without that rise it is.
        case step(replace: Int, bytes: UInt64)
        /// The footprint grew, or fell, past the limit.
        case outside
    }

    /// The verdict on the readings after each replace, or `nil` when there are fewer than the warm-up.
    ///
    /// The baseline is the reading after replace `replaceWarmup` and the limit is `footprintLimit` of it. A series
    /// whose last reading is past the limit is still steady when one rise, of at most twice the limit, accounts for
    /// it: the last reading within half the limit of the baseline plus that rise. The Metal driver takes memory on
    /// the process's graphics ledger once, at a replace nothing in the engine chooses and in no engine resource
    /// (HE-62: up to 2.5 MB when many processes share the GPU).
    ///
    /// A rise is what a reading adds above the highest reading since the baseline, the baseline included, so the
    /// rises add up to how far the series got above its baseline. The recovery from a dip adds nothing and is no
    /// rise (HE-77: measured against the reading before it, a recovery was set aside as the step and hid a climb
    /// of its own size), and a jump that follows a fall counts from the high, not from the fall. A leak per
    /// replace is a slope: with one of its rises set aside the others must fit in half the limit.
    ///
    /// The bound: that holds for the part of a climb made at or above the high. What a series climbs while it
    /// sits below its high is not seen until it passes the high, and arrives there as one rise. So a dip of depth
    /// D that lasts until the climb has covered D still hides a leak of about D plus half the limit (at most
    /// twice the limit plus half of it, as before HE-77); a dip recovered before the climb has covered it hides
    /// only what the climb made meanwhile, and one recovered in the next reading hides one replace's worth.
    static func replaceVerdict(_ readings: [UInt64]) -> ReplaceVerdict? {
        guard let (baseline, last) = steadyState(readings) else { return nil }
        let limit = footprintLimit(baseline)
        let change = last > baseline ? last - baseline : baseline - last
        if change <= limit {
            return .flat
        }
        // A fall past the limit is not a step: a rise on the way only puts the last reading further from it.
        guard last > baseline else { return .outside }
        var step: (replace: Int, bytes: UInt64)?
        var high = baseline
        for index in replaceWarmup..<readings.count where readings[index] > high {
            let rise = readings[index] - high
            high = readings[index]
            let rest = change > rise ? change - rise : rise - change
            if rise <= 2 * limit, rest <= limit / 2, rise > step?.bytes ?? 0 {
                step = (index + 1, rise)
            }
        }
        return step.map { .step(replace: $0.replace, bytes: $0.bytes) } ?? .outside
    }

    /// The line the E-TEX-11 child prints for `readings`: the two ends and the verdict, with the step it set aside.
    static func replaceReport(_ readings: [UInt64]) -> String? {
        guard let (baseline, last) = steadyState(readings), let verdict = replaceVerdict(readings) else { return nil }
        let ends = "E-TEX-11 replace \(replaceWarmup) to \(readings.count): \(baseline) to \(last)"
        switch verdict {
        case .flat: return "\(ends), within 2% or 2 MiB"
        case .step(let replace, let bytes): return "\(ends), within 2% or 2 MiB beside one step of \(bytes) at replace \(replace)"
        case .outside: return "\(ends), outside 2% or 2 MiB"
        }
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
                  let report = TextureMemoryTests.replaceReport(readings)
            else { exit(2) }
            print("E-TEX-11 phys_footprint after each replace: \(readings)")
            print(report)
            exit(0)
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        print(output)
        #expect(output.contains(" within 2% or 2 MiB"))
    }

    @Test(.requiresGPU) func `E-TEX-11 control a page retained per replace is seen`() async {
        let result = await #expect(processExitsWith: .failure, observing: [\.standardOutputContent]) {
            guard let readings = await TextureMemoryTests.replaceFootprints(retaining: true),
                  let report = TextureMemoryTests.replaceReport(readings)
            else { exit(0) }
            print("E-TEX-11 control: \(report)")
            exit(TextureMemoryTests.replaceVerdict(readings) == .outside ? 1 : 0)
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

    static let mib: UInt64 = 1 << 20

    /// `count` readings that start at `start` and change by `changes[n]` in the reading after replace `n`.
    static func series(_ start: UInt64, changes: [Int: Int64] = [:], count: Int = 100) -> [UInt64] {
        var reading = start
        return (1...count).map { replace in
            let change = changes[replace] ?? 0
            reading = change < 0 ? reading - UInt64(-change) : reading + UInt64(change)
            return reading
        }
    }

    /// The series of HE-54's red run (`.build/gate/20261202-100948`), as runs of equal readings.
    static let recordedStep: [UInt64] = [
        (18_187_032, 1), (18_563_864, 1), (18_596_632, 1), (18_531_096, 1), (18_547_480, 1), (18_563_864, 1),
        (18_580_248, 27), (18_596_632, 7), (20_857_624, 1), (21_218_072, 27), (21_234_456, 7), (21_250_840, 2),
        (21_267_224, 12), (21_627_672, 1), (20_906_776, 1), (21_283_608, 9),
    ].flatMap { Array(repeating: UInt64($0.0), count: $0.1) }

    @Test func `E-TEX-11 one step after replace 5 that stays flat is set aside`() {
        let mib = Self.mib
        // Flat, one rise of 2.5 MiB in the reading after replace 41, flat again: over the limit end to end, and a step.
        let stepped = Self.series(20 * mib, changes: [41: Int64(5 * mib / 2)])
        #expect(!Self.withinFootprintLimit([stepped[4], stepped[99]]))
        #expect(Self.replaceVerdict(stepped) == .step(replace: 41, bytes: 5 * mib / 2))
        // The series that failed on HE-54: 2.26 MB in one reading, the driver's, then flat within half a MiB.
        let recorded = Self.recordedStep
        #expect(recorded.count == 100 && recorded[4] == 18_547_480 && recorded[99] == 21_283_608)
        #expect(!Self.withinFootprintLimit([recorded[4], recorded[99]]))
        #expect(Self.replaceVerdict(recorded) == .step(replace: 41, bytes: 2_260_992))
    }

    @Test func `E-TEX-11 a steady climb is outside the limit`() {
        let mib = Self.mib
        // 35 KB per replace, 3.2 MiB by replace 100: no single rise explains it.
        let growing: [UInt64] = Array(repeating: 20 * mib, count: 5) + (1...95).map { 20 * mib + UInt64($0) * mib / 30 }
        #expect(Self.replaceVerdict(growing) == .outside)
        // The slowest climb the limit catches, and the fastest it lets through: 95 rises to one byte past 2 MiB.
        let rises = { (each: Int64) in Dictionary(uniqueKeysWithValues: (6...100).map { ($0, each) }) }
        #expect(Self.replaceVerdict(Self.series(20 * mib, changes: rises(22_075))) == .flat)
        #expect(Self.replaceVerdict(Self.series(20 * mib, changes: rises(22_076))) == .outside)
        // A climb in lumps: setting one aside leaves the other.
        let lumps = Self.series(20 * mib, changes: [30: Int64(3 * mib / 2), 70: Int64(3 * mib / 2)])
        #expect(Self.replaceVerdict(lumps) == .outside)
        // A page retained per replace (the control's shape): 22 pages of 16 KiB each time.
        #expect(Self.replaceVerdict(Self.series(20 * mib, changes: rises(360_448))) == .outside)
        // A fall is held to the limit as before, and no rise on the way excuses it.
        #expect(Self.replaceVerdict(Self.series(24 * mib, changes: [50: -Int64(2 * mib)])) == .flat)
        #expect(Self.replaceVerdict(Self.series(24 * mib, changes: [50: -Int64(2 * mib) - 1])) == .outside)
        #expect(Self.replaceVerdict(Self.series(24 * mib, changes: [30: Int64(3 * mib), 50: -Int64(6 * mib)])) == .outside)
    }

    @Test func `E-TEX-11 the report names the two ends, the verdict and the step`() {
        let mib = Self.mib
        #expect(Self.replaceReport(Self.series(20 * mib)) == "E-TEX-11 replace 5 to 100: 20971520 to 20971520, within 2% or 2 MiB")
        #expect(
            Self.replaceReport(Self.recordedStep)
                == "E-TEX-11 replace 5 to 100: 18547480 to 21283608, within 2% or 2 MiB beside one step of 2260992 at replace 41")
        let climb = Self.replaceReport(Self.series(20 * mib, changes: [30: Int64(3 * mib / 2), 70: Int64(3 * mib / 2)], count: 80))
        #expect(climb == "E-TEX-11 replace 5 to 80: 20971520 to 24117248, outside 2% or 2 MiB")
        // What the GPU test looks for is in both passing lines and not in the failing one.
        #expect(climb?.contains(" within 2% or 2 MiB") == false)
        #expect(Self.replaceReport([1, 2, 3, 4]) == nil)
    }

    @Test func `E-TEX-11 the step rule's boundaries`() {
        let mib = Self.mib
        let verdict = { (start: UInt64, changes: [Int: Int64]) in Self.replaceVerdict(Self.series(start, changes: changes)) }
        // At the limit end to end there is nothing to set aside; one byte more is a step.
        #expect(verdict(20 * mib, [50: Int64(2 * mib)]) == .flat)
        #expect(verdict(20 * mib, [50: Int64(2 * mib) + 1]) == .step(replace: 50, bytes: 2 * mib + 1))
        // A step is at most twice the limit.
        #expect(verdict(20 * mib, [50: Int64(4 * mib)]) == .step(replace: 50, bytes: 4 * mib))
        #expect(verdict(20 * mib, [50: Int64(4 * mib) + 1]) == .outside)
        // Beside the step the series is within half the limit, above and below.
        #expect(verdict(20 * mib, [50: Int64(3 * mib), 80: Int64(mib)]) == .step(replace: 50, bytes: 3 * mib))
        #expect(verdict(20 * mib, [50: Int64(3 * mib), 80: Int64(mib) + 1]) == .outside)
        #expect(verdict(20 * mib, [50: Int64(4 * mib), 80: -Int64(mib)]) == .step(replace: 50, bytes: 4 * mib))
        #expect(verdict(20 * mib, [50: Int64(4 * mib), 80: -Int64(mib) - 1]) == .outside)
        // The first and the last reading after the baseline can hold the step; a rise up to replace 5 is warm-up.
        #expect(verdict(20 * mib, [6: Int64(3 * mib)]) == .step(replace: 6, bytes: 3 * mib))
        #expect(verdict(20 * mib, [100: Int64(3 * mib)]) == .step(replace: 100, bytes: 3 * mib))
        #expect(verdict(20 * mib, [5: Int64(3 * mib)]) == .flat && verdict(20 * mib, [3: Int64(3 * mib)]) == .flat)
        #expect(verdict(20 * mib, [5: Int64(3 * mib), 30: Int64(3 * mib / 2), 70: Int64(3 * mib / 2)]) == .outside)
        // Above 100 MiB the limit is 2% of the baseline: 10 MiB at 500 MiB.
        #expect(verdict(500 * mib, [50: Int64(10 * mib)]) == .flat)
        #expect(verdict(500 * mib, [50: Int64(20 * mib)]) == .step(replace: 50, bytes: 20 * mib))
        #expect(verdict(500 * mib, [50: Int64(20 * mib) + 1]) == .outside)
        #expect(verdict(500 * mib, [50: Int64(15 * mib), 80: Int64(5 * mib)]) == .step(replace: 50, bytes: 15 * mib))
        #expect(verdict(500 * mib, [50: Int64(15 * mib), 80: Int64(5 * mib) + 1]) == .outside)
        // Half of an odd limit rounds down: a limit of 2 MiB + 1 leaves 1 MiB beside the step.
        let odd = 50 * (2 * mib + 1)
        #expect(Self.footprintLimit(odd) == 2 * mib + 1)
        #expect(verdict(odd, [50: Int64(3 * mib), 80: Int64(mib)]) == .step(replace: 50, bytes: 3 * mib))
        #expect(verdict(odd, [50: Int64(3 * mib), 80: Int64(mib) + 1]) == .outside)
        // Of several rises that would do, the largest is named, and of equal ones the first.
        let tenth = Int64(mib / 10)
        #expect(verdict(20 * mib, [30: 15 * tenth, 60: 12 * tenth, 90: -5 * tenth]) == .step(replace: 30, bytes: UInt64(15 * tenth)))
        #expect(verdict(20 * mib, [30: 12 * tenth, 60: 15 * tenth, 90: -5 * tenth]) == .step(replace: 60, bytes: UInt64(15 * tenth)))
        #expect(verdict(20 * mib, [30: 13 * tenth, 60: 13 * tenth, 90: -5 * tenth]) == .step(replace: 30, bytes: UInt64(13 * tenth)))
        // Fewer readings than the warm-up give no verdict; exactly five compare reading 5 with itself.
        #expect(Self.replaceVerdict([1, 2, 3, 4]) == nil && Self.replaceVerdict([]) == nil)
        #expect(Self.replaceVerdict([1, 2, 3, 4, 9]) == .flat)
        // Readings at the top of the range are judged, not trapped on.
        #expect(Self.replaceVerdict([0, 0, 0, 0, 0, .max]) == .outside)
        #expect(Self.replaceVerdict([.max, .max, .max, .max, .max, 0, .max]) == .flat)
        #expect(Self.replaceVerdict([.max, .max, .max, .max, .max, 0]) == .outside)
    }

    @Test func `E-TEX-11 a climb behind a dip and its recovery is outside the limit`() {
        let mib = Self.mib
        // `each` bytes more in every reading after replace 5 and `more` on top in the last, with one dip of `dip`
        // at replace 50 recovered at 51.
        let rising = { (each: Int64, dip: Int64, more: Int64) -> [UInt64] in
            var changes = Dictionary(uniqueKeysWithValues: (6...100).map { ($0, each) })
            changes[50] = each - dip
            changes[51] = each + dip
            changes[100] = each + more
            return Self.series(20 * mib, changes: changes)
        }
        let climb = { (each: Int64, dip: Int64) in rising(each, dip, 0) }
        // HE-77: 2.9 MiB of leak by replace 100, and a 2 MiB dip whose recovery is a rise of 2.03 MiB between two
        // consecutive readings. Set aside as a step it would leave 0.87 MiB, within half the limit.
        let leaking = climb(32_010, Int64(2 * mib))
        #expect(leaking[99] - leaking[4] == 3_040_950 && leaking[50] - leaking[49] == 2 * mib + 32_010)
        #expect(Self.replaceVerdict(leaking) == .outside)
        // The largest leak the old rule let a recovery hide, on its boundary: a recovery of exactly twice the limit
        // beside exactly half the limit, 5 MiB in all (95 rises of 55_188 and 20 bytes in the last reading).
        let most = rising(55_188, Int64(4 * mib) - 55_188, 20)
        #expect(most[99] - most[4] == 5 * mib && most[50] - most[49] == 4 * mib)
        #expect(Self.replaceVerdict(most) == .outside)
        // It is the climb that is refused, not the dip: the same dip on a flat series, and on a climb at the limit.
        #expect(Self.replaceVerdict(climb(0, Int64(2 * mib))) == .flat)
        #expect(Self.replaceVerdict(climb(22_075, Int64(2 * mib))) == .flat)
        #expect(Self.replaceVerdict(climb(22_076, Int64(2 * mib))) == .outside)
    }

    @Test func `E-TEX-11 a climb made below the high during a long dip is still set aside with its recovery`() {
        let mib = Self.mib
        // The bound of the rule, pinned so that nobody reads more into it: `each` bytes more in every reading
        // after replace 5, with one dip of `dip` that starts at replace 6 and is recovered at `back`.
        let dipped = { (each: Int64, dip: Int64, back: Int) -> [UInt64] in
            var changes = Dictionary(uniqueKeysWithValues: (6...100).map { ($0, each) })
            changes[6] = each - dip
            changes[back] = each + dip
            return Self.series(20 * mib, changes: changes)
        }
        // A leak of 2.5 times the limit, 55_188 bytes per replace, under a 4 MiB dip over replaces 6 to 80. The
        // series stays below its baseline until the recovery at 81, which arrives 4_194_288 bytes above it: one
        // rise within twice the limit, and the 1_048_572 bytes climbed after it are within half the limit.
        let long = dipped(55_188, Int64(4 * mib), 81)
        #expect(long[99] - long[4] == 5_242_860 && long[79] < long[4] && long[80] - long[4] == 4_194_288)
        #expect(Self.replaceVerdict(long) == .step(replace: 81, bytes: 4_194_288))
        // What it takes: the dip must last until the climb has covered it. Recovered in the next reading, or
        // after 20 readings (1.1 MiB climbed below the high, 3.9 MiB above it), the same leak is outside.
        #expect(Self.replaceVerdict(dipped(55_188, Int64(4 * mib), 7)) == .outside)
        #expect(Self.replaceVerdict(dipped(55_188, Int64(4 * mib), 26)) == .outside)
        // And the leak is still bounded by twice the limit plus half of it: one byte more per replace and the
        // recovery arrives 4_194_364 bytes above the baseline, over twice the limit.
        #expect(Self.replaceVerdict(dipped(55_189, Int64(4 * mib), 81)) == .outside)
        // One reading shorter and the recovery covers less, so more than half the limit is left beside it.
        #expect(Self.replaceVerdict(dipped(55_188, Int64(4 * mib), 80)) == .outside)
    }

    @Test func `E-TEX-11 a rise is measured from the highest reading since the baseline`() {
        let mib = Self.mib
        let half = Int64(mib / 2)
        let verdict = { (changes: [Int: Int64]) in Self.replaceVerdict(Self.series(20 * mib, changes: changes)) }
        // A dip and its recovery are not a rise: alone they are flat, and beside a step the step is the one named.
        #expect(verdict([50: -4 * half, 51: 4 * half]) == .flat)
        #expect(verdict([30: 6 * half, 50: -4 * half, 51: 4 * half]) == .step(replace: 30, bytes: 3 * mib))
        #expect(verdict([30: 5 * half, 50: -6 * half, 51: 6 * half]) == .step(replace: 30, bytes: 5 * mib / 2))
        // A recovery to exactly the high adds nothing; one that ends above it adds what is above it.
        #expect(verdict([30: -2 * half, 50: 2 * half, 70: 6 * half]) == .step(replace: 70, bytes: 3 * mib))
        #expect(verdict([30: 6 * half, 50: -2 * half, 51: 4 * half]) == .step(replace: 30, bytes: 3 * mib))
        #expect(verdict([30: 6 * half, 50: -2 * half, 51: 4 * half + 1]) == .outside)
        // Two rises of 1.5 MiB with a dip between them are two rises, though the second reads as one jump of 2.5.
        #expect(verdict([30: 3 * half, 40: -2 * half, 50: 5 * half]) == .outside)
        // A jump after a fall counts from the high: the fall is not part of the step, and the bound of twice the
        // limit is on what is above the high.
        #expect(verdict([30: -2 * half, 50: 7 * half]) == .step(replace: 50, bytes: 5 * mib / 2))
        #expect(verdict([30: -2 * half, 50: 10 * half]) == .step(replace: 50, bytes: 4 * mib))
        #expect(verdict([30: -2 * half, 50: 10 * half + 1]) == .outside)
        // A step inside a dip: what the recovery adds above the step is held to half the limit like any other rise.
        #expect(verdict([6: -2 * half, 50: 6 * half, 100: 2 * half]) == .step(replace: 50, bytes: 2 * mib))
        #expect(verdict([6: -2 * half, 50: 6 * half, 100: 2 * half + 1]) == .outside)
        // The high starts at the reading after replace 5: a warm-up reading above it hides no later step.
        let warm: [UInt64] = Array(repeating: 30 * mib, count: 4) + (5...100).map { 20 * mib + ($0 >= 50 ? 3 * mib : 0) }
        #expect(Self.replaceVerdict(warm) == .step(replace: 50, bytes: 3 * mib))
    }

    @Test func `E-TEX-11 property a climb with one dip and its recovery is outside the limit`() {
        let mib = Self.mib
        var generator = SplitMix64(seed: 0x4845_3737)
        for _ in 0..<1000 {
            let baseline = UInt64.random(in: 8 * mib...600 * mib, using: &generator)
            let limit = Self.footprintLimit(baseline)
            // One dip of up to twice the limit, 1 to 8 readings long, anywhere after the baseline, recovered in full.
            let dip = UInt64.random(in: 1...2 * limit, using: &generator)
            let length = Int.random(in: 1...8, using: &generator)
            let from = Int.random(in: 6...100 - length, using: &generator)
            let dipped = { (each: UInt64) -> [UInt64] in
                (1...100).map { (replace: Int) -> UInt64 in
                    let climbed = baseline + UInt64(max(0, replace - 5)) * each
                    return (from..<from + length).contains(replace) ? climbed - dip : climbed
                }
            }
            // On a uniform climb past the limit the recovery excuses nothing, whatever the climb: no rise is more
            // than 9 of its 95 (a dip of at most 8 readings and the recovery), so at least 86 are left beside it.
            // Drawn twice, because a draw over the whole range would rarely land near the limit: once just past
            // it, and once anywhere up to rises that are each over twice the limit.
            let leak = UInt64.random(in: limit / 95 + 1...limit / 30, using: &generator)
            #expect(Self.replaceVerdict(dipped(leak)) == .outside)
            let flood = UInt64.random(in: limit / 30...4 * limit, using: &generator)
            #expect(Self.replaceVerdict(dipped(flood)) == .outside)
            // The control: the same dip on a climb the limit accepts is flat.
            let creep = UInt64.random(in: 0...limit / 95, using: &generator)
            #expect(Self.replaceVerdict(dipped(creep)) == .flat)
        }
    }

    @Test func `E-TEX-11 the footprint limit is the one E-MEM-2 applies`() {
        let mib = Self.mib
        for base in [0, 1, 20 * mib, 100 * mib - 50, 100 * mib, 100 * mib + 49, 100 * mib + 50, 500 * mib] as [UInt64] {
            let limit = Self.footprintLimit(base)
            #expect(Self.withinFootprintLimit([base, base + limit]) && !Self.withinFootprintLimit([base, base + limit + 1]))
        }
        #expect(Self.footprintLimit(0) == 2 * mib && Self.footprintLimit(100 * mib + 49) == 2 * mib)
        #expect(Self.footprintLimit(100 * mib + 50) == 2 * mib + 1 && Self.footprintLimit(500 * mib) == 10 * mib)
    }

    @Test func `E-TEX-11 properties of the step rule`() {
        let mib = Self.mib
        var generator = SplitMix64(seed: 0x4845_3632)
        for _ in 0..<1000 {
            let baseline = UInt64.random(in: 8 * mib...600 * mib, using: &generator)
            let limit = Self.footprintLimit(baseline)
            // A uniform climb is judged by the limit alone: no rise of it is ever set aside.
            let each = UInt64.random(in: 0...limit / 40, using: &generator)
            let climb = (1...100).map { baseline + UInt64(max(0, $0 - 5)) * each }
            #expect(Self.replaceVerdict(climb) == (95 * each <= limit ? .flat : .outside))
            // One rise of at most twice the limit on a series that otherwise creeps by at most half the limit
            // is never outside, and when it is a step it is that rise.
            let creep = UInt64.random(in: 0...limit / 190, using: &generator)
            let rise = UInt64.random(in: 1...2 * limit - creep, using: &generator)
            let at = Int.random(in: 6...100, using: &generator)
            let stepped = (1...100).map { baseline + UInt64(max(0, $0 - 5)) * creep + ($0 >= at ? rise : 0) }
            let whole = 95 * creep + rise
            #expect(Self.replaceVerdict(stepped) == (whole <= limit ? .flat : .step(replace: at, bytes: rise + creep)))
            // Two rises, each over half the limit: setting one aside leaves the other.
            let first = UInt64.random(in: limit / 2 + 1...2 * limit, using: &generator)
            let second = UInt64.random(in: limit / 2 + 1...2 * limit, using: &generator)
            let later = Int.random(in: 7...100, using: &generator)
            let earlier = Int.random(in: 6..<later, using: &generator)
            let twice = (1...100).map { baseline + ($0 >= earlier ? first : 0) + ($0 >= later ? second : 0) }
            #expect(Self.replaceVerdict(twice) == .outside)
            // Whatever lies between, a series the limit accepts end to end is flat, and only such a series.
            var wandering = (1...100).map { _ in UInt64.random(in: baseline - 3 * limit...baseline + 3 * limit, using: &generator) }
            wandering[4] = baseline
            #expect((Self.replaceVerdict(wandering) == .flat) == Self.withinFootprintLimit([baseline, wandering[99]]))
        }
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
