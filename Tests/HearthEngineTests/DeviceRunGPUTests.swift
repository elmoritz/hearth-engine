#if os(macOS)
import Foundation
import Metal
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// E-BENCH-13 (HE-187): GPU time per frame, from the command buffer's `gpuStartTime` and `gpuEndTime`: the loop's
/// hook over the fakes and over a real submitter, the run over the fake loop with completions the test scripts, the
/// late frames' analysis, and the report.
@MainActor
@Suite struct DeviceRunGPUTests {
    static let tick = RunRig.tick

    /// The loop's completed frames, as `onCompleted` hands them.
    @MainActor
    final class Completions {
        var frames: [CompletedFrame] = []
    }

    // MARK: The engine's hook

    @Test func `E-BENCH-13 the loop hands each completed frame's GPU times with its engine time`() throws {
        let rig = LoopRig()
        let completions = Completions()
        rig.loop.onCompleted = { completions.frames.append($0) }
        rig.loop.interacting = true
        rig.link.fire(interval: Self.tick)
        rig.link.fire(interval: Self.tick)
        let first = SubmissionID(value: 0)
        let second = SubmissionID(value: 1)
        #expect(rig.submitter.lastID == second)
        // Metal completes them in the other order: each is handed with the engine time its frame was built for.
        rig.submitter.complete(second, gpu: (5, 5.25))
        rig.submitter.complete(first, gpu: (4, 4.5))
        #expect(completions.frames == [
            CompletedFrame(time: EngineTime(seconds: Self.tick), gpuStartTime: 5, gpuEndTime: 5.25),
            CompletedFrame(time: EngineTime(seconds: 0), gpuStartTime: 4, gpuEndTime: 4.5),
        ])
    }

    @Test func `E-BENCH-13 a failed completion, a frame not in flight and no hook give nothing`() throws {
        let rig = LoopRig()
        let completions = Completions()
        rig.loop.onCompleted = { completions.frames.append($0) }
        rig.loop.interacting = true
        rig.link.fire(interval: Self.tick)
        rig.link.fire(interval: Self.tick)
        // A failed buffer: the submitter hands no times, and the loop hands nothing.
        rig.submitter.complete(SubmissionID(value: 0), .failed(.other(code: 7)))
        #expect(completions.frames.isEmpty)
        // Times for an id never submitted, and for one completed before: ignored.
        rig.submitter.onGPUTimes?(SubmissionID(value: 99), 1, 2)
        rig.submitter.onGPUTimes?(SubmissionID(value: 0), 1, 2)
        #expect(completions.frames.isEmpty)
        rig.submitter.complete(SubmissionID(value: 1), gpu: (3, 4))
        rig.submitter.onGPUTimes?(SubmissionID(value: 1), 3, 4)
        #expect(completions.frames.count == 1)
        // Without the hook the loop completes as before: its frames in flight are released and it draws on.
        rig.loop.onCompleted = nil
        for _ in 0..<3 {
            rig.link.fire(interval: Self.tick)
            rig.submitter.completeAll()
        }
        rig.link.fire(interval: Self.tick)
        #expect(rig.frames == 6)
        rig.submitter.complete(try #require(rig.submitter.lastID), gpu: (9, 10))
        #expect(completions.frames.count == 1)
    }

    @Test func `E-BENCH-13 the times are handed before the completion`() throws {
        let rig = LoopRig()
        let completions = Completions()
        var order: [String] = []
        rig.loop.onCompleted = { frame in
            completions.frames.append(frame)
            order.append("gpu")
        }
        let inner = rig.submitter.onCompletion
        rig.submitter.onCompletion = { id, outcome in
            order.append("completion")
            inner?(id, outcome)
        }
        rig.loop.interacting = true
        rig.link.fire(interval: Self.tick)
        rig.link.fire(interval: Self.tick)
        // Times as Metal gave them, 0 and an end below the start included: the run judges them, the loop does not.
        rig.submitter.complete(SubmissionID(value: 0), gpu: (0, 0))
        rig.submitter.complete(SubmissionID(value: 1), gpu: (3, 2))
        #expect(order == ["gpu", "completion", "gpu", "completion"])
        #expect(completions.frames.map(\.gpuStartTime) == [0, 3] && completions.frames.map(\.gpuEndTime) == [0, 2])
    }

    @Test(.requiresGPU) func `E-BENCH-13 a real submitter reports its command buffer's GPU times`() async throws {
        let rig = try await RingGPUTests.Rig()
        var order: [String] = []
        var times: [(SubmissionID, Double, Double)] = []
        rig.submitter.onGPUTimes = { id, start, end in
            order.append("gpu")
            times.append((id, start, end))
        }
        let inner = rig.submitter.onCompletion
        rig.submitter.onCompletion = { id, outcome in
            order.append("completion")
            inner?(id, outcome)
        }
        let id = try rig.submit(0, quads: 4)
        await rig.wait(for: [id])
        #expect(try rig.drewItsOwn(id))
        #expect(order == ["gpu", "completion"])
        let reported = try #require(times.first)
        #expect(times.count == 1 && reported.0 == id)
        #expect(reported.1 > 0 && reported.2 >= reported.1)
        // A usable reading, as the run takes it.
        #expect(DeviceRun.gpuTime(start: reported.1, end: reported.2) != nil)
    }

    @Test(.requiresGPU) func `E-BENCH-13 a real submitter hands no GPU times for a failed command buffer`() async throws {
        let rig = try await RingGPUTests.Rig()
        let id = try rig.submit(0, quads: 4)
        await rig.wait(for: [id])
        var times: [(SubmissionID, Double, Double)] = []
        var completions: [(SubmissionID, CommandBufferOutcome)] = []
        rig.submitter.onGPUTimes = { id, start, end in times.append((id, start, end)) }
        rig.submitter.onCompletion = { id, outcome in completions.append((id, outcome)) }
        // The submitter's own end of a buffer, with each failure Metal can give: the completion is told, no times.
        let failures: [CommandBufferOutcome] = [.failed(.notPermitted), .failed(.accessRevoked), .failed(.other(code: 7))]
        for failure in failures {
            rig.submitter.finished(id, failure, gpu: (1, 2))
        }
        #expect(times.isEmpty)
        #expect(completions.map(\.0) == [id, id, id] && completions.map(\.1) == failures)
        #expect(rig.submitter.slots.inFlight == 0)
        // Control: the same end, completed, hands the times first.
        rig.submitter.finished(id, .completed, gpu: (1, 2))
        #expect(times.count == 1 && times.first?.0 == id && times.first?.1 == 1 && times.first?.2 == 2)
        #expect(completions.count == 4 && completions.last?.1 == .completed)
    }

    // MARK: The run

    /// One frame a tick after the one before, its command buffer completed with `gpu` (none: completed without
    /// times), and not presented.
    static func fire(_ rig: RunRig, gpu: (start: Double, end: Double)?) throws {
        rig.link.fire(interval: tick)
        rig.submitter.complete(try #require(rig.submitter.lastID), gpu: gpu)
    }

    /// Frame k's times: the GPU starts 1/512 s after its target and runs k/1024 s, all exact in a `Double`.
    static func times(_ k: Int) -> (start: Double, end: Double) {
        let start = 100 + Double(k) * tick + 1.0 / 512
        return (start, start + Double(k) / 1024)
    }

    @Test func `E-BENCH-13 the run records GPU time per measured frame and on its glass frame`() throws {
        let rig = try RunRig()
        // Two frames of warm-up, completed with times: no sample.
        try Self.fire(rig, gpu: Self.times(0))
        try Self.fire(rig, gpu: Self.times(1))
        DeviceRunTests.present(rig, 0, at: 50)
        DeviceRunTests.present(rig, 1, at: 50 + Self.tick)
        #expect(rig.run.measurements.gpu.isEmpty)
        // Three measured frames, each completed and then on the glass.
        for k in 2...4 {
            try Self.fire(rig, gpu: Self.times(k))
            DeviceRunTests.present(rig, k, at: 50 + Double(k) * Self.tick)
        }
        let run = rig.run.measurements
        #expect(run.gpu == [1.953125, 2.9296875, 3.90625])
        #expect(run.glassFrames.map(\.gpu) == [1.953125, 2.9296875, 3.90625])
        // gpuEndTime less engine time: 100 s, 1/512 s and the GPU time.
        #expect(run.glassFrames.map(\.gpuEnd) == [100_003.90625, 100_004.8828125, 100_005.859375])
        // The rest of the glass frame is HE-183's.
        #expect(run.glassFrames.map(\.lag) == [50_000, 50_000, 50_000])
        #expect(run.glassFrames.map(\.interval) == run.presentedIntervals)
    }

    @Test func `E-BENCH-13 completion after the presentation reaches the same glass frame`() throws {
        /// Two frames of warm-up and three measured; `completeFirst` completes each before its presentation.
        func run(completeFirst: Bool) throws -> RunMeasurements {
            let rig = try RunRig()
            for k in 0...4 {
                rig.link.fire(interval: Self.tick)
                let id = try #require(rig.submitter.lastID)
                if completeFirst {
                    rig.submitter.complete(id, gpu: Self.times(k))
                }
                DeviceRunTests.present(rig, k, at: 50 + Double(k) * Self.tick)
                if !completeFirst {
                    rig.submitter.complete(id, gpu: Self.times(k))
                }
            }
            return rig.run.measurements
        }
        let before = try run(completeFirst: true)
        let after = try run(completeFirst: false)
        #expect(after.glassFrames == before.glassFrames)
        #expect(after.gpu == before.gpu && after.gpu.count == 3)
        #expect(after.glassFrames.allSatisfy { $0.gpu != nil && $0.gpuEnd != nil })
        // A completion after the presentation of a frame later than the last 16 on the glass reaches none.
        let late = try RunRig(warmup: 0, display: 40 * Self.tick)
        for k in 0..<20 {
            late.link.fire(interval: Self.tick)
            if k > 0 { late.submitter.complete(SubmissionID(value: k - 1)) }
            DeviceRunTests.present(late, k, at: 50 + Double(k) * Self.tick)
        }
        late.submitter.complete(SubmissionID(value: 19))
        // Frame 1's glass frame is the first; 18 newer ones came after it.
        late.run.completed(CompletedFrame(time: EngineTime(seconds: Self.tick), gpuStartTime: 1, gpuEndTime: 2))
        #expect(late.run.measurements.gpu == [1000])
        #expect(late.run.measurements.glassFrames.allSatisfy { $0.gpu == nil })
        // Frame 18's is among the last 16.
        late.run.completed(CompletedFrame(time: EngineTime(seconds: 18 * Self.tick), gpuStartTime: 1, gpuEndTime: 1.5))
        #expect(late.run.measurements.glassFrames.map(\.gpu).compactMap { $0 } == [500])
        #expect(late.run.measurements.glassFrames[17].gpu == 500)
    }

    @Test func `E-BENCH-13 unusable times, warm-up frames and frames after the end give no sample`() throws {
        // Before the first frame: nothing.
        let fresh = try RunRig()
        fresh.run.completed(CompletedFrame(time: .zero, gpuStartTime: 1, gpuEndTime: 2))
        #expect(fresh.run.measurements.gpu.isEmpty)
        // Each unusable reading on a measured frame gives no sample and leaves the glass frame without GPU values.
        let rig = try RunRig(warmup: Self.tick, display: 10 * Self.tick)
        try Self.fire(rig, gpu: (1, 2))
        DeviceRunTests.present(rig, 0, at: 50)
        let unusable: [(Double, Double)] = [(0, 1), (2, 1), (.nan, 1), (1, .nan), (1, .infinity), (-.infinity, 1)]
        for (index, gpu) in unusable.enumerated() {
            try Self.fire(rig, gpu: gpu)
            DeviceRunTests.present(rig, index + 1, at: 50 + Double(index + 1) * Self.tick)
        }
        #expect(rig.run.measurements.gpu.isEmpty)
        #expect(rig.run.measurements.glassFrames.count == 6)
        #expect(rig.run.measurements.glassFrames.allSatisfy { $0.gpu == nil && $0.gpuEnd == nil })
        // The edges of a usable one: an end at its start is 0 ms; a start just above 0 is a start.
        #expect(DeviceRun.gpuTime(start: 3, end: 3) == 0)
        #expect(DeviceRun.gpuTime(start: Double.leastNonzeroMagnitude, end: 1) == 1000)
        #expect(DeviceRun.gpuTime(start: 3, end: 3.0.nextDown) == nil)
        // A dropped frame's sample is kept and reaches no glass frame.
        try Self.fire(rig, gpu: (1, 1.25))
        DeviceRunTests.present(rig, 7, at: 0)
        #expect(rig.run.measurements.gpu == [250])
        #expect(rig.run.measurements.glassFrames.count == 6)
        // The frame that ends the run, and any after, give none.
        for _ in 0..<4 { try Self.fire(rig, gpu: (1, 1.5)) }
        #expect(rig.run.measurements.finished)
        #expect(rig.run.measurements.gpu == [250, 500, 500, 500])
        rig.run.completed(CompletedFrame(time: EngineTime(seconds: 12 * Self.tick), gpuStartTime: 1, gpuEndTime: 1.5))
        #expect(rig.run.measurements.gpu.count == 4)
        // `stop()` takes the hook back, and `attach` set it.
        #expect(rig.loop.onCompleted != nil)
        rig.run.stop()
        #expect(rig.loop.onCompleted == nil)
    }

    // MARK: The analysis

    static func glass(
        _ interval: Double = 16.5, lag: Double = 3, cpu: Double? = 1, gpu: Double? = nil, gpuEnd: Double? = nil
    ) -> GlassFrame {
        GlassFrame(at: 0, interval: interval, lag: lag, tick: 16.5, cpu: cpu, dropsBefore: 0, gpu: gpu, gpuEnd: gpuEnd)
    }

    /// The same frames without GPU values: what HE-183 analysed.
    static func stripped(_ glass: [GlassFrame]) -> [GlassFrame] {
        glass.map { GlassFrame(at: $0.at, interval: $0.interval, lag: $0.lag, tick: $0.tick, cpu: $0.cpu, dropsBefore: $0.dropsBefore) }
    }

    @Test func `E-BENCH-13 the late frames carry their GPU time and GPU end`() throws {
        let onTime = (0..<3).map { _ in Self.glass(gpu: 10, gpuEnd: 5) }
        let slowGPU = Self.glass(40, lag: 36, gpu: 2, gpuEnd: 38)
        let waited = Self.glass(40, lag: 36, gpu: 1, gpuEnd: 5)
        let none = Self.glass(40, lag: 36, gpu: nil, gpuEnd: nil)
        let late = try #require(LateFrames(onTime + [slowGPU, waited, none]))
        // The late frames' GPU times alone, the on-time frames' 10 ms left out, and the one without left out.
        #expect(late.gpu == SampleSummary([2, 1]))
        // The median GPU end of the glass frames that have one, [5, 5, 5, 38, 5], is 5.
        #expect(late.listed.map(\.gpuEnd) == [33, 0, nil])
        #expect(late.listed.map(\.lag) == [33, 33, 33])
        #expect(late.listed[0] == LateFrames.Late(frame: slowGPU, cause: .lateToGlass, lag: 33, gpuEnd: 33))
        // One glass frame with a GPU end: its own median.
        #expect(try #require(LateFrames([Self.glass(40, gpu: 1, gpuEnd: 7)])).listed.map(\.gpuEnd) == [0])
    }

    @Test func `E-BENCH-13 a GPU value missing or not finite is no refusal`() throws {
        let glass = [
            Self.glass(gpu: .nan, gpuEnd: .infinity), Self.glass(gpu: 1, gpuEnd: 4),
            Self.glass(40, lag: 36, gpu: .infinity, gpuEnd: .nan), Self.glass(40, lag: 20, gpu: nil, gpuEnd: -.infinity),
            Self.glass(40, lag: 3, gpu: -.infinity, gpuEnd: 6),
        ]
        let late = try #require(LateFrames(glass))
        let plain = try #require(LateFrames(Self.stripped(glass)))
        // What HE-183 decides is unchanged.
        #expect(late.causes == plain.causes && late.lag == plain.lag && late.cpu == plain.cpu)
        #expect(late.listed.map(\.lag) == plain.listed.map(\.lag))
        // No late frame has a finite GPU time; the median GPU end is that of the finite ones, [4, 6]: 4.
        #expect(late.gpu == nil)
        #expect(late.listed.map(\.gpuEnd) == [nil, nil, 2])
        // GPU ends too far apart for a Double: less the median, one is not finite, and it is nil.
        let far = try #require(LateFrames([Self.glass(40, gpuEnd: 1e308), Self.glass(40, gpuEnd: -1e308)]))
        #expect(far.listed.map(\.gpuEnd) == [nil, 0])
        #expect(LateFrames.relative(nil, to: 1) == nil && LateFrames.relative(1, to: nil) == nil)
        // Without GPU values the analysis is HE-183's exactly.
        #expect(plain.gpu == nil && plain.listed.allSatisfy { $0.gpuEnd == nil })
    }

    @Test func `E-BENCH-13 a GPU stall and a display stall are told apart`() throws {
        // Control: the same late frame twice, a period above the median lag. Once the GPU finished it a period late
        // too; once the GPU finished it on time and the period went after the GPU.
        let onTime = (0..<5).map { _ in Self.glass(gpu: 2, gpuEnd: 8) }
        let gpuStall = try #require(LateFrames(onTime + [Self.glass(33.5, lag: 3 + 16.5, gpu: 2, gpuEnd: 8 + 16.5)]))
        let displayStall = try #require(LateFrames(onTime + [Self.glass(33.5, lag: 3 + 16.5, gpu: 2, gpuEnd: 8)]))
        // On the glass and by HE-183 the two are the same late frame.
        #expect(gpuStall.causes == [.lateToGlass] && displayStall.causes == [.lateToGlass])
        #expect(gpuStall.listed.map(\.lag) == displayStall.listed.map(\.lag))
        #expect(gpuStall.gpu == displayStall.gpu)
        // The GPU end tells them apart.
        #expect(gpuStall.listed.map(\.gpuEnd) == [16.5])
        #expect(displayStall.listed.map(\.gpuEnd) == [0])
    }

    @Test func `E-BENCH-13 the GPU values change nothing HE-183 decides`() throws {
        var generator = SplitMix64(seed: 187)
        let special: [Double?] = [nil, .nan, .infinity, -.infinity, 0]
        func value(_ range: ClosedRange<Double>) -> Double? {
            Int.random(in: 0..<4, using: &generator) == 0
                ? special.randomElement(using: &generator) ?? nil : Double.random(in: range, using: &generator)
        }
        for seed in 0..<1000 {
            let count = Int.random(in: 1...60, using: &generator)
            let glass = (0..<count).map { index in
                GlassFrame(
                    at: Double(index) * 16.7, interval: Bool.random(using: &generator) ? 40 : 16.6,
                    lag: Double.random(in: 0...40, using: &generator), tick: Double.random(in: 10...50, using: &generator),
                    cpu: Double.random(in: 0...5, using: &generator), dropsBefore: Int.random(in: 0...6, using: &generator) / 5,
                    gpu: value(0...8), gpuEnd: value(-1e6...1e6))
            }
            let late = try #require(LateFrames(glass), "seed \(seed)")
            let plain = try #require(LateFrames(Self.stripped(glass)), "seed \(seed)")
            #expect(late.causes == plain.causes && late.lag == plain.lag && late.cpu == plain.cpu, "seed \(seed)")
            #expect(late.listed.map(\.frame.at) == plain.listed.map(\.frame.at), "seed \(seed)")
            #expect(late.listed.map(\.lag) == plain.listed.map(\.lag), "seed \(seed)")
            #expect((late.gpu?.count ?? 0) <= late.frames, "seed \(seed)")
            #expect(late.listed.allSatisfy { $0.gpuEnd?.isFinite ?? true }, "seed \(seed)")
            #expect(late.listed.allSatisfy { $0.gpuEnd == nil || $0.frame.gpuEnd?.isFinite == true }, "seed \(seed)")
        }
    }

    // MARK: The report

    static func report(gpu: [Double], glass: [GlassFrame]) -> DeviceRunReport {
        var run = DeviceRunReportTests.finished()
        run.gpu = gpu
        run.glassFrames = glass
        return DeviceRunReport(device: DeviceRunReportTests.floor, scene: DeviceRunReportTests.scene, measurements: run)
    }

    static let reported: [GlassFrame] = [
        glass(gpu: 1, gpuEnd: 4), glass(gpu: 1, gpuEnd: 4), glass(gpu: 1, gpuEnd: 4),
        GlassFrame(at: 100, interval: 33.5, lag: 19.5, tick: 16.75, cpu: 1.5, dropsBefore: 0, gpu: 2.5, gpuEnd: 20.5),
        GlassFrame(at: 200.5, interval: 33, lag: 3, tick: nil, cpu: nil, dropsBefore: 2),
    ]

    static func display(_ report: DeviceRunReport) throws -> SceneMembers {
        try SceneValue(json: SceneJSON.parse([UInt8](report.encoded())), path: "").members().value("display").members()
    }

    @Test func `E-BENCH-13 the report writes GPU time per frame and on each listed late frame`() throws {
        let report = Self.report(gpu: [1.5, 0.5, 2.5, 1], glass: Self.reported)
        let display = try Self.display(report)
        #expect(try display.value("gpuMs").json == DeviceRunReportTests.summary(count: 4, max: "2.5", p50: "1", p99: "2.5"))
        let late = try display.value("lateFrames").members()
        #expect(try late.value("gpuMs").json == DeviceRunReportTests.summary(count: 1, max: "2.5", p50: "2.5", p99: "2.5"))
        let listed = try late.value("listed").elements()
        #expect(listed.count == 2)
        // The median GPU end, of [4, 4, 4, 20.5], is 4.
        #expect(try listed[0].members().value("gpuMs").json == .number("2.5"))
        #expect(try listed[0].members().value("gpuEndMs").json == .number("16.5"))
        #expect(try listed[1].members().value("gpuMs").isNull && listed[1].members().value("gpuEndMs").isNull)
        // Canonical: the same run, the same bytes; the checks are those of the run without it.
        #expect(Self.report(gpu: [1.5, 0.5, 2.5, 1], glass: Self.reported).encoded() == report.encoded())
        #expect(report.checks == DeviceRunReport(
            device: DeviceRunReportTests.floor, scene: DeviceRunReportTests.scene, measurements: DeviceRunReportTests.finished()).checks)
        // A GPU time not finite on a listed frame is written null.
        let odd = Self.report(gpu: [1], glass: [Self.glass(), Self.glass(40, gpu: .infinity, gpuEnd: .nan)])
        let oddListed = try Self.display(odd).value("lateFrames").members().value("listed").elements()
        #expect(try oddListed[0].members().value("gpuMs").isNull && oddListed[0].members().value("gpuEndMs").isNull)
        // The schema names every key it adds and the ticket.
        let schema = try Repo.read("docs/schema/device-run.md")
        for key in ["gpuMs", "gpuEndMs"] {
            #expect(schema.contains("`\(key)`"), "\(key)")
        }
        #expect(schema.contains("HE-187"))
    }

    @Test func `E-BENCH-13 a run without GPU samples writes null and no GPU line`() throws {
        for run in [RunMeasurements(), DeviceRunReportTests.finished()] {
            let report = DeviceRunReport(device: DeviceRunReportTests.floor, scene: DeviceRunReportTests.scene, measurements: run)
            #expect(try Self.display(report).value("gpuMs").isNull)
            #expect(report.lines.count == 12)
            #expect(!report.lines.contains { $0.hasPrefix("GPU") })
        }
        // Glass frames without GPU values: the late frames' keys are null, and no GPU line.
        let report = Self.report(gpu: [], glass: Self.stripped(Self.reported))
        let late = try Self.display(report).value("lateFrames").members()
        #expect(try late.value("gpuMs").isNull)
        for listed in try late.value("listed").elements() {
            #expect(try listed.members().value("gpuMs").isNull && listed.members().value("gpuEndMs").isNull)
        }
        #expect(report.lines.count == 13)
        #expect(!report.lines.contains { $0.hasPrefix("GPU") })
    }

    @Test func `E-BENCH-13 the lines say the GPU time`() {
        let lines = Self.report(gpu: [1.5, 0.5, 2.5, 1], glass: Self.reported).lines
        #expect(lines.count == 14)
        #expect(lines.last == "GPU per frame, 4 frames: p50 1, p99 2.5, max 2.5 ms; of the late p50 2.5, p99 2.5 ms")
        // No late frame with a GPU time: its summary is not known.
        let alone = Self.report(gpu: [0.75], glass: []).lines
        #expect(alone.count == 13)
        #expect(alone.last == "GPU per frame, 1 frames: p50 0.75, p99 0.75, max 0.75 ms; of the late p50 -, p99 - ms")
    }
}
#endif
