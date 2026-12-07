import Foundation
import HearthHarness
import Metal
import QuartzCore
import Testing

@testable import HearthEngine

/// The frame loop's report of the box sort's cycles (E-SORT-8): one warning when a cycle appears, compared as
/// values from frame to frame, over the fake GPU and on the real submitter.
@MainActor
@Suite struct BoxSortLoopTests {
    typealias Box = BoxOracle.Box

    /// The three-box cycle of `BoxSortOrderTests.cycle` at `i`, keyed `ids`; with `split` its slab in two, which
    /// makes a cycle of four.
    static func cycle(_ i: Int = 0, ids: [Int], split: Bool = false) -> [Sprite] {
        var boxes = BoxSortOrderTests.cycle(i)
        if split {
            boxes[2] = Box.tiles(i, 1, 0, size: (3, 1), height: 1)
            boxes.append(Box.tiles(i, 2, 0, size: (3, 1), height: 1))
        }
        return boxes.enumerated().map { index, box in BoxSortTests.sprite(index, box, SpriteOrder(depth: 0, id: ids[index])) }
    }

    static func rig() throws -> LoopRig {
        let rig = LoopRig()
        rig.source.quads = []
        rig.source.projection = try CorpusProjection.diamond48x28.grid()
        rig.loop.interacting = true
        return rig
    }

    /// One frame of `sprites`, drawn and completed.
    static func draw(_ rig: LoopRig, _ sprites: [Sprite], times: Int = 1) {
        rig.source.sprites = sprites
        for _ in 0..<times {
            rig.link.fire()
            rig.submitter.completeAll()
        }
    }

    static func warning(band: Int = 0, _ ids: [Int]) -> EngineEvent {
        .warning(.sortCycle(SortCycle(band: band, ids: ids)))
    }

    @Test func `E-SORT-8 the loop reports a cycle once while it lasts`() throws {
        let rig = try Self.rig()
        Self.draw(rig, Self.cycle(ids: [1, 2, 3]), times: 4)
        #expect(rig.events == [Self.warning([1, 2, 3])])
        Self.draw(rig, [], times: 2)
        #expect(rig.events == [Self.warning([1, 2, 3])])
        // Gone and back: reported again.
        Self.draw(rig, Self.cycle(ids: [1, 2, 3]), times: 2)
        #expect(rig.events == [Self.warning([1, 2, 3]), Self.warning([1, 2, 3])])
        #expect(rig.frames == 8)
    }

    @Test func `E-SORT-8 the loop reports a second cycle that appears while the first lasts`() throws {
        let rig = try Self.rig()
        let first = Self.cycle(ids: [1, 2, 3])
        Self.draw(rig, first, times: 2)
        Self.draw(rig, first + Self.cycle(10, ids: [4, 5, 6]), times: 3)
        #expect(rig.events == [Self.warning([1, 2, 3]), Self.warning([4, 5, 6])])
        // The first goes, the second stays: nothing new.
        Self.draw(rig, Self.cycle(10, ids: [4, 5, 6]), times: 2)
        #expect(rig.events.count == 2)
    }

    @Test func `E-SORT-8 the loop reports a cycle that gains or loses a member`() throws {
        let rig = try Self.rig()
        Self.draw(rig, Self.cycle(ids: [1, 2, 3]), times: 2)
        Self.draw(rig, Self.cycle(ids: [1, 2, 3, 4], split: true), times: 2)
        Self.draw(rig, Self.cycle(ids: [1, 2, 3]), times: 2)
        // A member that changes its id changes the cycle too.
        Self.draw(rig, Self.cycle(ids: [1, 2, 7]))
        #expect(rig.events == [Self.warning([1, 2, 3]), Self.warning([1, 2, 3, 4]), Self.warning([1, 2, 3]), Self.warning([1, 2, 7])])
    }

