import HearthHarness
import Testing

@testable import HearthEngine

/// The box sort's cache (E-SORT-9): what a frame costs after the frame before it, counted against a model
/// written here, and that the order and the cycles are those of the sort without a cache whatever came before.
struct BoxSortCacheTests {
    typealias Box = BoxOracle.Box
    typealias Projection = BoxOracle.Projection

    /// The frame a cache holds: the last one that reached the box sort through it.
    struct Held {
        var sprites: [Sprite]
        var grid: GridProjection
    }

    /// A sprite's key as the sort compares it: a depth left to the grid resolved.
    static func resolved(_ sprite: Sprite, _ grid: GridProjection) -> SpriteOrder? {
        guard var key = sprite.order else { return nil }
        if key.depth == nil, let point = sprite.grid { key.depth = Float(grid.depth(of: point)) }
        return key
    }

    static func extent(_ sprite: Sprite) -> BoxSort.Extent? {
        guard let box = sprite.box, let grid = sprite.grid else { return nil }
        return BoxSort.Extent(box, at: grid)
    }

    /// What sorting `sprites` through a cache that holds `held` must cost, by the rule and none of the sort's
    /// code but a box's rectangle: a boxed sprite stands when the held frame, under the same view, has a boxed
    /// sprite of its key at its place; every other boxed sprite is re-sorted, and a pair is tested when it is of
    /// one band, its rectangles share area and one of the two is re-sorted.
    static func cost(of sprites: [Sprite], on grid: GridProjection, after held: Held?) -> (resorted: Int, pairTests: Int) {
        let view = BoxSort.View(grid)
        var stood = [SpriteOrder: BoxSort.Extent]()
        if let held, BoxSort.View(held.grid) == view {
            for sprite in held.sprites {
                if let key = resolved(sprite, held.grid), let extent = extent(sprite) { stood[key] = extent }
            }
        }
        var boxed = [(band: Int, rect: BoxSort.Rect, moved: Bool)]()
        for sprite in sprites {
            guard let key = resolved(sprite, grid), let extent = extent(sprite) else { continue }
            boxed.append((key.band, BoxSort.Rect(extent, view), stood[key] != extent))
        }
        var pairs = 0
        for a in boxed.indices {
            for b in boxed.indices where b > a && boxed[a].band == boxed[b].band && (boxed[a].moved || boxed[b].moved) {
                if boxed[a].rect.overlaps(boxed[b].rect) { pairs += 1 }
            }
        }
        return (boxed.filter(\.moved).count, pairs)
    }

    /// Sorts `sprites` through `cache` and holds the result to the sort without a cache and to `cost`; returns
    /// it and what the cache holds afterwards.
    @discardableResult
    static func check(
        _ sprites: [Sprite], on grid: GridProjection, through cache: BoxSort.Cache, after held: inout Held?,
        _ note: @autoclosure () -> String = "", location: SourceLocation = #_sourceLocation
    ) throws -> BoxSort.Result {
        let plain = try SpriteOrder.sorted(of: sprites, projection: grid)
        let cached = try SpriteOrder.sorted(of: sprites, projection: grid, cache: cache)
        #expect(cached.order == plain.order, "\(note())", sourceLocation: location)
        #expect(cached.cycles == plain.cycles, "\(note())", sourceLocation: location)
        let expected = cost(of: sprites, on: grid, after: held)
        #expect(cached.resorted == expected.resorted, "\(note()): boxes re-sorted", sourceLocation: location)
        #expect(cached.pairTests == expected.pairTests, "\(note()): pair tests", sourceLocation: location)
        if sprites.contains(where: { $0.order != nil && $0.box != nil }) { held = Held(sprites: sprites, grid: grid) }
        return cached
    }

    static func key(_ depth: Float, _ id: Int, band: Int = 0, part: Int = 0) -> SpriteOrder {
        SpriteOrder(band: band, depth: depth, id: id, part: part)
    }

    /// A mover 0.4 by 0.4 by 1 with its centre at (`i`, `j`) hundredths on the ground, keyed `id`.
    static func mover(_ i: Int, _ j: Int, id: Int, depth: Float = -100) -> Sprite {
        var sprite = OrderTests.sprite(id, key(depth, id))
        sprite.grid = GridPoint(i: Double(i) / 100, j: Double(j) / 100)
        sprite.box = SortBox(min: GridPoint(i: -0.2, j: -0.2, h: 0), max: GridPoint(i: 0.2, j: 0.2, h: 1))
        return sprite
    }

