// Orbital-mechanics checks for the TSR harness (called from main.swift): elements against analytic cases (circular,
// elliptical inclined, hyperbolic, parabolic, radial, suborbital), Kepler propagation round trips, planner Δv against
// closed forms, a Moon SOI crossing flown by the sim's own gravity + SOI code, and full-sim missions (insertion
// targets, Hohmann, plane change, TSR to lunar orbit with on-rails warp).
// The Python mirror (orbit_model.py `python3 orbit_model.py`) runs the same analytic cases and prints the same lines.
import Foundation
import simd

private var failures = 0
private func check(_ name: String, _ got: Double, _ want: Double, tol: Double) {
    let ok = abs(got - want) <= tol && got.isFinite
    if !ok { failures += 1 }
    print(String(format: "  %@ %-34@ got %.6g  want %.6g  (tol %.2g)", ok ? "ok  " : "FAIL", name, got, want, tol))
}
private func checkTrue(_ name: String, _ v: Bool) {
    if !v { failures += 1 }
    print("  \(v ? "ok  " : "FAIL") \(name)")
}
private func noNaN(_ el: OrbitalElements) -> Bool {
    let xs: [Double?] = [el.semiMajorAxis, el.eccentricity, el.inclination, el.longitudeOfNode, el.argumentOfPeriapsis, el.trueAnomaly,
                         el.periapsisRadius, el.apoapsisRadius, el.period, el.timeToApoapsis, el.timeToPeriapsis, el.speed,
                         el.circularSpeed, el.escapeSpeed, el.flightPathAngle, el.specificEnergy]
    return xs.allSatisfy { $0.map { $0.isFinite } ?? true }
}

/// State from classical elements (perifocal → ECI).
private func stateFrom(a: Double, e: Double, i: Double, raan: Double, argp: Double, nu: Double, mu: Double) -> (DVec3, DVec3) {
    let p = a * (1 - e * e)
    let r = p / (1 + e * cos(nu))
    let rp = DVec3(r * cos(nu), r * sin(nu), 0)
    let k = (mu / p).squareRoot()
    let vp = DVec3(-k * sin(nu), k * (e + cos(nu)), 0)
    func rot(_ v: DVec3) -> DVec3 {
        let cO = cos(raan), sO = sin(raan), ci = cos(i), si = sin(i), cw = cos(argp), sw = sin(argp)
        let x = (cO * cw - sO * sw * ci) * v.x + (-cO * sw - sO * cw * ci) * v.y
        let y = (sO * cw + cO * sw * ci) * v.x + (-sO * sw + cO * cw * ci) * v.y
        let z = (sw * si) * v.x + (cw * si) * v.y
        return DVec3(x, y, z)
    }
    return (rot(rp), rot(vp))
}

