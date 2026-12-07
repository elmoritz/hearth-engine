/// The box sort of D14 (E-SORT-3, -6, -7, -8, -10, -12): within a band, a sprite with a sort box is drawn after every
/// boxed sprite its box is in front of, and the key orders everything else. Pure: plain values in, an order
/// out; no clock, no GPU. The one state across frames is the caller's `Cache` (E-SORT-9), which changes what a
/// sort costs and not what it returns.
///
/// `SpriteOrder.sorted` hands it the keyed sprites sorted by the key, so a sprite's place in that list (its
/// rank) is its key, and bands are runs of it. Per band:
///
/// 1. **Broad phase.** A pair of boxes is tested only when their screen rectangles overlap with area (touching
///    is not overlapping): the bounds of each box's eight corners under the frame's projection, never its
///    camera, so a zoom or a pan cannot reorder. Each such pair is one of `Result.pairTests`.
/// 2. **The relation** (`judge(_:_:view:)`), the one place "behind" is decided. A related pair is an
///    occlusion when its boxes are apart, and the rule's choice when they stand in each other.
/// 3. **Topological order** (Kahn's algorithm): at every step the smallest rank whose predecessors are all
///    drawn, so the order depends on the boxes and the keys and never on the order given (E-SORT-6), and a
///    band without a relation is in key order (E-SORT-1).
/// 4. **Rings** (E-SORT-8, E-SORT-12): when no sprite is free, the strongly connected components are found
///    twice, of the relation and of its occlusions alone. Every component of two or more sprites of the
///    second kind is a cycle of occlusions and is reported as a `SortCycle`; a ring that needs two boxes
///    standing in each other to close is not. The smallest rank left is drawn next whose undrawn
///    predecessors are all in its own component and each either stands in it or shares a cycle of occlusions
///    with it; its edges from those are ignored. So only edges inside a component are broken, an occlusion
///    only inside a cycle of occlusions, the choice is the keys', and every step draws a sprite.
///
/// Layers, glows and turned parts of a sprite are walked with it after its place is fixed: only sprites are
/// nodes, so they ride with their parent and add no pair test (E-SORT-7).
enum BoxSort {
    /// What the sort found: the draw order as indices into the frame's sprites, the cycles it broke and how
    /// many pairs it related.
    struct Result: Equatable {
        var order: [Int] = []
        /// The cycles of occlusions (E-SORT-8; a ring through boxes standing in each other is none, E-SORT-12),
        /// ordered by band, then by ids.
        var cycles: [SortCycle] = []
        /// The pairs of boxes whose screen rectangles overlap, each of which the relation was asked about in
        /// this frame: every such pair without a cache, with one only the pairs a re-sorted box is in.
        var pairTests = 0
        /// The boxes whose pairs were tested in this frame (E-SORT-9): every boxed sprite without a cache, with
        /// one only those that do not stand where the cache holds them.
        var resorted = 0
    }

    /// What the sort keeps of the frame it last ordered (E-SORT-9), so that the next frame asks the relation
    /// only about boxes that moved. It changes what a sort costs and never what it returns: an edge, and
    /// whether it is an occlusion, is a function of two boxes (where they stand and the size each was given)
    /// and of the view, and it is kept only while all three are equal, so a cache of any earlier frame, drawn or refused, gives the order and the cycles of the sort without one.
    ///
    /// A sprite is found again by its whole key. A key is unique in a frame (`SpriteFault.duplicateOrder`) and
    /// both frames' keyed sprites are in key order, so one merge finds every pair of entries, with no table and
    /// no hash. A boxed sprite whose key changed is re-sorted like one that moved.
    final class Cache {
        /// The view the kept frame was ordered under; `nil` until a frame was.
        private(set) var view: View?
        /// The kept frame's keyed sprites in key order: a sprite's place here is its rank.
        private(set) var keyed: [SpriteOrder.Keyed] = []
        /// The relation between the kept frame's boxes, by rank.
        private(set) var edges: [Edge] = []
        /// The kept frame's keyed sprites in draw order, as indices into its sprites.
        private(set) var order: [Int] = []
        private(set) var cycles: [SortCycle] = []

        init() {}

        /// Whether the kept frame is this one: the same view and, rank by rank, the same key, index and box.
        func holds(_ keyed: [SpriteOrder.Keyed], view: View) -> Bool {
            guard self.view == view, self.keyed.count == keyed.count else { return false }
            for (kept, sprite) in zip(self.keyed, keyed) {
                guard kept.key == sprite.key, kept.index == sprite.index, kept.box == sprite.box else { return false }
            }
            return true
        }

