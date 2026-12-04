import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// `ForeignPNG`, the first half of the conversion of E-CORPUS-3: a compressed, filtered PNG of any writer read
/// into the pixels it holds, and every other file refused with a typed fault.
@Suite struct ForeignPNGTests {
    static func fault(_ png: [UInt8]) -> PNGFault? {
        do throws(PNGFault) {
            _ = try ForeignPNG.decode(png)
            return nil
        } catch {
            return error
        }
    }

    /// A file of one header, `data` as its one IDAT and the end.
    static func file(width: Int, height: Int, format: [UInt8] = [8, 6, 0, 0, 0], data: [UInt8]) -> [UInt8] {
        CompressedPNG.file([("IHDR", CompressedPNG.header(width: width, height: height, format: format)), ("IDAT", data), ("IEND", [])])
    }

    @Test func `E-CORPUS-3 the PNG reader returns the pixels of a compressed file for every filter`() throws {
        let sizes = [(1, 1), (1, 5), (5, 1), (3, 7), (16, 9)]
        let filters: [[UInt8]] = [[0], [1], [2], [3], [4], [0, 1, 2, 3, 4], [4, 3, 2, 1, 0]]
        var seed: UInt64 = 35
        for (width, height) in sizes {
            for rows in filters {
                for split in [Int.max, 1, 7] {
                    for ancillary in [false, true] {
                        seed += 1
                        let image = try CompressedPNG.noise(width: width, height: height, seed: seed)
                        let png = try CompressedPNG.encode(image, filters: rows, split: split, ancillary: ancillary)
                        #expect(try ForeignPNG.decode(png) == image, "\(width)x\(height) filters \(rows) split \(split)")
                    }
                }
            }
        }
        // A filter other than none changes the bytes of the file: the reader undid something.
        let image = try CompressedPNG.noise(width: 4, height: 4, seed: 1)
        let plain = CompressedPNG.scanlines(image, filters: [0])
        for filter: UInt8 in 1...4 {
            #expect(CompressedPNG.scanlines(image, filters: [filter]) != plain, "filter \(filter)")
        }
    }

    @Test func `E-CORPUS-3 the PNG reader round-trips seeded images`() throws {
        var random = SplitMix64(seed: 0x35_C0_4B_05)
        for index in 0..<1000 {
            let width = Int.random(in: 1...12, using: &random)
            let height = Int.random(in: 1...12, using: &random)
            let rows = (0..<height).map { _ in UInt8.random(in: 0...4, using: &random) }
            let split = Int.random(in: 1...64, using: &random)
            let image = try CompressedPNG.noise(width: width, height: height, seed: random.next())
            let png = try CompressedPNG.encode(image, filters: rows, split: split, ancillary: index % 2 == 0)
            #expect(try ForeignPNG.decode(png) == image, "case \(index): \(width)x\(height) filters \(rows) split \(split)")
            // What the harness's own writer writes is a PNG too, and reads as its own reader reads it.
            let stored = PNGEncoder.encode(image)
            #expect(try ForeignPNG.decode(stored) == (try PNGDecoder.decode(stored)), "case \(index), stored")
        }
    }

