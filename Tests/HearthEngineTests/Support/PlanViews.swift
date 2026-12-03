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
}

extension FramePlan.Draw {
    /// A draw as those tests spell it. A draw's place is its index in the plan, so `firstVertex` says nothing a
    /// comparison of the whole list does not, and is not kept.
    init(firstVertex: Int, source: FramePlan.Source, blend: Quad.Blend, shading: FramePlan.Shading = .identity) {
        self.init(source: source, blend: blend, shading: shading)
    }
}
