// FrameState.swift — the per-frame snapshot GameEngine hands the Renderer (FrameState) and the render-facing
// instance types inside it: PlasmaInstance, TrailInstance, PlasmaTrailHistory, PlumeInstance, TSRPartVolume.
// Plain value types; the Renderer reads them, never the sim objects. Depends on: MathUtil (DVec3 …), EngineLook /
// EngineModel (Parts/), CraftDraw (Builder.swift).
// Moved verbatim from GameEngine.swift (organize pass); no behaviour change.

import Foundation
import simd
import CoreGraphics
import QuartzCore

/// The TSR launch pad's moving parts and water for this frame (GameEngine+PadSequence → Renderer+Pad). 0 = engaged
/// / dry, 1 = fully retracted / open / soaked.
struct PadState {
    var chopsticksOpen: Float = 0
    var shipQD: Float = 0
    var boosterQD: Float = 0
    var bqdHood: Float = 0
    var deluge: Float = 0                       // water flow 0..1 (drives the wet sheen on the ribs live)
    var wetness: Float = 0                      // concrete / steel wetness 0..1 (rises with the flow, dries over minutes)
}

/// Reentry heating of one vehicle body: surface glow on its own meshes (ReentryHeat.metal, every draw of the body)
/// + the thin windward bow shock (Plasma.metal). Camera-relative positions.
struct PlasmaInstance {
    var base = Vec3.zero                        // hull axis at the engine end
    var top = Vec3.zero                         // hull axis at the nose
    var radius: Float = 2.9
    var strength: Float = 0                     // FlightBody.plasma (0..1, smoothed in the sim)
    var flow = Vec3(0, 1, 0)                    // unit direction the air streams past the body (−air velocity)
    var speedKms: Float = 0
    var skinTemp: Float = 290                   // peak skin temperature (K): leading-end temperature / radiative equilibrium
    var qNorm: Float = 0                        // dynamic pressure 0..1 (log, 500 Pa → 40 kPa)
    var fluxNorm: Float = 0                     // stagnation heat flux 0..1 (log, 20 kW/m² → 3 MW/m²)
    var seed: Float = 0                         // per-body noise seed (stable)
    /// Per-part skin temperature from the sim (FlightSim.thermalProfile): 8 stations along the hull axis, from
    /// profileY.x to profileY.y metres above the body base (engine end); profileY.w = 1 when valid.
    var tempLo = Vec4.zero
    var tempHi = Vec4.zero
    var profileY = Vec4.zero                    // x start, y end (m from the base), z hottest part's flux 0..1, w valid
}

/// One plasma trail (ionised wake ribbon): the body's position history, camera-relative, head (the body's trailing
/// end) first. Built from a double-precision pad-frame history every frame (floating-origin safe).
struct TrailInstance {
    var points: [TrailPoint] = []               // info.x = arc length from the trail start (m), so noise sticks to the gas
    var speedKms: Float = 0
    var ion: Float = 0                          // ionisation colour (speed): orange-pink → pink-violet
    var headGlow: Float = 0
    var headArc: Float = 0                      // arc length at the head (m)
    var seed: Float = 0
}

/// Pad-frame history of one glowing body (GameEngine.updatePlasmaTrails).
struct PlasmaTrailHistory {
    struct Sample {
        var pos: DVec3                          // pad frame (Earth-fixed: the ionised gas stays in the air)
        var time: Double                        // sim time at birth
        var heat: Float                         // FlightBody.plasma at birth
        var radius: Float                       // cross-flow half width at birth (m)
        var smoke: Float                        // smoke density factor at birth (thicker air → more smoke)
        var arc: Double                         // arc length from the trail start (m)
    }
    var samples: [Sample] = []                  // oldest first
    var arc: Double = 0
    var seed: Float = 0
    // live head (the body's trailing end this frame; nil once the body is gone / cold)
    var head: DVec3? = nil
    var headHeat: Float = 0
    var headRadius: Float = 1
    var headSmoke: Float = 0
    var speedKms: Float = 0
}

