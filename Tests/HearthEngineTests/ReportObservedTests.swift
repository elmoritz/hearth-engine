import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// The observed half, the differences, the queries and the summary on values built in the test: every rule on
/// a synthetic map before a real one (E-RPT-4, -5, -6, -7).
@Suite struct ReportObservedTests {
    typealias Rect = (x: Int, y: Int, width: Int, height: Int)

    static let target = RenderTarget(width: 48, height: 32)

    /// Opaque-coloured sprites over whole-pixel rectangles, drawn in the order given.
    static func report(_ rects: [Rect], target: RenderTarget = target) throws -> FrameReport {
        let sprites = rects.map { rect in
            Sprite(
                rect: PixelRect(x: Float(rect.x), y: Float(rect.y), width: Float(rect.width), height: Float(rect.height)),
                layers: [SpriteLayer(fill: .color(.red))])
        }
        return try ReportFixtures.report(FrameDescription(sprites: sprites), target: target, .described())
    }

    /// The id of the topmost rectangle per pixel, painted with the test's own loop.
    static func paint(_ rects: [Rect], target: RenderTarget = target) -> [Int] {
        var ids = [Int](repeating: 0, count: target.width * target.height)
        for (index, rect) in rects.enumerated() {
            for y in 0..<target.height where y >= rect.y && y < rect.y + rect.height {
                for x in 0..<target.width where x >= rect.x && x < rect.x + rect.width {
                    ids[y * target.width + x] = index + 1
                }
            }
        }
        return ids
    }

    static func image(_ ids: [Int], target: RenderTarget = target) throws -> PixelImage {
        try TextureFixtures.image(width: target.width, height: target.height) { x, y in
            IDColor.color(of: ids[y * target.width + x]) ?? .clear
        }
    }

    static func measure(_ report: FrameReport, ids: [Int]) throws -> ObservedReport {
        let target = report.scene.target
        return try ObservedReport.measure(
            scene: report.scene, intended: report.intended, idImage: try image(ids, target: target),
            image: try PixelImage(width: target.width, height: target.height, filledWith: .black), gpu: "cpu",
            counters: ObservedReport.Counters(GPUCounters()), files: ReportFixtures.files("map"))
    }

    static func rects(_ rng: inout SplitMix64, count: ClosedRange<Int>) -> [Rect] {
        (0..<Int.random(in: count, using: &rng)).map { _ in
            (Int.random(in: -6...44, using: &rng), Int.random(in: -6...28, using: &rng), Int.random(in: 1...20, using: &rng),
             Int.random(in: 1...20, using: &rng))
        }
    }

    // MARK: E-RPT-4

    @Test func `E-RPT-4 the agreement rule on 1000 seeded synthetic maps`() throws {
        var grown = 0
        for seed in 0..<1000 {
            var rng = SplitMix64(seed: UInt64(seed))
            let rects = Self.rects(&rng, count: 1...1)
            var report = try Self.report(rects)
            var ids = Self.paint(rects)
            report.observed = try Self.measure(report, ids: ids)
            let rect = rects[0]
            // The visible part of the rectangle, exactly; and that lies inside the intended quad.
            let columns = (0..<Self.target.width).filter { $0 >= rect.x && $0 < rect.x + rect.width }
            let rows = (0..<Self.target.height).filter { $0 >= rect.y && $0 < rect.y + rect.height }
            let seen = try #require(report.observed?.drawables.first)
            if columns.isEmpty || rows.isEmpty {
                #expect(seen.bounds == nil && seen.visiblePixels == 0)
            } else {
                #expect(seen.bounds == PixelBox(minX: columns[0], minY: rows[0], maxX: columns[columns.count - 1], maxY: rows[rows.count - 1]))
                #expect(seen.visiblePixels == columns.count * rows.count)
            }
            #expect(report.disagreements().isEmpty)
            // One pixel of it outside its quad, wherever there is room on the target, and it no longer agrees.
            let outside = [(rect.x - 1, rect.y), (rect.x + rect.width, rect.y), (rect.x, rect.y - 1), (rect.x, rect.y + rect.height)]
            let side = seed % 4
            let (x, y) = outside[side]
            if x >= 0 && x < Self.target.width && y >= 0 && y < Self.target.height {
                ids[y * Self.target.width + x] = 1
                report.observed = try Self.measure(report, ids: ids)
                #expect(report.disagreements() == ["sprite:0"], "seed \(seed) at (\(x), \(y))")
                grown += 1
            }
        }
        // Each of the four sides was grown on many seeds.
        #expect(grown > 600)
    }

    @Test func `E-RPT-4 a box is held to its bounds rounded outward and to nothing without an observed half`() throws {
        var report = try Self.report([(4, 4, 8, 8)])
        #expect(report.disagreements().isEmpty)
        report.observed = try Self.measure(report, ids: Self.paint([(4, 4, 8, 8)]))
        func agrees(_ bounds: IntendedReport.Bounds?) -> Bool {
            var moved = report
            moved.intended.drawables[0].bounds = bounds
            return moved.disagreements().isEmpty
        }
        // The observed box is pixels 4...11 on both axes.
        #expect(agrees(IntendedReport.Bounds(minX: 4, minY: 4, maxX: 12, maxY: 12)))
        #expect(agrees(IntendedReport.Bounds(minX: 4.9, minY: 4.9, maxX: 11.1, maxY: 11.1)))
        #expect(!agrees(IntendedReport.Bounds(minX: 5, minY: 4, maxX: 12, maxY: 12)))
        #expect(!agrees(IntendedReport.Bounds(minX: 4, minY: 5, maxX: 12, maxY: 12)))
        #expect(!agrees(IntendedReport.Bounds(minX: 4, minY: 4, maxX: 11, maxY: 12)))
        #expect(!agrees(IntendedReport.Bounds(minX: 4, minY: 4, maxX: 12, maxY: 11)))
        // Seen, with nothing meant to be drawn: that is a disagreement too.
        #expect(!agrees(nil))
        // Nothing seen agrees with anything.
        report.observed = try Self.measure(report, ids: [Int](repeating: 0, count: 48 * 32))
        #expect(report.disagreements().isEmpty && report.observed?.drawables[0].bounds == nil)
    }

    // MARK: E-RPT-5

