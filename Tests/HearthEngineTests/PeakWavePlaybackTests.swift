#if os(macOS)
import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// What the device-run tests play: hand-written traces at one tick per second, so a time is a tick exactly, and
/// the pinned trace with the runner's placeholder sheets.
enum PlaybackFixture {
    /// Three frames. Mover 1 walks one tile along `i`, two along `j` and one level up per tick; mover 2 is in
    /// the first frame only; mover 3 appears in the second.
    static let frames: [(tick: Int, movers: [TraceText.Row])] = [
        (0, [[1, 0, 0, 0, 0, 0], [2, 3, 120_000, 0, 0, 2]]),
        (1, [[1, 0, 60_000, 120_000, 60_000, 1], [3, 0, 180_000, 60_000, 0, 4]]),
        (2, [[3, 0, 240_000, 60_000, 0, 4], [1, 0, 120_000, 240_000, 120_000, 1]]),
    ]

    static func trace(_ frames: [(tick: Int, movers: [TraceText.Row])] = frames, ticksPerSecond: Int = 1) throws -> MoverTrace {
        try TraceText.read(TraceText.trace(["ticksPerSecond": "\(ticksPerSecond)"], frames: frames))
    }

    static func playback(_ frames: [(tick: Int, movers: [TraceText.Row])] = frames) throws -> PeakWavePlayback {
        try PeakWavePlayback(trace: try trace(frames), scenes: try MoverSceneTests.converter())
    }

    /// The pinned trace with the runner's sheets, on the projection and target of the pinned tests.
    static func pinned() throws -> (trace: MoverTrace, scenes: MoverScenes, sheets: [MoverSheet], playback: PeakWavePlayback) {
        let trace = try MoverTrace(data: try PinnedTrace.data())
        let (looks, sheets) = MoverLooks.sheets(for: trace)
        let scenes = MoverScenes(
            projection: try CorpusProjection.diamond2to1.grid(origin: WorldPoint(x: 1024, y: 64)),
            target: RenderTarget(width: 2048, height: 1152), looks: looks)
        return (trace, scenes, sheets, try PeakWavePlayback(trace: trace, scenes: scenes))
    }

    /// The fault `body` throws; `nil` when it throws none, or an error of another type.
    static func fault(_ body: () throws -> Void) -> DeviceRunFault? {
        do {
            try body()
            return nil
        } catch {
            return error as? DeviceRunFault
        }
    }
}

/// E-BENCH-1: a converted trace under continuous motion.
@Suite struct PeakWavePlaybackTests {
    typealias Position = PeakWavePlayback.Position

    @Test func `E-BENCH-1 a whole tick is the converted frame bit for bit`() throws {
        let playback = try PlaybackFixture.playback()
        let converted = try MoverSceneTests.converter().frames(of: try PlaybackFixture.trace())
        #expect(playback.frames == converted)
        #expect(playback.ticksPerSecond == 1)
        // Forward, then on the way back: 0 1 2 1 0 1.
        for (time, index) in [(0.0, 0), (1, 1), (2, 2), (3, 1), (4, 0), (5, 1)] {
            #expect(playback.position(at: time) == Position(frame: index, fraction: 0))
            #expect(playback.frame(at: time) == converted[index])
        }
        // The pinned trace, at every tick whose time is that tick exactly in a Double.
        let pinned = try PlaybackFixture.pinned()
        let frames = try pinned.scenes.frames(of: pinned.trace)
        #expect(pinned.playback.ticksPerSecond == 30)
        var exact = 0
        for tick in 0..<(2 * 89) where (Double(tick) / 30) * 30 == Double(tick) {
            exact += 1
            let index = tick <= 89 ? tick : 2 * 89 - tick
            #expect(pinned.playback.position(at: Double(tick) / 30) == Position(frame: index, fraction: 0))
            #expect(pinned.playback.frame(at: Double(tick) / 30) == frames[index])
        }
        #expect(exact > 60)
    }

