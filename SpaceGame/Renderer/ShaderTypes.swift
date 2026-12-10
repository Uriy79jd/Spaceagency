import simd

// Swift mirrors of the structs in Shaders/ShaderCommon.h. Only float4x4 / SIMD4<Float> members, so layouts match.

struct FrameUniforms {
    var viewProj = matrix_identity_float4x4
    var invViewProj = matrix_identity_float4x4
    var view = matrix_identity_float4x4
    var proj = matrix_identity_float4x4
    var lightViewProj = matrix_identity_float4x4
    var cameraWorld = Vec4.zero
    var lightDir = Vec4.zero
    var lightColor = Vec4.zero
    var plumeLight0 = Vec4.zero
    var plumeLight0Color = Vec4.zero
    var plumeLight1 = Vec4.zero
    var plumeLight1Color = Vec4.zero
    var sky = Vec4.zero
    var screen = Vec4.zero
    var pad = Vec4.zero
    var pad2 = Vec4.zero
    var misc = Vec4.zero
    var scene = Vec4.zero
    var earth = Vec4.zero        // xyz Earth centre camera-relative, w radius (0 = none)
    var earthUp = Vec4.zero      // xyz local vertical at the camera, w camera altitude (m)
    var earthMisc = Vec4.zero    // x site fade, y star visibility
    var sunDir = Vec4.zero       // xyz unit toward the sun, w angular radius (rad); mirrors ShaderCommon.h (same order)
    var selA = Vec4.zero         // tapped TSR part cylinder end a (camera-relative), w radius
    var selB = Vec4.zero         // end b, w pulse (0 = none). Mirrors ShaderCommon.h (same order)
    // cascaded sun shadows (Renderer+Shadows.swift); ShaderCommon.h `cascadeViewProj[SHADOW_MAX_SLICES = 7]` etc., same order
    var cascade0 = matrix_identity_float4x4      // slice 0: subject box
    var cascade1 = matrix_identity_float4x4      // slices 1…6: view cascades
    var cascade2 = matrix_identity_float4x4
    var cascade3 = matrix_identity_float4x4
    var cascade4 = matrix_identity_float4x4
    var cascade5 = matrix_identity_float4x4
    var cascade6 = matrix_identity_float4x4
    var cascadeSplitsA = Vec4.zero              // far view distance (m) of view cascades 1…4
    var cascadeSplitsB = Vec4.zero              // … 5, 6 (zw unused)
    var cascadeTexel0 = Vec4.zero               // x world texel (m), y depth per metre, z normal offset (m), w filter radius (texels)
    var cascadeTexel1 = Vec4.zero
    var cascadeTexel2 = Vec4.zero
    var cascadeTexel3 = Vec4.zero
    var cascadeTexel4 = Vec4.zero
    var cascadeTexel5 = Vec4.zero
    var cascadeTexel6 = Vec4.zero
    var shadowMisc = Vec4.zero                  // x view cascade count, y PBR taps, z blend band, w dithered blend
    var shadowSubject = Vec4.zero               // xyz subject centre (camera-relative), w slice 0 valid
    // temporal upscaling / motion vectors (Renderer+Upscale.swift); same order as ShaderCommon.h
    var viewProjNoJitter = matrix_identity_float4x4   // this frame's camera-relative view-projection without the jitter
    var prevViewProj = matrix_identity_float4x4       // last frame's unjittered view-projection on CURRENT camera-relative positions
    var camDelta = Vec4.zero                    // xyz camera − previous camera (m), w frame dt (s)
    var taa = Vec4.zero                         // x texture LOD bias, y 1 = temporal upscaler, zw jitter (px)

    var treeLightViewProj = matrix_identity_float4x4   // far tree shadow map (Renderer+Trees), camera-relative
    var treeShadow = Vec4.zero   // x on, y texel (m), z 1 / size. Mirrors ShaderCommon.h, keep LAST (after taa)
    static let shadowSlices = 7                 // SHADOW_MAX_SLICES

