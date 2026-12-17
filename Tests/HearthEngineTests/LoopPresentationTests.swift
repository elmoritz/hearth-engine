import Foundation
import HearthHarness
import Metal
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
