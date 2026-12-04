import Foundation
import Testing

@testable import HearthEngine

/// E-CAM-6 on the frame loop, over fakes: the camera a host is given is the camera of the frame the loop last
/// handed to the display.
@MainActor
@Suite struct CameraLoopTests {
    /// The rig's layout: 100 x 50 points at @2x.
    static let target = RenderTarget(width: 200, height: 100)
    static let anchor = WorldPoint(x: 12.5, y: 30.25)

    static func camera(_ step: Int) throws -> Camera {
        try Camera(scale: 1 + Double(step) / 10, translation: ViewPoint(x: 3 + Double(step) * 0.3, y: 5 - Double(step) * 0.7), pixelsPerPoint: 2)
    }

    /// A sprite whose anchor, its rectangle's corner, is `anchor`.
    static let pinned = Sprite(
        rect: PixelRect(x: Float(anchor.x), y: Float(anchor.y), width: 8, height: 8), layers: [SpriteLayer(fill: .color(.white))])

    @Test func `E-CAM-6 the loop holds the camera of the frame it presented, not the previous one`() throws {
        let rig = LoopRig()
        rig.source.quads = []
        rig.source.sprites = [Self.pinned]
        var previous: Camera?
        for step in 0..<10 {
            // The host moves its camera; the frame on the glass is still the one before.
            let camera = try Self.camera(step)
            rig.source.camera = camera
            #expect(rig.loop.presented?.camera == previous)
            rig.loop.setNeedsFrame()
            #expect(rig.loop.presented?.camera == previous)
            rig.link.fire()
            // Now it is this frame's, and no other's.
            let presented = try #require(rig.loop.presented)
            let submitted = try #require(rig.submitter.submitted.last).frame
            #expect(presented.camera == camera && presented.camera == submitted.camera && presented.camera != previous)
            #expect(presented.time == rig.source.contexts.last?.time)
            // The point the host is given is where that frame draws the sprite's anchor.
            let plan = try FramePlan(frame: submitted, target: Self.target, options: RenderOptions(), table: .empty)
            let view = camera.viewPoint(of: Self.anchor)
            #expect(plan.places[0].topLeft == SIMD2(Float(view.x * 2), Float(view.y * 2)))
            // The previous frame's camera would have put the overlay somewhere else.
            if let previous {
                let stale = previous.viewPoint(of: Self.anchor)
                #expect(abs(stale.x - view.x) > 0.5 || abs(stale.y - view.y) > 0.5)
            }
            previous = camera
            rig.submitter.completeAll()
            // A completion changes nothing of it.
            #expect(rig.loop.presented == presented)
        }
        #expect(rig.frames == 10)
    }

    @Test func `E-CAM-6 a refused frame leaves the presented frame as it was`() throws {
        let rig = LoopRig()
        let first = try Self.camera(1)
        rig.source.camera = first
        rig.settle()
        let shown = try #require(rig.loop.presented)
        #expect(shown.camera == first && rig.frames == 1)
        // The host moves on, and the engine refuses its next frame: nothing new reached the display.
        rig.source.camera = try Self.camera(2)
        rig.submitter.refusal = .missingTexture("gone")
        rig.loop.setNeedsFrame()
        rig.link.fire()
        #expect(rig.frames == 1 && rig.events.contains(.frameRefused(.missingTexture("gone"))))
        #expect(rig.loop.presented == shown)
        // The next frame that is drawn replaces it.
        rig.submitter.refusal = nil
        rig.loop.setNeedsFrame()
        rig.link.fire()
        #expect(rig.frames == 2 && rig.loop.presented?.camera == rig.source.camera && rig.loop.presented != shown)
    }

    @Test func `E-CAM-6 before the first frame, a frame without a camera, a paused loop`() throws {
        // Nothing presented yet: with no layout no frame is drawn at all.
        let idle = LoopRig(layout: false)
        idle.link.fire()
        #expect(idle.loop.presented == nil && idle.frames == 0)
        let rig = LoopRig()
        #expect(rig.loop.presented == nil)
        // A frame in target pixels is presented with no camera, and still says when it is for.
        rig.settle()
        let bare = try #require(rig.loop.presented)
        #expect(bare.camera == nil && bare.time == rig.source.contexts.last?.time && rig.frames == 1)
        // Reading it asks for nothing: a still scene stays paused, however often the host looks (E-RATE-2).
        let stats = rig.loop.stats
        for _ in 0..<100 {
            _ = rig.loop.presented
        }
        rig.link.fire(times: 5)
        #expect(rig.loop.stats.framesEncoded == stats.framesEncoded && rig.loop.stats.sourceCalls == stats.sourceCalls)
        #expect(rig.link.isPaused && rig.frames == 1)
        // A paused host still reads the frame that is showing, and a frame it asks for replaces it.
        rig.loop.isPaused = true
        #expect(rig.loop.presented == bare)
        rig.source.camera = try Self.camera(3)
        rig.loop.setNeedsFrame()
        rig.link.fire()
        #expect(rig.loop.presented?.camera == rig.source.camera && rig.frames == 2)
        // Out of the foreground no frame is drawn, and the last one stands.
        let last = rig.loop.presented
        rig.loop.lifecycle = .inactive
        rig.source.camera = try Self.camera(4)
        rig.loop.setNeedsFrame()
        rig.link.fire()
        #expect(rig.loop.presented == last && rig.frames == 2)
    }
}
