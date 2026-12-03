import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-XF on the CPU: what a pose, a canvas and a mirror axis make of a layer's corners in the frame plan, the cell
/// a flipbook's layer shows, and every refusal. No GPU.
@Suite struct SpriteTransformTests {
    static let target = RenderTarget(width: 64, height: 64)
    static let rect = PixelRect(x: 10, y: 20, width: 16, height: 16)
    static let unreal: [Float] = [.nan, .infinity, -.infinity]

    static func turned(_ degrees: Float, _ x: Float, _ y: Float) -> SpriteLayer.Pose {
        .turned(degrees: degrees, pivot: CanvasPoint(x: x, y: y))
    }

    static func layer(_ pose: SpriteLayer.Pose, fill: Quad.Fill = .color(.red)) -> SpriteLayer {
        SpriteLayer(fill: fill, pose: pose)
    }

    static func sprite(
        _ pose: SpriteLayer.Pose, rect: PixelRect = rect, canvas: CanvasSize? = nil, mirrorAxis: Float? = nil,
        fill: Quad.Fill = .color(.red)
    ) -> Sprite {
        Sprite(rect: rect, layers: [layer(pose, fill: fill)], canvas: canvas, mirrorAxis: mirrorAxis)
    }

    static func plan(
        _ sprites: [Sprite], options: RenderOptions = RenderOptions(), table: TextureTable = .testing()
    ) throws(EngineError) -> FramePlan {
        try FramePlan(frame: FrameDescription(sprites: sprites), target: target, options: options, table: table)
    }

    static func failure(_ sprites: [Sprite], table: TextureTable = .testing()) -> EngineError? {
        do throws(EngineError) {
            _ = try plan(sprites, table: table)
            return nil
        } catch {
            return error
        }
    }

    /// The corners of a plan's draw as drawn: top-left, top-right, bottom-left, bottom-right of the rest pose.
    static func corners(_ plan: FramePlan, draw: Int = 0) -> [SIMD2<Float>] {
        let first = plan.draws[draw].firstVertex * FramePlan.floatsPerVertex
        return [0, 1, 2, 4].map { vertex in
            SIMD2(plan.vertices[first + vertex * FramePlan.floatsPerVertex], plan.vertices[first + vertex * FramePlan.floatsPerVertex + 1])
        }
    }

    /// The uv of the same four corners.
    static func uvs(_ plan: FramePlan, draw: Int = 0) -> [SIMD2<Float>] {
        let first = plan.draws[draw].firstVertex * FramePlan.floatsPerVertex
        return [0, 1, 2, 4].map { vertex in
            SIMD2(plan.vertices[first + vertex * FramePlan.floatsPerVertex + 2], plan.vertices[first + vertex * FramePlan.floatsPerVertex + 3])
        }
    }

    static func corners(of sprite: Sprite) throws -> [SIMD2<Float>] {
        corners(try plan([sprite]))
    }

    static func distance(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
        let d = a - b
        return (d.x * d.x + d.y * d.y).squareRoot()
    }

    // MARK: E-XF-1

    @Test func `E-XF-1 the pivot is in canvas pixels from the top-left with y down`() throws {
        // The rest pose: the rectangle's corners.
        #expect(try Self.corners(of: Self.sprite(.rest)) == [SIMD2(10, 20), SIMD2(26, 20), SIMD2(10, 36), SIMD2(26, 36)])
        // 90 degrees counter-clockwise about canvas (4, 12), which is target (14, 32): an offset (dx, dy) from the
        // pivot becomes (dy, -dx).
        #expect(try Self.corners(of: Self.sprite(Self.turned(90, 4, 12))) == [SIMD2(2, 36), SIMD2(2, 20), SIMD2(18, 36), SIMD2(18, 20)])
        // The same numbers read from the bottom-left would turn about target (14, 24), and land elsewhere.
        #expect(try Self.corners(of: Self.sprite(Self.turned(90, 4, 4))) == [SIMD2(10, 28), SIMD2(10, 12), SIMD2(26, 28), SIMD2(26, 12)])
        // An 8-pixel canvas shown in the 16-pixel rectangle: the pivot (2, 6) is the same place, in canvas pixels.
        let scaled = Self.sprite(Self.turned(90, 2, 6), canvas: CanvasSize(width: 8, height: 8))
        #expect(try Self.corners(of: scaled) == [SIMD2(2, 36), SIMD2(2, 20), SIMD2(18, 36), SIMD2(18, 20)])
        // The uv stay with their corners: the texels turn with the part.
        let plan = try Self.plan([Self.sprite(Self.turned(90, 4, 12))])
        #expect(Self.uvs(plan) == [SIMD2(0, 0), SIMD2(1, 0), SIMD2(0, 1), SIMD2(1, 1)])
        #expect(plan.draws.count == 1 && plan.vertices.count == FramePlan.verticesPerQuad * FramePlan.floatsPerVertex)
        // An angle that is no quarter turn: 30 degrees takes the point 16 px right of the pivot up by 8.
        let thirty = try Self.corners(of: Self.sprite(Self.turned(30, 0, 0)))
        #expect(thirty[0] == SIMD2(10, 20))
        #expect(abs(thirty[1].x - (10 + 16 * Float(3).squareRoot() / 2)) < 1e-4 && abs(thirty[1].y - 12) < 1e-4)
        #expect(abs(thirty[2].x - 18) < 1e-4 && abs(thirty[2].y - (20 + 16 * Float(3).squareRoot() / 2)) < 1e-4)
    }