        /// Sorts the boxed sprites of `keyed` into those that stand as kept and those to sort again. `moved`
        /// gets the ranks of the second kind, ascending. Returns, for every kept sprite, the rank it has in
        /// `keyed` where its box stands as kept and -1 otherwise, which is what `carry` maps the kept edges
        /// by; `nil`, and nothing moved, for a frame kept under another view or for none: every box is then
        /// sorted again.
        func standing(_ keyed: [SpriteOrder.Keyed], view: View, moved: inout [Int]) -> [Int]? {
            guard self.view == view else { return nil }
            // Reserved whole, so a frame with a cache allocates per frame as one without does, never per box.
            moved.reserveCapacity(keyed.count)
            var now = [Int](repeating: -1, count: self.keyed.count)
            var old = 0
            for (rank, sprite) in keyed.enumerated() {
                guard let box = sprite.box else { continue }
                // Both lists ascend by the key, and a key is in each at most once.
                while old < self.keyed.count, self.keyed[old].key < sprite.key { old += 1 }
                if old < self.keyed.count, self.keyed[old].key == sprite.key, self.keyed[old].box == box {
                    now[old] = rank
                } else {
                    moved.append(rank)
                }
            }
            return now
        }

        /// Appends to `edges` the kept edges between two boxes that stand, by the ranks `now` (of `standing`)
        /// gives them. At most as many as the cache holds: the caller reserves that many and the new ones at once.
        func carry(_ now: [Int], into edges: inout [Edge]) {
            for edge in self.edges {
                let (from, to) = (now[edge.from], now[edge.to])
                if from >= 0, to >= 0 { edges.append((from, to, edge.apart)) }
            }
        }

        /// Keeps a sorted frame: its view, its keyed sprites, the edges between them and what the sort found.
        func keep(_ keyed: [SpriteOrder.Keyed], view: View, edges: [Edge], order: [Int], cycles: [SortCycle]) {
            self.view = view
            self.keyed = keyed
            self.edges = edges
            self.order = order
            self.cycles = cycles
        }
    }

    /// One related pair, by rank: `from` is drawn before `to`. `apart` as `judge` gives it: the two boxes are
    /// separated and the edge is an occlusion; otherwise they stand in each other.
    typealias Edge = (from: Int, to: Int, apart: Bool)

    /// Where the first box of a pair is drawn against the second.
    enum Relation: Hashable {
        /// Drawn before it: the second box hides it where they overlap.
        case behind
        /// Drawn after it.
        case inFront
        /// Unrelated: the key decides.
        case none
    }

    /// A box where it stands: absolute grid coordinates (`i`, `j`, `h` as the vector's three lanes).
    struct Extent: Equatable {
        var min: SIMD3<Double>
        var max: SIMD3<Double>
        /// The box's size as it was given, before it was moved to where it stands: two sprites that carry one
        /// `SortBox` have one size to the last bit wherever they stand, which `max - min` of two places is not.
        /// It is what "boxes of one size" means in the relation (E-SORT-12).
        var size: SIMD3<Double>

        init(min: SIMD3<Double>, max: SIMD3<Double>) {
            self.min = min
            self.max = max
            size = max - min
        }

        /// `box` moved to the grid point it is relative to.
        init(_ box: SortBox, at point: GridPoint) {
            let at = SIMD3(point.i, point.j, point.h)
            let (low, high) = (SIMD3(box.min.i, box.min.j, box.min.h), SIMD3(box.max.i, box.max.j, box.max.h))
            min = at + low
            max = at + high
            size = high - low
        }

        var centre: SIMD3<Double> { (min + max) / 2 }

        /// The least and greatest value of the linear functional `f` over the box.
        func interval(along f: SIMD3<Double>) -> (low: Double, high: Double) {
            let a = f * min
            let b = f * max
            return (pointwiseMin(a, b).sum(), pointwiseMax(a, b).sum())
        }
    }

    /// The numbers of a projection the sort reads, each a linear functional of a grid point (`i`, `j`, `h`).
    struct View: Equatable {
        /// The view direction, toward the viewer: `(-a, -b, 1)` for `k = a*i + b*j`, the direction
        /// `GridProjection.depth(of:)` measures along. The depth of a point is its dot product with this.
        var direction: SIMD3<Double>
        /// Screen x and y without the projection's origin, which moves every box alike.
        var x: SIMD3<Double>
        var y: SIMD3<Double>
        /// The screen normal of each axis whose image is not a point: the separating axes of two silhouettes.
        var normals: [SIMD3<Double>]

