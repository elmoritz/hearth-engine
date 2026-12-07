#if os(macOS)
import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// E-SORT-3's named cases on a real device: each test projection's frame holds the four cases side by side, every
/// box a page of the corpus's box art on its grid point, keyed against the order the boxes need. The expected
/// image is laid out pixel by pixel in the brute force's order (`BoxOracle`), with nothing of the engine's
/// projection or sort: test rule 4. No reference is stored.
@Suite struct BoxSortGPUTests {
    typealias Box = BoxOracle.Box

    /// The named cases in whole tiles, each at the origin of its own place: the 1x3 wall with a hut in front
    /// and one behind its far end (research section 4), the 2x2 with a hut on both diagonals, the tall tower
    /// beside the wide shed, and the bridge over the road.
    static let cases: [(name: String, boxes: [Box])] = [
        ("wall", [Box.tiles(1, 0, 0, size: (1, 3), height: 2), Box.tiles(2, 0, 0, size: (1, 1), height: 1), Box.tiles(0, 2, 0, size: (1, 1), height: 1)]),
        ("square", [
            Box.tiles(1, 1, 0, size: (2, 2), height: 1), Box.tiles(0, 0, 0, size: (1, 1), height: 1), Box.tiles(3, 3, 0, size: (1, 1), height: 1),
            Box.tiles(3, 0, 0, size: (1, 1), height: 1), Box.tiles(0, 3, 0, size: (1, 1), height: 1),
        ]),
        ("tower", [Box.tiles(1, 0, 0, size: (1, 3), height: 1), Box.tiles(2, 0, 0, size: (1, 1), height: 3)]),
        ("bridge", [Box.tiles(0, 2, 0, size: (5, 1), height: 0), Box.tiles(2, 0, 1, size: (1, 5), height: 1)]),
    ]

    /// Where case `number` is moved to: across the screen, seven tiles apart, so no two cases meet.
    static func offset(_ number: Int, _ projection: CorpusProjection) -> (i: Int, j: Int) {
        projection == .orthogonal ? (7 * number, 0) : (7 * number, -7 * number)
    }

    /// Every box of the frame, case after case.
    static func boxes(_ projection: CorpusProjection) -> [Box] {
        cases.enumerated().flatMap { number, entry in
            let (i, j) = offset(number, projection)
            return entry.boxes.map { box in
                Box(min: [box.min[0] + i * 100, box.min[1] + j * 100, box.min[2]], max: [box.max[0] + i * 100, box.max[1] + j * 100, box.max[2]])
            }
        }
    }

    /// The colour of a box's top: no two alike.
    static func hue(_ number: Int) -> RGBA8 {
        RGBA8(UInt8(60 + 14 * number), UInt8(220 - 13 * number), UInt8(90 + 11 * (number % 7)))
    }

    static let ground = RGBA8(20, 24, 40)

    /// The image of each box, from the corpus's integer vectors.
    static func art(_ boxes: [Box], _ projection: CorpusProjection) throws -> [CorpusBox] {
        try boxes.enumerated().map { number, box in
            try SyntheticCorpus.box(
                footprint: ((box.max[0] - box.min[0]) / 100, (box.max[1] - box.min[1]) / 100), height: (box.max[2] - box.min[2]) / 100,
                projection: projection, paint: .shaded(hue(number)))
        }
    }

    /// The target and where grid (0, 0, 0) lies in it: the bounds of every box's corners and a margin of 8.
    static func layout(_ boxes: [Box], _ projection: BoxOracle.Projection) -> (target: RenderTarget, origin: (x: Int, y: Int)) {
        let corners = boxes.flatMap { $0.corners(projection) }.map { (x: $0.x / 100, y: $0.y / 100) }
        let (minX, maxX) = (corners.map(\.x).min()!, corners.map(\.x).max()!)
        let (minY, maxY) = (corners.map(\.y).min()!, corners.map(\.y).max()!)
        return (RenderTarget(width: maxX - minX + 16, height: maxY - minY + 16), (8 - minX, 8 - minY))
    }

    /// The order the brute force needs, the smallest key first among the boxes whose rear neighbours are drawn.
    static func oracleOrder(_ judgement: BoxOracle.Judgement, keys: [Int]) -> [Int] {
        let count = judgement.boxes.count
        var before = Array(repeating: Set<Int>(), count: count)
        for a in 0..<count {
            for b in (a + 1)..<count {
                if judgement.verdicts[a][b] == .firstInFront { before[a].insert(b) }
                if judgement.verdicts[a][b] == .secondInFront { before[b].insert(a) }
            }
        }
        var drawn = [Int]()
        while drawn.count < count {
            let free = (0..<count).filter { !drawn.contains($0) && before[$0].isSubset(of: drawn) }
            drawn.append(free.min { keys[$0] < keys[$1] }!)
        }
        return drawn
    }

