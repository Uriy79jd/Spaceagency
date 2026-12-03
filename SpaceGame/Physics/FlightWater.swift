// FlightWater.swift — water as its own physical system for FlightSim bodies (Foundation + simd only). Every body
// (stacks, separated stages, fairing halves, payload, wrecks) takes this one path from integrate (FlightSim+Dynamics).
// Per hull SECTION (Parts/HullSections.swift: tanks, skirts, interstage, engine bay, fairing shells …), sliced ≤ 3 m along
// its axis, against the SAME Gerstner surface the renderer draws (PlanetSurface.waveHeight(world:time:) at
// PlanetSurface.waveTime, shore-faded exactly like Ocean.metal):
//  - buoyancy ρ g V from the displaced volume of what is still air-filled (sealed tanks; open bays until they flood;
//    composite shell volume), applied at the slice → righting / capsizing torques come out of the distribution;
//  - drag relative to the moving water (Earth rotation + the swell's own particle velocity + Stokes drift → bobbing and
//    drift), quadratic cross-flow / axial + linear;
//  - added mass (ρ π r² per metre across the axis, a little along it) returned for the implicit integration in
//    FlightSim+Dynamics, plus the slamming momentum term v · dm_a/dt on entry;
//  - slamming pressure per section on entry (Hydro.slamPressure: impact speed and contact angle) → SectionWater.slamNow,
//    turned into breach / break-up by FlightSim (partFailed);
//  - flooding over time (Hydro.flood): open bays in seconds, breached tanks through their hole, broken sections fast.
// Water exists only over ocean (PlanetSurface.isOcean); under it the seafloor is solid ground (FlightGround).

import Foundation
import simd

/// A body hitting the water: position in the pad frame (Earth-fixed, origin on the pad deck), kinetic energy (J).
struct FlightSplash { var position: DVec3; var energy: Double; var time: Double }

enum FlightWater {
    static let rho = 1025.0                    // sea water, kg/m³
    static let cdNormal = 1.0                  // cross-flow drag of a cylinder
    static let cdAxial = 0.8                   // end-on (blunt bulkhead / engine section)
    static let linear = 200.0                  // linear drag, N per (m/s) per m² of projected area
    static let addedDamping = 0.25             // 1/s × displaced water mass (wave-radiation damping of bobbing)
    static let sliceLength = 3.0               // m
    static let axialAddedShare = 0.1           // added mass along the axis, share of the cross-flow value

    struct Result {
        var force = DVec3.zero                 // ECI
        var torque = DVec3.zero                // body frame, about the CoM
        var wetFraction = 0.0                  // share of the hull volume under water (geometric)
        var entryPoint: DVec3? = nil           // ECI point of the deepest wet slice
        var buoyancy = 0.0                     // N
        var addedMass = DVec3.zero             // kg, body axes (implicit in the integration)
        var addedInertia = DVec3.zero          // kg m², body axes about the CoM
    }

    /// Water surface radius over Earth-fixed point q: sea level + swell, or nil over land.
    static func surfaceRadius(_ q: DVec3, padOrigin: DVec3, time: Double) -> Double? {
        let r = simd_length(q)
        let n = q / r
        let hg = PlanetSurface.height(n)
        if hg >= Double(PlanetSurface.oceanEps) { return nil }
        let world = q - DVec3(0, OrbitFrames.earthRadius, 0) + padOrigin
        let eta = PlanetSurface.waveHeight(world: world, time: PlanetSurface.waveTime(time))
        return OrbitFrames.earthRadius + eta * smoothstepd(0.1, 4.0, -hg)
    }

    /// Share (0…1) of a nozzle exit of radius r at ECI point p that is under water (0 over land / in the air).
    static func submersion(_ p: DVec3, radius r: Double, time t: Double, waveTime tw: Double, padOrigin: DVec3) -> Double {
        let q = FlightGround.earthFixed(p, time: t)
        if simd_length(q) - OrbitFrames.earthRadius > 30 { return 0 }
        guard let rs = surfaceRadius(q, padOrigin: padOrigin, time: tw) else { return 0 }
        let depth: Double = rs - simd_length(q)
        return clampd((depth + r) / (2 * max(r, 0.05)), 0, 1)
    }

