#include "ShaderCommon.h"
#include "PotLight.h"

// Rocks on Pot's planet: boulders and stones strewn over the mountains, thickest on steep ground and high slopes,
// a few lying about in the open country too, never on the pad plane, the beach or in the sea. Like the grass and the
// trees there is no instance buffer: every instance id is a cell of a camera-centred grid snapped to WORLD cells, and
// a hash of the world cell decides presence, size, shape and turn (rocks never swim). Two layers share this code:
// stones (8 m cells, ~0.3–1.6 m) close round the camera and boulders (40 m cells, ~1–5 m) further out.
// Each rock is a low-poly icosahedron (20 faces, flat shaded: crisp facets that suit the cartoony look and read well
// in the realistic one too), every corner pushed in or out by its own hash and squashed, so no two are alike. Above
// the snow line their up-facing facets carry snow. PotColliders.earthRocks places the same rocks on the CPU so Pot
// stands on the small ones and is stopped by the big ones.

struct RockParams {
    float4 grid;   // xy grid centre (world xz, snapped to cells), z cell size (m), w cells per side
    float4 misc;   // x size scale (1 stones, 3 boulders), y density 0..1, z fade start (m), w fade end (m)
};

struct RockInst {
    float2 root;
    float groundY;   // world y of the ground at the centre (nature lattice)
    float size;      // radius (m)
    float flat;      // height / radius
    float sink;      // pushed this far into the ground (m)
    float yaw;
    float seed;
    float snow;      // 0..1 (natureSnow)
    float steep;     // 0..1
    bool valid;
};

/// Where rocks lie and how big (PotColliders.earthRock mirrors this exactly).
inline RockInst rockInstance(uint iid, constant RockParams& g, const device float4* gl, constant NatureGround& ng) {
    RockInst r;
    int n = int(g.grid.w);
    float cell = g.grid.z;
    int ix = int(iid) % n, iz = int(iid) / n;
    float2 cellPos = g.grid.xy + (float2(float(ix), float(iz)) - float(n) * 0.5) * cell;
    float2 cellId = floor(cellPos / cell + 0.5);
    float k = g.misc.x * 13.7;                                              // each layer its own hash stream
    float r1 = hash21(cellId * 1.13 + 7.1 + k), r2 = hash21(cellId * 0.83 + 19.7 + k);
    float r3 = hash21(cellId + 43.3 + k), r4 = hash21(cellId + 71.9 + k);
    r.root = cellId * cell + (float2(r1, r2) - 0.5) * cell * 0.8;
    NatureSample gs = natureSample(r.root, gl, ng);
    r.groundY = gs.y;
    r.steep = smoothstep(0.3, 0.7, gs.slope);
    float high = smoothstep(900.0, 1600.0, gs.h);
    // rocks gather in fields and screes (a ~50 m clump noise), lie thick on the mountains, scattered in the lowlands
    float clump = 0.35 + 1.3 * vnoise2(r.root * 0.021 + k);
    float p = g.misc.y * clamp((0.035 + 0.75 * max(r.steep, high)) * clump, 0.0, 0.85);
    r.valid = gs.inside && gs.padW < 0.5 && gs.h > 1.5 && r3 < p;
    r.size = g.misc.x * (0.3 + 1.3 * r4 * r4) * (1.0 + 0.6 * r.steep * r1);
    r.flat = 0.55 + 0.3 * r2;
    r.sink = r.size * (0.22 + 0.5 * min(gs.slope, 1.0));
    r.yaw = r1 * 6.2831853;
    r.seed = r2;
    r.snow = natureSnow(r.root, gs.h, ng);
    return r;
}

// icosahedron: 12 corners, 20 faces
constant float3 kIcoV[12] = {
    float3(-0.5257, 0.8507, 0.0), float3(0.5257, 0.8507, 0.0), float3(-0.5257, -0.8507, 0.0), float3(0.5257, -0.8507, 0.0),
    float3(0.0, -0.5257, 0.8507), float3(0.0, 0.5257, 0.8507), float3(0.0, -0.5257, -0.8507), float3(0.0, 0.5257, -0.8507),
    float3(0.8507, 0.0, -0.5257), float3(0.8507, 0.0, 0.5257), float3(-0.8507, 0.0, -0.5257), float3(-0.8507, 0.0, 0.5257)};
