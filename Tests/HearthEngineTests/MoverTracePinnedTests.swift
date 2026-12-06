#if os(macOS)
import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// The pinned trace of `Tests/HearthEngineTests/Traces` and what the tests convert it with. The folder is read
/// in the checkout, as the stored references are, and is no resource of the test bundle.
enum PinnedTrace {
    static let folder = "Tests/HearthEngineTests/Traces"

    static func data() throws -> Data {
        try Data(contentsOf: Repo.root.appendingPathComponent("\(folder)/peak-wave.json"))
    }

    static func readme() throws -> String {
        try Repo.read("\(folder)/README.md")
    }

    /// A converter with one colour look per kind the trace lists, whatever the kinds are called: a mover is a
    /// third of a tile wide and half a level tall.
    static func converter(for trace: MoverTrace) throws -> MoverScenes {
        var looks = [String: MoverLook]()
        for (index, kind) in trace.kinds.enumerated() {
            looks[kind] = MoverLook(
                fill: .color(RGBA8(UInt8(40 + 40 * (index % 5)), 120, 200)), rect: PixelRect(x: -8, y: -20, width: 16, height: 24),
                box: SortBox(min: GridPoint(i: -1.0 / 6, j: -1.0 / 6, h: 0), max: GridPoint(i: 1.0 / 6, j: 1.0 / 6, h: 0.5)))
        }
        return MoverScenes(
            projection: try CorpusProjection.diamond2to1.grid(origin: WorldPoint(x: 1024, y: 64)),
            target: RenderTarget(width: 2048, height: 1152), looks: looks)
    }

    /// A sprite the box sort orders: it has a key, a grid point and a box.
    static func sortables(_ frame: FrameDescription) -> Int {
        frame.sprites.filter { $0.order != nil && $0.grid != nil && $0.box != nil }.count
    }
}

/// E-TRACE-3: the pinned peak-wave trace.
@Suite struct MoverTracePinnedTests {
    @Test func `E-TRACE-3 the pinned trace is the bytes its README names`() throws {
        let data = try PinnedTrace.data()
        let readme = try PinnedTrace.readme()
        #expect(data.count == 561_538)
        #expect(readme.contains("| SHA-256 | \(ReferenceView.sha256(data)) |"))
        #expect(readme.contains("| Source commit | fba0d2a |"))
        #expect(readme.contains("| Size | \(data.count) bytes |"))
        #expect(readme.contains("| File | `peak-wave.json` |"))
    }

    @Test func `E-TRACE-3 the pinned trace reads as version 1`() throws {
        let trace = try MoverTrace(data: try PinnedTrace.data())
        #expect(trace.ticksPerSecond == 30)
        #expect(trace.unitsPerTile == 60000)
        #expect(trace.seed == 1)
        #expect(trace.wave == 18)
        #expect(trace.kinds.count == 5)
        #expect(trace.frames.count == 90)
        #expect(trace.frames.first?.tick == 35474)
        #expect(trace.frames.last?.tick == 35474 + 89)
        #expect(trace.frames.map(\.movers.count).max() == 220)
    }

