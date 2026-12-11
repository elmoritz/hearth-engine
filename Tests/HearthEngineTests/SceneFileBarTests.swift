import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-SER-7: a frame's bars in a scene file (version 11, D16). A bar is written whole: its anchor in the world
/// or on the grid, its rectangle, its fraction and its two colours, as they were given.
@Suite struct SceneFileBarTests {
    typealias Files = SceneFileTests

    static let target = BarGPUTests.target
    static let path = "views[0].frame.bars[0]"
    static let rectText = "{\"height\": 4, \"width\": 3, \"x\": 1, \"y\": 2}"
    static let worldText = "{\"world\": [1.5, -2]}"
    static let gridText = "{\"grid\": {\"h\": 1, \"i\": 2, \"j\": 3}}"

    static func bar(anchor: String = worldText, fill: String = "[5, 6, 7, 8]", fraction: String = "0.5", rect: String = rectText, track: String = "[9, 10, 11, 12]") -> String {
        "{\"anchor\": \(anchor), \"fill\": \(fill), \"fraction\": \(fraction), \"rect\": \(rect), \"track\": \(track)}"
    }

    static func failure(_ bars: String) -> EngineError? {
        Files.failure(Files.current(bars: bars))
    }

    static let world = Bar(
        anchor: .world(WorldPoint(x: 1.5, y: -2)), rect: PixelRect(x: 1, y: 2, width: 3, height: 4), fraction: 0.5, fill: RGBA8(5, 6, 7, 8),
        track: RGBA8(9, 10, 11, 12))
    static let grid = Bar(
        anchor: .grid(GridPoint(i: 2, j: 3, h: 1)), rect: PixelRect(x: 1, y: 2, width: 3, height: 4), fraction: 0.5, fill: RGBA8(5, 6, 7, 8),
        track: RGBA8(9, 10, 11, 12))

    static func scene(_ bars: [Bar], projection: GridProjection? = nil) -> SceneFile {
        SceneFile(view: SceneView(name: "v", target: RenderTarget(width: 2, height: 2), frame: FrameDescription(clearColor: .clear, bars: bars, projection: projection)))
    }

    /// Every number of the bars of a scene, as bits.
    static func bits(_ scene: SceneFile) -> [UInt64] {
        var bits = [UInt64]()
        for bar in scene.views.flatMap(\.frame.bars) {
            bits += [bar.rect.x, bar.rect.y, bar.rect.width, bar.rect.height, bar.fraction].map { UInt64($0.bitPattern) }
            bar.eachAnchorValue { _, value in bits.append(value.bitPattern) }
        }
        return bits
    }

    /// E-SER-7's frame: E-SHAPE-1's sprite with its bar on the grid under a camera at zoom 2, and E-SHAPE-2's
    /// rows as bars anchored in the world.
    static func barred() throws -> FrameDescription {
        var frame = try BarGPUTests.standing(camera: try BarGPUTests.zooms().two, fraction: 0.45)
        frame.bars += BarGPUTests.rows.map(BarGPUTests.bar)
        return frame
    }

    static func replayed(_ frame: FrameDescription) throws -> FrameDescription {
        let scene = SceneFile(view: SceneView(name: "main", target: target, frame: frame))
        return try #require(try Files.decode(try Files.encode(scene)).view(named: "main")).frame
    }

    // MARK: Round trips

