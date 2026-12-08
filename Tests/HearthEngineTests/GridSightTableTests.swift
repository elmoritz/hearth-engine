import HearthHarness
import Testing

@testable import HearthGrid

/// E-SIGHT-3: a sight table per source cell, in source order whatever the visiting order, with a stable digest.
@Suite struct GridSightTableTests {
    static func at(_ i: Int, _ j: Int) -> LatticePoint {
        LatticePoint(i: i, j: j)
    }

    /// The fixture of the pinned digest: a terraced map, its raised cells as sources row by row, and a row of
    /// low cells and two more as targets, seen in quarter levels from half a level up to a quarter.
    struct Fixture {
        var map: LevelMap
        var rule: SightRule
        var sources: [LatticePoint]
        var targets: [LatticePoint]

        init(_ rows: [String] = ["001200", "011210", "000000", "310013", "000200"]) throws {
            map = try SightOracle.map(rows)
            rule = try SightRule(subdivisions: 4, eye: 2, target: 1)
            // The cells the unchanged fixture has raised, so a changed level changes the map and nothing else.
            sources = [(2, 0), (3, 0), (1, 1), (2, 1), (3, 1), (4, 1), (0, 3), (1, 3), (4, 3), (5, 3), (3, 4)].map { LatticePoint(i: $0.0, j: $0.1) }
            targets = (0..<6).map { LatticePoint(i: $0, j: 2) } + [LatticePoint(i: 5, j: 4), LatticePoint(i: 0, j: 4)]
        }

        var table: SightTable {
            get throws { try SightTable(map: map, rule: rule, sources: sources, targets: targets) }
        }
    }

    /// A seeded table's input: a map, a rule, distinct sources in a seeded order and targets that may repeat.
    static func input(_ random: inout SplitMix64) throws -> Fixture {
        var fixture = try Fixture()
        let width = Int.random(in: 1...9, using: &random)
        let height = Int.random(in: 1...9, using: &random)
        fixture.map = try SightOracle.map(&random, width: width, height: height, levels: 0...3)
        fixture.rule = try GridSightTests.rule(&random)
        let cells = SightOracle.cells(of: fixture.map).shuffled(using: &random)
        fixture.sources = Array(cells.prefix(Int.random(in: 0...cells.count, using: &random)))
        fixture.targets = (0..<Int.random(in: 0...12, using: &random)).map { _ in cells[Int.random(in: 0..<cells.count, using: &random)] }
        return fixture
    }

    /// The rows a table must hold, from the oracle: per source, in order, every target the oracle finds clear.
    static func expectedRows(_ fixture: Fixture) -> [SightTable.Row] {
        fixture.sources.map { source in
            let level = fixture.map.levels[source.j * fixture.map.width + source.i]
            var sightings = [SightTable.Sighting]()
            for (index, target) in fixture.targets.enumerated()
            where SightOracle.isClear(from: source, to: target, on: fixture.map, rule: fixture.rule) {
                let di = target.i - source.i
                let dj = target.j - source.j
                sightings.append(
                    SightTable.Sighting(
                        target: index, distanceSquared: di * di + dj * dj,
                        levelsAbove: level - fixture.map.levels[target.j * fixture.map.width + target.i]))
            }
            return SightTable.Row(source: source, level: level, sightings: sightings)
        }
    }

    static func fault(_ fixture: Fixture) -> SightFault? {
        do throws(SightFault) {
            _ = try SightTable(map: fixture.map, rule: fixture.rule, sources: fixture.sources, targets: fixture.targets)
            return nil
        } catch {
            return error
        }
    }

