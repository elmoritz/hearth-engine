import HearthHarness
import Testing

@testable import HearthGrid

/// E-SIGHT-1, -2: exact line of sight over a terraced map (D26). The oracle and the maps are `SightOracle`'s.
@Suite struct GridSightTests {
    /// The heights of the consumer's worked cases: quarter levels, the eye half a level up, the target point a
    /// quarter.
    static func quarters(eye: Int = 2, target: Int = 1) throws -> SightRule {
        try SightRule(subdivisions: 4, eye: eye, target: target)
    }

    static func at(_ i: Int, _ j: Int) -> LatticePoint {
        LatticePoint(i: i, j: j)
    }

    static func ruleFault(subdivisions: Int, eye: Int, target: Int) -> SightFault? {
        do throws(SightFault) {
            _ = try SightRule(subdivisions: subdivisions, eye: eye, target: target)
            return nil
        } catch {
            return error
        }
    }

    static func sightFault(_ rule: SightRule, _ a: LatticePoint, _ b: LatticePoint, _ map: LevelMap) -> SightFault? {
        do throws(SightFault) {
            _ = try rule.isClear(from: a, to: b, on: map)
            return nil
        } catch {
            return error
        }
    }

    /// A seeded rule: 1, 2 or 4 subdivisions, each height up to two levels.
    static func rule(_ random: inout SplitMix64, subdivisions: Int? = nil, equalHeights: Bool = false) throws -> SightRule {
        let subdivisions = subdivisions ?? [1, 2, 4][Int.random(in: 0...2, using: &random)]
        let eye = Int.random(in: 0...2 * subdivisions, using: &random)
        let target = equalHeights ? eye : Int.random(in: 0...2 * subdivisions, using: &random)
        return try SightRule(subdivisions: subdivisions, eye: eye, target: target)
    }

    /// One seeded case of the properties: a map of up to 12 cells a side on levels 0...3, a rule and two cells.
    struct Case {
        var map: LevelMap
        var rule: SightRule
        var a: LatticePoint
        var b: LatticePoint

        init(_ random: inout SplitMix64, equalHeights: Bool = false) throws {
            let width = Int.random(in: 1...12, using: &random)
            let height = Int.random(in: 1...12, using: &random)
            map = try SightOracle.map(&random, width: width, height: height, levels: 0...3)
            rule = try GridSightTests.rule(&random, equalHeights: equalHeights)
            a = LatticePoint(i: Int.random(in: 0..<width, using: &random), j: Int.random(in: 0..<height, using: &random))
            b = LatticePoint(i: Int.random(in: 0..<width, using: &random), j: Int.random(in: 0..<height, using: &random))
        }

        var isClear: Bool {
            get throws { try rule.isClear(from: a, to: b, on: map) }
        }
    }

    /// The 12x12 maps of E-SIGHT-1 with their rules: levels 0...3, subdivisions 1, 2 and 4 in turn.
    static func oracleMaps(_ count: Int) throws -> [(map: LevelMap, rule: SightRule)] {
        var random = SplitMix64(seed: 0x1380_0101)
        return try (0..<count).map { index in
            let map = try SightOracle.map(&random, width: 12, height: 12, levels: 0...3)
            return (map, try rule(&random, subdivisions: [1, 2, 4][index % 3]))
        }
    }

    /// Over every pair of cells of each map: how many answers of `answer` differ from the oracle's, and how
    /// many lines the oracle finds clear.
    static func compare(
        _ maps: [(map: LevelMap, rule: SightRule)], _ answer: (SightRule, LatticePoint, LatticePoint, LevelMap) throws -> Bool
    ) rethrows -> (pairs: Int, different: Int, clear: Int) {
        var pairs = 0
        var different = 0
        var clear = 0
        for (map, rule) in maps {
            let cells = SightOracle.cells(of: map)
            for a in cells {
                for b in cells {
                    let expected = SightOracle.isClear(from: a, to: b, on: map, rule: rule)
                    pairs += 1
                    clear += expected ? 1 : 0
                    different += try answer(rule, a, b, map) == expected ? 0 : 1
                }
            }
        }
        return (pairs, different, clear)
    }

