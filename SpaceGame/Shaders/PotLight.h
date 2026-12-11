#pragma once
#include "ShaderCommon.h"

// Pot's suit floodlights (Parts/PotGear.swift: two lamps on his shoulder straps). At the distances they light the two
// lamps act as one spot light: FrameUniforms.potFlood (xyz camera-relative position, w intensity, 0 = off) and
// potFloodDir (xyz aim, w cosine of the cone's outer half-angle), set by GameEngine+Explore at night / under water.
// Used by Terrain, PBR, Grass and Trees.

inline float potFloodCone(constant FrameUniforms& f, float3 L) {
    float cosO = f.potFloodDir.w;
    float cd = dot(-L, f.potFloodDir.xyz);
    return smoothstep(cosO, mix(cosO, 1.0, 0.5), cd);
}

/// Full PBR response (GGX specular + Lambert) to the floodlight. P camera-relative.
inline float3 potFloodLight(constant FrameUniforms& f, float3 P, float3 N, float3 V, float3 diffColor, float3 f0, float rough) {
    float4 fl = f.potFlood;
    if (fl.w <= 0.0) return float3(0.0);
    float3 Lv = fl.xyz - P;
    float d2 = max(dot(Lv, Lv), 0.25);
    float3 L = Lv * rsqrt(d2);
    float cone = potFloodCone(f, L);
    float NoL = clamp(dot(N, L), 0.0, 1.0);
    if (cone <= 0.0 || NoL <= 0.0) return float3(0.0);
    float NoV = clamp(dot(N, V), 1e-4, 1.0);
    float3 H = normalize(L + V);
    float NoH = clamp(dot(N, H), 0.0, 1.0);
    float VoH = clamp(dot(V, H), 0.0, 1.0);
    float a = max(rough * rough, 0.02);
    float3 F = F_Schlick(f0, VoH);
    float3 spec = D_GGX(NoH, a) * V_SmithGGXCorrelated(NoV, NoL, a) * F;
    float3 diff = diffColor * (1.0 / M_PI_F) * (1.0 - F);
    return (diff + spec) * float3(1.0, 0.96, 0.9) * (fl.w / d2) * NoL * cone;
}

/// Diffuse only, wrapped (grass blades and leaves scatter light through): radiance reaching an albedo.
inline float3 potFloodDiffuse(constant FrameUniforms& f, float3 P, float3 N, float3 albedo) {
    float4 fl = f.potFlood;
    if (fl.w <= 0.0) return float3(0.0);
    float3 Lv = fl.xyz - P;
    float d2 = max(dot(Lv, Lv), 0.25);
    float3 L = Lv * rsqrt(d2);
    float cone = potFloodCone(f, L);
    if (cone <= 0.0) return float3(0.0);
    return albedo * float3(1.0, 0.96, 0.9) * (fl.w / d2) * (0.4 + 0.6 * abs(dot(N, L))) * cone / M_PI_F;
}
