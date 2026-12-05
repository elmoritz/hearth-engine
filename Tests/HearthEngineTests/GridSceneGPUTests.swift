#if os(macOS)
import Foundation
import Testing

@testable import HearthEngine
@testable import HearthHarness

/// E-GOLD-9: the grid scenes of the catalogue (HE-106) against their stored references, one per test projection
/// in the folder of this GPU's family, and against the composite computed here, which is the judge that needs
/// no reference (test rule 4). The references are candidates until the owner approves them.
@Suite struct GridSceneGPUTests {
    /// Where grid (0, 0, 0) lies in each scene's target, written out again here.
    static func origin(_ projection: CorpusProjection) -> (x: Int, y: Int) {
        switch projection {
        case .diamond48x28: (64, 30)
        case .diamond2to1: (80, 32)
        case .orthogonal: (16, 48)
        }
    }

    /// The boxes rear first, as the view depth orders them on every test projection: the hut behind the wall,
    /// the wall, the hut in front of it, the hut on the 2x2's far diagonal, the 2x2, the hut in front of it.
    /// Each with the colour of its top, written out again here: orange, sky blue, vermillion, bluish green,
    /// reddish purple and blue of the Okabe-Ito palette.
    static let rearFirst: [(i: Int, j: Int, footprint: (i: Int, j: Int), height: Int, hue: RGBA8)] = [
        (0, 0, (1, 1), 1, RGBA8(230, 159, 0)), (1, 0, (1, 3), 2, RGBA8(86, 180, 233)), (2, 1, (1, 1), 1, RGBA8(213, 94, 0)),
        (2, 2, (1, 1), 1, RGBA8(0, 158, 115)), (3, 3, (2, 2), 1, RGBA8(204, 121, 167)), (5, 5, (1, 1), 1, RGBA8(0, 114, 178)),
    ]

    /// A box's four colours from the colour of its top, by hand: the sides at three quarters and at half of it
    /// and the edge at a quarter, each channel rounded down.
    static func paint(_ hue: RGBA8) -> BoxPaint {
        BoxPaint(
            top: hue, sideI: RGBA8(UInt8(Int(hue.r) * 3 / 4), UInt8(Int(hue.g) * 3 / 4), UInt8(Int(hue.b) * 3 / 4)),
            sideJ: RGBA8(hue.r / 2, hue.g / 2, hue.b / 2), edge: RGBA8(hue.r / 4, hue.g / 4, hue.b / 4))
    }

    static let ground = RGBA8(24, 32, 56)
    static let line = RGBA8(44, 56, 88)

    /// Whether the ground has a lattice line at pixel (`x`, `y`) of `projection`'s scene, from the projections'
    /// numbers written out again. On the orthogonal grid a line is every 32nd column and row from the origin.
    /// On a diamond of half-tile (a, b) the pixel centre, doubled and taken from the origin, is (dx, dy); it
    /// lies `b dx + a dy` from the line of `i` 0 and `a dy - b dx` from the line of `j` 0, the lines repeat
    /// every `4ab`, and one pixel down a column is `2a`: so a line is one pixel thick in every column.
    static func onLine(_ projection: CorpusProjection, x: Int, y: Int) -> Bool {
        let origin = origin(projection)
        func remainder(_ value: Int, _ period: Int) -> Int { (value % period + period) % period }
        if projection == .orthogonal {
            return remainder(x - origin.x, 32) == 0 || remainder(y - origin.y, 32) == 0
        }
        let (a, b) = projection == .diamond48x28 ? (24, 14) : (32, 16)
        let (dx, dy) = (2 * (x - origin.x) + 1, 2 * (y - origin.y) + 1)
        return remainder(b * dx + a * dy, 4 * a * b) < 2 * a || remainder(a * dy - b * dx, 4 * a * b) < 2 * a
    }

    static func name(_ projection: CorpusProjection) -> String {
        EngineReference.gridName(projection)
    }