    /// Slice i's light matrix / texel info (0 subject, 1…6 view cascades).
    mutating func setCascade(_ i: Int, _ m: float4x4, _ texel: Vec4) {
        switch i {
        case 0: cascade0 = m; cascadeTexel0 = texel
        case 1: cascade1 = m; cascadeTexel1 = texel
        case 2: cascade2 = m; cascadeTexel2 = texel
        case 3: cascade3 = m; cascadeTexel3 = texel
        case 4: cascade4 = m; cascadeTexel4 = texel
        case 5: cascade5 = m; cascadeTexel5 = texel
        default: cascade6 = m; cascadeTexel6 = texel
        }
    }

    /// Far distance of view cascade i (0-based) into cascadeSplitsA / B.
    mutating func setSplit(_ i: Int, _ d: Float) {
        if i < 4 { cascadeSplitsA[i] = d } else if i < 6 { cascadeSplitsB[i - 4] = d }
    }
}
/// FrameUniforms is setBytes'd everywhere: it must stay under 4 KB and match ShaderCommon.h byte for byte
/// (5 × float4x4 + 19 × float4 = 624 B, 7 × float4x4 + 11 × float4 = 624 B for the shadow cascades, 2 × float4x4 +
/// 2 × float4 = 160 B for the temporal upscaler, 1 × float4x4 + 1 × float4 = 80 B for the far tree shadow → 1488 B).
let frameUniformsExpectedSize = 1488

struct DrawUniforms {
    var model = matrix_identity_float4x4
    var normalMatrix = matrix_identity_float4x4
    var baseColor = Vec4.zero
    var params = Vec4.zero
    var emissive = Vec4.zero
    var extra = Vec4.zero
    var prevModel = matrix_identity_float4x4   // motion vectors (Renderer+Upscale): last frame's model in this frame's camera-relative space
}

/// Must match `FrostTank` in ShaderCommon.h (4 × float4 = 64 bytes).
struct FrostTank {
    var range = Vec4.zero
    var plane = Vec4.zero
    var lines = Vec4.zero
    var state = Vec4.zero
}

/// Must match `FrostUniforms` in ShaderCommon.h (2 × float4 + FROST_MAX_TANKS (4) × FrostTank = 288 bytes).
/// PBR fragment buffer 3; count 0 = no frost (Renderer binds a zeroed one for every other draw).
struct FrostUniforms {
    static let maxTanks = 4
    var axis = Vec4(0, 1, 0, 0)
    var info = Vec4.zero
    var tanks: (FrostTank, FrostTank, FrostTank, FrostTank) = (FrostTank(), FrostTank(), FrostTank(), FrostTank())
}

/// One instanced pad member. Must match `PadInstanceXform` in ShaderCommon.h (float4x4 + 3 × float4 = 112 bytes).
struct PadInstanceXform {
    var model = matrix_identity_float4x4
    var n0 = Vec4.zero          // xyz normal-matrix column 0, w member length (m)
    var n1 = Vec4.zero          // xyz column 1, w member width (m)
    var n2 = Vec4.zero          // xyz column 2
}

struct PlumeUniforms {
    var exitPos = Vec4.zero
    var axis = Vec4.zero
    var axisFar = Vec4.zero
    var shape = Vec4.zero
    var look = Vec4.zero
    var anim = Vec4.zero
    var ground = Vec4.zero
    var ground2 = Vec4.zero
    var ground3 = Vec4.zero
    var boundsMin = Vec4.zero
    var boundsMax = Vec4.zero
    var bell = Vec4.zero      // x bell length exit→throat (m), y throat radius, z under-expansion 0..1, w core gain (ShaderCommon.h)
    var prop = Vec4.zero      // propellant look (EngineLook.propellant): x kerolox, y hydrolox, z soot, w ε/100 (reserved). 0 = methalox
}

/// Steering rings (SteeringRings.metal). Must match `RingUniforms` in ShaderCommon.h (7 × float4, 112 B):
/// float4 colors[5], float4 params, float4 centre.
struct RingUniforms {
    var c0 = Vec4.zero
    var c1 = Vec4.zero
    var c2 = Vec4.zero
    var c3 = Vec4.zero
    var c4 = Vec4.zero
    var params = Vec4.zero      // x width (fraction of screen height), y brightness, z opacity, w glow
    var centre = Vec4.zero      // xyz ring centre (camera-relative), w ring radius (behind-the-craft fade)

