#include "ShaderCommon.h"
#include "Space.h"                       // earthCloudCover: the clouds the sea reflects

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
    float4 ripples[12]; // rings from Pot's water hits and wake: camera-relative x, z, age (s), strength (0 = none)
};

struct OceanVOut {
    float4 position [[position]];
    float3 worldPos;     // camera-relative
    float2 xz;           // undisplaced camera-relative world (x, z): the swell phase coordinate
    float h;             // seafloor height (m, < 0 below sea level)
    float nearGrid;      // 1 = near wave grid, 0 = far patch
    float wave;          // the water surface's own height above the datum here (m): swell and ripples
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
    o.wave = 0.0;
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
    float fade = (1.0 - smoothstep(op.grid.w * L, 0.92 * L, r)) * op.misc.z;          // shore fade: in psSeaState
    if (r0 > 0.0) fade = 0.0;                            // far grid: flat (waves only as normals)
    float3 dsp = psWaveDisplacement(xz, wv, int(op.wave.y), spacing) * fade;
    // the sea state here (PlanetSurface.seaState, the same numbers the buoyancy uses): calm shallows, open sea, storms
    float sea = psSeaState(normalize(wp - f.earth.xyz), h);
    dsp.y *= sea;
    dsp.xz *= min(sea, 1.2);
    // Pot's rings and wake lift the water itself where the grid is fine enough to carry them (the first ~25 m)
    if (spacing < 0.35) {
        for (int ri = 0; ri < 12; ri++) {
            float4 rp = op.ripples[ri];
            if (rp.w <= 0.0) continue;
            float rr = length(xz - rp.xy);
            float front = 0.3 + 0.85 * rp.z;
            float wdt = 0.25 + 0.35 * rp.z;
            float env = exp(-pow((rr - front) / wdt, 2.0)) * exp(-rp.z * 0.55) * rp.w;
            dsp.y += env * 0.07 * sin(9.0 * (rr - front));
        }
    }
    wp += t1 * dsp.x + up * dsp.y + t2 * dsp.z;
    OceanVOut o;
    o.position = f.viewProj * float4(wp, 1.0);
    o.worldPos = wp;
    o.xz = xz;
    o.h = h;
    o.nearGrid = 1.0;
    o.wave = dsp.y;
    return o;
}

