import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-SHAPE-7 and -9 on the frame plan, with no device (HE-154): a bar's ends are square unless set and a square
/// bar is HE-15's bit for bit; any other bar is one instance on its rectangle widened by half its edge width,
/// with its shape in the instance; what cannot be planned or written is refused; and soft ends change no draw
/// and no batch.
@Suite struct BarEndsTests {
    typealias Instance = FramePlan.Instance

    static let fill = BarPlanTests.fill
    static let track = BarPlanTests.track
    /// The proposal the comparison sheet shows the owner: a one-pixel ramp and a pill.
    static let soft = Bar.Ends(radius: 1.5, edgeWidth: 1)

    /// A bar 16 by 3 points at world (40, 30), 8 points left of it and 12 above: target pixels (32, 18, 16, 3)
    /// without a camera.
    static func bar(fraction: Float = 0.25, rect: PixelRect = PixelRect(x: -8, y: -12, width: 16, height: 3), ends: Bar.Ends) -> Bar {
        Bar(anchor: .world(WorldPoint(x: 40, y: 30)), rect: rect, fraction: fraction, fill: fill, track: track, ends: ends)
    }

    static func plan(_ frame: FrameDescription, recording: Bool = false) throws(EngineError) -> FramePlan {
        try BarPlanTests.plan(frame, recording: recording)
    }

    static func shape(of plan: FramePlan, _ index: Int = 0) -> FramePlan.BarShape? {
        if case .bar(_, _, let shape) = plan.draws[index].source { shape } else { nil }
    }

    // MARK: E-SHAPE-7 square ends

    @Test func `E-SHAPE-7 a bar's ends are square unless set and a square bar plans HE-15's instance`() throws {
        let plain = Bar(anchor: .world(.zero), rect: PixelRect(x: 0, y: 0, width: 4, height: 2), fraction: 0.5, fill: Self.fill)
        #expect(plain.ends == .square && Bar.Ends.square == Bar.Ends(radius: 0, edgeWidth: 0) && Bar.Ends() == .square)
        #expect(Bar.Ends.square.radius == 0 && Bar.Ends.square.edgeWidth == 0)
        // Ends that come to 0 once placed are square: a negative radius or edge width counts as 0.
        let zeros = [Bar.Ends.square, Bar.Ends(radius: -3, edgeWidth: -1), Bar.Ends(radius: -0.0, edgeWidth: 0), Bar.Ends(radius: 0, edgeWidth: -.greatestFiniteMagnitude)]
        for camera in [nil, try Camera(scale: 3, translation: ViewPoint(x: 0.25, y: 0.5), pixelsPerPoint: 2)] {
            for fraction: Float in [0, 0.4, 1] {
                // HE-15's bar, built as it always was.
                let built = BarPlanTests.bar(fraction: fraction)
                let reference = try Self.plan(FrameDescription(bars: [built], camera: camera))
                for ends in zeros {
                    var bar = built
                    bar.ends = ends
                    let plan = try Self.plan(FrameDescription(bars: [bar], camera: camera))
                    #expect(plan.draws == reference.draws && plan.places == reference.places && plan.batches == reference.batches, "\(ends) at \(fraction)")
                    #expect(plan.instances == reference.instances && Self.shape(of: plan) == nil, "\(ends) at \(fraction)")
                    // A square bar's instance keeps the default clamp, whose x tells the shader it is square.
                    #expect(plan.instances[0].clamp == SIMD4(0, 0, 1, 1) && plan.instances[0].lod == 0)
                }
            }
        }
        // Between its ends HE-15's uv count pixels from the fill's edge; at 0 and 1 it is a colour.
        let between = try Self.plan(FrameDescription(bars: [Self.bar(fraction: 0.25, ends: Bar.Ends(radius: -1))]))
        #expect(between.draws[0].source == .bar(fill: Self.fill, track: Self.track) && between.places[0].uv == SIMD4(-4, 0, 12, 1))
        #expect(try Self.plan(FrameDescription(bars: [Self.bar(fraction: 0, ends: .square)])).draws[0].source == .color(Self.track))
    }

