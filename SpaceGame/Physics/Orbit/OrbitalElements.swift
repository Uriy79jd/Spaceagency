// OrbitalElements.swift — classical orbital elements from a state vector (all conic types, no NaNs), Kepler's
// equation (elliptic + hyperbolic), universal-variable Kepler propagation, and trajectory points for the map.
// Depends on: MathUtil (DVec3, clampd). Foundation + simd only.
// Mirrored in tools/tsr_harness/orbit_model.py (same formulas, same order of operations).
//
// Conventions: positions / velocities relative to the reference body's centre, ECI axes (z = spin axis). Altitudes
// are above the body's surface radius. Angles in radians internally (the *Deg accessors are for the HUD). Undefined
// quantities are nil (apoapsis of an escape trajectory, period of a hyperbola, node of an equatorial orbit is 0 by
// convention), never NaN or ±∞, so the UI and the planner never have to guard arithmetic on them.

import Foundation
import simd

enum OrbitShape: String, Equatable {
    case none           // no valid state (r ≈ 0)
    case elliptic       // 0 ≤ e < 1 (includes circular)
    case parabolic      // e = 1, zero energy
    case hyperbolic     // e > 1
    case radial         // angular momentum ≈ 0: straight up / down (elliptic or escape along the radius)
}

struct OrbitalElements: Equatable {
    var shape: OrbitShape = .none
    var reference: BodyID = .earth
    /// Semi-major axis (m): > 0 elliptic, < 0 hyperbolic, nil parabolic.
    var semiMajorAxis: Double? = nil
    var eccentricity: Double = 0
    var inclination: Double = 0                 // rad, 0…π
    var longitudeOfNode: Double = 0             // rad, 0…2π (0 when equatorial)
    var argumentOfPeriapsis: Double = 0         // rad, 0…2π (from the node, or the x axis when equatorial; 0 circular)
    var trueAnomaly: Double = 0                 // rad, 0…2π (from periapsis; from the node / x axis when circular)
    var specificEnergy: Double = 0              // J/kg
    var semiLatusRectum: Double = 0             // m (h² / μ)
    var periapsisRadius: Double = 0             // m (0 on a radial trajectory)
    var apoapsisRadius: Double? = nil           // m, nil unless elliptic
    var periapsisAltitude: Double = 0           // m above the surface (negative: the orbit dips under it)
    var apoapsisAltitude: Double? = nil
    var period: Double? = nil                   // s, elliptic only
    var timeToPeriapsis: Double? = nil          // s; nil once past periapsis on an open orbit
    var timeToApoapsis: Double? = nil           // s; elliptic only
    var radius: Double = 0                      // m, current distance from the centre
    var altitude: Double = 0                    // m, current height above the surface
    var speed: Double = 0                       // m/s, current orbital (inertial, reference-relative) speed
    var radialSpeed: Double = 0                 // m/s, + away from the body
    var circularSpeed: Double = 0               // m/s at the current radius
    var escapeSpeed: Double = 0                 // m/s at the current radius
    var flightPathAngle: Double = 0             // rad above the local horizontal
    /// The orbit intersects the surface ahead (suborbital / impact trajectory).
    var impacts = false

    static let none = OrbitalElements()

    var inclinationDeg: Double { inclination * 180 / Double.pi }
    var longitudeOfNodeDeg: Double { longitudeOfNode * 180 / Double.pi }
    var argumentOfPeriapsisDeg: Double { argumentOfPeriapsis * 180 / Double.pi }
    var trueAnomalyDeg: Double { trueAnomaly * 180 / Double.pi }
    var isBound: Bool { shape == .elliptic || (shape == .radial && specificEnergy < 0) }
    var isClosedOrbit: Bool { shape == .elliptic && !impacts }

    /// Elements of state (r, v) about `body`.
    static func from(_ r: DVec3, _ v: DVec3, body: CelestialBody) -> OrbitalElements {
        compute(r, v, mu: body.mu, bodyRadius: body.radius, reference: body.id)
    }

