import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-LAYER-8, -9 and -10 on a real device, in the single pass and the two-pass fallback: an overlay layer's
/// colours over E-TILE-1's numbered ground match the colour composited over the ground here, two layers show the
/// second over the first, and the ground's pixels are the bytes a frame without overlays has. Every expectation is
/// computed in the test; no image is stored.
@Suite struct OverlayGPUTests {
    typealias Tiles = TileGPUTests
    typealias Plans = OverlayPlanTests

    /// `colours`, bottom first, drawn over `ground` as the engine draws them: premultiplied over in linear light,
    /// without rounding between two of them, encoded once. For one colour it is `RGBA8.composited(over:)`.
    static func stacked(_ colours: [RGBA8], over ground: RGBA8) -> RGBA8 {
        var linear = [ground.r, ground.g, ground.b].map { SRGB.linear(fromByte: $0) }
        var alpha = Float(ground.a) / 255
        for colour in colours {
            let rest = 1 - Float(colour.a) / 255
            let source = [colour.r, colour.g, colour.b].map { SRGB.linear(fromByte: $0) }
            linear = zip(source, linear).map { $0 + rest * $1 }
            alpha = Float(colour.a) / 255 + rest * alpha
        }
        return RGBA8(
            SRGB.byte(fromLinear: linear[0]), SRGB.byte(fromLinear: linear[1]), SRGB.byte(fromLinear: linear[2]),
            UInt8((alpha * 255).rounded()))
    }

    /// The consumer's colour on tile `number` of the 3x3 map: valid, blocked and out of range at their alphas, one
    /// opaque, one with nothing in it, and three tiles without any.
    static func colour(_ number: Int) -> RGBA8? {
        switch number {
        case 0: Plans.valid
        case 1: Plans.blocked
        case 2: Plans.outOfRange
        case 4: RGBA8(40, 200, 80)
        case 6: .clear
        case 8: RGBA8(220, 40, 40, 204).premultiplied()
        default: nil
        }
    }

    /// A layer holding `fill(number)` on each tile of the 3x3 map that has one.
    static func layer(_ fill: (Int) -> Quad.Fill?) throws -> TileLayer.Snapshot {
        try LayerPlanTests.snapshot((0..<9).compactMap { number in
            fill(number).map { Tile(at: LatticePoint(i: number % 3, j: number / 3), fill: $0) }
        })
    }

    static func colours(_ colour: @escaping (Int) -> RGBA8?) throws -> TileLayer.Snapshot {
        try layer { number in colour(number).map { .color($0) } }
    }

    /// E-TILE-1's numbered map: the ground of every test here.
    static func ground(_ kind: CorpusProjection) throws -> FrameDescription {
        try Tiles.numbered(kind) { at, number in Tile(at: at, fill: .texture(Tiles.tileTexture(number, kind))) }
    }

    /// Whether a tile's pixels must match exactly: it carries nothing, nothing visible, or an opaque colour.
    static func exact(_ colour: RGBA8?) -> Bool {
        colour.map { $0.a == 0 || $0.a == 255 } ?? true
    }

    // MARK: E-LAYER-8

    @Test(.requiresGPU) func `E-LAYER-8 valid and blocked colours match the colour composited over the ground`() async throws {
        #expect(Self.stacked([Plans.valid], over: RGBA8(90, 120, 30)) == Plans.valid.composited(over: RGBA8(90, 120, 30)))
        for layout in bothPassLayouts {
            let renderer = try await Tiles.numberedRenderer(layout.restrictions)
            for kind in CorpusProjection.allCases {
                let images = try Tiles.numberedImages(kind)
                var frame = try Self.ground(kind)
                let plain = try renderer.render(frame, target: Tiles.target)
                frame.overlayLayers = [try Self.colours(Self.colour)]
                // Each colour over the ground, composited here in linear light, on the tiles that carry one.
                var blended = 0
                let expected = try Tiles.reference(kind) { number, x, y in
                    let below = try #require(images[number][x, y])
                    guard let colour = Self.colour(number) else { return below }
                    if !Self.exact(colour) { blended += 1 }
                    return Self.stacked([colour], over: below)
                }
                #expect(blended > 1500, "\(kind): \(blended)")
                let image = try renderer.render(frame, target: Tiles.target)
                // Within one step where a colour is blended; the ground, the opaque colour and the tile with
                // nothing in it bit for bit.
                #expect(try Tiles.matches(image, expected.image, kind: kind) { Self.exact(Self.colour($0)) }, "\(kind) \(layout.restrictions)")
                #expect(try !matchesExactly(image, plain))
                // Nine grounds, then six overlay tiles: two draws and the final stage.
                #expect(renderer.counters.draws == 3 && renderer.counters.instances == 15 && renderer.counters.renderPasses == layout.passes)
            }
        }
    }

