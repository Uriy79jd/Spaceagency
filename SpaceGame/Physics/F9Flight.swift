// F9Flight.swift — the F9Flight class: stored sim state, init from an F9Design, player API (launch, parts, perform,
// enable, fairing), the fixed-step main loop (advance → step), bookkeeping (postStep, snapshot) and the renderer API
// (segmentPoses, engine / thruster states). Extensions: F9Flight+Dynamics, +Staging, +Autopilot, +PEG, +Attitude,
// +Manual; types: F9Frames.swift, F9Body.swift, F9Telemetry.swift.
// Naming: "F9*" is the historical name of the TSR / flight sim; F9Flight now flies every craft (see docs/ARCHITECTURE.md).

import Foundation
import simd

// TSR ("The Stainless Rocket") launch-to-orbit simulation. Foundation + simd only (portable; the renderer and UI read it).
//
// Earth-centred inertial frame (double precision): z = spin axis, x through the pad meridian at sim time 0. Spherical
// Earth (μ = 398600.4418 km³/s², R = 6371 km) rotating at ω⊕, US-1976 atmosphere co-rotating. Every separable piece
// is a 6-DOF rigid body (semi-implicit Euler at a fixed 50 Hz step): gravity, nine / one RaptorSim engines through
// their gimbals, cold-gas RCS, axial drag with the transonic rise, linear normal force at a centre of pressure,
// aerodynamic damping. Pad frame for rendering: x = east, y = up, z = south, origin on the pad deck.
//
// tools/tsr_harness/tsr_model.py is a line-by-line Python mirror (same constants, same order of operations).

final class F9Flight {
    static let dt = 0.02

    // configuration
    let boosterSpec: F9Assembly.SegmentSpec
    let upperSpec: F9Assembly.SegmentSpec
    let fairingPlusSpec: F9Assembly.SegmentSpec
    let fairingMinusSpec: F9Assembly.SegmentSpec
    let payloadSpec: F9Assembly.SegmentSpec
    /// Stack geometry (segment frames): booster top (= upper base), fairing base and payload base above the upper base.
    let boosterTop: Double
    let fairingBaseY: Double
    let payloadBaseY: Double
    /// Hull radius of the stack (aero reference area, fairing hinge).
    var stackRadius: Double { boosterSpec.radius }

    // state
    private(set) var time: Double = 0
    var tLiftoff: Double? = nil
    private(set) var events: [F9Event] = []
    var bodies: [F9Body] = []
    private(set) var engines: [F9Engine] = []
    private(set) var thrusters: [F9Thruster] = []
    let segB: F9Segment
    let segU: F9Segment
    let segFp: F9Segment
    let segFm: F9Segment
    let segP: F9Segment
    var phase = "idle"
    var phaseT: Double = 0
    var fairing = "attached"      // attached, opening, separated
    var fairingTheta: Double = 0
    var fairingRate: Double = 0
    private(set) var fairingQ: Double = 0
    private(set) var fairingT: Double? = nil
    private(set) var fairingBy: String? = nil
    var payloadSep = false
    let nHat = F9Frames.north0
    var rT = F9Frames.earthRadius + 275_000
    let rTNominal = F9Frames.earthRadius + 275_000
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
    var bodyB: F9Body? = nil
    var bodyU: F9Body? = nil
    var bodyF: [F9Body] = []
    var bodyP: F9Body? = nil
    /// Snapshots at the key events (telemetry at that instant).
    var mecoInfo: F9Telemetry? = nil
    var sesInfo: F9Telemetry? = nil
    var secoInfo: F9Telemetry? = nil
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
    var scheduled: [(Double, (F9Flight) -> Void)] = []
    private var accumulator = 0.0
    /// Renderer position of the pad-frame origin (GameEngine sets F9PadSite.center): the swell is phased in world
    /// coordinates, so the sim must use the same origin to float on the waves that are drawn.
    var waveOrigin = DVec3.zero
    /// Wave clock: the sim time, so the drawn swell (GameEngine passes tsr.time to the ocean) is the simulated one.
    var waveClock: Double { time }
    /// Water entries since the last takeSplashes() (GameEngine turns them into spray).
    var splashes: [F9Splash] = []
    func takeSplashes() -> [F9Splash] { defer { splashes = [] }; return splashes }

    // PEG state
    struct PEG {
        var A = 0.0, B = 0.0, T = 300.0, t0 = 0.0, last = -1e9, frozen = false
        var good = 0, short = 0, dv = 0.0, bad = 0, ok = 0, fallback = false
    }
    var peg = PEG()

