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
    var selB = Vec4.zero         // end b, w pulse (0 = none). Mirrors ShaderCommon.h
    var sunCentre = Vec4.zero    // xyz Sun centre camera-relative (m), w radius (m); mirrors ShaderCommon.h (same order)
    var moonCentre = Vec4.zero   // xyz Moon centre camera-relative (m), w radius (m, 0 = not drawn)
    var space = Vec4.zero        // x pixel angle (rad / px), y Sun close-up (solar filter) 0…1, z Milky Way strength, w star gain
    var ambient = Vec4(1, 1, 1, 0) // rgb sky light on things lit without the environment map (smoke, vapour, spray, water), 1 = day
    var potFlood = Vec4.zero       // Pot's suit floodlights: xyz camera-relative position, w intensity (0 = off); mirrors ShaderCommon.h
    var potFloodDir = Vec4(0, -1, 0, 0.82) // xyz aim, w cos of the cone's outer half-angle. Keep LAST (same order as ShaderCommon.h)
}

struct DrawUniforms {
    var model = matrix_identity_float4x4
    var normalMatrix = matrix_identity_float4x4
    var baseColor = Vec4.zero
    var params = Vec4.zero
    var emissive = Vec4.zero
    var extra = Vec4.zero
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
    var shock = Vec4.zero     // ShockTrain, visual m: x first crossing, y Mach disk radius, z supersonic core length, w separation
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

struct CompositeParams {
    var p = Vec4.zero
    var q = Vec4.zero
    var r = Vec4.zero   // sun flare: xy sun uv (y down), z flare gain (0 = off-screen / behind), w aspect (w / h)
    var s = Vec4.zero   // cartoony look: x toon 0…1 (ink outlines + colour grade), y outline strength, z outline depth threshold, w near plane (m)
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

/// Mirrors RockParams in Shaders/Rocks.metal (rocks and boulders on the planet).
struct RockParams {
    var grid = Vec4.zero        // xy grid centre (world xz, snapped to cells), z cell size (m), w cells per side
    var misc = Vec4.zero        // x size scale (1 stones, 3 boulders), y density, z fade start (m), w fade end (m)
}

/// Mirrors NatureGround in Shaders/ShaderCommon.h: the nature ground lattice (natureGroundKernel, Trees.metal).
struct NatureGround {
    var grid = Vec4.zero      // xy world xz of node (0,0), z node spacing (m), w nodes per side (0 = flat site, no planet)
    var earth = Vec4.zero     // xy Earth centre world (x, z), z world y of the datum under the pad, w R
}

/// Mirrors GrassParams in Shaders/Grass.metal.
struct GrassParams {
    var grid = Vec4.zero
    var blast = Vec4.zero
    var misc = Vec4.zero
    var band = Vec4(0, 0, 0, 0)     // x,y fade in (m from the camera), z,w fade out; mirrors Grass.metal
    var style = Vec4(1, 0, 0, 0)    // x blade width scale (the sparse far layer draws wider tufts)
    // trampled grass (Pot): [0] xy where he stands now (world xz), z 1 = on the grass, w radius; [1…] his recent
    // steps: xy world xz, z seconds since, w strength. Mirrors Grass.metal GrassParams.trample
    var trample: (Vec4, Vec4, Vec4, Vec4, Vec4, Vec4, Vec4, Vec4, Vec4, Vec4, Vec4, Vec4) =
        (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
}

/// One boot print decal (Shaders/Prints.metal PrintInst; camera-relative).
struct PrintInstance {
    var centre = Vec4.zero      // xyz ankle point on the ground, w side (−1 / +1)
    var fwd = Vec4.zero         // xyz along the boot, w strength 0…1
    var up = Vec4.zero          // xyz ground normal, w kind (0 dry sand, 1 regolith, 2 wet sand)
    var misc = Vec4.zero        // x depth (m), y seed
}

struct QualityLevel {
    var name: String
    var renderScale: Float
    var msaa: Int
    var shadowSize: Int
    var shadowTaps: Float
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
    var grassBlades: Int = 3           // blades per tuft (Grass.metal: 9 B − 2 strip vertices)
    var bushCells: Int = 0             // bush grid cells per side (6 m cells; Trees.metal bushVertex), 0 = none
    var treeNear: Int = 28             // near-mesh tree grid cells per side (16 m cells)
    var treeFar: Int = 100             // impostor grid cells per side
    var treeDensity: Float = 0.8       // fraction of eligible (clumped) cells that hold a tree
    var coreSteps: Int = 24            // full-res shock-core / Mach-diamond march (thin cylinder only)
    var plasmaSteps: Int = 16          // reentry: noise octaves = plasmaSteps / 8 (Low 1, Med 2, High 3)
    var trailPoints: Int = 96          // reentry plasma trail: max ribbon points per body (half res)

