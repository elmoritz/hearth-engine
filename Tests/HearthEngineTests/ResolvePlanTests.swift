import Foundation
@testable import HearthEngine
import HearthHarness
import Testing

/// What a plan costs per quad (E-BATCH-6): one lookup by name per textured fill, none after, no allocation per
/// quad, and the use of a texture recorded from the slots the plan marked.
struct ResolvePlanTests {
    static let target = RenderTarget(width: 64, height: 64)
    static let regions = [TextureRegion(name: "left", x: 0, y: 0, width: 8, height: 8), TextureRegion(name: "right", x: 8, y: 0, width: 8, height: 8)]
    static let table = TextureTable.testing(
        resident: ["a texture with a long name": (16, 8), "b": (16, 16), "sheet": (32, 8)],
        regions: ["a texture with a long name": regions], nonResident: ["pending"])

    /// A frame of `count` things of every kind the plan handles: textured and region quads, colours, a quad
    /// without area, and sprites with slots, inserts, a turned layer, a cell, a faded layer and an order key.
    static func frame(_ count: Int) -> FrameDescription {
        var frame = FrameDescription()
        for index in 0..<count {
            let x = Float(index % 48)
            switch index % 4 {
            case 0: frame.quads.append(Quad(x: x, y: 0, width: 8, height: 8, texture: "b"))
            case 1: frame.quads.append(Quad(x: x, y: 8, width: 8, height: 8, texture: "a texture with a long name", region: index % 8 == 1 ? "left" : "right"))
            case 2: frame.quads.append(Quad(x: x, y: 16, width: index % 3 == 0 ? 0 : 8, height: 8, texture: "pending"))
            default: frame.quads.append(Quad(x: x, y: 24, width: 8, height: 8, color: .red))
            }
            frame.sprites.append(Sprite(
                rect: PixelRect(x: x, y: 32, width: 8, height: 8),
                stack: [
                    .layer(SpriteLayer(fill: .texture("b"), pose: .turned(degrees: Float(index), pivot: CanvasPoint(x: 4, y: 4)))), .slot("trim"),
                    .layer(SpriteLayer(fill: .texture("sheet"), pose: .cell(column: index % 4, count: 4))),
                    .layer(SpriteLayer(fill: .region("a texture with a long name", "left", .linear), kind: .glow, intensity: index % 2 == 0 ? 0 : 0.5)),
                ],
                inserts: [Sprite.Insert(slot: "trim", layer: SpriteLayer(fill: .color(.green)))],
                mirrorAxis: index % 5 == 0 ? 4 : nil, order: index % 2 == 0 ? SpriteOrder(depth: Float(index % 7), id: index) : nil))
        }
        return frame
    }

    static func plan(_ frame: FrameDescription) throws(EngineError) -> FramePlan {
        try FramePlan(frame: frame, target: target, options: RenderOptions(), table: table)
    }

    @Test func `Perf E-BATCH-6 one lookup per textured fill and none after the resolve step`() throws {
        let frame = Self.frame(1000)
        let plan = try Self.plan(frame)
        // Counted from the description: every fill that names a texture, drawn or not, and every region fill of a
        // resident page that reaches the plan.
        var textured = 0
        var regioned = 0
        func count(_ fill: Quad.Fill, drawn: Bool) {
            switch fill {
            case .color: break
            case .texture: textured += 1
            case .region:
                textured += 1
                if drawn { regioned += 1 }
            }
        }
        for quad in frame.quads { count(quad.fill, drawn: quad.rect.width > 0) }
        for sprite in frame.sprites {
            for layer in try sprite.resolvedLayers() { count(layer.fill, drawn: layer.intensity > 0) }
        }
        #expect(textured == 3750 && regioned == 750)
        #expect(plan.stats == FramePlan.Stats(idLookups: textured, regionLookups: regioned))
        print("PERF plan.id_lookups_per_textured_quad \(plan.stats.idLookups / textured) lookups count")
        print("PERF plan.region_lookups_per_region_quad \(plan.stats.regionLookups / regioned) lookups count")
        #expect(plan.stats.idLookups % textured == 0 && plan.stats.regionLookups % regioned == 0)
        // After the resolve step a draw and an instance are plain values: no id, no name, nothing to hash or retain.
        #expect(_isPOD(FramePlan.Draw.self) && _isPOD(FramePlan.Placement.self) && _isPOD(FramePlan.Instance.self) && _isPOD(FramePlan.SpriteSpan.self))
        let sets: [[Int]] = plan.batches.map(\.textures)
        #expect(sets.allSatisfy { $0.allSatisfy(plan.table.slots.indices.contains) })
        #if os(macOS)
            // The lookups by name have one call site each in the plan, and the back end has none.
            let source = try Repo.read("Sources/HearthEngine/FramePlan.swift")
            #expect(source.components(separatedBy: "table.lookup(").count == 2)
            #expect(source.components(separatedBy: "table.index[").count == 2)
            #expect(source.components(separatedBy: ".regions[").count == 2)
            for path in ["Sources/HearthEngine/GPU/MetalBackend.swift", "Sources/HearthEngine/GPU/MetalFrameSubmitter.swift"] {
                let backend = try Repo.read(path)
                for word in ["TextureID", ".lookup(", ".index[", ".regions[", "String("] {
                    #expect(!backend.contains(word), "\(path) names \(word)")
                }
            }
        #endif
    }