    @Test(.requiresGPU) func `E-LAYER-8 an overlay layer renders the pixels of the same colours as loose tile overlays`() async throws {
        for layout in bothPassLayouts {
            let renderer = try await Tiles.numberedRenderer(layout.restrictions)
            for kind in CorpusProjection.allCases {
                var layered = try Self.ground(kind)
                layered.overlayLayers = [try Self.colours(Self.colour)]
                let loose = try Tiles.numbered(kind) { at, number in
                    Tile(at: at, fill: .texture(Tiles.tileTexture(number, kind)), overlay: Self.colour(number).map { .color($0) })
                }
                let image = try renderer.render(layered, target: Tiles.target)
                #expect(try matchesExactly(image, try renderer.render(loose, target: Tiles.target)), "\(kind) \(layout.restrictions)")
                #expect(renderer.counters.renderPasses == layout.passes)
                // And it is not the ground alone.
                #expect(try !matchesExactly(image, try renderer.render(try Self.ground(kind), target: Tiles.target)))
            }
        }
    }

    @Test(.requiresGPU) func `E-LAYER-8 a textured overlay tile matches its texture composited over the ground`() async throws {
        for layout in bothPassLayouts {
            let renderer = try await Tiles.numberedRenderer(layout.restrictions)
            for kind in CorpusProjection.allCases {
                let images = try Tiles.numberedImages(kind)
                let overlay = try Tiles.overlayImage(kind)
                try renderer.setTexture(Tiles.overlayTexture, image: overlay)
                var frame = try Self.ground(kind)
                frame.overlayLayers = [try Self.layer { Tiles.carries($0) ? .texture(Tiles.overlayTexture) : nil }]
                var blended = 0
                let expected = try Tiles.reference(kind) { number, x, y in
                    let below = try #require(images[number][x, y])
                    guard Tiles.carries(number) else { return below }
                    let above = try #require(overlay[x, y])
                    if above.a == 128 { blended += 1 }
                    return above.composited(over: below)
                }
                #expect(blended > 500, "\(kind)")
                let image = try renderer.render(frame, target: Tiles.target)
                #expect(try Tiles.matches(image, expected.image, kind: kind) { !Tiles.carries($0) }, "\(kind) \(layout.restrictions)")
                #expect(renderer.counters.draws == 3 && renderer.counters.instances == 13 && renderer.counters.renderPasses == layout.passes)
            }
        }
    }

    @Test(.requiresGPU) func `E-LAYER-8 alpha 0 draws nothing visible and alpha 255 replaces the ground`() async throws {
        let renderer = try await Tiles.numberedRenderer(.none)
        for kind in CorpusProjection.allCases {
            var frame = try Self.ground(kind)
            let plain = try renderer.render(frame, target: Tiles.target)
            // Nine tiles with nothing in them: nine more instances and the ground's bytes.
            frame.overlayLayers = [try Self.colours { _ in .clear }]
            #expect(try matchesExactly(try renderer.render(frame, target: Tiles.target), plain), "\(kind)")
            #expect(renderer.counters.instances == 18)
            // Nine opaque colours: each tile reads back the colour it was given.
            frame.overlayLayers = [try Self.colours { TilePlanTests.color(40 + 20 * $0) }]
            let opaque = try Tiles.reference(kind) { number, _, _ in TilePlanTests.color(40 + 20 * number) }
            #expect(try matchesExactly(try renderer.render(frame, target: Tiles.target), opaque.image), "\(kind)")
            #expect(try !matchesExactly(opaque.image, plain))
        }
    }

