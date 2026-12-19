import Foundation
import HearthEngine
import Metal
import QuartzCore

/// One measured run of a playback on a frame loop (E-BENCH-3; D25 consequence 4): the loop's `FrameSource`, which
/// records what the loop did while it drew, and the sort pass before it. What #13's suite grows from: another
/// scene is another source behind the same measurements, checks and report.
///
/// The run reads no clock (invariant 1). Frame intervals are differences of the frames' engine times, which
/// the loop takes from the display link's targets; presented intervals are differences of the times the display
/// reports each frame reached the glass (`presentedTime`, HE-162); GPU times are those Metal reports for each frame's
/// command buffer (`gpuStartTime`, `gpuEndTime`, HE-187). CPU and sort time need a stopwatch, and the
/// host injects it: it measures, and nothing it returns reaches a frame.
@MainActor
public final class DeviceRun: FrameSource {
    /// Nanoseconds on a clock that only goes forward, read by the host.
    public typealias Stopwatch = @MainActor () -> UInt64

    public struct Configuration: Sendable, Hashable {
        /// Seconds of frames drawn and not measured, from the first frame. Not finite or negative reads 0.
        public var warmupSeconds: Double
        /// Seconds measured after the warm-up. Not finite or negative reads 0.
        public var displaySeconds: Double
        /// Frames of the playback the sort pass times, at `DeviceBudgets.framesPerSecond`. Negative reads 0.
        public var sortFrames: Int

        public init(warmupSeconds: Double = 2, displaySeconds: Double = 60, sortFrames: Int = 600) {
            self.warmupSeconds = warmupSeconds
            self.displaySeconds = displaySeconds
            self.sortFrames = sortFrames
        }

        /// A duration as the run reads it.
        static func seconds(_ value: Double) -> Double {
            value.isFinite && value > 0 ? value : 0
        }
    }

    public let playback: PeakWavePlayback
    public let configuration: Configuration
    /// What the run has measured so far; complete once `finished`.
    public private(set) var measurements = RunMeasurements()
    /// Called once, when the run reaches its duration, after the measurements are complete.
    public var onFinished: (() -> Void)?
    /// The loop the run is attached to, until `stop()`.
    public private(set) var loop: FrameLoop?

    private let stopwatch: Stopwatch
    /// The view's size in points, once the host has said it.
    private var size: (width: Double, height: Double)?
    /// The engine time of the first frame and of the one before this.
    private var first: Double?
    private var previous: Double?
    /// The stopwatch at the end of a measured frame's description, until that frame is presented.
    private var described: UInt64?
    /// The stopwatch at each `FramePhase` the described frame passed, in order; `marksInOrder` false once a mark
    /// came that was not the next one (HE-182).
    private var marks: [UInt64] = []
    private var marksInOrder = true
    /// The `presentedTime` of the frame last reported on the glass.
    private var lastPresented: Double?
    /// Measured frames described and not yet reported by the display, oldest first, at most `awaitedMost` (HE-183).
    private var awaited: [Awaited] = []
    /// Measured frames the display reported never presented since the frame last on the glass.
    private var dropsSinceGlass = 0
    /// Warm-up frames described so far: the next one's paced sort sorts `sortFrame(warmupFrames)` (HE-186).
    private var warmupFrames = 0

    /// A measured frame until the display reports it: its engine time, its target interval to the frame before,
    /// once presented its CPU sample, and once its command buffer completed its GPU time and GPU end (HE-187).
    private struct Awaited {
        var time: Double
        var tick: Double?
        var cpu: Double?
        var gpu: Double?
        var gpuEnd: Double?
    }

    /// The most frames awaited: the loop waits for at most 2 x 3 + 1 reports (`FrameLoop.maximumInFlight`), so an
    /// older frame is one the display will not report.
    static let awaitedMost = 16

    /// The measured frames the run still awaits a report for (HE-183), for the tests.
    var framesAwaited: Int { awaited.count }

    public init(playback: PeakWavePlayback, configuration: Configuration = Configuration(), stopwatch: @escaping Stopwatch) {
        self.playback = playback
        self.configuration = configuration
        self.stopwatch = stopwatch
        marks.reserveCapacity(FramePhase.allCases.count)
        awaited.reserveCapacity(Self.awaitedMost)
    }

    /// The wave walks on every frame with nobody touching: `.moving` until the run has finished, so D3's policy
    /// runs the display at its interaction rate (HE-152), and `.still` after, so the loop pauses. The run never
    /// writes the host's `interacting`.
    public var motion: ContentMotion { measurements.finished ? .still : .moving }