    /// The scene at a whole second, 0 to 3, laid out pixel by pixel: the ground with its lattice lines, every
    /// box image with its ground corner on its grid point, in `rearFirst`'s order, and the marker half a tile
    /// further along `i` each second. The positions are sums of the corpus's integer vectors; nothing of the
    /// engine's projection is asked.
    ///
    /// The marker is drawn over the hut it starts beside (at second 0 it stands on that hut's corner, on both
    /// kinds of grid) and touches no other box, so its place after the fourth box is its place at every second.
    /// The ground's lines are under everything whichever way the boxes are laid: they are in a band of their own.
    static func composite(_ projection: CorpusProjection, second: Int, reversed: Bool = false) throws -> PixelImage {
        let scene = try HarnessScene.grid(projection)
        let (origin, i, j) = (origin(projection), projection.axisI, projection.axisJ)
        var layers = [(image: PixelImage, x: Int, y: Int)]()
        for box in rearFirst {
            let drawn = try SyntheticCorpus.box(footprint: box.footprint, height: box.height, projection: projection, paint: paint(box.hue))
            layers.append((drawn.image, origin.x + box.i * i.x + box.j * j.x - drawn.anchorX, origin.y + box.i * i.y + box.j * j.y - drawn.anchorY))
        }
        // The marker: 8 by 8, standing on (3 + second / 2, 2). Half a tile is a whole pixel on every projection.
        let halves = 6 + second
        let marker = try PixelImage(width: 8, height: 8, filledWith: RGBA8(255, 220, 60))
        layers.insert((marker, origin.x + halves * i.x / 2 + 2 * j.x - 4, origin.y + halves * i.y / 2 + 2 * j.y - 8), at: 4)
        if reversed { layers.reverse() }
        var image = try PixelImage(width: scene.target.width, height: scene.target.height, filledWith: ground)
        for y in 0..<image.height {
            for x in 0..<image.width where onLine(projection, x: x, y: y) {
                image.set(x: x, y: y, to: line)
            }
        }
        for layer in layers {
            for y in 0..<layer.image.height {
                for x in 0..<layer.image.width {
                    if let pixel = layer.image[x, y], pixel != .clear {
                        image.set(x: layer.x + x, y: layer.y + y, to: pixel)
                    }
                }
            }
        }
        return image
    }

    static func renderer(_ scene: HarnessScene, _ restrictions: GPURestrictions = .none) async throws -> OffscreenRenderer {
        let renderer = try await HarnessGPU.makeRenderer(restrictions: restrictions)
        try scene.load(into: renderer)
        return renderer
    }

    /// The stored reference of `projection`'s scene on this renderer's GPU family.
    static func stored(_ projection: CorpusProjection, _ renderer: OffscreenRenderer) throws -> PixelImage {
        try EngineReference.store(deviceName: renderer.deviceName).read(name: name(projection))
    }

    /// The sprites of the frame at time 0 by their place in it, rear first: `rearFirst` with the marker (sprite
    /// 0) after the fourth box. The ground (sprite 7) is not among them: its band keeps it under any depth.
    static let drawnRearFirst = [6, 5, 4, 3, 0, 2, 1]

    /// The scene's frame at time 0 with every depth written out the wrong way round: the nearest drawn first.
    static func reversed(_ frame: FrameDescription) -> FrameDescription {
        var frame = frame
        for (place, index) in drawnRearFirst.enumerated() {
            frame.sprites[index].order?.depth = -Float(place)
        }
        return frame
    }

    // MARK: happy

