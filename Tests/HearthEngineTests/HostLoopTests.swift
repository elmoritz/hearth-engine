import Foundation
import Testing

@testable import HearthEngine

/// The engine half of the macOS host view (E-HOST-2, E-HOST-4), over the loop's fakes: the scale of the last
/// layout reaches the host in the frame's context, and the loop signals each frame it hands to the display.
@MainActor
@Suite struct HostLoopTests {
    // MARK: E-HOST-2: the scale is stated once

    @Test func `E-HOST-2 the next frame's context carries the scale of the layout`() {
        let rig = LoopRig(layout: false)
        rig.loop.layoutChanged(size: CGSize(width: 300, height: 200), scale: 1)
        rig.link.fire()
        #expect(rig.source.contexts.last?.pixelsPerPoint == 1)
        rig.submitter.completeAll()
        rig.loop.layoutChanged(size: CGSize(width: 300, height: 200), scale: 2)
        rig.link.fire()
        #expect(rig.layer.drawableSize == CGSize(width: 600, height: 400))
        #expect(rig.source.contexts.count == 2 && rig.source.contexts.last?.pixelsPerPoint == 2)
    }

    @Test func `E-HOST-2 a scale change at the same pixel size requests a frame and writes no drawable size`() {
        let rig = LoopRig()  // 100 x 50 points at 2x: 200 x 100 pixels
        rig.settle()
        let writes = rig.loop.stats.drawableSizeWrites
        rig.loop.layoutChanged(size: CGSize(width: 200, height: 100), scale: 1)
        #expect(rig.loop.stats.drawableSizeWrites == writes)
        #expect(!rig.link.isPaused)
        rig.link.fire()
        #expect(rig.frames == 2)
        #expect(rig.source.contexts.last?.pixelsPerPoint == 1)
        // The same layout again asks for nothing.
        rig.submitter.completeAll()
        rig.loop.layoutChanged(size: CGSize(width: 200, height: 100), scale: 1)
        #expect(rig.link.isPaused)
        rig.link.fire()
        #expect(rig.frames == 2)
    }

    @Test func `E-HOST-2 a scale that is not positive or finite leaves the context's scale and draws nothing`() {
        for bad in [CGFloat(0), -2, .nan, .infinity] {
            let rig = LoopRig()
            rig.settle()
            #expect(rig.source.contexts.last?.pixelsPerPoint == 2)
            let writes = rig.loop.stats.drawableSizeWrites
            rig.loop.layoutChanged(size: CGSize(width: 100, height: 50), scale: bad)
            rig.link.fire()
            #expect(rig.frames == 1 && rig.loop.stats.drawableSizeWrites == writes)
            // The next valid layout at another scale is told with its own.
            rig.loop.layoutChanged(size: CGSize(width: 100, height: 50), scale: 3)
            rig.link.fire()
            #expect(rig.frames == 2 && rig.source.contexts.last?.pixelsPerPoint == 3)
        }
    }

    @Test func `E-HOST-2 a context made by the host says 1 unless told`() {
        #expect(FrameContext(clock: FrameClock(), ambience: false).pixelsPerPoint == 1)
        #expect(FrameContext(clock: FrameClock(), ambience: false, pixelsPerPoint: 2.5).pixelsPerPoint == 2.5)
    }

    // MARK: E-HOST-4: one signal per presented frame

    @Test func `E-HOST-4 the loop calls onPresented once per submitted frame with that frame`() {
        let rig = LoopRig()
        var seen: [PresentedFrame] = []
        rig.loop.onPresented = { seen.append($0) }
        let frames = 7
        for n in 0..<frames {
            rig.source.camera = try? Camera(scale: Double(n + 1), translation: ViewPoint(x: 0, y: 0), pixelsPerPoint: 2)
            rig.loop.setNeedsFrame()
            rig.link.fire()
            #expect(seen.count == n + 1)
            #expect(seen.last == rig.loop.presented)
            rig.submitter.completeAll()
        }
        #expect(seen.count == frames && rig.frames == frames)
        #expect(seen.map { $0.camera?.scale } == (1...frames).map { Double($0) })
    }

    @Test func `E-HOST-4 a refused frame and a tick with nothing to draw give no callback`() {
        let rig = LoopRig()
        var calls = 0
        rig.loop.onPresented = { _ in calls += 1 }
        rig.settle()
        #expect(calls == 1)
        let shown = rig.loop.presented
        // Refused: the frame never reached the display.
        rig.submitter.refusal = .missingTexture("gone")
        rig.loop.setNeedsFrame()
        rig.link.fire()
        #expect(calls == 1 && rig.loop.presented == shown)
        // Nothing asked: a still loop draws nothing on a tick.
        rig.submitter.refusal = nil
        rig.link.fire(times: 3)
        #expect(calls == 1 && rig.frames == 1)
    }

    @Test func `E-HOST-4 no frame no callback and no handler no harm`() {
        let idle = LoopRig(layout: false)
        var calls = 0
        idle.loop.onPresented = { _ in calls += 1 }
        idle.link.fire(times: 2)
        #expect(calls == 0 && idle.loop.presented == nil)
        let rig = LoopRig()
        rig.settle()
        #expect(rig.loop.onPresented == nil && rig.loop.presented != nil)
    }
}
