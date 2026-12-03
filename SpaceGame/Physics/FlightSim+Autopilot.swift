// FlightSim+Autopilot.swift — the ascent autopilot phase machine (autopilot), upper-engine sync, usable propellant,
// and booster guidance (gravity turn + guided pitch, engine-out manager, max-Q throttle bucket).
// Depends on: GuidanceTuning, FlightSim+PEG (second stage), FlightSim+Attitude (holdAttitude / attitudeControl).
// FlightSim flies every craft: the TSR preset and builder crafts (naming history: docs/ARCHITECTURE.md).
// Moved verbatim from FlightSim.swift (organize pass); no behaviour change. Foundation + simd only.

import Foundation
import simd

extension FlightSim {

    // MARK: autopilot

    /// Usable propellant (kg) above a reserve fraction of the full load, limited by the scarcer tank at O/F.
    func usable(_ seg: FlightSegment, reserve: Double) -> Double {
        guard let tl = seg.spec.lox, let tc = seg.spec.ch4 else { return 0 }
        let mr = seg.spec.mixtureRatio
        let lox = seg.lox - reserve * tl.capacity, ch4 = seg.ch4 - reserve * tc.capacity
        return max(0, min(lox * (1 + mr) / mr, ch4 * (1 + mr)))
    }

    func enterPhase(_ p: String) { phase = p; phaseT = 0 }

    /// Builder crafts may have several upper-stage engines: the guidance flies the last one (`rvac`) and every other
    /// enabled upper engine follows it (same throttle command, lights and shuts down with it). No-op for the TSR.
    func syncUpperEngines() {
        let lead = rvac
        for e in engines where e.segment === segU && e !== lead && e.enabled {
            e.sim.throttleCmd = lead.sim.throttleCmd
            let leadOn = lead.sim.phase.isRunning || lead.sim.phase.isStarting
            let idle = e.sim.phase == .safed || e.sim.phase == .purge
            if leadOn && idle && lead.enabled { e.sim.requestRelight() }
            if !leadOn && (e.sim.phase.isRunning || e.sim.phase.isStarting) { e.sim.requestShutdown() }
        }
    }

    /// Full-throttle thrust (current ambient) of all enabled upper-stage engines, and their thrust-weighted
    /// vacuum exhaust velocity (guidance on a multi-engine upper stage).
    var upperThrust: (full: Double, ve: Double) {
        var f = 0.0, fv = 0.0
        for e in engines where e.segment === segU && e.enabled {
            let t = e.fullThrustEstimate
            f += t
            fv += t * e.vacuumExhaustVelocity
        }
        if f <= 0 { return (rvac.fullThrustEstimate, rvac.vacuumExhaustVelocity) }
        return (f, fv / f)
    }

    func autopilot(_ dt: Double) {
        let st = bodies[0]
        switch phase {
        case "idle":
            controlNone()
        case "prelaunch":
            if !ignited {
                var n = 0
                for e in boosterEngines where e.enabled { e.sim.requestStart(); n += 1 }
                ignited = true
                event("ignition", "Ignition sequence start: \(n) engines")
            }
            let run = boosterEngines.filter { $0.enabled }
            let ok = run.allSatisfy { $0.sim.phase == .mainstage }
            var thrust = 0.0
            for e in run { thrust += e.sim.thrust }
            if ok && !run.isEmpty && thrust > 1.2 * st.mass * Atmosphere.g0 {
                st.held = false
                tLiftoff = time
                enterPhase("vertical")
                event("liftoff", String(format: "Liftoff, T/W %.2f", thrust / (st.mass * Atmosphere.g0)))
            }
            controlNone()
        case "vertical", "pitchKick", "gravityTurn", "guidedAscent":
            boosterGuidance(dt)
        case "mecoCoast":
            holdAttitude(bodies[0])
            if phaseT >= 2.0 {
                stageSeparation()
                sep = time
                event("stageSep", "Stage separation (pneumatic pushers)")
                enterPhase("s2Coast")
            }
        case "s2Coast":
            guard let ub = bodyU else { return }
            holdAttitude(ub, ullage: true)
            trackClearance()
            let rv = rvac
            if phaseT >= 4.5 && (rv.sim.phase == .safed || rv.sim.phase == .purge || rv.sim.phase == .shutdown) && rv.enabled {
                rv.sim.throttleCmd = 1.0
                rv.sim.requestRelight()
            }
            if rv.sim.phase == .mainIgnition && (ses == nil || apResumeS2) {
                if ses == nil {
                    ses = time
                    sesInfo = snapshot(ub)
                    event("SES", "Second-stage engine start")
                }
                apResumeS2 = false
                pegInit()
                enterPhase("s2Burn")
            }
        case "s2Burn":
            s2Guidance(dt)
        case "circCoast", "circBurn":
            circularize(dt)
        case "nodeCoast", "nodeBurn":
            maneuverStep(dt)                            // maneuver node (FlightSim+Maneuvers)
        case "secoCoast":
            guard let ub = bodyU else { return }
            holdAttitude(ub)
            if !secoChecked && phaseT >= 2.0 {
                secoChecked = true
                afterSECO()
                if phase != "secoCoast" { return }
            }
            if phaseT >= 10.0 && !payloadSep && secoChecked {
                if fairing == "attached" { separateFairing(by: "autopilot") }
                if fairing == "separated" {
                    payloadSeparation()
                    paySepT = time
                    event("payloadSep", "Payload separation (banana deployed)")
                    enterPhase("done")
                }
            }
        case "done":
            if let ub = bodyU { holdAttitude(ub) }
        case "breakup":
            controlNone()
        default:
            break
        }
    }

