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
    float4 up;         // xyz unit ground normal; w kind: 0 dry sand, 1 lunar regolith, 2 wet sand,
                       //   3 lunar regolith over polar ice (frost in the floor), 4 jetpack scour (a shallow dish, Moon),
                       //   5 the hollow a moved rock leaves where it sat, 6 a stretch of a pushed / rolled rock's drag track
    float4 misc;       // x depth (m), y seed, z rock marks: radius (5) / half-length (6), w half-width (m)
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
    bool scour = p.up.w > 3.5 && p.up.w < 4.5;
    float x = (c & 1u) ? (scour ? 1.7 : 0.12) : (scour ? -1.7 : -0.12);
    float y = (c & 2u) ? (scour ? 0.5 : 0.08) : (scour ? -0.5 : -0.08);
    float z = (c & 4u) ? (scour ? 1.7 : 0.24) : (scour ? -1.7 : -0.13);
    if (p.up.w > 4.5) {
        // rock marks: a box round the hollow / the track stretch, with room for the heaped rim
        float R = max(p.misc.z, 0.02), W = max(p.misc.w, 0.02);
        bool hollow = p.up.w < 5.5;
        float ex = hollow ? 1.6 * R : 1.8 * W;
        float ez = hollow ? 1.6 * R : R + 1.8 * W;
        float ey = max(0.15, hollow ? 0.6 * R : 0.6 * W) + 0.1;
        x = (c & 1u) ? ex : -ex;
        y = (c & 2u) ? ey : -ey;
        z = (c & 4u) ? ez : -ez;
    }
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

/// Lunar ground (regolith, and regolith over ice): cohesive, steep-walled prints, almost no sky light.
inline bool lunarKind(float kind) { return (kind > 0.5 && kind < 1.5) || kind > 2.5; }

/// The print's height field (m, relative to the undisturbed ground) at q.
inline float printH(float2 q, float side, float D, float kind) {
    float d = soleD(q, side);
    // walls: sand slumps to its angle of repose (~33°); regolith (cohesive, interlocking grains) holds steep walls
    float wall = lunarKind(kind) ? 0.45 * D : 1.4 * D;
    float inside = smoothstep(0.5 * wall, -0.5 * wall, d);
    // heel strike and toe-off press the ends a little deeper
    float ends = 1.0 + 0.25 * smoothstep(0.02, -0.05, q.y) + 0.2 * smoothstep(0.09, 0.14, q.y);
    // tread: chevron lugs across the sole press grooves into the floor
    float lug = smoothstep(0.35, 0.65, abs(fract(q.y * 38.0 + abs(q.x) * 22.0) - 0.5) * 2.0);
    float h = -D * inside * ends * (1.0 - 0.22 * lug * smoothstep(-0.004, -0.012, d));
    // the displaced sand heaped up just outside the edge
    float zr = (d - 0.6 * wall - 0.006) / (0.35 * wall + 0.005);
    float rim = exp(-zr * zr);
    h += D * 0.28 * rim;
    return h;
}

/// The jetpack's scour: a shallow round dish blown out of the regolith under the nozzles, its floor combed by radial
/// streaks where the exhaust ran outward, with a low lip of thrown-out grains round it (r = distance from centre, m).
inline float scourH(float2 q, float D, float seed) {
    float r = length(q);
    float a = atan2(q.y, q.x);
    float R = 1.15 + 0.12 * sin(a * 3.0 + seed * 6.0);                    // not a perfect circle (~2.3 m across)
    float bowl = 1.0 - smoothstep(0.15 * R, R, r);
    bowl = bowl * bowl * (3.0 - 2.0 * bowl);
    float streak = 0.5 + 0.5 * sin(a * 23.0 + seed * 11.0 + 3.0 * sin(a * 5.0 + seed));
    float h = -D * bowl * (1.0 - 0.25 * streak * smoothstep(0.1, 0.4, r));
    float zl = (r - 1.08 * R) / 0.18;
    h += D * 0.22 * exp(-zl * zl);
    return h;
}

/// The hollow a rock leaves where it sat: a round dish its own size (R), as deep as it was sunk in the dust, its floor
/// smooth and packed where the rock pressed it, a low rim of dust that had been heaped against it.
inline float hollowH(float2 q, float D, float R, float seed) {
    float a = atan2(q.y, q.x);
    float Rr = R * (1.0 + 0.08 * sin(a * 2.0 + seed * 7.0) + 0.05 * sin(a * 5.0 + seed * 3.0));   // a rock's outline
    float r = length(q) / Rr;
    float bowl = 1.0 - smoothstep(0.25, 1.0, r);
    bowl = bowl * bowl * (3.0 - 2.0 * bowl);
    float zl = (r - 1.12) / 0.2;
    return -D * bowl + D * 0.25 * exp(-zl * zl);
}

