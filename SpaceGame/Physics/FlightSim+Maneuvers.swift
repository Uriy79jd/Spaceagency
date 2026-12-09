// FlightSim+Maneuvers.swift — maneuver nodes on the flight sim: the player / autopilot API (plan, execute, cancel),
// the planner context for the controlled vehicle (any craft, any stage: BurnVehicle from its own engines), and the
// autopilot phases that fly a node — "nodeCoast" (turn to the burn attitude, ullage, ignite half the Δv before the
// node) and "nodeBurn" (closed-loop velocity-to-be-gained steering, fine throttle at the end, cut-off, follow-up).
// Depends on: ManeuverPlanner / SOI / OrbitalElements (Physics/Orbit), FlightSim+Orbit (burnVehicle, burnEngines),
// FlightSim+Attitude (attitudeControl), GuidanceTuning (aMaxUpper, secoTail). Foundation + simd only.
// Not run by the TSR harness cases (the default mission never plans a node); orbit tests in tools/tsr_harness.

import Foundation
import simd

/// What the player (or a script) can ask the planner for.
enum ManeuverRequest: Equatable {
    case circularize(Apsis)
    case orbitChange(apoapsisAlt: Double, periapsisAlt: Double)       // Hohmann when equal
    case planeChange(inclinationDeg: Double, circularize: Bool)
    case matchMoonPlane
    case moonTransfer(periseleneAlt: Double)
    case moonCorrection(periseleneAlt: Double)
}

/// The planned node and how far its execution has got.
struct ManeuverExecution: Equatable {
    var node: ManeuverNode
    /// The autopilot flies it (false: shown for a manual burn only).
    var armed = false
    var ignited = false
    var burnStart: Double? = nil
    /// Burn attitude (ECI unit) — refreshed while coasting, steered while burning.
    var direction = DVec3(0, 1, 0)
    var initialDirection = DVec3(0, 1, 0)
    var lastRefresh = -1e9
    /// Δv delivered so far by the engines / RCS (ECI, sensed acceleration integrated) — fixed-impulse burns.
    var delivered = DVec3.zero
    /// Phase the autopilot returns to when the burn (and its follow-ups) are done.
    var returnPhase = "done"
    /// What the player asked for (re-planned from it when a tumble makes the vehicle miss the window; nil: follow-up).
    var request: ManeuverRequest? = nil
    /// The coast has started turning to the burn attitude (no more on-rails warp until the burn: rails freezes
    /// the attitude and would stall the turn).
    var turnLatched = false
    /// Ignited off the burn attitude (no RCS gas to point): minimum throttle on the gimbal until aligned.
    var degraded = false
}

extension FlightSim {

    /// A node can be planned: the controlled vehicle is flying free (above the atmosphere on Earth) and the
    /// autopilot is not in the middle of the ascent.
    var canPlanManeuver: Bool {
        guard tLiftoff != nil else { return false }
        let b = controlledBody
        if b.landed || b.held || b.orbit.surfaceContact { return false }
        let ascent = ["prelaunch", "vertical", "pitchKick", "gravityTurn", "guidedAscent", "mecoCoast", "s2Coast", "s2Burn", "circCoast", "circBurn"]
        if manual == nil && ascent.contains(phase) { return false }
        if phase == "nodeBurn" { return false }
        if b.orbit.reference == .earth && b.altitude < CelestialBody.earth.atmosphereTop * 0.7 { return false }
        return true
    }

    /// Planner context for the controlled vehicle (state relative to its reference body).
    func maneuverContext() -> ManeuverContext {
        let b = controlledBody
        if !b.orbit.assigned { updateOrbit(b) }
        let ref = b.orbit.reference
        let veh = burnVehicle(b)
        var minThr = 1.0
        for e in burnEngines(b) { minThr = min(minThr, e.sim.def.minThrottle) }
        let minImpulse: Double = veh.thrust * minThr * OrbitTuning.impulseBitTime / max(b.mass, 1)
        return ManeuverContext(r: b.orbit.relPosition, v: b.orbit.relVelocity, time: time, body: ref.body,
                               vehicle: veh, maxAccel: GuidanceTuning.aMaxUpper * Atmosphere.g0,
                               minLead: 30, minImpulse: minImpulse)
    }

