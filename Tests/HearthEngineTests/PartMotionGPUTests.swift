import Foundation
import HearthHarness
import Metal
import Testing

@testable import HearthEngine

/// Transforms and part motion on a real device (E-XF-1, -4, -6, -8), in the single pass and the two-pass fallback.
/// Every expected image is built on the CPU by `TurnedReference` or `SpriteReference`, or is a number computed
/// here; no stored reference.
@Suite struct PartMotionGPUTests {
    static let ground = RGBA8(40, 90, 160)

    // MARK: E-XF-1

    static let turnTarget = RenderTarget(width: 96, height: 96)
    static let pivot = (x: 8, y: 20)

    /// A numbered tile: opaque, 32x32, and not the same turned.
    static func part() throws -> PixelImage {
        try SyntheticCorpus.numberedTile(3, projection: .orthogonal)
    }

    static func turnedFrame(scale: Float, pivot: (x: Int, y: Int) = pivot, degrees: Float = 90) -> FrameDescription {
        let rect = scale == 1 ? PixelRect(x: 32, y: 32, width: 32, height: 32) : PixelRect(x: 24, y: 8, width: 32 * scale, height: 32 * scale)
        let layer = SpriteLayer(fill: .texture("part"), pose: .turned(degrees: degrees, pivot: CanvasPoint(x: Float(pivot.x), y: Float(pivot.y))))
        return FrameDescription(clearColor: ground, sprites: [Sprite(rect: rect, layers: [layer], canvas: CanvasSize(width: 32, height: 32))])
    }

    static func turnedReference(
        scale: Int, pivot: (x: Int, y: Int) = pivot, _ turn: TurnedReference.QuarterTurn = .counterClockwise
    ) throws -> PixelImage {
        try TurnedReference.quarterTurn(
            try part(), left: scale == 1 ? 32 : 24, top: scale == 1 ? 32 : 8, scale: scale, pivot: pivot, turn, target: turnTarget, clear: ground)
    }

