#include "ShaderCommon.h"

// Crash effects (Engine/CrashFX.swift builds the instances, Renderer+Crash.swift draws them into the HALF-RES
// translucent layer, premultiplied over / additive like Particles.metal):
//  - crashSprite*: camera-facing impostors, one instance per CrashSprite, sorted back to front on the CPU.
//    Fireball puffs are Perlin-Worley eroded discs whose emission follows a blackbody temperature that falls with
//    their heat; as they cool the same puff turns into lit smoke (soot: methalox pale grey, kerolox black). Flash,
//    sparks (stretched along their motion), flames (flickering tongues), spray, steam and dust are kinds of the same.
//  - crashDecal*: ground effects projected onto the scene depth (reversed-Z): each decal is drawn as an oriented
//    box (back faces, so it also works with the camera inside), and the fragment reconstructs the scene point from
//    the depth buffer and keeps it only within the decal's height band: scorch (darkening + dying embers), the
//    shock ring racing outward (bright dust front + heat-haze distortion), the foam ring on the water.

struct CrashSpriteOut {
    float4 position [[position]];
    float2 corner;
    float4 info;            // x kind, y t (age / life), z seed, w heat
    float4 extra;           // x soot / brightness, y size (m), z stretch along, w unused
    float3 worldPos;        // camera-relative
};

vertex CrashSpriteOut crashSpriteVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                        constant FrameUniforms& f [[buffer(1)]],
                                        const device CrashSprite* sprites [[buffer(2)]]) {
    CrashSprite s = sprites[iid];
    CrashSpriteOut o;
    int kind = int(s.b.x + 0.5);
    float size = s.a.w;
    float3 rel = s.a.xyz;
    float dist = length(rel);
    // tiny hot bits stay at least ~2 px wide at any distance (half-res target)
    if (kind == 2 || kind == 3) size = max(size, dist * 0.0022);
    float2 c = float2(float(vid & 1u), float((vid >> 1u) & 1u)) * 2.0 - 1.0;
    float seed = s.b.z;
    float rot = seed * 6.2831853 + s.b.y * (seed - 0.5) * 1.4;
    float2 rc = float2(c.x * cos(rot) - c.y * sin(rot), c.x * sin(rot) + c.y * cos(rot));
    float3 right = float3(f.view[0][0], f.view[1][0], f.view[2][0]);
    float3 up = float3(f.view[0][1], f.view[1][1], f.view[2][1]);
    float3 wp = rel + (right * rc.x + up * rc.y) * size;
    if (kind == 2 || kind == 8) {
        // sparks (and the Moon's blasted grains): streak along the screen-space motion (cheap motion blur)
        float3 v = s.c.xyz;
        float2 vs = float2(dot(v, right), dot(v, up));
        float sl = length(vs);
        if (sl > 0.5) {
            float2 dir = vs / sl;
            float stretch = (kind == 8 ? min(sl * 0.05, 2.0) : min(sl * 0.035, 3.0)) * max(size, 0.1);
            float along = c.x * dir.x + c.y * dir.y;
            wp = rel + (right * c.x + up * c.y) * size + (right * dir.x + up * dir.y) * along * stretch;
        }
    }
    o.position = f.viewProj * float4(wp, 1.0);
    o.corner = (kind == 2 || kind == 8) ? c : rc;
    o.info = s.b;
    o.extra = float4(s.c.w, size, 0.0, 0.0);
    o.worldPos = wp;
    return o;
}

struct CrashTransOut {
    float4 color [[color(0)]];
    float4 distort [[color(1)]];
};

// Soft fade against the opaque scene (half-res target reads the full-res depth at 2× the pixel).
inline float crashSoftDepth(float4 pos, float3 worldPos, float size, constant FrameUniforms& f, depth2d<float> depth) {
    uint2 px = uint2(pos.xy * 2.0);
    float dz = depth.read(min(px, uint2(depth.get_width() - 1, depth.get_height() - 1)));
    float sd = 1e9;
    if (dz > 0.0) {
        float2 uv = (float2(px) + 0.5) * f.screen.zw;
        float4 w = f.invViewProj * float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, dz, 1.0);
        sd = length(w.xyz / w.w);
    }
    return clamp((sd - length(worldPos)) / max(size * 0.5, 0.2), 0.0, 1.0);
}

