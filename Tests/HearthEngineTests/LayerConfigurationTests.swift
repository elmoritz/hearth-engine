import CoreGraphics
import Foundation
import HearthHarness
import Metal
import QuartzCore
import Testing

@testable import HearthEngine

/// The layer the engine draws into: its configuration as a frozen snapshot, no extended range, and what the tag
/// the engine sets means on a wide-gamut display.
@MainActor
@Suite struct LayerConfigurationTests {
    /// The snapshot, written out. A change of the engine's configuration has to change this literal too.
    static let frozen = LayerConfiguration(
        pixelFormat: .bgra8Unorm, colorSpaceName: "kCGColorSpaceSRGB", wantsExtendedDynamicRange: false,
        framebufferOnly: true, maximumDrawableCount: 3, contentsGravity: "topLeft", presentsWithTransaction: false)

    /// A layer set the way a host might have left it: everything the engine cares about is different.
    static func hostLayer(colorSpace: CFString? = CGColorSpace.displayP3) -> CAMetalLayer {
        let layer = CAMetalLayer()
        layer.pixelFormat = .rgba16Float
        layer.colorspace = colorSpace.flatMap { CGColorSpace(name: $0) }
        layer.wantsExtendedDynamicRangeContent = true
        layer.framebufferOnly = false
        layer.maximumDrawableCount = 2
        layer.contentsGravity = .resizeAspect
        layer.presentsWithTransaction = true
        return layer
    }

    // MARK: E-COL-3

    @Test func `E-COL-3 a configured layer matches the frozen snapshot`() {
        #expect(LayerConfiguration.engine == Self.frozen)
        let layer = CAMetalLayer()
        LayerConfiguration.engine.apply(to: layer)
        #expect(LayerConfiguration(snapshotOf: layer) == Self.frozen)
        // The catalogue's five, read from the layer itself.
        #expect(layer.pixelFormat == .bgra8Unorm)
        #expect(layer.colorspace?.name == CGColorSpace.sRGB)
        #expect(!layer.wantsExtendedDynamicRangeContent)
        #expect(layer.framebufferOnly)
        #expect(layer.maximumDrawableCount == 3)
        #expect(layer.contentsGravity == .topLeft && !layer.presentsWithTransaction)
    }

