#include <metal_stdlib>
using namespace metal;

// Quads in target pixels (origin top-left, y down), composited into the scene attachment, then the final stage
// writes the target. Single pass: the scene is attachment 1, memoryless, and the final stage reads it through
// [[color(1)]] (programmable blending). Two passes (D18): the scene is a stored texture the final stage samples.
// Blending is the pipeline's (E-PASS-3). The scene holds premultiplied linear light (D1, provisional): colours
// arrive decoded, sRGB pages are decoded by their format, and the final stage encodes once (E-COL-1).

// One quad or sprite layer (FramePlan.Instance, 128 bytes; a test holds the two layouts together). Every draw is
// instanced: one draw call per batch, six vertices per instance, the corner chosen by the vertex id. The four
// corners are the positions as the CPU computed them, so a pixel is covered exactly as it was before batching.
// `slot` selects the instance's page in the bound set (D15). `layer` (an array layer, D15), `mask` and `reserved`
// (a mask slot and a per-instance colour, D24) are room: written 0, read by nothing. A bar (`instance_bar`)
// reads `color`, `flat` and `uv.x` its own way (`flat_source`), a shaped bar also `clampRect` and `lod`
// (`bar_shape`), a tile with depths (`instance_depth`) `flat` as its corners' depths (`quad_vertex`).
struct Instance {
    float2 topLeft;
    float2 topRight;
    float2 bottomLeft;
    float2 bottomRight;
    float4 uv;          // u0, v0, u1, v1
    float4 clampRect;   // minimum u, v, maximum u, v
    float4 multiplier;
    float4 flat;
    float4 color;       // the source of an instance without a texture
    float lod;
    float desaturate;
    uchar slot;
    uchar layer;
    uchar flags;
    uchar mask;
    uint reserved;
};

constant uchar instance_linear = 1;
constant uchar instance_multiply_alpha = 2;
constant uchar instance_silhouette = 4;
constant uchar instance_glow = 8;
constant uchar instance_textured = 16;
constant uchar instance_boxed = 32;
constant uchar instance_bar = 64;
// A tile's draw on a frame that plans depth (E-ELEV-4): `flat` holds its four corners' depths, top-left,
// top-right, bottom-left, bottom-right. Never set with the silhouette or the bar flag, the other readers of `flat`.
constant uchar instance_depth = 128;

// The length of the bound set: FramePlan.textureSetCapacity (a test reads it from the pipeline's reflection).
#define TEXTURE_SET_CAPACITY 16

struct QuadVertexOut {
    float4 position [[position]];
    float2 uv;
    uint instance [[flat]];
};

struct QuadFrameUniforms {
    float2 targetSize;
};

// Rec. 709 luminance weights, in linear light.
constant float3 luminance_weights = float3(0.2126, 0.7152, 0.0722);

// The one place a layer's output is decided, for the solid and the textured path of both pass layouts. The input is
// premultiplied linear light. A glow has no coverage: with alpha 0 the one blend state (one, oneMinusSourceAlpha)
// adds it (E-BLEND-2). A silhouette is the flat colour at the source's coverage; otherwise the colour moves toward
// its luminance (E-BLEND-7). Tint, instance alpha, layer intensity and dim arrive as one factor on all four
// channels (E-BLEND-3, -5). With the identity (multiplier 1, desaturate 0) the source leaves as it came, bit for bit.
static float4 shade(float4 color, const device Instance &instance) {
    if ((instance.flags & instance_glow) != 0) {
        color.a = 0.0;
    }
    if ((instance.flags & instance_silhouette) != 0) {
        color = instance.flat * color.a;
    } else {
        color.rgb = mix(color.rgb, float3(dot(color.rgb, luminance_weights)), instance.desaturate);
    }
    return color * instance.multiplier;
}

// A bar of rounded, soft ends at the pixel centre `p`, in device pixels from its top-left (FramePlan.BarShape).
// Its coverage is a ramp `edgeWidth` wide across the signed distance to its rounded rectangle (at edge width 0,
// inside or not). The fill's share of the pixel is counted over the pixel's footprint clamped into the bar's
// extent, so at the bar's first and last pixel it is the part of the bar's own piece of that pixel the fill
// covers: 0 at the start, 1 at the end, rising with the edge and never jumping (E-SHAPE-8). Away from the ends
// it is `saturate(0.5 - u)`, the square bar's. Track and fill are mixed by that share and scaled by the coverage,
// all premultiplied linear light.
static float4 bar_shape(float2 p, const device Instance &instance) {
    float2 size = instance.clampRect.xy;
    float edge = instance.clampRect.z;
    float radius = instance.clampRect.w;
    float ramp = instance.lod;
    float2 half_size = size * 0.5;
    float2 q = abs(p - half_size) - (half_size - radius);
    float outside = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
    float coverage = ramp > 0.0 ? saturate(0.5 - outside / ramp) : (outside <= 0.0 ? 1.0 : 0.0);
    float reach = max(0.5, ramp * 0.5);
    float low = clamp(p.x - reach, 0.0, size.x);
    float high = clamp(p.x + reach, 0.0, size.x);
    float share = high > low ? saturate((edge - low) / (high - low)) : 0.0;
    return mix(instance.flat, instance.color, share) * coverage;
}

