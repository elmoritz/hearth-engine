import Foundation
import HearthHarness
import Metal
import QuartzCore
import Testing

@testable import HearthEngine

/// E-BENCH-3, the loop's half (HE-162): the display's `presentedTime` of each submitted frame, from the drawable's
/// presented handler through the submitter to the loop's stats and `onDisplayed`.
@MainActor
@Suite struct LoopPresentationTests {
    /// A settled loop whose `onDisplayed` reports are kept.
    final class Displayed {
        var frames: [DisplayedFrame] = []
    }

    static func rig() -> (LoopRig, Displayed) {
        let rig = LoopRig()
        rig.source.motion = .ambient
        let displayed = Displayed()
        rig.loop.onDisplayed = { displayed.frames.append($0) }
        return (rig, displayed)
    }

    @Test func `E-BENCH-3 the loop reports each presented frame with its engine time`() throws {
        let (rig, displayed) = Self.rig()
        rig.link.fire()
        rig.link.fire()
        #expect(rig.layer.vended.count == 2)
        #expect(rig.loop.stats.framesDisplayed == 0 && rig.loop.stats.lastPresentedTime == nil)
        // Nothing is reported before the display says so.
        #expect(displayed.frames.isEmpty)
        let times = rig.source.contexts.map(\.time)
        rig.layer.vended[0].present(at: 2000.25)
        #expect(displayed.frames == [DisplayedFrame(time: times[0], presentedTime: 2000.25)])
        #expect(rig.loop.stats.framesDisplayed == 1 && rig.loop.stats.lastPresentedTime == 2000.25)
        rig.layer.vended[1].present(at: 2000.5)
        #expect(displayed.frames.map(\.time) == times)
        #expect(displayed.frames.map(\.presentedTime) == [2000.25, 2000.5])
        #expect(displayed.frames.map(\.presented) == [true, true])
        #expect(rig.loop.stats.framesDisplayed == 2 && rig.loop.stats.presentsDropped == 0)
        #expect(rig.loop.stats.lastPresentedTime == 2000.5)
        // A completion is not a presentation: it counts nothing here.
        rig.submitter.completeAll()
        #expect(rig.loop.stats.framesDisplayed == 2)
    }

    @Test func `E-BENCH-3 a dropped present is counted and spans the next interval`() throws {
        let (rig, displayed) = Self.rig()
        rig.link.fire()
        rig.link.fire()
        rig.layer.vended[0].present(at: 10)
        // Never on the glass: counted, and the last presented time stays the frame before's.
        rig.layer.vended[1].present(at: 0)
        #expect(rig.loop.stats.presentsDropped == 1 && rig.loop.stats.framesDisplayed == 1)
        #expect(rig.loop.stats.lastPresentedTime == 10)
        #expect(displayed.frames.map(\.presented) == [true, false])
        #expect(displayed.frames[1].time == rig.source.contexts[1].time)
        // Presented means a time above 0.
        #expect(!DisplayedFrame(time: .zero, presentedTime: -1).presented)
        #expect(DisplayedFrame(time: .zero, presentedTime: Double.leastNonzeroMagnitude).presented)
    }

    @Test func `E-BENCH-3 a refused frame registers no presented handler and an unknown id is ignored`() throws {
        let (rig, displayed) = Self.rig()
        rig.submitter.refusal = .missingTexture("absent")
        rig.link.fire()
        #expect(rig.layer.vended.count == 1 && rig.layer.vended[0].presentedHandlers.isEmpty)
        rig.layer.vended[0].present(at: 5)
        rig.submitter.refusal = nil
        rig.link.fire()
        #expect(rig.layer.vended[1].presentedHandlers.count == 1)
        rig.layer.vended[1].present(at: 6)
        let stats = rig.loop.stats
        #expect(stats.framesDisplayed == 1 && displayed.frames.count == 1)
        // The same id reported again, and an id never submitted: nothing changes.
        rig.loop.displayed(SubmissionID(value: 0), 7)
        rig.loop.displayed(SubmissionID(value: 99), 8)
        rig.loop.displayed(SubmissionID(value: 99), 0)
        #expect(rig.loop.stats == stats && displayed.frames.count == 1)
        // Without a listener the counts still go on.
        rig.loop.onDisplayed = nil
        rig.link.fire()
        rig.layer.vended[2].present(at: 9)
        #expect(rig.loop.stats.framesDisplayed == 2 && rig.loop.stats.lastPresentedTime == 9)
    }

