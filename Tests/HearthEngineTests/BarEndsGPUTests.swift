import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// E-SHAPE-6, -7, -8 and -10 on a real device (HE-154): a soft bar's pixels are the coverage of its rounded
/// rectangle, computed here from samples; at edge width 0 a pixel is the bar's when its centre is inside it; the
/// fill grows over a sweep of fractions without a jump at either end; and the comparison sheet the owner decides
/// on is held to its stored reference, a candidate until the owner approves it.
@Suite struct BarEndsGPUTests {
    /// A bar as the test lays it out, in points; at a scale `s` its pixels are these numbers times `s`.
    struct Shape {
        var left: Double
        var top: Double
        var width: Double
        var height: Double
        var radius: Double

        func scaled(_ s: Double) -> Shape {
            Shape(left: left * s, top: top * s, width: width * s, height: height * s, radius: min(radius * s, min(width, height) * s / 2))
        }

        /// The signed distance from `(x, y)` to the rounded rectangle, negative inside: the inner box less the
        /// radius, then the disc of the radius around it.
        func distance(_ x: Double, _ y: Double) -> Double {
            let qx = abs(x - (left + width / 2)) - (width / 2 - radius)
            let qy = abs(y - (top + height / 2)) - (height / 2 - radius)
            return (max(qx, 0) * max(qx, 0) + max(qy, 0) * max(qy, 0)).squareRoot() + min(max(qx, qy), 0) - radius
        }

        func contains(_ x: Double, _ y: Double) -> Bool {
            distance(x, y) <= 0
        }

        /// The part of pixel `(x, y)` the rounded rectangle covers, from 16 by 16 samples.
        func coverage(_ x: Int, _ y: Int) -> Double {
            var inside = 0
            for sy in 0..<16 {
                for sx in 0..<16 where contains(Double(x) + (Double(sx) + 0.5) / 16, Double(y) + (Double(sy) + 0.5) / 16) {
                    inside += 1
                }
            }
            return Double(inside) / 256
        }

        /// Whether the pixel's square lies wholly inside (its four corners: the shape is convex), and whether it
        /// holds none of the shape (its distance to the inner box is at least the radius).
        func wholly(_ x: Int, _ y: Int) -> Bool {
            [(0.0, 0.0), (1, 0), (0, 1), (1, 1)].allSatisfy { distance(Double(x) + $0.0, Double(y) + $0.1) <= 0 }
        }

        func none(_ x: Int, _ y: Int) -> Bool {
            let dx = max(0, abs(Double(x) + 0.5 - (left + width / 2)) - (0.5 + width / 2 - radius))
            let dy = max(0, abs(Double(y) + 0.5 - (top + height / 2)) - (0.5 + height / 2 - radius))
            return (dx * dx + dy * dy).squareRoot() >= radius && (dx > 0 || dy > 0)
        }

        /// Whether the pixel's square holds a corner of the rectangle: only a square bar has one.
        func holdsCorner(_ x: Int, _ y: Int) -> Bool {
            guard radius == 0 else { return false }
            return [(left, top), (left + width, top), (left, top + height), (left + width, top + height)].contains { corner in
                corner.0 >= Double(x) && corner.0 <= Double(x + 1) && corner.1 >= Double(y) && corner.1 <= Double(y + 1)
            }
        }
    }

    /// `shape` as a bar of the frame: anchored at its top-left in points, an opaque white fill and a clear track.
    static func bar(_ shape: Shape, fraction: Float = 1, ends: Bar.Ends) -> Bar {
        Bar(
            anchor: .world(WorldPoint(x: shape.left, y: shape.top)), rect: PixelRect(x: 0, y: 0, width: Float(shape.width), height: Float(shape.height)),
            fraction: fraction, fill: .white, track: .clear, ends: ends)
    }

    static func frame(_ bars: [Bar], scale: Double) throws -> FrameDescription {
        FrameDescription(clearColor: .clear, bars: bars, camera: try Camera(pixelsPerPoint: scale))
    }

    // MARK: E-SHAPE-6

