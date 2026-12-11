#include "ShaderCommon.h"

// Reentry plasma, half-res translucent layer (with the plume / particles; upsampled + temporally resolved).
// The glow ON the vehicle is ReentryHeat.metal (drawn on the hull meshes themselves). This file has:
//
// 1. BOW SHOCK (plasmaVertex / plasmaFragment, one proxy box per hot body): a THIN glowing shock sheet standing a
//    little ahead of the windward side only. Analytic, no march: the shock is a capsule around the hull axis shifted
//    upstream (stand-off ≈ 0.2 R at the stagnation point, shrinking toward the sides) and the ray's entry / exit points
//    on it give a crisp sheet with limb brightening. It fades to nothing past ~70° from the stagnation point (no
//    sides, no leeward, no bubble). The gas between shock and hull adds a faint glow proportional to the chord, and
//    everything fades softly where the hull is right behind (scene-depth fade) so there is no visible shell edge.
//    Flow-advected noise (1–3 octaves by tier) gives shimmer, streaks and colour variation.
//
// 2. PLASMA TRAIL (trailVertex / trailFragment, one triangle strip per body): a long ionised wake from the body's
//    double-precision position history (Earth-fixed, floating-origin safe), head = the body's trailing end. Camera-
//    facing ribbon around the trail's centre line (a tube impostor: same look from every side), with a minimum
//    on-screen width so it reads as a streak in the sky from far away. Hot orange / white-pink core fading with age
//    (recombination: length scales with heating) to pink / violet, then faint sun-lit smoke; turbulent billows that
//    stick to the gas (arc-length coordinates), flickering streaks, ragged edges that widen with age.

struct PlasmaVOut {
    float4 position [[position]];
    float3 worldPos;
    uint inst [[flat]];
};

constant float3 plasmaCubeVerts[8] = {
    float3(0,0,0), float3(1,0,0), float3(0,1,0), float3(1,1,0),
    float3(0,0,1), float3(1,0,1), float3(0,1,1), float3(1,1,1)
};
constant ushort plasmaCubeIdx[36] = {
    0,2,1, 1,2,3,  4,5,6, 5,7,6,  0,1,4, 1,5,4,  2,6,3, 3,6,7,  0,4,2, 2,4,6,  1,3,5, 3,7,5
};

vertex PlasmaVOut plasmaVertex(uint vid [[vertex_id]],
                               uint iid [[instance_id]],
                               constant FrameUniforms& f [[buffer(1)]],
                               constant PlasmaUniforms* us [[buffer(2)]]) {
    constant PlasmaUniforms& u = us[iid];
    float3 c = plasmaCubeVerts[plasmaCubeIdx[vid]];
    float3 p = mix(u.boundsMin.xyz, u.boundsMax.xyz, c);
    PlasmaVOut o;
    o.position = f.viewProj * float4(p, 1.0);
    o.worldPos = p;
    o.inst = iid;
    return o;
}

struct PlasmaOut {
    float4 color [[color(0)]];
    float4 distort [[color(1)]];
};

// Distance from the camera to the opaque scene behind this half-res pixel (reversed-Z: 0 = nothing drawn).
inline float plasmaSceneDistance(depth2d<float> depth, float4 fragPos, constant FrameUniforms& f) {
    uint2 px = uint2(fragPos.xy * 2.0);
    px = min(px, uint2(depth.get_width() - 1, depth.get_height() - 1));
    float dz = depth.read(px);
    if (dz <= 0.0) return 1e9;
    float2 uv = (float2(px) + 0.5) * f.screen.zw;
    float4 w = f.invViewProj * float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, dz, 1.0);
    return length(w.xyz / w.w);
}

// First hit of the ray ro + t·rd (rd unit) with the capsule pa–pb of radius ra; −1 = miss (ro inside → −1 too).
inline float plasmaCapsuleHit(float3 ro, float3 rd, float3 pa, float3 pb, float ra) {
    float3 ba = pb - pa;
    float3 oa = ro - pa;
    float baba = dot(ba, ba);
    float bard = dot(ba, rd);
    float baoa = dot(ba, oa);
    float rdoa = dot(rd, oa);
    float oaoa = dot(oa, oa);
    float a = max(baba - bard * bard, 1e-6);
    float b = baba * rdoa - baoa * bard;
    float c = baba * oaoa - baoa * baoa - ra * ra * baba;
    float h = b * b - a * c;
    if (h >= 0.0) {
        float t = (-b - sqrt(h)) / a;
        float y = baoa + t * bard;
        if (y > 0.0 && y < baba) return t;
        float3 oc = (y <= 0.0) ? oa : ro - pb;
        float b2 = dot(rd, oc);
        float c2 = dot(oc, oc) - ra * ra;
        float h2 = b2 * b2 - c2;
        if (h2 > 0.0) return -b2 - sqrt(h2);
    }
    return -1.0;
}

