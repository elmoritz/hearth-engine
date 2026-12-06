import HearthHarness
import Testing

@testable import HearthEngine

/// Walkers crossing a footprint (E-SORT-4): at every step of a crossing the walker is drawn behind or in front
/// of the box exactly as the box relation, computed here, says, and as the brute force says wherever the two do
/// not intersect; over a crossing the order changes once.
struct BoxSortWalkerTests {
    typealias Box = BoxOracle.Box
    typealias Projection = BoxOracle.Projection

    /// The three test projections and the 2:1 diamond with a quarter-tile step.
    static let projections = Projection.corpus + [Projection.quarterStep]

    /// The 2x2 the walkers cross: i 4..6, j 4..6, two levels tall.
    static let house = Box.tiles(4, 4, 0, size: (2, 2), height: 2)
    static let houseKey = SpriteOrder(depth: 0, id: 1)

    /// A walker, 0.4 by 0.4 by `height` hundredths, its centre at (`i`, `j`) hundredths on the ground.
    static func walker(_ i: Int, _ j: Int, height: Int = 100) -> Box {
        Box(min: [i - 20, j - 20, 0], max: [i + 20, j + 20, height])
    }

    /// A straight walk in 0.01-tile steps, both ends included.
    struct Walk: CustomStringConvertible {
        let description: String
        let from: (i: Int, j: Int)
        let to: (i: Int, j: Int)

        var steps: Int { max(abs(to.i - from.i), abs(to.j - from.j)) }

        func point(_ step: Int) -> (i: Int, j: Int) {
            (from.i + (to.i - from.i).signum() * step, from.j + (to.j - from.j).signum() * step)
        }

        /// The axis the walk runs along, and its sign; a diagonal has none.
        var axis: (index: Int, sign: Int)? {
            from.j == to.j ? (0, (to.i - from.i).signum()) : from.i == to.i ? (1, (to.j - from.j).signum()) : nil
        }
    }

    /// The four crossings, each in through another edge of the house and out through the one opposite, from
    /// one and a half tiles before it to one and a half tiles past it.
    static let crossings = [
        Walk(description: "in at j 4", from: (500, 250), to: (500, 750)), Walk(description: "in at j 6", from: (500, 750), to: (500, 250)),
        Walk(description: "in at i 4", from: (250, 500), to: (750, 500)), Walk(description: "in at i 6", from: (750, 500), to: (250, 500)),
    ]

    /// The house and a walker at `point`, the walker keyed below the house or above it.
    static func scene(_ house: Box = house, walkerAt point: (i: Int, j: Int), keyedFirst: Bool) -> (sprites: [Sprite], boxes: [Box]) {
        let walker = walker(point.i, point.j)
        let sprites = [
            BoxSortTests.sprite(0, house, houseKey), BoxSortTests.sprite(1, walker, SpriteOrder(depth: keyedFirst ? -5 : 5, id: 2)),
        ]
        return (sprites, [house, walker])
    }

    /// Where each sprite is drawn.
    static func places(_ order: [Int]) -> [Int] {
        var place = [Int](repeating: 0, count: order.count)
        for (position, index) in order.enumerated() { place[index] = position }
        return place
    }

    /// What one step of a two-box walk showed: the relation of the walker to the house, computed here from the
    /// sprites as the sort sees them, and whether the walker was drawn after the house.
    struct Step {
        var relation: BoxSort.Relation
        var walkerOnTop: Bool
    }