func runOrbitTests() {
    failures = 0
    let E = CelestialBody.earth
    let mu = E.mu, R = E.radius
    let d2r = Double.pi / 180
    print("== orbit_elements")
    // 1 circular, equatorial, 400 km
    do {
        let r0 = R + 400_000
        let vc = (mu / r0).squareRoot()
        let el = OrbitalElements.from(DVec3(r0, 0, 0), DVec3(0, vc, 0), body: E)
        print("  circular 400 km:")
        check("eccentricity", el.eccentricity, 0, tol: 1e-12)
        check("semi-major axis (m)", el.semiMajorAxis ?? -1, r0, tol: 1e-3)
        check("apoapsis alt (m)", el.apoapsisAltitude ?? -1, 400_000, tol: 1e-3)
        check("periapsis alt (m)", el.periapsisAltitude, 400_000, tol: 1e-3)
        check("period (s)", el.period ?? -1, 2 * Double.pi * (r0 * r0 * r0 / mu).squareRoot(), tol: 1e-6)
        check("inclination (deg)", el.inclinationDeg, 0, tol: 1e-12)
        check("circular speed (m/s)", el.circularSpeed, vc, tol: 1e-9)
        check("escape speed (m/s)", el.escapeSpeed, vc * 2.0.squareRoot(), tol: 1e-9)
        checkTrue("time to Ap/Pe undefined (nil) on a circle", el.timeToApoapsis == nil && el.timeToPeriapsis == nil)
        checkTrue("no NaN", noNaN(el))
    }
    // 2 elliptical, inclined: a 10,000 km, e 0.3, i 51.6, Ω 40, ω 60, ν 120
    do {
        let a = 10_000_000.0, e = 0.3
        let (r, v) = stateFrom(a: a, e: e, i: 51.6 * d2r, raan: 40 * d2r, argp: 60 * d2r, nu: 120 * d2r, mu: mu)
        let el = OrbitalElements.from(r, v, body: E)
        print("  elliptical inclined:")
        check("semi-major axis (m)", el.semiMajorAxis ?? -1, a, tol: 1e-3)
        check("eccentricity", el.eccentricity, e, tol: 1e-12)
        check("inclination (deg)", el.inclinationDeg, 51.6, tol: 1e-9)
        check("LAN (deg)", el.longitudeOfNodeDeg, 40, tol: 1e-9)
        check("arg of periapsis (deg)", el.argumentOfPeriapsisDeg, 60, tol: 1e-9)
        check("true anomaly (deg)", el.trueAnomalyDeg, 120, tol: 1e-9)
        check("apoapsis alt (m)", el.apoapsisAltitude ?? -1, a * (1 + e) - R, tol: 1e-3)
        check("periapsis alt (m)", el.periapsisAltitude, a * (1 - e) - R, tol: 1e-3)
        // analytic time to periapsis: E from ν, M = E − e sin E, t = (2π − M) / n
        let nu = 120 * d2r
        let Ea = 2 * atan(((1 - e) / (1 + e)).squareRoot() * tan(nu / 2))
        let M = Ea - e * sin(Ea)
        let n = (mu / (a * a * a)).squareRoot()
        check("time to periapsis (s)", el.timeToPeriapsis ?? -1, (2 * Double.pi - M) / n, tol: 1e-6)
        check("time to apoapsis (s)", el.timeToApoapsis ?? -1, (Double.pi - M) / n + (Double.pi - M < 0 ? 2 * Double.pi / n : 0), tol: 1e-6)
        check("speed vs vis-viva (m/s)", el.speed, (mu * (2 / simd_length(r) - 1 / a)).squareRoot(), tol: 1e-9)
        checkTrue("no NaN", noNaN(el))
    }
    // 3 hyperbolic inbound: e 1.5, rp 7000 km, ν −60°
    do {
        let e = 1.5, rp = 7_000_000.0
        let a = rp / (1 - e)
        let (r, v) = stateFrom(a: a, e: e, i: 30 * d2r, raan: 10 * d2r, argp: 20 * d2r, nu: -60 * d2r, mu: mu)
        let el = OrbitalElements.from(r, v, body: E)
        print("  hyperbolic inbound:")
        checkTrue("shape hyperbolic", el.shape == .hyperbolic)
        check("eccentricity", el.eccentricity, e, tol: 1e-12)
        check("semi-major axis (m, < 0)", el.semiMajorAxis ?? 0, a, tol: 1e-3)
        check("periapsis radius (m)", el.periapsisRadius, rp, tol: 1e-3)
        checkTrue("apoapsis / period nil", el.apoapsisAltitude == nil && el.period == nil && el.timeToApoapsis == nil)
        let nu = -60 * d2r
        let H = 2 * atanh(((e - 1) / (e + 1)).squareRoot() * tan(nu / 2))
        let M = e * sinh(H) - H
        let n = (-mu / (a * a * a)).squareRoot()
        check("time to periapsis (s)", el.timeToPeriapsis ?? -1, -M / n, tol: 1e-6)
        check("true anomaly (deg)", el.trueAnomalyDeg, 300, tol: 1e-9)
        checkTrue("no NaN", noNaN(el))
        let out = OrbitalElements.from(r, -v, body: E)
        checkTrue("outbound: periapsis passed (nil)", out.timeToPeriapsis == nil && noNaN(out))
    }
    // 4 parabolic: escape speed perpendicular at 7000 km
    do {
        let r0 = 7_000_000.0
        let el = OrbitalElements.from(DVec3(0, r0, 0), DVec3(0, 0, (2 * mu / r0).squareRoot()), body: E)
        print("  parabolic:")
        checkTrue("shape parabolic", el.shape == .parabolic)
        check("eccentricity", el.eccentricity, 1, tol: 1e-9)
        check("periapsis radius (m)", el.periapsisRadius, r0, tol: 1e-3)
        checkTrue("a nil, no NaN", el.semiMajorAxis == nil && noNaN(el))
    }
    // 5 radial (straight up, sub-escape) and 6 suborbital
    do {
        let r0 = R + 100_000
        let el = OrbitalElements.from(DVec3(r0, 0, 0), DVec3(3_000, 0, 0), body: E)
        print("  radial up / suborbital:")
        checkTrue("shape radial", el.shape == .radial)
        checkTrue("impacts", el.impacts)
        let a = 1 / (2 / r0 - 9e6 / mu)
        check("apex alt (m) = 2a − R", el.apoapsisAltitude ?? -1, 2 * a - R, tol: 1e-3)
        check("time to apex (s)", el.timeToApoapsis ?? -1, ballisticApexTime(r0: r0, v0: 3000, mu: mu), tol: 1e-3)
        checkTrue("no NaN", noNaN(el))
        let sub = OrbitalElements.from(DVec3(R + 80_000, 0, 0), DVec3(500, 2_000, 0), body: E)
        checkTrue("suborbital arc impacts, no NaN", sub.impacts && sub.shape == .elliptic && noNaN(sub))
        let zero = OrbitalElements.from(DVec3(0.1, 0, 0), DVec3(0, 0, 0), body: E)
        checkTrue("degenerate r = 0: shape none, no NaN", zero.shape == .none && noNaN(zero))
    }
    print("== kepler_propagation")
    do {
        let (r, v) = stateFrom(a: 10_000_000, e: 0.3, i: 51.6 * d2r, raan: 40 * d2r, argp: 60 * d2r, nu: 120 * d2r, mu: mu)
        let T = 2 * Double.pi * (1e21 / mu).squareRoot()
        let s = Kepler.propagate(r, v, dt: T, mu: mu)
        check("ellipse after one period |dr| (m)", simd_length(s.r - r), 0, tol: 1e-3)
        let h = Kepler.propagate(r, v, dt: 1234.5, mu: mu)
        let back = Kepler.propagate(h.r, h.v, dt: -1234.5, mu: mu)
        check("ellipse fwd/back |dr| (m)", simd_length(back.r - r), 0, tol: 1e-4)
        let (rh, vh) = stateFrom(a: 7e6 / (1 - 1.5), e: 1.5, i: 0.3, raan: 0.1, argp: 0.2, nu: -1.0, mu: mu)
        let hh = Kepler.propagate(rh, vh, dt: 5000, mu: mu)
        let elA = OrbitalElements.from(rh, vh, body: E), elB = OrbitalElements.from(hh.r, hh.v, body: E)
        check("hyperbola energy conserved (J/kg)", elB.specificEnergy - elA.specificEnergy, 0, tol: 1e-6)
        let tp = elA.timeToPeriapsis ?? 0
        let atPe = Kepler.propagate(rh, vh, dt: tp, mu: mu)
        check("hyperbola at t_pe: r = rp (m)", simd_length(atPe.r), elA.periapsisRadius, tol: 1e-2)
        let mo0 = MoonEphemeris.state(at: 0), mo1 = MoonEphemeris.state(at: 1000)
        let mk = Kepler.propagate(mo0.position, mo0.velocity, dt: 1000, mu: MoonEphemeris.mu)
        check("Moon ephemeris vs Kepler propagate (m)", simd_length(mk.r - mo1.position), 0, tol: 1e-3)
        let elM = OrbitalElements.from(mo0.position, mo0.velocity, body: E)
        check("Moon orbit inclination (deg)", elM.inclinationDeg, 28.58, tol: 1e-9)
        check("Moon SOI radius (km)", CelestialBody.moon.soiRadius / 1000, 66_183, tol: 30)
    }
    print("== maneuver_planner")
    do {
        let r0 = R + 275_000
        let vc = (mu / r0).squareRoot()
        let veh = BurnVehicle(thrust: 1.0e6, exhaustVelocity: 3_700, mass: 100_000, propellant: 70_000)
        let r1 = DVec3(r0, 0, 0), v1 = DVec3(0, vc * cos(0.4537), vc * sin(0.4537))
        let ctx = ManeuverContext(r: r1, v: v1, time: 0, body: E, vehicle: veh, maxAccel: 0, minLead: 30)
        let r2 = R + 400_000
        let dvA: Double = (mu / r0).squareRoot() * ((2 * r2 / (r0 + r2)).squareRoot() - 1)
        let dvB: Double = (mu / r2).squareRoot() * (1 - (2 * r0 / (r0 + r2)).squareRoot())
        if case .success(let n) = ManeuverPlanner.orbitChange(ctx, apoapsisAlt: 400_000, periapsisAlt: 400_000) {
            check("Hohmann burn 1 (m/s)", n.deltaVMagnitude, dvA, tol: 1e-6)
            check("Hohmann total (m/s)", n.totalDeltaV, dvA + dvB, tol: 1e-6)
            check("transfer apoapsis alt (m)", n.after.apoapsisAltitude ?? -1, 400_000, tol: 1e-3)
            let tb = veh.mass * veh.exhaustVelocity / veh.thrust * (1 - exp(-dvA / veh.exhaustVelocity))
            check("burn time, rocket eq (s)", n.burnTime, tb, tol: 1e-9)
            let th = veh.mass * veh.exhaustVelocity / veh.thrust * (1 - exp(-dvA / 2 / veh.exhaustVelocity))
            check("ignition = node − half-Δv time (s)", n.time - n.startTime, th, tol: 1e-9)
        } else { checkTrue("Hohmann planned", false) }
        let inc0 = 0.4537, inc1 = 30 * d2r
        if case .success(let n) = ManeuverPlanner.planeChange(ctx, inclination: inc1) {
            check("plane change 26->30 deg (m/s)", n.deltaVMagnitude, 2 * vc * sin(abs(inc1 - inc0) / 2), tol: 1e-6)
            check("after: inclination (deg)", n.after.inclinationDeg, 30, tol: 1e-9)
            check("after: LAN kept (deg)", n.after.longitudeOfNodeDeg, OrbitalElements.from(r1, v1, body: E).longitudeOfNodeDeg, tol: 1e-6)
        } else { checkTrue("plane change planned", false) }
        // elliptic 275 x 2000 km: circularize at Ap, and combined plane change + circularize
        let ra = R + 2_000_000
        let vp = (mu * (2 / r0 - 2 / (r0 + ra))).squareRoot()
        let ctxE = ManeuverContext(r: r1, v: DVec3(0, vp * cos(inc0), vp * sin(inc0)), time: 0, body: E, vehicle: veh, maxAccel: 0, minLead: 30)
        let va = (mu * (2 / ra - 2 / (r0 + ra))).squareRoot()
        if case .success(let n) = ManeuverPlanner.circularize(ctxE, at: .apoapsis) {
            check("circularize at Ap (m/s)", n.deltaVMagnitude, (mu / ra).squareRoot() - va, tol: 1e-6)
            check("after: e", n.after.eccentricity, 0, tol: 1e-9)
        } else { checkTrue("circularize planned", false) }
        if case .success(let n) = ManeuverPlanner.planeChange(ctxE, inclination: inc1, circularize: true) {
            checkTrue("combined chosen when cheaper (\(n.kind.rawValue))", n.kind == .planeCircularize)
            let vcA = (mu / ra).squareRoot()
            let dvc = (vcA * vcA + va * va - 2 * vcA * va * cos(abs(inc1 - inc0))).squareRoot()
            check("combined plane + circ at Ap (m/s)", n.deltaVMagnitude, dvc, tol: 0.5)
        } else { checkTrue("combined planned", false) }
    }
    print("== moon_soi_crossing")
    moonCrossing()
    print(failures == 0 ? "ORBIT TESTS: ALL PASS" : "ORBIT TESTS: \(failures) FAILED")
}

