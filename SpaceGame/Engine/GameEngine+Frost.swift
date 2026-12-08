// GameEngine+Frost.swift — cryogenic tank frost and pad boil-off vapour:
//   updateTankFrost(f)        fixed step (TSR): the sim's tank export → TankFrostField (wall energy / frost history)
//   tsrStackFrost(f)          per TSR stack component (booster, ship): FrostDraw in that component's mesh space
//   craftTankFrost(...)       per builder tank part in flight (tsrCraftDraws)
//   tv1FrostDraw(v)           TV-1 hop vehicle: frost line from its two tanks' fill (lagging as they drain)
//   emitFrostVapour(dt, f)    cold condensation vapour rolling off the frosted walls + boil-off vents on the pad,
//                             fading out with airspeed / altitude after liftoff
// One path for every vehicle: the shared PBR material reads FrostUniforms (PBR.metal applyTankFrost).
// Depends on: FlightSim (+FrostExport), TankFrost, TankFrostDraw, StackMesh / TSRRender, ParticleSystem.

import Foundation
import simd
import QuartzCore

extension GameEngine {

    /// FIXED STEP (TSR): advance the frost model by the flight sim's elapsed time (warp included: the model integrates
    /// the wall exactly, so a long time skip is safe). A new flight starts from the pad loading history.
    func updateTankFrost(_ f: FlightSim) {
        let owner = ObjectIdentifier(f)
        if tankFrostOwner != owner {
            tankFrost.reset()
            tankFrostOwner = owner
            tankFrostTime = f.time
        }
        var states = f.tankLiquidStates()
        if let plan = tsrPlan { GameEngine.markInsulated(&states, plan) }
        let dt: Double = max(0, f.time - tankFrostTime)
        tankFrostTime = f.time
        tankFrost.update(states, dt: dt, spinUp: true)
        tankFrostStates = states
    }

    /// Builder hydrolox tanks keep their default orange foam (SOFI) skin: insulated, so the skin stays warm and does not
    /// frost (a stainless finish frosts heavily). Tank ids: "<segment>.t<part id>.lox / .fuel" (CraftFlightPlan.tankPair).
    static func markInsulated(_ states: inout [TankLiquidState], _ plan: CraftFlightPlan) {
        for i in states.indices {
            let parts = states[i].tankID.split(separator: ".")
            guard parts.count >= 3, parts[1].hasPrefix("t"), let pid = Int(parts[1].dropFirst()),
                  let part = plan.craft.part(pid) else { continue }
            states[i].insulated = part.propellant == .hydrolox && part.finish == nil
        }
    }

    /// Stable 0…10 noise seed of a name (frost fringe differs per tank, same every replay).
    static func frostSeed(_ name: String) -> Float {
        var h: UInt32 = 2166136261
        for b in name.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return Float(h % 10_000) / 1_000
    }

    /// Frost descriptions of one segment's tanks, in a mesh space given by `segToMesh`.
    func segmentFrost(_ segment: String, idPrefix: String? = nil, segToMesh: float4x4, vacuum: Float) -> FrostDraw? {
        var list: [(TankLiquidState, TankFrostOutput)] = []
        for s in tankFrostStates where s.segment == segment {
            if let p = idPrefix, !s.tankID.hasPrefix(p) { continue }
            guard let o = tankFrost.output(s.tankID) else { continue }
            list.append((s, o))
        }
        if list.isEmpty { return nil }
        return FrostDraw.make(list, segToMesh: segToMesh, seed: GameEngine.frostSeed(idPrefix ?? segment), vacuum: vacuum)
    }

    /// TSR stack: the booster and ship skins (+ their weld rings) frost; mesh space = restTransform⁻¹ · T(meshOrigin).
    func tsrStackFrost(_ f: FlightSim) -> [Int: FrostDraw] {
        let m = tsrModel
        let iS2: Int = 1 + m.engines.count + 1
        var out: [Int: FrostDraw] = [:]
        let pAmb: Double = f.bodies.first?.ambient.pressure ?? 0
        let airShare: Double = min(1, max(0, pAmb / 5_000))
        let vac = Float(1 - airShare)
        let bMesh: float4x4 = m.booster.restTransform.inverse
        if let d = segmentFrost("booster", segToMesh: bMesh, vacuum: vac) { out[0] = d }
        let uMesh: float4x4 = m.s2.restTransform.inverse * float4x4(translation: Vec3(0, m.config.s2Base, 0))
        if let d = segmentFrost("upper", segToMesh: uMesh, vacuum: vac) { out[iS2] = d }
        return out
    }

    /// One builder tank part in flight: its own oxidiser / fuel pair, in part-local space.
    func craftTankFrost(segment: String, partID: Int, partPose: float4x4) -> FrostDraw? {
        segmentFrost(segment, idPrefix: "\(segment).t\(partID).", segToMesh: partPose.inverse, vacuum: 0)
    }

