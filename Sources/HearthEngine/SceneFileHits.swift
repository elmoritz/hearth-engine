import Foundation

/// A consumer's hit in a scene file (version 11, D17): on a quad and on a sprite, `null` or
/// `{ "id": "<decimal>", "mask": <index into the file's masks, or null>, "shape": { one key } }`, and the file's
/// `masks` list, `{ "bits", "height", "width" }` each.
extension SceneFileCodec {
    static func encode(_ hit: Hit, _ encoding: Encoding) -> SceneJSON {
        .object([
            "id": encode(hit.id),
            "mask": hit.mask.flatMap { encoding.maskPlaces[$0] }.map { SceneJSON.int($0) } ?? .null,
            "shape": encode(hit.shape),
        ])
    }

    /// An id as a decimal string: a `UInt64` is past what a JSON number holds in a reader that keeps doubles.
    static func encode(_ id: PickID) -> SceneJSON {
        .string(String(id.value))
    }

    /// A shape under its one key, as a fill is spelled: the canvas as `{}`, a rectangle, an ellipse and a
    /// diamond as their rectangle, a polygon as its points, `[x, y]` each.
    static func encode(_ shape: HitShape) -> SceneJSON {
        func rect(_ rect: CanvasRect) -> SceneJSON {
            .object(["x": .float(rect.x), "y": .float(rect.y), "width": .float(rect.width), "height": .float(rect.height)])
        }
        return switch shape {
        case .canvas: .object(["canvas": .object([:])])
        case .rectangle(let bounds): .object(["rectangle": rect(bounds)])
        case .ellipse(let bounds): .object(["ellipse": rect(bounds)])
        case .diamond(let bounds): .object(["diamond": rect(bounds)])
        case .polygon(let points): .object(["polygon": .array(points.map { .array([.float($0.x), .float($0.y)]) })])
        }
    }

    /// A mask: its sides and its flags packed (`HitMask.packedBits`) as standard base64 with padding.
    static func encode(_ mask: HitMask) -> SceneJSON {
        .object([
            "bits": .string(Data(mask.packedBits).base64EncodedString()), "height": .int(mask.height), "width": .int(mask.width),
        ])
    }

    static func decodeHit(_ value: SceneValue, _ decoding: inout Decoding) throws(EngineError) -> Hit? {
        if value.isNull { return nil }
        let members = try value.members(exactly: ["id", "mask", "shape"])
        var mask: HitMask?
        let maskValue = try members.value("mask")
        if !maskValue.isNull {
            let index = try maskValue.int()
            guard decoding.masks.indices.contains(index) else {
                throw maskValue.failure("\(index) is not one of the file's \(decoding.masks.count) masks")
            }
            decoding.usedMasks.insert(index)
            mask = decoding.masks[index]
        }
        return Hit(id: try decodeHitID(try members.value("id")), shape: try decodeHitShape(try members.value("shape")), mask: mask)
    }

    /// An id is read in the one form it is written in: `"007"` and `"+7"` are numbers to `UInt64` and would be
    /// written back as `"7"`.
    static func decodeHitID(_ value: SceneValue) throws(EngineError) -> PickID {
        let text = try value.string()
        guard let id = UInt64(text), String(id) == text else {
            throw value.failure("expected a whole number in 0...\(UInt64.max) as a decimal string")
        }
        return PickID(id)
    }

    static func decodeHitShape(_ value: SceneValue) throws(EngineError) -> HitShape {
        let members = try value.members()
        func rect(_ value: SceneValue) throws(EngineError) -> CanvasRect {
            let rect = try value.members(exactly: ["x", "y", "width", "height"])
            return CanvasRect(
                x: try rect.value("x").float(), y: try rect.value("y").float(), width: try rect.value("width").float(),
                height: try rect.value("height").float())
        }
        if members.members.count == 1, let canvas = members["canvas"] {
            _ = try canvas.members(exactly: [])
            return .canvas
        }
        if members.members.count == 1, let bounds = members["rectangle"] {
            return .rectangle(try rect(bounds))
        }
        if members.members.count == 1, let bounds = members["ellipse"] {
            return .ellipse(try rect(bounds))
        }
        if members.members.count == 1, let bounds = members["diamond"] {
            return .diamond(try rect(bounds))
        }
        if members.members.count == 1, let polygon = members["polygon"] {
            var points = [CanvasPoint]()
            for point in try polygon.elements() {
                let elements = try point.elements()
                guard elements.count == 2 else { throw point.failure("expected x and y") }
                points.append(CanvasPoint(x: try elements[0].float(), y: try elements[1].float()))
            }
            return .polygon(points)
        }
        throw value.failure("expected exactly one of \"canvas\", \"rectangle\", \"ellipse\", \"diamond\" and \"polygon\"")
    }

    /// A mask is its sides, each in `1...PixelImage.maximumDimension`, and exactly the bytes of that many flags:
    /// the sides are held before their product is taken, and the bytes are counted before a flag is made.
    static func decodeMask(_ value: SceneValue) throws(EngineError) -> HitMask {
        let members = try value.members(exactly: ["bits", "height", "width"])
        let sides = 1...PixelImage.maximumDimension
        let widthValue = try members.value("width"), heightValue = try members.value("height")
        let width = try widthValue.int(), height = try heightValue.int()
        guard sides.contains(width) else { throw widthValue.failure("\(width) is outside \(sides)") }
        guard sides.contains(height) else { throw heightValue.failure("\(height) is outside \(sides)") }
        let bitsValue = try members.value("bits")
        guard let bits = Data(base64Encoded: try bitsValue.string()) else { throw bitsValue.failure("not base64") }
        guard let mask = HitMask(width: width, height: height, packedBits: [UInt8](bits)) else {
            throw bitsValue.failure("not the \((width * height + 7) / 8) bytes of \(width * height) flags with the unused bits 0")
        }
        return mask
    }
}
