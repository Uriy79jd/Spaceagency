#pragma once
#include <metal_stdlib>
using namespace metal;

// Ground detail layers (Renderer+Ground.swift, tools/ground/gen_ground.py): two texture2d_arrays, 8 slices each.
// albedo (sRGB) and normal + height (R,G normal x,y as 0.5 + 0.5 n, +y up the image; B height 0..1).
// Layers: 0 grass, 1 dry grass, 2 dirt, 3 sand, 4 rock, 5 gravel, 6 old cracked concrete, 7 forest floor.
// The terrain keeps its procedural colours at every scale; close up these textures modulate that colour
// (texture / layer mean), bend the normal and, nearest the camera, give the surface real depth with parallax
// occlusion mapping, so pebbles stand up, cracks sink in and grass tufts overlap instead of looking printed on.

#define GROUND_LAYERS 8
#define GL_GRASS 0
#define GL_DRYGRASS 1
#define GL_DIRT 2
#define GL_SAND 3
#define GL_ROCK 4
#define GL_GRAVEL 5
#define GL_CONCRETE 6
#define GL_LITTER 7

// mean linear albedo of each layer (gen_ground.py prints them)
constant float3 kGroundMean[GROUND_LAYERS] = {
    float3(0.174, 0.224, 0.079), float3(0.343, 0.306, 0.182), float3(0.276, 0.211, 0.146), float3(0.652, 0.579, 0.440),
    float3(0.351, 0.320, 0.279), float3(0.260, 0.248, 0.228), float3(0.439, 0.419, 0.390), float3(0.230, 0.170, 0.093)};
// metres per tile: every size divides 4096, so the camera-origin wrap (TerrainParams.detail) never shifts the pattern
constant float kGroundTile[GROUND_LAYERS] = {2.0, 2.0, 4.0, 2.0, 8.0, 2.0, 4.0, 4.0};
// normal map strength
constant float kGroundBump[GROUND_LAYERS] = {0.9, 0.85, 1.0, 0.8, 1.25, 1.15, 1.0, 1.0};
// parallax depth (m) between the lowest and the highest texel
constant float kGroundDepth[GROUND_LAYERS] = {0.035, 0.03, 0.025, 0.012, 0.09, 0.04, 0.02, 0.035};

/// Move weight toward layer i by t (0..1): the material picker in Terrain.metal follows its own colour blends.
inline void gwMix(thread float* g, int i, float t) {
    for (int k = 0; k < GROUND_LAYERS; k++) g[k] *= 1.0 - t;
    g[i] += t;
}

struct GroundOut {
    float3 albMul;     // multiply the procedural albedo by this
    float3 pert;       // world-space normal perturbation (add, then normalise)
    float height;      // blended height 0..1 (cavities darker / rougher)
    float amount;      // 0 = no texture here (far away / no layer)
};

struct GroundTap {
    float3 alb;
    float3 pert;
    float h;
};

