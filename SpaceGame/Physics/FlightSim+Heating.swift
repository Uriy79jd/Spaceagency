// FlightSim+Heating.swift — per-part entry heating of every FlightBody, each fixed step (called from integrate):
// the body's hull sections along its axis (BodyLayout) get their aero heat loads from HeatingModel.distribute
// (Sutton–Graves stagnation at each part's own nose radius, Tauber–Sutton radiative, windward side lines, wake /
// shock-layer shielding of parts behind others), then each section's skin node steps its energy balance (re-radiation,
// cryogenic backside, light conduction, convective / water cooling, ablation). Overheat past the material limit →
// partFailed (FlightSim+Failure.swift). A wrecked segment that keeps heating melts away (burn-up mass loss) and is
// gone (burnedUp) once 90 % of its dry mass is lost.
// Also: the body's plasma glow strength (visual, unchanged model), readouts for telemetry / HUD (thermalReadout),
// per-part arrays for the renderer (thermalProfile, partThermals, engineSkinTemp).
// Depends on: HeatingModel (Heating.swift), SegmentEnv / BodyLayout (FlightEnvironment.swift), HullSection (Parts).
// Foundation + simd only.

import Foundation
import simd

/// Per-part thermal reading (UI part list / renderer per-part glow).
struct PartThermal: Equatable {
    var segment: String
    var section: String
    var partID: Int                 // builder part id, -1 TSR
    var temperature: Double         // K, windward skin
    var flux: Double                // W/m², absorbed now
    var peakFlux: Double
    var limit: Double               // K, failure temperature in force
    var warn: Double                // K
    var ablatorLeft: Double         // m (0 = none / gone)
    var failed: Bool
}

/// The renderer's view of a body's skin temperature along its axis (8 stations, body-frame y0 → y1).
struct ThermalProfile {
    var temps = SIMD8<Double>(repeating: 0)
    var y0 = 0.0
    var y1 = 0.0
    var maxTemp = 0.0
    var maxFlux = 0.0               // W/m², absorbed, hottest section
}

/// Hottest-section readout of one body (telemetry / HUD warning).
struct ThermalReadout {
    var temp = 290.0
    var limit = 1_450.0
    var warnK = 1_100.0
    var section = ""
    var flux = 0.0                  // W/m² now (absorbed, hottest section)
    var peakFlux = 0.0              // W/m² peak this flight, any section of the body
    var warning = 0                 // 0 ok, 1 past the warning temperature, 2 ≥ 90 % of the failure temperature
}

extension FlightSim {

    /// Burn-up: a wreck's metal melts / spalls away at its failure temperature; J/kg to take it from there to molten
    /// and strip it (steel: ~0.13 MJ/kg sensible + 0.27 MJ/kg latent, shear stripping; oxidation heat ignored).
    static let burnUpEnthalpy = 0.5e6
    /// "Burnt up" once half the dry mass is gone: what is left is a cloud of small fragments (not drawn). The wreck
    /// flies on as ONE body with the stage's ballistic coefficient, which keeps it lower and slower than real
    /// fragments would be, so the modelled loss (≈ 55–85 % for uncontrolled entries) sits a little under the real
    /// 60–80 % for large stages.
    static let burnUpShare = 0.5
    /// Effective nose radius of a wreck's torn panels / edges (m).
    static let fragmentRadius = 0.5

    // MARK: state lookup

    /// The heating / water state of a segment (created on first use from its hull).
    func segmentEnv(_ s: FlightSegment) -> SegmentEnv {
        if let e = segEnv[s.name] { return e }
        let hull: [HullSection] = s.spec.hull ?? StackAssembly.genericHull(name: s.name, length: s.spec.length, radius: s.spec.radius)
        let e = SegmentEnv(name: s.name, sections: hull, dryMass: s.spec.mass)
        segEnv[s.name] = e
        return e
    }

    /// The section layout of a body (rebuilt when its segment list changed).
    func bodyLayout(_ b: FlightBody) -> BodyLayout {
        let id = ObjectIdentifier(b)
        if let l = layouts[id], l.matches(b) {
            if l.countGone() != l.goneCount { l.refreshOrder() }
            return l
        }
        let l = layouts[id] ?? BodyLayout()
        l.rebuild(b) { segmentEnv($0) }
        layouts[id] = l
        return l
    }

