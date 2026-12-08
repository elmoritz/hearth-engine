import HearthHarness
import Testing

/// The form of a time probe (E-GATE-6): the least of N separately timed passes, held on a stand-in clock, so
/// that no test here reads a duration off the machine.
struct TimeProbeTests {
    /// A clock and the body it times: run k of the body after the `warmUp` first ones takes `passes[k]` units,
    /// a warm-up run takes none, and reading the clock takes none. It counts its readings and the body's runs.
    final class StandIn {
        let passes: [Double]
        let warmUp: Int
        private(set) var readings = 0
        private(set) var runs = 0
        /// The body's runs at the clock's first reading.
        private(set) var runsAtFirstReading: Int?
        private var time = 0.0

        init(_ passes: [Double], warmUp: Int = 0) {
            self.passes = passes
            self.warmUp = warmUp
        }

        func now() -> Double {
            if readings == 0 { runsAtFirstReading = runs }
            readings += 1
            return time
        }

        func body() {
            if runs >= warmUp, runs - warmUp < passes.count { time += passes[runs - warmUp] }
            runs += 1
        }

        func least() throws -> Double {
            try TimeProbe.least(passes: passes.count, warmUp: warmUp, now: now, body)
        }

        /// The form the probes had before HE-140: one region over all the passes, divided by their number.
        func meanOfOneRegion() -> Double {
            let start = now()
            for _ in passes { body() }
            return (now() - start) / Double(passes.count)
        }
    }

    struct Stop: Error, Equatable {}

    static func refusal(_ body: () throws -> Double) -> TimeProbe.Refusal? {
        do {
            _ = try body()
            return nil
        } catch {
            return error as? TimeProbe.Refusal
        }
    }

    // MARK: happy

    @Test func `E-GATE-6 the least of passes of 5, 3 and 9 units is 3`() throws {
        let clock = StandIn([5, 3, 9])
        #expect(try clock.least() == 3)
        // Once per pass boundary: before the first pass, between two passes, after the last.
        #expect(clock.readings == 4)
        #expect(clock.runs == 3)
    }

    @Test func `E-GATE-6 warm-up passes run before the first reading and are not timed`() throws {
        let clock = StandIn([5, 3, 9], warmUp: 2)
        #expect(try clock.least() == 3)
        #expect(clock.runsAtFirstReading == 2)
        #expect(clock.runs == 5 && clock.readings == 4)
        // A clock that runs through the warm-up: were a warm-up pass timed, its 1 unit would be the least.
        var (time, runs, readings) = (0.0, 0, 0)
        let steps: [Double] = [1, 5, 3, 9]
        let least = try TimeProbe.least(
            passes: 3, warmUp: 1,
            now: {
                readings += 1
                return time
            },
            {
                time += steps[runs]
                runs += 1
            })
        #expect(least == 3 && runs == 4 && readings == 4)
    }

    @Test func `E-GATE-6 the real clock gives a finite time that is not negative`() throws {
        var runs = 0
        let time = try TimeProbe.milliseconds(passes: 3, warmUp: 1) { runs += 1 }
        #expect(runs == 4)
        // No duration is asserted (test rule 7): only that the reading is a time.
        #expect(time.isFinite && time >= 0)
    }

    // MARK: unhappy

    @Test func `E-GATE-6 fewer than one pass is refused`() {
        for passes in [0, -1, Int.min] {
            var (runs, readings) = (0, 0)
            let refused = Self.refusal {
                try TimeProbe.least(
                    passes: passes,
                    now: {
                        readings += 1
                        return 0
                    },
                    { runs += 1 })
            }
            #expect(refused == .passes(passes))
            #expect(runs == 0 && readings == 0, "\(passes) passes")
            #expect(Self.refusal { try TimeProbe.milliseconds(passes: passes) { runs += 1 } } == .passes(passes))
            #expect(runs == 0, "\(passes) passes on the real clock")
        }
    }

    @Test func `E-GATE-6 a negative warm-up is refused`() {
        var (runs, readings) = (0, 0)
        func least(passes: Int, warmUp: Int) -> TimeProbe.Refusal? {
            Self.refusal {
                try TimeProbe.least(
                    passes: passes, warmUp: warmUp,
                    now: {
                        readings += 1
                        return 0
                    },
                    { runs += 1 })
            }
        }
        #expect(least(passes: 3, warmUp: -1) == .warmUp(-1))
        #expect(least(passes: 1, warmUp: Int.min) == .warmUp(Int.min))
        // The passes are judged first.
        #expect(least(passes: 0, warmUp: -1) == .passes(0))
        #expect(runs == 0 && readings == 0)
        #expect(Self.refusal { try TimeProbe.milliseconds(passes: 1, warmUp: -1) { runs += 1 } } == .warmUp(-1))
        #expect(runs == 0)
    }

