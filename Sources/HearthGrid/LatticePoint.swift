/// A point of the integer lattice: a tile, named by the lattice point its outline starts from, or a vertex. As a
/// tile it is the cell of a map: its centre is the grid position (i + 0.5, j + 0.5).
public struct LatticePoint: Sendable, Hashable {
    public var i: Int
    public var j: Int

    public init(i: Int, j: Int) {
        self.i = i
        self.j = j
    }

    /// The tile at `column` and `row` of a staggered map: rows half a tile height apart, every odd row half a
    /// tile to the right. A staggered map is the diamond lattice under another addressing, so it needs no
    /// projection of its own. Exact for every `Int`: the arithmetic wraps and never traps.
    public init(staggeredColumn column: Int, row: Int) {
        // i + j is the row, i - j twice the column plus the row's parity.
        i = column &+ (row >> 1) &+ (row & 1)
        j = row &- i
    }

    /// The staggered address of this tile: the inverse of `init(staggeredColumn:row:)`.
    public var staggered: (column: Int, row: Int) {
        let row = i &+ j
        return (i &- (row >> 1) &- (row & 1), row)
    }

    /// The four cells that share an edge with this one, in the one order every walk over a map uses (E-CELL-1):
    /// (i, j-1), (i+1, j), (i, j+1), (i-1, j). With `i` the column from the west and `j` the row from the north
    /// that is north, east, south, west. A neighbour may lie off a map; the arithmetic wraps and never traps.
    public var neighbours: [LatticePoint] {
        [
            LatticePoint(i: i, j: j &- 1), LatticePoint(i: i &+ 1, j: j), LatticePoint(i: i, j: j &+ 1),
            LatticePoint(i: i &- 1, j: j),
        ]
    }
}
