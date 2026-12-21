#include "ShaderCommon.h"
#include "PotLight.h"

// Trees scattered in clumps around the sites: the scanned tree model (Poly Haven tree_small_02, CC0, converted by
// tools/tree/convert_tree.py — bark and leaf-cluster textures, leaves alpha-cut), varied per instance in size, shape,
// yaw and tint (an olive mesquite-like look ↔ the deeper green of live-oak mottes). No instance buffer: like the grass, every instance id maps
// to a cell of a camera-centred grid snapped to WORLD cells (trees never swim), and a hash of the world cell
// decides presence, species, size, yaw. Two LODs:
//   near  instanced TreeMesh (stems + lumpy canopy), wind sway
//   far   camera-facing impostor quad showing a picture of the SAME tree, baked from the mesh by
//         tools/tree/bake_impostor.py (16 views round the tree, colour + normal + AO), at the same size
// Between lod.x and lod.y the two swap with a screen-space dither cross-fade (no size change, so a tree never
// "grows" out of a blob as you walk up to it); the impostors dither out again at the far edge of the grid.
// Trees are kept back from the stand apron, the TV-1 pad + flame trench and the landing zone.

struct TreeParams {
    float4 grid;   // xy grid centre (world xz, snapped to cells), z cell size (m), w cells per side
    float4 misc;   // x time, y wind x, z wind z, w density 0..1
    float4 lod;    // x near-LOD fade start (m), y near-LOD end / impostor fully in (m), z far fade end (m), w mode (0 near, 1 far)
};

// ---- nature ground lattice (one height source: psHeight = PlanetSurface.height) ----
kernel void natureGroundKernel(device float4* out [[buffer(0)]],
                               constant NatureGround& g [[buffer(1)]],
                               uint2 id [[thread_position_in_grid]]) {
    int N = int(g.grid.w);
    if (int(id.x) >= N || int(id.y) >= N) return;
    float2 xz = g.grid.xy + float2(id) * g.grid.z;
    float R = g.earth.w;
    float2 d = xz - g.earth.xy;                                    // horizontal offset from the pad's vertical (m)
    float dd = dot(d, d);
    float sq = sqrt(R * R + dd);
    float3 n = float3(d.x, R, d.y) / sq;
    float h = psHeight(n);
    // surface point along n: y = Ec.y + n.y (R + h), written cancellation-free (R (1 − n.y) = R dd / (sq (sq + R)))
    float y = g.earth.z + n.y * h - R * dd / (sq * (sq + R));
    float xd = fma(0.45, n.x, 0.893 * n.z) * R;                    // PlanetSurface.coastDir
    float padW = 1.0 - psSmooth(8.869e-07, 253685.25, psPadDist2(n));
    out[id.y * uint(N) + id.x] = float4(y, h, xd, padW);
}

/// Where a tree may stand: dry land, not the beach / dunes (sand), not steeper than ~24°, below the tree line.
inline bool treeGroundOK(NatureSample s) {
    if (!s.inside || s.h < -0.06 || s.slope > 0.45 || s.h > 2800.0) return false;
    if (s.padW > 0.5) return s.xd < 212.0;                         // pad plane: stop short of the dunes
    return s.h > 2.5;                                               // elsewhere: clear of the beach / waterline
}

struct TreeInst {
    float2 root;
    float scale;
    float yaw;
    float oak;       // 0 mesquite … 1 live oak
    float seed;
    float groundY;   // world y of the ground at the root (lattice)
    float sink;      // trunk sunk this far below it (slopes / lattice error)
    bool valid;
};

inline bool treeExcluded(float2 p) {
    if (length(p) < 85.0) return true;                                                        // test stand + apron
    if (p.x > 40.0 && p.x < 190.0 && p.y > -85.0 && p.y < 45.0) return true;                  // Mega Bay (MegaBayMesh) + apron
    if (p.x > 0.0 && p.x < 70.0 && abs(p.y) < 20.0) return true;                              // road bay → stand
    if (p.x > -470.0 && p.x < -330.0 && abs(p.y) < 55.0) return true;                         // TV-1 pad + trench
    if (length(p - float2(-400.0, -300.0)) < 48.0) return true;                               // landing zone
    if (p.x > -560.0 && p.x < -190.0 && p.y > 0.0 && p.y < 230.0) return true;                // TSR launch complex + clear zone (Renderer/Pad)
    if (abs(p.x + 400.0) < 9.0 && p.y < 0.0 && p.y > -300.0) return true;                     // pad → LZ crawler path
    return false;
}