        init(_ projection: GridProjection) {
            let (i, j, k) = (projection.i, projection.j, projection.k)
            x = SIMD3(i.x, j.x, k.x)
            y = SIMD3(i.y, j.y, k.y)
            let (a, b) = projection.heightInPlane
            direction = SIMD3(-a, -b, 1)
            normals = []
            for axis in [i, j, k] where axis.x != 0 || axis.y != 0 {
                // The functional `(-axis.y, axis.x) . screen point`, constant along the axis's own image.
                normals.append(y * axis.x - x * axis.y)
            }
        }
    }

    /// Where box `a` is drawn against box `b` (D14). Antisymmetric: `relation(b, a)` is the mirror of it.
    ///
    /// - **No shared area on screen, no relation.** A box's silhouette under a parallel projection is the
    ///   zonotope of its three edges' images, so two silhouettes overlap with area exactly when their
    ///   intervals overlap strictly along the screen normal of every edge (`View.normals`).
    /// - **Separated boxes.** On an axis, `a` lies before `b` when `a.max <= b.min` and not `b.max <= a.min`
    ///   (two flat boxes in one plane are not separated by it). The first axis with a view component that
    ///   separates them decides: `a` is behind when the view direction points from `a` to `b` along it. For
    ///   disjoint convex boxes whose silhouettes overlap every such axis agrees, and an axis seen edge-on cannot
    ///   separate overlapping silhouettes: this is the true occlusion. Touching counts as separated, so a box
    ///   stacked on another is in front of it and a flat road under a box behind it; and `<=` is taken with the
    ///   rounding of the sums that placed the boxes (`touching`), so boxes that touch in decimal coordinates
    ///   are separated as those that touch in whole tiles are.
    /// - **Intersecting boxes of two sizes** (E-SORT-10: a mover standing on a stair box is inside its bounds).
    ///   Per axis with a view component, `a` comes first along it when its centre lies strictly below `b`'s
    ///   range or `b`'s centre strictly above `a`'s; when every axis that so decides agrees, it decides.
    ///   Otherwise, or when none decides, the box whose centre is deeper along the view is in front, and equal
    ///   centres are unrelated. The limit: where the axes disagree (a box lower than the centre of the box it
    ///   stands in, at that box's edge) the centres decide and may draw it behind.
    /// - **Intersecting boxes of one size** (E-SORT-12: movers walking through each other; `Extent.size`,
    ///   equal as numbers). The depth of the centres alone, equal centres unrelated: one order of all such
    ///   boxes, where the axes order three of them in a ring.
    static func relation(_ a: Extent, _ b: Extent, view: View) -> Relation {
        judge(a, b, view: view).relation
    }

    /// How far past the start of a box another may end and still touch it, as a part of the largest coordinate
    /// the two have on that axis: four units in the last place of 1. A box stands at the sum of its grid point
    /// and its corner (`Extent.init(_:at:)`), and two boxes that touch as the consumer wrote them need not
    /// touch after the sums: 0.4 wide at 1.28 ends at 1.6800000000000002, past a box at 1.68. Each end is off
    /// by at most half a unit in the last place for each of its two terms and for the sum, and for a box that
    /// holds its grid point no term is more than twice the largest coordinate: four units between two ends.
    /// Nothing a consumer places is that small (at 10,000 tiles it is a hundred-billionth of a tile), and two
    /// flat boxes within it of each other lie in one plane.
    static let touching = 4 * Double.ulpOfOne

