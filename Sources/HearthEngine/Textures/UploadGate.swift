import os

/// Whether texture uploads may be committed (E-LIFE-5, pitfall 2.14): closed while the host is in the background,
/// where a committed command buffer fails `notPermitted` or aborts with `accessRevoked`. A load that reaches a
/// closed gate waits there, pending, and goes on when the gate opens; nothing here reads a clock, so nothing
/// times out (invariant 1).
///
/// The gate belongs to a `TextureLibrary` and is open until someone closes it: the frame loop does, from the
/// host's lifecycle. A library without a loop (offscreen, described pages) never waits.
final class UploadGate: Sendable {
    /// The gate as a value: open or closed, and how often it opened. Pure, so the rule is tested without a task.
    struct Rule: Sendable, Hashable {
        /// Test switch: a gate that never closes, as before HE-71 (E-LIFE-5's negative control).
        let staysOpen: Bool
        private(set) var isOpen = true
        /// How often a closed gate opened. An upload is stamped with the opening it passed in.
        private(set) var opening = 0

        init(staysOpen: Bool = false) {
            self.staysOpen = staysOpen
        }

        /// Opens or closes. True when this call opened a closed gate: the waiters go on.
        mutating func set(open: Bool) -> Bool {
            guard open != isOpen, open || !staysOpen else { return false }
            isOpen = open
            if open {
                opening += 1
            }
            return open
        }

        /// An upload that passed in `opening` lost the GPU: closed until the next opening. A loss reported from
        /// an earlier opening closes nothing, since the host has come back since and nobody would open the gate
        /// again (the completion races the lifecycle callback, as `LifecycleGate.revoke` has it for frames).
        mutating func revoke(passedAt opening: Int) {
            if opening == self.opening {
                _ = set(open: false)
            }
        }
    }

    private struct State: Sendable {
        var rule: Rule
        var parked: [CheckedContinuation<Int, Never>] = []
        var onWait: (@Sendable () -> Void)?
    }

    private let state: OSAllocatedUnfairLock<State>

    init(staysOpen: Bool = false) {
        state = OSAllocatedUnfairLock(initialState: State(rule: Rule(staysOpen: staysOpen)))
    }

    var isOpen: Bool { state.withLock { $0.rule.isOpen } }

    /// Loads parked at the closed gate.
    var waiting: Int { state.withLock { $0.parked.count } }

    /// `hook` is told each time a caller has parked at the closed gate, so a test can order itself without
    /// sleeping. No product path sets one.
    func observeWaits(_ hook: @escaping @Sendable () -> Void) {
        state.withLock { $0.onWait = hook }
    }

    /// Returns when the gate is open, at once when it is, with the opening the caller passed in.
    func waitUntilOpen() async -> Int {
        await withCheckedContinuation { (continuation: CheckedContinuation<Int, Never>) in
            let (opening, hook) = state.withLock { state -> (Int?, (@Sendable () -> Void)?) in
                if state.rule.isOpen {
                    return (state.rule.opening, nil)
                }
                state.parked.append(continuation)
                return (nil, state.onWait)
            }
            if let opening {
                continuation.resume(returning: opening)
            }
            hook?()
        }
    }

    /// Opens or closes the gate. Opening resumes every parked caller, once.
    func set(open: Bool) {
        let (resumed, opening) = state.withLock { state -> ([CheckedContinuation<Int, Never>], Int) in
            guard state.rule.set(open: open) else { return ([], state.rule.opening) }
            defer { state.parked = [] }
            return (state.parked, state.rule.opening)
        }
        for continuation in resumed {
            continuation.resume(returning: opening)
        }
    }

    /// See `Rule.revoke(passedAt:)`.
    func revoke(passedAt opening: Int) {
        state.withLock { $0.rule.revoke(passedAt: opening) }
    }
}
