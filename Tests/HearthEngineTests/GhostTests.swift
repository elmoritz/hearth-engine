import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-SHAPE-4: a placement ghost is its sprite with a tint and a ghost alpha, E-BLEND-5's multiplier, and nothing
/// else of it changes: it is sorted where the building will stand. The expectation is `SpriteReference`'s
/// composite, computed on the CPU from the description; no image is stored.
@Suite struct GhostTests {
    typealias Sprites = SpriteGPUTests

    static let target = RenderTarget(width: 32, height: 16)
    /// The consumer's two tints, as it would pass them: placing here is allowed, or it is not.
    static let valid = RGBA8(120, 255, 140)
    static let invalid = RGBA8(255, 90, 90)
    static let sand = RGBA8(200, 180, 40)
    static let slate = RGBA8(60, 40, 120)
    static let table = TextureTable.testing(resident: ["ramp": (8, 8)])

    /// Three sprites of one band, listed nearest first: one in front of the building's tile, the building (a
    /// colour, a texture and a translucent colour) and one behind it. They overlap pairwise.
    static func scene(tint: RGBA8 = .white, alpha: Float = 1) -> FrameDescription {
        let front = Sprite(
            rect: PixelRect(x: 12, y: 6, width: 8, height: 8), layers: [SpriteLayer(fill: .color(slate))], order: SpriteOrder(band: 1, depth: 3, id: 3))
        let building = Sprite(
            rect: PixelRect(x: 8, y: 4, width: 8, height: 8), layers: Sprites.declared, tint: tint, alpha: alpha,
            order: SpriteOrder(band: 1, depth: 2, id: 2))
        let rear = Sprite(
            rect: PixelRect(x: 4, y: 2, width: 8, height: 8), layers: [SpriteLayer(fill: .color(sand))], order: SpriteOrder(band: 1, depth: 1, id: 1))
        return FrameDescription(clearColor: Sprites.ground, sprites: [front, building, rear])
    }

    /// The scene composited on the CPU far to near: the rear sprite, the building at its tint and alpha, the
    /// front sprite. The reference draws in the order listed and reads no key.
    static func expected(tint: RGBA8, alpha: Float) throws -> PixelImage {
        var frame = scene(tint: tint, alpha: alpha)
        frame.sprites.reverse()
        return try SpriteReference.render(frame, target: target, textures: ["ramp": try Sprites.ramp()])
    }

    static func plan(_ frame: FrameDescription) throws(EngineError) -> FramePlan {
        try FramePlan(frame: frame, target: target, options: RenderOptions(), table: table)
    }

    @Test(.requiresGPU) func `E-SHAPE-4 a ghost is its sprite at E-BLEND-5's tint and the ghost alpha`() async throws {
        for layout in bothPassLayouts {
            let renderer = try await Sprites.renderer(layout.restrictions)
            var images = [PixelImage]()
            for tint in [Self.valid, Self.invalid] {
                for alpha in [Float(0.5), 0.35] {
                    let image = try renderer.render(Self.scene(tint: tint, alpha: alpha), target: Self.target)
                    let result = try NearExact.compare(image, try Self.expected(tint: tint, alpha: alpha), tolerance: Sprites.tolerance)
                    #expect(result.passed, "\(tint) at \(alpha) in \(layout.passes): \(result)")
                    #expect(renderer.counters.renderPasses == layout.passes && renderer.counters.instances == 5)
                    images.append(image)
                }
            }
            // Two tints are two pictures, and so are two alphas.
            #expect(try !Sprites.passes(images[0], images[2]) && !Sprites.passes(images[0], images[1]))
            // A white layer under the valid tint at half is half the tint, in linear light, over the ground.
            let white = Sprite(rect: PixelRect(x: 8, y: 4, width: 8, height: 8), layers: [SpriteLayer(fill: .color(.white))], tint: Self.valid, alpha: 0.5)
            let pixel = try #require(try renderer.render(FrameDescription(clearColor: .black, sprites: [white]), target: Self.target)[10, 6])
            #expect(Sprites.reads(pixel, Sprites.lin(120) / 2, 0.5, Sprites.lin(140) / 2))
        }
    }

