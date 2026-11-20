#include "ShaderCommon.h"

// Raymarched volumetric exhaust, rendered at HALF resolution into the translucent target and upsampled
// onto the HDR image. Two proxy volumes:
//   mode 0  free jet: starts at the throat inside the bell (white-hot core filling the nozzle), blue-violet
//           supersonic sheath + cone with rippling flow lines, sharp white Mach-diamond spike (+ a fainter
//           second one), dense billowy pink-white/lavender column warming to amber/orange downstream.
//           The jet is clipped against the stand's signed-distance field: it never passes through the pad,
//           the deflector curbs or the legs, and flattens/brightens into a stagnation zone at the hit point.
//   mode 1  ground interaction: stagnation disk + radial wall jet that hugs every surface (distance to the
//           nearest surface from the SDF), thinning and cooling white -> orange, rolling/lifting at its edge.
// Turbulence comes from the precomputed 3D Perlin-Worley noise texture (2 samples per step).

struct PlumeVOut {
    float4 position [[position]];
    float3 worldPos;
};

constant float3 cubeVerts[8] = {
    float3(0,0,0), float3(1,0,0), float3(0,1,0), float3(1,1,0),
    float3(0,0,1), float3(1,0,1), float3(0,1,1), float3(1,1,1)
};
constant ushort cubeIdx[36] = {
    0,2,1, 1,2,3,  4,5,6, 5,7,6,  0,1,4, 1,5,4,  2,6,3, 3,6,7,  0,4,2, 2,4,6,  1,3,5, 3,7,5
};

vertex PlumeVOut plumeVertex(uint vid [[vertex_id]],
                             constant FrameUniforms& f [[buffer(1)]],
                             constant PlumeUniforms& u [[buffer(2)]]) {
    float3 c = cubeVerts[cubeIdx[vid]];
    float3 p = mix(u.boundsMin.xyz, u.boundsMax.xyz, c);
    PlumeVOut o;
    o.position = f.viewProj * float4(p, 1.0);
    o.worldPos = p;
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
    if (dz >= 1.0) return 1e9;
    float2 uv = (float2(px) + 0.5) * f.screen.zw;
    float4 w = f.invViewProj * float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, dz, 1.0);
    return length(w.xyz / w.w);
}

// Interior radius of the bell as a function of distance below the throat (0 … 1.54 m to the exit plane).
inline float bellInteriorRadius(float d) {
    float t = clamp(d / 1.54, 0.0, 1.0);
    return 0.125 + 0.526 * (1.0 - pow(1.0 - t, 2.2));
}

inline float surfaceDistance(float3 pw, bool outdoor, constant SiteShapes& site) {
    return outdoor ? siteSDF(pw, site) : pw.y;
}

