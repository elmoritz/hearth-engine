/// Line of sight over a terraced map, exact (D26, E-SIGHT-1): whether a straight line from an eye above one cell
/// to a point above another crosses no ground higher than itself.
///
/// The line runs from above the centre of the source cell to above the centre of the target cell. Ground is
/// flat on each cell (`LevelMap`); a point on a cell edge or corner stands over the highest cell touching it,
/// the top of the cliff. The line is straight and the ground flat between edges, so the line is blocked exactly
/// when, at one of the points where it crosses a cell edge, that ground is strictly higher than the line.
/// Ground exactly at the line's height does not block. The two ends never block: each is above its own ground.
///
/// Heights are integers, `subdivisions` to a level: with 4, quarter levels. `eye` and `target` are the heights
/// of the line's two ends above their own cells' ground, in those units. A rule that exists is within its
/// bounds, which with a level map's keep every product of the arithmetic far inside an `Int`.
public struct SightRule: Sendable, Hashable {
    /// The finest height unit: this many to a level.
    public static let maximumSubdivisions = 1024
    /// The greatest height of an end above its cell's ground, in the rule's units.
    public static let maximumHeight = 1 << 20

    /// How many height units make one level.
    public let subdivisions: Int
    /// The eye above the source cell's ground.
    public let eye: Int
    /// The target point above the target cell's ground.
    public let target: Int

    /// Throws the first fault found: `subdivisions` outside `1...maximumSubdivisions`, then `eye`, then
    /// `target` outside `0...maximumHeight`. A negative height would put an end under its own ground.
    public init(subdivisions: Int, eye: Int, target: Int) throws(SightFault) {
        guard (1...SightRule.maximumSubdivisions).contains(subdivisions) else {
            throw .subdivisionsOutOfRange(subdivisions)
        }
        guard (0...SightRule.maximumHeight).contains(eye) else { throw .eyeOutOfRange(eye) }
        guard (0...SightRule.maximumHeight).contains(target) else { throw .targetOutOfRange(target) }
        self.subdivisions = subdivisions
        self.eye = eye
        self.target = target
    }

    /// Whether the eye above `source` sees the target point above `target` on `map`. A cell sees itself.
    /// Throws `SightFault.offMap` for a cell that is not on the map, the source first.
    public func isClear(from source: LatticePoint, to target: LatticePoint, on map: LevelMap) throws(SightFault) -> Bool {
        guard map.contains(source) else { throw .offMap(source) }
        guard map.contains(target) else { throw .offMap(target) }
        return clear(from: source, to: target, on: map)
    }

    /// What a negative control turns off (E-SIGHT-1, -2). Every public path runs with all of it on.
    struct Controls {
        /// Ground blocks only when strictly higher than the line; off, ground level with the line blocks too.
        var strictlyHigher = true
        /// At a corner the ground is the highest of the four cells touching it; off, of the two across the edge.
        var cornerCells = true
        /// The edges across both axes are walked; off, only those across `i`.
        var bothAxes = true

        static let rule = Controls()
    }

    /// `isClear` for two cells known to be on the map.
    ///
    /// Everything is integer arithmetic: positions in doubled tiles (a centre is odd, an edge even), heights in
    /// the rule's units, and the line's parameter at a crossing a fraction `num / den`.
    func clear(from source: LatticePoint, to target: LatticePoint, on map: LevelMap, controls: Controls = .rule) -> Bool {
        let levels = map.levels
        let width = map.width
        let eye = subdivisions * levels[source.j * width + source.i] + self.eye
        let point = subdivisions * levels[target.j * width + target.i] + self.target

        /// Walks the crossings of the edges across one axis: `along` is that axis's doubled coordinate from
        /// the source's centre to the target's, `across` the other axis's, and `level(side, other)` the level
        /// of the cell at an index on each. A corner is found by both walks and gives the same answer twice.
        func crossingsClear(along: (Int, Int), across: (Int, Int), level: (Int, Int) -> Int) -> Bool {
            let den = abs(along.1 - along.0)
            let step = (along.1 - along.0).signum()
            var edge = along.0 + step
            while (along.1 - edge) * step > 0 {
                // The line's parameter at this edge is num / den; the crossing's other coordinate, doubled, is
                // acrossNum / den, and it lies on an edge of that axis too when acrossNum / den is even.
                let num = abs(edge - along.0)
                let acrossNum = across.0 * den + (across.1 - across.0) * num
                let other = acrossNum / (2 * den)
                var ground = max(level(edge / 2 - 1, other), level(edge / 2, other))
                if controls.cornerCells, acrossNum % (2 * den) == 0 {
                    ground = max(ground, level(edge / 2 - 1, other - 1), level(edge / 2, other - 1))
                }
                let groundHeight = subdivisions * ground * den
                let lineHeight = eye * den + (point - eye) * num
                if controls.strictlyHigher ? groundHeight > lineHeight : groundHeight >= lineHeight {
                    return false
                }
                edge += 2 * step
            }
            return true
        }

        let a = (i: 2 * source.i + 1, j: 2 * source.j + 1)
        let b = (i: 2 * target.i + 1, j: 2 * target.j + 1)
        guard crossingsClear(along: (a.i, b.i), across: (a.j, b.j), level: { levels[$1 * width + $0] }) else {
            return false
        }
        guard controls.bothAxes else { return true }
        return crossingsClear(along: (a.j, b.j), across: (a.i, b.i), level: { levels[$0 * width + $1] })
    }
}

/// Why a sight rule, a line of sight or a sight table was refused.
public enum SightFault: Error, Sendable, Hashable, CustomStringConvertible {
    /// `subdivisions` outside `1...SightRule.maximumSubdivisions`.
    case subdivisionsOutOfRange(Int)
    /// The eye's height outside `0...SightRule.maximumHeight`.
    case eyeOutOfRange(Int)
    /// The target point's height outside `0...SightRule.maximumHeight`.
    case targetOutOfRange(Int)
    /// A source or a target cell that is not on the map.
    case offMap(LatticePoint)
    /// A cell named twice as a source of one table.
    case duplicateSource(LatticePoint)

    public var description: String {
        switch self {
        case .subdivisionsOutOfRange(let value):
            "\(value) subdivisions of a level are outside 1...\(SightRule.maximumSubdivisions)"
        case .eyeOutOfRange(let value): "an eye \(value) above its ground is outside 0...\(SightRule.maximumHeight)"
        case .targetOutOfRange(let value):
            "a target point \(value) above its ground is outside 0...\(SightRule.maximumHeight)"
        case .offMap(let cell): "the cell (\(cell.i), \(cell.j)) is not on the map"
        case .duplicateSource(let cell): "the cell (\(cell.i), \(cell.j)) is a source twice"
        }
    }
}