// The source of an instance without a texture: its colour, as it always was. A bar (E-SHAPE-2) is the one
// branch: `color` is its fill and `flat` its track, and uv.x counts device pixels from the fill's edge to the
// pixel's centre (FramePlan.appendBars), so `0.5 - uv.x` is the part of the pixel the fill covers. Both colours
// are premultiplied linear light and so is their mix. An instance that is no bar returns its colour bit for bit.
// A bar with a shape (E-SHAPE-6, -7) carries its width, height, edge and radius in `clampRect`, whose x a square
// bar leaves at 0, and its edge width in `lod`; its uv are the pixel centre's place in the bar (`bar_shape`).
static float4 flat_source(float2 uv, const device Instance &instance) {
    if ((instance.flags & instance_bar) == 0) {
        return instance.color;
    }
    if (instance.clampRect.x > 0.0) {
        return bar_shape(uv, instance);
    }
    return mix(instance.flat, instance.color, saturate(0.5 - uv.x));
}

// Two triangles per instance, in the order the quads were always drawn: top-left, top-right, bottom-left, then
// top-right, bottom-right, bottom-left. The instance buffer is bound at the batch's first instance, so the instance
// id counts from 0 in every draw.
vertex QuadVertexOut quad_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                 const device Instance *instances [[buffer(0)]],
                                 constant QuadFrameUniforms &frame [[buffer(1)]]) {
    const device Instance &instance = instances[iid];
    bool right = vid == 1 || vid == 3 || vid == 4;
    bool bottom = vid == 2 || vid == 4 || vid == 5;
    float2 position = bottom ? (right ? instance.bottomRight : instance.bottomLeft)
                             : (right ? instance.topRight : instance.topLeft);
    QuadVertexOut out;
    float2 ndc = position / frame.targetSize * 2.0 - 1.0;
    // The corner's depth as the CPU computed it, copied and never computed on: a tile's blended layer has its
    // ground's four vertices and depths, so it is rasterised at its ground's depth bit for bit (E-ELEV-4). Every
    // other instance is at 0, the nearest, and passes every test.
    float z = 0.0;
    if ((instance.flags & instance_depth) != 0) {
        z = bottom ? (right ? instance.flat.w : instance.flat.z) : (right ? instance.flat.y : instance.flat.x);
    }
    out.position = float4(ndc.x, -ndc.y, z, 1.0);
    out.uv = float2(right ? instance.uv.z : instance.uv.x, bottom ? instance.uv.w : instance.uv.y);
    if ((instance.flags & instance_boxed) != 0) {
        // A tile (E-TILE-1): its art is screen-aligned and its outline is not, so the uv rectangle lies over the
        // bounding box of the four corners and a vertex takes its uv from where it is in that box (D6). The map
        // is affine in the position, so the two triangles agree along their shared diagonal.
        float2 low = min(min(instance.topLeft, instance.topRight), min(instance.bottomLeft, instance.bottomRight));
        float2 high = max(max(instance.topLeft, instance.topRight), max(instance.bottomLeft, instance.bottomRight));
        out.uv = mix(instance.uv.xy, instance.uv.zw, (position - low) / (high - low));
    }
    out.instance = iid;
    return out;
}

// The depth form of a draw of a frame's sprite range (FramePlan.SpriteDepth, 48 bytes; E-ELEV-5), bound at
// index 4 at the batch's first form, beside its instance; the frame's numbers (FramePlan.SpriteDepthFrame,
// 40 bytes) at index 5. Kind 0 is the nearest depth, 1 the L-shaped card, 2 the box and the card around it.
struct SpriteDepth {
    float2 anchor;  // the grid point in target pixels
    float z;        // its depth in the frame's range, moved toward the viewer by the bias
    uint kind;
    float4 low;     // the box's minimum i, j, h relative to the grid point; w the card's foot
    float4 high;    // the box's maximum; w the card's foot line, target pixels below the anchor
};

