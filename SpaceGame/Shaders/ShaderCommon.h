#pragma once
#include <metal_stdlib>
using namespace metal;

// Layouts must match the Swift structs in Renderer/ShaderTypes.swift.

#define SHADOW_MAX_SLICES 7     // 1 subject slice + up to 6 view cascades (QualityLevel.shadowCascades)

struct FrameUniforms {
    float4x4 viewProj;
    float4x4 invViewProj;
    float4x4 view;
    float4x4 proj;
    float4x4 lightViewProj;
    float4 cameraWorld;      // xyz camera world position
    float4 lightDir;         // xyz toward light, w intensity
    float4 lightColor;
    float4 plumeLight0;      // xyz camera-relative, w intensity
    float4 plumeLight0Color;
    float4 plumeLight1;
    float4 plumeLight1Color;
    float4 sky;              // x altitude km, y vacuum, z time, w env intensity
    float4 screen;           // w, h, 1/w, 1/h
    float4 pad;              // xy pad heat centre (world xz), z pad temperature K, w scorch 0..1
    float4 pad2;             // x stagnation radius, y wall-jet radius, z ground factor, w shock ring age
    float4 misc;             // x shadow texel (1 / shadow map size), y env mip count, z exposure, w quality level
    float4 scene;            // x outdoor (1) / hangar (0), y per-frame jitter offset (golden-ratio sequence), z,w unused
    float4 earth;            // xyz Earth centre, camera-relative (m), w radius (0 = no planet: flat-site sky)
    float4 earthUp;          // xyz local vertical at the camera, w camera altitude above the sphere (m)
    float4 earthMisc;        // x site fade (1 = flat site fully drawn, 0 = hidden), y star visibility, z 1 = vehicle far from the flat site (no ground clip), w unused
    float4 sunDir;           // xyz unit vector toward the sun (world = camera-relative directions), w angular radius (rad). Set from Renderer.sunDirection; lightDir.xyz equals it
    float4 selA;             // tapped TSR part (capped cylinder): xyz end a, camera-relative; w radius (m)
    float4 selB;             // xyz end b, camera-relative; w blue pulse 0..1 (0 = no selection). Appended after sunDir
    // ---- cascaded sun shadows (Renderer+Shadows.swift). Slice 0 = the subject box (vehicle / stand / bay), slices
    // 1…n = view cascades split along the camera depth. Appended after selB; mirrored in ShaderTypes.swift.
    float4x4 cascadeViewProj[SHADOW_MAX_SLICES];  // camera-relative → light clip: xy −1…1, z 0…1 REVERSED (1 = toward the sun)
    float4 cascadeSplits[2]; // far view distance (m) of view cascades 1…6 ([0].xyzw, [1].xy); beyond the last one: lit
    float4 cascadeTexel[SHADOW_MAX_SLICES];       // x world texel (m), y depth units per metre, z normal offset (m), w filter radius (texels)
    float4 shadowMisc;       // x view cascade count, y PBR taps (8 / 12 / 16), z blend band (fraction), w 1 = dithered cascade blend
    float4 shadowSubject;    // xyz subject box centre (camera-relative), w 1 = slice 0 valid
    // ---- temporal upscaling / motion vectors (Renderer+Upscale.swift). Appended after shadowSubject. ----
    float4x4 viewProjNoJitter;   // this frame's camera-relative view-projection WITHOUT the sub-pixel jitter
    float4x4 prevViewProj;       // last frame's unjittered view-projection, applied to CURRENT camera-relative positions
    float4 camDelta;             // xyz camera − previous camera (world m), w frame dt (s)
    float4 taa;                  // x texture LOD bias (log2 render / output), y 1 = temporal upscaler on, zw jitter (px)
    float4x4 treeLightViewProj; // far tree shadow map (Renderer+Trees): camera-relative ortho over the whole tree range
    float4 treeShadow;       // x 1 = far tree shadows on, y texel size (m), z 1 / map size, w unused. Appended after taa (build 194 merge)
};

// Motion vectors (main pass colour 1, rg16Float, only when the temporal upscaler runs: pipelines are specialised with
// kMotion = true then). Convention (MetalFX motionVectorScale = render size): previous uv − current uv, uv y down.
constant bool kMotion [[function_constant(20)]];
inline float2 motionUV(float4 curClip, float4 prevClip) {
    if (prevClip.w <= 1e-5 || curClip.w <= 1e-5) return float2(0.0);
    float2 c = curClip.xy / curClip.w, p = prevClip.xy / prevClip.w;
    return (p - c) * float2(0.5, -0.5);
}
/// Motion of a camera-relative point whose previous position (in the CURRENT camera-relative frame) is `prevRel`.
inline float2 motionOf(float3 curRel, float3 prevRel, constant FrameUniforms& f) {
    return motionUV(f.viewProjNoJitter * float4(curRel, 1.0), f.prevViewProj * float4(prevRel, 1.0));
}
struct MotionOut {
    float4 color [[color(0)]];
    float2 motion [[color(1), function_constant(kMotion)]];
};
// Depth buffer convention: REVERSED-Z with an infinite far plane (1 = near, 0 = infinitely far / nothing drawn).

struct DrawUniforms {
    float4x4 model;
    float4x4 normalMatrix;
    float4 baseColor;
    float4 params;           // metallic, roughness, kind, highlight
    float4 emissive;         // rgb emissive, w nozzle wall temperature K
    float4 extra;            // x ghost, y thrust fraction
    float4x4 prevModel;      // last frame's model, in THIS frame's camera-relative space (motion vectors; = model when static)
};

// Cryogenic tank frost of one draw (PBR fragment buffer 3; TankFrost.swift → GameEngine+Frost → Renderer). Heights `s`
// run along the tank axis in the owning segment's frame: s = dot(meshLocalPos, axis.xyz) + axis.w. Count 0 = no frost.
#define FROST_MAX_TANKS 4
struct FrostTank {
    float4 range;            // x wall bottom s, y wall top s (the wall the liquid can wet), z frost strength (0 none,
                             // 1 LOX / CH4, 1.25 LH2), w fill 0..1
    float4 plane;            // xyz liquid free-surface normal (mesh-local, unit, toward the ullage), w dot(n, p) on the surface
    float4 lines;            // x frost top s (crisp edge), y opaque top s (below: thick coat; between: thinning),
                             // z damp-band top s, w damp wetness 0..1
    float4 state;            // x flaking 0..1 (aero shedding), y splash allowance (m above the frost line a slosh may
                             // frost), z cold-wall top s (above it the wall behind the frost has warmed), w thickness 0..1
};
struct FrostUniforms {
    float4 axis;             // xyz tank axis in mesh-local space (unit), w offset of s
    float4 info;             // x tank count, y noise seed, z vacuum 0..1, w unused
    FrostTank tanks[FROST_MAX_TANKS];
};

struct PlumeUniforms {
    float4 exitPos;          // xyz camera-relative, w exit radius
    float4 axis;             // xyz exhaust direction, w visible length
    float4 axisFar;          // xyz lagged far-field axis, w distance along axis to the pad
    float4 shape;            // jet radius, shock spacing, diamond strength, boundary spread tan
    float4 look;             // vacuumness, brightness, afterburn, core length
    float4 anim;             // time, flash, steps, mode (0 free jet, 1 ground interaction)
    float4 ground;           // xyz impingement point (camera-relative), w ground factor
    float4 ground2;          // wall-jet radius, visual wall-jet speed, shock ring age, tilt sin
    float4 ground3;          // xy horizontal axis dir (world xz), z cameraWorld.y, w fuel-rich start factor
    float4 boundsMin;        // camera-relative AABB of the proxy volume
    float4 boundsMax;
    float4 bell;             // x bell length exit→throat (m), y throat radius, z under-expansion 0..1 (altitude look), w core gain
    float4 prop;             // propellant look (EngineLook.propellant): x kerolox, y hydrolox, z soot, w expansion ratio/100
                             // (reserved). All 0 = methalox (the approved look, unchanged). 13 × float4 = 208 B.
};