    /// Plan a node (replaces any planned one; does not start it). The result explains a refusal.
    @discardableResult
    func planManeuver(_ req: ManeuverRequest) -> Result<ManeuverNode, ManeuverFailure> {
        guard canPlanManeuver else { return .failure(ManeuverFailure(reason: "Reach orbit first")) }
        let ctx = maneuverContext()
        let res: Result<ManeuverNode, ManeuverFailure>
        switch req {
        case .circularize(let at):
            res = ManeuverPlanner.circularize(ctx, at: at)
        case .orbitChange(let ap, let pe):
            res = ManeuverPlanner.orbitChange(ctx, apoapsisAlt: ap, periapsisAlt: pe)
        case .planeChange(let inc, let circ):
            res = ManeuverPlanner.planeChange(ctx, inclination: inc * Double.pi / 180, circularize: circ)
        case .matchMoonPlane:
            res = ManeuverPlanner.matchPlane(ctx, normal: MoonEphemeris.normal)
        case .moonTransfer(let alt):
            res = ManeuverPlanner.moonTransfer(ctx, periseleneAlt: alt)
        case .moonCorrection(let alt):
            res = ManeuverPlanner.moonCorrection(ctx, periseleneAlt: alt)
        }
        switch res {
        case .success(let n):
            if phase == "nodeCoast" { finishManeuverPhase() }
            burnBlocker = ""
            let avail: Double = ctx.vehicle.deltaVAvailable
            var exec = ManeuverExecution(node: n)
            exec.request = req
            exec.direction = n.deltaVMagnitude > 1e-6 ? simd_normalize(n.deltaV) : simd_act(controlledBody.orientation, DVec3(0, 1, 0))
            maneuver = exec
            let short: String = n.totalDeltaV > avail ? String(format: " (only %.0f m/s in the stage)", avail) : ""
            event("maneuver", String(format: "%@ planned: %.1f m/s, burn %.0f s, node in %@%@", n.kind.title, n.totalDeltaV, n.burnTime,
                                     FlightSim.duration(n.time - time), short))
        case .failure(let f):
            event("maneuver", n0Title(req) + ": " + f.reason)
        }
        return res
    }

    private func n0Title(_ r: ManeuverRequest) -> String {
        switch r {
        case .circularize(let a): return a == .apoapsis ? ManeuverKind.circularizeAp.title : ManeuverKind.circularizePe.title
        case .orbitChange: return ManeuverKind.orbitChange.title
        case .planeChange(_, let c): return c ? ManeuverKind.planeCircularize.title : ManeuverKind.planeChange.title
        case .matchMoonPlane: return ManeuverKind.matchPlane.title
        case .moonTransfer: return ManeuverKind.moonTransfer.title
        case .moonCorrection: return ManeuverKind.moonCorrection.title
        }
    }

    /// Hand the planned node to the autopilot. Manual flight: the node stays as a target for the player's own burn
    /// (the HUD shows the Δv left) and the autopilot flies it once re-engaged.
    @discardableResult
    func executeManeuver() -> Bool {
        guard var mx = maneuver else { return false }
        if manual != nil || manualPending {
            event("maneuver", "Autopilot off: burn it yourself (Δv readout), or turn the autopilot on to fly it")
            return false
        }
        if mx.node.startTime < time - 1 {
            event("maneuver", "Burn window passed: plan again")
            maneuver = nil
            return false
        }
        mx.armed = true
        if phase != "nodeCoast" { mx.returnPhase = (phase == "secoCoast" && !payloadSep) ? "secoCoast" : "done" }
        maneuver = mx
        enterPhase("nodeCoast")
        event("maneuver", "Autopilot: coasting to the " + mx.node.kind.title.lowercased() + " node")
        return true
    }

    func cancelManeuver() {
        guard maneuver != nil else { return }
        let wasBurning = phase == "nodeBurn"
        maneuver = nil
        if wasBurning { for e in burnEngines(controlledBody) { e.sim.requestShutdown() } }
        if phase == "nodeCoast" || phase == "nodeBurn" { finishManeuverPhase() }
        event("maneuver", "Maneuver cancelled")
    }

    /// Leave the node phases for where the autopilot was before.
    func finishManeuverPhase() {
        let back: String = maneuver?.returnPhase ?? (payloadSep ? "done" : "secoCoast")
        if back == "secoCoast" { secoChecked = true }
        enterPhase(back)
    }

    // MARK: autopilot phases