    @Test func `E-BENCH-1 between ticks a mover stands on the line between its two points`() throws {
        let playback = try PlaybackFixture.playback()
        // Mover 1 goes from the centre of tile (0, 0) on the ground to the centre of tile (1, 2), one level up.
        #expect(playback.frames[0].sprites[0].grid == GridPoint(i: 0.5, j: 0.5, h: 0))
        #expect(playback.frames[1].sprites[0].grid == GridPoint(i: 1.5, j: 2.5, h: 1))
        #expect(playback.position(at: 0.25) == Position(frame: 0, fraction: 0.25))
        #expect(playback.frame(at: 0.25).sprites[0].grid == GridPoint(i: 0.75, j: 1, h: 0.25))
        #expect(playback.frame(at: 0.5).sprites[0].grid == GridPoint(i: 1, j: 1.5, h: 0.5))
        #expect(playback.frame(at: 0.75).sprites[0].grid == GridPoint(i: 1.25, j: 2, h: 0.75))
        // The second step: mover 3 is first in frame 1 and second in frame 2, mover 1 the other way round.
        #expect(playback.position(at: 1.5) == Position(frame: 1, fraction: 0.5))
        let middle = playback.frame(at: 1.5)
        #expect(middle.sprites.map { $0.order?.id } == [1, 3])
        #expect(middle.sprites[0].grid == GridPoint(i: 2, j: 3.5, h: 1.5))
        #expect(middle.sprites[1].grid == GridPoint(i: 4, j: 1.5, h: 0))
        // On the way back the same place is the same frame: time 2.5 is half a tick before frame 1 again.
        #expect(playback.position(at: 2.5) == Position(frame: 1, fraction: 0.5))
        #expect(playback.frame(at: 2.5) == middle)
        // Only the grid point moved.
        var rest = middle
        rest.sprites[0].grid = playback.frames[1].sprites[0].grid
        rest.sprites[1].grid = playback.frames[1].sprites[1].grid
        #expect(rest == playback.frames[1])
    }

    @Test func `E-BENCH-1 a mover absent from the next frame stays and a view without area gives no camera`() throws {
        let playback = try PlaybackFixture.playback()
        // Mover 2 is in frame 0 only: it stands still until the tick it leaves at.
        let between = playback.frame(at: 0.75)
        #expect(between.sprites.count == 2)
        #expect(between.sprites[1].order?.id == 2)
        #expect(between.sprites[1] == playback.frames[0].sprites[1])
        #expect(playback.frame(at: 1).sprites.map { $0.order?.id } == [1, 3])
        // No view, no camera; a view without area, or with numbers no camera has, none either.
        #expect(playback.frame(at: 0.75).camera == nil)
        for view in [
            PlaybackView(width: 0, height: 100), PlaybackView(width: 100, height: 0), PlaybackView(width: -1, height: 100),
            PlaybackView(width: 100, height: -1), PlaybackView(width: .nan, height: 100), PlaybackView(width: 100, height: .nan),
            PlaybackView(width: .infinity, height: 100), PlaybackView(width: 100, height: 100, pixelsPerPoint: 0),
        ] {
            #expect(playback.camera(fitting: view) == nil, "\(view)")
            #expect(playback.frame(at: 0.75, view: view).camera == nil)
        }
        #expect(playback.camera(fitting: PlaybackView(width: 1, height: 1)) != nil)
        // A trace whose frames hold no mover has bounds without area, and so no camera.
        let empty = try PlaybackFixture.playback([(0, []), (1, [])])
        #expect(empty.bounds == WorldRect(minX: 0, minY: 0, maxX: 0, maxY: 0))
        #expect(empty.camera(fitting: PlaybackView(width: 100, height: 100)) == nil)
        #expect(empty.frame(at: 0.5, view: PlaybackView(width: 100, height: 100)).sprites.isEmpty)
    }

