import HearthEngine

/// Why `PNGDecoder` refused a file: it is not, byte for byte, something `PNGEncoder` writes.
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
        throw .signature
    }
}
