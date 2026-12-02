import Foundation

/// How a page's texels are stored.
public enum TextureEncoding: Sendable, Hashable, CaseIterable {
    /// Four bytes per texel.
    case rgba8
    /// ASTC LDR with 4x4 blocks, 16 bytes per block.
    case astc4x4
}

/// The colour-space flag of a container (the DFD's transfer function).
public enum TextureColorSpace: Sendable, Hashable, CaseIterable {
    /// Texels are sRGB-encoded: the page is created with an `_srgb` format and decoded on sampling.
    case sRGB
    /// Texels are sampled as stored.
    case linear
}

/// The alpha flag of a container (the DFD's `ALPHA_PREMULTIPLIED` bit).
public enum TextureAlpha: Sendable, Hashable, CaseIterable {
    case premultiplied
    case straight
}

/// Where a trimmed cell sat on its full canvas: the canvas size and the offset of the stored rectangle in it.
public struct TextureTrim: Sendable, Hashable {
    public var sourceWidth: Int
    public var sourceHeight: Int
    public var offsetX: Int
    public var offsetY: Int

    public init(sourceWidth: Int, sourceHeight: Int, offsetX: Int, offsetY: Int) {
        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
        self.offsetX = offsetX
        self.offsetY = offsetY
    }
}

/// A named rectangle of a page, in level-0 texels (origin top-left), with an optional trim.
public struct TextureRegion: Sendable, Hashable {
    public var name: String
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int
    public var trim: TextureTrim?

    public init(name: String, x: Int, y: Int, width: Int, height: Int, trim: TextureTrim? = nil) {
        self.name = name
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.trim = trim
    }
}

/// Why a container was refused. Carried by `EngineError.malformedContainer`.
public enum ContainerFault: Sendable, Hashable {
    /// The file ends inside the header, the index, the descriptor or the key/value block.
    case truncated
    /// The first twelve bytes are not the KTX2 identifier.
    case badIdentifier
    /// A `vkFormat` outside the subset (RGBA8 and ASTC 4x4, each UNORM or SRGB).
    case unsupportedVkFormat(UInt32)
    /// Width or height 0, a depth, or a type size other than 1.
    case badDimensions
    /// `layerCount` is not 0: array textures are not read.
    case arraysUnsupported
    /// `faceCount` is not 1: cube maps are not read.
    case cubeUnsupported
    /// A supercompression scheme other than none.
    case supercompressed
    /// `levelCount` 0, which in KTX2 asks the loader to generate mips (E-TEX-2: never).
    case noLevels
    /// More levels than the size has.
    case tooManyLevels
    /// A level's bytes lie outside the file.
    case levelOutsideFile(level: Int)
    /// A level's byte count contradicts the size and format.
    case levelSize(level: Int, expected: Int, actual: Int)
    /// No basic data format descriptor, or one that names no transfer function the engine reads.
    case missingDescriptor
    /// The transfer function contradicts the `vkFormat` (an `_SRGB` format must be sRGB, and the reverse).
    case colorSpaceMismatch
    /// The region table cannot be read, or a trim does not fit its canvas.
    case badRegionTable
    /// A region outside the page, or with no area.
    case regionOutsidePage(String)
    /// Two regions with one name.
    case duplicateRegion(String)
    /// A trimmed region whose rectangle or offset is not a multiple of 2^(levelCount - 1) (E-TEX-4).
    case trimNotAligned(String)
}

/// A parsed, validated texture container: the strict KTX2 subset of D6.
///
/// Parsing never touches texel bytes: each level is a byte range into `data`. Level 0 comes first.
public struct TextureContainer: Sendable, Hashable {
    /// The largest page side, so every page also loads in the iOS Simulator (D18, E-TEX-9).
    public static let maximumPageDimension = 8192

    public let width: Int
    public let height: Int
    public let encoding: TextureEncoding
    public let colorSpace: TextureColorSpace
    public let alpha: TextureAlpha
    /// Byte ranges of the levels in `data`, level 0 first.
    public let levels: [Range<Int>]
    public let regions: [String: TextureRegion]
    public let data: Data

    public var levelCount: Int { levels.count }

    /// Parses `data`. Throws `malformedContainer` with the fault, or `texturePageTooLarge` for a side over 8192.
    public init(data: Data) throws(EngineError) {
        let parsed = try KTX2Reader.read(data)
        self = parsed
    }

    init(
        width: Int, height: Int, encoding: TextureEncoding, colorSpace: TextureColorSpace, alpha: TextureAlpha,
        levels: [Range<Int>], regions: [String: TextureRegion], data: Data
    ) {
        self.width = width
        self.height = height
        self.encoding = encoding
        self.colorSpace = colorSpace
        self.alpha = alpha
        self.levels = levels
        self.regions = regions
        self.data = data
    }

    /// A one-level, sRGB, premultiplied RGBA8 container holding `image` verbatim: the offscreen path's
    /// `setTexture(_:image:)` goes through the same page creation and staging upload as a file. sRGB, so an
    /// image drawn texel for pixel reads back as the image it was.
    init(image: PixelImage) throws(EngineError) {
        let limit = TextureContainer.maximumPageDimension
        guard image.width <= limit, image.height <= limit else {
            throw .texturePageTooLarge(width: image.width, height: image.height)
        }
        self.init(
            width: image.width, height: image.height, encoding: .rgba8, colorSpace: .sRGB, alpha: .premultiplied,
            levels: [0..<image.bytes.count], regions: [:], data: Data(image.bytes))
    }

    /// The size of level `level`: each side halved and floored, never below 1.
    public static func levelSize(width: Int, height: Int, level: Int) -> (width: Int, height: Int) {
        (max(1, width >> level), max(1, height >> level))
    }

    /// The bytes of one level of `encoding` at the given size.
    public static func levelByteCount(width: Int, height: Int, encoding: TextureEncoding) -> Int {
        switch encoding {
        case .rgba8: width * height * 4
        case .astc4x4: ((width + 3) / 4) * ((height + 3) / 4) * 16
        }
    }

    /// Bytes per row of one level as staged for the blit: texel rows for RGBA8, block rows for ASTC.
    static func levelBytesPerRow(width: Int, encoding: TextureEncoding) -> Int {
        switch encoding {
        case .rgba8: width * 4
        case .astc4x4: ((width + 3) / 4) * 16
        }
    }

    /// The most levels a page of this size has.
    public static func maximumLevelCount(width: Int, height: Int) -> Int {
        var count = 1
        var side = max(width, height)
        while side > 1 {
            side >>= 1
            count += 1
        }
        return count
    }

    /// The deepest level at which `region` lies on that level's texel grid, capped at the last level. A region
    /// covering the whole page may use every level.
    ///
    /// Levels floor, so a level-L texel is 2^L level-0 texels only while both page sides are multiples of 2^L: the
    /// page's own alignment caps the region's as well as the region's own (x, y, width, height).
    static func maxLevel(of region: TextureRegion, width: Int, height: Int, levelCount: Int) -> Int {
        let last = levelCount - 1
        if region.x == 0, region.y == 0, region.width == width, region.height == height {
            return last
        }
        let bits = region.x | region.y | region.width | region.height | width | height
        return min(last, bits.trailingZeroBitCount)
    }
}