    // MARK: per step

    /// Body b's direction of travel through the air (body frame).
    static func flowDir(_ b: FlightBody) -> DVec3 {
        let v: Double = simd_length(b.vRelBody)
        return v > 1e-6 ? b.vRelBody / v : DVec3(0, 1, 0)
    }

    /// The skin a section shows the flow: its tiles when the windward side (the side the body moves toward, `dirBody`
    /// in the body frame) lies inside its tiled arc and the flow comes in from the side (not end-on), else its own
    /// material. Returns the material and the heated layer's areal mass.
    static func windwardSkin(_ s: HullSection, dirBody: DVec3) -> (HullMaterial, Double) {
        guard let t = s.tiles else { return (s.material, s.arealMass) }
        let side: Double = (dirBody.x * dirBody.x + dirBody.z * dirBody.z).squareRoot()
        guard side > 0.2 else { return (s.material, s.arealMass) }
        let a: Double = atan2(dirBody.z, dirBody.x)
        guard t.covers(a) else { return (s.material, s.arealMass) }
        return (.tile, max(s.arealMass, CraftPart.tileArealMass))
    }

    /// Propellant temperature (K) for a tank by its liquid density: LOX 90, CH4 112, RP-1 290, LH2 20.
    static func propellantK(_ t: StackAssembly.Tank, oxidiser: Bool) -> Double {
        if oxidiser { return 90 }
        if t.density > 700 { return 290 }
        if t.density > 300 { return 112 }
        return 20
    }

    /// Share of a section (segment frame y0…y1) wetted inside by propellant, and that propellant's temperature.
    func wetted(_ seg: FlightSegment, _ s: HullSection) -> (Double, Double) {
        guard s.kind == .tank || s.kind == .body else { return (0, 290) }
        let a = FlightSim.liquidOverlap(seg.lox, seg.spec.lox, s)
        let c = FlightSim.liquidOverlap(seg.ch4, seg.spec.ch4, s)
        if a + c <= 0 { return (0, 290) }
        let tk: Double = a >= c ? 90 : (seg.spec.ch4.map { FlightSim.propellantK($0, oxidiser: false) } ?? 290)
        return (min(a + c, 1), tk)
    }

    /// Share of section s covered by the liquid column of one tank (mass kg, settled at its base).
    static func liquidOverlap(_ mass: Double, _ tank: StackAssembly.Tank?, _ s: HullSection) -> Double {
        guard let t = tank, mass > 1 else { return 0 }
        let area: Double = Double.pi * t.radius * t.radius
        let h: Double = mass / t.density / area
        let ov: Double = min(t.baseY + h, s.y1) - max(t.baseY, s.y0)
        return ov > 0 ? ov / s.length : 0
    }

