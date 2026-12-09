// FlightSim.swift — the FlightSim class: stored sim state, init from a FlightDesign, player API (launch, parts, perform,
// enable, fairing), the fixed-step main loop (advance → step), bookkeeping (postStep, snapshot) and the renderer API
// (segmentPoses, engine / thruster states). Extensions: FlightSim+Dynamics, +Aero, +Structure, +Staging, +Autopilot,
// +PEG, +Attitude, +Manual; types: OrbitFrames.swift, FlightBody.swift, FlightTelemetry.swift, MassProperties.swift,
// RigidBody.swift, Aero.swift, Structure.swift.
// FlightSim flies every craft: the TSR preset and builder crafts (naming history: docs/ARCHITECTURE.md).

import Foundation
import simd

// TSR ("The Stainless Rocket") launch-to-orbit simulation. Foundation + simd only (portable; the renderer and UI read it).
//
// Earth-centred inertial frame (double precision): z = spin axis, x through the pad meridian at sim time 0. Spherical
// Earth (μ = 398600.4418 km³/s², R = 6371 km) rotating at ω⊕, US-1976 atmosphere co-rotating (+ optional wind).
// Every separable piece is a 6-DOF rigid body at a fixed 50 Hz step: translation semi-implicit Euler, rotation
// Euler's equations with the full inertia tensor (RigidBody, RK4), mass properties aggregated every step from the
// parts and propellant (MassProperties); gravity, nine / one RaptorSim engines through their gimbals, cold-gas RCS,
// component-buildup aerodynamics with Mach-dependent drag, body / fin / grid-fin lift and real static stability
// (Aero), structural joint loads with flex warning and breakup (Structure). Pad frame for rendering: x = east,
// y = up, z = south, origin on the pad deck.
//
// tools/tsr_harness/tsr_model.py is a line-by-line Python mirror of the flight (pre-rigid-aero model); the rigid body /
// aero / structure modules are mirrored in tools/tsr_harness/tsr_rigid.py.

final class FlightSim {
    static let dt = 0.02

    // configuration
    let boosterSpec: StackAssembly.SegmentSpec
    let upperSpec: StackAssembly.SegmentSpec
    let fairingPlusSpec: StackAssembly.SegmentSpec
    let fairingMinusSpec: StackAssembly.SegmentSpec
    let payloadSpec: StackAssembly.SegmentSpec
    /// Stack geometry (segment frames): booster top (= upper base), fairing base and payload base above the upper base.
    let boosterTop: Double
    let fairingBaseY: Double
    let payloadBaseY: Double
    /// Hull radius of the stack (aero reference area, fairing hinge).
    var stackRadius: Double { boosterSpec.radius }