    @Test(.requiresGPU) func `E-COL-3 the configuration holds after layout changes and frames`() throws {
        let layer = CAMetalLayer()
        let surface = MetalLayerSurface(layer: layer, device: try #require(HarnessGPU.current.device))
        #expect(LayerConfiguration(snapshotOf: layer) == Self.frozen)
        let rig = LoopRig(layout: false)
        let loop = FrameLoop(
            link: rig.link, layer: surface, submitter: rig.submitter, source: rig.source,
            configuration: FrameLoopConfiguration(idiom: .mac), info: nil, events: { _ in })
        for (index, (points, scale)) in LoopGPUTests.layouts.enumerated() {
            loop.layoutChanged(size: points, scale: scale)
            rig.link.fire()
            rig.submitter.completeAll()
            #expect(rig.submitter.submitted.count == index + 1)
            #expect(LayerConfiguration(snapshotOf: layer) == Self.frozen)
            #expect(try #require(surface.nextDrawable()).pixelWidth > 0)
            #expect(LayerConfiguration(snapshotOf: layer) == Self.frozen)
        }
        loop.lifecycle = .background
        loop.lifecycle = .active
        loop.invalidate()
        #expect(LayerConfiguration(snapshotOf: layer) == Self.frozen)
    }

    @Test func `E-COL-3 control changing any one property fails the snapshot`() {
        let changes: [(String, (CAMetalLayer) -> Void)] = [
            ("pixelFormat", { $0.pixelFormat = .bgra8Unorm_srgb }),
            ("colorspace", { $0.colorspace = CGColorSpace(name: CGColorSpace.displayP3) }),
            ("colorspace nil", { $0.colorspace = nil }),
            ("EDR", { $0.wantsExtendedDynamicRangeContent = true }),
            ("framebufferOnly", { $0.framebufferOnly = false }),
            ("maximumDrawableCount", { $0.maximumDrawableCount = 2 }),
            ("contentsGravity", { $0.contentsGravity = .resize }),
            ("presentsWithTransaction", { $0.presentsWithTransaction = true }),
        ]
        for (name, change) in changes {
            let layer = CAMetalLayer()
            LayerConfiguration.engine.apply(to: layer)
            #expect(LayerConfiguration(snapshotOf: layer) == Self.frozen)
            change(layer)
            #expect(LayerConfiguration(snapshotOf: layer) != Self.frozen, "\(name)")
            // Only that one field differs: the snapshot reads each property from its own place.
            var expected = Self.frozen
            switch name {
            case "pixelFormat": expected.pixelFormat = .bgra8Unorm_srgb
            case "colorspace": expected.colorSpaceName = CGColorSpace.displayP3 as String
            case "colorspace nil": expected.colorSpaceName = nil
            case "EDR": expected.wantsExtendedDynamicRange = true
            case "framebufferOnly": expected.framebufferOnly = false
            case "maximumDrawableCount": expected.maximumDrawableCount = 2
            case "contentsGravity": expected.contentsGravity = "resize"
            default: expected.presentsWithTransaction = true
            }
            #expect(LayerConfiguration(snapshotOf: layer) == expected, "\(name)")
        }
    }

    @Test func `E-COL-3 a layer the host configured otherwise is brought to the snapshot`() {
        for colorSpace in [CGColorSpace.displayP3, nil, CGColorSpace.sRGB] as [CFString?] {
            let layer = Self.hostLayer(colorSpace: colorSpace)
            #expect(LayerConfiguration(snapshotOf: layer) != Self.frozen)
            LayerConfiguration.engine.apply(to: layer)
            #expect(LayerConfiguration(snapshotOf: layer) == Self.frozen)
        }
        // A configuration is a value: applying another one writes every field of it, a nil colour space included.
        var other = Self.frozen
        other.colorSpaceName = nil
        other.maximumDrawableCount = 2
        other.framebufferOnly = false
        other.contentsGravity = CALayerContentsGravity.center.rawValue
        other.presentsWithTransaction = true
        let layer = CAMetalLayer()
        LayerConfiguration.engine.apply(to: layer)
        other.apply(to: layer)
        #expect(LayerConfiguration(snapshotOf: layer) == other && layer.colorspace == nil)
    }

    @Test func `E-COL-3 the drawable format is one the pipelines are warmed for`() {
        #expect(LayerConfiguration.drawableFormat == .bgra8Unorm)
        #expect(LayerConfiguration.engine.pixelFormat == LayerConfiguration.drawableFormat.metal)
        #expect(MetalFrameSubmitter.drawableFormat == LayerConfiguration.drawableFormat)
        #expect(PipelineKey.targetFormats.contains(LayerConfiguration.drawableFormat))
        #expect(LayerConfiguration.drawableFormat.isEightBit)
    }

    // MARK: E-COL-4

    @Test func `E-COL-4 EDR is off and the output is tagged sRGB`() {
        let layer = CAMetalLayer()
        LayerConfiguration.engine.apply(to: layer)
        #expect(!layer.wantsExtendedDynamicRangeContent)
        #expect(layer.colorspace?.name == CGColorSpace.sRGB)
        #expect(layer.pixelFormat == .bgra8Unorm)
        #expect(!LayerConfiguration.engine.wantsExtendedDynamicRange)
        #expect(LayerConfiguration.engine.colorSpaceName == CGColorSpace.sRGB as String)
    }

    @Test(.requiresGPU) func `E-COL-4 a layer handed over with EDR on and a P3 colour space ends with EDR off and sRGB`() throws {
        let layer = Self.hostLayer()
        #expect(layer.wantsExtendedDynamicRangeContent && layer.colorspace?.name == CGColorSpace.displayP3)
        _ = MetalLayerSurface(layer: layer, device: try #require(HarnessGPU.current.device))
        #expect(!layer.wantsExtendedDynamicRangeContent)
        #expect(layer.colorspace?.name == CGColorSpace.sRGB)
        #expect(layer.pixelFormat == .bgra8Unorm)
        #expect(LayerConfiguration(snapshotOf: layer) == Self.frozen)
    }

    // MARK: E-COL-6

    /// Linear sRGB to linear Display P3 (both D65): the product of the two standards' RGB-to-XYZ matrices.
    static let sRGBToP3: [[Double]] = [
        [0.8224621, 0.1775380, 0.0000000],
        [0.0331941, 0.9668058, 0.0000000],
        [0.0170827, 0.0723974, 0.9105199],
    ]

    /// An sRGB colour in Display P3, by the matrix. Display P3 uses the sRGB transfer function.
    static func analyticP3(_ color: RGBA8) -> [Double] {
        let linear = [color.r, color.g, color.b].map { ColorMathTests.decode(Double($0) / 255) }
        return sRGBToP3.map { row in
            ColorMathTests.encode(min(1, max(0, row[0] * linear[0] + row[1] * linear[1] + row[2] * linear[2])))
        }
    }

    /// What a pixel of a layer tagged `tag` is in Display P3, as the system converts it. A layer needs a tag to be
    /// converted at all: a missing one fails the test that asked.
    static func systemP3(_ pixel: RGBA8, tag: String?) throws -> [Double] {
        let components = [pixel.r, pixel.g, pixel.b].map { CGFloat($0) / 255 } + [1]
        let name = try #require(tag)
        let source = try #require(CGColorSpace(name: name as CFString))
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let color = try #require(CGColor(colorSpace: source, components: components))
        let converted = try #require(color.converted(to: p3, intent: .defaultIntent, options: nil)?.components)
        return converted.dropLast().map(Double.init)
    }

    /// The catalogue's numbers for sRGB red in Display P3.
    static let redInP3 = [0.9175, 0.2003, 0.1386]

    static func close(_ a: [Double], _ b: [Double], _ tolerance: Double = 0.001) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= tolerance }
    }