    /// GPU budget per frame is ~12 ms on a recent iPhone. The plume / particles are drawn at half of the
    /// render resolution; Low must hold 60 fps while firing on its own.
    /// `renderScale` is the 3-D render density in PIXELS PER POINT (the drawable itself is at the screen's
    /// native scale, so UI-free upscaling and the final composite are sharp); capped at the native scale.
    /// Build 180 rendered at 0.60–0.75 of a 2× drawable (1.2–1.5 px/pt) with no MSAA on Low.
    /// High is the "console" setting for a recent iPhone (iPhone 16 class): sharper image (2 px/pt), 4× MSAA,
    /// 4096 shadow map, denser and taller grass, more bushes and full-detail trees further out. It costs more memory
    /// and GPU time than Medium by design; Low and Medium stay light.
    /// The tiers in use: the cartoony tiers unless Settings → Art style is Realistic.
    static var levels: [QualityLevel] { GameSettings.cartoony ? cartoonyLevels : realisticLevels }

    /// Cartoony tiers: the toon look needs neither the soft 4K shadows, ambient occlusion nor the finest render density
    /// (flat colour bands and ink outlines upscale cleanly), and its simpler clouds take fewer steps. That GPU time
    /// goes to plants and rocks reaching further out instead (more far trees; same MSAA so the outlines stay clean).
    static let cartoonyLevels: [QualityLevel] = realisticLevels.enumerated().map { (pair) -> QualityLevel in
        let i = pair.offset
        var c = pair.element
        let scale: [Float] = [1.2, 1.35, 1.7], taps: [Float] = [0, 1, 1], density: [Float] = [0.75, 0.9, 1.0]
        let shadow: [Int] = [1024, 1024, 2048], clouds: [Int] = [10, 14, 18], cloudLight: [Int] = [1, 1, 2]
        let plasma: [Int] = [8, 10, 16], far: [Int] = [100, 140, 200], bushes: [Int] = [20, 28, 36]
        c.renderScale = scale[i]
        c.shadowSize = shadow[i]
        c.shadowTaps = taps[i]
        c.ssao = false
        c.cloudSteps = clouds[i]
        c.cloudLightSteps = cloudLight[i]
        c.plasmaSteps = plasma[i]
        c.treeFar = far[i]
        c.treeDensity = density[i]
        c.bushCells = bushes[i]
        return c
    }

    static let realisticLevels: [QualityLevel] = [
        QualityLevel(name: "Low", renderScale: 1.30, msaa: 2, shadowSize: 1024, shadowTaps: 0, ssao: false, bloomLevels: 4,
                     plumeSteps: 18, groundSteps: 12, particleCap: 1024, particleRate: 0.5, fxaa: false, cloudSteps: 14, cloudLightSteps: 1, grassCells: 170, grassCell: 0.48, grassBlades: 3, bushCells: 16,
                     treeNear: 18, treeFar: 70, treeDensity: 0.6, coreSteps: 20, plasmaSteps: 10, trailPoints: 48),
        QualityLevel(name: "Medium", renderScale: 1.50, msaa: 2, shadowSize: 1536, shadowTaps: 1, ssao: false, bloomLevels: 5,
                     plumeSteps: 24, groundSteps: 14, particleCap: 1536, particleRate: 0.75, fxaa: false, cloudSteps: 20, cloudLightSteps: 2, grassCells: 230, grassCell: 0.38, grassBlades: 4, bushCells: 22,
                     treeNear: 26, treeFar: 100, treeDensity: 0.8, coreSteps: 24, plasmaSteps: 16, trailPoints: 96),
        QualityLevel(name: "High", renderScale: 2.0, msaa: 4, shadowSize: 4096, shadowTaps: 2, ssao: true, bloomLevels: 5,
                     plumeSteps: 30, groundSteps: 18, particleCap: 2048, particleRate: 1.0, fxaa: false, cloudSteps: 28, cloudLightSteps: 3, grassCells: 330, grassCell: 0.28, grassBlades: 5, bushCells: 30,
                     treeNear: 38, treeFar: 150, treeDensity: 1.0, coreSteps: 32, plasmaSteps: 24, trailPoints: 160),
    ]
    static let maxParticles = 2048
}
