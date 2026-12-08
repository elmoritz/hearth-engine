/// The level model of a terraced map as a value (D13, D26): `width` by `height` cells, each on an integer level.
/// Cell (i, j) is column `i` of row `j`, both from 0, and `levels` holds them row by row. A point's height is
/// continuous (`GridPoint.h`); a cell's is a level.
///
/// A map that exists is within its bounds: the initialiser refuses every other, so what reads a map need not
/// check again, and integer arithmetic over its cells and levels stays far from overflow.
public struct LevelMap: Sendable, Hashable {
    /// The greatest side of a map, in cells: the size a retained layer does not preclude (D16).
    public static let maximumSide = 4096
    /// The greatest level of a cell: the greatest level a tile may be drawn at, so every level map can be drawn.
    public static let maximumLevel = 255

    public let width: Int
    public let height: Int
    /// Every cell's level, row-major: the cell (i, j) at `j * width + i`.
    public let levels: [Int]

    /// Throws the first fault found, in this order: a side out of range, a level count that is not
    /// `width * height`, then the first level out of range, row by row.
    public init(width: Int, height: Int, levels: [Int]) throws(LevelMapFault) {
        let sides = 1...LevelMap.maximumSide
        guard sides.contains(width), sides.contains(height) else {
            throw .sideOutOfRange(width: width, height: height)
        }
        guard levels.count == width * height else {
            throw .levelCount(expected: width * height, found: levels.count)
        }
        for (index, level) in levels.enumerated() where !(0...LevelMap.maximumLevel).contains(level) {
            throw .levelOutOfRange(at: LatticePoint(i: index % width, j: index / width), level: level)
        }
        self.width = width
        self.height = height
        self.levels = levels
    }

    /// Whether `cell` is a cell of the map.
    public func contains(_ cell: LatticePoint) -> Bool {
        (0..<width).contains(cell.i) && (0..<height).contains(cell.j)
    }

    /// The cell's level, or nil off the map.
    public func level(at cell: LatticePoint) -> Int? {
        contains(cell) ? levels[cell.j * width + cell.i] : nil
    }
}

/// Why a level map was refused.
public enum LevelMapFault: Error, Sendable, Hashable, CustomStringConvertible {
    /// A side outside `1...LevelMap.maximumSide`.
    case sideOutOfRange(width: Int, height: Int)
    /// Not one level per cell.
    case levelCount(expected: Int, found: Int)
    /// A level outside `0...LevelMap.maximumLevel`; `at` is the first such cell, row by row.
    case levelOutOfRange(at: LatticePoint, level: Int)

    public var description: String {
        switch self {
        case .sideOutOfRange(let width, let height):
            "a map of \(width) by \(height) cells has a side outside 1...\(LevelMap.maximumSide)"
        case .levelCount(let expected, let found): "\(found) levels for a map of \(expected) cells"
        case .levelOutOfRange(let at, let level):
            "the level \(level) of cell (\(at.i), \(at.j)) is outside 0...\(LevelMap.maximumLevel)"
        }
    }
}
