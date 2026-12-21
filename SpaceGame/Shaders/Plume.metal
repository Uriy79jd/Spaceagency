#include "ShaderCommon.h"

// Exhaust plume, REMADE Dec 2026 to follow the physics (Tools/PlumePreview/plume2.py renders the same maths):
//   Shock cells (ShockTrain.swift): over-expanded lip shock / Mach disk, Lewis–Carlson Mach disk when under-expanded,
//   Tam cell spacing, Lau supersonic-core length; diamonds glow where the shocks re-heat the gas.
//   Colour by propellant: methalox translucent blue-violet core with pink-white diamonds and salmon afterburning,
//   kerolox opaque soot glow (blackbody) and smoke, hydrolox nearly clear with warm-white Mach disks.
//   mode 0  free jet (HALF res, upsampled + temporally resolved): bell interior, near-field glow, soot, afterburning
//           flame in the shear layer, smoke; thin air / vacuum: a Simons-type fan. Clipped against the stand's
//           signed-distance field and flattening into a stagnation zone at the hit point.
//   mode 1  ground interaction: stagnation disk + radial wall jet that hugs every surface.
//   plumeCoreFragment (FULL res, additive): Mach disks (analytic plates), diamonds, shock sheets.
// Turbulence comes from the precomputed 3D Perlin-Worley noise textures.

struct PlumeVOut {
    float4 position [[position]];
    float3 worldPos;
    uint inst [[flat]];          // which plume of the instanced draw (TSR: one per burning engine)
};

constant float3 cubeVerts[8] = {
    float3(0,0,0), float3(1,0,0), float3(0,1,0), float3(1,1,0),
    float3(0,0,1), float3(1,0,1), float3(0,1,1), float3(1,1,1)
};
constant ushort cubeIdx[36] = {
    0,2,1, 1,2,3,  4,5,6, 5,7,6,  0,1,4, 1,5,4,  2,6,3, 3,6,7,  0,4,2, 2,4,6,  1,3,5, 3,7,5
};

// buffer(2) is an ARRAY of PlumeUniforms, one per instance (each instance = one engine's proxy box).
vertex PlumeVOut plumeVertex(uint vid [[vertex_id]],
                             uint iid [[instance_id]],
                             constant FrameUniforms& f [[buffer(1)]],
                             constant PlumeUniforms* us [[buffer(2)]]) {
    constant PlumeUniforms& u = us[iid];
    float3 c = cubeVerts[cubeIdx[vid]];
    float3 p = mix(u.boundsMin.xyz, u.boundsMax.xyz, c);
    PlumeVOut o;
    o.position = f.viewProj * float4(p, 1.0);
    o.worldPos = p;
    o.inst = iid;
    return o;
}

struct PlumeOut {
    float4 color [[color(0)]];
    float4 distort [[color(1)]];
};

inline bool rayBox(float3 ro, float3 rd, float3 bmin, float3 bmax, thread float& t0, thread float& t1) {
    float3 inv = 1.0 / rd;
    float3 a = (bmin - ro) * inv;
    float3 b = (bmax - ro) * inv;
    float3 lo = min(a, b), hi = max(a, b);
    t0 = max(max(lo.x, lo.y), lo.z);
    t1 = min(min(hi.x, hi.y), hi.z);
    return t1 > max(t0, 0.0);
}

// Distance from the camera to the opaque scene behind this half-res pixel.
inline float sceneDistanceHalf(depth2d<float> depth, float4 fragPos, constant FrameUniforms& f) {
    uint2 px = uint2(fragPos.xy * 2.0);
    px = min(px, uint2(depth.get_width() - 1, depth.get_height() - 1));
    float dz = depth.read(px);
    if (dz <= 0.0) return 1e9;            // reversed-Z: 0 = nothing drawn
    float2 uv = (float2(px) + 0.5) * f.screen.zw;
    float4 w = f.invViewProj * float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, dz, 1.0);
    return length(w.xyz / w.w);
}

// Interior radius of the bell as a function of distance below the throat (0 … Lb to the exit plane).
// Raptor (test stand): Lb 1.54, throat 0.125, exit 0.651; per instance from PlumeUniforms.bell.
inline float bellInteriorRadius(float d, float Lb, float rt, float re) {
    float t = clamp(d / Lb, 0.0, 1.0);
    return rt + (re - rt) * (1.0 - pow(1.0 - t, 2.2));
}

inline float surfaceDistance(float3 pw, bool outdoor, constant SiteShapes& site) {
    return outdoor ? siteSDF(pw, site) : pw.y;
}

// ---- plume remake (Dec 2026): helpers shared by the jet layer and the shock layer, mirrored in plume2.py ----

/// Inviscid jet edge at distance z below the exit: starts at the (possibly separated) exit radius Re0 and swings
/// around the fully expanded radius Rj with the shock cells, the swing dying out downstream. Under-expanded jets
/// balloon past Rj in the first cell (barrel), over-expanded ones neck in.
inline float jetBoundary(float z, float Re0, float Rj, float s) {
    bool under = Rj > Re0;
    float osc = cos(6.2831853 * z / s) * exp(-z / ((under ? 0.9 : 2.5) * s));
    return under ? Re0 + (Rj - Re0) * (1.0 - osc) * 0.75 : Rj + (Re0 - Rj) * osc;
}

