@testable import HearthEngine
import HearthHarness
import os
import Testing

/// The gate texture uploads wait at while the host is in the background (E-LIFE-5, E-LIFE-6; HE-71): the rule as
/// a value, and the gate that parks loads on it. No device, no library.
@Suite struct UploadGateTests {
    typealias Rule = UploadGate.Rule

    // MARK: The rule

    @Test func `E-LIFE-5 the rule opens, closes and counts openings`() {
        var rule = Rule()
        #expect(rule.isOpen && rule.opening == 0 && !rule.staysOpen)
        // Open already: nothing opened.
        #expect(rule.set(open: true) == false)
        #expect(rule.isOpen && rule.opening == 0)
        #expect(rule.set(open: false) == false)
        #expect(!rule.isOpen && rule.opening == 0)
        #expect(rule.set(open: false) == false)
        #expect(!rule.isOpen && rule.opening == 0)
        // The one call that tells the waiters to go on.
        #expect(rule.set(open: true) == true)
        #expect(rule.isOpen && rule.opening == 1)
        #expect(rule.set(open: true) == false)
        #expect(rule.isOpen && rule.opening == 1)
        #expect(rule.set(open: false) == false)
        #expect(rule.set(open: true) == true)
        #expect(rule.opening == 2)
    }

    @Test func `E-LIFE-5 control a rule that stays open ignores a close and a revocation`() {
        var rule = Rule(staysOpen: true)
        #expect(rule.set(open: false) == false)
        #expect(rule.isOpen && rule.opening == 0)
        // Kept by that set, so a loss is repeated; it closes nothing.
        #expect(rule.revoke(passedAt: 0) == true)
        #expect(rule.isOpen && rule.opening == 0)
        #expect(rule.set(open: true) == false)
        #expect(rule.isOpen && rule.opening == 0)
    }

    @Test func `E-LIFE-6 the rule revokes only the opening the upload passed`() {
        var rule = Rule()
        // A keeper: the loop, from its start. Open already, so nothing opened.
        #expect(rule.set(open: true) == false && rule.isKept)
        // A loss in the opening the gate is in closes it, and the upload is to be repeated.
        #expect(rule.revoke(passedAt: 0) == true)
        #expect(!rule.isOpen && rule.opening == 0)
        // Closed already: a second loss of that opening changes nothing.
        #expect(rule.revoke(passedAt: 0) == true)
        #expect(!rule.isOpen && rule.opening == 0)
        #expect(rule.set(open: true) == true)
        // The host came back: a loss reported from before the return, and one stamped with an opening that has
        // not happened, close nothing and are repeated all the same.
        #expect(rule.revoke(passedAt: 0) == true)
        #expect(rule.isOpen && rule.opening == 1)
        #expect(rule.revoke(passedAt: 2) == true)
        #expect(rule.isOpen && rule.opening == 1)
        #expect(rule.revoke(passedAt: 1) == true)
        #expect(!rule.isOpen && rule.opening == 1)
        // A revocation costs no opening: the next one is the second.
        #expect(rule.set(open: true) == true)
        #expect(rule.opening == 2)
    }

    @Test func `E-LIFE-6 a rule nobody keeps closes for no loss and repeats none`() {
        // Never set: the offscreen renderer's gate.
        var rule = Rule()
        #expect(!rule.isKept && !rule.isReleased)
        #expect(rule.revoke(passedAt: 0) == false)
        #expect(rule.isOpen && rule.opening == 0 && !rule.isKept)
        // Kept from the first set, whichever way it sets.
        var closed = Rule()
        #expect(closed.set(open: false) == false && closed.isKept && !closed.isOpen)
        #expect(closed.revoke(passedAt: 0) == true)
    }

