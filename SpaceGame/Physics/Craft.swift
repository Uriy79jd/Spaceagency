import Foundation
import simd

// Player-built craft (the BUILDER, Ren 2026-12-02): a tree of procedural parts in the style of Juno: New Origins
// (procedural tanks / fuselages with drag handles for length and diameter, attach nodes, symmetry, part inspector)
// and KSP (stack node snapping, radial surface attach, angle snap, staging by decouplers).
// Foundation + simd only: the builder (GameEngine), the stats panel, save/load (Codable) and the flight mapping
// (CraftFlight.swift → FlightSim) all read this one model. 1 unit = 1 m, masses in kg.

// MARK: propellants

/// Bipropellant combination a tank holds / an engine burns. Densities are the subcooled (densified) loads used by
/// modern launchers; the mixture ratio is the engine family's oxidiser : fuel mass ratio.
enum Propellant: String, Codable, CaseIterable, Identifiable {
    case methalox, kerolox, hydrolox

    var id: String { rawValue }
    var name: String {
        switch self {
        case .methalox: return "Methalox"
        case .kerolox: return "Kerolox"
        case .hydrolox: return "Hydrolox"
        }
    }
    var detail: String {
        switch self {
        case .methalox: return "LOX + liquid methane"
        case .kerolox: return "LOX + RP-1 kerosene"
        case .hydrolox: return "LOX + liquid hydrogen"
        }
    }
    var fuelName: String {
        switch self {
        case .methalox: return "CH4"
        case .kerolox: return "RP-1"
        case .hydrolox: return "LH2"
        }
    }
    /// Oxidiser (LOX) density, kg/m³ (subcooled ~66 K for the densified loads; 1,141 at the boiling point).
    var oxDensity: Double { self == .hydrolox ? 1_141 : 1_200 }
    /// Fuel density, kg/m³ (subcooled CH4 ~ 440, chilled RP-1 ~ 820, LH2 70.8).
    var fuelDensity: Double {
        switch self {
        case .methalox: return 440
        case .kerolox: return 820
        case .hydrolox: return 70.8
        }
    }
    /// Engine-family O/F mass ratio (Raptor 3.6, Merlin 2.36, RS-25 6.0).
    var mixtureRatio: Double {
        switch self {
        case .methalox: return 3.6
        case .kerolox: return 2.36
        case .hydrolox: return 6.0
        }
    }
    /// Bulk density of the loaded propellant at the mixture ratio (kg per m³ of tank).
    var bulkDensity: Double {
        let mr = mixtureRatio
        let perKgFuel: Double = mr / oxDensity + 1 / fuelDensity       // m³ per kg of fuel (with its oxidiser)
        return (1 + mr) / perKgFuel
    }
    /// The fuel side is cryogenic (frost on the tank skin).
    var cryoFuel: Bool { self != .kerolox }
    /// Spray-on foam insulation (LH2 boils at 20 K): orange SOFI skin, kg/m².
    var insulationKgPerM2: Double { self == .hydrolox ? 1.6 : 0 }
}

/// Part style (PART STYLE section): the skin a stack part is drawn with. Visual only (mass unchanged).
enum PartFinish: String, Codable, CaseIterable, Identifiable {
    case stainless, white, black, carbon
    var id: String { rawValue }
    var name: String {
        switch self {
        case .stainless: return "Stainless"
        case .white: return "White paint"
        case .black: return "Black paint"
        case .carbon: return "Carbon"
        }
    }
}

// MARK: engines

/// Engine models the builder offers. Each family is one propellant; sea-level and vacuum variants.
enum EngineModel: String, Codable, CaseIterable, Identifiable {
    case raptor3, raptor3Vac, merlin1D, merlinVac, rs25, j2x
    // parts-library round (2026-12-11): generic engines inspired by real families (names are the game's own)
    case halberd, corvid, lumenVac, ember, granite, colossus, pixie, pixieVac

    var id: String { rawValue }
    var propellant: Propellant {
        switch self {
        case .raptor3, .raptor3Vac, .halberd, .corvid: return .methalox
        case .merlin1D, .merlinVac, .colossus, .pixie, .pixieVac: return .kerolox
        case .rs25, .j2x, .lumenVac, .ember, .granite: return .hydrolox
        }
    }
    var vacuumOptimised: Bool {
        switch self {
        case .raptor3Vac, .merlinVac, .j2x, .lumenVac, .ember, .pixieVac: return true
        default: return false
        }
    }
    var name: String { def.name }
    /// Engines from the parts-library round: drawn by EngineDetailMesh (turbopumps, manifolds, valves, actuators).
    var detailed: Bool {
        switch self {
        case .halberd, .corvid, .lumenVac, .ember, .granite, .colossus, .pixie, .pixieVac: return true
        default: return false
        }
    }

    /// The equivalent engine of another propellant family (same role: sea level / vacuum). The same family keeps
    /// the engine the player picked.
    func switched(to p: Propellant) -> EngineModel {
        if p == propellant { return self }
        switch (p, vacuumOptimised) {
        case (.methalox, false): return .raptor3
        case (.methalox, true): return .raptor3Vac
        case (.kerolox, false): return .merlin1D
        case (.kerolox, true): return .merlinVac
        case (.hydrolox, false): return .rs25
        case (.hydrolox, true): return .j2x
        }
    }

    /// Part definition RaptorSim flies (chamber, nozzle and mass from the real engines; c* set so the computed
    /// vacuum Isp matches the published one with this sim's ideal nozzle).
    var def: PartDefinition { EngineModel.defs[self] ?? PartDefinition.raptor3Fallback }

    private static let defs: [EngineModel: PartDefinition] = {
        var d: [EngineModel: PartDefinition] = [:]
        for m in EngineModel.allCases { d[m] = make(m) }
        return d
    }()

    /// Throat area that gives `vacThrust` at `pc` and `eps`; returns the sea-level rating RaptorSim sizes its throat
    /// from (thrustSeaLevelN = CF_SL · pc · At, as in PartDefinition.raptor3VacFallback).
    static func seaLevelRating(vacThrust: Double, pcBar: Double, eps: Double, gamma g: Double) -> Double {
        let pc: Double = pcBar * 1e5
        let me = NozzleFlow.supersonicMach(areaRatio: eps, gamma: g)
        let r = NozzleFlow.pressureRatio(mach: me, gamma: g)
        let cfm = NozzleFlow.momentumThrustCoefficient(peOverPc: r, gamma: g)
        let cfVac: Double = cfm + r * eps
        let at: Double = vacThrust / (cfVac * pc)
        let cfSL: Double = cfm + (r - Atmosphere.p0 / pc) * eps
        return cfSL * pc * at
    }

