import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-SHAPE-1, -2, -3 and -5 on a real device, in the single pass and the two-pass fallback: a bar is the pixels
/// composited here at its anchor's place in the view, at any zoom; its fill ends where its fraction says, the
/// pixel the edge crosses mixed by the part filled; it lies over every world sprite and under screen space; and
/// a frame without bars is the bytes it was. Every expectation is computed in the test; no image is stored.
@Suite struct BarGPUTests {
    typealias Light = SpriteReference.Light

    static let target = RenderTarget(width: 96, height: 64)
    static let ground = RGBA8(40, 90, 160)
    static let fill = RGBA8(40, 200, 80)
    static let track = RGBA8(20, 20, 20, 160).premultiplied()
    static let glass = RGBA8(250, 210, 40, 128).premultiplied()
    /// The catalogue's bound: within 1/255 on every channel of every pixel.
    static let tolerance = NearExactTolerance(typicalDelta: 1, typicalPerMille: 1000, maximumDelta: 1)

    /// A bar as the test composites it: its rectangle in target pixels, in `Double`.
    struct Drawn {
        var left: Double
        var top: Double
        var width: Double
        var height: Double
        var fraction: Double
        var fill = BarGPUTests.fill
        var track = BarGPUTests.track
    }

    /// `bar` composited over `image`, written out here: a pixel is the bar's when its centre is inside the
    /// rectangle; the fill covers the part of the pixel left of `fraction * width`, the track the rest, mixed
    /// in premultiplied linear light and drawn premultiplied over what is there. Returns the pixels it covered.
    @discardableResult
    static func composite(_ bar: Drawn, over image: inout PixelImage) throws -> Int {
        let edge = bar.fraction * bar.width
        let (fill, track) = (SpriteReference.decode(bar.fill), SpriteReference.decode(bar.track))
        var covered = 0
        for y in 0..<image.height {
            for x in 0..<image.width {
                let (cx, cy) = (Double(x) + 0.5, Double(y) + 0.5)
                guard cx >= bar.left, cx < bar.left + bar.width, cy >= bar.top, cy < bar.top + bar.height else { continue }
                // The pixel spans half a pixel either side of its centre; the fill ends at `edge`.
                let filled = min(1, max(0, edge - (cx - bar.left) + 0.5))
                let source: Light = bar.fraction <= 0 ? track : bar.fraction >= 1 ? fill : track + (fill - track) * filled
                image.set(x: x, y: y, to: SpriteReference.encode(SpriteReference.over(source, SpriteReference.decode(try #require(image[x, y])))))
                covered += 1
            }
        }
        return covered
    }

    /// A rectangle of one opaque colour on whole pixels, written over `image`.
    static func paint(_ colour: RGBA8, x: Int, y: Int, width: Int, height: Int, over image: inout PixelImage) {
        for py in max(y, 0)..<min(y + height, image.height) {
            for px in max(x, 0)..<min(x + width, image.width) {
                image.set(x: px, y: py, to: colour)
            }
        }
    }

    static func blank(_ target: RenderTarget = target) throws -> PixelImage {
        try PixelImage(width: target.width, height: target.height, filledWith: ground)
    }

    static func passes(_ image: PixelImage, _ expected: PixelImage) throws -> Bool {
        try NearExact.compare(image, expected, tolerance: tolerance).passed
    }

    /// Whether `pixel` is there and within 1/255 of `colour` on every channel.
    static func near(_ pixel: RGBA8?, _ colour: RGBA8) -> Bool {
        pixel.map { $0.isWithin(1, of: colour) } ?? false
    }

    /// The pixels of `image` in a rectangle, as an image of their own.
    static func crop(_ image: PixelImage, x: Int, y: Int, width: Int, height: Int) throws -> PixelImage {
        try expectedImage(width: width, height: height) { px, py in image[x + px, y + py] }
    }

    // MARK: E-SHAPE-1

    /// A sprite standing on a grid point with a bar anchored to that point, 16 points above it. An orthogonal
    /// grid of 8 world units from (4, 4); the sprite is 6 by 6 world units on its foot.
    static let stand = GridPoint(i: 2, j: 3)
    static let barRect = PixelRect(x: -6.3, y: -16, width: 12, height: 2.5)

    static func standing(camera: Camera, fraction: Float, sized: Bool = false) throws -> FrameDescription {
        let sprite = Sprite(
            rect: PixelRect(x: -3, y: -6, width: 6, height: 6), layers: [SpriteLayer(fill: .color(.red))], order: SpriteOrder(id: 1), grid: stand)
        var frame = FrameDescription(
            clearColor: ground, sprites: [sprite], bars: [Bar(anchor: .grid(stand), rect: barRect, fraction: fraction, fill: fill, track: track)],
            projection: try GridProjection.orthogonal(cell: 8, origin: WorldPoint(x: 4, y: 4)), camera: camera)
        if sized {
            // The control: the bar as a sprite of the same numbers in world units, which the camera scales.
            frame.bars = []
            frame.sprites.append(Sprite(rect: barRect, layers: [SpriteLayer(fill: .color(fill))], order: SpriteOrder(id: 2), grid: stand))
        }
        return frame
    }

    /// The expectation for `standing`, written out: the anchor at world (20, 28), the camera's map, then the
    /// bar's rectangle in points, all times the display scale.
    static func standingExpected(camera: Camera, fraction: Double) throws -> (image: PixelImage, bar: Drawn) {
        let device = camera.pixelsPerPoint
        let (ax, ay) = (camera.translation.x + 20 * camera.scale, camera.translation.y + 28 * camera.scale)
        var image = try blank()
        let side = 6 * camera.scale * device
        paint(.red, x: Int((ax - 3 * camera.scale) * device), y: Int((ay - 6 * camera.scale) * device), width: Int(side), height: Int(side), over: &image)
        let bar = Drawn(left: (ax - 6.3) * device, top: (ay - 16) * device, width: 12 * device, height: 2.5 * device, fraction: fraction)
        try composite(bar, over: &image)
        return (image, bar)
    }

    /// Zoom 1 and zoom 2 at @2x: the anchor at view (22, 30) and at view (16, 26), whole pixels both.
    static func zooms() throws -> (one: Camera, two: Camera) {
        let one = try Camera(scale: 1, translation: ViewPoint(x: 2, y: 2), pixelsPerPoint: 2)
        return (one, try one.zoomed(by: 2, about: ViewPoint(x: 28, y: 34)))
    }

    @Test(.requiresGPU) func `E-SHAPE-1 a bar is the same pixels at two zooms, moved to where its sprite's anchor went`() async throws {
        let cameras = try Self.zooms()
        #expect(cameras.two.scale == 2 && cameras.two.viewPoint(of: WorldPoint(x: 20, y: 28)) == ViewPoint(x: 16, y: 26))
        for layout in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: layout.restrictions)
            var crops = [PixelImage]()
            for camera in [cameras.one, cameras.two] {
                let expected = try Self.standingExpected(camera: camera, fraction: 0.45)
                let image = try renderer.render(try Self.standing(camera: camera, fraction: 0.45), target: Self.target)
                #expect(renderer.counters.renderPasses == layout.passes)
                let result = try NearExact.compare(image, expected.image, tolerance: Self.tolerance)
                #expect(result.passed, "scale \(camera.scale) in \(layout.passes): \(result)")
                // 12 by 2.5 points at @2x: 24 by 5 pixels at either zoom, the left edge 12.6 pixels left of the anchor.
                let left = Int(expected.bar.left.rounded(.down)), top = Int(expected.bar.top)
                #expect(expected.bar.width == 24 && expected.bar.height == 5)
                crops.append(try Self.crop(image, x: left - 1, y: top - 1, width: 27, height: 7))
            }
            // The same picture, bytes for bytes, where the anchor went: the sprite under it is twice the size.
            #expect(try matchesExactly(crops[0], crops[1]), "in \(layout.passes)")
            #expect(crops[0][2, 2] == Self.fill && crops[0][0, 0] == Self.ground && crops[0][26, 6] == Self.ground)
            #expect(crops[0][23, 3] != Self.fill && crops[0][23, 3] != Self.ground)
        }
    }

    @Test(.requiresGPU) func `E-SHAPE-1 control a bar whose size follows the camera's scale fails the comparison`() async throws {
        let cameras = try Self.zooms()
        let renderer = try await HarnessGPU.makeRenderer()
        let expected = try Self.standingExpected(camera: cameras.two, fraction: 1)
        // Broken: the bar's rectangle taken as world units, so that the zoom doubles it.
        let control = try GoldenCheck.control(
            try renderer.render(try Self.standing(camera: cameras.two, fraction: 1, sized: true), target: Self.target), against: expected.image,
            tier: .nearExact(Self.tolerance), breaking: "the bar's rectangle is in world units and grows with the zoom")
        #expect(control.passed, "\(control.summary)")
        // The control differs from the happy case in the size alone: the bar passes at zoom 2, and at zoom 1,
        // where a world unit is a point, the broken frame passes too.
        #expect(try Self.passes(try renderer.render(try Self.standing(camera: cameras.two, fraction: 1), target: Self.target), expected.image))
        let one = try Self.standingExpected(camera: cameras.one, fraction: 1)
        #expect(try Self.passes(try renderer.render(try Self.standing(camera: cameras.one, fraction: 1, sized: true), target: Self.target), one.image))
    }

    // MARK: E-SHAPE-2

    /// Bars at fractions and sub-pixel places, opaque and translucent, with their rectangles in target pixels.
    static let rows: [Drawn] = [
        Drawn(left: 4, top: 2, width: 40, height: 4, fraction: 0.4),
        Drawn(left: 4.3, top: 8.2, width: 40, height: 4, fraction: 0.4),
        Drawn(left: 50.7, top: 2, width: 31, height: 3, fraction: 0.66, fill: glass, track: RGBA8(200, 30, 30)),
        Drawn(left: 4, top: 14, width: 40, height: 4, fraction: 0.5, fill: glass, track: .clear),
        // The edge inside the first pixel, and inside the last.
        Drawn(left: 4, top: 20, width: 40, height: 4, fraction: 0.0075),
        Drawn(left: 4, top: 26, width: 40, height: 4, fraction: 0.9925),
        // One pixel wide: half of it filled.
        Drawn(left: 60, top: 20, width: 1, height: 6, fraction: 0.5),
        // The edge on a pixel boundary: no pixel is mixed.
        Drawn(left: 50, top: 30, width: 32, height: 4, fraction: 0.25),
        // Partly off the target.
        Drawn(left: -10.4, top: 40, width: 30, height: 5, fraction: 0.5),
        Drawn(left: 80, top: 60.2, width: 30, height: 8, fraction: 0.4),
    ]

    static func bar(_ drawn: Drawn) -> Bar {
        Bar(
            anchor: .world(WorldPoint(x: drawn.left, y: drawn.top)), rect: PixelRect(x: 0, y: 0, width: Float(drawn.width), height: Float(drawn.height)),
            fraction: Float(drawn.fraction), fill: drawn.fill, track: drawn.track)
    }

    static func rowsFrame(_ rows: [Drawn] = rows) -> FrameDescription {
        FrameDescription(clearColor: ground, bars: rows.map(bar))
    }

    static func rowsExpected(_ rows: [Drawn] = rows) throws -> PixelImage {
        var image = try blank()
        for row in rows {
            try composite(row, over: &image)
        }
        return image
    }

    @Test(.requiresGPU) func `E-SHAPE-2 a bar is fill left of its fraction, track right of it and their mix on the pixel the edge crosses`() async throws {
        let expected = try Self.rowsExpected()
        for layout in bothPassLayouts {
            let renderer = try await SpriteGPUTests.renderer(layout.restrictions)
            let image = try renderer.render(Self.rowsFrame(), target: Self.target)
            let result = try NearExact.compare(image, expected, tolerance: Self.tolerance)
            #expect(result.passed, "in \(layout.passes): \(result)")
            // Ten bars are ten instances of one draw, then the final stage.
            #expect(renderer.counters.instances == 10 && renderer.counters.draws == 2 && renderer.counters.renderPasses == layout.passes)
            // Row 0: 40 pixels, 16 of them the fill, the track over the ground from there.
            let over = Self.track.composited(over: Self.ground)
            #expect(image[4, 3] == Self.fill && image[19, 3] == Self.fill && image[3, 3] == Self.ground && image[44, 3] == Self.ground)
            #expect(Self.near(image[20, 3], over) && Self.near(image[43, 3], over))
            // Row 7: the edge on a boundary, 8 pixels of fill and no mixed one.
            #expect(image[57, 31] == Self.fill && Self.near(image[58, 31], over))
            // The one-pixel bar: neither the fill nor the track, their half.
            #expect(image[60, 22] != Self.fill && image[60, 22] != nil && !Self.near(image[60, 22], over))
            // In a textured batch, among sprites of a page, the same bars are the same bytes.
            var among = Self.rowsFrame()
            among.sprites = [Sprite(rect: PixelRect(x: 86, y: 40, width: 8, height: 8), layers: [SpriteLayer(fill: .texture("ramp"))])]
            let textured = try renderer.render(among, target: Self.target)
            #expect(renderer.counters.draws == 2 && renderer.counters.instances == 11)
            let ramp = try renderer.render(FrameDescription(clearColor: Self.ground, sprites: among.sprites), target: Self.target)
            var differing = 0
            for y in 0..<Self.target.height {
                for x in 0..<Self.target.width where textured[x, y] != (x >= 86 && y >= 40 && y < 48 ? ramp[x, y] : image[x, y]) {
                    differing += 1
                }
            }
            #expect(differing == 0, "in \(layout.passes)")
        }
    }

    @Test(.requiresGPU) func `E-SHAPE-2 the mixed pixel is the part of it the fill covers`() async throws {
        // One bar 20 pixels wide over black; the edge moves through pixel 7 in tenths of a pixel.
        let renderer = try await HarnessGPU.makeRenderer()
        let target = RenderTarget(width: 24, height: 4)
        var last = -1
        for tenth in 0...10 {
            let fraction = (7 + Double(tenth) / 10) / 20
            let drawn = Drawn(left: 2, top: 0, width: 20, height: 4, fraction: fraction, fill: .white, track: .black)
            let image = try renderer.render(FrameDescription(clearColor: .black, bars: [Self.bar(drawn)]), target: target)
            // Pixel 9 of the target is pixel 7 of the bar: its light is the covered part, encoded.
            let pixel = try #require(image[9, 2])
            let expected = ColorMathTests.encodedByte(Double(tenth) / 10)
            #expect(abs(Int(pixel.r) - expected) <= 1 && pixel.r == pixel.g && pixel.g == pixel.b && pixel.a == 255, "tenth \(tenth): \(pixel)")
            #expect(image[8, 2] == .white && image[10, 2] == .black, "tenth \(tenth)")
            // It rises with the fraction and never falls.
            #expect(Int(pixel.r) >= last)
            last = Int(pixel.r)
        }
        #expect(last == 255)
    }

    @Test(.requiresGPU) func `E-SHAPE-2 fraction 0 is the track and 1 the fill, as a colour draws them`() async throws {
        for layout in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: layout.restrictions)
            for (fraction, colour) in [(0.0, Self.track), (1.0, Self.fill), (-2.0, Self.track), (3.0, Self.fill)] {
                // At a sub-pixel place, where a mixed last pixel would show.
                let drawn = Drawn(left: 10.7, top: 5.3, width: 30, height: 6, fraction: fraction)
                let image = try renderer.render(Self.rowsFrame([drawn]), target: Self.target)
                let sprite = Sprite(rect: PixelRect(x: 10.7, y: 5.3, width: 30, height: 6), layers: [SpriteLayer(fill: .color(colour))])
                let plain = try renderer.render(FrameDescription(clearColor: Self.ground, sprites: [sprite]), target: Self.target)
                #expect(try matchesExactly(image, plain) && image.sha256 == plain.sha256, "fraction \(fraction) in \(layout.passes)")
                #expect(renderer.counters.renderPasses == layout.passes)
                #expect(Self.near(image[40, 8], colour.composited(over: Self.ground)) && image[41, 8] == Self.ground)
            }
        }
    }

