#if DEBUG
import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-DBG-1 and -2 on a real device, in the single pass and the two-pass fallback: every debug shape is the
/// rasteriser's coverage of the quads written out here, composited over the clear colour, and a box's wireframe
/// lands on the corners the projection gives it. Every expectation is computed in the test; no image is stored.
/// Debug builds only, as the shapes are.
@Suite struct DebugGPUTests {
    typealias Point = SIMD2<Double>

    static let ground = RGBA8(30, 40, 60)
    static let colour = RGBA8(250, 220, 40)
    static let glass = RGBA8(40, 220, 250, 128).premultiplied()
    /// The catalogue's bound: within 1/255 on every channel of every pixel.
    static let tolerance = NearExactTolerance(typicalDelta: 1, typicalPerMille: 1000, maximumDelta: 1)
    /// How near an edge of a quad a pixel centre may lie before which side the rasteriser puts it on is its own
    /// rule's to say, and the test does not judge it.
    static let margin = 1e-3

    /// One quad as the test draws it: four corners around it and a colour.
    struct Drawn {
        var corners: [Point]
        var colour: RGBA8
    }

    /// A stroke from `a` to `b` in target pixels, `width` pixels wide: the ends moved half the width either way
    /// along the normal, its ends cut square.
    static func stroke(_ a: Point, _ b: Point, width: Double, _ colour: RGBA8 = colour) -> Drawn {
        let along = b - a
        let length = (along.x * along.x + along.y * along.y).squareRoot()
        let normal = Point(-along.y, along.x) / length * (width / 2)
        return Drawn(corners: [a + normal, b + normal, b - normal, a - normal], colour: colour)
    }

    /// How far inside the convex quad `corners` the point is: the least signed distance to its edges, positive inside.
    static func inside(_ point: Point, _ corners: [Point]) -> Double {
        var area = 0.0
        for k in 0..<corners.count {
            let (p, q) = (corners[k], corners[(k + 1) % corners.count])
            area += p.x * q.y - q.x * p.y
        }
        let sign = area < 0 ? -1.0 : 1.0
        var least = Double.infinity
        for k in 0..<corners.count {
            let (p, q) = (corners[k], corners[(k + 1) % corners.count])
            let edge = q - p
            let length = (edge.x * edge.x + edge.y * edge.y).squareRoot()
            least = Swift.min(least, sign * (edge.x * (point.y - p.y) - edge.y * (point.x - p.x)) / length)
        }
        return least
    }

