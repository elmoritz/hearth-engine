import HearthHarness
import Testing

@testable import HearthEngine
@testable import HearthGrid

/// E-CELL-1: the level map of D13 as a validated value, and the one order of a cell's four neighbours (D26).
@Suite struct GridCellTests {
    static func fault(_ body: () throws(LevelMapFault) -> LevelMap) -> LevelMapFault? {
        do throws(LevelMapFault) {
            _ = try body()
            return nil
        } catch {
            return error
        }
    }

    // MARK: happy

    @Test func `E-CELL-1 a level map returns exactly the levels it was built from`() throws {
        var random = SplitMix64(seed: 0x1380_0001)
        for _ in 0..<1000 {
            let width = Int.random(in: 1...24, using: &random)
            let height = Int.random(in: 1...24, using: &random)
            let levels = (0..<width * height).map { _ in Int.random(in: 0...255, using: &random) }
            let map = try LevelMap(width: width, height: height, levels: levels)
            #expect(map.width == width && map.height == height)
            #expect(map.levels == levels)
            var read = [Int]()
            for j in 0..<height {
                for i in 0..<width {
                    let cell = LatticePoint(i: i, j: j)
                    #expect(map.contains(cell))
                    read.append(try #require(map.level(at: cell)))
                }
            }
            #expect(read == levels)
        }
    }

    @Test func `E-CELL-1 a cell is column i of row j`() throws {
        // Three columns, two rows: the second entry is (1, 0), the fourth (0, 1).
        let map = try LevelMap(width: 3, height: 2, levels: [0, 1, 2, 3, 4, 5])
        #expect(map.level(at: LatticePoint(i: 1, j: 0)) == 1)
        #expect(map.level(at: LatticePoint(i: 0, j: 1)) == 3)
        #expect(map.level(at: LatticePoint(i: 2, j: 1)) == 5)
    }

    @Test func `E-CELL-1 the four-neighbourhood comes in the stated order`() {
        #expect(
            LatticePoint(i: 0, j: 0).neighbours
                == [LatticePoint(i: 0, j: -1), LatticePoint(i: 1, j: 0), LatticePoint(i: 0, j: 1), LatticePoint(i: -1, j: 0)])
        #expect(
            LatticePoint(i: 4095, j: -7).neighbours
                == [LatticePoint(i: 4095, j: -8), LatticePoint(i: 4096, j: -7), LatticePoint(i: 4095, j: -6), LatticePoint(i: 4094, j: -7)])
    }

    // MARK: unhappy

    @Test func `E-CELL-1 a level map refuses each bad side level count and level with its typed fault`() {
        for side in [0, -1, 4097, Int.min, Int.max] {
            #expect(Self.fault { () throws(LevelMapFault) in try LevelMap(width: side, height: 1, levels: [0]) } == .sideOutOfRange(width: side, height: 1))
            #expect(Self.fault { () throws(LevelMapFault) in try LevelMap(width: 1, height: side, levels: [0]) } == .sideOutOfRange(width: 1, height: side))
        }
        #expect(Self.fault { () throws(LevelMapFault) in try LevelMap(width: 2, height: 3, levels: [0, 0, 0, 0, 0]) } == .levelCount(expected: 6, found: 5))
        #expect(Self.fault { () throws(LevelMapFault) in try LevelMap(width: 2, height: 3, levels: [0, 0, 0, 0, 0, 0, 0]) } == .levelCount(expected: 6, found: 7))
        #expect(Self.fault { () throws(LevelMapFault) in try LevelMap(width: 1, height: 1, levels: []) } == .levelCount(expected: 1, found: 0))
        // The first bad level, row by row, is the one named: (1, 1) before (0, 2).
        #expect(
            Self.fault { () throws(LevelMapFault) in try LevelMap(width: 2, height: 3, levels: [0, 255, 0, -1, 256, 0]) }
                == .levelOutOfRange(at: LatticePoint(i: 1, j: 1), level: -1))
        #expect(
            Self.fault { () throws(LevelMapFault) in try LevelMap(width: 2, height: 3, levels: [0, 255, 0, 0, 256, 0]) }
                == .levelOutOfRange(at: LatticePoint(i: 0, j: 2), level: 256))
        // A side is judged before the count, the count before a level.
        #expect(Self.fault { () throws(LevelMapFault) in try LevelMap(width: 0, height: 2, levels: [999]) } == .sideOutOfRange(width: 0, height: 2))
        #expect(Self.fault { () throws(LevelMapFault) in try LevelMap(width: 1, height: 2, levels: [999]) } == .levelCount(expected: 2, found: 1))
    }

    @Test func `E-CELL-1 each fault says what was refused`() {
        #expect(LevelMapFault.sideOutOfRange(width: 0, height: 5000).description == "a map of 0 by 5000 cells has a side outside 1...4096")
        #expect(LevelMapFault.levelCount(expected: 6, found: 5).description == "5 levels for a map of 6 cells")
        #expect(
            LevelMapFault.levelOutOfRange(at: LatticePoint(i: 1, j: 2), level: 256).description
                == "the level 256 of cell (1, 2) is outside 0...255")
    }

    @Test func `E-CELL-1 control the neighbourhood reversed is not the stated order`() {
        let cell = LatticePoint(i: 3, j: 5)
        let stated = [LatticePoint(i: 3, j: 4), LatticePoint(i: 4, j: 5), LatticePoint(i: 3, j: 6), LatticePoint(i: 2, j: 5)]
        #expect(cell.neighbours == stated)
        #expect(Array(cell.neighbours.reversed()) != stated)
        // Every rotation and the mirrored order differ too: the list has one order.
        for shift in 1..<4 {
            #expect(Array(stated[shift...] + stated[..<shift]) != cell.neighbours)
        }
    }

    // MARK: edge

    @Test func `E-CELL-1 a level map gives nil off the map on every side`() throws {
        let map = try LevelMap(width: 3, height: 2, levels: [1, 2, 3, 4, 5, 6])
        let outside = [
            LatticePoint(i: -1, j: 0), LatticePoint(i: 3, j: 0), LatticePoint(i: 0, j: -1), LatticePoint(i: 0, j: 2),
            LatticePoint(i: -1, j: -1), LatticePoint(i: 3, j: 2), LatticePoint(i: Int.min, j: 0), LatticePoint(i: Int.max, j: 0),
            LatticePoint(i: 0, j: Int.min), LatticePoint(i: 0, j: Int.max),
            // A cell whose row-major index would be a cell's: (3, 0) is not (0, 1).
            LatticePoint(i: 4, j: 0), LatticePoint(i: -2, j: 1),
        ]
        for cell in outside {
            #expect(!map.contains(cell), "\(cell)")
            #expect(map.level(at: cell) == nil, "\(cell)")
        }
        // The corners are on it.
        #expect(map.level(at: LatticePoint(i: 0, j: 0)) == 1)
        #expect(map.level(at: LatticePoint(i: 2, j: 0)) == 3)
        #expect(map.level(at: LatticePoint(i: 0, j: 1)) == 4)
        #expect(map.level(at: LatticePoint(i: 2, j: 1)) == 6)
    }

    @Test func `E-CELL-1 the least and the greatest sides and levels are accepted`() throws {
        let one = try LevelMap(width: 1, height: 1, levels: [255])
        #expect(one.level(at: LatticePoint(i: 0, j: 0)) == 255)
        var wide = [Int](repeating: 0, count: 4096)
        wide[4095] = 255
        #expect(try LevelMap(width: 4096, height: 1, levels: wide).level(at: LatticePoint(i: 4095, j: 0)) == 255)
        #expect(try LevelMap(width: 1, height: 4096, levels: wide).level(at: LatticePoint(i: 0, j: 4095)) == 255)
        #expect(try LevelMap(width: 4096, height: 1, levels: wide).level(at: LatticePoint(i: 4096, j: 0)) == nil)
        #expect(LevelMap.maximumSide == 4096)
    }

    @Test func `E-CELL-1 a neighbour at the end of Int wraps and does not trap`() {
        #expect(LatticePoint(i: Int.max, j: Int.max).neighbours[1] == LatticePoint(i: Int.min, j: Int.max))
        #expect(LatticePoint(i: Int.max, j: Int.max).neighbours[2] == LatticePoint(i: Int.max, j: Int.min))
        #expect(LatticePoint(i: Int.min, j: Int.min).neighbours[0] == LatticePoint(i: Int.min, j: Int.max))
        #expect(LatticePoint(i: Int.min, j: Int.min).neighbours[3] == LatticePoint(i: Int.max, j: Int.min))
    }

    @Test func `E-CELL-1 every level a map holds is a level a tile may have`() {
        // The engine declares its bound as the level model's (`HearthGrid.swift` in the engine).
        #expect(LevelMap.maximumLevel == Tile.maximumLevel)
        #expect(LevelMap.maximumLevel == 255)
        var tile = Tile(at: LatticePoint(i: 0, j: 0), fill: .color(.red))
        tile.level = LevelMap.maximumLevel
        #expect(throws: Never.self) { try tile.check() }
        tile.level = LevelMap.maximumLevel + 1
        #expect(throws: TileFault.levelOutOfRange(256)) { try tile.check() }
    }
}
