import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// Traces written by hand, as text: the reader's and the converter's tests share them.
enum TraceText {
    /// A mover as the trace lists it: `[id, kind, x, y, h, facing]`.
    typealias Row = [Int]

    static let kinds = ["a", "b", "c", "d"]

    /// Two frames, three movers, on 60000 units per tile. Kind `d` is listed and never used; kind `b` is used in
    /// the second frame only. Mover 6 is in both frames, one unit further east in the second.
    static let frames: [(tick: Int, movers: [Row])] = [
        (10, [[5, 2, 780_000, 244_000, 120_000, 0], [6, 0, -30_000, 0, 90_000, 7]]),
        (11, [[6, 0, -29_999, 0, 90_000, 7], [9, 1, 60_000, 120_000, 0, 3]]),
    ]

    static func json(_ kinds: [String]) -> String {
        "[" + kinds.map { "\"\($0)\"" }.joined(separator: ",") + "]"
    }

    /// Frames in the writer's layout: one mover per line.
    static func json(_ frames: [(tick: Int, movers: [Row])]) -> String {
        let listed = frames.map { frame in
            let movers = frame.movers.map { "[" + $0.map(String.init).joined(separator: ",") + "]" }
            return "{\"tick\":\(frame.tick),\"movers\":[\n" + movers.joined(separator: ",\n") + "\n]}"
        }
        return "[\n" + listed.joined(separator: ",\n") + "\n]"
    }

    /// A trace's text from its top-level members, each a JSON text, in the writer's order. `changes` replaces a
    /// member's text, leaves a member out (`nil`) or adds one the format does not hold.
    static func trace(
        _ changes: [String: String?] = [:], kinds: [String] = kinds, frames: [(tick: Int, movers: [Row])] = frames
    ) -> String {
        var members: [(key: String, value: String)] = [
            ("version", "1"), ("ticksPerSecond", "30"), ("unitsPerTile", "60000"), ("seed", "7"), ("wave", "3"),
            ("kinds", json(kinds)), ("frames", json(frames)),
        ]
        for (key, change) in changes.sorted(by: { $0.key < $1.key }) {
            members.removeAll { $0.key == key }
            if let change { members.append((key, change)) }
        }
        return "{" + members.map { "\"\($0.key)\":\($0.value)" }.joined(separator: ",\n") + "}"
    }

    static func read(_ text: String) throws(MoverTraceFault) -> MoverTrace {
        try MoverTrace(data: Data(text.utf8))
    }

    /// What the reader refuses `text` with; `nil` when it reads.
    static func fault(_ text: String) -> MoverTraceFault? {
        do throws(MoverTraceFault) {
            _ = try read(text)
            return nil
        } catch {
            return error
        }
    }

    /// The path of the `invalidField` the reader refuses `text` with.
    static func invalidPath(_ text: String) -> String? {
        if case .invalidField(let path, _) = fault(text) { return path }
        return nil
    }

    /// A trace of one frame at tick 0 holding `movers`.
    static func one(_ movers: [Row], kinds: [String] = kinds, _ changes: [String: String?] = [:]) -> String {
        trace(changes, kinds: kinds, frames: [(0, movers)])
    }
}

/// E-TRACE-1: the reader of a mover trace, on traces written by hand.
@Suite struct MoverTraceTests {
    @Test func `E-TRACE-1 a hand-written trace reads as written`() throws {
        let trace = try TraceText.read(TraceText.trace())
        #expect(trace.ticksPerSecond == 30)
        #expect(trace.unitsPerTile == 60000)
        #expect(trace.seed == 7)
        #expect(trace.wave == 3)
        #expect(trace.kinds == ["a", "b", "c", "d"])
        #expect(trace.frames.map(\.tick) == [10, 11])
        #expect(trace.frames.map(\.movers.count) == [2, 2])
        let first = trace.frames[0].movers[0]
        let numbers: [Int] = [first.id, first.kind, first.x, first.y, first.h, first.facing]
        #expect(numbers == [5, 2, 780_000, 244_000, 120_000, 0])
        // Every mover, in the order given: each of the six numbers lands in its own field.
        for (frame, written) in zip(trace.frames, TraceText.frames) {
            #expect(frame.movers.map { [$0.id, $0.kind, $0.x, $0.y, $0.h, $0.facing] } == written.movers)
        }
        #expect(MoverTrace.version == 1)
        #expect(MoverTrace.facings == 8)
    }

