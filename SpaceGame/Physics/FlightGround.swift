import Foundation
import simd

// Solid-ground contact for FlightSim bodies (Foundation + simd only).
// The planet is solid everywhere: dry land and the seafloor are one surface, PlanetSurface.groundClearance /
// groundNormal, the same query the terrain mesh is built from. Water is a separate system (FlightWater) layered on top.
//
// Frames: FlightSim integrates in ECI (Earth spins about +z at OrbitFrames.earthRate). PlanetSurface works in the
// Earth-fixed, Earth-centred pad frame (x east, y up, z south at the pad). Contact velocities are measured relative
// to the rotating ground (v − ωE × r), so friction drags a body into co-rotation; once it is still it sleeps on an
// Earth-fixed pose (FlightBody.rest*) and is carried round with the Earth exactly (no drift).

enum FlightGround {
    /// Penalty spring per contact point: natural frequency for the point's effective mass (rad/s). ω·dt = 0.4 at
    /// 50 Hz (≈ 0.8 with four points carrying).
    static let omega0 = 20.0
    /// Coefficient of restitution of a hard landing (≈ 0.1) → damping ratio ζ = −ln e / √(π² + ln² e) ≈ 0.59.
    static let restitution = 0.1
    static var zeta: Double { let l = log(restitution); return -l / (Double.pi * Double.pi + l * l).squareRoot() }
    static let mu = 0.6                       // Coulomb friction
    static let sleepSpeed = 0.05              // m/s, relative to the ground
    static let sleepRate = 0.01               // rad/s, relative to the ground
    static let sleepTime = 1.0                // s still before sleeping
    static let maxSpin = 30.0                 // rad/s relative to the Earth: guard for the explicit gyro term
    /// Above this approach speed (m/s) a point's approach is removed at the velocity level in one step: the
    /// explicit 50 Hz penalty spring alone let a 139 m/s banana bury itself metres deep and rebound at ~0.4.
    static let hardHit = 2.0
    /// The most the penalty spring may push a point out by itself (m/s): penetration recovery, not a launch.
    static let pushOut = 1.0
    /// Rolling resistance (sand / sediment): round bodies stop on slopes below ~3.4° and can sleep.
    static let rollingResistance = 0.06

    static var earthW: DVec3 { DVec3(0, 0, OrbitFrames.earthRate) }

    // MARK: frames

    /// ECI point → Earth-fixed, Earth-centred pad frame (what PlanetSurface takes).
    static func earthFixed(_ p: DVec3, time t: Double) -> DVec3 {
        OrbitFrames.padPosition(p, time: t) + DVec3(0, OrbitFrames.earthRadius, 0)
    }

    /// Earth-fixed pad-frame vector → ECI vector (inverse of OrbitFrames.padVector).
    static func eciVector(_ v: DVec3, time t: Double) -> DVec3 {
        let e = OrbitFrames.east0 * v.x + OrbitFrames.up0 * v.y + OrbitFrames.south0 * v.z
        return OrbitFrames.rotZ(OrbitFrames.earthRate * t, e)
    }

    /// Earth-fixed, Earth-centred pad-frame point → ECI.
    static func eciPoint(_ q: DVec3, time t: Double) -> DVec3 {
        eciVector(q - DVec3(0, OrbitFrames.earthRadius, 0), time: t) + OrbitFrames.rotZ(OrbitFrames.earthRate * t, OrbitFrames.up0) * OrbitFrames.earthRadius
    }

    // MARK: geometry

    /// Hull radius of a segment (m).
    static func radius(_ s: FlightSegment) -> Double {
        s.spec.name == "payload" && s.spec.radius < 0.05 ? StackAssembly.bananaLength * 0.1 : s.spec.radius
    }