    @Test func `E-LIFE-5 a rule its keeper left for good opens once and never closes again`() {
        var rule = Rule()
        #expect(rule.set(open: false) == false)
        // Leaving is the opening the waiters go on with.
        #expect(rule.leave(forGood: true) == true)
        #expect(rule.isOpen && rule.opening == 1 && !rule.isKept && rule.isReleased)
        // Nobody keeps it: a close, a loss and leaving again move nothing, and the loss is not repeated.
        #expect(rule.set(open: false) == false)
        #expect(rule.isOpen && !rule.isKept)
        #expect(rule.revoke(passedAt: 1) == false)
        #expect(rule.set(open: true) == false && rule.leave(forGood: true) == false)
        // Leaving for a while after leaving for good does not take the "for good" back.
        #expect(rule.leave(forGood: false) == false)
        #expect(rule.isOpen && rule.opening == 1 && !rule.isKept && rule.isReleased)
        // Left while open: nothing opened, and it is as released.
        var open = Rule()
        #expect(open.set(open: true) == false && open.isKept)
        #expect(open.leave(forGood: true) == false)
        #expect(open.isOpen && open.opening == 0 && !open.isKept && open.isReleased)
        // Left before anyone kept it.
        var fresh = Rule()
        #expect(fresh.leave(forGood: true) == false && fresh.isReleased && !fresh.isKept)
        #expect(fresh.set(open: false) == false && fresh.isOpen)
    }

    @Test func `E-LIFE-5 a rule its keeper left for a while opens, closes for no loss and is kept again by the next set`() {
        var rule = Rule()
        #expect(rule.set(open: false) == false)
        #expect(rule.leave(forGood: false) == true)
        #expect(rule.isOpen && rule.opening == 1 && !rule.isKept && !rule.isReleased)
        #expect(rule.revoke(passedAt: 1) == false)
        #expect(rule.isOpen)
        // The keeper is back: the gate closes again, and a loss is repeated.
        #expect(rule.set(open: false) == false)
        #expect(!rule.isOpen && rule.isKept && !rule.isReleased)
        #expect(rule.revoke(passedAt: 1) == true)
        #expect(rule.set(open: true) == true && rule.opening == 2)
    }

    @Test func `E-LIFE-5 property the rule against a model over 1000 seeded sequences`() {
        var generator = SplitMix64(seed: 0x4845_0071)
        var left = (forAWhile: 0, forGood: 0)
        for _ in 0..<1000 {
            var rule = Rule()
            // The model, written out: every state the gate has been in. It is open when the last one is, and it
            // has opened as often as an open state follows a closed one. It is kept from a set until its
            // keeper leaves, and once one left for good no state follows but open and nobody keeps it.
            var states = [true]
            var kept = false
            var released = false
            func openings() -> Int { zip(states, states.dropFirst()).filter { !$0 && $1 }.count }
            for _ in 0..<Int.random(in: 1...40, using: &generator) {
                let before = rule.opening
                switch Int.random(in: 0..<27, using: &generator) {
                case 0..<8:
                    let opened = rule.set(open: true)
                    #expect(opened == (states.last == false))
                    states.append(true)
                    kept = !released
                case 8..<16:
                    #expect(rule.set(open: false) == false)
                    states.append(released)
                    kept = !released
                case 16..<24:
                    // Stamped with an opening from the past, the present or one ahead.
                    let stamp = Int.random(in: max(0, before - 1)...(before + 1), using: &generator)
                    #expect(rule.revoke(passedAt: stamp) == kept)
                    if kept, stamp == openings() {
                        states.append(false)
                    }
                case 24..<26:
                    #expect(rule.leave(forGood: false) == (states.last == false))
                    states.append(true)
                    kept = false
                    left.forAWhile += 1
                default:
                    #expect(rule.leave(forGood: true) == (states.last == false))
                    states.append(true)
                    kept = false
                    released = true
                    left.forGood += 1
                }
                #expect(rule.isOpen == states.last && rule.opening == openings())
                #expect(rule.isKept == kept && rule.isReleased == released)
                #expect(rule.opening >= before)
            }
        }
        // The sequences do reach both ways of leaving, and what follows them.
        #expect(left.forAWhile > 500 && left.forGood > 500)
    }

    // MARK: The gate

