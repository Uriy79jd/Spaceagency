#include "ShaderCommon.h"
#include "Space.h"

struct PBRVOut {
    float4 position [[position]];
    float3 worldPos;      // camera-relative
    float3 normal;
    float4 uv;
    float4 shadowPos;
    float ao;
    float detail;
    float3 localPos;
};

vertex PBRVOut pbrVertex(VertexIn in [[stage_in]],
                         constant FrameUniforms& f [[buffer(1)]],
                         constant DrawUniforms& d [[buffer(2)]]) {
    PBRVOut o;
    float4 wp = d.model * float4(in.position.xyz, 1.0);
    o.position = f.viewProj * wp;
    o.worldPos = wp.xyz;
    o.normal = normalize((d.normalMatrix * float4(in.normal.xyz, 0.0)).xyz);
    o.uv = in.uv;
    o.shadowPos = f.lightViewProj * wp;
    o.ao = in.position.w;
    o.detail = in.normal.w;
    o.localPos = in.position.xyz;
    return o;
}

// Instanced pad members (Renderer+Pad.swift): the unit member mesh goes through its instance transform into the pad
// frame, then the draw's model (pad → camera-relative). uv is rescaled to metres so the procedural materials tile
// at their real size on members of any length.
vertex PBRVOut pbrVertexInstanced(VertexIn in [[stage_in]],
                                  constant FrameUniforms& f [[buffer(1)]],
                                  constant DrawUniforms& d [[buffer(2)]],
                                  const device PadInstanceXform* inst [[buffer(4)]],
                                  uint iid [[instance_id]]) {
    PBRVOut o;
    PadInstanceXform x = inst[iid];
    float4 lp = x.model * float4(in.position.xyz, 1.0);
    float4 wp = d.model * lp;
    float3 nl = float3x3(x.n0.xyz, x.n1.xyz, x.n2.xyz) * in.normal.xyz;
    o.position = f.viewProj * wp;
    o.worldPos = wp.xyz;
    o.normal = normalize((d.normalMatrix * float4(nl, 0.0)).xyz);
    o.uv = float4(in.uv.x * x.n1.w, in.uv.y * x.n0.w, in.uv.z, in.uv.w);
    o.shadowPos = f.lightViewProj * wp;
    o.ao = in.position.w;
    o.detail = in.normal.w;
    o.localPos = lp.xyz;
    return o;
}

vertex float4 shadowVertexInstanced(VertexIn in [[stage_in]],
                                    constant FrameUniforms& f [[buffer(1)]],
                                    constant DrawUniforms& d [[buffer(2)]],
                                    const device PadInstanceXform* inst [[buffer(4)]],
                                    uint iid [[instance_id]]) {
    return f.lightViewProj * (d.model * (inst[iid].model * float4(in.position.xyz, 1.0)));
}

vertex float4 shadowVertex(VertexIn in [[stage_in]],
                           constant FrameUniforms& f [[buffer(1)]],
                           constant DrawUniforms& d [[buffer(2)]]) {
    return f.lightViewProj * (d.model * float4(in.position.xyz, 1.0));
}

// ---------- BRDF: D_GGX / V_SmithGGXCorrelated / F_Schlick / envBRDFApprox live in ShaderCommon.h (shared with Terrain.metal) ----------

inline float3 perturbNormal(float3 N, float3 p, float h) {
    float3 dpdx = dfdx(p), dpdy = dfdy(p);
    float dhdx = dfdx(h), dhdy = dfdy(h);
    float3 r1 = cross(dpdy, N), r2 = cross(N, dpdx);
    float det = dot(dpdx, r1);
    float3 grad = sign(det) * (dhdx * r1 + dhdy * r2);
    float3 n = abs(det) * N - grad;
    float l = length(n);
    return l > 1e-6 ? n / l : N;
}

constant float2 poisson16[16] = {
    float2(-0.94201624, -0.39906216), float2(0.94558609, -0.76890725), float2(-0.094184101, -0.92938870), float2(0.34495938, 0.29387760),
    float2(-0.91588581, 0.45771432), float2(-0.81544232, -0.87912464), float2(-0.38277543, 0.27676845), float2(0.97484398, 0.75648379),
    float2(0.44323325, -0.97511554), float2(0.53742981, -0.47373420), float2(-0.26496911, -0.41893023), float2(0.79197514, 0.19090188),
    float2(-0.24188840, 0.99706507), float2(-0.81409955, 0.91437590), float2(0.19984126, 0.78641367), float2(0.14383161, -0.14100790)
};

inline float shadowFactor(depth2d<float> sm, float4 sp, float texel, float2 px, int taps) {
    constexpr sampler cmp(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::less_equal);
    float3 p = sp.xyz / sp.w;
    float2 uv = float2(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5);
    if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0 || p.z > 1.0) return 1.0;
    // fixed Poisson disc + hardware bilinear compare: smooth penumbra without a per-pixel rotated dither
    float2x2 rot = float2x2(float2(1.0, 0.0), float2(0.0, 1.0));
    float radius = texel * 1.8;
    float s = 0.0;
    for (int i = 0; i < taps; i++) {
        float2 o = rot * poisson16[i] * radius;
        s += sm.sample_compare(cmp, uv + o, p.z - 0.0012);
    }
    return s / float(taps);
}

inline float3 temperTint(float h) {
    // thin-film oxide colours of heat-tinted steel/Inconel: straw -> bronze -> purple -> blue
    float3 straw = float3(0.86, 0.72, 0.45), bronze = float3(0.70, 0.45, 0.28), purple = float3(0.42, 0.30, 0.48), blue = float3(0.30, 0.40, 0.62);
    float3 c = mix(float3(1.0), straw, smoothstep(0.0, 0.3, h));
    c = mix(c, bronze, smoothstep(0.3, 0.55, h));
    c = mix(c, purple, smoothstep(0.55, 0.8, h));
    c = mix(c, blue, smoothstep(0.8, 1.0, h));
    return c;
}

// "1" decal on the nozzle: box SDFs in (arc length, height) space.
inline float decalOne(float s, float t) {
    float2 p = float2(s, t);
    float stem = max(abs(p.x) - 0.022, abs(p.y) - 0.115);
    float2 q = p - float2(-0.035, 0.09);
    float2 qr = float2(q.x * 0.8 + q.y * 0.6, -q.x * 0.6 + q.y * 0.8);
    float flag = max(abs(qr.x) - 0.04, abs(qr.y) - 0.016);
    float base = max(abs(p.x) - 0.06, abs(p.y + 0.105) - 0.014);
    float dd = min(stem, min(flag, base));
    return dd;
}

struct MaterialSample {
    float aniso;             // 0 isotropic, 1 brushed (highlights stretched across the brushing direction)
    float3 albedo;
    float metallic;
    float rough;
    float3 N;
    float ao;
    float3 emissive;
};

// ---------- cryogenic tank frost (TankFrost.swift → GameEngine+Frost → FrostUniforms, buffer 3) ----------
// What the reference photos show (Starship / Super Heavy fuelling): below each tank's liquid level a smooth, even,
// bright matte-white coat like a fresh coat of paint with a faint sheen, ending in a crisp, nearly straight
// horizontal frost line; bare stainless above, in the ullage rings between tanks, on skirts, intertanks and the nose.
// Only fine natural variation: crystal grain, a few % of thickness / brightness, faint vertical streaks. No patches.
// All noise is in mesh-local 3D space (glued to the part, no UV seam), scaled so streaks run along the axis (+Y).