    @Test func `E-XF-1 a pose or canvas that is not finite is refused with its place`() {
        let good = Self.sprite(Self.turned(30, 4, 4), canvas: CanvasSize(width: 16, height: 16))
        #expect(Self.failure([good]) == nil)
        for bad in Self.unreal {
            let cases: [(SpriteLayer.Pose, String)] = [
                (Self.turned(bad, 4, 4), "degrees"), (Self.turned(30, bad, 4), "pivot.x"), (Self.turned(30, 4, bad), "pivot.y"),
            ]
            for (pose, name) in cases {
                // In the stack, behind a slot, so the index is the stack's.
                let stacked = Sprite(rect: Self.rect, stack: [.slot("s"), .layer(Self.layer(.rest)), .layer(Self.layer(pose))])
                #expect(Self.failure([stacked]) == .invalidSprite(index: 0, .valueNotFinite("stack[2].layer.pose.turned.\(name)")))
                // In an insert, in the second sprite.
                let inserted = Sprite(
                    rect: Self.rect, stack: [.slot("s")],
                    inserts: [Sprite.Insert(slot: "s", layer: Self.layer(.rest)), Sprite.Insert(slot: "s", layer: Self.layer(pose))])
                #expect(Self.failure([good, inserted]) == .invalidSprite(index: 1, .valueNotFinite("inserts[1].layer.pose.turned.\(name)")))
            }
            #expect(Self.failure([Self.sprite(.rest, canvas: CanvasSize(width: bad, height: 16))]) == .invalidSprite(index: 0, .valueNotFinite("canvas.width")))
            #expect(Self.failure([Self.sprite(.rest, canvas: CanvasSize(width: 16, height: bad))]) == .invalidSprite(index: 0, .valueNotFinite("canvas.height")))
        }
        // The first value at fault is named: the canvas before the mirror axis before a pose, the stack before inserts.
        var all = Sprite(
            rect: Self.rect, stack: [.layer(Self.layer(Self.turned(.nan, .nan, .nan))), .slot("s")],
            inserts: [Sprite.Insert(slot: "s", layer: Self.layer(Self.turned(.nan, 0, 0)))],
            canvas: CanvasSize(width: .nan, height: .nan), mirrorAxis: .nan)
        let order = [
            "canvas.width", "canvas.height", "mirrorAxis", "stack[0].layer.pose.turned.degrees", "stack[0].layer.pose.turned.pivot.x",
            "stack[0].layer.pose.turned.pivot.y", "inserts[0].layer.pose.turned.degrees",
        ]
        #expect(all.placementValues.map(\.name) == order + ["inserts[0].layer.pose.turned.pivot.x", "inserts[0].layer.pose.turned.pivot.y"])
        let repairs: [(inout Sprite) -> Void] = [
            { $0.canvas?.width = 16 }, { $0.canvas?.height = 16 }, { $0.mirrorAxis = 8 },
            { $0.stack[0] = .layer(Self.layer(Self.turned(0, .nan, .nan))) }, { $0.stack[0] = .layer(Self.layer(Self.turned(0, 0, .nan))) },
            { $0.stack[0] = .layer(Self.layer(Self.turned(0, 0, 0))) }, { $0.inserts[0].layer.pose = .rest },
        ]
        for (name, repair) in zip(order, repairs) {
            #expect(Self.failure([all]) == .invalidSprite(index: 0, .valueNotFinite(name)))
            repair(&all)
        }
        #expect(Self.failure([all]) == nil)
        // A value of the sprite itself is named before any of its placement; a sprite at rest has none to name.
        var faded = Self.sprite(Self.turned(.nan, 0, 0))
        faded.alpha = .nan
        #expect(Self.failure([faded]) == .invalidSprite(index: 0, .valueNotFinite("alpha")))
        #expect(Self.sprite(.rest).placementValues.isEmpty && Self.sprite(.cell(column: 0, count: 2)).placementValues.isEmpty)
        // A sprite that draws nothing is still checked.
        let hidden = Sprite(rect: PixelRect(x: 0, y: 0, width: 0, height: 4), layers: [Self.layer(Self.turned(.nan, 0, 0))])
        #expect(Self.failure([hidden]) == .invalidSprite(index: 0, .valueNotFinite("stack[0].layer.pose.turned.degrees")))
    }

    @Test func `E-XF-1 a canvas without area is refused`() {
        for (width, height) in [(Float(0), Float(16)), (16, 0), (-16, 16), (16, -1), (0, 0), (-0.0, 16)] {
            let sprite = Self.sprite(.rest, canvas: CanvasSize(width: width, height: height))
            #expect(Self.failure([Self.sprite(.rest), sprite]) == .invalidSprite(index: 1, .canvasNotPositive), "\(width) \(height)")
        }
        // The smallest canvas there is passes, and so does none.
        #expect(Self.failure([Self.sprite(.rest, canvas: CanvasSize(width: .leastNonzeroMagnitude, height: .leastNonzeroMagnitude))]) == nil)
        #expect(Self.failure([Self.sprite(.rest, canvas: nil)]) == nil)
        #expect(SpriteFault.canvasNotPositive.description == "its canvas has a side that is not positive")
    }