    /// The TSR (default) or a builder craft mapped onto the same two-stage + fairing + payload layout (CraftFlight).
    init(design: F9Design = F9Design.tsr()) {
        boosterSpec = design.booster
        upperSpec = design.upper
        fairingPlusSpec = design.fairingPlus
        fairingMinusSpec = design.fairingMinus
        payloadSpec = design.payload
        boosterTop = design.boosterTop
        fairingBaseY = design.fairingBaseY
        payloadBaseY = design.payloadBaseY
        segB = F9Segment(boosterSpec, offset: .zero)
        segU = F9Segment(upperSpec, offset: DVec3(0, boosterTop, 0))
        segFp = F9Segment(fairingPlusSpec, offset: DVec3(0, boosterTop + fairingBaseY, 0))
        segFm = F9Segment(fairingMinusSpec, offset: DVec3(0, boosterTop + fairingBaseY, 0))
        segP = F9Segment(payloadSpec, offset: DVec3(0, boosterTop + payloadBaseY, 0))
        let stack = F9Body(name: "stack", segments: [segB, segU, segFp, segFm, segP])
        bodies = [stack]
        let r3 = EngineModel.raptor3.def          // one engine source (EngineLook.swift)
        for s in boosterSpec.engines { engines.append(F9Engine(slot: s, segment: segB, def: s.def ?? r3)) }
        for s in upperSpec.engines { engines.append(F9Engine(slot: s, segment: segU, def: s.def ?? EngineModel.raptor3Vac.def)) }
        for t in boosterSpec.rcs { thrusters.append(F9Thruster(spec: t, segment: segB)) }
        for t in upperSpec.rcs { thrusters.append(F9Thruster(spec: t, segment: segU)) }
        placeOnPad(stack, 0)
        stack.held = true
        stack.altitude = simd_length(stack.comWorld) - F9Frames.earthRadius
    }

    // MARK: helpers

    var tPlus: Double? { tLiftoff.map { time - $0 } }
    var stack: F9Body { bodies[0] }
    var rvac: F9Engine { engines[engines.count - 1] }
    var boosterEngines: [F9Engine] { engines.filter { $0.segment === segB } }
    func body(of s: F9Segment) -> F9Body? { bodies.first { $0.contains(s) } }
    func engine(_ id: String) -> F9Engine? { engines.first { $0.id == id } }
    /// The vehicle the player follows: the stack, then the upper stage, then (after deployment) still the upper stage.
    var activeBody: F9Body { body(of: segU) ?? bodies[0] }

    func event(_ kind: String, _ text: String) {
        events.append(F9Event(time: time, tPlus: tPlus, kind: kind, text: text))
    }

    func placeOnPad(_ b: F9Body, _ t: Double) {
        let th = F9Frames.earthRate * t
        let up = F9Frames.rotZ(th, F9Frames.up0)
        b.orientation = simd_quatd(angle: th, axis: DVec3(0, 0, 1)) * F9Frames.qPad0
        b.position = up * (F9Frames.earthRadius + F9Frames.mountHeight)
        b.velocity = simd_cross(DVec3(0, 0, F9Frames.earthRate), b.comWorld)
        b.omega = simd_act(b.orientation.inverse, DVec3(0, 0, F9Frames.earthRate))
    }

    func planeFrame(_ r: DVec3) -> (DVec3, DVec3) {
        let rhat = simd_normalize(r)
        return (rhat, simd_normalize(simd_cross(nHat, rhat)))
    }

    func airVelocity(_ b: F9Body) -> DVec3 {
        b.velocity - simd_cross(DVec3(0, 0, F9Frames.earthRate), b.comWorld)
    }

    // MARK: player API

    /// Start the autopilot launch (ignition of all enabled booster engines, then the whole mission).
    func launch() {
        guard phase == "idle" else { return }
        enterPhase("prelaunch")
    }

