#include "ShaderCommon.h"
using namespace metal;

// Prints.metal — Pot's boot prints pressed into sand and lunar regolith, as deferred decals over the resolved HDR
// image: each print's box is drawn (back faces), every pixel inside it is put back into the print's frame from the
// depth buffer, and the light is re-shaded for the print's own little height field (heel, ball, five toe pads, the
// tread lugs, the sand pushed up round the edge): the wall facing the light brightens, the far wall and the floor
// darken, at a low Sun the floor fills with shadow. The result multiplies the image (blend dst × src), so it works on
// whatever the ground's own shader drew. Engine side: GameEngine+Explore (footfalls → potPrints), Renderer.drawPrints.

struct PrintInst {
    float4 centre;     // xyz ankle point on the ground, camera-relative; w side (−1 / +1: the soles are handed)
    float4 fwd;        // xyz unit, along the boot (toe); w strength 0…1 (fading)
    float4 up;         // xyz unit ground normal; w kind: 0 dry sand, 1 lunar regolith, 2 wet sand
    float4 misc;       // x depth (m), y seed, z, w unused
};

struct PrintOut {
    float4 position [[position]];
    uint iid [[flat]];
};

// box corners: bit 0 → x (across), bit 1 → y (up), bit 2 → z (along); 12 triangles wound counter-clockwise outward
constant uchar kBoxIdx[36] = { 1,3,7, 1,7,5,  0,4,6, 0,6,2,  2,6,7, 2,7,3,  0,1,5, 0,5,4,  4,5,7, 4,7,6,  0,2,3, 0,3,1 };

vertex PrintOut printVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                            constant FrameUniforms& f [[buffer(1)]],
                            constant PrintInst* prints [[buffer(2)]]) {
    PrintInst p = prints[iid];
    uint c = kBoxIdx[vid];
    float3 up = p.up.xyz, fw = p.fwd.xyz;
    float3 ac = normalize(cross(up, fw));                 // right-handed (across, up, along): winding stays outward
    float x = (c & 1u) ? 0.12 : -0.12;
    float y = (c & 2u) ? 0.08 : -0.08;
    float z = (c & 4u) ? 0.24 : -0.13;
    float3 w = p.centre.xyz + ac * x + up * y + fw * z;
    PrintOut o;
    o.position = f.viewProj * float4(w, 1.0);
    o.iid = iid;
    return o;
}

// the five toe pads (across, along) and radii, the big toe inner (−x), splayed slightly
constant float2 kToeC[5] = { float2(-0.040, 0.142), float2(-0.016, 0.155), float2(0.007, 0.152), float2(0.027, 0.144), float2(0.044, 0.131) };
constant float2 kToeR[5] = { float2(0.019, 0.022), float2(0.014, 0.018), float2(0.013, 0.016), float2(0.012, 0.015), float2(0.011, 0.013) };

inline float ellipseD(float2 q, float2 c, float2 r) {
    float2 d = (q - c) / r;
    return (length(d) - 1.0) * min(r.x, r.y);
}

inline float smin2(float a, float b, float k) {
    float h = clamp(0.5 + 0.5 * (b - a) / k, 0.0, 1.0);
    return mix(b, a, h) - k * h * (1.0 - h);
}

/// Signed distance (m, < 0 inside) to the sole: heel, ball and five toe pads (Pot's boots, tools/pot/gen_pot.py).
/// q = (across, along); the big toe on the inner side (side mirrors across).
inline float soleD(float2 q, float side) {
    q.x *= side;
    float d = smin2(ellipseD(q, float2(0.0, -0.005), float2(0.056, 0.062)), ellipseD(q, float2(0.0, 0.072), float2(0.059, 0.05)), 0.03);
    for (int i = 0; i < 5; i++) d = smin2(d, ellipseD(q, kToeC[i], kToeR[i]), 0.006);
    return d;
}

/// The print's height field (m, relative to the undisturbed ground) at q.
inline float printH(float2 q, float side, float D, float kind) {
    float d = soleD(q, side);
    // walls: sand slumps to its angle of repose (~33°); regolith (cohesive, interlocking grains) holds steep walls
    float wall = kind > 0.5 && kind < 1.5 ? 0.45 * D : 1.4 * D;
    float inside = smoothstep(0.5 * wall, -0.5 * wall, d);
    // heel strike and toe-off press the ends a little deeper
    float ends = 1.0 + 0.25 * smoothstep(0.02, -0.05, q.y) + 0.2 * smoothstep(0.09, 0.14, q.y);
    // tread: chevron lugs across the sole press grooves into the floor
    float lug = smoothstep(0.35, 0.65, abs(fract(q.y * 38.0 + abs(q.x) * 22.0) - 0.5) * 2.0);
    float h = -D * inside * ends * (1.0 - 0.22 * lug * smoothstep(-0.004, -0.012, d));
    // the displaced sand heaped up just outside the edge
    float rim = exp(-pow((d - 0.6 * wall - 0.006) / (0.35 * wall + 0.005), 2.0));
    h += D * 0.28 * rim;
    return h;
}

