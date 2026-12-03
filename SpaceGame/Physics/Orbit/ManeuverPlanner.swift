// ManeuverPlanner.swift — stage-agnostic maneuver planning (pure functions, no FlightSim state): burn goals and their
// closed-loop velocity-to-be-gained, the rocket-equation burn time centred on the node, and the planners —
// circularize at Ap / Pe, two-burn orbit change (Hohmann; any target Ap / Pe), plane change at AN / DN (combined with
// circularization when that is cheaper), match a target plane, and a trans-lunar injection timed for a Moon encounter.
// Depends on: OrbitalElements (elements, Kepler), CelestialBody, SOI (encounter prediction). Foundation + simd only.
// Used by FlightSim+Maneuvers (autopilot execution) and, through FlightSim's API, the player (HUD readouts).
// Mirrored in tools/tsr_harness/orbit_model.py.

import Foundation
import simd

/// What a vehicle can do right now, for burn timing (any craft: the planner never asks which stage it is).
struct BurnVehicle: Equatable {
    var thrust: Double                          // N at the throttle the burn will use
    var exhaustVelocity: Double                 // m/s (Isp · g0), thrust-weighted over the burning engines
    var mass: Double                            // kg now
    var propellant: Double                      // kg usable by those engines

    /// Total Δv in the tanks (rocket equation).
    var deltaVAvailable: Double {
        guard exhaustVelocity > 0, mass > 0, propellant > 0 else { return 0 }
        let mf: Double = max(mass - propellant, 1e-6)
        return exhaustVelocity * log(mass / mf)
    }

    /// Burn time (s) for Δv at constant thrust: t = m0 ve / F · (1 − e^(−Δv/ve)). nil when there is no thrust.
    func burnTime(_ dv: Double) -> Double? {
        guard thrust > 0, exhaustVelocity > 0, mass > 0 else { return nil }
        let k: Double = 1 - exp(-abs(dv) / exhaustVelocity)
        return mass * exhaustVelocity / thrust * k
    }
}

/// Where a burn takes the orbit, as a closed-loop target (re-evaluated every step while burning).
struct BurnGoal: Equatable {
    /// Make the current point an apsis with the opposite apsis at this radius (m) — Hohmann legs, TLI.
    var oppositeApsis: Double? = nil
    /// Circular at the current radius (overrides oppositeApsis).
    var circular = false
    /// Rotate into the plane with this angular-momentum direction (unit, ECI), keeping the flight-path angle.
    var planeNormal: DVec3? = nil
    /// Rotate to this inclination (rad) at the current point (keeps the node when burning at AN / DN).
    var inclination: Double? = nil

    /// Velocity to be gained (m/s, ECI axes) from state (r, v) relative to the reference body of parameter μ.
    func velocityToGain(_ r: DVec3, _ v: DVec3, mu: Double) -> DVec3 {
        let rm: Double = simd_length(r)
        guard rm > 1 else { return .zero }
        let rHat: DVec3 = r / rm
        let vr: Double = simd_dot(v, rHat)
        let vhVec: DVec3 = v - rHat * vr
        let vh: Double = simd_length(vhVec)
        var d: DVec3 = vh > 1e-6 ? vhVec / vh : ManeuverPlanner.anyHorizontal(rHat)
        if let n = planeNormal {
            let c: DVec3 = simd_cross(n, rHat)
            let cl: Double = simd_length(c)
            if cl > 1e-9 { d = c / cl }
        } else if let inc = inclination {
            d = ManeuverPlanner.horizontalDirection(at: r, inclination: inc, near: d)
        }
        var target: DVec3
        if circular {
            target = d * (mu / rm).squareRoot()
        } else if let ro = oppositeApsis {
            let s: Double = max(2 / rm - 2 / (rm + max(ro, 1)), 0)
            target = d * (mu * s).squareRoot()
        } else {
            target = rHat * vr + d * vh
        }
        return target - v
    }
}

enum ManeuverKind: String, Equatable {
    case circularizeAp, circularizePe, orbitChange, orbitChange2, planeChange, planeCircularize, matchPlane, moonTransfer

    var title: String {
        switch self {
        case .circularizeAp: return "Circularize at Ap"
        case .circularizePe: return "Circularize at Pe"
        case .orbitChange: return "Transfer burn"
        case .orbitChange2: return "Transfer: second burn"
        case .planeChange: return "Plane change"
        case .planeCircularize: return "Plane change + circularize"
        case .matchPlane: return "Match plane"
        case .moonTransfer: return "Trans-lunar injection"
        }
    }
}

