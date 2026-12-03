#include "ShaderCommon.h"

// Reentry heating ON the vehicle's own surfaces: an additive HDR pass that re-draws every hull mesh of a glowing body
// (TSR preset components, builder-craft parts, boosters, upper stages, payload: one path, one shader) right on top of
// the opaque pass (same vertex transform, depth-tested ≥ with a tiny reversed-Z nudge, no depth write). Because it
// shades the real mesh per fragment, the glow follows every groove, fin, flap, weld band, chine and engine bell.
//
// Per fragment:
//   - windward factor from dot(N, direction of travel): hottest where the surface faces the oncoming air, a small
//     residual on the sides, almost nothing in the leeward (separated) flow;
//   - leading-end factor along the flow (the boundary layer is thinnest at the front → hottest there);
//   - local curvature (screen-space normal derivatives): tight radii — fin and flap edges, bell lips, chines — heat
//     more (Sutton–Graves q ∝ 1/√Rn), flat panels a little less;
//   - flow-aligned animated turbulence (3-D noise stretched along the flow and streaming downstream): hot streaks,
//     mottling and flicker, never a flat or uniform surface;
//   - local skin temperature T = T_peak · (q_local)^¼ (radiative equilibrium) → colour ramp dull red → orange →
//     white-pink at peak, brightness from the same glowIntensity(T) as the engine bells (consistent bloom);
//   - a thin ionised-gas film hugging the windward skin (pink → violet with speed), brighter at grazing angles,
//     scaled by the plasma strength and dynamic pressure.
// Inputs from the sim (visual only): FlightBody.plasma, heat flux, dynamic pressure, air-relative velocity, and the
// per-part skin temperatures (FlightSim+Heating: each hull section's windward skin node, 8 stations along the axis in
// HeatUniforms.tempLo / tempHi / profile). With that profile the skin glows where the sim says the parts are hot —
// the leading engines / heat shield, a cone, a step, never the shielded parts behind them — and the shader only spreads
// it around the circumference (windward → leeward) and adds the turbulence. Without it (profile.w = 0) the old
// leading-end falloff of the peak temperature is used. Cost: 1–3 noise taps per hull pixel, only while a body is hot.

struct HeatVOut {
    float4 position [[position]];
    float3 worldPos;      // camera-relative
    float3 normal;
};

vertex HeatVOut heatVertex(VertexIn in [[stage_in]],
                           constant FrameUniforms& f [[buffer(1)]],
                           constant DrawUniforms& d [[buffer(2)]]) {
    HeatVOut o;
    float4 wp = d.model * float4(in.position.xyz, 1.0);
    float4 cp = f.viewProj * wp;
    // reversed-Z (1 = near): scale z up by 0.02 % so the same surface always passes the ≥ test against the opaque pass
    cp.z = cp.z * 1.0002;
    o.position = cp;
    o.worldPos = wp.xyz;
    o.normal = (d.normalMatrix * float4(in.normal.xyz, 0.0)).xyz;
    return o;
}

// Dull red → deep orange-red → orange → hot yellow-white → white-pink (linear HDR tint, normalised).
inline float3 reentryRamp(float tK) {
    float u = clamp((tK - 750.0) / 1350.0, 0.0, 1.0);
    float3 c0 = float3(0.55, 0.05, 0.02);
    float3 c1 = float3(1.00, 0.20, 0.03);
    float3 c2 = float3(1.00, 0.50, 0.11);
    float3 c3 = float3(1.00, 0.80, 0.50);
    float3 c4 = float3(1.00, 0.86, 0.93);
    float3 c = mix(c0, c1, smoothstep(0.00, 0.30, u));
    c = mix(c, c2, smoothstep(0.30, 0.55, u));
    c = mix(c, c3, smoothstep(0.55, 0.80, u));
    c = mix(c, c4, smoothstep(0.80, 1.00, u));
    return c;
}

// Sim skin temperature at station i (0..7) of the per-part profile.
inline float heatStation(float4 lo, float4 hi, int i) {
    if (i <= 0) return lo.x;
    if (i == 1) return lo.y;
    if (i == 2) return lo.z;
    if (i == 3) return lo.w;
    if (i == 4) return hi.x;
    if (i == 5) return hi.y;
    if (i == 6) return hi.z;
    return hi.w;
}

// Skin temperature of the part under this fragment: the profile sampled at the fragment's height along the hull axis
// (station centres at (k + 0.5) / 8 of the profile span), linear between stations.
inline float heatProfileT(constant HeatUniforms& h, float3 P) {
    float L = max(h.shape.y, 0.1);
    float3 ua = h.axis.xyz;
    float3 base = h.centre.xyz - ua * (0.5 * L);
    float yb = dot(P - base, ua);
    float span = max(h.profile.y - h.profile.x, 0.1);
    float u = clamp((yb - h.profile.x) / span, 0.0, 1.0) * 8.0 - 0.5;
    float fl = floor(u);
    int i0 = int(fl);
    float fr = clamp(u - fl, 0.0, 1.0);
    if (i0 < 0) { i0 = 0; fr = 0.0; }
    int i1 = min(i0 + 1, 7);
    return mix(heatStation(h.tempLo, h.tempHi, i0), heatStation(h.tempLo, h.tempHi, i1), fr);
}