/// Time to the apex of a vertical shot (exact, radial Kepler): E from r = a(1 − cos E), t = (E − sin E) / n.
private func ballisticApexTime(r0: Double, v0: Double, mu: Double) -> Double {
    let a = 1 / (2 / r0 - v0 * v0 / mu)
    let E0 = acos(1 - r0 / a)
    let n = (mu / (a * a * a)).squareRoot()
    return ((Double.pi - (E0 - sin(E0))) / n)
}

/// TLI from a 275 km parking orbit in the TSR launch plane (planner), impulsive burn at the node, then the sim's
/// gravity + SOI code integrated with the sim's integrator (semi-implicit Euler, 50 Hz) through the Moon's SOI.
private func moonCrossing() {
    let E = CelestialBody.earth
    let mu = E.mu
    let r0 = E.radius + 275_000
    let vc = (mu / r0).squareRoot()
    let lat = OrbitFrames.padLatitude
    let r = OrbitFrames.up0 * r0
    let v = DVec3(0, vc, 0)                      // due east at the pad meridian: the TSR plane (incl = latitude)
    _ = lat
    let veh = BurnVehicle(thrust: 1.0e6, exhaustVelocity: 3_700, mass: 100_000, propellant: 70_000)
    let ctx = ManeuverContext(r: r, v: v, time: 0, body: E, vehicle: veh, maxAccel: 0, minLead: 30)
    guard case .success(let n) = ManeuverPlanner.moonTransfer(ctx, periseleneAlt: 300_000), let enc = n.encounter else {
        checkTrue("TLI planned with an encounter", false); return
    }
    print(String(format: "  TLI: node T+%.0f s, Δv %.1f m/s, predicted SOI entry T+%.2f h, periselene %.0f km",
                 n.time, n.deltaVMagnitude, enc.time / 3600, enc.elements.periapsisAltitude / 1000))
    check("TLI Δv (m/s) in the 3.0–3.2 km/s band", n.deltaVMagnitude, 3_100, tol: 120)
    let s = Kepler.propagate(r, v, dt: n.time, mu: mu)
    var p = s.r, vel = s.v + n.deltaV
    var t = n.time
    var ref: BodyID = .earth
    var entry: Double? = nil, exit: Double? = nil
    var minAlt = Double.infinity
    let dt = FlightSim.dt
    let gm = GravityModel(j2: false)             // patched conics vs the planner's Kepler prediction (J2 off)
    var moon = MoonEphemeris.state(at: t)
    while t < n.time + 12 * 86_400 {
        let near = ref == .moon || simd_length(p) > SOI.moonCheckRadius
        if near { moon = MoonEphemeris.state(at: t) }
        let a = SOI.acceleration(p, reference: ref, moon: near ? moon : nil, model: gm)
        vel += a * dt
        p += vel * dt
        t += dt
        let newRef = SOI.reference(for: p, current: ref) { MoonEphemeris.state(at: t) }
        if newRef != ref {
            if newRef == .moon && entry == nil { entry = t }
            if newRef == .earth && entry != nil { exit = t; break }
            ref = newRef
        }
        if ref == .moon {
            let m = MoonEphemeris.state(at: t)
            minAlt = min(minAlt, simd_length(p - m.position) - CelestialBody.moon.radius)
        }
    }
    checkTrue("entered the Moon's SOI", entry != nil)
    if let te = entry { check("SOI entry vs prediction (s)", te - enc.time, 0, tol: 600) }
    check("periselene alt vs prediction (km)", minAlt / 1000, enc.elements.periapsisAltitude / 1000, tol: 150)
    checkTrue("left the Moon's SOI again (flyby)", exit != nil)
    if let te = entry, let tx = exit {
        print(String(format: "  integrated: SOI entry T+%.2f h, closest %.0f km, exit T+%.2f h", te / 3600, minAlt / 1000, tx / 3600))
    }
}

