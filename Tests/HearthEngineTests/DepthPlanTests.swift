import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// HE-147 on the frame plan, with no device: the depth a raised frame's tiles carry (E-ELEV-4), the ground's depth
/// writes and the batches (E-PASS-3), the one ground order across the groups (E-LAYER-1, -9) and the tile query
/// that follows it (E-PICK-3). A flat frame plans as it always did (E-ELEV-3).
@Suite struct DepthPlanTests {
    typealias Instance = FramePlan.Instance

    static let target = RenderTarget(width: 512, height: 512)

    static func plan(
        _ frame: FrameDescription, options: RenderOptions = RenderOptions(), table: TextureTable = LayerPlanTests.table, recording: Bool = false
    ) throws(EngineError) -> FramePlan {
        try FramePlan(frame: frame, target: target, options: options, table: table, recording: recording)
    }

    static func failure(_ frame: FrameDescription, table: TextureTable = .empty) -> EngineError? {
        do throws(EngineError) {
            _ = try plan(frame, table: table)
            return nil
        } catch {
            return error
        }
    }

    static var noDepth: RenderOptions {
        var options = RenderOptions()
        options.controls.tileDepth = false
        return options
    }

    /// A seeded terraced map of up to 5 by 5 tiles at a random base: levels 0 to 3 with at least one raised tile,
    /// each tile now and then with a crossfade or an overlay.
    static func map(_ random: inout SplitMix64) -> [Tile] {
        let width = Int.random(in: 1...5, using: &random), height = Int.random(in: 1...5, using: &random)
        let base = LatticePoint(i: Int.random(in: -4096...4096, using: &random), j: Int.random(in: -4096...4096, using: &random))
        var tiles = [Tile]()
        for j in 0..<height {
            for i in 0..<width {
                let n = tiles.count
                tiles.append(Tile(
                    at: LatticePoint(i: base.i + i, j: base.j + j), fill: .color(TilePlanTests.color(n)),
                    crossfade: Int.random(in: 0..<3, using: &random) == 0 ? Tile.Crossfade(to: .color(.blue), progress: 0.5) : nil,
                    overlay: Int.random(in: 0..<3, using: &random) == 0 ? .color(RGBA8(0, 64, 0, 128)) : nil,
                    level: Int.random(in: 0...3, using: &random), cliff: .color(.red)))
            }
        }
        tiles[Int.random(in: 0..<tiles.count, using: &random)].level = Int.random(in: 1...3, using: &random)
        return tiles
    }

    // MARK: E-ELEV-4

