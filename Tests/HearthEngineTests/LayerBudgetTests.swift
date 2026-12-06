import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// E-LAYER-7 on the projection, with no frame and no device: the minimum zoom a visible-tile budget sets, held to
/// `visibleTiles` itself over seeded pans of every sampled view.
@Suite struct LayerBudgetTests {
    static let budget = 4000
    /// Far larger than any view at the minimum zoom, so that no count is cut by the map's edge.
    static let bounds = GridBounds(i: -8192...8192, j: -8192...8192)
    /// iPad (9th gen) both ways, other iPads and iPhones in points, a Mac window, and the degenerate shapes.
    static let named: [(Double, Double)] = [
        (810, 1080), (1080, 810), (1024, 1366), (375, 667), (430, 932), (1440, 900), (1, 1), (1, 2000), (2000, 1),
    ]
    static let paddings = [GridPadding.none, GridPadding(maxHeight: 3)]

    static func failure(_ body: () throws(EngineError) -> Void) -> EngineError? {
        do throws(EngineError) {
            try body()
            return nil
        } catch {
            return error
        }
    }

    /// How many tiles a view of `width` by `height` points at `scale` shows with its centre over grid (`i`, `j`).
    static func count(
        _ projection: GridProjection, width: Double, height: Double, scale: Double, at centre: GridPoint, padding: GridPadding
    ) throws -> Int {
        let world = projection.worldPoint(of: centre)
        let camera = try Camera(scale: scale, translation: ViewPoint(x: width / 2 - world.x * scale, y: height / 2 - world.y * scale))
        return try projection.visibleTiles(in: camera.visibleWorld(width: width, height: height), padding: padding, within: bounds).count
    }

    static func centre(_ random: inout SplitMix64) -> GridPoint {
        GridPoint(i: Double.random(in: -4000...4000, using: &random), j: Double.random(in: -4000...4000, using: &random))
    }

    @Test func `E-LAYER-7 the minimum zoom keeps visible tiles within the budget for every sampled size`() throws {
        var random = SplitMix64(seed: 0x1A7E_0007)
        let seeded = (0..<100).map { _ in (Double.random(in: 1...2500, using: &random), Double.random(in: 1...2500, using: &random)) }
        var worstIPad = 0, checked = 0
        for kind in CorpusProjection.allCases {
            let projection = try kind.grid()
            for padding in Self.paddings {
                for (index, size) in (Self.named + seeded).enumerated() {
                    let minimum = try projection.minimumScale(
                        visibleTileBudget: Self.budget, viewWidth: size.0, viewHeight: size.1, padding: padding)
                    #expect(minimum.isFinite && minimum > 0)
                    // The iPad sizes get 200 pans; every other size 32, half at the minimum, half up to four times it.
                    let pans = index < 2 ? 200 : 32
                    for pan in 0..<pans {
                        let scale = pan % 2 == 0 ? minimum : minimum * Double.random(in: 1...4, using: &random)
                        let shown = try Self.count(
                            projection, width: size.0, height: size.1, scale: scale, at: Self.centre(&random), padding: padding)
                        #expect(shown <= Self.budget, "\(kind) \(padding) \(size) at \(scale): \(shown)")
                        if index < 2 && kind == .diamond48x28 && padding.maxHeight == 3 {
                            worstIPad = max(worstIPad, shown)
                        }
                        checked += 1
                    }
                }
            }
        }
        #expect(worstIPad <= Self.budget && worstIPad > Self.budget / 2 && checked == 6 * (2 * 200 + 107 * 32))
    }

    @Test func `Perf E-LAYER-7 visible tiles at the minimum zoom on the iPad (9th gen)`() throws {
        // The most tiles 200 seeded pans of the 810x1080 view show at its minimum zoom on the 48x28 diamond, with
        // the padding of three levels.
        var random = SplitMix64(seed: 0x1A7E_0107)
        let projection = try CorpusProjection.diamond48x28.grid()
        let padding = GridPadding(maxHeight: 3)
        let minimum = try projection.minimumScale(visibleTileBudget: Self.budget, viewWidth: 810, viewHeight: 1080, padding: padding)
        var worst = 0
        for _ in 0..<200 {
            worst = max(worst, try Self.count(projection, width: 810, height: 1080, scale: minimum, at: Self.centre(&random), padding: padding))
        }
        print("PERF layer.visible_tiles_min_zoom_ipad \(worst) tiles count")
        #expect(worst <= Self.budget && worst > Self.budget / 2)
    }

