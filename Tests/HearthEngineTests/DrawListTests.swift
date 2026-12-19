import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// The draw list: the plan's own recording read beside the description, with no device (E-RPT-3).
@Suite struct DrawListTests {
    static let target = RenderTarget(width: 64, height: 32)
    static let unit = PixelRect(x: 0, y: 0, width: 4, height: 4)

    static func list(
        _ frame: FrameDescription, target: RenderTarget = target, options: RenderOptions = RenderOptions(),
        _ library: TextureLibrary
    ) throws(EngineError) -> DrawList {
        try DrawList(frame: frame, target: target, options: options, textures: library)
    }

    @Test func `E-RPT-3 a layer that leaves no draw is recorded with its reason`() async throws {
        let library = try await ReportFixtures.library()
        let glow = SpriteLayer(fill: .color(.red), kind: .glow)
        let frame = FrameDescription(quads: [
            Quad(x: 0, y: 0, width: 0, height: 4, texture: "a"),
            Quad(x: 0, y: 0, width: 4, height: 0, color: .red),
            Quad(x: 0, y: 0, width: 4, height: 4, texture: "pending"),
        ], sprites: [
            Sprite(rect: Self.unit, layers: [SpriteLayer(fill: .color(.red), intensity: 0), SpriteLayer(fill: .color(.green))]),
            Sprite(rect: Self.unit, layers: [glow, SpriteLayer(fill: .texture("a"))], mode: .silhouette(.blue)),
            Sprite(rect: PixelRect(x: 0, y: 0, width: 4, height: 0), layers: [SpriteLayer(fill: .texture("a")), glow]),
            Sprite(rect: Self.unit, layers: [SpriteLayer(fill: .color(.red))], alpha: 0),
        ])
        let list = try Self.list(frame, library)
        #expect(list.drawables.map(\.source) == [.quad(0), .quad(1), .quad(2), .sprite(0), .sprite(1), .sprite(2), .sprite(3)])
        #expect(list.drawables.map { $0.layers.map(\.outcome) } == [
            [.absent(.noArea)], [.absent(.noArea)], [.absent(.notResident)],
            [.absent(.faded), .drawn(draw: 0, substitute: nil)],
            [.absent(.glowUnderSilhouette), .drawn(draw: 1, substitute: nil)],
            [.absent(.noArea), .absent(.noArea)],
            [.absent(.faded)],
        ])
        #expect(list.draws.count == 2)
        #expect(list.mapIDs == [4, 5])
    }

    @Test func `E-RPT-3 a substituted fill is recorded with its colour`() async throws {
        let library = try await ReportFixtures.library()
        let placeholder = RGBA8(1, 2, 3)
        let options = RenderOptions(missingTexture: .fallback, nonResident: .placeholder(placeholder))
        let frame = FrameDescription(quads: [
            Quad(x: 0, y: 0, width: 4, height: 4, texture: "pending"),
            Quad(x: 0, y: 0, width: 4, height: 4, texture: "nowhere"),
            Quad(x: 0, y: 0, width: 4, height: 4, texture: "atlas", region: "nowhere"),
            Quad(x: 0, y: 0, width: 4, height: 4, texture: "a"),
            Quad(x: 0, y: 0, width: 4, height: 4, color: .blue),
        ])
        let list = try Self.list(frame, options: options, library)
        #expect(list.drawables.map { $0.layers[0].outcome } == [
            .drawn(draw: 0, substitute: .placeholder), .drawn(draw: 1, substitute: .fallback),
            .drawn(draw: 2, substitute: .fallback), .drawn(draw: 3, substitute: nil), .drawn(draw: 4, substitute: nil),
        ])
        #expect(list.draws.map(\.color) == [placeholder, RenderOptions.fallbackColor, RenderOptions.fallbackColor, nil, .blue])
        #expect(list.draws.map(\.shown) == [
            nil, nil, nil, DrawList.Shown(texture: "a", x: 0, y: 0, width: 16, height: 16, pageWidth: 16, pageHeight: 16), nil,
        ])
        // A quad is one resting surface layer of full intensity, untinted.
        let quad = list.drawables[3]
        #expect(quad.layers[0].kind == .surface && quad.layers[0].intensity == 1 && quad.layers[0].pose == .rest)
        #expect(quad.tint == .white && quad.alpha == 1 && quad.mode == .plain && quad.order == nil && quad.canvas == nil)
        #expect(quad.mirrorAxis == nil && quad.rect == PixelRect(x: 0, y: 0, width: 4, height: 4))
    }

    @Test func `E-RPT-3 trimmed regions cells and mirrored and turned layers report the corners that are drawn`() async throws {
        let library = try await ReportFixtures.library()
        let trimmed = try TextureFixtures.sheet().trimmedRegions[3]
        let page = try #require(library.info("trimmed"))
        let rect = PixelRect(x: 8.5, y: 4.25, width: 16, height: 16)
        let frame = FrameDescription(sprites: [
            Sprite(rect: rect, layers: [SpriteLayer(fill: .region("trimmed", "cell3", .linear))]),
            Sprite(rect: rect, layers: [SpriteLayer(fill: .texture("sheet"), pose: .cell(column: 2, count: 4, row: 1, rows: 2))], mirrorAxis: 3),
            Sprite(
                rect: rect, layers: [SpriteLayer(fill: .texture("a"), pose: .turned(degrees: 33, pivot: CanvasPoint(x: 2, y: 9)))],
                canvas: CanvasSize(width: 32, height: 32), order: SpriteOrder(band: 2, depth: 1.5, id: 7, part: 1)),
        ])
        let list = try Self.list(frame, library)
        let plan = try FramePlan(frame: frame, target: Self.target, options: RenderOptions(), table: library.pin())
        #expect(plan.trace == nil)
        for (draw, place) in zip(list.draws, plan.places) {
            let corners = [place.topLeft, place.topRight, place.bottomLeft, place.bottomRight]
            #expect(draw.corners.map(\.x.bitPattern) == corners.map(\.x.bitPattern))
            #expect(draw.corners.map(\.y.bitPattern) == corners.map(\.y.bitPattern))
        }
        #expect(list.draws.count == 3 && plan.places.count == 3)
        #expect(list.draws[0].shown == DrawList.Shown(
            texture: "trimmed", x: trimmed.x, y: trimmed.y, width: trimmed.width, height: trimmed.height,
            pageWidth: page.width, pageHeight: page.height))
        #expect(list.draws[1].shown == DrawList.Shown(texture: "sheet", x: 16, y: 8, width: 8, height: 8, pageWidth: 32, pageHeight: 16))
        #expect(list.draws.map(\.blend) == [.premultipliedOver, .premultipliedOver, .premultipliedOver])
        // What the description says of a sprite is carried as it is.
        let last = list.drawables[2]
        #expect(last.order == SpriteOrder(band: 2, depth: 1.5, id: 7, part: 1) && last.canvas == CanvasSize(width: 32, height: 32))
        #expect(list.drawables[1].mirrorAxis == 3 && list.drawables[1].layers[0].pose == .cell(column: 2, count: 4, row: 1, rows: 2))
        #expect(last.layers[0].fill == .texture("a") && last.rect == rect)
    }

    @Test func `E-RPT-3 quads come first then sprites without a key then keyed ones`() async throws {
        let library = try await ReportFixtures.library()
        func sprite(_ order: SpriteOrder?) -> Sprite {
            Sprite(rect: Self.unit, layers: [SpriteLayer(fill: .color(.red))], order: order)
        }
        let frame = FrameDescription(quads: [
            Quad(x: 0, y: 0, width: 4, height: 4, color: .red), Quad(x: 0, y: 0, width: 4, height: 4, color: .green),
        ], sprites: [
            sprite(SpriteOrder(depth: 3, id: 1)), sprite(nil), sprite(SpriteOrder(depth: 1, id: 2)), sprite(nil),
            sprite(SpriteOrder(depth: 2, id: 3)),
        ])
        let list = try Self.list(frame, library)
        #expect(list.drawables.map(\.source) == [
            .quad(0), .quad(1), .sprite(1), .sprite(3), .sprite(2), .sprite(4), .sprite(0),
        ])
        #expect(list.mapIDs == [1, 2, 3, 4, 5, 6, 7])
        #expect(list.drawables.map { $0.layers[0].outcome } == (0..<7).map { .drawn(draw: $0, substitute: nil) })
    }

    @Test func `E-RPT-3 the draw list equals the plan on 1000 seeded frames`() async throws {
        let library = try await ReportFixtures.library()
        let table = library.pin()
        var drawn = 0
        var absent = 0
        for seed in 0..<1000 {
            var rng = SplitMix64(seed: UInt64(seed))
            let (frame, options) = ReportFixtures.frame(&rng)
            let plain = try FramePlan(frame: frame, target: ReportFixtures.target, options: options, table: table)
            let recorded = try FramePlan(frame: frame, target: ReportFixtures.target, options: options, table: table, recording: true)
            // Recording changes nothing of what is drawn.
            #expect(plain.trace == nil && recorded.trace != nil)
            #expect(recorded.draws == plain.draws && recorded.places == plain.places && recorded.batches == plain.batches)
            #expect(recorded.used == plain.used && recorded.stats == plain.stats && recorded.sprites == plain.sprites)
            let list = DrawList(plan: recorded, frame: frame)
            #expect(try DrawList(frame: frame, target: ReportFixtures.target, options: options, textures: library) == list)
            #expect(list.draws.count == plain.draws.count)
            #expect(list.draws.map(\.blend) == plain.draws.map(\.blend))
            #expect(list.draws.map { $0.corners.map(\.x) } == plain.places.map { [$0.topLeft.x, $0.topRight.x, $0.bottomLeft.x, $0.bottomRight.x] })
            #expect(list.draws.map { $0.corners.map(\.y) } == plain.places.map { [$0.topLeft.y, $0.topRight.y, $0.bottomLeft.y, $0.bottomRight.y] })
            // The batches are the plan's, name for slot, and partition the draws.
            #expect(list.batches.map(\.draws) == plain.batches.map(\.draws))
            #expect(list.batches.map(\.blend) == plain.batches.map(\.blend))
            #expect(list.batches.map(\.textured) == plain.batches.map { $0.stage == .textured })
            #expect(list.batches.map(\.textures) == plain.batches.map { $0.textures.map { table.ids[$0] } })
            #expect(list.batches.flatMap { Array($0.draws) } == Array(0..<plain.draws.count))
            for (index, batch) in list.batches.enumerated() {
                #expect(batch.draws.allSatisfy { list.draws[$0].batch == index })
            }
            // Every draw belongs to exactly one layer, in draw order; a draw samples or has a colour.
            let outcomes = list.drawables.flatMap { $0.layers.map(\.outcome) }
            let draws = outcomes.compactMap { outcome -> Int? in
                if case .drawn(let draw, _) = outcome { draw } else { nil }
            }
            #expect(draws == Array(0..<plain.draws.count))
            #expect(list.draws.allSatisfy { ($0.shown == nil) != ($0.color == nil) })
            for (draw, planned) in zip(list.draws, plain.draws) {
                if case .texture(let slot, _) = planned.source {
                    #expect(draw.shown?.texture == table.ids[slot])
                } else {
                    #expect(draw.shown == nil)
                }
            }
            // One drawable per quad and per sprite, and one layer per layer the sprite walks.
            #expect(list.drawables.count == frame.quads.count + frame.sprites.count)
            for drawable in list.drawables {
                if case .sprite(let index) = drawable.source {
                    #expect(drawable.layers.count == (try frame.sprites[index].resolvedLayers().count))
                }
            }
            drawn += draws.count
            absent += outcomes.count - draws.count
        }
        // The generator reaches both outcomes often: the property is not vacuous.
        #expect(drawn > 2000 && absent > 1000)
    }

    @Test func `E-RPT-3 every reason and substitute is reached by the seeded frames`() async throws {
        let library = try await ReportFixtures.library()
        var reasons = Set<DrawList.Absence>()
        var substitutes = Set<DrawList.Substitute>()
        for seed in 0..<200 {
            var rng = SplitMix64(seed: UInt64(seed))
            let (frame, options) = ReportFixtures.frame(&rng)
            for layer in try Self.list(frame, target: ReportFixtures.target, options: options, library).drawables.flatMap(\.layers) {
                switch layer.outcome {
                case .absent(let reason): reasons.insert(reason)
                case .drawn(_, let substitute): if let substitute { substitutes.insert(substitute) }
                }
            }
        }
        #expect(reasons == Set(DrawList.Absence.allCases) && substitutes == Set(DrawList.Substitute.allCases))
    }

    @Test func `E-RPT-3 a frame the engine refuses is refused with the same error`() async throws {
        let library = try await ReportFixtures.library()
        let quad = Quad(x: 0, y: 0, width: 4, height: 4, color: .red)
        func sprite(_ layer: SpriteLayer, mirrorAxis: Float? = nil, order: SpriteOrder? = nil) -> Sprite {
            Sprite(rect: Self.unit, layers: [layer], mirrorAxis: mirrorAxis, order: order)
        }
        let color = SpriteLayer(fill: .color(.red))
        let key = SpriteOrder(depth: 1, id: 1)
        let cases: [(FrameDescription, RenderTarget, EngineError)] = [
            (FrameDescription(), RenderTarget(width: 0, height: 4), .invalidTargetSize(width: 0, height: 4)),
            (FrameDescription(), RenderTarget(width: 4, height: 16385), .invalidTargetSize(width: 4, height: 16385)),
            (FrameDescription(), RenderTarget(width: 4, height: 4, format: .rgba16Float), .unsupportedFormat(.rgba16Float)),
            (FrameDescription(quads: [quad, Quad(x: .infinity, y: 0, width: 1, height: 1, color: .red)]), Self.target, .invalidQuad(index: 1)),
            (FrameDescription(quads: [Quad(x: 0, y: 0, width: 1, height: 1, color: .red, blend: .premultipliedOver), quad]),
             Self.target, .opaqueAfterBlended(index: 1)),
            (FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: "nowhere")]), Self.target, .missingTexture("nowhere")),
            (FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: "atlas", region: "nowhere")]),
             Self.target, .missingRegion("atlas", "nowhere")),
            (FrameDescription(sprites: [Sprite(rect: PixelRect(x: .nan, y: 0, width: 1, height: 1), layers: [color])]),
             Self.target, .invalidSprite(index: 0, .rectNotFinite)),
            (FrameDescription(sprites: [sprite(color, order: key), sprite(color, order: key)]), Self.target,
             .invalidSprite(index: 1, .duplicateOrder(of: 0))),
            (FrameDescription(sprites: [sprite(SpriteLayer(fill: .texture("a"), pose: .cell(column: 0, count: 3)))]), Self.target,
             .invalidSprite(index: 0, .sheetNotDivisible(width: 16, count: 3))),
            (FrameDescription(sprites: [sprite(SpriteLayer(fill: .texture("a"), pose: .cell(column: 0, count: 2, row: 0, rows: 3)))]),
             Self.target, .invalidSprite(index: 0, .sheetRowsNotDivisible(height: 16, rows: 3))),
            (FrameDescription(sprites: [sprite(SpriteLayer(fill: .region("trimmed", "cell0", .linear), pose: .cell(column: 0, count: 1)))]),
             Self.target, .invalidSprite(index: 0, .sheetTrimmed)),
            (FrameDescription(sprites: [sprite(SpriteLayer(fill: .color(.red), pose: .cell(column: 4, count: 4)))]), Self.target,
             .invalidSprite(index: 0, .cellOutOfRange(column: 4, count: 4))),
            (FrameDescription(sprites: [sprite(color, mirrorAxis: 3e38)]), Self.target,
             .invalidSprite(index: 0, .positionNotFinite(layer: 0))),
        ]
        for (frame, target, error) in cases {
            #expect(throws: error) { try Self.list(frame, target: target, library) }
        }
        // The largest target any device takes is described; one past it is not.
        #expect(try Self.list(FrameDescription(), target: RenderTarget(width: 16384, height: 1), library).drawables.isEmpty)
    }

    @Test func `E-RPT-3 describing a frame is not a use`() async throws {
        let library = try await ReportFixtures.library()
        let frame = FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: "a")])
        // An earlier frame drew every texture, so a purge of the unused takes what the last frame leaves out (a
        // page no frame has named is kept: E-MEM-6).
        _ = library.pin(naming: Set(library.pin().ids))
        let before = library.registry.lastUsed
        #expect(before.contains("a") && before.contains("soft"))
        _ = try Self.list(frame, library)
        #expect(library.registry.lastUsed == before)
        // Control: a planned frame that records its use keeps the texture through a purge of the unused.
        let table = library.pin()
        let plan = try FramePlan(frame: frame, target: Self.target, options: RenderOptions(), table: table)
        library.recordUse(plan.used, of: table)
        #expect(library.registry.lastUsed == ["a"])
        #expect(library.purge(.unused) > 0)
        #expect(library.info("a") != nil && library.info("soft") == nil)
        // A second library whose textures were all drawn and whose last frame drew none, then described only:
        // the purge releases what the described frame named.
        let described = try await ReportFixtures.library()
        _ = described.pin(naming: Set(described.pin().ids))
        _ = described.pin(naming: [])
        _ = try Self.list(frame, described)
        described.purge(.unused)
        #expect(described.info("a") == nil)
    }

    @Test func `E-RPT-3 described pages account like any others`() async throws {
        let atlas = try TextureFixtures.neighbourAtlas()
        let described = TextureLibrary.described()
        let (fake, _) = TextureLibrary.fake()
        let info = try await described.load("atlas", from: .bytes(atlas))
        let faked = try await fake.load("atlas", from: .bytes(atlas))
        #expect(faked == info)
        let spec = TexturePolicy.page(for: try TextureContainer(data: atlas))
        #expect(info.bytes == FakePageBackend.levelBytes(spec) && info.bytes == DescribedPageBackend.levelBytes(spec))
        #expect(info.width == 64 && info.height == 64 && info.levelCount == 7 && Set(info.regions.keys) == ["green", "unaligned", "page"])
        #expect(described.usage.bytes == info.bytes && described.usage.residentCount == 1)
        // The budget holds as on a device: the exact size fits, one byte less does not.
        _ = try await TextureLibrary.described(budget: info.bytes).load("atlas", from: .bytes(atlas))
        await #expect(throws: EngineError.textureOverBudget(id: "atlas", bytes: info.bytes, budget: info.bytes - 1)) {
            _ = try await TextureLibrary.described(budget: info.bytes - 1).load("atlas", from: .bytes(atlas))
        }
        // An installed image is one sRGB premultiplied level, and a purge releases it.
        try described.install("flat", image: try SyntheticCorpus.flat(.red, width: 3, height: 5))
        let flat = try #require(described.info("flat"))
        #expect(flat.width == 3 && flat.height == 5 && flat.levelCount == 1 && flat.bytes == 60)
        #expect(flat.colorSpace == .sRGB && flat.alpha == .premultiplied && flat.encoding == .rgba8)
        #expect(described.purge(.all) == info.bytes + 60 && described.usage.bytes == 0)
        // A page past the page limit is refused by the same audit, and ASTC levels count their blocks.
        #expect(throws: EngineError.texturePageTooLarge(width: 8193, height: 1)) {
            try described.install("wide", image: try PixelImage(width: 8193, height: 1, filledWith: .red))
        }
        let blocks = TextureSpec(purpose: .page, format: .astc4x4sRGB, width: 8, height: 8, levelCount: 2, usage: .shaderRead, storage: .private)
        #expect(DescribedPageBackend.levelBytes(blocks) == 4 * 16 + 16 && DescribedPageBackend().supportsASTC)
        var linear = blocks
        linear.format = .astc4x4
        #expect(DescribedPageBackend.levelBytes(linear) == 80)
        linear.format = .rgba8
        #expect(DescribedPageBackend.levelBytes(linear) == 8 * 8 * 4 + 4 * 4 * 4)
    }

    @Test(.requiresGPU) func `E-RPT-3 a described library cannot be rendered from`() async throws {
        let library = try await ReportFixtures.library()
        let renderer = try await HarnessGPU.makeRenderer()
        let frame = FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: "a")])
        let plan = try FramePlan(frame: frame, target: Self.target, options: RenderOptions(), table: library.pin())
        let slot = try #require(library.pin().index["a"])
        #expect(throws: EngineError.gpuFailure("texture slot \(slot) is not a Metal page")) {
            try renderer.backend.render(plan, target: Self.target)
        }
        // The renderer still draws its own frames afterwards: the refusal left no encoder open.
        let image = try renderer.render(FrameDescription(clearColor: .red), target: RenderTarget(width: 1, height: 1))
        #expect(image[0, 0] == .red)
    }

    // MARK: E-RPT-8, the pure half of the id map

    @Test func `E-RPT-8 more drawables than ids is refused`() {
        #expect(IDColor.maximum == 16_777_215)
        #expect(IDColor.color(of: 0) == nil && IDColor.color(of: -1) == nil && IDColor.color(of: 16_777_216) == nil)
        #expect(throws: EngineError.idMapOverflow(drawables: 16_777_216, limit: 16_777_215)) {
            try IDColor.check(drawables: 16_777_216)
        }
        #expect(throws: Never.self) { try IDColor.check(drawables: 16_777_215) }
        #expect(throws: Never.self) { try IDColor.check(drawables: 0) }
        #expect("\(EngineError.idMapOverflow(drawables: 3, limit: 2))" == "3 drawables; an id map holds 2")
    }

    @Test func `E-RPT-8 an id survives its colour at every byte boundary and on 1000 seeded ids`() {
        #expect(IDColor.color(of: 1) == RGBA8(1, 0, 0, 255) && IDColor.color(of: 255) == RGBA8(255, 0, 0, 255))
        #expect(IDColor.color(of: 256) == RGBA8(0, 1, 0, 255) && IDColor.color(of: 65_535) == RGBA8(255, 255, 0, 255))
        #expect(IDColor.color(of: 65_536) == RGBA8(0, 0, 1, 255) && IDColor.color(of: 16_777_215) == RGBA8(255, 255, 255, 255))
        #expect(IDColor.id(of: .clear) == 0 && IDColor.id(of: RGBA8(1, 2, 3, 0)) == 0x030201)
        var rng = SplitMix64(seed: 27)
        for _ in 0..<1000 {
            let id = Int.random(in: 1...IDColor.maximum, using: &rng)
            #expect(IDColor.color(of: id).map(IDColor.id) == id)
        }
    }

    @Test func `E-RPT-8 the id buffer is the draw's ids unless a control shifts or offsets them`() {
        #expect(OffscreenRenderer.idBuffer([1, 2, 3], shift: 0, offset: 0) == [1, 2, 3])
        #expect(OffscreenRenderer.idBuffer([1, 2, 3], shift: 1, offset: 0) == [2, 3, 1])
        #expect(OffscreenRenderer.idBuffer([1, 2, 3], shift: -1, offset: 0) == [3, 1, 2])
        #expect(OffscreenRenderer.idBuffer([1, 2, 3], shift: 7, offset: 0) == [2, 3, 1])
        #expect(OffscreenRenderer.idBuffer([1, 2, 3], shift: 0, offset: 1) == [2, 3, 4])
        #expect(OffscreenRenderer.idBuffer([], shift: 1, offset: 1) == [])
        #expect(RenderOptions().controls.idShift == 0 && RenderOptions().controls.idOffset == 0)
    }

    @Test func `E-PSO-2 the on-screen set holds no id stage`() {
        for layout in PassLayout.allCases {
            let frame = PipelineKey.precompiled(layout: layout)
            let capturing = PipelineKey.precompiled(layout: layout, idMap: true)
            #expect(frame == PipelineKey.precompiled(layout: layout, idMap: false))
            #expect(frame.allSatisfy { !$0.stage.isID })
            #expect(capturing.count == frame.count + 4 && Array(capturing.prefix(frame.count)) == frame)
            #expect(capturing.suffix(4).prefix(2).map(\.description) == ["solidID/opaque/\(layout)/ids", "texturedID/opaque/\(layout)/ids"])
            #expect(capturing.suffix(4) == [
                PipelineKey.ids(.solid, layout: layout), .ids(.textured, layout: layout), .ids(.solid, layout: layout, fragmentDepth: true),
                .ids(.textured, layout: layout, fragmentDepth: true),
            ])
            let drawable = PipelineKey.precompiled(layout: layout, targetFormats: [.bgra8Unorm])
            #expect(drawable.count == 7 && drawable.allSatisfy { !$0.stage.isID })
        }
        // One rgba8 attachment, written, blending off, whatever the layout; the textured one samples.
        for key in [PipelineKey.ids(.solid, layout: .singlePass), .ids(.textured, layout: .twoPass)] {
            #expect(key.attachments == [PipelineKey.Attachment(format: .rgba8Unorm, writes: true, blend: .opaque)])
            #expect(key.functions.vertex == "quad_vertex" && key.targetFormat == nil && key.blend == .opaque)
        }
        #expect(PipelineKey.ids(.solid, layout: .twoPass).functions.fragment == "quad_solid_id_fragment")
        #expect(PipelineKey.ids(.textured, layout: .singlePass).functions.fragment == "quad_textured_id_fragment")
        #expect(PipelineKey.Stage.solidID.isID && PipelineKey.Stage.texturedID.isID)
        #expect(!PipelineKey.Stage.solid.isID && !PipelineKey.Stage.textured.isID && !PipelineKey.Stage.final.isID)
    }
}
