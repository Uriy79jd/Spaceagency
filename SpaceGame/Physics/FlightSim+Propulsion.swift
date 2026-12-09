// FlightSim+Propulsion.swift — the flight sim's propellant system, called from three hooks (FlightSim.step and
// FlightSim+Dynamics.integrate, marked "PROPULSION HOOK"):
//   propulsionDraw(dt)      engines draw oxidiser / fuel through their feed lines (drain order top → bottom, crossfeed,
//                           header tanks) — replaces the old per-segment lox / ch4 subtraction
//   propulsionPostStep(dt)  after the bodies moved: measured tank accelerations → slosh + ullage settling, boil-off,
//                           and each engine's feed inputs for the next step (start interlock, gas ingestion, depletion)
//   sloshTorque(b, com:)    moment of the liquid's relative motion on the structure (added to the body torque)
// plus the player API (crossfeed, header feed), the per-stage readouts (Δv by the rocket equation, burn time) and
// the PropellantMassSample list for the rigid-body side.
// Depends on: FlightTank / Slosh / EngineSpec (Physics/Propulsion), FlightBody, OrbitFrames. Foundation + simd only.

import Foundation
import simd

/// Propellant-system state of one FlightSim (FlightSim.propulsion).
final class FlightPropulsionState: PropellantMassSource {
    /// Lateral fuel slosh (Settings → Fuel slosh, off by default): the first sloshing mode's spring–mass, its torque
    /// on the structure and the controllers' slosh compensation. Off: the liquid rides rigidly with its tank sideways;
    /// the axial settling (ullage: the bulk floating off the outlet in free fall) is still modelled while `ullage` is on.
    var slosh = false
    /// Feed requirements: start interlock on unsettled propellant, gas ingestion (off: feed always ready).
    var ullage = true
    /// Cryogenic boil-off (off by default: modern stages top off to launch and burn within minutes).
    var boilOff = false
    /// Crossfeed between connected segments (engines draw the other stage's tanks once their own run dry).
    var crossfeed = false
    /// Segments whose engines are switched onto their header tanks (landing).
    var headerFeed = Set<String>()

    /// Last physics step's motion per segment (the slosh model differentiates it into accelerations). `time` lets
    /// updateLiquid reject a sample that is not exactly one step old (rails warp, a teleport): differencing across a
    /// time skip reads the orbit's whole Δv as one step's acceleration and slams the liquid into the wall.
    /// `quiet` > 0: steps still to skip as slosh input after a time skip (the first physics step after rails
    /// re-establishes the integrator's own velocity history; only then is a difference a real acceleration).
    struct Kinematics { var velocity: DVec3; var com: DVec3; var omega: DVec3; var time: Double; var quiet: Int = 0 }
    var kinematics: [ObjectIdentifier: Kinematics] = [:]
    var held = Set<String>()                 // engines whose start is waiting for an ullage settle (event edges)
    var heldTime: [String: Double] = [:]     // s each held start has waited
    var venting = Set<ObjectIdentifier>()    // bodies settling their propellant on the ullage-gas vent (event edges)
    var cutoffs: [String: Int] = [:]         // depletion cutoffs / gas failures already reported, per engine

    /// PropellantMassSource (rigid body ← propulsion): every tank of the segment, slosh / ullage offsets in `com`.
    func propellantSamples(for segment: FlightSegment) -> [PropellantMassSample] { segment.tankSamples }
}

/// One stage's propellant readout (telemetry + HUD).
struct StagePropellantReadout: Equatable {
    var stage: Int                           // 1 booster, 2 upper
    var oxidizer: Double = 0                 // kg
    var fuel: Double = 0                     // kg
    var capacity: Double = 0                 // kg at a full load
    var fraction: Double = 0                 // on board / capacity
    var usable: Double = 0                   // kg burnable at the mixture ratio
    var deltaV: Double = 0                   // m/s, rocket equation: Isp·g0·ln(m0 / (m0 − usable))
    var isp: Double = 0                      // s, thrust-weighted, current ambient (upper stage while stacked: vacuum)
    var burnTime: Double = 0                 // s at full throttle of the enabled engines
    var massFlow: Double = 0                 // kg/s now
    var twr: Double = 0                      // full-throttle thrust / local weight of what the stage pushes
    var settled = true                       // propellant over the outlets
    var feed = ""                            // "", "ULLAGE", "HEADER", "XFEED", "DRY"
}

