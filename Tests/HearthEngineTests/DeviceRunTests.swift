#if os(macOS)
import Foundation
import Metal
import QuartzCore
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// The stopwatch a test injects: the readings it was told to give, in order, then one more millisecond per
/// reading. No clock.
@MainActor
final class FakeStopwatch {
    var script: [UInt64] = []
    var readings = 0
    private var last: UInt64 = 0

    func read() -> UInt64 {
        readings += 1
        last = script.isEmpty ? last + 1_000_000 : script.removeFirst()
        return last
    }
}

/// A device run on a loop over the fakes, laid out at 100 x 50 points at scale 2 and fired by hand at 64 Hz, so
/// every time and every interval is exact in a `Double`.
@MainActor
struct RunRig {
    static let tick = 1.0 / 64

    let link = FakeLink()
    let layer = FakeLayer()
    let submitter = FakeSubmitter()
    let watch = FakeStopwatch()
    let run: DeviceRun
    let loop: FrameLoop

    /// Two ticks of warm-up and four measured unless told otherwise.
    init(warmup: Double = 2 * tick, display: Double = 4 * tick, sortFrames: Int = 0, playback: PeakWavePlayback? = nil) throws {
        let watch = self.watch
        run = DeviceRun(
            playback: try playback ?? PlaybackFixture.playback(),
            configuration: DeviceRun.Configuration(warmupSeconds: warmup, displaySeconds: display, sortFrames: sortFrames),
            stopwatch: { watch.read() })
        loop = FrameLoop(
            link: link, layer: layer, submitter: submitter, source: run, configuration: FrameLoopConfiguration(idiom: .mac),
            info: nil, events: { _ in })
        run.attach(to: loop)
        run.layoutChanged(size: CGSize(width: 100, height: 50), scale: 2)
    }

    /// One frame `ticks` ticks after the one before, drawn and completed.
    func fire(_ ticks: Double = 1) {
        link.fire(interval: ticks * Self.tick)
        submitter.completeAll()
    }
}

/// E-BENCH-3: the run as a frame source, its sort pass and its start.
@MainActor
@Suite struct DeviceRunTests {
    @Test func `E-BENCH-3 a loop fired by hand records intervals and CPU samples after the warm-up`() throws {
        let rig = try RunRig()
        var finished = 0
        rig.run.onFinished = { finished += 1 }
        // Two frames of warm-up: drawn, not measured, the stopwatch not read.
        rig.fire()
        rig.fire()
        #expect(rig.submitter.submitted.count == 2)
        #expect(rig.run.measurements == RunMeasurements())
        #expect(rig.watch.readings == 0)
        // Three measured frames, the second two ticks after the first; the stopwatch reads 2 ms, 0.5 ms and 0.
        rig.watch.script = [10, 2_000_010, 100, 500_100, 7, 7]
        rig.fire()
        rig.fire(2)
        rig.fire()
        var expected = RunMeasurements()
        expected.frames = 3
        expected.intervals = [15.625, 31.25, 15.625]
        expected.cpu = [2, 0.5, 0]
        #expect(rig.run.measurements == expected)
        #expect(rig.watch.readings == 6)
        #expect(finished == 0)
        // Each frame is the playback's at the time since the first frame, under the camera of the view laid out.
        let view = PlaybackView(width: 100, height: 50, pixelsPerPoint: 2)
        let times = [0, 1, 2, 4, 5].map { Double($0) * RunRig.tick }
        #expect(rig.submitter.submitted.map(\.frame) == times.map { rig.run.playback.frame(at: $0, view: view) })
        #expect(rig.submitter.submitted[3].frame.camera == rig.run.playback.camera(fitting: view))
        #expect(rig.submitter.submitted[3].frame.camera != nil)
        #expect(rig.submitter.submitted[3].frame != rig.submitter.submitted[2].frame)
        #expect(rig.run.motion == .moving)
    }

