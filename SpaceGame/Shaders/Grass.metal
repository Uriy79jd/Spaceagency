#include "ShaderCommon.h"
#include "PotLight.h"

// GPU-instanced coastal grass. No instance buffer: every instance id maps to a cell of a grid CENTRED ON THE CAMERA
// (snapped to the cell size so blades never swim, and the same whichever way the camera looks — turning the view
// never moves the patch), jittered by a hash. Tufts behind the camera are dropped in the vertex shader. Blades
// shrink to nothing toward the edge of the patch (LOD), follow padGroundCover (the same cover the terrain paints
// under them) and are culled on the concrete (stand apron + ploughed ring, TV-1 pad/trench, landing zone). Wind sway, plus the exhaust blast: blades within the wall-jet radius of
// the ImpingementSystem hit point bend outward and flatten, more the stronger the interaction.

struct GrassParams {
    float4 grid;       // xy grid centre (world xz), z cell size (m), w cells per side
    float4 blast;      // xy impingement point (world xz), z wall-jet radius (m), w ground factor 0..1
    float4 misc;       // x time, y wind x, z wind z, w blast y (height of the hit point)
    float4 band;       // x,y: thinned in over this distance from the camera (m; x = y = 0: from the start); z,w: thinned out
    float4 style;      // x blade width scale
    float4 trample[12]; // Pot: [0] xy where he stands (world xz), z 1 = on the grass, w radius (m); [1…11] his recent
                        // steps: xy world xz, z seconds since, w strength (0 = none). GrassParams.trample (ShaderTypes)
};

struct GrassOut {
    float4 position [[position]];
    float3 worldPos;          // camera-relative
    float3 normal;
    float3 color;
    float ao;
    float tip;                // 0 base … 1 tip
    float4 shadowPos;
};

inline bool onConcrete(float2 p) {
    if (length(p) < 31.0) return true;                                            // stand apron + ploughed ring
    if (p.x > 64.0 && p.x < 156.0 && p.y > -50.0 && p.y < 10.0) return true;      // Mega Bay + apron (MegaBayMesh)
    if (p.x > 14.0 && p.x < 70.0 && abs(p.y) < 8.0) return true;                  // road bay → stand
    if (p.x > -421.0 && p.x < -369.0 && abs(p.y) < 21.0) return true;            // TV-1 pad + trench
    if (abs(p.x + 400.0) < 16.0 && abs(p.y + 300.0) < 16.0) return true;          // landing zone
    if (p.x > -492.0 && p.x < -308.0 && p.y > 62.0 && p.y < 156.0) return true;   // TSR pad apron + trench (LaunchPadLayout)
    if (p.x > -302.0 && p.x < -250.0 && p.y > 58.0 && p.y < 104.0) return true;   // GSE tank farm slab
    return false;
}