    /// The playback's frame at the time since the run's first frame, fitted to the view the host laid out.
    /// A warm-up frame times the sort pass's frame of its place once (`pace`, HE-186). After the warm-up each frame
    /// is counted, its interval to the frame before recorded and the stopwatch started; a measured frame that was
    /// never presented before the next one was refused. The first frame at or past warm-up plus duration ends the
    /// run and is not measured.
    public func frame(for context: FrameContext) -> FrameDescription {
        let now = context.time.seconds
        let start = first ?? now
        first = start
        let elapsed = now - start
        let view = size.map { PlaybackView(width: $0.width, height: $0.height, pixelsPerPoint: context.pixelsPerPoint) }
        let frame = playback.frame(at: elapsed, view: view)
        guard !measurements.finished else { return frame }
        if described != nil {
            measurements.refusedFrames += 1
            described = nil
            // Refused, the frame is never reported: it is awaited no longer.
            _ = awaited.popLast()
        }
        let warmup = Configuration.seconds(configuration.warmupSeconds)
        if elapsed >= warmup + Configuration.seconds(configuration.displaySeconds) {
            finish()
        } else if elapsed >= warmup {
            measurements.frames += 1
            let tick = previous.map { (now - $0) * 1000 }
            if let tick {
                measurements.intervals.append(tick)
            }
            if awaited.count == Self.awaitedMost {
                awaited.removeFirst()
            }
            awaited.append(Awaited(time: now, tick: tick))
            // A refused frame's marks go with it: this frame's are its own.
            marks.removeAll(keepingCapacity: true)
            marksInOrder = true
            described = stopwatch()
        } else {
            pace()
        }
        previous = now
        return frame
    }

    /// The paced sort (HE-186, E-BENCH-12): warm-up frame k, below `sortFrames`, times `SpriteOrder.sortCost` of
    /// `sortFrame(k)` between two stopwatch readings, on the loop's thread and right before the loop plans its own
    /// frame, and keeps the milliseconds in `measurements.pacedSort`: the sort pass's frames sorted in the loop's
    /// rhythm. A reading below the one before gives no sample, and a frame the sort refuses none (the loop's frame is
    /// still handed back; the sort pass refuses such a playback before any loop exists). Nothing else of the warm-up
    /// reads the stopwatch, and no measured frame sorts: the measured window holds no work of the run's.
    private func pace() {
        let index = warmupFrames
        warmupFrames += 1
        guard index < configuration.sortFrames else { return }
        let frame = sortFrame(index)
        let start = stopwatch()
        guard (try? SpriteOrder.sortCost(of: frame)) != nil else { return }
        let end = stopwatch()
        if end >= start {
            measurements.pacedSort.append(Double(end - start) / 1_000_000)
        }
    }

    /// The frame the sort pass sorts at `index`: the playback's at `index` frames of `DeviceBudgets.framesPerSecond`.
    /// The paced sort takes its frames here too, so the two sort the same frames.
    func sortFrame(_ index: Int) -> FrameDescription {
        playback.frame(at: Double(index) / DeviceBudgets.framesPerSecond)
    }

    /// The loop handed a frame to the display: the CPU time of a measured frame ends here, and with every phase
    /// marked in order the frame is broken down (`breakdown`).
    func presented() {
        guard let start = described else { return }
        described = nil
        let end = stopwatch()
        if end >= start {
            let cpu = Double(end - start) / 1_000_000
            measurements.cpu.append(cpu)
            // The frame just described is the newest awaited.
            awaited[awaited.count - 1].cpu = cpu
        }
        if marksInOrder, let phases = Self.breakdown(start: start, marks: marks, end: end) {
            for (phase, milliseconds) in zip(CPUPhase.allCases, phases) {
                measurements.cpuPhases[phase, default: []].append(milliseconds)
            }
        }
        if let loop, Self.preferred(loop.contentRate) < Float(DeviceBudgets.framesPerSecond) {
            measurements.framesUnderRate += 1
        }
    }

    /// The frame path passed `phase` (HE-182): the stopwatch is read when a measured frame is described and this
    /// is the next phase, and not otherwise. A mark out of order leaves the frame without a breakdown.
    func passed(_ phase: FramePhase) {
        guard described != nil, marksInOrder else { return }
        guard phase.rawValue == marks.count else {
            marksInOrder = false
            return
        }
        marks.append(stopwatch())
    }

