import Foundation
import HearthEngine

/// A named scene: the textures it needs and its frame as a function of an injected time.
///
/// One catalogue of these feeds the tests today and the viewer, the Previews and the benchmark app later (D19).
public struct HarnessScene: Sendable {
    /// The most state changes a frame of a scene may cost (E-BATCH-2): draw calls with the final stage, texture
    /// binds and pipeline binds, as `GPUCounters` reports them. A scene that needs more says so here, in a diff.
    public struct Budget: Sendable, Hashable {
        public var draws: Int
        public var textureBinds: Int
        public var pipelineBinds: Int

        public init(draws: Int, textureBinds: Int, pipelineBinds: Int) {
            self.draws = draws
            self.textureBinds = textureBinds
            self.pipelineBinds = pipelineBinds
        }

        /// Whether a frame that cost `counters` is within the budget.
        public func holds(_ counters: GPUCounters) -> Bool {
            counters.draws <= draws && counters.textureBinds <= textureBinds && counters.pipelineBinds <= pipelineBinds
        }
    }

    public let name: String
    public let target: RenderTarget
    public let textures: [CorpusEntry]
    public let budget: Budget
    public let frame: @Sendable (EngineTime) -> FrameDescription

    public init(
        name: String, target: RenderTarget, textures: [CorpusEntry], budget: Budget,
        frame: @escaping @Sendable (EngineTime) -> FrameDescription
    ) {
        self.name = name
        self.target = target
        self.textures = textures
        self.budget = budget
        self.frame = frame
    }

    /// Registers the scene's textures with `renderer`. Once per renderer is enough.
    public func load(into renderer: OffscreenRenderer) throws(EngineError) {
        for entry in textures {
            try renderer.setTexture(entry.textureID, image: entry.image)
        }
    }

    public func render(at time: EngineTime, with renderer: OffscreenRenderer) throws(EngineError) -> PixelImage {
        try renderer.render(frame(time), target: target)
    }

    /// Every scene, registered once.
    public static func catalogue() throws(EngineError) -> [HarnessScene] {
        [try postcard(), bars, try overlay(), try parts()]
    }

    /// The spin of `parts`: one turn in nine seconds.
    public static let partsSpin = PartMotion.spin(degreesPerSecond: 40)
    /// The sway of `parts`: ten degrees either way, every three seconds, starting at rest.
    public static let partsSway = PartMotion.sway(amplitudeDegrees: 10, period: 3, phase: 0)
    /// The flipbook of `parts`: the eight cells of its sheet, once a second.
    public static let partsFlipbook = PartMotion.frames(count: 8, period: 1)

    /// What moves: a blade that spins about its centre, one that sways about a point near its foot, a flipbook
    /// of the 8-cell numbered sheet, and the same flipbook mirrored in place. Every pose is `PartMotion` at the
    /// injected time; the blades never reach the flipbooks' corner.
    public static func parts() throws(EngineError) -> HarnessScene {
        let blade = try TextureFixtures.premultiplied(try TextureFixtures.square(size: 32, margin: 6, color: RGBA8(220, 180, 60)))
        let textures = [
            CorpusEntry(name: "parts/blade", image: blade),
            CorpusEntry(name: "parts/sheet", image: try SyntheticCorpus.numberedSheet(columns: 8, rows: 1, cellWidth: 16, cellHeight: 16)),
        ]
        let budget = Budget(draws: 2, textureBinds: 2, pipelineBinds: 2)
        return HarnessScene(name: "parts", target: RenderTarget(width: 128, height: 64), textures: textures, budget: budget) { time in
            let cell = SpriteLayer(fill: .texture("parts/sheet"), pose: partsFlipbook.pose(at: time, pivot: CanvasPoint(x: 0, y: 0)))
            return FrameDescription(clearColor: RGBA8(24, 32, 56), sprites: [
                Sprite(
                    rect: PixelRect(x: 8, y: 16, width: 32, height: 32),
                    layers: [SpriteLayer(fill: .texture("parts/blade"), pose: partsSpin.pose(at: time, pivot: CanvasPoint(x: 16, y: 16)))]),
                Sprite(
                    rect: PixelRect(x: 52, y: 16, width: 32, height: 32),
                    layers: [SpriteLayer(fill: .texture("parts/blade"), pose: partsSway.pose(at: time, pivot: CanvasPoint(x: 16, y: 28)))]),
                Sprite(rect: PixelRect(x: 96, y: 8, width: 16, height: 16), layers: [cell]),
                Sprite(rect: PixelRect(x: 96, y: 36, width: 16, height: 16), layers: [cell], mirrorAxis: 8),
            ])
        }
    }

