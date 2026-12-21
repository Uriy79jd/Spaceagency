// FlightSim+Manual.swift — manual flight (Juno-style controls, ManualControl.swift): autopilot on/off hand-over,
// local frames + attitude angles (nose, prograde / retrograde, roll), staging by the player, manual engines,
// manual attitude with RCS authority and the translate + rotate RCS wrench allocation.
// Depends on: ManualInput / AttitudeAngles (ManualControl.swift), FlightSim+Attitude, FlightSim+Staging.
// FlightSim flies every craft: the TSR preset and builder crafts (naming history: docs/ARCHITECTURE.md).
// Moved verbatim from FlightSim.swift (organize pass); no behaviour change. Foundation + simd only.

import Foundation
import simd

// MARK: - manual flight (Juno-style controls; ManualControl.swift)
//
// Autopilot off: the player's throttle drives the current stage's engines, the steering rings set a target attitude
// the controller turns to and holds (gimbal while the engines fire with the RCS blending in to help turn; RCS +
// reaction torque with the engines off), STAGE separates / jettisons / deploys, RCS translation pushes along the
// body axes. Any player input hands off from the autopilot (GameEngine); engageAutopilot() picks the mission up from
// the current state. Not mirrored in tools/tsr_harness/tsr_model.py (the autopilot path is; manual never runs there).

extension FlightSim {
    /// True while the autopilot flies (no manual input, none pending for liftoff).
    var autopilotOn: Bool { manual == nil && !manualPending }

    /// Local horizon frame at an ECI position: up, north, east.
    static func localFrame(_ p: DVec3) -> (up: DVec3, north: DVec3, east: DVec3) {
        let up: DVec3 = simd_normalize(p)
        var east: DVec3 = simd_cross(DVec3(0, 0, 1), up)
        if simd_length(east) < 1e-9 { east = DVec3(0, 1, 0) }
        east = simd_normalize(east)
        let north: DVec3 = simd_cross(up, east)
        return (up, north, east)
    }

    /// Unit ECI direction of (pitch above the horizon, heading from north) at an ECI position.
    static func direction(_ a: AttitudeAngles, at p: DVec3) -> DVec3 {
        let f = localFrame(p)
        let pr: Double = a.pitchDeg * Double.pi / 180
        let hr: Double = a.headingDeg * Double.pi / 180
        let horiz: DVec3 = f.north * cos(hr) + f.east * sin(hr)
        let v: DVec3 = f.up * sin(pr) + horiz * cos(pr)
        return simd_normalize(v)
    }

    /// Pitch / heading of an ECI direction at an ECI position.
    static func angles(of d: DVec3, at p: DVec3) -> AttitudeAngles {
        let f = localFrame(p)
        let u: DVec3 = simd_normalize(d)
        let pitch: Double = asin(clampd(simd_dot(u, f.up), -1, 1)) * 180 / Double.pi
        var hdg: Double = atan2(simd_dot(u, f.east), simd_dot(u, f.north)) * 180 / Double.pi
        if hdg < 0 { hdg += 360 }
        return AttitudeAngles(pitchDeg: pitch, headingDeg: hdg)
    }

    /// The vehicle the player flies (stack, then the upper stage).
    var controlledBody: FlightBody { activeBody }

    /// Nose direction of the controlled vehicle.
    var noseAngles: AttitudeAngles {
        let b = controlledBody
        return FlightSim.angles(of: simd_act(b.orientation, DVec3(0, 1, 0)), at: b.comWorld)
    }

    /// Prograde of the controlled vehicle: air-relative below ManualTuning.surfaceFrameAltitude, orbital above.
    /// nil when it is (almost) not moving. Retrograde = the opposite direction.
    var prograde: (angles: AttitudeAngles, surface: Bool)? {
        let b = controlledBody
        let surface = b.altitude < ManualTuning.surfaceFrameAltitude
        let v: DVec3 = surface ? airVelocity(b) : b.velocity
        if simd_length(v) < 2 { return nil }
        return (FlightSim.angles(of: v, at: b.comWorld), surface)
    }

    static func retrograde(_ a: AttitudeAngles) -> AttitudeAngles {
        var h: Double = a.headingDeg + 180
        if h >= 360 { h -= 360 }
        return AttitudeAngles(pitchDeg: -a.pitchDeg, headingDeg: h)
    }

