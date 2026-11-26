import os

/// A Metal object shared across threads.
///
/// Metal documents devices, command queues and resources as safe to use from any thread, but the SDK does not
/// mark their protocols `Sendable`. This is the engine's one crossing for them (lint `concurrency` flags any
/// other): the object is set once and never replaced, and what is done with a resource is ordered by command
/// buffer completion, not by this lock (a page is published only after its upload completed, E-TEX-6).
struct MetalHandle<Object>: Sendable {
    private let lock: OSAllocatedUnfairLock<Object>

    init(_ object: Object) {
        lock = OSAllocatedUnfairLock(uncheckedState: object)  // lint:allow concurrency - Metal objects are thread-safe; see the type's comment
    }

    var object: Object {
        lock.withLockUnchecked { $0 }  // lint:allow concurrency - Metal objects are thread-safe; see the type's comment
    }
}