    @Test func `E-TRACE-1 any layout and key order reads`() throws {
        let written = try TraceText.read(TraceText.trace())
        let respelled = """
            { "frames" : [ { "movers" : [ [ 5 , 2 , 780000 , 244000 , 120000 , 0 ] , [6,0,-30000,0,90000,7] ] , "tick" : 10 },
              {"tick":11,"movers":[[6,0,-29999,0,90000,7],[9,1,60000,120000,0,3]]} ],
              "kinds" : ["a","b","c","d"], "wave": 3, "seed": 7,
              "unitsPerTile": 60000, "ticksPerSecond": 30, "version": 1 }
            """
        #expect(try TraceText.read(respelled) == written)
        // Equality is of the content: another seed is another trace.
        #expect(try TraceText.read(TraceText.trace(["seed": "8"])) != written)
    }

    @Test func `E-TRACE-1 another version is refused before the rest is read`() {
        for version in [0, 2, -1, 10] {
            // Alone, with everything else missing.
            #expect(TraceText.fault("{\"version\":\(version)}") == .unsupportedVersion(version))
            // With the rest of a good trace.
            #expect(TraceText.fault(TraceText.trace(["version": "\(version)"])) == .unsupportedVersion(version))
            // With the rest wrong in every way the reader refuses: the version is still what is named.
            let wrong = "{\"version\":\(version),\"ticksPerSecond\":0,\"kinds\":7,\"frames\":[{\"tick\":\"x\"}],\"extra\":true}"
            #expect(TraceText.fault(wrong) == .unsupportedVersion(version))
        }
        // The version itself has to be there and be an integer before it can be another one.
        #expect(TraceText.fault("{}") == .missingField("version"))
        #expect(TraceText.invalidPath(TraceText.trace(["version": "\"1\""])) == "version")
        #expect(TraceText.invalidPath(TraceText.trace(["version": "1.0"])) == "version")
    }

    @Test func `E-TRACE-1 a missing field is refused with its path`() {
        for key in ["ticksPerSecond", "unitsPerTile", "seed", "wave", "kinds", "frames"] {
            #expect(TraceText.fault(TraceText.trace([key: nil])) == .missingField(key), "\(key)")
        }
        #expect(TraceText.fault(TraceText.trace(["version": nil])) == .missingField("version"))
        #expect(TraceText.fault(TraceText.trace(["frames": "[{\"movers\":[]}]"])) == .missingField("frames[0].tick"))
        #expect(TraceText.fault(TraceText.trace(["frames": "[{\"tick\":1,\"movers\":[]},{\"tick\":2}]"])) == .missingField("frames[1].movers"))
        // A mover of fewer than six numbers: the first one that is not there is named.
        let whole = [4, 1, 100, 200, 300, 5]
        for count in 0..<6 {
            let text = TraceText.one([[1, 0, 0, 0, 0, 0], Array(whole.prefix(count))])
            #expect(TraceText.fault(text) == .missingField("frames[0].movers[1][\(count)]"), "\(count) numbers")
        }
        #expect(TraceText.fault(TraceText.one([whole])) == nil)
    }

    @Test func `E-TRACE-1 a kind outside the list is refused`() {
        #expect(TraceText.fault(TraceText.one([[1, 0, 0, 0, 0, 0], [2, 4, 0, 0, 0, 0]])) == .kindOutOfRange(frame: 0, mover: 1, kind: 4, kinds: 4))
        #expect(TraceText.fault(TraceText.one([[1, -1, 0, 0, 0, 0]])) == .kindOutOfRange(frame: 0, mover: 0, kind: -1, kinds: 4))
        #expect(TraceText.fault(TraceText.one([[1, 0, 0, 0, 0, 0]], kinds: [])) == .kindOutOfRange(frame: 0, mover: 0, kind: 0, kinds: 0))
        // The frame is named too.
        let second = TraceText.trace(frames: [(3, [[1, 3, 0, 0, 0, 0]]), (4, [[1, 3, 0, 0, 0, 0], [2, 3, 0, 0, 0, 0], [3, 9, 0, 0, 0, 0]])])
        #expect(TraceText.fault(second) == .kindOutOfRange(frame: 1, mover: 2, kind: 9, kinds: 4))
    }

