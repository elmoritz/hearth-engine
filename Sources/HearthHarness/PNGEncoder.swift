import HearthEngine

/// The harness's PNG writer: 8-bit RGBA, stored (uncompressed) deflate blocks. `PNGDecoder` reads what it writes.
///
/// Deterministic by construction and free of any image framework, so files are byte-stable across OS versions.
///
/// The pixels are written exactly as given, and the caller decides what they are. It has two uses:
///
/// - **A stored reference** (`ReferenceStore.record`, the only writer of one): the readback as it is, premultiplied.
///   That file is what is compared, hashed and approved (HE-66), and it is never un-premultiplied: straight alpha
///   cannot hold a colour under alpha 0 or light beyond its alpha, so the image would not read back.
/// - **Evidence a person opens** (`GoldenCheck`'s `<stem>.actual.png` and `<stem>.expected.png`): PNG is straight
///   alpha, so a readback goes through `PixelImage.unpremultiplied()` first. A composite
///   (`<stem>.over-RRGGBB.png`) and a difference map are opaque and written as they are.
///
/// The two kinds are the same format and nothing in a file tells them apart; the name does, and `ReferenceStore`
/// refuses the evidence names.
public enum PNGEncoder {
    static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    /// The largest payload of one stored deflate block.
    static let storedBlockLimit = 65535

    public static func encode(_ image: PixelImage) -> [UInt8] {
        var header = bigEndian(UInt32(image.width)) + bigEndian(UInt32(image.height))
        header += [8, 6, 0, 0, 0]  // 8 bits per channel, RGBA, deflate, adaptive filtering, no interlace

        var raw = [UInt8]()
        raw.reserveCapacity(image.height * (image.width * 4 + 1))
        for row in 0..<image.height {
            raw.append(0)  // filter type: none
            raw += image.bytes[(row * image.width * 4)..<((row + 1) * image.width * 4)]
        }

        var data: [UInt8] = [0x78, 0x01]  // zlib header: deflate, 32 K window, no preset dictionary
        var offset = 0
        while offset < raw.count {
            let count = min(storedBlockLimit, raw.count - offset)
            let last: UInt8 = offset + count == raw.count ? 1 : 0
            data.append(last)
            data += [UInt8(count & 0xff), UInt8(count >> 8), UInt8(~count & 0xff), UInt8((~count >> 8) & 0xff)]
            data += raw[offset..<(offset + count)]
            offset += count
        }
        data += bigEndian(adler32(raw))

        return signature + chunk("IHDR", header) + chunk("IDAT", data) + chunk("IEND", [])
    }

    static func chunk(_ type: String, _ payload: [UInt8]) -> [UInt8] {
        let body = Array(type.utf8) + payload
        return bigEndian(UInt32(payload.count)) + body + bigEndian(crc32(body))
    }

    static func bigEndian(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8((value >> 16) & 0xff), UInt8((value >> 8) & 0xff), UInt8(value & 0xff)]
    }

    /// The CRC of each byte value: eight steps of the reflected polynomial 0xEDB88320.
    static let crcTable: [UInt32] = (0..<256).map { value in
        var crc = UInt32(value)
        for _ in 0..<8 {
            crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
        }
        return crc
    }

    /// Both checksums go over every byte of an image, and the gate's tests run unoptimised: a table and a loop
    /// over raw buffers, where a megapixel sheet took seconds bit by bit (HE-49).
    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        let count = bytes.count
        let source = UnsafeMutablePointer<UInt8>.allocate(capacity: count)
        let table = UnsafeMutablePointer<UInt32>.allocate(capacity: 256)
        defer {
            source.deallocate()
            table.deallocate()
        }
        source.initialize(from: bytes, count: count)
        table.initialize(from: crcTable, count: 256)
        var index = 0
        while index < count {
            crc = table[Int((crc ^ UInt32(source[index])) & 0xff)] ^ (crc >> 8)
            index += 1
        }
        return crc ^ 0xFFFF_FFFF
    }

    static func adler32(_ bytes: [UInt8]) -> UInt32 {
        var a: UInt32 = 1
        var b: UInt32 = 0
        let count = bytes.count
        let source = UnsafeMutablePointer<UInt8>.allocate(capacity: count)
        defer { source.deallocate() }
        source.initialize(from: bytes, count: count)
        var index = 0
        while index < count {
            a = (a + UInt32(source[index])) % 65521
            b = (b + a) % 65521
            index += 1
        }
        return (b << 16) | a
    }
}
