// FlightSim+FrostExport.swift — read-only export of every tank's liquid for the frost model and the renderer
// (TankFrost.swift, GameEngine+Frost.swift): wetted wall range, liquid bottom / level on the axis, the free-surface
// plane (tilted by the slosh mode and the lateral acceleration), fill, and the air around the owning body.
// Nothing here changes the simulation (the TSR harness output is byte-identical with or without it).
//
// Free-surface tilt from the slosh state: the first lateral mode's surface is η = A·J1(ξr/R)/J1(ξ)·cosθ, and the
// mechanical analogue's slosh mass m1 = f·mL displaced by q moves the liquid CoM by the same amount, which gives the
// wall wave height A = f·h·q·ξ·J1(ξ)/(R·J2(ξ)) (ξ = 1.841, J1 = 0.5819, J2 = 0.3159). Its slope A/R reproduces only
// 0.837 of a steady lateral acceleration's exact tilt a_lat/a_axial (the rest sits in higher modes), so the slope
// is divided by that share: in steady acceleration the drawn surface is exactly perpendicular to the apparent gravity,
// in transients it sloshes with the mode. Bounded at 1.2 (in free fall the "surface" is no plane at all).
// Depends on: FlightSim, FlightTank / Slosh (Physics/Propulsion), TankFrost (FrostAmbient / TankLiquidState).
// Foundation + simd only.

import Foundation
import simd

extension FlightSim {
    static let sloshSurfaceGain: Double = 1.841 * 0.5819 / 0.3159 / 0.837

    /// Every tank of every body (segment frame).
    func tankLiquidStates() -> [TankLiquidState] {
        var out: [TankLiquidState] = []
        for b in bodies {
            let vAir: Double = simd_length(b.vRelBody)
            let wind: Double = simd_length(windPad)
            var amb = FrostAmbient()
            amb.pressure = b.ambient.pressure
            amb.temperature = b.ambient.temperature
            amb.density = b.ambient.density
            amb.airspeed = max(vAir, wind)
            amb.mach = b.mach
            amb.dynamicPressure = b.dynamicPressure
            amb.altitude = b.altitude
            for s in b.segments {
                for t in s.tanks { out.append(Self.liquidState(t, segment: s.name, ambient: amb)) }
            }
        }
        return out
    }

    static func liquidState(_ t: FlightTank, segment: String, ambient: FrostAmbient) -> TankLiquidState {
        let sp = t.spec
        let r: Double = sp.radius
        let h: Double = t.mass > 1 ? t.liquidHeight : 0
        let bottom: Double = sp.baseY + t.slosh.u
        let level: Double = bottom + h
        var slope = SIMD2<Double>(0, 0)
        if t.mass > 1 && r > 1e-3 {
            let k: Double = t.slosh.massFraction * h / (r * r) * sloshSurfaceGain
            slope = t.slosh.q * k
            let m: Double = simd_length(slope)
            if m > 1.2 { slope *= 1.2 / m }
        }
        let n: DVec3 = simd_normalize(DVec3(-slope.x, 1, -slope.y))
        let cap: Double = max(sp.capacity, 1)
        return TankLiquidState(tankID: sp.id, segment: segment, role: sp.role, substance: sp.substance,
                               wallBottom: sp.baseY, wallTop: sp.baseY + sp.height, axis: sp.axis, radius: r,
                               liquidBottom: bottom, level: level, slope: slope,
                               surfacePoint: DVec3(sp.axis.x, level, sp.axis.y), surfaceNormal: n,
                               fill: t.mass / cap, mass: t.mass, insulated: false, ambient: ambient)
    }
}
