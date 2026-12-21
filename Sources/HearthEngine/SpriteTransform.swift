import Foundation

/// Where a sprite's layer is drawn: the affine map from a point of its rest position, in target pixels, to the
/// point it is drawn at. The one place a pose and a mirror axis become positions (E-XF-1, -6, -8); the frame plan
/// applies it to a layer's four corners, and whatever else must follow a sprite's parts (a hit shape, an emitter)
/// follows them through it.
///
/// A pose is given on the sprite's canvas (pixels from the top-left, y down) and the canvas is scaled into the
/// sprite's rectangle, so the map is: into canvas pixels, the layer's turn about its pivot, the instance's mirror,
/// back into target pixels. With one scale on both axes a turn is rigid and a square stays square; a rectangle of
/// another aspect than its canvas stretches the whole instance, turned parts included.
///
/// Computed in `Double`. A quarter turn has exact sines and cosines, so the rest pose, a turn of 0 and a whole
/// turn are the same map bit for bit, and a quarter turn about an integer pivot takes pixel centres to pixel
/// centres.
struct SpriteTransform: Equatable {
    /// `x' = xx * x + xy * y + tx`, `y' = yx * x + yy * y + ty`.
    var xx = 1.0
    var xy = 0.0
    var yx = 0.0
    var yy = 1.0
    var tx = 0.0
    var ty = 0.0

    /// The cosine and sine of an angle in degrees, exact at every quarter turn.
    static func unit(degrees: Double) -> (cos: Double, sin: Double) {
        let wrapped = degrees.truncatingRemainder(dividingBy: 360)
        switch wrapped {
        case 0: return (1, 0)
        case 90, -270: return (0, 1)
        case 180, -180: return (-1, 0)
        case 270, -90: return (0, -1)
        default:
            let radians = wrapped * Double.pi / 180
            return (Foundation.cos(radians), Foundation.sin(radians))
        }
    }

    /// The map of a layer in `pose` of `sprite`. The sprite has passed `Sprite.checkedLayers` and its rectangle
    /// has an area, so the six terms are finite `Double`s and no scale is 0. That says nothing of where a point
    /// lands as a `Float`: a pivot or an axis far enough out puts it past the largest one (`isFinite(over:)`).
    init(pose: SpriteLayer.Pose, in sprite: Sprite) {
        let rect = sprite.rect
        let scaleX = Double(rect.width) / Double(sprite.canvas?.width ?? rect.width)
        let scaleY = Double(rect.height) / Double(sprite.canvas?.height ?? rect.height)
        if case .turned(let degrees, let pivot) = pose {
            // Counter-clockwise on screen with y down: an offset (dx, dy) on the canvas becomes
            // (dx cos + dy sin, -dx sin + dy cos). Between target pixels the canvas's two scales come in as their
            // ratio, which is 1 for a canvas shown at its own aspect.
            let (cos, sin) = SpriteTransform.unit(degrees: Double(degrees))
            let ratio = scaleX / scaleY
            let pivotX = Double(rect.x) + Double(pivot.x) * scaleX
            let pivotY = Double(rect.y) + Double(pivot.y) * scaleY
            xx = cos
            xy = sin * ratio
            yx = -sin / ratio
            yy = cos
            tx = pivotX - (xx * pivotX + xy * pivotY)
            ty = pivotY - (yx * pivotX + yy * pivotY)
        }
        if let axis = sprite.mirrorAxis {
            // After the turn: x becomes as far right of the line as it was left of it.
            let line = Double(rect.x) + Double(axis) * scaleX
            xx = -xx
            xy = -xy
            tx = 2 * line - tx
        }
    }

    /// Where the point (`x`, `y`) of the rest position is drawn. The narrowing to `Float` is not checked here: a
    /// result past the largest `Float` is infinite.
    func apply(_ point: SIMD2<Float>) -> SIMD2<Float> {
        let x = Double(point.x)
        let y = Double(point.y)
        return SIMD2(Float(xx * x + xy * y + tx), Float(yx * x + yy * y + ty))
    }

    /// Whether all four corners of `rect`, a finite rectangle, are drawn at finite positions. The frame plan asks
    /// this of every layer before it writes a vertex, so no position that is not finite reaches a draw. The map is
    /// affine and narrowing keeps order, so every point inside the rectangle is then finite too. That covers every
    /// vertex because the planned edges of a layer lie inside its rectangle, a trimmed region's too
    /// (`FramePlan.geometry`, E-TEX-12).
    func isFinite(over rect: PixelRect) -> Bool {
        let right = rect.x + rect.width
        let bottom = rect.y + rect.height
        return isFinite(at: rect.x, rect.y) && isFinite(at: right, rect.y) && isFinite(at: rect.x, bottom)
            && isFinite(at: right, bottom)
    }

    private func isFinite(at x: Float, _ y: Float) -> Bool {
        let drawn = apply(SIMD2(x, y))
        return drawn.x.isFinite && drawn.y.isFinite
    }
}
