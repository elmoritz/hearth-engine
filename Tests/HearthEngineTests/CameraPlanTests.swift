import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-CAM-3, -4, -5 and -6 on the frame plan, with no device: where a frame under a camera is drawn, that a frame
/// without one is planned as it always was, and that the point a host is given is the point that is drawn.
@Suite struct CameraPlanTests {
    static let target = RenderTarget(width: 64, height: 64)

    static func plan(_ frame: FrameDescription, options: RenderOptions = RenderOptions()) throws(EngineError) -> FramePlan {
        try FramePlan(frame: frame, target: target, options: options, table: .empty)
    }

    static func failure(_ frame: FrameDescription) -> EngineError? {
        do throws(EngineError) {
            _ = try plan(frame)
            return nil
        } catch {
            return error
        }
    }

    /// A sprite of one colour layer that names it.
    static func sprite(
        _ number: Int, rect: PixelRect = PixelRect(x: -4, y: -8, width: 8, height: 8), order: SpriteOrder? = nil,
        grid: GridPoint? = nil, space: Sprite.Space = .world
    ) -> Sprite {
        var sprite = GridPlanTests.sprite(number, rect: rect, order: order, grid: grid)
        sprite.space = space
        return sprite
    }

    static func corners(_ place: FramePlan.Placement) -> [SIMD2<Float>] {
        [place.topLeft, place.topRight, place.bottomLeft, place.bottomRight]
    }

    static func pixel(_ camera: Camera, _ x: Double, _ y: Double) -> SIMD2<Float> {
        let point = camera.pixel(of: WorldPoint(x: x, y: y))
        return SIMD2(Float(point.x), Float(point.y))
    }

    /// A camera a view could have, on a display of 1, 2 or 3 pixels per point.
    static func camera(_ random: inout SplitMix64) throws -> Camera {
        try Camera(
            scale: Double.random(in: 0.5...3, using: &random),
            translation: ViewPoint(x: Double.random(in: -500...500, using: &random), y: Double.random(in: -500...500, using: &random)),
            pixelsPerPoint: CameraTests.displayScales[Int(random.next() % 3)])
    }

    /// The projection whose grid points are world points: a unit orthogonal grid. A sprite on it is placed in
    /// `Double`, which a rectangle of `Float`s cannot say.
    static func unitGrid() throws -> GridProjection {
        try GridProjection.orthogonal(cell: 1)
    }

    // MARK: E-CAM-3

    @Test func `E-CAM-3 a frame without a camera is planned as it always was`() throws {
        var random = SplitMix64(seed: 0xCA03_0001)
        let projections = try GridProjectionTests.projections(origin: WorldPoint(x: 31.5, y: 12.25))
        let identity = try Camera()
        var draws = 0
        for index in 0..<1000 {
            var frame = FrameDescription(clearColor: .black, projection: projections[index % 3])
            frame.tiles = (0..<Int(random.next() % 4)).map { _ in
                Tile(at: LatticePoint(i: Int.random(in: -3...3, using: &random), j: Int.random(in: -3...3, using: &random)), fill: .color(.green))
            }
            frame.quads = (0..<Int(random.next() % 3)).map { _ in
                Quad(
                    x: Float.random(in: -40...40, using: &random), y: Float.random(in: -40...40, using: &random),
                    width: Float.random(in: 0...32, using: &random), height: Float.random(in: 1...32, using: &random), color: .blue)
            }
            for number in 0..<Int.random(in: 1...4, using: &random) {
                var sprite = GridPlanTests.randomSprite(&random, number)
                if random.next() % 2 == 0 {
                    sprite.grid = GridPoint(i: Double(Int.random(in: -64...64, using: &random)) / 8, j: Double(Int.random(in: -64...64, using: &random)) / 8)
                }
                if random.next() % 3 == 0 {
                    sprite.order = SpriteOrder(depth: Float(number), id: number)
                }
                frame.sprites.append(sprite)
            }
            let plain = try Self.plan(frame)
            frame.camera = identity
            let filmed = try Self.plan(frame)
            #expect(plain.places == filmed.places && plain.draws == filmed.draws && plain.batches == filmed.batches)
            #expect(plain.sprites == filmed.sprites)
            draws += plain.draws.count
        }
        #expect(draws > 3000)
    }