/// GPU cull for the grass tufts (Renderer: before the main pass). A tuft is left out only when grassVertex would
/// draw none of its blades anyway: thinned out (LOD) at every distance its blades can stand at, behind the camera
/// (with more margin than the vertex shader's), under the sea or above the snow line, or wholly off the sides of
/// the view (a sphere holding the tallest, most bent tuft). The rest go into ids[] and args[1] (instance count of
/// the indirect draw, zeroed by the CPU each frame), so the field looks exactly the same.
kernel void grassCullKernel(device uint* ids [[buffer(0)]],
                            device atomic_uint* args [[buffer(1)]],
                            constant FrameUniforms& f [[buffer(2)]],
                            constant GrassParams& g [[buffer(3)]],
                            const device float4* gl [[buffer(4)]],
                            constant NatureGround& ng [[buffer(5)]],
                            uint iid [[thread_position_in_grid]]) {
    int n = int(g.grid.w);
    if (iid >= uint(n * n)) return;
    float cell = g.grid.z;
    int ix = int(iid) % n, iz = int(iid) / n;
    float2 cellPos = g.grid.xy + (float2(float(ix), float(iz)) - float(n) * 0.5) * cell;
    float2 cellId = floor(cellPos / cell + 0.5);
    float r1 = hash21(cellId), r2 = hash21(cellId + 17.3);
    float2 root = cellPos + (float2(r1, r2) - 0.5) * cell;          // blade 0; the others stand within 0.13 m of it
    float2 cam = f.cameraWorld.xz;
    float dist = length(root - cam);
    // LOD: the most a blade of this tuft can show (vin grows, vout shrinks with distance); lod is 0 at or below th·0.92
    float dn = max(dist - 0.15, 0.0), df = dist + 0.15;
    float vin = g.band.y > g.band.x ? smoothstep(g.band.x, g.band.y, df) : 1.0;
    float vout = 1.0 - smoothstep(g.band.z, g.band.w, dn);
    float th = hash21(cellId + 5.31);
    if (vin * vout < th * 0.92 - 1e-4) return;
    // behind the camera (grassVertex: −2.5 m; the extra 0.2 m covers the other blades)
    float3 camFwd = -float3(f.view[0][2], f.view[1][2], f.view[2][2]);
    float2 fwdH = camFwd.xz;
    float fl = length(fwdH);
    if (fl > 0.2 && camFwd.y > -0.9 && dot(root - cam, fwdH / fl) < -2.7) return;
    NatureSample gs = natureSample(root, gl, ng);
    if (gs.inside && (gs.h < -1.0 || gs.h > 3500.0)) return;         // grass needs h > −0.06 and h < 3400
    if (natureSnow(root, gs.h, ng) >= 0.85) return;                  // buried under the snowfields (grassVertex)
    // tallest tuft ~1.4 m, bent over at most its own height: all of it within 1.8 m of this centre
    float3 c = float3(root.x, gs.y + 0.6, root.y) - f.cameraWorld.xyz;
    if (sphereOffScreen(f.viewProj, c, 2.6)) return;
    uint slot = atomic_fetch_add_explicit(&args[1], 1u, memory_order_relaxed);
    ids[slot] = iid;
}

