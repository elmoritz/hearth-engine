/// Which upload staging buffer is kept for reuse, and for how long (E-MEM-5, HE-69). Pure: the buffer is whatever
/// the back end stages through, and a test needs no device.
///
/// A buffer an upload returns is kept only while another upload is in flight, for that one's successor to take:
/// reuse pays during a burst of loads. When the last upload ends nothing is kept, so after a preload the engine
/// holds its pages and no scratch memory the registry does not count. Loads that run one after another, as a
/// preload's members do, therefore make a buffer each.
struct StagingReuse<Buffer> {
    /// Test switch: keep the largest buffer whatever is in flight, the rule before HE-69 (E-MEM-5's control).
    let keepsWhenIdle: Bool
    /// The buffer kept for the next upload, with its length in bytes.
    private(set) var idle: (buffer: Buffer, length: Int)?
    /// Uploads between `begin` and `end`.
    private(set) var inFlight = 0
    /// Buffers made so far (`allocated`), which a taken buffer is not.
    private(set) var allocations = 0

    init(keepsWhenIdle: Bool = false) {
        self.keepsWhenIdle = keepsWhenIdle
    }

    var idleBytes: Int { idle?.length ?? 0 }

    /// An upload starts: it is in flight until `end(returning:)`.
    mutating func begin() {
        inFlight += 1
    }

    /// The idle buffer when it holds at least `length` bytes, taken out of the slot. `nil` when the caller has
    /// to make one; a buffer too small stays idle, until a larger one is returned, the last upload ends or a purge.
    mutating func take(length: Int) -> Buffer? {
        guard let kept = idle, kept.length >= length else { return nil }
        idle = nil
        return kept.buffer
    }

    /// The caller made a buffer.
    mutating func allocated() {
        allocations += 1
    }

    /// An upload ends and returns the buffer it staged through, or none when it failed before it had one. The
    /// larger of that buffer and the idle one is kept while another upload is in flight; the last upload to end
    /// leaves nothing idle.
    mutating func end(returning buffer: (buffer: Buffer, length: Int)?) {
        inFlight -= 1
        guard inFlight > 0 || keepsWhenIdle else {
            idle = nil
            return
        }
        if let buffer, buffer.length > idleBytes {
            idle = buffer
        }
    }

    /// Drops the idle buffer at once (a purge). Buffers of uploads in flight are theirs until they end.
    mutating func purge() {
        idle = nil
    }
}

extension StagingReuse: Sendable where Buffer: Sendable {}
