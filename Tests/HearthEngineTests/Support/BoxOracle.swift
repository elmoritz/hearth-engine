import HearthHarness

@testable import HearthEngine

/// The judge of the box sort (E-SORT-3, -8, -10): which of two boxes is in front, found by brute force and by
/// nothing the engine computes. Boxes are in hundredths of a tile, so every corner of every box the tests use is
/// an integer point of the screen under the projections' integer vectors, and whether two silhouettes share area
/// is decided exactly. Where they do, a ray along the view direction through a point of the shared area is
/// solved against both boxes; the box it meets nearer the viewer is in front.
enum BoxOracle {
    /// Hundredths of a tile: the unit of every coordinate here.
    static let scale = 100

    /// A projection as three integer screen vectors: one tile along `i`, along `j`, one unit of height.
    struct Projection: CustomStringConvertible {
        let name: String
        let i: (x: Int, y: Int)
        let j: (x: Int, y: Int)
        let k: (x: Int, y: Int)

        init(name: String, i: (x: Int, y: Int), j: (x: Int, y: Int), k: (x: Int, y: Int)) {
            self.name = name
            self.i = i
            self.j = j
            self.k = k
        }

        init(_ corpus: CorpusProjection) {
            self.init(name: corpus.rawValue, i: corpus.axisI, j: corpus.axisJ, k: corpus.axisK)
        }

        var description: String { name }

        /// The engine's value of the same three vectors.
        func engine(origin: WorldPoint = .zero) throws -> GridProjection {
            try GridProjection(
                i: WorldVector(x: Double(i.x), y: Double(i.y)), j: WorldVector(x: Double(j.x), y: Double(j.y)),
                k: WorldVector(x: Double(k.x), y: Double(k.y)), origin: origin)
        }

        /// Where grid point (`a`, `b`, `c`), in hundredths, lies on screen, in hundredths of a pixel.
        func screen(_ a: Int, _ b: Int, _ c: Int) -> (x: Int, y: Int) {
            (a * i.x + b * j.x + c * k.x, a * i.y + b * j.y + c * k.y)
        }

        /// The three test projections.
        static let corpus = CorpusProjection.allCases.map { Projection($0) }
        /// A 2:1 diamond whose height step is a quarter tile: the view weighs height half as much as on the test
        /// projections (E-SORT-10).
        static let quarterStep = Projection(name: "diamond64x32-step8", i: (32, 16), j: (-32, 16), k: (0, -8))
        /// A diamond whose axes run up the screen, away from the viewer: the view direction's `i` and `j` are
        /// negative, so the greater `i` is the farther.
        static let receding = Projection(name: "receding", i: (-24, -14), j: (24, -14), k: (0, -14))
        /// A diamond whose height leans to the right: `k` has an x component, so both numbers of the view
        /// direction come from all three vectors.
        static let leaning = Projection(name: "leaning", i: (24, 14), j: (-24, 14), k: (6, -14))
        /// A flat view: height moves nothing on screen.
        static let flat = Projection(name: "flat", i: (32, 0), j: (0, 32), k: (0, 0))
    }

    /// A box in hundredths of a tile: `min` to `max` along `i`, `j` and `h`.
    struct Box: Equatable, CustomStringConvertible {
        var min: [Int]
        var max: [Int]

        /// A box in whole tiles: its ground corner, its footprint and its height.
        static func tiles(_ i: Int, _ j: Int, _ h: Int, size: (i: Int, j: Int), height: Int) -> Box {
            Box(min: [i * scale, j * scale, h * scale], max: [(i + size.i) * scale, (j + size.j) * scale, (h + height) * scale])
        }

        var description: String { "\(min)..\(max)" }

        /// The engine's box of this one with its grid point at its ground corner.
        var grid: GridPoint { GridPoint(i: Double(min[0]) / Double(scale), j: Double(min[1]) / Double(scale), h: Double(min[2]) / Double(scale)) }
        var sortBox: SortBox {
            SortBox(
                footprintI: Double(max[0] - min[0]) / Double(scale), footprintJ: Double(max[1] - min[1]) / Double(scale),
                height: Double(max[2] - min[2]) / Double(scale))
        }