// The frost coat itself: opac 0..1, aged 0..1 (the wall behind has warmed: a touch greyer, finer sheen), flake 0..1.
inline void frostCoat(thread MaterialSample& m, thread float& h, float3 lp, float opac, float aged, float flake, float strength) {
    if (opac <= 0.001) return;
    float streak = fbm3(lp * float3(2.4, 0.22, 2.4), 3);               // faint vertical growth / runoff streaks
    float body = vnoise3(lp * float3(5.5, 3.0, 5.5));                  // few-cm thickness variation
    float grain = vnoise3(lp * 170.0);                                 // crystal grain
    float glint = smoothstep(0.88, 0.985, vnoise3(lp * 430.0));        // tiny crystal facets catching the light
    float bright = 0.968 + 0.022 * (streak - 0.5) + 0.016 * (body - 0.5) + 0.018 * (grain - 0.5);
    float3 cF = float3(0.905, 0.928, 0.952) * bright;                  // slightly bluish white
    cF = mix(cF, cF * float3(0.95, 0.955, 0.96), clamp(aged, 0.0, 1.0) * 0.55);
    cF *= mix(1.0, 1.02, clamp(strength - 1.0, 0.0, 0.5));             // LH2: thicker, a little brighter rime
    // aero shedding: tiny flakes popping off (cm-scale flecks of bare steel), only while it happens
    if (flake > 0.001) {
        float fk = smoothstep(0.80 - 0.22 * flake, 0.83 - 0.22 * flake, vnoise3(lp * float3(16.0, 11.0, 16.0) + 5.1));
        opac *= 1.0 - 0.9 * fk * flake;
    }
    m.albedo = mix(m.albedo, cF, opac);
    m.metallic = mix(m.metallic, 0.0, opac);
    m.rough = mix(m.rough, 0.58 + 0.08 * (grain - 0.5) - 0.16 * glint - 0.06 * aged, opac);
    m.aniso *= 1.0 - opac;
    // the coat buries the steel's brushing and weld micro-relief (welds stay as soft ridges: they are geometry), then
    // adds its own crystal relief and a slight step at its edge
    h = mix(h, 0.0, opac * 0.85) + opac * (0.0003 * (grain - 0.5) + 0.0007 * (body - 0.5) + 0.0010);
}

// Coverage of every tank of this draw and the damp band, then the coat.
inline void applyTankFrost(thread MaterialSample& m, thread float& h, float3 lp, constant FrostUniforms& fr) {
    int count = int(fr.info.x + 0.5);
    if (count <= 0) return;
    float s = dot(lp, fr.axis.xyz) + fr.axis.w;
    float w = max(0.006, fwidth(s) * 0.75);                            // crisp, but antialiased at any distance
    // ragged edge: a few mm–cm of crystal fringe on a faint broad waviness (the line stays nearly straight)
    float rag = (vnoise3(lp * float3(9.0, 3.0, 9.0) + fr.info.y) - 0.5) * 0.030
              + (vnoise3(lp * float3(43.0, 15.0, 43.0)) - 0.5) * 0.012
              + (vnoise3(lp * float3(0.8, 0.3, 0.8) + 3.7) - 0.5) * 0.040;
    float opac = 0.0, aged = 0.0, flake = 0.0, damp = 0.0, strength = 1.0;
    for (int i = 0; i < FROST_MAX_TANKS; i++) {
        if (i >= count) break;
        FrostTank t = fr.tanks[i];
        if (t.range.z <= 0.001) continue;
        if (s < t.range.x - 0.2 || s > t.range.y + 0.05) continue;
        float line = t.lines.x + rag;
        float c = 1.0 - smoothstep(-w, w, s - line);
        // wetted now under the (tilted, sloshing) free surface: may frost a little above the history line
        float dl = t.plane.w - dot(t.plane.xyz, lp);                   // > 0 below the liquid surface
        float under = smoothstep(-w, w, dl + 0.5 * rag) * (1.0 - smoothstep(-w, w, s - (t.lines.x + t.state.y + rag)));
        c = max(c, under * step(0.002, t.range.w) * step(t.range.x, t.lines.x));
        // only on the tank's own wall: a few cm of conduction fringe into the skirt below, never above its top
        c *= smoothstep(t.range.x - 0.05 - abs(rag), t.range.x + 0.01, s);
        c *= 1.0 - smoothstep(t.range.y - 0.004, t.range.y + 0.015, s + 0.3 * rag);
        // thinning band between the opaque top and the frost line (frost sublimating / melting off a warming wall)
        float thin = smoothstep(t.lines.y, max(t.lines.x, t.lines.y + 0.01), s);
        float body = vnoise3(lp * float3(6.0, 2.0, 6.0) + 1.3);
        float o = c * (1.0 - thin * (0.55 + 0.3 * (body - 0.5)));
        o *= mix(0.92, 1.0, clamp(t.state.w * 2.0, 0.0, 1.0));         // very young frost: a hair translucent
        if (o > opac) {
            opac = o;
            aged = smoothstep(t.state.z - 0.4, t.state.z + 0.4, s);
            flake = t.state.x * aged;
            strength = t.range.z;
        }
        // damp band where frost melted off: darker, glossier steel with a few run-down streaks
        float dz = step(line, s) * (1.0 - smoothstep(-w, w, s - (t.lines.z + rag))) * t.lines.w;
        damp = max(damp, dz);
    }
    if (damp > 0.001) {
        float run = smoothstep(0.55, 0.85, vnoise3(lp * float3(16.0, 0.9, 16.0) + 2.2));
        m.albedo *= mix(1.0, 0.80 - 0.06 * run, damp);
        m.rough = mix(m.rough, m.rough * (0.45 - 0.15 * run), damp);
        m.aniso *= 1.0 - 0.6 * damp;
    }
    frostCoat(m, h, lp, clamp(opac, 0.0, 1.0), aged, flake, strength);
}