    // MARK: E-SHAPE-7 shaped bars

    @Test func `E-SHAPE-7 a shaped bar is the rectangle widened by half its edge width with its shape in the instance`() throws {
        let plan = try Self.plan(FrameDescription(bars: [Self.bar(ends: Bar.Ends(radius: 1, edgeWidth: 1))]))
        let shape = FramePlan.BarShape(size: SIMD2(16, 3), edge: 4, radius: 1, edgeWidth: 1)
        #expect(plan.draws == [FramePlan.Draw(source: .bar(fill: Self.fill, track: Self.track, shape: shape), blend: .premultipliedOver, shading: .identity)])
        // Half a pixel outside the rectangle (32, 18, 16, 3) on every side; the uv are the pixel's place in the bar.
        let place = plan.places[0]
        #expect(place.topLeft == SIMD2(31.5, 17.5) && place.topRight == SIMD2(48.5, 17.5) && place.bottomLeft == SIMD2(31.5, 21.5) && place.bottomRight == SIMD2(48.5, 21.5))
        #expect(place.uv == SIMD4(-0.5, -0.5, 16.5, 3.5) && !place.boxed && place.depth == nil)
        #expect(plan.batches == [FramePlan.Batch(draws: 0..<1, blend: .premultipliedOver, textures: [])])
        let instance = try #require(plan.instances.first)
        #expect(instance.flags == Instance.bar && instance.clamp == SIMD4(16, 3, 4, 1) && instance.lod == 1 && MemoryLayout<Instance>.stride == 128)
        #expect(instance.color == ColorPipeline.sceneColor(Self.fill) && instance.flat == ColorPipeline.sceneColor(Self.track))
        #expect(instance.uv == SIMD4(-0.5, -0.5, 16.5, 3.5) && instance.multiplier == .one && instance.desaturate == 0)
        // No pipeline of its own: the solid stage a colour uses.
        let key = PipelineKey.scene(plan.draws[0].source, blend: .premultipliedOver, layout: .singlePass, targetFormat: .bgra8Unorm)
        #expect(key == PipelineKey.scene(.color(.clear), blend: .premultipliedOver, layout: .singlePass, targetFormat: .bgra8Unorm))

        // The radius in device pixels, held to half the shorter side.
        func radius(_ ends: Bar.Ends, rect: PixelRect = PixelRect(x: -8, y: -12, width: 16, height: 3), display: Double? = nil) throws -> Float? {
            let camera = try display.map { try Camera(pixelsPerPoint: $0) }
            return Self.shape(of: try Self.plan(FrameDescription(bars: [Self.bar(rect: rect, ends: ends)], camera: camera)))?.radius
        }
        #expect(try radius(Bar.Ends(radius: 1)) == 1 && radius(Bar.Ends(radius: 1), display: 2) == 2 && radius(Bar.Ends(radius: 0.5), display: 3) == 1.5)
        // A radius far past the bar is a pill: half the height, and on a tall bar half the width.
        #expect(try radius(Bar.Ends(radius: 100)) == 1.5 && radius(Bar.Ends(radius: .greatestFiniteMagnitude), display: 3) == 4.5)
        #expect(try radius(Bar.Ends(radius: 100), rect: PixelRect(x: 0, y: 0, width: 4, height: 20)) == 2)
        #expect(try radius(Bar.Ends(radius: 1.5)) == 1.5 && radius(Bar.Ends(radius: 1.4999)) == 1.4999)
        // A soft edge alone is a shape of radius 0; a radius alone is a hard rounded bar on its own rectangle.
        let edgeOnly = try Self.plan(FrameDescription(bars: [Self.bar(ends: Bar.Ends(edgeWidth: 2))]))
        #expect(Self.shape(of: edgeOnly) == FramePlan.BarShape(size: SIMD2(16, 3), edge: 4, radius: 0, edgeWidth: 2))
        #expect(edgeOnly.places[0].topLeft == SIMD2(31, 17) && edgeOnly.places[0].bottomRight == SIMD2(49, 22) && edgeOnly.places[0].uv == SIMD4(-1, -1, 17, 4))
        // The edge width is held to the shorter side, and to 1 pixel on a bar thinner than that: the quad reaches
        // half of it past the rectangle, never the whole target.
        func edgeWidth(_ ends: Bar.Ends, rect: PixelRect = PixelRect(x: -8, y: -12, width: 16, height: 3), display: Double? = nil) throws -> Float? {
            let camera = try display.map { try Camera(pixelsPerPoint: $0) }
            return Self.shape(of: try Self.plan(FrameDescription(bars: [Self.bar(rect: rect, ends: ends)], camera: camera)))?.edgeWidth
        }
        #expect(try edgeWidth(Bar.Ends(edgeWidth: 3)) == 3 && edgeWidth(Bar.Ends(edgeWidth: 3.5)) == 3 && edgeWidth(Bar.Ends(edgeWidth: 1e30)) == 3)
        #expect(try edgeWidth(Bar.Ends(edgeWidth: 1e30), display: 2) == 6 && edgeWidth(Bar.Ends(edgeWidth: 1e30), rect: PixelRect(x: 0, y: 0, width: 2, height: 20)) == 2)
        let thin = PixelRect(x: 0, y: 0, width: 16, height: 0.5)
        #expect(try edgeWidth(Bar.Ends(edgeWidth: 1), rect: thin) == 1 && edgeWidth(Bar.Ends(edgeWidth: 4), rect: thin) == 1 && edgeWidth(Bar.Ends(edgeWidth: 0.25), rect: thin) == 0.25)
        let held = try Self.plan(FrameDescription(bars: [Self.bar(ends: Bar.Ends(edgeWidth: 1e30))]))
        #expect(held.places[0].topLeft == SIMD2(30.5, 16.5) && held.places[0].bottomRight == SIMD2(49.5, 22.5) && held.places[0].uv == SIMD4(-1.5, -1.5, 17.5, 4.5))
        let hard = try Self.plan(FrameDescription(bars: [Self.bar(ends: Bar.Ends(radius: 1, edgeWidth: -2))]))
        #expect(Self.shape(of: hard) == FramePlan.BarShape(size: SIMD2(16, 3), edge: 4, radius: 1, edgeWidth: 0))
        #expect(hard.places[0].topLeft == SIMD2(32, 18) && hard.places[0].bottomRight == SIMD2(48, 21) && hard.places[0].uv == SIMD4(0, 0, 16, 3))
        // At fraction 0 and 1, and past them, a shaped bar keeps its outline: the edge at 0 and at the width.
        for (fraction, edge) in [(Float(0), Float(0)), (1, 16), (-3, 0), (7, 16), (0.001, 0.016)] {
            let ends = try Self.plan(FrameDescription(bars: [Self.bar(fraction: fraction, ends: Self.soft)]))
            #expect(Self.shape(of: ends)?.edge == edge && ends.instances[0].clamp.z == edge && ends.instances[0].flags == Instance.bar, "fraction \(fraction)")
        }
        // A bar without area draws nothing, whatever its ends; a one-pixel bar is a shape of radius one half.
        let empty = try Self.plan(FrameDescription(bars: [Self.bar(rect: PixelRect(x: 0, y: 0, width: 0, height: 3), ends: Self.soft)]), recording: true)
        #expect(empty.draws.isEmpty && empty.trace?.bars == [.absent(.noArea)])
        #expect(try radius(Self.soft, rect: PixelRect(x: 0, y: 0, width: 1, height: 1)) == 0.5)
        // Among textured sprites a shaped bar is an instance of their batch, with the bar's flag and no texture's.
        let among = try Self.plan(FrameDescription(sprites: [BarPlanTests.sprite(0, 0, .texture(BarPlanTests.atlas))], bars: [Self.bar(ends: Self.soft)]))
        #expect(among.batches.count == 1 && among.batches[0].stage == .textured && among.instances[1].flags == Instance.bar && among.instances[1].clamp.x == 16)
    }