    /// What is blended: the swatch chart as the ground truth of colour, then an alpha ramp, a soft-edged sprite
    /// at half a pixel and magnified, a half-transparent bar that moves with time, a light (alpha 0, added) and
    /// three sprites (layers with a slot and a glow, a silhouette, a tinted, faded and desaturated one), all over
    /// mid-grey. The postcard stays opaque, so a test can still add an opaque quad to it.
    public static func overlay() throws(EngineError) -> HarnessScene {
        let ramp = try TextureFixtures.premultiplied(try SyntheticCorpus.alphaRamp(width: 256, height: 8))
        let sprite = try TextureFixtures.premultiplied(try TextureFixtures.square(size: 16, margin: 3, color: .red))
        let textures = [
            CorpusEntry(name: "overlay/chart", image: try SyntheticCorpus.swatchChart()),
            CorpusEntry(name: "overlay/ramp", image: ramp),
            CorpusEntry(name: "overlay/sprite", image: sprite),
        ]
        // The opaque chart, everything blended in one draw, the final stage.
        let budget = Budget(draws: 3, textureBinds: 3, pipelineBinds: 3)
        return HarnessScene(name: "overlay", target: RenderTarget(width: 256, height: 96), textures: textures, budget: budget) { time in
            let slide = Float(time.phase(period: 4) * 256)
            return FrameDescription(clearColor: RGBA8(128, 128, 128), quads: [
                Quad(x: 0, y: 0, width: 64, height: 68, texture: "overlay/chart"),
                Quad(x: 0, y: 76, width: 256, height: 8, texture: "overlay/ramp", blend: .premultipliedOver),
                Quad(x: 80.5, y: 8.5, width: 27.2, height: 27.2, texture: "overlay/sprite", blend: .premultipliedOver),
                Quad(x: 120, y: 8, width: 16, height: 16, texture: "overlay/sprite", blend: .premultipliedOver),
                Quad(
                    x: slide - 8, y: 40, width: 16, height: 48, color: RGBA8(255, 255, 255, 128).premultiplied(),
                    blend: .premultipliedOver),
                Quad(x: 160, y: 8, width: 32, height: 32, color: RGBA8(96, 80, 0, 0), blend: .premultipliedOver),
            ], sprites: [
                // A layered sprite: a trim inserted between the base and a glow whose intensity follows the time.
                Sprite(
                    rect: PixelRect(x: 208, y: 8, width: 16, height: 16),
                    stack: [
                        .layer(SpriteLayer(fill: .texture("overlay/sprite"))), .slot("trim"),
                        .layer(SpriteLayer(fill: .color(RGBA8(96, 80, 0)), kind: .glow, intensity: Float(time.phase(period: 4)))),
                    ],
                    inserts: [
                        Sprite.Insert(slot: "trim", layer: SpriteLayer(fill: .color(RGBA8(255, 255, 255, 128).premultiplied())))
                    ]),
                // The same sprite as a silhouette, and tinted and half faded.
                Sprite(
                    rect: PixelRect(x: 232, y: 8, width: 16, height: 16),
                    layers: [SpriteLayer(fill: .texture("overlay/sprite"))], mode: .silhouette(RGBA8(24, 32, 56))),
                Sprite(
                    rect: PixelRect(x: 232, y: 24, width: 16, height: 16),
                    layers: [SpriteLayer(fill: .texture("overlay/sprite"))], tint: RGBA8(200, 100, 50), alpha: 0.5,
                    mode: .desaturated(amount: 1, dim: 0)),
            ])
        }
    }

