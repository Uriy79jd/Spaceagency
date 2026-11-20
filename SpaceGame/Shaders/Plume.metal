#include "ShaderCommon.h"

// Raymarched, emission-only volumetric exhaust (methalox is largely transparent), rendered additively
// into the HDR target, plus a heat-haze distortion channel. Mode 0 = free jet, mode 1 = ground interaction.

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

inline float sceneDistance(depth2d<float> depth, float4 fragPos, constant FrameUniforms& f) {
    uint2 px = uint2(fragPos.xy);
    float dz = depth.read(px);
    float2 uv = (float2(px) + 0.5) * f.screen.zw;
    float4 ndc = float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, dz, 1.0);
    float4 w = f.invViewProj * ndc;
    return dz >= 1.0 ? 1e9 : length(w.xyz / w.w);
}

// Domain-warped FBM: billowy, sheared turbulence.
inline float warpedFbm(float3 p) {
    float3 q = float3(fbm3(p, 2), fbm3(p + float3(5.2, 1.3, 2.8), 2), fbm3(p + float3(1.7, 9.2, 4.1), 2));
    return fbm3(p + 1.8 * (q - 0.5), 3);
}

fragment PlumeOut plumeFragment(PlumeVOut in [[stage_in]],
                                constant FrameUniforms& f [[buffer(1)]],
                                constant PlumeUniforms& u [[buffer(2)]],
                                depth2d<float> depth [[texture(0)]]) {
    PlumeOut o;
    o.color = float4(0.0);
    o.distort = float4(0.0);
    float3 rd = normalize(in.worldPos);
    float t0, t1;
    if (!rayBox(float3(0.0), rd, u.boundsMin.xyz, u.boundsMax.xyz, t0, t1)) return o;
    t0 = max(t0, 0.0);
    t1 = min(t1, sceneDistance(depth, in.position, f));
    if (t1 <= t0) return o;

    int steps = int(u.anim.z);
    float dt = (t1 - t0) / float(steps);
    float jitter = ign(in.position.xy + fract(u.anim.x * 7.31) * 113.0);
    float time = u.anim.x;
    float camY = u.ground3.z;
    float bright = u.look.y;
    float3 accum = float3(0.0);
    float T = 1.0;              // transmittance (the far plume is dense and partly opaque)
    float haze = 0.0;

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
    float air = 1.0 - vac;

    if (u.anim.w < 0.5) {
        // ================= free jet =================
        for (int i = 0; i < steps; i++) {
            if (T < 0.02) break;
            float t = t0 + (float(i) + jitter) * dt;
            float3 p = rd * t;
            float worldY = p.y + camY;
            if (worldY < 0.0) break;          // the jet terminates at the pad / deflector
            float3 q = p - u.exitPos.xyz;
            float z0 = dot(q, axis);
            float3 qc = q - bend * (max(z0, 0.0) * max(z0, 0.0) / (2.0 * L));   // far-field lag
            float z = dot(qc, axis);
            float r = length(qc - axis * z);

            float3 e = float3(0.0);
            float sigma = 0.0;
            // ignition flash, including inside the nozzle
            if (flash > 0.01) {
                float fl = exp(-(z * z * 1.5 + r * r * 6.0)) * step(r, Re * 1.2);
                e += float3(1.0, 0.85, 1.0) * fl * flash * 260.0;
            }
            // blown-out white-hot exit disk (looking into the throat flow)
            if (z > -0.15 && z < 0.5) {
                float disk = smoothstep(Re * 1.02, Re * 0.8, r) * exp(-max(z, 0.0) / 0.12) * smoothstep(-0.15, 0.0, z);
                e += mix(float3(0.85, 0.9, 1.0), float3(1.0, 0.7, 0.4), rich) * disk * 70.0 * bright;
            }
            if (z >= 0.0 && z <= L) {
                // --- jet boundary: over/under-expanded oscillating column → mixing layer → vacuum cone
                float Rb = Rj + (Re - Rj) * cos(6.2831853 * z / s) * exp(-z / (2.5 * s));
                float mixGrow = (0.10 + 0.05 * gf) * max(z - 0.8 * s, 0.0);          // turbulent mixing layer widens
                float R = mix(Rb + mixGrow, Re + z * spreadTan, vac);
                float nearG = smoothstep(zImp - 2.6 * Rj, zImp, z) * gf;              // flattens into the plate shock
                R *= 1.0 + 2.2 * nearG * nearG;
                R = max(R, 0.05);

                // --- turbulence: domain-warped FBM advected downstream fast (skipped well outside the jet)
                float3 tp = float3(qc.x * 2.0, z * 0.8 - time * 14.0, qc.z * 2.0);
                float turb = r < R * 1.8 ? warpedFbm(tp) : 0.5;
                float edgeNoise = (turb - 0.5) * (0.2 + 1.3 * smoothstep(0.3 * s, 2.5 * s, z));
                float x = r / R + edgeNoise;
                if (x < 1.3) {
                    float core = smoothstep(1.0, 0.0, x);
                    float soft = smoothstep(1.15, 0.35, x);
                    float mixT = smoothstep(0.7 * s, 2.2 * s, z) * air;               // supersonic cone → subsonic mixing column
                    float fade = exp(-z / (0.55 * L));

                    // supersonic cone: translucent blue-violet, brightest just below the exit
                    float3 cCone = mix(float3(0.42, 0.45, 1.0), float3(1.0, 0.55, 0.22), rich);
                    float cone = core * (1.0 - mixT) * exp(-z / (1.6 * s));
                    e += cCone * cone * 3.0 * bright;
                    sigma += cone * 0.03;

                    // thin glowing blue/cyan sheath at the jet boundary with rippling flow lines (first ~1 nozzle length)
                    float az = atan2(qc.x, qc.z);
                    float rip = fbm3(float3(z * 1.2 - time * 6.0, qc.x * 0.5, qc.z * 0.5), 2);
                    float ripple = 0.5 + 0.5 * sin(az * 16.0 + z * 5.0 + 6.0 * rip);
                    float shell = (r / R - 0.93) / 0.09;
                    float sheath = exp(-shell * shell) * exp(-z / (2.2 * Re)) * (0.35 + 0.65 * ripple * ripple * ripple) * (1.0 - mixT);
                    e += mix(float3(0.30, 0.62, 1.0), float3(1.0, 0.5, 0.2), rich) * sheath * 14.0 * bright;

                    // Mach disk + shock diamonds: bright luminous wedge (apex upstream) ending in a sharp disk;
                    // first one strongest, later ones fainter and swallowed by the mixing column
                    float dia = 0.0;
                    for (int k = 0; k < 5; k++) {
                        float zk = s * (0.55 + float(k));
                        if (zk > zImp - 0.3 && gf > 0.05) break;
                        float hk = (k == 0 ? 0.42 : 0.5) * s;
                        float wr = (k == 0 ? 0.55 : 0.45) * R;
                        float dd = (z - (zk - hk)) / hk;
                        float wedge = smoothstep(0.0, 0.15, dd) * smoothstep(1.08, 0.98, dd)
                                    * smoothstep(1.0, 0.7, r / (max(dd, 0.02) * wr)) * (0.35 + 0.65 * clamp(dd, 0.0, 1.0));
                        float dz = (z - zk) / (0.03 * s + 0.03);
                        float disk = exp(-dz * dz - (r / (0.5 * wr)) * (r / (0.5 * wr)));
                        dia += (wedge * 0.6 + disk * 1.2) * pow(0.3, float(k));
                    }
                    dia *= 1.0 - 0.6 * mixT;
                    e += mix(float3(1.0, 0.97, 1.0), float3(1.0, 0.65, 0.35), rich) * dia * dstr * 55.0 * bright;

                    // mixing column: dense, billowy, pink-white/lavender → salmon far field (afterburning in air)
                    float billow = soft * (0.2 + 1.7 * turb * turb);
                    // amber/orange afterburning of the fuel-rich exhaust with ambient air further down the column
                    float far = max(smoothstep(1.8 * s, 4.5 * s, z) * after, smoothstep(0.25 * L, 0.8 * L, z));
                    float3 cMix = mix(float3(0.88, 0.78, 1.0), float3(1.0, 0.70, 0.84), smoothstep(1.0 * s, 3.0 * s, z));
                    cMix = mix(cMix, float3(1.0, 0.58, 0.30), far * (0.35 + 0.5 * after));
                    // warm amber along the ragged edges (mixing layer burning with air)
                    cMix = mix(cMix, float3(1.0, 0.62, 0.32), smoothstep(0.45, 1.05, x) * 0.5 * (0.3 + 0.7 * after));
                    cMix = mix(cMix, float3(1.0, 0.45, 0.15), rich);
                    float colDens = billow * mixT * fade;
                    e += cMix * colDens * 5.5 * bright;
                    sigma += colDens * 0.45;

                    // vacuum: wide, faint, smooth
                    float vplume = soft * vac * exp(-z / (0.35 * L));
                    e += float3(0.55, 0.5, 0.95) * vplume * 1.2 * bright;

                    // stagnation glow where the column hits the pad
                    e += float3(1.0, 0.82, 0.9) * nearG * soft * 6.0 * bright;
                    haze += (soft * fade + cone) * dt;
                }
            }
            float a = exp(-sigma * dt);
            accum += T * e * dt;
            T *= a;
        }
    } else {
        // ================= ground interaction: stagnation disk + radial wall jet + deflected spray =================
        float Rw = max(u.ground2.x, 1.0);
        float uVis = u.ground2.y;
        float ringAge = u.ground2.z;
        float tiltS = u.ground2.w;
        float2 hAxis = u.ground3.xy;
        float rj = max(Rj, Re) * 1.15;
        for (int i = 0; i < steps; i++) {
            if (T < 0.02) break;
            float t = t0 + (float(i) + jitter) * dt;
            float3 p = rd * t;
            float3 rel = p - u.ground.xyz;
            float hgt = rel.y;
            if (hgt < 0.0) break;
            float r = length(rel.xz);
            float2 er = r > 1e-3 ? rel.xz / r : float2(1.0, 0.0);
            float asym = max(1.0 + 2.5 * tiltS * dot(er, hAxis), 0.25);
            float rEff = r / sqrt(asym);

            float3 nq = float3(rel.x - er.x * time * uVis * 0.5, hgt * 1.8, rel.z - er.y * time * uVis * 0.5) * 0.9;
            float turb = (r < Rw * 1.2 && hgt < 0.4 * Rw + 1.0) ? warpedFbm(nq) : 0.5;

            float stag = exp(-pow(r / (rj * 1.15), 4.0)) * exp(-hgt / 0.35);
            float delta = 0.3 + 0.12 * rEff;
            float on = smoothstep(0.5 * rj, 1.25 * rj, r);
            float decay = pow(rj / max(rEff, rj), 1.2);
            float reach = 1.0 - smoothstep(0.55 * Rw, Rw, rEff + (turb - 0.5) * Rw * 0.3);
            float wall = on * decay * reach * exp(-hgt / delta) * smoothstep(0.0, 0.05, hgt) * (0.3 + 1.4 * turb * turb);
            float edge = exp(-pow((rEff - 0.75 * Rw) / (0.22 * Rw), 2.0)) * exp(-hgt / (0.3 * Rw)) * smoothstep(0.4, 0.8, turb);

            float3 cStag = float3(1.0, 0.88, 0.95);
            float3 cHot = mix(float3(1.0, 0.72, 0.70), float3(1.0, 0.48, 0.25), clamp(r / (0.5 * Rw), 0.0, 1.0));
            float3 e = cStag * stag * 45.0 + cHot * wall * 9.0 * (0.6 + 0.4 * after) + float3(0.85, 0.55, 0.45) * edge * 1.5;
            if (ringAge < 0.5) {
                float rr = rj + 55.0 * pow(ringAge, 0.7);
                float ring = exp(-pow((r - rr) / (0.6 + rr * 0.08), 2.0)) * exp(-hgt / 0.8) * (1.0 - ringAge / 0.5);
                e += float3(1.0, 0.75, 0.6) * ring * 10.0;
            }
            float sigma = (wall * 0.6 + edge * 0.4 + stag * 0.3) * gf;
            accum += T * e * bright * gf * dt;
            T *= exp(-sigma * dt);
            haze += (wall * 2.0 + stag * 2.0 + edge) * gf * dt;
        }
    }
    o.color = float4(accum, 1.0 - T);
    o.distort = float4(min(haze * 0.25, 1.5), 0.0, 0.0, 0.0);
    return o;
}

