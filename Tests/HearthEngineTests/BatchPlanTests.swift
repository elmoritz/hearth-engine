import Foundation
@testable import HearthEngine
import HearthHarness
import Testing

/// Batching on the CPU (E-BATCH): how a frame's draws become instanced draws, and what an instance holds.
struct BatchPlanTests {
    static let K = FramePlan.textureSetCapacity
    static let over = Quad.Blend.premultipliedOver

    static func textured(_ slot: Int, _ blend: Quad.Blend = .premultipliedOver) -> FramePlan.Draw {
        guard case .texture(_, let draw) = FramePlan.Source.anyTexture else { return colored(blend) }
        return FramePlan.Draw(source: .texture(slot: slot, draw), blend: blend)
    }

    static func colored(_ blend: Quad.Blend = .premultipliedOver) -> FramePlan.Draw {
        FramePlan.Draw(source: .color(.red), blend: blend)
    }

    static func slot(_ draw: FramePlan.Draw) -> Int? {
        if case .texture(let slot, _) = draw.source { slot } else { nil }
    }

    /// Random draws: colours and pages out of `pages`, blends in runs.
    static func draws(_ random: inout SplitMix64, pages: Int) -> [FramePlan.Draw] {
        var blend = Quad.Blend.opaque
        return (0..<Int.random(in: 0...60, using: &random)).map { _ in
            if Int.random(in: 0..<8, using: &random) == 0 {
                blend = blend == .opaque ? over : .opaque
            }
            let page = Int.random(in: -2..<pages, using: &random)
            return page < 0 ? colored(blend) : textured(page, blend)
        }
    }

    /// A table holding every texture of a scene, with no GPU behind it.
    static func table(of scene: HarnessScene) -> TextureTable {
        .testing(resident: Dictionary(uniqueKeysWithValues: scene.textures.map { ($0.textureID, (width: $0.image.width, height: $0.image.height)) }))
    }

    static func plan(_ scene: HarnessScene, at seconds: Double = 0.5, options: RenderOptions = RenderOptions()) throws -> FramePlan {
        try FramePlan(frame: scene.frame(EngineTime(seconds: seconds)), target: scene.target, options: options, table: table(of: scene))
    }

    @Test func `E-BATCH-4 the instance layout is the shader's`() throws {
        typealias Instance = FramePlan.Instance
        #expect(MemoryLayout<Instance>.stride == 128 && MemoryLayout<Instance>.size == 128)
        let offsets: [(String, Int?)] = [
            ("topLeft", MemoryLayout<Instance>.offset(of: \.topLeft)), ("topRight", MemoryLayout<Instance>.offset(of: \.topRight)),
            ("bottomLeft", MemoryLayout<Instance>.offset(of: \.bottomLeft)), ("bottomRight", MemoryLayout<Instance>.offset(of: \.bottomRight)),
            ("uv", MemoryLayout<Instance>.offset(of: \.uv)), ("clampRect", MemoryLayout<Instance>.offset(of: \.clamp)),
            ("multiplier", MemoryLayout<Instance>.offset(of: \.multiplier)), ("flat", MemoryLayout<Instance>.offset(of: \.flat)),
            ("color", MemoryLayout<Instance>.offset(of: \.color)), ("lod", MemoryLayout<Instance>.offset(of: \.lod)),
            ("desaturate", MemoryLayout<Instance>.offset(of: \.desaturate)), ("slot", MemoryLayout<Instance>.offset(of: \.slot)),
            ("layer", MemoryLayout<Instance>.offset(of: \.layer)), ("flags", MemoryLayout<Instance>.offset(of: \.flags)),
            ("mask", MemoryLayout<Instance>.offset(of: \.mask)), ("reserved", MemoryLayout<Instance>.offset(of: \.reserved)),
        ]
        #expect(offsets.map(\.1) == [0, 8, 16, 24, 32, 48, 64, 80, 96, 112, 116, 120, 121, 122, 123, 124])
        #if os(macOS)
            // The shader's struct declares the same fields in the same order, with the types those offsets need.
            let shader = try Repo.read("Sources/HearthEngine/Shaders/Quad.metal")
            let body = try #require(shader.components(separatedBy: "struct Instance {").dropFirst().first?.components(separatedBy: "};").first)
            let fields = body.split(separator: "\n").compactMap { line -> [String]? in
                let words = (line.split(separator: ";").first ?? "").split(separator: " ").map(String.init)
                return words.count == 2 && line.contains(";") ? words : nil
            }
            #expect(fields.map { $0[1] } == offsets.map(\.0))
            #expect(fields.map { $0[0] } == ["float2", "float2", "float2", "float2", "float4", "float4", "float4", "float4", "float4", "float", "float", "uchar", "uchar", "uchar", "uchar", "uint"])
            #expect(shader.contains("#define TEXTURE_SET_CAPACITY \(Self.K)\n"))
        #endif
        // The flags are the shader's bits.
        #expect([Instance.linear, Instance.multiplyAlpha, Instance.silhouette, Instance.glow, Instance.textured, Instance.boxed] == [1, 2, 4, 8, 16, 32])
        #if os(macOS)
            for (name, bit) in [("linear", 1), ("multiply_alpha", 2), ("silhouette", 4), ("glow", 8), ("textured", 16), ("boxed", 32)] {
                #expect(try Repo.read("Sources/HearthEngine/Shaders/Quad.metal").contains("constant uchar instance_\(name) = \(bit);\n"), "\(name)")
            }
        #endif
        // D15's layer byte and D24's mask and colour room are written 0 in every instance of every scene.
        for scene in try HarnessScene.catalogue() {
            let plan = try Self.plan(scene)
            let instances = plan.instances
            #expect(instances.count == plan.draws.count && !instances.isEmpty, "\(scene.name)")
            #expect(instances.allSatisfy { $0.layer == 0 && $0.mask == 0 && $0.reserved == 0 }, "\(scene.name)")
            // What is written is those instances, byte for byte, and nothing past them.
            var bytes = [UInt8](repeating: 0xAA, count: plan.instanceBytes + 8)
            bytes.withUnsafeMutableBytes { plan.write(to: $0) }
            #expect(bytes.suffix(8) == [UInt8](repeating: 0xAA, count: 8))
            let read = bytes.withUnsafeBytes { raw in instances.indices.map { raw.loadUnaligned(fromByteOffset: $0 * 128, as: Instance.self) } }
            #expect(read == instances, "\(scene.name)")
            // A buffer too short for the frame is left alone.
            var short = [UInt8](repeating: 0xAA, count: plan.instanceBytes - 1)
            short.withUnsafeMutableBytes { plan.write(to: $0) }
            #expect(short.allSatisfy { $0 == 0xAA })
        }
    }

