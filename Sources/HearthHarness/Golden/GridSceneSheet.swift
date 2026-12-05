import HearthEngine

/// The annotated companion of a grid scene's stored reference (HE-106): a reading aid for the person who
/// approves the reference, and not a render.
///
/// It is made from the stored reference's own pixels and the scene's data, and from nothing else: the reference
/// with each box's number on what shows of its top, the same scene seen from the front beside a diamond view
/// (the orthogonal scene's reference, numbered the same way), and a legend that names every box by its number
/// with its size and grid point, and the marker. No pixel of a reference is redrawn, scaled or recoloured; the
/// only pixels laid over one are the number plates. The owner approves the stored file (E-GOLD-7), which the
/// gallery shows byte for byte beside this sheet. A sheet is a build product: it is never stored under
/// `Tests/`, never hashed into a row and never compared by a test.
enum GridSceneSheet {
    /// What the gallery says beside the sheet.
    static let label = "annotated for review"
    /// The stem of a sheet's file: the reference's, and this.
    static let suffix = "annotated"

    static let background = ReviewBackground.dark.color
    static let ink = ReviewBackground.light.color
    static let frame = RGBA8(96, 104, 120)
    static let plate = RGBA8.black
    static let margin = 8
    static let gap = 8
    static let textScale = 2
    static let rowHeight = 18
    /// The characters the legend's second and third column start at.
    static let columns = [0, 8, 19]

    /// Where the top-left of a plate of `width` by `height` goes for the box whose top is `hue`, read from the
    /// picture itself: the place where the whole plate lies on that colour, nearest the centre of everything
    /// that shows of it, the first such place by rows on a tie. Where the colour shows and leaves no room for
    /// the plate, the plate is centred on what shows. `nil` when no pixel of the colour shows: the box is
    /// hidden in this picture.
    static func platePlace(on hue: RGBA8, in image: PixelImage, width: Int, height: Int) -> (x: Int, y: Int)? {
        var (sumX, sumY, count) = (0, 0, 0)
        for y in 0..<image.height {
            for x in 0..<image.width where image[x, y] == hue {
                sumX += x
                sumY += y
                count += 1
            }
        }
        guard count > 0 else { return nil }
        // Distances between doubled centres, times the count: integers throughout.
        var best: (x: Int, y: Int)?
        var bestDistance = Int.max
        for y in 0..<max(0, image.height - height + 1) {
            for x in 0..<max(0, image.width - width + 1) {
                let dx = (2 * x + width) * count - (2 * sumX + count)
                let dy = (2 * y + height) * count - (2 * sumY + count)
                let distance = dx * dx + dy * dy
                guard distance < bestDistance else { continue }
                var covered = true
                rows: for py in y..<(y + height) {
                    for px in x..<(x + width) where image[px, py] != hue {
                        covered = false
                        break rows
                    }
                }
                if covered {
                    best = (x, y)
                    bestDistance = distance
                }
            }
        }
        return best ?? (sumX / count - width / 2, sumY / count - height / 2)
    }

    /// `reference` with the number of every box that shows in it on a plate on its top, and the ids of the
    /// boxes of which nothing shows.
    static func numbered(_ reference: PixelImage) -> (image: PixelImage, hidden: [Int]) {
        var image = reference
        var hidden = [Int]()
        for box in HarnessScene.gridBoxes.sorted(by: { $0.id < $1.id }) {
            let text = String(box.id)
            let width = ReviewText.width(of: text, scale: 1) + 2
            let height = ReviewText.glyphHeight + 2
            // Read from the reference, not from the picture so far: a plate hides nothing from the next box.
            guard let place = platePlace(on: box.paint.top, in: reference, width: width, height: height) else {
                hidden.append(box.id)
                continue
            }
            for y in 0..<height {
                for x in 0..<width {
                    image.set(x: place.x + x, y: place.y + y, to: plate)
                }
            }
            ReviewText.draw(text, into: &image, x: place.x + 1, y: place.y + 1, scale: 1, color: .white)
        }
        return (image, hidden)
    }

