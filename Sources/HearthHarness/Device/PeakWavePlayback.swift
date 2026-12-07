import Foundation
import HearthEngine

/// Why a device run was not set up or not measured (E-BENCH-1, E-BENCH-3).
public enum DeviceRunFault: Error, Sendable, Equatable {
    /// The trace holds no frame: there is nothing to play.
    case noFrames
    /// The trace did not convert to frames.
    case conversion(MoverTraceFault)
    /// The engine refused: no device, a sheet that did not load, a frame the sort refused.
    case engine(EngineError)

    public var message: String {
        switch self {
        case .noFrames: "the trace holds no frame"
        case .conversion(let fault): "the trace did not convert: \(fault.message)"
        case .engine(let error): "the engine refused: \(error)"
        }
    }
}

/// The view a playback's frames are drawn in: its size in points and the display's pixels per point.
public struct PlaybackView: Sendable, Hashable {
    public var width: Double
    public var height: Double
    public var pixelsPerPoint: Double

    public init(width: Double, height: Double, pixelsPerPoint: Double = 1) {
        self.width = width
        self.height = height
        self.pixelsPerPoint = pixelsPerPoint
    }
}

/// A converted mover trace under continuous motion (E-BENCH-1; D25 consequence 4). A trace holds a frame per
/// simulation tick and a display shows more frames than that, so the playback is a function of time: it walks
/// the trace's frames back and forth, turning at both ends, and between two ticks every mover stands on the
/// line between its two points. Every display frame so differs from the one before it, which is the load an
/// idle scene never has. Pure: the same trace, converter and time give the same frame.
public struct PeakWavePlayback: Sendable {
    /// Where a time falls in the trace: `fraction` of the way from frame `frame` to the one after it, in
    /// `0..<1`. On the last frame the fraction is 0.
    public struct Position: Sendable, Hashable {
        public let frame: Int
        public let fraction: Double
    }

    /// The trace's frames, converted, in tick order. At least one.
    public let frames: [FrameDescription]
    public let ticksPerSecond: Int
    /// The world rectangle that holds every mover's rectangle of every frame; without a mover, no area.
    public let bounds: WorldRect
    /// Per frame and mover, where it stands.
    private let points: [[GridPoint]]
    /// Per frame but the last and mover, where the mover of the same id stands in the next frame, if it is there.
    private let targets: [[GridPoint?]]

    /// Converts `trace` with `scenes`. Throws `noFrames` for a trace without frames and `conversion` for a
    /// trace `scenes` does not convert (a kind without a look).
    public init(trace: MoverTrace, scenes: MoverScenes) throws(DeviceRunFault) {
        guard !trace.frames.isEmpty else { throw .noFrames }
        do {
            frames = try scenes.frames(of: trace)
        } catch {
            throw .conversion(error)
        }
        ticksPerSecond = trace.ticksPerSecond
        points = trace.frames.map { frame in frame.movers.map { scenes.gridPoint(of: $0, in: trace) } }
        var targets = [[GridPoint?]]()
        for index in trace.frames.indices.dropLast() {
            var next = [Int: GridPoint](minimumCapacity: trace.frames[index + 1].movers.count)
            for (place, mover) in trace.frames[index + 1].movers.enumerated() {
                next[mover.id] = points[index + 1][place]
            }
            targets.append(trace.frames[index].movers.map { next[$0.id] })
        }
        self.targets = targets
        var bounds: WorldRect?
        for (frame, places) in zip(frames, points) {
            for (sprite, point) in zip(frame.sprites, places) {
                let world = scenes.projection.worldPoint(of: point)
                let minX = world.x + Double(sprite.rect.x)
                let minY = world.y + Double(sprite.rect.y)
                let rect = WorldRect(
                    minX: minX, minY: minY, maxX: minX + Double(sprite.rect.width), maxY: minY + Double(sprite.rect.height))
                bounds = bounds.map {
                    WorldRect(
                        minX: Swift.min($0.minX, rect.minX), minY: Swift.min($0.minY, rect.minY),
                        maxX: Swift.max($0.maxX, rect.maxX), maxY: Swift.max($0.maxY, rect.maxY))
                } ?? rect
            }
        }
        self.bounds = bounds ?? WorldRect(minX: 0, minY: 0, maxX: 0, maxY: 0)
    }

    /// Where `seconds` falls: the frames forward at `ticksPerSecond`, then backward, and so on, so the walk
    /// turns at both ends and never jumps. A negative time mirrors (the walk is even in time); a time that is
    /// not finite, or too large to count ticks of, is time 0.
    public func position(at seconds: Double) -> Position {
        let last = Double(frames.count - 1)
        let elapsed = abs(seconds) * Double(ticksPerSecond)
        guard elapsed.isFinite, last > 0 else { return Position(frame: 0, fraction: 0) }
        let period = 2 * last
        var ticks = elapsed.truncatingRemainder(dividingBy: period)
        if ticks > last {
            ticks = period - ticks
        }
        let frame = Int(ticks.rounded(.down))
        return Position(frame: frame, fraction: ticks - Double(frame))
    }