enum Apsis: String, Equatable { case apoapsis, periapsis }

/// A burn still to come after this one (the second Hohmann burn): planned for real when this one finishes.
struct FollowUp: Equatable {
    var kind: ManeuverKind
    var at: Apsis
    var goal: BurnGoal
}

/// One planned burn.
struct ManeuverNode: Equatable {
    var kind: ManeuverKind
    var reference: BodyID
    /// Sim time of the node (the burn is centred on it: half of the Δv before, half after).
    var time: Double
    var goal: BurnGoal
    /// Impulsive Δv at the node (ECI axes) and its prograde / normal / radial-out parts (m/s).
    var deltaV: DVec3
    var prograde: Double
    var normal: Double
    var radial: Double
    var burnTime: Double
    /// Ignition time = node − time to deliver half the Δv (rocket equation, not half the burn time).
    var startTime: Double
    /// Throttle the burn runs at (planned with it; ≤ 1, honours the acceleration cap).
    var throttle: Double
    /// Osculating elements right after an impulsive burn at the node.
    var after: OrbitalElements
    var followUp: FollowUp? = nil
    /// Total Δv including the follow-up burn (m/s).
    var totalDeltaV: Double
    /// Predicted SOI change after the burn (Moon encounter), when there is one.
    var encounter: SOI.Encounter? = nil
    var note: String = ""

    var deltaVMagnitude: Double { simd_length(deltaV) }
}

/// Why a plan could not be made (shown to the player).
struct ManeuverFailure: Error, Equatable { var reason: String }

/// Everything the planner needs: state relative to the reference body, the body, the time, the vehicle.
struct ManeuverContext {
    var r: DVec3
    var v: DVec3
    var time: Double
    var body: CelestialBody
    var vehicle: BurnVehicle
    /// Acceleration cap (m/s²) used to pick the throttle (0 = none).
    var maxAccel: Double = 0
    /// Minimum seconds from now to ignition (time to turn to the burn attitude and settle propellant).
    var minLead: Double = 30
}

enum ManeuverPlanner {

    // MARK: geometry helpers

    /// Some horizontal unit vector at a point (east, or x if at a pole).
    static func anyHorizontal(_ rHat: DVec3) -> DVec3 {
        let e: DVec3 = simd_cross(DVec3(0, 0, 1), rHat)
        let l: Double = simd_length(e)
        return l > 1e-9 ? e / l : DVec3(1, 0, 0)
    }

    /// Horizontal unit direction at r whose great circle has inclination `inc`, nearest to `near`. When |latitude|
    /// > inc no such plane passes through r: returns the minimum-inclination heading (due east / west).
    static func horizontalDirection(at r: DVec3, inclination inc: Double, near: DVec3) -> DVec3 {
        let up: DVec3 = simd_normalize(r)
        let east: DVec3 = anyHorizontal(up)
        let north: DVec3 = simd_cross(up, east)
        let cosLat: Double = max((1 - up.z * up.z).squareRoot(), 1e-9)
        let s: Double = clampd(cos(inc) / cosLat, -1, 1)          // sin(heading) for cos i = cos(lat) sin(ψ)
        let psi1: Double = asin(s)
        let psi2: Double = Double.pi - psi1
        let d1: DVec3 = north * cos(psi1) + east * sin(psi1)
        let d2: DVec3 = north * cos(psi2) + east * sin(psi2)
        return simd_dot(d1, near) >= simd_dot(d2, near) ? d1 : d2
    }

    /// Prograde / normal / radial-out unit vectors of a state.
    static func localFrame(_ r: DVec3, _ v: DVec3) -> (prograde: DVec3, normal: DVec3, radial: DVec3) {
        let vl: Double = simd_length(v)
        let pg: DVec3 = vl > 1e-9 ? v / vl : anyHorizontal(simd_normalize(r))
        let h: DVec3 = simd_cross(r, v)
        let hl: Double = simd_length(h)
        let nm: DVec3 = hl > 1e-9 ? h / hl : simd_cross(pg, simd_normalize(r))
        let rd: DVec3 = simd_cross(pg, nm)
        return (pg, nm, rd)
    }

