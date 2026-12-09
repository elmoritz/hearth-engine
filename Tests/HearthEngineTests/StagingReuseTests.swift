@testable import HearthEngine
import HearthHarness
import Testing

/// The rule for the upload staging buffer, without a device (E-MEM-5, HE-69): a buffer here is its number.
@Suite struct StagingReuseTests {
    typealias Reuse = StagingReuse<Int>

    /// An upload that found nothing to take: begun, with a buffer of its own made.
    static func started(_ reuse: inout Reuse) {
        reuse.begin()
        reuse.allocated()
    }

    @Test func `E-MEM-5 a buffer returned with no other upload in flight is dropped`() {
        var reuse = Reuse()
        #expect(reuse.idleBytes == 0 && reuse.inFlight == 0 && reuse.allocations == 0)
        reuse.begin()
        #expect(reuse.inFlight == 1)
        #expect(reuse.take(length: 64) == nil)
        reuse.allocated()
        #expect(reuse.allocations == 1)
        reuse.end(returning: (buffer: 1, length: 64))
        #expect(reuse.idle == nil && reuse.idleBytes == 0)
        #expect(reuse.inFlight == 0 && reuse.allocations == 1)
        // The next upload finds nothing and makes its own: one buffer per load when loads do not overlap.
        reuse.begin()
        #expect(reuse.take(length: 64) == nil)
    }

    @Test func `E-MEM-5 a buffer returned beside an upload in flight is kept and taken by the next`() {
        var reuse = Reuse()
        Self.started(&reuse)
        Self.started(&reuse)
        #expect(reuse.inFlight == 2 && reuse.allocations == 2)
        reuse.end(returning: (buffer: 2, length: 64))
        #expect(reuse.inFlight == 1)
        #expect(reuse.idle?.buffer == 2 && reuse.idle?.length == 64 && reuse.idleBytes == 64)
        reuse.begin()
        #expect(reuse.take(length: 64) == 2)
        // Taken, not made: the slot is empty and the count of buffers made stands.
        #expect(reuse.idle == nil && reuse.idleBytes == 0 && reuse.allocations == 2 && reuse.inFlight == 2)
    }

    @Test func `E-MEM-5 the last upload to end drops the buffer kept before it`() {
        var reuse = Reuse()
        Self.started(&reuse)
        Self.started(&reuse)
        reuse.end(returning: (buffer: 1, length: 64))
        #expect(reuse.idleBytes == 64)
        reuse.end(returning: (buffer: 2, length: 128))
        #expect(reuse.idle == nil && reuse.idleBytes == 0 && reuse.inFlight == 0)
    }

    @Test func `E-MEM-5 an upload that ends without a buffer is counted out`() {
        var reuse = Reuse()
        Self.started(&reuse)
        Self.started(&reuse)
        reuse.begin()
        reuse.end(returning: (buffer: 1, length: 64))
        #expect(reuse.inFlight == 2 && reuse.idleBytes == 64)
        // Beside another in flight, a failed upload changes the count and nothing else.
        reuse.end(returning: nil)
        #expect(reuse.inFlight == 1 && reuse.idle?.buffer == 1 && reuse.idleBytes == 64)
        // As the last to end, it leaves nothing idle either.
        reuse.begin()
        reuse.end(returning: (buffer: 2, length: 32))
        #expect(reuse.inFlight == 1 && reuse.idle?.buffer == 1)
        reuse.end(returning: nil)
        #expect(reuse.inFlight == 0 && reuse.idle == nil && reuse.idleBytes == 0)
    }

    @Test func `E-MEM-5 take at the exact length, one byte more and with nothing idle`() {
        var reuse = Reuse()
        #expect(reuse.take(length: 0) == nil && reuse.take(length: 1) == nil)
        Self.started(&reuse)
        Self.started(&reuse)
        reuse.end(returning: (buffer: 7, length: 64))
        // One byte more than it holds: not taken, and it stays idle.
        #expect(reuse.take(length: 65) == nil)
        #expect(reuse.idle?.buffer == 7 && reuse.idleBytes == 64)
        // Exactly what it holds: taken.
        #expect(reuse.take(length: 64) == 7)
        #expect(reuse.idle == nil && reuse.take(length: 64) == nil)
        // Less than it holds: taken.
        reuse.begin()
        reuse.end(returning: (buffer: 7, length: 64))
        #expect(reuse.take(length: 1) == 7 && reuse.idle == nil)
    }

