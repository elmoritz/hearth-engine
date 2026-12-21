import Testing

@testable import HearthEngine
@testable import HearthHarness

/// `FrameDescription.textureIDs`: the one walk of every texture a frame names (E-RPT-14, HE-167).
@Suite struct FrameTexturesTests {
    static let bounds = GridBounds(i: 0...40, j: 0...40)

    static func layer(_ tiles: [Tile], clearing: GridBounds? = nil) throws -> TileLayer.Snapshot {
        let layer = TileLayer(bounds: bounds)
        try layer.edit(setting: tiles)
        if let clearing { try layer.edit(clearing: clearing) }
        return layer.snapshot()
    }

    /// The fills of a tile, in the walk's order.
    static func fills(of tile: Tile) -> [Quad.Fill] {
        [tile.fill] + [tile.crossfade?.to, tile.overlay, tile.cliff].compactMap { $0 }
    }

    /// The textures a frame names, the slow way: every quad, every sprite layer and insert, every loose tile and
    /// every tile of every layer read one by one; the first occurrence of each name kept.
    static func bruteForce(_ frame: FrameDescription) -> [TextureID] {
        var fills = frame.quads.map(\.fill)
        for sprite in frame.sprites {
            for element in sprite.stack {
                if case .layer(let layer) = element { fills.append(layer.fill) }
            }
            fills += sprite.inserts.map(\.layer.fill)
        }
        fills += frame.tiles.flatMap(fills(of:))
        for snapshot in frame.tileLayers + frame.overlayLayers {
            for address in snapshot.chunks {
                fills += snapshot.tiles(in: address).flatMap(fills(of:))
            }
        }
        var ids = [TextureID]()
        for fill in fills {
            switch fill {
            case .color: continue
            case .texture(let id), .region(let id, _, _):
                if !ids.contains(id) { ids.append(id) }
            }
        }
        return ids
    }

    // MARK: E-RPT-14

    @Test func `E-RPT-14 textureIDs names every texture a frame names once in the order first named`() throws {
        let ground = try Self.layer([
            Tile(at: LatticePoint(i: 20, j: 0), fill: .texture("g2")),
            Tile(at: LatticePoint(i: 1, j: 0), fill: .texture("g1"), overlay: .texture("t1")),
        ])
        let overlay = try Self.layer([
            Tile(
                at: LatticePoint(i: 0, j: 0), fill: .color(.red), crossfade: Tile.Crossfade(to: .texture("o1"), progress: 0),
                overlay: .color(.white), level: 2, cliff: .region("o2", "cell", .linear))
        ])
        let frame = FrameDescription(
            quads: [
                Quad(x: 0, y: 0, width: 1, height: 1, color: .red), Quad(x: 0, y: 0, width: 1, height: 1, texture: "q"),
                Quad(x: 0, y: 0, width: 1, height: 1, texture: "r", region: "cell"),
            ],
            sprites: [
                Sprite(
                    rect: PixelRect(x: 0, y: 0, width: 1, height: 1), stack: [.slot("x"), .layer(SpriteLayer(fill: .texture("s1")))],
                    inserts: [Sprite.Insert(slot: "x", layer: SpriteLayer(fill: .region("s2", "cell", .nearest)))])
            ],
            tiles: [
                Tile(
                    at: LatticePoint(i: 0, j: 0), fill: .texture("t1"), crossfade: Tile.Crossfade(to: .texture("t2"), progress: 0.5),
                    overlay: .texture("t3"), level: 1, cliff: .texture("t4")),
                Tile(at: LatticePoint(i: 1, j: 0), fill: .texture("q"), cliff: .texture("t5")),
            ],
            tileLayers: [ground], overlayLayers: [overlay])
        // The layer's chunk (0, 0) before (1, 0): g1 then g2, whatever order they were set in.
        #expect(frame.textureIDs.map(\.name) == ["q", "r", "s1", "s2", "t1", "t2", "t3", "t4", "t5", "g1", "g2", "o1", "o2"])
        #expect(frame.textureIDs == Self.bruteForce(frame))
    }

