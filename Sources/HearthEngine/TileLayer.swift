import os

/// The address of one chunk of a tile layer: the chunk's column and row, each a lattice coordinate divided by
/// `TileLayer.chunkSide` and rounded down (D16). The chunk-addressed half of the layer's API: a chunk provider
/// (streaming, not built) would fill a layer by these.
public struct ChunkAddress: Sendable, Hashable, Comparable {
    public var i: Int
    public var j: Int

    public init(i: Int, j: Int) {
        self.i = i
        self.j = j
    }

    /// The chunk that holds `point`: an arithmetic shift, which rounds down for negative coordinates and is
    /// exact for every `Int`.
    public init(containing point: LatticePoint) {
        i = point.i >> TileLayer.chunkShift
        j = point.j >> TileLayer.chunkShift
    }

    /// The chunk's first lattice point: a tile's point is this plus its place in the chunk, added as integers.
    public var origin: LatticePoint {
        LatticePoint(i: i &<< TileLayer.chunkShift, j: j &<< TileLayer.chunkShift)
    }

    /// Row by row: by `j`, then by `i`.
    public static func < (left: ChunkAddress, right: ChunkAddress) -> Bool {
        left.j != right.j ? left.j < right.j : left.i < right.i
    }
}

/// What is wrong with an edit of a tile layer (`EngineError.invalidLayerEdit`). The index is the tile's in the
/// edit's `setting` list.
public enum TileLayerFault: Error, Sendable, Equatable, CustomStringConvertible {
    /// The tile breaks a rule `FrameDescription.tiles` holds a tile to: a value that is not finite, a level
    /// outside `0...Tile.maximumLevel`.
    case tile(index: Int, TileFault)
    /// The tile's lattice point is outside the layer's bounds.
    case outsideBounds(index: Int)

    public var description: String {
        switch self {
        case .tile(let index, let fault): "tile \(index): \(fault)"
        case .outsideBounds(let index): "tile \(index) is outside the layer's bounds"
        }
    }
}

/// A tile minus its lattice point and its level: what a chunk's palette holds once, however many of its cells
/// show it.
struct TileLook: Sendable, Hashable {
    var fill: Quad.Fill
    var crossfade: Tile.Crossfade?
    var overlay: Quad.Fill?
    var desaturate: Float
    var dim: Float
    var cliff: Quad.Fill?

    init(_ tile: Tile) {
        fill = tile.fill
        crossfade = tile.crossfade
        overlay = tile.overlay
        desaturate = tile.desaturate
        dim = tile.dim
        cliff = tile.cliff
    }

    func tile(at point: LatticePoint, level: Int) -> Tile {
        Tile(
            at: point, fill: fill, crossfade: crossfade, overlay: overlay, desaturate: desaturate, dim: dim, level: level,
            cliff: cliff)
    }
}

/// A retained tile layer (D16): a resource the consumer creates once and edits by region, kept in chunks of
/// `chunkSide` by `chunkSide` tiles. An edit rebuilds exactly the chunks it touches and publishes a new immutable
/// `Snapshot`; a frame names a snapshot in `FrameDescription.tileLayers`, so an edit made while a frame is
/// planned or in flight cannot change it (E-LAYER-2, -3).
///
/// A layer holds no GPU object. Its tiles are drawn as the same tiles submitted loose would be (E-LAYER-1): a
/// frame walks the visible rows of each snapshot (`GridProjection.visibleTiles`, padded by the snapshot's highest
/// level, E-LAYER-4), and every visible tile goes through the loose tiles' own corner function, lattice integers
/// to a `Double` world point to the camera, narrowed once (E-LAYER-6). Storage is sparse: a chunk with no tile is
/// not kept, so an empty layer of any size costs a few hundred bytes (E-LAYER-5).
///
/// The same resource is an overlay when a frame names its snapshot in `FrameDescription.overlayLayers` instead
/// (E-LAYER-8..10): its tiles are then blended over the ground, each tile's `fill` a colour and an alpha or a
/// texture on the tile's outline, and a highlight that follows a pointer edits this layer and never the ground's.
/// What a layer is drawn as is the frame's choice, not the layer's.
///
/// A layer made with a `TextureLibrary` adds its bytes to the library's account on every edit and takes them out
/// when it is released: they count against the texture budget and are never evicted (E-MEM-1).
public final class TileLayer: Sendable {
    /// Tiles per side of a chunk.
    public static let chunkSide = 16
    static let chunkShift = 4
    static let cellsPerChunk = chunkSide * chunkSide

