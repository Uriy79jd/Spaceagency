import Foundation
import simd
import CoreGraphics
import QuartzCore

/// A placed part instance.
final class Entity {
    let id: Int
    let def: PartDefinition
    var position: DVec3      // world position of the part origin (top of gimbal block for engines)

    init(id: Int, def: PartDefinition, position: DVec3) {
        self.id = id
        self.def = def
        self.position = position
    }
}

/// Reentry heating of one vehicle body: surface glow on its own meshes (ReentryHeat.metal, every draw of the body)
/// + the thin windward bow shock (Plasma.metal). Camera-relative positions.
struct PlasmaInstance {
    var base = Vec3.zero                        // hull axis at the engine end
    var top = Vec3.zero                         // hull axis at the nose
    var radius: Float = 2.9
    var strength: Float = 0                     // F9Body.plasma (0..1, smoothed in the sim)
    var flow = Vec3(0, 1, 0)                    // unit direction the air streams past the body (−air velocity)
    var speedKms: Float = 0
    var skinTemp: Float = 290                   // peak skin temperature (K): leading-end temperature / radiative equilibrium
    var qNorm: Float = 0                        // dynamic pressure 0..1 (log, 500 Pa → 40 kPa)
    var fluxNorm: Float = 0                     // stagnation heat flux 0..1 (log, 20 kW/m² → 3 MW/m²)
    var seed: Float = 0                         // per-body noise seed (stable)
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
        var heat: Float                         // F9Body.plasma at birth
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
    /// Per F9 component index: (nozzle wall temperature K, combustion brightness) for the bell-liner glow.
    var f9Glow: [Int: SIMD2<Float>] = [:]
    /// Reentry heating per hot body (F9Body.plasma > 0.01 or a hot skin), camera-relative.
    var plasmas: [PlasmaInstance] = []
    /// Per f9Draws / craftDraws entry: index into `plasmas` of the body it belongs to (−1 = not heated). Same order.
    var f9DrawHeat: [Int] = []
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
    var vehicleDent: Float = 0
    var shadowCenter: Vec3? = nil                 // world, when the shadow map should follow a vehicle
    var vehicleKey = SIMD4<Float>(0, 0, 0, 0)     // changes whenever the vehicle moved (shadow cache key)
    var copper: Float = 0
    var wind = Vec3(1.2, 0, 0.4)                  // surface wind (world, m/s) for grass / steam
    // TSR launch vehicle: (F9Model component index, camera-relative model matrix) for every visible component
    var f9Draws: [(Int, float4x4)] = []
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
    var welds: [WeldFX] = []                      // world positions; renderer draws the glowing seam rings
}

/// Pickable / highlightable volume of one TSR part: a capped cylinder a→b in its segment's frame, radius r.
struct TSRPartVolume {
    var id: String
    var segment: F9Segment
    var a: DVec3
    var b: DVec3
    var r: Double
}

/// Game/editor core: owns the world, fixed-timestep simulation, camera, input and selection.
final class GameEngine {
    let ui: GameUIModel
    let camera = OrbitCamera()
    let particles = ParticleSystem()
    let audio = SynthAudio()
    let impingement = ImpingementSystem()

    private(set) var engineEntity: Entity?
    private(set) var sim: RaptorSim?
    private var nextId = 1
    private(set) var outdoor = true
    /// TV-1 launch-pad site: the engine rides the vehicle, the flight sim drives everything.
    private(set) var tv1Mode = false
    private(set) var flight: TV1Flight?
    /// TSR launch pad site: the orbital launch vehicle (F9Flight sim, F9Mesh components on the F9 pad).
    private(set) var tsrMode = false
    private(set) var tsr: F9Flight?
    var tsrWarp: Double = 1
    /// Body the camera follows / the player controls (F9Body name); nil = the autopilot's active vehicle.
    private(set) var tsrFocus: String? = nil
    /// Builder craft flying instead of the preset TSR (nil = the TSR and its own model).
    private(set) var tsrPlan: CraftFlightPlan? = nil
    private var craftGlow: [Int: SIMD2<Float>] = [:]
    /// Reentry plasma trails per body name (pad-frame history), and the segment name of each f9Draws / craftDraws entry.
    private var plasmaTrails: [String: PlasmaTrailHistory] = [:]
    private var plasmaTrailTime: Double = -1
    private var tsrComponentSegs: [String] = []
    private var tsrCraftSegs: [String] = []
    /// RCS jet level per thruster id (0…1): the PWM on/off with ~50 ms ramps (emitTSRRCS), drawn by tsrRCSJets.
    private var rcsJetLevel: [String: Double] = [:]
    // MANUAL FLIGHT (GameEngine+Manual.swift): ring eye toggle, fine detents, ring drag, this frame's ring geometry
    var ringsToggle = false
    var ringFine = false
    var ringDragging: SteeringRing? = nil
    var ringLastDetent = Int.min
    var ringLastLock: ManualLock = .none
    /// Relative ring drag (Ren 13:08 "very touchy"): the finger's ring angle at the last move (unwrapped), and the
    /// continuous value being dragged (heading deg, or θ on the pitch ring) = the target at touch-down + finger travel.
    var ringLastFingerAngle = 0.0
    var ringDragValue = 0.0
    var ringFrame: RingFrame? = nil
    var ringCentre = Vec4.zero
    // BUILDER (Mega Bay)
    let builder = Builder()
    var builderMode = false
    var builderFocus = DVec3.zero
    var builderFocusGoal: DVec3? = nil
    /// The two-finger pivot drag is resting against the craft's top / bottom (one detent tick per arrival).
    var builderFocusAtEnd = false
    /// Bottom-right "hand" toggle (Juno move mode): on = a one-finger drag that starts on a part moves it; off = it
    /// always orbits the camera (no accidental moves). Parts still move with the gizmo's hand handle.
    var builderMoveMode = true
    var lastAttachSeen = 0
    var handleStart: (Double, Double) = (0, 0)
    /// Part tray frame (view points, set by the builder UI): dropping a dragged part on it deletes the part.
    var builderTrayFrame: CGRect = .zero
    // tapped building (site view)
    var buildingFocusGoal: DVec3? = nil
    var buildingFocusPoint = DVec3.zero

    /// Buildings you can tap on the site: id, world AABB, focus point, orbit distance.
    private static let buildings: [(String, DVec3, DVec3, DVec3, Double)] = [
        ("megabay", MegaBayMesh.center + DVec3(-23, 0, -25), MegaBayMesh.center + DVec3(23, 60, 25), MegaBayMesh.center + DVec3(0, 25, 0), 150),
        ("stand", DVec3(-12, 0, -9), DVec3(12, 48, 9), DVec3(0, 25, 0), 70),
        ("tsrpad", F9PadSite.center + DVec3(-25, 0, -25), F9PadSite.center + DVec3(25, 30, 25), F9PadSite.center + DVec3(0, 15, 0), 140),
    ]

    private func pickBuilding(_ ray: Ray) -> String? {
        var best: (String, Double)? = nil
        for (id, lo, hi, _, _) in GameEngine.buildings {
            if let t = intersectAABB(ray: ray, minB: lo, maxB: hi), best == nil || t < best!.1 { best = (id, t) }
        }
        // the engine on the stand keeps its own tap (select it)
        if best?.0 == "stand", engineEntity != nil { return nil }
        return best?.0
    }

    func focusBuilding(_ id: String) {
        guard let b = GameEngine.buildings.first(where: { $0.0 == id }) else { return }
        if buildingFocusGoal == nil { buildingFocusPoint = camera.target }
        buildingFocusGoal = b.3
        camera.screenOffset = .zero
        camera.maxDistance = max(camera.maxDistance, 600)
        camera.distanceGoal = b.4
        ui.buildingFocus = id
    }

    func clearBuildingFocus() {
        buildingFocusGoal = nil
        camera.distanceGoal = nil
        ui.buildingFocus = nil
        frameCamera()
    }
    private var camAnimDt: Double = 1.0 / 60.0
    let tsrModel = F9Mesh.build(TSRRender.config)
    var mountPoint: DVec3 { DVec3(0, Double(outdoor ? TestSiteMesh.mountHeight : HangarMesh.mountHeight), 0) }

    // fixed timestep (policy in Engine/FixedStepClock.swift: fixed 120 Hz steps, clamped frame dt, bounded
    // backlog caught up over several frames, deliberate drop beyond the bound)
    let simDt = 1.0 / 120.0
    private var clock = FixedStepClock(step: 1.0 / 120.0)
    /// Leftover fraction of a sim step after this frame's steps (0…1). Render interpolation hook: buildFrameState
    /// does not interpolate yet (it reads the current sim state directly); see work/round-hardening-notes.md.
    private(set) var renderAlpha = 0.0
    private var lastClockStats = FixedStepClock.Stats()
    private(set) var simTime = 0.0
    private var lastUIPush: CFTimeInterval = 0
    private var fpsAccum = 0.0
    private var fpsFrames = 0

    // drag-from-tray ghost
    private var ghostPos: DVec3?
    private var ghostSnaps = false
    var viewSize = CGSize(width: 1, height: 1)

    // gimbal input
    var joystick = SIMD2<Double>(0, 0)
    private var patternTime = 0.0
    private var farAxis = DVec3(0, -1, 0)
    private var shakePhase = 0.0

    // demo / screenshot mode
    let demoScreenshot: Bool
    let demoFire: Bool
    private var demoStarted = false
    private var lastClock = "T+ 00:00:00"

    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return String(format: "%02d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
    }

    init(ui: GameUIModel) {
        self.ui = ui
        let args = ProcessInfo.processInfo.arguments
        demoScreenshot = args.contains("-demoScreenshot")
        demoFire = args.contains("-demoFire")
        outdoor = UserDefaults.standard.object(forKey: "sceneOutdoor") as? Bool ?? true
        if args.contains("-hangar") { outdoor = false }
        ui.outdoor = outdoor
        ui.site = outdoor ? "stand" : "hangar"
        configureImpingementSurfaces()
        frameCamera()
        if demoScreenshot {
            placeEngine(at: mountPoint)
            ui.showHint = false
            ui.engineSelected = false
        }
        // the TV-1 pad is a site of its own: restore it too (build 180 persisted only stand / hangar)
        if !demoScreenshot && !args.contains("-hangar") && outdoor && UserDefaults.standard.string(forKey: "site") == "pad" {
            enterPad()
        }
        // TSR is the default vehicle / scene (Ren 2026-11-21): open on its pad unless a test argument picks a site
        if !demoScreenshot && !args.contains("-hangar") && !args.contains("-stand") && !args.contains("-tv1") {
            enterTSR()
        }
        let enabled = UserDefaults.standard.object(forKey: "soundEnabled") as? Bool ?? true
        audio.setEnabled(enabled)
        // fresh launch opens on the title screen (the TSR pad renders behind it) unless a test argument picks a site
        let testArgs = ["-demoScreenshot", "-hangar", "-stand", "-tv1", "-noMenu"]
        ui.showMainMenu = !args.contains(where: { testArgs.contains($0) })
        if ui.showMainMenu { ui.menuStage = "welcome" }
        // one shared music player for the whole game (Ren 2026-12-02): starts here, never stopped by a scene change
        audio.setMusicPlaying(true)
        UIFeedback.audio = audio
    }

    // MARK: main menu routing

    /// BUILDER: the Mega Bay next to the test stand (McGregor site), camera on the craft being built.
    func openBuilder() {
        if !tsrMode, let s = sim, s.phase != .safed && s.phase != .purge { return }
        if let t = tsr, tsrMode, t.tPlus != nil, t.phase != "done" { return }
        if tsrMode { leaveTSR() }             // drops the TSR sim (sim = nil) so setScene's safed check passes
        setScene(outdoor: true)
        builderMode = true
        ui.site = "builder"
        ui.cameraNames = ["MAIN"]
        ui.cameraMode = 0
        camera.override = nil
        camera.overrideFov = nil
        frameBuilderCamera()
        pushBuilderUI(force: true)
        ui.builderStart = true                 // ask: new rocket, load a saved one, or continue the working craft
        hideMenu()
    }

    /// Context action of a focused building.
    func buildingAction(_ id: String) {
        buildingFocusGoal = nil
        ui.buildingFocus = nil
        switch id {
        case "megabay": openBuilder()
        case "tsrpad": openLaunch(site: .tsrPad, vehicle: .tsr)
        default:
            if engineEntity == nil { quickPlace() }
            frameCamera()
        }
    }

    private func leaveBuilder() {
        buildingFocusGoal = nil
        if ui.buildingFocus != nil { ui.buildingFocus = nil }
        guard builderMode else { return }
        builder.cancelDrag()
        builderMode = false
        builderFocusGoal = nil
        camera.distanceGoal = nil
        resetBuilderCameraLimits()
        if !ui.builderHandles.isEmpty { ui.builderHandles = [] }
        if !ui.builderNodes.isEmpty { ui.builderNodes = [] }
        if ui.builderGizmo != nil { ui.builderGizmo = nil }
        ui.builderStart = false
    }

    /// LAUNCH: open the world at `site` with `vehicle` (the TSR preset or the craft on the builder floor).
    func openLaunch(site: LaunchSite, vehicle: VehicleChoice) {
        switch (site.id, vehicle.id) {
        case (_, VehicleChoice.builderCraftID):
            if let plan = CraftFlightPlan.make(builder.craft) { enterTSR(plan: plan) } else { enterTSR() }
        default: enterTSR()
        }
        hideMenu()
    }

    /// Back to the title screen (not while a flight or a firing is in progress). The title backdrop is space: the
    /// real round Earth (terrain, ocean, atmosphere, clouds) seen from ~12,000 km with the stars, drifting slowly.
    func showMenu(stage: String = "choice") {
        if let t = tsr, tsrMode, t.tPlus != nil, t.phase != "done" { return }
        if let s = sim, !tsrMode, s.phase != .safed && s.phase != .purge { return }
        if !tsrMode || tsrPlan != nil { enterTSR() }
        ui.showMainMenu = true
        ui.menuStage = stage
    }

    /// Leave the title flow (scene already chosen).
    func hideMenu() {
        ui.showMainMenu = false
        ui.menuStage = nil
    }

    /// Title backdrop camera: the whole Earth off to one side, star field around it, slow drift (TSR scene).
    private func menuBackdropCamera(_ dt: Double) {
        camera.distanceGoal = nil
        let want: Double = 1.25e7
        let k: Double = 1 - exp(-dt * 0.9)
        camera.distance += (want - camera.distance) * k
        camera.yaw += dt * 0.012
        camera.pitch += (-0.5 - camera.pitch) * (1 - exp(-dt * 0.8))
        camera.screenOffset = SIMD2<Double>(-3.6e6, 1.4e6)    // Earth sits right of centre, under the menu card
    }

    // MARK: scene

    /// Switch between the outdoor McGregor-style test stand and the indoor hangar (only while the engine is safed).
    func setScene(outdoor o: Bool) {
        if let s = sim, s.phase != .safed { return }
        leaveBuilder()
        if tv1Mode { leavePad() }
        if tsrMode { leaveTSR() }
        outdoor = o
        configureImpingementSurfaces()
        if let e = engineEntity { e.position = mountPoint }
        frameCamera()
        ui.site = o ? "stand" : "hangar"
        ui.outdoor = o
        persistSite()
    }

    private func persistSite() {
        UserDefaults.standard.set(ui.site, forKey: "site")
        UserDefaults.standard.set(outdoor, forKey: "sceneOutdoor")
    }

