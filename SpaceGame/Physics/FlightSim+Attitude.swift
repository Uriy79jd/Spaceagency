// FlightSim+Attitude.swift — attitude control and allocation: hold / point (attitudeControl), gimbal allocation →
// differential throttle → RCS (allocateGimbal, solve3, rcsAngularAuthority, allocateRCS / allocateRCSDirect) and
// the booster flip / boost-back attitude on cold gas (boosterAttitude).
// Depends on: FlightEngine / FlightThruster (FlightBody.swift), GuidanceTuning (rcs* / booster* constants).
// FlightSim flies every craft: the TSR preset and builder crafts (naming history: docs/ARCHITECTURE.md).
// Moved verbatim from FlightSim.swift (organize pass); no behaviour change. Foundation + simd only.

import Foundation
import simd

extension FlightSim {

    // MARK: attitude control and allocation (gimbal → differential throttle → RCS)

    func holdAttitude(_ b: FlightBody, ullage: Bool = false) {
        if cmdDir == nil { cmdDir = simd_act(b.orientation, DVec3(0, 1, 0)) }
        attitudeControl(b, cmdDir ?? DVec3(0, 1, 0), FlightSim.dt, ullage: ullage)
    }

    /// `looseRoll` (maneuver burns): roll is only held to within GuidanceTuning.coastRollDeadband of the local-vertical
    /// reference — a single engine has no roll authority, so a tight roll hold is all cold gas.
    func attitudeControl(_ b: FlightBody, _ dIn: DVec3, _ dt: Double, ullage: Bool = false, looseRoll: Bool = false) {
        // engines off in (near) vacuum: cold gas only — slow fuel-lean turns, deadbanded hold (coastAttitude)
        if b.dynamicPressure < GuidanceTuning.coastQMax && !enginesThrusting(b) {
            cmdDir = dIn
            coastAttitude(b, dIn, ullage: ullage)
            return
        }
        coastLatch = SIMD3<Double>(0, 0, 0)
        // structural load relief in the air: the commanded direction slews at most slewRate (a step in the guidance
        // command would otherwise kick the stack round at up to 0.16 rad/s², bending it like a hard pitch)
        var d: DVec3 = dIn
        if b.dynamicPressure > GuidanceTuning.slewQ, let prev = cmdDir {
            let cs: Double = clampd(simd_dot(prev, dIn), -1, 1)
            let ang: Double = acos(cs)
            let maxA: Double = GuidanceTuning.slewRate * dt
            if ang > maxA {
                let perp: DVec3 = dIn - prev * cs
                let pl: Double = simd_length(perp)
                if pl > 1e-9 { d = simd_normalize(prev * cos(maxA) + perp * (sin(maxA) / pl)) }
            }
        }
        cmdDir = d
        let yw = simd_act(b.orientation, DVec3(0, 1, 0)), zw = simd_act(b.orientation, DVec3(0, 0, 1))
        let e = simd_cross(yw, d)
        let s = simd_length(e), c = simd_dot(yw, d)
        let ang = atan2(s, c)
        let ew = s > 1e-9 ? e * (ang / s) : DVec3.zero
        let eb = simd_act(b.orientation.inverse, ew)
        let zref = -nHat
        var zt = zref - yw * simd_dot(zref, yw)
        var roll = 0.0
        if simd_length(zt) > 1e-6 {
            zt = simd_normalize(zt)
            roll = atan2(simd_dot(simd_cross(zw, zt), yw), simd_dot(zw, zt))
        }
        if looseRoll {
            let band: Double = GuidanceTuning.coastRollDeadband
            roll = abs(roll) <= band ? 0 : (roll > 0 ? roll - band : roll + band)
        }
        let E = DVec3(clampd(eb.x, -0.2, 0.2), clampd(roll, -0.3, 0.3), clampd(eb.z, -0.2, 0.2))
        let wn = GuidanceTuning.wnAttitude, z = 0.9, wr = GuidanceTuning.wnRoll
        let alpha = DVec3(wn * wn * E.x - 2 * z * wn * b.omega.x,
                          wr * wr * E.y - 2 * z * wr * b.omega.y,
                          wn * wn * E.z - 2 * z * wn * b.omega.z)
        // I·α + ω × I·ω (full tensor, gyroscopic feed-forward) minus what the air already gives
        // structural turn budget (FlightSim+Structure) and the riding slosh masses (FlightSim+Propulsion)
        let lim: DVec3 = structuralAlphaLimit(b)
        let alphaS = DVec3(clampd(alpha.x, -lim.x, lim.x), alpha.y, clampd(alpha.z, -lim.z, lim.z))
        let ks: DVec3 = sloshInertiaScale(b, inertia: b.inertia, com: b.com)
        let Iw: DVec3 = b.inertiaTensor.apply(b.omega)
        let tauI: DVec3 = b.inertiaTensor.apply(alphaS)
        let tauR: DVec3 = tauI / ks
        let tau: DVec3 = tauR + simd_cross(b.omega, Iw) - b.aeroTorque
        let rem = allocateGimbal(b, tau)
        allocateRCS(b, rem, ullage: ullage)
    }