constant ushort kIcoF[60] = {
    0, 11, 5,  0, 5, 1,  0, 1, 7,  0, 7, 10,  0, 10, 11,
    1, 5, 9,  5, 11, 4,  11, 10, 2,  10, 7, 6,  7, 1, 8,
    3, 9, 4,  3, 4, 2,  3, 2, 6,  3, 6, 8,  3, 8, 9,
    4, 9, 5,  2, 4, 11,  6, 2, 10,  8, 6, 7,  9, 8, 1};

/// Corner c of rock r in its local frame (y up, metres): pushed in / out by its own hash, squashed, the bottom
/// flattened so it sits on the ground.
inline float3 rockCorner(uint c, RockInst r, float2 cellKey) {
    float3 v = kIcoV[c];
    float j = hash21(cellKey + float(c) * 3.17 + 0.5);
    v *= 0.78 + 0.45 * j;
    v.y = v.y > 0.0 ? v.y * r.flat * 1.25 : v.y * 0.45;
    return v * r.size;
}

struct RockOut {
    float4 position [[position]];
    float3 worldPos;          // camera-relative
    float3 normal [[flat]];   // facet normal (flat shading)
    float3 color [[flat]];
    float snow [[flat]];      // snow on this facet 0..1
    float4 shadowPos;
};

vertex RockOut rockVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                          constant FrameUniforms& f [[buffer(1)]],
                          constant RockParams& g [[buffer(2)]],
                          const device float4* gl [[buffer(3)]],
                          constant NatureGround& ng [[buffer(4)]]) {
    RockOut o;
    RockInst r = rockInstance(iid, g, gl, ng);
    float dist = length(r.root - f.cameraWorld.xz);
    // far edge of the layer: the rocks settle into the ground over the fade band instead of popping out
    float fade = 1.0 - smoothstep(g.misc.z, g.misc.w, dist);
    if (!r.valid || fade < 0.02 || vid >= 60u) {
        o.position = float4(0.0, 0.0, -2.0, 1.0);
        o.worldPos = float3(0.0); o.normal = float3(0.0, 1.0, 0.0); o.color = float3(0.0); o.snow = 0.0;
        o.shadowPos = float4(0.0);
        return o;
    }
    float2 cellKey = floor(r.root * 0.5) + g.misc.x;
    uint face = vid / 3u, corner = vid % 3u;
    float3 a = rockCorner(kIcoF[face * 3u], r, cellKey);
    float3 b = rockCorner(kIcoF[face * 3u + 1u], r, cellKey);
    float3 c = rockCorner(kIcoF[face * 3u + 2u], r, cellKey);
    float3 p = corner == 0u ? a : (corner == 1u ? b : c);
    float3 nrm = normalize(cross(b - a, c - a));
    if (dot(nrm, a + b + c) < 0.0) nrm = -nrm;                       // outward
    // yaw, a lean of up to ~15° (steep ground tips them more), seated on the terrain
    float cy = cos(r.yaw), sy = sin(r.yaw);
    float tilt = (r.seed - 0.5) * (0.3 + 0.5 * r.steep);
    float ct = cos(tilt), st = sin(tilt);
    float3 q = float3(p.x, p.y * ct - p.z * st, p.y * st + p.z * ct);
    float3 nq = float3(nrm.x, nrm.y * ct - nrm.z * st, nrm.y * st + nrm.z * ct);
    q = float3(q.x * cy - q.z * sy, q.y, q.x * sy + q.z * cy);
    nq = float3(nq.x * cy - nq.z * sy, nq.y, nq.x * sy + nq.z * cy);
    float sinkAll = r.sink + (1.0 - fade) * r.size * 1.6;
    float3 wp = float3(r.root.x + q.x, r.groundY - sinkAll + q.y, r.root.y + q.z);
    float3 rel = wp - f.cameraWorld.xyz;
    o.position = f.viewProj * float4(rel, 1.0);
    o.worldPos = rel;
    o.normal = nq;
    // granite grey ↔ warm sandstone ↔ dark basalt, some with pale lichen, per rock; facets a touch different each
    float h2 = hash21(cellKey + 5.5), h3 = hash21(cellKey + float(face) * 1.91 + 2.2);
    float3 col = mix(float3(0.42, 0.40, 0.37), float3(0.52, 0.44, 0.34), h2);
    col = mix(col, float3(0.22, 0.21, 0.21), step(0.78, h2));
    col = mix(col, float3(0.55, 0.57, 0.44), step(0.85, r.seed) * 0.5);
    o.color = col * (0.88 + 0.22 * h3);
    // snow sits on the facets that face up (more of them the deeper the snow)
    o.snow = r.snow * smoothstep(0.15, 0.55, nq.y + 0.3 * r.snow);
    o.shadowPos = f.lightViewProj * float4(rel, 1.0);
    return o;
}

