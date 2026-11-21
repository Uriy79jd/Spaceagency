#include "ShaderCommon.h"

// Orbit line: the active vehicle's osculating Kepler orbit (from its ECI state, F9Frames.orbitPoints), drawn as a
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
    // bright ahead of the vehicle, dimmer toward the end of the revolution
    float k = mix(1.0, 0.45, in.along);
    float3 c = float3(0.35, 0.80, 1.0) * 2.4 * k;
    return float4(c, 1.0);
}