    @Test func `E-SER-7 a bar on a world anchor and one on a grid anchor round-trip`() throws {
        let scene = Self.scene([Self.world, Self.grid], projection: try CorpusProjection.orthogonal.grid())
        let bytes = try Files.encode(scene)
        let text = String(decoding: bytes, as: UTF8.self)
        // As the Decision spells them.
        #expect(text.contains("\"anchor\": {\n              \"world\": [1.5, -2]\n            },"))
        #expect(text.contains("\"anchor\": {\n              \"grid\": {\"h\": 1, \"i\": 2, \"j\": 3}\n            },"))
        #expect(Files.occurrences(of: "\"fraction\": 0.5", in: text) == 2 && Files.occurrences(of: "\"track\": [9, 10, 11, 12]", in: text) == 2)
        #expect(Files.occurrences(of: "\"fill\": [5, 6, 7, 8]", in: text) == 2)
        let decoded = try Files.decode(bytes)
        #expect(decoded == scene && decoded.views[0].frame.bars == [Self.world, Self.grid])
        #expect(try Files.encode(decoded) == bytes)
        // The same bars written compactly are the same bars.
        let hand = try Files.decode(Files.current(bars: "\(Self.bar()), \(Self.bar(anchor: Self.gridText))"))
        #expect(hand.views[0].frame.bars == [Self.world, Self.grid])
        // A bar without a track is written with the clear one it has.
        let bare = Self.scene([Bar(anchor: .world(WorldPoint(x: 0, y: 0)), rect: PixelRect(x: 0, y: 0, width: 1, height: 1), fraction: 1, fill: .white)])
        #expect(String(decoding: try Files.encode(bare), as: UTF8.self).contains("\"track\": [0, 0, 0, 0]"))
        #expect(try Files.decode(try Files.encode(bare)) == bare)
    }

