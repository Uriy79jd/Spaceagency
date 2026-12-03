// F9Flight+PEG.swift — second-stage guidance: Powered Explicit Guidance (pegState / pegInit / pegSolve /
// pegUpdate), s2Guidance to SECO, after-SECO handling and the circularization burn.
// Depends on: F9Tuning (peg* constants), F9Frames, F9Flight+Attitude.
// Naming: "F9*" is the historical name of the TSR / flight sim; F9Flight now flies every craft (see docs/ARCHITECTURE.md).
// Moved verbatim from F9Flight.swift (organize pass); no behaviour change. Foundation + simd only.

import Foundation
import simd

extension F9Flight {

    // MARK: second stage (PEG)

    private struct PEGState { var r: Double; var vr: Double; var vt: Double; var vn: Double; var ve: Double; var a: Double; var rhat: DVec3; var thHat: DVec3 }

    private func pegState(_ b: F9Body) -> PEGState {
        let comW = b.comWorld
        let r = simd_length(comW)
        let (rhat, thHat) = planeFrame(comW)
        let e = rvac
        let ut = upperThrust
        let ve = ut.ve
        let thr = ut.full * clampd(e.sim.throttleCmd, e.sim.def.minThrottle, 1.0)
        let a = max(thr / b.mass, 0.5)
        return PEGState(r: r, vr: simd_dot(b.velocity, rhat), vt: simd_dot(b.velocity, thHat), vn: simd_dot(b.velocity, nHat),
                        ve: ve, a: a, rhat: rhat, thHat: thHat)
    }

    func pegInit() {
        guard let b = bodyU else { return }
        let s = pegState(b)
        let vtT = sqrt(F9Frames.mu / rT)
        let dv0 = (rT * vtT - s.r * s.vt) / ((s.r + rT) / 2) + 0.6 * abs(s.vr)
        let tau = s.ve / s.a
        peg = PEG()
        peg.T = tau * (1 - exp(-dv0 / s.ve))
        peg.t0 = time
        peg.dv = dv0
        for _ in 0..<F9Tuning.pegInitIters { pegUpdate(initial: true) }
    }

    /// One PEG major cycle at time-to-go T: (A, B, T_new, Δv) or nil when the solution is unusable.
    private func pegSolve(_ Tin: Double) -> (Double, Double, Double, Double)? {
        guard let b = bodyU else { return nil }
        let s = pegState(b)
        let tau = s.ve / s.a
        let T = clampd(Tin, 1.0, tau * 0.98)
        let vtT = sqrt(F9Frames.mu / rT)
        let ve = s.ve, r = s.r, vr = s.vr, vt = s.vt, a = s.a
        let b0 = -ve * log(1 - T / tau)
        let b1 = b0 * tau - ve * T
        let c0 = b0 * T - b1
        let c1 = c0 * tau - ve * T * T / 2
        let mb0 = 0.0 - vr
        let mb1 = rT - r - vr * T
        let det = b0 * c1 - b1 * c0
        if abs(det) < 1e-9 { return nil }
        let A = (c1 * mb0 - b1 * mb1) / det
        let B = (-c0 * mb0 + b0 * mb1) / det
        let h = r * vt, hT = rT * vtT, dh = hT - h
        let rbar = (r + rT) / 2
        let C = (F9Frames.mu / (r * r) - vt * vt / r) / a
        let fr = A + C
        let aT = a / (1 - T / tau)
        let CT = (F9Frames.mu / (rT * rT) - vtT * vtT / rT) / aT
        let frT = A + B * T + CT
        let frdot = (frT - fr) / T
        let fth = 1 - fr * fr / 2
        let fthd = -fr * frdot
        let fthdd = -frdot * frdot / 2
        let den = fth + fthd * tau + fthdd * tau * tau
        if abs(den) < 1e-6 { return nil }
        let num: Double = dh / rbar + ve * T * (fthd + fthdd * tau) + fthdd * ve * T * T / 2
        let dv = num / den
        if !(dv > 0) || abs(fr) > F9Tuning.pegFrMax || abs(frT) > F9Tuning.pegFrMax { return nil }
        let Tn = tau * (1 - exp(-dv / ve))
        return (A, B, Tn, dv)
    }