    /// The frame at `seconds`. At a whole tick it is the converted frame as it is. Between two ticks it is the
    /// earlier frame with every mover that is also in the later one moved along the line between its two
    /// points; a mover the later frame does not hold stays where it is. With a `view` the frame carries
    /// `camera(fitting:)`.
    public func frame(at seconds: Double, view: PlaybackView? = nil) -> FrameDescription {
        let position = position(at: seconds)
        var frame = frames[position.frame]
        if position.fraction > 0 {
            let fraction = position.fraction
            let from = points[position.frame]
            let to = targets[position.frame]
            for index in frame.sprites.indices {
                guard let target = to[index] else { continue }
                let start = from[index]
                frame.sprites[index].grid = GridPoint(
                    i: start.i + (target.i - start.i) * fraction, j: start.j + (target.j - start.j) * fraction,
                    h: start.h + (target.h - start.h) * fraction)
            }
        }
        if let view {
            frame.camera = camera(fitting: view)
        }
        return frame
    }

    /// The camera that shows `bounds` whole in `view`, as large as it fits, centred. `nil` for a view or bounds
    /// without area, and for numbers no camera exists for (a side or a scale that is not finite).
    public func camera(fitting view: PlaybackView) -> Camera? {
        let width = bounds.maxX - bounds.minX
        let height = bounds.maxY - bounds.minY
        guard view.width > 0, view.height > 0, width > 0, height > 0 else { return nil }
        let scale = Swift.min(view.width / width, view.height / height)
        let translation = ViewPoint(
            x: (view.width - width * scale) / 2 - bounds.minX * scale,
            y: (view.height - height * scale) / 2 - bounds.minY * scale)
        return try? Camera(scale: scale, translation: translation, pixelsPerPoint: view.pixelsPerPoint)
    }
}

/// A placeholder sheet of one kind of mover: a container the engine loads, and the id it is drawn by.
public struct MoverSheet: Sendable, Hashable {
    public let texture: TextureID
    /// The engine's container: one RGBA8 level, sRGB, premultiplied.
    public let container: Data
}

/// Placeholder looks for the kinds of a trace (E-BENCH-1): the trace says what moves and nothing of how it
/// looks, and a run on a device should draw textured, blended sprites and hold texture memory, as a game does.
public enum MoverLooks {
    /// A cell's size in texels: a mover's rectangle at two texels per unit.
    public static let cellWidth = 32
    public static let cellHeight = 48
    /// The transparent margin around a cell's body, in texels.
    static let margin = 4
    /// A hue per kind, by its place in the trace's list, repeating.
    static let hues: [RGBA8] = [
        RGBA8(230, 159, 0), RGBA8(86, 180, 233), RGBA8(0, 158, 115), RGBA8(240, 228, 66), RGBA8(213, 94, 0),
        RGBA8(204, 121, 167),
    ]

    /// The texture id of the kind at `index` of a trace's list.
    public static func texture(ofKindAt index: Int) -> TextureID {
        TextureID("mover-\(index)")
    }

    /// The texel of the kind at `index`, facing `row`, at (`x`, `y`) of its cell: an opaque body inside the
    /// margin, in the kind's hue, darker the further round the facing, with a lighter band at the top; clear
    /// outside. Opaque or clear, so the bytes are premultiplied as they are.
    static func texel(kind index: Int, row: Int, x: Int, y: Int) -> RGBA8 {
        guard x >= margin, x < cellWidth - margin, y >= margin, y < cellHeight - margin else { return .clear }
        let hue = hues[index % hues.count]
        let shade = y < margin + 8 ? 255 : 255 - 16 * row
        func channel(_ value: UInt8) -> UInt8 { UInt8(Int(value) * shade / 255) }
        return RGBA8(channel(hue.r), channel(hue.g), channel(hue.b), 255)
    }

    /// A look and a sheet per kind of `trace`, whatever the kinds are called: a sheet of one column and
    /// `MoverTrace.facings` rows of `cellWidth` by `cellHeight` texels, drawn as a rectangle of half that size
    /// standing on the mover's point, with a sort box a third of a tile wide and half a level tall.
    public static func sheets(for trace: MoverTrace) -> (looks: [String: MoverLook], sheets: [MoverSheet]) {
        var looks = [String: MoverLook]()
        var sheets = [MoverSheet]()
        let rect = PixelRect(
            x: Float(-cellWidth / 4), y: Float(-cellHeight / 2), width: Float(cellWidth / 2), height: Float(cellHeight / 2))
        let box = SortBox(min: GridPoint(i: -1.0 / 6, j: -1.0 / 6, h: 0), max: GridPoint(i: 1.0 / 6, j: 1.0 / 6, h: 0.5))
        for (index, kind) in trace.kinds.enumerated() {
            var bytes = [UInt8]()
            bytes.reserveCapacity(cellWidth * cellHeight * MoverTrace.facings * 4)
            for row in 0..<MoverTrace.facings {
                for y in 0..<cellHeight {
                    for x in 0..<cellWidth {
                        let color = texel(kind: index, row: row, x: x, y: y)
                        bytes.append(color.r)
                        bytes.append(color.g)
                        bytes.append(color.b)
                        bytes.append(color.a)
                    }
                }
            }
            let texture = texture(ofKindAt: index)
            let file = KTX2File(
                encoding: .rgba8, colorSpace: .sRGB, alpha: .premultiplied, width: cellWidth,
                height: cellHeight * MoverTrace.facings, levels: [bytes])
            sheets.append(MoverSheet(texture: texture, container: file.encode()))
            looks[kind] = MoverLook(fill: .texture(texture), rect: rect, box: box)
        }
        return (looks, sheets)
    }
}
