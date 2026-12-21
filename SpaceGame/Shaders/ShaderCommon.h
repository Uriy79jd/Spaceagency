#pragma once
#include <metal_stdlib>
using namespace metal;

// Layouts must match the Swift structs in Renderer/ShaderTypes.swift.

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
    float4 misc;             // x shadow texel, y env mip count, z exposure, w quality level
    float4 scene;            // x outdoor (1) / hangar (0), y per-frame jitter offset (golden-ratio sequence), z,w unused
    float4 earth;            // xyz Earth centre, camera-relative (m), w radius (0 = no planet: flat-site sky)
    float4 earthUp;          // xyz local vertical at the camera, w camera altitude above the sphere (m)
    float4 earthMisc;        // x site fade (1 = flat site fully drawn, 0 = hidden), y star visibility, z 1 = vehicle far from the flat site (no ground clip), w unused
    float4 sunDir;           // xyz unit vector toward the sun (world = camera-relative directions), w angular radius (rad). Set from Renderer.sunDirection; lightDir.xyz equals it
    float4 selA;             // tapped TSR part (capped cylinder): xyz end a, camera-relative; w radius (m)
    float4 selB;             // xyz end b, camera-relative; w blue pulse 0..1 (0 = no selection). Appended after sunDir
    float4 sunCentre;        // xyz Sun centre, camera-relative (m); w radius (m)
    float4 moonCentre;       // xyz Moon centre, camera-relative (m); w radius (m, 0 = not drawn)
    float4 space;            // x pixel angle (rad / px), y Sun close-up (solar filter) 0..1, z Milky Way strength, w star gain
    float4 ambient;          // rgb sky light for things lit without the environment map (smoke, vapour, spray, water): 1 = day,
                             // ~0.001 on a moonless night (SkyClock.skyAmbient)
    float4 potFlood;         // Pot's suit floodlights (PotLight.h): xyz camera-relative position, w intensity (0 = off)
    float4 potFloodDir;      // xyz aim (unit), w cosine of the cone's outer half-angle. Appended after ambient
};
// Depth buffer convention: REVERSED-Z with an infinite far plane (1 = near, 0 = infinitely far / nothing drawn).

