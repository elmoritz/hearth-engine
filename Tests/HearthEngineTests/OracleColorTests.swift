#if os(macOS)
import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// The Blender oracle (E-COL-5): the three oracle scenes of the vendored art tier, drawn under both answers of
/// Decisions D1 and compared with Blender's own render on the FLIP tier.
///
/// What is held: in the space the pinned kit's layers were split in (kit 1.9.1: display values, `B`) the scenes
/// meet the catalogue's thresholds. The product's path (`A`, linear light, provisional) is measured and reported,
/// not held, until D1 is decided. The numbers and the sheets a person judges them by are left in `.build/oracle`.
/// The references are HE-35's candidates: nothing here approves one.
@Suite struct OracleColorTests {
    typealias Option = CompositingOption

    static let glow = "oracle-glow"
    static let buildings = "oracle-buildings"
    static let tiles = "oracle-tiles"
    /// Where the report and the sheets are written: a build product, like the views of a reference.
    static let folder = Repo.root.appendingPathComponent(".build/oracle")
    static let tolerance = NearExactTolerance(typicalDelta: 1, typicalPerMille: 1000, maximumDelta: 1)
    static let flip = GoldenTier.flip(OracleComparison.threshold, pixelsPerDegree: OracleComparison.pixelsPerDegree)

