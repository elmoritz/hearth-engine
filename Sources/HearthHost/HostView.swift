#if os(macOS)
import AppKit
import HearthEngine

/// What the view tells a frame loop. `FrameLoop` is the one conformer outside the tests.
@MainActor
protocol HostedLoop: AnyObject {
    func layoutChanged(size points: CGSize, scale: CGFloat)
    var lifecycle: Lifecycle { get set }
    var uploadsWaitInBackground: Bool { get set }
    var onPresented: ((PresentedFrame) -> Void)? { get set }
    func invalidate()
}

extension FrameLoop: HostedLoop {}

/// An AppKit view that hosts the `CAMetalLayer` a `FrameLoop` draws into, for a macOS shell (D19 amendment).
///
/// The host makes the view, a `FrameLoop` on `metalLayer`, and calls `attach(_:)`. From then on the view tells
/// the loop what AppKit tells it: its size in points and its window's backing scale, once per settled pair
/// (E-HOST-1, E-HOST-2), and the window's occlusion and close as the loop's lifecycle (E-HOST-3). It is the one
/// reader of the backing scale; the loop hands it to the frames as `FrameContext.pixelsPerPoint`. Each frame the
/// loop hands to the display reaches the host through `onPresented` (E-HOST-4). While attached the view owns the
/// loop's `lifecycle`; `isPaused`, `interacting` and `setNeedsFrame()` stay the host's.
///
/// The view's `.background` is a window nobody sees, not an app without the GPU: macOS takes nothing away from
/// a covered or minimised window. So frames stop there and texture uploads do not (the view tells the loop so
/// at `attach`, and a load that was waiting on the loop until then goes on): a load or preload begun under
/// another window completes there, and an upload that loses the GPU throws `gpuFailure`. Close invalidates the
/// loop, after which its library is one without a loop.
@MainActor
public final class HostView: NSView {
    /// The layer the loop draws into: the view's backing layer.
    public let metalLayer = CAMetalLayer()

    /// Called once per frame the attached loop hands to the display, with that frame.
    public var onPresented: ((PresentedFrame) -> Void)?

    private var loop: (any HostedLoop)?
    /// What the attached loop was last told of the layout.
    private var told: (size: CGSize, scale: CGFloat)?
    private static let observed = [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification]

    public override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    // cov:allow - a host view is made in code; there is no archive of one to decode
    public required init?(coder: NSCoder) {
        nil  // cov:allow - as above
    }  // cov:allow - as above

    public override func makeBackingLayer() -> CALayer {
        metalLayer
    }

    /// Hosts `loop`: tells it the current layout and lifecycle, and forwards its presented frames to
    /// `onPresented`. A loop attached before replaces it and hears nothing more from the view.
    public func attach(_ loop: FrameLoop) {
        attach(hosted: loop)
    }

    func attach(hosted next: any HostedLoop) {
        if let loop, loop !== next {
            loop.onPresented = nil
        }
        loop = next
        told = nil
        next.onPresented = { [weak self] frame in
            self?.onPresented?(frame)
        }
        // Before the lifecycle: this view's `.background` never closes the uploads, not even once at attach.
        next.uploadsWaitInBackground = false
        tellLayout()
        tellLifecycle()
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        tellLayout()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        tellLayout()
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        for name in HostView.observed {
            NotificationCenter.default.removeObserver(self, name: name, object: window)
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(occlusionChanged), name: HostView.observed[0], object: window)
            center.addObserver(self, selector: #selector(windowWillClose), name: HostView.observed[1], object: window)
        }
        tellLayout()
        tellLifecycle()
    }

    @objc private func occlusionChanged(_ note: Notification) {
        tellLifecycle()
    }

    /// Close stops the loop for good: it waits for its last frame (`.background`), its link is invalidated and the
    /// view lets go of it. Invalidating also lets go of the library's upload gate, so no load is left waiting
    /// for a window that will not come back.
    @objc private func windowWillClose(_ note: Notification) {
        guard let loop else { return }
        loop.lifecycle = .background
        loop.invalidate()
        loop.onPresented = nil
        self.loop = nil
    }

    /// Size in points and the window's backing scale, when they differ from what the loop was last told. Without a
    /// window there is no scale, so nothing is told.
    private func tellLayout() {
        guard let window else { return }
        let scale = window.backingScaleFactor
        metalLayer.contentsScale = scale
        let size = bounds.size
        guard let loop, told?.size != size || told?.scale != scale else { return }
        told = (size, scale)
        loop.layoutChanged(size: size, scale: scale)
    }

    /// Visible is `.active`; occluded, or in no window, is `.background`. Written only when it changes.
    private func tellLifecycle() {
        guard let loop else { return }
        let next: Lifecycle = window?.occlusionState.contains(.visible) == true ? .active : .background
        if loop.lifecycle != next {
            loop.lifecycle = next
        }
    }
}
#endif
