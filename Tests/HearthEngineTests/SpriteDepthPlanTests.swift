import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-ELEV-5 on the CPU (HE-155): the depth form a sprite of a raised frame is tested at, held to the test's own
/// model of the sprite in `Double` (`ElevationSpriteGPUTests.Model`), and what the plan gives the sprite range.
@Suite struct SpriteDepthPlanTests {
    typealias Model = ElevationSpriteGPUTests.Model

    static let range = FramePlan.DepthRange(nearest: 20, farthest: -20)!

    static func projection(_ kind: CorpusProjection) throws -> GridProjection {
        try ElevationPlanTests.projection(kind, origin: WorldPoint(x: 160, y: 120))
    }

    static func pixel(_ world: WorldPoint) -> SIMD2<Float> {
        SIMD2(Float(world.x), Float(world.y))
    }

    // MARK: The form against the model

    @Test func `E-ELEV-5 the depth form equals a ray sampled through the box and the card`() throws {
        var random = SplitMix64(seed: 0xE1E7_0155)
        for kind in CorpusProjection.allCases {
            let projection = try Self.projection(kind)
            let frame = FramePlan.SpriteDepthFrame(projection: projection, camera: nil, range: Self.range)
            var boxed = 0, carded = 0, flat = 0
            for _ in 0..<300 {
                let grid = GridPoint(i: .random(in: -2...4, using: &random), j: .random(in: -2...4, using: &random), h: .random(in: 0...2, using: &random))
                // Sides of 0.25 to 3 tiles, and flat boxes; a box without extent on i or j is a vertical plane the
                // sampled ray steps over, held by the screen-test row instead.
                func side(flat: Bool) -> Double { [0.25, 1, 2.5, 3, 0][Int.random(in: 0..<(flat ? 5 : 4), using: &random)] }
                let low = GridPoint(i: .random(in: -1...0.5, using: &random), j: .random(in: -1...0.5, using: &random), h: .random(in: -0.5...0.5, using: &random))
                let box = SortBox(min: low, max: GridPoint(i: low.i + side(flat: false), j: low.j + side(flat: false), h: low.h + side(flat: true)))
                if box.min.h == box.max.h { flat += 1 }
                let model = Model(grid: grid, box: box)
                let form = FramePlan.SpriteDepth.form(grid: grid, box: box, projection: projection, camera: nil, range: Self.range)
                let anchor = projection.worldPoint(of: grid)
                for _ in 0..<12 {
                    let world = WorldPoint(x: anchor.x + .random(in: -80...80, using: &random), y: anchor.y + .random(in: -120...40, using: &random))
                    // Pixels within 0.05 px of the box's silhouette are the edge's, not the model's.
                    let hit = model.sampledBox(at: world, on: projection) != nil
                    let around = [(0.05, 0.0), (-0.05, 0), (0, 0.05), (0, -0.05)].map { model.sampledBox(at: WorldPoint(x: world.x + $0.0, y: world.y + $0.1), on: projection) != nil }
                    guard around.allSatisfy({ $0 == hit }) else { continue }
                    let expected = model.sampledBox(at: world, on: projection) ?? model.card(at: world, on: projection)
                    let height = Double(form.height(at: Self.pixel(world), in: frame)) + grid.h
                    #expect(abs(height - expected) < 2e-3, "\(kind) \(grid) \(box) at \(world): \(height) against \(expected)")
                    if hit { boxed += 1 } else { carded += 1 }
                }
            }
            #expect(boxed > 300 && carded > 500 && flat > 10, "\(kind): \(boxed) boxed, \(carded) carded, \(flat) flat")
        }
    }