    @Test func `E-TRACE-1 a tick that does not follow is refused`() {
        func ticks(_ ticks: [Int]) -> MoverTraceFault? {
            TraceText.fault(TraceText.trace(frames: ticks.map { ($0, []) }))
        }
        #expect(ticks([5, 6, 7]) == nil)
        #expect(ticks([5, 7]) == .tickNotConsecutive(frame: 1, tick: 7, after: 5))
        #expect(ticks([5, 5]) == .tickNotConsecutive(frame: 1, tick: 5, after: 5))
        #expect(ticks([5, 4]) == .tickNotConsecutive(frame: 1, tick: 4, after: 5))
        #expect(ticks([5, 6, 8]) == .tickNotConsecutive(frame: 2, tick: 8, after: 6))
        #expect(ticks([-2, -1, 0, 1]) == nil)
        // At the ends of Int the step wraps to 1 and is still not the next tick; nothing traps.
        #expect(ticks([Int.max, Int.min]) == .tickNotConsecutive(frame: 1, tick: Int.min, after: Int.max))
        #expect(ticks([Int.min, Int.max]) == .tickNotConsecutive(frame: 1, tick: Int.max, after: Int.min))
        #expect(ticks([Int.max - 1, Int.max]) == nil)
    }

    @Test func `E-TRACE-1 a facing outside the eight is refused`() {
        #expect(TraceText.fault(TraceText.one([[1, 0, 0, 0, 0, 7], [2, 0, 0, 0, 0, 8]])) == .facingOutOfRange(frame: 0, mover: 1, facing: 8))
        #expect(TraceText.fault(TraceText.one([[1, 0, 0, 0, 0, -1]])) == .facingOutOfRange(frame: 0, mover: 0, facing: -1))
    }

    @Test func `E-TRACE-1 a mover id twice in a frame is refused`() {
        #expect(TraceText.fault(TraceText.one([[7, 0, 0, 0, 0, 0], [8, 0, 0, 0, 0, 0], [7, 1, 5, 5, 5, 5]])) == .duplicateMover(frame: 0, id: 7))
        let later = TraceText.trace(frames: [(1, [[7, 0, 0, 0, 0, 0]]), (2, [[3, 0, 0, 0, 0, 0], [3, 0, 0, 0, 0, 0]])])
        #expect(TraceText.fault(later) == .duplicateMover(frame: 1, id: 3))
        // One mover in two frames is what an id is for.
        #expect(TraceText.fault(TraceText.trace(frames: [(1, [[7, 0, 0, 0, 0, 0]]), (2, [[7, 0, 0, 0, 0, 0]])])) == nil)
    }

    @Test func `E-TRACE-1 bytes that are not JSON are refused`() {
        func notJSON(_ data: Data) -> Bool {
            do throws(MoverTraceFault) {
                _ = try MoverTrace(data: data)
                return false
            } catch {
                if case .notJSON = error { return true }
                return false
            }
        }
        #expect(notJSON(Data()))
        #expect(notJSON(Data("{\"version\":1,".utf8)))
        #expect(notJSON(Data(TraceText.trace().dropLast().utf8)))
        #expect(notJSON(Data([0x7B, 0x22, 0xFF, 0x22, 0x3A, 0x31, 0x7D])))
        #expect(notJSON(Data((String(repeating: "[", count: 40) + String(repeating: "]", count: 40)).utf8)))
        #expect(notJSON(Data((TraceText.trace() + " x").utf8)))
        // Where it stops being JSON is named.
        #expect(TraceText.fault("{\"version\":1,") == .notJSON(at: "byte 13", reason: "expected a key"))
        // The same bytes whole are a trace.
        #expect(!notJSON(Data(TraceText.trace().utf8)))
    }