inline TreeInst treeInstance(uint iid, constant TreeParams& g, const device float4* gl, constant NatureGround& ng) {
    TreeInst t;
    int n = int(g.grid.w);
    float cell = g.grid.z;
    int ix = int(iid) % n, iz = int(iid) / n;
    float2 cellPos = g.grid.xy + (float2(float(ix), float(iz)) - float(n) * 0.5) * cell;
    float2 cellId = floor(cellPos / cell + 0.5);
    float r1 = hash21(cellId * 1.31 + 3.7), r2 = hash21(cellId * 0.71 + 11.3), r3 = hash21(cellId + 29.1), r4 = hash21(cellId + 57.9);
    // clumped: mottes / thickets with open grass between (two noise scales)
    float clump = vnoise2(cellId * cell * 0.011) * 0.7 + vnoise2(cellId * cell * 0.043 + 7.0) * 0.3;
    float p = g.misc.w * smoothstep(0.38, 0.72, clump);
    t.root = cellId * cell + (float2(r1, r2) - 0.5) * cell * 0.8;
    NatureSample gs = natureSample(t.root, gl, ng);
    t.groundY = gs.y;
    t.sink = 0.25 + 2.2 * gs.slope;
    // the tree line follows the snow line (PotColliders.treeGroundOK keeps the trunks in step)
    t.valid = r3 < p && !treeExcluded(t.root) && treeGroundOK(gs) && natureSnow(t.root, gs.h, ng) < 0.35;
    t.oak = smoothstep(0.6, 0.75, clump) * step(0.45, r4);          // oaks in the dense heart of a motte
    t.scale = mix(0.85, 1.6, r4) * mix(1.0, 1.15, t.oak);           // 3.9…8.5 m tall (PotColliders keeps in step)
    t.yaw = r1 * 6.2831853;
    t.seed = r2;
    return t;
}

struct TreeOut {
    float4 position [[position]];
    float3 worldPos;           // camera-relative
    float3 normal;
    float3 color;
    float ao;
    float2 quad;               // impostor: quad coordinates (-1…1, 0…1); near: unused
    float leaf;                // 1 canopy, 0 wood
    float shell;               // canopy: 0 inner … 1 outer surface of the crown (breaks up the silhouette)
    float4 shadowPos;
    float4 imp;                // x near↔impostor dither fade (0 near … 1 impostor); impostor: y view 0…16, z yaw, w bark tint
};

// impostor atlas layout (tools/tree/bake_impostor.py): 16 views in a 4 × 4 grid, each cell u ∈ ±HALF_W, v from V0
constant float kImpHalfW = 2.95;
constant float kImpV0 = -0.25;
constant float kImpViews = 16.0;

/// Per-tree crown shape: broader, lower crowns for the oaks, taller and lighter for the rest (near mesh and impostor).
inline float2 treeShape(TreeInst t) {
    return float2(mix(0.92, 1.18, t.oak) * (0.9 + 0.2 * t.seed), mix(1.06, 0.9, t.oak));
}

inline float3 leafColor(float oak, float v) {
    // the scanned leaf texture's average (linear) with the same per-tree tints the near trees get
    float3 tex = float3(0.092, 0.153, 0.046);
    return tex * mix(float3(1.08, 1.04, 0.82), float3(0.82, 0.92, 0.78), oak) * (0.9 + 0.2 * v);
}

/// GPU cull for the near trees (Renderer: before the main pass). Keeps only the instances treeVertex would draw
/// (a tree stands in the cell and has not yet handed over to its impostor) whose bounding sphere reaches into the
/// view, packed into ids[]; args[1] is the instance count of the indirect draw (zeroed by the CPU each frame).
/// The same treeInstance() decides, so exactly the same trees are drawn, only the hidden ones are not computed.
/// cp: x instances (treeNear²), y radius of the unscaled tree mesh round its root (m).
kernel void treeCullKernel(device uint* ids [[buffer(0)]],
                           device atomic_uint* args [[buffer(1)]],
                           constant FrameUniforms& f [[buffer(2)]],
                           constant TreeParams& g [[buffer(3)]],
                           const device float4* gl [[buffer(4)]],
                           constant NatureGround& ng [[buffer(5)]],
                           constant float4& cp [[buffer(6)]],
                           uint iid [[thread_position_in_grid]]) {
    if (iid >= uint(cp.x)) return;
    TreeInst t = treeInstance(iid, g, gl, ng);
    if (!t.valid) return;
    float dist = length(t.root - f.cameraWorld.xz);
    if (smoothstep(g.lod.x, g.lod.y, dist) > 0.995) return;          // treeVertex drops these (> 0.99)
    float2 shp = treeShape(t);
    // mesh × crown shape × size, plus the widest wind lean and leaf flutter, plus a metre to spare
    float rad = cp.y * t.scale * max(shp.x, shp.y) + length(g.misc.yz) * 0.2 * t.scale + 1.5;
    float3 c = float3(t.root.x, t.groundY - t.sink * t.scale, t.root.y) - f.cameraWorld.xyz;
    if (sphereOffScreen(f.viewProj, c, rad)) return;
    uint slot = atomic_fetch_add_explicit(&args[1], 1u, memory_order_relaxed);
    ids[slot] = iid;
}