/// A stretch of a rock's drag track (half-length L along q.y, half-width W): a rounded groove ploughed through the
/// dust, combed by lines along it where the rock's lumps dragged, the dust pushed aside into low berms.
inline float furrowH(float2 q, float D, float L, float W, float seed) {
    float dz = max(abs(q.y) - L, 0.0);
    float d = length(float2(q.x, dz)) / W;
    float groove = 1.0 - smoothstep(0.35, 1.0, d);
    groove = groove * groove * (3.0 - 2.0 * groove);
    float comb = 0.5 + 0.5 * sin(q.x / W * 9.0 + seed * 5.0);
    float h = -D * groove * (1.0 - 0.3 * comb * smoothstep(0.1, 0.6, 1.0 - d));
    float zb = (d - 1.2) / 0.3;
    return h + D * 0.35 * exp(-zb * zb);
}

inline float printHeight(float2 q, float side, float D, float kind, float seed, float4 misc) {
    if (kind > 5.5) return furrowH(q, D, misc.z, misc.w, seed);
    if (kind > 4.5) return hollowH(q, D, misc.z, seed);
    return kind > 3.5 ? scourH(q, D, seed) : printH(q, side, D, kind);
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
    float side = p.centre.w, D = p.misc.x, kind = p.up.w, seed = p.misc.y;
    bool scour = kind > 3.5 && kind < 4.5;
    bool rockMark = kind > 4.5;
    float mR = max(p.misc.z, 0.02), mW = max(p.misc.w, 0.02);
    float onGround = 1.0 - (scour ? smoothstep(0.30, 0.45, abs(hz)) : smoothstep(0.03, 0.06, abs(hz)));
    float edge = scour ? 1.0 - smoothstep(1.45, 1.65, length(q))
                       : (1.0 - smoothstep(0.09, 0.115, abs(q.x))) * (1.0 - smoothstep(0.2, 0.235, q.y)) * smoothstep(-0.125, -0.1, q.y);
    if (rockMark) {
        // the ground only (the dust's own bumps under a big rock's mark: allow a little more height), out to the rim
        float tol = 0.05 + 0.12 * (kind < 5.5 ? mR : mW);
        onGround = 1.0 - smoothstep(tol, tol * 1.8, abs(hz));
        edge = kind < 5.5 ? 1.0 - smoothstep(1.35 * mR, 1.55 * mR, length(q))
                          : 1.0 - smoothstep(1.5, 1.75, length(float2(q.x, max(abs(q.y) - mR, 0.0))) / mW);
    }
    float k = p.fwd.w * onGround * edge;
    if (k < 0.004) return float4(1.0);
    // slope of the print's height field → the shaded normal
    const float e = scour ? 0.02 : (rockMark ? clamp(0.06 * (kind < 5.5 ? mR : mW), 0.003, 0.03) : 0.0025);
    float h0 = printHeight(q, side, D, kind, seed, p.misc);
    float hx = (printHeight(q + float2(e, 0.0), side, D, kind, seed, p.misc) - printHeight(q - float2(e, 0.0), side, D, kind, seed, p.misc)) / (2.0 * e);
    float hy = (printHeight(q + float2(0.0, e), side, D, kind, seed, p.misc) - printHeight(q - float2(0.0, e), side, D, kind, seed, p.misc)) / (2.0 * e);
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
            float s = (0.008 * float(i * i) * 0.6 + 0.004) * (scour ? 8.0 : (rockMark ? max(6.0 * (kind < 5.5 ? mR : mW), 1.0) : 1.0));
            float hs = printHeight(q + dir * s, side, D, kind, seed, p.misc);
            vis *= 1.0 - smoothstep(0.0, 0.0025, hs - (h0 + s * rise));
        }
    }
    // ambient share of the light on open ground: the sky on the Earth, only the sunlit dust round about on the Moon
    float moon = lunarKind(kind) ? 1.0 : 0.0;
    float A = mix(0.32, 0.06, moon);
    float ao = 1.0 - 0.35 * clamp(-h0 / max(D, 1e-3), 0.0, 1.0);
    float before = A + S * max(nl0, 0.0);
    float after = A * ao + S * max(dot(n, L), 0.0) * vis;
    float ratio = after / max(before, 1e-3);
    // packed floor: compacted sand is a shade darker; wet sand darker still (the water squeezed up into the print)
    float floorK = smoothstep(0.0, -0.4 * D, h0);
    // (on the Moon the pressed floor is darker too: crushed, smoothed grains lose the fluffy surface's bright backscatter)
    ratio *= 1.0 - floorK * (kind > 1.5 && kind < 2.5 ? 0.16 : (moon > 0.5 ? 0.12 : 0.05));
    float hi = 2.6;
    if (kind > 2.5 && kind < 3.5) {
        // polar ice under the crust: the boot breaks through to white frost, patchy, brightest at heel and ball
        float2 g = q * 90.0 + seed * 17.0;
        float n = fract(sin(dot(floor(g), float2(12.9898, 78.233))) * 43758.5453);
        float frost = floorK * smoothstep(0.25, 0.75, n * 0.6 + 0.4 * floorK);
        ratio *= 1.0 + 3.6 * frost;
        hi = 6.0;
    }
    ratio = clamp(ratio, 0.15, hi);
    return float4(mix(float3(1.0), float3(ratio), k), 1.0);
}