    /// What a chunk costs beyond its three arrays' elements: the object, its stored values and the three
    /// arrays' headers.
    static let chunkOverhead = 160
    /// What a layer or a snapshot costs beyond its chunks: the objects, the lock and the table's header.
    static let layerOverhead = 256

    /// One chunk: a cell per tile place, 0 for none and otherwise its look's place in the palette plus one; a
    /// level per cell; the palette. Immutable: an edit builds a new chunk, and every snapshot that holds the old
    /// one keeps it.
    final class Chunk: Sendable {
        let cells: [UInt16]
        let levels: [UInt8]
        let looks: [TileLook]
        let count: Int
        let maxLevel: Int

        init(cells: [UInt16], levels: [UInt8], looks: [TileLook], count: Int, maxLevel: Int) {
            self.cells = cells
            self.levels = levels
            self.looks = looks
            self.count = count
            self.maxLevel = maxLevel
        }

        /// The tile in `cell` (row by row inside the chunk), at `origin` plus its place in the chunk.
        func tile(_ cell: Int, origin: LatticePoint) -> Tile? {
            let look = Int(cells[cell])
            guard look > 0 else { return nil }
            let at = LatticePoint(i: origin.i &+ (cell & (TileLayer.chunkSide - 1)), j: origin.j &+ (cell >> TileLayer.chunkShift))
            return looks[look - 1].tile(at: at, level: Int(levels[cell]))
        }

        var bytes: Int {
            TileLayer.chunkOverhead + cells.capacity * MemoryLayout<UInt16>.stride + levels.capacity * MemoryLayout<UInt8>.stride
                + looks.capacity * MemoryLayout<TileLook>.stride
        }
    }

    /// The chunks present in a layer, as one immutable version.
    final class Storage: Sendable {
        let version: Int
        let bounds: GridBounds
        let chunks: [ChunkAddress: Chunk]
        let tileCount: Int
        let maxLevel: Int
        /// The lattice range the present chunks span, or nil for an empty layer.
        let span: GridBounds?
        /// The layer's first tile row by row, or nil for an empty layer.
        let first: LatticePoint?

        init(version: Int, bounds: GridBounds, chunks: [ChunkAddress: Chunk]) {
            self.version = version
            self.bounds = bounds
            self.chunks = chunks
            var count = 0, highest = 0
            var low = ChunkAddress(i: .max, j: .max), high = ChunkAddress(i: .min, j: .min)
            for (address, chunk) in chunks {
                count += chunk.count
                highest = max(highest, chunk.maxLevel)
                low = ChunkAddress(i: min(low.i, address.i), j: min(low.j, address.j))
                high = ChunkAddress(i: max(high.i, address.i), j: max(high.j, address.j))
            }
            tileCount = count
            maxLevel = highest
            guard !chunks.isEmpty else {
                span = nil
                first = nil
                return
            }
            let last = TileLayer.chunkSide - 1
            span = GridBounds(i: low.origin.i...(high.origin.i &+ last), j: low.origin.j...(high.origin.j &+ last))
            // The first tile lies in the first row of chunks: the least row of a cell there, then the least column.
            var best: LatticePoint?
            for (address, chunk) in chunks where address.j == low.j {
                for cell in 0..<TileLayer.cellsPerChunk where chunk.cells[cell] != 0 {
                    let point = LatticePoint(
                        i: address.origin.i &+ (cell & last), j: address.origin.j &+ (cell >> TileLayer.chunkShift))
                    if let current = best, current.j < point.j || (current.j == point.j && current.i <= point.i) {
                        continue
                    }
                    best = point
                }
            }
            first = best
        }

