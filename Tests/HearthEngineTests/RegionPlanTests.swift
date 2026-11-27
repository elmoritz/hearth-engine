import Foundation
@testable import HearthEngine
import HearthHarness
import Testing

/// Regions and trims in the plan: uv, clamp, level and geometry, computed on the CPU (E-TEX-3, E-TEX-4).
@Suite struct RegionPlanTests {
    static func info(_ width: Int, _ height: Int, levels: Int, regions: [TextureRegion], alpha: TextureAlpha = .premultiplied) -> TextureInfo {
        TextureInfo(
            id: "page", width: width, height: height, levelCount: levels, encoding: .rgba8, colorSpace: .linear, alpha: alpha,
            regions: Dictionary(uniqueKeysWithValues: regions.map { ($0.name, $0) }), bytes: 0)
    }

    static func rect(_ x: Float, _ y: Float, _ w: Float, _ h: Float) -> PixelRect {
        PixelRect(x: x, y: y, width: w, height: h)
    }

    // MARK: E-TEX-3

    @Test func `E-TEX-3 a region is found by name`() throws {
        let regions = [TextureRegion(name: "a", x: 16, y: 8, width: 16, height: 32), TextureRegion(name: "b", x: 0, y: 0, width: 64, height: 64)]
        let table = TextureTable.testing(resident: ["page": (64, 64)], regions: ["page": regions], levels: 7)
        let frame = FrameDescription(quads: [
            Quad(x: 0, y: 0, width: 16, height: 32, texture: "page", region: "a", sampling: .nearest),
            Quad(x: 0, y: 0, width: 64, height: 64, texture: "page", region: "b"),
        ])
        let plan = try FramePlan(frame: frame, target: RenderTarget(width: 64, height: 64), options: RenderOptions(), table: table)
        #expect(Array(plan.vertices[0..<4]) == [0, 0, 0.25, 0.125])
        #expect(Array(plan.vertices[16..<20]) == [16, 32, 0.5, 0.625])
        guard case .texture(slot: 0, let a) = plan.draws[0].source, case .texture(slot: 0, let b) = plan.draws[1].source else {
            Issue.record("regions not drawn from the page's slot")
            return
        }
        #expect(a == FramePlan.TexturedDraw(clampMin: SIMD2(16.5 / 64, 8.5 / 64), clampMax: SIMD2(31.5 / 64, 39.5 / 64), lod: 0, linear: false, multiplyAlpha: false))
        #expect(b.linear && b.lod == 0)
    }

