import Foundation
import HearthEngine

/// Why a mover trace was not read (E-TRACE-1) or not converted (E-TRACE-2).
public enum MoverTraceFault: Error, Sendable, Equatable {
    /// The bytes are not JSON: where the text stops being JSON, and why.
    case notJSON(at: String, reason: String)
    /// A trace of another format version. Decided before any other field is looked at.
    case unsupportedVersion(Int)
    /// A key the format holds is not there, or a mover has fewer than six numbers: the path of what is missing
    /// (`unitsPerTile`, `frames[3].tick`, `frames[0].movers[2][4]`).
    case missingField(String)
    /// A value that is not what version 1 holds at `path`: another type, a number that is not an integer in
    /// `Int`'s range, an unknown key, a seventh number of a mover, a step or a tile size below 1, a kind listed
    /// twice.
    case invalidField(path: String, reason: String)
    /// Mover `mover` of frame `frame` (both counted from 0) names kind `kind`, and the trace lists `kinds` kinds.
    case kindOutOfRange(frame: Int, mover: Int, kind: Int, kinds: Int)
    /// Mover `mover` of frame `frame` faces `facing`, which is none of the eight directions.
    case facingOutOfRange(frame: Int, mover: Int, facing: Int)
    /// Frame `frame` is tick `tick` where the frame before it is tick `after`: not the next tick.
    case tickNotConsecutive(frame: Int, tick: Int, after: Int)
    /// Two movers of frame `frame` carry the id `id`.
    case duplicateMover(frame: Int, id: Int)
    /// The caller's table holds no look for this kind of the trace.
    case kindWithoutLook(String)
    /// The engine refused to write the scene of this tick.
    case scene(tick: Int, EngineError)

    public var message: String {
        switch self {
        case .notJSON(let place, let reason): "the trace is not JSON at \(place): \(reason)"
        case .unsupportedVersion(let version): "a trace of version \(version), where version \(MoverTrace.version) is read"
        case .missingField(let path): "\(path) is missing"
        case .invalidField(let path, let reason): "\(path): \(reason)"
        case .kindOutOfRange(let frame, let mover, let kind, let kinds):
            "frames[\(frame)].movers[\(mover)] is of kind \(kind), and the trace lists \(kinds) kinds"
        case .facingOutOfRange(let frame, let mover, let facing):
            "frames[\(frame)].movers[\(mover)] faces \(facing), outside 0...\(MoverTrace.facings - 1)"
        case .tickNotConsecutive(let frame, let tick, let after): "frames[\(frame)] is tick \(tick) after tick \(after)"
        case .duplicateMover(let frame, let id): "frames[\(frame)] holds two movers of id \(id)"
        case .kindWithoutLook(let kind): "no look for kind \"\(kind)\""
        case .scene(let tick, let error): "the scene of tick \(tick) was refused: \(error)"
        }
    }
}

/// A mover trace of format version 1 (E-TRACE-1): a consumer's export of what moved in its simulation, frame by
/// frame, with no projection, no draw order and no screen coordinates. The format is the consumer's and is
/// stated in `Tests/HearthEngineTests/Traces/README.md`.
///
/// The reader is the only initialiser, so a trace that exists holds every rule of the format: every mover's
/// kind is an index into `kinds`, every facing one of `facings`, no id twice in a frame, each frame the tick
/// after the one before, `ticksPerSecond` and `unitsPerTile` at least 1.
public struct MoverTrace: Sendable, Equatable {
    /// The format version this build reads.
    public static let version = 1
    /// The directions a mover can face: 0 north, then clockwise in eighths.
    public static let facings = 8
    /// The numbers of a mover: `[id, kind, x, y, h, facing]`.
    static let moverFields = 6

    /// One mover of one frame.
    public struct Mover: Sendable, Equatable {
        /// Unique in the run and the same from frame to frame.
        public let id: Int
        /// An index into `MoverTrace.kinds`.
        public let kind: Int
        /// East, in units: a whole multiple of `unitsPerTile` is the centre of a cell's column.
        public let x: Int
        /// South, in units: a whole multiple of `unitsPerTile` is the centre of a cell's row.
        public let y: Int
        /// The height in units, `unitsPerTile` per level, continuous on a ramp.
        public let h: Int
        /// The direction of travel, in `0..<MoverTrace.facings`.
        public let facing: Int
    }