    @Test func `E-ELEV-4 the depth range maps every walked vertex into 0 to 1 with the nearer smaller`() throws {
        var random = SplitMix64(seed: 0xE1E7_0004)
        var shared = 0, layered = 0
        for index in 0..<1000 {
            let projection = try ElevationPlanTests.anyProjection(index, &random)
            let tiles = Self.map(&random)
            let plan = try Self.plan(FrameDescription(projection: projection, tiles: tiles), recording: true)
            let range = try #require(plan.depthRange, "case \(index)")
            // Every vertex of every top and face, with its depth along the view direction.
            var vertices = [(depth: Double, z: Float)]()
            for tile in tiles {
                for level in 0...tile.level {
                    let corners = FramePlan.corners(of: tile.at, on: projection, level: level, depth: range)
                    for (index, offset) in projection.outline.enumerated() {
                        let point = GridPoint(i: Double(tile.at.i + offset.i), j: Double(tile.at.j + offset.j), h: Double(level))
                        vertices.append((projection.depth(of: point), corners.depth(index)))
                    }
                }
            }
            // In 0...1 but for the last bits of a sum, the nearest at 0 and the farthest at 1.
            let zs = vertices.map(\.z)
            #expect(zs.allSatisfy { $0 >= -1e-6 && $0 <= 1 + 1e-6 }, "case \(index)")
            #expect(abs(zs.min() ?? 1) <= 1e-6 && abs((zs.max() ?? 0) - 1) <= 1e-6, "case \(index)")
            // Monotone: a nearer vertex is never farther.
            let sorted = vertices.sorted { $0.depth > $1.depth }
            #expect(zip(sorted, sorted.dropFirst()).allSatisfy { $0.z <= $1.z }, "case \(index)")
            // Independent of the order the tiles were submitted in, value for value.
            let shuffled = try Self.plan(FrameDescription(projection: projection, tiles: tiles.shuffled(using: &random)))
            #expect(shuffled.depthRange == range)
            // One lattice point at one level is one bit pattern, whichever tile has it: the shared edge along i.
            for tile in tiles {
                guard let next = tiles.first(where: { $0.at == LatticePoint(i: tile.at.i + 1, j: tile.at.j) && $0.level == tile.level }) else { continue }
                let a = FramePlan.corners(of: tile.at, on: projection, level: tile.level, depth: range)
                let b = FramePlan.corners(of: next.at, on: projection, level: next.level, depth: range)
                #expect(a.depth(1).bitPattern == b.depth(0).bitPattern && a.depth(2).bitPattern == b.depth(3).bitPattern)
                shared += 1
            }
            // A layer is drawn on its ground's four depths.
            for (number, outcomes) in (plan.trace?.tiles ?? []).enumerated() {
                guard case .drawn(let ground, _, _) = outcomes.first else { continue }
                let blended = outcomes.suffix((tiles[number].crossfade == nil ? 0 : 1) + (tiles[number].overlay == nil ? 0 : 1))
                for case .drawn(let draw, _, _) in blended {
                    #expect(plan.places[draw].depth == plan.places[ground].depth && plan.places[draw].depth != nil)
                    #expect(!plan.draws[draw].writesDepth && plan.draws[ground].writesDepth)
                    layered += 1
                }
            }
        }
        #expect(shared > 500 && layered > 1000, "\(shared) shared edges, \(layered) layers")
        // Known numbers: on the (48, 28) diamond a level is a unit of depth, as is a lattice step along i + j.
        let diamond = try CorpusProjection.diamond48x28.grid()
        let pair = [Tile(at: LatticePoint(i: 0, j: 0), fill: .color(.red), level: 1), Tile(at: LatticePoint(i: 1, j: 0), fill: .color(.red))]
        let known = try #require(try Self.plan(FrameDescription(projection: diamond, tiles: pair)).depthRange)
        #expect(known == FramePlan.DepthRange(nearest: 2, farthest: 0) && known.z(of: 2) == 0 && known.z(of: 0) == 1 && known.z(of: 1.5) == 0.25)
        #expect(FramePlan.corners(of: LatticePoint(i: 0, j: 0), on: diamond, level: 1, depth: known).depth == SIMD4(0.5, 0.25, 0, 0.25))
    }

    @Test func `E-ELEV-4 a depth range that is not finite or has no extent plans no depth`() throws {
        #expect(FramePlan.DepthRange(nearest: 1, farthest: 0) != nil)
        for (nearest, farthest) in [(1.0, 1.0), (0, 1), (.nan, 0), (1, .nan), (.infinity, 0), (1, -.infinity), (Double.greatestFiniteMagnitude, -Double.greatestFiniteMagnitude)] {
            #expect(FramePlan.DepthRange(nearest: nearest, farthest: farthest) == nil, "\(nearest) \(farthest)")
        }
        // The next number past equal ends is a range; on the far side of it none.
        #expect(FramePlan.DepthRange(nearest: 1.0.nextUp, farthest: 1) != nil && FramePlan.DepthRange(nearest: 1, farthest: 1.0.nextUp) == nil)
        // A raised layer whose raised tile is culled orders the frame; on a projection without a height vector the
        // flat tiles it keeps have no extent of depth, and the frame plans none.
        let flat = try GridProjection(i: WorldVector(x: 32, y: 0), j: WorldVector(x: 0, y: 32))
        let layer = try LayerPlanTests.snapshot([
            Tile(at: LatticePoint(i: 0, j: 0), fill: .color(.red)), Tile(at: LatticePoint(i: 1, j: 0), fill: .color(.green)),
            Tile(at: LatticePoint(i: 900, j: 900), fill: .color(.blue), level: 2),
        ])
        let plan = try Self.plan(FrameDescription(projection: flat, tileLayers: [layer]))
        #expect(layer.maxLevel == 2 && plan.draws.count == 2 && plan.picking.order != nil)
        #expect(plan.depthRange == nil && plan.places.allSatisfy { $0.depth == nil } && plan.draws.allSatisfy { !$0.writesDepth })
        #expect(FramePlan.depthRange(ground: [], loose: [], on: flat) == nil)
    }

