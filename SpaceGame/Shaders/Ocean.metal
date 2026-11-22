#include "ShaderCommon.h"

// Ocean surface (Renderer/PlanetOcean.swift), TSR mode only. Drawn after the opaque terrain (which is the solid
// seafloor), depth-tested and depth-written (.greater, reversed-Z), premultiplied-alpha blended over the seafloor:
//   out = reflection·F + glint + inscatter·(1−F)(1−T),  alpha = 1 − (1−F)·T   (T = water transmittance to the floor)
// Water is its own system: shape = the Gerstner swell of PlanetSurface (ps* mirror), never a texture.

// Layouts mirror PlanetTerrain.swift (TerrainVertex) and PlanetOcean.swift (OceanDraw, OceanParams).
struct OceanPatchVertex {
    float4 pos;      // xyz relative to the patch centre, w terrain height (m; < 0 = seafloor)
    float4 nrm;
};
struct OceanDraw {
    float4 offset;   // xyz patch centre − camera, w spacing
    float4 centre;   // xyz patch centre Earth-centred (float, directions only)
};
struct OceanParams {
    float4 grid;     // x near-grid radius L (0 = off), y rings, z segments, w displacement fade start (fraction of L)
    float4 wave;     // xy camera (x, z) mod 1024, z wave time (s), w camera altitude above the datum (signed m)
    float4 misc;     // x under water, y wave-normal fade distance (m), z wave amplitude scale, w camera depth below the surface (m)
};

struct OceanVOut {
    float4 position [[position]];
    float3 worldPos;     // camera-relative
    float2 p;            // undisplaced wave phase coordinate (m, camera-wrapped)
    float h;             // seafloor height (m, < 0 below sea level)
    float nearGrid;      // 1 = near wave grid, 0 = far patch
};

constant float kOceanEps = -0.1;          // PlanetSurface.oceanEps

/// Tangent frame around a unit up: t1 ≈ pad-frame +x (east at the pad), t2 = t1 × up (≈ +z, south at the pad).
inline void oceanFrame(float3 up, thread float3& t1, thread float3& t2) {
    float3 a = abs(up.x) < 0.95 ? float3(1.0, 0.0, 0.0) : float3(0.0, 0.0, 1.0);
    t1 = normalize(a - up * dot(a, up));
    t2 = cross(t1, up);
}

/// Wave phase coordinate of a camera-relative point: camera's wrapped (x, z) + its offset in the camera tangent frame.
inline float2 oceanPhase(float3 wp, constant FrameUniforms& f, constant OceanParams& op) {
    float3 t1, t2;
    oceanFrame(f.earthUp.xyz, t1, t2);
    return op.wave.xy + float2(dot(wp, t1), dot(wp, t2));
}

// ---- far: wet terrain patches flattened onto the sea-level sphere ----
vertex OceanVOut oceanPatchVertex(uint vid [[vertex_id]],
                                  const device OceanPatchVertex* verts [[buffer(0)]],
                                  constant FrameUniforms& f [[buffer(1)]],
                                  constant OceanDraw& d [[buffer(2)]],
                                  constant OceanParams& op [[buffer(3)]]) {
    OceanPatchVertex v = verts[vid];
    float3 up = normalize(v.pos.xyz + d.centre.xyz);
    float3 sea = v.pos.xyz - up * v.pos.w;              // terrain point lifted / dropped to the datum (skirts keep their drop)
    float3 wp = sea + d.offset.xyz;
    OceanVOut o;
    o.position = f.viewProj * float4(wp, 1.0);
    o.worldPos = wp;
    o.p = oceanPhase(wp, f, op);
    o.h = v.pos.w;
    o.nearGrid = 0.0;
    return o;
}

// ---- near: camera-centred polar grid displaced by the Gerstner swell ----
vertex OceanVOut oceanGridVertex(uint vid [[vertex_id]],
                                 constant FrameUniforms& f [[buffer(1)]],
                                 constant OceanParams& op [[buffer(3)]]) {
    float L = op.grid.x;
    uint S = uint(op.grid.z);
    float ring = float(vid / S) / op.grid.y;
    float ang = float(vid % S) * (2.0 * M_PI_F / float(S));
    float r = L * ring * ring;                           // quadratic spacing: dense under the camera
    float2 local = r * float2(cos(ang), sin(ang));
    float3 up = f.earthUp.xyz;
    float3 t1, t2;
    oceanFrame(up, t1, t2);
    float R = f.earth.w;
    float3 foot = -up * op.wave.w;                       // sea-level point under the camera (signed altitude)
    float3 wp = foot + t1 * local.x + t2 * local.y - up * (r * r / (2.0 * R));   // sphere drop (exact enough for r ≤ 12 km)
    float2 p = op.wave.xy + local;
    float h = psHeight(normalize(wp - f.earth.xyz));
    float fade = (1.0 - smoothstep(op.grid.w * L, 0.92 * L, r)) * smoothstep(0.1, 4.0, -h) * op.misc.z;
    float3 dsp = psWaveDisplacement(p, op.wave.z) * fade;
    wp += t1 * dsp.x + up * dsp.y + t2 * dsp.z;
    OceanVOut o;
    o.position = f.viewProj * float4(wp, 1.0);
    o.worldPos = wp;
    o.p = p;
    o.h = h;
    o.nearGrid = 1.0;
    return o;
}

