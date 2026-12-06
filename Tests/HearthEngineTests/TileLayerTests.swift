import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-LAYER-2, -3, -5 and -6 on the layer itself, with no frame and no device: which chunks an edit rebuilds,
/// that a version never changes once published, what a layer costs and where those bytes are accounted, and that
/// chunk-relative storage gives every lattice point back.
@Suite struct TileLayerTests {
    /// A 256x256 layer whose bounds reach below zero, so that chunks of negative coordinates are tested.
    static let bounds = GridBounds(i: -64...191, j: -64...191)

    static func tile(_ i: Int, _ j: Int, _ number: Int = 0, level: Int = 0) -> Tile {
        Tile(at: LatticePoint(i: i, j: j), fill: .color(TilePlanTests.color(number)), level: level)
    }

    /// Floor division by the chunk side, written out without a shift.
    static func floorChunk(_ value: Int) -> Int {
        value >= 0 ? value / 16 : -((-value + 15) / 16)
    }

    static func chunk(_ point: LatticePoint) -> ChunkAddress {
        ChunkAddress(i: floorChunk(point.i), j: floorChunk(point.j))
    }

    static func failure(_ body: () throws(EngineError) -> Void) -> EngineError? {
        do throws(EngineError) {
            try body()
            return nil
        } catch {
            return error
        }
    }

    /// A random tile of `bounds`: one of a few looks, levels 0 to 3, now and then a crossfade, an overlay, a cliff.
    static func randomTile(_ random: inout SplitMix64, in bounds: GridBounds) -> Tile {
        let at = LatticePoint(i: Int.random(in: bounds.i, using: &random), j: Int.random(in: bounds.j, using: &random))
        let look = Int.random(in: 0..<6, using: &random)
        return Tile(
            at: at, fill: .color(TilePlanTests.color(look)),
            crossfade: look == 4 ? Tile.Crossfade(to: .color(.blue), progress: 0.5) : nil, overlay: look == 5 ? .color(.green) : nil,
            dim: look == 3 ? 0.25 : 0, level: Int.random(in: 0...3, using: &random), cliff: look % 2 == 0 ? .color(.magenta) : nil)
    }

    // MARK: E-LAYER-2

    @Test func `E-LAYER-2 a region edit rebuilds exactly the chunks it touches`() throws {
        var random = SplitMix64(seed: 0x1A7E_0002)
        let layer = TileLayer(bounds: Self.bounds)
        var model = [LatticePoint: Tile]()
        var rebuilt = 0, cleared = 0, emptyEdits = 0
        for index in 0..<1000 {
            // A neighbourhood the edit works in, so that edits meet chunks already there; sometimes past the bounds.
            let centre = LatticePoint(i: Int.random(in: -80...200, using: &random), j: Int.random(in: -80...200, using: &random))
            var region: GridBounds?
            if Int.random(in: 0..<3, using: &random) > 0 {
                let i0 = centre.i + Int.random(in: -20...5, using: &random), j0 = centre.j + Int.random(in: -20...5, using: &random)
                region = GridBounds(i: i0...(i0 + Int.random(in: 0...40, using: &random)), j: j0...(j0 + Int.random(in: 0...40, using: &random)))
            }
            let near = GridBounds(
                i: max(centre.i - 24, Self.bounds.i.lowerBound)...min(centre.i + 24, Self.bounds.i.upperBound),
                j: max(centre.j - 24, Self.bounds.j.lowerBound)...min(centre.j + 24, Self.bounds.j.upperBound))
            let tiles = (0..<Int.random(in: 0...40, using: &random)).map { _ in Self.randomTile(&random, in: near) }
            // The model: chunks present before, the region's chunks among them, and every set tile's chunk.
            let present = Set(model.keys.map(Self.chunk))
            var touched = Set(tiles.map { Self.chunk($0.at) })
            if let region {
                cleared += model.keys.filter { region.i.contains($0.i) && region.j.contains($0.j) }.count
                let inside = present.filter { address in
                    let lowI = address.i * 16, lowJ = address.j * 16
                    return region.i.overlaps(lowI...(lowI + 15)) && region.j.overlaps(lowJ...(lowJ + 15))
                        && Self.bounds.i.overlaps(region.i) && Self.bounds.j.overlaps(region.j)
                }
                touched.formUnion(inside)
                model = model.filter { !(region.i.contains($0.key.i) && region.j.contains($0.key.j)) }
            }
            for tile in tiles {
                model[tile.at] = tile
            }
            let before = layer.rebuilds, version = layer.snapshot().version
            let snapshot = try layer.edit(clearing: region, setting: tiles)
            #expect(layer.rebuilds - before == touched.count, "edit \(index)")
            #expect(snapshot.version == version + (touched.isEmpty ? 0 : 1), "edit \(index)")
            #expect(Set(snapshot.chunks) == Set(model.keys.map(Self.chunk)) && snapshot.tileCount == model.count, "edit \(index)")
            #expect(snapshot.maxLevel == (model.values.map(\.level).max() ?? 0))
            rebuilt += touched.count
            emptyEdits += touched.isEmpty ? 1 : 0
            if index % 100 == 99 {
                #expect(model.allSatisfy { snapshot.tile(at: $0.key) == $0.value }, "edit \(index)")
            }
        }
        #expect(layer.rebuilds == rebuilt && rebuilt > 2000 && cleared > 1000 && emptyEdits > 5, "\(rebuilt) \(cleared) \(emptyEdits)")
        // The layer reads back the model whole, chunk by chunk.
        let snapshot = layer.snapshot()
        let read = snapshot.chunks.flatMap { snapshot.tiles(in: $0) }
        #expect(read.count == model.count && read.allSatisfy { model[$0.at] == $0 })
    }