    @Test func `Perf E-BATCH-6 planning allocates nothing per quad`() throws {
        let (small, large) = (Self.frame(1000), Self.frame(2000))
        // Once unmeasured, so that whatever the runtime sets up on first use is not counted.
        _ = try Self.plan(small)
        var drawn = [Int]()
        func allocations(_ frame: FrameDescription) throws -> Int {
            var count = 0
            let measured = try AllocationCounter.count {
                let plan = try Self.plan(frame)
                count = plan.draws.count
            }
            drawn.append(count)
            return try #require(measured, "this runtime has no allocation hook")
        }
        let first = try allocations(small)
        let second = try allocations(large)
        let third = try allocations(small)
        #expect(drawn == [4250, 8500, 4250])
        // A handful per frame (the plan's arrays, the bit set, the order), and not one more for twice the quads.
        #expect(first == second && first == third, "\(first), \(second), \(third)")
        #expect(first > 0 && first < 32)
        print("PERF plan.allocations_per_1000_quads \(second - first) allocations count")
        print("PERF plan.allocations_per_frame \(first) allocations count")
        // The counter counts: an array per quad is seen.
        let control = try #require(AllocationCounter.count {
            var kept = [[Float]]()
            kept.reserveCapacity(1000)
            for index in 0..<1000 { kept.append([Float(index), 1, 2, 3]) }
            #expect(kept.count == 1000)
        })
        #expect(control >= 1000)
        // And the list form of a sprite's layers, which the plan no longer builds, costs one each.
        let lists = try #require(try AllocationCounter.count {
            for sprite in small.sprites { _ = try sprite.checkedLayers() }
        })
        #expect(lists >= 1000)
    }

    @Test func `E-BATCH-6 use is recorded for what a frame names, drawn or not`() async throws {
        let (library, _) = TextureLibrary.fake()
        for id in ["faded", "flat", "hidden", "drawn", "glow", "idle"] {
            _ = try await library.load(TextureID(id), from: try TextureLibraryTests.flat(.red))
        }
        let rect = PixelRect(x: 0, y: 0, width: 4, height: 4)
        let frame = FrameDescription(
            quads: [Quad(x: 0, y: 0, width: 0, height: 4, texture: "flat"), Quad(x: 0, y: 0, width: 4, height: 4, texture: "drawn")],
            sprites: [
                // A layer faded out, a sprite without area, a glow under a silhouette: named, not drawn.
                Sprite(rect: rect, layers: [SpriteLayer(fill: .texture("faded"), intensity: 0), SpriteLayer(fill: .color(.red))]),
                Sprite(rect: PixelRect(x: 0, y: 0, width: 4, height: 0), layers: [SpriteLayer(fill: .region("hidden", "none", .linear))]),
                Sprite(rect: rect, layers: [SpriteLayer(fill: .texture("glow"), kind: .glow)], mode: .silhouette(.blue)),
                // An id nobody knows in a layer that is absent: nothing is drawn, so nothing is refused.
                Sprite(rect: rect, layers: [SpriteLayer(fill: .texture("nowhere"))], alpha: 0),
                Sprite(rect: PixelRect(x: 0, y: 0, width: 0, height: 0), layers: [SpriteLayer(fill: .texture("nowhere"))]),
            ])
        // An earlier frame drew "idle", so a warning may take it once a frame leaves it out (a page no frame has
        // named is kept whatever the last frame held: E-MEM-6).
        _ = library.pin(naming: ["idle"])
        let table = library.pin()
        let plan = try FramePlan(frame: frame, target: Self.target, options: RenderOptions(), table: table)
        #expect(plan.draws.count == 2 && plan.usedIDs == ["flat", "drawn", "faded", "hidden", "glow"])
        #expect(plan.stats == FramePlan.Stats(idLookups: 7, regionLookups: 0))
        // Nothing is recorded until the plan is: a pin alone changes nothing.
        #expect(library.registry.lastUsed == ["idle"])
        library.recordUse(plan.used, of: table)
        #expect(library.registry.lastUsed == ["flat", "drawn", "faded", "hidden", "glow"])
        _ = library.purge(.unused)
        for id in ["faded", "flat", "hidden", "drawn", "glow"] {
            #expect(library.info(TextureID(id)) != nil, "\(id)")
        }
        #expect(library.info("idle") == nil && library.usage.residentCount == 5)
        // A known page that is not resident is in use too, and still listed.
        let later = library.pin()
        let again = try FramePlan(frame: FrameDescription(quads: [Quad(x: 0, y: 0, width: 4, height: 4, texture: "idle")]), target: Self.target, options: RenderOptions(), table: later)
        #expect(again.draws.isEmpty && again.nonResident == ["idle"] && again.usedIDs == ["idle"])
        // The unknown id is still refused where it would draw.
        #expect(throws: EngineError.missingTexture("nowhere")) {
            try FramePlan(frame: FrameDescription(sprites: [Sprite(rect: rect, layers: [SpriteLayer(fill: .texture("nowhere"))])]), target: Self.target, options: RenderOptions(), table: later)
        }
    }

    @Test func `E-BATCH-6 use recorded against the table it was pinned from`() async throws {
        let (library, _) = TextureLibrary.fake()
        // 70 ids, so the set has a second word; names sort as numbers.
        let ids = (0..<70).map { TextureID(String(format: "t%02d", $0)) }
        for id in ids {
            _ = try await library.load(id, from: try TextureLibraryTests.flat(.red))
        }
        // An earlier frame drew all 70, so a warning takes the ones the frame below leaves out (E-MEM-6).
        _ = library.pin(naming: Set(ids))
        let pinned = library.pin()
        #expect(pinned.ids == ids && pinned.slots.count == 70)
        var used = SlotSet(count: 70)
        for slot in [0, 5, 63, 64, 69] { used.insert(slot) }
        #expect(used.slots == [0, 5, 63, 64, 69] && used.words.count == 2)
        // Between the pin and the record the table changes: an id that sorts before all others arrives, and
        // every slot number now means the id before.
        _ = try await library.load("a first", from: try TextureLibraryTests.flat(.red))
        #expect(library.pin().ids.count == 71 && library.pin().ids[5] == ids[4])
        library.recordUse(used, of: pinned)
        // The slots are the pinned table's: the ids it had there, not the ones a later table has.
        #expect(library.registry.lastUsed == [ids[0], ids[5], ids[63], ids[64], ids[69]])
        _ = library.purge(.unused)
        // The five the frame named, and the page that landed after the pin, which no frame has named.
        #expect(library.usage.residentCount == 6 && library.info("a first") != nil)
        #expect([0, 5, 63, 64, 69].allSatisfy { library.info(ids[$0]) != nil })
        // The most recent use is the last to be evicted when room is needed.
        let (small, _) = TextureLibrary.fake(budget: 64 * 2)
        for id in ["x", "y"] { _ = try await small.load(TextureID(id), from: try TextureLibraryTests.flat(.red)) }
        let table = small.pin()
        small.recordUse(table.slots(of: ["x"]), of: table)
        _ = try await small.load("z", from: try TextureLibraryTests.flat(.red))
        #expect(small.info("x") != nil && small.info("y") == nil && small.info("z") != nil)
        // An empty table, an empty set, a slot the table does not have: nothing is recorded and nothing traps.
        let (empty, _) = TextureLibrary.fake()
        empty.recordUse(SlotSet(count: 0), of: .empty)
        var stray = SlotSet(count: 3)
        stray.insert(2)
        empty.recordUse(stray, of: .empty)
        #expect(empty.registry.lastUsed.isEmpty)
        var set = SlotSet(count: 3)
        for slot in [-1, 64, 1000, Int.max, Int.min] { set.insert(slot) }
        #expect(set.slots.isEmpty && set == SlotSet(count: 3) && SlotSet(count: 0).words.isEmpty && SlotSet(count: -4).words.isEmpty)
        set.insert(2)
        set.insert(63)
        #expect(set.contains(2) && set.contains(63) && !set.contains(1) && !set.contains(-1) && !set.contains(64) && set.slots == [2, 63])
        #expect(SlotSet(count: 64).words.count == 1 && SlotSet(count: 65).words.count == 2 && SlotSet(count: 1).words.count == 1)
    }

    @Test func `E-BATCH-6 an id unloaded between the pin and the record is not recorded`() async throws {
        let (library, _) = TextureLibrary.fake()
        for id in ["a", "b", "c"] {
            _ = try await library.load(TextureID(id), from: try TextureLibraryTests.flat(.red))
        }
        // An earlier frame drew all three.
        _ = library.pin(naming: ["a", "b", "c"])
        let pinned = library.pin()
        let used = pinned.slots(of: ["a", "b"])
        library.unload("a")
        library.recordUse(used, of: pinned)
        // The pinned table still names it; the registry no longer holds it, so only the other is in use.
        #expect(pinned.index["a"] != nil && library.registry.lastUsed == ["b"])
        // The name loaded again is another texture, which no frame has named: not in the last frame's set, and
        // kept by a purge of the unused as any page is that no frame has named (E-MEM-6). The purge takes the
        // one the frame did not name and keeps the one it did.
        _ = try await library.load("a", from: try TextureLibraryTests.flat(.blue))
        #expect(library.usage.residentCount == 3 && library.registry.lastUsed == ["b"])
        #expect(library.registry.entries["a"]?.named == false)
        #expect(library.purge(.unused) == 64)
        #expect(library.info("a") != nil && library.info("b") != nil && library.info("c") == nil && library.usage.residentCount == 2)
        // Every used id unloaded: nothing is in use, and the purge takes what is left.
        let again = library.pin()
        library.unload("b")
        library.recordUse(again.slots(of: ["b"]), of: again)
        #expect(library.registry.lastUsed.isEmpty)
    }

    @Test func `E-BATCH-6 a sprite with slots is checked and then walked in place and builds no array`() throws {
        var random = SplitMix64(seed: 0xBA7C_6001)
        let names = ["a", "b", "c"]
        for _ in 0..<1000 {
            // Slots in any place, several inserts per slot or none, in any order.
            var stack = [Sprite.Element]()
            var declared = names.shuffled(using: &random).prefix(Int.random(in: 0...3, using: &random))
            for index in 0..<Int.random(in: 0...6, using: &random) {
                if !declared.isEmpty, Bool.random(using: &random) { stack.append(.slot(declared.removeFirst())) }
                stack.append(.layer(SpriteLayer(fill: .color(RGBA8(UInt8(index), 0, 0)))))
            }
            for name in declared { stack.append(.slot(name)) }
            let slots = stack.compactMap { if case .slot(let name) = $0 { name } else { nil } }
            let inserts = slots.isEmpty ? [] : (0..<Int.random(in: 0...5, using: &random)).map { index in
                Sprite.Insert(slot: slots[Int.random(in: 0..<slots.count, using: &random)], layer: SpriteLayer(fill: .color(RGBA8(0, UInt8(index), 1))))
            }
            let sprite = Sprite(rect: PixelRect(x: 0, y: 0, width: 4, height: 4), stack: stack, inserts: inserts)
            // The reference walk is the tests' own, written out apart from the engine's.
            let expected = SpriteReference.layers(of: sprite)
            var walked = [SpriteLayer]()
            sprite.eachLayer { walked.append($0) }
            #expect(walked == expected && walked.count == stack.count - slots.count + inserts.count)
            #expect(try sprite.resolvedLayers() == expected)
            #expect(try sprite.checkedLayers() == expected)
            let plan = try FramePlan(frame: FrameDescription(sprites: [sprite]), target: Self.target, options: RenderOptions(), table: .empty)
            #expect(plan.draws.map(\.source) == expected.map { FramePlan.Source.color(Self.color($0)) })
            #expect(plan.sprites == [FramePlan.SpriteSpan(sprite: 0, draws: 0..<expected.count)])
        }
        // The walk stops where its body throws, and an insert for an undeclared slot is not visited.
        struct Stop: Error {}
        let three = Sprite(rect: PixelRect(x: 0, y: 0, width: 4, height: 4), stack: [.layer(SpriteLayer(fill: .color(.red))), .slot("s"), .layer(SpriteLayer(fill: .color(.blue)))], inserts: [Sprite.Insert(slot: "s", layer: SpriteLayer(fill: .color(.green))), Sprite.Insert(slot: "t", layer: SpriteLayer(fill: .color(.white)))])
        var seen = 0
        #expect(throws: Stop.self) {
            try three.eachLayer { (_) throws(Stop) in
                seen += 1
                if seen == 2 { throw Stop() }
            }
        }
        #expect(seen == 2)
        var all = [Quad.Fill]()
        three.eachLayer { all.append($0.fill) }
        #expect(all == [.color(.red), .color(.green), .color(.blue)])
        #expect(throws: SpriteFault.unknownSlot("t")) { try three.checkSlots() }
        // A slot declared twice is refused before a stray insert, wherever the second declaration is.
        let twice = Sprite(rect: three.rect, stack: [.slot("s"), .layer(SpriteLayer(fill: .color(.red))), .slot("u"), .slot("s")], inserts: three.inserts)
        #expect(throws: SpriteFault.duplicateSlot("s")) { try twice.checkSlots() }
        #expect(throws: SpriteFault.duplicateSlot("s")) { try twice.check() }
    }

    static func color(_ layer: SpriteLayer) -> RGBA8 {
        if case .color(let color) = layer.fill { color } else { .clear }
    }
}