    static func compute(_ rv: DVec3, _ vv: DVec3, mu: Double, bodyRadius: Double, reference: BodyID) -> OrbitalElements {
        var el = OrbitalElements()
        el.reference = reference
        let r: Double = simd_length(rv)
        guard r > 1, mu > 0 else { return el }
        let v2: Double = simd_dot(vv, vv)
        let rdotv: Double = simd_dot(rv, vv)
        let hv: DVec3 = simd_cross(rv, vv)
        let h: Double = simd_length(hv)
        let energy: Double = v2 / 2 - mu / r
        let ev: DVec3 = (rv * (v2 - mu / r) - vv * rdotv) / mu
        var e: Double = simd_length(ev)
        el.radius = r
        el.altitude = r - bodyRadius
        el.speed = v2.squareRoot()
        el.radialSpeed = rdotv / r
        el.circularSpeed = (mu / r).squareRoot()
        el.escapeSpeed = (2 * mu / r).squareRoot()
        el.flightPathAngle = el.speed > 1e-9 ? asin(clampd(el.radialSpeed / el.speed, -1, 1)) : 0
        el.specificEnergy = energy
        el.semiLatusRectum = h * h / mu
        // tolerances scaled to the state: |ε| below 1e-10 of the local potential is parabolic; h below 1e-9 r·v radial
        let energyScale: Double = mu / r
        let radial: Bool = h < 1e-9 * r * max(el.speed, 1e-3)
        let parabolic: Bool = abs(energy) < 1e-10 * energyScale
        if radial { e = 1 }
        el.eccentricity = e
        if radial {
            el.shape = .radial
        } else if parabolic {
            el.shape = .parabolic
        } else if energy < 0 {
            el.shape = .elliptic
        } else {
            el.shape = .hyperbolic
        }
        if !parabolic { el.semiMajorAxis = -mu / (2 * energy) }
        // periapsis from p / (1 + e): exact for every conic, 0 on a radial line (it passes through the centre)
        el.periapsisRadius = radial ? 0 : el.semiLatusRectum / (1 + e)
        el.periapsisAltitude = el.periapsisRadius - bodyRadius
        if energy < 0 && !parabolic, let a = el.semiMajorAxis {
            let ra: Double = 2 * a - el.periapsisRadius
            el.apoapsisRadius = ra
            el.apoapsisAltitude = ra - bodyRadius
            el.period = 2 * Double.pi * (a * a * a / mu).squareRoot()
        }
        // orientation: inclination, node, argument of periapsis, true anomaly
        let twoPi = 2 * Double.pi
        let kHat = DVec3(0, 0, 1)
        if !radial {
            let hHat: DVec3 = hv / h
            el.inclination = acos(clampd(hHat.z, -1, 1))
            let nv: DVec3 = simd_cross(kHat, hv)              // toward the ascending node
            let n: Double = simd_length(nv)
            let equatorial: Bool = n < 1e-11 * h
            let nodeDir: DVec3 = equatorial ? DVec3(1, 0, 0) : nv / n
            if !equatorial {
                var om: Double = atan2(nv.y, nv.x)
                if om < 0 { om += twoPi }
                el.longitudeOfNode = om
            }
            let nodeQ: DVec3 = simd_cross(hHat, nodeDir)       // 90° ahead of the node in the orbit plane
            let circular: Bool = e < 1e-9
            if circular {
                // ω undefined: 0, ν = argument of latitude (true longitude when equatorial)
                el.argumentOfPeriapsis = 0
                var nu: Double = atan2(simd_dot(rv, nodeQ), simd_dot(rv, nodeDir))
                if nu < 0 { nu += twoPi }
                el.trueAnomaly = nu
            } else {
                let eHat: DVec3 = ev / e
                var w: Double = atan2(simd_dot(eHat, nodeQ), simd_dot(eHat, nodeDir))
                if w < 0 { w += twoPi }
                el.argumentOfPeriapsis = w
                let qHat: DVec3 = simd_cross(hHat, eHat)
                var nu: Double = atan2(simd_dot(rv, qHat), simd_dot(rv, eHat))
                if nu < 0 { nu += twoPi }
                el.trueAnomaly = nu
            }
        } else {
            // straight line: the plane is undefined; inclination from the direction of motion's latitude
            el.inclination = acos(clampd(abs(rv.z) / r, -1, 1))
            el.trueAnomaly = rdotv >= 0 ? 0 : Double.pi
        }
        // timing from (r, r·v) only: robust at e → 0 and e → 1, no true anomaly needed
        timing(&el, r: r, rdotv: rdotv, mu: mu)
        // suborbital: the surface lies between here and the next periapsis / the whole orbit dips under it
        if el.periapsisRadius < bodyRadius {
            if el.shape == .elliptic || el.shape == .radial && energy < 0 {
                el.impacts = true
            } else {
                el.impacts = rdotv < 0          // open orbit: only while still heading in
            }
        }
        return el
    }

