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
    float haze = 0.0;

    float Re = u.exitPos.w;
    float Rj = u.shape.x;
    float s = max(u.shape.y, 0.3);
    float dstr = u.shape.z;
    float spreadTan = u.shape.w;
    float vac = u.look.x;
    float after = u.look.z;
    float coreLen = u.look.w;
    float L = max(u.axis.w, 1.0);
    float zImp = u.axisFar.w;
    float3 axis = u.axis.xyz;
    float3 bend = u.axisFar.xyz - axis;
    float gf = u.ground.w;
    float flash = u.anim.y;

    if (u.anim.w < 0.5) {
        // ================= free jet =================
        for (int i = 0; i < steps; i++) {
            float t = t0 + (float(i) + jitter) * dt;
            float3 p = rd * t;
            float worldY = p.y + camY;
            if (worldY < 0.0) break;          // the jet terminates at the pad
            float3 q = p - u.exitPos.xyz;
            float z0 = dot(q, axis);
            // far-field lag: centreline bends toward the lagged axis
            float3 qc = q - bend * (max(z0, 0.0) * max(z0, 0.0) / (2.0 * L));
            float z = dot(qc, axis);
            float r = length(qc - axis * z);

            // ignition flash, including inside the nozzle
            if (flash > 0.01) {
                float fl = exp(-(z * z * 1.5 + r * r * 6.0)) * step(r, Re * 1.2);
                accum += float3(1.0, 0.85, 1.0) * fl * flash * 220.0 * dt;
            }
            if (z < 0.0 || z > L) continue;

            // jet boundary: oscillating over/under-expanded column, or vacuum cone
            float Rb = Rj + (Re - Rj) * cos(6.2831853 * z / s) * exp(-z / (3.0 * s)) + z * (0.035 + 0.03 * (1.0 - gf));
            float Rv = Re + z * spreadTan;
            float R = mix(Rb, Rv, vac);
            // column decelerates through the plate shock and bulges just above the pad
            float nearG = smoothstep(zImp - 2.6 * Rj, zImp, z) * gf;
            R *= 1.0 + 2.4 * nearG * nearG;
            R = max(R, 0.05);

            float3 nq = float3(qc.x, z * 0.35 - time * 9.0, qc.z) * 1.6;
            float turb = fbm3(nq, 3);
            float x = r / R + (turb - 0.5) * 0.35 * (0.25 + z / L);
            if (x > 1.25) continue;
            float dens = smoothstep(1.0, 0.45, x);
            float fade = exp(-z / (0.42 * L));

            // supersonic core: blue, brightest near the exit
            float core = exp(-z / coreLen) * exp(-x * x * 5.0);
            // shock diamonds / Mach disks above the pad
            float dia = 0.0;
            for (int k = 0; k < 6; k++) {
                float zk = s * (0.55 + float(k));
                if (zk > zImp - 0.3 && gf > 0.05) break;
                float wz = 0.05 * s + 0.05 + 0.03 * float(k);
                float wr = (k == 0 ? 0.36 : 0.42) * R;
                float dz = (z - zk) / wz;
                dia += exp(-dz * dz - (r / wr) * (r / wr)) * pow(0.7, float(k));
            }
            float rich = u.ground3.w;   // fuel-rich start transient: orange/red flame
            float3 cCore = mix(float3(0.32, 0.42, 1.0), float3(1.0, 0.55, 0.22), rich);
            float3 cOuter = mix(float3(0.42, 0.16, 0.85), float3(0.95, 0.45, 0.30), after * smoothstep(0.55, 1.0, x) * 0.35);
            cOuter = mix(cOuter, float3(1.0, 0.30, 0.08) * 2.5, rich);
            float3 cDia = mix(float3(1.0, 0.80, 0.97), float3(1.0, 0.6, 0.3), rich);
            float3 e = cCore * core * 7.0 + cOuter * dens * fade * 0.55 * (0.6 + 0.8 * turb) + cDia * dia * dstr * 26.0;
            // the impinging column glows hotter where it stagnates
            e += float3(1.0, 0.72, 0.85) * nearG * dens * 3.0;
            accum += e * bright * dt;
            haze += dens * fade * dt;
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
            float t = t0 + (float(i) + jitter) * dt;
            float3 p = rd * t;
            float3 rel = p - u.ground.xyz;
            float hgt = rel.y;
            if (hgt < 0.0) break;
            float r = length(rel.xz);
            float2 er = r > 1e-3 ? rel.xz / r : float2(1.0, 0.0);
            float asym = max(1.0 + 2.5 * tiltS * dot(er, hAxis), 0.25);
            float rEff = r / sqrt(asym);

            // radially advected turbulence
            float3 nq = float3(rel.x - er.x * time * uVis * 0.5, hgt * 1.8, rel.z - er.y * time * uVis * 0.5) * 1.1;
            float turb = fbm3(nq, 3);

            // stagnation disk (bright, high pressure, hot)
            float stag = exp(-pow(r / (rj * 1.1), 4.0)) * exp(-hgt / 0.28);
            // wall jet: thickness δ ≈ 0.25 + 0.11 r, intensity decays with radius
            float delta = 0.25 + 0.11 * rEff;
            float on = smoothstep(0.5 * rj, 1.25 * rj, r);
            float decay = pow(rj / max(rEff, rj), 1.35);
            float reach = 1.0 - smoothstep(0.55 * Rw, Rw, rEff + (turb - 0.5) * Rw * 0.25);
            float wall = on * decay * reach * exp(-hgt / delta) * smoothstep(0.0, 0.04, hgt) * (0.35 + 1.3 * turb * turb);
            // deflected spray lifting at the edge of the wall jet
            float edge = exp(-pow((rEff - 0.75 * Rw) / (0.22 * Rw), 2.0)) * exp(-hgt / (0.25 * Rw)) * smoothstep(0.45, 0.8, turb);

            float3 cStag = float3(1.0, 0.80, 0.90);
            float3 cHot = mix(float3(1.0, 0.62, 0.45), float3(1.0, 0.42, 0.14), clamp(r / (0.5 * Rw), 0.0, 1.0));
            float3 e = cStag * stag * 18.0 + cHot * wall * 4.0 * (0.5 + 0.5 * after) + float3(0.9, 0.5, 0.3) * edge * 0.5;
            // ignition overpressure: brief hot ring racing outward
            if (ringAge < 0.5) {
                float rr = rj + 55.0 * pow(ringAge, 0.7);
                float ring = exp(-pow((r - rr) / (0.6 + rr * 0.08), 2.0)) * exp(-hgt / 0.8) * (1.0 - ringAge / 0.5);
                e += float3(1.0, 0.7, 0.5) * ring * 6.0;
            }
            accum += e * bright * gf * dt;
            haze += (wall * 2.0 + stag * 2.0 + edge) * gf * dt;
        }
    }
    o.color = float4(accum, 0.0);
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