    private func pegUpdate(initial: Bool = false) {
        let tgo = initial ? peg.T : peg.T - (time - peg.t0)
        guard let sol = pegSolve(tgo) else {
            if initial { peg.T *= 1.1 }
            peg.last = time
            if !initial {
                peg.bad += 1; peg.ok = 0
                if peg.bad >= F9Tuning.pegBadLimit && !peg.fallback {
                    peg.fallback = true
                    event("replan", "PEG has no solution from this state: best-effort climb-and-accelerate steering")
                }
            }
            return
        }
        let (A, B, TnRaw, dv) = sol
        if !initial {
            peg.bad = 0; peg.ok += 1
            if peg.fallback && peg.ok >= 4 {
                peg.fallback = false
                event("replan", "PEG re-converged: closed-loop insertion resumed")
            }
        }
        let Tn = tgo + F9Tuning.pegRelax * (TnRaw - tgo)
        peg.A = A; peg.B = B; peg.T = Tn; peg.t0 = time; peg.last = time; peg.dv = dv
        if initial { return }
        peg.good += 1
        guard let b = bodyU else { return }
        let s = pegState(b)
        let need = b.mass * (1 - exp(-dv / s.ve))
        let have = usable(segU, reserve: F9Tuning.s2Reserve)
        peg.short = (peg.good > 5 && need > have) ? peg.short + 1 : 0
        if peg.short >= 3 && rT > F9Frames.earthRadius + F9Tuning.minTargetAlt {
            let old = rT
            rT = max(rT - F9Tuning.retargetStep, F9Frames.earthRadius + F9Tuning.minTargetAlt)
            shortfall = rTNominal - rT
            peg.short = 0
            event("replan", String(format: "S2 propellant short by %.1f t: re-target %.0f -> %.0f km circular", (need - have) / 1000,
                                   (old - F9Frames.earthRadius) / 1000, (rT - F9Frames.earthRadius) / 1000))
        }
    }

    func s2Guidance(_ dt: Double) {
        guard let b = bodyU else { return }
        let e = rvac
        let s = e.sim
        let tgo = peg.T - (time - peg.t0)
        if !peg.frozen && time - peg.last >= F9Tuning.pegCycle {
            if tgo > F9Tuning.pegFreeze { pegUpdate() } else { peg.frozen = true }
        }
        if peg.frozen && tgo < -F9Tuning.pegFreeze && !peg.fallback {
            event("replan", "PEG re-converge (cutoff overdue)")
            pegInit()
        }
        let st = pegState(b)
        let C = (F9Frames.mu / (st.r * st.r) - st.vt * st.vt / st.r) / st.a
        var fr: Double
        if peg.fallback {
            let vrCmd = clampd((rT - st.r) / 40.0, -100.0, 250.0)
            fr = clampd(C + (vrCmd - st.vr) / (st.a * 15.0), -0.3, 0.95)
        } else {
            fr = clampd(peg.A + peg.B * (time - peg.t0) + C, -0.95, 0.95)
        }
        let tg = max(peg.T - (time - peg.t0), 5.0)
        let fn = clampd(-st.vn / (st.a * max(tg, 20.0)), -0.05, 0.05)
        let ft = max(1 - fr * fr - fn * fn, 0.0).squareRoot()
        let d = st.rhat * fr + st.thHat * ft + nHat * fn
        let f100 = upperThrust.full
        s.throttleCmd = clampd(F9Tuning.aMaxUpper * Atmosphere.g0 * b.mass / max(f100, 1.0), 0.4, 1.0)
        attitudeControl(b, d, dt)
        if fairing == "attached" {
            let v = simd_length(airVelocity(b))
            let fmh = 0.5 * Atmosphere.sample(altitude: b.altitude).density * v * v * v
            if (b.altitude >= 110_000 && fmh < F9Tuning.fmhLimit) || b.altitude >= 125_000 { separateFairing(by: "autopilot") }
        }
        var energy = simd_dot(b.velocity, b.velocity) / 2 - F9Frames.mu / simd_length(b.comWorld)
        let eT = -F9Frames.mu / (2 * rT)
        energy += simd_length(b.velocity) * (s.thrust / b.mass) * F9Tuning.secoTail
        let out = usable(segU, reserve: 0) <= 0 || !e.enabled || !s.phase.isRunning
        var cut = energy >= eT
        if peg.fallback {
            let ap = F9Frames.apsides(b.comWorld, b.velocity)
            cut = (ap.apoapsis ?? Double.infinity) >= rT - F9Frames.earthRadius
        }
        if cut || out {
            s.requestShutdown()
            seco = time
            secoInfo = snapshot(b)
            event("SECO", "SECO" + (out && !cut ? " (propellant depleted / engine out)" : ""))
            enterPhase("secoCoast")
            secoChecked = false
        }
    }