    /// Cycle STAND → TV-1 PAD → HANGAR (only while nothing is firing / flying).
    func cycleSite() {
        if let s = sim, s.phase != .safed && s.phase != .purge { return }
        if let f = flight, f.phase == .countdown { return }
        if let f = flight, f.missionTime >= 0 && f.phase != .done && f.phase != .lost && f.phase != .aborted { return }
        if let t = tsr, tsrMode, t.tPlus != nil, t.phase != "done" { return }
        if builderMode { setScene(outdoor: true); return }
        if tsrMode { setScene(outdoor: false) }
        else if tv1Mode { leavePad(); enterTSR() }
        else if outdoor { enterPad() }
        else { setScene(outdoor: true) }
    }

    // MARK: TSR (launch to orbit)

    func enterTSR(plan: CraftFlightPlan? = nil) {
        leaveBuilder()
        tsrPlan = plan
        buildingFocusGoal = nil
        if ui.buildingFocus != nil { ui.buildingFocus = nil }
        if tv1Mode { leavePad() }
        outdoor = true
        tsrMode = true
        configureImpingementSurfaces()
        engineEntity = nil
        ui.enginePlaced = false
        ui.engineSelected = false
        resetTSR()
        ui.site = "tsr"
        ui.outdoor = true
        ui.cameraNames = ["MAIN"]
        ui.cameraMode = 0
        frameCamera()
        UserDefaults.standard.set(true, forKey: "sceneOutdoor")
    }

    private func leaveTSR() {
        tsrMode = false
        tsr = nil
        sim = nil
        ui.tsrSelected = nil
        camera.maxDistance = 120
        camera.near = 0.05
        camera.planet = nil
        camera.frame = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
    }

    /// World (renderer) centre of the round Earth: straight below the TSR pad by R⊕. F9Flight's pad frame is the
    /// Earth-fixed tangent frame with its origin on the pad deck at radius R⊕, and the renderer places the pad frame at
    /// F9PadSite.center, so this sphere is exactly the sim's planet (and does not rotate in render space).
    static var earthCentreWorld: DVec3 { F9PadSite.center + DVec3(0, -F9Frames.earthRadius, 0) }

    /// Shortest-arc rotation taking +Y to the unit vector `up` (the camera's local-vertical frame).
    static func upFrame(_ up: DVec3) -> simd_quatd {
        let y = DVec3(0, 1, 0)
        let c = simd_dot(y, up)
        if c < -0.999999 { return simd_quatd(ix: 1, iy: 0, iz: 0, r: 0) }
        let ax = simd_cross(y, up)
        return simd_normalize(simd_quatd(ix: ax.x, iy: ax.y, iz: ax.z, r: 1 + c))
    }

    /// Fresh vehicle on the pad (full tanks, every part enabled), autopilot armed.
    func resetTSR() {
        let f = tsrPlan.map { F9Flight(design: $0.design) } ?? F9Flight()
        f.waveOrigin = F9PadSite.center
        tsr = f
        sim = f.engines[0].sim
        tsrFocus = nil
        ui.tsrMarkers = []
        ui.tsrMarkerPicked = nil
        tsrWarp = 1
        ui.tsrWarp = 1
        ui.tsrSelected = nil
        ui.running = false
        ui.starting = false
        frameCamera()
    }

    func tsrLaunch() { tsr?.launch() }

    func tsrPerform(_ action: F9PartInfo.Action, on id: String) {
        guard let f = tsr else { return }
        f.perform(action, on: id)
        pushTSR(f)
    }

    func tsrSetWarp(_ w: Double) {
        let v: Double = tsr.map { min(w, tsrMaxWarp($0)) } ?? w
        tsrWarp = v
        if ui.tsrWarp != v { ui.tsrWarp = v }
    }

    /// World (renderer) position of a pad-frame point.
    func tsrWorld(_ p: DVec3) -> DVec3 { F9PadSite.center + p }

    /// The engine whose plume / sound the single-plume renderer shows: the centre booster engine (or the first one
    /// still burning) while the booster flies, the RVac after staging.
    private func tsrRepresentativeEngine(_ f: F9Flight) -> F9Engine {
        if f.bodyU != nil { return f.rvac }
        let b = f.boosterEngines
        if b[0].running || b[0].sim.combustion > 0.05 { return b[0] }
        return b.first { $0.running } ?? b[0]
    }

    /// One plume per burning engine (all 9 booster engines + the RVac), each from its own sim: on/off, throttle
    /// (plume state), gimbal (exit point swung about the pivot + exhaust axis). Also the per-engine bell glow.
    private func tsrPlumes(_ fl: F9Flight, cam: DVec3, into f: inout FrameState) {
        let poses = fl.segmentPoses()
        let nE = tsrModel.engines.count
        let iRvac = 1 + nE + 2                       // booster, engines…, interstage, s2, rvac (F9Model.all order)
        let rvacIndex = fl.engines.count - 1
        var boosterBurning = 0
        for (k, e) in fl.engines.enumerated() {
            let s = e.sim
            let isRvac = k == rvacIndex
            // bell liner glow follows the wall temperature (cools over ~20 s) and the live combustion brightness
            let comp = isRvac ? iRvac : 1 + k
            if isRvac || k < nE || tsrPlan != nil {
                // reentry: bells on the leading (windward) end glow with the sim's leading-end temperature
                var wall: Double = s.wallTemp
                if let b = fl.body(of: e.segment), b.plasma > 0.001 || b.leadingTemp > 400 {
                    let vb: DVec3 = b.vRelBody
                    let vl = simd_length(vb)
                    let lead: Double = vl > 1 ? smoothstepd(0.3, 0.8, -vb.y / vl) : 0     // engines facing the airflow
                    let heated: Double = 293 + (b.leadingTemp - 293) * lead
                    wall = max(wall, heated)
                }
                let g = SIMD2<Float>(Float(wall), Float(s.plume.brightness + s.plume.flash))
                if let plan = tsrPlan {
                    if k < plan.engineParts.count { craftGlow[plan.engineParts[k]] = g }
                } else {
                    f.f9Glow[comp] = g
                }
            }
            guard s.plume.active > 0.01 || s.plume.flash > 0.01, let pose = poses[e.segment.name] else { continue }
            if !isRvac { boosterBurning += 1 }
            let pv = e.slot.pivot
            let exitLocal = pv + simd_act(s.gimbal.rotation, e.slot.exit - pv)
            let exitW = tsrWorld(pose.position + simd_act(pose.orientation, e.segment.toBody(exitLocal) - e.segment.offset))
            let axis = simd_act(pose.orientation, s.gimbal.exhaustAxis)
            let hit = s.impingement
            let imp = hit.hit ? hit.point : exitW + axis * 200
            var p = PlumeInstance()
            p.plume = s.plume
            p.exit = (exitW - cam).float
            p.axis = axis.float
            p.axisFar = axis.float
            p.impingement = (imp - cam).float
            p.exitRadiusPhysical = Float(s.exitRadiusPhysical)
            // ONE engine look for the stand, the TSR preset and builder crafts: keyed by the engine model the sim flies
            p.setEngine(GameEngine.engineModel(of: s.def, rvac: isRvac), expansion: s.def.expansionRatio)
            p.rich = Float(s.richness)
            p.copper = Float(s.engineRich)
            f.plumes.append(p)
        }
        // the single ground-interaction draw stands for the whole cluster: wider wall jet (≈ √N momentum)
        if boosterBurning > 1 { f.plume.wallJetRadius *= min(Double(boosterBurning).squareRoot(), 3) }
    }

    /// Reentry heating per hot body (sim F9Body.plasma / leadingTemp / heatFlux / dynamicPressure, visual only): hull
    /// axis from the body origin (engine end) to its top, the relative airflow, skin temperature; then which draws belong
    /// to which body (segment names) and the plasma trails. All in the pad frame, camera-relative at the end.
    private func tsrPlasmas(_ fl: F9Flight, cam: DVec3, into f: inout FrameState) {
        var segHeat: [String: Int] = [:]
        for b in fl.bodies where !b.landed && (b.plasma > 0.01 || b.leadingTemp > 650) {
            let q = F9Frames.padOrientation(b.orientation, time: fl.time)
            let p = F9Frames.padPosition(b.position, time: fl.time)
            let len: Double = b.length
            let baseW: DVec3 = tsrWorld(p)
            let topW: DVec3 = tsrWorld(p + simd_act(q, DVec3(0, len, 0)))
            let vb: DVec3 = b.vRelBody
            let vl = simd_length(vb)
            if vl < 1 { continue }
            let flowPad: DVec3 = simd_act(q, -vb / vl)
            let small = b.segments.first?.name == "payload"
            var inst = PlasmaInstance()
            inst.base = (baseW - cam).float
            inst.top = (topW - cam).float
            inst.radius = small ? 0.3 : Float(b.segments.first?.spec.radius ?? F9Assembly.radius)
            inst.strength = Float(min(b.plasma, 1))
            inst.flow = flowPad.float
            inst.speedKms = Float(vl / 1000)
            // peak skin temperature: the sim's lumped leading-end temperature, or (while the plasma is up) the radiative
            // equilibrium of the stagnation flux (εσT⁴ = q, ε 0.85) so the windward skin glows with the shock layer
            let flux: Double = max(b.heatFlux, 0)
            let tEq: Double = pow(flux / (0.85 * 5.670374e-8), 0.25)
            let gate: Double = smoothstepd(0.05, 0.5, b.plasma)
            inst.skinTemp = Float(min(max(b.leadingTemp, 0.85 * tEq * gate), 2300))
            let lq: Double = log10(max(b.dynamicPressure, 1))
            inst.qNorm = Float(smoothstepd(2.7, 4.6, lq))
            inst.fluxNorm = Float(smoothstepd(4.3, 6.48, log10(max(flux, 1))))
            inst.seed = GameEngine.plasmaSeed(b.name)
            let k = f.plasmas.count
            f.plasmas.append(inst)
            for sg in b.segments { segHeat[sg.name] = k }
        }
        f.f9DrawHeat = f.f9Draws.indices.map { i in
            i < tsrComponentSegs.count ? (segHeat[tsrComponentSegs[i]] ?? -1) : -1
        }
        updatePlasmaTrails(fl)
        f.trails = plasmaTrailInstances(cam: cam)
        // craft draws are built after this call (tsrCraftDraws): their mapping is set there via plasmaSegHeat
        plasmaSegHeat = segHeat
    }

    private var plasmaSegHeat: [String: Int] = [:]

    /// Stable 0…~10 noise seed per body name (no per-launch randomness: same look every replay).
    static func plasmaSeed(_ name: String) -> Float {
        var h: UInt32 = 2166136261
        for c in name.utf8 { h = (h ^ UInt32(c)) &* 16777619 }
        return Float(h % 1000) * 0.0101
    }

    /// Trail glow of a sample of age `age` (s) born at heating `heat`: the ionised gas recombines within a few seconds
    /// (longer when hotter), so the bright trail length scales with heating and speed.
    static func trailGlow(heat: Float, age: Float) -> Float {
        let tau: Float = 0.6 + 1.9 * heat
        return heat * expf(-age / tau)
    }
    /// Faint smoke / hot-air haze left behind (lingers, only in thicker air).
    static func trailSmoke(smoke: Float, age: Float) -> Float {
        let rise: Float = min(age / 0.8, 1)
        return smoke * rise * expf(-age / 11)
    }

    /// Plasma trail histories: a sample of each glowing body's trailing end every 0.05 s of sim time (pad frame,
    /// double precision), aged out when its glow and smoke are gone. Trails outlive their body (the gas stays in the air).
    private func updatePlasmaTrails(_ fl: F9Flight) {
        let now: Double = fl.time
        if now < plasmaTrailTime - 0.5 { plasmaTrails.removeAll() }      // sim reset / new flight
        plasmaTrailTime = now
        var seen = Set<String>()
        for b in fl.bodies where !b.landed {
            let vb: DVec3 = b.vRelBody
            let vl = simd_length(vb)
            let heat = Float(min(max(b.plasma, 0), 1))
            guard vl > 1 else { continue }
            if heat < 0.02 && plasmaTrails[b.name] == nil { continue }
            let q = F9Frames.padOrientation(b.orientation, time: now)
            let p = F9Frames.padPosition(b.position, time: now)
            let len: Double = b.length
            let ua: DVec3 = simd_act(q, DVec3(0, 1, 0))
            let travel: DVec3 = simd_act(q, vb / vl)
            let R: Double = b.segments.first?.name == "payload" ? 0.3 : (b.segments.first?.spec.radius ?? F9Assembly.radius)
            let cw: Double = simd_dot(ua, travel)
            let sw: Double = (max(1 - cw * cw, 0)).squareRoot()
            let hAlong: Double = 0.5 * len * abs(cw) + R * sw
            let centre: DVec3 = p + ua * (0.5 * len)
            let rear: DVec3 = centre - travel * hAlong
            let crossHalf: Double = max(0.5 * len * sw, R)
            let smoke = Float(smoothstepd(82_000, 45_000, b.altitude)) * heat
            var tr = plasmaTrails[b.name] ?? PlasmaTrailHistory()
            if tr.samples.isEmpty && tr.head == nil { tr.seed = GameEngine.plasmaSeed(b.name) }
            seen.insert(b.name)
            let hot = heat >= 0.02
            if hot {
                let last = tr.samples.last
                let step: Double = last.map { simd_length(rear - $0.pos) } ?? 0
                if last == nil || (now - (last?.time ?? 0) >= 0.05 && step > 1) {
                    tr.arc += step
                    tr.samples.append(.init(pos: rear, time: now, heat: heat, radius: Float(crossHalf * 0.8),
                                            smoke: smoke, arc: tr.arc))
                }
                tr.head = rear
                tr.headHeat = heat
                tr.headRadius = Float(crossHalf * 0.8)
                tr.headSmoke = smoke
                tr.speedKms = Float(vl / 1000)
            } else {
                tr.head = nil
            }
            plasmaTrails[b.name] = tr
        }
        // bodies gone (landed / removed): their trails keep ageing without a live head
        for k in Array(plasmaTrails.keys) where !seen.contains(k) { plasmaTrails[k]?.head = nil }
        for (k, var tr) in plasmaTrails {
            while let s0 = tr.samples.first {
                let age = Float(now - s0.time)
                let alive = GameEngine.trailGlow(heat: s0.heat, age: age) > 0.004 || GameEngine.trailSmoke(smoke: s0.smoke, age: age) > 0.01
                if alive && age < 45 && tr.samples.count <= 900 { break }
                tr.samples.removeFirst()
            }
            if tr.samples.isEmpty && tr.head == nil { plasmaTrails[k] = nil } else { plasmaTrails[k] = tr }
        }
    }