fragment PlumeOut plumeFragment(PlumeVOut in [[stage_in]],
                                constant FrameUniforms& f [[buffer(1)]],
                                constant PlumeUniforms& u [[buffer(2)]],
                                constant SiteShapes& site [[buffer(3)]],
                                depth2d<float> depth [[texture(0)]],
                                texture3d<float> noiseTex [[texture(1)]],
                                texture3d<float> detailTex [[texture(2)]]) {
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
    float dstr = u.shape.z;
    float spreadTan = u.shape.w;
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
    float air = 1.0 - vac;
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
        float zThroat = -1.54;
        for (int i = 0; i < steps; i++) {
            if (T < 0.03) break;
            float t = t0 + (float(i) + jitter) * dt;
            float3 p = rd * t;
            float3 q = p - u.exitPos.xyz;
            float z0 = dot(q, axis);
            if (z0 < zThroat) continue;
            float3 qc = q - bend * (max(z0, 0.0) * max(z0, 0.0) / (2.0 * L));   // far-field lag
            float z = dot(qc, axis);
            if (z > min(L, zImp + 0.6)) continue;
            float r = length(qc - axis * z);
            // never inside or through solid geometry; fades in the last ~0.6 m above any surface
            float surf = surfaceDistance(p + camW, outdoor, site);
            if (surf <= 0.0) continue;
            float clipK = smoothstep(0.0, 0.6, surf);

            float3 e = float3(0.0);
            float sigma = 0.0;
            if (flash > 0.01) {
                float fl = exp(-(z * z * 1.2 + r * r * 5.0)) * step(r, Re * 1.2);
                e += float3(1.0, 0.85, 1.0) * fl * flash * 260.0;
            }
            if (z < 0.0) {
                // ---- inside the bell: flame from the throat filling the nozzle, white-hot ----
                float Rb = bellInteriorRadius(z - zThroat);
                float x = r / Rb;
                // HOLLOW bell: only a thin, mostly transparent core here so the white-hot liner (drawn as
                // geometry, two-sided) reads through. Dense near the throat, faint mid-bell, thin again at the exit.
                if (x < 0.6) {
                    float core = smoothstep(0.6, 0.05, x);
                    float nearThroat = 1.0 - smoothstep(zThroat, zThroat + 0.55, z);
                    float nearExit = smoothstep(-0.35, 0.0, z);
                    float3 cIn = mix(float3(1.0, 0.95, 0.90), float3(1.0, 0.72, 0.45), rich);
                    e += cIn * core * (1.5 + 30.0 * nearThroat + 8.0 * nearExit) * bright;
                }
            } else {
                // ---- free jet ----
                float Rb = Rj + (Re - Rj) * cos(6.2831853 * z / s) * exp(-z / (2.5 * s));
                // shear layer grows fast once the column mixes: wide, billowy body (Raptor test-stand footage)
                float zm = max(z - 0.6 * s, 0.0);
                // far field keeps widening steadily (≈ 6° half-angle) like the reference footage, not a tube
                float mixGrow = (0.15 + 0.06 * gf) * min(zm, 18.0) + 0.085 * max(zm - 18.0, 0.0) + 0.35 * Re * smoothstep(0.5 * s, 2.0 * s, z);
                float R = mix(Rb + mixGrow, Re + z * spreadTan, vac);
                float nearG = smoothstep(zImp - 2.6 * Rj, zImp, z) * gf;          // flattens into the plate shock
                R *= 1.0 + 1.8 * nearG * nearG;
                R = max(R, 0.05);
                // far-field blend: 0 in the near field (unchanged look), 1 from ~6 shock cells downstream
                float farT = smoothstep(3.0 * s, 9.0 * s, z) * air;
                if (r < R * mix(1.6, 1.9, farT)) {
                    // turbulence: domain-warped Perlin-Worley scrolling downstream (2 texture samples). Far field:
                    // eddies scale with the local jet width and are stretched along the flow (streamwise
                    // striations + big billows), convecting slower as the jet decelerates.
                    float scale = 1.0 / (2.8 + 0.18 * z);
                    float3 tpN = float3(qc.x * scale, z * 0.55 * scale - time * 2.6, qc.z * scale);
                    float Rn = max(R, 0.6);
                    float3 tpF = float3(qc.x / (1.5 * Rn), z / (4.2 * Rn) - time * 2.6 / (1.0 + 0.05 * z), qc.z / (1.5 * Rn));
                    float3 tp = mix(tpN, tpF, farT);
                    float w = noiseDetail(detailTex, tp * mix(2.1, 3.2, farT) + float3(0.0, time * 0.7, 0.0)) - 0.5;
                    float2 nb = noiseBase(noiseTex, tp + w * mix(0.30, 0.55, farT));
                    float turb = clamp((nb.r - 0.35) * 1.6, 0.0, 1.0);
                    // ragged, eroded edge: amplitude grows downstream (wispy, fibrous boundary, no hard shell)
                    float edgeNoise = (turb - 0.5) * (0.12 + 1.0 * smoothstep(0.3 * s, 2.5 * s, z) + 0.35 * farT) + w * 0.35 * farT;
                    float x = r / R + edgeNoise;
                    if (x < mix(1.45, 1.8, farT)) {
                        float core = smoothstep(1.0, 0.0, x);
                        // crisp body near the engine; downstream the edge softens into a wide feathered boundary
                        float soft = smoothstep(mix(1.02, 1.25, farT), mix(0.62, 0.15, farT), x);
                        float mixT = smoothstep(0.6 * s, 1.9 * s, z) * air;
                        float fade = exp(-z / (0.42 * L)) * (1.0 - smoothstep(0.7 * L, L, z));

                        // supersonic cone: translucent blue / blue-violet
                        float3 cCone = mix(mix(float3(0.42, 0.45, 1.0), float3(1.0, 0.55, 0.22), rich), float3(0.3, 1.0, 0.5), copper);
                        float cone = core * (1.0 - mixT) * exp(-z / (1.6 * s));
                        e += cCone * cone * 4.5 * bright;
                        sigma += cone * 0.03;

                        // thin glowing blue sheath with rippling flow lines (first ~1.5 nozzle diameters)
                        float az = atan2(qc.x, qc.z);
                        float ripple = 0.5 + 0.5 * sin(az * 16.0 + z * 5.0 + 6.0 * w);
                        float shell = (r / R - 0.93) / 0.09;
                        float sheath = exp(-shell * shell) * exp(-z / (2.2 * Re)) * (0.35 + 0.65 * ripple * ripple * ripple) * (1.0 - mixT);
                        e += mix(float3(0.30, 0.55, 1.0), float3(1.0, 0.5, 0.2), rich) * sheath * 14.0 * bright;

                        // Mach diamonds (closed form, nearest cell only): sharp white spike (apex upstream)
                        // ending in a disk; the second one fainter, later ones swallowed by the column
                        float kf = clamp(floor(z / s - 0.05), 0.0, 6.0);       // diamond train over the first ~10–15 m
                        float zk = s * (0.55 + kf);
                        float dia = 0.0;
                        if (!(zk > zImp - 0.3 && gf > 0.05)) {
                            bool first = kf < 0.5;
                            float hk = (first ? 0.42 : 0.5) * s;
                            float wr = (first ? 0.50 : 0.42) * R;
                            float dd = (z - (zk - hk)) / hk;
                            float wedge = smoothstep(0.0, 0.15, dd) * smoothstep(1.08, 0.98, dd)
                                        * smoothstep(1.0, 0.65, r / (max(dd, 0.02) * wr)) * (0.3 + 0.7 * clamp(dd, 0.0, 1.0));
                            float dzk = (z - zk) / (0.03 * s + 0.03);
                            float rr = r / (0.5 * wr);
                            float disk = exp(-dzk * dzk - rr * rr);
                            dia = (wedge * 0.7 + disk * 1.1) * (first ? 1.0 : 0.45 * pow(0.72, kf - 1.0));
                        }
                        dia *= 1.0 - 0.6 * mixT;
                        e += mix(float3(1.0, 0.97, 1.0), float3(1.0, 0.65, 0.35), rich) * dia * dstr * 55.0 * bright;

                        // mixing column: dense billowy pink-white / lavender, warming to amber/orange at the
                        // ragged edges and further down (afterburning with ambient air)
                        // far field: patchy, high-contrast billows (gaps between eddies) instead of a uniform fill
                        float billow = soft * mix(0.8 + 1.7 * turb * turb, smoothstep(0.08, 0.80, turb + 0.40 * (1.0 - x)) * 1.9, farT);
                        float far = max(smoothstep(1.6 * s, 4.0 * s, z) * after, smoothstep(0.2 * L, 0.7 * L, z));
                        // hot core: pink-white -> pink-lavender, warming outward/downstream to orange
                        float3 cMix = mix(float3(0.96, 0.84, 1.0), float3(1.0, 0.70, 0.92), smoothstep(0.8 * s, 2.6 * s, z));
                        cMix = mix(cMix, float3(1.0, 0.55, 0.28), far * (0.45 + 0.5 * after));
                        float edgeW = smoothstep(0.40, 1.10, x + 0.25 * (turb - 0.5));
                        cMix = mix(cMix, float3(1.0, 0.52, 0.22), edgeW * 0.75 * (0.3 + 0.7 * after));
                        cMix = mix(cMix, float3(1.0, 0.45, 0.15), rich);
                        cMix = mix(cMix, float3(0.35, 1.0, 0.45), copper * (0.55 + 0.45 * turb));
                        // far field cools: salmon/orange afterburning glow, lavender-pink in daylight air
                        cMix = mix(cMix, mix(float3(1.0, 0.62, 0.62), float3(1.0, 0.50, 0.26), 0.35 + 0.65 * after), farT * 0.8);
                        // ground approach: the column turns orange-brown and smoky before it hits the pad
                        cMix = mix(cMix, float3(1.0, 0.47, 0.20), nearG * 0.6);
                        float colDens = billow * mixT * fade;
                        // energy spreads as the jet widens: emission per metre falls ~ 1/R (otherwise a wider far
                        // plume integrates to the same flat white as the core), with faint luminous knots that
                        // persist downstream (shock-cell remnants)
                        float spread = mix(1.0, clamp(3.0 * Rj / R, 0.22, 1.0), farT);
                        float knots = 1.0 + 0.10 * farT * sin(6.2831853 * z / (1.35 * s) + 9.0 * w + 4.0 * turb);
                        e += cMix * colDens * 22.0 * bright * spread * knots;
                        // translucent glowing gas: absorption falls off downstream (background shows through)
                        sigma += colDens * mix(1.5, 0.35, farT);
                        // smoke envelope: thin, dim, slightly absorbing brown-grey veil at the ragged edge
                        float veil = smoothstep(1.7, 0.9, x) * (1.0 - smoothstep(0.85, 0.55, x)) * farT * mixT * (0.4 + 0.6 * turb) * (1.0 - smoothstep(0.75 * L, L, z));
                        e += mix(float3(0.55, 0.40, 0.36), float3(0.9, 0.45, 0.22), after) * veil * 0.6 * bright;
                        sigma += veil * (0.05 + 0.25 * nearG);
                        // afterburning billows: orange fire balls rolling out of the column where it meets the pad
                        float burn = nearG * soft * smoothstep(0.35, 0.85, turb) * after;
                        e += float3(1.0, 0.50, 0.18) * burn * 16.0 * bright;
                        sigma += burn * 0.5;

                        // vacuum: wide, faint, smooth
                        float vplume = soft * vac * exp(-z / (0.35 * L));
                        e += float3(0.55, 0.5, 0.95) * vplume * 1.2 * bright;

                        // compressed, brightened stagnation zone right above the hit point
                        e += float3(1.0, 0.86, 0.85) * nearG * soft * 7.0 * bright;
                        haze += (soft * fade + cone) * dt * clipK;
                    }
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
            float3 cStag = mix(float3(1.0, 0.90, 0.95), float3(1.0, 0.6, 0.3), rich);
            float3 cHot = mix(float3(1.0, 0.90, 0.85), float3(1.0, 0.50, 0.22), cool);
            // afterburning: fuel-rich gas re-ignites in the entrained air -> rolling orange billows
            float fire = wall * smoothstep(0.45, 0.85, turb) * smoothstep(0.15, 0.6, cool) * after;
            float3 e = cStag * stag * 45.0 + cHot * wall * 9.0 * (0.6 + 0.4 * after) * (1.0 - 0.5 * cool)
                     + float3(1.0, 0.48, 0.16) * fire * 14.0
                     + float3(1.0, 0.52, 0.26) * edge * (1.6 + 5.0 * after);
            if (ringAge < 0.5) {
                float rr = rj + 55.0 * pow(ringAge, 0.7);
                float ring = exp(-pow((r - rr) / (0.6 + rr * 0.08), 2.0)) * exp(-hgt / 0.8) * (1.0 - ringAge / 0.5);
                e += float3(1.0, 0.75, 0.6) * ring * 10.0;
            }
            float sigma = (wall * 0.6 + edge * 0.5 + stag * 0.3) * gf;
            accum += T * e * bright * gf * dt;
            T *= exp(-sigma * dt);
            haze += (wall * 2.0 + stag * 2.0 + edge) * gf * dt;
        }
    }
    o.color = float4(accum, 1.0 - T);
    o.distort = float4(min(haze * 0.12, 0.8), 0.0, 0.0, 0.0);
    return o;
}
