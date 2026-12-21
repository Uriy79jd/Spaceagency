// GameEngine+Frost.swift — cryogenic tank frost and pad boil-off vapour:
//   updateTankFrost(f)        fixed step (TSR): the sim's tank export → TankFrostField (wall energy / frost history)
//   tsrStackFrost(f)          per TSR stack component (booster, ship): FrostDraw in that component's mesh space
//   craftTankFrost(...)       per builder tank part in flight (tsrCraftDraws)
//   tv1FrostDraw(v)           TV-1 hop vehicle: frost line from its two tanks' fill (lagging as they drain)
//   emitFrostVapour(dt, f)    fog of chilled air running down the cold walls, falling off below them and spreading
//                             over the pad; follows the cold wall (fill level), fades with airspeed / altitude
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

    /// GPU code of a cold-wall vapour sheet (Particles.metal, kind 0): 0.05 + 0.4 × (seconds it still runs down the cold
    /// wall / 40). Plain vapour is 0.
    static func wallVapourCode(_ wallTime: Double) -> Float { Float(0.05 + 0.4 * min(max(wallTime, 0), 40) / 40) }

    /// FIXED STEP (TSR): condensation vapour off the cryogenic walls. Humid air touching a wall at cryogenic temperature
    /// is chilled below its dew point (a fog) and made denser than the air around it, so it falls: a thin sheet runs down
    /// the cold wall (re-chilled all the way, ~2.5 m/s, sheltered from the wind), then leaves the bottom of the cold
    /// band as a dense plume that keeps falling while it mixes and warms, and spreads out as low fog over whatever it
    /// lands on (pad deck, mount, ground), drifting downwind (Particles.metal). It starts only where the wall is cold
    /// (TankFrostOutput.coldTop: the wetted wall and the band just above the liquid that has not warmed yet), so it
    /// tracks the fill level, and dies away gradually after detanking (the wall warms) or after liftoff (airspeed,
    /// thinner air). Nothing comes out of a point in mid-air.
    func emitFrostVapour(dt: Double, _ f: FlightSim) {
        let fdt = Float(dt)
        let poses = f.segmentPoses()
        let fall: Double = 2.5                                         // m/s, sheet speed down the cold wall
        var budget: Float = 0
        for s in tankFrostStates {
            guard let o = tankFrost.output(s.tankID), let pose = poses[s.segment], FrostDraw.strength(s) > 0 else { continue }
            let amb = s.ambient
            let air: Float = Float(min(1, max(0, amb.density / 1.225)))
            let fade: Float = Float(exp(-amb.airspeed / 30)) * air
            if fade < 0.02 { continue }
            // more moisture → more fog (none in dry air)
            let wet: Float = Float(min(1.5, max(0, amb.humidity / 0.7)))
            let lo: Double = s.wallBottom
            let hi: Double = min(max(o.coldTop, lo), s.wallTop)
            let coldLen: Double = hi - lo
            guard coldLen > 0.3 else { continue }
            let r: Double = s.radius + 0.08
            // ~1 sheet per 12 m² of cold wall per second, capped per tank and per frame. Each lives the whole way down
            // and then pools (10-50 s), so ≤ 90/s keeps ~1300 alive in the shared 2048-particle ring (nothing else
            // emits much on the pad; exhaust smoke takes the ring over at ignition, when this fog fades anyway)
            let area: Float = Float(coldLen * 2 * Double.pi * r)
            let rate: Float = min(area / 12, 40) * fade * wet
            budget += rate
            if budget > 90 { break }
            let q = pose.orientation
            let base = pose.position
            let down: Vec3 = simd_act(q, DVec3(0, -1, 0)).float
            particles.emit(.vapor, rate: rate, dt: fdt) { rg in
                let ang: Double = Double(rg.unit()) * 2 * Double.pi
                let y: Double = lo + coldLen * Double(rg.unit())
                let radial = DVec3(sin(ang), 0, cos(ang))
                let pSeg = DVec3(s.axis.x, y, s.axis.y) + radial * r
                let pw: Vec3 = self.tsrWorld(base + simd_act(q, pSeg)).float
                let out: Vec3 = simd_act(q, radial).float
                let onWall: Double = (y - lo) / fall                     // seconds until it runs off the cold band
                let vel: Vec3 = out * (0.05 + 0.15 * rg.unit()) + down * Float(fall * (0.6 + 0.4 * Double(rg.unit())))
                let life: Float = Float(onWall) + 7 + 3 * rg.unit()
                let size1: Float = 2.2 + 1.8 * rg.unit()
                return Particle(pos: pw, vel: vel, age: 0, life: life, size0: 0.45, size1: size1,
                                kind: .vapor, rot: rg.unit() * 6.28, seed: rg.unit(),
                                kindCode: GameEngine.wallVapourCode(onWall))
            }
        }
    }
}
