import Foundation
import HearthEngine
import Testing

@testable import HearthHarness

/// E-GOLD-7: what the owner is shown of a stored reference (HE-66). A partly transparent image goes to the
/// gallery as two opaque composites, drawn as the engine draws; an opaque one as it is stored.
@Suite struct ReferenceViewTests {
    static let dark = ReviewBackground.dark.color
    static let light = ReviewBackground.light.color
    /// Half-white as the engine reads it back: premultiplied in linear light.
    static let halfWhite = RGBA8(188, 188, 188, 128)

    /// Premultiplied-over in linear light over an opaque background, in `Double` and written here.
    static func expected(_ pixel: RGBA8, over background: RGBA8) -> RGBA8 {
        let rest = 1 - Double(pixel.a) / 255
        func channel(_ source: UInt8, _ below: UInt8) -> UInt8 {
            GoldenTests.encodedByte(GoldenTests.decoded(source) + rest * GoldenTests.decoded(below))
        }
        return RGBA8(channel(pixel.r, background.r), channel(pixel.g, background.g), channel(pixel.b, background.b))
    }

    /// What a viewer shows that reads the bytes as straight alpha and blends encoded values, as a browser does.
    static func blendedEncoded(_ pixel: RGBA8, over background: RGBA8) -> RGBA8 {
        let alpha = Double(pixel.a) / 255
        func channel(_ source: UInt8, _ below: UInt8) -> UInt8 {
            UInt8((Double(source) * alpha + Double(below) * (1 - alpha)).rounded())
        }
        return RGBA8(channel(pixel.r, background.r), channel(pixel.g, background.g), channel(pixel.b, background.b))
    }

    /// Premultiplied-over done on the encoded bytes: the broken composite of the negative control.
    static func overEncoded(_ image: PixelImage, _ background: RGBA8) throws -> PixelImage {
        try expectedImage(width: image.width, height: image.height) { x, y in
            guard let pixel = image[x, y] else { return nil }
            let rest = 1 - Double(pixel.a) / 255
            func channel(_ source: UInt8, _ below: UInt8) -> UInt8 {
                UInt8(min(255, (Double(source) + Double(below) * rest).rounded()))
            }
            return RGBA8(channel(pixel.r, background.r), channel(pixel.g, background.g), channel(pixel.b, background.b))
        }
    }

    static func largestDifference(_ one: RGBA8, _ other: RGBA8) -> Int {
        [(one.r, other.r), (one.g, other.g), (one.b, other.b), (one.a, other.a)].map { abs(Int($0.0) - Int($0.1)) }.max() ?? 0
    }

    static func directory(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("hearth-view-\(name)-\(ProcessInfo.processInfo.processIdentifier)")
    }

    static func names(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }

    /// A 3x5 image with a half-transparent, a clear, an opaque and a faint pixel among half-white ones.
    static func edges() throws -> PixelImage {
        var image = try PixelImage(width: 3, height: 5, filledWith: halfWhite)
        image.set(x: 0, y: 0, to: .white)
        image.set(x: 1, y: 2, to: RGBA8(188, 0, 0, 128))
        image.set(x: 2, y: 4, to: .clear)
        image.set(x: 0, y: 4, to: RGBA8(3, 1, 0, 2))
        return image
    }

    // MARK: happy

    @Test func `E-GOLD-7 a half-transparent white composites to 189 189 190 over dark and 249 249 247 over light`() {
        #expect(Self.dark == RGBA8(0x1E, 0x23, 0x2B) && Self.light == RGBA8(0xF3, 0xF2, 0xEE))
        #expect(ReviewBackground.declared == [.dark, .light])
        #expect(ReviewBackground.dark.hex == "#1E232B" && ReviewBackground.dark.label == "over #1E232B")
        #expect(ReviewBackground.light.hex == "#F3F2EE" && ReviewBackground.light.label == "over #F3F2EE")
        #expect(ReviewBackground(0x0A, 0x00, 0xFF).hex == "#0A00FF" && ReviewBackground(0x0A, 0x00, 0xFF).color == RGBA8(10, 0, 255, 255))

        #expect(Self.halfWhite.composited(over: Self.dark) == RGBA8(189, 189, 190))
        #expect(Self.halfWhite.composited(over: Self.light) == RGBA8(249, 249, 247))
        // E-COL-1's number: over black the composite is the premultiplied value itself.
        #expect(Self.halfWhite.composited(over: .black) == RGBA8(188, 188, 188))
        #expect(RGBA8(188, 0, 0, 128).composited(over: Self.dark) == RGBA8(189, 23, 29))
        #expect(RGBA8(0, 0, 0, 128).composited(over: Self.light) == RGBA8(178, 177, 174))
        for pixel in [Self.halfWhite, RGBA8(100, 60, 20, 128), RGBA8(9, 30, 77, 80), RGBA8(3, 1, 0, 2), RGBA8(120, 240, 5, 250)] {
            for background in [Self.dark, Self.light, .black, .white, .magenta] {
                #expect(pixel.composited(over: background) == Self.expected(pixel, over: background), "\(pixel) over \(background)")
            }
        }
    }

