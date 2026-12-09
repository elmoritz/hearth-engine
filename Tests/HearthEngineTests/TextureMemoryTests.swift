import Foundation
@testable import HearthEngine
import HearthHarness
import Testing

/// Leaks and purges on a real device. Footprint readings run in a child process of their own (an exit test), so
/// other suites running in parallel cannot move them (E-MEM-2, E-MEM-3, E-TEX-11). The two series, one reading
/// per cycle and one per replace, are judged by one verdict, `footprintVerdict` (HE-99).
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

    /// What `settle` found: the device's figure when it stopped, how often it yielded, and whether the figure
    /// was at the target.
    struct Settle: Equatable {
        var allocated: Int
        var yields: Int
        var settled: Bool
    }

    /// Reads `allocated` until it is at most `target`, pausing through `yield` between two reads, at most
    /// `bound` times. No clock (E-HAR-2): the bound is a count. The device releases a texture's memory some
    /// time after the last reference to it went, on a thread of its own, and on a loaded host that is after
    /// the unload returned (HE-99).
    static func settle(to target: Int, bound: Int, allocated: () -> Int, yield: () async -> Void) async -> Settle {
        var yields = 0
        var figure = allocated()
        while figure > target, yields < bound {
            await yield()
            yields += 1
            figure = allocated()
        }
        return Settle(allocated: figure, yields: yields, settled: figure <= target)
    }

    /// How many times a cycle of E-MEM-2 reads the device before it is reported as unsettled. A read and a
    /// yield cost about 60 microseconds on the development Mac, so about 0.6 s, once: the series ends there.
    static let settleBound = 10_000

    /// The figure of `MTLDevice.currentAllocatedSize` at which a cycle's pages are gone: its value before the
    /// cycle's loads. Cycle 1 cannot return there, since the first load and the first frame make what the
    /// engine keeps (the renderer's buffers; until HE-69 the idle staging buffer too), so its target is the
    /// figure with the pages resident and the frame drawn (`peak`), less the pages' accounted bytes.
    static func settleTarget(cycle: Int, before: Int, peak: Int, pageBytes: Int) -> Int {
        cycle == 1 ? peak - pageBytes : before
    }

    /// The cycle that did not settle: the device's figure after `yields` yields, and the figure waited for.
    struct Unsettled: Equatable {
        var cycle: Int
        var allocated: Int
        var target: Int
        var yields: Int
    }

    /// What stood beside each footprint reading of a series (E-HAR-6, HE-84): the two ledgers of the reading
    /// and the engine's live page count. Printed, not judged: the Metal driver's own step is graphics ledger
    /// with the device's figure and the live pages unchanged (HE-62), and so far only a print can show one.
    struct LedgerSeries: Equatable {
        var graphics = [Int64]()
        var purgeable = [Int64]()
        var live = [Int]()

        /// Room for `count` readings, so that a series does not grow its own arrays between two readings.
        init(capacity count: Int = 0) {
            graphics.reserveCapacity(count)
            purgeable.reserveCapacity(count)
            live.reserveCapacity(count)
        }

        mutating func append(_ reading: FootprintReading, live count: Int) {
            graphics.append(reading.graphicsFootprint)
            purgeable.append(reading.purgeableNonvolatile)
            live.append(count)
        }

        /// The three lines a child prints for the series under `id`, each ended by a newline; `when` says what
        /// a reading follows ("after each replace").
        func lines(id: String, when: String) -> String {
            "\(id) ledger_tag_graphics_footprint \(when): \(graphics)\n"
                + "\(id) ledger_purgeable_nonvolatile \(when): \(purgeable)\n"
                + "\(id) census.live \(when): \(live)\n"
        }
    }

    /// The values of the first line of `output` that holds `label` and a list in brackets after it, or `nil`
    /// when no line does.
    static func listed(_ output: String, _ label: String) -> [Substring]? {
        for line in output.split(separator: "\n") {
            guard let found = line.range(of: label), let open = line[found.upperBound...].firstIndex(of: "["),
                  let close = line[open...].firstIndex(of: "]")
            else { continue }
            return line[line.index(after: open)..<close].split(separator: ",")
        }
        return nil
    }

    /// Whether a child's output lists, under `id`, the two ledgers, the device's figure and the live pages
    /// beside each footprint reading: four lines, each with as many values as the `phys_footprint` line (E-HAR-6).
    static func printsLedger(_ output: String, id: String) -> Bool {
        guard let footprints = listed(output, "\(id) phys_footprint ") else { return false }
        return ["ledger_tag_graphics_footprint", "ledger_purgeable_nonvolatile", "currentAllocatedSize", "census.live"]
            .allSatisfy { listed(output, "\(id) \($0) ")?.count == footprints.count }
    }

    /// What a control child prints for `report`: every line of it behind "<id> control: ", so that in a log no
    /// line of a control reads as one of the series the id is judged by. An empty line keeps its place.
    static func controlReport(_ report: String, id: String) -> String {
        report.split(separator: "\n", omittingEmptySubsequences: false).map { "\(id) control: \($0)" }.joined(separator: "\n")
    }

    /// How many lines of `output` name `id`, or `nil` when one of them does not start with the control's prefix:
    /// what a control child's output is held to.
    static func controlLines(_ output: String, id: String) -> Int? {
        let naming = output.split(separator: "\n").filter { $0.contains(id) }
        return naming.allSatisfy { $0.hasPrefix("\(id) control: ") } ? naming.count : nil
    }

    /// What the cycles of E-MEM-2 left: the footprint after each unload, the device's figure at each of those
    /// readings, the accounted bytes of the pages one cycle loads, the cycle the series ended at because the
    /// device did not let its pages go, and what stood beside each reading (E-HAR-6).
    struct CycleRun: Equatable {
        var footprints = [UInt64]()
        var allocated = [Int]()
        var pageBytes = 0
        var unsettled: Unsettled?
        var ledger = LedgerSeries()
    }

    /// Twenty load, draw, unload cycles, or `nil` without a device. Each footprint is read once the device has
    /// let the cycle's pages go (`settle` to `settleTarget`); a cycle that does not settle ends the series.
    /// `retaining` keeps a page of every cycle alive, and `settling` off reads at once, as the test did before
    /// HE-99: the two negative controls.
    static func cycleFootprints(retaining: Bool, settling: Bool = true) async -> CycleRun? {
        guard let renderer = try? await TextureGPUTests.renderer(), let members = try? fixtureSet() else { return nil }
        let device = renderer.pages.door.device
        var retained = [any TexturePage]()
        var run = CycleRun(ledger: LedgerSeries(capacity: 20))
        for cycle in 1...20 {
            let before = device.currentAllocatedSize
            for member in members {
                guard (try? await renderer.textures.load(member.id, from: member.source)) != nil else { return nil }
            }
            run.pageBytes = renderer.textures.usage.bytes
            autoreleasepool {
                _ = try? renderer.render(frame, target: target)
            }
            let peak = device.currentAllocatedSize
            if retaining, let page = renderer.textures.registry.resident("m0")?.page {
                retained.append(page)
            }
            for member in members {
                renderer.textures.unload(member.id)
            }
            let target = settleTarget(cycle: cycle, before: before, peak: peak, pageBytes: run.pageBytes)
            let found = await settle(to: target, bound: settling ? settleBound : 0, allocated: { device.currentAllocatedSize }) {
                await Task.yield()
            }
            if settling, !found.settled {
                run.unsettled = Unsettled(cycle: cycle, allocated: found.allocated, target: target, yields: found.yields)
                break
            }
            guard let reading = Footprint.reading() else { return nil }
            run.footprints.append(reading.physFootprint)
            run.allocated.append(found.allocated)
            run.ledger.append(reading, live: renderer.pages.census.live)
        }
        _ = retained.count
        return run
    }

    /// The lines the E-MEM-2 child prints for `run`: the readings, the device's figures, the ledgers and the
    /// live pages beside them (E-HAR-6), and the verdict or the cycle that did not settle. `nil` when a settled
    /// run has fewer readings than a verdict needs.
    static func cycleReport(_ run: CycleRun) -> String? {
        let readings = "E-MEM-2 phys_footprint after each unload: \(run.footprints)\n"
            + "E-MEM-2 currentAllocatedSize at each reading: \(run.allocated), \(run.pageBytes) bytes of pages per cycle\n"
            + run.ledger.lines(id: "E-MEM-2", when: "at each reading")
        if let unsettled = run.unsettled {
            return readings + "E-MEM-2 unsettled after cycle \(unsettled.cycle): currentAllocatedSize \(unsettled.allocated) after "
                + "\(unsettled.yields) yields, \(unsettled.target) with the cycle's pages gone"
        }
        return footprintReport(run.footprints, rule: cycleRule).map { readings + $0 }
    }

    /// The absolute floor of the footprint limit (owner decision on #2, 2026-11-29).
    static let footprintFloor: UInt64 = 2 << 20

    /// Whether every reading lies within 2% or 2 MiB of the first, whichever is larger, in either direction:
    /// the limit of E-MEM-2 as a comparison, and the rule its footprint test applied until HE-99. Integer
    /// arithmetic, so the boundary is exact. E-MEM-2 and E-TEX-11 now apply the same limit, as `footprintLimit`,
    /// upward only, to the baseline and the end of their series through `footprintVerdict`.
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

    @Test(.requiresGPU) func `E-MEM-2 the footprint after cycle 20 is within 2 percent or 2 MiB of the median of cycles 5 to 7`() async {
        // The child always exits cleanly and prints its verdict, so the readings reach the log when it fails too.
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
            guard let run = await TextureMemoryTests.cycleFootprints(retaining: false),
                  let report = TextureMemoryTests.cycleReport(run)
            else { exit(2) }
            print(report)
            exit(0)
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        print(output)
        #expect(output.contains("E-MEM-2 median of cycles 5 to 7 to cycle 20: "))
        #expect(output.contains(" within 2% or 2 MiB"))
        // E-HAR-6: the ledgers, the device's figure and the live pages stand beside each of the 20 readings.
        #expect(Self.printsLedger(output, id: "E-MEM-2") && Self.listed(output, "E-MEM-2 census.live ")?.count == 20)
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
        // Read at once, as before HE-99: the footprint itself shows a page kept per cycle, and the verdict sees it.
        let result = await #expect(processExitsWith: .failure, observing: [\.standardOutputContent]) {
            guard let run = await TextureMemoryTests.cycleFootprints(retaining: true, settling: false),
                  let report = TextureMemoryTests.cycleReport(run)
            else { exit(0) }
            print(TextureMemoryTests.controlReport(report, id: "E-MEM-2"))
            exit(run.footprints.count == 20 && TextureMemoryTests.cycleVerdict(run.footprints) == .outside ? 1 : 0)
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        print(output)
        #expect(Self.printsLedger(output, id: "E-MEM-2") && Self.listed(output, "E-MEM-2 census.live ")?.count == 20)
        // Five lists and the verdict, each behind the control's prefix: none reads as the real series in a log.
        #expect(Self.controlLines(output, id: "E-MEM-2") == 6)
    }

    @Test(.requiresGPU) func `E-MEM-2 control a retained page never settles`() async {
        // The child exits 1 only for the cycle the first page is kept in, so nothing else that fails passes this.
        let result = await #expect(processExitsWith: .failure, observing: [\.standardOutputContent]) {
            guard let run = await TextureMemoryTests.cycleFootprints(retaining: true),
                  let report = TextureMemoryTests.cycleReport(run)
            else { exit(0) }
            print(TextureMemoryTests.controlReport(report, id: "E-MEM-2"))
            let kept = run.pageBytes / 4
            let seen = run.unsettled.map { $0.cycle == 1 && $0.allocated == $0.target + kept && $0.yields == TextureMemoryTests.settleBound }
            exit(seen == true && run.footprints.isEmpty ? 1 : 0)
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        print(output)
        // The series ended before its first reading: the lines are there, and as empty as the footprints.
        #expect(Self.printsLedger(output, id: "E-MEM-2") && Self.listed(output, "E-MEM-2 census.live ")?.isEmpty == true)
        // Five lists and the unsettled line, each behind the control's prefix.
        #expect(Self.controlLines(output, id: "E-MEM-2") == 6)
    }

    // MARK: E-MEM-3

    @Test(.requiresGPU) func `E-MEM-3 a purge drops the accounted bytes and the next frame renders`() async throws {
        let renderer = try await TextureGPUTests.renderer()
        for member in try Self.fixtureSet() {
            _ = try await renderer.textures.load(member.id, from: member.source)
        }
        _ = try await renderer.textures.load("used", from: try TextureGPUTests.flat(.green))
        // An earlier frame drew the set: a warning takes what a frame has named and the last frame left out
        // (E-MEM-6).
        try autoreleasepool {
            _ = try renderer.render(Self.frame, target: Self.target)
        }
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
        // No upload is in flight, so no staging buffer is idle (E-MEM-5): until HE-69 the largest was kept here.
        #expect(renderer.pages.idleStagingBytes == 0 && renderer.pages.stagingAllocations == 4)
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

    @Test(.requiresGPU) func `E-MEM-3 a purge drops the staging buffer kept beside an upload in flight`() async throws {
        let hold = UploadHold()
        let renderer = try await TextureGPUTests.renderer(controls: .init(beforeCommit: hold.beforeCommit))
        let pages = renderer.pages
        hold.arm()
        let held = Task { [textures = renderer.textures] in try await textures.load("held", from: try TextureGPUTests.flat(.green)) }
        await hold.gate.arrived(1)
        let other = try await renderer.textures.load("other", from: try TextureGPUTests.flat(.red)).bytes
        // Kept for the next upload, since one is in flight: 4 x 4 texels of one level.
        #expect(pages.idleStagingBytes == 64 && pages.uploadsInFlight == 1)
        // No frame has named a page, so the warning's level finds none to release; the cache goes all the same.
        #expect(renderer.textures.purge(.unused) == 0)
        #expect(pages.idleStagingBytes == 0 && pages.uploadsInFlight == 1)
        #expect(renderer.textures.info("other")?.bytes == other)
        hold.gate.open()
        _ = try await held.value
        #expect(pages.idleStagingBytes == 0 && pages.uploadsInFlight == 0)
        #expect(renderer.textures.info("held") != nil && renderer.textures.usage.residentCount == 2)
    }

    // MARK: E-MEM-5

    /// The level bytes of a `side`-square RGBA8 page with its full mip chain.
    static func chainBytes(_ side: Int) -> Int {
        (0..<TextureContainer.maximumLevelCount(width: side, height: side)).reduce(0) { total, level in
            total + max(1, side >> level) * max(1, side >> level) * 4
        }
    }

    /// A `side`-square RGBA8 file with its full mip chain, opaque white. Built a level at a time, not a texel
    /// at a time: at 8192 it holds 357,913,940 bytes of levels.
    static func whitePage(_ side: Int) -> Data {
        let levels = (0..<TextureContainer.maximumLevelCount(width: side, height: side)).map { level in
            [UInt8](repeating: 255, count: max(1, side >> level) * max(1, side >> level) * 4)
        }
        return KTX2File(encoding: .rgba8, colorSpace: .sRGB, alpha: .premultiplied, width: side, height: side, levels: levels).encode()
    }

    /// What a preload of three members, the second the largest page, left behind.
    struct PreloadStaging: Equatable {
        /// The side of the largest member.
        var side: Int
        var resident: Int
        var failures: Int
        /// Bytes that went through staging buffers.
        var staged: Int
        var idle: Int
        var inFlight: Int
        var allocations: Int
        /// Whether `TextureUsage.bytes` is the sum of the three pages and nothing else.
        var usageIsPages: Bool
    }

    /// Preloads a 4-square page, the largest page and a 64-square page with its mips, in that order. The largest
    /// is 8192 square: pages stop there (D18) and no device the suite runs on has a lower limit (the Simulator's
    /// is 8192); one that had would be given the largest page it takes.
    static func preloadLargest(controls: MetalPageBackend.Controls = .init()) async throws -> PreloadStaging {
        let renderer = try await TextureGPUTests.renderer(controls: controls)
        let side = min(8192, renderer.pages.maxTextureSide)
        let members = [
            TextureSet.Member("small", try TextureGPUTests.flat(.red)),
            TextureSet.Member("largest", .bytes(whitePage(side))),
            TextureSet.Member("mid", .bytes(try TextureFixtures.flatLevels(width: 64, height: 64) { _ in .blue })),
        ]
        let result = await renderer.textures.preload(TextureSet(name: "largest", members: members)) { _ in }
        let pageBytes = members.compactMap { renderer.textures.info($0.id)?.bytes }
        return PreloadStaging(
            side: side, resident: result.resident.count, failures: result.failures.count, staged: renderer.pages.stagedBytes,
            idle: renderer.pages.idleStagingBytes, inFlight: renderer.pages.uploadsInFlight,
            allocations: renderer.pages.stagingAllocations,
            usageIsPages: pageBytes.count == 3 && renderer.textures.usage.bytes == pageBytes.reduce(0, +))
    }

    /// The two preloads of an 8192-square page run one after the other: each holds the file, the staging buffer
    /// and the page at once, about a gigabyte.
    @Suite(.serialized) struct LargestPage {
        @Test(.requiresGPU) func `E-MEM-5 after a preload whose largest member is an 8192-square page no staging buffer is idle`() async throws {
            let left = try await TextureMemoryTests.preloadLargest()
            #expect(left.side == 8192 && TextureMemoryTests.chainBytes(8192) == 357_913_940)
            // The members load one after another, so each made its buffer, and the last to end left none.
            #expect(left == PreloadStaging(
                side: 8192, resident: 3, failures: 0, staged: 64 + 357_913_940 + 21_844, idle: 0, inFlight: 0, allocations: 3,
                usageIsPages: true))
        }

        @Test(.requiresGPU) func `E-MEM-5 control a buffer kept unconditionally is idle after the preload`() async throws {
            // The rule before HE-69: the largest buffer stays, 341 MiB the registry does not count, and the
            // third member took it instead of making one.
            let left = try await TextureMemoryTests.preloadLargest(controls: .init(keepsIdleStaging: true))
            #expect(left == PreloadStaging(
                side: 8192, resident: 3, failures: 0, staged: 64 + 357_913_940 + 21_844, idle: 357_913_940, inFlight: 0,
                allocations: 2, usageIsPages: true))
        }
    }

    /// A 64-square RGBA8 file with its full mip chain in one colour: 21,844 bytes of levels.
    static func mid(_ color: RGBA8) throws -> TextureSource {
        .bytes(try TextureFixtures.flatLevels(width: 64, height: 64) { _ in color })
    }

    /// Level 0 of the page of `id`, read back.
    static func topLevel(_ renderer: OffscreenRenderer, _ id: TextureID) throws -> [UInt8] {
        try renderer.pages.readBack(try #require(TextureGPUTests.page(renderer, id)), level: 0, encoding: .rgba8)
    }

    @Test(.requiresGPU) func `E-MEM-5 two equal loads beside an upload in flight share one staging buffer`() async throws {
        let hold = UploadHold()
        let renderer = try await TextureGPUTests.renderer(controls: .init(beforeCommit: hold.beforeCommit))
        let pages = renderer.pages
        hold.arm()
        let held = Task { [textures = renderer.textures] in try await textures.load("held", from: try TextureGPUTests.flat(.green)) }
        await hold.gate.arrived(1)
        #expect(pages.uploadsInFlight == 1 && pages.stagingAllocations == 1 && pages.idleStagingBytes == 0)
        _ = try await renderer.textures.load("a", from: try Self.mid(.red))
        // The first of the two made its buffer, and it is idle between them at its length.
        #expect(pages.stagingAllocations == 2 && pages.idleStagingBytes == 21_844 && pages.uploadsInFlight == 1)
        _ = try await renderer.textures.load("b", from: try Self.mid(.blue))
        // The second took it: one buffer for the two.
        #expect(pages.stagingAllocations == 2 && pages.idleStagingBytes == 21_844 && pages.uploadsInFlight == 1)
        // Each page holds its own file: the reused buffer was the second's alone while its blit ran.
        #expect(try Self.topLevel(renderer, "a") == [UInt8]((0..<64 * 64).flatMap { _ in [255, 0, 0, 255] as [UInt8] }))
        #expect(try Self.topLevel(renderer, "b") == [UInt8]((0..<64 * 64).flatMap { _ in [0, 0, 255, 255] as [UInt8] }))
        hold.gate.open()
        _ = try await held.value
        // The held upload was the last in flight: nothing stays idle.
        #expect(pages.idleStagingBytes == 0 && pages.uploadsInFlight == 0 && pages.stagingAllocations == 2)
    }

    @Test(.requiresGPU) func `E-MEM-5 two equal loads with nothing in flight make a buffer each`() async throws {
        let renderer = try await TextureGPUTests.renderer()
        let pages = renderer.pages
        #expect(pages.stagingAllocations == 0 && pages.idleStagingBytes == 0 && pages.uploadsInFlight == 0)
        _ = try await renderer.textures.load("a", from: try Self.mid(.red))
        #expect(pages.stagingAllocations == 1 && pages.idleStagingBytes == 0 && pages.uploadsInFlight == 0)
        _ = try await renderer.textures.load("b", from: try Self.mid(.blue))
        #expect(pages.stagingAllocations == 2 && pages.idleStagingBytes == 0 && pages.uploadsInFlight == 0)
        #expect(try Self.topLevel(renderer, "b") == [UInt8]((0..<64 * 64).flatMap { _ in [0, 0, 255, 255] as [UInt8] }))
    }

    @Test(.requiresGPU) func `E-MEM-5 beside an upload in flight a larger load makes its own buffer and a smaller one takes it`() async throws {
        let hold = UploadHold()
        let renderer = try await TextureGPUTests.renderer(controls: .init(beforeCommit: hold.beforeCommit))
        let pages = renderer.pages
        hold.arm()
        let held = Task { [textures = renderer.textures] in try await textures.load("held", from: try TextureGPUTests.flat(.green)) }
        await hold.gate.arrived(1)
        _ = try await renderer.textures.load("a", from: try Self.mid(.red))
        #expect(pages.stagingAllocations == 2 && pages.idleStagingBytes == 21_844)
        // 128 square with its mips is 87,380 bytes: more than the idle buffer holds, so it makes its own, and
        // the larger of the two is the one kept.
        _ = try await renderer.textures.load("large", from: .bytes(try TextureFixtures.flatLevels(width: 128, height: 128) { _ in .blue }))
        #expect(Self.chainBytes(128) == 87_380)
        #expect(pages.stagingAllocations == 3 && pages.idleStagingBytes == 87_380)
        // A smaller load takes the larger buffer and returns it.
        _ = try await renderer.textures.load("b", from: try Self.mid(.magenta))
        #expect(pages.stagingAllocations == 3 && pages.idleStagingBytes == 87_380 && pages.uploadsInFlight == 1)
        #expect(try Self.topLevel(renderer, "b") == [UInt8]((0..<64 * 64).flatMap { _ in [255, 0, 255, 255] as [UInt8] }))
        hold.gate.open()
        _ = try await held.value
        #expect(pages.idleStagingBytes == 0 && pages.uploadsInFlight == 0)
    }

    @Test(.requiresGPU) func `E-MEM-5 setTexture follows the rule`() async throws {
        let hold = UploadHold()
        let renderer = try await TextureGPUTests.renderer(controls: .init(beforeCommit: hold.beforeCommit))
        let pages = renderer.pages
        // Alone, the synchronous upload leaves nothing idle.
        try renderer.setTexture("first", image: try PixelImage(width: 4, height: 4, filledWith: .red))
        #expect(pages.stagingAllocations == 1 && pages.idleStagingBytes == 0 && pages.uploadsInFlight == 0)
        // Beside a load in flight its buffer is kept: 8 x 8 texels of one level.
        hold.arm()
        let held = Task { [textures = renderer.textures] in try await textures.load("held", from: try TextureGPUTests.flat(.green)) }
        await hold.gate.arrived(1)
        try renderer.setTexture("second", image: try PixelImage(width: 8, height: 8, filledWith: .blue))
        #expect(pages.stagingAllocations == 3 && pages.idleStagingBytes == 256 && pages.uploadsInFlight == 1)
        // And the next synchronous upload takes it.
        try renderer.setTexture("third", image: try PixelImage(width: 8, height: 8, filledWith: .green))
        #expect(pages.stagingAllocations == 3 && pages.idleStagingBytes == 256)
        hold.gate.open()
        _ = try await held.value
        #expect(pages.idleStagingBytes == 0 && pages.uploadsInFlight == 0)
    }

    @Test(.requiresGPU) func `E-MEM-5 a refused staging buffer leaves no upload in flight`() async throws {
        let renderer = try await TextureGPUTests.renderer(controls: .init(refuseStaging: true))
        let pages = renderer.pages
        await #expect(throws: EngineError.gpuFailure("staging buffer: the device returned nothing")) {
            try await renderer.textures.load("a", from: try TextureGPUTests.flat(.red))
        }
        #expect(pages.uploadsInFlight == 0 && pages.stagingAllocations == 0 && pages.idleStagingBytes == 0)
        // The synchronous path ends its upload the same way.
        #expect(throws: EngineError.gpuFailure("staging buffer: the device returned nothing")) {
            try renderer.setTexture("b", image: try PixelImage(width: 4, height: 4, filledWith: .red))
        }
        #expect(pages.uploadsInFlight == 0 && pages.stagingAllocations == 0 && pages.idleStagingBytes == 0)
    }

    // MARK: E-TEX-11

    /// How a series of footprint readings, one per replace or per cycle, is judged: by `footprintVerdict`, the
    /// one verdict E-TEX-11 and E-MEM-2 share (HE-99).
    struct FootprintRule: Equatable, Sendable {
        /// The catalogue id and what one reading follows, for the report: "E-TEX-11" and "replace".
        var id: String
        var unit: String
        /// The reading the baseline starts at, counted from 1. The readings before it are the warm-up (owner
        /// decision on #2): the driver and the concurrency runtime settle over the first few replaces, about
        /// three pages' worth, and stay flat after.
        var warmup: Int
        /// How many readings the baseline is taken from, the first of them reading `warmup` (HE-137, decided
        /// 2026-12-04). One reading is not a baseline: `phys_footprint` can stand megabytes above its neighbours
        /// for a single reading, and a series measured from such a reading ends far below it.
        var baselineReadings: Int
        /// Whether one rise may be set aside as a step (HE-62).
        var step: Bool
    }

    /// E-TEX-11: the median of the readings after replaces 5, 6 and 7, and one step set aside.
    static let replaceRule = FootprintRule(id: "E-TEX-11", unit: "replace", warmup: 5, baselineReadings: 3, step: true)

    /// E-MEM-2: the median of the readings after cycles 5, 6 and 7. No step (HE-99): neither of its recorded
    /// red series was the driver's step, and a rise of that kind is adopted when a reading shows one.
    static let cycleRule = FootprintRule(id: "E-MEM-2", unit: "cycle", warmup: 5, baselineReadings: 3, step: false)

    /// The baseline, which is the median of the rule's baseline readings (for both rules the readings 5, 6 and
    /// 7), and the last reading; `nil` when there are fewer readings than those, or the rule has no warm-up
    /// reading or no baseline reading to name. Of three readings one that stands out, above or below, is never
    /// the median, wherever among the three it is. Of an even number the median is the upper of the middle two.
    static func steadyState(_ readings: [UInt64], rule: FootprintRule = replaceRule) -> (baseline: UInt64, last: UInt64)? {
        guard rule.warmup >= 1, rule.baselineReadings >= 1 else { return nil }
        let window = readings.dropFirst(rule.warmup - 1).prefix(rule.baselineReadings).sorted()
        guard window.count == rule.baselineReadings, let last = readings.last else { return nil }
        return (window[rule.baselineReadings / 2], last)
    }

    /// The largest change `withinFootprintLimit` accepts against `baseline`: 2% of it or 2 MiB, whichever is larger.
    static func footprintLimit(_ baseline: UInt64) -> UInt64 {
        max(footprintFloor, baseline / 50)
    }

    /// What a series says about the footprint after its warm-up (E-TEX-11, E-MEM-2).
    enum FootprintVerdict: Equatable {
        /// The last reading is at most the limit above the baseline, or below it.
        case flat
        /// It is not, because reading `reading` (counted from 1) rose `bytes` above the highest reading before
        /// it; without that rise it is. Only under a rule with a step.
        case step(reading: Int, bytes: UInt64)
        /// The footprint grew past the limit.
        case outside
    }

    /// E-TEX-11's verdict on the readings after each replace.
    static func replaceVerdict(_ readings: [UInt64]) -> FootprintVerdict? {
        footprintVerdict(readings, rule: replaceRule)
    }

    /// E-MEM-2's verdict on the readings after each cycle's unload: the last reading against the median of
    /// cycles 5 to 7, growth only. The readings between are printed and not judged: a page kept per cycle is a
    /// slope, and is over the limit at the end.
    static func cycleVerdict(_ readings: [UInt64]) -> FootprintVerdict? {
        footprintVerdict(readings, rule: cycleRule)
    }

    /// The verdict on the readings of a series, or `nil` when there are fewer than the baseline needs.
    ///
    /// The baseline is `steadyState`'s median and the limit is `footprintLimit` of it. The verdict is about
    /// growth and compares one way (HE-137): a leak is memory that stays, so a series that ends below its
    /// baseline, however far, is flat. A series whose last reading is more than the limit above the baseline is
    /// outside under a rule without a step. Under a rule with one (E-TEX-11) it is
    /// still steady when one rise, of at most twice the limit, accounts for it: the last reading within half the
    /// limit of the baseline plus that rise. The Metal driver takes memory on the process's graphics ledger once,
    /// at a replace nothing in the engine chooses and in no engine resource (HE-62: up to 2.5 MB when many
    /// processes share the GPU).
    ///
    /// A rise is what a reading adds above the highest reading since the baseline, the baseline included, so the
    /// rises add up to how far the series got above its baseline. The readings compared are those after the
    /// three the baseline is taken from: none of the three is a rise or a high, so one that stands out excuses
    /// nothing later, and a rise in the third of them is seen in the reading that follows. The recovery from a
    /// dip adds nothing and is no rise (HE-77: measured against the reading before it, a recovery was set aside
    /// as the step and hid a climb of its own size), and a jump that follows a fall counts from the high, not
    /// from the fall. A leak per replace is a slope: with one of its rises set aside the others must fit in half
    /// the limit.
    ///
    /// The bound: that holds for the part of a climb made at or above the high. What a series climbs while it
    /// sits below its high is not seen until it passes the high, and arrives there as one rise. So a dip of depth
    /// D that lasts until the climb has covered D still hides a leak of about D plus half the limit (at most
    /// twice the limit plus half of it, as before HE-77); a dip recovered before the climb has covered it hides
    /// only what the climb made meanwhile, and one recovered in the next reading hides one replace's worth.
    static func footprintVerdict(_ readings: [UInt64], rule: FootprintRule) -> FootprintVerdict? {
        guard let (baseline, last) = steadyState(readings, rule: rule) else { return nil }
        let limit = footprintLimit(baseline)
        // Growth only: a series that ends at or below its baseline has no change to hold to the limit.
        guard last > baseline, last - baseline > limit else { return .flat }
        guard rule.step else { return .outside }
        let change = last - baseline
        var step: (reading: Int, bytes: UInt64)?
        var high = baseline
        for index in (rule.warmup - 1 + rule.baselineReadings)..<readings.count where readings[index] > high {
            let rise = readings[index] - high
            high = readings[index]
            let rest = change > rise ? change - rise : rise - change
            if rise <= 2 * limit, rest <= limit / 2, rise > step?.bytes ?? 0 {
                step = (index + 1, rise)
            }
        }
        return step.map { .step(reading: $0.reading, bytes: $0.bytes) } ?? .outside
    }

    /// The line a child prints for `readings`: the baseline, the last reading and the verdict, with the step it
    /// set aside.
    static func footprintReport(_ readings: [UInt64], rule: FootprintRule) -> String? {
        guard let (baseline, last) = steadyState(readings, rule: rule), let verdict = footprintVerdict(readings, rule: rule) else { return nil }
        let window = "\(rule.warmup) to \(rule.warmup - 1 + rule.baselineReadings)"
        let ends = "\(rule.id) median of \(rule.unit)s \(window) to \(rule.unit) \(readings.count): \(baseline) to \(last)"
        switch verdict {
        case .flat: return "\(ends), within 2% or 2 MiB"
        case .step(let reading, let bytes): return "\(ends), within 2% or 2 MiB beside one step of \(bytes) at \(rule.unit) \(reading)"
        case .outside: return "\(ends), outside 2% or 2 MiB"
        }
    }

    /// The line the E-TEX-11 child prints.
    static func replaceReport(_ readings: [UInt64]) -> String? {
        footprintReport(readings, rule: replaceRule)
    }

    /// What the replaces of E-TEX-11 left: the footprint after each replace, and beside each reading the
    /// device's figure, the two ledgers and the live pages (E-HAR-6).
    struct ReplaceRun: Equatable {
        var footprints = [UInt64]()
        var allocated = [Int]()
        var ledger = LedgerSeries()
    }

    /// The line an E-TEX-11 child adds when its verdict set the rise in reading `reading` (counted from 1)
    /// aside: the footprint and everything read beside it, at the reading before and at that reading. `nil`
    /// when the run holds no such pair of readings. A print for whoever reads the log (E-HAR-6): the driver's
    /// step moved the graphics ledger and neither the device's figure nor the live pages (HE-62).
    static func stepLine(_ run: ReplaceRun, reading: Int) -> String? {
        let index = reading - 1
        let counts = [run.footprints.count, run.allocated.count, run.ledger.graphics.count, run.ledger.purgeable.count, run.ledger.live.count]
        guard index >= 1, counts.allSatisfy({ $0 > index }) else { return nil }
        return "E-TEX-11 replace \(reading - 1) to the step at replace \(reading): phys_footprint \(run.footprints[index - 1]) to \(run.footprints[index]), "
            + "ledger_tag_graphics_footprint \(run.ledger.graphics[index - 1]) to \(run.ledger.graphics[index]), "
            + "ledger_purgeable_nonvolatile \(run.ledger.purgeable[index - 1]) to \(run.ledger.purgeable[index]), "
            + "currentAllocatedSize \(run.allocated[index - 1]) to \(run.allocated[index]), "
            + "census.live \(run.ledger.live[index - 1]) to \(run.ledger.live[index])"
    }

    /// The lines an E-TEX-11 child prints for `run`: the readings, what stood beside each (E-HAR-6), the verdict
    /// line of `replaceReport`, and after a verdict that set a step aside its `stepLine`. `nil` when the run has
    /// fewer readings than a verdict needs.
    static func replaceRunReport(_ run: ReplaceRun) -> String? {
        guard let verdict = replaceReport(run.footprints) else { return nil }
        var report = "E-TEX-11 phys_footprint after each replace: \(run.footprints)\n"
            + "E-TEX-11 currentAllocatedSize after each replace: \(run.allocated)\n"
            + run.ledger.lines(id: "E-TEX-11", when: "after each replace")
            + verdict
        if case .step(let reading, _)? = replaceVerdict(run.footprints), let beside = stepLine(run, reading: reading) {
            report += "\n" + beside
        }
        return report
    }

    /// 100 replaces of one 256 x 256 page with the footprint read after each, or `nil` without a device.
    /// `retaining` keeps every replaced page alive: the negative control.
    static func replaceFootprints(retaining: Bool) async -> ReplaceRun? {
        guard let renderer = try? await TextureGPUTests.renderer() else { return nil }
        let device = renderer.pages.door.device
        // Fixtures are made before the first reading: the measurement is of the engine, not of the test's arrays.
        guard let red = try? TextureFixtures.flatLevels(width: 256, height: 256, { _ in .red }),
              let blue = try? TextureFixtures.flatLevels(width: 256, height: 256, { _ in .blue })
        else { return nil }
        guard (try? await renderer.textures.load("a", from: .bytes(red))) != nil else { return nil }
        var retained = [any TexturePage]()
        // Room for every reading before the first: the series does not measure its own arrays growing.
        var run = ReplaceRun(ledger: LedgerSeries(capacity: 100))
        run.footprints.reserveCapacity(100)
        run.allocated.reserveCapacity(100)
        for cycle in 1...100 {
            if retaining, let page = renderer.textures.registry.resident("a")?.page {
                retained.append(page)
            }
            guard (try? await renderer.textures.replace("a", with: .bytes(cycle % 2 == 0 ? red : blue))) != nil else { return nil }
            autoreleasepool {
                _ = try? renderer.render(FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: "a")]), target: RenderTarget(width: 4, height: 4))
            }
            guard let reading = Footprint.reading() else { return nil }
            run.footprints.append(reading.physFootprint)
            run.allocated.append(device.currentAllocatedSize)
            run.ledger.append(reading, live: renderer.pages.census.live)
        }
        _ = retained.count
        return run
    }

    @Test(.requiresGPU) func `E-TEX-11 100 replaces leave the footprint at baseline`() async {
        // The child always exits cleanly and prints its verdict, so the readings reach the log when it fails too.
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
            guard let run = await TextureMemoryTests.replaceFootprints(retaining: false),
                  let report = TextureMemoryTests.replaceRunReport(run)
            else { exit(2) }
            print(report)
            exit(0)
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        print(output)
        #expect(output.contains(" within 2% or 2 MiB"))
        // E-HAR-6: the ledgers, the device's figure and the live pages stand beside each of the 100 readings.
        #expect(Self.printsLedger(output, id: "E-TEX-11") && Self.listed(output, "E-TEX-11 census.live ")?.count == 100)
    }

    @Test(.requiresGPU) func `E-TEX-11 control a page retained per replace is seen`() async {
        let result = await #expect(processExitsWith: .failure, observing: [\.standardOutputContent]) {
            guard let run = await TextureMemoryTests.replaceFootprints(retaining: true),
                  let report = TextureMemoryTests.replaceRunReport(run)
            else { exit(0) }
            print(TextureMemoryTests.controlReport(report, id: "E-TEX-11"))
            exit(TextureMemoryTests.replaceVerdict(run.footprints) == .outside ? 1 : 0)
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        print(output)
        #expect(Self.printsLedger(output, id: "E-TEX-11") && Self.listed(output, "E-TEX-11 census.live ")?.count == 100)
        // Five lists and the verdict, each behind the control's prefix: none reads as the real series in a log.
        #expect(Self.controlLines(output, id: "E-TEX-11") == 6)
    }

    @Test func `E-TEX-11 the footprint baseline is the median of the readings after replaces 5 to 7`() throws {
        let mib: UInt64 = 1 << 20
        // A warm-up in replaces 1 to 4 is not held against the engine; growth after it is.
        let warming: [UInt64] = [18 * mib, 21 * mib, 22 * mib, 23 * mib] + Array(repeating: 24 * mib, count: 96)
        let (baseline, last) = try #require(Self.steadyState(warming))
        #expect(baseline == 24 * mib && last == 24 * mib && Self.withinFootprintLimit([baseline, last]))
        #expect(!Self.withinFootprintLimit([warming[0], last]))
        // On a climb the three readings differ and the baseline is the middle one, the reading after replace 6.
        let growing: [UInt64] = Array(repeating: 20 * mib, count: 5) + (1...95).map { 20 * mib + UInt64($0) * mib / 30 }
        let (from, to) = try #require(Self.steadyState(growing))
        #expect(from == 20 * mib + mib / 30 && to > 23 * mib && !Self.withinFootprintLimit([from, to]))
        // One reading of the three that stands out, above or below, at any of the three places, is not the baseline.
        for place in 5...7 {
            let high = Self.series(20 * mib, changes: [place: Int64(4 * mib), place + 1: -Int64(4 * mib)])
            #expect(high[place - 1] == 24 * mib && Self.steadyState(high)?.baseline == 20 * mib)
            let low = Self.series(20 * mib, changes: [place: -Int64(4 * mib), place + 1: Int64(4 * mib)])
            #expect(low[place - 1] == 16 * mib && Self.steadyState(low)?.baseline == 20 * mib)
        }
        // Two of the three agree: they are the baseline, whichever two. Three different: the middle, in any order.
        #expect(Self.steadyState([0, 0, 0, 0, 7, 7, 1])?.baseline == 7 && Self.steadyState([0, 0, 0, 0, 1, 7, 7])?.baseline == 7)
        #expect(Self.steadyState([0, 0, 0, 0, 7, 1, 7])?.baseline == 7 && Self.steadyState([0, 0, 0, 0, 1, 1, 7])?.baseline == 1)
        for window in [[1, 2, 3], [1, 3, 2], [2, 1, 3], [2, 3, 1], [3, 1, 2], [3, 2, 1]] as [[UInt64]] {
            #expect(Self.steadyState([9, 9, 9, 9] + window + [5])?.baseline == 2)
        }
        // The readings before replace 5 and after replace 7 do not enter it; the last reading is the last.
        let ends = try #require(Self.steadyState([.max, .max, .max, .max, 4, 4, 4, .max, 0, 6]))
        #expect(ends.baseline == 4 && ends.last == 6)
        // Fewer than seven readings give no baseline; exactly seven compare the median with reading 7.
        #expect(Self.steadyState([]) == nil && Self.steadyState([1, 2, 3, 4]) == nil)
        #expect(Self.steadyState([1, 2, 3, 4, 9]) == nil && Self.steadyState([1, 2, 3, 4, 9, 9]) == nil)
        let seven = try #require(Self.steadyState([1, 2, 3, 4, 9, 8, 7]))
        #expect(seven.baseline == 8 && seven.last == 7)
    }

    /// The series of HE-137's red run (`.build/gate/20261204-121603`), as runs of equal readings: the reading
    /// after replace 5 stands 4 MB above its neighbours, for that one reading.
    static let recordedSpike: [UInt64] = [
        (45_843_248, 1), (45_876_016, 1), (45_908_784, 1), (45_925_168, 1), (49_972_016, 1), (45_941_552, 63),
        (45_957_936, 9), (45_974_320, 14), (45_990_704, 9),
    ].flatMap { Array(repeating: UInt64($0.0), count: $0.1) }

    @Test func `E-TEX-11 a spike at the baseline reading followed by a flat series is flat`() {
        let mib = Self.mib
        // HE-137: nothing climbed. The reading after replace 5 was a one-reading spike, and taken alone as the
        // baseline it put the end of the series 3.98 MB below it, which a limit applied both ways calls outside.
        let recorded = Self.recordedSpike
        #expect(recorded.count == 100 && recorded[4] == 49_972_016 && recorded[5] == 45_941_552 && recorded[99] == 45_990_704)
        #expect(!Self.withinFootprintLimit([recorded[4], recorded[99]]))
        #expect(Self.steadyState(recorded)?.baseline == 45_941_552)
        #expect(Self.replaceVerdict(recorded) == .flat)
        #expect(Self.replaceReport(recorded) == "E-TEX-11 median of replaces 5 to 7 to replace 100: 45941552 to 45990704, within 2% or 2 MiB")
        // The same on a synthetic series, for a spike at each of the three readings and of any height.
        for place in 5...7 {
            for height in [1, 2 * mib, 2 * mib + 1, 4 * mib, 400 * mib] as [UInt64] {
                let spiked = Self.series(20 * mib, changes: [place: Int64(height), place + 1: -Int64(height)])
                #expect(spiked[place - 1] == 20 * mib + height && Self.replaceVerdict(spiked) == .flat)
            }
        }
        // A spike is not growth and excuses none: the creep after it is held to the limit from the median.
        let rises = { (each: Int64) in Dictionary(uniqueKeysWithValues: (8...100).map { ($0, each) }) }
        let crept = { (each: Int64) in Self.series(20 * mib, changes: rises(each).merging([5: Int64(4 * mib), 6: -Int64(4 * mib)]) { $1 }) }
        #expect(crept(22_550)[99] - 20 * mib == 2 * mib - 2 && Self.replaceVerdict(crept(22_550)) == .flat)
        #expect(Self.replaceVerdict(crept(22_551)) == .outside)
    }

    @Test func `E-TEX-11 a series that ends below its baseline is flat`() {
        let mib = Self.mib
        let verdict = { (start: UInt64, changes: [Int: Int64]) in Self.replaceVerdict(Self.series(start, changes: changes)) }
        // A leak is growth. A fall of the limit, of one byte more and of everything is not one.
        #expect(verdict(24 * mib, [50: -Int64(2 * mib)]) == .flat)
        #expect(verdict(24 * mib, [50: -Int64(2 * mib) - 1]) == .flat)
        #expect(verdict(24 * mib, [100: -Int64(24 * mib)]) == .flat)
        #expect(verdict(500 * mib, [50: -Int64(10 * mib) - 1]) == .flat && verdict(500 * mib, [8: -Int64(499 * mib)]) == .flat)
        // Whatever rose on the way: the end is what is compared.
        #expect(verdict(24 * mib, [30: Int64(3 * mib), 50: -Int64(6 * mib)]) == .flat)
        #expect(verdict(24 * mib, [30: Int64(30 * mib), 100: -Int64(30 * mib) - 1]) == .flat)
        // The other way the limit is what it was: the same sizes upward are a step or outside.
        #expect(verdict(24 * mib, [50: Int64(2 * mib)]) == .flat)
        #expect(verdict(24 * mib, [50: Int64(2 * mib) + 1]) == .step(reading:50, bytes: 2 * mib + 1))
        #expect(verdict(24 * mib, [50: Int64(6 * mib)]) == .outside)
        #expect(Self.replaceReport(Self.series(24 * mib, changes: [50: -Int64(6 * mib)]))
                == "E-TEX-11 median of replaces 5 to 7 to replace 100: 25165824 to 18874368, within 2% or 2 MiB")
    }

    @Test func `E-TEX-11 property the baseline is the median of its three readings`() {
        let mib = Self.mib
        var generator = SplitMix64(seed: 0x4845_0137)
        for _ in 0..<1000 {
            let window = (0..<3).map { _ in UInt64.random(in: 8 * mib...600 * mib, using: &generator) }
            let warmup = (0..<4).map { _ in UInt64.random(in: 0...600 * mib, using: &generator) }
            let rest = (0..<Int.random(in: 0...20, using: &generator)).map { _ in UInt64.random(in: 0...600 * mib, using: &generator) }
            let sorted = window.sorted()
            // The middle of the three, whatever comes before and after, and in whatever order they were read.
            #expect(Self.steadyState(warmup + window + rest)?.baseline == sorted[1])
            #expect(Self.steadyState(warmup + window.shuffled(using: &generator) + rest)?.baseline == sorted[1])
            // The greatest may be any greater and the least any smaller: one reading alone never moves it.
            let higher = UInt64.random(in: sorted[2]...UInt64.max, using: &generator)
            let lower = UInt64.random(in: 0...sorted[0], using: &generator)
            #expect(Self.steadyState(warmup + [higher, sorted[1], lower] + rest)?.baseline == sorted[1])
            // A flat series with one of the three replaced by anything is flat: the false red of HE-137.
            var flat = Array(repeating: sorted[1], count: 100)
            flat[Int.random(in: 4...6, using: &generator)] = Bool.random(using: &generator) ? higher : lower
            #expect(Self.replaceVerdict(flat) == .flat)
        }
    }

    @Test func `E-TEX-11 property a series that ends at or below its baseline is flat`() {
        let mib = Self.mib
        var generator = SplitMix64(seed: 0x4845_1370)
        for _ in 0..<1000 {
            let baseline = UInt64.random(in: 8 * mib...600 * mib, using: &generator)
            let limit = Self.footprintLimit(baseline)
            var wandering = (1...100).map { _ in UInt64.random(in: 0...baseline + 6 * limit, using: &generator) }
            wandering[4] = baseline
            wandering[5] = baseline
            wandering[99] = UInt64.random(in: 0...baseline, using: &generator)
            #expect(Self.replaceVerdict(wandering) == .flat)
            // And the same series ending past the limit above it is not, whatever lies between.
            wandering[99] = baseline + limit + UInt64.random(in: 1...6 * limit, using: &generator)
            #expect(Self.replaceVerdict(wandering) != .flat)
        }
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
        #expect(Self.replaceVerdict(stepped) == .step(reading:41, bytes: 5 * mib / 2))
        // The series that failed on HE-54: 2.26 MB in one reading, the driver's, then flat within half a MiB.
        let recorded = Self.recordedStep
        #expect(recorded.count == 100 && recorded[4] == 18_547_480 && recorded[99] == 21_283_608)
        // Its three baseline readings still creep by a page each; the middle one is the baseline.
        #expect(Self.steadyState(recorded)?.baseline == 18_563_864 && recorded[5] == 18_563_864)
        #expect(!Self.withinFootprintLimit([recorded[5], recorded[99]]))
        #expect(Self.replaceVerdict(recorded) == .step(reading:41, bytes: 2_260_992))
    }

    @Test func `E-TEX-11 a steady climb is outside the limit`() {
        let mib = Self.mib
        // 35 KB per replace, 3.2 MiB by replace 100: no single rise explains it.
        let growing: [UInt64] = Array(repeating: 20 * mib, count: 5) + (1...95).map { 20 * mib + UInt64($0) * mib / 30 }
        #expect(Self.replaceVerdict(growing) == .outside)
        // The slowest climb the limit catches, and the fastest it lets through. The baseline of a climb that
        // starts after replace 5 is the reading after replace 6, so 94 rises lie above it: 2_097_140 bytes and
        // 2_097_234, either side of 2 MiB.
        let rises = { (each: Int64) in Dictionary(uniqueKeysWithValues: (6...100).map { ($0, each) }) }
        #expect(Self.replaceVerdict(Self.series(20 * mib, changes: rises(22_310))) == .flat)
        #expect(Self.replaceVerdict(Self.series(20 * mib, changes: rises(22_311))) == .outside)
        // A climb in lumps: setting one aside leaves the other.
        let lumps = Self.series(20 * mib, changes: [30: Int64(3 * mib / 2), 70: Int64(3 * mib / 2)])
        #expect(Self.replaceVerdict(lumps) == .outside)
        // A page retained per replace (the control's shape): 22 pages of 16 KiB each time.
        #expect(Self.replaceVerdict(Self.series(20 * mib, changes: rises(360_448))) == .outside)
        // A reading that stands out among the three baseline readings excuses no climb, above or below.
        let spiked = { (spike: Int64) in rises(360_448).merging([5: 360_448 + spike, 6: 360_448 - spike]) { $1 } }
        #expect(Self.replaceVerdict(Self.series(20 * mib, changes: spiked(Int64(4 * mib)))) == .outside)
        #expect(Self.replaceVerdict(Self.series(20 * mib, changes: spiked(-Int64(4 * mib)))) == .outside)
    }

    @Test func `E-TEX-11 the report names the baseline, the last reading, the verdict and the step`() {
        let mib = Self.mib
        #expect(Self.replaceReport(Self.series(20 * mib)) == "E-TEX-11 median of replaces 5 to 7 to replace 100: 20971520 to 20971520, within 2% or 2 MiB")
        #expect(
            Self.replaceReport(Self.recordedStep)
                == "E-TEX-11 median of replaces 5 to 7 to replace 100: 18563864 to 21283608, within 2% or 2 MiB beside one step of 2260992 at replace 41")
        let climb = Self.replaceReport(Self.series(20 * mib, changes: [30: Int64(3 * mib / 2), 70: Int64(3 * mib / 2)], count: 80))
        #expect(climb == "E-TEX-11 median of replaces 5 to 7 to replace 80: 20971520 to 24117248, outside 2% or 2 MiB")
        // What the GPU test looks for is in both passing lines and not in the failing one.
        #expect(climb?.contains(" within 2% or 2 MiB") == false)
        // No baseline, no line.
        #expect(Self.replaceReport([1, 2, 3, 4]) == nil && Self.replaceReport([1, 2, 3, 4, 5, 6]) == nil)
        #expect(Self.replaceReport([1, 2, 3, 4, 5, 6, 7]) == "E-TEX-11 median of replaces 5 to 7 to replace 7: 6 to 7, within 2% or 2 MiB")
    }

    // MARK: E-HAR-6, the ledger beside each reading

    /// A run with `footprints` and, beside reading `n` (counted from 1), what `beside(n)` names.
    static func replaceRun(_ footprints: [UInt64], beside: (Int) -> (graphics: Int64, purgeable: Int64, allocated: Int, live: Int)) -> ReplaceRun {
        var run = ReplaceRun(footprints: footprints)
        for (index, footprint) in footprints.enumerated() {
            let values = beside(index + 1)
            run.allocated.append(values.allocated)
            run.ledger.append(FootprintReading(physFootprint: footprint, graphicsFootprint: values.graphics, purgeableNonvolatile: values.purgeable), live: values.live)
        }
        return run
    }

    @Test func `E-HAR-6 the ledger lines print each field beside its readings`() {
        var series = LedgerSeries(capacity: 2)
        // Empty, with or without room: three empty lists.
        #expect(series == LedgerSeries() && series.graphics.isEmpty && series.purgeable.isEmpty && series.live.isEmpty)
        #expect(
            series.lines(id: "E-TEX-11", when: "after each replace")
                == "E-TEX-11 ledger_tag_graphics_footprint after each replace: []\n"
                + "E-TEX-11 ledger_purgeable_nonvolatile after each replace: []\n"
                + "E-TEX-11 census.live after each replace: []\n")
        // One reading: its two ledgers and the count beside it, each on its own line, not the footprint.
        series.append(FootprintReading(physFootprint: 9, graphicsFootprint: 5, purgeableNonvolatile: 3), live: 1)
        #expect(
            series.lines(id: "E-MEM-2", when: "at each reading")
                == "E-MEM-2 ledger_tag_graphics_footprint at each reading: [5]\n"
                + "E-MEM-2 ledger_purgeable_nonvolatile at each reading: [3]\n"
                + "E-MEM-2 census.live at each reading: [1]\n")
        // More, in the order read; a ledger below zero and at its largest are printed as they are.
        series.append(FootprintReading(physFootprint: 9, graphicsFootprint: -6, purgeableNonvolatile: .max), live: 0)
        #expect(series.graphics == [5, -6] && series.purgeable == [3, .max] && series.live == [1, 0])
        #expect(
            series.lines(id: "E-MEM-2", when: "at each reading")
                == "E-MEM-2 ledger_tag_graphics_footprint at each reading: [5, -6]\n"
                + "E-MEM-2 ledger_purgeable_nonvolatile at each reading: [3, 9223372036854775807]\n"
                + "E-MEM-2 census.live at each reading: [1, 0]\n")
    }

    @Test func `E-HAR-6 a child's output is read back as the lists it printed`() {
        // The values of a labelled list: three, none, and no list at all.
        #expect(Self.listed("a x: [1, 2, 3]\nb x: []", "a ") == ["1", " 2", " 3"])
        #expect(Self.listed("a x: [1, 2, 3]\nb x: []", "b ") == [])
        #expect(Self.listed("a x: [1, 2, 3]\nb x: []", "c ") == nil && Self.listed("", "a ") == nil)
        // A line that names the label without a whole list is passed over; the first line with one is taken.
        #expect(Self.listed("a x: 7\na y: [4\na z: [5]\na w: [6, 7]", "a ") == ["5"])
        #expect(Self.listed("a x: 7\na y: [4", "a ") == nil)
        // The list is the one after the label, and ends at its bracket.
        #expect(Self.listed("[9, 9] a: [1], 40 bytes [2, 3]", "a") == ["1"])
        #expect(Self.listed("control: a: [1, 2]", "a") == ["1", " 2"])

        let run = Self.replaceRun(Self.series(20 * Self.mib, count: 8)) { (Int64($0), 0, 7, 1) }
        let report = Self.replaceRunReport(run) ?? ""
        #expect(Self.printsLedger(report, id: "E-TEX-11") && Self.printsLedger(Self.controlReport(report, id: "E-TEX-11"), id: "E-TEX-11"))
        #expect(Self.listed(report, "E-TEX-11 census.live ")?.count == 8)
        // Under another id, without the footprints, without any one of the four lines, or with a line that has
        // one value fewer than there are readings: not printed.
        #expect(!Self.printsLedger(report, id: "E-MEM-2") && !Self.printsLedger("", id: "E-TEX-11"))
        let lines = report.split(separator: "\n").map(String.init)
        #expect(lines.count == 6 && lines[0].hasPrefix("E-TEX-11 phys_footprint "))
        for dropped in 0..<5 {
            var rest = lines
            rest.remove(at: dropped)
            #expect(!Self.printsLedger(rest.joined(separator: "\n"), id: "E-TEX-11"), "without line \(dropped)")
        }
        for shortened in 1..<5 {
            var rest = lines
            rest[shortened] = rest[shortened].components(separatedBy: ", ").dropLast().joined(separator: ", ") + "]"
            #expect(Self.listed(rest[shortened], "E-TEX-11 ")?.count == 7)
            #expect(!Self.printsLedger(rest.joined(separator: "\n"), id: "E-TEX-11"), "line \(shortened) one short")
        }
        // The verdict line is not one of them: without it the lists are still all there.
        #expect(Self.printsLedger(lines.dropLast().joined(separator: "\n"), id: "E-TEX-11"))
    }

    @Test func `E-HAR-6 a control's report carries its prefix on every line`() {
        #expect(Self.controlReport("a: [1]\nb: [2]\nc", id: "E-TEX-11") == "E-TEX-11 control: a: [1]\nE-TEX-11 control: b: [2]\nE-TEX-11 control: c")
        // One line, no line, and an empty line between two: each keeps its place behind the prefix.
        #expect(Self.controlReport("a", id: "E-MEM-2") == "E-MEM-2 control: a")
        #expect(Self.controlReport("", id: "E-MEM-2") == "E-MEM-2 control: ")
        #expect(Self.controlReport("a\n\nb\n", id: "X") == "X control: a\nX control: \nX control: b\nX control: ")

        // A whole report, with its step line: seven lines, each behind the prefix, and still read back as lists.
        let stepped = Self.replaceRun(Self.series(20 * Self.mib, changes: [41: Int64(5 * Self.mib / 2)])) { (Int64($0), 0, 7, 1) }
        let report = Self.replaceRunReport(stepped) ?? ""
        let control = Self.controlReport(report, id: "E-TEX-11")
        let lines = control.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.count == 7 && lines.allSatisfy { $0.hasPrefix("E-TEX-11 control: E-TEX-11 ") })
        #expect(lines.map { String($0.dropFirst("E-TEX-11 control: ".count)) }.joined(separator: "\n") == report)
        #expect(Self.printsLedger(control, id: "E-TEX-11") && Self.listed(control, "E-TEX-11 census.live ")?.count == 100)
        // The E-MEM-2 control that never settles: its last line is behind the prefix as well.
        let unsettled = CycleRun(pageBytes: 8, unsettled: Unsettled(cycle: 1, allocated: 3, target: 1, yields: 2))
        let cycle = Self.controlReport(Self.cycleReport(unsettled) ?? "", id: "E-MEM-2")
        #expect(cycle.hasSuffix("\nE-MEM-2 control: E-MEM-2 unsettled after cycle 1: currentAllocatedSize 3 after 2 yields, 1 with the cycle's pages gone"))
        #expect(Self.controlLines(cycle, id: "E-MEM-2") == 6)

        // What a control child's output is held to: every line that names the id starts with the prefix.
        #expect(Self.controlLines(control, id: "E-TEX-11") == 7)
        #expect(Self.controlLines(report, id: "E-TEX-11") == nil)
        // The form before HE-84's review, the prefix on the first line only: not a control's output.
        #expect(Self.controlLines("E-TEX-11 control: " + report, id: "E-TEX-11") == nil)
        // One bare line among the seven, wherever it stands, and a prefix that is not at the start of its line.
        for bare in 0..<7 {
            var mixed = lines.map(String.init)
            mixed[bare] = String(mixed[bare].dropFirst("E-TEX-11 control: ".count))
            #expect(Self.controlLines(mixed.joined(separator: "\n"), id: "E-TEX-11") == nil, "line \(bare) bare")
        }
        #expect(Self.controlLines(" E-TEX-11 control: a", id: "E-TEX-11") == nil)
        // Lines that do not name the id are not the control's and are not counted; no line at all is none.
        #expect(Self.controlLines("warning: x\n" + control + "\n\nMetal: y", id: "E-TEX-11") == 7)
        #expect(Self.controlLines("", id: "E-TEX-11") == 0 && Self.controlLines("E-MEM-2 control: a", id: "E-TEX-11") == 0)
    }

    @Test func `E-HAR-6 the E-TEX-11 children print the readings, the ledger and the verdict`() {
        let run = Self.replaceRun([1, 2, 3, 4, 6, 6, 7]) { (Int64($0) * 10, -Int64($0), 100 + $0, $0 % 2) }
        #expect(run.footprints == [1, 2, 3, 4, 6, 6, 7] && run.allocated == [101, 102, 103, 104, 105, 106, 107])
        #expect(
            Self.replaceRunReport(run)
                == "E-TEX-11 phys_footprint after each replace: [1, 2, 3, 4, 6, 6, 7]\n"
                + "E-TEX-11 currentAllocatedSize after each replace: [101, 102, 103, 104, 105, 106, 107]\n"
                + "E-TEX-11 ledger_tag_graphics_footprint after each replace: [10, 20, 30, 40, 50, 60, 70]\n"
                + "E-TEX-11 ledger_purgeable_nonvolatile after each replace: [-1, -2, -3, -4, -5, -6, -7]\n"
                + "E-TEX-11 census.live after each replace: [1, 0, 1, 0, 1, 0, 1]\n"
                + "E-TEX-11 median of replaces 5 to 7 to replace 7: 6 to 7, within 2% or 2 MiB")
        // An outside run ends with its verdict line, which the GPU test does not take for a pass.
        let climbing = Self.replaceRun(Self.series(20 * Self.mib, changes: [30: Int64(3 * Self.mib / 2), 70: Int64(3 * Self.mib / 2)])) { (0, 0, 0, $0) }
        let outside = Self.replaceRunReport(climbing)
        #expect(outside?.hasSuffix("\nE-TEX-11 median of replaces 5 to 7 to replace 100: 20971520 to 24117248, outside 2% or 2 MiB") == true)
        #expect(outside?.contains(" within 2% or 2 MiB") == false && outside?.contains("the step at") == false)
        // Fewer readings than a baseline needs: no verdict, no report, whatever stood beside them.
        #expect(Self.replaceRunReport(ReplaceRun()) == nil)
        #expect(Self.replaceRunReport(Self.replaceRun([1, 2, 3, 4, 5, 6]) { _ in (1, 1, 1, 1) }) == nil)
        // The footprints alone: the lists beside them are printed as empty as they are.
        #expect(
            Self.replaceRunReport(ReplaceRun(footprints: [1, 2, 3, 4, 6, 6, 7]))
                == "E-TEX-11 phys_footprint after each replace: [1, 2, 3, 4, 6, 6, 7]\n"
                + "E-TEX-11 currentAllocatedSize after each replace: []\n"
                + "E-TEX-11 ledger_tag_graphics_footprint after each replace: []\n"
                + "E-TEX-11 ledger_purgeable_nonvolatile after each replace: []\n"
                + "E-TEX-11 census.live after each replace: []\n"
                + "E-TEX-11 median of replaces 5 to 7 to replace 7: 6 to 7, within 2% or 2 MiB")
    }

    @Test func `E-HAR-6 a step set aside is printed with what stood beside it`() {
        let mib = Self.mib
        // The driver's step as HE-62 saw it: 2.5 MiB in the reading after replace 41, all of it graphics ledger,
        // the device's figure and the live pages as they were.
        let stepped = Self.replaceRun(Self.series(20 * mib, changes: [41: Int64(5 * mib / 2)])) { replace in
            (replace < 41 ? 3_000_000 : 3_000_000 + Int64(5 * mib / 2), 16_384, 2_146_304, 1)
        }
        #expect(Self.replaceVerdict(stepped.footprints) == .step(reading: 41, bytes: 5 * mib / 2))
        let line = "E-TEX-11 replace 40 to the step at replace 41: phys_footprint 20971520 to 23592960, "
            + "ledger_tag_graphics_footprint 3000000 to 5621440, ledger_purgeable_nonvolatile 16384 to 16384, "
            + "currentAllocatedSize 2146304 to 2146304, census.live 1 to 1"
        #expect(Self.stepLine(stepped, reading: 41) == line)
        let report = Self.replaceRunReport(stepped)
        #expect(
            report?.hasSuffix(
                "\nE-TEX-11 median of replaces 5 to 7 to replace 100: 20971520 to 23592960, within 2% or 2 MiB beside one step of 2621440 at replace 41\n" + line) == true)
        // The lists are still read back with the line after them.
        #expect(report.map { Self.printsLedger($0, id: "E-TEX-11") } == true)

        // Any two neighbouring readings, values that fall and values below zero, as they are.
        let falling = Self.replaceRun([9, 5, 7]) { (Int64(4 - $0 * 3), Int64.min + Int64($0), 10 - $0, 3 - $0) }
        #expect(
            Self.stepLine(falling, reading: 2)
                == "E-TEX-11 replace 1 to the step at replace 2: phys_footprint 9 to 5, ledger_tag_graphics_footprint 1 to -2, "
                + "ledger_purgeable_nonvolatile -9223372036854775807 to -9223372036854775806, currentAllocatedSize 9 to 8, census.live 2 to 1")
        #expect(Self.stepLine(falling, reading: 3)?.hasPrefix("E-TEX-11 replace 2 to the step at replace 3: phys_footprint 5 to 7, ") == true)
        // No reading before the first, none after the last, and none at 0 or below.
        #expect(Self.stepLine(falling, reading: 1) == nil && Self.stepLine(falling, reading: 4) == nil)
        #expect(Self.stepLine(falling, reading: 0) == nil && Self.stepLine(falling, reading: -1) == nil)
        #expect(Self.stepLine(ReplaceRun(), reading: 2) == nil)

        // A run in which one list does not reach the step has no line; its report ends with the verdict.
        var cuts = [ReplaceRun](repeating: stepped, count: 5)
        cuts[0].footprints.removeLast(60)
        cuts[1].allocated.removeLast(60)
        cuts[2].ledger.graphics.removeLast(60)
        cuts[3].ledger.purgeable.removeLast(60)
        cuts[4].ledger.live.removeLast(60)
        for (index, cut) in cuts.enumerated() {
            #expect(Self.stepLine(cut, reading: 41) == nil && Self.stepLine(cut, reading: 40) != nil, "list \(index)")
        }
        #expect(Self.replaceRunReport(cuts[1])?.hasSuffix(" within 2% or 2 MiB beside one step of 2621440 at replace 41") == true)
        #expect(Self.replaceRunReport(ReplaceRun(footprints: stepped.footprints))?.hasSuffix(" at replace 41") == true)

        // A flat run set nothing aside: no line.
        let flat = Self.replaceRun(Self.series(20 * mib)) { _ in (0, 0, 0, 0) }
        #expect(Self.replaceRunReport(flat)?.contains("the step at") == false)
    }

    @Test func `E-TEX-11 the step rule's boundaries`() {
        let mib = Self.mib
        let verdict = { (start: UInt64, changes: [Int: Int64]) in Self.replaceVerdict(Self.series(start, changes: changes)) }
        // At the limit end to end there is nothing to set aside; one byte more is a step.
        #expect(verdict(20 * mib, [50: Int64(2 * mib)]) == .flat)
        #expect(verdict(20 * mib, [50: Int64(2 * mib) + 1]) == .step(reading:50, bytes: 2 * mib + 1))
        // A step is at most twice the limit.
        #expect(verdict(20 * mib, [50: Int64(4 * mib)]) == .step(reading:50, bytes: 4 * mib))
        #expect(verdict(20 * mib, [50: Int64(4 * mib) + 1]) == .outside)
        // Beside the step the series is within half the limit, above and below.
        #expect(verdict(20 * mib, [50: Int64(3 * mib), 80: Int64(mib)]) == .step(reading:50, bytes: 3 * mib))
        #expect(verdict(20 * mib, [50: Int64(3 * mib), 80: Int64(mib) + 1]) == .outside)
        #expect(verdict(20 * mib, [50: Int64(4 * mib), 80: -Int64(mib)]) == .step(reading:50, bytes: 4 * mib))
        #expect(verdict(20 * mib, [50: Int64(4 * mib), 80: -Int64(mib) - 1]) == .outside)
        // The first reading after the three baseline readings and the last of all can hold the step. A rise at
        // replace 7 is in one of the three, so it is not the baseline, and is seen in the reading after replace 8,
        // the first that is compared. A rise up to replace 6 is in two of the three and so in the baseline: warm-up.
        #expect(verdict(20 * mib, [8: Int64(3 * mib)]) == .step(reading:8, bytes: 3 * mib))
        #expect(verdict(20 * mib, [7: Int64(3 * mib)]) == .step(reading:8, bytes: 3 * mib))
        #expect(verdict(20 * mib, [100: Int64(3 * mib)]) == .step(reading:100, bytes: 3 * mib))
        #expect(verdict(20 * mib, [6: Int64(3 * mib)]) == .flat)
        #expect(verdict(20 * mib, [5: Int64(3 * mib)]) == .flat && verdict(20 * mib, [3: Int64(3 * mib)]) == .flat)
        #expect(verdict(20 * mib, [5: Int64(3 * mib), 30: Int64(3 * mib / 2), 70: Int64(3 * mib / 2)]) == .outside)
        #expect(verdict(20 * mib, [6: Int64(3 * mib), 30: Int64(3 * mib / 2), 70: Int64(3 * mib / 2)]) == .outside)
        // Above 100 MiB the limit is 2% of the baseline: 10 MiB at 500 MiB.
        #expect(verdict(500 * mib, [50: Int64(10 * mib)]) == .flat)
        #expect(verdict(500 * mib, [50: Int64(20 * mib)]) == .step(reading:50, bytes: 20 * mib))
        #expect(verdict(500 * mib, [50: Int64(20 * mib) + 1]) == .outside)
        #expect(verdict(500 * mib, [50: Int64(15 * mib), 80: Int64(5 * mib)]) == .step(reading:50, bytes: 15 * mib))
        #expect(verdict(500 * mib, [50: Int64(15 * mib), 80: Int64(5 * mib) + 1]) == .outside)
        // Half of an odd limit rounds down: a limit of 2 MiB + 1 leaves 1 MiB beside the step.
        let odd = 50 * (2 * mib + 1)
        #expect(Self.footprintLimit(odd) == 2 * mib + 1)
        #expect(verdict(odd, [50: Int64(3 * mib), 80: Int64(mib)]) == .step(reading:50, bytes: 3 * mib))
        #expect(verdict(odd, [50: Int64(3 * mib), 80: Int64(mib) + 1]) == .outside)
        // Of several rises that would do, the largest is named, and of equal ones the first.
        let tenth = Int64(mib / 10)
        #expect(verdict(20 * mib, [30: 15 * tenth, 60: 12 * tenth, 90: -5 * tenth]) == .step(reading:30, bytes: UInt64(15 * tenth)))
        #expect(verdict(20 * mib, [30: 12 * tenth, 60: 15 * tenth, 90: -5 * tenth]) == .step(reading:60, bytes: UInt64(15 * tenth)))
        #expect(verdict(20 * mib, [30: 13 * tenth, 60: 13 * tenth, 90: -5 * tenth]) == .step(reading:30, bytes: UInt64(13 * tenth)))
        // Fewer than the three baseline readings give no verdict; exactly seven compare their median with reading 7.
        #expect(Self.replaceVerdict([1, 2, 3, 4]) == nil && Self.replaceVerdict([]) == nil)
        #expect(Self.replaceVerdict([1, 2, 3, 4, 9]) == nil && Self.replaceVerdict([1, 2, 3, 4, 9, 9]) == nil)
        #expect(Self.replaceVerdict([1, 2, 3, 4, 9, 9, 9]) == .flat)
        // With seven there is no reading after the baseline to hold a step; the eighth is the first that can.
        #expect(Self.replaceVerdict([0, 0, 0, 0, 0, 0, 3 * mib]) == .outside)
        #expect(Self.replaceVerdict([0, 0, 0, 0, 0, 0, 2 * mib]) == .flat)
        #expect(Self.replaceVerdict([0, 0, 0, 0, 0, 0, 0, 3 * mib]) == .step(reading:8, bytes: 3 * mib))
        // Readings at the top of the range are judged, not trapped on.
        #expect(Self.replaceVerdict([0, 0, 0, 0, 0, 0, 0, .max]) == .outside)
        #expect(Self.replaceVerdict([.max, .max, .max, .max, .max, .max, .max, 0, .max]) == .flat)
        #expect(Self.replaceVerdict([.max, .max, .max, .max, .max, .max, .max, 0]) == .flat)
        #expect(Self.replaceVerdict([0, 0, 0, 0, .max - 1, .max - 1, .max - 1, .max]) == .flat)
        #expect(Self.replaceVerdict([0, 0, 0, 0, 0, .max, 0, .max]) == .outside)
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
        // consecutive readings. Set aside as a step it would leave 0.84 MiB, within half the limit. The baseline of
        // these climbs is the reading after replace 6 (the middle of 5, 6 and 7), so 94 rises lie above it.
        let leaking = climb(32_010, Int64(2 * mib))
        #expect(Self.steadyState(leaking)?.baseline == leaking[5])
        #expect(leaking[99] - leaking[5] == 3_008_940 && leaking[50] - leaking[49] == 2 * mib + 32_010)
        #expect(Self.replaceVerdict(leaking) == .outside)
        // The largest leak the old rule let a recovery hide, on its boundary: a recovery of exactly twice the limit
        // beside exactly half the limit, 5 MiB in all (94 rises of 55_188 and 55_208 bytes more in the last reading).
        let most = rising(55_188, Int64(4 * mib) - 55_188, 55_208)
        #expect(most[99] - most[5] == 5 * mib && most[50] - most[49] == 4 * mib)
        #expect(Self.replaceVerdict(most) == .outside)
        // It is the climb that is refused, not the dip: the same dip on a flat series, and on a climb at the limit.
        #expect(Self.replaceVerdict(climb(0, Int64(2 * mib))) == .flat)
        #expect(Self.replaceVerdict(climb(22_310, Int64(2 * mib))) == .flat)
        #expect(Self.replaceVerdict(climb(22_311, Int64(2 * mib))) == .outside)
    }

    @Test func `E-TEX-11 a climb made below the high during a long dip is still set aside with its recovery`() {
        let mib = Self.mib
        // The bound of the rule, pinned so that nobody reads more into it: `each` bytes more in every reading
        // after replace 5, with one dip of `dip` that starts at replace 8, after the three baseline readings, and
        // is recovered at `back`. The baseline is the reading after replace 6, the middle of the three.
        let dipped = { (each: Int64, dip: Int64, back: Int) -> [UInt64] in
            var changes = Dictionary(uniqueKeysWithValues: (6...100).map { ($0, each) })
            changes[8] = each - dip
            changes[back] = each + dip
            return Self.series(20 * mib, changes: changes)
        }
        // A leak of 2.5 times the limit, 55_188 bytes per replace, under a 4 MiB dip over replaces 8 to 81. The
        // series stays below its baseline until the recovery at 82, which arrives 4_194_288 bytes above it: one
        // rise within twice the limit, and the 993_384 bytes climbed after it are within half the limit.
        let long = dipped(55_188, Int64(4 * mib), 82)
        #expect(Self.steadyState(long)?.baseline == long[5])
        #expect(long[99] - long[5] == 5_187_672 && long[80] < long[5] && long[81] - long[5] == 4_194_288)
        #expect(Self.replaceVerdict(long) == .step(reading:82, bytes: 4_194_288))
        // What it takes: the dip must last until the climb has covered it. Recovered in the next reading, or
        // after 20 readings (1.2 MiB climbed below the high, 3.8 MiB above it), the same leak is outside.
        #expect(Self.replaceVerdict(dipped(55_188, Int64(4 * mib), 9)) == .outside)
        #expect(Self.replaceVerdict(dipped(55_188, Int64(4 * mib), 28)) == .outside)
        // And the leak is still bounded by twice the limit plus half of it: one byte more per replace and the
        // recovery arrives 4_194_364 bytes above the baseline, over twice the limit.
        #expect(Self.replaceVerdict(dipped(55_189, Int64(4 * mib), 82)) == .outside)
        // Shorter, the recovery covers less and more is left beside it: one reading shorter 1_048_572 bytes,
        // still within half the limit; two shorter 1_103_760, and outside.
        #expect(Self.replaceVerdict(dipped(55_188, Int64(4 * mib), 81)) == .step(reading:81, bytes: 4_139_100))
        #expect(Self.replaceVerdict(dipped(55_188, Int64(4 * mib), 80)) == .outside)
    }

    @Test func `E-TEX-11 a rise is measured from the highest reading since the baseline`() {
        let mib = Self.mib
        let half = Int64(mib / 2)
        let verdict = { (changes: [Int: Int64]) in Self.replaceVerdict(Self.series(20 * mib, changes: changes)) }
        // A dip and its recovery are not a rise: alone they are flat, and beside a step the step is the one named.
        #expect(verdict([50: -4 * half, 51: 4 * half]) == .flat)
        #expect(verdict([30: 6 * half, 50: -4 * half, 51: 4 * half]) == .step(reading:30, bytes: 3 * mib))
        #expect(verdict([30: 5 * half, 50: -6 * half, 51: 6 * half]) == .step(reading:30, bytes: 5 * mib / 2))
        // A recovery to exactly the high adds nothing; one that ends above it adds what is above it.
        #expect(verdict([30: -2 * half, 50: 2 * half, 70: 6 * half]) == .step(reading:70, bytes: 3 * mib))
        #expect(verdict([30: 6 * half, 50: -2 * half, 51: 4 * half]) == .step(reading:30, bytes: 3 * mib))
        #expect(verdict([30: 6 * half, 50: -2 * half, 51: 4 * half + 1]) == .outside)
        // Two rises of 1.5 MiB with a dip between them are two rises, though the second reads as one jump of 2.5.
        #expect(verdict([30: 3 * half, 40: -2 * half, 50: 5 * half]) == .outside)
        // A jump after a fall counts from the high: the fall is not part of the step, and the bound of twice the
        // limit is on what is above the high.
        #expect(verdict([30: -2 * half, 50: 7 * half]) == .step(reading:50, bytes: 5 * mib / 2))
        #expect(verdict([30: -2 * half, 50: 10 * half]) == .step(reading:50, bytes: 4 * mib))
        #expect(verdict([30: -2 * half, 50: 10 * half + 1]) == .outside)
        // A step inside a dip: what the recovery adds above the step is held to half the limit like any other rise.
        #expect(verdict([8: -2 * half, 50: 6 * half, 100: 2 * half]) == .step(reading:50, bytes: 2 * mib))
        #expect(verdict([8: -2 * half, 50: 6 * half, 100: 2 * half + 1]) == .outside)
        // A fall at replace 6 is in two of the three baseline readings, so the baseline is the lower level and
        // the same series is a step of 3 MiB above it.
        #expect(verdict([6: -2 * half, 50: 6 * half, 100: 2 * half]) == .step(reading:50, bytes: 3 * mib))
        // The high starts at the baseline: a warm-up reading above it hides no later step, and neither does the
        // reading after replace 5 when it is the one of the three that stands out.
        let warm: [UInt64] = Array(repeating: 30 * mib, count: 4) + (5...100).map { 20 * mib + ($0 >= 50 ? 3 * mib : 0) }
        #expect(Self.replaceVerdict(warm) == .step(reading:50, bytes: 3 * mib))
        // The same at replace 6 and 7: the three are the baseline and none of them is a rise or a high, so one
        // that stands out neither is named as the step nor lets a later rise count from above the baseline.
        for place in 5...7 {
            let spike: [Int: Int64] = [place: 8 * half, place + 1: -8 * half]
            #expect(verdict(spike.merging([50: 6 * half]) { $1 }) == .step(reading:50, bytes: 3 * mib))
            #expect(verdict(spike.merging([50: 8 * half]) { $1 }) == .step(reading:50, bytes: 4 * mib))
            #expect(verdict(spike.merging([50: 8 * half + 1]) { $1 }) == .outside)
        }
        // One reading later the same spike is a rise like any other, and the high (the bound of the rule).
        #expect(verdict([8: 8 * half, 9: -8 * half, 50: 6 * half]) == .step(reading:8, bytes: 4 * mib))
    }

    @Test func `E-TEX-11 property a climb with one dip and its recovery is outside the limit`() {
        let mib = Self.mib
        var generator = SplitMix64(seed: 0x4845_3737)
        for _ in 0..<1000 {
            let baseline = UInt64.random(in: 8 * mib...600 * mib, using: &generator)
            let limit = Self.footprintLimit(baseline)
            // One dip of up to twice the limit, 1 to 8 readings long, anywhere after the three baseline readings,
            // recovered in full. The climb starts after them too, so they are equal and `baseline` is their median.
            let dip = UInt64.random(in: 1...2 * limit, using: &generator)
            let length = Int.random(in: 1...8, using: &generator)
            let from = Int.random(in: 8...100 - length, using: &generator)
            let dipped = { (each: UInt64) -> [UInt64] in
                (1...100).map { (replace: Int) -> UInt64 in
                    let climbed = baseline + UInt64(max(0, replace - 7)) * each
                    return (from..<from + length).contains(replace) ? climbed - dip : climbed
                }
            }
            // On a uniform climb past the limit the recovery excuses nothing, whatever the climb: no rise is more
            // than 9 of its 93 (a dip of at most 8 readings and the recovery), so at least 84 are left beside it.
            // Drawn twice, because a draw over the whole range would rarely land near the limit: once just past
            // it, and once anywhere up to rises that are each over twice the limit.
            let leak = UInt64.random(in: limit / 93 + 1...limit / 30, using: &generator)
            #expect(Self.replaceVerdict(dipped(leak)) == .outside)
            let flood = UInt64.random(in: limit / 30...4 * limit, using: &generator)
            #expect(Self.replaceVerdict(dipped(flood)) == .outside)
            // The control: the same dip on a climb the limit accepts is flat.
            let creep = UInt64.random(in: 0...limit / 93, using: &generator)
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
            // A uniform climb is judged by the limit alone: no rise of it is ever set aside. These series move
            // after the three baseline readings only (93 rises), so `baseline` is their median.
            let each = UInt64.random(in: 0...limit / 40, using: &generator)
            let climb = (1...100).map { baseline + UInt64(max(0, $0 - 7)) * each }
            #expect(Self.replaceVerdict(climb) == (93 * each <= limit ? .flat : .outside))
            // One rise of at most twice the limit on a series that otherwise creeps by at most half the limit
            // is never outside, and when it is a step it is that rise.
            let creep = UInt64.random(in: 0...limit / 186, using: &generator)
            let rise = UInt64.random(in: 1...2 * limit - creep, using: &generator)
            let at = Int.random(in: 8...100, using: &generator)
            let stepped = (1...100).map { baseline + UInt64(max(0, $0 - 7)) * creep + ($0 >= at ? rise : 0) }
            let whole = 93 * creep + rise
            #expect(Self.replaceVerdict(stepped) == (whole <= limit ? .flat : .step(reading:at, bytes: rise + creep)))
            // Two rises, each over half the limit: setting one aside leaves the other.
            let first = UInt64.random(in: limit / 2 + 1...2 * limit, using: &generator)
            let second = UInt64.random(in: limit / 2 + 1...2 * limit, using: &generator)
            let later = Int.random(in: 9...100, using: &generator)
            let earlier = Int.random(in: 8..<later, using: &generator)
            let twice = (1...100).map { baseline + ($0 >= earlier ? first : 0) + ($0 >= later ? second : 0) }
            #expect(Self.replaceVerdict(twice) == .outside)
            // Whatever lies between, a series that ends at most the limit above its baseline is flat, and only
            // such a series. Two of the three baseline readings are `baseline`, so the third does not matter.
            var wandering = (1...100).map { _ in UInt64.random(in: baseline - 3 * limit...baseline + 3 * limit, using: &generator) }
            wandering[4] = baseline
            wandering[6] = baseline
            #expect((Self.replaceVerdict(wandering) == .flat) == (wandering[99] <= baseline + limit))
            // The same series with its three baseline readings in another order has the same verdict.
            let verdict = Self.replaceVerdict(wandering)
            wandering.swapAt(4, 5)
            #expect(Self.replaceVerdict(wandering) == verdict)
            wandering.swapAt(5, 6)
            #expect(Self.replaceVerdict(wandering) == verdict)
        }
    }

    // MARK: E-MEM-2, the verdict and the settle (HE-99)

    /// The bytes of one cycle's four pages on the development Mac, 4 x 1,425,408: what both recorded series
    /// stood above their neighbours by, once or twice.
    static let recordedCyclePages: UInt64 = 5_701_632

    /// The series of the red run `.build/gate/20261206-143423` (its mutation baseline), as runs of equal
    /// readings: the reading after cycle 8 stands one cycle's pages above its neighbours, for that one reading.
    static let recordedHighReading: [UInt64] = [
        (33_768_264, 1), (33_833_800, 1), (33_866_568, 2), (33_899_336, 1), (33_948_488, 1), (33_981_256, 1),
        (39_682_888, 1), (33_981_256, 5), (33_997_640, 1), (34_030_408, 6),
    ].flatMap { Array(repeating: UInt64($0.0), count: $0.1) }

    /// The series of the red run `.build/gate/20261203-101917` (HE-6-2): flat to cycle 18, then one cycle's
    /// pages more after cycle 19 and again after cycle 20.
    static let recordedHeldPages: [UInt64] = [
        (34_702_128, 1), (33_375_024, 1), (34_800_432, 7), (34_816_816, 4), (34_833_200, 5), (40_534_832, 1),
        (46_236_464, 1),
    ].flatMap { Array(repeating: UInt64($0.0), count: $0.1) }

    @Test func `E-MEM-2 the recorded red series are a single high reading and pages still held`() {
        let pages = Self.recordedCyclePages
        // 20261206-143423: nothing climbed. Held to cycle 1 in both directions, one reading failed the series.
        let high = Self.recordedHighReading
        #expect(high.count == 20 && high[7] - high[6] == pages && high[8] == high[6])
        #expect(!Self.withinFootprintLimit(high))
        #expect(Self.steadyState(high, rule: Self.cycleRule)?.baseline == 33_948_488 && high[19] == 34_030_408)
        #expect(Self.cycleVerdict(high) == .flat)
        #expect(Self.footprintReport(high, rule: Self.cycleRule) == "E-MEM-2 median of cycles 5 to 7 to cycle 20: 33948488 to 34030408, within 2% or 2 MiB")
        // 20261203-101917: the pages of cycles 19 and 20 were still held when the footprint was read. As read,
        // the series is outside by every rule, the step rule included: each rise is over twice the limit.
        let held = Self.recordedHeldPages
        #expect(held.count == 20 && held[18] - held[17] == pages && held[19] - held[18] == pages)
        #expect(pages == 4 * 1_425_408 && pages > 2 * Self.footprintLimit(held[5]))
        #expect(!Self.withinFootprintLimit(held))
        #expect(Self.cycleVerdict(held) == .outside && Self.replaceVerdict(held) == .outside)
        // Read once the device has let the pages go, the same run is flat: the cure is the settle, not the rule.
        let settled = Array(held.prefix(18)) + [held[17], held[17]]
        #expect(settled.count == 20 && Self.cycleVerdict(settled) == .flat)
        // And one cycle's pages still held at the last reading alone are outside as well.
        #expect(Self.cycleVerdict(Array(held.prefix(19)) + [held[18]]) == .outside)
    }

    @Test func `E-MEM-2 a climb of one page per cycle is outside the limit`() {
        let mib = Self.mib
        let verdict = { (changes: [Int: Int64]) in Self.cycleVerdict(Self.series(20 * mib, changes: changes, count: 20)) }
        let rises = { (from: Int, each: Int64) in Dictionary(uniqueKeysWithValues: (from...20).map { ($0, each) }) }
        // A page kept per cycle (the control's shape), from the first cycle on.
        #expect(verdict(rises(2, 1_425_408)) == .outside)
        // The slowest climb the limit catches and the fastest it lets through. The baseline of a climb that starts
        // after cycle 5 is the reading after cycle 6, so 14 rises lie above it: 2_097_144 bytes and 2_097_158.
        #expect(verdict(rises(6, 149_796)) == .flat)
        #expect(verdict(rises(6, 149_797)) == .outside)
        // The rule before HE-99 held 19 rises to the limit from cycle 1: 110_376 bytes per cycle passed, 110_377 not.
        #expect(Self.withinFootprintLimit(Self.series(20 * mib, changes: rises(2, 110_376), count: 20)))
        #expect(!Self.withinFootprintLimit(Self.series(20 * mib, changes: rises(2, 110_377), count: 20)))
        // A climb in two lumps, each over half the limit.
        #expect(verdict([10: Int64(3 * mib / 2), 15: Int64(3 * mib / 2)]) == .outside)
        #expect(verdict([10: Int64(mib) + 1, 15: Int64(mib)]) == .outside && verdict([10: Int64(mib), 15: Int64(mib)]) == .flat)
        // No step is set aside for E-MEM-2: one rise past the limit that stays is outside, where the rule of
        // E-TEX-11 names it as the step.
        let stepped = Self.series(20 * mib, changes: [12: Int64(3 * mib)], count: 20)
        #expect(Self.cycleVerdict(stepped) == .outside)
        #expect(Self.replaceVerdict(stepped) == .step(reading: 12, bytes: 3 * mib))
    }

    @Test func `E-MEM-2 a series that ends below its baseline is flat`() {
        let mib = Self.mib
        let verdict = { (start: UInt64, changes: [Int: Int64]) in Self.cycleVerdict(Self.series(start, changes: changes, count: 20)) }
        // A leak is growth. A fall of the limit, of one byte more and of everything is not one.
        #expect(verdict(24 * mib, [12: -Int64(2 * mib)]) == .flat)
        #expect(verdict(24 * mib, [12: -Int64(2 * mib) - 1]) == .flat)
        #expect(verdict(24 * mib, [20: -Int64(24 * mib)]) == .flat)
        #expect(verdict(500 * mib, [12: -Int64(10 * mib) - 1]) == .flat && verdict(500 * mib, [8: -Int64(499 * mib)]) == .flat)
        // Whatever rose on the way, one cycle's pages for one reading included: the end is what is compared.
        #expect(verdict(24 * mib, [10: Int64(3 * mib), 12: -Int64(6 * mib)]) == .flat)
        #expect(verdict(24 * mib, [8: Int64(Self.recordedCyclePages), 9: -Int64(Self.recordedCyclePages)]) == .flat)
        #expect(verdict(24 * mib, [19: Int64(30 * mib), 20: -Int64(30 * mib) - 1]) == .flat)
    }

    @Test func `E-MEM-2 the boundaries of the verdict`() {
        let mib = Self.mib
        let verdict = { (start: UInt64, changes: [Int: Int64]) in Self.cycleVerdict(Self.series(start, changes: changes, count: 20)) }
        // Exactly the limit above the baseline is flat; one byte more is outside.
        #expect(verdict(20 * mib, [12: Int64(2 * mib)]) == .flat)
        #expect(verdict(20 * mib, [12: Int64(2 * mib) + 1]) == .outside)
        // Above 100 MiB the limit is 2% of the baseline: 2 MiB + 1 at 100 MiB + 50, 10 MiB at 500 MiB.
        #expect(verdict(100 * mib + 50, [12: Int64(2 * mib) + 1]) == .flat && verdict(100 * mib + 50, [12: Int64(2 * mib) + 2]) == .outside)
        #expect(verdict(500 * mib, [12: Int64(10 * mib)]) == .flat && verdict(500 * mib, [12: Int64(10 * mib) + 1]) == .outside)
        // A rise up to cycle 6 is in two of the three baseline readings and so in the baseline: warm-up. From
        // cycle 7 on it is above the baseline, in the last reading too.
        #expect(verdict(20 * mib, [2: Int64(3 * mib)]) == .flat && verdict(20 * mib, [5: Int64(3 * mib)]) == .flat)
        #expect(verdict(20 * mib, [6: Int64(3 * mib)]) == .flat)
        #expect(verdict(20 * mib, [7: Int64(3 * mib)]) == .outside && verdict(20 * mib, [8: Int64(3 * mib)]) == .outside)
        #expect(verdict(20 * mib, [20: Int64(2 * mib)]) == .flat && verdict(20 * mib, [20: Int64(2 * mib) + 1]) == .outside)
        // One reading of the three that stands out, above or below, is not the baseline and is not held against the end.
        for place in 5...7 {
            for height in [1, Int64(2 * mib) + 1, Int64(Self.recordedCyclePages)] as [Int64] {
                #expect(verdict(20 * mib, [place: height, place + 1: -height]) == .flat)
                #expect(verdict(20 * mib, [place: -height, place + 1: height]) == .flat)
                #expect(verdict(20 * mib, [place: height, place + 1: -height, 12: Int64(2 * mib) + 1]) == .outside)
            }
        }
        // Fewer than seven readings give no verdict; exactly seven compare the median with reading 7.
        #expect(Self.cycleVerdict([]) == nil && Self.cycleVerdict([1, 2, 3, 4]) == nil)
        #expect(Self.cycleVerdict([1, 2, 3, 4, 9]) == nil && Self.cycleVerdict([1, 2, 3, 4, 9, 9]) == nil)
        #expect(Self.cycleVerdict([1, 2, 3, 4, 9, 9, 9]) == .flat)
        #expect(Self.cycleVerdict([0, 0, 0, 0, 0, 0, 2 * mib]) == .flat && Self.cycleVerdict([0, 0, 0, 0, 0, 0, 2 * mib + 1]) == .outside)
        // Readings at the top of the range are judged, not trapped on.
        #expect(Self.cycleVerdict([0, 0, 0, 0, 0, 0, 0, .max]) == .outside)
        #expect(Self.cycleVerdict([.max, .max, .max, .max, .max, .max, .max, 0]) == .flat)
        #expect(Self.cycleVerdict([0, 0, 0, 0, .max - 1, .max - 1, .max - 1, .max]) == .flat)
        #expect(Self.cycleVerdict([0, 0, 0, 0, 0, .max, 0, .max]) == .outside)
    }

    @Test func `E-MEM-2 the shared verdict takes its warm-up and window from the rule`() {
        let mib = Self.mib
        let rule = { (warmup: Int, window: Int, step: Bool) in
            FootprintRule(id: "E-MEM-2", unit: "lap", warmup: warmup, baselineReadings: window, step: step)
        }
        // The two rules in use differ in the step alone.
        #expect(Self.cycleRule == FootprintRule(id: "E-MEM-2", unit: "cycle", warmup: 5, baselineReadings: 3, step: false))
        #expect(Self.replaceRule == FootprintRule(id: "E-TEX-11", unit: "replace", warmup: 5, baselineReadings: 3, step: true))
        // No warm-up and one reading: the first reading is the baseline, and a series of one is flat.
        let first = rule(1, 1, false)
        #expect(Self.steadyState([5, 9], rule: first)?.baseline == 5 && Self.steadyState([5, 9], rule: first)?.last == 9)
        #expect(Self.footprintVerdict([5], rule: first) == .flat && Self.footprintVerdict([], rule: first) == nil)
        #expect(Self.footprintVerdict([0, 2 * mib], rule: first) == .flat)
        #expect(Self.footprintVerdict([0, 2 * mib + 1], rule: first) == .outside)
        #expect(Self.footprintVerdict([0, 2 * mib + 1], rule: rule(1, 1, true)) == .step(reading: 2, bytes: 2 * mib + 1))
        // Another warm-up and window: readings 2 to 4 are the baseline, reading 5 the first that can be a step.
        #expect(Self.steadyState([9, 1, 3, 2, 7], rule: rule(2, 3, true))?.baseline == 2)
        #expect(Self.footprintVerdict([9, 1, 3, 2], rule: rule(2, 3, true)) == .flat && Self.footprintVerdict([9, 1, 3], rule: rule(2, 3, true)) == nil)
        #expect(Self.footprintVerdict([9 * mib, 0, 0, 3 * mib, 0], rule: rule(2, 3, true)) == .flat)
        #expect(Self.footprintVerdict([0, 0, 0, 0, 3 * mib], rule: rule(2, 3, true)) == .step(reading: 5, bytes: 3 * mib))
        #expect(Self.footprintVerdict([0, 0, 0, 0, 3 * mib], rule: rule(2, 3, false)) == .outside)
        // Of an even number of baseline readings the upper of the middle two is the baseline.
        #expect(Self.steadyState([1, 3, 9], rule: rule(1, 2, false))?.baseline == 3 && Self.steadyState([3, 1, 9], rule: rule(1, 2, false))?.baseline == 3)
        // A rule that names no warm-up reading or no baseline reading gives no verdict, and does not trap.
        for broken in [rule(0, 3, true), rule(-1, 3, true), rule(5, 0, true), rule(5, -1, true), rule(.min, .min, false)] {
            #expect(Self.steadyState(Self.series(20 * mib), rule: broken) == nil)
            #expect(Self.footprintVerdict(Self.series(20 * mib), rule: broken) == nil && Self.footprintReport(Self.series(20 * mib), rule: broken) == nil)
        }
        // A warm-up past the series: no verdict.
        #expect(Self.footprintVerdict([1, 2, 3], rule: rule(4, 1, false)) == nil && Self.footprintVerdict([1, 2, 3], rule: rule(3, 1, false)) == .flat)
        // The report names the rule's id, its unit and its window.
        #expect(Self.footprintReport([9, 4, 4, 4, 4], rule: rule(2, 3, true)) == "E-MEM-2 median of laps 2 to 4 to lap 5: 4 to 4, within 2% or 2 MiB")
        #expect(
            Self.footprintReport([0, 0, 0, 0, 3 * mib], rule: rule(2, 3, true))
                == "E-MEM-2 median of laps 2 to 4 to lap 5: 0 to 3145728, within 2% or 2 MiB beside one step of 3145728 at lap 5")
        #expect(Self.footprintReport([0, 0, 0, 0, 3 * mib], rule: rule(2, 3, false)) == "E-MEM-2 median of laps 2 to 4 to lap 5: 0 to 3145728, outside 2% or 2 MiB")
    }

    @Test func `E-MEM-2 property the cycle verdict is the replace verdict without its step`() {
        let mib = Self.mib
        var generator = SplitMix64(seed: 0x4845_0099)
        var steps = 0
        for _ in 0..<1000 {
            let baseline = UInt64.random(in: 8 * mib...600 * mib, using: &generator)
            let limit = Self.footprintLimit(baseline)
            let count = Int.random(in: 7...30, using: &generator)
            var wandering = (1...count).map { _ in UInt64.random(in: baseline - 3 * limit...baseline + 3 * limit, using: &generator) }
            wandering[4] = baseline
            wandering[6] = baseline
            let cycle = Self.cycleVerdict(wandering)
            // Flat exactly when the last reading is at most the limit above the baseline, whatever lies between.
            #expect((cycle == .flat) == (wandering[count - 1] <= baseline + limit))
            #expect(cycle == .flat || cycle == .outside)
            if case .step? = Self.replaceVerdict(wandering) {
                #expect(cycle == .outside)
            } else {
                #expect(cycle == Self.replaceVerdict(wandering))
            }
            // One rise past the limit on a flat series is the step of E-TEX-11 and outside for E-MEM-2.
            let rise = UInt64.random(in: limit + 1...2 * limit, using: &generator)
            let at = Int.random(in: 8...20, using: &generator)
            let stepped = (1...20).map { baseline + ($0 >= at ? rise : 0) }
            #expect(Self.replaceVerdict(stepped) == .step(reading: at, bytes: rise) && Self.cycleVerdict(stepped) == .outside)
            steps += Self.replaceVerdict(stepped) == .step(reading: at, bytes: rise) ? 1 : 0
            // And the same series ending at or below its baseline is flat.
            #expect(Self.cycleVerdict(stepped + [UInt64.random(in: 0...baseline, using: &generator)]) == .flat)
        }
        #expect(steps == 1000)
    }

    @Test func `E-MEM-2 property a verdict depends on the readings from the warm-up on`() {
        let mib = Self.mib
        var generator = SplitMix64(seed: 0x4845_9901)
        var seen = Set<String>()
        for _ in 0..<1000 {
            let warmup = Int.random(in: 1...8, using: &generator)
            let window = Int.random(in: 1...5, using: &generator)
            let step = Bool.random(using: &generator)
            let rule = FootprintRule(id: "E-MEM-2", unit: "cycle", warmup: warmup, baselineReadings: window, step: step)
            let base = UInt64.random(in: 8 * mib...600 * mib, using: &generator)
            let limit = Self.footprintLimit(base)
            // The baseline readings lie close together and the rest wander up to three limits above them.
            let from = (0..<window).map { _ in UInt64.random(in: base...base + limit / 8, using: &generator) }
            let rest = (0..<Int.random(in: 0...12, using: &generator)).map { _ in UInt64.random(in: base - limit...base + 3 * limit, using: &generator) }
            let before = { (generator: inout SplitMix64) in (1..<warmup).map { _ in UInt64.random(in: 0...2 * base, using: &generator) } }
            let verdict = Self.footprintVerdict(before(&generator) + from + rest, rule: rule)
            // Other readings before the warm-up: the same verdict.
            #expect(Self.footprintVerdict(before(&generator) + from + rest, rule: rule) == verdict)
            // Without them, under the same rule with no warm-up: the same verdict, its step counted from there.
            let bare = FootprintRule(id: "E-MEM-2", unit: "cycle", warmup: 1, baselineReadings: window, step: step)
            switch Self.footprintVerdict(from + rest, rule: bare) {
            case .step(let reading, let bytes)?: #expect(verdict == .step(reading: reading + warmup - 1, bytes: bytes))
            case let other: #expect(verdict == other)
            }
            // One reading short of the baseline: no verdict.
            #expect(Self.footprintVerdict(before(&generator) + from.dropLast(), rule: rule) == nil)
            switch verdict {
            case .flat?: seen.insert("flat")
            case .step?: seen.insert("step")
            case .outside?: seen.insert("outside")
            case nil: seen.insert("none")
            }
        }
        // The generator reaches every verdict, so the comparisons above are not of one case with itself.
        #expect(seen == ["flat", "step", "outside"])
    }

    @Test func `E-MEM-2 the report names the baseline, the last reading and the verdict, or the cycle that did not settle`() {
        let mib = Self.mib
        var flat = CycleRun(footprints: Self.series(20 * mib, count: 20), allocated: Array(repeating: 2_146_304, count: 20), pageBytes: 5_701_632)
        for footprint in flat.footprints {
            flat.ledger.append(FootprintReading(physFootprint: footprint, graphicsFootprint: 3_000_000, purgeableNonvolatile: 16_384), live: 0)
        }
        // The ledgers and the live pages stand between the device's figures and the verdict (E-HAR-6).
        #expect(
            Self.cycleReport(flat)
                == "E-MEM-2 phys_footprint after each unload: \(flat.footprints)\n"
                + "E-MEM-2 currentAllocatedSize at each reading: \(flat.allocated), 5701632 bytes of pages per cycle\n"
                + "E-MEM-2 ledger_tag_graphics_footprint at each reading: \(Array(repeating: 3_000_000, count: 20))\n"
                + "E-MEM-2 ledger_purgeable_nonvolatile at each reading: \(Array(repeating: 16_384, count: 20))\n"
                + "E-MEM-2 census.live at each reading: \(Array(repeating: 0, count: 20))\n"
                + "E-MEM-2 median of cycles 5 to 7 to cycle 20: 20971520 to 20971520, within 2% or 2 MiB")
        #expect(Self.cycleReport(flat).map { Self.printsLedger($0, id: "E-MEM-2") } == true)
        var short = CycleRun(footprints: [1, 2, 3, 4, 9, 9, 8], allocated: [7, 7, 7, 7, 7, 7, 6], pageBytes: 40)
        for (footprint, live) in zip(short.footprints, [0, 0, 1, 0, 0, 2, 0]) {
            short.ledger.append(FootprintReading(physFootprint: footprint, graphicsFootprint: Int64(footprint) - 5, purgeableNonvolatile: -Int64(footprint)), live: live)
        }
        #expect(
            Self.cycleReport(short)
                == "E-MEM-2 phys_footprint after each unload: [1, 2, 3, 4, 9, 9, 8]\n"
                + "E-MEM-2 currentAllocatedSize at each reading: [7, 7, 7, 7, 7, 7, 6], 40 bytes of pages per cycle\n"
                + "E-MEM-2 ledger_tag_graphics_footprint at each reading: [-4, -3, -2, -1, 4, 4, 3]\n"
                + "E-MEM-2 ledger_purgeable_nonvolatile at each reading: [-1, -2, -3, -4, -9, -9, -8]\n"
                + "E-MEM-2 census.live at each reading: [0, 0, 1, 0, 0, 2, 0]\n"
                + "E-MEM-2 median of cycles 5 to 7 to cycle 7: 9 to 8, within 2% or 2 MiB")
        // What the GPU test looks for is in the passing line only.
        let held = Self.cycleReport(CycleRun(footprints: Self.recordedHeldPages, allocated: [], pageBytes: 0))
        #expect(held?.hasSuffix("\nE-MEM-2 median of cycles 5 to 7 to cycle 20: 34800432 to 46236464, outside 2% or 2 MiB") == true)
        #expect(held?.contains(" within 2% or 2 MiB") == false)
        // A cycle that did not settle ends the series: its line names the cycle and the two figures, whatever was
        // read before it, and there is no verdict.
        let unsettled = Unsettled(cycle: 3, allocated: 4_997_120, target: 3_571_712, yields: 10_000)
        let stopped = Self.cycleReport(CycleRun(footprints: [1, 2], allocated: [7, 7], pageBytes: 40, unsettled: unsettled))
        #expect(
            stopped
                == "E-MEM-2 phys_footprint after each unload: [1, 2]\n"
                + "E-MEM-2 currentAllocatedSize at each reading: [7, 7], 40 bytes of pages per cycle\n"
                + "E-MEM-2 ledger_tag_graphics_footprint at each reading: []\n"
                + "E-MEM-2 ledger_purgeable_nonvolatile at each reading: []\n"
                + "E-MEM-2 census.live at each reading: []\n"
                + "E-MEM-2 unsettled after cycle 3: currentAllocatedSize 4997120 after 10000 yields, 3571712 with the cycle's pages gone")
        #expect(stopped?.contains(" within 2% or 2 MiB") == false)
        var late = flat
        late.unsettled = Unsettled(cycle: 20, allocated: 2, target: 1, yields: 0)
        #expect(Self.cycleReport(late)?.contains(" within 2% or 2 MiB") == false)
        #expect(Self.cycleReport(late)?.hasSuffix("E-MEM-2 unsettled after cycle 20: currentAllocatedSize 2 after 0 yields, 1 with the cycle's pages gone") == true)
        // A settled run with fewer readings than the baseline needs has no line.
        #expect(Self.cycleReport(CycleRun()) == nil && Self.cycleReport(CycleRun(footprints: [1, 2, 3, 4, 5, 6], allocated: [], pageBytes: 0)) == nil)
    }

    /// `settle` over a script of figures, the last of them repeated: what it found, and how often it read and paused.
    static func settling(_ figures: [Int], to target: Int, bound: Int) async -> (found: Settle, reads: Int, pauses: Int) {
        var reads = 0
        var pauses = 0
        let found = await settle(
            to: target, bound: bound,
            allocated: {
                reads += 1
                return figures[min(reads, figures.count) - 1]
            },
            yield: { pauses += 1 })
        return (found, reads, pauses)
    }

    @Test func `E-MEM-2 settling reads until the device is at the target, a bounded number of times`() async {
        // At the target at once, or below it: one read, no yield.
        var result = await Self.settling([5], to: 5, bound: 10)
        #expect(result.found == Settle(allocated: 5, yields: 0, settled: true) && result.reads == 1 && result.pauses == 0)
        result = await Self.settling([4], to: 5, bound: 10)
        #expect(result.found == Settle(allocated: 4, yields: 0, settled: true) && result.reads == 1)
        // One byte above it is not settled: the bound runs out, and the figure reported is the last one read.
        result = await Self.settling([6], to: 5, bound: 3)
        #expect(result.found == Settle(allocated: 6, yields: 3, settled: false) && result.reads == 4 && result.pauses == 3)
        result = await Self.settling([9, 8, 7, 6], to: 5, bound: 3)
        #expect(result.found == Settle(allocated: 6, yields: 3, settled: false) && result.reads == 4)
        // The figure comes down after two yields: one yield between two reads, and none after the last.
        result = await Self.settling([9, 9, 5], to: 5, bound: 10)
        #expect(result.found == Settle(allocated: 5, yields: 2, settled: true) && result.reads == 3 && result.pauses == 2)
        result = await Self.settling([9, 4], to: 5, bound: 10)
        #expect(result.found == Settle(allocated: 4, yields: 1, settled: true) && result.reads == 2)
        // Down exactly at the bound is settled; one yield fewer is not.
        result = await Self.settling([9, 9, 5], to: 5, bound: 2)
        #expect(result.found == Settle(allocated: 5, yields: 2, settled: true))
        result = await Self.settling([9, 9, 5], to: 5, bound: 1)
        #expect(result.found == Settle(allocated: 9, yields: 1, settled: false) && result.reads == 2)
        // No bound, or one below zero: one read, no yield, and the figure decides (the control that reads at once).
        result = await Self.settling([9, 5], to: 5, bound: 0)
        #expect(result.found == Settle(allocated: 9, yields: 0, settled: false) && result.reads == 1 && result.pauses == 0)
        result = await Self.settling([5], to: 5, bound: 0)
        #expect(result.found == Settle(allocated: 5, yields: 0, settled: true))
        result = await Self.settling([9, 5], to: 5, bound: -1)
        #expect(result.found == Settle(allocated: 9, yields: 0, settled: false) && result.reads == 1)
        // A target nothing reaches, and the ends of the range.
        result = await Self.settling([0], to: -1, bound: 2)
        #expect(result.found == Settle(allocated: 0, yields: 2, settled: false))
        result = await Self.settling([.max, .min], to: .min, bound: 1)
        #expect(result.found == Settle(allocated: .min, yields: 1, settled: true))
        result = await Self.settling([.max], to: .max, bound: 1)
        #expect(result.found == Settle(allocated: .max, yields: 0, settled: true))
        // The bound E-MEM-2 waits for.
        #expect(Self.settleBound == 10_000)
    }

    @Test func `E-MEM-2 property settling yields exactly as often as the figure is above the target`() async {
        var generator = SplitMix64(seed: 0x4845_9902)
        for _ in 0..<1000 {
            let target = Int.random(in: 0...1 << 30, using: &generator)
            let above = Int.random(in: 0...12, using: &generator)
            let bound = Int.random(in: 0...12, using: &generator)
            let end = target - Int.random(in: 0...4096, using: &generator)
            let figures = (0..<above).map { _ in target + Int.random(in: 1...1 << 24, using: &generator) } + [end]
            let result = await Self.settling(figures, to: target, bound: bound)
            #expect(result.found.yields == min(above, bound) && result.found.settled == (above <= bound))
            #expect(result.found.allocated == figures[min(above, bound)])
            #expect(result.reads == result.found.yields + 1 && result.pauses == result.found.yields)
        }
    }

    @Test func `E-MEM-2 the settle target is the figure before the loads, and in cycle 1 the peak less the pages`() {
        // The figures of the development Mac (`.build/gate/20261208-201736`): cycle 1 starts at 393_216 and ends
        // with the idle staging buffer and the renderer's buffers made; every later cycle returns to where it began.
        #expect(Self.settleTarget(cycle: 1, before: 393_216, peak: 7_847_936, pageBytes: 5_701_632) == 2_146_304)
        #expect(Self.settleTarget(cycle: 2, before: 2_146_304, peak: 7_847_936, pageBytes: 5_701_632) == 2_146_304)
        // From cycle 2 on the peak and the pages do not enter it, and in cycle 1 the figure before does not.
        #expect(Self.settleTarget(cycle: 2, before: 7, peak: 100, pageBytes: 40) == 7)
        #expect(Self.settleTarget(cycle: 20, before: 7, peak: 0, pageBytes: 0) == 7)
        #expect(Self.settleTarget(cycle: 1, before: 7, peak: 100, pageBytes: 40) == 60)
        #expect(Self.settleTarget(cycle: 1, before: 7, peak: 100, pageBytes: 0) == 100)
        // Pages the device does not count (a figure below their bytes) give a target nothing reaches: unsettled.
        #expect(Self.settleTarget(cycle: 1, before: 7, peak: 0, pageBytes: 40) == -40)
        // Only the first cycle is the exception.
        #expect(Self.settleTarget(cycle: 0, before: 7, peak: 100, pageBytes: 40) == 7)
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