    /// Some engine of body b is producing real thrust (the gimbal can steer).
    func enginesThrusting(_ b: FlightBody) -> Bool {
        engines.contains { b.contains($0.segment) && $0.running && $0.sim.thrust > 0.05 * $0.sim.def.thrustSeaLevelN }
    }

    /// Engines-off coast attitude (autopilot, any craft): bang-coast-bang on cold gas. The turn is a rate command —
    /// at most GuidanceTuning.coastRate, braked on half the RCS authority — and the thrusters pulse only when the rate
    /// error leaves a deadband (latched per axis, released at 30 % of it), on the fuel-lean ports that turn the right
    /// way (allocateRCSDirect). Inside coastAttDeadband (roll: coastRollDeadband) the command is zero rate, so a
    /// held attitude drifts in a slow limit cycle instead of chattering; slosh is not fought (no compensation).
    /// `ullage`: the +Y ports add an ullage settle while the feed propellant is actually unsettled (ullageNeeded).
    /// Gas a turn costs ≈ 2·I·ω / (arm·Isp·g₀): the low rate is what makes a 135° turn affordable.
    func coastAttitude(_ b: FlightBody, _ d: DVec3, ullage: Bool) {
        let yw: DVec3 = simd_act(b.orientation, DVec3(0, 1, 0))
        let zw: DVec3 = simd_act(b.orientation, DVec3(0, 0, 1))
        let e: DVec3 = simd_cross(yw, d)
        let sn: Double = simd_length(e)
        let c: Double = simd_dot(yw, d)
        let ang: Double = atan2(sn, c)
        var ew = DVec3.zero
        if sn >= 1e-9 {
            ew = e * (ang / sn)
        } else if c < 0 {
            ew = simd_act(b.orientation, DVec3(1, 0, 0)) * Double.pi
        }
        let eb: DVec3 = simd_act(b.orientation.inverse, ew)
        let zref: DVec3 = -nHat
        var zt: DVec3 = zref - yw * simd_dot(zref, yw)
        var roll = 0.0
        if simd_length(zt) > 1e-6 {
            zt = simd_normalize(zt)
            roll = atan2(simd_dot(simd_cross(zw, zt), yw), simd_dot(zw, zt))
        }
        let aR: DVec3 = rcsAngularAuthority(b)
        let wMax: Double = GuidanceTuning.coastRate
        let share: Double = GuidanceTuning.coastBrakeShare
        func rateCmd(_ ei: Double, _ ai: Double, _ band: Double) -> Double {
            let m: Double = abs(ei)
            if m <= band { return 0 }
            let brake: Double = (2 * share * ai * (m - band)).squareRoot()
            let mag: Double = min(wMax, min(brake, 0.5 * (m - band)))
            return ei < 0 ? -mag : mag
        }
        let pyBand: Double = ang > GuidanceTuning.coastAttDeadband ? 0 : GuidanceTuning.coastAttDeadband
        // roll: the local-vertical reference turns with the orbit (one turn per revolution), so chasing it costs gas all
        // coast long for nothing an engine-off vehicle needs — only a roll beyond coastRollDeadband is turned back
        var wc = DVec3(rateCmd(eb.x, aR.x, pyBand), rateCmd(roll, aR.y, GuidanceTuning.coastRollDeadband), rateCmd(eb.z, aR.z, pyBand))
        let wpy: Double = (wc.x * wc.x + wc.z * wc.z).squareRoot()
        if wpy > wMax { wc.x *= wMax / wpy; wc.z *= wMax / wpy }
        // per-axis deadband latch on the rate error
        let we: DVec3 = wc - b.omega
        let db: Double = GuidanceTuning.coastRateDeadband
        var latch: SIMD3<Double> = coastLatch
        for i in 0..<3 {
            let m: Double = abs(we[i])
            if m > db { latch[i] = 1 } else if m < 0.3 * db { latch[i] = 0 }
        }
        coastLatch = latch
        let tauC: Double = 0.6                                  // s: rate error → angular acceleration
        let ax: Double = latch.x > 0 ? clampd(we.x / tauC, -aR.x, aR.x) : 0
        let ay: Double = latch.y > 0 ? clampd(we.y / tauC, -aR.y, aR.y) : 0
        let az: Double = latch.z > 0 ? clampd(we.z / tauC, -aR.z, aR.z) : 0
        var tau: DVec3 = b.inertiaTensor.apply(DVec3(ax, ay, az))
        if latch.x + latch.y + latch.z > 0 {
            let Iw: DVec3 = b.inertiaTensor.apply(b.omega)
            tau += simd_cross(b.omega, Iw) - b.aeroTorque
        }
        allocateRCSDirect(b, tau)
        if ullage && ullageNeeded(b) { fireUllage(b) }
    }

