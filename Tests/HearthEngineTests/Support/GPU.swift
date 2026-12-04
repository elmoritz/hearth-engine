import HearthEngine
import HearthHarness
import Testing

extension Trait where Self == ConditionTrait {
    /// A GPU test: without a Metal device it reports skipped, never passed and never failed (E-HAR-5).
    static var requiresGPU: Self { requiresGPU(HarnessGPU.current) }

    /// The trait for a given answer of the device probe, so the skip itself can be tested.
    static func requiresGPU(_ availability: HarnessGPU.Availability) -> Self {
        .enabled(if: availability.isAvailable, "no Metal device: skipped, which is not passed (E-PROOF-2)")
    }
}

/// The exact comparison every analytic readback test uses, so its negative control exercises the same code.
func matchesExactly(_ actual: PixelImage, _ expected: PixelImage) throws -> Bool {
    try NearExact.compare(actual, expected, tolerance: .exact).passed
}

/// The two pass layouts a golden comparison is made on, each with the render passes a frame must take on it
/// (E-PASS-2: 1 on the reference path, 2 on the fallback). A test that iterates this asserts
/// `renderer.counters.renderPasses == layout.passes` after its renders (HE-82): without restrictions a device whose
/// framebuffer-fetch probe fails takes the fallback too, and the pixels of the two layouts do not tell them apart.
let bothPassLayouts: [(restrictions: GPURestrictions, passes: Int)] = [(.none, 1), (.floor, 2)]

/// An image built pixel by pixel in the test: the analytic expectation.
func expectedImage(width: Int, height: Int, clear: RGBA8 = .clear, _ pixel: (Int, Int) -> RGBA8?) throws -> PixelImage {
    var image = try PixelImage(width: width, height: height, filledWith: clear)
    for y in 0..<height {
        for x in 0..<width {
            if let color = pixel(x, y) {
                image.set(x: x, y: y, to: color)
            }
        }
    }
    return image
}
