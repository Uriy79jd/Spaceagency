#include "ShaderCommon.h"

// Manual-flight steering rings (Juno-style): blue vertical pitch ring, orange horizontal heading ring, tick marks,
// nose / prograde / retrograde spokes. Each instance is one line segment (two camera-relative points, w = colour
// index + 0.999 × alpha) expanded in the vertex shader into a screen-aligned quad of constant on-screen width
// (RingUniforms.params.x × screen height), so the lines stay thin and crisp at any distance. Additive into the HDR
// target with no depth test (always visible over the craft), drawn last in the main pass; bloom gives the glow.

struct RingVOut {
    float4 position [[position]];
    float edge;              // −1 … 1 across the line
    float colour;            // colour index
    float alpha;
};

vertex RingVOut steeringRingVertex(uint vid [[vertex_id]],
                                   uint iid [[instance_id]],
                                   constant float4* pts [[buffer(0)]],
                                   constant FrameUniforms& f [[buffer(1)]],
                                   constant RingUniforms& r [[buffer(2)]]) {
    float4 a = pts[iid * 2];
    float4 b = pts[iid * 2 + 1];
    float4 ca = f.viewProj * float4(a.xyz, 1.0);
    float4 cb = f.viewProj * float4(b.xyz, 1.0);
    // keep both ends in front of the camera (a segment crossing the eye plane is clipped to it)
    float wMin = 1e-3;
    if (ca.w < wMin && cb.w < wMin) {
        RingVOut o;
        o.position = float4(0.0, 0.0, -2.0, 1.0);
        o.edge = 0.0; o.colour = 0.0; o.alpha = 0.0;
        return o;
    }
    if (ca.w < wMin) { float t = (wMin - ca.w) / (cb.w - ca.w); ca = mix(ca, cb, t); }
    if (cb.w < wMin) { float t = (wMin - cb.w) / (ca.w - cb.w); cb = mix(cb, ca, t); }
    float2 sa = ca.xy / ca.w;
    float2 sb = cb.xy / cb.w;
    // direction in pixels (aspect-correct), then the half-width offset back in NDC
    float2 px = (sb - sa) * f.screen.xy * 0.5;
    float len = length(px);
    float2 dir = len > 1e-4 ? px / len : float2(1.0, 0.0);
    float2 nrm = float2(-dir.y, dir.x);
    float halfPx = 0.5 * r.params.x * f.screen.y;
    bool endB = vid >= 2u;
    float side = (vid & 1u) != 0u ? 1.0 : -1.0;
    float4 c = endB ? cb : ca;
    float2 offPx = nrm * side * halfPx + dir * (endB ? halfPx : -halfPx);   // square caps so segments join
    float2 offNdc = offPx * 2.0 * f.screen.zw;
    c.xy += offNdc * c.w;
    // no depth test: put it on the near side so nothing clips it
    c.z = c.w * 0.999;
    float w = endB ? b.w : a.w;
    RingVOut o;
    o.position = c;
    o.edge = side;
    o.colour = floor(w);
    o.alpha = (w - floor(w)) / 0.999;
    return o;
}

fragment float4 steeringRingFragment(RingVOut in [[stage_in]],
                                     constant RingUniforms& r [[buffer(2)]]) {
    int idx = clamp(int(in.colour + 0.5), 0, 4);
    float3 base = r.colors[idx].rgb;
    // bright core, soft falloff to the edges (anti-aliased, reads as a glowing thread)
    float e = 1.0 - abs(in.edge);
    float core = smoothstep(0.0, 0.55, e);
    float3 c = base * r.params.y * in.alpha * (0.25 + 0.75 * core);
    return float4(c, 1.0);
}