/// One drawn exhaust plume (TSR: one per burning engine). Camera-relative positions.
struct PlumeInstance {
    var plume = PlumeState()
    var exit = Vec3.zero
    var axis = Vec3(0, -1, 0)
    var axisFar = Vec3(0, -1, 0)
    var impingement = Vec3.zero
    var exitRadiusPhysical: Float = 0.665       // sim nozzle exit radius (shock spacing / jet radius are in these units)
    var exitRadiusVisual: Float = RaptorMesh.exitRadius   // drawn bell exit radius
    var bellLength: Float = 1.54                // exit plane → throat, drawn (m)
    var throatRadius: Float = 0.125
    var rich: Float = 0                         // fuel-rich start (orange)
    var copper: Float = 0                       // engine-rich copper attack (green)
    var prop = SIMD4<Float>.zero                // propellant look (EngineLook.propellant): 0 = methalox

    /// Bell / propellant numbers of an engine model (EngineLook): the only per-engine inputs of the shared plume path.
    mutating func setEngine(_ m: EngineModel, expansion: Double) {
        let b = EngineLook.bell(m)
        exitRadiusVisual = b.exitRadius
        bellLength = b.bellLength
        throatRadius = b.throatRadius
        prop = EngineLook.propellant(m.propellant, expansion: expansion)
    }
}