    private static func make(_ m: EngineModel) -> PartDefinition {
        switch m {
        case .raptor3:
            return PartCatalog.shared.part("raptor3") ?? .raptor3Fallback
        case .raptor3Vac:
            return .raptor3VacFallback
        case .merlin1D:
            // Merlin 1D (Falcon 9 FT/Block 5): 845 kN SL / 914 kN vac, Isp 282 / 311 s, Pc 97 bar, ε 16, 470 kg
            return PartDefinition(
                id: "merlin1d", name: "Merlin 1D", category: "engine", mesh: "merlin", massKg: 470, heightM: 2.9,
                exitDiameterM: 0.92, chamberPressureBar: 97, thrustSeaLevelN: 845_000, expansionRatio: 16, gamma: 1.2,
                cStar: 1_715, mixtureRatio: 2.36, minThrottle: 0.4, maxGimbalDeg: 5, gimbalRateDegS: 20,
                oxPumpRPM: 36_000, fuelPumpRPM: 36_000, pickRadius: 0.55,
                description: "Gas-generator kerolox engine, sea-level nozzle (Falcon 9 first stage).")
        case .merlinVac:
            // MVac: 981 kN vac, Isp 348 s, ε 165, Pc 97 bar, 3.3 m radiatively cooled niobium extension
            let g = 1.2
            return PartDefinition(
                id: "merlinvac", name: "Merlin Vacuum", category: "engine", mesh: "merlinvac", massKg: 490, heightM: 4.2,
                exitDiameterM: 3.3, chamberPressureBar: 97,
                thrustSeaLevelN: seaLevelRating(vacThrust: 981_000, pcBar: 97, eps: 165, gamma: g), expansionRatio: 165, gamma: g,
                cStar: 1_745, mixtureRatio: 2.36, minThrottle: 0.39, maxGimbalDeg: 5, gimbalRateDegS: 15,
                oxPumpRPM: 36_000, fuelPumpRPM: 36_000, pickRadius: 1.7,
                description: "Vacuum kerolox engine with the big niobium extension (Falcon 9 second stage).")
        case .rs25:
            // RS-25: 1,860 kN SL / 2,279 kN vac, Isp 366 / 452 s, Pc 206 bar, ε 69, 3,177 kg, MR 6.0
            return PartDefinition(
                id: "rs25", name: "RS-25", category: "engine", mesh: "rs25", massKg: 3_177, heightM: 4.3,
                exitDiameterM: 2.4, chamberPressureBar: 206, thrustSeaLevelN: 1_860_000, expansionRatio: 69, gamma: 1.2,
                cStar: 2_330, mixtureRatio: 6.0, minThrottle: 0.67, maxGimbalDeg: 10.5, gimbalRateDegS: 20,
                oxPumpRPM: 28_000, fuelPumpRPM: 35_000, pickRadius: 1.25,
                description: "Staged-combustion hydrolox engine (Space Shuttle / SLS core stage).")
        case .j2x:
            // J-2X: 1,310 kN vac, Isp 448 s, Pc 92 bar, ε 92, 2,470 kg, MR 5.5 (run at the family 6.0 here)
            let g = 1.2
            return PartDefinition(
                id: "j2x", name: "J-2X", category: "engine", mesh: "j2x", massKg: 2_470, heightM: 4.7,
                exitDiameterM: 3.05, chamberPressureBar: 92,
                thrustSeaLevelN: seaLevelRating(vacThrust: 1_310_000, pcBar: 92, eps: 92, gamma: g), expansionRatio: 92, gamma: g,
                cStar: 2_330, mixtureRatio: 6.0, minThrottle: 0.8, maxGimbalDeg: 4, gimbalRateDegS: 15,
                oxPumpRPM: 8_000, fuelPumpRPM: 27_000, pickRadius: 1.6,
                description: "Gas-generator hydrolox upper-stage engine.")
        default:
            return EngineModel.makeLibrary(m)
        }
    }

    /// The parts-library engines (sized so throat, expansion ratio, chamber pressure and exit diameter agree with the
    /// quoted thrust; c* set from the quoted vacuum Isp). Generic names; the descriptions say what inspired them.
    private static func makeLibrary(_ m: EngineModel) -> PartDefinition {
        let g = 1.2
        switch m {
        case .halberd:
            // ORSC methalox booster engine: 2,450 kN SL / 2,680 kN vac, Isp 310 / 339 s, Pc 134 bar, ε 21
            return PartDefinition(
                id: "halberd", name: "Halberd", category: "engine", mesh: "halberd", massKg: 2_100, heightM: 4.6,
                exitDiameterM: 1.72, chamberPressureBar: 134, thrustSeaLevelN: 2_450_000, expansionRatio: 21, gamma: g,
                cStar: 1_821, mixtureRatio: 3.6, minThrottle: 0.65, maxGimbalDeg: 7, gimbalRateDegS: 20,
                oxPumpRPM: 19_000, fuelPumpRPM: 19_000, pickRadius: 0.95,
                description: "Oxidiser-rich staged-combustion methalox booster engine, inspired by Blue Origin's BE-4.")
        case .corvid:
            // ORSC methalox, reusable medium booster: 733 kN SL / 794 kN vac, Isp 303 / 328 s, Pc 117 bar, ε 16
            return PartDefinition(
                id: "corvid", name: "Corvid", category: "engine", mesh: "corvid", massKg: 1_050, heightM: 3.3,
                exitDiameterM: 0.88, chamberPressureBar: 117, thrustSeaLevelN: 733_000, expansionRatio: 16, gamma: g,
                cStar: 1_790, mixtureRatio: 3.6, minThrottle: 0.5, maxGimbalDeg: 8, gimbalRateDegS: 25,
                oxPumpRPM: 24_000, fuelPumpRPM: 24_000, pickRadius: 0.55,
                description: "Simple, reusable oxidiser-rich methalox engine, inspired by Rocket Lab's Archimedes.")
        case .lumenVac:
            // hydrolox vacuum engine, deep throttling: 710 kN vac, Isp 445 s, Pc 50 bar, ε 85
            return PartDefinition(
                id: "lumenvac", name: "Lumen Vac", category: "engine", mesh: "lumenvac", massKg: 1_450, heightM: 4.9,
                exitDiameterM: 2.8, chamberPressureBar: 50,
                thrustSeaLevelN: seaLevelRating(vacThrust: 710_000, pcBar: 50, eps: 85, gamma: g), expansionRatio: 85, gamma: g,
                cStar: 2_248, mixtureRatio: 6.0, minThrottle: 0.2, maxGimbalDeg: 5, gimbalRateDegS: 15,
                oxPumpRPM: 20_000, fuelPumpRPM: 36_000, pickRadius: 1.45,
                description: "Tap-off hydrolox upper-stage engine with a big radiatively cooled bell, inspired by Blue Origin's BE-3U.")
        case .ember:
            // closed expander hydrolox vacuum engine: 110 kN vac, Isp 465 s, Pc 44 bar, ε 280 (deployable extension)
            return PartDefinition(
                id: "ember", name: "Ember", category: "engine", mesh: "ember", massKg: 300, heightM: 4.1,
                exitDiameterM: 2.1, chamberPressureBar: 44,
                thrustSeaLevelN: seaLevelRating(vacThrust: 110_000, pcBar: 44, eps: 280, gamma: g), expansionRatio: 280, gamma: g,
                cStar: 2_266, mixtureRatio: 6.0, minThrottle: 0.8, maxGimbalDeg: 4, gimbalRateDegS: 10,
                oxPumpRPM: 12_000, fuelPumpRPM: 90_000, pickRadius: 1.05,
                description: "Expander-cycle hydrolox upper-stage engine with a carbon nozzle extension, inspired by the RL10 family.")
        case .granite:
            // gas-generator hydrolox booster engine, ablative nozzle: 3,137 kN SL / 3,550 kN vac, Isp 364 / 412 s
            return PartDefinition(
                id: "granite", name: "Granite", category: "engine", mesh: "granite", massKg: 6_700, heightM: 5.2,
                exitDiameterM: 2.3, chamberPressureBar: 102, thrustSeaLevelN: 3_137_000, expansionRatio: 21.5, gamma: g,
                cStar: 2_211, mixtureRatio: 6.0, minThrottle: 0.57, maxGimbalDeg: 6, gimbalRateDegS: 15,
                oxPumpRPM: 8_000, fuelPumpRPM: 30_000, pickRadius: 1.2,
                description: "Big, simple gas-generator hydrolox booster engine with an ablative nozzle, inspired by the RS-68A.")
        case .colossus:
            // gas-generator kerolox heavy booster engine: 6,770 kN SL / 7,770 kN vac, Isp 265 / 304 s, Pc 70 bar, ε 16
            return PartDefinition(
                id: "colossus", name: "Colossus", category: "engine", mesh: "colossus", massKg: 8_400, heightM: 5.8,
                exitDiameterM: 3.55, chamberPressureBar: 70, thrustSeaLevelN: 6_770_000, expansionRatio: 16, gamma: g,
                cStar: 1_659, mixtureRatio: 2.36, minThrottle: 1.0, maxGimbalDeg: 6, gimbalRateDegS: 10,
                oxPumpRPM: 5_500, fuelPumpRPM: 5_500, pickRadius: 1.8,
                description: "Huge gas-generator kerolox engine with a turbine-exhaust manifold around the bell, inspired by the Saturn V F-1.")
        case .pixie:
            // electric-pump kerolox small-launcher engine: 25 kN SL / 31 kN vac, Pc 35 bar, ε 12
            return PartDefinition(
                id: "pixie", name: "Pixie", category: "engine", mesh: "pixie", massKg: 35, heightM: 0.9,
                exitDiameterM: 0.28, chamberPressureBar: 35, thrustSeaLevelN: 24_900, expansionRatio: 12, gamma: g,
                cStar: 1_834, mixtureRatio: 2.36, minThrottle: 0.6, maxGimbalDeg: 6, gimbalRateDegS: 40,
                oxPumpRPM: 40_000, fuelPumpRPM: 40_000, pickRadius: 0.2,
                description: "Battery-driven electric-pump kerolox engine with a printed chamber, inspired by Rocket Lab's Rutherford.")
        default:
            // pixieVac: vacuum version, 25.8 kN vac, Isp 343 s, ε 60
            return PartDefinition(
                id: "pixievac", name: "Pixie Vac", category: "engine", mesh: "pixievac", massKg: 40, heightM: 1.35,
                exitDiameterM: 0.54, chamberPressureBar: 35,
                thrustSeaLevelN: seaLevelRating(vacThrust: 25_800, pcBar: 35, eps: 60, gamma: g), expansionRatio: 60, gamma: g,
                cStar: 1_755, mixtureRatio: 2.36, minThrottle: 0.6, maxGimbalDeg: 4, gimbalRateDegS: 30,
                oxPumpRPM: 40_000, fuelPumpRPM: 40_000, pickRadius: 0.32,
                description: "Vacuum version of the Pixie electric-pump engine, inspired by Rocket Lab's Rutherford Vacuum.")
        }
    }