    /// `relation(_:_:view:)` and which of its rules gave it: `apart` when the two boxes are separated on an
    /// axis, so the relation is the occlusion of one by the other, and not when they stand in each other,
    /// where it is the rule's choice (E-SORT-12). A pure function of the two boxes and the view, which is
    /// what lets the cache keep an edge (E-SORT-9).
    static func judge(_ a: Extent, _ b: Extent, view: View) -> (relation: Relation, apart: Bool) {
        for normal in view.normals {
            let (aLow, aHigh) = a.interval(along: normal)
            let (bLow, bHigh) = b.interval(along: normal)
            guard aHigh > bLow, bHigh > aLow else { return (.none, false) }
        }
        let toward = view.direction
        for axis in 0..<3 where toward[axis] != 0 {
            let (aMin, aMax, bMin, bMax) = (a.min[axis], a.max[axis], b.min[axis], b.max[axis])
            let reach = touching * Swift.max(Swift.max(abs(aMin), abs(aMax)), Swift.max(abs(bMin), abs(bMax)))
            let aFirst = aMax - bMin <= reach
            let bFirst = bMax - aMin <= reach
            guard aFirst != bFirst else { continue }
            return (aFirst == (toward[axis] > 0) ? .behind : .inFront, true)
        }
        let (ca, cb) = (a.centre, b.centre)
        var decided: Relation?
        var split = false
        // Boxes of one size take no axis: the depth of their centres alone is one order of them all.
        for axis in 0..<3 where toward[axis] != 0 && a.size != b.size {
            let aFirst = ca[axis] < b.min[axis] || cb[axis] > a.max[axis]
            let bFirst = cb[axis] < a.min[axis] || ca[axis] > b.max[axis]
            guard aFirst != bFirst else { continue }
            let says: Relation = aFirst == (toward[axis] > 0) ? .behind : .inFront
            if let decided, decided != says { split = true }
            decided = says
        }
        if let decided, !split { return (decided, false) }
        let (da, db) = ((toward * ca).sum(), (toward * cb).sum())
        return (da < db ? .behind : da > db ? .inFront : .none, false)
    }

    /// A box's screen rectangle: x and y intervals of its corners, without the projection's origin.
    struct Rect {
        var minX = 0.0, maxX = 0.0, minY = 0.0, maxY = 0.0

        init() {}

        init(_ box: Extent, _ view: View) {
            (minX, maxX) = box.interval(along: view.x)
            (minY, maxY) = box.interval(along: view.y)
        }

        /// Whether the two share area: rectangles that only touch do not.
        func overlaps(_ other: Rect) -> Bool {
            maxX > other.minX && other.maxX > minX && maxY > other.minY && other.maxY > minY
        }
    }