fragment float4 printFragment(PrintOut in [[stage_in]],
                              constant FrameUniforms& f [[buffer(1)]],
                              constant PrintInst* prints [[buffer(2)]],
                              depth2d<float> depthTex [[texture(0)]],
                              depth2d<float> shadowMap [[texture(1)]]) {
    PrintInst p = prints[in.iid];
    uint2 px = min(uint2(in.position.xy), uint2(depthTex.get_width() - 1, depthTex.get_height() - 1));
    float dz = depthTex.read(px);
    if (dz <= 0.0) return float4(1.0);
    float2 uv = (float2(px) + 0.5) / float2(depthTex.get_width(), depthTex.get_height());
    float4 w = f.invViewProj * float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, dz, 1.0);
    float3 wp = w.xyz / w.w;
    float3 up = p.up.xyz, fw = p.fwd.xyz;
    float3 ac = normalize(cross(up, fw));
    float3 rel = wp - p.centre.xyz;
    float2 q = float2(dot(rel, ac), dot(rel, fw));
    float hz = dot(rel, up);
    // only the ground itself: not his boot standing in the print, not anything above or below
    float onGround = 1.0 - smoothstep(0.03, 0.06, abs(hz));
    float edge = (1.0 - smoothstep(0.09, 0.115, abs(q.x))) * (1.0 - smoothstep(0.2, 0.235, q.y)) * smoothstep(-0.125, -0.1, q.y);
    float k = p.fwd.w * onGround * edge;
    if (k < 0.004) return float4(1.0);
    float side = p.centre.w, D = p.misc.x, kind = p.up.w;
    // slope of the print's height field → the shaded normal
    const float e = 0.0025;
    float h0 = printH(q, side, D, kind);
    float hx = (printH(q + float2(e, 0.0), side, D, kind) - printH(q - float2(e, 0.0), side, D, kind)) / (2.0 * e);
    float hy = (printH(q + float2(0.0, e), side, D, kind) - printH(q - float2(0.0, e), side, D, kind)) / (2.0 * e);
    float3 n = normalize(up - ac * hx - fw * hy);
    float3 L = normalize(f.lightDir.xyz);
    float nl0 = dot(up, L);
    // sunlit at all? (the shadow map: Pot's own shadow, rocks), and the ground's own slope away from the light
    constexpr sampler cmp(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::less_equal);
    float4 sp4 = f.lightViewProj * float4(wp, 1.0);
    float3 sp = sp4.xyz / max(sp4.w, 1e-4);
    float2 suv = float2(sp.x * 0.5 + 0.5, 0.5 - sp.y * 0.5);
    float sh = 1.0;
    if (suv.x > 0.0 && suv.x < 1.0 && suv.y > 0.0 && suv.y < 1.0 && sp.z < 1.0) sh = shadowMap.sample_compare(cmp, suv, sp.z - 0.002);
    float S = (f.lightDir.w > 0.0 ? 1.0 : 0.0) * sh * smoothstep(0.0, 0.08, nl0);
    // the print's own walls shade its floor when the light is low: march toward the light over the height field
    float vis = 1.0;
    float2 Lt = float2(dot(L, ac), dot(L, fw));
    float lt = length(Lt);
    if (lt > 1e-3 && S > 0.0) {
        float2 dir = Lt / lt;
        float rise = max(nl0, 0.0) / lt;                  // height gained per metre toward the light
        for (int i = 1; i <= 5; i++) {
            float s = 0.008 * float(i * i) * 0.6 + 0.004;
            float hs = printH(q + dir * s, side, D, kind);
            vis *= 1.0 - smoothstep(0.0, 0.0025, hs - (h0 + s * rise));
        }
    }
    // ambient share of the light on open ground: the sky on the Earth, only the sunlit dust round about on the Moon
    float moon = kind > 0.5 && kind < 1.5 ? 1.0 : 0.0;
    float A = mix(0.32, 0.06, moon);
    float ao = 1.0 - 0.35 * clamp(-h0 / max(D, 1e-3), 0.0, 1.0);
    float before = A + S * max(nl0, 0.0);
    float after = A * ao + S * max(dot(n, L), 0.0) * vis;
    float ratio = after / max(before, 1e-3);
    // packed floor: compacted sand is a shade darker; wet sand darker still (the water squeezed up into the print)
    float floorK = smoothstep(0.0, -0.4 * D, h0);
    ratio *= 1.0 - floorK * (kind > 1.5 ? 0.16 : 0.05);
    ratio = clamp(ratio, 0.15, 2.6);
    return float4(mix(float3(1.0), float3(ratio), k), 1.0);
}