fragment float4 pbrFragment(PBRVOut in [[stage_in]],
                            constant FrameUniforms& f [[buffer(1)]],
                            constant DrawUniforms& d [[buffer(2)]],
                            constant FrostUniforms& fr [[buffer(3)]],
                            depth2d<float> shadowMap [[texture(0)]],
                            texturecube<float> envMap [[texture(1)]],
                            texture2d<float> detailTex [[texture(2)]],
                            texture2d<float> padDiff [[texture(3)]],
                            texture2d<float> padNor [[texture(4)]],
                            texture2d<float> padArm [[texture(5)]]) {
    constexpr sampler envS(filter::linear, mip_filter::linear);
    constexpr sampler detS(filter::linear, mip_filter::linear, address::repeat);
    // flat site meshes fade out (screen-door dither) as the camera climbs onto the round Earth
    if (d.extra.x < -0.5 && f.earthMisc.x < 0.999) {
        if (ign(in.position.xy) >= f.earthMisc.x) discard_fragment();
    }
    float3 V = normalize(-in.worldPos);
    float3 Ng = normalize(in.normal);
    float3 wpAbs = in.worldPos + f.cameraWorld.xyz;
    int kind = int(d.params.z + 0.5);

    MaterialSample m;
    m.aniso = 0.0;
    m.albedo = d.baseColor.rgb;
    m.metallic = d.params.x;
    m.rough = d.params.y;
    m.N = Ng;
    m.ao = in.ao;
    m.emissive = float3(0.0);

    float h = 0.0;           // bump height (metres-ish)
    bool mapN = false;       // a normal-mapped material (pad concrete) sets its final normal directly
    float3 mapNrm = Ng;
    float2 uv = in.uv.xy;

    if (kind == 1) {
        // ---- concrete pad ----
        float2 p = wpAbs.xz;
        float n1 = fbm2(p * 0.35, 4);
        float n2 = fbm2(p * 3.1, 3);
        float n3 = vnoise2(p * 24.0);
        m.albedo *= 0.82 + 0.28 * n1 + 0.10 * (n2 - 0.5);
        m.rough = clamp(m.rough + 0.12 * (n2 - 0.5) - 0.15 * smoothstep(0.55, 0.75, n1), 0.35, 1.0);
        // saw-cut expansion joints every 5 m
        float2 g = abs(fract(p / 5.0 + 0.5) - 0.5) * 5.0;
        float joint = 1.0 - smoothstep(0.006, 0.018, min(g.x, g.y));
        m.albedo *= 1.0 - 0.55 * joint;
        m.ao *= 1.0 - 0.5 * joint;
        h = -joint * 0.01 + (n3 - 0.5) * 0.0015 + (n2 - 0.5) * 0.002;
        // procedural detail map: crack network (more cracking / spalling in the blast zone), grain
        float4 dt = detailTex.sample(detS, p * 0.07);
        float4 dg = detailTex.sample(detS, p * 0.9);
        float blast = 1.0 - smoothstep(4.0, 14.0, length(p - f.pad.xy));
        float crack = dt.g * (0.55 + 0.45 * blast);
        m.albedo *= (1.0 - 0.45 * crack) * (0.9 + 0.2 * dg.a);
        m.rough = clamp(m.rough + 0.1 * (dg.a - 0.5) + 0.1 * crack, 0.3, 1.0);
        m.ao *= 1.0 - 0.35 * crack;
        h += -crack * 0.006 + (dg.a - 0.5) * 0.0015;
        // tyre / oil stains
        float stain = smoothstep(0.62, 0.8, fbm2(p * 0.12 + 7.3, 3));
        m.albedo *= 1.0 - 0.25 * stain;
        m.rough = mix(m.rough, 0.45, stain * 0.6);
        // scorch and soot from the engine, plus live heat glow at the impingement zone
        float rr = length(p - f.pad.xy);
        float rs = max(f.pad2.x, 0.6);
        float scorchR = max(f.pad2.y * 0.45, 3.0);
        float scorch = f.pad.w * (1.0 - smoothstep(rs * 0.4, scorchR, rr + (n1 - 0.5) * 2.0));
        m.albedo = mix(m.albedo, float3(0.035, 0.032, 0.03), clamp(scorch, 0.0, 0.92));
        m.rough = mix(m.rough, 0.95, scorch * 0.6);
        float hot = 1.0 - smoothstep(rs * 0.3, rs * 1.6, rr + (n2 - 0.5) * 0.6);
        float padT = 293.0 + (f.pad.z - 293.0) * hot;
        m.emissive += blackbodyColor(padT) * glowIntensity(padT) * (0.6 + 0.4 * n2);
    } else if (kind == 2) {
        // ---- matte coated nozzle: wear, roughness variation, weld seams, decal, heat ----
        float3 lp = in.localPos;
        float n1 = fbm3(lp * 3.0, 4);
        float n2 = fbm3(lp * 22.0, 3);
        m.rough = clamp(m.rough + 0.14 * (n1 - 0.5) + 0.06 * (n2 - 0.5), 0.35, 0.9);
        // scuffs: worn coating shows lighter, smoother material
        float wear = smoothstep(0.62, 0.78, fbm3(lp * 6.0 + 2.0, 4)) * 0.6 + smoothstep(0.75, 0.9, n2) * 0.25;
        m.albedo = mix(m.albedo, float3(0.075, 0.072, 0.07), wear);
        m.rough = mix(m.rough, 0.42, wear * 0.7);
        // copper/bronze heat discoloration near the throat region (fired hardware)
        float heatZone = smoothstep(-2.25, -1.62, lp.y) * (1.0 - smoothstep(-1.62, -1.5, lp.y));
        m.albedo = mix(m.albedo, float3(0.16, 0.085, 0.05), heatZone * (0.35 + 0.4 * n1));
        m.metallic = mix(m.metallic, 0.45, heatZone * 0.5);
        // blue-gold heat discoloration of the bare alloy under the burnt coating (straw → bronze → purple → blue
        // going down the bell), streaky along the flow
        float4 dn = detailTex.sample(detS, float2(in.uv.x * 0.6, lp.y * 0.25));
        float tintH = clamp((-1.9 - lp.y) / 1.15 + 0.25 * (dn.b - 0.5), 0.0, 1.0);
        float bare = smoothstep(0.35, 0.65, dn.b + 0.35 * (1.0 - smoothstep(-2.0, -2.8, lp.y))) * step(lp.y, -1.9);
        float3 tint = float3(0.62, 0.60, 0.56) * temperTint(tintH);
        m.albedo = mix(m.albedo, tint, bare * 0.85);
        m.metallic = mix(m.metallic, 0.9, bare);
        m.rough = mix(m.rough, 0.32 + 0.1 * dn.r, bare);
        m.aniso = bare * 0.6;
        // circumferential weld seams on the bell
        float v = lp.y;
        float seam = 0.0;
        seam = max(seam, 1.0 - smoothstep(0.0, 0.006, abs(v + 2.02)));
        seam = max(seam, 1.0 - smoothstep(0.0, 0.006, abs(v + 2.55)));
        seam = max(seam, 1.0 - smoothstep(0.0, 0.005, abs(v + 1.66)));
        h += seam * 0.0025 + (n2 - 0.5) * 0.0006;
        m.albedo = mix(m.albedo, float3(0.06, 0.058, 0.055), seam * 0.6);
        // white "1" decal (front, slightly right of centre)
        if (in.uv.w > 0.5) {
            float r = length(lp.xz);
            float ang = atan2(lp.x, lp.z);
            float s = (ang - 0.27) * r;
            float t = lp.y + 2.12;
            float dd = decalOne(s, t);
            float aa = fwidth(dd) + 1e-4;
            float paint = (1.0 - smoothstep(-aa, aa, dd)) * (1.0 - 0.35 * smoothstep(0.7, 0.85, n2));
            m.albedo = mix(m.albedo, float3(0.80, 0.80, 0.78), paint);
            m.rough = mix(m.rough, 0.5, paint);
            h += paint * 0.0003;
        }
        // live blackbody glow of the nozzle wall
        float tW = 293.0 + (d.emissive.w - 293.0) * in.uv.z;
        m.emissive += blackbodyColor(tW) * glowIntensity(tW);
    } else if (kind == 4) {
        // ---- corrugated wall cladding: panel seams, laps, streaking ----
        float x = uv.x, y = in.uv.w > 1.5 ? wpAbs.y : uv.y;     // Mega Bay cladding is drawn y-scaled: use world y
        float panel = abs(fract(x / 1.0) - 0.5);
        float seam = 1.0 - smoothstep(0.485, 0.5, panel);
        float lap = 1.0 - smoothstep(0.0, 0.015, abs(fract(y / 3.6) - 0.5) - 0.48);
        float streak = fbm2(float2(x * 3.0, y * 0.15), 4);
        float dirt = smoothstep(0.0, 4.0, 4.0 - y) * 0.35;
        m.albedo *= (0.86 + 0.18 * streak) * (1.0 - dirt) * (1.0 - 0.15 * (1.0 - seam));
        m.rough = clamp(m.rough + 0.18 * (streak - 0.5) + dirt * 0.3, 0.2, 0.9);
        m.ao *= mix(0.75, 1.0, in.detail);
        h += lap * 0.004;
        // screw heads along laps
        float2 sc = float2(fract(x / 0.2), fract(y / 3.6 + 0.5));
        float screw = 1.0 - smoothstep(0.0, 0.25, length((sc - 0.5) * float2(0.2, 3.6) * 8.0));
        h += screw * 0.003 * lap;
    } else if (kind == 5) {
        // ---- brushed / machined metal: circumferential brushing, roughness variation, temper tint ----
        float3 lp = in.localPos;
        float brush = detailTex.sample(detS, float2(uv.x * 0.8, uv.y * 3.0)).r;
        float n1 = detailTex.sample(detS, lp.xz * 0.7 + lp.y * 0.31).b;
        m.aniso = 1.0;
        m.rough = clamp(m.rough + 0.08 * (brush - 0.5) + 0.08 * (n1 - 0.5), 0.05, 0.95);
        h += (brush - 0.5) * 0.0002;
        float heat = in.uv.z;
        if (heat > 0.01) m.albedo *= mix(float3(1.0), temperTint(clamp(heat * 1.2 + 0.2 * (n1 - 0.5), 0.0, 1.0)), 0.55);
        float tW = 293.0 + (d.emissive.w - 293.0) * heat * 0.6;
        m.emissive += blackbodyColor(tW) * glowIntensity(tW);
        m.ao *= 0.85 + 0.15 * n1;
    } else if (kind == 6) {
        // ---- painted steel: grime near the base, chips exposing bare metal ----
        float3 p = wpAbs;
        float n1 = fbm3(p * 2.0, 4);
        float chips = smoothstep(0.74, 0.8, fbm3(p * 9.0, 3));
        float grime = (1.0 - smoothstep(0.0, 2.5, p.y)) * 0.5 + 0.15 * n1;
        m.albedo *= 1.0 - grime * 0.6;
        m.albedo = mix(m.albedo, float3(0.35, 0.34, 0.33), chips);
        m.metallic = mix(m.metallic, 1.0, chips);
        m.rough = clamp(m.rough + 0.2 * (n1 - 0.5) - chips * 0.1, 0.2, 0.95);
        h += -chips * 0.0008;
        // soot near the plume
        float sootR = length(p.xz - f.pad.xy);
        m.albedo *= 1.0 - f.pad.w * 0.7 * (1.0 - smoothstep(0.0, 6.0, p.y)) * (1.0 - smoothstep(2.0, 5.0, sootR));
    } else if (kind == 3) {
        m.emissive = d.emissive.rgb;
    } else if (kind == 9) {
        // ---- nozzle liner: dark copper/Inconel when cold, saturated white-hot glow while firing ----
        float3 lp = in.localPos;
        float n1 = fbm3(lp * 6.0, 3);
        m.albedo *= 0.85 + 0.3 * n1;
        float tW = 293.0 + (d.emissive.w - 293.0) * in.uv.z;
        m.emissive += blackbodyColor(tW) * glowIntensity(tW);
        float lit = d.extra.y;   // combustion brightness
        // deeper inside (toward the throat) is hotter; slightly warm white
        // strong gradient so the bell reads as a hollow cavity: warm, dimmer wall near the exit lip,
        // blinding white toward the throat; fine circumferential cooling-channel streaks
        float depthIn = clamp((lp.y + 3.1) / 1.6, 0.0, 1.0);
        // flight engines (scaled Raptor / RVac): extra.z = liner exit y, extra.w = throat-end y (mesh-local)
        if (d.extra.w < -0.01) depthIn = clamp((lp.y - d.extra.z) / (d.extra.w - d.extra.z), 0.0, 1.0);
        float chan = 0.88 + 0.12 * sin(atan2(lp.x, lp.z) * 180.0);
        float3 cWall = mix(float3(1.0, 0.70, 0.45), float3(1.0, 0.97, 0.94), smoothstep(0.0, 0.7, depthIn));
        // propellant (DrawUniforms.baseColor.w = 1 + EngineLook.propellantCode; 1 = methalox = unchanged):
        // kerolox flame lights the bell warmer yellow-orange, hydrolox a cooler blue-white
        float pcode = d.baseColor.w - 1.0;
        float pk = clamp(1.0 - abs(pcode - 1.0), 0.0, 1.0);
        float ph = clamp(1.0 - abs(pcode - 2.0), 0.0, 1.0);
        cWall = mix(cWall, mix(float3(1.0, 0.62, 0.30), float3(1.0, 0.88, 0.62), smoothstep(0.0, 0.7, depthIn)), pk);
        cWall = mix(cWall, mix(float3(0.80, 0.86, 1.0), float3(0.95, 0.97, 1.0), smoothstep(0.0, 0.7, depthIn)), ph);
        m.emissive += cWall * lit * (14.0 + 300.0 * pow(depthIn, 2.4)) * mix(chan, 1.0, depthIn);
        m.albedo *= 1.0 - 0.8 * clamp(lit, 0.0, 1.0);       // emissive dominates while lit
    } else if (kind == 11) {
        // ---- cryogenic run tank / TV-1 tank / pad cryo lines: brushed stainless under a solid frost coat ----
        float3 p = wpAbs;
        float3 lp = in.localPos;
        // circumferential brushing (streaks along u = arc length), weld seams: rings every 1.8 m, vertical every ~3.5 m
        float4 dtk = detailTex.sample(detS, float2(in.uv.x * 0.35, in.uv.y * 0.12));
        float brush = dtk.r;
        m.rough = clamp(m.rough + 0.10 * (brush - 0.5) + 0.06 * (dtk.b - 0.5), 0.12, 0.5);
        m.aniso = 1.0;
        float ringD = abs(fract(lp.y / 1.8 + 0.5) - 0.5) * 1.8;
        float vertD = abs(fract(in.uv.x / 3.53 + 0.5) - 0.5) * 3.53;
        float seamD = min(ringD, vertD);
        float bead = 1.0 - smoothstep(0.004, 0.012, seamD);
        float heatAff = 1.0 - smoothstep(0.01, 0.045, seamD);
        m.albedo *= mix(float3(1.0), temperTint(0.25 + 0.4 * dtk.a), heatAff * 0.5);
        m.rough = mix(m.rough, 0.45, bead);
        h += bead * 0.0015 * (1.0 - seamD / 0.012);
        bool vehicle = d.extra.z > 0.5;
        if (int(fr.info.x + 0.5) == 0) {
            // no tank description bound: the stand run tank (always full of LOX, crisp line 1 m under its top on the
            // 41 m deck, TestSiteMesh.deckTop) and the pad's cryo lines (frosted all over): the same solid coat
            float sT = p.y - 41.0;
            bool standTank = !vehicle && sT > -0.5 && sT < 15.5;
            float rag = (vnoise3(lp * float3(9.0, 3.0, 9.0)) - 0.5) * 0.03 + (vnoise3(lp * float3(0.8, 0.3, 0.8)) - 0.5) * 0.04;
            float w = max(0.006, fwidth(sT) * 0.75);
            float cov = standTank ? 1.0 - smoothstep(-w, w, sT - (13.6 + rag)) : 1.0;
            if (vehicle) cov = clamp(d.extra.w, 0.0, 1.0);
            frostCoat(m, h, lp, cov, 0.0, 0.0, 1.0);
        }
    } else if (kind == 14) {
        // ---- builder tank skin: brushed stainless (frost in flight: applyTankFrost, per-tank liquid levels) ----
        float3 lp = in.localPos;
        float brush = detailTex.sample(detS, float2(uv.x * 0.8, uv.y * 3.0)).r;
        float n1 = detailTex.sample(detS, lp.xz * 0.7 + lp.y * 0.31).b;
        m.aniso = 1.0;
        m.rough = clamp(m.rough + 0.08 * (brush - 0.5) + 0.08 * (n1 - 0.5), 0.05, 0.95);
        h += (brush - 0.5) * 0.0002;
        // flight frost: applyTankFrost below (FrostUniforms, liquid levels per tank)
    } else if (kind == 12) {
        // ---- flowing trench water: scrolling ripples along +X, foam where the plume hits it ----
        float2 p = wpAbs.xz;
        float t = f.sky.z;
        float h1 = fbm2(float2(p.x * 0.9 - t * 2.4, p.y * 1.6), 3);
        float h2 = vnoise2(float2(p.x * 3.1 - t * 3.6, p.y * 4.0 + t * 0.4));
        h = (h1 - 0.5) * 0.05 + (h2 - 0.5) * 0.015;
        float boil = f.pad2.z * (1.0 - smoothstep(1.5, 9.0, length(p - f.pad.xy)));
        float foam = clamp(smoothstep(0.55, 0.8, h1 + 0.3 * h2) * 0.35 + boil * (0.6 + 0.4 * h2), 0.0, 1.0);
        h += boil * (h2 - 0.5) * 0.08;
        m.albedo = mix(m.albedo, float3(0.85, 0.87, 0.88), foam);
        m.rough = mix(0.04, 0.6, foam);
        m.metallic = 0.0;
    } else if (kind == 13) {
        // ---- landing zone: concrete with a painted target (ring, centre ring, cross) + scorch ----
        float2 p = wpAbs.xz;
        float2 q = p - float2(-400.0, -300.0);            // TV1Site.landingZone
        float r = length(q);
        float n1 = fbm2(p * 0.35, 4);
        float n2 = fbm2(p * 3.1, 3);
        m.albedo *= 0.82 + 0.28 * n1 + 0.1 * (n2 - 0.5);
        float4 dt = detailTex.sample(detS, p * 0.07);
        m.albedo *= 1.0 - 0.4 * dt.g;
        h -= dt.g * 0.004;
        float ring = smoothstep(0.03, 0.0, abs(r - 9.2) - 0.3) + smoothstep(0.03, 0.0, abs(r - 2.6) - 0.18);
        float crossMark = smoothstep(0.03, 0.0, min(abs(q.x), abs(q.y)) - 0.18) * step(r, 6.5) * step(3.2, r);
        float paint = clamp(ring + crossMark, 0.0, 1.0) * (1.0 - 0.35 * smoothstep(0.6, 0.8, n2));
        m.albedo = mix(m.albedo, float3(0.86, 0.86, 0.84), paint);
        m.rough = mix(m.rough, 0.55, paint);
        float rr = length(p - f.pad.xy);
        float scorch = f.pad.w * (1.0 - smoothstep(1.0, 7.0, rr + (n1 - 0.5) * 2.0));
        m.albedo = mix(m.albedo, float3(0.04, 0.035, 0.03), clamp(scorch, 0.0, 0.9));
    } else if (kind == 7) {
        // ---- ploughed field: furrows (faded with distance to avoid aliasing), clods, moisture patches ----
        float2 p = wpAbs.xz;
        float fw = fwidth(p.y);
        float furrowAmp = 1.0 - smoothstep(0.08, 0.35, fw);
        float fr = sin(p.y * 6.2831853 / 0.9 + vnoise2(p * 0.05) * 3.0);
        float n1 = fbm2(p * 0.02, 4);
        float n2 = fbm2(p * 1.7, 3);
        float clods = vnoise2(p * 9.0);
        m.albedo *= (0.82 + 0.3 * n1) * (1.0 + 0.12 * fr * furrowAmp) * (0.92 + 0.16 * n2);
        m.albedo = mix(m.albedo, m.albedo * float3(0.75, 0.72, 0.7), smoothstep(0.55, 0.75, n1)); // damp patches
        m.rough = clamp(0.92 + 0.06 * (n2 - 0.5), 0.8, 1.0);
        h = (fr * 0.035 + (clods - 0.5) * 0.01) * furrowAmp;
        m.ao *= 1.0 - 0.25 * furrowAmp * (0.5 - 0.5 * fr);
        // beyond the ploughed ring: dry Texas grassland floor (instanced blades sit on top near the stand)
        float rr = length(p);
        float grassMix = smoothstep(28.0, 34.0, rr + (n1 - 0.5) * 10.0);
        float3 dry = mix(float3(0.34, 0.31, 0.17), float3(0.40, 0.37, 0.22), n2) * (0.85 + 0.3 * n1);
        m.albedo = mix(m.albedo, dry, grassMix);
        h *= 1.0 - grassMix;
        m.rough = mix(m.rough, 0.9, grassMix);
    } else if (kind == 8) {
        // ---- weathered structural concrete: vertical rain streaks, rust bleed, orange marker bands, form lines ----
        float3 p = wpAbs;
        float horiz = p.x + p.z;
        float streak = fbm2(float2(horiz * 2.2, p.y * 0.12), 4);
        float stain = smoothstep(0.55, 0.8, fbm2(float2(horiz * 0.6, p.y * 0.35) + 3.1, 4));
        float n2 = fbm3(p * 3.0, 3);
        m.albedo *= (0.78 + 0.32 * streak) * (0.9 + 0.2 * n2);
        m.albedo = mix(m.albedo, float3(0.33, 0.22, 0.15), stain * 0.55);
        // painted orange/red marker bands on the legs (as on the McGregor stands), chipped
        float band = step(0.5, fract(p.y / 1.6)) * step(fract(p.y / 9.6), 0.5) * step(p.y, 36.0);
        float chip = smoothstep(0.55, 0.65, n2);
        m.albedo = mix(m.albedo, float3(0.55, 0.20, 0.08), band * 0.55 * (1.0 - chip) * step(6.8, abs(p.x)));
        float form = 1.0 - smoothstep(0.0, 0.02, abs(fract(p.y / 1.2) - 0.5) - 0.48);
        h = form * 0.004 + (n2 - 0.5) * 0.004;
        m.rough = clamp(m.rough + 0.1 * (streak - 0.5), 0.6, 1.0);
        m.ao *= 0.85 + 0.15 * streak;
        float lc = detailTex.sample(detS, float2(horiz, p.y) * 0.11).g;
        m.albedo *= 1.0 - 0.4 * lc;
        h -= lc * 0.004;
    } else if (kind == 15 || kind == 17) {
        // ---- weathered hot-dip galvanized steel (launch tower lattice, deck, gratings): spangle, zinc patina
        //      washes, rust runs from the bolted nodes, darker where the exhaust / salt air stains it ----
        if (kind == 17) {
            // far impostor of the lattice: four face quads, members rebuilt procedurally (uv.x across 0…w, uv.y up,
            // uv.z face width, uv.w bay height); everything between them is discarded (alpha test)
            float w = max(in.uv.z, 1.0), bayH = max(in.uv.w, 1.0);
            float u = in.uv.x, v = in.uv.y;
            float fpx = max(fwidth(u), 0.02) * 0.8;
            float colM = step(min(u, w - u), 1.1 + fpx);
            float t = fract((v - 0.6) / bayH);
            float girt = step(min(t, 1.0 - t) * bayH, 0.32 + fpx) + step(abs(t - 0.5) * bayH, 0.24 + fpx);
            float s1 = u / w;
            float diag = step(min(abs(s1 - t), abs(s1 - (1.0 - t))) * w, 0.36 + fpx * 1.5);
            if (colM + girt + diag < 0.5) discard_fragment();
        }
        float3 p = wpAbs;
        float span = vnoise2(float2(uv.x * 9.0, uv.y * 9.0) + p.xz * 0.3);
        float patina = fbm2(float2(p.x + p.z, p.y * 0.35) * 0.6, 4);
        float runs = fbm2(float2((p.x + p.z) * 3.1, p.y * 0.18), 3);
        m.albedo *= 0.86 + 0.22 * span;
        m.albedo = mix(m.albedo, float3(0.74, 0.75, 0.74), smoothstep(0.55, 0.8, patina) * 0.45);    // white zinc bloom
        float rust = smoothstep(0.68, 0.86, runs) * (0.4 + 0.6 * smoothstep(0.5, 0.8, patina));
        m.albedo = mix(m.albedo, float3(0.36, 0.20, 0.10), rust * 0.55);
        m.metallic = mix(m.metallic, 0.2, rust * 0.8 + smoothstep(0.55, 0.8, patina) * 0.4);
        m.rough = clamp(m.rough + 0.18 * (patina - 0.5) + 0.25 * rust, 0.25, 0.9);
        h += (span - 0.5) * 0.0008;
    } else if (kind == 16) {
        // ---- pad concrete: Poly Haven brushed_concrete_2 (CC0, 2.5 m tile; work/polyhaven/MANIFEST.md), planar
        //      projected on the dominant axis, tinted per part (baseColor / its neutral grey), formwork panel seams on
        //      walls, deluge wetness (extra.z), soot / scorch from the plume ----
        float3 p = wpAbs;
        float3 an = abs(Ng);
        float2 tuv; float3 T; float3 B;
        if (an.y > an.x && an.y > an.z) { tuv = p.xz; T = float3(1, 0, 0); B = float3(0, 0, Ng.y > 0.0 ? -1.0 : 1.0); }
        else if (an.x > an.z) { tuv = float2(p.z, p.y); T = float3(0, 0, Ng.x > 0.0 ? -1.0 : 1.0); B = float3(0, 1, 0); }
        else { tuv = float2(p.x, p.y); T = float3(Ng.z > 0.0 ? 1.0 : -1.0, 0, 0); B = float3(0, 1, 0); }
        tuv /= 2.5;
        constexpr sampler texS(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));
        float3 dif = padDiff.sample(texS, tuv).rgb;
        float3 arm = padArm.sample(texS, tuv).rgb;
        float3 nt = padNor.sample(texS, tuv).xyz * 2.0 - 1.0;
        // macro variation so the 2.5 m tile never reads as a repeat
        float mac = fbm2(p.xz * 0.045 + p.y * 0.03, 3);
        m.albedo = dif * (d.baseColor.rgb / 0.55) * (0.86 + 0.28 * mac);
        m.ao *= mix(1.0, arm.r, 0.8);
        m.rough = clamp(arm.g * (m.rough / 0.82), 0.3, 1.0);
        m.metallic = 0.0;
        float3 Nt = normalize(T * nt.x + B * nt.y + Ng * max(nt.z, 0.2));
        float3 Ng2 = normalize(mix(Ng, Nt, 0.85));
        // precast panel seams on the walls (4 m × 2.5 m), saw cuts on slabs every 5 m
        if (an.y < 0.6) {
            float sx = abs(fract((tuv.x * 2.5) / 4.0 + 0.5) - 0.5) * 4.0;
            float sy = abs(fract((p.y + 10.0) / 2.5 + 0.5) - 0.5) * 2.5;
            float seam = 1.0 - smoothstep(0.008, 0.02, min(sx, sy));
            m.albedo *= 1.0 - 0.45 * seam; m.ao *= 1.0 - 0.4 * seam;
            float streak = fbm2(float2((p.x + p.z) * 1.7, p.y * 0.15), 3);
            m.albedo *= 0.88 + 0.2 * streak;                                      // rain / deluge streaks
        } else {
            float2 g = abs(fract(p.xz / 5.0 + 0.5) - 0.5) * 5.0;
            float joint = 1.0 - smoothstep(0.006, 0.018, min(g.x, g.y));
            m.albedo *= 1.0 - 0.5 * joint; m.ao *= 1.0 - 0.45 * joint;
        }
        // soot from the exhaust around the heat centre (the deflector / trench in the TSR) + live heat glow
        float rr = length(p.xz - f.pad.xy);
        float scorch = f.pad.w * (1.0 - smoothstep(6.0, 40.0, rr + (mac - 0.5) * 12.0));
        m.albedo = mix(m.albedo, float3(0.05, 0.045, 0.04), clamp(scorch, 0.0, 0.85));
        // deluge wetness: darker, glossy, puddles on flat ground; dries in patches
        float wet = clamp(d.extra.z, 0.0, 1.0) * smoothstep(0.25, 0.6, fbm2(p.xz * 0.08, 3) + d.extra.z * 0.6);
        float pud = wet * smoothstep(0.55, 0.75, fbm2(p.xz * 0.21 + 3.7, 3)) * smoothstep(0.85, 0.98, Ng.y);
        m.albedo *= mix(1.0, 0.52, wet);
        m.rough = mix(m.rough, 0.18, wet * 0.85);
        m.rough = mix(m.rough, 0.04, pud);
        Ng2 = normalize(mix(Ng2, Ng, pud));
        mapNrm = Ng2; mapN = true;
    } else if (kind == 18) {
        // ---- water-cooled deflector steel (ribs, manifold): dark heat-tinted steel, streaked along the flow (x),
        //      mineral scale, wet sheen while the deluge runs (extra.z) ----
        float3 p = wpAbs;
        float streak = fbm2(float2(p.x * 0.25, (p.z + p.y) * 7.0), 4);
        float scale = smoothstep(0.6, 0.85, fbm2(p.xz * 0.6 + p.y * 0.3, 3));
        m.albedo *= mix(float3(1.0), temperTint(0.35 + 0.5 * streak), 0.55);
        m.albedo *= 0.75 + 0.35 * streak;
        m.albedo = mix(m.albedo, float3(0.55, 0.53, 0.48), scale * 0.35);
        m.rough = clamp(m.rough + 0.2 * (streak - 0.5) + 0.25 * scale, 0.2, 0.85);
        float wet = clamp(d.extra.z, 0.0, 1.0);
        m.albedo *= mix(1.0, 0.7, wet);
        m.rough = mix(m.rough, 0.1, wet * 0.8);
        float rr = length(p.xz - f.pad.xy);
        float hot = f.pad.w * (1.0 - smoothstep(4.0, 30.0, rr));
        m.albedo = mix(m.albedo, float3(0.06, 0.05, 0.045), hot * 0.6);
        h += (streak - 0.5) * 0.001;
    } else if (kind == 19) {
        // ---- Pot's pressure suit: woven white fabric, sewn seams in bands, soft folds, a little dust low down ----
        float3 lp = in.localPos;
        float weave = vnoise3(lp * float3(900.0, 900.0, 900.0)) - 0.5;
        float folds = fbm3(lp * float3(7.0, 11.0, 7.0) + 2.0, 3) - 0.5;
        float band = abs(fract(lp.y * 9.0 + 0.5 * vnoise3(lp * 3.0)) - 0.5);
        float seam = 1.0 - smoothstep(0.0, 0.035, band);
        m.albedo *= 0.94 + 0.08 * folds - 0.10 * seam;
        m.rough = clamp(m.rough + 0.08 * weave, 0.5, 0.95);
        h += folds * 0.006 + weave * 0.0002 - seam * 0.0012;
    } else if (kind == 20) {
        // ---- Pot's shell: scutes (cellular plates) with dark sutures, concentric growth rings, olive-brown with
        //      lighter amber centres, waxy sheen ----
        float3 lp = in.localPos;
        float3 q = lp * float3(7.5, 6.5, 9.0);
        float3 qi = floor(q), qf = fract(q);
        float f1 = 8.0, f2 = 8.0;
        float3 cellC = float3(0.0);
        for (int z = -1; z <= 1; z++) {
            for (int y = -1; y <= 1; y++) {
                for (int x = -1; x <= 1; x++) {
                    float3 g = float3(float(x), float(y), float(z));
                    float3 o = float3(hash31(qi + g), hash31(qi + g + 19.19), hash31(qi + g + 47.47)) * 0.8 + 0.1;
                    float3 r = g + o - qf;
                    float dd = dot(r, r);
                    if (dd < f1) { f2 = f1; f1 = dd; cellC = qi + g; } else if (dd < f2) { f2 = dd; }
                }
            }
        }
        f1 = sqrt(f1); f2 = sqrt(f2);
        float edge = f2 - f1;
        float suture = 1.0 - smoothstep(0.02, 0.09, edge);
        float rings = 0.5 + 0.5 * sin(edge * 55.0);
        float cellTone = hash31(cellC + 3.7);
        float3 dark = float3(0.10, 0.09, 0.045), olive = float3(0.24, 0.21, 0.09), amber = float3(0.42, 0.32, 0.12);
        float3 c = mix(olive, amber, smoothstep(0.08, 0.45, edge) * (0.55 + 0.45 * cellTone));
        c *= 0.86 + 0.14 * rings;
        c = mix(c, dark, suture);
        c *= 0.9 + 0.2 * vnoise3(lp * 60.0);
        m.albedo = c;
        m.rough = mix(0.32, 0.7, suture) + 0.06 * (rings - 0.5);
        h += -suture * 0.006 + (rings - 0.5) * 0.0006 + smoothstep(0.0, 0.5, edge) * 0.004;
    } else if (kind == 21) {
        // ---- Pot's skin: small rounded scales (cellular), darker creases, olive-green mottled with yellow, paler
        //      underneath ----
        float3 lp = in.localPos;
        float3 q = lp * 75.0;
        float3 qi = floor(q), qf = fract(q);
        float f1 = 8.0, f2 = 8.0;
        for (int z = -1; z <= 1; z++) {
            for (int y = -1; y <= 1; y++) {
                for (int x = -1; x <= 1; x++) {
                    float3 g = float3(float(x), float(y), float(z));
                    float3 o = float3(hash31(qi + g), hash31(qi + g + 19.19), hash31(qi + g + 47.47));
                    float3 r = g + o - qf;
                    float dd = dot(r, r);
                    if (dd < f1) { f2 = f1; f1 = dd; } else if (dd < f2) { f2 = dd; }
                }
            }
        }
        float edge = sqrt(f2) - sqrt(f1);
        float crease = 1.0 - smoothstep(0.0, 0.12, edge);
        float mott = fbm3(lp * 22.0 + 4.0, 3);
        float3 green = float3(0.20, 0.31, 0.11), yel = float3(0.52, 0.50, 0.20);
        float3 c = mix(green, green * 0.7, smoothstep(0.45, 0.7, mott));
        c = mix(c, yel, smoothstep(0.62, 0.8, vnoise3(lp * 35.0)) * 0.6);
        c = mix(c, float3(0.62, 0.58, 0.32), smoothstep(-0.02, -0.07, lp.y) * 0.7);     // pale underside / throat
        c *= 1.0 - 0.45 * crease;
        m.albedo = c;
        m.rough = mix(0.45, 0.75, crease);
        h += (1.0 - crease) * 0.0012 * smoothstep(0.0, 0.6, edge) - crease * 0.0008;
    } else if (kind == 22) {
        // ---- helmet bubble: clear polycarbonate, reflections only (alpha by Fresnel, below) ----
        m.albedo = float3(0.0);
        m.metallic = 0.0;
        m.rough = 0.03;
    }

    // cryogenic tank frost on any material the draw binds a tank description for (tank skins, welds, painted LOX tanks)
    applyTankFrost(m, h, in.localPos, fr);

    // jetpack exhaust: additive white gas, a bright core with Mach diamonds (shock knots) along it, fading out
    if (kind == 23) {
        float y = -in.localPos.y;                                         // 0 at the nozzle → 0.64 at the tip
        float NoVj = abs(dot(Ng, normalize(-in.worldPos)));
        float core = pow(NoVj, 1.6);
        float knots = pow(max(cos((y - 0.035) * 6.2832 / 0.085), 0.0), 8.0) * exp(-y / 0.32);
        float fade = (1.0 - smoothstep(0.25, 0.64, y)) * smoothstep(0.0, 0.02, y);
        float flick = 0.85 + 0.15 * vnoise3(float3(y * 30.0, f.sky.z * 40.0, 0.0));
        float3 col = d.emissive.rgb * (0.10 * core + 1.4 * knots * core) * fade * flick;
        return float4(col, 0.0);
    }

    m.N = perturbNormal(Ng, in.worldPos, h);
    if (mapN) m.N = mapNrm;

    float3 N = m.N;
    float NoV = clamp(dot(N, V), 1e-4, 1.0);
    float a = max(m.rough * m.rough, 0.002);
    float3 f0 = mix(float3(0.04), m.albedo, m.metallic);
    float3 diffColor = m.albedo * (1.0 - m.metallic);

    float3 color = float3(0.0);

    // key light (directional) with soft PCF shadows
    {
        float3 L = normalize(f.lightDir.xyz);
        float NoL = clamp(dot(N, L), 0.0, 1.0);
        if (NoL > 0.0) {
            int taps = f.misc.w > 1.5 ? 16 : (f.misc.w > 0.5 ? 12 : 8);
            float sh = shadowFactor(shadowMap, in.shadowPos, f.misc.x, in.position.xy, taps);
            float3 H = normalize(L + V);
            float NoH = clamp(dot(N, H), 0.0, 1.0);
            float VoH = clamp(dot(V, H), 0.0, 1.0);
            float3 F = F_Schlick(f0, VoH);
            float D = D_GGX(NoH, a);
            if (m.aniso > 0.01) {
                // brushed metal: tangent along the brushing (horizontal around upright parts)
                float3 Tg = cross(float3(0.0, 1.0, 0.0), N);
                float tl = length(Tg);
                if (tl > 0.2) {
                    Tg /= tl;
                    float3 Bg = cross(N, Tg);
                    float at = max(a * mix(1.0, 0.45, m.aniso), 0.002);
                    float ab = min(a * mix(1.0, 2.4, m.aniso), 1.0);
                    float th = dot(Tg, H) / at, bh = dot(Bg, H) / ab;
                    float dd = th * th + bh * bh + NoH * NoH;
                    D = 1.0 / (M_PI_F * at * ab * dd * dd + 1e-7);
                }
            }
            float3 spec = D * V_SmithGGXCorrelated(NoV, NoL, a) * F;
            float3 diff = diffColor * (1.0 / M_PI_F) * (1.0 - F);
            color += (diff + spec) * f.lightColor.rgb * f.lightDir.w * NoL * sh;
        }
    }
    // plume point lights (exhaust column and impingement zone)
    for (int li = 0; li < 2; li++) {
        float4 pl = li == 0 ? f.plumeLight0 : f.plumeLight1;
        float3 pc = li == 0 ? f.plumeLight0Color.rgb : f.plumeLight1Color.rgb;
        if (pl.w <= 0.0) continue;
        float3 Lv = pl.xyz - in.worldPos;
        float dist2 = max(dot(Lv, Lv), 0.25);
        float3 L = Lv * rsqrt(dist2);
        float NoL = clamp(dot(N, L), 0.0, 1.0);
        float3 H = normalize(L + V);
        float NoH = clamp(dot(N, H), 0.0, 1.0);
        float VoH = clamp(dot(V, H), 0.0, 1.0);
        float3 F = F_Schlick(f0, VoH);
        float a2 = max(a, 0.08); // large emitter: widen the lobe
        float3 spec = D_GGX(NoH, a2) * V_SmithGGXCorrelated(NoV, NoL, a2) * F;
        float3 diff = diffColor * (1.0 / M_PI_F) * (1.0 - F);
        color += (diff + spec) * pc * (pl.w / dist2) * NoL;
    }
    // image-based ambient: prefiltered specular cube + diffuse from the lowest mip
    {
        float mips = max(f.misc.y - 1.0, 1.0);
        float3 R = reflect(-V, N);
        float3 pre = envMap.sample(envS, R, level(m.rough * mips)).rgb;
        float3 irr = envMap.sample(envS, N, level(mips)).rgb;
        float3 specAmb = pre * envBRDFApprox(f0, m.rough, NoV);
        float specOcc = clamp(pow(NoV + m.ao, exp2(-16.0 * a - 1.0)) - 1.0 + m.ao, 0.0, 1.0);
        color += (diffColor * irr * m.ao + specAmb * specOcc) * f.sky.w;
    }
    color += m.emissive;

    // selection highlight: thin fresnel rim (0 < w ≤ 1); builder tap pulse (w = 2 + pulse 0..1): the whole part
    // fades in and out blue with a bright rim, readable in the bay light and outdoors
    if (d.params.w > 1.5) {
        // Juno-style selection shell: the part reads through a cyan (StyleTokens accent #18B4E8) glassy layer,
        // clear in the middle, bright at the silhouette, a fine edge line where the surface turns away
        float pz = clamp(d.params.w - 2.0, 0.0, 1.0);
        float rimS = pow(1.0 - NoV, 1.6);
        float edge = smoothstep(0.82, 0.97, 1.0 - NoV);
        float3 cyan = float3(0.094, 0.706, 0.910);
        float lit = max(f.sky.w, 0.35);
        float3 shell = cyan * (0.25 + 1.5 * rimS + 1.2 * edge) * lit;
        color = mix(color, color * 0.6 + shell, pz * (0.35 + 0.45 * rimS));
    } else if (d.params.w > 0.0) {
        float rim = pow(1.0 - NoV, 3.0);
        color += float3(0.25, 0.55, 1.0) * rim * d.params.w * 1.2;
    }
    if (d.extra.x > 0.5) {
        // dragged part not attached yet: cyan ghost
        float rimG = pow(1.0 - NoV, 2.0);
        color = mix(color, float3(0.094, 0.706, 0.910) * (0.45 + 0.8 * rimG), 0.45);
    }
    // tapped TSR part: everything inside its capped cylinder pulses blue (+ a brighter fresnel rim)
    if (f.selB.w > 0.0) {
        float3 ba = f.selB.xyz - f.selA.xyz;
        float L = max(length(ba), 1e-4);
        float3 ax = ba / L;
        float3 pa = in.worldPos - f.selA.xyz;
        float sAx = dot(pa, ax);
        float rad = length(pa - ax * sAx);
        float rr = f.selA.w * 1.02;
        float outAx = max(-sAx, sAx - L);
        float inside = (1.0 - smoothstep(rr + 0.02, rr + 0.08, rad)) * (1.0 - smoothstep(0.0, 0.06, outAx));
        float rimS = pow(1.0 - NoV, 2.0);
        float3 blue = float3(0.094, 0.706, 0.910) * (0.5 + 0.9 * rimS) * max(f.sky.w, 0.3);   // accent cyan
        color = mix(color, color * 0.55 + blue, inside * f.selB.w * 0.6);
    }
    // light haze in the hangar air
    float dist = length(in.worldPos);
    if (f.scene.x > 0.5) {
        // outdoor aerial perspective: the same haze as the terrain (ShaderCommon.h)
        color = aerialPerspective(color, in.worldPos, 0.0, f);
    } else {
        float fog = 1.0 - exp(-dist * 0.004);
        color = mix(color, float3(0.55, 0.6, 0.68) * f.sky.w, fog * 0.6);
    }
    if (kind == 22) {
        // clear glass (premultiplied): the reflections above, a faint tint; opaque only at grazing angles
        float fres = 0.04 + 0.96 * pow(1.0 - NoV, 5.0);
        return float4(color, clamp(0.05 + 0.9 * fres, 0.0, 0.95));
    }
    return float4(color, 1.0);
}