    @Test func `E-XF-1 a turn of 0 or of a whole turn is the rest pose bit for bit`() throws {
        var random = SplitMix64(seed: 0x4845_0501)
        for _ in 0..<1000 {
            let rect = PixelRect(
                x: Float.random(in: -500...500, using: &random), y: Float.random(in: -500...500, using: &random),
                width: Float.random(in: 0.5...300, using: &random), height: Float.random(in: 0.5...300, using: &random))
            let canvas = random.next() % 2 == 0 ? nil : CanvasSize(width: Float.random(in: 1...512, using: &random), height: Float.random(in: 1...512, using: &random))
            let pivot = (Float.random(in: -64...600, using: &random), Float.random(in: -64...600, using: &random))
            let rest = try Self.plan([Self.sprite(.rest, rect: rect, canvas: canvas)]).vertices
            for degrees: Float in [0, -0.0, 360, -360, 720, -1080] {
                let turned = try Self.plan([Self.sprite(Self.turned(degrees, pivot.0, pivot.1), rect: rect, canvas: canvas)]).vertices
                #expect(turned.map(\.bitPattern) == rest.map(\.bitPattern), "\(degrees) \(rect) \(pivot)")
            }
            // The rest pose is the rectangle itself, as a sprite was drawn before it had a pose.
            #expect(rest.prefix(2) == [rect.x, rect.y] && rest[16...17] == [rect.x + rect.width, rect.y + rect.height])
        }
    }

    @Test func `E-XF-1 quarter turns about integer pivots are exact`() throws {
        var random = SplitMix64(seed: 0x4845_0511)
        for index in 0..<1000 {
            let x = Float(Int.random(in: -200...200, using: &random)), y = Float(Int.random(in: -200...200, using: &random))
            let side = Float(Int.random(in: 1...128, using: &random))
            let rect = PixelRect(x: x, y: y, width: side, height: side)
            // The first and the last place a pivot can be on the canvas, then anywhere on it and off it.
            let pivot: (Float, Float) =
                switch index {
                case 0: (0, 0)
                case 1: (side, side)
                default: (Float(Int.random(in: -32...160, using: &random)), Float(Int.random(in: -32...160, using: &random)))
                }
            let (px, py) = (x + pivot.0, y + pivot.1)
            let rest = [SIMD2(x, y), SIMD2(x + side, y), SIMD2(x, y + side), SIMD2(x + side, y + side)]
            let maps: [(Float, (SIMD2<Float>) -> SIMD2<Float>)] = [
                (90, { SIMD2(px + ($0.y - py), py - ($0.x - px)) }),
                (180, { SIMD2(px - ($0.x - px), py - ($0.y - py)) }),
                (270, { SIMD2(px - ($0.y - py), py + ($0.x - px)) }),
                (-90, { SIMD2(px - ($0.y - py), py + ($0.x - px)) }),
                (-180, { SIMD2(px - ($0.x - px), py - ($0.y - py)) }),
                (-270, { SIMD2(px + ($0.y - py), py - ($0.x - px)) }),
                (450, { SIMD2(px + ($0.y - py), py - ($0.x - px)) }),
            ]
            for (degrees, expected) in maps {
                let drawn = try Self.corners(of: Self.sprite(Self.turned(degrees, pivot.0, pivot.1), rect: rect))
                #expect(drawn == rest.map(expected), "\(degrees) \(rect) \(pivot)")
            }
        }
        // The sines and cosines themselves.
        for (degrees, cos, sin) in [(0.0, 1.0, 0.0), (-0.0, 1, 0), (90, 0, 1), (180, -1, 0), (270, 0, -1), (-90, 0, -1), (-180, -1, 0), (-270, 0, 1), (360, 1, 0), (450, 0, 1), (-720, 1, 0)] {
            let unit = SpriteTransform.unit(degrees: degrees)
            #expect(unit.cos == cos && unit.sin == sin, "\(degrees)")
        }
        for degrees in [30.0, 45, 60, 135, -30, 300, 89.999, 90.001, 390] {
            let unit = SpriteTransform.unit(degrees: degrees)
            #expect(abs(unit.cos - cos(degrees * .pi / 180)) < 1e-12 && abs(unit.sin - sin(degrees * .pi / 180)) < 1e-12, "\(degrees)")
        }
        #expect(SpriteTransform.unit(degrees: 30).sin == sin(30 * Double.pi / 180))
    }

    @Test func `E-XF-1 a turn fixes its pivot and keeps every distance to it over 1000 seeded cases`() {
        var random = SplitMix64(seed: 0x4845_0521)
        for _ in 0..<1000 {
            let scale = Float.random(in: 0.25...4, using: &random)
            let canvas = CanvasSize(width: Float.random(in: 8...256, using: &random), height: Float.random(in: 8...256, using: &random))
            let rect = PixelRect(
                x: Float.random(in: -200...200, using: &random), y: Float.random(in: -200...200, using: &random),
                width: canvas.width * scale, height: canvas.height * scale)
            let pivot = CanvasPoint(x: Float.random(in: 0...canvas.width, using: &random), y: Float.random(in: 0...canvas.height, using: &random))
            let degrees = Float.random(in: -720...720, using: &random)
            let sprite = Sprite(rect: rect, layers: [], canvas: canvas)
            let map = SpriteTransform(pose: .turned(degrees: degrees, pivot: pivot), in: sprite)
            let back = SpriteTransform(pose: .turned(degrees: -degrees, pivot: pivot), in: sprite)
            let centre = SIMD2(rect.x + pivot.x * scale, rect.y + pivot.y * scale)
            #expect(Self.distance(map.apply(centre), centre) < 1e-3)
            let point = SIMD2(Float.random(in: -300...300, using: &random), Float.random(in: -300...300, using: &random))
            #expect(abs(Self.distance(map.apply(point), centre) - Self.distance(point, centre)) < 4e-3)
            #expect(Self.distance(back.apply(map.apply(point)), point) < 4e-3)
            // A turn that is no whole turn moves every point but the pivot.
            let other = SIMD2(centre.x + 50, centre.y)
            let whole = abs(degrees.truncatingRemainder(dividingBy: 360))
            if whole > 1 && whole < 359 {
                #expect(Self.distance(map.apply(other), other) > 0.5)
            }
            // Counter-clockwise on screen: a point right of the pivot goes up for an angle in (0, 180).
            let small = SpriteTransform(pose: .turned(degrees: Float.random(in: 1...179, using: &random), pivot: pivot), in: sprite)
            #expect(small.apply(other).y < centre.y)
        }
    }