/// Exit plane → diamond k (0 = first): x1 + Σ s(1 − 0.06 i). ShockTrain.cellStart.
inline float cellStart(float k, float x1, float s) {
    return x1 + s * (k - 0.03 * k * (k - 1.0));
}

/// Flame colour of glowing soot / hot gas at T kelvin (1000–3500 K), linear, red channel = 1.
inline float3 flameBlackbody(float T) {
    float t = T * 0.001;
    float g = clamp(-0.25 + 0.50 * t - 0.055 * t * t, 0.0, 1.0);
    float b = clamp(-0.52 + 0.38 * t - 0.022 * t * t, 0.0, 1.0);
    return float3(1.0, g * g, b * b);
}

fragment PlumeOut plumeFragment(PlumeVOut in [[stage_in]],
                                constant FrameUniforms& f [[buffer(1)]],
                                constant PlumeUniforms* us [[buffer(2)]],
                                constant SiteShapes& site [[buffer(3)]],
                                depth2d<float> depth [[texture(0)]],
                                texture3d<float> noiseTex [[texture(1)]],
                                texture3d<float> detailTex [[texture(2)]]) {
    constant PlumeUniforms& u = us[in.inst];
    PlumeOut o;
    o.color = float4(0.0);
    o.distort = float4(0.0);
    float3 rd = normalize(in.worldPos);
    float t0, t1;
    if (!rayBox(float3(0.0), rd, u.boundsMin.xyz, u.boundsMax.xyz, t0, t1)) return o;
    t0 = max(t0, 0.0);
    t1 = min(t1, sceneDistanceHalf(depth, in.position, f));
    if (t1 <= t0) return o;

    bool outdoor = f.scene.x > 0.5;
    float3 camW = f.cameraWorld.xyz;
    float time = u.anim.x;
    float bright = u.look.y;
    float Re = u.exitPos.w;
    float Rj = u.shape.x;
    float s = max(u.shape.y, 0.3);
    float vac = u.look.x;
    float after = u.look.z;
    float L = max(u.axis.w, 1.0);
    float zImp = u.axisFar.w;
    float3 axis = u.axis.xyz;
    float3 bend = u.axisFar.xyz - axis;
    float gf = u.ground.w;
    float flash = u.anim.y;
    float rich = u.ground3.w;
    float copper = clamp(u.look.w, 0.0, 1.0);    // engine-rich copper erosion: green emission
    // propellant look (EngineLook.propellant, one shared path for every engine): methalox = 0,0,0 = unchanged.
    // kerolox: bright orange-yellow, sooty, darker fringe, more opaque. hydrolox: nearly transparent pale blue-white.
    float kero = clamp(u.prop.x, 0.0, 1.0);
    float hydro = clamp(u.prop.y, 0.0, 1.0);
    float soot = clamp(u.prop.z, 0.0, 1.0);
    float cold = u.prop.w < 0.0 ? -u.prop.w : 0.0;   // cold-gas RCS jet (GameEngine.tsrRCSJets), 0 = engine
    float air = 1.0 - vac;
    float A = clamp(u.bell.z, 0.0, 1.0);          // under-expansion 0 (dense air) … 1 (wide fan, Pe/Pa ≳ 200)
    float Aeff = max(A, vac);
    // shock train (ShockTrain.swift via Renderer.plumeUniforms), visual metres
    float x1 = u.shock.x;                         // exit → first crossing / Mach disk
    float Lcore = max(u.shock.z, 4.0 * Re);       // supersonic core length (the diamonds end here)
    float sep = clamp(u.shock.w, 0.0, 1.0);       // flow separated inside the bell (start-up): narrower jet
    float Re0 = Re * (1.0 - 0.45 * min(sep * 2.0, 1.0));
    float fanK = 2.0 / max((u.shape.w > 1.0 ? u.shape.w : 1.2) - 1.0, 0.1);   // Simons fan exponent 2/(γ−1)
    // visible cut-off: the column's length at sea level, ~60 exit radii of fan in thin air / vacuum
    // (Renderer.plumeUniforms sizes the proxy box with the same numbers)
    float Lc = mix(L, min(L, 60.0 * Re), Aeff);
    // distance LOD: a far plume covers few pixels, so it gets fewer steps
    float camDist = length(u.exitPos.xyz);
    int steps = max(int(u.anim.z * clamp(140.0 / max(camDist, 1.0), 0.45, 1.0)), 8);
    float jitter = marchJitter(in.position.xy, f.scene.y);

    float3 accum = float3(0.0);
    float T = 1.0;
    float haze = 0.0;

    if (u.anim.w < 0.5) {
        // ---- tighten the march to the jet's bounding cylinder around the axis (big early-out) ----
        float Rmax = u.boundsMin.w;
        float3 oc = -u.exitPos.xyz;
        float3 dperp = oc - axis * dot(oc, axis);
        float3 rperp = rd - axis * dot(rd, axis);
        float qa = dot(rperp, rperp);
        if (qa > 1e-5) {
            float qb = 2.0 * dot(dperp, rperp);
            float qc = dot(dperp, dperp) - Rmax * Rmax;
            float disc = qb * qb - 4.0 * qa * qc;
            if (disc <= 0.0) return o;
            float sq = sqrt(disc);
            t0 = max(t0, (-qb - sq) / (2.0 * qa));
            t1 = min(t1, (-qb + sq) / (2.0 * qa));
            if (t1 <= t0) return o;
        }
        float dt = (t1 - t0) / float(steps);
        float Lb = u.bell.x > 0.05 ? u.bell.x : 1.54;
        float rThroat = u.bell.x > 0.05 ? u.bell.y : 0.125;
        float zThroat = -Lb;
        // basis perpendicular to the nozzle axis (flow-aligned noise coordinates)
        float3 b1 = normalize(abs(axis.y) < 0.9 ? cross(axis, float3(0.0, 1.0, 0.0)) : cross(axis, float3(1.0, 0.0, 0.0)));
        float3 b2 = cross(axis, b1);
        for (int i = 0; i < steps; i++) {
            if (T < 0.03) break;
            float t = t0 + (float(i) + jitter) * dt;
            float3 p = rd * t;
            float3 q = p - u.exitPos.xyz;
            float z0 = dot(q, axis);
            if (z0 < zThroat) continue;
            float3 qc = q - bend * (max(z0, 0.0) * max(z0, 0.0) / (2.0 * L));   // far-field lag
            float z = dot(qc, axis);
            if (z > min(Lc, zImp + 0.6)) continue;
            float r = length(qc - axis * z);
            // never inside or through solid geometry; fades in the last ~0.6 m above any surface
            // (no ground clip once the vehicle is far above / beyond the flat site on the round Earth: earthMisc.z)
            float surf = f.earthMisc.z > 0.5 ? 1e6 : surfaceDistance(p + camW, outdoor, site);
            if (surf <= 0.0) continue;
            float clipK = smoothstep(0.0, 0.6, surf);

            float3 e = float3(0.0);
            float sigma = 0.0;
            if (flash > 0.01) {
                float fl = exp(-(z * z * 1.2 + r * r * 5.0)) * step(r, Re * 1.2);
                e += float3(1.0, 0.86, 0.78) * fl * flash * 220.0;
                // ignition / hard start (RaptorSim: flash during the ramp's pressure spike): the fireball out of the
                // bell grows with the square of the flash, so the hard start's spike is the big one
                float fbz = (z - 1.2 * Re) / (2.0 * Re), fbr = r / (1.6 * Re);
                e += flameBlackbody(2100.0) * exp(-(fbz * fbz + fbr * fbr)) * flash * flash * 30.0;
            }
            if (cold > 0.0) {
                // ---- cold-gas RCS jet: short directional cone that widens fast; white at the nozzle fading to clear
                //      (condensation in air), a wide faint blue-grey fan in vacuum. Not a flame: no bell glow, no core.
                if (z >= 0.0) {
                    float tanC = mix(0.22, 1.1, vac);              // vacuum: the gas fans out wide (Camren 12-11)
                    float Rc = Re + z * tanC;
                    float xc = r / Rc;
                    if (xc < 1.3) {
                        float fadeC = exp(-z / (0.35 * L)) * (1.0 - smoothstep(0.7 * L, L, z));
                        float bodyC = exp(-2.2 * xc * xc);
                        float areaC = clamp(Re * 3.0 / Rc, 0.02, 1.0);
                        float dC = bodyC * fadeC * cold * mix(1.0, 0.18, vac);
                        float3 cC = mix(float3(0.95, 0.96, 1.0), float3(0.62, 0.72, 0.95), vac);
                        e += cC * dC * (1.2 + 2.5 * areaC) * mix(1.0, 0.5, vac);
                        sigma += dC * 2.5 * air * areaC;          // condensation: a little opacity in air
                    }
                }
            } else if (z < 0.0) {
                // ---- inside the bell: flame from the throat filling the nozzle, white-hot ----
                float Rb = bellInteriorRadius(z - zThroat, Lb, rThroat, Re * 0.979);
                float x = r / Rb;
                // HOLLOW bell: only a thin, mostly transparent core here so the white-hot liner (drawn as
                // geometry, two-sided) reads through. Dense near the throat, faint mid-bell, thin again at the exit.
                if (x < 0.6) {
                    float core = smoothstep(0.6, 0.05, x);
                    float nearThroat = 1.0 - smoothstep(zThroat, zThroat + 0.357 * Lb, z);
                    float nearExit = smoothstep(-0.35, 0.0, z);
                    float3 cIn = mix(float3(0.80, 0.88, 1.0), float3(1.0, 0.72, 0.45), rich);   // blue-white, not cream
                    cIn = mix(cIn, float3(1.0, 0.80, 0.50), kero);                               // kerolox: yellow-white
                    cIn = mix(cIn, float3(0.82, 0.90, 1.0), hydro);
                    e += cIn * core * (1.5 + 30.0 * nearThroat + 8.0 * nearExit) * bright * (1.0 - 0.5 * hydro);
                }
            } else {
                // ---- free jet (REMADE Dec 2026; Tools/PlumePreview/plume2.py body() is the same maths) ----
                // Physics-shaped, emissive and mostly translucent. The shock cells (where they sit, how big the Mach
                // disk is) come from ShockTrain via u.shock; the diamonds themselves are drawn crisp at full
                // resolution by plumeCoreFragment. This half-res layer is everything around them:
                //   1 near-field band emission of the supersonic core (methalox blue-violet, hydrolox faint blue),
                //     brighter just behind each shock where the gas is re-heated, plus the white-hot root at the exit
                //   2 soot glow (kerolox, fuel-rich): blackbody 2500 K at the exit cooling to ~1600 K, opaque
                //   3 afterburning: the fuel-rich exhaust burns with the air in the shear layer, then (past the
                //     supersonic core) across the whole jet: turbulent tongues with clear gaps, blackbody 1350-2350 K
                //   4 smoke (kerolox, fuel-rich) downstream
                //   5 thin air / vacuum: a Simons-type fan, density ∝ (Re/d)² cos(θ)^(2/(γ−1)), faint, lit by the Sun
                float zp = z;
                float Rb = jetBoundary(zp, Re0, Rj, s);
                // shear layer: closes onto the axis at the end of the supersonic core, then spreads faster
                float delta = 2.0 * Rj * min(zp, Lcore) / Lcore + 0.14 * max(zp - Lcore, 0.0) + 0.05 * max(kero, rich) * zp;
                float nearG = smoothstep(zImp - 2.6 * Rj, zImp, zp) * gf;           // flattens into the plate shock
                float Redge = max(Rb + 0.5 * delta, 0.05) * (1.0 + 1.8 * nearG * nearG);
                float Rin = max(Rb - 0.5 * delta, 0.0);
                float zs = zp + 0.6 * Re;
                float dd = sqrt(zs * zs + r * r);
                float fanDens = (Re * Re) / max(dd * dd, Re * Re) * pow(max(zs / max(dd, 1e-3), 0.0), fanK);
                float fan = fanDens * Aeff * (1.0 - smoothstep(0.75 * Lc, Lc, zp));
                if (r < Redge * 1.5 || fan > 1e-4) {
                    float Rn = max(Redge, 0.4);
                    float2 qp = float2(dot(qc, b1), dot(qc, b2));
                    float3 tp = float3(qp.x / (1.1 * Rn), z / (5.0 * Rn) - time * 2.4, qp.y / (1.1 * Rn));
                    float w = noiseDetail(detailTex, tp * float3(2.6, 1.0, 2.6) + float3(0.0, time * 0.9, 0.0)) - 0.5;
                    float2 nb = noiseBase(noiseTex, tp + float3(w * 0.3, 0.0, w * 0.3));
                    float turb = clamp((nb.r - 0.30) * 1.9, 0.0, 1.0);             // 0 gaps … 1 dense eddy
                    float x = r / Redge + (turb - 0.5) * 0.22 * smoothstep(0.0, 2.0 * s, zp) + w * 0.12;
                    float xin = Rin / Redge;
                    float inCore = 1.0 - smoothstep(xin - 0.06, xin + 0.06, x);    // inviscid supersonic core
                    float layer = smoothstep(xin - 0.10, xin + 0.12, x) * (1.0 - smoothstep(0.82, 1.02, x));
                    float fadeCol = 1.0 - smoothstep(0.7 * L, L, zp);
                    // cell temperature: hot just behind each crossing / Mach disk, cool where the flow re-expands
                    float hot = zp > x1 ? exp(-fract((zp - x1) / s) / 0.35) : smoothstep(0.0, max(x1, 0.1), zp) * 0.3;

                    // 1. near-field band emission + the white-hot root
                    float nearK = exp(-zp / (0.55 * Lcore));
                    float3 cBand = mix(float3(0.30, 0.34, 1.0), float3(0.78, 0.55, 1.0), hot * 0.6);
                    cBand = mix(cBand, float3(0.40, 0.55, 1.0), hydro);
                    cBand = mix(cBand, float3(0.25, 1.0, 0.40), min(copper * 1.4, 1.0));
                    cBand = mix(cBand, float3(0.62, 0.62, 0.95), A * 0.6);          // thinner, cooler gas higher up
                    float gasK = (1.0 - 0.88 * hydro) * (1.0 - 0.9 * kero);
                    float gas = inCore * nearK * (0.45 + 0.55 * hot) * (1.0 - Aeff) * (1.0 - 0.5 * A);
                    e += cBand * gas * 11.0 * gasK * bright * air;
                    float root = exp(-zp / (1.8 * Re)) * (1.0 - smoothstep(0.2, 1.0, r / max(Rb, 0.05)));
                    float3 cRoot = mix(float3(0.80, 0.78, 1.0), float3(1.0, 0.85, 0.55), kero);
                    cRoot = mix(cRoot, float3(1.0, 0.62, 0.32), rich);
                    cRoot = mix(cRoot, float3(0.55, 1.0, 0.55), min(copper * 1.3, 1.0));
                    cRoot = mix(cRoot, float3(0.70, 0.80, 1.0), hydro);
                    e += cRoot * root * 10.0 * bright * (1.0 - 0.7 * hydro) * (1.0 - 0.5 * vac);

                    // 2. soot glow (kerolox, fuel-rich)
                    if (soot > 0.01) {
                        float sootT = 2500.0 - 900.0 * smoothstep(0.0, 1.3 * Lcore, zp) + (zp < Lcore ? 250.0 * hot : 0.0);
                        float sootBody = (1.0 - smoothstep(0.55, 1.05, x)) * fadeCol * (0.55 + 0.45 * turb);
                        float sootE = sootBody * soot * exp(-zp / (1.1 * Lcore)) * air * (1.0 - Aeff);
                        e += flameBlackbody(sootT) * sootE * (30.0 + 110.0 * exp(-zp / (0.3 * Lcore))) * bright;
                        sigma += sootE * 1.6;
                    }

                    // 3. afterburning flame (shear layer, then the whole jet past the supersonic core)
                    float early = max(kero, rich);
                    float onAB = smoothstep(mix(1.2, 0.2, early) * s, mix(3.5, 1.5, early) * s, zp) * after * air * (1.0 - A);
                    float whole = smoothstep(0.7 * Lcore, 1.2 * Lcore, zp) * (1.0 - smoothstep(0.6, 1.02, x));
                    float abW = max(layer, whole) * fadeCol * exp(-max(zp - Lcore, 0.0) / (0.7 * Lcore));
                    float abGain = (0.30 + 0.75 * kero + 0.8 * rich) * (1.0 - 0.96 * hydro);
                    if (onAB * abW * abGain > 0.002 && cold <= 0.0) {
                        float3 fp = float3(qp.x / (1.6 * Rn), z / (3.0 * Rn) - time * 3.2, qp.y / (1.6 * Rn));
                        float fb2 = noiseBase(noiseTex, fp + float3(0.0, 0.0, time * 0.37)).r;
                        float fd = noiseDetail(detailTex, fp * float3(2.7, 2.2, 2.7) + float3(0.0, -time * 2.1, 0.0));
                        float flame = clamp((fb2 * 0.7 + fd * 0.4 - 0.58) * 4.0, 0.0, 1.0) * (0.4 + 1.2 * smoothstep(0.3, 0.7, nb.g));
                        float heat = clamp(flame * 0.9 - 0.35 * smoothstep(0.8 * Lcore, 2.2 * Lcore, zp) + 0.2 * kero, 0.0, 1.0);
                        float3 cFl = flameBlackbody(1350.0 + 1000.0 * heat);
                        // methalox: little soot, the burning CO / H2 reads salmon-pink; hydrolox: almost invisible
                        cFl = mix(cFl, cFl * float3(1.0, 0.78, 0.86), (1.0 - kero) * (1.0 - hydro) * 0.6);
                        cFl = mix(cFl, float3(0.30, 1.0, 0.35), min(copper * 1.2, 1.0));
                        float abD = flame * flame * onAB * abW * abGain;
                        e += cFl * abD * 26.0 * bright;
                        sigma += abD * (0.02 + 0.6 * soot);
                    }
                    // 4. smoke past the flame: grey-brown absorber, a little daylight on it
                    float smoke = soot * air * (1.0 - A) * smoothstep(0.6 * Lcore, 2.0 * Lcore, zp) * (1.0 - smoothstep(0.7, 1.1, x)) * fadeCol * turb;
                    sigma += smoke * 0.5;
                    e += float3(0.32, 0.30, 0.28) * smoke * 0.25;

                    // 5. thin air / vacuum fan: faint glow of the expanding gas, strongest at the nozzle; condensate
                    //    and soot in it scatter sunlight (the twilight "jellyfish")
                    float3 cFan = mix(float3(0.45, 0.50, 1.0), float3(1.0, 0.55, 0.28), kero);
                    cFan = mix(cFan, float3(0.55, 0.65, 1.0), hydro);
                    e += cFan * fan * 110.0 * bright * (1.0 - 0.8 * hydro);
                    e += float3(1.0, 0.98, 0.95) * fan * 0.35 * (1.0 + 2.0 * kero);

                    // stagnation zone right above the hit point
                    e += float3(1.0, 0.82, 0.62) * nearG * (1.0 - smoothstep(0.6, 1.0, x)) * 5.0 * bright;
                    sigma += (gas * 0.03 + layer * 0.02 * air);
                    haze += (inCore * 0.6 + layer) * fadeCol * air * (1.0 - Aeff) * dt * clipK;   // no shimmer without air
                }
            }
            e *= clipK;
            sigma *= clipK;
            accum += T * e * dt;
            T *= exp(-sigma * dt);
        }
    } else {
        // ================= ground interaction: stagnation + radial wall jet hugging every surface =================
        float Rw = max(u.ground2.x, 1.0);
        float uVis = u.ground2.y;
        float ringAge = u.ground2.z;
        float tiltS = u.ground2.w;
        float2 hAxis = u.ground3.xy;
        float rj = max(Rj, Re) * 1.15;
        float3 impW = u.ground.xyz + camW;
        float dt = (t1 - t0) / float(steps);
        for (int i = 0; i < steps; i++) {
            if (T < 0.03) break;
            float t = t0 + (float(i) + jitter) * dt;
            float3 p = rd * t;
            float3 pw = p + camW;
            float hgt = surfaceDistance(pw, outdoor, site);          // distance to the nearest surface
            if (hgt <= 0.0) continue;
            float2 rel = pw.xz - impW.xz;
            float r = length(rel);
            float2 er = r > 1e-3 ? rel / r : float2(1.0, 0.0);
            float asym = max(1.0 + 2.5 * tiltS * dot(er, hAxis), 0.25);
            float rEff = r / sqrt(asym);
            float yAbove = max(pw.y - impW.y, 0.0);

            float scale = 1.0 / (1.6 + 0.12 * r);
            float3 nq = float3((rel.x - er.x * time * uVis * 0.5) * scale, yAbove * 1.4 * scale - time * 0.2,
                               (rel.y - er.y * time * uVis * 0.5) * scale);
            float turb = 0.5;
            if (r < Rw * 1.2 && yAbove < 0.45 * Rw + 1.5) {
                float2 nb = noiseBase(noiseTex, nq);
                turb = clamp((nb.r - 0.3) * 1.5, 0.0, 1.0);
            }

            float stag = exp(-pow(r / (rj * 1.15), 4.0)) * exp(-yAbove / 0.45);
            float delta = 0.3 + 0.11 * rEff;
            delta *= 1.0 + 1.4 * smoothstep(0.45 * Rw, Rw, rEff);                 // thickens / rolls up at its edge
            float on = smoothstep(0.4 * rj, 1.2 * rj, r);
            float decay = pow(rj / max(rEff, rj), 1.1);
            float reach = 1.0 - smoothstep(0.55 * Rw, Rw, rEff + (turb - 0.5) * Rw * 0.3);
            float wall = on * decay * reach * exp(-hgt / delta) * smoothstep(0.0, 0.05, hgt) * (0.3 + 1.4 * turb * turb);
            // rolling vortex ring lifting into billows at the outer edge
            float ringR = 0.78 * Rw;
            float ringH = 0.10 * Rw + 0.6;
            float dr = (rEff - ringR) / (0.20 * Rw);
            float dh = (yAbove - ringH) / (0.12 * Rw + 0.5);
            float edge = exp(-dr * dr - dh * dh) * smoothstep(0.35, 0.75, turb);

            float cool = clamp(r / (0.6 * Rw), 0.0, 1.0);
            // hot white-yellow stagnation, the wall jet cooling through orange (blackbody, like the jet's flame)
            float3 cStag = mix(float3(1.0, 0.86, 0.66), float3(1.0, 0.6, 0.3), rich);
            float3 cHot = mix(flameBlackbody(2200.0), flameBlackbody(1500.0), cool);
            // propellant (EngineLook): kerolox orange, hydrolox pale (0 = methalox, unchanged)
            float gk = clamp(u.prop.x, 0.0, 1.0), gh = clamp(u.prop.y, 0.0, 1.0);
            cStag = mix(mix(cStag, float3(1.0, 0.80, 0.45), gk), float3(0.85, 0.90, 1.0), gh);
            cHot = mix(mix(cHot, float3(1.0, 0.55, 0.22), gk), float3(0.80, 0.86, 1.0), gh);
            // afterburning: fuel-rich gas re-ignites in the entrained air -> rolling orange billows
            float fire = wall * smoothstep(0.45, 0.85, turb) * smoothstep(0.15, 0.6, cool) * after;
            float3 e = cStag * stag * 45.0 + cHot * wall * 9.0 * (0.6 + 0.4 * after) * (1.0 - 0.5 * cool)
                     + float3(1.0, 0.48, 0.20) * fire * 5.0
                     + float3(0.95, 0.55, 0.35) * edge * (1.6 + 2.0 * after);
            if (ringAge < 0.5) {
                float rr = rj + 55.0 * pow(ringAge, 0.7);
                float ring = exp(-pow((r - rr) / (0.6 + rr * 0.08), 2.0)) * exp(-hgt / 0.8) * (1.0 - ringAge / 0.5);
                e += float3(1.0, 0.80, 0.62) * ring * 10.0;
            }
            float sigma = (wall * 0.15 + edge * 0.25 + stag * 0.05) * gf;   // glowing gas, mostly transparent
            accum += T * e * bright * gf * dt;
            T *= exp(-sigma * dt);
            haze += (wall * 2.0 + stag * 2.0 + edge) * gf * dt;
        }
    }
    o.color = float4(accum, 1.0 - T);
    o.distort = float4(min(haze * 0.12, 0.8), 0.0, 0.0, 0.0);
    return o;
}

