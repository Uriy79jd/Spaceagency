#include "ShaderCommon.h"

// Reentry plasma (HALF res, in the translucent layer with the plume / particles; upsampled + temporally resolved).
// One proxy box per glowing body (PlasmaUniforms, instanced). Driven by the sim's heating (F9Body.plasma from the
// stagnation heat flux ∝ √ρ·v³): nothing is drawn until the body is fast in thin air.
//   - shock-layer sheath: a thin glowing shell hugging the WINDWARD side of the hull (the side facing the oncoming
//     air, from the relative airflow, whatever the attitude: engine-first booster, tumbling stage, sideways body),
//     standoff thickest at the stagnation region, white-orange next to the skin → pink at the shock;
//   - ionised wake: a pink → violet streaming trail downstream, ragged and convecting with the flow;
//   - flicker: the noise field is advected along the flow every frame.
// Emissive with almost no absorption (glowing gas). The body itself is opaque in the depth buffer, so the far side
// of the sheath is hidden behind the hull. Cost: plasmaSteps per pixel inside the box (Low 10, Med 16, High 24).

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

inline bool plasmaRayBox(float3 rd, float3 bmin, float3 bmax, thread float& t0, thread float& t1) {
    float3 inv = 1.0 / rd;
    float3 a = bmin * inv;
    float3 b = bmax * inv;
    float3 lo = min(a, b), hi = max(a, b);
    t0 = max(max(lo.x, lo.y), lo.z);
    t1 = min(min(hi.x, hi.y), hi.z);
    return t1 > max(t0, 0.0);
}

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

// Wake length (m) and base radius; Renderer.plasmaUniforms sizes the proxy box with the same formulas.
inline float plasmaWakeLength(float vk, float I) { return (30.0 + 25.0 * vk) * (0.5 + 0.5 * I); }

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
    float t0, t1;
    if (!plasmaRayBox(rd, u.boundsMin.xyz, u.boundsMax.xyz, t0, t1)) return o;
    t0 = max(t0, 0.0);
    t1 = min(t1, plasmaSceneDistance(depth, in.position, f));
    if (t1 <= t0) return o;

    float3 A = u.a.xyz;
    float3 B = u.b.xyz;
    float R = max(u.a.w, 0.1);
    float I = clamp(u.b.w, 0.0, 1.0);
    float3 w = u.flow.xyz;                       // direction the air streams past the body
    float vk = u.flow.w;                         // km/s
    float time = u.boundsMax.w;
    float3 ax = B - A;
    float L = max(length(ax), 0.1);
    float3 ua = ax / L;
    float3 cen = 0.5 * (A + B);
    float cw = dot(ua, w);
    float sw = sqrt(max(1.0 - cw * cw, 0.0));
    float hAlong = 0.5 * L * abs(cw) + R * sw;   // half extent of the hull along the flow
    float Wb = 0.6 * 0.5 * L * sw + R;           // wake base radius: the hull's cross-flow width
    float Lw = plasmaWakeLength(vk, I);
    // hotter shock layer = more ionised (pink / violet); slower = orange (mostly hot air, less plasma)
    float ion = smoothstep(1.8, 3.8, vk);

    float camDist = length(cen);
    int steps = max(int(u.boundsMin.w * clamp(220.0 / max(camDist, 1.0), 0.5, 1.0)), 6);
    float jitter = marchJitter(in.position.xy, f.scene.y);
    float dt = (t1 - t0) / float(steps);
    float3 accum = float3(0.0);
    float T = 1.0;
    float haze = 0.0;
    for (int i = 0; i < steps; i++) {
        float t = t0 + (float(i) + jitter) * dt;
        float3 p = rd * t;
        // distance to the hull capsule (axis A→B, radius R)
        float s = clamp(dot(p - A, ua), 0.0, L);
        float3 rv = p - (A + ua * s);
        float r = length(rv);
        float d = r - R;
        if (d < -0.05) continue;                 // inside the hull
        float3 n = rv / max(r, 1e-3);
        float facing = dot(n, -w);               // +1 where the surface faces the oncoming air
        float3 qc = p - cen;
        // flow-advected turbulence: flicker + ragged streaks
        float3 np = qc * 0.16 - w * (time * (1.5 + 0.8 * vk));
        float2 nb = noiseBase(noiseTex, np);
        float flick = 0.7 + 0.6 * nb.r;

        // ---- shock-layer sheath on the windward side ----
        float stand = R * (0.16 + 0.38 * max(facing, 0.0));
        float sheath = exp(-max(d, 0.0) / stand) * smoothstep(-0.35, 0.55, facing);
        float hot = exp(-max(d, 0.0) / (0.22 * R));
        float3 cOuter = mix(float3(1.0, 0.45, 0.22), float3(1.0, 0.30, 0.62), ion);    // orange → pink
        float3 cSkin = float3(1.0, 0.62, 0.30);                                         // orange-hot next to the skin
        float3 cSheath = mix(cOuter, cSkin, hot);
        cSheath = mix(cSheath, float3(1.0, 0.86, 0.72), hot * max(facing, 0.0) * 0.55);   // white-hot stagnation

        // ---- ionised wake streaming downstream ----
        float xi = dot(qc, w) - 0.6 * hAlong;
        float wake = 0.0;
        if (xi > -R) {
            float along = max(xi, 0.0);
            float3 lat = qc - w * dot(qc, w);
            float rl = length(lat);
            float Wr = Wb * (1.0 + 0.025 * along);
            float g = exp(-(rl * rl) / (Wr * Wr));
            float tail = exp(-along / (0.45 * Lw)) * smoothstep(-R, R, xi) * (1.0 - smoothstep(0.8 * Lw, Lw, along));
            float streak = clamp((nb.g - 0.3) * 1.8, 0.0, 1.0);
            wake = g * tail * (0.3 + 0.7 * streak);
        }
        float wz = smoothstep(0.0, 0.6 * Lw, max(xi, 0.0));
        float3 cWake = mix(mix(float3(1.0, 0.45, 0.30), float3(0.95, 0.35, 0.78), ion), float3(0.58, 0.32, 1.0), wz);

        float3 e = (cSheath * sheath * 3.2 + cWake * wake * 0.55) * flick * I;
        accum += T * e * dt;
        T *= exp(-(sheath * 0.04 + wake * 0.006) * I * dt);
        haze += (sheath + 0.3 * wake) * I * dt;
    }
    o.color = float4(accum, 1.0 - T);
    o.distort = float4(min(haze * 0.04, 0.3), 0.0, 0.0, 0.0);
    return o;
}