    /// The movers of one tick, in the order the trace lists them.
    public struct Frame: Sendable, Equatable {
        public let tick: Int
        public let movers: [Mover]
    }

    /// Consecutive frames are `1 / ticksPerSecond` seconds apart. At least 1.
    public let ticksPerSecond: Int
    /// Distance units in one tile and height units in one level. At least 1.
    public let unitsPerTile: Int
    public let seed: Int
    public let wave: Int
    /// The consumer's ids of what moves, opaque here; each appears once.
    public let kinds: [String]
    /// In tick order, each the tick after the one before.
    public let frames: [Frame]

    /// Reads a trace. Throws a `MoverTraceFault` for anything that is not a trace of version 1.
    public init(data: Data) throws(MoverTraceFault) {
        let json: SceneJSON
        do {
            json = try SceneJSON.parse([UInt8](data))
        } catch .invalidSceneFile(let path, let reason) {
            throw .notJSON(at: path, reason: reason)
        } catch {
            throw .notJSON(at: "file", reason: "\(error)")  // cov:allow - the JSON reader throws nothing but invalidSceneFile
        }
        let root = SceneValue(json: json, path: "")
        // The version decides what the rest means, so it is read before any other key is asked for or refused.
        let version = try Self.int(try Self.member(try Self.members(root, exactly: nil), "version"))
        guard version == Self.version else { throw .unsupportedVersion(version) }
        let members = try Self.members(
            root, exactly: ["version", "ticksPerSecond", "unitsPerTile", "seed", "wave", "kinds", "frames"])
        let ticksPerSecond = try Self.positive(try Self.member(members, "ticksPerSecond"))
        let unitsPerTile = try Self.positive(try Self.member(members, "unitsPerTile"))
        let seed = try Self.int(try Self.member(members, "seed"))
        let wave = try Self.int(try Self.member(members, "wave"))

        var kinds = [String]()
        for element in try Self.elements(try Self.member(members, "kinds")) {
            let kind = try Self.string(element)
            guard !kinds.contains(kind) else {
                throw .invalidField(path: element.path, reason: "kind \"\(kind)\" is listed twice")
            }
            kinds.append(kind)
        }

        var frames = [Frame]()
        for (index, element) in try Self.elements(try Self.member(members, "frames")).enumerated() {
            let fields = try Self.members(element, exactly: ["tick", "movers"])
            let tick = try Self.int(try Self.member(fields, "tick"))
            if let previous = frames.last?.tick {
                // Subtracted with its overflow: the last and the first `Int` are not one tick apart.
                let step = tick.subtractingReportingOverflow(previous)
                guard step.partialValue == 1, !step.overflow else {
                    throw .tickNotConsecutive(frame: index, tick: tick, after: previous)
                }
            }
            let listed = try Self.elements(try Self.member(fields, "movers"))
            var movers = [Mover]()
            movers.reserveCapacity(listed.count)
            var ids = Set<Int>(minimumCapacity: listed.count)
            for (place, entry) in listed.enumerated() {
                let numbers = try Self.elements(entry)
                guard numbers.count >= Self.moverFields else { throw .missingField("\(entry.path)[\(numbers.count)]") }
                guard numbers.count == Self.moverFields else {
                    throw .invalidField(path: numbers[Self.moverFields].path, reason: "a mover has \(Self.moverFields) numbers")
                }
                let mover = Mover(
                    id: try Self.int(numbers[0]), kind: try Self.int(numbers[1]), x: try Self.int(numbers[2]),
                    y: try Self.int(numbers[3]), h: try Self.int(numbers[4]), facing: try Self.int(numbers[5]))
                guard kinds.indices.contains(mover.kind) else {
                    throw .kindOutOfRange(frame: index, mover: place, kind: mover.kind, kinds: kinds.count)
                }
                guard (0..<Self.facings).contains(mover.facing) else {
                    throw .facingOutOfRange(frame: index, mover: place, facing: mover.facing)
                }
                // An id is a sprite's key in its frame, and two sprites of one key are no order (E-SORT-2).
                guard ids.insert(mover.id).inserted else { throw .duplicateMover(frame: index, id: mover.id) }
                movers.append(mover)
            }
            frames.append(Frame(tick: tick, movers: movers))
        }

        self.ticksPerSecond = ticksPerSecond
        self.unitsPerTile = unitsPerTile
        self.seed = seed
        self.wave = wave
        self.kinds = kinds
        self.frames = frames
    }

