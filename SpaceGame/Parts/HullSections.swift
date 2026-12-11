// HullSections.swift — the outer hull of a flight segment as a list of axial sections (part by part): where each
// section sits along the segment axis, its radius, what its skin is made of (HullMaterial: thermal + slamming limits),
// how much of its enclosed volume is sealed (buoyancy) and which builder part it belongs to.
// ONE description shared by entry heating (Physics/Heating.swift, FlightSim+Heating.swift: one thermal node per
// section) and water (Physics/Hydro.swift, FlightWater.swift: displaced volume, flooding, slamming per section).
// Depends on: nothing but Foundation + simd (Parts layer, data only). Built for the TSR here (StackAssembly.tsrHull)
// and for builder crafts in Physics/CraftFlight.swift (CraftFlightPlan.hull(...)).

import Foundation
import simd

/// Skin material of a hull section. Thermal: a lumped windward-skin node (areal heat capacity = arealMass · cp),
/// grey-body re-radiation (emissivity), warning / failure temperatures. Ablators clamp their surface at `ablateK` and
/// spend the excess heat as mass loss (effective heat of ablation `qStar`, char density `density`). Slamming: the
/// peak water-impact pressure the panel takes (above it the section is breached and floods; above 2× it breaks up).
struct HullMaterial: Equatable {
    var name: String
    var emissivity: Double
    var cp: Double                 // J/(kg K) of the heated skin layer
    var conductivity: Double       // W/(m K), in-plane (light conduction between neighbouring sections)
    var warnK: Double              // HUD warning above this
    var failK: Double              // structural failure above this (held ≥ 0.3 s)
    var ablateK: Double = 0        // > 0: ablator, surface clamps here and recedes
    var qStar: Double = 0          // J/kg effective heat of ablation
    var density: Double = 0        // kg/m³ of the ablator / tile layer
    var slamPa: Double             // water impact pressure limit (Pa)

    /// 304L stainless (TSR hull): oxidised ε ≈ 0.85; strength falls off past ~1,100 K, sags / tears by ~1,450 K.
    static let stainless = HullMaterial(name: "stainless", emissivity: 0.85, cp: 500, conductivity: 16, warnK: 1_100, failK: 1_450, slamPa: 900_000)
    /// Aluminium-lithium / 2219 structure (painted, ε 0.8): weak past ~450 K, gone by ~700 K (melts 900 K).
    static let aluminium = HullMaterial(name: "aluminium", emissivity: 0.8, cp: 900, conductivity: 120, warnK: 450, failK: 700, slamPa: 500_000)
    /// Carbon-fibre / honeycomb composite (fairings, interstages): resin decomposes ~600 K.
    static let carbon = HullMaterial(name: "carbon composite", emissivity: 0.85, cp: 1_100, conductivity: 5, warnK: 450, failK: 620, slamPa: 220_000)
    /// Ceramic tiles / TUFI-class insulation (base heat shields, ship tiles): reusable to ~1,750 K, fails ~1,950 K.
    static let tile = HullMaterial(name: "ceramic tile", emissivity: 0.88, cp: 1_100, conductivity: 0.1, warnK: 1_750, failK: 1_950,
                                   density: 300, slamPa: 600_000)
    /// PICA-class phenolic carbon ablator (capsule heat shields): pyrolyses / recedes above ~1,900 K, Q* ≈ 30 MJ/kg.
    static let ablator = HullMaterial(name: "ablator", emissivity: 0.9, cp: 1_300, conductivity: 0.4, warnK: 2_600, failK: 3_200,
                                      ablateK: 1_900, qStar: 30e6, density: 270, slamPa: 1_500_000)
    /// Cork / silicone-cork TPS on composite (fairing nose caps): chars and recedes above ~750 K (Q* ≈ 8 MJ/kg);
    /// once burnt through the carbon underneath takes over (see HeatingModel.failLimit).
    static let cork = HullMaterial(name: "cork TPS", emissivity: 0.85, cp: 1_800, conductivity: 0.05, warnK: 700, failK: 1_400,
                                   ablateK: 750, qStar: 8e6, density: 480, slamPa: 220_000)
    /// Engine bells / nozzle extensions (Inconel / Cu-alloy regen jacket, Nb-alloy vacuum skirts): ~1,600 K limit.
    static let nozzle = HullMaterial(name: "nozzle alloy", emissivity: 0.8, cp: 550, conductivity: 20, warnK: 1_300, failK: 1_650, slamPa: 2_000_000)
    /// The banana (payload skin): scorches at 373 K, chars at 600 K. Never "fails" structurally here (it is cargo).
    static let banana = HullMaterial(name: "banana peel", emissivity: 0.9, cp: 3_600, conductivity: 0.5, warnK: 373, failK: 1e9, slamPa: 300_000)
}