extension FlightSim {

    // MARK: feed lines

    struct EngineFeed {
        var ox: FlightTank? = nil            // tank the engine draws oxidiser from now
        var fuel: FlightTank? = nil
        var oxList: [FlightTank] = []
        var fuelList: [FlightTank] = []
        var depleted = false                 // one side has nothing left anywhere it can reach
        var header = false
        var crossfed = false
    }

    /// Feed lines of an engine: its own segment's tanks in drain order, then (crossfeed on) the connected segments',
    /// then its header tanks. Header tanks take over when switched on, or when the main tank is dry / unsettled.
    /// Every engine of a segment shares its segment's lines.
    func feed(_ e: FlightEngine) -> EngineFeed { feed(segment: e.segment) }

    func feed(segment seg: FlightSegment) -> EngineFeed {
        var f = EngineFeed()
        let ps = propulsion
        let onHeaders = ps.headerFeed.contains(seg.name)
        let b: FlightBody? = ps.crossfeed ? body(of: seg) : nil
        func list(_ role: TankRole) -> [FlightTank] {
            var main: [FlightTank] = []
            var headers: [FlightTank] = []
            var headerFull = false
            for t in seg.tanks where t.spec.role == role {
                if t.spec.header { headers.append(t); headerFull = headerFull || t.mass > 0 } else { main.append(t) }
            }
            if let b = b {
                for other in b.segments where other !== seg {
                    for t in other.tanks where t.spec.role == role && !t.spec.header { main.append(t) }
                }
            }
            if onHeaders && headerFull { return headers }
            return headers.isEmpty ? main : main + headers
        }
        func pick(_ l: [FlightTank]) -> FlightTank? {
            var active: FlightTank? = nil
            var header: FlightTank? = nil
            for t in l where t.mass > 0 {
                if t.spec.header { if header == nil { header = t } } else if active == nil { active = t }
            }
            if let a = active, !ps.ullage || a.settled >= 0.999 { return a }
            return header ?? active
        }
        f.oxList = list(.oxidizer)
        f.fuelList = list(.fuel)
        f.ox = pick(f.oxList)
        f.fuel = pick(f.fuelList)
        f.depleted = !f.oxList.isEmpty && (f.ox == nil || f.fuel == nil)
        f.header = (f.ox?.spec.header ?? false) || (f.fuel?.spec.header ?? false)
        if ps.crossfeed {
            f.crossfed = (f.ox.map { t in !seg.tanks.contains { $0 === t } } ?? false) || (f.fuel.map { t in !seg.tanks.contains { $0 === t } } ?? false)
        }
        return f
    }

    /// PROPULSION HOOK (FlightSim.step, after the engines stepped): every engine draws its oxidiser / fuel flow from the
    /// tank its feed line selects; a tank running dry mid-step passes the rest to the next one down the line.
    func propulsionDraw(_ dt: Double) {
        var demand: [ObjectIdentifier: Double] = [:]
        var lines: [ObjectIdentifier: [FlightTank]] = [:]
        var order: [FlightTank] = []
        func add(_ t: FlightTank?, _ list: [FlightTank], _ flow: Double) {
            guard let t = t else { return }
            let k = ObjectIdentifier(t)
            if demand[k] == nil { demand[k] = 0; lines[k] = list; order.append(t) }
            demand[k]! += flow
        }
        var seg: FlightSegment? = nil
        var f = EngineFeed()
        for e in engines where !e.segment.tanks.isEmpty && !e.sim.isSolid {
            if seg !== e.segment { seg = e.segment; f = feed(segment: e.segment) }
            add(f.ox, f.oxList, e.sim.oxFlow)
            add(f.fuel, f.fuelList, e.sim.fuelFlow)
        }
        for t in order {
            let k = ObjectIdentifier(t)
            let want: Double = demand[k]! * dt
            if want <= t.mass {
                t.mass = max(0, t.mass - want)
                continue
            }
            var rem: Double = want - t.mass
            t.mass = 0
            for n in lines[k]! where n !== t && n.mass > 0 && rem > 0 {
                let take: Double = min(n.mass, rem)
                n.mass -= take
                rem -= take
            }
        }
    }

