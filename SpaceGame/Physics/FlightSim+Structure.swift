// FlightSim+Structure.swift — the flight sim's side of the structural model: joint stations per body (rebuilt with
// the aero shape when segments change), per-step loads (Structure.loads), the flex warning, joint failure and
// breakup into separate bodies (the existing separated-segment path: the pieces keep simulating as debris).
// Depends on: Structure.swift, FlightBody / FlightSegment, FlightSim+Aero (aeroShape), FlightSim+Staging (bodies).
// Foundation + simd only.
//
// Failure rules (StructureTuning): utilisation ≥ flexThreshold → "structFlex" event + warning level 1 (re-arms below
// flexReset); ≥ 1 for failHold s, or ≥ failInstant at once → joint failure. A joint at a segment interface breaks
// there. A joint inside a segment (tank, skirt …) cannot split the segment (one rigid piece, one mesh): the tank is
// breached (its engines shut down, both tank vents open) and the body breaks at the nearest separation plane.
// A failure on the ascending vehicle ends the mission: every engine shuts down, the autopilot and manual control
// stand down (phase "breakup"); the pieces keep flying ballistic.

import Foundation
import simd

enum StructureTuning {
    static let flexThreshold = 0.80
    static let flexReset = 0.65
    static let failHold = 0.10                 // s at ≥ 100 %
    static let failInstant = 1.30
    /// Controllers (manual and autopilot) size a turn's angular acceleration so the structure stays at or below this
    /// utilisation (below the flex warning): a normal turn cannot break the vehicle; the aero load of a held angle
    /// of attack in thick air still can (hard pitch at max-Q).
    static let controlLoad = 0.70
    static let limitProbe = 0.05               // rad/s², probe angular acceleration (above any limit: conservative)
    static let limitFloor = 0.0015             // rad/s², always left for corrections (already loaded by the air)
    static let limitEvery = 0.1                // s between evaluations
    static let limitRelax = 0.5                // s, time constant of a rising budget
}

extension FlightSim {

    /// Joint stations of a body (body frame): every segment's joints; a joint at a segment's base is a separation
    /// plane when something sits below it in the same body. Carry rules: a separation plane carries the segments
    /// stacked on it (a fairing base only the fairing halves, a payload adapter only the payload); a joint inside a
    /// segment carries the part of its own segment above it plus everything stacked higher.
    func buildStations(_ b: FlightBody) {
        var out: [BodyStation] = []
        let segs = b.segments
        let n = segs.count
        let lowest: Double = segs.map { $0.offset.y }.min() ?? 0
        var baseDone = Set<Int>()                 // rounded y·1000 of separation planes already added
        for (i, s) in segs.enumerated() {
            if s.spec.mass <= 1.5 { continue }    // 1 kg stand-ins carry nothing
            let sy: Double = s.offset.y
            let fairingHalf: Bool = s.spec.side != 0 && s.name.hasPrefix("fairing")
            let isPayload: Bool = s === segP || s.name == "payload"
            for j in s.spec.joints {
                let y: Double = sy + j.y
                var carries = [UInt8](repeating: 0, count: n)
                let base: Bool = abs(j.y) < 1e-3
                if base {
                    if sy <= lowest + 1e-3 { continue }          // nothing below it in this body
                    let key = Int((y * 1000).rounded())
                    if fairingHalf {
                        if baseDone.contains(key) { continue }
                        for (k, t) in segs.enumerated() where t.spec.side != 0 && t.name.hasPrefix("fairing") { carries[k] = 1 }
                    } else if isPayload {
                        carries[i] = 1
                    } else {
                        for (k, t) in segs.enumerated() where t.offset.y >= sy - 1e-3 { carries[k] = 1 }
                    }
                    baseDone.insert(key)
                } else {
                    carries[i] = 2
                    for (k, t) in segs.enumerated() where k != i && t.offset.y >= y - 1e-3 { carries[k] = 1 }
                }
                let shielded: Bool = isPayload && segs.contains { $0.spec.side != 0 && $0.name.hasPrefix("fairing") && $0.spec.mass > 1.5 }
                out.append(BodyStation(joint: j, y: y, segment: i, isBase: base, carries: carries, aero: !shielded))
            }
        }
        b.stations = out
        b.flexWarned = false
        b.overstressTime = 0
    }