    @Test func `E-BENCH-3 presentations out of order keep each frame's engine time`() throws {
        let (rig, displayed) = Self.rig()
        rig.link.fire()
        rig.link.fire()
        rig.link.fire()
        let times = rig.source.contexts.map(\.time)
        rig.layer.vended[2].present(at: 3)
        rig.layer.vended[0].present(at: 1)
        rig.layer.vended[1].present(at: 2)
        #expect(displayed.frames == [
            DisplayedFrame(time: times[2], presentedTime: 3), DisplayedFrame(time: times[0], presentedTime: 1),
            DisplayedFrame(time: times[1], presentedTime: 2),
        ])
        // The last reported, not the latest.
        #expect(rig.loop.stats.lastPresentedTime == 2)
        // A frame the link handed its own drawable is reported the same way.
        rig.submitter.completeAll()
        let own = FakeDrawable(CGSize(width: 200, height: 100))
        rig.link.fire(drawable: own)
        own.present(at: 4)
        #expect(displayed.frames.last == DisplayedFrame(time: try #require(rig.source.contexts.last).time, presentedTime: 4))
    }

    @Test func `E-BENCH-3 frames never reported are dropped once a frame more than three newer completes`() throws {
        let (rig, displayed) = Self.rig()
        let limit = FrameLoop.maximumInFlight
        // Ten frames drawn and completed, none reported: a layer on no display.
        var awaited: [Int] = []
        for _ in 0..<10 {
            rig.link.fire()
            rig.submitter.completeAll()
            awaited.append(rig.loop.framesAwaitingPresentation)
        }
        // Up to three completions nothing is dropped; from the fourth on, one entry per completion.
        #expect(awaited == [1, 2, 3, 4, 4, 4, 4, 4, 4, 4])
        #expect(rig.loop.framesAwaitingPresentation == limit + 1)
        let stats = rig.loop.stats
        // Frame 5 is four older than frame 9, which completed: dropped, and its late report changes nothing.
        rig.layer.vended[5].present(at: 5)
        rig.layer.vended[0].present(at: 0)
        #expect(rig.loop.stats == stats && displayed.frames.isEmpty)
        // Frame 6 is three older: still awaited, and counted.
        rig.layer.vended[6].present(at: 6)
        #expect(displayed.frames == [DisplayedFrame(time: rig.source.contexts[6].time, presentedTime: 6)])
        #expect(rig.loop.stats.framesDisplayed == 1 && rig.loop.framesAwaitingPresentation == limit)
        // Three more in flight beside them, and no fourth while they are: 7 to 12, under the bound of 2 * 3 + 1.
        rig.link.fire()
        rig.link.fire()
        rig.link.fire()
        rig.link.fire()
        #expect(rig.layer.vended.count == 13)
        #expect(rig.loop.framesAwaitingPresentation == limit + limit)
    }

    @Test func `E-BENCH-3 completions out of order drop every older frame at once`() throws {
        let (rig, displayed) = Self.rig()
        rig.link.fire()
        rig.link.fire()
        rig.link.fire()
        // The last frame completes first: its id less three is below every id, so nothing goes.
        rig.submitter.complete(SubmissionID(value: 2))
        rig.submitter.complete(SubmissionID(value: 1))
        rig.submitter.complete(SubmissionID(value: 0))
        #expect(rig.loop.framesAwaitingPresentation == 3)
        rig.link.fire()
        rig.link.fire()
        rig.link.fire()
        // Frame 5 completes before 3 and 4: frames 0 and 1 are dropped by the one completion, 2 to 5 remain.
        rig.submitter.complete(SubmissionID(value: 5))
        #expect(rig.loop.framesAwaitingPresentation == 4)
        rig.layer.vended[0].present(at: 1)
        rig.layer.vended[1].present(at: 2)
        #expect(displayed.frames.isEmpty)
        // An older completion afterwards drops nothing more.
        rig.submitter.complete(SubmissionID(value: 3))
        #expect(rig.loop.framesAwaitingPresentation == 4)
        rig.layer.vended[2].present(at: 3)
        #expect(displayed.frames.map(\.presentedTime) == [3])
    }

    @Test func `E-BENCH-3 a failed frame and frames in flight at invalidate are not waited for`() throws {
        let (rig, displayed) = Self.rig()
        rig.link.fire()
        rig.link.fire()
        // A command buffer that failed: its frame's report is not awaited; the other frame's is.
        rig.submitter.complete(SubmissionID(value: 0), .failed(.other(code: 5)))
        #expect(rig.loop.framesAwaitingPresentation == 1)
        rig.layer.vended[0].present(at: 1)
        #expect(displayed.frames.isEmpty && rig.loop.stats.presentsDropped == 0)
        // A completed frame stays awaited.
        rig.submitter.complete(SubmissionID(value: 1))
        rig.layer.vended[1].present(at: 2)
        #expect(displayed.frames.map(\.presentedTime) == [2])
        // Frames in flight when the loop is invalidated: dropped, and reports after it change nothing.
        rig.link.fire()
        rig.link.fire()
        #expect(rig.loop.framesAwaitingPresentation == 2)
        rig.loop.invalidate()
        #expect(rig.loop.framesAwaitingPresentation == 0)
        let stats = rig.loop.stats
        rig.layer.vended[2].present(at: 3)
        rig.layer.vended[3].present(at: 0)
        #expect(rig.loop.stats == stats && displayed.frames.count == 1)
    }

    /// A real drawable whose presented handlers the test sees: registered by the submitter, run by the test.
    @MainActor
    final class ObservedDrawable: MetalBackedDrawable {
        let wrapped: MetalDrawable
        private(set) var handlers: [@Sendable (Double) -> Void] = []

        init(_ wrapped: MetalDrawable) {
            self.wrapped = wrapped
        }

        var drawable: CAMetalDrawable { wrapped.drawable }
        var pixelWidth: Int { wrapped.pixelWidth }
        var pixelHeight: Int { wrapped.pixelHeight }

        func addPresentedHandler(_ handler: @escaping @Sendable (Double) -> Void) {
            handlers.append(handler)
            wrapped.addPresentedHandler(handler)
        }
    }

    @Test(.requiresGPU) func `E-BENCH-3 the Metal submitter registers one presented handler per frame it presents`() async throws {
        let device = try #require(HarnessGPU.current.device)
        let (layer, surface) = try LoopGPUTests.surface()
        layer.drawableSize = CGSize(width: 8, height: 8)
        let warmup = try await MetalBackend.warm(device: device, restrictions: .none)
        let submitter = try MetalFrameSubmitter(backend: MetalBackend(device: device, warmup: warmup), options: RenderOptions())
        // A frame refused before any GPU work registers nothing.
        let refused = ObservedDrawable(try #require(surface.nextDrawable() as? MetalDrawable))
        #expect(throws: EngineError.missingTexture("absent")) {
            try submitter.submit(FrameDescription(quads: [Quad(x: 0, y: 0, width: 1, height: 1, texture: "absent")]),
                                 to: refused, presentAfter: nil)
        }
        #expect(refused.handlers.isEmpty)
        let observed = ObservedDrawable(try #require(surface.nextDrawable() as? MetalDrawable))
        let id = try submitter.submit(HarnessScene.bars.frame(.zero), to: observed, presentAfter: nil)
        #expect(observed.handlers.count == 1)
        // The handler it registered reports that frame's id with the display's time, on the main actor.
        let handler = try #require(observed.handlers.first)
        let reported = await withCheckedContinuation { (continuation: CheckedContinuation<(SubmissionID, Double), Never>) in
            // Only the test's call: should Metal also report the drawable, the continuation is resumed once.
            submitter.onPresentation = { id, time in
                guard time == 42.5 else { return }
                submitter.onPresentation = nil
                continuation.resume(returning: (id, time))
            }
            DispatchQueue.global().async { handler(42.5) }
        }
        #expect(reported.0 == id && reported.1 == 42.5)
        submitter.waitUntilScheduled(id)
    }

    @Test(.requiresGPU) func `E-BENCH-3 the Metal submitter reports a presentation on the main actor`() async throws {
        let device = try #require(HarnessGPU.current.device)
        let warmup = try await MetalBackend.warm(device: device, restrictions: .none)
        let submitter = try MetalFrameSubmitter(backend: MetalBackend(device: device, warmup: warmup), options: RenderOptions())
        let handler = submitter.presentationHandler(for: SubmissionID(value: 7))
        let reported = await withCheckedContinuation { (continuation: CheckedContinuation<(SubmissionID, Double, Bool), Never>) in
            submitter.onPresentation = { id, time in continuation.resume(returning: (id, time, Thread.isMainThread)) }
            // Called from Metal's thread, as the drawable's handler is.
            DispatchQueue.global().async { handler(1234.5) }
        }
        #expect(reported.0 == SubmissionID(value: 7) && reported.1 == 1234.5 && reported.2)
        // A submitter that is gone reports nothing and keeps nothing alive.
        weak var gone: MetalFrameSubmitter?
        var late: (@Sendable (Double) -> Void)?
        do {
            let short = try MetalFrameSubmitter(backend: MetalBackend(device: device, warmup: warmup), options: RenderOptions())
            gone = short
            late = short.presentationHandler(for: SubmissionID(value: 1))
        }
        #expect(gone == nil)
        late?(1)
    }
}