    // MARK: slosh, settling, feed inputs

    /// PROPULSION HOOK (FlightSim.step, after the bodies were integrated).
    func propulsionPostStep(_ dt: Double) {
        let ps = propulsion
        if ps.slosh || ps.ullage {
            for b in bodies {
                for seg in b.segments where !seg.tanks.isEmpty { updateLiquid(b, seg, dt) }
            }
        }
        if ps.ullage { ventSettle(dt) }
        if ps.boilOff {
            for b in bodies {
                for seg in b.segments { for t in seg.tanks where t.spec.substance.cryogenic && t.mass > 0 { boil(t, dt) } }
            }
        }
        var fseg: FlightSegment? = nil
        var f = EngineFeed()
        for e in engines where !e.segment.tanks.isEmpty && !e.sim.isSolid {
            if fseg !== e.segment { fseg = e.segment; f = feed(segment: e.segment) }
            let s = e.sim
            s.feedDepleted = f.depleted
            if ps.ullage {
                let so: Double = f.ox?.settled ?? 0
                let sf: Double = f.fuel?.settled ?? 0
                let settled: Double = min(so, sf)
                s.feedReady = settled >= 0.999 && !f.depleted
                s.feedGas = f.depleted ? 0 : 1 - settled
            } else {
                s.feedReady = !f.depleted
                s.feedGas = 0
            }
            if s.startPending { ps.heldTime[e.id, default: 0] += dt } else { ps.heldTime[e.id] = nil }
            if s.startPending && !ps.held.contains(e.id) {
                ps.held.insert(e.id)
                event("ullage", e.id + (f.depleted ? " start held: no propellant at the feed" :
                                         " start held: propellant unsettled, waiting for an ullage settle"))
            } else if !s.startPending && ps.held.contains(e.id) {
                ps.held.remove(e.id)
                event("ullage", e.id + (s.phase == .safed ? " start abandoned: propellant never settled" : " propellant settled: start proceeds"))
                if s.phase == .safed, let b = body(of: e.segment) {
                    burnBlocker = rcsAvailable(b) ? "PROPELLANT UNSETTLED: engine could not start" : "NO RCS GAS: can't settle propellant"
                }
            }
            s.maxStartHold = ps.ullage ? GuidanceTuning.ventSettleMaxHold : 30
            if s.phase.isRunning && s.thrust > 0 && controlledBody.contains(e.segment) { burnBlocker = "" }
            let n: Int = s.depletionCutoffs + s.gasIngestionFailures
            if n > (ps.cutoffs[e.id] ?? 0) {
                ps.cutoffs[e.id] = n
                event("feed", e.id + (s.phase == .failure ? " failed: gas ingested at the pump inlet (unsettled propellant)"
                                                       : " shut down: propellant depleted"))
            }
        }
    }