    /// The shared engine model of this type (Physics/Propulsion/EngineSpec.swift): the same numbers RaptorSim flies.
    var spec: EngineSpec { EngineSpec.of(def: def) }

    /// Performance at an ambient pressure (Pa): thrust (N) and specific impulse (s) at 100 %, from the shared engine
    /// model (separated-flow thrust for a vacuum bell at sea level included).
    func performance(ambient pa: Double) -> (thrust: Double, isp: Double) {
        let p = spec.fullThrottle(ambient: pa)
        return (p.thrust, p.isp)
    }
    var vacuumThrust: Double { performance(ambient: 0).thrust }
    var seaLevelThrust: Double { performance(ambient: Atmosphere.p0).thrust }
    var vacuumIsp: Double { performance(ambient: 0).isp }
    var seaLevelIsp: Double { performance(ambient: Atmosphere.p0).isp }
}

// MARK: parts

enum CraftPartKind: String, Codable, CaseIterable, Identifiable {
    case tank, engine, noseCone, fairing, payload, decoupler, interstage, rcs, rcsTank
    // parts library (2026-12-11): CraftPartLibrary.swift has their sizes, masses and roles
    case gridFin, landingLeg, catchPin, solarArray, crewCabin, window, satBus, antenna
    // heat shield round (2026-12-11): a body flap (HeatShield.swift)
    case flap

    var id: String { rawValue }
    var name: String {
        switch self {
        case .tank: return "Stainless tank"
        case .engine: return "Engine"
        case .noseCone: return "Nose cone"
        case .fairing: return "Payload fairing"
        case .payload: return "Payload"
        case .decoupler: return "Decoupler"
        case .interstage: return "Interstage"
        case .rcs: return "RCS pod"
        case .rcsTank: return "RCS tank (N₂)"
        default: return libraryName
        }
    }
    /// Parts that split the craft into stages (the part stays with the stage below it).
    var separates: Bool { self == .decoupler || self == .interstage }
    var resizableHeight: Bool {
        switch self {
        case .tank, .noseCone, .fairing, .interstage, .payload, .rcsTank, .gridFin, .landingLeg, .solarArray, .crewCabin, .satBus, .flap: return true
        default: return false
        }
    }
    var resizableDiameter: Bool { self != .engine && self != .rcs && self != .landingLeg && self != .catchPin }
}

/// How a part sits on its parent (parent-local frame: origin on the axis at the part's base, +Y up).
enum CraftAttach: Codable, Equatable {
    case root                                              // the first part (no parent)
    case stackTop                                          // child's bottom node on the parent's top node
    case stackBottom                                       // child's top node under the parent's bottom node
    case surface(theta: Double, y: Double)                 // on the parent's skin: angle around +Y, height (parent frame)
    case mount(radius: Double, theta: Double)              // engine on the parent's thrust plane (tank / skirt base)
    case free(position: DVec3, rotation: SIMD4<Double>)    // anywhere in the parent frame (free-move mode)
}

struct CraftPart: Codable, Identifiable, Equatable {
    /// The name the player sees for this part everywhere (builder inspector, action rows, the flight part card).
    var displayName: String { kind == .engine ? (engine?.name ?? "Engine") : (kind == .rcs ? rcsKind.name : kind.name) }