    @Test(.requiresGPU) func `E-LAYER-8 control the colours on other tiles fail the comparison`() async throws {
        let renderer = try await Tiles.numberedRenderer(.none)
        for kind in CorpusProjection.allCases {
            let images = try Tiles.numberedImages(kind)
            let expected = try Tiles.reference(kind) { number, x, y in
                let below = try #require(images[number][x, y])
                return Self.colour(number).map { Self.stacked([$0], over: below) } ?? below
            }
            var frame = try Self.ground(kind)
            // Broken: every colour one tile further.
            frame.overlayLayers = [try Self.colours { Self.colour(($0 + 8) % 9) }]
            let moved = try GoldenCheck.control(
                try renderer.render(frame, target: Tiles.target), against: expected.image, tier: .nearExact(Tiles.oneStep),
                breaking: "every colour of the overlay layer on the tile after its own")
            #expect(moved.passed, "\(kind): \(moved.summary)")
            // Broken: no overlay layer.
            frame.overlayLayers = []
            let none = try GoldenCheck.control(
                try renderer.render(frame, target: Tiles.target), against: expected.image, tier: .nearExact(Tiles.oneStep),
                breaking: "the frame without its overlay layer")
            #expect(none.passed, "\(kind): \(none.summary)")
            // The controls differ from the happy case in the layer alone.
            frame.overlayLayers = [try Self.colours(Self.colour)]
            #expect(try NearExact.compare(try renderer.render(frame, target: Tiles.target), expected.image, tolerance: Tiles.oneStep).passed, "\(kind)")
        }
    }

    // MARK: E-LAYER-9

    /// Two layers that share tiles 3 and 4: the first valid on 0, 1, 3 and 4, the second three other colours on
    /// 3, 4, 5 and 8.
    static func lower(_ number: Int) -> RGBA8? {
        [0, 1, 3, 4].contains(number) ? Plans.valid : nil
    }

    static func upper(_ number: Int) -> RGBA8? {
        switch number {
        case 3, 5: Plans.blocked
        case 4: RGBA8(30, 60, 220, 204).premultiplied()
        case 8: Plans.outOfRange
        default: nil
        }
    }