    @Test func `E-BENCH-1 the walk turns at both ends mirrors a negative time and reads a time that is not finite as 0`() throws {
        let playback = try PlaybackFixture.playback()
        // Three frames: the period is four ticks.
        #expect(playback.position(at: 1.75) == Position(frame: 1, fraction: 0.75))
        #expect(playback.position(at: 2) == Position(frame: 2, fraction: 0))
        #expect(playback.position(at: 2.25) == Position(frame: 1, fraction: 0.75))
        #expect(playback.position(at: 3.75) == Position(frame: 0, fraction: 0.25))
        #expect(playback.position(at: 4) == Position(frame: 0, fraction: 0))
        #expect(playback.position(at: 4.25) == Position(frame: 0, fraction: 0.25))
        #expect(playback.position(at: 6) == Position(frame: 2, fraction: 0))
        for time in [0.25, 1.5, 2, 3.75, 17.5] {
            #expect(playback.position(at: -time) == playback.position(at: time))
            #expect(playback.frame(at: -time) == playback.frame(at: time))
        }
        for time in [Double.nan, .infinity, -.infinity, .greatestFiniteMagnitude] {
            #expect(playback.position(at: time) == Position(frame: 0, fraction: 0))
            #expect(playback.frame(at: time) == playback.frames[0])
        }
        // Very large and still countable: 1e15 ticks is a whole number of periods.
        #expect(playback.position(at: 1e15) == Position(frame: 0, fraction: 0))
        #expect(playback.position(at: 1e15 + 1) == Position(frame: 1, fraction: 0))
    }

    @Test func `E-BENCH-1 a trace of one frame is that frame at every time`() throws {
        let playback = try PlaybackFixture.playback([PlaybackFixture.frames[0]])
        for time in [0, 0.5, 1, 7.25, -3, 1e9, Double.nan] {
            #expect(playback.position(at: time) == Position(frame: 0, fraction: 0))
            #expect(playback.frame(at: time) == playback.frames[0])
        }
    }

    @Test func `E-BENCH-1 a trace without frames is noFrames and a refused conversion is conversion`() throws {
        let converter = try MoverSceneTests.converter()
        let none = try PlaybackFixture.trace([])
        #expect(PlaybackFixture.fault { _ = try PeakWavePlayback(trace: none, scenes: converter) } == .noFrames)
        var looks = MoverSceneTests.looks
        looks["d"] = nil
        let lacking = try MoverSceneTests.converter(looks: looks)
        let trace = try PlaybackFixture.trace()
        #expect(PlaybackFixture.fault { _ = try PeakWavePlayback(trace: trace, scenes: lacking) } == .conversion(.kindWithoutLook("d")))
        #expect(DeviceRunFault.noFrames.message == "the trace holds no frame")
        #expect(DeviceRunFault.conversion(.kindWithoutLook("d")).message == "the trace did not convert: no look for kind \"d\"")
        #expect(DeviceRunFault.engine(.noDevice).message == "the engine refused: no Metal device")
    }