    @Test func `E-LAYER-2 a refused edit rebuilds nothing`() throws {
        let layer = TileLayer(bounds: Self.bounds)
        try layer.edit(setting: [Self.tile(0, 0, 1), Self.tile(20, 20, 2)])
        let before = layer.snapshot()
        var dimmed = Self.tile(3, 3)
        dimmed.dim = .nan
        let cases: [([Tile], TileLayerFault)] = [
            ([Self.tile(1, 1), dimmed], .tile(index: 1, .valueNotFinite("dim"))),
            ([Self.tile(1, 1), Self.tile(2, 2), Self.tile(3, 3, level: 256)], .tile(index: 2, .levelOutOfRange(256))),
            ([Self.tile(3, 3, level: -1)], .tile(index: 0, .levelOutOfRange(-1))),
            ([Self.tile(1, 1), Self.tile(192, 0)], .outsideBounds(index: 1)),
            ([Self.tile(-65, 5)], .outsideBounds(index: 0)),
        ]
        for (tiles, fault) in cases {
            #expect(Self.failure { () throws(EngineError) in try layer.edit(clearing: Self.bounds, setting: tiles) } == .invalidLayerEdit(fault))
            #expect(layer.rebuilds == 2 && layer.snapshot() == before && layer.snapshot().version == 1)
            #expect(layer.snapshot().tile(at: LatticePoint(i: 0, j: 0)) == Self.tile(0, 0, 1) && layer.snapshot().tile(at: LatticePoint(i: 1, j: 1)) == nil)
        }
        #expect(EngineError.invalidLayerEdit(.outsideBounds(index: 1)).description == "layer edit refused: tile 1 is outside the layer's bounds")
        #expect(TileLayerFault.tile(index: 2, .levelOutOfRange(256)).description == "tile 2: its level 256 is outside 0...255")
    }