    @Test(.requiresGPU) func `E-XF-1 a numbered part turned 90 degrees about its pivot lands where the analytic reference puts it`() async throws {
        let part = try Self.part()
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            try renderer.setTexture("part", image: part)
            for scale in [1, 2] {
                let image = try renderer.render(Self.turnedFrame(scale: Float(scale)), target: Self.turnTarget)
                #expect(try matchesExactly(image, try Self.turnedReference(scale: scale)), "\(restrictions) \(scale)")
            }
            // Known pixels at scale 1. The pivot (8, 20) is target (40, 52). The part's top-left texel, 8 left and
            // 20 above it, is drawn 20 left and 8 below: at (20, 59). Its top-right texel lands at (20, 28).
            let image = try renderer.render(Self.turnedFrame(scale: 1), target: Self.turnTarget)
            #expect(image[20, 59] == part[0, 0] && image[20, 28] == part[31, 0] && image[51, 59] == part[0, 31] && image[51, 28] == part[31, 31])
            // Around what it covers the frame is the ground: the part left its rectangle.
            #expect(image[19, 59] == Self.ground && image[20, 60] == Self.ground && image[52, 40] == Self.ground && image[60, 36] == Self.ground)
            // At rest it is the part where its rectangle is.
            let rest = try renderer.render(Self.turnedFrame(scale: 1, degrees: 0), target: Self.turnTarget)
            #expect(rest[32, 32] == part[0, 0] && rest[63, 63] == part[31, 31] && rest[31, 32] == Self.ground)
        }
    }

    @Test(.requiresGPU) func `E-XF-1 control a pivot from the bottom-left or a clockwise turn misses the reference`() async throws {
        let yUp = (x: Self.pivot.x, y: 32 - Self.pivot.y)
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            try renderer.setTexture("part", image: try Self.part())
            for scale in [1, 2] {
                let image = try renderer.render(Self.turnedFrame(scale: Float(scale)), target: Self.turnTarget)
                // The same render against the two wrong conventions.
                #expect(try !matchesExactly(image, try Self.turnedReference(scale: scale, pivot: yUp)))
                #expect(try !matchesExactly(image, try Self.turnedReference(scale: scale, .clockwise)))
                // A frame that gives its pivot y-up fails the true reference, and so does one turned the other way.
                let flipped = try renderer.render(Self.turnedFrame(scale: Float(scale), pivot: yUp), target: Self.turnTarget)
                #expect(try !matchesExactly(flipped, try Self.turnedReference(scale: scale)))
                let clockwise = try renderer.render(Self.turnedFrame(scale: Float(scale), degrees: -90), target: Self.turnTarget)
                #expect(try !matchesExactly(clockwise, try Self.turnedReference(scale: scale)))
                // Each is exactly what its own convention says: the comparison tells them apart, nothing else fails.
                #expect(try matchesExactly(flipped, try Self.turnedReference(scale: scale, pivot: yUp)))
                #expect(try matchesExactly(clockwise, try Self.turnedReference(scale: scale, .clockwise)))
            }
        }
    }

    // MARK: E-XF-4

    static let cellTarget = RenderTarget(width: 32, height: 32)
    static let flipbook = PartMotion.frames(count: 8, period: 1)

    /// The synthetic 8-cell numbered sheet: one row of 16x16 cells.
    static func sheet() throws -> PixelImage {
        try SyntheticCorpus.numberedSheet(columns: 8, rows: 1, cellWidth: 16, cellHeight: 16)
    }

    static func cellFrame(_ fill: Quad.Fill, at seconds: Double) -> FrameDescription {
        let layer = SpriteLayer(fill: fill, pose: flipbook.pose(at: EngineTime(seconds: seconds), pivot: CanvasPoint(x: 8, y: 8)))
        return FrameDescription(clearColor: ground, sprites: [Sprite(rect: PixelRect(x: 8, y: 8, width: 16, height: 16), layers: [layer])])
    }

    /// Cell `column` of the sheet where the sprite is, the ground around it.
    static func cellReference(_ column: Int) throws -> PixelImage {
        let sheet = try sheet()
        return try expectedImage(width: 32, height: 32, clear: ground) { x, y in
            (8..<24).contains(x) && (8..<24).contains(y) ? sheet[column * 16 + x - 8, y - 8] : nil
        }
    }

    static let fills: [Quad.Fill] = [.texture("sheet"), .region("page", "all", .nearest), .region("page", "all", .linear)]

    static func sheetRenderer(_ restrictions: GPURestrictions) async throws -> OffscreenRenderer {
        let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
        try renderer.setTexture("sheet", image: try sheet())
        _ = try await renderer.textures.load("page", from: .bytes(try TextureFixtures.alphaPage(try sheet(), levels: 1)))
        return renderer
    }

    @Test(.requiresGPU) func `E-XF-4 each column of the numbered sheet shows its cell`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.sheetRenderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for fill in Self.fills {
                // One second of the 8-cell sheet: the middle of every cell's eighth, then its first instant.
                for column in 0..<8 {
                    for seconds in [(Double(column) + 0.5) / 8, Double(column) / 8, 5 + Double(column) / 8] {
                        let image = try renderer.render(Self.cellFrame(fill, at: seconds), target: Self.cellTarget)
                        #expect(try matchesExactly(image, try Self.cellReference(column)), "\(restrictions) \(fill) \(seconds)")
                    }
                }
            }
            // The cells differ: the sheet is not eight copies of one.
            #expect(try !matchesExactly(try Self.cellReference(0), try Self.cellReference(1)))
        }
    }

    @Test(.requiresGPU) func `E-XF-4 control a column drawn against its neighbour's cell fails`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.sheetRenderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for fill in Self.fills {
                for column in 0..<8 {
                    let image = try renderer.render(Self.cellFrame(fill, at: (Double(column) + 0.5) / 8), target: Self.cellTarget)
                    #expect(try !matchesExactly(image, try Self.cellReference((column + 1) % 8)))
                    #expect(try !matchesExactly(image, try Self.cellReference((column + 7) % 8)))
                }
                // A layer at rest shows the whole sheet squeezed into the cell, which is no cell of it.
                let whole = FrameDescription(clearColor: Self.ground, sprites: [
                    Sprite(rect: PixelRect(x: 8, y: 8, width: 16, height: 16), layers: [SpriteLayer(fill: fill)])
                ])
                let image = try renderer.render(whole, target: Self.cellTarget)
                for column in 0..<8 {
                    #expect(try !matchesExactly(image, try Self.cellReference(column)))
                }
            }
        }
    }

    static let flats: [RGBA8] = [.red, .green, .blue, RGBA8(255, 255, 0), RGBA8(255, 0, 255), RGBA8(0, 255, 255), .white, RGBA8(255, 128, 0)]

    @Test(.requiresGPU) func `E-XF-4 a magnified cell reads no texel of its neighbours`() async throws {
        // Eight flat cells of 4x8 texels, each a different saturated colour, drawn at 3x with linear sampling.
        let page = try TextureFixtures.image(width: 32, height: 8) { x, _ in Self.flats[x / 4] }
        let rect = PixelRect(x: 4, y: 4, width: 12, height: 24)
        func strays(_ image: PixelImage, column: Int) -> Int {
            var count = 0
            for y in 4..<28 {
                for x in 4..<16 where image[x, y] != Self.flats[column] {
                    count += 1
                }
            }
            return count
        }
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            _ = try await renderer.textures.load("flats", from: .bytes(try TextureFixtures.alphaPage(page, levels: 1)))
            var unclamped = RenderOptions()
            unclamped.controls.regionClamp = false
            for column in 0..<8 {
                let layer = SpriteLayer(fill: .region("flats", "all", .linear), pose: .cell(column: column, count: 8))
                let frame = FrameDescription(clearColor: Self.ground, sprites: [Sprite(rect: rect, layers: [layer])])
                let image = try renderer.render(frame, target: Self.cellTarget)
                #expect(strays(image, column: column) == 0, "\(restrictions) \(column)")
                #expect(image[3, 16] == Self.ground && image[16, 16] == Self.ground)
                // The control: without the clamp the same cell's edge columns take in their neighbours.
                let loose = try renderer.render(frame, target: Self.cellTarget, options: unclamped)
                #expect(strays(loose, column: column) >= 24, "\(restrictions) \(column)")
                #expect(loose[9, 16] == Self.flats[column])
            }
        }
    }

    // MARK: E-XF-6

    static let mirrorTarget = RenderTarget(width: 48, height: 32)
    static let tolerance = SpriteGPUTests.tolerance

    /// The `left` cell: opaque, every texel a colour of its own place.
    static func left() throws -> PixelImage {
        try TextureFixtures.image(width: 16, height: 16) { x, y in RGBA8(UInt8(40 + 12 * x), UInt8(30 + 10 * y), 90) }
    }

    /// Its light: a small block left of the middle, nothing elsewhere.
    static func lamp() throws -> PixelImage {
        try TextureFixtures.image(width: 16, height: 16) { x, y in
            (2..<6).contains(x) && (3..<7).contains(y) ? RGBA8(96, 80, 0) : .clear
        }
    }

    static func mirrorRenderer(_ restrictions: GPURestrictions) async throws -> OffscreenRenderer {
        let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
        try renderer.setTexture("left", image: try left())
        try renderer.setTexture("lamp", image: try lamp())
        return renderer
    }

    /// The `left` sprite at x 24, mirrored about canvas x `axis`: the anchor at 5 is target x 29.
    static func leftFrame(mirrorAxis axis: Float?) -> FrameDescription {
        FrameDescription(clearColor: ground, sprites: [
            Sprite(
                rect: PixelRect(x: 24, y: 8, width: 16, height: 16),
                layers: [SpriteLayer(fill: .texture("left")), SpriteLayer(fill: .texture("lamp"), kind: .glow)], mirrorAxis: axis)
        ])
    }

    /// The `right` placement, composited on the CPU: both textures mirrored here, in a rectangle as far right of
    /// the anchor as the left one reaches left of it (29 - (40 - 29) = 18).
    static func rightReference() throws -> PixelImage {
        let frame = FrameDescription(clearColor: ground, sprites: [
            Sprite(
                rect: PixelRect(x: 18, y: 8, width: 16, height: 16),
                layers: [SpriteLayer(fill: .texture("right")), SpriteLayer(fill: .texture("rightLamp"), kind: .glow)])
        ])
        return try SpriteReference.render(
            frame, target: mirrorTarget,
            textures: ["right": try TurnedReference.mirrored(try left()), "rightLamp": try TurnedReference.mirrored(try lamp())])
    }

    @Test(.requiresGPU) func `E-XF-6 a mirrored left sprite lands at the right placement with its light`() async throws {
        let left = try Self.left()
        let expected = try Self.rightReference()
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.mirrorRenderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let image = try renderer.render(Self.leftFrame(mirrorAxis: 5), target: Self.mirrorTarget)
            let result = try NearExact.compare(image, expected, tolerance: Self.tolerance)
            #expect(result.passed, "\(restrictions): \(result)")
            // The anchor is fixed: the two columns beside it change places and stay beside it. Row 18 has no light.
            #expect(image[29, 18] == left[4, 10] && image[28, 18] == left[5, 10])
            // The part's left edge is now its right edge, 11 px right of the anchor; its right edge 5 px left of it.
            #expect(image[33, 18] == left[0, 10] && image[18, 18] == left[15, 10])
            #expect(image[34, 18] == Self.ground && image[17, 18] == Self.ground)
            // The light flipped with it: it was left of the middle (columns 26..<30) and is right of it (28..<32).
            let lit = try #require(image[31, 12]), unlit = try #require(image[19, 12]), dark = try #require(left[2, 4])
            #expect(Int(lit.r) > Int(dark.r) + 20 && unlit == left[14, 4])
            let unmirrored = try renderer.render(Self.leftFrame(mirrorAxis: nil), target: Self.mirrorTarget)
            let litAtRest = try #require(unmirrored[26, 12])
            #expect(Int(litAtRest.r) > Int(dark.r) + 20 && unmirrored[31, 12] == left[7, 4])
        }
    }

    @Test(.requiresGPU) func `E-XF-6 control mirroring about the canvas centre or not at all misses the right placement`() async throws {
        let expected = try Self.rightReference()
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.mirrorRenderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for axis: Float? in [8, nil, 6, 4] {
                let image = try renderer.render(Self.leftFrame(mirrorAxis: axis), target: Self.mirrorTarget)
                #expect(try !NearExact.compare(image, expected, tolerance: Self.tolerance).passed, "\(restrictions) \(String(describing: axis))")
            }
            // Mirrored about its middle the sprite stays in its rectangle, flipped: not where the anchor puts it.
            let centred = try renderer.render(Self.leftFrame(mirrorAxis: 8), target: Self.mirrorTarget)
            let left = try Self.left()
            #expect(centred[24, 18] == left[15, 10] && centred[39, 18] == left[0, 10] && centred[23, 18] == Self.ground)
        }
    }

    // MARK: E-XF-8

    static let squareTarget = RenderTarget(width: 128, height: 128)
    static let grey = RGBA8(128, 128, 128)
    static let angles: [Float] = [0, 30, 45, 90]

    /// A white 30x30 square inside a transparent margin of 17 texels, premultiplied: its silhouette is filtered
    /// by the texture (`research/image-quality.md` 1.6).
    static func square() throws -> PixelImage {
        try TextureFixtures.premultiplied(try TextureFixtures.square(color: .white))
    }

    static func squareRenderer(_ restrictions: GPURestrictions) async throws -> OffscreenRenderer {
        let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
        _ = try await renderer.textures.load("square", from: .bytes(try TextureFixtures.alphaPage(try TextureFixtures.square(color: .white), levels: 4)))
        return renderer
    }

    static let squareRect = PixelRect(x: 32, y: 32, width: 64, height: 64)

    static func squareFrame(_ pose: SpriteLayer.Pose, rect: PixelRect = squareRect, clear: RGBA8) -> FrameDescription {
        let layer = SpriteLayer(fill: .region("square", "all", .linear), pose: pose)
        return FrameDescription(clearColor: clear, sprites: [Sprite(rect: rect, layers: [layer], canvas: CanvasSize(width: 64, height: 64))])
    }

    static func turnedAboutCentre(_ degrees: Float) -> SpriteLayer.Pose {
        .turned(degrees: degrees, pivot: CanvasPoint(x: 32, y: 32))
    }

    @Test(.requiresGPU) func `E-XF-8 a square stays square at 0 30 45 and 90 degrees`() async throws {
        let page = try Self.square()
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.squareRenderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let rest = TurnedReference.Shape(coverageOf: try renderer.render(Self.squareFrame(.rest, clear: .clear), target: Self.squareTarget))
            // At rest it is the fixture's own square: 30 by 30 texels, one pixel each.
            #expect(abs(rest.area - 900) < 1 && abs(rest.xx - rest.yy) < 1 && abs(rest.xy) < 1)
            for degrees in Self.angles {
                let pose = Self.turnedAboutCentre(degrees)
                // The silhouette, from the coverage over nothing.
                let shape = TurnedReference.Shape(coverageOf: try renderer.render(Self.squareFrame(pose, clear: .clear), target: Self.squareTarget))
                #expect(shape.isSquare(like: rest), "\(restrictions) \(degrees): \(shape) against \(rest)")
                // And every pixel, over mid-grey, against the part turned on the CPU.
                let image = try renderer.render(Self.squareFrame(pose, clear: Self.grey), target: Self.squareTarget)
                let expected = try TurnedReference.render(
                    page, rect: Self.squareRect, degrees: Double(degrees), pivot: (32, 32), target: Self.squareTarget, clear: Self.grey)
                let result = try NearExact.compare(image, expected, tolerance: .catalogue)
                #expect(result.passed, "\(restrictions) \(degrees): \(result)")
                #expect(image[64, 64] == .white && image[2, 2] == Self.grey)
            }
            // It did turn: at 45 degrees the square's corner reaches where its side never does.
            let diamond = try renderer.render(Self.squareFrame(Self.turnedAboutCentre(45), clear: Self.grey), target: Self.squareTarget)
            let upright = try renderer.render(Self.squareFrame(Self.turnedAboutCentre(0), clear: Self.grey), target: Self.squareTarget)
            #expect(diamond[64, 45] == .white && upright[64, 45] == Self.grey && diamond[50, 50] == Self.grey && upright[50, 50] == .white)
        }
    }

    @Test(.requiresGPU) func `E-XF-8 control a part turned in a squashed rectangle is not square`() async throws {
        let page = try Self.square()
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.squareRenderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            let rest = TurnedReference.Shape(coverageOf: try renderer.render(Self.squareFrame(.rest, clear: .clear), target: Self.squareTarget))
            // The same part and turn in a rectangle half as high as its canvas is wide: a rhombus.
            let squashed = PixelRect(x: 32, y: 48, width: 64, height: 32)
            for degrees: Float in [30, 45] {
                let image = try renderer.render(Self.squareFrame(Self.turnedAboutCentre(degrees), rect: squashed, clear: .clear), target: Self.squareTarget)
                #expect(!TurnedReference.Shape(coverageOf: image).isSquare(like: rest), "\(restrictions) \(degrees)")
            }
            // A square of another size is no pass either, nor is nothing at all.
            let small = PixelRect(x: 32, y: 32, width: 56, height: 56)
            let shrunk = try renderer.render(Self.squareFrame(Self.turnedAboutCentre(30), rect: small, clear: .clear), target: Self.squareTarget)
            #expect(!TurnedReference.Shape(coverageOf: shrunk).isSquare(like: rest))
            let empty = try renderer.render(FrameDescription(clearColor: .clear), target: Self.squareTarget)
            #expect(!TurnedReference.Shape(coverageOf: empty).isSquare(like: rest))
            // The pixel comparison fails for a turn of another angle.
            let image = try renderer.render(Self.squareFrame(Self.turnedAboutCentre(30), clear: Self.grey), target: Self.squareTarget)
            for other in [35.0, 0, 45, -30] {
                let expected = try TurnedReference.render(
                    page, rect: Self.squareRect, degrees: other, pivot: (32, 32), target: Self.squareTarget, clear: Self.grey)
                #expect(try !NearExact.compare(image, expected, tolerance: .catalogue).passed, "\(restrictions) \(other)")
            }
        }
    }

    @Test(.requiresGPU) func `E-XF-8 at 0 degrees the bytes are the rest pose's and at 90 the rest image turned`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.squareRenderer(restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            // A pivot off the centre, so the turned square is somewhere else.
            let pivot = CanvasPoint(x: 20, y: 40)
            for clear in [Self.grey, .clear] {
                let rest = try renderer.render(Self.squareFrame(.rest, clear: clear), target: Self.squareTarget)
                for degrees: Float in [0, 360, -720] {
                    let image = try renderer.render(Self.squareFrame(.turned(degrees: degrees, pivot: pivot), clear: clear), target: Self.squareTarget)
                    #expect(image.bytes == rest.bytes, "\(restrictions) \(degrees)")
                }
                let quarter = try renderer.render(Self.squareFrame(.turned(degrees: 90, pivot: pivot), clear: clear), target: Self.squareTarget)
                // The rest render, turned on the CPU about the same point: target (52, 72).
                let expected = try TurnedReference.quarterTurn(
                    rest, left: 0, top: 0, pivot: (52, 72), target: Self.squareTarget, clear: clear)
                let result = try NearExact.compare(quarter, expected, tolerance: Self.tolerance)
                #expect(result.passed, "\(restrictions) \(clear): \(result)")
                #expect(try !NearExact.compare(quarter, rest, tolerance: Self.tolerance).passed)
            }
        }
    }

    // MARK: The catalogue's scene

    @Test(.requiresGPU) func `E-XF-4 the parts scene shows its flipbook's cell at the injected time, plain and mirrored`() async throws {
        let scene = try HarnessScene.parts()
        let names = try HarnessScene.catalogue().map(\.name)
        #expect(scene.name == "parts" && names.contains("parts"))
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            try scene.load(into: renderer)
            var seen = Set<[UInt8]>()
            // Thirty days is a whole number of every loop here, so the last time is a little past it.
            for seconds in [0.0, 0.3, 1.7, 2_592_001.1] {
                let image = try scene.render(at: EngineTime(seconds: seconds), with: renderer)
                seen.insert(image.bytes)
                // The flipbook's cell at this time, texel for pixel, and the same cell mirrored beside it.
                let column = PartMotion.frames(count: 8, period: 1).column(at: EngineTime(seconds: seconds))
                let sheet = try #require(scene.textures.first { $0.name == "parts/sheet" }).image
                for y in 0..<16 {
                    for x in 0..<16 {
                        #expect(image[96 + x, 8 + y] == sheet[column * 16 + x, y])
                        #expect(image[96 + 15 - x, 36 + y] == sheet[column * 16 + x, y])
                    }
                }
            }
            #expect(seen.count == 4)
        }
    }
}
