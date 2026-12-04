import Foundation

@testable import HearthEngine
@testable import HearthHarness

/// A PNG as another writer makes one, for the tests of `ForeignPNG` and of the conversion built on it: compressed
/// deflate, a filter type per row, the data split over chunks, ancillary chunks around it. Every part can be
/// given as it is, so a test can write exactly one fault.
enum CompressedPNG {
    /// `image` with row `r` filtered by `filters[r % filters.count]`, the data in chunks of at most `split` bytes.
    static func encode(_ image: PixelImage, filters: [UInt8] = [0], split: Int = .max, ancillary: Bool = false) throws -> [UInt8] {
        let data = try zlib(scanlines(image, filters: filters))
        var chunks: [(String, [UInt8])] = [("IHDR", header(width: image.width, height: image.height))]
        if ancillary {
            chunks += [("pHYs", [0, 0, 11, 19, 0, 0, 11, 19, 1]), ("tEXt", Array("Software\0a renderer".utf8))]
        }
        var offset = 0
        while offset < data.count {
            let count = min(split, data.count - offset)
            chunks.append(("IDAT", Array(data[offset..<(offset + count)])))
            offset += count
        }
        if ancillary {
            chunks.append(("tIME", [7, 234, 12, 4, 0, 0, 0]))
        }
        return file(chunks + [("IEND", [])])
    }

    /// A file of these chunks, each with its length and CRC.
    static func file(_ chunks: [(String, [UInt8])]) -> [UInt8] {
        PNGEncoder.signature + chunks.flatMap { PNGEncoder.chunk($0.0, $0.1) }
    }

    /// The thirteen bytes of a header; `format` is depth, colour type, compression, filter method, interlace.
    static func header(width: Int, height: Int, format: [UInt8] = [8, 6, 0, 0, 0]) -> [UInt8] {
        PNGEncoder.bigEndian(UInt32(width)) + PNGEncoder.bigEndian(UInt32(height)) + format
    }

    /// The rows of `image`, each behind its filter byte and filtered by it. A type above 4 is written with the
    /// row as it is.
    static func scanlines(_ image: PixelImage, filters: [UInt8]) -> [UInt8] {
        let stride = image.width * 4
        var out = [UInt8]()
        for row in 0..<image.height {
            let filter = filters[row % filters.count]
            out.append(filter)
            for index in 0..<stride {
                let at = row * stride + index
                let left = index >= 4 ? Int(image.bytes[at - 4]) : 0
                let above = row > 0 ? Int(image.bytes[at - stride]) : 0
                let corner = index >= 4 && row > 0 ? Int(image.bytes[at - stride - 4]) : 0
                let predicted: Int
                switch filter {
                case 1: predicted = left
                case 2: predicted = above
                case 3: predicted = (left + above) >> 1
                case 4:
                    // Written out here, apart from the reader's: nearest to left + above - corner, ties in order.
                    let estimate = left + above - corner
                    let distances = [abs(estimate - left), abs(estimate - above), abs(estimate - corner)]
                    let nearest = distances.firstIndex(of: distances.min() ?? 0) ?? 0
                    predicted = [left, above, corner][nearest]
                default: predicted = 0
                }
                out.append(UInt8(truncatingIfNeeded: Int(image.bytes[at]) - predicted))
            }
        }
        return out
    }

    /// `raw` as a zlib stream: the header, compressed deflate, the Adler-32.
    static func zlib(_ raw: [UInt8]) throws -> [UInt8] {
        let deflated = try (Data(raw) as NSData).compressed(using: .zlib) as Data
        return [0x78, 0x9C] + [UInt8](deflated) + PNGEncoder.bigEndian(PNGEncoder.adler32(raw))
    }

    /// An image of seeded noise: every byte its own, alpha included, so a clear texel carries colour.
    static func noise(width: Int, height: Int, seed: UInt64) throws -> PixelImage {
        var random = SplitMix64(seed: seed)
        return try PixelImage(width: width, height: height, bytes: (0..<(width * height * 4)).map { _ in UInt8(truncatingIfNeeded: random.next()) })
    }
}