    /// In-plane basis consistent with OrbitalElements' true anomaly: P (periapsis, or node / x when circular), Q.
    static func perifocal(_ r: DVec3, _ v: DVec3, mu: Double) -> (p: DVec3, q: DVec3, h: DVec3)? {
        let rm: Double = simd_length(r)
        let hv: DVec3 = simd_cross(r, v)
        let hl: Double = simd_length(hv)
        guard rm > 1, hl > 1e-9 * rm else { return nil }
        let hHat: DVec3 = hv / hl
        let v2: Double = simd_dot(v, v)
        let ev: DVec3 = (r * (v2 - mu / rm) - v * simd_dot(r, v)) / mu
        let e: Double = simd_length(ev)
        var pHat: DVec3
        if e >= 1e-9 {
            pHat = ev / e
        } else {
            let nv: DVec3 = simd_cross(DVec3(0, 0, 1), hv)
            let nl: Double = simd_length(nv)
            pHat = nl >= 1e-11 * hl ? nv / nl : DVec3(1, 0, 0)
        }
        return (pHat, simd_cross(hHat, pHat), hHat)
    }

    // MARK: nodes

    /// Node at sim time `tNode` for `goal`: propagate there, take the impulsive Δv, time the burn around it.
    static func node(_ kind: ManeuverKind, ctx: ManeuverContext, at tNode: Double, goal: BurnGoal,
                     followUp: FollowUp? = nil, followUpDV: Double = 0) -> ManeuverNode {
        let mu: Double = ctx.body.mu
        let s = Kepler.propagate(ctx.r, ctx.v, dt: tNode - ctx.time, mu: mu)
        let dv: DVec3 = goal.velocityToGain(s.r, s.v, mu: mu)
        let fr = localFrame(s.r, s.v)
        let mag: Double = simd_length(dv)
        var veh = ctx.vehicle
        var throttle = 1.0
        if ctx.maxAccel > 0 && veh.thrust > 0 {
            throttle = min(1, ctx.maxAccel * veh.mass / veh.thrust)
            veh.thrust *= throttle
        }
        let tb: Double = veh.burnTime(mag) ?? 0
        let tHalf: Double = veh.burnTime(mag / 2) ?? 0
        let after = OrbitalElements.from(s.r, s.v + dv, body: ctx.body)
        return ManeuverNode(kind: kind, reference: ctx.body.id, time: tNode, goal: goal, deltaV: dv,
                            prograde: simd_dot(dv, fr.prograde), normal: simd_dot(dv, fr.normal), radial: simd_dot(dv, fr.radial),
                            burnTime: tb, startTime: tNode - tHalf, throttle: throttle, after: after, followUp: followUp,
                            totalDeltaV: mag + followUpDV)
    }

    /// Earliest usable time ≥ now of an event recurring every `period` (nil = once), allowing for the lead.
    private static func usable(_ t: Double, period: Double?, ctx: ManeuverContext, dv: Double) -> Double {
        let tHalf: Double = ctx.vehicle.burnTime(dv / 2) ?? 0
        let earliest: Double = ctx.time + ctx.minLead + tHalf
        var tn = t
        if let p = period, p > 0 { while tn < earliest { tn += p } } else { tn = max(tn, earliest) }
        return tn
    }

    /// Time of the next apoapsis / periapsis (sim time), or nil when there is none ahead.
    static func apsisTime(_ el: OrbitalElements, _ at: Apsis, now: Double) -> Double? {
        switch at {
        case .apoapsis: return el.timeToApoapsis.map { now + $0 }
        case .periapsis: return el.timeToPeriapsis.map { now + $0 }
        }
    }

    // MARK: planners

    /// Circularize at the next apoapsis or periapsis. Works on open orbits at periapsis (capture). With `inclination`
    /// the burn also turns the plane there (combined burn).
    static func circularize(_ ctx: ManeuverContext, at: Apsis, inclination: Double? = nil) -> Result<ManeuverNode, ManeuverFailure> {
        let el = OrbitalElements.from(ctx.r, ctx.v, body: ctx.body)
        if el.eccentricity < 1e-4 && inclination == nil {
            return .failure(ManeuverFailure(reason: "Already circular"))
        }
        var tNode: Double
        if el.eccentricity < 1e-4 {
            tNode = ctx.time + ctx.minLead + 60
        } else {
            guard let t = apsisTime(el, at, now: ctx.time) else {
                return .failure(ManeuverFailure(reason: at == .apoapsis ? "No apoapsis: escape trajectory" : "Periapsis already passed"))
            }
            tNode = t
        }
        let goal = BurnGoal(circular: true, inclination: inclination)
        let first = node(at == .apoapsis ? .circularizeAp : .circularizePe, ctx: ctx, at: tNode, goal: goal)
        tNode = usable(tNode, period: el.period, ctx: ctx, dv: first.deltaVMagnitude)
        var n = node(at == .apoapsis ? .circularizeAp : .circularizePe, ctx: ctx, at: tNode, goal: goal)
        if n.after.periapsisAltitude < 0 { n.note = "Below the surface: this orbit would not clear the ground" }
        return .success(n)
    }