    // MARK: E-SIGHT-1, the oracle

    /// The 200 maps in eight parts of 25, each a case of its own so that they run side by side: one pass over
    /// all of them was the longest test of the suite.
    @Test(arguments: 0..<8)
    func `E-SIGHT-1 isClear equals the rational oracle on every pair of 200 seeded maps`(part: Int) throws {
        let all = try Self.oracleMaps(200)
        #expect(all.count == 200)
        let maps = Array(all[part * 25..<(part + 1) * 25])
        #expect(Set(maps.map { $0.rule.subdivisions }) == [1, 2, 4])
        let result = try Self.compare(maps) { rule, a, b, map in try rule.isClear(from: a, to: b, on: map) }
        #expect(result.pairs == 25 * 144 * 144)
        #expect(result.different == 0)
        // Both answers occur: more lines are clear than the cells that see themselves, and many are blocked.
        #expect(result.clear > 2 * 25 * 144)
        #expect(result.pairs - result.clear > result.pairs / 10)
    }

    @Test func `E-SIGHT-1 the oracle clipped against every cell is the oracle of the bounding box`() throws {
        for (map, rule) in try Self.oracleMaps(3) {
            let cells = SightOracle.cells(of: map)
            for a in cells {
                for b in cells {
                    let everyCell = SightOracle.isClear(from: a, to: b, on: map, rule: rule, everyCell: true)
                    #expect(everyCell == SightOracle.isClear(from: a, to: b, on: map, rule: rule), "\(a) \(b)")
                }
            }
        }
    }

    // MARK: E-SIGHT-1, the worked cases

    @Test func `E-SIGHT-1 a line over lower ground is clear and the top of a cliff hides its edge from below`() throws {
        let rule = try Self.quarters()
        // Flat: the line runs from 0.5 down to 0.25 over level 0.
        #expect(try rule.isClear(from: Self.at(0, 0), to: Self.at(5, 0), on: SightOracle.map(["000000"])))
        // Downhill from level 2 to level 0 four tiles on: 2.5 down to 0.25. At the source's own edge the line is
        // at 2.5 - 2.25 / 8 = 2.21875 over ground 2: clear; past it, ground 0.
        #expect(try rule.isClear(from: Self.at(0, 0), to: Self.at(4, 0), on: SightOracle.map(["20000"])))
        // The same, diagonally across level-0 ground.
        let open = try SightOracle.map(["2000", "0000", "0000", "0000"])
        #expect(try rule.isClear(from: Self.at(0, 0), to: Self.at(3, 2), on: open))
        // Looking back up from (3, 2): the line rises from 0.5 to 2.25 and meets the target cell's own cliff edge
        // at 0.5 + 1.75 * 5 / 6 = 1.958, under ground 2.
        #expect(try !rule.isClear(from: Self.at(3, 2), to: Self.at(0, 0), on: open))
    }

    @Test func `E-SIGHT-1 ground higher than the line blocks it`() throws {
        let rule = try Self.quarters()
        // A level-2 ridge between two level-0 cells: the line stays between 0.5 and 0.25, the ridge is at 2.
        let ridge = try SightOracle.map(["020"])
        #expect(try !rule.isClear(from: Self.at(0, 0), to: Self.at(2, 0), on: ridge))
        #expect(try !rule.isClear(from: Self.at(2, 0), to: Self.at(0, 0), on: ridge))
        // A level-1 wall across a row, seen across it: diagonally and straight.
        let wall = try SightOracle.map(["000", "111", "000"])
        #expect(try !rule.isClear(from: Self.at(0, 0), to: Self.at(2, 2), on: wall))
        #expect(try !rule.isClear(from: Self.at(1, 0), to: Self.at(1, 2), on: wall))
        // The same wall across a column: the walk across the other axis finds it.
        let column = try SightOracle.map(["010", "010", "010"])
        #expect(try !rule.isClear(from: Self.at(0, 1), to: Self.at(2, 1), on: column))
        #expect(try rule.isClear(from: Self.at(0, 0), to: Self.at(0, 2), on: column))
    }