    private func controlNone() {
        for e in engines { e.sim.gimbal.cmdPitch = 0; e.sim.gimbal.cmdYaw = 0 }
        for t in thrusters { t.duty = 0 }
    }

    // MARK: booster guidance

    private func boosterGuidance(_ dt: Double) {
        let b = bodies[0]
        let comW = b.comWorld
        let (rhat, thHat) = planeFrame(comW)
        let vrel = b.velocity - simd_cross(DVec3(0, 0, OrbitFrames.earthRate), comW)
        let vin = vrel - nHat * simd_dot(vrel, nHat)
        let vup = simd_dot(b.velocity, rhat)
        let ph = phase
        engineOutManager(b)
        for e in boosterEngines where engineOutHandled.contains(e.id) && e.enabled && (e.sim.phase == .safed || e.sim.phase == .purge) {
            e.sim.requestRelight()
            engineOutHandled.remove(e.id)
            event("replan", "\(e.id) relit")
        }
        var d = rhat
        if ph == "vertical" {
            d = rhat
            if vup > 40.0 {
                enterPhase("pitchKick"); kickT0 = time
                event("pitchKick", "Pitch kick")
            }
        } else if ph == "pitchKick" {
            let kick = min(GuidanceTuning.kickAngle, GuidanceTuning.kickRate * (time - kickT0))
            d = rhat * cos(kick) + thHat * sin(kick)
            let vpitch = atan2(simd_dot(vin, thHat), simd_dot(vin, rhat))
            if kick >= GuidanceTuning.kickAngle && vpitch >= GuidanceTuning.kickAngle {
                enterPhase("gravityTurn"); event("gravityTurn", "Gravity turn (zero angle of attack)")
            }
        } else if ph == "gravityTurn" {
            let vmag = simd_length(vin)
            let grel = atan2(simd_dot(vin, rhat), simd_dot(vin, thHat))
            let gref = GuidanceTuning.interp(GuidanceTuning.gtProfile, vmag) * Double.pi / 180
            let amax = min(GuidanceTuning.alphaCapGT, GuidanceTuning.qAlphaMax / max(b.dynamicPressure, 1.0)) * Double.pi / 180
            let delta = vmag > GuidanceTuning.gtProfile[0].0 ? clampd(GuidanceTuning.kGT * (gref - grel), -amax, amax) : 0.0
            let th = grel + delta
            d = thHat * cos(th) + rhat * sin(th)
            if b.altitude > GuidanceTuning.guidedAlt && maxQ > 0 && b.dynamicPressure < GuidanceTuning.guidedQ {
                enterPhase("guidedAscent")
                gammaRef = atan2(simd_dot(b.velocity, rhat), simd_dot(b.velocity, thHat))
                event("guidedAscent", "Closed-loop ascent: flight-path angle to MECO target")
            }
        } else {
            let use = usable(segB, reserve: GuidanceTuning.mecoReserve)
            var mdot = 0.0
            for e in boosterEngines { mdot += e.sim.massFlow }
            let trem = use / max(mdot, 1.0)
            let frac = thrustFraction()
            let gEnd = (GuidanceTuning.gammaMECO + GuidanceTuning.loftPerLostThrust * (1 - frac)) * Double.pi / 180
            gammaRef += (gEnd - gammaRef) * dt / max(trem, 1.0)
            let gam = atan2(simd_dot(b.velocity, rhat), simd_dot(b.velocity, thHat))
            let amax = min(GuidanceTuning.alphaCap, GuidanceTuning.qAlphaMax / max(b.dynamicPressure, 1.0)) * Double.pi / 180
            let delta = clampd(GuidanceTuning.kGamma * (gammaRef - gam), -amax, amax)
            let th = gam + delta
            d = thHat * cos(th) + rhat * sin(th)
        }
        boosterThrottle(b)
        attitudeControl(b, d, dt)
        let anyRunning = boosterEngines.contains { $0.running }
        if (ph != "vertical" && usable(segB, reserve: GuidanceTuning.mecoReserve) <= 0) || (!anyRunning && time >= apGraceUntil) {
            for e in boosterEngines { e.sim.requestShutdown() }
            meco = time
            mecoInfo = snapshot(b)
            event("MECO", "MECO: all engines shut down together")
            enterPhase("mecoCoast")
        }
    }