    @Test func `E-CAM-3 the plan maps tiles, quads and sprites through the camera`() throws {
        // Known numbers: 1.5 view points per world unit from (10, 20), at @2x.
        let camera = try Camera(scale: 1.5, translation: ViewPoint(x: 10, y: 20), pixelsPerPoint: 2)
        let grid = try GridProjection.orthogonal(cell: 16)
        let frame = FrameDescription(
            quads: [Quad(x: 4, y: 6, width: 8, height: 2, color: .red)],
            sprites: [Self.sprite(1, grid: GridPoint(i: 1, j: 2)), Self.sprite(2, rect: PixelRect(x: 2, y: 4, width: 6, height: 10))],
            projection: grid, tiles: [Tile(at: LatticePoint(i: 1, j: 0), fill: .color(.green))], camera: camera)
        let known = try Self.plan(frame)
        #expect(known.places.count == 4)
        // The tile's outline, in its order: (16, 0), (32, 0), (32, 16), (16, 16) of the world.
        #expect(known.places[0].topLeft == SIMD2(68, 40) && known.places[0].topRight == SIMD2(116, 40))
        #expect(known.places[0].bottomRight == SIMD2(116, 88) && known.places[0].bottomLeft == SIMD2(68, 88))
        // The quad: (10 + 4 * 1.5) * 2 and (20 + 6 * 1.5) * 2, 8 by 2 world units at 3 pixels each.
        #expect(Self.corners(known.places[1]) == [SIMD2(32, 58), SIMD2(56, 58), SIMD2(32, 64), SIMD2(56, 64)])
        // The grid sprite: its foot at world (16, 32), its rectangle from (12, 24).
        #expect(Self.corners(known.places[2]) == [SIMD2(56, 112), SIMD2(80, 112), SIMD2(56, 136), SIMD2(80, 136)])
        #expect(Self.corners(known.places[3]) == [SIMD2(26, 52), SIMD2(44, 52), SIMD2(26, 82), SIMD2(44, 82)])
        // Seeded: every corner is (translation + world * scale) * pixelsPerPoint, narrowed once.
        var random = SplitMix64(seed: 0xCA03_0002)
        let projections = try GridProjectionTests.projections(origin: WorldPoint(x: 31.5, y: 12.25))
        for index in 0..<1000 {
            let camera = try Self.camera(&random)
            let device = camera.scale * camera.pixelsPerPoint
            let projection = projections[index % 3]
            let rect = PixelRect(
                x: Float.random(in: -200...200, using: &random), y: Float.random(in: -200...200, using: &random),
                width: Float.random(in: 1...64, using: &random), height: Float.random(in: 1...64, using: &random))
            let point = GridPoint(i: Double.random(in: -20...20, using: &random), j: Double.random(in: -20...20, using: &random), h: Double.random(in: 0...3, using: &random))
            let tile = LatticePoint(i: Int.random(in: -40...40, using: &random), j: Int.random(in: -40...40, using: &random))
            let neighbour = GridProjectionTests.shared[index % GridProjectionTests.shared.count]
            let frame = FrameDescription(
                quads: [Quad(rect: rect, fill: .color(.red))], sprites: [Self.sprite(1, rect: rect, grid: point), Self.sprite(2, rect: rect)],
                projection: projection,
                tiles: [Tile(at: tile, fill: .color(.green)), Tile(at: LatticePoint(i: tile.i + neighbour.di, j: tile.j + neighbour.dj), fill: .color(.blue))],
                camera: camera)
            let plan = try Self.plan(frame)
            #expect(plan.places.count == 5)
            // The tiles: each vertex is its world point through the camera, and the vertices two tiles share are
            // the same Floats at any zoom and pan (E-TILE-2 under the camera).
            let outline = projection.tileOutline(tile).map { Self.pixel(camera, $0.x, $0.y) }
            #expect([plan.places[0].topLeft, plan.places[0].topRight, plan.places[0].bottomRight, plan.places[0].bottomLeft] == outline)
            let mine = [plan.places[0].topLeft, plan.places[0].topRight, plan.places[0].bottomRight, plan.places[0].bottomLeft]
            let theirs = [plan.places[1].topLeft, plan.places[1].topRight, plan.places[1].bottomRight, plan.places[1].bottomLeft]
            for pair in neighbour.pairs {
                #expect(mine[pair.mine].x.bitPattern == theirs[pair.theirs].x.bitPattern && mine[pair.mine].y.bitPattern == theirs[pair.theirs].y.bitPattern)
            }
            // The quad and the world sprite: the same rectangle, the same place.
            let origin = Self.pixel(camera, Double(rect.x), Double(rect.y))
            let size = SIMD2(Float(Double(rect.width) * device), Float(Double(rect.height) * device))
            for place in [plan.places[2], plan.places[4]] {
                #expect(place.topLeft == origin && place.topRight == SIMD2(origin.x + size.x, origin.y))
                #expect(place.bottomLeft == SIMD2(origin.x, origin.y + size.y) && place.bottomRight == origin + size)
            }
            // The grid sprite: its rectangle moved by its grid point in the world, in Double, and then mapped.
            let foot = projection.worldPoint(of: point)
            #expect(plan.places[3].topLeft == Self.pixel(camera, Double(rect.x) + foot.x, Double(rect.y) + foot.y))
            #expect(plan.places[3].bottomRight == plan.places[3].topLeft + size)
        }
    }