    /// TV-1: its two tanks (aft LOX, forward CH4) mapped onto the TV1Mesh barrel by fill fraction; the frost line of each
    /// lags its falling level (≈ 40 s, sea-level wall warming) and follows a rising one at once.
    func tv1FrostDraw(_ v: TV1Vehicle) -> FrostDraw? {
        guard v.frost > 0.05 else { return nil }
        let now: Double = CACurrentMediaTime()
        let dt: Double = min(max(now - tv1FrostClock, 0), 0.25)
        tv1FrostClock = now
        let yB = 4.4, yTop = 10.3
        let span: Double = TV1Assembly.barrelTop - TV1Vehicle.loxBase
        let share: Double = span > 0.1 ? (TV1Vehicle.ch4Base - TV1Vehicle.loxBase) / span : 0.45
        let bulk: Double = 4.6 + 5.7 * share
        let lOx: Double = yB + min(max(v.tanks.lox.fillFraction, 0), 1) * (bulk - 0.25 - yB)
        let lFu: Double = bulk + min(max(v.tanks.ch4.fillFraction, 0), 1) * (yTop - 0.2 - bulk)
        let k: Double = 1 - exp(-dt / 40)
        var lag = tv1FrostLines ?? SIMD2<Double>(lOx, lFu)
        lag.x = lOx > lag.x ? lOx : lag.x + (lOx - lag.x) * k
        lag.y = lFu > lag.y ? lFu : lag.y + (lFu - lag.y) * k
        tv1FrostLines = lag
        var d = FrostDraw()
        func tank(_ lo: Double, _ hi: Double, _ level: Double, _ line: Double) -> FrostTankDraw {
            var e = FrostTankDraw()
            e.range = Vec4(Float(lo), Float(hi), 1, 1)
            e.plane = Vec4(0, 1, 0, Float(level))
            e.lines = Vec4(Float(line), Float(level + (line - level) * 0.3), Float(line), 0)
            e.state = Vec4(0, 0.12, Float(level), 0.8)
            return e
        }
        d.tanks = [tank(yB, bulk - 0.25, lOx, lag.x), tank(bulk, yTop - 0.2, lFu, lag.y)]
        d.info = Vec4(2, 4.2, 0, 0)
        return d
    }

    /// FIXED STEP (TSR): condensation vapour. Humid air chilled by the frosted walls sinks and rolls down the vehicle in
    /// sheets that drift downwind; boil-off vents near each cryogenic tank top puff a heavier plume while it sits on the
    /// pad. Both need air and fade out quickly with airspeed (≈ 30 m/s e-folding) and height after liftoff.
    func emitFrostVapour(dt: Double, _ f: FlightSim) {
        let fdt = Float(dt)
        let poses = f.segmentPoses()
        let onPad: Bool = f.tLiftoff == nil
        let sinceLiftoff: Double = f.tPlus ?? 0
        var budget: Float = 0
        for s in tankFrostStates {
            guard let o = tankFrost.output(s.tankID), let pose = poses[s.segment], FrostDraw.strength(s) > 0 else { continue }
            let amb = s.ambient
            let air: Float = Float(min(1, max(0, amb.density / 1.225)))
            let fade: Float = Float(exp(-amb.airspeed / 30)) * air
            if fade < 0.02 { continue }
            let frosted: Float = Float(max(0, min(o.frostTop, s.wallTop) - s.wallBottom))
            guard frosted > 0.3 else { continue }
            let r: Double = s.radius + 0.06
            let lo: Double = s.wallBottom
            let hi: Double = max(lo, min(o.frostTop, s.wallTop))
            // sheets off the frosted wall: ~1 billow per 9 m² per second, capped per frame budget
            let area: Float = frosted * Float(2 * Double.pi * r)
            let rate: Float = min(area / 9, 70) * fade
            budget += rate
            if budget > 160 { break }
            let q = pose.orientation
            let base = pose.position
            particles.emit(.vapor, rate: rate, dt: fdt) { rg in
                let ang: Double = Double(rg.unit()) * 2 * Double.pi
                let y: Double = lo + (hi - lo) * Double(rg.unit())
                let radial = DVec3(sin(ang), 0, cos(ang))
                let pSeg = DVec3(s.axis.x, y, s.axis.y) + radial * r
                let pw: Vec3 = self.tsrWorld(base + simd_act(q, pSeg)).float
                let out: Vec3 = simd_act(q, radial).float
                let vel: Vec3 = out * (0.3 + 0.5 * rg.unit()) + Vec3(0, -0.8 - 0.8 * rg.unit(), 0)
                let life: Float = 3.5 + 2.5 * rg.unit()
                let size1: Float = 2.5 + 3.0 * rg.unit()
                return Particle(pos: pw, vel: vel, age: 0, life: life, size0: 0.5, size1: size1,
                                kind: .vapor, rot: rg.unit() * 6.28, seed: rg.unit())
            }
            // boil-off vent near the top of the tank (+X side): only on the pad and the first seconds of flight
            let ventOn: Float = onPad ? 1 : Float(max(0, 1 - sinceLiftoff / 6))
            if ventOn > 0.01 && s.fill > 0.05 {
                let vr: Float = (s.segment == "booster" ? 45 : 22) * ventOn * fade
                let pv: Vec3 = tsrWorld(base + simd_act(q, DVec3(s.axis.x + s.radius + 0.1, s.wallTop - 0.5, s.axis.y))).float
                let dv: Vec3 = simd_normalize(simd_act(q, DVec3(1, -0.15, 0)).float)
                particles.emit(.vapor, rate: vr, dt: fdt) { rg in
                    let jit = Vec3(rg.signed(), rg.signed(), rg.signed()) * 0.25
                    let vel: Vec3 = simd_normalize(dv + jit) * (6 + 6 * rg.unit())
                    let life: Float = 4 + 3 * rg.unit()
                    let size1: Float = 4 + 4 * rg.unit()
                    return Particle(pos: pv, vel: vel, age: 0, life: life, size0: 0.6, size1: size1,
                                    kind: .vapor, rot: rg.unit() * 6.28, seed: rg.unit())
                }
            }
        }
    }
}