    @Test func `E-ELEV-4 an instance with corner depths is never a silhouette or a bar`() throws {
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 200, y: 60))
        let tiles = ElevationGPUTests.stepTiles().enumerated().map { n, tile -> Tile in
            var dressed = tile
            dressed.overlay = n % 2 == 0 ? .color(RGBA8(0, 64, 0, 128)) : nil
            return dressed
        }
        let overlay = try LayerPlanTests.snapshot([Tile(at: LatticePoint(i: 2, j: 2), fill: .color(RGBA8(64, 0, 0, 128)), level: 1)])
        let sprites = [
            Sprite(rect: PixelRect(x: 10, y: 10, width: 8, height: 8), layers: [SpriteLayer(fill: .color(.red))], mode: .silhouette(.blue)),
            Sprite(rect: PixelRect(x: 30, y: 10, width: 8, height: 8), layers: [SpriteLayer(fill: .color(.green))]),
        ]
        let bars = [Bar(anchor: .world(WorldPoint(x: 50, y: 50)), rect: PixelRect(x: 0, y: 0, width: 20, height: 4), fraction: 0.4, fill: .green, track: .red)]
        let quads = [Quad(x: 0, y: 0, width: 4, height: 4, color: .red), Quad(x: 0, y: 0, width: 4, height: 4, color: RGBA8(0, 0, 64, 64), blend: .premultipliedOver)]
        let frame = FrameDescription(quads: quads, sprites: sprites, bars: bars, projection: projection, tiles: tiles, overlayLayers: [overlay])
        let plan = try Self.plan(frame)
        let without = try Self.plan(frame, options: Self.noDepth)
        let instances = plan.instances, before = without.instances
        #expect(plan.depthRange != nil && without.depthRange == nil && instances.count == before.count)
        var depths = 0
        for (index, (instance, old)) in zip(instances, before).enumerated() {
            if instance.flags & Instance.depth != 0 {
                depths += 1
                // A tile's draw: boxed, never a silhouette or a bar, its depths in `flat` where it held zero.
                #expect(instance.flags & (Instance.silhouette | Instance.bar) == 0 && instance.flags & Instance.boxed != 0, "instance \(index)")
                #expect(old.flat == .zero && instance.flat == plan.places[index].depth && instance.flags == old.flags | Instance.depth)
            } else {
                // Every other instance is the instance it was, `flat` and all.
                #expect(instance == old && plan.places[index].depth == nil, "instance \(index)")
            }
        }
        // 36 tops, their faces, 18 overlays and the overlay layer's fill; not the quads, sprites or the bar.
        let faces = tiles.reduce(0) { $0 + $1.level } * 2
        #expect(depths == 36 + faces + 18 + 1 && instances.count == depths + 2 + 2 + 1)
        #expect(Instance.depth == 128 && MemoryLayout<Instance>.stride == 128)
        let silhouette = try #require(instances.firstIndex { $0.flags & Instance.silhouette != 0 })
        let bar = try #require(instances.firstIndex { $0.flags & Instance.bar != 0 })
        #expect(instances[silhouette].flat != .zero && instances[bar].flat != .zero)
    }

    @Test func `E-ELEV-4 a fill a hidden layer names is refused as before`() throws {
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 200, y: 60))
        // Tile (0, 0) at the far corner lies at level 0 behind a raised tile: its overlay is hidden, and still read.
        var tiles = ElevationGPUTests.stepTiles()
        #expect(tiles[0].at == LatticePoint(i: 0, j: 0) && tiles[0].level == 0 && tiles[7].level == 2)
        tiles[0].overlay = .texture("absent")
        #expect(Self.failure(FrameDescription(projection: projection, tiles: tiles)) == .missingTexture("absent"))
        tiles[0].overlay = .region("atlas", "cut", .linear)
        #expect(Self.failure(FrameDescription(projection: projection, tiles: tiles), table: TilePlanTests.atlas) == .invalidTile(index: 0, .regionTrimmed))
        tiles[0].overlay = .region("atlas", "a", .linear)
        #expect(Self.failure(FrameDescription(projection: projection, tiles: tiles), table: TilePlanTests.atlas) == nil)
        // A camera that takes every vertex past a Float: the first tile drawn, the farthest, is named.
        let huge = try Camera(scale: 1e300)
        #expect(Self.failure(FrameDescription(projection: projection, tiles: tiles, camera: huge), table: TilePlanTests.atlas) == .invalidTile(index: 0, .positionNotFinite))
    }

    @Test func `E-ELEV-4 progress 0 and 1, one raised tile and the highest level`() throws {
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 200, y: 400))
        var tile = Tile(at: LatticePoint(i: 1, j: 1), fill: .color(.red), crossfade: Tile.Crossfade(to: .color(.blue), progress: 0), level: 2)
        // Progress 0 draws no target: its ground alone, writing depth.
        let still = try Self.plan(FrameDescription(projection: projection, tiles: [tile]), recording: true)
        #expect(still.draws.count == 1 && still.draws[0].writesDepth && still.trace?.tiles == [[.drawn(draw: 0, shown: nil, substitute: nil), .absent(.faded)]])
        // Progress 1 is the target at full weight, tested on the ground's depth.
        tile.crossfade?.progress = 1
        let done = try Self.plan(FrameDescription(projection: projection, tiles: [tile]))
        #expect(done.draws.count == 2 && !done.draws[1].writesDepth && done.draws[1].shading.multiplier == .one && done.places[1].depth == done.places[0].depth)
        // One raised tile alone: its top at 0 at the near vertex, its range its own prism.
        let range = try #require(done.depthRange)
        #expect(range.nearest == range.farthest + 3 && done.places[0].depth?.min() == 0)
        // The highest level: 255 levels over a tile on the ground, every depth in range.
        let high = Tile(at: LatticePoint(i: 3, j: 1), fill: .color(.green), level: Tile.maximumLevel, cliff: .color(.red))
        let both = try Self.plan(FrameDescription(projection: projection, tiles: [Tile(at: LatticePoint(i: 0, j: 0), fill: .color(.red)), high]))
        let zs = both.places.compactMap(\.depth).flatMap { [$0.x, $0.y, $0.z, $0.w] }
        #expect(zs.count == 4 * (2 + 255 * 2) && zs.allSatisfy { $0 >= 0 && $0 <= 1 } && zs.min() == 0 && zs.max() == 1)
    }

    // MARK: E-PASS-3

    /// A raised frame with everything a frame holds: the 6x6 terrace with layers, opaque and blended quads, a
    /// sprite and a bar.
    static func everything(opaqueQuad: Bool = true) throws -> FrameDescription {
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 200, y: 60))
        let tiles = ElevationGPUTests.stepTiles().enumerated().map { n, tile -> Tile in
            var dressed = tile
            dressed.crossfade = n % 3 == 0 ? Tile.Crossfade(to: .color(.blue), progress: 0.5) : nil
            dressed.overlay = n % 2 == 0 ? .color(RGBA8(0, 64, 0, 128)) : nil
            return dressed
        }
        var quads = [Quad(x: 0, y: 0, width: 4, height: 4, color: RGBA8(0, 0, 64, 64), blend: .premultipliedOver)]
        if opaqueQuad { quads.insert(Quad(x: 0, y: 0, width: 4, height: 4, color: .red), at: 0) }
        return FrameDescription(
            quads: quads, sprites: [Sprite(rect: PixelRect(x: 30, y: 10, width: 8, height: 8), layers: [SpriteLayer(fill: .color(.green))])],
            bars: [Bar(anchor: .world(WorldPoint(x: 50, y: 50)), rect: PixelRect(x: 0, y: 0, width: 20, height: 4), fraction: 0.4, fill: .green)],
            projection: projection, tiles: tiles)
    }

    @Test func `E-PASS-3 on a raised frame the ground writes depth and nothing after it does`() throws {
        let plan = try Self.plan(try Self.everything(), recording: true)
        let grounds = plan.trace?.tiles.compactMap { outcomes -> Int? in
            if case .drawn(let draw, _, _) = outcomes.first { draw } else { nil }
        } ?? []
        let faces = ElevationGPUTests.stepTiles().reduce(0) { $0 + $1.level } * 2
        // Every top and face writes, and they are the first draws; nothing after them does.
        let writing = plan.draws.indices.filter { plan.draws[$0].writesDepth }
        #expect(writing == Array(0..<(36 + faces)) && grounds.count == 36 && grounds.allSatisfy { $0 < 36 + faces })
        #expect(plan.draws[..<writing.count].allSatisfy { $0.blend == .opaque })
        // Every opaque draw before every blended one, as ever.
        let firstBlended = try #require(plan.draws.firstIndex { $0.blend == .premultipliedOver })
        #expect(plan.draws[firstBlended...].allSatisfy { $0.blend == .premultipliedOver } && plan.draws[firstBlended - 1].source == .color(.red))
        #expect(plan.batches.map(\.writesDepth) == plan.batches.map { plan.draws[$0.draws.lowerBound].writesDepth })
    }

    @Test func `E-PASS-3 a raised frame gains one batch at most`() throws {
        // Ground, the opaque quad, then what is blended: three batches; the same frame flat, two.
        let raised = try Self.plan(try Self.everything())
        #expect(raised.batches.map(\.blend) == [.opaque, .opaque, .premultipliedOver] && raised.batches.map(\.writesDepth) == [true, false, false])
        var flat = try Self.everything()
        flat.tiles = flat.tiles.map { tile in
            var ground = tile
            ground.level = 0
            return ground
        }
        #expect(try Self.plan(flat).batches.map(\.blend) == [.opaque, .premultipliedOver])
        // Without the opaque quad the blend change splits where the depth write does: two.
        let alone = try Self.plan(try Self.everything(opaqueQuad: false))
        #expect(alone.batches.map(\.writesDepth) == [true, false] && alone.batches.count == 2)
        // Without depth the raised frame batches as it did before HE-147.
        #expect(try Self.plan(try Self.everything(), options: Self.noDepth).batches.count == 2)
    }

    @Test func `E-PASS-3 an opaque quad after a blended one still throws on a raised frame`() throws {
        var frame = try Self.everything()
        frame.quads.append(Quad(x: 0, y: 0, width: 2, height: 2, color: .red))
        #expect(Self.failure(frame) == .opaqueAfterBlended(index: 2))
    }

    @Test func `E-PASS-3 a flat frame writes no depth and batches as before`() throws {
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 200, y: 60))
        var frame = try Self.everything()
        frame.tiles = frame.tiles.map { tile in
            var ground = tile
            ground.level = 0
            return ground
        }
        frame.tileLayers = [try LayerPlanTests.snapshot(LayerPlanTests.map(raised: false))]
        let plan = try Self.plan(frame), reference = try Self.plan(frame, options: Self.noDepth)
        #expect(LayerPlanTests.same(plan, reference) && plan.depthRange == nil)
        #expect(plan.places.allSatisfy { $0.depth == nil } && plan.draws.allSatisfy { !$0.writesDepth } && plan.batches.allSatisfy { !$0.writesDepth })
        #expect(plan.instances.allSatisfy { $0.flags & Instance.depth == 0 })
        // A flat ground under a raised overlay layer: the overlay layer orders itself and the ground plans no depth.
        let raisedOverlay = try LayerPlanTests.snapshot([Tile(at: LatticePoint(i: 1, j: 1), fill: .color(RGBA8(64, 0, 0, 128)), level: 3)])
        frame.overlayLayers = [raisedOverlay]
        let under = try Self.plan(frame), underReference = try Self.plan(frame, options: Self.noDepth)
        #expect(under.depthRange == nil && under.places.allSatisfy { $0.depth == nil } && LayerPlanTests.same(under, underReference))
        // An empty frame, and one with a projection and nothing on it.
        #expect(try Self.plan(FrameDescription()).depthRange == nil && (try Self.plan(FrameDescription(projection: projection))).batches.isEmpty)
    }

    @Test func `E-PASS-3 batches of a raised frame partition its draws with one depth write flag each`() throws {
        var random = SplitMix64(seed: 0xE9A5_0003)
        var splits = 0
        for index in 0..<1000 {
            let count = Int.random(in: 0...40, using: &random)
            let draws = (0..<count).map { _ -> FramePlan.Draw in
                let textured = Bool.random(using: &random)
                let sampled = FramePlan.TexturedDraw(clampMin: .zero, clampMax: .one, lod: 0, linear: false, multiplyAlpha: false)
                let source: FramePlan.Source = textured ? .texture(slot: Int.random(in: 0..<20, using: &random), sampled) : .color(.red)
                return FramePlan.Draw(
                    source: source, blend: Int.random(in: 0..<4, using: &random) == 0 ? .premultipliedOver : .opaque,
                    writesDepth: Int.random(in: 0..<3, using: &random) == 0)
            }
            let limit = [1, 16][index % 2], length = index % 4 < 2 ? Int.max : Int.random(in: 1...5, using: &random)
            let batches = FramePlan.batches(of: draws, limit: limit, instancesPerDraw: length)
            // A partition of the draws in order.
            #expect(batches.flatMap { Array($0.draws) } == Array(draws.indices), "case \(index)")
            for batch in batches {
                // One blend and one depth write per batch, the batch's own.
                #expect(batch.draws.allSatisfy { draws[$0].blend == batch.blend && draws[$0].writesDepth == batch.writesDepth }, "case \(index)")
                #expect(batch.textures.count <= limit && batch.draws.count <= length)
            }
            // Maximal: two batches in a row differ in blend or depth write, or the first was full.
            for (first, second) in zip(batches, batches.dropFirst()) {
                let state = first.blend != second.blend || first.writesDepth != second.writesDepth
                var page: Int?
                if case .texture(let slot, _) = draws[second.draws.lowerBound].source { page = slot }
                let full = first.draws.count == length || (first.textures.count == limit && page.map { !first.textures.contains($0) } ?? false)
                #expect(state || full, "case \(index)")
                splits += first.writesDepth != second.writesDepth ? 1 : 0
            }
            // A function of the draws alone.
            #expect(FramePlan.batches(of: draws, limit: limit, instancesPerDraw: length) == batches)
        }
        #expect(splits > 1000)
    }

    // MARK: E-ELEV-3

    @Test func `E-ELEV-3 a flat frame's plan carries no depth whatever k is`() throws {
        for kind in CorpusProjection.allCases {
            let projection = try kind.grid(origin: WorldPoint(x: 200, y: 60))
            let tiles = ElevationGPUTests.stepTiles().map { tile -> Tile in
                var ground = tile
                ground.level = 0
                ground.overlay = .color(RGBA8(0, 64, 0, 128))
                return ground
            }
            let frame = FrameDescription(projection: projection, tiles: tiles, tileLayers: [try LayerPlanTests.snapshot(LayerPlanTests.map(raised: false))])
            let plan = try Self.plan(frame)
            #expect(plan.depthRange == nil && plan.places.allSatisfy { $0.depth == nil } && plan.batches.allSatisfy { !$0.writesDepth })
            for lift in [2.0, 0.5] {
                var other = frame
                other.projection = try ElevationGPUTests.lifted(projection, by: lift)
                let lifted = try Self.plan(other)
                #expect(LayerPlanTests.same(lifted, plan) && lifted.depthRange == nil, "\(kind) lift \(lift)")
            }
        }
    }

    // MARK: E-LAYER-1, E-LAYER-9

    @Test func `E-LAYER-1 raised tiles split between layers and loose tiles plan as the same tiles loose`() throws {
        var random = SplitMix64(seed: 0x1A7E_0147)
        var crossed = 0
        for index in 0..<1000 {
            let kind = CorpusProjection.allCases[index % 3]
            let projection = try kind.grid(origin: WorldPoint(x: 256, y: 120))
            let side = Int.random(in: 1...6, using: &random)
            let tiles = (0..<(side * side)).map { n in
                Tile(
                    at: LatticePoint(i: n % side, j: n / side), fill: .color(TilePlanTests.color(n)),
                    overlay: Int.random(in: 0..<3, using: &random) == 0 ? .color(RGBA8(0, 64, 0, 128)) : nil,
                    level: Int.random(in: 0...3, using: &random), cliff: .color(.red))
            }
            // Each tile in the first layer, the second or loose.
            let groups = tiles.map { _ in Int.random(in: 0...2, using: &random) }
            let first = tiles.indices.filter { groups[$0] == 0 }.map { tiles[$0] }, second = tiles.indices.filter { groups[$0] == 1 }.map { tiles[$0] }
            let loose = tiles.indices.filter { groups[$0] == 2 }.map { tiles[$0] }.shuffled(using: &random)
            let layered = FrameDescription(projection: projection, tiles: loose, tileLayers: [try LayerPlanTests.snapshot(first), try LayerPlanTests.snapshot(second)])
            // The same tiles loose, listed as the walk lists them: each layer row by row, then the loose ones.
            let walked = { (list: [Tile]) in list.sorted { ($0.at.j, $0.at.i) < ($1.at.j, $1.at.i) } }
            let all = FrameDescription(projection: projection, tiles: walked(first) + walked(second) + loose)
            let plan = try Self.plan(layered), expected = try Self.plan(all)
            #expect(LayerPlanTests.same(plan, expected), "case \(index)")
            #expect(plan.depthRange == expected.depthRange && plan.picking.order == expected.picking.order)
            // Where groups differ in what they hold, the one order crosses them.
            if let order = plan.picking.order, order != order.sorted(), Set(groups).count > 1 { crossed += 1 }
        }
        #expect(crossed > 500)
    }

    @Test func `E-LAYER-1 a loose tile on a layer tile's lattice point is drawn after it`() throws {
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 200, y: 60))
        let at = LatticePoint(i: 1, j: 1)
        let layer = try LayerPlanTests.snapshot([Tile(at: at, fill: .color(TilePlanTests.color(1)), level: 2)])
        let loose = [Tile(at: at, fill: .color(TilePlanTests.color(2)))]
        // Equal depth: the place decides, the layer's tile first and the loose one over it, whatever their levels.
        let plan = try Self.plan(FrameDescription(projection: projection, tiles: loose, tileLayers: [layer]))
        #expect(TilePlanTests.numbers(plan) == [1, 2] && plan.picking.order == [0, 1])
        // One tile per group, an empty layer between two, a layer that is loose tiles' only neighbour.
        let empty = try LayerPlanTests.snapshot([])
        let near = try LayerPlanTests.snapshot([Tile(at: LatticePoint(i: 2, j: 2), fill: .color(TilePlanTests.color(3)))])
        let three = try Self.plan(FrameDescription(projection: projection, tiles: loose, tileLayers: [near, empty, layer]))
        // Far to near: the tile at (1, 1) of the third group and the loose one, then the nearer (2, 2) of the first.
        #expect(TilePlanTests.numbers(three) == [1, 2, 3] && three.picking.order == [1, 2, 0])
        // E-ELEV-4's control: each group in itself and in turn.
        var grouped = RenderOptions()
        grouped.controls.groundOrderAcrossGroups = false
        #expect(TilePlanTests.numbers(try Self.plan(FrameDescription(projection: projection, tiles: loose, tileLayers: [near, empty, layer]), options: grouped)) == [3, 1, 2])
    }

    @Test func `E-LAYER-9 overlay layers keep their list order on a raised frame`() throws {
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 200, y: 60))
        var tiles = ElevationGPUTests.stepTiles()
        tiles[0].overlay = .color(RGBA8(0, 0, 0, 1))
        // Two raised overlay layers, each nearest first by its points, the second farther than the first.
        func overlay(_ base: Int, _ points: [(Int, Int, Int)]) throws -> TileLayer.Snapshot {
            try LayerPlanTests.snapshot(points.enumerated().map { n, p in
                Tile(at: LatticePoint(i: p.0, j: p.1), fill: .color(RGBA8(UInt8(base + n), 0, 0, 128)), level: p.2)
            })
        }
        let a = try overlay(10, [(4, 4, 2), (1, 1, 1), (2, 0, 0)]), b = try overlay(20, [(0, 0, 3), (5, 5, 1)])
        let plan = try Self.plan(FrameDescription(projection: projection, tiles: tiles, overlayLayers: [a, b]), recording: true)
        let reds = plan.draws.compactMap { draw -> Int? in
            if case .color(let color) = draw.source, color.g == 0, color.b == 0, color.a == 128 { Int(color.r) } else { nil }
        }
        // The first layer far to near (walked row by row: (2, 0), (1, 1), (4, 4)), then the second.
        #expect(reds == [12, 11, 10, 20, 21])
        // Every one after the ground's own blended draw, tested and writing nothing.
        let ground = try #require(plan.draws.firstIndex { $0.source == .color(RGBA8(0, 0, 0, 1)) })
        let first = try #require(plan.draws.firstIndex { $0.source == .color(RGBA8(12, 0, 0, 128)) })
        #expect(ground < first && plan.draws[first...].allSatisfy { !$0.writesDepth && $0.blend == .premultipliedOver })
        #expect(plan.places[first...].allSatisfy { $0.depth != nil })
    }

    // MARK: E-PICK-3

    /// The 6x6 terrace split across a layer and loose tiles: the layer holds the nearer half, so a raised loose
    /// tile is behind the layer's nearer tiles.
    static func split(_ projection: GridProjection) throws -> FrameDescription {
        let tiles = ElevationGPUTests.stepTiles()
        let near = tiles.filter { $0.at.i + $0.at.j >= 5 }, far = tiles.filter { $0.at.i + $0.at.j < 5 }
        return FrameDescription(projection: projection, tiles: far, tileLayers: [try LayerPlanTests.snapshot(near)])
    }

    @Test func `E-PICK-3 the query answers the nearer tile of an earlier group`() throws {
        var grouped = RenderOptions()
        grouped.controls.groundOrderAcrossGroups = false
        var random = SplitMix64(seed: 0x01C3_0147)
        var decided = 0, layered = 0
        for kind in CorpusProjection.allCases {
            var wrong = 0
            for place in ElevationGPUTests.stepCases {
                let projection = try ElevationGPUTests.stepProjection(kind, place)
                let map = ElevationGPUTests.Terrace(projection, width: 6, height: 6) { ElevationGPUTests.small[$1][$0] }
                let frame = try Self.split(projection)
                let picking = try Self.plan(frame).picking, before = try Self.plan(frame, options: grouped).picking
                for _ in 0..<600 {
                    let world = WorldPoint(x: Double.random(in: 0...256, using: &random), y: Double.random(in: 0...176, using: &random))
                    let here = map.surface(at: world)
                    // A point the scan is sure of: the same surface all around it.
                    guard ElevationGPUTests.Terrace.around(world).allSatisfy({ map.surface(at: $0) == here }) else { continue }
                    decided += 1
                    let answer = picking.tile(at: ViewPoint(x: world.x, y: world.y))
                    let expected = here.map { LatticePoint(i: $0.i, j: $0.j) }
                    #expect(answer?.at == expected && answer?.level == here.map { ElevationGPUTests.small[$0.j][$0.i] }, "\(kind) \(place) at \(world)")
                    if answer?.layer == 0 { layered += 1 }
                    // Each group ordered in itself, the far loose tiles are answered over the nearer layer.
                    if before.tile(at: ViewPoint(x: world.x, y: world.y))?.at != expected { wrong += 1 }
                }
            }
            // At some of the six placements (at zoom 2.37 the sampled points can miss every covered tile).
            #expect(wrong > 10, "\(kind): \(wrong)")
        }
        #expect(decided > 18 * 300 && layered > 18 * 50, "\(decided) decided, \(layered) on the layer")
    }

    @Test func `E-PICK-3 two groups on one lattice point answer the later one`() throws {
        let projection = try CorpusProjection.diamond48x28.grid(origin: WorldPoint(x: 200, y: 60))
        let at = LatticePoint(i: 1, j: 1)
        let layer = try LayerPlanTests.snapshot([Tile(at: at, fill: .color(.red), level: 2)])
        let picking = try Self.plan(FrameDescription(projection: projection, tiles: [Tile(at: at, fill: .color(.green))], tileLayers: [layer])).picking
        // On the ground cell the later group, the loose tile; on the raised top above it the layer's.
        let ground = projection.worldPoint(of: GridPoint(i: 1.5, j: 1.5))
        let top = projection.worldPoint(of: GridPoint(i: 1.2, j: 1.2, h: 2))
        #expect(picking.tile(at: ViewPoint(x: ground.x, y: ground.y)) == PickedTile(at: at, level: 0, layer: nil))
        #expect(picking.tile(at: ViewPoint(x: top.x, y: top.y)) == PickedTile(at: at, level: 2, layer: 0))
    }
}
