#include "ShaderCommon.h"

// Ocean surface (Renderer/PlanetOcean.swift), TSR mode only. Drawn after the opaque terrain (which is the solid
// seafloor), depth-tested and depth-written (.greater, reversed-Z), premultiplied-alpha blended over the seafloor:
//   out = reflection·F + glint + inscatter·(1−F)(1−T),  alpha = 1 − (1−F)·T   (T = water transmittance to the floor)
// Water is its own system: shape = the Gerstner swell of PlanetSurface (ps* mirror), never a texture.

// Layouts mirror PlanetTerrain.swift (TerrainVertex) and PlanetOcean.swift (OceanDraw, OceanParams).
// buffer(4): the swell table PlanetSurface.gpuWaves (2 float4 per wave, see ShaderCommon.h psWave*).
struct OceanPatchVertex {
    float4 pos;      // xyz relative to the patch centre, w terrain height (m; < 0 = seafloor)
    float4 nrm;
};
struct OceanDraw {
    float4 offset;   // xyz patch centre − camera, w spacing
    float4 centre;   // xyz patch centre Earth-centred (float, directions only)
    float4 edges;    // edge stitch steps (1 = same level as the neighbour, 2^d = neighbour d levels coarser)
};
struct OceanParams {
    float4 grid;     // x near-grid radius L (0 = off), y rings, z segments, w displacement fade start (fraction of L)
    float4 wave;     // x pixel angle (rad per px), y wave count, z wave time (s), w camera altitude above the datum (signed m)
    float4 misc;     // x under water, y wave-normal fade distance (m), z wave amplitude scale, w camera depth below the surface (m)
    float4 ring;     // x inner radius of this grid draw (0 = near grid), y / z keep horizontal distance in [y, z), w far grid radius
};

struct OceanVOut {
    float4 position [[position]];
    float3 worldPos;     // camera-relative
    float2 xz;           // undisplaced camera-relative world (x, z): the swell phase coordinate
    float h;             // seafloor height (m, < 0 below sea level)
    float nearGrid;      // 1 = near wave grid, 0 = far patch
};

constant float kOceanEps = -0.1;          // PlanetSurface.oceanEps

/// Tangent frame around a unit up: t1 ≈ world +x (east at the pad), t2 = t1 × up (≈ +z, south at the pad).
inline void oceanFrame(float3 up, thread float3& t1, thread float3& t2) {
    float3 a = abs(up.x) < 0.95 ? float3(1.0, 0.0, 0.0) : float3(0.0, 0.0, 1.0);
    t1 = normalize(a - up * dot(a, up));
    t2 = cross(t1, up);
}

// ---- far: wet terrain patches flattened onto the sea-level sphere (grid only: the skirts stay out of the water) ----
vertex OceanVOut oceanPatchVertex(uint vid [[vertex_id]],
                                  const device OceanPatchVertex* verts [[buffer(0)]],
                                  constant FrameUniforms& f [[buffer(1)]],
                                  constant OceanDraw& d [[buffer(2)]],
                                  constant OceanParams& op [[buffer(3)]]) {
    float4 pos = verts[vid].pos, nrm = verts[vid].nrm;
    psStitch(vid, (const device float4*)verts, d.edges, pos, nrm);     // same edge as the coarser neighbour
    float3 up = normalize(pos.xyz + d.centre.xyz);
    float3 sea = pos.xyz - up * pos.w;                 // terrain point lifted / dropped to the datum
    float3 wp = sea + d.offset.xyz;
    OceanVOut o;
    o.position = f.viewProj * float4(wp, 1.0);
    o.worldPos = wp;
    o.xz = wp.xz;
    o.h = pos.w;
    o.nearGrid = 0.0;
    return o;
}