    /// Time to the next periapsis / apoapsis and the period, from Kepler's equation in (r, r·v) form.
    private static func timing(_ el: inout OrbitalElements, r: Double, rdotv: Double, mu: Double) {
        let twoPi = 2 * Double.pi
        switch el.shape {
        case .elliptic, .radial where el.specificEnergy < 0:
            guard let a = el.semiMajorAxis, a > 0 else { return }
            let sma: Double = (mu * a).squareRoot()
            let ecosE: Double = 1 - r / a
            let esinE: Double = rdotv / sma
            var E: Double = atan2(esinE, ecosE)
            if E < 0 { E += twoPi }
            let M: Double = E - esinE
            let n: Double = (mu / (a * a * a)).squareRoot()
            var tPe: Double = (twoPi - M) / n
            if tPe >= twoPi / n { tPe -= twoPi / n }
            var dA: Double = Double.pi - M
            if dA < 0 { dA += twoPi }
            el.timeToPeriapsis = el.shape == .radial ? nil : tPe
            el.timeToApoapsis = dA / n
            if el.eccentricity < 1e-9 { el.timeToApoapsis = nil; el.timeToPeriapsis = nil }
        case .hyperbolic, .radial:
            guard let a = el.semiMajorAxis, a < 0 else { return }
            let sma: Double = (-mu * a).squareRoot()
            let ecoshH: Double = 1 - r / a
            let esinhH: Double = rdotv / sma
            let th: Double = clampd(esinhH / ecoshH, -1 + 1e-15, 1 - 1e-15)
            let H: Double = atanh(th)
            let M: Double = esinhH - H
            let n: Double = (-mu / (a * a * a)).squareRoot()
            el.timeToPeriapsis = (M < 0 && el.shape != .radial) ? -M / n : nil
        case .parabolic:
            // Barker: t − tp = (p³/μ)^½ / 2 · (D + D³/3), D = tan(ν/2) = (r·v) / √(μ p)
            let p: Double = el.semiLatusRectum
            guard p > 0 else { return }
            let D: Double = rdotv / (mu * p).squareRoot()
            let t: Double = 0.5 * (p * p * p / mu).squareRoot() * (D + D * D * D / 3)
            el.timeToPeriapsis = t < 0 ? -t : nil
        default:
            break
        }
    }
}

// MARK: - Kepler's equation and propagation

enum Kepler {
    /// Elliptic Kepler equation M = E − e sin E (Newton, Danby start); M in [0, 2π).
    static func eccentricAnomaly(meanAnomaly m: Double, eccentricity e: Double) -> Double {
        var E: Double = m + 0.85 * e * (sin(m) >= 0 ? 1 : -1)
        for _ in 0..<30 {
            let f: Double = E - e * sin(E) - m
            let fp: Double = 1 - e * cos(E)
            let d: Double = f / max(fp, 1e-12)
            E -= d
            if abs(d) < 1e-14 { break }
        }
        return E
    }

