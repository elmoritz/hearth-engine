import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-CAM-1, -2, -5 and the settling of E-QUAL-5 on the camera as a value: no frame and no device.
@Suite struct CameraTests {
    // MARK: Helpers

    static func failure(_ body: () throws(EngineError) -> Camera) -> EngineError? {
        do throws(EngineError) {
            _ = try body()
            return nil
        } catch {
            return error
        }
    }

    static let displayScales: [Double] = [1, 2, 3]

    /// A camera a view could have: a scale between 1/20 and 40, the world's origin up to 10,000 pt away.
    static func camera(_ random: inout SplitMix64, pixelsPerPoint: Double? = nil) throws -> Camera {
        try Camera(
            scale: exp(Double.random(in: log(0.05)...log(40), using: &random)),
            translation: ViewPoint(x: Double.random(in: -10_000...10_000, using: &random), y: Double.random(in: -10_000...10_000, using: &random)),
            pixelsPerPoint: pixelsPerPoint ?? displayScales[Int(random.next() % 3)])
    }

    /// Whether two matrices agree term by term within `relative` of the larger term: the comparison of E-CAM-2.
    static func matches(_ a: [Float], _ b: [Float], relative: Float = 1e-5) -> Bool {
        a.count == 9 && b.count == 9 && zip(a, b).allSatisfy { abs($0 - $1) <= relative * max(abs($0), abs($1)) }
    }

    // MARK: E-CAM-1

    @Test func `E-CAM-1 screen to world to screen round-trips to 1e-4 pt`() throws {
        var random = SplitMix64(seed: 0xCA01_0001)
        var worst = 0.0
        for _ in 0..<1000 {
            let camera = try Self.camera(&random)
            let view = ViewPoint(x: Double.random(in: -10_000...10_000, using: &random), y: Double.random(in: -10_000...10_000, using: &random))
            let back = camera.viewPoint(of: camera.worldPoint(at: view))
            worst = max(worst, abs(back.x - view.x), abs(back.y - view.y))
            #expect(abs(back.x - view.x) <= 1e-4 && abs(back.y - view.y) <= 1e-4)
            // And the other way, measured where the catalogue measures: in points of the view.
            let world = WorldPoint(x: Double.random(in: -10_000...10_000, using: &random), y: Double.random(in: -10_000...10_000, using: &random))
            let again = camera.worldPoint(at: camera.viewPoint(of: world))
            #expect(abs(again.x - world.x) * camera.scale <= 1e-4 && abs(again.y - world.y) * camera.scale <= 1e-4)
        }
        // Double leaves room: the catalogue's tolerance is not what holds the test up.
        #expect(worst < 1e-8)
    }

    @Test func `E-CAM-1 a camera is a scale and a translation`() throws {
        let camera = try Camera(scale: 2, translation: ViewPoint(x: 10, y: 20), pixelsPerPoint: 3)
        #expect(camera.viewPoint(of: WorldPoint(x: 3, y: 4)) == ViewPoint(x: 16, y: 28))
        #expect(camera.worldPoint(at: ViewPoint(x: 16, y: 28)) == WorldPoint(x: 3, y: 4))
        #expect(camera.viewPoint(of: .zero) == ViewPoint(x: 10, y: 20))
        #expect(camera.worldPoint(at: .zero) == WorldPoint(x: -5, y: -10))
        #expect(camera.matrix == [2, 0, 10, 0, 2, 20, 0, 0, 1])
        // The display scale is not part of the map to view points: it is where points become pixels.
        #expect(camera.pixel(of: WorldPoint(x: 3, y: 4)).x == 48 && camera.pixel(of: WorldPoint(x: 3, y: 4)).y == 84)
        #expect(camera.scale == 2 && camera.translation == ViewPoint(x: 10, y: 20) && camera.pixelsPerPoint == 3)
        // The same camera as a fit, a zoom and a pan; the display scale is 1 unless it is said.
        #expect(try Camera(fitScale: 0.5, fitPosition: ViewPoint(x: 4, y: 26), zoom: 4, pan: ViewPoint(x: 6, y: -6), pixelsPerPoint: 3) == camera)
        let unscaled = try Camera(fitScale: 0.5, fitPosition: ViewPoint(x: 4, y: 26), zoom: 4, pan: ViewPoint(x: 6, y: -6))
        #expect(unscaled.pixelsPerPoint == 1)
        #expect(try unscaled == Camera(scale: 2, translation: ViewPoint(x: 10, y: 20)))
        #expect(unscaled.pixel(of: WorldPoint(x: 3, y: 4)).x == 16 && unscaled.pixel(of: WorldPoint(x: 3, y: 4)).y == 28)
        // The identity.
        let identity = try Camera()
        #expect(identity.scale == 1 && identity.translation == .zero && identity.pixelsPerPoint == 1)
        #expect(identity.matrix == [1, 0, 0, 0, 1, 0, 0, 0, 1])
        #expect(identity.viewPoint(of: WorldPoint(x: -7.5, y: 0.25)) == ViewPoint(x: -7.5, y: 0.25))
        // The rectangle of the world a view shows is the inverse of its corners.
        let shown = camera.visibleWorld(width: 100, height: 60)
        #expect(shown == WorldRect(minX: -5, minY: -10, maxX: 45, maxY: 20))
        #expect(identity.visibleWorld(width: 0, height: 0) == WorldRect(minX: 0, minY: 0, maxX: 0, maxY: 0))
        #expect(ViewPoint.zero == ViewPoint(x: 0, y: 0))
    }

