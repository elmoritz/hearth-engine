extension FramePlan {
    /// The depth a sprite's art is tested at on a frame that plans depth (E-ELEV-5, HE-155): per fragment, the
    /// depth of the first point of the sprite's model the view ray through the pixel centre meets. One record per
    /// draw of the plan's sprite range (`spriteDepthStart` to the last draw), the shader's `SpriteDepth`, 48 bytes,
    /// packed after the instances (`write(to:)`).
    ///
    /// The model: a boxed sprite (`Sprite.box`, D14) is its box where the ray meets it, the box's entry along the
    /// ray; everywhere else on its rectangle, and for a sprite with a grid point and no box, an L-shaped card. The
    /// card's upright part is the vertical plane through its axis that holds the screen's horizontal direction,
    /// its foot the horizontal plane at the foot's height reaching toward the viewer: the axis is the grid point
    /// with its foot at height 0, or for a boxed sprite the centre of its footprint with its foot at the box's
    /// base, so that on the diamonds the card meets the box's left and right outline edges at the box's own depth
    /// and the art is not cut along the outline. A bar and a sprite without a grid point are `nearest` (depth 0)
    /// and pass every test, as before HE-155.
    ///
    /// The ray through a pixel is, relative to the grid point, the points `(g.i - a t, g.j - b t, t)` for the
    /// pixel's grid offset `g` on the grid point's plane and the height `t` (`GridProjection.depth(of:)`'s view
    /// step `(-a, -b, 1)`), and its depth there is `-a g.i - b g.j + t (1 + a^2 + b^2)` past the grid point's. So
    /// the shader needs the pixel's offset from the anchor and nothing else of the world: far from the origin only
    /// the anchor's `z` is large.
    struct SpriteDepth: Equatable {
        /// What the shader computes for a draw: `kind` in the record.
        enum Kind: UInt32 {
            /// Depth 0: a bar, a sprite without a grid point.
            case nearest = 0
            /// The L-shaped card.
            case card = 1
            /// The box where the ray meets it, the card elsewhere.
            case box = 2
        }

        /// The grid point in target pixels, computed in `Double` and narrowed once.
        var anchor: SIMD2<Float>
        /// The grid point's depth in the frame's range (`DepthRange`), moved toward the viewer by `bias`.
        var z: Float
        var kind: UInt32
        /// The box's minimum `i`, `j`, `h` relative to the grid point; `w` the card's foot height.
        var low: SIMD4<Float>
        /// The box's maximum `i`, `j`, `h` relative to the grid point; `w` the card's foot line: the target-pixel
        /// y of the card's axis at its foot, relative to the anchor.
        var high: SIMD4<Float>

        static let nearest = SpriteDepth(anchor: .zero, z: 0, kind: Kind.nearest.rawValue, low: .zero, high: .zero)

        /// How far toward the viewer a sprite's depth is moved, in depth units of `GridProjection.depth(of:)`: a
        /// sprite standing on a top, its foot and its box's base on that top's plane, would otherwise be decided
        /// against the top by the last bits of two sums. 1/64 of a unit is far above the error of either and far
        /// under the least step the ground can make; a sprite point less than that behind a ground surface shows.
        static let bias = 1.0 / 64

        /// The largest magnitude a record or frame value is narrowed to: a box or an offset of 16 million tiles is
        /// past any frame, and a finite value keeps the shader's arithmetic free of infinities.
        static let limit = Double(1 << 24)

        /// `value` narrowed to a `Float` within `±limit`.
        static func narrow(_ value: Double) -> Float {
            Float(min(max(value, -limit), limit))
        }

        /// The record of a sprite at `grid` with `box` (nil for none) on `projection`, under `camera`, in `range`.
        /// The grid point and the box are finite (`Sprite.check`).
        static func form(
            grid: GridPoint, box: SortBox?, projection: GridProjection, camera: Camera?, range: DepthRange
        ) -> SpriteDepth {
            let world = projection.worldPoint(of: grid)
            let pixel = camera?.pixel(of: world) ?? (x: world.x, y: world.y)
            let depth = projection.depth(of: grid) + bias
            var form = SpriteDepth(
                anchor: SIMD2(narrow(pixel.x), narrow(pixel.y)),
                z: narrow((range.nearest - depth) / (range.nearest - range.farthest)), kind: Kind.card.rawValue,
                low: .zero, high: .zero)
            guard let box else { return form }
            let scale = camera.map { $0.scale * $0.pixelsPerPoint } ?? 1
            let centreI = (box.min.i + box.max.i) / 2, centreJ = (box.min.j + box.max.j) / 2
            let line = (centreI * projection.i.y + centreJ * projection.j.y + box.min.h * projection.k.y) * scale
            form.kind = Kind.box.rawValue
            form.low = SIMD4(narrow(box.min.i), narrow(box.min.j), narrow(box.min.h), narrow(box.min.h))
            form.high = SIMD4(narrow(box.max.i), narrow(box.max.j), narrow(box.max.h), narrow(line))
            return form
        }

        /// The height, relative to the grid point, at which the view ray through `pixel` (target pixels) meets
        /// the sprite's model: the box's entry where the ray meets the box, else the card's. In `Float`, in the
        /// order `sprite_depth` in `Quad.metal` computes it: the statement the tests hold the GPU to.
        func height(at pixel: SIMD2<Float>, in frame: SpriteDepthFrame) -> Float {
            let d = pixel - anchor
            let g = d.x * frame.gridX + d.y * frame.gridY
            var t = max(low.w + (d.y - high.w) * frame.rise, low.w)
            if kind == Kind.box.rawValue {
                var from = low.z, to = high.z, hit = true
                SpriteDepth.clip(g.x, frame.view.x, low.x, high.x, &from, &to, &hit)
                SpriteDepth.clip(g.y, frame.view.y, low.y, high.y, &from, &to, &hit)
                if hit && from <= to { t = to }
            }
            return t
        }

        /// The depth `pixel` is tested at, in `0...1`: 0 for a `nearest` record, else the anchor's `z` moved along
        /// the ray to the height `height(at:in:)` finds.
        func z(at pixel: SIMD2<Float>, in frame: SpriteDepthFrame) -> Float {
            guard kind != Kind.nearest.rawValue else { return 0 }
            let d = pixel - anchor
            let g = d.x * frame.gridX + d.y * frame.gridY
            let offset = -frame.view.x * g.x - frame.view.y * g.y + height(at: pixel, in: frame) * frame.along
            return min(max(z + frame.zPerDepth * offset, 0), 1)
        }

        /// Narrows `low...high` to the heights at which a ray that is at `ground` on the grid point's plane and
        /// moves by `-step` per height unit lies between `from` and `to` on one axis; an axis the ray does not
        /// move along is a test of `ground` alone (`ElevationGPUTests.Terrace.clip`'s method).
        static func clip(
            _ ground: Float, _ step: Float, _ from: Float, _ to: Float, _ low: inout Float, _ high: inout Float,
            _ hit: inout Bool
        ) {
            guard step != 0 else {
                if ground < from || ground > to { hit = false }
                return
            }
            let first = (ground - from) / step, second = (ground - to) / step
            low = max(low, min(first, second))
            high = min(high, max(first, second))
        }
    }

    /// What the sprite depth shader reads once per frame (`SpriteDepthFrame` in `Quad.metal`, 40 bytes).
    struct SpriteDepthFrame: Equatable {
        /// The grid offset (`i`, `j`) of one target pixel along x and along y, on any plane of constant height:
        /// the inverse of the lattice's `i` and `j` under the camera's scale and display.
        var gridX: SIMD2<Float>
        var gridY: SIMD2<Float>
        /// `a` and `b` of `k = a*i + b*j` (`GridProjection.heightInPlane`).
        var view: SIMD2<Float>
        /// Height units per target pixel down the screen on the card: `1 / k.y` in target pixels, 0 for a `k`
        /// without a screen y, whose card is all foot.
        var rise: Float
        /// The change of `z` per depth unit: `-1 / (nearest - farthest)`.
        var zPerDepth: Float
        /// The depth one height unit along the ray adds: `1 + a^2 + b^2`.
        var along: Float

        init(projection: GridProjection, camera: Camera?, range: DepthRange) {
            let scale = camera.map { $0.scale * $0.pixelsPerPoint } ?? 1
            let i = projection.i, j = projection.j
            let area = (i.x * j.y - i.y * j.x) * scale
            let (a, b) = projection.heightInPlane
            let narrow = SpriteDepth.narrow
            gridX = SIMD2(narrow(j.y / area), narrow(-i.y / area))
            gridY = SIMD2(narrow(-j.x / area), narrow(i.x / area))
            view = SIMD2(narrow(a), narrow(b))
            let lift = projection.k.y * scale
            rise = lift == 0 ? 0 : narrow(1 / lift)
            zPerDepth = narrow(-1 / (range.nearest - range.farthest))
            along = narrow(1 + a * a + b * b)
        }
    }
}