    /// Structural loads of a body this step (after its forces are known). Breakups are queued and applied after
    /// every body has been integrated (pendingBreakups → applyBreakups in step()).
    func updateStructure(_ b: FlightBody, thrust: [(DVec3, DVec3, Int)], dt: Double) {
        // nothing to carry: on the ground / in the water, broken, or coasting in near-vacuum without thrust
        let quiet: Bool = thrust.isEmpty && b.dynamicPressure < 5 && simd_length_squared(b.omega) < 0.01
        if quiet || b.held || b.touching || b.wetFraction > 0 || b.landed || b.structurallyFailed || b.stations.isEmpty {
            b.maxUtilisation = 0
            b.jointLoads.removeAll(keepingCapacity: true)
            return
        }
        b.structuralMasses.removeAll(keepingCapacity: true)
        b.structuralTags.removeAll(keepingCapacity: true)
        for (i, s) in b.segments.enumerated() { s.appendStructuralMasses(&b.structuralMasses, segmentIndex: i, tags: &b.structuralTags) }
        Structure.loads(stations: b.stations, masses: b.structuralMasses, massTags: b.structuralTags, com: b.com,
                        a0: b.nonGravAccelBody, alpha: b.angularAccel, omega: b.omega, aero: b.aeroLoads, thrust: thrust,
                        acc: &b.structuralAccel, out: &b.jointLoads)
        var worst = 0.0
        var wi = -1
        for (i, l) in b.jointLoads.enumerated() where l.utilisation > worst { worst = l.utilisation; wi = i }
        b.maxUtilisation = worst
        b.criticalJoint = wi >= 0 ? b.jointLoads[wi].name : ""
        guard let tp = tPlus else { return }
        let owner: String = b.contains(segB) ? "" : (b.contains(segU) ? "" : b.name + " ")
        for l in b.jointLoads {
            let k: String = owner + l.name
            if l.utilisation > (structurePeaks[k] ?? 0) { structurePeaks[k] = l.utilisation }
        }
        if worst > peakLoad { peakLoad = worst; peakLoadJoint = owner + b.criticalJoint; peakLoadT = tp }
        if worst >= StructureTuning.flexThreshold && !b.flexWarned {
            b.flexWarned = true
            event("structFlex", String(format: "Structural flex: %@ at %.0f%% of capacity (q %.1f kPa, AoA %.1f°, %.1f g)",
                                       b.criticalJoint, worst * 100, b.dynamicPressure / 1000, b.alpha * 180 / Double.pi,
                                       simd_length(b.nonGravAccelBody) / Atmosphere.g0))
        } else if worst < StructureTuning.flexReset {
            b.flexWarned = false
        }
        if worst >= 1 { b.overstressTime += dt } else { b.overstressTime = 0 }
        if structuralFailures && wi >= 0 && (b.overstressTime >= StructureTuning.failHold || worst >= StructureTuning.failInstant) {
            if !pendingBreakups.contains(where: { $0.0 === b }) { pendingBreakups.append((b, wi, worst)) }
        }
    }