    @Test func `E-LAYER-2 edits at chunk boundaries`() throws {
        let layer = TileLayer(bounds: Self.bounds)
        func rebuilds(clearing region: GridBounds? = nil, _ tiles: [Tile]) throws -> Int {
            let before = layer.rebuilds
            try layer.edit(clearing: region, setting: tiles)
            return layer.rebuilds - before
        }
        // One tile: one chunk; the last tile of a chunk and the first of the next are two chunks.
        let one = try rebuilds([Self.tile(15, 15)])
        #expect(one == 1)
        #expect(try rebuilds([Self.tile(16, 16)]) == 1)
        #expect(layer.snapshot().chunks == [ChunkAddress(i: 0, j: 0), ChunkAddress(i: 1, j: 1)])
        // A region of one chunk, and one across the corner of four, two of which hold a tile.
        #expect(try rebuilds([Self.tile(0, 0), Self.tile(15, 0)]) == 1)
        #expect(try rebuilds(clearing: GridBounds(i: 0...15, j: 0...15), []) == 1)
        #expect(layer.snapshot().chunks == [ChunkAddress(i: 1, j: 1)])
        try layer.edit(setting: [Self.tile(15, 15), Self.tile(16, 15), Self.tile(15, 16)])
        #expect(try rebuilds(clearing: GridBounds(i: 15...16, j: 15...16), []) == 4)
        #expect(layer.snapshot().tileCount == 0 && layer.snapshot().chunks.isEmpty)
        // Below zero the chunk is the one rounded down.
        #expect(try rebuilds([Self.tile(-1, -1)]) == 1)
        #expect(layer.snapshot().chunks == [ChunkAddress(i: -1, j: -1)] && ChunkAddress(i: -1, j: -1).origin == LatticePoint(i: -16, j: -16))
        #expect(try rebuilds([Self.tile(-16, -17)]) == 1 && layer.snapshot().chunks == [ChunkAddress(i: -1, j: -2), ChunkAddress(i: -1, j: -1)])
        // Nothing touched: no rebuild and the same version.
        let version = layer.snapshot().version
        #expect(try rebuilds([]) == 0 && layer.snapshot().version == version)
        #expect(try rebuilds(clearing: GridBounds(i: 100...150, j: 100...150), []) == 0 && layer.snapshot().version == version)
        #expect(try rebuilds(clearing: GridBounds(i: 500...600, j: 0...5), []) == 0 && layer.snapshot().version == version)
        #expect(try rebuilds(clearing: GridBounds(i: -16...0, j: 500...600), []) == 0 && layer.snapshot().version == version)
        // The same tile set twice: a rebuild each time, and a new version each time.
        #expect(try rebuilds([Self.tile(40, 40, 9)]) == 1)
        #expect(try rebuilds([Self.tile(40, 40, 9)]) == 1 && layer.snapshot().version == version + 2)
        // Two tiles on one point: the later wins.
        #expect(try rebuilds([Self.tile(41, 40, 1), Self.tile(41, 40, 2)]) == 1 && layer.snapshot().tile(at: LatticePoint(i: 41, j: 40)) == Self.tile(41, 40, 2))
        // The last tile of a chunk cleared: one rebuild, and the chunk is gone.
        try layer.edit(clearing: GridBounds(i: 41...41, j: 40...40))
        #expect(layer.snapshot().chunks.contains(ChunkAddress(i: 2, j: 2)))
        #expect(try rebuilds(clearing: GridBounds(i: 40...40, j: 40...40), []) == 1 && !layer.snapshot().chunks.contains(ChunkAddress(i: 2, j: 2)))
        // A region that only partly meets the bounds clears the part inside.
        try layer.edit(setting: [Self.tile(191, 191)])
        #expect(try rebuilds(clearing: GridBounds(i: 191...400, j: 191...400), []) == 1 && layer.snapshot().tile(at: LatticePoint(i: 191, j: 191)) == nil)
    }

    // MARK: E-LAYER-3

    @Test func `E-LAYER-3 snapshots compare by version`() async throws {
        let layer = TileLayer(bounds: Self.bounds)
        let first = try layer.edit(setting: [Self.tile(1, 1)])
        let again = layer.snapshot()
        #expect(first == again && first.hashValue == again.hashValue && Set([first, again]).count == 1)
        let second = try layer.edit(setting: [Self.tile(1, 1)])
        #expect(second != first && second.version == 2 && first.version == 1)
        // The same tiles in another layer are another snapshot.
        let other = TileLayer(bounds: Self.bounds)
        #expect(try other.edit(setting: [Self.tile(1, 1)]) != first)
        // A snapshot crosses to a task and back unchanged, while the layer goes on.
        let task = Task.detached { first }
        try layer.edit(clearing: Self.bounds)
        let returned = await task.value
        #expect(returned == first && returned.tile(at: LatticePoint(i: 1, j: 1)) == Self.tile(1, 1) && layer.snapshot().tileCount == 0)
    }

    @Test func `E-LAYER-3 a refused edit publishes no version`() throws {
        let layer = TileLayer(bounds: Self.bounds)
        let before = try layer.edit(setting: [Self.tile(5, 5)])
        #expect(Self.failure { () throws(EngineError) in try layer.edit(clearing: Self.bounds, setting: [Self.tile(500, 0)]) } != nil)
        #expect(layer.snapshot() == before && layer.snapshot().version == 1 && layer.snapshot().tileCount == 1)
    }

    // MARK: E-LAYER-5