    @Test func `E-SIGHT-1 ground exactly at the line's height does not block`() throws {
        // Eye and target 0.5 up. The source on level 2 at i 0 (eye 2.5), the target on level 0 at i 2 (0.5): the
        // line drops 2 levels over 2 tiles. At the middle cell's near edge it is at 2.0 over ground max(2, 1) = 2;
        // at its far edge at 1.0 over ground max(1, 0) = 1. Equal both times.
        let even = try Self.quarters(eye: 2, target: 2)
        #expect(try even.isClear(from: Self.at(0, 0), to: Self.at(2, 0), on: SightOracle.map(["210"])))
        // The middle cell one level higher: 2 over a line at 1.0 at its far edge.
        #expect(try !even.isClear(from: Self.at(0, 0), to: Self.at(2, 0), on: SightOracle.map(["220"])))
        // The same along the other axis.
        #expect(try even.isClear(from: Self.at(0, 0), to: Self.at(0, 2), on: SightOracle.map(["2", "1", "0"])))
        #expect(try !even.isClear(from: Self.at(0, 0), to: Self.at(0, 2), on: SightOracle.map(["2", "2", "0"])))
        // One unit: a line one subdivision under the ground is blocked, one level with it is not.
        let whole = try SightRule(subdivisions: 1, eye: 0, target: 0)
        #expect(try whole.isClear(from: Self.at(0, 0), to: Self.at(2, 0), on: SightOracle.map(["111"])))
        #expect(try !whole.isClear(from: Self.at(0, 0), to: Self.at(2, 0), on: SightOracle.map(["121"])))
    }

    @Test func `E-SIGHT-1 a source does not see what is tucked under its own cliff`() throws {
        let rule = try Self.quarters()
        // A level-1 source (eye 1.5), a level-0 target next to it (0.25): at the shared edge the line is at
        // 1.5 - 1.25 / 2 = 0.875, under the source cell's own ground 1.
        #expect(try !rule.isClear(from: Self.at(0, 0), to: Self.at(1, 0), on: SightOracle.map(["10"])))
        // Two cells out: at the source's edge 1.1875 over 1, at the next edge 0.5625 over 0. Clear.
        #expect(try rule.isClear(from: Self.at(0, 0), to: Self.at(2, 0), on: SightOracle.map(["100"])))
        // Diagonally next to it, the line leaves through the source cell's corner: 0.875 again, under ground 1.
        #expect(try !rule.isClear(from: Self.at(0, 0), to: Self.at(1, 1), on: SightOracle.map(["10", "00"])))
        // The other diagonal, the source in the lower left.
        #expect(try !rule.isClear(from: Self.at(0, 1), to: Self.at(1, 0), on: SightOracle.map(["00", "10"])))
    }

    @Test func `E-SIGHT-1 a line through a corner stands over the highest cell touching it`() throws {
        let rule = try Self.quarters()
        // From (0, 0) to (2, 2) the line passes exactly through the corner shared by (0, 0), (1, 0), (0, 1) and
        // (1, 1). (1, 0) touches the line only at that point; on level 1 it is over the line (0.4375 there).
        #expect(try !rule.isClear(from: Self.at(0, 0), to: Self.at(2, 2), on: SightOracle.map(["010", "000", "000"])))
        #expect(try !rule.isClear(from: Self.at(0, 0), to: Self.at(2, 2), on: SightOracle.map(["000", "100", "000"])))
        #expect(try rule.isClear(from: Self.at(0, 0), to: Self.at(2, 2), on: SightOracle.map(["000", "000", "000"])))
        // The second corner of that line, and the other diagonal's two.
        #expect(try !rule.isClear(from: Self.at(0, 0), to: Self.at(2, 2), on: SightOracle.map(["000", "001", "000"])))
        #expect(try !rule.isClear(from: Self.at(0, 0), to: Self.at(2, 2), on: SightOracle.map(["000", "000", "010"])))
        #expect(try !rule.isClear(from: Self.at(2, 0), to: Self.at(0, 2), on: SightOracle.map(["010", "000", "000"])))
        #expect(try !rule.isClear(from: Self.at(2, 0), to: Self.at(0, 2), on: SightOracle.map(["000", "001", "000"])))
        // A line that passes a raised cell without touching it: (0, 0) to (2, 1) misses (0, 1) and (2, 0).
        #expect(try rule.isClear(from: Self.at(0, 0), to: Self.at(2, 1), on: SightOracle.map(["001", "100"])))
    }

