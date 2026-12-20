import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// The ownership rule of the on-screen instance ring, without a GPU (E-API-4).
@Suite struct FrameSlotsTests {
    static func id(_ value: Int) -> SubmissionID {
        SubmissionID(value: value)
    }

    static func refusal(_ slots: FrameSlots) -> EngineError? {
        do throws(EngineError) {
            _ = try slots.free()
            return nil
        } catch {
            return error
        }
    }

    @Test func `E-API-4 a slot is the lowest one no frame in flight holds`() throws {
        var slots = FrameSlots(count: 3)
        #expect(slots.inFlight == 0)
        for expected in 0..<3 {
            let slot = try slots.free()
            #expect(slot == expected)
            slots.hold(slot, for: Self.id(expected))
            #expect(slots.inFlight == expected + 1)
        }
        #expect(slots.holders == [Self.id(0), Self.id(1), Self.id(2)])
        // Completions in any order: the middle one first, then the first.
        slots.release(Self.id(1))
        #expect(try slots.free() == 1)
        slots.release(Self.id(0))
        #expect(try slots.free() == 0)
        #expect(slots.inFlight == 1)
        slots.hold(0, for: Self.id(3))
        #expect(try slots.free() == 1)
        #expect(slots.holders == [Self.id(3), nil, Self.id(2)])
    }

    @Test func `E-API-4 full slots refuse with framesInFlight and its description`() throws {
        var slots = FrameSlots(count: 3)
        for value in 0..<2 {
            slots.hold(try slots.free(), for: Self.id(value))
        }
        // Two of three held is not full: the boundary.
        #expect(Self.refusal(slots) == nil)
        slots.hold(try slots.free(), for: Self.id(2))
        #expect(Self.refusal(slots) == .framesInFlight(limit: 3))
        #expect(throws: EngineError.framesInFlight(limit: 3)) { try slots.free() }
        slots.release(Self.id(2))
        #expect(try slots.free() == 2)
        #expect("\(EngineError.framesInFlight(limit: 3))" == "3 frames are in flight, which is every instance buffer the submitter has")
    }

    @Test func `E-API-4 slots of count zero one and a negative count`() throws {
        for count in [0, -1, .min] {
            var none = FrameSlots(count: count)
            #expect(none.holders.isEmpty)
            #expect(none.inFlight == 0)
            #expect(Self.refusal(none) == .framesInFlight(limit: 0))
            none.hold(0, for: Self.id(0))
            #expect(none.holders.isEmpty)
        }
        var one = FrameSlots(count: 1)
        #expect(try one.free() == 0)
        // A slot outside the ring is nobody's.
        one.hold(1, for: Self.id(7))
        one.hold(-1, for: Self.id(7))
        #expect(one.holders == [nil])
        one.hold(0, for: Self.id(7))
        #expect(one.inFlight == 1)
        #expect(Self.refusal(one) == .framesInFlight(limit: 1))
        // An id that holds nothing releases nothing.
        one.release(Self.id(8))
        #expect(one.holders == [Self.id(7)])
        // A slot handed to a second frame (the broken ring of the control) is that frame's: the first one's
        // completion does not free it.
        one.hold(0, for: Self.id(9))
        one.release(Self.id(7))
        #expect(one.holders == [Self.id(9)])
        one.release(Self.id(9))
        #expect(one.holders == [nil])
        #expect(try one.free() == 0)
    }

    @Test func `E-API-4 property slots never hand out a held slot`() {
        var random = SplitMix64(seed: 0x4E72)
        for _ in 0..<1000 {
            let count = Int(random.next() % 6)
            var slots = FrameSlots(count: count)
            // The model: which submission holds each slot.
            var model = [Int?](repeating: nil, count: count)
            var next = 0
            for _ in 0..<40 {
                let held = model.compactMap { $0 }
                if random.next() % 3 != 0 || held.isEmpty {
                    let lowest = model.firstIndex(of: nil)
                    do throws(EngineError) {
                        let slot = try slots.free()
                        #expect(slot == lowest)
                        #expect(model.indices.contains(slot) && model[slot] == nil)
                        slots.hold(slot, for: Self.id(next))
                        if model.indices.contains(slot) {
                            model[slot] = next
                        }
                        next += 1
                    } catch {
                        #expect(lowest == nil)
                        #expect(error == .framesInFlight(limit: count))
                    }
                } else {
                    let done = held[Int(random.next() % UInt64(held.count))]
                    slots.release(Self.id(done))
                    model = model.map { $0 == done ? nil : $0 }
                }
                #expect(slots.inFlight == model.compactMap { $0 }.count)
                #expect(slots.holders == model.map { $0.map(Self.id) })
            }
        }
    }

    // MARK: E-API-4, the ring's growth (HE-161)

