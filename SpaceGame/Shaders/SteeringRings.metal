#include "ShaderCommon.h"

// Manual-flight steering rings, Juno look (Ren 2026-12-02 13:08): a cyan pitch ring and an orange heading ring drawn
// in 3-D around the craft (so they read as ellipses in perspective), thin crisp anti-aliased lines (~1.5–2 px),
// softly translucent (premultiplied alpha, not additive), a faint glow, and the half of each ring behind the craft
// faded. No ticks: the markers are small flat chevrons drawn by the HUD. Each instance is one line segment (two
// camera-relative points, w = colour index + 0.999 × alpha) expanded into a screen-aligned quad; no depth test.

struct RingVOut {
    float4 position [[position]];
    float edgePx;            // signed distance from the line centre, pixels
    float halfPx;            // half the core line width, pixels
    float colour;            // colour index
    float alpha;             // segment alpha × behind-the-craft fade
};

static float ringFade(float3 p, constant RingUniforms& r) {
    float rad = max(r.centre.w, 1e-3);
    float3 c = r.centre.xyz;
    float lc = length(c);
    if (lc < 1e-3) return 1.0;
    float t = dot(p - c, c / lc) / rad;               // > 0: farther from the camera than the craft centre
    return mix(1.0, 0.3, smoothstep(-0.15, 0.45, t));
}

vertex RingVOut steeringRingVertex(uint vid [[vertex_id]],
                                   uint iid [[instance_id]],
                                   constant float4* pts [[buffer(0)]],
                                   constant FrameUniforms& f [[buffer(1)]],
                                   constant RingUniforms& r [[buffer(2)]]) {
    float4 a = pts[iid * 2];
    float4 b = pts[iid * 2 + 1];
    float4 ca = f.viewProj * float4(a.xyz, 1.0);
    float4 cb = f.viewProj * float4(b.xyz, 1.0);
    float wMin = 1e-3;
    if (ca.w < wMin && cb.w < wMin) {
        RingVOut o;
        o.position = float4(0.0, 0.0, -2.0, 1.0);
        o.edgePx = 0.0; o.halfPx = 1.0; o.colour = 0.0; o.alpha = 0.0;
        return o;
    }
    if (ca.w < wMin) { float t = (wMin - ca.w) / (cb.w - ca.w); ca = mix(ca, cb, t); }
    if (cb.w < wMin) { float t = (wMin - cb.w) / (ca.w - cb.w); cb = mix(cb, ca, t); }
    float2 sa = ca.xy / ca.w;
    float2 sb = cb.xy / cb.w;
    float2 px = (sb - sa) * f.screen.xy * 0.5;
    float len = length(px);
    float2 dir = len > 1e-4 ? px / len : float2(1.0, 0.0);
    float2 nrm = float2(-dir.y, dir.x);
    float corePx = max(0.5 * r.params.x * f.screen.y, 0.6);
    float quadPx = corePx * 3.0 + 1.5;                 // room for the anti-aliased edge and the faint glow
    bool endB = vid >= 2u;
    float side = (vid & 1u) != 0u ? 1.0 : -1.0;
    float4 c = endB ? cb : ca;
    float2 offPx = nrm * side * quadPx + dir * (endB ? corePx : -corePx);
    float2 offNdc = offPx * 2.0 * f.screen.zw;
    c.xy += offNdc * c.w;
    c.z = c.w * 0.999;
    float4 src = endB ? b : a;
    RingVOut o;
    o.position = c;
    o.edgePx = side * quadPx;
    o.halfPx = corePx;
    o.colour = floor(src.w);
    o.alpha = (src.w - floor(src.w)) / 0.999 * ringFade(src.xyz, r);
    return o;
}

fragment float4 steeringRingFragment(RingVOut in [[stage_in]],
                                     constant RingUniforms& r [[buffer(2)]]) {
    int idx = clamp(int(in.colour + 0.5), 0, 4);
    float3 base = r.colors[idx].rgb;
    float d = abs(in.edgePx);
    float core = clamp(in.halfPx + 0.5 - d, 0.0, 1.0);               // 1-px anti-aliased edge
    float glow = r.params.w * exp(-(d * d) / max(in.halfPx * in.halfPx * 4.0, 1e-3));
    float a = clamp(core * r.params.z + glow, 0.0, 1.0) * in.alpha;
    return float4(base * r.params.y * a, a);
}