    @Test func `E-BENCH-1 the bounds hold every mover's rectangle of every frame`() throws {
        let converter = try MoverSceneTests.converter()
        // One mover of kind a: its rectangle is 8 by 12 with its bottom centre on the mover's point.
        let single = try PlaybackFixture.playback([(0, [[1, 0, 0, 0, 0, 0]])])
        let at = converter.projection.worldPoint(of: GridPoint(i: 0.5, j: 0.5, h: 0))
        #expect(single.bounds == WorldRect(minX: at.x - 4, minY: at.y - 12, maxX: at.x + 4, maxY: at.y))
        // Two frames: the union, whichever frame a side comes from.
        let both = try PlaybackFixture.playback([(0, [[1, 0, 0, 0, 0, 0]]), (1, [[1, 0, 180_000, 60_000, 0, 0]])])
        let later = converter.projection.worldPoint(of: GridPoint(i: 3.5, j: 1.5, h: 0))
        #expect(both.bounds == WorldRect(
            minX: min(at.x, later.x) - 4, minY: min(at.y, later.y) - 12, maxX: max(at.x, later.x) + 4, maxY: max(at.y, later.y)))
        #expect(later.x != at.x && later.y != at.y)
    }

    @Test func `E-BENCH-1 a view gives the camera that fits every mover`() throws {
        let pinned = try PlaybackFixture.pinned()
        let playback = pinned.playback
        let bounds = playback.bounds
        let width = bounds.maxX - bounds.minX
        let height = bounds.maxY - bounds.minY
        #expect(width > 0 && height > 0)
        // A wide view is filled top to bottom, a tall one side to side.
        for (view, tight) in [(PlaybackView(width: 2000, height: 300, pixelsPerPoint: 2), "y"), (PlaybackView(width: 300, height: 2000), "x")] {
            let camera = try #require(playback.camera(fitting: view))
            #expect(camera.scale == min(view.width / width, view.height / height))
            #expect(camera.pixelsPerPoint == view.pixelsPerPoint)
            let low = camera.viewPoint(of: WorldPoint(x: bounds.minX, y: bounds.minY))
            let high = camera.viewPoint(of: WorldPoint(x: bounds.maxX, y: bounds.maxY))
            // Centred: the margins on either side are one, and none on the tight axis.
            #expect(abs(low.x - (view.width - high.x)) < 1e-9)
            #expect(abs(low.y - (view.height - high.y)) < 1e-9)
            #expect(abs(tight == "x" ? low.x : low.y) < 1e-9)
            #expect((tight == "x" ? low.y : low.x) > 1)
            // Every mover of every frame, and between frames, is inside the view.
            for time in [0, 0.5 / 30, 1.0, 2.9, 44.0 / 30] {
                let frame = playback.frame(at: time, view: view)
                #expect(frame.camera == camera)
                for sprite in frame.sprites {
                    let world = pinned.scenes.projection.worldPoint(of: try #require(sprite.grid))
                    let corner = camera.viewPoint(of: WorldPoint(x: world.x + Double(sprite.rect.x), y: world.y + Double(sprite.rect.y)))
                    let far = camera.viewPoint(of: WorldPoint(
                        x: world.x + Double(sprite.rect.x + sprite.rect.width), y: world.y + Double(sprite.rect.y + sprite.rect.height)))
                    #expect(corner.x >= -1e-9 && corner.y >= -1e-9 && far.x <= view.width + 1e-9 && far.y <= view.height + 1e-9)
                }
            }
        }
    }

    @Test func `E-BENCH-1 the pinned trace's fullest frame draws every mover in its facing's cell`() async throws {
        let pinned = try PlaybackFixture.pinned()
        #expect(pinned.sheets.count == 5)
        #expect(pinned.sheets.map(\.texture) == (0..<5).map { MoverLooks.texture(ofKindAt: $0) })
        #expect(MoverLooks.texture(ofKindAt: 3) == TextureID("mover-3"))
        let library = TextureLibrary.described()
        for sheet in pinned.sheets {
            let info = try await library.load(sheet.texture, from: .bytes(sheet.container))
            // One column of eight rows, one level, sRGB and premultiplied: a container the engine loads.
            #expect((info.width, info.height, info.levelCount) == (32, 384, 1))
            #expect(info.colorSpace == .sRGB && info.alpha == .premultiplied && info.encoding == .rgba8)
        }
        let index = try #require(pinned.trace.frames.indices.max { pinned.trace.frames[$0].movers.count < pinned.trace.frames[$1].movers.count })
        #expect(pinned.trace.frames[index].movers.count == 220)
        // The fullest frame at its tick, and between it and a neighbour.
        let between = (Double(index) + 0.5) / 30
        for (frame, base) in [(pinned.playback.frames[index], index), (pinned.playback.frame(at: between), pinned.playback.position(at: between).frame)] {
            let movers = pinned.trace.frames[base].movers
            let list = try DrawList(frame: frame, target: pinned.scenes.target, textures: library)
            #expect(list.drawables.count == movers.count && list.draws.count == movers.count)
            #expect(list.batches.count == 1)
            for drawable in list.drawables {
                guard case .sprite(let place) = drawable.source, case .drawn(let draw, nil) = drawable.layers.first?.outcome else {
                    Issue.record("a mover that is no drawn sprite")
                    continue
                }
                let mover = movers[place]
                #expect(drawable.order?.id == mover.id)
                #expect(list.draws[draw].shown == DrawList.Shown(
                    texture: MoverLooks.texture(ofKindAt: mover.kind), x: 0, y: 48 * mover.facing, width: 32, height: 48,
                    pageWidth: 32, pageHeight: 384))
                #expect(drawable.box == SortBox(min: GridPoint(i: -1.0 / 6, j: -1.0 / 6, h: 0), max: GridPoint(i: 1.0 / 6, j: 1.0 / 6, h: 0.5)))
                #expect(drawable.rect == PixelRect(x: -8, y: -24, width: 16, height: 24))
            }
        }
    }

    @Test func `E-BENCH-1 a sheet's texels are a body in the kind's hue inside a clear margin`() throws {
        // Clear outside the margin on all four sides, opaque inside it.
        for (x, y) in [(3, 20), (28, 20), (10, 3), (10, 44), (0, 0), (31, 47)] {
            #expect(MoverLooks.texel(kind: 0, row: 0, x: x, y: y) == .clear, "(\(x), \(y))")
        }
        for (x, y) in [(4, 4), (27, 43), (4, 43), (27, 4)] {
            #expect(MoverLooks.texel(kind: 0, row: 0, x: x, y: y).a == 255, "(\(x), \(y))")
        }
        // The band at the top is the hue itself; below it the body darkens by 16 of 255 per facing.
        #expect(MoverLooks.texel(kind: 0, row: 5, x: 10, y: 11) == RGBA8(230, 159, 0))
        #expect(MoverLooks.texel(kind: 0, row: 0, x: 10, y: 12) == RGBA8(230, 159, 0))
        #expect(MoverLooks.texel(kind: 0, row: 1, x: 10, y: 12) == RGBA8(UInt8(230 * 239 / 255), UInt8(159 * 239 / 255), 0))
        #expect(MoverLooks.texel(kind: 1, row: 7, x: 10, y: 12) == RGBA8(UInt8(86 * 143 / 255), UInt8(180 * 143 / 255), UInt8(233 * 143 / 255)))
        // The hues repeat past the palette.
        #expect(MoverLooks.hues.count == 6)
        #expect(MoverLooks.texel(kind: 6, row: 0, x: 10, y: 20) == MoverLooks.texel(kind: 0, row: 0, x: 10, y: 20))
        #expect(MoverLooks.texel(kind: 5, row: 0, x: 10, y: 20) == RGBA8(204, 121, 167))
        // The container holds those texels, row by row of facings, after the engine's header.
        let trace = try PlaybackFixture.trace()
        let (looks, sheets) = MoverLooks.sheets(for: trace)
        #expect(sheets.count == 4 && Set(looks.keys) == Set(TraceText.kinds))
        #expect(looks["c"]?.fill == .texture("mover-2"))
        let container = try TextureContainer(data: sheets[2].container)
        #expect((container.width, container.height) == (32, 384))
        #expect(container.levels.count == 1 && container.levels[0].count == 32 * 384 * 4)
        let level = [UInt8](container.data[container.levels[0]])
        func texel(_ x: Int, _ y: Int) -> RGBA8 {
            let at = (y * 32 + x) * 4
            return RGBA8(level[at], level[at + 1], level[at + 2], level[at + 3])
        }
        #expect(texel(10, 20) == MoverLooks.texel(kind: 2, row: 0, x: 10, y: 20))
        #expect(texel(10, 48 * 3 + 20) == MoverLooks.texel(kind: 2, row: 3, x: 10, y: 20))
        #expect(texel(4, 48 * 7 + 43) == MoverLooks.texel(kind: 2, row: 7, x: 4, y: 43))
        #expect(texel(3, 48 * 7 + 43) == .clear)
    }

    @Test func `E-BENCH-1 the position is continuous over 1000 seeded times`() throws {
        let playback = try PlaybackFixture.pinned().playback
        let rate = Double(playback.ticksPerSecond)
        var random = SplitMix64(seed: 0xBE_0001)
        func place(_ position: Position) -> Double { Double(position.frame) + position.fraction }
        for _ in 0..<1000 {
            let time = Double.random(in: -100...100, using: &random)
            let step = Double.random(in: 0...(1.0 / 60), using: &random)
            let here = playback.position(at: time)
            let there = playback.position(at: time + step)
            #expect((0..<90).contains(here.frame) && (0..<1).contains(here.fraction))
            #expect(here.frame < 89 || here.fraction == 0)
            // No jump: the walk moves by at most the time that passed, at the ends too.
            #expect(abs(place(there) - place(here)) <= step * rate + 1e-9, "\(time) + \(step)")
        }
    }

    @Test func `E-BENCH-1 1000 seeded traces interpolate every shared mover and keep the rest`() throws {
        let converter = try MoverSceneTests.converter()
        var random = SplitMix64(seed: 0xBE_0101)
        for _ in 0..<1000 {
            let count = Int.random(in: 1...4, using: &random)
            let frames = (0..<count).map { tick in
                let ids = (0..<6).filter { _ in Bool.random(using: &random) }.shuffled(using: &random)
                return (tick, ids.map { id in
                    [id, Int.random(in: 0...3, using: &random), Int.random(in: -60_000...600_000, using: &random),
                     Int.random(in: -60_000...600_000, using: &random), Int.random(in: 0...120_000, using: &random),
                     Int.random(in: 0...7, using: &random)]
                })
            }
            let trace = try PlaybackFixture.trace(frames)
            let playback = try PeakWavePlayback(trace: trace, scenes: converter)
            let time = Double.random(in: 0...Double(2 * count), using: &random)
            let position = playback.position(at: time)
            let base = playback.frames[position.frame]
            let frame = playback.frame(at: time)
            #expect(frame.sprites.count == base.sprites.count)
            for (index, sprite) in frame.sprites.enumerated() {
                let mover = trace.frames[position.frame].movers[index]
                let from = converter.gridPoint(of: mover, in: trace)
                var expected = from
                if position.fraction > 0, let next = trace.frames[position.frame + 1].movers.first(where: { $0.id == mover.id }) {
                    let to = converter.gridPoint(of: next, in: trace)
                    expected = GridPoint(
                        i: from.i + (to.i - from.i) * position.fraction, j: from.j + (to.j - from.j) * position.fraction,
                        h: from.h + (to.h - from.h) * position.fraction)
                }
                #expect(sprite.grid == expected)
                var moved = base.sprites[index]
                moved.grid = expected
                #expect(sprite == moved)
            }
        }
    }
}

/// E-BENCH-1's counts as probes: what the runner loads and what the sort is asked at the trace's fullest.
@Suite struct PeakWavePlaybackPerfTests {
    @Test func `E-BENCH-1 Perf the sheets' bytes and the fullest frame's pair tests`() throws {
        let pinned = try PlaybackFixture.pinned()
        let bytes = try pinned.sheets.reduce(0) { sum, sheet in
            sum + (try TextureContainer(data: sheet.container)).levels.reduce(0) { $0 + $1.count }
        }
        let pairs = try pinned.playback.frames.map { try SpriteOrder.sortCost(of: $0).pairTests }.max() ?? 0
        #expect(bytes == 5 * 32 * 384 * 4)
        #expect(pairs > 220)
        print("PERF bench.sheet_texel_bytes \(bytes) bytes count")
        print("PERF bench.pair_tests_fullest \(pairs) pairs count")
    }
}
#endif
