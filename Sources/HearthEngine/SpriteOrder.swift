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

    /// The order `sprites` are drawn in, as indices into it: those without a key first, in the order given, then
    /// those with one, by the key alone. Pure, and independent of the order the keyed sprites were given in.
    /// A key without a depth gets `projection`'s depth of its sprite's grid point first (E-GRID-5).
    /// Throws `invalidSprite` for a depth that is not finite (`valueNotFinite`), for a key without a depth on
    /// a sprite without a grid point or in a frame without a projection (`depthWithoutGrid`), and for the later
    /// of two sprites with one key (`duplicateOrder`, naming the earlier).
    ///
    /// The box sort (#24, D14) replaces the body: bands stay outermost and this key orders unrelated pairs.
    ///
    /// `tieBreak` is off only in E-SORT-2's control: the key is then (`band`, `depth`) and equal keys keep the
    /// order given, which is the flicker the id exists to prevent.
    static func drawOrder(
        of sprites: [Sprite], projection: GridProjection? = nil, tieBreak: Bool = true
    ) throws(EngineError) -> [Int] {
        var order = [Int]()
        order.reserveCapacity(sprites.count)
        var keyed = [(key: SpriteOrder, index: Int)]()
        keyed.reserveCapacity(sprites.count)
        for (index, sprite) in sprites.enumerated() {
            guard var key = sprite.order else {
                order.append(index)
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
            keyed.append((key, index))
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
        order.append(contentsOf: keyed.lazy.map(\.index))
        return order
    }

    private typealias Keyed = (key: SpriteOrder, index: Int)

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
