import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-XF-2, -3, -4 and -7: part motion as pure maths of an injected time. Every expectation is the catalogue's
/// formula written out here in `Double`.
@Suite struct PartMotionTests {
    static let pivot = CanvasPoint(x: 3, y: 5)
    static let month = 30.0 * 86_400
    static let unreal: [Double] = [.nan, .infinity, -.infinity]

    static func time(_ seconds: Double) -> EngineTime {
        EngineTime(seconds: seconds)
    }

    /// The catalogue's sway, as written there.
    static func swayFormula(_ amplitude: Double, _ period: Double, _ phase: Double, _ t: Double) -> Double {
        amplitude * sin(2 * Double.pi * (t / period + phase))
    }

    static func degrees(_ pose: SpriteLayer.Pose) -> Float? {
        if case .turned(let degrees, _) = pose { return degrees }
        return nil
    }

    // MARK: E-XF-2

    @Test func `E-XF-2 spin is speed times time exactly over 1000 seeded cases`() {
        var random = SplitMix64(seed: 0x4845_0502)
        var negative = 0
        for _ in 0..<1000 {
            let speed = Double.random(in: -720...720, using: &random)
            let t = Double.random(in: -3600...Self.month, using: &random)
            let angle = PartMotion.spin(degreesPerSecond: speed).angle(at: Self.time(t))
            #expect(angle == speed * t)
            negative += angle < 0 ? 1 : 0
            // A spin is no flipbook.
            #expect(PartMotion.spin(degreesPerSecond: speed).column(at: Self.time(t)) == 0)
        }
        #expect(negative > 100 && negative < 900)
        // The catalogue's example of a speed from data: one turn in 9 seconds.
        #expect(PartMotion.spin(degreesPerSecond: 40).angle(at: Self.time(9)) == 360)
        #expect(PartMotion.spin(degreesPerSecond: 40).angle(at: Self.time(2.25)) == 90)
    }

    @Test func `E-XF-2 a positive spin turns counter-clockwise on screen`() throws {
        let pose = PartMotion.spin(degreesPerSecond: 90).pose(at: Self.time(1), pivot: CanvasPoint(x: 8, y: 8))
        #expect(pose == .turned(degrees: 90, pivot: CanvasPoint(x: 8, y: 8)))
        let sprite = Sprite(rect: PixelRect(x: 0, y: 0, width: 16, height: 16), layers: [])
        let map = SpriteTransform(pose: pose, in: sprite)
        // A point 4 px right of the pivot is drawn 4 px above it: y is down, so above is smaller.
        #expect(map.apply(SIMD2(12, 8)) == SIMD2(8, 4))
        // And one above it goes left: the turn a clock's hands do not make.
        #expect(map.apply(SIMD2(8, 4)) == SIMD2(4, 8))
        // A negative speed turns the other way.
        let back = PartMotion.spin(degreesPerSecond: -90).pose(at: Self.time(1), pivot: CanvasPoint(x: 8, y: 8))
        #expect(SpriteTransform(pose: back, in: sprite).apply(SIMD2(12, 8)) == SIMD2(8, 12))
    }

    @Test func `E-XF-2 a spin without a finite angle stands still`() {
        for bad in Self.unreal {
            #expect(PartMotion.spin(degreesPerSecond: bad).angle(at: Self.time(2)) == 0)
            #expect(PartMotion.spin(degreesPerSecond: 30).angle(at: Self.time(bad)) == 0)
            #expect(PartMotion.spin(degreesPerSecond: bad).angle(at: Self.time(0)) == 0)
            #expect(PartMotion.spin(degreesPerSecond: 30).pose(at: Self.time(bad), pivot: Self.pivot) == .turned(degrees: 0, pivot: Self.pivot))
        }
        // A product past the largest Double is no angle either.
        #expect(PartMotion.spin(degreesPerSecond: .greatestFiniteMagnitude).angle(at: Self.time(4)) == 0)
        #expect(PartMotion.spin(degreesPerSecond: .greatestFiniteMagnitude).angle(at: Self.time(0.5)) == .greatestFiniteMagnitude / 2)
    }

