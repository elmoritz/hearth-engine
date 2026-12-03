import Foundation
@testable import HearthEngine
import HearthHarness
import Testing

/// Sprites on the CPU: the stack with its slots, and what the plan makes of layers, tint, alpha, intensity and
/// fill modes (E-BLEND-1..3, -5..7). No GPU.
@Suite struct SpriteStackTests {
    static let target = RenderTarget(width: 16, height: 16)
    static let rect = PixelRect(x: 0, y: 0, width: 4, height: 4)
    static let over = Quad.Blend.premultipliedOver

    static func layer(_ color: RGBA8, _ kind: SpriteLayer.Kind = .surface, intensity: Float = 1) -> SpriteLayer {
        SpriteLayer(fill: .color(color), kind: kind, intensity: intensity)
    }

    static func plan(
        _ sprites: [Sprite], quads: [Quad] = [], options: RenderOptions = RenderOptions(), table: TextureTable = .testing()
    ) throws(EngineError) -> FramePlan {
        try FramePlan(frame: FrameDescription(quads: quads, sprites: sprites), target: target, options: options, table: table)
    }

    static func failure(_ sprites: [Sprite], table: TextureTable = .testing()) -> EngineError? {
        do throws(EngineError) {
            _ = try plan(sprites, table: table)
            return nil
        } catch {
            return error
        }
    }

    static func fault(_ sprite: Sprite) -> SpriteFault? {
        do throws(SpriteFault) {
            _ = try sprite.resolvedLayers()
            return nil
        } catch {
            return error
        }
    }

    /// The colours of a plan's draws, in order.
    static func colors(_ plan: FramePlan) -> [RGBA8] {
        plan.draws.compactMap { draw in
            if case .color(let color) = draw.source { color } else { nil }
        }
    }

    /// A colour that names its index, so an order can be read back.
    static func numbered(_ index: Int) -> RGBA8 {
        RGBA8(UInt8(index % 256), UInt8(index / 256), 7, 255)
    }

    static func unit(_ value: Float) -> Float {
        min(max(value, 0), 1)
    }

    static func randomUnit(_ random: inout SplitMix64) -> Float {
        switch random.next() % 6 {
        case 0: 0
        case 1: 1
        case 2: -0.5
        case 3: 1.5
        default: Float(random.next() % 1000) / 999
        }
    }

    /// A sprite of numbered colour layers, slots and inserts, and the layers it should resolve to.
    static func randomSprite(_ random: inout SplitMix64) -> (sprite: Sprite, resolved: [SpriteLayer]) {
        var next = 0
        func makeLayer(_ random: inout SplitMix64) -> SpriteLayer {
            next += 1
            return layer(numbered(next), random.next() % 3 == 0 ? .glow : .surface, intensity: randomUnit(&random))
        }
        var stack = [Sprite.Element]()
        var slots = [String]()
        for _ in 0..<Int(random.next() % 7) {
            if random.next() % 3 == 0 {
                slots.append("slot \(slots.count)")
                stack.append(.slot(slots[slots.count - 1]))
            } else {
                stack.append(.layer(makeLayer(&random)))
            }
        }
        var inserts = [Sprite.Insert]()
        if !slots.isEmpty {
            for _ in 0..<Int(random.next() % 5) {
                inserts.append(Sprite.Insert(slot: slots[Int(random.next() % UInt64(slots.count))], layer: makeLayer(&random)))
            }
        }
        // The expectation by position: a slot's inserts follow everything declared below it.
        var resolved = [SpriteLayer]()
        for element in stack {
            switch element {
            case .layer(let layer): resolved.append(layer)
            case .slot(let name): resolved += inserts.filter { $0.slot == name }.map(\.layer)
            }
        }
        let mode: Sprite.FillMode =
            switch random.next() % 4 {
            case 0: .silhouette(numbered(9))
            case 1: .desaturated(amount: randomUnit(&random), dim: randomUnit(&random))
            default: .plain
            }
        let sprite = Sprite(
            rect: rect, stack: stack, inserts: inserts, tint: random.next() % 2 == 0 ? .white : RGBA8(200, 100, 50, 255),
            alpha: randomUnit(&random), mode: mode)
        return (sprite, resolved)
    }

    /// Whether the plan draws `layer` of `sprite`, by the rules the types document.
    static func isDrawn(_ layer: SpriteLayer, of sprite: Sprite) -> Bool {
        if case .silhouette = sprite.mode, layer.kind == .glow { return false }
        return unit(sprite.alpha) * unit(layer.intensity) > 0
    }