vertex TreeOut treeVertex(VertexIn in [[stage_in]], uint drawId [[instance_id]],
                          constant FrameUniforms& f [[buffer(1)]],
                          constant TreeParams& g [[buffer(2)]],
                          const device float4* gl [[buffer(3)]],
                          constant NatureGround& ng [[buffer(4)]],
                          const device uint* ids [[buffer(5)]]) {
    uint iid = g.lod.w > 0.5 ? ids[drawId] : drawId;                 // lod.w 1: drawn from the GPU cull list
    // the scanned tree (Resources/Models/tree_small_02.bin, tools/tree/convert_tree.py): position.w = ambient
    // occlusion, normal.w = wind sway weight, uv.xy = texture coordinates, uv.z = material (0 trunk, 1 branches,
    // 2 leaves), uv.w = how far out in the crown a leaf card sits
    TreeOut o;
    TreeInst t = treeInstance(iid, g, gl, ng);
    float dist = length(t.root - f.cameraWorld.xz);
    float xf = smoothstep(g.lod.x, g.lod.y, dist);                   // 0 mesh … 1 impostor (dithered, same size)
    if (!t.valid || xf > 0.99) {
        o.position = float4(0.0, 0.0, -2.0, 1.0);
        o.worldPos = float3(0.0); o.normal = float3(0.0, 1.0, 0.0); o.color = float3(0.0); o.ao = 1.0;
        o.quad = float2(0.0); o.leaf = 0.0; o.shell = 0.0; o.shadowPos = float4(0.0); o.imp = float4(0.0);
        return o;
    }
    float3 p = in.position.xyz;
    float3 nrm = in.normal.xyz;
    float mat = in.uv.z;
    bool leaf = mat > 1.5;
    // a little shape variety between instances: broader, lower crowns for the oaks, taller and lighter for the rest
    float2 shp = treeShape(t);
    float sxz = shp.x, sy = shp.y;
    p = float3(p.x * sxz, p.y * sy, p.z * sxz);
    nrm = normalize(nrm / float3(sxz, sy, sxz));
    // yaw + size
    float cy = cos(t.yaw), sy2 = sin(t.yaw);
    p = float3(p.x * cy - p.z * sy2, p.y, p.x * sy2 + p.z * cy) * t.scale;
    nrm = float3(nrm.x * cy - nrm.z * sy2, nrm.y, nrm.x * sy2 + nrm.z * cy);
    // wind: the whole crown leans with the gusts, the branch tips and leaves flutter
    float time = g.misc.x;
    float2 wind = g.misc.yz;
    float gust = 0.55 + 0.45 * sin(dot(t.root, float2(0.05, 0.031)) - time * 0.9) + 0.2 * sin(time * 2.3 + t.seed * 20.0);
    float sw = in.normal.w;
    float2 lean = wind * 0.03 * gust * sw * t.scale * 5.0;
    float3 fl = leaf ? float3(sin(time * 6.5 + dot(p, float3(1.3, 0.9, 0.7)) + t.seed * 30.0),
                              0.6 * sin(time * 8.1 + dot(p, float3(0.7, 1.7, 1.1))),
                              sin(time * 5.7 + dot(p, float3(0.8, 1.1, 1.9)) + t.seed * 11.0)) * 0.025 * sw : float3(0.0);
    p.xz += lean;
    p += fl;
    float3 wp = float3(t.root.x + p.x, t.groundY - t.sink * t.scale + p.y, t.root.y + p.z);   // seated on the terrain
    float3 rel = wp - f.cameraWorld.xyz;
    o.position = f.viewProj * float4(rel, 1.0);
    o.worldPos = rel;
    o.normal = nrm;
    // per-tree tint: olive mesquite-like ↔ deeper oak green, a little random; bark slightly per tree
    o.color = leaf ? mix(float3(1.08, 1.04, 0.82), float3(0.82, 0.92, 0.78), t.oak) * (0.9 + 0.2 * t.seed)
                   : float3(0.95 + 0.1 * t.seed);
    o.ao = in.position.w;
    o.quad = in.uv.xy;
    o.leaf = leaf ? 1.0 : (mat > 0.5 ? 0.3 : 0.0);
    o.shell = in.uv.w;
    o.shadowPos = f.lightViewProj * float4(rel, 1.0);
    o.imp = float4(xf, 0.0, 0.0, 0.0);
    return o;
}

