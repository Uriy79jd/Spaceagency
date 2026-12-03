// RigidBody.swift — rotational dynamics for the flight sim: Euler's equations with a full (non-diagonal) inertia
// tensor, I·ω̇ = τ − ω × (I·ω), integrated with RK4 (sub-stepped when the body spins fast), and the attitude update by
// the exact exponential map of the body rate (unit quaternion, renormalised). Body frame throughout.
// Depends on: InertiaTensor (+ inverse, MassProperties.swift). Foundation + simd only.
// FlightSim uses `step` (attitude and rate in one RK4); stepOmega / stepOrientation are the split forms.
//
// Why RK4 on ω: the explicit gyro term of the old semi-implicit Euler step was unstable on slender tumbling debris
// (Iyy ≪ Ixx); RK4 conserves |L| and the energy of a torque-free body to ~1e-9 per revolution at 50 Hz (harness check
// "torque-free precession"), and the sub-step keeps |ω|·h ≤ 0.2 rad.
// Variable mass: I changes every step as propellant drains (FlightBody.updateMass). The step integrates ω with the
// current I; the −İ·ω term is dropped (it is of the same order as, and opposite to, jet damping, which is not
// modelled either).

import Foundation
import simd

enum RigidBody {
    /// ω̇ from Euler's equations.
    @inline(__always)
    static func omegaDot(_ w: DVec3, torque: DVec3, inertia I: InertiaTensor, inverse Iinv: InertiaTensor) -> DVec3 {
        let L: DVec3 = I.apply(w)
        let gyro: DVec3 = simd_cross(w, L)
        return Iinv.apply(torque - gyro)
    }

    /// Advance the body rate ω (rad/s, body frame) by dt under a constant body torque.
    static func stepOmega(_ w0: DVec3, torque: DVec3, inertia I: InertiaTensor, inverse Iinv: InertiaTensor, dt: Double) -> DVec3 {
        let spin: Double = simd_length(w0)
        let n: Int = max(1, min(32, Int((spin * dt / 0.2).rounded(.up))))
        let h: Double = dt / Double(n)
        var w = w0
        for _ in 0..<n {
            let k1: DVec3 = omegaDot(w, torque: torque, inertia: I, inverse: Iinv)
            let k2: DVec3 = omegaDot(w + k1 * (h / 2), torque: torque, inertia: I, inverse: Iinv)
            let k3: DVec3 = omegaDot(w + k2 * (h / 2), torque: torque, inertia: I, inverse: Iinv)
            let k4: DVec3 = omegaDot(w + k3 * h, torque: torque, inertia: I, inverse: Iinv)
            let sum: DVec3 = k1 + k2 * 2 + k3 * 2 + k4
            w += sum * (h / 6)
        }
        return w
    }

    /// Advance attitude and rate together (RK4 on (q, ω), q̇ = ½ q ⊗ ω, sub-stepped like stepOmega): the attitude
    /// follows the same intermediate rates as ω, so the world angular momentum of a torque-free body stays put.
    static func step(_ q0: simd_quatd, _ w0: DVec3, torque: DVec3, inertia I: InertiaTensor, inverse Iinv: InertiaTensor,
                     dt: Double) -> (simd_quatd, DVec3) {
        let spin: Double = simd_length(w0)
        let n: Int = max(1, min(32, Int((spin * dt / 0.2).rounded(.up))))
        let h: Double = dt / Double(n)
        var q = q0
        var w = w0
        @inline(__always) func qdot(_ q: simd_quatd, _ w: DVec3) -> simd_quatd {
            (q * simd_quatd(ix: w.x, iy: w.y, iz: w.z, r: 0)) * 0.5
        }
        for _ in 0..<n {
            let k1w: DVec3 = omegaDot(w, torque: torque, inertia: I, inverse: Iinv)
            let k1q: simd_quatd = qdot(q, w)
            let w2: DVec3 = w + k1w * (h / 2)
            let q2: simd_quatd = q + k1q * (h / 2)
            let k2w: DVec3 = omegaDot(w2, torque: torque, inertia: I, inverse: Iinv)
            let k2q: simd_quatd = qdot(q2, w2)
            let w3: DVec3 = w + k2w * (h / 2)
            let q3: simd_quatd = q + k2q * (h / 2)
            let k3w: DVec3 = omegaDot(w3, torque: torque, inertia: I, inverse: Iinv)
            let k3q: simd_quatd = qdot(q3, w3)
            let w4: DVec3 = w + k3w * h
            let q4: simd_quatd = q + k3q * h
            let k4w: DVec3 = omegaDot(w4, torque: torque, inertia: I, inverse: Iinv)
            let k4q: simd_quatd = qdot(q4, w4)
            let sw: DVec3 = k1w + k2w * 2 + k3w * 2 + k4w
            let sq: simd_quatd = k1q + k2q * 2 + k3q * 2 + k4q
            w += sw * (h / 6)
            q = simd_normalize(q + sq * (h / 6))
        }
        return (q, w)
    }

    /// Rotate a body→world quaternion by body rate ω over dt (exact for constant ω): q ← q · exp(ω dt / 2).
    static func stepOrientation(_ q: simd_quatd, omega w: DVec3, dt: Double) -> simd_quatd {
        let wl: Double = simd_length(w)
        let half: Double = 0.5 * wl * dt
        if half < 1e-12 { return q }
        let s: Double = sin(half) / wl
        let dq = simd_quatd(ix: w.x * s, iy: w.y * s, iz: w.z * s, r: cos(half))
        return simd_normalize(q * dq)
    }

    /// Angular momentum in the world frame (body→world q), kg·m²/s.
    static func angularMomentumWorld(_ q: simd_quatd, omega w: DVec3, inertia I: InertiaTensor) -> DVec3 {
        simd_act(q, I.apply(w))
    }

    /// Rotational kinetic energy ½ ωᵀ I ω.
    static func rotationalEnergy(omega w: DVec3, inertia I: InertiaTensor) -> Double {
        0.5 * simd_dot(w, I.apply(w))
    }
}