    /// Camera-relative trail ribbons, head first (the renderer decimates them to the quality tier's point budget).
    private func plasmaTrailInstances(cam: DVec3) -> [TrailInstance] {
        var out: [TrailInstance] = []
        let now: Double = plasmaTrailTime
        for name in plasmaTrails.keys.sorted() {
            guard let tr = plasmaTrails[name], tr.samples.count + (tr.head == nil ? 0 : 1) >= 2 else { continue }
            var inst = TrailInstance()
            inst.seed = tr.seed
            inst.speedKms = tr.speedKms
            inst.ion = Float(smoothstepd(1.8, 3.8, Double(tr.speedKms)))
            var pts: [TrailPoint] = []
            pts.reserveCapacity(tr.samples.count + 1)
            var headArc: Double = tr.arc
            if let h = tr.head, let last = tr.samples.last {
                headArc = tr.arc + simd_length(h - last.pos)
                let rel: Vec3 = (tsrWorld(h) - cam).float
                let r: Float = tr.headRadius * (1 + 0.25 * tr.headHeat)
                pts.append(TrailPoint(pos: Vec4(rel, r), info: Vec4(Float(headArc), tr.headHeat, 0, 0)))
                inst.headGlow = tr.headHeat
            }
            for s in tr.samples.reversed() {
                let age = Float(now - s.time)
                let rel: Vec3 = (tsrWorld(s.pos) - cam).float
                let spread: Float = (2.0 + 5.0 * (1 - s.smoke)) * age.squareRoot()      // thinner air diffuses faster
                let r: Float = s.radius * (1 + 0.25 * s.heat) + spread
                let g: Float = GameEngine.trailGlow(heat: s.heat, age: age)
                let sm: Float = GameEngine.trailSmoke(smoke: s.smoke, age: age)
                pts.append(TrailPoint(pos: Vec4(rel, r), info: Vec4(Float(s.arc), g, age, sm)))
            }
            inst.headArc = Float(headArc)
            inst.points = pts
            out.append(inst)
            if out.count >= 6 { break }
        }
        return out
    }

    /// Every tappable physical part of the TSR as a capped cylinder in its segment frame: each engine (exit → just
    /// above the gimbal), the booster engine skirt, the four propellant tanks, the interstage, each flush RCS port
    /// (a small disc on the skin), the fairing while attached, the payload once it is exposed.
    private func tsrPartVolumes(_ f: F9Flight) -> [TSRPartVolume] {
        if let plan = tsrPlan { return craftPartVolumes(f, plan) }
        var v: [TSRPartVolume] = []
        let R: Double = F9Assembly.radius
        let A = F9Assembly.self
        for e in f.engines {
            let isRvac = e.segment === f.segU
            let rr: Double = Double(EngineLook.bell(GameEngine.engineModel(of: e.sim.def, rvac: isRvac)).exitRadius)
            let top = DVec3(e.slot.pivot.x, e.slot.pivot.y + 0.3, e.slot.pivot.z)
            v.append(TSRPartVolume(id: e.id, segment: e.segment, a: e.slot.exit, b: top, r: rr * 0.92))
        }
        func axial(_ id: String, _ seg: F9Segment, _ y0: Double, _ y1: Double) {
            v.append(TSRPartVolume(id: id, segment: seg, a: DVec3(0, y0, 0), b: DVec3(0, y1, 0), r: R))
        }
        let bLoxTop: Double = A.boosterSkirt + A.boosterLOXHeight
        let uLoxTop: Double = A.upperSkirt + A.upperLOXHeight
        axial("booster.skirt", f.segB, 0, A.boosterSkirt)
        axial("booster.lox", f.segB, A.boosterSkirt, bLoxTop)
        axial("booster.ch4", f.segB, bLoxTop, A.boosterTankTop)
        axial("interstage", f.segB, A.boosterTankTop, A.boosterTop)
        axial("upper.lox", f.segU, A.upperSkirt, uLoxTop)
        axial("upper.ch4", f.segU, uLoxTop, A.upperTankTop)
        for t in f.thrusters {
            guard let port = tsrRCSPort(t, f) else { continue }
            let out = simd_normalize(DVec3(port.position.x, 0, port.position.z))
            v.append(TSRPartVolume(id: t.id, segment: t.segment, a: port.position - out * 0.15, b: port.position + out * 0.15, r: 0.2))
        }
        if f.fairing == "attached" { axial("fairing", f.segFp, 0, A.fairingLength * 0.9) }
        if f.fairing == "separated" && !f.payloadSep {
            v.append(TSRPartVolume(id: "payload", segment: f.segP, a: DVec3(0, 0, 0), b: DVec3(0, 0.25, 0), r: 0.6))
        }
        return v
    }

    /// World endpoints of a part volume (nil when its segment has no pose).
    private func tsrVolumeWorld(_ pv: TSRPartVolume, _ poses: [String: F9Flight.Pose]) -> (DVec3, DVec3)? {
        guard let pose = poses[pv.segment.name] else { return nil }
        let s = pv.segment
        let la: DVec3 = s.toBody(pv.a) - s.offset
        let lb: DVec3 = s.toBody(pv.b) - s.offset
        let wa: DVec3 = tsrWorld(pose.position + simd_act(pose.orientation, la))
        let wb: DVec3 = tsrWorld(pose.position + simd_act(pose.orientation, lb))
        return (wa, wb)
    }

    /// Ray vs capped cylinder a→b, radius r: nearest positive hit distance.
    static func rayCylinder(_ o: DVec3, _ d: DVec3, _ a: DVec3, _ b: DVec3, _ r: Double) -> Double? {
        rayCappedCylinder(o, d, a, b, r)
    }

    private func tsrPick(_ ray: Ray, _ f: F9Flight) -> String? {
        let poses = f.segmentPoses()
        var best: (Double, String)? = nil
        for pv in tsrPartVolumes(f) {
            guard let w = tsrVolumeWorld(pv, poses) else { continue }
            if let t = GameEngine.rayCylinder(ray.origin, ray.direction, w.0, w.1, pv.r), best == nil || t < best!.0 { best = (t, pv.id) }
        }
        return best?.1
    }

    /// Selected part: blue pulse volume for the renderer and the bubble's screen anchor (points, top-left origin).
    private func tsrSelection(_ fl: F9Flight, cam: DVec3, view: float4x4, into f: inout FrameState) {
        guard let sel = ui.tsrSelected, let pv = tsrPartVolumes(fl).first(where: { $0.id == sel }),
              let w = tsrVolumeWorld(pv, fl.segmentPoses()) else {
            if ui.tsrSelectedAnchor != nil { ui.tsrSelectedAnchor = nil }
            return
        }
        let pulse: Double = 0.55 + 0.45 * sin(simTime * 6.0)
        f.selA = Vec4((w.0 - cam).float, Float(pv.r))
        f.selB = Vec4((w.1 - cam).float, Float(pulse))
        let mid: DVec3 = (w.0 + w.1) * 0.5 - cam
        let aspect = Float(viewSize.width / max(viewSize.height, 1))
        let vp: float4x4 = camera.projection(aspect: aspect) * view
        let clip: Vec4 = vp * Vec4(mid.float, 1)
        var anchor: CGPoint? = nil
        if clip.w > 1e-4 {
            let nx = Double(clip.x / clip.w), ny = Double(clip.y / clip.w)
            let sx: Double = (nx * 0.5 + 0.5) * Double(viewSize.width)
            let sy: Double = (0.5 - ny * 0.5) * Double(viewSize.height)
            anchor = CGPoint(x: sx, y: sy)
        }
        let old = ui.tsrSelectedAnchor
        let moved: Bool = {
            guard let a = anchor, let o = old else { return (anchor == nil) != (old == nil) }
            return abs(a.x - o.x) > 0.5 || abs(a.y - o.y) > 0.5
        }()
        if moved { ui.tsrSelectedAnchor = anchor }
    }

    /// Builder craft in flight: every part drawn from its segment's pose (CraftFlightPlan placements); engines swung
    /// about their gimbal pivot; fairing halves from their own segments; tanks frost while loaded.
    private func tsrCraftDraws(_ f: F9Flight, _ plan: CraftFlightPlan, cam: DVec3) -> [CraftDraw] {
        let poses = f.segmentPoses()
        let states = f.engineStates
        var out: [CraftDraw] = []
        func segMatrix(_ name: String) -> float4x4? {
            guard let p = poses[name] else { return nil }
            let q = p.orientation
            let qf = simd_quatf(ix: Float(q.imag.x), iy: Float(q.imag.y), iz: Float(q.imag.z), r: Float(q.real))
            return float4x4(translation: (tsrWorld(p.position) - cam).float) * float4x4(qf)
        }
        func local(_ cp: CraftPose) -> float4x4 {
            let q = cp.rotation
            let qf = simd_quatf(ix: Float(q.imag.x), iy: Float(q.imag.y), iz: Float(q.imag.z), r: Float(q.real))
            return float4x4(translation: cp.position.float) * float4x4(qf)
        }
        let seg: [String: F9Segment] = ["booster": f.segB, "upper": f.segU, "payload": f.segP]
        var segs: [String] = []
        defer { tsrCraftSegs = segs }
        for (id, pl) in plan.placements {
            guard let part = plan.craft.part(id) else { continue }
            if part.kind == .fairing {
                for (h, name) in [(1, "fairing.plusX"), (2, "fairing.minusX")] {
                    guard let m = segMatrix(name) else { continue }
                    out.append(CraftDraw(part: part, half: h, model: m * local(pl.pose)))
                    segs.append(name)
                }
                continue
            }
            guard let m = segMatrix(pl.segment) else { continue }
            var model = m * local(pl.pose)
            var d = CraftDraw(part: part, model: model)
            if part.kind == .engine, let k = plan.engineParts.firstIndex(of: id), k < states.count {
                let st = states[k]
                let piv = Vec3(0, -0.25, 0)
                let g = float4x4(rotationAxis: Vec3(0, 0, 1), angle: Float(st.gimbalYaw)) * float4x4(rotationAxis: Vec3(1, 0, 0), angle: Float(st.gimbalPitch))
                model = model * float4x4(translation: piv) * g * float4x4(translation: -piv)
                d.model = model
                d.glow = craftGlow[id] ?? SIMD2<Float>(293, 0)
            }
            if part.kind == .tank, let s = seg[pl.segment], part.propellant != .kerolox {
                // frost while loaded (cryogenic), fading as the tank empties
                let cap: Double = (s.spec.lox?.capacity ?? 0) + (s.spec.ch4?.capacity ?? 0)
                let have: Double = s.lox + s.ch4
                d.frost = cap > 1 ? Float(min(max(have / cap, 0), 1)) * 0.85 : 0
            }
            out.append(d)
            segs.append(pl.segment)
        }
        return out
    }

    /// Tappable volumes of a builder craft in flight: each part as a capped cylinder in its segment frame, mapped to
    /// the F9Flight part ids (engines, booster / upper tanks, interstage, fairing, payload, RCS pods).
    private func craftPartVolumes(_ f: F9Flight, _ plan: CraftFlightPlan) -> [TSRPartVolume] {
        var v: [TSRPartVolume] = []
        let seg: [String: F9Segment] = ["booster": f.segB, "upper": f.segU, "payload": f.segP, "fairing.plusX": f.segFp]
        var podIndex: [String: Int] = [:]
        for id in plan.placements.keys.sorted() {
            guard let pl = plan.placements[id], let part = plan.craft.part(id), let s = seg[pl.segment] else { continue }
            let a: DVec3 = pl.pose.point(DVec3(0, part.bottomY, 0))
            let b: DVec3 = pl.pose.point(DVec3(0, part.topY, 0))
            var pid: String? = nil
            switch part.kind {
            case .engine:
                if let k = plan.engineParts.firstIndex(of: id), k < f.engines.count { pid = f.engines[k].id }
            case .tank: pid = pl.segment == "booster" ? "booster.lox" : (pl.segment == "upper" ? "upper.lox" : nil)
            case .interstage, .decoupler: pid = pl.segment == "booster" ? "interstage" : nil
            case .fairing: pid = f.fairing == "attached" ? "fairing" : nil
            case .payload: pid = (f.fairing == "separated" || plan.fairingPart == nil) && !f.payloadSep ? "payload" : nil
            case .rcs:
                let prefix = pl.segment
                let n = podIndex[prefix, default: 0]
                podIndex[prefix] = n + 1
                pid = "\(prefix).rcs.\(n * 4)"
                let c: DVec3 = pl.pose.point(DVec3(0.17, 0, 0))
                v.append(TSRPartVolume(id: pid!, segment: s, a: c - DVec3(0, 0.45, 0), b: c + DVec3(0, 0.45, 0), r: 0.4))
                continue
            default: break
            }
            guard let i = pid else { continue }
            v.append(TSRPartVolume(id: i, segment: s, a: a, b: b, r: part.outerRadius))
        }
        return v
    }

    private func tsrComponentDraws(_ f: F9Flight, cam: DVec3) -> [(Int, float4x4)] {
        let poses = f.segmentPoses()
        let m = tsrModel
        let cfg = m.config
        func segModel(_ name: String, meshOrigin: Float) -> float4x4? {
            guard let p = poses[name] else { return nil }
            let q = p.orientation
            let qf = simd_quatf(ix: Float(q.imag.x), iy: Float(q.imag.y), iz: Float(q.imag.z), r: Float(q.real))
            return float4x4(translation: (tsrWorld(p.position) - cam).float) * float4x4(qf) * float4x4(translation: Vec3(0, -meshOrigin, 0))
        }
        var out: [(Int, float4x4)] = []
        // component indices follow F9Model.all: booster, engines 0…8, interstage, s2, rvac, fairingA, fairingB, adapter, banana
        let nE = m.engines.count
        let iInter = 1 + nE, iS2 = iInter + 1, iRvac = iS2 + 1, iFA = iRvac + 1, iFB = iFA + 1, iAd = iFB + 1, iBan = iAd + 1
        let states = f.engineStates
        func gimbalRot(_ st: F9EngineState) -> float4x4 {
            float4x4(rotationAxis: Vec3(0, 0, 1), angle: Float(st.gimbalYaw)) * float4x4(rotationAxis: Vec3(1, 0, 0), angle: Float(st.gimbalPitch))
        }
        if let b = segModel("booster", meshOrigin: 0) {
            out.append((0, b * m.booster.restTransform))
            out.append((iInter, b * m.interstage.restTransform))
            for (k, comp) in m.engines.enumerated() {
                // the sim's engine k sits where the mesh's engine k sits (same ring layout)
                let st: F9EngineState? = k < states.count ? states[k] : nil
                let g = st.map { gimbalRot($0) } ?? matrix_identity_float4x4
                out.append((1 + k, b * comp.restTransform * g))
            }
        }
        if let u = segModel("upper", meshOrigin: cfg.s2Base) {
            out.append((iS2, u * m.s2.restTransform))
            let g = states.last.map { gimbalRot($0) } ?? matrix_identity_float4x4
            out.append((iRvac, u * m.rvac.restTransform * g))
            out.append((iAd, u * m.payloadAdapter.restTransform))
        }
        // fairing halves: the segment frame is the fairing base centre; F9Mesh parts hang off the hinge
        if let a = segModel("fairing.plusX", meshOrigin: cfg.s2Top) { out.append((iFA, a * m.fairingA.restTransform)) }
        if let bb = segModel("fairing.minusX", meshOrigin: cfg.s2Top) { out.append((iFB, bb * m.fairingB.restTransform)) }
        if let p = segModel("payload", meshOrigin: cfg.s2Top + cfg.adapterHeight) { out.append((iBan, p * m.banana.restTransform)) }
        // segment of each draw (reentry heating: which body's glow it takes)
        tsrComponentSegs = out.map { (idx, _) -> String in
            if idx == iS2 || idx == iRvac || idx == iAd { return "upper" }
            if idx == iFA { return "fairing.plusX" }
            if idx == iFB { return "fairing.minusX" }
            if idx == iBan { return "payload" }
            return "booster"                                   // booster, its engines, the interstage
        }
        return out
    }

    // MARK: TSR vehicles, focus, map

    static let tsrVehicleNames: [String] = ["stack", "booster", "upper", "payload"]

    /// The body the camera follows: the focused one (Take Control), else the autopilot's active vehicle.
    func tsrFocusBody(_ f: F9Flight) -> F9Body {
        if let n = tsrFocus, let b = f.bodies.first(where: { $0.name == n }) { return b }
        return f.activeBody
    }