    // state
    private(set) var time: Double = 0
    var tLiftoff: Double? = nil
    private(set) var events: [FlightEvent] = []
    var bodies: [FlightBody] = []
    private(set) var engines: [FlightEngine] = []
    private(set) var thrusters: [FlightThruster] = []
    let segB: FlightSegment
    let segU: FlightSegment
    let segFp: FlightSegment
    let segFm: FlightSegment
    let segP: FlightSegment
    var phase = "idle"
    var phaseT: Double = 0
    var fairing = "attached"      // attached, opening, separated
    var fairingTheta: Double = 0
    var fairingRate: Double = 0
    private(set) var fairingQ: Double = 0
    private(set) var fairingT: Double? = nil
    private(set) var fairingBy: String? = nil
    var payloadSep = false
    /// Guidance plane normal (ECI): the due-east plane through the pad by default; setOrbitTarget(inclination:) turns
    /// it (booster ascent plane, then at SES the plane of that inclination through the stage: incTarget).
    var nHat = OrbitFrames.north0
    var rT = OrbitFrames.earthRadius + 275_000
    var rTNominal = OrbitFrames.earthRadius + 275_000
    // orbital mechanics (FlightSim+Orbit / +Maneuvers, Physics/Orbit): insertion apoapsis target (nil = circular),
    // inclination target (rad) for PEG, PEG yaw limit, gravity model, Moon ephemeris cache, planned node, encounter cache
    var rApoT: Double? = nil
    var incTarget: Double? = nil
    var pegYawMax = OrbitTuning.pegYawMax
    var gravityModel = GravityModel.standard
    var moonCache: (time: Double, state: BodyState)? = nil
    var maneuver: ManeuverExecution? = nil
    var encounterCache: [ObjectIdentifier: (time: Double, reference: BodyID, value: SOI.Encounter?)] = [:]
    var kickT0: Double = 0
    var gammaRef: Double = 0
    private(set) var maxQ: Double = 0
    private(set) var maxQT: Double = 0
    private(set) var maxQAlt: Double = 0
    private var maxQEventDone = false
    var bucketState = 0
    var meco: Double? = nil
    var sep: Double? = nil
    var ses: Double? = nil
    var seco: Double? = nil
    var paySepT: Double? = nil
    private(set) var sepClearance: Double? = nil
    private(set) var minClearance: Double = 1e9
    var engineOutHandled = Set<String>()
    var cmdDir: DVec3? = nil
    var boosterCmd: DVec3? = nil
    /// Spent booster attitude mode after staging: "none" → "flip" (RCS turning engines-first) → "entry" (holding it).
    var boosterMode = "none"
    var ignited = false
    var secoChecked = true
    var shortfall: Double = 0
    var n2Used: Double = 0
    private(set) var heatPeakFlux: Double = 0
    private(set) var heatLoad: Double = 0
    private(set) var heatSkinT: Double = 290
    private(set) var heatPeakSkinT: Double = 290
    private(set) var heatExposedQ: Double? = nil
    private(set) var heatFlags: [String] = []
    var trims: [(String, Double, Double)] = []
    var bodyB: FlightBody? = nil
    var bodyU: FlightBody? = nil
    var bodyF: [FlightBody] = []
    var bodyP: FlightBody? = nil
    /// Snapshots at the key events (telemetry at that instant).
    var mecoInfo: FlightTelemetry? = nil
    var sesInfo: FlightTelemetry? = nil
    var secoInfo: FlightTelemetry? = nil
    /// Manual flight (ManualControl.swift): nil = the autopilot flies. Set through setAutopilot / the manual API.
    var manual: ManualInput? = nil
    /// Autopilot switched off before liftoff: the hold-down / ignition sequence runs, manual takes over at liftoff.
    var manualPending = false
    /// Autopilot re-engaged with the stage's engines relighting: MECO / SES checks wait until this time.
    var apGraceUntil = -1.0
    var apResumeS2 = false
    /// Player staged in manual: separation pushers fire at this time (after the booster tail-off).
    var manualSepAt: Double? = nil
    /// Test hooks: (T+ seconds, action) run inside step() once T+ passes.
    var scheduled: [(Double, (FlightSim) -> Void)] = []
    private var accumulator = 0.0
    /// Render interpolation: every body's ECI pose at the START of the most recent 50 Hz step (see
    /// `withRenderInterpolation`). nil until the first step; stale (and ignored) after a rails warp or a direct `step()`.
    private struct BodySnapshot {
        var position: DVec3
        var orientation: simd_quatd
        var signature: Int                     // which segments the body carried: a split / merge changes it
    }
    private struct RenderSnapshot {
        var time: Double
        var bodies: [ObjectIdentifier: BodySnapshot]
    }
    private var previousSnapshot: RenderSnapshot? = nil
    /// Propellant system state: slosh / ullage / crossfeed / header feed switches (FlightSim+Propulsion). PROPULSION HOOK.
    let propulsion = FlightPropulsionState()
    /// Renderer position of the pad-frame origin (GameEngine sets LaunchPadSite.center): the swell is phased in world
    /// coordinates, so the sim must use the same origin to float on the waves that are drawn.
    var waveOrigin = DVec3.zero
    /// Wave clock: the sim time, so the drawn swell (GameEngine passes tsr.time to the ocean) is the simulated one.
    var waveClock: Double { time }
    /// Wind, pad frame (x east, y up, z south), m/s: constant below 30 km, fading out by 40 km (FlightSim+Aero).
    var windPad = DVec3.zero
    /// Propulsion model hook (MassProperties.swift): per-tank propellant mass / CoM / slosh. Set to `propulsion` (the
    /// FlightTank model) at init; nil = each segment's own tank samples (the same values).
    var propellantSource: PropellantMassSource? = nil {
        didSet { for s in [segB, segU, segFp, segFm, segP] { s.propellantSource = propellantSource } }
    }
    /// Joint failures found this step (FlightSim+Structure), applied after every body has moved.
    var pendingBreakups: [(FlightBody, Int, Double)] = []
    /// Structural failure on / off (tests and tuning: off still computes loads, warns, and records the peaks).
    var structuralFailures = true
    /// The ascending vehicle broke apart (mission lost; the HUD shows the failure banner from then on).
    var vehicleBrokeUp = false
    /// Peak utilisation per joint name over the flight (all bodies), and the worst one with its T+.
    var structurePeaks: [String: Double] = [:]
    var peakLoad: Double = 0
    var peakLoadJoint = ""
    var peakLoadT: Double = 0
    /// Water entries since the last takeSplashes() (GameEngine turns them into spray).
    var splashes: [FlightSplash] = []
    func takeSplashes() -> [FlightSplash] { defer { splashes = [] }; return splashes }