    // MARK: E-SIGHT-1, controls

    @Test func `E-SIGHT-1 control ground level with the line blocking it fails the oracle`() throws {
        let control = SightRule.Controls(strictlyHigher: false)
        let maps = try Self.oracleMaps(12)
        let result = Self.compare(maps) { rule, a, b, map in rule.clear(from: a, to: b, on: map, controls: control) }
        #expect(result.different > 0)
        // The worked case at equality flips.
        let even = try Self.quarters(eye: 2, target: 2)
        let map = try SightOracle.map(["210"])
        #expect(even.clear(from: Self.at(0, 0), to: Self.at(2, 0), on: map))
        #expect(!even.clear(from: Self.at(0, 0), to: Self.at(2, 0), on: map, controls: control))
        // The rule's own controls are the default.
        #expect(even.clear(from: Self.at(0, 0), to: Self.at(2, 0), on: map, controls: .rule))
    }

    @Test func `E-SIGHT-1 control corners that ignore the diagonal cells fail the oracle`() throws {
        let control = SightRule.Controls(cornerCells: false)
        let maps = try Self.oracleMaps(12)
        let result = Self.compare(maps) { rule, a, b, map in rule.clear(from: a, to: b, on: map, controls: control) }
        #expect(result.different > 0)
        // The source's own cliff at its corner, and a cell that only touches the line, each go unseen.
        let rule = try Self.quarters()
        let own = try SightOracle.map(["10", "00"])
        #expect(!rule.clear(from: Self.at(0, 0), to: Self.at(1, 1), on: own))
        #expect(rule.clear(from: Self.at(0, 0), to: Self.at(1, 1), on: own, controls: control))
        // On the other diagonal the cell left out is one the line only touches: (0, 0) for (0, 1) to (1, 0).
        let across = try SightOracle.map(["10", "00"])
        #expect(!rule.clear(from: Self.at(0, 1), to: Self.at(1, 0), on: across))
        #expect(rule.clear(from: Self.at(0, 1), to: Self.at(1, 0), on: across, controls: control))
    }

    // MARK: E-SIGHT-1, faults

    @Test func `E-SIGHT-1 a rule refuses subdivisions and heights out of range`() throws {
        for value in [0, -1, 1025, Int.min, Int.max] {
            #expect(Self.ruleFault(subdivisions: value, eye: 0, target: 0) == .subdivisionsOutOfRange(value))
        }
        for value in [-1, (1 << 20) + 1, Int.min, Int.max] {
            #expect(Self.ruleFault(subdivisions: 4, eye: value, target: 0) == .eyeOutOfRange(value))
            #expect(Self.ruleFault(subdivisions: 4, eye: 0, target: value) == .targetOutOfRange(value))
        }
        // The first fault is the one named: subdivisions, then the eye, then the target.
        #expect(Self.ruleFault(subdivisions: 0, eye: -1, target: -1) == .subdivisionsOutOfRange(0))
        #expect(Self.ruleFault(subdivisions: 1, eye: -1, target: -2) == .eyeOutOfRange(-1))
        // The bounds themselves are rules.
        let least = try SightRule(subdivisions: 1, eye: 0, target: 0)
        #expect(least.subdivisions == 1 && least.eye == 0 && least.target == 0)
        let greatest = try SightRule(subdivisions: 1024, eye: 1 << 20, target: 1 << 20)
        #expect(greatest.subdivisions == SightRule.maximumSubdivisions)
        #expect(greatest.eye == SightRule.maximumHeight && greatest.target == SightRule.maximumHeight)
        #expect(try SightRule(subdivisions: 4, eye: 2, target: 1) != SightRule(subdivisions: 4, eye: 1, target: 2))
    }

