#include "ShaderCommon.h"

// Orbit line: the active vehicle's osculating Kepler orbit (from its ECI state, OrbitFrames.orbitPoints), drawn as a
// camera-relative line strip in the main HDR pass. Depth-tested against the scene (reversed-Z, no depth write) and
// hidden where the round Earth (an analytic sphere drawn by the sky pass, not in the depth buffer) is in front.
//   vertex buffer: float4 per point, xyz camera-relative (m), w = 0…1 along the orbit from the vehicle

struct OrbitVOut {
    float4 position [[position]];
    float3 worldPos;
    float along;
};

vertex OrbitVOut orbitLineVertex(uint vid [[vertex_id]],
                                 constant float4* pts [[buffer(0)]],
                                 constant FrameUniforms& f [[buffer(1)]]) {
    float4 p = pts[vid];
    OrbitVOut o;
    o.position = f.viewProj * float4(p.xyz, 1.0);
    o.worldPos = p.xyz;
    o.along = p.w;
    return o;
}

fragment float4 orbitLineFragment(OrbitVOut in [[stage_in]],
                                  constant FrameUniforms& f [[buffer(1)]]) {
    float L = length(in.worldPos);
    float3 d = in.worldPos / max(L, 1e-3);
    float t = earthHit(d, f);
    if (t > 0.0 && t < L) discard_fragment();            // behind the planet
    // w = colour index + fraction along: 0 = focused vehicle (cyan), 1 = other vehicles (amber), 2 = the Moon's orbit
    // (soft grey), 3 = a Moon-referenced patch / the predicted patch after an encounter (green) — GameEngine+Orbit
    float idx = floor(in.along);
    float along = in.along - idx;
    // bright ahead of the vehicle, dimmer toward the end of the revolution / the impact point
    float k = mix(1.0, 0.45, along);
    float3 base = idx < 0.5 ? float3(0.35, 0.80, 1.0) : (idx < 1.5 ? float3(1.0, 0.62, 0.22)
                : (idx < 2.5 ? float3(0.42, 0.44, 0.48) : float3(0.45, 0.95, 0.62)));
    if (idx > 1.5 && idx < 2.5) k = 1.0;
    float3 c = base * 2.4 * k;
    return float4(c, 1.0);
}
