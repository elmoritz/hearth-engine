import os

/// Whether texture uploads may be committed (E-LIFE-5, pitfall 2.14): closed while the host is in the background,
/// where a committed command buffer fails `notPermitted` or aborts with `accessRevoked`. A load that reaches a
/// closed gate waits there, pending, and goes on when the gate opens; nothing here reads a clock, so nothing
/// times out (invariant 1).
///
/// The gate belongs to a `TextureLibrary` and closes only while it has a keeper, someone who will open it again:
/// the frame loop is one from its start to its `invalidate()`, unless its host's background keeps the GPU
/// (`FrameLoop.uploadsWaitInBackground`), and sets the gate from the host's lifecycle. A gate without a keeper
/// (the offscreen renderer's, a described library's, a loop's after `invalidate()` or under a macOS host view)
/// is open and stays open, so a load there never waits; an upload that loses the GPU there is a failure, not a
/// wait.
final class UploadGate: Sendable {
    /// The gate as a value: open or closed, how often it opened, and whether it has a keeper. Pure, so the rule
    /// is tested without a task.
    struct Rule: Sendable, Hashable {
        /// Test switch: a gate that never closes, as before HE-71 (E-LIFE-5's negative control).
        let staysOpen: Bool
        private(set) var isOpen = true
        /// How often a closed gate opened. An upload is stamped with the opening it passed in.
        private(set) var opening = 0
        /// Whether someone will open the gate when it is closed: true from a `set(open:)` until the next
        /// `leave(forGood:)`. Nothing closes a gate nobody keeps.
        private(set) var isKept = false
        /// The keeper left for good: the gate is open and no later `set(open:)` moves it or keeps it.
        private(set) var isReleased = false

        init(staysOpen: Bool = false) {
            self.staysOpen = staysOpen
        }

        /// Opens or closes, and makes the caller the gate's keeper. True when this call opened a closed gate:
        /// the waiters go on. Changes nothing once a keeper left for good.
        mutating func set(open: Bool) -> Bool {
            guard !isReleased else { return false }
            isKept = true
            guard open != isOpen, open || !staysOpen else { return false }
            isOpen = open
            if open {
                opening += 1
            }
            return open
        }

        /// The keeper steps back: the gate opens, and nothing closes it until a keeper sets it again or, when
        /// `forGood`, ever. True when this call opened a closed gate, as for `set(open:)`.
        mutating func leave(forGood: Bool) -> Bool {
            let opened = set(open: true)
            isKept = false
            isReleased = isReleased || forGood
            return opened
        }

        /// An upload that passed in `opening` lost the GPU. True when it is to be repeated: the gate has a
        /// keeper, and is closed until the next opening. A loss reported from an earlier opening closes nothing,
        /// since the host has come back since and nobody would open the gate again (the completion races the
        /// lifecycle callback, as `LifecycleGate.revoke` has it for frames); it is repeated at once. False when
        /// nobody keeps the gate: nothing closes, and the loss is the caller's to throw.
        mutating func revoke(passedAt opening: Int) -> Bool {
            guard isKept else { return false }
            if opening == self.opening {
                _ = set(open: false)
            }
            return true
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

    /// Whether the gate has a keeper (`Rule.isKept`).
    var isKept: Bool { state.withLock { $0.rule.isKept } }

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

    /// Opens or closes the gate, as its keeper. Opening resumes every parked caller, once.
    func set(open: Bool) {
        move { $0.set(open: open) }
    }

    /// The keeper steps back (`Rule.leave(forGood:)`): every parked caller goes on, and nobody parks here until
    /// a keeper sets the gate again.
    func leave(forGood: Bool) {
        move { $0.leave(forGood: forGood) }
    }

    /// Applies `change`, and resumes the parked callers when it opened the gate.
    private func move(_ change: @Sendable (inout Rule) -> Bool) {
        let (resumed, opening) = state.withLock { state -> ([CheckedContinuation<Int, Never>], Int) in
            guard change(&state.rule) else { return ([], state.rule.opening) }
            defer { state.parked = [] }
            return (state.parked, state.rule.opening)
        }
        for continuation in resumed {
            continuation.resume(returning: opening)
        }
    }

    /// See `Rule.revoke(passedAt:)`.
    func revoke(passedAt opening: Int) -> Bool {
        state.withLock { $0.rule.revoke(passedAt: opening) }
    }
}
