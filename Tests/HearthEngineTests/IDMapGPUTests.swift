import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// The id pass on the GPU: which drawable owns each pixel, held to the frame's own pixels (E-RPT-8).
@Suite struct IDMapGPUTests {
    static let clear = RGBA8(24, 32, 56)

    /// The ids of an id image, row by row.
    static func ids(_ image: PixelImage) -> [Int] {
        stride(from: 0, to: image.bytes.count, by: 4).map { offset in
            IDColor.id(of: RGBA8(image.bytes[offset], image.bytes[offset + 1], image.bytes[offset + 2], image.bytes[offset + 3]))
        }
    }

    static func soft() throws -> PixelImage {
        try TextureFixtures.premultiplied(try TextureFixtures.square(size: 8, margin: 2, color: .green))
    }

    @Test(.requiresGPU) func `E-RPT-8 ids survive the GPU exactly at every byte boundary`() async throws {
        let values: [UInt32] = [1, 255, 256, 65_535, 65_536, 16_777_215]
        let frame = FrameDescription(quads: values.indices.map { Quad(x: Float($0), y: 0, width: 1, height: 1, color: .red) })
        let target = RenderTarget(width: 7, height: 1)
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeCapturingRenderer(restrictions: restrictions)
            // A capture's counters are its frame's, as a render's are: the id pass adds none to them.
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let plan = try renderer.plan(frame, target: target)
            let captured = try renderer.backend.capture(plan, ids: values, target: target)
            #expect(Self.ids(captured.ids) == values.map { Int($0) } + [0])
            // An owned pixel is opaque in the id image, an unowned one cleared: 0 is no drawable's id.
            #expect(captured.ids[5, 0] == RGBA8(255, 255, 255, 255) && captured.ids[6, 0] == .clear)
            #expect(captured.image[0, 0] == .red && captured.image[6, 0] == .clear)
            // One id per draw, or nothing is encoded.
            #expect(throws: EngineError.gpuFailure("id buffer: 5 ids for 6 draws")) {
                _ = try renderer.backend.capture(plan, ids: Array(values.dropLast()), target: target)
            }
            #expect(throws: EngineError.gpuFailure("id buffer: 7 ids for 6 draws")) {
                _ = try renderer.backend.capture(plan, ids: values + [9], target: target)
            }
        }
    }

    @Test(.requiresGPU) func `E-RPT-8 an opaque quad owns its whole rectangle and a blended one only where it has alpha`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        try renderer.setTexture("soft", image: try Self.soft())
        let frame = FrameDescription(clearColor: Self.clear, quads: [
            Quad(x: 0, y: 0, width: 8, height: 8, texture: "soft"),
            Quad(x: 20, y: 0, width: 4, height: 8, color: RGBA8(0, 0, 0, 0)),
            Quad(x: 8, y: 0, width: 8, height: 8, texture: "soft", blend: .premultipliedOver),
            Quad(x: 16, y: 0, width: 4, height: 8, color: RGBA8(0, 0, 0, 0), blend: .premultipliedOver),
        ])
        let capture = try renderer.capture(frame, target: RenderTarget(width: 24, height: 8))
        let ids = Self.ids(capture.idImage)
        for y in 0..<8 {
            for x in 0..<24 {
                let inside = (10..<14).contains(x) && (2..<6).contains(y)
                // The opaque quads replace what is under them, transparent texels included; the blended ones own
                // the pixels their alpha reaches, which for a clear colour is none.
                let expected = x < 8 ? 1 : x < 16 ? (inside ? 3 : 0) : x < 20 ? 0 : 2
                #expect(ids[y * 24 + x] == expected, "(\(x), \(y))")
            }
        }
    }

    @Test(.requiresGPU) func `E-RPT-8 the id pass samples the level and the filter the frame samples`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeCapturingRenderer(restrictions: restrictions)
            // A capture's counters are its frame's, as a render's are: the id pass adds none to them.
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let all = TextureRegion(name: "all", x: 0, y: 0, width: 8, height: 8)
            // Two pages of two levels: one covered only at level 1, the other only at level 0.
            let deep = try TextureFixtures.flatLevels(width: 8, height: 8, levels: 2, regions: [all]) { $0 == 1 ? .white : .clear }
            let shallow = try TextureFixtures.flatLevels(width: 8, height: 8, levels: 2, regions: [all]) { $0 == 0 ? .white : .clear }
            _ = try await renderer.textures.load("deep", from: .bytes(deep))
            _ = try await renderer.textures.load("shallow", from: .bytes(shallow))
            // Drawn at half size, each sampling is of level 1: `deep` is there and `shallow` is not. At full
            // size it is the other way round.
            for (index, sampling) in [Sampling.nearest, .linear].enumerated() {
                let y = Float(index * 8)
                let frame = FrameDescription(clearColor: .clear, quads: [
                    Quad(x: 0, y: y, width: 4, height: 4, texture: "deep", region: "all", sampling: sampling, blend: .premultipliedOver),
                    Quad(x: 8, y: y, width: 4, height: 4, texture: "shallow", region: "all", sampling: sampling, blend: .premultipliedOver),
                    Quad(x: 16, y: y, width: 8, height: 8, texture: "deep", region: "all", sampling: sampling, blend: .premultipliedOver),
                    Quad(x: 24, y: y, width: 8, height: 8, texture: "shallow", region: "all", sampling: sampling, blend: .premultipliedOver),
                ])
                let capture = try renderer.capture(frame, target: RenderTarget(width: 32, height: 16))
                let ids = Self.ids(capture.idImage)
                for row in 0..<16 {
                    for x in 0..<32 {
                        let inside = row >= Int(y) && row < Int(y) + (x < 16 ? 4 : 8)
                        let expected = !inside ? 0 : x < 4 ? 1 : (24..<32).contains(x) ? 4 : 0
                        #expect(ids[row * 32 + x] == expected, "\(sampling) (\(x), \(row))")
                        // The map and the frame agree pixel for pixel: owned exactly where the alpha byte is set.
                        #expect((capture.image[x, row]?.a ?? 0 > 0) == (expected != 0), "\(sampling) (\(x), \(row))")
                    }
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-RPT-8 the id map names the topmost drawable`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        func sprite(_ x: Float, _ color: RGBA8) -> Sprite {
            Sprite(rect: PixelRect(x: x, y: 0, width: 8, height: 4), layers: [SpriteLayer(fill: .color(color))])
        }
        let frame = FrameDescription(clearColor: Self.clear, sprites: [sprite(0, .red), sprite(4, .green), sprite(6, .blue)])
        let capture = try renderer.capture(frame, target: RenderTarget(width: 16, height: 5))
        let ids = Self.ids(capture.idImage)
        for y in 0..<5 {
            for x in 0..<16 {
                let expected = y == 4 ? 0 : x < 4 ? 1 : x < 6 ? 2 : x < 14 ? 3 : 0
                #expect(ids[y * 16 + x] == expected, "(\(x), \(y))")
            }
        }
        #expect(capture.drawList.mapIDs == [1, 2, 3])
    }

    /// Flat sprites on textures of different silhouettes, overlapping, each its own colour.
    static func silhouettes(into renderer: OffscreenRenderer) throws -> (FrameDescription, [RGBA8], RenderTarget) {
        let textures: [(TextureID, PixelImage)] = [
            ("soft", try soft()),
            ("building", try TextureFixtures.premultiplied(try TextureFixtures.building(color: .white))),
            ("diamond", try SyntheticCorpus.numberedTile(3, projection: .diamond48x28)),
            ("wide", try SyntheticCorpus.numberedTile(1, projection: .diamond2to1)),
            ("frame", try TextureFixtures.image(width: 12, height: 12) { x, y in
                x < 3 || x >= 9 || y < 3 || y >= 9 ? RGBA8(255, 255, 255) : .clear
            }),
            ("flat", try SyntheticCorpus.flat(.white, width: 4, height: 4)),
        ]
        for (id, image) in textures {
            // A silhouette is exact only on binary alpha: every texel is covered or not.
            let binary = try TextureFixtures.image(width: image.width, height: image.height) { x, y in
                (image[x, y]?.a ?? 0) >= 128 ? .white : .clear
            }
            try renderer.setTexture(id, image: binary)
        }
        var sprites = [Sprite]()
        var colors = [RGBA8]()
        var rng = SplitMix64(seed: 8)
        for index in 0..<24 {
            let (id, image) = textures[index % textures.count]
            let color = RGBA8(UInt8(40 + index * 8), UInt8(250 - index * 9), UInt8(index % 2 == 0 ? 30 : 220))
            colors.append(color)
            let scale: Float = image.width > 64 ? 0.25 : 1
            sprites.append(Sprite(
                rect: PixelRect(
                    x: Float(Int.random(in: -6...100, using: &rng)), y: Float(Int.random(in: -6...60, using: &rng)),
                    width: Float(image.width) * scale, height: Float(image.height) * scale),
                layers: [SpriteLayer(fill: .texture(id))], mode: .silhouette(color)))
        }
        return (FrameDescription(clearColor: clear, sprites: sprites), colors, RenderTarget(width: 128, height: 72))
    }

    /// The pixels where the image does not show the colour of the drawable the id map names (the clear colour
    /// where it names none).
    static func disagreements(_ capture: FrameCapture, colors: [RGBA8]) -> Int {
        var wrong = 0
        for (pixel, id) in Self.ids(capture.idImage).enumerated() {
            let expected = id == 0 ? clear : id <= colors.count ? colors[id - 1] : RGBA8.magenta
            if capture.image[pixel % capture.image.width, pixel / capture.image.width] != expected {
                wrong += 1
            }
        }
        return wrong
    }

    @Test(.requiresGPU) func `E-RPT-8 the id map names the drawable whose colour the image shows`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeCapturingRenderer(restrictions: restrictions)
            // A capture's counters are its frame's, as a render's are: the id pass adds none to them.
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let (frame, colors, target) = try Self.silhouettes(into: renderer)
            // One batch of six pages.
            let whole = try renderer.capture(frame, target: target)
            #expect(whole.drawList.batches.count == 1 && whole.drawList.batches[0].textures.count == 6)
            #expect(Self.disagreements(whole, colors: colors) == 0)
            // The same frame split wherever a third page would join a draw.
            var options = RenderOptions()
            options.controls.batchTextures = 2
            let split = try renderer.capture(frame, target: target, options: options)
            #expect(split.drawList.batches.count > 4)
            #expect(Self.disagreements(split, colors: colors) == 0)
            #expect(split.image == whole.image && split.idImage == whole.idImage)
            // The map is not trivially empty: most drawables own pixels, and some pixels are nobody's.
            let owners = Set(Self.ids(whole.idImage))
            #expect(owners.contains(0) && owners.count > 12)
        }
    }

    @Test(.requiresGPU) func `E-RPT-8 an id buffer shifted by one draw is caught by the image`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        let (frame, colors, target) = try Self.silhouettes(into: renderer)
        var options = RenderOptions()
        options.controls.idShift = 1
        let shifted = try renderer.capture(frame, target: target, options: options)
        // Every id is still a drawable's, so the legend check cannot see it; the image can.
        #expect(Set(Self.ids(shifted.idImage)).isSubset(of: Set(0...colors.count)))
        #expect(Self.disagreements(shifted, colors: colors) > 100)
        // And the image itself is the unshifted frame's.
        #expect(shifted.image == (try renderer.capture(frame, target: target).image))
    }

    @Test(.requiresGPU) func `E-RPT-8 the id pass is the same in both pass layouts`() async throws {
        let single = try await HarnessGPU.makeCapturingRenderer()
        let two = try await HarnessGPU.makeCapturingRenderer(restrictions: .floor)
        #expect(single.capabilities.passLayout == .singlePass && two.capabilities.passLayout == .twoPass)
        #expect(single.counters.pipelinesCreated == 18 && two.counters.pipelinesCreated == 12)
        #expect(single.backend.pipelineKeys == Set(PipelineKey.precompiled(layout: .singlePass, idMap: true)))
        #expect(two.backend.pipelineKeys == Set(PipelineKey.precompiled(layout: .twoPass, idMap: true)))
        for scene in try HarnessScene.catalogue() {
            try scene.load(into: single)
            try scene.load(into: two)
            for time in [0, 1.3] {
                let frame = scene.frame(EngineTime(seconds: time))
                let a = try single.capture(frame, target: scene.target)
                let b = try two.capture(frame, target: scene.target)
                #expect(a.idImage == b.idImage && a.drawList == b.drawList, "\(scene.name) at \(time)")
                #expect(Set(Self.ids(a.idImage)).count > 1, "\(scene.name) at \(time)")
            }
        }
        #expect(single.counters.pipelinesCreated == 18 && two.counters.pipelinesCreated == 12)
    }

    @Test(.requiresGPU) func `E-RPT-8 a capture leaves the frame as it was`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeCapturingRenderer(restrictions: restrictions)
            // A capture's counters are its frame's, as a render's are: the id pass adds none to them.
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for scene in try HarnessScene.catalogue() {
                try scene.load(into: renderer)
                for format in [PixelFormat.rgba8Unorm, .bgra8Unorm] {
                    let target = RenderTarget(width: scene.target.width, height: scene.target.height, format: format)
                    let frame = scene.frame(EngineTime(seconds: 0.5))
                    let rendered = try renderer.render(frame, target: target)
                    let counters = renderer.counters
                    let capture = try renderer.capture(frame, target: target)
                    #expect(capture.image == rendered, "\(scene.name) \(format)")
                    #expect(capture.counters == counters && renderer.counters == counters, "\(scene.name) \(format)")
                    #expect(scene.budget.holds(capture.counters))
                    #expect(capture.idImage.width == target.width && capture.idImage.height == target.height)
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-RPT-8 a capture records its use as a render does`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        try renderer.setTexture("soft", image: try Self.soft())
        try renderer.setTexture("other", image: try Self.soft())
        // An earlier frame drew "other": a purge of the unused takes it once a frame leaves it out (E-MEM-6).
        _ = try renderer.render(
            FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: "other")]), target: RenderTarget(width: 4, height: 4))
        #expect(renderer.textures.registry.lastUsed == ["other"])
        let frame = FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: "soft")])
        let capture = try renderer.capture(frame, target: RenderTarget(width: 4, height: 4))
        #expect(renderer.textures.registry.lastUsed == ["soft"])
        #expect(capture.drawList == (try DrawList(frame: frame, target: RenderTarget(width: 4, height: 4), textures: renderer.textures)))
        renderer.textures.purge(.unused)
        #expect(renderer.textures.info("soft") != nil && renderer.textures.info("other") == nil)
    }

    @Test(.requiresGPU) func `E-RPT-8 a renderer without the id stage refuses a capture`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            let layout = renderer.capabilities.passLayout
            // The frame drawn after the refused capture is the one counted.
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let warmed = renderer.counters
            #expect(throws: EngineError.gpuFailure("pipeline solidID/opaque/\(layout)/ids was not built at warm-up")) {
                _ = try renderer.capture(FrameDescription(quads: [Quad(x: 0, y: 0, width: 1, height: 1, color: .red)]), target: RenderTarget(width: 2, height: 2))
            }
            // Nothing was built and nothing was encoded; the renderer still draws.
            #expect(renderer.counters == warmed)
            #expect(try renderer.render(FrameDescription(clearColor: .red), target: RenderTarget(width: 1, height: 1))[0, 0] == .red)
        }
    }

    @Test(.requiresGPU) func `E-RPT-8 the map of the empty frame is all zero`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer()
        let capture = try renderer.capture(FrameDescription(clearColor: Self.clear), target: RenderTarget(width: 5, height: 3))
        #expect(Self.ids(capture.idImage) == [Int](repeating: 0, count: 15))
        #expect(capture.idImage == (try PixelImage(width: 5, height: 3, filledWith: .clear)))
        #expect(capture.image == (try PixelImage(width: 5, height: 3, filledWith: Self.clear)))
        #expect(capture.drawList.drawables.isEmpty && capture.drawList.draws.isEmpty && capture.drawList.batches.isEmpty)
        // A frame whose drawables all draw nothing is as empty to the map.
        let nothing = FrameDescription(quads: [Quad(x: 0, y: 0, width: 0, height: 3, color: .red)])
        let empty = try renderer.capture(nothing, target: RenderTarget(width: 5, height: 3))
        #expect(Self.ids(empty.idImage) == [Int](repeating: 0, count: 15) && empty.drawList.drawables.count == 1)
    }

    @Test(.requiresGPU) func `E-RPT-8 a refused frame is refused by a capture before any id is written`() async throws {
        let renderer = try await HarnessGPU.makeCapturingRenderer(restrictions: .floor)
        #expect(throws: EngineError.missingTexture("nowhere")) {
            _ = try renderer.capture(FrameDescription(quads: [Quad(x: 0, y: 0, width: 1, height: 1, texture: "nowhere")]), target: RenderTarget(width: 2, height: 2))
        }
        // The device's own limit holds for a capture as for a render.
        #expect(throws: EngineError.invalidTargetSize(width: 8193, height: 1)) {
            _ = try renderer.capture(FrameDescription(), target: RenderTarget(width: 8193, height: 1))
        }
    }
}