// ================= full-resolution shock layer: Mach diamonds, Mach disks, shock sheets (additive) =================
// REMADE Dec 2026 (Tools/PlumePreview/plume2.py shock_layer_volume / the Mach-disk plates is the same maths).
// Drawn straight into the full-res HDR target after the half-res layer is composited, with (one, one) blending:
// pure emission, crisp (no half-res march, upsample or temporal resolve), and bloom picks it up.
// What glows is the gas the shocks re-heat:
//   * the Mach disk (strongly over-expanded RS-25 class at sea level, under-expanded at altitude, or the flow
//     separated in the bell at start-up): a flat normal shock, the gas behind it back near chamber temperature. Drawn
//     as an analytic plate (exact ray/plane hit; the path through it is thickness / |cos|, capped at the chord), so
//     it stays a razor-sharp bright lens from any angle.
//   * behind every crossing / disk a "diamond": widening at the reflected-shock angle, then closing where the
//     expansion fans meet on the axis; crisp front, soft tail, white-hot centre, coloured rim.
//   * the incident shock sheets: faint cones from the jet edge into each crossing (the "X" pattern).
//   uniforms: the jet's PlumeUniforms, with boundsMin/Max = the shock layer's AABB, boundsMin.w = cylinder radius,
//   boundsMax.w = length (m below the exit plane: the formed cells only), anim.z = steps.

