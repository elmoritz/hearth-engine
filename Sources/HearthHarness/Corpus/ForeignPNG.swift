import Foundation
import HearthEngine

/// The reader of an 8-bit RGBA PNG from any writer: compressed, filtered, its data in any number of chunks.
///
/// It exists for one thing, the conversion of a pinned art export into containers (`OracleTier`, D21 amendment):
/// the files a render tool writes are compressed, and `PNGDecoder` reads what `PNGEncoder` writes and nothing
/// else, on purpose (E-GOLD-8). A stored reference is never read through this.
///
/// The pixels come back as the file holds them. PNG is straight alpha, so they are straight alpha: nothing is
/// multiplied, and a colour under alpha 0 stays. No image framework is involved, which would hand back
/// premultiplied or colour-managed bytes; inflate is Foundation's. Every refusal is a `PNGFault`: another colour
/// type or bit depth, an interlaced file, a critical chunk this does not know, data that does not inflate to
/// `height` rows.
public enum ForeignPNG {
    public static func decode(_ png: [UInt8]) throws(PNGFault) -> PixelImage {
        let parts = try PNGDecoder.chunks(png)
        // A chunk whose type starts with a lowercase letter is ancillary and may be skipped; the others must be
        // one header, the data and the end.
        let critical = parts.filter { ($0.type.utf8.first ?? 0) & 0x20 == 0 }
        guard let first = parts.first, let last = parts.last, first.type == "IHDR", first.payload.count == 13,
            last.type == "IEND", last.payload.isEmpty, critical.count >= 3,
            critical.dropFirst().dropLast().allSatisfy({ $0.type == "IDAT" })
        else {
            throw .chunkLayout(parts.map(\.type))
        }
        let header = first.payload
        let format = Array(header[8...])
        guard format == [8, 6, 0, 0, 0] else { throw .format(format) }
        let width = Int(PNGDecoder.word(header, at: 0))
        let height = Int(PNGDecoder.word(header, at: 4))
        let sides = 1...PixelImage.maximumDimension
        guard sides.contains(width), sides.contains(height) else { throw .size(width: width, height: height) }

        let raw = try inflated(critical.dropFirst().dropLast().flatMap(\.payload))
        let stride = width * 4
        guard raw.count == height * (stride + 1) else { throw .scanlines }
        var bytes = [UInt8](repeating: 0, count: height * stride)
        for row in 0..<height {
            let filter = raw[row * (stride + 1)]
            guard filter <= 4 else { throw .filter(row: row) }
            let source = row * (stride + 1) + 1
            let out = row * stride
            for index in 0..<stride {
                // The neighbours are the bytes already restored; outside the image they are zero.
                let left = index >= 4 ? Int(bytes[out + index - 4]) : 0
                let above = row > 0 ? Int(bytes[out + index - stride]) : 0
                let corner = index >= 4 && row > 0 ? Int(bytes[out + index - stride - 4]) : 0
                let predicted =
                    switch filter {
                    case 0: 0
                    case 1: left
                    case 2: above
                    case 3: (left + above) / 2
                    default: paeth(left, above, corner)
                    }
                bytes[out + index] = UInt8(truncatingIfNeeded: Int(raw[source + index]) + predicted)
            }
        }
        do {
            return try PixelImage(width: width, height: height, bytes: bytes)
        } catch {
            throw .size(width: width, height: height)  // cov:allow - the sides and the byte count were checked above
        }
    }

    /// The bytes a zlib stream holds, with its Adler-32 checked: two header bytes, deflate, four bytes of checksum.
    static func inflated(_ data: [UInt8]) throws(PNGFault) -> [UInt8] {
        // Deflate, the header's check bits right, no preset dictionary.
        guard data.count >= 6, data[0] & 0x0F == 8, (Int(data[0]) << 8 | Int(data[1])) % 31 == 0, data[1] & 0x20 == 0 else {
            throw .zlibHeader
        }
        let body = Data(data[2..<(data.count - 4)])
        guard let out = try? (body as NSData).decompressed(using: .zlib) else { throw .deflate }
        let raw = [UInt8](out as Data)
        guard PNGDecoder.word(data, at: data.count - 4) == PNGEncoder.adler32(raw) else { throw .adler }
        return raw
    }

    /// The Paeth predictor: of left, above and upper left, the one nearest to `left + above - corner`, ties in
    /// that order.
    static func paeth(_ left: Int, _ above: Int, _ corner: Int) -> Int {
        let estimate = left + above - corner
        let (toLeft, toAbove, toCorner) = (abs(estimate - left), abs(estimate - above), abs(estimate - corner))
        if toLeft <= toAbove && toLeft <= toCorner {
            return left
        }
        return toAbove <= toCorner ? above : corner
    }
}
