import Foundation
import HearthHarness
import Metal
import Testing

@testable import HearthEngine

/// The on-screen submitter's instance ring, read back (E-API-4). A frame goes through
/// `MetalFrameSubmitter.submit(_:into:finish:)`, the function the drawable path calls, into a texture of the
/// drawable's format with a readback blit where the present would be.
///
/// "In flight" is made exact by holding the queue: a command buffer that is enqueued and not committed keeps every
/// buffer committed after it from running, since a queue runs in enqueue order. No clock and no sleep.
@MainActor
@Suite struct RingGPUTests {
    static let target = RenderTarget(width: 40, height: 32, format: .bgra8Unorm)

    static func clear(_ index: Int) -> RGBA8 {
        RGBA8(UInt8(10 + index), 20, 30)
    }

    /// The quads of frame `index`: `count` squares of 2 pixels, 16 to a row, moved right by `index` pixels, in
    /// colours of the frame and the quad.
    static func quads(_ index: Int, count: Int) -> [(x: Int, y: Int, color: RGBA8)] {
        (0..<count).map { quad in
            (index + (quad % 16) * 2, (quad / 16) * 2, RGBA8(UInt8(60 + index * 25), UInt8((quad * 37) % 256), UInt8(255 - quad % 200)))
        }
    }

    static func frame(_ index: Int, quads count: Int) -> FrameDescription {
        FrameDescription(
            clearColor: clear(index),
            quads: quads(index, count: count).map { Quad(x: Float($0.x), y: Float($0.y), width: 2, height: 2, color: $0.color) })
    }