    @Test func `E-BENCH-3 the run ends at the first frame at or past its duration and records nothing after`() throws {
        let rig = try RunRig()
        var finished = 0
        rig.run.onFinished = { finished += 1 }
        // Frames at ticks 0 to 5: two of warm-up, four measured, the last a tick short of the end.
        for _ in 0..<6 { rig.fire() }
        #expect(!rig.run.measurements.finished && finished == 0)
        #expect(rig.run.measurements.frames == 4)
        #expect(rig.run.measurements.textureBytes == nil && rig.run.measurements.footprintBytes == nil)
        // The frame at tick 6 is exactly warm-up plus duration: it ends the run and is not measured.
        rig.fire()
        #expect(rig.run.measurements.finished && finished == 1)
        #expect(rig.run.measurements.frames == 4)
        #expect(rig.run.measurements.intervals == [15.625, 15.625, 15.625, 15.625])
        #expect(rig.run.measurements.cpu == [1, 1, 1, 1])
        #expect(rig.run.measurements.refusedFrames == 0 && rig.run.measurements.framesUnderRate == 0)
        // The end reads the loop's library and the footprint.
        #expect(rig.run.measurements.textureBytes == 0)
        #expect((rig.run.measurements.footprintBytes ?? 0) > 0)
        let done = rig.run.measurements
        let readings = rig.watch.readings
        // Nothing after: a frame the host asks for is drawn and leaves the measurements alone.
        let drawn = rig.submitter.submitted.count
        rig.loop.setNeedsFrame()
        rig.fire()
        rig.loop.setNeedsFrame()
        rig.fire(40)
        #expect(rig.submitter.submitted.count == drawn + 2)
        #expect(rig.run.measurements == done && finished == 1 && rig.watch.readings == readings)
    }

    @Test func `E-BENCH-3 the run states moving content and the end takes it back`() throws {
        let rig = try RunRig()
        #expect(rig.run.loop === rig.loop)
        // The content moves on every frame and nobody touches it: the interaction rate, no touch stated.
        #expect(rig.run.motion == .moving)
        #expect(!rig.loop.interacting)
        #expect(rig.loop.contentRate == .running(FramePolicy.interaction, ambience: true))
        #expect(!rig.link.isPaused)
        for _ in 0..<6 {
            rig.fire()
            #expect(!rig.loop.interacting && rig.run.motion == .moving)
            #expect(rig.loop.contentRate == .running(FramePolicy.interaction, ambience: true))
        }
        // The frame that ends the run takes it back: nothing moves, the loop pauses.
        rig.fire()
        #expect(rig.run.measurements.finished)
        #expect(rig.run.motion == .still)
        #expect(!rig.loop.interacting)
        #expect(rig.loop.contentRate == .paused)
        #expect(rig.link.isPaused)
        // A finished run attached again states nothing, and leaves the host's flag as the host set it.
        rig.loop.interacting = true
        rig.run.attach(to: rig.loop)
        #expect(rig.loop.interacting)
        #expect(rig.run.motion == .still)
        rig.loop.interacting = false
        // The rate a content rate prefers: nothing when paused.
        #expect(DeviceRun.preferred(.paused) == 0)
        #expect(DeviceRun.preferred(.running(FramePolicy.interaction, ambience: true)) == 60)
        #expect(DeviceRun.preferred(.running(FramePolicy.ambience, ambience: true)) == 20)
        // Stopped, the run lets its loop go and the loop is over; the host's flag is not the run's to write.
        rig.loop.interacting = true
        rig.run.stop()
        #expect(rig.run.loop == nil)
        #expect(rig.link.invalidated && rig.loop.onPresented == nil && rig.loop.interacting)
        rig.run.stop()
        rig.run.layoutChanged(size: CGSize(width: 10, height: 10), scale: 1)
    }

    @Test func `E-BENCH-3 a refused frame is counted and gives no CPU sample`() throws {
        let rig = try RunRig()
        rig.fire()
        rig.fire()
        rig.fire()
        // The fourth frame is refused: described, never presented.
        rig.submitter.refusal = .missingTexture("absent")
        rig.fire()
        #expect(rig.run.measurements.frames == 2 && rig.run.measurements.refusedFrames == 0)
        rig.submitter.refusal = nil
        rig.fire()
        #expect(rig.run.measurements.frames == 3)
        #expect(rig.run.measurements.refusedFrames == 1)
        #expect(rig.run.measurements.cpu == [1, 1])
        #expect(rig.run.measurements.intervals.count == 3)
        // A frame refused just before the end is counted by the frame that ends the run.
        rig.submitter.refusal = .missingTexture("absent")
        rig.fire()
        rig.submitter.refusal = nil
        rig.fire()
        #expect(rig.run.measurements.finished)
        #expect(rig.run.measurements.frames == 4 && rig.run.measurements.refusedFrames == 2)
        #expect(rig.run.measurements.cpu == [1, 1])
        // A frame presented with nothing described (the warm-up's, or after the end) samples nothing.
        rig.run.presented()
        #expect(rig.run.measurements.cpu == [1, 1])
    }

