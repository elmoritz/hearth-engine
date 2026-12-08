/// A position on a grid: `i` and `j` along its two axes, in tiles, and `h` in height units above the ground.
public struct GridPoint: Sendable, Hashable {
    public var i: Double
    public var j: Double
    public var h: Double

    public init(i: Double, j: Double, h: Double = 0) {
        self.i = i
        self.j = j
        self.h = h
    }
}