/// Periodic (1024 m) breakup pattern for foam: products of sines on the swell's own lattice, so the camera wrap is seamless.
inline float oceanBreakup(float2 p) {
    const float k = 2.0 * M_PI_F / 1024.0;
    float a = sin(dot(p, float2(37.0, 11.0) * k) + 1.3) * sin(dot(p, float2(-23.0, 41.0) * k) + 0.4);
    float b = sin(dot(p, float2(61.0, -29.0) * k) + 2.1) * sin(dot(p, float2(13.0, 67.0) * k));
    return clamp(0.5 + 0.9 * a + 0.6 * b, 0.0, 1.0);
}

fragment float4 oceanFragment(OceanVOut in [[stage_in]],
                              constant FrameUniforms& f [[buffer(1)]],
                              constant OceanParams& op [[buffer(3)]]) {
    if (in.h > kOceanEps) discard_fragment();           // land, beach, pad plane (−0.05 m): no water
    float3 wp = in.worldPos;
    float L = op.grid.x;
    if (L > 0.0) {
        // near grid vs far patches: split at 0.995 L (horizontal distance from the camera foot), never both
        float3 up0 = f.earthUp.xyz;
        float3 rel = wp + up0 * op.wave.w;
        float hr = length(rel - up0 * dot(rel, up0));
        bool inside = hr < 0.995 * L;
        if ((in.nearGrid > 0.5) != inside) discard_fragment();
    }

    float3 up = normalize(wp - f.earth.xyz);             // local vertical at the fragment
    float3 t1, t2;
    oceanFrame(up, t1, t2);
    float3 s = f.sunDir.xyz;
    float3 V = normalize(-wp);
    float dist = length(wp);
    float t = op.wave.z;
    float depth = max(-in.h, 0.0);
    float shore = smoothstep(0.1, 4.0, depth);

    // wave normal: full near, fading to flat far away (no displacement there); rougher BRDF stands in for sub-pixel waves
    float nFade = (1.0 - smoothstep(0.25 * op.misc.y, op.misc.y, dist)) * shore;
    float3 wn = normalize(mix(float3(0.0, 1.0, 0.0), psWaveNormal(in.p, t), nFade));
    float3 N = normalize(t1 * wn.x + up * wn.y + t2 * wn.z);
    float waveY = psWaveHeight(in.p, t) * nFade * op.misc.z;

    bool below = op.misc.x > 0.5 && dot(V, up) < 0.0;
    if (below) N = -N;
    float NoV = clamp(dot(N, V), 1e-4, 1.0);

    // light reaching the water: key light, reddened like the sun disk (normalised to the zenith sun), + skylight
    float camH = max(f.earthUp.w, 0.0);
    float muS = dot(s, up);
    float3 tint = sunTransmittance(muS, camH, f.earth.w) / sunTransmittance(1.0, camH, f.earth.w);
    float3 sunE = f.lightColor.rgb * f.lightDir.w * tint;
    float3 sunL = float3(dot(s, t1), muS, dot(s, t2));                     // sun in the local frame (skyRadiance is y-up)
    float3 skyUp = skyRadiance(float3(0.0, 1.0, 0.0), f.sky.x, f.sky.y, f.sky.z, sunL);
    float3 Ein = sunE * max(muS, 0.0) + skyUp * 0.6;

    // water body: turquoise over sand in the shallows, dark blue in deep water
    float3 turq = float3(0.035, 0.30, 0.27);
    float3 deepC = float3(0.003, 0.018, 0.045);
    float3 scatter = mix(turq, deepC, smoothstep(3.0, 45.0, depth));
    float3 inscatter = scatter * Ein * (1.0 / M_PI_F);

    if (below) {
        // looking up at the surface from under water: Snell's window (48.6°) shows the sky, total reflection outside it
        float3 Rt = refract(-V, N, 1.33);
        float3 RtL = float3(dot(Rt, t1), max(dot(Rt, up), 0.02), dot(Rt, t2));
        float3 skyT = skyRadiance(normalize(RtL), f.sky.x, f.sky.y, f.sky.z, sunL) * 0.8;
        float window = smoothstep(0.62, 0.70, NoV);
        float3 c = mix(deepC * Ein * 0.5, skyT, window);
        return float4(c, 1.0);
    }

    // Fresnel (Schlick, n = 1.33 → F0 = 0.02)
    const float F0 = 0.0200593;
    float F = F0 + (1.0 - F0) * pow(1.0 - NoV, 5.0);
    float3 R = reflect(-V, N);
    float3 RL = float3(dot(R, t1), max(dot(R, up), 0.0), dot(R, t2));       // waves can tip R under the horizon: clamp
    float3 skyR = skyRadiance(normalize(RL + float3(0.0, 1e-3, 0.0)), f.sky.x, f.sky.y, f.sky.z, sunL);

    // sun glint: GGX on the same sun direction / colour as the disk, hidden once the sun sets for this spot
    float rough = mix(0.05, 0.22, 1.0 - nFade);
    float a = rough * rough;
    float3 glint = float3(0.0);
    float NoL = dot(N, s);
    if (NoL > 0.0 && muS > -0.02) {
        float3 H = normalize(s + V);
        float NoH = clamp(dot(N, H), 0.0, 1.0);
        float VoH = clamp(dot(V, H), 0.0, 1.0);
        float3 spec = D_GGX(NoH, a) * V_SmithGGXCorrelated(NoV, NoL, a) * F_Schlick(float3(F0), VoH);
        glint = min(spec * sunE * NoL, float3(600.0)) * smoothstep(-0.02, 0.02, muS);
    }

    // transmittance to the seafloor (down along the refracted view ray and back up), scalar (green-ish)
    float cosT = sqrt(max(1.0 - (1.0 - NoV * NoV) / 1.7689, 0.04));
    float path = (depth + max(waveY, -depth)) * (1.0 / cosT + 1.0);
    float T = exp(-path * 0.12);

    float3 rgb = skyR * F + glint + inscatter * (1.0 - F) * (1.0 - T);
    float alpha = 1.0 - (1.0 - F) * T;

    // foam: shoreline (shallow) + wave crests, broken up on the swell lattice, fading out with distance
    float foamShore = (1.0 - smoothstep(0.15, 1.6, depth));
    float foamCrest = smoothstep(0.85, 1.4, waveY);
    float foam = clamp(foamShore * 0.9 + foamCrest * 0.7, 0.0, 1.0) * oceanBreakup(in.p) * (1.0 - smoothstep(4000.0, 20000.0, dist));
    float3 foamC = float3(0.85, 0.88, 0.90) * Ein * (1.0 / M_PI_F);
    rgb = mix(rgb, foamC, foam);
    alpha = mix(alpha, 1.0, foam);

    // aerial haze, as Terrain.metal (premultiplied: the haze colour is scaled by alpha)
    float camAlt = max(f.earthUp.w, 0.0);
    float column = dist * exp(-0.5 * camAlt / 8000.0);
    float fogO = 1.0 - exp(-column * 0.0015);
    float3 hz = skyRadiance(normalize(float3(wp.x, 0.0, wp.z) + float3(0.0, 0.03, 0.0)), f.sky.x, f.sky.y, f.sky.z, s);
    rgb = mix(rgb, hz * alpha, fogO * 0.7);
    return float4(rgb, alpha);
}