    @Test func `E-GOLD-7 a partly transparent image leaves two composites and a view naming the stored hash`() throws {
        let directory = Self.directory("edges")
        try? FileManager.default.removeItem(at: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = try Self.edges()
        let stored = PNGEncoder.encode(image)

        let files = try ReferenceView.write(image, storedAs: stored, name: "E-ALPHA-1 edge/apple-m", to: directory)

        #expect(files.view == directory.appendingPathComponent("E-ALPHA-1-edge-apple-m.view.json"))
        #expect(files.composites == [
            directory.appendingPathComponent("E-ALPHA-1-edge-apple-m.over-1E232B.png"),
            directory.appendingPathComponent("E-ALPHA-1-edge-apple-m.over-F3F2EE.png"),
        ])
        // The view and the two pictures, and no copy of the stored file.
        #expect(try Self.names(in: directory) == [
            "E-ALPHA-1-edge-apple-m.over-1E232B.png", "E-ALPHA-1-edge-apple-m.over-F3F2EE.png", "E-ALPHA-1-edge-apple-m.view.json",
        ])
        let written = try files.composites.map { [UInt8](try Data(contentsOf: $0)) }
        let pictures = try written.map { try PNGDecoder.decode($0) }
        #expect(pictures[0] == image.composited(over: Self.dark) && pictures[1] == image.composited(over: Self.light))
        #expect(pictures[0].isOpaque && pictures[1].isOpaque && pictures[0] != pictures[1])
        #expect(pictures[0][1, 0] == RGBA8(189, 189, 190) && pictures[1][1, 0] == RGBA8(249, 249, 247))
        #expect(pictures[0][2, 4] == Self.dark && pictures[1][2, 4] == Self.light && pictures[0][0, 0] == .white)

        let hashes = written.map { ReferenceView.sha256($0) }
        let reference = ReferenceView.sha256(stored)
        #expect(reference != hashes[0] && reference != hashes[1] && hashes[0] != hashes[1])
        let text = try String(contentsOf: files.view, encoding: .utf8)
        #expect(text == """
            {
              "composites": [
                {"background": "#1E232B", "file": "E-ALPHA-1-edge-apple-m.over-1E232B.png", "sha256": "\(hashes[0])"},
                {"background": "#F3F2EE", "file": "E-ALPHA-1-edge-apple-m.over-F3F2EE.png", "sha256": "\(hashes[1])"}
              ],
              "opaque": false,
              "reference_sha256": "\(reference)",
              "schema": "hearth.reference-view/1"
            }

            """)
        #expect(ReferenceView.schema == "hearth.reference-view/1")
        // The hash is of the file's bytes, as `shasum -a 256` prints it.
        #expect(ReferenceView.sha256([UInt8]()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(ReferenceView.sha256(Array("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test(.requiresGPU) func `E-GOLD-7 the composite is the engine's render of the image over that clear colour`() async throws {
        let image = try Self.ramp()
        let oneLevel = NearExactTolerance(typicalDelta: 1, typicalPerMille: 1000, maximumDelta: 1)
        for layout in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: layout.restrictions)
            try renderer.setTexture("reference", image: image)
            for background in ReviewBackground.declared {
                let rendered = try renderer.render(Self.frame(over: background.color), target: RenderTarget(width: 16, height: 16))
                // The single pass and the forced two-pass render, each seen to be the one it is named (E-PASS-2).
                #expect(renderer.counters.renderPasses == layout.passes, "\(background.label)")
                let result = try NearExact.compare(image.composited(over: background.color), rendered, tolerance: oneLevel)
                #expect(result.passed, "\(background.label) in \(layout.passes): largest difference \(result.maximumDelta)")
                #expect(rendered.isOpaque)
            }
        }
    }

    /// Every alpha of a 17-step ramp against three colour ramps, premultiplied as a page is.
    static func ramp() throws -> PixelImage {
        try expectedImage(width: 16, height: 16) { x, y in
            RGBA8(UInt8(x * 17), UInt8(y * 17), UInt8(255 - x * 17), UInt8((x + y) % 16 * 17)).premultiplied()
        }
    }

    static func frame(over background: RGBA8) -> FrameDescription {
        FrameDescription(clearColor: background, quads: [Quad(x: 0, y: 0, width: 16, height: 16, texture: "reference", blend: .premultipliedOver)])
    }

    // MARK: unhappy

    @Test func `E-GOLD-7 a directory that cannot be written is a typed error`() throws {
        let directory = Self.directory("blocked")
        try? FileManager.default.removeItem(at: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data([1]).write(to: directory)  // a file where the directory should be
        for image in [try Self.edges(), try PixelImage(width: 1, height: 1, filledWith: .white)] {
            do {
                _ = try ReferenceView.write(image, storedAs: PNGEncoder.encode(image), name: "blocked", to: directory)
                Issue.record("writing into a file must fail")
            } catch GoldenError.artifactWriteFailed(let message) {
                #expect(message.hasPrefix(directory.path + ": "))
            }
        }
        #expect(try Data(contentsOf: directory) == Data([1]))
    }

    @Test func `E-GOLD-7 bytes that are not the encoding of the image are refused and nothing is written`() throws {
        let directory = Self.directory("mismatch")
        try? FileManager.default.removeItem(at: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = try Self.edges()
        let stored = PNGEncoder.encode(image)
        let solid = try PixelImage(width: 3, height: 5, filledWith: .white)
        var oneLevelOff = image
        oneLevelOff.set(x: 1, y: 1, to: RGBA8(187, 188, 188, 128))
        // A stored reference is the premultiplied readback, encoded (HE-66, Owner decision): nothing else is it.
        let wrong: [(what: String, bytes: [UInt8])] = [
            ("another image", PNGEncoder.encode(solid)),
            ("one channel of one pixel", PNGEncoder.encode(oneLevelOff)),
            ("the straight-alpha view", PNGEncoder.encode(image.unpremultiplied())),
            ("a composite", PNGEncoder.encode(image.composited(over: Self.dark))),
            ("one byte more", stored + [0]),
            ("one byte fewer", Array(stored.dropLast())),
            ("the last byte changed", Array(stored.dropLast()) + [stored[stored.count - 1] ^ 1]),
            ("nothing", []),
        ]
        let encoded = ReferenceView.sha256(stored)
        for (what, bytes) in wrong {
            #expect(bytes != stored, "\(what)")
            #expect(throws: GoldenError.referenceMismatch(stored: ReferenceView.sha256(bytes), encoded: encoded), "\(what)") {
                try ReferenceView.write(image, storedAs: bytes, name: "mismatch", to: directory)
            }
        }
        // An opaque image is held to its bytes as well: its view would stage the stored file itself.
        #expect(throws: GoldenError.referenceMismatch(stored: encoded, encoded: ReferenceView.sha256(PNGEncoder.encode(solid)))) {
            try ReferenceView.write(solid, storedAs: stored, name: "mismatch", to: directory)
        }
        // Refused before anything is created.
        #expect(!FileManager.default.fileExists(atPath: directory.path))

        // The control: the image's own encoding, as an array or as a file's `Data`, is written.
        let files = try ReferenceView.write(image, storedAs: stored, name: "mismatch", to: directory)
        #expect(files.composites.count == 2)
        #expect(try String(contentsOf: files.view, encoding: .utf8).contains("\"reference_sha256\": \"\(encoded)\""))
        #expect(try ReferenceView.write(image, storedAs: Data(stored), name: "mismatch", to: directory) == files)
    }

    // MARK: edge

    @Test func `E-GOLD-7 alpha 255 gives the pixel and alpha 0 the background`() {
        var changedWhenOpaque = [RGBA8]()
        var notTheBackground = [RGBA8]()
        for value in UInt8.min...UInt8.max {
            let color = RGBA8(value, 255 - value, value / 2)
            for background in [Self.dark, Self.light, .black, .white, .magenta, .clear] where color.composited(over: background) != color {
                changedWhenOpaque.append(color)
            }
            if RGBA8.clear.composited(over: color) != color {
                notTheBackground.append(color)
            }
        }
        #expect(changedWhenOpaque.isEmpty && notTheBackground.isEmpty)
        #expect(RGBA8.clear.composited(over: Self.dark) == Self.dark && RGBA8.clear.composited(over: Self.light) == Self.light)
        // One level short of opaque, a bright pixel rounds to one colour over both backgrounds: the two composites
        // of an image may be the same bytes, which is why `stage` holds their files apart and not their hashes.
        let nearlyOpaque = RGBA8(250, 250, 250, 254)
        #expect(nearlyOpaque.composited(over: Self.dark) == RGBA8(250, 250, 250))
        #expect(nearlyOpaque.composited(over: Self.light) == RGBA8(250, 250, 250))

        // Coverage: opaque over an opaque background at every alpha, the pixel's own over a clear one.
        var notOpaque = [UInt8]()
        var notItsOwn = [UInt8]()
        for alpha in UInt8.min...UInt8.max {
            let pixel = RGBA8(0, 0, 0, alpha)
            if pixel.composited(over: Self.dark).a != 255 || pixel.composited(over: .white).a != 255 {
                notOpaque.append(alpha)
            }
            if pixel.composited(over: .clear).a != alpha {
                notItsOwn.append(alpha)
            }
        }
        #expect(notOpaque.isEmpty && notItsOwn.isEmpty)
        #expect(Self.halfWhite.composited(over: .clear) == Self.halfWhite)
        // Half over half covers three quarters: a + (1 - a) a.
        #expect(Self.halfWhite.composited(over: RGBA8(0, 0, 0, 128)).a == 192)
    }

    @Test func `E-GOLD-7 an opaque image is its own composite and leaves the view file alone`() throws {
        let one = try PixelImage(width: 1, height: 1, filledWith: .white)
        #expect(one.isOpaque)
        #expect(try !PixelImage(width: 1, height: 1, filledWith: RGBA8(255, 255, 255, 254)).isOpaque)
        #expect(try !PixelImage(width: 1, height: 1, filledWith: .clear).isOpaque)
        let green = RGBA8(10, 200, 30)
        let opaque = try PixelImage(width: 3, height: 5, filledWith: green)
        #expect(opaque.isOpaque)
        for (x, y) in [(0, 0), (2, 4), (1, 2)] {
            var image = opaque
            image.set(x: x, y: y, to: RGBA8(10, 200, 30, 254))
            #expect(!image.isOpaque, "\(x),\(y)")
        }
        #expect(opaque.composited(over: Self.dark) == opaque && opaque.composited(over: Self.light) == opaque)

        let directory = Self.directory("opaque")
        try? FileManager.default.removeItem(at: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stored = PNGEncoder.encode(opaque)
        let files = try ReferenceView.write(opaque, storedAs: stored, name: "solid", to: directory)
        #expect(files == ReferenceViewFiles(view: directory.appendingPathComponent("solid.view.json"), composites: []))
        #expect(try Self.names(in: directory) == ["solid.view.json"])
        #expect(try String(contentsOf: files.view, encoding: .utf8) == """
            {
              "composites": [],
              "opaque": true,
              "reference_sha256": "\(ReferenceView.sha256(stored))",
              "schema": "hearth.reference-view/1"
            }

            """)
    }

    @Test func `E-GOLD-7 an image is composited pixel by pixel and two writes give the same bytes`() throws {
        let image = try Self.edges()
        for background in [Self.dark, Self.light] {
            let view = image.composited(over: background)
            #expect(view.width == 3 && view.height == 5)
            for y in 0..<5 {
                for x in 0..<3 {
                    #expect(view[x, y] == image[x, y]?.composited(over: background) && view[x, y] != nil)
                }
            }
        }
        let directory = Self.directory("twice")
        try? FileManager.default.removeItem(at: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stored = PNGEncoder.encode(image)
        // A name with nothing a file may hold falls back to the comparison's stem.
        let first = try ReferenceView.write(image, storedAs: stored, name: "", to: directory)
        #expect(first.view.lastPathComponent == "golden.view.json")
        #expect(first.composites.map(\.lastPathComponent) == ["golden.over-1E232B.png", "golden.over-F3F2EE.png"])
        let before = try ([first.view] + first.composites).map { try Data(contentsOf: $0) }
        let second = try ReferenceView.write(image, storedAs: stored, name: "", to: directory)
        #expect(second == first)
        #expect(try ([second.view] + second.composites).map { try Data(contentsOf: $0) } == before)
    }

    // MARK: properties

    @Test func `E-GOLD-7 compositing is monotonic channel-wise independent and opaque over an opaque background`() {
        var random = SplitMix64(seed: 66)
        for _ in 0..<2000 {
            let alpha = UInt8.random(in: 0...255, using: &random)
            let low = UInt8.random(in: 0...254, using: &random)
            let high = UInt8.random(in: (low + 1)...255, using: &random)
            let other = UInt8.random(in: 0...255, using: &random)
            let background = RGBA8(
                UInt8.random(in: 0...255, using: &random), UInt8.random(in: 0...255, using: &random),
                UInt8.random(in: 0...255, using: &random))
            let lower = RGBA8(low, other, high, alpha).composited(over: background)
            let higher = RGBA8(high, other, low, alpha).composited(over: background)
            #expect(lower.a == 255 && higher.a == 255)
            // More light in the source never gives less.
            #expect(lower.r <= higher.r && lower.b >= higher.b && lower.g == higher.g)
            // More light below never gives less, and nothing is darker than the source alone.
            let pixel = RGBA8(low, other, high, alpha)
            let onLow = pixel.composited(over: RGBA8(low, low, low))
            let onHigh = pixel.composited(over: RGBA8(high, high, high))
            #expect(onLow.r <= onHigh.r && onLow.g <= onHigh.g && onLow.b <= onHigh.b)
            #expect(lower.r >= low && lower.g >= other && lower.b >= high)
            // The channels do not touch each other.
            #expect(lower.r == RGBA8(low, 0, 0, alpha).composited(over: RGBA8(background.r, 255, 255)).r)
            #expect(lower.g == RGBA8(255, other, 255, alpha).composited(over: RGBA8(0, background.g, 0)).g)
            // The formula, to the rounding of one level.
            #expect(Self.largestDifference(lower, Self.expected(pixel, over: background)) <= 1)
        }
    }

    // MARK: negative controls

    @Test func `E-GOLD-7 control a viewer blending encoded values shows 109 and 143 where the engine draws 189`() {
        let engine = Self.halfWhite.composited(over: Self.dark)
        #expect(engine == RGBA8(189, 189, 190))

        // The stored file as it is: the viewer multiplies by alpha a second time, and in encoded values.
        let stored = Self.blendedEncoded(Self.halfWhite, over: Self.dark)
        #expect(stored == RGBA8(109, 112, 116))
        #expect(Self.largestDifference(stored, engine) > 2)
        // Its straight-alpha view (E-GOLD-3) is closer and still not what the engine draws.
        #expect(Self.halfWhite.unpremultiplied() == RGBA8(255, 255, 255, 128))
        let straight = Self.blendedEncoded(Self.halfWhite.unpremultiplied(), over: Self.dark)
        #expect(straight == RGBA8(143, 145, 149))
        #expect(Self.largestDifference(straight, engine) > 2)
        // The composite has no alpha left to blend: the same viewer shows it as it is, on any page.
        #expect(Self.blendedEncoded(engine, over: Self.dark) == engine && Self.blendedEncoded(engine, over: .white) == engine)

        // The same over the light background, with a half-transparent black.
        let halfBlack = RGBA8(0, 0, 0, 128)
        let drawn = halfBlack.composited(over: Self.light)
        #expect(drawn == RGBA8(178, 177, 174))
        #expect(Self.blendedEncoded(halfBlack, over: Self.light) == RGBA8(121, 121, 119))
        #expect(Self.largestDifference(Self.blendedEncoded(halfBlack, over: Self.light), drawn) > 2)
        #expect(Self.blendedEncoded(drawn, over: Self.light) == drawn)
    }

    @Test(.requiresGPU) func `E-GOLD-7 control the composite of encoded values is not the engine's render`() async throws {
        let image = try Self.ramp()
        let oneLevel = NearExactTolerance(typicalDelta: 1, typicalPerMille: 1000, maximumDelta: 1)
        // On the single pass and against the forced two-pass render (D22 rule 3): the positive comparison is made
        // on both, so the broken blend is held against both (HE-82).
        for layout in bothPassLayouts {
            let renderer = try await HarnessGPU.makeRenderer(restrictions: layout.restrictions)
            try renderer.setTexture("reference", image: image)
            for background in ReviewBackground.declared {
                let rendered = try renderer.render(Self.frame(over: background.color), target: RenderTarget(width: 16, height: 16))
                #expect(renderer.counters.renderPasses == layout.passes, "\(background.label)")
                // The control differs in the space of the blend alone; the happy comparison is made beside it.
                let control = try GoldenCheck.control(
                    try Self.overEncoded(image, background.color), against: rendered, tier: .nearExact(oneLevel),
                    breaking: "premultiplied over on the encoded bytes")
                #expect(control.passed, "\(background.label) in \(layout.passes): \(control.summary)")
                #expect(try NearExact.compare(image.composited(over: background.color), rendered, tolerance: oneLevel).passed)
            }
        }
    }
}

#if os(macOS)
/// E-GOLD-7 across the seam: the harness writes a view, `scripts/references.py` stages it. The script finds its
/// repository from its own path, so a copy of it in a throwaway repository acts on that one and on nothing else.
@Suite struct ReferenceStagingTests {
    static let references = "Tests/HearthEngineTests/References/apple-m"
    static let views = ReferenceStore.viewFolder

    /// A candidate in `checkout`: the stored file and its view as the harness records them (`ReferenceStore.record`,
    /// E-GOLD-8), and its manifest entry.
    static func candidate(_ variant: String, _ image: PixelImage, in checkout: ScratchCheckout) throws -> [String: String] {
        let name = "E-ALPHA-1-\(variant)"
        let stored = try ReferenceStore(repository: checkout.root, folder: references).record(image, name: name)
        return [
            "path": "\(references)/\(stored.file.lastPathComponent)", "catalogue_id": "E-ALPHA-1", "variant": variant,
            "gpu_family": "apple-m", "intent": "A soft edge without a halo.", "view": "\(views)/\(stored.view.view.lastPathComponent)",
        ]
    }

    static func edge() throws -> PixelImage {
        var image = try PixelImage(width: 2, height: 2, filledWith: .clear)
        image.set(x: 0, y: 0, to: ReferenceViewTests.halfWhite)
        image.set(x: 1, y: 1, to: .white)
        return image
    }

    @Test func `E-GOLD-7 what the harness writes is what stage uploads and rows label`() throws {
        let checkout = try ScratchCheckout("stage")
        defer { checkout.remove() }
        let edge = try Self.edge()
        let solid = try PixelImage(width: 2, height: 2, filledWith: RGBA8(10, 200, 30))
        let manifest = try checkout.writeJSON(".build/manifest.json", [
            try Self.candidate("edge", edge, in: checkout), try Self.candidate("solid", solid, in: checkout),
        ])
        let staged = checkout.root.appendingPathComponent(".build/staged")

        let result = try checkout.references(["stage", "--ticket", "7", "--base", "main", "--manifest", manifest.path, "--out", staged.path])

        #expect(result.code == 0, "\(result.output)")
        // The staging report `rows` takes its hashes from (HE-81) lies beside the manifest.
        #expect(FileManager.default.fileExists(atPath: checkout.root.appendingPathComponent(".build/manifest.staged.json").path))
        let plan = try #require(try JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [[String: Any]])
        try #require(plan.count == 2)
        #expect(plan.map { $0["id"] as? String } == ["HE-7-E-ALPHA-1-edge", "HE-7-E-ALPHA-1-solid"])

        // The partly transparent candidate: the two composites, labelled; the hash is the stored file's.
        let uploads = try #require(plan[0]["uploads"] as? [String: String])
        #expect(uploads.keys.sorted() == ["reference_light_url", "reference_url"])
        let overDark = [UInt8](try Data(contentsOf: URL(fileURLWithPath: try #require(uploads["reference_url"]))))
        let overLight = [UInt8](try Data(contentsOf: URL(fileURLWithPath: try #require(uploads["reference_light_url"]))))
        #expect(try PNGDecoder.decode(overDark) == edge.composited(over: ReviewBackground.dark.color))
        #expect(try PNGDecoder.decode(overLight) == edge.composited(over: ReviewBackground.light.color))
        #expect(try PNGDecoder.decode(overDark)[0, 0] == RGBA8(189, 189, 190))
        #expect(plan[0]["labels"] as? [String: String] == [
            "reference_label": ReviewBackground.dark.label, "reference_light_label": ReviewBackground.light.label,
        ])
        let storedHash = ReferenceView.sha256(PNGEncoder.encode(edge))
        #expect(plan[0]["sha256"] as? String == storedHash)
        #expect(storedHash != ReferenceView.sha256(overDark) && storedHash != ReferenceView.sha256(overLight))

        // The opaque candidate: the stored file, byte for byte, and no label.
        let solidUploads = try #require(plan[1]["uploads"] as? [String: String])
        #expect(solidUploads.keys.sorted() == ["reference_url"])
        #expect([UInt8](try Data(contentsOf: URL(fileURLWithPath: try #require(solidUploads["reference_url"])))) == PNGEncoder.encode(solid))
        #expect(plan[1]["labels"] as? [String: String] == [:])

        // The URLs file names the staging run its uploads came from, as the report names it (HE-87).
        let run = try Self.stagingRun(in: checkout)
        #expect(run.count == 64 && run.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        let urlFile = try checkout.writeJSON(".build/urls.json", try Self.urls(for: plan, run: run))
        let listed = try checkout.references([
            "rows", "--ticket", "7", "--round", "1", "--manifest", manifest.path, "--urls", urlFile.path, "--now", "2026-12-02T09:00:00Z",
        ])
        #expect(listed.code == 0, "\(listed.output)")
        let rows = try #require(try JSONSerialization.jsonObject(with: Data(listed.output.utf8)) as? [[String: Any]])
        try #require(rows.count == 2)
        #expect(rows[0]["reference_label"] as? String == "over #1E232B" && rows[0]["reference_light_label"] as? String == "over #F3F2EE")
        #expect(rows[0]["reference_light_url"] as? String == "https://example.invalid/HE-7-E-ALPHA-1-edge/reference_light_url")
        #expect(rows[0]["sha256"] as? String == storedHash && rows[0]["status"] as? String == "in_review")
        #expect(rows[0]["path"] as? String == "\(Self.references)/E-ALPHA-1-edge.png")
        #expect(rows[1]["reference_label"] == nil && rows[1]["reference_light_url"] == nil)
        #expect(rows[1]["sha256"] as? String == ReferenceView.sha256(PNGEncoder.encode(solid)))
    }

    /// The staging run `stage` wrote into the report beside `.build/manifest.json`.
    static func stagingRun(in checkout: ScratchCheckout) throws -> String {
        let data = try Data(contentsOf: checkout.root.appendingPathComponent(".build/manifest.staged.json"))
        let report = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(report["staging_run"] as? String)
    }

    /// A URLs file for what `stage` printed: one URL per staged field, and the staging run when one is given.
    static func urls(for plan: [[String: Any]], run: String?) throws -> [String: Any] {
        var urls = [String: Any]()
        for entry in plan {
            let id = try #require(entry["id"] as? String)
            let fields = try #require(entry["uploads"] as? [String: String]).keys
            urls[id] = Dictionary(uniqueKeysWithValues: fields.map { ($0, "https://example.invalid/\(id)/\($0)") })
        }
        urls["staging_run"] = run
        return urls
    }

    /// HE-87: image A is staged and its uploads get URLs; image B is then recorded under the same name and staged.
    /// The report and the checkout agree on B, so only the staging run holds A's URLs file off B's row.
    @Test func `E-GOLD-7 rows refuses the URLs of an earlier staging and a URLs file without its staging run`() throws {
        let checkout = try ScratchCheckout("restaged")
        defer { checkout.remove() }
        let staged = checkout.root.appendingPathComponent(".build/staged")
        func stage(_ image: PixelImage) throws -> (plan: [[String: Any]], run: String) {
            let manifest = try checkout.writeJSON(".build/manifest.json", [try Self.candidate("solid", image, in: checkout)])
            let result = try checkout.references(["stage", "--ticket", "7", "--base", "main", "--manifest", manifest.path, "--out", staged.path])
            try #require(result.code == 0, "\(result.output)")
            let plan = try #require(try JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [[String: Any]])
            return (plan, try Self.stagingRun(in: checkout))
        }
        func rows(_ urls: [String: Any]) throws -> (code: Int32, output: String) {
            let file = try checkout.writeJSON(".build/urls.json", urls)
            return try checkout.references([
                "rows", "--ticket", "7", "--round", "1", "--manifest", checkout.root.appendingPathComponent(".build/manifest.json").path,
                "--urls", file.path, "--now", "2026-12-03T09:00:00Z",
            ])
        }

        let first = try PixelImage(width: 2, height: 2, filledWith: RGBA8(10, 200, 30))
        let second = try PixelImage(width: 2, height: 2, filledWith: RGBA8(200, 10, 30))
        let a = try stage(first)
        let urlsOfA = try Self.urls(for: a.plan, run: a.run)
        #expect(try rows(urlsOfA).code == 0)

        let b = try stage(second)
        #expect(a.run != b.run)
        let stale = try rows(urlsOfA)
        #expect(stale.code == 2)
        #expect(stale.output == "references: the urls are of staging run \(a.run), and this manifest was staged as run \(b.run); "
            + "upload what stage laid out and write the URLs again\n")

        // A URLs file written the way it was before HE-87, without the run, is refused too.
        let unnamed = try rows(try Self.urls(for: b.plan, run: nil))
        #expect(unnamed.code == 2)
        #expect(unnamed.output == "references: the urls name no staging run (staging_run, as the staging report names it)\n")

        // The control: the URLs of the second staging give the second image's row.
        let listed = try rows(try Self.urls(for: b.plan, run: b.run))
        #expect(listed.code == 0, "\(listed.output)")
        let made = try #require(try JSONSerialization.jsonObject(with: Data(listed.output.utf8)) as? [[String: Any]])
        #expect(made.count == 1 && made.first?["sha256"] as? String == ReferenceView.sha256(PNGEncoder.encode(second)))

        // The same bytes staged again are the same run: the first image back, and its first URLs file holds.
        #expect(try stage(first).run == a.run)
        #expect(try rows(urlsOfA).code == 0)
    }

    @Test func `E-GOLD-7 a view made for other bytes is refused by stage and nothing is copied`() throws {
        let checkout = try ScratchCheckout("refused")
        defer { checkout.remove() }
        let edge = try Self.edge()
        let other = try PixelImage(width: 2, height: 2, filledWith: .clear)
        let staged = checkout.root.appendingPathComponent(".build/staged")
        func stage(_ entries: [[String: String]]) throws -> (code: Int32, output: String) {
            let manifest = try checkout.writeJSON(".build/manifest.json", entries)
            return try checkout.references(["stage", "--ticket", "7", "--base", "main", "--manifest", manifest.path, "--out", staged.path])
        }

        // The stored file replaced after its view was written (the harness writes no view for other bytes), for a
        // second entry: the first is good and is not copied either.
        let good = try Self.candidate("solid", try PixelImage(width: 1, height: 1, filledWith: .white), in: checkout)
        let mismatched = try Self.candidate("edge", edge, in: checkout)
        try checkout.write("\(Self.references)/E-ALPHA-1-edge.png", Data(PNGEncoder.encode(other)))
        let refused = try stage([good, mismatched])
        #expect(refused.code == 2)
        #expect(refused.output == "references: manifest entry 1: view: made for another image (reference_sha256)\n")
        #expect(!FileManager.default.fileExists(atPath: staged.path))

        // No view named: the stored file of a partly transparent reference never goes out alone.
        var bare = try Self.candidate("edge", edge, in: checkout)
        bare["view"] = nil
        let unnamed = try stage([bare])
        #expect(unnamed.code == 2)
        #expect(unnamed.output == "references: manifest entry 0: view: no view file named (ReferenceStore in the harness writes one)\n")
        #expect(!FileManager.default.fileExists(atPath: staged.path))

        // A composite changed after the view was written.
        let entry = try Self.candidate("edge", edge, in: checkout)
        try checkout.write("\(Self.views)/E-ALPHA-1-edge.over-F3F2EE.png", Data(PNGEncoder.encode(edge)))
        let altered = try stage([entry])
        #expect(altered.code == 2)
        #expect(altered.output == "references: manifest entry 0: view: composite E-ALPHA-1-edge.over-F3F2EE.png: "
            + "not the file the view was written with (sha256)\n")
        #expect(!FileManager.default.fileExists(atPath: staged.path))

        // The control: the same entry with its view written again is staged.
        #expect(try stage([try Self.candidate("edge", edge, in: checkout)]).code == 0)
        #expect(FileManager.default.fileExists(atPath: staged.appendingPathComponent("HE-7-E-ALPHA-1-edge.reference-light.png").path))
    }
}

/// A throwaway repository holding a copy of `scripts/references.py` and one commit, `main`.
struct ScratchCheckout {
    let root: URL

    init(_ name: String) throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("hearth-checkout-\(name)-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.removeItem(at: root)
        try write("scripts/references.py", try Data(contentsOf: Repo.root.appendingPathComponent("scripts/references.py")))
        try git([["init", "-q", "-b", "main"]])
        try commit("base")
    }

    /// Commits everything in the checkout on `main`: what `--base main` then compares against.
    func commit(_ message: String) throws {
        try git([["add", "-A"], ["commit", "-q", "-m", message]])
    }

    private func git(_ commands: [[String]]) throws {
        // Nothing of this machine's git setup takes part.
        let git = ["git", "-C", root.path, "-c", "user.email=t@t", "-c", "user.name=t", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"]
        for arguments in commands {
            let result = try run(git + arguments)
            guard result.code == 0 else { throw Failed(description: "git \(arguments.joined(separator: " ")): \(result.output)") }
        }
    }

    struct Failed: Error, CustomStringConvertible {
        let description: String
    }

    @discardableResult
    func write(_ path: String, _ data: Data) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    func writeJSON(_ path: String, _ value: Any) throws -> URL {
        try write(path, try JSONSerialization.data(withJSONObject: value))
    }

    /// Runs this checkout's copy of the script with `python3 -I`.
    func references(_ arguments: [String]) throws -> (code: Int32, output: String) {
        try run(["python3", "-I", root.appendingPathComponent("scripts/references.py").path] + arguments)
    }

    func run(_ command: [String]) throws -> (code: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = command
        process.currentDirectoryURL = root
        // No user or system git configuration: a child started beside 500 tests reads nothing it can wait on
        // (a credential helper, an fsmonitor, an include on another volume).
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        process.environment = environment
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}
#endif