    @Test func `E-RPT-14 textureIDs of a frame with no texture is empty`() throws {
        #expect(FrameDescription().textureIDs.isEmpty)
        let colours = try Self.layer([
            Tile(
                at: LatticePoint(i: 3, j: 3), fill: .color(.red), crossfade: Tile.Crossfade(to: .color(.white), progress: 1),
                overlay: .color(.white), level: 1, cliff: .color(.red))
        ])
        let frame = FrameDescription(
            quads: [Quad(x: 0, y: 0, width: 1, height: 1, color: .red)],
            sprites: [Sprite(rect: PixelRect(x: 0, y: 0, width: 1, height: 1), layers: [SpriteLayer(fill: .color(.white))])],
            bars: [Bar(anchor: .world(WorldPoint(x: 0, y: 0)), rect: PixelRect(x: 0, y: 0, width: 4, height: 1), fraction: 0.5, fill: .red)],
            tiles: [Tile(at: LatticePoint(i: 0, j: 0), fill: .color(.red))],
            tileLayers: [try Self.layer([]), colours], overlayLayers: [colours])
        #expect(frame.textureIDs.isEmpty)
    }

    @Test func `E-RPT-14 a look an edit cleared is no longer named`() throws {
        let tiles = [
            Tile(at: LatticePoint(i: 0, j: 0), fill: .texture("kept")),
            Tile(at: LatticePoint(i: 1, j: 0), fill: .texture("cleared"), overlay: .texture("cleared/overlay")),
            // Another chunk, cleared whole: the chunk goes.
            Tile(at: LatticePoint(i: 30, j: 30), fill: .texture("gone")),
        ]
        let before = FrameDescription(tileLayers: [try Self.layer(tiles)])
        #expect(before.textureIDs.map(\.name) == ["kept", "cleared", "cleared/overlay", "gone"])
        let after = FrameDescription(tileLayers: [try Self.layer(tiles, clearing: GridBounds(i: 1...40, j: 0...40))])
        #expect(after.textureIDs.map(\.name) == ["kept"])
    }

    @Test func `E-RPT-14 textureIDs is every tile's texture in walk order first occurrence kept`() throws {
        var random = SplitMix64(seed: 0x167)
        func fill() -> Quad.Fill {
            let number = Int.random(in: 0..<8, using: &random)
            switch Int.random(in: 0..<3, using: &random) {
            case 0: return .color(RGBA8(UInt8(number), 0, 0))
            case 1: return .texture(TextureID("t\(number)"))
            default: return .region(TextureID("t\(number)"), "r", .linear)
            }
        }
        func maybe() -> Quad.Fill? {
            Bool.random(using: &random) ? fill() : nil
        }
        func tile() -> Tile {
            let at = LatticePoint(i: Int.random(in: 0...40, using: &random), j: Int.random(in: 0...40, using: &random))
            let crossfade = maybe().map { Tile.Crossfade(to: $0, progress: 0.5) }
            return Tile(at: at, fill: fill(), crossfade: crossfade, overlay: maybe(), level: Int.random(in: 0...2, using: &random), cliff: maybe())
        }
        func layers() throws -> [TileLayer.Snapshot] {
            try (0..<Int.random(in: 0...2, using: &random)).map { _ in
                let tiles = (0..<Int.random(in: 0...6, using: &random)).map { _ in tile() }
                var clearing: GridBounds?
                if Bool.random(using: &random) {
                    let i = Int.random(in: 0...40, using: &random), j = Int.random(in: 0...40, using: &random)
                    clearing = GridBounds(i: i...min(40, i + 20), j: j...min(40, j + 20))
                }
                return try Self.layer(tiles, clearing: clearing)
            }
        }
        var named = 0
        for _ in 0..<1000 {
            let quads = (0..<Int.random(in: 0...3, using: &random)).map { _ in Quad(rect: PixelRect(x: 0, y: 0, width: 1, height: 1), fill: fill()) }
            let sprites = (0..<Int.random(in: 0...2, using: &random)).map { _ in
                Sprite(
                    rect: PixelRect(x: 0, y: 0, width: 1, height: 1), stack: [.layer(SpriteLayer(fill: fill())), .slot("s")],
                    inserts: (0..<Int.random(in: 0...1, using: &random)).map { _ in Sprite.Insert(slot: "s", layer: SpriteLayer(fill: fill())) })
            }
            let loose = (0..<Int.random(in: 0...3, using: &random)).map { _ in tile() }
            let frame = FrameDescription(quads: quads, sprites: sprites, tiles: loose, tileLayers: try layers(), overlayLayers: try layers())
            let ids = frame.textureIDs
            #expect(ids == Self.bruteForce(frame))
            #expect(Set(ids).count == ids.count)
            #expect(frame.textureIDs == ids)
            named += ids.count
        }
        // The generator reaches frames that name textures, not only empty ones.
        #expect(named > 1000)
    }
}