struct SpriteDepthFrame {
    float2 gridX;   // the grid offset of one target pixel along x
    float2 gridY;   // and along y
    float2 view;    // a and b of k = a*i + b*j
    float rise;     // height units per target pixel down the card
    float zPerDepth;
    float along;    // 1 + a^2 + b^2
};

// Narrows low...high to the heights at which the ray, at `ground` on the grid point's plane and moving by -step per
// height unit, lies in from...to on one axis; without a step the axis is a test of `ground` (SpriteDepth.clip).
static void clip_axis(float ground, float step, float from, float to, thread float &low, thread float &high,
                      thread bool &hit) {
    if (step == 0.0) {
        if (ground < from || ground > to) {
            hit = false;
        }
        return;
    }
    float first = (ground - from) / step;
    float second = (ground - to) / step;
    low = max(low, min(first, second));
    high = min(high, max(first, second));
}

// The depth of the first point of the sprite's model the view ray through `pixel` meets (FramePlan.SpriteDepth.z,
// the CPU statement of this function): the box's entry where the ray meets the box, else the L-card's height, and
// the depth along the ray at that height. A depth past the range is held in 0...1.
static float sprite_depth(float2 pixel, const device SpriteDepth &form, constant SpriteDepthFrame &frame) {
    if (form.kind == 0) {
        return 0.0;
    }
    float2 d = pixel - form.anchor;
    float2 g = d.x * frame.gridX + d.y * frame.gridY;
    float t = max(form.low.w + (d.y - form.high.w) * frame.rise, form.low.w);
    if (form.kind == 2) {
        float from = form.low.z;
        float to = form.high.z;
        bool hit = true;
        clip_axis(g.x, frame.view.x, form.low.x, form.high.x, from, to, hit);
        clip_axis(g.y, frame.view.y, form.low.y, form.high.y, from, to, hit);
        if (hit && from <= to) {
            t = to;
        }
    }
    float offset = -frame.view.x * g.x - frame.view.y * g.y + t * frame.along;
    return saturate(form.z + frame.zPerDepth * offset);
}

// Two-pass scene stages: the scene texture is attachment 0.

fragment float4 quad_solid_fragment(QuadVertexOut in [[stage_in]], const device Instance *instances [[buffer(0)]]) {
    const device Instance &instance = instances[in.instance];
    return shade(flat_source(in.uv, instance), instance);
}

// The sprite range's stages (E-ELEV-5): the colour of the stages they stand beside, bit for bit, and the depth of
// the sprite's model.
struct ColorDepthOut {
    float4 color [[color(0)]];
    float depth [[depth(any)]];
};

fragment ColorDepthOut quad_solid_depth_fragment(QuadVertexOut in [[stage_in]],
                                                 const device Instance *instances [[buffer(0)]],
                                                 const device SpriteDepth *forms [[buffer(4)]],
                                                 constant SpriteDepthFrame &frame [[buffer(5)]]) {
    const device Instance &instance = instances[in.instance];
    return ColorDepthOut{shade(flat_source(in.uv, instance), instance),
                         sprite_depth(in.position.xy, forms[in.instance], frame)};
}

// The one textured path. Sampling is clamped inside the region (FramePlan.clampInset: half a texel of the coarsest
// level a linear footprint reads, half a level-0 texel for nearest), at an explicit level, so no footprint reaches a texel outside the region (E-TEX-3). A straight page is premultiplied
// after sampling, a premultiplied one never (TexturePolicy.sampling, provisional with D1); an sRGB page is
// decoded by its format, before filtering, so filtering and the multiply happen in linear light.
// The page is the instance's slot of the bound set: pages of any size and format share a draw (E-BATCH-4). An
// instance without a texture in a textured batch outputs its colour, so a colour between two textures does not
// split the batch.
static float4 sample_textured(float2 uv, array<texture2d<float>, TEXTURE_SET_CAPACITY> sources, sampler nearest,
                              sampler filtered, const device Instance &instance) {
    if ((instance.flags & instance_textured) == 0) {
        return flat_source(uv, instance);
    }
    float2 clamped = clamp(uv, instance.clampRect.xy, instance.clampRect.zw);
    texture2d<float> source = sources[instance.slot];
    float4 color = (instance.flags & instance_linear) != 0 ? source.sample(filtered, clamped, level(instance.lod))
                                                           : source.sample(nearest, clamped, level(instance.lod));
    if ((instance.flags & instance_multiply_alpha) != 0) {
        color.rgb *= color.a;
    }
    return color;
}