    @Test func `E-SORT-8 a refused frame leaves the loop's cycles as they were`() throws {
        let rig = try Self.rig()
        Self.draw(rig, Self.cycle(ids: [1, 2, 3]))
        rig.submitter.refusal = .missingTexture("absent")
        Self.draw(rig, Self.cycle(ids: [1, 2, 3]))
        rig.submitter.refusal = nil
        Self.draw(rig, Self.cycle(ids: [1, 2, 3]), times: 2)
        #expect(rig.events == [Self.warning([1, 2, 3]), .frameRefused(.missingTexture("absent"))])
        #expect(rig.frames == 3)
    }

    @Test func `E-SORT-12 the loop warns of no ring through boxes standing in each other`() throws {
        let rig = try Self.rig()
        // The constructed ring: one box behind another and a third standing in both. Broken, not reported.
        let ring = BoxSortCrowdTests.ringSprites()
        Self.draw(rig, ring, times: 3)
        #expect(rig.events.isEmpty && rig.frames == 3)
        // A cycle of occlusions beside it is reported as ever, and alone.
        let cycle = Self.cycle(10, ids: [4, 5, 6])
        Self.draw(rig, ring + cycle, times: 2)
        #expect(rig.events == [Self.warning([4, 5, 6])])
        Self.draw(rig, ring, times: 2)
        #expect(rig.events == [Self.warning([4, 5, 6])])
    }

    @Test(.requiresGPU) func `E-SORT-8 the on-screen submitter reports its frame's cycles`() async throws {
        let device = try LoopGPUTests.device()
        let (layer, surface) = try LoopGPUTests.surface()
        layer.drawableSize = CGSize(width: 64, height: 64)
        let warmup = try await MetalBackend.warm(device: device, restrictions: .none)
        let submitter = try MetalFrameSubmitter(backend: MetalBackend(device: device, warmup: warmup), options: RenderOptions())
        let grid = try CorpusProjection.diamond48x28.grid()
        #expect(submitter.sortCycles.isEmpty)
        _ = try submitter.submit(FrameDescription(sprites: Self.cycle(ids: [1, 2, 3]), projection: grid), to: try #require(surface.nextDrawable()), presentAfter: nil)
        #expect(submitter.sortCycles == [SortCycle(band: 0, ids: [1, 2, 3])])
        _ = try submitter.submit(FrameDescription(sprites: Array(Self.cycle(ids: [1, 2, 3]).dropLast()), projection: grid), to: try #require(surface.nextDrawable()), presentAfter: nil)
        #expect(submitter.sortCycles.isEmpty)
    }

    @Test(.requiresGPU) func `E-SORT-9 the on-screen submitter sorts through its cache`() async throws {
        let device = try LoopGPUTests.device()
        let (layer, surface) = try LoopGPUTests.surface()
        layer.drawableSize = CGSize(width: 64, height: 64)
        let warmup = try await MetalBackend.warm(device: device, restrictions: .none)
        let submitter = try MetalFrameSubmitter(backend: MetalBackend(device: device, warmup: warmup), options: RenderOptions())
        let grid = try CorpusProjection.diamond48x28.grid()
        #expect(submitter.sortCache.keyed.isEmpty)
        let sprites = Self.cycle(ids: [1, 2, 3])
        let frame = FrameDescription(sprites: sprites, projection: grid)
        _ = try submitter.submit(frame, to: try #require(surface.nextDrawable()), presentAfter: nil)
        // The frame's three boxes, their three edges and its order are the cache's now.
        #expect(submitter.sortCache.keyed.map(\.key.id) == [1, 2, 3])
        #expect(submitter.sortCache.edges.count == 3 && submitter.sortCache.cycles == [SortCycle(band: 0, ids: [1, 2, 3])])
        #expect(submitter.sortCache.order == (try SpriteOrder.sorted(of: sprites, projection: grid).order))
        // The frame after it is sorted from the cache and reports the cycle all the same.
        _ = try submitter.submit(frame, to: try #require(surface.nextDrawable()), presentAfter: nil)
        #expect(submitter.sortCycles == [SortCycle(band: 0, ids: [1, 2, 3])])
    }
}