    @Test(.requiresGPU) func `E-SER-7 the decoded frame with bars renders the same pixels as the original`() async throws {
        let frame = try Self.barred()
        let decoded = try Self.replayed(frame)
        #expect(decoded == frame && decoded.bars.count == 11)
        for layout in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: layout.restrictions)
            let original = try renderer.render(frame, target: Self.target)
            let replayed = try renderer.render(decoded, target: Self.target)
            #expect(try matchesExactly(replayed, original), "in \(layout.passes)")
            #expect(replayed.sha256 == original.sha256 && renderer.counters.renderPasses == layout.passes)
            // The picture holds the bars: without them, and without the last of them alone, it is another.
            var bare = decoded
            bare.bars = []
            #expect(try !matchesExactly(try renderer.render(bare, target: Self.target), original), "in \(layout.passes)")
            bare = decoded
            bare.bars.removeFirst()
            #expect(try !matchesExactly(try renderer.render(bare, target: Self.target), original), "in \(layout.passes)")
        }
    }

    @Test(.requiresGPU) func `E-SER-7 control a file with one bar's fraction changed renders different pixels`() async throws {
        let renderer = try await HarnessGPU.makeRenderer()
        let frame = try Self.barred()
        let text = String(decoding: try Files.encode(SceneFile(view: SceneView(name: "main", target: Self.target, frame: frame))), as: UTF8.self)
        // The bar over the sprite is the one bar filled to 0.45.
        #expect(Files.occurrences(of: "\"fraction\": 0.45,", in: text) == 1)
        // Broken: that bar filled to twice as much.
        let edited = text.replacingOccurrences(of: "\"fraction\": 0.45,", with: "\"fraction\": 0.9,")
        let broken = try #require(try Files.decode(edited).view(named: "main")).frame
        #expect(broken.bars[0].fraction == 0.9 && Array(broken.bars.dropFirst()) == Array(frame.bars.dropFirst()))
        let original = try renderer.render(frame, target: Self.target)
        let control = try GoldenCheck.control(
            try renderer.render(broken, target: Self.target), against: original, tier: .nearExact(.exact),
            breaking: "one bar is filled to another fraction than the file's")
        #expect(control.passed, "\(control.summary)")
        // The control differs from the happy case in that one number alone: the file as written replays exactly.
        let replayed = try #require(try Files.decode(text).view(named: "main")).frame
        #expect(try matchesExactly(try renderer.render(replayed, target: Self.target), original))
    }

    @Test func `E-SER-7 1000 seeded bars round-trip bit for bit`() throws {
        var random = SplitMix64(seed: 0x4845_0147)
        var world = 0, grid = 0
        for number in 0..<1000 {
            let bars = (0..<Int.random(in: 1...4, using: &random)).map { _ in Files.randomBar(&random) }
            for bar in bars {
                if case .world = bar.anchor { world += 1 } else { grid += 1 }
            }
            let scene = Self.scene(bars)
            let bytes = try Files.encode(scene)
            let decoded = try Files.decode(bytes)
            #expect(decoded == scene, "scene \(number)")
            // Bit for bit: a float and a double that are equal and another number would pass `==` for 0 and -0.
            #expect(Self.bits(decoded) == Self.bits(scene), "scene \(number)")
            #expect(try Files.encode(decoded) == bytes, "scene \(number)")
        }
        #expect(world > 800 && grid > 800, "\(world) world, \(grid) grid")
    }

    // MARK: Refusals on read

    @Test func `E-SER-7 a version-10 file with bars is refused at its path`() throws {
        let ten = Files.boxBase
        #expect(Files.failure(ten) == nil && ten.contains("\"version\": 10") && ten.contains("\"camera\": null, "))
        for list in ["[]", "[\(Self.bar())]"] {
            let barred = ten.replacingOccurrences(of: "\"camera\": null, ", with: "\"bars\": \(list), \"camera\": null, ")
            #expect(Files.failure(barred) == .invalidSceneFile(path: "views[0].frame.bars", reason: "unknown key"), "\(list)")
        }
        // And version 11 always says the list.
        let without = Files.current().replacingOccurrences(of: "\"bars\": [], ", with: "")
        #expect(without != Files.current() && Files.failure(without) == .invalidSceneFile(path: "views[0].frame.bars", reason: "missing"))
        #expect(Files.failure(Files.current().replacingOccurrences(of: "\"bars\": []", with: "\"bars\": {}")) == .invalidSceneFile(path: "views[0].frame.bars", reason: "expected an array"))
    }

    @Test func `E-SER-7 a bar with a missing unknown or malformed key is refused`() throws {
        let path = Self.path
        let whole = Self.bar()
        #expect(Self.failure(whole) == nil && Self.failure(Self.bar(anchor: Self.gridText)) == nil)
        // Each key, missing.
        let keys = [
            ("anchor", "\"anchor\": \(Self.worldText), "), ("fill", "\"fill\": [5, 6, 7, 8], "), ("fraction", "\"fraction\": 0.5, "),
            ("rect", "\"rect\": \(Self.rectText), "), ("track", ", \"track\": [9, 10, 11, 12]"),
        ]
        for (key, text) in keys {
            #expect(whole.contains(text) && Self.failure(whole.replacingOccurrences(of: text, with: "")) == .invalidSceneFile(path: "\(path).\(key)", reason: "missing"), "\(key)")
        }
        // An unknown key: a bar has no hit, no order and no texture.
        for extra in ["hit", "order", "texture"] {
            let more = whole.replacingOccurrences(of: "{\"anchor\"", with: "{\"\(extra)\": null, \"anchor\"")
            #expect(Self.failure(more) == .invalidSceneFile(path: "\(path).\(extra)", reason: "unknown key"), "\(extra)")
        }
        #expect(Self.failure("7") == .invalidSceneFile(path: path, reason: "expected an object"))
        #expect(Self.failure("\(whole), null") == .invalidSceneFile(path: "views[0].frame.bars[1]", reason: "expected an object"))
        // The anchor: exactly one of its two kinds.
        let one = "expected exactly one of \"world\" and \"grid\""
        #expect(Self.failure(Self.bar(anchor: "{}")) == .invalidSceneFile(path: "\(path).anchor", reason: one))
        #expect(Self.failure(Self.bar(anchor: "{\"world\": [1.5, -2], \"grid\": {\"h\": 1, \"i\": 2, \"j\": 3}}")) == .invalidSceneFile(path: "\(path).anchor", reason: one))
        #expect(Self.failure(Self.bar(anchor: "{\"view\": [1, 2]}")) == .invalidSceneFile(path: "\(path).anchor", reason: one))
        #expect(Self.failure(Self.bar(anchor: "{\"world\": [1.5, -2], \"view\": [1, 2]}")) == .invalidSceneFile(path: "\(path).anchor", reason: one))
        #expect(Self.failure(Self.bar(anchor: "{\"grid\": {\"h\": 1, \"i\": 2, \"j\": 3}, \"view\": [1, 2]}")) == .invalidSceneFile(path: "\(path).anchor", reason: one))
        #expect(Self.failure(Self.bar(anchor: "null")) == .invalidSceneFile(path: "\(path).anchor", reason: "expected an object"))
        #expect(Self.failure(Self.bar(anchor: "[1.5, -2]")) == .invalidSceneFile(path: "\(path).anchor", reason: "expected an object"))
        // A world anchor is x and y; a grid anchor a grid point.
        #expect(Self.failure(Self.bar(anchor: "{\"world\": [1.5]}")) == .invalidSceneFile(path: "\(path).anchor.world", reason: "expected x and y"))
        #expect(Self.failure(Self.bar(anchor: "{\"world\": [1.5, -2, 0]}")) == .invalidSceneFile(path: "\(path).anchor.world", reason: "expected x and y"))
        #expect(Self.failure(Self.bar(anchor: "{\"world\": []}")) == .invalidSceneFile(path: "\(path).anchor.world", reason: "expected x and y"))
        #expect(Self.failure(Self.bar(anchor: "{\"world\": {\"x\": 1.5, \"y\": -2}}")) == .invalidSceneFile(path: "\(path).anchor.world", reason: "expected an array"))
        #expect(Files.path(of: Self.failure(Self.bar(anchor: "{\"world\": [\"1.5\", -2]}"))) == "\(path).anchor.world[0]")
        #expect(Files.path(of: Self.failure(Self.bar(anchor: "{\"world\": [1.5, null]}"))) == "\(path).anchor.world[1]")
        #expect(Self.failure(Self.bar(anchor: "{\"grid\": {\"i\": 2, \"j\": 3}}")) == .invalidSceneFile(path: "\(path).anchor.grid.h", reason: "missing"))
        #expect(Self.failure(Self.bar(anchor: "{\"grid\": {\"h\": 1, \"i\": 2, \"j\": 3, \"k\": 4}}")) == .invalidSceneFile(path: "\(path).anchor.grid.k", reason: "unknown key"))
        #expect(Self.failure(Self.bar(anchor: "{\"grid\": [2, 3, 1]}")) == .invalidSceneFile(path: "\(path).anchor.grid", reason: "expected an object"))
        #expect(Files.path(of: Self.failure(Self.bar(anchor: "{\"grid\": {\"h\": 1, \"i\": true, \"j\": 3}}"))) == "\(path).anchor.grid.i")
        // The rest are held to their own spellings.
        #expect(Files.path(of: Self.failure(Self.bar(fraction: "\"0.5\""))) == "\(path).fraction")
        #expect(Files.path(of: Self.failure(Self.bar(fraction: "null"))) == "\(path).fraction")
        #expect(Files.path(of: Self.failure(Self.bar(fraction: "1e999"))) == "\(path).fraction")
        #expect(Self.failure(Self.bar(rect: "{\"height\": 4, \"width\": 3, \"x\": 1}")) == .invalidSceneFile(path: "\(path).rect.y", reason: "missing"))
        #expect(Files.path(of: Self.failure(Self.bar(rect: "[1, 2, 3, 4]"))) == "\(path).rect")
        #expect(Files.path(of: Self.failure(Self.bar(fill: "[5, 6, 7]"))) == "\(path).fill")
        #expect(Files.path(of: Self.failure(Self.bar(fill: "[5, 6, 7, 256]"))) == "\(path).fill[3]")
        #expect(Files.path(of: Self.failure(Self.bar(track: "null"))) == "\(path).track")
        #expect(Files.path(of: Self.failure(Self.bar(track: "[9, 10, 11, -1]"))) == "\(path).track[3]")
        // In the second bar, by its own place.
        #expect(Self.failure("\(whole), \(Self.bar(anchor: "{}"))") == .invalidSceneFile(path: "views[0].frame.bars[1].anchor", reason: one))
    }

    // MARK: Refusals on write

    @Test func `E-SER-7 a bar that is not finite is refused on encode by name`() throws {
        let reason = "not a finite number"
        func refused(_ change: (inout Bar) -> Void, of bar: Bar = Self.world) -> EngineError? {
            var changed = bar
            change(&changed)
            return Files.encodeFailure(Self.scene([Self.world, changed]))
        }
        let path = "views[0].frame.bars[1]"
        #expect(refused { _ in } == nil && refused({ _ in }, of: Self.grid) == nil)
        for bad in [Float.nan, .infinity, -.infinity] {
            #expect(refused { $0.rect.x = bad } == .invalidSceneFile(path: "\(path).rect.x", reason: reason))
            #expect(refused { $0.rect.y = bad } == .invalidSceneFile(path: "\(path).rect.y", reason: reason))
            #expect(refused { $0.rect.width = bad } == .invalidSceneFile(path: "\(path).rect.width", reason: reason))
            #expect(refused { $0.rect.height = bad } == .invalidSceneFile(path: "\(path).rect.height", reason: reason))
            #expect(refused { $0.fraction = bad } == .invalidSceneFile(path: "\(path).fraction", reason: reason))
        }
        for bad in [Double.nan, .infinity, -.infinity] {
            #expect(refused { $0.anchor = .world(WorldPoint(x: bad, y: 0)) } == .invalidSceneFile(path: "\(path).anchor.x", reason: reason))
            #expect(refused { $0.anchor = .world(WorldPoint(x: 0, y: bad)) } == .invalidSceneFile(path: "\(path).anchor.y", reason: reason))
            #expect(refused { $0.anchor = .grid(GridPoint(i: bad, j: 0, h: 0)) } == .invalidSceneFile(path: "\(path).anchor.i", reason: reason))
            #expect(refused { $0.anchor = .grid(GridPoint(i: 0, j: bad, h: 0)) } == .invalidSceneFile(path: "\(path).anchor.j", reason: reason))
            #expect(refused { $0.anchor = .grid(GridPoint(i: 0, j: 0, h: bad)) } == .invalidSceneFile(path: "\(path).anchor.h", reason: reason))
        }
        // The first value that is not finite is the one named: the rectangle, then the fraction, then the anchor.
        #expect(refused {
            $0.rect.height = .nan
            $0.fraction = .nan
            $0.anchor = .world(WorldPoint(x: .nan, y: .nan))
        } == .invalidSceneFile(path: "\(path).rect.height", reason: reason))
        #expect(refused {
            $0.fraction = .nan
            $0.anchor = .world(WorldPoint(x: .nan, y: .nan))
        } == .invalidSceneFile(path: "\(path).fraction", reason: reason))
        // The largest finite numbers are written.
        #expect(refused {
            $0.rect = PixelRect(x: .greatestFiniteMagnitude, y: -.greatestFiniteMagnitude, width: .leastNonzeroMagnitude, height: 0)
            $0.anchor = .world(WorldPoint(x: .greatestFiniteMagnitude, y: -.greatestFiniteMagnitude))
        } == nil)
        // In the second view, by its own place.
        var bad = Self.world
        bad.fraction = .nan
        let two = SceneFile(views: [
            SceneView(name: "a", target: Self.target, frame: FrameDescription(bars: [Self.world])),
            SceneView(name: "b", target: Self.target, frame: FrameDescription(bars: [bad])),
        ])
        #expect(Files.encodeFailure(two) == .invalidSceneFile(path: "views[1].frame.bars[0].fraction", reason: reason))
    }

    // MARK: Edges

    @Test func `E-SER-7 a fraction outside 0 to 1 and a bar without area are written as given`() throws {
        var bars = [Bar]()
        for fraction: Float in [-0.5, -0.0, 0, 1, 1.5, 1e30, -.greatestFiniteMagnitude] {
            var bar = Self.world
            bar.fraction = fraction
            bars.append(bar)
        }
        for (width, height): (Float, Float) in [(0, 4), (3, 0), (-3, 4), (3, -4), (0, 0), (-0.0, -0.0)] {
            var bar = Self.grid
            bar.rect = PixelRect(x: -7.25, y: 0.1, width: width, height: height)
            bars.append(bar)
        }
        let scene = Self.scene(bars)
        let bytes = try Files.encode(scene)
        let text = String(decoding: bytes, as: UTF8.self)
        #expect(text.contains("\"fraction\": -0.5,") && text.contains("\"fraction\": 1.5,") && text.contains("\"fraction\": -0,") && text.contains("\"width\": -3,"))
        let decoded = try Files.decode(bytes)
        // Nothing is clamped and nothing is dropped: the numbers come back as bits.
        #expect(decoded == scene && decoded.views[0].frame.bars.count == 13 && Self.bits(decoded) == Self.bits(scene))
        #expect(decoded.views[0].frame.bars.map(\.fraction)[..<7] == [-0.5, -0.0, 0, 1, 1.5, 1e30, -.greatestFiniteMagnitude])
        #expect(try Files.encode(decoded) == bytes)
        // A file may say them too.
        let hand = try Files.decode(Files.current(bars: Self.bar(fraction: "-2", rect: "{\"height\": -4, \"width\": 0, \"x\": 1, \"y\": 2}")))
        #expect(hand.views[0].frame.bars[0].fraction == -2 && hand.views[0].frame.bars[0].rect == PixelRect(x: 1, y: 2, width: 0, height: -4))
    }

    @Test func `E-SER-7 no bar one bar and a grid anchor in a frame without a projection`() throws {
        // No bar: the list is written empty.
        let none = Self.scene([])
        let plain = String(decoding: try Files.encode(none), as: UTF8.self)
        #expect(plain.contains("\"bars\": [],"))
        #expect(try Files.decode(plain) == none)
        // One bar.
        let one = Self.scene([Self.world])
        #expect(try Files.decode(try Files.encode(one)) == one)
        // A bar on the grid in a frame without a projection is a file like any other: what a frame may hold a
        // file holds, and the frame is refused where it always was, when it is planned.
        let adrift = Self.scene([Self.grid])
        #expect(adrift.views[0].frame.projection == nil)
        let decoded = try Files.decode(try Files.encode(adrift))
        #expect(decoded == adrift && decoded.views[0].frame.bars == [Self.grid])
        #expect(BarPlanTests.failure(decoded.views[0].frame) == .invalidBar(index: 0, .gridWithoutProjection))
        #expect(BarPlanTests.failure(adrift.views[0].frame) == BarPlanTests.failure(decoded.views[0].frame))
        #expect(Self.failure(Self.bar(anchor: Self.gridText)) == nil)
    }

    @Test func `E-SER-7 100 bars keep their order`() throws {
        var random = SplitMix64(seed: 0x4845_0148)
        var bars = [Bar]()
        for index in 0..<100 {
            var bar = Files.randomBar(&random)
            bar.fraction = Float(index) / 128
            bars.append(bar)
        }
        // Two bars that are the same bar stay two.
        bars[50] = bars[49]
        let scene = Self.scene(bars)
        let bytes = try Files.encode(scene)
        let decoded = try Files.decode(bytes)
        #expect(decoded.views[0].frame.bars == bars && decoded.views[0].frame.bars.count == 100)
        #expect(Files.occurrences(of: "\"anchor\": ", in: String(decoding: bytes, as: UTF8.self)) == 100)
        // Reversed it is another file.
        let reversed = try Files.encode(Self.scene(bars.reversed()))
        #expect(reversed != bytes)
        #expect(try Files.decode(reversed).views[0].frame.bars == bars.reversed())
    }
}