    // entry heating + water, per part (FlightSim+Heating.swift, FlightSim+Failure.swift, FlightWater.swift)
    /// Heating / water state of every segment by name (SegmentEnv: one entry per hull section).
    var segEnv: [String: SegmentEnv] = [:]
    /// Hull-section layout of each body along its axis (rebuilt when its segment list changes).
    var layouts: [ObjectIdentifier: BodyLayout] = [:]
    /// Per engine (FlightSim.engines order): share of the nozzle exit under water (thrust × (1 − it)), and how long it
    /// has been fully under (flame-out after 0.2 s).
    var engineWater: [Double] = []
    var engineFlooded: [Double] = []
    /// Every part failure this flight (heat, water; structure joins through partFailed).
    var failures: [PartFailure] = []
    /// Peak absorbed heat flux on any part of any body this flight (W/m²) and where.
    var peakPartFlux: Double = 0
    var peakPartFluxSection = ""
    /// Crashes (FlightSim+Crash.swift, CrashModel.swift): debris rigid bodies, crash events, exploded segments.
    let crash = CrashState()

    // PEG state
    struct PEG {
        var A = 0.0, B = 0.0, T = 300.0, t0 = 0.0, last = -1e9, frozen = false
        var good = 0, short = 0, dv = 0.0, bad = 0, ok = 0, fallback = false
    }
    var peg = PEG()

    /// The TSR (default) or a builder craft mapped onto the same two-stage + fairing + payload layout (CraftFlight).
    init(design: FlightDesign = FlightDesign.tsr()) {
        boosterSpec = design.booster
        upperSpec = design.upper
        fairingPlusSpec = design.fairingPlus
        fairingMinusSpec = design.fairingMinus
        payloadSpec = design.payload
        boosterTop = design.boosterTop
        fairingBaseY = design.fairingBaseY
        payloadBaseY = design.payloadBaseY
        segB = FlightSegment(boosterSpec, offset: .zero)
        segU = FlightSegment(upperSpec, offset: DVec3(0, boosterTop, 0))
        segFp = FlightSegment(fairingPlusSpec, offset: DVec3(0, boosterTop + fairingBaseY, 0))
        segFm = FlightSegment(fairingMinusSpec, offset: DVec3(0, boosterTop + fairingBaseY, 0))
        segP = FlightSegment(payloadSpec, offset: DVec3(0, boosterTop + payloadBaseY, 0))
        let stack = FlightBody(name: "stack", segments: [segB, segU, segFp, segFm, segP])
        bodies = [stack]
        let r3 = EngineModel.raptor3.def          // one engine source (EngineLook.swift)
        for s in boosterSpec.engines { engines.append(FlightEngine(slot: s, segment: segB, def: s.def ?? r3)) }
        for s in upperSpec.engines { engines.append(FlightEngine(slot: s, segment: segU, def: s.def ?? EngineModel.raptor3Vac.def)) }
        for t in boosterSpec.rcs { thrusters.append(FlightThruster(spec: t, segment: segB)) }
        for t in upperSpec.rcs { thrusters.append(FlightThruster(spec: t, segment: segU)) }
        // propulsion → rigid body: the tank model reports each tank's mass / CoM (with slosh) to the aggregation
        // (didSet does not run inside init, so push it to the segments here as well)
        propellantSource = propulsion
        for s in [segB, segU, segFp, segFm, segP] { s.propellantSource = propulsion }
        engineWater = Array(repeating: 0, count: engines.count)
        engineFlooded = Array(repeating: 0, count: engines.count)
        placeOnPad(stack, 0)
        stack.held = true
        stack.altitude = simd_length(stack.comWorld) - OrbitFrames.earthRadius
    }

    // MARK: helpers

    var tPlus: Double? { tLiftoff.map { time - $0 } }
    var stack: FlightBody { bodies[0] }
    var rvac: FlightEngine { engines[engines.count - 1] }
    var boosterEngines: [FlightEngine] { engines.filter { $0.segment === segB } }
    func body(of s: FlightSegment) -> FlightBody? { bodies.first { $0.contains(s) } }
    func engine(_ id: String) -> FlightEngine? { engines.first { $0.id == id } }
    /// The vehicle the player follows: the stack, then the upper stage, then (after deployment) still the upper stage.
    var activeBody: FlightBody { body(of: segU) ?? bodies[0] }

    func event(_ kind: String, _ text: String) {
        events.append(FlightEvent(time: time, tPlus: tPlus, kind: kind, text: text))
    }

    func placeOnPad(_ b: FlightBody, _ t: Double) {
        let th = OrbitFrames.earthRate * t
        let up = OrbitFrames.rotZ(th, OrbitFrames.up0)
        b.orientation = simd_quatd(angle: th, axis: DVec3(0, 0, 1)) * OrbitFrames.qPad0
        b.position = up * (OrbitFrames.earthRadius + OrbitFrames.mountHeight)
        b.velocity = simd_cross(DVec3(0, 0, OrbitFrames.earthRate), b.comWorld)
        b.omega = simd_act(b.orientation.inverse, DVec3(0, 0, OrbitFrames.earthRate))
    }

    func planeFrame(_ r: DVec3) -> (DVec3, DVec3) {
        let rhat = simd_normalize(r)
        return (rhat, simd_normalize(simd_cross(nHat, rhat)))
    }

    /// Velocity of the body's CoM relative to the air (co-rotating atmosphere + wind), ECI.
    func airVelocity(_ b: FlightBody) -> DVec3 {
        b.velocity - simd_cross(DVec3(0, 0, OrbitFrames.earthRate), b.comWorld) - windECI(b)
    }