    var id: Int
    var kind: CraftPartKind
    var parent: Int? = nil
    var attach: CraftAttach = .root
    var diameter: Double = 5.8
    /// Tanks: barrel (propellant) length. Nose / fairing / interstage / payload / decoupler: overall length.
    var height: Double = 10
    var aftSkirt: Double = 0          // tanks: skirt below the aft dome (engines mount at its top, inside it)
    var forwardSkirt: Double = 0      // tanks: skirt above the forward dome
    var propellant: Propellant = .methalox
    var engine: EngineModel? = nil
    var roll: Double = 0              // rotation about the part's own axis (rad)
    var symmetryGroup: Int? = nil     // parts placed together with symmetry share edits
    var fill: Double = 1              // tanks: propellant load fraction
    var payloadMass: Double = 5_000   // payload parts
    // Part Properties (Juno-style customisation, build 190). Optionals so older saves decode unchanged.
    /// Engines: gimbal range limit, degrees (nil = the engine's full range).
    var gimbalLimit: Double? = nil
    /// Skin finish of stack parts (nil = automatic: by propellant for tanks, stainless otherwise).
    var finish: PartFinish? = nil
    /// Tanks: a landing header tank (propulsion round). Kept settled by its propellant-management screen and used last:
    /// the engines switch to it for a landing burn, or when the main tanks are dry / unsettled. nil = an ordinary tank.
    var headerTank: Bool? = nil
    /// RCS tanks: mounted inside the parent tank (hidden from outside, like Starship's COPVs). nil = on the skin.
    var inside: Bool? = nil
    /// RCS thrusters: which kind (RCSStyle: quad block, flush ports, single nozzle, biprop pod). nil = quad block.
    var rcsStyle: RCSStyle? = nil
    /// Heat shield tiles: false = the player took this part's tiles off (it stays bare when the craft has a tiled
    /// side); nil = it follows the craft's side (Craft.heatShield).
    var tiled: Bool? = nil
    /// The tiles this part carries (part frame), set from Craft.heatShield by Craft.applyHeatShield. nil = bare.
    var tiles: TileCover? = nil

    var radius: Double { diameter / 2 }

    // MARK: RCS tank (N₂ cold gas, a COPV like Starship's): the gas the stage's RCS thrusters draw (CraftFlightPlan)
    /// Inner volume (m³) of the capsule: barrel + two hemispherical ends (height is the overall length).
    var gasVolume: Double { kind == .rcsTank ? RCSGas.capsuleVolume(diameter: diameter, length: height) : 0 }
    var gasCapacity: Double { gasVolume * RCSGas.density }
    var gasMass: Double { gasCapacity * fill }

    /// Local extent along +Y: [bottom, top] (engines hang below their mount plane at y = 0).
    var bottomY: Double {
        switch kind {
        case .engine: return -(engine?.def.heightM ?? 3.1)
        case .rcs: return rcsKind.bottomY
        case .tank, .noseCone, .fairing, .payload, .decoupler, .interstage, .rcsTank: return 0
        default: return libraryBottomY
        }
    }
    var topY: Double {
        switch kind {
        case .engine: return 0.35                        // gimbal block / thrust puck above the mount plane
        case .tank: return aftSkirt + height + forwardSkirt
        case .rcs: return rcsKind.topY
        case .noseCone, .fairing, .payload, .decoupler, .interstage, .rcsTank: return height
        default: return libraryTopY
        }
    }
    /// Stack node heights (nil = no such node). The fairing's "top" node is its inner payload deck.
    var topNode: Double? {
        switch kind {
        case .engine, .noseCone, .rcs, .rcsTank: return nil
        case .fairing: return CraftPart.fairingDeck
        case .crewCabin, .satBus: return topY
        case .gridFin, .landingLeg, .catchPin, .solarArray, .window, .antenna, .flap: return nil
        default: return topY
        }
    }
    var bottomNode: Double? {
        switch kind {
        case .rcs, .rcsTank: return nil
        case .engine: return 0.35
        case .gridFin, .landingLeg, .catchPin, .solarArray, .window, .antenna, .flap: return nil
        default: return 0
        }
    }
    /// Thrust plane engines hang from: the base of a tank (its aft skirt houses the thrust structure / octaweb, the
    /// engines hang below it as on the TSR), or the base of a decoupler / interstage.
    var mountY: Double? {
        switch kind {
        case .tank: return 0
        case .interstage, .decoupler: return 0
        default: return nil
        }
    }
    static let fairingDeck = 0.8          // payload adapter height inside a fairing

    /// Radius used for surface attach / picking (engines: bell exit; RCS: pod).
    var outerRadius: Double {
        switch kind {
        case .engine: return (engine?.def.exitDiameterM ?? 1.3) / 2
        case .rcs: return rcsKind.outerRadius
        case .gridFin, .landingLeg, .catchPin, .solarArray, .window, .antenna, .flap: return libraryOuterRadius
        default: return radius
        }
    }

    // MARK: mass

    static let steelDensity = 7_900.0
    /// 304L stainless wall: 4 mm on the Ø5.8 m TSR barrel (as StackAssembly), scales with diameter (hoop stress), ≥ 2 mm.
    var wall: Double { max(0.002, 0.0007 * diameter) }

    /// Propellant volume (m³): barrel minus ullage and the domes' unused crowns (≈ 90 % usable).
    var propellantVolume: Double {
        guard kind == .tank else { return 0 }
        let r: Double = radius - 0.02
        let area: Double = Double.pi * r * r
        return area * height * 0.90
    }
    var propellantCapacity: Double { propellantVolume * propellant.bulkDensity }
    var propellantMass: Double { propellantCapacity * fill }
    /// Oxidiser / fuel split of a load.
    func split(_ mass: Double) -> (ox: Double, fuel: Double) {
        let mr = propellant.mixtureRatio
        let fuel: Double = mass / (1 + mr)
        return (mass - fuel, fuel)
    }

    /// Dry mass with the heat shield tiles this part carries.
    var dryMass: Double { structureMass + tileMass }
    /// Dry mass of the part itself (no tiles).
    var structureMass: Double {
        let rho = CraftPart.steelDensity
        let r = radius
        switch kind {
        case .tank:
            let shell: Double = 2 * Double.pi * r * (height + aftSkirt + forwardSkirt) * wall
            let domes: Double = 3 * 2 * Double.pi * r * r * 0.55 * wall            // two domes + common bulkhead
            let stringers: Double = 0.15 * (shell + domes)                         // stringers, rings, chines
            let foam: Double = 2 * Double.pi * r * height * propellant.insulationKgPerM2
            // thrust structure in an aft skirt (TSR octaweb 9 t at Ø5.8 m), avionics + plumbing ~ 0.35 kg per m³
            let dScale: Double = diameter * diameter / (5.8 * 5.8)
            let thrust: Double = 9_000 * dScale * min(aftSkirt / 4, 1)
            let systems: Double = 400 + 35 * propellantVolume / 100
            return (shell + domes + stringers) * rho + foam + thrust + systems
        case .engine:
            return engine?.def.massKg ?? 1_525
        case .noseCone:
            let slant: Double = (height * height + r * r).squareRoot()
            return Double.pi * r * slant * wall * rho * 1.15
        case .fairing:
            let cyl: Double = max(height - fairingNoseLength, 0)
            let slant: Double = (fairingNoseLength * fairingNoseLength + r * r).squareRoot()
            let area: Double = 2 * Double.pi * r * cyl + Double.pi * r * slant
            return area * 9.5 + 400                                             // carbon sandwich ~9.5 kg/m² + adapter
        case .payload:
            return payloadMass
        case .decoupler:
            return 2 * Double.pi * r * height * 0.012 * rho * 0.5 + 60 * diameter
        case .interstage:
            return 2 * Double.pi * r * height * 0.005 * rho * 1.2
        case .rcs:
            return rcsKind.dryMass                                              // body, valves, nozzles (RCSStyle)
        case .rcsTank:
            return RCSGas.copvDryMass(volume: gasVolume)
        default:
            return libraryDryMass
        }
    }
    var fairingNoseLength: Double { min(height * 0.62, diameter * 1.4) }
    var wetMass: Double { dryMass + propellantMass + gasMass }
}