// ---------- particles ----------
struct ParticleVOut {
    float4 position [[position]];
    float2 corner;
    float4 color;
    float4 params;
    float3 worldPos;
    float size;
};

vertex ParticleVOut particleVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                   constant FrameUniforms& f [[buffer(1)]],
                                   const device ParticleGPU* parts [[buffer(2)]]) {
    ParticleGPU pp = parts[iid];
    float2 c = float2(float(vid & 1u), float((vid >> 1u) & 1u)) * 2.0 - 1.0;
    float rot = pp.params.y;
    float2 rc = float2(c.x * cos(rot) - c.y * sin(rot), c.x * sin(rot) + c.y * cos(rot));
    float3 right = float3(f.view[0][0], f.view[1][0], f.view[2][0]);
    float3 up = float3(f.view[0][1], f.view[1][1], f.view[2][1]);
    float3 wp = pp.posSize.xyz + (right * rc.x + up * rc.y) * pp.posSize.w;
    ParticleVOut o;
    o.position = f.viewProj * float4(wp, 1.0);
    o.corner = c;
    o.color = pp.color;
    o.params = pp.params;
    o.worldPos = wp;
    o.size = pp.posSize.w;
    return o;
}

fragment float4 particleFragment(ParticleVOut in [[stage_in]],
                                 constant FrameUniforms& f [[buffer(1)]],
                                 depth2d<float> depth [[texture(0)]]) {
    float r = length(in.corner);
    if (r > 1.0) discard_fragment();
    float seed = in.params.z;
    float shape;
    if (in.params.w > 0.5) {
        // billowy puff: noise-eroded disc
        float n = fbm2(in.corner * 1.6 + seed * 37.0, 4);
        shape = smoothstep(1.0, 0.25, r + (n - 0.5) * 0.9);
    } else {
        shape = smoothstep(1.0, 0.0, r);
    }
    float sd = sceneDistance(depth, in.position, f);
    float soft = clamp((sd - length(in.worldPos)) / max(in.size * 0.6, 0.15), 0.0, 1.0);
    float alpha = in.color.a * shape * soft;
    float3 col;
    if (in.params.x > 0.5) {
        // lit: hangar ambient + key light + plume lights (forward-scattered)
        float3 amb = float3(0.45, 0.48, 0.52) * f.sky.w;
        float3 lit = amb + f.lightColor.rgb * f.lightDir.w * 0.25;
        float3 V = normalize(-in.worldPos);
        for (int li = 0; li < 2; li++) {
            float4 pl = li == 0 ? f.plumeLight0 : f.plumeLight1;
            float3 pc = li == 0 ? f.plumeLight0Color.rgb : f.plumeLight1Color.rgb;
            float3 Lv = pl.xyz - in.worldPos;
            float d2 = max(dot(Lv, Lv), 0.5);
            float fwd = 0.6 + 0.8 * pow(max(dot(normalize(Lv), -V), 0.0), 3.0);
            lit += pc * pl.w / d2 * fwd * 0.5;
        }
        col = in.color.rgb * lit * alpha;   // premultiplied
    } else {
        col = in.color.rgb * shape * soft;  // additive emitter (alpha 0)
    }
    return float4(col, alpha);
}