    /// Safety net for a start held on unsettled propellant when nothing else settles it (RCS dry, valves closed, or a
    /// craft without RCS): after GuidanceTuning.ventSettleDelay s the stage vents ullage gas aft through its vent
    /// nozzles (propulsive venting, as the S-IVB did; Starship's own RCS runs on ullage gas) — a small +Y push of
    /// GuidanceTuning.ventSettleAccel that settles the liquid over the outlets in some seconds. Only while the measured
    /// settling acceleration is below half of it (an RCS ullage settle in progress takes precedence). Returns the
    /// bodies venting this step. Generic: any craft, autopilot or manual.
    private func ventSettle(_ dt: Double) {
        let ps = propulsion
        var now = Set<ObjectIdentifier>()
        for b in bodies where !(b.landed || b.held || b.resting) {
            var want = false
            let was: Bool = ps.venting.contains(ObjectIdentifier(b))
            for e in engines where b.contains(e.segment) && e.sim.startPending && (ps.heldTime[e.id] ?? 0) >= GuidanceTuning.ventSettleDelay {
                let f = feed(e)
                if f.depleted { continue }
                if was { want = true; continue }            // once venting, keep on until the start goes ahead
                var axial = 1e9
                for t in [f.ox, f.fuel] { if let t = t, t.mass > 1 { axial = min(axial, t.slosh.axial) } }
                if axial < 0.5 * GuidanceTuning.ventSettleAccel { want = true }
            }
            if !want { continue }
            now.insert(ObjectIdentifier(b))
            let yw: DVec3 = simd_act(b.orientation, DVec3(0, 1, 0))
            b.velocity += yw * (GuidanceTuning.ventSettleAccel * dt)
        }
        for b in bodies where now.contains(ObjectIdentifier(b)) && !ps.venting.contains(ObjectIdentifier(b)) {
            event("ullage", "Settling propellant on the ullage-gas vent (no RCS ullage)")
        }
        ps.venting = now
    }

    /// Venting ullage gas to settle propellant on body b now (HUD note).
    func ventSettling(_ b: FlightBody) -> Bool { propulsion.venting.contains(ObjectIdentifier(b)) }

    /// Tank-wall accelerations from the body's measured motion (velocity change minus gravity, angular acceleration),
    /// then each tank's slosh / settling step.
    private func updateLiquid(_ b: FlightBody, _ seg: FlightSegment, _ dt: Double) {
        let key = ObjectIdentifier(seg)
        let comW = b.comWorld
        let now = FlightPropulsionState.Kinematics(velocity: b.velocity, com: comW, omega: b.omega, time: time)
        guard let k = propulsion.kinematics[key] else { propulsion.kinematics[key] = now; return }
        propulsion.kinematics[key] = now
        let gap: Double = time - k.time
        if abs(gap - dt) > 0.5 * dt { return }          // not one step apart (rails / skip): reseeded, no slosh input
        if k.quiet > 0 {                                // just off rails: one more step of history before measuring
            propulsion.kinematics[key]?.quiet = k.quiet - 1
            return
        }
        // the integrator's own gravity (patched conic + J2, FlightSim+Orbit): J2 ≈ 0.015 m/s² at LEO is the size of an
        // RCS ullage push, so plain −μr/r³ here would read as a phantom ullage / anti-ullage force
        let g: DVec3 = gravityForce(b, k.com, mass: 1)
        let dv: DVec3 = b.velocity - k.velocity
        let aW: DVec3 = dv / dt - g
        // a measured acceleration beyond what any force on board can give (10 g lateral) is a bookkeeping jump
        // (a teleport, a reseeded state), not a load on the liquid: clamp it
        var aB: DVec3 = simd_act(b.orientation.inverse, aW)
        let lat: Double = (aB.x * aB.x + aB.z * aB.z).squareRoot()
        let latMax: Double = 10 * Atmosphere.g0
        if lat > latMax { let k2: Double = latMax / lat; aB.x *= k2; aB.z *= k2 }
        let w: DVec3 = b.omega
        let alpha: DVec3 = (b.omega - k.omega) / dt
        let qi = seg.rotation.inverse
        let wT: DVec3 = simd_act(qi, w)
        for t in seg.tanks {
            if t.mass <= 1 { t.slosh = SloshState(); continue }
            let h: Double = t.liquidHeight
            let y: Double = t.spec.baseY + t.slosh.u + max(t.slosh.sloshHeight, h * 0.5)
            let r: DVec3 = seg.toBody(DVec3(t.spec.axis.x, y, t.spec.axis.y)) - b.com
            let tang: DVec3 = simd_cross(alpha, r)
            let cent: DVec3 = simd_cross(w, simd_cross(w, r))
            let aPt: DVec3 = aB + tang + cent
            let aT: DVec3 = simd_act(qi, aPt)
            let aL: DVec3 = simd_act(qi, aB)
            let input = SloshInput(axial: aT.y, lateral: SIMD2<Double>(aT.x, aT.z), linearLateral: SIMD2<Double>(aL.x, aL.z), rate: wT)
            SloshModel.step(&t.slosh, input: input, liquid: t.mass, radius: t.spec.radius, height: h, travel: t.travel,
                            baffles: t.spec.baffles, dt: dt)
            if !propulsion.slosh { t.slosh.clearLateral() }   // fuel slosh off: settling only, no sideways motion
        }
    }

