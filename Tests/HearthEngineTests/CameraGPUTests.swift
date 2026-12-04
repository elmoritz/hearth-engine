import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-CAM-3 and E-CAM-4 on a GPU: the same scene at three display scales is one picture, and what is in screen
/// space is the same pixels at any zoom. Every expectation is computed here from the renders themselves.
@Suite struct CameraGPUTests {
    // MARK: E-CAM-3

    /// The view, in points.
    static let view = (width: 40, height: 30)

    /// A 6 x 4 texture, every texel another colour: drawn one texel per point, with nearest sampling.
    static func swatches() throws -> PixelImage {
        try TextureFixtures.image(width: 6, height: 4) { x, y in
            RGBA8(UInt8(40 + x * 40), UInt8(60 + y * 60), UInt8(250 - x * 30 - y * 20))
        }
    }

    /// A scene in world units with every edge on a whole point of the view: tiles with an overlay and a dim,
    /// an opaque and a blended quad, sprites on the grid and off it, turned a quarter and mirrored, and two
    /// sprites in screen space. Two view points per world unit, so half a world unit is still a whole point.
    static func scene(pixelsPerPoint: Double) throws -> FrameDescription {
        let camera = try Camera(scale: 2, translation: ViewPoint(x: 4, y: 2), pixelsPerPoint: pixelsPerPoint)
        var tiles = [Tile]()
        for j in 0..<3 {
            for i in 0..<4 {
                tiles.append(Tile(at: LatticePoint(i: i, j: j), fill: .color((i + j) % 2 == 0 ? RGBA8(30, 120, 40) : RGBA8(60, 160, 70))))
            }
        }
        tiles[5].overlay = .color(RGBA8(128, 0, 0, 128))
        tiles[6].dim = 0.5
        let half = RGBA8(128, 128, 128, 128)
        return FrameDescription(
            clearColor: RGBA8(16, 24, 64),
            quads: [
                Quad(x: 2, y: 1.5, width: 4, height: 2, color: .red),
                Quad(x: 5, y: 2, width: 5, height: 4, color: half, blend: .premultipliedOver),
            ],
            sprites: [
                Sprite(
                    rect: PixelRect(x: -1, y: -2, width: 2, height: 2), layers: [SpriteLayer(fill: .color(RGBA8(250, 200, 20)))],
                    order: SpriteOrder(depth: 2, id: 1), grid: GridPoint(i: 2, j: 1)),
                Sprite(rect: PixelRect(x: 9, y: 6, width: 3, height: 2), layers: [SpriteLayer(fill: .texture("swatches"))]),
                Sprite(rect: PixelRect(x: 13.5, y: 10, width: 3, height: 2), layers: [SpriteLayer(fill: .texture("swatches"))], mirrorAxis: 1.5),
                Sprite(
                    rect: PixelRect(x: 12, y: 2, width: 4, height: 2),
                    layers: [SpriteLayer(fill: .color(.magenta), pose: .turned(degrees: 90, pivot: CanvasPoint(x: 2, y: 1)))],
                    order: SpriteOrder(depth: 1, id: 2)),
                Sprite(rect: PixelRect(x: 30, y: 2, width: 8, height: 5), layers: [SpriteLayer(fill: .color(RGBA8(128, 128, 0, 128)))], space: .screen),
                Sprite(rect: PixelRect(x: 1, y: 24, width: 6, height: 4), layers: [SpriteLayer(fill: .texture("swatches"))], space: .screen),
            ],
            projection: try GridProjection.orthogonal(cell: 3, origin: WorldPoint(x: 1, y: 1)), tiles: tiles, camera: camera)
    }

    /// The picture a render shows in points: the colour of each whole point of the first `width` by `height`,
    /// and whether every point was one colour over all of its pixels.
    static func pointPicture(_ image: PixelImage, pixelsPerPoint scale: Int, width: Int, height: Int) throws -> (picture: PixelImage, uniform: Bool) {
        var picture = try PixelImage(width: width, height: height, filledWith: .clear)
        var uniform = true
        for y in 0..<height {
            for x in 0..<width {
                let first = try #require(image[x * scale, y * scale])
                for dy in 0..<scale {
                    for dx in 0..<scale where image[x * scale + dx, y * scale + dy] != first {
                        uniform = false
                    }
                }
                picture.set(x: x, y: y, to: first)
            }
        }
        return (picture, uniform)
    }

