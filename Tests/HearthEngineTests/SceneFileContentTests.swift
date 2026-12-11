import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// What scene file version 11 writes of a tile layer and of a hit mask, before any JSON: a snapshot's tiles as a
/// palette and runs (E-SER-5; one spelling for one set of tiles, E-SER-3) and a mask's flags as packed bits
/// (E-SER-6).
@Suite struct SceneFileContentTests {
    // MARK: A mask's bits

    /// The mask of `width` by `height` that is opaque where `opaque` says, made as a consumer makes one: from
    /// an image's alpha.
    static func mask(width: Int, height: Int, _ opaque: (Int, Int) -> Bool) throws -> HitMask {
        HitMask(alphaOf: try expectedImage(width: width, height: height) { x, y in opaque(x, y) ? .white : nil })
    }

    /// The flags of `mask` packed here, from its public face: row by row, eight a byte, the first in the byte's
    /// most significant bit.
    static func packed(_ mask: HitMask) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: (mask.width * mask.height + 7) / 8)
        for y in 0..<mask.height {
            for x in 0..<mask.width where mask.isOpaque(x: x, y: y) {
                let index = y * mask.width + x
                bytes[index / 8] |= UInt8(128 >> (index % 8))
            }
        }
        return bytes
    }

    @Test func `E-SER-6 a mask's flags pack and unpack over 1000 seeded masks`() throws {
        var random = SplitMix64(seed: 0x4845_0145)
        var padded = 0
        for _ in 0..<1000 {
            let width = Int.random(in: 1...20, using: &random), height = Int.random(in: 1...20, using: &random)
            let flags = (0..<width * height).map { _ in random.next() % 3 != 0 }
            let mask = try Self.mask(width: width, height: height) { x, y in flags[y * width + x] }
            let bits = mask.packedBits
            // A fixed length, and each flag where the format says: row-major, the first in the top bit.
            #expect(bits.count == (width * height + 7) / 8 && bits == Self.packed(mask))
            for index in flags.indices {
                let set = (bits[index / 8] << UInt8(index % 8)) & 0x80 != 0
                #expect(set == flags[index])
            }
            // The round trip, by value.
            let back = try #require(HitMask(width: width, height: height, packedBits: bits))
            #expect(back == mask && back.width == width && back.height == height)
            #expect((0..<width * height).allSatisfy { back.isOpaque(x: $0 % width, y: $0 / width) == flags[$0] })
            // One byte short and one long are no mask's bytes.
            #expect(HitMask(width: width, height: height, packedBits: Array(bits.dropLast())) == nil)
            #expect(HitMask(width: width, height: height, packedBits: bits + [0]) == nil)
            // The bits past the last flag are 0, and a mask with one of them set is refused: each of them.
            let unused = bits.count * 8 - width * height
            #expect(unused >= 0 && unused < 8 && bits[bits.count - 1] & UInt8((1 << unused) - 1) == 0)
            for bit in 0..<unused {
                var set = bits
                set[set.count - 1] |= UInt8(1 << bit)
                #expect(HitMask(width: width, height: height, packedBits: set) == nil, "\(width)x\(height) bit \(bit)")
                padded += 1
            }
            // The last flag itself may be set: it is no padding.
            var last = bits
            last[last.count - 1] |= UInt8(1 << unused)
            #expect(HitMask(width: width, height: height, packedBits: last)?.isOpaque(x: width - 1, y: height - 1) == true)
        }
        #expect(padded > 2000)
    }

    @Test func `E-SER-6 a mask of eight flags has no unused bit and one of nine has seven`() throws {
        // Eight flags fill their byte: every bit is a flag, and none can be refused as padding.
        for byte in [UInt8(0), 1, 0x80, 0xFF, 0b0101_1010] {
            let mask = try #require(HitMask(width: 8, height: 1, packedBits: [byte]))
            #expect(mask.packedBits == [byte] && (0..<8).map { mask.isOpaque(x: $0, y: 0) } == (0..<8).map { byte & (0x80 >> UInt8($0)) != 0 })
            #expect(try #require(HitMask(width: 2, height: 4, packedBits: [byte])).packedBits == [byte])
        }
        // Nine: the ninth flag is the second byte's top bit and the seven below it stay 0.
        #expect(try #require(HitMask(width: 9, height: 1, packedBits: [0, 0x80])).isOpaque(x: 8, y: 0))
        #expect(try #require(HitMask(width: 3, height: 3, packedBits: [0xFF, 0x80])).packedBits == [0xFF, 0x80])
        #expect(HitMask(width: 9, height: 1, packedBits: [0, 0x40]) == nil && HitMask(width: 9, height: 1, packedBits: [0, 0x01]) == nil)
        #expect(HitMask(width: 9, height: 1, packedBits: [0xFF]) == nil && HitMask(width: 9, height: 1, packedBits: [0, 0, 0]) == nil)
        // One flag: one byte, its top bit.
        #expect(try #require(HitMask(width: 1, height: 1, packedBits: [0x80])).isOpaque(x: 0, y: 0))
        #expect(try #require(HitMask(width: 1, height: 1, packedBits: [0])).isOpaque(x: 0, y: 0) == false)
        #expect(HitMask(width: 1, height: 1, packedBits: [0x40]) == nil && HitMask(width: 1, height: 1, packedBits: []) == nil)
        #expect(try Self.mask(width: 1, height: 1) { _, _ in true }.packedBits == [0x80])
    }

    // MARK: A snapshot's runs

    static func randomLook(_ random: inout SplitMix64) -> Tile {
        Tile(
            at: LatticePoint(i: 0, j: 0), fill: SceneFileTests.randomFill(&random),
            crossfade: random.next() % 4 == 0 ? Tile.Crossfade(to: SceneFileTests.randomFill(&random), progress: SceneFileTests.randomFloat(&random)) : nil,
            overlay: random.next() % 4 == 0 ? SceneFileTests.randomFill(&random) : nil, desaturate: SceneFileTests.randomFloat(&random),
            dim: SceneFileTests.randomFloat(&random), cliff: random.next() % 3 == 0 ? SceneFileTests.randomFill(&random) : nil)
    }

    /// A layer over random bounds about the origin, edited up to three times: stretches along rows in a few
    /// looks, at several levels, and now and then a region cleared. Negative coordinates and chunk edges are in
    /// it; one layer in four is empty.
    static func randomLayer(_ random: inout SplitMix64) throws -> TileLayer {
        let looks = (0..<Int.random(in: 1...4, using: &random)).map { _ in randomLook(&random) }
        let levels = [0, 0, 0, 1, 3, Tile.maximumLevel]
        let bounds = GridBounds(
            i: Int.random(in: -40...(-1), using: &random)...Int.random(in: 0...40, using: &random),
            j: Int.random(in: -40...(-1), using: &random)...Int.random(in: 0...40, using: &random))
        let layer = TileLayer(bounds: bounds)
        for _ in 0..<Int.random(in: 0...3, using: &random) {
            var tiles = [Tile]()
            for _ in 0..<Int.random(in: 0...6, using: &random) {
                let j = Int.random(in: bounds.j, using: &random), start = Int.random(in: bounds.i, using: &random)
                let length = Int.random(in: 1...20, using: &random)
                // One look along the stretch, or a look a tile.
                let single = random.next() % 2 == 0 ? Int(random.next() % UInt64(looks.count)) : nil
                for i in start...min(start + length - 1, bounds.i.upperBound) {
                    var tile = looks[single ?? Int(random.next() % UInt64(looks.count))]
                    tile.at = LatticePoint(i: i, j: j)
                    tile.level = levels[Int(random.next() % UInt64(levels.count))]
                    tiles.append(tile)
                }
            }
            var cleared: GridBounds?
            if random.next() % 3 == 0 {
                let i = Int.random(in: bounds.i, using: &random), j = Int.random(in: bounds.j, using: &random)
                cleared = GridBounds(i: i...(i + 5), j: j...(j + 2))
            }
            try layer.edit(clearing: cleared, setting: tiles)
        }
        return layer
    }

    /// The tiles of `snapshot` row by row, read chunk by chunk through its public face.
    static func walked(_ snapshot: TileLayer.Snapshot) -> [Tile] {
        snapshot.chunks.flatMap { snapshot.tiles(in: $0) }.sorted { $0.at.j != $1.at.j ? $0.at.j < $1.at.j : $0.at.i < $1.at.i }
    }

    /// The tiles a content says: each run's tiles side by side from its first.
    static func tiles(of content: TileLayer.Content) -> [Tile] {
        content.runs.flatMap { run in
            run.looks.indices.map { content.palette[run.looks[$0]].tile(at: LatticePoint(i: run.at.i + $0, j: run.at.j), level: run.levels[$0]) }
        }
    }

    @Test func `E-SER-5 the runs of a snapshot are its tiles over 1000 seeded layers`() throws {
        var random = SplitMix64(seed: 0x4845_0147)
        var runs = 0, negative = 0, crossing = 0, empty = 0, raised = 0
        for number in 0..<1000 {
            let snapshot = try Self.randomLayer(&random).snapshot()
            let content = snapshot.content()
            // Expanded, the runs are the layer's tiles, in walk order: rows ascending, `i` ascending in a row.
            let expected = Self.walked(snapshot)
            #expect(Self.tiles(of: content) == expected, "layer \(number)")
            #expect(expected.count == snapshot.tileCount, "layer \(number)")
            // No run is empty, and each tile has its level.
            #expect(content.runs.allSatisfy { !$0.looks.isEmpty && $0.looks.count == $0.levels.count }, "layer \(number)")
            // Ascending and longest: the next run begins past the place after this one's last tile, or in a later row.
            for (before, after) in zip(content.runs, content.runs.dropFirst()) {
                let end = before.at.i + before.looks.count
                #expect(after.at.j > before.at.j || (after.at.j == before.at.j && after.at.i > end), "layer \(number)")
            }
            // The palette: each look once, each used, in the order the runs first name them.
            var first = [Int]()
            for look in content.runs.flatMap(\.looks) where !first.contains(look) {
                first.append(look)
            }
            #expect(first == Array(content.palette.indices) && Set(content.palette).count == content.palette.count, "layer \(number)")
            #expect(snapshot.content() == content)
            runs += content.runs.count
            negative += content.runs.filter { $0.at.i < 0 && $0.at.j < 0 }.count
            crossing += content.runs.filter { ($0.at.i >> 4) != (($0.at.i + $0.looks.count - 1) >> 4) }.count
            raised += content.runs.filter { $0.levels.contains(Tile.maximumLevel) }.count
            if content.runs.isEmpty {
                empty += 1
                #expect(content == TileLayer.Content() && snapshot.tileCount == 0, "layer \(number)")
            }
        }
        #expect(runs > 2000 && negative > 200 && crossing > 200 && empty > 100 && raised > 200, "\(runs) \(negative) \(crossing) \(empty) \(raised)")
    }

    /// The content of a new layer holding a tile of `look` at each of `points`.
    static func content(_ points: [(Int, Int)], look: (Int, Int) -> RGBA8 = { _, _ in .red }, level: (Int, Int) -> Int = { _, _ in 0 }) throws -> TileLayer.Content {
        let tiles = points.map { Tile(at: LatticePoint(i: $0.0, j: $0.1), fill: .color(look($0.0, $0.1)), level: level($0.0, $0.1)) }
        return try TileLayer(bounds: GridBounds(i: -4096...4095, j: -4096...4095)).edit(setting: tiles).content()
    }

    static func run(_ i: Int, _ j: Int, _ looks: [Int], levels: [Int]? = nil) -> TileLayer.Run {
        TileLayer.Run(at: LatticePoint(i: i, j: j), looks: looks, levels: levels ?? [Int](repeating: 0, count: looks.count))
    }

    @Test func `E-SER-5 one tile a full chunk and a run across a chunk edge`() throws {
        let red = TileLook(Tile(at: LatticePoint(i: 0, j: 0), fill: .color(.red)))
        let blue = TileLook(Tile(at: LatticePoint(i: 0, j: 0), fill: .color(.blue)))
        // Nothing: no run and no look.
        #expect(try Self.content([]) == TileLayer.Content(palette: [], runs: []))
        // One tile: one run of one.
        #expect(try Self.content([(5, 5)]) == TileLayer.Content(palette: [red], runs: [Self.run(5, 5, [0])]))
        // A full chunk: sixteen runs of sixteen, one a row.
        let full = try Self.content((0..<256).map { ($0 % 16, $0 / 16) })
        #expect(full.palette == [red] && full.runs == (0..<16).map { Self.run(0, $0, [Int](repeating: 0, count: 16)) })
        // Over a chunk's edge into its neighbour: one run of four, and of thirty-two over a whole row of two chunks.
        #expect(try Self.content([(14, 0), (15, 0), (16, 0), (17, 0)]).runs == [Self.run(14, 0, [0, 0, 0, 0])])
        #expect(try Self.content((0..<32).map { ($0, 3) }).runs == [Self.run(0, 3, [Int](repeating: 0, count: 32))])
        // The last tile of one chunk and the first of the next: one run of two; with a place between, two runs.
        #expect(try Self.content([(15, 0), (16, 0)]).runs == [Self.run(15, 0, [0, 0])])
        #expect(try Self.content([(14, 0), (16, 0)]).runs == [Self.run(14, 0, [0]), Self.run(16, 0, [0])])
        #expect(try Self.content([(15, 0), (17, 0)]).runs == [Self.run(15, 0, [0]), Self.run(17, 0, [0])])
        // Two chunks of one row with an empty one between them do not join, though each ends at its edge.
        let apart = try Self.content((0..<16).map { ($0, 0) } + (32..<48).map { ($0, 0) })
        #expect(apart.runs == [Self.run(0, 0, [Int](repeating: 0, count: 16)), Self.run(32, 0, [Int](repeating: 0, count: 16))])
        // A gap in a row is two runs.
        #expect(try Self.content([(0, 0), (1, 0), (3, 0)]).runs == [Self.run(0, 0, [0, 0]), Self.run(3, 0, [0])])
        // Below zero the edge is at -16: one run from -18, in row -1.
        #expect(try Self.content([(-18, -1), (-17, -1), (-16, -1), (-15, -1)]).runs == [Self.run(-18, -1, [0, 0, 0, 0])])
        #expect(try Self.content([(-1, 0), (0, 0)]).runs == [Self.run(-1, 0, [0, 0])])
        // Rows ascend whatever the order given, and in a row `i` ascends across the chunks.
        #expect(try Self.content([(5, 3), (0, 1), (40, 1), (-3, 1), (2, -20)]).runs
            == [Self.run(2, -20, [0]), Self.run(-3, 1, [0]), Self.run(0, 1, [0]), Self.run(40, 1, [0]), Self.run(5, 3, [0])])
        // The same tile at the end of one row and the start of the next is two runs: a run is one row's.
        #expect(try Self.content([(15, 0), (0, 1)]).runs == [Self.run(15, 0, [0]), Self.run(0, 1, [0])])
        // Looks in the order first met, and a look met again keeps its place, in another chunk too.
        let striped = try Self.content([(0, 0), (1, 0), (2, 0), (20, 0), (0, 1)]) { i, _ in i % 2 == 0 ? .blue : .red }
        #expect(striped.palette == [blue, red] && striped.runs == [Self.run(0, 0, [0, 1, 0]), Self.run(20, 0, [0]), Self.run(0, 1, [0])])
        let later = try Self.content([(17, 0), (0, 0)]) { i, _ in i == 0 ? .blue : .red }
        #expect(later.palette == [blue, red] && later.runs == [Self.run(0, 0, [0]), Self.run(17, 0, [1])])
        // Each tile's level, beside its look.
        let levels = try Self.content([(0, 0), (1, 0), (2, 0)]) { _, _ in .red } level: { i, _ in [0, 2, Tile.maximumLevel][i] }
        #expect(levels.runs == [Self.run(0, 0, [0, 0, 0], levels: [0, 2, Tile.maximumLevel])])
    }

    @Test func `E-SER-3 a layer edited in another order and across another chunk split writes the same runs`() throws {
        var random = SplitMix64(seed: 0x4845_0148)
        let looks = (0..<3).map { _ in Self.randomLook(&random) }
        // A patch over nine chunks, three looks, two tiles in three present.
        var tiles = [Tile]()
        for j in -20..<20 {
            for i in -20..<20 where random.next() % 3 != 0 {
                var tile = looks[Int(random.next() % 3)]
                tile.at = LatticePoint(i: i, j: j)
                tile.level = Int(random.next() % 3)
                tiles.append(tile)
            }
        }
        let bounds = GridBounds(i: -64...63, j: -64...63)
        let once = try TileLayer(bounds: bounds).edit(setting: tiles).content()
        #expect(Self.tiles(of: once) == tiles && once.palette.count == 3)
        // The same tiles the other way round.
        #expect(try TileLayer(bounds: bounds).edit(setting: tiles.reversed()).content() == once)
        // In sixteen edits of every sixteenth tile, and in any order.
        let stepped = TileLayer(bounds: bounds)
        for part in 0..<16 {
            try stepped.edit(setting: tiles.enumerated().filter { $0.offset % 16 == part }.map(\.element))
        }
        #expect(stepped.snapshot().content() == once && stepped.snapshot().version == 16)
        let shuffled = tiles.shuffled(using: &random)
        #expect(try TileLayer(bounds: bounds).edit(setting: shuffled).content() == once)
        // Over other tiles, in other looks, that an edit then cleared or replaced.
        let scribbled = TileLayer(bounds: bounds)
        try scribbled.edit(setting: (0..<60).map { Tile(at: LatticePoint(i: $0 - 30, j: $0 - 30), fill: .color(.red), level: 5) })
        try scribbled.edit(setting: tiles.map { tile -> Tile in
            var other = looks[0]
            other.at = tile.at
            return other
        })
        #expect(try scribbled.edit(clearing: bounds, setting: tiles).content() == once)
        // And one more tile is another content.
        let more = try TileLayer(bounds: bounds).edit(setting: tiles + [Tile(at: LatticePoint(i: 40, j: 40), fill: .color(.red))]).content()
        #expect(more != once && more.runs.count == once.runs.count + 1)
    }
}
