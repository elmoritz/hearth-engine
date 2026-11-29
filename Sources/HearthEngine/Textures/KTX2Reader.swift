import Foundation

/// The byte format of the engine's container: a strict KTX2 subset (D6). Nothing else in the engine knows it.
///
/// Accepted: 2D, one face, no layers, no supercompression, `levelCount >= 1`, `vkFormat` R8G8B8A8_UNORM/_SRGB or
/// ASTC_4x4_UNORM/_SRGB_BLOCK. The colour-space flag is the basic DFD's transfer function and must agree with the
/// format; the premultiplied flag is the DFD's `ALPHA_PREMULTIPLIED` bit; regions are the value of the key/value
/// entry `hearth.regions` (`KTX2Layout.regionTable`).
enum KTX2Reader {
    static func read(_ data: Data) throws(EngineError) -> TextureContainer {
        let bytes = Bytes(data)
        if bytes.count >= KTX2Layout.identifier.count, !bytes.matches(KTX2Layout.identifier, at: 0) {
            throw .malformedContainer(.badIdentifier)
        }
        guard bytes.count >= KTX2Layout.levelIndexOffset else { throw .malformedContainer(.truncated) }
        guard bytes.matches(KTX2Layout.identifier, at: 0) else { throw .malformedContainer(.badIdentifier) }

        let vkFormat = bytes.u32(12)
        guard let (encoding, formatIsSRGB) = KTX2Layout.format(vkFormat) else {
            throw .malformedContainer(.unsupportedVkFormat(vkFormat))
        }
        let width = Int(bytes.u32(20))
        let height = Int(bytes.u32(24))
        guard bytes.u32(16) == 1, width >= 1, height >= 1, bytes.u32(28) == 0 else {
            throw .malformedContainer(.badDimensions)
        }
        let limit = TextureContainer.maximumPageDimension
        guard width <= limit, height <= limit else { throw .texturePageTooLarge(width: width, height: height) }
        guard bytes.u32(32) == 0 else { throw .malformedContainer(.arraysUnsupported) }
        guard bytes.u32(36) == 1 else { throw .malformedContainer(.cubeUnsupported) }
        let levelCount = Int(bytes.u32(40))
        guard bytes.u32(44) == 0 else { throw .malformedContainer(.supercompressed) }
        guard levelCount >= 1 else { throw .malformedContainer(.noLevels) }
        guard levelCount <= TextureContainer.maximumLevelCount(width: width, height: height) else {
            throw .malformedContainer(.tooManyLevels)
        }
        guard bytes.count >= KTX2Layout.levelIndexOffset + levelCount * KTX2Layout.levelEntrySize else {
            throw .malformedContainer(.truncated)
        }

        var levels = [Range<Int>]()
        for level in 0..<levelCount {
            let entry = KTX2Layout.levelIndexOffset + level * KTX2Layout.levelEntrySize
            guard let range = bytes.range(offset: bytes.u64(entry), length: bytes.u64(entry + 8)) else {
                throw .malformedContainer(.levelOutsideFile(level: level))
            }
            let size = TextureContainer.levelSize(width: width, height: height, level: level)
            let expected = TextureContainer.levelByteCount(width: size.width, height: size.height, encoding: encoding)
            guard range.count == expected else {
                throw .malformedContainer(.levelSize(level: level, expected: expected, actual: range.count))
            }
            levels.append(range.lowerBound + data.startIndex..<range.upperBound + data.startIndex)
        }

        guard let dfd = bytes.range(offset: UInt64(bytes.u32(48)), length: UInt64(bytes.u32(52))) else {
            throw .malformedContainer(.truncated)
        }
        let (colorSpace, alpha) = try descriptor(bytes, dfd)
        guard (colorSpace == .sRGB) == formatIsSRGB else { throw .malformedContainer(.colorSpaceMismatch) }

        guard let kvd = bytes.range(offset: UInt64(bytes.u32(56)), length: UInt64(bytes.u32(60))) else {
            throw .malformedContainer(.truncated)
        }
        var regions = [String: TextureRegion]()
        if let table = try entry(named: KTX2Layout.regionKey, in: bytes, kvd) {
            regions = try regionTable(bytes, table, width: width, height: height, levelCount: levelCount)
        }
        return TextureContainer(
            width: width, height: height, encoding: encoding, colorSpace: colorSpace, alpha: alpha, levels: levels,
            regions: regions, data: data)
    }