    /// The frame of `projection` and its expected image: the boxes keyed in the reverse of the brute force's
    /// order (a key that alone draws every overlapping pair the wrong way round), and the composite laid in the
    /// brute force's order with those keys as the tie-break.
    static func scene(_ projection: CorpusProjection) throws -> (frame: FrameDescription, target: RenderTarget, textures: [TextureID: PixelImage], expected: PixelImage, keyOrder: [Int], oracleOrder: [Int]) {
        let boxes = boxes(projection)
        let oracle = BoxOracle.Projection(projection)
        let judgement = BoxOracle.Judgement(boxes, oracle)
        #expect(judgement.cycles.isEmpty, "\(projection)")
        let first = oracleOrder(judgement, keys: Array(boxes.indices))
        // The key's rank of a box is its place in the brute force's order counted from the end.
        var keys = [Int](repeating: 0, count: boxes.count)
        for (place, index) in first.enumerated() { keys[index] = boxes.count - place }
        let order = oracleOrder(judgement, keys: keys)
        let art = try art(boxes, projection)
        let (target, origin) = layout(boxes, oracle)
        let grid = try oracle.engine(origin: WorldPoint(x: Double(origin.x), y: Double(origin.y)))
        var textures = [TextureID: PixelImage]()
        var sprites = [Sprite]()
        for (number, box) in boxes.enumerated() {
            let name = TextureID("sort/\(projection.rawValue)/\(number)")
            textures[name] = art[number].image
            sprites.append(Sprite(
                rect: PixelRect(x: Float(-art[number].anchorX), y: Float(-art[number].anchorY), width: Float(art[number].image.width), height: Float(art[number].image.height)),
                layers: [SpriteLayer(fill: .texture(name))], order: SpriteOrder(depth: Float(keys[number]), id: number), grid: box.grid,
                box: box.sortBox))
        }
        var expected = try PixelImage(width: target.width, height: target.height, filledWith: ground)
        for index in order {
            let corner = oracle.screen(boxes[index].min[0], boxes[index].min[1], boxes[index].min[2])
            let (x, y) = (origin.x + corner.x / 100 - art[index].anchorX, origin.y + corner.y / 100 - art[index].anchorY)
            for row in 0..<art[index].image.height {
                for column in 0..<art[index].image.width {
                    if let pixel = art[index].image[column, row], pixel != .clear { expected.set(x: x + column, y: y + row, to: pixel) }
                }
            }
        }
        let keyOrder = boxes.indices.sorted { keys[$0] < keys[$1] }
        return (FrameDescription(clearColor: ground, sprites: sprites, projection: grid), target, textures, expected, keyOrder, order)
    }

    static func renderer(_ restrictions: GPURestrictions, _ textures: [TextureID: PixelImage]) async throws -> OffscreenRenderer {
        let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
        for (id, image) in textures { try renderer.setTexture(id, image: image) }
        return renderer
    }

    @Test(.requiresGPU) func `E-SORT-3 the named cases render as the composite computed in the test`() async throws {
        for projection in CorpusProjection.allCases {
            let scene = try Self.scene(projection)
            for layout in bothPassLayouts {
                let renderer = try await Self.renderer(layout.restrictions, scene.textures)
                let plan = try renderer.plan(scene.frame, target: scene.target)
                #expect(plan.sprites.map(\.sprite) == scene.oracleOrder, "\(projection)")
                let image = try renderer.render(scene.frame, target: scene.target)
                let differing = (0..<image.height).reduce(0) { sum, y in
                    sum + (0..<image.width).filter { image[$0, y] != scene.expected[$0, y] }.count
                }
                #expect(image == scene.expected, "\(projection) \(layout.passes) passes: \(differing) pixels differ")
                #expect(renderer.counters.renderPasses == layout.passes)
            }
        }
    }

    @Test(.requiresGPU) func `E-SORT-3 control with the box sort off the named cases do not match`() async throws {
        var options = RenderOptions()
        options.controls.boxSort = false
        for projection in CorpusProjection.allCases {
            let scene = try Self.scene(projection)
            for layout in bothPassLayouts {
                let renderer = try await Self.renderer(layout.restrictions, scene.textures)
                #expect(try renderer.plan(scene.frame, target: scene.target, options: options).sprites.map(\.sprite) == scene.keyOrder)
                let image = try renderer.render(scene.frame, target: scene.target, options: options)
                let outcome = try GoldenCheck.control(image, against: scene.expected, tier: .nearExact(.exact), breaking: "the box sort off: the keys alone")
                #expect(outcome.passed, "\(projection) \(layout.passes) passes: \(outcome.summary)")
                #expect(renderer.counters.renderPasses == layout.passes)
            }
        }
    }

    @Test func `E-SORT-3 control the key alone inverts a pair of the named cases on every projection`() throws {
        var inverted = Set<String>()
        for projection in CorpusProjection.allCases {
            let boxes = Self.boxes(projection)
            let judgement = BoxOracle.Judgement(boxes, BoxOracle.Projection(projection))
            let scene = try Self.scene(projection)
            var place = [Int](repeating: 0, count: boxes.count)
            for (position, index) in scene.keyOrder.enumerated() { place[index] = position }
            var wrong = 0
            var start = 0
            for entry in Self.cases {
                for a in start..<(start + entry.boxes.count) {
                    for b in (a + 1)..<(start + entry.boxes.count) {
                        let verdict = judgement.verdicts[a][b]
                        if (verdict == .firstInFront && place[a] < place[b]) || (verdict == .secondInFront && place[b] < place[a]) {
                            wrong += 1
                            inverted.insert(entry.name)
                        }
                    }
                }
                start += entry.boxes.count
            }
            #expect(wrong > 0, "\(projection)")
        }
        // Every case has a pair the key alone draws the wrong way round on some projection.
        #expect(inverted == ["wall", "square", "tower", "bridge"])
    }
}
#endif