    @Test func `E-CORPUS-3 the PNG reader refuses what is not an 8-bit RGBA PNG`() throws {
        let image = try CompressedPNG.noise(width: 3, height: 3, seed: 7)
        let good = try CompressedPNG.encode(image, filters: [1, 4, 3])
        #expect(Self.fault(good) == nil)
        let header = CompressedPNG.header(width: 3, height: 3)
        let data = try CompressedPNG.zlib(CompressedPNG.scanlines(image, filters: [0]))

        // The container.
        #expect(Self.fault([]) == .signature)
        #expect(Self.fault(Array(good[0..<7])) == .signature)
        #expect(Self.fault([0x88] + good.dropFirst()) == .signature)
        #expect(Self.fault(Array(good.dropLast(5))) == .truncated)
        #expect(Self.fault(good + [0, 0, 0]) == .truncated)
        var flipped = good
        flipped[8 + 25 + 8 + 3] ^= 1
        #expect(Self.fault(flipped) == .checksum(chunk: "IDAT"))

        // The chunks: one header first, the data, an empty end last, and no critical chunk besides.
        let layouts: [[(String, [UInt8])]] = [
            [("IDAT", data), ("IHDR", header), ("IEND", [])],
            [("tEXt", [1]), ("IHDR", header), ("IDAT", data), ("IEND", [])],
            [("IHDR", Array(header.dropLast())), ("IDAT", data), ("IEND", [])],
            [("IHDR", header), ("IEND", [])],
            [("IHDR", header), ("tEXt", [1]), ("IEND", [])],
            [("IHDR", header), ("IDAT", data)],
            [("IHDR", header), ("IDAT", data), ("IEND", [0])],
            [("IHDR", header), ("IDAT", data), ("IEND", []), ("IDAT", data)],
            [("IHDR", header), ("IDAT", data), ("IEND", []), ("IEND", [])],
            [("IHDR", header), ("IHDR", header), ("IDAT", data), ("IEND", [])],
            [("IHDR", header), ("PLTE", [0, 0, 0]), ("IDAT", data), ("IEND", [])],
            [],
        ]
        for layout in layouts {
            #expect(Self.fault(CompressedPNG.file(layout)) == .chunkLayout(layout.map(\.0)), "\(layout.map(\.0))")
        }
        // An ancillary chunk anywhere after the header is skipped, whatever it holds.
        #expect(try ForeignPNG.decode(CompressedPNG.file([("IHDR", header), ("zzZz", [9, 9]), ("IDAT", data), ("aaAa", []), ("IEND", [])])) == image)

        // The header: 8 bits, RGBA, deflate, adaptive filtering, no interlace; sides the engine holds.
        for format: [UInt8] in [[8, 2, 0, 0, 0], [8, 3, 0, 0, 0], [16, 6, 0, 0, 0], [8, 6, 1, 0, 0], [8, 6, 0, 1, 0], [8, 6, 0, 0, 1]] {
            #expect(Self.fault(Self.file(width: 3, height: 3, format: format, data: data)) == .format(format), "\(format)")
        }
        let limit = PixelImage.maximumDimension
        #expect(Self.fault(Self.file(width: 0, height: 3, data: data)) == .size(width: 0, height: 3))
        #expect(Self.fault(Self.file(width: 3, height: 0, data: data)) == .size(width: 3, height: 0))
        #expect(Self.fault(Self.file(width: limit + 1, height: 3, data: data)) == .size(width: limit + 1, height: 3))
        #expect(Self.fault(Self.file(width: 3, height: limit + 1, data: data)) == .size(width: 3, height: limit + 1))

        // The stream: deflate with its check bits and no dictionary, data that inflates, the checksum of it.
        let body = Array(data.dropFirst(2))
        #expect(Self.fault(Self.file(width: 3, height: 3, data: [0x79, 0x9C] + body)) == .zlibHeader)
        #expect(Self.fault(Self.file(width: 3, height: 3, data: [0x78, 0x9D] + body)) == .zlibHeader)
        #expect(Self.fault(Self.file(width: 3, height: 3, data: [0x78, 0x20] + body)) == .zlibHeader)
        #expect(Self.fault(Self.file(width: 3, height: 3, data: [0x78, 0x9C, 0, 0, 1])) == .zlibHeader)
        #expect(Self.fault(Self.file(width: 3, height: 3, data: [])) == .zlibHeader)
        // Six bytes are a header and a checksum around no data at all: a stream, and not one that inflates to rows.
        #expect(Self.fault(Self.file(width: 3, height: 3, data: [0x78, 0x9C, 0, 0, 0, 1])) != .zlibHeader)
        #expect(Self.fault(Self.file(width: 3, height: 3, data: [0x78, 0x9C, 0, 0, 0, 1])) != nil)
        #expect(Self.fault(Self.file(width: 3, height: 3, data: [0x78, 0x9C, 0xFF, 0xFF, 0xFF, 0xFF, 0, 0, 0, 1])) == .deflate)
        var summed = data
        summed[summed.count - 1] ^= 1
        #expect(Self.fault(Self.file(width: 3, height: 3, data: summed)) == .adler)

        // The rows: `height` of them, each a filter byte of 0 to 4 and `width` pixels.
        #expect(Self.fault(Self.file(width: 3, height: 4, data: data)) == .scanlines)
        #expect(Self.fault(Self.file(width: 3, height: 2, data: data)) == .scanlines)
        #expect(Self.fault(Self.file(width: 4, height: 3, data: data)) == .scanlines)
        for row in 0..<3 {
            var filters: [UInt8] = [0, 0, 0]
            filters[row] = 5
            let odd = try CompressedPNG.zlib(CompressedPNG.scanlines(image, filters: filters))
            #expect(Self.fault(Self.file(width: 3, height: 3, data: odd)) == .filter(row: row))
        }
        let high = try CompressedPNG.zlib(CompressedPNG.scanlines(image, filters: [255]))
        #expect(Self.fault(Self.file(width: 3, height: 3, data: high)) == .filter(row: 0))
    }

