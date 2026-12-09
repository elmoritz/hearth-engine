import Darwin

/// One reading of the process's memory, taken in one `task_info(TASK_VM_INFO)` call (E-HAR-6): the physical
/// footprint and the two ledgers that tell the Metal driver's own allocation from the rest of it (HE-62: the
/// driver's one-time step is almost all graphics ledger; a second kind is exactly 1 MiB of purgeable
/// nonvolatile memory). The ledger fields are signed, as the kernel has them, so two readings subtract.
public struct FootprintReading: Equatable, Sendable {
    /// `phys_footprint`, the number the system's memory limits are judged by.
    public var physFootprint: UInt64
    /// `ledger_tag_graphics_footprint`: memory tagged as graphics, the driver's own and every texture's.
    public var graphicsFootprint: Int64
    /// `ledger_purgeable_nonvolatile`.
    public var purgeableNonvolatile: Int64

    public init(physFootprint: UInt64, graphicsFootprint: Int64, purgeableNonvolatile: Int64) {
        self.physFootprint = physFootprint
        self.graphicsFootprint = graphicsFootprint
        self.purgeableNonvolatile = purgeableNonvolatile
    }
}

/// The process's physical footprint (`phys_footprint`), the number the system's memory limits are judged by
/// (E-MEM-2, E-MEM-3), and the ledgers beside it (E-HAR-6). Read through `task_info(TASK_VM_INFO)`, which iOS
/// has as well as macOS.
public enum Footprint {
    /// What asks the kernel: handed a struct and its size in `natural_t` words, it fills the one and answers
    /// with the call's result.
    typealias Query = (inout task_vm_info_data_t, inout mach_msg_type_number_t) -> kern_return_t

    /// Bytes, or `nil` when the kernel refuses the query: the `physFootprint` of one `reading()`.
    public static func current() -> UInt64? {
        current(query: kernel)
    }

    /// The footprint and its ledgers from one call, or `nil` when the kernel refuses the query.
    public static func reading() -> FootprintReading? {
        reading(query: kernel)
    }

    /// The one `task_info(TASK_VM_INFO)` call both public readings make.
    static func kernel(_ info: inout task_vm_info_data_t, _ count: inout mach_msg_type_number_t) -> kern_return_t {
        withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
    }

    /// `current()` with the kernel's call handed in: the `phys_footprint` of `reading(query:)`, and `nil` with it.
    static func current(query: Query) -> UInt64? {
        reading(query: query)?.physFootprint
    }

    /// `reading()` with the kernel's call handed in: `query` is asked once, with an empty struct and its size in
    /// `natural_t` words, and a result other than `KERN_SUCCESS` gives no reading, whatever it left in the struct.
    static func reading(query: Query) -> FootprintReading? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        return query(&info, &count) == KERN_SUCCESS ? reading(from: info) : nil
    }

    /// The three fields of a filled `task_vm_info`. A kernel that fills fewer words than the ledgers lie at
    /// leaves them 0, as the struct was made.
    public static func reading(from info: task_vm_info_data_t) -> FootprintReading {
        FootprintReading(
            physFootprint: info.phys_footprint,
            graphicsFootprint: info.ledger_tag_graphics_footprint,
            purgeableNonvolatile: info.ledger_purgeable_nonvolatile)
    }
}