    /// Two-burn change to a target apoapsis / periapsis altitude (Hohmann transfer when both are equal): first burn at
    /// the periapsis (raising) or apoapsis (lowering) sets the far apsis; the follow-up at that apsis sets the other.
    static func orbitChange(_ ctx: ManeuverContext, apoapsisAlt: Double, periapsisAlt: Double) -> Result<ManeuverNode, ManeuverFailure> {
        let R: Double = ctx.body.radius
        let rA: Double = max(apoapsisAlt, periapsisAlt) + R
        let rP: Double = min(apoapsisAlt, periapsisAlt) + R
        guard rP > R else { return .failure(ManeuverFailure(reason: "Target periapsis is below the surface")) }
        let el = OrbitalElements.from(ctx.r, ctx.v, body: ctx.body)
        guard el.shape == .elliptic, let raNow = el.apoapsisRadius else {
            return .failure(ManeuverFailure(reason: "Needs a closed orbit first"))
        }
        let mu: Double = ctx.body.mu
        let circular: Bool = el.eccentricity < 2e-3
        let raising: Bool = el.periapsisRadius <= rA
        // first burn: at Pe → far apsis = rA (raising), or at Ap → far apsis = rP (lowering)
        let at: Apsis = raising ? .periapsis : .apoapsis
        let r1: Double = raising ? el.periapsisRadius : raNow
        let far: Double = raising ? rA : rP
        let other: Double = raising ? rP : rA
        var tNode: Double = circular ? ctx.time + ctx.minLead + 60 : (apsisTime(el, at, now: ctx.time) ?? ctx.time + ctx.minLead + 60)
        let goal1 = BurnGoal(oppositeApsis: far)
        // second burn at the far apsis: make it an apsis with the other one at `other` (circular when equal)
        let goal2: BurnGoal = abs(other - far) < 1 ? BurnGoal(circular: true) : BurnGoal(oppositeApsis: other)
        let vFar1: Double = (mu * max(2 / far - 2 / (far + r1), 0)).squareRoot()
        let vFar2: Double = (mu * max(2 / far - 2 / (far + other), 0)).squareRoot()
        let dv2: Double = abs(vFar2 - vFar1)
        let fAt: Apsis = raising ? .apoapsis : .periapsis
        let fu = FollowUp(kind: .orbitChange2, at: fAt, goal: goal2)
        let probe = node(.orbitChange, ctx: ctx, at: tNode, goal: goal1)
        tNode = usable(tNode, period: el.period, ctx: ctx, dv: probe.deltaVMagnitude)
        var n = node(.orbitChange, ctx: ctx, at: tNode, goal: goal1, followUp: fu, followUpDV: dv2)
        n.note = String(format: "Then %.0f m/s at the new %@", dv2, fAt == .apoapsis ? "apoapsis" : "periapsis")
        return .success(n)
    }