/// Everything the renderer needs for one frame (camera-relative where noted).
struct FrameState {
    var cameraWorld = DVec3.zero
    var view = matrix_identity_float4x4
    var engineFixedModel: float4x4? = nil         // camera-relative
    var engineGimbalModel: float4x4? = nil
    var engineHighlight: Float = 0
    var engineGhost = false
    var engineDef: PartDefinition? = nil
    var actuator0: (Vec3, Vec3)? = nil            // camera-relative endpoints (stand end, engine end)
    var actuator1: (Vec3, Vec3)? = nil
    var particleSim = ParticleSimUniforms()        // GPU particle flow field / collision parameters
    var lastInteraction: CFTimeInterval = 0
    var plume = PlumeState()
    var plumeExit = Vec3.zero                     // camera-relative
    var plumeAxis = Vec3(0, -1, 0)
    var plumeAxisFar = Vec3(0, -1, 0)
    /// Every plume to draw (TSR: each burning booster engine + the RVac). Empty = the single plume above
    /// (test stand / TV-1); the fields above stay the representative engine (ground interaction, lights, reprojection).
    var plumes: [PlumeInstance] = []
    /// Per stack component index: (nozzle wall temperature K, combustion brightness) for the bell-liner glow.
    var stackGlow: [Int: SIMD2<Float>] = [:]
    /// Reentry heating per hot body (FlightBody.plasma > 0.01 or a hot skin), camera-relative.
    var plasmas: [PlasmaInstance] = []
    /// Per stackDraws / craftDraws entry: index into `plasmas` of the body it belongs to (−1 = not heated). Same order.
    var stackDrawHeat: [Int] = []
    var craftDrawHeat: [Int] = []
    /// Plasma trails (ionised wakes) streaming behind the bodies, camera-relative.
    var trails: [TrailInstance] = []
    var impingement = Vec3.zero                   // camera-relative point on pad
    var exitRadius: Float = 0.665
    var wallTemp: Float = 293
    var padTemp: Float = 293
    var padCenterWorld = SIMD2<Float>(0, 0)
    var scorch: Float = 0
    var shockRingAge: Float = 99
    var altitude: Double = 0
    var vacuum = false
    var outdoor = true
    var time: Double = 0
    var oceanTime: Double = 0                     // wave clock (TSR: the flight sim's, so drawn swell = simulated)
    var thrustFraction: Float = 0
    var vent: Float = 0
    // TV-1
    var vehicleModel: float4x4? = nil             // camera-relative
    var vehicleFrost: Float = 1
    var vehicleFrostDraw: FrostDraw? = nil        // TV-1 tank frost lines (nil: solid coat faded by vehicleFrost)
    var vehicleDent: Float = 0
    var shadowCenter: Vec3? = nil                 // world, when the shadow map should follow a vehicle
    var vehicleKey = SIMD4<Float>(0, 0, 0, 0)     // changes whenever the vehicle moved (shadow cache key)
    var copper: Float = 0
    var wind = Vec3(1.2, 0, 0.4)                  // surface wind (world, m/s) for grass / steam
    // TSR launch vehicle: (StackModel component index, camera-relative model matrix) for every visible component
    var stackDraws: [(Int, float4x4)] = []
    /// Per stack component index (booster, ship): cryogenic frost of its tanks (GameEngine+Frost → PBR applyTankFrost).
    var stackFrost: [Int: FrostDraw] = [:]
    var shadowExtent: Float? = nil
    // round Earth (TSR scene): world centre of the R⊕ sphere, camera altitude above it, flat-site fade, orbit line
    var shadowCenterWorld: DVec3? = nil           // double-precision shadow centre (used far from the origin)
    var earthCentre: DVec3? = nil
    var cameraAltitude: Double = 0
    var siteFade: Float = 1
    var orbitLine: [Vec4] = []                    // camera-relative points, w = colour index + 0.999 × fraction along
    var orbitLineRanges: [Range<Int>] = []        // one line strip per vehicle (empty = one strip over all points)
    var ringCentre = Vec4.zero                    // steering-ring centre (camera-relative) + radius
    var steeringRings: [Vec4] = []                // manual flight rings: segment endpoint pairs, camera-relative, w = colour + 0.999 × alpha
    // tapped TSR part: capped cylinder a→b (camera-relative), selA.w radius, selB.w pulse 0…1 (0 = nothing selected)
    var selA = Vec4.zero
    var selB = Vec4.zero
    // BUILDER / builder craft in flight
    var craftDraws: [CraftDraw] = []
    var bay: BayState? = nil                      // Mega Bay (drawn on the McGregor site whenever it is)
    var pad = PadState()                          // TSR launch pad movers + deluge wetness
    var welds: [WeldFX] = []                      // world positions; renderer draws the glowing seam rings
    // crashes (Engine/CrashFX.swift → Shaders/CrashFX.metal): sprites back to front, ground effects, the fire's light
    // (camera-relative xyz, w intensity in plume-light units) and the debris pieces (Renderer/DebrisMesh.swift)
    var crashSprites: [CrashSprite] = []
    var crashDecals: [CrashDecal] = []
    var crashLight: Vec4? = nil
    var crashLightColor = Vec3(1, 0.55, 0.22)
    var crashFocusDistance: Float? = nil
    var debrisDraws: [DebrisDraw] = []
    // sky (Engine/SkyClock.swift): toward the Sun (pad frame), the key light (the Sun by day, the Moon by night),
    // the night factor (stars, exposure) and the Moon's world centre (TSR scene: where the ephemeris puts it)
    var sunDir = DVec3(0.448, 0.617, 0.647)
    var keyLightDir = DVec3(0.448, 0.617, 0.647)
    var keyLightIntensity: Double = 4.6
    var keyLightColor = DVec3(1.0, 0.94, 0.86)
    var night: Double = 0
    var moonCentre: DVec3? = nil
    // Pot, the explorer (Engine/Pot.swift → Renderer+Pot.swift): camera-relative model of each body part
    var potParts: [(Int, float4x4)] = []
    var potThrill: Float = 0               // Pot's free-fall grin 0…1 (his skydive pose; PBR.metal kind 21)
    var potBones: [float4x4] = []          // Pot's suit skin matrices (his own frame; PotMesh.suit's draw carries the base)
    var moonSurface: MoonSurfaceFrame? = nil  // Pot near the Moon: its ground is meshed round him (Renderer+Moon)
    var potRipples: [Vec4] = []            // rings on the sea from Pot: camera-relative x, z, age (s), strength
    var potPrints: [PrintInstance] = []    // his boot prints near the camera (Shaders/Prints.metal) and rock marks, ≤ 180
    var potTrample: [Vec4] = []            // GrassParams.trample: [0] where he stands, then his recent steps
    var potHelmet = Vec4.zero              // his helmet, camera-relative; w = 1 under water (breathing bubbles)
    var potFlood: (pos: Vec4, dir: Vec4)? = nil   // his suit floodlights as one spot light: camera-relative position, w intensity; aim, w cos(cone)
    var potLamp: Vec4? = nil               // his helmet lamp as a point light: camera-relative position, w intensity
    var looseMoonRocks: [LooseRockDraw] = []   // Moon rocks Pot can move, where they are now (Renderer+MoonRocks)
}

/// One crash debris piece to draw: DebrisKind raw value, camera-relative model (unit mesh scaled to the piece),
/// glow temperature (K) for the hot patches.
struct DebrisDraw {
    var kind: Int
    var model: float4x4
    var wallTemp: Float
}

/// Pickable / highlightable volume of one TSR part: a capped cylinder a→b in its segment's frame, radius r.
struct TSRPartVolume {
    var id: String
    var segment: FlightSegment
    var a: DVec3
    var b: DVec3
    var r: Double
}