    @Test func `E-SIGHT-1 a cell off the map is a typed fault naming it`() throws {
        let rule = try Self.quarters()
        let map = try SightOracle.map(["000", "000"])
        let on = Self.at(1, 1)
        for off in [Self.at(-1, 0), Self.at(3, 0), Self.at(0, -1), Self.at(0, 2), Self.at(Int.max, Int.min)] {
            #expect(Self.sightFault(rule, off, on, map) == .offMap(off))
            #expect(Self.sightFault(rule, on, off, map) == .offMap(off))
        }
        // Both off: the source is named.
        #expect(Self.sightFault(rule, Self.at(9, 9), Self.at(-9, -9), map) == .offMap(Self.at(9, 9)))
        #expect(Self.sightFault(rule, on, Self.at(2, 0), map) == nil)
    }

    @Test func `E-SIGHT-1 each fault says what was refused`() {
        #expect(SightFault.subdivisionsOutOfRange(0).description == "0 subdivisions of a level are outside 1...1024")
        #expect(SightFault.eyeOutOfRange(-1).description == "an eye -1 above its ground is outside 0...1048576")
        #expect(SightFault.targetOutOfRange(-2).description == "a target point -2 above its ground is outside 0...1048576")
        #expect(SightFault.offMap(Self.at(3, -1)).description == "the cell (3, -1) is not on the map")
        #expect(SightFault.duplicateSource(Self.at(3, 4)).description == "the cell (3, 4) is a source twice")
    }

    // MARK: E-SIGHT-1, edges

    @Test func `E-SIGHT-1 a cell sees itself and a map of one cell`() throws {
        var random = SplitMix64(seed: 0x1380_0102)
        for _ in 0..<200 {
            let test = try Case(&random)
            #expect(try test.rule.isClear(from: test.a, to: test.a, on: test.map))
        }
        let one = try LevelMap(width: 1, height: 1, levels: [255])
        #expect(try SightRule(subdivisions: 1, eye: 0, target: 0).isClear(from: Self.at(0, 0), to: Self.at(0, 0), on: one))
    }

    @Test func `E-SIGHT-1 the greatest rule on the longest lines of the largest map equals the oracle`() throws {
        var random = SplitMix64(seed: 0x1380_0103)
        var clear = 0
        var blocked = 0
        for (width, height) in [(4096, 1), (1, 4096), (4096, 2), (2, 4096)] {
            // Mostly low ground with a few cliffs, so the long lines are not all blocked.
            let levels = (0..<width * height).map { _ in
                Int.random(in: 0..<64, using: &random) == 0 ? Int.random(in: 0...255, using: &random) : 0
            }
            let map = try LevelMap(width: width, height: height, levels: levels)
            let far = Self.at(width - 1, height - 1)
            var pairs = [(Self.at(0, 0), far), (far, Self.at(0, 0)), (Self.at(width - 1, 0), Self.at(0, height - 1))]
            for _ in 0..<40 {
                pairs.append(
                    (
                        Self.at(Int.random(in: 0..<width, using: &random), Int.random(in: 0..<height, using: &random)),
                        Self.at(Int.random(in: 0..<width, using: &random), Int.random(in: 0..<height, using: &random))
                    ))
            }
            let rules = [
                try SightRule(subdivisions: 1024, eye: 1 << 20, target: 1 << 20),
                try SightRule(subdivisions: 1024, eye: 1 << 18, target: 0),
                try SightRule(subdivisions: 1024, eye: 0, target: 1 << 18),
                try SightRule(subdivisions: 1024, eye: 512, target: 256),
                try SightRule(subdivisions: 1, eye: 0, target: 0),
            ]
            for rule in rules {
                for (a, b) in pairs {
                    let answer = try rule.isClear(from: a, to: b, on: map)
                    #expect(answer == SightOracle.isClear(from: a, to: b, on: map, rule: rule), "\(width)x\(height) \(a) \(b) \(rule)")
                    clear += answer ? 1 : 0
                    blocked += answer ? 0 : 1
                }
            }
        }
        #expect(clear > 0 && blocked > 0)
    }