    /// One autopilot step in "nodeCoast" / "nodeBurn".
    func maneuverStep(_ dt: Double) {
        let b = controlledBody
        guard var mx = maneuver else { finishManeuverPhase(); return }
        if b.landed || b.orbit.surfaceContact {
            for e in burnEngines(b) where e.sim.phase.isRunning || e.sim.phase.isStarting { e.sim.requestShutdown() }
            maneuver = nil
            event("maneuver", "Vehicle is down: maneuver cancelled")
            finishManeuverPhase()
            return
        }
        if !b.orbit.assigned { updateOrbit(b) }
        let mu: Double = b.orbit.reference.body.mu
        let r = b.orbit.relPosition, v = b.orbit.relVelocity
        let lead = burnEngines(b)
        if phase == "nodeCoast" {
            if time - mx.lastRefresh >= OrbitTuning.nodeRefresh {
                let s = Kepler.propagate(r, v, dt: max(mx.node.time - time, 0), mu: mu)
                let vg = mx.node.goal.velocityToGain(s.r, s.v, mu: mu)
                if simd_length(vg) > 1e-3 { mx.direction = simd_normalize(vg) }
                mx.lastRefresh = time
            }
            let tIgn: Double = mx.node.startTime - OrbitTuning.ignitionLead
            // a node within OrbitTuning.negligibleDeltaV is already met: no ignition (a main engine cannot deliver a
            // few dm/s anyway, and an off-axis flicker of RCS would cost more than it fixes)
            if mx.node.deltaVMagnitude < OrbitTuning.negligibleDeltaV && time >= tIgn {
                event("burn", mx.node.kind.title + String(format: ": %.2f m/s needed, within tolerance: no burn", mx.node.deltaVMagnitude))
                if let fu = mx.node.followUp { planFollowUp(fu, previous: mx) } else { maneuver = nil; finishManeuverPhase() }
                return
            }
            let ullage: Bool = time >= tIgn - OrbitTuning.ullageWindow
            if !mx.turnLatched && mx.node.startTime - time < nodeRailsMargin(mx) { mx.turnLatched = true }
            // detumble first: above detumbleRate only damp the rates (RCS; the PD toward the current nose is pure rate
            // damping), then turn. Engines off the coast controller (FlightSim.coastAttitude) shapes a slow fuel-lean
            // turn itself; otherwise the stiff PD gets a slew target just ahead of the nose.
            let rate: Double = simd_length(b.omega)
            let nose: DVec3 = simd_act(b.orientation, DVec3(0, 1, 0))
            let cosErr: Double = clampd(simd_dot(nose, mx.direction), -1, 1)
            let alignErr: Double = acos(cosErr)
            let coasting: Bool = b.dynamicPressure < GuidanceTuning.coastQMax && !enginesThrusting(b)
            if rate > OrbitTuning.detumbleRate {
                attitudeControl(b, nose, dt, ullage: false)
            } else {
                attitudeControl(b, coasting ? mx.direction : slewTarget(b, toward: mx.direction), dt, ullage: ullage)
            }
            let ready: Bool = alignErr < OrbitTuning.ignitionAlign && rate < OrbitTuning.ignitionRate
            // safety net: no cold gas left to point (or none on board) — ignite where the nose is and steer on the
            // gimbal at minimum throttle until aligned, rather than sit at the node forever
            let noGas: Bool = !rcsAvailable(b)
            if time >= tIgn && !ready && !lead.isEmpty && noGas && !mx.degraded {
                mx.degraded = true
                event("burn", mx.node.kind.title + String(format: ": no RCS gas to point — igniting %.0f° off the burn attitude, steering on the gimbal", alignErr * 180 / Double.pi))
            }
            if time >= tIgn && !ready && !lead.isEmpty && !mx.degraded && time > tIgn + OrbitTuning.ignitionSlip {
                // the window went by while the vehicle was still turning / tumbling: plan it again
                maneuver = nil
                if let req = mx.request {
                    event("replan", mx.node.kind.title + String(format: ": off the burn attitude at ignition (%.0f°, %.2f°/s), re-planning", alignErr * 180 / Double.pi, rate * 180 / Double.pi))
                    maneuver = mx
                    if case .success = planManeuver(req), executeManeuver() { return }
                    maneuver = nil
                } else {
                    event("replan", mx.node.kind.title + ": off the burn attitude at ignition, burn skipped: plan it again")
                }
                finishManeuverPhase()
                return
            }
            if time >= tIgn && (ready || mx.degraded) && !lead.isEmpty {
                for e in lead {
                    e.sim.throttleCmd = mx.degraded ? e.sim.def.minThrottle : max(mx.node.throttle, e.sim.def.minThrottle)
                    if e.sim.phase == .safed || e.sim.phase == .purge || e.sim.phase == .shutdown { e.sim.requestRelight() }
                }
                mx.ignited = true
                mx.burnStart = time
                mx.initialDirection = mx.direction
                if mx.node.goal.isPlaneOnly {
                    // hold the node's speeds through the burn (FlightSim+Maneuvers: plane change keeps the shape)
                    let sN = Kepler.propagate(r, v, dt: max(mx.node.time - time, 0), mu: mu)
                    let rl: Double = simd_length(sN.r)
                    let vrN: Double = simd_dot(sN.v, sN.r) / rl
                    let vhN: Double = simd_length(sN.v - sN.r * (vrN / rl))
                    mx.node.goal.radialSpeed = vrN
                    mx.node.goal.horizontalSpeed = vhN
                }
                maneuver = mx
                enterPhase("nodeBurn")
                event("burn", mx.node.kind.title + String(format: ": ignition (%.1f m/s)", mx.node.deltaVMagnitude))
                return
            }
            if lead.isEmpty && time >= mx.node.startTime {
                event("maneuver", "No engine to burn with: maneuver cancelled")
                maneuver = nil
                finishManeuverPhase()
                return
            }
            maneuver = mx
            return
        }
        // nodeBurn: closed loop on the velocity to be gained (fixed impulses: open loop on the delivered Δv)
        mx.delivered += simd_act(b.orientation, b.nonGravAccelBody) * dt
        var vg = mx.node.goal.velocityToGain(r, v, mu: mu)
        if mx.node.goal.fixedDeltaV != nil { vg -= mx.delivered }
        let g: Double = simd_length(vg)
        var thrust = 0.0
        for e in engines where b.contains(e.segment) { thrust += e.sim.thrust }
        let running: Bool = lead.contains { $0.sim.phase.isRunning }
        let aNow: Double = thrust / max(b.mass, 1)
        let full: BurnVehicle = burnVehicle(b)
        let aPlan: Double = full.thrust * mx.node.throttle / max(b.mass, 1)
        let tLeft: Double = g / max(aPlan, 1e-3)
        if tLeft > 1.0 && g > 1e-3 { mx.direction = vg / g }
        // off the burn attitude (a degraded-pointing ignition, or a big steering change): minimum throttle while the
        // gimbal swings the nose round, so little Δv goes the wrong way
        let noseB: DVec3 = simd_act(b.orientation, DVec3(0, 1, 0))
        let offAxis: Bool = simd_dot(noseB, mx.direction) < cos(OrbitTuning.degradedAlign)
        for e in lead {
            let fine: Bool = tLeft < OrbitTuning.fineWindow
            let cmd: Double = (fine || offAxis) ? e.sim.def.minThrottle : mx.node.throttle
            e.sim.throttleCmd = max(cmd, e.sim.def.minThrottle)
        }
        attitudeControl(b, mx.direction, dt, ullage: !running, looseRoll: true)
        if running { burnBlocker = "" }
        let since: Double = time - (mx.burnStart ?? time)
        let passed: Bool = simd_dot(vg, mx.initialDirection) <= 0
        var done: Bool = running && (passed || g <= aNow * GuidanceTuning.secoTail || g < OrbitTuning.negligibleDeltaV)
        if running, let eT = mx.node.goal.targetEnergy(r, v, mu: mu) {
            // apsis-setting burns cut on energy (like SECO): the far apsis is what matters (TLI: Moon arrival)
            let rl: Double = simd_length(r)
            let vl: Double = simd_length(v)
            let eps: Double = simd_dot(v, v) / 2 - mu / rl
            let raising: Bool = mx.node.prograde >= 0
            let tail: Double = vl * aNow * GuidanceTuning.secoTail
            if raising ? (eps + tail >= eT) : (eps - tail <= eT) { done = true }
        }
        let fuel: Bool = full.propellant > 0
        // a start held for a propellant settle (RCS ullage, or the ullage-gas vent when the RCS is dry) is waited
        // for; only a start that is not coming at all ends the burn — and the HUD says why
        let pending: Bool = lead.contains { $0.sim.startPending || ($0.sim.phase.isStarting && !$0.sim.phase.isRunning) }
        let dead: Bool = !running && ((since > 8 && !pending) || since > OrbitTuning.settleWaitMax)
        maneuver = mx
        if dead {
            let gasLeft: Bool = rcsAvailable(b)
            let unsettled: Bool = lead.contains { $0.sim.startHolds > 0 } && ullageNeeded(b)
            if lead.allSatisfy({ !$0.enabled || $0.sim.phase == .failure }) {
                burnBlocker = "ENGINE FAILED: burn not possible"
            } else if unsettled {
                burnBlocker = gasLeft ? "PROPELLANT UNSETTLED: engine could not start" : "NO RCS GAS: can't settle propellant"
            } else {
                burnBlocker = "ENGINE DID NOT START"
            }
        }
        if done || !fuel || dead {
            for e in lead { e.sim.requestShutdown() }
            let what: String = done ? "complete" : (fuel ? "engine did not run (" + burnBlocker.lowercased() + ")" : "propellant depleted")
            event("burn", mx.node.kind.title + String(format: " %@: %.1f m/s left", what, g))
            if done, let fu = mx.node.followUp {
                planFollowUp(fu, previous: mx)
            } else {
                maneuver = nil
                finishManeuverPhase()
            }
        }
    }