    @Test func `E-XF-2 time zero, negative time and thirty days of uptime`() throws {
        let spin = PartMotion.spin(degreesPerSecond: 40)
        #expect(spin.angle(at: .zero) == 0)
        #expect(spin.pose(at: .zero, pivot: Self.pivot) == .turned(degrees: 0, pivot: Self.pivot))
        #expect(spin.angle(at: Self.time(-2.5)) == -100 && spin.angle(at: Self.time(2.5)) == 100)
        #expect(spin.pose(at: Self.time(-2.5), pivot: Self.pivot) == .turned(degrees: -100, pivot: Self.pivot))
        // The pose wraps in Double: after a month the Float still holds the angle, not a multiple of 16 degrees.
        var random = SplitMix64(seed: 0x4845_0512)
        for _ in 0..<1000 {
            let t = Self.month + Double.random(in: 0...86_400, using: &random)
            let speed = Double.random(in: -400...400, using: &random)
            let wrapped = (speed * t).truncatingRemainder(dividingBy: 360)
            let pose = try #require(Self.degrees(PartMotion.spin(degreesPerSecond: speed).pose(at: Self.time(t), pivot: Self.pivot)))
            #expect(abs(Double(pose) - wrapped) <= 1e-4)
            #expect(abs(pose) < 360)
        }
        // Exactly one turn is the rest angle, and the pivot is passed through untouched.
        #expect(spin.pose(at: Self.time(9), pivot: Self.pivot) == .turned(degrees: 0, pivot: Self.pivot))
        #expect(spin.pose(at: Self.time(11.25), pivot: Self.pivot) == .turned(degrees: 90, pivot: Self.pivot))
    }

    // MARK: E-XF-3

    @Test func `E-XF-3 sway equals the formula to 1e-6 over 1000 seeded amplitudes periods and phases`() {
        var random = SplitMix64(seed: 0x4845_0503)
        var largest = 0.0
        for _ in 0..<1000 {
            let amplitude = Double.random(in: 0...15, using: &random)
            let period = Double.random(in: 0.25...20, using: &random)
            let phase = Double.random(in: -1...2, using: &random)
            let t = Double.random(in: -100...1000, using: &random)
            let angle = PartMotion.sway(amplitudeDegrees: amplitude, period: period, phase: phase).angle(at: Self.time(t))
            #expect(abs(angle - Self.swayFormula(amplitude, period, phase, t)) <= 1e-6)
            #expect(abs(angle) <= amplitude)
            largest = max(largest, abs(angle))
        }
        // The samples are not all near zero: the bound above would hold for a part that never moved.
        #expect(largest > 14)
    }

    @Test func `E-XF-3 known values of a sway`() {
        let sway = PartMotion.sway(amplitudeDegrees: 10, period: 4, phase: 0)
        for (t, expected) in [(0.0, 0.0), (1, 10), (2, 0), (3, -10), (4, 0), (1.0 / 3, 5)] {
            #expect(abs(sway.angle(at: Self.time(t)) - expected) <= 1e-9, "\(t)")
        }
        // The phase is in turns: a quarter starts at the amplitude, a half runs the other way.
        #expect(abs(PartMotion.sway(amplitudeDegrees: 10, period: 4, phase: 0.25).angle(at: .zero) - 10) <= 1e-9)
        #expect(abs(PartMotion.sway(amplitudeDegrees: 10, period: 4, phase: 0.5).angle(at: Self.time(1)) + 10) <= 1e-9)
        // The pose is the angle about the pivot, and a sway is no flipbook.
        #expect(sway.pose(at: Self.time(1), pivot: Self.pivot) == .turned(degrees: 10, pivot: Self.pivot))
        #expect(sway.column(at: Self.time(1)) == 0)
    }

    @Test func `E-XF-3 a sway without a loop or a finite value stands still`() {
        for period in [0, -4, Double.nan, .infinity, -.infinity] {
            #expect(PartMotion.sway(amplitudeDegrees: 10, period: period, phase: 0.25).angle(at: Self.time(1)) == 0, "\(period)")
        }
        for bad in Self.unreal {
            #expect(PartMotion.sway(amplitudeDegrees: bad, period: 4, phase: 0.25).angle(at: Self.time(1)) == 0)
            #expect(PartMotion.sway(amplitudeDegrees: 10, period: 4, phase: bad).angle(at: Self.time(1)) == 0)
            #expect(PartMotion.sway(amplitudeDegrees: 10, period: 4, phase: 0.25).angle(at: Self.time(bad)) == 0)
            #expect(PartMotion.sway(amplitudeDegrees: 10, period: 4, phase: 0.25).pose(at: Self.time(bad), pivot: Self.pivot) == .turned(degrees: 0, pivot: Self.pivot))
        }
        // The control: the same sway with real numbers moves.
        #expect(abs(PartMotion.sway(amplitudeDegrees: 10, period: 4, phase: 0.25).angle(at: Self.time(1))) <= 1e-9)
        #expect(PartMotion.sway(amplitudeDegrees: 10, period: 4, phase: 0.25).angle(at: Self.time(0.5)) > 7)
    }