fragment float4 quad_textured_fragment(QuadVertexOut in [[stage_in]],
                                       array<texture2d<float>, TEXTURE_SET_CAPACITY> sources [[texture(0)]],
                                       sampler nearest [[sampler(0)]],
                                       sampler filtered [[sampler(1)]],
                                       const device Instance *instances [[buffer(0)]]) {
    const device Instance &instance = instances[in.instance];
    return shade(sample_textured(in.uv, sources, nearest, filtered, instance), instance);
}

fragment ColorDepthOut quad_textured_depth_fragment(QuadVertexOut in [[stage_in]],
                                                    array<texture2d<float>, TEXTURE_SET_CAPACITY> sources [[texture(0)]],
                                                    sampler nearest [[sampler(0)]],
                                                    sampler filtered [[sampler(1)]],
                                                    const device Instance *instances [[buffer(0)]],
                                                    const device SpriteDepth *forms [[buffer(4)]],
                                                    constant SpriteDepthFrame &frame [[buffer(5)]]) {
    const device Instance &instance = instances[in.instance];
    return ColorDepthOut{shade(sample_textured(in.uv, sources, nearest, filtered, instance), instance),
                         sprite_depth(in.position.xy, forms[in.instance], frame)};
}

// Single-pass scene stages: the scene is attachment 1; attachment 0 (the target) is not written.

struct SceneOut {
    float4 scene [[color(1)]];
};

struct SceneDepthOut {
    float4 scene [[color(1)]];
    float depth [[depth(any)]];
};

fragment SceneDepthOut quad_solid_scene_depth_fragment(QuadVertexOut in [[stage_in]],
                                                       const device Instance *instances [[buffer(0)]],
                                                       const device SpriteDepth *forms [[buffer(4)]],
                                                       constant SpriteDepthFrame &frame [[buffer(5)]]) {
    const device Instance &instance = instances[in.instance];
    return SceneDepthOut{shade(flat_source(in.uv, instance), instance),
                         sprite_depth(in.position.xy, forms[in.instance], frame)};
}

fragment SceneDepthOut quad_textured_scene_depth_fragment(QuadVertexOut in [[stage_in]],
                                                          array<texture2d<float>, TEXTURE_SET_CAPACITY> sources [[texture(0)]],
                                                          sampler nearest [[sampler(0)]],
                                                          sampler filtered [[sampler(1)]],
                                                          const device Instance *instances [[buffer(0)]],
                                                          const device SpriteDepth *forms [[buffer(4)]],
                                                          constant SpriteDepthFrame &frame [[buffer(5)]]) {
    const device Instance &instance = instances[in.instance];
    return SceneDepthOut{shade(sample_textured(in.uv, sources, nearest, filtered, instance), instance),
                         sprite_depth(in.position.xy, forms[in.instance], frame)};
}

fragment SceneOut quad_solid_scene_fragment(QuadVertexOut in [[stage_in]],
                                            const device Instance *instances [[buffer(0)]]) {
    const device Instance &instance = instances[in.instance];
    return SceneOut{shade(flat_source(in.uv, instance), instance)};
}

fragment SceneOut quad_textured_scene_fragment(QuadVertexOut in [[stage_in]],
                                               array<texture2d<float>, TEXTURE_SET_CAPACITY> sources [[texture(0)]],
                                               sampler nearest [[sampler(0)]],
                                               sampler filtered [[sampler(1)]],
                                               const device Instance *instances [[buffer(0)]]) {
    const device Instance &instance = instances[in.instance];
    return SceneOut{shade(sample_textured(in.uv, sources, nearest, filtered, instance), instance)};
}

// The id pass (frame reports and picking; never part of a frame, E-PICK-8): the frame's own instances drawn again
// into an rgba8 target, each writing the id of its drawable, blending off, so the last writer is the topmost. An
// opaque draw owns its whole quad, as it does in the frame. A blended draw owns a pixel where the frame's own
// shading gives it coverage: `shade`'s alpha at half a framebuffer step or more, the point below which the
// target's alpha byte stays 0. A glow, whose alpha `shade` drops, owns nothing. `ids` runs beside the instances.

struct IDStage {
    uint blended;
};

constant float id_coverage = 0.5 / 255.0;

static float4 id_color(uint id) {
    return float4(float(id & 0xFF), float((id >> 8) & 0xFF), float((id >> 16) & 0xFF), 255.0) / 255.0;
}

