#if os(macOS)
import Foundation
import Metal
import QuartzCore
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// E-BENCH-10 (HE-182): the points the real on-screen frame path passes, and the Mac's profile of its phases on the
/// pinned trace.
@MainActor
@Suite struct FramePhaseGPUTests {
    /// What a hook was told, in order.
    @MainActor
    final class Told {
        var phases: [FramePhase] = []
    }

    static func listen(_ submitter: MetalFrameSubmitter) -> Told {
        let told = Told()
        submitter.onPhase = { told.phases.append($0) }
        return told
    }

    @Test(.requiresGPU) func `E-BENCH-10 the Metal submitter passes the six phases in order once per frame`() async throws {
        let device = try LoopGPUTests.device()
        let (layer, surface) = try LoopGPUTests.surface()
        layer.drawableSize = CGSize(width: 64, height: 64)
        let warmup = try await MetalBackend.warm(device: device, restrictions: .none)
        let submitter = try MetalFrameSubmitter(backend: MetalBackend(device: device, warmup: warmup), options: RenderOptions())
        let told = Self.listen(submitter)
        // Keyed sprites with boxes: the sort runs, through the submitter's cache.
        let frame = FrameDescription(sprites: BoxSortLoopTests.cycle(ids: [1, 2, 3]), projection: try CorpusProjection.diamond48x28.grid())
        _ = try submitter.submit(frame, to: try #require(surface.nextDrawable()), presentAfter: nil)
        #expect(told.phases == FramePhase.allCases)
        #expect(submitter.sortCycles == [SortCycle(band: 0, ids: [1, 2, 3])])
        _ = try submitter.submit(frame, to: try #require(surface.nextDrawable()), presentAfter: nil)
        #expect(told.phases == FramePhase.allCases + FramePhase.allCases)
    }

    @Test(.requiresGPU) func `E-BENCH-10 a frame of no draws passes all six`() async throws {
        let rig = try await RingGPUTests.Rig()
        let told = Self.listen(rig.submitter)
        let texture = try rig.texture()
        _ = try rig.submitter.submit(FrameDescription(clearColor: .black, quads: []), into: texture) { _, _ in }
        #expect(told.phases == FramePhase.allCases)
    }

    @Test(.requiresGPU) func `E-BENCH-10 a refused frame passes the phases before its refusal only`() async throws {
        let rig = try await RingGPUTests.Rig()
        let told = Self.listen(rig.submitter)
        let texture = try rig.texture()
        func phases(of frame: FrameDescription, finish: (MTLCommandBuffer, SubmissionID) throws(EngineError) -> Void = { _, _ in }) -> [FramePhase] {
            told.phases = []
            _ = try? rig.submitter.submit(frame, into: texture, finish: finish)
            return told.phases
        }
        // Refused in the plan's checks, before the sort: none.
        let quad = FrameDescription(clearColor: .black, quads: [Quad(x: .nan, y: 0, width: 4, height: 4, color: .red)])
        #expect(phases(of: quad).isEmpty)
        #expect(throws: EngineError.invalidQuad(index: 0)) { try rig.submitter.submit(quad, into: texture) { _, _ in } }
        // A sprite refused after the sort: the two around it.
        var sprite = OrderTests.sprite(1, BoxSortTests.key(0, 1))
        sprite.rect = PixelRect(x: .nan, y: 0, width: 4, height: 4)
        #expect(phases(of: FrameDescription(sprites: [sprite])) == [.sortBegins, .sorted])
        // A sort that refuses (two sprites of one key): the first only.
        let twice = [OrderTests.sprite(1, BoxSortTests.key(0, 1)), OrderTests.sprite(2, BoxSortTests.key(0, 1))]
        #expect(phases(of: FrameDescription(sprites: twice)) == [.sortBegins])
        // A `finish` that throws: everything but the commit.
        let drawn = RingGPUTests.frame(0, quads: 3)
        let unfinished = phases(of: drawn) { _, _ throws(EngineError) in throw .gpuFailure("finish") }
        #expect(unfinished == Array(FramePhase.allCases.dropLast()))
        // Every slot held: refused before the plan, none.
        let gate = try rig.hold()
        var ids: [SubmissionID] = []
        for index in 0..<FrameLoop.maximumInFlight {
            ids.append(try rig.submit(index, quads: 2))
        }
        #expect(phases(of: drawn).isEmpty)
        #expect(throws: EngineError.framesInFlight(limit: FrameLoop.maximumInFlight)) {
            try rig.submitter.submit(drawn, into: texture) { _, _ in }
        }
        gate.commit()
        await rig.wait(for: ids)
    }

    @Test(.requiresGPU) func `E-BENCH-10 a submitter without a hook draws what it drew`() async throws {
        // With a hook and without one, each frame is its analytic image, exactly.
        let rig = try await RingGPUTests.Rig()
        let bare = try rig.submit(0, quads: 7)
        let told = Self.listen(rig.submitter)
        let hooked = try rig.submit(1, quads: 7)
        await rig.wait(for: [bare, hooked])
        #expect(told.phases == FramePhase.allCases)
        #expect(try rig.drewItsOwn(bare) && rig.drewItsOwn(hooked))
    }

    // MARK: PERF

    /// Completions of a submitter, waited for one frame at a time.
    @MainActor
    final class Completions {
        private var done: Set<SubmissionID> = []
        private var waiting: (id: SubmissionID, continuation: CheckedContinuation<Void, Never>)?

        init(_ submitter: MetalFrameSubmitter) {
            submitter.onCompletion = { [weak self] id, _ in self?.completed(id) }
        }

        private func completed(_ id: SubmissionID) {
            done.insert(id)
            if let waiting, waiting.id == id {
                self.waiting = nil
                waiting.continuation.resume()
            }
        }

        func wait(for id: SubmissionID) async {
            if done.contains(id) { return }
            await withCheckedContinuation { waiting = (id, $0) }
        }
    }

    @Test(.requiresGPU) func `E-BENCH-10 Perf the frame path of the pinned trace by phase`() async throws {
        let device = try LoopGPUTests.device()
        let warmup = try await MetalBackend.warm(device: device, restrictions: .none, targetFormats: [MetalFrameSubmitter.drawableFormat])
        let submitter = try MetalFrameSubmitter(backend: MetalBackend(device: device, warmup: warmup), options: RenderOptions())
        let completions = Completions(submitter)
        let pinned = try PlaybackFixture.pinned()
        for sheet in pinned.sheets {
            _ = try await submitter.textures.load(sheet.texture, from: .bytes(sheet.container))
        }
        // The floor iPad's view: 1080 x 810 points at 2x. Every converted frame, at its whole tick, fitted to it.
        let view = PlaybackView(width: 1080, height: 810, pixelsPerPoint: 2)
        let playback = pinned.playback
        let frames = playback.frames.indices.map { playback.frame(at: Double($0) / Double(playback.ticksPerSecond), view: view) }
        let target = RenderTarget(width: 2160, height: 1620, format: MetalFrameSubmitter.drawableFormat)
        let texture = try submitter.backend.door.make(TexturePolicy.target(target), label: "phase profile")
        // Per frame and phase the least of five passes, the frames in order through the one submitter and its
        // sort cache, as on screen; each frame's completion waited for after its submit, outside what is timed.
        var least = [[Double]](repeating: [Double](repeating: .infinity, count: CPUPhase.allCases.count), count: frames.count)
        var leastTotal = [Double](repeating: .infinity, count: frames.count)
        var marks: [UInt64] = []
        marks.reserveCapacity(FramePhase.allCases.count)
        // lint:allow time-probe - a least per frame and phase of the 90, the frames through one submitter: not one number
        let clock = ContinuousClock()  // lint:allow clock - a PERF time probe: printed for the perf step, never asserted
        let origin = clock.now
        func reading() -> UInt64 {
            let (seconds, attoseconds) = (clock.now - origin).components
            return UInt64(seconds) * 1_000_000_000 + UInt64(attoseconds / 1_000_000_000)
        }
        submitter.onPhase = { _ in marks.append(reading()) }
        var broken = 0
        for _ in 0..<5 {
            for (index, frame) in frames.enumerated() {
                marks.removeAll(keepingCapacity: true)
                let start = reading()
                let id = try submitter.submit(frame, into: texture) { _, _ in }
                let end = reading()
                await completions.wait(for: id)
                guard let phases = DeviceRun.breakdown(start: start, marks: marks, end: end) else { continue }
                broken += 1
                for phase in phases.indices {
                    least[index][phase] = min(least[index][phase], phases[phase])
                }
                leastTotal[index] = min(leastTotal[index], phases.reduce(0, +))
            }
        }
        #expect(broken == 5 * frames.count)
        let total = try #require(SampleSummary(leastTotal))
        print("PERF frame.peak_trace_cpu_p50 \(total.p50) ms time")
        print("PERF frame.peak_trace_cpu_p99 \(total.p99) ms time")
        // The phases are for the log and judged by no step: tens of microseconds each would flake against the perf
        // step's tolerance. The perf step keeps no test output, so they are also written to a file per build.
        var profile = ["frame.peak_trace_cpu total p50 \(total.p50) ms p99 \(total.p99) ms"]
        for (position, phase) in CPUPhase.allCases.enumerated() {
            let summary = try #require(SampleSummary(least.map { $0[position] }))
            profile.append("frame.peak_trace_cpu \(phase.rawValue) p50 \(summary.p50) ms p99 \(summary.p99) ms")
        }
        for line in profile { print("profile \(line)") }
        #if DEBUG
        let build = "debug"
        #else
        let build = "release"
        #endif
        let folder = Repo.root.appendingPathComponent(".build/profile")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data((profile.joined(separator: "\n") + "\n").utf8).write(to: folder.appendingPathComponent("frame-phases-\(build).txt"))
    }
}
#endif