    /// From the shared style tokens (the same blue / orange / green as the SwiftUI theme).
    static func fromTokens() -> RingUniforms {
        var u = RingUniforms()
        let c = StyleTokens.ringColors.map { Vec4(Float($0.x), Float($0.y), Float($0.z), 1) }
        u.c0 = c[0]; u.c1 = c[1]; u.c2 = c[2]; u.c3 = c[3]; u.c4 = c[4]
        u.params = Vec4(Float(StyleTokens.ringWidth), Float(StyleTokens.ringBrightness), Float(StyleTokens.ringOpacity),
                        Float(StyleTokens.ringGlow))
        u.centre = Vec4(0, 0, 0, 0)
        return u
    }
}

/// Reentry bow shock around one body (Plasma.metal). Must match `PlasmaUniforms` in ShaderCommon.h (5 × float4, 80 B).
struct PlasmaUniforms {
    var a = Vec4.zero         // xyz camera-relative base (engine end), w hull radius
    var b = Vec4.zero         // xyz camera-relative top (nose), w strength 0..1
    var flow = Vec4.zero      // xyz unit direction the air streams past the body, w speed km/s
    var boundsMin = Vec4.zero // w noise octaves (1..3)
    var boundsMax = Vec4.zero // w time
}

/// Reentry heating on the hull meshes (ReentryHeat.metal). Must match `HeatUniforms` in ShaderCommon.h (8 × float4, 128 B).
struct HeatUniforms {
    var flow = Vec4.zero      // xyz unit air-flow direction (−air-relative velocity), w speed km/s
    var centre = Vec4.zero    // xyz camera-relative hull centre, w half extent along the flow
    var heat = Vec4.zero      // x plasma, y peak skin K, z dynamic pressure 0..1, w time
    var shape = Vec4.zero     // x radius, y length, z noise octaves, w seed
    var axis = Vec4.zero      // xyz hull axis, w heat flux 0..1
    var tempLo = Vec4.zero    // sim skin K per part along the axis, stations 0..3
    var tempHi = Vec4.zero    // stations 4..7
    var profile = Vec4.zero   // x first station start, y last station end (m from the body base), z hottest flux 0..1, w valid
}

/// One plasma-trail point (Plasma.metal trail). Must match `TrailPoint` in ShaderCommon.h (2 × float4, 32 B).
struct TrailPoint {
    var pos = Vec4.zero       // xyz camera-relative, w radius (m)
    var info = Vec4.zero      // x distance from head (m), y glow, z age (s), w smoke
}

/// Per-trail parameters (Plasma.metal trail). Must match `TrailUniforms` in ShaderCommon.h (3 × float4, 48 B).
struct TrailUniforms {
    var p = Vec4.zero         // x count, y speed km/s, z time, w seed
    var q = Vec4.zero         // x ionisation, y octaves, z head glow, w total length
    var r = Vec4.zero         // x min half width (px)
}

/// One crash-effect sprite (CrashFX.metal), instanced. Must match `CrashSprite` in ShaderCommon.h (3 × float4, 48 B).
/// a: xyz camera-relative centre, w radius (m) · b: x kind (CrashSpriteKind), y age / life, z seed, w heat 0..1 ·
/// c: xyz velocity (m/s, for streaks), w soot 0..1 (fireball / smoke) or brightness (sparks).
struct CrashSprite {
    var a = Vec4.zero
    var b = Vec4.zero
    var c = Vec4.zero
}

/// One crash ground effect (CrashFX.metal), drawn as a box volume and projected onto the scene depth. Must match
/// `CrashDecal` in ShaderCommon.h (3 × float4, 48 B). a: xyz camera-relative centre, w radius (m) · b: xyz local
/// vertical, w kind (0 scorch, 1 shock ring, 2 water foam ring) · c: x age / life, y strength, z seed, w half band (m).
struct CrashDecal {
    var a = Vec4.zero
    var b = Vec4.zero
    var c = Vec4.zero
}