    // MARK: player API

    /// Start the autopilot launch (ignition of all enabled booster engines, then the whole mission).
    func launch() {
        guard phase == "idle" else { return }
        enterPhase("prelaunch")
    }

    /// Every part the player can act on, with its state and the actions that fit it now.
    var parts: [FlightPartInfo] {
        var out: [FlightPartInfo] = []
        let boosting = ["vertical", "pitchKick", "gravityTurn", "guidedAscent", "manual"].contains(phase)
        for e in engines {
            let st: String = !e.enabled ? "disabled" : (e.running ? "running" : (e.sim.phase == .safed ? "off" : e.sim.phase.rawValue))
            let isB = e.segment === segB
            let attached = body(of: e.segment).map { !$0.landed } ?? false
            let name = isB ? (e.slot.ring ? "Booster ring engine \(e.id.split(separator: ".").last ?? "")" : "Booster centre engine") : "Upper-stage RVac"
            var acts: [FlightPartInfo.Action] = []
            if attached {
                acts.append(e.enabled ? .disable : .enable)
                if e.enabled && e.throttleLimit > e.sim.def.minThrottle + 1e-6 { acts.append(.lowerThrottle) }
                if e.enabled { acts.append(.closeValve) }
                acts.append(e.gimbalLocked ? .unlockGimbal : .lockGimbal)
            }
            var lim = e.throttleLimit < 1 ? String(format: " · limit %.0f%%", max(e.throttleLimit, e.sim.def.minThrottle) * 100) : ""
            lim += String(format: " · %.0f kN", e.sim.thrust / 1000) + (e.gimbalLocked ? " · gimbal locked" : "")
            out.append(FlightPartInfo(id: e.id, kind: "engine", name: name, state: st + lim, enabled: e.enabled, actions: acts))
        }
        let bOn = boosterEngines.filter { $0.enabled }.count
        out.append(FlightPartInfo(id: "booster.skirt", kind: "skirt", name: "Booster engine skirt (9 engines)",
                              state: "\(boosterEngines.filter { $0.running }.count) running · \(bOn) enabled", enabled: bOn > 0,
                              actions: (body(of: segB).map { !$0.landed } ?? false) ? [bOn > 0 ? .disable : .enable] : []))
        for t in thrusters {
            out.append(FlightPartInfo(id: t.id, kind: "rcs", name: "RCS " + t.id, state: t.enabled ? (t.duty > 0 ? "firing" : "ready") : "valve closed",
                                  enabled: t.enabled, actions: t.enabled ? [.disable, .closeValve] : [.enable]))
        }
        // RCS tanks (N₂ COPVs, RCSGas): the gas the stage's thrusters fire; no tank → its RCS cannot fire
        for (seg, pre) in [(segB, "booster"), (segU, "upper")] where seg.spec.n2Capacity > 0 {
            let cap: Double = seg.spec.n2Capacity
            let pct: Double = seg.n2 / cap * 100
            let note: String = seg.n2 < 0.1 ? " · EMPTY: no RCS" : (pct < 10 ? " · LOW" : "")
            out.append(FlightPartInfo(id: pre + ".n2", kind: "rcsTank", name: (pre == "booster" ? "Booster" : "Upper-stage") + " RCS tank (N₂)",
                                      state: String(format: "%.0f / %.0f kg · %.0f%%", seg.n2, cap, pct) + note, enabled: seg.n2 > 0.1, actions: []))
        }
        for (seg, pre) in [(segB, "booster"), (segU, "upper")] {
            for ox in [true, false] {
                let mass = ox ? seg.lox : seg.ch4
                let venting = ox ? seg.loxVent : seg.ch4Vent
                let id = pre + (ox ? ".lox" : ".ch4")
                let name = (pre == "booster" ? "Booster " : "Upper-stage ") + (ox ? "LOX tank" : "CH4 tank")
                let st = String(format: "%.1f t%@", mass / 1000, venting ? " · VENTING" : "")
                var acts: [FlightPartInfo.Action] = venting ? [.closeValve] : (mass > 1 ? [.vent] : [])
                acts += headerFeedActions(seg)                  // PROPULSION HOOK
                out.append(FlightPartInfo(id: id, kind: "tank", name: name, state: st + tankFeedNote(seg, ox: ox), enabled: true,
                                      actions: acts))
            }
        }
        var isActs: [FlightPartInfo.Action] = (bodyU == nil && boosting) ? [.separate] : []
        if bodyU == nil { isActs.append(propulsion.crossfeed ? .crossfeedOff : .crossfeedOn) }   // PROPULSION HOOK
        out.append(FlightPartInfo(id: "interstage", kind: "interstage", name: "Interstage (stage separation)",
                              state: (bodyU == nil ? "attached" : "separated") + (propulsion.crossfeed && bodyU == nil ? " · crossfeed open" : ""),
                              enabled: true, actions: isActs))
        out.append(FlightPartInfo(id: "fairing", kind: "fairing", name: "Payload fairing", state: fairing, enabled: true,
                              actions: fairing == "attached" ? [.separate] : []))
        out.append(FlightPartInfo(id: "payload", kind: "payload", name: "Banana (5 t)", state: payloadSep ? "deployed" : "attached", enabled: true,
                              actions: canDeployPayload ? [.deploy] : []))
        return out
    }