    // MARK: positions past what a Float holds

    static let origin = PixelRect(x: 0, y: 0, width: 16, height: 16)
    static let largest = Float.greatestFiniteMagnitude
    /// 2^127: twice it is the first magnitude that narrows to infinity. The value below it, doubled, is the largest
    /// `Float` there is.
    static let half = Float(sign: .plus, exponent: 127, significand: 1)
    static let quarter = Float(sign: .plus, exponent: 126, significand: 1)

    static func unplaced(_ layer: Int, sprite: Int = 0) -> EngineError {
        .invalidSprite(index: sprite, .positionNotFinite(layer: layer))
    }

    @Test func `E-XF-1 a pivot that puts a corner past the largest Float is refused`() throws {
        let canvas = CanvasSize(width: 8, height: 8)
        // A half turn about canvas (p, 0) shown at 2x draws x at 4p - x: the largest p that still draws puts the
        // corners at the largest Float, and the next Float up puts them past it.
        let last = Self.sprite(Self.turned(180, Self.quarter.nextDown, 0), rect: Self.origin, canvas: canvas)
        #expect(try Self.corners(of: last) == [SIMD2(Self.largest, 0), SIMD2(Self.largest, 0), SIMD2(Self.largest, -16), SIMD2(Self.largest, -16)])
        let first = Self.sprite(Self.turned(180, Self.quarter, 0), rect: Self.origin, canvas: canvas)
        #expect(Self.failure([last, first]) == Self.unplaced(0, sprite: 1))
        #expect(Self.failure([Self.sprite(Self.turned(180, 3e38, 0), rect: Self.origin, canvas: canvas)]) == Self.unplaced(0))
        // The other way, and the same pivot at rest or turned by nothing, which moves no corner.
        let lastLeft = Self.sprite(Self.turned(180, -Self.quarter.nextDown, 0), rect: Self.origin, canvas: canvas)
        #expect(try Self.corners(of: lastLeft).map(\.x) == [-Self.largest, -Self.largest, -Self.largest, -Self.largest])
        #expect(Self.failure([Self.sprite(Self.turned(180, -Self.quarter, 0), rect: Self.origin, canvas: canvas)]) == Self.unplaced(0))
        #expect(Self.failure([Self.sprite(Self.turned(360, Self.largest, Self.largest), rect: Self.origin, canvas: canvas)]) == nil)
        // In y, at one canvas pixel per target pixel: y is drawn at 2p - y.
        let lastDown = Self.sprite(Self.turned(180, 0, Self.half.nextDown), rect: Self.origin)
        #expect(try Self.corners(of: lastDown) == [SIMD2(0, Self.largest), SIMD2(-16, Self.largest), SIMD2(0, Self.largest), SIMD2(-16, Self.largest)])
        #expect(Self.failure([Self.sprite(Self.turned(180, 0, Self.half), rect: Self.origin)]) == Self.unplaced(0))
        #expect(Self.failure([Self.sprite(Self.turned(180, 0, -Self.half), rect: Self.origin)]) == Self.unplaced(0))
        // The layer named is its place among the layers drawn, bottom first, inserts at their slots.
        let bad = Self.layer(Self.turned(180, Self.half, 0))
        let stacked = Sprite(rect: Self.origin, layers: [Self.layer(.rest), bad, bad])
        #expect(Self.failure([stacked]) == Self.unplaced(1))
        let inserted = Sprite(
            rect: Self.origin, stack: [.layer(Self.layer(.rest)), .slot("s"), .layer(Self.layer(.rest))],
            inserts: [Sprite.Insert(slot: "s", layer: Self.layer(.rest)), Sprite.Insert(slot: "s", layer: bad)])
        #expect(Self.failure([inserted]) == Self.unplaced(2))
        #expect(SpriteFault.positionNotFinite(layer: 2).description == "layer 2 is drawn at a position that is not finite")
    }

    @Test func `E-XF-1 a layer is refused for where it would be drawn whether or not it draws`() throws {
        let pose = Self.turned(180, Self.half, 0)
        // Nothing left of the layer, of the sprite, or a texture that is not resident: the same refusal.
        let absent = Sprite(rect: Self.origin, layers: [SpriteLayer(fill: .color(.red), intensity: 0, pose: pose)])
        #expect(Self.failure([absent]) == Self.unplaced(0))
        let faded = Sprite(rect: Self.origin, layers: [Self.layer(pose)], alpha: 0)
        #expect(Self.failure([faded]) == Self.unplaced(0))
        let pending = Sprite(rect: Self.origin, layers: [Self.layer(pose, fill: .texture("pending"))])
        #expect(Self.failure([pending], table: Self.table) == Self.unplaced(0))
        // A sprite without area has no corners: it draws nothing and is not refused for them.
        let flat = Sprite(rect: PixelRect(x: 0, y: 0, width: 0, height: 16), layers: [Self.layer(pose)], mirrorAxis: Self.half)
        #expect(try Self.plan([flat]).draws.isEmpty)
        // A value of the description is named before a position.
        var unreal = absent
        unreal.alpha = .nan
        #expect(Self.failure([unreal]) == .invalidSprite(index: 0, .valueNotFinite("alpha")))
    }

