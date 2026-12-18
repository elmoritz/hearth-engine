extension FramePlan {
    /// How a frame's tile depths become the depth a vertex is rasterised at (E-ELEV-4, E-PASS-3): the frame's
    /// nearest ground vertex at 0 and its farthest at 1, `GridProjection.depth(of:)` mapped affinely between them,
    /// so a nearer surface has the smaller value. Computed in `Double` and narrowed once, so a lattice point at
    /// one level is one bit pattern in every draw that has it, as its position is (D7). A plan names no graphics
    /// API: this is a number per corner (`Corners.depth`, `Placement.depth`).
    struct DepthRange: Equatable {
        /// The greatest `depth(of:)` of the frame's ground vertices: the one nearest the viewer.
        let nearest: Double
        /// The least: the one farthest from the viewer.
        let farthest: Double

        /// A range from `nearest` down to `farthest`, or nil where there is none to map: ends that are not
        /// finite, that are equal or in the wrong order, or a span past a `Double`.
        init?(nearest: Double, farthest: Double) {
            guard nearest.isFinite, farthest.isFinite, nearest > farthest, (nearest - farthest).isFinite else { return nil }
            self.nearest = nearest
            self.farthest = farthest
        }

        /// The depth `depth` is rasterised at: `(nearest - depth) / (nearest - farthest)`. Not clamped: a ground
        /// vertex's own sum can round past the range by its last bits, and an overlay tile above every ground
        /// tile or below one lies outside it. The back end clamps each fragment's depth to `0...1` instead of
        /// clipping the primitive (`MTLDepthClipMode.clamp`), so the order inside the range is exact and what lies
        /// beyond it is nearer than all of it or farther.
        func z(of depth: Double) -> Float {
            Float((nearest - depth) / (nearest - farthest))
        }
    }

    /// The range of every vertex the frame's ground is drawn on: each tile of the layers (`ground`, their visible
    /// tiles) and of `loose`, from its ground to its top. The overlay layers are left out, so the ground's draws
    /// are the same values with overlay layers and without (E-LAYER-10). One `depth(of:)` per tile, of its
    /// lattice point on the ground, and the outline's extremes found once: a vertex is that point plus an outline
    /// offset and its level, and `depth` is affine in all three. Nil where the range has no extent or is not
    /// finite (`DepthRange.init`): the frame then plans no depth. Allocates nothing.
    static func depthRange(ground: [Tile], loose: [Tile], on projection: GridProjection) -> DepthRange? {
        let (a, b) = projection.heightInPlane
        var low = Double.infinity, high = -Double.infinity
        for vertex in projection.outline {
            let offset = -a * Double(vertex.i) - b * Double(vertex.j)
            low = min(low, offset)
            high = max(high, offset)
        }
        var nearest = -Double.infinity, farthest = Double.infinity
        func add(_ tile: Tile) {
            let base = projection.depth(of: GridPoint(i: Double(tile.at.i), j: Double(tile.at.j)))
            nearest = max(nearest, base + Double(tile.level) + high)
            farthest = min(farthest, base + low)
        }
        for tile in ground {
            add(tile)
        }
        for tile in loose {
            add(tile)
        }
        return DepthRange(nearest: nearest, farthest: farthest)
    }

    /// The depths of `tile`'s four vertices at `level` in `range`, in the outline's order: each the lattice point
    /// `(i, j, level)` of `GridProjection.tileVertex`, summed from the same integers, so the vertices two draws
    /// share have the same depth bit for bit, as they have the same position (E-ELEV-4).
    static func depths(
        of tile: LatticePoint, on projection: GridProjection, level: Int, in range: DepthRange
    ) -> SIMD4<Float> {
        func z(_ index: Int) -> Float {
            let offset = projection.outline[index]
            let point = GridPoint(i: Double(tile.i &+ offset.i), j: Double(tile.j &+ offset.j), h: Double(level))
            return range.z(of: projection.depth(of: point))
        }
        return SIMD4(z(0), z(1), z(2), z(3))
    }
}