    @Test func `E-CAM-1 a camera without an inverse or with a value that is not finite is refused`() throws {
        for bad in [Double.nan, .infinity, -.infinity] {
            #expect(Self.failure { () throws(EngineError) in try Camera(scale: bad) } == .invalidCamera(.valueNotFinite("scale")))
            #expect(Self.failure { () throws(EngineError) in try Camera(translation: ViewPoint(x: bad, y: 0)) } == .invalidCamera(.valueNotFinite("translation.x")))
            #expect(Self.failure { () throws(EngineError) in try Camera(translation: ViewPoint(x: 0, y: bad)) } == .invalidCamera(.valueNotFinite("translation.y")))
            #expect(Self.failure { () throws(EngineError) in try Camera(pixelsPerPoint: bad) } == .invalidCamera(.valueNotFinite("pixelsPerPoint")))
            // The first one is named.
            #expect(Self.failure { () throws(EngineError) in try Camera(scale: bad, translation: ViewPoint(x: bad, y: bad), pixelsPerPoint: bad) } == .invalidCamera(.valueNotFinite("scale")))
            #expect(Self.failure { () throws(EngineError) in try Camera(translation: ViewPoint(x: bad, y: bad), pixelsPerPoint: bad) } == .invalidCamera(.valueNotFinite("translation.x")))
        }
        for bad in [0, -0.0, -1, -Double.leastNonzeroMagnitude, .leastNonzeroMagnitude] {
            #expect(Self.failure { () throws(EngineError) in try Camera(scale: bad) } == .invalidCamera(.notInvertible("scale")), "\(bad)")
            #expect(Self.failure { () throws(EngineError) in try Camera(pixelsPerPoint: bad) } == .invalidCamera(.notInvertible("pixelsPerPoint")), "\(bad)")
        }
        // A value that is not finite is refused before one that does not invert, and the scale before the display's.
        #expect(Self.failure { () throws(EngineError) in try Camera(scale: 0, pixelsPerPoint: .nan) } == .invalidCamera(.valueNotFinite("pixelsPerPoint")))
        #expect(Self.failure { () throws(EngineError) in try Camera(scale: 0, pixelsPerPoint: 0) } == .invalidCamera(.notInvertible("scale")))
        // Each inverts and the two together do not: past a Double upward, and downward.
        #expect(Self.failure { () throws(EngineError) in try Camera(scale: 1e200, pixelsPerPoint: 1e200) } == .invalidCamera(.notInvertible("scale * pixelsPerPoint")))
        #expect(Self.failure { () throws(EngineError) in try Camera(scale: 1e-200, pixelsPerPoint: 1e-200) } == .invalidCamera(.notInvertible("scale * pixelsPerPoint")))
        // The composition is held to the same rules.
        #expect(Self.failure { () throws(EngineError) in try Camera(fitScale: 1, fitPosition: .zero, zoom: 0, pan: .zero) } == .invalidCamera(.notInvertible("scale")))
        #expect(Self.failure { () throws(EngineError) in try Camera(fitScale: 1, fitPosition: .zero, zoom: .nan, pan: .zero) } == .invalidCamera(.valueNotFinite("scale")))
        #expect(Self.failure { () throws(EngineError) in try Camera(fitScale: 1, fitPosition: ViewPoint(x: 1e308, y: 0), zoom: 1, pan: ViewPoint(x: 1e308, y: 0)) } == .invalidCamera(.valueNotFinite("translation.x")))
        #expect(Self.failure { () throws(EngineError) in try Camera(fitScale: 1, fitPosition: .zero, zoom: 1, pan: ViewPoint(x: 0, y: .infinity)) } == .invalidCamera(.valueNotFinite("translation.y")))
        #expect(Self.failure { () throws(EngineError) in try Camera(fitScale: 1, fitPosition: .zero, zoom: 1, pan: .zero, pixelsPerPoint: -2) } == .invalidCamera(.notInvertible("pixelsPerPoint")))
        #expect(EngineError.invalidCamera(.valueNotFinite("translation.y")).description == "invalid camera: its translation.y is not finite")
        #expect(EngineError.invalidCamera(.notInvertible("scale")).description == "invalid camera: its scale is not positive or has no inverse")
    }

