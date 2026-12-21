#include "ShaderCommon.h"

// GPU particle system: fixed-size ring buffer of GPUParticle, spawned from a small per-frame CPU queue,
// integrated + collided here (radial wall-jet flow field, buoyancy, gravity, collisions with the pad,
// flame-trench walls and stand legs via siteSDF), and drawn as camera-facing billboards into the
// half-resolution translucent target.

kernel void particleSpawn(device GPUParticle* parts [[buffer(0)]],
                          const device ParticleSpawn* sp [[buffer(1)]],
                          constant ParticleSimUniforms& u [[buffer(2)]],
                          uint id [[thread_position_in_grid]]) {
    if (id >= uint(u.counts.y)) return;
    ParticleSpawn s = sp[id];
    uint slot = min(s.slot.x, uint(u.counts.x) - 1u);
    parts[slot] = s.p;
}

// Gas velocity the particle is dragged toward: radial wall jet hugging the pad, lifting at its edge,
// entrainment toward the column above it.
inline float3 flowAt(float3 pos, constant ParticleSimUniforms& u) {
    float2 rel = pos.xz - u.imp.xz;
    float r = max(length(rel), 0.01);
    float2 er = rel / r;
    float rj = u.jet.x, rw = max(u.jet.y, 1.0), u0 = u.jet.z;
    float asym = max(1.0 + 2.5 * u.tilt.z * dot(er, u.tilt.xy), 0.25);
    float hgt = max(pos.y - u.imp.y, 0.0);
    float delta = 0.4 + 0.09 * r;
    if (hgt < delta * 3.0 && r < rw * 1.8) {
        float sp = u0 * asym * pow(min(1.0, rj / r), 0.8) * exp(-hgt / (delta * 2.0));
        float lift = r > rw * 0.6 ? 0.35 * sp : 0.05 * sp;
        return float3(er.x * sp, lift, er.y * sp) * u.counts.w + u.wind.xyz;
    }
    // entrainment toward the jet column higher up, weak buoyant drift everywhere, carried by the wind
    return float3(-er.x * 0.8, 0.4, -er.y * 0.8) * u.counts.w + u.wind.xyz;
}

