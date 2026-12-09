import Darwin
@testable import HearthHarness
import Testing

/// The footprint reading and its ledgers (E-HAR-6, HE-84). The kernel's call is handed in through
/// `Footprint.reading(query:)` and `Footprint.current(query:)`, so everything but the two live readings is judged
/// on a struct the test filled.
@Suite struct FootprintTests {
    static func info(phys: UInt64 = 0, graphics: Int64 = 0, purgeable: Int64 = 0) -> task_vm_info_data_t {
        var info = task_vm_info_data_t()
        info.phys_footprint = phys
        info.ledger_tag_graphics_footprint = graphics
        info.ledger_purgeable_nonvolatile = purgeable
        return info
    }

    @Test func `E-HAR-6 a reading maps phys_footprint and the two ledgers of task_vm_info`() {
        let reading = Footprint.reading(from: Self.info(phys: 21_283_608, graphics: 2_260_992, purgeable: 1_048_576))
        #expect(reading.physFootprint == 21_283_608)
        #expect(reading.graphicsFootprint == 2_260_992)
        #expect(reading.purgeableNonvolatile == 1_048_576)
        #expect(reading == FootprintReading(physFootprint: 21_283_608, graphicsFootprint: 2_260_992, purgeableNonvolatile: 1_048_576))
    }

    @Test func `E-HAR-6 the live reading comes from one task_info call and current is its phys_footprint`() throws {
        var calls = 0
        var counts = [mach_msg_type_number_t]()
        var empty = false
        let reading = Footprint.reading { info, count in
            calls += 1
            counts.append(count)
            empty = info.phys_footprint == 0 && info.ledger_tag_graphics_footprint == 0 && info.ledger_purgeable_nonvolatile == 0
            info = Self.info(phys: 7, graphics: 5, purgeable: 3)
            return KERN_SUCCESS
        }
        #expect(calls == 1)
        // The count is the struct's size in the words `task_info` counts: all of it, so the ledgers are asked for.
        #expect(counts == [mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)])
        #expect(MemoryLayout<natural_t>.size == 4)
        #expect(empty)
        #expect(reading == FootprintReading(physFootprint: 7, graphicsFootprint: 5, purgeableNonvolatile: 3))

        // The kernel itself: a process has a footprint. That `current()` is the query's `phys_footprint` and no
        // other field is pinned through the seam, by the test below; two live readings are not compared.
        let live = try #require(Footprint.reading())
        #expect(live.physFootprint > 0)
        let current = try #require(Footprint.current())
        #expect(current > 0)
    }

    @Test func `E-HAR-6 current is the phys_footprint of the one query, and nothing when it is refused`() {
        // Three distinct values, each once in every place: `current` reading either ledger, or the largest or
        // the smallest of the three, gives another number in at least one of the structs.
        let structs: [(phys: UInt64, graphics: Int64, purgeable: Int64)] = [(7, 5, 3), (3, 7, 5), (5, 3, 7), (0, 5, 3), (.max, -2, .min)]
        for values in structs {
            var calls = 0
            var counts = [mach_msg_type_number_t]()
            let current = Footprint.current { info, count in
                calls += 1
                counts.append(count)
                info = Self.info(phys: values.phys, graphics: values.graphics, purgeable: values.purgeable)
                return KERN_SUCCESS
            }
            // A footprint of 0 the kernel answered with is 0, not a refusal.
            #expect(current == values.phys, "\(values)")
            #expect(current != UInt64(bitPattern: values.graphics) && current != UInt64(bitPattern: values.purgeable), "\(values)")
            // The same single query `reading` makes, with the whole struct asked for.
            #expect(calls == 1)
            #expect(counts == [mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)])
        }
        // Refused: nothing, whatever the query left in the struct, and it is still asked once.
        for refusal in [KERN_FAILURE, KERN_INVALID_ARGUMENT, -1, 1, Int32.max, Int32.min] {
            var calls = 0
            let current = Footprint.current { info, _ in
                calls += 1
                info = Self.info(phys: 7, graphics: 5, purgeable: 3)
                return refusal
            }
            #expect(current == nil, "result \(refusal)")
            #expect(calls == 1)
        }
    }