    @Test func `E-CAM-3 a sprite under a camera plans as the sprite of the mapped rectangle`() throws {
        var random = SplitMix64(seed: 0xCA03_0003)
        var turned = 0
        for _ in 0..<1000 {
            let camera = try Self.camera(&random)
            let sprites = (0..<Int.random(in: 1...3, using: &random)).map { GridPlanTests.randomSprite(&random, $0) }
            turned += sprites.filter { $0.stack.count > 1 }.count
            // By hand: the rectangle through the camera, and a canvas left to the rectangle's size said in the
            // units it was given in, so a pivot and a mirror axis stay where they are on the sprite.
            let mapped = sprites.map { sprite -> Sprite in
                var twin = sprite
                twin.canvas = sprite.canvas ?? CanvasSize(width: sprite.rect.width, height: sprite.rect.height)
                twin.rect = camera.pixelRect(sprite.rect)
                return twin
            }
            let filmed = try Self.plan(FrameDescription(sprites: sprites, camera: camera))
            let twin = try Self.plan(FrameDescription(sprites: mapped))
            #expect(filmed.places == twin.places && filmed.draws == twin.draws && filmed.batches == twin.batches)
        }
        #expect(turned > 300)
        // A pivot at the middle of a sprite without a canvas is its middle at any zoom: a half turn about it
        // swaps the corners and moves nothing else.
        let camera = try Camera(scale: 2, translation: ViewPoint(x: 5, y: 7), pixelsPerPoint: 3)
        let rect = PixelRect(x: 10, y: 20, width: 8, height: 4)
        let layer = SpriteLayer(fill: .color(.red), pose: .turned(degrees: 180, pivot: CanvasPoint(x: 4, y: 2)))
        let half = try Self.plan(FrameDescription(sprites: [Sprite(rect: rect, layers: [layer])], camera: camera))
        let rest = try Self.plan(FrameDescription(sprites: [Sprite(rect: rect, layers: [SpriteLayer(fill: .color(.red))])], camera: camera))
        #expect(half.places[0].topLeft == rest.places[0].bottomRight && half.places[0].bottomRight == rest.places[0].topLeft)
        #expect(rest.places[0].topLeft == SIMD2(75, 141) && rest.places[0].bottomRight == SIMD2(123, 165))
    }