    @Test func `E-CAM-1 the smallest and the largest scale that invert, a far world, -0`() throws {
        // 1 / 2^-1024 is 2^1024, one past the largest Double; the next Double up inverts.
        let edge = Double(sign: .plus, exponent: -1024, significand: 1)
        #expect((1 / edge).isInfinite && (1 / edge.nextUp).isFinite)
        #expect(Self.failure { () throws(EngineError) in try Camera(scale: edge) } == .invalidCamera(.notInvertible("scale")))
        #expect(Self.failure { () throws(EngineError) in try Camera(scale: edge.nextUp) } == nil)
        #expect(Self.failure { () throws(EngineError) in try Camera(pixelsPerPoint: edge) } == .invalidCamera(.notInvertible("pixelsPerPoint")))
        #expect(Self.failure { () throws(EngineError) in try Camera(pixelsPerPoint: edge.nextUp) } == nil)
        #expect(Self.failure { () throws(EngineError) in try Camera(scale: .greatestFiniteMagnitude) } == nil)
        #expect(Self.failure { () throws(EngineError) in try Camera(scale: .greatestFiniteMagnitude, pixelsPerPoint: 1.0.nextUp) } == .invalidCamera(.notInvertible("scale * pixelsPerPoint")))
        #expect(Self.failure { () throws(EngineError) in try Camera(translation: ViewPoint(x: .greatestFiniteMagnitude, y: -.greatestFiniteMagnitude)) } == nil)
        // The far corner of a 4096 x 4096 map of (48, 28) diamonds, zoomed: the round trip holds there too (D16).
        let diamond = try GridProjection.diamond(tileWidth: 48, tileHeight: 28)
        let far = diamond.worldPoint(of: LatticePoint(i: 4095, j: 4095))
        #expect(far == WorldPoint(x: 0, y: 114_660))
        for pixelsPerPoint in Self.displayScales {
            let camera = try Camera(scale: 1.37, translation: ViewPoint(x: 0.1 - far.x * 1.37, y: 211.3 - far.y * 1.37), pixelsPerPoint: pixelsPerPoint)
            let view = camera.viewPoint(of: far)
            #expect(abs(view.x - 0.1) <= 1e-4 && abs(view.y - 211.3) <= 1e-4)
            let back = camera.viewPoint(of: camera.worldPoint(at: ViewPoint(x: 187.25, y: 333.125)))
            #expect(abs(back.x - 187.25) <= 1e-4 && abs(back.y - 333.125) <= 1e-4)
        }
        // -0 and 0 are one translation.
        #expect(try Camera(translation: ViewPoint(x: -0.0, y: 0)) == Camera())
        #expect(try Camera(translation: ViewPoint(x: -0.0, y: 0)).hashValue == Camera().hashValue)
    }

    // MARK: E-CAM-2

    /// The consumer's camera as the ticket's Decision section states it, in the consumer's own space: SpriteKit
    /// scene points, origin bottom-left, y up. Written out here; nothing of it is in the engine.
    struct ConsumerCamera {
        var baseScale: Double
        var basePosition: (x: Double, y: Double)
        var zoom: Double
        var pan: (x: Double, y: Double)
        var sceneHeight: Double

        static let zoomRange = 1.0...2.0

        /// `screen = base.position + pan + world * (base.scale * zoom)`, as a 3x3 affine, row by row.
        var matrix: [Double] {
            let scale = baseScale * zoom
            return [scale, 0, basePosition.x + pan.x, 0, scale, basePosition.y + pan.y, 0, 0, 1]
        }