    @Test func `E-GATE-6 a body that throws is rethrown`() {
        var runs = 0
        #expect(throws: Stop()) {
            _ = try TimeProbe.least(passes: 3, now: { 0 }) {
                runs += 1
                if runs == 2 { throw Stop() }
            }
        }
        #expect(runs == 2)
        // In the warm-up as well.
        runs = 0
        #expect(throws: Stop()) {
            _ = try TimeProbe.least(passes: 3, warmUp: 2, now: { 0 }) {
                runs += 1
                throw Stop()
            }
        }
        #expect(runs == 1)
    }

    // MARK: edge

    @Test func `E-GATE-6 one pass returns that pass`() throws {
        let clock = StandIn([7])
        #expect(try clock.least() == 7)
        #expect(clock.readings == 2 && clock.runs == 1)
    }

    @Test func `E-GATE-6 the least is found first, last and among equals`() throws {
        #expect(try StandIn([3, 5, 9]).least() == 3)
        #expect(try StandIn([9, 5, 3]).least() == 3)
        #expect(try StandIn([4, 4, 4]).least() == 4)
        #expect(try StandIn([5, 0, 9]).least() == 0)
    }

    @Test func `E-GATE-6 no warm-up runs the body only for the timed passes`() throws {
        // The default of the helper, with no `warmUp` named.
        var (runs, readings, runsAtFirstReading) = (0, 0, -1)
        let least = try TimeProbe.least(
            passes: 3,
            now: {
                if readings == 0 { runsAtFirstReading = runs }
                readings += 1
                return Double(runs * runs)
            },
            { runs += 1 })
        // Readings 0, 1, 4 and 9: passes of 1, 3 and 5 units.
        #expect(least == 1 && runs == 3 && runsAtFirstReading == 0)
        let explicit = StandIn([5, 3, 9], warmUp: 0)
        #expect(try explicit.least() == 3)
        #expect(explicit.runsAtFirstReading == 0 && explicit.runs == 3)
    }

    @Test func `E-GATE-6 a duration reads in milliseconds, whole seconds and the part of one`() {
        // Constructed durations, no clock: 2 s and half a millisecond.
        #expect(TimeProbe.milliseconds(of: Duration(secondsComponent: 2, attosecondsComponent: 500_000_000_000_000)) == 2000.5)
        #expect(TimeProbe.milliseconds(of: .zero) == 0)
        #expect(TimeProbe.milliseconds(of: .seconds(3)) == 3000)
        #expect(TimeProbe.milliseconds(of: .milliseconds(1)) == 1)
        #expect(TimeProbe.milliseconds(of: .microseconds(250)) == 0.25)
        // One second less one attosecond is not a second, and reads as 1000 ms at a Double's precision.
        #expect(TimeProbe.milliseconds(of: Duration(secondsComponent: 0, attosecondsComponent: 999_999_999_999_999_999)) == 1000)
        // A negative duration keeps its sign in both parts; a year is exact.
        #expect(TimeProbe.milliseconds(of: .milliseconds(-1500)) == -1500)
        #expect(TimeProbe.milliseconds(of: .seconds(31_536_000)) == 31_536_000_000)
    }

    // MARK: property

    @Test func `E-GATE-6 the least of any passes is their minimum, in any order`() throws {
        var random = SplitMix64(seed: 0x6A7E_0140)
        for index in 0..<1000 {
            // Whole numbers, so every sum the clock makes and every difference the helper takes is exact.
            let passes = (0..<Int.random(in: 1...12, using: &random)).map { _ in Double(Int.random(in: 0...1000, using: &random)) }
            let warmUp = Int.random(in: 0...3, using: &random)
            let minimum = try #require(passes.min())
            let clock = StandIn(passes, warmUp: warmUp)
            let least = try clock.least()
            #expect(least == minimum, "case \(index)")
            #expect(clock.readings == passes.count + 1 && clock.runs == passes.count + warmUp, "case \(index)")
            #expect(clock.runsAtFirstReading == warmUp, "case \(index)")
            #expect(least <= StandIn(passes).meanOfOneRegion(), "case \(index)")
            #expect(try StandIn(passes.reversed(), warmUp: warmUp).least() == least, "case \(index)")
            #expect(try StandIn(passes.shuffled(using: &random), warmUp: warmUp).least() == least, "case \(index)")
        }
    }

    // MARK: negative control

    @Test func `E-GATE-6 control the mean of one region reads 17 thirds`() throws {
        let clock = StandIn([5, 3, 9])
        let mean = clock.meanOfOneRegion()
        #expect(mean == 17.0 / 3)
        #expect(clock.runs == 3)
        // The same readings through the helper: the mean carries the slow pass, the least does not.
        #expect(try StandIn([5, 3, 9]).least() != mean)
    }
}