fragment float4 quad_solid_id_fragment(QuadVertexOut in [[stage_in]],
                                       const device Instance *instances [[buffer(0)]],
                                       const device uint *ids [[buffer(2)]],
                                       constant IDStage &stage [[buffer(3)]]) {
    const device Instance &instance = instances[in.instance];
    if (stage.blended != 0 && shade(flat_source(in.uv, instance), instance).a < id_coverage) {
        discard_fragment();
    }
    return id_color(ids[in.instance]);
}

fragment float4 quad_textured_id_fragment(QuadVertexOut in [[stage_in]],
                                          array<texture2d<float>, TEXTURE_SET_CAPACITY> sources [[texture(0)]],
                                          sampler nearest [[sampler(0)]],
                                          sampler filtered [[sampler(1)]],
                                          const device Instance *instances [[buffer(0)]],
                                          const device uint *ids [[buffer(2)]],
                                          constant IDStage &stage [[buffer(3)]]) {
    const device Instance &instance = instances[in.instance];
    if (stage.blended != 0
        && shade(sample_textured(in.uv, sources, nearest, filtered, instance), instance).a < id_coverage) {
        discard_fragment();
    }
    return id_color(ids[in.instance]);
}

// The id stages of a sprite range (E-ELEV-5): a sprite a nearer raised tile hides owns no id pixel.
fragment ColorDepthOut quad_solid_id_depth_fragment(QuadVertexOut in [[stage_in]],
                                                    const device Instance *instances [[buffer(0)]],
                                                    const device uint *ids [[buffer(2)]],
                                                    constant IDStage &stage [[buffer(3)]],
                                                    const device SpriteDepth *forms [[buffer(4)]],
                                                    constant SpriteDepthFrame &frame [[buffer(5)]]) {
    const device Instance &instance = instances[in.instance];
    if (stage.blended != 0 && shade(flat_source(in.uv, instance), instance).a < id_coverage) {
        discard_fragment();
    }
    return ColorDepthOut{id_color(ids[in.instance]), sprite_depth(in.position.xy, forms[in.instance], frame)};
}

fragment ColorDepthOut quad_textured_id_depth_fragment(QuadVertexOut in [[stage_in]],
                                                       array<texture2d<float>, TEXTURE_SET_CAPACITY> sources [[texture(0)]],
                                                       sampler nearest [[sampler(0)]],
                                                       sampler filtered [[sampler(1)]],
                                                       const device Instance *instances [[buffer(0)]],
                                                       const device uint *ids [[buffer(2)]],
                                                       constant IDStage &stage [[buffer(3)]],
                                                       const device SpriteDepth *forms [[buffer(4)]],
                                                       constant SpriteDepthFrame &frame [[buffer(5)]]) {
    const device Instance &instance = instances[in.instance];
    if (stage.blended != 0
        && shade(sample_textured(in.uv, sources, nearest, filtered, instance), instance).a < id_coverage) {
        discard_fragment();
    }
    return ColorDepthOut{id_color(ids[in.instance]), sprite_depth(in.position.xy, forms[in.instance], frame)};
}

// The final stage: one triangle covering the whole target, so every target pixel is written.

struct FinalVertexOut {
    float4 position [[position]];
};

vertex FinalVertexOut final_vertex(uint vid [[vertex_id]]) {
    float2 corner = float2(float((vid << 1) & 2), float(vid & 2));
    FinalVertexOut out;
    out.position = float4(corner * 2.0 - 1.0, 0.0, 1.0);
    return out;
}

// What the final stage does to the scene (ColorPipeline, OutputTransfer). Grade and dither join this block.
struct FinalStage {
    uint transfer;
};

// The sRGB transfer function, exact piecewise form.
static float3 srgb_encode(float3 c) {
    float3 low = c * 12.92;
    float3 high = 1.055 * pow(c, float3(1.0 / 2.4)) - 0.055;
    return select(high, low, c <= float3(0.0031308));
}

// The one final stage of both pass layouts: the scene's premultiplied linear light, clamped to the displayable
// range (no extended range in v1, D11) and encoded. Alpha is coverage and is not encoded.
static float4 final_color(float4 scene, constant FinalStage &stage) {
    float4 color = saturate(scene);
    if (stage.transfer != 0) {
        color.rgb = srgb_encode(color.rgb);
    }
    return color;
}

fragment float4 final_fetch_fragment(FinalVertexOut in [[stage_in]], float4 scene [[color(1)]],
                                     constant FinalStage &stage [[buffer(0)]]) {
    return final_color(scene, stage);
}

fragment float4 final_sample_fragment(FinalVertexOut in [[stage_in]], texture2d<float> scene [[texture(0)]],
                                      constant FinalStage &stage [[buffer(0)]]) {
    return final_color(scene.read(uint2(in.position.xy)), stage);
}
