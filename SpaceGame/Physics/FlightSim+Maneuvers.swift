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
    /// Phase the autopilot returns to when the burn (and its follow-ups) are done.
    var returnPhase = "done"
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
        return ManeuverContext(r: b.orbit.relPosition, v: b.orbit.relVelocity, time: time, body: ref.body,
                               vehicle: burnVehicle(b), maxAccel: GuidanceTuning.aMaxUpper * Atmosphere.g0,
                               minLead: 30)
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
        }
        switch res {
        case .success(let n):
            if phase == "nodeCoast" { finishManeuverPhase() }
            let avail: Double = ctx.vehicle.deltaVAvailable
            var exec = ManeuverExecution(node: n)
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
            let ullage: Bool = time >= tIgn - OrbitTuning.ullageWindow
            attitudeControl(b, mx.direction, dt, ullage: ullage)
            if time >= tIgn && !lead.isEmpty {
                for e in lead {
                    e.sim.throttleCmd = max(mx.node.throttle, e.sim.def.minThrottle)
                    if e.sim.phase == .safed || e.sim.phase == .purge || e.sim.phase == .shutdown { e.sim.requestRelight() }
                }
                mx.ignited = true
                mx.burnStart = time
                mx.initialDirection = mx.direction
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
        // nodeBurn: closed loop on the velocity to be gained
        let vg = mx.node.goal.velocityToGain(r, v, mu: mu)
        let g: Double = simd_length(vg)
        var thrust = 0.0
        for e in engines where b.contains(e.segment) { thrust += e.sim.thrust }
        let running: Bool = lead.contains { $0.sim.phase.isRunning }
        let aNow: Double = thrust / max(b.mass, 1)
        let full: BurnVehicle = burnVehicle(b)
        let aPlan: Double = full.thrust * mx.node.throttle / max(b.mass, 1)
        let tLeft: Double = g / max(aPlan, 1e-3)
        if tLeft > 1.0 && g > 1e-3 { mx.direction = vg / g }
        for e in lead {
            let fine: Bool = tLeft < OrbitTuning.fineWindow
            let cmd: Double = fine ? e.sim.def.minThrottle : mx.node.throttle
            e.sim.throttleCmd = max(cmd, e.sim.def.minThrottle)
        }
        attitudeControl(b, mx.direction, dt, ullage: !running)
        let since: Double = time - (mx.burnStart ?? time)
        let passed: Bool = simd_dot(vg, mx.initialDirection) <= 0
        let done: Bool = running && (passed || g <= aNow * GuidanceTuning.secoTail)
        let fuel: Bool = full.propellant > 0
        let dead: Bool = since > 8 && !running
        maneuver = mx
        if done || !fuel || dead {
            for e in lead { e.sim.requestShutdown() }
            let what: String = done ? "complete" : (fuel ? "engine did not run" : "propellant depleted")
            event("burn", mx.node.kind.title + String(format: " %@: %.1f m/s left", what, g))
            if done, let fu = mx.node.followUp {
                planFollowUp(fu, previous: mx)
            } else {
                maneuver = nil
                finishManeuverPhase()
            }
        }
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