    // MARK: E-SIGHT-2, properties

    @Test func `E-SIGHT-2 with equal heights a line is clear from either end`() throws {
        var random = SplitMix64(seed: 0x1380_0201)
        var clear = 0
        for _ in 0..<1000 {
            let test = try Case(&random, equalHeights: true)
            let forward = try test.isClear
            #expect(try test.rule.isClear(from: test.b, to: test.a, on: test.map) == forward, "\(test)")
            clear += forward ? 1 : 0
        }
        // The property is asked of clear lines and of blocked ones.
        #expect(clear > 50 && clear < 950)
    }

    @Test func `E-SIGHT-2 the transposed map gives the same answer`() throws {
        var random = SplitMix64(seed: 0x1380_0202)
        for _ in 0..<1000 {
            let test = try Case(&random)
            let turned = try test.rule.isClear(
                from: SightOracle.transposed(test.a), to: SightOracle.transposed(test.b), on: SightOracle.transposed(test.map))
            #expect(try turned == test.isClear, "\(test)")
        }
    }

    @Test func `E-SIGHT-2 raising a cell that is no end never clears a blocked line`() throws {
        var random = SplitMix64(seed: 0x1380_0203)
        var cases = 0
        while cases < 1000 {
            let test = try Case(&random)
            let others = SightOracle.cells(of: test.map).filter { $0 != test.a && $0 != test.b }
            guard try !test.isClear, !others.isEmpty else { continue }
            cases += 1
            let raised = others[Int.random(in: 0..<others.count, using: &random)]
            var levels = test.map.levels
            levels[raised.j * test.map.width + raised.i] += Int.random(in: 1...3, using: &random)
            let higher = try LevelMap(width: test.map.width, height: test.map.height, levels: levels)
            #expect(try !test.rule.isClear(from: test.a, to: test.b, on: higher), "\(test) raised \(raised)")
        }
    }

    @Test func `E-SIGHT-2 raising the eye or the target point never blocks a clear line`() throws {
        var random = SplitMix64(seed: 0x1380_0204)
        var cases = 0
        while cases < 1000 {
            let test = try Case(&random)
            guard try test.isClear, test.a != test.b else { continue }
            cases += 1
            let lift = Int.random(in: 1...8, using: &random)
            let eye = try SightRule(subdivisions: test.rule.subdivisions, eye: test.rule.eye + lift, target: test.rule.target)
            let target = try SightRule(subdivisions: test.rule.subdivisions, eye: test.rule.eye, target: test.rule.target + lift)
            // Whether the target stands higher than the eye or not.
            #expect(try eye.isClear(from: test.a, to: test.b, on: test.map), "\(test) eye +\(lift)")
            #expect(try target.isClear(from: test.a, to: test.b, on: test.map), "\(test) target +\(lift)")
        }
    }

    @Test func `E-SIGHT-2 a flat map sees every pair`() throws {
        var random = SplitMix64(seed: 0x1380_0205)
        for _ in 0..<1000 {
            let width = Int.random(in: 1...6, using: &random)
            let height = Int.random(in: 1...6, using: &random)
            let level = Int.random(in: 0...255, using: &random)
            let map = try LevelMap(width: width, height: height, levels: [Int](repeating: level, count: width * height))
            let rule = try Self.rule(&random)
            let cells = SightOracle.cells(of: map)
            var blocked = 0
            for a in cells {
                for b in cells {
                    blocked += try rule.isClear(from: a, to: b, on: map) ? 0 : 1
                }
            }
            #expect(blocked == 0, "\(width)x\(height) level \(level) \(rule)")
        }
    }