    /// The legend's rows: a swatch or none, and the text of each column. A header, a row per box by number
    /// (its footprint along `i` and `j` and its height, and the grid point of its ground corner), the marker
    /// at time 0, and what a unit of height is.
    static func legend(hidden: [Int]) -> [(swatch: RGBA8?, text: [String])] {
        var rows: [(swatch: RGBA8?, text: [String])] = [(nil, ["box", "w x l x h", "grid (i,j)"])]
        for box in HarnessScene.gridBoxes.sorted(by: { $0.id < $1.id }) {
            let point = "(\(Int(box.at.i)),\(Int(box.at.j)))"
            rows.append((box.paint.top, [String(box.id), "\(box.i)x\(box.j)x\(box.height)", hidden.contains(box.id) ? point + " hidden" : point]))
        }
        let marker = HarnessScene.gridMarker(at: .zero)
        rows.append((HarnessScene.gridMarkerColor, ["marker", "at time 0", "(\(Int(marker.i)),\(Int(marker.j)))"]))
        rows.append((nil, ["h counts half tiles"]))
        return rows
    }

    /// The sheet for `projection`'s reference. `front` is the orthogonal scene's reference and is shown beside
    /// a diamond view; the orthogonal scene's own sheet has one picture and takes `nil`.
    ///
    /// Throws `malformedAssetHeader`, with the image's size, for a `reference` that is not of its scene's
    /// target and for a `front` that is not of the orthogonal scene's.
    static func sheet(_ projection: CorpusProjection, reference: PixelImage, front: PixelImage?) throws(EngineError) -> PixelImage {
        var panels = [(title: String, picture: PixelImage)]()
        var hidden = [Int]()
        for (place, (view, picture)) in [(projection, reference as PixelImage?), (.orthogonal, front)].enumerated() {
            guard let picture else { continue }
            let target = HarnessScene.gridLayout(view).target
            guard picture.width == target.width, picture.height == target.height else {
                throw .malformedAssetHeader(width: picture.width, height: picture.height, byteCount: 0)
            }
            let drawn = numbered(picture)
            panels.append((view == .orthogonal ? "front (orthogonal)" : view.rawValue, drawn.image))
            // The legend speaks of the reference this sheet is for.
            if place == 0 {
                hidden = drawn.hidden
            }
        }
        let rows = legend(hidden: hidden)
        let step = ReviewText.advance * textScale
        let swatch = ReviewText.glyphHeight * textScale
        let legendWidth = rows.map { row in
            swatch + 6 + zip(columns, row.text).map { $0 * step + ReviewText.width(of: $1, scale: textScale) }.reduce(0, max)
        }.reduce(0, max)
        // A picture and the one-pixel frame around it.
        let panelsWidth = panels.map { $0.picture.width + 2 }.reduce(0, +) + gap * (panels.count - 1)
        let panelsHeight = panels.map { $0.picture.height + 2 }.reduce(0, max)
        let panelsTop = margin + swatch + 4
        let legendTop = panelsTop + panelsHeight + gap
        var sheet = try PixelImage(
            width: 2 * margin + max(panelsWidth, legendWidth), height: legendTop + rows.count * rowHeight + margin, filledWith: background)
        var left = margin
        for panel in panels {
            ReviewText.draw(panel.title, into: &sheet, x: left, y: margin, scale: textScale, color: ink)
            for y in 0..<(panel.picture.height + 2) {
                for x in 0..<(panel.picture.width + 2) {
                    sheet.set(x: left + x, y: panelsTop + y, to: panel.picture[x - 1, y - 1] ?? frame)
                }
            }
            left += panel.picture.width + 2 + gap
        }
        for (index, row) in rows.enumerated() {
            let top = legendTop + index * rowHeight
            if let color = row.swatch {
                for y in 0..<swatch {
                    for x in 0..<swatch {
                        sheet.set(x: margin + x, y: top + y, to: color)
                    }
                }
            }
            for (column, text) in zip(columns, row.text) {
                ReviewText.draw(text, into: &sheet, x: margin + swatch + 6 + column * step, y: top, scale: textScale, color: ink)
            }
        }
        return sheet
    }
}
