import Foundation
import simd

// Solid-ground contact for F9Flight bodies (Foundation + simd only).
// The planet is solid everywhere: dry land and the seafloor are one surface, PlanetSurface.groundClearance /
// groundNormal, the same query the terrain mesh is built from. Water is a separate system (F9Water) layered on top.
//
// Frames: F9Flight integrates in ECI (Earth spins about +z at F9Frames.earthRate). PlanetSurface works in the
// Earth-fixed, Earth-centred pad frame (x east, y up, z south at the pad). Contact velocities are measured relative
// to the rotating ground (v − ωE × r), so friction drags a body into co-rotation; once it is still it sleeps on an
// Earth-fixed pose (F9Body.rest*) and is carried round with the Earth exactly (no drift).

enum F9Ground {
    /// Penalty spring: natural frequency of the body on ~4 carrying points (rad/s). ω·dt = 0.4 at 50 Hz.
    static let omega0 = 20.0
    /// Coefficient of restitution of a hard landing (≈ 0.1) → damping ratio ζ = −ln e / √(π² + ln² e) ≈ 0.59.
    static let restitution = 0.1
    static var zeta: Double { let l = log(restitution); return -l / (Double.pi * Double.pi + l * l).squareRoot() }
    static let mu = 0.6                       // Coulomb friction
    static let sleepSpeed = 0.05              // m/s, relative to the ground
    static let sleepRate = 0.01               // rad/s, relative to the ground
    static let sleepTime = 1.0                // s still before sleeping

    static var earthW: DVec3 { DVec3(0, 0, F9Frames.earthRate) }

    // MARK: frames

    /// ECI point → Earth-fixed, Earth-centred pad frame (what PlanetSurface takes).
    static func earthFixed(_ p: DVec3, time t: Double) -> DVec3 {
        F9Frames.padPosition(p, time: t) + DVec3(0, F9Frames.earthRadius, 0)
    }

    /// Earth-fixed pad-frame vector → ECI vector (inverse of F9Frames.padVector).
    static func eciVector(_ v: DVec3, time t: Double) -> DVec3 {
        let e = F9Frames.east0 * v.x + F9Frames.up0 * v.y + F9Frames.south0 * v.z
        return F9Frames.rotZ(F9Frames.earthRate * t, e)
    }

    /// Earth-fixed, Earth-centred pad-frame point → ECI.
    static func eciPoint(_ q: DVec3, time t: Double) -> DVec3 {
        eciVector(q - DVec3(0, F9Frames.earthRadius, 0), time: t) + F9Frames.rotZ(F9Frames.earthRate * t, F9Frames.up0) * F9Frames.earthRadius
    }

    // MARK: geometry

    /// Hull radius of a segment (m).
    static func radius(_ s: F9Segment) -> Double {
        s.spec.name == "payload" ? F9Assembly.bananaLength * 0.1 : F9Assembly.radius
    }

    /// Contact points of a segment in the BODY frame: a ring of 4 at the base and at the top of its hull cylinder
    /// (convex hull of a cylinder is its two end rings). Fairing halves keep only their own side's outer points.
    static func contactPoints(_ s: F9Segment) -> [DVec3] {
        let r = radius(s), L = s.spec.length
        var out: [DVec3] = []
        for y in [0.0, L] {
            for (x, z) in [(r, 0.0), (-r, 0.0), (0.0, r), (0.0, -r)] {
                if s.spec.side != 0 && x * s.spec.side < 0 { continue }
                out.append(s.toBody(DVec3(x, y, z)))
            }
        }
        if s.spec.side != 0 { out.append(s.toBody(DVec3(0, L, 0))) }   // the nose tip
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
    static func contact(_ b: F9Body, time t: Double) -> Result {
        var res = Result()
        // highest ground is ~1.5 km: skip the terrain queries while the whole body is well above it
        if b.altitude - b.length > 2_000 { return res }
        let m = b.mass, com = b.com
        let kPt = m * omega0 * omega0 / 4
        let cPt = 2 * zeta * m * omega0 / 4
        let wW = simd_act(b.orientation, b.omega)
        let comW = b.comWorld
        for s in b.segments {
            for pb in contactPoints(s) {
                let pW = b.toWorld(pb)
                let q = earthFixed(pW, time: t)
                let clr = PlanetSurface.groundClearance(q)
                if clr >= 0 { continue }
                let nE = PlanetSurface.groundNormal(q / simd_length(q))
                let n = eciVector(nE, time: t)
                let vPt = b.velocity + simd_cross(wW, pW - comW)
                let vRel = vPt - simd_cross(earthW, pW)
                let vn = simd_dot(vRel, n)
                res.touching = true
                res.impactSpeed = max(res.impactSpeed, -vn)
                let fn = max(0, kPt * (-clr) - cPt * vn)
                var f = n * fn
                let vt = vRel - n * vn
                let vts = simd_length(vt)
                if vts > 1e-9 {
                    f -= vt * (min(mu * fn, cPt * vts) / vts)
                }
                res.force += f
                let fb = simd_act(b.orientation.inverse, f)
                res.torque += simd_cross(pb - com, fb)
            }
        }
        return res
    }

    // MARK: sleeping on the rotating Earth

    /// Velocity of the CoM relative to the ground, and angular rate relative to the Earth (rad/s).
    static func relativeMotion(_ b: F9Body) -> (Double, Double) {
        let v = simd_length(b.velocity - simd_cross(earthW, b.comWorld))
        let w = simd_length(simd_act(b.orientation, b.omega) - earthW)
        return (v, w)
    }

    /// Freeze the body's current pose in the Earth-fixed frame.
    static func sleep(_ b: F9Body, time t: Double) {
        b.resting = true
        b.restPosition = F9Frames.padPosition(b.position, time: t)
        b.restOrientation = F9Frames.padOrientation(b.orientation, time: t)
        carry(b, time: t)
    }

    /// Place a sleeping body on its Earth-fixed pose at time t (co-rotating with the Earth).
    static func carry(_ b: F9Body, time t: Double) {
        b.orientation = simd_quatd(angle: F9Frames.earthRate * t, axis: DVec3(0, 0, 1)) * F9Frames.qPad0 * b.restOrientation
        b.position = eciVector(b.restPosition, time: t) + F9Frames.rotZ(F9Frames.earthRate * t, F9Frames.up0) * F9Frames.earthRadius
        b.velocity = simd_cross(earthW, b.comWorld)
        b.omega = simd_act(b.orientation.inverse, earthW)
        b.altitude = simd_length(b.comWorld) - F9Frames.earthRadius
    }
}