    /// Walks `walk` past `house` and holds every step to the relation, to the brute force where the boxes do not
    /// intersect and, through one cache for the whole walk, to E-SORT-9: one box re-sorted a step.
    static func walked(
        _ walk: Walk, past house: Box = house, on projection: Projection, keyedFirst: Bool, boxSort: Bool = true
    ) throws -> [Step] {
        let grid = try projection.engine()
        let view = BoxSort.View(grid)
        let cache = BoxSort.Cache()
        var held: BoxSortCacheTests.Held?
        var steps = [Step]()
        for step in 0...walk.steps {
            let (sprites, boxes) = scene(house, walkerAt: walk.point(step), keyedFirst: keyedFirst)
            let note = "\(projection) \(walk) step \(step)"
            let result: BoxSort.Result
            if boxSort {
                result = try BoxSortCacheTests.check(sprites, on: grid, through: cache, after: &held, note)
                if step > 0 { #expect(result.resorted == 1, "\(note)") }
            } else {
                result = try SpriteOrder.sorted(of: sprites, projection: grid, boxSort: false)
            }
            let onTop = places(result.order)[1] > places(result.order)[0]
            let extents = sprites.compactMap(BoxSortCacheTests.extent)
            let relation = BoxSort.relation(extents[1], extents[0], view: view)
            steps.append(Step(relation: relation, walkerOnTop: onTop))
            guard boxSort else { continue }
            switch relation {
            case .inFront: #expect(onTop, "\(note): in front by the relation, drawn first")
            case .behind: #expect(!onTop, "\(note): behind by the relation, drawn last")
            case .none: #expect(onTop == !keyedFirst, "\(note): unrelated, and not in key order")
            }
            #expect(result.cycles.isEmpty, "\(note)")
            // Apart or touching, the relation is the true occlusion: the brute force's.
            if !boxes[1].intersects(boxes[0]) {
                let expected: BoxSort.Relation =
                    switch BoxOracle.verdict(boxes[1], boxes[0], projection) {
                    case .firstInFront: .inFront
                    case .secondInFront: .behind
                    case .apart, .undecided: .none
                    }
                #expect(relation == expected, "\(note): the brute force says \(expected)")
            }
        }
        return steps
    }

    /// How often the walker's side of the house changed over the steps on which the two are related.
    static func flips(_ steps: [Step], by side: (Step) -> Bool) -> Int {
        let related = steps.filter { $0.relation != .none }.map(side)
        return zip(related, related.dropFirst()).filter { $0 != $1 }.count
    }

    // MARK: happy

    @Test func `E-SORT-4 a walker crossing each edge of a 2x2 is ordered as the relation says at every step`() throws {
        for projection in Self.projections {
            for walk in Self.crossings {
                for keyedFirst in [true, false] {
                    let steps = try Self.walked(walk, on: projection, keyedFirst: keyedFirst)
                    #expect(steps.count == 501)
                    // The crossing is one: the walker is related to the house on a good part of it.
                    let related = steps.filter { $0.relation != .none }.count
                    #expect(related > 200, "\(projection) \(walk): related on \(related) steps")
                }
            }
        }
    }

    @Test func `E-SORT-4 the order flips exactly once per crossing`() throws {
        for projection in Self.projections {
            let toward = BoxSort.View(try projection.engine()).direction
            for walk in Self.crossings {
                let (axis, sign) = try #require(walk.axis)
                for keyedFirst in [true, false] {
                    let steps = try Self.walked(walk, on: projection, keyedFirst: keyedFirst)
                    let drawn = Self.flips(steps) { $0.walkerOnTop }
                    #expect(drawn == Self.flips(steps) { $0.relation == .inFront })
                    let related = steps.filter { $0.relation != .none }
                    if toward[axis] == 0 {
                        // Across the view the walker passes neither behind nor in front: one side throughout.
                        #expect(drawn == 0, "\(projection) \(walk): \(drawn) flips across the view")
                    } else {
                        #expect(drawn == 1, "\(projection) \(walk): \(drawn) flips")
                        // Toward the viewer it starts behind and ends in front, and away from the viewer the reverse.
                        let approaching = toward[axis] * Double(sign) > 0
                        #expect(related.first?.walkerOnTop == !approaching && related.last?.walkerOnTop == approaching, "\(projection) \(walk)")
                    }
                }
            }
        }
        // The orthogonal grid looks along j alone, so the two crossings along i are the ones without a flip.
        #expect(BoxSort.View(try CorpusProjection.orthogonal.grid()).direction.x == 0)
        #expect(Self.crossings.map { $0.axis?.index } == [1, 1, 0, 0] && Self.crossings.map { $0.axis?.sign } == [1, -1, 1, -1])
    }

    @Test func `E-SORT-4 walkers crossing the box and each other are each in order`() throws {
        // Four walkers at once, one per edge, on lanes that cross inside the footprint.
        let lanes = [
            Walk(description: "south", from: (450, 250), to: (450, 750)), Walk(description: "north", from: (550, 750), to: (550, 250)),
            Walk(description: "east", from: (250, 450), to: (750, 450)), Walk(description: "west", from: (750, 550), to: (250, 550)),
        ]
        for projection in Self.projections {
            let grid = try projection.engine()
            let view = BoxSort.View(grid)
            let cache = BoxSort.Cache()
            var held: BoxSortCacheTests.Held?
            var (judged, amongWalkers) = (0, 0)
            for step in 0...500 {
                var sprites = [BoxSortTests.sprite(0, Self.house, Self.houseKey)]
                for (index, lane) in lanes.enumerated() {
                    let point = lane.point(step)
                    // Keyed against each other and around the house's key.
                    sprites.append(BoxSortTests.sprite(index + 1, Self.walker(point.i, point.j), SpriteOrder(depth: Float(index * 4 - 6), id: index + 2)))
                }
                let note = "\(projection) step \(step)"
                let result = try BoxSortCacheTests.check(sprites, on: grid, through: cache, after: &held, note)
                if step > 0 { #expect(result.resorted == 4, "\(note)") }
                #expect(result.cycles.isEmpty, "\(note)")
                let place = Self.places(result.order)
                let extents = sprites.compactMap(BoxSortCacheTests.extent)
                for a in extents.indices {
                    for b in extents.indices where b > a {
                        switch BoxSort.relation(extents[a], extents[b], view: view) {
                        case .behind: #expect(place[a] < place[b], "\(note): \(a) behind \(b)")
                        case .inFront: #expect(place[a] > place[b], "\(note): \(a) in front of \(b)")
                        case .none: continue
                        }
                        judged += 1
                        if a > 0 { amongWalkers += 1 }
                    }
                }
            }
            #expect(judged > 1500 && amongWalkers > 100, "\(projection): \(judged) related pairs, \(amongWalkers) among walkers")
        }
    }

    // MARK: unhappy

    @Test func `E-SORT-4 control without the box sort the walker never changes order`() throws {
        for projection in Self.projections {
            for keyedFirst in [true, false] {
                // Along j, which every projection looks along: by the key alone the walker stays on its side.
                let steps = try Self.walked(Self.crossings[0], on: projection, keyedFirst: keyedFirst, boxSort: false)
                #expect(Self.flips(steps) { $0.walkerOnTop } == 0)
                #expect(Self.flips(steps) { $0.relation == .inFront } == 1)
                let wrong = steps.filter { $0.relation != .none && $0.walkerOnTop != ($0.relation == .inFront) }.count
                #expect(wrong > 100, "\(projection): \(wrong) steps against the relation")
            }
        }
    }

    // MARK: edge

    @Test func `E-SORT-4 touching, one step in, centre on the edge and one step out`() throws {
        for projection in Self.projections {
            let grid = try projection.engine()
            let view = BoxSort.View(grid)
            #expect(view.direction.y > 0, "\(projection) looks along j")
            let house = BoxSortTests.extent(Self.house)
            // The walker's centre along j at i 5: its box touches the house at 380 and at 620.
            let expected: [(j: Int, relation: BoxSort.Relation, intersects: Bool)] = [
                (379, .behind, false), (380, .behind, false), (381, .behind, true), (399, .behind, true), (400, .behind, true),
                (401, .behind, true), (479, .behind, true), (521, .inFront, true), (599, .inFront, true), (600, .inFront, true),
                (601, .inFront, true), (619, .inFront, true), (620, .inFront, false), (621, .inFront, false),
            ]
            for (j, relation, intersects) in expected {
                let (sprites, boxes) = Self.scene(walkerAt: (500, j), keyedFirst: relation == .inFront)
                let walker = try #require(BoxSortCacheTests.extent(sprites[1]))
                #expect(boxes[1].intersects(boxes[0]) == intersects, "\(projection) j \(j)")
                #expect(BoxSort.relation(walker, house, view: view) == relation, "\(projection) j \(j)")
                // Keyed against it, the relation still decides.
                let order = try SpriteOrder.sorted(of: sprites, projection: grid).order
                #expect(order == (relation == .inFront ? [0, 1] : [1, 0]), "\(projection) j \(j)")
                // The faces that touch are the same numbers, not nearly: touching is decided as separated.
                if j == 380 { #expect(walker.max.y == house.min.y) }
                if j == 620 { #expect(walker.min.y == house.max.y) }
            }
        }
        // The first and the last step of a walk are its ends, and a walk of no step is one point.
        let walk = Self.crossings[1]
        #expect(walk.point(0).j == 750 && walk.point(walk.steps).j == 250 && walk.point(walk.steps).i == 500 && walk.steps == 500)
        #expect(Walk(description: "still", from: (1, 1), to: (1, 1)).steps == 0)
    }

    @Test func `E-SORT-4 a walk along an edge, through a corner and over a flat box`() throws {
        let plaza = Box.tiles(4, 4, 0, size: (2, 2), height: 0)
        for projection in Self.projections {
            // Along the house's side at i 4, touching it all the way and never inside: the brute force judges
            // every step.
            let beside = try Self.walked(Walk(description: "along i 4", from: (380, 250), to: (380, 750)), on: projection, keyedFirst: false)
            #expect(Self.flips(beside) { $0.walkerOnTop } <= 1, "\(projection)")
            // Through two corners, along both axes at once.
            let diagonal = try Self.walked(Walk(description: "diagonal", from: (250, 250), to: (750, 750)), on: projection, keyedFirst: false)
            #expect(Self.flips(diagonal) { $0.walkerOnTop } == 1, "\(projection)")
            #expect(diagonal.filter { $0.relation != .none }.last?.walkerOnTop == true)
            // Over a flat 2x2: standing on it the walker is in front, whatever its key.
            for walk in Self.crossings {
                let over = try Self.walked(walk, past: plaza, on: projection, keyedFirst: true)
                let (axis, _) = try #require(walk.axis)
                var standing = 0
                for (step, shown) in over.enumerated() {
                    let point = walk.point(step)
                    // Its box over the plaza's footprint with area: at 380 and 620 they only touch.
                    guard (381...619).contains(axis == 0 ? point.i : point.j) else { continue }
                    #expect(shown.relation == .inFront && shown.walkerOnTop, "\(projection) \(walk) step \(step)")
                    standing += 1
                }
                #expect(standing == 239)
            }
        }
    }
}
