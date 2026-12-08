#if os(macOS)
import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// The box sort on the pinned peak-wave trace (E-SORT-11, D25 consequence 3): the measured case that decides
/// whether D14's screen-space bucketing is built. The trace is converted before anything is timed.
@Suite struct BoxSortTraceTests {
    /// The budget of one frame's sort on the trace, in milliseconds: D-SORT-1's full re-sort.
    static let budget = 1.0

    /// The pinned trace's frames on the converter's projection.
    static func frames() throws -> (frames: [FrameDescription], grid: GridProjection) {
        let trace = try MoverTrace(data: try PinnedTrace.data())
        let converter = try PinnedTrace.converter(for: trace)
        return (try converter.frames(of: trace), converter.projection)
    }

    /// The `percent`th percentile of `samples` by nearest rank: the least sample that at least that share of
    /// them does not exceed. `nil` for no sample or a percentile outside 1...100.
    static func percentile(_ percent: Int, of samples: [Double]) -> Double? {
        guard !samples.isEmpty, (1...100).contains(percent) else { return nil }
        let sorted = samples.sorted()
        // The rank is the ceiling of percent/100 of the count, in whole numbers.
        return sorted[(percent * sorted.count + 99) / 100 - 1]
    }

    /// How many samples are over `budget`; a sample at the budget is within it.
    static func over(_ budget: Double, _ samples: [Double]) -> Int {
        samples.filter { $0 > budget }.count
    }

    // MARK: happy

    @Test func `E-SORT-11 the pinned trace sorts through a cache as without one`() throws {
        let (frames, grid) = try Self.frames()
        #expect(frames.count == 90)
        let cache = BoxSort.Cache()
        var held: BoxSortCacheTests.Held?
        for (index, frame) in frames.enumerated() {
            // `check` holds the order and the cycles to the sort without a cache, and the cost to E-SORT-9's rule.
            let result = try BoxSortCacheTests.check(frame.sprites, on: grid, through: cache, after: &held, "frame \(index)")
            #expect(result.order.sorted() == Array(frame.sprites.indices), "frame \(index)")
            // Every mover moves on every tick of the peak wave: the cache spares this trace nothing.
            #expect(result.resorted == frame.sprites.count, "frame \(index)")
        }
    }

