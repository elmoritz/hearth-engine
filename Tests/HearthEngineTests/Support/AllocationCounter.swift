import Foundation

/// Counts the Swift heap objects one thread allocates while a closure runs: arrays, boxes, closure contexts,
/// class instances and native string storage, everything that goes through the runtime's `swift_allocObject`.
///
/// The runtime exports the hook Instruments uses: a pointer to the allocation function, honoured while a flag is
/// set. Both are found by name, so a runtime without them gives `nil` and never a wrong number. The hook keeps no
/// shared state: the thread being measured carries its count in a thread-specific value, and every other thread
/// passes straight through.
enum AllocationCounter {
    typealias Allocate = @convention(c) (UnsafeRawPointer?, Int, Int) -> UnsafeMutableRawPointer?

    private static let lock = NSLock()
    // Written once, before any use, and then only read: the pointers are the runtime's own globals.
    nonisolated(unsafe) private static let everything = UnsafeMutableRawPointer(bitPattern: -2)  // RTLD_DEFAULT
    nonisolated(unsafe) private static let slot = dlsym(everything, "_swift_allocObject")?.assumingMemoryBound(to: Allocate?.self)
    nonisolated(unsafe) private static let swizzling = dlsym(everything, "_swift_enableSwizzlingOfAllocationAndRefCountingFunctions_forInstrumentsOnly")?
        .assumingMemoryBound(to: UInt8.self)
    /// The runtime's own function, read once before any hook is installed.
    private static let original: Allocate? = slot?.pointee
    private static let key: pthread_key_t = {
        var key = pthread_key_t()
        pthread_key_create(&key, nil)
        return key
    }()

    private static let counting: Allocate = { metadata, size, mask in
        // The thread-specific value is the count plus one; a thread that is not measured has none.
        if let value = pthread_getspecific(AllocationCounter.key) {
            pthread_setspecific(AllocationCounter.key, value + 1)
        }
        return AllocationCounter.original?(metadata, size, mask)
    }

    /// The objects the calling thread allocates inside `body`, or `nil` where the runtime has no hook.
    static func count(_ body: () throws -> Void) rethrows -> Int? {
        guard let slot, let original, let start = UnsafeMutableRawPointer(bitPattern: 1) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        _ = key
        let enabled = swizzling?.pointee
        pthread_setspecific(key, start)
        slot.pointee = counting
        swizzling?.pointee = 1
        defer {
            swizzling?.pointee = enabled ?? 0
            slot.pointee = original
            pthread_setspecific(key, nil)
        }
        try body()
        return pthread_getspecific(key).map { Int(bitPattern: $0) - 1 }
    }
}