vertex GrassOut grassVertex(uint vid [[vertex_id]], uint drawId [[instance_id]],
                            constant FrameUniforms& f [[buffer(1)]],
                            constant GrassParams& g [[buffer(2)]],
                            const device float4* gl [[buffer(3)]],
                            constant NatureGround& ng [[buffer(4)]],
                            const device uint* ids [[buffer(5)]]) {
    GrassOut o;
    uint iid = g.style.y > 0.5 ? ids[drawId] : drawId;               // style.y 1: drawn from the GPU cull list
    int n = int(g.grid.w);
    float cell = g.grid.z;
    int ix = int(iid) % n, iz = int(iid) / n;
    float2 cellPos = g.grid.xy + (float2(float(ix), float(iz)) - float(n) * 0.5) * cell;
    float2 cellId = floor(cellPos / cell + 0.5);
    float r1 = hash21(cellId), r2 = hash21(cellId + 17.3), r3 = hash21(cellId + 41.7), r4 = hash21(cellId + 73.1);
    // a tuft of B blades per cell (B = QualityLevel.grassBlades: 3 / 4 / 5), drawn as one triangle strip with
    // degenerate joins: 7 vertices per blade + 2 per join = 9 B − 2 vertices
    uint blade = vid < 8u ? 0u : (vid - 8u) / 9u + 1u;
    uint jv = vid < 8u ? vid : vid - (8u + 9u * (blade - 1u));
    uint lv = blade == 0u ? min(vid, 6u) : (jv == 0u ? 0u : min(jv - 1u, 6u));
    float fb = float(blade);
    float2 root = cellPos + (float2(r1, r2) - 0.5) * cell
                + (blade == 0u ? float2(0.0) : float2(hash21(cellId + fb * 3.1) - 0.5, hash21(cellId + fb * 5.7) - 0.5) * 0.18);
    r4 = fract(r4 + fb * 0.37);
    r3 = fract(r3 + fb * 0.61);
    // LOD by THINNING, not shrinking: two layers (dense near, sparse wide far) hand over across a band, each tuft
    // fading in or out at its own random distance over a short stretch — no edge where the grass "grows in" as you
    // walk, and the ground under it is painted the same grass (padGroundCover), so the field carries on past the layers
    float2 cam = f.cameraWorld.xz;
    float dist = length(root - cam);
    float vin = g.band.y > g.band.x ? smoothstep(g.band.x, g.band.y, dist) : 1.0;
    float vout = 1.0 - smoothstep(g.band.z, g.band.w, dist);
    float vis = vin * vout;
    float th = hash21(cellId + 5.31);
    float lod = smoothstep(th * 0.92, th * 0.92 + 0.08, vis);
    // behind the camera (a little margin for tall blades leaning into view): not drawn
    float3 camFwd = -float3(f.view[0][2], f.view[1][2], f.view[2][2]);
    float2 fwdH = camFwd.xz;
    float fl = length(fwdH);
    bool behind = fl > 0.2 && dot(root - cam, fwdH / fl) < -2.5 && camFwd.y > -0.9;
    // patchiness (bare spots, taller clumps) and the ground cover the terrain paints (sand flats round the pad)
    float clump = vnoise2(root * 0.25);
    float cover = padGroundCover(root - ng.earth.xy);
    float height = (0.26 + 0.52 * r3) * (0.55 + 0.75 * clump) * lod * mix(0.55, 1.0, cover);   // up to ~1 m in lush clumps
    if (hash21(cellId + 91.7) > cover * 1.05) height = 0.0;
    // ground from the one height function (nature lattice): dry land only, sparse taller dune grass on the sand ridge,
    // none on the open beach / in the water, thinning on steep ground and up toward the snow line
    NatureSample gs = natureSample(root, gl, ng);
    bool dune = gs.padW > 0.5 && gs.xd > 218.0;
    bool grassOK = gs.inside && gs.h > -0.06 && gs.slope < 0.75 && gs.h < 3400.0
        && (gs.padW > 0.5 ? gs.xd < 318.0 : gs.h > 1.2);
    if (dune) {
        float tuft = vnoise2(root * 0.31 + 5.0);                 // tussocks: clumps on the dunes, bare sand between
        grassOK = grassOK && tuft > 0.58 && r4 > 0.35;
        height *= 1.35;
    }
    // thinning out toward the snow line, none on the snowfields (the terrain paints them white: natureSnow)
    float snowy = natureSnow(root, gs.h, ng);
    if (snowy >= 0.85 || hash21(cellId + 3.3) < snowy * 1.2) grassOK = false;
    if (!grassOK) height = 0.0;
    if (behind || onConcrete(root) || height < 0.02) {
        o.position = float4(0.0, 0.0, -2.0, 1.0);          // degenerate, clipped
        o.worldPos = float3(0.0); o.normal = float3(0.0, 1.0, 0.0); o.color = float3(0.0); o.ao = 1.0; o.tip = 0.0;
        o.shadowPos = float4(0.0);
        return o;
    }
    // blade: 7-vertex strip, 3 segments + tip
    uint seg = lv / 2;                  // 0..3
    float side = (lv & 1u) == 0u ? -1.0 : 1.0;
    float t = min(float(seg) / 3.0, 1.0);
    // real blade widths (8–16 mm), never thinner than ~0.6 px so far blades do not shimmer away
    float pixAng = 2.0 / max(f.proj[1][1] * f.screen.y, 1.0);
    float width = max((0.004 + 0.004 * r4) * g.style.x, dist * pixAng * 0.32) * (1.0 - t * 0.8);
    if (seg >= 3) width = 0.0;
    float yaw = r4 * 6.2831853;
    float2 face = float2(cos(yaw), sin(yaw));
    float2 across = float2(-face.y, face.x);
    // wind sway (gusting, travelling across the field)
    float time = g.misc.x;
    float2 wind = g.misc.yz;
    float gust = 0.6 + 0.4 * sin(dot(root, float2(0.11, 0.07)) - time * 1.7) + 0.25 * sin(root.x * 0.9 + time * 3.1 + r1 * 6.0);
    float2 bendDir = wind * 0.08 * gust + face * (0.12 + 0.1 * r2);
    // exhaust blast: radial outward bend + flattening within the wall-jet reach
    float2 rel = root - g.blast.xy;
    float rr = max(length(rel), 0.01);
    float reach = max(g.blast.z, 1.0) * 1.6;
    float blast = g.blast.w * (1.0 - smoothstep(reach * 0.25, reach, rr)) * step(abs(g.blast.w), 1.0);
    blast *= 1.0 - smoothstep(25.0, 70.0, g.misc.w);       // only when the hit point is near the ground
    float flutter = 0.75 + 0.25 * sin(time * 23.0 + r1 * 40.0);
    bendDir += rel / rr * blast * 2.4 * flutter;
    // Pot treading through: the tufts round his boots are pressed down and out, and every step leaves a flattened
    // patch that springs back up over half a minute
    float tread = 0.0;
    if (dist < 35.0 && (g.trample[0].z > 0.5 || g.trample[1].w > 0.0)) {
        float2 tdir = float2(0.0);
        if (g.trample[0].z > 0.5) {
            float2 d0 = root - g.trample[0].xy;
            float r0 = length(d0);
            float k0 = 1.0 - smoothstep(g.trample[0].w * 0.45, g.trample[0].w, r0);
            tread = k0;
            tdir += d0 / max(r0, 0.02) * k0;
        }
        for (int i = 1; i < 12; i++) {
            float4 st = g.trample[i];
            if (st.w <= 0.0) continue;
            float2 d = root - st.xy;
            float rs = length(d);
            float k = (1.0 - smoothstep(0.09, 0.26, rs)) * min(st.w, 1.0) * exp(-st.z / 16.0);
            tread = max(tread, k);
            tdir += d / max(rs, 0.02) * k;
        }
        float tl = length(tdir);
        bendDir += (tl > 1e-4 ? tdir / tl : face) * tread * 2.2;
    }
    float bend = clamp(length(bendDir), 0.0, 1.45);
    float2 bdir = length(bendDir) > 1e-4 ? bendDir / length(bendDir) : face;
    // curved blade: horizontal offset grows ~t², height drops as it bends over
    float ang = bend * t * 1.1;
    float2 off = bdir * height * sin(ang) * t;
    float y = height * t * cos(ang) * (1.0 - 0.55 * blast * t) * (1.0 - 0.5 * tread * t);
    float3 wp = float3(root.x + off.x + across.x * width * side, gs.y - 0.03 + y, root.y + off.y + across.y * width * side);
    float3 rel3 = wp - f.cameraWorld.xyz;
    o.position = f.viewProj * float4(rel3, 1.0);
    o.worldPos = rel3;
    // rounded blade: the normal turns across the width (a folded / cupped leaf), so a blade shades from one edge to
    // the other instead of reading as a flat paper strip
    float3 nrm = normalize(float3(face.x, 0.35 + 0.5 * t, face.y) + float3(across.x, 0.0, across.y) * side * 0.55
                           + float3(bdir.x, 0.0, bdir.y) * 0.3);
    o.normal = nrm;
    // coastal grass in December: mostly green-grey cordgrass / paspalum, a share of dry straw blades, sun-bleached
    // tips; greener in the damp hollows (clump), drier on the rises; scorched near the blast
    float dry = step(0.68 - 0.25 * (1.0 - clump), hash21(cellId * 1.7 + fb * 9.3));
    float3 green = mix(float3(0.20, 0.27, 0.10), float3(0.29, 0.34, 0.15), r2);
    float3 straw = mix(float3(0.58, 0.50, 0.30), float3(0.47, 0.43, 0.25), r2);
    float3 col = mix(green, straw, dry);
    col = mix(col, float3(0.62, 0.56, 0.38), smoothstep(0.55, 1.0, t) * 0.35);           // bleached tip
    if (dune) col = mix(float3(0.62, 0.57, 0.36), float3(0.40, 0.45, 0.24), r2 * 0.6);   // sea-oats / dune grass
    col *= 0.8 + 0.3 * r3;
    float scorch = f.pad.w * (1.0 - smoothstep(4.0, 16.0, length(root - f.pad.xy)));
    col = mix(col, float3(0.08, 0.07, 0.05), clamp(scorch, 0.0, 0.8));
    col *= 1.0 - 0.12 * tread;                               // bruised, the paler undersides turned up
    o.color = col;
    o.ao = 0.3 + 0.7 * t * t;                                // the base of a tuft sits in its own shade
    o.tip = t;
    o.shadowPos = f.lightViewProj * float4(rel3, 1.0);
    return o;
}