        /// The bytes of this version: the layer's overhead, the table's entries and every chunk's.
        var bytes: Int {
            TileLayer.layerOverhead + chunks.capacity * (MemoryLayout<ChunkAddress>.stride + MemoryLayout<Chunk>.stride)
                + chunks.values.reduce(0) { $0 + $1.bytes }
        }
    }

    /// A stretch of tiles side by side in one row: the first tile's lattice point, then per tile its look's place
    /// in the content's palette and its level.
    struct Run: Sendable, Equatable {
        var at: LatticePoint
        var looks: [Int]
        var levels: [Int]
    }

    /// A snapshot's tiles as a palette and runs (`Snapshot.content()`).
    struct Content: Sendable, Equatable {
        var palette: [TileLook] = []
        var runs: [Run] = []
    }

    /// One version of a layer, immutable: what a frame description names (D16). Two snapshots are equal exactly
    /// when they are the same version of the same layer, so comparing and hashing a description stays cheap.
    public struct Snapshot: Sendable, Hashable {
        let storage: Storage

        /// How many edits that changed something came before this version; 0 for a new layer.
        public var version: Int { storage.version }
        public var bounds: GridBounds { storage.bounds }
        public var tileCount: Int { storage.tileCount }
        /// The highest level of any tile: how far culling pads a tile's box along `k` (E-LAYER-4).
        public var maxLevel: Int { storage.maxLevel }

        /// The chunks that hold a tile, row by row.
        public var chunks: [ChunkAddress] {
            storage.chunks.keys.sorted()
        }

        /// The tile at `point`, or nil where there is none.
        public func tile(at point: LatticePoint) -> Tile? {
            let address = ChunkAddress(containing: point)
            guard let chunk = storage.chunks[address] else { return nil }
            let last = TileLayer.chunkSide - 1
            return chunk.tile(((point.j & last) << TileLayer.chunkShift) | (point.i & last), origin: address.origin)
        }

        /// The tiles of one chunk, row by row; empty for a chunk that holds none.
        public func tiles(in address: ChunkAddress) -> [Tile] {
            guard let chunk = storage.chunks[address] else { return [] }
            return (0..<TileLayer.cellsPerChunk).compactMap { chunk.tile($0, origin: address.origin) }
        }