    private func thrustFraction() -> Double {
        let n = boosterEngines.filter { $0.enabled && ($0.sim.phase == .mainstage || $0.sim.phase == .ramp || $0.sim.phase == .mainIgnition) }.count
        return Double(n) / 9.0
    }

    private func engineOutManager(_ b: FlightBody) {
        for e in boosterEngines {
            if engineOutHandled.contains(e.id) { continue }
            guard !e.enabled || e.sim.phase == .shutdown || e.sim.phase == .purge || e.sim.phase == .safed else { continue }
            engineOutHandled.insert(e.id)
            let run = boosterEngines.filter { !engineOutHandled.contains($0.id) && $0.enabled }
            let n = run.count
            if n == 0 { return }
            var cx = 0.0, cz = 0.0
            for e2 in run { cx += e2.slot.pivot.x; cz += e2.slot.pivot.z }
            cx /= Double(n); cz /= Double(n)
            let off = (cx * cx + cz * cz).squareRoot()
            let arm = max(b.com.y - (boosterSpec.engines.first?.pivot.y ?? StackAssembly.boosterEnginePivotY), 1.0)
            let trim = atan2(off, arm) * 180 / Double.pi
            event("engineOut", String(format: "%@ out: %d engines left; thrust centroid offset %.2f m -> %.2f deg trim", e.id, n, off, trim))
            if trim > 0.5 * 6.0 && e.slot.ring {
                let px = e.slot.pivot.x, pz = e.slot.pivot.z
                var best: (Double, FlightEngine)? = nil
                for e2 in boosterEngines where !engineOutHandled.contains(e2.id) && e2.slot.ring {
                    let dd = e2.slot.pivot.x * px + e2.slot.pivot.z * pz
                    if best == nil || dd < best!.0 { best = (dd, e2) }
                }
                if let bb = best {
                    bb.1.sim.requestShutdown()
                    event("replan", "Opposite engine \(bb.1.id) shut down to balance thrust")
                }
            }
            event("replan", String(format: "Re-plan: throttle up remaining engines, longer burn (MECO re-predicted), MECO flight-path target +%.1f deg",
                                   GuidanceTuning.loftPerLostThrust * (1 - thrustFraction())))
            trims.append((e.id, off, trim))
        }
    }

    private func boosterThrottle(_ b: FlightBody) {
        let run = boosterEngines.filter { $0.enabled && $0.running }
        if run.isEmpty { return }
        let m = b.mach
        let bucket = 1 - (1 - GuidanceTuning.bucketMin) * smoothstepd(0.70, 0.90, m) * (1 - smoothstepd(1.25, 1.55, m))
        if bucket < 0.99 && bucketState == 0 { bucketState = 1; event("throttleBucket", "Max-Q throttle bucket") }
        if bucketState == 1 && bucket >= 0.999 && m > 1.55 { bucketState = 2; event("throttleUp", "Throttle up after max-Q") }
        // water-fill the wanted cluster thrust over the engines' player throttle limits (capped ones saturate,
        // the rest throttle up to make up the difference)
        let want: Double = min(1.0, bucket * 9.0 / Double(run.count)) * Double(run.count)
        let caps: [Double] = run.map { max($0.throttleLimit, $0.sim.def.minThrottle) }.sorted()
        var rem = want
        var k = caps.count
        for c in caps {
            let share: Double = rem / Double(max(k, 1))
            if c >= share { break }
            rem -= c
            k -= 1
        }
        let base: Double = k > 0 ? min(1.0, rem / Double(k)) : 1.0
        var f100 = 0.0
        for e in run { f100 += e.fullThrustEstimate }
        let lim = GuidanceTuning.aMaxBooster * Atmosphere.g0 * b.mass / max(f100, 1.0)
        let thr = clampd(min(base, lim), 0.4, 1.0)
        for e in run { e.sim.throttleCmd = clampd(thr + e.diff, 0.4, 1.0) }
    }
}