    /// The basic data format descriptor: its transfer function and premultiplied flag.
    private static func descriptor(_ bytes: Bytes, _ dfd: Range<Int>) throws(EngineError) -> (TextureColorSpace, TextureAlpha) {
        // dfdTotalSize, then the block header (vendor and type, version and size), then model, primaries,
        // transfer and flags.
        guard dfd.count >= KTX2Layout.minimumDescriptorSize, bytes.u32(dfd.lowerBound + 4) == 0 else {
            throw .malformedContainer(.missingDescriptor)
        }
        let transfer = bytes.u8(dfd.lowerBound + 14)
        let flags = bytes.u8(dfd.lowerBound + 15)
        let colorSpace: TextureColorSpace
        switch transfer {
        case KTX2Layout.transferLinear: colorSpace = .linear
        case KTX2Layout.transferSRGB: colorSpace = .sRGB
        default: throw .malformedContainer(.missingDescriptor)
        }
        let alpha: TextureAlpha = flags & KTX2Layout.flagPremultiplied != 0 ? .premultiplied : .straight
        return (colorSpace, alpha)
    }

    /// The value of the key/value entry `key`, or `nil` when the block has none.
    private static func entry(named key: String, in bytes: Bytes, _ kvd: Range<Int>) throws(EngineError) -> Range<Int>? {
        let wanted = Array(key.utf8) + [0]
        var cursor = kvd.lowerBound
        while cursor < kvd.upperBound {
            guard cursor + 4 <= kvd.upperBound else { throw .malformedContainer(.truncated) }
            let length = Int(bytes.u32(cursor))
            let start = cursor + 4
            guard length <= kvd.upperBound - start else { throw .malformedContainer(.truncated) }
            if length >= wanted.count, bytes.matches(wanted, at: start) {
                return start + wanted.count..<start + length
            }
            cursor = start + (length + 3) / 4 * 4
        }
        return nil
    }

    private static func regionTable(
        _ bytes: Bytes, _ table: Range<Int>, width: Int, height: Int, levelCount: Int
    ) throws(EngineError) -> [String: TextureRegion] {
        var reader = Cursor(bytes: bytes, at: table.lowerBound, end: table.upperBound)
        guard try reader.u32() == KTX2Layout.regionTableVersion else { throw .malformedContainer(.badRegionTable) }
        let count = try reader.u32()
        let alignment = 1 << (levelCount - 1)
        var regions = [String: TextureRegion]()
        for _ in 0..<count {
            let name = try reader.string()
            let x = try reader.int(), y = try reader.int(), w = try reader.int(), h = try reader.int()
            let trimmed = try reader.u32()
            let sw = try reader.int(), sh = try reader.int(), ox = try reader.int(), oy = try reader.int()
            guard trimmed <= 1 else { throw .malformedContainer(.badRegionTable) }
            guard w >= 1, h >= 1, x + w <= width, y + h <= height else {
                throw .malformedContainer(.regionOutsidePage(name))
            }
            var trim: TextureTrim?
            if trimmed == 1 {
                guard ox + w <= sw, oy + h <= sh else { throw .malformedContainer(.badRegionTable) }
                // The page's sides too: on a page whose sides are not multiples of the alignment the last level's
                // grid does not line up with the region (`TextureContainer.maxLevel`).
                guard [x, y, w, h, ox, oy, width, height].allSatisfy({ $0 % alignment == 0 }) else {
                    throw .malformedContainer(.trimNotAligned(name))
                }
                trim = TextureTrim(sourceWidth: sw, sourceHeight: sh, offsetX: ox, offsetY: oy)
            }
            guard regions[name] == nil else { throw .malformedContainer(.duplicateRegion(name)) }
            regions[name] = TextureRegion(name: name, x: x, y: y, width: w, height: h, trim: trim)
        }
        guard reader.offset == table.upperBound else { throw .malformedContainer(.badRegionTable) }
        return regions
    }