    @Test(.requiresGPU) func `E-GOLD-9 each grid scene matches its stored reference within its budget`() async throws {
        let directory = try ReportFixtures.directory("grid-golden")
        defer { try? FileManager.default.removeItem(at: directory) }
        var stores = [ReferenceStore]()
        for projection in CorpusProjection.allCases {
            let scene = try HarnessScene.grid(projection)
            // The reference path: the single pass on a real GPU. Only its render is ever recorded.
            let single = try await Self.renderer(scene)
            let image = try scene.render(at: .zero, with: single)
            #expect(single.counters.renderPasses == 1 && single.capabilities.passLayout == .singlePass, "\(projection)")
            #expect(scene.budget.holds(single.counters), "\(projection): \(single.counters)")
            #expect(single.counters.draws == 2 && single.counters.instances == 8 && single.counters.textureBinds == 7)

            let store = try EngineReference.store(deviceName: single.deviceName)
            let reference: PixelImage
            switch try EngineReference.resolve(name: Self.name(projection), candidate: image, in: store) {
            case .recorded(let candidate):
                Issue.record("\(candidate.file.path) was missing and is recorded as a candidate: a reference recorded in a run is not a pass of that run")
                continue
            case .stored(let stored, let file):
                reference = stored
                // Its view is there for the gallery, made from the stored bytes.
                let view = try String(contentsOf: file.view.view, encoding: .utf8)
                #expect(view.contains("\"reference_sha256\": \"\(file.sha256)\""), "\(projection)")
                #expect(file.view.view == store.views.appendingPathComponent("E-GOLD-9-grid-\(projection.rawValue).view.json"))
                // The file lies in the folder of this GPU's family.
                let family = try GPUFamily(deviceName: single.deviceName).name
                let path = "Tests/HearthEngineTests/References/\(family)/E-GOLD-9-grid-\(projection.rawValue).png"
                #expect(file.file == Repo.root.appendingPathComponent(path))
                stores.append(store)
                // A reference that changed since the branch left main is shown to the owner beside the image it
                // replaces: the base's view and the difference map are written again, on this test's tier.
                if let difference = try EngineReference.baseDifference(
                    name: Self.name(projection), tier: .nearExact(.catalogue), base: Repo.bytesAtBase(path), in: store)
                {
                    let view = try String(contentsOf: difference.view.view, encoding: .utf8)
                    #expect(view.contains("\"candidate_sha256\": \"\(file.sha256)\"") && !view.contains("\"reference_sha256\": \"\(file.sha256)\""))
                    #expect(FileManager.default.fileExists(atPath: difference.diff.path))
                }
            }
            let outcome = try GoldenCheck.check(image, against: reference, tier: .nearExact(.catalogue), name: Self.name(projection), artifactDirectory: directory)
            #expect(outcome.passed, "\(projection): \(outcome.summary)")

            // The two-pass fallback against the same file (the reference is never recorded from it).
            let fallback = try await Self.renderer(scene, .floor)
            let second = try scene.render(at: .zero, with: fallback)
            #expect(fallback.counters.renderPasses == 2 && scene.budget.holds(fallback.counters), "\(projection): \(fallback.counters)")
            let other = try GoldenCheck.check(second, against: reference, tier: .nearExact(.catalogue), name: Self.name(projection) + " two-pass", artifactDirectory: directory)
            #expect(other.passed, "\(projection) two-pass: \(other.summary)")
        }
        // With all three stored, their annotated companions are written again from the stored files: build
        // products for the review gallery, compared by nothing.
        if stores.count == CorpusProjection.allCases.count, let store = stores.first {
            let sheets = try EngineReference.writeGridSheets(in: store)
            #expect(sheets.map(\.lastPathComponent) == CorpusProjection.allCases.map { "E-GOLD-9-grid-\($0.rawValue).annotated.png" })
        }
    }

    @Test(.requiresGPU) func `E-GOLD-9 each grid scene equals the composite computed in the test`() async throws {
        for (restrictions, passes) in bothPassLayouts {
            for projection in CorpusProjection.allCases {
                let scene = try HarnessScene.grid(projection)
                let renderer = try await Self.renderer(scene, restrictions)
                for second in 0...3 {
                    let image = try scene.render(at: EngineTime(seconds: Double(second)), with: renderer)
                    let expected = try Self.composite(projection, second: second)
                    #expect(try matchesExactly(image, expected), "\(projection) at \(second) on \(passes) passes")
                    #expect(image.sha256 == expected.sha256)
                    #expect(renderer.counters.renderPasses == passes)
                }
                // A whole walk later the picture is the first again.
                #expect(try scene.render(at: EngineTime(seconds: 4), with: renderer) == (try Self.composite(projection, second: 0)))
            }
        }
    }

    // MARK: controls

    @Test(.requiresGPU) func `E-GOLD-9 control with grid placement off the scene does not match its reference`() async throws {
        var broken = RenderOptions()
        broken.controls.gridPlacement = false
        for projection in CorpusProjection.allCases {
            let scene = try HarnessScene.grid(projection)
            let renderer = try await Self.renderer(scene)
            let reference = try Self.stored(projection, renderer)
            let unplaced = try renderer.render(scene.frame(.zero), target: scene.target, options: broken)
            let control = try GoldenCheck.control(unplaced, against: reference, tier: .nearExact(.catalogue), breaking: "grid placement off")
            #expect(control.passed, "\(projection): \(control.summary)")
            #expect(try !matchesExactly(unplaced, try Self.composite(projection, second: 0)))
            // The control differs from the happy case in the placement alone.
            let placed = try GoldenCheck.check(
                try scene.render(at: .zero, with: renderer), against: reference, tier: .nearExact(.catalogue), name: "control",
                artifactDirectory: FileManager.default.temporaryDirectory)
            #expect(placed.passed)
        }
    }