    @Test func `E-XF-1 each corner alone past the largest Float refuses the layer`() {
        // A square of side S = 2^126 at the origin, turned 45 degrees about its top-left corner and mirrored about
        // canvas x = a: x is drawn at 2a - (x cos + y sin). Each case sends one corner past 4S = 2^128 and keeps
        // the other three inside.
        let side = Self.quarter
        let rect = PixelRect(x: 0, y: 0, width: side, height: side)
        let corners = [SIMD2<Float>(0, 0), SIMD2(side, 0), SIMD2(0, side), SIMD2(side, side)]
        let cases: [(degrees: Float, axis: Float, corner: Int)] = [
            (45, 2 * side, 0), (-45, -1.75 * side, 1), (-45, 1.75 * side, 2), (45, -1.5 * side, 3),
        ]
        for (degrees, axis, corner) in cases {
            let sprite = Self.sprite(Self.turned(degrees, 0, 0), rect: rect, mirrorAxis: axis)
            let map = SpriteTransform(pose: Self.turned(degrees, 0, 0), in: sprite)
            let finite = corners.map { map.apply($0).x.isFinite && map.apply($0).y.isFinite }
            #expect(finite == (0..<4).map { $0 != corner }, "\(degrees) \(axis)")
            #expect(!map.isFinite(over: rect))
            #expect(Self.failure([sprite]) == Self.unplaced(0), "\(degrees) \(axis)")
            // The same turn with the axis a quarter of the way back keeps all four.
            let near = Self.sprite(Self.turned(degrees, 0, 0), rect: rect, mirrorAxis: axis / 2)
            #expect(Self.failure([near]) == nil && SpriteTransform(pose: Self.turned(degrees, 0, 0), in: near).isFinite(over: rect))
        }
    }

    // MARK: E-XF-4

    static let strip = TextureRegion(name: "strip", x: 32, y: 8, width: 64, height: 8)
    static let table = TextureTable.testing(
        resident: ["page": (128, 16), "whole": (64, 8)],
        regions: ["page": [
            strip, TextureRegion(name: "odd", x: 0, y: 0, width: 30, height: 8),
            TextureRegion(name: "trimmed", x: 0, y: 8, width: 16, height: 8, trim: TextureTrim(sourceWidth: 32, sourceHeight: 8, offsetX: 8, offsetY: 0)),
        ]],
        nonResident: ["pending"])
    static let cellRect = PixelRect(x: 4, y: 4, width: 8, height: 8)

    static func cell(_ column: Int, _ count: Int, fill: Quad.Fill = .region("page", "strip", .linear)) -> Sprite {
        sprite(.cell(column: column, count: count), rect: cellRect, fill: fill)
    }

    @Test func `E-XF-4 the plan clamps a cell to itself`() throws {
        for column in 0..<8 {
            let plan = try Self.plan([Self.cell(column, 8)], table: Self.table)
            // The cell's eighth of the region, over the page: u from (32 + 8k) / 128, v from 8 / 16.
            let u0 = Float(32 + 8 * column) / 128, u1 = Float(40 + 8 * column) / 128
            #expect(Self.uvs(plan) == [SIMD2(u0, 0.5), SIMD2(u1, 0.5), SIMD2(u0, 1), SIMD2(u1, 1)])
            // Drawn over the sprite's whole rectangle, never turned.
            #expect(Self.corners(plan) == [SIMD2(4, 4), SIMD2(12, 4), SIMD2(4, 12), SIMD2(12, 12)])
            guard case .texture(_, let draw) = plan.draws[0].source else {
                Issue.record("a cell of a region is a textured draw")
                continue
            }
            // Sampling stays half a texel inside the cell: no neighbour is read.
            #expect(draw.clampMin == SIMD2(u0 + 0.5 / 128, 0.5 + 0.5 / 16) && draw.clampMax == SIMD2(u1 - 0.5 / 128, 1 - 0.5 / 16))
            #expect(draw.lod == 0 && draw.linear)
            // It is the plan of the cell as a region of its own.
            let own = FramePlan.geometry(
                Self.cellRect, RegionPlanTests.info(128, 16, levels: 1, regions: []),
                TextureRegion(name: "strip", x: 32 + 8 * column, y: 8, width: 8, height: 8), .linear, regionClamp: true)
            #expect(draw.clampMin == own.draw.clampMin && draw.clampMax == own.draw.clampMax && own.uv == SIMD4(u0, 0.5, u1, 1))
        }
        // A whole texture is a sheet too: column 5 of 8 over a 64-texel page.
        let whole = try Self.plan([Self.cell(5, 8, fill: .texture("whole"))], table: Self.table)
        #expect(Self.uvs(whole) == [SIMD2(0.625, 0), SIMD2(0.75, 0), SIMD2(0.625, 1), SIMD2(0.75, 1)])
        // One cell is the whole region, and a resting layer shows all of its region.
        let single = try Self.plan([Self.cell(0, 1)], table: Self.table)
        let rest = try Self.plan([Self.sprite(.rest, rect: Self.cellRect, fill: .region("page", "strip", .linear))], table: Self.table)
        #expect(Self.uvs(single) == Self.uvs(rest) && Self.uvs(rest) == [SIMD2(0.25, 0.5), SIMD2(0.75, 0.5), SIMD2(0.25, 1), SIMD2(0.75, 1)])
        // The cell as a region, directly: name and row kept, the column's texels.
        #expect(try FramePlan.column(3, of: 4, in: Self.strip) == TextureRegion(name: "strip", x: 80, y: 8, width: 16, height: 8))
        #expect(try FramePlan.column(0, of: 64, in: Self.strip) == TextureRegion(name: "strip", x: 32, y: 8, width: 1, height: 8))
        #expect(try FramePlan.column(63, of: 64, in: Self.strip) == TextureRegion(name: "strip", x: 95, y: 8, width: 1, height: 8))
    }

