import Foundation
import Testing

@testable import HearthEngine

/// E-PICK-5 on the frame loop, over fakes: the pick queries a host is given answer for the frame the loop last
/// handed to the display (the snapshot of E-CAM-6), synchronously, and asking them requests nothing (E-RATE-2).
@MainActor
@Suite struct PickLoopTests {
    /// A sprite with id `id` at world `x`: 10 by 10 world units.
    static func sprite(at x: Float, id: UInt64) -> Sprite {
        Sprite(rect: PixelRect(x: x, y: 10, width: 10, height: 10), layers: [SpriteLayer(fill: .color(.white))], hit: Hit(id: PickID(id)))
    }

    @Test func `E-PICK-5 the presented picking answers for the frame handed to the display`() throws {
        let rig = LoopRig()
        rig.source.quads = []
        // The rig's display is @2x: a camera at scale 1 puts world x at view x.
        rig.source.camera = try Camera(scale: 1, translation: .zero, pixelsPerPoint: 2)
        for step in 0..<6 {
            // The host moves its sprite; the frame on the glass still has it where it was.
            let x = Float(step * 12)
            rig.source.sprites = [Self.sprite(at: x, id: UInt64(step))]
            rig.loop.setNeedsFrame()
            if step > 0 {
                let shown = try #require(rig.loop.presented).picking
                #expect(shown.hits(at: ViewPoint(x: Double(x) - 7, y: 15)) == [PickID(UInt64(step - 1))])
                #expect(shown.hits(at: ViewPoint(x: Double(x) + 5, y: 15)).isEmpty)
            }
            rig.link.fire()
            let presented = try #require(rig.loop.presented)
            let submitted = try #require(rig.submitter.submitted.last).frame
            let plan = try FramePlan(frame: submitted, target: RenderTarget(width: 200, height: 100), options: RenderOptions(), table: .empty)
            #expect(presented.picking == plan.picking)
            #expect(presented.picking.hits(at: ViewPoint(x: Double(x) + 5, y: 15)) == [PickID(UInt64(step))])
            // Frames are still in flight: the query answers anyway and waits for none of them.
            #expect(rig.submitter.waits.isEmpty && !rig.submitter.pending.isEmpty)
            // Completed every other step, so that up to two frames are in flight and the loop is never capped.
            if step % 2 == 1 {
                rig.submitter.completeAll()
            }
        }
        #expect(rig.frames == 6)
        rig.submitter.completeAll()
        #expect(rig.loop.presented?.picking.hits(at: ViewPoint(x: 65, y: 15)) == [PickID(5)])
    }

    @Test func `E-PICK-5 a refused frame leaves the picking of the last presented one`() throws {
        let idle = LoopRig(layout: false)
        idle.link.fire()
        #expect(idle.loop.presented == nil)
        let rig = LoopRig()
        rig.source.quads = []
        rig.source.sprites = [Self.sprite(at: 0, id: 1)]
        rig.settle()
        let shown = try #require(rig.loop.presented).picking
        #expect(shown.hits(at: ViewPoint(x: 5, y: 15)) == [PickID(1)])
        rig.source.sprites = [Self.sprite(at: 40, id: 2)]
        rig.submitter.refusal = .missingTexture("gone")
        rig.loop.setNeedsFrame()
        rig.link.fire()
        #expect(rig.loop.presented?.picking == shown)
        #expect(rig.loop.presented?.picking.hits(at: ViewPoint(x: 45, y: 15)).isEmpty == true)
    }

    @Test func `E-LAYER-7 E-PICK-5 the loop keeps the last frame on a refused camera and draws the next`() throws {
        let rig = LoopRig()
        rig.submitter.options = RenderOptions(visibleTileLimit: 64)
        rig.submitter.refusesWhatThePlanRefuses = true
        // Cells of 4 points under a camera at scale 1 on the @2x display: 25 by 12.5 cells, so a layer of 8 by 8
        // shows whole. 64 tiles is exactly the ceiling.
        rig.source.quads = []
        rig.source.projection = try GridProjection.orthogonal(cell: 4)
        rig.source.camera = try Camera(scale: 1, translation: .zero, pixelsPerPoint: 2)
        let tiles = (0..<64).map { Tile(at: LatticePoint(i: $0 % 8, j: $0 / 8), fill: .color(.green)) }
        let atCeiling = try TileLayer(bounds: GridBounds(i: 0...15, j: 0...15)).edit(setting: tiles)
        let past = try TileLayer(bounds: GridBounds(i: 0...15, j: 0...15)).edit(setting: tiles + [Tile(at: LatticePoint(i: 8, j: 0), fill: .color(.green))])
        rig.source.tileLayers = [atCeiling]
        rig.source.sprites = [Self.sprite(at: 0, id: 1)]
        rig.settle()
        #expect(rig.frames == 1 && rig.events.isEmpty)
        let shown = try #require(rig.loop.presented)
        // One tile past the ceiling, on three ticks: refused before anything is submitted, reported once, and the
        // frame on the glass is still the last one, picking and all.
        rig.source.tileLayers = [past]
        rig.source.sprites = [Self.sprite(at: 40, id: 2)]
        for _ in 0..<3 {
            rig.loop.setNeedsFrame()
            rig.link.fire()
        }
        #expect(rig.frames == 1 && rig.events == [.frameRefused(.tooManyVisibleTiles(count: 65, limit: 64))])
        #expect(rig.loop.presented?.time == shown.time && rig.loop.presented?.picking == shown.picking)
        #expect(rig.loop.presented?.picking.hits(at: ViewPoint(x: 5, y: 15)) == [PickID(1)])
        // Back at the ceiling: the next frame draws and is the one presented.
        rig.source.tileLayers = [atCeiling]
        rig.loop.setNeedsFrame()
        rig.link.fire()
        #expect(rig.frames == 2 && rig.events.count == 1)
        let next = try #require(rig.loop.presented)
        #expect(next.time > shown.time && next.picking.hits(at: ViewPoint(x: 45, y: 15)) == [PickID(2)])
    }

    @Test func `E-PICK-5 a query on a paused scene requests no frame`() throws {
        let rig = LoopRig()
        rig.source.quads = []
        rig.source.sprites = [Self.sprite(at: 0, id: 3)]
        rig.settle()
        rig.loop.isPaused = true
        let stats = rig.loop.stats
        let submitted = rig.submitter.submitted.count
        let calls = rig.source.contexts.count
        for _ in 0..<100 {
            let picking = try #require(rig.loop.presented).picking
            #expect(picking.hits(at: ViewPoint(x: 5, y: 15), radius: 2) == [PickID(3)])
            #expect(picking.ids(in: PixelRect(x: 0, y: 0, width: 100, height: 50)) == [PickID(3)])
            #expect(picking.tile(at: ViewPoint(x: 5, y: 15)) == nil)
        }
        rig.link.fire(times: 5)
        #expect(rig.link.isPaused && rig.loop.contentRate == .paused)
        #expect(rig.loop.stats.framesEncoded == stats.framesEncoded && rig.loop.stats.sourceCalls == stats.sourceCalls)
        #expect(rig.submitter.submitted.count == submitted && rig.source.contexts.count == calls && rig.submitter.waits.isEmpty)
    }
}