kernel void particleUpdate(device GPUParticle* parts [[buffer(0)]],
                           constant ParticleSimUniforms& u [[buffer(2)]],
                           constant SiteShapes& site [[buffer(3)]],
                           uint id [[thread_position_in_grid]]) {
    if (id >= uint(u.counts.x)) return;
    GPUParticle q = parts[id];
    if (q.posLife.w <= 0.0) return;
    float dt = u.imp.w;
    float age = q.velAge.w + dt;
    if (age >= q.posLife.w) {
        q.posLife.w = 0.0;
        parts[id] = q;
        return;
    }
    float3 pos = q.posLife.xyz;
    float3 vel = q.velAge.xyz;
    int kind = int(q.params.x + 0.5);
    float life = q.posLife.w;
    bool ballistic = (kind == 3 || kind == 4 || kind == 5 || kind == 6 || kind == 8);
    if (kind == 9) {
        // RCS ice crystals, relative to the craft's centre of mass in a frame falling with it: in vacuum they keep
        // drifting straight away (gravity pulls them and the craft alike), a burning engine leaves them behind (the
        // craft's thrust is not theirs), in air they are braked onto the airflow. No collisions.
        float air = u.craftAir.w;
        vel -= u.craftAccel.xyz * dt;
        vel += (u.craftAir.xyz - vel) * min(1.0, 22.0 * air * dt);
        q.posLife.xyz = pos + vel * dt;
        q.velAge = float4(vel, age);
        parts[id] = q;
        return;
    }
    if (kind == 7) {
        // RCS cold gas: braked by the air it is fired into (drag ∝ √ρ, params.x = 7 + 0.45 × air fraction, air at
        // rest in this Earth-fixed frame); in vacuum (air 0) it keeps flying with the vehicle. No buoyancy.
        float air = clamp((q.params.x - 7.0) / 0.45, 0.0, 1.0);
        vel *= 1.0 - min(1.0, 22.0 * air * dt);
    } else if (ballistic) {
        vel *= 1.0 - min(1.0, 0.25 * dt);
        vel.y -= 9.81 * dt;
    } else if (kind == 0 && q.params.x > 0.02) {
        // fog of chilled air off a cryogenic wall (GameEngine+Frost.swift): params.x = 0.05 + 0.4 × (seconds on the cold
        // wall / 40). On the wall the sheet is re-chilled as it runs down (~2.5 m/s, held in the wall's still boundary
        // layer, out of the wind). Past the cold band it is a dense plume (g' ≈ g·ΔT/T ≈ 2 m/s²) that keeps falling
        // while it mixes and warms (e-folding 8 s) and drifts with the wind
        float wallT = (q.params.x - 0.05) / 0.4 * 40.0;
        if (age < wallT) {
            float3 tgt = float3(0.0, -2.5, 0.0);
            vel += (tgt - vel) * min(1.0, 1.5 * dt);
        } else {
            float cold = exp(-(age - wallT) / 8.0);
            vel += (flowAt(pos, u) - vel) * min(1.0, 0.5 * dt);
            vel.y -= 2.0 * cold * dt;
        }
        float s = q.params.w * 6.2831853;
        vel.xz += float2(sin(age * 1.3 + s), cos(age * 1.1 + s * 1.7)) * 0.4 * dt;
    } else {
        float3 w = flowAt(pos, u);
        float k = kind == 0 ? 1.6 : (kind == 1 ? 2.5 : 0.9);
        vel += (w - vel) * min(1.0, k * dt);
        if (kind == 0) vel.y -= 0.9 * dt;                                 // cold vapour sinks
        else if (kind == 1) vel.y -= 1.5 * dt;                            // grit settles
        else vel.y += 1.6 * dt * (1.0 - age / life);                      // hot gas / steam rises
        // gentle turbulence so billows don't move in lock-step
        float s = q.params.w * 6.2831853;
        vel.xz += float2(sin(age * 1.3 + s), cos(age * 1.1 + s * 1.7)) * 0.6 * dt;
    }
    float3 np = pos + vel * dt;
    // collisions: never pass through the pad, trench walls or legs
    float rad = ballistic ? 0.03 : 0.15;
    bool outdoor = u.axis.w > 0.5;
    float d = outdoor ? siteSDF(np, site) : np.y;
    if (d < rad) {
        float3 n = outdoor ? siteNormal(np, site) : float3(0.0, 1.0, 0.0);
        np += n * (rad - d);
        float vn = dot(vel, n);
        if (vn < 0.0) {
            float3 vt = vel - n * vn;
            if (kind == 8) {
                // a water jet hitting concrete or steel bursts into spray and runs off: becomes a short-lived puff
                q.params = float4(6.0, q.params.z * 1.4 + 0.2, q.params.z * 4.0 + 0.6, q.params.w);
                life = age + 0.45 + 0.4 * q.params.w;
                q.posLife.w = life;
                vel = vt * 0.45 + n * (0.8 + 2.0 * q.params.w);
            } else if (ballistic) {
                vel = vt * 0.7 - n * vn * 0.3;                            // bounce, lose energy
            } else if (kind == 0 && q.params.x > 0.02) {
                // cold fog landing: its fall turns into a low gravity current spreading over the surface
                float tl = length(vt);
                float3 sd = tl > 0.05 ? vt / tl : float3(np.x - u.imp.x, 0.0, np.z - u.imp.z) + float3(1e-3, 0.0, 0.0);
                sd -= n * dot(sd, n);
                sd *= rsqrt(max(dot(sd, sd), 1e-6));
                vel = vt + sd * (-vn) * 0.8;
            } else {
                vel = vt * 1.05;                                          // gas slides along the surface
            }
        }
    }
    q.posLife.xyz = np;
    q.velAge = float4(vel, age);
    parts[id] = q;
}

// ---------- rendering ----------
struct ParticleVOut {
    float4 position [[position]];
    float2 corner;
    float4 color;          // rgb albedo (lit) or emission (additive), a opacity
    float4 params;         // x lit, y seed, z soft edge (1) / hard (0), w kind
    float3 worldPos;       // camera-relative
    float size;
    float age;
};