    /// FNV-1a 64 of `integers`, each as the eight bytes of its `Int64`, least significant first: written out
    /// here, apart from the library's.
    static func fnv(_ integers: [Int]) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for integer in integers {
            var bytes = Int64(integer).littleEndian
            withUnsafeBytes(of: &bytes) { buffer in
                for byte in buffer {
                    hash ^= UInt64(byte)
                    hash = hash &* 0x100_0000_01b3
                }
            }
        }
        return hash
    }

    /// The integers a table's digest is taken over, in order.
    static func integers(of table: SightTable) -> [Int] {
        var out = [table.targets.count]
        for target in table.targets {
            out += [target.i, target.j]
        }
        out.append(table.rows.count)
        for row in table.rows {
            out += [row.source.i, row.source.j, row.level, row.sightings.count]
            for sighting in row.sightings {
                out += [sighting.target, sighting.distanceSquared, sighting.levelsAbove]
            }
        }
        return out
    }

    // MARK: happy

    @Test func `E-SIGHT-3 rows come in source order and hold what isClear says`() throws {
        let fixture = try Fixture()
        let table = try fixture.table
        #expect(table.targets == fixture.targets)
        #expect(table.rows.map(\.source) == fixture.sources)
        #expect(table.rows == Self.expectedRows(fixture))
        // The fixture is neither blind nor open: some source sees some target and misses another.
        #expect(table.rows.contains { !$0.sightings.isEmpty && $0.sightings.count < fixture.targets.count })

        var random = SplitMix64(seed: 0x1380_0301)
        var sightings = 0
        for _ in 0..<100 {
            let input = try Self.input(&random)
            let table = try input.table
            #expect(table.targets == input.targets)
            #expect(table.rows == Self.expectedRows(input), "\(input)")
            for row in table.rows {
                #expect(row.sightings.map(\.target) == row.sightings.map(\.target).sorted())
                sightings += row.sightings.count
            }
        }
        #expect(sightings > 100)
    }

    @Test func `E-SIGHT-3 a sighting holds the index the squared distance and the level difference`() throws {
        // The source on its cliff misses the cell under it and sees the one after, two tiles on and a level down.
        let down = try SightTable(
            map: SightOracle.map(["100"]), rule: SightRule(subdivisions: 4, eye: 2, target: 1), sources: [Self.at(0, 0)],
            targets: [Self.at(1, 0), Self.at(2, 0)])
        #expect(down.rows == [SightTable.Row(source: Self.at(0, 0), level: 1, sightings: [SightTable.Sighting(target: 1, distanceSquared: 4, levelsAbove: 1)])])
        // A target that stands higher: the difference is negative. Diagonal: the squares of both axes add.
        let up = try SightTable(
            map: SightOracle.map(["00", "02"]), rule: SightRule(subdivisions: 4, eye: 12, target: 1), sources: [Self.at(0, 0)],
            targets: [Self.at(1, 1), Self.at(0, 0)])
        #expect(
            up.rows[0].sightings == [
                SightTable.Sighting(target: 0, distanceSquared: 2, levelsAbove: -2),
                SightTable.Sighting(target: 1, distanceSquared: 0, levelsAbove: 0),
            ])
        #expect(up.rows[0].level == 0)
    }

    @Test func `E-SIGHT-3 any visiting order gives the same table and digest`() throws {
        var random = SplitMix64(seed: 0x1380_0302)
        let fixture = try Fixture()
        let table = try fixture.table
        var orders = Set<[Int]>()
        for _ in 0..<100 {
            let order = Array(fixture.sources.indices).shuffled(using: &random)
            orders.insert(order)
            let visited = try SightTable(
                map: fixture.map, rule: fixture.rule, sources: fixture.sources, targets: fixture.targets, visiting: order)
            #expect(visited == table, "\(order)")
            #expect(visited.digest == table.digest, "\(order)")
            #expect(visited.hashValue == table.hashValue)
        }
        #expect(orders.count > 90)
        // And on seeded tables, one shuffle each.
        for _ in 0..<100 {
            let input = try Self.input(&random)
            let order = Array(input.sources.indices).shuffled(using: &random)
            let visited = try SightTable(map: input.map, rule: input.rule, sources: input.sources, targets: input.targets, visiting: order)
            #expect(try visited == input.table)
            #expect(try visited.digest == input.table.digest)
        }
    }

    @Test func `E-SIGHT-3 the digest is pinned for the fixture map and is FNV-1a of the table's integers`() throws {
        let table = try Fixture().table
        // Pinned: the same constant in every test process, which a digest through `Hasher` (seeded per process)
        // could not equal. The value was also computed outside this repository, by a script that clips each
        // line against every cell and takes FNV-1a of the integers below.
        #expect(table.digest == 0x9b14_1ca0_6b16_62d7)
        #expect(table.digest == Self.fnv(Self.integers(of: table)))
        var random = SplitMix64(seed: 0x1380_0303)
        for _ in 0..<100 {
            let table = try Self.input(&random).table
            #expect(table.digest == Self.fnv(Self.integers(of: table)))
        }
    }

    @Test func `E-SIGHT-3 the digest of integers is FNV-1a of their little-endian bytes`() {
        // Values computed outside this repository, from the algorithm's definition.
        #expect(StableDigest().value == 0xcbf2_9ce4_8422_2325)
        var digest = StableDigest()
        for integer in [1, 3, -2] {
            digest.add(integer)
        }
        #expect(digest.value == 0x7a7b_b6ad_ca42_77be)
        #expect(Self.fnv([1, 3, -2]) == 0x7a7b_b6ad_ca42_77be)
        // The order of the integers and of an integer's bytes both count.
        #expect(Self.fnv([3, 1, -2]) != digest.value)
        var shifted = StableDigest()
        shifted.add(1 << 8)
        var one = StableDigest()
        one.add(1)
        #expect(shifted.value != one.value)
        #expect(shifted.value == Self.fnv([256]))
        var extremes = StableDigest()
        extremes.add(Int.min)
        extremes.add(Int.max)
        #expect(extremes.value == Self.fnv([Int.min, Int.max]))
    }

    @Test func `E-SIGHT-3 one level changed changes the digest`() throws {
        let fixture = try Fixture()
        let table = try fixture.table
        var changed = 0
        var same = 0
        for index in fixture.map.levels.indices {
            for level in 0...3 where level != fixture.map.levels[index] {
                var levels = fixture.map.levels
                levels[index] = level
                var other = fixture
                other.map = try LevelMap(width: fixture.map.width, height: fixture.map.height, levels: levels)
                let otherTable = try other.table
                if otherTable == table {
                    same += 1
                    #expect(otherTable.digest == table.digest)
                } else {
                    changed += 1
                    #expect(otherTable.digest != table.digest, "cell \(index) at level \(level)")
                }
            }
        }
        // A source's or a target's own level is in the table, so most changes show; a far corner's need not.
        #expect(changed >= fixture.sources.count * 3)
        #expect(changed + same == fixture.map.levels.count * 3)
    }

    // MARK: unhappy

    @Test func `E-SIGHT-3 control rows kept in visiting order fail the shuffle`() throws {
        var random = SplitMix64(seed: 0x1380_0302)
        let fixture = try Fixture()
        let table = try fixture.table
        var different = 0
        for _ in 0..<100 {
            let order = Array(fixture.sources.indices).shuffled(using: &random)
            let visited = try SightTable(
                map: fixture.map, rule: fixture.rule, sources: fixture.sources, targets: fixture.targets, visiting: order,
                slotted: false)
            #expect(visited.rows.map(\.source) == order.map { fixture.sources[$0] })
            if order != Array(fixture.sources.indices) {
                different += 1
                #expect(visited != table, "\(order)")
                #expect(visited.digest != table.digest, "\(order)")
            }
        }
        #expect(different > 90)
        // Visited in the order given, the control is the table.
        let inOrder = try SightTable(
            map: fixture.map, rule: fixture.rule, sources: fixture.sources, targets: fixture.targets,
            visiting: Array(fixture.sources.indices), slotted: false)
        #expect(inOrder == table)
    }

    @Test func `E-SIGHT-3 a cell off the map and a source named twice are typed faults`() throws {
        var fixture = try Fixture()
        #expect(Self.fault(fixture) == nil)
        let off = Self.at(6, 0)
        fixture.sources.append(off)
        #expect(Self.fault(fixture) == .offMap(off))
        fixture = try Fixture()
        fixture.targets.insert(Self.at(0, -1), at: 0)
        #expect(Self.fault(fixture) == .offMap(Self.at(0, -1)))
        fixture = try Fixture()
        fixture.sources.append(fixture.sources[3])
        #expect(Self.fault(fixture) == .duplicateSource(fixture.sources[3]))
        // The sources are judged first and in order: the first fault among them is named, before any target's.
        fixture = try Fixture()
        fixture.targets = [Self.at(-1, -1)]
        fixture.sources = [Self.at(0, 0), Self.at(9, 9), Self.at(0, 0)]
        #expect(Self.fault(fixture) == .offMap(Self.at(9, 9)))
        fixture.sources = [Self.at(0, 0), Self.at(0, 0), Self.at(9, 9)]
        #expect(Self.fault(fixture) == .duplicateSource(Self.at(0, 0)))
        fixture.sources = [Self.at(0, 0)]
        #expect(Self.fault(fixture) == .offMap(Self.at(-1, -1)))
        // A cell may be a source and a target.
        fixture.targets = [Self.at(0, 0)]
        #expect(Self.fault(fixture) == nil)
    }

    // MARK: edge

    @Test func `E-SIGHT-3 a table without sources or without targets`() throws {
        var fixture = try Fixture()
        fixture.sources = []
        var table = try fixture.table
        #expect(table.rows.isEmpty && table.targets == fixture.targets)
        #expect(table.digest == Self.fnv(Self.integers(of: table)))

        fixture = try Fixture()
        fixture.targets = []
        table = try fixture.table
        #expect(table.rows.map(\.source) == fixture.sources)
        #expect(table.rows.filter { !$0.sightings.isEmpty } == [])

        fixture.sources = []
        table = try fixture.table
        #expect(table.rows.isEmpty && table.targets.isEmpty)
        // FNV-1a of two zero counts, sixteen zero bytes: computed outside this repository.
        #expect(table.digest == 0x8820_1fb9_60ff_6465)
    }

    @Test func `E-SIGHT-3 a source that sees nothing has a row without sightings`() throws {
        // A pit: every line out of it meets the wall around it.
        let map = try SightOracle.map(["333", "303", "333"])
        let table = try SightTable(
            map: map, rule: SightRule(subdivisions: 4, eye: 2, target: 1), sources: [Self.at(1, 1), Self.at(0, 0)],
            targets: [Self.at(0, 0), Self.at(2, 1), Self.at(1, 2)])
        #expect(table.rows[0] == SightTable.Row(source: Self.at(1, 1), level: 0, sightings: []))
        // The rim sees itself and, over the pit, the rest of the rim.
        #expect(table.rows[1].sightings.map(\.target) == [0, 1, 2])
    }

    @Test func `E-SIGHT-3 the row at a source is its row and nil for any other cell`() throws {
        let fixture = try Fixture()
        let table = try fixture.table
        for (index, source) in fixture.sources.enumerated() {
            #expect(table.row(at: source) == table.rows[index])
            #expect(table.row(at: source)?.source == source)
        }
        #expect(table.row(at: Self.at(0, 0)) == nil)
        #expect(table.row(at: Self.at(0, 2)) == nil)
        #expect(table.row(at: Self.at(-1, 0)) == nil)
        #expect(table.row(at: Self.at(6, 5)) == nil)
    }

    @Test func `E-SIGHT-3 a target named twice is two sightings`() throws {
        let table = try SightTable(
            map: SightOracle.map(["000"]), rule: SightRule(subdivisions: 4, eye: 2, target: 1), sources: [Self.at(0, 0)],
            targets: [Self.at(2, 0), Self.at(1, 0), Self.at(2, 0)])
        #expect(
            table.rows[0].sightings == [
                SightTable.Sighting(target: 0, distanceSquared: 4, levelsAbove: 0),
                SightTable.Sighting(target: 1, distanceSquared: 1, levelsAbove: 0),
                SightTable.Sighting(target: 2, distanceSquared: 4, levelsAbove: 0),
            ])
    }
}