    /// Little-endian reads at offsets the caller has bounds-checked against `count`.
    struct Bytes {
        let data: Data
        var count: Int { data.count }

        init(_ data: Data) {
            self.data = data
        }

        func u8(_ offset: Int) -> UInt8 {
            data[data.startIndex + offset]
        }

        func u32(_ offset: Int) -> UInt32 {
            (0..<4).reduce(UInt32(0)) { $0 | UInt32(u8(offset + $1)) << (8 * $1) }
        }

        func u64(_ offset: Int) -> UInt64 {
            (0..<8).reduce(UInt64(0)) { $0 | UInt64(u8(offset + $1)) << (8 * $1) }
        }

        func matches(_ expected: [UInt8], at offset: Int) -> Bool {
            guard offset + expected.count <= count else { return false }
            return expected.indices.allSatisfy { u8(offset + $0) == expected[$0] }
        }

        /// `offset..<offset + length` when it lies inside the file, else `nil` (overflow included).
        func range(offset: UInt64, length: UInt64) -> Range<Int>? {
            let (end, overflow) = offset.addingReportingOverflow(length)
            guard !overflow, end <= UInt64(count) else { return nil }
            return Int(offset)..<Int(end)
        }
    }

    /// Sequential reads inside the region table; running past its end is `badRegionTable`.
    struct Cursor {
        let bytes: Bytes
        var offset: Int
        let end: Int

        init(bytes: Bytes, at offset: Int, end: Int) {
            self.bytes = bytes
            self.offset = offset
            self.end = end
        }

        mutating func u32() throws(EngineError) -> UInt32 {
            guard offset + 4 <= end else { throw .malformedContainer(.badRegionTable) }
            defer { offset += 4 }
            return bytes.u32(offset)
        }

        mutating func int() throws(EngineError) -> Int {
            Int(try u32())
        }

        mutating func string() throws(EngineError) -> String {
            let length = try int()
            guard length <= end - offset else { throw .malformedContainer(.badRegionTable) }
            let raw = (0..<length).map { bytes.u8(offset + $0) }
            offset += length
            guard let name = String(bytes: raw, encoding: .utf8) else { throw .malformedContainer(.badRegionTable) }
            return name
        }
    }
}

/// The numbers of the subset, shared by the reader and the harness's writer.
public enum KTX2Layout {
    public static let identifier: [UInt8] = [0xAB, 0x4B, 0x54, 0x58, 0x20, 0x32, 0x30, 0xBB, 0x0D, 0x0A, 0x1A, 0x0A]
    /// Identifier, nine header words and the four-entry index.
    public static let levelIndexOffset = 80
    public static let levelEntrySize = 24
    /// `dfdTotalSize` plus the 24-byte basic block header without samples.
    public static let minimumDescriptorSize = 28
    public static let transferLinear: UInt8 = 1
    public static let transferSRGB: UInt8 = 2
    public static let flagPremultiplied: UInt8 = 1
    public static let regionKey = "hearth.regions"
    public static let regionTableVersion: UInt32 = 1

    public static let vkR8G8B8A8Unorm: UInt32 = 37
    public static let vkR8G8B8A8SRGB: UInt32 = 43
    public static let vkASTC4x4Unorm: UInt32 = 157
    public static let vkASTC4x4SRGB: UInt32 = 158

    public static func vkFormat(_ encoding: TextureEncoding, _ colorSpace: TextureColorSpace) -> UInt32 {
        switch (encoding, colorSpace) {
        case (.rgba8, .linear): vkR8G8B8A8Unorm
        case (.rgba8, .sRGB): vkR8G8B8A8SRGB
        case (.astc4x4, .linear): vkASTC4x4Unorm
        case (.astc4x4, .sRGB): vkASTC4x4SRGB
        }
    }

    static func format(_ vkFormat: UInt32) -> (TextureEncoding, Bool)? {
        switch vkFormat {
        case vkR8G8B8A8Unorm: (.rgba8, false)
        case vkR8G8B8A8SRGB: (.rgba8, true)
        case vkASTC4x4Unorm: (.astc4x4, false)
        case vkASTC4x4SRGB: (.astc4x4, true)
        default: nil
        }
    }
}