fragment float4 oceanFragment(OceanVOut in [[stage_in]],
                              constant FrameUniforms& f [[buffer(1)]],
                              constant OceanParams& op [[buffer(3)]],
                              constant float4* wv [[buffer(4)]]) {
    // where the water stops: clearly dry land is cut here; along the shore the terrain mesh itself hides the water
    // (depth test against the real ground), so the waterline follows the ground smoothly instead of the ocean grid's
    // triangles (a jagged edge that jumped about as the camera-centred grid moved). The pad plane (5 cm under the
    // datum, kilometres inland) is never sea.
    float3 wp = in.worldPos;
    // the ground height is computed again for this very pixel near the coast: the value interpolated across the ocean
    // grid's triangles (tens of metres to kilometres wide out there) cuts corners, so a hill or a mountain foot
    // between two wet vertices was painted as sea (water showing over the land round the pad and along the mountains,
    // jumping about as the camera-centred grid moved with the camera)
    float hF = in.h;
    if (in.h > -150.0) hF = psHeight(normalize(wp - f.earth.xyz));
    if (hF > 0.6) discard_fragment();
    if (hF > kOceanEps) {
        // water only where its surface is really above the ground: inland the sea is flat at the datum and the soil
        // round the pad lies right at it, so drawing it there and hoping the terrain hid it made the two fight for the
        // same depth (the sea flickering through the soil as the camera turned). On the beach a crest that runs up
        // over the sand still shows.
        if (hF > in.wave - 0.04) discard_fragment();
        float3 nU = normalize(wp - f.earth.xyz);
        float xdU = dot(nU, float3(0.45, 0.0, 0.893)) * f.earth.w;
        if ((psPadDist2(nU) < 4.8288e-06 && xdU < 330.0) || length(wp) > 1500.0) discard_fragment();   // far: grid rule
    }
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
    float depth = max(-hF, 0.0);
    float shore = smoothstep(0.1, 4.0, depth);

    // wave normal: every swell component filtered by its on-screen size (< ~2 px per wavelength fades out), the
    // filtered-away slope widens the glint instead (no sparkle, no tiling); all of it fades to flat far away
    float nFade = (1.0 - smoothstep(0.25 * op.misc.y, op.misc.y, dist)) * shore;
    float cosV = max(abs(dot(V, up)), 0.02);
    float footprint = dist * op.wave.x / sqrt(cosV);
    float3 wx = float3(1.0, 0.0, 0.0);
    float2 wxz0 = f.cameraWorld.xz + in.xz;
    float vary = smoothstep(90.0, 450.0, dist);         // near Pot / a boat: exactly the swell the physics floats on
    float4 wnh = nFade > 0.0 ? psWaveNormalHeight(in.xz, wv, int(op.wave.y), footprint, wx, wxz0, vary)
                             : float4(0.0, 1.0, 0.0, 0.0);
    // sea state (PlanetSurface.seaState): the swell scales with it; far out, the swell also comes in groups (wave
    // groups beating against each other) rather than as one even pattern
    float sea = psSeaState(up, hF);
    float stormy = clamp((sea - 1.0) / 1.2, 0.0, 1.0);
    float2 wxz = f.cameraWorld.xz + in.xz;                                  // world xz (low-frequency noise only)
    float groups = mix(1.0, 0.55 + 0.9 * vnoise2(wxz * (1.0 / 900.0) + t * float2(-0.004, 0.001)), smoothstep(600.0, 2500.0, dist));
    float sw = sea * groups;
    wnh.xz *= sw;
    float3 wn = normalize(mix(float3(0.0, 1.0, 0.0), normalize(wnh.xyz), nFade));
    // past the swell's own normals the sea would go to a flat mirror (a painted sheet of sky colour). Real water keeps
    // its texture to the horizon; what the pixel cannot resolve becomes roughness below.
    // wind waves as six trains of real waves (52 m down to ~6.6 m, each a third shorter than the last), spread
    // ±50° about the wind, each with its own phase slowly warped by a broad noise field so the crests wander and
    // never line up into a grid or tiles; each fades by its on-screen size, and the whole field eases off in the last
    // degree above the horizon (no hard line there)
    float graze = smoothstep(0.0, 0.05, abs(dot(V, up)));
    float farSea = (1.0 - nFade) * smoothstep(0.1, 4.0, depth) * graze;
    if (farSea > 0.01) {
        float2 g = float2(0.0);
        float Lw = 52.0;
        for (int li = 0; li < 6; li++) {
            float ang = 3.14159 + 0.87 * sin(float(li) * 2.39 + 0.6);       // about the wind (−x)
            float2 dir = float2(cos(ang), sin(ang));
            float k = 6.2832 / Lw;
            float warp = vnoise2(wxz * (1.0 / (Lw * 5.0)) + float2(3.1 * float(li), 1.3)) * 5.0;
            float ph = k * dot(wxz, dir) - sqrt(9.81 * k) * t + warp;
            float steep = 0.16 * pow(0.86, float(li));
            float filt = 1.0 - smoothstep(Lw * 0.06, Lw * 0.3, footprint);
            g += dir * (steep * cos(ph) * filt);
            Lw *= 0.66;
        }
        g *= farSea * min(sw, 1.8);
        wn = normalize(wn + float3(-g.x, 0.0, -g.y));
    }
    float waveY = wnh.w * nFade * op.misc.z * sea;
    float lost = mix(1.0, wx.x, nFade);
    float fold = wx.y * nFade * op.misc.z * sw;
    float breakup = wx.z;
    // short wind waves and ripples on top (normals only), in patches: gusts roughen the water, calm slicks leave it
    // glassy — the streaky, never-repeating texture of a real sea; what a pixel cannot resolve becomes roughness
    float gustA = vnoise2(wxz * (1.0 / 240.0) + t * float2(-0.05, 0.012));
    float gustB = vnoise2(wxz * (1.0 / 63.0) + float2(3.1, 7.7) + t * float2(-0.11, 0.02));
    float patchW = 0.55 + 0.6 * smoothstep(0.25, 0.75, gustA * 0.7 + gustB * 0.3);
    float3 det = psDetailSlope(in.xz, wv, int(op.wave.y), footprint);
    float dA = patchW * min(sea, 1.8) * shore;
    // rings spreading from Pot wading, swimming and splashing in (capillary-gravity ripples, ~0.7 m, leaving a
    // short-lived ring of white water where he hit)
    float2 ripS = float2(0.0);
    float ripFoam = 0.0;
    for (int ri = 0; ri < 12; ri++) {
        float4 rp = op.ripples[ri];
        if (rp.w <= 0.0) continue;
        float2 dv = in.xz - rp.xy;
        float rr = length(dv);
        float age = rp.z;
        float front = 0.3 + 0.85 * age;
        float wdt = 0.25 + 0.35 * age;
        float env = exp(-pow((rr - front) / wdt, 2.0)) * exp(-age * 0.55) * rp.w;
        if (env < 1e-3) continue;
        ripS += (dv / max(rr, 1e-3)) * (env * 0.7 * sin(9.0 * (rr - front)));
        ripFoam += env * exp(-age * 1.6) * smoothstep(0.5, 1.0, rp.w);
    }
    wn = normalize(wn / max(wn.y, 0.2) + float3(-det.x * dA - ripS.x, 0.0, -det.y * dA - ripS.y));
    float3 N = normalize(t1 * wn.x + up * wn.y + t2 * wn.z);
    float alphaR = clamp(sqrt(0.0012 + 2.0 * det.z * dA * dA + 0.02 * lost * sw * sw), 0.03, 0.65);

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
    // in the surf zone the water carries sand: murky green-tan, you only see the bottom through the last few tens of cm
    // (green-blue, not tan: a sandy colour here made the edge of the sea read as more wet sand, see the beach)
    float3 surfC = float3(0.07, 0.25, 0.23);
    float3 turq = float3(0.035, 0.30, 0.27);
    float3 deepC = float3(0.004, 0.024, 0.058);                       // open-ocean blue (water-leaving ~2-5 % in blue)
    float3 scatter = mix(surfC, turq, smoothstep(0.4, 6.0, depth));
    scatter = mix(scatter, deepC, smoothstep(3.0, 45.0, depth));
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
    // a pixel far out covers many wave facets; most of them tilt toward the viewer, so on average they see the sky
    // higher up and reflect less (the far sea is a deep blue-grey a little darker than the horizon sky above it, not
    // a copy of it). Slope variance after Cox & Munk for a moderate breeze, scaled with the sea state; only the part
    // the normals above could not resolve.
    float unres = clamp(1.0 - nFade * 0.85, 0.0, 1.0) * shore;
    float sigS = sqrt(0.006 + 0.014 * min(sw, 2.0)) * unres * graze;      // eases off at the very horizon
    float NoVf = clamp(NoV + sigS * 1.6 * (1.0 - NoV), 1e-4, 1.0);
    float F = F0 + (1.0 - F0) * pow(1.0 - NoVf, 5.0);
    float3 R = reflect(-V, N);
    float3 RL = float3(dot(R, t1), max(dot(R, up), 0.0), dot(R, t2));       // waves can tip R under the horizon: clamp
    RL.y += sigS * 1.6;
    float3 RLn = normalize(RL + float3(0.0, 1e-3, 0.0));
    float3 skyR = skyRadiance(RLn, f.sky.x, f.sky.y, f.sky.z, sunL);
    // the clouds over the sea show in it: where the reflected ray meets the cumulus base (1.5 km), the planet's cloud
    // systems (the same field the sky and the view from orbit use) with cumulus-sized puffs, lit by the sun and the sky
    // (looked up along a calmer reflection — the mirror direction nudged a quarter of the way by the waves — so the
    // clouds show as soft, wave-smeared shapes, not chopped into patches by every ripple)
    float3 Rc = reflect(-V, normalize(mix(up, N, 0.25)));
    float3 RcL = normalize(float3(dot(Rc, t1), max(dot(Rc, up), 0.0) + sigS * 1.6, dot(Rc, t2)) + float3(0.0, 1e-3, 0.0));
    if (f.scene.x > 0.5 && RcL.y > 0.015) {
        float tc = min(kCuBase / RcL.y, 40000.0);
        float3 hit = wp + (t1 * RcL.x + up * RcL.y + t2 * RcL.z) * tc;
        float3 nH = normalize(hit - f.earth.xyz);
        float gC = earthCloudCover(nH, 4e-3, f.scene.z);
        float2 hq = (hit + f.cameraWorld.xyz).xz;
        float puff = cumulusBody(vnoise2(hq * (1.0 / 3500.0)) * 0.6 + vnoise2(hq * (1.0 / 1100.0) + 3.7) * 0.4, gC);
        float3 cloudC = sunE * (0.12 + 0.3 * max(muS, 0.0)) + skyUp * 0.75;
        float fadeC = 1.0 - smoothstep(18000.0, 40000.0, tc);           // far clouds melt into the horizon haze
        skyR = mix(skyR, cloudC, puff * fadeC * 0.7);
    }

    // sun glint: GGX on the same sun direction / colour as the disk, hidden once the sun sets for this spot
    float a = alphaR;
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
    // sediment in the shallows: the stirred-up surf zone is milky, so even ankle-deep sea reads as water, clearly
    // apart from the damp sand above the swash line (which only darkens and shines)
    float kT = mix(1.9, 0.14, smoothstep(0.3, 8.0, depth));
    float T = exp(-path * kT);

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
    // the very edge of the water is a crisp bright line; behind it the swash is lacy, broken foam with clear water
    // between the strands (a solid white band read as more beach)
    float lace = smoothstep(0.42, 0.72, vnoise2(wxz * (1.0 / 2.1) + t * float2(0.22, 0.04)) * 0.65
                                       + vnoise2(wxz * (1.0 / 0.7) + float2(5.3, 1.9)) * 0.35);
    float edgeLine = 1.0 - smoothstep(0.0, 0.035, depth);
    float swash = max(edgeLine, (1.0 - smoothstep(runup, runup + 0.12, depth)) * (0.25 + 0.75 * lace)) * (0.75 + 0.25 * breakup);
    float band = fract(depth * 1.6 + t * 0.11);
    float surf = smoothstep(0.80, 0.93, band) * (1.0 - smoothstep(0.93, 0.99, band)) * (1.0 - smoothstep(0.25, 1.4, depth));
    float foamShore = max(swash, surf * (0.55 + 0.45 * breakup));
    float foamCrest = smoothstep(0.42 - 0.14 * stormy, 0.62 - 0.12 * stormy, fold) * smoothstep(0.35 - 0.2 * stormy, 0.75, breakup);
    // storms: whitecaps everywhere and long streaks of foam blown downwind (spindrift)
    float2 wd = wxz * float2(1.0 / 7.0, 1.0 / 55.0);                        // streaks along the wind (−x)
    float streak = smoothstep(0.62, 0.86, vnoise2(float2(wd.y, wd.x)) * 0.6 + vnoise2(wxz * (1.0 / 23.0) + 4.0) * 0.4);
    foamCrest = max(foamCrest, stormy * 0.7 * streak * (0.5 + 0.5 * breakup));
    float foam = clamp(foamShore * 0.95 + foamCrest * 0.8, 0.0, 1.0) * (1.0 - smoothstep(4000.0, 20000.0, dist) * (1.0 - stormy * 0.6));
    foam = max(foam, clamp(ripFoam, 0.0, 0.9) * (0.5 + 0.5 * breakup));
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
// Under water, two passes over the resolved HDR image (Renderer: after the main pass):
//  1. underwaterAbsorbFragment multiplies the scene by the water's transmittance along each view ray, per colour
//     (red goes first, then green: far things turn blue-green, not a flat tint);
//  2. underwaterFragment adds the light the water scatters toward the eye: the soft glow, volumetric sun shafts (the
//     same caustic net the sea floor shows, cast down through the water along the refracted sun), drifting specks of
//     suspended matter catching the light, and Pot's breathing bubbles rising and wobbling from his helmet.
inline float underwaterPathLength(uint2 px, constant FrameUniforms& f, constant OceanParams& op, depth2d<float> depthTex,
                                  thread float3& d) {
    float dz = depthTex.read(px);
    float2 uv = (float2(px) + 0.5) / float2(depthTex.get_width(), depthTex.get_height());
    float4 w = f.invViewProj * float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, max(dz, 1e-7), 1.0);
    float3 p = w.xyz / w.w;
    d = normalize(p);
    float sceneL = dz <= 0.0 ? 1e6 : length(p);
    float camDepth = max(op.misc.w, 0.0);
    float mu = dot(d, f.earthUp.xyz);
    float surfL = mu > 1e-3 ? camDepth / mu : 1e6;              // where the ray leaves the water
    return min(sceneL, surfL);
}