    @Test func `E-SORT-12 the pinned trace reports no cycle on any of its 90 frames`() throws {
        let (frames, grid) = try Self.frames()
        let view = BoxSort.View(grid)
        let cache = BoxSort.Cache()
        var (ringed, occlusions, standing) = (0, 0, 0)
        for (index, frame) in frames.enumerated() {
            let plain = try SpriteOrder.sorted(of: frame.sprites, projection: grid)
            let cached = try SpriteOrder.sorted(of: frame.sprites, projection: grid, cache: cache)
            #expect(plain.cycles.isEmpty && cached.cycles.isEmpty, "frame \(index): \(plain.cycles)")
            #expect(cached.order == plain.order, "frame \(index)")
            var place = [Int](repeating: 0, count: frame.sprites.count)
            for (position, sprite) in plain.order.enumerated() { place[sprite] = position }
            let extents = try frame.sprites.map { try #require(BoxSortCacheTests.extent($0)) }
            let rects = extents.map { BoxSort.Rect($0, view) }
            var before = Array(repeating: [Int](), count: extents.count)
            for a in extents.indices {
                for b in extents.indices where b > a && rects[a].overlaps(rects[b]) {
                    let relation = BoxSort.relation(extents[a], extents[b], view: view)
                    guard relation != .none else { continue }
                    let (first, second) = relation == .behind ? (a, b) : (b, a)
                    before[first].append(second)
                    // Two movers that are apart, one hiding the other: drawn in that order, whatever ring
                    // the movers standing in them close.
                    if (0..<3).contains(where: { extents[a].max[$0] <= extents[b].min[$0] || extents[b].max[$0] <= extents[a].min[$0] }) {
                        #expect(place[first] < place[second], "frame \(index): \(a) \(b)")
                        occlusions += 1
                    } else {
                        standing += 1
                    }
                }
            }
            if BoxOracle.components(before).contains(where: { $0.count > 1 }) { ringed += 1 }
        }
        // The trace is the case: movers hide each other and stand in each other on it, and in some frames the
        // relation holds a ring, which is broken and is no cycle of occlusions.
        #expect(ringed > 0 && occlusions > 10_000 && standing > 1000, "\(ringed) frames with a ring, \(occlusions) occlusions, \(standing) pairs standing in each other")
    }

    // MARK: unhappy

    @Test func `E-SORT-11 the percentile of no sample is refused`() {
        #expect(Self.percentile(50, of: []) == nil)
        #expect(Self.percentile(0, of: [1, 2]) == nil)
        #expect(Self.percentile(101, of: [1, 2]) == nil)
        #expect(Self.percentile(-1, of: [1, 2]) == nil)
        // Over a budget is strictly over it.
        #expect(Self.over(1, []) == 0)
        #expect(Self.over(1, [0.5, 1, 1.0.nextUp, 7]) == 2)
        #expect(Self.over(1, [1, 1, 1]) == 0)
    }

    // MARK: edge

    @Test func `E-SORT-11 percentiles are nearest rank`() throws {
        #expect(Self.percentile(1, of: [4]) == 4 && Self.percentile(50, of: [4]) == 4 && Self.percentile(100, of: [4]) == 4)
        // Two samples: the lower up to the 50th, the upper from the 51st.
        #expect(Self.percentile(50, of: [9, 3]) == 3 && Self.percentile(51, of: [9, 3]) == 9)
        // The trace's 90 frames: the 50th percentile is the 45th sample, the 99th the greatest.
        let ninety = Array((1...90).map(Double.init).reversed())
        #expect(Self.percentile(50, of: ninety) == 45 && Self.percentile(99, of: ninety) == 90 && Self.percentile(98, of: ninety) == 89)
        #expect(Self.percentile(1, of: ninety) == 1 && Self.percentile(100, of: ninety) == 90)
        // A hundred samples: the 99th is the 99th, and 101 samples give the 100th.
        var random = SplitMix64(seed: 0x9E4C)
        let hundred = (1...100).map(Double.init).shuffled(using: &random)
        #expect(Self.percentile(99, of: hundred) == 99 && Self.percentile(50, of: hundred) == 50)
        #expect(Self.percentile(99, of: (1...101).map(Double.init)) == 100)
    }

    @Test func `E-SORT-11 the trace replayed backward and a frame repeated`() throws {
        let (frames, grid) = try Self.frames()
        let cache = BoxSort.Cache()
        var held: BoxSortCacheTests.Held?
        // Backward, each frame twice: the second time it is the frame the cache holds.
        for (index, frame) in frames.enumerated().reversed() where index % 9 == 0 {
            try BoxSortCacheTests.check(frame.sprites, on: grid, through: cache, after: &held, "frame \(index)")
            let again = try BoxSortCacheTests.check(frame.sprites, on: grid, through: cache, after: &held, "frame \(index) again")
            #expect(again.resorted == 0 && again.pairTests == 0, "frame \(index)")
        }
        // The first frame after the last one: movers that left are gone from the cache with their edges.
        let first = try #require(frames.first)
        let last = try #require(frames.last)
        try BoxSortCacheTests.check(last.sprites, on: grid, through: cache, after: &held)
        try BoxSortCacheTests.check(first.sprites, on: grid, through: cache, after: &held)
        try BoxSortCacheTests.check([], on: grid, through: cache, after: &held)
        try BoxSortCacheTests.check(last.sprites, on: grid, through: cache, after: &held)
    }

    // MARK: PERF

    @Test func `E-SORT-11 Perf the box sort on the pinned trace`() throws {
        let (frames, grid) = try Self.frames()
        // What the trace costs in pair tests, without a cache and through one: counts, the same on any machine.
        let cache = BoxSort.Cache()
        var (fullest, pairs, cachedPairs, boxes, resorted) = (0, 0, 0, 0, 0)
        var (cyclic, inCycles) = (0, 0)
        for frame in frames {
            let plain = try SpriteOrder.sorted(of: frame.sprites, projection: grid)
            let cached = try SpriteOrder.sorted(of: frame.sprites, projection: grid, cache: cache)
            #expect(cached.order == plain.order)
            // The frames with a cycle and the most movers in the cycles of one frame: 0 since HE-144 (E-SORT-12).
            // Movers that stand in each other are of one size and are ordered by their centres, and a ring
            // they close with movers that hide each other is no cycle of occlusions.
            if !plain.cycles.isEmpty { cyclic += 1 }
            inCycles = max(inCycles, plain.cycles.map(\.ids.count).reduce(0, +))
            fullest = max(fullest, plain.pairTests)
            pairs += plain.pairTests
            cachedPairs += cached.pairTests
            boxes += plain.resorted
            resorted += cached.resorted
        }
        #expect(boxes == frames.map(PinnedTrace.sortables).reduce(0, +))
        #expect(cachedPairs <= pairs && resorted <= boxes && fullest > 0)
        // The time of each frame's sort, the frames in order through one cache as the frame loop sorts them:
        // the least of five passes per frame, so that a pause of the machine is not a frame's cost.
        var times = [Double](repeating: .infinity, count: frames.count)
        // lint:allow time-probe - a least per frame of the 90, the passes through one cache each: not one number
        let clock = ContinuousClock()  // lint:allow clock - a PERF time probe: printed for the perf step, never asserted
        for _ in 0..<5 {
            let cache = BoxSort.Cache()
            for (index, frame) in frames.enumerated() {
                let start = clock.now
                _ = try SpriteOrder.sorted(of: frame.sprites, projection: grid, cache: cache)
                let elapsed = clock.now - start
                times[index] = min(times[index], TimeProbe.milliseconds(of: elapsed))
            }
        }
        let p50 = try #require(Self.percentile(50, of: times))
        let p99 = try #require(Self.percentile(99, of: times))
        print("PERF sort.peak_trace_pair_tests_fullest \(fullest) pairs count")
        print("PERF sort.peak_trace_pair_tests \(pairs) pairs count")
        print("PERF sort.peak_trace_cached_pair_tests \(cachedPairs) pairs count")
        print("PERF sort.peak_trace_boxes \(boxes) boxes count")
        print("PERF sort.peak_trace_cached_resorted \(resorted) boxes count")
        print("PERF sort.peak_trace_frames_with_cycle \(cyclic) frames count")
        print("PERF sort.peak_trace_movers_in_cycles_most \(inCycles) movers count")
        print("PERF sort.peak_trace_time_p50 \(p50) ms time")
        print("PERF sort.peak_trace_time_p99 \(p99) ms time")
        print("PERF sort.peak_trace_frames_over_budget \(Self.over(Self.budget, times)) frames count")
    }
}
#endif
