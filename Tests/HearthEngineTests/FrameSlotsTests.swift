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
}