fragment float4 grassFragment(GrassOut in [[stage_in]],
                              constant FrameUniforms& f [[buffer(1)]],
                              depth2d<float> shadowMap [[texture(0)]],
                              texturecube<float> envMap [[texture(1)]]) {
    // Build 180 rendered the grass near-black: the two-sided flip (front_facing) pointed the normal of every
    // blade seen from its "back" downward/away from the sun, near-vertical blades got almost no N·L, and the
    // only ambient was 0.35 × the zenith sky (no image-based irradiance like the PBR ground) → ~10× darker
    // than the ground around it. Now: canopy normal facing the viewer, wrapped diffuse + translucency,
    // env-map irradiance (same as the ground) and a ground-bounce term.
    constexpr sampler cmp(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::less_equal);
    constexpr sampler envS(filter::linear, mip_filter::linear);
    float3 V = normalize(-in.worldPos + float3(0.0, 1e-4, 0.0));
    float3 N = normalize(in.normal + float3(0.0, 1e-4, 0.0));
    if (dot(N, V) < 0.0) N = normalize(float3(-N.x, N.y, -N.z));     // face the viewer, keep it pointing up
    N = normalize(mix(N, float3(0.0, 1.0, 0.0), 0.45));                  // grass canopy: half-way to the ground normal
    float3 L = normalize(f.lightDir.xyz);
    // one-tap shadow (bilinear compare)
    float3 sp = in.shadowPos.xyz / max(in.shadowPos.w, 1e-4);
    float2 suv = float2(sp.x * 0.5 + 0.5, 0.5 - sp.y * 0.5);
    float sh = 1.0;
    if (suv.x > 0.0 && suv.x < 1.0 && suv.y > 0.0 && suv.y < 1.0 && sp.z < 1.0) sh = shadowMap.sample_compare(cmp, suv, sp.z - 0.002);
    float ndl = clamp((dot(N, L) + 0.35) / 1.35, 0.0, 1.0);               // wrapped diffuse
    float trans = pow(max(dot(-V, L), 0.0), 3.0) * 0.5;                   // light through thin blades
    float toon = toonOf(f);                                            // cartoony art style (ShaderCommon.h)
    float3 sun = f.lightColor.rgb * f.lightDir.w * (toonSun(ndl, sh, toon) + trans * sh);
    float mips = max(f.misc.y - 1.0, 1.0);
    float3 irr = envMap.sample(envS, N, level(mips)).rgb;
    float3 bounce = float3(0.42, 0.36, 0.25) * f.lightColor.rgb * f.lightDir.w * max(L.y, 0.0) * 0.18;   // sunlit dry ground
    float ao = 0.6 + 0.4 * in.ao;
    float3 gc = toonColor(in.color, toon);
    float3 col = gc * (sun / M_PI_F + (irr + bounce) * f.sky.w * (1.0 + 0.25 * toon)) * ao;
    // waxy sheen on the blades (low gloss), strongest toward the tips
    {
        float3 H = normalize(L + V);
        float nh = max(dot(N, H), 0.0);
        float spec = pow(nh, 24.0) * 0.06 * (0.4 + 0.6 * in.tip) * (1.0 - 0.7 * toon);
        col += f.lightColor.rgb * f.lightDir.w * spec * sh;
    }
    // flame light from the plume
    for (int li = 0; li < 2; li++) {
        float4 pl = li == 0 ? f.plumeLight0 : f.plumeLight1;
        float3 pc = li == 0 ? f.plumeLight0Color.rgb : f.plumeLight1Color.rgb;
        if (pl.w <= 0.0) continue;
        float3 Lv = pl.xyz - in.worldPos;
        float d2 = max(dot(Lv, Lv), 0.25);
        col += in.color * pc * (pl.w / d2) * (0.4 + 0.6 * abs(dot(N, Lv * rsqrt(d2)))) / M_PI_F;
    }
    col += potFloodDiffuse(f, in.worldPos, N, in.color);       // Pot's suit floodlights
    // aerial perspective as on the terrain
    col = aerialPerspective(col, in.worldPos, 0.0, f);
    return float4(col, 1.0);
}