    /// Plane change to an inclination at the equatorial AN / DN (the cheaper one: farther out). With
    /// `circularize`, also compares one combined burn at apoapsis (circular + new plane) with the separate pair
    /// (plane change at the node, then circularize at Ap) and returns the cheaper.
    static func planeChange(_ ctx: ManeuverContext, inclination inc: Double, circularize: Bool = false) -> Result<ManeuverNode, ManeuverFailure> {
        let el = OrbitalElements.from(ctx.r, ctx.v, body: ctx.body)
        guard el.shape == .elliptic else { return .failure(ManeuverFailure(reason: "Needs a closed orbit first")) }
        let mu: Double = ctx.body.mu
        let goal = BurnGoal(inclination: inc)
        guard let pf = perifocal(ctx.r, ctx.v, mu: mu) else { return .failure(ManeuverFailure(reason: "No orbit plane")) }
        // the equatorial node line (ascending node direction); an equatorial orbit can turn anywhere
        let nv: DVec3 = simd_cross(DVec3(0, 0, 1), pf.h)
        let nl: Double = simd_length(nv)
        let plane: Result<ManeuverNode, ManeuverFailure>
        if nl < 1e-9 {
            plane = .success(node(.planeChange, ctx: ctx, at: ctx.time + ctx.minLead + 60, goal: goal))
        } else {
            plane = nodePair(.planeChange, ctx: ctx, el: el, line: nv / nl, pf: pf, goal: goal)
        }
        guard case .success(var pc) = plane else { return plane }
        if abs(el.inclination - inc) < 1e-5 && !circularize { return .failure(ManeuverFailure(reason: "Already at that inclination")) }
        if !circularize || el.eccentricity < 1e-3 { return .success(pc) }
        // combined at apoapsis vs plane change + circularize at apoapsis
        guard let tAp = apsisTime(el, .apoapsis, now: ctx.time), let ra = el.apoapsisRadius else { return .success(pc) }
        let va: Double = (mu * (2 / ra - 2 / (ra + el.periapsisRadius))).squareRoot()
        let circDV: Double = (mu / ra).squareRoot() - va
        let comb = node(.planeCircularize, ctx: ctx, at: tAp, goal: BurnGoal(circular: true, inclination: inc))
        let combT = usable(tAp, period: el.period, ctx: ctx, dv: comb.deltaVMagnitude)
        var combined = node(.planeCircularize, ctx: ctx, at: combT, goal: BurnGoal(circular: true, inclination: inc))
        let separate: Double = pc.deltaVMagnitude + abs(circDV)
        if combined.deltaVMagnitude < separate {
            combined.note = String(format: "Combined burn saves %.0f m/s over plane change + circularize", separate - combined.deltaVMagnitude)
            return .success(combined)
        }
        pc.followUp = FollowUp(kind: .circularizeAp, at: .apoapsis, goal: BurnGoal(circular: true))
        pc.totalDeltaV = separate
        pc.note = String(format: "Then circularize at Ap (%.0f m/s); cheaper than one combined burn", abs(circDV))
        return .success(pc)
    }

    /// Rotate into the plane with angular momentum along `normal` (e.g. the Moon's orbit plane) at the cheaper
    /// relative node.
    static func matchPlane(_ ctx: ManeuverContext, normal: DVec3) -> Result<ManeuverNode, ManeuverFailure> {
        let el = OrbitalElements.from(ctx.r, ctx.v, body: ctx.body)
        guard el.shape == .elliptic else { return .failure(ManeuverFailure(reason: "Needs a closed orbit first")) }
        guard let pf = perifocal(ctx.r, ctx.v, mu: ctx.body.mu) else { return .failure(ManeuverFailure(reason: "No orbit plane")) }
        let nT: DVec3 = simd_normalize(normal)
        let line: DVec3 = simd_cross(pf.h, nT)
        let ll: Double = simd_length(line)
        if ll < 1e-6 { return .failure(ManeuverFailure(reason: "Already in that plane")) }
        return nodePair(.matchPlane, ctx: ctx, el: el, line: line / ll, pf: pf, goal: BurnGoal(planeNormal: nT))
    }

    /// The cheaper of the two crossings of a node line (true anomalies ν and ν + π).
    private static func nodePair(_ kind: ManeuverKind, ctx: ManeuverContext, el: OrbitalElements, line: DVec3,
                                 pf: (p: DVec3, q: DVec3, h: DVec3), goal: BurnGoal) -> Result<ManeuverNode, ManeuverFailure> {
        let mu: Double = ctx.body.mu
        let nu1: Double = atan2(simd_dot(line, pf.q), simd_dot(line, pf.p))
        var best: ManeuverNode? = nil
        for nu in [nu1, nu1 + Double.pi] {
            var f: Double = nu.truncatingRemainder(dividingBy: 2 * Double.pi)
            if f < 0 { f += 2 * Double.pi }
            guard let dt = Kepler.timeToTrueAnomaly(el, f, mu: mu) else { continue }
            let probe = node(kind, ctx: ctx, at: ctx.time + dt, goal: goal)
            let tn = usable(ctx.time + dt, period: el.period, ctx: ctx, dv: probe.deltaVMagnitude)
            let n = node(kind, ctx: ctx, at: tn, goal: goal)
            if best == nil || n.deltaVMagnitude < best!.deltaVMagnitude - 0.5 ||
                (abs(n.deltaVMagnitude - best!.deltaVMagnitude) <= 0.5 && n.time < best!.time) { best = n }
        }
        guard var b = best else { return .failure(ManeuverFailure(reason: "No node ahead")) }
        if kind == .matchPlane {
            b.note = "At the relative node"
        } else {
            let atNode = Kepler.propagate(ctx.r, ctx.v, dt: b.time - ctx.time, mu: mu)
            b.note = atNode.v.z >= 0 ? "At the ascending node" : "At the descending node"
        }
        return .success(b)
    }