vertex ParticleVOut particleVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                   constant FrameUniforms& f [[buffer(1)]],
                                   const device GPUParticle* parts [[buffer(2)]],
                                   constant ParticleSimUniforms& u [[buffer(3)]]) {
    ParticleVOut o;
    GPUParticle pp = parts[iid];
    o.corner = float2(0.0);
    o.color = float4(0.0);
    o.params = float4(0.0);
    o.worldPos = float3(0.0);
    o.size = 0.0;
    o.age = 0.0;
    if (pp.posLife.w <= 0.0 || iid >= uint(u.counts.x)) {
        o.position = float4(0.0, 0.0, -2.0, 1.0);     // culled
        return o;
    }
    int kind = int(pp.params.x + 0.5);
    float life = pp.posLife.w;
    float age = pp.velAge.w;
    float t = clamp(age / life, 0.0, 1.0);
    float size = mix(pp.params.y, pp.params.z, sqrt(t));
    float fadeIn = min(1.0, age / 0.15);
    float seed = pp.params.w;
    float rich = u.counts.z;
    float4 color;
    float lit = 1.0;
    float softEdge = 1.0;
    if (kind == 0) {
        // cold-wall fog (params.x > 0.02) stays dense until it has spread over the ground, then thins out
        float fo = pp.params.x > 0.02 ? (1.0 - t * t) : (1.0 - t) * (1.0 - t);
        color = float4(0.92, 0.94, 0.97, 0.24 * fadeIn * fo);
    } else if (kind == 1) {
        color = float4(0.55, 0.50, 0.45, 0.11 * fadeIn * (1.0 - t));
    } else if (kind == 2) {
        float a = 0.11 * fadeIn * (1.0 - t) * min(1.0, (1.0 - t) * 3.0);
        color = float4(0.82, 0.80, 0.78, a);
    } else if (kind == 7) {
        // RCS N2 puff: dense white in air, dissipating; in vacuum a faint, quickly fading wide cone
        float air = clamp((pp.params.x - 7.0) / 0.45, 0.0, 1.0);
        float dense = min(air * 8.0, 1.0);
        float fin = min(1.0, age / 0.02);
        float a = mix(0.20, 0.55, dense) * fin * pow(1.0 - t, mix(2.2, 1.3, dense));
        color = float4(0.95, 0.97, 1.0, a);
    } else if (kind == 9) {
        // RCS ice crystal: a tiny sunlit glint (frozen N₂), brightest looking toward the Sun (forward scattering),
        // twinkling as it tumbles, fading over its life; emitted light, so it reads against black space
        float3 relC = pp.posLife.xyz + u.craft.xyz;
        float3 sunC = f.lightColor.rgb * f.lightDir.w;
        float fwdS = 0.35 + 1.8 * pow(max(dot(normalize(relC), normalize(f.lightDir.xyz)), 0.0), 6.0);
        float tw = 0.45 + 0.55 * abs(sin(age * (9.0 + 23.0 * seed) + seed * 40.0));
        float fin = min(1.0, age / 0.05);
        color = float4(float3(0.92, 0.96, 1.0) * sunC * 0.55 * fwdS * tw * fin * (1.0 - t) * (1.0 - t), 0.0);
        lit = 0.0; softEdge = 0.0;
    } else if (kind == 6) {
        // sea spray: white droplets, thinning as they fall back
        color = float4(0.93, 0.96, 1.0, 0.55 * fadeIn * (1.0 - t));
    } else if (kind == 8) {
        // liquid water: a clear, glassy streak (shaded in the fragment: reflections, sun glints, refraction)
        color = float4(0.80, 0.90, 0.95, 0.62 * min(1.0, age / 0.03) * (1.0 - t * t));
        softEdge = 0.0;

    } else if (kind == 3) {
        float heat = 1.0 - t;
        color = float4(14.0 * heat + 2.0, 6.0 * heat * heat + 0.6, 1.5 * heat * heat * heat + 0.1, 0.0);
        // engine-rich: hot sparks pick up the copper-green of the eroding liner
        color.rgb = mix(color.rgb, float3(3.0 * heat + 0.4, 12.0 * heat + 1.2, 3.5 * heat * heat + 0.3), clamp(rich, 0.0, 1.0) * 0.7);
        lit = 0.0; softEdge = 0.0;
    } else if (kind == 5) {
        // copper burning: vivid green / white sparks; brighter and greener the more engine-rich the mixture
        // (the green-spark emitter only runs while engineRich > 0.15, so this ramps from its onset)
        float heat = 1.0 - t;
        float rk = clamp(rich, 0.0, 1.0);
        color = float4(2.0 * heat * heat + 0.3, 16.0 * heat + 1.5, 5.0 * heat * heat + 0.4, 0.0) * (0.55 + 0.9 * rk);
        color.rgb = mix(color.rgb, color.ggg * float3(0.85, 1.0, 0.9), (1.0 - heat) * 0.25 * (1.0 - rk));   // cooling: whiter
        lit = 0.0; softEdge = 0.0;
    } else {
        // debris: dark, glowing green-hot while the liner burns
        color = float4(0.08, 0.075, 0.07, 0.95 * (1.0 - t * t));
        softEdge = 0.0;
    }
    float3 rel = pp.posLife.xyz - f.cameraWorld.xyz;
    if (kind == 9) {
        if (u.craft.w < 0.5) {                          // no craft this frame (left the flight): not drawn
            o.position = float4(0.0, 0.0, -2.0, 1.0);
            return o;
        }
        rel = pp.posLife.xyz + u.craft.xyz;
        // at least ~1.5 px wide so far crystals stay visible as fine dust, dimmer as they get smaller than that
        float minS = length(rel) * 0.0011;
        if (size < minS) { color.rgb *= size / minS; size = minS; }
    }
    // stretch fast sparks along their motion (cheap motion blur)
    float2 c = float2(float(vid & 1u), float((vid >> 1u) & 1u)) * 2.0 - 1.0;
    float rot = seed * 6.2831853 + age * (seed - 0.5) * 0.6;
    float2 rc = float2(c.x * cos(rot) - c.y * sin(rot), c.x * sin(rot) + c.y * cos(rot));
    float3 right = float3(f.view[0][0], f.view[1][0], f.view[2][0]);
    float3 up = float3(f.view[0][1], f.view[1][1], f.view[2][1]);
    float3 wp = rel + (right * rc.x + up * rc.y) * size;
    if (kind == 3 || kind == 5 || kind == 8) {
        float3 v = pp.velAge.xyz;
        float3 vs = float3(dot(v, right), dot(v, up), 0.0);
        float sl = length(vs.xy);
        if (sl > 0.5) {
            float2 dir = vs.xy / sl;
            // water: streaks as long as the jet travels in ~1/30 s (the eye's blur), so the jets read as ropes of water
            float stretch = kind == 8 ? min(sl * 0.034, 2.6) : min(sl * 0.016, 1.2);
            float along = c.x * dir.x + c.y * dir.y;
            wp = rel + (right * c.x + up * c.y) * size + (right * dir.x + up * dir.y) * along * stretch;
        }
    }
    o.position = f.viewProj * float4(wp, 1.0);
    o.corner = c;
    o.color = color;
    o.params = float4(lit, seed, softEdge, float(kind));
    o.worldPos = wp;
    o.size = size;
    o.age = age;
    return o;
}