// ---- near: camera-centred polar grid displaced by the Gerstner swell ----
vertex OceanVOut oceanGridVertex(uint vid [[vertex_id]],
                                 constant FrameUniforms& f [[buffer(1)]],
                                 constant OceanParams& op [[buffer(3)]],
                                 constant float4* wv [[buffer(4)]]) {
    float L = op.grid.x;
    float rings = op.grid.y;
    uint S = uint(op.grid.z);
    float ring = float(vid / S) / rings;
    float ang = float(vid % S) * (2.0 * M_PI_F / float(S));
    float r0 = op.ring.x;                                // far grid: starts at the near grid's edge
    float r = r0 + (L - r0) * ring * ring;               // quadratic spacing: dense under the camera
    float2 local = r * float2(cos(ang), sin(ang));
    float3 up = f.earthUp.xyz;
    float3 t1, t2;
    oceanFrame(up, t1, t2);
    float R = f.earth.w;
    float3 foot = -up * op.wave.w;                       // sea-level point under the camera (signed altitude)
    float3 wp = foot + t1 * local.x + t2 * local.y - up * (r * r / (R + sqrt(max(R * R - r * r, 0.0))));   // sphere drop (exact)
    float2 xz = wp.xz;
    float h = psHeight(normalize(wp - f.earth.xyz));
    // local mesh spacing (radial 2 L t / rings, azimuthal 2 pi r / S): shorter waves go to the per-pixel normals
    float spacing = max(max(2.0 * (L - r0) * ring / rings, r * (2.0 * M_PI_F / float(S))), 0.25);
    float fade = (1.0 - smoothstep(op.grid.w * L, 0.92 * L, r)) * smoothstep(0.1, 4.0, -h) * op.misc.z;
    if (r0 > 0.0) fade = 0.0;                            // far grid: flat (waves only as normals)
    float3 dsp = psWaveDisplacement(xz, wv, int(op.wave.y), spacing) * fade;
    wp += t1 * dsp.x + up * dsp.y + t2 * dsp.z;
    OceanVOut o;
    o.position = f.viewProj * float4(wp, 1.0);
    o.worldPos = wp;
    o.xz = xz;
    o.h = h;
    o.nearGrid = 1.0;
    return o;
}