// MARK: - full-sim missions

/// N₂ ledger: upper-stage RCS gas at every autopilot phase change (MOON_TRACE=1 also prints every 10 s off rails).
private var n2Phase = ""
private var n2Mark = 0.0
private var n2LastT = -1e9
private func n2Track(_ f: FlightSim) {
    let u: Double = f.segU.n2
    if f.phase != n2Phase {
        if !n2Phase.isEmpty { print(String(format: "    N2 %-12@ used %6.1f kg → upper %6.1f kg  (T+%.0f)", n2Phase, n2Mark - u, u, f.time)) }
        n2Phase = f.phase
        n2Mark = u
    }
    let fine: Double = Double(ProcessInfo.processInfo.environment["MOON_FINE"] ?? "") ?? -1
    let step: Double = (fine > 0 && f.time >= fine && f.time < fine + 30) ? 0.25 : 10
    if ProcessInfo.processInfo.environment["MOON_TRACE"] != nil && f.time - n2LastT >= step {
        n2LastT = f.time
        let b = f.activeBody
        var off = -1.0
        if let mx = f.maneuver { off = acos(max(-1, min(1, simd_dot(simd_act(b.orientation, DVec3(0, 1, 0)), mx.direction)))) * 180 / Double.pi }
        var duty = 0.0
        for t in f.thrusters where b.contains(t.segment) { duty += t.duty }
        var thr = 0.0
        for e in f.engines where b.contains(e.segment) { thr += e.sim.thrust }
        let tk: String = f.segU.tanks.map { String(format: "%.3f", $0.slosh.u) }.joined(separator: "/")
        print(String(format: "      t %.2f %@ N2 %.1f  w %.4f  off %.1f° duty %.2f thrust %.0f kN u %@", f.time, f.phase, u, simd_length(b.omega), off, duty, thr / 1000, tk))
    }
}