    @Test func `E-CAM-3 a camera that takes a position past a Float is refused`() throws {
        let grid = try GridProjection.orthogonal(cell: 16)
        let quad = Quad(x: 1e10, y: 0, width: 1, height: 1, color: .red)
        let near = Quad(x: 0, y: 0, width: 1, height: 1, color: .red)
        let sprite = Self.sprite(1, rect: PixelRect(x: 1e10, y: 0, width: 1, height: 1))
        let onGrid = Self.sprite(2, rect: PixelRect(x: 0, y: 0, width: 1, height: 1), grid: GridPoint(i: 1e9, j: 0))
        // Finite numbers, each fine without the camera, that the scale takes past the largest Float.
        let far = try Camera(scale: 1e30)
        #expect(Self.failure(FrameDescription(quads: [near, quad])) == nil)
        #expect(Self.failure(FrameDescription(quads: [near, quad], camera: far)) == .invalidQuad(index: 1))
        #expect(Self.failure(FrameDescription(sprites: [Self.sprite(0), sprite])) == nil)
        #expect(Self.failure(FrameDescription(sprites: [Self.sprite(0), sprite], camera: far)) == .invalidSprite(index: 1, .rectNotFinite))
        #expect(Self.failure(FrameDescription(sprites: [onGrid], projection: grid)) == nil)
        #expect(Self.failure(FrameDescription(sprites: [onGrid], projection: grid, camera: far)) == .invalidSprite(index: 0, .rectNotFinite))
        let tiles = [Tile(at: LatticePoint(i: 0, j: 0), fill: .color(.green)), Tile(at: LatticePoint(i: 1 << 40, j: 0), fill: .color(.green))]
        #expect(Self.failure(FrameDescription(projection: grid, tiles: tiles)) == nil)
        #expect(Self.failure(FrameDescription(projection: grid, tiles: tiles, camera: far)) == .invalidTile(index: 1, .positionNotFinite))
        // The translation alone, and a size alone.
        let away = try Camera(translation: ViewPoint(x: 0, y: 1e39))
        #expect(Self.failure(FrameDescription(quads: [near], camera: away)) == .invalidQuad(index: 0))
        #expect(Self.failure(FrameDescription(sprites: [Self.sprite(0)], camera: away)) == .invalidSprite(index: 0, .rectNotFinite))
        let wide = Quad(x: 0, y: 0, width: 1e10, height: 1, color: .red)
        #expect(Self.failure(FrameDescription(quads: [wide], camera: far)) == .invalidQuad(index: 0))
        // The display scale is part of it.
        let dense = try Camera(scale: 1e19, pixelsPerPoint: 1e19)
        #expect(Self.failure(FrameDescription(quads: [Quad(x: 10, y: 0, width: 1, height: 1, color: .red)], camera: dense)) == .invalidQuad(index: 0))
        // Just inside the largest Float it is drawn.
        let edge = try Camera(translation: ViewPoint(x: 0, y: 1e38))
        #expect(Self.failure(FrameDescription(quads: [near], sprites: [Self.sprite(0)], camera: edge)) == nil)
        // What was not finite without a camera is refused as it was with one.
        let broken = Quad(x: .nan, y: 0, width: 1, height: 1, color: .red)
        #expect(Self.failure(FrameDescription(quads: [broken], camera: try Camera())) == .invalidQuad(index: 0))
        #expect(Self.failure(FrameDescription(quads: [Quad(x: 0, y: 0, width: .infinity, height: 1, color: .red)], camera: far)) == .invalidQuad(index: 0))
        var lost = Self.sprite(0)
        lost.rect.y = .infinity
        #expect(Self.failure(FrameDescription(sprites: [lost], camera: try Camera())) == .invalidSprite(index: 0, .rectNotFinite))
    }

    @Test func `E-CAM-3 a quad or a sprite without area draws nothing under a camera`() throws {
        let camera = try Camera(scale: 2, pixelsPerPoint: 3)
        let frame = FrameDescription(
            quads: [Quad(x: 1, y: 1, width: 0, height: 4, color: .red), Quad(x: 1, y: 1, width: 4, height: -1, color: .red)],
            sprites: [Self.sprite(0, rect: PixelRect(x: 0, y: 0, width: 0, height: 0)), Self.sprite(1, rect: PixelRect(x: 0, y: 0, width: 4, height: 0))],
            camera: camera)
        let plan = try Self.plan(frame)
        #expect(plan.draws.isEmpty && plan.sprites.count == 2)
        // Zero and one: a frame of nothing, and the smallest thing a camera can show.
        #expect(try Self.plan(FrameDescription(camera: camera)).draws.isEmpty)
        let one = try Self.plan(FrameDescription(quads: [Quad(x: 0, y: 0, width: 1, height: 1, color: .red)], camera: camera))
        #expect(Self.corners(one.places[0]) == [SIMD2(0, 0), SIMD2(6, 0), SIMD2(0, 6), SIMD2(6, 6)])
    }

    // MARK: E-CAM-4