    @Test func `E-MEM-5 the larger of two returned buffers is the one kept`() {
        var reuse = Reuse()
        for _ in 0..<5 {
            Self.started(&reuse)
        }
        reuse.end(returning: (buffer: 1, length: 64))
        // A smaller one and an equal one do not replace it.
        reuse.end(returning: (buffer: 2, length: 63))
        #expect(reuse.idle?.buffer == 1 && reuse.idleBytes == 64)
        reuse.end(returning: (buffer: 3, length: 64))
        #expect(reuse.idle?.buffer == 1 && reuse.idleBytes == 64)
        // A larger one does, by one byte.
        reuse.end(returning: (buffer: 4, length: 65))
        #expect(reuse.idle?.buffer == 4 && reuse.idleBytes == 65)
        #expect(reuse.inFlight == 1 && reuse.allocations == 5)
    }

    @Test func `E-MEM-5 a purge empties the slot whatever is in flight`() {
        var reuse = Reuse()
        reuse.purge()
        #expect(reuse.idle == nil && reuse.inFlight == 0 && reuse.allocations == 0)
        Self.started(&reuse)
        Self.started(&reuse)
        Self.started(&reuse)
        reuse.end(returning: (buffer: 1, length: 64))
        #expect(reuse.idleBytes == 64)
        reuse.purge()
        #expect(reuse.idle == nil && reuse.idleBytes == 0)
        // The uploads in flight are untouched, and the next buffer returned beside one is kept again.
        #expect(reuse.inFlight == 2 && reuse.allocations == 3)
        reuse.end(returning: (buffer: 2, length: 32))
        #expect(reuse.idle?.buffer == 2 && reuse.idleBytes == 32 && reuse.inFlight == 1)
    }

    @Test func `E-MEM-5 control kept unconditionally the buffer outlives the last upload`() {
        var reuse = Reuse(keepsWhenIdle: true)
        Self.started(&reuse)
        reuse.end(returning: (buffer: 1, length: 64))
        // The rule before HE-69: nothing in flight, and the buffer is still held.
        #expect(reuse.inFlight == 0 && reuse.idle?.buffer == 1 && reuse.idleBytes == 64)
        // Only a larger one replaces it, and only a purge drops it.
        Self.started(&reuse)
        reuse.end(returning: (buffer: 2, length: 16))
        #expect(reuse.idle?.buffer == 1)
        reuse.begin()
        reuse.end(returning: nil)
        #expect(reuse.idleBytes == 64)
        reuse.purge()
        #expect(reuse.idle == nil)
    }

    @Test func `E-MEM-5 property no buffer is idle when no upload is in flight`() {
        var generator = SplitMix64(seed: 0x4845_0069)
        for _ in 0..<1000 {
            var reuse = Reuse()
            // The model, written out: the uploads in flight with the buffer each holds, the idle buffer, the
            // buffers made.
            var uploads = [(buffer: Int, length: Int)?]()
            var idle: (buffer: Int, length: Int)?
            var made = 0
            for _ in 0..<Int.random(in: 1...40, using: &generator) {
                switch Int.random(in: 0..<8, using: &generator) {
                case 0..<3:
                    reuse.begin()
                    let length = Int.random(in: 1...8, using: &generator)
                    if Int.random(in: 0..<6, using: &generator) == 0 {
                        // Fails before it has a buffer.
                        uploads.append(nil)
                    } else if let taken = reuse.take(length: length) {
                        #expect(idle?.buffer == taken && (idle?.length ?? 0) >= length)
                        uploads.append(idle)
                        idle = nil
                    } else {
                        #expect((idle?.length ?? 0) < length)
                        reuse.allocated()
                        made += 1
                        uploads.append((buffer: made, length: length))
                    }
                case 3..<7:
                    guard !uploads.isEmpty else { continue }
                    let held = uploads.remove(at: Int.random(in: 0..<uploads.count, using: &generator))
                    reuse.end(returning: held)
                    if uploads.isEmpty {
                        idle = nil
                    } else if let held, held.length > (idle?.length ?? 0) {
                        idle = held
                    }
                default:
                    reuse.purge()
                    idle = nil
                }
                #expect(reuse.inFlight == uploads.count && reuse.allocations == made)
                #expect(reuse.idle?.buffer == idle?.buffer && reuse.idleBytes == (idle?.length ?? 0))
                #expect(reuse.inFlight > 0 || reuse.idleBytes == 0)
            }
        }
    }
}