    @Test func `E-RPT-5 an id map of another size is refused`() throws {
        let report = try Self.report([(0, 0, 4, 4)])
        let right = try PixelImage(width: 48, height: 32, filledWith: .clear)
        for (width, height) in [(47, 32), (48, 33), (1, 1)] {
            let wrong = try PixelImage(width: width, height: height, filledWith: .clear)
            let error = HarnessError.sizeMismatch(width: width, height: height, expectedWidth: 48, expectedHeight: 32)
            #expect(throws: error) {
                try ObservedReport.measure(scene: report.scene, intended: report.intended, idImage: wrong, image: right, gpu: "", counters: .init(GPUCounters()), files: ReportFixtures.files("s"))
            }
            #expect(throws: error) {
                try ObservedReport.measure(scene: report.scene, intended: report.intended, idImage: right, image: wrong, gpu: "", counters: .init(GPUCounters()), files: ReportFixtures.files("s"))
            }
        }
    }

    @Test func `E-RPT-5 an id the report does not hold is refused`() throws {
        let report = try Self.report([(0, 0, 4, 4), (2, 2, 4, 4)])
        var ids = Self.paint([(0, 0, 4, 4), (2, 2, 4, 4)])
        #expect(try Self.measure(report, ids: ids).drawables.count == 2)
        ids[5] = 3
        #expect(throws: HarnessError.unknownMapID(3)) { try Self.measure(report, ids: ids) }
        ids[5] = 16_777_215
        #expect(throws: HarnessError.unknownMapID(16_777_215)) { try Self.measure(report, ids: ids) }
    }

    @Test func `E-RPT-5 a sprite off the target has no footprint`() throws {
        let rects: [Rect] = [(-10, 0, 10, 10), (48, 0, 4, 4), (0, -4, 4, 4), (0, 32, 4, 4), (0, 0, 2, 2)]
        let report = try Self.report(rects)
        let observed = try Self.measure(report, ids: Self.paint(rects))
        for drawable in observed.drawables.prefix(4) {
            #expect(drawable.footprintPixels == 0 && drawable.hidden == nil && drawable.hiddenBy.isEmpty && drawable.visiblePixels == 0)
        }
        #expect(observed.drawables[4].footprintPixels == 4 && observed.drawables[4].hidden == 0)
        // A glow has no footprint either: it covers nothing. A layer that is absent has none.
        let glow = Sprite(rect: PixelRect(x: 0, y: 0, width: 4, height: 4), layers: [
            SpriteLayer(fill: .color(.red), kind: .glow), SpriteLayer(fill: .color(.red), intensity: 0),
        ])
        let lit = try ReportFixtures.observed(try ReportFixtures.report(FrameDescription(sprites: [glow]), target: Self.target, .described()))
        #expect(lit.observed?.drawables[0].footprintPixels == 0 && lit.observed?.drawables[0].hidden == nil)
        #expect(ObservedReport.clipped(-5, 3.2, limit: 10) == 0..<4 && ObservedReport.clipped(8.5, 99, limit: 10) == 8..<10)
        #expect(ObservedReport.clipped(-9, -2, limit: 10) == 0..<0 && ObservedReport.clipped(12, 40, limit: 10) == 10..<10)
        #expect(ObservedReport.clipped(3, 3, limit: 10) == 3..<3 && ObservedReport.clipped(-3e38, 3e38, limit: 10) == 0..<10)
    }

    @Test func `E-RPT-5 a quarter hidden names its occluder and two occluders are listed the larger first`() throws {
        // B 16x16, A 8x8 over its corner: a quarter.
        let quarter: [Rect] = [(8, 8, 16, 16), (16, 16, 8, 8)]
        let observed = try Self.measure(try Self.report(quarter), ids: Self.paint(quarter))
        #expect(observed.drawables[0].hidden == 0.25 && observed.drawables[0].hiddenBy == [ObservedReport.Occluder(id: "sprite:1", pixels: 64)])
        #expect(observed.drawables[0].footprintPixels == 256 && observed.drawables[0].visiblePixels == 192)
        #expect(observed.drawables[1].hidden == 0 && observed.drawables[1].hiddenBy.isEmpty && observed.drawables[1].visiblePixels == 64)
        // What is behind does not hide: the same two the other way round.
        let behind: [Rect] = [(16, 16, 8, 8), (8, 8, 16, 16)]
        let under = try Self.measure(try Self.report(behind), ids: Self.paint(behind))
        #expect(under.drawables[1].hidden == 0 && under.drawables[0].hidden == 1 && under.drawables[0].visiblePixels == 0)
        #expect(under.drawables[0].hiddenBy == [ObservedReport.Occluder(id: "sprite:1", pixels: 64)])
        // Three occluders: 4, 16 and 4 pixels. The larger first, equal ones in draw order.
        let three: [Rect] = [(0, 0, 16, 16), (0, 0, 2, 2), (4, 4, 4, 4), (10, 10, 2, 2)]
        let several = try Self.measure(try Self.report(three), ids: Self.paint(three))
        #expect(several.drawables[0].hiddenBy == [
            ObservedReport.Occluder(id: "sprite:2", pixels: 16), ObservedReport.Occluder(id: "sprite:1", pixels: 4),
            ObservedReport.Occluder(id: "sprite:3", pixels: 4),
        ])
        #expect(several.drawables[0].hidden == 24.0 / 256)
    }

    @Test func `E-RPT-5 occlusion on 1000 seeded synthetic maps equals a brute-force count`() throws {
        var hiddenSomewhere = 0
        for seed in 0..<1000 {
            var rng = SplitMix64(seed: UInt64(seed))
            let rects = Self.rects(&rng, count: 1...6)
            let ids = Self.paint(rects)
            let observed = try Self.measure(try Self.report(rects), ids: ids)
            for (index, rect) in rects.enumerated() {
                var visible = 0
                var footprint = 0
                var hiders = [Int: Int]()
                for y in 0..<Self.target.height {
                    for x in 0..<Self.target.width {
                        let top = ids[y * Self.target.width + x]
                        if top == index + 1 { visible += 1 }
                        if x >= rect.x && x < rect.x + rect.width && y >= rect.y && y < rect.y + rect.height {
                            footprint += 1
                            if top != index + 1 { hiders[top, default: 0] += 1 }
                        }
                    }
                }
                let drawable = observed.drawables[index]
                #expect(drawable.visiblePixels == visible && drawable.footprintPixels == footprint, "seed \(seed) sprite \(index)")
                #expect(drawable.hidden == (footprint == 0 ? nil : Double(footprint - visible) / Double(footprint)))
                #expect(Dictionary(uniqueKeysWithValues: drawable.hiddenBy.map { ($0.id, $0.pixels) })
                    == Dictionary(uniqueKeysWithValues: hiders.map { ("sprite:\($0.key - 1)", $0.value) }))
                #expect(drawable.hiddenBy.map(\.pixels) == drawable.hiddenBy.map(\.pixels).sorted(by: >))
                hiddenSomewhere += hiders.isEmpty ? 0 : 1
            }
        }
        #expect(hiddenSomewhere > 300)
    }

    @Test func `E-RPT-5 a turned quad has the footprint of its area`() throws {
        let turned = Sprite(
            rect: PixelRect(x: 16, y: 8, width: 16, height: 16),
            layers: [SpriteLayer(fill: .color(.red), pose: .turned(degrees: 45, pivot: CanvasPoint(x: 8, y: 8)))])
        let report = try ReportFixtures.observed(try ReportFixtures.report(FrameDescription(sprites: [turned]), target: Self.target, .described()))
        let seen = try #require(report.observed?.drawables.first)
        // A 16x16 square on its corner: 256 pixels of area, give or take its edge.
        #expect(abs(seen.footprintPixels - 256) <= 24 && seen.visiblePixels == seen.footprintPixels && seen.hidden == 0)
        let diamond = try #require(report.intended.drawables[0].layers[0].draw?.quad)
        #expect(QuadGeometry.contains(diamond, x: 24, y: 16) && !QuadGeometry.contains(diamond, x: 17, y: 9))
        #expect(!QuadGeometry.contains(Array(diamond.prefix(3)), x: 24, y: 16))
    }

    // MARK: E-RPT-6

    static func canvas(_ width: Int = 32, _ height: Int = 16) throws -> PixelImage {
        try TextureFixtures.image(width: width, height: height) { x, y in RGBA8(UInt8(100 + x), UInt8(100 + y), 100) }
    }

    static func planted(_ base: PixelImage, _ blocks: [(Rect, Int)]) -> PixelImage {
        var image = base
        for (rect, delta) in blocks {
            for y in rect.y..<rect.y + rect.height {
                for x in rect.x..<rect.x + rect.width {
                    let color = base[x, y] ?? .clear
                    image.set(x: x, y: y, to: RGBA8(color.r, UInt8(Int(color.g) + delta), color.b))
                }
            }
        }
        return image
    }

    @Test func `E-RPT-6 a diff reports the metrics and the worst regions`() throws {
        let reference = try Self.canvas()
        let actual = Self.planted(reference, [((2, 2, 4, 4), 40), ((20, 8, 2, 6), 10)])
        let difference = try ImageDifference.compare(actual, reference, tier: .near)
        #expect(difference.maximumDelta == 40 && difference.pixelsOverTypical == 28 && difference.pixelCount == 512)
        #expect(!difference.passed && difference.tier == "near" && difference.omittedRegions == 0)
        #expect(difference.regions == [
            ImageDifference.Region(box: PixelBox(minX: 2, minY: 2, maxX: 5, maxY: 5), pixels: 16, maximumDelta: 40),
            ImageDifference.Region(box: PixelBox(minX: 20, minY: 8, maxX: 21, maxY: 13), pixels: 12, maximumDelta: 10),
        ])
        let flip = try FLIP.compare(actual, reference)
        #expect(difference.flipMean == flip.mean && difference.flipPercentile99 == flip.percentile99 && flip.mean > 0)
        // The FLIP tier judges by its own two limits, each on its own.
        #expect(try ImageDifference.compare(actual, reference, tier: .flip(FLIPThreshold(mean: flip.mean, percentile99: flip.percentile99))).passed)
        #expect(try !ImageDifference.compare(actual, reference, tier: .flip(FLIPThreshold(mean: flip.mean / 2, percentile99: 1))).passed)
        #expect(try !ImageDifference.compare(actual, reference, tier: .flip(FLIPThreshold(mean: 1, percentile99: flip.percentile99 / 2))).passed)
        let judged = try ImageDifference.compare(actual, reference, tier: .flip(FLIPThreshold(mean: 1, percentile99: 1)))
        #expect(judged.tier == "flip" && judged.regions == difference.regions && judged.passed)
        #expect(DifferenceTier.exact.name == "exact" && DifferenceTier.exact.regionDelta == 0 && DifferenceTier.near.regionDelta == 2)
        #expect(DifferenceTier.flip(FLIPThreshold(mean: 0, percentile99: 0)).regionDelta == 2)
    }

    @Test func `E-RPT-6 identical images report no difference and one changed pixel reports one region`() throws {
        let reference = try Self.canvas()
        for tier in [DifferenceTier.exact, .near, .flip(FLIPThreshold(mean: 0, percentile99: 0))] {
            let same = try ImageDifference.compare(reference, reference, tier: tier)
            #expect(same.passed && same.maximumDelta == 0 && same.pixelsOverTypical == 0 && same.regions.isEmpty)
            #expect(same.flipMean == 0 && same.flipPercentile99 == 0 && same.omittedRegions == 0)
        }
        let one = try ImageDifference.compare(Self.planted(reference, [((7, 3, 1, 1), 30)]), reference, tier: .exact)
        #expect(one.regions == [ImageDifference.Region(box: PixelBox(minX: 7, minY: 3, maxX: 7, maxY: 3), pixels: 1, maximumDelta: 30)])
        #expect(!one.passed && one.pixelsOverTypical == 1 && one.tier == "exact")
        // The difference is symmetric in where it is, whichever image is the reference.
        let other = try ImageDifference.compare(reference, Self.planted(reference, [((7, 3, 1, 1), 30)]), tier: .exact)
        #expect(other.regions == one.regions)
    }

    @Test func `E-RPT-6 images of two sizes do not diff`() throws {
        let error = GoldenError.sizeMismatch(actualWidth: 32, actualHeight: 16, expectedWidth: 16, expectedHeight: 16)
        #expect(throws: error) { try ImageDifference.compare(try Self.canvas(), try Self.canvas(16, 16), tier: .near) }
    }

    @Test func `E-RPT-6 the boundary of the tier`() throws {
        let reference = try Self.canvas()
        // Exactly the typical delta is no region and passes near; one more is a region.
        let two = try ImageDifference.compare(Self.planted(reference, [((1, 1, 1, 1), 2)]), reference, tier: .near)
        #expect(two.passed && two.regions.isEmpty && two.maximumDelta == 2 && two.pixelsOverTypical == 0)
        let three = try ImageDifference.compare(Self.planted(reference, [((1, 1, 1, 1), 3)]), reference, tier: .near)
        #expect(three.regions.count == 1 && three.pixelsOverTypical == 1)
        // One pixel of 512 over 2/255 is more than 0.1%: near fails; at 8 it would still pass the cap, at 9 not.
        #expect(!three.passed)
        let wide = try Self.canvas(64, 32)
        #expect(try ImageDifference.compare(Self.planted(wide, [((1, 1, 1, 1), 8)]), wide, tier: .near).passed)
        #expect(try !ImageDifference.compare(Self.planted(wide, [((1, 1, 1, 1), 9)]), wide, tier: .near).passed)
        // Exact fails at 1, and its regions start at 1.
        let exact = try ImageDifference.compare(Self.planted(reference, [((1, 1, 1, 1), 1)]), reference, tier: .exact)
        #expect(!exact.passed && exact.regions.count == 1 && exact.regions[0].maximumDelta == 1)
        #expect(try ImageDifference.compare(Self.planted(reference, [((1, 1, 1, 1), 1)]), reference, tier: .near).regions.isEmpty)
    }

    @Test func `E-RPT-6 more than eight regions`() throws {
        let reference = try Self.canvas(64, 16)
        // Twelve separate pixels, each worse than the one before.
        let blocks = (0..<12).map { index in ((x: index * 4, y: 2, width: 1, height: 1), 10 + index) }
        let many = try ImageDifference.compare(Self.planted(reference, blocks), reference, tier: .near)
        #expect(many.regions.count == 8 && many.omittedRegions == 4 && ImageDifference.regionLimit == 8)
        #expect(many.regions.map(\.maximumDelta) == [21, 20, 19, 18, 17, 16, 15, 14])
        #expect(many.regions.map(\.box.minX) == [44, 40, 36, 32, 28, 24, 20, 16])
        // Two blocks touching at a corner are one region; one pixel apart they are two.
        let touching = try ImageDifference.compare(Self.planted(reference, [((4, 4, 2, 2), 10), ((6, 6, 2, 2), 20)]), reference, tier: .near)
        #expect(touching.regions == [ImageDifference.Region(box: PixelBox(minX: 4, minY: 4, maxX: 7, maxY: 7), pixels: 8, maximumDelta: 20)])
        let apart = try ImageDifference.compare(Self.planted(reference, [((4, 4, 2, 2), 10), ((7, 7, 2, 2), 10)]), reference, tier: .near)
        #expect(apart.regions.count == 2)
        // Equal differences: the larger region first, then the upper, then the left.
        let ranked = ImageDifference.regions(
            Self.planted(reference, [((30, 8, 1, 1), 9), ((10, 8, 1, 1), 9), ((20, 2, 1, 1), 9), ((40, 4, 2, 1), 9)]), reference, over: 2)
        #expect(ranked.map(\.box.minX) == [40, 20, 10, 30])
    }

    @Test func `E-RPT-6 a 1x1 image and regions at the edge of the image`() throws {
        let dot = try PixelImage(width: 1, height: 1, filledWith: .red)
        let other = try PixelImage(width: 1, height: 1, filledWith: .blue)
        let single = try ImageDifference.compare(dot, other, tier: .near)
        #expect(single.regions == [ImageDifference.Region(box: PixelBox(minX: 0, minY: 0, maxX: 0, maxY: 0), pixels: 1, maximumDelta: 255)])
        #expect(try ImageDifference.compare(dot, dot, tier: .exact).passed)
        let reference = try Self.canvas(8, 8)
        let corners = try ImageDifference.compare(
            Self.planted(reference, [((0, 0, 2, 1), 30), ((7, 7, 1, 1), 20), ((0, 7, 1, 1), 10), ((7, 0, 1, 1), 5)]), reference, tier: .near)
        #expect(corners.regions.map(\.box) == [
            PixelBox(minX: 0, minY: 0, maxX: 1, maxY: 0), PixelBox(minX: 7, minY: 7, maxX: 7, maxY: 7),
            PixelBox(minX: 0, minY: 7, maxX: 0, maxY: 7), PixelBox(minX: 7, minY: 0, maxX: 7, maxY: 0),
        ])
        // A whole image that differs is one region of all of it.
        let all = try ImageDifference.compare(Self.planted(reference, [((0, 0, 8, 8), 50)]), reference, tier: .near)
        #expect(all.regions == [ImageDifference.Region(box: PixelBox(minX: 0, minY: 0, maxX: 7, maxY: 7), pixels: 64, maximumDelta: 50)])
    }

    @Test func `E-RPT-6 the regions cover exactly the pixels over the delta on 1000 seeded pairs`() throws {
        let reference = try Self.canvas(24, 16)
        for seed in 0..<1000 {
            var rng = SplitMix64(seed: UInt64(seed))
            let blocks = (0..<Int.random(in: 0...5, using: &rng)).map { _ in
                ((x: Int.random(in: 0...20, using: &rng), y: Int.random(in: 0...12, using: &rng), width: Int.random(in: 1...4, using: &rng),
                  height: Int.random(in: 1...4, using: &rng)), Int.random(in: 1...60, using: &rng))
            }
            let actual = Self.planted(reference, blocks)
            let delta = Int.random(in: 0...3, using: &rng)
            let regions = ImageDifference.regions(actual, reference, over: delta)
            var over = 0
            var worst = 0
            for y in 0..<16 {
                for x in 0..<24 {
                    let difference = abs(Int(actual[x, y]?.g ?? 0) - Int(reference[x, y]?.g ?? 0))
                    worst = max(worst, difference)
                    guard difference > delta else { continue }
                    over += 1
                    // Every such pixel is inside exactly the boxes it can belong to: at least one.
                    #expect(regions.contains { $0.box.minX <= x && x <= $0.box.maxX && $0.box.minY <= y && y <= $0.box.maxY })
                }
            }
            #expect(regions.reduce(0) { $0 + $1.pixels } == over, "seed \(seed)")
            #expect(regions.first?.maximumDelta ?? 0 == (worst > delta ? worst : 0))
            #expect(regions.map(\.maximumDelta) == regions.map(\.maximumDelta).sorted(by: >))
            #expect(regions.allSatisfy { $0.box.minX >= 0 && $0.box.maxX < 24 && $0.box.minY >= 0 && $0.box.maxY < 16 && $0.maximumDelta > delta })
            #expect(regions.allSatisfy { $0.pixels <= ($0.box.maxX - $0.box.minX + 1) * ($0.box.maxY - $0.box.minY + 1) })
        }
    }

    @Test func `E-RPT-6 a probe outside the target is refused and one inside is the pixel`() throws {
        let image = try Self.canvas(8, 4)
        for (x, y) in [(-1, 0), (0, -1), (8, 0), (0, 4), (8, 4), (Int.max, 0)] {
            #expect(throws: HarnessError.outsideTarget("pixel (\(x), \(y))")) {
                try ObservedReport.probe(x: x, y: y, image: image, idImage: nil, intended: nil)
            }
        }
        for (x, y) in [(0, 0), (7, 0), (0, 3), (7, 3)] {
            let probe = try ObservedReport.probe(x: x, y: y, image: image, idImage: nil, intended: nil)
            #expect(probe == ObservedReport.Probe(x: x, y: y, color: RGBA8(UInt8(100 + x), UInt8(100 + y), 100), id: nil))
        }
        // With a map and a legend, the probe names the drawable there; an id nobody has names none.
        let report = try Self.report([(0, 0, 4, 4), (2, 2, 4, 4)], target: RenderTarget(width: 8, height: 4))
        var ids = Self.paint([(0, 0, 4, 4), (2, 2, 4, 4)], target: RenderTarget(width: 8, height: 4))
        ids[7] = 9
        let map = try Self.image(ids, target: RenderTarget(width: 8, height: 4))
        func named(_ x: Int, _ y: Int) throws -> String? {
            try ObservedReport.probe(x: x, y: y, image: image, idImage: map, intended: report.intended).id
        }
        #expect(try named(0, 0) == "sprite:0" && named(3, 3) == "sprite:1" && named(6, 0) == nil && named(7, 0) == nil)
        #expect(try ObservedReport.probe(x: 0, y: 0, image: image, idImage: map, intended: nil).id == nil)
        #expect(IDMap(image: map)[8, 0] == nil && IDMap(image: map)[0, 4] == nil && IDMap(image: map)[-1, 0] == nil && IDMap(image: map)[0, -1] == nil)
        #expect(IDMap(image: map)[7, 3] == 0 && IDMap(image: map)[7, 0] == 9 && IDMap(image: map).width == 8 && IDMap(image: map).height == 4)
    }

    @Test func `E-RPT-6 a region with no pixel on the target is refused and one cut by the edge is clipped`() throws {
        let image = try Self.canvas(8, 4)
        for (x, y, width, height) in [(8, 0, 2, 2), (0, 4, 2, 2), (-2, 0, 2, 2), (0, -2, 2, 2), (2, 2, 0, 2), (2, 2, 2, 0), (2, 2, -1, 2)] {
            #expect(throws: HarnessError.outsideTarget("region (\(x), \(y), \(width), \(height))")) {
                try ObservedReport.region(x: x, y: y, width: width, height: height, image: image)
            }
        }
        let clipped = try ObservedReport.region(x: 6, y: 2, width: 10, height: 10, image: image)
        #expect(clipped.x == 6 && clipped.y == 2 && clipped.width == 2 && clipped.height == 2 && clipped.pixels == 4)
        #expect(clipped.min == RGBA8(106, 102, 100) && clipped.max == RGBA8(107, 103, 100) && clipped.mean == [106.5, 102.5, 100, 255])
        #expect(!clipped.uniform)
        let corner = try ObservedReport.region(x: -3, y: -3, width: 4, height: 4, image: image)
        #expect(corner.x == 0 && corner.y == 0 && corner.pixels == 1 && corner.uniform && corner.min == RGBA8(100, 100, 100) && corner.max == corner.min)
        // Any integers: a sum past Int's range is the edge it runs toward, never a trap.
        #expect(try ObservedReport.region(x: 6, y: 2, width: .max, height: .max, image: image) == clipped)
        #expect(throws: HarnessError.outsideTarget("region (\(Int.max), 0, \(Int.max), 2)")) {
            try ObservedReport.region(x: .max, y: 0, width: .max, height: 2, image: image)
        }
        #expect(throws: HarnessError.outsideTarget("region (\(Int.min), 0, \(Int.min), 2)")) {
            try ObservedReport.region(x: .min, y: 0, width: .min, height: 2, image: image)
        }
        #expect(ObservedReport.span(from: .min, length: .max, limit: 8) == 0..<0 && ObservedReport.span(from: -2, length: 5, limit: 8) == 0..<3)
        #expect(ObservedReport.span(from: 7, length: 5, limit: 8) == 7..<8 && ObservedReport.span(from: 9, length: 5, limit: 8) == 8..<8)
        #expect(ObservedReport.span(from: 1, length: .max, limit: 8) == 1..<8 && ObservedReport.span(from: -1, length: .min, limit: 8) == 0..<0)
        let whole = try ObservedReport.region(x: 0, y: 0, width: 8, height: 4, image: image)
        #expect(whole.pixels == 32 && whole.mean == [103.5, 101.5, 100, 255] && whole.min == RGBA8(100, 100, 100) && whole.max == RGBA8(107, 103, 100))
    }

    // MARK: E-RPT-7

    /// Rectangles 0 and 1 overlap; 2 is alone; 3 is off the target; 4 has no area.
    static let stack: [Rect] = [(4, 4, 12, 12), (10, 10, 12, 12), (30, 4, 6, 6), (60, 4, 4, 4), (0, 0, 0, 4)]

    @Test func `E-RPT-7 a query by id returns that entry`() async throws {
        let report = try await ReportFixtures.catalogue("depth", time: 0).report
        for drawable in report.intended.drawables {
            #expect(report.entry(id: drawable.id) == drawable)
        }
        #expect(report.intended.drawables.count == 7)
        #expect(report.entry(id: "sprite:99") == nil && report.entry(id: "quad:0") == nil && report.entry(id: "") == nil)
        #expect(report.observation(id: "sprite:0") == nil)
        let observed = try ReportFixtures.observed(report)
        #expect(observed.observation(id: "sprite:6")?.id == "sprite:6" && observed.observation(id: "nobody") == nil)
    }

    @Test func `E-RPT-7 a query by point returns the entries under it front to back`() throws {
        let report = try Self.report(Self.stack)
        #expect(report.entries(atX: 12.5, y: 12.5).map(\.id) == ["sprite:1", "sprite:0"])
        #expect(report.entries(atX: 5.5, y: 5.5).map(\.id) == ["sprite:0"] && report.entries(atX: 32, y: 6).map(\.id) == ["sprite:2"])
        #expect(report.entries(atX: 25, y: 25).isEmpty && report.entries(atX: -1, y: -1).isEmpty)
    }

    @Test func `E-RPT-7 a query by region returns the entries that intersect it`() async throws {
        let report = try await ReportFixtures.catalogue("depth", time: 0).report
        // Over the fence (72...104 by 8...32): its two slices and the animal walking between them, front first.
        #expect(report.entries(in: PixelRect(x: 74, y: 10, width: 28, height: 20)).map(\.id) == ["sprite:1", "sprite:2", "sprite:3"])
        let stacked = try Self.report(Self.stack)
        #expect(stacked.entries(in: PixelRect(x: 0, y: 0, width: 48, height: 32)).map(\.id) == ["sprite:2", "sprite:1", "sprite:0"])
        // Touching an edge is not overlapping; one hundredth inside is.
        #expect(stacked.entries(in: PixelRect(x: 0, y: 0, width: 4, height: 32)).isEmpty)
        #expect(stacked.entries(in: PixelRect(x: 0, y: 0, width: 4.01, height: 4.01)).map(\.id) == ["sprite:0"])
        #expect(stacked.entries(in: PixelRect(x: 36, y: 0, width: 4, height: 32)).isEmpty)
        #expect(stacked.entries(in: PixelRect(x: 35.99, y: 9.99, width: 4, height: 4)).map(\.id) == ["sprite:2"])
        #expect(stacked.entries(in: PixelRect(x: 30, y: 10, width: 6, height: 6)).isEmpty)
        #expect(stacked.entries(in: PixelRect(x: 30, y: 0, width: 6, height: 4)).isEmpty)
        #expect(stacked.entries(in: PixelRect(x: 12, y: 12, width: 0, height: 4)).isEmpty)
    }

    @Test func `E-RPT-7 a point on the edge of a quad follows the rule of the rasteriser`() throws {
        let report = try Self.report([(4, 4, 8, 8)])
        func hit(_ x: Float, _ y: Float) -> Bool { !report.entries(atX: x, y: y).isEmpty }
        // Left and top edges are inside, right and bottom are not: a pixel centre is covered or it is the next one's.
        #expect(hit(4, 4) && hit(4.5, 4.5) && hit(11.5, 11.5) && hit(11.999, 4))
        #expect(!hit(12, 4) && !hit(4, 12) && !hit(12.5, 8) && !hit(8, 12.5) && !hit(3.999, 8) && !hit(8, 3.999))
        // A mirrored quad has its corners the other way round and covers the same pixels.
        let mirrored = Sprite(rect: PixelRect(x: 4, y: 4, width: 8, height: 8), layers: [SpriteLayer(fill: .color(.red))], mirrorAxis: 4)
        let flipped = try ReportFixtures.report(FrameDescription(sprites: [mirrored]), target: Self.target, .described())
        let quad = try #require(flipped.intended.drawables[0].layers[0].draw?.quad)
        #expect(quad[0].x > quad[1].x)
        #expect(QuadGeometry.contains(quad, x: 4, y: 4) && QuadGeometry.contains(quad, x: 11.5, y: 11.5))
        #expect(!QuadGeometry.contains(quad, x: 12, y: 4) && !QuadGeometry.contains(quad, x: 4, y: 12) && !QuadGeometry.contains(quad, x: 3.9, y: 5))
    }

    @Test func `E-RPT-7 a culled drawable answers a query by id and no query by point`() throws {
        let report = try Self.report(Self.stack)
        #expect(report.entry(id: "sprite:3")?.culledReason == .offTarget && report.entry(id: "sprite:4")?.culledReason == .noArea)
        #expect(report.entries(atX: 61, y: 5).isEmpty)
        #expect(report.entries(in: PixelRect(x: 55, y: 0, width: 20, height: 20)).isEmpty)
        // Control: the same rectangle on a wider target is not culled, and both queries find it.
        let wide = try Self.report(Self.stack, target: RenderTarget(width: 80, height: 32))
        #expect(wide.entries(atX: 61, y: 5).map(\.id) == ["sprite:3"])
        #expect(wide.entries(in: PixelRect(x: 55, y: 0, width: 20, height: 20)).map(\.id) == ["sprite:3"])
    }

    @Test func `E-RPT-7 a turned sprite is hit inside its quad and missed inside its bounds`() throws {
        let turned = Sprite(
            rect: PixelRect(x: 16, y: 8, width: 16, height: 16),
            layers: [SpriteLayer(fill: .color(.red), pose: .turned(degrees: 45, pivot: CanvasPoint(x: 8, y: 8)))])
        let report = try ReportFixtures.report(FrameDescription(sprites: [turned]), target: Self.target, .described())
        let bounds = try #require(report.intended.drawables[0].bounds)
        #expect(bounds.minX < 13 && bounds.maxX > 35)
        #expect(report.entries(atX: 24, y: 16).count == 1 && report.entries(atX: 24, y: 6).count == 1)
        // The corner of the bounds is inside the box and outside the diamond.
        #expect(report.entries(atX: bounds.minX + 1, y: bounds.minY + 1).isEmpty)
        #expect(report.entries(in: PixelRect(x: bounds.minX, y: bounds.minY, width: 2, height: 2)).count == 1)
    }

    @Test func `E-RPT-7 queries on 1000 seeded reports equal a scan`() async throws {
        let library = try await ReportFixtures.library()
        var hits = 0
        for seed in 0..<1000 {
            var rng = SplitMix64(seed: UInt64(seed))
            let (frame, options) = ReportFixtures.frame(&rng)
            let report = try ReportFixtures.report(frame, options: options, library)
            let x = Float(Int.random(in: -8...104, using: &rng)) + 0.5
            let y = Float(Int.random(in: -8...72, using: &rng)) + 0.5
            let rect = PixelRect(x: x, y: y, width: Float(Int.random(in: 1...40, using: &rng)), height: Float(Int.random(in: 1...40, using: &rng)))
            var under = [String]()
            var inside = [String]()
            for drawable in report.intended.drawables.reversed() where !drawable.culled {
                let quads = drawable.layers.compactMap { $0.draw?.quad }
                if quads.contains(where: { QuadGeometry.contains($0, x: x, y: y) }) {
                    under.append(drawable.id)
                }
                let xs = quads.flatMap { $0.map(\.x) }
                let ys = quads.flatMap { $0.map(\.y) }
                if let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max(),
                    left < rect.x + rect.width, right > rect.x, top < rect.y + rect.height, bottom > rect.y
                {
                    inside.append(drawable.id)
                }
            }
            #expect(report.entries(atX: x, y: y).map(\.id) == under, "seed \(seed)")
            #expect(report.entries(in: rect).map(\.id) == inside, "seed \(seed)")
            hits += under.count + inside.count
        }
        #expect(hits > 200)
    }

    @Test func `E-RPT-7 the lists of a summary are capped and say what they left out`() throws {
        // 17 bands, 17 textures and, with one page to a draw, 17 batches.
        let library = TextureLibrary.described()
        let long = String(repeating: "n", count: 200)
        // Names of exactly the limit and of one scalar more: the first is whole, the second is cut.
        let exact = String(repeating: "m", count: 64)
        let over = String(repeating: "o", count: 65)
        var sprites = [Sprite]()
        for index in 0..<17 {
            let name = [0: long, 1: exact, 2: over][index] ?? "t\(index)"
            try library.install(TextureID(name), image: try SyntheticCorpus.flat(.red, width: 1, height: 1))
            for copy in 0...(index == 5 ? 2 : 0) {
                sprites.append(Sprite(
                    rect: PixelRect(x: Float(index), y: Float(copy), width: 1, height: 1), layers: [SpriteLayer(fill: .texture(TextureID(name)))],
                    order: SpriteOrder(band: index, depth: Float(copy), id: index)))
            }
        }
        var options = RenderOptions()
        options.controls.batchTextures = 1
        let report = try ReportFixtures.observed(
            try ReportFixtures.report(FrameDescription(sprites: sprites), options: options, target: Self.target, library))
        let summary = ReportSummary(report)
        #expect(summary.drawables == 19 && summary.layers == 19 && summary.draws == 19 && summary.absentLayers == 0 && summary.batchCount == 17)
        #expect(summary.bands.listed.count == 16 && summary.bands.omitted == 1 && summary.bands.listed.map(\.band) == Array(0..<16))
        #expect(summary.bands.listed[5].drawables == 3 && summary.bands.listed[4].drawables == 1)
        #expect(summary.textures.listed.count == 16 && summary.textures.omitted == 1 && summary.batches.listed.count == 16 && summary.batches.omitted == 1)
        // The most drawn first, then by name; the long name cut at 64 scalars and marked.
        #expect(summary.textures.listed[0] == ReportSummary.Texture(name: "t5", truncated: false, draws: 3))
        #expect(summary.textures.listed[1] == ReportSummary.Texture(name: exact, truncated: false, draws: 1))
        #expect(summary.textures.listed[2] == ReportSummary.Texture(name: String(repeating: "n", count: 64), truncated: true, draws: 1))
        #expect(summary.textures.listed[3] == ReportSummary.Texture(name: String(repeating: "o", count: 64), truncated: true, draws: 1))
        #expect(summary.textures.listed[4].name == "t10" && summary.textures.listed[5].name == "t11" && !summary.textures.listed[4].truncated)
        #expect(summary.visible == 19 && summary.observed && summary.culled == [0, 0, 0] && summary.mostHidden.listed.isEmpty)
        try ReportSchema.validate(summary.encoded(), as: .summary)
        #expect(ReportSummary.listLimit == 16 && ReportSummary.nameLimit == 64 && ReportSummary.byteLimit == 65_536)
        #expect(ReportSummary.cut(String(repeating: "x", count: 64)).count == 64 && ReportSummary.cut(String(repeating: "x", count: 65)).count == 64)
        // A list of exactly 16 leaves nothing out.
        #expect(ReportSummary.Capped(Array(0..<16)).omitted == 0 && ReportSummary.Capped(Array(0..<16)).listed.count == 16)
        #expect(ReportSummary.Capped(Array(0..<17)).omitted == 1 && ReportSummary.Capped([Int]()).listed.isEmpty)
    }

    @Test func `E-RPT-7 a summary counts what is absent culled unkeyed and hidden`() throws {
        var report = try Self.report(Self.stack + [(4, 4, 4, 4), (4, 4, 4, 4)])
        report.intended.drawables[1].layers.append(IntendedReport.Layer(
            kind: .glow, intensity: 0, fill: .color(.red), pose: .rest, reason: .faded, substitute: nil, draw: nil))
        let intendedOnly = ReportSummary(report)
        #expect(intendedOnly.visible == nil && !intendedOnly.observed && intendedOnly.mostHidden.listed.isEmpty)
        #expect(intendedOnly.drawables == 7 && intendedOnly.layers == 8 && intendedOnly.absentLayers == 2 && intendedOnly.draws == 6)
        #expect(intendedOnly.culled == [1, 0, 1] && intendedOnly.bands.listed == [ReportSummary.Band(band: nil, drawables: 7)])
        #expect(intendedOnly.textures.listed.isEmpty && intendedOnly.batchCount == 1)
        report = try ReportFixtures.observed(report)
        let summary = ReportSummary(report)
        // Sprite 5 is wholly under sprite 6; sprite 0 partly under 1, 5 and 6; the rest are not hidden at all.
        #expect(summary.visible == 4)
        #expect(summary.mostHidden.listed.map(\.id) == ["sprite:5", "sprite:0"] && summary.mostHidden.listed[0].hidden == 1)
        #expect(summary.mostHidden.listed[1].hidden == Double(36 + 16) / 144)
        try ReportSchema.validate(summary.encoded(), as: .summary)
        // Keyed and unkeyed drawables: the unkeyed first, then the bands in order, the least band included.
        report.intended.drawables[0].order = SpriteOrder(band: 2, depth: 0, id: 0)
        report.intended.drawables[1].order = SpriteOrder(band: .min, depth: 0, id: 1)
        report.intended.drawables[2].order = SpriteOrder(band: -1, depth: 0, id: 2)
        #expect(ReportSummary(report).bands.listed.map(\.band) == [nil, .min, -1, 2])
        #expect(ReportSummary(report).bands.listed.map(\.drawables) == [4, 1, 1, 1])
    }

    @Test func `E-RPT-7 the summary of the empty frame`() throws {
        let report = try Self.report([])
        let summary = ReportSummary(report)
        #expect(summary.drawables == 0 && summary.layers == 0 && summary.draws == 0 && summary.batchCount == 0 && summary.absentLayers == 0)
        #expect(summary.bands.listed.isEmpty && summary.textures.listed.isEmpty && summary.batches.listed.isEmpty && summary.visible == nil)
        #expect(summary.culled == [0, 0, 0] && summary.bands.omitted == 0)
        try ReportSchema.validate(summary.encoded(), as: .summary)
        #expect(ReportSummary(try ReportFixtures.observed(report)).visible == 0)
        #expect(ReportSummary.format == "hearth.frame-report-summary" && ReportSummary.version == 2)
        // Version 2 (HE-146): a frame without layers lists none, and a scene without a camera says so.
        #expect(summary.tileLayers.listed.isEmpty && summary.overlayLayers.listed.isEmpty && summary.tileLayers.omitted == 0)
        guard case .object(let root) = try SceneJSON.parse([UInt8](summary.encoded())), case .object(let scene)? = root["scene"] else {
            Issue.record("the summary is not an object with a scene")
            return
        }
        #expect(scene["camera"] == .null && root["version"] == .int(2))
        #expect(root["tileLayers"] == .object(["listed": .array([]), "omitted": .int(0)]) && root["overlayLayers"] == root["tileLayers"])
    }

    @Test func `E-RPT-7 a summary caps its layer lists at 16`() throws {
        var report = try Self.report([])
        report.intended.tileLayers = (0..<17).map { IntendedReport.LayerCulling(tiles: $0 + 1, listed: $0) }
        report.intended.overlayLayers = [IntendedReport.LayerCulling(tiles: 3, listed: 3)]
        let summary = ReportSummary(report)
        #expect(summary.tileLayers.listed.count == 16 && summary.tileLayers.omitted == 1 && summary.tileLayers.listed[15].tiles == 16)
        #expect(summary.overlayLayers.listed == [IntendedReport.LayerCulling(tiles: 3, listed: 3)] && summary.overlayLayers.omitted == 0)
        let bytes = summary.encoded()
        try ReportSchema.validate(bytes, as: .summary)
        guard case .object(let root) = try SceneJSON.parse([UInt8](bytes)), case .object(let layers)? = root["tileLayers"],
            case .array(let listed)? = layers["listed"]
        else {
            Issue.record("the summary has no layer list")
            return
        }
        #expect(listed.first == .object(["tiles": .int(1), "listed": .int(0), "culled": .int(1)]) && layers["omitted"] == .int(1))
    }

    /// 65,536 drawables on a 256x256 grid, 64 textures, 300 bands.
    static func grid() throws -> FrameReport {
        let library = TextureLibrary.described()
        for index in 0..<64 {
            try library.install(TextureID("grid/texture-\(index)"), image: try SyntheticCorpus.flat(.red, width: 1, height: 1))
        }
        var sprites = [Sprite]()
        sprites.reserveCapacity(65_536)
        for index in 0..<65_536 {
            sprites.append(Sprite(
                rect: PixelRect(x: Float(index % 256), y: Float(index / 256), width: 1, height: 1),
                layers: [SpriteLayer(fill: .texture(TextureID("grid/texture-\(index % 64)")))],
                order: SpriteOrder(band: index % 300, depth: Float(index / 256), id: index)))
        }
        return try ReportFixtures.report(FrameDescription(sprites: sprites), target: RenderTarget(width: 256, height: 256), library)
    }

    /// `grid()`, made once: the size test and its probe read it.
    static let gridReport = Result { try grid() }

    @Test func `E-RPT-7 the summary of a 256x256 scene is at most 64 KB`() throws {
        let report = try Self.gridReport.get()
        #expect(report.intended.drawables.count == 65_536)
        let summary = ReportSummary(report)
        let bytes = summary.encoded()
        #expect(bytes.count <= 65_536)
        #expect(summary.drawables == 65_536 && summary.draws == 65_536 && summary.bands.omitted == 284 && summary.textures.omitted == 48)
        #expect(summary.textures.listed.allSatisfy { $0.draws == 1024 } && summary.batches.omitted == summary.batchCount - 16)
        try ReportSchema.validate(bytes, as: .summary)
        // The report it sums up is not small: the bound is the summary's, not the scene's.
        #expect(summary.batchCount > 100)
    }

    @Test func `Perf E-RPT-7 summary bytes`() throws {
        let bytes = ReportSummary(try Self.gridReport.get()).encoded()
        print("PERF report.summary.bytes \(bytes.count) bytes count")
        #expect(bytes.count <= ReportSummary.byteLimit)
    }

    @Test func `E-RPT-7 any summary is at most 64 KB on 1000 seeded reports`() async throws {
        let library = try await ReportFixtures.library()
        var largest = 0
        for seed in 0..<1000 {
            var rng = SplitMix64(seed: UInt64(seed))
            let (frame, options) = ReportFixtures.frame(&rng)
            var report = try ReportFixtures.observed(try ReportFixtures.report(frame, options: options, library))
            // Names as long and as costly to write as they come: control characters, six bytes each once escaped.
            let long = String(repeating: "\u{1}", count: Int.random(in: 0...300, using: &rng))
            report.scene.name = long
            report.scene.view = long + "v"
            report.scene.sha256 = long
            for index in report.intended.drawables.indices {
                report.intended.drawables[index].id = "\(long)\(index)"
                report.intended.drawables[index].order = SpriteOrder(band: Int.random(in: Int.min...Int.max, using: &rng), depth: 0, id: index)
                for layer in report.intended.drawables[index].layers.indices {
                    report.intended.drawables[index].layers[layer].draw?.texture?.name = "\(long)\(index)-\(layer)\u{10000}"
                }
            }
            for index in report.observed?.drawables.indices ?? 0..<0 {
                report.observed?.drawables[index].id = "\(long)\(index)"
                report.observed?.drawables[index].hidden = 0.5
            }
            // Layer counts as long as they are written (HE-146): more layers than a list holds, the largest counts.
            report.intended.tileLayers = (0..<Int.random(in: 0...40, using: &rng)).map { _ in IntendedReport.LayerCulling(tiles: .max, listed: 0) }
            report.intended.overlayLayers = report.intended.tileLayers
            report.scene.camera = try Camera(scale: 1e-300, translation: ViewPoint(x: -.greatestFiniteMagnitude, y: .pi), pixelsPerPoint: 3)
            let bytes = ReportSummary(report).encoded()
            largest = max(largest, bytes.count)
            #expect(bytes.count <= ReportSummary.byteLimit, "seed \(seed)")
        }
        #expect(largest > 4000)
    }
}