inline float sceneDistanceFull(depth2d<float> depth, float4 fragPos, constant FrameUniforms& f) {
    uint2 px = min(uint2(fragPos.xy), uint2(depth.get_width() - 1, depth.get_height() - 1));
    float dz = depth.read(px);
    if (dz <= 0.0) return 1e9;            // reversed-Z: 0 = nothing drawn
    float2 uv = (float2(px) + 0.5) * f.screen.zw;
    float4 w = f.invViewProj * float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, dz, 1.0);
    return length(w.xyz / w.w);
}

struct ShockLook {
    float Re0, Rj, x1, s, rM, sep, time;
    float3 cHot, cRim;
};

inline ShockLook shockLook(constant PlumeUniforms& u) {
    ShockLook k;
    float Re = u.exitPos.w;
    k.sep = clamp(u.shock.w, 0.0, 1.0);
    k.Re0 = Re * (1.0 - 0.45 * min(k.sep * 2.0, 1.0));
    k.Rj = u.shape.x;
    k.s = max(u.shape.y, 0.3);
    k.x1 = u.shock.x;
    k.rM = u.shock.y;
    k.time = u.anim.x;
    float kero = clamp(u.prop.x, 0.0, 1.0), hydro = clamp(u.prop.y, 0.0, 1.0);
    float rich = u.ground3.w, copper = clamp(u.look.w, 0.0, 1.0);
    // behind the Mach disk the gas is near chamber temperature again: white, tinted by what burns. Methalox
    // pink-white with a violet rim, hydrolox warm white with an orange rim (RS-25), kerolox yellow-white.
    float3 cHot = mix(float3(1.0, 0.90, 0.92), float3(1.0, 0.86, 0.62), hydro);
    cHot = mix(cHot, float3(1.0, 0.88, 0.55), kero);
    float3 cRim = mix(float3(0.55, 0.45, 1.0), float3(1.0, 0.55, 0.25), hydro);
    cRim = mix(cRim, float3(1.0, 0.60, 0.20), kero);
    cHot = mix(cHot, float3(1.0, 0.70, 0.40), rich);
    cRim = mix(cRim, float3(1.0, 0.45, 0.15), rich);
    cHot = mix(cHot, float3(0.60, 1.0, 0.62), min(copper * 1.1, 1.0));
    cRim = mix(cRim, float3(0.25, 1.0, 0.40), min(copper * 1.3, 1.0));
    k.cHot = cHot;
    k.cRim = cRim;
    return k;
}