    /// `quads` composited in order over the ground, pixel centre by pixel centre; a pixel within `margin` of an
    /// edge is taken from `rendered`, and counted.
    static func expected(_ quads: [Drawn], like rendered: PixelImage) throws -> (image: PixelImage, covered: Int, judged: Int) {
        var image = try PixelImage(width: rendered.width, height: rendered.height, filledWith: ground)
        var (covered, judged) = (0, 0)
        for y in 0..<image.height {
            for x in 0..<image.width {
                let centre = Point(Double(x) + 0.5, Double(y) + 0.5)
                var light = SpriteReference.decode(ground)
                var hit = false
                var near = false
                for quad in quads {
                    let depth = inside(centre, quad.corners)
                    if abs(depth) <= margin {
                        near = true
                    } else if depth > 0 {
                        light = SpriteReference.over(SpriteReference.decode(quad.colour), light)
                        hit = true
                    }
                }
                if near {
                    image.set(x: x, y: y, to: try #require(rendered[x, y]))
                    continue
                }
                judged += 1
                if hit {
                    covered += 1
                    image.set(x: x, y: y, to: SpriteReference.encode(light))
                }
            }
        }
        return (image, covered, judged)
    }

    // MARK: E-DBG-1

    static let target = RenderTarget(width: 96, height: 64)
    /// Zoom 2 from (2, 0): a world point is pixel `(2 + 2x, 2y)`.
    static func camera() throws -> Camera { try Camera(scale: 2, translation: ViewPoint(x: 2, y: 0)) }

    static func primitives() throws -> FrameDescription {
        var frame = FrameDescription(clearColor: ground, camera: try camera())
        frame.debugShapes = [
            // A 1 pt line on pixel row 10, from x 8 to x 28.
            .line(from: WorldPoint(x: 3, y: 5.25), to: WorldPoint(x: 13, y: 5.25), color: colour),
            .diamond(center: WorldPoint(x: 30, y: 8), size: WorldVector(x: 16, y: 10), color: colour, width: 1.5),
            .ellipse(in: WorldRect(x: 2, y: 14, width: 12, height: 8), color: colour, width: 2),
            .rect(WorldRect(x: 30, y: 20, width: 6.5, height: 5.25), filled: true, color: glass),
        ]
        return frame
    }

    /// The quads of `primitives` in target pixels, written out from the camera's map.
    static func primitiveQuads() -> [Drawn] {
        var quads = [stroke(Point(8, 10.5), Point(28, 10.5), width: 1)]
        let (top, right, bottom, left) = (Point(62, 6), Point(78, 16), Point(62, 26), Point(46, 16))
        quads += [stroke(top, right, width: 1.5), stroke(right, bottom, width: 1.5), stroke(bottom, left, width: 1.5), stroke(left, top, width: 1.5)]
        let (centre, a, b) = (Point(18, 36), 12.0, 8.0)
        let count = DebugShape.segments(radiusX: a, radiusY: b)
        func point(_ k: Int) -> Point {
            let angle = 2 * Double.pi * Double(k) / Double(count)
            return centre + Point(a * cos(angle), b * sin(angle))
        }
        quads += (0..<count).map { stroke(point($0), point($0 + 1), width: 2) }
        quads.append(Drawn(corners: [Point(62, 40), Point(75, 40), Point(75, 50.5), Point(62, 50.5)], colour: glass))
        return quads
    }

    @Test(.requiresGPU) func `E-DBG-1 a 1 pt line, a diamond, an ellipse and a filled rect land on their analytic pixels on both layouts`() async throws {
        let frame = try Self.primitives()
        for layout in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: layout.restrictions)
            let image = try renderer.render(frame, target: Self.target)
            #expect(renderer.counters.renderPasses == layout.passes)
            let expected = try Self.expected(Self.primitiveQuads(), like: image)
            let result = try NearExact.compare(image, expected.image, tolerance: Self.tolerance)
            #expect(result.passed, "in \(layout.passes): \(result)")
            // Nearly every pixel judged, and the shapes' share of them is what they cover.
            #expect(expected.judged >= Self.target.width * Self.target.height - 64 && expected.covered > 300, "\(expected.judged), \(expected.covered)")
            // The line is row 10 from x 8 to x 27, exactly.
            for x in 6..<30 {
                #expect(image[x, 10] == ((8..<28).contains(x) ? Self.colour : Self.ground), "x \(x)")
                #expect(image[x, 9] == Self.ground && image[x, 11] == Self.ground, "x \(x)")
            }
            // The diamond's four vertices, the filled rect's pixels over the ground.
            for vertex in [(62, 6), (77, 16), (62, 25), (46, 16)] {
                #expect(image[vertex.0, vertex.1] == Self.colour, "vertex \(vertex)")
            }
            let glass = SpriteReference.encode(SpriteReference.over(SpriteReference.decode(Self.glass), SpriteReference.decode(Self.ground)))
            for (x, y) in [(62, 40), (74, 40), (62, 49), (74, 49)] {
                #expect(image[x, y].map { $0.isWithin(1, of: glass) } == true, "(\(x), \(y))")
            }
            #expect(image[61, 40] == Self.ground && image[75, 45] == Self.ground && image[68, 50] == Self.ground)
        }
    }

    @Test(.requiresGPU) func `E-DBG-1 control a line drawn without the camera fails the comparison`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let frame = try Self.primitives()
        let image = try renderer.render(frame, target: Self.target)
        let expected = try Self.expected(Self.primitiveQuads(), like: image)
        var options = RenderOptions()
        options.controls.debugShapeCamera = false
        let control = try GoldenCheck.control(
            try renderer.render(frame, target: Self.target, options: options), against: expected.image,
            tier: .nearExact(Self.tolerance), breaking: "the shapes' world points are taken as target pixels, the camera ignored")
        #expect(control.passed, "\(control.summary)")
        #expect(try NearExact.compare(image, expected.image, tolerance: Self.tolerance).passed)
    }

    // MARK: E-DBG-2

    static let boxTarget = RenderTarget(width: 256, height: 192)
    static let origin = WorldPoint(x: 128, y: 64)

    /// The wireframe of the box of footprint 2 by 1 and height 1.5 standing on (1, 2, 0.5), alone in the frame.
    static func wireframe(_ projection: CorpusProjection, height: Bool = true) throws -> FrameDescription {
        var sprite = Sprite(rect: PixelRect(x: -4, y: -8, width: 8, height: 8), layers: [SpriteLayer(fill: .color(.red))], order: SpriteOrder(id: 1))
        sprite.grid = DebugPlanTests.stand
        sprite.box = DebugPlanTests.box
        var frame = FrameDescription(clearColor: ground, sprites: [sprite], projection: try projection.grid(origin: origin))
        frame.debugShapes = DebugShapes.wireframe(of: frame, boxes: colour, hits: glass, width: 2, height: height)
        frame.sprites = []
        return frame
    }

    /// The 12 edges of that box in target pixels, from the projection's integer axes.
    static func boxQuads(_ projection: CorpusProjection) -> [Drawn] {
        let (a, b, k) = (projection.axisI, projection.axisJ, projection.axisK)
        func corner(_ c: Int) -> Point {
            let (i, j, h) = (1 + (c & 1 == 0 ? 0 : 2.0), 2 + (c & 2 == 0 ? 0 : 1.0), 0.5 + (c & 4 == 0 ? 0 : 1.5))
            return Point(origin.x + i * Double(a.x) + j * Double(b.x) + h * Double(k.x), origin.y + i * Double(a.y) + j * Double(b.y) + h * Double(k.y))
        }
        // Each pair of corners that differ in one bit is an edge.
        var quads = [Drawn]()
        for c in 0..<8 {
            for bit in [1, 2, 4] where c & bit == 0 {
                quads.append(stroke(corner(c), corner(c | bit), width: 2))
            }
        }
        return quads
    }

    @Test(.requiresGPU) func `E-DBG-2 a box's wireframe lands on the analytic pixels on both layouts`() async throws {
        for layout in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: layout.restrictions)
            for kind in CorpusProjection.allCases {
                let image = try renderer.render(try Self.wireframe(kind), target: Self.boxTarget)
                #expect(renderer.counters.renderPasses == layout.passes)
                let quads = Self.boxQuads(kind)
                #expect(quads.count == 12)
                let expected = try Self.expected(quads, like: image)
                let result = try NearExact.compare(image, expected.image, tolerance: Self.tolerance)
                #expect(result.passed, "\(kind) in \(layout.passes): \(result)")
                #expect(expected.covered > 200 && expected.judged >= Self.boxTarget.width * Self.boxTarget.height - 400, "\(kind): \(expected.covered), \(expected.judged)")
            }
        }
    }

    @Test(.requiresGPU) func `E-DBG-2 control a box without its height fails the comparison`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        for kind in CorpusProjection.allCases {
            let image = try renderer.render(try Self.wireframe(kind), target: Self.boxTarget)
            let expected = try Self.expected(Self.boxQuads(kind), like: image)
            let control = try GoldenCheck.control(
                try renderer.render(try Self.wireframe(kind, height: false), target: Self.boxTarget), against: expected.image,
                tier: .nearExact(Self.tolerance), breaking: "the box flattened to its base, its height dropped")
            #expect(control.passed, "\(kind): \(control.summary)")
        }
    }
}
#endif
