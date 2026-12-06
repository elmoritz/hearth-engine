import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// The geometry of the pick queries on hand-made entries (D17): distance for the slop (E-PICK-2), the rectangle
/// query (E-PICK-4) and the alpha mask (E-PICK-6), each held to a predicate the test computes on its own.
@Suite struct PickShapeTests {
    /// The test's own view of an entry: its shape as a polygon or an ellipse in target pixels, mapped here.
    enum Shape {
        case polygon([(x: Double, y: Double)])
        case ellipse(x: Double, y: Double, rx: Double, ry: Double)
    }

    static func map(_ entry: Picking.Entry, _ x: Double, _ y: Double) -> (x: Double, y: Double) {
        (entry.ax * x + entry.bx, entry.ay * y + entry.by)
    }

    static func shape(_ entry: Picking.Entry) -> Shape {
        func corners(_ r: CanvasRect) -> [(x: Double, y: Double)] {
            let x0 = Double(r.x), y0 = Double(r.y), x1 = Double(r.x) + Double(r.width), y1 = Double(r.y) + Double(r.height)
            return [map(entry, x0, y0), map(entry, x1, y0), map(entry, x1, y1), map(entry, x0, y1)]
        }
        switch entry.hit.shape {
        case .canvas:
            return .polygon(corners(CanvasRect(x: 0, y: 0, width: Float(entry.canvasWidth), height: Float(entry.canvasHeight))))
        case .rectangle(let r):
            return .polygon(corners(r))
        case .diamond(let r):
            let c = corners(r)
            func mid(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> (x: Double, y: Double) { ((a.x + b.x) / 2, (a.y + b.y) / 2) }
            return .polygon([mid(c[0], c[1]), mid(c[1], c[2]), mid(c[2], c[3]), mid(c[3], c[0])])
        case .ellipse(let r):
            let c = map(entry, Double(r.x) + Double(r.width) / 2, Double(r.y) + Double(r.height) / 2)
            return .ellipse(x: c.x, y: c.y, rx: abs(entry.ax * Double(r.width)) / 2, ry: abs(entry.ay * Double(r.height)) / 2)
        case .polygon(let points):
            return .polygon(points.map { map(entry, Double($0.x), Double($0.y)) })
        }
    }

    /// Winding-number inside test (nonzero for a simple polygon equals even-odd).
    static func inside(_ p: [(x: Double, y: Double)], _ x: Double, _ y: Double) -> Bool {
        guard p.count >= 3 else { return false }
        var crossings = 0
        for k in p.indices {
            let a = p[k], b = p[(k + 1) % p.count]
            if (a.y <= y && b.y > y) || (b.y <= y && a.y > y) {
                let t = (y - a.y) / (b.y - a.y)
                if a.x + t * (b.x - a.x) > x { crossings += 1 }
            }
        }
        return crossings % 2 == 1
    }

    static func segment(_ x: Double, _ y: Double, _ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> Double {
        let vx = b.x - a.x, vy = b.y - a.y
        let l = vx * vx + vy * vy
        let t = l == 0 ? 0 : min(1, max(0, ((x - a.x) * vx + (y - a.y) * vy) / l))
        return hypot(a.x + t * vx - x, a.y + t * vy - y)
    }

    /// The test's distance: exact for a polygon, over 4,096 boundary samples for an ellipse (so never less
    /// than the true distance, and at most 0.05 more for the sizes used here).
    static func distance(_ shape: Shape, _ x: Double, _ y: Double) -> Double {
        switch shape {
        case .polygon(let p):
            if inside(p, x, y) { return 0 }
            return p.indices.map { segment(x, y, p[$0], p[($0 + 1) % p.count]) }.min() ?? .infinity
        case .ellipse(let cx, let cy, let rx, let ry):
            let u = (x - cx) / rx, v = (y - cy) / ry
            if u * u + v * v <= 1 { return 0 }
            var best = Double.infinity
            for k in 0..<4096 {
                let angle = Double(k) / 4096 * 2 * .pi
                best = min(best, hypot(cx + rx * cos(angle) - x, cy + ry * sin(angle) - y))
            }
            return best
        }
    }

    /// Whether two closed segments meet (orientation tests, collinear overlap included).
    static func segmentsMeet(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double), _ c: (x: Double, y: Double), _ d: (x: Double, y: Double)) -> Bool {
        func orient(_ p: (x: Double, y: Double), _ q: (x: Double, y: Double), _ r: (x: Double, y: Double)) -> Double {
            (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
        }
        func on(_ p: (x: Double, y: Double), _ q: (x: Double, y: Double), _ r: (x: Double, y: Double)) -> Bool {
            min(p.x, q.x) <= r.x && r.x <= max(p.x, q.x) && min(p.y, q.y) <= r.y && r.y <= max(p.y, q.y)
        }
        let o1 = orient(a, b, c), o2 = orient(a, b, d), o3 = orient(c, d, a), o4 = orient(c, d, b)
        if ((o1 > 0 && o2 < 0) || (o1 < 0 && o2 > 0)) && ((o3 > 0 && o4 < 0) || (o3 < 0 && o4 > 0)) { return true }
        return (o1 == 0 && on(a, b, c)) || (o2 == 0 && on(a, b, d)) || (o3 == 0 && on(c, d, a)) || (o4 == 0 && on(c, d, b))
    }

    /// The test's rectangle predicate: a vertex in the box, a box corner in the polygon or two edges crossing;
    /// for an ellipse, its centre in the box or a box edge reaching it (the edge's nearest point in the
    /// ellipse's own scaled coordinates).
    static func meets(_ shape: Shape, _ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> Bool {
        let box = [(x: x0, y: y0), (x: x1, y: y0), (x: x1, y: y1), (x: x0, y: y1)]
        switch shape {
        case .polygon(let p):
            if p.contains(where: { $0.x >= x0 && $0.x <= x1 && $0.y >= y0 && $0.y <= y1 }) { return true }
            if box.contains(where: { inside(p, $0.x, $0.y) }) { return true }
            for k in p.indices {
                for e in 0..<4 where segmentsMeet(p[k], p[(k + 1) % p.count], box[e], box[(e + 1) % 4]) {
                    return true
                }
            }
            return false
        case .ellipse(let cx, let cy, let rx, let ry):
            if cx >= x0 && cx <= x1 && cy >= y0 && cy <= y1 { return true }
            for e in 0..<4 {
                let a = box[e], b = box[(e + 1) % 4]
                // Scaled so the ellipse is the unit circle: a segment stays a segment.
                let d = segment(0, 0, ((a.x - cx) / rx, (a.y - cy) / ry), ((b.x - cx) / rx, (b.y - cy) / ry))
                if d <= 1 { return true }
            }
            return false
        }
    }

    static func picking(_ entries: [Picking.Entry]) -> Picking {
        var picking = Picking()
        picking.entries = entries
        return picking
    }

    static let kinds = ["canvas", "rectangle", "ellipse", "diamond", "polygon"]

    /// A seeded entry of `kind`: a canvas of 8 to 40, scales of 0.5 to 3 on each axis, half of them mirrored.
    static func entry(_ kind: String, id: UInt64, using rng: inout SplitMix64) -> Picking.Entry {
        let cw = Double(Int.random(in: 8...40, using: &rng)), ch = Double(Int.random(in: 8...40, using: &rng))
        func rect() -> CanvasRect {
            let x = Float.random(in: 0...Float(cw / 2), using: &rng), y = Float.random(in: 0...Float(ch / 2), using: &rng)
            return CanvasRect(x: x, y: y, width: Float.random(in: 1...Float(cw) - x, using: &rng), height: Float.random(in: 1...Float(ch) - y, using: &rng))
        }
        let shape: HitShape
        switch kind {
        case "canvas": shape = .canvas
        case "rectangle": shape = .rectangle(rect())
        case "ellipse": shape = .ellipse(rect())
        case "diamond": shape = .diamond(rect())
        default:
            shape = .polygon((0..<Int.random(in: 3...7, using: &rng)).map { _ in
                CanvasPoint(x: Float.random(in: 0...Float(cw), using: &rng), y: Float.random(in: 0...Float(ch), using: &rng))
            })
        }
        var ax = Double.random(in: 0.5...3, using: &rng)
        let ay = Double.random(in: 0.5...3, using: &rng)
        if Bool.random(using: &rng) { ax = -ax }
        return Picking.Entry(
            hit: Hit(id: PickID(id), shape: shape), canvasWidth: cw, canvasHeight: ch, ax: ax,
            bx: Double.random(in: 20...80, using: &rng), ay: ay, by: Double.random(in: 20...80, using: &rng))
    }

    // MARK: E-PICK-2

    @Test func `E-PICK-2 a radius returns every shape within it`() {
        var rng = SplitMix64(seed: 262)
        for kind in Self.kinds {
            var near = 0
            var inside = 0
            for n in 0..<1000 {
                let entry = Self.entry(kind, id: UInt64(n), using: &rng)
                let picking = Self.picking([entry])
                // Around the canvas's box in target pixels, so that both sides of the boundary are sampled.
                let a = Self.map(entry, 0, 0), b = Self.map(entry, entry.canvasWidth, entry.canvasHeight)
                let x = Double.random(in: min(a.x, b.x) - 20...max(a.x, b.x) + 20, using: &rng)
                let y = Double.random(in: min(a.y, b.y) - 20...max(a.y, b.y) + 20, using: &rng)
                let d = Self.distance(Self.shape(entry), x, y)
                let point = ViewPoint(x: x, y: y)
                #expect(picking.hits(at: point, radius: d + 1e-6) == [PickID(UInt64(n))], "\(kind) \(n) at \(d)")
                let margin = kind == "ellipse" ? 0.05 : 1e-3
                if d > margin {
                    near += 1
                    #expect(picking.hits(at: point, radius: d - margin).isEmpty, "\(kind) \(n) at \(d)")
                    #expect(picking.hits(at: point).isEmpty, "\(kind) \(n)")
                } else if d == 0 {
                    inside += 1
                    #expect(picking.hits(at: point) == [PickID(UInt64(n))], "\(kind) \(n) inside")
                }
            }
            // Both sides are reached: points outside and points inside.
            #expect(near > 100 && inside > 10, "\(kind): \(near) outside, \(inside) inside")
        }
    }

    @Test func `E-PICK-2 a negative or NaN radius is no radius and a NaN point hits nothing`() throws {
        let entry = Picking.Entry(hit: Hit(id: PickID(7)), canvasWidth: 10, canvasHeight: 10, ax: 1, bx: 0, ay: 1, by: 0)
        let picking = Self.picking([entry])
        let outside = ViewPoint(x: 11, y: 5)
        #expect(picking.hits(at: outside, radius: 1) == [PickID(7)])
        #expect(picking.hits(at: outside, radius: -1).isEmpty && picking.hits(at: outside, radius: .nan).isEmpty)
        #expect(picking.hits(at: ViewPoint(x: 5, y: 5), radius: -1) == [PickID(7)])
        #expect(picking.hits(at: ViewPoint(x: 5, y: 5), radius: .nan) == [PickID(7)])
        for bad in [Double.nan, .infinity, -.infinity] {
            #expect(picking.hits(at: ViewPoint(x: bad, y: 5), radius: 100).isEmpty)
            #expect(picking.hits(at: ViewPoint(x: 5, y: bad), radius: .infinity).isEmpty)
        }
        // A masked entry with an unbounded radius and a NaN point traps nothing.
        var masked = entry
        masked.hit.mask = HitMask(alphaOf: try PixelImage(width: 2, height: 2, filledWith: .white))
        #expect(Self.picking([masked]).hits(at: ViewPoint(x: .nan, y: 0), radius: .infinity).isEmpty)
        #expect(Self.picking([masked]).hits(at: ViewPoint(x: -1e300, y: 1e300), radius: .infinity) == [PickID(7)])
    }

    @Test func `E-PICK-2 radius 0 is the closed shape and an infinite radius is everything`() throws {
        var rng = SplitMix64(seed: 2620)
        let entries = (0..<20).map { Self.entry(Self.kinds[$0 % 5], id: UInt64($0), using: &rng) }
        let picking = Self.picking(entries)
        // Every entry, front to back: the reverse of their order.
        #expect(picking.hits(at: ViewPoint(x: 0, y: 0), radius: .infinity) == (0..<20).reversed().map { PickID(UInt64($0)) })
        #expect(Picking().hits(at: .zero, radius: .infinity).isEmpty)
        // Edges and corners hold at radius 0.
        let box = Picking.Entry(hit: Hit(id: PickID(1)), canvasWidth: 10, canvasHeight: 4, ax: -2, bx: 30, ay: 1, by: 0)
        for (x, y) in [(10.0, 0.0), (30, 4), (20, 2), (10, 2)] {
            #expect(Self.picking([box]).hits(at: ViewPoint(x: x, y: y)) == [PickID(1)], "(\(x), \(y))")
        }
        #expect(Self.picking([box]).hits(at: ViewPoint(x: 9.999, y: 2)).isEmpty)
        // The ellipse's ends and a diamond's vertices hold; a polygon of no points is nowhere, of one a point,
        // of two a segment.
        let ellipse = Picking.Entry(hit: Hit(id: PickID(2), shape: .ellipse(CanvasRect(x: 0, y: 0, width: 10, height: 4))), canvasWidth: 10, canvasHeight: 4, ax: 1, bx: 0, ay: 1, by: 0)
        #expect(Self.picking([ellipse]).hits(at: ViewPoint(x: 10, y: 2)) == [PickID(2)])
        #expect(Self.picking([ellipse]).hits(at: ViewPoint(x: 9.9, y: 0.1)).isEmpty)
        #expect(Self.picking([ellipse]).hits(at: ViewPoint(x: 12, y: 2), radius: 2.001) == [PickID(2)])
        #expect(Self.picking([ellipse]).hits(at: ViewPoint(x: 12, y: 2), radius: 1.999).isEmpty)
        let diamond = Picking.Entry(hit: Hit(id: PickID(3), shape: .diamond(CanvasRect(x: 0, y: 0, width: 10, height: 4))), canvasWidth: 10, canvasHeight: 4, ax: 1, bx: 0, ay: 1, by: 0)
        #expect(Self.picking([diamond]).hits(at: ViewPoint(x: 5, y: 0)) == [PickID(3)])
        #expect(Self.picking([diamond]).hits(at: ViewPoint(x: 1, y: 0.5)).isEmpty)
        func polygon(_ points: [CanvasPoint]) -> Picking {
            Self.picking([Picking.Entry(hit: Hit(id: PickID(4), shape: .polygon(points)), canvasWidth: 10, canvasHeight: 10, ax: 1, bx: 0, ay: 1, by: 0)])
        }
        #expect(polygon([]).hits(at: .zero, radius: .infinity).isEmpty)
        var maskedNothing = Picking.Entry(hit: Hit(id: PickID(4), shape: .polygon([])), canvasWidth: 10, canvasHeight: 10, ax: 1, bx: 0, ay: 1, by: 0)
        maskedNothing.hit.mask = HitMask(alphaOf: try PixelImage(width: 2, height: 2, filledWith: .white))
        #expect(Self.picking([maskedNothing]).hits(at: ViewPoint(x: 5, y: 5), radius: 3).isEmpty)
        #expect(Self.picking([maskedNothing]).ids(in: PixelRect(x: 0, y: 0, width: 10, height: 10)).isEmpty)
        #expect(polygon([CanvasPoint(x: 3, y: 3)]).hits(at: ViewPoint(x: 3, y: 3)) == [PickID(4)])
        #expect(polygon([CanvasPoint(x: 3, y: 3)]).hits(at: ViewPoint(x: 6, y: 7), radius: 5) == [PickID(4)])
        #expect(polygon([CanvasPoint(x: 3, y: 3)]).hits(at: ViewPoint(x: 6, y: 7), radius: 4.99).isEmpty)
        #expect(polygon([CanvasPoint(x: 0, y: 0), CanvasPoint(x: 4, y: 0)]).hits(at: ViewPoint(x: 2, y: 0)) == [PickID(4)])
        #expect(polygon([CanvasPoint(x: 0, y: 0), CanvasPoint(x: 4, y: 0)]).hits(at: ViewPoint(x: 2, y: 1)).isEmpty)
        // A degenerate ellipse is its segment.
        let flat = Picking.Entry(hit: Hit(id: PickID(5), shape: .ellipse(CanvasRect(x: 0, y: 2, width: 10, height: 0))), canvasWidth: 10, canvasHeight: 4, ax: 1, bx: 0, ay: 1, by: 0)
        #expect(Self.picking([flat]).hits(at: ViewPoint(x: 9, y: 2)) == [PickID(5)])
        #expect(Self.picking([flat]).hits(at: ViewPoint(x: 9, y: 3), radius: 1) == [PickID(5)])
        #expect(Self.picking([flat]).hits(at: ViewPoint(x: 9, y: 3), radius: 0.99).isEmpty)
        #expect(Self.picking([flat]).ids(in: PixelRect(x: 9, y: 1, width: 1, height: 1)) == [PickID(5)])
        #expect(Self.picking([flat]).ids(in: PixelRect(x: 9, y: 2.5, width: 1, height: 1)).isEmpty)
    }

    // MARK: E-PICK-4

    @Test func `E-PICK-4 the rectangle query equals a dense intersection test`() {
        var rng = SplitMix64(seed: 264)
        for kind in Self.kinds {
            var met = 0
            for n in 0..<1000 {
                let entry = Self.entry(kind, id: UInt64(n), using: &rng)
                // Around the canvas's box in target pixels, so that both answers are sampled.
                let a = Self.map(entry, 0, 0), b = Self.map(entry, entry.canvasWidth, entry.canvasHeight)
                let w = Double.random(in: 0...20, using: &rng), h = Double.random(in: 0...20, using: &rng)
                let x = Double.random(in: min(a.x, b.x) - 20 - w...max(a.x, b.x) + 20, using: &rng)
                let y = Double.random(in: min(a.y, b.y) - 20 - h...max(a.y, b.y) + 20, using: &rng)
                // A rectangle of Floats, read back as the query reads it.
                let rect = PixelRect(x: Float(x), y: Float(y), width: Float(w), height: Float(h))
                let x0 = Double(rect.x), y0 = Double(rect.y)
                let expected = Self.meets(Self.shape(entry), x0, y0, x0 + Double(rect.width), y0 + Double(rect.height))
                if expected { met += 1 }
                #expect(Self.picking([entry]).ids(in: rect) == (expected ? [PickID(UInt64(n))] : []), "\(kind) \(n)")
            }
            #expect(met > 50 && met < 950, "\(kind): \(met)")
        }
        // Front to back, as the point query.
        let entries = (0..<6).map { Picking.Entry(hit: Hit(id: PickID(UInt64($0))), canvasWidth: 4, canvasHeight: 4, ax: 1, bx: Double($0), ay: 1, by: 0) }
        #expect(Self.picking(entries).ids(in: PixelRect(x: 4, y: 0, width: 1, height: 1)) == [5, 4, 3, 2, 1, 0].map { PickID($0) })
    }

    @Test func `E-PICK-4 an inverted or NaN rectangle`() {
        let entry = Picking.Entry(hit: Hit(id: PickID(1)), canvasWidth: 10, canvasHeight: 10, ax: 1, bx: 0, ay: 1, by: 0)
        let picking = Self.picking([entry])
        #expect(picking.ids(in: PixelRect(x: 15, y: 15, width: -6, height: -6)) == [PickID(1)])
        #expect(picking.ids(in: PixelRect(x: 15, y: 15, width: -4, height: -4)).isEmpty)
        for bad in [Float.nan, .infinity] {
            #expect(picking.ids(in: PixelRect(x: bad, y: 0, width: 1, height: 1)).isEmpty)
            #expect(picking.ids(in: PixelRect(x: 0, y: bad, width: 1, height: 1)).isEmpty)
            #expect(picking.ids(in: PixelRect(x: 0, y: 0, width: bad, height: 1)).isEmpty)
            #expect(picking.ids(in: PixelRect(x: 0, y: 0, width: 1, height: bad)).isEmpty)
        }
        #expect(Picking().ids(in: PixelRect(x: 0, y: 0, width: 100, height: 100)).isEmpty)
    }

    @Test func `E-PICK-4 touching counts and a rectangle of no area is a point or a segment`() throws {
        let entry = Picking.Entry(hit: Hit(id: PickID(1)), canvasWidth: 10, canvasHeight: 10, ax: 1, bx: 0, ay: 1, by: 0)
        let picking = Self.picking([entry])
        #expect(picking.ids(in: PixelRect(x: 10, y: 0, width: 5, height: 5)) == [PickID(1)])
        #expect(picking.ids(in: PixelRect(x: 10.001, y: 0, width: 5, height: 5)).isEmpty)
        #expect(picking.ids(in: PixelRect(x: 5, y: -3, width: 0, height: 3)) == [PickID(1)])
        #expect(picking.ids(in: PixelRect(x: 5, y: 5, width: 0, height: 0)) == [PickID(1)])
        // A polygon that holds the whole rectangle meets it with no edge inside it.
        let big = Picking.Entry(hit: Hit(id: PickID(2), shape: .polygon([CanvasPoint(x: 0, y: 0), CanvasPoint(x: 100, y: 0), CanvasPoint(x: 0, y: 100)])), canvasWidth: 100, canvasHeight: 100, ax: 1, bx: 0, ay: 1, by: 0)
        #expect(Self.picking([big]).ids(in: PixelRect(x: 10, y: 10, width: 2, height: 2)) == [PickID(2)])
        #expect(Self.picking([big]).ids(in: PixelRect(x: 60, y: 60, width: 2, height: 2)).isEmpty)
        // A one-point polygon meets a rectangle that holds it and no other; no points meet nothing.
        let point = Picking.Entry(hit: Hit(id: PickID(3), shape: .polygon([CanvasPoint(x: 5, y: 5)])), canvasWidth: 10, canvasHeight: 10, ax: 1, bx: 0, ay: 1, by: 0)
        #expect(Self.picking([point]).ids(in: PixelRect(x: 5, y: 5, width: 1, height: 1)) == [PickID(3)])
        #expect(Self.picking([point]).ids(in: PixelRect(x: 5.5, y: 5, width: 1, height: 1)).isEmpty)
        var none = point
        none.hit.shape = .polygon([])
        #expect(Self.picking([none]).ids(in: PixelRect(x: -100, y: -100, width: 300, height: 300)).isEmpty)
        // A masked sprite meets a rectangle only where an opaque texel does.
        let masked = Picking.Entry(hit: Hit(id: PickID(4), mask: HitMask(alphaOf: try Self.ring())), canvasWidth: 16, canvasHeight: 16, ax: 1, bx: 0, ay: 1, by: 0)
        #expect(Self.picking([masked]).ids(in: PixelRect(x: 7, y: 7, width: 2, height: 2)).isEmpty)
        #expect(Self.picking([masked]).ids(in: PixelRect(x: 7, y: 7, width: 2, height: 2.9)).isEmpty)
        #expect(Self.picking([masked]).ids(in: PixelRect(x: 7, y: 7, width: 2, height: 3)) == [PickID(4)])
        #expect(Self.picking([masked]).ids(in: PixelRect(x: -5, y: -5, width: 4, height: 4)).isEmpty)
        #expect(Self.picking([masked]).ids(in: PixelRect(x: 40, y: 40, width: 4, height: 4)).isEmpty)
    }

    // MARK: E-PICK-6, the mask

    /// An 8x8 ring: opaque where the texel's centre is between 1.5 and 3.5 from the middle.
    static func ring() throws -> PixelImage {
        try TextureFixtures.image(width: 8, height: 8) { x, y in
            let d = hypot(Double(x) + 0.5 - 4, Double(y) + 0.5 - 4)
            return d >= 1.5 && d <= 3.5 ? RGBA8(255, 255, 255, 200) : RGBA8(0, 0, 0, 0)
        }
    }

    @Test func `E-PICK-6 a masked sprite rejects a point on a transparent texel`() throws {
        let mask = HitMask(alphaOf: try Self.ring())
        #expect(mask.width == 8 && mask.height == 8)
        #expect(!mask.isOpaque(x: 3, y: 3) && mask.isOpaque(x: 1, y: 3) && !mask.isOpaque(x: 0, y: 0))
        #expect(!mask.isOpaque(x: -1, y: 3) && !mask.isOpaque(x: 8, y: 3) && !mask.isOpaque(x: 3, y: -1) && !mask.isOpaque(x: 3, y: 8))
        // A 16x16 canvas over the mask, at 1.5 by 0.75, mirrored: canvas x maps to 40 - 1.5x.
        let entry = Picking.Entry(hit: Hit(id: PickID(9), mask: mask), canvasWidth: 16, canvasHeight: 16, ax: -1.5, bx: 40, ay: 0.75, by: 10)
        let picking = Self.picking([entry])
        func at(_ cx: Double, _ cy: Double) -> ViewPoint { ViewPoint(x: 40 - 1.5 * cx, y: 10 + 0.75 * cy) }
        for ty in 0..<8 {
            for tx in 0..<8 {
                // The texel's centre on the canvas: two canvas pixels per texel.
                let expected = mask.isOpaque(x: tx, y: ty) ? [PickID(9)] : []
                #expect(picking.hits(at: at(Double(tx) * 2 + 1, Double(ty) * 2 + 1)) == expected, "(\(tx), \(ty))")
            }
        }
        // The hole is reached by a radius that reaches the ring.
        // The nearest ring texel is two canvas pixels above the middle: 1.5 target pixels at 0.75.
        #expect(picking.hits(at: at(8, 8), radius: 1.49).isEmpty)
        #expect(picking.hits(at: at(8, 8), radius: 1.51) == [PickID(9)])
        // The shape still bounds the mask: a texel whose centre it does not hold is not a hit.
        var bounded = entry
        bounded.hit.shape = .rectangle(CanvasRect(x: 8, y: 0, width: 8, height: 16))
        #expect(Self.picking([bounded]).hits(at: at(3, 7)).isEmpty)
        #expect(Self.picking([bounded]).hits(at: at(13, 7)) == [PickID(9)])
        // A point outside the canvas, a mask of nothing opaque.
        #expect(picking.hits(at: at(-3, 7), radius: 1).isEmpty && picking.hits(at: at(19, 7), radius: 1).isEmpty)
        var empty = entry
        empty.hit.mask = HitMask(alphaOf: try PixelImage(width: 4, height: 4, filledWith: .clear))
        #expect(Self.picking([empty]).hits(at: at(8, 8), radius: .infinity).isEmpty)
    }

    @Test func `E-PICK-6 a mask's threshold its edges and a sprite without area`() throws {
        let ramp = try TextureFixtures.image(width: 4, height: 1) { x, _ in RGBA8(0, 0, 0, [0, 1, 254, 255][x]) }
        #expect((0..<4).map { HitMask(alphaOf: ramp, threshold: 0).isOpaque(x: $0, y: 0) } == [true, true, true, true])
        #expect((0..<4).map { HitMask(alphaOf: ramp).isOpaque(x: $0, y: 0) } == [false, true, true, true])
        #expect((0..<4).map { HitMask(alphaOf: ramp, threshold: 255).isOpaque(x: $0, y: 0) } == [false, false, false, true])
        // The edge two texels share belongs to both; the opaque texel's far edge still holds.
        let entry = Picking.Entry(hit: Hit(id: PickID(1), mask: HitMask(alphaOf: ramp, threshold: 255)), canvasWidth: 4, canvasHeight: 1, ax: 1, bx: 0, ay: 1, by: 0)
        #expect(Self.picking([entry]).hits(at: ViewPoint(x: 3, y: 0.5)) == [PickID(1)])
        #expect(Self.picking([entry]).hits(at: ViewPoint(x: 4, y: 1)) == [PickID(1)])
        #expect(Self.picking([entry]).hits(at: ViewPoint(x: 2.99, y: 0.5)).isEmpty)
        // `.canvas` is the rectangle of the canvas.
        var rng = SplitMix64(seed: 266)
        for _ in 0..<200 {
            let canvas = Self.entry("canvas", id: 1, using: &rng)
            var rectangle = canvas
            rectangle.hit.shape = .rectangle(CanvasRect(x: 0, y: 0, width: Float(canvas.canvasWidth), height: Float(canvas.canvasHeight)))
            let point = ViewPoint(x: Double.random(in: -50...250, using: &rng), y: Double.random(in: -50...250, using: &rng))
            let radius = Double.random(in: 0...20, using: &rng)
            #expect(Self.picking([canvas]).hits(at: point, radius: radius) == Self.picking([rectangle]).hits(at: point, radius: radius))
        }
    }
}