    /// Roll of body b about its nose from the autopilot's roll reference (degrees).
    func rollDeg(_ b: FlightBody) -> Double {
        let yw: DVec3 = simd_act(b.orientation, DVec3(0, 1, 0))
        let zw: DVec3 = simd_act(b.orientation, DVec3(0, 0, 1))
        let zref: DVec3 = -nHat
        var zt: DVec3 = zref - yw * simd_dot(zref, yw)
        if simd_length(zt) < 1e-6 { return 0 }
        zt = simd_normalize(zt)
        return atan2(simd_dot(simd_cross(zt, zw), yw), simd_dot(zt, zw)) * 180 / Double.pi
    }

    /// Is any engine of the controlled vehicle making thrust?
    var controlledThrusting: Bool {
        let b = controlledBody
        return engines.contains { b.contains($0.segment) && $0.sim.thrust > 0 }
    }

    /// Engines the throttle drives: the booster while stacked, the upper stage after separation.
    private var stageSegment: FlightSegment { bodyU == nil ? segB : segU }

    /// Player throttle as the engines see it (0…1, nil before any manual input).
    var stageThrottleCommand: Double {
        let seg = stageSegment
        let e = engines.first { $0.segment === seg && $0.enabled && ($0.sim.phase.isRunning || $0.sim.phase.isStarting) }
        return e?.sim.throttleCmd ?? 0
    }

    /// Autopilot toggle. Off: manual from now (or from liftoff when still on the pad). On: re-plan from here.
    func setAutopilot(_ on: Bool) {
        if on {
            if manual == nil && !manualPending { return }
            manualPending = false
            if manual != nil { engageAutopilot() }
            return
        }
        guard manual == nil else { return }
        if tLiftoff == nil { manualPending = true; return }
        takeManual()
    }

    /// Heading (deg from north) of the ascent's downrange direction at body b: along the ascent plane (nHat), the way
    /// the autopilot flies.
    func downrangeHeadingDeg(_ b: FlightBody) -> Double {
        let (_, thHat) = planeFrame(b.comWorld)
        return FlightSim.angles(of: thHat, at: b.comWorld).headingDeg
    }

    /// Hand the controls to the player, seeded from the current state (no jump in attitude or throttle).
    private func takeManual() {
        let b = controlledBody
        var m = ManualInput()
        let nose = noseAngles
        m.targetPitchDeg = nose.pitchDeg
        m.targetHeadingDeg = nose.headingDeg
        // straight up the nose has no real heading (atan2 of two tiny numbers): seed the target heading with the
        // ascent's downrange direction instead, so the first pitch-over goes downrange and the readout says so
        // (Camren 2026-12-21: "pitching downrange it interprets that I want to turn")
        if nose.pitchDeg > ManualTuning.verticalSeedPitchDeg {
            m.targetHeadingDeg = downrangeHeadingDeg(b)
        }
        m.targetRollDeg = rollDeg(b)
        let seg = stageSegment
        let run = engines.first { $0.segment === seg && $0.enabled && ($0.sim.phase.isRunning || $0.sim.phase.isStarting) }
        m.throttle = run.map { clampd($0.sim.throttleCmd, 0, 1) } ?? 0
        m.rcs = thrusters.contains { $0.enabled }
        manual = m
        manualPending = false
        if phase == "mecoCoast" && bodyU == nil { manualSepAt = time + max(0, 2.0 - phaseT) }
        enterPhase("manual")
        event("manual", "Autopilot off: manual control")
    }