fragment float4 oceanFragment(OceanVOut in [[stage_in]],
                              constant FrameUniforms& f [[buffer(1)]],
                              constant OceanParams& op [[buffer(3)]],
                              constant float4* wv [[buffer(4)]]) {
    if (in.h > kOceanEps) discard_fragment();           // land, beach, pad plane (−0.05 m): no water
    float3 wp = in.worldPos;
    float L = op.grid.x;
    if (L > 0.0) {
        // near grid / far grid / patches: each keeps its own band of horizontal distance from the camera foot
        float3 up0 = f.earthUp.xyz;
        float3 rel = wp + up0 * op.wave.w;
        float hr = length(rel - up0 * dot(rel, up0));
        if (hr < op.ring.y || hr >= op.ring.z) discard_fragment();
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

    // wave normal: every swell component filtered by its on-screen size (< ~2 px per wavelength fades out), the
    // filtered-away slope widens the glint instead (no sparkle, no tiling); all of it fades to flat far away
    float nFade = (1.0 - smoothstep(0.25 * op.misc.y, op.misc.y, dist)) * shore;
    float cosV = max(abs(dot(V, up)), 0.02);
    float footprint = dist * op.wave.x / sqrt(cosV);
    float3 wx = float3(1.0, 0.0, 0.0);
    float4 wnh = nFade > 0.0 ? psWaveNormalHeight(in.xz, wv, int(op.wave.y), footprint, wx) : float4(0.0, 1.0, 0.0, 0.0);
    float3 wn = normalize(mix(float3(0.0, 1.0, 0.0), wnh.xyz, nFade));
    float3 N = normalize(t1 * wn.x + up * wn.y + t2 * wn.z);
    float waveY = wnh.w * nFade * op.misc.z;
    float lost = mix(1.0, wx.x, nFade);
    float fold = wx.y * nFade * op.misc.z;
    float breakup = wx.z;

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
    float rough = mix(0.05, 0.24, lost);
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
    // light through the wave crests: looking toward the sun, the thin upper part of each wave glows blue-green
    // (sunlight scattered forward inside the water), strongest on the crests and on the faces turned to the viewer
    {
        float back = pow(clamp(dot(-V, s) * 0.5 + 0.5, 0.0, 1.0), 4.0);
        float crest = clamp(0.35 + waveY * 0.55, 0.0, 1.6) * clamp(dot(N, V) * 1.4, 0.0, 1.0);
        float3 sss = float3(0.02, 0.21, 0.17) * sunE * max(muS, 0.0) * (0.06 + 0.5 * back) * crest * (1.0 - F) * shore;
        rgb += sss * smoothstep(-0.02, 0.05, muS);
    }

    // foam: crisp swash line at the waterline + surf bands running up the beach (depth contours of the 1:75 beach,
    // ~45 m apart, moving shoreward), whitecaps where the Gerstner crests fold; broken up by the swell's own phases
    float runup = 0.16 + 0.14 * (0.5 + 0.5 * sin(t * 0.45 + breakup * 2.5));     // swash edge breathes with the surf
    float swash = (1.0 - smoothstep(runup, runup + 0.12, depth)) * (0.75 + 0.25 * breakup);
    float band = fract(depth * 1.6 + t * 0.11);
    float surf = smoothstep(0.80, 0.93, band) * (1.0 - smoothstep(0.93, 0.99, band)) * (1.0 - smoothstep(0.25, 1.4, depth));
    float foamShore = max(swash, surf * (0.55 + 0.45 * breakup));
    float foamCrest = smoothstep(0.42, 0.62, fold) * smoothstep(0.35, 0.75, breakup);
    float foam = clamp(foamShore * 0.95 + foamCrest * 0.8, 0.0, 1.0) * (1.0 - smoothstep(4000.0, 20000.0, dist));
    float3 foamC = float3(0.85, 0.88, 0.90) * Ein * (1.0 / M_PI_F);
    rgb = mix(rgb, foamC, foam);
    alpha = mix(alpha, 1.0, foam);

    // polar sea ice (≳ 74° latitude), broken into floes at the edge
    float sinLat = dot(up, float3(0.0, 0.43837, -0.89879));
    float aLat = abs(sinLat);
    if (aLat > 0.94) {
        float floes = psFbm(up * 900.0, 3, 0x7a3c1e5u);
        float ice = smoothstep(0.955, 0.972, aLat + (floes - 0.5) * 0.03);
        float3 iceC = mix(float3(0.78, 0.84, 0.90), float3(0.93, 0.95, 0.97), floes) * Ein * (1.0 / M_PI_F);
        rgb = mix(rgb, iceC + skyR * 0.04, ice);
        alpha = mix(alpha, 1.0, ice);
    }

    // aerial haze, as Terrain.metal (premultiplied: the haze colour is scaled by alpha)
    AerialOut aer = computeAerial(wp, 0.0, f);
    rgb = rgb * aer.T + aer.L * alpha;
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

// ---- under water, per pixel (after the main pass, reading its resolved depth) ----
// Clear Gulf water: extinction σ ≈ (0.42, 0.07, 0.05) /m (red gone in a few metres, blue-green carries ~40 m),
// scattering b ≈ 0.04 /m. Along the view ray to the scene point (or up to the surface, for rays that leave the water)
// the scene keeps exp(−σL) and gains the water's own glow: b/σ × the daylight that reaches the camera's depth
// (diffuse attenuation K_d ≈ σ), brighter toward the sun's refracted direction, crossed by light shafts from the
// moving wave surface. Premultiplied blend: alpha = 1 − T(green).
fragment float4 underwaterFragment(FSQOut in [[stage_in]],
                                   constant FrameUniforms& f [[buffer(1)]],
                                   constant OceanParams& op [[buffer(3)]],
                                   depth2d<float> depthTex [[texture(0)]]) {
    uint2 px = uint2(in.position.xy);
    px = min(px, uint2(depthTex.get_width() - 1, depthTex.get_height() - 1));
    float dz = depthTex.read(px);
    float2 uv = (float2(px) + 0.5) / float2(depthTex.get_width(), depthTex.get_height());
    float4 w = f.invViewProj * float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, max(dz, 1e-7), 1.0);
    float3 p = w.xyz / w.w;
    float3 d = normalize(p);
    float sceneL = dz <= 0.0 ? 1e6 : length(p);
    float3 up = f.earthUp.xyz;
    float camDepth = max(op.misc.w, 0.0);
    float mu = dot(d, up);
    float surfL = mu > 1e-3 ? camDepth / mu : 1e6;              // where the ray leaves the water
    float L = min(sceneL, surfL);
    const float3 sigma = float3(0.42, 0.07, 0.05);
    const float b = 0.04;
    float3 T = exp(-sigma * L);
    // daylight reaching the camera's depth (sun + sky through the surface), refracted sun direction in the water
    float3 sunW = f.sunDir.xyz;
    float muS = max(dot(sunW, up), 0.0);
    float3 E = f.lightColor.rgb * f.lightDir.w * (0.25 + 0.75 * muS) + float3(0.25, 0.32, 0.40) * f.sky.w * f.ambient.rgb;
    float3 Ed = E * exp(-sigma * camDepth);
    float3 Lw = normalize(refract(-sunW, up, 1.0 / 1.333));     // light travelling down in the water
    float toLight = max(dot(d, -Lw), 0.0);
    float phase = 0.10 + 0.55 * pow(toLight, 6.0);
    // light shafts: the wave surface focuses sunlight into moving bands aligned with the light
    float3 q = d * 8.0;
    q -= Lw * dot(q, Lw);
    float3 a1 = normalize(cross(Lw, float3(1.0, 0.0, 0.0)) + float3(0.0, 1e-4, 0.0));
    float3 a2 = cross(Lw, a1);
    float tme = f.sky.z;
    float2 sp = float2(dot(q, a1), dot(q, a2)) * 1.6 + float2(tme * 0.35, tme * 0.21);
    float shafts = 0.55 + 0.9 * smoothstep(0.45, 0.85, vnoise2(sp) * 0.65 + vnoise2(sp * 2.7 - tme * 0.2) * 0.35);
    shafts = mix(1.0, shafts, (0.35 + 0.65 * toLight) * exp(-camDepth / 30.0));
    float3 Linf = (b / sigma) * Ed * phase * shafts;
    float3 col = Linf * (float3(1.0) - T);
    float alpha = 1.0 - T.g;
    return float4(col, alpha);
}