    @Test func `E-SIGHT-2 a flat map with the line on the ground sees every pair`() throws {
        // Heights 0: the line lies on the ground, level with it at every edge it crosses.
        for subdivisions in [1, 4, 1024] {
            let rule = try SightRule(subdivisions: subdivisions, eye: 0, target: 0)
            for level in [0, 1, 255] {
                let map = try LevelMap(width: 7, height: 5, levels: [Int](repeating: level, count: 35))
                let cells = SightOracle.cells(of: map)
                for a in cells {
                    for b in cells {
                        #expect(try rule.isClear(from: a, to: b, on: map), "\(a) \(b) level \(level)")
                    }
                }
            }
        }
    }

    // MARK: E-SIGHT-2, controls

    @Test func `E-SIGHT-2 control walking one axis only fails the transposed map`() throws {
        let control = SightRule.Controls(bothAxes: false)
        var random = SplitMix64(seed: 0x1380_0202)
        var different = 0
        for _ in 0..<1000 {
            let test = try Case(&random)
            let turned = test.rule.clear(
                from: SightOracle.transposed(test.a), to: SightOracle.transposed(test.b), on: try SightOracle.transposed(test.map),
                controls: control)
            different += turned == test.rule.clear(from: test.a, to: test.b, on: test.map, controls: control) ? 0 : 1
        }
        #expect(different > 0)
        // A wall across a column is seen by the walk across i and missed on the transposed map.
        let rule = try Self.quarters()
        let wall = try SightOracle.map(["010"])
        #expect(!rule.clear(from: Self.at(0, 0), to: Self.at(2, 0), on: wall, controls: control))
        #expect(rule.clear(from: Self.at(0, 0), to: Self.at(0, 2), on: try SightOracle.transposed(wall), controls: control))
        #expect(!rule.clear(from: Self.at(0, 0), to: Self.at(0, 2), on: try SightOracle.transposed(wall)))
    }

    @Test func `E-SIGHT-2 control with unequal heights some pair is seen from one end only`() throws {
        // The worked case: down from the cliff is clear, back up is not.
        let rule = try Self.quarters()
        let open = try SightOracle.map(["2000", "0000", "0000", "0000"])
        #expect(try rule.isClear(from: Self.at(0, 0), to: Self.at(3, 2), on: open))
        #expect(try !rule.isClear(from: Self.at(3, 2), to: Self.at(0, 0), on: open))
        // And among the seeded cases of the property, with the heights left unequal.
        var random = SplitMix64(seed: 0x1380_0201)
        var oneWay = 0
        for _ in 0..<1000 {
            let test = try Case(&random)
            oneWay += try test.isClear == test.rule.isClear(from: test.b, to: test.a, on: test.map) ? 0 : 1
        }
        #expect(oneWay > 0)
    }

    @Test func `E-SIGHT-2 raising the source's own cell can block a clear line`() throws {
        // The eye's height is above its cell's ground: raising the cell raises the eye and the cliff under it.
        let rule = try Self.quarters()
        #expect(try rule.isClear(from: Self.at(0, 0), to: Self.at(1, 0), on: SightOracle.map(["00"])))
        #expect(try !rule.isClear(from: Self.at(0, 0), to: Self.at(1, 0), on: SightOracle.map(["10"])))
        // Raising the eye on that cliff clears it again: 1 + 1.5 over 0.25, at the edge 1.375 over ground 1.
        #expect(try SightRule(subdivisions: 4, eye: 6, target: 1).isClear(from: Self.at(0, 0), to: Self.at(1, 0), on: SightOracle.map(["10"])))
    }
}