    /// Autopilot back on: pick the mission up from the current state (booster ascent, staging, S2 burn / coast).
    private func engageAutopilot() {
        manual = nil
        for bd in bodies { bd.wheelActive = false; bd.wheelTorque = .zero }
        let b = controlledBody
        cmdDir = simd_act(b.orientation, DVec3(0, 1, 0))
        if bodyU == nil {
            if manualSepAt != nil || usable(segB, reserve: GuidanceTuning.mecoReserve) <= 0 {
                manualSepAt = nil
                for e in boosterEngines { e.sim.requestShutdown() }
                if meco == nil { meco = time; mecoInfo = snapshot(b) }
                enterPhase("mecoCoast")
            } else {
                for e in boosterEngines where e.enabled && !(e.sim.phase.isRunning || e.sim.phase.isStarting) {
                    e.sim.requestRelight()
                    apGraceUntil = time + 6
                }
                if b.altitude > GuidanceTuning.guidedAlt {
                    let (rhat, thHat) = planeFrame(b.comWorld)
                    gammaRef = atan2(simd_dot(b.velocity, rhat), simd_dot(b.velocity, thHat))
                    enterPhase("guidedAscent")
                } else {
                    enterPhase("gravityTurn")
                }
            }
            event("manual", "Autopilot on: booster ascent resumes from here")
            return
        }
        let rv = rvac
        let ap = OrbitFrames.apsides(b.comWorld, b.velocity)
        let tgtAlt: Double = rT - OrbitFrames.earthRadius
        // orbital mechanics hook (FlightSim+Maneuvers): a planned node is flown; beyond Earth's SOI the ascent
        // logic below does not apply, so hold attitude
        if !rv.sim.phase.isRunning, let mx = maneuver, mx.node.startTime > time + 1 {
            if seco == nil { seco = time }
            event("manual", "Autopilot on: flying the planned maneuver")
            _ = executeManeuver()
            return
        }
        if b.orbit.reference != .earth && !rv.sim.phase.isRunning {
            if seco == nil { seco = time }
            secoChecked = true
            enterPhase("done")
            event("manual", "Autopilot on: holding attitude")
            return
        }
        if rv.sim.phase.isRunning {
            if ses == nil { ses = time; sesInfo = snapshot(b) }
            pegInit()
            enterPhase("s2Burn")
            event("manual", "Autopilot on: second-stage guidance re-planned from here")
        } else if let peri = ap.periapsis, peri >= tgtAlt - GuidanceTuning.circTol {
            secoChecked = true
            if seco == nil { seco = time }
            enterPhase(payloadSep ? "done" : "secoCoast")
            event("manual", "Autopilot on: in orbit, holding attitude")
        } else if let apo = ap.apoapsis, apo >= tgtAlt - GuidanceTuning.circTol, rv.enabled, usable(segU, reserve: 0) > 0 {
            enterPhase("circCoast")
            event("manual", "Autopilot on: coast to apoapsis and circularize")
        } else if rv.enabled && usable(segU, reserve: 0) > 0 {
            apResumeS2 = true
            enterPhase("s2Coast")
            phaseT = 4.5
            event("manual", "Autopilot on: second-stage relight, guidance re-plans")
        } else {
            enterPhase("done")
            event("manual", "Autopilot on: no propellant left, holding attitude")
        }
    }

    /// STAGE: next event of the vehicle. On the pad = launch; stacked = MECO + separation; then the fairing, then the
    /// payload. Returns what happened ("launch", "stage", "fairing", "payload") or nil when nothing is left.
    @discardableResult
    func stage() -> String? {
        if phase == "idle" { launch(); return "launch" }
        guard tLiftoff != nil else { return nil }
        if bodyU == nil {
            if manualSepAt != nil { return nil }
            if manual == nil { return perform(.separate, on: "interstage") ? "stage" : nil }
            return manualStageSeparation() ? "stage" : nil
        }
        if fairing == "attached" { separateFairing(by: "player"); return "fairing" }
        if !payloadSep, fairing == "separated", let ub = bodyU, ub.contains(segP) {
            payloadSeparation()
            paySepT = time
            event("payloadSep", "Payload deployed (player)")
            if manual == nil { enterPhase("done") }
            return "payload"
        }
        return nil
    }

    /// Manual staging: MECO now, separation pushers after the tail-off (ManualTuning.stageSepDelay).
    func manualStageSeparation() -> Bool {
        guard bodyU == nil, manualSepAt == nil else { return false }
        for e in boosterEngines { e.sim.requestShutdown() }
        if meco == nil {
            meco = time
            mecoInfo = snapshot(bodies[0])
        }
        event("MECO", "MECO (player staging): booster engines shut down")
        manualSepAt = time + ManualTuning.stageSepDelay
        return true
    }

    /// Roll angle wrapped to −180…180°.
    static func wrapRollDeg(_ r: Double) -> Double {
        var x: Double = r.truncatingRemainder(dividingBy: 360)
        if x > 180 { x -= 360 }
        if x <= -180 { x += 360 }
        return x
    }