/// Emission of diamond k (and its incident shock sheet) at (z, r).
inline float3 diamondEmission(float k, float z, float r, thread const ShockLook& L) {
    float sk = L.s * (1.0 - 0.06 * k);
    float decay = pow(0.80f, k);
    float zk = cellStart(k, L.x1, L.s) + (vnoise2(float2(L.time * (6.0 + 1.5 * k), k * 3.7)) - 0.5) * (0.04 + 0.02 * k) * sk;
    float rDisk = L.rM * pow(0.85f, k);
    float rCore = max(jetBoundary(zk, L.Re0, L.Rj, L.s), L.Re0 * 0.5);
    float wMax = max(rDisk * 1.08, 0.42 * rCore) + 0.05 * rCore;
    float ell = min(0.55 * sk, 3.2 * rCore);
    float u = z - zk;
    float3 e = float3(0.0);
    if (u > -0.012 * sk - 0.03 && u < ell) {
        // rhombus: widens from the front (disk or point) to wMax at 0.3 ell, closes to a point at ell
        float um = 0.30 * ell;
        float wid = u < um ? rDisk + (wMax - rDisk) * pow(clamp(u / um, 0.0, 1.0), 0.75)
                           : wMax * pow(clamp((ell - u) / (ell - um), 0.0, 1.0), 1.1);
        float front = smoothstep(-0.012 * sk - 0.02, 0.0, u);              // crisp shock front
        float edgeW = 0.04 * rCore + 0.10 * wid;
        float inside = smoothstep(wid + 0.5 * edgeW, wid - edgeW, r) * front;
        float glow = exp(-max(u, 0.0) / (0.42 * ell)) * (0.55 + 0.45 * smoothstep(wid, 0.0, r));
        float tint = smoothstep(0.2, 1.0, r / max(wMax, 1e-3));
        e += mix(L.cHot, L.cRim, tint) * inside * glow * decay * 240.0;
    }
    // the incident shock sheet: a thin cone from the jet edge into the crossing
    float tanB = max((L.Re0 - L.rM) / max(L.x1, 1e-3), 0.05);
    float upLen = max(rCore - rDisk, 0.05) / tanB;
    float up = -u;
    if (up > 0.0 && up < upLen) {
        float rs = rDisk + up * (rCore - rDisk) / upLen;
        float th = 0.035 * rCore + 0.02;
        float d = (r - rs) / th;
        e += L.cRim * exp(-d * d) * (1.0 - up / upLen) * decay * 22.0;
    }
    return e;
}