    /// Heat every hull section of body b for one step (aero loads → skin energy balance → failures), set the body's
    /// plasma glow and its leading-face temperature, and carry mass loss onto the segments.
    func updateThermal(_ b: FlightBody, _ dt: Double) {
        let rho: Double = b.ambient.density
        let v: Double = simd_length(b.vRelBody)
        // plasma glow (visual): shock-layer strength from the 1 m reference stagnation flux, as before
        let v3: Double = v * v * v
        let flux1: Double = rho > 0 ? HeatingModel.suttonGravesK * rho.squareRoot() * v3 : 0
        b.heatFlux = flux1
        let lf: Double = log10(max(flux1, 1))
        let vGate: Double = smoothstepd(1500, 2500, v)
        let fGate: Double = smoothstepd(4.3, 5.5, lf)
        let altShape: Double = 0.35 + 0.65 * smoothstepd(15_000, 35_000, b.altitude)
        let target: Double = vGate * fGate * altShape
        let kp: Double = 1 - exp(-dt / 0.6)
        b.plasma += (target - b.plasma) * kp

        let L = bodyLayout(b)
        guard !L.items.isEmpty else { return }
        let dirBody: DVec3 = v > 1e-6 ? b.vRelBody / v : DVec3(0, 1, 0)
        let flow = HeatingModel.Flow(rho: rho, v: v, ambientK: b.ambient.temperature, dirBody: dirBody)
        HeatingModel.distribute(L.stations, order: L.order, flow: flow, out: &L.loads)
        // light conduction between neighbours of the same segment along the axis (≈ 4 mm wall)
        for i in L.conduction.indices { L.conduction[i] = 0 }
        if L.order.count > 1 {
            for n in 1..<L.order.count {
                let i = L.order[n - 1], j = L.order[n]
                let a = L.items[i], c = L.items[j]
                guard a.env === c.env else { continue }
                let sa = a.env.sections[a.section], sc = c.env.sections[c.section]
                let k: Double = 0.5 * (sa.material.conductivity + sc.material.conductivity)
                let dx: Double = 0.5 * (sa.length + sc.length)
                let g: Double = k * 0.004 / dx
                let dT: Double = c.env.skins[c.section].temp - a.env.skins[a.section].temp
                L.conduction[i] += g * dT / sa.length
                L.conduction[j] -= g * dT / sc.length
            }
        }
        var leadT = 0.0
        for (i, it) in L.items.enumerated() {
            let env = it.env
            let k = it.section
            let sec = env.sections[k]
            let seg = b.segments[it.segment]
            var load: HeatingModel.Load = it.enclosed ? HeatingModel.Load() : L.loads[i]
            if env.destroyed && !env.burnedUp && v > 1 {
                // wreck: torn panels and edges meet the flow on their own (fragment scale, no shielding left)
                let frag: Double = HeatingModel.convective(rho: rho, v: v, rn: FlightSim.fragmentRadius) * 0.5
                load.conv = max(load.conv, frag)
            }
            let (wf, wk) = wetted(seg, sec)
            var en = HeatingModel.Environment(ambientK: b.ambient.temperature, v: v, rho: rho)
            en.backsideFrac = wf
            en.backsideK = wk
            en.water = env.water[k].wet
            en.conduction = L.conduction[i]
            var skin = env.skins[k]
            let hadAblator: Bool = sec.ablator > 0
            // tiled side facing the flow: ceramic tile limits and thermal mass (HeatShield.swift)
            let (mat, areal) = FlightSim.windwardSkin(sec, dirBody: dirBody)
            let ablated: Double = HeatingModel.stepSkin(&skin, mat: mat, arealMass: areal, load: load, env: en, dt: dt)
            if ablated > 0 {
                let face: Double = Double.pi * sec.meanRadius * sec.meanRadius
                let area: Double = load.leading ? face : 0.5 * sec.sideArea
                env.ablated += ablated * area
                env.massLoss += ablated * area
            }
            // wreck burning up: past its failure temperature the metal sheds, carrying the excess heat away
            if env.destroyed && !env.burnedUp && skin.temp > mat.failK && mat.failK < 5_000 {
                let excessJ: Double = (skin.temp - mat.failK) * areal * mat.cp
                let area: Double = load.leading ? Double.pi * sec.meanRadius * sec.meanRadius : 0.5 * sec.sideArea
                env.massLoss += excessJ * area / FlightSim.burnUpEnthalpy
                skin.temp = mat.failK
            }
            // failure: held past the limit
            let lim: Double = HeatingModel.failLimit(mat, ablatorLeft: skin.ablator, hadAblator: hadAblator)
            if !skin.failed && skin.temp > lim {
                skin.overTime += dt
            } else {
                skin.overTime = 0
            }
            env.skins[k] = skin
            if skin.flux > peakPartFlux { peakPartFlux = skin.flux; peakPartFluxSection = sec.name }
            if !skin.failed && skin.overTime >= HeatingModel.failHold {
                let burnt = hadAblator && skin.ablator <= 0
                partFailed(seg, section: k, cause: burnt ? .burnThrough : .overheat(kelvin: skin.temp))
            }
            if load.leading { leadT = max(leadT, env.skins[k].temp) }
        }
        b.leadingTemp = leadT > 0 ? leadT : b.leadingTemp
        for s in b.segments {
            guard let env = segEnv[s.name] else { continue }
            s.massLoss = env.massLoss
            if env.destroyed && !env.burnedUp && env.massLoss >= FlightSim.burnUpShare * env.dryMass {
                env.burnedUp = true
                event("burnUp", "\(s.name) burnt up in the atmosphere")
            }
        }
    }

    // MARK: readouts