    /// World (render) position of the focused body's CoM.
    private func tsrFocusWorld(_ f: F9Flight) -> DVec3 {
        tsrWorld(F9Frames.padPosition(tsrFocusBody(f).comWorld, time: f.time))
    }

    /// Bodies shown as vehicles on the map (booster, upper stage / stack, payload; not the fairing halves).
    private func tsrVehicles(_ f: F9Flight) -> [F9Body] {
        f.bodies.filter { GameEngine.tsrVehicleNames.contains($0.name) }
    }

    /// Take Control: camera + focus go to that vehicle; every other body keeps flying (S2 on its autopilot, the
    /// booster ballistic) because the sim integrates all bodies every step regardless of focus.
    func tsrTakeControl(_ name: String) {
        guard let f = tsr, f.bodies.contains(where: { $0.name == name }) else { return }
        tsrFocus = name == f.activeBody.name ? nil : name
        ui.tsrSelected = nil
        ui.tsrMarkerPicked = nil
        camera.screenOffset = .zero
    }

    /// MAP button: ease out to the whole-Earth view, or back in to the vehicle.
    func tsrToggleMap() {
        camera.distanceGoal = camera.mapBlend > 0.5 ? 170 : 1.4e7
    }

    /// Camera-relative trajectory of every vehicle in flight: the osculating Kepler orbit from the vehicle forward,
    /// cut where it meets the surface (ballistic booster arc to impact), one strip per vehicle. Point w encodes
    /// colour index + 0.999 × fraction along (0 = focused vehicle, 1 = others).
    private func tsrOrbitLines(_ f: F9Flight, cam: DVec3) -> (points: [Vec4], ranges: [Range<Int>]) {
        guard f.tPlus != nil else { return ([], []) }
        let focus = tsrFocusBody(f)
        var out: [Vec4] = []
        var ranges: [Range<Int>] = []
        let R: Double = F9Frames.earthRadius
        for b in tsrVehicles(f) where !b.landed && b.altitude > 2_000 && ranges.count < 4 {
            let pts = F9Frames.orbitPoints(b.comWorld, b.velocity, count: 256)
            if pts.count < 2 { continue }
            let colour: Float = b === focus ? 0 : 1
            let start = out.count
            let n = Double(max(pts.count - 1, 1))
            for (i, p) in pts.enumerated() {
                if i > 0 && simd_length(p) < R { break }
                let w = tsrWorld(F9Frames.padPosition(p, time: f.time))
                let along: Float = Float(Double(i) / n) * 0.999
                out.append(Vec4((w - cam).float, colour + along))
            }
            if out.count - start >= 2 { ranges.append(start..<out.count) } else { out.removeLast(out.count - start) }
        }
        return (out, ranges)
    }

    /// Screen point (view points, top-left origin) of a camera-relative position; nil behind the camera.
    func tsrProject(_ rel: DVec3, view: float4x4) -> CGPoint? {
        let aspect = Float(viewSize.width / max(viewSize.height, 1))
        let vp: float4x4 = camera.projection(aspect: aspect) * view
        let clip: Vec4 = vp * Vec4(rel.float, 1)
        guard clip.w > 1e-4 else { return nil }
        let nx = Double(clip.x / clip.w), ny = Double(clip.y / clip.w)
        let sx: Double = (nx * 0.5 + 0.5) * Double(viewSize.width)
        let sy: Double = (0.5 - ny * 0.5) * Double(viewSize.height)
        return CGPoint(x: sx, y: sy)
    }

    /// Vehicle markers: shown once there is more than one vehicle or the view is zooming out to the map.
    private func tsrUpdateMarkers(_ f: F9Flight, cam: DVec3, view: float4x4) {
        let vehicles = tsrVehicles(f)
        guard vehicles.count > 1 || camera.mapBlend > 0.02 else {
            if !ui.tsrMarkers.isEmpty { ui.tsrMarkers = [] }
            return
        }
        let focus = tsrFocusBody(f)
        let ec = GameEngine.earthCentreWorld
        let R: Double = F9Frames.earthRadius
        var list: [TSRMarker] = []
        for b in vehicles {
            // close in, the focused vehicle fills the view: no marker over it (it would eat part taps)
            if b === focus && camera.mapBlend < 0.3 { continue }
            let w = tsrWorld(F9Frames.padPosition(b.comWorld, time: f.time))
            // hidden behind the planet: the eye → vehicle segment enters the sphere first
            let d: DVec3 = w - cam
            let L: Double = simd_length(d)
            if L > 1 {
                let dir: DVec3 = d / L
                let oc: DVec3 = cam - ec
                let bq: Double = simd_dot(oc, dir)
                let cq: Double = simd_dot(oc, oc) - R * R
                let disc: Double = bq * bq - cq
                if disc > 0 {
                    let t: Double = -bq - disc.squareRoot()
                    if t > 0 && t < L - 50 { continue }
                }
            }
            guard let p = tsrProject(d, view: view) else { continue }
            let label: String
            switch b.name {
            case "stack": label = "TSR"
            case "booster": label = "BOOSTER"
            case "upper": label = "S2"
            default: label = "BANANA"
            }
            let detail = b.landed ? "DOWN" : String(format: "%.0f KM", max(b.altitude, 0) / 1000)
            let mx: Double = (Double(p.x) * 2).rounded() / 2
            let my: Double = (Double(p.y) * 2).rounded() / 2
            list.append(TSRMarker(id: b.name, label: label, detail: detail, x: mx, y: my, focused: b === focus))
        }
        if list != ui.tsrMarkers { ui.tsrMarkers = list }
    }

    /// Flight ids an action group drives.
    private func actionIDs(_ a: CraftAction, _ plan: CraftFlightPlan) -> [String] {
        var ids: [String] = []
        for p in a.parts { ids += plan.flightIDs[p] ?? [] }
        return ids
    }

    private func flightActionState(_ a: CraftAction, _ plan: CraftFlightPlan, _ f: F9Flight) -> FlightActionState {
        let ids = actionIDs(a, plan)
        let engines = ids.compactMap { f.engine($0) }
        let rcs = f.thrusters.filter { ids.contains($0.id) }
        let toggle = !engines.isEmpty || !rcs.isEmpty
        let on = toggle && engines.allSatisfy { $0.enabled } && rcs.allSatisfy { $0.enabled }
        var spent = true
        var oneShots = 0
        for id in ids {
            switch id {
            case "interstage": oneShots += 1; if f.bodyU == nil { spent = false }
            case "fairing": oneShots += 1; if f.fairing == "attached" { spent = false }
            case "payload": oneShots += 1; if !f.payloadSep { spent = false }
            default: break
            }
        }
        return FlightActionState(id: a.id, name: a.name, toggle: toggle, on: on, used: !toggle && oneShots > 0 && spent)
    }

    /// Action-group button in flight: engines / RCS toggle (engines on the pad = launch), separators separate, the
    /// fairing deploys, the payload releases. The autopilot keeps flying around what the player did.
    func tsrAction(_ aid: Int) {
        guard let f = tsr, let plan = tsrPlan, let a = plan.craft.actions.first(where: { $0.id == aid }) else { return }
        let ids = actionIDs(a, plan)
        let engines = ids.filter { f.engine($0) != nil }
        if !engines.isEmpty {
            if f.phase == "idle" && engines.contains(where: { $0.hasPrefix("booster") }) {
                for id in engines { _ = f.setEnabled(id, true) }
                f.launch()
            } else {
                let turnOn = !engines.allSatisfy { f.engine($0)?.enabled == true }
                for id in engines { _ = f.setEnabled(id, turnOn) }
            }
        }
        let rcs = ids.filter { $0.contains(".rcs.") }
        if !rcs.isEmpty {
            let turnOn = !f.thrusters.filter { rcs.contains($0.id) }.allSatisfy { $0.enabled }
            for id in rcs { _ = f.setEnabled(id, turnOn) }
        }
        if ids.contains("interstage") { _ = f.perform(.separate, on: "interstage") }
        if ids.contains("fairing") { _ = f.perform(.separate, on: "fairing") }
        if ids.contains("payload") { _ = f.perform(.deploy, on: "payload") }
        pushTSR(f)
    }

    /// Engine-diagram dot tapped: select that engine (blue pulse + its control bubble).
    func tsrSelect(_ id: String) {
        ui.tsrSelected = ui.tsrSelected == id ? nil : id
    }

    func pushTSR(_ f: F9Flight) {
        var u = TSRUIState()
        let t = f.snapshot()
        u.phase = TSRUIState.phaseName(f.phase)
        if let tp = t.tPlus { u.clock = "T+ " + GameEngine.clock(tp) } else { u.clock = f.phase == "idle" ? "T- 00:00:05" : "T- 00:00:00" }
        u.stage = t.stage
        u.altitudeKm = t.altitude / 1000
        u.speed = t.speedInertial
        u.airSpeed = t.speedRelative
        u.apoKm = t.apoapsis.map { $0 / 1000 }
        u.periKm = t.periapsis.map { $0 / 1000 }
        u.qKPa = t.dynamicPressure / 1000
        u.maxQKPa = t.maxQ / 1000
        u.mach = t.mach
        u.accelG = t.accelG
        u.downrangeKm = t.downrange / 1000
        u.boosterPropT = t.boosterPropellant / 1000
        u.upperPropT = t.upperPropellant / 1000
        u.targetKm = t.targetAltitude / 1000
        u.orbit = t.orbitAchieved
        u.fairing = t.fairing
        u.payloadFlags = t.payloadFlags
        u.events = f.events.suffix(7).map { (e: F9Event) -> String in
            let ts = e.tPlus.map { String(format: "T+%03.0f", $0) } ?? "T-"
            return ts + "  " + e.text
        }
        u.parts = f.parts
        u.idle = f.phase == "idle"
        u.engineOn = f.engines.map { $0.sim.combustion > 0.05 }
        u.engineEnabled = f.engines.map { $0.enabled }
        // engine diagram: one dot per engine at its real (x, z) on its stage, scaled by the stage radius
        for e in f.engines {
            let stage = e.segment === f.segB ? 1 : 2
            let R: Double = max(e.segment.spec.radius, 0.5)
            let s = e.sim
            var st = 0
            if !e.enabled { st = 4 }
            else if s.phase == .failure { st = 3 }
            else if s.phase.isRunning { st = 2 }
            else if s.phase.isStarting || s.phase == .shutdown { st = 1 }
            let er: Double = s.def.exitDiameterM / 2 / R
            u.engineDots.append(EngineDot(id: e.id, stage: stage, x: e.slot.pivot.x / R, y: e.slot.pivot.z / R, size: er,
                                          state: st, throttle: s.throttleActualValue))
        }
        let bCap: Double = (f.segB.spec.lox?.capacity ?? 0) + (f.segB.spec.ch4?.capacity ?? 0)
        let uCap: Double = (f.segU.spec.lox?.capacity ?? 0) + (f.segU.spec.ch4?.capacity ?? 0)
        u.boosterPropFrac = bCap > 0 ? (f.segB.lox + f.segB.ch4) / bCap : 0
        u.upperPropFrac = uCap > 0 ? (f.segU.lox + f.segU.ch4) / uCap : 0
        u.staged = f.bodyU != nil
        // manual flight
        u.autopilot = f.autopilotOn
        u.manual = f.manual != nil
        u.manualPending = f.manualPending
        u.throttleCmd = f.manual?.throttle ?? f.stageThrottleCommand
        u.throttleActual = f.engines.filter { f.controlledBody.contains($0.segment) && $0.running }.map { $0.sim.throttleActualValue }.max() ?? 0
        u.rcsOn = f.manual?.rcs ?? f.thrusters.contains { $0.enabled }
        u.lock = f.manual.map { $0.lock == .prograde ? "PROGRADE" : ($0.lock == .retrograde ? "RETROGRADE" : "") } ?? ""
        u.targetRollDeg = f.manual?.targetRollDeg ?? 0
        u.targetPitchDeg = f.manual?.targetPitchDeg ?? f.noseAngles.pitchDeg
        u.targetHeadingDeg = f.manual?.targetHeadingDeg ?? f.noseAngles.headingDeg
        u.nextStage = tsrNextStage(f)
        u.maxWarp = tsrMaxWarp(f)
        u.ringsShown = ringsShown
        u.ringsToggle = ringsToggle
        u.fine = ringFine
        u.flying = f.tPlus != nil
        if let plan = tsrPlan {
            u.vehicleName = plan.craft.name
            let st = plan.craft.stats()
            u.boosterFuel = st.stages.first?.propellantType?.name ?? "Methalox"
            u.upperFuel = st.stages.count > 1 ? (st.stages[1].propellantType?.name ?? "Methalox") : "Methalox"
            u.actions = plan.craft.actions.map { flightActionState($0, plan, f) }
            u.parts = craftPartInfos(u.parts, plan, st)
        }
        if u != ui.tsr { ui.tsr = u }
    }

    /// Flight part-card names for a builder craft: the craft's own parts (CraftPart.displayName, the builder's names),
    /// never the TSR preset's. Ids stay the sim's; only the names change.
    private func craftPartInfos(_ parts: [F9PartInfo], _ plan: CraftFlightPlan, _ st: CraftStats) -> [F9PartInfo] {
        var names: [String: String] = [:]
        for (pid, ids) in plan.flightIDs {
            guard let p = plan.craft.part(pid) else { continue }
            for (j, id) in ids.enumerated() {
                names[id] = p.kind == .rcs ? "RCS thruster \(j + 1)" : p.displayName
            }
        }
        func fuel(_ stage: Int) -> String {
            let pt: Propellant? = stage < st.stages.count ? st.stages[stage].propellantType : nil
            switch pt ?? .methalox {
            case .kerolox: return "RP-1"
            case .hydrolox: return "LH2"
            case .methalox: return "CH4"
            }
        }
        return parts.map { info in
            var q = info
            let stage: Int = info.id.hasPrefix("upper") ? 1 : 0
            let stageName = "Stage \(stage + 1)"
            switch info.kind {
            case "engine", "rcs":
                q.name = (names[info.id] ?? (info.kind == "rcs" ? "RCS thruster" : "Engine")) + " · " + stageName
            case "skirt":
                q.name = stageName + " engines"
            case "tank":
                q.name = stageName + (info.id.hasSuffix(".lox") ? " LOX tank" : " " + fuel(stage) + " tank")
            case "interstage":
                q.name = names[info.id] ?? "Stage separation"
            default:
                q.name = names[info.id] ?? info.name
            }
            return q
        }
    }


    func enterPad() {
        leaveBuilder()
        outdoor = true
        tv1Mode = true
        configureImpingementSurfaces()
        if engineEntity == nil { placeEngine(at: mountPoint) }
        resetFlight()
        ui.site = "pad"
        ui.outdoor = true
        ui.cameraNames = ["MAIN"] + TV1Cameras.mounts.map { $0.name }
        ui.cameraMode = 0
        frameCamera()
        persistSite()
    }

    private func leavePad() {
        tv1Mode = false
        flight = nil
        if let e = engineEntity {
            let s = RaptorSim(def: e.def)
            sim = s
            applyAltitude()
            e.position = mountPoint
        }
        ui.cameraNames = ["MAIN"] + StandCameras.mounts.map { $0.name }
        ui.cameraMode = 0
        camera.override = nil
        camera.overrideFov = nil
        camera.maxDistance = 120
    }

