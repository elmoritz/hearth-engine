#include <metal_stdlib>
using namespace metal;

// Quads in target pixels (origin top-left, y down), composited into the scene attachment, then the final stage
// writes the target. Single pass: the scene is attachment 1, memoryless, and the final stage reads it through
// [[color(1)]] (programmable blending). Two passes (D18): the scene is a stored texture the final stage samples.
// Blending is the pipeline's (E-PASS-3); values are otherwise written verbatim, no colour space (D1 is open).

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

vertex QuadVertexOut quad_vertex(QuadVertexIn in [[stage_in]], constant QuadFrameUniforms &frame [[buffer(1)]]) {
    QuadVertexOut out;
    float2 ndc = in.position / frame.targetSize * 2.0 - 1.0;
    out.position = float4(ndc.x, -ndc.y, 0.0, 1.0);
    out.uv = in.uv;
    return out;
}

// Two-pass scene stages: the scene texture is attachment 0.

fragment float4 quad_solid_fragment(QuadVertexOut in [[stage_in]], constant float4 &color [[buffer(0)]]) {
    return color;
}

// The one textured path. Sampling is clamped inside the region (FramePlan.clampInset: half a texel of the coarsest
// level a linear footprint reads, half a level-0 texel for nearest), at an explicit level, so no footprint reaches a texel outside the region (E-TEX-3). A straight page is premultiplied
// after sampling, a premultiplied one never (TexturePolicy.sampling, provisional until HE-3); an sRGB page is
// decoded by its format.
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
                                       constant TexturedDraw &draw [[buffer(0)]]) {
    return sample_textured(in.uv, source, nearest, filtered, draw);
}

// Single-pass scene stages: the scene is attachment 1; attachment 0 (the target) is not written.

struct SceneOut {
    float4 scene [[color(1)]];
};

fragment SceneOut quad_solid_scene_fragment(QuadVertexOut in [[stage_in]], constant float4 &color [[buffer(0)]]) {
    return SceneOut{color};
}

fragment SceneOut quad_textured_scene_fragment(QuadVertexOut in [[stage_in]],
                                               texture2d<float> source [[texture(0)]],
                                               sampler nearest [[sampler(0)]],
                                               sampler filtered [[sampler(1)]],
                                               constant TexturedDraw &draw [[buffer(0)]]) {
    return SceneOut{sample_textured(in.uv, source, nearest, filtered, draw)};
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

fragment float4 final_fetch_fragment(FinalVertexOut in [[stage_in]], float4 scene [[color(1)]]) {
    return scene;
}

fragment float4 final_sample_fragment(FinalVertexOut in [[stage_in]], texture2d<float> scene [[texture(0)]]) {
    return scene.read(uint2(in.position.xy));
}