    @Test func `E-BENCH-3 a frame presented under 60 is counted`() throws {
        let rig = try RunRig()
        rig.fire()
        rig.fire()
        rig.fire()
        #expect(rig.run.measurements.framesUnderRate == 0)
        // Low Power Mode caps the interaction rate at 30.
        rig.loop.setSystem(lowPower: true, thermal: .nominal)
        #expect(rig.loop.contentRate == .running(FramePolicy.interaction.capped(at: 30), ambience: true))
        rig.fire()
        rig.fire()
        #expect(rig.run.measurements.framesUnderRate == 2)
        rig.loop.setSystem(lowPower: false, thermal: .nominal)
        rig.fire()
        #expect(rig.run.measurements.framesUnderRate == 2)
        #expect(rig.run.measurements.frames == 4)
        // Exactly 60 is not under.
        #expect(rig.loop.contentRate == .running(FramePolicy.interaction, ambience: true))
    }

    @Test func `E-BENCH-3 a run of no duration and no warm-up ends on its first frame`() throws {
        for (warmup, display) in [(0.0, 0.0), (-5, -1), (.nan, .nan), (-.infinity, .infinity)] {
            let rig = try RunRig(warmup: warmup, display: display)
            var finished = 0
            rig.run.onFinished = { finished += 1 }
            rig.fire()
            var expected = RunMeasurements()
            expected.finished = true
            expected.textureBytes = 0
            expected.footprintBytes = rig.run.measurements.footprintBytes
            #expect(rig.run.measurements == expected, "\(warmup), \(display)")
            #expect(finished == 1 && rig.watch.readings == 0)
        }
        #expect(DeviceRun.Configuration.seconds(0) == 0)
        #expect(DeviceRun.Configuration.seconds(-0.5) == 0)
        #expect(DeviceRun.Configuration.seconds(.nan) == 0)
        #expect(DeviceRun.Configuration.seconds(.infinity) == 0)
        #expect(DeviceRun.Configuration.seconds(0.25) == 0.25)
        #expect(DeviceRun.Configuration() == DeviceRun.Configuration(warmupSeconds: 2, displaySeconds: 60, sortFrames: 600))
        // No warm-up and a duration: the first frame is measured and has no interval; the second has one.
        let rig = try RunRig(warmup: 0, display: 2 * RunRig.tick)
        rig.fire()
        #expect(rig.run.measurements.frames == 1 && rig.run.measurements.intervals.isEmpty && rig.run.measurements.cpu == [1])
        rig.fire()
        #expect(rig.run.measurements.frames == 2 && rig.run.measurements.intervals == [15.625])
        rig.fire()
        #expect(rig.run.measurements.finished && rig.run.measurements.frames == 2)
    }

    @Test func `E-BENCH-3 a stopwatch that runs backwards gives no sample`() throws {
        let rig = try RunRig(warmup: 0, display: 10 * RunRig.tick)
        // The second reading is below the first: no sample, and no wrap to a huge one. Equal readings are 0.
        rig.watch.script = [100, 50, 60, 60, 70, 1_000_070]
        rig.fire()
        rig.fire()
        rig.fire()
        #expect(rig.run.measurements.frames == 3)
        #expect(rig.run.measurements.cpu == [0, 1])
        // The sort pass likewise.
        let pass = try RunRig(sortFrames: 3)
        pass.watch.script = [5, 3, 10, 10, 20, 2_500_020]
        try pass.run.sortPass()
        #expect(pass.run.measurements.sort == [0, 2.5])
    }

