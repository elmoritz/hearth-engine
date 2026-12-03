/// Which frame in flight holds which instance buffer of the on-screen ring (E-API-4).
///
/// A frame's instances live in a shared buffer its command buffer reads when it runs, which is after `submit`
/// returned. So a buffer belongs to its frame from the commit until the completion is reported, and a later frame
/// takes the lowest slot nobody holds. That is independent of the order completions arrive in: the rule is only
/// that no two frames in flight share a slot. Pure: no Metal, no buffer, only who holds what.
struct FrameSlots: Sendable, Equatable {
    /// Per slot, the frame in flight that holds it.
    private(set) var holders: [SubmissionID?]

    /// `count` slots, none held. A count below 0 is 0: every submit is then refused.
    init(count: Int) {
        holders = Array(repeating: nil, count: Swift.max(0, count))
    }

    /// How many frames hold a slot.
    var inFlight: Int {
        holders.count { $0 != nil }
    }

    /// The lowest slot no frame in flight holds. Throws `framesInFlight` when every slot is held.
    func free() throws(EngineError) -> Int {
        guard let slot = holders.firstIndex(where: { $0 == nil }) else {
            throw .framesInFlight(limit: holders.count)
        }
        return slot
    }

    /// Gives `slot` to the frame `id`. A slot outside the ring is nobody's and nothing changes. A slot that is
    /// held changes hands: `free()` never names one, so only a ring that does not ask it does that.
    mutating func hold(_ slot: Int, for id: SubmissionID) {
        guard holders.indices.contains(slot) else { return }
        holders[slot] = id
    }

    /// The frame `id` completed: what it holds is free again. An id that holds nothing changes nothing.
    mutating func release(_ id: SubmissionID) {
        for slot in holders.indices where holders[slot] == id {
            holders[slot] = nil
        }
    }
}