    @Test func `E-TRACE-1 a field that is not what version 1 holds is refused with its path`() {
        let mover = "[1,0,0,0,0,0]"
        func frames(_ movers: String) -> String { TraceText.trace(["frames": "[{\"tick\":1,\"movers\":[\(movers)]}]"]) }
        let cases: [(text: String, path: String)] = [
            ("[1]", "file"),
            ("7", "file"),
            (TraceText.trace(["extra": "1"]), "extra"),
            (TraceText.trace(["frames": "[{\"tick\":1,\"movers\":[],\"x\":1}]"]), "frames[0].x"),
            (frames("[1,0,0,0,0,0,9]"), "frames[0].movers[0][6]"),
            (frames("\(mover),[2,0,0,0,0,0,9,9]"), "frames[0].movers[1][6]"),
            (TraceText.trace(["ticksPerSecond": "\"30\""]), "ticksPerSecond"),
            (TraceText.trace(["unitsPerTile": "null"]), "unitsPerTile"),
            (TraceText.trace(["seed": "1.5"]), "seed"),
            (TraceText.trace(["seed": "1e3"]), "seed"),
            (TraceText.trace(["wave": "9223372036854775808"]), "wave"),
            (TraceText.trace(["wave": "true"]), "wave"),
            (TraceText.trace(["kinds": "[1]"]), "kinds[0]"),
            (TraceText.trace(["kinds": "\"a\""]), "kinds"),
            (TraceText.trace(["kinds": "[\"a\",\"b\",\"a\"]"]), "kinds[2]"),
            (TraceText.trace(["frames": "{}"]), "frames"),
            (TraceText.trace(["frames": "[7]"]), "frames[0]"),
            (TraceText.trace(["frames": "[{\"tick\":1.5,\"movers\":[]}]"]), "frames[0].tick"),
            (TraceText.trace(["frames": "[{\"tick\":1,\"movers\":7}]"]), "frames[0].movers"),
            (frames("5"), "frames[0].movers[0]"),
            (frames("\(mover),{}"), "frames[0].movers[1]"),
            (frames("[\"1\",0,0,0,0,0]"), "frames[0].movers[0][0]"),
            (frames("[1,0.5,0,0,0,0]"), "frames[0].movers[0][1]"),
            (frames("[1,0,null,0,0,0]"), "frames[0].movers[0][2]"),
            (frames("[1,0,0,[],0,0]"), "frames[0].movers[0][3]"),
            (frames("[1,0,0,0,9223372036854775808,0]"), "frames[0].movers[0][4]"),
            (frames("[1,0,0,0,0,\"n\"]"), "frames[0].movers[0][5]"),
        ]
        for (text, path) in cases {
            #expect(TraceText.invalidPath(text) == path, "\(text.prefix(120))")
        }
        // A step and a tile size the converter can divide by.
        #expect(TraceText.fault(TraceText.trace(["ticksPerSecond": "0"])) == .invalidField(path: "ticksPerSecond", reason: "expected at least 1, found 0"))
        #expect(TraceText.fault(TraceText.trace(["ticksPerSecond": "-30"])) == .invalidField(path: "ticksPerSecond", reason: "expected at least 1, found -30"))
        #expect(TraceText.fault(TraceText.trace(["unitsPerTile": "0"])) == .invalidField(path: "unitsPerTile", reason: "expected at least 1, found 0"))
        #expect(TraceText.fault(TraceText.trace(["unitsPerTile": "-1"])) == .invalidField(path: "unitsPerTile", reason: "expected at least 1, found -1"))
        #expect(TraceText.fault(TraceText.trace(["kinds": "[\"a\",\"a\"]"])) == .invalidField(path: "kinds[1]", reason: "kind \"a\" is listed twice"))
        #expect(TraceText.fault(TraceText.trace(["extra": "1"])) == .invalidField(path: "extra", reason: "unknown key"))
        #expect(TraceText.fault(frames("[1,0,0,0,0,0,9]")) == .invalidField(path: "frames[0].movers[0][6]", reason: "a mover has 6 numbers"))
    }

