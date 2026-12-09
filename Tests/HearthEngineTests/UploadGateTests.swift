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
        rule.revoke(passedAt: 0)
        #expect(rule.isOpen && rule.opening == 0)
        #expect(rule.set(open: true) == false)
        #expect(rule.isOpen && rule.opening == 0)
    }

    @Test func `E-LIFE-6 the rule revokes only the opening the upload passed`() {
        var rule = Rule()
        // A loss in the opening the gate is in closes it.
        rule.revoke(passedAt: 0)
        #expect(!rule.isOpen && rule.opening == 0)
        // Closed already: a second loss of that opening changes nothing.
        rule.revoke(passedAt: 0)
        #expect(!rule.isOpen && rule.opening == 0)
        #expect(rule.set(open: true) == true)
        // The host came back: a loss reported from before the return, and one stamped with an opening that has
        // not happened, close nothing.
        rule.revoke(passedAt: 0)
        #expect(rule.isOpen && rule.opening == 1)
        rule.revoke(passedAt: 2)
        #expect(rule.isOpen && rule.opening == 1)
        rule.revoke(passedAt: 1)
        #expect(!rule.isOpen && rule.opening == 1)
        // A revocation costs no opening: the next one is the second.
        #expect(rule.set(open: true) == true)
        #expect(rule.opening == 2)
    }

    @Test func `E-LIFE-5 property the rule against a model over 1000 seeded sequences`() {
        var generator = SplitMix64(seed: 0x4845_0071)
        for _ in 0..<1000 {
            var rule = Rule()
            // The model, written out: every state the gate has been in. It is open when the last one is, and it
            // has opened as often as an open state follows a closed one.
            var states = [true]
            func openings() -> Int { zip(states, states.dropFirst()).filter { !$0 && $1 }.count }
            for _ in 0..<Int.random(in: 1...40, using: &generator) {
                let before = rule.opening
                switch Int.random(in: 0..<6, using: &generator) {
                case 0..<2:
                    let opened = rule.set(open: true)
                    #expect(opened == (states.last == false))
                    states.append(true)
                case 2..<4:
                    #expect(rule.set(open: false) == false)
                    states.append(false)
                default:
                    // Stamped with an opening from the past, the present or one ahead.
                    let stamp = Int.random(in: max(0, before - 1)...(before + 1), using: &generator)
                    rule.revoke(passedAt: stamp)
                    if stamp == openings() {
                        states.append(false)
                    }
                }
                #expect(rule.isOpen == states.last && rule.opening == openings())
                #expect(rule.opening >= before)
            }
        }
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
        #expect(await gate.waitUntilOpen() == 0)
        #expect(gate.isOpen && gate.waiting == 0 && told.withLock { $0 } == 0)
        gate.set(open: false)
        try #require(!gate.isOpen)
        let waiters = (0..<3).map { _ in Task { await gate.waitUntilOpen() } }
        await waits.arrived(3)
        #expect(gate.waiting == 3)
        // Closing again and a stale revocation move nobody.
        gate.set(open: false)
        gate.revoke(passedAt: 5)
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
        gate.revoke(passedAt: 1)
        try #require(!gate.isOpen)
        let fourth = Task { await gate.waitUntilOpen() }
        await waits.arrived(4)
        #expect(gate.waiting == 1 && told.withLock { $0 } == 4)
        gate.set(open: true)
        try #require(gate.waiting == 0)
        #expect(await fourth.value == 2)
    }

    @Test func `E-LIFE-5 control a gate that stays open parks nobody`() async {
        let gate = UploadGate(staysOpen: true)
        gate.set(open: false)
        gate.revoke(passedAt: 0)
        #expect(gate.isOpen)
        #expect(await gate.waitUntilOpen() == 0)
        #expect(gate.waiting == 0)
    }
}