// Far impostor: cylindrical billboard (stays upright), 4 vertices per instance, sized exactly like the near tree
// (the baked views are orthographic pictures of the mesh, so the silhouettes line up during the cross-fade).
vertex TreeOut treeImpostorVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                  constant FrameUniforms& f [[buffer(1)]],
                                  constant TreeParams& g [[buffer(2)]],
                                  const device float4* gl [[buffer(3)]],
                                  constant NatureGround& ng [[buffer(4)]]) {
    TreeOut o;
    TreeInst t = treeInstance(iid, g, gl, ng);
    float dist = length(t.root - f.cameraWorld.xz);
    float k = smoothstep(g.lod.x, g.lod.y, dist) * (1.0 - smoothstep(g.lod.z * 0.85, g.lod.z, dist));
    if (!t.valid || k < 0.01) {
        o.position = float4(0.0, 0.0, -2.0, 1.0);
        o.worldPos = float3(0.0); o.normal = float3(0.0, 1.0, 0.0); o.color = float3(0.0); o.ao = 1.0;
        o.quad = float2(0.0); o.leaf = 0.0; o.shell = 0.0; o.shadowPos = float4(0.0); o.imp = float4(0.0);
        return o;
    }
    float2 c = float2(float(vid & 1u), float((vid >> 1u) & 1u));      // 0..1
    float2 shp = treeShape(t);
    float w = 2.0 * kImpHalfW * shp.x * t.scale;
    float h = 2.0 * kImpHalfW * shp.y * t.scale;
    float3 base = float3(t.root.x, t.groundY - t.sink * t.scale, t.root.y);   // where the near mesh's trunk base sits
    float3 toCam = f.cameraWorld.xyz - base;
    float2 tc = normalize(toCam.xz + float2(1e-4, 0.0));
    float2 side = float2(tc.y, -tc.x);                              // = the baked view's u axis for this camera direction
    float3 wp = base + float3(side.x, 0.0, side.y) * (c.x - 0.5) * w + float3(0.0, kImpV0 * shp.y * t.scale + c.y * h, 0.0);
    float3 rel = wp - f.cameraWorld.xyz;
    o.position = f.viewProj * float4(rel, 1.0);
    o.worldPos = rel;
    o.normal = float3(tc.x, 0.0, tc.y);
    // camera direction in the tree's own frame (undo the instance yaw) → which baked view
    float cy = cos(t.yaw), sy = sin(t.yaw);
    float2 lc = float2(tc.x * cy + tc.y * sy, -tc.x * sy + tc.y * cy);
    float az = atan2(lc.x, lc.y);                                    // view i was baked from azimuth i · 2π / 16
    o.imp = float4(k, fract(az / (2.0 * M_PI_F) + 1.0) * kImpViews, t.yaw, 0.95 + 0.1 * t.seed);
    o.color = mix(float3(1.08, 1.04, 0.82), float3(0.82, 0.92, 0.78), t.oak) * (0.9 + 0.2 * t.seed);   // = the near leaf tint
    o.ao = 1.0;
    o.quad = c;
    o.leaf = 1.0;
    o.shell = 0.0;
    o.shadowPos = f.lightViewProj * float4(rel, 1.0);
    return o;
}

inline float3 treeLight(float3 albedo, float3 N, float3 V, float3 pos, float ao, float sh, float leaf, constant FrameUniforms& f,
                        texturecube<float> envMap) {
    constexpr sampler envS(filter::linear, mip_filter::linear);
    float3 L = normalize(f.lightDir.xyz);
    float ndl = clamp((dot(N, L) + 0.4) / 1.4, 0.0, 1.0);                  // wrapped: foliage scatters
    float toon = toonOf(f);                                                 // cartoony art style (ShaderCommon.h)
    albedo = toonColor(albedo, toon);
    float3 Lc = f.lightColor.rgb * f.lightDir.w;
    float3 sunC = Lc * sh;
    float mips = max(f.misc.y - 1.0, 1.0);
    float3 irr = envMap.sample(envS, N, level(mips)).rgb;
    float3 col = albedo * (Lc * toonSun(ndl, sh, toon) / M_PI_F + irr * f.sky.w * (1.0 + 0.3 * toon)) * ao;
    // cartoony: crowns get a soft sky rim on their sunny side
    col += albedo * irr * toonRim(abs(dot(N, V)), dot(N, L)) * 0.9 * toon * f.sky.w;
    // sun shining through the leaves toward the camera: warm, yellow-green glow
    if (leaf > 0.5) {
        float tr = pow(max(dot(-V, L), 0.0), 3.0) * (1.0 - 0.6 * ndl);
        col += albedo * float3(1.25, 1.1, 0.5) * sunC * tr * 0.9 / M_PI_F * ao;
    }
    // flame light from the plume
    for (int li = 0; li < 2; li++) {
        float4 pl = li == 0 ? f.plumeLight0 : f.plumeLight1;
        float3 pc = li == 0 ? f.plumeLight0Color.rgb : f.plumeLight1Color.rgb;
        if (pl.w <= 0.0) continue;
        float3 Lv = pl.xyz - pos;
        float d2 = max(dot(Lv, Lv), 1.0);
        col += albedo * pc * (pl.w / d2) * 0.5 / M_PI_F;
    }
    col += potFloodDiffuse(f, pos, N, albedo) * ao;             // Pot's suit floodlights
    return col;
}