    /// Three hundred boxes that do not intersect (`BoxSortTests.crowd`) and a mover among them.
    static func town(moverAt i: Int, _ j: Int) -> [Sprite] {
        BoxSortTests.crowd(movers: false) + [mover(i, j, id: 1000)]
    }

    /// Twelve boxes on the 20 by 20 grid, keyed by depths that have nothing to do with them.
    static func scene(seed: UInt64) -> [Sprite] {
        var random = SplitMix64(seed: seed ^ 0xCAC4E)
        return BoxOracle.boxes(seed: seed).enumerated().map { index, box in
            BoxSortTests.sprite(index, box, key(Float(Int.random(in: -50...50, using: &random)), index))
        }
    }

    // MARK: happy

    @Test func `E-SORT-9 with nothing moved the next frame runs no pair test and re-sorts no box`() throws {
        let grid = try CorpusProjection.diamond48x28.grid()
        let sprites = BoxSortTests.crowd(movers: false)
        let cache = BoxSort.Cache()
        var held: Held?
        let first = try Self.check(sprites, on: grid, through: cache, after: &held)
        #expect(first.resorted == 300 && first.pairTests > 300)
        #expect(first == (try SpriteOrder.sorted(of: sprites, projection: grid)))
        for _ in 0..<3 {
            let next = try Self.check(sprites, on: grid, through: cache, after: &held)
            #expect(next.resorted == 0 && next.pairTests == 0)
            #expect(next.order == first.order)
        }
    }

    @Test func `E-SORT-9 one mover stepping re-sorts one box and tests only its pairs`() throws {
        let grid = try CorpusProjection.diamond48x28.grid()
        let cache = BoxSort.Cache()
        var held: Held?
        let first = try Self.check(Self.town(moverAt: 500, 3000), on: grid, through: cache, after: &held)
        #expect(first.resorted == 301)
        var (tested, orders) = (0, Set<[Int]>())
        for step in 1...100 {
            // Along i through the town, a quarter of a tile a step.
            let result = try Self.check(Self.town(moverAt: 500 + step * 25, 3000), on: grid, through: cache, after: &held, "step \(step)")
            #expect(result.resorted == 1, "step \(step)")
            #expect(result.pairTests < 30, "step \(step): \(result.pairTests) pair tests for one mover")
            tested += result.pairTests
            orders.insert(result.order)
        }
        // The walk is no empty case: the mover's rectangle met others, and its place among them changed.
        #expect(tested > 100 && orders.count > 10, "\(tested) pair tests, \(orders.count) orders")
    }

    @Test func `E-SORT-9 any sequence of edits sorts as without a cache`() throws {
        let grids = try Projection.corpus.map { try $0.engine() }
        var (frames, kept, resorted, withCycle) = (0, 0, 0, 0)
        for sequence in 0..<1000 {
            var random = SplitMix64(seed: 0x5E9_0000 + UInt64(sequence))
            var grid = grids[sequence % grids.count]
            var sprites = Self.scene(seed: 0xB0C5_0000 + UInt64(sequence))
            // Every fifth sequence starts with the three-box cycle beside the scene, for the edits to break.
            if sequence % 5 == 0 {
                sprites += BoxSortOrderTests.cycle(22, 0).enumerated().map { index, box in BoxSortTests.sprite(900 + index, box, Self.key(0, 900 + index)) }
            }
            var nextID = sprites.count
            let cache = BoxSort.Cache()
            var held: Held?
            for frame in 0..<8 {
                let pick = Int.random(in: 0..<max(sprites.count, 1), using: &random)
                switch frame == 0 ? 0 : Int.random(in: 0...12, using: &random) {
                case 0: break
                case 1 where !sprites.isEmpty:
                    // One box steps, by hundredths, into or out of others.
                    sprites[pick].grid?.i += Double(Int.random(in: -150...150, using: &random)) / 100
                case 2:
                    for index in sprites.indices where Bool.random(using: &random) {
                        sprites[index].grid?.j += Double(Int.random(in: -100...100, using: &random)) / 100
                    }
                case 3 where sprites.count > 1: sprites.remove(at: pick)
                case 4:
                    let box = Box.tiles(Int.random(in: 0...17, using: &random), Int.random(in: 0...17, using: &random), Int.random(in: 0...2, using: &random), size: (Int.random(in: 1...3, using: &random), Int.random(in: 1...3, using: &random)), height: Int.random(in: 0...3, using: &random))
                    sprites.insert(BoxSortTests.sprite(nextID, box, Self.key(Float(Int.random(in: -50...50, using: &random)), nextID)), at: Int.random(in: 0...sprites.count, using: &random))
                    nextID += 1
                case 5 where !sprites.isEmpty: sprites[pick].order?.depth = Float(Int.random(in: -50...50, using: &random))
                case 6 where !sprites.isEmpty:
                    sprites[pick].box = sprites[pick].box == nil ? SortBox(footprintI: 1, footprintJ: 2, height: 1) : nil
                case 7 where !sprites.isEmpty: sprites[pick].order?.band = Int.random(in: 0...1, using: &random)
                case 8: sprites.shuffle(using: &random)
                case 9 where !sprites.isEmpty: sprites[pick].box?.max.h += Double(Int.random(in: 1...2, using: &random))
                case 10: grid = grids[Int.random(in: 0..<grids.count, using: &random)]
                case 11 where !sprites.isEmpty: sprites[pick].order?.depth = nil
                case 12 where !sprites.isEmpty: sprites[pick].order = nil; sprites[pick].box = nil
                default: break
                }
                let result = try Self.check(sprites, on: grid, through: cache, after: &held, "sequence \(sequence) frame \(frame)")
                frames += 1
                let boxes = sprites.filter { $0.box != nil }.count
                if result.resorted < boxes { kept += 1 }
                resorted += result.resorted
                if !result.cycles.isEmpty { withCycle += 1 }
            }
        }
        // The sequences are not trivial: most frames keep boxes, many re-sort some, some hold a cycle.
        #expect(frames == 8000)
        #expect(kept > 6000 && resorted > 20_000 && withCycle > 300, "\(kept) frames kept a box, \(resorted) re-sorted, \(withCycle) with a cycle")
    }

