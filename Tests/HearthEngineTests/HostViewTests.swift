#if os(macOS)
import AppKit
import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHost

/// An off-screen window whose backing scale and occlusion the test sets: AppKit takes both from the screen and the
/// window server, which a test cannot move. The view reads them as it reads any window's.
@MainActor
final class TestWindow: NSWindow {
    var scale: CGFloat = 1
    var unoccluded = true

    override var backingScaleFactor: CGFloat { scale }
    override var occlusionState: NSWindow.OcclusionState { unoccluded ? .visible : [] }

    /// `scale` has no default on purpose: `TestWindow()` would be `NSWindow.init()`, a window of another size that
    /// releases itself when closed.
    convenience init(width: CGFloat = 300, height: CGFloat = 200, scale: CGFloat) {
        self.init(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .closable, .resizable],
                  backing: .buffered, defer: true)
        self.scale = scale
        isReleasedWhenClosed = false
    }

    /// The scale AppKit would have changed, and the call it makes on the window's views when it does.
    func changeScale(to scale: CGFloat, of view: NSView) {
        self.scale = scale
        view.viewDidChangeBackingProperties()
    }

    func changeOcclusion(visible: Bool) {
        unoccluded = visible
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self)
    }
}

/// A loop that records what the view tells it.
@MainActor
final class RecordingLoop: HostedLoop {
    enum Call: Equatable {
        case layout(CGSize, CGFloat)
        case lifecycle(Lifecycle)
        case invalidate
    }

    var calls: [Call] = []
    var onPresented: ((PresentedFrame) -> Void)?
    var lifecycle = Lifecycle.active {
        didSet {
            calls.append(.lifecycle(lifecycle))
            waitedWhenToldLifecycle.append(uploadsWaitInBackground)
        }
    }
    /// A loop's default, until a host view says otherwise.
    var uploadsWaitInBackground = true
    /// What `uploadsWaitInBackground` was at each write of `lifecycle`.
    var waitedWhenToldLifecycle: [Bool] = []

    var layouts: [Call] { calls.filter { if case .layout = $0 { true } else { false } } }

    func layoutChanged(size: CGSize, scale: CGFloat) {
        calls.append(.layout(size, scale))
    }

    func invalidate() {
        calls.append(.invalidate)
    }
}

/// E-HOST-1..4: `HostView` between AppKit and the frame loop.
@MainActor
@Suite struct HostViewTests {
    init() {
        _ = NSApplication.shared
    }

    /// A view as a window's content, attached to `loop`.
    private func hosted(_ loop: any HostedLoop, in window: TestWindow) -> HostView {
        let view = HostView(frame: window.contentLayoutRect)
        window.contentView = view
        view.attach(hosted: loop)
        return view
    }

    // MARK: E-HOST-1

