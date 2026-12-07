/// The space a sprite takes up on the grid, for the box sort (D14, E-SORT-3): a box in grid units, `min` to `max`
/// along `i`, `j` and the height `h`, **relative to the sprite's grid point** (`Sprite.grid`), as the sprite's
/// `rect` is. A sprite that moves moves its grid point and its box goes with it.
///
/// Every number is finite and each `min` is at most its `max` (`SpriteFault.valueNotFinite`, `.boxInverted`);
/// a side of length 0 is a flat box: a road, a rug, a shadow on the ground.
public struct SortBox: Sendable, Hashable {
    public var min: GridPoint
    public var max: GridPoint

    public init(min: GridPoint, max: GridPoint) {
        self.min = min
        self.max = max
    }

    /// A box whose ground corner is the sprite's grid point: `footprintI` by `footprintJ` tiles, `height` tall.
    public init(footprintI: Double, footprintJ: Double, height: Double) {
        self.init(min: GridPoint(i: 0, j: 0, h: 0), max: GridPoint(i: footprintI, j: footprintJ, h: height))
    }
}

/// A cycle of the box sort's "behind" relation (E-SORT-8): boxes of one band each of which is behind the next,
/// the last behind the first. No order draws all of them right; the sort breaks it deterministically and the
/// frame loop reports it (`EngineWarning.sortCycle`). The art fix is slicing (E-RIG-4).
public struct SortCycle: Sendable, Hashable {
    /// The band its boxes are in.
    public var band: Int
    /// The ids of the keys of its boxes, ascending, each once: two slices of one asset are one id.
    public var ids: [Int]

    public init(band: Int, ids: [Int]) {
        self.band = band
        self.ids = ids
    }
}

/// What one sort of a frame's sprites cost (`SpriteOrder.sortCost(of:)`).
package struct SortCost: Sendable, Hashable {
    /// The sprites the sort ordered: every sprite of the frame.
    package let sprites: Int
    /// The pairs of boxes it tested (`BoxSort.Result.pairTests`).
    package let pairTests: Int
    /// The cycles it broke.
    package let cycles: Int
}

/// Where a sprite is drawn among the others: a total order key (E-SORT-1).
///
/// Sprites are drawn in ascending order of (`band`, `depth`, `id`, `part`), so the greater key is on top. `band`
/// is the outermost layer (ground, objects, overlays); `depth` is the caller's own depth number, honoured as it
/// is given, whatever its scale; `id` is a number that stays with the thing drawn from frame to frame, and
/// decides between two sprites at one depth, so equal depths never flicker (E-SORT-2); `part` tells the pieces
/// of one thing apart: an asset sliced into a back and a front edge is two sprites with one `id`, two parts and
/// two depths, and other sprites draw between them (E-RIG-4).
///
/// Two sprites of one frame with the same key are refused (`SpriteFault.duplicateOrder`): the order is total
/// or the frame is not drawn. A depth that is not finite is refused too. `-0` and `0` are one depth.
///
/// `depth` may be left out (E-GRID-5): the frame then gives the sprite the depth of its grid point along the
/// projection's view direction (`GridProjection.depth(of:)`), which needs a `Sprite.grid` and a
/// `FrameDescription.projection` (`SpriteFault.depthWithoutGrid` otherwise). A depth the caller writes wins.
public struct SpriteOrder: Sendable, Hashable, Comparable {
    public var band: Int
    /// The caller's depth, or `nil` for the projection's depth of the sprite's grid point.
    public var depth: Float?
    public var id: Int
    public var part: Int

    public init(band: Int = 0, depth: Float? = nil, id: Int, part: Int = 0) {
        self.band = band
        self.depth = depth
        self.id = id
        self.part = part
    }

    /// The depth the key is compared by. A key whose depth is left to the grid has none until a frame resolves
    /// it, and compares before every depth of its band.
    var comparedDepth: Float { depth ?? -.infinity }

    public static func < (a: SpriteOrder, b: SpriteOrder) -> Bool {
        (a.band, a.comparedDepth, a.id, a.part) < (b.band, b.comparedDepth, b.id, b.part)
    }

    /// The order `sprites` are drawn in, as indices into it: `sorted(of:projection:tieBreak:)`'s order.
    static func drawOrder(
        of sprites: [Sprite], projection: GridProjection? = nil, tieBreak: Bool = true
    ) throws(EngineError) -> [Int] {
        try sorted(of: sprites, projection: projection, tieBreak: tieBreak).order
    }

    /// The sort of a frame's sprites alone, as the frame plan runs it with its default options, and what it
    /// cost: how many sprites it ordered, the box pairs it tested and the cycles it broke (HE-133, E-BENCH-3).
    /// For a measurement off the frame path (the harness's device run); it throws what `sorted` throws. It
    /// hands the sort no cache (E-SORT-9), so every call is the full sort of the frame, the number D-SORT-1's
    /// "full re-sort" names: what a frame costs when every box moved since the frame before.
    package static func sortCost(of frame: FrameDescription) throws(EngineError) -> SortCost {
        let sorted = try sorted(of: frame.sprites, projection: frame.projection)
        return SortCost(sprites: sorted.order.count, pairTests: sorted.pairTests, cycles: sorted.cycles.count)
    }