struct DrawUniforms {
    float4x4 model;
    float4x4 normalMatrix;
    float4 baseColor;
    float4 params;           // metallic, roughness, kind, highlight
    float4 emissive;         // rgb emissive, w nozzle wall temperature K
    float4 extra;            // x ghost, y thrust fraction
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
    float4 shape;            // fully expanded jet radius, shock-cell spacing, diamond strength, exhaust gamma
    float4 look;             // vacuumness, brightness, afterburn, copper (engine-rich, green)
    float4 anim;             // time, flash, steps, mode (0 free jet, 1 ground interaction)
    float4 ground;           // xyz impingement point (camera-relative), w ground factor
    float4 ground2;          // wall-jet radius, visual wall-jet speed, shock ring age, tilt sin
    float4 ground3;          // xy horizontal axis dir (world xz), z cameraWorld.y, w fuel-rich start factor
    float4 boundsMin;        // camera-relative AABB of the proxy volume
    float4 boundsMax;
    float4 bell;             // x bell length exit→throat (m), y throat radius, z under-expansion 0..1 (altitude look), w core gain
    float4 prop;             // propellant look (EngineLook.propellant): x kerolox, y hydrolox, z soot, w expansion ratio/100
                             // (reserved). All 0 = methalox.
    float4 shock;            // ShockTrain (visual m): x exit → first crossing / Mach disk, y Mach disk radius,
                             // z supersonic core length, w flow separation in the bell 0..1. 14 × float4 = 224 B.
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
    // RCS ice crystals (kind 9) live in the controlled craft's free-falling frame (positions relative to its centre
    // of mass, so they stay precise in orbit, where world positions are thousands of km from the origin)
    float4 craft;            // xyz craft centre of mass, camera-relative; w 1 = valid (0: kind 9 is not drawn)
    float4 craftAccel;       // xyz the craft's non-gravitational acceleration (world axes, m/s²): thrust, drag, pad
    float4 craftAir;         // xyz the air's velocity relative to the craft (world axes, m/s), w air density fraction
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

/// Caustics on a sea floor: the bright network sunlight focused by the moving wave surface forms — the edges of slowly
/// wandering cells (F2 − F1 small), two scales. ~0..1, mean ≈ 0.3. `p` in metres × scale, `t` seconds.
inline float causticPattern(float2 p, float t) {
    float c = 0.0;
    for (int k = 0; k < 2; k++) {
        float2 q = p * (k == 0 ? 1.0 : 1.7) + float2(float(k) * 3.7, float(k) * 1.3);
        float2 i = floor(q), fr = fract(q);
        float f1 = 8.0, f2 = 8.0;
        for (int y = -1; y <= 1; y++) {
            for (int x = -1; x <= 1; x++) {
                float2 g = float2(float(x), float(y));
                float h1 = hash21(i + g), h2 = hash21(i + g + 17.3);
                float2 o = 0.5 + 0.38 * float2(sin(t * (0.6 + 0.4 * h1) + 6.2832 * h2), cos(t * (0.5 + 0.5 * h2) + 6.2832 * h1));
                float2 r = g + o - fr;
                float dd = dot(r, r);
                if (dd < f1) { f2 = f1; f1 = dd; } else if (dd < f2) { f2 = dd; }
            }
        }
        float e = sqrt(f2) - sqrt(f1);
        c += (1.0 - smoothstep(0.0, 0.16, e)) * (k == 0 ? 0.6 : 0.4);
    }
    return c;
}

inline float luminance(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

// ---------- cartoony art style (Settings → Art style; FrameUniforms.scene.w: 1 cartoony, 0 realistic) ----------
// Sunlight falls in two soft-edged bands (lit, half-lit) instead of a smooth falloff, shadows get a crisp edge, shiny
// things a round hard-edged glint, colours come out brighter and more saturated and a soft rim of sky light lines the
// silhouettes. Every lit shader blends its own realistic term toward these by `toon`, so toon = 0 is the old look.
inline float toonOf(constant FrameUniforms& f) { return clamp(f.scene.w, 0.0, 1.0); }
/// Sun reaching a surface: N·L × shadow (realistic) blended toward a lit / half-lit band step with a crisp shadow.
inline float toonSun(float NoL, float sh, float toon) {
    float real = NoL * sh;
    if (toon <= 0.0) return real;
    float band = smoothstep(0.0, 0.07, NoL) * (0.7 + 0.3 * smoothstep(0.36, 0.48, NoL));
    float shT = smoothstep(0.3, 0.7, sh);
    return mix(real, band * shT, toon);
}
/// Brighter, punchier colour (saturation up by a third at toon = 1).
inline float3 toonColor(float3 c, float toon) {
    float l = luminance(c);
    return max(mix(c, mix(float3(l), c, 1.33), toon), 0.0);
}
/// Hard-edged sun glint: a round highlight whose size follows the roughness, none on fully rough surfaces.
inline float toonGlint(float NoH, float rough) {
    float r = clamp(rough, 0.05, 1.0);
    float edge = 1.0 - 0.16 * r * r;
    return smoothstep(edge - 0.006, edge + 0.002, NoH) * (1.0 - r) * 1.6;
}
/// Soft rim of sky light round a silhouette, stronger on the sunny side.
inline float toonRim(float NoV, float NoLraw) {
    return smoothstep(0.55, 0.85, 1.0 - NoV) * (0.3 + 0.7 * smoothstep(-0.2, 0.4, NoLraw));
}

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

// ---------- analytic daylight sky: single-scattered Rayleigh + Mie ----------
/// Kasten–Young relative air mass of a ray whose sine of elevation is s (1 at the zenith, ~38 at the horizon).
inline float skyAirMass(float s) {
    float c = clamp(s, 0.0, 1.0);
    float elevDeg = asin(c) * 57.29578;
    return 1.0 / (c + 0.50572 * pow(elevDeg + 6.07995, -1.6364));
}

/// Sky radiance for a ray at sine-of-elevation `elevSin` whose angle to the sun has cosine `mu`; `sunSin` = sine of the
/// sun's elevation at the viewer; `altKm` = viewer altitude. Blue zenith (Rayleigh, λ⁻⁴), pale whitened horizon band,
/// a forward-scattered Mie aureole round the sun, reddened sunlight when the sun is low, fading to black with altitude.
inline float3 daylightSky(float elevSin, float mu, float sunSin, float altKm) {
    const float3 betaR = float3(5.8e-6, 13.5e-6, 33.1e-6);     // Rayleigh scattering at sea level (1/m)
    const float betaM = 8.0e-6;                                 // clear air: light aerosol (visibility > 100 km)
    const float Hr = 8000.0, Hm = 1200.0;                       // scale heights (m)
    const float3 ozone = float3(0.0098, 0.028, 0.0013);         // zenith optical depth of the ozone layer (Chappuis band)
    float s = max(elevSin, 0.0);
    float am = min(skyAirMass(s), 7.0);                         // horizon column capped: curvature + ground haze
    float lowAir = exp(-altKm / 7.0);                           // air above a high observer looking up
    float horizAir = exp(-altKm / 20.0);                        // the horizon stays bright to great height
    float dens = mix(horizAir, lowAir, smoothstep(0.0, 0.5, s));
    float sR = Hr * am * dens;
    float sM = Hm * am * dens;
    float3 tauV = betaR * sR + float3(betaM * sM);
    float3 selfAtt = (float3(1.0) - exp(-tauV)) / max(tauV, float3(1e-6));
    // sunlight reaching the scattering air: the sun's slant column, weighted toward the thinner air higher up, through
    // the ozone layer (which is what keeps the twilight zenith blue instead of grey)
    float amS = skyAirMass(max(sunSin, 0.0));
    float3 tauS = ((betaR * Hr + float3(betaM * Hm)) * 0.55 * lowAir + ozone) * amS;
    float phR = 0.0596831 * (1.0 + mu * mu);
    const float g = 0.74;
    float den = max(1.0 + g * g - 2.0 * g * mu, 1e-3);
    float phM = 0.0795775 * (1.0 - g * g) / (den * sqrt(den));
    float3 scat = betaR * (phR * sR) + float3(betaM * phM * sM);
    float3 L = scat * selfAtt * exp(-tauS) * 80.0;
    // multiple scattering whitens and dims the horizon band
    float hk = pow(1.0 - s, 4.0);
    float3 grey = float3(luminance(L)) * float3(1.0, 0.98, 0.93);
    L = mix(L, grey, 0.5 * hk) * mix(1.0, 0.72, hk);
    // twilight: once the sun is below the horizon only the air above the Earth's shadow is still sunlit
    // (shadow height over the observer = R (1 / cos depression − 1): ~9 km at 3°, ~35 km at 6°, ~100 km at 10°)
    float lit = 1.0;
    if (sunSin < 0.0) {
        float hs = 6.371e6 * (rsqrt(max(1.0 - sunSin * sunSin, 1e-6)) - 1.0);
        lit = exp(-hs / 8000.0);
    }
    L *= lit;
    // moonless night sky floor: airglow + integrated starlight + light pollution from the coast, fading with altitude
    L += float3(0.0005, 0.0008, 0.0016) * (1.0 - lit) * (1.0 - smoothstep(20.0, 60.0, altKm)) * (0.4 + 0.6 * pow(1.0 - s, 3.0));
    return min(L, float3(40.0));
}

// ---------- the night sky: stars and the Milky Way (seen from space, and from the ground at night) ----------
/// One layer of point stars: at most one star per cell of a 3-D grid of N cells per unit, kept clear of the cell faces
/// so a star is never clipped; magnitudes follow the real count law (≈ 3× more stars per magnitude fainter), colours
/// the blackbody of 3,300–11,000 K. Each star is a Gaussian ~0.65 px wide at any resolution (`pixAng` rad / px).
inline float3 starLayer(float3 d, float N, float density, float seed, float pixAng, float magFaint) {
    float3 c = floor(d * N);
    if (hash31(c * 0.731 + seed) > density) return float3(0.0);
    float3 r = float3(hash31(c + seed + 11.13), hash31(c + seed + 27.71), hash31(c + seed + 41.37));
    float3 sd = normalize(c + 0.2 + 0.6 * r);
    float3 q = sd * N - c;
    if (any(q < float3(0.22)) || any(q > float3(0.78))) return float3(0.0);
    float ang = length(d - sd);
    float sig = pixAng * 0.5;
    float g = exp(-ang * ang / (2.0 * sig * sig));
    if (g < 2e-3) return float3(0.0);
    float u = max(hash31(c + seed + 3.97), 1e-5);
    float mag = max(magFaint + 2.1 * log10(u), -1.4);
    float flux = exp2(-1.3288 * mag);                          // 10^(−0.4 m)
    float t = hash31(c + seed + 8.31);
    float3 col = blackbodyColor(3300.0 + 7700.0 * pow(t, 1.6));
    col = mix(float3(1.0), col / max(luminance(col), 0.05), 0.55);
    return col * flux * g * 4.0;
}

/// The Milky Way: a ~±8° band round a great circle with a brighter, warmer bulge toward the galactic centre, patchy
/// star clouds and the dark dust rift along its middle.
inline float3 milkyWay(float3 d) {
    const float3 gN = normalize(float3(-0.32, 0.55, -0.77));     // galactic north pole in the game sky
    const float3 gC = normalize(cross(gN, float3(1.0, 0.0, 0.0)));
    const float3 gE = cross(gN, gC);
    float b = dot(d, gN);
    float l = atan2(dot(d, gE), dot(d, gC));
    float band = exp(-b * b / 0.018);
    float bulge = exp(-l * l / 0.35 - b * b / 0.04);
    if (band + bulge < 0.01) return float3(0.0);
    float cloud = fbm3(d * 9.0 + 3.1, 3);
    float rift = smoothstep(0.42, 0.72, fbm3(d * 17.0 + 7.7, 3)) * exp(-b * b / 0.0035);
    float glow = band * (0.25 + 0.75 * cloud) * (0.55 + 1.4 * bulge) + bulge * 0.5;
    glow *= 1.0 - 0.8 * rift;
    float3 col = mix(float3(0.66, 0.72, 0.95), float3(1.0, 0.86, 0.68), clamp(bulge * 1.4, 0.0, 1.0));
    return col * glow;
}

/// Everything beyond the air: two star layers (bright sparse, faint dense) + the Milky Way.
/// `starGain` scales the point stars to the eye's adaptation (1 in space / daylight exposure, less at night when the
/// exposure opens up) so faint stars stay pin-points instead of blooming.
inline float3 spaceBackground(float3 d, float pixAng, float milky, float starGain) {
    float pa = max(pixAng, 2e-4);
    float3 c = starLayer(d, 70.0, 0.08, 1.7, pa, 4.2);
    c += starLayer(d, 190.0, 0.06, 7.3, pa, 7.0);
    c *= starGain;
    c += milkyWay(d) * 0.03 * milky;
    return c;
}

// Sky radiance seen from the given altitude (km). Sun fixed high in the sky.
inline float3 skyRadiance(float3 d, float altKm, float vacuum, float time, float3 sunDir) {
    float a = vacuum > 0.5 ? 200.0 : altKm;
    float thin = clamp(a / 60.0, 0.0, 1.0);
    float up = clamp(d.y, -1.0, 1.0);
    float3 c = daylightSky(max(up, 0.0), dot(d, sunDir), sunDir.y, a);
    if (up < 0.0) {
        float3 ground = mix(float3(0.26, 0.20, 0.15), float3(0.04, 0.07, 0.12), thin);
        c = mix(c, ground, smoothstep(0.0, 0.15, -up));
    }
    // stars once the sky is dark (high up, or night)
    float dark = max(smoothstep(0.4, 0.9, thin), 1.0 - smoothstep(-0.2, -0.05, sunDir.y));
    if (dark > 0.01 && up > -0.05) c += spaceBackground(d, 9e-4, 1.0, 1.0) * dark;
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

inline float3 sunTransmittance(float muS, float h, float R);   // defined below (the sun section)

// ---------- aerial perspective (one model for terrain, ocean, grass, trees, vehicles and the planet seen from space) ----------
// Straight path from the camera to a surface point through exponential Rayleigh (H 8 km) + clear-air aerosol (H 1.2 km)
// layers: exact sea-level-equivalent column for a linear height change, per-channel extinction, single-scattered
// sunlight lit by the sun AT the point (terminator, sunset reddening). The multiple-scattering gain (80 in daylightSky)
// applies along long, near-horizontal paths (so the far ground meets the horizon sky seamlessly); steep paths (orbit
// looking down) keep the much smaller single-scatter airlight, so the planet stays crisp from space.
struct AerialOut { float3 T; float3 L; };

inline AerialOut computeAerial(float3 rel, float surfAltM, constant FrameUniforms& f) {
    AerialOut o;
    float L = length(rel);
    float camAlt = max(f.earthUp.w, 0.0);
    float hs = max(surfAltM, 0.0);
    float hlo = min(camAlt, hs), dh = abs(camAlt - hs);
    float xr = dh / 8000.0, xm = dh / 1200.0;
    float gR = xr < 1e-3 ? 1.0 - 0.5 * xr : (1.0 - exp(-xr)) / xr;
    float gM = xm < 1e-3 ? 1.0 - 0.5 * xm : (1.0 - exp(-xm)) / xm;
    float colR = L * exp(-hlo / 8000.0) * gR;
    float colM = L * exp(-hlo / 1200.0) * gM;
    const float3 betaR = float3(5.8e-6, 13.5e-6, 33.1e-6);
    const float betaM = 8.0e-6;
    float3 tR = betaR * colR;
    float tM = betaM * colM;
    float3 tau = tR + float3(tM * 1.1);
    o.T = exp(-tau);
    float3 v = rel / max(L, 1e-3);
    float nu = dot(v, f.sunDir.xyz);
    float phR = 0.0596831 * (1.0 + nu * nu);
    const float g = 0.74;
    float den = max(1.0 + g * g - 2.0 * g * nu, 1e-3);
    float phM = 0.0795775 * (1.0 - g * g) / (den * sqrt(den));
    float R = f.earth.w > 0.0 ? f.earth.w : 6371000.0;
    float3 upP = f.earth.w > 0.0 ? normalize(rel - f.earth.xyz) : float3(0.0, 1.0, 0.0);
    float muS = dot(upP, f.sunDir.xyz);
    float3 Ts = sunTransmittance(muS, hlo + 0.5 * min(dh, 4000.0), R);
    float steep = smoothstep(0.02, 0.3, dh / max(L, 1.0));
    float3 Lsteep = 14.0 * (tR * phR + float3(tM * phM)) * (float3(1.0) - o.T) / max(tau, float3(1e-6)) * Ts;
    // near-horizontal paths in the lower air: the light scattered in can never be brighter than the sky just above
    // the horizon in that direction (the limit of an endless path), so it is that sky radiance × (1 − T) per channel —
    // far ground and sea turn the horizon's colour as they recede instead of washing out to a bright white veil, and
    // the first few kilometres stay clear (a few % at 1 km)
    float3 upC = f.earth.w > 0.0 ? f.earthUp.xyz : float3(0.0, 1.0, 0.0);
    float sunSinC = dot(upC, f.sunDir.xyz);
    float3 skyH = daylightSky(clamp(dot(v, upC), 0.03, 1.0), nu, sunSinC, camAlt / 1000.0);
    float3 Lflat = skyH * (float3(1.0) - o.T);
    o.L = mix(Lflat, Lsteep, steep);
    return o;
}

// ---------- cloud layers over the round Earth (Clouds.metal volumetrics + PBR.metal shell seen from space) ----------
/// Where a ray from altitude `a` (m) with mu = cos(angle to the local vertical) reaches altitude `hgt` over a sphere of
/// radius R: both roots (near, far), or (−1, −1) when it never does. Cancellation-free (Earth-sized R in float).
inline float2 sphereRoots(float a, float mu, float R, float hgt) {
    float Ra = R + a;
    float b = Ra * mu;
    float cc = (a - hgt) * (2.0 * R + a + hgt);
    float D = b * b - cc;
    if (D < 0.0) return float2(-1.0);
    float q = -(b + (b >= 0.0 ? 1.0 : -1.0) * sqrt(D));
    float r2 = abs(q) > 1e-6 ? cc / q : 0.0;
    return float2(min(q, r2), max(q, r2));
}

/// The part [t0, t1] of the ray inside the spherical shell between altitudes hb and ht (cut at tMax).
inline bool shellRange(float a, float mu, float R, float hb, float ht, float tMax, thread float& t0, thread float& t1) {
    float2 rb = sphereRoots(a, mu, R, hb), rt = sphereRoots(a, mu, R, ht);
    if (a > ht) {
        if (rt.x <= 0.0) return false;                  // misses the layer, or it is behind
        t0 = rt.x;
        t1 = rb.x > 0.0 ? rb.x : rt.y;
    } else if (a >= hb) {
        t0 = 0.0;
        t1 = rb.x > 0.0 ? rb.x : rt.y;                  // down into the base, else out through the top
    } else {
        if (rt.y <= 0.0) return false;
        t0 = max(rb.y, 0.0); t1 = rt.y;                 // from below: out through the base, then the top
    }
    t1 = min(t1, tMax);
    return t1 > t0;
}

/// Altitude of the point at distance t along a ray from altitude a (mu as above) — the Earth curving away included.
inline float rayAltitude(float a, float mu, float R, float t) {
    float Ra = R + a;
    return a + t * (2.0 * Ra * mu + t) / (Ra + sqrt(Ra * Ra + 2.0 * Ra * t * mu + t * t));
}

/// Cumulus "weather": how much of the sky the cumulus covers here, from the same global cloud systems the planet
/// shows from orbit (earthCloudCover, Space.h): clear sky under a clear patch (no stray puffs the orbit view doesn't
/// show), broken fields under the edge of a system, an overcast deck right under it.
inline float cumulusCoverage(float globalCover) {
    return clamp(globalCover, 0.0, 1.0);
}

/// Cumulus body from the base noise value (0..1) at coverage cov: how much of the noise turns into cloud. Low cover:
/// only the strongest noise cores (scattered puffs); high cover: they merge into a lumpy deck; no cover: nothing.
inline float cumulusBody(float base, float cov) {
    return clamp((base - mix(0.80, 0.32, cov)) * (1.0 / 0.20), 0.0, 1.0) * smoothstep(0.0, 0.12, cov);
}

/// Cumulus layer: 1.5 km flat bases, tops from ~0.6 km above the base (small puffs) to 3 km (big cores tower up).
#define kCuBase 1500.0f
#define kCuTop 4600.0f
#define kCuNoiseH (1.0f / 7000.0f)    // horizontal scale of the base noise (1/m)
#define kCuNoiseV (1.0f / 9000.0f)    // vertical scale

/// Whether a cumulus column stands at world xz (wind drift included), 0..1 — the volumetric clouds' body low in the
/// layer (2 km, where every cloud has its trunk), so the shell seen from high up shows the very same clouds.
inline float cumulusColumn(float2 xz, float cov, float2 drift, texture3d<float> bt) {
    constexpr sampler s(filter::linear, address::repeat);
    float2 q = xz + drift;
    float4 n = bt.sample(s, float3(q.x * kCuNoiseH, 2000.0 * kCuNoiseV, q.y * kCuNoiseH));
    float lowF = n.g;
    float base = (n.r + 1.0 - lowF) / (2.0 - lowF);
    return cumulusBody(base, cov);
}

inline float3 aerialPerspective(float3 col, float3 rel, float surfAltM, constant FrameUniforms& f) {
    AerialOut a = computeAerial(rel, surfAltM, f);
    return col * a.T + a.L;
}

/// The atmosphere seen edge-on from above it (rays that miss the planet): single scattering through the tangent column
/// (Chapman: sqrt(2 pi R H) of air at the tangent height), sunlight reaching the tangent point through the same air. This
/// gives the layering of ISS limb photos by itself: orange-red at the cloud tops (blue scattered out of the long grazing
/// path), pink-white up to ~50 km, then blue fading into black space. Plus the night-side airglow (~95 km, green).
inline float3 earthLimb(float3 d, float3 up, float3 sunDir, float mu, float Rh, float R) {
    float hm = (mu < 0.0) ? Rh * sqrt(max(1.0 - mu * mu, 0.0)) - R : Rh - R;
    hm = max(hm, 0.0);
    if (hm > 160000.0) return float3(0.0);
    const float3 betaR = float3(5.8e-6, 13.5e-6, 33.1e-6);
    const float betaM = 8.0e-6;
    float3 tR = betaR * (exp(-hm / 8000.0) * 566000.0);
    float tM = betaM * exp(-hm / 1200.0) * 219000.0;
    float3 tau = tR + float3(tM * 1.1);
    float3 cp = normalize(up * Rh + d * max(-Rh * mu, 0.0));
    float muS = dot(cp, sunDir);
    float3 Ts = sunTransmittance(muS, hm, R);
    float nu = dot(d, sunDir);
    float phR = 0.0596831 * (1.0 + nu * nu);
    const float g = 0.74;
    float den = max(1.0 + g * g - 2.0 * g * nu, 1e-3);
    float phM = 0.0795775 * (1.0 - g * g) / (den * sqrt(den));
    float3 L = 80.0 * (tR * phR + float3(tM * phM)) * (float3(1.0) - exp(-tau)) / max(tau, float3(1e-6)) * Ts;
    float ag = exp(-pow((hm - 95000.0) / 6000.0, 2.0));
    L += float3(0.05, 0.55, 0.18) * ag * 0.006 * (1.0 - smoothstep(-0.1, 0.15, muS));
    return L;
}

/// Sky / planet radiance seen along the unit ray d (camera-relative world directions). `starW` scales the stars (the
/// Moon hides them).
inline float3 earthSkyRadianceEx(float3 d, constant FrameUniforms& f, float starW) {
    float3 sunDir = f.sunDir.xyz;
    float3 up = f.earthUp.xyz;
    float h = max(f.earthUp.w, 0.0);
    float R = f.earth.w;
    float altKm = h * 0.001;
    float mu = dot(d, up);
    float Rh = R + h;
    float muH = -sqrt(max(h * (2.0 * R + h), 0.0)) / Rh;       // cosine of the geometric horizon (dips with altitude)
    float3 sunC = float3(1.0, 0.94, 0.86) * 4.6;

    // ---- sky behind / around the planet: single-scatter daylight sky relative to the true horizon ----
    float above = clamp((mu - muH) / max(1.0 - muH, 1e-3), 0.0, 1.0);
    float3 sky = daylightSky(above, dot(d, sunDir), dot(sunDir, up), altKm);
    sky *= exp(-max(altKm - 60.0, 0.0) / 25.0);                   // above the air: black space (the limb is added below)
    if (f.earthMisc.y > 0.01 && starW > 0.001) sky += spaceBackground(d, f.space.x, f.space.z, f.space.w) * (f.earthMisc.y * starW);

    float t = earthHit(d, f);
    if (t < 0.0) {
        return sky + earthLimb(d, up, sunDir, mu, Rh, R) * smoothstep(5.0, 40.0, altKm);
    }

    // ---- planet surface (far impostor; the terrain / ocean meshes cover it wherever they are drawn) ----
    float3 n = normalize(up * Rh + d * t);
    float land = earthLand(n);
    float3 axisN = float3(0.0, 0.4384, -0.8988);
    float lat = abs(dot(n, axisN));
    float ice = smoothstep(0.945, 0.965, lat + 0.02 * (fbm3(n * 9.0, 2) - 0.5));
    float tex = fbm3(n * 40.0 + 1.7, 3);
    float3 ocean = mix(float3(0.010, 0.030, 0.080), float3(0.016, 0.055, 0.120), tex);
    float3 dry = mix(float3(0.22, 0.18, 0.11), float3(0.07, 0.10, 0.045), smoothstep(0.35, 0.65, tex));
    float3 alb = mix(ocean, dry, land);
    alb = mix(alb, float3(0.80, 0.83, 0.86), ice);
    float3 Ts = sunTransmittance(dot(n, sunDir), 0.0, R);
    float ndl = max(dot(n, sunDir), 0.0);
    float3 col = alb * sunC * Ts * ndl / M_PI_F;
    float3 rl = reflect(d, n);
    col += sunC * Ts * pow(max(dot(rl, sunDir), 0.0), 180.0) * 0.35 * (1.0 - land) * (1.0 - ice) * ndl;   // ocean glint
    return aerialPerspective(col, d * t, 0.0, f);
}

inline float3 earthSkyRadiance(float3 d, constant FrameUniforms& f) { return earthSkyRadianceEx(d, f, 1.0); }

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
/// `wxz` = world x, z (low-frequency noise only), `vary` 0..1: away from the camera each swell component swells and
/// fades in its own patches (~9 wavelengths across) and its crests bend (a slow phase warp), so the dozen plane waves
/// never add up to one regular lattice seen from high up — the real sea's endless variety. Near the camera (vary 0)
/// the field is exactly PlanetSurface's, the one the mesh and the buoyancy use.
inline float4 psWaveNormalHeight(float2 xz, constant float4* wv, int count, float footprint, thread float3& extra,
                                 float2 wxz, float vary) {
    float3 nrm = float3(0.0, 1.0, 0.0);
    float hgt = 0.0, fold = 0.0, slopeAll = 0.0, slopeKept = 0.0;
    float th3 = 0.0, th5 = 0.0, th7 = 0.0, th9 = 0.0;
    for (int i = 0; i < min(count, PS_MAX_WAVES); i++) {
        float4 a = wv[2 * i], b = wv[2 * i + 1];
        float kl = 6.2831853 / b.y;
        float th = dot(a.xy, xz) + a.z;
        float gm = 1.0;
        if (vary > 0.0) {
            float fi = float(i);
            float2 pg = wxz * (1.0 / (b.y * 9.0)) + float2(fi * 7.31, fi * 3.17);
            gm = mix(1.0, 0.15 + 1.6 * vnoise2(pg), vary);
            th += vary * 5.0 * (vnoise2(wxz * (1.0 / (b.y * 5.0)) + float2(fi * 1.91, 11.3 - fi * 2.7)) - 0.5);
        }
        if (i == 3) th3 = th;
        if (i == 5) th5 = th;
        if (i == 7) th7 = th;
        if (i == 9) th9 = th;
        float f = smoothstep(2.0, 6.0, b.y / max(footprint, 1e-4));
        float ka = kl * a.w;
        slopeAll += ka;
        if (f <= 0.0) continue;
        slopeKept += ka * f;
        float amp = a.w * f * gm;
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

/// Short wind waves (normals only), entries [first, first + 24) of the swell table (PlanetSurface.detailWaves).
/// Returns the surface slope (dh/dx, dh/dz in world x, z) of the waves this pixel resolves (each fades out below ~2 px
/// per wavelength) and, in z, the slope variance of the ones it cannot — which becomes the water's roughness, so the
/// sea far away is a rough glittering surface (as it really is), never a mirror and never an aliased pattern.
#define PS_DETAIL_WAVES 24
inline float3 psDetailSlope(float2 xz, constant float4* wv, int first, float footprint) {
    float2 sl = float2(0.0);
    float lost = 0.0;
    for (int i = 0; i < PS_DETAIL_WAVES; i++) {
        float4 a = wv[2 * (first + i)], b = wv[2 * (first + i) + 1];
        float kl = 6.2831853 / b.y;
        float ka = kl * a.w;
        float fw = smoothstep(2.0, 6.0, b.y / max(footprint, 1e-4));
        lost += 0.5 * ka * ka * (1.0 - fw * fw);
        if (fw <= 0.0) continue;
        float th = dot(a.xy, xz) + a.z;
        sl += (a.xy / kl) * (ka * fw * cos(th));
    }
    return float3(sl, lost);
}

/// Weather cells (PlanetSurface.stormField, same sines): 0 calm … 1 storm.
inline float psStormField(float3 n) {
    float s = 0.5 + 0.25 * sin(dot(n, float3(3.1, 1.7, -2.3)) * 9.0 + 1.3)
            + 0.15 * sin(dot(n, float3(-1.9, 2.6, 0.8)) * 17.0 + 0.4)
            + 0.1 * sin(dot(n, float3(0.7, -1.1, 2.9)) * 31.0 + 2.2);
    return smoothstep(0.62, 0.84, s);
}

/// Swell height multiplier (PlanetSurface.seaState): sheltered shallows ≈ 0.45, open deep water 0.8, storms to 2.5.
inline float psSeaState(float3 n, float floorH) {
    float depth = max(-floorH, 0.0);
    float open = (0.45 + 0.55 * smoothstep(2.0, 60.0, depth)) * smoothstep(0.1, 4.0, depth);   // flat at the waterline
    return open * (0.8 + 1.7 * psStormField(n));
}

/// Ground cover round the TSR launch complex (pad-frame metres `lp` from the pad's vertical): 0 = bare compacted sand
/// flat (inside / just round the fence, vehicle tracks), 1 = full coastal grass. The terrain paints the soil under the
/// grass from it and the instanced grass grows from it, so the two always agree (no grass on painted sand, no bare
/// painted grass under nothing).
inline float padGroundCover(float2 lp) {
    float2 dq = abs(lp - float2(29.0, -4.0)) - float2(129.0, 58.0);
    float dFence = length(max(dq, 0.0)) + min(max(dq.x, dq.y), 0.0);
    float nA = vnoise2(lp * 0.11), nM = vnoise2(lp * (1.0 / 256.0) + 3.7);
    float flats = 1.0 - smoothstep(40.0, 190.0, dFence + (nA - 0.5) * 70.0 + (nM - 0.5) * 90.0);
    float clump = smoothstep(0.50, 0.64, fbm2(lp * 0.045, 3) + nA * 0.25 - 0.08) * smoothstep(-20.0, 60.0, dFence);
    float patchy = 0.55 + 0.45 * smoothstep(0.25, 0.6, fbm2(lp * 0.021 + 11.0, 2));   // thinner and thicker swards
    return mix(patchy, clump, flats);
}

/// Snow line (m) for the sine of the latitude. Cartoony planet: snow-capped peaks wherever there are mountains —
/// ~2.1 km in the tropics, ~1.6 km at the pad (26° N), ~1 km at 45°, at sea level by ~72°.
inline float snowLine(float sinLat) {
    float lat = asin(clamp(abs(sinLat), 0.0, 1.0)) * (180.0 / M_PI_F);
    float x = clamp(lat / 72.0, 0.0, 1.0);
    return 2100.0 * (1.0 - x * sqrt(x));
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

/// How snowy the ground is under a plant or rock at world xz with terrain height h (0 bare … 1 deep snow): the same
/// snow line and polar caps the terrain paints (Terrain.metal), without its fine noise, so nothing green grows on the
/// snowfields and the rocks up there wear snow caps.
inline float natureSnow(float2 xz, float h, constant NatureGround& p) {
    if (p.grid.w < 1.5) return 0.0;
    float2 d = xz - p.earth.xy;
    float3 n = normalize(float3(d.x, p.earth.w, d.y));
    float sinLat = dot(n, float3(0.0, 0.43837, -0.89879));               // pad at 26.0° N (OrbitFrames.padLatitude)
    float sl = snowLine(sinLat);
    float alt = smoothstep(sl - 260.0, sl + 160.0, h);
    float polar = smoothstep(0.92, 0.955, abs(sinLat));
    return clamp(max(alt, polar), 0.0, 1.0);
}

/// GPU culling of the instanced nature (grass tufts, near trees): a sphere (camera-relative centre c, radius rad)
/// lying wholly outside the left, right, bottom or top side of the view frustum (viewProj m, applied to
/// camera-relative points as the vertex shaders do). Near / far are not tested. Every vertex of an instance inside
/// such a sphere would be clipped away, so skipping it changes nothing on screen.
inline bool sphereOffScreen(float4x4 m, float3 c, float rad) {
    float4 r0 = float4(m[0][0], m[1][0], m[2][0], m[3][0]);
    float4 r1 = float4(m[0][1], m[1][1], m[2][1], m[3][1]);
    float4 r3 = float4(m[0][3], m[1][3], m[2][3], m[3][3]);
    float4 pl[4] = { r3 + r0, r3 - r0, r3 + r1, r3 - r1 };
    for (int i = 0; i < 4; i++) {
        float len = length(pl[i].xyz);
        if (len > 1e-8 && dot(pl[i].xyz, c) + pl[i].w < -rad * len) return true;
    }
    return false;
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
