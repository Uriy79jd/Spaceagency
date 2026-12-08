// Slosh.swift — propellant motion inside one tank, two parts per tank:
//  • lateral slosh: the first sloshing mode as a spring–mass (mechanical analogue of a cylindrical tank, Abramson
//    NASA SP-106 / Dodge 2000). Mode root ξ₁₁ = 1.841; slosh-mass share m₁/m_L = 2·tanh(ξh/R) / (ξ(ξ²−1)·h/R);
//    natural frequency ω² = (ξ·a/R)·tanh(ξh/R) with a the settling acceleration; damping = smooth wall + ring
//    baffles (Miles: ζ = 2.83·e^(−4.6 d/R)·(w/R)^1.5, d = depth of the nearest submerged baffle). Driven by the tank's
//    own acceleration (vehicle linear + angular acceleration + centripetal at the tank) and Coriolis.
//  • axial settling (ullage): how far the liquid bulk has lifted off the aft dome. Under thrust it sits on the outlet;
//    in free fall it floats (MECO rebound, a flip's centrifugal pull on a forward tank), and an RCS / ullage burn or
//    a separation push settles it again. An engine cannot start with gas at its feed outlet.
// Under steady thrust ω is high (stiff, tiny offsets, no force); in coast / flip ω → 0 and the liquid wanders.
// Foundation + simd only; per tank per step: a few flops (substepped only when ω·dt is large).

import Foundation
import simd

/// Ring-baffle layout of a tank (0 spacing = smooth wall).
struct BaffleSpec: Equatable {
    var spacing: Double = 0              // m between rings along the barrel
    var widthRatio: Double = 0.12        // ring width / tank radius
    static let none = BaffleSpec(spacing: 0, widthRatio: 0)
}

/// Dynamic state of the liquid in one tank (tank frame: +Y toward the nose, x / z lateral).
struct SloshState: Equatable {
    var q = SIMD2<Double>(0, 0)          // m, slosh-mass lateral displacement (x, z) from the tank axis
    var qDot = SIMD2<Double>(0, 0)       // m/s
    var u: Double = 0                    // m, liquid bulk lifted off the aft dome (0 = settled on the outlet)
    var uDot: Double = 0                 // m/s
    var recentAxial: Double = 9.8        // m/s², decaying peak of the settling acceleration (MECO rebound)
    var rebounded = false
    // last-step outputs
    var force = DVec3.zero               // N, tank frame: slosh force on the structure beyond rigid-body motion
    var springForce = DVec3.zero         // N, tank frame: spring + damper pull of the slosh mass on the structure
    var omegaN: Double = 0               // rad/s, lateral natural frequency
    var zeta: Double = 0                 // lateral damping ratio
    var massFraction: Double = 0         // slosh mass / liquid mass
    var sloshHeight: Double = 0          // m above the liquid bottom where the slosh mass rides
    var axial: Double = 9.8              // m/s², settling acceleration at the tank (+ = liquid pushed aft)

    /// Liquid covers the outlet: 1 settled … 0 gas at the outlet (bulk lifted > 0.15 m).
    var settled: Double { clampd(1 - (u - 0.05) / 0.10, 0, 1) }

    /// Fuel slosh off: drop the lateral mode (offset, rate, forces, riding mass); the axial settling state stays.
    mutating func clearLateral() {
        q = .zero
        qDot = .zero
        force = .zero
        springForce = .zero
        massFraction = 0
    }
}

/// What the tank feels this step (tank frame).
struct SloshInput {
    var axial: Double                    // m/s², settling acceleration along +Y at the tank (+ = toward the nose)
    var lateral: SIMD2<Double>           // m/s², tank-wall lateral acceleration (x, z) at the slosh-mass height
    var linearLateral: SIMD2<Double>     // m/s², the vehicle CoM's share of it (no rotation terms)
    var rate: DVec3                      // rad/s, angular velocity (tank frame), for Coriolis
}

enum SloshModel {
    static let xi = 1.841                // first antisymmetric mode root of J1'
    static let smoothWallZeta = 0.005    // bare-wall viscous damping ratio
    static let freeDrag = 0.05           // 1/s: residual viscous drag on the slosh mass in free fall (ω → 0)
    static let axialDrag = 0.4           // 1/s: drag on the floating bulk (baffles, wall film)
    static let rebound = 0.0015          // s: MECO rebound speed per m/s² of lost settling acceleration
    static let wallFraction = 0.7        // slosh mass travel limit, fraction of the radius
    static let minStructureInertia = 0.5 // pitch / yaw inertia the structure keeps when slosh masses ride (≤ 2× rate gain)

