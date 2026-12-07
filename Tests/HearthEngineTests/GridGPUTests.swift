import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-GRID-3 and E-GRID-6 on a real device, in the single pass and the two-pass fallback: a sprite on the grid is
/// the sprite at the projected point, and a frame without grid points is the frame it always was.
@Suite struct GridGPUTests {
    static let target = RenderTarget(width: 160, height: 120)
    static let ground = RGBA8(40, 90, 160)
    static let origin = WorldPoint(x: 80, y: 30)

    /// Where boxes stand: whole tiles, raised ones, and one between tiles.
    static let points = [
        GridPoint(i: 0, j: 0), GridPoint(i: 1, j: 0, h: 1), GridPoint(i: 0.5, j: 1.25), GridPoint(i: -1, j: 1, h: 2), GridPoint(i: 1, j: 1),
    ]

    static func texture(_ projection: CorpusProjection) -> TextureID {
        TextureID(SyntheticCorpus.boxName(i: 1, j: 1, height: 1, projection))
    }

    /// The unit box of `projection` as a sprite standing on its ground corner.
    static func box(_ projection: CorpusProjection) throws -> (sprite: Sprite, box: CorpusBox) {
        let box = try SyntheticCorpus.box(footprint: (1, 1), height: 1, projection: projection)
        let rect = PixelRect(x: Float(-box.anchorX), y: Float(-box.anchorY), width: Float(box.image.width), height: Float(box.image.height))
        return (Sprite(rect: rect, layers: [SpriteLayer(fill: .texture(texture(projection)))]), box)
    }

    static func renderer(_ restrictions: GPURestrictions) async throws -> OffscreenRenderer {
        let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
        for projection in CorpusProjection.allCases {
            try renderer.setTexture(texture(projection), image: try box(projection).box.image)
        }
        return renderer
    }

    /// The frame with a box on each of `points`, on the grid or at the projected world points.
    static func frames(_ kind: CorpusProjection, at points: [GridPoint]) throws -> (onGrid: FrameDescription, inWorld: FrameDescription) {
        let projection = try kind.grid(origin: origin)
        let sprite = try box(kind).sprite
        let onGrid = points.map { point -> Sprite in
            var placed = sprite
            placed.grid = point
            return placed
        }
        let inWorld = points.map { point -> Sprite in
            var placed = sprite
            placed.rect = projection.placed(sprite.rect, at: point)
            return placed
        }
        return (FrameDescription(clearColor: ground, sprites: onGrid, projection: projection), FrameDescription(clearColor: ground, sprites: inWorld))
    }

    /// One box at grid (1, 1, 0), written out pixel by pixel: the box's image with its ground corner on the
    /// projected point, over the ground.
    static func analytic(_ kind: CorpusProjection) throws -> PixelImage {
        let world = try kind.grid(origin: origin).worldPoint(of: GridPoint(i: 1, j: 1))
        let box = try box(kind).box
        return try expectedImage(width: target.width, height: target.height, clear: ground) { x, y in
            guard let pixel = box.image[x - Int(world.x) + box.anchorX, y - Int(world.y) + box.anchorY], pixel != .clear else { return nil }
            return pixel
        }
    }

    // MARK: E-GRID-3