    @Test func `E-CAM-4 a screen-space sprite with a grid point is refused`() throws {
        let grid = try GridProjection.orthogonal(cell: 16)
        let camera = try Camera(scale: 2, pixelsPerPoint: 3)
        let screen = Self.sprite(1, grid: GridPoint(i: 1, j: 1), space: .screen)
        for camera in [camera, nil] {
            for projection in [grid, nil] {
                let frame = FrameDescription(sprites: [Self.sprite(0), screen], projection: projection, camera: camera)
                #expect(Self.failure(frame) == .invalidSprite(index: 1, .gridInScreenSpace))
                // The same sprite in the world is drawn, or refused for its grid as it always was.
                var world = frame
                world.sprites[1].space = .world
                #expect(Self.failure(world) == (projection == nil ? .invalidSprite(index: 1, .gridWithoutProjection) : nil))
                // And without the grid point it is a screen sprite.
                var loose = frame
                loose.sprites[1].grid = nil
                #expect(Self.failure(loose) == nil)
            }
        }
        #expect(throws: SpriteFault.gridInScreenSpace) { try screen.check() }
        // A grid point that is not finite is named first, as on any sprite.
        #expect(throws: SpriteFault.valueNotFinite("grid.i")) { try Self.sprite(1, grid: GridPoint(i: .nan, j: 1), space: .screen).check() }
        #expect(EngineError.invalidSprite(index: 1, .gridInScreenSpace).description == "sprite 1: it is in screen space and has a grid point")
    }

    @Test func `E-CAM-4 screen sprites are drawn after the world's, each group in its order`() throws {
        let camera = try Camera(scale: 2, translation: ViewPoint(x: 100, y: 100), pixelsPerPoint: 3)
        func key(_ depth: Float, _ id: Int) -> SpriteOrder { SpriteOrder(depth: depth, id: id) }
        // Unkeyed first in the order given, then the keyed by their key: in the world, then on the screen.
        let mixed = [
            Self.sprite(0, space: .screen), Self.sprite(1, order: key(5, 1)), Self.sprite(2, order: key(1, 2), space: .screen), Self.sprite(3),
            Self.sprite(4, order: key(2, 4)), Self.sprite(5, space: .screen),
        ]
        for camera in [camera, nil] {
            #expect(GridPlanTests.numbers(try Self.plan(FrameDescription(sprites: mixed, camera: camera))) == [3, 4, 1, 0, 5, 2])
            // Without a key nothing is sorted, and the screen's still follow the world's.
            let unkeyed = [Self.sprite(0, space: .screen), Self.sprite(1), Self.sprite(2), Self.sprite(3, space: .screen)]
            #expect(GridPlanTests.numbers(try Self.plan(FrameDescription(sprites: unkeyed, camera: camera))) == [1, 2, 0, 3])
            // A frame of screen sprites only, and of world sprites only, keep the order given.
            let screens = [Self.sprite(0, space: .screen), Self.sprite(1, space: .screen)]
            #expect(GridPlanTests.numbers(try Self.plan(FrameDescription(sprites: screens, camera: camera))) == [0, 1])
            #expect(GridPlanTests.numbers(try Self.plan(FrameDescription(sprites: [Self.sprite(0), Self.sprite(1)], camera: camera))) == [0, 1])
            // The spans name the sprites in that order.
            #expect(try Self.plan(FrameDescription(sprites: mixed, camera: camera)).sprites.map(\.sprite) == [3, 4, 1, 0, 5, 2])
        }
        // A screen sprite is view points times the display scale, whatever the zoom and the pan.
        let rect = PixelRect(x: 4, y: 5, width: 6, height: 7)
        var random = SplitMix64(seed: 0xCA04_0001)
        for _ in 0..<1000 {
            let scale = Double.random(in: 0.5...3, using: &random)
            let pan = ViewPoint(x: Double.random(in: -500...500, using: &random), y: Double.random(in: -500...500, using: &random))
            for (display, expected) in [(1.0, [SIMD2<Float>(4, 5), SIMD2(10, 12)]), (2, [SIMD2(8, 10), SIMD2(20, 24)]), (3, [SIMD2(12, 15), SIMD2(30, 36)])] {
                let camera = try Camera(scale: scale, translation: pan, pixelsPerPoint: display)
                let plan = try Self.plan(FrameDescription(sprites: [Self.sprite(0, rect: rect, space: .screen), Self.sprite(1, rect: rect)], camera: camera))
                // The world sprite is drawn first and moves with the camera; the screen sprite does not.
                #expect(GridPlanTests.numbers(plan) == [1, 0])
                #expect(plan.places[1].topLeft == expected[0] && plan.places[1].bottomRight == expected[1])
                #expect(plan.places[0].topLeft == Self.pixel(camera, 4, 5))
            }
        }
        // Without a camera a screen sprite is in target pixels, like everything else.
        let bare = try Self.plan(FrameDescription(sprites: [Self.sprite(0, rect: rect, space: .screen)]))
        #expect(bare.places[0].topLeft == SIMD2(4, 5) && bare.places[0].bottomRight == SIMD2(10, 12))
        // A pivot of a screen sprite is in view points: a half turn about its middle moves nothing but the corners.
        let layer = SpriteLayer(fill: .color(.red), pose: .turned(degrees: 180, pivot: CanvasPoint(x: 3, y: 3.5)))
        let turned = try Self.plan(FrameDescription(sprites: [Sprite(rect: rect, layers: [layer], space: .screen)], camera: camera))
        #expect(turned.places[0].topLeft == SIMD2(30, 36) && turned.places[0].bottomRight == SIMD2(12, 15))
    }