    @Test func `E-ELEV-5 the card rises with the art and lies flat below the foot`() throws {
        var random = SplitMix64(seed: 0xCA4D)
        for kind in CorpusProjection.allCases {
            let projection = try Self.projection(kind)
            let frame = FramePlan.SpriteDepthFrame(projection: projection, camera: nil, range: Self.range)
            let lift = -projection.k.y
            for box in [nil, SortBox(min: GridPoint(i: -0.5, j: 0, h: 0.75), max: GridPoint(i: 0.5, j: 1, h: 2))] {
                let grid = GridPoint(i: 2, j: 1, h: 1)
                let form = FramePlan.SpriteDepth.form(grid: grid, box: box, projection: projection, camera: nil, range: Self.range)
                // The foot line: the grid point, or the footprint's centre at the box's base.
                let foot = box?.min.h ?? 0
                let axis = projection.worldPoint(of: GridPoint(i: grid.i + (box.map { ($0.min.i + $0.max.i) / 2 } ?? 0), j: grid.j + (box.map { ($0.min.j + $0.max.j) / 2 } ?? 0), h: grid.h + foot))
                #expect(abs(Double(form.anchor.y) + Double(form.high.w) - axis.y) < 1e-4 && Double(form.low.w) == foot, "\(kind)")
                // Far left of any box, so the card alone: dy above the line is foot + dy / lift, below it the foot.
                var last = -Double.infinity
                for dy in stride(from: 40.0, through: -60, by: -1) {
                    let pixel = SIMD2(Float(axis.x - 300), Float(axis.y + dy))
                    let height = Double(form.height(at: pixel, in: frame))
                    let expected = dy < 0 ? foot - dy / lift : foot
                    #expect(abs(height - expected) < 1e-4, "\(kind) dy \(dy): \(height)")
                    #expect(height >= last)
                    last = height
                }
                // Monotone in the height of the pixel at any column.
                for _ in 0..<200 {
                    let x = Float(axis.x + .random(in: -300...(-200), using: &random)), y = Float(axis.y + .random(in: -60...60, using: &random))
                    #expect(form.height(at: SIMD2(x, y - 1), in: frame) >= form.height(at: SIMD2(x, y), in: frame))
                }
            }
        }
    }

    @Test func `E-ELEV-5 a boxed sprite's card meets its box at the outline edges`() throws {
        for kind in [CorpusProjection.diamond48x28, .diamond2to1] {
            let projection = try Self.projection(kind)
            let frame = FramePlan.SpriteDepthFrame(projection: projection, camera: nil, range: Self.range)
            let grid = GridPoint(i: 1, j: 1, h: 0)
            let box = SortBox(footprintI: 1, footprintJ: 1, height: 1)
            let form = FramePlan.SpriteDepth.form(grid: grid, box: box, projection: projection, camera: nil, range: Self.range)
            // The old form, the card through the grid point, for the comparison.
            var old = form
            old.low.w = 0
            old.high.w = 0
            // The box's right and left outline edges are its (1, 0) and (0, 1) corners, from its base to its top.
            for corner in [GridPoint(i: 2, j: 1, h: 0), GridPoint(i: 1, j: 2, h: 0)] {
                let outward: Float = corner.i > corner.j ? 1 : -1
                for h in [0.4, 0.6, 0.9] {
                    let edge = Self.pixel(projection.worldPoint(of: GridPoint(i: corner.i, j: corner.j, h: h)))
                    let inside = edge - SIMD2(outward * 0.01, 0), outside = edge + SIMD2(outward * 0.01, 0)
                    let span = Float(Self.range.nearest - Self.range.farthest)
                    // In depth units: no jump across the edge, where the old card, a level lower there, jumps.
                    let jump = abs(form.z(at: inside, in: frame) - form.z(at: outside, in: frame)) * span
                    let oldJump = abs(old.z(at: inside, in: frame) - old.z(at: outside, in: frame)) * span
                    #expect(jump < 4e-3, "\(kind) \(corner) h \(h): \(jump)")
                    #expect(oldJump > 0.45, "\(kind) \(corner) h \(h): \(oldJump)")
                }
            }
        }
    }

