import Foundation
import simd

// Water as its own (basic) physical system for FlightSim bodies (Foundation + simd only).
// Per-segment slices along the hull axis each carry a share of the segment's displaced volume; the submerged
// fraction of a slice comes from its depth below the SAME Gerstner surface the renderer draws
// (PlanetSurface.waveHeight(world:time:) at PlanetSurface.waveTime, shore-faded exactly like Ocean.metal).
// Forces per slice: buoyancy ρ g V, linear + quadratic drag (normal and axial), and an added-mass style damping;
// all applied at the slice point, so righting and rotational damping come out of the distribution.
// Water exists only over ocean (PlanetSurface.isOcean); under it the seafloor is solid ground (FlightGround), so a
// sinking body goes down at its terminal speed and comes to rest on the seafloor.
// Built to grow: water velocity is the rotating Earth only for now (no orbital wave velocity, currents or wake).

/// A body hitting the water: position in the pad frame (Earth-fixed, origin on the pad deck), kinetic energy (J).
struct FlightSplash { var position: DVec3; var energy: Double; var time: Double }

enum FlightWater {
    static let rho = 1025.0                    // sea water, kg/m³
    static let cdNormal = 1.0                  // cross-flow drag of a cylinder
    static let cdAxial = 0.8                   // end-on (blunt bulkhead / engine section)
    static let linear = 200.0                  // linear drag, N per (m/s) per m² of projected area
    static let addedDamping = 0.5              // 1/s × displaced water mass (added-mass style damping)
    static let sliceLength = 3.0               // m

    /// Volume a segment displaces when fully under water (m³). Stages: hull cylinder minus the flooding engine
    /// section / interstage (sealed tanks, so a nearly empty stage floats and a full one sinks). Fairing halves:
    /// honeycomb composite, effective density ~450 kg/m³ (they float). Payload: the drawn banana (sinks).
    static func volume(_ s: FlightSegment) -> Double {
        let r = FlightGround.radius(s), L = s.spec.length
        switch s.spec.name {
        case "payload": return Double.pi * r * r * L
        case "booster", "upper": return Double.pi * r * r * L * 0.8
        default: return s.spec.mass / 450
        }
    }

    struct Result {
        var force = DVec3.zero                 // ECI
        var torque = DVec3.zero                // body frame, about the CoM
        var wetFraction = 0.0                  // displaced / total volume
        var entryPoint: DVec3? = nil           // ECI point of the deepest wet slice
        var buoyancy = 0.0                     // N
    }

    /// Water surface radius over direction n (Earth-fixed): sea level + swell, or nil over land.
    static func surfaceRadius(_ q: DVec3, padOrigin: DVec3, time: Double) -> Double? {
        let r = simd_length(q)
        let n = q / r
        let hg = PlanetSurface.height(n)
        if hg >= Double(PlanetSurface.oceanEps) { return nil }
        let world = q - DVec3(0, OrbitFrames.earthRadius, 0) + padOrigin
        let eta = PlanetSurface.waveHeight(world: world, time: PlanetSurface.waveTime(time))
        return OrbitFrames.earthRadius + eta * smoothstepd(0.1, 4.0, -hg)
    }

    static func forces(_ b: FlightBody, time t: Double, waveTime tw: Double, padOrigin: DVec3) -> Result {
        var res = Result()
        // highest swell crest is ~2 m: nothing to do while the whole body is well above sea level
        if b.altitude - b.length > 50 { return res }
        let m = b.mass, com = b.com
        let wW = simd_act(b.orientation, b.omega)
        let comW = b.comWorld
        var vTotal = 0.0, vWet = 0.0, deepest = -Double.infinity
        var slices: [(DVec3, DVec3, Double, Double, Double, Double)] = []   // (body point, body axis, r, ds, V, end area share)
        for s in b.segments {
            let n = max(1, Int((s.spec.length / sliceLength).rounded(.up)))
            let ds = s.spec.length / Double(n)
            let v = volume(s) / Double(n)
            vTotal += volume(s)
            for i in 0..<n {
                let rr = FlightGround.radius(s)
                slices.append((s.toBody(DVec3(0, (Double(i) + 0.5) * ds, 0)), s.vecToBody(DVec3(0, 1, 0)), rr, ds, v,
                               Double.pi * rr * rr / Double(n)))
            }
        }
        let mShare = m / Double(slices.count)
        for (pb, ab, r, ds, vol, endA) in slices {
            let pW = b.toWorld(pb)
            let q = FlightGround.earthFixed(pW, time: t)
            guard let rs = surfaceRadius(q, padOrigin: padOrigin, time: tw) else { continue }
            let rq = simd_length(q)
            let depth = rs - rq
            let up = simd_normalize(pW)                      // local vertical (ECI)
            let a = simd_act(b.orientation, ab)
            let c = abs(simd_dot(a, up))
            let e = max(r * (1 - c * c).squareRoot() + 0.5 * ds * c, 1e-3)
            let f = clampd((depth + e) / (2 * e), 0, 1)
            if f <= 0 { continue }
            let vSub = f * vol
            vWet += vSub
            if depth > deepest { deepest = depth; res.entryPoint = pW }
            // buoyancy (same g as the gravity term)
            let g = OrbitFrames.mu / simd_length_squared(pW)
            var fw = up * (rho * g * vSub)
            res.buoyancy += rho * g * vSub
            // drag relative to the (co-rotating) water
            let vRel = b.velocity + simd_cross(wW, pW - comW) - simd_cross(FlightGround.earthW, pW)
            let va = a * simd_dot(vRel, a)
            let vn = vRel - va
            let an = 2 * r * ds * f, aa = endA * f          // cross-flow area; this slice's share of the end area
            let vnLen: Double = simd_length(vn)
            let vaLen: Double = simd_length(va)
            let qn: Double = 0.5 * rho * cdNormal * an * vnLen
            let kn: Double = -(qn + linear * an)
            let qa: Double = 0.5 * rho * cdAxial * aa * vaLen
            let ka: Double = -(qa + linear * aa)
            let kd: Double = -(addedDamping * rho * vSub)
            var fd: SIMD3<Double> = vn * kn
            fd += va * ka
            fd += vRel * kd
            // explicit-step limit: never more than the impulse that stops this slice's share of the body
            let lim = mShare * simd_length(vRel) / FlightSim.dt
            let fdl = simd_length(fd)
            if fdl > lim && fdl > 0 { fd *= lim / fdl }
            fw += fd
            res.force += fw
            res.torque += simd_cross(pb - com, simd_act(b.orientation.inverse, fw))
        }
        res.wetFraction = vTotal > 0 ? vWet / vTotal : 0
        return res
    }
}
