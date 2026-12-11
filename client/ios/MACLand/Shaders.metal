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