    @Test func `E-ELEV-5 a projection without a screen-y lift draws every sprite as its foot`() throws {
        // A lift along x alone: levels move the tiles sideways, and the card has no rise.
        let projection = try GridProjection(i: WorldVector(x: 24, y: 14), j: WorldVector(x: -24, y: 14), k: WorldVector(x: 10, y: 0), origin: WorldPoint(x: 120, y: 40))
        let frame = FramePlan.SpriteDepthFrame(projection: projection, camera: nil, range: Self.range)
        #expect(frame.rise == 0 && frame.along.isFinite && frame.zPerDepth.isFinite)
        let form = FramePlan.SpriteDepth.form(grid: GridPoint(i: 1, j: 1, h: 0.5), box: nil, projection: projection, camera: nil, range: Self.range)
        for dy in [-40, -1, 0, 1, 40] as [Float] {
            #expect(form.height(at: form.anchor + SIMD2(3, dy), in: frame) == 0)
            #expect(form.z(at: form.anchor + SIMD2(3, dy), in: frame).isFinite)
        }
        // And a plan with a raised tile on it gives its sprite that frame.
        let sprite = Sprite(rect: PixelRect(x: -4, y: -8, width: 8, height: 8), layers: [SpriteLayer(fill: .color(.red))], grid: GridPoint(i: 1, j: 1))
        let plan = try FramePlan(
            frame: FrameDescription(sprites: [sprite], projection: projection, tiles: [Tile(at: LatticePoint(i: 0, j: 0), fill: .color(.blue), level: 1)]),
            target: ElevationGPUTests.target, options: RenderOptions(), table: .empty)
        #expect(plan.spriteDepthFrame?.rise == 0 && plan.spriteDepths.count == 1)
    }

    @Test func `E-ELEV-5 a box axis without a view component is a screen test`() throws {
        let projection = try Self.projection(.orthogonal)
        let frame = FramePlan.SpriteDepthFrame(projection: projection, camera: nil, range: Self.range)
        #expect(frame.view.x == 0 && frame.view.y == -0.5)
        let grid = GridPoint(i: 1, j: 1)
        let form = FramePlan.SpriteDepth.form(grid: grid, box: SortBox(footprintI: 1, footprintJ: 1, height: 1), projection: projection, camera: nil, range: Self.range)
        // The box's i faces are the screen's x = 32 and x = 64 past the grid point; the ray runs along j alone.
        let face = Self.pixel(projection.worldPoint(of: GridPoint(i: 2, j: 1.5, h: 0.5)))
        #expect(form.height(at: face, in: frame) == 1)
        let past = face + SIMD2(0.01, 0)
        let card = Model(grid: grid, box: SortBox(footprintI: 1, footprintJ: 1, height: 1)).card(at: WorldPoint(x: Double(past.x), y: Double(past.y)), on: projection)
        #expect(abs(Double(form.height(at: past, in: frame)) - card) < 1e-4 && card < 0.9, "\(card)")
        // A flat box is met on its plane.
        let flat = FramePlan.SpriteDepth.form(grid: grid, box: SortBox(min: GridPoint(i: 0, j: 0, h: 0.5), max: GridPoint(i: 1, j: 1, h: 0.5)), projection: projection, camera: nil, range: Self.range)
        let over = Self.pixel(projection.worldPoint(of: GridPoint(i: 1.5, j: 1.5, h: 0.5)))
        #expect(flat.height(at: over, in: frame) == 0.5 && flat.kind == FramePlan.SpriteDepth.Kind.box.rawValue)
    }

