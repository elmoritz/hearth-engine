import Foundation
import HearthEngine

/// Writes the engine's container (the KTX2 subset of D6) for synthetic fixtures (D21). Every field is a plain
/// value, so a test can break exactly one of them and expect exactly one fault.
public struct KTX2File: Sendable {
    public var identifier = KTX2Layout.identifier
    public var vkFormat: UInt32
    public var typeSize: UInt32 = 1
    public var width: UInt32
    public var height: UInt32
    public var depth: UInt32 = 0
    public var layerCount: UInt32 = 0
    public var faceCount: UInt32 = 1
    /// `nil` writes the number of `levels`.
    public var levelCount: UInt32?
    public var supercompression: UInt32 = 0
    /// Level 0 first.
    public var levels: [[UInt8]]
    public var transfer: UInt8
    public var flags: UInt8
    public var descriptorVendorAndType: UInt32 = 0
    /// `false` writes an empty descriptor.
    public var writesDescriptor = true
    public var regions: [TextureRegion]
    /// Replaces the encoded region table when set.
    public var regionTable: [UInt8]?
    /// Key/value entries written before the region table.
    public var otherEntries: [(key: String, value: [UInt8])] = []
    /// Moves the index's descriptor and key/value offsets by this many bytes (a contradicting index).
    public var indexShift: UInt32 = 0
    /// Replaces a level's index entry `(offset, length)` when set.
    public var levelIndexOverride: [Int: (UInt64, UInt64)] = [:]

    public init(
        encoding: TextureEncoding, colorSpace: TextureColorSpace, alpha: TextureAlpha, width: Int, height: Int,
        levels: [[UInt8]], regions: [TextureRegion] = []
    ) {
        vkFormat = KTX2Layout.vkFormat(encoding, colorSpace)
        self.width = UInt32(width)
        self.height = UInt32(height)
        self.levels = levels
        transfer = colorSpace == .sRGB ? KTX2Layout.transferSRGB : KTX2Layout.transferLinear
        flags = alpha == .premultiplied ? KTX2Layout.flagPremultiplied : 0
        self.regions = regions
    }

    /// RGBA8 levels from images, level 0 first. sRGB unless asked: the form a colour page ships in (D1).
    public init(
        colorSpace: TextureColorSpace = .sRGB, alpha: TextureAlpha = .premultiplied, levels: [PixelImage],
        regions: [TextureRegion] = []
    ) {
        self.init(
            encoding: .rgba8, colorSpace: colorSpace, alpha: alpha, width: levels[0].width, height: levels[0].height,
            levels: levels.map(\.bytes), regions: regions)
    }

    public func encode() -> Data {
        let count = levels.count
        let indexEnd = KTX2Layout.levelIndexOffset + KTX2Layout.levelEntrySize * count
        var descriptor = [UInt8]()
        if writesDescriptor {
            let astc = vkFormat == KTX2Layout.vkASTC4x4Unorm || vkFormat == KTX2Layout.vkASTC4x4SRGB
            descriptor += le32(44)
            descriptor += le32(descriptorVendorAndType)
            descriptor += le32(2 | 40 << 16)
            descriptor += [astc ? 162 : 1, 1, transfer, flags]
            descriptor += astc ? [3, 3, 0, 0] : [0, 0, 0, 0]
            descriptor += [astc ? 16 : 4, 0, 0, 0, 0, 0, 0, 0]
            descriptor += [UInt8](repeating: 0, count: 16)
        }
        var keyValues = [UInt8]()
        let table = regionTable ?? KTX2File.encodeRegions(regions)
        var entries = otherEntries
        if regionTable != nil || !regions.isEmpty {
            entries.append((KTX2Layout.regionKey, table))
        }
        for entry in entries {
            let body = Array(entry.key.utf8) + [0] + entry.value
            keyValues += le32(UInt32(body.count)) + body
            keyValues += [UInt8](repeating: 0, count: (4 - body.count % 4) % 4)
        }
        let dfdOffset = indexEnd
        let kvdOffset = dfdOffset + descriptor.count
        var levelStart = kvdOffset + keyValues.count
        levelStart += (16 - levelStart % 16) % 16
        var levelOffsets = [Int]()
        var cursor = levelStart
        for level in levels {
            levelOffsets.append(cursor)
            cursor += level.count
        }

        var out = identifier
        out += le32(vkFormat) + le32(typeSize) + le32(width) + le32(height) + le32(depth)
        out += le32(layerCount) + le32(faceCount) + le32(levelCount ?? UInt32(count)) + le32(supercompression)
        out += le32(UInt32(dfdOffset) + indexShift) + le32(UInt32(descriptor.count))
        out += le32(UInt32(kvdOffset) + indexShift) + le32(UInt32(keyValues.count))
        out += le64(0) + le64(0)
        for (index, level) in levels.enumerated() {
            let (offset, length) = levelIndexOverride[index] ?? (UInt64(levelOffsets[index]), UInt64(level.count))
            out += le64(offset) + le64(length) + le64(length)
        }
        out += descriptor + keyValues
        out += [UInt8](repeating: 0, count: levelStart - out.count)
        for level in levels {
            out += level
        }
        return Data(out)
    }

    /// The `hearth.regions` value: version, count, then per region its name and nine words.
    public static func encodeRegions(_ regions: [TextureRegion]) -> [UInt8] {
        var out = le32(KTX2Layout.regionTableVersion) + le32(UInt32(regions.count))
        for region in regions {
            let name = Array(region.name.utf8)
            out += le32(UInt32(name.count)) + name
            out += [region.x, region.y, region.width, region.height].flatMap { le32(UInt32($0)) }
            let trim = region.trim
            out += le32(trim == nil ? 0 : 1)
            out += [trim?.sourceWidth ?? 0, trim?.sourceHeight ?? 0, trim?.offsetX ?? 0, trim?.offsetY ?? 0]
                .flatMap { le32(UInt32($0)) }
        }
        return out
    }
}