    @Test func `E-SHAPE-7 a radius or edge width that is not finite is refused`() throws {
        func refusal(_ ends: Bar.Ends, fraction: Float = 0.5) -> EngineError? {
            BarPlanTests.failure(FrameDescription(bars: [BarPlanTests.bar(), Self.bar(fraction: fraction, ends: ends)]))
        }
        for bad in [Float.nan, .infinity, -.infinity] {
            #expect(refusal(Bar.Ends(radius: bad)) == .invalidBar(index: 1, .valueNotFinite("ends.radius")))
            #expect(refusal(Bar.Ends(edgeWidth: bad)) == .invalidBar(index: 1, .valueNotFinite("ends.edgeWidth")))
            // The radius is named before the edge width, and the fraction before both.
            #expect(refusal(Bar.Ends(radius: bad, edgeWidth: bad)) == .invalidBar(index: 1, .valueNotFinite("ends.radius")))
            #expect(refusal(Bar.Ends(radius: bad), fraction: .nan) == .invalidBar(index: 1, .valueNotFinite("fraction")))
        }
        // A finite edge width that widens a rectangle past a Float: a bar so large that its held edge width, its
        // shorter side, takes its width past the largest Float. The same bar square is drawn.
        let huge = PixelRect(x: 0, y: 0, width: 3e38, height: 3e38)
        func widened(_ ends: Bar.Ends, rect: PixelRect = huge) -> EngineError? {
            BarPlanTests.failure(FrameDescription(bars: [BarPlanTests.bar(), Self.bar(rect: rect, ends: ends)]))
        }
        #expect(widened(Bar.Ends(edgeWidth: 1e38)) == .invalidBar(index: 1, .rectNotFinite) && widened(.square) == nil)
        #expect(widened(Bar.Ends(radius: 1, edgeWidth: 1e37)) == nil)
        // Far out but small, the hold keeps the quad finite whatever the edge width asked.
        #expect(widened(Bar.Ends(edgeWidth: 1e38), rect: PixelRect(x: 3e38, y: 0, width: 16, height: 3)) == nil)
        #expect(refusal(Bar.Ends(radius: .greatestFiniteMagnitude, edgeWidth: 1e30)) == nil)
        #expect(EngineError.invalidBar(index: 2, .valueNotFinite("ends.edgeWidth")).description == "bar 2: its ends.edgeWidth is not finite")
    }