private func flyToOrbit(_ f: FlightSim) -> Bool {
    f.launch()
    var paySep: Double? = nil
    n2Phase = ""
    n2LastT = -1e9
    while f.time < 4000 {
        f.step()
        n2Track(f)
        if f.phase == "done" && paySep == nil { paySep = f.time }
        if let p = paySep, f.time - p > 5 { return true }
        if let u = f.body(of: f.segU), u.landed { return false }
    }
    return false
}

private func describe(_ label: String, _ f: FlightSim) {
    let t = f.snapshot()
    let o = t.orbit
    print(String(format: "  %@: [%@] Ap %@ / Pe %.2f km  e %.5f  i %.3f°  P %@  v %.1f m/s  stage Δv %.0f m/s",
                 label, t.referenceBody, o.apoapsisAltitude.map { String(format: "%.2f", $0 / 1000) } ?? "—",
                 o.periapsisAltitude / 1000, o.eccentricity, o.inclinationDeg,
                 o.period.map { String(format: "%.2f min", $0 / 60) } ?? "—", o.speed, t.stageDeltaV))
    print(String(format: "    N2 upper %.1f / %.1f kg", f.segU.n2, f.segU.spec.n2Capacity))
}

/// Run until the planned node (and follow-ups) are flown; on rails while coasting far from the node.
private func flyNode(_ f: FlightSim, limit: Double) {
    let t0 = f.time
    while f.time - t0 < limit && (f.phase == "nodeCoast" || f.phase == "nodeBurn") {
        if f.canWarpOnRails && f.railsWarpLimit > 1 {
            f.advanceOnRails(min(f.railsWarpLimit, 3600))
        } else {
            f.step()
        }
        n2Track(f)
    }
}