    /// One manual control step (replaces autopilot(dt) while the player flies).
    func manualControl(_ dt: Double) {
        if manual == nil { takeManual() }
        guard var m = manual else { return }
        // the stick moves the pitch / heading target
        if abs(m.stick.x) + abs(m.stick.y) > 0.001 {
            m.lock = .none
            let k: Double = ManualTuning.stickRateDeg * dt
            m.targetPitchDeg = clampd(m.targetPitchDeg + m.stick.x * k, -90, 90)
            var h: Double = m.targetHeadingDeg + m.stick.y * k
            h = h.truncatingRemainder(dividingBy: 360)
            if h < 0 { h += 360 }
            m.targetHeadingDeg = h
            manual = m
        }
        // roll arrows (Camren 2026-12-11: "holding the arrow will turn it, and letting go will automatically stabilize
        // itself"): while held the roll target rides a short lead ahead of the craft's actual roll (growing over
        // ManualTuning.rollRampTime, so the roll starts gently), and the craft rolls at its own capped rate — the target
        // never runs away from it. On release the target drops to where the roll naturally stops (current roll + the
        // braking distance at the planned deceleration), so it settles and holds without swinging back.
        if abs(m.stick.z) > 0.001 {
            let b = controlledBody
            m.rollRamp = min(1, m.rollRamp + dt / ManualTuning.rollRampTime)
            let lead: Double = ManualTuning.rollLeadMinDeg + (ManualTuning.rollLeadMaxDeg - ManualTuning.rollLeadMinDeg) * m.rollRamp
            m.targetRollDeg = FlightSim.wrapRollDeg(rollDeg(b) + clampd(m.stick.z, -1, 1) * lead)
            m.rollHeld = true
            manual = m
        } else if m.rollHeld {
            let b = controlledBody
            let w: Double = b.omega.y
            let a: Double = max(1e-4, min(manualAuthority(b, rcs: m.rcs).y, ManualTuning.maxAccel) * ManualTuning.brakeShare)
            let stopDeg: Double = (w * abs(w) / (2 * a)) * 180 / Double.pi
            m.targetRollDeg = FlightSim.wrapRollDeg(rollDeg(b) + clampd(stopDeg, -45, 45))
            m.rollHeld = false
            m.rollRamp = 0
            manual = m
        }
        if m.lock != .none, let pg = prograde {
            let a: AttitudeAngles = m.lock == .prograde ? pg.angles : FlightSim.retrograde(pg.angles)
            m.targetPitchDeg = a.pitchDeg
            m.targetHeadingDeg = a.headingDeg
            manual = m
        }
        if let ts = manualSepAt, time >= ts, bodyU == nil {
            manualSepAt = nil
            stageSeparation()
            sep = time
            event("stageSep", "Stage separation (player)")
        }
        let b = controlledBody
        manualEngines(m)
        let rv = rvac
        if bodyU != nil && ses == nil && rv.sim.phase == .mainIgnition {
            ses = time
            sesInfo = snapshot(b)
            event("SES", "Second-stage engine start")
        }
        // (propulsion round: a start held by the ullage interlock counts as starting, so the ullage RCS settles it)
        let starting = engines.contains { b.contains($0.segment) && $0.segment === stageSegment
            && (($0.sim.phase.isStarting && !$0.sim.phase.isRunning) || $0.sim.startPending) }
        manualAttitude(b, m, dt, ullage: starting && bodyU != nil)
    }

    /// Throttle → the current stage's engines: 0 shuts them down, above 0 runs (relighting when needed), out of
    /// propellant shuts them down. Extra upper-stage engines follow the lead one (syncUpperEngines).
    private func manualEngines(_ m: ManualInput) {
        let seg = stageSegment
        let thr: Double = clampd(m.throttle, 0, 1)
        let fuel: Bool = usable(seg, reserve: 0) > 0
        let upperClear: Bool = seg !== segU || time - (sep ?? -1e9) >= ManualTuning.upperLightDelay
        for e in engines where e.segment === seg && e.enabled {
            if seg === segU && e !== rvac { continue }
            if thr <= 0.001 || !fuel {
                if e.sim.phase.isRunning || e.sim.phase.isStarting { e.sim.requestShutdown() }
                continue
            }
            e.sim.throttleCmd = max(thr, e.sim.def.minThrottle)
            let off = e.sim.phase == .safed || e.sim.phase == .purge || e.sim.phase == .shutdown
            if off && upperClear { e.sim.requestRelight() }
        }
    }