    @Test func `E-API-4 growth is at least half again and the first length is the need`() {
        // A slot without a buffer takes exactly what the frame needs.
        #expect(RingGrowth.length(needed: 1000, current: 0, limit: .max) == 1000)
        // One byte more than held: half again.
        #expect(RingGrowth.length(needed: 1001, current: 1000, limit: .max) == 1500)
        // Half again rounds up at an odd length.
        #expect(RingGrowth.length(needed: 1002, current: 1001, limit: .max) == 1502)
        // A need above half again is the need.
        #expect(RingGrowth.length(needed: 1501, current: 1000, limit: .max) == 1501)
        #expect(RingGrowth.length(needed: 1500, current: 1000, limit: .max) == 1500)
    }

    @Test func `E-API-4 growth past the device's buffer limit`() {
        // A need beyond the limit is asked for as it is: the device refuses it, as it did before (`gpuFailure`).
        #expect(RingGrowth.length(needed: 5000, current: 1000, limit: 4000) == 5000)
        #expect(RingGrowth.length(needed: 5000, current: 0, limit: 4000) == 5000)
        // Half again past the limit, with the need under it: the limit.
        #expect(RingGrowth.length(needed: 1100, current: 1000, limit: 1200) == 1200)
        // The need exactly at the limit: the limit.
        #expect(RingGrowth.length(needed: 1200, current: 1000, limit: 1200) == 1200)
        // Half again exactly at the limit, and one under.
        #expect(RingGrowth.length(needed: 1100, current: 1000, limit: 1500) == 1500)
        #expect(RingGrowth.length(needed: 1100, current: 1000, limit: 1499) == 1499)
    }

    @Test func `E-API-4 growth at zero one and near the largest Int`() {
        // Held is enough: never shrinks, and equal is enough (the comparison's boundary).
        #expect(RingGrowth.length(needed: 1000, current: 1000, limit: .max) == 1000)
        #expect(RingGrowth.length(needed: 10, current: 1000, limit: .max) == 1000)
        #expect(RingGrowth.length(needed: 0, current: 1000, limit: 1) == 1000)
        #expect(RingGrowth.length(needed: 0, current: 0, limit: .max) == 0)
        // One byte held: half again of one, rounded up, is two.
        #expect(RingGrowth.length(needed: 2, current: 1, limit: .max) == 2)
        #expect(RingGrowth.length(needed: 1, current: 0, limit: .max) == 1)
        // Near the largest Int half again does not overflow: it is clamped to the limit.
        #expect(RingGrowth.length(needed: .max, current: .max - 1, limit: .max) == .max)
        let large = Int.max / 4 * 3
        #expect(RingGrowth.length(needed: large + 1, current: large, limit: .max) == .max)
        #expect(RingGrowth.length(needed: large + 1, current: large, limit: 1 << 40) == large + 1)
        // The largest current that half again does not overflow: exact; one more overflows and is clamped.
        let largest = (Int.max / 3) * 2
        #expect(RingGrowth.length(needed: largest + 1, current: largest, limit: .max) == largest + largest / 2)
        #expect(largest + largest / 2 + 1 == .max)
        #expect(RingGrowth.length(needed: largest + 2, current: largest + 1, limit: .max) == .max)
    }

    @Test func `E-API-4 property growth never shrinks and stays under one and a half of the need`() {
        var random = SplitMix64(seed: 0x161)
        for _ in 0..<1000 {
            let needed = Int(random.next() % 1_000_000)
            let current = Int(random.next() % 1_000_000)
            let limit = Int(random.next() % 2_000_000)
            let length = RingGrowth.length(needed: needed, current: current, limit: limit)
            #expect(length >= current && length >= needed)
            if current >= needed {
                #expect(length == current)
            } else {
                // Under 1.5x the need when grown, and never past the limit unless the need is.
                #expect(length == needed || length * 2 < needed * 3)
                #expect(length <= max(needed, limit))
                #expect(length >= min(max(needed, limit), current + (current + 1) / 2))
            }
        }
    }

    @Test func `E-API-4 property a rising need grows a slot at most log1.5 times`() {
        var random = SplitMix64(seed: 0x1610)
        for _ in 0..<1000 {
            var need = 1 + Int(random.next() % 4096)
            let first = need
            var length = 0
            var growths = 0
            var largest = need
            for _ in 0..<Int(1 + random.next() % 200) {
                largest = max(largest, need)
                if length < need {
                    growths += 1
                }
                length = RingGrowth.length(needed: need, current: length, limit: .max)
                #expect(length >= need)
                // The need rises by up to a fifth, or falls a little, as a zoom-out's does.
                need = max(1, need + Int(random.next() % UInt64(need / 5 + 2)) - Int(random.next() % 3))
            }
            #expect(growths <= FrameSlotsTests.growthBound(first: first, largest: largest), "\(first) to \(largest)")
        }
    }

    /// The geometric bound of growths of one slot whose needs run from `first` up to at most `largest`:
    /// 1 + ceil(log1.5(largest / first)).
    static func growthBound(first: Int, largest: Int) -> Int {
        guard first > 0, largest > first else { return 1 }
        return 1 + Int((log(Double(largest) / Double(first)) / log(1.5)).rounded(.up))
    }
}