fragment float4 rockFragment(RockOut in [[stage_in]],
                             constant FrameUniforms& f [[buffer(1)]],
                             depth2d<float> shadowMap [[texture(0)]],
                             texturecube<float> envMap [[texture(1)]]) {
    constexpr sampler cmp(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::less_equal);
    constexpr sampler envS(filter::linear, mip_filter::linear);
    float3 V = normalize(-in.worldPos + float3(0.0, 1e-4, 0.0));
    float3 N = normalize(in.normal);
    float3 L = normalize(f.lightDir.xyz);
    float3 sp = in.shadowPos.xyz / max(in.shadowPos.w, 1e-4);
    float2 suv = float2(sp.x * 0.5 + 0.5, 0.5 - sp.y * 0.5);
    float sh = 1.0;
    if (suv.x > 0.0 && suv.x < 1.0 && suv.y > 0.0 && suv.y < 1.0 && sp.z < 1.0) sh = shadowMap.sample_compare(cmp, suv, sp.z - 0.002);
    float toon = toonOf(f);
    // a little grain on the facets (realistic) — the cartoony look keeps them clean
    float grain = mix(0.85 + 0.3 * vnoise3((in.worldPos + f.cameraWorld.xyz) * 3.1), 1.0, toon);
    float3 alb = mix(in.color * grain, float3(0.92, 0.94, 0.98), in.snow);
    alb = toonColor(alb, toon);
    float NoL = dot(N, L);
    float wrapS = 0.2 * in.snow;                                         // snow scatters light into its shade
    float ndl = clamp((NoL + wrapS) / (1.0 + wrapS), 0.0, 1.0);
    float3 Lc = f.lightColor.rgb * f.lightDir.w;
    float mips = max(f.misc.y - 1.0, 1.0);
    float3 irr = envMap.sample(envS, N, level(mips)).rgb;
    float NoV = clamp(dot(N, V), 1e-4, 1.0);
    float3 col = alb * (Lc * toonSun(ndl, sh, toon) / M_PI_F + irr * f.sky.w * (1.0 + 0.3 * toon + 0.2 * in.snow));
    col += alb * irr * toonRim(NoV, NoL) * 0.9 * toon * f.sky.w;
    // flame light from the plume
    for (int li = 0; li < 2; li++) {
        float4 pl = li == 0 ? f.plumeLight0 : f.plumeLight1;
        float3 pc = li == 0 ? f.plumeLight0Color.rgb : f.plumeLight1Color.rgb;
        if (pl.w <= 0.0) continue;
        float3 Lv = pl.xyz - in.worldPos;
        float d2 = max(dot(Lv, Lv), 1.0);
        col += alb * pc * (pl.w / d2) * max(dot(N, Lv * rsqrt(d2)), 0.0) / M_PI_F;
    }
    col += potFloodDiffuse(f, in.worldPos, N, alb);                    // Pot's suit floodlights
    col = aerialPerspective(col, in.worldPos, 0.0, f);
    return float4(col, 1.0);
}