func le32(_ value: UInt32) -> [UInt8] {
    (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
}

func le64(_ value: UInt64) -> [UInt8] {
    (0..<8).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
}

/// ASTC blocks the harness can write without an encoder.
public enum ASTCBlock {
    /// A 4x4 LDR void-extent block: every texel is `color` (each channel stored as 16 bits, `c * 257`).
    public static func constant(_ color: RGBA8) -> [UInt8] {
        let head: [UInt8] = [0xFC, 0xFD, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]
        return head + [color.r, color.g, color.b, color.a].flatMap { channel -> [UInt8] in
            let wide = UInt16(channel) * 257
            return [UInt8(wide & 0xFF), UInt8(wide >> 8)]
        }
    }

    /// One level of `width` x `height` texels in blocks, each block's colour chosen by its block position.
    public static func level(width: Int, height: Int, _ color: (Int, Int) -> RGBA8) -> [UInt8] {
        var out = [UInt8]()
        for by in 0..<(height + 3) / 4 {
            for bx in 0..<(width + 3) / 4 {
                out += constant(color(bx, by))
            }
        }
        return out
    }
}

/// Offline mips for fixtures, on premultiplied RGBA8 (image-quality 1.2 builds them per region; aligned regions
/// make a whole-page box filter exactly that). Colour is averaged in linear light: for an sRGB page the texels
/// are decoded, averaged and encoded again; for a linear page the bytes are linear light already. Alpha is
/// coverage and is averaged as it is. Averaging the encoded bytes of an sRGB page darkens every edge (E-ALPHA-3).
/// A premultiplied texel of a mip is never brighter than its quantised coverage allows (`cap`, HE-61): none
/// carries light at coverage 0. Level 0 is the caller's and is not rewritten.
public enum MipChain {
    public enum Filter: Sendable {
        /// The 2x2 average of the level above: stays inside any region aligned to the level.
        case box
        /// A separable [1 3 3 1] filter over the whole page: reaches one texel past every 2x2 block, so it
        /// bleeds across region borders (the negative control of E-TEX-3).
        case wide
    }

    /// `levels` levels, level 0 being `base`; each level is built from the one above it.
    /// `colorSpace` is the page's: the space its texels are stored in. `alpha` says what the texels are: a
    /// premultiplied page's mips are held to `cap`, a straight page's are averaged and left.
    public static func build(
        _ base: PixelImage, levels: Int, filter: Filter = .box, colorSpace: TextureColorSpace = .sRGB,
        alpha: TextureAlpha = .premultiplied
    ) throws(EngineError) -> [PixelImage] {
        var chain = [base]
        while chain.count < levels, let last = chain.last {
            chain.append(try next(last, filter, colorSpace, alpha))
        }
        return chain
    }

    /// The brightest a colour channel of a premultiplied texel can be at `coverage`: what white has there. On an
    /// sRGB page that is `RGBA8.premultiplied()`'s own rounding of it, so every texel that function writes is
    /// within it; on a linear page the bytes are linear light and it is the coverage itself.
    public static func cap(coverage: UInt8, colorSpace: TextureColorSpace) -> UInt8 {
        colorSpace == .sRGB ? SRGB.byte(fromLinear: Float(coverage) / 255) : coverage
    }

    private static func next(
        _ image: PixelImage, _ filter: Filter, _ colorSpace: TextureColorSpace, _ alpha: TextureAlpha
    ) throws(EngineError) -> PixelImage {
        let width = max(1, image.width / 2)
        let height = max(1, image.height / 2)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let taps: [(Int, Int)] = filter == .box ? [(0, 1), (1, 1)] : [(-1, 1), (0, 3), (1, 3), (2, 1)]
        let weight = taps.reduce(0) { $0 + $1.1 }
        for y in 0..<height {
            for x in 0..<width {
                for channel in 0..<4 {
                    let decodes = colorSpace == .sRGB && channel < 3
                    var sum = 0
                    var light: Float = 0
                    for (dy, wy) in taps {
                        for (dx, wx) in taps {
                            let sx = min(max(2 * x + dx, 0), image.width - 1)
                            let sy = min(max(2 * y + dy, 0), image.height - 1)
                            let byte = image.bytes[(sy * image.width + sx) * 4 + channel]
                            sum += Int(byte) * wx * wy
                            light += SRGB.linear(fromByte: byte) * Float(wx * wy)
                        }
                    }
                    let total = weight * weight
                    bytes[(y * width + x) * 4 + channel] =
                        decodes ? SRGB.byte(fromLinear: light / Float(total)) : UInt8((sum + total / 2) / total)
                }
                // Colour and coverage were rounded each on its own, so light can outlive the coverage that
                // carried it (white at 1/255 beside three clear texels is byte 3 at coverage 0, which the
                // premultiplied blend adds as light). Coverage is quantised first and colour held to it.
                if alpha == .premultiplied {
                    let texel = (y * width + x) * 4
                    let limit = cap(coverage: bytes[texel + 3], colorSpace: colorSpace)
                    for channel in 0..<3 {
                        bytes[texel + channel] = min(bytes[texel + channel], limit)
                    }
                }
            }
        }
        return try PixelImage(width: width, height: height, bytes: bytes)
    }
}