    /// The smoke-test scene: every part of the synthetic corpus plus three quads driven by time. It grows with
    /// each subsystem the engine gains.
    public static func postcard() throws(EngineError) -> HarnessScene {
        let corpus = try SyntheticCorpus.generate()
        // 21 pages, more than one bound set holds: two draws and the final stage (E-BATCH-1 allows 8).
        let budget = Budget(draws: 3, textureBinds: 21, pipelineBinds: 2)
        return HarnessScene(name: "postcard", target: RenderTarget(width: 256, height: 160), textures: corpus, budget: budget) { time in
            var quads = [
                Quad(x: 0, y: 0, width: 64, height: 64, texture: "ramp/colour"),
                Quad(x: 64, y: 0, width: 48, height: 32, texture: "neighbours/saturated"),
                Quad(x: 112, y: 0, width: 128, height: 64, texture: "sheet/numbered"),
                Quad(x: 0, y: 64, width: 256, height: 8, texture: "ramp/alpha"),
                Quad(x: 64, y: 36, width: 8, height: 8, texture: "flat/white"),
                Quad(x: 76, y: 36, width: 8, height: 8, texture: "flat/black"),
                Quad(x: 88, y: 36, width: 8, height: 8, texture: "flat/red-half"),
            ]
            for row in 0..<3 {
                for column in 0..<3 {
                    let number = row * 3 + column
                    quads.append(
                        Quad(
                            x: Float(72 + (column - row) * 24), y: Float(76 + (column + row) * 14), width: 48,
                            height: 28, texture: TextureID(SyntheticCorpus.tileName(number, .diamond48x28))))
                }
            }
            for index in 0..<3 {
                quads.append(
                    Quad(
                        x: Float(index * 32), y: 128, width: 32, height: 32,
                        texture: TextureID(SyntheticCorpus.tileName(index, .orthogonal))))
            }
            for index in 0..<2 {
                quads.append(
                    Quad(
                        x: 184, y: Float(84 + index * 36), width: 64, height: 32,
                        texture: TextureID(SyntheticCorpus.tileName(index, .diamond2to1))))
            }
            // Three animated values, each a function of the injected time and nothing else.
            let sweep = Float(time.phase(period: 8) * 256)
            quads.append(Quad(x: sweep - 8, y: 72, width: 16, height: 4, color: RGBA8(255, 220, 60)))
            let angle = time.phase(period: 4) * 2 * Double.pi
            quads.append(
                Quad(
                    x: Float(160 + 14 * cos(angle)), y: Float(100 + 14 * sin(angle)), width: 6, height: 6,
                    color: .white))
            quads.append(
                Quad(x: 244, y: 148, width: 8, height: 8, color: time.phase(period: 2) < 0.5 ? .red : .green))
            return FrameDescription(clearColor: RGBA8(24, 32, 56), quads: quads)
        }
    }

    /// Solid colours only: four bars and one that slides across them once every two seconds.
    public static let bars = HarnessScene(
        name: "bars", target: RenderTarget(width: 64, height: 32), textures: [],
        budget: Budget(draws: 2, textureBinds: 0, pipelineBinds: 2)
    ) { time in
        var quads = [Quad]()
        for (index, color) in [RGBA8.red, .green, .blue, .white].enumerated() {
            quads.append(Quad(x: Float(index * 16), y: 0, width: 16, height: 32, color: color))
        }
        quads.append(Quad(x: Float(time.phase(period: 2) * 64), y: 12, width: 4, height: 8, color: .black))
        return FrameDescription(clearColor: .black, quads: quads)
    }
}