    // MARK: E-CAM-5

    @Test func `E-CAM-5 a sprite moving with the camera has zero screen-space motion`() throws {
        let grid = try Self.unitGrid()
        let anchor = ViewPoint(x: 120.25, y: 77.5)
        let rect = PixelRect(x: -4, y: -8, width: 8, height: 8)
        for display in CameraTests.displayScales {
            var first: FramePlan.Placement?
            var loose = 0.0
            var settledFrames = 0
            for step in 0..<1000 {
                // A pan of 0.1 pt per frame; every tenth frame the camera is at rest and drawn settled.
                var camera = try Camera(
                    scale: 1.25, translation: ViewPoint(x: 31.3 + Double(step) * 0.1, y: -12.7 - Double(step) * 0.07), pixelsPerPoint: display)
                if step % 10 == 9 {
                    camera = camera.settled()
                    settledFrames += 1
                }
                // The sprite follows the camera: the world point under the anchor, as a grid point in Double.
                let world = camera.worldPoint(at: anchor)
                let follower = Self.sprite(0, rect: rect, grid: GridPoint(i: world.x, j: world.y))
                // The same sprite placed by a rectangle of Floats, which is all a sprite without a grid has.
                let narrowed = Self.sprite(1, rect: PixelRect(x: Float(world.x) - 4, y: Float(world.y) - 8, width: 8, height: 8))
                let plan = try Self.plan(FrameDescription(sprites: [follower, narrowed], projection: grid, camera: camera))
                let place = plan.places[0]
                if let first {
                    // Zero: the same Floats in every frame, moving or at rest.
                    #expect(place == first, "step \(step)")
                } else {
                    first = place
                    // 8 world units at 1.25 points each, from 4 left of and 8 above the anchor.
                    #expect(place.topLeft == SIMD2(Float((120.25 - 5) * display), Float((77.5 - 10) * display)))
                    #expect(place.bottomRight == SIMD2(Float((120.25 + 5) * display), Float(77.5 * display)))
                }
                loose = max(loose, Double(abs(plan.places[1].topLeft.x - place.topLeft.x)), Double(abs(plan.places[1].topLeft.y - place.topLeft.y)))
            }
            #expect(settledFrames == 100)
            // A Float world position holds it to the catalogue's 1e-4 pt and no better.
            #expect(loose <= 1e-4 * display)
        }
    }