    /// Trans-lunar injection from an Earth parking orbit: a prograde burn raising the far apsis to the Moon, timed so
    /// the Moon is there on arrival, then refined on the predicted patched-conic encounter for a periselene altitude.
    static func moonTransfer(_ ctx: ManeuverContext, periseleneAlt: Double, searchWindow: Double = 2 * 86_400) -> Result<ManeuverNode, ManeuverFailure> {
        guard ctx.body.id == .earth else { return .failure(ManeuverFailure(reason: "Plan it from Earth orbit")) }
        let el = OrbitalElements.from(ctx.r, ctx.v, body: ctx.body)
        guard el.isClosedOrbit, let period = el.period, let ra0 = el.apoapsisRadius, ra0 < 50_000_000 else {
            return .failure(ManeuverFailure(reason: "Needs a parking orbit first"))
        }
        let mu: Double = ctx.body.mu
        // coarse: departure time minimising the distance between the transfer's far apsis and the Moon on arrival
        let t0: Double = ctx.time + ctx.minLead + 300
        let step: Double = max(20, period / 120)
        var bestT = t0, bestMiss = Double.infinity
        var t = t0
        while t < t0 + searchWindow {
            let s = Kepler.propagate(ctx.r, ctx.v, dt: t - ctx.time, mu: mu)
            let miss = transferMiss(s.r, departure: t, mu: mu)
            if miss.miss < bestMiss { bestMiss = miss.miss; bestT = t }
            t += step
        }
        // refine: scan ±1 step around the best on the real encounter (Moon-relative periapsis)
        let target: Double = CelestialBody.moon.radius + periseleneAlt
        var best: (t: Double, enc: SOI.Encounter, ra: Double, score: Double)? = nil
        var tr: Double = bestT - step
        let fine: Double = max(2, step / 60)
        while tr <= bestT + step {
            let s = Kepler.propagate(ctx.r, ctx.v, dt: tr - ctx.time, mu: mu)
            let m = transferMiss(s.r, departure: tr, mu: mu)
            let goal = BurnGoal(oppositeApsis: m.ra)
            let dv = goal.velocityToGain(s.r, s.v, mu: mu)
            if let enc = SOI.nextEncounter(r: s.r, v: s.v + dv, time: tr, reference: .earth, horizon: m.tof * 1.6) {
                let rp: Double = enc.elements.periapsisRadius
                var score: Double = abs(rp - target)
                if rp < CelestialBody.moon.radius + 20_000 { score += 1e9 }          // impact / too low: last resort
                if best == nil || score < best!.score { best = (tr, enc, m.ra, score) }
            }
            tr += fine
        }
        guard let b = best else {
            return .failure(ManeuverFailure(reason: String(format: "No Moon encounter found in the next %.0f h", searchWindow / 3600)))
        }
        let n0 = node(.moonTransfer, ctx: ctx, at: b.t, goal: BurnGoal(oppositeApsis: b.ra))
        guard n0.startTime >= ctx.time + 5 else { return .failure(ManeuverFailure(reason: "Too close to the window: plan again")) }
        var n = n0
        n.encounter = b.enc
        n.note = String(format: "Moon encounter in %.1f h, periselene %.0f km", (b.enc.time - b.t) / 3600, (b.enc.elements.periapsisRadius - CelestialBody.moon.radius) / 1000)
        return .success(n)
    }

    /// Far apsis radius aimed at the Moon on arrival (two passes on the time of flight) and the miss distance.
    private static func transferMiss(_ rd: DVec3, departure t: Double, mu: Double) -> (miss: Double, ra: Double, tof: Double) {
        let r1: Double = simd_length(rd)
        var ra: Double = MoonEphemeris.semiMajorAxis
        var tof = 0.0
        var mPos = DVec3.zero
        for _ in 0..<3 {
            let a: Double = (r1 + ra) / 2
            tof = Double.pi * (a * a * a / mu).squareRoot()
            mPos = MoonEphemeris.state(at: t + tof).position
            ra = simd_length(mPos)
        }
        let arrive: DVec3 = rd * (-ra / r1)
        return (simd_length(arrive - mPos), ra, tof)
    }
}