struct SSAOParams {
    var proj = matrix_identity_float4x4
    var invProj = matrix_identity_float4x4
    var p = Vec4.zero
}

/// Mirrors CompositeParams in Shaders/Post.metal (4 × float4 = 64 B).
struct CompositeParams {
    var p = Vec4.zero
    var q = Vec4.zero
    var r = Vec4.zero   // sun flare: xy sun uv (y down), z flare gain (0 = off-screen / behind), w aspect (w / h)
    var s = Vec4.zero   // display: x 0 SDR / 1 EDR, y EDR headroom, z AgX look (0 base, 1 punchy), w AgX pre-exposure
}

/// Mirrors TemporalParams in Shaders/Post.metal.
struct TemporalParams {
    var prevViewProj = matrix_identity_float4x4
    var camDelta = Vec4.zero
    var p = Vec4.zero
}

/// Mirrors UpsampleParams in Shaders/Post.metal.
struct UpsampleParams {
    var p = Vec4.zero
}

/// Mirrors CloudParams in Shaders/Clouds.metal.
struct CloudParams {
    var p = Vec4.zero
    var q = Vec4.zero
}

/// Mirrors TreeParams in Shaders/Trees.metal.
struct TreeParams {
    var grid = Vec4.zero
    var misc = Vec4.zero
    var lod = Vec4.zero
}

/// Mirrors NatureGround in Shaders/ShaderCommon.h: the nature ground lattice (natureGroundKernel, Trees.metal).
struct NatureGround {
    var grid = Vec4.zero      // xy world xz of node (0,0), z node spacing (m), w nodes per side (0 = flat site, no planet)
    var earth = Vec4.zero     // xy Earth centre world (x, z), z world y of the datum under the pad, w R
}

/// Mirrors TreeCullParams in Shaders/ShaderCommon.h (asset-tree cull pass, Trees.metal).
struct TreeCullParams {
    var grid = Vec4.zero      // xy grid centre (world xz, snapped), z cell size (m), w cells per side
    var misc = Vec4.zero      // x time, y wind x, z wind z, w density
    var lodDist = Vec4.zero   // xyz LOD1…3 error × 0.5 · H · P11 (px at 1 m, unit tree), w far edge (m, horizontal)
    var opts = Vec4.zero      // x cross-fade band fraction, y near sun-box casters on, z MSAA samples, w far-shadow refresh
    var lodErr = Vec4.zero    // xyz LOD1…3 geometric error (m), w far tree-shadow texel (m)
    var lodPx = Vec4.zero     // x allowed screen error (px)
}

/// Mirrors TreeInstance in Shaders/ShaderCommon.h. Written and read only by the GPU; the CPU sizes the lists.
struct TreeInstance {
    var a = Vec4.zero
    var b = Vec4.zero
    var c = Vec4.zero
}

/// Constants shared with ShaderCommon.h (TREE_LOD_COUNT, TREE_LIST_COUNT, TREE_LIST_CAP).
enum TreeCull {
    static let lodCount = 4
    static let listCount = 9           // 0…3 view LODs, 4 near sun-box casters, 5…8 far tree-shadow casters by LOD
    static let farShadowList = 5
    static let maxErrorPx: Float = 1           // a coarser LOD only where its geometric error projects under this
    static let listCap = 8192
    static let argsStride = 20         // MTLDrawIndexedPrimitivesIndirectArguments (5 × UInt32)
}

/// Mirrors GrassParams in Shaders/Grass.metal.
struct GrassParams {
    var grid = Vec4.zero
    var blast = Vec4.zero
    var misc = Vec4.zero
    var prev = Vec4.zero      // x previous frame's time (motion vectors)
}

