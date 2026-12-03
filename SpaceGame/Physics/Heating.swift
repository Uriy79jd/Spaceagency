// Heating.swift — atmospheric entry heating physics (Foundation + simd only, no FlightSim dependency):
//  - convective stagnation flux, Sutton–Graves  q = k √(ρ / Rn) V³ (k = 1.7415e-4 SI, Earth air), hot-wall corrected
//    by (h0 − hw) / h0 (stagnation enthalpy h0 = cp T∞ + V²/2);
//  - radiative shock-layer flux, Tauber–Sutton (1991) q = C Rn^a ρ^1.22 f(V), only above ~9 km/s;
//  - the per-section heating distribution over a hull (leading face, windward side line, cones, wake shielding, steps):
//    HeatingModel.distribute;
//  - the per-section skin energy balance (absorbed flux, grey-body re-radiation εσT⁴, backside sink to cryogenic
//    propellant, light conduction to neighbours, low-speed / water convective cooling) and ablation (surface clamped at
//    the pyrolysis temperature, excess heat → recession + mass loss): HeatingModel.stepSkin.
// Used by FlightSim+Heating.swift (per body, every 50 Hz step). Mirrored line by line in tools/tsr_harness/tsr_heating.py.

import Foundation
import simd

enum HeatingModel {
    static let sigma = 5.670374e-8
    static let suttonGravesK = 1.7415e-4          // W/m² · (m^½ · s³ / kg^½ / m³)… SI, Earth air
    static let cpAir = 1_004.5                    // J/(kg K)
    static let radiativeSinkK = 250.0             // Earth IR / space background seen by the skin
    /// Windward side line of a cylinder in cross flow heats like √½ of a sphere of the same radius (swept-cylinder
    /// stagnation line, Λ = 90° − α, q ∝ cos^1.2 Λ).
    static let cylinderFactor = 0.707
    /// Attached boundary-layer heating on a side in axial flow, as a share of the stagnation flux at the local radius.
    static let attachedFactor = 0.04
    /// Separated wake / base heating (a trailing face), share of the stagnation flux.
    static let wakeFactor = 0.03
    /// Backside heat transfer to wetting cryogenic propellant (boiling / natural convection), W/(m² K).
    static let backsideH = 300.0
    /// Skin cooling once the body is in the water (W/(m² K)).
    static let waterH = 800.0
    /// Seconds above the failure temperature before a section gives way.
    static let failHold = 0.3

    /// Sutton–Graves cold-wall stagnation flux (W/m²).
    @inline(__always) static func convective(rho: Double, v: Double, rn: Double) -> Double {
        guard rho > 0, v > 0 else { return 0 }
        let root: Double = (rho / max(rn, 0.01)).squareRoot()
        let v3: Double = v * v * v
        return suttonGravesK * root * v3
    }

    /// Hot-wall factor (h0 − hw) / h0, clamped ≥ 0: the gas can't heat a wall hotter than its recovery temperature.
    @inline(__always) static func hotWall(v: Double, ambientK: Double, wallK: Double) -> Double {
        let h0: Double = cpAir * ambientK + 0.5 * v * v
        let hw: Double = cpAir * wallK
        return max(0, (h0 - hw) / max(h0, 1))
    }

    /// Tauber–Sutton f(V) for Earth air (V in m/s → W/cm² factor). 0 below 9 km/s.
    static let radiativeTable: [(Double, Double)] = [
        (9_000, 1.5), (9_250, 4.3), (9_500, 9.7), (9_750, 19.5), (10_000, 35), (10_250, 55), (10_500, 81),
        (10_750, 115), (11_000, 151), (11_500, 238), (12_000, 359), (12_500, 495), (13_000, 660), (13_500, 850),
        (14_000, 1_065), (14_500, 1_313), (15_000, 1_550), (15_500, 1_780), (16_000, 2_040)]

    /// Tauber–Sutton radiative stagnation flux (W/m²). a = 1.072e6 V^-1.88 ρ^-0.325, capped 1 (Rn ≤ 1 m),
    /// 0.6 (1–2 m), 0.5 (2–3 m) as in the correlation's validity notes; Rn is held inside 0.3–3 m (larger blunt
    /// bodies would be extrapolated far past the fitted data, which overpredicts).
    static func radiative(rho: Double, v: Double, rn: Double) -> Double {
        guard rho > 0, v > 9_000 else { return 0 }
        let tab = radiativeTable
        var f: Double = tab[tab.count - 1].1
        if v < tab[tab.count - 1].0 {
            var i = 0
            while i < tab.count - 2 && v > tab[i + 1].0 { i += 1 }
            let a = tab[i], b = tab[i + 1]
            let u: Double = (v - a.0) / (b.0 - a.0)
            f = a.1 + (b.1 - a.1) * u
        }
        let vPow: Double = pow(v, -1.88)
        let rPow: Double = pow(rho, -0.325)
        var a: Double = 1.072e6 * vPow * rPow
        let cap: Double = rn <= 1 ? 1.0 : (rn <= 2 ? 0.6 : 0.5)
        a = min(a, cap)
        let rnA: Double = pow(min(max(rn, 0.3), 3.0), a)              // the correlation's validity range (0.3–3 m)
        let rhoB: Double = pow(rho, 1.22)
        let wcm2: Double = 4.736e4 * rnA * rhoB * f
        return wcm2 * 1e4
    }