    private var canDeployPayload: Bool {
        guard !payloadSep, fairing == "separated", seco != nil, let ub = bodyU else { return false }
        return ub.contains(segP)
    }

    /// Apply a player action to a part id. Returns false when the action is not available.
    @discardableResult
    func perform(_ action: FlightPartInfo.Action, on id: String) -> Bool {
        switch action {
        case .enable:
            if id == "booster.skirt" { for e in boosterEngines { _ = setEnabled(e.id, true) }; return true }
            return setEnabled(id, true)
        case .disable:
            if id == "booster.skirt" { for e in boosterEngines { _ = setEnabled(e.id, false) }; return true }
            return setEnabled(id, false)
        case .lowerThrottle:
            guard let e = engine(id), e.enabled else { return false }
            let floor = e.sim.def.minThrottle
            let stepped: Double = ((e.throttleLimit - GuidanceTuning.throttleLimitStep) * 10).rounded() / 10
            e.throttleLimit = max(floor, stepped)
            event("replan", String(format: "%@ throttle limit %.0f%%: guidance re-plans (others throttle up, burn re-predicted)",
                                   id, e.throttleLimit * 100))
            return true
        case .vent:
            guard let tk = tank(id) else { return false }
            if tk.lox { tk.seg.loxVent = true } else { tk.seg.ch4Vent = true }
            event("vent", "\(id) vent opened: dumping propellant, guidance re-plans on what is left")
            return true
        case .closeValve:
            if let tk = tank(id) {
                if tk.lox { tk.seg.loxVent = false } else { tk.seg.ch4Vent = false }
                event("vent", "\(id) vent closed")
                return true
            }
            if let e = engine(id) {
                guard e.enabled else { return false }
                e.enabled = false
                e.sim.requestShutdown()
                event("partOff", "\(id) main valves closed (engine out)")
                return true
            }
            return setEnabled(id, false)
        case .crossfeedOn, .crossfeedOff, .headerFeedOn, .headerFeedOff:
            return performPropulsion(action, on: id)       // PROPULSION HOOK (FlightSim+Propulsion)
        case .lockGimbal, .unlockGimbal:
            guard let e = engine(id) else { return false }
            e.gimbalLocked = action == .lockGimbal
            event("gimbal", "\(id) gimbal " + (e.gimbalLocked ? "locked straight: the others steer" : "unlocked"))
            return true
        case .separate, .deploy:
            if id == "fairing" || id.hasPrefix("fairing") { guard fairing == "attached" else { return false }; separateFairing(by: "player"); return true }
            if id == "interstage" && phase == "manual" { return manualStageSeparation() }
            if id == "interstage" {
                guard bodyU == nil, ["vertical", "pitchKick", "gravityTurn", "guidedAscent"].contains(phase) else { return false }
                // early staging: MECO now, the autopilot separates after the usual 2 s coast and flies S2 from there
                for e in boosterEngines { e.sim.requestShutdown() }
                meco = time
                mecoInfo = snapshot(bodies[0])
                event("MECO", "MECO (player staging): booster engines shut down")
                event("replan", "Early staging: S2 takes over from this state (PEG re-targets if short)")
                enterPhase("mecoCoast")
                return true
            }
            if id == "payload", canDeployPayload {
                payloadSeparation(); paySepT = time; event("payloadSep", "Payload deployed (player)"); return true
            }
            return false
        }
    }

    /// Tank part id ("booster.lox", "upper.ch4", …) → its segment and whether it is the LOX tank.
    private func tank(_ id: String) -> (seg: FlightSegment, lox: Bool)? {
        switch id {
        case "booster.lox": return (segB, true)
        case "booster.ch4": return (segB, false)
        case "upper.lox": return (segU, true)
        case "upper.ch4": return (segU, false)
        default: return nil
        }
    }

    @discardableResult
    func setEnabled(_ id: String, _ on: Bool) -> Bool {
        if let e = engine(id) {
            if e.enabled == on { return true }
            e.enabled = on
            if !on { e.sim.requestShutdown(); event("partOff", "\(id) disabled") } else { event("partOn", "\(id) enabled") }
            return true
        }
        if let t = thrusters.first(where: { $0.id == id }) {
            if t.enabled != on {
                t.enabled = on
                t.duty = 0
                event(on ? "partOn" : "partOff", "\(id) \(on ? "enabled" : "disabled")")
            }
            return true
        }
        return false
    }