    /// The analytic image: the quads of frame `index` painted in order over the clear colour of frame `over`.
    static func image(_ index: Int, quads count: Int, over: Int? = nil) throws -> PixelImage {
        var image = try PixelImage(width: target.width, height: target.height, filledWith: clear(over ?? index))
        for quad in quads(index, count: count) {
            for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                let inside = image.set(x: quad.x + dx, y: quad.y + dy, to: quad.color)
                #expect(inside)
            }
        }
        return image
    }

    /// A submitter of its own, every frame it was handed, and the completions as they are reported.
    @MainActor
    final class Rig {
        let submitter: MetalFrameSubmitter
        private(set) var outcomes: [SubmissionID: CommandBufferOutcome] = [:]
        private(set) var expected: [SubmissionID: PixelImage] = [:]
        private var readbacks: [SubmissionID: MTLBuffer] = [:]
        private var waiting: (ids: [SubmissionID], continuation: CheckedContinuation<Void, Never>)?

        init(restrictions: GPURestrictions = .none) async throws {
            let device = try #require(HarnessGPU.current.device)
            let warmup = try await MetalBackend.warm(device: device, restrictions: restrictions, targetFormats: [.bgra8Unorm])
            submitter = try MetalFrameSubmitter(backend: MetalBackend(device: device, warmup: warmup), options: RenderOptions())
            submitter.onCompletion = { [weak self] id, outcome in self?.completed(id, outcome) }
        }

        func texture(_ format: PixelFormat = .bgra8Unorm, size: RenderTarget = RingGPUTests.target) throws -> MTLTexture {
            let target = RenderTarget(width: size.width, height: size.height, format: format)
            return try submitter.backend.door.make(TexturePolicy.target(target), label: "ring target")
        }

        /// Frame `index` of `count` quads into a texture of its own, read back by a blit in its command buffer.
        @discardableResult
        func submit(_ index: Int, quads count: Int) throws -> SubmissionID {
            let texture = try texture()
            let backend = submitter.backend
            var readback: MTLBuffer?
            var handed: SubmissionID?
            let id = try submitter.submit(RingGPUTests.frame(index, quads: count), into: texture) { commands, upcoming throws(EngineError) in
                readback = try backend.readback(of: texture, target: RingGPUTests.target, commands: commands)
                handed = upcoming
            }
            // `finish` is told the id the frame takes, where the on-screen path registers its presented handler.
            #expect(handed == id)
            readbacks[id] = readback
            expected[id] = try RingGPUTests.image(index, quads: count)
            return id
        }

        /// Holds the queue: nothing committed after this runs until the returned buffer is committed.
        func hold() throws -> MTLCommandBuffer {
            let gate = try #require(submitter.queue.makeCommandBuffer())
            gate.enqueue()
            return gate
        }

        private func completed(_ id: SubmissionID, _ outcome: CommandBufferOutcome) {
            outcomes[id] = outcome
            if let waiting, waiting.ids.allSatisfy({ outcomes[$0] != nil }) {
                self.waiting = nil
                waiting.continuation.resume()
            }
        }

        /// Returns once every one of `ids` was reported complete.
        func wait(for ids: [SubmissionID]) async {
            if ids.allSatisfy({ outcomes[$0] != nil }) { return }
            await withCheckedContinuation { waiting = (ids, $0) }
        }

        func image(_ id: SubmissionID) throws -> PixelImage {
            try MetalBackend.image(from: #require(readbacks[id]), target: RingGPUTests.target)
        }

        /// Whether the frame completed and its readback is its analytic image, exactly.
        func drewItsOwn(_ id: SubmissionID) throws -> Bool {
            try outcomes[id] == .completed && matchesExactly(image(id), #require(expected[id]))
        }
    }

    // MARK: E-API-4

    @Test(.requiresGPU) func `E-API-4 frames in flight keep their instances while later frames are submitted`() async throws {
        for (restrictions, passCount) in bothPassLayouts {
            let rig = try await Rig(restrictions: restrictions)
            defer { #expect(rig.submitter.backend.counters.renderPasses == passCount, "\(restrictions)") }
            let layout = rig.submitter.backend.passLayout
            let first = try rig.hold()
            let f0 = try rig.submit(0, quads: 5)
            let second = try rig.hold()
            let f1 = try rig.submit(1, quads: 9)
            let f2 = try rig.submit(2, quads: 2)
            #expect(rig.submitter.slots.holders == [f0, f1, f2])
            first.commit()
            await rig.wait(for: [f0])
            // Only frame 0 ran: frames 1 and 2 are behind the second hold, in flight on the GPU's side too.
            #expect(Array(rig.outcomes.keys) == [f0], "\(layout)")
            #expect(rig.submitter.slots.holders == [nil, f1, f2])
            // Frame 3 takes the slot frame 0 gave back, with fewer instances than that buffer held.
            let f3 = try rig.submit(3, quads: 4)
            #expect(rig.submitter.slots.holders == [f3, f1, f2])
            second.commit()
            await rig.wait(for: [f1, f2, f3])
            #expect(rig.submitter.slots.inFlight == 0)
            // Back to back with nothing held: a slot grown, a frame without instances, a slot shrunk to one.
            let f4 = try rig.submit(4, quads: 200)
            let f5 = try rig.submit(5, quads: 0)
            let f6 = try rig.submit(6, quads: 1)
            #expect(rig.submitter.slots.holders == [f4, f5, f6])
            await rig.wait(for: [f4, f5, f6])
            let all = [f0, f1, f2, f3, f4, f5, f6]
            #expect(all.map(\.value) == Array(0...6))
            for id in all {
                #expect(try rig.drewItsOwn(id), "frame \(id.value) on \(layout)")
            }
            #expect(rig.submitter.slots.inFlight == 0)
        }
    }

    @Test(.requiresGPU) func `E-API-4 a submit while every slot is held is refused with a typed error`() async throws {
        let rig = try await Rig()
        let first = try rig.hold()
        let f0 = try rig.submit(0, quads: 5)
        let second = try rig.hold()
        let f1 = try rig.submit(1, quads: 9)
        let f2 = try rig.submit(2, quads: 2)
        let counters = rig.submitter.backend.counters
        #expect(counters.instances == 2)
        #expect(throws: EngineError.framesInFlight(limit: 3)) { try rig.submit(3, quads: 4) }
        // The refusal comes before the plan: a frame the plan would refuse is refused for the slot.
        let absent = FrameDescription(quads: [Quad(x: 0, y: 0, width: 1, height: 1, texture: "absent")])
        let texture = try rig.texture()
        #expect(throws: EngineError.framesInFlight(limit: 3)) {
            try rig.submitter.submit(absent, into: texture) { _, _ in }
        }
        // Nothing was encoded and nobody lost a slot.
        #expect(rig.submitter.backend.counters == counters)
        #expect(rig.submitter.slots.holders == [f0, f1, f2])
        first.commit()
        await rig.wait(for: [f0])
        // One completion frees one slot, and the refusals took no id.
        let f3 = try rig.submit(3, quads: 4)
        #expect(f3.value == 3)
        #expect(rig.submitter.slots.holders == [f3, f1, f2])
        #expect(throws: EngineError.framesInFlight(limit: 3)) { try rig.submit(4, quads: 7) }
        second.commit()
        await rig.wait(for: [f1, f2, f3])
        for id in [f0, f1, f2, f3] {
            #expect(try rig.drewItsOwn(id), "frame \(id.value)")
        }
        #expect(rig.outcomes.count == 4)
    }

    @Test(.requiresGPU) func `E-API-4 a submit that fails holds no slot`() async throws {
        let rig = try await Rig()
        let gate = try rig.hold()
        let texture = try rig.texture()
        let absent = FrameDescription(quads: [Quad(x: 0, y: 0, width: 1, height: 1, texture: "absent")])
        for _ in 0..<4 {
            // Refused by the plan, and refused after the frame was encoded.
            #expect(throws: EngineError.missingTexture("absent")) {
                try rig.submitter.submit(absent, into: texture) { _, _ in }
            }
            #expect(throws: EngineError.gpuFailure("finish")) {
                try rig.submitter.submit(Self.frame(0, quads: 3), into: texture) { _, _ throws(EngineError) in throw .gpuFailure("finish") }
            }
        }
        #expect(rig.submitter.slots.inFlight == 0)
        // Exactly three are accepted, with the first three ids, and the fourth is one too many.
        let ids = try [4, 1, 6].enumerated().map { try rig.submit($0.offset, quads: $0.element) }
        #expect(ids.map(\.value) == [0, 1, 2])
        #expect(rig.submitter.slots.holders == [ids[0], ids[1], ids[2]])
        #expect(throws: EngineError.framesInFlight(limit: 3)) { try rig.submit(3, quads: 1) }
        gate.commit()
        await rig.wait(for: ids)
        for id in ids {
            #expect(try rig.drewItsOwn(id), "frame \(id.value)")
        }
    }

    @Test(.requiresGPU) func `E-API-4 a target of another format is refused before any GPU work`() async throws {
        let rig = try await Rig()
        let counters = rig.submitter.backend.counters
        let other = try rig.texture(.rgba8Unorm)
        #expect(throws: EngineError.gpuFailure("target: pixel format 70 is not the drawable's")) {
            try rig.submitter.submit(Self.frame(0, quads: 3), into: other) { _, _ in }
        }
        #expect(rig.submitter.backend.counters == counters)
        #expect(rig.submitter.slots.inFlight == 0)
        let id = try rig.submit(0, quads: 3)
        #expect(id.value == 0)
        await rig.wait(for: [id])
        #expect(try rig.drewItsOwn(id))
    }

    @Test(.requiresGPU) func `E-API-4 control a ring that reuses a slot in flight draws the later frame`() async throws {
        let rig = try await Rig()
        rig.submitter.reusesSlotsInFlight = true
        let gate = try rig.hold()
        // The fourth frame takes the first one's turn again, and its instances fit the buffer the first still reads.
        let ids = try [5, 9, 2, 5].enumerated().map { try rig.submit($0.offset, quads: $0.element) }
        #expect(rig.submitter.slots.holders == [ids[3], ids[1], ids[2]])
        gate.commit()
        await rig.wait(for: ids)
        let broken = try rig.image(ids[0])
        let control = try GoldenCheck.control(
            broken, against: #require(rig.expected[ids[0]]), tier: .nearExact(.exact),
            breaking: "the fourth frame written into the slot the first frame in flight still holds")
        #expect(control.passed, "\(control.summary)")
        // What the first frame drew: the fourth frame's quads, over its own clear colour.
        #expect(try matchesExactly(broken, Self.image(3, quads: 5, over: 0)))
        for id in ids.dropFirst() {
            #expect(try rig.drewItsOwn(id), "frame \(id.value)")
        }
        // The same four submits on the ring as it is: the fourth is refused.
        rig.submitter.reusesSlotsInFlight = false
        let again = try rig.hold()
        let kept = try [5, 9, 2].enumerated().map { try rig.submit($0.offset, quads: $0.element) }
        #expect(throws: EngineError.framesInFlight(limit: 3)) { try rig.submit(3, quads: 5) }
        again.commit()
        await rig.wait(for: kept)
        for id in kept {
            #expect(try rig.drewItsOwn(id), "frame \(id.value)")
        }
    }

    // MARK: E-API-4, the ring's growth (HE-161)

    static let zoomTarget = RenderTarget(width: 320, height: 240, format: .bgra8Unorm)

    /// The zoom-out of E-API-4: the terraced 256x256 retained layer, centred, the camera's scale falling
    /// geometrically from 1 to the minimum scale of a 4,000-tile budget at 320x240 over 120 frames.
    static func zoomOut() throws -> [FrameDescription] {
        let snapshot = try LayerPlanTests.terraced()
        let projection = try CorpusProjection.diamond48x28.grid()
        let minimum = try projection.minimumScale(visibleTileBudget: 4000, viewWidth: 320, viewHeight: 240, padding: GridPadding(maxHeight: 3))
        #expect(minimum < 1)
        let centre = projection.worldPoint(of: GridPoint(i: 128, j: 128))
        return try (0..<120).map { (n: Int) throws -> FrameDescription in
            let scale = n == 119 ? minimum : pow(minimum, Double(n) / 119)
            let camera = try Camera(scale: scale, translation: ViewPoint(x: 160 - centre.x * scale, y: 120 - centre.y * scale))
            return FrameDescription(projection: projection, tileLayers: [snapshot], camera: camera)
        }
    }

    /// The geometric bound on the zoom-out's allocations, from the frames' own instance bytes: frame n takes slot
    /// n % 3 (three in flight per round), and each slot allocates at most 1 + ceil(log1.5(largest / first)) times.
    /// -> k and the largest need of each slot.
    static func allocationBound(_ frames: [FrameDescription]) throws -> (k: Int, largest: [Int]) {
        let bytes = try frames.map { try LayerCacheTests.plan($0, cache: nil, target: zoomTarget, recording: false).instanceBytes }
        var k = 0
        var largest: [Int] = []
        for slot in 0..<FrameLoop.maximumInFlight {
            let needs = stride(from: slot, to: bytes.count, by: FrameLoop.maximumInFlight).map { bytes[$0] }
            let first = try #require(needs.first { $0 > 0 })
            let most = try #require(needs.max())
            // The need rises on the way out: what makes the exact-length ring allocate on most frames.
            #expect(most > first * 10, "slot \(slot): \(first) to \(most)")
            k += FrameSlotsTests.growthBound(first: first, largest: most)
            largest.append(most)
        }
        return (k, largest)
    }

    /// Submits `frames` three at a time and waits for each round, so frame n takes slot n % 3.
    static func run(_ frames: [FrameDescription], on rig: Rig) async throws {
        let texture = try rig.texture(size: zoomTarget)
        for round in stride(from: 0, to: frames.count, by: FrameLoop.maximumInFlight) {
            let ids = try frames[round..<min(round + FrameLoop.maximumInFlight, frames.count)].map {
                try rig.submitter.submit($0, into: texture) { _, _ in }
            }
            #expect(rig.submitter.slots.holders == ids.map { Optional($0) })
            await rig.wait(for: ids)
        }
        #expect(rig.outcomes.count == frames.count && rig.outcomes.values.allSatisfy { $0 == .completed })
    }

    @Test(.requiresGPU) func `Perf E-API-4 a zoom-out over 120 frames allocates at most k instance buffers`() async throws {
        let frames = try Self.zoomOut()
        let bound = try Self.allocationBound(frames)
        let rig = try await Rig()
        #expect(rig.submitter.instanceBufferAllocations == 0)
        try await Self.run(frames, on: rig)
        let allocations = rig.submitter.instanceBufferAllocations
        #expect(allocations <= bound.k, "\(allocations) allocations, k \(bound.k)")
        #expect(allocations >= FrameLoop.maximumInFlight)
        // Every slot holds its largest frame, and less than half again more than it.
        for (length, most) in zip(rig.submitter.ringLengths, bound.largest) {
            #expect(length >= most && length * 2 < most * 3, "\(length) for \(most)")
        }
        print("PERF ring.instance_allocations_zoom_out_120 \(allocations) buffers count")
    }

    @Test(.requiresGPU) func `E-API-4 control exact-length growth allocates more than k on the zoom-out`() async throws {
        let frames = try Self.zoomOut()
        let bound = try Self.allocationBound(frames)
        let rig = try await Rig()
        rig.submitter.growsExactly = true
        try await Self.run(frames, on: rig)
        let allocations = rig.submitter.instanceBufferAllocations
        // Today's ring, each buffer exactly the need: the bound catches it.
        #expect(allocations > bound.k, "\(allocations) allocations, k \(bound.k)")
        #expect(zip(rig.submitter.ringLengths, bound.largest).allSatisfy { $0 == $1 })
    }

    /// `count` red quads of one pixel, all at the origin.
    static func stack(_ count: Int) -> FrameDescription {
        FrameDescription(quads: Array(repeating: Quad(x: 0, y: 0, width: 1, height: 1, color: RGBA8(255, 0, 0)), count: count))
    }

    @Test(.requiresGPU) func `E-API-4 a slot's buffer never shrinks and grows at the boundary`() async throws {
        let rig = try await Rig()
        let usage = rig.submitter.textures.usage
        let texture = try rig.texture()
        let instance = 128
        for count in [1, 200, 201, 300, 301] {
            let bytes = try LayerCacheTests.plan(Self.stack(count), cache: nil, target: Self.target, recording: false).instanceBytes
            #expect(bytes == count * instance, "\(count) quads")
        }
        // One frame at a time, each on slot 0: -> the ring's allocations and slot 0's length after it.
        func submit(_ count: Int) async throws -> (allocations: Int, length: Int) {
            let id = try rig.submitter.submit(Self.stack(count), into: texture) { _, _ in }
            #expect(rig.submitter.slots.holders == [id, nil, nil])
            await rig.wait(for: [id])
            return (rig.submitter.instanceBufferAllocations, rig.submitter.ringLengths[0])
        }
        #expect(rig.submitter.ringLengths == [0, 0, 0])
        // The first buffer is the need.
        #expect(try await submit(200) == (1, 200 * instance))
        // Fewer, none, and the same again: nothing allocated, nothing shrunk.
        #expect(try await submit(1) == (1, 200 * instance))
        #expect(try await submit(0) == (1, 200 * instance))
        #expect(try await submit(200) == (1, 200 * instance))
        // One instance more: half again.
        #expect(try await submit(201) == (2, 300 * instance))
        // Exactly what it holds: nothing; one more: half again of that.
        #expect(try await submit(300) == (2, 300 * instance))
        #expect(try await submit(301) == (3, 450 * instance))
        #expect(rig.submitter.ringLengths == [450 * instance, 0, 0])
        // Instance buffers are not texture memory (E-MEM-1): the library's usage is what it was.
        #expect(rig.submitter.textures.usage == usage)
        #expect(rig.outcomes.values.allSatisfy { $0 == .completed })
    }
}
