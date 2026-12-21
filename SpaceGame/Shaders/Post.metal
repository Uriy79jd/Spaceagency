#include "ShaderCommon.h"

// ---------------- environment (procedural IBL) ----------------

inline float3 cubeDir(uint face, float2 uv) {
    // uv in [-1, 1], v pointing down the face
    switch (face) {
        case 0: return normalize(float3(1.0, -uv.y, -uv.x));
        case 1: return normalize(float3(-1.0, -uv.y, uv.x));
        case 2: return normalize(float3(uv.x, 1.0, uv.y));
        case 3: return normalize(float3(uv.x, -1.0, -uv.y));
        case 4: return normalize(float3(uv.x, -uv.y, 1.0));
        default: return normalize(float3(-uv.x, -uv.y, -1.0));
    }
}

// Radiance around the engine: open-roof hangar (sky through the roof gaps, overhead light panels,
// corrugated walls, concrete floor, bright open doorway at +Z).
inline float3 hangarEnv(float3 d, float4 sky, float3 sunDir) {
    float3 skyC = skyRadiance(d, sky.x, sky.y, sky.z, sunDir);
    float3 c;
    if (d.y > 0.25) {
        // roof: trusses block part of the sky; light panels
        float2 rp = d.xz / d.y * 18.0;
        float truss = step(0.75, fract(rp.y / 6.0 + 0.5)) * 0.85;
        c = mix(skyC, float3(0.10, 0.10, 0.11), truss);
        float2 lp = float2(fract(rp.x / 14.0 + 0.5) - 0.5, fract(rp.y / 9.0 + 0.5) - 0.5) * float2(14.0, 9.0);
        float panel = step(abs(lp.x), 1.2) * step(abs(lp.y), 0.25);
        c += float3(14.0, 13.4, 12.6) * panel;
    } else if (d.y > -0.05) {
        // walls (corrugated metal, lit) and the open front door
        float3 wall = float3(0.42, 0.43, 0.45) * (0.7 + 0.3 * smoothstep(-0.05, 0.25, d.y));
        float door = smoothstep(0.55, 0.75, d.z) * step(d.y, 0.22);
        c = mix(wall, skyC * 1.1 + float3(0.25, 0.23, 0.2), door);
    } else {
        // concrete floor
        c = float3(0.20, 0.195, 0.185) * (0.6 + 0.4 * smoothstep(-1.0, -0.05, d.y));
    }
    return c;
}

kernel void envGenerate(texturecube<float, access::write> dst [[texture(0)]],
                        constant float4* envP [[buffer(0)]],    // [0] sky (alt km, vacuum, time, mode), [1] sun dir (xyz), [2] key light (xyz, w intensity)
                        uint3 gid [[thread_position_in_grid]]) {
    float4 sky = envP[0];
    float3 sunDir = envP[1].xyz;
    uint size = dst.get_width();
    if (gid.x >= size || gid.y >= size) return;
    float2 uv = (float2(gid.xy) + 0.5) / float(size) * 2.0 - 1.0;
    float3 d = cubeDir(gid.z, uv);
    float3 c;
    if (sky.w > 1.5) {
        // outdoors: sky above; below, the ground lit by what actually lights it — the key light (the Sun, or the Moon
        // at night) and the sky dome (no fixed floor: a moonless night leaves the ground near black)
        if (d.y > -0.02) c = skyRadiance(d, sky.x, sky.y, sky.z, sunDir);
        else {
            float3 key = envP[2].xyz;
            float3 zen = skyRadiance(float3(0.0, 1.0, 0.0), sky.x, sky.y, sky.z, sunDir);
            float3 hz = skyRadiance(normalize(float3(0.6, 0.12, 0.79)), sky.x, sky.y, sky.z, sunDir);
            float3 E = envP[2].w * max(key.y, 0.0) * float3(1.0, 0.96, 0.9) + (zen * 0.6 + hz * 0.4) * 3.14159;
            c = float3(0.30, 0.215, 0.15) * E / 3.14159 * (0.55 + 0.45 * smoothstep(-1.0, -0.02, d.y));
        }
        c = min(c, float3(60.0));
    } else {
        c = hangarEnv(d, sky, sunDir);
    }
    dst.write(float4(c, 1.0), gid.xy, gid.z);
}

inline float2 hammersley(uint i, uint n) {
    uint b = i;
    b = (b << 16u) | (b >> 16u);
    b = ((b & 0x55555555u) << 1u) | ((b & 0xAAAAAAAAu) >> 1u);
    b = ((b & 0x33333333u) << 2u) | ((b & 0xCCCCCCCCu) >> 2u);
    b = ((b & 0x0F0F0F0Fu) << 4u) | ((b & 0xF0F0F0F0u) >> 4u);
    b = ((b & 0x00FF00FFu) << 8u) | ((b & 0xFF00FF00u) >> 8u);
    return float2(float(i) / float(n), float(b) * 2.3283064365386963e-10);
}

