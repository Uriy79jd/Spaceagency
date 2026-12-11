// GameEngine.swift — Entity and the GameEngine class: stored state, init, menu routing, scene switch, the frame
// entry point (frame(now:) → FixedStepClock at 120 Hz → fixedStep) and renderer-failure / clock-health hooks.
// Mode and subsystem code lives in extensions next to this file: GameEngine+TSR, +Reentry, +TSRVehicles, +Stand,
// +Input, +Particles, +FrameState, +Camera, +UIPush, +Builder, +Manual. Render-facing value types: FrameState.swift.
// Depends on: Physics/ sims (RaptorSim, TV1Flight, FlightSim), Builder, GameUIModel (UI/), SynthAudio (Audio/).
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

/// Game/editor core: owns the world, fixed-timestep simulation, camera, input and selection.
final class GameEngine {
    let ui: GameUIModel
    let camera = OrbitCamera()
    let particles = ParticleSystem()
    let audio = SynthAudio()
    let impingement = ImpingementSystem()

    var engineEntity: Entity?
    var sim: RaptorSim?
    var nextId = 1
    var outdoor = true
    /// TV-1 launch-pad site: the engine rides the vehicle, the flight sim drives everything.
    var tv1Mode = false
    var flight: TV1Flight?
    /// TSR launch pad site: the orbital launch vehicle (FlightSim, StackMesh components on the TSR pad).
    var tsrMode = false
    var tsr: FlightSim?
    var tsrWarp: Double = 1
    // TSR pad terminal count + deluge (GameEngine+PadSequence)
    var padCount: Double? = nil                  // seconds to liftoff while the terminal count runs
    var padState = PadState()
    var padEvents: [String] = []
    var padSequenceSim: ObjectIdentifier? = nil
    var padDelugeOffTimer = 0.0
    /// Body the camera follows / the player controls (FlightBody name); nil = the autopilot's active vehicle.
    var tsrFocus: String? = nil
    /// Builder craft flying instead of the preset TSR (nil = the TSR and its own model).
    var tsrPlan: CraftFlightPlan? = nil
    var craftGlow: [Int: SIMD2<Float>] = [:]
    /// Reentry plasma trails per body name (pad-frame history), and the segment name of each stackDraws / craftDraws entry.
    var plasmaTrails: [String: PlasmaTrailHistory] = [:]
    var plasmaTrailTime: Double = -1
    var tsrComponentSegs: [String] = []
    var tsrCraftSegs: [String] = []
    /// RCS jet level per thruster id (0…1): the PWM on/off with ~50 ms ramps (emitTSRRCS), drawn by tsrRCSJets.
    var rcsJetLevel: [String: Double] = [:]
    /// Seconds since each firing RCS port's pulse began (emitTSRRCS): the pop at the start of every pulse.
    var rcsPulseAge: [String: Double] = [:]
    var plasmaSegHeat: [String: Int] = [:]
    // cryogenic tank frost (GameEngine+Frost): wall frost history per tank of the current flight, the sim's last tank
    // export, and the TV-1 lagging frost lines
    let tankFrost = TankFrostField()
    var tankFrostOwner: ObjectIdentifier? = nil
    var tankFrostTime: Double = 0
    var tankFrostStates: [TankLiquidState] = []
    var tv1FrostClock: Double = 0
    var tv1FrostLines: SIMD2<Double>? = nil
    var lastInteraction: CFTimeInterval = 0
    var lastLoxBar = 0.0, lastCh4Bar = 0.0
    // MANUAL FLIGHT (GameEngine+Manual.swift): ring eye toggle, fine detents, ring drag, this frame's ring geometry
    var ringsToggle = false
    var ringFine = false
    var ringDragging: SteeringRing? = nil
    var ringLastDetent = Int.min
    var ringLastLock: ManualLock = .none
    /// Ring drag (Camren 2026-12-11 "very touchy, drags one way then the other"): a screen-space slider frozen at
    /// touch-down (GameEngine+Manual.ringPanBegan): the ring frame, the screen direction the value grows along, the
    /// finger's start point and the value there. The drag never re-projects the moving 3-D ring, so it cannot flip.
    var ringDragValue = 0.0
    var ringDragBase = 0.0
    var ringDragStart = CGPoint.zero
    var ringDragAxis = SIMD2<Double>(0, -1)
    var ringDragFrame: RingFrame? = nil
    var ringFrame: RingFrame? = nil
    var ringCentre = Vec4.zero
    // BUILDER (Mega Bay)
    let builder = Builder()
    var builderMode = false
    /// Deployable parts of a builder craft in flight (GameEngine+PartDeploy): deploy fraction and solar-wing angle
    /// per part id, eased frame to frame.
    var partDeploy: [Int: Float] = [:]
    var partTrack: [Int: Float] = [:]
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
        ("tsrpad", LaunchPadSite.center + DVec3(-32, 0, -32), LaunchPadSite.center + DVec3(32, 150, 22), LaunchPadSite.center + DVec3(0, 40, -6), 190),
    ]

    func pickBuilding(_ ray: Ray) -> String? {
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
    var camAnimDt: Double = 1.0 / 60.0
    let tsrModel = StackMesh.build(TSRRender.config)
    var mountPoint: DVec3 { DVec3(0, Double(outdoor ? TestSiteMesh.mountHeight : HangarMesh.mountHeight), 0) }

    // fixed timestep (policy in Engine/FixedStepClock.swift: fixed 120 Hz steps, clamped frame dt, bounded
    // backlog caught up over several frames, deliberate drop beyond the bound)
    let simDt = 1.0 / 120.0
    var clock = FixedStepClock(step: 1.0 / 120.0)
    /// Leftover fraction of a sim step after this frame's steps (0…1). Render interpolation hook: buildFrameState
    /// does not interpolate yet (it reads the current sim state directly); see work/round-hardening-notes.md.
    private(set) var renderAlpha = 0.0
    var lastClockStats = FixedStepClock.Stats()
    private(set) var simTime = 0.0
    var lastUIPush: CFTimeInterval = 0
    var fpsAccum = 0.0
    var fpsFrames = 0

    // drag-from-tray ghost
    var ghostPos: DVec3?
    var ghostSnaps = false
    var viewSize = CGSize(width: 1, height: 1)

    // gimbal input
    var joystick = SIMD2<Double>(0, 0)
    private var patternTime = 0.0
    var farAxis = DVec3(0, -1, 0)
    var shakePhase = 0.0
    // crashes (GameEngine+Crash.swift): effects, the flight they belong to, last sim time they advanced to
    let crashFX = CrashFX()
    var crashFlightID: ObjectIdentifier? = nil
    var crashLastTime = 0.0

    // EXPLORE (GameEngine+Explore.swift): Pot the explorer, his controls, the time of day
    var explore: ExploreSpot? = nil
    var cabinVisit: CabinVisit? = nil                  // Pot inside a crew cabin (GameEngine+Cabin)
    let pot = PotWalker()
    var potStick = SIMD2<Double>(0, 0)
    var potUp = false
    var potDown = false
    var potJumpRequest = false
    var potFirstPerson = false
    var lastMoonWorld: DVec3? = nil
    var potHoverDemo = false                     // screenshot argument -potJet: hover ~5 m up on the jetpack
    var potRipples: [(DVec3, Double, Double)] = []   // Pot's water hits (world point, Pot time, strength): rings on the sea
    var potWakeTime = 0.0                            // Pot time of the last wake ring the engine dropped behind him
    let moonDust = MoonDust()                        // regolith kicked up by his boots and jetpack (GameEngine+Explore)
    var moonBlastAcc = 0.0                           // jetpack dust: grains owed to the next frame
    var moonBlastTime = 0.0                          // Pot time the jet last deepened its scour in the regolith
    var potPrints: [PotPrint] = []                   // his boot prints in sand / regolith (GameEngine+Explore)
    var potSteps: [(DVec3, Double)] = []             // his recent steps on the Earth (world, Pot time): trampled grass
    var timeOfDay: Double = UserDefaults.standard.object(forKey: "timeOfDay") as? Double ?? SkyClock.defaultHours

    // demo / screenshot mode
    let demoScreenshot: Bool
    let demoFire: Bool
    private var demoStarted = false
    var lastClock = "T+ 00:00:00"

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
        if !demoScreenshot, let raw = UserDefaults.standard.string(forKey: "standEngine"), let m = EngineModel(rawValue: raw) {
            ui.standEngine = m
        }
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
        let testArgs = ["-demoScreenshot", "-hangar", "-stand", "-tv1", "-noMenu", "-explore"]
        ui.showMainMenu = !args.contains(where: { testArgs.contains($0) })
        if ui.showMainMenu { ui.menuStage = "welcome" }
        ui.timeOfDay = timeOfDay
        // test / screenshot arguments: -time <hours>, -explore <pad | orbit | earth | moon | sun>, -firstPerson
        if let i = args.firstIndex(of: "-time"), i + 1 < args.count, let h = Double(args[i + 1]) { setTimeOfDay(h) }
        if let i = args.firstIndex(of: "-explore"), i + 1 < args.count, let spot = ExploreSpot(rawValue: args[i + 1]) {
            openExplore(spot)
            if let j = args.firstIndex(of: "-potAt"), j + 2 < args.count, let x = Double(args[j + 1]), let z = Double(args[j + 2]) {
                pot.reset(at: LaunchPadSite.center + DVec3(x, 0, z))
                camera.frame = GameEngine.upFrame(pot.up)
                camera.yaw = behindYaw()
            }
            if args.contains("-firstPerson") { camera.distance = 0.7 }
            potHoverDemo = args.contains("-potJet")
            if let j = args.firstIndex(of: "-potYaw"), j + 1 < args.count, let y = Double(args[j + 1]) { camera.yaw += y }
        }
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

    func leaveBuilder() {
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
        leaveExplore()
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
    func menuBackdropCamera(_ dt: Double) {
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

    func persistSite() {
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
        // TSR flight: the vehicle sim steps at a fixed 50 Hz, the screen at 60 / 120 Hz. Draw the instant between its last
        // two steps (FlightSim.withRenderInterpolation) so the vehicle, camera, plumes and swell move evenly.
        if tsrMode, let f = tsr { return f.withRenderInterpolation { buildFrameState() } }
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
            if tsrWarp > 50 && f.canWarpOnRails { f.advanceOnRails(dt * tsrWarp) } else { f.advance(dt * tsrWarp) }   // FlightSim+Orbit
            stepPadSequence(f, simDt: dt * tsrWarp, realDt: dt)                  // terminal count, arms, deluge
            for sp in f.takeSplashes() { emitSplash(sp) }
            if explore != nil { stepExplore(dt) }                // Pot (GameEngine+Explore)
            crashStep(f)                                      // crash events → effects / boom / haptic (GameEngine+Crash)
            emitTSRRCS(dt: dt, f)
            emitTSRVents(dt: dt, f)
            updateTankFrost(f)                                  // GameEngine+Frost: wall frost history per tank
            emitFrostVapour(dt: dt, f)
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
}
