import Foundation
import HearthEngine

/// Synthetic containers for the texture tests (D21): generated, never stored.
public enum TextureFixtures {
    public static let green = RGBA8(0, 255, 0)
    public static let magenta = RGBA8(255, 0, 255)

    /// A page of 16-texel cells, 64x64 unless asked: the cell at (16, 16) is green and every other is magenta, so
    /// any foreign contribution to a green sample shows in red and blue (E-TEX-3). The full mip chain. Regions:
    /// `green` (aligned to 16), `unaligned` (inside the green cell at x 17, aligned to nothing) and `page`.
    public static func neighbourAtlas(
        width: Int = 64, height: Int = 64, filter: MipChain.Filter = .box
    ) throws(EngineError) -> Data {
        let base = try image(width: width, height: height) { x, y in x / 16 == 1 && y / 16 == 1 ? green : magenta }
        let levels = try MipChain.build(base, levels: TextureContainer.maximumLevelCount(width: width, height: height), filter: filter)
        let regions = [
            TextureRegion(name: "green", x: 16, y: 16, width: 16, height: 16),
            TextureRegion(name: "unaligned", x: 17, y: 17, width: 14, height: 14),
            TextureRegion(name: "page", x: 0, y: 0, width: width, height: height),
        ]
        return KTX2File(levels: levels, regions: regions).encode()
    }

    /// A sheet of eight 64x64 cells, each a shape with a transparent margin, four levels (E-TEX-4).
    public struct Sheet: Sendable {
        public static let cell = 64
        public static let cells = 8
        public static let levels = 4
        /// The trim alignment and margin: 2^(levels - 1) texels.
        public static let alignment = 8

        /// The full canvas: cells at `(64 * (i % 4), 64 * (i / 4))`, regions `cell0` to `cell7`.
        public let full: Data
        /// The same cells trimmed to their content plus the margin, aligned, packed into a smaller page.
        public let trimmed: Data
        /// `trimmed` with every trim offset written as 0: the negative control.
        public let offsetsZeroed: Data
        public let trimmedRegions: [TextureRegion]
    }

    public static func sheet() throws(EngineError) -> Sheet {
        let cell = Sheet.cell
        let full = try image(width: cell * 4, height: cell * 2) { x, y in
            sheetTexel(index: (y / cell) * 4 + x / cell, x: x % cell, y: y % cell)
        }
        let fullRegions = (0..<Sheet.cells).map { index in
            TextureRegion(name: "cell\(index)", x: cell * (index % 4), y: cell * (index / 4), width: cell, height: cell)
        }
        // Trim each cell to its shape plus the margin, aligned to the margin, and pack the trims in rows.
        let align = Sheet.alignment
        var placed = [(region: TextureRegion, source: (x: Int, y: Int))]()
        let pageWidth = 128
        var cursorX = 0
        var cursorY = 0
        var rowHeight = 0
        for index in 0..<Sheet.cells {
            let shape = sheetShape(index)
            let x0 = (shape.x0 - align) / align * align
            let y0 = (shape.y0 - align) / align * align
            let x1 = (shape.x1 + align + align - 1) / align * align
            let y1 = (shape.y1 + align + align - 1) / align * align
            let width = x1 - x0
            let height = y1 - y0
            if cursorX + width > pageWidth {
                cursorX = 0
                cursorY += rowHeight
                rowHeight = 0
            }
            let trim = TextureTrim(sourceWidth: cell, sourceHeight: cell, offsetX: x0, offsetY: y0)
            let region = TextureRegion(name: "cell\(index)", x: cursorX, y: cursorY, width: width, height: height, trim: trim)
            placed.append((region, (x0, y0)))
            cursorX += width
            rowHeight = max(rowHeight, height)
        }
        let pageHeight = (cursorY + rowHeight + align - 1) / align * align
        let packed = try image(width: pageWidth, height: pageHeight) { x, y in
            for (index, entry) in placed.enumerated() {
                let r = entry.region
                if x >= r.x, x < r.x + r.width, y >= r.y, y < r.y + r.height {
                    return sheetTexel(index: index, x: entry.source.x + x - r.x, y: entry.source.y + y - r.y)
                }
            }
            return .clear
        }
        let regions = placed.map(\.region)
        var zeroed = regions
        for index in zeroed.indices {
            zeroed[index].trim?.offsetX = 0
            zeroed[index].trim?.offsetY = 0
        }
        func file(_ base: PixelImage, _ regions: [TextureRegion]) throws(EngineError) -> Data {
            KTX2File(levels: try MipChain.build(base, levels: Sheet.levels), regions: regions).encode()
        }
        return Sheet(
            full: try file(full, fullRegions), trimmed: try file(packed, regions), offsetsZeroed: try file(packed, zeroed),
            trimmedRegions: regions)
    }

    /// The shape of cell `index` in cell texels: at least 8 texels from every cell edge.
    static func sheetShape(_ index: Int) -> (x0: Int, y0: Int, x1: Int, y1: Int) {
        let x0 = 9 + 2 * index
        let y0 = 10 + index
        return (x0, y0, x0 + 20 + index, y0 + 22)
    }