    @Test(.requiresGPU) func `E-GOLD-9 control drawn in the reverse depth order the scene does not match its reference`() async throws {
        for projection in CorpusProjection.allCases {
            let scene = try HarnessScene.grid(projection)
            let renderer = try await Self.renderer(scene)
            let reference = try Self.stored(projection, renderer)
            let backward = try renderer.render(Self.reversed(scene.frame(.zero)), target: scene.target)
            let control = try GoldenCheck.control(backward, against: reference, tier: .nearExact(.catalogue), breaking: "the depths written the wrong way round")
            #expect(control.passed, "\(projection): \(control.summary)")
            // It is the same boxes at the same places, the rear ones on top: the composite laid the other way.
            #expect(try matchesExactly(backward, try Self.composite(projection, second: 0, reversed: true)), "\(projection)")
            #expect(try Self.composite(projection, second: 0, reversed: true) != Self.composite(projection, second: 0))
        }
    }

    @Test(.requiresGPU) func `E-GOLD-9 control at another time the scene does not match its reference`() async throws {
        for projection in CorpusProjection.allCases {
            let scene = try HarnessScene.grid(projection)
            let renderer = try await Self.renderer(scene)
            let reference = try Self.stored(projection, renderer)
            for seconds in [0.5, 1, 3.9] {
                let later = try scene.render(at: EngineTime(seconds: seconds), with: renderer)
                let control = try GoldenCheck.control(later, against: reference, tier: .nearExact(.catalogue), breaking: "the marker \(seconds) s along its walk")
                #expect(control.passed, "\(projection) at \(seconds): \(control.summary)")
            }
            // One scene's render is not held to another's reference: they are not of one size.
            let other = try Self.stored(projection == .orthogonal ? .diamond2to1 : .orthogonal, renderer)
            #expect(throws: GoldenError.self) {
                try GoldenCheck.control(try scene.render(at: .zero, with: renderer), against: other, tier: .nearExact(.catalogue), breaking: "another projection")
            }
        }
    }

    // MARK: without a device

    @Test func `E-GOLD-9 a reference that is missing is recorded as a candidate and is not a pass`() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("hearth-grid-reference-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.removeItem(at: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let image = try Self.composite(.orthogonal, second: 0)
        let name = Self.name(.orthogonal)

        // A GPU without a family, and a family without a folder: a typed error, and nothing is written.
        #expect(throws: GoldenError.unknownGPUFamily("Apple iOS simulator GPU")) { try EngineReference.store(deviceName: "Apple iOS simulator GPU", repository: root) }
        #expect(throws: GoldenError.referenceFolderMissing("Tests/HearthEngineTests/References/apple-m1")) {
            try EngineReference.store(deviceName: "Apple M1 Pro", repository: root)
        }
        #expect(!FileManager.default.fileExists(atPath: root.path))

        // The folder made by hand and still empty: the candidate is recorded, with its view, and said to be new.
        let folder = root.appendingPathComponent("Tests/HearthEngineTests/References/apple-m1")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = try EngineReference.store(deviceName: "Apple M1 Pro", repository: root)
        guard case .recorded(let candidate) = try EngineReference.resolve(name: name, candidate: image, in: store) else {
            Issue.record("a missing reference was not recorded")
            return
        }
        #expect(candidate.file == folder.appendingPathComponent("E-GOLD-9-grid-orthogonal.png"))
        #expect([UInt8](try Data(contentsOf: candidate.file)) == PNGEncoder.encode(image))
        #expect(candidate.sha256 == ReferenceView.sha256(PNGEncoder.encode(image)))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["E-GOLD-9-grid-orthogonal.png"])
        // No approval record: recording approves nothing.
        #expect(!ReferenceApproval.status(of: candidate.file).isApproved)

        // The next run finds it: the stored image, its file and hash, and the view written again.
        try FileManager.default.removeItem(at: candidate.view.view)
        let other = try Self.composite(.orthogonal, second: 1)
        #expect(try EngineReference.resolve(name: name, candidate: other, in: store) == .stored(image, candidate))
        #expect(FileManager.default.fileExists(atPath: candidate.view.view.path))
        // What is stored is never replaced by a later render.
        #expect(try store.read(name: name) == image && image != other)
        // A stored file that is not a reference is an error, not a reason to record over it.
        try Data([1, 2, 3]).write(to: candidate.file)
        #expect(throws: GoldenError.self) { try EngineReference.resolve(name: name, candidate: other, in: store) }
        #expect(try Data(contentsOf: candidate.file) == Data([1, 2, 3]))
        // Evidence of a comparison is no reference's name.
        #expect(throws: GoldenError.evidenceName("E-GOLD-9-grid.actual")) { try EngineReference.resolve(name: "E-GOLD-9 grid.actual", candidate: image, in: store) }
    }

    @Test func `E-GOLD-9 the stored references are opaque of their scene's size and within the tier of the composite`() throws {
        let references = Repo.root.appendingPathComponent(ReferenceStore.engineFolder)
        let families = try FileManager.default.contentsOfDirectory(atPath: references.path).filter { !$0.hasPrefix(".") }.sorted()
        #expect(families.contains("apple-m1"))
        for family in families {
            let store = ReferenceStore(repository: Repo.root, folder: "\(ReferenceStore.engineFolder)/\(family)")
            var hashes = Set<String>()
            for projection in CorpusProjection.allCases {
                let scene = try HarnessScene.grid(projection)
                let stored = try store.read(name: Self.name(projection))
                #expect(stored.width == scene.target.width && stored.height == scene.target.height && stored.isOpaque, "\(family) \(projection)")
                hashes.insert(stored.sha256)
                // The judge that needs no GPU: the reference is the composite, within the tier it is compared on.
                let composite = try Self.composite(projection, second: 0)
                #expect(try NearExact.compare(stored, composite, tolerance: .catalogue).passed, "\(family) \(projection)")
                // And not the picture of another second, or of the boxes laid the other way.
                #expect(try !NearExact.compare(stored, try Self.composite(projection, second: 1), tolerance: .catalogue).passed)
                #expect(try !NearExact.compare(stored, try Self.composite(projection, second: 0, reversed: true), tolerance: .catalogue).passed)
            }
            #expect(hashes.count == 3, "\(family)")
        }
        // The composite itself: the ground in a corner, a lattice line where no box stands, the rear hut's own
        // colour on its top, the marker's colour.
        let onALine = [(40, 16), (48, 16), (208, 250)]
        for (index, projection) in CorpusProjection.allCases.enumerated() {
            let composite = try Self.composite(projection, second: 0)
            let origin = Self.origin(projection)
            #expect(composite[0, 0] == RGBA8(24, 32, 56) && !Self.onLine(projection, x: 0, y: 0), "\(projection)")
            // The line of `i` 0 a tile behind the origin on a diamond (the clear corner of the rear hut's
            // image); the seventh column line on the orthogonal grid, below the last box.
            #expect(composite[onALine[index].0, onALine[index].1] == RGBA8(44, 56, 88), "\(projection)")
            #expect(composite[origin.x + (projection == .orthogonal ? 16 : 0), origin.y - 4] == RGBA8(230, 159, 0), "\(projection)")
            let (i, j) = (projection.axisI, projection.axisJ)
            #expect(composite[origin.x + 3 * i.x + 2 * j.x, origin.y + 3 * i.y + 2 * j.y - 1] == RGBA8(255, 220, 60), "\(projection)")
            // The lines are faint and few: under a fifth of the ground, and never a box's colour.
            var lines = 0
            for y in 0..<composite.height {
                for x in 0..<composite.width where Self.onLine(projection, x: x, y: y) {
                    lines += 1
                }
            }
            #expect(lines > composite.width && lines * 5 < composite.width * composite.height, "\(projection): \(lines)")
        }
        // Every colour of the scene is its own: four per box, the marker, the ground and its lines.
        let colours = Self.rearFirst.flatMap { box -> [RGBA8] in
            let paint = Self.paint(box.hue)
            return [paint.top, paint.sideI, paint.sideJ, paint.edge ?? .clear]
        } + [RGBA8(255, 220, 60), Self.ground, Self.line]
        #expect(Set(colours).count == 27 && colours.allSatisfy { $0.a == 255 })
        #expect(Self.rearFirst.map(\.hue) == HarnessScene.gridBoxes.reversed().map(\.hue))
        #expect(HarnessScene.gridBoxes.allSatisfy { $0.paint == Self.paint($0.hue) })
        #expect(HarnessScene.gridLine == Self.line && HarnessScene.gridGround == Self.ground)
    }
}
#endif