    func separateFairing(by: String) {
        guard fairing == "attached", let ub = body(of: segU) else { return }
        fairing = "opening"; fairingTheta = 0; fairingRate = 0
        fairingBy = by
        fairingQ = ub.dynamicPressure
        fairingT = time
        event("fairingSep", String(format: "Fairing separation (%@) at %.1f km, q = %.0f Pa", by, ub.altitude / 1000, ub.dynamicPressure))
        if ub.dynamicPressure > 50 {
            heatExposedQ = ub.dynamicPressure
            heatFlags.append("EARLY_FAIRING_SEP_HIGH_Q")
        }
    }

    // MARK: main loop

    /// On-rails warp (FlightSim+Orbit): move the clock without stepping the integrator.
    func advanceClock(_ h: Double) {
        time += h
        phaseT += h
    }

    /// Advance by `dt` real seconds (any size: runs fixed 50 Hz substeps).
    func advance(_ dt: Double) {
        accumulator += dt
        var n = 0
        while accumulator >= FlightSim.dt && n < 2000 {
            if accumulator < 2 * FlightSim.dt { capturePreviousSnapshot() }   // the last step of this call: what the display blends from
            step()
            accumulator -= FlightSim.dt
            n += 1
        }
    }

    // MARK: render interpolation

    private func renderSignature(_ b: FlightBody) -> Int {
        var h = Hasher()
        for s in b.segments { h.combine(ObjectIdentifier(s)) }
        return h.finalize()
    }

    private func capturePreviousSnapshot() {
        var map: [ObjectIdentifier: BodySnapshot] = [:]
        for b in bodies {
            map[ObjectIdentifier(b)] = BodySnapshot(position: b.position, orientation: b.orientation, signature: renderSignature(b))
        }
        previousSnapshot = RenderSnapshot(time: time, bodies: map)
    }

    /// Normalised linear blend of two unit quaternions along the shorter arc (a 20 ms step turns the body by a tiny angle,
    /// so this is indistinguishable from slerp). Only quaternion components are used: the headless harness builds this file
    /// without Apple's full simd.
    private static func blendQuat(_ a: simd_quatd, _ b: simd_quatd, _ t: Double) -> simd_quatd {
        var bi = b.imag
        var br = b.real
        if a.real * br + simd_dot(a.imag, bi) < 0 { bi = -bi; br = -br }
        let i = a.imag + (bi - a.imag) * t
        let r = a.real + (br - a.real) * t
        return simd_normalize(simd_quatd(ix: i.x, iy: i.y, iz: i.z, r: r))
    }

    /// Runs `body` with the sim showing the instant the display is at: the state `accumulator / dt` of the way from the
    /// previous 50 Hz step to the current one. The sim steps in fixed 20 ms jumps while the screen refreshes at 60 / 120 Hz,
    /// so without this the world moves in uneven jumps (a frame with no sim step shows the same picture twice). While
    /// `body` runs, every body's position and orientation and the clock are the blended values, so every reader in that
    /// call (camera follow, meshes, plumes, plasma, orbit lines, the swell clock) sees ONE consistent moment, and the pad-frame
    /// conversion (Earth rotation, which moves a pad-resting vehicle 9 m per step in ECI) uses the matching time. The real
    /// state is put back before returning; nothing here changes the simulation. Shows the plain current state when no
    /// usable previous step exists (first frame, rails warp, or `step()` called directly), and leaves a body alone whose
    /// segments changed this step (staging / breakup), where blending would slide it across the separation.
    func withRenderInterpolation<T>(_ body: () -> T) -> T {
        guard let prev = previousSnapshot, abs((time - prev.time) - FlightSim.dt) < 1e-9 else { return body() }
        let t = min(max(accumulator / FlightSim.dt, 0), 1)
        if t >= 1 { return body() }
        let savedTime = time
        var saved: [(FlightBody, DVec3, simd_quatd)] = []
        for b in bodies {
            guard let p = prev.bodies[ObjectIdentifier(b)], p.signature == renderSignature(b) else { continue }
            saved.append((b, b.position, b.orientation))
            b.position = p.position + (b.position - p.position) * t
            b.orientation = FlightSim.blendQuat(p.orientation, b.orientation, t)
        }
        time = prev.time + FlightSim.dt * t
        defer {
            time = savedTime
            for (b, pos, q) in saved { b.position = pos; b.orientation = q }
        }
        return body()
    }