    /// Hottest section of body b relative to its limits, and the body's peak absorbed flux.
    func thermalReadout(_ b: FlightBody) -> ThermalReadout {
        var r = ThermalReadout()
        guard let L = layouts[ObjectIdentifier(b)], L.matches(b) else { return r }
        // worst section: highest warning level first (past its warning temperature, near its failure temperature),
        // then the closest to its failure temperature
        var worst = -1.0
        let dir: DVec3 = FlightSim.flowDir(b)
        for it in L.items {
            let s = it.env.skins[it.section], sec = it.env.sections[it.section]
            if s.failed { continue }
            let (mat, _) = FlightSim.windwardSkin(sec, dirBody: dir)
            let lim: Double = HeatingModel.failLimit(mat, ablatorLeft: s.ablator, hadAblator: sec.ablator > 0)
            let level: Int = s.temp >= 0.9 * lim ? 2 : (s.temp >= mat.warnK ? 1 : 0)
            let ratio: Double = (s.temp - 250) / max(lim - 250, 1)
            let score: Double = Double(level) * 10 + min(ratio, 9)
            r.peakFlux = max(r.peakFlux, s.peakFlux)
            if score > worst {
                worst = score
                r.temp = s.temp; r.limit = lim; r.warnK = mat.warnK; r.section = sec.name; r.flux = s.flux
                r.warning = level
            }
        }
        return r
    }

    /// Every section of body b (per-part arrays for the renderer / part list).
    func partThermals(_ b: FlightBody) -> [PartThermal] {
        let L = bodyLayout(b)
        let dir: DVec3 = FlightSim.flowDir(b)
        return L.items.map { it in
            let s = it.env.skins[it.section], sec = it.env.sections[it.section]
            let (mat, _) = FlightSim.windwardSkin(sec, dirBody: dir)
            return PartThermal(segment: it.env.name, section: sec.name, partID: sec.partID, temperature: s.temp, flux: s.flux,
                               peakFlux: s.peakFlux, limit: HeatingModel.failLimit(mat, ablatorLeft: s.ablator, hadAblator: sec.ablator > 0),
                               warn: mat.warnK, ablatorLeft: s.ablator, failed: s.failed)
        }
    }

    /// Skin temperature along body b's axis: 8 stations from its lowest to its highest section (renderer heat pass).
    func thermalProfile(_ b: FlightBody) -> ThermalProfile {
        var p = ThermalProfile()
        guard let L = layouts[ObjectIdentifier(b)], L.matches(b), !L.order.isEmpty else { return p }
        var lo = Double.infinity, hi = -Double.infinity
        for i in L.order { lo = min(lo, L.stations[i].y0); hi = max(hi, L.stations[i].y1) }
        p.y0 = lo; p.y1 = hi
        for i in L.order {
            let it = L.items[i]
            p.maxTemp = max(p.maxTemp, it.env.skins[it.section].temp)
            p.maxFlux = max(p.maxFlux, it.env.skins[it.section].flux)
        }
        for n in 0..<8 {
            let y: Double = lo + (hi - lo) * (Double(n) + 0.5) / 8
            var best = 0.0, bestD = Double.infinity
            for i in L.order {
                let st = L.stations[i]
                let d: Double = y < st.y0 ? st.y0 - y : (y > st.y1 ? y - st.y1 : 0)
                let t: Double = L.items[i].env.skins[L.items[i].section].temp
                if d < bestD - 1e-6 || (abs(d - bestD) <= 1e-6 && t > best) { bestD = d; best = t }
            }
            p.temps[n] = best
        }
        return p
    }

    /// Exterior (entry) skin temperature of an engine's section, nil when its segment has no engine section.
    func engineSkinTemp(_ e: FlightEngine) -> Double? {
        guard let env = segEnv[e.segment.name] else { return nil }
        let y: Double = e.slot.exit.y
        let xz = SIMD2<Double>(e.slot.pivot.x, e.slot.pivot.z)
        for (k, s) in env.sections.enumerated() where s.kind == .engine && y >= s.y0 - 0.5 && y <= s.y1 + 0.5 {
            if simd_length(xz - s.axisOffset) <= max(s.r0, s.r1) + 0.1 { return env.skins[k].temp }
        }
        return nil
    }
}