    // MARK: Reading

    /// What the shared reader refused, as this reader's fault: a value that is not what the format holds there.
    private static func refusal(_ error: EngineError) -> MoverTraceFault {
        if case .invalidSceneFile(let path, let reason) = error {
            return .invalidField(path: path, reason: reason)
        }
        return .invalidField(path: "file", reason: "\(error)")  // cov:allow - the shared reader throws nothing but invalidSceneFile
    }

    /// The members of the object at `value`: exactly `keys` and no other when keys are given, though any of
    /// them may be missing (`member` says which).
    private static func members(_ value: SceneValue, exactly keys: Set<String>?) throws(MoverTraceFault) -> SceneMembers {
        do {
            guard let keys else { return try value.members() }
            return try value.members(exactly: keys)
        } catch {
            throw refusal(error)
        }
    }

    private static func member(_ members: SceneMembers, _ key: String) throws(MoverTraceFault) -> SceneValue {
        guard let value = members[key] else { throw .missingField(members.owner.child(key).path) }
        return value
    }

    private static func elements(_ value: SceneValue) throws(MoverTraceFault) -> [SceneValue] {
        do {
            return try value.elements()
        } catch {
            throw refusal(error)
        }
    }

    private static func int(_ value: SceneValue) throws(MoverTraceFault) -> Int {
        do {
            return try value.int()
        } catch {
            throw refusal(error)
        }
    }

    private static func string(_ value: SceneValue) throws(MoverTraceFault) -> String {
        do {
            return try value.string()
        } catch {
            throw refusal(error)
        }
    }

    /// An integer of at least 1: a step, a tile size.
    private static func positive(_ value: SceneValue) throws(MoverTraceFault) -> Int {
        let number = try int(value)
        guard number >= 1 else { throw .invalidField(path: value.path, reason: "expected at least 1, found \(number)") }
        return number
    }
}

/// What a kind of mover is drawn as: the caller's choice, the trace holds none of it.
public struct MoverLook: Sendable, Hashable {
    /// The placeholder sprite of the kind: a colour, or a sheet of `MoverTrace.facings` rows, one per facing.
    public var fill: Quad.Fill
    /// Where the sprite's canvas sits against the mover's point on the ground, as `Sprite.rect` is against
    /// `Sprite.grid`.
    public var rect: PixelRect
    /// The space a mover of the kind takes up, relative to its point on the ground (D14).
    public var box: SortBox

    public init(fill: Quad.Fill, rect: PixelRect, box: SortBox) {
        self.fill = fill
        self.rect = rect
        self.box = box
    }
}

/// One frame of a trace as a scene file.
public struct MoverScene: Sendable, Hashable {
    /// The frame's tick.
    public let tick: Int
    /// The file's name, `tick-<tick>.json`; the scene's one view is named `tick-<tick>`.
    public let file: String
    public let scene: SceneFile
    /// The scene file's canonical bytes.
    public let data: Data
}

/// The conversion of a mover trace to scene files (E-TRACE-2).
public struct MoverScenes: Sendable {
    /// The grid the movers stand on.
    public var projection: GridProjection
    /// The target of every scene's view.
    public var target: RenderTarget
    /// A look per kind id of the trace. An entry for a kind the trace does not list is ignored.
    public var looks: [String: MoverLook]
    /// The band of every mover's key.
    public var band: Int