    /// Appends the draw order of `keyed`, sorted by the key, to `result.order` and fills its cycles and pair
    /// tests. Every array is per frame, sized from the count of keyed sprites or of related pairs, never per pair.
    ///
    /// With a `cache` (E-SORT-9) the frame it holds is asked first. The same frame again is its kept order and
    /// cycles, with no pair test. Otherwise the boxes that stand as kept bring the edges between them, and only
    /// the others (`Result.resorted`) are tested: each against every box of its band, a pair of two of them
    /// once. The topological pass runs over kept and new edges alike, and the frame is then the one kept.
    static func order(_ keyed: [SpriteOrder.Keyed], view: View, cache: Cache? = nil, into result: inout Result) {
        let count = keyed.count
        if let cache, cache.holds(keyed, view: view) {
            result.order.append(contentsOf: cache.order)
            result.cycles = cache.cycles
            return
        }
        // What `result.order` holds on entry is not the box sort's: the sprites without a key.
        let unkeyed = result.order.count
        var rects = [Rect](repeating: Rect(), count: count)
        var boxes = 0
        for (rank, sprite) in keyed.enumerated() {
            if let box = sprite.box {
                rects[rank] = Rect(box, view)
                boxes += 1
            }
        }
        // The boxes to test, ascending by rank, and where the kept ones stand now: all and none without a cache
        // that holds a frame of this view.
        var moved = [Int]()
        let standing = cache?.standing(keyed, view: view, moved: &moved)
        let all = standing == nil
        var fresh = [Bool](repeating: all, count: count)
        for rank in moved { fresh[rank] = true }
        result.resorted = all ? boxes : moved.count
        // The bands: runs of one band in the sorted list.
        var bands = [Range<Int>]()
        var start = 0
        for rank in stride(from: 1, through: count, by: 1) where rank == count || keyed[rank].key.band != keyed[start].key.band {
            bands.append(start..<rank)
            start = rank
        }
        // Two passes over the pairs: the first counts the overlaps, so the edges are reserved once. One pass would
        // grow the edges geometrically, a number of allocations that rises with the boxes (E-SORT-3 holds the
        // plan's allocations flat from 100 to 300 boxed sprites: 27 against 23 with one pass). The second pass
        // repeats only the rectangle tests, four comparisons a pair; the relation runs once per overlap.
        // A box to test meets every box after it in its band; a box that stands meets only the boxes to test
        // after it, so a pair of two that stand is never visited and a frame with few movers costs their count
        // times the band, not the band squared.
        func eachOverlap(_ body: (Int, Extent, Int, Extent) -> Void) {
            // The first of `moved` after `first`.
            var after = 0
            for band in bands {
                for first in band {
                    while after < moved.count, moved[after] <= first { after += 1 }
                    guard let a = keyed[first].box else { continue }
                    if fresh[first] {
                        for second in (first + 1)..<band.upperBound {
                            guard let b = keyed[second].box, rects[first].overlaps(rects[second]) else { continue }
                            body(first, a, second, b)
                        }
                    } else {
                        var next = after
                        while next < moved.count, moved[next] < band.upperBound {
                            let second = moved[next]
                            next += 1
                            if let b = keyed[second].box, rects[first].overlaps(rects[second]) { body(first, a, second, b) }
                        }
                    }
                }
            }
        }
        var pairs = 0
        eachOverlap { _, _, _, _ in pairs += 1 }
        result.pairTests = pairs
        // The edges kept between boxes that stand, then the new ones, in one array reserved once for both: the
        // kept ones by their count in the cache, which is at least the count carried. Reserved in two steps
        // the array was allocated twice wherever the first left no room for the second.
        var edges = [Edge]()
        if let cache, let standing {
            edges.reserveCapacity(cache.edges.count + pairs)
            cache.carry(standing, into: &edges)
        } else {
            edges.reserveCapacity(pairs)
        }
        eachOverlap { first, a, second, b in
            let (relation, apart) = judge(a, b, view: view)
            switch relation {
            case .behind: edges.append((first, second, apart))
            case .inFront: edges.append((second, first, apart))
            case .none: break
            }
        }
        let graph = Graph(count: count, edges: edges)
        var indegree = [Int](repeating: 0, count: count)
        for edge in edges { indegree[edge.to] += 1 }
        var drawn = [Bool](repeating: false, count: count)
        var heap = RankHeap(capacity: count)
        // Found at the first stall, for the whole graph (a component never spans two bands): the strongly
        // connected components of the relation, those of its occlusions alone (the edges between boxes that
        // are apart), and per rank the undrawn predecessors that stay before it whatever is broken (`owed`).
        var component = [Int]()
        var occlusion = [Int]()
        var owed = [Int]()
        // An edge that is never broken: it leaves its component, or it is an occlusion that is in no cycle of
        // occlusions. What may give way is an edge between two boxes standing in each other, inside a
        // component, and an occlusion inside a cycle of occlusions.
        func holds(_ from: Int, _ to: Int, _ apart: Bool) -> Bool {
            component[from] != component[to] || (apart && occlusion[from] != occlusion[to])
        }
        for band in bands {
            for rank in band where indegree[rank] == 0 { heap.push(rank) }
            var left = band.count
            while left > 0 {
                if heap.isEmpty {
                    if component.isEmpty {
                        component = graph.components()
                        occlusion = graph.components(ofOcclusions: true)
                        owed = [Int](repeating: 0, count: count)
                        for edge in edges where !drawn[edge.from] && holds(edge.from, edge.to, edge.apart) {
                            owed[edge.to] += 1
                        }
                        // What is reported is a cycle of occlusions (E-SORT-8), never a ring that needs two
                        // boxes standing in each other to close (E-SORT-12).
                        result.cycles = cycles(of: occlusion, keyed)
                    }
                    // The least rank left that owes nothing: every undrawn predecessor of it is in its own
                    // component and either stands in it or shares a cycle of occlusions with it.
                    for rank in band where !drawn[rank] && owed[rank] == 0 {
                        heap.push(rank)
                        break
                    }
                }
                guard let rank = heap.pop() else { break }  // cov:allow - a stall always finds a source
                drawn[rank] = true
                left -= 1
                result.order.append(keyed[rank].index)
                for (next, apart) in graph.successors(of: rank) {
                    indegree[next] -= 1
                    if !component.isEmpty, holds(rank, next, apart) { owed[next] -= 1 }
                    if indegree[next] == 0, !drawn[next] { heap.push(next) }
                }
            }
        }
        cache?.keep(keyed, view: view, edges: edges, order: Array(result.order[unkeyed...]), cycles: result.cycles)
    }