// Outward normal of the capsule pa–pb at p.
inline float3 plasmaCapsuleNormal(float3 p, float3 pa, float3 pb) {
    float3 ba = pb - pa;
    float s = clamp(dot(p - pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
    float3 d = p - (pa + ba * s);
    return d / max(length(d), 1e-4);
}

// Shock sheet colour: white-pink at the stagnation point → orange-pink → pink/violet toward the edges (faster = more
// ionised = pinker), with noise-driven hue variation.
inline float3 shockColour(float face, float ion, float n) {
    float3 edge = mix(float3(1.0, 0.42, 0.20), float3(1.0, 0.30, 0.62), ion);
    edge = mix(edge, float3(0.70, 0.36, 1.0), ion * ion * 0.4 * n);
    float3 core = float3(1.0, 0.86, 0.92);
    return mix(edge, core, smoothstep(0.80, 0.99, face) * (0.75 + 0.25 * n));
}

fragment PlasmaOut plasmaFragment(PlasmaVOut in [[stage_in]],
                                  constant FrameUniforms& f [[buffer(1)]],
                                  constant PlasmaUniforms* us [[buffer(2)]],
                                  depth2d<float> depth [[texture(0)]],
                                  texture3d<float> noiseTex [[texture(1)]]) {
    constant PlasmaUniforms& u = us[in.inst];
    PlasmaOut o;
    o.color = float4(0.0);
    o.distort = float4(0.0);
    float3 rd = normalize(in.worldPos);
    float I = clamp(u.b.w, 0.0, 1.0);
    if (I < 0.005) return o;
    float3 A = u.a.xyz;
    float3 B = u.b.xyz;
    float R = max(u.a.w, 0.1);
    float3 travel = -u.flow.xyz;                 // the shock stands upstream, toward the direction of travel
    float vk = u.flow.w;
    float time = u.boundsMax.w;
    float octs = u.boundsMin.w;
    float ion = smoothstep(1.8, 3.8, vk);
    // stand-off: ~0.2 R at the stagnation point (a bit more when weaker / slower), shrinking to ~0.07 R at the sides
    float delta = R * (0.17 + 0.07 * (1.0 - I) + 0.04 * (1.0 - ion));
    float3 sh = travel * (0.65 * delta);
    float3 SA = A + sh;
    float3 SB = B + sh;
    float Rs = R + 0.35 * delta;
    float sceneD = plasmaSceneDistance(depth, in.position, f);

    float t0 = plasmaCapsuleHit(float3(0.0), rd, SA, SB, Rs);
    float3 cen = 0.5 * (A + B);
    float tFar = length(cen) + length(B - A) + 4.0 * Rs;
    float tb = plasmaCapsuleHit(rd * tFar, -rd, SA, SB, Rs);
    float t1 = tb > 0.0 ? tFar - tb : -1.0;
    if (t1 <= 0.0) return o;                     // ray misses the shock altogether
    float tIn = max(t0, 0.0);

    float3 accum = float3(0.0);
    float haze = 0.0;
    float w = 0.05 * R + 0.15 * delta;           // sheet thickness (thin)
    float stream = time * (0.8 + 0.6 * vk);
    // ---- the two crossings of the shock sheet (entry, exit), each only in front of the opaque scene ----
    for (int k = 0; k < 2; k++) {
        float t = k == 0 ? t0 : t1;
        if (t <= 0.0 || t >= sceneD) continue;
        float3 p = rd * t;
        float3 n = plasmaCapsuleNormal(p, SA, SB);
        float face = dot(n, travel);
        float mask = smoothstep(0.30, 0.93, face);              // windward only: gone by ~70° from the stagnation point
        if (mask <= 0.0) continue;
        float cosv = abs(dot(n, rd));
        float limb = min(1.0 / max(cosv, 0.16), 6.0);           // sheet seen edge-on looks brighter (more path)
        // flow-advected shimmer: billows + streaks streaming downstream over the sheet
        float3 q = p - cen;
        float alongF = dot(q, travel);
        float3 latF = q - travel * alongF;
        float3 np = latF * (0.9 / max(R, 0.5)) + travel * (alongF * 0.12 + stream) + float3(0.13 * float(k), 0.0, 0.31);
        float n1 = noiseBase(noiseTex, np * 0.35).r;
        float n2 = octs > 1.5 ? noiseBase(noiseTex, np * 1.3 + float3(0.5, 0.21, 0.77)).g : 0.5;
        float n3 = octs > 2.5 ? noiseBase(noiseTex, np * 3.7 + float3(0.11, 0.63, 0.29) + travel * stream).r : 0.5;
        float shimmer = 0.65 + 0.55 * n1 + 0.35 * (n2 - 0.5) + 0.25 * (n3 - 0.5);
        float streaks = 0.6 + 0.8 * smoothstep(0.45, 0.8, n2);
        // soft fade where the hull is right behind the sheet (no hard edge where it meets the vehicle)
        float soft = smoothstep(0.0, 0.22 * R, sceneD - t);
        float3 col = shockColour(face, ion, n1);
        float e = I * mask * limb * shimmer * streaks * soft * 1.25;
        accum += col * e;
        haze += mask * soft * I;
    }
    // ---- glowing gas between the shock and the hull: faint, proportional to the chord, windward only ----
    float tEnd = min(t1, sceneD);
    if (tEnd > tIn) {
        float tm = 0.5 * (tIn + tEnd);
        float3 pm = rd * tm;
        float3 nm = plasmaCapsuleNormal(pm, SA, SB);
        float faceM = dot(nm, travel);
        float maskM = smoothstep(0.15, 0.9, faceM);
        float chord = min(tEnd - tIn, 2.0 * R) / R;
        float3 qm = pm - cen;
        float nf = noiseBase(noiseTex, (qm * (0.6 / max(R, 0.5)) + travel * stream) * 0.5 + float3(0.7, 0.2, 0.4)).r;
        float softM = smoothstep(0.0, 0.3 * R, sceneD - tIn);
        float3 cGas = mix(float3(1.0, 0.50, 0.22), float3(1.0, 0.40, 0.66), ion);
        accum += cGas * (I * maskM * chord * (0.5 + 0.7 * nf) * softM * 0.9);
    }
    o.color = float4(accum, 0.0);                // pure emission (glowing gas, no absorption)
    o.distort = float4(min(haze * 0.05, 0.25), 0.0, 0.0, 0.0);
    return o;
}

// ------------------------------------------------------------------------------------------------------------------
// Plasma trail ribbon
// ------------------------------------------------------------------------------------------------------------------

struct TrailVOut {
    float4 position [[position]];
    float3 worldPos;
    float across;            // −1 … +1 across the ribbon
    float4 info;             // x arc (m), y glow, z age (s), w smoke
    float radius;            // true radius here (m)
    float bright;            // energy factor for a widened (far) ribbon × end-on fade
};

vertex TrailVOut trailVertex(uint vid [[vertex_id]],
                             constant FrameUniforms& f [[buffer(1)]],
                             const device TrailPoint* pts [[buffer(2)]],
                             constant TrailUniforms& u [[buffer(3)]]) {
    int n = int(u.p.x);
    int i = min(int(vid >> 1), n - 1);
    float side = (vid & 1u) != 0u ? 1.0 : -1.0;
    TrailPoint tp = pts[i];
    float3 P = tp.pos.xyz;
    float3 Pa = pts[max(i - 1, 0)].pos.xyz;
    float3 Pb = pts[min(i + 1, n - 1)].pos.xyz;
    float3 T = Pb - Pa;
    float tl = length(T);
    T = tl > 1e-4 ? T / tl : float3(0.0, 1.0, 0.0);
    float dist = max(length(P), 1e-3);
    float3 Vd = P / dist;
    float3 S = cross(T, Vd);
    float sl = length(S);
    if (sl < 1e-3) {
        float3 ref = abs(T.y) < 0.9 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0);
        S = normalize(cross(T, ref));
    } else {
        S = S / sl;
    }
    // minimum on-screen half width (full-res px) so the trail stays a visible streak from far away
    float pixWorld = 2.0 * dist / max(f.proj[1][1] * f.screen.y, 1.0);
    float r = max(tp.pos.w, 0.05);
    float rEff = max(r, u.r.x * pixWorld);
    float3 W = P + S * (rEff * side);
    TrailVOut o;
    o.position = f.viewProj * float4(W, 1.0);
    o.worldPos = W;
    o.across = side;
    o.info = tp.info;
    o.radius = r;
    // widened far away: keep most of the brightness (it is a streak, not a hair); looking straight down the trail
    // the ribbon degenerates, so it fades a little there
    float widen = sqrt(r / rEff);
    o.bright = widen * mix(0.45, 1.0, smoothstep(0.04, 0.35, sl));
    return o;
}

fragment PlasmaOut trailFragment(TrailVOut in [[stage_in]],
                                 constant FrameUniforms& f [[buffer(1)]],
                                 constant TrailUniforms& u [[buffer(3)]],
                                 depth2d<float> depth [[texture(0)]],
                                 texture3d<float> noiseTex [[texture(1)]]) {
    PlasmaOut o;
    o.color = float4(0.0);
    o.distort = float4(0.0);
    float arc = in.info.x;
    float glow = max(in.info.y, 0.0);
    float age = max(in.info.z, 0.0);
    float smoke = max(in.info.w, 0.0);
    if (glow < 0.002 && smoke < 0.004) return o;
    float r = max(in.radius, 0.05);
    float dist = length(in.worldPos);
    float sceneD = plasmaSceneDistance(depth, in.position, f);
    float soft = clamp((sceneD - dist) / max(r * 0.8, 1.0), 0.0, 1.0);          // soft against the hull / terrain
    soft *= smoothstep(0.5 * r, 1.5 * r + 2.0, dist);                          // camera inside the trail: fade
    if (soft <= 0.0) return o;
    float time = u.p.z;
    float seed = u.p.w;
    float ion = u.q.x;
    float octs = u.q.y;
    float headArc = u.q.w;
    float s = max(headArc - arc, 0.0);                   // distance behind the head (m)
    float v = in.across;

    // turbulence glued to the gas (arc length + age), evolving as it ages; streaks along the trail flicker in time
    float3 c1 = float3(arc * 0.011, v * 0.55, age * 0.22 + seed);
    float nA = noiseBase(noiseTex, c1 * 0.5).r;                                            // billows
    float nB = octs > 1.5 ? noiseBase(noiseTex, float3(arc * 0.0035, v * 1.7 + seed, time * 0.45)).g : 0.5;   // streaks
    float nC = octs > 2.5 ? noiseBase(noiseTex, float3(arc * 0.05 - time * 0.9, v * 2.3, age * 0.8 + seed) * 0.8).r : 0.5; // flicker
    float rag = 0.30 + 0.25 * smoothstep(0.0, 3.0, age);
    float vv = v + rag * (nA - 0.5) * 2.0 * 0.5 + 0.12 * (nC - 0.5);
    float core = exp(-vv * vv * 7.5);
    float sheath = exp(-vv * vv * 2.4);
    float puff = exp(-vv * vv * 1.6);
    float head = smoothstep(0.0, 1.5 * r + 3.0, s);      // eases in behind the hull (the hull glow + shock cover the join)

    // ---- glowing ionised gas ----
    float hot = smoothstep(0.35, 0.95, glow);
    float3 cCore = mix(float3(1.0, 0.46, 0.15), float3(1.0, 0.83, 0.88), hot);
    float3 cOuter = mix(float3(1.0, 0.36, 0.30), float3(0.95, 0.32, 0.72), ion);
    cOuter = mix(cOuter, float3(0.58, 0.32, 1.0), smoothstep(0.3, 0.05, glow) * ion * 0.6);   // cooling tail turns violet
    float3 col = mix(cOuter, cCore, core);
    col *= 1.0 + 0.18 * (nB - 0.5) * float3(0.6, -0.4, 0.8);                                  // hue variation along streaks
    float streak = 0.5 + 1.0 * smoothstep(0.42, 0.82, nB);
    float flick = 0.8 + 0.4 * nC;
    float3 emit = col * glow * (core * 2.6 + sheath * 0.9) * streak * flick * (0.6 + 0.8 * nA) * 8.0;

    // ---- faint smoke / hot-air haze, lit by the sun + sky ----
    float dens = smoke * puff * (0.45 + 0.9 * nA) * (0.8 + 0.4 * nB);
    float alpha = clamp(dens * 0.32, 0.0, 0.45);
    float3 lit = f.lightColor.rgb * f.lightDir.w * 0.30 + float3(0.40, 0.43, 0.48) * f.sky.w * 0.35 * f.ambient.rgb;
    float3 smokeCol = float3(0.62, 0.60, 0.62) * lit;

    float k = soft * head * in.bright;
    o.color = float4(emit * k + smokeCol * alpha * k, alpha * k);
    o.distort = float4(min(glow * core * k * 0.05, 0.2), 0.0, 0.0, 0.0);
    return o;
}
