import HearthGrid
import HearthHarness

/// The oracle of E-SIGHT-1 and what the sight tests build their maps with. The oracle shares no method with
/// `SightRule.clear`: that walks the edges across each axis and asks which cells meet at each crossing; this
/// clips the segment against each cell's square and asks where the line enters and leaves it.
enum SightOracle {
    /// A level map from rows of digits, the first row `j = 0`: `map(["210"])` has level 1 at (1, 0).
    static func map(_ rows: [String]) throws -> LevelMap {
        try LevelMap(width: rows[0].count, height: rows.count, levels: rows.flatMap { $0.compactMap(\.wholeNumberValue) })
    }

    /// A seeded map with each level drawn from `levels`.
    static func map(_ random: inout SplitMix64, width: Int, height: Int, levels: ClosedRange<Int>) throws -> LevelMap {
        try LevelMap(
            width: width, height: height, levels: (0..<width * height).map { _ in Int.random(in: levels, using: &random) })
    }

    /// The map mirrored in its diagonal: cell (i, j) of the result is cell (j, i) of `map`.
    static func transposed(_ map: LevelMap) throws -> LevelMap {
        var levels = [Int]()
        for j in 0..<map.width {
            for i in 0..<map.height {
                levels.append(map.levels[i * map.width + j])
            }
        }
        return try LevelMap(width: map.height, height: map.width, levels: levels)
    }

    static func transposed(_ cell: LatticePoint) -> LatticePoint {
        LatticePoint(i: cell.j, j: cell.i)
    }

    /// Every cell of `map`, row by row.
    static func cells(of map: LevelMap) -> [LatticePoint] {
        (0..<map.height).flatMap { j in (0..<map.width).map { LatticePoint(i: $0, j: j) } }
    }

    /// Whether the line of `rule` from above `a` to above `b` is clear, by clipping.
    ///
    /// In doubled tiles a centre is `2i + 1` and a cell the closed square from `2i` to `2i + 2` on each axis.
    /// The part of the segment `a + t (b - a)` inside a square is an interval of `t`, found per axis and
    /// intersected, in fractions over one denominator (`scale`, the product of the two spans). Where an end of
    /// that interval lies strictly between the two centres the line is on the cell's edge there; the cell
    /// blocks when its ground is strictly higher than the line at that `t`. A cell touched in one point (a
    /// corner) has an interval of one point and is judged at it.
    ///
    /// `everyCell` clips against every cell of the map; otherwise only those of the two cells' bounding box,
    /// outside which no square meets the segment.
    static func isClear(from a: LatticePoint, to b: LatticePoint, on map: LevelMap, rule: SightRule, everyCell: Bool = false) -> Bool {
        let ax = 2 * a.i + 1
        let ay = 2 * a.j + 1
        let dx = 2 * b.i + 1 - ax
        let dy = 2 * b.j + 1 - ay
        let scale = max(1, abs(dx)) * max(1, abs(dy))
        let eye = rule.subdivisions * map.levels[a.j * map.width + a.i] + rule.eye
        let point = rule.subdivisions * map.levels[b.j * map.width + b.i] + rule.target

        /// Narrows `low...high`, the interval of `t * scale`, to where the coordinate `start + t * delta` lies
        /// in `lower...lower + 2`.
        func clip(_ start: Int, _ delta: Int, _ lower: Int, _ low: inout Int, _ high: inout Int) {
            if delta == 0 {
                if start < lower || start > lower + 2 {
                    high = low - 1
                }
                return
            }
            let per = scale / delta
            let first = (lower - start) * per
            let second = (lower + 2 - start) * per
            low = max(low, min(first, second))
            high = min(high, max(first, second))
        }

        let columns = everyCell ? 0...map.width - 1 : min(a.i, b.i)...max(a.i, b.i)
        let rows = everyCell ? 0...map.height - 1 : min(a.j, b.j)...max(a.j, b.j)
        for j in rows {
            for i in columns {
                var low = 0
                var high = scale
                clip(ax, dx, 2 * i, &low, &high)
                clip(ay, dy, 2 * j, &low, &high)
                if low > high { continue }
                let ground = rule.subdivisions * map.levels[j * map.width + i] * scale
                if low > 0, low < scale, ground > eye * scale + (point - eye) * low { return false }
                if high > 0, high < scale, ground > eye * scale + (point - eye) * high { return false }
            }
        }
        return true
    }
}