    @Test func `E-ELEV-5 the bias keeps a sprite on its top whole and no more`() throws {
        #expect(FramePlan.SpriteDepth.bias == 1.0 / 64)
        for kind in CorpusProjection.allCases {
            let projection = try Self.projection(kind)
            let frame = FramePlan.SpriteDepthFrame(projection: projection, camera: nil, range: Self.range)
            let grid = GridPoint(i: 2, j: 3, h: 2)
            let form = FramePlan.SpriteDepth.form(grid: grid, box: nil, projection: projection, camera: nil, range: Self.range)
            // The top's depth at the grid point, as a tile corner's is computed.
            let top = Self.range.z(of: projection.depth(of: grid))
            let bias = Float(FramePlan.SpriteDepth.bias / (Self.range.nearest - Self.range.farthest))
            #expect(abs((top - form.z) - bias) < 1e-6, "\(kind): \(top - form.z)")
            // Under the foot, on the top's plane: the same bias everywhere.
            let below = form.anchor + SIMD2(2, 6)
            let onTop = projection.gridPoint(at: WorldPoint(x: Double(below.x), y: Double(below.y)), height: grid.h)
            let ground = Self.range.z(of: projection.depth(of: onTop))
            #expect(abs((ground - form.z(at: below, in: frame)) - bias) < 1e-6, "\(kind)")
        }
    }

    @Test func `E-ELEV-5 values past the clamp are held at it`() throws {
        let projection = try Self.projection(.diamond48x28)
        let limit = Float(1 << 24)
        #expect(FramePlan.SpriteDepth.narrow(Double(1 << 24)) == limit && FramePlan.SpriteDepth.narrow(-1e30) == -limit)
        #expect(FramePlan.SpriteDepth.narrow(Double(1 << 24).nextUp) == limit && FramePlan.SpriteDepth.narrow(12.5) == 12.5)
        let box = SortBox(min: GridPoint(i: -1e9, j: 0, h: 0), max: GridPoint(i: 1e9, j: 1e30, h: 1e30))
        let form = FramePlan.SpriteDepth.form(grid: GridPoint(i: 0, j: 0, h: 1e30), box: box, projection: projection, camera: nil, range: Self.range)
        let values = [form.anchor.x, form.anchor.y, form.z] + (0..<4).flatMap { [form.low[$0], form.high[$0]] }
        #expect(values.allSatisfy { $0.isFinite && abs($0) <= limit }, "\(values)")
        #expect(form.z == -limit && form.high.y == limit && form.high.z == limit && form.low.x == -limit && form.high.x == limit)
        let frame = FramePlan.SpriteDepthFrame(projection: projection, camera: nil, range: Self.range)
        #expect(form.z(at: form.anchor, in: frame) == 0)
    }

    // MARK: The plan

    static func frame(_ kind: CorpusProjection, sprites: [Sprite], camera: Camera? = nil, tiles: [Tile] = ElevationGPUTests.stepTiles()) throws -> FrameDescription {
        var frame = FrameDescription(clearColor: .black, sprites: sprites, projection: try ElevationGPUTests.stepProjection(kind, ElevationGPUTests.stepCases[0]), tiles: tiles, camera: camera)
        frame.quads = [Quad(x: 2, y: 2, width: 4, height: 4, color: RGBA8(0, 0, 90, 128), blend: .premultipliedOver)]
        frame.bars = [Bar(anchor: .grid(GridPoint(i: 2, j: 0)), rect: PixelRect(x: -10, y: -4, width: 20, height: 4), fraction: 0.3, fill: .green, track: .red)]
        return frame
    }

    static let mixed: [Sprite] = [
        Sprite(rect: PixelRect(x: -6, y: -20, width: 12, height: 20), layers: [SpriteLayer(fill: .color(.red))], order: SpriteOrder(id: 1), grid: GridPoint(i: 2.5, j: 2.5), box: SortBox(min: GridPoint(i: -0.2, j: -0.2, h: 0), max: GridPoint(i: 0.2, j: 0.2, h: 1))),
        Sprite(rect: PixelRect(x: -6, y: -20, width: 12, height: 20), layers: [SpriteLayer(fill: .color(.green)), SpriteLayer(fill: .color(.blue))], order: SpriteOrder(id: 2), grid: GridPoint(i: 0.5, j: 1.5, h: 0)),
        Sprite(rect: PixelRect(x: 10, y: 10, width: 8, height: 8), layers: [SpriteLayer(fill: .color(.white))], order: SpriteOrder(depth: 0, id: 3)),
        Sprite(rect: PixelRect(x: 4, y: 4, width: 8, height: 8), layers: [SpriteLayer(fill: .color(.black))], space: .screen),
    ]