    /// Time skip (on-rails warp, or any jump that moves a body without the integrator): the liquid's relative motion
    /// is damped out over the skipped time (free-drag time constant ≈ 20 s, rails steps are minutes), so the lateral
    /// slosh and the bulk's axial speed are zeroed; where the bulk floats (u) is kept. The motion history is reseeded
    /// so the next physics step does not difference across the skip. Generic: every body, any craft, autopilot or not.
    func settleLiquidAfterSkip() {
        for b in bodies {
            for seg in b.segments where !seg.tanks.isEmpty {
                for t in seg.tanks {
                    t.slosh.q = .zero
                    t.slosh.qDot = .zero
                    t.slosh.uDot = 0
                    t.slosh.force = .zero
                    t.slosh.springForce = .zero
                    t.slosh.recentAxial = 0
                    t.slosh.rebounded = true
                }
                let comW: DVec3 = b.comWorld
                propulsion.kinematics[ObjectIdentifier(seg)] = FlightPropulsionState.Kinematics(velocity: b.velocity, com: comW, omega: b.omega,
                                                                                                 time: time, quiet: 1)
            }
        }
    }

    /// Boil-off of a cryogenic tank: wall heat flux over the wetted area / latent heat (vented overboard).
    private func boil(_ t: FlightTank, _ dt: Double) {
        let r: Double = t.spec.radius
        let wet: Double = 2 * Double.pi * r * t.liquidHeight + Double.pi * r * r
        let dm: Double = t.spec.substance.wallHeatFlux * wet / t.spec.substance.latentHeat * dt
        let m: Double = min(dm, t.mass)
        t.mass -= m
        t.boiledOff += m
    }

    /// PROPULSION HOOK (FlightSim+Dynamics.integrate, the summed body torque just before the rate update).
    /// The slosh masses are carried in the body's mass properties (their shifted CoM), but in pitch / yaw they ride on
    /// their springs instead of turning with the structure. So: add the moment of their force on the structure, and
    /// solve the rate update with the structure's inertia (I − Σ m₁·r²) — written as a per-axis scale of the torque,
    /// because the integrator divides by the full inertia. Implicit in the angular acceleration (stable); returns
    /// `torque` unchanged when nothing sloshes.
    func sloshAdjustedTorque(_ b: FlightBody, _ torque: DVec3, inertia I: DVec3, com: DVec3) -> DVec3 {
        var tq = DVec3.zero
        var any = false
        for s in b.segments {
            for t in s.tanks where t.mass > 1 && t.slosh.massFraction > 0 {
                any = true
                let p: DVec3 = s.toBody(t.sloshPoint)
                let f: DVec3 = s.vecToBody(t.slosh.force)
                tq += simd_cross(p - com, f)
            }
        }
        if !any { return torque }
        let k: DVec3 = sloshInertiaScale(b, inertia: I, com: com)
        let sum: DVec3 = torque + tq
        return DVec3(sum.x * k.x, sum.y, sum.z * k.z)
    }