/// One axial section of a segment's hull (segment frame: origin on the axis at the segment base, +Y up).
struct HullSection: Equatable {
    enum Kind: String { case engine, skirt, tank, interstage, nose, fairing, shield, payload, adapter, body }
    var name: String
    var kind: Kind
    var y0: Double                 // bottom (segment frame, m)
    var y1: Double                 // top
    var r0: Double                 // outer radius at y0
    var r1: Double                 // outer radius at y1 (cones / ogive noses taper)
    var material: HullMaterial
    var arealMass: Double          // kg/m² of the heated skin layer (thermal mass)
    var ablator: Double = 0        // m of ablator / tile thickness on top (0 = none)
    /// Effective nose radius (m) when this section's bottom / top end is the leading face (blunt end ≈ 2–2.5 R,
    /// a pointed nose its tip radius). 0 = that end is not an exposed face (flush with the neighbour).
    var noseBottom: Double = 0
    var noseTop: Double = 0
    /// Share of the enclosed volume that is sealed (tanks ≈ 1, open skirts / interstages / bells 0).
    var sealed: Double = 0
    /// Solid volume of the shell itself (m³): buoyant even when the inside floods (composite honeycomb, foam).
    var solidVolume: Double = 0
    /// A failure here breaks up the segment (false: engines — the engine is lost, the stage flies on).
    var structural = true
    /// Builder part id (builder crafts) or -1 (TSR).
    var partID = -1
    /// Where the section's own axis sits off the segment axis (x, z in the segment frame): side-mounted parts and
    /// individual engines of a cluster (an engine section owns the engines within r0 of it).
    var axisOffset = SIMD2<Double>(0, 0)
    /// One-side heat shield tiles over part of the circumference (segment-frame azimuth, HeatShield.swift): when the
    /// windward side lies inside the arc, that skin is ceramic tile (HullMaterial.tile), not the section's material.
    var tiles: TileCover? = nil

    var length: Double { max(y1 - y0, 1e-3) }
    var meanRadius: Double { 0.5 * (r0 + r1) }
    /// Half-angle of the section's cone (rad, > 0 = narrows upward).
    var coneAngle: Double { atan2(r0 - r1, length) }
    /// Outer (side) area, m².
    var sideArea: Double {
        let dr: Double = r1 - r0
        let slant: Double = (length * length + dr * dr).squareRoot()
        return Double.pi * (r0 + r1) * slant
    }
    /// Enclosed volume (frustum), m³.
    var volume: Double { Double.pi * length * (r0 * r0 + r0 * r1 + r1 * r1) / 3 }
}