    @Test func `E-SORT-9 a cycle is kept and reported from the cache`() throws {
        let grid = try CorpusProjection.diamond48x28.grid()
        let sprites = BoxSortOrderTests.cycle().enumerated().map { index, box in BoxSortTests.sprite(index, box, Self.key(0, index + 1)) }
        let cache = BoxSort.Cache()
        var held: Held?
        let first = try Self.check(sprites, on: grid, through: cache, after: &held)
        #expect(first.cycles == [SortCycle(band: 0, ids: [1, 2, 3])] && first.pairTests == 3)
        let second = try Self.check(sprites, on: grid, through: cache, after: &held)
        #expect(second.cycles == first.cycles && second.pairTests == 0 && second.order == first.order)
        // A fourth box steps in beside it: the cycle's own edges are kept, not asked again, and it is still reported.
        let third = try Self.check(sprites + [Self.mover(700, 700, id: 9)], on: grid, through: cache, after: &held)
        #expect(third.cycles == first.cycles && third.resorted == 1)
        // One of the three steps away: the cycle is gone with its edges.
        var open = sprites
        open[0].grid?.i += 10
        let fourth = try Self.check(open, on: grid, through: cache, after: &held)
        #expect(fourth.cycles.isEmpty && fourth.resorted == 1)
    }

    @Test func `E-SORT-9 a plan with a cache is the plan without one`() throws {
        let grid = try CorpusProjection.diamond48x28.grid()
        let cache = BoxSort.Cache()
        for step in [0, 1, 1, 2] {
            let frame = FrameDescription(sprites: Self.town(moverAt: 2000 + step * 50, 3000), projection: grid)
            let plain = try BoxSortTests.plan(frame)
            let cached = try FramePlan(frame: frame, target: BoxSortTests.target, options: RenderOptions(), table: .empty, sortCache: cache)
            #expect(cached.sprites.map(\.sprite) == plain.sprites.map(\.sprite), "step \(step)")
            #expect(cached.sortCycles == plain.sortCycles)
            // The plan sorted through the cache: it holds the frame's keyed sprites.
            #expect(cache.keyed.count == 301)
            #expect(cache.keyed.contains { $0.key.id == 1000 && $0.box == Self.extent(frame.sprites[300]) })
        }
        // The cycle of a plan that took its order from the cache is the plan's to report.
        let cycle = BoxSortOrderTests.cycle().enumerated().map { index, box in BoxSortTests.sprite(index, box, Self.key(0, index + 1)) }
        let frame = FrameDescription(sprites: cycle, projection: grid)
        for _ in 0..<2 {
            let plan = try FramePlan(frame: frame, target: BoxSortTests.target, options: RenderOptions(), table: .empty, sortCache: cache)
            #expect(plan.sortCycles == [SortCycle(band: 0, ids: [1, 2, 3])])
        }
    }

    // MARK: unhappy

