/// A tile layer's content in a scene file (version 11, D16): beside its `name`, its `bounds` as
/// `{ "i": [low, high], "j": [low, high] }`, its `palette` (each distinct look once, a tile without `at` and
/// `level`, in the order the walk first meets it) and its `runs`, `{ "at": [i, j], "levels": [...], "looks":
/// [...] }` each: a stretch of tiles side by side from `at`, per tile its level and its look's place in the
/// palette. Rows ascend, and `i` ascends in a row. A layer without content writes `null` bounds and both lists
/// empty. `TileLayer.chunkSide` is not in the format.
extension SceneFileCodec {
    static func encode(_ layer: SceneTileLayer) -> SceneJSON {
        guard let snapshot = layer.snapshot else {
            return .object(["bounds": .null, "name": .string(layer.name), "palette": .array([]), "runs": .array([])])
        }
        let content = snapshot.content()
        let bounds = snapshot.bounds
        return .object([
            "bounds": .object([
                "i": .array([.int(bounds.i.lowerBound), .int(bounds.i.upperBound)]),
                "j": .array([.int(bounds.j.lowerBound), .int(bounds.j.upperBound)]),
            ]),
            "name": .string(layer.name),
            "palette": .array(content.palette.map { .object(lookMembers($0)) }),
            "runs": .array(content.runs.map { run in
                .object([
                    "at": .array([.int(run.at.i), .int(run.at.j)]), "levels": .array(run.levels.map { .int($0) }),
                    "looks": .array(run.looks.map { .int($0) }),
                ])
            }),
        ])
    }

    /// A layer of version 11. The codec holds the runs to what an edit cannot see (their order, that no place is
    /// said twice, their counts and their places in the palette) and one `TileLayer.edit` holds the tiles to a
    /// layer's own rules, a level in range and a point inside the bounds, so those rules stay in one place.
    static func decodeTileLayer(_ value: SceneValue, version: Int) throws(EngineError) -> SceneTileLayer {
        let members = try value.members(exactly: ["bounds", "name", "palette", "runs"])
        // The keys are asked for in their order, so a layer that lacks several is refused at the first.
        let boundsValue = try members.value("bounds")
        let name = try members.value("name").string()
        let paletteValue = try members.value("palette"), runsValue = try members.value("runs")
        let entries = try paletteValue.elements(), runValues = try runsValue.elements()
        if boundsValue.isNull {
            // A layer without content: it has no place to hold a tile.
            guard entries.isEmpty else { throw paletteValue.failure("a layer without bounds holds no tiles") }
            guard runValues.isEmpty else { throw runsValue.failure("a layer without bounds holds no tiles") }
            return SceneTileLayer(name: name)
        }
        let bounds = try decodeBounds(boundsValue)
        var palette = [TileLook]()
        for entry in entries {
            let look = try entry.members(exactly: ["cliff", "crossfade", "desaturate", "dim", "fill", "overlay"])
            palette.append(TileLook(try decodeLook(look, version: version, at: LatticePoint(i: 0, j: 0), level: 0)))
        }
        var used = [Bool](repeating: false, count: palette.count)
        var tiles = [Tile]()
        // How many tiles came before each run, so that a tile an edit refuses is named by its run.
        var starts = [Int]()
        // The last tile of the run before: the next run begins after it in walk order.
        var last: LatticePoint?
        for run in runValues {
            let content = try run.members(exactly: ["at", "levels", "looks"])
            let atValue = try content.value("at")
            let at = try atValue.elements()
            guard at.count == 2 else { throw atValue.failure("expected i and j") }
            let i = try at[0].int(), j = try at[1].int()
            let looksValue = try content.value("looks"), levelsValue = try content.value("levels")
            let looks = try looksValue.elements(), levels = try levelsValue.elements()
            guard !looks.isEmpty else { throw looksValue.failure("a run holds at least one tile") }
            guard levels.count == looks.count else {
                throw levelsValue.failure("\(levels.count) levels for \(looks.count) looks")
            }
            let (end, overflow) = i.addingReportingOverflow(looks.count - 1)
            guard !overflow else { throw run.failure("the run ends past the integer range") }
            if let last {
                guard j > last.j || (j == last.j && i > last.i) else {
                    throw atValue.failure("the run begins at or before the end of the run before it; runs go row by row, then along i")
                }
            }
            last = LatticePoint(i: end, j: j)
            starts.append(tiles.count)
            for (offset, lookValue) in looks.enumerated() {
                let look = try lookValue.int()
                guard palette.indices.contains(look) else {
                    throw lookValue.failure("\(look) is not one of the layer's \(palette.count) palette entries")
                }
                used[look] = true
                tiles.append(palette[look].tile(at: LatticePoint(i: i + offset, j: j), level: try levels[offset].int()))
            }
        }
        // A look no tile shows would not be written back.
        if let unused = used.firstIndex(of: false) {
            throw entries[unused].failure("no run uses this palette entry")
        }
        let layer = TileLayer(bounds: bounds)
        do throws(EngineError) {
            return SceneTileLayer(name: name, snapshot: try layer.edit(setting: tiles))
        } catch .invalidLayerEdit(let fault) {
            let index: Int
            let reason: String
            switch fault {
            case .tile(let tile, let tileFault): (index, reason) = (tile, "\(tileFault)")
            case .outsideBounds(let tile): (index, reason) = (tile, "it is outside the layer's bounds")
            }
            // The run that holds the tile: the last that starts at or before it.
            let run = (starts.firstIndex { $0 > index } ?? starts.count) - 1
            throw runValues[run].failure("tile \(index - starts[run]): \(reason)")
        } catch {
            throw value.failure("\(error)")  // cov:allow - an edit throws nothing but invalidLayerEdit
        }
    }

    /// Bounds as a `GridBounds` holds them: each range ascending and inside `-GridBounds.limit...GridBounds.limit`.
    /// A range the other way round would trap as a `ClosedRange`, and one past the limit would be clamped and so
    /// written back as other bounds.
    private static func decodeBounds(_ value: SceneValue) throws(EngineError) -> GridBounds {
        let members = try value.members(exactly: ["i", "j"])
        func range(_ key: String) throws(EngineError) -> ClosedRange<Int> {
            let rangeValue = try members.value(key)
            let ends = try rangeValue.elements()
            guard ends.count == 2 else { throw rangeValue.failure("expected the low and the high end") }
            let low = try ends[0].int(), high = try ends[1].int()
            guard low <= high else { throw rangeValue.failure("\(low) is above \(high)") }
            let limit = -GridBounds.limit...GridBounds.limit
            guard limit.contains(low), limit.contains(high) else { throw rangeValue.failure("outside \(limit)") }
            return low...high
        }
        return GridBounds(i: try range("i"), j: try range("j"))
    }
}