        /// A pinch about `anchor`: the new zoom clamped first, then, with `centre = base.position + pan`,
        /// `pan += (anchor - centre) * (1 - newZoom / oldZoom)`.
        mutating func pinch(to candidate: Double, about anchor: (x: Double, y: Double)) {
            let newZoom = min(max(candidate, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
            let centre = (x: basePosition.x + pan.x, y: basePosition.y + pan.y)
            pan.x += (anchor.x - centre.x) * (1 - newZoom / zoom)
            pan.y += (anchor.y - centre.y) * (1 - newZoom / zoom)
            zoom = newZoom
        }

        /// The consumer's matrix in the engine's spaces. The mapping: a view point is `(x, sceneHeight - y)` of
        /// the scene point (the engine's view has its origin top-left, y down), and a world point is `(x, -y)`
        /// of the consumer's (the engine's world is y down too). So the matrix is `V * M * W` with
        /// `V = [1, 0, 0; 0, -1, sceneHeight; 0, 0, 1]` and `W = diag(1, -1, 1)`.
        var inViewSpace: [Float] {
            let view: [Double] = [1, 0, 0, 0, -1, sceneHeight, 0, 0, 1]
            let world: [Double] = [1, 0, 0, 0, -1, 0, 0, 0, 1]
            return Self.product(Self.product(view, matrix), world).map { Float($0) }
        }

        static func product(_ a: [Double], _ b: [Double]) -> [Double] {
            (0..<9).map { index in
                let (row, column) = (index / 3, index % 3)
                return (0..<3).reduce(0.0) { $0 + a[row * 3 + $1] * b[$1 * 3 + column] }
            }
        }

        /// A point of the consumer's scene in the engine's view.
        func viewPoint(_ point: (x: Double, y: Double)) -> ViewPoint {
            ViewPoint(x: point.x, y: sceneHeight - point.y)
        }

        /// The engine's camera of this state: the fit, the zoom and the pan, each mapped as above.
        func engine(pixelsPerPoint: Double = 1) throws(EngineError) -> Camera {
            try Camera(
                fitScale: baseScale, fitPosition: viewPoint(basePosition), zoom: zoom, pan: ViewPoint(x: pan.x, y: -pan.y),
                pixelsPerPoint: pixelsPerPoint)
        }
    }

    /// The 20 sampled states: zoom 1.0 and 2.0 exactly, then seeded ones, every third reached by a pinch.
    static func consumerStates() -> [ConsumerCamera] {
        var random = SplitMix64(seed: 0xCA02_0001)
        return (0..<20).map { index in
            var state = ConsumerCamera(
                baseScale: Double.random(in: 0.3...0.9, using: &random),
                basePosition: (Double.random(in: 20...400, using: &random), Double.random(in: 20...400, using: &random)),
                zoom: index == 0 ? 1 : index == 1 ? 2 : Double.random(in: 1...2, using: &random),
                pan: (Double.random(in: -300...300, using: &random), Double.random(in: -300...300, using: &random)),
                sceneHeight: Double.random(in: 600...1400, using: &random))
            if index % 3 == 2 {
                state.pinch(
                    to: state.zoom * Double.random(in: 0.4...2.5, using: &random),
                    about: (Double.random(in: 0...400, using: &random), Double.random(in: 0...800, using: &random)))
            }
            return state
        }
    }

    @Test func `E-CAM-2 the engine's matrices equal the consumer's formulas over 20 sampled states`() throws {
        let states = Self.consumerStates()
        #expect(states.count == 20 && states[0].zoom == 1 && states[1].zoom == 2)
        #expect(states.allSatisfy { ConsumerCamera.zoomRange.contains($0.zoom) })
        #expect(states.filter { $0.zoom > 1 && $0.zoom < 2 }.count >= 10)
        for (index, state) in states.enumerated() {
            let camera = try state.engine()
            #expect(Self.matches(camera.matrix, state.inViewSpace), "state \(index): \(camera.matrix) against \(state.inViewSpace)")
            // The display scale is no part of the composition.
            #expect(try state.engine(pixelsPerPoint: 3).matrix == camera.matrix)
            // The matrix is the map: a consumer's world point lands where the consumer puts it, seen from the top.
            let world = (x: 37.5, y: -112.25)
            let consumer = state.matrix
            let screen = (x: consumer[0] * world.x + consumer[2], y: consumer[4] * world.y + consumer[5])
            let view = camera.viewPoint(of: WorldPoint(x: world.x, y: -world.y))
            #expect(abs(view.x - screen.x) <= 1e-9 && abs(view.y - (state.sceneHeight - screen.y)) <= 1e-9, "state \(index)")
        }
        // Known numbers: fit 0.5 at (100, 300) of a scene 800 high, zoom 1.5, pan (20, -40).
        let known = ConsumerCamera(baseScale: 0.5, basePosition: (100, 300), zoom: 1.5, pan: (20, -40), sceneHeight: 800)
        #expect(known.inViewSpace == [0.75, 0, 120, 0, 0.75, 540, 0, 0, 1])
        #expect(try known.engine().matrix == [0.75, 0, 120, 0, 0.75, 540, 0, 0, 1])
    }

    @Test func `E-CAM-2 a pinch about the centroid folds into the pan as the consumer's does`() throws {
        var random = SplitMix64(seed: 0xCA02_0002)
        var clamped = 0
        for index in 0..<1000 {
            var state = Self.consumerStates()[index % 20]
            let before = try state.engine()
            let anchor = (x: Double.random(in: -50...450, using: &random), y: Double.random(in: -50...900, using: &random))
            let oldZoom = state.zoom
            let candidate = oldZoom * Double.random(in: 0.4...2.5, using: &random)
            state.pinch(to: candidate, about: anchor)
            clamped += state.zoom == candidate ? 0 : 1
            // The range is the consumer's: the engine is handed the factor the clamp left.
            let after = try before.zoomed(by: state.zoom / oldZoom, about: state.viewPoint(anchor))
            #expect(Self.matches(after.matrix, state.inViewSpace), "pinch \(index)")
            #expect(Self.matches(try state.engine().matrix, after.matrix), "pinch \(index)")
            // What was under the fingers stays under them.
            let held = before.worldPoint(at: state.viewPoint(anchor))
            let still = after.viewPoint(of: held)
            #expect(abs(still.x - anchor.x) <= 1e-9 && abs(still.y - (state.sceneHeight - anchor.y)) <= 1e-9, "pinch \(index)")
            #expect(after.pixelsPerPoint == before.pixelsPerPoint)
        }
        #expect(clamped > 100 && clamped < 900)
    }

    @Test func `E-CAM-2 a zoom factor that is not positive or not finite is refused`() throws {
        let camera = try Camera(scale: 0.75, translation: ViewPoint(x: 120, y: 540), pixelsPerPoint: 2)
        let anchor = ViewPoint(x: 200, y: 300)
        for bad in [0, -0.0, -1, -Double.leastNonzeroMagnitude] {
            #expect(Self.failure { () throws(EngineError) in try camera.zoomed(by: bad, about: anchor) } == .invalidCamera(.notInvertible("scale")), "\(bad)")
        }
        for bad in [Double.nan, .infinity, -.infinity] {
            #expect(Self.failure { () throws(EngineError) in try camera.zoomed(by: bad, about: anchor) } == .invalidCamera(.valueNotFinite("scale")), "\(bad)")
            #expect(Self.failure { () throws(EngineError) in try camera.zoomed(by: 2, about: ViewPoint(x: bad, y: 0)) } == .invalidCamera(.valueNotFinite("translation.x")), "\(bad)")
            #expect(Self.failure { () throws(EngineError) in try camera.zoomed(by: 2, about: ViewPoint(x: 0, y: bad)) } == .invalidCamera(.valueNotFinite("translation.y")), "\(bad)")
        }
        // Finite factors that take the scale where nothing maps back.
        let large = try Camera(scale: 1e300)
        #expect(Self.failure { () throws(EngineError) in try large.zoomed(by: 1e10, about: anchor) } == .invalidCamera(.valueNotFinite("scale")))
        let small = try Camera(scale: 1e-300)
        #expect(Self.failure { () throws(EngineError) in try small.zoomed(by: 1e-10, about: anchor) } == .invalidCamera(.notInvertible("scale")))
        #expect(Self.failure { () throws(EngineError) in try small.zoomed(by: 1e10, about: anchor) } == nil)
    }

    @Test func `E-CAM-2 the comparison fails for a composition that is not the consumer's`() throws {
        for (index, state) in Self.consumerStates().enumerated() {
            let right = try state.engine()
            // The offset applied before the scale: view = (world + offset) * scale.
            let before = try Camera(scale: right.scale, translation: ViewPoint(x: right.translation.x * right.scale, y: right.translation.y * right.scale))
            #expect(!Self.matches(before.matrix, state.inViewSpace), "state \(index)")
            // The consumer's y taken as the view's: no flip.
            let unflipped = try Camera(fitScale: state.baseScale, fitPosition: ViewPoint(x: state.basePosition.x, y: state.basePosition.y), zoom: state.zoom, pan: ViewPoint(x: state.pan.x, y: state.pan.y))
            #expect(!Self.matches(unflipped.matrix, state.inViewSpace), "state \(index)")
            // The zoom left out of the scale.
            if state.zoom != 1 {
                let unzoomed = try Camera(scale: state.baseScale, translation: right.translation)
                #expect(!Self.matches(unzoomed.matrix, state.inViewSpace), "state \(index)")
            }
        }
        // The tolerance itself: 1e-5 relative, per term.
        let base: [Float] = [0.75, 0, 120, 0, 0.75, 540, 0, 0, 1]
        var near = base, off = base
        near[5] = 540 * (1 + 5e-6)
        off[5] = 540 * (1 + 3e-5)
        #expect(Self.matches(near, base) && !Self.matches(off, base))
        off = base
        off[1] = 1e-6
        #expect(!Self.matches(off, base) && !Self.matches(Array(base.dropLast()), base))
    }

    @Test func `E-CAM-2 zoom 1 and 2, a factor of 1, an anchor at the translation`() throws {
        let state = ConsumerCamera(baseScale: 0.5, basePosition: (100, 300), zoom: 1, pan: (0, 0), sceneHeight: 800)
        let fit = try state.engine()
        #expect(fit.scale == 0.5 && fit.translation == ViewPoint(x: 100, y: 500))
        // From one end of the consumer's range to the other, about the view's corner and about a point.
        var pinched = state
        pinched.pinch(to: 7, about: (0, 800))
        #expect(pinched.zoom == 2)
        let doubled = try fit.zoomed(by: 2, about: .zero)
        #expect(doubled.scale == 1 && doubled.translation == ViewPoint(x: 200, y: 1000))
        #expect(Self.matches(doubled.matrix, pinched.inViewSpace))
        #expect(try doubled.zoomed(by: 0.5, about: .zero) == fit)
        // A factor of 1 is the camera.
        #expect(try fit.zoomed(by: 1, about: ViewPoint(x: 33, y: -7)) == fit)
        // An anchor on the world's origin leaves the translation where it is, whatever the factor.
        let about = try fit.zoomed(by: 1.7, about: fit.translation)
        #expect(about.translation == fit.translation && about.scale == 0.5 * 1.7)
    }

    // MARK: E-CAM-5, the rule as numbers

    @Test func `E-CAM-5 one rounding for the camera and the sprites`() throws {
        // The nearest whole pixel, a half going up on both sides of zero.
        let examples: [(Double, Double)] = [
            (0, 0), (0.25, 0), (0.5, 1), (0.75, 1), (1.5, 2), (2.5, 3), (-0.25, 0), (-0.5, 0), (-0.75, -1), (-1.5, -1), (-2.5, -2),
            (7, 7), (-7, -7),
        ]
        for (value, whole) in examples {
            #expect(Camera.whole(value) == whole, "\(value)")
        }
        // It commutes with a shift by whole pixels, which rounding a half away from zero does not.
        var random = SplitMix64(seed: 0xCA05_0001)
        for _ in 0..<1000 {
            let value = Double(Int.random(in: -4000...4000, using: &random)) / 8
            let shift = Double(Int.random(in: -3000...3000, using: &random))
            #expect(Camera.whole(value + shift) == Camera.whole(value) + shift, "\(value) + \(shift)")
        }
        #expect((-0.5).rounded() + 1 != (0.5).rounded())
        // The camera and a sprite's origin are rounded by it, each in its own units.
        let camera = try Camera(scale: 1.5, translation: ViewPoint(x: 10.25, y: -3.5), pixelsPerPoint: 2)
        #expect(camera.settled().translation == ViewPoint(x: Camera.whole(20.5) / 2, y: Camera.whole(-7) / 2))
        #expect(camera.settled().translation == ViewPoint(x: 10.5, y: -3.5))
        #expect(camera.snapped(WorldPoint(x: 1.1, y: -0.5)) == WorldPoint(x: Camera.whole(3.3) / 3, y: Camera.whole(-1.5) / 3))
        #expect(camera.snapped(WorldPoint(x: 1.1, y: -0.5)) == WorldPoint(x: 1, y: -1.0 / 3))
        // Settling keeps the scale and the display, and is done once.
        #expect(camera.settled().scale == 1.5 && camera.settled().pixelsPerPoint == 2)
        #expect(camera.settled().settled() == camera.settled())
        #expect(camera.snapped(camera.snapped(WorldPoint(x: 1.1, y: -0.5))) == camera.snapped(WorldPoint(x: 1.1, y: -0.5)))
        // A camera already on a whole pixel is left as it is.
        let whole = try Camera(scale: 1.5, translation: ViewPoint(x: 10.5, y: -4), pixelsPerPoint: 2)
        #expect(whole.settled() == whole)
        // Past a Double's whole numbers there is nothing to round: the value comes back.
        let huge = try Camera(translation: ViewPoint(x: 9.007_199_254_740_992e15, y: -1e300), pixelsPerPoint: 3)
        #expect(huge.settled().translation.x == 9.007_199_254_740_992e15 && abs(huge.settled().translation.y + 1e300) <= 1e285)
        // Past its range the product is not finite, and the value comes back untouched.
        let edge = try Camera(translation: ViewPoint(x: .greatestFiniteMagnitude, y: -.greatestFiniteMagnitude), pixelsPerPoint: 3)
        #expect(edge.settled() == edge)
        #expect(camera.snapped(WorldPoint(x: .greatestFiniteMagnitude, y: 2)) == WorldPoint(x: .greatestFiniteMagnitude, y: 2))
        let lost = camera.snapped(WorldPoint(x: .nan, y: .infinity))
        #expect(lost.x.isNaN && lost.y == .infinity)
    }

    @Test func `E-CAM-5 static sprites share the camera's phase`() throws {
        var random = SplitMix64(seed: 0xCA05_0002)
        var fractional = 0
        for _ in 0..<1000 {
            // A camera in motion: any translation. The sprites were snapped in the world, not on screen.
            let camera = try Camera(
                scale: Double.random(in: 0.5...3, using: &random),
                translation: ViewPoint(x: Double.random(in: -2000...2000, using: &random), y: Double.random(in: -2000...2000, using: &random)),
                pixelsPerPoint: Self.displayScales[Int(random.next() % 3)])
            let origin = (x: camera.translation.x * camera.pixelsPerPoint, y: camera.translation.y * camera.pixelsPerPoint)
            fractional += abs(origin.x - origin.x.rounded()) > 0.01 ? 1 : 0
            for _ in 0..<4 {
                let world = WorldPoint(x: Double.random(in: -2000...2000, using: &random), y: Double.random(in: -2000...2000, using: &random))
                let snapped = camera.snapped(world)
                // It moved by half a device pixel at most.
                let device = camera.scale * camera.pixelsPerPoint
                #expect(abs(snapped.x - world.x) * device <= 0.5 + 1e-9 && abs(snapped.y - world.y) * device <= 0.5 + 1e-9)
                // Its distance from the camera's origin on screen is a whole number of pixels: the camera's phase.
                let moving = camera.pixel(of: snapped)
                let offset = (x: moving.x - origin.x, y: moving.y - origin.y)
                #expect(abs(offset.x - offset.x.rounded()) <= 1e-6 && abs(offset.y - offset.y.rounded()) <= 1e-6)
                // At rest the camera is on a whole pixel, and so is every one of them.
                let resting = camera.settled().pixel(of: snapped)
                #expect(abs(resting.x - resting.x.rounded()) <= 1e-6 && abs(resting.y - resting.y.rounded()) <= 1e-6)
            }
        }
        #expect(fractional > 900)
    }

    @Test func `E-CAM-5 snapping each sprite on screen while the camera moves is not the rule`() throws {
        var random = SplitMix64(seed: 0xCA05_0003)
        let anchor = ViewPoint(x: 120.25, y: 77.5)
        var brokenMotion = 0.0, engineMotion = 0.0, brokenPhase = 0.0, enginePhase = 0.0
        for step in 0..<1000 {
            // A pan of 0.1 pt per frame, with a zoom that drifts.
            let camera = try Camera(
                scale: 1 + Double(step % 7) / 16, translation: ViewPoint(x: 31.3 + Double(step) * 0.1, y: -12.7 - Double(step) * 0.1),
                pixelsPerPoint: Self.displayScales[step % 3])
            let pixels = (x: anchor.x * camera.pixelsPerPoint, y: anchor.y * camera.pixelsPerPoint)
            // A sprite that follows the camera is placed from the camera as it is.
            let follower = camera.worldPoint(at: anchor)
            // The engine's rule: the frame draws that camera. The broken one: the camera is rounded for drawing
            // while it moves, and the sprite was placed from the unrounded one.
            let drawn = camera.pixel(of: follower)
            let jittered = camera.settled().pixel(of: follower)
            engineMotion = max(engineMotion, abs(drawn.x - pixels.x), abs(drawn.y - pixels.y))
            brokenMotion = max(brokenMotion, abs(jittered.x - pixels.x), abs(jittered.y - pixels.y))
            // A static sprite: snapped in the world against rounded on screen under the moving camera.
            let world = WorldPoint(x: Double.random(in: -500...500, using: &random), y: Double.random(in: -500...500, using: &random))
            let origin = camera.translation.x * camera.pixelsPerPoint
            let onGrid = camera.pixel(of: camera.snapped(world)).x - origin
            let onScreen = Camera.whole(camera.pixel(of: world).x) - origin
            enginePhase = max(enginePhase, abs(onGrid - onGrid.rounded()))
            brokenPhase = max(brokenPhase, abs(onScreen - onScreen.rounded()))
        }
        #expect(engineMotion <= 1e-9 && enginePhase <= 1e-6)
        // The broken rules show what the test can see: nearly half a pixel of each.
        #expect(brokenMotion > 0.4 && brokenPhase > 0.4)
    }

    // MARK: E-QUAL-5, settling as numbers

    @Test func `E-QUAL-5 settling never leaves the device-pixel grid`() throws {
        var random = SplitMix64(seed: 0xCA15_0001)
        var moved = 0
        for index in 0..<1000 {
            let far = index % 10 == 0 ? 1e6 : 2000.0
            let camera = try Camera(
                scale: Double.random(in: 0.5...3, using: &random),
                translation: ViewPoint(x: Double.random(in: -far...far, using: &random), y: Double.random(in: -far...far, using: &random)),
                pixelsPerPoint: Self.displayScales[index % 3])
            let settled = camera.settled()
            let pixels = (x: settled.translation.x * camera.pixelsPerPoint, y: settled.translation.y * camera.pixelsPerPoint)
            #expect(abs(pixels.x - pixels.x.rounded()) <= 1e-6 && abs(pixels.y - pixels.y.rounded()) <= 1e-6)
            // It is the nearest: no further than half a device pixel from where the pan stopped.
            let step = 0.5 / camera.pixelsPerPoint + 1e-9
            #expect(abs(settled.translation.x - camera.translation.x) <= step && abs(settled.translation.y - camera.translation.y) <= step)
            moved += settled == camera ? 0 : 1
        }
        #expect(moved > 990)
    }

    @Test func `E-QUAL-5 a pan already whole, a pan on the half pixel`() throws {
        for pixelsPerPoint in Self.displayScales {
            // Whole device pixels, on both sides of zero: unchanged.
            for pixels in [-7.0, -1, 0, 1, 240] {
                let camera = try Camera(translation: ViewPoint(x: pixels / pixelsPerPoint, y: -pixels / pixelsPerPoint), pixelsPerPoint: pixelsPerPoint)
                #expect(camera.settled() == camera, "\(pixels) at \(pixelsPerPoint)")
                #expect(abs(camera.settled().translation.x * pixelsPerPoint - pixels) <= 1e-9, "\(pixels) at \(pixelsPerPoint)")
            }
        }
        // Half a device pixel goes up, on both sides of zero. At @1x and @2x a half pixel is a Double.
        for pixelsPerPoint in [1.0, 2] {
            for (pixels, whole) in [(0.5, 1.0), (-0.5, 0), (3.5, 4), (-3.5, -3)] {
                let camera = try Camera(translation: ViewPoint(x: pixels / pixelsPerPoint, y: 0), pixelsPerPoint: pixelsPerPoint)
                #expect(camera.settled().translation.x * pixelsPerPoint == whole, "\(pixels) at \(pixelsPerPoint)")
            }
        }
        // A third of a point is a device pixel at @3x and not at @2x.
        let third = ViewPoint(x: 1.0 / 3, y: 2.0 / 3)
        #expect(try Camera(translation: third, pixelsPerPoint: 3).settled().translation == third)
        #expect(try Camera(translation: third, pixelsPerPoint: 2).settled().translation == ViewPoint(x: 0.5, y: 0.5))
    }
}
