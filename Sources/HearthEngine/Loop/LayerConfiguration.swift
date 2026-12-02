import Metal
import QuartzCore

/// Everything the engine sets on the host's `CAMetalLayer`, as one value (E-COL-3).
///
/// `engine` is the configuration, written once by `MetalLayerSurface`; `init(snapshotOf:)` reads a layer back, so
/// a test can hold the layer to the frozen value and see any change. The colour settings are explicit because the
/// defaults are not safe: a nil colour space means "not colour-matched", and the drawable's bytes are sRGB-encoded
/// by the final stage, so the layer is tagged sRGB and the system converts for a wider display
/// (`research/engine-pitfalls.md` 2.9, 2.10; E-COL-6). No extended range and no wide colour in v1 (D11).
struct LayerConfiguration: Sendable, Equatable {
    /// The drawable's format: 8-bit, not `_srgb`, because the final stage encodes (and later dithers) itself.
    /// D1 also allows 10 bits; that waits for banding evidence (E-QUAL-7).
    static let drawableFormat = PixelFormat.bgra8Unorm

    var pixelFormat: MTLPixelFormat
    /// The name of the layer's colour space, or nil for a layer that is not colour-matched.
    var colorSpaceName: String?
    var wantsExtendedDynamicRange: Bool
    var framebufferOnly: Bool
    var maximumDrawableCount: Int
    /// `.topLeft` keeps old contents unscaled while a resize is pending (pitfall 2.18).
    var contentsGravity: String
    var presentsWithTransaction: Bool

    /// The configuration of every layer the engine draws into.
    static let engine = LayerConfiguration(
        pixelFormat: drawableFormat.metal, colorSpaceName: CGColorSpace.sRGB as String, wantsExtendedDynamicRange: false,
        framebufferOnly: true, maximumDrawableCount: 3, contentsGravity: CALayerContentsGravity.topLeft.rawValue,
        presentsWithTransaction: false)

    @MainActor
    func apply(to layer: CAMetalLayer) {
        layer.pixelFormat = pixelFormat
        layer.colorspace = colorSpaceName.flatMap { CGColorSpace(name: $0 as CFString) }
        layer.wantsExtendedDynamicRangeContent = wantsExtendedDynamicRange
        layer.framebufferOnly = framebufferOnly
        layer.maximumDrawableCount = maximumDrawableCount
        layer.contentsGravity = CALayerContentsGravity(rawValue: contentsGravity)
        layer.presentsWithTransaction = presentsWithTransaction
    }
}

extension LayerConfiguration {
    /// What `layer` is set to now.
    @MainActor
    init(snapshotOf layer: CAMetalLayer) {
        self.init(
            pixelFormat: layer.pixelFormat, colorSpaceName: layer.colorspace?.name as String?,
            wantsExtendedDynamicRange: layer.wantsExtendedDynamicRangeContent, framebufferOnly: layer.framebufferOnly,
            maximumDrawableCount: layer.maximumDrawableCount, contentsGravity: layer.contentsGravity.rawValue,
            presentsWithTransaction: layer.presentsWithTransaction)
    }
}