    @Test func `E-SORT-9 a refused frame leaves a cache the next frame can use`() throws {
        let grid = try CorpusProjection.diamond48x28.grid()
        let good = Self.scene(seed: 0xB0C5_0001)
        let cache = BoxSort.Cache()
        var held: Held?
        try Self.check(good, on: grid, through: cache, after: &held)
        var twice = good
        twice[5].order = twice[2].order
        var lost = good
        lost[3].box?.max.h = .infinity
        var inverted = good
        inverted[4].box?.min.i = 99
        for (name, bad, index, fault) in [
            ("duplicate", twice, 5, SpriteFault.duplicateOrder(of: 2)), ("not finite", lost, 3, .valueNotFinite("box.max.h")),
            ("inverted", inverted, 4, .boxInverted(axis: "i")),
        ] {
            #expect(BoxSortTests.failure { _ = try SpriteOrder.sorted(of: bad, projection: grid, cache: cache) } == .invalidSprite(index: index, fault), "\(name)")
            #expect(BoxSortTests.failure { _ = try SpriteOrder.sorted(of: bad, projection: grid) } == .invalidSprite(index: index, fault), "\(name)")
            // The refused frame never reached the cache: the good one stands in it, and costs nothing.
            let again = try Self.check(good, on: grid, through: cache, after: &held, name)
            #expect(again.resorted == 0 && again.pairTests == 0, "\(name)")
        }
        // A frame without a projection is refused the same, with a cache or without.
        #expect(BoxSortTests.failure { _ = try SpriteOrder.sorted(of: good, projection: nil, cache: cache) } == .invalidSprite(index: 0, .boxWithoutGrid))
        var moved = good
        moved[0].grid?.i += 0.5
        #expect(try Self.check(moved, on: grid, through: cache, after: &held).resorted == 1)
    }