    @Test(.requiresGPU) func `E-GRID-3 a sprite at a grid point renders as the same sprite at the projected point`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for kind in CorpusProjection.allCases {
                let frames = try Self.frames(kind, at: Self.points)
                let onGrid = try renderer.render(frames.onGrid, target: Self.target)
                let inWorld = try renderer.render(frames.inWorld, target: Self.target)
                #expect(onGrid.sha256 == inWorld.sha256, "\(kind) \(restrictions)")
                #expect(try matchesExactly(onGrid, inWorld))
                // Something was drawn: the boxes cover part of the ground.
                #expect(onGrid != (try PixelImage(width: Self.target.width, height: Self.target.height, filledWith: Self.ground)))
                // One box on a whole tile, against the image written out in the test.
                let single = try Self.frames(kind, at: [GridPoint(i: 1, j: 1)])
                let expected = try Self.analytic(kind)
                #expect(try matchesExactly(try renderer.render(single.onGrid, target: Self.target), expected), "\(kind) \(restrictions)")
                #expect(try matchesExactly(try renderer.render(single.inWorld, target: Self.target), expected))
                #expect(expected != (try PixelImage(width: Self.target.width, height: Self.target.height, filledWith: Self.ground)))
            }
        }
    }

    @Test(.requiresGPU) func `E-GRID-3 control with grid placement off the grid sprite is not where its twin is`() async throws {
        var broken = RenderOptions()
        broken.controls.gridPlacement = false
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for kind in CorpusProjection.allCases {
                let frames = try Self.frames(kind, at: Self.points)
                let inWorld = try renderer.render(frames.inWorld, target: Self.target)
                let unplaced = try renderer.render(frames.onGrid, target: Self.target, options: broken)
                #expect(unplaced.sha256 != inWorld.sha256, "\(kind) \(restrictions)")
                #expect(try !matchesExactly(unplaced, inWorld))
                let single = try Self.frames(kind, at: [GridPoint(i: 1, j: 1)])
                #expect(try !matchesExactly(try renderer.render(single.onGrid, target: Self.target, options: broken), try Self.analytic(kind)))
                // The control differs from the happy case in the placement alone.
                #expect(try matchesExactly(try renderer.render(frames.onGrid, target: Self.target), inWorld))
            }
        }
    }

    @Test(.requiresGPU) func `E-GRID-3 a grid sprite with a pose, a mirror and a key renders as its twin`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for kind in CorpusProjection.allCases {
                var frames = try Self.frames(kind, at: Self.points)
                // Every other box turned about a pivot, every third mirrored, each with a depth of its own.
                func dressed(_ index: Int, _ plain: Sprite) -> Sprite {
                    var sprite = plain
                    let pose: SpriteLayer.Pose = index % 2 == 0 ? .turned(degrees: 30, pivot: CanvasPoint(x: 8, y: 8)) : .rest
                    sprite.stack = [.layer(SpriteLayer(fill: .texture(Self.texture(kind)), pose: pose))]
                    sprite.mirrorAxis = index % 3 == 0 ? 10 : nil
                    sprite.order = SpriteOrder(depth: Float(5 - index), id: index)
                    return sprite
                }
                frames.onGrid.sprites = frames.onGrid.sprites.enumerated().map { dressed($0.offset, $0.element) }
                frames.inWorld.sprites = frames.inWorld.sprites.enumerated().map { dressed($0.offset, $0.element) }
                let onGrid = try renderer.render(frames.onGrid, target: Self.target)
                #expect(onGrid.sha256 == (try renderer.render(frames.inWorld, target: Self.target)).sha256, "\(kind) \(restrictions)")
                // The grid's own depth draws the same boxes in the grid's order: another picture than the keys above.
                var byGrid = frames.onGrid
                for index in byGrid.sprites.indices { byGrid.sprites[index].order = SpriteOrder(id: index) }
                var explicit = frames.inWorld
                let projection = try kind.grid(origin: Self.origin)
                for index in explicit.sprites.indices {
                    explicit.sprites[index].order = SpriteOrder(depth: Float(projection.depth(of: Self.points[index])), id: index)
                }
                #expect((try renderer.render(byGrid, target: Self.target)).sha256 == (try renderer.render(explicit, target: Self.target)).sha256)
            }
        }
    }

    // MARK: E-GRID-6

    @Test(.requiresGPU) func `E-GRID-6 catalogue scenes render byte-identically with a projection attached`() async throws {
        let projections = try CorpusProjection.allCases.map { try $0.grid(origin: Self.origin) }
        // The flat scenes: the grid scenes (#106) stand on a projection and are not what this row is about.
        let flat = try HarnessScene.catalogue().filter { $0.frame(.zero).projection == nil }
        #expect(flat.map(\.name) == ["postcard", "bars", "overlay", "parts", "depth"])
        for (restrictions, passCount) in bothPassLayouts {
            for scene in flat {
                let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
                defer { #expect(renderer.counters.renderPasses == passCount, "\(scene.name) \(restrictions)") }
                try scene.load(into: renderer)
                for seconds in [0, 0.6, 2.3] {
                    let frame = scene.frame(EngineTime(seconds: seconds))
                    #expect(frame.projection == nil && frame.sprites.allSatisfy { $0.grid == nil })
                    let plain = try renderer.render(frame, target: scene.target)
                    for projection in projections {
                        var attached = frame
                        attached.projection = projection
                        let image = try renderer.render(attached, target: scene.target)
                        #expect(image.sha256 == plain.sha256, "\(scene.name) at \(seconds) \(restrictions)")
                        #expect(image.bytes == plain.bytes)
                    }
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-GRID-6 control a sprite that does use the grid changes the bytes`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for kind in CorpusProjection.allCases {
                // A flat world-point frame, and the same frame with a projection attached: the same bytes.
                let world = try Self.frames(kind, at: Self.points).inWorld
                var attached = world
                attached.projection = try kind.grid(origin: Self.origin)
                let plain = try renderer.render(world, target: Self.target)
                #expect((try renderer.render(attached, target: Self.target)).sha256 == plain.sha256)
                // The control: once one sprite stands on the grid the grid path is taken, and it shows.
                var moved = attached
                moved.sprites[0].grid = GridPoint(i: 1, j: 1)
                let image = try renderer.render(moved, target: Self.target)
                #expect(image.sha256 != plain.sha256, "\(kind) \(restrictions)")
                #expect(try !matchesExactly(image, plain))
            }
        }
    }
}