    @Test func `E-CAM-5 static sprites land on whole pixels when the camera settles and keep its phase while it moves`() throws {
        var random = SplitMix64(seed: 0xCA05_0004)
        let grid = try Self.unitGrid()
        var fractional = 0
        for _ in 0..<1000 {
            let camera = try Self.camera(&random)
            // Static sprites: their origins snapped to the device-pixel grid in the world, once.
            let origins = (0..<4).map { _ in
                camera.snapped(WorldPoint(x: Double.random(in: -300...300, using: &random), y: Double.random(in: -300...300, using: &random)))
            }
            let rect = PixelRect(x: 0, y: 0, width: 8, height: 8)
            let sprites = origins.enumerated().map { Self.sprite($0, rect: rect, grid: GridPoint(i: $1.x, j: $1.y)) }
            // At rest: every one on a whole pixel, exactly.
            let resting = try Self.plan(FrameDescription(sprites: sprites, projection: grid, camera: camera.settled()))
            for place in resting.places {
                #expect(place.topLeft.x == place.topLeft.x.rounded() && place.topLeft.y == place.topLeft.y.rounded())
            }
            // Moving: nothing is rounded, so they are off the pixel grid, all by the camera's own fraction.
            let moving = try Self.plan(FrameDescription(sprites: sprites, projection: grid, camera: camera))
            let origin = (x: camera.translation.x * camera.pixelsPerPoint, y: camera.translation.y * camera.pixelsPerPoint)
            for place in moving.places {
                let offset = (x: Double(place.topLeft.x) - origin.x, y: Double(place.topLeft.y) - origin.y)
                // A Float pixel position near 3,000 resolves 1/4096 of a pixel.
                #expect(abs(offset.x - offset.x.rounded()) <= 1e-3 && abs(offset.y - offset.y.rounded()) <= 1e-3)
            }
            fractional += moving.places.filter { $0.topLeft.x != $0.topLeft.x.rounded() }.count
        }
        // The plan rounds nothing: a camera in motion leaves its sprites between pixels.
        #expect(fractional > 3500)
    }

    // MARK: E-CAM-6

    @Test func `E-CAM-6 the projected point of a sprite anchor equals its drawn position`() throws {
        var random = SplitMix64(seed: 0xCA06_0001)
        let projections = try GridProjectionTests.projections(origin: WorldPoint(x: 31.5, y: 12.25))
        var worst = 0.0
        for index in 0..<1000 {
            var camera = try Self.camera(&random)
            if index % 4 == 0 {
                camera = camera.settled()
            }
            let projection = projections[index % 3]
            // A sprite whose anchor is its grid point, and one whose anchor is its rectangle's corner.
            let point = GridPoint(i: Double.random(in: -20...20, using: &random), j: Double.random(in: -20...20, using: &random), h: Double.random(in: 0...3, using: &random))
            let size = (width: Float.random(in: 1...64, using: &random), height: Float.random(in: 1...64, using: &random))
            let corner = PixelRect(x: Float.random(in: -200...200, using: &random), y: Float.random(in: -200...200, using: &random), width: size.width, height: size.height)
            let frame = FrameDescription(
                sprites: [Self.sprite(0, rect: PixelRect(x: 0, y: 0, width: size.width, height: size.height), grid: point), Self.sprite(1, rect: corner)],
                projection: projection, camera: camera)
            let plan = try Self.plan(frame)
            // What a host is given, in points of its view.
            let anchors = [camera.viewPoint(of: projection.worldPoint(of: point)), camera.viewPoint(of: WorldPoint(x: Double(corner.x), y: Double(corner.y)))]
            for (place, anchor) in zip(plan.places, anchors) {
                // Equal: the drawn corner is that point in pixels, narrowed once.
                #expect(place.topLeft == SIMD2(Float(anchor.x * camera.pixelsPerPoint), Float(anchor.y * camera.pixelsPerPoint)))
                let drawn = (x: Double(place.topLeft.x) / camera.pixelsPerPoint, y: Double(place.topLeft.y) / camera.pixelsPerPoint)
                worst = max(worst, abs(drawn.x - anchor.x), abs(drawn.y - anchor.y))
            }
        }
        // In points: within what a Float pixel position resolves, far inside U-OVERLAY-2's half point.
        #expect(worst <= 1e-3)
        // Known numbers: the anchor of the grid sprite of the plan test above is its foot.
        let camera = try Camera(scale: 1.5, translation: ViewPoint(x: 10, y: 20), pixelsPerPoint: 2)
        let grid = try GridProjection.orthogonal(cell: 16)
        #expect(camera.viewPoint(of: grid.worldPoint(of: GridPoint(i: 1, j: 2))) == ViewPoint(x: 34, y: 68))
        let foot = try Self.plan(FrameDescription(sprites: [Self.sprite(0, rect: PixelRect(x: 0, y: 0, width: 8, height: 8), grid: GridPoint(i: 1, j: 2))], projection: grid, camera: camera))
        #expect(foot.places[0].topLeft == SIMD2(68, 136))
    }
}