struct TransOut {
    float4 color [[color(0)]];
    float4 distort [[color(1)]];
};

fragment TransOut particleFragment(ParticleVOut in [[stage_in]],
                                   constant FrameUniforms& f [[buffer(1)]],
                                   depth2d<float> depth [[texture(0)]],
                                   texture3d<float> noiseTex [[texture(1)]]) {
    TransOut o;
    o.distort = float4(0.0);
    float r = length(in.corner);
    if (r > 1.0) discard_fragment();
    float seed = in.params.y;
    float shape;
    float n = 0.5;
    if (in.params.z > 0.5) {
        // billowy puff: Perlin-Worley eroded disc, slowly evolving
        float3 np = float3(in.corner * 0.32 + seed * 7.3, seed * 3.1 + in.age * 0.04);
        float2 nb = noiseBase(noiseTex, np);
        n = nb.r * 0.75 + nb.g * 0.25;
        shape = smoothstep(1.0, 0.2, r + (0.55 - n) * 1.1);
    } else {
        shape = smoothstep(1.0, 0.0, r);
    }
    // soft depth fade against the scene (translucent target is half resolution)
    uint2 px = uint2(in.position.xy * 2.0);
    float dz = depth.read(min(px, uint2(depth.get_width() - 1, depth.get_height() - 1)));
    float sd = 1e9;
    if (dz > 0.0) {                       // reversed-Z
        float2 uv = (float2(px) + 0.5) * f.screen.zw;
        float4 w = f.invViewProj * float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, dz, 1.0);
        sd = length(w.xyz / w.w);
    }
    float soft = clamp((sd - length(in.worldPos)) / max(in.size * 0.6, 0.15), 0.0, 1.0);
    float alpha = in.color.a * shape * soft;
    float3 col;
    if (in.params.w > 7.5 && in.params.w < 8.5) {
        // liquid water: a glassy rope. Normal across the streak; the sky mirrored at the rims (Fresnel), a hard sun
        // glint, the scene behind bent by refraction (distortion target), a faint blue-green body
        float3 right = float3(f.view[0][0], f.view[1][0], f.view[2][0]);
        float3 up = float3(f.view[0][1], f.view[1][1], f.view[2][1]);
        float3 V = normalize(-in.worldPos);
        float3 N = normalize(right * in.corner.x + up * in.corner.y + V * sqrt(max(1.0 - r * r, 0.05)));
        float3 L = normalize(f.lightDir.xyz);
        float NoV = clamp(dot(N, V), 0.0, 1.0);
        float F = 0.02 + 0.98 * pow(1.0 - NoV, 5.0);
        float3 skyC = skyRadiance(normalize(reflect(-V, N) + float3(0.0, 0.05, 0.0)), f.sky.x, f.sky.y, f.sky.z, f.sunDir.xyz);
        float3 H = normalize(L + V);
        float glint = pow(max(dot(N, H), 0.0), 220.0) * 40.0;
        float3 sunC = f.lightColor.rgb * f.lightDir.w;
        float3 body = float3(0.05, 0.10, 0.11) * (sunC * 0.25 * max(dot(N, L) * 0.5 + 0.5, 0.0) + f.ambient.rgb * f.sky.w * 0.5);
        float a = alpha * mix(0.35, 1.0, F);
        col = (skyC * F + sunC * glint * 0.02 + body) * a + float3(0.7, 0.75, 0.8) * sunC * 0.04 * alpha * (1.0 - NoV);
        o.distort = float4(alpha * 0.35, 0.0, 0.0, 0.0);
        o.color = float4(col, a);
        return o;
    }
    if (in.params.x > 0.5) {
        // sphere-ish normal from the billboard corner: lit tops, darker bases, warm flame light from below
        float3 right = float3(f.view[0][0], f.view[1][0], f.view[2][0]);
        float3 up = float3(f.view[0][1], f.view[1][1], f.view[2][1]);
        float3 V = normalize(-in.worldPos);
        float3 N = normalize(right * in.corner.x + up * in.corner.y + V * sqrt(max(1.0 - r * r, 0.05)));
        float3 L = normalize(f.lightDir.xyz);
        float wrap = clamp((dot(N, L) + 0.6) / 1.6, 0.0, 1.0);
        float dens = 0.55 + 0.9 * n;
        float3 sun = f.lightColor.rgb * f.lightDir.w * (0.18 + 0.42 * wrap) * mix(1.0, 0.75, dens - 0.55);
        float3 amb = mix(float3(0.22, 0.21, 0.20), float3(0.48, 0.52, 0.58), N.y * 0.5 + 0.5) * f.sky.w * f.ambient.rgb;
        float3 lit = sun + amb;
        for (int li = 0; li < 2; li++) {
            float4 pl = li == 0 ? f.plumeLight0 : f.plumeLight1;
            float3 pc = li == 0 ? f.plumeLight0Color.rgb : f.plumeLight1Color.rgb;
            float3 Lv = pl.xyz - in.worldPos;
            float d2 = max(dot(Lv, Lv), 1.0);
            float3 Ln = Lv * rsqrt(d2);
            float facing = clamp(dot(N, Ln) * 0.5 + 0.5, 0.0, 1.0);
            float fwd = 0.5 + 0.8 * pow(max(dot(Ln, -V), 0.0), 3.0);
            lit += pc * pl.w / d2 * (0.35 + 0.65 * facing) * fwd * 0.6;
        }
        col = in.color.rgb * lit * alpha;   // premultiplied
        o.distort = float4(alpha * 0.04, 0.0, 0.0, 0.0);
    } else {
        col = in.color.rgb * shape * soft;  // additive emitter (alpha 0)
    }
    o.color = float4(col, alpha);
    return o;
}