    @Test(.requiresGPU) func `E-SHAPE-4 a ghost keeps its place in its world band`() async throws {
        let renderer = try await Sprites.renderer()
        let image = try renderer.render(Self.scene(tint: Self.valid, alpha: 0.5), target: Self.target)
        // The sprite in front of its tile covers it; it covers the one behind, which shows through its fade.
        #expect(image[13, 8] == Self.slate && image[19, 13] == Self.slate)
        #expect(image[5, 3] == Self.sand && image[9, 5] != Self.sand && image[9, 5] != Sprites.ground)
        let ghost = try Self.plan(Self.scene(tint: Self.invalid, alpha: 0.5)), built = try Self.plan(Self.scene())
        // The draw order is the untinted sprite's, and so is every place.
        #expect(ghost.sprites == built.sprites && ghost.sprites.map(\.sprite) == [2, 1, 0] && ghost.places == built.places)
        #expect(ghost.draws.count == 5 && ghost.draws.map(\.source) == built.draws.map(\.source))
        // Its three layers carry E-BLEND-5's factor, the tint at the alpha; the other sprites the identity.
        let factor = ColorPipeline.sceneColor(Self.invalid) * 0.5
        #expect(ghost.draws[1...3].allSatisfy { $0.shading.multiplier == factor } && factor != .one)
        #expect(ghost.draws[0].shading == .identity && ghost.draws[4].shading == .identity && built.draws.allSatisfy { $0.shading == .identity })
    }

    @Test func `E-SHAPE-4 a ghost alpha that is not finite is refused`() {
        for alpha in [Float.nan, .infinity, -.infinity] {
            #expect(throws: EngineError.invalidSprite(index: 1, .valueNotFinite("alpha"))) {
                try Self.plan(Self.scene(tint: Self.valid, alpha: alpha))
            }
        }
    }

    @Test(.requiresGPU) func `E-SHAPE-4 ghost alpha 0 draws nothing and alpha 1 with a white tint is the sprite`() async throws {
        let renderer = try await Sprites.renderer()
        var without = Self.scene()
        without.sprites.remove(at: 1)
        let absent = try renderer.render(without, target: Self.target)
        #expect(try matchesExactly(try renderer.render(Self.scene(tint: Self.valid, alpha: 0), target: Self.target), absent))
        #expect(renderer.counters.instances == 2)
        // A negative alpha is none; an alpha past 1 is 1, and with a white tint the sprite as it is built.
        #expect(try matchesExactly(try renderer.render(Self.scene(tint: Self.valid, alpha: -1), target: Self.target), absent))
        let built = try renderer.render(Self.scene(), target: Self.target)
        #expect(try matchesExactly(try renderer.render(Self.scene(tint: .white, alpha: 7), target: Self.target), built))
        #expect(try !matchesExactly(built, absent))
    }

    @Test(.requiresGPU) func `E-SHAPE-4 control a ghost whose alpha stays 1 fails the comparison`() async throws {
        let renderer = try await Sprites.renderer()
        let expected = try Self.expected(tint: Self.valid, alpha: 0.5)
        // Broken: the tint without the ghost alpha.
        let opaque = try GoldenCheck.control(
            try renderer.render(Self.scene(tint: Self.valid, alpha: 1), target: Self.target), against: expected,
            tier: .nearExact(Sprites.tolerance), breaking: "the ghost drawn at alpha 1")
        #expect(opaque.passed, "\(opaque.summary)")
        // Broken: the ghost alpha with the identity tint.
        let untinted = try GoldenCheck.control(
            try renderer.render(Self.scene(tint: .white, alpha: 0.5), target: Self.target), against: expected,
            tier: .nearExact(Sprites.tolerance), breaking: "the ghost drawn with the identity tint")
        #expect(untinted.passed, "\(untinted.summary)")
        // The controls differ from the happy case in one value each.
        #expect(try Sprites.passes(try renderer.render(Self.scene(tint: Self.valid, alpha: 0.5), target: Self.target), expected))
    }
}