    /// Every component of two or more sprites as a `SortCycle`, by band and then ids.
    static func cycles(of component: [Int], _ keyed: [SpriteOrder.Keyed]) -> [SortCycle] {
        var members = [Int: [Int]]()
        for (rank, id) in component.enumerated() { members[id, default: []].append(rank) }
        var found = [SortCycle]()
        for ranks in members.values where ranks.count > 1 {
            let ids = Set(ranks.map { keyed[$0].key.id }).sorted()
            found.append(SortCycle(band: keyed[ranks[0]].key.band, ids: ids))
        }
        return found.sorted { $0.band != $1.band ? $0.band < $1.band : $0.ids.lexicographicallyPrecedes($1.ids) }
    }

    /// The relation as a directed graph over ranks: each node's successors in one array.
    struct Graph {
        let offsets: [Int]
        /// Each edge's end and whether its two boxes are apart (`Edge.apart`).
        let targets: [(node: Int, apart: Bool)]

        init(count: Int, edges: [Edge]) {
            var offsets = [Int](repeating: 0, count: count + 1)
            for edge in edges { offsets[edge.from + 1] += 1 }
            for node in 0..<count { offsets[node + 1] += offsets[node] }
            var cursor = offsets
            var targets = [(node: Int, apart: Bool)](repeating: (0, false), count: edges.count)
            for edge in edges {
                targets[cursor[edge.from]] = (edge.to, edge.apart)
                cursor[edge.from] += 1
            }
            self.offsets = offsets
            self.targets = targets
        }

        func successors(of node: Int) -> ArraySlice<(node: Int, apart: Bool)> {
            targets[offsets[node]..<offsets[node + 1]]
        }

        /// The strongly connected component of every node, numbered from 0: Tarjan's algorithm with an explicit
        /// stack, so a long chain of boxes cannot exhaust the thread's stack. With `ofOcclusions` the components
        /// of the graph without the edges between boxes standing in each other: those edges are passed over.
        func components(ofOcclusions: Bool = false) -> [Int] {
            let count = offsets.count - 1
            var index = [Int](repeating: -1, count: count)
            var low = [Int](repeating: 0, count: count)
            var onStack = [Bool](repeating: false, count: count)
            var stack = [Int]()
            var component = [Int](repeating: -1, count: count)
            var calls = [(node: Int, edge: Int)]()
            var next = 0
            var found = 0
            func visit(_ node: Int) {
                index[node] = next
                low[node] = next
                next += 1
                stack.append(node)
                onStack[node] = true
                calls.append((node, offsets[node]))
            }
            for root in 0..<count where index[root] < 0 {
                visit(root)
                while let (node, edge) = calls.last {
                    if edge < offsets[node + 1] {
                        calls[calls.count - 1].edge += 1
                        let (target, apart) = targets[edge]
                        if ofOcclusions && !apart {
                            continue
                        } else if index[target] < 0 {
                            visit(target)
                        } else if onStack[target] {
                            low[node] = Swift.min(low[node], index[target])
                        }
                        continue
                    }
                    calls.removeLast()
                    if let parent = calls.last?.node { low[parent] = Swift.min(low[parent], low[node]) }
                    guard low[node] == index[node] else { continue }
                    while let member = stack.popLast() {
                        onStack[member] = false
                        component[member] = found
                        if member == node { break }
                    }
                    found += 1
                }
            }
            return component
        }
    }

    /// A binary min-heap of ranks: the smallest key first.
    struct RankHeap {
        private var items: [Int]

        init(capacity: Int) {
            items = []
            items.reserveCapacity(capacity)
        }

        var isEmpty: Bool { items.isEmpty }

        mutating func push(_ rank: Int) {
            items.append(rank)
            var child = items.count - 1
            while child > 0 {
                let parent = (child - 1) / 2
                guard items[child] < items[parent] else { return }
                items.swapAt(child, parent)
                child = parent
            }
        }

        mutating func pop() -> Int? {
            guard let last = items.popLast() else { return nil }  // cov:allow - the sort pops only after a push: a stall always finds a source
            guard !items.isEmpty else { return last }
            let top = items[0]
            items[0] = last
            var parent = 0
            while true {
                var smallest = parent
                let left = 2 * parent + 1
                if left < items.count, items[left] < items[smallest] { smallest = left }
                if left + 1 < items.count, items[left + 1] < items[smallest] { smallest = left + 1 }
                guard smallest != parent else { return top }
                items.swapAt(parent, smallest)
                parent = smallest
            }
        }
    }
}