    static func colours(_ image: PixelImage) throws -> Set<RGBA8> {
        var seen = Set<RGBA8>()
        for y in 0..<image.height {
            for x in 0..<image.width {
                seen.insert(try #require(image[x, y]))
            }
        }
        return seen
    }

    @Test(.requiresGPU) func `E-CAM-3 the same scene at @2x and @3x is one picture at two resolutions`() async throws {
        for layout in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: layout.restrictions)
            try renderer.setTexture("swatches", image: try Self.swatches())
            var pictures = [PixelImage]()
            for scale in [1, 2, 3] {
                let target = RenderTarget(width: Self.view.width * scale, height: Self.view.height * scale)
                let image = try renderer.render(try Self.scene(pixelsPerPoint: Double(scale)), target: target)
                #expect(renderer.counters.renderPasses == layout.passes)
                let shown = try Self.pointPicture(image, pixelsPerPoint: scale, width: Self.view.width, height: Self.view.height)
                // One picture: every point of the view is one colour over its 1, 4 or 9 pixels.
                #expect(shown.uniform, "@\(scale)x in \(layout.passes)")
                pictures.append(shown.picture)
            }
            // At two resolutions, and at a third: the points are the same colours.
            #expect(try matchesExactly(pictures[1], pictures[2]), "@2x against @3x in \(layout.passes)")
            #expect(try matchesExactly(pictures[0], pictures[1]), "@1x against @2x in \(layout.passes)")
            // The picture is the scene: its flat colours where the scene puts them, in points.
            let picture = pictures[2]
            #expect(picture[0, 0] == RGBA8(16, 24, 64) && picture[39, 29] == RGBA8(16, 24, 64))
            // Tile (0, 0) from world (1, 1): points 6 to 11 by 4 to 9. The red quad from world (2, 1.5): points 8, 5.
            #expect(picture[6, 4] == RGBA8(30, 120, 40) && picture[7, 9] == RGBA8(30, 120, 40) && picture[12, 4] == RGBA8(60, 160, 70))
            #expect(picture[8, 5] == .red && picture[13, 8] == .red)
            // The texture, one texel per point from world (9, 6): points 22 to 27 by 14 to 17.
            let swatches = try Self.swatches()
            for (x, y) in [(0, 0), (5, 0), (0, 3), (5, 3), (2, 1)] {
                #expect(picture[22 + x, 14 + y] == swatches[x, y], "texel \(x), \(y)")
                // Mirrored about its middle, from world (13.5, 10): points 31 to 36 by 22 to 25.
                #expect(picture[31 + (5 - x), 22 + y] == swatches[x, y], "mirrored texel \(x), \(y)")
                // In screen space, from point (1, 24).
                #expect(picture[1 + x, 24 + y] == swatches[x, y], "screen texel \(x), \(y)")
            }
            // The quarter turn about its middle: 4 by 2 world units become 2 by 4, points 30 to 33 by 4 to 11
            // (above point 7 the screen-space sprite lies over it).
            #expect(picture[30, 8] == .magenta && picture[33, 11] == .magenta && picture[29, 8] != .magenta && picture[34, 8] != .magenta)
            #expect(picture[31, 12] != .magenta && picture[31, 5] != .magenta)
            #expect(try Self.colours(picture).count >= 20)
        }
    }

    @Test(.requiresGPU) func `E-CAM-3 any drawable size: odd sizes and a view of one point`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        try renderer.setTexture("swatches", image: try Self.swatches())
        func picture(_ scale: Int, _ width: Int, _ height: Int, points: (Int, Int)) throws -> PixelImage {
            let image = try renderer.render(try Self.scene(pixelsPerPoint: Double(scale)), target: RenderTarget(width: width, height: height))
            let shown = try Self.pointPicture(image, pixelsPerPoint: scale, width: points.0, height: points.1)
            #expect(shown.uniform, "@\(scale)x at \(width) x \(height)")
            return shown.picture
        }
        // The drawable is whatever the layout gave: half a point over at @2x, a third at @3x, more or less than
        // the view. The whole points it holds are the picture's.
        let whole = try picture(3, 120, 90, points: (40, 30))
        #expect(try matchesExactly(try picture(2, 81, 61, points: (40, 30)), whole))
        #expect(try matchesExactly(try picture(3, 121, 91, points: (40, 30)), whole))
        #expect(try matchesExactly(try picture(1, 47, 33, points: (40, 30)), whole))
        // A narrower and a shorter drawable show the same points, fewer of them.
        let corner = try picture(3, 60, 39, points: (20, 13))
        let narrow = try picture(2, 41, 27, points: (20, 13))
        #expect(try matchesExactly(narrow, corner))
        for y in 0..<13 {
            for x in 0..<20 {
                #expect(corner[x, y] == whole[x, y])
            }
        }
        // A view of one point: one, four and nine pixels of one colour.
        let single = try picture(3, 3, 3, points: (1, 1))
        #expect(try matchesExactly(try picture(1, 1, 1, points: (1, 1)), single))
        #expect(try matchesExactly(try picture(2, 2, 2, points: (1, 1)), single))
        #expect(single[0, 0] == whole[0, 0])
    }

    @Test(.requiresGPU) func `E-CAM-3 control a camera that ignores the display scale is another picture`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        try renderer.setTexture("swatches", image: try Self.swatches())
        let target = RenderTarget(width: Self.view.width * 3, height: Self.view.height * 3)
        let double = try Self.pointPicture(
            try renderer.render(try Self.scene(pixelsPerPoint: 2), target: RenderTarget(width: Self.view.width * 2, height: Self.view.height * 2)),
            pixelsPerPoint: 2, width: Self.view.width, height: Self.view.height)
        // Broken: the @3x drawable is drawn with the @2x camera, as an engine that took points for pixels would.
        let broken = try Self.pointPicture(try renderer.render(try Self.scene(pixelsPerPoint: 2), target: target), pixelsPerPoint: 3, width: Self.view.width, height: Self.view.height)
        let control = try GoldenCheck.control(
            broken.picture, against: double.picture, tier: .nearExact(.exact), breaking: "the @3x drawable is drawn with the camera of @2x")
        #expect(control.passed, "\(control.summary)")
        #expect(!broken.uniform)
        // The control differs from the happy case in the camera's display scale alone.
        let right = try Self.pointPicture(try renderer.render(try Self.scene(pixelsPerPoint: 3), target: target), pixelsPerPoint: 3, width: Self.view.width, height: Self.view.height)
        #expect(right.uniform)
        #expect(try matchesExactly(right.picture, double.picture))
    }

    // MARK: E-CAM-4

    /// The view of the screen-space test: 48 x 32 points at @2x.
    static let screen = RenderTarget(width: 96, height: 64)

    /// The markers, in view points: an opaque one and a half-transparent one over the clear colour, a textured
    /// one, and an opaque one over the world.
    static let markers: [(rect: PixelRect, fill: Quad.Fill)] = [
        (PixelRect(x: 2, y: 2, width: 8, height: 6), .color(RGBA8(250, 200, 20))),
        (PixelRect(x: 2, y: 10, width: 8, height: 6), .color(RGBA8(0, 128, 128, 128))),
        (PixelRect(x: 12, y: 2, width: 6, height: 4), .texture("swatches")),
        (PixelRect(x: 30, y: 12, width: 10, height: 8), .color(RGBA8(200, 40, 220))),
    ]

    /// A world of tiles, quads and sprites under `camera`, with the markers over it in `space`. The world
    /// starts at x = 20 and the cameras used keep it right of point 20: the first three markers stand over
    /// the clear colour at either zoom, the fourth over the world.
    static func markerScene(camera: Camera, markers space: Sprite.Space) throws -> FrameDescription {
        var tiles = [Tile]()
        for j in 0..<4 {
            for i in 0..<5 {
                tiles.append(Tile(at: LatticePoint(i: i, j: j), fill: .color((i + j) % 2 == 0 ? RGBA8(30, 120, 40) : RGBA8(60, 160, 70))))
            }
        }
        var sprites = [
            Sprite(rect: PixelRect(x: 24, y: 6, width: 6, height: 4), layers: [SpriteLayer(fill: .texture("swatches"))]),
            Sprite(rect: PixelRect(x: -1.5, y: -3, width: 3, height: 3), layers: [SpriteLayer(fill: .color(RGBA8(128, 0, 0, 128)))], grid: GridPoint(i: 2, j: 3)),
        ]
        sprites += markers.map { Sprite(rect: $0.rect, layers: [SpriteLayer(fill: $0.fill)], space: space) }
        return FrameDescription(
            clearColor: RGBA8(16, 24, 64),
            quads: [Quad(x: 22, y: 20, width: 9, height: 5, color: .red), Quad(x: 34, y: 3, width: 7, height: 7, color: RGBA8(128, 128, 128, 128), blend: .premultipliedOver)],
            sprites: sprites, projection: try GridProjection.orthogonal(cell: 5, origin: WorldPoint(x: 20, y: 4)), tiles: tiles, camera: camera)
    }

    /// The identity at @2x, and the same view zoomed by 2 about the point (20, 4), where the world starts.
    static func zooms() throws -> (one: Camera, two: Camera) {
        let one = try Camera(pixelsPerPoint: 2)
        return (one, try one.zoomed(by: 2, about: ViewPoint(x: 20, y: 4)))
    }

    /// `image` with everything but the markers' pixels cleared: what the screen-space layer shows.
    static func markerPixels(of image: PixelImage) throws -> PixelImage {
        try expectedImage(width: image.width, height: image.height) { x, y in
            let inside = markers.contains { marker in
                let rect = marker.rect
                return Float(x) >= rect.x * 2 && Float(x) < (rect.x + rect.width) * 2 && Float(y) >= rect.y * 2 && Float(y) < (rect.y + rect.height) * 2
            }
            return inside ? image[x, y] : nil
        }
    }

    @Test(.requiresGPU) func `E-CAM-4 zoom 2 leaves a screen-space marker unchanged`() async throws {
        let cameras = try Self.zooms()
        #expect(cameras.two.scale == 2 && cameras.two.translation == ViewPoint(x: -20, y: -4))
        for layout in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: layout.restrictions)
            try renderer.setTexture("swatches", image: try Self.swatches())
            let one = try renderer.render(try Self.markerScene(camera: cameras.one, markers: .screen), target: Self.screen)
            let two = try renderer.render(try Self.markerScene(camera: cameras.two, markers: .screen), target: Self.screen)
            #expect(renderer.counters.renderPasses == layout.passes)
            // The markers' pixels are the same bytes at zoom 1 and at zoom 2.
            #expect(try matchesExactly(try Self.markerPixels(of: two), try Self.markerPixels(of: one)), "in \(layout.passes)")
            // And they are the markers: the opaque ones their colour, the textured one a texel per point.
            #expect(one[4, 4] == RGBA8(250, 200, 20) && one[19, 15] == RGBA8(250, 200, 20) && one[20, 15] == RGBA8(16, 24, 64))
            #expect(two[60, 24] == RGBA8(200, 40, 220) && two[79, 39] == RGBA8(200, 40, 220))
            let swatches = try Self.swatches()
            for (x, y) in [(0, 0), (5, 3), (3, 2)] {
                #expect(two[24 + 2 * x, 4 + 2 * y] == swatches[x, y] && two[25 + 2 * x, 5 + 2 * y] == swatches[x, y])
            }
            // The world under and around them did change: the zoom is not a no-op.
            var changed = 0
            for y in 0..<Self.screen.height {
                for x in 0..<Self.screen.width where one[x, y] != two[x, y] {
                    changed += 1
                }
            }
            #expect(changed > 1000)
            // Zoom 1 here is the identity, so the same markers drawn without a camera are these pixels again.
            var bare = try Self.markerScene(camera: cameras.one, markers: .screen)
            bare.camera = nil
            bare.tiles = []
            bare.quads = []
            bare.sprites = bare.sprites.suffix(Self.markers.count).map { sprite in
                var scaled = sprite
                scaled.rect = PixelRect(x: sprite.rect.x * 2, y: sprite.rect.y * 2, width: sprite.rect.width * 2, height: sprite.rect.height * 2)
                return scaled
            }
            let alone = try Self.markerPixels(of: try renderer.render(bare, target: Self.screen))
            // The fourth marker is opaque, so the world under it does not show; the others stand on the clear colour.
            #expect(try matchesExactly(try Self.markerPixels(of: one), alone), "in \(layout.passes)")
        }
    }

    @Test(.requiresGPU) func `E-CAM-4 control a marker in world space changes with the zoom`() async throws {
        let cameras = try Self.zooms()
        let renderer = try await HarnessGPU.makeRenderer()
        try renderer.setTexture("swatches", image: try Self.swatches())
        let one = try renderer.render(try Self.markerScene(camera: cameras.one, markers: .world), target: Self.screen)
        let two = try renderer.render(try Self.markerScene(camera: cameras.two, markers: .world), target: Self.screen)
        let control = try GoldenCheck.control(
            try Self.markerPixels(of: two), against: try Self.markerPixels(of: one), tier: .nearExact(.exact),
            breaking: "the markers are in world space")
        #expect(control.passed, "\(control.summary)")
        // The control differs from the happy case in the markers' space alone: at zoom 1, the identity, the two
        // spaces are the same place and the frames the same pixels.
        let screen = try renderer.render(try Self.markerScene(camera: cameras.one, markers: .screen), target: Self.screen)
        #expect(try matchesExactly(one, screen))
    }

    @Test(.requiresGPU) func `E-CAM-4 a screen-space tint over the whole view draws over every world sprite`() async throws {
        // What the layer is for: a tint. It is one more blend over whatever the world left, keyed sprites included.
        let renderer = try await HarnessGPU.makeRenderer()
        let camera = try Camera(scale: 2, translation: ViewPoint(x: 1, y: 1), pixelsPerPoint: 2)
        let tint = Sprite(rect: PixelRect(x: 0, y: 0, width: 8, height: 8), layers: [SpriteLayer(fill: .color(RGBA8(0, 0, 128, 128)))], space: .screen)
        let world = [
            Sprite(rect: PixelRect(x: 0, y: 0, width: 2, height: 2), layers: [SpriteLayer(fill: .color(.red))], order: SpriteOrder(band: 9, depth: 1, id: 1)),
            Sprite(rect: PixelRect(x: 1, y: 1, width: 2, height: 2), layers: [SpriteLayer(fill: .color(.green))]),
        ]
        let target = RenderTarget(width: 16, height: 16)
        // The tint is submitted first and has no key; it is still drawn last.
        let frame = FrameDescription(clearColor: .black, sprites: [tint] + world, camera: camera)
        let image = try renderer.render(frame, target: target)
        // The reference: the world sprites in target pixels, red over green (the keyed one last), then the tint.
        let reference = FrameDescription(
            clearColor: .black,
            sprites: [
                Sprite(rect: PixelRect(x: 6, y: 6, width: 8, height: 8), layers: [SpriteLayer(fill: .color(.green))]),
                Sprite(rect: PixelRect(x: 2, y: 2, width: 8, height: 8), layers: [SpriteLayer(fill: .color(.red))]),
                Sprite(rect: PixelRect(x: 0, y: 0, width: 16, height: 16), layers: [SpriteLayer(fill: .color(RGBA8(0, 0, 128, 128)))]),
            ])
        let expected = try SpriteReference.render(reference, target: target)
        let check = try NearExact.compare(image, expected, tolerance: NearExactTolerance(typicalDelta: 1, typicalPerMille: 1000, maximumDelta: 1))
        #expect(check.passed, "largest difference \(check.maximumDelta)")
        // Tinted, not covered and not untouched: red under half a blue.
        #expect(image[3, 3] != .red && image[3, 3] != RGBA8(0, 0, 128, 128) && image[3, 3]?.r ?? 0 > 100)
    }
}
