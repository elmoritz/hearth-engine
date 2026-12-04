import HearthEngine

/// Why `PNGDecoder` refused a file: it is not, byte for byte, something `PNGEncoder` writes. `ForeignPNG`, which
/// reads an 8-bit RGBA file of any writer, refuses with the same faults where they apply to it: for it
/// `chunkLayout` is a critical chunk other than one IHDR first, IDAT and an empty IEND last, `zlibHeader` a
/// stream that is not deflate, and `deflate` data that does not inflate; a filter type is refused from 5 up.
public enum PNGFault: Error, Sendable, Equatable {
    /// Shorter than the eight signature bytes, or other bytes there.
    case signature
    /// The file ends inside a chunk, or a chunk's length runs past the end.
    case truncated
    /// A chunk whose CRC-32 is not that of its type and payload.
    case checksum(chunk: String)
    /// Chunks other than one IHDR of 13 bytes, one IDAT and an empty IEND, in that order. The types found.
    case chunkLayout([String])
    /// Not 8 bits per channel, RGBA, deflate, adaptive filtering, no interlace. The header's five bytes.
    case format([UInt8])
    /// A side outside `1...PixelImage.maximumDimension`.
    case size(width: Int, height: Int)
    /// The data does not start with the zlib header the encoder writes (`78 01`): compressed by something else.
    case zlibHeader
    /// A deflate block that is not stored: the data is compressed.
    case compressedBlock
    /// The stored blocks do not add up: one runs past the data, its length and the complement disagree, no
    /// block is the last, or the Adler-32 is not the four bytes after the last.
    case deflate
    /// The Adler-32 is not that of the bytes the blocks hold.
    case adler
    /// The blocks do not hold `height` rows of a filter byte and `width` pixels.
    case scanlines
    /// A row with a filter type other than none.
    case filter(row: Int)
    /// A well-formed stored-deflate file, laid out as the encoder never does (another split into blocks).
    case notCanonical
}

/// The reader of what `PNGEncoder` writes, and of nothing else: 8-bit RGBA in stored deflate blocks, split as
/// the encoder splits them.
///
/// `decode` returns an image exactly when the bytes are `PNGEncoder.encode` of that image; anything else is a
/// `PNGFault`, never a guess. It inflates nothing: a PNG from another writer is refused, and so no file reaches
/// `ReferenceView.write` that it would not accept. The pixels come back as stored. A stored reference holds the
/// premultiplied readback and reads back as it; a file written for a person (`unpremultiplied()`) reads back as
/// that view, which is not the image it was made from.
public enum PNGDecoder {
    public static func decode(_ png: [UInt8]) throws(PNGFault) -> PixelImage {
        let parts = try chunks(png)
        guard parts.map(\.type) == ["IHDR", "IDAT", "IEND"], parts[0].payload.count == 13, parts[2].payload.isEmpty else {
            throw .chunkLayout(parts.map(\.type))
        }
        let header = parts[0].payload
        let format = Array(header[8...])
        guard format == [8, 6, 0, 0, 0] else { throw .format(format) }
        // Refused before any arithmetic: a header can name 2^32 - 1 pixels a side.
        let width = Int(word(header, at: 0))
        let height = Int(word(header, at: 4))
        let sides = 1...PixelImage.maximumDimension
        guard sides.contains(width), sides.contains(height) else { throw .size(width: width, height: height) }

        let raw = try storedBytes(parts[1].payload)
        let rowLength = width * 4 + 1
        guard raw.count == height * rowLength else { throw .scanlines }
        var bytes = [UInt8]()
        bytes.reserveCapacity(raw.count - height)
        for row in 0..<height {
            let start = row * rowLength
            guard raw[start] == 0 else { throw .filter(row: row) }
            bytes += raw[(start + 1)..<(start + rowLength)]
        }
        let image: PixelImage
        do {
            image = try PixelImage(width: width, height: height, bytes: bytes)
        } catch {
            throw .size(width: width, height: height)  // cov:allow - the sides and the byte count were checked above
        }
        // The file is this image's encoding, or it is not read: no second layout of the same pixels passes.
        guard PNGEncoder.encode(image) == png else { throw .notCanonical }
        return image
    }

    /// The chunks of a file, each with its CRC checked.
    static func chunks(_ png: [UInt8]) throws(PNGFault) -> [(type: String, payload: [UInt8])] {
        guard png.count >= 8, Array(png[0..<8]) == PNGEncoder.signature else { throw .signature }
        var out = [(type: String, payload: [UInt8])]()
        var offset = 8
        while offset < png.count {
            // Length, type and CRC are twelve bytes around the payload.
            guard offset + 12 <= png.count else { throw .truncated }
            let length = Int(word(png, at: offset))
            guard offset + 12 + length <= png.count else { throw .truncated }
            let body = Array(png[(offset + 4)..<(offset + 8 + length)])
            let type = String(decoding: body[0..<4], as: UTF8.self)
            guard word(png, at: offset + 8 + length) == PNGEncoder.crc32(body) else { throw .checksum(chunk: type) }
            out.append((type, Array(body[4...])))
            offset += 12 + length
        }
        return out
    }

    /// The bytes a zlib stream of stored deflate blocks holds, with its Adler-32 checked.
    static func storedBytes(_ data: [UInt8]) throws(PNGFault) -> [UInt8] {
        guard data.count >= 2, data[0] == 0x78, data[1] == 0x01 else { throw .zlibHeader }
        var raw = [UInt8]()
        var offset = 2
        var last = false
        while !last {
            // A stored block: the header byte, the length and its complement, then the bytes.
            guard offset + 5 <= data.count else { throw .deflate }
            guard data[offset] <= 1 else { throw .compressedBlock }
            last = data[offset] == 1
            let length = Int(data[offset + 1]) | Int(data[offset + 2]) << 8
            let inverse = Int(data[offset + 3]) | Int(data[offset + 4]) << 8
            guard length ^ inverse == 0xFFFF, offset + 5 + length <= data.count else { throw .deflate }
            raw += data[(offset + 5)..<(offset + 5 + length)]
            offset += 5 + length
        }
        guard offset + 4 == data.count else { throw .deflate }
        guard word(data, at: offset) == PNGEncoder.adler32(raw) else { throw .adler }
        return raw
    }

    /// Four bytes, big-endian. The caller has checked that they are there.
    static func word(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16 | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
    }
}