    /// Every part the player can act on, with its state and the actions that fit it now.
    var parts: [F9PartInfo] {
        var out: [F9PartInfo] = []
        let boosting = ["vertical", "pitchKick", "gravityTurn", "guidedAscent", "manual"].contains(phase)
        for e in engines {
            let st: String = !e.enabled ? "disabled" : (e.running ? "running" : (e.sim.phase == .safed ? "off" : e.sim.phase.rawValue))
            let isB = e.segment === segB
            let attached = body(of: e.segment).map { !$0.landed } ?? false
            let name = isB ? (e.slot.ring ? "Booster ring engine \(e.id.split(separator: ".").last ?? "")" : "Booster centre engine") : "Upper-stage RVac"
            var acts: [F9PartInfo.Action] = []
            if attached {
                acts.append(e.enabled ? .disable : .enable)
                if e.enabled && e.throttleLimit > e.sim.def.minThrottle + 1e-6 { acts.append(.lowerThrottle) }
                if e.enabled { acts.append(.closeValve) }
                acts.append(e.gimbalLocked ? .unlockGimbal : .lockGimbal)
            }
            var lim = e.throttleLimit < 1 ? String(format: " · limit %.0f%%", max(e.throttleLimit, e.sim.def.minThrottle) * 100) : ""
            lim += String(format: " · %.0f kN", e.sim.thrust / 1000) + (e.gimbalLocked ? " · gimbal locked" : "")
            out.append(F9PartInfo(id: e.id, kind: "engine", name: name, state: st + lim, enabled: e.enabled, actions: acts))
        }
        let bOn = boosterEngines.filter { $0.enabled }.count
        out.append(F9PartInfo(id: "booster.skirt", kind: "skirt", name: "Booster engine skirt (9 engines)",
                              state: "\(boosterEngines.filter { $0.running }.count) running · \(bOn) enabled", enabled: bOn > 0,
                              actions: (body(of: segB).map { !$0.landed } ?? false) ? [bOn > 0 ? .disable : .enable] : []))
        for t in thrusters {
            out.append(F9PartInfo(id: t.id, kind: "rcs", name: "RCS " + t.id, state: t.enabled ? (t.duty > 0 ? "firing" : "ready") : "valve closed",
                                  enabled: t.enabled, actions: t.enabled ? [.disable, .closeValve] : [.enable]))
        }
        for (seg, pre) in [(segB, "booster"), (segU, "upper")] {
            for ox in [true, false] {
                let mass = ox ? seg.lox : seg.ch4
                let venting = ox ? seg.loxVent : seg.ch4Vent
                let id = pre + (ox ? ".lox" : ".ch4")
                let name = (pre == "booster" ? "Booster " : "Upper-stage ") + (ox ? "LOX tank" : "CH4 tank")
                let st = String(format: "%.1f t%@", mass / 1000, venting ? " · VENTING" : "")
                out.append(F9PartInfo(id: id, kind: "tank", name: name, state: st, enabled: true,
                                      actions: venting ? [.closeValve] : (mass > 1 ? [.vent] : [])))
            }
        }
        out.append(F9PartInfo(id: "interstage", kind: "interstage", name: "Interstage (stage separation)",
                              state: bodyU == nil ? "attached" : "separated", enabled: true,
                              actions: (bodyU == nil && boosting) ? [.separate] : []))
        out.append(F9PartInfo(id: "fairing", kind: "fairing", name: "Payload fairing", state: fairing, enabled: true,
                              actions: fairing == "attached" ? [.separate] : []))
        out.append(F9PartInfo(id: "payload", kind: "payload", name: "Banana (5 t)", state: payloadSep ? "deployed" : "attached", enabled: true,
                              actions: canDeployPayload ? [.deploy] : []))
        return out
    }

    private var canDeployPayload: Bool {
        guard !payloadSep, fairing == "separated", seco != nil, let ub = bodyU else { return false }
        return ub.contains(segP)
    }