    /// New TV-1 flight on the pad with the selected profile / scenario (fresh engine, full tanks for the profile).
    func resetFlight() {
        guard tv1Mode, let e = engineEntity else { return }
        let s = RaptorSim(def: e.def)
        sim = s
        let f = TV1Flight(engine: s, surfaces: impingement, pad: TV1Site.padCenter, landingZone: TV1Site.landingZone,
                          profile: ui.tv1Profile, scenario: ui.tv1Scenario)
        if ui.tv1Profile == .tenK { f.landAtPad = ui.tv1LandAtPad }
        f.autopilot = ui.tv1Autopilot
        flight = f
        e.position = f.vehicle.mountWorld
        ui.running = false
        ui.starting = false
    }

    /// LAUNCH button: START AUTOPILOT runs the T-10 countdown; with the autopilot off it is a manual ignition.
    func tv1Launch() {
        guard let f = flight else { return }
        if f.autopilot { f.startCountdown() } else { f.manualStart() }
    }
    func tv1Abort() { flight?.abort() }
    func tv1EngineStart() { flight?.manualStart() }
    func tv1EngineStop() { flight?.manualShutdown() }
    func tv1SetAutopilot(_ on: Bool) {
        guard let f = flight else { return }
        if on { f.resumeAutopilot() } else {
            if f.phase == .countdown { f.abort() }          // turning the autopilot off holds the count
            f.autopilot = false
        }
    }

    func resetCamera() {
        ui.cameraMode = 0
        camera.override = nil
        camera.overrideFov = nil
        frameCamera()
    }

    private func configureImpingementSurfaces() {
        if tsrMode { impingement.surfaces = [.plane(point: DVec3(0, 0, 0), normal: DVec3(0, 1, 0))]; return }
        impingement.surfaces = outdoor ? TestSiteMesh.impingementSurfaces()
                                       : [.plane(point: DVec3(0, 0, 0), normal: DVec3(0, 1, 0))]
    }

    /// Orbit pivot on the stand / in the hangar: the middle of the placed engine (the selectable object).
    private var standPivot: DVec3? { engineEntity.map { $0.position + DVec3(0, -1.5, 0) } }
    /// Default lens shift around the pivot so the engine and its plume down to the deflector are framed.
    private var standScreenOffset: SIMD2<Double> { SIMD2(0, outdoor ? -11.5 : -1.8) }

    func frameCamera() {
        if builderMode { frameBuilderCamera(); return }
        camera.stopFollowing()
        if tsrMode, let f = tsr {
            // zoom out to ~20,000 km to see the whole orbit around the round Earth
            camera.maxDistance = 2.0e7
            camera.planet = (GameEngine.earthCentreWorld, F9Frames.earthRadius)
            camera.yaw = 0.62; camera.pitch = 0.12; camera.distance = 170
            camera.screenOffset = SIMD2(0, 0)
            camera.distanceGoal = nil
            camera.mapBlend = 0
            camera.follow(tsrFocusWorld(f))
            return
        }
        if tv1Mode, let f = flight {
            camera.maxDistance = 3000
            camera.yaw = 0.55; camera.pitch = 0.10; camera.distance = 48
            camera.screenOffset = SIMD2(0, 2)
            camera.follow(f.vehicle.comWorld)           // orbit pivot = vehicle CoM
            return
        }
        camera.maxDistance = 120
        camera.panCenter = DVec3(0, 30, 0)
        if outdoor {
            // real-scale tripod: engine 38 m up, frame the engine and the plume down to the deflector
            camera.target = DVec3(0, 25, 0); camera.yaw = 0.42; camera.pitch = 0.07; camera.distance = 52
        } else {
            camera.target = DVec3(0, 5.0, 0); camera.yaw = 0.5; camera.pitch = 0.05; camera.distance = 15
        }
        if let p = standPivot {
            camera.screenOffset = standScreenOffset
            camera.follow(p)                            // orbit pivot = the engine
        }
    }

    // MARK: placement

    func placeEngine(at p: DVec3) {
        guard engineEntity == nil else { return }
        let def = EngineModel.raptor3.def            // the same Raptor every vehicle flies (EngineLook.swift)
        engineEntity = Entity(id: nextId, def: def, position: p)
        nextId += 1
        let s = RaptorSim(def: def)
        s.fastStart = demoFire
        sim = s
        applyAltitude()
        ui.enginePlaced = true
        ui.showHint = false
        ui.engineSelected = true
    }

    func removeEngine() {
        engineEntity = nil
        sim = nil
        ui.enginePlaced = false
        ui.engineSelected = false
        ui.running = false
        ui.starting = false
    }

    // tray drag (points in the Metal view's coordinate space)
    func dragUpdate(_ p: CGPoint) {
        guard engineEntity == nil else { return }
        let ray = camera.ray(at: p, viewSize: viewSize)
        // plane through the mount point facing the camera horizontally
        let planeY = mountPoint.y - 1.5
        var hit: DVec3
        if abs(ray.direction.y) > 1e-4 {
            let t = (planeY - ray.origin.y) / ray.direction.y
            hit = t > 0 ? ray.origin + ray.direction * t : ray.origin + ray.direction * 12
        } else {
            hit = ray.origin + ray.direction * 12
        }
        hit.y += 1.5
        let d = simd_length(DVec3(hit.x - mountPoint.x, 0, hit.z - mountPoint.z))
        ghostSnaps = d < 4.0
        ghostPos = ghostSnaps ? mountPoint : hit
        if ui.dragSnaps != ghostSnaps { ui.dragSnaps = ghostSnaps }
        if !ui.dragging { ui.dragging = true }
    }

    func dragEnd(_ p: CGPoint, overTray: Bool) {
        if let _ = ghostPos, ghostSnaps, !overTray { placeEngine(at: mountPoint) }
        ghostPos = nil
        ghostSnaps = false
        ui.dragging = false
        ui.dragSnaps = false
    }

    func quickPlace() { placeEngine(at: mountPoint) }

    // MARK: input

    func tap(at p: CGPoint) {
        if builderMode { builderTap(at: p); return }
        if tsrMode, let f = tsr {
            if ringTap(at: p) { return }
            let picked = tsrPick(camera.ray(at: p, viewSize: viewSize), f)
            if picked != nil { UIFeedback.play(.select) } else if ui.tsrSelected != nil { UIFeedback.play(.back) }
            ui.tsrSelected = picked
            return
        }
        // buildings on the McGregor site (outdoor stand scene): tap = focus the camera on it + its actions
        if outdoor && !tv1Mode, let b = pickBuilding(camera.ray(at: p, viewSize: viewSize)) {
            focusBuilding(b)
            return
        }
        if ui.buildingFocus != nil { clearBuildingFocus() }
        guard let e = engineEntity else { ui.engineSelected = false; return }
        let ray = camera.ray(at: p, viewSize: viewSize)
        let r = e.def.pickRadius
        let minB = e.position + DVec3(-r, -e.def.heightM - 0.1, -r)
        let maxB = e.position + DVec3(r, 0.1, r)
        ui.engineSelected = intersectAABB(ray: ray, minB: minB, maxB: maxB) != nil
    }

    func start() { sim?.requestStart() }
    /// Green-copper test: starve the methane side (fuel-pump inlet pressure collapses → oxidiser-rich).
    func starveMethane() { sim?.starveFuel() }
    func refillRunTank() { sim?.refill() }
    func shutdown() { sim?.requestShutdown() }
    func setThrottle(_ t: Double) { sim?.throttleCmd = t }

    func applyAltitude() {
        let (alt, vac) = GameUIModel.altitude(forSlider: ui.altitudeSlider)
        sim?.ambient = Atmosphere.sample(altitude: alt, vacuum: vac)
    }

    var currentAmbient: AtmosphereSample {
        let (alt, vac) = GameUIModel.altitude(forSlider: ui.altitudeSlider)
        return Atmosphere.sample(altitude: alt, vacuum: vac)
    }

    // MARK: frame

    /// Called once per rendered frame. Steps the simulation at a fixed rate, independent of frame rate.
    func frame(now: CFTimeInterval) -> FrameState {
        let adv = clock.advance(now: now)
        if adv.resumed { lastUIPush = 0 }          // refresh the HUD right away after a pause / long stall
        // frame-rate animation (camera easing, builder) keeps its old 0.1 s clamp
        let realDt: Double = min(adv.frameDt, 0.1)
        camAnimDt = realDt
        if builderMode { builderFrame(realDt) }
        for _ in 0..<adv.steps { fixedStep(simDt) }
        renderAlpha = adv.alpha

        fpsAccum += adv.frameDt; fpsFrames += 1
        if now - lastUIPush > 0.1 { pushUI(now: now) }
        return buildFrameState()
    }

    // MARK: renderer failure

    /// The renderer's required core failed to start (Renderer.init threw). Shown by the UI instead of crashing.
    func reportRendererFailure(_ message: String) {
        print("[GameEngine] renderer unavailable: \(message)")
        let ui = self.ui
        if Thread.isMainThread { ui.renderError = message } else { DispatchQueue.main.async { ui.renderError = message } }
    }

    // MARK: frame clock (interruptions + health)

    /// The view was paused (resign active / background) or is about to resume: forget the backlog and the last
    /// timestamp so the next frame starts a fresh clock instead of catching up. Gaps > 0.25 s are also detected by
    /// FixedStepClock itself (debugger breaks, hangs), so calling this is belt-and-braces, never required.
    /// Merge note: the controls-rcs round's game pause should call this when it un-pauses too.
    func resetFrameClock() {
        clock.reset()
        renderAlpha = 0
    }

    /// Dropped-time counters (debug overlay).
    var frameClockStats: FixedStepClock.Stats { clock.stats }

    /// "" while healthy; otherwise e.g. "SIM −0.42 S · CAP 17 · STALL 310 MS · INT 2" (FPS overlay).
    static func clockHealthText(_ st: FixedStepClock.Stats) -> String {
        var parts: [String] = []
        if st.droppedSimSeconds > 0.0005 { parts.append(String(format: "SIM −%.2f S", st.droppedSimSeconds)) }
        if st.capFrames > 0 { parts.append("CAP \(st.capFrames)") }
        let stallMs: Double = st.longestStall * 1000
        if stallMs >= 50 { parts.append(String(format: "STALL %.0f MS", stallMs)) }
        if st.interruptions > 0 { parts.append("INT \(st.interruptions)") }
        return parts.joined(separator: " · ")
    }

    private func gimbalCommand() {
        guard let s = sim else { return }
        let maxA = s.gimbal.maxAngle
        if ui.gimbalMode {
            if simd_length(joystick) > 0.02 {
                s.gimbal.cmdPitch = -joystick.y * maxA
                s.gimbal.cmdYaw = -joystick.x * maxA
            } else if ui.gimbalPattern != .none {
                let c = ui.gimbalPattern.command(time: patternTime, amplitude: maxA * 0.8)
                s.gimbal.cmdPitch = c.0
                s.gimbal.cmdYaw = c.1
            } else {
                s.gimbal.cmdPitch = 0; s.gimbal.cmdYaw = 0
            }
        } else {
            s.gimbal.cmdPitch = 0; s.gimbal.cmdYaw = 0
        }
    }

    private func fixedStep(_ dt: Double) {
        simTime += dt
        patternTime += dt
        if demoFire, !demoStarted, simTime > 0.6, let s = sim {
            demoStarted = true
            s.requestStart()
        }
        if tsrMode, let f = tsr {
            let rep = tsrRepresentativeEngine(f)
            // ground interaction of the shown plume: cast the representative nozzle's axis at the deck
            if let pose = f.segmentPoses()[rep.segment.name] {
                let exitW = tsrWorld(pose.position + simd_act(pose.orientation, rep.segment.toBody(rep.slot.exit) - rep.segment.offset))
                let axis = simd_act(pose.orientation, rep.sim.gimbal.exhaustAxis)
                rep.sim.impingement = impingement.cast(origin: exitW, direction: axis)
                rep.sim.exitHeight = max(exitW.y, 0.5)
            }
            sim = rep.sim
            let maxWarp = tsrMaxWarp(f)
            if tsrWarp > maxWarp { tsrSetWarp(maxWarp) }      // manual: no warp while burning / in the air
            f.advance(dt * tsrWarp)
            for sp in f.takeSplashes() { emitSplash(sp) }
            emitTSRRCS(dt: dt, f)
            emitTSRVents(dt: dt, f)
            return
        }
        if tv1Mode, let f = flight, let e = engineEntity {
            f.manualThrottle = ui.throttle
            f.manualStick = joystick
            f.manualTranslate = ui.tv1Translate
            f.assistAttitude = ui.tv1AssistAttitude
            f.assistHover = ui.tv1AssistHover
            f.step(dt: dt)
            e.position = f.vehicle.mountWorld
            let geo = engineGeometry(e, f.engine)
            farAxis += (geo.axis - farAxis) * (1 - exp(-dt / 0.25))
            farAxis = simd_normalize(farAxis)
            emitParticles(dt: dt, sim: f.engine, geo: geo)
            emitTV1Particles(dt: dt, flight: f, geo: geo)
            return
        }
        gimbalCommand()
        guard let s = sim, let e = engineEntity else { return }
        let geo = engineGeometry(e, s)
        s.exitHeight = max(geo.exit.y, 0.5)
        s.impingement = geo.hit
        s.step(dt: dt)
        // far plume lags the nozzle (gas inertia / transport delay)
        farAxis += (s.gimbal.exhaustAxis - farAxis) * (1 - exp(-dt / 0.25))
        farAxis = simd_normalize(farAxis)
        emitParticles(dt: dt, sim: s, geo: geo)
    }

    struct EngineGeometry {
        var exit: DVec3
        var axis: DVec3
        var impingement: DVec3
        var rotation: simd_quatd
        var hit: ImpingementHit
    }

    private func engineGeometry(_ e: Entity, _ s: RaptorSim) -> EngineGeometry {
        if tv1Mode, let f = flight {
            let hit = s.impingement
            let axis = f.exhaustAxisWorld
            let exit = f.exitWorld
            return EngineGeometry(exit: exit, axis: axis, impingement: hit.hit ? hit.point : exit + axis * 200,
                                  rotation: f.vehicle.orientation * s.gimbal.rotation, hit: hit)
        }
        let q = s.gimbal.rotation
        let pivot = DVec3(0, Double(RaptorMesh.pivotY), 0)
        let exitLocal = DVec3(0, -Double(RaptorMesh.height), 0)
        let exit = e.position + pivot + simd_act(q, exitLocal - pivot)
        let axis = s.gimbal.exhaustAxis
        let hit = impingement.cast(origin: exit, direction: axis)
        let imp: DVec3 = hit.hit ? hit.point : exit + axis * 200
        return EngineGeometry(exit: exit, axis: axis, impingement: imp, rotation: q, hit: hit)
    }