    /// How long before a node's burn start the coast must stop warping on rails: OrbitTuning.railsNodeMargin plus
    /// the time the coast controller needs to turn to the burn attitude (bang-coast-bang at GuidanceTuning.coastRate
    /// on half the RCS authority, ×1.3) — rails freezes the attitude, so the turn has to happen before it.
    func nodeRailsMargin(_ mx: ManeuverExecution) -> Double {
        let base: Double = OrbitTuning.railsNodeMargin
        if mx.turnLatched { return Double.greatestFiniteMagnitude }
        let b = controlledBody
        if !rcsAvailable(b) { return base }
        let nose: DVec3 = simd_act(b.orientation, DVec3(0, 1, 0))
        let ang: Double = acos(clampd(simd_dot(nose, mx.direction), -1, 1))
        if ang < OrbitTuning.ignitionAlign { return base }
        let aR: DVec3 = rcsAngularAuthority(b)
        let a: Double = max(min(aR.x, aR.z) * GuidanceTuning.coastBrakeShare, 1e-5)
        let w: Double = min(GuidanceTuning.coastRate, (a * ang).squareRoot())
        let turn: Double = ang / w + w / a
        return base + min(turn * 1.3, 1800)
    }

    /// Gentle slew: the attitude controller is a stiff PD (ω_n 0.9 rad/s) that would empty a cold-gas budget on a
    /// big turn, so the coast commands a direction at most OrbitTuning.slewLead ahead of the nose along the great
    /// circle to the burn attitude; the vehicle then turns at ≈ ω_n · lead / 2ζ (~0.5°/s) and coasts between.
    func slewTarget(_ b: FlightBody, toward d: DVec3) -> DVec3 {
        let nose: DVec3 = simd_act(b.orientation, DVec3(0, 1, 0))
        let c: Double = clampd(simd_dot(nose, d), -1, 1)
        let ang: Double = acos(c)
        if ang <= OrbitTuning.slewLead { return d }
        var axis: DVec3 = simd_cross(nose, d)
        if simd_length(axis) < 1e-9 { axis = simd_cross(nose, abs(nose.x) < 0.9 ? DVec3(1, 0, 0) : DVec3(0, 1, 0)) }
        let q = simd_quatd(angle: OrbitTuning.slewLead, axis: simd_normalize(axis))
        return simd_act(q, nose)
    }