// Lit gas (sun + sky + the two point lights: plume / fireball), sphere-ish normal from the billboard corner.
inline float3 crashLitGas(float3 albedo, float2 corner, float r, float n, float3 worldPos, constant FrameUniforms& f) {
    float3 right = float3(f.view[0][0], f.view[1][0], f.view[2][0]);
    float3 up = float3(f.view[0][1], f.view[1][1], f.view[2][1]);
    float3 V = normalize(-worldPos);
    float3 N = normalize(right * corner.x + up * corner.y + V * sqrt(max(1.0 - r * r, 0.05)));
    float3 L = normalize(f.lightDir.xyz);
    float wrap = clamp((dot(N, L) + 0.6) / 1.6, 0.0, 1.0);
    float3 sun = f.lightColor.rgb * f.lightDir.w * (0.16 + 0.44 * wrap) * (1.1 - 0.35 * n);
    float3 amb = mix(float3(0.20, 0.19, 0.18), float3(0.46, 0.50, 0.56), N.y * 0.5 + 0.5) * f.sky.w * f.ambient.rgb;
    float3 lit = sun + amb;
    for (int li = 0; li < 2; li++) {
        float4 pl = li == 0 ? f.plumeLight0 : f.plumeLight1;
        float3 pc = li == 0 ? f.plumeLight0Color.rgb : f.plumeLight1Color.rgb;
        float3 Lv = pl.xyz - worldPos;
        float d2 = max(dot(Lv, Lv), 1.0);
        float facing = clamp(dot(N, Lv * rsqrt(d2)) * 0.5 + 0.5, 0.0, 1.0);
        lit += pc * pl.w / d2 * (0.3 + 0.7 * facing) * 0.6;
    }
    return albedo * lit;
}

fragment CrashTransOut crashSpriteFragment(CrashSpriteOut in [[stage_in]],
                                           constant FrameUniforms& f [[buffer(1)]],
                                           depth2d<float> depth [[texture(0)]],
                                           texture3d<float> noiseTex [[texture(1)]]) {
    CrashTransOut o;
    o.distort = float4(0.0);
    float r = length(in.corner);
    if (r > 1.0) discard_fragment();
    int kind = int(in.info.x + 0.5);
    float t = clamp(in.info.y, 0.0, 1.0);
    float seed = in.info.z;
    float heat = clamp(in.info.w, 0.0, 1.0);
    float soot = in.extra.x;
    float size = in.extra.y;
    float soft = crashSoftDepth(in.position, in.worldPos, size, f, depth);
    float fadeIn = min(1.0, t * 40.0);
    float3 col = float3(0.0);
    float alpha = 0.0;

    if (kind == 2) {
        // spark: white-hot → orange → dull red as it cools; additive
        float T = mix(900.0, 2700.0, heat);
        float core = smoothstep(1.0, 0.0, r);
        col = blackbodyColor(T) * (2.0 + 26.0 * heat * heat) * soot * core * soft;
        o.color = float4(col, 0.0);
        return o;
    }
    if (kind == 4) {
        // flash: a white-yellow ball for a few frames + heat haze
        float g = exp(-r * r * 5.0) * (1.0 - r * r);
        float k = (1.0 - t) * (1.0 - t);
        col = mix(float3(1.0, 0.62, 0.28), float3(1.0, 0.95, 0.85), g) * g * 90.0 * heat * k;
        o.color = float4(col * soft, 0.0);
        o.distort = float4(g * k * 0.25, 0.0, 0.0, 0.0);
        return o;
    }

    // billowy shapes: eroded by Perlin-Worley noise drifting with age
    float3 np = float3(in.corner * 0.34 + seed * 7.3, seed * 3.1 + t * (kind == 3 ? 1.6 : 0.35));
    float2 nb = noiseBase(noiseTex, np);
    // coarse billows plus a finer cauliflower octave (a second read, 2.9× the frequency) so puffs have real structure
    float2 nb2 = noiseBase(noiseTex, np * 2.9 + float3(3.7, 1.3, 5.1));
    float n = (nb.r * 0.72 + nb.g * 0.28) * 0.7 + (nb2.r * 0.6 + nb2.g * 0.4) * 0.3;
    float edge = (kind == 3) ? 1.35 : 1.15;
    float shape = smoothstep(1.0, 0.18, r + (0.55 - n) * edge);
    float dens = shape * (0.55 + 0.9 * n);

    if (kind == 0) {
        // fireball puff: blackbody emission where it is still hot (the core first, the rim cools to soot)
        float local = heat * (0.2 + 1.25 * n) * (1.1 - 0.6 * r);
        float hot = smoothstep(0.1, 0.6, local);
        float T = mix(950.0, 2300.0, clamp(local, 0.0, 1.0));
        float3 fire = blackbodyColor(T) * (0.5 + 22.0 * pow(clamp(local, 0.0, 1.0), 2.4)) * (0.7 + 0.6 * nb2.r);
        // soot: grey for methalox (clean), black for kerolox; lit by sun / sky / the fire itself
        float3 smokeAlb = mix(float3(0.62, 0.60, 0.58), float3(0.045, 0.04, 0.038), soot);
        float3 smoke = crashLitGas(smokeAlb, in.corner, r, n, in.worldPos, f);
        float life = pow(1.0 - t, 1.3) * fadeIn;
        float aSmoke = dens * mix(0.35, 0.92, soot) * life * (1.0 - 0.6 * hot);
        float aFire = dens * hot * life;
        alpha = clamp(aSmoke + aFire * 0.55, 0.0, 1.0) * soft;
        col = (smoke * aSmoke + fire * aFire) * soft;
        o.distort = float4(aFire * 0.05 * soft, 0.0, 0.0, 0.0);
    } else if (kind == 3) {
        // flame tongue: flickering emission, a little soot at its tip as it dies
        float local = heat * (0.4 + 1.0 * n) * (1.2 - 0.6 * r);
        float T = mix(1100.0, 2150.0, clamp(local, 0.0, 1.0));
        float k = shape * (1.0 - t) * fadeIn;
        col = blackbodyColor(T) * (1.0 + 22.0 * clamp(local, 0.0, 1.0)) * k * soft;
        float aSoot = shape * smoothstep(0.45, 1.0, t) * 0.35 * soot * (1.0 - t);
        col += float3(0.02) * aSoot;
        alpha = aSoot * soft;
    } else {
        float3 alb;
        float a;
        if (kind == 1) {            // smoke: soot-dependent grey, thinning as it spreads
            alb = mix(float3(0.66, 0.64, 0.62), float3(0.06, 0.055, 0.05), soot);
            a = mix(0.38, 0.7, soot) * pow(1.0 - t, 1.2);
        } else if (kind == 5) {     // spray: white droplets, thinning as they fall back
            alb = float3(0.92, 0.95, 0.98);
            a = 0.62 * (1.0 - t);
        } else if (kind == 6) {     // steam: bright white, dissolving
            alb = float3(0.95, 0.96, 0.98);
            a = 0.42 * pow(1.0 - t, 1.4);
        } else if (kind == 8) {     // lunar regolith: dark grey grains, thin (no air: it never billows into a cloud)
            alb = float3(0.30, 0.29, 0.28);
            a = 0.34 * (1.0 - t) * (1.0 - t);
        } else {                    // dust / ejecta
            alb = float3(0.50, 0.44, 0.37);
            a = 0.34 * (1.0 - t);
        }
        alpha = dens * a * fadeIn * soft;
        col = crashLitGas(alb, in.corner, r, n, in.worldPos, f) * alpha;
    }
    o.color = float4(col, alpha);
    return o;
}

