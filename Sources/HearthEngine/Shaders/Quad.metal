#include <metal_stdlib>
using namespace metal;

// Quads in target pixels (origin top-left, y down), composited into the scene attachment, then the final stage
// writes the target. Single pass: the scene is attachment 1, memoryless, and the final stage reads it through
// [[color(1)]] (programmable blending). Two passes (D18): the scene is a stored texture the final stage samples.
// Blending is the pipeline's (E-PASS-3). The scene holds premultiplied linear light (D1, provisional): colours
// arrive decoded, sRGB pages are decoded by their format, and the final stage encodes once (E-COL-1).

struct QuadVertexIn {
    float2 position [[attribute(0)]];
    float2 uv [[attribute(1)]];
};

struct QuadVertexOut {
    float4 position [[position]];
    float2 uv;
};

struct QuadFrameUniforms {
    float2 targetSize;
};

// One textured path for every texture (FramePlan.TexturedDraw): per-draw data today, per instance with batching.
struct TexturedDraw {
    float2 clampMin;
    float2 clampMax;
    float lod;
    uint linear;
    uint multiplyAlpha;
    uint unused;
};

// What a draw does to its source before it is blended (FramePlan.Shading): per-draw data today, per instance with
// batching. A quad's is the identity.
struct Shading {
    float4 multiplier;
    float4 flat;
    float desaturate;
    uint silhouette;
    uint glow;
    uint unused;
};

// Rec. 709 luminance weights, in linear light.
constant float3 luminance_weights = float3(0.2126, 0.7152, 0.0722);

// The one place a layer's output is decided, for the solid and the textured path of both pass layouts. The input is
// premultiplied linear light. A glow has no coverage: with alpha 0 the one blend state (one, oneMinusSourceAlpha)
// adds it (E-BLEND-2). A silhouette is the flat colour at the source's coverage; otherwise the colour moves toward
// its luminance (E-BLEND-7). Tint, instance alpha, layer intensity and dim arrive as one factor on all four
// channels (E-BLEND-3, -5). With the identity (multiplier 1, desaturate 0) the source leaves as it came, bit for bit.
static float4 shade(float4 color, constant Shading &shading) {
    if (shading.glow != 0) {
        color.a = 0.0;
    }
    if (shading.silhouette != 0) {
        color = shading.flat * color.a;
    } else {
        color.rgb = mix(color.rgb, float3(dot(color.rgb, luminance_weights)), shading.desaturate);
    }
    return color * shading.multiplier;
}

vertex QuadVertexOut quad_vertex(QuadVertexIn in [[stage_in]], constant QuadFrameUniforms &frame [[buffer(1)]]) {
    QuadVertexOut out;
    float2 ndc = in.position / frame.targetSize * 2.0 - 1.0;
    out.position = float4(ndc.x, -ndc.y, 0.0, 1.0);
    out.uv = in.uv;
    return out;
}

// Two-pass scene stages: the scene texture is attachment 0.

fragment float4 quad_solid_fragment(QuadVertexOut in [[stage_in]], constant float4 &color [[buffer(0)]],
                                    constant Shading &shading [[buffer(1)]]) {
    return shade(color, shading);
}

// The one textured path. Sampling is clamped inside the region (FramePlan.clampInset: half a texel of the coarsest
// level a linear footprint reads, half a level-0 texel for nearest), at an explicit level, so no footprint reaches a texel outside the region (E-TEX-3). A straight page is premultiplied
// after sampling, a premultiplied one never (TexturePolicy.sampling, provisional with D1); an sRGB page is
// decoded by its format, before filtering, so filtering and the multiply happen in linear light.
static float4 sample_textured(float2 uv, texture2d<float> source, sampler nearest, sampler filtered,
                              constant TexturedDraw &draw) {
    float2 clamped = clamp(uv, draw.clampMin, draw.clampMax);
    float4 color = draw.linear != 0 ? source.sample(filtered, clamped, level(draw.lod))
                                    : source.sample(nearest, clamped, level(draw.lod));
    if (draw.multiplyAlpha != 0) {
        color.rgb *= color.a;
    }
    return color;
}

fragment float4 quad_textured_fragment(QuadVertexOut in [[stage_in]],
                                       texture2d<float> source [[texture(0)]],
                                       sampler nearest [[sampler(0)]],
                                       sampler filtered [[sampler(1)]],
                                       constant TexturedDraw &draw [[buffer(0)]],
                                       constant Shading &shading [[buffer(1)]]) {
    return shade(sample_textured(in.uv, source, nearest, filtered, draw), shading);
}

// Single-pass scene stages: the scene is attachment 1; attachment 0 (the target) is not written.

struct SceneOut {
    float4 scene [[color(1)]];
};

fragment SceneOut quad_solid_scene_fragment(QuadVertexOut in [[stage_in]], constant float4 &color [[buffer(0)]],
                                            constant Shading &shading [[buffer(1)]]) {
    return SceneOut{shade(color, shading)};
}

fragment SceneOut quad_textured_scene_fragment(QuadVertexOut in [[stage_in]],
                                               texture2d<float> source [[texture(0)]],
                                               sampler nearest [[sampler(0)]],
                                               sampler filtered [[sampler(1)]],
                                               constant TexturedDraw &draw [[buffer(0)]],
                                               constant Shading &shading [[buffer(1)]]) {
    return SceneOut{shade(sample_textured(in.uv, source, nearest, filtered, draw), shading)};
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
