#if DEBUG
/// What a frame's description says about where its sprites sort and where they can be hit, as debug shapes
/// (E-DBG-2, D14, D17). Debug builds only.
public enum DebugShapes {
    /// The wireframe of `frame`'s sort boxes and hit shapes, to be appended to its `debugShapes`. Pure: it reads the
    /// description and nothing the sort found, so it shows the boxes the sort is given.
    ///
    /// Per sprite with a sort box, a grid point and a frame projection, the box's 12 edges as lines of `boxes`: its
    /// corners are `grid + corner` through `GridProjection.worldPoint(of:)`, the height along the projection's `k`,
    /// in world space. Per quad and sprite with a `Hit`, the outline of its shape in `hits`, mapped from canvas
    /// pixels into the drawable's space as picking maps it (the canvas's scale into the rectangle, the mirror about
    /// its axis, the grid point's place): the canvas and a rectangle as a rectangle, an ellipse as an ellipse, a
    /// diamond as a diamond, a polygon as one line per edge (closed from three points; two are one segment, fewer
    /// nothing). A sprite without area, or whose grid point has no projection, has none; a screen sprite's is in
    /// screen space. Boxes first, in sprite order, then the hits, quads first. `width` is every stroke's, in view
    /// points. The colours are the caller's.
    public static func wireframe(of frame: FrameDescription, boxes: RGBA8, hits: RGBA8, width: Double = 1) -> [DebugShape] {
        wireframe(of: frame, boxes: boxes, hits: hits, width: width, height: true)
    }

    /// `height` off is E-DBG-2's control: every corner of a box at its grid point's height and its own minimum,
    /// the box flattened.
    static func wireframe(of frame: FrameDescription, boxes: RGBA8, hits: RGBA8, width: Double, height: Bool) -> [DebugShape] {
        var shapes = [DebugShape]()
        if let projection = frame.projection {
            for sprite in frame.sprites {
                guard let grid = sprite.grid, let box = sprite.box else { continue }
                shapes += boxEdges(box, at: grid, on: projection, color: boxes, width: width, height: height)
            }
        }
        for quad in frame.quads {
            guard let hit = quad.hit, quad.rect.width > 0, quad.rect.height > 0 else { continue }
            let map = CanvasMap(ax: 1, bx: Double(quad.rect.x), ay: 1, by: Double(quad.rect.y))
            let canvas = (Double(quad.rect.width), Double(quad.rect.height))
            shapes += outline(of: hit.shape, canvas: canvas, map, space: .world, color: hits, width: width)
        }
        for sprite in frame.sprites {
            guard let hit = sprite.hit, let placed = canvasMap(of: sprite, on: frame.projection) else { continue }
            shapes += outline(of: hit.shape, canvas: placed.1, placed.0, space: sprite.space, color: hits, width: width)
        }
        return shapes
    }

    /// The 12 edges of `box` standing at `grid`: the four of its bottom, the four of its top, the four upright.
    static func boxEdges(
        _ box: SortBox, at grid: GridPoint, on projection: GridProjection, color: RGBA8, width: Double, height: Bool
    ) -> [DebugShape] {
        // Corner `c` takes the maximum on `i` with bit 0, on `j` with bit 1 and on `h` with bit 2.
        func corner(_ c: Int) -> WorldPoint {
            let i = c & 1 == 0 ? box.min.i : box.max.i
            let j = c & 2 == 0 ? box.min.j : box.max.j
            let h = c & 4 == 0 || !height ? box.min.h : box.max.h
            return projection.worldPoint(of: GridPoint(i: grid.i + i, j: grid.j + j, h: grid.h + h))
        }
        let edges = [(0, 1), (1, 3), (3, 2), (2, 0), (4, 5), (5, 7), (7, 6), (6, 4), (0, 4), (1, 5), (3, 7), (2, 6)]
        return edges.map { DebugShape.line(from: corner($0.0), to: corner($0.1), color: color, width: width) }
    }

    /// The map from a drawable's canvas pixels to its space: `x = ax * cx + bx`, `y = ay * cy + by`.
    struct CanvasMap: Equatable {
        var ax: Double
        var bx: Double
        var ay: Double
        var by: Double

        func point(_ x: Double, _ y: Double) -> WorldPoint {
            WorldPoint(x: ax * x + bx, y: ay * y + by)
        }

        /// The canvas rectangle in the drawable's space, the right way round.
        func rect(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> WorldRect {
            let (a, b) = (point(x, y), point(x + width, y + height))
            return WorldRect(minX: Swift.min(a.x, b.x), minY: Swift.min(a.y, b.y), maxX: Swift.max(a.x, b.x), maxY: Swift.max(a.y, b.y))
        }
    }

    /// The map of `sprite`'s canvas into its space and the canvas's size, as the plan places the sprite before its
    /// camera (E-PICK-6): its rectangle moved to its grid point's world point, the canvas (the rectangle's size
    /// when it has none) scaled into it, mirrored about `mirrorAxis`. Nil for a sprite without area or canvas, and
    /// for one on the grid of a frame without a projection.
    static func canvasMap(of sprite: Sprite, on projection: GridProjection?) -> (CanvasMap, (Double, Double))? {
        let rect = sprite.rect
        guard rect.width > 0, rect.height > 0 else { return nil }
        var origin = WorldPoint.zero
        if let grid = sprite.grid {
            guard let projection else { return nil }
            origin = projection.worldPoint(of: grid)
        }
        let canvas = (Double(sprite.canvas?.width ?? rect.width), Double(sprite.canvas?.height ?? rect.height))
        guard canvas.0 > 0, canvas.1 > 0 else { return nil }
        var map = CanvasMap(
            ax: Double(rect.width) / canvas.0, bx: Double(rect.x) + origin.x, ay: Double(rect.height) / canvas.1,
            by: Double(rect.y) + origin.y)
        if let axis = sprite.mirrorAxis {
            let line = map.bx + Double(axis) * map.ax
            map.ax = -map.ax
            map.bx = 2 * line - map.bx
        }
        return (map, canvas)
    }

    /// The outline of `shape` on a canvas of `canvas` through `map`, as debug shapes in `space`.
    static func outline(
        of shape: HitShape, canvas: (Double, Double), _ map: CanvasMap, space: Sprite.Space, color: RGBA8, width: Double
    ) -> [DebugShape] {
        func rect(_ r: CanvasRect) -> WorldRect {
            map.rect(Double(r.x), Double(r.y), Double(r.width), Double(r.height))
        }
        switch shape {
        case .canvas:
            return [.rect(map.rect(0, 0, canvas.0, canvas.1), color: color, width: width, space: space)]
        case .rectangle(let r):
            return [.rect(rect(r), color: color, width: width, space: space)]
        case .ellipse(let r):
            return [.ellipse(in: rect(r), color: color, width: width, space: space)]
        case .diamond(let r):
            let box = rect(r)
            return [.diamond(
                center: WorldPoint(x: (box.minX + box.maxX) / 2, y: (box.minY + box.maxY) / 2),
                size: WorldVector(x: box.maxX - box.minX, y: box.maxY - box.minY), color: color, width: width, space: space)]
        case .polygon(let points):
            let mapped = points.map { map.point(Double($0.x), Double($0.y)) }
            guard mapped.count >= 2 else { return [] }
            let edges = mapped.count == 2 ? 1 : mapped.count
            return (0..<edges).map { .line(from: mapped[$0], to: mapped[($0 + 1) % mapped.count], color: color, width: width, space: space) }
        }
    }
}
#endif