    /// Contact points of a segment in the BODY frame. The hull: its two end rings (4 fixed points each: the stance
    /// standing up) plus, at stations along the outer mold line (each profile point and at most every 6 m between),
    /// the ring's lowest point toward the ground and two neighbours ±25° — so a hull lying on its side rests on its
    /// skin at any roll angle and along its whole length, instead of sinking up to 0.3 r between four fixed points at
    /// the ends. Engines (`engines`): the lowest point of every nozzle exit rim, since the bells hang below the hull
    /// (off on the launch mount, where the bells sit inside the mount's opening). `downBody` = local ground-down,
    /// body frame.
    static func contactPoints(_ s: FlightSegment, downBody: DVec3 = DVec3(0, -1, 0), engines: Bool = false) -> [DVec3] {
        let r = radius(s), L = s.spec.length
        var out: [DVec3] = []
        for y in [0.0, L] {
            for (x, z) in [(r, 0.0), (-r, 0.0), (0.0, r), (0.0, -r)] {
                if s.spec.side != 0 && x * s.spec.side < 0 { continue }
                out.append(s.toBody(DVec3(x, y, z)))
            }
        }
        if s.spec.side != 0 {
            out.append(s.toBody(DVec3(0, L, 0)))   // the nose tip
            return out
        }
        // ground-down in the segment frame, projected on the hull cross-section
        let dSeg = simd_act(s.rotation.inverse, downBody)
        let hl = (dSeg.x * dSeg.x + dSeg.z * dSeg.z).squareRoot()
        if hl > 0.05 && L > 0.5 {
            let ux = dSeg.x / hl, uz = dSeg.z / hl
            // stations: the mold line's own points, subdivided to ≤ 6 m
            let prof = s.spec.name == "payload" ? [SIMD2(0.0, r), SIMD2(L, r)] : s.spec.profile
            var stations: [SIMD2<Double>] = []
            for k in 0..<prof.count {
                let a = prof[k]
                stations.append(a)
                if k + 1 < prof.count {
                    let b = prof[k + 1]
                    let n = Int(((b.x - a.x) / 6.0).rounded(.up))
                    if n > 1 {
                        for i in 1..<n {
                            let t = Double(i) / Double(n)
                            stations.append(a + (b - a) * t)
                        }
                    }
                }
            }
            let c25 = cos(0.436), s25 = sin(0.436)
            for st in stations where st.x >= -0.01 && st.x <= L + 0.01 && st.y > 0.05 {
                let rr = s.spec.name == "payload" ? r : st.y
                out.append(s.toBody(DVec3(ux * rr, st.x, uz * rr)))
                out.append(s.toBody(DVec3((ux * c25 - uz * s25) * rr, st.x, (ux * s25 + uz * c25) * rr)))
                out.append(s.toBody(DVec3((ux * c25 + uz * s25) * rr, st.x, (-ux * s25 + uz * c25) * rr)))
            }
        }
        if engines {
            for e in s.spec.engines {
                let re = (e.def?.exitDiameterM ?? 1.33) * 0.5
                if hl > 0.05 {
                    out.append(s.toBody(e.exit + DVec3(dSeg.x / hl * re, 0, dSeg.z / hl * re)))
                } else {
                    out.append(s.toBody(e.exit))
                }
            }
        }
        return out
    }

    // MARK: contact

    struct Result {
        var force = DVec3.zero        // ECI
        var torque = DVec3.zero       // body frame, about the CoM
        var touching = false
        var impactSpeed = 0.0         // largest approach speed of a touching point (m/s)
    }

