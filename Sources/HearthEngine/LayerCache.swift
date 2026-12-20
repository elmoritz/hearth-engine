extension FramePlan {
    /// What the plan keeps of the retained layers' walks from one frame to the next (E-LAYER-12), so that a frame
    /// whose layers, projection, camera and target are those of the frame before gathers no tile and orders none
    /// again. It changes what a plan costs and never what it returns (invariant 2): an entry is what `gather`
    /// returned for its key, and the key is everything the walk and its order read besides the snapshots' tiles,
    /// which a snapshot never changes (E-LAYER-3). The key holds the snapshots themselves, so no storage it names
    /// can be freed and its identity given to another version while the entry stands.
    ///
    /// One entry per walk: the ground's (`FrameDescription.tileLayers`) and, apart from it, the overlay layers'.
    /// A frame with no tile in a walk drops that walk's entry, so a cache holds no snapshot past the frame after
    /// its last use. Not `Sendable`: its owner plans on one actor (`MetalFrameSubmitter`, beside `BoxSort.Cache`).
    final class LayerCache {
        /// What a walk and its order read besides the snapshots' tiles: the snapshots, by storage identity, the
        /// projection, the camera and target the walk culls against, the controls (culling, padding, chunk
        /// origin, the order across groups among them) and the walk's visible-tile ceiling (E-LAYER-7), so a
        /// kept walk is handed back only under the ceiling it passed.
        struct Key: Equatable {
            var layers: [TileLayer.Snapshot]
            var projection: GridProjection?
            var camera: Camera?
            var target: RenderTarget
            var controls: RenderOptions.Controls
            var limit: Int
        }

        /// One walk's visible tiles, layer by layer, and where each layer's end, as `gather` returned them; and
        /// the walk's `tileOrder` once a frame without loose tiles asked for it (`.some(nil)`: nothing ordered).
        struct Entry {
            var key: Key
            var tiles: [Tile]
            var ends: [Int]
            var order: [Int]?? = nil
        }

        private(set) var ground: Entry?
        private(set) var overlay: Entry?
        /// How many walks were handed a kept entry: what a test of its owner reads.
        private(set) var hits = 0
        /// Test hook for E-LAYER-12's control: a key compared without its camera.
        let keyedOnCamera: Bool

        init(keyedOnCamera: Bool = true) {
            self.keyedOnCamera = keyedOnCamera
        }

        /// The kept entry of the walk (`overlay` or the ground's) when its key is `key`; nil otherwise.
        func entry(for key: Key, overlay: Bool) -> Entry? {
            guard let kept = overlay ? self.overlay : ground else { return nil }
            let a = kept.key
            guard a.layers == key.layers, a.projection == key.projection, a.target == key.target, a.controls == key.controls,
                a.limit == key.limit, !keyedOnCamera || a.camera == key.camera
            else { return nil }
            hits += 1
            return kept
        }

        /// Keeps `entry` as the walk's, in place of what it held; nil drops it.
        func keep(_ entry: Entry?, overlay: Bool) {
            if overlay {
                self.overlay = entry
            } else {
                ground = entry
            }
        }

        /// Keeps `order` as the order of the walk's entry, which is the frame's being planned.
        func keep(order: [Int]?, overlay: Bool) {
            if overlay {
                self.overlay?.order = .some(order)
            } else {
                ground?.order = .some(order)
            }
        }
    }
}