    @Test func `E-HAR-6 control a reading with only the graphics ledger changed differs`() {
        let base = Footprint.reading(from: Self.info(phys: 20 << 20, graphics: 4 << 20, purgeable: 1 << 20))
        let graphics = Footprint.reading(from: Self.info(phys: 20 << 20, graphics: (4 << 20) + 1, purgeable: 1 << 20))
        #expect(graphics != base)
        #expect(graphics.physFootprint == base.physFootprint && graphics.purgeableNonvolatile == base.purgeableNonvolatile)
        #expect(graphics.graphicsFootprint == base.graphicsFootprint + 1)
        // The same for the other ledger and for the footprint: no field is read from another's place.
        let purgeable = Footprint.reading(from: Self.info(phys: 20 << 20, graphics: 4 << 20, purgeable: (1 << 20) + 1))
        #expect(purgeable != base && purgeable.physFootprint == base.physFootprint && purgeable.graphicsFootprint == base.graphicsFootprint)
        #expect(purgeable.purgeableNonvolatile == base.purgeableNonvolatile + 1)
        let phys = Footprint.reading(from: Self.info(phys: (20 << 20) + 1, graphics: 4 << 20, purgeable: 1 << 20))
        #expect(phys != base && phys.graphicsFootprint == base.graphicsFootprint && phys.purgeableNonvolatile == base.purgeableNonvolatile)
        #expect(phys.physFootprint == base.physFootprint + 1)
    }

    @Test func `E-HAR-6 a query the kernel refuses gives no reading`() {
        for refusal in [KERN_FAILURE, KERN_INVALID_ARGUMENT, KERN_INVALID_ADDRESS, -1, 1, Int32.max, Int32.min] {
            var calls = 0
            let reading = Footprint.reading { info, _ in
                calls += 1
                // A refused query that wrote something is still refused.
                info = Self.info(phys: 7, graphics: 5, purgeable: 3)
                return refusal
            }
            #expect(reading == nil, "result \(refusal)")
            #expect(calls == 1)
        }
        #expect(KERN_SUCCESS == 0)
    }

    @Test func `E-HAR-6 a reading of an empty struct and of the extremes of each field`() {
        #expect(Footprint.reading(from: task_vm_info_data_t()) == FootprintReading(physFootprint: 0, graphicsFootprint: 0, purgeableNonvolatile: 0))
        #expect(
            Footprint.reading(from: Self.info(phys: .max, graphics: .max, purgeable: .min))
                == FootprintReading(physFootprint: .max, graphicsFootprint: .max, purgeableNonvolatile: .min))
        #expect(
            Footprint.reading(from: Self.info(phys: 1, graphics: .min, purgeable: .max))
                == FootprintReading(physFootprint: 1, graphicsFootprint: .min, purgeableNonvolatile: .max))
        // A ledger is signed and can read below zero.
        #expect(Footprint.reading(from: Self.info(graphics: -1, purgeable: -16_384)).graphicsFootprint == -1)
        #expect(Footprint.reading(from: Self.info(graphics: -1, purgeable: -16_384)).purgeableNonvolatile == -16_384)
    }

    @Test func `E-HAR-6 property a reading is its three fields and nothing else of the struct`() {
        var generator = SplitMix64(seed: 0x84_6)
        for _ in 0..<1000 {
            let phys = generator.next()
            let graphics = Int64(bitPattern: generator.next())
            let purgeable = Int64(bitPattern: generator.next())
            var info = Self.info(phys: phys, graphics: graphics, purgeable: purgeable)
            let reading = Footprint.reading(from: info)
            #expect(reading == FootprintReading(physFootprint: phys, graphicsFootprint: graphics, purgeableNonvolatile: purgeable))
            // The fields beside the three, the ones a wrong mapping would read: none moves the reading.
            info.resident_size = generator.next()
            info.internal = generator.next()
            info.ledger_phys_footprint_peak = Int64(bitPattern: generator.next())
            info.ledger_purgeable_volatile = Int64(bitPattern: generator.next())
            info.ledger_purgeable_novolatile_compressed = Int64(bitPattern: generator.next())
            info.ledger_tag_graphics_footprint_compressed = Int64(bitPattern: generator.next())
            info.ledger_tag_media_footprint = Int64(bitPattern: generator.next())
            #expect(Footprint.reading(from: info) == reading)
            // Each of the three does.
            let other = generator.next() | 1
            var changed = info
            changed.phys_footprint = phys ^ other
            #expect(Footprint.reading(from: changed) != reading)
            changed = info
            changed.ledger_tag_graphics_footprint = graphics ^ Int64(bitPattern: other)
            #expect(Footprint.reading(from: changed) != reading)
            changed = info
            changed.ledger_purgeable_nonvolatile = purgeable ^ Int64(bitPattern: other)
            #expect(Footprint.reading(from: changed) != reading)
        }
    }
}