/// Rigid pose in the craft frame (craft frame: origin on the axis at the root's base, +Y up).
struct CraftPose {
    var position = DVec3.zero
    var rotation = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
    func point(_ p: DVec3) -> DVec3 { position + simd_act(rotation, p) }
    func vector(_ v: DVec3) -> DVec3 { simd_act(rotation, v) }
    func then(_ local: CraftPose) -> CraftPose {
        CraftPose(position: point(local.position), rotation: rotation * local.rotation)
    }
    var inverse: CraftPose {
        let qi = rotation.inverse
        return CraftPose(position: simd_act(qi, -position), rotation: qi)
    }
    static func quat(_ v: SIMD4<Double>) -> simd_quatd { simd_quatd(ix: v.x, iy: v.y, iz: v.z, r: v.w) }
    static func vec(_ q: simd_quatd) -> SIMD4<Double> { SIMD4(q.imag.x, q.imag.y, q.imag.z, q.real) }
}

/// One stage (connected parts between decouplers), bottom first.
struct CraftStage {
    var index: Int
    var parts: [Int]
    var engines: [Int]
    var dryMass: Double
    var propellant: Double
    var massAtIgnition: Double          // this stage + everything above it
    var thrustSL: Double
    var thrustVac: Double
    var ispSL: Double
    var ispVac: Double
    var deltaV: Double                  // vacuum Δv (first stage: sea-level/vacuum average)
    var twr: Double                     // first stage: at sea level; upper stages: vacuum, at ignition
    var burnTime: Double
    var propellantType: Propellant?
    var bottomY: Double
    var topY: Double
}

struct CraftStats {
    var totalMass: Double = 0
    var dryMass: Double = 0
    var propellant: Double = 0
    var height: Double = 0
    var maxDiameter: Double = 0
    var stages: [CraftStage] = []
    var totalDeltaV: Double { stages.reduce(0) { $0 + $1.deltaV } }
    var liftoffTWR: Double { stages.first?.twr ?? 0 }
}

/// A node another part can snap onto (craft frame).
struct CraftNode {
    var part: Int
    var top: Bool              // true: a top node (child sits above), false: bottom (child hangs below)
    var position: DVec3
    var direction: DVec3       // outward
    var diameter: Double
}

/// Juno-style action group: a named button the player assigns parts to in the builder (optional, never automatic).
/// In flight, tapping it toggles / fires those parts (engines on/off, separators separate, fairing deploys,
/// payload releases, RCS on/off).
struct CraftAction: Codable, Equatable, Identifiable {
    var id: Int
    var name: String
    var parts: [Int] = []
}

// MARK: craft

struct Craft: Codable, Equatable {
    var name = "Untitled"
    var parts: [CraftPart] = []
    var nextID = 1
    var nextSymmetry = 1
    var actions: [CraftAction] = []
    var nextActionID = 1
    /// One-side heat shield: the side every tile-able part is tiled on (HeatShield.swift). nil = no tiles.
    var heatShield: HeatShieldSide? = nil

    init(name: String = "Untitled") { self.name = name }