// Manual-flight steering rings (SteeringRings.metal). Mirrors RingUniforms in Renderer/ShaderTypes.swift
// (7 × float4 = 112 B, same order). Colours = Engine/StyleTokens.swift ringColors.
struct RingUniforms {
    float4 colors[5];        // rgb per colour index: 0 pitch (cyan), 1 heading (orange), 2 nose, 3 prograde, 4 retrograde
    float4 params;           // x line width (fraction of the screen height), y brightness, z opacity, w glow
    float4 centre;           // xyz ring centre (camera-relative), w radius: the half behind the craft fades
};

// Reentry bow shock (windward only, thin, analytic) around one vehicle body (Plasma.metal plasmaFragment). Mirrors
// PlasmaUniforms in Renderer/ShaderTypes.swift (5 × float4 = 80 B, same order).
struct PlasmaUniforms {
    float4 a;                // xyz camera-relative body base (engine end), w hull radius (m)
    float4 b;                // xyz camera-relative body top (nose), w glow strength 0..1 (FlightBody.plasma)
    float4 flow;             // xyz unit direction the air streams past the body (= −air-relative velocity), w speed km/s
    float4 boundsMin;        // camera-relative AABB of the proxy box, w noise octaves (quality tier 1..3)
    float4 boundsMax;        // w time (s, wrapped)
};

// Reentry heating ON the vehicle's own surfaces (ReentryHeat.metal: additive pass over the hull meshes, one per
// glowing body, shared by every draw of that body). Mirrors HeatUniforms in Renderer/ShaderTypes.swift (8 × float4 = 128 B).
struct HeatUniforms {
    float4 flow;             // xyz unit direction the air streams past the body (= −air-relative velocity), w speed km/s
    float4 centre;           // xyz camera-relative hull centre, w hull half extent along the flow (m)
    float4 heat;             // x plasma 0..1 (FlightBody.plasma), y peak skin temperature K, z dynamic pressure 0..1 (log), w time (s, wrapped)
    float4 shape;            // x hull radius (m), y hull length (m), z noise octaves (quality 1..3), w per-body seed
    float4 axis;             // xyz hull axis (engine end → nose), w stagnation heat flux 0..1 (log, 20 kW/m² → 3 MW/m²)
    float4 tempLo;           // sim skin temperature (K) per part along the axis, stations 0..3 (FlightSim.thermalProfile)
    float4 tempHi;           // stations 4..7
    float4 profile;          // x first station's start, y last station's end (m along the axis from the body base),
                             // z hottest part's absorbed flux 0..1 (log, as axis.w), w 1 = profile valid
};

// Plasma trail / ionised wake ribbon (Plasma.metal trailVertex/trailFragment). One point of a body's position history,
// camera-relative (double-precision history on the CPU, floating-origin safe). Mirrors TrailPoint (2 × float4 = 32 B).
struct TrailPoint {
    float4 pos;              // xyz camera-relative centre, w trail radius here (m)
    float4 info;             // x distance from the head along the trail (m), y glow 0..1, z age (s), w smoke 0..1
};
// Per-trail parameters. Mirrors TrailUniforms (3 × float4 = 48 B).
struct TrailUniforms {
    float4 p;                // x point count, y speed km/s (now), z time (s, wrapped), w seed
    float4 q;                // x ionisation 0..1 (speed → pink/violet), y noise octaves 1..3, z head glow 0..1, w total length (m)
    float4 r;                // x minimum on-screen half width (px), yzw unused
};

// GPU particle state (one slot of the fixed-size ring buffer). Mirrors GPUParticle in Engine/Particles.swift.
struct GPUParticle {
    float4 posLife;          // xyz world position (m), w lifetime (s); life <= 0 = dead slot
    float4 velAge;           // xyz velocity (m/s), w age (s)
    float4 params;           // x kind, y start size (m), z end size (m), w seed
};

// Spawn record: written by the CPU into a small per-frame buffer, copied into the ring by particleSpawn.
struct ParticleSpawn {
    GPUParticle p;
    uint4 slot;              // x ring slot index
};

// Crash effects (CrashFX.metal). Mirror CrashSprite / CrashDecal in Renderer/ShaderTypes.swift byte for byte.
struct CrashSprite {
    float4 a;                // xyz camera-relative centre, w radius (m)
    float4 b;                // x kind, y age / life, z seed, w heat 0..1
    float4 c;                // xyz velocity (m/s), w soot 0..1 (fireball / smoke) or brightness (sparks)
};
struct CrashDecal {
    float4 a;                // xyz camera-relative centre, w radius (m)
    float4 b;                // xyz local vertical, w kind (0 scorch, 1 shock ring, 2 water foam ring)
    float4 c;                // x age / life, y strength, z seed, w half band (m)
};

// Flow field + collision parameters for the particle update kernel. Mirrors ParticleSimUniforms (Swift).
struct ParticleSimUniforms {
    float4 imp;              // xyz impingement point (world), w dt
    float4 jet;              // x stagnation radius, y wall-jet radius, z wall-jet speed (visual), w time
    float4 tilt;             // xy horizontal exhaust direction, z tilt sin, w ground factor
    float4 counts;           // x capacity, y spawn count, z engine-rich 0..1, w jet active 0..1
    float4 axis;             // xyz exhaust axis (world), w outdoor site (1) / hangar floor only (0)
    float4 exitPos;          // xyz nozzle exit (world), w unused
    float4 wind;             // xyz wind velocity (world, m/s) that drifting gas/steam relaxes toward
};

// One instanced pad member (launch tower lattice, stair treads, deflector ribs, bolts, fence; Renderer+Pad.swift).
// Mirrors PadInstanceXform in Renderer/ShaderTypes.swift (112 bytes).
struct PadInstanceXform {
    float4x4 model;          // unit member → pad frame (scale × rotation × translation)
    float4 n0;               // xyz normal-matrix column 0, w member length (m): uv.y (0…1 along) → metres
    float4 n1;               // xyz column 1, w member width (m): uv.x → metres
    float4 n2;               // xyz column 2, w unused
};

struct VertexIn {
    float4 position [[attribute(0)]];
    float4 normal   [[attribute(1)]];
    float4 uv       [[attribute(2)]];
};

struct FSQOut {
    float4 position [[position]];
    float2 uv;
};

