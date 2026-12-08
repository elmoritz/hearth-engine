/// Sight as one row per source cell, computed once from a level map (D26, E-SIGHT-3): which of the target cells
/// an eye on the source sees, how far each is and how many levels below. Whatever decides by sight reads the
/// table; nothing computes a line of sight twice.
///
/// Which cells are sources and which are targets is the caller's: the table knows no rule of a game. What is
/// in reach, and any bonus for standing higher, is read off a sighting by the caller.
public struct SightTable: Sendable, Hashable {
    /// One target a source sees.
    public struct Sighting: Sendable, Hashable {
        /// The index into `SightTable.targets`.
        public let target: Int
        /// The square of the distance between the two cell centres on the ground plane, in tiles: exact. A
        /// caller that wants the distance takes the root itself.
        public let distanceSquared: Int
        /// The source cell's level minus the target cell's; negative when the target stands higher.
        public let levelsAbove: Int
    }

    /// What an eye on one source cell sees.
    public struct Row: Sendable, Hashable {
        public let source: LatticePoint
        /// The source cell's level.
        public let level: Int
        /// Every target the line of sight reaches clear, ascending by index, at any distance.
        public let sightings: [Sighting]
    }

    /// The target cells, as given. A cell named twice is two targets.
    public let targets: [LatticePoint]
    /// One row per source, in the order the sources were given.
    public let rows: [Row]
    /// The index of a source's row. Read by key only, never iterated: a dictionary's order is not stable.
    private let rowIndex: [LatticePoint: Int]

    /// The table of `map` seen with `rule`. Throws `SightFault.offMap` for a source or a target that is not on
    /// the map and `duplicateSource` for a cell named twice as a source; the sources are judged first, in order.
    public init(map: LevelMap, rule: SightRule, sources: [LatticePoint], targets: [LatticePoint]) throws(SightFault) {
        try self.init(map: map, rule: rule, sources: sources, targets: targets, visiting: Array(sources.indices))
    }

    /// Builds the rows visiting the sources in `order`, a permutation of their indices, each row written into
    /// its source's slot, so the order cannot reach the table. `slotted` off is E-SIGHT-3's negative control:
    /// the rows as visited.
    init(
        map: LevelMap, rule: SightRule, sources: [LatticePoint], targets: [LatticePoint], visiting order: [Int],
        slotted: Bool = true
    ) throws(SightFault) {
        var rowIndex = [LatticePoint: Int](minimumCapacity: sources.count)
        for (index, source) in sources.enumerated() {
            guard map.contains(source) else { throw .offMap(source) }
            guard rowIndex.updateValue(index, forKey: source) == nil else { throw .duplicateSource(source) }
        }
        for target in targets where !map.contains(target) {
            throw .offMap(target)
        }

        var slots = [Row?](repeating: nil, count: sources.count)
        var visited = [Row]()
        for index in order {
            let source = sources[index]
            let level = map.levels[source.j * map.width + source.i]
            var sightings = [Sighting]()
            for (targetIndex, target) in targets.enumerated() where rule.clear(from: source, to: target, on: map) {
                let di = target.i - source.i
                let dj = target.j - source.j
                sightings.append(
                    Sighting(
                        target: targetIndex, distanceSquared: di * di + dj * dj,
                        levelsAbove: level - map.levels[target.j * map.width + target.i]))
            }
            let row = Row(source: source, level: level, sightings: sightings)
            slots[index] = row
            visited.append(row)
        }
        self.targets = targets
        self.rows = slotted ? slots.compactMap { $0 } : visited
        self.rowIndex = rowIndex
    }

    /// The row of a source cell; nil for a cell that is not a source.
    public func row(at source: LatticePoint) -> Row? {
        rowIndex[source].map { rows[$0] }
    }

    /// FNV-1a 64 over the targets and every row, in their order: the same table gives the same digest in every
    /// process. The integers, each as eight bytes: the number of targets and each target's `i` and `j`; the
    /// number of rows and per row its source's `i` and `j`, its level, the number of its sightings and per
    /// sighting its target, its squared distance and its level difference.
    public var digest: UInt64 {
        var digest = StableDigest()
        digest.add(targets.count)
        for target in targets {
            digest.add(target.i)
            digest.add(target.j)
        }
        digest.add(rows.count)
        for row in rows {
            digest.add(row.source.i)
            digest.add(row.source.j)
            digest.add(row.level)
            digest.add(row.sightings.count)
            for sighting in row.sightings {
                digest.add(sighting.target)
                digest.add(sighting.distanceSquared)
                digest.add(sighting.levelsAbove)
            }
        }
        return digest.value
    }
}