    @Test func `E-LAYER-5 layer bytes appear in the library's total`() async throws {
        let (library, _) = TextureLibrary.fake()
        _ = try await library.load("a", from: try TextureLibraryTests.flat(.red))
        _ = try await library.load("b", from: try TextureLibraryTests.flat(.blue))
        #expect(library.usage.bytes == 128 && library.usage.layerBytes == 0)
        var layer: TileLayer? = TileLayer(bounds: Self.bounds, accountedIn: library)
        let empty = try #require(layer).bytes
        #expect(library.usage.bytes == 128 + empty && library.usage.layerBytes == empty)
        try layer?.edit(setting: (0..<40).map { Self.tile($0, $0 / 2, $0) })
        let edited = try #require(layer).bytes
        #expect(edited > empty && library.usage.bytes == 128 + edited && library.usage.layerBytes == edited)
        // A second layer adds its own.
        var second: TileLayer? = TileLayer(bounds: Self.bounds, accountedIn: library)
        try second?.edit(setting: [Self.tile(0, 0)])
        let both = edited + (try #require(second).bytes)
        #expect(library.usage.bytes == 128 + both && library.usage.layerBytes == both)
        // Released, a layer's bytes leave the account; the textures' stay.
        layer = nil
        #expect(library.usage.layerBytes == (try #require(second).bytes))
        second = nil
        #expect(library.usage.bytes == 128 && library.usage.layerBytes == 0 && library.usage.residentCount == 2)
    }

    @Test func `E-LAYER-5 an empty 4096x4096 layer costs at most 1 MB`() throws {
        let layer = TileLayer(bounds: GridBounds(i: 0...4095, j: 0...4095))
        #expect(layer.bytes <= 1_048_576 && layer.bytes == TileLayer.layerOverhead)
        // And empty again after a tile was set and cleared.
        try layer.edit(setting: [Self.tile(4095, 4095)])
        #expect(layer.bytes > TileLayer.layerOverhead)
        try layer.edit(clearing: layer.bounds)
        #expect(layer.snapshot().chunks.isEmpty && layer.bytes <= 1_048_576)
    }

    @Test func `E-LAYER-5 storage is sparse`() throws {
        let layer = TileLayer(bounds: GridBounds(i: 0...4095, j: 0...4095))
        let empty = layer.bytes
        // One tile far out: one chunk, of one cell array, one level array and one look.
        try layer.edit(setting: [Self.tile(4095, 4095)])
        let chunk = TileLayer.chunkOverhead + 256 * 2 + 256 + MemoryLayout<TileLook>.stride
        #expect(layer.snapshot().chunks == [ChunkAddress(i: 255, j: 255)])
        #expect(layer.bytes >= empty + chunk && layer.bytes <= empty + chunk + 64 * MemoryLayout<TileLook>.stride + 256, "\(layer.bytes) for \(empty) and \(chunk)")
        // A full 256x256 map: 256 chunks.
        let full = TileLayer(bounds: GridBounds(i: 0...255, j: 0...255))
        try full.edit(setting: (0..<65_536).map { Self.tile($0 % 256, $0 / 256, $0 % 3, level: $0 % 4) })
        #expect(full.snapshot().chunks.count == 256 && full.snapshot().tileCount == 65_536 && full.snapshot().maxLevel == 3)
        // Three looks to a chunk, each chunk's arrays and the table's entries; capacities round up a little.
        #expect(full.bytes > 256 * (chunk + 2 * MemoryLayout<TileLook>.stride), "\(full.bytes)")
        #expect(full.bytes < TileLayer.layerOverhead + 256 * (chunk + 8 * MemoryLayout<TileLook>.stride + 128), "\(full.bytes)")
        // Cleared whole, back to an empty layer's bytes.
        try full.edit(clearing: full.bounds)
        try layer.edit(clearing: GridBounds(i: 4095...4095, j: 4095...4095))
        #expect(full.snapshot().chunks.isEmpty && layer.bytes == empty && full.bytes <= empty + 256 * 16)
    }

    @Test func `E-LAYER-5 a texture that does not fit beside the layers evicts textures or is refused`() async throws {
        // Room for the layer and two pages of 64 bytes.
        let probe = TileLayer(bounds: Self.bounds)
        try probe.edit(setting: [Self.tile(0, 0)])
        let budget = probe.bytes + 128
        let (library, _) = TextureLibrary.fake(budget: budget)
        let layer = TileLayer(bounds: Self.bounds, accountedIn: library)
        try layer.edit(setting: [Self.tile(0, 0)])
        #expect(layer.bytes == probe.bytes)
        _ = try await library.load("a", from: try TextureLibraryTests.flat(.red))
        _ = try await library.load("b", from: try TextureLibraryTests.flat(.blue))
        _ = try TextureLibraryTests.plan(library, [TextureLibraryTests.quad("b")])
        #expect(library.usage.bytes == budget && library.usage.residentCount == 2)
        // A third page does not fit beside the layer: the least recently used texture goes, the layer stays.
        _ = try await library.load("c", from: try TextureLibraryTests.flat(.green))
        #expect(library.info("a") == nil && library.info("b") != nil && library.info("c") != nil)
        #expect(library.usage.bytes == budget && library.usage.layerBytes == layer.bytes)
        // A page larger than what the layer leaves is refused, evicting nothing; the error names that room.
        await #expect(throws: EngineError.textureOverBudget(id: "big", bytes: 256, budget: 128)) {
            _ = try await library.load("big", from: try TextureLibraryTests.flat(.white, 8, 8))
        }
        #expect(library.info("b") != nil && library.info("c") != nil && library.usage.layerBytes == layer.bytes)
        // An edit that grows the layer past the budget is applied; the next load evicts to make room.
        try layer.edit(setting: (0..<16).map { Self.tile(-64 + $0 * 16, 0, $0) })
        #expect(library.usage.bytes > budget && library.usage.layerBytes == layer.bytes && layer.snapshot().chunks.count == 16)
        // Fifteen more chunks leave no room for a page: a load is refused, and the textures already there stay. The
        // layers outgrew the budget, so the room the error names is 0, not negative.
        #expect(budget - layer.bytes < 0)
        await #expect(throws: EngineError.textureOverBudget(id: "d", bytes: 64, budget: 0)) {
            _ = try await library.load("d", from: try TextureLibraryTests.flat(.red))
        }
        #expect(library.usage.layerBytes == layer.bytes && library.info("b") != nil && library.info("c") != nil)
        // Cleared again, the layer gives the room back.
        try layer.edit(clearing: Self.bounds)
        #expect(layer.bytes == TileLayer.layerOverhead)
        _ = try await library.load("d", from: try TextureLibraryTests.flat(.red))
        #expect(library.usage.bytes <= budget && library.info("d") != nil)
    }

    @Test func `E-LAYER-5 accounting edges`() async throws {
        // Without a library a layer accounts in itself only.
        let alone = TileLayer(bounds: Self.bounds)
        try alone.edit(setting: [Self.tile(0, 0)])
        #expect(alone.bytes > TileLayer.layerOverhead)
        // A purge releases textures and no layer bytes.
        let (library, _) = TextureLibrary.fake()
        _ = try await library.load("a", from: try TextureLibraryTests.flat(.red))
        let layer = TileLayer(bounds: Self.bounds, accountedIn: library)
        try layer.edit(setting: [Self.tile(0, 0)])
        #expect(library.purge(.all) == 64)
        #expect(library.usage.bytes == layer.bytes && library.usage.layerBytes == layer.bytes && library.usage.residentCount == 0)
        // The palette's bytes: a chunk of 256 looks against a chunk of one.
        let many = TileLayer(bounds: Self.bounds), one = TileLayer(bounds: Self.bounds)
        try many.edit(setting: (0..<256).map { Self.tile($0 % 16, $0 / 16, $0) })
        try one.edit(setting: (0..<256).map { Self.tile($0 % 16, $0 / 16, 7) })
        #expect(many.bytes - one.bytes >= 255 * MemoryLayout<TileLook>.stride, "\(many.bytes) and \(one.bytes)")
        #expect(many.snapshot().tileCount == 256 && one.snapshot().tileCount == 256)
        // An edit's bytes are in the account as soon as the edit returns.
        try layer.edit(setting: (0..<64).map { Self.tile($0 * 3, 0, $0) })
        #expect(library.usage.layerBytes == layer.bytes)
        // An edit that changes nothing posts the same bytes.
        let bytes = layer.bytes
        try layer.edit(clearing: GridBounds(i: 180...190, j: 180...190))
        #expect(layer.bytes == bytes && library.usage.layerBytes == bytes)
    }

    @Test func `Perf E-LAYER-5 a one-tile edit rebuilds one chunk and a layer costs its chunks`() throws {
        // E-LAYER-2's one chunk for one tile, E-LAYER-5's bytes of an empty 4096x4096 layer and of a full 256x256 one.
        let empty = TileLayer(bounds: GridBounds(i: 0...4095, j: 0...4095))
        try empty.edit(setting: [Self.tile(100, 100)])
        let rebuilt = empty.rebuilds
        try empty.edit(clearing: empty.bounds)
        let full = TileLayer(bounds: GridBounds(i: 0...255, j: 0...255))
        try full.edit(setting: (0..<65_536).map { Self.tile($0 % 256, $0 / 256, $0 % 3, level: $0 % 4) })
        print("PERF layer.chunks_rebuilt_one_tile_edit \(rebuilt) chunks count")
        print("PERF layer.bytes_empty_4096 \(empty.bytes) bytes count")
        print("PERF layer.bytes_full_256 \(full.bytes) bytes count")
        #expect(rebuilt == 1 && empty.bytes <= 1_048_576 && full.snapshot().chunks.count == 256)
    }

    // MARK: E-LAYER-6

    @Test func `E-LAYER-6 a tile outside the layer's bounds is refused`() throws {
        let layer = TileLayer(bounds: GridBounds(i: 0...4095, j: 0...4095))
        for point in [(4096, 0), (-1, 0), (0, Int.max), (0, 4096), (Int.min, 0)] {
            #expect(Self.failure { () throws(EngineError) in try layer.edit(setting: [Self.tile(0, 0), Self.tile(point.0, point.1)]) } == .invalidLayerEdit(.outsideBounds(index: 1)), "\(point)")
        }
        // The corners of the bounds are inside.
        try layer.edit(setting: [Self.tile(0, 0), Self.tile(4095, 0), Self.tile(0, 4095), Self.tile(4095, 4095)])
        #expect(layer.snapshot().tileCount == 4 && layer.snapshot().chunks.count == 4 && layer.rebuilds == 4)
    }

    @Test func `E-LAYER-6 chunk-relative storage gives every lattice point back`() throws {
        var random = SplitMix64(seed: 0x1A7E_0006)
        let limit = GridBounds.limit
        let layer = TileLayer(bounds: GridBounds(i: -limit...limit, j: -limit...limit))
        var stored = [LatticePoint: Tile]()
        for index in 0..<1000 {
            // Over the whole range, and near zero where the rounding of negatives shows.
            let range = index % 2 == 0 ? -limit...limit : -40...40
            let point = LatticePoint(i: Int.random(in: range, using: &random), j: Int.random(in: range, using: &random))
            let address = ChunkAddress(containing: point)
            #expect(address == Self.chunk(point), "\(point)")
            let local = (i: point.i - address.origin.i, j: point.j - address.origin.j)
            #expect((0..<16).contains(local.i) && (0..<16).contains(local.j), "\(point)")
            #expect(LatticePoint(i: address.origin.i + local.i, j: address.origin.j + local.j) == point)
            let tile = Self.tile(point.i, point.j, index, level: index % 4)
            try layer.edit(setting: [tile])
            stored[point] = tile
            #expect(layer.snapshot().tile(at: point) == tile, "\(point)")
        }
        let snapshot = layer.snapshot()
        #expect(stored.allSatisfy { snapshot.tile(at: $0.key) == $0.value } && snapshot.tileCount == stored.count)
        #expect(snapshot.tile(at: LatticePoint(i: 3, j: 900)) == nil && snapshot.tiles(in: ChunkAddress(i: 1, j: 9999)).isEmpty)
        // The extreme ends: the chunk of the largest and the least coordinate.
        #expect(ChunkAddress(containing: LatticePoint(i: limit, j: -limit)) == ChunkAddress(i: limit / 16, j: -limit / 16))
        #expect(ChunkAddress(containing: LatticePoint(i: .max, j: .min)) == ChunkAddress(i: Int.max >> 4, j: Int.min >> 4))
        // The chunk order is row by row.
        #expect(ChunkAddress(i: 5, j: 0) < ChunkAddress(i: 0, j: 1) && ChunkAddress(i: 0, j: 1) < ChunkAddress(i: 1, j: 1))
        #expect(!(ChunkAddress(i: 1, j: 1) < ChunkAddress(i: 1, j: 1)))
        #expect(snapshot.chunks == snapshot.chunks.sorted() && snapshot.chunks.count == Set(stored.keys.map(Self.chunk)).count)
    }
}