// ---------------------------------------------------------------- ground effects

struct CrashDecalOut {
    float4 position [[position]];
    uint index [[flat]];
};

constant float3 kCrashCube[8] = {
    float3(-1, -1, -1), float3(1, -1, -1), float3(1, 1, -1), float3(-1, 1, -1),
    float3(-1, -1, 1), float3(1, -1, 1), float3(1, 1, 1), float3(-1, 1, 1)
};
constant ushort kCrashCubeIdx[36] = {
    0, 2, 1, 0, 3, 2,  4, 5, 6, 4, 6, 7,  0, 1, 5, 0, 5, 4,
    3, 7, 6, 3, 6, 2,  0, 4, 7, 0, 7, 3,  1, 2, 6, 1, 6, 5
};

inline void crashBasis(float3 up, thread float3& t1, thread float3& t2) {
    float3 ref = abs(up.y) < 0.9 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0);
    t1 = normalize(cross(up, ref));
    t2 = cross(up, t1);
}

vertex CrashDecalOut crashDecalVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                      constant FrameUniforms& f [[buffer(1)]],
                                      const device CrashDecal* decals [[buffer(2)]]) {
    CrashDecal d = decals[iid];
    float3 up = normalize(d.b.xyz);
    float3 t1, t2;
    crashBasis(up, t1, t2);
    float3 c = kCrashCube[kCrashCubeIdx[vid % 36u]];
    float R = d.a.w;
    float band = d.c.w;
    float3 p = d.a.xyz + t1 * (c.x * R) + up * (c.y * band) - t2 * (c.z * R);   // (t1, up, −t2) right-handed: same winding as Plume.metal's box
    CrashDecalOut o;
    o.position = f.viewProj * float4(p, 1.0);
    o.index = iid;
    return o;
}