    func step() {
        let dt = FlightSim.dt
        time += dt
        phaseT += dt
        if let tp = tPlus {
            var keep: [(Double, (FlightSim) -> Void)] = []
            let due = scheduled
            scheduled = []
            for item in due { if tp >= item.0 { item.1(self) } else { keep.append(item) } }
            scheduled = keep + scheduled
        }
        for t in thrusters { t.duty = 0 }
        if manual != nil || (manualPending && tLiftoff != nil) { manualControl(dt) } else { autopilot(dt) }
        syncUpperEngines()
        boosterAttitude()
        for e in engines where e.throttleLimit < 1 {
            let lim: Double = max(e.throttleLimit, e.sim.def.minThrottle)
            e.sim.throttleCmd = min(e.sim.throttleCmd, lim)
        }
        for seg in [segB, segU] {
            let dm: Double = GuidanceTuning.ventRate * dt
            if seg.loxVent { seg.lox = max(0, seg.lox - dm); if seg.lox <= 0 { seg.loxVent = false } }
            if seg.ch4Vent { seg.ch4 = max(0, seg.ch4 - dm); if seg.ch4 <= 0 { seg.ch4Vent = false } }
        }
        for e in engines {
            if let b = body(of: e.segment) { e.sim.ambient = Atmosphere.sample(altitude: b.altitude) }
            e.sim.step(dt: dt)
        }
        propulsionDraw(dt)                              // PROPULSION HOOK: feed lines draw the tanks
        updateEngineWater(dt)                           // nozzles under water: thrust cut / flame-out (FlightSim+Water)
        for b in bodies { integrate(b, dt) }
        propulsionPostStep(dt)                          // PROPULSION HOOK: slosh / settling, feed inputs (measured on
                                                        // the bodies just integrated, before any breakup splits them)
        applyBreakups()
        stepCrash(dt)                                   // shattered bodies parked, debris stepped (FlightSim+Crash)
        updateOrbits()                                  // SOI reference + elements (FlightSim+Orbit)
        fairingStep(dt)
        postStep()
    }

    // MARK: bookkeeping

    func trackClearance() {
        guard let bb = bodyB, let ub = bodyU else { return }
        let top = bb.toWorld(DVec3(0, boosterTop, 0))
        let exitP = ub.toWorld(upperSpec.engines.first?.exit ?? .zero)
        let ax = simd_act(ub.orientation, DVec3(0, 1, 0))
        let gap = simd_dot(exitP - top, ax)
        minClearance = min(minClearance, gap)
        sepClearance = gap
    }

    private func postStep() {
        guard let b = body(of: segU) else { return }
        if tLiftoff != nil && b.dynamicPressure > maxQ && (phase == "vertical" || phase == "pitchKick" || phase == "gravityTurn") {
            maxQ = b.dynamicPressure; maxQT = tPlus ?? 0; maxQAlt = b.altitude
        }
        if maxQ > 0 && b.dynamicPressure < 0.8 * maxQ && !maxQEventDone && phase != "prelaunch" {
            maxQEventDone = true
            events.append(FlightEvent(time: time, tPlus: maxQT, kind: "maxQ", text: String(format: "Max-Q %.1f kPa at %.1f km", maxQ / 1000, maxQAlt / 1000)))
        }
        if (fairing == "separated" || fairing == "opening") && !payloadSep {
            let rho = Atmosphere.sample(altitude: b.altitude).density
            let v = simd_length(airVelocity(b))
            let sg = 1.7415e-4 * (rho / 0.02).squareRoot() * v * v * v
            let fmh = 0.5 * rho * v * v * v
            var flux = min(sg, fmh)
            if fairing == "opening" { flux *= 0.3 }
            heatPeakFlux = max(heatPeakFlux, flux)
            heatLoad += flux * FlightSim.dt
            let sigma = 5.670374e-8
            let t4 = heatSkinT * heatSkinT * heatSkinT * heatSkinT
            let net: Double = flux - 0.9 * sigma * t4 + 0.9 * sigma * 250.0 * 250.0 * 250.0 * 250.0
            heatSkinT += net / (950 * 3600 * 0.003) * FlightSim.dt       // banana peel: 3 mm, 950 kg/m³, cp 3600
            heatPeakSkinT = max(heatPeakSkinT, heatSkinT)
            if flux > GuidanceTuning.fmhLimit && !heatFlags.contains("FMH_LIMIT_EXCEEDED") { heatFlags.append("FMH_LIMIT_EXCEEDED") }
            if heatSkinT > 373 && !heatFlags.contains("PEEL_SCORCHED") { heatFlags.append("PEEL_SCORCHED"); event("payloadHeat", "Payload skin > 100 C") }
            if heatSkinT > 600 && !heatFlags.contains("PAYLOAD_CHARRED") { heatFlags.append("PAYLOAD_CHARRED"); event("payloadHeat", "Payload skin > 600 K") }
        }
    }