    static func permutations(_ count: Int) -> [[Int]] {
        guard count > 1 else { return [Array(0..<count)] }
        return permutations(count - 1).flatMap { shorter in
            (0...shorter.count).map { at in
                var longer = shorter
                longer.insert(count - 1, at: at)
                return longer
            }
        }
    }

    // MARK: E-BLEND-1

    @Test func `E-BLEND-1 sprites draw after the quads and in their order`() throws {
        let sprites = [
            Sprite(rect: Self.rect, layers: [Self.layer(.red), Self.layer(.green), Self.layer(.blue)]),
            Sprite(rect: PixelRect(x: 4, y: 4, width: 2, height: 2), layers: [Self.layer(.white), Self.layer(.black)]),
        ]
        let cyan = RGBA8(0, 255, 255)
        let quads = [Quad(x: 0, y: 0, width: 16, height: 16, color: .magenta), Quad(x: 1, y: 1, width: 1, height: 1, color: cyan, blend: Self.over)]
        let plan = try Self.plan(sprites, quads: quads)
        #expect(Self.colors(plan) == [.magenta, cyan, .red, .green, .blue, .white, .black])
        // One place per draw, in the draws' order: a draw's vertices are where its index says.
        let corners: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(1, 1), SIMD2(0, 0), SIMD2(0, 0), SIMD2(0, 0), SIMD2(4, 4), SIMD2(4, 4)]
        #expect(plan.places.map(\.topLeft) == corners)
        #expect(plan.draws.map(\.blend) == [.opaque, Self.over, Self.over, Self.over, Self.over, Self.over, Self.over])
        // Every layer covers the sprite's rectangle.
        try #require(plan.vertices.count == 7 * 24)
        #expect(Array(plan.vertices[48..<52]) == [0, 0, 0, 0] && Array(plan.vertices[64..<68]) == [4, 4, 1, 1])
        #expect(Array(plan.vertices[120..<124]) == [4, 4, 0, 0] && Array(plan.vertices[136..<140]) == [6, 6, 1, 1])
        // Swapping two layers swaps their draws and nothing else.
        var swapped = sprites
        swapped[0].stack.swapAt(0, 2)
        #expect(Self.colors(try Self.plan(swapped, quads: quads)) == [.magenta, cyan, .blue, .green, .red, .white, .black])
    }

    @Test func `E-BLEND-1 a sprite that is not finite or names a missing texture or region is refused`() throws {
        let good = Sprite(rect: Self.rect, layers: [Self.layer(.red)])
        for field in 0..<4 {
            for bad in [Float.nan, .infinity, -.infinity] {
                var values: [Float] = [1, 2, 3, 4]
                values[field] = bad
                let sprite = Sprite(rect: PixelRect(x: values[0], y: values[1], width: values[2], height: values[3]), layers: [Self.layer(.red)])
                #expect(Self.failure([good, sprite]) == .invalidSprite(index: 1, .rectNotFinite), "\(field) \(bad)")
            }
        }
        // Finite corners whose far edge is not.
        let far = Sprite(rect: PixelRect(x: .greatestFiniteMagnitude, y: 0, width: .greatestFiniteMagnitude, height: 1), layers: [])
        #expect(Self.failure([far]) == .invalidSprite(index: 0, .rectNotFinite))
        #expect(Self.failure([good]) == nil)
        #expect(EngineError.invalidSprite(index: 3, .rectNotFinite).description == "sprite 3: its rectangle is not finite")
        #expect(EngineError.invalidSprite(index: 0, .valueNotFinite("alpha")).description == "sprite 0: its alpha is not finite")
        #expect(SpriteFault.duplicateSlot("a").description == "slot 'a' is declared twice")
        #expect(SpriteFault.unknownSlot("b").description == "an insert names slot 'b', which the stack does not declare")

        let table = TextureTable.testing(
            resident: ["page": (8, 8)], regions: ["page": [TextureRegion(name: "a", x: 0, y: 0, width: 4, height: 4)]],
            nonResident: ["loading"])
        let shaded = { (fill: Quad.Fill) in Sprite(rect: Self.rect, layers: [SpriteLayer(fill: fill, kind: .glow, intensity: 0.5)], alpha: 0.5) }
        #expect(Self.failure([shaded(.texture("none"))], table: table) == .missingTexture("none"))
        #expect(Self.failure([shaded(.region("none", "a", .linear))], table: table) == .missingTexture("none"))
        #expect(Self.failure([shaded(.region("page", "b", .linear))], table: table) == .missingRegion("page", "b"))
        #expect(Self.failure([shaded(.region("page", "a", .linear)), shaded(.texture("page"))], table: table) == nil)
        // What the options draw instead carries the layer's shading and blend.
        let shading = FramePlan.Shading(multiplier: SIMD4(repeating: 0.25), flat: .zero, desaturate: 0, silhouette: false, glow: true)
        for fill in [Quad.Fill.texture("none"), .region("page", "b", .nearest)] {
            let fallback = try Self.plan([shaded(fill)], options: RenderOptions(missingTexture: .fallback), table: table)
            #expect(fallback.draws == [FramePlan.Draw(firstVertex: 0, source: .color(RenderOptions.fallbackColor), blend: Self.over, shading: shading)])
        }
        let pending = try Self.plan([shaded(.texture("loading"))], table: table)
        #expect(pending.draws.isEmpty && pending.nonResident == ["loading"])
        let placeholder = try Self.plan([shaded(.texture("loading"))], options: RenderOptions(nonResident: .placeholder(.green)), table: table)
        #expect(placeholder.draws == [FramePlan.Draw(firstVertex: 0, source: .color(.green), blend: Self.over, shading: shading)])
        // A textured layer is the region's draw, shaded.
        let textured = try Self.plan([shaded(.region("page", "a", .nearest))], table: table)
        try #require(textured.draws.count == 1)
        #expect(textured.draws[0].shading == shading && textured.draws[0].blend == Self.over)
        guard case .texture(_, let draw) = textured.draws[0].source else {
            Issue.record("not a textured draw")
            return
        }
        #expect(draw == FramePlan.TexturedDraw(clampMin: SIMD2(0.5 / 8, 0.5 / 8), clampMax: SIMD2(3.5 / 8, 3.5 / 8), lod: 0, linear: false, multiplyAlpha: false))
    }

    @Test func `E-BLEND-1 an empty stack, one layer and a sprite of no area`() throws {
        #expect(try Self.plan([]).draws.isEmpty)
        #expect(try Self.plan([Sprite(rect: Self.rect, layers: [])]).draws.isEmpty)
        #expect(try Self.plan([Sprite(rect: Self.rect, stack: [])]).vertices.isEmpty)
        let one = try Self.plan([Sprite(rect: Self.rect, layers: [Self.layer(.red)])])
        #expect(one.draws == [FramePlan.Draw(firstVertex: 0, source: .color(.red), blend: Self.over, shading: .identity)])
        for (width, height) in [(Float(0), Float(4)), (4, 0), (-1, 4), (4, -1)] {
            let none = Sprite(rect: PixelRect(x: 0, y: 0, width: width, height: height), layers: [Self.layer(.red), SpriteLayer(fill: .texture("unknown"))])
            #expect(try Self.plan([none]).draws.isEmpty, "\(width) x \(height)")
            // What is wrong with it is still refused: the rules are on the description, not on what is visible.
            var bad = none
            bad.alpha = .nan
            #expect(Self.failure([bad]) == .invalidSprite(index: 0, .valueNotFinite("alpha")))
            bad = none
            bad.inserts = [Sprite.Insert(slot: "nowhere", layer: Self.layer(.red))]
            #expect(Self.failure([bad]) == .invalidSprite(index: 0, .unknownSlot("nowhere")))
        }
        // The smallest area draws.
        let sliver = Sprite(rect: PixelRect(x: 0, y: 0, width: .leastNonzeroMagnitude, height: .leastNonzeroMagnitude), layers: [Self.layer(.red)])
        #expect(try Self.plan([sliver]).draws.count == 1)
    }

    @Test func `E-BLEND-1 a frame pins the textures of stack and inserts`() throws {
        // Since HE-6 what a frame names is what its plan marked used, read back against the pinned table.
        let sprite = Sprite(
            rect: Self.rect,
            stack: [.layer(SpriteLayer(fill: .texture("base"))), .slot("trim"), .layer(Self.layer(.red)), .layer(SpriteLayer(fill: .region("atlas", "roof", .linear)))],
            inserts: [Sprite.Insert(slot: "trim", layer: SpriteLayer(fill: .texture("gold"))), Sprite.Insert(slot: "trim", layer: SpriteLayer(fill: .region("silver", "r", .nearest)))])
        let frame = FrameDescription(quads: [Quad(x: 0, y: 0, width: 1, height: 1, texture: "ground")], sprites: [sprite, Sprite(rect: Self.rect, layers: [])])
        let table = TextureTable.testing(
            resident: ["ground": (4, 4), "base": (4, 4), "atlas": (4, 4), "gold": (4, 4), "silver": (4, 4), "spare": (4, 4)],
            regions: ["atlas": [TextureRegion(name: "roof", x: 0, y: 0, width: 4, height: 4)], "silver": [TextureRegion(name: "r", x: 0, y: 0, width: 4, height: 4)]])
        let plan = try FramePlan(frame: frame, target: RenderTarget(width: 8, height: 8), options: RenderOptions(), table: table)
        #expect(plan.usedIDs == ["ground", "base", "atlas", "gold", "silver"])
        #expect(try Self.plan([Sprite(rect: Self.rect, layers: [Self.layer(.red)])]).usedIDs.isEmpty)
    }

    @Test func `E-BLEND-1 1000 seeded sprites plan one draw per visible layer in declared order`() throws {
        var random = SplitMix64(seed: 0x4845_0401)
        var drawn = 0
        var hidden = 0
        for _ in 0..<1000 {
            let first = Self.randomSprite(&random)
            let second = Self.randomSprite(&random)
            let plan = try Self.plan([first.sprite, second.sprite])
            var expected = [RGBA8]()
            for (sprite, resolved) in [first, second] {
                for layer in resolved {
                    guard case .color(let color) = layer.fill else { continue }
                    if Self.isDrawn(layer, of: sprite) {
                        expected.append(color)
                    } else {
                        hidden += 1
                    }
                }
            }
            #expect(Self.colors(plan) == expected)
            #expect(plan.places.count == expected.count)
            #expect(plan.vertices.count == expected.count * 24)
            drawn += expected.count
        }
        #expect(drawn > 1000 && hidden > 500)
    }

    // MARK: E-BLEND-2

    @Test func `E-BLEND-2 1000 seeded sprites plan every layer premultiplied over`() throws {
        var random = SplitMix64(seed: 0x4845_0402)
        let table = TextureTable.testing(resident: ["page": (8, 8)])
        var glows = 0
        var surfaces = 0
        for _ in 0..<1000 {
            let generated = Self.randomSprite(&random)
            let resolved = generated.resolved
            var sprite = generated.sprite
            sprite.mode = .plain
            sprite.alpha = 1
            // Every other layer textured: the kind of source does not change the blend.
            var textured = false
            sprite.stack = sprite.stack.map { element in
                guard case .layer(var layer) = element else { return element }
                textured.toggle()
                layer.intensity = 1
                if textured { layer.fill = .texture("page") }
                return .layer(layer)
            }
            sprite.inserts = sprite.inserts.map { Sprite.Insert(slot: $0.slot, layer: SpriteLayer(fill: $0.layer.fill, kind: $0.layer.kind)) }
            let plan = try Self.plan([sprite], table: table)
            #expect(plan.draws.count == resolved.count)
            for (draw, layer) in zip(plan.draws, resolved) {
                #expect(draw.blend == .premultipliedOver)
                #expect(draw.shading.glow == (layer.kind == .glow))
                for layout in [PassLayout.singlePass, .twoPass] {
                    for format in PipelineKey.targetFormats {
                        let key = PipelineKey.scene(draw.source, blend: draw.blend, layout: layout, targetFormat: format)
                        #expect(PipelineKey.precompiled(layout: layout).contains(key))
                        #expect(key.blend == .premultipliedOver)
                    }
                }
                if layer.kind == .glow { glows += 1 } else { surfaces += 1 }
            }
        }
        #expect(glows > 500 && surfaces > 500)
        // One blend, two kinds of source: the keys of any sprite are these two per layout and format.
        let keys = Set([FramePlan.Source.color(.red), .anyTexture].map { PipelineKey.scene($0, blend: .premultipliedOver, layout: .singlePass, targetFormat: .bgra8Unorm) })
        #expect(keys.count == 2)
    }

    /// The blend state on a float16 attachment: `source + destination * (1 - source alpha)`, rounded per blend.
    static func blended(_ destination: Float16, light: Float16, alpha: Float16 = 0) -> Float16 {
        light + destination * (1 - alpha)
    }

    @Test func `E-BLEND-2 float16 sums of grid lights are bit-exact in every order`() {
        var random = SplitMix64(seed: 0x4845_0412)
        let orders = Self.permutations(4)
        #expect(orders.count == 24 && Set(orders).count == 24)
        for _ in 0..<1000 {
            // Multiples of 2^-10 whose sum stays within 2: every partial sum is a float16.
            let steps = (0..<5).map { _ in Int(random.next() % 400) }
            let background = Float16(steps[4]) / 1024
            let lights = steps.prefix(4).map { Float16($0) / 1024 }
            let exact = Float16(steps.reduce(0, +)) / 1024
            for order in orders {
                let sum = order.reduce(background) { Self.blended($0, light: lights[$1]) }
                #expect(sum.bitPattern == exact.bitPattern)
            }
        }
        // Off the grid the rounding of each blend depends on the order: why the claim names the grid.
        var differs = false
        var search = SplitMix64(seed: 0x4845_0422)
        for _ in 0..<1000 where !differs {
            let lights = (0..<3).map { _ in Float16(Float(search.next() % 65536) / 65536) }
            let sums = Set(Self.permutations(3).map { order in order.reduce(Float16(0.5)) { Self.blended($0, light: lights[$1]) }.bitPattern })
            differs = sums.count > 1
        }
        #expect(differs)
        // With coverage the order matters at once: the control of the property.
        let a = Self.blended(Self.blended(0.5, light: 0.5, alpha: 0.5), light: 0.125, alpha: 0.25)
        let b = Self.blended(Self.blended(0.5, light: 0.125, alpha: 0.25), light: 0.5, alpha: 0.5)
        #expect(a == 0.6875 && b == 0.75)
    }

    // MARK: E-BLEND-3

    @Test func `E-BLEND-3 a non-finite intensity is refused`() {
        for bad in [Float.nan, .infinity, -.infinity] {
            let stacked = Sprite(rect: Self.rect, stack: [.layer(Self.layer(.red)), .slot("s"), .layer(Self.layer(.green, intensity: bad))])
            #expect(Self.failure([stacked]) == .invalidSprite(index: 0, .valueNotFinite("stack[2].layer.intensity")))
            let inserted = Sprite(
                rect: Self.rect, stack: [.slot("s")],
                inserts: [Sprite.Insert(slot: "s", layer: Self.layer(.red)), Sprite.Insert(slot: "s", layer: Self.layer(.green, .glow, intensity: bad))])
            #expect(Self.failure([Sprite(rect: Self.rect, layers: []), inserted]) == .invalidSprite(index: 1, .valueNotFinite("inserts[1].layer.intensity")))
        }
    }

    @Test func `E-BLEND-3 the first value that is not finite is the one named, in the order a scene file lists them`() {
        // Every unit value of a sprite, under its name: alpha, the mode's, the stack's layers by element index, the inserts'.
        let whole = Sprite(
            rect: Self.rect, stack: [.slot("s"), .layer(Self.layer(.red, intensity: 0.25)), .layer(Self.layer(.green, .glow, intensity: 0.5))],
            inserts: [Sprite.Insert(slot: "s", layer: Self.layer(.blue, intensity: 0.75))], alpha: 0.125, mode: .desaturated(amount: 0.375, dim: 0.625))
        #expect(whole.unitValues.map(\.name) == ["alpha", "mode.desaturated.amount", "mode.desaturated.dim", "stack[1].layer.intensity", "stack[2].layer.intensity", "inserts[0].layer.intensity"])
        #expect(whole.unitValues.map(\.value) == [0.125, 0.375, 0.625, 0.25, 0.5, 0.75])
        #expect(Self.failure([whole]) == nil)
        // A sprite without a mode or a layer has its alpha and nothing else.
        #expect(Sprite(rect: Self.rect, stack: [.slot("s")]).unitValues.map(\.name) == ["alpha"])
        // Poison every value from one on: the plan names that one.
        let names = whole.unitValues.map(\.name)
        for first in names.indices {
            var sprite = whole
            if first <= 0 { sprite.alpha = .nan }
            sprite.mode = .desaturated(amount: first <= 1 ? .infinity : 0.375, dim: first <= 2 ? .nan : 0.625)
            sprite.stack[1] = .layer(Self.layer(.red, intensity: first <= 3 ? .nan : 0.25))
            sprite.stack[2] = .layer(Self.layer(.green, .glow, intensity: first <= 4 ? -.infinity : 0.5))
            sprite.inserts[0].layer.intensity = .nan
            #expect(Self.failure([sprite]) == .invalidSprite(index: 0, .valueNotFinite(names[first])))
        }
    }

    @Test func `E-BLEND-3 intensity clamps to the unit range and the smallest positive one still draws`() throws {
        func multipliers(_ intensity: Float, _ kind: SpriteLayer.Kind = .surface) throws -> [SIMD4<Float>] {
            try Self.plan([Sprite(rect: Self.rect, layers: [Self.layer(.red, kind, intensity: intensity)])]).draws.map(\.shading.multiplier)
        }
        for kind in SpriteLayer.Kind.allCases {
            #expect(try multipliers(0, kind).isEmpty && multipliers(-0.0, kind).isEmpty)
            #expect(try multipliers(-1, kind).isEmpty && multipliers(-.greatestFiniteMagnitude, kind).isEmpty)
            #expect(try multipliers(1, kind) == [SIMD4(repeating: 1)])
            #expect(try multipliers(2, kind) == [SIMD4(repeating: 1)])
            #expect(try multipliers(.greatestFiniteMagnitude, kind) == [SIMD4(repeating: 1)])
            #expect(try multipliers(0.5, kind) == [SIMD4(repeating: 0.5)])
            #expect(try multipliers(.leastNonzeroMagnitude, kind) == [SIMD4(repeating: .leastNonzeroMagnitude)])
        }
        // An absent layer is not resolved: its texture may be unknown.
        let absent = Sprite(rect: Self.rect, layers: [SpriteLayer(fill: .texture("unknown"), intensity: 0), Self.layer(.red)])
        #expect(Self.colors(try Self.plan([absent])) == [.red])
        // Intensity and alpha are one factor.
        let both = Sprite(rect: Self.rect, layers: [Self.layer(.red, intensity: 0.5)], alpha: 0.5)
        #expect(try Self.plan([both]).draws.map(\.shading.multiplier) == [SIMD4(repeating: 0.25)])
    }

    // MARK: E-BLEND-5

    @Test func `E-BLEND-5 a non-finite alpha is refused`() {
        for bad in [Float.nan, .infinity, -.infinity] {
            let sprite = Sprite(rect: Self.rect, layers: [Self.layer(.red)], alpha: bad)
            #expect(Self.failure([sprite]) == .invalidSprite(index: 0, .valueNotFinite("alpha")))
            #expect(Self.failure([Sprite(rect: Self.rect, layers: []), Sprite(rect: Self.rect, layers: [], alpha: bad)]) == .invalidSprite(index: 1, .valueNotFinite("alpha")))
        }
    }

    @Test func `E-BLEND-5 alpha clamps and a tint is a premultiplied factor`() throws {
        func shading(_ tint: RGBA8, _ alpha: Float) throws -> [FramePlan.Shading] {
            try Self.plan([Sprite(rect: Self.rect, layers: [Self.layer(.red)], tint: tint, alpha: alpha)]).draws.map(\.shading)
        }
        #expect(try shading(.white, 1) == [.identity])
        #expect(try shading(.white, 2) == [.identity] && shading(.white, .greatestFiniteMagnitude) == [.identity])
        #expect(try shading(.white, 0).isEmpty && shading(.white, -0.0).isEmpty && shading(.white, -1).isEmpty)
        #expect(try shading(.white, .leastNonzeroMagnitude).count == 1)
        #expect(try shading(.white, 0.25).map(\.multiplier) == [SIMD4(repeating: 0.25)])
        // The tint is decoded like every colour: sRGB-encoded, premultiplied in linear light.
        let half = RGBA8(255, 255, 255, 128).premultiplied()
        let coverage = Float(128) / 255
        let decoded = SRGB.linear(fromByte: 188)
        #expect(try shading(half, 1).map(\.multiplier) == [SIMD4(decoded, decoded, decoded, coverage)])
        #expect(try shading(.red, 0.5).map(\.multiplier) == [SIMD4(0.5, 0, 0, 0.5)])
        #expect(try shading(.black, 1).map(\.multiplier) == [SIMD4(0, 0, 0, 1)])
        // A clear tint is a factor of zero, drawn as one: only alpha and intensity make a layer absent.
        #expect(try shading(.clear, 1).map(\.multiplier) == [SIMD4(repeating: 0)])
    }

    // MARK: E-BLEND-6

    @Test func `E-BLEND-6 an unknown slot and a duplicate slot are refused`() {
        let trim = Sprite.Insert(slot: "trim", layer: Self.layer(.blue))
        let unknown = Sprite(rect: Self.rect, stack: [.layer(Self.layer(.red)), .slot("other")], inserts: [trim])
        #expect(Self.fault(unknown) == .unknownSlot("trim"))
        #expect(Self.failure([Sprite(rect: Self.rect, layers: []), unknown]) == .invalidSprite(index: 1, .unknownSlot("trim")))
        #expect(Self.fault(Sprite(rect: Self.rect, stack: [], inserts: [trim])) == .unknownSlot("trim"))
        // A stack that declares no slot refuses its first insert, and without one is its layers.
        let slotless: [Sprite.Element] = [.layer(Self.layer(.red)), .layer(Self.layer(.green))]
        #expect(Self.fault(Sprite(rect: Self.rect, stack: slotless, inserts: [Sprite.Insert(slot: "b", layer: Self.layer(.red)), trim])) == .unknownSlot("b"))
        #expect(Self.fault(Sprite(rect: Self.rect, stack: slotless)) == nil)
        // The first insert without a slot is the one named.
        let second = Sprite(rect: Self.rect, stack: [.slot("trim")], inserts: [trim, Sprite.Insert(slot: "a", layer: Self.layer(.red)), Sprite.Insert(slot: "b", layer: Self.layer(.red))])
        #expect(Self.fault(second) == .unknownSlot("a"))
        let twice = Sprite(rect: Self.rect, stack: [.slot("trim"), .layer(Self.layer(.red)), .slot("trim")])
        #expect(Self.fault(twice) == .duplicateSlot("trim"))
        #expect(Self.failure([twice]) == .invalidSprite(index: 0, .duplicateSlot("trim")))
        // A duplicate is refused whether or not anything is inserted, and before an unknown slot is looked for.
        var both = twice
        both.inserts = [Sprite.Insert(slot: "none", layer: Self.layer(.red))]
        #expect(Self.fault(both) == .duplicateSlot("trim"))
        // Slot names compare as Strings: canonically equivalent spellings are one slot.
        #expect(Self.fault(Sprite(rect: Self.rect, stack: [.slot("\u{E9}"), .slot("e\u{301}")])) == .duplicateSlot("e\u{301}"))
        #expect(Self.fault(Sprite(rect: Self.rect, stack: [.slot("a"), .slot("A")])) == nil)
    }

    @Test func `E-BLEND-6 a slot first, last and alone, two inserts in one slot, an empty name`() throws {
        let (red, green, blue, white) = (Self.layer(.red), Self.layer(.green), Self.layer(.blue), Self.layer(.white))
        func resolved(_ stack: [Sprite.Element], _ inserts: [(String, SpriteLayer)]) throws -> [SpriteLayer] {
            try Sprite(rect: Self.rect, stack: stack, inserts: inserts.map { Sprite.Insert(slot: $0.0, layer: $0.1) }).resolvedLayers()
        }
        #expect(try resolved([.layer(red), .slot("s"), .layer(green)], [("s", blue)]) == [red, blue, green])
        #expect(try resolved([.slot("s"), .layer(red), .layer(green)], [("s", blue)]) == [blue, red, green])
        #expect(try resolved([.layer(red), .layer(green), .slot("s")], [("s", blue)]) == [red, green, blue])
        #expect(try resolved([.slot("s")], [("s", blue)]) == [blue])
        #expect(try resolved([.slot("s")], []) == [])
        #expect(try resolved([], []) == [])
        #expect(try resolved([.layer(red), .slot("s"), .layer(green)], []) == [red, green])
        // Two inserts into one slot keep the order they were given in, wherever other inserts fall.
        #expect(try resolved([.layer(red), .slot("s"), .layer(green)], [("s", blue), ("s", white)]) == [red, blue, white, green])
        #expect(try resolved([.layer(red), .slot("s"), .layer(green)], [("s", white), ("s", blue)]) == [red, white, blue, green])
        #expect(try resolved([.slot("a"), .layer(red), .slot("b")], [("b", blue), ("a", white), ("b", green)]) == [white, red, blue, green])
        // Adjacent slots are two places; the same layer may be inserted twice; a name may be empty.
        #expect(try resolved([.slot("a"), .slot("b")], [("b", blue), ("a", red), ("a", red)]) == [red, red, blue])
        #expect(try resolved([.layer(red), .slot("")], [("", blue)]) == [red, blue])
        // The plan draws what resolves.
        let sprite = Sprite(rect: Self.rect, stack: [.layer(red), .slot("s"), .layer(green)], inserts: [Sprite.Insert(slot: "s", layer: blue)])
        #expect(Self.colors(try Self.plan([sprite])) == [.red, .blue, .green])
        var without = sprite
        without.inserts = []
        #expect(try Self.plan([without]).draws == (try Self.plan([Sprite(rect: Self.rect, layers: [red, green])]).draws))
    }

    @Test func `E-BLEND-6 1000 seeded stacks resolve every insert at its slot in order`() throws {
        var random = SplitMix64(seed: 0x4845_0406)
        var inserted = 0
        for _ in 0..<1000 {
            let (sprite, expected) = Self.randomSprite(&random)
            let resolved = try sprite.resolvedLayers()
            #expect(resolved == expected)
            let declared = sprite.stack.compactMap { element -> SpriteLayer? in
                if case .layer(let layer) = element { layer } else { nil }
            }
            #expect(resolved.count == declared.count + sprite.inserts.count)
            // The declared layers keep their order; every layer is distinct, so positions are well defined.
            #expect(resolved.filter { declared.contains($0) } == declared)
            for (index, element) in sprite.stack.enumerated() {
                guard case .slot(let name) = element else { continue }
                let mine = sprite.inserts.filter { $0.slot == name }.map(\.layer)
                guard let first = mine.first, let start = resolved.firstIndex(of: first) else { continue }
                // Contiguous and in order, above every layer declared below the slot and below every one above.
                #expect(Array(resolved[start..<(start + mine.count)]) == mine)
                let below = sprite.stack[..<index].compactMap { lower -> SpriteLayer? in
                    if case .layer(let layer) = lower { layer } else { nil }
                }
                let above = sprite.stack[(index + 1)...].compactMap { upper -> SpriteLayer? in
                    if case .layer(let layer) = upper { layer } else { nil }
                }
                #expect(below.allSatisfy { (resolved.firstIndex(of: $0) ?? .max) < start })
                #expect(above.allSatisfy { (resolved.firstIndex(of: $0) ?? -1) >= start + mine.count })
                inserted += mine.count
            }
            // Without its inserts a sprite resolves to its declared layers, slots or not.
            var bare = sprite
            bare.inserts = []
            #expect(try bare.resolvedLayers() == declared)
        }
        #expect(inserted > 500)
    }

    // MARK: E-BLEND-7

    @Test func `E-BLEND-7 a non-finite amount or dim is refused`() {
        for bad in [Float.nan, .infinity, -.infinity] {
            let amount = Sprite(rect: Self.rect, layers: [Self.layer(.red)], mode: .desaturated(amount: bad, dim: 0))
            #expect(Self.failure([amount]) == .invalidSprite(index: 0, .valueNotFinite("mode.desaturated.amount")))
            let dim = Sprite(rect: Self.rect, layers: [Self.layer(.red)], mode: .desaturated(amount: 0, dim: bad))
            #expect(Self.failure([dim]) == .invalidSprite(index: 0, .valueNotFinite("mode.desaturated.dim")))
        }
    }

    @Test func `E-BLEND-7 amount and dim clamp, half is the midpoint and a glow has no silhouette`() throws {
        func shading(_ mode: Sprite.FillMode, _ kind: SpriteLayer.Kind = .surface, alpha: Float = 1) throws -> [FramePlan.Shading] {
            try Self.plan([Sprite(rect: Self.rect, layers: [Self.layer(.red, kind)], alpha: alpha, mode: mode)]).draws.map(\.shading)
        }
        func desaturated(_ amount: Float, _ multiplier: SIMD4<Float> = .one) -> FramePlan.Shading {
            FramePlan.Shading(multiplier: multiplier, flat: .zero, desaturate: amount, silhouette: false, glow: false)
        }
        #expect(try shading(.plain) == [.identity])
        #expect(try shading(.desaturated(amount: 0, dim: 0)) == [.identity])
        #expect(try shading(.desaturated(amount: -1, dim: -1)) == [.identity])
        #expect(try shading(.desaturated(amount: 0.5, dim: 0)) == [desaturated(0.5)])
        #expect(try shading(.desaturated(amount: 1, dim: 0)) == [desaturated(1)])
        #expect(try shading(.desaturated(amount: 2, dim: 0)) == [desaturated(1)])
        // Dim scales the light and keeps coverage; a sprite dimmed to black is still drawn.
        #expect(try shading(.desaturated(amount: 0, dim: 0.25)) == [desaturated(0, SIMD4(0.75, 0.75, 0.75, 1))])
        #expect(try shading(.desaturated(amount: 0, dim: 1)) == [desaturated(0, SIMD4(0, 0, 0, 1))])
        #expect(try shading(.desaturated(amount: 0, dim: 2)) == [desaturated(0, SIMD4(0, 0, 0, 1))])
        #expect(try shading(.desaturated(amount: 1, dim: 0.5), alpha: 0.5) == [desaturated(1, SIMD4(0.25, 0.25, 0.25, 0.5))])
        // A glow is desaturated and dimmed like a surface.
        var glow = desaturated(1, SIMD4(0.5, 0.5, 0.5, 1))
        glow.glow = true
        #expect(try shading(.desaturated(amount: 1, dim: 0.5), .glow) == [glow])
        // The silhouette's colour enters like every colour; a glow has no coverage to fill.
        let flat = RGBA8(255, 255, 255, 128).premultiplied()
        let decoded = SRGB.linear(fromByte: 188)
        let silhouette = FramePlan.Shading(multiplier: .one, flat: SIMD4(decoded, decoded, decoded, Float(128) / 255), desaturate: 0, silhouette: true, glow: false)
        #expect(try shading(.silhouette(flat)) == [silhouette])
        #expect(try shading(.silhouette(.red)).map(\.flat) == [SIMD4(1, 0, 0, 1)])
        #expect(try shading(.silhouette(.red), .glow).isEmpty)
        #expect(try shading(.plain, .glow).count == 1)
        // A glow layer under a silhouette is not resolved either.
        let unresolved = Sprite(rect: Self.rect, layers: [SpriteLayer(fill: .texture("unknown"), kind: .glow), Self.layer(.red)], mode: .silhouette(.blue))
        #expect(Self.colors(try Self.plan([unresolved])) == [.red])
    }
}
