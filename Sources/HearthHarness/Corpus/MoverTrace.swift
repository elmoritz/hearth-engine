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
        ""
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
        throw .notJSON(at: "file", reason: "the reader is not built")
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

    /// Where a mover of `trace` stands on the grid.
    public func gridPoint(of mover: MoverTrace.Mover, in trace: MoverTrace) -> GridPoint {
        GridPoint(i: 0, j: 0, h: 0)
    }

    /// Each frame of `trace` as a frame description, in frame order.
    public func frames(of trace: MoverTrace) throws(MoverTraceFault) -> [FrameDescription] {
        []
    }

    /// Each frame of `trace` as a scene file, in frame order.
    public func scenes(of trace: MoverTrace) throws(MoverTraceFault) -> [MoverScene] {
        []
    }
}