    /// The numbered ground with `layers` over it, bottom first, composited here.
    static func stackedReference(_ kind: CorpusProjection, _ layers: [(Int) -> RGBA8?]) throws -> PixelImage {
        let images = try Tiles.numberedImages(kind)
        return try Tiles.reference(kind) { number, x, y in
            Self.stacked(layers.compactMap { $0(number) }, over: try #require(images[number][x, y]))
        }.image
    }

    @Test(.requiresGPU) func `E-LAYER-9 two overlay layers show the second over the first over the ground`() async throws {
        for layout in bothPassLayouts {
            let renderer = try await Tiles.numberedRenderer(layout.restrictions)
            for kind in CorpusProjection.allCases {
                var frame = try Self.ground(kind)
                frame.overlayLayers = [try Self.colours(Self.lower), try Self.colours(Self.upper)]
                let expected = try Self.stackedReference(kind, [Self.lower, Self.upper])
                let image = try renderer.render(frame, target: Tiles.target)
                #expect(try Tiles.matches(image, expected, kind: kind) { Self.lower($0) == nil && Self.upper($0) == nil }, "\(kind) \(layout.restrictions)")
                // Nine grounds, four tiles and four tiles: two draws and the final stage.
                #expect(renderer.counters.draws == 3 && renderer.counters.instances == 17 && renderer.counters.renderPasses == layout.passes)
                // Either layer alone is another picture, and each is its own reference.
                for (index, alone) in [Self.lower, Self.upper].enumerated() {
                    frame.overlayLayers = [try Self.colours(alone)]
                    let single = try renderer.render(frame, target: Tiles.target)
                    #expect(try Tiles.matches(single, try Self.stackedReference(kind, [alone]), kind: kind) { alone($0) == nil }, "\(kind) layer \(index)")
                    #expect(try !NearExact.compare(single, expected, tolerance: Tiles.oneStep).passed, "\(kind) layer \(index)")
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-LAYER-9 control the list reversed fails the comparison`() async throws {
        let renderer = try await Tiles.numberedRenderer(.none)
        for kind in CorpusProjection.allCases {
            let expected = try Self.stackedReference(kind, [Self.lower, Self.upper])
            var frame = try Self.ground(kind)
            // Broken: the second layer listed first.
            frame.overlayLayers = [try Self.colours(Self.upper), try Self.colours(Self.lower)]
            let reversed = try renderer.render(frame, target: Tiles.target)
            let control = try GoldenCheck.control(
                reversed, against: expected, tier: .nearExact(Tiles.oneStep), breaking: "the two overlay layers listed in the other order")
            #expect(control.passed, "\(kind): \(control.summary)")
            // What it drew is the other order's reference: the list is what decides.
            #expect(try Tiles.matches(reversed, try Self.stackedReference(kind, [Self.upper, Self.lower]), kind: kind) { Self.lower($0) == nil && Self.upper($0) == nil }, "\(kind)")
            // The control differs from the happy case in the order alone.
            frame.overlayLayers.reverse()
            #expect(try NearExact.compare(try renderer.render(frame, target: Tiles.target), expected, tolerance: Tiles.oneStep).passed, "\(kind)")
        }
    }

    // MARK: E-LAYER-10

    @Test(.requiresGPU) func `E-LAYER-10 empty and culled overlay layers render the ground's bytes`() async throws {
        let layer = TileLayer(bounds: GridBounds(i: 0...63, j: 0...63))
        let new = layer.snapshot()
        try layer.edit(setting: [Plans.tile(1, 1, Plans.valid)])
        let cleared = try layer.edit(clearing: layer.bounds)
        let far = try LayerPlanTests.snapshot([Plans.tile(900, 900, Plans.blocked)])
        for layout in bothPassLayouts {
            let renderer = try await Tiles.numberedRenderer(layout.restrictions)
            for kind in CorpusProjection.allCases {
                var frame = try Self.ground(kind)
                let plain = try renderer.render(frame, target: Tiles.target)
                #expect(renderer.counters.instances == 9 && renderer.counters.draws == 2)
                for (index, snapshots) in [[new], [cleared], [far], [new, far, cleared]].enumerated() {
                    frame.overlayLayers = snapshots
                    let image = try renderer.render(frame, target: Tiles.target)
                    #expect(try matchesExactly(image, plain) && image.sha256 == plain.sha256, "\(kind) \(layout.restrictions) lists \(index)")
                    // Not a draw and not an instance more.
                    #expect(renderer.counters.instances == 9 && renderer.counters.draws == 2 && renderer.counters.renderPasses == layout.passes)
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-LAYER-10 pixels outside the overlay tiles are the ground's bytes`() async throws {
        for layout in bothPassLayouts {
            let renderer = try await Tiles.numberedRenderer(layout.restrictions)
            for kind in CorpusProjection.allCases {
                var frame = try Self.ground(kind)
                let plain = try renderer.render(frame, target: Tiles.target)
                frame.overlayLayers = [try Self.colours { $0 % 4 == 0 ? Plans.blocked : nil }]
                let image = try renderer.render(frame, target: Tiles.target)
                var changed = 0, outside = 0
                for y in 0..<Tiles.target.height {
                    for x in 0..<Tiles.target.width where image[x, y] != plain[x, y] {
                        changed += 1
                        // A changed pixel lies in a tile that carries a colour.
                        if (Tiles.hit(kind, x: x, y: y)?.number).map({ $0 % 4 != 0 }) ?? true {
                            outside += 1
                        }
                    }
                }
                #expect(outside == 0 && changed > 1000, "\(kind) \(layout.restrictions): \(outside) of \(changed)")
                #expect(renderer.counters.renderPasses == layout.passes)
            }
        }
    }

    @Test(.requiresGPU) func `E-LAYER-10 control a visible overlay tile changes the bytes`() async throws {
        let renderer = try await Tiles.numberedRenderer(.none)
        for kind in CorpusProjection.allCases {
            var frame = try Self.ground(kind)
            let plain = try renderer.render(frame, target: Tiles.target)
            // Broken: one overlay tile in view.
            frame.overlayLayers = [try Self.colours { $0 == 4 ? Plans.valid : nil }]
            let control = try GoldenCheck.control(
                try renderer.render(frame, target: Tiles.target), against: plain, tier: .nearExact(.exact),
                breaking: "an overlay layer with one tile in view")
            #expect(control.passed, "\(kind): \(control.summary)")
            // The control differs from the happy case in that tile alone.
            frame.overlayLayers = [try Self.colours { _ in nil }]
            #expect(try matchesExactly(try renderer.render(frame, target: Tiles.target), plain), "\(kind)")
        }
    }
}