    @Test func `E-SORT-9 another view re-sorts every box`() throws {
        let sprites = Self.scene(seed: 0xB0C5_0002)
        let diamond = try CorpusProjection.diamond48x28.grid()
        let orthogonal = try CorpusProjection.orthogonal.grid()
        let cache = BoxSort.Cache()
        var held: Held?
        try Self.check(sprites, on: diamond, through: cache, after: &held)
        let other = try Self.check(sprites, on: orthogonal, through: cache, after: &held)
        #expect(other.resorted == 12)
        #expect(other == (try SpriteOrder.sorted(of: sprites, projection: orthogonal)))
        // And back: the first view's edges were not kept beside the second's.
        #expect(try Self.check(sprites, on: diamond, through: cache, after: &held).resorted == 12)
        // The projection's origin is no part of the view: a pan re-sorts nothing.
        let panned = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 300.5, y: -77))
        let pan = try Self.check(sprites, on: panned, through: cache, after: &held)
        #expect(pan.resorted == 0 && pan.pairTests == 0)
    }

    @Test func `E-SORT-9 without the tie-break or the box sort the cache is not used`() throws {
        let grid = try CorpusProjection.diamond48x28.grid()
        let sprites = Self.scene(seed: 0xB0C5_0003)
        let cache = BoxSort.Cache()
        var held: Held?
        try Self.check(sprites, on: grid, through: cache, after: &held)
        // Two sprites of one key, which only the control without the tie-break takes: the box sort runs without
        // the cache, and the cache keeps the frame it held.
        var tied = sprites
        tied[7].order = tied[1].order
        tied[0].grid?.i += 0.25
        let loose = try SpriteOrder.sorted(of: tied, projection: grid, tieBreak: false, cache: cache)
        #expect(loose == (try SpriteOrder.sorted(of: tied, projection: grid, tieBreak: false)))
        #expect(loose.resorted == 12)
        // Without the box sort nothing is tested and nothing kept.
        let keys = try SpriteOrder.sorted(of: tied, projection: grid, tieBreak: false, boxSort: false, cache: cache)
        #expect(keys.resorted == 0 && keys.pairTests == 0)
        var moved = sprites
        moved[0].grid?.i += 0.25
        let unsorted = try SpriteOrder.sorted(of: moved, projection: grid, boxSort: false, cache: cache)
        #expect(unsorted == (try SpriteOrder.sorted(of: moved, projection: grid, boxSort: false)))
        #expect(cache.keyed.count == 12)
        let after = try Self.check(sprites, on: grid, through: cache, after: &held)
        #expect(after.resorted == 0 && after.pairTests == 0)
    }

    // MARK: edge

    @Test func `E-SORT-9 the first frame, an empty frame, one box and no box`() throws {
        let grid = try CorpusProjection.diamond2to1.grid()
        let cache = BoxSort.Cache()
        var held: Held?
        #expect(cache.view == nil && cache.keyed.isEmpty && cache.edges.isEmpty && cache.order.isEmpty && cache.cycles.isEmpty)
        // No sprite, and no box: the box sort is not reached and the cache stays empty.
        #expect(try Self.check([], on: grid, through: cache, after: &held) == BoxSort.Result())
        let unboxed = [BoxSortTests.sprite(0, nil, Self.key(2, 0), grid: GridPoint(i: 1, j: 1)), BoxSortTests.sprite(1, nil, Self.key(1, 1))]
        #expect(try Self.check(unboxed, on: grid, through: cache, after: &held).order == [1, 0])
        #expect(cache.view == nil && held == nil)
        // One box: re-sorted, with nothing to test it against.
        let one = unboxed + [Self.mover(100, 100, id: 5, depth: 0)]
        let first = try Self.check(one, on: grid, through: cache, after: &held)
        #expect(first.resorted == 1 && first.pairTests == 0 && first.order == [2, 1, 0])
        #expect(cache.view == BoxSort.View(grid) && cache.keyed.count == 3 && cache.order == [2, 1, 0])
        // The frame without a box again leaves what the cache holds, and the boxed frame after it costs nothing.
        #expect(try Self.check(unboxed, on: grid, through: cache, after: &held).order == [1, 0])
        #expect(cache.keyed.count == 3)
        let again = try Self.check(one, on: grid, through: cache, after: &held)
        #expect(again.resorted == 0 && again.order == [2, 1, 0])
        // Two boxes over each other: one pair, one edge kept.
        let two = one + [Self.mover(110, 110, id: 6, depth: -1)]
        let pair = try Self.check(two, on: grid, through: cache, after: &held)
        #expect(pair.resorted == 1 && pair.pairTests == 1)
        #expect(cache.edges.count == 1 && cache.edges[0].from == 1 && cache.edges[0].to == 0)
    }

    @Test func `E-SORT-9 the same sprites in another order given are not re-sorted, and the order names the new indices`() throws {
        let grid = try CorpusProjection.diamond48x28.grid()
        let sprites = Self.scene(seed: 0xB0C5_0004)
        let cache = BoxSort.Cache()
        var held: Held?
        let first = try Self.check(sprites, on: grid, through: cache, after: &held)
        var random = SplitMix64(seed: 0x5AFF1E)
        for _ in 0..<20 {
            var shuffled = sprites
            shuffled.shuffle(using: &random)
            let result = try Self.check(shuffled, on: grid, through: cache, after: &held)
            #expect(result.resorted == 0 && result.pairTests == 0)
            #expect(BoxSortTests.ids(result.order, shuffled) == BoxSortTests.ids(first.order, sprites))
        }
        // One sprite fewer in front: every index moves by one, no box does.
        let fewer = Array(sprites.dropFirst())
        let result = try Self.check(fewer, on: grid, through: cache, after: &held)
        #expect(result.resorted == 0 && result.pairTests == 0)
        // Swapped at the ends only: the keyed list is as long and differs in two indices.
        var swapped = fewer
        swapped.swapAt(0, swapped.count - 1)
        let last = try Self.check(swapped, on: grid, through: cache, after: &held)
        #expect(last.resorted == 0 && BoxSortTests.ids(last.order, swapped) == BoxSortTests.ids(result.order, fewer))
    }

    @Test func `E-SORT-9 a box moved by the least step, resized, re-keyed, unboxed, rebanded or removed is re-tested and no other`() throws {
        let grid = try CorpusProjection.diamond48x28.grid()
        let sprites = Self.scene(seed: 0xB0C5_0005)
        let cache = BoxSort.Cache()
        var held: Held?
        try Self.check(sprites, on: grid, through: cache, after: &held)
        func once(_ name: String, resorted: Int = 1, _ edit: (inout [Sprite]) -> Void) throws {
            var edited = sprites
            edit(&edited)
            let result = try Self.check(edited, on: grid, through: cache, after: &held, name)
            #expect(result.resorted == resorted, "\(name)")
            // Back where it was: what was edited is re-sorted once more, and then nothing is.
            #expect(try Self.check(sprites, on: grid, through: cache, after: &held, name).resorted == (edited.count < sprites.count ? 1 : resorted), "\(name) back")
            #expect(try Self.check(sprites, on: grid, through: cache, after: &held, name).resorted == 0, "\(name) still")
        }
        // The least step a Double can take, along each axis, at the grid point and at each face of the box. A
        // face is where the box stands, the grid point plus the box's own number: the number that puts that sum
        // one step further is `least`, exact for these small whole coordinates.
        func least(_ at: Double, _ relative: Double, up: Bool = true) -> Double {
            (up ? (at + relative).nextUp : (at + relative).nextDown) - at
        }
        let (at, box) = (try #require(sprites[3].grid), try #require(sprites[3].box))
        #expect(at.i + least(at.i, box.max.i) == (at.i + box.max.i).nextUp && at.h + least(at.h, 0, up: false) == at.h.nextDown)
        try once("grid.i up") { $0[3].grid?.i = at.i.nextUp }
        try once("grid.j down") { $0[3].grid?.j = at.j.nextDown }
        try once("grid.h up") { $0[3].grid?.h = at.h.nextUp }
        try once("box.max.i") { $0[3].box?.max.i = least(at.i, box.max.i) }
        try once("box.max.j") { $0[3].box?.max.j = least(at.j, box.max.j) }
        try once("box.max.h") { $0[3].box?.max.h = least(at.h, box.max.h) }
        try once("box.min.i") { $0[3].box?.min.i = least(at.i, 0, up: false) }
        try once("box.min.j") { $0[3].box?.min.j = least(at.j, 0, up: false) }
        try once("box.min.h") { $0[3].box?.min.h = least(at.h, 0, up: false) }
        // The key changed and the box stands: found by its key, so re-sorted.
        try once("depth") { $0[3].order?.depth = 77 }
        try once("id") { $0[3].order?.id = 500 }
        try once("part") { $0[3].order?.part = 1 }
        try once("band") { $0[3].order?.band = 1 }
        // The box taken away: nothing to re-sort, and its edges are gone; given back it is re-sorted.
        var bare = sprites
        bare[3].box = nil
        #expect(try Self.check(bare, on: grid, through: cache, after: &held).resorted == 0)
        #expect(try Self.check(sprites, on: grid, through: cache, after: &held).resorted == 1)
        // Removed: the others stand; back again it alone is re-sorted (`once` checks the way back).
        try once("removed", resorted: 0) { $0.remove(at: 3) }
        try once("first removed", resorted: 0) { $0.removeFirst() }
        try once("last removed", resorted: 0) { $0.removeLast() }
        // The grid point and the box moved against each other: the box stands where it stood, and with a depth
        // of its own the key stands too.
        try once("same place", resorted: 0) {
            $0[3].grid?.i += 1
            $0[3].box?.min.i -= 1
            $0[3].box?.max.i -= 1
        }
        // Zero and minus zero are one place, in a box and in a key's depth.
        let plus = sprites + [Self.mover(300, 300, id: 60, depth: 0)]
        var minus = plus
        minus[12].grid?.h = -0.0
        minus[12].box?.min.h = -0.0
        minus[12].order?.depth = -0.0
        #expect(Self.extent(minus[12])?.min.z.sign == .minus && Self.extent(plus[12])?.min.z.sign == .plus)
        #expect(try Self.check(plus, on: grid, through: cache, after: &held).resorted == 1)
        #expect(try Self.check(minus, on: grid, through: cache, after: &held).resorted == 0)
    }

    @Test func `E-SORT-9 two moved boxes are tested against each other once`() throws {
        let grid = try CorpusProjection.diamond48x28.grid()
        let hut = BoxSortTests.sprite(0, Box.tiles(5, 5, 0, size: (2, 2), height: 2), Self.key(9, 1))
        let far = BoxSortTests.sprite(1, Box.tiles(15, 1, 0, size: (1, 1), height: 1), Self.key(8, 2))
        let cache = BoxSort.Cache()
        var held: Held?
        try Self.check([hut, far, Self.mover(450, 450, id: 3), Self.mover(460, 460, id: 4)], on: grid, through: cache, after: &held)
        // Both movers step, still over each other and the hut: mover-mover once, each against the hut once.
        let both = try Self.check([hut, far, Self.mover(455, 455, id: 3), Self.mover(465, 465, id: 4)], on: grid, through: cache, after: &held)
        #expect(both.resorted == 2 && both.pairTests == 3)
        // The same with the movers keyed either side of the hut, and in two bands: only a band's own pairs.
        for (low, high) in [(Float(-100), Float(100)), (100, -100)] {
            let around = [hut, far, Self.mover(455, 455, id: 3, depth: low), Self.mover(465, 465, id: 4, depth: high)]
            try Self.check(around, on: grid, through: cache, after: &held)
            var stepped = around
            stepped[2].grid?.i += 0.01
            stepped[3].grid?.j += 0.01
            #expect(try Self.check(stepped, on: grid, through: cache, after: &held).pairTests == 3)
            stepped[2].grid?.i += 0.01
            #expect(try Self.check(stepped, on: grid, through: cache, after: &held).pairTests == 2)
        }
        var banded = [hut, far, Self.mover(455, 455, id: 3), Self.mover(465, 465, id: 4)]
        banded[3].order?.band = 1
        banded[1].order?.band = 1
        try Self.check(banded, on: grid, through: cache, after: &held)
        banded[2].grid?.i += 0.01
        banded[3].grid?.i += 0.01
        let split = try Self.check(banded, on: grid, through: cache, after: &held)
        #expect(split.resorted == 2 && split.pairTests == 1)
    }

    @Test func `E-SORT-9 unkeyed and unboxed sprites ride through the cache`() throws {
        let grid = try CorpusProjection.diamond48x28.grid()
        var sprites = Self.scene(seed: 0xB0C5_0006)
        sprites.insert(OrderTests.sprite(100, nil), at: 0)
        sprites.insert(BoxSortTests.sprite(101, nil, Self.key(3, 101), grid: GridPoint(i: 2, j: 2)), at: 4)
        sprites.append(OrderTests.sprite(102, nil))
        let cache = BoxSort.Cache()
        var held: Held?
        let first = try Self.check(sprites, on: grid, through: cache, after: &held)
        #expect(first.order.prefix(2) == [0, 14])
        let second = try Self.check(sprites, on: grid, through: cache, after: &held)
        #expect(second.order == first.order && second.resorted == 0)
        // The unboxed sprite's key changes: no box is re-sorted and it takes its new place.
        var rekeyed = sprites
        rekeyed[4].order?.depth = -1000
        let third = try Self.check(rekeyed, on: grid, through: cache, after: &held)
        #expect(third.resorted == 0 && third.pairTests == 0 && third.order != first.order && third.order[2] == 4)
        // An unkeyed sprite more: the keyed ones are as they were but for their indices.
        let fourth = try Self.check([OrderTests.sprite(103, nil)] + rekeyed, on: grid, through: cache, after: &held)
        #expect(fourth.resorted == 0 && fourth.order.prefix(3) == [0, 1, 15] && fourth.order.dropFirst(3).elementsEqual(third.order.dropFirst(2).map { $0 + 1 }))
    }

    /// Regression (HE-132, found by the gate's Thread Sanitizer run): the kept edges were reserved by their own
    /// count and the new ones on top, a second allocation wherever the first left no room, which the system
    /// allocator's rounding hid for a mover that meets two boxes. A box that meets many leaves no room on any
    /// allocator.
    @Test func `E-SORT-9 a step allocates the same whether its box meets many boxes or none`() throws {
        let grid = try CorpusProjection.diamond48x28.grid()
        let crowd = BoxSortTests.crowd(movers: false)
        // Forty tiles square: over the town it covers most of it on screen, far out nothing. It floats above
        // every roof, so it intersects no box and closes no cycle, whose report would be allocations too.
        func giant(_ i: Double, _ j: Double) -> Sprite {
            var sprite = OrderTests.sprite(1000, Self.key(-100, 1000))
            sprite.grid = GridPoint(i: i, j: j, h: 10)
            sprite.box = SortBox(min: GridPoint(i: -20, j: -20, h: 0), max: GridPoint(i: 20, j: 20, h: 1))
            return sprite
        }
        func step(to i: Double, _ j: Double) throws -> (allocations: Int, pairTests: Int) {
            let cache = BoxSort.Cache()
            for start in [500.0, 501] { _ = try SpriteOrder.sorted(of: crowd + [giant(start, 500)], projection: grid, cache: cache) }
            let stepped = crowd + [giant(i, j)]
            var result = BoxSort.Result()
            let measured = try AllocationCounter.count { result = try SpriteOrder.sorted(of: stepped, projection: grid, cache: cache) }
            #expect(result.resorted == 1 && result.cycles.isEmpty)
            return (try #require(measured, "this runtime has no allocation hook"), result.pairTests)
        }
        let none = try step(to: 502, 500)
        let many = try step(to: 30, 30)
        #expect(none.pairTests == 0 && many.pairTests > 100, "\(none.pairTests) and \(many.pairTests) pair tests")
        #expect(many.allocations == none.allocations, "\(many.allocations) meeting \(many.pairTests) boxes, \(none.allocations) meeting none")
    }

    /// What `Cache.holds` is for. A frame the cache holds would sort to the same order, pair tests and re-sorted
    /// boxes by the merge as well (every box stands, none is tested), so only the cost says that the kept order
    /// was taken: the rectangles, the merge, the graph and the topological pass are not built. A `holds` that
    /// never answers yes passes every other test of this file.
    @Test func `E-SORT-9 the same frame again takes the kept order and allocates less than a step`() throws {
        let grid = try CorpusProjection.diamond48x28.grid()
        let crowd = BoxSortTests.crowd(movers: false)
        let here = crowd + [Self.mover(2000, 3000, id: 1000)]
        let there = crowd + [Self.mover(2025, 3000, id: 1000)]
        let cache = BoxSort.Cache()
        for sprites in [here, there, here] { _ = try SpriteOrder.sorted(of: sprites, projection: grid, cache: cache) }
        var still = BoxSort.Result()
        let again = try #require(
            try AllocationCounter.count { still = try SpriteOrder.sorted(of: here, projection: grid, cache: cache) },
            "this runtime has no allocation hook")
        var step = BoxSort.Result()
        let stepped = try #require(
            try AllocationCounter.count { step = try SpriteOrder.sorted(of: there, projection: grid, cache: cache) },
            "this runtime has no allocation hook")
        #expect(still.resorted == 0 && still.pairTests == 0 && step.resorted == 1)
        #expect(still.order == (try SpriteOrder.sorted(of: here, projection: grid).order))
        // The step builds at least the rectangles, the merge's two arrays, the flags, the bands, the edges, the
        // in-degrees and the drawn flags, which the kept frame does not.
        #expect(again + 5 <= stepped, "\(again) for the frame again, \(stepped) for a step")
    }

    // MARK: PERF

    @Test func `E-SORT-9 Perf the cached sort of 300 boxes and one mover`() throws {
        let grid = try CorpusProjection.diamond48x28.grid()
        let here = Self.town(moverAt: 2000, 3000)
        let there = Self.town(moverAt: 2025, 3000)
        let cache = BoxSort.Cache()
        let full = try SpriteOrder.sorted(of: here, projection: grid, cache: cache)
        let still = try SpriteOrder.sorted(of: here, projection: grid, cache: cache)
        let step = try SpriteOrder.sorted(of: there, projection: grid, cache: cache)
        #expect(full.resorted == 301 && still.resorted == 0 && still.pairTests == 0 && step.resorted == 1)
        #expect(step.pairTests > 0 && step.pairTests < 30)
        #expect(step.order == (try SpriteOrder.sorted(of: there, projection: grid).order))
        // A step through the cache allocates per frame and never per box: among 300 boxes what it does among 100.
        func allocations(_ boxes: Int) throws -> Int {
            let crowd = Array(BoxSortTests.crowd(movers: false).prefix(boxes))
            let cache = BoxSort.Cache()
            for i in [2000, 2025, 2050] { _ = try SpriteOrder.sorted(of: crowd + [Self.mover(i, 3000, id: 1000)], projection: grid, cache: cache) }
            let stepped = crowd + [Self.mover(2075, 3000, id: 1000)]
            var resorted = 0
            let measured = try AllocationCounter.count { resorted = try SpriteOrder.sorted(of: stepped, projection: grid, cache: cache).resorted }
            #expect(resorted == 1)
            return try #require(measured, "this runtime has no allocation hook")
        }
        let (few, many) = (try allocations(100), try allocations(300))
        #expect(many == few, "\(many) for a step among 300 boxes, \(few) among 100")
        // The time of one step: the mover there and back, the least of twenty rounds, so that a pause of the
        // machine is not the sort's cost.
        let clock = ContinuousClock()  // lint:allow clock - a PERF time probe: printed for the perf step, never asserted
        var time = Double.infinity
        for _ in 0..<20 {
            let start = clock.now
            _ = try SpriteOrder.sorted(of: here, projection: grid, cache: cache)
            _ = try SpriteOrder.sorted(of: there, projection: grid, cache: cache)
            let elapsed = clock.now - start
            time = min(time, (Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15) / 2)
        }
        print("PERF sort.cached_pair_tests_300_boxes_still \(still.pairTests) pairs count")
        print("PERF sort.cached_pair_tests_300_boxes_one_mover \(step.pairTests) pairs count")
        print("PERF sort.cached_resorted_300_boxes_one_mover \(step.resorted) boxes count")
        print("PERF sort.cached_allocations_300_boxes \(many - few) allocations count")
        print("PERF sort.time_300_boxes_one_mover_cached \(time) ms time")
    }
}