    @Test func `E-LAYER-7 the minimum zoom is not far below what the budget allows`() throws {
        var random = SplitMix64(seed: 0x1A7E_0017)
        let seeded = (0..<20).map { _ in (Double.random(in: 100...2500, using: &random), Double.random(in: 100...2500, using: &random)) }
        let sizes = Self.named.filter { $0.0 >= 100 && $0.1 >= 100 } + seeded
        #expect(sizes.count == 26)
        for kind in CorpusProjection.allCases {
            let projection = try kind.grid()
            for padding in Self.paddings {
                for size in sizes {
                    let minimum = try projection.minimumScale(
                        visibleTileBudget: Self.budget, viewWidth: size.0, viewHeight: size.1, padding: padding)
                    var worst = 0
                    for _ in 0..<32 {
                        worst = max(worst, try Self.count(projection, width: size.0, height: size.1, scale: minimum, at: Self.centre(&random), padding: padding))
                    }
                    // At least half the budget is shown: the bound does not waste the zoom.
                    #expect(worst >= Self.budget / 2 && worst <= Self.budget, "\(kind) \(padding) \(size): \(worst)")
                }
            }
        }
    }

    @Test func `E-LAYER-7 a budget or view no zoom can serve is refused`() throws {
        let projection = try CorpusProjection.diamond48x28.grid()
        func refusal(_ budget: Int, _ width: Double = 810, _ height: Double = 1080, _ padding: GridPadding = .none) -> EngineError? {
            Self.failure { () throws(EngineError) in
                _ = try projection.minimumScale(visibleTileBudget: budget, viewWidth: width, viewHeight: height, padding: padding)
            }
        }
        #expect(refusal(0) == .invalidGrid(.budgetTooSmall(0)) && refusal(-1) == .invalidGrid(.budgetTooSmall(-1)))
        #expect(refusal(1, 810, 1080, GridPadding(maxHeight: 100)) == .invalidGrid(.budgetTooSmall(1)))
        // A padded tile with its cell needs eight tiles' area on the diamond: 8 is refused, 9 is served.
        #expect(refusal(8) == .invalidGrid(.budgetTooSmall(8)) && refusal(9) == nil)
        // A view whose scale would be past a Double.
        #expect(refusal(1, 1e308, 1e308) == .invalidGrid(.budgetTooSmall(1)))
        for (width, height) in [(0.0, 100.0), (100, 0), (-5, 100), (100, -0.5)] {
            #expect(refusal(4000, width, height) == .invalidGrid(.viewNotPositive), "\(width) \(height)")
        }
        #expect(refusal(4000, .nan) == .invalidGrid(.valueNotFinite("viewWidth")))
        #expect(refusal(4000, 100, .infinity) == .invalidGrid(.valueNotFinite("viewHeight")))
        #expect(refusal(4000, 100, 100, GridPadding(maxHeight: .nan)) == .invalidGrid(.valueNotFinite("padding.maxHeight")))
        #expect(refusal(4000, 100, 100, GridPadding(bottom: -.infinity)) == .invalidGrid(.valueNotFinite("padding.bottom")))
        #expect(GridFault.budgetTooSmall(3).description == "no zoom keeps the visible tiles within a budget of 3")
        #expect(GridFault.viewNotPositive.description == "a view without area shows no tile")
    }

    @Test func `E-LAYER-7 the minimum zoom is monotone`() throws {
        var random = SplitMix64(seed: 0x1A7E_0027)
        var compared = 0
        for index in 0..<1000 {
            let projection = index % 4 == 3 ? try GridProjectionTests.lattice(&random) : try CorpusProjection.allCases[index % 3].grid()
            let padding = GridPadding(maxHeight: Double(Int.random(in: 0...3, using: &random)))
            let width = Double.random(in: 1...3000, using: &random), height = Double.random(in: 1...3000, using: &random)
            let budget = Int.random(in: 100...100_000, using: &random)
            guard let base = try? projection.minimumScale(visibleTileBudget: budget, viewWidth: width, viewHeight: height, padding: padding) else {
                // A random lattice whose padded tile needs more than the budget: a larger budget may serve it. The
                // test projections are always served at 100 tiles or more.
                #expect(index % 4 == 3, "case \(index) on a test projection was refused")
                continue
            }
            compared += 1
            let more = try projection.minimumScale(visibleTileBudget: budget * 2, viewWidth: width, viewHeight: height, padding: padding)
            let wider = try projection.minimumScale(visibleTileBudget: budget, viewWidth: width * 1.5, viewHeight: height, padding: padding)
            let taller = try projection.minimumScale(visibleTileBudget: budget, viewWidth: width, viewHeight: height + 1, padding: padding)
            #expect(more <= base && wider >= base && taller >= base, "case \(index)")
            #expect(more < base && wider > base, "case \(index)")
        }
        // The skips are few: nearly every case was compared, not passed over.
        #expect(compared >= 900, "\(compared) of 1000 cases compared")
        // The largest budget still gives a scale a camera can hold.
        let largest = try CorpusProjection.diamond48x28.grid().minimumScale(visibleTileBudget: .max, viewWidth: 810, viewHeight: 1080)
        #expect(largest.isFinite && largest > 0)
        #expect(throws: Never.self) { try Camera(scale: largest) }
    }
}