    /// Structural turn budget of body b (body x / z; y = roll is not limited): the angular acceleration about each
    /// axis, either sign, that a controller may ask for before the worst joint reaches StructureTuning.controlLoad,
    /// counting the whole inertial load path. A turn's angular acceleration loads every station twice: the mass above
    /// it must be swung round (α × r) and, for a gimbal turn, the engines' side force pushes the stack sideways
    /// (a₀ += F/m) — the same two terms Structure.loads integrates. Probed at limitProbe on the current state (aero
    /// loads, thrust, rates, propellant): the utilisation grows convexly with the probe, so scaling the probe's
    /// increase linearly to the margin is conservative. Generic: any body, builder crafts, manual and autopilot.
    func structuralAlphaLimit(_ b: FlightBody) -> DVec3 {
        if time - b.alphaLimitTime < StructureTuning.limitEvery { return b.alphaLimit }
        b.alphaLimitTime = time
        let open = DVec3(repeating: 10)
        if b.stations.isEmpty || b.held || b.landed || b.structurallyFailed { b.alphaLimit = open; return open }
        var masses: [StructuralMass] = []
        var tags: [Int] = []
        for (i, s) in b.segments.enumerated() { s.appendStructuralMasses(&masses, segmentIndex: i, tags: &tags) }
        if masses.isEmpty { b.alphaLimit = open; return open }
        let com: DVec3 = b.com
        var thrust: [(DVec3, DVec3, Int)] = []
        var yArm = 0.0, tSum = 0.0
        for e in engines where b.contains(e.segment) && e.sim.thrust > 0 {
            // the uncontrolled state: thrust along the engine's own axis (the probe adds the control side force; the
            // current deflection would be a side force without the angular acceleration that goes with it)
            let fb: DVec3 = e.segment.vecToBody(DVec3(0, e.sim.thrust, 0))
            let pb: DVec3 = e.segment.toBody(e.slot.pivot)
            thrust.append((pb, fb, b.segments.firstIndex { $0 === e.segment } ?? 0))
            yArm += (pb.y - com.y) * e.sim.thrust
            tSum += e.sim.thrust
        }
        let arm: Double = tSum > 0 ? yArm / tSum : 0
        var lo = Double.greatestFiniteMagnitude, hi = -Double.greatestFiniteMagnitude
        for m in masses { lo = min(lo, m.bottomY); hi = max(hi, m.topY) }
        var acc: [DVec3] = []
        var base: [JointLoad] = []
        Structure.loads(stations: b.stations, masses: masses, massTags: tags, com: com, a0: b.nonGravAccelBody, alpha: .zero,
                        omega: b.omega, aero: b.aeroLoads, thrust: thrust, acc: &acc, out: &base)
        var lim = DVec3(10, 10, 10)
        var probe: [JointLoad] = []
        for axis in [0, 2] {
            for sign in [-1.0, 1.0] {
                var av = DVec3.zero
                av[axis] = sign * StructureTuning.limitProbe
                let tau: DVec3 = b.inertiaTensor.apply(av)
                var th = thrust
                var a0: DVec3 = b.nonGravAccelBody
                if abs(arm) > 1 && tSum > 0 {
                    // gimbal turn: the side force at the engines that makes this torque (τx = y·Fz, τz = −y·Fx)
                    let side = DVec3(-tau.z / arm, 0, tau.x / arm)
                    for (k, e) in thrust.enumerated() {
                        let share: Double = simd_length(e.1) / tSum
                        th[k].1 = e.1 + side * share
                    }
                    a0 += side / max(b.mass, 1)
                } else {
                    // engines off: a pure couple (RCS at the ends of the body)
                    let len: Double = max(hi - lo, 1)
                    let f = DVec3(-tau.z / len, 0, tau.x / len)
                    var topTag = 0, botTag = 0
                    for (k, sg) in b.segments.enumerated() {
                        if sg.offset.y > b.segments[topTag].offset.y { topTag = k }
                        if sg.offset.y < b.segments[botTag].offset.y { botTag = k }
                    }
                    th.append((DVec3(0, hi, 0), f, topTag))
                    th.append((DVec3(0, lo, 0), -f, botTag))
                }
                Structure.loads(stations: b.stations, masses: masses, massTags: tags, com: com, a0: a0, alpha: av,
                                omega: b.omega, aero: b.aeroLoads, thrust: th, acc: &acc, out: &probe)
                var l: Double = 10
                for (k, p) in probe.enumerated() where k < base.count {
                    let du: Double = p.utilisation - base[k].utilisation
                    if du <= 1e-6 { continue }
                    let margin: Double = max(0, StructureTuning.controlLoad - base[k].utilisation)
                    l = min(l, StructureTuning.limitProbe * margin / du)
                }
                lim[axis] = min(lim[axis], max(l, StructureTuning.limitFloor))
            }
        }
        // tighten at once, relax over limitRelax s (a budget that jumps step to step makes the controller chatter)
        let prev: DVec3 = b.alphaLimit
        let k: Double = min(1, StructureTuning.limitEvery / StructureTuning.limitRelax)
        var out: DVec3 = lim
        for i in [0, 2] where lim[i] > prev[i] && prev[i] < 9 { out[i] = prev[i] + (lim[i] - prev[i]) * k }
        b.alphaLimit = out
        return out
    }

    /// Apply the queued joint failures (called from step() after every body moved).
    func applyBreakups() {
        if pendingBreakups.isEmpty { return }
        let due = pendingBreakups
        pendingBreakups = []
        for (b, wi, util) in due where wi < b.stations.count && bodies.contains(where: { $0 === b }) {
            breakApart(b, station: wi, utilisation: util)
        }
    }

