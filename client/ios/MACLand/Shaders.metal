#include <metal_stdlib>
using namespace metal;

// Spike S2 scene: each panel is a textured quad placed by a rect in normalized device coordinates.

struct PanelUniforms {
    float4 rect;   // x, y, width, height in NDC (y up)
};

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex VertexOut panelVertex(uint vid [[vertex_id]], constant PanelUniforms &u [[buffer(0)]]) {
    float2 corners[4] = { float2(0, 0), float2(1, 0), float2(0, 1), float2(1, 1) };
    float2 c = corners[vid];
    VertexOut out;
    out.position = float4(u.rect.x + c.x * u.rect.z, u.rect.y + u.rect.w - c.y * u.rect.w, 0, 1);
    out.uv = c;
    return out;
}

fragment float4 panelFragment(VertexOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
    constexpr sampler s(filter::linear, mip_filter::none, address::clamp_to_edge);
    return tex.sample(s, in.uv);   // premultiplied alpha from Skia
}

// Spike S3 scene (one eye at a time): panels as textured quads in the world, a head-locked reticle,
// and a procedural sky with a 15° grid so head tracking is easy to judge.

vertex VertexOut sceneVertex(uint vid [[vertex_id]], constant float4x4 &mvp [[buffer(0)]]) {
    float2 corners[4] = { float2(0, 0), float2(1, 0), float2(0, 1), float2(1, 1) };
    float2 c = corners[vid];
    VertexOut out;
    out.position = mvp * float4(c.x - 0.5, 0.5 - c.y, 0, 1);
    out.uv = c;
    return out;
}

fragment float4 scenePanel(VertexOut in [[stage_in]], texture2d<float> tex [[texture(0)]], sampler s [[sampler(0)]]) {
    return tex.sample(s, in.uv);   // premultiplied alpha, trilinear + anisotropic (D49)
}

fragment float4 sceneReticle(VertexOut in [[stage_in]]) {
    float d = length(in.uv - 0.5) * 2;
    float a = 1 - smoothstep(0.7, 1.0, d);
    return float4(a, a, a, a) * 0.95;
}

struct SkyOut {
    float4 position [[position]];
    float2 ndc;
};

vertex SkyOut skyVertex(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2) * 2 - 1;   // full-screen triangle
    SkyOut out;
    out.position = float4(p, 1, 1);
    out.ndc = p;
    return out;
}

fragment float4 skyFragment(SkyOut in [[stage_in]], constant float4x4 &invViewProj [[buffer(0)]]) {
    float4 p = invViewProj * float4(in.ndc, 1, 1);
    float3 dir = normalize(p.xyz / p.w);
    float up = dir.y;
    float3 top = float3(0.05, 0.08, 0.20), horizon = float3(0.16, 0.20, 0.34), floorColor = float3(0.04, 0.05, 0.08);
    float3 c = up >= 0 ? mix(horizon, top, pow(up, 0.6)) : mix(horizon * 0.6, floorColor, pow(-up, 0.5));
    // 15° grid in yaw and pitch.
    float yaw = atan2(dir.x, -dir.z) * 57.2958, pitch = asin(clamp(up, -1.0, 1.0)) * 57.2958;
    float2 g = float2(yaw, pitch) / 15;
    float2 w = fwidth(g);
    float2 line = 1 - smoothstep(float2(0), w * 1.5, abs(fract(g + 0.5) - 0.5));
    c += max(line.x, line.y) * 0.06;
    return float4(c, 1);
}
