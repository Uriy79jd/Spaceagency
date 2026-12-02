#include "ShaderCommon.h"

// Whole-world terrain patches (Renderer/PlanetTerrain.swift), TSR mode only. Placeholder colour by height / slope
// (sand, grass, rock) and a depth-coloured seafloor until the ocean (piece D) exists. Lit like PBR.metal:
// key light (GGX) with the shadow map, image-based ambient from the env cube, outdoor aerial haze.

// Layouts mirror PlanetTerrain.swift.
struct TerrainVertex {
    float4 pos;      // xyz relative to the patch centre, w terrain height (m; < 0 = seafloor)
    float4 nrm;      // xyz normal, w dot(normal, radial up)
};
struct TerrainDraw {
    float4 offset;   // xyz patch centre − camera (camera-relative), w vertex spacing (m)
    float4 edges;    // edge stitch steps (1 = same level as the neighbour, 2^d = neighbour d levels coarser), psStitch
};
struct TerrainParams {
    float4 cut0Min, cut0Max;    // camera-relative AABBs cut out of the terrain (F9 flame pit, TV-1 trench)
    float4 cut1Min, cut1Max;
    float4 earth;               // xyz Earth centre camera-relative, w radius
};

struct TerrainVOut {
    float4 position [[position]];
    float3 worldPos;            // camera-relative
    float3 normal;
    float4 shadowPos;
    float h;
    float slope;
};

vertex TerrainVOut terrainVertex(uint vid [[vertex_id]],
                                 const device TerrainVertex* verts [[buffer(0)]],
                                 constant FrameUniforms& f [[buffer(1)]],
                                 constant TerrainDraw& d [[buffer(2)]]) {
    TerrainVertex v = verts[vid];
    psStitch(vid, (const device float4*)verts, d.edges, v.pos, v.nrm);   // crack-free, step-free tile borders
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
                                texturecube<float> envMap [[texture(1)]]) {
    // pits / trenches below the pad plane: the site meshes provide their walls and floors
    if (inBox(in.worldPos, tp.cut0Min, tp.cut0Max) || inBox(in.worldPos, tp.cut1Min, tp.cut1Max)) discard_fragment();

    constexpr sampler envS(filter::linear, mip_filter::linear);
    float3 V = normalize(-in.worldPos);
    float3 N = normalize(in.normal);
    float h = in.h;
    float flatness = clamp(in.slope, 0.0, 1.0);

    // ---- placeholder albedo by height / slope ----
    float3 sand = float3(0.62, 0.55, 0.40);
    float3 grass = float3(0.20, 0.24, 0.10);
    float3 scrub = float3(0.30, 0.26, 0.16);
    float3 rock = float3(0.36, 0.33, 0.30);
    float rough = 0.92;
    float3 alb;
    if (h < -0.1) {
        // seafloor (solid ground under the water): sand on the shelf, darkening + blue-green with depth (no water yet)
        float dep = -h;
        alb = mix(sand, float3(0.30, 0.30, 0.26), smoothstep(5.0, 120.0, dep));
        alb = mix(alb, float3(0.04, 0.10, 0.14), smoothstep(20.0, 1500.0, dep));
        alb = mix(alb, rock * 0.6, (1.0 - smoothstep(0.80, 0.92, flatness)) * 0.6);
    } else {
        float beach = 1.0 - smoothstep(1.5, 6.0, h);                    // sand strip at the coast
        alb = mix(grass, scrub, smoothstep(40.0, 300.0, h));
        alb = mix(alb, sand, beach);
        float rocky = 1.0 - smoothstep(0.72, 0.86, flatness);              // steep slopes show rock
        rocky = max(rocky, smoothstep(900.0, 1200.0, h) * (1.0 - smoothstep(0.95, 0.99, flatness) * 0.5));
        alb = mix(alb, rock, rocky);
        rough = mix(0.92, 0.80, rocky);
    }

    float NoV = clamp(dot(N, V), 1e-4, 1.0);
    float a = rough * rough;
    float3 f0 = float3(0.04);
    float3 color = float3(0.0);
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
            color += (diff + spec) * f.lightColor.rgb * f.lightDir.w * NoL * sh;
        }
    }
    {
        float mips = max(f.misc.y - 1.0, 1.0);
        float3 R = reflect(-V, N);
        float3 pre = envMap.sample(envS, R, level(rough * mips)).rgb;
        float3 irr = envMap.sample(envS, N, level(mips)).rgb;
        color += (alb * irr + pre * envBRDFApprox(f0, rough, NoV)) * f.sky.w;
    }

    // aerial haze: PBR.metal's outdoor fog (0.0015 /m, 70 %) scaled by the air density along the ray, so the
    // ground near the pad matches the site meshes and the planet seen from orbit is not washed out
    float dist = length(in.worldPos);
    float camAlt = max(f.earthUp.w, 0.0);
    float avgAlt = 0.5 * (camAlt + max(h, 0.0));
    float column = dist * exp(-avgAlt / 8000.0);
    float fogO = 1.0 - exp(-column * 0.0015);
    float3 hz = skyRadiance(normalize(float3(in.worldPos.x, 0.0, in.worldPos.z) + float3(0.0, 0.03, 0.0)), f.sky.x, f.sky.y, f.sky.z, f.sunDir.xyz);
    color = mix(color, hz, fogO * 0.7);
    return float4(color, 1.0);
}