    @Test func `E-SHAPE-7 a scene file refuses a bar whose ends are not square`() throws {
        let target = BarPlanTests.target
        let bars = [Self.bar(ends: .square), Self.bar(ends: Self.soft)]
        #expect(throws: EngineError.invalidSceneFile(path: "views[0].frame.bars[1].ends", reason: "version 11 holds square ends only")) {
            try SceneFile(views: [SceneView(name: "ends", target: target, frame: FrameDescription(bars: bars))]).encoded()
        }
        // Ends the planner would draw square are still ends the file cannot hold: written, they would read back as `.square`.
        let negative = FrameDescription(bars: [Self.bar(ends: Bar.Ends(radius: -1))])
        #expect(throws: EngineError.invalidSceneFile(path: "views[1].frame.bars[0].ends", reason: "version 11 holds square ends only")) {
            try SceneFile(views: [SceneView(name: "plain", target: target, frame: FrameDescription()), SceneView(name: "ends", target: target, frame: negative)]).encoded()
        }
        // A square bar still round-trips, and reads back square.
        let square = SceneFile(views: [SceneView(name: "ends", target: target, frame: FrameDescription(bars: [bars[0]]))])
        let read = try SceneFile(data: try square.encoded())
        #expect(read == square && read.views[0].frame.bars[0].ends == .square)
    }

    @Test func `E-SHAPE-7 a frame report refuses a frame with a bar whose ends are not square`() throws {
        let target = BarPlanTests.target
        func scene(_ bars: [Bar]) throws(HarnessError) -> FrameReport.Scene {
            try FrameReport.scene(name: "bars", view: "ends", source: .live, time: 2, target: target, frame: FrameDescription(bars: bars))
        }
        // The report's hash is the frame as a scene file, which cannot hold the soft bar: the live report refuses.
        let refusal = HarnessError.engine(.invalidSceneFile(path: "views[0].frame.bars[1].ends", reason: "version 11 holds square ends only"))
        #expect(throws: refusal) { try scene([Self.bar(ends: .square), Self.bar(ends: Self.soft)]) }
        // The same frame with square ends is reported.
        let reported = try scene([Self.bar(ends: .square), Self.bar(ends: .square)])
        #expect(reported.view == "ends" && reported.source == .live && reported.sha256.count == 64)
    }

    // MARK: E-SHAPE-9

    /// 200 sprites of one page with a placement ghost among them, and `count` bars at fractions from 0 to 1
    /// (and one without area), every bar's ends `ends`.
    static func crowd(bars count: Int, ends: Bar.Ends) -> FrameDescription {
        var sprites = (0..<200).map {
            BarPlanTests.sprite(Float($0 % 20) * 4, Float($0 / 20) * 4, .texture(BarPlanTests.atlas), order: SpriteOrder(depth: Float($0), id: $0))
        }
        sprites[57].tint = RGBA8(120, 200, 255)
        sprites[57].alpha = 0.4
        var bars = (0..<count).map {
            Bar(
                anchor: .world(WorldPoint(x: Double($0 % 20) * 4, y: Double($0 / 20) * 4)), rect: PixelRect(x: -8, y: -12, width: 16, height: 3),
                fraction: Float($0 % 9) / 8, fill: fill, track: track, ends: ends)
        }
        if count > 0 { bars[count / 2].rect.height = 0 }
        return FrameDescription(sprites: sprites, bars: bars)
    }

    @Test func `Perf E-SHAPE-9 soft ends plan the same draws and batches, the ghost's draw unchanged`() throws {
        let square = try Self.plan(Self.crowd(bars: 200, ends: .square), recording: true)
        let soft = try Self.plan(Self.crowd(bars: 200, ends: Self.soft), recording: true)
        // 200 sprites and 199 bars with area, in the sprites' one draw, either way.
        #expect(square.draws.count == 399 && soft.draws.count == 399 && soft.batches == square.batches && soft.batches.count == 1)
        #expect(soft.trace?.bars == square.trace?.bars && soft.instances.count == square.instances.count)
        // Every draw that is not a bar's is the same value, the ghost's with its tint and alpha among them.
        let ghost = try #require(soft.sprites.first { $0.sprite == 57 }?.draws.first)
        #expect(soft.draws[ghost] == square.draws[ghost] && soft.places[ghost] == square.places[ghost] && soft.instances[ghost] == square.instances[ghost])
        #expect(soft.draws[ghost].shading.multiplier != .one && soft.draws[ghost].shading.multiplier.w == Float(0.4))
        #expect(Array(soft.draws[0..<200]) == Array(square.draws[0..<200]) && Array(soft.places[0..<200]) == Array(square.places[0..<200]))
        // Each bar is one instance, shaped, at fractions 0, between and 1 alike; the square ones are colours at 0 and 1.
        #expect(soft.draws[200...].allSatisfy { if case .bar(_, _, .some) = $0.source { true } else { false } })
        #expect(square.draws[200...].contains { $0.source == .color(Self.fill) } && square.draws[200...].contains { $0.source == .color(Self.track) })
        // Without bars the sprites are one draw too.
        #expect(try Self.plan(Self.crowd(bars: 0, ends: Self.soft)).batches.count == 1)
        print("PERF draws.sprites_and_200_soft_bars \(soft.batches.count) draws count")
    }
}