    /// Penalty + friction contact of every hull point against the solid ground (land or seafloor).
    /// `extAccel`: ECI acceleration from every non-contact force (gravity, thrust, aero, water), so friction and
    /// rolling resistance can hold a body still against it (static hold: no creep, so it can sleep).
    /// The separating speed a point gets is capped at restitution × the episode's approach speed.
    static func contact(_ b: FlightBody, time t: Double, extAccel: DVec3 = .zero) -> Result {
        var res = Result()
        // highest ground is ~1.5 km: skip the terrain queries while the whole body is well above it
        // (the launch mount tops out at OrbitFrames.mountHeight, far below that)
        if b.altitude - b.length > 2_000 { return res }
        let m = b.mass, com = b.com, I = b.inertia
        let qInv = b.orientation.inverse
        /// Effective mass of the body at body point d along world direction u (1/m + (d×u)·I⁻¹(d×u))⁻¹: the spring
        /// and damper are sized per point from it, so a tiny-inertia body (the banana) stays stable at 50 Hz.
        func mEff(_ d: DVec3, _ u: DVec3) -> Double {
            let x = simd_cross(d, simd_act(qInv, u))
            return 1 / (1 / m + simd_reduce_add(x * x / I))
        }
        let wW = simd_act(b.orientation, b.omega)
        let comW = b.comWorld
        // pass 1: penetrating points (ground-down in the body frame picks each hull ring's lowest point; the engine
        // bells count everywhere but on the launch mount)
        let downBody = simd_act(qInv, -comW / max(simd_length(comW), 1))
        let comLocal = earthFixed(comW, time: t) - DVec3(0, OrbitFrames.earthRadius, 0)
        let offMount = comLocal.x * comLocal.x + comLocal.z * comLocal.z > 30 * 30
        var hits: [(pb: DVec3, pW: DVec3, clr: Double, n: DVec3, r: Double)] = []
        for s in b.segments {
            let rs = radius(s)
            for pb in contactPoints(s, downBody: downBody, engines: offMount) {
                let pW = b.toWorld(pb)
                let q = earthFixed(pW, time: t)
                var clr = PlanetSurface.groundClearance(q)
                var nE: DVec3? = nil
                // the launch mount (plinth deck + hold-down clamp ring) is solid ground too: the stack stands on it
                let local: DVec3 = q - DVec3(0, OrbitFrames.earthRadius, 0)
                if let m = LaunchMount.contact(local), m.clearance < clr { clr = m.clearance; nE = m.normal }
                if clr >= 0 { continue }
                let nrm: DVec3 = nE ?? PlanetSurface.groundNormal(q / simd_length(q))
                hits.append((pb, pW, clr, eciVector(nrm, time: t), rs))
            }
        }
        if hits.isEmpty { b.contactApproach = 0; return res }
        res.touching = true
        // approach speed of this contact episode (largest since first touch): rebound is capped to e × it
        for h in hits {
            let vRel = b.velocity + simd_cross(wW, h.pW - comW) - simd_cross(earthW, h.pW)
            res.impactSpeed = max(res.impactSpeed, -simd_dot(vRel, h.n))
        }
        b.contactApproach = max(b.contactApproach, res.impactSpeed)
        // pass 2: each point carries 1/N of its effective mass, so the body's total contact frequency stays ω0
        // however many points touch (8 coincident points on the banana would otherwise be √8 × stiffer)
        let share = 1 / Double(hits.count)
        let dt = FlightSim.dt
        var mRoll = 0.0
        var nSum = DVec3.zero
        for h in hits {
            let d = h.pb - com, n = h.n
            let vRel = b.velocity + simd_cross(wW, h.pW - comW) - simd_cross(earthW, h.pW)
            let vn = simd_dot(vRel, n)
            let me = mEff(d, n) * share
            let pen = -h.clr
            var fn = max(0, me * omega0 * omega0 * pen - 2 * zeta * me * omega0 * vn)
            if -vn > hardHit { fn = max(fn, me * (-vn) / dt) }                       // stop a hard approach this step
            let vSep = max(restitution * b.contactApproach, min(omega0 * pen, pushOut))
            fn = min(fn, me * max(vSep - vn, 0) / dt)                                // never out faster than e × approach
            mRoll += rollingResistance * fn * h.r
            nSum += n
            var f = n * fn
            // friction: Coulomb, at most what stops the point's PREDICTED slip this step (static hold, no creep)
            let vp = vRel + extAccel * dt
            let vt = vp - n * simd_dot(vp, n)
            let vts = simd_length(vt)
            if vts > 1e-9 {
                let mt = mEff(d, vt / vts) * share
                f -= vt * (min(mu * fn, mt * vts / dt) / vts)
            }
            res.force += f
            res.torque += simd_cross(d, simd_act(qInv, f))
        }
        // rolling resistance: one torque against the rolling rate (relative to the Earth, about axes in the ground
        // plane), at most what stops it this step after the other contact torques
        let nl = simd_length(nSum)
        if nl > 1e-9 && mRoll > 0 {
            let nb = simd_act(qInv, nSum / nl)
            let wRel = b.omega - simd_act(qInv, earthW)
            let wp = wRel + res.torque / I * dt
            let wt = wp - nb * simd_dot(wp, nb)
            let wts = simd_length(wt)
            if wts > 1e-12 {
                let u = wt / wts
                let iAx = 1 / simd_reduce_add(u * u / I)
                res.torque -= u * min(mRoll, iAx * wts / dt)
            }
        }
        return res
    }

    // MARK: sleeping on the rotating Earth

    /// Velocity of the CoM relative to the ground, and angular rate relative to the Earth (rad/s).
    static func relativeMotion(_ b: FlightBody) -> (Double, Double) {
        let v = simd_length(b.velocity - simd_cross(earthW, b.comWorld))
        let w = simd_length(simd_act(b.orientation, b.omega) - earthW)
        return (v, w)
    }

    /// Freeze the body's current pose in the Earth-fixed frame.
    static func sleep(_ b: FlightBody, time t: Double) {
        b.resting = true
        b.restPosition = OrbitFrames.padPosition(b.position, time: t)
        b.restOrientation = OrbitFrames.padOrientation(b.orientation, time: t)
        carry(b, time: t)
    }

    /// Place a sleeping body on its Earth-fixed pose at time t (co-rotating with the Earth).
    static func carry(_ b: FlightBody, time t: Double) {
        b.orientation = simd_quatd(angle: OrbitFrames.earthRate * t, axis: DVec3(0, 0, 1)) * OrbitFrames.qPad0 * b.restOrientation
        b.position = eciVector(b.restPosition, time: t) + OrbitFrames.rotZ(OrbitFrames.earthRate * t, OrbitFrames.up0) * OrbitFrames.earthRadius
        b.velocity = simd_cross(earthW, b.comWorld)
        b.omega = simd_act(b.orientation.inverse, earthW)
        b.altitude = simd_length(b.comWorld) - OrbitFrames.earthRadius
    }
}
