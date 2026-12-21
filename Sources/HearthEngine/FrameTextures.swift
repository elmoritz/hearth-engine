extension FrameDescription {
    /// Every texture the frame names, each once, in the order first named (E-RPT-14): the quads in order; each
    /// sprite's stack layers and then its inserts; the loose tiles in order, each tile's `fill`, crossfade target,
    /// `overlay` and `cliff`; then the snapshots of `tileLayers` and then of `overlayLayers`, each one's chunks row
    /// by row and each chunk's distinct looks in the order its cells first show them, four fills each as a tile's.
    /// A colour names nothing, and bars hold only colours.
    ///
    /// What a replayer installs before it hands the frame to a renderer (the harness tool, the viewer): a name
    /// that is drawn and not installed is refused with `missingTexture`. A name the frame holds and never draws (a
    /// cliff on a tile at level 0, a crossfade at progress 0) is listed too. Not on the frame path: nothing that
    /// plans or draws a frame calls it. A layer is read through its chunks' palettes, never tile by tile.
    public var textureIDs: [TextureID] {
        var ids = [TextureID]()
        var seen = Set<TextureID>()
        func name(_ fill: Quad.Fill) {
            switch fill {
            case .color: break
            case .texture(let id), .region(let id, _, _):
                if seen.insert(id).inserted { ids.append(id) }
            }
        }
        for quad in quads {
            name(quad.fill)
        }
        for sprite in sprites {
            for element in sprite.stack {
                if case .layer(let layer) = element { name(layer.fill) }
            }
            for insert in sprite.inserts {
                name(insert.layer.fill)
            }
        }
        for tile in tiles {
            TileLook(tile).eachFill(name)
        }
        for snapshot in tileLayers + overlayLayers {
            snapshot.eachLook { $0.eachFill(name) }
        }
        return ids
    }
}

extension TileLook {
    /// Calls `body` with each fill of the look: the ground, the crossfade target, the overlay, the cliff, those
    /// it has. The one list of a tile's fills.
    func eachFill(_ body: (Quad.Fill) -> Void) {
        body(fill)
        if let crossfade { body(crossfade.to) }
        if let overlay { body(overlay) }
        if let cliff { body(cliff) }
    }
}

extension TileLayer.Snapshot {
    /// Calls `body` with each chunk's looks, the chunks row by row (`chunks`) and each chunk's palette in its
    /// order: the looks its cells show, each once a chunk, first shown first.
    func eachLook(_ body: (TileLook) -> Void) {
        for (_, chunk) in storage.chunks.sorted(by: { $0.key < $1.key }) {
            for look in chunk.looks {
                body(look)
            }
        }
    }
}