/// Triplanar tap of layer L at world point q (camera-mod-4096 origin), with explicit gradients (q's screen derivatives
/// taken in uniform control flow by the caller). bw = plane weights (x, y, z), sg = sign of the normal per axis.
inline GroundTap groundTap(texture2d_array<float> ta, texture2d_array<float> tn, float3 q, float3 dqx, float3 dqy,
                           float3 bw, float3 sg, int L, float uvScale) {
    constexpr sampler sm(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
    float s = uvScale / kGroundTile[L];
    float3 p = q * s, px = dqx * s, py = dqy * s;
    GroundTap o;
    o.alb = float3(0.0); o.pert = float3(0.0); o.h = 0.0;
    if (bw.y > 0.0) {
        float2 uv = float2(p.x * sg.y, p.z);
        gradient2d g(float2(px.x * sg.y, px.z), float2(py.x * sg.y, py.z));
        float4 n = tn.sample(sm, uv, uint(L), g);
        float2 t = n.xy * 2.0 - 1.0;
        o.pert += bw.y * (t.x * float3(sg.y, 0.0, 0.0) + t.y * float3(0.0, 0.0, -1.0));
        o.h += bw.y * n.z;
        o.alb += bw.y * ta.sample(sm, uv, uint(L), g).rgb;
    }
    if (bw.x > 0.0) {
        float2 uv = float2(-p.z * sg.x, -p.y);
        gradient2d g(float2(-px.z * sg.x, -px.y), float2(-py.z * sg.x, -py.y));
        float4 n = tn.sample(sm, uv, uint(L), g);
        float2 t = n.xy * 2.0 - 1.0;
        o.pert += bw.x * (t.x * float3(0.0, 0.0, -sg.x) + t.y * float3(0.0, 1.0, 0.0));
        o.h += bw.x * n.z;
        o.alb += bw.x * ta.sample(sm, uv, uint(L), g).rgb;
    }
    if (bw.z > 0.0) {
        float2 uv = float2(p.x * sg.z, -p.y);
        gradient2d g(float2(px.x * sg.z, -px.y), float2(py.x * sg.z, -py.y));
        float4 n = tn.sample(sm, uv, uint(L), g);
        float2 t = n.xy * 2.0 - 1.0;
        o.pert += bw.z * (t.x * float3(sg.z, 0.0, 0.0) + t.y * float3(0.0, 1.0, 0.0));
        o.h += bw.z * n.z;
        o.alb += bw.z * ta.sample(sm, uv, uint(L), g).rgb;
    }
    return o;
}

/// Parallax occlusion on the top (y) projection: march the view ray down into layer L's height field and return the
/// world offset (metres, in the x-z plane) where it hits. Steps by tier; nothing beyond a few metres of footprint.
inline float3 groundParallax(texture2d_array<float> tn, float3 q, float3 dqx, float3 dqy, float3 V, float sgy, int L, int steps) {
    constexpr sampler sm(filter::linear, mip_filter::linear, address::repeat);
    float3 T = float3(sgy, 0.0, 0.0), B = float3(0.0, 0.0, -1.0), Nn = float3(0.0, sgy, 0.0);
    float3 vt = float3(dot(V, T), dot(V, B), max(dot(V, Nn), 0.25));
    float D = kGroundDepth[L];
    float2 slide = -vt.xy / vt.z * D;                       // tangent-plane metres across the full depth
    float s = 1.0 / kGroundTile[L];
    float2 uv0 = float2(q.x * sgy, q.z) * s;
    gradient2d g(float2(dqx.x * sgy, dqx.z) * s, float2(dqy.x * sgy, dqy.z) * s);
    float dStep = 1.0 / float(steps);
    float depth = 0.0, prevDepth = 0.0, prevDiff = 0.0;
    float2 off = float2(0.0);
    for (int i = 0; i <= steps; i++) {
        float2 o = slide * depth;
        float2 uv = uv0 + float2(o.x * sgy, -o.y) * s;
        float hgt = tn.sample(sm, uv, uint(L), g).z;
        float diff = (1.0 - hgt) - depth;                   // > 0: still above the surface
        if (diff <= 0.0) {
            float t = prevDiff / max(prevDiff - diff, 1e-4);  // linear refinement between the last two steps
            float dd = mix(prevDepth, depth, t);
            off = slide * dd;
            break;
        }
        prevDepth = depth; prevDiff = diff;
        depth += dStep;
        off = slide * depth;
    }
    return off.x * T + off.y * B;
}

/// The two strongest layers of g[], height-blended, triplanar, with parallax nearest the camera.
/// q: camera-mod-4096 world point; dqx/dqy its screen derivatives; N the (geometric) surface normal; V toward the eye;
/// footprint metres per pixel; tier 3…5 (terrain detail octaves: 5 = High).
inline GroundOut groundDetail(texture2d_array<float> ta, texture2d_array<float> tn, thread const float* g,
                              float3 q, float3 dqx, float3 dqy, float3 N, float3 V, float footprint, int tier) {
    GroundOut o;
    o.albMul = float3(1.0); o.pert = float3(0.0); o.height = 0.5; o.amount = 0.0;
    int i0 = 0, i1 = 1;
    float w0 = -1.0, w1 = -1.0;
    for (int k = 0; k < GROUND_LAYERS; k++) {
        float w = g[k];
        if (w > w0) { w1 = w0; i1 = i0; w0 = w; i0 = k; }
        else if (w > w1) { w1 = w; i1 = k; }
    }
    float wsum = w0 + max(w1, 0.0);
    if (w0 < 0.02) return o;
    float tile = kGroundTile[i0];
    // full strength while a tile spans 80+ px, gone by ~10 px (mips alone would leave a visibly repeating carpet)
    float fade = (1.0 - smoothstep(tile / 80.0, tile / 10.0, footprint)) * clamp(wsum, 0.0, 1.0);
    // plane weights: sharp triplanar, weak planes dropped
    float3 bw = pow(abs(N), float3(4.0));
    bw /= (bw.x + bw.y + bw.z);
    bw = select(bw, float3(0.0), bw < 0.06);
    bw /= max(bw.x + bw.y + bw.z, 1e-4);
    float3 sg = select(float3(1.0), float3(-1.0), N < 0.0);
    // past the close-up textures the ground would read as flat paint: the dominant layer, sampled at 12× its size,
    // keeps a breakup of patches (tufts, stones, cracks, scree) and a little relief out to a kilometre or two
    GroundOut far = o;
    float farT = tile * 12.0;
    float farF = (1.0 - smoothstep(farT / 60.0, farT / 6.0, footprint)) * clamp(wsum, 0.0, 1.0);
    if (farF > 0.01 && fade < 0.99) {
        GroundTap big = groundTap(ta, tn, q, dqx, dqy, bw, sg, i0, 1.0 / 12.0);
        far.albMul = mix(float3(1.0), clamp(big.alb / kGroundMean[i0], 0.5, 1.8), 0.75);
        far.pert = big.pert * kGroundBump[i0] * 0.5;
        far.height = big.h;
        far.amount = farF;
    }
    if (fade <= 0.0) return far;
    float tB = max(w1, 0.0) / max(wsum, 1e-4);

    // parallax: the ray dips into the dominant layer's height field (ground facing up, close, Medium and High)
    float3 qp = q;
    float pom = (1.0 - smoothstep(0.004, 0.014, footprint)) * smoothstep(0.75, 0.9, bw.y);
    if (tier >= 4 && pom > 0.0 && tB < 0.85) {
        float3 off = groundParallax(tn, q, dqx, dqy, V, sg.y, i0, tier >= 5 ? 20 : 10);
        qp = q + off * pom;
    }
    GroundTap a = groundTap(ta, tn, qp, dqx, dqy, bw, sg, i0, 1.0);
    GroundTap b = a;
    if (tB > 0.02) b = groundTap(ta, tn, qp, dqx, dqy, bw, sg, i1, 1.0);
    // height blend: where both layers meet, the higher texels win (grass over dirt, pebbles over sand)
    float da = a.h + (1.0 - tB), db = b.h + tB;
    float m = max(da, db) - 0.25;
    float ka = max(da - m, 0.0), kb = max(db - m, 0.0);
    float t = kb / max(ka + kb, 1e-4);
    float3 ma = clamp(a.alb / kGroundMean[i0], 0.3, 2.4);
    float3 mb = clamp(b.alb / kGroundMean[i1], 0.3, 2.4);
    float3 mul = mix(ma, mb, t);
    // break the repeat: a second, much larger copy of the dominant layer tints whole tiles differently (High only)
    if (tier >= 5 && bw.y > 0.5) {
        GroundTap big = groundTap(ta, tn, q, dqx, dqy, float3(0.0, 1.0, 0.0), sg, i0, 0.137);
        mul *= mix(float3(1.0), clamp(big.alb / kGroundMean[i0], 0.6, 1.6), 0.45);
    }
    o.albMul = mul;
    o.pert = mix(a.pert * kGroundBump[i0], b.pert * kGroundBump[i1], t);
    o.height = mix(a.h, b.h, t);
    o.amount = fade;
    if (far.amount > 0.0) {
        // hand over from the close-up textures to the far breakup across the near fade
        o.albMul = mix(far.albMul, o.albMul, fade);
        o.pert = mix(far.pert, o.pert, fade);
        o.height = mix(far.height, o.height, fade);
        o.amount = max(fade, far.amount);
    }
    return o;
}
