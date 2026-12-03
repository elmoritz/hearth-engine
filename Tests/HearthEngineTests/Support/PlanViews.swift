@testable import HearthEngine

/// The plan as the tests written before batching (HE-6) read it, so their numbers stand unchanged: six vertices
/// per draw, each position x, y in target pixels and then u, v, in the order the shader's vertex function takes
/// the corners of an instance.
extension FramePlan {
    static let floatsPerVertex = 4
    static let verticesPerQuad = FramePlan.verticesPerInstance

    var vertices: [Float] {
        places.flatMap { place -> [Float] in
            let (u0, v0, u1, v1) = (place.uv.x, place.uv.y, place.uv.z, place.uv.w)
            return [
                place.topLeft.x, place.topLeft.y, u0, v0,
                place.topRight.x, place.topRight.y, u1, v0,
                place.bottomLeft.x, place.bottomLeft.y, u0, v1,
                place.topRight.x, place.topRight.y, u1, v0,
                place.bottomRight.x, place.bottomRight.y, u1, v1,
                place.bottomLeft.x, place.bottomLeft.y, u0, v1,
            ]
        }
    }

    /// The index of each draw's first vertex in `vertices`.
    var firstVertices: [Int] { draws.indices.map { $0 * FramePlan.verticesPerQuad } }

    /// The ids the plan marked used, read against the table it was built from.
    var usedIDs: Set<TextureID> { Set(used.slots.map { table.ids[$0] }) }
}

extension TextureTable {
    /// The slots of the ids this table knows among `ids`.
    func slots(of ids: Set<TextureID>) -> SlotSet {
        var set = SlotSet(count: slots.count)
        for id in ids {
            if let slot = index[id] { set.insert(slot) }
        }
        return set
    }
}

/// A pin that also records a use of `ids`, as a frame naming them does once its plan is built: the form the
/// library and registry tests written before HE-6 use.
extension TextureLibrary {
    func pin(naming ids: Set<TextureID>) -> TextureTable {
        let table = pin()
        recordUse(table.slots(of: ids), of: table)
        return table
    }
}

extension TextureRegistry {
    mutating func pin(naming ids: Set<TextureID>) -> TextureTable {
        recordUse(table.slots(of: ids), of: table)
        return table
    }
}

extension FramePlan.Draw {
    /// A draw as those tests spell it. A draw's place is its index in the plan, so `firstVertex` says nothing a
    /// comparison of the whole list does not, and is not kept.
    init(firstVertex: Int, source: FramePlan.Source, blend: Quad.Blend, shading: FramePlan.Shading = .identity) {
        self.init(source: source, blend: blend, shading: shading)
    }
}