fragment float4 plumeCoreFragment(PlumeVOut in [[stage_in]],
                                  constant FrameUniforms& f [[buffer(1)]],
                                  constant PlumeUniforms* us [[buffer(2)]],
                                  depth2d<float> depth [[texture(0)]]) {
    constant PlumeUniforms& u = us[in.inst];
    float3 rd = normalize(in.worldPos);
    float t0, t1;
    if (!rayBox(float3(0.0), rd, u.boundsMin.xyz, u.boundsMax.xyz, t0, t1)) return float4(0.0);
    t0 = max(t0, 0.0);
    float tScene = sceneDistanceFull(depth, in.position, f);
    t1 = min(t1, tScene);
    float3 axis = u.axis.xyz;
    float3 ex = u.exitPos.xyz;
    float Rc = u.boundsMin.w;
    float zEnd = u.boundsMax.w;
    float da = dot(rd, axis), z0 = -dot(ex, axis);       // z(t) = z0 + t·da
    float dstr = u.shape.z;
    float gain = u.bell.w * u.look.y * dstr;
    ShockLook L = shockLook(u);
    // cells formed (start-up / shutdown shorten zEnd to whole cells)
    float cells = 0.0;
    for (int k = 0; k < 8; k++) { if (cellStart(float(k), L.x1, L.s) < zEnd) cells += 1.0; }

    float3 acc = float3(0.0);
    // ---- Mach disks: exact ray / plane hits, path through the plate = thickness / |cos|, capped at the chord ----
    if (L.rM > 0.01 && abs(da) > 1e-5) {
        for (int k = 0; k < 8; k++) {
            float kf = float(k);
            if (kf >= cells) break;
            float sk = L.s * (1.0 - 0.06 * kf);
            float zk = cellStart(kf, L.x1, L.s) + (vnoise2(float2(L.time * (6.0 + 1.5 * kf), kf * 3.7)) - 0.5) * (0.04 + 0.02 * kf) * sk;
            float th = (zk - z0) / da;
            if (th <= 0.0 || th >= tScene) continue;
            float3 q = rd * th - ex;
            float rr = length(q - axis * dot(q, axis));
            float rD = L.rM * pow(0.85f, kf);
            if (rr >= rD) continue;
            float thick = 0.03 * u.exitPos.w + 0.02;
            float chord = 2.0 * sqrt(max(rD * rD - rr * rr, 0.0)) + thick;         // edge-on: the chord
            float path = min(thick / abs(da), chord);
            float soft = smoothstep(rD, rD * 0.8, rr);                              // anti-aliased rim
            acc += L.cHot * (57.0 / thick) * path * soft * pow(0.80f, kf);
        }
    }

    // ---- volumetric diamonds + shock sheets inside the thin cylinder ----
    float3 oc = -ex;
    float3 dperp = oc - axis * dot(oc, axis);
    float3 rperp = rd - axis * dot(rd, axis);
    float qa = dot(rperp, rperp);
    bool hit = true;
    if (qa > 1e-6) {
        float qb = 2.0 * dot(dperp, rperp);
        float qc = dot(dperp, dperp) - Rc * Rc;
        float disc = qb * qb - 4.0 * qa * qc;
        if (disc <= 0.0) hit = false;
        else {
            float sq = sqrt(disc);
            t0 = max(t0, (-qb - sq) / (2.0 * qa));
            t1 = min(t1, (-qb + sq) / (2.0 * qa));
        }
    }
    if (hit && abs(da) > 1e-5) {
        float ta = (-0.05 - z0) / da, tb = (zEnd - z0) / da;
        t0 = max(t0, min(ta, tb));
        t1 = min(t1, max(ta, tb));
    }
    if (hit && t1 > t0) {
        int steps = max(int(u.anim.z), 8);
        float dt = (t1 - t0) / float(steps);
        float sAvg = L.s * 0.9;
        for (int i = 0; i < steps; i++) {
            float t = t0 + (float(i) + 0.5) * dt;       // fixed mid-points: no temporal pass here to average jitter
            float3 q = rd * t - ex;
            float z = dot(q, axis);
            float r = length(q - axis * z);
            // only the cells near z (the one we are in, the next one's incoming sheet, the previous tail)
            float kc = clamp(floor((z - L.x1) / sAvg), 0.0, cells - 1.0);
            float3 e = float3(0.0);
            for (float k = max(kc - 1.0, 0.0); k <= min(kc + 1.0, cells - 1.0); k += 1.0) {
                e += diamondEmission(k, z, r, L);
            }
            acc += e * dt;
        }
    }
    return float4(acc * gain, 0.0);
}