    /// Telemetry of a body (the active vehicle unless given).
    func snapshot(_ bIn: FlightBody? = nil) -> FlightTelemetry {
        let b = bIn ?? activeBody
        var t = FlightTelemetry()
        t.phase = phase
        t.tPlus = tPlus
        t.stage = b.contains(segB) ? 1 : 2
        let comW = b.comWorld
        t.altitude = b.altitude
        t.speedInertial = simd_length(b.velocity)
        let vrel = airVelocity(b)
        t.speedRelative = simd_length(vrel)
        t.verticalSpeed = simd_dot(b.velocity, simd_normalize(comW))
        let pad0 = OrbitFrames.rotZ(OrbitFrames.earthRate * time, OrbitFrames.up0)
        t.downrange = OrbitFrames.earthRadius * acos(clampd(simd_dot(simd_normalize(comW), pad0), -1, 1))
        let ap = OrbitFrames.apsides(comW, b.velocity)
        t.apoapsis = ap.apoapsis
        t.periapsis = ap.periapsis
        let hl = simd_length(ap.h)
        t.inclinationDeg = hl > 0 ? acos(clampd(ap.h.z / hl, -1, 1)) * 180 / Double.pi : 0
        t.mach = b.mach
        t.dynamicPressure = b.dynamicPressure
        t.maxQ = maxQ
        t.angleOfAttackDeg = b.alpha * 180 / Double.pi
        t.accelG = simd_length(b.nonGravAccelBody) / Atmosphere.g0
        t.ambientTemperature = b.ambient.temperature
        t.ambientPressure = b.ambient.pressure
        t.ambientDensity = b.ambient.density
        t.relativeHumidity = GuidanceTuning.relativeHumidity(b.altitude)
        t.freestreamBody = -b.vRelBody
        t.freestreamPad = OrbitFrames.padVector(-vrel, time: time)
        t.boosterPropellant = segB.lox + segB.ch4
        t.upperPropellant = segU.lox + segU.ch4
        t.boosterN2 = segB.n2
        t.upperN2 = segU.n2
        t.targetAltitude = rT - OrbitFrames.earthRadius
        t.shortfall = shortfall
        t.fairing = fairing
        t.payloadPeakHeatFlux = heatPeakFlux
        t.payloadSkinK = heatSkinT
        t.payloadFlags = heatFlags
        // rigid body / aero / structure
        t.centerOfMassY = b.com.y
        t.centerOfPressureY = b.aero.copY
        t.staticMargin = b.aero.staticMargin
        t.normalForce = b.aero.normalForce
        t.structuralLoad = b.maxUtilisation
        t.structuralJoint = b.criticalJoint
        t.structuralWarning = vehicleBrokeUp ? 2 : (b.flexWarned && b.maxUtilisation > 0 ? 1 : 0)   // flex: ≥ 80 % until < 65 %
        if let jl = b.jointLoads.first(where: { $0.name == b.criticalJoint }) {
            t.axialLoad = jl.compression
            t.bendingMoment = jl.bending
        }
        let wW: DVec3 = simd_act(b.orientation, b.omega) - DVec3(0, 0, OrbitFrames.earthRate)
        t.bodyRateDeg = simd_length(wW) * 180 / Double.pi
        t.gridFinDeploy = b.surfaces.deploy
        if let p = ap.periapsis { t.orbitAchieved = p > 140_000 }
        t.stages = stageReadouts()                        // PROPULSION HOOK
        let th = thermalReadout(b)
        t.skinTempMax = th.temp
        t.skinTempLimit = th.limit
        t.hottestPart = th.section
        t.heatFlux = th.flux
        t.peakHeatFlux = th.peakFlux
        t.heatWarning = th.warning
        fillOrbit(&t, b)                                // elements, reference body, node, Δv (FlightSim+Orbit)
        return t
    }

    // MARK: renderer API

    struct Pose { var position: DVec3; var orientation: simd_quatd }

    /// Pad-frame pose (x east, y up, z south, origin on the pad deck) of every segment that still exists, by
    /// segment name: "booster", "upper", "fairing.plusX", "fairing.minusX", "payload". The fairing halves include the
    /// hinge opening while they swing open.
    func segmentPoses() -> [String: Pose] {
        var out: [String: Pose] = [:]
        for b in bodies {
            let q = OrbitFrames.padOrientation(b.orientation, time: time)
            let p = OrbitFrames.padPosition(b.position, time: time)
            for s in b.segments {
                if let env = segEnv[s.name], env.burnedUp || env.shattered { continue }   // burnt up / exploded: nothing left to draw
                var off = s.offset
                var rot = s.rotation
                if fairing == "opening" && (s === segFp || s === segFm) {
                    let (hr, ht) = FlightSim.halfPose(side: s.spec.side, theta: fairingTheta, radius: fairingPlusSpec.radius)
                    off = s.offset + ht
                    rot = hr * s.rotation
                }
                out[s.name] = Pose(position: p + simd_act(q, off), orientation: q * rot)
            }
        }
        return out
    }

    /// Pad-frame CoM of the active vehicle (camera target).
    var activeCoMPad: DVec3 { OrbitFrames.padPosition(activeBody.comWorld, time: time) }

    var engineStates: [FlightEngineState] {
        engines.map { e in
            FlightEngineState(id: e.id, segment: e.segment.name, on: e.sim.combustion > 0.05, phase: e.sim.phase,
                          throttle: e.sim.throttleActualValue, thrust: e.sim.thrust,
                          gimbalPitch: e.sim.gimbal.pitch, gimbalYaw: e.sim.gimbal.yaw)
        }
    }

    var thrusterDuties: [String: Double] {
        var d: [String: Double] = [:]
        for t in thrusters { d[t.id] = t.duty }
        return d
    }
}