    func afterSECO() {
        guard let b = bodyU else { return }
        let ap = F9Frames.apsides(b.comWorld, b.velocity)
        let e = rvac
        if let peri = ap.periapsis, let apo = ap.apoapsis, peri < rT - F9Frames.earthRadius - F9Tuning.circTol,
           usable(segU, reserve: 0) > 0, e.enabled {
            event("replan", String(format: "Periapsis %.0f km below target: coast to apoapsis (%.0f km) and circularize", peri / 1000, apo / 1000))
            enterPhase("circCoast")
        } else {
            enterPhase("secoCoast")
        }
    }

    private func circDir(_ b: F9Body) -> DVec3 {
        let s = pegState(b)
        let fr = clampd(-s.vr / (s.a * 20.0), -0.2, 0.2)
        let fn = clampd(-s.vn / (s.a * 20.0), -0.05, 0.05)
        let ft = max(1 - fr * fr - fn * fn, 0.0).squareRoot()
        return s.rhat * fr + s.thHat * ft + nHat * fn
    }

    func circularize(_ dt: Double) {
        guard let b = bodyU else { return }
        let e = rvac
        let s = e.sim
        let st = pegState(b)
        let ap = F9Frames.apsides(b.comWorld, b.velocity)
        if phase == "circCoast" {
            let ra = (ap.apoapsis ?? 0) + F9Frames.earthRadius
            let dv = sqrt(F9Frames.mu / ra) - simd_length(ap.h) / ra
            let tb = max(dv, 0.0) / st.a
            let tApo = F9Frames.timeToApoapsis(b.comWorld, b.velocity)
            let lead = tb / 2 + 1.5
            attitudeControl(b, circDir(b), dt, ullage: tApo < lead + 8.0)
            if tApo <= lead && (s.phase == .safed || s.phase == .purge || s.phase == .shutdown) {
                s.throttleCmd = 1.0
                s.requestRelight()
                event("circBurn", "Circularization burn: second-stage relight")
                enterPhase("circBurn")
            }
            return
        }
        s.throttleCmd = clampd(F9Tuning.aMaxUpper * Atmosphere.g0 * b.mass / max(upperThrust.full, 1.0), 0.4, 1.0)
        attitudeControl(b, circDir(b), dt, ullage: !s.phase.isRunning)
        let ra: Double = ap.periapsis != nil ? min(rT, (ap.apoapsis ?? 0) + F9Frames.earthRadius) : rT
        let energy = simd_dot(b.velocity, b.velocity) / 2 - F9Frames.mu / simd_length(b.comWorld)
            + simd_length(b.velocity) * (s.thrust / b.mass) * F9Tuning.secoTail
        let out = usable(segU, reserve: 0) <= 0 || !e.enabled || (phaseT > 5.0 && !s.phase.isRunning)
        if (s.phase.isRunning && energy >= -F9Frames.mu / (2 * ra)) || out {
            s.requestShutdown()
            seco = time
            secoInfo = snapshot(b)
            event("SECO", out ? "SECO-2 (propellant depleted)" : "SECO-2 (circularization complete)")
            enterPhase("secoCoast")
            secoChecked = true
        }
    }
}