    @Test func `E-XF-4 a cell outside its sheet is refused`() {
        for (column, count) in [(-1, 8), (8, 8), (9, 8), (0, 0), (0, -1), (-1, -1), (1, 1), (Int.max, 8), (0, Int.min)] {
            #expect(
                Self.failure([Self.cell(0, 8), Self.cell(column, count)], table: Self.table)
                    == .invalidSprite(index: 1, .cellOutOfRange(column: column, count: count)), "\(column) \(count)")
            // Whatever the fill: the rule is on the description.
            #expect(Self.failure([Self.cell(column, count, fill: .color(.red))]) == .invalidSprite(index: 0, .cellOutOfRange(column: column, count: count)))
        }
        // In an insert too, once it has its slot.
        let inserted = Sprite(
            rect: Self.cellRect, stack: [.slot("s")],
            inserts: [Sprite.Insert(slot: "s", layer: Self.layer(.cell(column: 2, count: 2)))])
        #expect(Self.failure([inserted]) == .invalidSprite(index: 0, .cellOutOfRange(column: 2, count: 2)))
        // The first and the last column pass.
        #expect(Self.failure([Self.cell(0, 8), Self.cell(7, 8)], table: Self.table) == nil)
        #expect(SpriteFault.cellOutOfRange(column: 8, count: 8).description == "column 8 is not one of a sheet of 8")
    }

    @Test func `E-XF-4 a sheet that does not divide or is trimmed is refused`() {
        let good = Self.cell(0, 8)
        #expect(
            Self.failure([good, Self.cell(1, 8, fill: .region("page", "odd", .nearest))], table: Self.table)
                == .invalidSprite(index: 1, .sheetNotDivisible(width: 30, count: 8)))
        #expect(Self.failure([Self.cell(2, 7, fill: .texture("whole"))], table: Self.table) == .invalidSprite(index: 0, .sheetNotDivisible(width: 64, count: 7)))
        #expect(Self.failure([Self.cell(1, 3, fill: .region("page", "odd", .nearest))], table: Self.table) == nil)
        #expect(
            Self.failure([good, good, Self.cell(0, 2, fill: .region("page", "trimmed", .linear))], table: Self.table)
                == .invalidSprite(index: 2, .sheetTrimmed))
        // At rest the same regions draw.
        #expect(Self.failure([Self.sprite(.rest, fill: .region("page", "trimmed", .linear)), Self.sprite(.rest, fill: .region("page", "odd", .linear))], table: Self.table) == nil)
        // A region or a texture that is not there is what it was before there were cells.
        #expect(Self.failure([Self.cell(0, 8, fill: .region("page", "none", .linear))], table: Self.table) == .missingRegion("page", "none"))
        #expect(Self.failure([Self.cell(0, 8, fill: .texture("none"))], table: Self.table) == .missingTexture("none"))
        // The function itself never divides by nothing.
        #expect(throws: SpriteFault.sheetNotDivisible(width: 64, count: 0)) { try FramePlan.column(0, of: 0, in: Self.strip) }
        #expect(throws: SpriteFault.sheetNotDivisible(width: 64, count: -8)) { try FramePlan.column(0, of: -8, in: Self.strip) }
        #expect(throws: SpriteFault.sheetNotDivisible(width: 64, count: 65)) { try FramePlan.column(0, of: 65, in: Self.strip) }
        #expect(SpriteFault.sheetNotDivisible(width: 30, count: 8).description == "a sheet 30 texels wide does not divide into 8 columns")
        #expect(SpriteFault.sheetTrimmed.description == "a sheet cannot be a trimmed region")
    }

    @Test func `E-XF-4 a cell without a texture to show draws what the fill draws`() throws {
        // A colour has no cells.
        let colour = try Self.plan([Self.cell(3, 8, fill: .color(.green))])
        #expect(colour.draws.map(\.source) == [.color(.green)] && Self.corners(colour) == [SIMD2(4, 4), SIMD2(12, 4), SIMD2(4, 12), SIMD2(12, 12)])
        // A texture that is not resident draws nothing, or the placeholder over the rest rectangle.
        let pending = Self.cell(3, 8, fill: .texture("pending"))
        #expect(try Self.plan([pending], table: Self.table).draws.isEmpty)
        let placed = try Self.plan([pending], options: RenderOptions(nonResident: .placeholder(.blue)), table: Self.table)
        #expect(placed.draws.map(\.source) == [.color(.blue)] && Self.corners(placed) == Self.corners(colour))
        #expect(placed.nonResident == ["pending"])
        // A missing one draws the fallback when asked, for a texture and for a region.
        let options = RenderOptions(missingTexture: .fallback)
        for fill in [Quad.Fill.texture("none"), .region("page", "none", .linear)] {
            let fallback = try Self.plan([Self.cell(3, 8, fill: fill)], options: options, table: Self.table)
            #expect(fallback.draws.map(\.source) == [.color(RenderOptions.fallbackColor)])
        }
        // A turned part whose texture is not resident: the placeholder turns with it.
        let turning = Self.sprite(Self.turned(90, 0, 0), rect: Self.cellRect, fill: .texture("pending"))
        let turned = try Self.plan([turning], options: RenderOptions(nonResident: .placeholder(.blue)), table: Self.table)
        #expect(Self.corners(turned) == [SIMD2(4, 4), SIMD2(4, -4), SIMD2(12, 4), SIMD2(12, -4)])
    }

    // MARK: E-XF-6

    @Test func `E-XF-6 a mirror axis that is not finite is refused`() {
        for bad in Self.unreal {
            #expect(Self.failure([Self.sprite(.rest), Self.sprite(.rest, mirrorAxis: bad)]) == .invalidSprite(index: 1, .valueNotFinite("mirrorAxis")))
        }
        #expect(Self.failure([Self.sprite(.rest, mirrorAxis: 0), Self.sprite(.rest, mirrorAxis: -1e6)]) == nil)
    }

    @Test func `E-XF-6 a mirror axis that puts a corner past the largest Float is refused`() throws {
        // About canvas x = a, x is drawn at 2a - x. The largest axis that still draws puts the corners at the
        // largest Float; the next Float up, 2^127, puts them past it.
        let last = Self.sprite(.rest, rect: Self.origin, mirrorAxis: Self.half.nextDown)
        #expect(try Self.corners(of: last) == [SIMD2(Self.largest, 0), SIMD2(Self.largest, 0), SIMD2(Self.largest, 16), SIMD2(Self.largest, 16)])
        let first = Self.sprite(.rest, rect: Self.origin, mirrorAxis: Self.half)
        #expect(Self.failure([last, first]) == Self.unplaced(0, sprite: 1))
        #expect(Self.failure([Self.sprite(.rest, rect: Self.origin, mirrorAxis: 3e38)]) == Self.unplaced(0))
        // Left of the canvas the same.
        let lastLeft = Self.sprite(.rest, rect: Self.origin, mirrorAxis: -Self.half.nextDown)
        #expect(try Self.corners(of: lastLeft).map(\.x) == [-Self.largest, -Self.largest, -Self.largest, -Self.largest])
        #expect(Self.failure([Self.sprite(.rest, rect: Self.origin, mirrorAxis: -Self.half)]) == Self.unplaced(0))
        // The axis is in canvas pixels: shown at 2x, half the axis is as far.
        let canvas = CanvasSize(width: 8, height: 8)
        #expect(Self.failure([Self.sprite(.rest, rect: Self.origin, canvas: canvas, mirrorAxis: Self.quarter.nextDown)]) == nil)
        #expect(Self.failure([Self.sprite(.rest, rect: Self.origin, canvas: canvas, mirrorAxis: Self.quarter)]) == Self.unplaced(0))
        // A wide rectangle with only its left or only its right corners past the range.
        let wide = PixelRect(x: 0, y: 0, width: Self.half, height: 16)
        #expect(Self.failure([Self.sprite(.rest, rect: wide, mirrorAxis: Self.half)]) == Self.unplaced(0))
        #expect(Self.failure([Self.sprite(.rest, rect: wide, mirrorAxis: -Self.quarter)]) == Self.unplaced(0))
        #expect(Self.failure([Self.sprite(.rest, rect: wide, mirrorAxis: Self.quarter)]) == nil)
    }

    @Test func `E-XF-6 the axis at the canvas edges, a scaled canvas and a mirrored turn`() throws {
        // The rectangle spans x 10...26. About its left edge the sprite lands wholly left of it, and about its
        // right edge wholly right; the top-left corner of the part is now on the right.
        #expect(try Self.corners(of: Self.sprite(.rest, mirrorAxis: 0)) == [SIMD2(10, 20), SIMD2(-6, 20), SIMD2(10, 36), SIMD2(-6, 36)])
        #expect(try Self.corners(of: Self.sprite(.rest, mirrorAxis: 16)) == [SIMD2(42, 20), SIMD2(26, 20), SIMD2(42, 36), SIMD2(26, 36)])
        // About the middle it flips in place, and about an anchor off the middle it moves: x becomes 2 * 15 - x.
        #expect(try Self.corners(of: Self.sprite(.rest, mirrorAxis: 8)) == [SIMD2(26, 20), SIMD2(10, 20), SIMD2(26, 36), SIMD2(10, 36)])
        #expect(try Self.corners(of: Self.sprite(.rest, mirrorAxis: 5)) == [SIMD2(20, 20), SIMD2(4, 20), SIMD2(20, 36), SIMD2(4, 36)])
        // The uv stay with their corners, so the texels are mirrored; y is untouched.
        let plan = try Self.plan([Self.sprite(.rest, mirrorAxis: 5)])
        #expect(Self.uvs(plan) == [SIMD2(0, 0), SIMD2(1, 0), SIMD2(0, 1), SIMD2(1, 1)])
        // The axis is in canvas pixels: 2.5 on an 8-pixel canvas is 5 on the 16-pixel one.
        let scaled = Self.sprite(.rest, canvas: CanvasSize(width: 8, height: 8), mirrorAxis: 2.5)
        #expect(try Self.corners(of: scaled) == [SIMD2(20, 20), SIMD2(4, 20), SIMD2(20, 36), SIMD2(4, 36)])
        // The mirror comes after the turn: a part turned +90 in a mirrored sprite is drawn as the mirrored part
        // turned -90 about the mirrored pivot.
        var random = SplitMix64(seed: 0x4845_0516)
        for _ in 0..<1000 {
            let axis = Float(Int.random(in: -8...24, using: &random))
            let pivot = CanvasPoint(x: Float(Int.random(in: 0...16, using: &random)), y: Float(Int.random(in: 0...16, using: &random)))
            let degrees = Float([90, 180, 270, -90][Int(random.next() % 4)])
            let mirrored = Sprite(rect: Self.rect, layers: [], mirrorAxis: axis)
            let plain = Sprite(rect: Self.rect, layers: [])
            let both = SpriteTransform(pose: .turned(degrees: degrees, pivot: pivot), in: mirrored)
            let flip = SpriteTransform(pose: .rest, in: mirrored)
            let opposite = SpriteTransform(pose: .turned(degrees: -degrees, pivot: CanvasPoint(x: 2 * axis - pivot.x, y: pivot.y)), in: plain)
            let point = SIMD2(Float(Int.random(in: -40...60, using: &random)), Float(Int.random(in: -40...60, using: &random)))
            #expect(both.apply(point) == opposite.apply(flip.apply(point)))
            // And it is not the turn alone, nor the unmirrored turn.
            #expect(both != SpriteTransform(pose: .turned(degrees: degrees, pivot: pivot), in: plain))
        }
        // In the plan: a quarter turn about the top-left corner, then the mirror about x = 15.
        #expect(try Self.corners(of: Self.sprite(Self.turned(90, 0, 0), mirrorAxis: 5)) == [SIMD2(20, 20), SIMD2(20, 4), SIMD2(4, 20), SIMD2(4, 4)])
    }

    @Test func `E-XF-6 mirroring twice is the identity and fixes the axis over 1000 seeded cases`() {
        var random = SplitMix64(seed: 0x4845_0506)
        for _ in 0..<1000 {
            let canvas = CanvasSize(width: Float.random(in: 32...256, using: &random), height: Float.random(in: 32...256, using: &random))
            let rect = PixelRect(
                x: Float.random(in: -200...200, using: &random), y: Float.random(in: -200...200, using: &random),
                width: Float.random(in: 16...256, using: &random), height: Float.random(in: 16...256, using: &random))
            let axis = Float.random(in: -32...canvas.width + 32, using: &random)
            let map = SpriteTransform(pose: .rest, in: Sprite(rect: rect, layers: [], canvas: canvas, mirrorAxis: axis))
            let point = SIMD2(Float.random(in: -300...300, using: &random), Float.random(in: -300...300, using: &random))
            #expect(Self.distance(map.apply(map.apply(point)), point) < 5e-3)
            // The line itself stays: the anchor is fixed.
            let line = rect.x + axis * rect.width / canvas.width
            let onLine = map.apply(SIMD2(line, point.y))
            #expect(abs(onLine.x - line) < 5e-3 && onLine.y == point.y)
            // Every other point changes sides and keeps its distance to the line and its y.
            let image = map.apply(point)
            #expect(abs((image.x - line) + (point.x - line)) < 5e-3 && image.y == point.y)
        }
    }

    // MARK: E-XF-8

    @Test func `E-XF-8 an angle that is not finite is refused`() {
        for bad in Self.unreal {
            let sprite = Self.sprite(Self.turned(bad, 8, 8))
            #expect(Self.failure([sprite]) == .invalidSprite(index: 0, .valueNotFinite("stack[0].layer.pose.turned.degrees")))
        }
        // The largest finite angle is an angle.
        #expect(Self.failure([Self.sprite(Self.turned(.greatestFiniteMagnitude, 8, 8)), Self.sprite(Self.turned(-1e30, 8, 8))]) == nil)
    }

    @Test func `E-XF-8 a turn is rigid at the canvas's aspect and squashed with a squashed rectangle`() throws {
        // One scale on both axes: every side keeps its length and the diagonals stay equal, at any angle.
        for degrees: Float in [0, 30, 45, 90, 137, -61] {
            for scale: Float in [1, 0.5, 3] {
                let rect = PixelRect(x: 7, y: 9, width: 20 * scale, height: 20 * scale)
                let c = try Self.corners(of: Self.sprite(Self.turned(degrees, 13, 4), rect: rect, canvas: CanvasSize(width: 20, height: 20)))
                for (a, b) in [(0, 1), (0, 2), (1, 3), (2, 3)] {
                    #expect(abs(Self.distance(c[a], c[b]) - 20 * scale) < 1e-3, "\(degrees) \(scale)")
                }
                #expect(abs(Self.distance(c[0], c[3]) - Self.distance(c[1], c[2])) < 1e-3)
            }
        }
        // A square canvas in a 2:1 rectangle is squashed after the turn: target offset (dx, dy) from the pivot is
        // canvas (dx, 2 dy), turned to (2 dy, -dx), drawn at (2 dy, -dx / 2).
        let squashed = Self.sprite(Self.turned(90, 8, 8), rect: PixelRect(x: 0, y: 0, width: 16, height: 8), canvas: CanvasSize(width: 16, height: 16))
        #expect(try Self.corners(of: squashed) == [SIMD2(0, 8), SIMD2(0, 0), SIMD2(16, 8), SIMD2(16, 0)])
        let wide = Self.sprite(Self.turned(90, 4, 8), rect: PixelRect(x: 0, y: 0, width: 16, height: 8), canvas: CanvasSize(width: 16, height: 16))
        #expect(try Self.corners(of: wide) == [SIMD2(-4, 6), SIMD2(-4, -2), SIMD2(12, 6), SIMD2(12, -2)])
        // At 45 degrees the squashed square is no square: its diagonals differ.
        let c = try Self.corners(of: Self.sprite(Self.turned(45, 8, 8), rect: PixelRect(x: 0, y: 0, width: 16, height: 8), canvas: CanvasSize(width: 16, height: 16)))
        #expect(abs(Self.distance(c[0], c[3]) - Self.distance(c[1], c[2])) > 4)
    }
}
