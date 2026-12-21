#include "ShaderCommon.h"
#include "GroundMaterials.h"
#include "PotLight.h"

// Whole-world terrain patches (Renderer/PlanetTerrain.swift), TSR mode only. Placeholder colour by height / slope
// (sand, grass, rock) and a depth-coloured seafloor until the ocean (piece D) exists. Lit like PBR.metal:
// key light (GGX) with the shadow map, image-based ambient from the env cube, outdoor aerial haze.

// Layouts mirror PlanetTerrain.swift.
struct TerrainVertex {
    float4 pos;      // xyz relative to the patch centre, w terrain height (m; < 0 = seafloor)
    float4 nrm;      // xyz normal, w dot(normal, radial up)
};
struct TerrainDraw {
    float4 offset;   // xyz patch centre − camera (camera-relative), w vertex spacing / split threshold (m per px)
    float4 edges;    // edge stitch steps (1 = same level as the neighbour, 2^d = neighbour d levels coarser), psStitch
};
struct TerrainParams {
    float4 cut0Min, cut0Max;    // camera-relative AABBs cut out of the terrain (TSR flame pit, TV-1 trench)
    float4 cut1Min, cut1Max;
    float4 earth;               // xyz Earth centre camera-relative, w radius
    float4 detail;              // xyz camera world mod 4096 m (detail-noise origin), w detail octaves (tier)
};

struct TerrainVOut {
    float4 position [[position]];
    float3 worldPos;            // camera-relative
    float3 normal;
    float4 shadowPos;
    float h;
    float slope;
};

/// Geomorphing: a patch that has just replaced its coarser parent starts out exactly the parent's surface (each in-between
/// vertex on the line or diagonal between its two even neighbours, as the parent's triangles have it) and grows into
/// its own detail as the camera comes closer, finishing well before it splits in turn; leaving, the same in reverse.
/// So the mountains no longer jump as finer ground loads in or drops out. k = 1 coarse … 0 own detail.
inline void terrainMorph(uint vid, const device float4* raw, float3 offset, float spacingPerTau, float pixelAngle,
                         thread float4& pos, thread float4& nrm) {
    const uint G = 33u;
    uint i, j;
    bool skirt = vid >= G * G;
    if (!skirt) { i = vid % G; j = vid / G; }
    else {
        uint s2 = vid - G * G, e = min(s2 / G, 3u), k = s2 % G;
        i = e < 2u ? k : (e == 2u ? 0u : G - 1u);
        j = e < 2u ? (e == 0u ? 0u : G - 1u) : k;
    }
    bool oi = (i & 1u) != 0u, oj = (j & 1u) != 0u;
    if (!oi && !oj) return;                                   // on the parent's own vertices nothing moves
    uint g = j * G + i;
    float4 p0 = raw[2u * g], n0 = raw[2u * g + 1u];
    uint a, b;
    if (oi && oj) { a = (j + 1u) * G + (i - 1u); b = (j - 1u) * G + (i + 1u); }   // the parent's diagonal
    else if (oi) { a = j * G + i - 1u; b = j * G + i + 1u; }
    else { a = (j - 1u) * G + i; b = (j + 1u) * G + i; }
    float4 pc = 0.5 * (raw[2u * a] + raw[2u * b]);
    float4 nc = 0.5 * (raw[2u * a + 1u] + raw[2u * b + 1u]);
    float dist = max(length(p0.xyz + offset), 1.0);
    float ratio = spacingPerTau / (dist * max(pixelAngle, 1e-7));   // this patch's error here / its split threshold
    float k = 1.0 - smoothstep(0.5, 0.75, ratio);
    if (k <= 0.0) return;
    pos += (pc - p0) * k;                                     // (skirts move with their edge vertex)
    float4 nm = mix(n0, nc, k);
    if (!skirt) nrm = float4(normalize(nm.xyz), nm.w);
}

vertex TerrainVOut terrainVertex(uint vid [[vertex_id]],
                                 const device TerrainVertex* verts [[buffer(0)]],
                                 constant FrameUniforms& f [[buffer(1)]],
                                 constant TerrainDraw& d [[buffer(2)]]) {
    TerrainVertex v = verts[vid];
    // geomorph first, except where an edge is stitched to a coarser neighbour (that edge must match it exactly)
    float4 pos0 = v.pos;
    psStitch(vid, (const device float4*)verts, d.edges, v.pos, v.nrm);   // crack-free, step-free tile borders
    if (all(v.pos == pos0)) {
        terrainMorph(vid, (const device float4*)verts, d.offset.xyz, d.offset.w, f.space.x, v.pos, v.nrm);
    }
    float4 wp = float4(v.pos.xyz + d.offset.xyz, 1.0);
    TerrainVOut o;
    o.position = f.viewProj * wp;
    o.worldPos = wp.xyz;
    o.normal = v.nrm.xyz;
    o.shadowPos = f.lightViewProj * wp;
    o.h = v.pos.w;
    o.slope = v.nrm.w;
    return o;
}