    private func emitParticles(dt: Double, sim s: RaptorSim, geo: EngineGeometry) {
        let fdt = Float(dt)
        let p = s.plume
        let exit = geo.exit.float
        let imp = geo.impingement.float
        let axis = geo.axis.float
        let thr = Float(s.thrust / s.def.thrustSeaLevelN)
        let gf = Float(p.groundFactor)
        let re = Float(s.exitRadiusPhysical)
        let rj = Float(max(p.jetRadius, s.exitRadiusPhysical)) * 1.15
        let rw = Float(max(p.wallJetRadius, 1))
        let air = Float(clampd(s.ambient.pressure / Atmosphere.p0, 0, 1))
        let uVis = Float(p.wallJetSpeed) * 0.16
        let horiz = SIMD2<Float>(axis.x, axis.z)
        let tiltS = simd_length(horiz)
        let phiAxis = atan2f(axis.z, axis.x)

        // Cryogenic venting: cold vapour pours from the head bleed points and the nozzle.
        if s.vent > 0.01 && air > 0.02 {
            let head = (engineEntity?.position ?? .zero).float + Vec3(0, -0.9, 0)
            particles.emit(.vapor, rate: Float(s.vent) * 90 * air, dt: fdt) { r in
                let a = r.unit() * 2 * .pi
                let fromNozzle = r.unit() < 0.45
                let rad: Float = fromNozzle ? re * (0.6 + 0.4 * r.unit()) : 0.35 + 0.2 * r.unit()
                let base = fromNozzle ? exit + Vec3(0, 0.2 + r.unit() * 0.8, 0) : head + Vec3(0, r.signed() * 0.25, 0)
                let pos = base + Vec3(cosf(a) * rad, 0, sinf(a) * rad)
                let vel = Vec3(cosf(a) * (0.3 + r.unit() * 0.5), -0.2 - r.unit() * 0.6, sinf(a) * (0.3 + r.unit() * 0.5))
                return Particle(pos: pos, vel: vel, age: 0, life: 2.5 + r.unit() * 2.5, size0: 0.12, size1: 1.0 + r.unit() * 1.2,
                                kind: .vapor, rot: r.unit() * 6.28, seed: r.unit())
            }
        }

        guard p.active > 0.05 else { return }

        // copper erosion (engine-rich): green sparks / molten copper bits blown out of the nozzle
        if s.engineRich > 0.15 && s.combustion > 0.3 {
            particles.emit(.greenSpark, rate: 110 * Float(s.engineRich), dt: fdt) { r in
                let side = Vec3(r.signed(), r.signed() * 0.3, r.signed()) * 0.4
                let vel = (axis + side * 0.3) * (60 + r.unit() * 120)
                return Particle(pos: exit + side, vel: vel, age: 0, life: 0.6 + r.unit() * 0.8, size0: 0.06, size1: 0.03,
                                kind: .greenSpark, rot: 0, seed: r.unit())
            }
        }

        func radialDir(_ r: inout XorShift) -> (Float, SIMD2<Float>, Float) {
            // oblique impingement throws more flow downstream of the tilt
            var a = r.unit() * 2 * .pi
            if tiltS > 0.02, r.unit() < tiltS * 2.5 { a = phiAxis + r.signed() * 1.2 }
            let d = SIMD2<Float>(cosf(a), sinf(a))
            let asym = 1 + 2.5 * tiltS * cosf(a - phiAxis)
            return (a, d, max(asym, 0.25))
        }

        let onWater = tv1Mode && geo.hit.hit && TV1Site.isWater(geo.hit.point)
        if gf > 0.02 && !onWater {
            // dust / grit stripped off the pad by the stagnation flow
            particles.emit(.dust, rate: 170 * gf * min(thr, 1.2), dt: fdt) { r in
                let (_, d, asym) = radialDir(&r)
                let rr = rj * (0.7 + r.unit() * 1.0)
                let pos = imp + Vec3(d.x * rr, 0.05 + r.unit() * 0.25, d.y * rr)
                let sp = uVis * asym * (0.5 + r.unit() * 0.6)
                return Particle(pos: pos, vel: Vec3(d.x * sp, 0.5 + r.unit() * 2.0, d.y * sp), age: 0, life: 1.0 + r.unit() * 1.4,
                                size0: 0.2, size1: 0.9 + r.unit() * 1.3, kind: .dust, rot: r.unit() * 6.28, seed: r.unit())
            }
            // steam / smoke billows rolling out with the wall jet, deflected upward at the edges
            particles.emit(.cloud, rate: 20 * gf * min(thr, 1.2), dt: fdt) { r in
                let (_, d, asym) = radialDir(&r)
                let rr = rj * 1.2 + r.unit() * rw * 0.35
                let pos = imp + Vec3(d.x * rr, 0.4 + r.unit() * 1.2, d.y * rr)
                let sp = uVis * 0.55 * asym * (0.6 + r.unit() * 0.5)
                return Particle(pos: pos, vel: Vec3(d.x * sp, 1.0 + r.unit() * 3.0, d.y * sp), age: 0, life: 4.5 + r.unit() * 4.0,
                                size0: 1.6, size1: 6.0 + r.unit() * 6.0, kind: .cloud, rot: r.unit() * 6.28, seed: r.unit())
            }
            // sparks: hot grit / concrete spall from the stagnation zone
            particles.emit(.spark, rate: 110 * gf * min(thr, 1.2), dt: fdt) { r in
                let (_, d, asym) = radialDir(&r)
                let rr = rj * r.unit() * 0.9
                let pos = imp + Vec3(d.x * rr, 0.05, d.y * rr)
                let sp = (14 + r.unit() * 30) * asym
                return Particle(pos: pos, vel: Vec3(d.x * sp, 3 + r.unit() * 12, d.y * sp), age: 0, life: 0.5 + r.unit() * 1.0,
                                size0: 0.05, size1: 0.025, kind: .spark, rot: 0, seed: r.unit())
            }
            particles.emit(.debris, rate: 10 * gf * min(thr, 1.2), dt: fdt) { r in
                let (_, d, asym) = radialDir(&r)
                let rr = rj * (0.8 + r.unit())
                let pos = imp + Vec3(d.x * rr, 0.1, d.y * rr)
                let sp = (8 + r.unit() * 18) * asym
                return Particle(pos: pos, vel: Vec3(d.x * sp, 2 + r.unit() * 9, d.y * sp), age: 0, life: 1.5 + r.unit() * 1.5,
                                size0: 0.06 + r.unit() * 0.08, size1: 0.06, kind: .debris, rot: r.unit() * 6.28, seed: r.unit())
            }
            // ignition overpressure: dust ring kicked out across the pad
            if s.shockRingAge < dt * 1.5 {
                particles.burst(count: 150) { r in
                    let a = r.unit() * 2 * .pi
                    let rr = rj * (1 + r.unit())
                    let pos = imp + Vec3(cosf(a) * rr, 0.1 + r.unit() * 0.3, sinf(a) * rr)
                    let sp = 28 + r.unit() * 16
                    return Particle(pos: pos, vel: Vec3(cosf(a) * sp, 0.5 + r.unit() * 2.5, sinf(a) * sp), age: 0, life: 1.6 + r.unit() * 1.2,
                                    size0: 0.4, size1: 3.0 + r.unit() * 2, kind: .dust, rot: r.unit() * 6.28, seed: r.unit())
                }
            }
        }

    }

    /// Flush port of an RCS thruster (segment frame). The sim's thrust point IS the drawn port for the TSR preset
    /// (F9Assembly.addRCS) and for crafts (CraftFlightPlan), so puffs, picking and thrust share one source.
    func tsrRCSPort(_ t: F9Thruster, _ f: F9Flight) -> (position: DVec3, exhaust: DVec3)? {
        (t.spec.position, t.spec.exhaust)
    }

    /// Engine model of a sim definition (stand, TV-1, TSR, crafts all fly EngineModel defs).
    static func engineModel(of def: PartDefinition, rvac: Bool = false) -> EngineModel {
        EngineModel.from(def: def) ?? (rvac ? .raptor3Vac : .raptor3)
    }

    /// TSR cold-gas RCS: white N₂ puffs from each firing flush port (F9Assembly.rcsPort, the same points the sim
    /// pushes at), leaving along the port's canted exhaust direction. Particle kind .coldGas (Particles.metal): in
    /// air the gas is braked by the air (drag ∝ √ρ, encoded in the kind's fraction) and dissipates as a small white
    /// puff left behind; in vacuum it keeps the vehicle's velocity and flashes out as a faint, wide, quick cone.
    /// The sim's continuous duty is shown as pulse-width modulation (0.25 s period, per-port phase) so small
    /// corrections read as distinct puffs.
    private func emitTSRRCS(dt: Double, _ f: F9Flight) {
        let fdt = Float(dt)
        let poses = f.segmentPoses()
        let ramp: Double = dt / 0.05                                   // ~50 ms on / off ramps
        for (idx, t) in f.thrusters.enumerated() {
            let phase: Double = (f.time / 0.25 + Double(idx) * 0.618).truncatingRemainder(dividingBy: 1)
            let firing = t.enabled && t.duty > 0.02 && (t.duty >= 0.9 || phase < t.duty)
            let old: Double = rcsJetLevel[t.id] ?? 0
            let lvl: Double = firing ? min(old + ramp, 1) : max(old - ramp, 0)
            if lvl > 0 { rcsJetLevel[t.id] = lvl } else { rcsJetLevel[t.id] = nil }
            if !firing { continue }
            guard let pose = poses[t.segment.name], let b = f.body(of: t.segment), let port = tsrRCSPort(t, f) else { continue }
            let rho: Double = Atmosphere.sample(altitude: b.altitude).density
            let air = Float(clampd((rho / 1.225).squareRoot(), 0, 1))
            // the jet itself is drawn by the shared plume path (tsrRCSJets); in air a little vapour lingers
            if air < 0.05 { continue }
            let local: DVec3 = t.segment.toBody(port.position) - t.segment.offset
            let pw: Vec3 = tsrWorld(pose.position + simd_act(pose.orientation, local)).float
            let dw: Vec3 = simd_normalize(simd_act(pose.orientation, t.segment.vecToBody(port.exhaust))).float
            let vAir: DVec3 = b.velocity - simd_cross(DVec3(0, 0, F9Frames.earthRate), b.comWorld)
            let vw: Vec3 = F9Frames.padVector(vAir, time: f.time).float
            let start: Vec3 = pw + dw * 0.9
            let kindCode: Float = 7 + 0.45 * air                        // Particles.metal reads the air fraction back
            particles.emit(.coldGas, rate: 60 * air, dt: fdt) { r in
                let jitter: Vec3 = Vec3(r.signed(), r.signed(), r.signed()) * 0.15
                let speed: Float = 12 * (0.7 + 0.6 * r.unit())
                let dir: Vec3 = simd_normalize(dw + jitter)
                let vel: Vec3 = dir * speed + vw
                let life: Float = 0.5 + r.unit() * 0.5
                let size1: Float = 1.6 * (0.7 + 0.6 * r.unit())
                var p = Particle(pos: start, vel: vel, age: 0, life: life, size0: 0.3, size1: size1,
                                 kind: .coldGas, rot: r.unit() * 6.28, seed: r.unit())
                p.kindCode = kindCode
                return p
            }
        }
    }

    /// RCS jets (Ren 02:45): every firing cold-gas nozzle is a tiny engine in the SAME plume path as the engines
    /// (PlumeInstance → Renderer.plumeUniforms → Plume.metal), cold-gas look via prop.w = −level: a short jet from the
    /// port along its thrust axis, a cone that widens fast, white near the exit fading to clear (condensation in air),
    /// a wide faint fan in vacuum. Length follows the duty, level the ~50 ms ramps. Capped so the instanced setBytes
    /// stays < 4 KB (19 jets incl. engines).
    private func tsrRCSJets(_ fl: F9Flight, cam: DVec3, into f: inout FrameState) {
        let room: Int = max(19 - f.plumes.count, 0)
        if room == 0 || rcsJetLevel.isEmpty { return }
        let poses = fl.segmentPoses()
        var jets: [(Double, PlumeInstance)] = []
        for t in fl.thrusters {
            guard let lvl = rcsJetLevel[t.id], lvl > 0.01, let pose = poses[t.segment.name], let b = fl.body(of: t.segment),
                  let port = tsrRCSPort(t, fl) else { continue }
            let local: DVec3 = t.segment.toBody(port.position) - t.segment.offset
            let pw: DVec3 = tsrWorld(pose.position + simd_act(pose.orientation, local))
            let dw: DVec3 = simd_normalize(simd_act(pose.orientation, t.segment.vecToBody(port.exhaust)))
            let atm = Atmosphere.sample(altitude: b.altitude)
            let air: Double = clampd((atm.density / 1.225).squareRoot(), 0, 1)
            let vac: Double = 1 - min(air * 8, 1)
            let duty: Double = clampd(t.duty, 0.1, 1)
            var p = PlumeInstance()
            p.plume.active = lvl
            p.plume.brightness = lvl
            p.plume.length = (0.8 + 2.2 * duty.squareRoot()) * (1 + 0.6 * vac)
            p.plume.vacuumness = vac
            p.plume.ambientPressure = atm.pressure
            p.plume.exitPressure = atm.pressure                         // drawn as ideally expanded (no balloon)
            p.plume.jetRadius = 0.035
            p.plume.shockSpacing = 0.3
            p.plume.diamondStrength = 0
            p.plume.groundFactor = 0
            p.exit = (pw - cam).float
            p.axis = dw.float
            p.axisFar = dw.float
            p.impingement = (pw + dw * 200 - cam).float
            p.exitRadiusPhysical = 0.035
            p.exitRadiusVisual = 0.035
            p.bellLength = 0.08
            p.throatRadius = 0.012
            p.prop = SIMD4<Float>(0, 0, 0, -Float(lvl))
            jets.append((lvl, p))
        }
        jets.sort { $0.0 > $1.0 }
        f.plumes += jets.prefix(room).map { $0.1 }
    }

    /// Player-opened tank vents (F9Segment.loxVent / ch4Vent): a steady jet of cold vapour from a port near the top
    /// of that tank (+X side of the hull), blowing out radially and trailing with the airflow.
    private func emitTSRVents(dt: Double, _ f: F9Flight) {
        let fdt = Float(dt)
        let poses = f.segmentPoses()
        func top(_ t: F9Assembly.Tank?) -> Double {
            guard let t = t else { return 1 }
            let area: Double = Double.pi * t.radius * t.radius
            return t.baseY + t.capacity / t.density / area * F9Assembly.ullage
        }
        let list: [(F9Segment, Bool, Double)] = [(f.segB, f.segB.loxVent, top(f.segB.spec.lox)), (f.segB, f.segB.ch4Vent, top(f.segB.spec.ch4)),
                                                 (f.segU, f.segU.loxVent, top(f.segU.spec.lox)), (f.segU, f.segU.ch4Vent, top(f.segU.spec.ch4))]
        for (seg, on, yTop) in list where on {
            guard let pose = poses[seg.name], let b = f.body(of: seg) else { continue }
            let local = DVec3(seg.spec.radius, yTop - 0.6, 0)
            let pw: Vec3 = tsrWorld(pose.position + simd_act(pose.orientation, seg.toBody(local) - seg.offset)).float
            let dw: Vec3 = simd_normalize(simd_act(pose.orientation, seg.vecToBody(DVec3(1, 0.15, 0)))).float
            let vAir: DVec3 = b.velocity - simd_cross(DVec3(0, 0, F9Frames.earthRate), b.comWorld)
            let vw: Vec3 = F9Frames.padVector(vAir, time: f.time).float
            particles.emit(.vapor, rate: 120, dt: fdt) { r in
                let jitter: Vec3 = Vec3(r.signed(), r.signed(), r.signed()) * 0.18
                let speed: Float = 18 + r.unit() * 14
                let vel: Vec3 = simd_normalize(dw + jitter) * speed + vw
                let life: Float = 1.0 + r.unit() * 1.4
                let size1: Float = 2.0 + 2.0 * r.unit()
                return Particle(pos: pw, vel: vel, age: 0, life: life, size0: 0.25, size1: size1,
                                kind: .vapor, rot: r.unit() * 6.28, seed: r.unit())
            }
        }
    }