fragment float4 heatFragment(HeatVOut in [[stage_in]],
                             bool front [[front_facing]],
                             constant FrameUniforms& f [[buffer(1)]],
                             constant HeatUniforms& h [[buffer(3)]],
                             texture3d<float> noiseTex [[texture(0)]]) {
    float3 N = normalize(in.normal);
    if (!front) N = -N;                                   // two-sided parts (fairing, bell interiors)
    float3 P = in.worldPos;
    float3 V = normalize(-P);
    float3 travel = -h.flow.xyz;                          // oncoming air arrives from the direction of travel
    float vk = h.flow.w;
    float I = clamp(h.heat.x, 0.0, 1.0);
    float Tpk = h.heat.y;
    float qn = clamp(h.heat.z, 0.0, 1.0);
    float time = h.heat.w;
    float R = max(h.shape.x, 0.2);
    float octs = h.shape.z;
    float seed = h.shape.w;
    float fluxN = clamp(h.axis.w, 0.0, 1.0);
    float hA = max(h.centre.w, 0.5);
    float3 rel = P - h.centre.xyz;                        // body-relative: noise stays glued to the hull, not the camera

    // ---- windward / leading-end / curvature factors ----
    float facing = dot(N, travel);
    float windward = pow(clamp(facing * 0.9 + 0.1, 0.0, 1.0), 1.25);
    float qRel = 0.035 + 0.965 * windward;
    float along = dot(rel, travel);
    float xi = clamp(along / hA, -1.0, 1.0);             // +1 leading end, −1 trailing end
    float lead = mix(0.45, 1.0, smoothstep(-1.0, 1.0, xi));
    float3 dN = fwidth(N);
    float3 dP = fwidth(P);
    float curv = length(dN) / max(length(dP), 1e-4);      // ≈ 1 / local radius (1/m)
    float qCurv = clamp(0.80 + 0.25 * sqrt(curv * R), 0.80, 2.2);
    // edges facing the flow (fins, flaps, bell lips seen side-on) catch the most
    qCurv = mix(1.0, qCurv, smoothstep(-0.25, 0.35, facing));

    // ---- flow-aligned turbulence: stretched along the flow, streaming downstream ----
    float3 lat = rel - travel * along;
    float stream = time * (0.6 + 0.5 * vk);
    float3 np = lat * (0.45 / max(R * 0.25, 0.5)) + travel * (along * 0.07 + stream) + float3(seed, seed * 1.7, seed * 0.3);
    float n1 = noiseBase(noiseTex, np * 0.21).r;                       // broad billows / mottling
    float n2 = 0.5;
    float n3 = 0.5;
    if (octs > 1.5) n2 = noiseBase(noiseTex, np * 0.83 + float3(0.37, 0.11, 0.73)).g;   // streaks
    if (octs > 2.5) n3 = noiseBase(noiseTex, np * 2.9 + float3(0.61, 0.29, 0.05) + travel * stream * 1.7).r; // fine flicker
    float turb = 0.82 + 0.34 * n1 + 0.30 * (n2 - 0.5) + 0.18 * (n3 - 0.5);
    float flick = 0.93 + 0.07 * sin(time * 31.0 + seed * 7.0) * sin(time * 17.3 + seed);

    // ---- skin temperature and blackbody-ish glow ----
    float T;
    if (h.profile.w > 0.5) {
        // per-part sim temperature (windward skin) spread around the circumference: T ∝ q^¼ off the windward line
        float Tpart = heatProfileT(h, P);
        float qAround = max(qRel * qCurv * turb, 0.0);
        T = 250.0 + (Tpart - 250.0) * pow(qAround, 0.25);
    } else {
        float qLoc = max(qRel * lead * qCurv * turb, 0.0);
        T = 250.0 + (Tpk - 250.0) * pow(qLoc, 0.25);
    }
    T *= 1.0 + 0.05 * (n2 - 0.5);                         // hue variation (slightly redder / whiter streaks)
    float3 skin = reentryRamp(T) * glowIntensity(T) * flick;

    // ---- ionised boundary-layer film hugging the windward skin ----
    float ion = smoothstep(1.8, 3.8, vk);
    float3 cFilm = mix(float3(1.0, 0.46, 0.20), float3(1.0, 0.34, 0.66), ion);
    cFilm = mix(cFilm, float3(0.72, 0.40, 1.0), ion * ion * 0.35);
    float NoV = clamp(dot(N, V), 0.0, 1.0);
    float rim = 0.35 + 0.65 * (1.0 - NoV) * (1.0 - NoV);
    float streak = smoothstep(0.42, 0.85, n2 * 0.6 + n1 * 0.4);
    float film = I * (0.3 + 0.7 * qn) * pow(clamp(facing * 0.8 + 0.2, 0.0, 1.0), 1.5) * lead * (0.25 + 0.75 * fluxN);
    float3 gas = cFilm * film * rim * (0.45 + 1.1 * streak) * turb * 5.5;
    // white-pink stagnation core on the surfaces squarely facing the flow
    float stag = pow(clamp(facing, 0.0, 1.0), 8.0) * lead * I;
    gas += float3(1.0, 0.88, 0.94) * stag * (0.8 + 0.4 * n1) * 4.0;

    float3 e = (skin + gas * flick);
    return float4(e, 0.0);
}