    /// Rate-update scale of the riding slosh masses (I / (I − Σ m₁·r²) per pitch / yaw axis, 1 on roll). A slosh mass
    /// pinned on the tank wall (|q| at the travel limit) moves with the structure and is not counted; the structure
    /// keeps at least SloshModel.minStructureInertia of the inertia (bounds the amplification at 2×). Controllers
    /// divide their pitch / yaw torque by it so a commanded angular acceleration is the one the structure gets.
    func sloshInertiaScale(_ b: FlightBody, inertia I: DVec3, com: DVec3) -> DVec3 {
        if !propulsion.slosh { return DVec3(1, 1, 1) }
        var dx = 0.0
        for s in b.segments {
            for t in s.tanks where t.mass > 1 && t.slosh.massFraction > 0 {
                let qMax: Double = SloshModel.wallFraction * t.spec.radius
                if simd_length(t.slosh.q) >= 0.98 * qMax { continue }
                let ms: Double = t.mass * t.slosh.massFraction
                let r: DVec3 = s.toBody(t.sloshPoint) - com
                dx += ms * r.y * r.y
            }
        }
        if dx <= 0 { return DVec3(1, 1, 1) }
        let f: Double = SloshModel.minStructureInertia
        let kx: Double = I.x / max(I.x - dx, f * I.x)
        let kz: Double = I.z / max(I.z - dx, f * I.z)
        return DVec3(kx, 1, kz)
    }

    // MARK: player API

    /// Fuel slosh on / off (Settings → Fuel slosh, off by default; independent of Structural breakups).
    /// Off: the liquid moves sideways with its tank as a rigid mass — every tank's lateral slosh state is cleared at
    /// once (no lateral offset, no spring force or torque, no slosh compensation in the attitude controllers).
    /// Propellant settling for engine starts (ullage) keeps running.
    var sloshEnabled: Bool {
        get { propulsion.slosh }
        set {
            guard propulsion.slosh != newValue else { return }
            propulsion.slosh = newValue
            propulsion.kinematics.removeAll()
            if !newValue {
                for b in bodies { for s in b.segments { for t in s.tanks { t.slosh.clearLateral() } } }
                for b in bodies { b.updateMass() }
            }
        }
    }

    /// Settings → Structural breakups: on = overstressed joints can fail; off = the structure never fails.
    func applyStructuralBreakups(_ on: Bool) {
        structuralFailures = on
        if !on { pendingBreakups.removeAll() }
    }

    /// Crossfeed between the connected stages on/off.
    func setCrossfeed(_ on: Bool) {
        guard propulsion.crossfeed != on else { return }
        propulsion.crossfeed = on
        event("crossfeed", on ? "Crossfeed open: engines draw the connected stage's tanks when their own run dry" : "Crossfeed closed")
    }

    /// Switch a segment's engines onto (or off) its header tanks.
    func setHeaderFeed(_ segment: String, _ on: Bool) {
        if on { propulsion.headerFeed.insert(segment) } else { propulsion.headerFeed.remove(segment) }
        event("headerFeed", segment + (on ? " engines on the header tanks" : " engines back on the main tanks"))
    }

    var hasHeaderTanks: Bool { [segB, segU].contains { $0.tanks.contains { $0.spec.header } } }

    /// Tank-card actions: switch the stage's engines onto / off its header tanks (only when it has them).
    func headerFeedActions(_ seg: FlightSegment) -> [FlightPartInfo.Action] {
        guard seg.tanks.contains(where: { $0.spec.header && $0.mass > 0 }), body(of: seg).map({ !$0.landed }) ?? false else { return [] }
        return [propulsion.headerFeed.contains(seg.name) ? .headerFeedOff : .headerFeedOn]
    }

    /// Tank-card state suffix: settling / header / feed notes.
    func tankFeedNote(_ seg: FlightSegment, ox: Bool) -> String {
        var settled = 1.0
        for t in seg.tanks where (t.spec.role == .oxidizer) == ox && t.mass > 1 && !t.spec.header { settled = min(settled, t.settled) }
        var s = settled < 0.999 ? " · UNSETTLED" : ""
        if propulsion.headerFeed.contains(seg.name) { s += " · header feed" }
        return s
    }