    /// The propellant at body b's burn feed is (or is drifting) off the outlets: an ullage settle is worth the gas.
    func ullageNeeded(_ b: FlightBody) -> Bool {
        if !propulsion.ullage { return false }
        for seg in b.segments where engines.contains(where: { $0.segment === seg && $0.enabled }) {
            let f = feed(segment: seg)
            for t in [f.ox, f.fuel] {
                guard let t = t else { continue }
                if t.settled < 0.999 || t.slosh.u > 0.02 || t.slosh.uDot > 0.002 { return true }
            }
        }
        return false
    }

    /// Ullage settle on body b's +Y (aft-pushing) ports at GuidanceTuning.ullageDuty, on top of any turn pulse.
    func fireUllage(_ b: FlightBody) {
        for t in thrusters where b.contains(t.segment) && t.enabled && rcsGas(for: t) > 0.1 {
            let f: DVec3 = t.segment.vecToBody(-t.spec.exhaust)
            if f.y > 0.9 { t.duty = max(t.duty, GuidanceTuning.ullageDuty) }
        }
    }

    /// Small-angle solve for a common pitch / yaw on every running engine plus a roll twist (ring engines deflect
    /// tangentially), including the thrust-centroid offset of an engine-out. Returns the torque left for the RCS.
    /// Manual flight shapes the command (GimbalShaping): `limit` caps the deflection as a share of each engine's
    /// travel, `slew` the command's rate (rad/s) and `lag` low-passes it (s), so a stick input swings the bells
    /// smoothly instead of slamming them; the torque the shaped command actually gives is what is reported, so the
    /// rest goes to the RCS / reaction torque. Defaults: the autopilot's unshaped allocation.
    func allocateGimbal(_ b: FlightBody, _ tau: DVec3, limit: Double = 1, slew: Double = 0, lag: Double = 0) -> DVec3 {
        let com = b.com
        let eng = engines.filter { b.contains($0.segment) }
        let run = eng.filter { $0.sim.thrust > 0.05 * $0.sim.def.thrustSeaLevelN && $0.running }
        for e in eng where !run.contains(where: { $0 === e }) { e.sim.gimbal.cmdPitch = 0; e.sim.gimbal.cmdYaw = 0 }
        if run.isEmpty { return tau }
        var Sy = 0.0, t0x = 0.0, t0z = 0.0, Sr2 = 0.0, Srx = 0.0, Srz = 0.0, Syx = 0.0, Syz = 0.0
        var rel: [DVec3] = []
        for e in run {
            let p = e.segment.toBody(e.slot.pivot) - com
            let T = e.sim.thrust
            rel.append(p)
            Sy += T * p.y; t0x += -p.z * T; t0z += p.x * T; Sr2 += T * (p.x * p.x + p.z * p.z)
            Srx += T * p.x; Srz += T * p.z; Syx += T * p.y * p.x; Syz += T * p.y * p.z
        }
        let sol = FlightSim.solve3([[Sy, 0.0, -Syx], [-Srx, -Srz, Sr2], [0.0, Sy, -Syz]],
                                  [tau.x - t0x, tau.y, tau.z - t0z], roll: run.count > 1 && Sr2 > 1)
        // (propulsion round: a single engine has no roll authority even when slosh moves the CoM a few cm off its axis —
        // the 3×3 solve would turn that hair of lever into a huge, saturating roll twist)
        let pc = sol.0, yc = sol.1, k = sol.2
        var ach = DVec3.zero
        var maxsat = 0.0
        for (i, e) in run.enumerated() {
            let p = rel[i]
            let maxA: Double = e.sim.gimbal.maxAngle * clampd(limit, 0, 1)
            var pi: Double = clampd(pc - k * p.x, -maxA, maxA)
            var yi: Double = clampd(yc - k * p.z, -maxA, maxA)
            if slew > 0 || lag > 0 {
                let dt: Double = FlightSim.dt
                let a: Double = lag > 0 ? min(1, dt / lag) : 1
                let step: Double = slew > 0 ? slew * dt : Double.greatestFiniteMagnitude
                let p0: Double = e.sim.gimbal.cmdPitch
                let y0: Double = e.sim.gimbal.cmdYaw
                pi = p0 + clampd((pi - p0) * a, -step, step)
                yi = y0 + clampd((yi - y0) * a, -step, step)
            }
            e.sim.gimbal.cmdPitch = pi
            e.sim.gimbal.cmdYaw = yi
            let T = e.sim.thrust
            ach.x += p.y * T * pi - p.z * T
            ach.y += T * (-p.z * yi - p.x * pi)
            ach.z += p.x * T + p.y * T * yi
            maxsat = max(maxsat, abs(pc) / maxA, abs(yc) / maxA)
        }
        let rem = tau - ach
        if run.count > 1 {
            var den = 0.0
            for p in rel { den += p.x * p.x + p.z * p.z }
            let nom = run[0].sim.def.thrustSeaLevelN
            var dts: [Double] = []
            for p in rel { dts.append((maxsat > 0.7 && den > 1e-6) ? (-p.z * rem.x + p.x * rem.z) / den : 0.0) }
            let top = dts.max() ?? 0
            for (i, e) in run.enumerated() {
                let want = clampd((dts[i] - top) / nom, -0.10, 0.0)
                e.diff += (want - e.diff) * min(1.0, FlightSim.dt / 1.0)
            }
        }
        return rem
    }

