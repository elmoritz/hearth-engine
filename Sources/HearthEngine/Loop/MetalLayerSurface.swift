import Metal
import QuartzCore

/// The host's `CAMetalLayer`, configured once for the engine (E-PASS-1, E-LIFE-4, E-COL-3).
@MainActor
final class MetalLayerSurface: DrawableLayer {
    let layer: CAMetalLayer

    init(layer: CAMetalLayer, device: MTLDevice) {
        self.layer = layer
        MetalLayerSurface.configure(layer, device: device)
    }

    /// The device, and the settings of `LayerConfiguration.engine`: the drawable is only rendered to
    /// (`framebufferOnly`), three drawables at most, old contents never scaled while a resize is pending, tagged
    /// sRGB, no extended range. Whatever the host had set is overwritten.
    static func configure(_ layer: CAMetalLayer, device: MTLDevice) {
        layer.device = device
        LayerConfiguration.engine.apply(to: layer)
    }

    var drawableSize: CGSize {
        get { layer.drawableSize }
        set { layer.drawableSize = newValue }
    }

    func nextDrawable() -> (any FrameDrawable)? {
        layer.nextDrawable().map(MetalDrawable.init)
    }

    #if HEARTH_DEBUG_REPORT
    /// The layer's own flag, which the loop clears while it records (HE-89).
    var framebufferOnly: Bool {
        get { layer.framebufferOnly }
        set { layer.framebufferOnly = newValue }
    }
    #endif
}

/// A drawable backed by a `CAMetalDrawable`: what `MetalFrameSubmitter` renders into and presents. The submitter
/// registers the presented handler through `addPresentedHandler`, so a test can wrap a real drawable and see it.
@MainActor
protocol MetalBackedDrawable: FrameDrawable {
    var drawable: CAMetalDrawable { get }
}

/// A `CAMetalDrawable` as the loop sees it.
@MainActor
final class MetalDrawable: MetalBackedDrawable {
    let drawable: CAMetalDrawable

    init(_ drawable: CAMetalDrawable) {
        self.drawable = drawable
    }

    var pixelWidth: Int { drawable.texture.width }
    var pixelHeight: Int { drawable.texture.height }

    func addPresentedHandler(_ handler: @escaping @Sendable (Double) -> Void) {
        drawable.addPresentedHandler { shown in handler(shown.presentedTime) }  // cov:allow - the closure runs when Metal reports the presented drawable, on a layer that is on a display; no test layer is
    }
}
