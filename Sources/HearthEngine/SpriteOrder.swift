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
public struct SpriteOrder: Sendable, Hashable, Comparable {
    public var band: Int
    public var depth: Float
    public var id: Int
    public var part: Int

    public init(band: Int = 0, depth: Float, id: Int, part: Int = 0) {
        self.band = band
        self.depth = depth
        self.id = id
        self.part = part
    }

    public static func < (a: SpriteOrder, b: SpriteOrder) -> Bool {
        (a.band, a.depth, a.id, a.part) < (b.band, b.depth, b.id, b.part)
    }

    /// The order `sprites` are drawn in, as indices into it: those without a key first, in the order given, then
    /// those with one, by the key alone. Pure, and independent of the order the keyed sprites were given in.
    /// Throws `invalidSprite` for a depth that is not finite (`valueNotFinite`) and for the later of two sprites
    /// with one key (`duplicateOrder`, naming the earlier).
    ///
    /// The box sort (#24, D14) replaces the body: bands stay outermost and this key orders unrelated pairs.
    ///
    /// `tieBreak` is off only in E-SORT-2's control: the key is then (`band`, `depth`) and equal keys keep the
    /// order given, which is the flicker the id exists to prevent.
    static func drawOrder(of sprites: [Sprite], tieBreak: Bool = true) throws(EngineError) -> [Int] {
        var order = [Int]()
        order.reserveCapacity(sprites.count)
        var keyed = [(key: SpriteOrder, index: Int)]()
        keyed.reserveCapacity(sprites.count)
        for (index, sprite) in sprites.enumerated() {
            guard let key = sprite.order else {
                order.append(index)
                continue
            }
            guard key.depth.isFinite else {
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
                (a.key.band, a.key.depth, a.index) < (b.key.band, b.key.depth, b.index)
            }
        }
        order.append(contentsOf: keyed.lazy.map(\.index))
        return order
    }

    private typealias Keyed = (key: SpriteOrder, index: Int)

    /// Sorts in place, ascending by `precedes`, a strict total order (so that stability is not a question). A heap
    /// sort: the standard library's sort allocates a number of buffers that grows with the count, and a frame
    /// allocates per frame only (E-BATCH-6).
    private static func sort(_ items: inout [Keyed], by precedes: (Keyed, Keyed) -> Bool) {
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
