// Hydro.swift — water physics pieces used by FlightWater (Foundation + simd only, no FlightSim dependency):
//  - wave kinematics of the SAME swell the renderer draws (PlanetSurface.waves, linear-wave particle velocity under
//    the Gerstner surface, decaying e^{−k·depth}, plus Stokes drift): PlanetSurface.waveVelocity / stokesDrift;
//  - slamming (water impact) pressure on a hull slice vs approach speed and contact angle: von Kármán / Wagner with an
//    air-cushion acoustic cap (Hydro.slamPressure);
//  - per-section water state: internal air left (flooding of open bays over seconds, breached tanks through a hole by
//    the orifice law), breach / break flags, peak impact pressure (Hydro.SectionWater, Hydro.flood).
// Mirrored in tools/tsr_harness/tsr_water.py.

import Foundation
import simd

extension PlanetSurface {
    /// Water particle velocity (world pad frame x east, y up, z south; m/s) of the drawn swell at world point p (only
    /// x, z used), `depth` metres below the local surface, time t. Linear (Airy) kinematics of η = Σ a sin θ:
    /// horizontal u = Σ a ω sin θ k̂, vertical w = ∂η/∂t = −Σ a ω cos θ, each × e^{−k depth}.
    static func waveVelocity(world p: DVec3, depth: Double, time t: Double) -> DVec3 {
        var v = DVec3(0, 0, 0)
        let d: Double = max(depth, 0)
        for w in waves {
            let kx: Double = w.k.x * p.x
            let kz: Double = w.k.y * p.z
            let th: Double = kx + kz - w.omega * t
            let kl: Double = 2 * Double.pi / w.lambda
            let decay: Double = exp(-kl * d)
            let aw: Double = w.amp * w.omega * decay
            let sn: Double = sin(th)
            let horiz: Double = aw * sn / kl
            v.x += horiz * w.k.x
            v.z += horiz * w.k.y
            v.y -= aw * cos(th)
        }
        return v
    }

    /// Stokes drift of the swell at depth (world x, z; m/s): Σ a² ω k e^{−2k depth} along k̂ — the slow net push of the
    /// waves that makes floating debris wander downwind.
    static func stokesDrift(depth: Double) -> DVec3 {
        var v = DVec3(0, 0, 0)
        let d: Double = max(depth, 0)
        for w in waves {
            let kl: Double = 2 * Double.pi / w.lambda
            let mag: Double = w.amp * w.amp * w.omega * exp(-2 * kl * d)
            v.x += mag * w.k.x
            v.z += mag * w.k.y
        }
        return v
    }
}

enum Hydro {
    static let rho = 1025.0
    static let soundSpeed = 1_480.0
    /// Air cushioning: a flat face never sees the full water-hammer pressure ρ c v (trapped air, hull flex).
    static let cushion = 0.25
    /// Cylinder (side-on) slamming coefficient, von Kármán: p = ½ ρ π v².
    static let cylinderSlam = Double.pi
    /// Below this approach speed nothing slams (bobbing on the swell).
    static let slamMinSpeed = 2.0
    /// Open bays (skirts, interstages, fairing halves) flood with this time constant once under water (s).
    static let openFloodTau = 8.0
    /// Drain time constant when an open bay is lifted clear (s).
    static let drainTau = 4.0
    /// Hole area of a breached tank (m²) and its discharge coefficient.
    static let breachArea = 0.35
    static let breachCd = 0.6

    /// Peak impact pressure (Pa) on a slice entering the water at approach speed v (m/s, normal to the surface).
    /// `faceAngle`: angle between the entering face and the water surface (rad): 0 = flat (end-on face or belly flop
    /// on a flat panel), use nil for a cylinder side. Wagner: Cp = π² / (4 tan² β), capped by the cushioned acoustic
    /// limit cushion · ρ c v.
    static func slamPressure(speed v: Double, faceAngle: Double?) -> Double {
        guard v > slamMinSpeed else { return 0 }
        let dyn: Double = 0.5 * rho * v * v
        let acoustic: Double = cushion * rho * soundSpeed * v
        guard let beta = faceAngle else { return min(dyn * cylinderSlam, acoustic) }
        let b: Double = max(beta, 2 * Double.pi / 180)
        let tb: Double = tan(b)
        let cp: Double = Double.pi * Double.pi / (4 * tb * tb)
        return min(dyn * max(cp, cylinderSlam), acoustic)
    }

    /// Water state of one hull section. Two air pools: the sealed share of the enclosed volume (tanks: watertight
    /// until breached, then flooding through the hole) and the open share (skirts, interstages, bells, fairing
    /// interiors: trapped air that floods over seconds once under water and drains when lifted clear).
    struct SectionWater {
        var airSealed: Double = 1                 // 0..1 of the sealed share still air
        var airOpen: Double = 1                   // 0..1 of the open share still air
        var breached = false                      // hole in a sealed section: floods through it
        var broken = false                        // broken up (slam / heat): the whole volume is open and floods fast
        var wet: Double = 0                       // submerged share last step (slamming: only on entry)
        var peakSlam: Double = 0                  // Pa
        var slamNow: Double = 0                   // Pa, impact pressure this step (FlightSim turns it into damage)

        /// Buoyant share of the enclosed volume now.
        func air(sealed: Double) -> Double {
            let s: Double = broken ? 0 : sealed
            return s * airSealed + (1 - s) * airOpen
        }
    }

    /// Broken sections flood this fast (s).
    static let brokenFloodTau = 1.5

    /// Flood one section for dt: `submerged` share under water, `depth` of its deepest wetted point below the surface
    /// (m), enclosed volume V (m³), sealed share (1 tanks, 0 open bays).
    static func flood(_ w: inout SectionWater, sealed: Double, submerged: Double, depth: Double, volume V: Double, dt: Double) {
        let under = submerged > 0.02
        let tau: Double = w.broken ? brokenFloodTau : openFloodTau
        if under {
            let k: Double = 1 - exp(-dt * submerged / tau)
            w.airOpen -= w.airOpen * k
            if w.broken { w.airSealed -= w.airSealed * k }
        } else if !w.broken {
            let k: Double = 1 - exp(-dt / drainTau)
            w.airOpen += (1 - w.airOpen) * k
        }
        // breached sealed volume: orifice inflow Q = Cd A √(2 g h)
        let vs: Double = sealed * V
        if w.breached && !w.broken && under && vs > 1e-6 {
            let h: Double = max(depth, 0.1)
            let q: Double = breachCd * breachArea * (2 * 9.81 * h).squareRoot()
            w.airSealed = max(0, w.airSealed - q * dt / vs)
        }
        w.airOpen = min(max(w.airOpen, 0), 1)
        w.airSealed = min(max(w.airSealed, 0), 1)
    }
}