inline float3 treeFog(float3 col, float3 worldPos, constant FrameUniforms& f) {
    return aerialPerspective(col, worldPos, 0.0, f);
}

fragment float4 treeFragment(TreeOut in [[stage_in]],
                             constant FrameUniforms& f [[buffer(1)]],
                             depth2d<float> shadowMap [[texture(0)]],
                             texturecube<float> envMap [[texture(1)]],
                             texture2d<float> trunkTex [[texture(2)]],
                             texture2d<float> branchTex [[texture(3)]],
                             texture2d<float> leafTex [[texture(4)]]) {
    constexpr sampler cmp(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::less_equal);
    constexpr sampler barkS(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));
    constexpr sampler leafS(filter::linear, mip_filter::linear, address::clamp_to_edge);
    if (ign(in.position.xy) < in.imp.x) discard_fragment();            // cross-fade: these pixels belong to the impostor
    float3 V = normalize(-in.worldPos + float3(0.0, 1e-4, 0.0));
    float3 N = normalize(in.normal + float3(0.0, 1e-4, 0.0));
    if (dot(N, V) < 0.0) N = -N;                                         // two-sided
    float3 sp = in.shadowPos.xyz / max(in.shadowPos.w, 1e-4);
    float2 suv = float2(sp.x * 0.5 + 0.5, 0.5 - sp.y * 0.5);
    float sh = 1.0;
    if (suv.x > 0.0 && suv.x < 1.0 && suv.y > 0.0 && suv.y < 1.0 && sp.z < 1.0) sh = shadowMap.sample_compare(cmp, suv, sp.z - 0.002);
    float3 albedo;
    float ao = in.ao;
    float cov = 1.0;
    float leafFlag = 0.0;
    if (in.leaf > 0.5) {
        // leaf cards: the scanned leaf clusters, cut out by their alpha. The edge is sharpened to about a pixel and the
        // coverage the mip levels lose far away is given back, so distant crowns stay full instead of thinning out
        float4 tx = leafTex.sample(leafS, in.quad);
        float a = tx.a;
        float lod = leafTex.calculate_unclamped_lod(leafS, in.quad);
        a *= 1.0 + max(lod, 0.0) * 0.28;
        a = clamp((a - 0.5) / max(fwidth(a), 1e-4) + 0.5, 0.0, 1.0);
        if (a < 0.02) discard_fragment();
        cov = a;
        albedo = tx.rgb * in.color;
        ao *= mix(0.55, 1.0, smoothstep(0.2, 0.9, in.shell));             // the inside of the crown is shaded by it
        leafFlag = 1.0;
    } else {
        float3 tx = (in.leaf > 0.2 ? branchTex.sample(barkS, in.quad) : trunkTex.sample(barkS, in.quad)).rgb;
        albedo = tx * in.color;
    }
    float3 col = treeLight(albedo, N, V, in.worldPos, ao, sh, leafFlag, f, envMap);
    return float4(treeFog(col, in.worldPos, f), cov);
}

// Impostor: the baked pictures of the real tree. The two views either side of the camera's direction are blended,
// the baked normals are turned by the tree's yaw and lit like the near mesh, coverage goes to alpha-to-coverage.
inline float2 treeImpUV(float view, float2 c) {
    float v = fmod(view, kImpViews);
    float2 cell = float2(fmod(v, 4.0), floor(v / 4.0));
    return (cell + float2(c.x, 1.0 - c.y)) * 0.25;
}