    /// The seven phases of a frame (`CPUPhase`, in order) in milliseconds: the differences of consecutive readings
    /// from `start` (the end of `frame(for:)`) through one mark per `FramePhase` to `end` (`onPresented`). `nil`
    /// unless there is one mark per phase and no reading is below the one before it. The differences in nanoseconds
    /// add up to `end - start` exactly, and so the phases to the frame's CPU sample within rounding.
    static func breakdown(start: UInt64, marks: [UInt64], end: UInt64) -> [Double]? {
        guard marks.count == FramePhase.allCases.count else { return nil }
        var phases = [Double]()
        phases.reserveCapacity(CPUPhase.allCases.count)
        var last = start
        for reading in marks + [end] {
            guard reading >= last else { return nil }
            phases.append(Double(reading - last) / 1_000_000)
            last = reading
        }
        return phases
    }

    /// The display reported a frame (HE-162, D-PACE-1). A frame built after the warm-up, by its engine time, is
    /// measured: on the glass, its interval to the frame last on the glass is recorded; never presented, it is
    /// counted and the next interval spans the gap. A warm-up frame's time is where the first interval starts.
    /// Nothing is recorded before the first frame or once the run has finished. A report that arrives out of order,
    /// with a `presentedTime` not after the latest on the glass, gives no interval and leaves the latest: the next
    /// interval is taken from it, so none is negative and the gap is spanned once.
    ///
    /// Each presented interval comes with its `GlassFrame` (HE-183): the frame is looked up among the awaited by its
    /// engine time for its target interval and CPU sample, and the drops since the frame last on the glass are
    /// counted on it. A report out of order keeps those drops for the next.
    func displayed(_ frame: DisplayedFrame) {
        guard !measurements.finished, let first else { return }
        let time = frame.time.seconds
        let measured = time - first >= Configuration.seconds(configuration.warmupSeconds)
        let entry = awaited.lastIndex { $0.time == time }.map { awaited.remove(at: $0) }
        guard frame.presented else {
            if measured {
                measurements.presentsDropped += 1
                dropsSinceGlass += 1
            }
            return
        }
        if let lastPresented {
            guard frame.presentedTime > lastPresented else { return }
            if measured {
                let interval = (frame.presentedTime - lastPresented) * 1000
                measurements.presentedIntervals.append(interval)
                measurements.glassFrames.append(GlassFrame(
                    at: (time - first) * 1000, interval: interval, lag: (frame.presentedTime - time) * 1000,
                    tick: entry?.tick, cpu: entry?.cpu, dropsBefore: dropsSinceGlass, gpu: entry?.gpu,
                    gpuEnd: entry?.gpuEnd))
            }
        }
        lastPresented = frame.presentedTime
        dropsSinceGlass = 0
    }

    /// A frame's command buffer completed (HE-187, E-BENCH-13). A frame built after the warm-up, by its engine time,
    /// whose times are finite with a start above 0 and an end not below it, gives a GPU sample, `gpuEndTime` less
    /// `gpuStartTime` in milliseconds, and its GPU end, `gpuEndTime` less its engine time; other times give none.
    /// Both go onto the frame awaited with that engine time or, when the display reported it first, onto its glass
    /// frame among the last `awaitedMost`: either order gives the same glass frame. Nothing is recorded before the
    /// first frame or once the run has finished.
    func completed(_ frame: CompletedFrame) {
        guard !measurements.finished, let first else { return }
        let time = frame.time.seconds
        guard time - first >= Configuration.seconds(configuration.warmupSeconds),
            let gpu = Self.gpuTime(start: frame.gpuStartTime, end: frame.gpuEndTime)
        else { return }
        let end = (frame.gpuEndTime - time) * 1000
        measurements.gpu.append(gpu)
        if let index = awaited.lastIndex(where: { $0.time == time }) {
            awaited[index].gpu = gpu
            awaited[index].gpuEnd = end
            return
        }
        let at = (time - first) * 1000
        let recent = measurements.glassFrames.indices.suffix(Self.awaitedMost)
        if let index = recent.last(where: { measurements.glassFrames[$0].at == at }) {
            measurements.glassFrames[index].gpu = gpu
            measurements.glassFrames[index].gpuEnd = end
        }
    }

    /// The GPU time of a command buffer in milliseconds, `nil` unless both times are finite, the start is above 0
    /// (Metal reports 0 for a buffer it has no times for) and the end is not below the start.
    static func gpuTime(start: Double, end: Double) -> Double? {
        guard start.isFinite, end.isFinite, start > 0, end >= start else { return nil }
        return (end - start) * 1000
    }

    /// The rate a content rate prefers, 0 when paused.
    static func preferred(_ rate: FrameRate) -> Float {
        switch rate {
        case .paused: 0
        case .running(let range, _): range.preferred
        }
    }