    /// The straight texels of the textures a frame names, by texture name.
    static func pages(of frame: FrameDescription) throws -> [String: PixelImage] {
        let vendored = try OracleCorpusTests.pages.get()
        return try Dictionary(uniqueKeysWithValues: OracleCorpusTests.textures(of: frame).map { ($0, try #require(vendored["\($0).ktx2"])) })
    }

    /// Blender's pixels of a scene, laid out straight.
    static func layout(_ scene: String) throws -> PixelImage {
        let entry = try #require(try OracleCorpusTests.listing.get().references.first { $0.name == scene })
        return try OracleTier.layout(entry, pages: try OracleCorpusTests.pages.get())
    }

    /// Blender's render of each scene in each option's premultiplied form. A's is the stored reference (HE-35's
    /// candidate); B's is the same layout under B's rule and is stored nowhere.
    static let references = Result {
        try Dictionary(uniqueKeysWithValues: OracleCorpusTests.scenes.map { scene in
            (scene, [
                Option.linearLight: try #require(try OracleCorpusTests.references.get()[scene]),
                Option.displayValues: Option.displayValues.premultiplied(try layout(scene)),
            ])
        })
    }

    static func reference(_ scene: String, _ option: Option) throws -> PixelImage {
        try #require(try references.get()[scene]?[option])
    }

    static func render(_ view: SceneView, _ option: Option, restrictions: GPURestrictions = .none) async throws -> (image: PixelImage, counters: GPUCounters) {
        try await OracleRender.render(view.frame, target: view.target, pages: try pages(of: view.frame), option: option, restrictions: restrictions)
    }

    /// The six measurements (three scenes, two options) with what a sheet shows of each.
    struct Measured: Sendable {
        var scenes: [OracleComparison.Scene]
        var rows: [String: [OracleComparison.Row]]

        func answer(_ scene: String, _ option: Option) throws -> OracleMeasurement {
            try #require(scenes.first { $0.name == scene }?.answers.first { $0.option == option })
        }
    }

    /// Measured once per process: a comparison of a megapixel takes seconds.
    static let measured = Task { try await measure() }

    static func measure() async throws -> Measured {
        var jobs = [(scene: String, option: Option, rendered: PixelImage, reference: PixelImage)]()
        for scene in OracleCorpusTests.scenes {
            let view = try OracleCorpusTests.scene(scene)
            for option in Option.allCases {
                jobs.append((scene, option, try await render(view, option).image, try reference(scene, option)))
            }
        }
        let compared = try await withThrowingTaskGroup(of: (Int, OracleMeasurement, PixelImage).self) { group in
            for (index, job) in jobs.enumerated() {
                group.addTask {
                    let result = try OracleComparison.measure(scene: job.scene, option: job.option, rendered: job.rendered, reference: job.reference)
                    return (index, result.measurement, result.map)
                }
            }
            var results = [Int: (OracleMeasurement, PixelImage)]()
            for try await (index, measurement, map) in group {
                results[index] = (measurement, map)
            }
            return results
        }
        var measured = Measured(scenes: [], rows: [:])
        for scene in OracleCorpusTests.scenes {
            var answers = [OracleMeasurement]()
            for (index, job) in jobs.enumerated() where job.scene == scene {
                let (measurement, map) = try #require(compared[index])
                answers.append(measurement)
                measured.rows[scene, default: []].append(OracleComparison.Row(option: job.option, reference: job.reference, rendered: job.rendered, map: map))
            }
            let size = try reference(scene, .linearLight)
            measured.scenes.append(OracleComparison.Scene(
                name: scene, width: size.width, height: size.height,
                reference: try OracleComparison.stored("\(Repo.oracleFolder)/\(scene).png", under: Repo.root), answers: answers))
        }
        return measured
    }

    /// The glow scene with its stack changed.
    static func glowScene(_ change: (inout [Sprite.Element]) -> Void) throws -> SceneView {
        var view = try OracleCorpusTests.scene(glow)
        change(&view.frame.sprites[0].stack)
        return view
    }

    // MARK: the comparison

    @Test(.requiresGPU) func `E-COL-5 the buildings and the tiles match Blender in either space`() async throws {
        let measured = try await Self.measured.value
        for scene in [Self.buildings, Self.tiles] {
            for option in Option.allCases {
                let answer = try measured.answer(scene, option)
                #expect(answer.meets, "\(scene) \(option): mean \(answer.mean), 99th percentile \(answer.percentile99)")
                // They composite nothing: each pixel is one Blender pixel through the texture path.
                #expect(answer.histogram[2...].allSatisfy { $0 == 0 }, "\(scene) \(option): \(answer.histogram)")
            }
        }
        #expect(measured.scenes.map(\.name) == OracleCorpusTests.scenes)
        #expect(measured.scenes.allSatisfy { $0.answers.map(\.option) == [.linearLight, .displayValues] })
    }

    @Test(.requiresGPU) func `E-COL-5 the glow scene matches Blender in the space the pinned kit's layers were split in`() async throws {
        let measured = try await Self.measured.value
        let held = try measured.answer(Self.glow, .displayValues)
        #expect(held.meets, "mean \(held.mean), 99th percentile \(held.percentile99), \(held.histogram)")
        #expect(held.mean <= 0.02 && held.percentile99 <= 0.15)
        // The product's path is measured and reported, not held, while D1 is open.
        let product = try measured.answer(Self.glow, .linearLight)
        #expect((0...1).contains(product.mean) && (0...1).contains(product.percentile99))
        #expect(held.mean < product.mean && held.percentile99 < product.percentile99, "A: mean \(product.mean), 99th percentile \(product.percentile99)")
        #expect(held.histogram.reduce(0, +) == 512 * 1024 && product.histogram.reduce(0, +) == 512 * 1024)
    }

    @Test(.requiresGPU) func `E-COL-5 control the glow composited in the other space does not match Blender`() async throws {
        // The same scene, the same comparison, the layers composited in the space the kit did not split them in.
        // Judged on the 99th percentile alone: the mean is diluted by a canvas that is mostly empty.
        let other = try await Self.measured.value.answer(Self.glow, .linearLight)
        #expect(other.percentile99 > OracleComparison.threshold.percentile99, "99th percentile \(other.percentile99)")
        #expect(!other.meets)
    }

    @Test(.requiresGPU) func `E-COL-5 control the glow drawn as a surface does not match Blender`() async throws {
        let view = try Self.glowScene { stack in
            if case .layer(var layer) = stack[1] {
                layer.kind = .surface
                stack[1] = .layer(layer)
            }
        }
        let scene = try OracleCorpusTests.scene(Self.glow)
        #expect(view != scene && OracleCorpusTests.textures(of: view.frame) == ["bakery-base", "bakery-glow", "bakery-smoke"])
        let drawn = try await Self.render(view, .displayValues)
        let outcome = try GoldenCheck.control(drawn.image, against: try Self.reference(Self.glow, .displayValues), tier: Self.flip, breaking: "the glow layer drawn as a surface")
        #expect(outcome.passed, "\(outcome.summary)")
    }

    @Test(.requiresGPU) func `E-COL-5 control the glow left out does not match Blender`() async throws {
        let view = try Self.glowScene { $0.remove(at: 1) }
        #expect(OracleCorpusTests.textures(of: view.frame) == ["bakery-base", "bakery-smoke"])
        let drawn = try await Self.render(view, .displayValues)
        let outcome = try GoldenCheck.control(drawn.image, against: try Self.reference(Self.glow, .displayValues), tier: Self.flip, breaking: "the glow layer left out")
        #expect(outcome.passed, "\(outcome.summary)")
    }

    @Test(.requiresGPU) func `E-COL-5 control two tiles exchanged do not match Blender`() async throws {
        var view = try OracleCorpusTests.scene(Self.tiles)
        let first = view.frame.sprites[0].stack
        view.frame.sprites[0].stack = view.frame.sprites[1].stack
        view.frame.sprites[1].stack = first
        // Still the scene: the three tiles in their places, two of them with the other's texture.
        #expect(OracleCorpusTests.textures(of: view.frame) == ["plot-locked", "grass", "plot-available"])
        for option in Option.allCases {
            let drawn = try await Self.render(view, option)
            let outcome = try GoldenCheck.control(drawn.image, against: try Self.reference(Self.tiles, option), tier: Self.flip, breaking: "two tiles exchanged")
            #expect(outcome.passed, "\(option): \(outcome.summary)")
        }
    }

    @Test(.requiresGPU) func `E-COL-5 control the two buildings exchanged do not match Blender`() async throws {
        var view = try OracleCorpusTests.scene(Self.buildings)
        let first = view.frame.quads[0].fill
        view.frame.quads[0].fill = view.frame.quads[1].fill
        view.frame.quads[1].fill = first
        #expect(OracleCorpusTests.textures(of: view.frame) == ["bakery", "windmill"] && view.frame.quads.map(\.rect.x) == [0, 512])
        let drawn = try await Self.render(view, .displayValues)
        let outcome = try GoldenCheck.control(drawn.image, against: try Self.reference(Self.buildings, .displayValues), tier: Self.flip, breaking: "the two buildings exchanged")
        #expect(outcome.passed, "\(outcome.summary)")
    }

    @Test(.requiresGPU) func `E-COL-5 the measurement of both answers is written for the owner`() async throws {
        let measured = try await Self.measured.value
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let stamp = String(decoding: try OracleCorpusTests.data(OracleTier.stampFile), as: UTF8.self).trimmingCharacters(in: .newlines)
        let report = OracleComparison.report(kit: stamp, scenes: measured.scenes)
        let file = Self.folder.appendingPathComponent("E-COL-5.json")
        try Data(report).write(to: file, options: .atomic)
        #expect([UInt8](try Data(contentsOf: file)) == report)
        // It is the writer's JSON and holds the six measurements the other tests judged.
        let parsed = SceneValue(json: try SceneJSON.parse(report), path: "")
        #expect(try SceneJSON.parse(report).written() == report)
        let scenes = try parsed.members().value("scenes").elements()
        #expect(scenes.count == 3)
        for (scene, written) in zip(measured.scenes, scenes) {
            let members = try written.members()
            #expect(try members.value("name").string() == scene.name)
            let answers = try members.value("answers").elements()
            #expect(try answers.map { try $0.members().value("answer").string() } == ["A", "B"])
            #expect(try answers.map { try $0.members().value("meets").bool() } == scene.answers.map(\.meets))
        }

        // A sheet per scene and background: two rows of three panels, opaque, so no viewer blends anything.
        for scene in measured.scenes {
            let rows = try #require(measured.rows[scene.name])
            #expect(rows.map(\.option) == [.linearLight, .displayValues])
            for background in ReviewBackground.declared {
                let sheet = try OracleComparison.sheet(rows, over: background)
                #expect(sheet.width == scene.width * 3 && sheet.height == scene.height * 2 && sheet.isOpaque, "\(scene.name) \(background.label)")
                let encoded = PNGEncoder.encode(sheet)
                let url = Self.folder.appendingPathComponent("\(scene.name).over-\(background.hex.dropFirst()).png")
                try Data(encoded).write(to: url, options: .atomic)
                #expect([UInt8](try Data(contentsOf: url)) == encoded, "\(url.lastPathComponent)")
                if scene.name == Self.tiles {
                    #expect(try PNGDecoder.decode(encoded) == sheet)
                }
            }
        }
    }

    @Test func `E-COL-5 a reference is reported as approved only by its approval record`() throws {
        for scene in OracleCorpusTests.scenes {
            let path = "\(Repo.oracleFolder)/\(scene).png"
            let stored = try OracleComparison.stored(path, under: Repo.root)
            let url = Repo.root.appendingPathComponent(path)
            let hash = ReferenceView.sha256(try Data(contentsOf: url))
            #expect(stored.file == path && stored.sha256 == hash && stored.sha256.count == 64)
            // Whatever the owner has decided by the time this runs, the report says what the record says.
            #expect(stored.approved == ReferenceApproval.status(of: url, at: path).isApproved)
            if stored.approved {
                #expect(FileManager.default.fileExists(atPath: ReferenceApproval.record(for: url).path))
            }
        }
        // A file without a record is a candidate, and is reported as one.
        let directory = try ReportFixtures.directory("oracle-candidate")
        try Data(PNGEncoder.encode(try PixelImage(width: 1, height: 1, filledWith: .red))).write(to: directory.appendingPathComponent("candidate.png"))
        #expect(try OracleComparison.stored("candidate.png", under: directory).approved == false)
        #expect(throws: (any Error).self) { try OracleComparison.stored("absent.png", under: directory) }
    }

    // MARK: the two answers, analytically

    @Test(.requiresGPU) func `E-COL-5 the two answers rendered are 188 and 128 for half white over black`() async throws {
        let whole = PixelRect(x: 0, y: 0, width: 4, height: 4)
        let target = RenderTarget(width: 4, height: 4)
        func flat(_ color: RGBA8) throws -> PixelImage { try PixelImage(width: 4, height: 4, filledWith: color) }
        let half = FrameDescription(clearColor: .black, quads: [Quad(rect: whole, fill: .texture("half"), blend: .premultipliedOver)])
        // Light added to a grey ground. The ground is a page: under B a colour is decoded on its way in.
        let lit = FrameDescription(sprites: [Sprite(rect: whole, layers: [SpriteLayer(fill: .texture("grey")), SpriteLayer(fill: .texture("light"), kind: .glow)])])
        let pages = ["half": try flat(RGBA8(255, 255, 255, 128)), "grey": try flat(RGBA8(128, 128, 128)), "light": try flat(RGBA8(64, 64, 64))]
        let added = ColorMathTests.encodedByte(ColorMathTests.decode(128.0 / 255) + ColorMathTests.decode(64.0 / 255))
        #expect(added == 141)
        for (option, covered, sum) in [(Option.linearLight, 188, added), (.displayValues, 128, 192)] {
            for layout in bothPassLayouts {
                let over = try await OracleRender.render(half, target: target, pages: pages, option: option, restrictions: layout.restrictions)
                #expect(ColorPipelineGPUTests.reads(over.image, covered), "\(option) \(layout.restrictions): \(String(describing: over.image[0, 0]))")
                let light = try await OracleRender.render(lit, target: target, pages: pages, option: option, restrictions: layout.restrictions)
                #expect(ColorPipelineGPUTests.reads(light.image, sum), "\(option) \(layout.restrictions): \(String(describing: light.image[0, 0]))")
                #expect(over.counters.renderPasses == layout.passes && light.counters.renderPasses == layout.passes)
            }
        }
        // The two answers are two numbers: neither reads as the other.
        let display = try await OracleRender.render(half, target: target, pages: pages, option: .displayValues)
        #expect(!ColorPipelineGPUTests.reads(display.image, 188))
    }

    /// The glow scene's three layers composited here, in `Double`, in an option's space: the base, the glow
    /// added to it (light without coverage), the smoke over both. Takes nothing from the engine.
    static func stacked(base: PixelImage, glow: PixelImage, smoke: PixelImage, _ option: Option) throws -> PixelImage {
        func light(_ byte: UInt8) -> Double {
            option == .linearLight ? ColorMathTests.decode(Double(byte) / 255) : Double(byte) / 255
        }
        func byte(_ value: Double) -> UInt8 {
            option == .linearLight ? UInt8(ColorMathTests.encodedByte(value)) : UInt8((min(1, max(0, value)) * 255).rounded())
        }
        var out = try PixelImage(width: base.width, height: base.height, filledWith: .clear)
        for y in 0..<base.height {
            for x in 0..<base.width {
                guard let b = base[x, y], let g = glow[x, y], let s = smoke[x, y], b.a != 0 || g.a != 0 || s.a != 0 else { continue }
                let (ba, ga, sa) = (Double(b.a) / 255, Double(g.a) / 255, Double(s.a) / 255)
                func channel(_ base: UInt8, _ glow: UInt8, _ smoke: UInt8) -> UInt8 {
                    byte(light(smoke) * sa + (light(base) * ba + light(glow) * ga) * (1 - sa))
                }
                let alpha = sa + ba * (1 - sa)
                out.set(x: x, y: y, to: RGBA8(channel(b.r, g.r, s.r), channel(b.g, g.g, s.g), channel(b.b, g.b, s.b), UInt8((alpha * 255).rounded())))
            }
        }
        return out
    }

    @Test(.requiresGPU) func `E-COL-5 the glow scene is the composite of its three layers in each answer's space`() async throws {
        let view = try OracleCorpusTests.scene(Self.glow)
        let pages = try Self.pages(of: view.frame)
        let (base, glow, smoke) = (try #require(pages["bakery-base"]), try #require(pages["bakery-glow"]), try #require(pages["bakery-smoke"]))
        var expected = [PixelImage]()
        for option in Option.allCases {
            let composite = try Self.stacked(base: base, glow: glow, smoke: smoke, option)
            expected.append(composite)
            for layout in bothPassLayouts {
                let drawn = try await Self.render(view, option, restrictions: layout.restrictions)
                let result = try NearExact.compare(drawn.image, composite, tolerance: Self.tolerance)
                #expect(result.passed, "\(option) \(layout.restrictions): largest difference \(result.maximumDelta) at \(String(describing: result.worstX)),\(String(describing: result.worstY))")
                #expect(drawn.counters.renderPasses == layout.passes && drawn.counters.instances == 3)
            }
        }
        // The two spaces give two images.
        #expect(try !NearExact.compare(expected[0], expected[1], tolerance: Self.tolerance).passed)
    }

    @Test(.requiresGPU) func `E-COL-5 each answer's composite over an opaque page is that answer's engine render`() async throws {
        var random = SplitMix64(seed: 0xD1_0A_0B)
        let alphas: [UInt8] = [0, 1, 64, 128, 200, 254, 255]
        let image = try TextureFixtures.image(width: 16, height: 16) { x, y in
            let alpha = (x + y) % 2 == 0 ? alphas[(x / 2 + y) % alphas.count] : UInt8.random(in: 0...255, using: &random)
            return RGBA8(UInt8.random(in: 0...255, using: &random), UInt8.random(in: 0...255, using: &random), UInt8.random(in: 0...255, using: &random), alpha)
        }
        let whole = PixelRect(x: 0, y: 0, width: 16, height: 16)
        let frame = FrameDescription(quads: [Quad(rect: whole, fill: .texture("ground")), Quad(rect: whole, fill: .texture("image"), blend: .premultipliedOver)])
        for option in Option.allCases {
            for background in ReviewBackground.declared {
                let pages = ["ground": try PixelImage(width: 16, height: 16, filledWith: background.color), "image": image]
                let drawn = try await OracleRender.render(frame, target: RenderTarget(width: 16, height: 16), pages: pages, option: option)
                let composite = option.composited(option.premultiplied(image), over: background.color)
                let result = try NearExact.compare(drawn.image, composite, tolerance: Self.tolerance)
                #expect(result.passed && drawn.image.isOpaque, "\(option) \(background.label): largest difference \(result.maximumDelta)")
                // Drawn by the other option's rule the same image is another picture: the panel a sheet must not show.
                let other = option == .linearLight ? Option.displayValues : .linearLight
                #expect(try !NearExact.compare(drawn.image, other.composited(option.premultiplied(image), over: background.color), tolerance: Self.tolerance).passed)
            }
        }
    }

    @Test(.requiresGPU) func `E-COL-5 a scene whose texture is not loaded is refused not measured`() async throws {
        let view = try OracleCorpusTests.scene(Self.glow)
        var pages = try Self.pages(of: view.frame)
        pages["bakery-glow"] = nil
        for option in Option.allCases {
            await #expect(throws: EngineError.missingTexture("bakery-glow")) {
                try await OracleRender.render(view.frame, target: view.target, pages: pages, option: option)
            }
        }
    }

    // MARK: the rules of the two answers, no GPU

    @Test func `E-COL-5 each answer premultiplies half white to its own number`() throws {
        let half = RGBA8(255, 255, 255, 128)
        #expect(Option.linearLight.premultiplied(half) == RGBA8(188, 188, 188, 128))
        #expect(Option.displayValues.premultiplied(half) == RGBA8(128, 128, 128, 128))
        for alpha in 0...255 {
            let white = RGBA8(255, 255, 255, UInt8(alpha))
            #expect(Option.linearLight.premultiplied(white) == white.premultiplied())
            // White in display values is its coverage.
            #expect(Option.displayValues.premultiplied(white) == RGBA8(UInt8(alpha), UInt8(alpha), UInt8(alpha), UInt8(alpha)))
        }
        // B rounds to the nearest byte: 100 * 128 / 255 is 50.2, 3 * 128 / 255 is 1.506.
        #expect(Option.displayValues.premultiplied(RGBA8(100, 3, 1, 128)) == RGBA8(50, 2, 1, 128))
        #expect(Option.allCases.map(\.rawValue) == ["A", "B"] && Option.allCases.map(\.space) == ["linear light", "display values"])
        // The page and the options that draw each: the bytes are the same, the flags are not.
        let texels = RGBA8(10, 20, 30, 40)
        for (option, colorSpace, encode) in [(Option.linearLight, TextureColorSpace.sRGB, true), (.displayValues, .linear, false)] {
            guard case .bytes(let data) = option.page(try PixelImage(width: 1, height: 1, filledWith: texels)) else {
                Issue.record("\(option): the page is not a container in memory")
                continue
            }
            let container = try TextureContainer(data: data)
            #expect(container.colorSpace == colorSpace && container.alpha == .straight && container.levelCount == 1)
            #expect([UInt8](container.data[container.levels[0]]) == [10, 20, 30, 40])
            #expect(option.renderOptions.controls.outputEncode == encode)
        }
        #expect(Option.linearLight.renderOptions == RenderOptions())
    }

    @Test func `E-COL-5 half white over the light background reads each answer's own number`() {
        let light = ReviewBackground.light.color
        #expect(light == RGBA8(0xF3, 0xF2, 0xEE))
        // Computed here. A: encode(0.5 coverage of white + the rest of the background, in linear light).
        let coverage = 128.0 / 255
        let linear = [light.r, light.g, light.b].map { ColorMathTests.encodedByte(coverage + (1 - coverage) * ColorMathTests.decode(Double($0) / 255)) }
        // B: the bytes, 128 + (1 - 128/255) * background.
        let display = [light.r, light.g, light.b].map { Int((128 + (1 - coverage) * Double($0)).rounded()) }
        #expect(linear == [249, 249, 247] && display == [249, 249, 247])
        let a = Option.linearLight.composited(Option.linearLight.premultiplied(RGBA8(255, 255, 255, 128)), over: light)
        let b = Option.displayValues.composited(Option.displayValues.premultiplied(RGBA8(255, 255, 255, 128)), over: light)
        #expect([a.r, a.g, a.b].map(Int.init) == linear && a.a == 255)
        #expect([b.r, b.g, b.b].map(Int.init) == display && b.a == 255)
        // B's bytes drawn by A's rule are a grey some 36 steps darker: the panel a sheet with one rule would show.
        let wrong = Option.linearLight.composited(Option.displayValues.premultiplied(RGBA8(255, 255, 255, 128)), over: light)
        #expect(wrong == RGBA8(128, 128, 128, 128).composited(over: light) && (210...215).contains(Int(wrong.r)))
        // Over the dark background the two rules differ on the colour itself: half grey 200.
        let dark = ReviewBackground.dark.color
        let grey = RGBA8(200, 200, 200, 128)
        let onDark = Option.allCases.map { Int($0.composited($0.premultiplied(grey), over: dark).r) }
        // Within one step: A's premultiplied byte is rounded before it is composited.
        #expect(abs(onDark[0] - ColorMathTests.encodedByte(coverage * ColorMathTests.decode(200.0 / 255) + (1 - coverage) * ColorMathTests.decode(Double(dark.r) / 255))) <= 1)
        #expect(onDark[1] == Int((Double(Int((200 * coverage).rounded())) + (1 - coverage) * Double(dark.r)).rounded()) && onDark[0] > onDark[1] + 20)
    }

    @Test func `E-COL-5 the premultiply and composite rules hold for seeded colours`() throws {
        var random = SplitMix64(seed: 0xE_C0_15)
        func byte() -> UInt8 { UInt8.random(in: 0...255, using: &random) }
        for index in 0..<1000 {
            let color = RGBA8(byte(), byte(), byte(), [0, 1, 254, 255, byte()][index % 5])
            let background = RGBA8(byte(), byte(), byte())
            let both = Option.allCases.map { $0.premultiplied(color) }
            for (option, premultiplied) in zip(Option.allCases, both) {
                #expect(premultiplied.a == color.a, "case \(index)")
                #expect(premultiplied.r <= color.r && premultiplied.g <= color.g && premultiplied.b <= color.b, "case \(index)")
                #expect(option.premultiplied(RGBA8(color.r, color.g, color.b, 255)) == RGBA8(color.r, color.g, color.b, 255))
                #expect(option.premultiplied(RGBA8(color.r, color.g, color.b, 0)) == .clear)
                // More colour and more coverage never give less.
                if color.r < 255 {
                    #expect(option.premultiplied(RGBA8(color.r + 1, color.g, color.b, color.a)).r >= premultiplied.r, "case \(index)")
                }
                if color.a < 255 {
                    #expect(option.premultiplied(RGBA8(color.r, color.g, color.b, color.a + 1)).r >= premultiplied.r, "case \(index)")
                }
                // Over an opaque background the result is opaque; an opaque pixel covers; a clear one leaves it.
                let composite = option.composited(premultiplied, over: background)
                #expect(composite.a == 255, "case \(index)")
                #expect(option.composited(RGBA8(color.r, color.g, color.b, 255), over: background) == RGBA8(color.r, color.g, color.b, 255))
                #expect(option.composited(.clear, over: background) == background && option.composited(.clear, over: color) == color)
                // Between the background and the colour, within the rounding of the premultiplied byte.
                for (drawn, (below, above)) in zip([composite.r, composite.g, composite.b], [(background.r, color.r), (background.g, color.g), (background.b, color.b)]) {
                    #expect(Int(drawn) >= Int(min(below, above)) - 1 && Int(drawn) <= Int(max(below, above)) + 1, "case \(index) \(option)")
                }
            }
            // Encoding is concave: light multiplied in linear light is never darker than the bytes multiplied.
            #expect(both[0].r >= both[1].r && both[0].g >= both[1].g && both[0].b >= both[1].b, "case \(index)")
            // A's rules are the engine's and the harness's.
            #expect(both[0] == color.premultiplied() && Option.linearLight.composited(both[0], over: background) == both[0].composited(over: background))
            // B's composite is the bytes: source plus what the coverage leaves of the background.
            let rest = 1 - Double(color.a) / 255
            #expect(Int(Option.displayValues.composited(both[1], over: background).g) == Int((Double(both[1].g) + rest * Double(background.g)).rounded()), "case \(index)")
        }
        // Light beyond coverage (a glow over nothing) clamps at white under B, as the target clamps.
        #expect(Option.displayValues.composited(RGBA8(200, 100, 0, 0), over: RGBA8(100, 100, 100)) == RGBA8(255, 200, 100))
        #expect(Option.displayValues.composited(RGBA8(10, 20, 30, 0), over: RGBA8(1, 2, 3, 0)) == RGBA8(11, 22, 33, 0))

        // An image is premultiplied and composited pixel by pixel, the shortcuts for clear and opaque included.
        let image = try TextureFixtures.image(width: 8, height: 8) { x, y in
            switch (x + y) % 4 {
            case 0: .clear
            case 1: RGBA8(byte(), byte(), byte(), 255)
            case 2: RGBA8(byte(), byte(), byte(), 0)
            default: RGBA8(byte(), byte(), byte(), byte())
            }
        }
        for option in Option.allCases {
            for background in [RGBA8(0xF3, 0xF2, 0xEE), RGBA8(30, 35, 43, 128), .clear] {
                let premultiplied = option.premultiplied(image), composite = option.composited(image, over: background)
                for y in 0..<8 {
                    for x in 0..<8 {
                        let pixel = try #require(image[x, y])
                        #expect(premultiplied[x, y] == option.premultiplied(pixel), "\(option) \(x),\(y)")
                        #expect(composite[x, y] == option.composited(pixel, over: background), "\(option) \(x),\(y)")
                    }
                }
            }
        }
    }

    @Test func `E-COL-5 the reference of an answer is the straight layout under that answer's rule`() throws {
        var differing = [String: Int]()
        for scene in OracleCorpusTests.scenes {
            let layout = try Self.layout(scene)
            let (a, b) = (try Self.reference(scene, .linearLight), try Self.reference(scene, .displayValues))
            // A's is the stored reference, byte for byte, and B's the same pixels under B's rule.
            #expect(Option.linearLight.premultiplied(layout) == a && Option.displayValues.premultiplied(layout) == b, "\(scene)")
            #expect(try OracleTier.reference(try #require(try OracleCorpusTests.listing.get().references.first { $0.name == scene }), pages: try OracleCorpusTests.pages.get()) == a)
            // The two differ on pixels of partial alpha and nowhere else.
            let (linear, display, straight) = (a.bytes, b.bytes, layout.bytes)
            var count = 0
            var elsewhere = 0
            var offset = 0
            while offset < linear.count {
                if linear[offset] != display[offset] || linear[offset + 1] != display[offset + 1] || linear[offset + 2] != display[offset + 2] || linear[offset + 3] != display[offset + 3] {
                    count += 1
                    elsewhere += straight[offset + 3] == 0 || straight[offset + 3] == 255 ? 1 : 0
                }
                offset += 4
            }
            #expect(elsewhere == 0, "\(scene): \(elsewhere) pixels differ that are clear or opaque")
            differing[scene] = count
        }
        // The tiles have no soft edge (alpha 0 or 255 on every texel), so they cannot tell the two rules apart;
        // the buildings can only through their edges, which FLIP reads over black under either.
        #expect(differing[Self.tiles] == 0)
        #expect((differing[Self.glow] ?? 0) > 1000 && (differing[Self.buildings] ?? 0) > (differing[Self.glow] ?? 0))
    }

    // MARK: the measurement, its report and its sheet

    @Test func `E-COL-5 the thresholds are met at their boundary and not past it`() throws {
        #expect(OracleComparison.threshold == FLIPThreshold(mean: 0.02, percentile99: 0.15))
        #expect(OracleComparison.pixelsPerDegree == FLIP.referencePixelsPerDegree)
        func measurement(_ mean: Double, _ percentile99: Double) -> OracleMeasurement {
            OracleMeasurement(scene: "s", option: .displayValues, mean: mean, percentile99: percentile99, histogram: [0, 0, 0, 0, 0])
        }
        #expect(measurement(0.02, 0.15).meets && measurement(0, 0).meets)
        #expect(!measurement(0.02.nextUp, 0.15).meets && !measurement(0.02, 0.15.nextUp).meets)
        #expect(!measurement(1, 0).meets && !measurement(0, 1).meets && !measurement(.nan, 0).meets && !measurement(0, .nan).meets)

        // Identical images measure nothing, in every pixel.
        let image = try GoldenTests.noise(6, 5, seed: 49)
        let same = try OracleComparison.measure(scene: "same", option: .linearLight, rendered: image, reference: image)
        #expect(same.measurement == OracleMeasurement(scene: "same", option: .linearLight, mean: 0, percentile99: 0, histogram: [30, 0, 0, 0, 0]))
        let black = try PixelImage(width: 6, height: 5, filledWith: .black)
        #expect(same.measurement.meets && same.map == black)
        // The measurement is FLIP's at the paper's viewing condition, and the histogram counts a pixel by its
        // largest channel difference, alpha included, at the bounds 0, 2, 8 and 24.
        let other = try GoldenTests.noise(6, 5, seed: 50)
        let different = try OracleComparison.measure(scene: "d", option: .displayValues, rendered: image, reference: other)
        let flip = try FLIP.compare(image, other)
        #expect(different.measurement.mean == flip.mean && different.measurement.percentile99 == flip.percentile99 && different.map == flip.mapImage)
        #expect(!different.measurement.meets && different.measurement.histogram.reduce(0, +) == 30)
        let steps = [0, 1, 2, 3, 8, 9, 24, 25, 255]
        let zero = try PixelImage(width: 9, height: 4, filledWith: .clear)
        let stepped = try TextureFixtures.image(width: 9, height: 4) { x, y in
            let step = UInt8(steps[x])
            return [RGBA8(step, 0, 0, 0), RGBA8(0, step, 0, 0), RGBA8(0, 0, step, 0), RGBA8(0, 0, 0, step)][y]
        }
        #expect(OracleComparison.histogram(stepped, zero) == [4, 8, 8, 8, 8] && OracleComparison.histogram(zero, stepped) == [4, 8, 8, 8, 8])
        #expect(OracleComparison.histogramBounds == [0, 2, 8, 24] && OracleComparison.histogramKeys.count == 5)
    }

    @Test func `E-COL-5 a measurement and a sheet refuse images they cannot compare`() throws {
        let small = try PixelImage(width: 2, height: 2, filledWith: .red), wide = try PixelImage(width: 3, height: 2, filledWith: .red)
        let mismatch = GoldenError.sizeMismatch(actualWidth: 3, actualHeight: 2, expectedWidth: 2, expectedHeight: 2)
        #expect(throws: mismatch) { try OracleComparison.measure(scene: "s", option: .linearLight, rendered: wide, reference: small) }
        let good = OracleComparison.Row(option: .linearLight, reference: small, rendered: small, map: small)
        for bad in [
            OracleComparison.Row(option: .displayValues, reference: wide, rendered: small, map: small),
            OracleComparison.Row(option: .displayValues, reference: small, rendered: wide, map: small),
            OracleComparison.Row(option: .displayValues, reference: small, rendered: small, map: wide),
        ] {
            #expect(throws: mismatch) { try OracleComparison.sheet([good, bad], over: .dark) }
        }
        // No row is no picture.
        #expect(throws: EngineError.malformedAssetHeader(width: 0, height: 0, byteCount: 0)) { try OracleComparison.sheet([], over: .dark) }
    }

    @Test func `E-COL-5 the report of one fixed measurement is these bytes`() {
        let scene = OracleComparison.Scene(
            name: "scene", width: 3, height: 2, reference: OracleComparison.Stored(file: "Tests/x.png", sha256: "ab", approved: false),
            answers: [OracleMeasurement(scene: "scene", option: .displayValues, mean: 0.015625, percentile99: 0.125, histogram: [5, 4, 3, 2, 1])])
        let expected = """
            {
              "id": "E-COL-5",
              "kit": "1.2.3 abc",
              "pixelsPerDegree": \(FLIP.referencePixelsPerDegree),
              "scenes": [
                {
                  "answers": [
                    {
                      "answer": "B",
                      "histogram": {"exact": 5, "over24": 1, "within2": 4, "within24": 2, "within8": 3},
                      "mean": 0.015625,
                      "meets": true,
                      "percentile99": 0.125,
                      "space": "display values"
                    }
                  ],
                  "height": 2,
                  "name": "scene",
                  "reference": {"approved": false, "file": "Tests/x.png", "sha256": "ab"},
                  "width": 3
                }
              ],
              "thresholds": {"mean": 0.02, "percentile99": 0.15}
            }

            """
        #expect(String(decoding: OracleComparison.report(kit: "1.2.3 abc", scenes: [scene]), as: UTF8.self) == expected)
        #expect(abs(FLIP.referencePixelsPerDegree - 67.0206) < 1e-3)
        // An approved reference, an answer that does not meet the thresholds and the other option are said so.
        var other = scene
        other.reference.approved = true
        other.answers = [OracleMeasurement(scene: "scene", option: .linearLight, mean: 0.5, percentile99: 0.125, histogram: [0, 0, 0, 0, 15])]
        let text = String(decoding: OracleComparison.report(kit: "k", scenes: [scene, other]), as: UTF8.self)
        #expect(text.contains("\"reference\": {\"approved\": true,") && text.contains("\"meets\": false") && text.contains("\"space\": \"linear light\""))
        #expect(text.contains("\"answer\": \"A\"") && text.components(separatedBy: "\"name\": \"scene\"").count == 3)
        #expect(String(decoding: OracleComparison.report(kit: "k", scenes: []), as: UTF8.self).contains("\"scenes\": []"))
    }

    @Test func `E-COL-5 a sheet is one row per answer and opaque`() throws {
        // Two pixels: one opaque, one half-covering white in each option's own premultiplied form.
        func pair(_ option: Option, _ first: RGBA8) throws -> PixelImage {
            try TextureFixtures.image(width: 2, height: 1) { x, _ in x == 0 ? first : option.premultiplied(RGBA8(255, 255, 255, 128)) }
        }
        let map = try TextureFixtures.image(width: 2, height: 1) { x, _ in x == 0 ? .black : RGBA8(9, 9, 9) }
        let rows = try Option.allCases.map { OracleComparison.Row(option: $0, reference: try pair($0, .red), rendered: try pair($0, .green), map: map) }
        for background in ReviewBackground.declared {
            let sheet = try OracleComparison.sheet(rows, over: background)
            #expect(sheet.width == 6 && sheet.height == 2 && sheet.isOpaque)
            for (y, option) in Option.allCases.enumerated() {
                let half = option.composited(option.premultiplied(RGBA8(255, 255, 255, 128)), over: background.color)
                // Reference, render, map: each row by its own option's rule.
                #expect((0..<6).map { sheet[$0, y] } == [.red, half, .green, half, .black, RGBA8(9, 9, 9)], "\(option) \(background.label)")
            }
        }
        // On the dark background the two rows show the half-covering white as two greys: each option's own.
        let dark = try OracleComparison.sheet(rows, over: .dark)
        #expect(dark[1, 0] != dark[1, 1])
        // One row is a sheet of one row.
        #expect(try OracleComparison.sheet([rows[1]], over: .light).height == 1)
    }
}
#endif