    /// Apply a player action to a part id. Returns false when the action is not available.
    @discardableResult
    func perform(_ action: F9PartInfo.Action, on id: String) -> Bool {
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
            let stepped: Double = ((e.throttleLimit - F9Tuning.throttleLimitStep) * 10).rounded() / 10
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
    private func tank(_ id: String) -> (seg: F9Segment, lox: Bool)? {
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

    /// Advance by `dt` real seconds (any size: runs fixed 50 Hz substeps).
    func advance(_ dt: Double) {
        accumulator += dt
        var n = 0
        while accumulator >= F9Flight.dt && n < 2000 {
            step()
            accumulator -= F9Flight.dt
            n += 1
        }
    }

    func step() {
        let dt = F9Flight.dt
        time += dt
        phaseT += dt
        if let tp = tPlus {
            var keep: [(Double, (F9Flight) -> Void)] = []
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
            let dm: Double = F9Tuning.ventRate * dt
            if seg.loxVent { seg.lox = max(0, seg.lox - dm); if seg.lox <= 0 { seg.loxVent = false } }
            if seg.ch4Vent { seg.ch4 = max(0, seg.ch4 - dm); if seg.ch4 <= 0 { seg.ch4Vent = false } }
        }
        for e in engines {
            if let b = body(of: e.segment) { e.sim.ambient = Atmosphere.sample(altitude: b.altitude) }
            e.sim.step(dt: dt)
        }
        for seg in [segB, segU] {
            var ox = 0.0, fu = 0.0
            for e in engines where e.segment === seg { ox += e.sim.oxFlow; fu += e.sim.fuelFlow }
            seg.lox = max(0, seg.lox - ox * dt)
            seg.ch4 = max(0, seg.ch4 - fu * dt)
        }
        for b in bodies { integrate(b, dt) }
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
            events.append(F9Event(time: time, tPlus: maxQT, kind: "maxQ", text: String(format: "Max-Q %.1f kPa at %.1f km", maxQ / 1000, maxQAlt / 1000)))
        }
        if (fairing == "separated" || fairing == "opening") && !payloadSep {
            let rho = Atmosphere.sample(altitude: b.altitude).density
            let v = simd_length(airVelocity(b))
            let sg = 1.7415e-4 * (rho / 0.02).squareRoot() * v * v * v
            let fmh = 0.5 * rho * v * v * v
            var flux = min(sg, fmh)
            if fairing == "opening" { flux *= 0.3 }
            heatPeakFlux = max(heatPeakFlux, flux)
            heatLoad += flux * F9Flight.dt
            let sigma = 5.670374e-8
            let t4 = heatSkinT * heatSkinT * heatSkinT * heatSkinT
            let net: Double = flux - 0.9 * sigma * t4 + 0.9 * sigma * 250.0 * 250.0 * 250.0 * 250.0
            heatSkinT += net / (950 * 3600 * 0.003) * F9Flight.dt       // banana peel: 3 mm, 950 kg/m³, cp 3600
            heatPeakSkinT = max(heatPeakSkinT, heatSkinT)
            if flux > F9Tuning.fmhLimit && !heatFlags.contains("FMH_LIMIT_EXCEEDED") { heatFlags.append("FMH_LIMIT_EXCEEDED") }
            if heatSkinT > 373 && !heatFlags.contains("PEEL_SCORCHED") { heatFlags.append("PEEL_SCORCHED"); event("payloadHeat", "Payload skin > 100 C") }
            if heatSkinT > 600 && !heatFlags.contains("PAYLOAD_CHARRED") { heatFlags.append("PAYLOAD_CHARRED"); event("payloadHeat", "Payload skin > 600 K") }
        }
    }

    /// Telemetry of a body (the active vehicle unless given).
    func snapshot(_ bIn: F9Body? = nil) -> F9Telemetry {
        let b = bIn ?? activeBody
        var t = F9Telemetry()
        t.phase = phase
        t.tPlus = tPlus
        t.stage = b.contains(segB) ? 1 : 2
        let comW = b.comWorld
        t.altitude = b.altitude
        t.speedInertial = simd_length(b.velocity)
        let vrel = airVelocity(b)
        t.speedRelative = simd_length(vrel)
        t.verticalSpeed = simd_dot(b.velocity, simd_normalize(comW))
        let pad0 = F9Frames.rotZ(F9Frames.earthRate * time, F9Frames.up0)
        t.downrange = F9Frames.earthRadius * acos(clampd(simd_dot(simd_normalize(comW), pad0), -1, 1))
        let ap = F9Frames.apsides(comW, b.velocity)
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
        t.relativeHumidity = F9Tuning.relativeHumidity(b.altitude)
        t.freestreamBody = -b.vRelBody
        t.freestreamPad = F9Frames.padVector(-vrel, time: time)
        t.boosterPropellant = segB.lox + segB.ch4
        t.upperPropellant = segU.lox + segU.ch4
        t.boosterN2 = segB.n2
        t.upperN2 = segU.n2
        t.targetAltitude = rT - F9Frames.earthRadius
        t.shortfall = shortfall
        t.fairing = fairing
        t.payloadPeakHeatFlux = heatPeakFlux
        t.payloadSkinK = heatSkinT
        t.payloadFlags = heatFlags
        if let p = ap.periapsis { t.orbitAchieved = p > 140_000 }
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
            let q = F9Frames.padOrientation(b.orientation, time: time)
            let p = F9Frames.padPosition(b.position, time: time)
            for s in b.segments {
                var off = s.offset
                var rot = s.rotation
                if fairing == "opening" && (s === segFp || s === segFm) {
                    let (hr, ht) = F9Flight.halfPose(side: s.spec.side, theta: fairingTheta, radius: fairingPlusSpec.radius)
                    off = s.offset + ht
                    rot = hr * s.rotation
                }
                out[s.name] = Pose(position: p + simd_act(q, off), orientation: q * rot)
            }
        }
        return out
    }

    /// Pad-frame CoM of the active vehicle (camera target).
    var activeCoMPad: DVec3 { F9Frames.padPosition(activeBody.comWorld, time: time) }

    var engineStates: [F9EngineState] {
        engines.map { e in
            F9EngineState(id: e.id, segment: e.segment.name, on: e.sim.combustion > 0.05, phase: e.sim.phase,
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