    public init(projection: GridProjection, target: RenderTarget, looks: [String: MoverLook], band: Int = 0) {
        self.projection = projection
        self.target = target
        self.looks = looks
        self.band = band
    }

    /// The centre of the projection's tile outline, in tiles from the tile's lattice point: the mean of its
    /// vertices, `(0.5, 0.5)` for the unit cell. Summed as `Double`s: an outline's integers can be any.
    var tileCentre: (i: Double, j: Double) {
        let count = Double(projection.outline.count)
        return (
            projection.outline.reduce(0) { $0 + Double($1.i) } / count,
            projection.outline.reduce(0) { $0 + Double($1.j) } / count
        )
    }

    /// Where a mover of `trace` stands on the grid. A trace's whole tile coordinates are cell centres, and the
    /// engine's tile at lattice point (c, r) is its outline from there, so the mover's `x` and `y` in tiles are
    /// moved by the outline's centre: a mover at the centre of cell (c, r) stands in the middle of that tile.
    /// The column is `i` and the row `j`; the height is in levels, continuous.
    public func gridPoint(of mover: MoverTrace.Mover, in trace: MoverTrace) -> GridPoint {
        let units = Double(trace.unitsPerTile)
        let centre = tileCentre
        return GridPoint(
            i: Double(mover.x) / units + centre.i, j: Double(mover.y) / units + centre.j, h: Double(mover.h) / units)
    }

    /// Each frame of `trace` as a frame description on the projection, in frame order: every mover one sprite,
    /// in the order the trace lists them, with a key of `band`, the mover's id and the projection's depth, its
    /// grid point, and its kind's look: the fill as the one layer, showing the row of its facing in a sheet of
    /// `MoverTrace.facings` rows (a colour has no cells and draws as it is), the rectangle and the sort box.
    ///
    /// Throws `kindWithoutLook` for the first kind the trace lists that `looks` does not hold, whether a mover
    /// is of it or not.
    public func frames(of trace: MoverTrace) throws(MoverTraceFault) -> [FrameDescription] {
        var looks = [MoverLook]()
        for kind in trace.kinds {
            guard let look = self.looks[kind] else { throw .kindWithoutLook(kind) }
            looks.append(look)
        }
        return trace.frames.map { frame in
            let sprites = frame.movers.map { mover in
                // A trace that exists holds every mover's kind to its list (`MoverTrace.init(data:)`).
                let look = looks[mover.kind]
                let layer = SpriteLayer(
                    fill: look.fill, pose: .cell(column: 0, count: 1, row: mover.facing, rows: MoverTrace.facings))
                return Sprite(
                    rect: look.rect, layers: [layer], order: SpriteOrder(band: band, id: mover.id),
                    grid: gridPoint(of: mover, in: trace), box: look.box)
            }
            return FrameDescription(sprites: sprites, projection: projection)
        }
    }

    /// Each frame of `trace` as a scene file, in frame order: `frames(of:)`, each as the one view of a scene on
    /// `target`, named by its tick. Pure: the same trace, projection, target, looks and band give the same
    /// bytes. Nothing is written anywhere; a caller that wants files writes `data` as `file`.
    ///
    /// Throws what `frames(of:)` throws, and `scene(tick:)` with the engine's error for the first frame the
    /// scene file refuses (a look or a projection whose numbers are not finite, a target without a side).
    public func scenes(of trace: MoverTrace) throws(MoverTraceFault) -> [MoverScene] {
        let frames = try frames(of: trace)
        var scenes = [MoverScene]()
        scenes.reserveCapacity(frames.count)
        for (frame, description) in zip(trace.frames, frames) {
            let name = "tick-\(frame.tick)"
            let scene = SceneFile(view: SceneView(name: name, target: target, frame: description))
            do {
                scenes.append(MoverScene(tick: frame.tick, file: name + ".json", scene: scene, data: try scene.encoded()))
            } catch {
                throw .scene(tick: frame.tick, error)
            }
        }
        return scenes
    }
}