private func printEvents(_ f: FlightSim, from: Int) {
    for e in f.events.dropFirst(from) where ["maneuver", "burn", "soi", "impact", "replan", "SECO", "ullage", "feed"].contains(e.kind) {
        print(String(format: "  [T+%9.1f] %-9@ %@", e.tPlus ?? -1, e.kind, e.text))
    }
}

func runOrbitMissions() {
    let onlyLunar: Bool = CommandLine.arguments.contains("lunar")
    print("== insertion_200x400_i51.6")
    if !onlyLunar {
        let f = FlightSim()
        f.setOrbitTarget(periapsisAlt: 200_000, apoapsisAlt: 400_000, inclinationDeg: 51.6)
        let ok = flyToOrbit(f)
        printEvents(f, from: 0)
        describe(ok ? "orbit" : "FAILED", f)
    }
    print("== hohmann_275_to_400 + plane_change_to_30")
    if !onlyLunar {
        let f = FlightSim()
        _ = flyToOrbit(f)
        describe("parking", f)
        var n0 = f.events.count
        f.planManeuver(.orbitChange(apoapsisAlt: 400_000, periapsisAlt: 400_000))
        f.executeManeuver()
        flyNode(f, limit: 4 * 3600)
        printEvents(f, from: n0)
        describe("after Hohmann", f)
        n0 = f.events.count
        f.planManeuver(.planeChange(inclinationDeg: 30, circularize: false))
        f.executeManeuver()
        flyNode(f, limit: 4 * 3600)
        printEvents(f, from: n0)
        describe("after plane change", f)
    }
    print("== tsr_to_lunar_orbit")
    do {
        let f = FlightSim()
        _ = flyToOrbit(f)
        describe("parking", f)
        var n0 = f.events.count
        f.planManeuver(.moonTransfer(periseleneAlt: 300_000))
        f.executeManeuver()
        flyNode(f, limit: 3 * 86_400)
        for _ in 0..<500 { f.step() }          // engine tail-off settles
        printEvents(f, from: n0)
        describe("after TLI", f)
        if let enc = f.snapshot().encounter {
            print(String(format: "  predicted: Moon SOI in %.2f h, periselene %.0f km", (enc.time - f.time) / 3600, enc.elements.periapsisAltitude / 1000))
        }
        // mid-course correction two hours out (the TLI cut-off leaves a few-thousand-km periselene error)
        let tw = f.time
        while f.time - tw < 7200 { if f.canWarpOnRails { f.advanceOnRails(min(600, 7200 - (f.time - tw))) } else { f.step() } }
        n0 = f.events.count
        f.planManeuver(.moonCorrection(periseleneAlt: 300_000))
        f.executeManeuver()
        flyNode(f, limit: 3600)
        for _ in 0..<500 { f.step() }
        printEvents(f, from: n0)
        if let enc = f.snapshot().encounter {
            print(String(format: "  after correction: Moon SOI in %.2f h, periselene %.0f km", (enc.time - f.time) / 3600, enc.elements.periapsisAltitude / 1000))
        }
        // coast on rails into the Moon's SOI
        n0 = f.events.count
        let tc = f.time
        while f.activeBody.orbit.reference == .earth && f.time - tc < 8 * 86_400 {
            if f.canWarpOnRails { f.advanceOnRails(600) } else { f.step() }
        }
        printEvents(f, from: n0)
        describe("in Moon SOI", f)
        n0 = f.events.count
        f.planManeuver(.circularize(.periapsis))
        f.executeManeuver()
        flyNode(f, limit: 3 * 86_400)
        printEvents(f, from: n0)
        describe("lunar orbit", f)
        let el = f.activeBody.orbit.elements
        print("  " + (f.activeBody.orbit.reference == .moon && el.isClosedOrbit ? "LUNAR ORBIT ACHIEVED" : "LUNAR ORBIT MISSED"))
    }
    // safety net: the upper stage's RCS is dry in the parking orbit — the TLI must still burn (degraded-pointing
    // ignition on the gimbal, propellant settled by the ullage-gas vent), never sit at "burn"
    print("== tli_with_dry_rcs")
    do {
        let f = FlightSim()
        _ = flyToOrbit(f)
        f.segU.n2 = 0
        // and the stage is 60° off the burn attitude with its propellant floated off the outlets (worst case)
        let ub = f.activeBody
        ub.orientation = simd_normalize(simd_quatd(angle: 60 * Double.pi / 180, axis: DVec3(1, 0, 0)) * ub.orientation)
        ub.omega = .zero
        for t in f.segU.tanks { t.slosh.u = min(0.5, t.travel); t.slosh.uDot = 0 }
        describe("parking (RCS drained, 60° off, propellant floating)", f)
        let n0 = f.events.count
        f.planManeuver(.moonTransfer(periseleneAlt: 300_000))
        f.executeManeuver()
        if let mx = f.maneuver {
            let nose: DVec3 = simd_act(ub.orientation, DVec3(0, 1, 0))
            print(String(format: "  nose %.0f° off the TLI direction", acos(max(-1, min(1, simd_dot(nose, mx.direction)))) * 180 / Double.pi))
        }
        flyNode(f, limit: 3 * 86_400)
        for _ in 0..<500 { f.step() }
        printEvents(f, from: n0)
        describe("after TLI", f)
        let ap: Double = f.snapshot().orbit.apoapsisAltitude ?? 1e12
        print("  burnBlocker: \"\(f.burnBlocker)\"")
        print("  " + (ap > 300_000_000 ? "DRY-RCS TLI BURNED" : "DRY-RCS TLI FAILED"))
    }
    // …and without the on-rails attitude snap (stepped all the way): the degraded-pointing ignition
    print("== raise_with_dry_rcs_off_attitude (no rails)")
    do {
        let f = FlightSim()
        _ = flyToOrbit(f)
        f.segU.n2 = 0
        let ub = f.activeBody
        ub.orientation = simd_normalize(simd_quatd(angle: 70 * Double.pi / 180, axis: DVec3(1, 0, 0)) * ub.orientation)
        ub.omega = .zero
        for t in f.segU.tanks { t.slosh.u = min(0.3, t.travel); t.slosh.uDot = 0 }
        let n0 = f.events.count
        f.planManeuver(.orbitChange(apoapsisAlt: 400_000, periapsisAlt: 275_000))
        f.executeManeuver()
        let t0 = f.time
        while f.time - t0 < 3 * 3600 && (f.phase == "nodeCoast" || f.phase == "nodeBurn") { f.step() }
        for _ in 0..<300 { f.step() }
        printEvents(f, from: n0)
        describe("after raise", f)
        let ap: Double = f.snapshot().orbit.apoapsisAltitude ?? 0
        print("  burnBlocker: \"\(f.burnBlocker)\"")
        print("  " + (ap > 380_000 ? "DRY-RCS DEGRADED BURN OK" : "DRY-RCS DEGRADED BURN FAILED"))
    }
}