// ---------- noise ----------
inline float hash11(float p) { p = fract(p * 0.1031); p *= p + 33.33; p *= p + p; return fract(p); }
inline float hash31(float3 p3) {
    p3 = fract(p3 * 0.1031);
    p3 += dot(p3, p3.zyx + 31.32);
    return fract((p3.x + p3.y) * p3.z);
}
inline float hash21(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}
inline float vnoise3(float3 p) {
    float3 i = floor(p);
    float3 f = fract(p);
    float3 u = f * f * (3.0 - 2.0 * f);
    float n000 = hash31(i), n100 = hash31(i + float3(1,0,0));
    float n010 = hash31(i + float3(0,1,0)), n110 = hash31(i + float3(1,1,0));
    float n001 = hash31(i + float3(0,0,1)), n101 = hash31(i + float3(1,0,1));
    float n011 = hash31(i + float3(0,1,1)), n111 = hash31(i + float3(1,1,1));
    return mix(mix(mix(n000, n100, u.x), mix(n010, n110, u.x), u.y),
               mix(mix(n001, n101, u.x), mix(n011, n111, u.x), u.y), u.z);
}
inline float vnoise2(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(hash21(i), hash21(i + float2(1,0)), u.x), mix(hash21(i + float2(0,1)), hash21(i + float2(1,1)), u.x), u.y);
}
inline float fbm3(float3 p, int oct) {
    float a = 0.5, s = 0.0;
    for (int i = 0; i < oct; i++) { s += a * vnoise3(p); p = p * 2.03 + float3(1.7, 9.2, 3.1); a *= 0.5; }
    return s;
}
inline float fbm2(float2 p, int oct) {
    float a = 0.5, s = 0.0;
    for (int i = 0; i < oct; i++) { s += a * vnoise2(p); p = p * 2.03 + float2(1.7, 9.2); a *= 0.5; }
    return s;
}
inline float ign(float2 px) { return fract(52.9829189 * fract(dot(px, float2(0.06711056, 0.00583715)))); }
/// Ray-march start offset: interleaved gradient noise in space + a golden-ratio offset per frame, so every
/// pixel walks a low-discrepancy sequence over time and the temporal resolve averages it out (no static
/// dither pattern, no white-noise grain).
inline float marchJitter(float2 px, float frameOffset) { return fract(ign(px) + frameOffset); }