// ---------- sky ----------
vertex FSQOut fullscreenVertex(uint vid [[vertex_id]]) {
    FSQOut o;
    float2 p = float2((vid << 1) & 2, vid & 2);
    o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

struct SkyVOut { float4 position [[position]]; float2 ndc; };

vertex SkyVOut skyVertex(uint vid [[vertex_id]]) {
    SkyVOut o;
    float2 p = float2((vid << 1) & 2, vid & 2) * 2.0 - 1.0;
    o.position = float4(p, 0.0, 1.0);          // reversed-Z: the far plane (infinity) is depth 0
    o.ndc = p;
    return o;
}

fragment float4 skyFragment(SkyVOut in [[stage_in]], constant FrameUniforms& f [[buffer(1)]]) {
    float4 w = f.invViewProj * float4(in.ndc, 1.0, 1.0);
    float3 d = normalize(w.xyz / w.w);
    float3 s = f.sunDir.xyz;
    if (f.earth.w > 0.0) {
        // round Earth + limb + stars (TSR), then the Moon and the Sun as real spheres in front of the background
        float tE = earthHit(d, f);
        float tM;
        float4 moon = moonSphere(d, f, tM);
        bool moonFront = moon.a > 0.0 && (tE < 0.0 || tM < tE);
        float moonA = moonFront ? moon.a : 0.0;
        float3 c = earthSkyRadianceEx(d, f, 1.0 - moonA);
        float h = max(f.earthUp.w, 0.0);
        if (moonFront) {
            // through the air toward the Moon (reddened low on the horizon); in front of the planet it simply covers it
            float3 trM = sunTransmittance(dot(d, f.earthUp.xyz), h, f.earth.w);
            c = (tE < 0.0) ? c + moon.rgb * trM * moonA : mix(c, moon.rgb * trM, moonA);
        }
        float tS = length(f.sunCentre.xyz) - f.sunCentre.w;
        if (tE < 0.0 || (f.sunCentre.w > 0.0 && tS < tE)) {
            float3 tr = sunTransmittance(dot(s, f.earthUp.xyz), h, f.earth.w);
            float4 sun = sunSphere(d, f, tr, exp(-h / 8000.0));
            c += sun.rgb * (1.0 - moonA);                       // the Moon eclipses the Sun
        }
        return float4(c, 1.0);
    }
    float3 c = skyRadiance(d, f.sky.x, f.sky.y, f.sky.z, s);
    float hm = (f.sky.y > 0.5 ? 200.0 : f.sky.x) * 1000.0;
    float3 tr = sunTransmittance(s.y, hm, 6371000.0);
    c += sunDiskRadiance(d, s, f.sunDir.w, tr, exp(-hm / 8000.0)) * smoothstep(-0.004, 0.0, d.y);   // flat ground hides it
    return float4(c, 1.0);
}

// ---------- cloud shell seen from high up (TSR): the global cloud field on a sphere 6 km above sea level ----------
// Above ~12 km the volumetric cloud pass (Clouds.metal) fades out and this takes over (fully from 25 km): a full-screen
// pass after the sky, blended over everything; it writes the shell's depth so the depth test keeps vehicles in front.
struct CloudShellOut {
    float4 color [[color(0)]];
    float depth [[depth(any)]];
};

fragment CloudShellOut cloudShellFragment(SkyVOut in [[stage_in]], constant FrameUniforms& f [[buffer(1)]]) {
    CloudShellOut o;
    float4 w = f.invViewProj * float4(in.ndc, 1.0, 1.0);
    float3 d = normalize(w.xyz / w.w);
    float R = f.earth.w;
    float h = max(f.earthUp.w, 0.0);
    float fade = smoothstep(12000.0, 25000.0, h);
    const float shellH = 6000.0;
    if (R <= 0.0 || fade <= 0.001 || h <= shellH) discard_fragment();
    float Rc = R + shellH;
    float Rh = R + h;
    float mu = dot(d, f.earthUp.xyz);
    float b = Rh * mu;
    float cc = (h - shellH) * (2.0 * R + h + shellH);         // |cam|² − Rc², exact
    float disc = b * b - cc;
    if (b >= 0.0 || disc <= 0.0) discard_fragment();
    float t = cc / (-b + sqrt(disc));                          // near root, cancellation-free
    float3 rel = d * t;
    float3 n = normalize(f.earthUp.xyz * Rh + rel);
    float foot = max(f.space.x, 1e-6) * t / Rc / max(abs(dot(d, n)), 0.15);
    float cov = earthCloudCover(n, foot);
    if (cov < 0.004) discard_fragment();
    // lighting: white tops in sunlight (reddened toward the terminator), thicker cores brighter, thin edges greyer and
    // translucent; skylight from above; dark on the night side
    float3 sunL = f.sunDir.xyz;
    float muS = dot(n, sunL);
    float3 Ts = sunTransmittance(muS, shellH, R);
    float lit = smoothstep(-0.06, 0.10, muS);
    float thick = smoothstep(0.0, 1.0, cov);
    float3 E = float3(1.0, 0.97, 0.93) * 4.6;
    float3 col = float3(0.82) / M_PI_F * E * Ts * max(muS, 0.0) * (0.55 + 0.45 * thick);
    col += float3(0.10, 0.14, 0.22) * (0.4 + 0.6 * thick) * lit;
    // the air between the camera and the cloud tops (a little blue from orbit, much more toward the limb)
    AerialOut a = computeAerial(rel, shellH, f);
    col = col * a.T + a.L;
    float alpha = cov * fade * 0.97;
    o.color = float4(col * alpha, alpha);
    float4 cp = f.viewProj * float4(rel, 1.0);
    o.depth = clamp(cp.z / cp.w, 0.0, 1.0);
    return o;
}
