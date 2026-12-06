import Foundation
@testable import HearthEngine
import HearthHarness
import Testing

/// The container (D6's KTX2 subset): flags, levels, regions and every way a file is refused. No GPU.
@Suite struct ContainerTests {
    /// An 8x8 RGBA8 file with its full chain (4 levels) and two regions.
    static func base() throws -> KTX2File {
        let levels = try MipChain.build(TextureFixtures.image(width: 8, height: 8) { x, y in RGBA8(UInt8(x * 30), UInt8(y * 30), 7, 255) }, levels: 4)
        return KTX2File(levels: levels, regions: [
            TextureRegion(name: "a", x: 0, y: 0, width: 4, height: 4),
            TextureRegion(name: "b", x: 4, y: 0, width: 4, height: 8),
        ])
    }

    static func fault(_ file: KTX2File) -> EngineError? {
        fault(file.encode())
    }

    static func fault(_ data: Data) -> EngineError? {
        do {
            _ = try TextureContainer(data: data)
            return nil
        } catch {
            return error
        }
    }

    static func patched(_ data: Data, at offset: Int, _ value: UInt32) -> Data {
        var bytes = [UInt8](data)
        for index in 0..<4 {
            bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index))
        }
        return Data(bytes)
    }

    // MARK: E-TEX-1

    @Test func `E-TEX-1 a container's flags are read as written`() throws {
        for encoding in TextureEncoding.allCases {
            for colorSpace in TextureColorSpace.allCases {
                for alpha in TextureAlpha.allCases {
                    let level = encoding == .rgba8 ? [UInt8](repeating: 9, count: 64) : ASTCBlock.constant(.red)
                    let file = KTX2File(encoding: encoding, colorSpace: colorSpace, alpha: alpha, width: 4, height: 4, levels: [level])
                    let container = try TextureContainer(data: file.encode())
                    #expect(container.encoding == encoding)
                    #expect(container.colorSpace == colorSpace)
                    #expect(container.alpha == alpha)
                    #expect(container.width == 4 && container.height == 4 && container.levelCount == 1)
                    #expect(Array(container.data[container.levels[0]]) == level)
                }
            }
        }
    }

    @Test func `E-TEX-1 the premultiplied flag is the data format's bit 0`() throws {
        // KHR_DF_FLAG_ALPHA_PREMULTIPLIED is 1 in the Khronos data format; a file from another writer sets that
        // bit, not whatever the engine's constant says.
        #expect(KTX2Layout.flagPremultiplied == 1)
        for (flags, alpha) in [(UInt8(1), TextureAlpha.premultiplied), (0, .straight), (2, .straight), (3, .premultiplied)] {
            var file = try Self.base()
            file.flags = flags
            #expect(try TextureContainer(data: file.encode()).alpha == alpha)
        }
    }

    @Test func `E-TEX-3 a region entry with an empty value is a bad table, not a missing one`() throws {
        var empty = try Self.base()
        empty.regions = []
        empty.otherEntries = [(KTX2Layout.regionKey, [])]
        #expect(Self.fault(empty) != nil)
        var other = try Self.base()
        other.regions = []
        other.otherEntries = [("hearth.region", [1, 2, 3])]
        #expect(try TextureContainer(data: other.encode()).regions.isEmpty)
    }

    @Test func `E-TEX-1 a transfer function that contradicts the format throws`() throws {
        var srgbFormat = KTX2File(encoding: .rgba8, colorSpace: .sRGB, alpha: .premultiplied, width: 1, height: 1, levels: [[1, 2, 3, 4]])
        srgbFormat.transfer = KTX2Layout.transferLinear
        #expect(Self.fault(srgbFormat) == .malformedContainer(.colorSpaceMismatch))
        var linearFormat = KTX2File(encoding: .astc4x4, colorSpace: .linear, alpha: .premultiplied, width: 4, height: 4, levels: [ASTCBlock.constant(.red)])
        linearFormat.transfer = KTX2Layout.transferSRGB
        #expect(Self.fault(linearFormat) == .malformedContainer(.colorSpaceMismatch))
    }

    @Test func `E-TEX-1 a 1x1 container and an 8192-wide one parse`() throws {
        let small = try TextureContainer(data: KTX2File(levels: [try PixelImage(width: 1, height: 1, filledWith: .red)]).encode())
        #expect(small.width == 1 && small.height == 1 && small.levelCount == 1)
        let wide = try TextureContainer(data: KTX2File(levels: [try PixelImage(width: 8192, height: 1, filledWith: .red)]).encode())
        #expect(wide.width == 8192 && wide.levels[0].count == 8192 * 4)
    }

    @Test func `E-TEX-1 an empty and a one-byte file throw`() {
        #expect(Self.fault(Data()) == .malformedContainer(.truncated))
        #expect(Self.fault(Data([0xAB])) == .malformedContainer(.truncated))
        #expect(Self.fault(Data(KTX2Layout.identifier)) == .malformedContainer(.truncated))
        #expect(Self.fault(Data([UInt8](repeating: 0, count: 12))) == .malformedContainer(.badIdentifier))
        #expect(Self.fault(Data([0xAB, 0x4B, 0x54, 0x58, 0x20, 0x32, 0x30, 0xBB, 0x0D, 0x0A, 0x1A])) == .malformedContainer(.truncated))
    }

    @Test func `E-TEX-1 a container read from a slice keeps its level ranges`() throws {
        let file = try Self.base().encode()
        let padded = Data([1, 2, 3]) + file
        let slice = padded[3...]
        let container = try TextureContainer(data: slice)
        let direct = try TextureContainer(data: file)
        for level in 0..<4 {
            #expect(Array(container.data[container.levels[level]]) == Array(direct.data[direct.levels[level]]))
        }
    }

    @Test func `E-TEX-1 writer and reader round trip`() throws {
        var random = SplitMix64(seed: 0xE7E1)
        for _ in 0..<1000 {
            let encoding = TextureEncoding.allCases.randomElement(using: &random) ?? .rgba8
            let colorSpace = TextureColorSpace.allCases.randomElement(using: &random) ?? .linear
            let alpha = TextureAlpha.allCases.randomElement(using: &random) ?? .straight
            let width = Int.random(in: 1...40, using: &random)
            let height = Int.random(in: 1...40, using: &random)
            let levelCount = Int.random(in: 1...TextureContainer.maximumLevelCount(width: width, height: height), using: &random)
            var levels = [[UInt8]]()
            for level in 0..<levelCount {
                let size = TextureContainer.levelSize(width: width, height: height, level: level)
                let count = TextureContainer.levelByteCount(width: size.width, height: size.height, encoding: encoding)
                levels.append((0..<count).map { _ in UInt8.random(in: 0...255, using: &random) })
            }
            var regions = [TextureRegion]()
            for index in 0..<Int.random(in: 0...3, using: &random) {
                let w = Int.random(in: 1...width, using: &random)
                let h = Int.random(in: 1...height, using: &random)
                regions.append(TextureRegion(
                    name: "r\(index)", x: Int.random(in: 0...(width - w), using: &random),
                    y: Int.random(in: 0...(height - h), using: &random), width: w, height: h))
            }
            if levelCount == 1, Bool.random(using: &random) {
                regions.append(TextureRegion(
                    name: "trimmed", x: 0, y: 0, width: 1, height: 1,
                    trim: TextureTrim(sourceWidth: 3, sourceHeight: 2, offsetX: 2, offsetY: 1)))
            }
            let file = KTX2File(encoding: encoding, colorSpace: colorSpace, alpha: alpha, width: width, height: height, levels: levels, regions: regions)
            let container = try TextureContainer(data: file.encode())
            #expect(container.encoding == encoding && container.colorSpace == colorSpace && container.alpha == alpha)
            #expect(container.width == width && container.height == height)
            #expect(container.levels.map { Array(container.data[$0]) } == levels)
            #expect(container.regions == Dictionary(uniqueKeysWithValues: regions.map { ($0.name, $0) }))
        }
    }

    @Test func `E-TEX-1 a corrupted container never crashes`() throws {
        var random = SplitMix64(seed: 0xC0FF)
        let good = [UInt8](try Self.base().encode())
        var refused = 0
        for _ in 0..<2000 {
            var bytes = good
            if Bool.random(using: &random) {
                bytes = Array(bytes.prefix(Int.random(in: 0..<bytes.count, using: &random)))
            }
            for _ in 0..<Int.random(in: 0...8, using: &random) where !bytes.isEmpty {
                bytes[Int.random(in: 0..<bytes.count, using: &random)] = UInt8.random(in: 0...255, using: &random)
            }
            do {
                let container = try TextureContainer(data: Data(bytes))
                #expect(container.levels.allSatisfy { $0.lowerBound >= 0 && $0.upperBound <= bytes.count })
            } catch {
                refused += 1
            }
        }
        #expect(refused > 0)
    }

    @Test func `E-TEX-1 an unreadable file throws unreadableAsset`() async throws {
        let (library, _) = TextureLibrary.fake()
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("hearth-missing-\(UUID().uuidString).ktx2")
        await #expect {
            _ = try await library.load("missing", from: .file(missing))
        } throws: { error in
            guard case .unreadableAsset(let what) = error as? EngineError else { return false }
            return what.contains(missing.path)
        }
    }

    // MARK: E-HAR-4, the container's header

    @Test func `E-HAR-4 a malformed container throws its fault`() throws {
        let base = try Self.base()
        var cases: [(String, KTX2File, ContainerFault)] = []
        func with(_ name: String, _ fault: ContainerFault, _ change: (inout KTX2File) -> Void) {
            var file = base
            change(&file)
            cases.append((name, file, fault))
        }
        with("wrong magic", .badIdentifier) { $0.identifier[1] = 0x4C }
        with("unknown vkFormat", .unsupportedVkFormat(100)) { $0.vkFormat = 100 }
        with("type size", .badDimensions) { $0.typeSize = 4 }
        with("zero width", .badDimensions) { $0.width = 0 }
        with("zero height", .badDimensions) { $0.height = 0 }
        with("a depth", .badDimensions) { $0.depth = 1 }
        with("an array", .arraysUnsupported) { $0.layerCount = 2 }
        with("a cube", .cubeUnsupported) { $0.faceCount = 6 }
        with("supercompression", .supercompressed) { $0.supercompression = 2 }
        with("no levels", .noLevels) { $0.levelCount = 0 }
        with("too many levels", .tooManyLevels) {
            $0.levelCount = 5
            $0.levels.append([0, 0, 0, 0])
        }
        with("level outside the file", .levelOutsideFile(level: 1)) { $0.levelIndexOverride[1] = (1 << 40, 64) }
        with("level length overflows", .levelOutsideFile(level: 0)) { $0.levelIndexOverride[0] = (UInt64.max - 4, 256) }
        with("size contradicts payload", .levelSize(level: 2, expected: 16, actual: 12)) { $0.levels[2].removeLast(4) }
        with("no descriptor", .missingDescriptor) { $0.writesDescriptor = false }
        with("not the basic descriptor", .missingDescriptor) { $0.descriptorVendorAndType = 1 }
        with("no transfer function the engine reads", .missingDescriptor) { $0.transfer = 7 }
        with("descriptor outside the file", .truncated) { $0.indexShift = 1 << 20 }
        with("region table cut short", .badRegionTable) { $0.regionTable = [1, 0, 0, 0] }
        with("region table version", .badRegionTable) { $0.regionTable = [2, 0, 0, 0, 0, 0, 0, 0] }
        with("region table trailing bytes", .badRegionTable) { $0.regionTable = KTX2File.encodeRegions([]) + [0] }
        with("region name not UTF-8", .badRegionTable) {
            $0.regionTable = [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0xFF] + [UInt8](repeating: 0, count: 36)
        }
        with("region name longer than the table", .badRegionTable) { $0.regionTable = [1, 0, 0, 0, 1, 0, 0, 0, 200, 0, 0, 0] }
        with("trim flag", .badRegionTable) {
            var table = KTX2File.encodeRegions([TextureRegion(name: "a", x: 0, y: 0, width: 1, height: 1)])
            table[8 + 4 + 1 + 16] = 2
            $0.regionTable = table
        }
        with("region outside the page", .regionOutsidePage("wide")) { $0.regions = [TextureRegion(name: "wide", x: 4, y: 0, width: 5, height: 1)] }
        with("region below the page", .regionOutsidePage("low")) { $0.regions = [TextureRegion(name: "low", x: 0, y: 7, width: 1, height: 2)] }
        with("region with no width", .regionOutsidePage("thin")) { $0.regions = [TextureRegion(name: "thin", x: 0, y: 0, width: 0, height: 1)] }
        with("region with no height", .regionOutsidePage("flat")) { $0.regions = [TextureRegion(name: "flat", x: 0, y: 0, width: 1, height: 0)] }
        with("duplicate region", .duplicateRegion("a")) {
            $0.regions = [TextureRegion(name: "a", x: 0, y: 0, width: 1, height: 1), TextureRegion(name: "a", x: 1, y: 0, width: 1, height: 1)]
        }
        for (name, file, fault) in cases {
            #expect(Self.fault(file) == .malformedContainer(fault), "\(name)")
        }
    }

    @Test func `E-HAR-4 a truncated header or index throws truncated`() throws {
        let file = try Self.base().encode()
        for length in [13, 47, 79] {
            #expect(Self.fault(file.prefix(length)) == .malformedContainer(.truncated), "\(length) bytes")
        }
        // The header is whole but the level index is cut.
        #expect(Self.fault(file.prefix(KTX2Layout.levelIndexOffset + 30)) == .malformedContainer(.truncated))
        // Exactly the header is a whole header: it is read, and a header that ships no levels is refused for that,
        // one byte less for its length.
        var empty = try Self.base()
        empty.levelCount = 0
        let header = empty.encode().prefix(KTX2Layout.levelIndexOffset)
        #expect(Self.fault(header) == .malformedContainer(.noLevels))
        #expect(Self.fault(header.prefix(KTX2Layout.levelIndexOffset - 1)) == .malformedContainer(.truncated))
        // A key/value entry that runs past its block, and a block that ends inside an entry's length word.
        var other = try Self.base()
        other.regions = []
        other.otherEntries = [("KTXwriter", Array("hearth".utf8))]
        let plain = other.encode()
        let kvd = KTX2Layout.levelIndexOffset + 4 * KTX2Layout.levelEntrySize + 44
        #expect(Self.fault(Self.patched(plain, at: kvd, 1 << 20)) == .malformedContainer(.truncated))
        let kvdLength = Int(plain[plain.startIndex + 60]) | Int(plain[plain.startIndex + 61]) << 8
        #expect(try TextureContainer(data: plain).regions.isEmpty)
        #expect(Self.fault(Self.patched(plain, at: 60, UInt32(kvdLength + 2))) == .malformedContainer(.truncated))
        // A key/value block outside the file.
        #expect(Self.fault(Self.patched(file, at: 56, 1 << 24)) == .malformedContainer(.truncated))
    }

    @Test func `E-HAR-4 a vkFormat outside the subset throws`() throws {
        for format: UInt32 in [0, 23, 44, 156, 159, 1_000_156_000] {
            var file = try Self.base()
            file.vkFormat = format
            #expect(Self.fault(file) == .malformedContainer(.unsupportedVkFormat(format)))
        }
    }

    @Test func `E-HAR-4 the container's errors describe themselves`() {
        #expect(EngineError.malformedContainer(.truncated).description == "malformed texture container: truncated")
        #expect(EngineError.texturePageTooLarge(width: 8193, height: 1).description == "texture page 8193x1 is larger than 8192 on a side")
        #expect(EngineError.textureOverBudget(id: "a", bytes: 9, budget: 8).description == "texture 'a' needs 9 bytes; the room for textures is 8")
        #expect(EngineError.missingRegion("a", "b").description == "texture 'a' has no region 'b'")
        #expect(EngineError.textureDescriptorRefused("x").description == "texture descriptor refused: x")
        #expect(EngineError.unreadableAsset("y").description == "unreadable asset: y")
        #expect(EngineError.unsupportedTextureEncoding(.astc4x4).description == "unsupported texture encoding astc4x4")
    }

    @Test func `E-HAR-4 other key value entries are skipped`() throws {
        var file = try Self.base()
        file.otherEntries = [("KTXorientation", Array("rd".utf8) + [0]), ("KTXwriter", Array("hearth".utf8))]
        let container = try TextureContainer(data: file.encode())
        #expect(container.regions.keys.sorted() == ["a", "b"])
        file.regions = []
        #expect(try TextureContainer(data: file.encode()).regions.isEmpty)
    }

    // MARK: E-TEX-2

    @Test func `E-TEX-2 a container with level count 0 throws`() throws {
        var file = try Self.base()
        file.levelCount = 0
        #expect(Self.fault(file) == .malformedContainer(.noLevels))
    }

    @Test func `E-TEX-2 more levels than the size allows throws`() throws {
        let levels = try MipChain.build(PixelImage(width: 4, height: 4, filledWith: .red), levels: 3)
        var file = KTX2File(levels: levels)
        #expect(try TextureContainer(data: file.encode()).levelCount == 3)
        file.levels.append([1, 2, 3, 4])
        #expect(Self.fault(file) == .malformedContainer(.tooManyLevels))
    }

    @Test func `E-TEX-2 odd sizes halve by flooring`() throws {
        #expect(TextureContainer.maximumLevelCount(width: 5, height: 7) == 3)
        #expect(TextureContainer.maximumLevelCount(width: 1, height: 1) == 1)
        #expect(TextureContainer.maximumLevelCount(width: 8192, height: 1) == 14)
        #expect((0..<3).map { TextureContainer.levelSize(width: 5, height: 7, level: $0) }.map { [$0.width, $0.height] } == [[5, 7], [2, 3], [1, 1]])
        let levels = try MipChain.build(PixelImage(width: 5, height: 7, filledWith: .blue), levels: 3)
        let container = try TextureContainer(data: KTX2File(levels: levels).encode())
        #expect(container.levels.map(\.count) == [140, 24, 4])
        var wrong = KTX2File(levels: levels)
        wrong.levels[1] = [UInt8](repeating: 0, count: 3 * 3 * 4)
        #expect(Self.fault(wrong) == .malformedContainer(.levelSize(level: 1, expected: 24, actual: 36)))
    }

    // MARK: E-TEX-6, the parser half

    @Test func `E-TEX-6 block sizes that are not multiples of 4`() throws {
        for (width, height) in [(1, 1), (3, 3), (5, 5), (6, 9)] {
            let blocks = ((width + 3) / 4) * ((height + 3) / 4)
            #expect(TextureContainer.levelByteCount(width: width, height: height, encoding: .astc4x4) == blocks * 16)
            let level = ASTCBlock.level(width: width, height: height) { _, _ in .green }
            #expect(level.count == blocks * 16)
            let file = KTX2File(encoding: .astc4x4, colorSpace: .linear, alpha: .premultiplied, width: width, height: height, levels: [level])
            #expect(try TextureContainer(data: file.encode()).levels[0].count == blocks * 16)
            var short = file
            short.levels[0].removeLast(16)
            #expect(Self.fault(short) == .malformedContainer(.levelSize(level: 0, expected: blocks * 16, actual: blocks * 16 - 16)))
        }
    }

    // MARK: E-TEX-9, the parser half

    @Test func `E-TEX-9 a wider page throws`() throws {
        for (width, height) in [(8193, 1), (1, 8193)] {
            let file = KTX2File(encoding: .rgba8, colorSpace: .linear, alpha: .premultiplied, width: width, height: height, levels: [[]])
            #expect(Self.fault(file) == .texturePageTooLarge(width: width, height: height))
            #expect(throws: EngineError.texturePageTooLarge(width: width, height: height)) {
                try TextureContainer(image: PixelImage(width: width, height: height, filledWith: .red))
            }
        }
        #expect(TextureContainer.maximumPageDimension == 8192)
    }

    @Test func `E-TEX-9 every corpus page is at most 8192 on a side`() throws {
        let sheet = try TextureFixtures.sheet()
        let files = [try TextureFixtures.neighbourAtlas(), try TextureFixtures.neighbourAtlas(filter: .wide), sheet.full, sheet.trimmed, sheet.offsetsZeroed]
        for file in files {
            let container = try TextureContainer(data: file)
            #expect(container.width <= 8192 && container.height <= 8192)
        }
        for entry in try SyntheticCorpus.generate() {
            #expect(entry.image.width <= 8192 && entry.image.height <= 8192, "\(entry.name)")
        }
    }

    // MARK: E-TEX-3, the parser half

    @Test func `E-TEX-3 a region not aligned for a level is never sampled at it`() {
        func level(_ x: Int, _ y: Int, _ w: Int, _ h: Int, levels: Int = 7) -> Int {
            TextureContainer.maxLevel(of: TextureRegion(name: "r", x: x, y: y, width: w, height: h), width: 64, height: 64, levelCount: levels)
        }
        #expect(level(17, 16, 16, 16) == 0)
        #expect(level(18, 16, 16, 16) == 1)
        #expect(level(4, 12, 4, 4) == 2)
        #expect(level(16, 16, 16, 8) == 3)
        #expect(level(16, 16, 16, 16) == 4)
        #expect(level(32, 32, 32, 32) == 5)
        #expect(level(16, 16, 16, 16, levels: 3) == 2)
        #expect(level(0, 0, 64, 64) == 6)
        #expect(level(0, 0, 64, 64, levels: 1) == 0)
        // A region covering a page of odd size may use every level; one covering most of it may not.
        let odd = TextureRegion(name: "page", x: 0, y: 0, width: 5, height: 7)
        #expect(TextureContainer.maxLevel(of: odd, width: 5, height: 7, levelCount: 3) == 2)
        #expect(TextureContainer.maxLevel(of: odd, width: 6, height: 7, levelCount: 3) == 0)
        #expect(TextureContainer.maxLevel(of: TextureRegion(name: "r", x: 0, y: 0, width: 64, height: 32), width: 64, height: 64, levelCount: 7) == 5)
        #expect(TextureContainer.maxLevel(of: TextureRegion(name: "r", x: 0, y: 0, width: 32, height: 64), width: 64, height: 64, levelCount: 7) == 5)
        // Levels floor, so the page's sides cap the level as the region's own alignment does. A 6x6 page's level 2
        // is one texel over the whole page; a 5-wide page's level 1 is 2 wide and does not line up with x 2, w 2.
        let four = TextureRegion(name: "r", x: 0, y: 0, width: 4, height: 4)
        #expect(TextureContainer.maxLevel(of: four, width: 6, height: 6, levelCount: 3) == 1)
        #expect(TextureContainer.maxLevel(of: TextureRegion(name: "r", x: 2, y: 0, width: 2, height: 2), width: 5, height: 8, levelCount: 3) == 0)
        #expect(TextureContainer.maxLevel(of: TextureRegion(name: "r", x: 16, y: 16, width: 16, height: 16), width: 48, height: 40, levelCount: 6) == 3)
        #expect(TextureContainer.maxLevel(of: TextureRegion(name: "r", x: 16, y: 16, width: 16, height: 16), width: 48, height: 64, levelCount: 6) == 4)
        #expect(TextureContainer.maxLevel(of: TextureRegion(name: "r", x: 16, y: 16, width: 16, height: 16), width: 64, height: 40, levelCount: 6) == 3)
    }

    @Test func `E-TEX-3 an unaligned packer layout degrades to level 0`() throws {
        let container = try TextureContainer(data: try TextureFixtures.neighbourAtlas())
        let unaligned = try #require(container.regions["unaligned"])
        #expect(TextureContainer.maxLevel(of: unaligned, width: 64, height: 64, levelCount: container.levelCount) == 0)
        let green = try #require(container.regions["green"])
        #expect(TextureContainer.maxLevel(of: green, width: 64, height: 64, levelCount: container.levelCount) == 4)
    }

    @Test func `E-TEX-3 region alignment property`() {
        var random = SplitMix64(seed: 0xA11)
        var nonPowerOfTwo = 0
        for _ in 0..<1000 {
            // Page sides of any size, not only powers of two: levels floor, and the property must hold anyway.
            let width = random.next() % 2 == 0 ? 1 << Int.random(in: 0...10, using: &random) : Int.random(in: 1...1024, using: &random)
            let height = random.next() % 3 == 0 ? width : Int.random(in: 1...1024, using: &random)
            if width.nonzeroBitCount > 1 || height.nonzeroBitCount > 1 { nonPowerOfTwo += 1 }
            let levels = Int.random(in: 1...TextureContainer.maximumLevelCount(width: width, height: height), using: &random)
            // Regions on a random alignment, so deep levels are reached, and fully random ones.
            let unit = 1 << Int.random(in: 0...6, using: &random)
            func pick(_ side: Int) -> (Int, Int) {
                let w = random.next() % 2 == 0 && side >= unit ? unit * Int.random(in: 1...(side / unit), using: &random) : Int.random(in: 1...side, using: &random)
                let x = (side - w) >= unit && random.next() % 2 == 0 ? unit * Int.random(in: 0...((side - w) / unit), using: &random) : Int.random(in: 0...(side - w), using: &random)
                return (x, w)
            }
            let (x, w) = pick(width)
            let (y, h) = pick(height)
            let region = TextureRegion(name: "r", x: x, y: y, width: w, height: h)
            let level = TextureContainer.maxLevel(of: region, width: width, height: height, levelCount: levels)
            #expect((0..<levels).contains(level))
            let coversPage = x == 0 && y == 0 && w == width && h == height
            guard !coversPage else { continue }
            // At every level up to the deepest the region may use, its edges fall on texel edges of that level as
            // the GPU sizes it (floored, never below 1), so no footprint inside it reaches a foreign texel.
            for l in 0...level {
                let size = TextureContainer.levelSize(width: width, height: height, level: l)
                #expect([x, x + w].allSatisfy { $0 * size.width % width == 0 }, "\(width)x\(height) \(region) level \(l)")
                #expect([y, y + h].allSatisfy { $0 * size.height % height == 0 }, "\(width)x\(height) \(region) level \(l)")
                // A level texel is 2^l level-0 texels on both axes, which the clamp's inset assumes.
                #expect(size.width << l == width && size.height << l == height)
            }
            // No deeper level is aligned for the region and the page.
            let step = 2 << level
            #expect(level == levels - 1 || ![x, y, w, h, width, height].allSatisfy { $0 % step == 0 })
        }
        #expect(nonPowerOfTwo > 300)
    }

    // MARK: E-TEX-4, the parser half

    @Test func `E-TEX-4 a trim larger than its canvas throws`() throws {
        var file = try Self.base()
        file.regions = [TextureRegion(name: "t", x: 0, y: 0, width: 4, height: 4, trim: TextureTrim(sourceWidth: 6, sourceHeight: 8, offsetX: 4, offsetY: 0))]
        #expect(Self.fault(file) == .malformedContainer(.badRegionTable))
        file.regions = [TextureRegion(name: "t", x: 0, y: 0, width: 4, height: 4, trim: TextureTrim(sourceWidth: 16, sourceHeight: 6, offsetX: 0, offsetY: 4))]
        #expect(Self.fault(file) == .malformedContainer(.badRegionTable))
        file.regions = [TextureRegion(name: "t", x: 0, y: 0, width: 8, height: 8, trim: TextureTrim(sourceWidth: 16, sourceHeight: 8, offsetX: 8, offsetY: 0))]
        #expect(try TextureContainer(data: file.encode()).regions["t"]?.trim?.offsetX == 8)
    }

    @Test func `E-TEX-4 a trim not aligned to the last level throws`() throws {
        // Four levels: every trimmed rectangle and offset must be a multiple of 8.
        let levels = try MipChain.build(PixelImage(width: 32, height: 32, filledWith: .clear), levels: 4)
        func trimmed(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ ox: Int, _ oy: Int) -> KTX2File {
            KTX2File(levels: levels, regions: [TextureRegion(name: "t", x: x, y: y, width: w, height: h, trim: TextureTrim(sourceWidth: 64, sourceHeight: 64, offsetX: ox, offsetY: oy))])
        }
        #expect(Self.fault(trimmed(8, 8, 16, 16, 8, 16)) == nil)
        for (index, file) in [trimmed(4, 8, 16, 16, 8, 8), trimmed(8, 4, 16, 16, 8, 8), trimmed(8, 8, 12, 16, 8, 8),
                              trimmed(8, 8, 16, 12, 8, 8), trimmed(8, 8, 16, 16, 4, 8), trimmed(8, 8, 16, 16, 8, 4)].enumerated() {
            #expect(Self.fault(file) == .malformedContainer(.trimNotAligned("t")), "case \(index)")
        }
        // The page's sides count too: on a 36x32 page with four levels, 36 is not a multiple of 8.
        let wide = try MipChain.build(PixelImage(width: 36, height: 32, filledWith: .clear), levels: 4)
        let onWide = KTX2File(levels: wide, regions: [TextureRegion(name: "t", x: 8, y: 8, width: 16, height: 16, trim: TextureTrim(sourceWidth: 64, sourceHeight: 64, offsetX: 8, offsetY: 16))])
        #expect(Self.fault(onWide) == .malformedContainer(.trimNotAligned("t")))
        let tall = try MipChain.build(PixelImage(width: 32, height: 36, filledWith: .clear), levels: 4)
        #expect(Self.fault(KTX2File(levels: tall, regions: onWide.regions)) == .malformedContainer(.trimNotAligned("t")))
        let three = try MipChain.build(PixelImage(width: 36, height: 36, filledWith: .clear), levels: 3)
        #expect(Self.fault(KTX2File(levels: three, regions: onWide.regions)) == nil)
        // An untrimmed region is never refused for its alignment.
        #expect(Self.fault(KTX2File(levels: levels, regions: [TextureRegion(name: "u", x: 3, y: 5, width: 7, height: 9)])) == nil)
    }
}