// ---- under water: simple blue fog tint (camera below the wave surface) ----
// Four full-screen layers at view distances 0.3 / 6 / 20 / 60 m, each depth-tested (≥, no write) so it only tints what
// lies beyond it: a stepped distance fog without reading the depth buffer. Premultiplied alpha.
struct OceanFogOut {
    float4 position [[position]];
    float layer;
};

vertex OceanFogOut oceanFogVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                  constant FrameUniforms& f [[buffer(1)]]) {
    const float dists[4] = { 0.3, 6.0, 20.0, 60.0 };
    float2 uv = float2((vid << 1) & 2, vid & 2);
    float4 c = f.proj * float4(0.0, 0.0, -dists[min(iid, 3u)], 1.0);   // reversed-Z depth of that view distance
    OceanFogOut o;
    o.position = float4(uv * 2.0 - 1.0, clamp(c.z / c.w, 0.0, 0.9999), 1.0);   // a layer nearer than the near plane sits on it
    o.layer = float(iid);
    return o;
}

fragment float4 oceanFogFragment(OceanFogOut in [[stage_in]],
                                 constant FrameUniforms& f [[buffer(1)]],
                                 constant OceanParams& op [[buffer(3)]]) {
    const float alphas[4] = { 0.18, 0.35, 0.45, 0.6 };
    float3 up = f.earthUp.xyz;
    float muS = dot(f.sunDir.xyz, up);
    float3 light = f.lightColor.rgb * f.lightDir.w * max(muS, 0.0) * 0.18 + float3(0.02, 0.035, 0.05);
    float3 fogC = float3(0.02, 0.16, 0.19) * light * exp(-op.misc.w / 25.0);   // darker the deeper the camera
    float a = alphas[min(int(in.layer), 3)];
    return float4(fogC * a, a);
}
