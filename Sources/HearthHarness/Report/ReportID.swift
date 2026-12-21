import HearthEngine

/// The id of a report's drawable, in one grammar for the writer and the reader (HE-146): `tile:<index>`,
/// `quad:<index>`, `sprite:<index>` and `bar:<index>` name a place in the description; `layer:<n>:<i>,<j>` and
/// `overlay:<n>:<i>,<j>` a tile of the layer at place `n` of the frame's `tileLayers` or `overlayLayers`, at
/// lattice point (`i`, `j`). Every number is a decimal in its one spelling: no sign on a place, no leading zero,
/// no `+`, `-0` not a coordinate.
enum ReportID: Equatable {
    case tile(Int)
    case quad(Int)
    case sprite(Int)
    case bar(Int)
    case layer(Int, LatticePoint)
    case overlay(Int, LatticePoint)
    #if DEBUG
    /// A debug shape of a draw list (HE-12, debug builds only): `debug:<index>`. Never read back.
    case debug(Int)
    #endif

    init(_ source: DrawList.Source) {
        switch source {
        case .quad(let index): self = .quad(index)
        case .sprite(let index): self = .sprite(index)
        case .tile(let index): self = .tile(index)
        case .bar(let index): self = .bar(index)
        case .layerTile(let layer, let at): self = .layer(layer, at)
        case .overlayTile(let layer, let at): self = .overlay(layer, at)
        #if DEBUG
        // A scene file refuses a frame with debug shapes, so no report holds one; the name is the list's own.
        case .debug(let index): self = .debug(index)
        #endif
        }
    }

    var text: String {
        switch self {
        case .tile(let index): "tile:\(index)"
        case .quad(let index): "quad:\(index)"
        case .sprite(let index): "sprite:\(index)"
        case .bar(let index): "bar:\(index)"
        case .layer(let layer, let at): "layer:\(layer):\(at.i),\(at.j)"
        case .overlay(let layer, let at): "overlay:\(layer):\(at.i),\(at.j)"
        #if DEBUG
        case .debug(let index): "debug:\(index)"
        #endif
        }
    }

    /// The layer tile's list (`true` for `overlayLayers`), place and lattice point; nil for any other id.
    var layerTile: (overlay: Bool, layer: Int, at: LatticePoint)? {
        switch self {
        case .layer(let layer, let at): (false, layer, at)
        case .overlay(let layer, let at): (true, layer, at)
        case .tile, .quad, .sprite, .bar: nil
        #if DEBUG
        case .debug: nil
        #endif
        }
    }

    /// The id `text` spells, or nil for a string of no form.
    init?(_ text: String) {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        let places: [String: (Int) -> ReportID] = ["tile": ReportID.tile, "quad": ReportID.quad, "sprite": ReportID.sprite, "bar": ReportID.bar]
        switch (parts[0], parts.count) {
        case (let kind, 2):
            guard let make = places[kind], let index = Self.place(parts[1]) else { return nil }
            self = make(index)
        case ("layer", 3), ("overlay", 3):
            let point = parts[2].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard let layer = Self.place(parts[1]), point.count == 2, let i = Self.coordinate(point[0]),
                let j = Self.coordinate(point[1])
            else { return nil }
            self = parts[0] == "layer" ? .layer(layer, LatticePoint(i: i, j: j)) : .overlay(layer, LatticePoint(i: i, j: j))
        default: return nil
        }
    }

    /// A place in a list: a whole number from 0, written as Swift writes it.
    private static func place(_ text: String) -> Int? {
        guard let value = coordinate(text), value >= 0 else { return nil }
        return value
    }

    /// A lattice coordinate: any `Int`, written as Swift writes it.
    private static func coordinate(_ text: String) -> Int? {
        guard let value = Int(text), String(value) == text else { return nil }
        return value
    }
}