    // MARK: distribution over a hull

    /// One section as the heating distribution sees it: its place along the BODY axis, radii, its two end-face nose
    /// radii, and its cone half-angle. Filled by FlightSim+Heating (body layout) and the harness checks.
    struct Station {
        var y0: Double, y1: Double                 // body frame, along the body +Y axis
        var r0: Double, r1: Double
        var noseBottom: Double, noseTop: Double
        var cone: Double                           // rad, > 0 narrows toward +Y
    }

    /// Flow state for one body this step.
    struct Flow {
        var rho: Double
        var v: Double                              // air-relative speed (m/s)
        var ambientK: Double
        var dirBody: DVec3                         // unit direction of motion through the air, body frame
    }

    /// Per-section result: convective (cold-wall) + radiative flux on the section's hottest (windward) skin, and whether
    /// it is the leading face this step.
    struct Load { var conv = 0.0; var rad = 0.0; var leading = false; var trailing = false }

    /// Heating of each station listed in `order` (stations sorted base → top; enclosed ones left out). `out` must hold
    /// stations.count. Leading face (every station flush with the leading extreme, e.g. both fairing halves):
    /// q_s(Rn_face)·(0.35 + 0.65 cos α) (+ radiative); windward side line: q_s(r)·(0.707 sin^1.2 δ + 0.04), δ = α ± cone
    /// half-angle; a station behind a wider one is geometrically shadowed until the flow line past the upstream rim
    /// reaches it (s·tan α > r_up − r), every side behind the leading face sits in its entropy layer (1 − 0.5 e^{−s/3Rn});
    /// a forward-facing step (wider than everything upstream) takes ~half stagnation heating on its shoulder, scaled
    /// down for a step small against the radius (it sits inside the upstream shock layer); the
    /// trailing face gets separated-wake heating (3 %).
    static func distribute(_ st: [Station], order: [Int], flow: Flow, out: inout [Load]) {
        for i in out.indices { out[i] = Load() }
        guard flow.v > 1, flow.rho > 0, !order.isEmpty else { return }
        let c: Double = flow.dirBody.y
        let baseLeads = c < 0
        let cosA: Double = min(abs(c), 1)
        let sinA: Double = (max(0, 1 - cosA * cosA)).squareRoot()
        let alpha: Double = acos(cosA)
        let tanA: Double = sinA / max(cosA, 1e-3)
        let lean: Double = 0.35 + 0.65 * cosA
        // leading / trailing extremes and the leading face's nose radius
        var leadEdge: Double = baseLeads ? Double.infinity : -Double.infinity
        var trailEdge: Double = baseLeads ? -Double.infinity : Double.infinity
        for i in order {
            let s = st[i]
            if baseLeads { leadEdge = min(leadEdge, s.y0); trailEdge = max(trailEdge, s.y1) } else { leadEdge = max(leadEdge, s.y1); trailEdge = min(trailEdge, s.y0) }
        }
        var leadRn = 0.0
        for i in order {
            let s = st[i]
            let edge: Double = baseLeads ? s.y0 : s.y1
            if abs(edge - leadEdge) > 0.02 { continue }
            var rn: Double = baseLeads ? s.noseBottom : s.noseTop
            if rn <= 0 { rn = 2.0 * max(baseLeads ? s.r0 : s.r1, 0.1) }
            leadRn = max(leadRn, rn)
        }
        if leadRn <= 0 { leadRn = 1 }
        for i in order {
            let s = st[i]
            let nearEdge: Double = baseLeads ? s.y0 : s.y1
            let near: Double = baseLeads ? s.r0 : s.r1           // radius at the end facing the flow
            let rm: Double = 0.5 * (s.r0 + s.r1)
            let sNear: Double = abs(nearEdge - leadEdge)
            let isLead = sNear <= 0.02
            var load = Load()
            if isLead {
                var rn: Double = baseLeads ? s.noseBottom : s.noseTop
                if rn <= 0 { rn = 2.0 * max(near, 0.1) }
                load.conv = convective(rho: flow.rho, v: flow.v, rn: rn) * lean
                load.rad = radiative(rho: flow.rho, v: flow.v, rn: rn) * lean
                load.leading = true
            }
            // widest section entirely upstream of this one
            var rUp = 0.0
            for j in order where j != i {
                let o = st[j]
                let upstream: Bool = baseLeads ? (o.y1 <= s.y0 + 0.02) : (o.y0 >= s.y1 - 0.02)
                if upstream { rUp = max(rUp, max(o.r0, o.r1)) }
            }
            // windward side line (cone surfaces: the local incidence adds / subtracts the half-angle)
            let sMid: Double = sNear + 0.5 * (s.y1 - s.y0)
            let coneSigned: Double = baseLeads ? -s.cone : s.cone
            let delta: Double = min(max(alpha + coneSigned, 0), Double.pi / 2)
            let qr: Double = convective(rho: flow.rho, v: flow.v, rn: max(rm, 0.05))
            let crossTerm: Double = cylinderFactor * pow(sin(delta), 1.2)
            var side: Double = qr * (crossTerm + attachedFactor)
            if !isLead {
                if rUp > rm {
                    let reach: Double = sMid * tanA - (rUp - rm)
                    let expo: Double = smoothstepd(0, 1, reach / max(rm, 0.5))
                    let floor: Double = qr * attachedFactor * 0.5
                    side = floor + (side - floor) * expo
                }
                let ent: Double = 1 - 0.5 * exp(-sNear / (3 * leadRn))
                side *= ent
                if near > rUp + 0.05 {
                    // a small step stays inside the upstream shock layer: scale by its height relative to the radius
                    let stepH: Double = near - rUp
                    let rel: Double = min(1, stepH / (0.25 * near))
                    let shoulder: Double = convective(rho: flow.rho, v: flow.v, rn: max(2 * stepH, 0.3)) * 0.5 * lean * rel
                    side = max(side, shoulder)
                }
            }
            load.conv = max(load.conv, side)
            // trailing face: separated wake
            let farEdge: Double = baseLeads ? s.y1 : s.y0
            if abs(farEdge - trailEdge) <= 0.02 && !isLead {
                var rnT: Double = baseLeads ? s.noseTop : s.noseBottom
                if rnT <= 0 { rnT = 2.0 * max(baseLeads ? s.r1 : s.r0, 0.1) }
                let wake: Double = convective(rho: flow.rho, v: flow.v, rn: rnT) * wakeFactor
                load.conv = max(load.conv, wake)
                load.trailing = true
            }
            out[i] = load
        }
    }