    /// Red as the pipeline writes it into a target of the drawable's format, drawn as a colour and as a texel.
    static func renderedReds() async throws -> [RGBA8] {
        let renderer = try await HarnessGPU.makeRenderer()
        try renderer.setTexture("red", image: try PixelImage(width: 2, height: 2, filledWith: .red))
        let frame = FrameDescription(clearColor: .black, quads: [
            Quad(x: 0, y: 0, width: 2, height: 2, color: .red), Quad(x: 2, y: 0, width: 2, height: 2, texture: "red"),
        ])
        let image = try renderer.render(frame, target: RenderTarget(width: 4, height: 2, format: LayerConfiguration.drawableFormat))
        return [try #require(image[0, 0]), try #require(image[3, 1])]
    }

    @Test(.requiresGPU) func `E-COL-6 sRGB red through the pipeline reads as sRGB red in Display P3`() async throws {
        for pixel in try await Self.renderedReds() {
            #expect(pixel == .red)
            let p3 = try Self.systemP3(pixel, tag: LayerConfiguration.engine.colorSpaceName)
            #expect(Self.close(p3, Self.redInP3), "\(p3)")
            #expect(!Self.close(p3, [1, 0, 0]))
        }
        #expect(Self.close(Self.analyticP3(.red), Self.redInP3, 0.0001))
    }

    @Test(.requiresGPU) func `E-COL-6 control output tagged Display P3 reads as P3 red`() async throws {
        for pixel in try await Self.renderedReds() {
            let p3 = try Self.systemP3(pixel, tag: CGColorSpace.displayP3 as String)
            #expect(Self.close(p3, [1, 0, 0]))
            #expect(!Self.close(p3, Self.redInP3))
        }
    }

    @Test func `E-COL-6 a configuration without a colour space leaves the layer untagged and the engine's is tagged`() {
        // What is observed here is the layer, not the display: a nil name is written and read back as nil (the
        // state the documentation calls not colour-matched), and the engine's configuration never leaves it so.
        var untagged = LayerConfiguration.engine
        untagged.colorSpaceName = nil
        let layer = CAMetalLayer()
        LayerConfiguration.engine.apply(to: layer)
        #expect(layer.colorspace?.name == CGColorSpace.sRGB)
        untagged.apply(to: layer)
        #expect(layer.colorspace == nil && LayerConfiguration(snapshotOf: layer).colorSpaceName == nil)
        #expect(LayerConfiguration(snapshotOf: layer) == untagged)
        LayerConfiguration.engine.apply(to: layer)
        #expect(LayerConfiguration(snapshotOf: layer).colorSpaceName == CGColorSpace.sRGB as String)
    }

    @Test func `E-COL-6 green, blue, white and black convert as the analytic matrix says`() throws {
        let tag = LayerConfiguration.engine.colorSpaceName
        #expect(Self.close(try Self.systemP3(.green, tag: tag), Self.analyticP3(.green)))
        #expect(Self.close(try Self.systemP3(.blue, tag: tag), Self.analyticP3(.blue)))
        #expect(Self.close(try Self.systemP3(.white, tag: tag), [1, 1, 1]))
        #expect(Self.close(try Self.systemP3(.black, tag: tag), [0, 0, 0]))
        // The matrix itself: each row sums to 1 (white stays white), and the primaries are where the standards
        // put them.
        #expect(Self.close(Self.analyticP3(.white), [1, 1, 1], 0.0001) && Self.analyticP3(.black) == [0, 0, 0])
        #expect(Self.close(Self.analyticP3(.green), [0.4584, 0.9853, 0.2983]))
        #expect(Self.close(Self.analyticP3(.blue), [0, 0, 0.9596]))
    }

    @Test func `E-COL-6 the system conversion agrees with the analytic sRGB to P3 matrix`() throws {
        let tag = LayerConfiguration.engine.colorSpaceName
        for color in SyntheticCorpus.swatches {
            let system = try Self.systemP3(color, tag: tag)
            #expect(Self.close(system, Self.analyticP3(color)), "\(color): \(system)")
        }
    }
}