    @Test func `E-BENCH-3 the sort pass times one sort per playback frame`() throws {
        let pinned = try PlaybackFixture.pinned()
        let rig = try RunRig(sortFrames: 5, playback: pinned.playback)
        try rig.run.sortPass()
        // Two readings a frame, a millisecond apart.
        #expect(rig.watch.readings == 10)
        #expect(rig.run.measurements.sort == [1, 1, 1, 1, 1])
        // The frames are the playback's at 60 per second: the largest pair-test count is theirs.
        let pairs = try (0..<5).map { try SpriteOrder.sorted(of: pinned.playback.frame(at: Double($0) / 60).sprites, projection: pinned.scenes.projection).pairTests }
        #expect(rig.run.measurements.sortPairTests == pairs.max())
        #expect((pairs.max() ?? 0) > 0)
        // A pass replaces the one before it, and touches nothing else of the run.
        var expected = RunMeasurements()
        expected.sort = [1, 1, 1, 1, 1]
        expected.sortPairTests = pairs.max() ?? 0
        try rig.run.sortPass()
        #expect(rig.run.measurements == expected)
    }

    @Test func `E-BENCH-3 a sort pass of no frames measures nothing`() throws {
        for frames in [0, -3, Int.min] {
            let rig = try RunRig(sortFrames: frames)
            try rig.run.sortPass()
            #expect(rig.run.measurements == RunMeasurements())
            #expect(rig.watch.readings == 0)
        }
        // One frame is one sample.
        let rig = try RunRig(sortFrames: 1)
        try rig.run.sortPass()
        #expect(rig.run.measurements.sort == [1])
    }

    @Test func `E-BENCH-3 sortCost is the plan's sort`() throws {
        let pinned = try PlaybackFixture.pinned()
        for frame in [pinned.playback.frames[0], pinned.playback.frames[89], pinned.playback.frame(at: 1.01)] {
            let sorted = try SpriteOrder.sorted(of: frame.sprites, projection: frame.projection)
            let cost = try SpriteOrder.sortCost(of: frame)
            #expect(cost == SortCost(sprites: frame.sprites.count, pairTests: sorted.pairTests, cycles: 0))
            #expect(cost.pairTests > 0 && sorted.cycles.isEmpty)
        }
        // A cycle is counted; sprites without a key and no sprite at all cost nothing.
        let grid = try CorpusProjection.diamond48x28.grid()
        let cycle = FrameDescription(sprites: BoxSortLoopTests.cycle(ids: [1, 2, 3]), projection: grid)
        let found = try SpriteOrder.sorted(of: cycle.sprites, projection: grid)
        #expect(found.cycles.count == 1)
        #expect(try SpriteOrder.sortCost(of: cycle) == SortCost(sprites: 3, pairTests: found.pairTests, cycles: 1))
        let unkeyed = FrameDescription(sprites: [Sprite(rect: PixelRect(x: 0, y: 0, width: 1, height: 1), layers: [])])
        #expect(try SpriteOrder.sortCost(of: unkeyed) == SortCost(sprites: 1, pairTests: 0, cycles: 0))
        #expect(try SpriteOrder.sortCost(of: FrameDescription()) == SortCost(sprites: 0, pairTests: 0, cycles: 0))
    }