fragment float4 treeImpostorFragment(TreeOut in [[stage_in]],
                                     constant FrameUniforms& f [[buffer(1)]],
                                     depth2d<float> shadowMap [[texture(0)]],
                                     texturecube<float> envMap [[texture(1)]],
                                     texture2d<float> impAlb [[texture(5)]],
                                     texture2d<float> impNrm [[texture(6)]]) {
    if (ign(in.position.xy) >= in.imp.x) discard_fragment();           // cross-fade: these pixels belong to the mesh
    constexpr sampler impS(filter::linear, mip_filter::linear, address::clamp_to_edge, lod_clamp(0.0f, 4.0f));
    constexpr sampler cmp(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::less_equal);
    float2 c = float2(clamp(in.quad.x, 0.004, 0.996), clamp(in.quad.y, 0.004, 0.996));
    float v0 = floor(in.imp.y), fv = in.imp.y - v0;
    float2 uv0 = treeImpUV(v0, c), uv1 = treeImpUV(v0 + 1.0, c);
    float4 a0 = impAlb.sample(impS, uv0), a1 = impAlb.sample(impS, uv1);
    float4 n0 = impNrm.sample(impS, uv0), n1 = impNrm.sample(impS, uv1);
    float cov = mix(a0.a, a1.a, fv);
    // close up the edge is sharpened to about a pixel (like the near leaves); far away the mip levels' coverage is
    // pushed toward solid / empty, so the crown stays as full as the mesh's without a field of half-covered pixels
    // (with 2–4× MSAA those come out as a grainy, dithered fringe round the far trees, worse after upscaling)
    float lod = impAlb.calculate_unclamped_lod(impS, uv0);
    float sharp = clamp((cov - 0.5) / max(fwidth(cov), 1e-4) + 0.5, 0.0, 1.0);
    cov = mix(sharp, smoothstep(0.22, 0.58, cov), clamp(lod, 0.0, 1.0));
    if (cov < 0.02) discard_fragment();
    // colour where each view actually has the tree (no bleed of one view's empty texels into the other's)
    float w0 = a0.a * (1.0 - fv), w1 = a1.a * fv;
    float ws = max(w0 + w1, 1e-4);
    float3 albedo = (a0.rgb * w0 + a1.rgb * w1) / ws;
    float4 nb = (n0 * w0 + n1 * w1) / ws;
    float leaf = smoothstep(0.55, 0.7, nb.a);
    float ao = leaf > 0.5 ? (nb.a - 0.5) * 2.0 : nb.a * 2.0;
    albedo *= mix(float3(in.imp.w), in.color, leaf);
    float3 nl = nb.rgb * 2.0 - 1.0;
    float cy = cos(in.imp.z), sy = sin(in.imp.z);
    float3 N = normalize(float3(nl.x * cy - nl.z * sy, nl.y, nl.x * sy + nl.z * cy) + float3(0.0, 1e-4, 0.0));
    float3 V = normalize(-in.worldPos + float3(0.0, 1e-4, 0.0));
    if (dot(N, V) < 0.0) N = normalize(N - 1.6 * dot(N, V) * V);         // baked for a slightly different view
    float3 sp = in.shadowPos.xyz / max(in.shadowPos.w, 1e-4);
    float2 suv = float2(sp.x * 0.5 + 0.5, 0.5 - sp.y * 0.5);
    float sh = 1.0;
    if (suv.x > 0.0 && suv.x < 1.0 && suv.y > 0.0 && suv.y < 1.0 && sp.z < 1.0) sh = shadowMap.sample_compare(cmp, suv, sp.z - 0.004);
    float3 col = treeLight(albedo, N, V, in.worldPos, ao, sh, leaf, f, envMap);
    return float4(treeFog(col, in.worldPos, f), cov);
}

// ---- bushes: leafy shrubs between and around the trees ----
// Same leaf-cluster texture as the trees (its 4 × 4 atlas of scanned clusters, the 12 full ones), 36 cards per bush
// set round a squashed dome, each facing outward with a random roll, so the shrub has depth from every side. Drawn
// with treeFragment (alpha-cut, wrapped + translucent leaf lighting, shadows, Pot's floodlights). No instance buffer:
// a camera-centred grid of 6 m world cells (TreeParams: grid, misc as the trees; lod.xy = dither-out band).
constant uint kBushCards = 36u;