    /// Every wait below is behind a `#require` of the state it depends on: a gate that is open where it should
    /// be closed, or holds a waiter it should have resumed, fails the test here and does not leave it waiting.
    @Test func `E-LIFE-5 the gate parks waiters while closed and resumes each once with the opening`() async throws {
        let gate = UploadGate()
        let waits = Gate()
        let told = OSAllocatedUnfairLock(initialState: 0)
        gate.observeWaits {
            told.withLock { $0 += 1 }
            waits.arrive()
        }
        // Open: through at once, in the opening the gate started in, and no observer is told.
        try #require(gate.isOpen)
        #expect(await gate.waitUntilOpen() == 0)
        #expect(gate.isOpen && gate.waiting == 0 && told.withLock { $0 } == 0 && !gate.isKept)
        gate.set(open: false)
        try #require(!gate.isOpen && gate.isKept)
        let waiters = (0..<3).map { _ in Task { await gate.waitUntilOpen() } }
        await waits.arrived(3)
        #expect(gate.waiting == 3)
        // Closing again and a stale revocation move nobody.
        gate.set(open: false)
        #expect(gate.revoke(passedAt: 5) == true)
        #expect(gate.waiting == 3 && !gate.isOpen)
        gate.set(open: true)
        try #require(gate.waiting == 0)
        for waiter in waiters {
            #expect(await waiter.value == 1)
        }
        #expect(gate.waiting == 0 && gate.isOpen)
        // Open again: a second opening call resumes nobody twice, and a caller passes in opening 1.
        gate.set(open: true)
        #expect(await gate.waitUntilOpen() == 1)
        // The three that parked and nobody else: a caller that finds the gate open tells no observer.
        #expect(told.withLock { $0 } == 3)
        #expect(gate.revoke(passedAt: 1) == true)
        try #require(!gate.isOpen)
        let fourth = Task { await gate.waitUntilOpen() }
        await waits.arrived(4)
        #expect(gate.waiting == 1 && told.withLock { $0 } == 4)
        gate.set(open: true)
        try #require(gate.waiting == 0)
        #expect(await fourth.value == 2)
    }

    @Test func `E-LIFE-5 a keeper leaving resumes each waiter once and nobody parks again`() async throws {
        let gate = UploadGate()
        let waits = Gate()
        gate.observeWaits { waits.arrive() }
        gate.set(open: false)
        try #require(!gate.isOpen)
        let waiters = (0..<2).map { _ in Task { await gate.waitUntilOpen() } }
        await waits.arrived(2)
        #expect(gate.waiting == 2)
        gate.leave(forGood: false)
        try #require(gate.waiting == 0 && gate.isOpen)
        for waiter in waiters {
            #expect(await waiter.value == 1)
        }
        #expect(!gate.isKept && gate.revoke(passedAt: 1) == false)
        // A keeper again, and gone for good with one caller parked.
        gate.set(open: false)
        try #require(!gate.isOpen && gate.isKept)
        let third = Task { await gate.waitUntilOpen() }
        await waits.arrived(3)
        gate.leave(forGood: true)
        try #require(gate.waiting == 0 && gate.isOpen)
        #expect(await third.value == 2)
        // For good: a close and a loss leave it open, the loss is not repeated, and a caller passes at once.
        gate.set(open: false)
        #expect(gate.revoke(passedAt: 2) == false)
        gate.leave(forGood: true)
        try #require(gate.isOpen && !gate.isKept)
        #expect(await gate.waitUntilOpen() == 2)
        #expect(gate.waiting == 0)
    }

    @Test func `E-LIFE-5 control a gate that stays open parks nobody`() async throws {
        let gate = UploadGate(staysOpen: true)
        gate.set(open: false)
        // Kept, so a loss is repeated; it closes nothing.
        #expect(gate.revoke(passedAt: 0) == true)
        try #require(gate.isOpen)
        #expect(await gate.waitUntilOpen() == 0)
        #expect(gate.waiting == 0)
    }
}