inline float luminance(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

// Approximate blackbody colour (linear sRGB, normalised) for 1000–12000 K.
inline float3 blackbodyColor(float t) {
    t = clamp(t, 1000.0, 12000.0) / 100.0;
    float r, g, b;
    if (t <= 66.0) { r = 1.0; g = clamp(0.39008157 * log(t) - 0.63184144, 0.0, 1.0); }
    else { r = clamp(1.29293618 * pow(t - 60.0, -0.1332047592), 0.0, 1.0); g = clamp(1.12989086 * pow(t - 60.0, -0.0755148492), 0.0, 1.0); }
    if (t >= 66.0) b = 1.0; else if (t <= 19.0) b = 0.0; else b = clamp(0.54320678 * log(t - 10.0) - 1.19625408, 0.0, 1.0);
    float3 c = float3(r, g, b);
    return c * c; // to linear
}
// Visible radiance scale of a hot surface (Stefan–Boltzmann-ish, visible band dominated): 0 below ~750 K.
inline float glowIntensity(float tK) {
    float x = max(tK - 720.0, 0.0) / 600.0;
    return x * x * x * 2.5;
}

// Sky radiance seen from the given altitude (km). Sun fixed high in the sky.
inline float3 skyRadiance(float3 d, float altKm, float vacuum, float time, float3 sunDir) {
    float a = vacuum > 0.5 ? 200.0 : altKm;
    float thin = clamp(a / 60.0, 0.0, 1.0);
    float up = clamp(d.y, -1.0, 1.0);
    // hazy, pale grey-blue Texas sky at sea level; deep blue → black with altitude
    float3 zenith = mix(float3(0.34, 0.45, 0.62), float3(0.002, 0.003, 0.010), pow(thin, 0.6));
    float3 horizon = mix(float3(0.70, 0.74, 0.78), float3(0.05, 0.10, 0.25), pow(thin, 0.8));
    horizon = mix(horizon, float3(0.0), smoothstep(0.7, 1.0, thin) * 0.85);
    float h = pow(1.0 - max(up, 0.0), 4.0);
    float3 c = mix(zenith, horizon, h) * 2.2;
    if (up < 0.0) {
        float3 ground = mix(float3(0.26, 0.20, 0.15), float3(0.04, 0.07, 0.12), thin);
        c = mix(horizon * 2.2, ground, smoothstep(0.0, 0.15, -up));
    }
    float sd = max(dot(d, sunDir), 0.0);
    c += float3(1.0, 0.93, 0.85) * pow(sd, 8.0) * 0.6 * (1.0 - thin * 0.8);
    // stars once the sky is dark
    if (thin > 0.4 && up > -0.05) {
        float3 sp = d * 420.0;
        float3 cell = floor(sp);
        float s = hash31(cell);
        float3 off = fract(sp) - 0.5;
        float star = step(0.9965, s) * smoothstep(0.25, 0.0, length(off)) * (0.6 + 2.0 * hash31(cell + 3.1));
        c += float3(star) * smoothstep(0.4, 0.9, thin) * 1.5;
    }
    return c;
}

// ---------- basic round Earth (analytic sphere drawn by the sky pass) ----------
// R = 6,371,000 m, centred straight below the TSR pad (pad frame = Earth-fixed local tangent frame of FlightSim, so the
// planet does not rotate in render space). Everything is camera-relative; the ray–sphere test uses the camera's
// altitude h and local vertical (computed in double precision on the CPU) so it stays stable from 1 m to 20,000 km.
// The flat site meshes are opaque and win over the sphere near the pads; they fade out with altitude.

/// Distance along the unit ray d to the Earth surface, or -1 when the ray misses it.
inline float earthHit(float3 d, constant FrameUniforms& f) {
    float R = f.earth.w;
    if (R <= 0.0) return -1.0;
    float h = max(f.earthUp.w, 0.0);
    float Rh = R + h;
    float mu = dot(d, f.earthUp.xyz);
    float b = Rh * mu;                       // dot(camera - centre, d)
    float cc = h * (2.0 * R + h);            // |camera - centre|^2 - R^2, exact
    float disc = b * b - cc;
    if (b >= 0.0 || disc <= 0.0) return -1.0;
    return cc / (-b + sqrt(disc));           // near root, cancellation-free
}

inline float psLandMask(float3 n);   // defined below (PlanetSurface mirror)

/// Continents for the far planet impostor (sky pass): the same land mask as PlanetSurface / the terrain mesh, so the
/// ray-traced Earth seen from altitude matches the terrain patches (coast 10 km E of the pad, Gulf to the east).
inline float earthLand(float3 n) { return psLandMask(n); }

/// Sky / planet radiance seen along the unit ray d (camera-relative world directions).
inline float3 earthSkyRadiance(float3 d, constant FrameUniforms& f) {
    float3 sunDir = f.sunDir.xyz;                               // = f.lightDir.xyz (Renderer.sunDirection)
    float3 up = f.earthUp.xyz;
    float h = max(f.earthUp.w, 0.0);
    float R = f.earth.w;
    float altKm = h * 0.001;
    float thin = clamp(altKm / 60.0, 0.0, 1.0);
    float mu = dot(d, up);
    float Rh = R + h;
    float muH = -sqrt(max(h * (2.0 * R + h), 0.0)) / Rh;       // cosine of the geometric horizon (dips with altitude)
    float3 sunC = float3(1.0, 0.94, 0.86) * 4.6;
    float3 atmBlue = float3(0.30, 0.52, 1.0);

    // ---- sky behind / around the planet: altitude-dependent gradient relative to the true horizon ----
    float3 zenith = mix(float3(0.34, 0.45, 0.62), float3(0.002, 0.003, 0.010), pow(thin, 0.6));
    float3 horizon = mix(float3(0.70, 0.74, 0.78), float3(0.05, 0.10, 0.25), pow(thin, 0.8));
    horizon = mix(horizon, float3(0.0), smoothstep(0.7, 1.0, thin) * 0.85);
    float above = clamp((mu - muH) / max(1.0 - muH, 1e-3), 0.0, 1.0);
    float3 sky = mix(zenith, horizon, pow(1.0 - above, 4.0)) * 2.2;
    sky *= exp(-max(altKm - 60.0, 0.0) / 25.0);                   // above the air: black space (the limb is added below)
    float sd = max(dot(d, sunDir), 0.0);
    sky += float3(1.0, 0.93, 0.85) * pow(sd, 8.0) * 0.6 * (1.0 - thin * 0.8);
    // (the solar disk itself is added by the sky pass only: sunDiskRadiance, below)
    // stars once the sky is black (above ~80 km)
    if (f.earthMisc.y > 0.01) {
        float3 sp = d * 420.0;
        float3 cell = floor(sp);
        float s = hash31(cell);
        float3 off = fract(sp) - 0.5;
        float star = step(0.9965, s) * smoothstep(0.25, 0.0, length(off)) * (0.6 + 2.0 * hash31(cell + 3.1));
        sky += float3(star) * f.earthMisc.y * 1.5;
    }

    float t = earthHit(d, f);
    if (t < 0.0) {
        // ---- limb: thin glowing atmosphere shell, brightest where the ray grazes the surface, lit side only ----
        float dmin = Rh * sqrt(max(1.0 - mu * mu, 0.0));
        float hm = (mu < 0.0) ? dmin - R : h;                     // closest approach height above the surface
        float3 cp = up * Rh + d * max(-Rh * mu, 0.0);              // closest point, relative to the centre
        float lit = smoothstep(-0.25, 0.35, dot(normalize(cp), sunDir));
        float shell = exp(-max(hm, 0.0) / 9000.0);
        float limb = shell * lit * smoothstep(5.0, 40.0, altKm);   // only reads as a rim from high up
        return sky * (1.0 - 0.6 * limb) + atmBlue * limb * 3.2 + float3(0.55, 0.75, 1.0) * pow(shell, 6.0) * lit * 2.0 * thin;
    }

    // ---- planet surface ----
    float3 n = normalize(up * Rh + d * t);
    float land = earthLand(n);
    // polar caps around the rotation axis (pad latitude 26.0° N: axis = (0, sin φ, −cos φ) in the pad frame)
    float3 axisN = float3(0.0, 0.4384, -0.8988);
    float lat = abs(dot(n, axisN));
    float ice = smoothstep(0.945, 0.965, lat + 0.02 * (fbm3(n * 9.0, 2) - 0.5));
    float tex = fbm3(n * 40.0 + 1.7, 3);
    float3 ocean = mix(float3(0.010, 0.035, 0.095), float3(0.020, 0.070, 0.150), tex);
    float3 dry = mix(float3(0.19, 0.16, 0.10), float3(0.09, 0.12, 0.05), smoothstep(0.35, 0.65, tex));   // scrub ↔ green
    float3 alb = mix(ocean, dry, land);
    alb = mix(alb, float3(0.80, 0.83, 0.86), ice);
    float ndl = max(dot(n, sunDir), 0.0);
    float3 col = alb * sunC * ndl + alb * 0.06;                                  // sun + faint skylight
    float3 rl = reflect(d, n);
    col += sunC * pow(max(dot(rl, sunDir), 0.0), 180.0) * 0.35 * (1.0 - land) * (1.0 - ice) * ndl;   // ocean glint
    // aerial perspective: sea-level-equivalent air column between the camera and the ground (exponential
    // atmosphere, 8 km scale height; ≈ the path length when low, H / cos(zenith) from space), over a ~45 km visibility
    float cosS = max(-dot(d, n), 0.035);
    float column = 8000.0 * (1.0 - exp(-min(h, 200000.0) / 8000.0)) / cosS;
    float haze = 1.0 - exp(-column / 70000.0);
    float3 hazeC = mix(horizon * 2.2, atmBlue * 0.55, thin) * (0.25 + 0.75 * smoothstep(-0.15, 0.3, dot(n, sunDir)));
    return mix(col, hazeC, clamp(haze, 0.0, 1.0));
}

// ---------- the sun (sky pass only; skyRadiance / earthSkyRadiance carry just the broad glow) ----------
/// Atmospheric transmittance toward the sun. muS = cos(sun zenith) at the camera, h camera altitude (m), R planet radius.
/// Exponential air (H = 8 km) with Rayleigh + Gulf-coast haze zenith optical depth; Kasten–Young air mass above the
/// horizon, Chapman grazing column through the tangent height when the sun sits below the camera's horizontal (orbit).
inline float3 sunTransmittance(float muS, float h, float R) {
    const float H = 8000.0;
    const float3 tauZ = float3(0.09, 0.13, 0.24);           // sea-level zenith optical depth (R, G, B), Rayleigh + light haze
    float col;                                              // sea-level-equivalent column, in units of H
    if (muS >= 0.0) {
        float elev = asin(clamp(muS, 0.0, 1.0)) * 57.29578;
        col = exp(-h / H) / (muS + 0.50572 * pow(elev + 6.07995, -1.6364));
    } else {
        float hm = (R + h) * sqrt(max(1.0 - muS * muS, 0.0)) - R;   // tangent height of the sun ray
        float side = sqrt(M_PI_F * R / (2.0 * H));                     // one-sided grazing column / (n0 H)
        col = side * max(2.0 * exp(-max(hm, -2.0 * H) / H) - exp(-h / H), 0.0);
    }
    return exp(-tauZ * min(col, 400.0));
}

/// Solar disk (0.53 deg, limb darkening u = 0.6, HDR) plus a tight aureole, reddened by transmittance. Radiance to
/// ADD along the unit ray d; the caller hides it where the ray hits the planet / ground.
inline float3 sunDiskRadiance(float3 d, float3 sunDir, float angR, float3 trans, float air) {
    float ang = 2.0 * asin(min(length(d - sunDir) * 0.5, 1.0));     // precise at small angles (acos is not)
    float r = ang / max(angR, 1e-5);
    float3 sunC = float3(1.0, 0.97, 0.93);
    float3 c = float3(0.0);
    if (r < 1.0) {
        float mu = sqrt(max(1.0 - r * r, 0.0));
        float limb = 1.0 - 0.6 * (1.0 - mu);                          // linear limb darkening
        float edge = 1.0 - smoothstep(0.90, 1.0, r);                  // ~1 px soft edge at phone resolutions
        c += sunC * limb * edge * 1500.0;
    }
    // aureole (forward scattering): only in air, grows a little with haze along the path
    float glow = 6.0 * exp(-ang / 0.010) + 1.2 * exp(-ang / 0.045);
    c += sunC * glow * air;
    return c * trans;
}

// ---------- site collision geometry (world metres) ----------
// Built on the CPU from the same ImpingementSurface list the plume raycast and the vehicle contact use
// (GameEngine.siteShapes), uploaded every frame — no hand-copied numbers. Used by the plume (clip +
// deflection) and the particle kernel (collisions).
struct SiteShapes {
    float4 info;           // x box count, y ground has the trench cut (1), z ground plane y
    float4 trenchC;
    float4 trenchH;
    float4 boxC[16];
    float4 boxH[16];
};

inline float sdBox(float3 p, float3 c, float3 h) {
    float3 q = abs(p - c) - h;
    return length(max(q, 0.0)) + min(max(q.x, max(q.y, q.z)), 0.0);
}
/// Signed distance to the nearest solid surface of the site.
inline float siteSDF(float3 p, constant SiteShapes& s) {
    float d = p.y - s.info.z;
    if (s.info.y > 0.5) d = max(d, -sdBox(p, s.trenchC.xyz + float3(0.0, 1.0, 0.0), s.trenchH.xyz + float3(0.0, 1.0, 0.0)));
    int n = int(s.info.x);
    for (int i = 0; i < 16; i++) {
        if (i >= n) break;
        d = min(d, sdBox(p, s.boxC[i].xyz, s.boxH[i].xyz));
    }
    return d;
}
inline float3 siteNormal(float3 p, constant SiteShapes& s) {
    const float e = 0.05;
    float3 n = float3(siteSDF(p + float3(e, 0.0, 0.0), s) - siteSDF(p - float3(e, 0.0, 0.0), s),
                      siteSDF(p + float3(0.0, e, 0.0), s) - siteSDF(p - float3(0.0, e, 0.0), s),
                      siteSDF(p + float3(0.0, 0.0, e), s) - siteSDF(p - float3(0.0, 0.0, e), s));
    float l = length(n);
    return l > 1e-5 ? n / l : float3(0.0, 1.0, 0.0);
}

// ---------- tileable 3D noise textures (generated once on the GPU, see Noise.metal) ----------
// noiseBase  64^3 rg16f: r = Perlin-Worley billows, g = Worley fbm (low-frequency shape)
// noiseDetail 32^3 r16f: Worley fbm for edge erosion
constexpr sampler kNoiseSampler(filter::linear, address::repeat);
inline float2 noiseBase(texture3d<float> t, float3 p) { return t.sample(kNoiseSampler, p).rg; }
inline float noiseDetail(texture3d<float> t, float3 p) { return t.sample(kNoiseSampler, p).r; }

// ---------- whole-world surface: mirror of Physics/PlanetSurface.swift (keep in step, same constants & order) ----------
// n = unit direction from the Earth centre in the pad frame (pad = (0,1,0)). Lattice hash is bit-identical with the
// Swift; the float path uses only + - * fma floor min max abs + precise::divide (matches unless fast-math
// reassociates: ulp-level). Waves use sin/cos (not bit-exact). Not called anywhere yet.

inline float psHash(int ix, int iy, int iz, uint seed) {
    uint h = uint(ix) * 0x8da6b343u + uint(iy) * 0xd8163841u + uint(iz) * 0xcb1ab31fu + seed;
    h ^= h >> 16;
    h *= 0x7feb352du;
    h ^= h >> 15;
    h *= 0x846ca68bu;
    h ^= h >> 16;
    return float(h >> 8) * 5.9604645e-08;
}

inline float psLerp(float a, float b, float t) { return fma(t, b - a, a); }

inline float psSmooth(float lo, float inv, float x) {
    float t = min(max((x - lo) * inv, 0.0), 1.0);
    return t * t * fma(-2.0, t, 3.0);
}

inline float psNoise(float3 p, uint seed) {
    float3 fl = floor(p);
    float3 f = p - fl;
    int ix = int(fl.x), iy = int(fl.y), iz = int(fl.z);
    float ux = f.x * f.x * fma(-2.0, f.x, 3.0);
    float uy = f.y * f.y * fma(-2.0, f.y, 3.0);
    float uz = f.z * f.z * fma(-2.0, f.z, 3.0);
    float x00 = psLerp(psHash(ix, iy, iz, seed), psHash(ix + 1, iy, iz, seed), ux);
    float x10 = psLerp(psHash(ix, iy + 1, iz, seed), psHash(ix + 1, iy + 1, iz, seed), ux);
    float x01 = psLerp(psHash(ix, iy, iz + 1, seed), psHash(ix + 1, iy, iz + 1, seed), ux);
    float x11 = psLerp(psHash(ix, iy + 1, iz + 1, seed), psHash(ix + 1, iy + 1, iz + 1, seed), ux);
    return psLerp(psLerp(x00, x10, uy), psLerp(x01, x11, uy), uz);
}

inline float psFbm(float3 p, int octaves, uint seed) {
    float a = 0.5, s = 0.0;
    for (int i = 0; i < octaves; i++) {
        s = fma(a, psNoise(p, seed + uint(i) * 0x9e3779b9u), s);
        p = fma(p, float3(2.0), float3(1.7, 9.2, 3.1));
        a *= 0.5;
    }
    return s;
}

/// Squared chord from the pad direction (units of R²); far side = 4.
inline float psPadDist2(float3 n) { return n.y > 0.0 ? fma(n.x, n.x, n.z * n.z) : 4.0; }

/// Signed continent value (> 0 land), PlanetSurface.landValue.
inline float psLandValue(float3 n) {
    const float landThreshold = 0.524, coastD = 6.5924e-05;
    const float2 coastDir = float2(0.45, 0.893);
    float c = psFbm(fma(n, float3(2.6), float3(11.3, 4.7, 2.9)), 5, 0x1234567u);
    float det = psFbm(fma(n, float3(11.0), float3(3.1, 3.1, 3.1)), 3, 0x2345678u);
    float v = fma(0.18, det - 0.5, c);
    float d2 = psPadDist2(n);
    float q = max(fma(d2, -25.0, 1.0), 0.0);
    float near = q * q * q;
    float wob = psFbm(fma(n, float3(60.0), float3(7.7, 7.7, 7.7)), 4, 0x3456789u) - 0.5;
    float wamt = psSmooth(9e-6, 2564.1025, d2);
    float x = fma(0.03 * wob, wamt, coastD - fma(coastDir.x, n.x, coastDir.y * n.z));
    float bias = min(max(x * 14.0, -0.35), 0.35);
    v = fma(near, bias, v);
    float core = 1.0 - psSmooth(0.0016, 500.0, d2);
    v = fma(core, (landThreshold + bias) - v, v);
    return v - landThreshold;
}

/// 0..1 land mask (1 = land), PlanetSurface.landMask.
inline float psLandMask(float3 n) { return psSmooth(-0.01, 50.0, psLandValue(n)); }

/// Great mountain ranges, PlanetSurface.rangeMask / rangeHeight (0 within 150 km of the pad).
inline float psRangeMask(float3 n, float s) {
    float far = psSmooth(5.543e-04, 508.0, psPadDist2(n));
    if (far <= 0.0) return 0.0;
    float inland = psSmooth(0.005, 25.0, s);
    if (inland <= 0.0) return 0.0;
    float bn = psFbm(fma(n, float3(3.2), float3(4.1, 7.3, 1.9)), 3, 0x789abcdu);
    float belt = 1.0 - psSmooth(0.012, 33.333332, abs(bn - 0.5));
    if (belt <= 0.0) return 0.0;
    float iv = psSmooth(0.25, 4.0, psFbm(fma(n, float3(9.0), float3(8.8, 2.4, 5.6)), 2, 0x89abcdeu));
    return far * inland * belt * fma(0.65, iv, 0.35);
}

inline float psRangeHeight(float3 n) {
    float wx = psFbm(fma(n, float3(40.0), float3(1.1, 5.5, 3.3)), 2, 0x9abcdefu) - 0.5;
    float wz = psFbm(fma(n, float3(40.0), float3(6.2, 0.4, 7.9)), 2, 0xabcdef1u) - 0.5;
    float3 p = fma(n, float3(140.0), float3(wx * 2.6, 0.0, wz * 2.6));
    float sum = 0.0, amp = 1.0, weight = 1.0;
    for (int i = 0; i < 6; i++) {
        float v = psNoise(p, 0xbcdef12u + uint(i) * 0x9e3779b9u);
        float sig = 1.0 - abs(fma(2.0, v, -1.0));
        sig = sig * sig * weight;
        weight = min(max(sig * 2.0, 0.0), 1.0);
        sum = fma(sig, amp, sum);
        p = fma(p, float3(2.03), float3(3.7, 1.9, 6.1));
        amp *= 0.5;
    }
    float r = sum * 0.5;
    return fma(r, fma(6400.0, r, 2200.0), 700.0);
}

/// Pad-side beach + dunes, PlanetSurface.coastProfile (xd ≥ 230 m toward bearing ~153°, waterline ~420 m).
inline float psCoastProfile(float3 n, float xd, float hPad) {
    const float R = 6371000.0;
    float ux = n.x * R, uz = n.z * R;
    float al = fma(0.893, ux, -0.45 * uz);
    float dn = psFbm(float3(ux * 0.011, 0.5, uz * 0.011), 3, 0xcdef123u);
    float hum = psNoise(float3(ux * 0.045, 1.5, uz * 0.045), 0xdef1234u);
    float cusp = (psNoise(float3(al * 0.02, 2.5, 0.5), 0xef12345u) - 0.5) * 24.0;
    float x = xd - cusp * psSmooth(300.0, 0.016666668, xd);
    float crest = min(max(fma(8.0, dn - 0.5, 3.6) + 1.2 * hum, 2.0), 6.0);
    float xc = fma(30.0, dn - 0.5, 272.0);
    float berm = 1.2;
    float h;
    if (x < xc) {
        float t = psSmooth(230.0, precise::divide(1.0, xc - 230.0), x);
        h = fma(t, crest - hPad, hPad);
    } else if (x < 330.0) {
        float t = psSmooth(xc, precise::divide(1.0, 330.0 - xc), x);
        h = fma(t, berm - crest, crest);
    } else {
        h = fma(-0.013333, x - 330.0, berm);
        if (h < -1.6) h = fma(-0.0045, x - 540.0, -1.6);
    }
    float rip = psSmooth(320.0, 0.025, x) * (1.0 - psSmooth(470.0, 0.025, x));
    if (rip > 0.0) h = fma(rip * 0.08, psNoise(float3(ux * 0.4, 3.5, uz * 0.4), 0xf123456u) - 0.5, h);
    return h;
}

/// Terrain height above the datum (m), PlanetSurface.height. R = 6,371,000 m.
inline float psHeight(float3 n) {
    float s = psLandValue(n);
    float e = psFbm(fma(n, float3(24.0), float3(5.1, 1.3, 8.7)), 10, 0x456789au);
    float h;
    if (s >= 0.0) {
        float a = psSmooth(0.0, 20.0, s);
        float hills = fma(260.0, e * e, 8.0);
        float mtn = psSmooth(0.60, 5.5555553, psFbm(fma(n, float3(7.0), float3(2.2, 6.6, 4.4)), 4, 0x56789abu));
        float r = 1.0 - abs(fma(2.0, psFbm(fma(n, float3(48.0), float3(0.7, 3.3, 9.9)), 6, 0x6789abcu), -1.0));
        h = a * fma(1400.0 * mtn, r * r, hills);
        float m = psRangeMask(n, s);
        if (m > 0.0) h = fma(m, psRangeHeight(n), h);
    } else {
        float b = psSmooth(0.0, 12.5, -s);
        float shelf = 120.0 * psSmooth(0.0, 4.0, b);
        float deep = 3800.0 * psSmooth(0.25, 1.3333334, b);
        h = fma(150.0 * (e - 0.5), b * b, -(shelf + deep));
    }
    float d2 = psPadDist2(n);
    float w = 1.0 - psSmooth(8.869e-07, 253685.25, d2);
    if (w > 0.0) {
        float hPad = precise::divide(6371000.0 * d2, n.y * (1.0 + n.y)) - 0.05;   // R/n.y - R - 0.05, no cancellation
        float xd = fma(0.45, n.x, 0.893 * n.z) * 6371000.0;                       // m toward the beach
        float hNear = xd < 230.0 ? hPad : psCoastProfile(n, xd, hPad);
        h = fma(w, hNear - h, h);
    }
    return h;
}

inline bool psIsOcean(float3 n) { return psHeight(n) < -0.1; }

/// Gerstner swell, PlanetSurface.waves (Renderer passes PlanetSurface.gpuWaves at buffer 4): 2 float4 per wave,
/// a = (kx, kz, phase at the camera mod 2pi, amp), b = (q, wavelength, 0, 0). Non-commensurate wavelengths and
/// directions: the sea never tiles. Phase = dot(k, camera-relative world xz) + a.z (the Double part is on the CPU,
/// so it is continuous and precise anywhere). Displacement / normal axes: (world x, up, world z).
#define PS_MAX_WAVES 16

/// Geometric displacement at camera-relative xz; waves shorter than ~4 vertex spacings are left to the normals
/// (spacing = local mesh spacing in m), so the mesh never aliases into chop.
inline float3 psWaveDisplacement(float2 xz, constant float4* wv, int count, float spacing) {
    float3 d = float3(0.0);
    for (int i = 0; i < min(count, PS_MAX_WAVES); i++) {
        float4 a = wv[2 * i], b = wv[2 * i + 1];
        float g = smoothstep(3.0, 6.0, b.y / max(spacing, 1e-3));
        if (g <= 0.0) continue;
        float kl = 6.2831853 / b.y;
        float th = dot(a.xy, xz) + a.z;
        float amp = a.w * g;
        float c = cos(th), sn = sin(th);
        float qa = b.x * amp * c / kl;
        d.x += qa * a.x;
        d.z += qa * a.y;
        d.y += amp * sn;
    }
    return d;
}

/// Per-pixel swell: x,y,z = normal (world x, up, world z), w = height (m). `footprint` = metres per pixel at the
/// point: each wave fades out below ~2 px per wavelength (no sparkle / aliasing). `extra` returns
/// x = lost slope fraction (0..1, widens the glint), y = crest folding (Σ q k a sin, foam > ~0.45), z = foam breakup 0..1.
inline float4 psWaveNormalHeight(float2 xz, constant float4* wv, int count, float footprint, thread float3& extra) {
    float3 nrm = float3(0.0, 1.0, 0.0);
    float hgt = 0.0, fold = 0.0, slopeAll = 0.0, slopeKept = 0.0;
    float th3 = 0.0, th5 = 0.0, th7 = 0.0, th9 = 0.0;
    for (int i = 0; i < min(count, PS_MAX_WAVES); i++) {
        float4 a = wv[2 * i], b = wv[2 * i + 1];
        float kl = 6.2831853 / b.y;
        float th = dot(a.xy, xz) + a.z;
        if (i == 3) th3 = th;
        if (i == 5) th5 = th;
        if (i == 7) th7 = th;
        if (i == 9) th9 = th;
        float f = smoothstep(2.0, 6.0, b.y / max(footprint, 1e-4));
        float ka = kl * a.w;
        slopeAll += ka;
        if (f <= 0.0) continue;
        slopeKept += ka * f;
        float amp = a.w * f;
        float wa = kl * amp;
        float c = cos(th), sn = sin(th);
        float2 dir = a.xy / kl;
        nrm.x -= dir.x * wa * c;
        nrm.z -= dir.y * wa * c;
        nrm.y -= b.x * wa * sn;
        fold += b.x * wa * sn;
        hgt += amp * sn;
    }
    float br = 0.5 + 0.55 * sin(th3 - th7 + 1.3) * sin(th9 + 2.0 * th5) + 0.35 * sin(th7 + th9 * 1.0 - 0.7);
    extra = float3(1.0 - slopeKept / max(slopeAll, 1e-6), fold, clamp(br, 0.0, 1.0));
    return float4(normalize(nrm), hgt);
}

// ---------- nature ground: one height source for trees / grass (mirrors NatureGround in ShaderTypes.swift) ----------
// natureGroundKernel (Trees.metal) fills a camera-centred lattice from psHeight (= PlanetSurface.height, the function
// the terrain mesh, contact physics and the ocean use). Per node float4: x ground world y (curvature included),
// y terrain height above the datum h, z metres toward the pad's beach (PlanetSurface.coastDir), w pad-plane weight.
// The terrain's finest relief is ~0.5 km noise, so bilinear over 32 m nodes stays within centimetres of the mesh.
struct NatureGround {
    float4 grid;    // xy world xz of node (0,0), z node spacing (m), w nodes per side (0 = flat site, no planet)
    float4 earth;   // xy Earth centre world (x, z), z world y of the datum under the pad (Earth centre y + R), w R
};

// Asset trees (Poly Haven tree_small_02, Trees.metal): a compute pass culls the tree grid every frame into per-LOD
// instance lists + indirect draw arguments. Mirrored byte-for-byte in Renderer/ShaderTypes.swift.
#define TREE_LOD_COUNT 4
#define TREE_LIST_COUNT 9          // 0…3 view LODs, 4 near sun-box casters, 5…8 far tree-shadow casters by LOD
#define TREE_LIST_CAP 8192u        // instances per list (TreeCull.listCap)
struct TreeCullParams {
    float4 grid;    // xy grid centre (world xz, snapped to cells), z cell size (m), w cells per side
    float4 misc;    // x time, y wind x, z wind z, w density 0..1
    float4 lodDist; // xyz LOD1…3 geometric error × px per metre at 1 m (0.5 · H · P11): the LOD's error in pixels at 1 m for a
                    // unit-scale tree; the cull switches to it where that, × size / distance, is under lodPx. w far edge (m, horizontal)
    float4 opts;    // x cross-fade band (fraction of the switch distance), y near sun-box casters on, z MSAA samples, w far-shadow refresh (1)
    float4 lodErr;  // xyz LOD1…3 geometric error (m, model scale; Tools/TreeBake p99 surface distance), w far tree-shadow texel (m)
    float4 lodPx;   // x allowed screen error (px), yzw unused
};
struct TreeInstance {
    float4 a;       // xyz world position of the trunk base (sunk into the ground), w size scale
    float4 b;       // x yaw (rad), y oak 0…1 (0 = mesquite), z seed 0…1, w mirror (+1 / −1 along model x)
    float4 c;       // x dither keep-from, y dither keep-below (screen noise in [x, y) is drawn), z camera distance (m), w far-edge haze 0…1
};

/// Far tree shadow: one cached orthographic map over the whole tree draw range (world-anchored texels), so trees
/// shadow themselves, each other and the ground out to the horizon. Normal + light offset by ~a texel (no acne), 4 taps.
inline float treeFarShadow(depth2d<float> tsm, constant FrameUniforms& f, float3 rel, float3 N) {
    if (f.treeShadow.x < 0.5) return 1.0;
    constexpr sampler cmp(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::less_equal);
    float t = f.treeShadow.y;
    float3 p = rel + N * (0.6 * t) + normalize(f.lightDir.xyz) * (0.5 * t);
    float4 q = f.treeLightViewProj * float4(p, 1.0);
    float2 uv = float2(q.x * 0.5 + 0.5, 0.5 - q.y * 0.5);
    if (uv.x <= 0.0 || uv.x >= 1.0 || uv.y <= 0.0 || uv.y >= 1.0 || q.z <= 0.0 || q.z >= 1.0) return 1.0;
    float r = f.treeShadow.z * 0.75;
    float s = tsm.sample_compare(cmp, uv + float2(-r, -r), q.z) + tsm.sample_compare(cmp, uv + float2(r, -r), q.z)
            + tsm.sample_compare(cmp, uv + float2(-r, r), q.z) + tsm.sample_compare(cmp, uv + float2(r, r), q.z);
    return s * 0.25;
}

struct NatureSample {
    float y;        // ground world y
    float h;        // terrain height above sea level (m)
    float xd;       // m toward the beach (pad coast)
    float padW;     // 1 on the pad plane (inside 6 km)
    float slope;    // |gradient| (rise / run)
    bool inside;    // inside the lattice
};

inline NatureSample natureSample(float2 xz, const device float4* g, constant NatureGround& p) {
    NatureSample o;
    if (p.grid.w < 1.5) {                                  // flat test site (no planet): ground plane y = 0, dry
        o.y = 0.0; o.h = 10.0; o.xd = -1.0e4; o.padW = 1.0; o.slope = 0.0; o.inside = true;
        return o;
    }
    int N = int(p.grid.w);
    float sp = p.grid.z;
    float2 u = (xz - p.grid.xy) / sp;
    o.inside = u.x >= 0.0 && u.y >= 0.0 && u.x <= float(N - 1) - 0.001 && u.y <= float(N - 1) - 0.001;
    u = clamp(u, float2(0.0), float2(float(N - 1) - 0.001));
    int2 i = int2(floor(u));
    float2 f = u - float2(i);
    float4 v00 = g[i.y * N + i.x], v10 = g[i.y * N + i.x + 1];
    float4 v01 = g[(i.y + 1) * N + i.x], v11 = g[(i.y + 1) * N + i.x + 1];
    float4 v = mix(mix(v00, v10, f.x), mix(v01, v11, f.x), f.y);
    float gx = mix(v10.x - v00.x, v11.x - v01.x, f.y) / sp;
    float gz = mix(v01.x - v00.x, v11.x - v10.x, f.x) / sp;
    o.y = v.x; o.h = v.y; o.xd = v.z; o.padW = v.w;
    o.slope = sqrt(gx * gx + gz * gz);
    return o;
}

// ---------- terrain patch edge stitching (PlanetTerrain.swift; Terrain.metal + Ocean.metal) ----------
// A patch next to a COARSER neighbour (edges.{x,y,z,w} = 2^levelDifference for edges j=0, j=G-1, i=0, i=G-1; 1 = same
// level) moves its in-between edge vertices (and their skirt) onto the straight line between the coarse vertices, so
// both sides share exactly the same edge: no T-junction cracks, no height / colour / water-depth step at tile borders.
// Vertex layout = TerrainVertex (2 float4: pos, nrm); grid G = 33, then 4 skirts of G.
inline uint psEdgeVid(uint e, uint k, bool skirt) {
    const uint G = 33u;
    if (skirt) return G * G + e * G + k;
    if (e == 0u) return k;
    if (e == 1u) return (G - 1u) * G + k;
    if (e == 2u) return k * G;
    return k * G + (G - 1u);
}

inline void psStitch(uint vid, const device float4* raw, float4 edges, thread float4& pos, thread float4& nrm) {
    const uint G = 33u;
    uint e = 4u, k = 0u;
    bool skirt = false;
    if (vid < G * G) {
        uint i = vid % G, j = vid / G;
        if (j == 0u && edges.x > 1.5) { e = 0u; k = i; }
        else if (j == G - 1u && edges.y > 1.5) { e = 1u; k = i; }
        else if (i == 0u && edges.z > 1.5) { e = 2u; k = j; }
        else if (i == G - 1u && edges.w > 1.5) { e = 3u; k = j; }
    } else {
        uint s2 = vid - G * G;
        e = min(s2 / G, 3u); k = s2 % G; skirt = true;
        float st = e == 0u ? edges.x : (e == 1u ? edges.y : (e == 2u ? edges.z : edges.w));
        if (st < 1.5) e = 4u;
    }
    if (e > 3u) return;
    float stF = e == 0u ? edges.x : (e == 1u ? edges.y : (e == 2u ? edges.z : edges.w));
    uint stp = min(uint(stF + 0.5), 32u);
    uint k0 = (k / stp) * stp;
    if (k0 == k) return;
    uint k1 = min(k0 + stp, G - 1u);
    float t = float(k - k0) / float(stp);
    uint a = psEdgeVid(e, k0, skirt), b = psEdgeVid(e, k1, skirt);
    pos = mix(raw[2u * a], raw[2u * b], t);
    float4 n4 = mix(raw[2u * a + 1u], raw[2u * b + 1u], t);
    nrm = float4(normalize(n4.xyz), n4.w);
}

// ---------- BRDF (shared by PBR.metal and Terrain.metal) ----------
inline float D_GGX(float NoH, float a) {
    float a2 = a * a;
    float d = NoH * NoH * (a2 - 1.0) + 1.0;
    return a2 / (M_PI_F * d * d + 1e-7);
}
inline float V_SmithGGXCorrelated(float NoV, float NoL, float a) {
    float a2 = a * a;
    float gv = NoL * sqrt(NoV * NoV * (1.0 - a2) + a2);
    float gl = NoV * sqrt(NoL * NoL * (1.0 - a2) + a2);
    return 0.5 / (gv + gl + 1e-6);
}
inline float3 F_Schlick(float3 f0, float VoH) {
    float f = pow(1.0 - VoH, 5.0);
    return f0 + (1.0 - f0) * f;
}
// Karis' analytic approximation of the split-sum environment BRDF.
inline float3 envBRDFApprox(float3 f0, float rough, float NoV) {
    const float4 c0 = float4(-1.0, -0.0275, -0.572, 0.022);
    const float4 c1 = float4(1.0, 0.0425, 1.04, -0.04);
    float4 r = rough * c0 + c1;
    float a004 = min(r.x * r.x, exp2(-9.28 * NoV)) * r.x + r.y;
    float2 ab = float2(-1.04, 1.04) * a004 + r.zw;
    return f0 * ab.x + ab.y;
}

// ---------------- cascaded sun shadows (Renderer+Shadows.swift) ----------------
// depth2d_array: slice 0 = subject box, slices 1…n = view cascades (practical split). Reversed depth (1 toward the
// sun): lit when the receiver is at least as close to the sun as the nearest caster, so compare greater_equal.
constant float2 kShadowDisc[16] = {
    float2(-0.94201624, -0.39906216), float2(0.94558609, -0.76890725), float2(-0.094184101, -0.92938870), float2(0.34495938, 0.29387760),
    float2(-0.91588581, 0.45771432), float2(-0.81544232, -0.87912464), float2(-0.38277543, 0.27676845), float2(0.97484398, 0.75648379),
    float2(0.44323325, -0.97511554), float2(0.53742981, -0.47373420), float2(-0.26496911, -0.41893023), float2(0.79197514, 0.19090188),
    float2(-0.24188840, 0.99706507), float2(-0.81409955, 0.91437590), float2(0.19984126, 0.78641367), float2(0.14383161, -0.14100790)
};

// One slice: normal offset (grows toward grazing light) + constant depth bias, both scaled by the slice's texel size;
// fixed Poisson disc with hardware bilinear compare. Returns 1 (lit) outside the slice. `edge` = distance of the
// lookup from the slice border in uv (for the subject box blend).
inline float shadowSlice(depth2d_array<float> sm, uint slice, float3 posRel, float3 nrm, float NoL, int taps,
                         constant FrameUniforms& f, thread float& edge) {
    constexpr sampler cmp(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::greater_equal);
    float4 tx = f.cascadeTexel[slice];
    float3 p = posRel + nrm * (tx.z * (1.0 - 0.6 * NoL));
    float4 sp = f.cascadeViewProj[slice] * float4(p, 1.0);
    float2 uv = float2(sp.x * 0.5 + 0.5, 0.5 - sp.y * 0.5);
    edge = min(min(uv.x, 1.0 - uv.x), min(uv.y, 1.0 - uv.y));
    if (edge <= 0.0 || sp.z < 0.0) return 1.0;
    float ref = min(sp.z, 1.0) + tx.y * tx.x * 0.6;              // ~0.6 texel of depth toward the sun
    float r = tx.w * f.misc.x;
    if (taps <= 1) return sm.sample_compare(cmp, uv, slice, ref);
    float s = 0.0;
    for (int i = 0; i < taps; i++) s += sm.sample_compare(cmp, uv + kShadowDisc[i] * r, slice, ref);
    return s / float(taps);
}

// Sun visibility at a camera-relative position. `taps`: PBR 8 / 12 / 16 by tier (f.shadowMisc.y), terrain 4,
// grass / trees 1. The subject box wins where it covers the point (crisp vehicle / stand shadows), fading into the
// view cascades over its outer 8 %; view cascades blend over the last `band` of each (or dither on Low).
inline float cascadedShadow(depth2d_array<float> sm, float3 posRel, float3 nrm, float NoL, float2 px, int taps,
                            constant FrameUniforms& f) {
    // subject box first: where it fully covers the point, nothing else is needed
    float ss = 1.0, ws = 0.0;
    if (f.shadowSubject.w > 0.5) {
        float edge;
        ss = shadowSlice(sm, 0u, posRel, nrm, NoL, taps, f, edge);
        ws = smoothstep(0.0, 0.04, edge);                        // fades out over the box's outer 4 % per side
        if (ws >= 1.0) return ss;
    }
    int n = int(f.shadowMisc.x + 0.5);
    float vz = -(posRel.x * f.view[0].z + posRel.y * f.view[1].z + posRel.z * f.view[2].z);   // view depth (m)
    float sv = 1.0;
    int c = 0;
    for (; c < n; c++) { if (vz < f.cascadeSplits[c >> 2][c & 3]) break; }
    if (c < n) {
        float lo = c == 0 ? 0.0 : f.cascadeSplits[(c - 1) >> 2][(c - 1) & 3];
        float hi = f.cascadeSplits[c >> 2][c & 3];
        float band = max((hi - lo) * f.shadowMisc.z, 1e-3);
        float t = clamp((vz - (hi - band)) / band, 0.0, 1.0);    // last `band` of this cascade → the next one (or lit)
        float e;
        if (f.shadowMisc.w > 0.5) {
            // dithered blend (Low): one lookup per pixel, the noise hides the seam
            int cc = (t > ign(px)) ? c + 1 : c;
            sv = cc < n ? shadowSlice(sm, uint(cc + 1), posRel, nrm, NoL, cc >= 3 ? min(taps, 4) : taps, f, e) : 1.0;
        } else {
            sv = shadowSlice(sm, uint(c + 1), posRel, nrm, NoL, c >= 3 ? min(taps, 4) : taps, f, e);
            if (t > 0.0) {
                float s2 = (c + 1 < n) ? shadowSlice(sm, uint(c + 2), posRel, nrm, NoL, min(taps, 4), f, e) : 1.0;
                sv = mix(sv, s2, t);
            }
        }
    }
    return mix(sv, ss, ws);
}