vertex TreeOut bushVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                          constant FrameUniforms& f [[buffer(1)]],
                          constant TreeParams& g [[buffer(2)]],
                          const device float4* gl [[buffer(3)]],
                          constant NatureGround& ng [[buffer(4)]]) {
    TreeOut o;
    int n = int(g.grid.w);
    float cell = g.grid.z;
    int ix = int(iid) % n, iz = int(iid) / n;
    float2 cellPos = g.grid.xy + (float2(float(ix), float(iz)) - float(n) * 0.5) * cell;
    float2 cellId = floor(cellPos / cell + 0.5);
    float r1 = hash21(cellId * 1.7 + 101.3), r2 = hash21(cellId * 0.9 + 37.1), r3 = hash21(cellId + 211.9), r4 = hash21(cellId + 5.77);
    float2 root = cellId * cell + (float2(r1, r2) - 0.5) * cell * 0.85;
    // thickest round the tree mottes (same clump field as the trees), scattered across the open grass elsewhere
    float clump = vnoise2(root * 0.011) * 0.7 + vnoise2(root * 0.043 + 7.0) * 0.3;
    float p = g.misc.w * (0.18 + 0.62 * smoothstep(0.3, 0.6, clump));
    NatureSample gs = natureSample(root, gl, ng);
    bool ok = gs.inside && gs.h > -0.06 && gs.slope < 0.6 && gs.h < 2600.0 && (gs.padW > 0.5 ? gs.xd < 226.0 : gs.h > 2.0)
        && natureSnow(root, gs.h, ng) < 0.5;                          // a few hardy shrubs just above the tree line
    float dist = length(root - f.cameraWorld.xz);
    float xf = smoothstep(g.lod.x, g.lod.y, dist);                    // dithered out toward the grid edge
    uint card = vid / 6u, corner = vid % 6u;
    if (!(r3 < p) || !ok || treeExcluded(root) || xf > 0.99 || card >= kBushCards) {
        o.position = float4(0.0, 0.0, -2.0, 1.0);
        o.worldPos = float3(0.0); o.normal = float3(0.0, 1.0, 0.0); o.color = float3(0.0); o.ao = 1.0;
        o.quad = float2(0.0); o.leaf = 0.0; o.shell = 0.0; o.shadowPos = float4(0.0); o.imp = float4(0.0);
        return o;
    }
    float R = mix(0.55, 1.35, r4) * (0.85 + 0.3 * smoothstep(0.4, 0.7, clump));   // dome radius (m)
    float H = R * mix(0.75, 1.1, r1);                                               // and height
    float fc = float(card);
    float h1 = hash21(cellId + fc * 1.37), h2 = hash21(cellId * 1.3 + fc * 2.11), h3 = hash21(cellId + fc * 3.93 + 11.0);
    // card centres on a Fibonacci dome (top to just below the equator), some sunk into the crown
    float cz = 1.0 - (fc + 0.5) / float(kBushCards) * 1.2;
    float sz = sqrt(max(1.0 - cz * cz, 0.0));
    float ph = fc * 2.39996 + r2 * 6.2831853;
    float3 dir = float3(sz * cos(ph), cz, sz * sin(ph));
    float rr = 0.5 + 0.45 * h1;
    float3 ctr = float3(dir.x * R * rr, H * 0.42 + dir.y * H * 0.58 * rr, dir.z * R * rr);
    ctr.y = max(ctr.y, 0.12);
    float size = R * (0.8 + 0.45 * h2);
    // card plane: faces outward (+ a tilt toward the sky), random roll
    float3 nrm = normalize(dir + float3(h2 - 0.5, 0.35, h3 - 0.5) * 0.6);
    float3 tA = normalize(cross(float3(0.0, 1.0, 0.0), nrm) + float3(1e-4, 0.0, 0.0));
    float3 tB = cross(nrm, tA);
    float roll = (h3 - 0.5) * 2.4;
    float3 tx = tA * cos(roll) + tB * sin(roll), ty = -tA * sin(roll) + tB * cos(roll);
    float2 cq = corner == 0u ? float2(0, 0) : corner == 1u ? float2(1, 0) : corner == 2u ? float2(1, 1)
              : corner == 3u ? float2(0, 0) : corner == 4u ? float2(1, 1) : float2(0, 1);
    float3 pl = ctr + (tx * (cq.x - 0.5) + ty * (cq.y - 0.5)) * size;
    // wind: the outer cards flutter, the whole shrub leans a little in the gusts
    float time = g.misc.x;
    float2 wind = g.misc.yz;
    float gust = 0.55 + 0.45 * sin(dot(root, float2(0.05, 0.031)) - time * 0.9);
    float hk = clamp(pl.y / max(H, 0.1), 0.0, 1.0);
    pl.xz += wind * 0.012 * gust * hk * H;
    pl += float3(sin(time * 5.3 + fc * 1.7 + r1 * 30.0), 0.5 * sin(time * 7.1 + fc), cos(time * 4.7 + fc * 2.3)) * 0.02 * hk;
    float yaw = r2 * 6.2831853, cy = cos(yaw), sy = sin(yaw);
    float3 pw = float3(pl.x * cy - pl.z * sy, pl.y, pl.x * sy + pl.z * cy);
    float3 wp = float3(root.x + pw.x, gs.y - 0.1 + pw.y, root.y + pw.z);
    float3 rel = wp - f.cameraWorld.xyz;
    o.position = f.viewProj * float4(rel, 1.0);
    o.worldPos = rel;
    // shading normal: the dome's outward normal (reads as a rounded shrub), with a little of the card's own
    float3 dn = normalize(float3(pl.x, (pl.y - H * 0.42) * 1.3, pl.z) / max(R, 0.1) + float3(0.0, 0.25, 0.0));
    float3 sn = normalize(dn * 0.75 + nrm * 0.25);
    o.normal = float3(sn.x * cy - sn.z * sy, sn.y, sn.x * sy + sn.z * cy);
    uint lc = uint(h1 * 11.999);                                       // one of the 12 full clusters
    float2 cellUV = float2(float(lc % 4u), float(lc / 4u));
    o.quad = (cellUV + float2(0.02 + cq.x * 0.96, 0.02 + (1.0 - cq.y) * 0.96)) * 0.25;
    o.color = mix(float3(1.02, 1.02, 0.8), float3(0.8, 0.95, 0.72), r1) * (0.85 + 0.25 * r3 / max(p, 1e-3) * 0.5);
    o.ao = 0.55 + 0.45 * clamp(pl.y / max(H, 0.1), 0.0, 1.0);          // darker low down, where the shrub shades itself
    o.leaf = 1.0;
    o.shell = rr;
    o.shadowPos = f.lightViewProj * float4(rel, 1.0);
    o.imp = float4(xf, 0.0, 0.0, 0.0);
    return o;
}

