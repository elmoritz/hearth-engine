import Darwin

/// The process's physical footprint (`phys_footprint`), the number the system's memory limits are judged by
/// (E-MEM-2, E-MEM-3). Read through `task_info(TASK_VM_INFO)`, which iOS has as well as macOS.
public enum Footprint {
    /// Bytes, or `nil` when the kernel refuses the query.
    public static func current() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : nil
    }
}