    /// Pills, a rounded bar and a square one, at whole, half and other sub-pixel places, in points.
    static let outlines = [
        Shape(left: 4, top: 3, width: 30, height: 6, radius: 3),
        Shape(left: 4.5, top: 12.5, width: 30, height: 6, radius: 3),
        Shape(left: 3.3, top: 21.7, width: 29.3, height: 5.4, radius: 2.7),
        Shape(left: 40.25, top: 3.6, width: 24, height: 8, radius: 1.5),
        Shape(left: 40.3, top: 16.3, width: 20, height: 5, radius: 0),
        Shape(left: 40, top: 25, width: 12, height: 3, radius: 1),
    ]
    static let tolerance = 0.1
    static let cornerTolerance = 0.25

    /// The pixels of `image` that are not the coverage of `shapes` at `scale`: each within the tolerance (on a
    /// square corner's pixel the corner's), 0 where the pixel holds none of a shape and 255 where it lies wholly
    /// inside one. The shapes do not touch.
    static func misses(_ image: PixelImage, _ shapes: [Shape], scale: Double) throws -> [String] {
        let pixels = shapes.map { $0.scaled(scale) }
        var misses = [String]()
        for y in 0..<image.height {
            for x in 0..<image.width {
                let alpha = Double(try #require(image[x, y]).a) / 255
                let shape = pixels.first { !$0.none(x, y) }
                guard let shape else {
                    if alpha != 0 { misses.append("(\(x), \(y)) \(alpha) outside every bar") }
                    continue
                }
                if shape.wholly(x, y) {
                    if alpha != 1 { misses.append("(\(x), \(y)) \(alpha) wholly inside") }
                    continue
                }
                let bound = shape.holdsCorner(x, y) ? cornerTolerance : tolerance
                let expected = shape.coverage(x, y)
                if abs(alpha - expected) > bound { misses.append("(\(x), \(y)) \(alpha) for \(expected)") }
            }
        }
        return misses
    }

    static func target(_ scale: Double) -> RenderTarget {
        RenderTarget(width: Int(68 * scale), height: Int(32 * scale))
    }

    @Test(.requiresGPU) func `E-SHAPE-6 a soft bar's pixels are the coverage of its rounded rectangle`() async throws {
        // The test's own judges: a pixel wholly inside covers 1, one with nothing of a bar 0, the rest between.
        let pill = Self.outlines[0]
        #expect(pill.wholly(10, 5) && pill.coverage(10, 5) == 1 && pill.none(10, 1) && pill.coverage(10, 1) == 0 && pill.none(10, 2) && !pill.none(10, 3))
        #expect(Self.outlines[1].coverage(10, 12) == 0.5 && Self.outlines[4].holdsCorner(40, 16) && !pill.holdsCorner(4, 3))
        for layout in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: layout.restrictions)
            for scale in [1.0, 2.0] {
                let bars = Self.outlines.map { Self.bar($0, ends: Bar.Ends(radius: Float($0.radius), edgeWidth: 1)) }
                let image = try renderer.render(try Self.frame(bars, scale: scale), target: Self.target(scale))
                #expect(renderer.counters.renderPasses == layout.passes && renderer.counters.instances == 6)
                let misses = try Self.misses(image, Self.outlines, scale: scale)
                #expect(misses.isEmpty, "@\(scale)x in \(layout.passes): \(misses.prefix(8))")
                // At 1x the half place's top row on the straight part is half the light, not none or all of it.
                if scale == 1 {
                    let edge = try #require(image[20, 12])
                    #expect(abs(Int(edge.a) - 128) <= 1, "\(edge)")
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-SHAPE-6 control the hard-edged bar of main fails the coverage comparison`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        // Broken: HE-15's bar, the rasteriser's edges; and the rounded bar with no ramp.
        let square = Self.outlines.map { Self.bar($0, ends: .square) }
        let hard = Self.outlines.map { Self.bar($0, ends: Bar.Ends(radius: Float($0.radius))) }
        for (bars, breaking) in [(square, "square and hard"), (hard, "rounded and hard")] {
            let image = try renderer.render(try Self.frame(bars, scale: 1), target: Self.target(1))
            #expect(try !Self.misses(image, Self.outlines, scale: 1).isEmpty, "\(breaking)")
        }
        // The control differs from the happy case in the ramp alone.
        let soft = Self.outlines.map { Self.bar($0, ends: Bar.Ends(radius: Float($0.radius), edgeWidth: 1)) }
        #expect(try Self.misses(try renderer.render(try Self.frame(soft, scale: 1), target: Self.target(1)), Self.outlines, scale: 1).isEmpty)
    }

    @Test(.requiresGPU) func `E-SHAPE-6 a soft bar among textured sprites on a frame that plans depth is the solid stage's bytes`() async throws {
        let projection = try ElevationGPUTests.stepProjection(.diamond48x28, ElevationGPUTests.stepCases[2])
        let target = ElevationGPUTests.target
        // A pill and a rounded bar at sub-pixel places in the corner the terrace leaves clear, soft and hard-edged.
        let shapes = [Shape(left: 4.3, top: 150.5, width: 40, height: 6, radius: 3), Shape(left: 4.6, top: 160.25, width: 30, height: 8, radius: 2)]
        var bars = [
            Self.bar(shapes[0], fraction: 0.37, ends: Bar.Ends(radius: 3, edgeWidth: 1)),
            Self.bar(shapes[1], fraction: 0.8, ends: Bar.Ends(radius: 2, edgeWidth: 2)),
        ]
        // One over a clear track, one over a track that covers: the fill's share is mixed in both stages.
        bars[1].track = RGBA8(30, 60, 200)
        // A raised ground and a textured sprite on the grid: the frame plans depth and the bars take its sprite range.
        let card = try ElevationSpriteGPUTests.textured([ElevationSpriteGPUTests.card(0, GridPoint(i: 1.5, j: 0.5), on: projection)])
        var raised = ElevationSpriteGPUTests.frame(projection, card)
        raised.clearColor = .clear
        raised.bars = bars
        let plan = try FramePlan(frame: raised, target: target, options: RenderOptions(), table: TextureTable.testing(resident: [ElevationSpriteGPUTests.page(0): (4, 4)]))
        let start = try #require(plan.spriteDepthStart)
        let barDraws = (plan.draws.count - 2)..<plan.draws.count
        #expect(plan.depthRange != nil && start < barDraws.lowerBound && barDraws.allSatisfy { plan.draws[$0].fragmentDepth })
        let batch = try #require(plan.batches.first { $0.draws.contains(barDraws.lowerBound) })
        #expect(batch.stage == .textured && batch.fragmentDepth && batch.draws.contains(barDraws.upperBound - 1) && batch.draws.lowerBound <= start)
        // The bars alone on a flat frame: the solid stage, no depth.
        let flat = FrameDescription(clearColor: .clear, bars: bars)
        let alone = try FramePlan(frame: flat, target: target, options: RenderOptions(), table: .empty)
        #expect(alone.depthRange == nil && alone.batches.count == 1 && alone.batches[0].stage == .solid && !alone.batches[0].fragmentDepth)
        // The corner the bars stand in, past their ramps: clear without them, so what they show there is theirs.
        let corner = (x: 0..<48, y: 146..<target.height)
        for on in try await ElevationSpriteGPUTests.texturedRenderers() {
            var bare = raised
            bare.bars = []
            let ground = try ElevationLayerGPUTests.render(bare, on)
            #expect(corner.y.allSatisfy { y in corner.x.allSatisfy { ground[$0, y] == .clear } }, "in \(on.passes)")
            let image = try ElevationLayerGPUTests.render(raised, on)
            let solid = try ElevationLayerGPUTests.render(flat, on)
            var differing = 0, covered = 0
            for y in corner.y {
                for x in corner.x {
                    if image[x, y] != solid[x, y] { differing += 1 }
                    if solid[x, y]?.a ?? 0 > 0 { covered += 1 }
                }
            }
            #expect(differing == 0 && covered > 400, "in \(on.passes): \(differing) differ, \(covered) covered")
            // Outside the corner the bars change nothing of the terrace and the sprite.
            var elsewhere = 0
            for y in 0..<target.height {
                for x in 0..<target.width where !(corner.x.contains(x) && corner.y.contains(y)) && image[x, y] != ground[x, y] {
                    elsewhere += 1
                }
            }
            #expect(elsewhere == 0, "in \(on.passes)")
        }
    }

    // MARK: E-SHAPE-7

    /// Hard rounded bars: pills, a corner radius, a radius held to half the width of a tall bar.
    static let rounded = [
        Shape(left: 4.25, top: 3.5, width: 30, height: 6, radius: 3),
        Shape(left: 4, top: 13, width: 24, height: 8, radius: 2),
        Shape(left: 40.7, top: 3.1, width: 5, height: 20, radius: 2.5),
        Shape(left: 50, top: 4.5, width: 14, height: 9, radius: 1.25),
    ]

    /// The pixels of `image` whose centre is inside a shape (scaled) and not 255, or outside every shape and not
    /// 0; centres within a thousandth of a pixel of an outline are the rasteriser's and the shader's to decide.
    static func centreMisses(_ image: PixelImage, _ shapes: [Shape], scale: Double) throws -> Int {
        let pixels = shapes.map { $0.scaled(scale) }
        var misses = 0
        for y in 0..<image.height {
            for x in 0..<image.width {
                let distance = pixels.map { $0.distance(Double(x) + 0.5, Double(y) + 0.5) }.min() ?? 1
                guard abs(distance) > 0.001 else { continue }
                let alpha = try #require(image[x, y]).a
                if alpha != (distance < 0 ? 255 : 0) { misses += 1 }
            }
        }
        return misses
    }

    @Test(.requiresGPU) func `E-SHAPE-7 at edge width 0 a pixel is the bar's when its centre is in the rounded rectangle`() async throws {
        // A radius past half the shorter side is held there: 2.5 on the 5-point-wide bar, asked 9.
        let bars = Self.rounded.enumerated().map { Self.bar($1, fraction: 0.5, ends: Bar.Ends(radius: $0 == 2 ? 9 : Float($1.radius))) }
        for layout in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: layout.restrictions)
            for scale in [1.0, 3.0] {
                // Fill and track both white: the bar's pixels whatever its fraction.
                let whole = bars.map { bar -> Bar in
                    var bar = bar
                    bar.track = .white
                    return bar
                }
                let image = try renderer.render(try Self.frame(whole, scale: scale), target: Self.target(scale))
                #expect(renderer.counters.renderPasses == layout.passes)
                #expect(try Self.centreMisses(image, Self.rounded, scale: scale) == 0, "@\(scale)x in \(layout.passes)")
                // The corners are cut: the square's corner pixel is clear, its middle row's end is the bar's.
                #expect(image[Int(4.25 * scale), Int(3.5 * scale)]?.a == 0 && image[Int(4.25 * scale) + 1, Int(6.5 * scale)]?.a == 255, "@\(scale)x")
            }
        }
    }