        /// The snapshot's tiles as a scene file holds them (version 11): the distinct looks in the order the
        /// walk first meets them, and the runs. A run is a longest stretch of tiles side by side in one row, so
        /// no two runs touch; the runs are in walk order, rows ascending and `i` ascending in a row. One set of
        /// tiles has one such content, however it was edited and whatever its chunks.
        ///
        /// The walk goes over the chunks present, never over the bounds: 256 cells a chunk, and a look is hashed
        /// once for each chunk that shows it, not once a tile.
        func content() -> Content {
            var content = Content()
            var place = [TileLook: Int]()
            let last = TileLayer.chunkSide - 1
            let addresses = chunks
            var start = 0
            while start < addresses.count {
                // The chunks of one row of chunks, `i` ascending.
                var end = start
                while end < addresses.count, addresses[end].j == addresses[start].j {
                    end += 1
                }
                let band = addresses[start..<end].compactMap { address in
                    storage.chunks[address].map { (address: address, chunk: $0) }
                }
                // Where each chunk's looks are in the file's palette, found when a look is first met.
                var places = band.map { [Int?](repeating: nil, count: $0.chunk.looks.count) }
                for row in 0...last {
                    var run: Run?
                    var next = 0
                    for (index, entry) in band.enumerated() {
                        let chunk = entry.chunk
                        let origin = entry.address.origin
                        for column in 0...last {
                            let cell = (row << TileLayer.chunkShift) | column
                            let look = Int(chunk.cells[cell])
                            let i = origin.i &+ column
                            guard look > 0 else {
                                if let ended = run { content.runs.append(ended) }
                                run = nil
                                continue
                            }
                            let known: Int
                            if let found = places[index][look - 1] {
                                known = found
                            } else {
                                let value = chunk.looks[look - 1]
                                if let found = place[value] {
                                    known = found
                                } else {
                                    known = content.palette.count
                                    content.palette.append(value)
                                    place[value] = known
                                }
                                places[index][look - 1] = known
                            }
                            // The same run when this tile is the one after its last: across a chunk's edge only
                            // into the neighbouring chunk.
                            if run != nil, i == next {
                                run?.looks.append(known)
                                run?.levels.append(Int(chunk.levels[cell]))
                            } else {
                                if let ended = run { content.runs.append(ended) }
                                run = Run(at: LatticePoint(i: i, j: origin.j &+ row), looks: [known], levels: [Int(chunk.levels[cell])])
                            }
                            next = i &+ 1
                        }
                    }
                    if let ended = run { content.runs.append(ended) }
                }
                start = end
            }
            return content
        }

        public static func == (left: Snapshot, right: Snapshot) -> Bool {
            left.storage === right.storage
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(ObjectIdentifier(storage))
        }
    }

    private struct State: Sendable {
        var storage: Storage
        var rebuilds = 0
        var bytes: Int
    }

    /// The lattice points the layer may hold.
    public let bounds: GridBounds
    private let library: TextureLibrary?
    private let state: OSAllocatedUnfairLock<State>

    /// An empty layer over `bounds`, version 0. With `library` its bytes are part of that library's account
    /// (E-LAYER-5) for as long as the layer exists.
    public init(bounds: GridBounds, accountedIn library: TextureLibrary? = nil) {
        self.bounds = bounds
        self.library = library
        let storage = Storage(version: 0, bounds: bounds, chunks: [:])
        state = OSAllocatedUnfairLock(initialState: State(storage: storage, bytes: storage.bytes))
        library?.accountLayer(ObjectIdentifier(self), bytes: storage.bytes)
    }

    deinit {
        library?.releaseLayer(ObjectIdentifier(self))
    }

    /// The current version.
    public func snapshot() -> Snapshot {
        state.withLock { Snapshot(storage: $0.storage) }
    }

    /// What the layer holds now, in bytes: its chunks' arrays and palettes, its table and a fixed overhead.
    public var bytes: Int {
        state.withLock { $0.bytes }
    }

    /// How many chunks edits have rebuilt since the layer was made (E-LAYER-2). A frame rebuilds none.
    public var rebuilds: Int {
        state.withLock { $0.rebuilds }
    }