    /// A body hitting the sea (F9Flight splash): white droplet spray thrown up and out, plus a low mist ring rolling
    /// outward, both sized by the impact energy (log scale: a fairing half ≈ 1e5 J, a spent booster ≈ 1e8 J).
    private func emitSplash(_ sp: F9Splash) {
        let c = tsrWorld(sp.position).float
        let up = Vec3(0, 1, 0)
        let s = Float(clampd(log10(max(sp.energy, 1) / 1e4) / 4, 0.05, 1.5))
        let nSpray = Int(40 + 260 * s)
        let nMist = Int(24 + 120 * s)
        let r0 = 1 + 6 * s
        particles.burst(count: nSpray) { r in
            let a = r.unit() * 2 * .pi
            let rr = r0 * sqrtf(r.unit())
            let spd = (3 + 18 * s) * (0.4 + r.unit())
            let lift = (6 + 26 * s) * (0.5 + r.unit())
            return Particle(pos: c + Vec3(cosf(a) * rr, 0.2, sinf(a) * rr), vel: Vec3(cosf(a) * spd, 0, sinf(a) * spd) + up * lift,
                            age: 0, life: 1.2 + 1.8 * s + r.unit(), size0: 0.15 + 0.6 * s, size1: 0.4 + 2.5 * s,
                            kind: .spray, rot: r.unit() * 6.28, seed: r.unit())
        }
        particles.burst(count: nMist) { r in
            let a = r.unit() * 2 * .pi
            let rr = r0 * (0.8 + 0.4 * r.unit())
            let spd = (4 + 14 * s) * (0.7 + 0.6 * r.unit())
            return Particle(pos: c + Vec3(cosf(a) * rr, 0.3 + r.unit() * (1 + 3 * s), sinf(a) * rr),
                            vel: Vec3(cosf(a) * spd, 0.5 + r.unit() * 2, sinf(a) * spd), age: 0, life: 3 + 4 * s + 2 * r.unit(),
                            size0: 1 + 2 * s, size1: 4 + 14 * s, kind: .vapor, rot: r.unit() * 6.28, seed: r.unit())
        }
    }

    /// TV-1 effects: steam where the plume flashes the trench water, deluge spray, tank vents (relief and
    /// post-landing depressurisation), RCS puffs.
    private func emitTV1Particles(dt: Double, flight f: TV1Flight, geo: EngineGeometry) {
        let fdt = Float(dt)
        let v = f.vehicle
        let s = f.engine
        let thr = Float(s.thrust / s.def.thrustSeaLevelN)
        let wind = v.wind.velocity(altitude: 5, time: v.time).float
        let qv = v.orientation
        func world(_ p: Vec3) -> Vec3 { v.toWorld(p.double).float }
        func dirW(_ d: Vec3) -> Vec3 { simd_act(qv, d.double).float }
        // steam: plume hitting the trench water flashes it to big white billows, rate ∝ interaction strength
        if s.plume.active > 0.05 && geo.hit.hit && TV1Site.isWater(geo.hit.point) {
            let strength = Float(geo.hit.strength) * min(thr, 1.2)
            let hp = geo.hit.point.float
            particles.emit(.cloud, rate: 150 * strength, dt: fdt) { r in
                let pos = hp + Vec3(r.signed() * 2.5 + 1.5, 0.3 + r.unit() * 1.2, r.signed() * 1.6)
                let vel = Vec3(8 + r.unit() * 18, 5 + r.unit() * 10, r.signed() * 3) + wind
                return Particle(pos: pos, vel: vel, age: 0, life: 6 + r.unit() * 6, size0: 2.5, size1: 10 + r.unit() * 10,
                                kind: .cloud, rot: r.unit() * 6.28, seed: r.unit())
            }
        }
        // deluge: water pouring from the trench headers while the engine runs near the pad
        let nearPad = simd_length(v.position - TV1Site.padCenter) < 30 && v.position.y < 40
        if nearPad && (s.phase.isStarting || s.phase.isRunning) {
            let tc = TV1Site.trenchCenter.float, th = TV1Site.trenchHalf.float
            particles.emit(.vapor, rate: 70, dt: fdt) { r in
                let side: Float = r.unit() < 0.5 ? -1 : 1
                let pos = Vec3(tc.x - th.x + r.unit() * 12, 0.4, tc.z + side * (th.z + 0.3))
                return Particle(pos: pos, vel: Vec3(r.signed() * 0.5, -1.5 - r.unit() * 2, -side * (1.5 + r.unit() * 2)), age: 0,
                                life: 1.2 + r.unit(), size0: 0.3, size1: 1.4, kind: .vapor, rot: r.unit() * 6.28, seed: r.unit())
            }
        }
        // tank vents: relief-valve bursts and the post-landing depressurisation blast
        let vent = Float(min(v.tanks.ventRate / 6, 1))
        let boil = f.missionTime < 0 ? Float(0.12) : 0
        if vent + boil > 0.01 {
            for (pos, dir) in TV1Mesh.vents {
                let pw = world(pos), dw = dirW(dir)
                particles.emit(.vapor, rate: (vent * 140 + boil * 30) / Float(TV1Mesh.vents.count), dt: fdt) { r in
                    let sp: Float = 6 + 18 * vent + r.unit() * 6
                    let jitter = Vec3(r.signed(), r.signed(), r.signed()) * 0.25
                    return Particle(pos: pw, vel: (dw + jitter) * sp + wind * 0.5, age: 0, life: 1.6 + r.unit() * 2.2,
                                    size0: 0.2, size1: 1.8 + 2.5 * vent, kind: .vapor, rot: r.unit() * 6.28, seed: r.unit())
                }
            }
        }
        // RCS: short white N2 puffs from the firing pods
        for (i, fire) in v.rcs.podFiring.enumerated() where simd_length(fire) > 1 {
            let pw = world(TV1Mesh.rcsPods[i]), dw = dirW(simd_normalize(fire).float)
            particles.emit(.vapor, rate: 90, dt: fdt) { r in
                let jitter = Vec3(r.signed(), r.signed(), r.signed()) * 0.2
                return Particle(pos: pw + dw * 0.3, vel: (dw + jitter) * (25 + r.unit() * 15) + v.velocity.float, age: 0,
                                life: 0.35 + r.unit() * 0.3, size0: 0.1, size1: 1.1, kind: .vapor, rot: r.unit() * 6.28, seed: r.unit())
            }
        }
    }

    /// Flow-field / collision parameters for the GPU particle kernel (world space).
    private func particleSimUniforms(geo: EngineGeometry, sim s: RaptorSim) -> ParticleSimUniforms {
        let p = s.plume
        var u = ParticleSimUniforms()
        let rj = Float(max(p.jetRadius, s.exitRadiusPhysical)) * 1.15
        let axis = geo.axis.float
        let horiz = SIMD2<Float>(axis.x, axis.z)
        let hl = simd_length(horiz)
        let hn: SIMD2<Float> = hl > 1e-4 ? horiz / hl : SIMD2<Float>(1, 0)
        u.imp = Vec4(geo.impingement.float, 0)
        u.jet = Vec4(rj, Float(max(p.wallJetRadius, 1)), Float(p.wallJetSpeed) * 0.16, Float(simTime.truncatingRemainder(dividingBy: 1000)))
        u.tilt = Vec4(hn.x, hn.y, hl, Float(p.groundFactor))
        u.counts = Vec4(0, 0, Float(s.engineRich), Float(p.active))
        u.axis = Vec4(axis, outdoor ? 1 : 0)
        u.exitPos = Vec4(geo.exit.float, 0)
        if let f = flight, tv1Mode {
            u.wind = Vec4(f.vehicle.wind.velocity(altitude: 6, time: f.vehicle.time).float, 0)
        } else {
            u.wind = Vec4(1.2, 0, 0.4, 0)
        }
        return u
    }

    private(set) var lastInteraction: CFTimeInterval = 0
    /// A TV-1 flight is in progress (keeps the frame rate at 60 even while the engine is off in a coast).
    var flightActive: Bool {
        guard tv1Mode, let f = flight else { return false }
        return f.missionTime >= 0 && f.phase != .done && f.phase != .aborted
    }
    /// Touch / gesture activity (keeps the frame rate at 60 while the user is moving the camera).
    func noteInteraction() { lastInteraction = CACurrentMediaTime() }

    private func buildFrameState() -> FrameState {
        var f = FrameState()
        f.lastInteraction = lastInteraction
        f.particleSim.axis = Vec4(0, -1, 0, outdoor ? 1 : 0)
        f.time = simTime
        f.oceanTime = (tsrMode ? tsr?.waveClock : nil) ?? simTime
        f.outdoor = outdoor
        // camera shake: thrust-scaled, boosted by ground reflection, falls off with distance
        updateCameraRig()
        if let s = sim {
            let thr = s.thrust / s.def.thrustSeaLevelN
            let air = clampd(s.ambient.pressure / Atmosphere.p0, 0, 1)
            let dist = simd_length(camera.eye - (engineEntity?.position ?? mountPoint))
            let ring = s.shockRingAge < 1.0 ? (1 - s.shockRingAge) * 2.5 : 0
            let base: Double = 0.010 * thr * (0.25 + 0.75 * air) * (1 + 0.8 * s.plume.groundFactor)
            let jolt: Double = 0.02 * s.flash + 0.01 * ring * s.plume.groundFactor
            let amp: Double = (base + jolt) * (12 / max(dist, 6))
            shakePhase = simTime
            let t = shakePhase
            let sx: Double = sin(t * 71.3) + 0.5 * sin(t * 113.7)
            let sy: Double = sin(t * 89.1) + 0.5 * sin(t * 131.9)
            let sz: Double = sin(t * 97.7)
            camera.shake = camera.override != nil ? .zero : DVec3(sx, sy, sz) * amp
        } else {
            camera.shake = .zero
        }
        let cam = camera.eye
        f.cameraWorld = cam
        f.view = camera.viewMatrixRelative()
        let (alt, vac) = GameUIModel.altitude(forSlider: ui.altitudeSlider)
        f.altitude = alt
        f.vacuum = vac
        f.engineDef = engineEntity?.def ?? EngineModel.raptor3.def
        // the Mega Bay stands on the McGregor site in every outdoor scene (cut away while building inside it)
        f.bay = BayState(origin: MegaBayMesh.center, height: Float(builder.bayHeight), cutaway: builderMode)
        if builderMode {
            f.craftDraws = builder.draws(cam: cam)
            f.welds = builder.welds
            let bh: Double = builder.bayHeight
            f.shadowCenter = (MegaBayMesh.center + DVec3(0, bh * 0.45, 0)).float
            f.shadowExtent = Float(min(max(bh * 0.62, 40), 120))
            f.vehicleKey = SIMD4<Float>(Float(builder.revision % 100_000), Float((builder.lift * 50).rounded()), Float((bh * 10).rounded()),
                                        builder.isDragging || !builder.welds.isEmpty ? Float(simTime * 60) : 0)
            // the Raptor on the test stand next door stays drawn (same engine meshes + liner as everywhere; cold, no plume)
            if let e = engineEntity, !tv1Mode {
                let base = float4x4(translation: (e.position - cam).float)
                f.engineFixedModel = base
                f.engineGimbalModel = base
                f.wallTemp = Float(sim?.wallTemp ?? 293)
            }
            updateBuilderHandles(cam: cam, view: f.view)
            return f
        }

        let pivot = Vec3(0, RaptorMesh.pivotY, 0)
        // body rotation of whatever the engine is mounted on (identity on the stand)
        var qBody = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        if tv1Mode, let fl = flight {
            let v = fl.vehicle
            let qd = v.orientation
            qBody = simd_quatf(ix: Float(qd.imag.x), iy: Float(qd.imag.y), iz: Float(qd.imag.z), r: Float(qd.real))
            f.vehicleModel = float4x4(translation: (v.position - cam).float) * float4x4(qBody)
            f.vehicleFrost = Float(v.frost)
            f.vehicleDent = Float(v.dent)
            f.shadowCenter = v.comWorld.float
            let p = v.position
            f.vehicleKey = SIMD4<Float>(Float((p.x * 50).rounded()), Float((p.y * 50).rounded()), Float((p.z * 50).rounded()),
                                        Float((qd.imag.x * 2000).rounded() + (qd.imag.z * 2000).rounded() * 0.001))
        }
        if tsrMode, let fl = tsr {
            f.f9Draws = tsrPlan == nil ? tsrComponentDraws(fl, cam: cam) : []
            tsrSelection(fl, cam: cam, view: f.view, into: &f)
            let ec = GameEngine.earthCentreWorld
            f.earthCentre = ec
            let camAlt = simd_length(cam - ec) - F9Frames.earthRadius
            f.cameraAltitude = camAlt
            // the flat Texas site (30 km ground plane, pads, stand) fades out onto the sphere between 6 and 22 km
            f.siteFade = Float(1 - smoothstepd(6_000, 22_000, camAlt))
            let lines = tsrOrbitLines(fl, cam: cam)
            f.orbitLine = lines.points
            f.orbitLineRanges = lines.ranges
            tsrUpdateMarkers(fl, cam: cam, view: f.view)
            f.steeringRings = tsrSteeringRings(fl, cam: cam, view: f.view)
            f.ringCentre = ringCentre
            let ab = tsrFocusBody(fl)
            f.altitude = ab.altitude
            f.vacuum = ab.altitude > 120_000
            let com = tsrFocusWorld(fl)
            f.shadowCenter = com.float
            f.shadowCenterWorld = com
            f.shadowExtent = 70
            f.vehicleKey = SIMD4<Float>(Float((com.x * 20).rounded()), Float((com.y * 20).rounded()), Float((com.z * 20).rounded()),
                                        Float((fl.time * 10).rounded()))
            let rep = tsrRepresentativeEngine(fl)
            let s = rep.sim
            if let pose = fl.segmentPoses()[rep.segment.name] {
                let exitW = tsrWorld(pose.position + simd_act(pose.orientation, rep.segment.toBody(rep.slot.exit) - rep.segment.offset))
                let axis = simd_act(pose.orientation, s.gimbal.exhaustAxis)
                let hit = s.impingement
                let imp = hit.hit ? hit.point : exitW + axis * 200
                f.plume = s.plume
                f.plumeExit = (exitW - cam).float
                f.plumeAxis = axis.float
                f.plumeAxisFar = axis.float
                f.impingement = (imp - cam).float
                f.padCenterWorld = SIMD2<Float>(Float(imp.x), Float(imp.z))
                f.exitRadius = Float(s.exitRadiusPhysical)
                f.wallTemp = Float(s.wallTemp)
                f.padTemp = Float(s.padTemp)
                f.scorch = Float(s.scorch)
                f.shockRingAge = Float(s.shockRingAge)
                f.thrustFraction = Float(s.thrust / s.def.thrustSeaLevelN)
                f.vent = Float(s.vent)
            }
            tsrPlumes(fl, cam: cam, into: &f)
            tsrRCSJets(fl, cam: cam, into: &f)
            tsrPlasmas(fl, cam: cam, into: &f)
            if let plan = tsrPlan {
                f.craftDraws = tsrCraftDraws(fl, plan, cam: cam)
                f.craftDrawHeat = f.craftDraws.indices.map { i in
                    i < tsrCraftSegs.count ? (plasmaSegHeat[tsrCraftSegs[i]] ?? -1) : -1
                }
            }
            return f
        }
        if let e = engineEntity, let s = sim {
            let q = s.gimbal.rotation
            let qf = simd_quatf(ix: Float(q.imag.x), iy: Float(q.imag.y), iz: Float(q.imag.z), r: Float(q.real))
            let base = float4x4(translation: (e.position - cam).float) * float4x4(qBody)
            f.engineFixedModel = base
            f.engineGimbalModel = base * float4x4(translation: pivot) * float4x4(qf) * float4x4(translation: -pivot)
            f.engineHighlight = ui.engineSelected ? 1 : 0
            let geo = engineGeometry(e, s)
            f.plume = s.plume
            f.plumeExit = (geo.exit - cam).float
            f.plumeAxis = geo.axis.float
            f.plumeAxisFar = farAxis.float
            f.impingement = (geo.impingement - cam).float
            f.padCenterWorld = SIMD2<Float>(Float(geo.impingement.x), Float(geo.impingement.z))
            f.exitRadius = Float(s.exitRadiusPhysical)
            f.wallTemp = Float(s.wallTemp)
            f.padTemp = Float(s.padTemp)
            f.scorch = Float(s.scorch)
            f.shockRingAge = Float(s.shockRingAge)
            f.thrustFraction = Float(s.thrust / s.def.thrustSeaLevelN)
            f.vent = Float(s.vent)
            f.copper = Float(s.engineRich)
            for i in 0..<2 {
                let standEnd: DVec3 = e.position + simd_act(qBody, RaptorMesh.actuatorStandEnds[i]).double
                let engLocal: Vec3 = simd_act(qBody, pivot + simd_act(qf, RaptorMesh.actuatorEngineEnds[i] - pivot))
                let engEnd: DVec3 = e.position + engLocal.double
                let pair: (Vec3, Vec3) = ((standEnd - cam).float, (engEnd - cam).float)
                if i == 0 { f.actuator0 = pair } else { f.actuator1 = pair }
            }
            f.particleSim = particleSimUniforms(geo: geo, sim: s)
            f.wind = Vec3(f.particleSim.wind.x, f.particleSim.wind.y, f.particleSim.wind.z)
        } else if let g = ghostPos {
            let base = float4x4(translation: (g - cam).float)
            f.engineFixedModel = base
            f.engineGimbalModel = base
            f.engineGhost = true
            f.engineHighlight = ghostSnaps ? 1 : 0.5
        }
        return f
    }