// ---- close-range detail: tileable value noise with analytic gradient (period 4096 m, camera origin mod 4096) ----
// iq's formulation; returns (value 0..1, d/dx, d/dy, d/dz) in noise-cell units.
inline float4 tNoiseD(float3 p, int period, uint seed) {
    float3 fl = floor(p);
    float3 f = p - fl;
    int3 i0 = int3(fl);
    i0 = ((i0 % period) + period) % period;
    int3 i1 = (i0 + 1) % period;
    float3 u = f * f * (3.0 - 2.0 * f);
    float3 du = 6.0 * f * (1.0 - f);
    float a = psHash(i0.x, i0.y, i0.z, seed), b = psHash(i1.x, i0.y, i0.z, seed);
    float c = psHash(i0.x, i1.y, i0.z, seed), d = psHash(i1.x, i1.y, i0.z, seed);
    float e = psHash(i0.x, i0.y, i1.z, seed), g1 = psHash(i1.x, i0.y, i1.z, seed);
    float g = psHash(i0.x, i1.y, i1.z, seed), h = psHash(i1.x, i1.y, i1.z, seed);
    float k1 = b - a, k2 = c - a, k3 = e - a, k4 = a - b - c + d, k5 = a - c - e + g, k6 = a - b - e + g1;
    float k7 = -a + b + c - d + e - g1 - g + h;
    float v = a + k1 * u.x + k2 * u.y + k3 * u.z + k4 * u.x * u.y + k5 * u.y * u.z + k6 * u.z * u.x + k7 * u.x * u.y * u.z;
    float3 dv = du * float3(k1 + k4 * u.y + k6 * u.z + k7 * u.y * u.z,
                            k2 + k5 * u.z + k4 * u.x + k7 * u.z * u.x,
                            k3 + k6 * u.x + k5 * u.y + k7 * u.x * u.y);
    return float4(v, dv);
}

/// Detail fbm at world point q (= camera mod 4096 + camera-relative position): cells 64, 16, 4, 1, 0.25 m, each
/// faded out once it is smaller than ~1.5 px (footprint m/px). Returns (value −0.5..0.5 weighted, gradient per metre).
inline float4 terrainDetail(float3 q, float footprint, int octaves, uint seed) {
    float4 acc = float4(0.0);
    float cell = 64.0, amp = 0.5;
    for (int o = 0; o < 5; o++) {
        if (o >= octaves) break;
        float w = 1.0 - smoothstep(cell * 0.25, cell * 0.7, footprint);
        if (w > 0.0) {
            float4 n = tNoiseD(q / cell, int(4096.0 / cell + 0.5), seed + uint(o) * 0x9e3779b9u);
            acc += float4(n.x - 0.5, n.yzw / cell) * (amp * w);
        }
        cell *= 0.25;
        amp *= 0.55;
    }
    return acc;
}

// snowLine(sinLat) lives in ShaderCommon.h (the grass, trees and rocks keep off the same snowfields)

inline bool inBox(float3 p, float4 lo, float4 hi) {
    return lo.w > 0.5 && all(p > lo.xyz) && all(p < hi.xyz);
}

inline float terrainShadow(depth2d<float> sm, float4 sp, float texel) {
    constexpr sampler cmp(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::less_equal);
    float3 p = sp.xyz / sp.w;
    float2 uv = float2(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5);
    if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0 || p.z > 1.0) return 1.0;
    float r = texel * 1.5, s = 0.0;
    s += sm.sample_compare(cmp, uv + float2(-r, -r), p.z - 0.0012);
    s += sm.sample_compare(cmp, uv + float2( r, -r), p.z - 0.0012);
    s += sm.sample_compare(cmp, uv + float2(-r,  r), p.z - 0.0012);
    s += sm.sample_compare(cmp, uv + float2( r,  r), p.z - 0.0012);
    return s * 0.25;
}

