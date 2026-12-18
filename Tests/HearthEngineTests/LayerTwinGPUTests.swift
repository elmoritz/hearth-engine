#if os(macOS)
import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// E-LAYER-1 on the catalogue (HE-146): `tiles-flat-layered`, the flat tile scene drawn from a ground layer, an
/// overlay layer and one loose tile, renders the bytes `tiles-flat` renders from loose tiles.
@Suite struct LayerTwinGPUTests {
    static func renderer(_ scene: HarnessScene, _ restrictions: GPURestrictions = .none) async throws -> OffscreenRenderer {
        let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
        try scene.load(into: renderer)
        return renderer
    }

    @Test(.requiresGPU) func `E-LAYER-1 tiles-flat-layered renders the bytes of tiles-flat`() async throws {
        let twin = try HarnessScene.tilesFlatLayered(), flat = try HarnessScene.tilesFlat()
        #expect(twin.target == flat.target && twin.frame(.zero).tiles.count == 1 && twin.frame(.zero).tileLayers.count == 1)
        for (restrictions, passes) in bothPassLayouts {
            let layered = try await Self.renderer(twin, restrictions), loose = try await Self.renderer(flat, restrictions)
            // The crossfade half way, at its target, a quarter on; at its ground (progress 0) and before time 0.
            for seconds in [0.0, 1, 2.5, 3, -1] {
                let time = EngineTime(seconds: seconds)
                let image = try twin.render(at: time, with: layered)
                let expected = try flat.render(at: time, with: loose)
                #expect(image.sha256 == expected.sha256, "at \(seconds) on \(passes) passes")
                #expect(layered.counters.renderPasses == passes && loose.counters.renderPasses == passes, "at \(seconds)")
                #expect(layered.counters.instances == loose.counters.instances, "at \(seconds): \(layered.counters) \(loose.counters)")
                #expect(twin.budget.holds(layered.counters), "at \(seconds): \(layered.counters)")
            }
        }
    }

    @Test(.requiresGPU) func `E-LAYER-1 control a twin without one overlay tile differs from tiles-flat`() async throws {
        let twin = try HarnessScene.tilesFlatLayered(), flat = try HarnessScene.tilesFlat()
        let layered = try await Self.renderer(twin), loose = try await Self.renderer(flat)
        let expected = try flat.render(at: .zero, with: loose)
        // The overlay layer rebuilt without its first tile, the rest of the frame as it is.
        var frame = twin.frame(.zero)
        let kept = HarnessScene.tilesFlatOverlaid.dropFirst().map { Tile(at: $0, fill: .color(HarnessScene.tilesFlatOverlay)) }
        let bounds = GridBounds(i: 0...HarnessScene.tilesFlatSide - 1, j: 0...HarnessScene.tilesFlatSide - 1)
        frame.overlayLayers = [try TileLayer(bounds: bounds).edit(setting: kept)]
        let image = try layered.render(frame, target: twin.target)
        #expect(image.sha256 != expected.sha256)
        let control = try GoldenCheck.control(image, against: expected, tier: .nearExact(.catalogue), breaking: "the twin without one overlay tile")
        #expect(control.passed, "\(control.summary)")
        // The whole twin passes the same comparison.
        let whole = try GoldenCheck.check(
            try twin.render(at: .zero, with: layered), against: expected, tier: .nearExact(.catalogue), name: "twin",
            artifactDirectory: FileManager.default.temporaryDirectory)
        #expect(whole.passed)
    }
}
#endif