    @Test func `E-TRACE-3 the pinned trace converts to 90 scenes and the fullest holds 220 sortables`() throws {
        let trace = try MoverTrace(data: try PinnedTrace.data())
        let converter = try PinnedTrace.converter(for: trace)
        let scenes = try converter.scenes(of: trace)
        #expect(scenes.count == 90)
        #expect(scenes.map(\.tick) == Array(35474..<35564))
        #expect(Set(scenes.map(\.file)).count == 90)
        let frames = scenes.map { $0.scene.views[0].frame }
        // Every mover of every frame is a sortable.
        #expect(frames.map(PinnedTrace.sortables) == trace.frames.map(\.movers.count))
        let fullest = try #require(frames.max { PinnedTrace.sortables($0) < PinnedTrace.sortables($1) })
        #expect(PinnedTrace.sortables(fullest) == 220)
        // The engine plans the fullest frame and draws every mover of it.
        let list = try DrawList(frame: fullest, target: converter.target, textures: .described())
        #expect(list.drawables.count == 220)
        #expect(list.draws.count == 220)
        #expect(list.drawables.allSatisfy { drawable in
            if case .sprite = drawable.source, case .drawn = drawable.layers.first?.outcome { return drawable.box != nil }
            return false
        })
        // The same trace gives the same bytes, and the bytes are the scenes.
        #expect(try converter.scenes(of: try MoverTrace(data: try PinnedTrace.data())).map(\.data) == scenes.map(\.data))
        #expect(try SceneFile(data: try #require(scenes.first).data) == scenes.first?.scene)
        #expect(try SceneFile(data: try #require(scenes.last).data) == scenes.last?.scene)
    }

    @Test func `E-TRACE-3 the pinned trace with one byte changed is not the pinned trace`() throws {
        let data = try PinnedTrace.data()
        let readme = try PinnedTrace.readme()
        // A digit of the last mover changed: still a trace, no longer the bytes the README names.
        var changed = data
        let index = try #require(changed.lastIndex(where: { (0x30...0x38).contains($0) }))
        changed[index] += 1
        #expect(changed != data)
        #expect(!readme.contains(ReferenceView.sha256(changed)))
        #expect(readme.contains(ReferenceView.sha256(data)))
        // Respelled as another version it is refused, whatever follows.
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.hasPrefix("{\"version\":1,"))
        let other = Data(text.replacingOccurrences(of: "{\"version\":1,", with: "{\"version\":2,").utf8)
        #expect(throws: MoverTraceFault.unsupportedVersion(2)) { _ = try MoverTrace(data: other) }
    }

    @Test func `E-TRACE-3 every mover of the pinned trace is in the map and on a level`() throws {
        let trace = try MoverTrace(data: try PinnedTrace.data())
        let units = trace.unitsPerTile
        // 28 x 28 cells, a cell spanning half a tile either side of its centre; levels 0 to 2.
        let ground = (-units / 2)..<(27 * units + units / 2)
        var kinds = Set<Int>()
        for frame in [trace.frames.first, trace.frames.last].compactMap({ $0 }) + trace.frames {
            #expect(!frame.movers.isEmpty)
            for mover in frame.movers {
                kinds.insert(mover.kind)
                #expect(ground.contains(mover.x) && ground.contains(mover.y), "mover \(mover.id) at tick \(frame.tick)")
                #expect((0...(2 * units)).contains(mover.h), "mover \(mover.id) at tick \(frame.tick)")
            }
        }
        #expect(kinds == Set(trace.kinds.indices))
        #expect((trace.frames.map(\.movers.count).min() ?? 0) > 0)
        // Converted, every mover stands on the 28 x 28 tiles at a height of 0 to 2 levels.
        let converter = try PinnedTrace.converter(for: trace)
        for frame in try converter.frames(of: trace) {
            for sprite in frame.sprites {
                let grid = try #require(sprite.grid)
                #expect((0.0..<28.0).contains(grid.i) && (0.0..<28.0).contains(grid.j))
                #expect((0.0...2.0).contains(grid.h))
            }
        }
    }
}

/// E-TRACE-3's counts as probes: the measured case of the box sort is 90 frames with 220 movers at its fullest
/// (D25 consequence 3), and a pinned trace that shrinks is another measurement.
@Suite struct MoverTracePerfTests {
    @Test func `E-TRACE-3 Perf the pinned trace's counts`() throws {
        let trace = try MoverTrace(data: try PinnedTrace.data())
        let frames = try PinnedTrace.converter(for: trace).frames(of: trace)
        let fullest = frames.map(PinnedTrace.sortables).max() ?? 0
        #expect(frames.count == 90)
        #expect(fullest == 220)
        print("PERF trace.peak_scenes \(frames.count) scenes count")
        print("PERF trace.peak_fullest_sortables \(fullest) sprites count")
    }
}
#endif