    /// After a burn with a follow-up (second Hohmann burn, circularize after a plane change): plan it at the new
    /// apsis and keep coasting.
    private func planFollowUp(_ fu: FollowUp, previous: ManeuverExecution) {
        let ctx = maneuverContext()
        let el = OrbitalElements.from(ctx.r, ctx.v, body: ctx.body)
        guard let tA = ManeuverPlanner.apsisTime(el, fu.at, now: time) else {
            event("maneuver", "Follow-up burn: no " + fu.at.rawValue + " ahead")
            maneuver = nil
            finishManeuverPhase()
            return
        }
        var n = ManeuverPlanner.node(fu.kind, ctx: ctx, at: tA, goal: fu.goal)
        if n.startTime < time + 5, let p = el.period { n = ManeuverPlanner.node(fu.kind, ctx: ctx, at: tA + p, goal: fu.goal) }
        var exec = ManeuverExecution(node: n)
        exec.armed = true
        exec.returnPhase = previous.returnPhase
        exec.direction = n.deltaVMagnitude > 1e-6 ? simd_normalize(n.deltaV) : previous.direction
        maneuver = exec
        enterPhase("nodeCoast")
        event("maneuver", String(format: "%@ planned: %.1f m/s at the %@, node in %@", n.kind.title, n.deltaVMagnitude, fu.at.rawValue,
                                 FlightSim.duration(n.time - time)))
    }

    /// "1 h 02 m", "3 m 20 s", "45 s".
    static func duration(_ s: Double) -> String {
        let t: Int = Int(max(s, 0).rounded())
        if t >= 86_400 { return String(format: "%dd %02dh", t / 86_400, (t % 86_400) / 3600) }
        if t >= 3600 { return String(format: "%dh %02dm", t / 3600, (t % 3600) / 60) }
        if t >= 60 { return String(format: "%dm %02ds", t / 60, t % 60) }
        return "\(t)s"
    }
}