constant float3 kWaterSigma = float3(0.42, 0.07, 0.05);       // clear coastal water: absorption + scattering (1/m)

fragment float4 underwaterAbsorbFragment(FSQOut in [[stage_in]],
                                         constant FrameUniforms& f [[buffer(1)]],
                                         constant OceanParams& op [[buffer(3)]],
                                         depth2d<float> depthTex [[texture(0)]]) {
    uint2 px = min(uint2(in.position.xy), uint2(depthTex.get_width() - 1, depthTex.get_height() - 1));
    float3 d;
    float L = underwaterPathLength(px, f, op, depthTex, d);
    return float4(exp(-kWaterSigma * L), 1.0);
}

fragment float4 underwaterFragment(FSQOut in [[stage_in]],
                                   constant FrameUniforms& f [[buffer(1)]],
                                   constant OceanParams& op [[buffer(3)]],
                                   depth2d<float> depthTex [[texture(0)]],
                                   constant float4& helmet [[buffer(5)]]) {
    uint2 px = min(uint2(in.position.xy), uint2(depthTex.get_width() - 1, depthTex.get_height() - 1));
    float3 d;
    float L = underwaterPathLength(px, f, op, depthTex, d);
    float3 up = f.earthUp.xyz;
    float camDepth = max(op.misc.w, 0.0);
    const float3 sigma = kWaterSigma;
    const float b = 0.04;                                       // scattering share
    float3 T = exp(-sigma * L);
    // daylight entering the water (sun + sky through the surface), the refracted sun direction in the water
    float3 sunW = f.sunDir.xyz;
    float muS = max(dot(sunW, up), 0.0);
    float3 Esun = f.lightColor.rgb * f.lightDir.w * muS * 0.96;
    float3 Esky = float3(0.25, 0.32, 0.40) * f.sky.w * f.ambient.rgb;
    float3 Lw = normalize(refract(-sunW, up, 1.0 / 1.333));     // light travelling down in the water
    float cosR = max(-dot(Lw, up), 0.2);
    float toLight = max(dot(d, -Lw), 0.0);
    float phase = 0.08 + 0.6 * pow(toLight, 6.0);
    float tme = f.sky.z;
    // 1. soft ambient glow (sky light scattered all round), closed form
    float3 Ed = (Esky + Esun * 0.3) * exp(-sigma * camDepth);
    float3 col = (b / sigma) * Ed * 0.25 * (float3(1.0) - T);
    // 2. volumetric sun shafts: march the first 40 m; at each sample the sunlight arrives through the surface point
    //    above it along the refracted sun, brightened or dimmed by the moving caustic net there
    float Lm = min(L, 40.0);
    float jit = hash21(float2(px) + fract(tme * 7.13) * 91.0);
    float3 shafts = float3(0.0);
    const int NS = 10;
    for (int i = 0; i < NS; i++) {
        float ti = (float(i) + jit) / float(NS) * Lm;
        float3 pr = d * ti;
        float dep = camDepth - dot(pr, up);                     // depth of the sample under the surface
        if (dep < 0.0) continue;
        float3 entry = pr - Lw * (dep / cosR);                  // back up the light ray to the surface
        float2 ew = (f.cameraWorld.xyz + entry).xz;
        float n1 = vnoise2(ew * 0.55 + float2(tme * 0.31, tme * 0.17));
        float n2 = vnoise2(ew * 1.3 - float2(tme * 0.23, -tme * 0.29) + 7.0);
        float c = pow(1.0 - abs(n1 + n2 - 1.0), 6.0) * 2.4 + 0.15;   // bright threads where the two nets cross
        shafts += c * exp(-sigma * (dep / cosR + ti));
    }
    shafts *= Lm / float(NS);
    col += b * Esun * phase * shafts * smoothstep(-0.02, 0.08, muS);
    // 3. suspended specks (marine snow): world-fixed cells along the ray (3-D DDA, ~6 m), each maybe a speck that
    //    catches the light — they drift slowly and keep their place as you move (real parallax, not a screen layer)
    {
        float3 ro = fmod(f.cameraWorld.xyz, float3(512.0)) + float3(tme * 0.03, tme * 0.008, tme * 0.02);
        const float cs = 0.42;
        float3 g = ro / cs;
        int3 cell = int3(floor(g));
        float3 stepS = sign(d);
        float3 inv = 1.0 / max(abs(d), float3(1e-5));
        float3 tNext = (stepS * (float3(cell) - g) + max(stepS, float3(0.0))) * inv * cs;
        float3 tDelta = inv * cs;
        float pixAng = max(f.space.x, 1e-4);
        float3 specks = float3(0.0);
        for (int k = 0; k < 18; k++) {
            float3 cf = float3(cell);
            float hsh = hash31(cf + 13.7);
            if (hsh < 0.33) {
                float3 m = (cf + float3(hash31(cf + 1.1), hash31(cf + 2.3), hash31(cf + 3.7))) * cs;
                float3 rel = m - ro;
                float tm = dot(rel, d);
                if (tm > 0.12 && tm < L) {
                    float perp = length(rel - d * tm);
                    float rad = 0.0015 + 0.0035 * hash31(cf + 5.9);
                    float rEff = max(rad, pixAng * tm * 0.7);
                    float a = (1.0 - smoothstep(rEff * 0.4, rEff, perp)) * (rad * rad) / (rEff * rEff);
                    specks += a * exp(-sigma * tm) * (0.6 + 0.4 * hash31(cf + 8.8));
                }
            }
            float tMin = min(tNext.x, min(tNext.y, tNext.z));
            if (tMin > 6.5 || tMin > L) break;
            if (tNext.x <= tMin) { cell.x += int(stepS.x); tNext.x += tDelta.x; }
            else if (tNext.y <= tMin) { cell.y += int(stepS.y); tNext.y += tDelta.y; }
            else { cell.z += int(stepS.z); tNext.z += tDelta.z; }
        }
        col += specks * (Ed * 0.9 + Esun * exp(-sigma * camDepth) * (0.2 + 1.2 * phase)) * 0.9;
    }
    // 4. Pot's breathing bubbles: a burst every few seconds from his helmet, rising ~0.4 m/s, wobbling and growing,
    //    silver at their rims (light reflected inside the bubble)
    if (helmet.w > 0.5) {
        float3 bub = float3(0.0);
        for (int k = 0; k < 10; k++) {
            float fk = float(k);
            float cyc = 3.2;
            float tb = fract((tme + fk * 0.07) / cyc) * cyc;    // seconds since this bubble left
            float rise = 0.42 * tb + 0.05 * tb * tb;
            float3 off = float3(0.06 * sin(tb * 7.0 + fk * 2.1) + 0.04 * (hash21(float2(fk, 1.0)) - 0.5) * tb,
                                rise,
                                0.06 * cos(tb * 6.3 + fk * 1.7) + 0.04 * (hash21(float2(fk, 2.0)) - 0.5) * tb);
            float3 cpos = helmet.xyz + up * off.y + float3(off.x, 0.0, off.z);
            if (dot(cpos, up) - dot(helmet.xyz, up) > camDepth + 0.5) continue;   // popped at the surface
            float rad = (0.006 + 0.012 * hash21(float2(fk, 3.0))) * (1.0 + 0.25 * tb);
            float tc = dot(cpos, d);
            if (tc < 0.05 || tc > L) continue;
            float perp = length(cpos - d * tc);
            if (perp > rad) continue;
            float x = perp / rad;
            float rim = smoothstep(0.55, 0.95, x) * (1.0 - smoothstep(0.95, 1.0, x));
            bub += (0.2 + 2.4 * rim) * exp(-sigma * tc);
        }
        col += bub * (Ed * 1.5 + Esun * exp(-sigma * camDepth) * 0.6);
    }
    return float4(col, 0.0);                                    // added (premultiplied blend, alpha 0)
}