    /// 3×3 solve (Cramer). Without roll authority (one engine on the axis) the roll unknown is dropped.
    static func solve3(_ M: [[Double]], _ v: [Double], roll: Bool) -> (Double, Double, Double) {
        if !roll {
            let sy = M[0][0]
            if abs(sy) < 1 { return (0, 0, 0) }
            return (v[0] / sy, v[2] / M[2][1], 0)
        }
        func det(_ a: [[Double]]) -> Double {
            let p1: Double = a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1])
            let p2: Double = a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0])
            let p3: Double = a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0])
            return p1 - p2 + p3
        }
        let d = det(M)
        if abs(d) < 1e-9 { return (0, 0, 0) }
        var out: [Double] = []
        for c in 0..<3 {
            var a = M
            for r in 0..<3 { a[r][c] = v[r] }
            out.append(det(a) / d)
        }
        return (out[0], out[1], out[2])
    }

    /// Cold gas a thruster can draw: its own stage's RCS tank (FlightSegment.n2; no tank = 0).
    func rcsGas(for t: FlightThruster) -> Double { t.segment.n2 }

    /// RCS gas of body b's stages that carry thrusters: kg left, kg capacity, and whether it has thrusters at all
    /// (HUD: quantity, "NO RCS TANK" / "RCS EMPTY" warnings).
    func rcsGasState(_ b: FlightBody) -> (gas: Double, capacity: Double, thrusters: Bool) {
        var gas = 0.0, cap = 0.0, any = false
        for s in b.segments where thrusters.contains(where: { $0.segment === s }) {
            any = true
            gas += s.n2
            cap += s.spec.n2Capacity
        }
        return (gas, cap, any)
    }

    /// Body b has RCS it can fire now: an open thruster valve on a stage with gas in its RCS tank.
    func rcsAvailable(_ b: FlightBody) -> Bool { thrusters.contains { $0.enabled && b.contains($0.segment) && rcsGas(for: $0) > 0.1 } }

    /// Angular acceleration (body x, y, z) the RCS of body b gives in either direction: 0.35 × the one-sided torque
    /// capacity, so a request on the pitch/yaw diagonal fits without saturating every port.
    func rcsAngularAuthority(_ b: FlightBody) -> DVec3 {
        let com = b.com
        var pos = DVec3.zero, neg = DVec3.zero
        for t in thrusters where t.enabled && rcsGas(for: t) > 0.1 && b.contains(t.segment) {
            let f: DVec3 = t.segment.vecToBody(-t.spec.exhaust)
            let arm: DVec3 = t.segment.toBody(t.spec.position) - com
            let tq: DVec3 = simd_cross(arm, f) * t.spec.force
            pos += simd_max(tq, DVec3.zero)
            neg += simd_max(-tq, DVec3.zero)
        }
        let cap: DVec3 = simd_min(pos, neg) * 0.35
        let inertia: DVec3 = simd_max(b.inertia, DVec3(repeating: 1))
        return cap / inertia
    }

    /// Spent booster after staging: cold-gas RCS + grid-fin attitude control. Coasts free for boosterFlipDelay s
    /// (clear of the upper stage) and deploys its grid fins, then flips engines-first into the airflow (body +Y
    /// against the air-relative velocity) and holds that for entry, the turn rate capped by boosterWMax and by what
    /// the actuators can stop in the remaining angle. The RCS works below boosterRCSQMax while N₂ lasts; the grid
    /// fins take over above gridFinQMin (they also damp roll). Mirror: tools/tsr_harness/tsr_model.py booster_attitude.
    func boosterAttitude() {
        guard let b = bodyB, let tSep = sep, !b.landed, !b.held else { return }
        if time - tSep < GuidanceTuning.boosterFlipDelay { return }
        if b.surfaces.deployTarget < 1 && !(b.aeroShape?.surfaces.isEmpty ?? true) {
            b.surfaces.deployTarget = 1
            event("gridFins", "Booster grid fins deployed")
        }
        let rcsOK: Bool = segB.n2 > 0.1 && b.dynamicPressure <= GuidanceTuning.boosterRCSQMax
        let finsOK: Bool = b.surfaces.deploy > 0.5 && b.dynamicPressure > GuidanceTuning.gridFinQMin
        if !rcsOK && !finsOK { return }
        let vair = airVelocity(b)
        let yw: DVec3 = simd_act(b.orientation, DVec3(0, 1, 0))
        if boosterCmd == nil { boosterCmd = yw }
        var d: DVec3 = boosterCmd ?? yw
        if simd_length(vair) >= 50 {
            d = -simd_normalize(vair)
            if boosterMode == "none" {
                boosterMode = "flip"
                event("boosterFlip", "Booster flip (RCS): engines first into the airflow")
            }
        }
        let e: DVec3 = simd_cross(yw, d)
        let sn = simd_length(e)
        let c = simd_dot(yw, d)
        let ang = atan2(sn, c)
        var ew = DVec3.zero
        if sn >= 1e-6 {
            ew = e * (ang / sn)
        } else if c < 0 {
            ew = simd_act(b.orientation, DVec3(1, 0, 0)) * Double.pi
        }
        let eb: DVec3 = simd_act(b.orientation.inverse, ew)
        if boosterMode == "flip" && ang < 10 * Double.pi / 180 {
            boosterMode = "entry"
            event("boosterEntryAttitude", "Booster engines-first, holding for entry")
        }
        let aR = rcsAngularAuthority(b)
        let aA: DVec3 = finsOK ? simd_max(aR, DVec3(repeating: GuidanceTuning.gridFinAuthority)) : aR
        func rateCmd(_ ei: Double, _ ai: Double) -> Double {
            let brake: Double = (2 * 0.6 * ai * abs(ei)).squareRoot()
            let mag: Double = min(GuidanceTuning.boosterWMax, min(brake, 0.8 * abs(ei)))
            return ei < 0 ? -mag : mag
        }
        var wx = rateCmd(eb.x, aA.x)
        var wz = rateCmd(eb.z, aA.z)
        let wl = (wx * wx + wz * wz).squareRoot()
        if wl > GuidanceTuning.boosterWMax {
            let k: Double = GuidanceTuning.boosterWMax / wl
            wx *= k; wz *= k
        }
        let Iw: DVec3 = b.inertiaTensor.apply(b.omega)
        let gyro: DVec3 = simd_cross(b.omega, Iw)
        var finTau = DVec3.zero
        if finsOK {
            let af = DVec3((wx - b.omega.x) / 0.8, -b.omega.y / 1.5, (wz - b.omega.z) / 0.8)
            let tauF: DVec3 = b.inertiaTensor.apply(af) + gyro - b.aeroTorque
            finTau = allocateSurfaces(b, tauF)
        }
        if rcsOK {
            // ask only for what the thrusters can give (a saturated request fires every port and wastes the N₂)
            let ax: Double = clampd((wx - b.omega.x) / 0.8, -aR.x, aR.x)
            let ay: Double = clampd(-b.omega.y / 1.5, -aR.y, aR.y)
            let az: Double = clampd((wz - b.omega.z) / 0.8, -aR.z, aR.z)
            let tau: DVec3 = b.inertiaTensor.apply(DVec3(ax, ay, az)) + gyro - b.aeroTorque - finTau
            allocateRCSDirect(b, tau)
        }
    }

    /// Fuel-lean RCS allocation (spent booster): fire the ports whose torque points along the wanted torque (≥
    /// boosterRCSSelect of the best one), all at the one duty that gives |tau|; the small net side force and the
    /// cross-axis leakage are corrected next step. Mirror: tsr_model.py allocate_rcs_direct.
    /// Returns the torque the fired ports give (manual flight hands the rest to the reaction-torque trim).
    @discardableResult
    func allocateRCSDirect(_ b: FlightBody, _ tau: DVec3) -> DVec3 {
        let ths = thrusters.filter { b.contains($0.segment) }
        for t in ths { t.duty = 0 }
        let act = ths.filter { $0.enabled && rcsGas(for: $0) > 0.1 }
        let tn = simd_length(tau)
        if act.isEmpty || tn < 1 { return .zero }
        let that: DVec3 = tau / tn
        let com = b.com
        var proj: [Double] = []
        for t in act {
            let f: DVec3 = t.segment.vecToBody(-t.spec.exhaust)
            let arm: DVec3 = t.segment.toBody(t.spec.position) - com
            proj.append(simd_dot(simd_cross(arm, f), that) * t.spec.force)
        }
        let best = proj.max() ?? 0
        if best <= 0 { return .zero }
        var sum = 0.0
        for p in proj where p >= GuidanceTuning.boosterRCSSelect * best { sum += p }
        let u: Double = min(1, tn / sum)
        if u < GuidanceTuning.boosterRCSMinDuty { return .zero }
        var got = DVec3.zero
        for (j, t) in act.enumerated() where proj[j] >= GuidanceTuning.boosterRCSSelect * best {
            t.duty = u
            t.warm = 0
            let f: DVec3 = t.segment.vecToBody(-t.spec.exhaust)
            let arm: DVec3 = t.segment.toBody(t.spec.position) - com
            got += simd_cross(arm, f) * (t.spec.force * u)
        }
        return got
    }

    /// Cold-gas RCS: projected-gradient NNLS over the enabled thrusters of this body for the wanted torque, with a
    /// net-force penalty so rotation does not push the vehicle. A disabled thruster simply drops out (re-allocation).
    private func allocateRCS(_ b: FlightBody, _ tau: DVec3, ullage: Bool) {
        let ths = thrusters.filter { b.contains($0.segment) }
        let act = ths.filter { $0.enabled && rcsGas(for: $0) > 0.1 }
        for t in ths where !act.contains(where: { $0 === t }) { t.duty = 0 }
        if act.isEmpty { return }
        let com = b.com
        var tq: [DVec3] = [], fv: [DVec3] = [], fm: [Double] = []
        var auth = 0.0
        for t in act {
            let f = t.segment.vecToBody(-t.spec.exhaust)
            let p = t.segment.toBody(t.spec.position)
            let tj = simd_cross(p - com, f)
            tq.append(tj); fv.append(f); fm.append(t.spec.force)
            auth += simd_length(tj) * t.spec.force
        }
        let n = act.count
        var u = [Double](repeating: 0, count: n)
        let tn = simd_length(tau)
        var solved = false
        if tn > GuidanceTuning.rcsDeadband * auth / Double(n) {
            solved = true
            let w2 = GuidanceTuning.rcsForceWeight * GuidanceTuning.rcsForceWeight
            var Lc = 0.0
            for j in 0..<n { Lc += fm[j] * fm[j] * (simd_dot(tq[j], tq[j]) + w2 * simd_dot(fv[j], fv[j])) }
            let stepSize = 1.0 / max(Lc, 1e-9)
            for j in 0..<n { u[j] = act[j].warm }
            for _ in 0..<GuidanceTuning.rcsIters {
                var res = -tau
                var resf = DVec3.zero
                for j in 0..<n {
                    res += tq[j] * (u[j] * fm[j])
                    resf += fv[j] * (u[j] * fm[j])
                }
                for j in 0..<n {
                    let g = fm[j] * (simd_dot(tq[j], res) + w2 * simd_dot(fv[j], resf))
                    u[j] = clampd(u[j] - stepSize * g * 1.8, 0, 1)
                }
            }
        }
        let settle: Bool = ullage && ullageNeeded(b)
        for j in 0..<n {
            var v = solved ? u[j] : 0
            act[j].warm = v
            if v < 0.02 { v = 0 }
            if settle && fv[j].y > 0.9 { v = max(v, GuidanceTuning.ullageDuty) }
            act[j].duty = v
        }
    }
}
