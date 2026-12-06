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