    // MARK: skin energy balance

    /// Thermal state of one section's windward skin node.
    struct Skin {
        var temp: Double = 290                    // K
        var ablator: Double = 0                   // m of ablator left
        var peakTemp: Double = 290
        var peakFlux: Double = 0                  // W/m², absorbed (hot-wall conv + rad)
        var flux: Double = 0                      // W/m², now
        var overTime: Double = 0                  // s above the failure temperature
        var failed = false
    }

    /// Inputs of one skin step besides the aero loads.
    struct Environment {
        var ambientK: Double
        var v: Double                              // air-relative speed (m/s)
        var rho: Double
        var backsideFrac: Double = 0               // share of the section wetted by propellant inside
        var backsideK: Double = 100                // propellant temperature
        var water: Double = 0                      // share of the section under water
        var waterK: Double = 295
        var conduction: Double = 0                 // W/m² into this node from neighbours (computed by the caller)
    }

    /// Advance one skin node by dt. Returns the ablated mass per m² this step (kg/m², 0 for non-ablators).
    static func stepSkin(_ s: inout Skin, mat: HullMaterial, arealMass: Double, load: Load, env: Environment, dt: Double) -> Double {
        let C: Double = max(arealMass * mat.cp, 50)
        let hw: Double = hotWall(v: env.v, ambientK: env.ambientK, wallK: s.temp)
        let qIn: Double = load.conv * hw + load.rad
        s.flux = qIn
        s.peakFlux = max(s.peakFlux, qIn)
        let t2: Double = s.temp * s.temp
        let t4: Double = t2 * t2
        let sink2: Double = radiativeSinkK * radiativeSinkK
        let qRad: Double = mat.emissivity * sigma * (t4 - sink2 * sink2)
        let qBack: Double = env.backsideFrac * backsideH * (s.temp - env.backsideK)
        // low-speed forced convection (dense air, no stagnation heating left) cools a hot skin; water quenches it
        let mass: Double = max(env.rho * env.v, 0)
        let hAir: Double = 12 * pow(mass, 0.8) * (1 - smoothstepd(1_500, 2_500, env.v))
        let qAir: Double = hAir * (s.temp - env.ambientK)
        let qWater: Double = env.water * waterH * (s.temp - env.waterK)
        let net: Double = qIn - qRad - qBack - qAir - qWater + env.conduction
        var tNew: Double = s.temp + net / C * dt
        var ablated = 0.0
        if mat.ablateK > 0 && s.ablator > 0 && tNew > mat.ablateK {
            // pyrolysis / recession: the surface holds at ablateK, the excess heat goes into ablation
            let excess: Double = (tNew - mat.ablateK) * C
            ablated = excess / max(mat.qStar, 1)
            s.ablator = max(0, s.ablator - ablated / max(mat.density, 1))
            tNew = mat.ablateK
        }
        s.temp = min(max(tNew, 4), 4_000)
        s.peakTemp = max(s.peakTemp, s.temp)
        return ablated
    }

    /// Failure temperature in force: an ablator burnt through exposes its carrier structure (cork → carbon composite,
    /// capsule ablators → an aluminium-class carrier).
    static func failLimit(_ mat: HullMaterial, ablatorLeft: Double, hadAblator: Bool) -> Double {
        if mat.ablateK > 0 && hadAblator && ablatorLeft <= 0 {
            return mat.ablateK < 1_000 ? HullMaterial.carbon.failK : HullMaterial.aluminium.failK
        }
        return mat.failK
    }
}