    @Test func `E-ELEV-5 a raised frame plans a depth form for every sprite draw`() throws {
        #expect(MemoryLayout<FramePlan.SpriteDepth>.stride == 48 && MemoryLayout<FramePlan.SpriteDepthFrame>.stride == 40)
        for kind in CorpusProjection.allCases {
            for camera in [nil, try Camera(scale: 1.5, translation: ViewPoint(x: -20.25, y: 3.5), pixelsPerPoint: 2)] {
                let frame = try Self.frame(kind, sprites: Self.mixed, camera: camera)
                let plan = try FramePlan(frame: frame, target: ElevationGPUTests.target, options: RenderOptions(), table: .empty)
                let range = try #require(plan.depthRange)
                let projection = try #require(frame.projection)
                let start = try #require(plan.spriteDepthStart)
                // The range starts at the first sprite draw and runs to the last draw: the sprites, the bar, the screen sprite.
                #expect(start == plan.sprites[0].draws.lowerBound && plan.spriteDepths.count == plan.draws.count - start)
                #expect(plan.draws.indices.allSatisfy { plan.draws[$0].fragmentDepth == ($0 >= start) && !(plan.draws[$0].fragmentDepth && plan.draws[$0].writesDepth) })
                #expect(plan.spriteDepthFrame == FramePlan.SpriteDepthFrame(projection: projection, camera: camera, range: range))
                for span in plan.sprites {
                    let sprite = frame.sprites[span.sprite]
                    for draw in span.draws {
                        let form = plan.spriteDepths[draw - start]
                        guard let grid = sprite.grid else {
                            #expect(form == .nearest)
                            continue
                        }
                        let world = projection.worldPoint(of: grid)
                        let pixel = camera?.pixel(of: world) ?? (x: world.x, y: world.y)
                        #expect(form.anchor == SIMD2(Float(pixel.x), Float(pixel.y)), "\(kind)")
                        #expect(form.z == range.z(of: projection.depth(of: grid) + FramePlan.SpriteDepth.bias))
                        #expect(form.kind == (sprite.box == nil ? FramePlan.SpriteDepth.Kind.card : .box).rawValue)
                        #expect(form == .form(grid: grid, box: sprite.box, projection: projection, camera: camera, range: range))
                    }
                }
                // The bar is between the world sprites and the screen sprite, at the nearest depth.
                let barDraw = try #require(plan.sprites.last?.draws.lowerBound) - 1
                #expect(plan.spriteDepths[barDraw - start] == .nearest && plan.spriteDepths.last == .nearest)
                // The order is the order without the forms.
                var off = RenderOptions()
                off.controls.spriteDepth = false
                let plain = try FramePlan(frame: frame, target: ElevationGPUTests.target, options: off, table: .empty)
                #expect(plain.sprites == plan.sprites && plain.places == plan.places && plain.draws.map(\.source) == plan.draws.map(\.source))
                // The bytes: the instances, then the forms.
                #expect(plan.instanceBytes == plan.draws.count * 128 + plan.spriteDepths.count * 48 && plan.spriteDepthOffset == plan.draws.count * 128)
                var bytes = [UInt8](repeating: 0xAA, count: plan.instanceBytes)
                bytes.withUnsafeMutableBytes { plan.write(to: $0) }
                let written = bytes.withUnsafeBytes { raw in plan.spriteDepths.indices.map { raw.loadUnaligned(fromByteOffset: plan.spriteDepthOffset + $0 * 48, as: FramePlan.SpriteDepth.self) } }
                #expect(written == plan.spriteDepths)
            }
        }
    }