    /// Angular acceleration (body x, y, z) the controller can count on: gimbal (engines firing), RCS (when on),
    /// reaction torque.
    private func manualAuthority(_ b: FlightBody, rcs: Bool, gimbalLimit: Double = 1) -> DVec3 {
        var tq = DVec3.zero
        let com = b.com
        for e in engines where b.contains(e.segment) && e.running {
            let p: DVec3 = e.segment.toBody(e.slot.pivot) - com
            let arm: Double = abs(p.y)
            let side: Double = e.sim.thrust * sin(e.sim.gimbal.maxAngle * gimbalLimit) * arm
            tq += DVec3(side, 0, side)
        }
        let I: DVec3 = simd_max(b.inertia, DVec3(repeating: 1))
        var a: DVec3 = tq / I
        if rcs { a += rcsAngularAuthority(b) }
        a += DVec3(repeating: ManualTuning.wheelAccel)
        return simd_max(a, DVec3(repeating: 1e-4))
    }

    /// Turn to the target attitude and hold it: rate command (braking curve from the available authority) → angular
    /// acceleration → torque, split gimbal / RCS / reaction torque.
    private func manualAttitude(_ b: FlightBody, _ m: ManualInput, _ dt: Double, ullage: Bool) {
        let tgt = AttitudeAngles(pitchDeg: m.targetPitchDeg, headingDeg: m.targetHeadingDeg)
        let d: DVec3 = FlightSim.direction(tgt, at: b.comWorld)
        cmdDir = d
        let yw: DVec3 = simd_act(b.orientation, DVec3(0, 1, 0))
        let e: DVec3 = simd_cross(yw, d)
        let sn: Double = simd_length(e)
        let c: Double = simd_dot(yw, d)
        let ang: Double = atan2(sn, c)
        var ew = DVec3.zero
        if sn >= 1e-9 {
            ew = e * (ang / sn)
        } else if c < 0 {
            ew = simd_act(b.orientation, DVec3(1, 0, 0)) * Double.pi
        }
        let eb: DVec3 = simd_act(b.orientation.inverse, ew)
        var rollErr: Double = (m.targetRollDeg - rollDeg(b)) * Double.pi / 180
        if rollErr > Double.pi { rollErr -= 2 * Double.pi }
        if rollErr < -Double.pi { rollErr += 2 * Double.pi }
        // in thick air the turn is gentler (structural load relief, FlightSim+Structure): rate and angular
        // acceleration caps blend to the in-air values with q — a hard pitch still raises the angle of attack and
        // can overstress the stack, but through the aero loads, not a gimbal slam
        let airK: Double = smoothstepd(2_000, 15_000, b.dynamicPressure)
        // engines off the turn runs on cold gas: a gentler rate cap (the gas a turn costs grows with its peak rate)
        let coldGas: Bool = !engines.contains { b.contains($0.segment) && $0.running && $0.sim.thrust > 0 }
        // small turns gentle, big turns (a flip) fast: the caps grow with the size of the turn
        let bigK: Double = smoothstepd(ManualTuning.bigTurnFrom, ManualTuning.bigTurnFull, ang)
        let rateSmall: Double = coldGas ? ManualTuning.maxRateRCS : ManualTuning.maxRate
        let rateBig: Double = coldGas ? ManualTuning.maxRateRCSBig : ManualTuning.maxRateBig
        let rate0: Double = rateSmall + (rateBig - rateSmall) * bigK
        let maxRate: Double = rate0 + (ManualTuning.maxRateAir - rate0) * airK
        // gimbal shaping (Ren 2026-12-08: "gimbal very weird in manual, too much"): the bells deflect in proportion to
        // the stick (a ring drag counts as the stick it would take), less in thick air, at a command slew well under
        // the actuator's, low-passed — and every pitch / yaw demand stays inside the structural turn budget
        let stickMag: Double = min(1, max(abs(m.stick.x), abs(m.stick.y)))
        let ask: Double = max(stickMag, min(1, ang / ManualTuning.gimbalFullErr))
        let gLimit: Double = (ManualTuning.gimbalHold + (1 - ManualTuning.gimbalHold) * ask) * (1 - ManualTuning.gimbalAirCut * airK)
        let authFull = manualAuthority(b, rcs: m.rcs, gimbalLimit: gLimit)
        let authAir: DVec3 = simd_min(authFull, DVec3(repeating: ManualTuning.maxAccelAir))
        let authQ: DVec3 = authFull + (authAir - authFull) * airK
        let lim: DVec3 = structuralAlphaLimit(b)
        // handling cap: the bells + actuators lag ~0.3 s, so a stack asked for 0.2 rad/s² overshot its rate cap by 40 %
        let capA: Double = ManualTuning.maxAccel + (ManualTuning.maxAccelBig - ManualTuning.maxAccel) * bigK * (1 - airK)
        let auth = DVec3(min(authQ.x, lim.x, capA), min(authQ.y, capA), min(authQ.z, lim.z, capA))
        func rateCmd(_ ei: Double, _ ai: Double) -> Double {
            let brake: Double = (2 * ManualTuning.brakeShare * ai * abs(ei)).squareRoot()
            let mag: Double = min(maxRate, min(brake, ManualTuning.settleGain * abs(ei)))
            return ei < 0 ? -mag : mag
        }
        var wc = DVec3(rateCmd(eb.x, auth.x), rateCmd(rollErr, auth.y), rateCmd(eb.z, auth.z))
        // the pitch / yaw rate cap holds for the turn as a whole (per axis it let a diagonal turn reach √2 × the cap)
        let wpy: Double = (wc.x * wc.x + wc.z * wc.z).squareRoot()
        if wpy > maxRate { wc.x *= maxRate / wpy; wc.z *= maxRate / wpy }
        let g: Double = ManualTuning.rateGain
        let ax: Double = clampd((wc.x - b.omega.x) * g, -auth.x, auth.x)
        let ay: Double = clampd((wc.y - b.omega.y) * g, -auth.y, auth.y)
        let az: Double = clampd((wc.z - b.omega.z) * g, -auth.z, auth.z)
        // the riding slosh masses make the structure turn faster than I·α predicts (FlightSim+Propulsion): ask less
        let ks: DVec3 = sloshInertiaScale(b, inertia: b.inertia, com: b.com)
        let tauA: DVec3 = b.inertiaTensor.apply(DVec3(ax, ay, az)) / ks
        let tau: DVec3 = tauA + simd_cross(b.omega, b.inertiaTensor.apply(b.omega)) - b.aeroTorque
        // engines firing: gimbal steers, the RCS takes a share of the pitch / yaw turn torque while turning
        let firing = engines.contains { b.contains($0.segment) && $0.running && $0.sim.thrust > 0 }
        var tauRCS = DVec3.zero
        var tauG: DVec3 = tau
        let rcsOn: Bool = m.rcs && rcsAvailable(b)
        // …and only where the thrusters matter: next to a big stack's gimbal they would just empty the tank
        let gimbalAuth: DVec3 = manualAuthority(b, rcs: false, gimbalLimit: gLimit)
        let rcsAuth: DVec3 = rcsOn ? rcsAngularAuthority(b) : .zero
        let worthIt: Bool = rcsAuth.x + rcsAuth.z > ManualTuning.rcsAssistMinShare * (gimbalAuth.x + gimbalAuth.z)
        if firing && rcsOn && worthIt && ang > ManualTuning.rcsAssistAngle {
            // the RCS takes its share only up to what it can give (a 2 kN port on a 1 600 t stack is a whisper):
            // the gimbal is never asked to leave torque on the table for thrusters that cannot deliver it
            let cap: DVec3 = rcsAngularAuthority(b) * b.inertia
            let want: DVec3 = DVec3(tau.x, 0, tau.z) * ManualTuning.rcsAssist
            let share = DVec3(clampd(want.x, -cap.x, cap.x), 0, clampd(want.z, -cap.z, cap.z))
            tauRCS = share
            tauG = tau - share
        }
        let slewG: Double = ManualTuning.gimbalSlewShare * (engines.first { b.contains($0.segment) && $0.running }?.sim.gimbal.maxRate ?? 0.3)
        let remG: DVec3 = allocateGimbal(b, tauG, limit: gLimit, slew: slewG, lag: ManualTuning.gimbalLag)
        let rem: DVec3 = remG + tauRCS
        // RCS first (Ren 2026-12-08 "RCS still does not work": the fuel-free reaction torque used to take the torque
        // before the thrusters, so with the old 0.02 rad/s² it did every turn and the RCS toggle changed nothing),
        // then a small reaction-torque trim for what is left
        var left: DVec3 = rem
        var tr: DVec3 = simd_clamp(m.translate, DVec3(repeating: -1), DVec3(repeating: 1))
        if ullage { tr.y = max(tr.y, 1) }
        if rcsOn {
            // engines firing on a stack the RCS cannot really turn: the thrusters only roll (a single engine has no
            // roll authority) and translate; pitch / yaw stays with the gimbal instead of emptying the RCS tank
            var req: DVec3 = rem
            if firing && !worthIt { req.x = 0; req.z = 0 }
            if !firing && simd_length(tr) < 0.01 {
                // engines off, no translation: fire only the ports that turn the right way (the booster's fuel-lean
                // allocator). The force-free NNLS fought its own side force with opposing ports and spent ~4× the gas
                left = rem - allocateRCSDirect(b, req)
            } else {
                left = rem - allocateRCSWrench(b, req, translate: tr)
            }
        } else {
            for t in thrusters where b.contains(t.segment) { t.duty = 0 }
        }
        let wl: DVec3 = b.inertia * ManualTuning.wheelAccel
        let wheel = DVec3(clampd(left.x, -wl.x, wl.x), clampd(left.y, -wl.y, wl.y), clampd(left.z, -wl.z, wl.z))
        b.wheelTorque = wheel
        b.wheelActive = true
    }