    @Test func `E-HOST-1 resizing an off-screen window through three sizes calls layoutChanged once per size in points`() {
        let window = TestWindow(scale: 2)
        let loop = RecordingLoop()
        let view = hosted(loop, in: window)
        for (width, height) in [(320.0, 240.0), (640.0, 360.0), (101.0, 77.0)] {
            window.setContentSize(NSSize(width: width, height: height))
        }
        #expect(loop.layouts == [
            .layout(CGSize(width: 300, height: 200), 2), .layout(CGSize(width: 320, height: 240), 2),
            .layout(CGSize(width: 640, height: 360), 2), .layout(CGSize(width: 101, height: 77), 2),
        ])
        #expect(view.bounds.size == CGSize(width: 101, height: 77))
        #expect(view.metalLayer.contentsScale == 2)
    }

    @Test func `E-HOST-1 the drawable follows each size through a real loop`() {
        let window = TestWindow(scale: 2)
        let rig = LoopRig(layout: false)
        _ = hosted(rig.loop, in: window)
        #expect(rig.layer.drawableSize == CGSize(width: 600, height: 400))
        for (width, height) in [(320.0, 240.0), (640.0, 360.0), (101.0, 77.0)] {
            window.setContentSize(NSSize(width: width, height: height))
            #expect(rig.layer.drawableSize == CGSize(width: width * 2, height: height * 2))
        }
        #expect(rig.loop.stats.drawableSizeWrites == 4)
    }

    @Test func `E-HOST-1 a view outside a window or without a loop forwards nothing`() {
        let loop = RecordingLoop()
        let view = HostView(frame: NSRect(x: 0, y: 0, width: 50, height: 40))
        view.attach(hosted: loop)
        view.setFrameSize(NSSize(width: 60, height: 40))
        view.viewDidChangeBackingProperties()
        #expect(loop.layouts == [])
        // In a window but with no loop yet: nothing to tell, and the layout is told once the loop comes.
        let window = TestWindow(scale: 2)
        let bare = HostView(frame: window.contentLayoutRect)
        window.contentView = bare
        window.setContentSize(NSSize(width: 120, height: 90))
        let late = RecordingLoop()
        bare.attach(hosted: late)
        #expect(late.layouts == [.layout(CGSize(width: 120, height: 90), 2)])
        #expect(bare.metalLayer.contentsScale == 2)
        // A window closing under a view with no loop: nothing to stop.
        let empty = TestWindow(scale: 1)
        let unattached = HostView(frame: empty.contentLayoutRect)
        empty.contentView = unattached
        empty.close()
        #expect(unattached.window === empty)
    }

    @Test func `E-HOST-1 a resize to the same size, a move and a repeated backing notification forward nothing`() {
        let window = TestWindow(scale: 1)
        let loop = RecordingLoop()
        let view = hosted(loop, in: window)
        #expect(loop.layouts.count == 1)
        window.setContentSize(NSSize(width: 300, height: 200))
        view.setFrameSize(NSSize(width: 300, height: 200))
        view.setFrameOrigin(NSPoint(x: 5, y: 7))
        window.setFrameOrigin(NSPoint(x: 40, y: 40))
        view.viewDidChangeBackingProperties()
        #expect(loop.layouts.count == 1)
        // A size with no area is still a size: the loop is told, and draws nothing at it.
        view.setFrameSize(.zero)
        #expect(loop.layouts == [.layout(CGSize(width: 300, height: 200), 1), .layout(.zero, 1)])
    }

    @Test func `E-HOST-1 a second loop gets the current layout once and the first one nothing more`() {
        let window = TestWindow(scale: 1)
        let first = RecordingLoop()
        let view = hosted(first, in: window)
        let second = RecordingLoop()
        view.attach(hosted: second)
        window.setContentSize(NSSize(width: 200, height: 100))
        #expect(first.layouts == [.layout(CGSize(width: 300, height: 200), 1)])
        #expect(second.layouts == [.layout(CGSize(width: 300, height: 200), 1), .layout(CGSize(width: 200, height: 100), 1)])
        // Attaching the loop it already hosts tells it the layout again, once.
        view.attach(hosted: second)
        #expect(second.layouts.count == 3)
    }

    // MARK: E-HOST-2

    @Test func `E-HOST-2 a backing change from 1x to 2x calls layoutChanged with the new scale and the drawable follows`() {
        let window = TestWindow(scale: 1)
        let rig = LoopRig(layout: false)
        let recorder = RecordingLoop()
        let view = hosted(rig.loop, in: window)
        #expect(rig.layer.drawableSize == CGSize(width: 300, height: 200))
        #expect(view.metalLayer.contentsScale == 1)
        rig.link.fire()
        #expect(rig.source.contexts.last?.pixelsPerPoint == 1)
        rig.submitter.completeAll()
        window.changeScale(to: 2, of: view)
        #expect(rig.layer.drawableSize == CGSize(width: 600, height: 400))
        #expect(view.metalLayer.contentsScale == 2)
        rig.link.fire()
        #expect(rig.source.contexts.count == 2 && rig.source.contexts.last?.pixelsPerPoint == 2)
        // The call itself: the same points, the new scale.
        let other = TestWindow(scale: 1)
        let counted = hosted(recorder, in: other)
        other.changeScale(to: 2, of: counted)
        #expect(recorder.layouts == [.layout(CGSize(width: 300, height: 200), 1), .layout(CGSize(width: 300, height: 200), 2)])
    }

    @Test func `E-HOST-2 2x back to 1x and a notification with no change`() {
        let window = TestWindow(scale: 2)
        let rig = LoopRig(layout: false)
        let view = hosted(rig.loop, in: window)
        #expect(rig.layer.drawableSize == CGSize(width: 600, height: 400))
        window.changeScale(to: 1, of: view)
        #expect(rig.layer.drawableSize == CGSize(width: 300, height: 200))
        let writes = rig.loop.stats.drawableSizeWrites
        window.changeScale(to: 1, of: view)
        #expect(rig.loop.stats.drawableSizeWrites == writes && writes == 2)
        #expect(view.metalLayer.contentsScale == 1)
    }

    // MARK: E-HOST-3

    @Test func `E-HOST-3 occlusion pauses the loop and visibility resumes it`() {
        let window = TestWindow(scale: 1)
        let rig = LoopRig(layout: false)
        rig.source.motion = .ambient
        _ = hosted(rig.loop, in: window)
        #expect(rig.loop.lifecycle == .active && !rig.link.isPaused)
        rig.link.fire()
        #expect(rig.frames == 1)
        rig.submitter.completeAll()
        window.changeOcclusion(visible: false)
        #expect(rig.loop.lifecycle == .background && rig.link.isPaused)
        rig.link.fire(times: 3)
        #expect(rig.frames == 1)
        window.changeOcclusion(visible: true)
        #expect(rig.loop.lifecycle == .active && !rig.link.isPaused)
        rig.link.fire()
        #expect(rig.frames == 2)
    }

    @Test func `E-HOST-3 closing the window stops the loop`() {
        let window = TestWindow(scale: 1)
        let rig = LoopRig(layout: false)
        _ = hosted(rig.loop, in: window)
        rig.link.fire()
        #expect(rig.frames == 1 && !rig.link.invalidated)
        window.close()
        #expect(rig.link.invalidated)
        #expect(rig.loop.lifecycle == .background)
        // Entering the background waited for the frame in flight to be scheduled.
        #expect(rig.submitter.waits == [SubmissionID(value: 0)])
    }

    @Test func `E-HOST-3 after close nothing reaches the loop`() {
        let window = TestWindow(scale: 1)
        let loop = RecordingLoop()
        let view = hosted(loop, in: window)
        window.close()
        #expect(loop.calls == [.layout(CGSize(width: 300, height: 200), 1), .lifecycle(.background), .invalidate])
        #expect(loop.onPresented == nil)
        window.changeOcclusion(visible: false)
        window.changeOcclusion(visible: true)
        view.setFrameSize(NSSize(width: 10, height: 10))
        window.changeScale(to: 2, of: view)
        #expect(loop.calls.count == 3)
    }

    @Test func `E-HOST-3 another window's notifications change nothing`() {
        let window = TestWindow(scale: 1)
        let loop = RecordingLoop()
        _ = hosted(loop, in: window)
        let calls = loop.calls
        let stranger = TestWindow(scale: 1)
        stranger.changeOcclusion(visible: false)
        stranger.close()
        #expect(loop.calls == calls)
    }

    @Test func `E-HOST-3 a view in no window is in the background and a visible one active from attach`() {
        let loop = RecordingLoop()
        let view = HostView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.attach(hosted: loop)
        #expect(loop.calls == [.lifecycle(.background)])
        let first = TestWindow(scale: 1)
        first.contentView = view
        #expect(loop.lifecycle == .active)
        // The same state again writes nothing.
        let written = loop.calls.count
        first.changeOcclusion(visible: true)
        #expect(loop.calls.count == written)
        // Into an occluded window: the background; the first window no longer speaks for the view.
        first.contentView = nil
        #expect(loop.lifecycle == .background)
        let second = TestWindow(scale: 1)
        second.unoccluded = false
        second.contentView = view
        #expect(loop.lifecycle == .background)
        first.changeOcclusion(visible: true)
        #expect(loop.lifecycle == .background)
        first.close()
        #expect(!loop.calls.contains(.invalidate))
        second.changeOcclusion(visible: true)
        #expect(loop.lifecycle == .active)
        // Out of every window: the background again.
        second.contentView = nil
        #expect(loop.lifecycle == .background)
    }

    @Test func `E-HOST-3 the view's background never closes the uploads, from the first lifecycle it tells`() {
        // In no window at attach: `.background` is told at once, after the loop heard that uploads go on in it.
        let loop = RecordingLoop()
        let view = HostView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.attach(hosted: loop)
        #expect(loop.calls == [.lifecycle(.background)] && loop.waitedWhenToldLifecycle == [false])
        let window = TestWindow(scale: 1)
        window.contentView = view
        window.changeOcclusion(visible: false)
        window.close()
        #expect(loop.waitedWhenToldLifecycle == [false, false, false, false] && !loop.uploadsWaitInBackground)
    }

    @Test func `E-HOST-3 a load begun under an occluded window uploads there, and close leaves no load waiting`() async throws {
        let window = TestWindow(scale: 1)
        let rig = LoopRig(layout: false)
        let textures = rig.loop.textures
        // A load that waits for the host's return, begun before the view took the loop over.
        let waits = textures.watchUploadWaits()
        rig.loop.lifecycle = .background
        let early = UploadLifecycleTests.start(textures, "early", try TextureLibraryTests.flat(.red), waits)
        await waits.arrived(1)
        try #require(UploadLifecycleTests.parked(textures))
        // Attached: the view's background is not one that takes the GPU away, so that load goes on.
        window.unoccluded = false
        _ = hosted(rig.loop, in: window)
        #expect(rig.loop.lifecycle == .background && !rig.loop.uploadsWaitInBackground)
        try #require(UploadLifecycleTests.flowing(textures))
        _ = try await early.value
        // Occluded: no frame, and a load completes.
        rig.loop.setNeedsFrame()
        rig.link.fire()
        #expect(rig.frames == 0)
        _ = try await textures.load("a", from: try TextureLibraryTests.flat(.red))
        #expect(rig.submitter.pages.uploads.count == 2 && textures.info("a") != nil)
        // Visible and occluded again: the uploads stay open through both.
        window.changeOcclusion(visible: true)
        window.changeOcclusion(visible: false)
        #expect(rig.loop.lifecycle == .background && UploadLifecycleTests.flowing(textures))
        // Close: the loop is invalidated and its library is one without a loop, whose loads do not wait.
        window.close()
        #expect(rig.link.invalidated && rig.loop.lifecycle == .background)
        try #require(UploadLifecycleTests.flowing(textures) && !textures.uploads.isKept)
        _ = try await textures.load("b", from: try TextureLibraryTests.flat(.red))
        #expect(rig.submitter.pages.uploads.count == 3 && textures.info("b") != nil)
        // The host has the loop back and its lifecycle: nothing closes the dead loop's uploads.
        rig.loop.uploadsWaitInBackground = true
        rig.loop.lifecycle = .active
        rig.loop.lifecycle = .background
        #expect(UploadLifecycleTests.flowing(textures))
    }

    // MARK: E-HOST-4

    @Test func `E-HOST-4 the host gets one presented callback per frame over N frames`() {
        let window = TestWindow(scale: 1)
        let rig = LoopRig(layout: false)
        let view = hosted(rig.loop, in: window)
        var seen: [PresentedFrame] = []
        view.onPresented = { seen.append($0) }
        rig.link.fire()
        rig.submitter.completeAll()
        let frames = 7
        for _ in 1..<frames {
            rig.loop.setNeedsFrame()
            rig.link.fire()
            #expect(seen.last == rig.loop.presented)
            rig.submitter.completeAll()
        }
        #expect(seen.count == frames && rig.frames == frames)
        #expect(Set(seen.map(\.time)).count == frames)
        #expect(seen.map(\.time) == rig.source.contexts.map(\.time))
    }

    @Test func `E-HOST-4 a refused frame through the view gives no callback`() {
        let window = TestWindow(scale: 1)
        let rig = LoopRig(layout: false)
        let view = hosted(rig.loop, in: window)
        var calls = 0
        view.onPresented = { _ in calls += 1 }
        rig.submitter.refusal = .missingTexture("gone")
        rig.link.fire(times: 2)
        #expect(calls == 0 && rig.loop.presented == nil)
    }

    @Test func `E-HOST-4 no handler no harm, and a replaced loop stops calling`() {
        let window = TestWindow(scale: 1)
        let first = LoopRig(layout: false)
        let view = hosted(first.loop, in: window)
        first.link.fire()
        #expect(first.frames == 1)
        var calls = 0
        view.onPresented = { _ in calls += 1 }
        let second = LoopRig(layout: false)
        view.attach(hosted: second.loop)
        #expect(first.loop.onPresented == nil && second.loop.onPresented != nil)
        first.loop.setNeedsFrame()
        first.submitter.completeAll()
        first.link.fire()
        #expect(first.frames == 2 && calls == 0)
        second.link.fire()
        #expect(calls == 1)
        // The public door is the same one.
        let third = LoopRig(layout: false)
        view.attach(third.loop)
        #expect(second.loop.onPresented == nil && third.loop.onPresented != nil)
        third.link.fire()
        #expect(calls == 2)
        view.onPresented = nil
        third.loop.setNeedsFrame()
        third.submitter.completeAll()
        third.link.fire()
        #expect(third.frames == 2 && calls == 2)
    }
}
#endif