    /// Velocity of the water at ECI point pW, `depth` below the surface: co-rotating Earth + swell + Stokes drift.
    static func waterVelocity(_ pW: DVec3, depth: Double, time t: Double, waveTime tw: Double, padOrigin: DVec3) -> DVec3 {
        let q = FlightGround.earthFixed(pW, time: t)
        let world = q - DVec3(0, OrbitFrames.earthRadius, 0) + padOrigin
        let tt: Double = PlanetSurface.waveTime(tw)
        let orbital: DVec3 = PlanetSurface.waveVelocity(world: world, depth: depth, time: tt)
        let drift: DVec3 = PlanetSurface.stokesDrift(depth: depth)
        let local: DVec3 = orbital + drift
        return simd_cross(FlightGround.earthW, pW) + FlightGround.eciVector(local, time: t)
    }

    static func forces(_ b: FlightBody, layout L: BodyLayout, time t: Double, waveTime tw: Double, padOrigin: DVec3) -> Result {
        var res = Result()
        // highest swell crest is ~2 m: nothing to do while the whole body is well above sea level
        if b.altitude - b.length > 50 {
            for it in L.items where it.env.water[it.section].wet > 0 || it.env.water[it.section].slamNow > 0 {
                it.env.water[it.section].wet = 0
                it.env.water[it.section].slamNow = 0
            }
            return res
        }
        let m = b.mass, com = b.com
        let wW = simd_act(b.orientation, b.omega)
        let comW = b.comWorld
        let qInv = b.orientation.inverse
        var vTotal = 0.0, vWet = 0.0, deepestAll = -Double.infinity
        var nSlices = 0
        for it in L.items { nSlices += max(1, Int((it.env.sections[it.section].length / sliceLength).rounded(.up))) }
        let mShare = m / Double(max(nSlices, 1))
        let dt = FlightSim.dt
        for it in L.items {
            let env = it.env, k = it.section
            let sec = env.sections[k]
            let seg = b.segments[it.segment]
            let n = max(1, Int((sec.length / sliceLength).rounded(.up)))
            let ds: Double = sec.length / Double(n)
            let air: Double = env.water[k].air(sealed: sec.sealed)
            let solidPer: Double = sec.solidVolume / Double(n)
            let aB: DVec3 = seg.vecToBody(DVec3(0, 1, 0))
            let a: DVec3 = simd_act(b.orientation, aB)
            var wetLen = 0.0, deepest = -Double.infinity
            var slam = 0.0
            var wetPoint = DVec3.zero, wetPointB = DVec3.zero, wetW = 0.0
            var vDownSum = 0.0
            let prevWet: Double = env.water[k].wet
            for i in 0..<n {
                let y: Double = sec.y0 + (Double(i) + 0.5) * ds
                let u: Double = (y - sec.y0) / sec.length
                let r: Double = max(sec.r0 + (sec.r1 - sec.r0) * u, 0.01)
                let area: Double = Double.pi * r * r
                let vEnc: Double = area * ds
                let vBuoy: Double = vEnc * air + solidPer
                vTotal += vEnc + solidPer
                let pb: DVec3 = seg.toBody(DVec3(0, y, 0))
                let pW = b.toWorld(pb)
                let q = FlightGround.earthFixed(pW, time: t)
                guard let rs = surfaceRadius(q, padOrigin: padOrigin, time: tw) else { continue }
                let rq = simd_length(q)
                let depth = rs - rq
                let up = simd_normalize(pW)                      // local vertical (ECI)
                let c = min(abs(simd_dot(a, up)), 1)
                let sc: Double = (max(0, 1 - c * c)).squareRoot()
                let e = max(r * sc + 0.5 * ds * c, 1e-3)
                let f = clampd((depth + e) / (2 * e), 0, 1)
                if f <= 0 { continue }
                wetLen += f * ds
                deepest = max(deepest, depth)
                let vSub: Double = f * vBuoy
                vWet += f * (vEnc + solidPer)
                if depth > deepestAll { deepestAll = depth; res.entryPoint = pW }
                // buoyancy (same g as the gravity term)
                let g = OrbitFrames.mu / simd_length_squared(pW)
                var fw = up * (rho * g * vSub)
                res.buoyancy += rho * g * vSub
                // drag relative to the moving water
                let vWater: DVec3 = waterVelocity(pW, depth: max(depth, 0), time: t, waveTime: tw, padOrigin: padOrigin)
                let vRel = b.velocity + simd_cross(wW, pW - comW) - vWater
                let va = a * simd_dot(vRel, a)
                let vn = vRel - va
                let an = 2 * r * ds * f
                let aa = area / Double(n) * f                   // this slice's share of the end area
                let vnLen: Double = simd_length(vn)
                let vaLen: Double = simd_length(va)
                let qn: Double = 0.5 * rho * cdNormal * an * vnLen
                let kn: Double = -(qn + linear * an)
                let qa: Double = 0.5 * rho * cdAxial * aa * vaLen
                let ka: Double = -(qa + linear * aa)
                let kd: Double = -(addedDamping * rho * f * vEnc)
                var fd: SIMD3<Double> = vn * kn
                fd += va * ka
                fd += vRel * kd
                // explicit-step limit: never more than the impulse that stops this slice's share of the body
                let lim = mShare * simd_length(vRel) / dt
                let fdl = simd_length(fd)
                if fdl > lim && fdl > 0 { fd *= lim / fdl }
                fw += fd
                res.force += fw
                let d: DVec3 = pb - com
                res.torque += simd_cross(d, simd_act(qInv, fw))
                // added mass: across the axis ρ π r² per metre (wetted share), a little along it
                let maN: Double = rho * f * vEnc
                let maA: Double = axialAddedShare * maN
                let ab2: DVec3 = aB * aB
                res.addedMass += (DVec3(1, 1, 1) - ab2) * maN + ab2 * maA
                let lever: DVec3 = DVec3(d.y * d.y + d.z * d.z, 0.05 * r * r, d.x * d.x + d.y * d.y)
                res.addedInertia += lever * maN
                // slamming: waterline slices of a section that is going in
                let vDown: Double = -simd_dot(vRel, up)
                if f < 1 && vDown > Hydro.slamMinSpeed {
                    let downEnd: Bool = simd_dot(a, up) > 0 ? (i == 0) : (i == n - 1)
                    let faceNose: Double = simd_dot(a, up) > 0 ? sec.noseBottom : sec.noseTop
                    var p: Double
                    if c > 0.7 && downEnd && faceNose > 0 {
                        p = Hydro.slamPressure(speed: vDown, faceAngle: acos(min(c, 1)))
                    } else {
                        let vSide: Double = vDown * sc
                        p = Hydro.slamPressure(speed: max(vSide, vDown * 0.3), faceAngle: nil)
                    }
                    if p > slam { slam = p }
                    vDownSum = max(vDownSum, vDown)
                    wetPoint += pW * f; wetPointB += pb * f; wetW += f
                }
            }
            let wetNow: Double = wetLen / sec.length
            // slamming momentum term v · dm_a/dt on the newly wetted share (the water set moving)
            if wetNow > prevWet + 1e-6 && vDownSum > Hydro.slamMinSpeed && wetW > 0 {
                let dMa: Double = rho * sec.volume * (wetNow - prevWet)
                let up = simd_normalize(wetPoint / wetW)
                let mag: Double = min(vDownSum * dMa / dt, mShare * Double(n) * vDownSum / dt)
                let fs: DVec3 = up * mag
                res.force += fs
                res.torque += simd_cross(wetPointB / wetW - com, simd_act(qInv, fs))
            }
            var w = env.water[k]
            w.slamNow = wetNow > prevWet ? slam : 0
            w.peakSlam = max(w.peakSlam, w.slamNow)
            Hydro.flood(&w, sealed: sec.sealed, submerged: wetNow, depth: max(deepest, 0), volume: sec.volume, dt: dt)
            w.wet = wetNow
            env.water[k] = w
        }
        res.wetFraction = vTotal > 0 ? min(vWet / vTotal, 1) : 0
        if vWet <= 0 { res.entryPoint = nil }
        return res
    }
}