    /// Hyperbolic Kepler equation M = e sinh H − H (Newton).
    static func hyperbolicAnomaly(meanAnomaly m: Double, eccentricity e: Double) -> Double {
        var H: Double = m == 0 ? 0 : asinh(m / e)
        for _ in 0..<60 {
            let f: Double = e * sinh(H) - H - m
            let fp: Double = e * cosh(H) - 1
            let d: Double = f / max(fp, 1e-12)
            H -= d
            if abs(d) < 1e-13 * max(1, abs(H)) { break }
        }
        return H
    }

    /// Stumpff functions C(ψ), S(ψ) (series near 0).
    static func stumpff(_ psi: Double) -> (c: Double, s: Double) {
        if psi > 1e-6 {
            let sp: Double = psi.squareRoot()
            return ((1 - cos(sp)) / psi, (sp - sin(sp)) / (sp * psi))
        }
        if psi < -1e-6 {
            let sp: Double = (-psi).squareRoot()
            return ((cosh(sp) - 1) / (-psi), (sinh(sp) - sp) / (sp * (-psi)))
        }
        let c: Double = 0.5 - psi / 24 + psi * psi / 720
        let s: Double = 1.0 / 6 - psi / 120 + psi * psi / 5040
        return (c, s)
    }

    /// State after dt seconds on the Kepler conic through (r0, v0) about μ: universal-variable formulation (every
    /// conic type, including radial and parabolic). Falls back to the input state if the iteration cannot converge
    /// (never seen; keeps NaNs out).
    static func propagate(_ r0: DVec3, _ v0: DVec3, dt: Double, mu: Double) -> (r: DVec3, v: DVec3) {
        if dt == 0 { return (r0, v0) }
        let rm: Double = simd_length(r0)
        guard rm > 1 else { return (r0, v0) }
        let v2: Double = simd_dot(v0, v0)
        let sqmu: Double = mu.squareRoot()
        let rdv: Double = simd_dot(r0, v0)
        let alpha: Double = 2 / rm - v2 / mu                    // 1 / a
        // whole revolutions of an ellipse change nothing: propagate the remainder in (−P/2, P/2] only (keeps the
        // Newton iteration within half a revolution, where it always converges)
        var dt = dt
        if alpha > 1e-15 {
            let period: Double = 2 * Double.pi / (mu * alpha * alpha * alpha).squareRoot()
            if abs(dt) > period / 2 { dt -= period * (dt / period).rounded() }
            if dt == 0 { return (r0, v0) }
        }
        // initial guess
        var x: Double
        if alpha > 1e-12 {
            x = sqmu * dt * alpha
        } else if alpha < -1e-12 {
            let a: Double = 1 / alpha
            let sgn: Double = dt >= 0 ? 1 : -1
            let num: Double = -2 * mu * alpha * dt
            let den: Double = rdv + sgn * (-mu * a).squareRoot() * (1 - rm * alpha)
            let arg: Double = abs(den) > 1e-30 ? num / den : 1
            x = sgn * (-a).squareRoot() * log(max(abs(arg), 1e-30))
            if !x.isFinite { x = sqmu * dt / rm }
        } else {
            x = sqmu * dt / rm
        }
        var c = 0.5, s = 1.0 / 6, r = rm
        var ok = false
        for _ in 0..<80 {
            let x2: Double = x * x
            let psi: Double = x2 * alpha
            (c, s) = stumpff(psi)
            let t1: Double = rdv / sqmu * x2 * c
            let t2: Double = (1 - rm * alpha) * x2 * x * s
            let tof: Double = (t1 + t2 + rm * x) / sqmu
            let rr1: Double = x2 * c
            let rr2: Double = rdv / sqmu * x * (1 - psi * s)
            let rr3: Double = rm * (1 - psi * s)
            r = rr1 + rr2 + rr3
            let dx: Double = (dt - tof) * sqmu / max(r, 1e-6)
            x += dx
            if abs(dx) < 1e-10 * max(1, abs(x)) { ok = true; break }
        }
        guard ok, x.isFinite, r > 0, r < 1e3 * max(rm, 1 / max(abs(alpha), 1e-30)) + 1e12 else { return (r0, v0) }
        let x2: Double = x * x
        let psi: Double = x2 * alpha
        (c, s) = stumpff(psi)
        let f: Double = 1 - x2 / rm * c
        let g: Double = dt - x2 * x / sqmu * s
        let rN: DVec3 = r0 * f + v0 * g
        let rn: Double = simd_length(rN)
        let fd: Double = sqmu / (rn * rm) * x * (psi * s - 1)
        let gd: Double = 1 - x2 / rn * c
        let vN: DVec3 = r0 * fd + v0 * gd
        return (rN, vN)
    }