    @Test func `E-CORPUS-3 the PNG reader keeps colour under alpha 0 and wraps filter sums`() throws {
        // Straight alpha: a clear texel keeps its colour and nothing is multiplied.
        let lit = try PixelImage(width: 2, height: 1, bytes: [255, 128, 7, 0, 200, 100, 50, 128])
        #expect(try ForeignPNG.decode(CompressedPNG.encode(lit, filters: [1])) == lit)

        // Sub then Average, by hand: the first pixel sees zeros to its left, the first row zeros above.
        let subAverage: [UInt8] = [1, 250, 1, 2, 3, 10, 255, 254, 253, 3, 200, 5, 5, 5, 0, 0, 0, 0]
        #expect(try ForeignPNG.decode(Self.file(width: 2, height: 2, data: try CompressedPNG.zlib(subAverage))).bytes
            == [250, 1, 2, 3, 4, 0, 0, 0, 69, 5, 6, 6, 36, 2, 3, 3])
        // None then Up: sums past 255 wrap.
        let up: [UInt8] = [0, 10, 20, 30, 40, 50, 60, 70, 80, 2, 250, 250, 250, 250, 1, 1, 1, 1]
        #expect(try ForeignPNG.decode(Self.file(width: 2, height: 2, data: try CompressedPNG.zlib(up))).bytes
            == [10, 20, 30, 40, 50, 60, 70, 80, 4, 14, 24, 34, 51, 61, 71, 81])
        // Paeth on a first row predicts the left pixel, on a first column the pixel above, and from three
        // neighbours the nearest: here above and upper left differ by one per channel, so left + 1.
        let paeth: [UInt8] = [4, 14, 8, 10, 0, 1, 1, 1, 1, 4, 1, 1, 1, 1, 250, 250, 250, 250]
        #expect(try ForeignPNG.decode(Self.file(width: 2, height: 2, data: try CompressedPNG.zlib(paeth))).bytes
            == [14, 8, 10, 0, 15, 9, 11, 1, 15, 9, 11, 1, 9, 3, 5, 251])

        // The predictor itself: (left, above, upper left) and the neighbour it picks.
        let picks: [(Int, Int, Int, Int)] = [
            (0, 0, 0, 0), (9, 0, 0, 9), (0, 9, 0, 9), (10, 20, 10, 20), (20, 10, 10, 20), (1, 3, 2, 2), (50, 60, 55, 55),
            // Ties: left before upper left, above before upper left.
            (14, 8, 10, 14), (8, 14, 10, 14), (255, 255, 255, 255), (255, 0, 255, 0), (0, 255, 255, 0), (100, 100, 0, 100),
        ]
        for (left, above, corner, expected) in picks {
            #expect(ForeignPNG.paeth(left, above, corner) == expected, "paeth(\(left), \(above), \(corner))")
        }
    }
}