    @Test func `E-BENCH-3 sortCost throws the sort's error`() throws {
        let sprite = Sprite(rect: PixelRect(x: 0, y: 0, width: 1, height: 1), layers: [], order: SpriteOrder(depth: 1, id: 4))
        #expect(throws: EngineError.invalidSprite(index: 1, .duplicateOrder(of: 0))) {
            _ = try SpriteOrder.sortCost(of: FrameDescription(sprites: [sprite, sprite]))
        }
        // A playback whose movers the sort refuses (a box with its minimum above its maximum): the pass hands
        // the engine's error on and measures nothing.
        var looks = MoverSceneTests.looks
        looks["a"]?.box = SortBox(min: GridPoint(i: 1, j: 0, h: 0), max: GridPoint(i: 0, j: 0, h: 0))
        let playback = try PeakWavePlayback(trace: try PlaybackFixture.trace(), scenes: try MoverSceneTests.converter(looks: looks))
        let rig = try RunRig(sortFrames: 4, playback: playback)
        let fault = PlaybackFixture.fault { try rig.run.sortPass() }
        guard case .engine(.invalidSprite(index: 0, .boxInverted)) = fault else {
            Issue.record("\(String(describing: fault))")
            return
        }
        #expect(rig.run.measurements == RunMeasurements())
    }

    @Test func `E-BENCH-3 a frame before any layout has no camera and a later layout fits the next`() throws {
        let playback = try PlaybackFixture.playback()
        let watch = FakeStopwatch()
        let run = DeviceRun(playback: playback, stopwatch: { watch.read() })
        var clock = FrameClock()
        clock.advance(to: 500)
        #expect(run.frame(for: FrameContext(clock: clock, ambience: false, pixelsPerPoint: 3)) == playback.frames[0])
        // Without a loop the layout is still the run's, and the scale is the frame context's.
        run.layoutChanged(size: CGSize(width: 320, height: 200), scale: 2)
        clock.advance(to: 500.5)
        let frame = run.frame(for: FrameContext(clock: clock, ambience: false, pixelsPerPoint: 3))
        #expect(frame == playback.frame(at: 0.5, view: PlaybackView(width: 320, height: 200, pixelsPerPoint: 3)))
        #expect(frame.camera?.pixelsPerPoint == 3)
        #expect(run.loop == nil)
        // A run that ends without a loop has no texture bytes to report.
        let short = DeviceRun(playback: playback, configuration: .init(warmupSeconds: 0, displaySeconds: 0), stopwatch: { watch.read() })
        _ = short.frame(for: FrameContext(clock: clock, ambience: false))
        #expect(short.measurements.finished && short.measurements.textureBytes == nil)
        #expect(short.report(name: "n", device: DeviceIdentity(model: "m", gpu: "g", system: "s")).scene
            == DeviceRunReport.Scene(name: "n", frames: 3, ticksPerSecond: 1, fullestSortables: 2))
    }

    // MARK: presented intervals (HE-162)

    /// Presents the drawable of frame `index` (in the order the loop drew them) at `time` seconds, 0 for never.
    static func present(_ rig: RunRig, _ index: Int, at time: Double) {
        rig.layer.vended[index].present(at: time)
    }

    @Test func `E-BENCH-3 presented intervals are recorded per frame after the warm-up`() throws {
        let rig = try RunRig()
        // Each frame reaches the glass while the next is drawn, as the display reports it. Two of warm-up.
        rig.fire()
        rig.fire()
        Self.present(rig, 0, at: 50)
        #expect(rig.run.measurements.presentedIntervals.isEmpty)
        // Three measured frames; the second of them is on the glass one period late.
        rig.fire()
        Self.present(rig, 1, at: 50 + RunRig.tick)
        rig.fire()
        Self.present(rig, 2, at: 50 + 2 * RunRig.tick)
        rig.fire()
        Self.present(rig, 3, at: 50 + 4 * RunRig.tick)
        Self.present(rig, 4, at: 50 + 5 * RunRig.tick)
        // The warm-up's last frame starts the first interval and has none of its own.
        #expect(rig.run.measurements.presentedIntervals == [15.625, 31.25, 15.625])
        #expect(rig.run.measurements.presentsDropped == 0)
        // The target intervals saw none of it.
        #expect(rig.run.measurements.intervals == [15.625, 15.625, 15.625])
        #expect(rig.loop.stats.framesDisplayed == 5)
    }

    @Test func `E-BENCH-3 a dropped present is counted and the next interval spans it`() throws {
        let rig = try RunRig(warmup: RunRig.tick, display: 6 * RunRig.tick)
        rig.fire()
        Self.present(rig, 0, at: 0)
        // A warm-up frame never presented is not counted.
        #expect(rig.run.measurements.presentsDropped == 0)
        for _ in 0..<4 { rig.fire() }
        Self.present(rig, 1, at: 10)
        Self.present(rig, 2, at: 0)
        Self.present(rig, 3, at: 10 + 2 * RunRig.tick)
        Self.present(rig, 4, at: 10 + 3 * RunRig.tick)
        #expect(rig.run.measurements.presentsDropped == 1)
        // The first measured frame has no frame on the glass before it; the frame after the drop spans two periods.
        #expect(rig.run.measurements.presentedIntervals == [31.25, 15.625])
        #expect(rig.loop.stats.presentsDropped == 2)
    }

    @Test func `E-BENCH-3 a warm-up frame on the glass after the warm-up is not measured`() throws {
        let rig = try RunRig()
        rig.fire()
        rig.fire()
        rig.fire()
        rig.fire()
        // Both warm-up frames are reported only now, after two measured frames were drawn.
        Self.present(rig, 0, at: 7)
        Self.present(rig, 1, at: 7 + RunRig.tick)
        #expect(rig.run.measurements.presentedIntervals.isEmpty)
        Self.present(rig, 2, at: 7 + 2 * RunRig.tick)
        // Frame 2 was built exactly at the end of the warm-up: it is measured.
        #expect(rig.run.measurements.presentedIntervals == [15.625])
    }

    @Test func `E-BENCH-3 a report out of order gives no interval and the next spans from the latest`() throws {
        let rig = try RunRig(warmup: RunRig.tick, display: 6 * RunRig.tick)
        rig.fire()
        rig.fire()
        rig.fire()
        Self.present(rig, 0, at: 20)
        // Frame 2 is reported before frame 1: one interval of two periods, none negative.
        Self.present(rig, 2, at: 20 + 2 * RunRig.tick)
        Self.present(rig, 1, at: 20 + RunRig.tick)
        #expect(rig.run.measurements.presentedIntervals == [31.25])
        // A report at the latest time again is not after it either.
        rig.fire()
        Self.present(rig, 3, at: 20 + 2 * RunRig.tick)
        #expect(rig.run.measurements.presentedIntervals == [31.25])
        // The next frame's interval runs from the latest on the glass, frame 2.
        rig.fire()
        Self.present(rig, 4, at: 20 + 3 * RunRig.tick)
        #expect(rig.run.measurements.presentedIntervals == [31.25, 15.625])
        #expect(rig.run.measurements.presentsDropped == 0 && rig.loop.stats.framesDisplayed == 5)
    }

    @Test func `E-BENCH-3 presentations after the end and before any frame record nothing`() throws {
        let rig = try RunRig()
        // Reported before the loop stops waiting for them: a frame four newer has not completed yet.
        for _ in 0..<4 { rig.fire() }
        Self.present(rig, 1, at: 1)
        Self.present(rig, 2, at: 1 + RunRig.tick)
        rig.fire()
        rig.fire()
        #expect(rig.run.measurements.presentedIntervals == [15.625])
        // The frame at tick 6 ends the run; the frames still in flight are not waited for.
        rig.fire()
        #expect(rig.run.measurements.finished)
        let done = rig.run.measurements
        Self.present(rig, 3, at: 1 + 2 * RunRig.tick)
        Self.present(rig, 4, at: 0)
        Self.present(rig, 6, at: 1 + 4 * RunRig.tick)
        #expect(rig.run.measurements == done)
        // Stopped, the run no longer hears the loop.
        rig.run.stop()
        #expect(rig.loop.onDisplayed == nil)
        // A run that has drawn nothing has no first frame to measure from.
        let fresh = DeviceRun(playback: try PlaybackFixture.playback(), configuration: .init(warmupSeconds: 0), stopwatch: { 0 })
        fresh.displayed(DisplayedFrame(time: EngineTime(seconds: 3), presentedTime: 3))
        fresh.displayed(DisplayedFrame(time: EngineTime(seconds: 4), presentedTime: 0))
        #expect(fresh.measurements == RunMeasurements())
    }

    @Test func `E-BENCH-3 control a frame presented late passes on target intervals and fails on presented ones`() throws {
        // The loop at 60 Hz: the link's targets one period apart, every frame built in time.
        let rig = try RunRig(warmup: 0.025, display: 0.1)
        func fire() {
            rig.link.fire(interval: 1.0 / 60)
            rig.submitter.completeAll()
        }
        // On the glass: frame 4 one period late, frame 6 never, frame 7 back on the grid.
        let glass: [Double?] = [0, 1, 2, 3, 5, 6, nil, 8]
        for (index, slot) in glass.enumerated() {
            fire()
            Self.present(rig, index, at: slot.map { 100 + $0 / 60 } ?? 0)
        }
        let run = rig.run.measurements
        #expect(!run.finished && run.frames == 6)
        #expect(run.presentsDropped == 1 && run.presentedIntervals.count == 5)
        let checks = DeviceBudgets.checks(for: run)
        func check(_ measure: String) throws -> BudgetCheck { try #require(checks.first { $0.measure == measure }) }
        // Target intervals alone: every one within 1 ms of target, no tick skipped. The check of version 1 passed.
        let targetOnly = try #require(SampleSummary(run.intervals.map { abs($0 - DeviceBudgets.targetInterval) }))
        #expect(targetOnly.p99 <= DeviceBudgets.intervalTolerance)
        let ticks = try check("link ticks skipped")
        #expect(ticks.value == 0 && ticks.verdict == .within)
        // Presented intervals: the late frame and the drop are a period off.
        let pace = try check("presented interval deviation from target, p99")
        #expect(pace.verdict == .over)
        #expect(abs((pace.value ?? 0) - DeviceBudgets.targetInterval) < 1e-6)
        // And D-HITCH-1 on the glass (HE-177): the late frame and the interval spanning the drop, and the drop.
        let hitches = try check("presented intervals over 1.5x target")
        #expect(hitches.value == 2 && hitches.verdict == .over)
        let dropped = try check("presents dropped")
        #expect(dropped.value == 1 && dropped.verdict == .over)
    }

    // MARK: start

    @Test(.requiresGPU) func `E-BENCH-3 start on a real layer loads the sheets and runs the sort pass`() async throws {
        let trace = try MoverTrace(data: try PinnedTrace.data())
        let watch = FakeStopwatch()
        let device: any MTLDevice = try #require(HarnessGPU.current.device)
        let run = try await DeviceRun.start(
            layer: CAMetalLayer(), device: device, trace: trace, stopwatch: { watch.read() },
            configuration: DeviceRun.Configuration(sortFrames: 4), loop: FrameLoopConfiguration(idiom: .mac))
        let loop = try #require(run.loop)
        // Every sheet is resident, and the library accounts what the GPU allocated for them.
        let usage = loop.textures.usage
        #expect(usage.residentCount == 5 && usage.pendingCount == 0)
        #expect(usage.bytes >= 5 * 32 * 384 * 4)
        for index in 0..<5 {
            #expect(loop.textures.info(MoverLooks.texture(ofKindAt: index))?.height == 384)
        }
        // The sort pass ran before any frame: four sorts, eight readings, none from a frame.
        #expect(run.measurements.sort == [1, 1, 1, 1])
        #expect(run.measurements.sortPairTests > 0)
        #expect(watch.readings == 8)
        #expect(run.measurements.frames == 0 && !run.measurements.finished)
        // Attached: the content moves, so the policy runs at 60 without a touch, on the 2:1 diamond.
        #expect(!loop.interacting && run.motion == .moving)
        #expect(loop.contentRate == .running(FramePolicy.interaction, ambience: true))
        #expect(run.playback.frames.count == 90)
        #expect(run.playback.frames[0].projection == (try CorpusProjection.diamond2to1.grid()))
        run.stop()
        #expect(run.loop == nil)
    }

    @Test(.requiresGPU) func `E-BENCH-3 start hands on what the engine refuses`() async throws {
        let trace = try MoverTrace(data: try PinnedTrace.data())
        let watch = FakeStopwatch()
        // A library that holds nothing: the first sheet does not fit.
        var fault: DeviceRunFault?
        do throws(DeviceRunFault) {
            _ = try await DeviceRun.start(
                layer: CAMetalLayer(), device: HarnessGPU.current.device, trace: trace, stopwatch: { watch.read() },
                configuration: DeviceRun.Configuration(sortFrames: 0), loop: FrameLoopConfiguration(idiom: .mac, textureBudget: 0))
        } catch {
            fault = error
        }
        guard case .engine(.textureOverBudget) = fault else {
            Issue.record("\(String(describing: fault))")
            return
        }
    }

    @Test func `E-BENCH-3 start without a device throws noDevice`() async throws {
        let trace = try MoverTrace(data: try PinnedTrace.data())
        let watch = FakeStopwatch()
        func fault(_ trace: MoverTrace) async -> DeviceRunFault? {
            do throws(DeviceRunFault) {
                _ = try await DeviceRun.start(
                    layer: CAMetalLayer(), device: nil, trace: trace, stopwatch: { watch.read() },
                    configuration: DeviceRun.Configuration(sortFrames: 2))
                return nil
            } catch {
                return error
            }
        }
        #expect(await fault(trace) == .engine(.noDevice))
        // The sort pass came first: it needs no device.
        #expect(watch.readings == 4)
        // A trace without frames is refused before anything is made.
        #expect(await fault(try PlaybackFixture.trace([])) == .noFrames)
        #expect(watch.readings == 4)
    }
}
#endif