    @Test func `E-XF-3 a sway repeats exactly a period later at any uptime`() {
        var random = SplitMix64(seed: 0x4845_0513)
        for _ in 0..<1000 {
            let amplitude = Double.random(in: 1...15, using: &random)
            // Periods a Double holds exactly, so k periods later is a representable time.
            let period = Double(Int.random(in: 1...80, using: &random)) / 4
            let phase = Double.random(in: 0...1, using: &random)
            let t = Double(Int.random(in: -4000...4000, using: &random)) / 64
            let sway = PartMotion.sway(amplitudeDegrees: amplitude, period: period, phase: phase)
            let cycles = (Self.month / period).rounded()
            #expect(abs(sway.angle(at: Self.time(t + cycles * period)) - sway.angle(at: Self.time(t))) <= 1e-9)
            #expect(abs(sway.angle(at: Self.time(t)) - Self.swayFormula(amplitude, period, phase, t)) <= 1e-9)
        }
        let still = PartMotion.sway(amplitudeDegrees: 0, period: 4, phase: 0.25)
        #expect(still.angle(at: Self.time(0)) == 0 && still.angle(at: Self.time(0.7)) == 0)
    }

    // MARK: E-XF-4

    @Test func `E-XF-4 the column sequence of 8 frames over one second`() {
        let frames = PartMotion.frames(count: 8, period: 1)
        #expect((0..<8).map { frames.column(at: Self.time(Double($0) / 8)) } == [0, 1, 2, 3, 4, 5, 6, 7])
        #expect((0..<8).map { frames.column(at: Self.time((Double($0) + 0.5) / 8)) } == [0, 1, 2, 3, 4, 5, 6, 7])
        #expect((0..<8).map { frames.column(at: Self.time((Double($0) + 0.99) / 8)) } == [0, 1, 2, 3, 4, 5, 6, 7])
        #expect(frames.column(at: Self.time(1)) == 0 && frames.column(at: Self.time(1.125)) == 1)
        // The period is the whole sheet's: twice the period, half the pace.
        let slow = PartMotion.frames(count: 8, period: 2)
        #expect((0..<8).map { slow.column(at: Self.time(Double($0) / 4)) } == [0, 1, 2, 3, 4, 5, 6, 7])
        #expect(slow.column(at: Self.time(0.125)) == 0)
        #expect(frames.pose(at: Self.time(0.3), pivot: Self.pivot) == .cell(column: 2, count: 8))
    }

    @Test func `E-XF-4 the column is floor of frames times the phase over 1000 seeded cases`() {
        var random = SplitMix64(seed: 0x4845_0504)
        var seen = Set<Int>()
        var checked = 0
        for _ in 0..<1000 {
            let count = Int.random(in: 1...16, using: &random)
            let period = Double.random(in: 0.1...10, using: &random)
            let t = Double.random(in: -1000...100_000, using: &random)
            let column = PartMotion.frames(count: count, period: period).column(at: Self.time(t))
            #expect((0..<count).contains(column))
            // The catalogue's formula, where rounding cannot move it across a boundary.
            let turns = t / period
            let position = Double(count) * (turns - turns.rounded(.down))
            if abs(position - position.rounded()) > 1e-4 {
                #expect(column == Int(position.rounded(.down)), "\(count) \(period) \(t)")
                checked += 1
            }
            seen.insert(column)
        }
        #expect(checked > 950 && seen.isSuperset(of: 0..<8))
    }

    @Test func `E-XF-4 a flipbook is never rotated and its edges`() {
        var random = SplitMix64(seed: 0x4845_0514)
        for _ in 0..<1000 {
            let frames = PartMotion.frames(count: Int.random(in: 1...16, using: &random), period: Double.random(in: 0.1...10, using: &random))
            let time = Self.time(Double.random(in: -100...1000, using: &random))
            #expect(frames.angle(at: time) == 0)
            guard case .cell = frames.pose(at: time, pivot: Self.pivot) else {
                Issue.record("a flipbook's pose is a cell")
                continue
            }
        }
        // One cell is always that cell.
        #expect([0, 0.3, 0.99, 7].allSatisfy { PartMotion.frames(count: 1, period: 1).column(at: Self.time($0)) == 0 })
        // Negative time runs the sheet backwards from its end.
        #expect(PartMotion.frames(count: 8, period: 1).column(at: Self.time(-1.0 / 16)) == 7)
        #expect(PartMotion.frames(count: 8, period: 1).column(at: Self.time(-1)) == 0)
        // Thirty days on, a boundary is still its column.
        #expect((0..<8).map { PartMotion.frames(count: 8, period: 1).column(at: Self.time(Self.month + Double($0) / 8)) } == [0, 1, 2, 3, 4, 5, 6, 7])
        // No sheet, no loop, no time: column 0, and the pose keeps the count for the renderer to refuse.
        for count in [0, -1, Int.min] {
            #expect(PartMotion.frames(count: count, period: 1).column(at: Self.time(0.6)) == 0)
            #expect(PartMotion.frames(count: count, period: 1).pose(at: Self.time(0.6), pivot: Self.pivot) == .cell(column: 0, count: count))
        }
        for period in [0, -1, Double.nan, .infinity, -.infinity] {
            #expect(PartMotion.frames(count: 8, period: period).column(at: Self.time(0.6)) == 0, "\(period)")
        }
        for bad in Self.unreal {
            #expect(PartMotion.frames(count: 8, period: 1).column(at: Self.time(bad)) == 0)
        }
        #expect(PartMotion.frames(count: 8, period: 1).column(at: Self.time(0.6)) == 4)
    }