        /// The eight corners on screen.
        func corners(_ projection: Projection) -> [(x: Int, y: Int)] {
            (0..<8).map { corner in
                projection.screen(
                    corner & 1 == 0 ? min[0] : max[0], corner & 2 == 0 ? min[1] : max[1], corner & 4 == 0 ? min[2] : max[2])
            }
        }

        /// Whether the two boxes share volume or a face of two flat boxes in one plane: on no axis are they
        /// apart, where touching is apart unless both are flat in that one plane.
        func intersects(_ other: Box) -> Bool {
            (0..<3).allSatisfy { axis in
                let apart = max[axis] <= other.min[axis] || other.max[axis] <= min[axis]
                let coplanar = max[axis] <= other.min[axis] && other.max[axis] <= min[axis]
                return !apart || coplanar
            }
        }
    }

    /// Which of two boxes is in front.
    enum Verdict: Equatable {
        case firstInFront
        case secondInFront
        /// Their silhouettes share no area.
        case apart
        /// The ray met both at one place: two boxes that intersect, which the brute force does not judge.
        case undecided
    }

    /// The convex hull of points, counter-clockwise in screen coordinates (y down), without collinear points.
    static func hull(_ points: [(x: Int, y: Int)]) -> [(x: Int, y: Int)] {
        let sorted = points.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        func cross(_ o: (x: Int, y: Int), _ a: (x: Int, y: Int), _ b: (x: Int, y: Int)) -> Int {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        var lower = [(x: Int, y: Int)]()
        for point in sorted {
            while lower.count >= 2, cross(lower[lower.count - 2], lower[lower.count - 1], point) <= 0 { lower.removeLast() }
            lower.append(point)
        }
        var upper = [(x: Int, y: Int)]()
        for point in sorted.reversed() {
            while upper.count >= 2, cross(upper[upper.count - 2], upper[upper.count - 1], point) <= 0 { upper.removeLast() }
            upper.append(point)
        }
        return Array(lower.dropLast() + upper.dropLast())
    }

    /// Whether two convex polygons share area: no edge of either separates them, touching counting as
    /// separated. Exact in integers. A polygon of fewer than three vertices has no area.
    static func shareArea(_ a: [(x: Int, y: Int)], _ b: [(x: Int, y: Int)]) -> Bool {
        guard a.count >= 3, b.count >= 3 else { return false }
        for polygon in [a, b] {
            for index in polygon.indices {
                let from = polygon[index]
                let to = polygon[(index + 1) % polygon.count]
                let normal = (x: -(to.y - from.y), y: to.x - from.x)
                let pa = a.map { $0.x * normal.x + $0.y * normal.y }
                let pb = b.map { $0.x * normal.x + $0.y * normal.y }
                if pa.max()! <= pb.min()! || pb.max()! <= pa.min()! { return false }
            }
        }
        return true
    }

    /// The part of convex polygon `subject` inside convex polygon `clip`, both counter-clockwise (Sutherland and
    /// Hodgman), in `Double`.
    static func clip(_ subject: [(x: Int, y: Int)], to clip: [(x: Int, y: Int)]) -> [(x: Double, y: Double)] {
        var output = subject.map { (x: Double($0.x), y: Double($0.y)) }
        for index in clip.indices {
            let a = (x: Double(clip[index].x), y: Double(clip[index].y))
            let b = (x: Double(clip[(index + 1) % clip.count].x), y: Double(clip[(index + 1) % clip.count].y))
            // Inside is the left of a -> b in a y-down frame where the hull runs counter-clockwise: cross >= 0.
            func side(_ p: (x: Double, y: Double)) -> Double { (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) }
            let input = output
            output = []
            for (n, current) in input.enumerated() {
                let previous = input[(n + input.count - 1) % input.count]
                let (sc, sp) = (side(current), side(previous))
                if sc >= 0 {
                    if sp < 0 { output.append(cut(previous, current, sp, sc)) }
                    output.append(current)
                } else if sp >= 0 {
                    output.append(cut(previous, current, sp, sc))
                }
            }
            if output.isEmpty { return [] }
        }
        return output
    }

    private static func cut(_ p: (x: Double, y: Double), _ q: (x: Double, y: Double), _ sp: Double, _ sq: Double) -> (x: Double, y: Double) {
        let t = sp / (sp - sq)
        return (p.x + t * (q.x - p.x), p.y + t * (q.y - p.y))
    }

    /// Which of `a` and `b` is in front under `projection`, by a ray through the shared area of their silhouettes.
    static func verdict(_ a: Box, _ b: Box, _ projection: Projection) -> Verdict {
        verdict(a, hull(a.corners(projection)), b, hull(b.corners(projection)), projection)
    }

    static func verdict(_ a: Box, _ hullA: [(x: Int, y: Int)], _ b: Box, _ hullB: [(x: Int, y: Int)], _ projection: Projection) -> Verdict {
        guard shareArea(hullA, hullB) else { return .apart }
        let shared = clip(hullA, to: hullB)
        let point = (x: shared.map(\.x).reduce(0, +) / Double(shared.count), y: shared.map(\.y).reduce(0, +) / Double(shared.count))
        // The grid point on height 0 under that screen point, and the direction that moves nothing on screen.
        let (ix, iy, jx, jy) = (Double(projection.i.x), Double(projection.i.y), Double(projection.j.x), Double(projection.j.y))
        let (kx, ky) = (Double(projection.k.x), Double(projection.k.y))
        let det = ix * jy - iy * jx
        let origin = [(point.x * jy - point.y * jx) / det, (ix * point.y - iy * point.x) / det, 0]
        // k = s*i + t*j, so (-s, -t, 1) projects to nothing; the viewer is on its +h side.
        let s = (kx * jy - ky * jx) / det
        let t = (ix * ky - iy * kx) / det
        let direction = [-s, -t, 1]
        func hit(_ box: Box) -> (Double, Double)? {
            var (low, high) = (-Double.infinity, Double.infinity)
            for axis in 0..<3 {
                let (lo, hi) = (Double(box.min[axis]), Double(box.max[axis]))
                if direction[axis] == 0 {
                    guard origin[axis] >= lo, origin[axis] <= hi else { return nil }
                    continue
                }
                let (t1, t2) = ((lo - origin[axis]) / direction[axis], (hi - origin[axis]) / direction[axis])
                low = Swift.max(low, Swift.min(t1, t2))
                high = Swift.min(high, Swift.max(t1, t2))
            }
            return low <= high ? (low, high) : nil
        }
        guard let ha = hit(a), let hb = hit(b) else { return .undecided }
        // The later along the ray is nearer the viewer; the intervals of two boxes that do not intersect are
        // apart or touch, so their middles say which.
        let (ma, mb) = ((ha.0 + ha.1) / 2, (hb.0 + hb.1) / 2)
        return ma > mb ? .firstInFront : mb > ma ? .secondInFront : .undecided
    }

    /// Whether the screen rectangles of two boxes share area.
    static func rectanglesOverlap(_ a: Box, _ b: Box, _ projection: Projection) -> Bool {
        let (ca, cb) = (a.corners(projection), b.corners(projection))
        let ax = (ca.map(\.x).min()!, ca.map(\.x).max()!), ay = (ca.map(\.y).min()!, ca.map(\.y).max()!)
        let bx = (cb.map(\.x).min()!, cb.map(\.x).max()!), by = (cb.map(\.y).min()!, cb.map(\.y).max()!)
        return ax.1 > bx.0 && bx.1 > ax.0 && ay.1 > by.0 && by.1 > ay.0
    }

    /// Up to `count` boxes that do not intersect: footprints 1 to 3 tiles a side on a 20 by 20 grid, a base of 0
    /// to 3 and a height of 0 to 3, placed at random and dropped when they would intersect one placed before.
    static func boxes(seed: UInt64, count: Int = 12) -> [Box] {
        var random = SplitMix64(seed: seed)
        var boxes = [Box]()
        for _ in 0..<(count * 4) where boxes.count < count {
            let size = (i: Int.random(in: 1...3, using: &random), j: Int.random(in: 1...3, using: &random))
            let candidate = Box.tiles(
                Int.random(in: 0...(20 - size.i), using: &random), Int.random(in: 0...(20 - size.j), using: &random),
                Int.random(in: 0...3, using: &random), size: size, height: Int.random(in: 0...3, using: &random))
            if !boxes.contains(where: { $0.intersects(candidate) }) { boxes.append(candidate) }
        }
        return boxes
    }

    /// Every pair's verdict and the cycles of the "behind" graph it makes: what the engine is held to.
    struct Judgement {
        let boxes: [Box]
        /// `verdicts[a][b]` for `a < b`.
        let verdicts: [[Verdict]]
        /// `overlaps[a][b]`: their screen rectangles share area.
        let overlaps: [[Bool]]
        /// The strongly connected components of two or more boxes, as sorted box indices.
        let cycles: [[Int]]

        init(_ boxes: [Box], _ projection: Projection) {
            self.boxes = boxes
            let hulls = boxes.map { BoxOracle.hull($0.corners(projection)) }
            var verdicts = Array(repeating: Array(repeating: Verdict.apart, count: boxes.count), count: boxes.count)
            var overlaps = Array(repeating: Array(repeating: false, count: boxes.count), count: boxes.count)
            var behind = Array(repeating: [Int](), count: boxes.count)
            for a in boxes.indices {
                for b in boxes.indices where b > a {
                    overlaps[a][b] = BoxOracle.rectanglesOverlap(boxes[a], boxes[b], projection)
                    guard overlaps[a][b] else { continue }
                    let verdict = BoxOracle.verdict(boxes[a], hulls[a], boxes[b], hulls[b], projection)
                    verdicts[a][b] = verdict
                    if verdict == .firstInFront { behind[b].append(a) }
                    if verdict == .secondInFront { behind[a].append(b) }
                }
            }
            self.verdicts = verdicts
            self.overlaps = overlaps
            cycles = BoxOracle.components(behind).filter { $0.count > 1 }.map { $0.sorted() }.sorted { $0.lexicographicallyPrecedes($1) }
        }

        /// Whether `a` and `b` lie in one cycle.
        func inOneCycle(_ a: Int, _ b: Int) -> Bool {
            cycles.contains { $0.contains(a) && $0.contains(b) }
        }
    }

    /// The strongly connected components of a graph given as successor lists (Tarjan, recursive: the graphs
    /// here are a dozen nodes).
    static func components(_ successors: [[Int]]) -> [[Int]] {
        var index = [Int?](repeating: nil, count: successors.count)
        var low = [Int](repeating: 0, count: successors.count)
        var onStack = [Bool](repeating: false, count: successors.count)
        var stack = [Int]()
        var next = 0
        var found = [[Int]]()
        func connect(_ node: Int) {
            index[node] = next
            low[node] = next
            next += 1
            stack.append(node)
            onStack[node] = true
            for target in successors[node] {
                if index[target] == nil {
                    connect(target)
                    low[node] = min(low[node], low[target])
                } else if onStack[target] {
                    low[node] = min(low[node], index[target]!)
                }
            }
            if low[node] == index[node] {
                var component = [Int]()
                while let member = stack.popLast() {
                    onStack[member] = false
                    component.append(member)
                    if member == node { break }
                }
                found.append(component)
            }
        }
        for node in successors.indices where index[node] == nil { connect(node) }
        return found
    }
}