    /// Mode parameters for a liquid column of height h in a tank of radius R under settling acceleration a.
    static func parameters(radius R: Double, height h: Double, accel a: Double, baffles: BaffleSpec)
        -> (fraction: Double, omega: Double, zeta: Double, height: Double) {
        guard h > 1e-3, R > 1e-3 else { return (0, 0, smoothWallZeta, 0) }
        let x: Double = xi * h / R
        let th: Double = tanh(x)
        let denom: Double = xi * (xi * xi - 1) * h / R
        let frac: Double = min(0.8, 2 * th / denom)
        let w2: Double = xi * abs(a) / R * th
        let w: Double = w2.squareRoot()
        var z: Double = smoothWallZeta
        if baffles.spacing > 0.05 && h >= baffles.spacing {
            let k: Double = (h / baffles.spacing).rounded(.down)
            let d: Double = h - k * baffles.spacing                       // surface → nearest ring below it
            let wr: Double = pow(max(baffles.widthRatio, 0), 1.5)
            z += 2.83 * exp(-4.6 * d / R) * wr
        }
        let hs: Double = h - R / xi * tanh(x / 2)                          // slosh-mass height above the liquid bottom
        return (frac, w, min(z, 0.35), max(hs, h * 0.5))
    }

    /// Advance one tank's liquid by dt. `liquid` kg in a column of height h; `travel` = barrel height − h (how far the
    /// bulk can lift). Writes the force on the structure into s.force.
    static func step(_ s: inout SloshState, input: SloshInput, liquid m: Double, radius R: Double, height h: Double,
                     travel: Double, baffles: BaffleSpec, dt: Double) {
        s.axial = input.axial
        // --- axial settling -------------------------------------------------------------------------------
        let a: Double = input.axial
        s.recentAxial = max(a, s.recentAxial * exp(-dt / 0.5))
        if a > 3 { s.rebounded = false }
        if s.u <= 0 && a < 0.3 && s.recentAxial > 3 && !s.rebounded {
            s.rebounded = true
            s.uDot = max(s.uDot, min(0.25, rebound * s.recentAxial))         // MECO rebound: the liquid lifts off
        }
        let uMax: Double = max(travel, 0)
        if s.u <= 0 && s.uDot <= 0 && a >= 0 {
            s.u = 0; s.uDot = 0                                              // resting on the aft dome
        } else {
            let uAcc: Double = -a - axialDrag * s.uDot
            s.uDot += uAcc * dt
            s.u += s.uDot * dt
            if s.u <= 0 { s.u = 0; if s.uDot < 0 { s.uDot = 0 } }
            if s.u >= uMax { s.u = uMax; if s.uDot > 0 { s.uDot = 0 } }
        }
        // --- lateral slosh (spring–mass) ------------------------------------------------------------------
        let p = parameters(radius: R, height: h, accel: min(abs(a), 100), baffles: baffles)   // ≤ 10 g: bounded stiffness
        s.omegaN = p.omega; s.zeta = p.zeta; s.massFraction = p.fraction; s.sloshHeight = p.height
        let ms: Double = m * p.fraction
        let w: Double = p.omega
        let c: Double = 2 * p.zeta * w + freeDrag
        let nf: Double = min(8, max(1, (w * dt / 0.3).rounded(.up)))
        let n: Int = nf.isFinite ? Int(nf) : 1
        let hdt: Double = dt / Double(n)
        let qMax: Double = wallFraction * R
        let wy: Double = input.rate.y
        for _ in 0..<n {
            // Coriolis −2 Ω × q̇ (lateral part: the spin about the tank axis)
            let cor = SIMD2<Double>(2 * wy * s.qDot.y, -2 * wy * s.qDot.x)
            let spring: SIMD2<Double> = s.q * (-w * w)
            let damp: SIMD2<Double> = s.qDot * (-c)
            let qAcc: SIMD2<Double> = spring + damp - input.lateral - cor
            s.qDot += qAcc * hdt
            s.q += s.qDot * hdt
            let r: Double = simd_length(s.q)
            if r > qMax {
                let nrm: SIMD2<Double> = s.q / r
                s.q = nrm * qMax
                let vr: Double = simd_dot(s.qDot, nrm)
                if vr > 0 { s.qDot -= nrm * vr }                             // hits the wall: no bounce
            }
        }
        // Force of the slosh mass on the structure: its spring + damper pull, m₁(ω²q + c·q̇). The rigid body already
        // carries the liquid as part of its mass, so the part that merely keeps the slosh mass moving with the vehicle's
        // linear acceleration (m₁·a_lin) is added back: `force` is zero under steady thrust and is what FlightSim adds
        // as a moment. Rotation terms are left to the q dynamics (no explicit angular-acceleration feedback: stable).
        // The bulk's axial motion acts along the tank axis (no moment) and is carried by the CoM shift alone.
        let pull: SIMD2<Double> = (s.q * (w * w) + s.qDot * c) * ms
        let rigid: SIMD2<Double> = input.linearLateral * ms
        let fl: SIMD2<Double> = pull + rigid
        s.springForce = DVec3(pull.x, 0, pull.y)
        s.force = DVec3(fl.x, 0, fl.y)
    }
}