    /// Clears every tile in `clearing` (the part of it inside the layer's bounds), then sets `setting` in order,
    /// a later tile on one lattice point replacing an earlier one, and returns the new version. Every chunk the
    /// region or a set tile falls in, and that holds a tile before or after, is rebuilt; no other is (E-LAYER-2).
    /// An edit that touches no such chunk changes nothing and returns the version as it was.
    ///
    /// All or nothing: throws `invalidLayerEdit` for a tile that breaks a rule of `Tile` or lies outside the
    /// bounds, and then nothing of the edit is applied (E-LAYER-3).
    @discardableResult
    public func edit(clearing region: GridBounds? = nil, setting tiles: [Tile] = []) throws(EngineError) -> Snapshot {
        for (index, tile) in tiles.enumerated() {
            do throws(TileFault) {
                try tile.check()
            } catch {
                throw .invalidLayerEdit(.tile(index: index, error))
            }
            guard bounds.i.contains(tile.at.i), bounds.j.contains(tile.at.j) else {
                throw .invalidLayerEdit(.outsideBounds(index: index))
            }
        }
        // The region inside the bounds; nil when they do not meet.
        var inside: GridBounds?
        if let region, region.i.overlaps(bounds.i), region.j.overlaps(bounds.j) {
            inside = GridBounds(i: region.i.clamped(to: bounds.i), j: region.j.clamped(to: bounds.j))
        }
        let cleared = inside
        return state.withLock { state in
            let current = state.storage
            var settings = [ChunkAddress: [Tile]]()
            for tile in tiles {
                settings[ChunkAddress(containing: tile.at), default: []].append(tile)
            }
            var touched = Set(settings.keys)
            if let cleared {
                let rows = (cleared.j.lowerBound >> TileLayer.chunkShift)...(cleared.j.upperBound >> TileLayer.chunkShift)
                let columns = (cleared.i.lowerBound >> TileLayer.chunkShift)...(cleared.i.upperBound >> TileLayer.chunkShift)
                for address in current.chunks.keys where rows.contains(address.j) && columns.contains(address.i) {
                    touched.insert(address)
                }
            }
            guard !touched.isEmpty else { return Snapshot(storage: current) }
            var chunks = current.chunks
            for address in touched {
                chunks[address] = TileLayer.rebuild(
                    current.chunks[address], at: address, clearing: cleared, setting: settings[address] ?? [])
            }
            // A layer cleared whole lets go of its table too: it costs what an empty layer costs.
            if chunks.isEmpty {
                chunks = [:]
            }
            let storage = Storage(version: current.version + 1, bounds: bounds, chunks: chunks)
            state.storage = storage
            state.rebuilds += touched.count
            state.bytes = storage.bytes
            library?.accountLayer(ObjectIdentifier(self), bytes: state.bytes)
            return Snapshot(storage: storage)
        }
    }

    /// `chunk` at `address` with `clearing` cleared and `setting` set: decoded, edited and encoded again with a
    /// palette of the looks still shown, in the order first shown. Nil when nothing is left.
    static func rebuild(_ chunk: Chunk?, at address: ChunkAddress, clearing: GridBounds?, setting: [Tile]) -> Chunk? {
        var looks = [TileLook?](repeating: nil, count: cellsPerChunk)
        var levels = [UInt8](repeating: 0, count: cellsPerChunk)
        if let chunk {
            for cell in 0..<cellsPerChunk where chunk.cells[cell] != 0 {
                looks[cell] = chunk.looks[Int(chunk.cells[cell]) - 1]
                levels[cell] = chunk.levels[cell]
            }
        }
        let origin = address.origin
        let last = chunkSide - 1
        if let clearing {
            for cell in 0..<cellsPerChunk {
                let i = origin.i &+ (cell & last), j = origin.j &+ (cell >> chunkShift)
                if clearing.i.contains(i) && clearing.j.contains(j) {
                    looks[cell] = nil
                }
            }
        }
        for tile in setting {
            let cell = ((tile.at.j & last) << chunkShift) | (tile.at.i & last)
            looks[cell] = TileLook(tile)
            levels[cell] = UInt8(tile.level)
        }
        var palette = [TileLook]()
        var place = [TileLook: UInt16]()
        var cells = [UInt16](repeating: 0, count: cellsPerChunk)
        var count = 0, highest = 0
        for cell in 0..<cellsPerChunk {
            guard let look = looks[cell] else {
                levels[cell] = 0
                continue
            }
            if let known = place[look] {
                cells[cell] = known
            } else {
                palette.append(look)
                let index = UInt16(palette.count)
                place[look] = index
                cells[cell] = index
            }
            count += 1
            highest = max(highest, Int(levels[cell]))
        }
        guard count > 0 else { return nil }
        return Chunk(cells: cells, levels: levels, looks: palette, count: count, maxLevel: highest)
    }
}
