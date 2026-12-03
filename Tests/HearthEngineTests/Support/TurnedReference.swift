import Foundation
import HearthEngine
import HearthHarness
import Testing

/// The analytic references of E-XF: a part turned or mirrored on the CPU, written out here in `Double` and taking
/// nothing from the engine's transform, plan or shader.
enum TurnedReference {
    /// Where an offset from the pivot goes, y down. The catalogue's convention is `counterClockwise`.
    enum QuarterTurn {
        /// 90 degrees counter-clockwise on screen: right becomes up.
        case counterClockwise
        /// 90 degrees clockwise on screen: the wrong way, for a negative control.
        case clockwise

        func apply(_ dx: Double, _ dy: Double) -> (Double, Double) {
            switch self {
            case .counterClockwise: (dy, -dx)
            case .clockwise: (-dy, dx)
            }
        }
    }

    /// `page` shown texel for `scale` x `scale` pixels with its top-left corner at (`left`, `top`), turned a
    /// quarter about `pivot` (canvas pixels from the top-left, y down; whole numbers), over `clear`. Every pixel
    /// centre lands on a pixel centre, so the image is exact. What leaves the target is dropped.
    static func quarterTurn(
        _ page: PixelImage, left: Int, top: Int, scale: Int = 1, pivot: (x: Int, y: Int), _ turn: QuarterTurn = .counterClockwise,
        target: RenderTarget, clear: RGBA8
    ) throws -> PixelImage {
        var image = try PixelImage(width: target.width, height: target.height, filledWith: clear)
        let pivotX = Double(left + pivot.x * scale)
        let pivotY = Double(top + pivot.y * scale)
        for y in 0..<page.height * scale {
            for x in 0..<page.width * scale {
                let texel = try #require(page[x / scale, y / scale])
                let (dx, dy) = turn.apply(Double(left + x) + 0.5 - pivotX, Double(top + y) + 0.5 - pivotY)
                let (px, py) = (Int((pivotX + dx).rounded(.down)), Int((pivotY + dy).rounded(.down)))
                if px >= 0, px < target.width, py >= 0, py < target.height {
                    image.set(x: px, y: py, to: texel)
                }
            }
        }
        return image
    }

    /// `image` mirrored left to right.
    static func mirrored(_ image: PixelImage) throws -> PixelImage {
        try TextureFixtures.image(width: image.width, height: image.height) { x, y in
            image[image.width - 1 - x, y] ?? .clear
        }
    }

    /// `page` (premultiplied) shown over `rect` as a canvas of its own size, turned by `degrees` counter-clockwise
    /// on screen about `pivot` (canvas pixels, y down), over an opaque `clear`: each target pixel centre is taken
    /// back onto the canvas, the page is sampled there bilinearly in linear light, clamped half a texel inside it,
    /// and composited source over.
    static func render(
        _ page: PixelImage, rect: PixelRect, degrees: Double, pivot: (x: Double, y: Double), target: RenderTarget, clear: RGBA8
    ) throws -> PixelImage {
        let (width, height) = (Double(page.width), Double(page.height))
        let scaleX = Double(rect.width) / width
        let scaleY = Double(rect.height) / height
        let radians = degrees * Double.pi / 180
        let (c, s) = (cos(radians), sin(radians))
        let ground = SpriteReference.decode(clear)
        func texel(_ x: Int, _ y: Int) -> SpriteReference.Light {
            SpriteReference.decode(page[x, y] ?? .clear)
        }
        return try expectedImage(width: target.width, height: target.height, clear: clear) { px, py in
            // The pixel centre on the canvas, as drawn; then the turn undone. Drawn, an offset (dx, dy) from the
            // pivot is at (dx cos + dy sin, -dx sin + dy cos).
            let drawnX = (Double(px) + 0.5 - Double(rect.x)) / scaleX - pivot.x
            let drawnY = (Double(py) + 0.5 - Double(rect.y)) / scaleY - pivot.y
            let u = pivot.x + drawnX * c - drawnY * s
            let v = pivot.y + drawnX * s + drawnY * c
            guard u >= 0, u < width, v >= 0, v < height else { return nil }
            let fx = min(max(u, 0.5), width - 0.5) - 0.5
            let fy = min(max(v, 0.5), height - 0.5) - 0.5
            let x0 = Int(fx.rounded(.down)), y0 = Int(fy.rounded(.down))
            let x1 = min(x0 + 1, page.width - 1), y1 = min(y0 + 1, page.height - 1)
            let wx = fx - Double(x0), wy = fy - Double(y0)
            var light = texel(x0, y0) * ((1 - wx) * (1 - wy))
            light += texel(x1, y0) * (wx * (1 - wy))
            light += texel(x0, y1) * ((1 - wx) * wy)
            light += texel(x1, y1) * (wx * wy)
            return SpriteReference.encode(SpriteReference.over(light, ground))
        }
    }

    /// The shape of what an image covers, from its alpha: the area and the second moments about the centroid.
    struct Shape: CustomStringConvertible {
        var area = 0.0
        var xx = 0.0
        var yy = 0.0
        var xy = 0.0

        init(coverageOf image: PixelImage) {
            var (sumX, sumY) = (0.0, 0.0)
            var cells = [(Double, Double, Double)]()
            for y in 0..<image.height {
                for x in 0..<image.width {
                    let coverage = Double(image[x, y]?.a ?? 0) / 255
                    guard coverage > 0 else { continue }
                    cells.append((Double(x) + 0.5, Double(y) + 0.5, coverage))
                    area += coverage
                    sumX += coverage * (Double(x) + 0.5)
                    sumY += coverage * (Double(y) + 0.5)
                }
            }
            guard area > 0 else { return }
            let (centreX, centreY) = (sumX / area, sumY / area)
            for (x, y, coverage) in cells {
                xx += coverage * (x - centreX) * (x - centreX)
                yy += coverage * (y - centreY) * (y - centreY)
                xy += coverage * (x - centreX) * (y - centreY)
            }
        }

        /// Whether this is the square `rest` is, turned: the same area, the same spread on both axes and none
        /// across them, each within 1%. An area and a spread that no linear map but a rigid one keeps.
        func isSquare(like rest: Shape) -> Bool {
            abs(area - rest.area) <= 0.01 * rest.area && abs(xx - yy) <= 0.01 * rest.xx && abs(xy) <= 0.01 * rest.xx
                && abs(xx - rest.xx) <= 0.01 * rest.xx && abs(yy - rest.yy) <= 0.01 * rest.yy
        }

        var description: String {
            "area \(area) xx \(xx) yy \(yy) xy \(xy)"
        }
    }
}
