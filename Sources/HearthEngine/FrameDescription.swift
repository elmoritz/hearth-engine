/// The name a frame uses for a texture held by the renderer.
public struct TextureID: Sendable, Hashable, ExpressibleByStringLiteral {
    public let name: String

    public init(_ name: String) {
        self.name = name
    }

    public init(stringLiteral value: String) {
        self.name = value
    }
}

/// A rectangle in target pixels: origin at the top-left corner of the target, y down.
public struct PixelRect: Sendable, Hashable {
    public var x: Float
    public var y: Float
    public var width: Float
    public var height: Float

    public init(x: Float, y: Float, width: Float, height: Float) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// How a texture is filtered.
public enum Sampling: Sendable, Hashable, CaseIterable {
    /// Nearest texel, nearest level.
    case nearest
    /// Linear within a level and between levels (trilinear).
    case linear
}

/// An axis-aligned rectangle filled with a colour, a whole texture or a named region of one.
///
/// Values are written verbatim (no colour space: Decisions D1 is open and the colour pipeline owns it). A texture
/// leaves the sampling stage premultiplied as its flags say (`TexturePolicy.sampling`, provisional until HE-3). A
/// pixel is covered when its centre lies inside the rectangle. A quad whose width or height is not positive covers
/// nothing. `blend` says how it meets what is under it (E-PASS-3).
public struct Quad: Sendable, Hashable {
    public enum Fill: Sendable, Hashable {
        case color(RGBA8)
        /// The whole texture, stretched over the rectangle with nearest sampling.
        case texture(TextureID)
        /// The named region of a texture, stretched over the rectangle. The level of detail follows the scale and
        /// stops at the deepest level the region is aligned to; sampling never reaches a texel outside the
        /// region (E-TEX-3). A trimmed region draws into the part of the rectangle its trim describes, so the
        /// rectangle is the cell's full canvas (E-TEX-4).
        case region(TextureID, String, Sampling)
    }

    /// How a quad is written. Opaque quads come first in a frame (the ground), blended ones after.
    public enum Blend: Sendable, Hashable, CaseIterable {
        /// Blending off: the quad's values replace what is there. The default.
        case opaque
        /// Premultiplied source over: `source + destination * (1 - source alpha)`.
        case premultipliedOver
    }

    public var rect: PixelRect
    public var fill: Fill
    public var blend: Blend

    public init(rect: PixelRect, fill: Fill, blend: Blend = .opaque) {
        self.rect = rect
        self.fill = fill
        self.blend = blend
    }

    public init(x: Float, y: Float, width: Float, height: Float, color: RGBA8, blend: Blend = .opaque) {
        self.init(rect: PixelRect(x: x, y: y, width: width, height: height), fill: .color(color), blend: blend)
    }

    public init(x: Float, y: Float, width: Float, height: Float, texture: TextureID, blend: Blend = .opaque) {
        self.init(rect: PixelRect(x: x, y: y, width: width, height: height), fill: .texture(texture), blend: blend)
    }

    public init(
        x: Float, y: Float, width: Float, height: Float, texture: TextureID, region: String, sampling: Sampling = .linear,
        blend: Blend = .opaque
    ) {
        self.init(
            rect: PixelRect(x: x, y: y, width: width, height: height), fill: .region(texture, region, sampling),
            blend: blend)
    }
}

/// Everything one frame draws: an immutable value with no closures and no GPU objects (invariant 2), so it can
/// cross threads and be serialised (E-API-2). Quads are drawn in order: every opaque quad before every blended one
/// (E-PASS-3); a later opaque quad overwrites an earlier one.
public struct FrameDescription: Sendable, Hashable {
    public var clearColor: RGBA8
    public var quads: [Quad]

    public init(clearColor: RGBA8 = .clear, quads: [Quad] = []) {
        self.clearColor = clearColor
        self.quads = quads
    }
}

/// The offscreen texture a frame is rendered into.
public struct RenderTarget: Sendable, Hashable {
    public var width: Int
    public var height: Int
    public var format: PixelFormat

    public init(width: Int, height: Int, format: PixelFormat = .rgba8Unorm) {
        self.width = width
        self.height = height
        self.format = format
    }
}

/// What the caller asks for beyond the frame itself.
public struct RenderOptions: Sendable, Hashable {
    public enum MissingTexture: Sendable, Hashable {
        /// Throw `EngineError.missingTexture`. The default: a fallback is drawn only when the caller asks (E-HAR-4).
        case throwError
        /// Draw the quad in `RenderOptions.fallbackColor` instead.
        case fallback
    }

    /// The colour of a quad whose texture is missing, when the caller asked for the fallback.
    public static let fallbackColor = RGBA8.magenta

    /// What a quad shows while its texture is known but not resident: pending, evicted, purged or failed (E-TEX-5).
    public enum NonResident: Sendable, Hashable {
        /// The quad draws nothing. The default.
        case drawNothing
        /// The quad is filled with this colour.
        case placeholder(RGBA8)
    }

    /// Switches for negative controls. The defaults are the product.
    struct Controls: Sendable, Hashable {
        /// Clamp sampling to the region (E-TEX-3). Off only in that test's control.
        var regionClamp = true
    }

    /// Applies to unknown textures and unknown regions.
    public var missingTexture: MissingTexture
    public var nonResident: NonResident
    var controls = Controls()

    public init(missingTexture: MissingTexture = .throwError, nonResident: NonResident = .drawNothing) {
        self.missingTexture = missingTexture
        self.nonResident = nonResident
    }
}
