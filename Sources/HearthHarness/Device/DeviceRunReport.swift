import Darwin
import Foundation
import HearthEngine

/// The device a run ran on, as far as its report needs it (E-BENCH-4).
public struct DeviceIdentity: Sendable, Hashable {
    /// The model identifiers of the floor device, the iPad (9th gen) of D2: Wi-Fi and cellular.
    public static let floorModels: Set<String> = ["iPad12,1", "iPad12,2"]

    /// The model identifier, `hw.machine`: `iPad12,1` on a device, the architecture on a Mac and in the
    /// Simulator, so neither is ever the floor.
    public let model: String
    /// The Metal device's name.
    public let gpu: String
    /// The system's version, as the system words it.
    public let system: String

    public init(model: String, gpu: String, system: String) {
        self.model = model
        self.gpu = gpu
        self.system = system
    }

    /// Whether this is the floor device: one of `floorModels`, exactly.
    public var isFloor: Bool { Self.floorModels.contains(model) }

    /// This process's device, with the name of the GPU it draws on.
    public static func current(gpu: String) -> DeviceIdentity {
        DeviceIdentity(model: machine(), gpu: gpu, system: ProcessInfo.processInfo.operatingSystemVersionString)
    }

    /// `hw.machine`, or the empty name when the kernel gives none.
    static func machine() -> String {
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        var bytes = [CChar](repeating: 0, count: Swift.max(size, 1))
        sysctlbyname("hw.machine", &bytes, &size, nil, 0)
        return String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

/// What a device run measured and how it compares with the budgets (E-BENCH-4): the value the runner shows and
/// the file it writes, `hearth.device-run` version 3 (`docs/schema/device-run.md`). Version 2 (HE-162) holds the
/// presented intervals D-PACE-1 is checked on; a version 1 report's D-PACE-1 check was on target intervals.
/// Version 3 (HE-177) holds D-HITCH-1 to them too, presented intervals over 1.5x target and presents dropped; a
/// version 2 report's D-HITCH-1 check judged no frame on the glass.
public struct DeviceRunReport: Sendable, Hashable {
    public static let format = "hearth.device-run"
    public static let version = 3

    /// What was played.
    public struct Scene: Sendable, Hashable {
        public let name: String
        public let frames: Int
        public let ticksPerSecond: Int
        /// The most movers one frame holds.
        public let fullestSortables: Int

        public init(name: String, frames: Int, ticksPerSecond: Int, fullestSortables: Int) {
            self.name = name
            self.frames = frames
            self.ticksPerSecond = ticksPerSecond
            self.fullestSortables = fullestSortables
        }

        /// The scene of a playback.
        public init(name: String, playback: PeakWavePlayback) {
            self.init(
                name: name, frames: playback.frames.count, ticksPerSecond: playback.ticksPerSecond,
                fullestSortables: playback.frames.map(\.sprites.count).max() ?? 0)
        }
    }

    public let device: DeviceIdentity
    public let scene: Scene
    public let measurements: RunMeasurements

    public init(device: DeviceIdentity, scene: Scene, measurements: RunMeasurements) {
        self.device = device
        self.scene = scene
        self.measurements = measurements
    }

    /// Whether the report is the measurement the device rows ask for: a run that reached its duration, on the
    /// floor device. A run anywhere else is a rehearsal, whatever its numbers.
    public var evidence: Bool { device.isFloor && measurements.finished }

    /// The run's numbers against the budgets.
    public var checks: [BudgetCheck] { DeviceBudgets.checks(for: measurements) }

    /// The report as its file: canonical JSON in the scene file's spelling, so one run is one sequence of bytes.
    public func encoded() -> Data {
        func summary(_ samples: [Double]) -> SceneJSON { Self.json(SampleSummary(samples)) }
        let json = SceneJSON.object([
            "format": .string(Self.format),
            "version": .int(Self.version),
            "evidence": .bool(evidence),
            "device": .object([
                "floor": .bool(device.isFloor), "gpu": .string(device.gpu), "model": .string(device.model),
                "system": .string(device.system),
            ]),
            "scene": .object([
                "frames": .int(scene.frames), "fullestSortables": .int(scene.fullestSortables), "name": .string(scene.name),
                "ticksPerSecond": .int(scene.ticksPerSecond),
            ]),
            "display": .object([
                "cpuMs": summary(measurements.cpu),
                "cpuPhases": Self.phases(CPUBreakdown(measurements.cpuPhases)),
                "finished": .bool(measurements.finished),
                "frames": .int(measurements.frames),
                "framesRefused": .int(measurements.refusedFrames),
                "framesUnderRate": .int(measurements.framesUnderRate),
                "gpuMs": summary(measurements.gpu),
                "lateFrames": Self.late(LateFrames(measurements.glassFrames)),
                "presentedIntervalMs": summary(measurements.presentedIntervals),
                "presentsDropped": .int(measurements.presentsDropped),
                "targetIntervalMs": .double(DeviceBudgets.targetInterval),
                "tickIntervalMs": summary(measurements.intervals),
            ]),
            "sort": .object([
                "paced": Self.paced(measurements), "pairTestsMax": .int(measurements.sortPairTests),
                "timeMs": summary(measurements.sort),
            ]),
            "memory": .object([
                "footprintBytes": measurements.footprintBytes.map { .number(String($0)) } ?? .null,
                "textureBytes": measurements.textureBytes.map { .int($0) } ?? .null,
            ]),
            "checks": .array(checks.map { check in
                .object([
                    "id": .string(check.id), "limit": .double(check.limit), "measure": .string(check.measure),
                    "source": .string(check.source), "unit": .string(check.unit),
                    "value": check.value.map { .double($0) } ?? .null, "verdict": .string(check.verdict.rawValue),
                ])
            }),
        ])
        return Data(json.written())
    }

    /// A summary as the file writes it: `count`, `max`, `p50`, `p99`, or `null` for none.
    static func json(_ summary: SampleSummary?) -> SceneJSON {
        guard let summary else { return .null }
        return .object([
            "count": .int(summary.count), "max": .double(summary.maximum), "p50": .double(summary.p50),
            "p99": .double(summary.p99),
        ])
    }

    /// The paced sort and the sort pass on the same frames (HE-186): the summary of `pacedSort` and of the pass's
    /// first samples, as many as there are paced ones; `nil` without a paced sample.
    static func pacedSummaries(_ run: RunMeasurements) -> (paced: SampleSummary?, pass: SampleSummary?)? {
        guard !run.pacedSort.isEmpty else { return nil }
        return (SampleSummary(run.pacedSort), SampleSummary(Array(run.sort.prefix(run.pacedSort.count))))
    }

    /// `sort.paced` (HE-186, E-BENCH-12): `null` without a paced sample; else `timeMs`, the paced samples' summary,
    /// and `passTimeMs`, the sort pass's on the same frames, each a summary or `null`.
    static func paced(_ run: RunMeasurements) -> SceneJSON {
        guard case let (paced, pass)? = pacedSummaries(run) else { return .null }
        return .object(["passTimeMs": json(pass), "timeMs": json(paced)])
    }

    /// `display.cpuPhases` (HE-182): `null` without a breakdown; else `frames`, `ms` (a summary per phase, by its
    /// name) and `slowest` (`frames` and `meanMs` per phase, or `null` when a total is not finite).
    static func phases(_ breakdown: CPUBreakdown?) -> SceneJSON {
        guard let breakdown else { return .null }
        var ms = [String: SceneJSON]()
        var means = [String: SceneJSON]()
        for phase in CPUPhase.allCases {
            ms[phase.rawValue] = json(breakdown.summaries[phase])
            means[phase.rawValue] = breakdown.slowestMeans[phase].map { .double($0) } ?? .null
        }
        return .object([
            "frames": .int(breakdown.frames),
            "ms": .object(ms),
            "slowest": breakdown.slowestFrames.map { .object(["frames": .int($0), "meanMs": .object(means)]) } ?? .null,
        ])
    }

    /// `display.lateFrames` (HE-183): `null` without an analysis; else `frames`, `causes` (every cause by its name),
    /// `lagMs`, `cpuMs` and `gpuMs` (summaries, `cpuMs` and `gpuMs` `null` without one) and `listed`, one object per
    /// listed late frame: `atMs`, `cause`, `cpuMs`, `gpuEndMs` (less the median, HE-187), `gpuMs` (HE-187), `lagMs`
    /// (less the median), `presentedMs`, `tickMs`, a value missing or not finite `null` (`LateFrames` has refused
    /// the others not finite).
    static func late(_ late: LateFrames?) -> SceneJSON {
        guard let late else { return .null }
        func finite(_ value: Double?) -> SceneJSON {
            guard let value, value.isFinite else { return .null }
            return .double(value)
        }
        var causes = [String: SceneJSON]()
        for cause in LateFrames.Cause.allCases {
            causes[cause.rawValue] = .int(late.count(cause))
        }
        return .object([
            "causes": .object(causes),
            "cpuMs": json(late.cpu),
            "frames": .int(late.frames),
            "gpuMs": json(late.gpu),
            "lagMs": json(late.lag),
            "listed": .array(late.listed.map { listed in
                .object([
                    "atMs": .double(listed.frame.at), "cause": .string(listed.cause.rawValue),
                    "cpuMs": finite(listed.frame.cpu), "gpuEndMs": finite(listed.gpuEnd), "gpuMs": finite(listed.frame.gpu),
                    "lagMs": .double(listed.lag),
                    "presentedMs": .double(listed.frame.interval), "tickMs": finite(listed.frame.tick),
                ])
            }),
        ])
    }

    /// The line before a report on the console (E-BENCH-5, HE-158).
    public static let consoleBegin = "HEARTH-DEVICE-RUN-BEGIN"
    /// What stands before every line of the report on the console, so that the lines are found in a log whatever
    /// the log puts in front of each, and lines of other processes between them are skipped.
    public static let consoleTag = "HEARTH-DEVICE-RUN| "
    /// The line after a report on the console; also the accessibility identifier of the runner's status once the
    /// run has ended, which is what the UI test waits for.
    public static let consoleEnd = "HEARTH-DEVICE-RUN-END"

    /// The report as the console carries it: `consoleBegin`, every line of `encoded()` behind `consoleTag`, and
    /// `consoleEnd`. `scripts/device-run extract` gives `encoded()` back from a log that holds them.
    public var consoleLines: [String] {
        let text = String(decoding: encoded(), as: UTF8.self)
        let body = text.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map { Self.consoleTag + $0 }
        return [Self.consoleBegin] + body + [Self.consoleEnd]
    }

    /// The report as one line (E-BENCH-8, HE-176): `consoleBegin`, a space, the base64 of `encoded()`, a space and
    /// `consoleEnd`. The runner's status carries it as its accessibility value once the run has ended, and the UI
    /// test's carrier test fails with it, so it comes back in TestingBot's JUnit report, where
    /// `scripts/device-run` decodes it; a line survives a failure message where the console lines would not.
    public var carrierMessage: String {
        "\(Self.consoleBegin) \(encoded().base64EncodedString()) \(Self.consoleEnd)"
    }

    /// The report for a person, a line per fact: what ran where, whether it is evidence, and every check.
    public var lines: [String] {
        var lines = [
            "\(scene.name): \(scene.frames) frames, \(scene.fullestSortables) movers at the fullest",
            "\(device.model), \(device.gpu), \(device.system)",
            evidence
                ? "evidence: a finished run on the floor device"
                : "not evidence: \(device.isFloor ? "the run did not finish" : "not the floor device")",
        ]
        for check in checks {
            let value = check.value.map { Self.text($0) } ?? "-"
            lines.append(
                "\(check.id) \(check.measure): \(value) \(check.unit), limit \(Self.text(check.limit)) (\(check.source)): \(check.verdict.rawValue)")
        }
        // The breakdown, when the run has one (HE-182): a line per phase, in order.
        if let breakdown = CPUBreakdown(measurements.cpuPhases) {
            func text(_ value: Double?) -> String { value.map { Self.text($0) } ?? "-" }
            for phase in CPUPhase.allCases {
                let summary = breakdown.summaries[phase]
                lines.append(
                    "CPU \(phase.rawValue), \(breakdown.frames) frames: p50 \(text(summary?.p50)), p99 \(text(summary?.p99)), "
                        + "max \(text(summary?.maximum)) ms; mean \(text(breakdown.slowestMeans[phase])) ms in the "
                        + "\(breakdown.slowestFrames.map { String($0) } ?? "-") slowest")
            }
        }
        // The late frames' causes, when the run has an analysis (HE-183).
        if let late = LateFrames(measurements.glassFrames) {
            func text(_ value: Double?) -> String { value.map { Self.text($0) } ?? "-" }
            lines.append(
                "late frames on the glass: \(late.frames) (dropped \(late.count(.dropped)), link skipped "
                    + "\(late.count(.linkSkipped)), late to the glass \(late.count(.lateToGlass)), unattributed "
                    + "\(late.count(.unattributed))); lag above the "
                    + "median p99 \(text(late.lag.p99)), max \(text(late.lag.maximum)) ms; CPU of the late p50 "
                    + "\(text(late.cpu?.p50)), p99 \(text(late.cpu?.p99)) ms")
        }
        // The paced sort beside the sort pass on the same frames, when the run has one (HE-186).
        if case let (paced, pass)? = Self.pacedSummaries(measurements) {
            func text(_ value: Double?) -> String { value.map { Self.text($0) } ?? "-" }
            lines.append(
                "sort paced in the warm-up, \(measurements.pacedSort.count) frames: p50 \(text(paced?.p50)), p99 "
                    + "\(text(paced?.p99)), max \(text(paced?.maximum)) ms; the sort pass on them: p50 "
                    + "\(text(pass?.p50)), p99 \(text(pass?.p99)), max \(text(pass?.maximum)) ms")
        }
        // The GPU time per frame, when the run has samples (HE-187), and that of the late frames.
        if let gpu = SampleSummary(measurements.gpu) {
            func text(_ value: Double?) -> String { value.map { Self.text($0) } ?? "-" }
            let late = LateFrames(measurements.glassFrames)?.gpu
            lines.append(
                "GPU per frame, \(gpu.count) frames: p50 \(text(gpu.p50)), p99 \(text(gpu.p99)), max "
                    + "\(text(gpu.maximum)) ms; of the late p50 \(text(late?.p50)), p99 \(text(late?.p99)) ms")
        }
        return lines
    }

    /// A number as the scene file spells it.
    static func text(_ value: Double) -> String {
        let text = value.description
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }
}