    private func breakApart(_ b: FlightBody, station wi: Int, utilisation util: Double) {
        let st = b.stations[wi]
        let ascending: Bool = b.contains(segU) && ["vertical", "pitchKick", "gravityTurn", "guidedAscent", "mecoCoast",
                                                    "s2Coast", "s2Burn", "manual"].contains(phase)
        var plane: BodyStation? = st.isBase ? st : nil
        if !st.isBase {
            // breached tank / buckled shell: its engines out, vents open; the body folds at the nearest separation plane
            let seg = b.segments[st.segment]
            for e in engines where e.segment === seg && e.enabled { e.sim.requestShutdown() }
            if seg.lox > 1 { seg.loxVent = true }
            if seg.ch4 > 1 { seg.ch4Vent = true }
            var best = Double.greatestFiniteMagnitude
            for s2 in b.stations where s2.isBase && abs(s2.y - st.y) < best { best = abs(s2.y - st.y); plane = s2 }
        }
        event("structFail", String(format: "Structural failure: %@ at %.0f%% (q %.1f kPa, AoA %.1f°, %.1f g)", st.joint.name,
                                   util * 100, b.dynamicPressure / 1000, b.alpha * 180 / Double.pi,
                                   simd_length(b.nonGravAccelBody) / Atmosphere.g0))
        if ascending {
            // loss of vehicle: flight termination, every engine out, the autopilot / manual control stand down
            for e in engines where e.enabled && body(of: e.segment) != nil { e.sim.requestShutdown() }
            vehicleBrokeUp = true
            manual = nil
            manualPending = false
            for bd in bodies { bd.wheelActive = false; bd.wheelTorque = .zero }
            enterPhase("breakup")
        }
        guard let p = plane else {
            b.structurallyFailed = true
            event("breakup", b.name + " buckled (no separation plane): it falls as one piece")
            return
        }
        var moving: [FlightSegment] = []
        for (k, s) in b.segments.enumerated() where k < p.carries.count && p.carries[k] == 1 { moving.append(s) }
        if moving.isEmpty || moving.count == b.segments.count { b.structurallyFailed = true; return }
        let nb = splitBody(b, moving: moving)
        event("breakup", String(format: "Vehicle broke apart at the %@: %@ and %@ now fly separately", p.joint.name, b.name, nb.name))
    }

    /// Split `moving` segments off body b into a new body (same orientation and spin, velocities from the rigid
    /// motion about the old CoM). The new body's origin is the base of its lowest segment.
    @discardableResult
    func splitBody(_ b: FlightBody, moving: [FlightSegment]) -> FlightBody {
        let base: Double = moving.map { $0.offset.y }.min() ?? 0
        let comOld: DVec3 = b.comWorld
        let wW: DVec3 = simd_act(b.orientation, b.omega)
        let v0: DVec3 = b.velocity
        b.segments.removeAll { s in moving.contains { $0 === s } }
        for s in moving { s.offset -= DVec3(0, base, 0) }
        var name: String = moving.count == 1 ? moving[0].name : "debris"
        if moving.contains(where: { $0 === segU }) { name = "upper" }
        else if moving.allSatisfy({ $0.spec.side != 0 && $0.name.hasPrefix("fairing") }) { name = "fairing halves" }
        let nb = FlightBody(name: name, segments: moving)
        nb.orientation = b.orientation
        nb.position = b.toWorld(DVec3(0, base, 0))
        nb.omega = b.omega
        nb.altitude = b.altitude
        b.updateMass()
        nb.velocity = v0 + simd_cross(wW, nb.comWorld - comOld)
        b.velocity = v0 + simd_cross(wW, b.comWorld - comOld)
        b.flexWarned = false
        b.overstressTime = 0
        bodies.append(nb)
        // bookkeeping the rest of the sim reads
        if moving.contains(where: { $0 === segU }) {
            if bodyU == nil { bodyU = nb }
            if b.contains(segB) { bodyB = b; b.name = "booster" }
        }
        if moving.contains(where: { $0 === segFp || $0 === segFm }) {
            fairing = "separated"
            bodyF = [nb]
        }
        if moving.contains(where: { $0 === segP }) && !moving.contains(where: { $0 === segU }) {
            payloadSep = true
            bodyP = nb
        }
        return nb
    }
}