    /// Cold-gas RCS for a wanted torque AND a wanted body force (translation; −1…1 per axis of
    /// ManualTuning.translateShare × the summed thrust): the same projected-gradient NNLS as allocateRCS with the force
    /// target instead of zero. Manual flight only.
    /// Returns the torque the chosen duties give (the caller hands the rest to the reaction-torque trim).
    @discardableResult
    private func allocateRCSWrench(_ b: FlightBody, _ tau: DVec3, translate: DVec3) -> DVec3 {
        let ths = thrusters.filter { b.contains($0.segment) }
        let act = ths.filter { $0.enabled && rcsGas(for: $0) > 0.1 }
        for t in ths where !act.contains(where: { $0 === t }) { t.duty = 0 }
        if act.isEmpty { return .zero }
        let com = b.com
        var tq: [DVec3] = [], fv: [DVec3] = [], fm: [Double] = []
        var auth = 0.0, fsum = 0.0
        for t in act {
            let f: DVec3 = t.segment.vecToBody(-t.spec.exhaust)
            let p: DVec3 = t.segment.toBody(t.spec.position)
            let tj: DVec3 = simd_cross(p - com, f)
            tq.append(tj); fv.append(f); fm.append(t.spec.force)
            auth += simd_length(tj) * t.spec.force
            fsum += t.spec.force
        }
        let n = act.count
        let fWant: DVec3 = translate * (fsum * ManualTuning.translateShare)
        var u = [Double](repeating: 0, count: n)
        let tn = simd_length(tau)
        let wantForce = simd_length(translate) > 0.01
        let solved = wantForce || tn > GuidanceTuning.rcsDeadband * auth / Double(n)
        if solved {
            let w2: Double = GuidanceTuning.rcsForceWeight * GuidanceTuning.rcsForceWeight
            var Lc = 0.0
            for j in 0..<n { Lc += fm[j] * fm[j] * (simd_dot(tq[j], tq[j]) + w2 * simd_dot(fv[j], fv[j])) }
            let stepSize: Double = 1.0 / max(Lc, 1e-9)
            for j in 0..<n { u[j] = act[j].warm }
            for _ in 0..<GuidanceTuning.rcsIters {
                var res: DVec3 = -tau
                var resf: DVec3 = -fWant
                for j in 0..<n {
                    res += tq[j] * (u[j] * fm[j])
                    resf += fv[j] * (u[j] * fm[j])
                }
                for j in 0..<n {
                    let g: Double = fm[j] * (simd_dot(tq[j], res) + w2 * simd_dot(fv[j], resf))
                    u[j] = clampd(u[j] - stepSize * g * 1.8, 0, 1)
                }
            }
        }
        var got = DVec3.zero
        for j in 0..<n {
            var v: Double = solved ? u[j] : 0
            act[j].warm = v
            if v < 0.02 { v = 0 }
            act[j].duty = v
            got += tq[j] * (v * fm[j])
        }
        return got
    }
}