// GGX-importance-sampled prefilter of the environment for one roughness level (split-sum, N = V = R).
kernel void envPrefilter(texturecube<float> src [[texture(0)]],
                         texturecube<float, access::write> dst [[texture(1)]],
                         constant float4& p [[buffer(0)]],
                         uint3 gid [[thread_position_in_grid]]) {
    uint size = dst.get_width();
    if (gid.x >= size || gid.y >= size) return;
    constexpr sampler s(filter::linear, mip_filter::linear);
    float rough = p.x;
    float2 uv = (float2(gid.xy) + 0.5) / float(size) * 2.0 - 1.0;
    float3 N = cubeDir(gid.z, uv);
    if (rough < 0.02) {
        dst.write(src.sample(s, N, level(0.0)), gid.xy, gid.z);
        return;
    }
    float3 up = abs(N.y) < 0.999 ? float3(0, 1, 0) : float3(1, 0, 0);
    float3 T = normalize(cross(up, N));
    float3 B = cross(N, T);
    float a = rough * rough;
    float3 acc = float3(0.0);
    float w = 0.0;
    const uint COUNT = 64u;
    float srcMips = p.y;
    for (uint i = 0u; i < COUNT; i++) {
        float2 xi = hammersley(i, COUNT);
        float phi = 2.0 * M_PI_F * xi.x;
        float cosT = sqrt((1.0 - xi.y) / (1.0 + (a * a - 1.0) * xi.y));
        float sinT = sqrt(1.0 - cosT * cosT);
        float3 H = T * (sinT * cos(phi)) + B * (sinT * sin(phi)) + N * cosT;
        float3 L = 2.0 * dot(N, H) * H - N;
        float NoL = dot(N, L);
        if (NoL > 0.0) {
            float lod = clamp(rough * srcMips, 0.0, srcMips);
            float3 c = min(src.sample(s, L, level(lod)).rgb, float3(40.0)); // clamp fireflies from tiny bright panels
            acc += c * NoL;
            w += NoL;
        }
    }
    dst.write(float4(acc / max(w, 1e-4), 1.0), gid.xy, gid.z);
}

// ---------------- SSAO (depth-only, half resolution) ----------------

struct SSAOParams {
    float4x4 proj;
    float4x4 invProj;
    float4 p;   // x radius (m), y strength, z full width, w full height
};

inline float3 viewPosFromDepth(float2 uv, float d, float4x4 invProj) {
    float4 ndc = float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, d, 1.0);
    float4 v = invProj * ndc;
    return v.xyz / v.w;
}