    // MARK: E-XF-7

    @Test func `E-XF-7 a gust and a calm scale keep period phase and zero crossings over 1000 seeded cases`() {
        var random = SplitMix64(seed: 0x4845_0507)
        for index in 0..<1000 {
            let amplitude = Double.random(in: 1...15, using: &random)
            let period = Double.random(in: 0.5...20, using: &random)
            let phase = Double.random(in: 0...1, using: &random)
            let factor = index % 2 == 0 ? 1.5 : 0.3
            let sway = PartMotion.sway(amplitudeDegrees: amplitude, period: period, phase: phase)
            let scaled = sway.scaled(amplitude: factor)
            // Period and phase are the same values; only the amplitude moved.
            #expect(scaled == .sway(amplitudeDegrees: amplitude * factor, period: period, phase: phase))
            // The crossings of the formula: 2 pi (t / period + phase) = k pi.
            let k = Double(Int.random(in: -6...40, using: &random))
            let crossing = Self.time(period * (k / 2 - phase))
            #expect(abs(sway.angle(at: crossing)) <= 1e-9 * amplitude)
            #expect(abs(scaled.angle(at: crossing)) <= 1e-9 * amplitude)
            // Between crossings both are on the same side, by the factor.
            let t = Self.time(Double.random(in: -50...500, using: &random))
            let (plain, gust) = (sway.angle(at: t), scaled.angle(at: t))
            #expect(abs(gust - factor * plain) <= 1e-12 * amplitude)
            if abs(plain) > 1e-6 {
                #expect((gust > 0) == (plain > 0))
            }
            // A quarter period after a crossing the part is at its extreme, scaled.
            let extreme = Self.time(period * (k / 2 - phase) + period / 4)
            #expect(abs(abs(scaled.angle(at: extreme)) - amplitude * factor) <= 1e-9 * amplitude)
        }
    }

    @Test func `E-XF-7 a scale that is not finite stands still`() {
        let sway = PartMotion.sway(amplitudeDegrees: 10, period: 4, phase: 0)
        for bad in Self.unreal {
            for t in [0, 0.5, 1, 2.5] {
                #expect(sway.scaled(amplitude: bad).angle(at: Self.time(t)) == 0)
            }
            #expect(sway.scaled(amplitude: bad).pose(at: Self.time(1), pivot: Self.pivot) == .turned(degrees: 0, pivot: Self.pivot))
        }
        #expect(sway.scaled(amplitude: 2).angle(at: Self.time(1)) == 20)
    }

    @Test func `E-XF-7 scale 0, 1 and negative, and motions without an amplitude`() {
        let sway = PartMotion.sway(amplitudeDegrees: 10, period: 4, phase: 0.125)
        #expect(sway.scaled(amplitude: 1) == sway)
        #expect([0, 0.4, 1, 3.3].allSatisfy { sway.scaled(amplitude: 0).angle(at: Self.time($0)) == 0 })
        // A negative scale swings the other way through the same crossings.
        let mirrored = sway.scaled(amplitude: -1)
        #expect(mirrored == .sway(amplitudeDegrees: -10, period: 4, phase: 0.125))
        for t in [0.3, 1.1, 2.9] {
            #expect(mirrored.angle(at: Self.time(t)) == -sway.angle(at: Self.time(t)))
        }
        #expect(abs(mirrored.angle(at: Self.time(1.5))) <= 1e-9 && abs(sway.angle(at: Self.time(1.5))) <= 1e-9)
        // A spin and a flipbook have no amplitude.
        #expect(PartMotion.spin(degreesPerSecond: 40).scaled(amplitude: 1.5) == .spin(degreesPerSecond: 40))
        #expect(PartMotion.frames(count: 8, period: 1).scaled(amplitude: 0) == .frames(count: 8, period: 1))
    }
}