fragment float4 terrainFragment(TerrainVOut in [[stage_in]],
                                constant FrameUniforms& f [[buffer(1)]],
                                constant TerrainParams& tp [[buffer(3)]],
                                depth2d<float> shadowMap [[texture(0)]],
                                texturecube<float> envMap [[texture(1)]],
                                texture2d_array<float> groundAlb [[texture(2)]],
                                texture2d_array<float> groundNH [[texture(3)]]) {
    // pits / trenches below the pad plane: the site meshes provide their walls and floors
    if (inBox(in.worldPos, tp.cut0Min, tp.cut0Max) || inBox(in.worldPos, tp.cut1Min, tp.cut1Max)) discard_fragment();

    constexpr sampler envS(filter::linear, mip_filter::linear);
    float3 V = normalize(-in.worldPos);
    float3 N = normalize(in.normal);
    float h = in.h;
    float flatness = clamp(in.slope, 0.0, 1.0);

    // ---- materials: seafloor, wet / dry sand, dunes, grass & scrub, alpine, rock (strata), snow, polar ice ----
    float3 n = normalize(in.worldPos - tp.earth.xyz);                    // Earth-centred direction (pad frame)
    float sinLat = dot(n, float3(0.0, 0.43837, -0.89879));               // pad at 26.0° N (OrbitFrames.padLatitude)
    float xd = fma(0.45, n.x, 0.893 * n.z) * tp.earth.w;                  // metres toward the pad's beach
    float padW = 1.0 - psSmooth(8.869e-07, 253685.25, psPadDist2(n));
    float dist = length(in.worldPos);
    float pixAng = 2.0 / max(f.proj[1][1] * f.screen.y, 1.0);
    float footprint = dist * pixAng / sqrt(max(abs(dot(V, N)), 0.05));
    float3 q = tp.detail.xyz + in.worldPos;
    float3 dqx = dfdx(q), dqy = dfdy(q);                                 // for the ground textures' gradients (uniform flow)
    float gw[GROUND_LAYERS] = {0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0};   // ground texture layer weights (GroundMaterials.h)
    int oct = int(tp.detail.w + 0.5);
    float4 dA = terrainDetail(q, footprint, oct, 0x51ed270bu);           // albedo / bump detail
    float macro = tNoiseD(q / 256.0, 16, 0x2545f491u).x;                  // ~250 m patches (period 16 cells = 4096 m)
    float tme = f.sky.z;

    float3 sandDry = float3(0.78, 0.70, 0.53);
    float3 sandWet = float3(0.36, 0.31, 0.23);
    float3 grass = float3(0.20, 0.24, 0.10);
    float3 scrub = float3(0.31, 0.27, 0.16);
    float3 alpine = float3(0.17, 0.20, 0.11);
    float3 rock = float3(0.36, 0.33, 0.30);
    float3 rockDark = float3(0.22, 0.21, 0.20);
    float3 snowC = float3(0.90, 0.92, 0.96);
    float rough = 0.92;
    float bump = 0.0;
    float3 alb;
    float3 extraGrad = float3(0.0);          // small-scale relief drawn as normals (ripples), world xz gradient
    float sparkle = 0.0;                     // quartz grains glinting in dry sand
    float snow = 0.0;                        // snow cover 0..1 (laid over everything else after the ground detail)
    float3 snowAlb = float3(0.9);
    float polarIce = 0.0;
    float along = fma(-0.893, n.x, 0.45 * n.z) * tp.earth.w;            // metres along the pad's beach
    if (h < -0.1) {
        // seafloor: rippled sand on the shelf, darkening + blue-green with depth, rock on steep slopes
        float dep = -h;
        alb = mix(sandWet * 1.15, float3(0.30, 0.30, 0.26), smoothstep(5.0, 120.0, dep));
        alb = mix(alb, float3(0.04, 0.10, 0.14), smoothstep(20.0, 1500.0, dep));
        alb = mix(alb, rock * 0.6, (1.0 - smoothstep(0.80, 0.92, flatness)) * 0.6);
        alb *= 0.9 + 0.35 * dA.x;
        rough = 0.6;
        bump = 0.6 * (1.0 - smoothstep(2.0, 12.0, dep));
        gw[GL_SAND] = 1.0 - smoothstep(6.0, 30.0, dep);
        // wave ripple marks in the sand (~12 cm, crests across the swell, wandering and forking), shell grit between
        float rf = (1.0 - smoothstep(0.02, 0.07, footprint)) * (1.0 - smoothstep(4.0, 30.0, dep));
        if (rf > 0.0) {
            float2 rp = q.xz;
            float ph = rp.x * 52.0 + 2.2 * vnoise2(rp * 0.9) + 0.9 * vnoise2(rp * 3.1 + 5.0);
            float prof = cos(ph) + 0.35 * cos(2.0 * ph + 0.8);                        // sharp crests, wide troughs
            extraGrad += float3(prof * 0.21 * rf, 0.0, 0.0);
            alb *= 1.0 - 0.06 * rf * sin(ph);                                          // heavier grains in the troughs
            float grit = step(0.93, hash21(floor(rp * 30.0)));
            alb = mix(alb, float3(0.62, 0.58, 0.50), grit * rf * 0.6);
        }
    } else {
        // lowland vegetation with macro patches (greener hollows, drier rises)
        float veg = smoothstep(0.30, 0.70, macro + dA.x * 0.6);
        alb = mix(scrub, grass, veg);
        alb = mix(alb, scrub * 1.1, smoothstep(40.0, 300.0, h) * 0.6);
        alb = mix(alb, alpine, smoothstep(900.0, 1800.0, h));            // darker montane forest / meadow
        bump = 0.35;
        gw[GL_GRASS] = veg;
        gw[GL_DRYGRASS] = 1.0 - veg;
        gwMix(gw, GL_LITTER, smoothstep(900.0, 1800.0, h) * 0.6);
        // continental-scale land cover, the way the planet looks from altitude: deserts in the subtropical belts,
        // steppe, grassland, dark forest and boreal forest by climate + large-scale noise (~1,000 km down to ~60 km),
        // blended in away from the launch site so the Texas coast stays as it is
        {
            float big = fbm3(n * 9.0 + 4.2, 4);
            float mid = fbm3(n * 60.0 + 1.3, 3);
            float aLat = abs(sinLat);
            float desertBelt = exp(-pow((aLat - 0.42) / 0.13, 2.0));
            float tropics = exp(-pow(aLat / 0.2, 2.0));
            float wetness = clamp(0.5 + (big - 0.5) * 1.9 + (mid - 0.5) * 0.7 - 0.6 * desertBelt + 0.4 * tropics, 0.0, 1.0);
            float3 desertC = mix(float3(0.60, 0.46, 0.30), float3(0.72, 0.60, 0.42), mid);
            float3 steppeC = float3(0.36, 0.32, 0.20);
            float3 grassC = float3(0.21, 0.25, 0.11);
            float3 forestC = mix(float3(0.06, 0.11, 0.045), float3(0.05, 0.085, 0.06), smoothstep(0.6, 0.85, aLat));
            float3 biome = mix(desertC, steppeC, smoothstep(0.12, 0.32, wetness));
            biome = mix(biome, grassC, smoothstep(0.32, 0.52, wetness));
            biome = mix(biome, forestC, smoothstep(0.55, 0.80, wetness));
            biome *= 0.85 + 0.3 * dA.x;
            float padDist = sqrt(psPadDist2(n)) * tp.earth.w;
            float bk = smoothstep(20000.0, 150000.0, padDist) * 0.9;
            alb = mix(alb, biome, bk);
            {
                float wDes = 1.0 - smoothstep(0.12, 0.32, wetness);
                float wFor = smoothstep(0.55, 0.80, wetness);
                float wGr = smoothstep(0.32, 0.52, wetness) * (1.0 - wFor);
                float wSt = max(1.0 - wDes - wGr - wFor, 0.0);
                gwMix(gw, GL_DRYGRASS, bk * wSt * 0.7);
                gwMix(gw, GL_DIRT, bk * (wSt * 0.3 + wDes * (1.0 - mid)));
                gwMix(gw, GL_SAND, bk * wDes * mid);
                gwMix(gw, GL_GRASS, bk * wGr);
                gwMix(gw, GL_LITTER, bk * wFor);
            }
        }
        // Boca Chica around the TSR launch complex (Renderer/Pad, fence x −100…158, z −62…54 in the pad frame): pale
        // compacted sand flats with tyre tracks inside and ~150 m around the fence, broken by low green dune-scrub
        // clumps that thicken outward (ref frost_ref_ren.png)
        if (padW > 0.5) {
            float2 lp = float2(n.x, n.z) * tp.earth.w;                    // pad-frame metres
            float2 dq = abs(lp - float2(29.0, -4.0)) - float2(129.0, 58.0);
            float dFence = length(max(dq, 0.0)) + min(max(dq.x, dq.y), 0.0);
            float flats = 1.0 - smoothstep(40.0, 190.0, dFence + (dA.x - 0.5) * 70.0 + (macro - 0.5) * 90.0);
            float clump = smoothstep(0.52, 0.66, fbm2(lp * 0.045, 3) + dA.x * 0.25) * smoothstep(-20.0, 60.0, dFence);
            // compacted tidal-flat sand: grey-tan, damp darker patches, salt-white crust, fine speckle and ripples
            float3 flatSand = mix(float3(0.66, 0.61, 0.50), float3(0.57, 0.53, 0.43), smoothstep(0.3, 0.7, dA.x)) * mix(1.0, 0.92, macro);
            float dampP = smoothstep(0.52, 0.72, fbm2(lp * 0.06 + 3.0, 3) + (dA.x - 0.5) * 0.2);
            flatSand = mix(flatSand, float3(0.44, 0.41, 0.34), dampP * 0.7);
            float crust = smoothstep(0.66, 0.8, fbm2(lp * 0.21 + 9.0, 3)) * (1.0 - dampP);
            flatSand = mix(flatSand, float3(0.78, 0.76, 0.70), crust * 0.45);
            flatSand *= 0.9 + 0.2 * vnoise2(lp * 7.0);
            float tracks = (1.0 - smoothstep(0.0, 1.2, abs(fract((lp.x + lp.y * 0.3) / 9.0) - 0.5) * 9.0 - 0.6)) * (1.0 - smoothstep(-5.0, 40.0, dFence)) * 0.12;
            flatSand *= 1.0 - tracks;
            // the ground under the grass (padGroundCover: the instanced blades grow from the same cover): a dense sward
            // seen from above and afar — green-grey blades over dark soil with straw litter, the blades' own palette, so
            // past the grass layers the field simply carries on
            float cover = padGroundCover(lp);
            float m1 = vnoise2(lp * 0.9), m2 = vnoise2(lp * 3.7 + 5.0), m3 = vnoise2(lp * 0.07 + 2.0);
            float3 sward = mix(float3(0.16, 0.21, 0.085), float3(0.25, 0.29, 0.13), m1);
            sward = mix(sward, float3(0.42, 0.38, 0.24), smoothstep(0.5, 0.85, m2) * 0.45);        // straw litter
            sward = mix(sward, float3(0.11, 0.12, 0.07), smoothstep(0.62, 0.9, 1.0 - m2) * 0.35);  // dark soil gaps
            sward *= (0.82 + 0.25 * dA.x) * mix(0.92, 1.08, m3);
            float3 padAlb = mix(flatSand, sward, cover);
            float padNear = 1.0 - smoothstep(900.0, 2600.0, length(lp));
            alb = mix(alb, padAlb, max(flats, padNear));
            rough = mix(rough, 0.92, max(flats, padNear));
            {
                float pk = max(flats, padNear);
                gwMix(gw, GL_SAND, pk * (1.0 - cover) * (1.0 - dampP * 0.5));
                gwMix(gw, GL_DIRT, pk * (1.0 - cover) * dampP * 0.5);
                gwMix(gw, GL_GRASS, pk * cover * (1.0 - smoothstep(0.5, 0.85, m2) * 0.5));
                gwMix(gw, GL_DRYGRASS, pk * cover * smoothstep(0.5, 0.85, m2) * 0.5);
            }
            bump = mix(bump, mix(0.75, 0.55, cover), max(flats, padNear));
        }
        // sand: the pad's dunes + beach, and a beach strip on every other coast
        float sandy = padW > 0.5 ? smoothstep(214.0, 232.0, xd) : 1.0 - smoothstep(1.5, 6.0, h + dA.x * 3.0);
        float duneGrass = padW > 0.5 ? smoothstep(222.0, 240.0, xd) * (1.0 - smoothstep(300.0, 322.0, xd)) : 0.0;
        float3 sand = sandDry * (0.92 + 0.3 * dA.x) * mix(1.0, 0.93, macro);
        sand = mix(sand, mix(sand, float3(0.50, 0.50, 0.30), 0.55), duneGrass * smoothstep(0.45, 0.7, macro + dA.x));
        // wet sand: the swash zone just above the waterline, breathing with the surf (as Ocean.metal's runup); the
        // shoreline is never straight — beach cusps every ~25 m scallop it
        float cusps = 0.035 * (vnoise2(float2(along * 0.04, 3.0)) - 0.5) + 0.025 * (vnoise2(float2(along * 0.13, 1.0)) - 0.5);
        float wetTop = 0.30 + 0.25 * (0.5 + 0.5 * sin(tme * 0.45 + dA.x * 3.0)) + cusps;
        float wet = 1.0 - smoothstep(wetTop, wetTop + 0.35, h);
        // a darker band of damp sand above the swash (the last tide), and the wrack line at the high-water mark:
        // a ragged strip of dried seaweed and drift bits
        float damp = (1.0 - smoothstep(wetTop + 0.3, wetTop + 0.9, h)) * (1.0 - wet);
        sand = mix(sand, mix(sand, sandWet, 0.45), damp * 0.7);
        float wrackH = 1.15 + 0.06 * (vnoise2(float2(along * 0.03, 7.0)) - 0.5) + 0.03 * (vnoise2(float2(along * 0.11, 2.0)) - 0.5);
        float wrack = (1.0 - smoothstep(0.03, 0.12, abs(h - wrackH))) * smoothstep(0.42, 0.68, vnoise2(q.xz * 1.6) * 0.6 + vnoise2(q.xz * 6.0) * 0.4);
        sand = mix(sand, float3(0.20, 0.17, 0.11), wrack * 0.85 * (padW > 0.5 ? 1.0 : 0.6));
        // wet sand reads as dark, packed sand with its grains still showing (matte), not as water: only the thin
        // film the last wave left right at the waterline is glossy
        sand = mix(sand, sandWet * 1.12, wet);
        alb = mix(alb, sand, sandy);
        float film = wet * (1.0 - smoothstep(0.04, 0.22, h));
        rough = mix(rough, mix(0.86, mix(0.6, 0.34, film), wet), sandy);
        bump = mix(bump, mix(0.9, 0.7, wet), sandy);
        gwMix(gw, GL_SAND, sandy);
        // dry sand close up: wind ripples (~9 cm, crests along the shore) and glinting quartz grains
        float dryS = sandy * (1.0 - wet) * (1.0 - damp);
        float wf = (1.0 - smoothstep(0.015, 0.05, footprint)) * dryS;
        if (wf > 0.0) {
            float2 rp = q.xz;
            float ph = (rp.x * 0.893 - rp.y * 0.45) * 70.0 + 1.8 * vnoise2(rp * 1.4) + 0.6 * vnoise2(rp * 4.0);
            float prof = cos(ph) + 0.4 * cos(2.0 * ph + 0.6);
            extraGrad += float3(0.893, 0.0, -0.45) * prof * 0.12 * wf;
            // quartz glints only where a grain is several pixels (never as white noise over the beach)
            sparkle = step(0.996, hash21(floor(rp * 180.0))) * wf * (1.0 - smoothstep(0.002, 0.004, footprint)) * 0.25;
        }
        // rock: steep faces + high ground, with strata bands and darker veins
        float steep = 1.0 - smoothstep(0.66, 0.84, flatness + dA.x * 0.12);
        float high = smoothstep(1800.0, 2800.0, h + dA.x * 400.0) * (1.0 - smoothstep(0.93, 0.99, flatness) * 0.6);
        float rocky = max(steep, high);
        // bedding planes that bend and pinch, beds of different hardness / tint
        float bend = fbm3(n * 900.0 + 3.0, 3) * 60.0;
        float strata = 0.5 + 0.5 * sin((h + bend) * 0.045 + dA.x * 6.0 + macro * 9.0);
        float beds = vnoise2(float2((h + bend) * 0.011, macro * 3.0));
        float3 rk = mix(rockDark, rock, strata) * (0.85 + 0.4 * dA.x);
        rk = mix(rk, rk * float3(1.12, 1.02, 0.9), smoothstep(0.55, 0.8, beds));  // buff sandstone beds
        rk = mix(rk, rk * float3(1.08, 0.98, 0.88), macro);              // iron-stained patches
        // erosion: gullies and dark water-streaks running straight down the fall line of every face, lighter scree
        // fans piled at the foot of the cliffs
        {
            float3 g = N - n * dot(N, n);
            float2 fl = length(g.xz) > 1e-3 ? normalize(g.xz) : float2(1.0, 0.0);
            float2 ax = float2(dot(q.xz, fl), dot(q.xz, float2(-fl.y, fl.x)));
            float gully = vnoise2(float2(ax.y * 0.05, ax.x * 0.004)) * 0.6 + vnoise2(float2(ax.y * 0.22, ax.x * 0.015)) * 0.4;
            rk *= 0.72 + 0.5 * gully;
            float scree = smoothstep(0.55, 0.7, flatness) * (1.0 - smoothstep(0.78, 0.9, flatness));
            rk = mix(rk, float3(0.46, 0.44, 0.41) * (0.85 + 0.3 * dA.x), scree * 0.6);
        }
        alb = mix(alb, rk, rocky);
        rough = mix(rough, 0.78, rocky);
        gwMix(gw, GL_ROCK, rocky);
        {
            float screeW = smoothstep(0.55, 0.7, flatness) * (1.0 - smoothstep(0.78, 0.9, flatness));
            gwMix(gw, GL_GRAVEL, rocky * screeW * 0.6);
        }
        bump = mix(bump, 1.4, rocky);
        // snow & ice: above the latitude snow line on flat-ish ground (steep faces stay rock), polar caps everywhere
        float sl = snowLine(sinLat);
        float lineN = sl - 220.0 + (dA.x + macro - 0.5) * 520.0;
        float snowAlt = smoothstep(lineN, lineN + 260.0, h);
        float snowSlope = smoothstep(0.42, 0.66, flatness + dA.x * 0.15);   // snow clings up to ~50° slopes
        float polar = smoothstep(0.92, 0.955, abs(sinLat) + (macro - 0.5) * 0.03);
        snow = clamp(max(snowAlt * snowSlope, polar * max(snowSlope, 0.6)), 0.0, 1.0);
        float3 sn = snowC * (0.94 + 0.12 * dA.x);
        sn = mix(sn, float3(0.80, 0.88, 0.97), polar * 0.35 * (1.0 - macro));   // blue glacier ice in the caps
        snowAlb = sn;
        polarIce = polar;
        // the ground under the snow keeps its texture (rock, scree, grass) so it can show through where the snow
        // thins on ridges and steps; on deep, flat snowfields it is fully covered anyway
        for (int k = 0; k < GROUND_LAYERS; k++) gw[k] *= 1.0 - 0.55 * snow;
    }
    // ground detail textures close up (GroundMaterials.h): grass blades, pebbly dirt, sand grains, rock, scree, with
    // real parallax depth nearest the camera; the procedural colour above keeps the look from afar
    {
        GroundOut gd = groundDetail(groundAlb, groundNH, gw, q, dqx, dqy, normalize(in.normal), V, footprint, oct);
        if (gd.amount > 0.0) {
            alb = mix(alb, alb * gd.albMul * mix(0.8, 1.06, gd.height), gd.amount);   // crevices a little darker
            N = normalize(N + gd.pert * gd.amount);
            rough = mix(rough, min(rough + (0.5 - gd.height) * 0.1, 1.0), gd.amount);
            bump *= 1.0 - 0.6 * gd.amount;               // the textures carry the fine relief now
        }
    }
    // detail normal: bump the interpolated normal with the detail gradient (tangential part only)
    float3 gD = dA.yzw;
    N = normalize(N - bump * 2.2 * (gD - N * dot(gD, N)) - (extraGrad - N * dot(extraGrad, N)));
    // ---- real snow, laid over the finished ground: it settles where the surface faces up (rock edges, steps and
    // the steep sides of the textured relief poke through), drifts into wind-carved ridges (sastrugi, ~1.5 m) and
    // softer ~20 m swells, is a little blue in the hollows and glitters in the sun where a crystal faces it
    float snowSpark = 0.0;
    if (snow > 0.001) {
        float up = dot(N, n);
        float settle = smoothstep(0.45, 0.8, up + 0.35 * snow);            // deep snow buries more of the relief
        float sCov = snow * mix(settle, 1.0, snow * snow);
        float2 wq = float2(dot(q.xz, float2(0.8, 0.6)), dot(q.xz, float2(-0.6, 0.8)));      // along / across the wind
        float near = 1.0 - smoothstep(0.03, 0.25, footprint);
        float sast = (vnoise2(float2(wq.x * 0.08, wq.y * 0.7)) - 0.5) * near;              // long ridges
        float swell = vnoise2(q.xz * 0.05) - 0.5;
        float3 sg = float3(0.6, 0.0, -0.8) * (sast * 0.55) + float3(0.8, 0.0, 0.6) * (swell * 0.12);
        float3 Ns = normalize(N + n * 0.8 - (sg - n * dot(sg, n)));      // snow smooths the relief under it
        N = normalize(mix(N, Ns, sCov));
        float hollow = 1.0 - smoothstep(-0.3, 0.1, sast + swell);
        float3 sa = snowAlb * mix(float3(1.0), float3(0.86, 0.92, 1.0), hollow * 0.6);
        alb = mix(alb, sa, sCov);
        rough = mix(rough, mix(0.55, 0.3, polarIce), sCov);
        // glints: crystals a few pixels across, a few per square metre, any distance the sun can catch them
        float cell = max(footprint * 3.0, 0.02);
        float2 cid = floor(q.xz / cell);
        // each crystal catches the sun from some view directions only: they twinkle as the camera moves
        float g = step(0.985, hash21(cid)) * step(0.55, hash21(cid + floor(V.xz * 14.0) * 7.31)) * sCov;
        snowSpark = g * 0.35;
        snow = sCov;
    }
    float NoV = clamp(dot(N, V), 1e-4, 1.0);
    float a = rough * rough;
    // sea floor: daylight reaching it through the water (red absorbed first), focused into moving caustics where shallow
    float3 underSun = float3(1.0), underAmb = float3(1.0);
    if (h < -0.1) {
        float dep = -h;
        const float3 kd = float3(0.42, 0.07, 0.05);
        float shallow = exp(-dep / 12.0);
        float cs = causticPattern(q.xz * 0.45, f.sky.z);
        underSun = exp(-kd * dep) * max(1.0 + (cs * 1.3 - 0.38) * shallow * smoothstep(0.5, 2.5, dep), 0.0);   // none in the murky surf
        underAmb = exp(-kd * dep * 0.7);
    }
    float3 f0 = float3(0.04);
    float3 color = float3(0.0);
    float toon = toonOf(f);                                            // cartoony art style (ShaderCommon.h)
    alb = toonColor(alb, toon);
    {
        float3 L = normalize(f.lightDir.xyz);
        float NoL = clamp(dot(N, L), 0.0, 1.0);
        if (NoL > 0.0) {
            float sh = terrainShadow(shadowMap, in.shadowPos, f.misc.x);
            float3 H = normalize(L + V);
            float NoH = clamp(dot(N, H), 0.0, 1.0);
            float VoH = clamp(dot(V, H), 0.0, 1.0);
            float3 F = F_Schlick(f0, VoH);
            float3 spec = D_GGX(NoH, a) * V_SmithGGXCorrelated(NoV, NoL, a) * F;
            float3 diff = alb * (1.0 / M_PI_F) * (1.0 - F);
            float3 Lc = f.lightColor.rgb * f.lightDir.w;
            // snow lets light in and scatters it back out: its shaded side never goes as dark (soft wrap)
            float wrapS = snow * 0.25;
            float NoLw = clamp((dot(N, L) + wrapS) / (1.0 + wrapS), 0.0, 1.0);
            float3 key = (diff + spec) * Lc * NoLw * sh;
            if (toon > 0.0) key = mix(key, diff * Lc * toonSun(NoLw, sh, 1.0), toon);
            color += key * underSun;
            // a quartz grain or a snow crystal catching the sun: a tiny mirror, bright only near the mirror angle
            color += (sparkle * 6.0 + snowSpark * 10.0) * Lc * NoL * sh * smoothstep(0.85, 0.99, NoH);
        }
    }
    // Pot's suit floodlights at night (a real light: lights the ground's relief, wet sand glints)
    color += potFloodLight(f, in.worldPos, N, V, alb, f0, rough) * underSun;
    {
        float mips = max(f.misc.y - 1.0, 1.0);
        float3 R = reflect(-V, N);
        float3 pre = envMap.sample(envS, R, level(rough * mips)).rgb;
        float3 irr = envMap.sample(envS, N, level(mips)).rgb;
        // snow in shade takes the blue of the sky; cartoony: brighter shade and a sky rim on the ridgelines
        float3 ambA = alb * irr * (1.0 + 0.3 * toon + 0.25 * snow);
        ambA += alb * irr * toonRim(NoV, dot(N, normalize(f.lightDir.xyz))) * 0.8 * toon;
        color += (ambA + pre * envBRDFApprox(f0, rough, NoV) * (1.0 - 0.5 * toon)) * f.sky.w * underAmb;
    }

    // aerial perspective (ShaderCommon.h): per-channel extinction by the air along the ray, the sky's horizon colour
    // scattered in, so far ground melts into the horizon and the planet seen from orbit is not washed out
    color = aerialPerspective(color, in.worldPos, h, f);
    return float4(color, 1.0);
}
