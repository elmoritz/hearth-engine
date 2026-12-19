/// Everything that distinguishes one render pipeline from another (E-PSO-2).
///
/// The set a renderer can ever ask for is `precompiled(layout:targetFormats:)`, a pure function: the warm-up builds
/// exactly that set at init and the encoder only looks keys up, so no pipeline is built after warm-up (E-PSO-1).
struct PipelineKey: Sendable, Hashable, CustomStringConvertible {
    enum Stage: Sendable, Hashable, CaseIterable {
        case solid
        case textured
        /// The full-screen stage that turns the scene into the target's pixels.
        case final
        /// The id pass's stages (E-RPT-8): a batch without a page, and one with. Never part of a frame; built
        /// only for a renderer that asks for them.
        case solidID
        case texturedID

        var isID: Bool { self == .solidID || self == .texturedID }
    }

    /// One colour attachment of the pipeline: its format, whether the pipeline writes it, and how.
    struct Attachment: Sendable, Hashable {
        var format: PixelFormat
        var writes: Bool
        var blend: Quad.Blend
    }

    var stage: Stage
    var blend: Quad.Blend
    var layout: PassLayout
    /// The target's format. Two-pass scene stages draw into the scene texture and do not depend on it (nil).
    var targetFormat: PixelFormat?
    /// Whether the fragment stage writes the depth of the sprite's model (E-ELEV-5, `FramePlan.SpriteDepth`): a
    /// blended scene or id stage of a frame's sprite range. Every other key writes the depth it is rasterised at.
    var fragmentDepth = false

    /// The formats a target can have: the drawable's `bgra8Unorm` and the harness's `rgba8Unorm`.
    static let targetFormats: [PixelFormat] = [.rgba8Unorm, .bgra8Unorm]

    static func scene(_ source: FramePlan.Source, blend: Quad.Blend, layout: PassLayout, targetFormat: PixelFormat) -> PipelineKey {
        let stage: Stage
        switch source {
        // A bar samples nothing: the solid stage's shader mixes its two colours (E-SHAPE-2).
        case .color, .bar: stage = .solid
        case .texture: stage = .textured
        }
        return scene(stage, blend: blend, layout: layout, targetFormat: targetFormat)
    }

    /// The key of a scene stage: a batch's.
    static func scene(
        _ stage: Stage, blend: Quad.Blend, layout: PassLayout, targetFormat: PixelFormat, fragmentDepth: Bool = false
    ) -> PipelineKey {
        PipelineKey(
            stage: stage, blend: blend, layout: layout, targetFormat: layout == .singlePass ? targetFormat : nil,
            fragmentDepth: fragmentDepth)
    }

    static func final(layout: PassLayout, targetFormat: PixelFormat) -> PipelineKey {
        PipelineKey(stage: .final, blend: .opaque, layout: layout, targetFormat: targetFormat)
    }

    /// The id pass's key for a batch of `stage` (`.solid` or `.textured`). The pass has one `rgba8Unorm`
    /// attachment and blending off whatever the layout and the target, so the key names neither.
    static func ids(_ stage: Stage, layout: PassLayout, fragmentDepth: Bool = false) -> PipelineKey {
        PipelineKey(
            stage: stage == .solid ? .solidID : .texturedID, blend: .opaque, layout: layout, targetFormat: nil,
            fragmentDepth: fragmentDepth)
    }

    /// Every pipeline a renderer with this layout and these target formats can use, each once. `idMap` adds the
    /// id pass's four: the headless harness asks for them, the on-screen loop never does (E-PICK-8). A sprite
    /// range (E-ELEV-5) is blended, so its stages are the blended solid and textured ones with `fragmentDepth`.
    static func precompiled(
        layout: PassLayout, targetFormats: [PixelFormat] = targetFormats, idMap: Bool = false
    ) -> [PipelineKey] {
        var keys = [PipelineKey]()
        func add(_ key: PipelineKey) {
            if !keys.contains(key) { keys.append(key) }
        }
        for format in targetFormats {
            for source in [FramePlan.Source.color(.clear), .anyTexture] {
                for blend in Quad.Blend.allCases {
                    add(scene(source, blend: blend, layout: layout, targetFormat: format))
                }
            }
            for stage in [Stage.solid, .textured] {
                add(scene(stage, blend: .premultipliedOver, layout: layout, targetFormat: format, fragmentDepth: true))
            }
            add(final(layout: layout, targetFormat: format))
        }
        if idMap {
            add(ids(.solid, layout: layout))
            add(ids(.textured, layout: layout))
            add(ids(.solid, layout: layout, fragmentDepth: true))
            add(ids(.textured, layout: layout, fragmentDepth: true))
        }
        return keys
    }

    /// The colour attachments by index. In the single pass, scene stages never write the target (attachment 0) and
    /// the final stage never writes the scene (attachment 1): the target's load action is don't-care, so only the
    /// final stage, covering every pixel, may define it.
    var attachments: [Attachment] {
        let scene = PassLayout.sceneFormat
        switch (layout, stage) {
        case (_, .solidID), (_, .texturedID):
            return [Attachment(format: .rgba8Unorm, writes: true, blend: .opaque)]
        case (.singlePass, .final):
            return [Attachment(format: targetFormat ?? .bgra8Unorm, writes: true, blend: .opaque),
                    Attachment(format: scene, writes: false, blend: .opaque)]
        case (.singlePass, _):
            return [Attachment(format: targetFormat ?? .bgra8Unorm, writes: false, blend: .opaque),
                    Attachment(format: scene, writes: true, blend: blend)]
        case (.twoPass, .final):
            return [Attachment(format: targetFormat ?? .bgra8Unorm, writes: true, blend: .opaque)]
        case (.twoPass, _):
            return [Attachment(format: scene, writes: true, blend: blend)]
        }
    }

    /// Whether the pipeline draws in a pass with the depth attachment (E-ELEV-4, E-PASS-1), and so names its
    /// format: every stage but the fallback's final one, whose pass only samples the scene. The id pass has the
    /// attachment too, so a layer it hides owns no pixel there either (E-RPT-8). Not part of the key: it follows
    /// from the stage and the layout, and the set stays the set it was (E-PSO-2).
    var hasDepth: Bool {
        !(layout == .twoPass && stage == .final)
    }

    /// The shader functions, by name in the target's metallib. A key with `fragmentDepth` has the scene or id
    /// stage of its own key's functions with `_depth` before `_fragment`.
    var functions: (vertex: String, fragment: String) {
        let names: (vertex: String, fragment: String) =
            switch (layout, stage) {
            case (_, .solidID): ("quad_vertex", "quad_solid_id_fragment")
            case (_, .texturedID): ("quad_vertex", "quad_textured_id_fragment")
            case (.singlePass, .solid): ("quad_vertex", "quad_solid_scene_fragment")
            case (.singlePass, .textured): ("quad_vertex", "quad_textured_scene_fragment")
            case (.singlePass, .final): ("final_vertex", "final_fetch_fragment")
            case (.twoPass, .solid): ("quad_vertex", "quad_solid_fragment")
            case (.twoPass, .textured): ("quad_vertex", "quad_textured_fragment")
            case (.twoPass, .final): ("final_vertex", "final_sample_fragment")
            }
        guard fragmentDepth else { return names }
        return (names.vertex, String(names.fragment.dropLast("_fragment".count)) + "_depth_fragment")
    }

    var description: String {
        "\(stage)/\(blend)/\(layout)/\(targetFormat.map { "\($0)" } ?? (stage.isID ? "ids" : "scene"))"
            + (fragmentDepth ? "/fragmentDepth" : "")
    }
}