    private enum CodingKeys: String, CodingKey { case name, parts, nextID, nextSymmetry, actions, nextActionID, heatShield }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Untitled"
        parts = try c.decodeIfPresent([CraftPart].self, forKey: .parts) ?? []
        nextID = try c.decodeIfPresent(Int.self, forKey: .nextID) ?? (parts.map { $0.id }.max() ?? 0) + 1
        nextSymmetry = try c.decodeIfPresent(Int.self, forKey: .nextSymmetry) ?? 1
        actions = try c.decodeIfPresent([CraftAction].self, forKey: .actions) ?? []
        nextActionID = try c.decodeIfPresent(Int.self, forKey: .nextActionID) ?? (actions.map { $0.id }.max() ?? 0) + 1
        heatShield = try c.decodeIfPresent(HeatShieldSide.self, forKey: .heatShield)
    }

    // MARK: action groups

    /// Parts that can do something when an action fires.
    static func actionable(_ k: CraftPartKind) -> Bool {
        k == .engine || k == .decoupler || k == .interstage || k == .fairing || k == .payload || k == .rcs
            || k == .landingLeg || k == .solarArray || k == .gridFin
    }
    @discardableResult
    mutating func addAction(_ name: String? = nil) -> Int {
        let id = nextActionID
        nextActionID += 1
        actions.append(CraftAction(id: id, name: name ?? "Action \(actions.count + 1)"))
        return id
    }
    /// Assign a part (and its symmetry siblings) to an action.
    mutating func assign(_ partID: Int, toAction aid: Int) {
        guard let i = actions.firstIndex(where: { $0.id == aid }), let p = part(partID) else { return }
        var ids = [partID]
        if let g = p.symmetryGroup { ids = parts.filter { $0.symmetryGroup == g }.map { $0.id } }
        for id in ids where !actions[i].parts.contains(id) { actions[i].parts.append(id) }
    }
    mutating func unassign(_ partID: Int, fromAction aid: Int) {
        guard let i = actions.firstIndex(where: { $0.id == aid }) else { return }
        var ids: Set<Int> = [partID]
        if let g = part(partID)?.symmetryGroup { ids = Set(parts.filter { $0.symmetryGroup == g }.map { $0.id }) }
        actions[i].parts.removeAll { ids.contains($0) }
    }
    /// Drop deleted parts from every action.
    /// Action whose name matches (trimmed, case-insensitive): typing an existing name joins that group.
    func action(named name: String) -> CraftAction? {
        let key = name.trimmingCharacters(in: .whitespaces).lowercased()
        guard !key.isEmpty else { return nil }
        return actions.first { $0.name.trimmingCharacters(in: .whitespaces).lowercased() == key }
    }
    mutating func pruneActions() {
        let live = Set(parts.map { $0.id })
        for i in actions.indices { actions[i].parts.removeAll { !live.contains($0) } }
    }

    // MARK: tree

    func part(_ id: Int) -> CraftPart? { parts.first { $0.id == id } }
    func index(_ id: Int) -> Int? { parts.firstIndex { $0.id == id } }
    func children(_ id: Int) -> [CraftPart] { parts.filter { $0.parent == id } }
    var root: CraftPart? { parts.first { $0.parent == nil } }

    /// The part and everything attached below it in the tree.
    func subtree(_ id: Int) -> [Int] {
        var out = [id]
        var i = 0
        while i < out.count {
            let cur = out[i]
            for c in parts where c.parent == cur { out.append(c.id) }
            i += 1
        }
        return out
    }

    func stackChild(_ id: Int, top: Bool) -> CraftPart? {
        parts.first { $0.parent == id && $0.attach == (top ? CraftAttach.stackTop : CraftAttach.stackBottom) }
    }

    @discardableResult
    mutating func add(_ p: CraftPart) -> Int {
        var q = p
        q.id = nextID
        nextID += 1
        if parts.isEmpty { q.parent = nil; q.attach = .root }
        parts.append(q)
        return q.id
    }

    /// Remove a part and everything attached to it (and its symmetry siblings with their subtrees).
    mutating func remove(_ id: Int) {
        var ids = Set(subtree(id))
        if let g = part(id)?.symmetryGroup {
            for p in parts where p.symmetryGroup == g { ids.formUnion(subtree(p.id)) }
        }
        // removing the root: promote nothing (the craft is cleared)
        parts.removeAll { ids.contains($0.id) }
        pruneActions()
    }

    /// Copy `id` and everything below it; the copy hangs on `parent` with `attach`. Returns the copy's id.
    @discardableResult
    mutating func cloneSubtree(_ id: Int, parent: Int?, attach: CraftAttach, symmetryGroup: Int?) -> Int? {
        guard part(id) != nil else { return nil }
        let ids = subtree(id)
        var map: [Int: Int] = [:]
        for old in ids { map[old] = nextID; nextID += 1 }
        var copies: [CraftPart] = []
        for old in ids {
            guard var p = part(old), let nid = map[old] else { continue }
            p.id = nid
            if old == id {
                p.parent = parent
                p.attach = parent == nil ? .root : attach
                p.symmetryGroup = symmetryGroup
            } else {
                p.parent = p.parent.flatMap { map[$0] }
                p.symmetryGroup = nil
            }
            copies.append(p)
        }
        parts += copies
        return map[id]
    }

    /// `a` turned by `angle` about the parent's +Y axis (symmetry copies).
    static func rotated(_ a: CraftAttach, by angle: Double) -> CraftAttach {
        switch a {
        case .surface(let th, let y): return .surface(theta: th + angle, y: y)
        case .mount(let r, let th): return .mount(radius: r, theta: th + angle)
        case .free(let p, let q):
            let rq = simd_quatd(angle: -angle, axis: DVec3(0, 1, 0))
            return .free(position: simd_act(rq, p), rotation: CraftPose.vec(rq * CraftPose.quat(q)))
        default: return a
        }
    }

    // MARK: layout

    /// Local pose of a part in its parent's frame.
    func localPose(_ p: CraftPart) -> CraftPose {
        let rollQ = simd_quatd(angle: p.roll, axis: DVec3(0, 1, 0))
        guard let pid = p.parent, let par = part(pid) else { return CraftPose(position: .zero, rotation: rollQ) }
        switch p.attach {
        case .root:
            return CraftPose(position: .zero, rotation: rollQ)
        case .stackTop:
            let y: Double = (par.topNode ?? par.topY) - (p.bottomNode ?? p.bottomY)
            return CraftPose(position: DVec3(0, y, 0), rotation: rollQ)
        case .stackBottom:
            let y: Double = (par.bottomNode ?? par.bottomY) - (p.topNode ?? p.topY)
            return CraftPose(position: DVec3(0, y, 0), rotation: rollQ)
        case .surface(let theta, let y):
            let radial = DVec3(cos(theta), 0, sin(theta))
            let yc: Double = min(max(y, par.bottomY), par.topY)
            let face = simd_quatd(angle: -theta, axis: DVec3(0, 1, 0))      // part +X points outward
            if p.kind == .rcs || p.kind.flushMount {
                // flush parts: their own frame starts on the parent's skin (+X outward), at height y
                let pos: DVec3 = radial * par.outerRadius + DVec3(0, yc, 0)
                return CraftPose(position: pos, rotation: face * rollQ)
            }
            if p.kind == .rcsTank && (p.inside ?? false) {
                // inside the parent tank, against its wall: hidden from outside
                let mid: Double = (p.bottomY + p.topY) / 2
                let inR: Double = max(par.radius - p.outerRadius - 0.12, 0)
                return CraftPose(position: radial * inR + DVec3(0, yc - mid, 0), rotation: face * rollQ)
            }
            // anything else stands parallel to the parent, its side touching the parent's skin, centred at y
            let mid: Double = (p.bottomY + p.topY) / 2
            let out: Double = par.outerRadius + p.outerRadius
            let pos: DVec3 = radial * out + DVec3(0, yc - mid, 0)
            return CraftPose(position: pos, rotation: face * rollQ)
        case .mount(let radius, let theta):
            let y: Double = par.mountY ?? par.bottomY
            let pos = DVec3(radius * cos(theta), y, radius * sin(theta))
            return CraftPose(position: pos, rotation: rollQ)
        case .free(let position, let rotation):
            return CraftPose(position: position, rotation: CraftPose.quat(rotation))
        }
    }

    /// Pose of every part in the craft frame (root at the origin).
    func layout() -> [Int: CraftPose] {
        var out: [Int: CraftPose] = [:]
        guard let r = root else { return out }
        out[r.id] = localPose(r)
        var queue = [r.id]
        var i = 0
        while i < queue.count {
            let pid = queue[i]
            i += 1
            guard let pp = out[pid] else { continue }
            for c in parts where c.parent == pid {
                out[c.id] = pp.then(localPose(c))
                queue.append(c.id)
            }
        }
        return out
    }

    /// Craft-frame vertical extent (lowest point, highest point) over all parts.
    func extent(_ poses: [Int: CraftPose]) -> (lo: Double, hi: Double, radius: Double) {
        var lo = Double.greatestFiniteMagnitude, hi = -Double.greatestFiniteMagnitude, rad = 0.0
        for p in parts {
            guard let pose = poses[p.id] else { continue }
            let a: DVec3 = pose.point(DVec3(0, p.bottomY, 0))
            let b: DVec3 = pose.point(DVec3(0, p.topY, 0))
            lo = min(lo, min(a.y, b.y)); hi = max(hi, max(a.y, b.y))
            let rh: Double = simd_length(SIMD2<Double>(pose.position.x, pose.position.z)) + p.outerRadius
            rad = max(rad, rh)
        }
        if lo > hi { return (0, 0, 0) }
        return (lo, hi, rad)
    }

    // MARK: nodes / snapping

    /// Free stack nodes (craft frame), excluding the given parts (the one being dragged and its subtree).
    func openNodes(_ poses: [Int: CraftPose], excluding ex: Set<Int>) -> [CraftNode] {
        var out: [CraftNode] = []
        for p in parts where !ex.contains(p.id) {
            guard let pose = poses[p.id] else { continue }
            let topUsed = p.attach == .stackBottom          // hangs from its parent by its top node
            let bottomUsed = p.attach == .stackTop          // sits on its parent by its bottom node
            if !topUsed, let ty = p.topNode, stackChild(p.id, top: true) == nil || ex.contains(stackChild(p.id, top: true)!.id) {
                out.append(CraftNode(part: p.id, top: true, position: pose.point(DVec3(0, ty, 0)),
                                     direction: pose.vector(DVec3(0, 1, 0)), diameter: p.diameter))
            }
            if !bottomUsed, p.kind != .engine, let by = p.bottomNode, stackChild(p.id, top: false) == nil || ex.contains(stackChild(p.id, top: false)!.id) {
                // a tank with engines on its thrust plane still offers its bottom node (for a decoupler under it)
                out.append(CraftNode(part: p.id, top: false, position: pose.point(DVec3(0, by, 0)),
                                     direction: pose.vector(DVec3(0, -1, 0)), diameter: p.diameter))
            }
        }
        return out
    }

    /// Whether `ancestor` is `id` or one of its ancestors.
    func isAncestor(_ ancestor: Int, of id: Int) -> Bool {
        var cur: Int? = id
        var guardN = 0
        while let c = cur, guardN < 4096 {
            if c == ancestor { return true }
            cur = part(c)?.parent
            guardN += 1
        }
        return false
    }

    /// Re-parent `id` (with its subtree) onto `parent` with `attach`. Fails (false) on a cycle.
    @discardableResult
    mutating func reattach(_ id: Int, to parent: Int?, attach: CraftAttach) -> Bool {
        guard let i = index(id) else { return false }
        if let p = parent, isAncestor(id, of: p) { return false }
        // the root moved under another part: its old children stay with it (subtree moves together)
        parts[i].parent = parent
        parts[i].attach = parent == nil ? .root : attach
        return true
    }

    /// Re-root the tree at `id` (used when the old root is moved onto another part): reverses the parent chain.
    mutating func makeRoot(_ id: Int) {
        guard let start = part(id), start.parent != nil else { return }
        let poses = layout()
        var chain: [Int] = [id]
        var cur = start.parent
        while let c = cur { chain.append(c); cur = part(c)?.parent }
        // walk from the new root up: each former parent becomes a child attached free at its current pose
        for k in 1..<chain.count {
            let child = chain[k], newParent = chain[k - 1]
            guard let ci = index(child), let pp = poses[newParent], let cp = poses[child] else { continue }
            let local = pp.inverse.then(cp)
            parts[ci].parent = newParent
            parts[ci].attach = .free(position: local.position, rotation: CraftPose.vec(local.rotation))
        }
        if let ri = index(id) { parts[ri].parent = nil; parts[ri].attach = .root }
    }

    // MARK: editing helpers

    /// Apply a change to a part and its symmetry siblings.
    mutating func edit(_ id: Int, _ f: (inout CraftPart) -> Void) {
        let g = part(id)?.symmetryGroup
        for i in parts.indices where parts[i].id == id || (g != nil && parts[i].symmetryGroup == g) {
            f(&parts[i])
        }
    }

    /// Resize a part. Stack neighbours that had the same diameter follow (a uniform stack stays uniform).
    mutating func resize(_ id: Int, height: Double? = nil, diameter: Double? = nil) {
        guard let p = part(id) else { return }
        if let h = height {
            let hh: Double = min(max(h, 0.3), 90)
            edit(id) { $0.height = hh }
        }
        if let d = diameter {
            let dd: Double = min(max(d, 0.6), 15)
            let old = p.diameter
            var visited = Set<Int>()
            var stack = [id]
            while let cur = stack.popLast() {
                if visited.contains(cur) { continue }
                visited.insert(cur)
                edit(cur) { $0.diameter = dd }
                guard let cp = part(cur) else { continue }
                var neighbours: [CraftPart] = []
                if let par = cp.parent.flatMap({ part($0) }), cp.attach == .stackTop || cp.attach == .stackBottom { neighbours.append(par) }
                for c in children(cur) where c.attach == .stackTop || c.attach == .stackBottom { neighbours.append(c) }
                for n in neighbours where n.kind.resizableDiameter && abs(n.diameter - old) < 0.01 && !visited.contains(n.id) {
                    stack.append(n.id)
                }
            }
        }
    }

    // MARK: stages

    /// Stage of each part: cut the tree at the edge ABOVE every decoupler / interstage (the separator stays with the
    /// stage below it). Returns groups ordered bottom first.
    func stageGroups(_ poses: [Int: CraftPose]) -> [[Int]] {
        guard !parts.isEmpty else { return [] }
        // union-find over tree edges that are not cut
        var parentOf: [Int: Int] = [:]
        for p in parts { parentOf[p.id] = p.id }
        func find(_ x: Int) -> Int {
            var r = x
            while let n = parentOf[r], n != r { r = n }
            return r
        }
        for p in parts {
            guard let pid = p.parent, let par = part(pid) else { continue }
            // cut above a separator: a part stacked on top of a decoupler / interstage starts the next stage up,
            // and a separator hung under a part (built top-down) belongs to the stage below it
            if par.kind.separates && p.attach == .stackTop { continue }
            if p.kind.separates && p.attach == .stackBottom { continue }
            let a = find(p.id), b = find(pid)
            if a != b { parentOf[a] = b }
        }
        var groups: [Int: [Int]] = [:]
        for p in parts { groups[find(p.id), default: []].append(p.id) }
        func minY(_ g: [Int]) -> Double {
            var m = Double.greatestFiniteMagnitude
            for id in g {
                guard let p = part(id), let pose = poses[id] else { continue }
                m = min(m, pose.point(DVec3(0, p.bottomY, 0)).y)
            }
            return m
        }
        return groups.values.sorted { minY($0) < minY($1) }
    }

    func stats() -> CraftStats {
        var s = CraftStats()
        let poses = layout()
        let ext = extent(poses)
        s.height = ext.hi - ext.lo
        s.maxDiameter = 2 * ext.radius
        for p in parts {
            s.dryMass += p.dryMass + p.gasMass                 // RCS gas counts with the dry mass (not burnt by the engines)
            s.propellant += p.propellantMass
        }
        s.totalMass = s.dryMass + s.propellant
        let groups = stageGroups(poses)
        var above = s.totalMass
        for (k, g) in groups.enumerated() {
            var dry = 0.0, prop = 0.0, fSL = 0.0, fVac = 0.0, mdotSL = 0.0, mdotVac = 0.0
            var engines: [Int] = []
            var type: Propellant? = nil
            var lo = Double.greatestFiniteMagnitude, hi = -Double.greatestFiniteMagnitude
            for id in g {
                guard let p = part(id) else { continue }
                dry += p.dryMass + p.gasMass
                prop += p.propellantMass
                if p.kind == .tank { type = type ?? p.propellant }
                if let pose = poses[id] {
                    lo = min(lo, pose.point(DVec3(0, p.bottomY, 0)).y)
                    hi = max(hi, pose.point(DVec3(0, p.topY, 0)).y)
                }
                if p.kind == .engine, let e = p.engine {
                    engines.append(id)
                    let sl = e.performance(ambient: Atmosphere.p0)
                    let vac = e.performance(ambient: 0)
                    fSL += sl.thrust; fVac += vac.thrust
                    mdotSL += sl.thrust / (sl.isp * Atmosphere.g0)
                    mdotVac += vac.thrust / (vac.isp * Atmosphere.g0)
                }
            }
            let m0 = above
            let ispSL: Double = mdotSL > 0 ? fSL / (mdotSL * Atmosphere.g0) : 0
            let ispVac: Double = mdotVac > 0 ? fVac / (mdotVac * Atmosphere.g0) : 0
            let burnable: Double = engines.isEmpty ? 0 : prop
            let m1: Double = m0 - burnable
            let isp: Double = k == 0 ? 0.5 * (ispSL + ispVac) : ispVac
            let dv: Double = (m1 > 0 && m0 > m1) ? isp * Atmosphere.g0 * log(m0 / m1) : 0
            let thrust: Double = k == 0 ? fSL : fVac
            let twr: Double = m0 > 0 ? thrust / (m0 * Atmosphere.g0) : 0
            let burn: Double = mdotVac > 0 ? burnable / mdotVac : 0
            s.stages.append(CraftStage(index: k, parts: g, engines: engines, dryMass: dry, propellant: prop, massAtIgnition: m0,
                                       thrustSL: fSL, thrustVac: fVac, ispSL: ispSL, ispVac: ispVac, deltaV: dv, twr: twr,
                                       burnTime: burn, propellantType: type, bottomY: lo, topY: hi))
            above -= dry + prop
        }
        return s
    }

    /// The stage (group) a part belongs to.
    func stageOf(_ id: Int) -> [Int] {
        let groups = stageGroups(layout())
        return groups.first { $0.contains(id) } ?? [id]
    }

    // MARK: engine fuel rule

    /// Tap an engine → pick a fuel: the engine (and every engine sharing its tanks) becomes that family's engine of
    /// the same role, and every tank feeding it (all tanks in its stage, i.e. connected without crossing a
    /// decoupler) switches to that propellant; their oxidiser / fuel split follows the new mixture ratio.
    mutating func setPropellant(_ p: Propellant, forStageOf id: Int) {
        let stage = Set(stageOf(id))
        for i in parts.indices where stage.contains(parts[i].id) {
            switch parts[i].kind {
            case .tank: parts[i].propellant = p
            case .engine: parts[i].engine = parts[i].engine?.switched(to: p); parts[i].propellant = p
            default: break
            }
        }
    }

    /// Engines in the part's stage that burn a different propellant than its tanks (should be none).
    func mismatch(stageOf id: Int) -> Bool {
        let stage = stageOf(id)
        var types = Set<Propellant>()
        for pid in stage {
            guard let p = part(pid) else { continue }
            if p.kind == .tank { types.insert(p.propellant) }
            if p.kind == .engine, let e = p.engine { types.insert(e.propellant) }
        }
        return types.count > 1
    }

    // MARK: presets

    /// TSR ("The Stainless Rocket") rebuilt from builder parts: Ø5.8 m stainless booster with 9 Raptor 3, interstage,
    /// upper stage with an RVac, 4 RCS pods per stage, 5 t payload under a 13 m fairing.
    static func tsr() -> Craft {
        var c = Craft(name: "TSR")
        let A = StackAssembly.self
        let bH: Double = (A.boosterLOXHeight + A.boosterCH4Height) / 0.9 * 0.97
        let uH: Double = (A.upperLOXHeight + A.upperCH4Height) / 0.9 * 0.97
        let booster = c.add(CraftPart(id: 0, kind: .tank, diameter: 5.8, height: bH, aftSkirt: A.boosterSkirt, propellant: .methalox))
        let sym = c.nextSymmetry; c.nextSymmetry += 1
        c.add(CraftPart(id: 0, kind: .engine, parent: booster, attach: .mount(radius: 0, theta: 0), engine: .raptor3))
        for k in 0..<8 {
            let th: Double = Double(k) * Double.pi / 4
            c.add(CraftPart(id: 0, kind: .engine, parent: booster, attach: .mount(radius: A.ringRadius, theta: th), engine: .raptor3,
                            symmetryGroup: sym))
        }
        let rs = c.nextSymmetry; c.nextSymmetry += 1
        for k in 0..<4 {
            let th: Double = Double.pi / 4 + Double(k) * Double.pi / 2
            c.add(CraftPart(id: 0, kind: .rcs, parent: booster, attach: .surface(theta: th, y: A.boosterSkirt + bH - 1.5),
                            diameter: 0.7, height: 0.9, symmetryGroup: rs))
        }
        // the booster's RCS gas: one N₂ COPV on the skin between two RCS pods, below them (RCSGas: Ø1.0 × 1.6 m, ≈ 300 kg)
        c.add(CraftPart(id: 0, kind: .rcsTank, parent: booster, attach: .surface(theta: 0, y: A.boosterSkirt + bH - 4.0),
                        diameter: RCSGas.defaultDiameter, height: RCSGas.defaultLength))
        let inter = c.add(CraftPart(id: 0, kind: .interstage, parent: booster, attach: .stackTop, diameter: 5.8, height: A.interstageHeight))
        let upper = c.add(CraftPart(id: 0, kind: .tank, parent: inter, attach: .stackTop, diameter: 5.8, height: uH,
                                    aftSkirt: A.upperSkirt, forwardSkirt: A.forwardSkirt, propellant: .methalox))
        c.add(CraftPart(id: 0, kind: .engine, parent: upper, attach: .mount(radius: 0, theta: 0), engine: .raptor3Vac))
        let us = c.nextSymmetry; c.nextSymmetry += 1
        for k in 0..<4 {
            let th: Double = Double.pi / 4 + Double(k) * Double.pi / 2
            c.add(CraftPart(id: 0, kind: .rcs, parent: upper, attach: .surface(theta: th, y: A.upperSkirt + uH + 0.9),
                            diameter: 0.7, height: 0.9, symmetryGroup: us))
        }
        c.add(CraftPart(id: 0, kind: .rcsTank, parent: upper, attach: .surface(theta: 0, y: A.upperSkirt + uH - 1.6),
                        diameter: RCSGas.defaultDiameter, height: RCSGas.defaultLength))
        let fairing = c.add(CraftPart(id: 0, kind: .fairing, parent: upper, attach: .stackTop, diameter: 5.8, height: A.fairingLength))
        c.add(CraftPart(id: 0, kind: .payload, parent: fairing, attach: .stackTop, diameter: 2.0, height: 2.4, payloadMass: A.payloadMass))
        return c
    }

    /// Default parts as the tray creates them (realistic starting sizes).
    static func template(_ kind: CraftPartKind, engine: EngineModel = .raptor3, propellant: Propellant = .methalox) -> CraftPart {
        switch kind {
        case .tank: return CraftPart(id: 0, kind: .tank, diameter: 5.8, height: 12, aftSkirt: 0, propellant: propellant)
        case .engine: return CraftPart(id: 0, kind: .engine, diameter: engine.def.exitDiameterM, height: engine.def.heightM,
                                       propellant: engine.propellant, engine: engine)
        case .noseCone: return CraftPart(id: 0, kind: .noseCone, diameter: 5.8, height: 9)
        case .fairing: return CraftPart(id: 0, kind: .fairing, diameter: 5.8, height: 13)
        case .payload: return CraftPart(id: 0, kind: .payload, diameter: 2.0, height: 2.4, payloadMass: 5_000)
        case .decoupler: return CraftPart(id: 0, kind: .decoupler, diameter: 5.8, height: 0.6)
        case .interstage: return CraftPart(id: 0, kind: .interstage, diameter: 5.8, height: 6.5)
        case .rcs: return CraftPart(id: 0, kind: .rcs, diameter: 0.7, height: 0.9)
        case .rcsTank: return CraftPart(id: 0, kind: .rcsTank, diameter: RCSGas.defaultDiameter, height: RCSGas.defaultLength)
        default: return CraftPart.libraryTemplate(kind)
        }
    }
}

// MARK: storage → Physics/CraftLibrary.swift (saved crafts, built-in presets, the autosaved working craft)