    /// MAIN follows the vehicle (free orbit/zoom around it); other modes ride a named mount with thrust shake.
    private func updateCameraRig() {
        let mode = ui.cameraMode
        let vib: Double = {
            guard let s = sim else { return 0 }
            return s.thrust / s.def.thrustSeaLevelN + s.flash
        }()
        if builderMode {
            camera.override = nil
            camera.overrideFov = nil
            return
        }
        if tsrMode, let fl = tsr {
            camera.override = nil
            camera.overrideFov = nil
            if ui.menuStage != nil { menuBackdropCamera(camAnimDt) }
            camera.animate(dt: camAnimDt)
            let vehicle = tsrFocusWorld(fl)
            // orbit frame follows the local vertical under the vehicle, so pitch / yaw stay level with the horizon
            let ec = GameEngine.earthCentreWorld
            camera.planet = (ec, F9Frames.earthRadius)
            let rel = vehicle - ec
            let rl = simd_length(rel)
            if rl > 1 { camera.frame = GameEngine.upFrame(rel / rl) }
            // seamless map: zooming out past ~100 km slides the pivot to the Earth's centre by ~2,000 km
            let w: Double = smoothstepd(1.0e5, 2.0e6, camera.distance)
            camera.mapBlend = w
            camera.mapRadius = F9Frames.earthRadius
            let inMap = w > 0.5
            camera.pitchMin = inMap ? -2.7 : -0.35
            camera.pitchMax = inMap ? 0.3 : 1.45
            if camera.pitch < camera.pitchMin || camera.pitch > camera.pitchMax {
                let c: Double = clampd(camera.pitch, camera.pitchMin, camera.pitchMax)
                camera.pitch += (c - camera.pitch) * 0.15
            }
            let target: DVec3 = vehicle + (ec - vehicle) * w
            camera.follow(target)
            if abs(ui.tsrMapBlend - w) > 0.02 || (w == 0) != (ui.tsrMapBlend == 0) { ui.tsrMapBlend = w }
            camera.near = 0.5
            return
        }
        if tv1Mode, let fl = flight {
            let v = fl.vehicle
            if mode > 0 && mode <= TV1Cameras.mounts.count {
                let m = TV1Cameras.mounts[mode - 1]
                camera.override = CameraRigMath.pose(m, origin: v.position, orientation: v.orientation, vibration: vib, time: simTime)
                camera.overrideFov = m.fovY
            } else {
                camera.override = nil
                camera.overrideFov = nil
                // MAIN follows the vehicle rigidly (pad, liftoff, ascent, apogee, landing): the orbit target is the
                // vehicle's CoM + the player's pan offset, so orbit / pinch-zoom / pan stay free while it tracks.
                // (Build 180 lerped the target and the stand-centred pan clamp of ±60 m around the origin then
                // yanked it back toward the test stand on any pinch/pan: the pad is at x = −400.)
                camera.follow(v.comWorld)
                // keep the whole vehicle in frame when it is far up / fast (zoom eases out, never in)
                let speed = simd_length(v.velocity)
                let want = 48 + min(speed * 0.08, 40)
                if fl.missionTime >= 0 && camera.distance < want { camera.distance += (want - camera.distance) * 0.02 }
            }
            return
        }
        // a tapped building: glide the orbit pivot to it (BuildingFocus card offers its actions)
        if let goal = buildingFocusGoal {
            camera.override = nil
            camera.overrideFov = nil
            let k: Double = 1 - exp(-camAnimDt * 3)
            buildingFocusPoint += (goal - buildingFocusPoint) * k
            camera.animate(dt: camAnimDt)
            camera.follow(buildingFocusPoint)
            return
        }
        // stand / hangar: swipes orbit around the placed engine; without one, the free site camera
        if let p = standPivot {
            if camera.followAnchor == nil { camera.screenOffset = standScreenOffset }
            camera.follow(p)
        } else {
            camera.stopFollowing()
        }
        if mode > 0 && mode <= StandCameras.mounts.count, engineEntity != nil {
            let m = StandCameras.mounts[mode - 1]
            camera.override = CameraRigMath.pose(m, origin: mountPoint, orientation: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1),
                                                 vibration: vib, time: simTime)
            camera.overrideFov = m.fovY
        } else {
            camera.override = nil
            camera.overrideFov = nil
        }
    }

    private func pushUI(now: CFTimeInterval) {
        lastUIPush = now
        if fpsAccum > 0.5 {
            let fps = Double(fpsFrames) / fpsAccum
            fpsAccum = 0; fpsFrames = 0
            if abs(ui.fps - fps) > 0.5 { ui.fps = fps }
        }
        let cs = clock.stats
        if cs != lastClockStats {
            lastClockStats = cs
            let text = GameEngine.clockHealthText(cs)
            if ui.simHealth != text { ui.simHealth = text }
        }
        if tsrMode, let f = tsr { pushTSR(f) }
        if builderMode { pushBuilderUI(force: false) }
        guard let s = sim else { return }
        if tv1Mode, let fl = flight { pushTV1(fl) }
        var t = Telemetry()
        t.phase = s.phase.rawValue
        t.chamberPressureBar = s.chamberPressureBar
        t.thrustKN = s.thrust / 1000
        t.oxRPM = s.oxRPM
        t.fuelRPM = s.fuelRPM
        t.massFlow = s.massFlow
        t.oxFlow = s.oxFlow
        t.fuelFlow = s.fuelFlow
        t.isp = s.isp
        t.exitPressureBar = s.exitPressure / 1e5
        t.ambientPressurePa = s.ambient.pressure
        t.expansionState = s.combustion > 0.1 ? s.plume.expansionState : "—"
        t.nozzleTempK = s.wallTemp
        t.padTempK = s.padTemp
        t.gimbalPitchDeg = s.gimbal.pitch * 180 / .pi
        t.gimbalYawDeg = s.gimbal.yaw * 180 / .pi
        t.sideForceKN = s.sideForce / 1000
        t.throttleActual = s.throttleActualValue
        t.shockSpacing = s.plume.shockSpacing
        // webcast clock + timeline
        if tv1Mode, let fl = flight, let c = fl.countdownClock, fl.phase != .aborted {
            // autopilot countdown: T- to the clamp release, then T+ on the same clock
            t.clockText = c < 0 ? "T- " + GameEngine.clock((-c).rounded(.up)) : "T+ " + GameEngine.clock(c)
        } else if tv1Mode, let fl = flight, fl.missionTime >= 0 {
            t.clockText = "T+ " + GameEngine.clock(fl.missionTime)
        } else if tv1Mode, let fl = flight, fl.phase == .idle {
            t.clockText = "T- " + GameEngine.clock(TV1Flight.countdownLength)
        } else if let cd = s.countdownToIgnition {
            t.clockText = "T- " + GameEngine.clock(cd)
        } else if s.timeSinceIgnition >= 0 {
            if s.phase != .safed { lastClock = "T+ " + GameEngine.clock(s.timeSinceIgnition) }
            t.clockText = lastClock
        } else {
            t.clockText = "T- " + GameEngine.clock(s.chillDuration + 1.5)
        }
        switch s.phase {
        case .safed: t.timelineProgress = s.timeSinceIgnition >= 0 ? 4 : 0
        case .chilldown: t.timelineProgress = min(s.phaseTime / s.chillDuration, 1)
        case .spinStart: t.timelineProgress = 1 + min(s.phaseTime / 0.9, 1) * 0.6
        case .preburnerIgnition: t.timelineProgress = 1.6 + min(s.phaseTime / 0.6, 1) * 0.4
        case .mainIgnition: t.timelineProgress = 2 + min(s.phaseTime / 0.25, 1) * 0.15
        case .ramp: t.timelineProgress = 2.15 + min(s.phaseTime / 1.45, 1) * 0.85
        case .mainstage: t.timelineProgress = 3 + min(s.phaseTime / 60, 0.9)
        case .shutdown, .purge, .failure: t.timelineProgress = 4
        }
        t.engineState = s.phase.isRunning ? 2 : ((s.phase == .safed) ? 0 : 1)
        t.engineRich = s.engineRich
        t.ch4Pct = s.ch4Level * 100
        t.mixtureRatio = s.mixtureRatio
        if s.phase == .failure { t.warning = "ENGINE FAILURE · CHAMBER BREACH" }
        else if s.engineRich > 0.5 { t.warning = "ENGINE-RICH · COPPER EROSION · SHUT DOWN" }
        else if s.engineRich > 0.15 { t.warning = "MIXTURE RATIO HIGH · GREEN PLUME" }
        else if s.phase.isRunning && s.fuelStarve > 0.2 { t.warning = "CH4 INLET PRESSURE LOW" }
        else { t.warning = "" }
        t.vacuum = s.ambient.pressure <= 0
        if t != ui.telemetry { ui.telemetry = t }
        let running = s.phase.isRunning
        let starting = s.phase.isStarting || s.phase == .shutdown
        if ui.running != running { ui.running = running }
        if ui.starting != starting { ui.starting = starting }
    }

    private var lastLoxBar = 0.0, lastCh4Bar = 0.0

    private func tankReadout(_ k: CryoTank, history: [Float], last: inout Double) -> TankReadout {
        var r = TankReadout()
        r.name = k.name
        r.bar = k.pressure / 1e5
        r.psi = k.pressure / 6894.757
        r.liquidK = k.liquidTemp
        r.ullageK = k.ullageTemp
        r.wallK = k.wallTemp
        r.fillPct = k.fillFraction * 100
        r.massKg = k.liquidMass
        let d = r.bar - last
        r.trend = d > 0.004 ? 1 : (d < -0.004 ? -1 : 0)
        last = r.bar
        r.history = history
        r.venting = k.ventRate > 0.05
        return r
    }

    private func pushTV1(_ fl: TV1Flight) {
        let v = fl.vehicle
        let e = fl.engine
        var t = TV1Telemetry()
        t.phase = fl.phase.rawValue
        t.altitude = max(fl.altitudeAGL, 0)
        t.vSpeed = v.velocity.y
        t.hSpeed = simd_length(DVec3(v.velocity.x, 0, v.velocity.z))
        t.maxAltitude = fl.maxAltitude
        t.targetApogee = fl.targetApogee
        let tgt = fl.landAtPad ? fl.padCenter : fl.landingZone
        let d = DVec3(tgt.x - v.position.x, 0, tgt.z - v.position.z)
        t.lzDistance = simd_length(d)
        var b = atan2(d.x, -d.z) * 180 / .pi
        if b < 0 { b += 360 }
        t.lzBearing = b
        t.accuracy = fl.landingAccuracy
        t.touchdownSpeed = v.touchdownSpeed
        t.marginKg = fl.propellantMarginKg
        t.tw = fl.thrustToWeight
        t.massT = v.mass / 1000
        t.lox = tankReadout(v.tanks.lox, history: v.tanks.loxHistory, last: &lastLoxBar)
        t.ch4 = tankReadout(v.tanks.ch4, history: v.tanks.ch4History, last: &lastCh4Bar)
        t.burnTime = v.tanks.burnTime(massFlow: e.massFlow, mixtureRatio: e.def.mixtureRatio)
        t.n2Pct = v.rcs.n2Mass / v.rcs.n2Capacity * 100
        var avail = DVec3.zero
        for a in v.actuators { avail += a.authority(v, e) }
        let dist = max(simd_length(DVec3(v.aeroTorqueBody.x, 0, v.aeroTorqueBody.z)), 1)
        t.authority = simd_length(DVec3(avail.x, 0, avail.z)) / dist
        let ach = simd_length(v.achievedTorque)
        t.gimbalShare = ach > 1 ? max(0, 1 - simd_length(v.rcs.lastTorqueBody) / ach) : 0
        t.warnings = fl.warnings
        if let td = v.touchdownSpeed, td > 2.5, !t.warnings.contains(where: { $0.hasPrefix("HARD") }) {
            t.warnings.append(String(format: "HARD TOUCHDOWN · %.1f M/S", td))
        }
        t.timelineProgress = fl.timelineProgress
        t.autopilot = fl.autopilot
        t.missionTime = fl.missionTime
        t.countdown = fl.countdownClock
        t.mach = v.mach
        t.dynPressureKPa = v.dynamicPressure / 1000
        if t != ui.tv1 { ui.tv1 = t }
        if ui.tv1Autopilot != fl.autopilot { ui.tv1Autopilot = fl.autopilot }
    }

    /// Audio parameters, called every frame.
    func updateAudio() {
        guard let s = sim else {
            audio.update(SynthParams())
            return
        }
        var p = SynthParams()
        p.vent = Float(s.vent)
        p.rpm = Float(s.rpmFrac)
        p.combustion = Float(s.combustion)
        p.pc = Float(s.chamberPressureBar / s.def.chamberPressureBar)
        p.air = Float(clampd(s.ambient.pressure / Atmosphere.p0, 0, 1))
        p.ground = Float(s.plume.groundFactor)
        p.ignitionEvents = s.ignitionEvents
        p.popEvents = s.popEvents
        if let fl = flight, tv1Mode {
            let rcs = fl.vehicle.rcs.podFiring.contains { simd_length($0) > 1 } ? Float(0.5) : 0
            p.vent = max(p.vent, max(rcs, Float(min(fl.vehicle.tanks.ventRate / 5, 1))))
        }
        let dist = Float(simd_length(camera.eye - (engineEntity?.position ?? mountPoint)))
        p.distanceGain = min(1.0, 14 / max(dist, 4))
        audio.update(p)
    }
}