    @Test(.requiresGPU) func `E-SHAPE-2 control a bar that ignores its fraction fails the comparison`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let expected = try Self.rowsExpected()
        // Broken: every bar full, as a shader that never read the fraction would draw them.
        let full = Self.rows.map { row -> Drawn in
            var row = row
            row.fraction = 1
            return row
        }
        let control = try GoldenCheck.control(
            try renderer.render(Self.rowsFrame(full), target: Self.target), against: expected, tier: .nearExact(Self.tolerance),
            breaking: "every bar drawn full whatever its fraction")
        #expect(control.passed, "\(control.summary)")
        // Broken the other way: the edge one pixel further.
        let shifted = Self.rows.map { row -> Drawn in
            var row = row
            row.fraction += 1 / row.width
            return row
        }
        let moved = try GoldenCheck.control(
            try renderer.render(Self.rowsFrame(shifted), target: Self.target), against: expected, tier: .nearExact(Self.tolerance),
            breaking: "every bar's edge one pixel right of its fraction")
        #expect(moved.passed, "\(moved.summary)")
        // The controls differ from the happy case in the fraction alone.
        #expect(try Self.passes(try renderer.render(Self.rowsFrame(), target: Self.target), expected))
    }

    // MARK: E-SHAPE-3

    /// A small sprite at the back with its bar, and a taller opaque sprite standing in front of it that covers
    /// where the bar is. Then a translucent screen sprite over part of the bar, and a second bar over the first.
    /// With `asSprite` the first bar is a sprite keyed as a part of the rear sprite: the control.
    static func crowd(asSprite: Bool = false) throws -> FrameDescription {
        let rear = GridPoint(i: 4, j: 2), front = GridPoint(i: 4, j: 3)
        var sprites = [
            // The screen sprite is listed first and still drawn last.
            Sprite(rect: PixelRect(x: 30, y: 4, width: 8, height: 12), layers: [SpriteLayer(fill: .color(glass))], space: .screen),
            Sprite(rect: PixelRect(x: -6, y: -30, width: 12, height: 30), layers: [SpriteLayer(fill: .color(.blue))], order: SpriteOrder(band: 5, depth: 2, id: 2), grid: front),
            Sprite(rect: PixelRect(x: -3, y: -6, width: 6, height: 6), layers: [SpriteLayer(fill: .color(.red))], order: SpriteOrder(band: 5, depth: 1, id: 1), grid: rear),
        ]
        var bars = [
            Bar(anchor: .grid(rear), rect: PixelRect(x: -8, y: -12, width: 16, height: 3), fraction: 0.5, fill: fill, track: track),
            Bar(anchor: .grid(rear), rect: PixelRect(x: -2, y: -14, width: 4, height: 6), fraction: 0.5, fill: .white, track: glass),
        ]
        if asSprite {
            bars.removeFirst()
            sprites.append(Sprite(
                rect: PixelRect(x: -8, y: -12, width: 16, height: 3), layers: [SpriteLayer(fill: .color(fill))],
                order: SpriteOrder(band: 5, depth: 1, id: 1, part: 1), grid: rear))
        }
        return FrameDescription(
            clearColor: ground, sprites: sprites, bars: bars, projection: try GridProjection.orthogonal(cell: 8, origin: WorldPoint(x: 4, y: 4)))
    }

    /// `crowd` composited here in the order the catalogue states: the world's sprites far to near, the bars in
    /// list order, the screen sprite. The rear sprite stands at (36, 20), the front one at (36, 28).
    static func crowdExpected() throws -> PixelImage {
        var image = try blank()
        paint(.red, x: 33, y: 14, width: 6, height: 6, over: &image)
        paint(.blue, x: 30, y: -2, width: 12, height: 30, over: &image)
        try composite(Drawn(left: 28, top: 8, width: 16, height: 3, fraction: 0.5), over: &image)
        try composite(Drawn(left: 34, top: 6, width: 4, height: 6, fraction: 0.5, fill: .white, track: glass), over: &image)
        try composite(Drawn(left: 30, top: 4, width: 8, height: 12, fraction: 1, fill: glass, track: glass), over: &image)
        return image
    }

    @Test(.requiresGPU) func `E-SHAPE-3 a bar is drawn over a taller sprite standing in front of its own`() async throws {
        let expected = try Self.crowdExpected()
        for layout in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: layout.restrictions)
            let image = try renderer.render(try Self.crowd(), target: Self.target)
            let result = try NearExact.compare(image, expected, tolerance: Self.tolerance)
            #expect(result.passed, "in \(layout.passes): \(result)")
            #expect(renderer.counters.renderPasses == layout.passes && renderer.counters.instances == 5)
            // The taller sprite hides the rear one, and the bar lies over the taller sprite, outside it too.
            #expect(image[35, 17] == .blue && image[31, 20] == .blue && image[28, 9] == Self.fill && image[29, 9] == Self.fill)
            // Right of the screen sprite the track over the blue sprite, and beside it over the ground.
            #expect(Self.near(image[40, 9], Self.track.composited(over: .blue)))
            #expect(Self.near(image[43, 9], Self.track.composited(over: Self.ground)))
        }
    }

    @Test(.requiresGPU) func `E-SHAPE-3 a screen sprite is drawn over a bar and a later bar over an earlier one`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let image = try renderer.render(try Self.crowd(), target: Self.target)
        // The second bar's white half over the first bar's fill, then the glass of the screen sprite over both.
        #expect(Self.near(image[34, 9], Self.glass.composited(over: .white)))
        #expect(Self.near(image[31, 9], Self.glass.composited(over: Self.fill)))
        #expect(image[34, 9] != image[31, 9] && image[29, 9] == Self.fill)
        // Without the screen sprite the bars are what is on top; without the second bar the first shows through.
        var frame = try Self.crowd()
        frame.sprites.removeFirst()
        let bare = try renderer.render(frame, target: Self.target)
        #expect(bare[34, 9] == .white && bare[31, 9] == Self.fill)
        frame.bars.removeLast()
        #expect(try renderer.render(frame, target: Self.target)[34, 9] == Self.fill)
        // The other list order is the other picture.
        var swapped = try Self.crowd()
        swapped.sprites.removeFirst()
        swapped.bars.reverse()
        #expect(try renderer.render(swapped, target: Self.target)[34, 9] == Self.fill)
    }

    @Test(.requiresGPU) func `E-SHAPE-3 control a bar drawn as a sprite of its own sprite's key is hidden by the taller sprite`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let expected = try Self.crowdExpected()
        // Broken: the bar is a sprite in the world's order, a part of the sprite it belongs to.
        let broken = try renderer.render(try Self.crowd(asSprite: true), target: Self.target)
        let control = try GoldenCheck.control(
            broken, against: expected, tier: .nearExact(Self.tolerance), breaking: "the bar sorted with its sprite, behind the taller one")
        #expect(control.passed, "\(control.summary)")
        #expect(broken[40, 9] == .blue && broken[43, 9] != .blue)
        // The control differs from the happy case in the band alone.
        #expect(try Self.passes(try renderer.render(try Self.crowd(), target: Self.target), expected))
    }

    // MARK: E-SHAPE-5

    @Test(.requiresGPU) func `E-SHAPE-5 a frame renders the same bytes with no bar, with bars without area and with bars outside the view`() async throws {
        for layout in bothPassLayouts {
            let renderer = try await SpriteGPUTests.renderer(layout.restrictions)
            var frame = try Self.crowd()
            frame.sprites.append(Sprite(rect: PixelRect(x: 60, y: 30, width: 8, height: 8), layers: [SpriteLayer(fill: .texture("ramp"))]))
            frame.bars = []
            let plain = try renderer.render(frame, target: Self.target)
            let (instances, draws) = (renderer.counters.instances, renderer.counters.draws)
            #expect(instances == 4 && draws == 2)
            let none = [
                Bar(anchor: .world(WorldPoint(x: 20, y: 20)), rect: PixelRect(x: 0, y: 0, width: 0, height: 4), fraction: 0.5, fill: Self.fill),
                Bar(anchor: .grid(GridPoint(i: 1, j: 1)), rect: PixelRect(x: 0, y: 0, width: 12, height: -2), fraction: 0.5, fill: Self.fill),
            ]
            frame.bars = none
            let empty = try renderer.render(frame, target: Self.target)
            #expect(try matchesExactly(empty, plain) && empty.sha256 == plain.sha256, "in \(layout.passes)")
            // Not a draw and not an instance more.
            #expect(renderer.counters.instances == instances && renderer.counters.draws == draws && renderer.counters.renderPasses == layout.passes)
            // Outside the view on each side: instances the rasteriser clips, and the bytes of the frame.
            frame.bars = [(-40.0, 20.0), (120.0, 20.0), (20.0, -30.0), (20.0, 90.0)].map {
                Bar(anchor: .world(WorldPoint(x: $0.0, y: $0.1)), rect: PixelRect(x: 0, y: 0, width: 16, height: 3), fraction: 0.5, fill: Self.fill, track: Self.track)
            }
            let outside = try renderer.render(frame, target: Self.target)
            #expect(try matchesExactly(outside, plain) && outside.sha256 == plain.sha256, "in \(layout.passes)")
            #expect(renderer.counters.instances == instances + 4 && renderer.counters.draws == draws)
        }
    }

    @Test(.requiresGPU) func `E-SHAPE-5 a capture's id map gives a bar the pixels its fill and its track cover`() async throws {
        let target = RenderTarget(width: 14, height: 12)
        for layout in bothPassLayouts {
            let renderer = try await HarnessGPU.makeCapturingRenderer(restrictions: layout.restrictions)
            defer { #expect(renderer.counters.renderPasses == layout.passes) }
            try renderer.setTexture("ramp", image: try SpriteGPUTests.ramp())
            // In a solid batch, and in a textured one behind a sprite of a page.
            for textured in [false, true] {
                var sprites = [Sprite(rect: PixelRect(x: 0, y: 0, width: 12, height: 4), layers: [SpriteLayer(fill: .color(.red))])]
                if textured {
                    sprites.insert(Sprite(rect: PixelRect(x: 0, y: 4, width: 8, height: 8), layers: [SpriteLayer(fill: .color(.blue)), SpriteLayer(fill: .texture("ramp"))]), at: 0)
                }
                // Ten pixels, the left five the fill; the track is clear and owns nothing.
                let bar = Bar(anchor: .world(WorldPoint(x: 1, y: 1)), rect: PixelRect(x: 0, y: 0, width: 10, height: 2), fraction: 0.5, fill: Self.fill)
                var frame = FrameDescription(clearColor: Self.ground, sprites: sprites, bars: [bar])
                let capture = try renderer.capture(frame, target: target)
                let ids = IDMapGPUTests.ids(capture.idImage)
                let (red, own) = (textured ? 2 : 1, textured ? 3 : 2)
                #expect(capture.drawList.drawables.last?.source == .bar(0) && capture.drawList.mapIDs.last == UInt32(own))
                for y in 0..<4 {
                    for x in 0..<14 {
                        let filled = (1..<6).contains(x) && (1..<3).contains(y)
                        #expect(ids[y * 14 + x] == (filled ? own : x < 12 ? red : 0), "(\(x), \(y)) textured \(textured) in \(layout.passes)")
                    }
                }
                #expect(capture.image[3, 1] == Self.fill && capture.image[8, 1] == .red)
                // With a track that covers, the bar owns its whole rectangle.
                frame.bars[0].track = Self.track
                let whole = IDMapGPUTests.ids(try renderer.capture(frame, target: target).idImage)
                #expect((1..<11).allSatisfy { whole[14 + $0] == own && whole[28 + $0] == own } && whole[14] == red && whole[14 + 11] == red)
            }
        }
    }

    @Test(.requiresGPU) func `E-SHAPE-5 control a visible bar changes the bytes`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        var frame = try Self.crowd()
        frame.bars = []
        let plain = try renderer.render(frame, target: Self.target)
        // Broken: one bar in view.
        frame.bars = [Bar(anchor: .world(WorldPoint(x: 60, y: 40)), rect: PixelRect(x: 0, y: 0, width: 16, height: 3), fraction: 0.5, fill: Self.fill)]
        let control = try GoldenCheck.control(
            try renderer.render(frame, target: Self.target), against: plain, tier: .nearExact(.exact), breaking: "a bar in view")
        #expect(control.passed, "\(control.summary)")
        // The control differs from the happy case in that bar alone.
        frame.bars = []
        #expect(try matchesExactly(try renderer.render(frame, target: Self.target), plain))
    }
}

extension RGBA8 {
    /// Whether every channel is within `steps` of `other`'s.
    func isWithin(_ steps: Int, of other: RGBA8) -> Bool {
        abs(Int(r) - Int(other.r)) <= steps && abs(Int(g) - Int(other.g)) <= steps && abs(Int(b) - Int(other.b)) <= steps
            && abs(Int(a) - Int(other.a)) <= steps
    }
}