fragment CrashTransOut crashDecalFragment(CrashDecalOut in [[stage_in]],
                                          constant FrameUniforms& f [[buffer(1)]],
                                          const device CrashDecal* decals [[buffer(2)]],
                                          depth2d<float> depth [[texture(0)]],
                                          texture3d<float> noiseTex [[texture(1)]]) {
    CrashTransOut o;
    o.distort = float4(0.0);
    CrashDecal d = decals[in.index];
    uint2 px = uint2(in.position.xy * 2.0);
    float dz = depth.read(min(px, uint2(depth.get_width() - 1, depth.get_height() - 1)));
    if (dz <= 0.0) discard_fragment();                       // sky (reversed-Z: 0 = nothing drawn)
    float2 uv = (float2(px) + 0.5) * f.screen.zw;
    float4 w = f.invViewProj * float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, dz, 1.0);
    float3 p = w.xyz / w.w;                                  // camera-relative scene point
    float3 up = normalize(d.b.xyz);
    float3 rel = p - d.a.xyz;
    float h = dot(rel, up);
    float band = d.c.w;
    if (abs(h) > band) discard_fragment();
    float R = max(d.a.w, 0.01);
    float r = length(rel - up * h) / R;
    if (r > 1.0) discard_fragment();
    int kind = int(d.b.w + 0.5);
    float t = clamp(d.c.x, 0.0, 1.0);
    float strength = d.c.y;
    float seed = d.c.z;
    float3 t1, t2;
    crashBasis(up, t1, t2);
    float2 q = float2(dot(rel, t1), dot(rel, t2)) / R;
    float2 nb = noiseBase(noiseTex, float3(q * 0.9 + seed * 5.1, seed * 2.3));
    float n = nb.r * 0.7 + nb.g * 0.3;
    float hfade = 1.0 - smoothstep(0.6, 1.0, abs(h) / band);
    float3 col = float3(0.0);
    float alpha = 0.0;
    if (kind == 0) {
        // scorch: soot-black centre, ragged edge, burnt streaks radiating out; embers glowing for the first ~40 s
        float ang = atan2(q.y, q.x);
        float streak = 0.5 + 0.5 * sin(ang * 23.0 + seed * 40.0) * sin(ang * 7.0 + seed * 13.0);
        float m = smoothstep(1.0, 0.25, r + (0.5 - n) * 0.55 - streak * 0.12 * r);
        float age = t * 900.0;
        float fin = clamp(age / 1.2, 0.0, 1.0);
        float fout = 1.0 - smoothstep(0.75, 1.0, t);
        alpha = m * 0.86 * strength * fin * fout * hfade;
        col = float3(0.014, 0.012, 0.010) * alpha;
        float ember = (1.0 - smoothstep(4.0, 40.0, age)) * smoothstep(0.55, 0.85, n) * m * (1.0 - r);
        float T = mix(800.0, 1350.0, ember);
        col += blackbodyColor(T) * glowIntensity(T) * ember * 2.0 * strength * hfade;
    } else if (kind == 1) {
        // shock ring: a dusty bright front racing outward, heat haze behind it
        float rr = pow(t, 0.55);
        float wdt = 0.035 + 0.07 * t;
        float x = (r - rr) / wdt;
        float ring = exp(-x * x) * (0.75 + 0.5 * n);
        float k = (1.0 - t) * (1.0 - t) * hfade;
        col = float3(1.0, 0.86, 0.66) * ring * k * 4.0;
        alpha = ring * k * 0.3;
        col += float3(0.55, 0.50, 0.44) * alpha;
        o.distort = float4(ring * k * 0.6, 0.0, 0.0, 0.0);
    } else {
        // foam ring on the water: white churned water spreading out and breaking up
        float rr = 0.25 + 0.75 * sqrt(t);
        float x = (r - rr) / (0.12 + 0.2 * t);
        float ring = exp(-x * x);
        float inner = smoothstep(rr, 0.0, r) * 0.45 * (1.0 - t);
        float foam = smoothstep(0.35, 0.75, n + 0.25 * (1.0 - t));
        alpha = clamp((ring + inner) * foam, 0.0, 1.0) * 0.7 * (1.0 - t) * strength * hfade;
        float3 lit = f.lightColor.rgb * f.lightDir.w * 0.35 + float3(0.4, 0.45, 0.5) * f.sky.w * f.ambient.rgb;
        col = float3(0.92, 0.95, 0.97) * lit * alpha;
    }
    o.color = float4(col, alpha);
    return o;
}