extension StackAssembly {
    /// The TSR hull, section by section, for a segment by name ("booster", "upper", "fairing.plusX/minusX", "payload").
    /// Wall areal masses follow the part templates (4 mm barrels = 31.6 kg/m², 5–6 mm skirts / interstage).
    static func tsrHull(_ name: String) -> [HullSection] {
        let r = radius
        let steel = HullMaterial.stainless
        switch name {
        case "booster":
            let e = EngineModel.raptor3.def
            let lo: Double = boosterSkirt + boosterLOXHeight
            return [
                // 9 Raptors under the base heat-shield plane: the cluster is the blunt leading face engine-first
                // (effective nose radius 2.5 × the cluster envelope), bells + engine shielding as one thermal node.
                HullSection(name: "booster.engines", kind: .engine, y0: -e.heightM, y1: 0, r0: 2.7, r1: 2.7, material: .nozzle,
                            arealMass: 46, noseBottom: 2.5 * 2.7, structural: false),
                // aft skirt (6 mm) carrying the base heat shield (ceramic blanket / tiles on the heat-shield plane):
                // the skirt's windward skin and the base face are one node; it leads if the engines are gone.
                HullSection(name: "booster.aftSkirt", kind: .shield, y0: 0, y1: boosterSkirt, r0: r, r1: r, material: .tile,
                            arealMass: 47 + 15, noseBottom: 2.5 * r),
                HullSection(name: "booster.loxTank", kind: .tank, y0: boosterSkirt, y1: lo, r0: r, r1: r, material: steel,
                            arealMass: 31.6, sealed: 1),
                HullSection(name: "booster.ch4Tank", kind: .tank, y0: lo, y1: boosterTankTop, r0: r, r1: r, material: steel,
                            arealMass: 31.6, sealed: 1),
                HullSection(name: "booster.interstage", kind: .interstage, y0: boosterTankTop, y1: boosterTop, r0: r, r1: r, material: steel,
                            arealMass: 39.5, noseTop: 2.0 * r),
            ]
        case "upper":
            let e = EngineModel.raptor3Vac.def
            let lo: Double = upperSkirt + upperLOXHeight
            let exitY: Double = upperEngineMountY - e.heightM
            return [
                HullSection(name: "upper.rvac", kind: .engine, y0: exitY, y1: 0, r0: e.exitDiameterM / 2, r1: e.exitDiameterM / 2,
                            material: .nozzle, arealMass: 22, noseBottom: 2.5 * e.exitDiameterM / 2, structural: false),
                HullSection(name: "upper.aftSkirt", kind: .skirt, y0: 0, y1: upperSkirt, r0: r, r1: r, material: steel,
                            arealMass: 39.5, noseBottom: 2.5 * r),
                HullSection(name: "upper.loxTank", kind: .tank, y0: upperSkirt, y1: lo, r0: r, r1: r, material: steel, arealMass: 31.6, sealed: 1),
                HullSection(name: "upper.ch4Tank", kind: .tank, y0: lo, y1: upperTankTop, r0: r, r1: r, material: steel, arealMass: 31.6, sealed: 1),
                HullSection(name: "upper.forwardSkirt", kind: .skirt, y0: upperTankTop, y1: upperTop, r0: r, r1: r, material: steel,
                            arealMass: 39.5, noseTop: 2.0 * r),
                HullSection(name: "upper.adapter", kind: .adapter, y0: upperTop, y1: upperTop + adapterHeight, r0: 1.0, r1: 1.0, material: steel,
                            arealMass: 25, noseTop: 1.0),
            ]
        case "fairing.plusX", "fairing.minusX":
            // 2.5 mm carbon sandwich (≈ 9.5 kg/m²) on honeycomb; nose cap cork-protected. Honeycomb effective
            // density ~450 kg/m³ → the half floats (its shell volume, not its open interior).
            let half: Double = 0.5
            let cyl = HullSection(name: name + ".cylinder", kind: .fairing, y0: 0, y1: fairingCylinder, r0: r, r1: r, material: .carbon,
                                  arealMass: 9.5, noseBottom: 2.0 * r)
            let nose = HullSection(name: name + ".nose", kind: .nose, y0: fairingCylinder, y1: fairingLength, r0: r, r1: 0.45, material: .cork,
                                   arealMass: 11 + 2.9, ablator: 0.006, noseTop: 0.45)
            var out = [cyl, nose]
            for i in out.indices { out[i].solidVolume = out[i].sideArea * half * out[i].arealMass / 450 }
            return out
        case "payload":
            let rb: Double = bananaLength * 0.1
            return [HullSection(name: "payload.banana", kind: .payload, y0: 0, y1: bananaLength, r0: rb, r1: rb, material: .banana,
                                arealMass: 2.85, noseBottom: rb, noseTop: rb, sealed: 1, structural: false)]
        default:
            return []
        }
    }

    /// Fallback hull for a segment without a section list: one stainless cylinder (sealed 80 %).
    static func genericHull(name: String, length: Double, radius r: Double) -> [HullSection] {
        [HullSection(name: name + ".hull", kind: .body, y0: 0, y1: max(length, 0.1), r0: r, r1: r, material: .stainless,
                     arealMass: 31.6, noseBottom: 2.5 * r, noseTop: 2.0 * r, sealed: 0.8)]
    }
}
