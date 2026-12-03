// RigidBody.swift — rotational dynamics for the flight sim: Euler's equations with a full (non-diagonal) inertia
// tensor, I·ω̇ = τ − ω × (I·ω), integrated with RK4 (sub-stepped when the body spins fast), and the attitude update by
// the exact exponential map of the body rate (unit quaternion, renormalised). Body frame throughout.
// Depends on: InertiaTensor (+ inverse, MassProperties.swift). Foundation + simd only.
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