kernel void ssaoKernel(depth2d<float, access::sample> depth [[texture(0)]],
                       texture2d<float, access::write> ao [[texture(1)]],
                       constant SSAOParams& sp [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    uint w = ao.get_width(), h = ao.get_height();
    if (gid.x >= w || gid.y >= h) return;
    constexpr sampler pt(filter::nearest, address::clamp_to_edge);
    float2 texel = 1.0 / float2(w, h);
    float2 uv = (float2(gid) + 0.5) * texel;
    float d = depth.sample(pt, uv);
    if (d <= 0.0) { ao.write(float4(1.0), gid); return; }   // reversed-Z: sky
    float3 P = viewPosFromDepth(uv, d, sp.invProj);
    float3 Px = viewPosFromDepth(uv + float2(texel.x, 0), depth.sample(pt, uv + float2(texel.x, 0)), sp.invProj);
    float3 Py = viewPosFromDepth(uv + float2(0, texel.y), depth.sample(pt, uv + float2(0, texel.y)), sp.invProj);
    float3 Pxm = viewPosFromDepth(uv - float2(texel.x, 0), depth.sample(pt, uv - float2(texel.x, 0)), sp.invProj);
    float3 Pym = viewPosFromDepth(uv - float2(0, texel.y), depth.sample(pt, uv - float2(0, texel.y)), sp.invProj);
    float3 dx = abs(Px.z - P.z) < abs(P.z - Pxm.z) ? Px - P : P - Pxm;
    float3 dy = abs(Py.z - P.z) < abs(P.z - Pym.z) ? Py - P : P - Pym;
    float3 N = normalize(cross(dy, dx));
    if (dot(N, P) > 0.0) N = -N;

    float radius = sp.p.x;
    float occ = 0.0;
    const int SAMPLES = 12;
    float rot = ign(float2(gid)) * 6.2831853;
    float3 up = abs(N.y) < 0.99 ? float3(0, 1, 0) : float3(1, 0, 0);
    float3 T = normalize(cross(up, N));
    float3 B = cross(N, T);
    for (int i = 0; i < SAMPLES; i++) {
        float fi = (float(i) + 0.5) / float(SAMPLES);
        float ang = rot + float(i) * 2.399963;
        float rr = sqrt(fi);
        float z = sqrt(1.0 - fi);
        float3 dir = T * (cos(ang) * rr) + B * (sin(ang) * rr) + N * z;
        float scale = mix(0.15, 1.0, fi * fi);
        float3 S = P + dir * radius * scale;
        float4 c = sp.proj * float4(S, 1.0);
        float2 suv = float2(c.x / c.w * 0.5 + 0.5, 0.5 - c.y / c.w * 0.5);
        if (suv.x < 0.0 || suv.x > 1.0 || suv.y < 0.0 || suv.y > 1.0) continue;
        float sd = depth.sample(pt, suv);
        if (sd <= 0.0) continue;                            // sky (reversed-Z)
        float3 SP = viewPosFromDepth(suv, sd, sp.invProj);
        float range = smoothstep(0.0, 1.0, radius / max(abs(P.z - SP.z), 1e-3));
        occ += (SP.z >= S.z + 0.02 ? 1.0 : 0.0) * range;
    }
    float a = 1.0 - occ / float(SAMPLES) * sp.p.y;
    ao.write(float4(clamp(a, 0.0, 1.0)), gid);
}

// multiply-blend the (blurred) AO into the lit HDR image, before translucent plume/particles
fragment float4 aoApplyFragment(FSQOut in [[stage_in]], texture2d<float> ao [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 t = 1.0 / float2(ao.get_width(), ao.get_height());
    // 3×3 bilinear taps 2 texels apart: a ~6×6 texel tent that removes the per-pixel rotation pattern
    float a = 0.0, wsum = 0.0;
    for (int j = -1; j <= 1; j++) {
        for (int i = -1; i <= 1; i++) {
            float w = (i == 0 ? 2.0 : 1.0) * (j == 0 ? 2.0 : 1.0);
            a += ao.sample(s, in.uv + float2(i, j) * 2.0 * t).r * w;
            wsum += w;
        }
    }
    a /= wsum;
    return float4(a, a, a, 1.0);
}

// ---------------- auto exposure ----------------
kernel void luminanceKernel(texture2d<float> hdr [[texture(0)]],
                            device float* out [[buffer(0)]],
                            uint2 tid [[thread_position_in_threadgroup]],
                            uint tindex [[thread_index_in_threadgroup]]) {
    threadgroup float sums[256];
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float acc = 0.0;
    for (int j = 0; j < 4; j++) {
        for (int i = 0; i < 4; i++) {
            float2 uv = (float2(tid) * 4.0 + float2(i, j) + 0.5) / 64.0;
            // centre-weighted metering
            float3 c = hdr.sample(s, uv, level(0.0)).rgb;
            acc += log(max(luminance(c), 1e-4));
        }
    }
    sums[tindex] = acc / 16.0;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = 128u; stride > 0u; stride >>= 1u) {
        if (tindex < stride) sums[tindex] += sums[tindex + stride];
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (tindex == 0u) out[0] = exp(sums[0] / 256.0);
}

// ---------------- bloom ----------------
inline float3 karis(float3 c) { return c / (1.0 + luminance(c) * 0.25); }

kernel void bloomDownsample(texture2d<float> src [[texture(0)]],
                            texture2d<float, access::write> dst [[texture(1)]],
                            constant float4& p [[buffer(0)]],   // x threshold, y knee, z first pass, w exposure
                            uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 ts = 1.0 / float2(src.get_width(), src.get_height());
    float2 uv = (float2(gid) + 0.5) / float2(dst.get_width(), dst.get_height());
    float3 a = src.sample(s, uv + ts * float2(-2, -2)).rgb, b = src.sample(s, uv + ts * float2(0, -2)).rgb, c = src.sample(s, uv + ts * float2(2, -2)).rgb;
    float3 d = src.sample(s, uv + ts * float2(-1, -1)).rgb, e = src.sample(s, uv + ts * float2(1, -1)).rgb;
    float3 f = src.sample(s, uv + ts * float2(-2, 0)).rgb, g = src.sample(s, uv).rgb, h = src.sample(s, uv + ts * float2(2, 0)).rgb;
    float3 i = src.sample(s, uv + ts * float2(-1, 1)).rgb, j = src.sample(s, uv + ts * float2(1, 1)).rgb;
    float3 k = src.sample(s, uv + ts * float2(-2, 2)).rgb, l = src.sample(s, uv + ts * float2(0, 2)).rgb, m = src.sample(s, uv + ts * float2(2, 2)).rgb;
    float3 col;
    if (p.z > 0.5) {
        col = karis(d + e + i + j) * 0.5 * 0.25 + karis(a + b + f + g) * 0.125 * 0.25 + karis(b + c + g + h) * 0.125 * 0.25
            + karis(f + g + k + l) * 0.125 * 0.25 + karis(g + h + l + m) * 0.125 * 0.25;
        // soft threshold on exposed luminance: only physically bright pixels bloom
        col *= p.w;
        float br = max(col.r, max(col.g, col.b));
        float soft = clamp(br - p.x + p.y, 0.0, 2.0 * p.y);
        soft = soft * soft / (4.0 * p.y + 1e-4);
        float contrib = max(soft, br - p.x) / max(br, 1e-4);
        col *= contrib;
    } else {
        col = (d + e + i + j) * 0.125 + (a + c + k + m) * 0.03125 + (b + f + h + l) * 0.0625 + g * 0.125;
    }
    dst.write(float4(col, 1.0), gid);
}

kernel void bloomUpsample(texture2d<float> low [[texture(0)]],
                          texture2d<float> base [[texture(1)]],
                          texture2d<float, access::write> dst [[texture(2)]],
                          constant float4& p [[buffer(0)]],   // x radius
                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 uv = (float2(gid) + 0.5) / float2(dst.get_width(), dst.get_height());
    float2 ts = p.x / float2(low.get_width(), low.get_height());
    float3 c = low.sample(s, uv + ts * float2(-1, -1)).rgb + low.sample(s, uv + ts * float2(0, -1)).rgb * 2.0 + low.sample(s, uv + ts * float2(1, -1)).rgb
             + low.sample(s, uv + ts * float2(-1, 0)).rgb * 2.0 + low.sample(s, uv).rgb * 4.0 + low.sample(s, uv + ts * float2(1, 0)).rgb * 2.0
             + low.sample(s, uv + ts * float2(-1, 1)).rgb + low.sample(s, uv + ts * float2(0, 1)).rgb * 2.0 + low.sample(s, uv + ts * float2(1, 1)).rgb;
    c /= 16.0;
    dst.write(float4(base.sample(s, uv).rgb + c, 1.0), gid);
}

// ---------------- composite: exposure, bloom, heat haze, ACES (saturation-preserving for emission), grain ----------------
struct CompositeParams {
    float4 p;   // x exposure, y bloom strength, z time, w haze strength
    float4 q;   // x bloom levels, y vignette, z fxaa on, w saturation keep for saturated emission (0 = plain ACES)
    float4 r;   // sun flare: xy sun uv (y down), z flare gain (0 = off), w aspect (w / h)
    float4 s;   // cartoony look: x toon 0..1 (ink outlines + colour grade), y outline strength, z depth threshold, w near plane (m)
};

// Cartoony ink outline from the scene depth (reversed-Z, infinite far: d = near / z, linear in screen space across
// any flat surface). The second difference of d across the pixel is ~0 on a plane and on gently curved ground, and
// jumps at a silhouette; the line goes on the NEARER side only (some neighbour is farther), one render pixel wide,
// so Pot, rockets, trees, rocks and ridgelines get a clean dark edge against what is behind them, the sky included.
inline float inkOutline(depth2d<float> depth, float2 uv, float thr, float near) {
    int2 sz = int2(depth.get_width(), depth.get_height());
    int2 c = clamp(int2(uv * float2(sz)), int2(1), sz - 2);
    float dc = depth.read(uint2(c));
    if (dc <= 0.0) return 0.0;                                         // sky: no line on the sky side
    float dl = depth.read(uint2(c + int2(-1, 0))), dr = depth.read(uint2(c + int2(1, 0)));
    float du = depth.read(uint2(c + int2(0, -1))), dd = depth.read(uint2(c + int2(0, 1)));
    float lap = (abs(dl + dr - 2.0 * dc) + abs(du + dd - 2.0 * dc)) / dc;
    float farther = 1.0 - min(min(dl, dr), min(du, dd)) / dc;          // > 0: a neighbour lies behind this pixel
    float e = smoothstep(thr, thr * 2.5, lap) * smoothstep(thr * 0.5, thr * 1.5, farther);
    // lighter far away (distant ground ridges would otherwise go to a mesh of dark lines)
    float z = near / dc;
    return e * mix(1.0, 0.4, smoothstep(300.0, 4000.0, z));
}

// Flare-lite: visibility from the HDR buffer itself (a ring of taps on the solar disk, so geometry, the planet limb
// and atmospheric dimming all occlude / tint it for free), then a soft glare, six faint streaks and two ghosts
// mirrored through the screen centre. Returned in exposed units (already multiplied by exposure).
inline float3 sunFlare(texture2d<float> hdr, sampler s, float2 uv, constant CompositeParams& c) {
    float gain = c.r.z;
    if (gain <= 0.0) return float3(0.0);
    float2 su = c.r.xy;
    float2 px = 1.0 / float2(hdr.get_width(), hdr.get_height());
    float3 acc = float3(0.0);
    float vis = 0.0;
    for (int i = 0; i < 8; i++) {
        float a = float(i) * 0.785398;
        float2 o = (i == 0) ? float2(0.0) : float2(cos(a), sin(a)) * px * 2.5;
        float3 h = hdr.sample(s, su + o, level(0.0)).rgb;
        float l = luminance(h);
        float w = smoothstep(60.0, 300.0, l);                     // only the disk itself is this bright
        vis += w;
        acc += h * w / max(l, 1e-3);                              // chroma of the (possibly reddened) disk
    }
    if (vis < 1e-3) return float3(0.0);
    float3 tint = acc / vis;
    vis /= 8.0;
    float2 asp = float2(c.r.w, 1.0);
    float2 dv = (uv - su) * asp;
    float r = length(dv);
    float glare = 0.004 / (r * r + 0.0004) * 0.02 + 0.25 * exp(-r / 0.06);
    float ang = atan2(dv.y, dv.x);
    float streak = pow(abs(cos(ang * 3.0)), 60.0) * exp(-r / 0.18) * 0.35;
    float3 col = tint * (glare + streak);
    // ghosts: along the line from the sun through the screen centre
    float2 axis = (float2(0.5) - su);
    float2 g1 = su + axis * 1.45, g2 = su + axis * 2.2;
    float d1 = length((uv - g1) * asp), d2 = length((uv - g2) * asp);
    col += float3(0.55, 0.75, 1.0) * tint * (1.0 - smoothstep(0.025, 0.04, d1)) * 0.06;
    col += float3(1.0, 0.70, 0.45) * tint * (1.0 - smoothstep(0.06, 0.09, d2)) * 0.035;
    return col * vis * gain * c.p.x;
}

inline float3 acesFitted(float3 v) {
    const float3x3 inM = float3x3(float3(0.59719, 0.07600, 0.02840), float3(0.35458, 0.90834, 0.13383), float3(0.04823, 0.01566, 0.83777));
    const float3x3 outM = float3x3(float3(1.60475, -0.10208, -0.00327), float3(-0.53108, 1.10813, -0.07276), float3(-0.07367, -0.00605, 1.07602));
    v = inM * v;
    float3 a = v * (v + 0.0245786) - 0.000090537;
    float3 b = v * (0.983729 * v + 0.4329510) + 0.238081;
    v = a / b;
    return clamp(outM * v, 0.0, 1.0);
}
// ACES (fitted) desaturates bright, saturated emission toward white/cream: a magenta sheath at a few × the
// exposure comes out pale peach. For strongly saturated pixels blend toward a hue-preserving curve (the same
// shoulder applied to the max channel, ratios kept), so the blue core and magenta sheath keep their colour while
// near-white diamonds and everything with ordinary saturation (sky, ground, steel) still get plain ACES.
inline float acesCurve(float x) { return clamp((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0); }
inline float3 tonemapSaturated(float3 v, float keep) {
    float3 a = acesFitted(v);
    float m = max(v.r, max(v.g, v.b));
    if (keep <= 0.0 || m <= 1e-5) return a;
    float n = min(v.r, min(v.g, v.b));
    float sat = (m - n) / m;
    float3 h = v * (acesCurve(m) / m);
    // let the very brightest saturated emission still roll gently toward white (bloom core), not clip to pure hue
    h = mix(h, float3(acesCurve(m)), smoothstep(6.0, 40.0, m) * 0.5);
    float w = keep * smoothstep(0.45, 0.85, sat);
    return mix(a, h, w);
}
inline float3 linearToSRGB(float3 c) {
    float3 lo = c * 12.92;
    float3 hi = 1.055 * pow(max(c, 0.0), 1.0 / 2.4) - 0.055;
    return select(hi, lo, c <= 0.0031308);
}

// The scene is rendered at ~0.5-0.6x the display's pixel count (QualityLevel.renderScale) and stretched to the drawable
// here. Plain bilinear blurs every edge by about a render pixel; Catmull-Rom keeps edges steeper. 5 bilinear fetches
// (the 3x3 kernel folded onto the hardware filter, corners dropped and the weights renormalised), then clamped to the
// min / max of the 4 nearest texels so a bright HDR value (sun, plume core) can never ring or go negative. When the
// sample lands exactly on a texel centre (render res == display res) the weights collapse to that texel: no blur.
inline float3 sampleHDRBicubic(texture2d<float> tex, sampler s, float2 uv) {
    float2 size = float2(tex.get_width(), tex.get_height());
    float2 pos = uv * size;
    float2 tp1 = floor(pos - 0.5) + 0.5;
    float2 f = pos - tp1;
    float2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f));
    float2 w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
    float2 w2 = f * (0.5 + f * (2.0 - 1.5 * f));
    float2 w3 = f * f * (-0.5 + 0.5 * f);
    float2 w12 = w1 + w2;
    float2 t12 = (tp1 + w2 / w12) / size;
    float2 t0 = (tp1 - 1.0) / size;
    float2 t3 = (tp1 + 2.0) / size;
    float wUp = w12.x * w0.y, wLeft = w0.x * w12.y, wMid = w12.x * w12.y, wRight = w3.x * w12.y, wDown = w12.x * w3.y;
    float3 r = tex.sample(s, float2(t12.x, t0.y)).rgb * wUp
             + tex.sample(s, float2(t0.x, t12.y)).rgb * wLeft
             + tex.sample(s, t12).rgb * wMid
             + tex.sample(s, float2(t3.x, t12.y)).rgb * wRight
             + tex.sample(s, float2(t12.x, t3.y)).rgb * wDown;
    r /= (wUp + wLeft + wMid + wRight + wDown);
    int2 maxTexel = int2(size) - 1;
    int2 c0 = int2(tp1 - 0.5);
    uint2 a = uint2(clamp(c0, int2(0), maxTexel));
    uint2 b = uint2(clamp(c0 + 1, int2(0), maxTexel));
    float3 n00 = tex.read(a).rgb;
    float3 n10 = tex.read(uint2(b.x, a.y)).rgb;
    float3 n01 = tex.read(uint2(a.x, b.y)).rgb;
    float3 n11 = tex.read(b).rgb;
    float3 nLo = min(min(n00, n10), min(n01, n11));
    float3 nHi = max(max(n00, n10), max(n01, n11));
    return clamp(r, nLo, nHi);
}

fragment float4 compositeFragment(FSQOut in [[stage_in]],
                                  texture2d<float> hdr [[texture(0)]],
                                  texture2d<float> bloom [[texture(1)]],
                                  texture2d<float> distort [[texture(2)]],
                                  depth2d<float> depth [[texture(3)]],
                                  constant CompositeParams& c [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 uv = in.uv;
    float2 dt2 = 1.5 / float2(distort.get_width(), distort.get_height());
    float hz = 0.25 * (distort.sample(s, uv + float2(-dt2.x, -dt2.y)).r + distort.sample(s, uv + float2(dt2.x, -dt2.y)).r
                     + distort.sample(s, uv + float2(-dt2.x, dt2.y)).r + distort.sample(s, uv + float2(dt2.x, dt2.y)).r) * c.p.w;
    if (hz > 0.0005) {
        float t = c.p.z;
        float2 n = float2(vnoise2(uv * float2(90.0, 50.0) + float2(0.0, t * 6.0)), vnoise2(uv * float2(80.0, 60.0) + float2(t * 5.0, 3.7))) - 0.5;
        uv += n * hz * 0.012;
    }
    float3 col = sampleHDRBicubic(hdr, s, uv) * c.p.x;
    col += bloom.sample(s, uv).rgb * (c.p.y / max(c.q.x, 1.0));
    col += min(sunFlare(hdr, s, in.uv, c), float3(8.0));
    float2 vc = in.uv - 0.5;
    col *= 1.0 - c.q.y * dot(vc, vc) * 1.4;
    float toon = c.s.x;
    if (toon > 0.0) {
        // cartoony grade: a touch more saturation and a gentle S-curve before the tone map, then the ink line
        float l = luminance(col);
        col = max(mix(float3(l), col, 1.0 + 0.16 * toon), 0.0);
        float ink = inkOutline(depth, uv, c.s.z, max(c.s.w, 1e-3)) * c.s.y * toon;
        col *= 1.0 - 0.82 * ink;
    }
    col = tonemapSaturated(col * 0.9, c.q.w);
    float3 srgb = linearToSRGB(col);
    float grain = (hash21(in.position.xy + fract(c.p.z) * 517.0) - 0.5) / 255.0;
    srgb += grain * (1.0 - toon);                                       // film grain is a realistic touch only
    return float4(srgb, dot(srgb, float3(0.299, 0.587, 0.114)));
}

// ---------------- FXAA (3.11-style, simplified) ----------------
fragment float4 fxaaFragment(FSQOut in [[stage_in]],
                             texture2d<float> ldr [[texture(0)]],
                             constant float4& p [[buffer(0)]]) {   // x enabled
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float4 rgbM = ldr.sample(s, in.uv);
    if (p.x < 0.5) return float4(rgbM.rgb, 1.0);
    float2 rcp = 1.0 / float2(ldr.get_width(), ldr.get_height());
    float lumaNW = ldr.sample(s, in.uv + float2(-1, -1) * rcp).a;
    float lumaNE = ldr.sample(s, in.uv + float2(1, -1) * rcp).a;
    float lumaSW = ldr.sample(s, in.uv + float2(-1, 1) * rcp).a;
    float lumaSE = ldr.sample(s, in.uv + float2(1, 1) * rcp).a;
    float lumaM = rgbM.a;
    float lumaMin = min(lumaM, min(min(lumaNW, lumaNE), min(lumaSW, lumaSE)));
    float lumaMax = max(lumaM, max(max(lumaNW, lumaNE), max(lumaSW, lumaSE)));
    if (lumaMax - lumaMin < max(0.0312, lumaMax * 0.125)) return float4(rgbM.rgb, 1.0);
    float2 dir = float2(-((lumaNW + lumaNE) - (lumaSW + lumaSE)), ((lumaNW + lumaSW) - (lumaNE + lumaSE)));
    float dirReduce = max((lumaNW + lumaNE + lumaSW + lumaSE) * 0.25 * 0.125, 1.0 / 128.0);
    float rcpDirMin = 1.0 / (min(abs(dir.x), abs(dir.y)) + dirReduce);
    dir = clamp(dir * rcpDirMin, -8.0, 8.0) * rcp;
    float3 rgbA = 0.5 * (ldr.sample(s, in.uv + dir * (1.0 / 3.0 - 0.5)).rgb + ldr.sample(s, in.uv + dir * (2.0 / 3.0 - 0.5)).rgb);
    float3 rgbB = rgbA * 0.5 + 0.25 * (ldr.sample(s, in.uv + dir * -0.5).rgb + ldr.sample(s, in.uv + dir * 0.5).rgb);
    float lumaB = dot(rgbB, float3(0.299, 0.587, 0.114));
    return float4((lumaB < lumaMin || lumaB > lumaMax) ? rgbA : rgbB, 1.0);
}

// ---------------- half-res translucent layer (plume + particles) → full-res HDR ----------------
// Premultiplied colour + coverage, bilinearly upsampled; blended with (one, oneMinusSourceAlpha).
struct UpsampleParams {
    float4 p;   // x proj[2][2], y proj[3][2] (view depth = y / (d + x)), z depth-sample scale (full / half), w unused
};

inline float linearDepth(float d, constant UpsampleParams& u) {
    return d <= 0.0 ? 1e6 : u.p.y / (d + u.p.x);     // reversed-Z infinite: x = 0, y = near
}

// Depth-aware (joint bilateral) upsample: of the 4 half-res texels around this full-res pixel, those whose
// own scene depth (the full-res depth the half-res pass tested against) differs from this pixel's depth get
// little weight, so the plume / clouds stay crisp against the stand legs, the vehicle and the horizon instead
// of bleeding a blocky half-res halo over them.
fragment float4 transCompositeFragment(FSQOut in [[stage_in]],
                                       texture2d<float> trans [[texture(0)]],
                                       depth2d<float> depth [[texture(1)]],
                                       constant UpsampleParams& u [[buffer(0)]]) {
    float2 hs = float2(trans.get_width(), trans.get_height());
    uint2 fullMax = uint2(depth.get_width() - 1, depth.get_height() - 1);
    float zc = linearDepth(depth.read(min(uint2(in.position.xy), fullMax)), u);
    float2 pos = in.uv * hs - 0.5;
    float2 i0 = floor(pos);
    float2 fr = pos - i0;
    float4 acc = float4(0.0);
    float wsum = 0.0;
    float4 bil = float4(0.0);
    for (int k = 0; k < 4; k++) {
        float2 o = float2(k & 1, k >> 1);
        int2 t = clamp(int2(i0 + o), int2(0), int2(hs) - 1);
        float wb = (o.x > 0.5 ? fr.x : 1.0 - fr.x) * (o.y > 0.5 ? fr.y : 1.0 - fr.y);
        float4 c = trans.read(uint2(t));
        bil += c * wb;
        float zt = linearDepth(depth.read(min(uint2(float2(t) * u.p.z + floor(u.p.z * 0.5)), fullMax)), u);   // the texel the half-res pass tested
        float rel = abs(zt - zc) / max(min(zt, zc), 0.1);
        float w = wb * (1.0 / (1e-3 + rel * rel * 400.0 + rel * 4.0)) ;
        acc += c * w;
        wsum += w;
    }
    float4 c = wsum > 1e-4 ? acc / wsum : bil;
    return float4(c.rgb, clamp(c.a, 0.0, 1.0));
}

// ---------------- temporal resolve for the half-res ray-marched layers (clouds, plume + particles) ----------------
struct TemporalParams {
    float4x4 prevViewProj;   // previous frame's camera-relative view-projection
    float4 camDelta;         // xyz current camera − previous camera (world m), w reprojection distance (m)
    float4 p;                // x current-frame weight, y history valid (1/0), z depth-aware (1 = clouds), w unused
};

// Distance (m) to the scene at a half-res texel, read where the cloud march read it (full-res texel 2t+1); sky = 1e9.
inline float tpSceneDist(depth2d<float> depth, constant FrameUniforms& f, int2 t, int2 sz) {
    uint2 dp = min(uint2(t) * 2u + 1u, uint2(depth.get_width() - 1, depth.get_height() - 1));
    float dz = depth.read(dp);
    if (dz <= 0.0) return 1e9;                                     // reversed-Z: 0 = sky
    float2 uv = (float2(t) + 0.5) / float2(sz);
    float4 w = f.invViewProj * float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, dz, 1.0);
    return length(w.xyz / w.w);
}

// Reprojects last frame's resolved layer along the view ray at a representative distance (the plume's distance
// from the camera, or far for clouds), clips it to the 3×3 neighbourhood of the current frame (no ghosting /
// smearing when the plume flickers or the camera moves), and blends. The current frame is lightly pre-filtered
// (3×3 tent). Together with the per-frame golden-ratio march offset this turns the jitter into a smooth average.
// Clouds (p.z = 1) are depth-aware: a texel only takes neighbours (in the tent, the clip box) at about its own
// scene distance, and is reprojected at that distance when the scene is nearer than the clouds. Without that, the
// cloud seen in the sky around the tower, Pot or a tree bled a few pixels over their edges — a bright, soft halo
// round everything in front of the clouds, wider when moving and at the lower render scales.
fragment float4 temporalResolveFragment(FSQOut in [[stage_in]],
                                        constant FrameUniforms& f [[buffer(1)]],
                                        constant TemporalParams& tp [[buffer(0)]],
                                        texture2d<float> cur [[texture(0)]],
                                        texture2d<float> hist [[texture(1)]],
                                        depth2d<float> depth [[texture(2)]]) {
    constexpr sampler ls(filter::linear, address::clamp_to_edge);
    int2 sz = int2(cur.get_width(), cur.get_height());
    int2 px = int2(in.position.xy);
    bool aware = tp.p.z > 0.5;
    float dC = aware ? tpSceneDist(depth, f, px, sz) : 1e9;
    float4 mn = float4(1e9), mx = float4(-1e9);
    float4 filt = float4(0.0);
    float4 m1 = float4(0.0), m2 = float4(0.0);
    float wsum = 0.0, nsum = 0.0;
    for (int j = -1; j <= 1; j++) {
        for (int i = -1; i <= 1; i++) {
            int2 t = clamp(px + int2(i, j), int2(0), sz - 1);
            float4 c = cur.read(uint2(t));
            float w = (i == 0 ? 2.0 : 1.0) * (j == 0 ? 2.0 : 1.0) / 16.0;
            float same = 1.0;
            if (aware && (i != 0 || j != 0)) {
                float dn = tpSceneDist(depth, f, t, sz);
                float rel = abs(dn - dC) / max(min(dn, dC), 0.1);
                same = 1.0 / (1.0 + rel * rel * 100.0);
            }
            filt += c * w * same;
            wsum += w * same;
            if (same > 0.5) {                                      // the clip box: only this surface's neighbours
                mn = min(mn, c); mx = max(mx, c);
                m1 += c; m2 += c * c; nsum += 1.0;
            }
        }
    }
    filt /= max(wsum, 1e-4);
    if (tp.p.y < 0.5) return filt;
    // variance-tightened clip box (keeps the crisp core from smearing)
    float4 mu = m1 / nsum;
    float4 sd = sqrt(max(m2 / nsum - mu * mu, 0.0));
    float4 lo = max(mn, mu - 1.25 * sd), hi = min(mx, mu + 1.25 * sd);
    // reprojection along this pixel's view ray
    float2 uv = in.uv;
    float4 w = f.invViewProj * float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.5, 1.0);
    float3 rd = normalize(w.xyz / w.w);
    float3 pPrev = rd * min(tp.camDelta.w, dC) + tp.camDelta.xyz;    // the stand / Pot in front: at its own distance
    float4 cp = tp.prevViewProj * float4(pPrev, 1.0);
    if (cp.w <= 1e-4) return filt;
    float2 puv = float2(cp.x / cp.w * 0.5 + 0.5, 0.5 - cp.y / cp.w * 0.5);
    if (any(puv < 0.0) || any(puv > 1.0)) return filt;
    float4 h = clamp(hist.sample(ls, puv), lo, hi);
    return mix(h, filt, tp.p.x);
}