    @Test func `E-TEX-3 an unknown region throws missingRegion, or draws the fallback when asked`() throws {
        let table = TextureTable.testing(resident: ["page": (8, 8)], regions: ["page": [TextureRegion(name: "a", x: 0, y: 0, width: 4, height: 4)]])
        let frame = FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: "page", region: "nope")])
        #expect(throws: EngineError.missingRegion("page", "nope")) {
            try FramePlan(frame: frame, target: RenderTarget(width: 8, height: 8), options: RenderOptions(), table: table)
        }
        let plan = try FramePlan(frame: frame, target: RenderTarget(width: 8, height: 8), options: RenderOptions(missingTexture: .fallback), table: table)
        #expect(plan.draws == [FramePlan.Draw(firstVertex: 0, source: .color(RenderOptions.fallbackColor), blend: .opaque)])
        // A region of an unknown texture is a missing texture; of a non-resident one, nothing.
        let unknown = FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: "other", region: "a")])
        #expect(throws: EngineError.missingTexture("other")) {
            try FramePlan(frame: unknown, target: RenderTarget(width: 8, height: 8), options: RenderOptions(), table: table)
        }
        let pending = TextureTable.testing(nonResident: ["other"])
        #expect(try FramePlan(frame: unknown, target: RenderTarget(width: 8, height: 8), options: RenderOptions(), table: pending).draws.isEmpty)
    }

    @Test func `E-TEX-3 every texture draw carries its quad's blend, fallbacks and placeholders too`() throws {
        let table = TextureTable.testing(
            resident: ["page": (8, 8)], regions: ["page": [TextureRegion(name: "a", x: 0, y: 0, width: 4, height: 4)]],
            nonResident: ["loading"])
        let over = Quad.Blend.premultipliedOver
        let frame = FrameDescription(quads: [
            Quad(x: 0, y: 0, width: 4, height: 4, color: .red),
            Quad(x: 0, y: 0, width: 4, height: 4, texture: "page", region: "a", sampling: .nearest, blend: over),
            Quad(x: 0, y: 0, width: 4, height: 4, texture: "page", blend: over),
            Quad(x: 0, y: 0, width: 4, height: 4, texture: "page", region: "nope", blend: over),
            Quad(x: 0, y: 0, width: 4, height: 4, texture: "absent", blend: over),
            Quad(x: 0, y: 0, width: 4, height: 4, texture: "loading", region: "a", blend: over),
        ])
        #expect(frame.quads[1].fill == .region("page", "a", .nearest) && frame.quads[1].blend == over)
        #expect(Quad(x: 0, y: 0, width: 1, height: 1, texture: "page", region: "a").blend == .opaque)
        let options = RenderOptions(missingTexture: .fallback, nonResident: .placeholder(.green))
        let plan = try FramePlan(frame: frame, target: RenderTarget(width: 8, height: 8), options: options, table: table)
        #expect(plan.draws.map(\.blend) == [.opaque, over, over, over, over, over])
        #expect(plan.draws[3].source == .color(RenderOptions.fallbackColor) && plan.draws[4].source == .color(RenderOptions.fallbackColor))
        #expect(plan.draws[5].source == .color(.green))
        // The order rule holds for textured quads as for colours.
        let late = FrameDescription(quads: [frame.quads[1], Quad(x: 0, y: 0, width: 4, height: 4, texture: "page", region: "a")])
        #expect(throws: EngineError.opaqueAfterBlended(index: 1)) {
            try FramePlan(frame: late, target: RenderTarget(width: 8, height: 8), options: options, table: table)
        }
    }

    @Test func `E-TEX-3 the level follows the scale and stops at the region's alignment`() {
        let green = TextureRegion(name: "green", x: 16, y: 16, width: 16, height: 16)
        let unaligned = TextureRegion(name: "u", x: 17, y: 17, width: 14, height: 14)
        let page = Self.info(64, 64, levels: 7, regions: [green, unaligned])
        func lod(_ region: TextureRegion, _ size: Float) -> Float {
            FramePlan.geometry(Self.rect(0, 0, size, size), page, region, .linear, regionClamp: true).draw.lod
        }
        #expect(lod(green, 32) == 0)
        #expect(lod(green, 16) == 0)
        #expect(lod(green, 8) == 1)
        #expect(lod(green, 4) == 2)
        #expect(abs(lod(green, 12) - log2(16 / 12)) < 1e-6)
        #expect(lod(green, 1) == 4)
        #expect(lod(green, 0.5) == 4)
        #expect(lod(unaligned, 2) == 0)
        // The clamp shrinks by half a texel of the coarsest level read: at level 4 the region is one texel.
        let deepest = FramePlan.geometry(Self.rect(0, 0, 1, 1), page, green, .linear, regionClamp: true).draw
        #expect(deepest.clampMin == SIMD2(24 / 64, 24 / 64) && deepest.clampMax == SIMD2(24 / 64, 24 / 64))
        let fractional = FramePlan.geometry(Self.rect(0, 0, 12, 12), page, green, .linear, regionClamp: true).draw
        #expect(fractional.clampMin == SIMD2(17 / 64, 17 / 64) && fractional.clampMax == SIMD2(31 / 64, 31 / 64))
        let unclamped = FramePlan.geometry(Self.rect(0, 0, 12, 12), page, green, .linear, regionClamp: false).draw
        #expect(unclamped.clampMin == SIMD2(0, 0) && unclamped.clampMax == SIMD2(1, 1))
    }

    @Test func `E-TEX-3 region uv stays inside its rectangle`() {
        var random = SplitMix64(seed: 0x7E3)
        for _ in 0..<1000 {
            let side = 1 << Int.random(in: 0...9, using: &random)
            let levels = Int.random(in: 1...TextureContainer.maximumLevelCount(width: side, height: side), using: &random)
            let w = Int.random(in: 1...side, using: &random)
            let h = Int.random(in: 1...side, using: &random)
            let region = TextureRegion(name: "r", x: Int.random(in: 0...(side - w), using: &random), y: Int.random(in: 0...(side - h), using: &random), width: w, height: h)
            let size = Float.random(in: 0.01...2048, using: &random)
            let page = Self.info(side, side, levels: levels, regions: [region])
            let draw = FramePlan.geometry(Self.rect(0, 0, size, size * Float.random(in: 0.25...4, using: &random)), page, region, .linear, regionClamp: true).draw
            let maxLevel = TextureContainer.maxLevel(of: region, width: side, height: side, levelCount: levels)
            #expect(draw.lod >= 0 && draw.lod <= Float(maxLevel))
            // Half a texel of the coarsest level read, in level-0 texels, never more than half the region.
            let half = 0.5 * Float(1 << Int(draw.lod.rounded(.up)))
            #expect(half <= Float(min(w, h)) / 2 || (region.x == 0 && region.y == 0 && w == side && h == side))
            let s = Float(side)
            #expect(draw.clampMin.x * s >= Float(region.x) + half - 1e-3)
            #expect(draw.clampMax.x * s <= Float(region.x + w) - half + 1e-3)
            #expect(draw.clampMin.y * s >= Float(region.y) + half - 1e-3)
            #expect(draw.clampMax.y * s <= Float(region.y + h) - half + 1e-3)
        }
    }

    // MARK: E-TEX-4

    @Test func `E-TEX-4 the trimmed quad is the trim's sub-rectangle`() {
        let trimmed = TextureRegion(name: "t", x: 8, y: 16, width: 24, height: 16, trim: TextureTrim(sourceWidth: 64, sourceHeight: 32, offsetX: 16, offsetY: 8))
        let page = Self.info(64, 64, levels: 4, regions: [trimmed])
        let geometry = FramePlan.geometry(Self.rect(10, 20, 128, 64), page, trimmed, .linear, regionClamp: true)
        #expect(geometry.left == 10 + 32 && geometry.top == 20 + 16 && geometry.right == 10 + 80 && geometry.bottom == 20 + 48)
        #expect(geometry.uv == SIMD4(0.125, 0.25, 0.5, 0.5))
        // The level comes from the canvas: 64 texels over 128 pixels is magnification.
        #expect(geometry.draw.lod == 0)
        #expect(FramePlan.geometry(Self.rect(0, 0, 16, 8), page, trimmed, .linear, regionClamp: true).draw.lod == 2)
    }

    @Test func `E-TEX-4 trimmed and full cells get the same level`() throws {
        let sheet = try TextureFixtures.sheet()
        let full = try TextureContainer(data: sheet.full)
        let trimmed = try TextureContainer(data: sheet.trimmed)
        let fullInfo = Self.info(full.width, full.height, levels: full.levelCount, regions: Array(full.regions.values))
        let trimmedInfo = Self.info(trimmed.width, trimmed.height, levels: trimmed.levelCount, regions: Array(trimmed.regions.values))
        for index in 0..<8 {
            let name = "cell\(index)"
            let a = try #require(full.regions[name])
            let b = try #require(trimmed.regions[name])
            #expect(TextureContainer.maxLevel(of: a, width: full.width, height: full.height, levelCount: 4) == 3)
            #expect(TextureContainer.maxLevel(of: b, width: trimmed.width, height: trimmed.height, levelCount: 4) == 3)
            for zoom: Float in [3, 2, 1.5, 1, 0.75, 0.5, 0.25, 0.125] {
                let rect = Self.rect(0, 0, 64 * zoom, 64 * zoom)
                let lodFull = FramePlan.geometry(rect, fullInfo, a, .linear, regionClamp: true).draw.lod
                let lodTrimmed = FramePlan.geometry(rect, trimmedInfo, b, .linear, regionClamp: true).draw.lod
                #expect(lodFull == lodTrimmed, "\(name) at \(zoom)")
            }
        }
        #expect(trimmed.width * trimmed.height < full.width * full.height)
    }

    @Test func `E-TEX-4 no trim, a trim touching each canvas edge`() {
        let plain = TextureRegion(name: "p", x: 0, y: 0, width: 8, height: 8)
        let page = Self.info(16, 16, levels: 1, regions: [plain])
        let geometry = FramePlan.geometry(Self.rect(3, 4, 16, 16), page, plain, .nearest, regionClamp: true)
        #expect(geometry.left == 3 && geometry.top == 4 && geometry.right == 19 && geometry.bottom == 20)
        let topLeft = TextureRegion(name: "tl", x: 0, y: 0, width: 4, height: 4, trim: TextureTrim(sourceWidth: 8, sourceHeight: 8, offsetX: 0, offsetY: 0))
        let bottomRight = TextureRegion(name: "br", x: 0, y: 0, width: 4, height: 4, trim: TextureTrim(sourceWidth: 8, sourceHeight: 8, offsetX: 4, offsetY: 4))
        let a = FramePlan.geometry(Self.rect(0, 0, 8, 8), page, topLeft, .nearest, regionClamp: true)
        let b = FramePlan.geometry(Self.rect(0, 0, 8, 8), page, bottomRight, .nearest, regionClamp: true)
        #expect([a.left, a.top, a.right, a.bottom] == [0, 0, 4, 4])
        #expect([b.left, b.top, b.right, b.bottom] == [4, 4, 8, 8])
    }

    @Test func `E-TEX-4 trim geometry`() {
        var random = SplitMix64(seed: 0x7E4)
        for _ in 0..<1000 {
            let sw = Int.random(in: 1...256, using: &random)
            let sh = Int.random(in: 1...256, using: &random)
            let w = Int.random(in: 1...sw, using: &random)
            let h = Int.random(in: 1...sh, using: &random)
            let trim = TextureTrim(sourceWidth: sw, sourceHeight: sh, offsetX: Int.random(in: 0...(sw - w), using: &random), offsetY: Int.random(in: 0...(sh - h), using: &random))
            let region = TextureRegion(name: "t", x: 0, y: 0, width: w, height: h, trim: trim)
            let page = Self.info(256, 256, levels: 1, regions: [region])
            let quad = Self.rect(Float.random(in: -100...100, using: &random), Float.random(in: -100...100, using: &random), Float.random(in: 0.5...500, using: &random), Float.random(in: 0.5...500, using: &random))
            let g = FramePlan.geometry(quad, page, region, .linear, regionClamp: true)
            let tolerance: Float = 1e-3
            #expect(g.left >= quad.x - tolerance && g.right <= quad.x + quad.width + tolerance)
            #expect(g.top >= quad.y - tolerance && g.bottom <= quad.y + quad.height + tolerance)
            // The drawn size scales with the quad: the share of the canvas the trim covers.
            #expect(abs((g.right - g.left) / quad.width - Float(w) / Float(sw)) < 1e-4)
            #expect(abs((g.bottom - g.top) / quad.height - Float(h) / Float(sh)) < 1e-4)
        }
    }

    // MARK: E-TEX-1, the plan half

    @Test func `E-TEX-1 a straight page is multiplied once, a premultiplied one never`() throws {
        let region = TextureRegion(name: "r", x: 0, y: 0, width: 4, height: 4)
        let straight = FramePlan.geometry(Self.rect(0, 0, 4, 4), Self.info(4, 4, levels: 1, regions: [region], alpha: .straight), region, .nearest, regionClamp: true)
        let premultiplied = FramePlan.geometry(Self.rect(0, 0, 4, 4), Self.info(4, 4, levels: 1, regions: [region]), region, .nearest, regionClamp: true)
        #expect(straight.draw.multiplyAlpha && !premultiplied.draw.multiplyAlpha)
        let table = TextureTable.testing(resident: ["s": (4, 4)], alpha: .straight)
        let plan = try FramePlan(frame: FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: "s")]), target: RenderTarget(width: 4, height: 4), options: RenderOptions(), table: table)
        guard case .texture(_, let draw) = plan.draws[0].source else {
            Issue.record("not textured")
            return
        }
        #expect(draw.multiplyAlpha && !draw.linear)
        #expect(FramePlan.named(FrameDescription(quads: [Quad(x: 0, y: 0, width: 1, height: 1, color: .red), Quad(x: 0, y: 0, width: 1, height: 1, texture: "s"), Quad(x: 0, y: 0, width: 1, height: 1, texture: "t", region: "r")])) == ["s", "t"])
    }
}