    @Test func `E-ELEV-5 a flat frame and a raised frame without a sprite on the grid plan no depth form`() throws {
        func noForm(_ plan: FramePlan, _ name: String) {
            #expect(plan.spriteDepths.isEmpty && plan.spriteDepthStart == nil && plan.spriteDepthFrame == nil, "\(name)")
            #expect(!plan.draws.contains { $0.fragmentDepth } && !plan.batches.contains { $0.fragmentDepth }, "\(name)")
            #expect(plan.instanceBytes == plan.draws.count * 128, "\(name)")
        }
        let kind = CorpusProjection.diamond48x28
        let flat = ElevationGPUTests.stepTiles().map { tile -> Tile in
            var ground = tile
            ground.level = 0
            return ground
        }
        noForm(try FramePlan(frame: try Self.frame(kind, sprites: Self.mixed, tiles: flat), target: ElevationGPUTests.target, options: RenderOptions(), table: .empty), "flat")
        noForm(try FramePlan(frame: try Self.frame(kind, sprites: Array(Self.mixed[2...])), target: ElevationGPUTests.target, options: RenderOptions(), table: .empty), "no grid sprite")
        for control in [\RenderOptions.Controls.tileDepth, \.spriteDepth] {
            var options = RenderOptions()
            options.controls[keyPath: control] = false
            noForm(try FramePlan(frame: try Self.frame(kind, sprites: Self.mixed), target: ElevationGPUTests.target, options: options, table: .empty), "\(control)")
        }
        // Sprites on the grid without area draw nothing, and leave no range.
        let empty = Self.mixed.map { sprite -> Sprite in
            var none = sprite
            none.rect.width = 0
            return none
        }
        var frame = try Self.frame(kind, sprites: empty)
        frame.bars = []
        noForm(try FramePlan(frame: frame, target: ElevationGPUTests.target, options: RenderOptions(), table: .empty), "no area")
        // And with sprites it is the plan with them alone: one batch more, where the sprites begin.
        let with = try FramePlan(frame: try Self.frame(kind, sprites: Self.mixed), target: ElevationGPUTests.target, options: RenderOptions(), table: .empty)
        var off = RenderOptions()
        off.controls.spriteDepth = false
        let without = try FramePlan(frame: try Self.frame(kind, sprites: Self.mixed), target: ElevationGPUTests.target, options: off, table: .empty)
        #expect(with.batches.count == without.batches.count + 1, "\(with.batches.count) against \(without.batches.count)")
    }

