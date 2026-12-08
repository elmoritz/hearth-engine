import Dispatch

/// The system's memory warnings, observed through a dispatch memory-pressure source on the main queue
/// (`research/performance-and-power.md` 3). One mechanism on iOS and macOS: UIKit's memory warning is raised from
/// the same pressure events, and the engine imports no UIKit. It reads no clock (invariant 1).
@MainActor
final class MemoryWarnings {
    /// Told the purge level of each warning.
    var onWarning: ((PurgeLevel) -> Void)?

    private var source: (any DispatchSourceMemoryPressure)?

    /// Whether the system source is installed: never without one, and with one until `invalidate()`.
    var isObserving: Bool { source != nil }

    /// With `observingSystem` the system's pressure events are delivered, which is what the public loop makes.
    /// Without, no source exists and only `deliver` reaches `onWarning`: the adapter of a test that feeds its
    /// own events, which a pressure event of the machine it runs on must not join (E-MEM-4). There is no
    /// default, so every caller says which it makes.
    init(observingSystem: Bool) {
        guard observingSystem else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            // cov:allow - fires only under real memory pressure, which a test cannot raise
            MainActor.assumeIsolated { if let source { self?.deliver(source.data) } }
        }
        source.activate()
        self.source = source
    }

    /// How much a pressure event releases: critical everything, a warning what a frame has named and the last
    /// frame did not (`PurgeLevel.unused`). A return to normal releases nothing.
    nonisolated static func level(for event: DispatchSource.MemoryPressureEvent) -> PurgeLevel? {
        if event.contains(.critical) {
            return .all
        }
        return event.contains(.warning) ? .unused : nil
    }

    /// One pressure event, from the source or a test.
    func deliver(_ event: DispatchSource.MemoryPressureEvent) {
        guard let level = MemoryWarnings.level(for: event) else { return }
        onWarning?(level)
    }

    isolated deinit {
        invalidate()
    }

    /// Cancels the source, when there is one, and drops the handler for good.
    func invalidate() {
        source?.cancel()
        source = nil
        onWarning = nil
    }
}