    /// Player crossfeed / header-feed actions (FlightSim.perform routes them here).
    func performPropulsion(_ action: FlightPartInfo.Action, on id: String) -> Bool {
        switch action {
        case .crossfeedOn, .crossfeedOff:
            guard bodyU == nil else { return false }
            setCrossfeed(action == .crossfeedOn)
            return true
        case .headerFeedOn, .headerFeedOff:
            let seg: FlightSegment = id.hasPrefix("upper") ? segU : segB
            guard seg.tanks.contains(where: { $0.spec.header }) else { return false }
            setHeaderFeed(seg.name, action == .headerFeedOn)
            return true
        default:
            return false
        }
    }

    /// Every tank's mass report (segment frame) — the rigid-body side's input.
    var propellantSamples: [PropellantMassSample] {
        var out: [PropellantMassSample] = []
        for b in bodies { for s in b.segments { out += s.propellantSamples() } }
        return out
    }

    // MARK: per-stage readouts

    private func itemsMass(_ s: FlightSegment) -> Double {
        var m = 0.0
        for it in s.items() { m += it.0 }
        return m
    }

    /// Stage 1 (booster) and stage 2 (upper) propellant, Δv and burn time for telemetry and the HUD.
    func stageReadouts() -> [StagePropellantReadout] {
        var out: [StagePropellantReadout] = []
        let stacked = bodyU == nil
        for (k, seg) in [segB, segU].enumerated() {
            var r = StagePropellantReadout(stage: k + 1)
            r.oxidizer = seg.lox
            r.fuel = seg.ch4
            r.capacity = seg.capacity(.oxidizer) + seg.capacity(.fuel)
            r.fraction = r.capacity > 0 ? (r.oxidizer + r.fuel) / r.capacity : 0
            let mr: Double = seg.spec.mixtureRatio
            r.usable = max(0, min(r.oxidizer * (1 + mr) / mr, r.fuel * (1 + mr)))
            // what this stage pushes: the stack / its own body, or (upper while stacked) the upper + fairing + payload
            var m0: Double = 0
            if k == 0 || !stacked { m0 = body(of: seg)?.mass ?? itemsMass(seg) }
            else { for s in [segU, segFp, segFm, segP] { m0 += itemsMass(s) } }
            var f = 0.0, md = 0.0, mdNow = 0.0
            var settled = true, header = false, xfeed = false, dry = false
            for e in engines where e.segment === seg && e.enabled {
                let pa: Double = (k == 1 && stacked) ? 0 : e.sim.ambient.pressure
                let p = e.sim.spec.fullThrottle(ambient: pa)
                f += p.thrust
                md += p.massFlow
                mdNow += e.sim.massFlow
                let fd = feed(e)
                settled = settled && (fd.ox?.settled ?? 0) >= 0.999 && (fd.fuel?.settled ?? 0) >= 0.999
                header = header || fd.header
                xfeed = xfeed || fd.crossfed
                dry = dry || fd.depleted
            }
            r.massFlow = mdNow
            r.isp = md > 0 ? f / (md * Atmosphere.g0) : 0
            let mf: Double = m0 - r.usable
            if m0 > 0 && mf > 0 && r.isp > 0 { r.deltaV = r.isp * Atmosphere.g0 * log(m0 / mf) }
            r.burnTime = md > 0 ? r.usable / md : 0
            let rr: Double = simd_length(body(of: seg)?.comWorld ?? DVec3(OrbitFrames.earthRadius, 0, 0))
            let gl: Double = OrbitFrames.mu / (rr * rr)
            r.twr = m0 > 0 ? f / (m0 * gl) : 0
            r.settled = settled || !propulsion.ullage
            r.feed = dry ? "DRY" : (!r.settled ? "ULLAGE" : (header ? "HEADER" : (xfeed ? "XFEED" : "")))
            out.append(r)
        }
        return out
    }
}
