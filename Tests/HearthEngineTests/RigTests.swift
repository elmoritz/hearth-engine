import Foundation
import HearthHarness
import Testing

@testable import HearthEngine

/// Layered rigs (E-RIG-1..3): sheets of one grid sharing a frame and a facing, on the CPU and on a real device.
/// The reference composite is `SpriteReference` over the cells cut out of the sheets here, texel for pixel.
@Suite struct RigTests {
    static let columns = 4
    static let rows = 2
    static let target = RenderTarget(width: 24, height: 16)
    static let rect = PixelRect(x: 8, y: 4, width: 8, height: 8)
    static let ground = RGBA8(40, 90, 160)
    static let frames = PartMotion.frames(count: columns, period: 1)

    /// The sheet of layer `layer`: every cell its own colour, changing with x so a mirror shows, with holes and a
    /// half-transparent column so the layers under it show. `mouth` changes three texels of every cell.
    static func sheet(_ layer: Int, cell: Int = 8, mouth: Bool = false) throws -> PixelImage {
        try TextureFixtures.image(width: columns * cell, height: rows * cell) { px, py in
            let (column, row, x, y) = (px / cell, py / cell, px % cell, py % cell)
            if mouth, y == cell - 2, x >= 2, x < 5 { return RGBA8(250, 250, 20) }
            guard (x + 2 * y + layer) % 4 != 0 else { return .clear }
            let color = RGBA8(UInt8(30 + column * 50 + x % 8 * 6), UInt8(40 + row * 100 + layer * 5), UInt8(20 + layer * 14 % 230), x == layer % cell ? 128 : 255)
            return color.premultiplied()
        }
    }

    static func id(_ layer: Int) -> TextureID { TextureID(String(format: "rig/%02d", layer)) }

    static func rig(_ count: Int, column: Int = 1, row: Int = 0, mirrorAxis: Float? = nil) -> SpriteRig {
        SpriteRig(
            rect: rect, columns: columns, rows: rows, column: column, row: row,
            layers: (0..<count).map { SpriteRig.Layer(sheet: .texture(id($0)), kind: $0 == 3 ? .glow : .surface) }, mirrorAxis: mirrorAxis)
    }

    static func sheets(_ count: Int) throws -> [TextureID: PixelImage] {
        var sheets: [TextureID: PixelImage] = ["rig/mouth": try sheet(2, mouth: true), "rig/large": try sheet(2, cell: 16)]
        for layer in 0..<count { sheets[id(layer)] = try sheet(layer) }
        return sheets
    }

    static func renderer(_ restrictions: GPURestrictions, _ sheets: [TextureID: PixelImage]) async throws -> OffscreenRenderer {
        let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
        for (id, image) in sheets { try renderer.setTexture(id, image: image) }
        return renderer
    }

    static func frame(_ sprite: Sprite) -> FrameDescription {
        FrameDescription(clearColor: ground, sprites: [sprite])
    }

    /// The cell a layer of `rig` shows, cut out of its sheet, flipped when the rig is mirrored.
    static func cell(of sheet: PixelImage, _ rig: SpriteRig) throws -> PixelImage {
        let (width, height) = (sheet.width / rig.columns, sheet.height / rig.rows)
        return try TextureFixtures.image(width: width, height: height) { x, y in
            sheet[rig.column * width + (rig.mirrorAxis == nil ? x : width - 1 - x), rig.row * height + y] ?? .magenta
        }
    }