    private func finish() {
        measurements.finished = true
        measurements.textureBytes = loop?.textures.usage.bytes
        measurements.footprintBytes = Footprint.current()
        // `motion` is `.still` from here: the tick that called this applies the rate as it ends.
        onFinished?()
    }

    /// Times the engine's sprite sort alone, once per frame of the playback at `DeviceBudgets.framesPerSecond`,
    /// off the frame path, and keeps the largest pair-test count. A reading below the one before it gives no
    /// sample. Throws `engine` with the sort's error for a frame the sort refuses.
    public func sortPass() throws(DeviceRunFault) {
        var samples = [Double]()
        var pairTests = 0
        for index in 0..<Swift.max(configuration.sortFrames, 0) {
            let frame = sortFrame(index)
            let start = stopwatch()
            let cost: SortCost
            do {
                cost = try SpriteOrder.sortCost(of: frame)
            } catch {
                throw .engine(error)
            }
            let end = stopwatch()
            if end >= start {
                samples.append(Double(end - start) / 1_000_000)
            }
            pairTests = Swift.max(pairTests, cost.pairTests)
        }
        measurements.sort = samples
        measurements.sortPairTests = pairTests
    }

    /// Makes the run the one `loop` reports its presented frames and its frame path's phases to. The rate is the
    /// run's `motion`, which the loop reads as its source; `interacting` stays the host's.
    public func attach(to loop: FrameLoop) {
        self.loop = loop
        loop.onPresented = { [weak self] _ in self?.presented() }
        loop.onDisplayed = { [weak self] frame in self?.displayed(frame) }
        loop.onCompleted = { [weak self] frame in self?.completed(frame) }
        loop.onPhase = { [weak self] phase in self?.passed(phase) }
    }

    /// The host's view changed size or scale: the frames are fitted to it and the loop is told.
    public func layoutChanged(size: CGSize, scale: CGFloat) {
        self.size = (Double(size.width), Double(size.height))
        loop?.layoutChanged(size: size, scale: scale)
    }

    /// Ends the run's hold on its loop: the loop stops for good and is let go.
    public func stop() {
        loop?.onPresented = nil
        loop?.onDisplayed = nil
        loop?.onCompleted = nil
        loop?.onPhase = nil
        loop?.invalidate()
        loop = nil
    }

    /// The run's report for `device`.
    public func report(name: String, device: DeviceIdentity) -> DeviceRunReport {
        DeviceRunReport(
            device: device, scene: DeviceRunReport.Scene(name: name, playback: playback), measurements: measurements)
    }

    /// The whole run on a layer: the trace converted with placeholder sheets on the 2:1 diamond, a frame loop
    /// on `layer`, every sheet loaded into the loop's library, the sort pass, and the run attached. The host
    /// then forwards its layout (`layoutChanged`) and lifecycle (`loop?.lifecycle`) and waits for `onFinished`.
    ///
    /// Throws `noFrames` and `conversion` as the playback does, and `engine` for what the engine refuses:
    /// `noDevice` without a device, a sheet that does not load (the texture budget).
    public static func start(
        layer: CAMetalLayer, device: MTLDevice?, trace: MoverTrace, stopwatch: @escaping Stopwatch,
        configuration: Configuration = Configuration(), loop loopConfiguration: FrameLoopConfiguration = FrameLoopConfiguration()
    ) async throws(DeviceRunFault) -> DeviceRun {
        let (looks, sheets) = MoverLooks.sheets(for: trace)
        let projection: GridProjection
        do throws(EngineError) {
            projection = try CorpusProjection.diamond2to1.grid()
        } catch {
            throw .engine(error)  // cov:allow - the corpus's projection is a grid the engine takes
        }
        let scenes = MoverScenes(projection: projection, target: RenderTarget(width: 1, height: 1), looks: looks)
        let run = DeviceRun(
            playback: try PeakWavePlayback(trace: trace, scenes: scenes), configuration: configuration, stopwatch: stopwatch)
        // Before the loop exists: the sort pass needs none, and a run that fails here holds nothing to let go.
        try run.sortPass()
        do throws(EngineError) {
            let loop = try await FrameLoop(layer: layer, device: device, configuration: loopConfiguration, source: run)
            run.loop = loop
            for sheet in sheets {
                _ = try await loop.textures.load(sheet.texture, from: .bytes(sheet.container))
            }
            run.attach(to: loop)
        } catch {
            run.stop()
            throw .engine(error)
        }
        return run
    }
}