    @Test(.requiresGPU) func `E-SHAPE-7 control a bar whose radius is ignored fails the centre test`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        // Broken: every bar square, as a plan that dropped the radius would draw it.
        let square = Self.rounded.map { shape -> Bar in
            var bar = Self.bar(shape, ends: .square)
            bar.track = .white
            return bar
        }
        let image = try renderer.render(try Self.frame(square, scale: 3), target: Self.target(3))
        #expect(try Self.centreMisses(image, Self.rounded, scale: 3) > 0)
        // The control differs from the happy case in the radius alone.
        let rounded = Self.rounded.map { shape -> Bar in
            var bar = Self.bar(shape, ends: Bar.Ends(radius: Float(shape.radius)))
            bar.track = .white
            return bar
        }
        #expect(try Self.centreMisses(try renderer.render(try Self.frame(rounded, scale: 3), target: Self.target(3)), Self.rounded, scale: 3) == 0)
    }

    // MARK: E-SHAPE-8

    /// The filled area of `ends` over the sweep: per step of 200, every pixel's alpha summed over 255, for a bar of
    /// 40 by 6 points whose top-left is at whole device pixel 4, 3 or half a pixel further.
    static func sweep(_ renderer: OffscreenRenderer, ends: Bar.Ends, scale: Double, half: Bool, steps: ClosedRange<Int> = 0...200) throws -> [Double] {
        let offset = half ? 0.5 / scale : 0
        let shape = Shape(left: 4 / scale + offset, top: 3 / scale + offset, width: 40, height: 6, radius: 3)
        let target = RenderTarget(width: Int(48 * scale), height: Int(14 * scale))
        return try steps.map { step in
            let image = try renderer.render(try Self.frame([Self.bar(shape, fraction: Float(step) / 200, ends: ends)], scale: scale), target: target)
            var area = 0
            for y in 0..<target.height {
                for x in 0..<target.width {
                    area += Int(try #require(image[x, y]).a)
                }
            }
            return Double(area) / 255
        }
    }

    /// The most a step may add: its share of the bar's rectangle, and one 8-bit step on each pixel of the columns
    /// the edge's footprint moves through (two at edge width 1, three at 2) over the rows its ramp reaches.
    static func bound(scale: Double, edgeWidth: Double = 1) -> Double {
        let (width, height) = (40 * scale, 6 * scale)
        return width * height / 200 + (max(1, edgeWidth) + 1) * (height + edgeWidth + 1) / 255
    }

    @Test(.requiresGPU) func `E-SHAPE-8 a soft bar's filled area grows by its share of each step and never falls`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        #expect(Self.bound(scale: 1) == 1.2 + 16.0 / 255 && Self.bound(scale: 1, edgeWidth: 2) == 1.2 + 27.0 / 255)
        // Edge width 1 at 1x and 2x, and a wider ramp, whose footprint spans two pixels, at 1x.
        for (scale, edgeWidth) in [(1.0, 1.0), (2.0, 1.0), (1.0, 2.0)] {
            let ends = Bar.Ends(radius: 3, edgeWidth: Float(edgeWidth))
            for half in [false, true] {
                let areas = try Self.sweep(renderer, ends: ends, scale: scale, half: half)
                let steps = zip(areas.dropFirst(), areas).map { $0 - $1 }
                #expect(areas.first == 0, "@\(scale)x half \(half)")
                #expect(steps.allSatisfy { $0 >= 0 }, "@\(scale)x half \(half): falls at \(steps.firstIndex { $0 < 0 } ?? -1)")
                let (most, bound) = (steps.max() ?? 0, Self.bound(scale: scale, edgeWidth: edgeWidth))
                #expect(most <= bound, "@\(scale)x edge \(edgeWidth) half \(half): \(most) at \(steps.firstIndex(of: most) ?? -1)")
                // The first and the last step, just inside 0 and 1, are held to it like the rest.
                #expect(steps[0] <= bound && steps[199] <= bound && steps[0] > 0 && steps[199] > 0, "@\(scale)x edge \(edgeWidth) half \(half)")
                // At 1 the fill is the whole bar: the coverage of the bar drawn with its track white too, and within
                // a hundredth of the pill's area.
                var whole = Self.bar(Shape(left: 4 / scale + (half ? 0.5 / scale : 0), top: 3 / scale + (half ? 0.5 / scale : 0), width: 40, height: 6, radius: 3), fraction: 0.5, ends: ends)
                whole.track = .white
                let covered = try renderer.render(try Self.frame([whole], scale: scale), target: RenderTarget(width: Int(48 * scale), height: Int(14 * scale)))
                var total = 0
                for y in 0..<covered.height {
                    for x in 0..<covered.width {
                        total += Int(try #require(covered[x, y]).a)
                    }
                }
                #expect(areas.last == Double(total) / 255, "@\(scale)x half \(half)")
                let (width, height, radius) = (40 * scale, 6 * scale, 3 * scale)
                let pill = width * height - (4 - Double.pi) * radius * radius
                #expect(abs((areas.last ?? 0) - pill) <= pill / 100, "@\(scale)x half \(half): \(areas.last ?? 0) for \(pill)")
            }
        }
    }

    @Test(.requiresGPU) func `E-SHAPE-8 control the hard bar of main jumps in its first step at a half pixel place`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        // Broken: HE-15's bar, whose first pixel mixes as if the whole pixel were the bar's.
        let hard = try Self.sweep(renderer, ends: .square, scale: 1, half: true, steps: 0...1)
        #expect(hard[1] - hard[0] > Self.bound(scale: 1), "\(hard)")
        // The control differs from the happy case in the ends alone.
        let soft = try Self.sweep(renderer, ends: Bar.Ends(radius: 3, edgeWidth: 1), scale: 1, half: true, steps: 0...1)
        #expect(soft[1] - soft[0] <= Self.bound(scale: 1), "\(soft)")
    }

    // MARK: E-SHAPE-10

    /// The proposal shown to the owner: a ramp one device pixel wide, and a radius of half the bar's height.
    static let proposed = Bar.Ends(radius: 3, edgeWidth: 1)
    static let sheetFractions: [Float] = [0, 0.004, 0.5, 0.996, 1]
    static let sheetGround = RGBA8(110, 140, 90)
    static let sheetFill = RGBA8(60, 200, 90)
    static let sheetTrack = RGBA8(16, 16, 16, 192).premultiplied()
    static let referenceName = "E-SHAPE-10 soft-ends"

    /// One panel of the sheet at a display scale, 100 by 104 points: two columns of 40 by 6-point bars, HE-15's
    /// on the left and `right` on the right, ten rows of them: each fraction at a whole pixel place, then half a
    /// device pixel right and down.
    static func panel(scale: Double, right: Bar.Ends) throws -> FrameDescription {
        var bars = [Bar]()
        for row in 0..<10 {
            let offset = row % 2 == 1 ? 0.5 / scale : 0
            for column in 0..<2 {
                bars.append(Bar(
                    anchor: .world(WorldPoint(x: 4 + Double(column) * 48 + offset, y: 4 + Double(row) * 10 + offset)),
                    rect: PixelRect(x: 0, y: 0, width: 40, height: 6), fraction: sheetFractions[row / 2], fill: sheetFill, track: sheetTrack,
                    ends: column == 0 ? .square : right))
            }
        }
        return FrameDescription(clearColor: sheetGround, bars: bars, camera: try Camera(pixelsPerPoint: scale))
    }

    /// The left column of `panel` as HE-15 built it, with no `ends` named: what the sheet's square bars are held to.
    static func squareColumn(scale: Double) throws -> FrameDescription {
        let bars = (0..<10).map { row -> Bar in
            let offset = row % 2 == 1 ? 0.5 / scale : 0
            return Bar(
                anchor: .world(WorldPoint(x: 4 + offset, y: 4 + Double(row) * 10 + offset)), rect: PixelRect(x: 0, y: 0, width: 40, height: 6),
                fraction: sheetFractions[row / 2], fill: sheetFill, track: sheetTrack)
        }
        return FrameDescription(clearColor: sheetGround, bars: bars, camera: try Camera(pixelsPerPoint: scale))
    }

    /// The pixels of the panel's left half, 48 points wide, that are not HE-15's column's: the soft column begins
    /// half a pixel left of 52 points, so none of it lies there.
    static func squareMisses(_ renderer: OffscreenRenderer, scale: Int) throws -> Int {
        let target = RenderTarget(width: 100 * scale, height: 104 * scale)
        let panel = try renderer.render(try Self.panel(scale: Double(scale), right: Self.proposed), target: target)
        let column = try renderer.render(try Self.squareColumn(scale: Double(scale)), target: target)
        var misses = 0
        for y in 0..<target.height {
            for x in 0..<(48 * scale) where panel[x, y] != column[x, y] {
                misses += 1
            }
        }
        return misses
    }

    /// The comparison sheet: the panels at 1x, 2x and 3x side by side, 8 pixels apart, on the ground colour:
    /// 616 by 312 pixels, each panel's pixels as the renderer drew them.
    static func sheet(_ renderer: OffscreenRenderer, right: Bar.Ends) throws -> PixelImage {
        var sheet = try PixelImage(width: 616, height: 312, filledWith: sheetGround)
        var left = 0
        for scale in [1, 2, 3] {
            let target = RenderTarget(width: 100 * scale, height: 104 * scale)
            let panel = try renderer.render(try Self.panel(scale: Double(scale), right: right), target: target)
            #expect(renderer.counters.instances == 20)
            for y in 0..<target.height {
                for x in 0..<target.width {
                    sheet.set(x: left + x, y: y, to: try #require(panel[x, y]))
                }
            }
            left += target.width + 8
        }
        return sheet
    }

    @Test(.requiresGPU) func `E-SHAPE-10 the soft ends' comparison sheet matches its stored reference`() async throws {
        let directory = try ReportFixtures.directory("bar-ends-golden")
        defer { try? FileManager.default.removeItem(at: directory) }
        // The reference path: the single pass on a real GPU. Only its render is ever recorded.
        let single = try await HarnessGPU.makeRenderer()
        let image = try Self.sheet(single, right: Self.proposed)
        #expect(single.counters.renderPasses == 1 && single.capabilities.passLayout == .singlePass)
        #expect(image.width == 616 && image.height == 312 && image.isOpaque)
        // Soft ends are a choice until the owner approves the sheet: a bar is square unless told otherwise.
        #expect(Bar(anchor: .world(.zero), rect: PixelRect(x: 0, y: 0, width: 1, height: 1), fraction: 1, fill: .white).ends == .square)
        // The sheet's square cells are HE-15's draw: the left half of every panel is HE-15's column, byte for byte.
        for scale in [1, 2, 3] {
            #expect(try Self.squareMisses(single, scale: scale) == 0, "@\(scale)x")
        }

        let store = try EngineReference.store(deviceName: single.deviceName)
        let reference: PixelImage
        switch try EngineReference.resolve(name: Self.referenceName, candidate: image, in: store) {
        case .recorded(let candidate):
            Issue.record("\(candidate.file.path) was missing and is recorded as a candidate: a reference recorded in a run is not a pass of that run")
            return
        case .stored(let stored, let file):
            reference = stored
            let view = try String(contentsOf: file.view.view, encoding: .utf8)
            #expect(view.contains("\"reference_sha256\": \"\(file.sha256)\""))
            #expect(file.view.view == store.views.appendingPathComponent("E-SHAPE-10-soft-ends.view.json"))
            let family = try GPUFamily(deviceName: single.deviceName).name
            let path = "Tests/HearthEngineTests/References/\(family)/E-SHAPE-10-soft-ends.png"
            #expect(file.file == Repo.root.appendingPathComponent(path))
            // A reference that changed since the branch left main is shown beside the image it replaces.
            if let difference = try EngineReference.baseDifference(name: Self.referenceName, tier: .nearExact(.catalogue), base: Repo.bytesAtBase(path), in: store) {
                #expect(FileManager.default.fileExists(atPath: difference.diff.path))
            }
        }
        let outcome = try GoldenCheck.check(image, against: reference, tier: .nearExact(.catalogue), name: Self.referenceName, artifactDirectory: directory)
        #expect(outcome.passed, "\(outcome.summary)")
        // The two-pass fallback against the same file.
        let fallback = try await HarnessGPU.makeRenderer(restrictions: .floor)
        let second = try Self.sheet(fallback, right: Self.proposed)
        #expect(fallback.counters.renderPasses == 2)
        let other = try GoldenCheck.check(second, against: reference, tier: .nearExact(.catalogue), name: Self.referenceName + " two-pass", artifactDirectory: directory)
        #expect(other.passed, "two-pass: \(other.summary)")
    }

    @Test(.requiresGPU) func `E-SHAPE-10 control the sheet with every bar square fails its reference`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let reference = try EngineReference.store(deviceName: renderer.deviceName).read(name: Self.referenceName)
        // Broken: the right column drawn as HE-15 drew it, so both columns are square.
        let square = try Self.sheet(renderer, right: .square)
        let control = try GoldenCheck.control(square, against: reference, tier: .nearExact(.catalogue), breaking: "every bar square")
        #expect(control.passed, "\(control.summary)")
        // The control differs from the happy case in the right column's ends alone.
        let proposed = try GoldenCheck.check(
            try Self.sheet(renderer, right: Self.proposed), against: reference, tier: .nearExact(.catalogue), name: "control",
            artifactDirectory: FileManager.default.temporaryDirectory)
        #expect(proposed.passed)
    }
}