    @Test func `E-ELEV-5 a sprite refused before is refused as before on a raised frame`() throws {
        let good = Self.mixed[0]
        var noDepth = good
        noDepth.order = SpriteOrder(id: 9)
        noDepth.grid = nil
        var noOrder = good
        noOrder.order = nil
        var far = good
        far.grid = GridPoint(i: 1e38, j: 0)
        let cases: [(Sprite, SpriteFault)] = [(noDepth, .depthWithoutGrid), (noOrder, .boxWithoutOrder), (far, .rectNotFinite)]
        for (sprite, fault) in cases {
            for tiles in [ElevationGPUTests.stepTiles(), []] {
                var frame = try Self.frame(.diamond48x28, sprites: [Self.mixed[1], sprite], tiles: tiles)
                frame.bars = []
                #expect(throws: EngineError.invalidSprite(index: 1, fault)) {
                    try FramePlan(frame: frame, target: ElevationGPUTests.target, options: RenderOptions(), table: .empty)
                }
            }
        }
    }

    @Test func `E-ELEV-5 a sprite with many layers and a mirror shares one form`() throws {
        var sprite = Self.mixed[0]
        sprite.stack = [.layer(SpriteLayer(fill: .color(.red))), .layer(SpriteLayer(fill: .color(.green), kind: .glow)), .layer(SpriteLayer(fill: .color(.blue)))]
        sprite.mirrorAxis = 3
        let plan = try FramePlan(frame: try Self.frame(.diamond2to1, sprites: [sprite, Self.mixed[1]]), target: ElevationGPUTests.target, options: RenderOptions(), table: .empty)
        let span = try #require(plan.sprites.first { $0.sprite == 0 }?.draws)
        let start = try #require(plan.spriteDepthStart)
        #expect(span.count == 3)
        let forms = span.map { plan.spriteDepths[$0 - start] }
        #expect(forms.allSatisfy { $0 == forms[0] } && forms[0].kind == FramePlan.SpriteDepth.Kind.box.rawValue)
        // Unmirrored, the same form: the anchor is the grid point, not the art.
        var plain = sprite
        plain.mirrorAxis = nil
        let other = try FramePlan(frame: try Self.frame(.diamond2to1, sprites: [plain, Self.mixed[1]]), target: ElevationGPUTests.target, options: RenderOptions(), table: .empty)
        #expect(other.spriteDepths == plan.spriteDepths && other.places != plan.places)
    }

    @Test func `E-PASS-3 batches of a raised frame with sprites hold one fragment-depth flag each`() throws {
        for kind in CorpusProjection.allCases {
            let plan = try FramePlan(frame: try Self.frame(kind, sprites: Self.mixed), target: ElevationGPUTests.target, options: RenderOptions(), table: .empty)
            var next = 0
            for batch in plan.batches {
                #expect(batch.draws.lowerBound == next)
                next = batch.draws.upperBound
                #expect(batch.draws.allSatisfy { plan.draws[$0].fragmentDepth == batch.fragmentDepth && plan.draws[$0].writesDepth == batch.writesDepth })
            }
            #expect(next == plan.draws.count)
            // The ground writes, the quad and the layers are tested, the sprite range carries its depth: three runs.
            #expect(plan.batches.map(\.writesDepth) == [true, false, false] && plan.batches.map(\.fragmentDepth) == [false, false, true], "\(kind)")
            // Split by the flag alone, also where nothing else would split.
            var draws = [FramePlan.Draw](repeating: FramePlan.Draw(source: .color(.red), blend: .premultipliedOver), count: 4)
            draws[2].fragmentDepth = true
            draws[3].fragmentDepth = true
            #expect(FramePlan.batches(of: draws, limit: 16).map(\.draws) == [0..<2, 2..<4])
            #expect(FramePlan.batches(of: draws, limit: 16).map(\.fragmentDepth) == [false, true])
        }
    }

    @Test func `Perf E-ELEV-5 a raised frame with sprites gains one batch`() throws {
        let projection = try ElevationPlanTests.projection(.diamond48x28, origin: WorldPoint(x: 400, y: 40))
        var tiles = [Tile]()
        for n in 0..<1024 {
            let i = n % 32, j = n / 32
            tiles.append(Tile(at: LatticePoint(i: i, j: j), fill: .color(ElevationGPUTests.grey), level: ElevationGPUTests.terrace(i, j), cliff: .color(ElevationGPUTests.cliffLeft)))
        }
        let sprites = (0..<64).map { n in
            let grid = GridPoint(i: Double(n % 8) * 4 + 1.5, j: Double(n / 8) * 4 + 1.5, h: Double(ElevationGPUTests.terrace(n % 8 * 4 + 1, n / 8 * 4 + 1)))
            return Sprite(rect: PixelRect(x: -8, y: -24, width: 16, height: 24), layers: [SpriteLayer(fill: .color(.red))], order: SpriteOrder(id: n), grid: grid, box: SortBox(min: GridPoint(i: -0.25, j: -0.25, h: 0), max: GridPoint(i: 0.25, j: 0.25, h: 1)))
        }
        let bare = try FramePlan(frame: FrameDescription(clearColor: .magenta, projection: projection, tiles: tiles), target: TileGPUTests.seamTarget, options: RenderOptions(), table: .empty)
        let plan = try FramePlan(frame: FrameDescription(clearColor: .magenta, sprites: sprites, projection: projection, tiles: tiles), target: TileGPUTests.seamTarget, options: RenderOptions(), table: .empty)
        print("PERF draws.terraced32_sprites \(plan.batches.count) draws count")
        #expect(plan.batches.count == bare.batches.count + 1 && plan.spriteDepths.count == 64)
    }
}