    @Test func `E-TRACE-1 a trace without frames and a frame without movers read`() throws {
        let none = try TraceText.read(TraceText.trace(frames: []))
        #expect(none.frames.isEmpty)
        #expect(none.kinds == TraceText.kinds)
        let empty = try TraceText.read(TraceText.trace(frames: [(4, []), (5, [])]))
        #expect(empty.frames.map(\.tick) == [4, 5])
        #expect(empty.frames.allSatisfy { $0.movers.isEmpty })
        // No kind and no mover: nothing names a kind.
        let kindless = try TraceText.read(TraceText.trace(kinds: [], frames: [(0, [])]))
        #expect(kindless.kinds.isEmpty)
    }

    @Test func `E-TRACE-1 the bounds of every comparison read`() throws {
        // The first and the last kind, the first and the last facing.
        let ends = try TraceText.read(TraceText.one([[1, 0, 0, 0, 0, 0], [2, 3, 0, 0, 0, 7]]))
        #expect(ends.frames[0].movers.map(\.kind) == [0, 3])
        #expect(ends.frames[0].movers.map(\.facing) == [0, 7])
        // The least step and tile size.
        let least = try TraceText.read(TraceText.trace(["ticksPerSecond": "1", "unitsPerTile": "1"]))
        #expect(least.ticksPerSecond == 1)
        #expect(least.unitsPerTile == 1)
        // One frame has no tick to follow, whatever its tick; a tick may be negative.
        #expect(try TraceText.read(TraceText.trace(frames: [(Int.max, [])])).frames[0].tick == Int.max)
        #expect(try TraceText.read(TraceText.trace(frames: [(-7, []), (-6, [])])).frames.map(\.tick) == [-7, -6])
        // Positions, heights and ids anywhere in Int.
        let far = try TraceText.read(TraceText.one([[Int.max, 0, Int.min, Int.max, Int.min, 0], [Int.min, 0, Int.max, Int.min, Int.max, 0]]))
        let movers = far.frames[0].movers
        #expect(movers.map(\.id) == [Int.max, Int.min])
        #expect(movers.map(\.x) == [Int.min, Int.max])
        #expect(movers.map(\.y) == [Int.max, Int.min])
        #expect(movers.map(\.h) == [Int.min, Int.max])
        // Seed and wave are read and held to nothing.
        let header = try TraceText.read(TraceText.trace(["seed": "-9223372036854775808", "wave": "0"]))
        #expect(header.seed == Int.min)
        #expect(header.wave == 0)
    }

    @Test func `E-TRACE-1 every refusal says what it refused`() {
        let messages: [(MoverTraceFault, [String])] = [
            (.notJSON(at: "byte 13", reason: "expected a key"), ["not JSON", "byte 13", "expected a key"]),
            (.unsupportedVersion(2), ["version 2", "version 1"]),
            (.missingField("frames[3].tick"), ["frames[3].tick", "missing"]),
            (.invalidField(path: "seed", reason: "expected an integer"), ["seed", "expected an integer"]),
            (.kindOutOfRange(frame: 4, mover: 17, kind: 9, kinds: 5), ["frames[4].movers[17]", "kind 9", "5 kinds"]),
            (.facingOutOfRange(frame: 4, mover: 17, facing: 8), ["frames[4].movers[17]", "faces 8", "0...7"]),
            (.tickNotConsecutive(frame: 6, tick: 40, after: 38), ["frames[6]", "tick 40", "tick 38"]),
            (.duplicateMover(frame: 6, id: 558), ["frames[6]", "id 558"]),
            (.kindWithoutLook("kind-x"), ["kind-x", "look"]),
            (.scene(tick: 35474, .unsupportedSceneVersion(99)), ["tick 35474", "\(EngineError.unsupportedSceneVersion(99))"]),
        ]
        for (fault, parts) in messages {
            for part in parts {
                #expect(fault.message.contains(part), "\(fault): '\(fault.message)' lacks '\(part)'")
            }
        }
    }
}