    /// Time (s, ≥ 0) from the current position to true anomaly `nu` ahead on an elliptic orbit; nil otherwise.
    static func timeToTrueAnomaly(_ el: OrbitalElements, _ nu: Double, mu: Double) -> Double? {
        guard el.shape == .elliptic, let a = el.semiMajorAxis, a > 0 else { return nil }
        let e = el.eccentricity
        func meanAnomaly(_ f: Double) -> Double {
            let E: Double = 2 * atan2((1 - e).squareRoot() * sin(f / 2), (1 + e).squareRoot() * cos(f / 2))
            var M: Double = E - e * sin(E)
            if M < 0 { M += 2 * Double.pi }
            return M
        }
        let n: Double = (mu / (a * a * a)).squareRoot()
        var dM: Double = meanAnomaly(nu) - meanAnomaly(el.trueAnomaly)
        if dM < 0 { dM += 2 * Double.pi }
        return dM / n
    }

    /// Points (relative to the body centre) along the conic through (r, v), from the current position forward:
    /// one revolution of an ellipse, a hyperbola / parabola out to `maxRadius`; an ellipse is cut where it passes
    /// `maxRadius` (leaving the SOI). Empty for a degenerate state. `count` ≥ 3.
    static func trajectoryPoints(_ r: DVec3, _ v: DVec3, mu: Double, maxRadius: Double, count: Int) -> [DVec3] {
        let rm: Double = simd_length(r)
        let hv: DVec3 = simd_cross(r, v)
        let h: Double = simd_length(hv)
        guard rm > 1, h > 1e-6 * rm, count >= 3 else { return [] }
        let v2: Double = simd_dot(v, v)
        let ev: DVec3 = (r * (v2 - mu / rm) - v * simd_dot(r, v)) / mu
        let e: Double = simd_length(ev)
        let hHat: DVec3 = hv / h
        let pHat: DVec3 = e > 1e-9 ? ev / e : r / rm
        let qHat: DVec3 = simd_cross(hHat, pHat)
        let p: Double = h * h / mu
        let nu0: Double = atan2(simd_dot(r, qHat), simd_dot(r, pHat))
        var nuEnd: Double
        if e < 1 {
            nuEnd = nu0 + 2 * Double.pi
            let ra: Double = p / (1 - e)
            if ra > maxRadius, e > 1e-9 {
                // leaves the SOI: stop at r = maxRadius on the way out
                let cnu: Double = clampd((p / maxRadius - 1) / e, -1, 1)
                var nuX: Double = acos(cnu)
                while nuX < nu0 { nuX += 2 * Double.pi }
                if rm >= maxRadius { return [] }
                nuEnd = nuX
            }
        } else {
            // open orbit: out to maxRadius (well inside the asymptote ν∞ = acos(−1/e))
            let cnu: Double = clampd((p / maxRadius - 1) / e, -1, 1)
            let nuX: Double = acos(cnu)
            if nu0 >= nuX { return [] }
            nuEnd = nuX
        }
        var out: [DVec3] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            let f: Double = Double(i) / Double(count - 1)
            let nu: Double = nu0 + (nuEnd - nu0) * f
            let den: Double = 1 + e * cos(nu)
            if den <= 1e-9 { break }
            let rad: Double = p / den
            out.append((pHat * cos(nu) + qHat * sin(nu)) * rad)
        }
        return out
    }
}