    /// Premultiplied texels of cell `index`: a varying colour and alpha inside the shape, transparent outside.
    static func sheetTexel(index: Int, x: Int, y: Int) -> RGBA8 {
        let shape = sheetShape(index)
        guard x >= shape.x0, x < shape.x1, y >= shape.y0, y < shape.y1 else { return .clear }
        let alpha = 96 + (x * 5 + y * 3 + index * 17) % 160
        func channel(_ value: Int) -> UInt8 { UInt8(value % 256 * alpha / 255) }
        return RGBA8(channel(x * 9 + index * 31), channel(y * 7 + 40), channel((x + y) * 5 + index * 11), UInt8(alpha))
    }

    // MARK: Alpha fixtures (E-ALPHA-1..3)

    /// A straight-alpha square sprite: `color` at full coverage inside a transparent margin, whose texels carry
    /// `transparent`'s colour at alpha 0 (what an exporter leaves there decides whether straight filtering shows).
    /// The default margin is odd, so the edges fall inside the texels of every mip and each level has partly
    /// covered texels.
    public static func square(
        size: Int = 64, margin: Int = 17, color: RGBA8, transparent: RGBA8 = .clear
    ) throws(EngineError) -> PixelImage {
        try image(width: size, height: size) { x, y in
            let inside = x >= margin && x < size - margin && y >= margin && y < size - margin
            return inside ? RGBA8(color.r, color.g, color.b, 255) : RGBA8(transparent.r, transparent.g, transparent.b, 0)
        }
    }

    /// Whether texel (`x`, `y`) of a 128x128 page lies inside the building silhouette: a body under a pitched
    /// roof, at least 16 texels from every page edge. The roof starts on an odd row and widens by a texel a side
    /// per row, so every mip has texels it covers by a quarter and by three quarters.
    public static func buildingCovers(x: Int, y: Int) -> Bool {
        if y >= 56 && y < 112 {
            return x >= 40 && x < 88
        }
        if y >= 25 && y < 56 {
            return abs(2 * x + 1 - 128) <= 2 * (y - 24)
        }
        return false
    }

    /// The building as a straight-alpha 128x128 image.
    public static func building(color: RGBA8, transparent: RGBA8 = .clear) throws(EngineError) -> PixelImage {
        try image(width: 128, height: 128) { x, y in
            buildingCovers(x: x, y: y)
                ? RGBA8(color.r, color.g, color.b, 255) : RGBA8(transparent.r, transparent.g, transparent.b, 0)
        }
    }

    /// `image` read as straight alpha, each texel premultiplied in linear light (`RGBA8.premultiplied()`).
    public static func premultiplied(_ straight: PixelImage) throws(EngineError) -> PixelImage {
        try image(width: straight.width, height: straight.height) { x, y in
            (straight[x, y] ?? .clear).premultiplied()
        }
    }

    /// An sRGB page from straight-alpha texels, with one region, `all`, over the whole page.
    ///
    /// The defaults are the page as it ships: premultiplied before the mips are built, mips averaged in linear
    /// light, flagged premultiplied. Each argument breaks one of those for a negative control: `premultiply`
    /// off leaves the texels (and so the mips) straight, `mips: .linear` averages the encoded bytes, and `flag`
    /// says whatever the caller wants the engine to believe.
    public static func alphaPage(
        _ straight: PixelImage, levels: Int, flag: TextureAlpha = .premultiplied, premultiply: Bool = true,
        mips: TextureColorSpace = .sRGB
    ) throws(EngineError) -> Data {
        let base = premultiply ? try premultiplied(straight) : straight
        let chain = try MipChain.build(base, levels: levels, colorSpace: mips, alpha: premultiply ? .premultiplied : .straight)
        let all = TextureRegion(name: "all", x: 0, y: 0, width: straight.width, height: straight.height)
        return KTX2File(colorSpace: .sRGB, alpha: flag, levels: chain, regions: [all]).encode()
    }

    /// An image filled pixel by pixel.
    public static func image(width: Int, height: Int, _ pixel: (Int, Int) -> RGBA8) throws(EngineError) -> PixelImage {
        var bytes = [UInt8]()
        bytes.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let c = pixel(x, y)
                bytes += [c.r, c.g, c.b, c.a]
            }
        }
        return try PixelImage(width: width, height: height, bytes: bytes)
    }

    /// A flat RGBA8 container with every level of the full chain (or `levels`) filled by `color(level)`.
    public static func flatLevels(
        width: Int, height: Int, levels: Int? = nil, colorSpace: TextureColorSpace = .sRGB,
        alpha: TextureAlpha = .premultiplied, regions: [TextureRegion] = [], _ color: (Int) -> RGBA8
    ) throws(EngineError) -> Data {
        let count = levels ?? TextureContainer.maximumLevelCount(width: width, height: height)
        var images = [PixelImage]()
        for level in 0..<count {
            let size = TextureContainer.levelSize(width: width, height: height, level: level)
            images.append(try image(width: size.width, height: size.height) { _, _ in color(level) })
        }
        return KTX2File(colorSpace: colorSpace, alpha: alpha, levels: images, regions: regions).encode()
    }
}