    /// The reference composite: each layer's cell as a texture of its own, back to front, over the rectangle the
    /// rig lands on (moved by its mirror: what was `d` left of the axis is `d` right of it).
    static func reference(_ rig: SpriteRig, _ sheets: [TextureID: PixelImage]) throws -> PixelImage {
        var cells = [TextureID: PixelImage]()
        var layers = [SpriteLayer]()
        for (index, layer) in rig.layers.enumerated() {
            guard case .texture(let id) = layer.sheet else { continue }
            cells[TextureID("cell/\(index)")] = try cell(of: try #require(sheets[id]), rig)
            layers.append(SpriteLayer(fill: .texture(TextureID("cell/\(index)")), kind: layer.kind, intensity: layer.alpha))
        }
        var rect = rig.rect
        if let axis = rig.mirrorAxis {
            rect.x += 2 * axis - rect.width
        }
        let sprite = Sprite(rect: rect, layers: layers, tint: rig.tint, alpha: rig.alpha, mode: rig.mode)
        return try SpriteReference.render(frame(sprite), target: target, textures: cells)
    }

    static func passes(_ image: PixelImage, _ expected: PixelImage) throws -> Bool {
        try NearExact.compare(image, expected, tolerance: SpriteGPUTests.tolerance).passed
    }

    static func table(_ sheets: [TextureID: PixelImage], pending: [TextureID] = []) -> TextureTable {
        .testing(resident: sheets.mapValues { (width: $0.width, height: $0.height) }, nonResident: pending)
    }

    static func plan(_ sprite: Sprite, _ table: TextureTable, options: RenderOptions = RenderOptions()) throws(EngineError) -> FramePlan {
        try FramePlan(frame: frame(sprite), target: target, options: options, table: table)
    }

    static func failure(_ sprite: Sprite, _ table: TextureTable) -> EngineError? {
        do {
            _ = try plan(sprite, table)
            return nil
        } catch {
            return error
        }
    }

    /// The uv rectangle of cell (`column`, `row`) of a whole sheet of the rig's grid, whatever the sheet's size.
    static func uv(_ column: Int, _ row: Int) -> SIMD4<Float> {
        SIMD4(Float(column) / Float(columns), Float(row) / Float(rows), Float(column + 1) / Float(columns), Float(row + 1) / Float(rows))
    }

    // MARK: E-RIG-1

    @Test func `E-RIG-1 every layer of a rig shows the rig's column and row at every sampled time`() throws {
        var sheets = try Self.sheets(16)
        // Sheets of other sizes share the grid.
        sheets[Self.id(5)] = try Self.sheet(5, cell: 16)
        sheets[Self.id(9)] = try Self.sheet(9, cell: 4)
        let table = Self.table(sheets)
        for row in 0..<Self.rows {
            for step in 0..<32 {
                let time = EngineTime(seconds: Double(step) / 16)
                let column = Self.frames.column(at: time)
                #expect(column == step / 4 % 4)
                var rig = Self.rig(16, column: column, row: row)
                rig.layers[3].kind = .surface
                let plan = try Self.plan(rig.sprite, table)
                #expect(plan.draws.count == 16 && plan.places.allSatisfy { $0.uv == Self.uv(column, row) })
                // Each layer its own sheet, back to front.
                #expect(plan.draws.map { BatchPlanTests.slot($0) } == (0..<16).map { table.index[Self.id($0)] })
                #expect(plan.places.allSatisfy { $0.topLeft == SIMD2(8, 4) && $0.bottomRight == SIMD2(16, 12) })
                #expect(plan.batches.count == 1 && plan.sprites == [FramePlan.SpriteSpan(sprite: 0, draws: 0..<16)])
                // The sprite is the rig's: one cell pose on every layer.
                #expect(rig.sprite.stack.allSatisfy { element in
                    if case .layer(let layer) = element { layer.pose == .cell(column: column, count: 4, row: row, rows: 2) } else { false }
                })
            }
        }
    }

    @Test(.requiresGPU) func `E-RIG-1 a rig of N layers equals the reference composite`() async throws {
        let sheets = try Self.sheets(16)
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions, sheets)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for count in [1, 4, 16] {
                for (column, row) in [(0, 0), (2, 1), (3, 0), (3, 1)] {
                    let rig = Self.rig(count, column: column, row: row)
                    let image = try renderer.render(Self.frame(rig.sprite), target: Self.target)
                    #expect(try Self.passes(image, try Self.reference(rig, sheets)), "\(count) layers, cell \(column), \(row)")
                    #expect(renderer.counters.draws == 2 && renderer.counters.instances == count)
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-RIG-1 control one layer a frame behind or a row off misses the composite`() async throws {
        let sheets = try Self.sheets(4)
        let renderer = try await Self.renderer(.none, sheets)
        let rig = Self.rig(4, column: 2, row: 1)
        let expected = try Self.reference(rig, sheets)
        #expect(try Self.passes(try renderer.render(Self.frame(rig.sprite), target: Self.target), expected))
        for pose in [SpriteLayer.Pose.cell(column: 1, count: 4, row: 1, rows: 2), .cell(column: 2, count: 4, row: 0, rows: 2)] {
            var broken = rig.sprite
            broken.stack[1] = .layer(SpriteLayer(fill: .texture(Self.id(1)), pose: pose))
            #expect(try !Self.passes(try renderer.render(Self.frame(broken), target: Self.target), expected))
        }
    }

    @Test func `E-RIG-1 a cell outside the grid, a sheet the grid does not divide and a trimmed sheet are refused`() throws {
        var sheets = try Self.sheets(2)
        sheets["narrow"] = try TextureFixtures.image(width: 30, height: 16) { _, _ in .red }
        sheets["short"] = try TextureFixtures.image(width: 32, height: 15) { _, _ in .red }
        let table = Self.table(sheets)
        func refused(_ change: (inout SpriteRig) -> Void) -> EngineError? {
            var rig = Self.rig(2)
            change(&rig)
            // A valid sprite first, so the index names the rig's.
            do {
                _ = try FramePlan(frame: FrameDescription(sprites: [Self.rig(1).sprite, rig.sprite]), target: Self.target, options: RenderOptions(), table: table)
                return nil
            } catch {
                return error
            }
        }
        #expect(refused { _ in } == nil)
        for column in [4, 5, -1, .max, .min] {
            #expect(refused { $0.column = column } == .invalidSprite(index: 1, .cellOutOfRange(column: column, count: 4)))
        }
        for row in [2, 3, -1, .max, .min] {
            #expect(refused { $0.row = row } == .invalidSprite(index: 1, .rowOutOfRange(row: row, rows: 2)))
        }
        // A grid of no rows or columns has no cell.
        #expect(refused { $0.rows = 0 } == .invalidSprite(index: 1, .rowOutOfRange(row: 0, rows: 0)))
        #expect(refused { $0.rows = -2 } == .invalidSprite(index: 1, .rowOutOfRange(row: 0, rows: -2)))
        #expect(refused { $0.columns = 0 } == .invalidSprite(index: 1, .cellOutOfRange(column: 1, count: 0)))
        // The column is asked first, then the row.
        #expect(refused { $0.column = 9; $0.row = 9 } == .invalidSprite(index: 1, .cellOutOfRange(column: 9, count: 4)))
        #expect(refused { $0.layers[1].sheet = .texture("narrow") } == .invalidSprite(index: 1, .sheetNotDivisible(width: 30, count: 4)))
        #expect(refused { $0.layers[1].sheet = .texture("short") } == .invalidSprite(index: 1, .sheetRowsNotDivisible(height: 15, rows: 2)))
        #expect(refused { $0.rows = 3; $0.row = 2 } == .invalidSprite(index: 1, .sheetRowsNotDivisible(height: 16, rows: 3)))
        // A trimmed region is not a sheet.
        let trimmed = TextureRegion(name: "walk", x: 0, y: 0, width: 32, height: 16, trim: TextureTrim(sourceWidth: 64, sourceHeight: 16, offsetX: 0, offsetY: 0))
        let atlas = TextureTable.testing(resident: ["atlas": (32, 16), Self.id(0): (32, 16)], regions: ["atlas": [trimmed, TextureRegion(name: "whole", x: 0, y: 0, width: 32, height: 16)]])
        var rig = Self.rig(1)
        rig.layers[0].sheet = .region("atlas", "walk", .nearest)
        #expect(Self.failure(rig.sprite, atlas) == .invalidSprite(index: 0, .sheetTrimmed))
        rig.layers[0].sheet = .region("atlas", "whole", .nearest)
        #expect(try Self.plan(rig.sprite, atlas).places.map(\.uv) == [Self.uv(1, 0)])
        #expect(SpriteFault.rowOutOfRange(row: 2, rows: 2).description == "row 2 is not one of a sheet of 2")
        #expect(SpriteFault.sheetRowsNotDivisible(height: 15, rows: 2).description == "a sheet 15 texels high does not divide into 2 rows")
    }

    @Test func `E-RIG-1 no layer, one layer, 16 and 17 layers, a 1x1 grid, the last column and row`() throws {
        let sheets = try Self.sheets(17)
        let table = Self.table(sheets)
        #expect(try Self.plan(Self.rig(0).sprite, table).draws.isEmpty)
        #expect(try Self.plan(Self.rig(0).sprite, table).sprites == [FramePlan.SpriteSpan(sprite: 0, draws: 0..<0)])
        #expect(try Self.plan(Self.rig(1).sprite, table).draws.count == 1)
        // The engine has no ceiling at 16: the 17th layer is drawn like the others, in the same draw.
        let sixteen = try Self.plan(Self.rig(16).sprite, table)
        let seventeen = try Self.plan(Self.rig(17).sprite, table)
        #expect(sixteen.draws.count == 16 && seventeen.draws.count == 17 && Array(seventeen.draws.prefix(16)) == sixteen.draws)
        #expect(sixteen.batches.count == 1 && seventeen.batches.count == 2 && seventeen.places.allSatisfy { $0.uv == Self.uv(1, 0) })
        // A grid of one cell is the whole sheet; the default grid is a strip of one row.
        var whole = Self.rig(1, column: 0)
        whole.columns = 1
        whole.rows = 1
        #expect(try Self.plan(whole.sprite, table).places.map(\.uv) == [SIMD4(0, 0, 1, 1)])
        let strip = SpriteRig(rect: Self.rect, columns: 4, layers: [SpriteRig.Layer(sheet: .texture(Self.id(0)))])
        #expect(strip.rows == 1 && strip.row == 0 && strip.column == 0 && strip.sprite.order == nil && strip.sprite.tint == .white)
        #expect(try Self.plan(strip.sprite, table).places.map(\.uv) == [SIMD4(0, 0, 0.25, 1)])
        #expect(try Self.plan(Self.rig(2, column: 3, row: 1).sprite, table).places.map(\.uv) == [SIMD4(0.75, 0.5, 1, 1), SIMD4(0.75, 0.5, 1, 1)])
        // Time 0, negative and very large: the column is always one of the grid's.
        for seconds in [0, -0.25, -1e9, 1e12, 2_592_000.75] {
            let column = Self.frames.column(at: EngineTime(seconds: seconds))
            #expect((0..<4).contains(column))
            #expect(try Self.plan(Self.rig(3, column: column).sprite, table).places.allSatisfy { $0.uv == Self.uv(column, 0) })
        }
        #expect(Self.frames.column(at: EngineTime(seconds: 0)) == 0 && Self.frames.column(at: EngineTime(seconds: -0.25)) == 3)
        // What applies to the sprite is the rig's.
        var dressed = Self.rig(2)
        dressed.tint = .red
        dressed.alpha = 0.5
        dressed.mode = .silhouette(.blue)
        dressed.canvas = CanvasSize(width: 16, height: 16)
        dressed.order = SpriteOrder(depth: 2, id: 9)
        let sprite = dressed.sprite
        #expect(sprite.tint == .red && sprite.alpha == 0.5 && sprite.mode == .silhouette(.blue) && sprite.canvas == CanvasSize(width: 16, height: 16))
        #expect(sprite.order == SpriteOrder(depth: 2, id: 9) && sprite.rect == Self.rect && sprite.inserts.isEmpty && sprite.mirrorAxis == nil)
    }

    @Test func `E-RIG-1 the cells of a grid tile the sheet exactly`() throws {
        var random = SplitMix64(seed: 0x0816_0001)
        for _ in 0..<1000 {
            let (columns, rows) = (Int.random(in: 1...9, using: &random), Int.random(in: 1...9, using: &random))
            let (width, height) = (Int.random(in: 1...12, using: &random), Int.random(in: 1...12, using: &random))
            let region = TextureRegion(name: "sheet", x: Int.random(in: 0...64, using: &random), y: Int.random(in: 0...64, using: &random), width: columns * width, height: rows * height)
            var covered = Set<SIMD2<Int>>()
            for row in 0..<rows {
                for column in 0..<columns {
                    let cell = try FramePlan.cell(column: column, of: columns, row: row, of: rows, in: region)
                    #expect(cell.width == width && cell.height == height && cell.name == "sheet" && cell.trim == nil)
                    #expect(cell.x == region.x + column * width && cell.y == region.y + row * height)
                    // A corner of each cell: no two cells share one.
                    #expect(covered.insert(SIMD2(cell.x, cell.y)).inserted)
                }
            }
            #expect(covered.count == columns * rows)
            // One row is the column of the strip.
            #expect(try FramePlan.cell(column: columns - 1, of: columns, row: 0, of: 1, in: region) == (try FramePlan.column(columns - 1, of: columns, in: region)))
            #expect(throws: SpriteFault.sheetRowsNotDivisible(height: region.height, rows: region.height + 1)) {
                try FramePlan.cell(column: 0, of: columns, row: 0, of: region.height + 1, in: region)
            }
        }
        let strip = TextureRegion(name: "s", x: 0, y: 0, width: 8, height: 8)
        #expect(throws: SpriteFault.sheetRowsNotDivisible(height: 8, rows: 0)) { try FramePlan.cell(column: 0, of: 2, row: 0, of: 0, in: strip) }
        #expect(throws: SpriteFault.sheetRowsNotDivisible(height: 8, rows: -1)) { try FramePlan.cell(column: 0, of: 2, row: 0, of: -1, in: strip) }
        #expect(throws: SpriteFault.sheetNotDivisible(width: 8, count: 3)) { try FramePlan.cell(column: 0, of: 3, row: 0, of: 2, in: strip) }
        #expect(try FramePlan.cell(column: 1, of: 2, row: 7, of: 8, in: strip) == TextureRegion(name: "s", x: 4, y: 7, width: 4, height: 1))
    }

    // MARK: E-RIG-2

    @Test(.requiresGPU) func `E-RIG-2 swapping one layer's sheet changes only that layer and keeps the frame`() async throws {
        let sheets = try Self.sheets(4)
        let table = Self.table(sheets)
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions, sheets)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for column in [1, 3] {
                let rig = Self.rig(4, column: column, row: 1)
                var swapped = rig
                swapped.layers[2].sheet = .texture("rig/mouth")
                // The plan: one draw's page differs, and every draw still shows the rig's cell.
                let (before, after) = (try Self.plan(rig.sprite, table), try Self.plan(swapped.sprite, table))
                #expect(after.places == before.places && after.places.allSatisfy { $0.uv == Self.uv(column, 1) })
                #expect(zip(before.draws, after.draws).map { $0 != $1 } == [false, false, true, false])
                #expect(BatchPlanTests.slot(after.draws[2]) == table.index["rig/mouth"])
                // The pixels: the swapped rig is its own composite, and differs from the other only where the two
                // sheets' cells differ.
                let plain = try renderer.render(Self.frame(rig.sprite), target: Self.target)
                let image = try renderer.render(Self.frame(swapped.sprite), target: Self.target)
                #expect(try Self.passes(image, try Self.reference(swapped, sheets)))
                let (old, new) = (try Self.cell(of: try #require(sheets[Self.id(2)]), rig), try Self.cell(of: try #require(sheets["rig/mouth"]), rig))
                var changed = 0
                for y in 0..<Self.target.height {
                    for x in 0..<Self.target.width where image[x, y] != plain[x, y] {
                        changed += 1
                        #expect(old[x - 8, y - 4] != new[x - 8, y - 4], "\(x), \(y)")
                    }
                }
                #expect(changed > 0 && changed <= 3)
            }
        }
    }

    @Test(.requiresGPU) func `E-RIG-2 reverting after a delay restores the bytes`() async throws {
        let sheets = try Self.sheets(4)
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions, sheets)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            func render(at seconds: Double, mouth: Bool) throws -> PixelImage {
                var rig = Self.rig(4, column: Self.frames.column(at: EngineTime(seconds: seconds)), row: 1)
                if mouth { rig.layers[2].sheet = .texture("rig/mouth") }
                return try renderer.render(Self.frame(rig.sprite), target: Self.target)
            }
            // The animation runs on while the mouth is swapped, and after the revert the rig is the rig never swapped.
            let during = try render(at: 0.3, mouth: true)
            #expect(during != (try render(at: 0.3, mouth: false)))
            #expect(try render(at: 0.3, mouth: true) == during)
            let reverted = try render(at: 0.8, mouth: false)
            var never = Self.rig(4, column: 3, row: 1)
            #expect(try matchesExactly(reverted, try renderer.render(Self.frame(never.sprite), target: Self.target)))
            never.column = 1
            #expect(try !matchesExactly(reverted, try renderer.render(Self.frame(never.sprite), target: Self.target)))
        }
    }

    @Test(.requiresGPU) func `E-RIG-2 a layer's alpha fades that layer alone`() async throws {
        let sheets = try Self.sheets(4)
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions, sheets)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for alpha: Float in [0.5, 0.25] {
                var rig = Self.rig(4, column: 2, row: 0)
                rig.layers[1].alpha = alpha
                let image = try renderer.render(Self.frame(rig.sprite), target: Self.target)
                #expect(try Self.passes(image, try Self.reference(rig, sheets)))
                #expect(try !Self.passes(image, try Self.reference(Self.rig(4, column: 2, row: 0), sheets)))
                // The other layers carry their own alpha of 1.
                #expect(try Self.plan(rig.sprite, Self.table(sheets)).draws.map(\.shading.multiplier) == [.one, SIMD4(repeating: alpha), .one, .one])
            }
        }
    }

    @Test(.requiresGPU) func `E-RIG-2 control a swap that restarts the animation misses the frame`() async throws {
        let sheets = try Self.sheets(4)
        let renderer = try await Self.renderer(.none, sheets)
        var swapped = Self.rig(4, column: 2, row: 1)
        swapped.layers[2].sheet = .texture("rig/mouth")
        let expected = try Self.reference(swapped, sheets)
        // The swapped layer back at column 0 while the others are at 2.
        var restarted = swapped.sprite
        restarted.stack[2] = .layer(SpriteLayer(fill: .texture("rig/mouth"), pose: .cell(column: 0, count: 4, row: 1, rows: 2)))
        #expect(try !Self.passes(try renderer.render(Self.frame(restarted), target: Self.target), expected))
        #expect(try Self.passes(try renderer.render(Self.frame(swapped.sprite), target: Self.target), expected))
    }

    @Test func `E-RIG-2 a swap to a missing or pending sheet, and an alpha that is not finite`() throws {
        let sheets = try Self.sheets(3)
        let table = Self.table(sheets, pending: ["rig/loading"])
        var rig = Self.rig(3)
        rig.layers[1].sheet = .texture("rig/nowhere")
        #expect(Self.failure(rig.sprite, table) == .missingTexture("rig/nowhere"))
        // The fallback is that layer's alone, in the rig's place among the others.
        let fallback = try Self.plan(rig.sprite, table, options: RenderOptions(missingTexture: .fallback))
        #expect(fallback.draws.map { BatchPlanTests.slot($0) } == [table.index[Self.id(0)], nil, table.index[Self.id(2)]])
        #expect(fallback.draws[1].source == .color(RenderOptions.fallbackColor) && fallback.batches.count == 1)
        rig.layers[1].sheet = .texture("rig/loading")
        let pending = try Self.plan(rig.sprite, table)
        #expect(pending.draws.count == 2 && pending.nonResident == ["rig/loading"] && pending.usedIDs.contains("rig/loading"))
        let placed = try Self.plan(rig.sprite, table, options: RenderOptions(nonResident: .placeholder(.green)))
        #expect(placed.draws.map(\.source)[1] == .color(.green) && placed.draws.count == 3)
        for alpha in [Float.nan, .infinity, -.infinity] {
            rig.layers[1].alpha = alpha
            #expect(Self.failure(rig.sprite, table) == .invalidSprite(index: 0, .valueNotFinite("stack[1].layer.intensity")))
        }
    }

    @Test func `E-RIG-2 alpha 0, 1 and beyond; a swap to a sheet of another size; a swap on the last frame`() throws {
        let sheets = try Self.sheets(3)
        let table = Self.table(sheets)
        var rig = Self.rig(3, column: 3, row: 1)
        let full = try Self.plan(rig.sprite, table)
        // Alpha 0 is the layer absent; beyond 1 it is the layer, below 0 absent.
        rig.layers[1].alpha = 0
        #expect(try Self.plan(rig.sprite, table).draws == [full.draws[0], full.draws[2]])
        rig.layers[1].alpha = -3
        #expect(try Self.plan(rig.sprite, table).draws.count == 2)
        rig.layers[1].alpha = 7
        #expect(try Self.plan(rig.sprite, table).draws == full.draws)
        rig.layers[1].alpha = 1
        // A sheet of twice the size is the same cell of the same grid, on the last frame too.
        rig.layers[2].sheet = .texture("rig/large")
        let large = try Self.plan(rig.sprite, table)
        #expect(large.places == full.places && large.places.allSatisfy { $0.uv == Self.uv(3, 1) })
        #expect(BatchPlanTests.slot(large.draws[2]) == table.index["rig/large"])
        // Its level of detail follows its own scale: 16 texels over 8 pixels, on a page of one level.
        guard case .texture(_, let draw) = large.draws[2].source else {
            Issue.record("not textured")
            return
        }
        #expect(draw.lod == 0 && draw.clampMin == SIMD2(48.5 / 64, 16.5 / 32) && draw.clampMax == SIMD2(63.5 / 64, 31.5 / 32))
    }

    // MARK: E-RIG-3

    @Test(.requiresGPU) func `E-RIG-3 a mirrored rig equals the mirrored reference composite`() async throws {
        let sheets = try Self.sheets(4)
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions, sheets)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            for row in 0..<Self.rows {
                for axis: Float in [4, 2, 7] {
                    // Every layer and the glow flipped about the one line.
                    let rig = Self.rig(4, column: 1, row: row, mirrorAxis: axis)
                    let image = try renderer.render(Self.frame(rig.sprite), target: Self.target)
                    #expect(try Self.passes(image, try Self.reference(rig, sheets)), "row \(row), axis \(axis)")
                    #expect(renderer.counters.draws == 2)
                }
            }
        }
    }

    @Test(.requiresGPU) func `E-RIG-3 control a rig mirrored layer by layer about each layer's centre, or not at all, misses it`() async throws {
        let sheets = try Self.sheets(4)
        let renderer = try await Self.renderer(.none, sheets)
        let rig = Self.rig(4, column: 1, row: 1, mirrorAxis: 2)
        let expected = try Self.reference(rig, sheets)
        #expect(try Self.passes(try renderer.render(Self.frame(rig.sprite), target: Self.target), expected))
        // Each layer flipped in place (about the middle of its own rectangle) instead of about the rig's axis.
        #expect(try !Self.passes(try renderer.render(Self.frame(Self.rig(4, column: 1, row: 1, mirrorAxis: 4).sprite), target: Self.target), expected))
        #expect(try !Self.passes(try renderer.render(Self.frame(Self.rig(4, column: 1, row: 1).sprite), target: Self.target), expected))
        // And about the middle, the unmirrored rig is not the mirrored one either.
        let centred = try Self.reference(Self.rig(4, column: 1, row: 1, mirrorAxis: 4), sheets)
        #expect(try !Self.passes(try renderer.render(Self.frame(Self.rig(4, column: 1, row: 1).sprite), target: Self.target), centred))
    }

    @Test func `E-RIG-3 an axis that is not finite or puts a corner past Float is refused`() throws {
        let table = Self.table(try Self.sheets(2))
        for axis in [Float.nan, .infinity, -.infinity] {
            #expect(Self.failure(Self.rig(2, mirrorAxis: axis).sprite, table) == .invalidSprite(index: 0, .valueNotFinite("mirrorAxis")))
        }
        for axis in [Float.greatestFiniteMagnitude, -.greatestFiniteMagnitude] {
            #expect(Self.failure(Self.rig(2, mirrorAxis: axis).sprite, table) == .invalidSprite(index: 0, .positionNotFinite(layer: 0)))
        }
        #expect(Self.failure(Self.rig(2, mirrorAxis: 1e30).sprite, table) == nil)
    }

    @Test(.requiresGPU) func `E-RIG-3 the axis at the canvas centre, at an edge and outside the canvas; a canvas scaled into its rectangle`() async throws {
        let sheets = try Self.sheets(3)
        let table = Self.table(sheets)
        func corners(_ rig: SpriteRig) throws -> [[SIMD2<Float>]] {
            try Self.plan(rig.sprite, table).places.map { [$0.topLeft, $0.topRight, $0.bottomLeft, $0.bottomRight] }
        }
        // Centre: the rectangle is kept, left and right exchanged, on every layer.
        #expect(try corners(Self.rig(3, mirrorAxis: 4)) == Array(repeating: [SIMD2(16, 4), SIMD2(8, 4), SIMD2(16, 12), SIMD2(8, 12)], count: 3))
        // The left edge: the rig lands left of its rectangle; outside the canvas, further still.
        #expect(try corners(Self.rig(1, mirrorAxis: 0)) == [[SIMD2(8, 4), SIMD2(0, 4), SIMD2(8, 12), SIMD2(0, 12)]])
        #expect(try corners(Self.rig(1, mirrorAxis: 8)) == [[SIMD2(24, 4), SIMD2(16, 4), SIMD2(24, 12), SIMD2(16, 12)]])
        #expect(try corners(Self.rig(1, mirrorAxis: -2)) == [[SIMD2(4, 4), SIMD2(-4, 4), SIMD2(4, 12), SIMD2(-4, 12)]])
        // A 16-pixel canvas in the 8-pixel rectangle: the axis is in canvas pixels.
        var scaled = Self.rig(1, mirrorAxis: 8)
        scaled.canvas = CanvasSize(width: 16, height: 16)
        #expect(try corners(scaled) == [[SIMD2(16, 4), SIMD2(8, 4), SIMD2(16, 12), SIMD2(8, 12)]])
        #expect(try Self.plan(scaled.sprite, table).places.map(\.uv) == [Self.uv(1, 0)])
        for (restrictions, passCount) in bothPassLayouts {
            let renderer = try await Self.renderer(restrictions, sheets)
            defer { #expect(renderer.counters.renderPasses == passCount, "\(restrictions)") }
            // About the centre, the mirrored rig is the picture of the rig flipped: flipped again, it is the rig.
            let plain = try renderer.render(Self.frame(Self.rig(3).sprite), target: Self.target)
            let mirrored = try renderer.render(Self.frame(Self.rig(3, mirrorAxis: 4).sprite), target: Self.target)
            let flipped = try TextureFixtures.image(width: 24, height: 16) { x, y in mirrored[23 - x, y] ?? .magenta }
            #expect(try matchesExactly(flipped, plain))
            #expect(mirrored != plain)
            // At the edge the rig is drawn in the eight pixels left of its rectangle.
            let edge = Self.rig(3, mirrorAxis: 0)
            #expect(try Self.passes(try renderer.render(Self.frame(edge.sprite), target: Self.target), try Self.reference(edge, sheets)))
        }
    }
}