struct QualityLevel {
    var name: String
    var renderScale: Float
    var msaa: Int
    var shadowSize: Int          // per slice of the cascaded shadow array (Renderer+Shadows)
    var shadowTaps: Float        // PBR filter: 0 → 8, 1 → 12, 2 → 16 taps (ShaderCommon.h cascadedShadow)
    var ssao: Bool
    var bloomLevels: Int
    var plumeSteps: Int
    var groundSteps: Int
    var particleCap: Int
    var particleRate: Float
    var fxaa: Bool
    var cloudSteps: Int = 20
    var cloudLightSteps: Int = 2
    var grassCells: Int = 220          // blades per side of the camera-centred grass patch
    var grassCell: Float = 0.32        // m between blades
    var treeNear: Int = 28             // procedural fallback only: near-mesh tree grid cells per side (16 m cells)
    var treeFar: Int = 100             // tree grid cells per side (asset: the culled grid; fallback: impostors)
    var treeDensity: Float = 0.8       // fraction of eligible (clumped) cells that hold a tree
    var coreSteps: Int = 24            // full-res shock-core / Mach-diamond march (thin cylinder only)
    var plasmaSteps: Int = 16          // reentry: noise octaves = plasmaSteps / 8 (Low 1, Med 2, High 3)
    var trailPoints: Int = 96          // reentry plasma trail: max ribbon points per body (half res)
    // Ren's standing rule (2026-12-10): nothing far away is skimped. Every tier has the same full-distance cascades;
    // tiers differ only in how often the far cascades re-render (staggered, invisible at their texel size).
    var shadowCascades: Int = 6        // view cascades (practical split) besides the subject box slice
    var shadowDistance: Float = 8000   // m: where the last view cascade ends (×2.5 camera height when higher, ≤ 60 km)
    var shadowFarHalfRate: Bool = true // cascades 4…6 re-render staggered (4: every 2nd frame, 5 / 6: every 4th)

    /// GPU budget per frame is ~12 ms on a recent iPhone. The plume / particles are drawn at half of the
    /// render resolution; Low must hold 60 fps while firing on its own.
    /// `renderScale` is the 3-D render density in PIXELS PER POINT (the drawable itself is at the screen's
    /// native scale, so UI-free upscaling and the final composite are sharp); capped at the native scale.
    /// Build 180 rendered at 0.60–0.75 of a 2× drawable (1.2–1.5 px/pt) with no MSAA on Low.
    static let levels: [QualityLevel] = [
        QualityLevel(name: "Low", renderScale: 1.30, msaa: 2, shadowSize: 1536, shadowTaps: 0, ssao: false, bloomLevels: 4,
                     plumeSteps: 18, groundSteps: 12, particleCap: 1024, particleRate: 0.5, fxaa: false, cloudSteps: 14, cloudLightSteps: 1, grassCells: 150, grassCell: 0.45,
                     treeNear: 18, treeFar: 70, treeDensity: 0.6, coreSteps: 20, plasmaSteps: 10, trailPoints: 48,
                     shadowCascades: 6, shadowDistance: 8000, shadowFarHalfRate: true),
        QualityLevel(name: "Medium", renderScale: 1.50, msaa: 2, shadowSize: 2048, shadowTaps: 1, ssao: false, bloomLevels: 5,
                     plumeSteps: 24, groundSteps: 14, particleCap: 1536, particleRate: 0.75, fxaa: false, cloudSteps: 20, cloudLightSteps: 2, grassCells: 220, grassCell: 0.32,
                     treeNear: 26, treeFar: 100, treeDensity: 0.8, coreSteps: 24, plasmaSteps: 16, trailPoints: 96,
                     shadowCascades: 6, shadowDistance: 8000, shadowFarHalfRate: true),
        QualityLevel(name: "High", renderScale: 1.75, msaa: 2, shadowSize: 2048, shadowTaps: 2, ssao: true, bloomLevels: 5,
                     plumeSteps: 30, groundSteps: 18, particleCap: 2048, particleRate: 1.0, fxaa: false, cloudSteps: 28, cloudLightSteps: 3, grassCells: 290, grassCell: 0.26,
                     treeNear: 34, treeFar: 130, treeDensity: 1.0, coreSteps: 32, plasmaSteps: 24, trailPoints: 160,
                     shadowCascades: 6, shadowDistance: 8000, shadowFarHalfRate: false),
    ]
    static let maxParticles = 2048
}