    /// The order `sprites` are drawn in, as indices into it, with what the box sort found: those without a key
    /// first, in the order given, then those with one, band by band. Within a band a sprite with a box
    /// (`Sprite.box`) is drawn after every boxed sprite its box is in front of, and everything else by the key
    /// (D14, `BoxSort`): with no box in a band, by the key alone (E-SORT-1). Pure, and independent of the order
    /// the keyed sprites were given in. A key without a depth gets `projection`'s depth of its sprite's grid
    /// point first (E-GRID-5).
    ///
    /// Throws `invalidSprite` for a depth that is not finite (`valueNotFinite`), for a key without a depth on a
    /// sprite without a grid point or in a frame without a projection (`depthWithoutGrid`), for a box that is
    /// not finite (`valueNotFinite`), inverted (`boxInverted`) or on a sprite without a grid point or in a frame
    /// without a projection (`boxWithoutGrid`), and for the later of two sprites with one key (`duplicateOrder`,
    /// naming the earlier), whatever their boxes. A frame without a box takes no step of the box sort.
    ///
    /// `tieBreak` is off only in E-SORT-2's control: the key is then (`band`, `depth`) and equal keys keep the
    /// order given, which is the flicker the id exists to prevent. `boxSort` is off only in E-SORT-3's control:
    /// boxes are checked and then ignored.
    ///
    /// `cache` is what the box sort kept of the frame it last ordered through it (E-SORT-9, `BoxSort.Cache`):
    /// the result's order and cycles are the same with one and without, and `pairTests` and `resorted` say what
    /// the frame cost. It is read and written only by a frame that reaches the box sort with the tie-break on.
    static func sorted(
        of sprites: [Sprite], projection: GridProjection? = nil, tieBreak: Bool = true, boxSort: Bool = true,
        cache: BoxSort.Cache? = nil
    ) throws(EngineError) -> BoxSort.Result {
        var result = BoxSort.Result()
        result.order.reserveCapacity(sprites.count)
        var keyed = [Keyed]()
        keyed.reserveCapacity(sprites.count)
        var boxed = false
        for (index, sprite) in sprites.enumerated() {
            guard var key = sprite.order else {
                result.order.append(index)
                continue
            }
            if key.depth == nil {
                guard let projection, let grid = sprite.grid else {
                    throw .invalidSprite(index: index, .depthWithoutGrid)
                }
                // A grid point that is not finite is named as itself, not as the depth it would give.
                try sprite.eachGridValue { (name, value) throws(EngineError) in
                    guard value.isFinite else { throw .invalidSprite(index: index, .valueNotFinite(name)) }
                }
                key.depth = Float(projection.depth(of: grid))
            }
            guard key.comparedDepth.isFinite else {
                throw .invalidSprite(index: index, .valueNotFinite(Sprite.PlacementValue.orderDepth.name))
            }
            var extent: BoxSort.Extent?
            do throws(SpriteFault) {
                if let (box, grid) = try sprite.checkedBox() {
                    // The sprite holds its box to a grid point; the frame must have the projection too.
                    guard projection != nil else { throw .boxWithoutGrid }
                    extent = BoxSort.Extent(box, at: grid)
                    boxed = true
                }
            } catch {
                throw .invalidSprite(index: index, error)
            }
            keyed.append((key, index, extent))
        }
        if tieBreak {
            // Equal keys sort by index, so the pair reported is the same however the sort moves them.
            sort(&keyed) { $0.key != $1.key ? $0.key < $1.key : $0.index < $1.index }
            for (earlier, later) in zip(keyed, keyed.dropFirst()) where earlier.key == later.key {
                throw .invalidSprite(index: later.index, .duplicateOrder(of: earlier.index))
            }
        } else {
            sort(&keyed) { a, b in
                (a.key.band, a.key.comparedDepth, a.index) < (b.key.band, b.key.comparedDepth, b.index)
            }
        }
        if boxed, boxSort, let projection {
            // Without the tie-break two sprites may have one key, and the cache finds a sprite by its key.
            BoxSort.order(keyed, view: BoxSort.View(projection), cache: tieBreak ? cache : nil, into: &result)
        } else {
            result.order.append(contentsOf: keyed.lazy.map(\.index))
        }
        return result
    }

    /// A keyed sprite on its way through the sort: its key with the depth resolved, its index in the frame and
    /// its box where it stands.
    typealias Keyed = (key: SpriteOrder, index: Int, box: BoxSort.Extent?)

    /// Sorts in place, ascending by `precedes`, a strict total order (so that stability is not a question). A heap
    /// sort: the standard library's sort allocates a number of buffers that grows with the count, and a frame
    /// allocates per frame only (E-BATCH-6). The one sort of the frame plan: a frame's raised tiles are ordered
    /// through it as well (`FramePlan.tileOrder`, E-ELEV-2).
    static func sort<Item>(_ items: inout [Item], by precedes: (Item, Item) -> Bool) {
        func sift(_ start: Int, below end: Int) {
            var root = start
            while 2 * root + 1 < end {
                var child = 2 * root + 1
                if child + 1 < end, precedes(items[child], items[child + 1]) {
                    child += 1
                }
                guard precedes(items[root], items[child]) else { return }
                items.swapAt(root, child)
                root = child
            }
        }
        for start in stride(from: items.count / 2 - 1, through: 0, by: -1) {
            sift(start, below: items.count)
        }
        for end in stride(from: items.count - 1, to: 0, by: -1) {
            items.swapAt(0, end)
            sift(0, below: end)
        }
    }
}
