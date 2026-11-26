import Darwin

/// The process's physical footprint (`phys_footprint`), the number the system's memory limits are judged by
/// (E-MEM-2, E-MEM-3).
public enum Footprint {
    /// Bytes, or `nil` when the kernel refuses the query.
    public static func current() -> UInt64? {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        return result == 0 ? usage.ri_phys_footprint : nil
    }
}