    @Test func `E-BATCH-4 an instance carries its source its shading and its slot in the batch`() throws {
        let table = TextureTable.testing(resident: ["a": (4, 4), "b": (8, 8), "c": (2, 2)], alpha: .straight)
        let frame = FrameDescription(
            quads: [
                Quad(x: 0, y: 0, width: 4, height: 4, texture: "c", blend: Self.over),
                Quad(x: 1, y: 2, width: 3, height: 4, color: RGBA8(255, 0, 0, 255), blend: Self.over),
                Quad(x: 0, y: 0, width: 16, height: 16, texture: "a", region: "missing", sampling: .linear, blend: Self.over),
                Quad(x: 0, y: 0, width: 8, height: 8, texture: "a", blend: Self.over),
            ],
            sprites: [
                Sprite(
                    rect: PixelRect(x: 0, y: 0, width: 8, height: 8), layers: [SpriteLayer(fill: .texture("b"), kind: .glow, intensity: 0.5)],
                    mode: .desaturated(amount: 0.25, dim: 0)),
                Sprite(rect: PixelRect(x: 0, y: 0, width: 8, height: 8), layers: [SpriteLayer(fill: .texture("b"))], mode: .silhouette(.blue)),
            ])
        var options = RenderOptions(missingTexture: .fallback)
        let plan = try FramePlan(frame: frame, target: RenderTarget(width: 16, height: 16), options: options, table: table)
        #expect(plan.batches == [FramePlan.Batch(draws: 0..<6, blend: Self.over, textures: [2, 0, 1])])
        let instances = plan.instances
        typealias Instance = FramePlan.Instance
        // Slots are places in the batch's set, in the order first used, not the table's slot numbers.
        #expect(instances.map(\.slot) == [0, 0, 0, 1, 2, 2])
        #expect(instances.map(\.flags) == [
            Instance.textured | Instance.multiplyAlpha, 0, 0, Instance.textured | Instance.multiplyAlpha,
            Instance.textured | Instance.multiplyAlpha | Instance.glow, Instance.textured | Instance.multiplyAlpha | Instance.silhouette,
        ])
        #expect(instances[1].color == SIMD4(1, 0, 0, 1) && instances[2].color == ColorPipeline.sceneColor(RenderOptions.fallbackColor))
        #expect(instances[0].color == .zero && instances[1].clamp == SIMD4(0, 0, 1, 1) && instances[1].lod == 0)
        #expect(instances[1].topLeft == SIMD2(1, 2) && instances[1].topRight == SIMD2(4, 2))
        #expect(instances[1].bottomLeft == SIMD2(1, 6) && instances[1].bottomRight == SIMD2(4, 6) && instances[1].uv == SIMD4(0, 0, 1, 1))
        #expect(instances[0].clamp == SIMD4(0.25, 0.25, 0.75, 0.75) && instances[3].clamp == SIMD4(0.125, 0.125, 0.875, 0.875))
        #expect(instances[4].multiplier == SIMD4(repeating: 0.5) && instances[4].desaturate == 0.25 && instances[4].flat == .zero)
        #expect(instances[5].flat == SIMD4(0, 0, 1, 1) && instances[5].multiplier == .one && instances[5].desaturate == 0)
        // A linear region carries its flag and its level.
        let regions = TextureTable.testing(resident: ["a": (8, 8)], regions: ["a": [TextureRegion(name: "r", x: 0, y: 0, width: 8, height: 8)]], levels: 4)
        let linear = try FramePlan(
            frame: FrameDescription(quads: [Quad(x: 0, y: 0, width: 2, height: 2, texture: "a", region: "r", sampling: .linear)]),
            target: RenderTarget(width: 16, height: 16), options: RenderOptions(), table: regions)
        #expect(linear.instances.map(\.flags) == [Instance.textured | Instance.linear] && linear.instances[0].lod == 2)
        // Without the slot index (the control) every instance reads slot 0.
        options.controls.slotIndex = false
        let confused = try FramePlan(frame: frame, target: RenderTarget(width: 16, height: 16), options: options, table: table)
        #expect(confused.instances.map(\.slot) == [0, 0, 0, 0, 0, 0] && confused.batches == plan.batches)
    }

    @Test func `E-BATCH-1 no instance, one instance and a blend change`() throws {
        let table = TextureTable.testing(resident: ["t": (4, 4)])
        func batches(_ quads: [Quad], _ sprites: [Sprite] = []) throws -> [FramePlan.Batch] {
            try FramePlan(frame: FrameDescription(quads: quads, sprites: sprites), target: RenderTarget(width: 8, height: 8), options: RenderOptions(), table: table).batches
        }
        #expect(try batches([]).isEmpty)
        #expect(try batches([Quad(x: 0, y: 0, width: 0, height: 4, color: .red), Quad(x: 0, y: 0, width: 4, height: -1, texture: "t")]).isEmpty)
        #expect(try batches([Quad(x: 0, y: 0, width: 4, height: 4, color: .red)]) == [FramePlan.Batch(draws: 0..<1, blend: .opaque, textures: [])])
        let sprite = Sprite(rect: PixelRect(x: 0, y: 0, width: 4, height: 4), layers: [SpriteLayer(fill: .texture("t"))])
        #expect(try batches([], [sprite]) == [FramePlan.Batch(draws: 0..<1, blend: Self.over, textures: [0])])
        // Opaque then blended: two draws, and the sprite joins the blended quad's.
        let mixed = try batches(
            [Quad(x: 0, y: 0, width: 4, height: 4, color: .red), Quad(x: 0, y: 0, width: 4, height: 4, texture: "t"),
             Quad(x: 0, y: 0, width: 4, height: 4, color: .green, blend: Self.over)], [sprite])
        #expect(mixed == [
            FramePlan.Batch(draws: 0..<2, blend: .opaque, textures: [0]), FramePlan.Batch(draws: 2..<4, blend: Self.over, textures: [0]),
        ])
        #expect(mixed.map(\.stage) == [.textured, .textured] && FramePlan.Batch(draws: 0..<1, blend: .opaque, textures: []).stage == .solid)
        #expect(FramePlan.batches(of: [], limit: Self.K).isEmpty)
    }

    @Test func `E-BATCH-5 exactly K, K plus one, 2K and 2K plus one textures`() {
        let K = Self.K
        func split(_ pages: Int, limit: Int = K) -> [FramePlan.Batch] {
            FramePlan.batches(of: (0..<pages).map { Self.textured($0) }, limit: limit)
        }
        #expect(split(K) == [FramePlan.Batch(draws: 0..<K, blend: Self.over, textures: Array(0..<K))])
        #expect(split(K + 1) == [
            FramePlan.Batch(draws: 0..<K, blend: Self.over, textures: Array(0..<K)),
            FramePlan.Batch(draws: K..<(K + 1), blend: Self.over, textures: [K]),
        ])
        #expect(split(2 * K).map(\.draws) == [0..<K, K..<(2 * K)])
        #expect(split(2 * K + 1).map(\.draws) == [0..<K, K..<(2 * K), (2 * K)..<(2 * K + 1)])
        // A page met again after a split is in the new batch's set; one met again before it costs nothing.
        let again = [0, 1, 0, 1, 2, 0, 2].map { Self.textured($0) }
        #expect(FramePlan.batches(of: again, limit: 2) == [
            FramePlan.Batch(draws: 0..<4, blend: Self.over, textures: [0, 1]), FramePlan.Batch(draws: 4..<7, blend: Self.over, textures: [2, 0]),
        ])
        // A colour never splits and never joins a set.
        let colours = [Self.textured(0), Self.colored(), Self.textured(1), Self.colored(), Self.textured(2)]
        #expect(FramePlan.batches(of: colours, limit: 2).map(\.draws) == [0..<4, 4..<5])
        #expect(FramePlan.batches(of: [Self.colored(), Self.colored()], limit: 1) == [FramePlan.Batch(draws: 0..<2, blend: Self.over, textures: [])])
    }

    @Test func `E-BATCH-5 a limit outside 1 to K is clamped`() {
        let K = Self.K
        let draws = (0..<(K + 1)).map { Self.textured($0) }
        for limit in [0, -1, Int.min] {
            #expect(FramePlan.batches(of: draws, limit: limit) == FramePlan.batches(of: draws, limit: 1), "\(limit)")
        }
        #expect(FramePlan.batches(of: draws, limit: 1).count == K + 1)
        for limit in [K + 1, 1000, Int.max] {
            #expect(FramePlan.batches(of: draws, limit: limit) == FramePlan.batches(of: draws, limit: K), "\(limit)")
        }
        #expect(FramePlan.batches(of: draws, limit: K).count == 2)
        // The reference path: one draw per instance, however small the number asked for.
        for length in [1, 0, -5] {
            let single = FramePlan.batches(of: draws, limit: K, instancesPerDraw: length)
            #expect(single.map(\.draws) == draws.indices.map { $0..<($0 + 1) } && single.map(\.textures) == draws.indices.map { [$0] })
        }
        #expect(FramePlan.batches(of: draws, limit: K, instancesPerDraw: 2).map(\.draws.count) == Array(repeating: 2, count: K / 2) + [1])
    }

    @Test func `E-BATCH-3 batches partition the instances in order`() {
        var random = SplitMix64(seed: 0xBA7C_0003)
        for _ in 0..<1000 {
            let draws = Self.draws(&random, pages: 24)
            let limit = Int.random(in: 1...Self.K, using: &random)
            let batches = FramePlan.batches(of: draws, limit: limit)
            // Contiguous, in order, covering every draw once, each of one blend.
            #expect(batches.flatMap { Array($0.draws) } == Array(draws.indices))
            #expect(batches.allSatisfy { !$0.draws.isEmpty })
            for batch in batches {
                #expect(draws[batch.draws].allSatisfy { $0.blend == batch.blend })
            }
            #expect(batches.isEmpty == draws.isEmpty)
        }
    }

    @Test func `E-BATCH-5 no batch names more than the limit and none could have been longer`() {
        var random = SplitMix64(seed: 0xBA7C_0005)
        for _ in 0..<1000 {
            let draws = Self.draws(&random, pages: 40)
            let limit = Int.random(in: 1...Self.K, using: &random)
            let batches = FramePlan.batches(of: draws, limit: limit)
            for (number, batch) in batches.enumerated() {
                // The set is the batch's pages, distinct, in the order first used, and within the limit.
                var firstUse = [Int]()
                for page in draws[batch.draws].compactMap(Self.slot) where !firstUse.contains(page) {
                    firstUse.append(page)
                }
                #expect(batch.textures == firstUse && batch.textures.count <= limit)
                // The draw after it could not have joined: another blend, or a page outside a full set.
                guard number + 1 < batches.count else { continue }
                let next = draws[batch.draws.upperBound]
                let outside = Self.slot(next).map { !batch.textures.contains($0) } ?? false
                #expect(next.blend != batch.blend || (outside && batch.textures.count == limit))
            }
        }
        // K + 1 pages in one blend group, in any order, each drawn by a run of sprites, are exactly two draws, and
        // the second holds the last page's run alone.
        for _ in 0..<1000 {
            var pages = Array(0...Self.K)
            pages.shuffle(using: &random)
            let runs = pages.map { page in Array(repeating: page, count: Int.random(in: 1...4, using: &random)) }
            let batches = FramePlan.batches(of: runs.joined().map { Self.textured($0) }, limit: Self.K)
            #expect(batches.count == 2 && batches.last?.textures == [pages[Self.K]] && batches.last?.draws.count == runs[Self.K].count)
        }
    }
}