// ---- soft ground shadow under each tree ----
// The tree meshes cast nothing into the shadow map, so every tree gets a dappled, sun-stretched shadow decal on the
// ground (drawn before the trees, alpha-blended darkening, depth-tested but not written).
struct TreeShadowOut {
    float4 position [[position]];
    float2 uv;      // ellipse coordinates: length 1 = the rim
    float fade;
    float seed;
};

vertex TreeShadowOut treeShadowVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                      constant FrameUniforms& f [[buffer(1)]],
                                      constant TreeParams& g [[buffer(2)]],
                                      const device float4* gl [[buffer(3)]],
                                      constant NatureGround& ng [[buffer(4)]]) {
    TreeShadowOut o;
    TreeInst t = treeInstance(iid, g, gl, ng);
    float dist = length(t.root - f.cameraWorld.xz);
    float fade = 1.0 - smoothstep(g.lod.y * 1.2, g.lod.z * 0.9, dist);
    if (!t.valid || fade < 0.01) {
        o.position = float4(0.0, 0.0, -2.0, 1.0);
        o.uv = float2(0.0); o.fade = 0.0; o.seed = 0.0;
        return o;
    }
    float3 L = normalize(f.lightDir.xyz);
    float2 away = -L.xz / max(L.y, 0.2);                          // ground offset of the crown's shadow per metre of height
    float2 aDir = normalize(away + float2(1e-4, 0.0));
    float2 bDir = float2(-aDir.y, aDir.x);
    float across = 1.9 * t.scale * mix(0.95, 1.15, t.oak);
    float along = across * sqrt(1.0 + dot(away, away));           // a sphere's shadow stretches by 1 / sin(sun elevation)
    float2 centre = t.root + away * (3.1 * t.scale) * 0.9;
    float2 c = float2(float(vid & 1u), float((vid >> 1u) & 1u)) * 2.0 - 1.0;
    float2 corner = centre + aDir * (c.x * along * 1.25) + bDir * (c.y * across * 1.25);
    NatureSample gs = natureSample(corner, gl, ng);
    float3 wp = float3(corner.x, gs.y + 0.25, corner.y);
    o.position = f.viewProj * float4(wp - f.cameraWorld.xyz, 1.0);
    o.uv = c * 1.25;
    o.fade = fade;
    o.seed = t.seed * 40.0;
    return o;
}

fragment float4 treeShadowFragment(TreeShadowOut in [[stage_in]]) {
    float r = length(in.uv);
    float a = 1.0 - smoothstep(0.30, 1.05, r);
    float dap = 0.62 + 0.38 * vnoise2(in.uv * 3.3 + in.seed);       // sun speckling through the airy crown
    return float4(0.0, 0.0, 0.0, a * dap * 0.5 * in.fade);
}
