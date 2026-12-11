// EngineSpec.swift — THE engine performance model (physics round, propulsion slice). One value per engine type:
// nozzle geometry (throat / exit area, expansion ratio, γ, c*), chamber pressure, mixture ratio, throttle range,
// start / shutdown profile by engine cycle, gimbal range / rate. Thrust and Isp are functions of chamber pressure
// (throttle) and ambient pressure:
//     F(pa) = F_vac(pc) − pa · A_exit          (attached flow, ideal quasi-1D nozzle)
//     ṁ     = pc · A_t / c*  =  F / (Isp · g0)
// so at full throttle Isp(pa) = Isp_vac − (Isp_vac − Isp_SL) · pa / p0 — the sea-level ↔ vacuum interpolation in
// ambient pressure, exact for this nozzle. Over-expanded bells separate where the wall pressure has fallen to
// p_sep = 0.667·pa·(pc/pa)^−0.2 (Kalt & Badal; Summerfield's 0.4·pa is the conservative bound and would wrongly
// separate an RS-25 at sea level): the nozzle then acts as one cut at that area ratio (thrust of the truncated
// nozzle; the separated skirt sits at ~ambient and adds nothing). A vacuum bell throttled at sea level loses its
// pressure deficit instead of being sucked backwards, and `separation` tells the plume.
// Calibrated to published figures per engine type (EngineSpec.published): thrust at its reference + vacuum Isp.
// RaptorSim (stand, TV-1, every flight engine) evaluates this; EngineModel (builder stats) reads the same numbers.
// Depends on: PartDefinition, NozzleFlow, Atmosphere (p0). Foundation + simd only.

import Foundation
import simd

/// Turbomachinery cycle: sets the start sequence timing, shutdown tail-off and throttle slew.
enum EngineCycle: String, Codable {
    case fullFlowStaged      // Raptor: two preburners, gas-gas main injection
    case stagedCombustion    // RS-25: fuel-rich preburners
    case gasGenerator        // Merlin, J-2X: open cycle, TEA-TEB / spark start
    case solid               // solid rocket motor: lights once, burns to burnout, no throttle / shutdown
}

/// Start / shutdown timing of a cycle (seconds). RaptorSim's state machine runs these phases in order:
/// chill-down → spin start → preburner (or gas-generator) ignition → main-chamber ignition → ramp → mainstage.
struct EngineStartProfile: Equatable {
    var chill: Double = 4.0              // chill-down (fastStart: chillFast)
    var chillFast: Double = 1.2
    var spin: Double = 0.9               // turbopump spin start
    var preburner: Double = 0.6          // preburner / gas-generator light
    var mainIgnition: Double = 0.25      // main-chamber light (torch / TEA-TEB / spark)
    var ramp: Double = 1.4               // ramp to the commanded throttle (smoothstep)
    var rampHold: Double = 1.45          // time in ramp before mainstage is declared
    var shutdownTau: Double = 0.12       // chamber-pressure tail-off after the main valves close
    var shutdownTime: Double = 0.9       // then purge
    var purgeTime: Double = 4.0
    var throttleSlew: Double = 0.5       // main-valve slew, fraction of full throttle per second

    /// Raptor (full-flow staged combustion): the stand-approved timings (build 187).
    static let fullFlow = EngineStartProfile()
}

/// One operating point of an engine: what the nozzle produces at a chamber pressure and ambient pressure.
struct EnginePoint {
    var thrust: Double = 0               // N, along the nozzle axis
    var massFlow: Double = 0             // kg/s
    var exitVelocity: Double = 0         // m/s, momentum (effective jet speed without the pressure term)
    var exitPressure: Double = 0         // Pa, attached-flow nozzle exit static pressure
    var isp: Double = 0                  // s, thrust / (ṁ g0)
    var separation: Double = 0           // 0 attached … 1: share of the bell's exit area the flow has left
}

/// Published performance an engine type is calibrated to (sources in EngineSpec.published).
struct PublishedFigures {
    enum Reference { case seaLevel, vacuum }
    var reference: Reference             // which thrust is published (sizes the throat)
    var thrust: Double                   // N at the reference
    var ispVac: Double                   // s (sets the c* efficiency)
    var ispSL: Double? = nil             // s, published sea-level Isp when there is one (checked, not imposed)
    var thrustOther: Double? = nil       // N, the other published thrust (checked, not imposed)
    var source: String
}

/// Solid-motor grain: propellant load and the chamber-pressure trace over the burn (fraction of the grain burned →
/// Pc / Pc100), e.g. a neutral star grain or a Shuttle-style max-Q bucket.
struct SolidGrain {
    var propellant: Double               // kg
    var trace: [(Double, Double)]        // (burned fraction, Pc / Pc100)
    func pcFraction(burned f: Double) -> Double {
        if f <= trace[0].0 { return trace[0].1 }
        for i in 1..<trace.count where f <= trace[i].0 {
            let (x0, y0) = trace[i - 1], (x1, y1) = trace[i]
            let t: Double = (f - x0) / max(x1 - x0, 1e-9)
            return y0 + (y1 - y0) * t
        }
        return trace[trace.count - 1].1
    }
}

/// Performance + operating parameters of one engine type. Value type, built once per engine.
struct EngineSpec {
    let def: PartDefinition
    let cycle: EngineCycle
    let profile: EngineStartProfile
    // nozzle (ideal quasi-1D, calorically perfect gas)
    let gamma: Double
    let eps: Double                      // exit / throat area ratio
    let exitMach: Double
    let peOverPc: Double                 // exit static / chamber pressure
    let cfm: Double                      // momentum thrust coefficient
    let throatArea: Double               // m²: sized so 100 % at sea level gives def.thrustSeaLevelN
    let exitArea: Double                 // m²
    let pc100: Double                    // Pa, chamber pressure at 100 %
    let cStar: Double                    // m/s, characteristic velocity (efficiency folded in)
    let figures: PublishedFigures?
    let grain: SolidGrain?               // solid motors
    /// Kalt–Badal separation pressure ratio p_sep / pa at a chamber / ambient pressure ratio.
    static func separationRatio(pcOverPa r: Double) -> Double { 0.667 * pow(max(r, 1), -0.2) }

    /// Thrust coefficient F / (pc·At) of the nozzle at chamber pressure pc and ambient pa, and the separated share of
    /// the bell. Attached: Cf = Cf_m + (pe − pa)/pc · ε. Separated (pe < p_sep): the nozzle cut at the area ratio
    /// where the isentropic pressure is p_sep. `combustion` < 1 scales the momentum part during the light-up.
    static func thrustCoefficient(pc: Double, pa: Double, gamma: Double, eps: Double, peOverPc: Double, cfm: Double,
                                  combustion: Double) -> (cf: Double, separation: Double) {
        guard pc > 0 else { return (0, 0) }
        let c: Double = max(combustion, 0.35)
        let pe: Double = pc * peOverPc
        let ps: Double = pa > 0 ? EngineSpec.separationRatio(pcOverPa: pc / pa) * pa : 0
        if pe < ps {
            let r: Double = max(pc / ps, 2.0)                                  // keep the jet supersonic
            let ms: Double = NozzleFlow.machFromPressureRatio(p0OverP: r, gamma: gamma)
            let epsS: Double = min(NozzleFlow.areaRatio(mach: ms, gamma: gamma), eps)
            let cfs: Double = NozzleFlow.momentumThrustCoefficient(peOverPc: 1 / r, gamma: gamma)
            let pTerm: Double = (1 / r - pa / pc) * epsS
            return (cfs * c + pTerm, 1 - epsS / eps)
        }
        let pTerm: Double = (peOverPc - pa / pc) * eps
        return (cfm * c + pTerm, 0)
    }
    let g0 = 9.80665

    init(def: PartDefinition, cycle: EngineCycle = .fullFlowStaged, profile: EngineStartProfile = .fullFlow,
         figures: PublishedFigures? = nil, grain: SolidGrain? = nil) {
        self.def = def
        self.cycle = cycle
        self.profile = profile
        self.figures = figures
        self.grain = grain
        gamma = def.gamma
        eps = def.expansionRatio
        exitMach = NozzleFlow.supersonicMach(areaRatio: eps, gamma: gamma)
        peOverPc = NozzleFlow.pressureRatio(mach: exitMach, gamma: gamma)
        pc100 = def.chamberPressureBar * 1e5
        let cfm0 = NozzleFlow.momentumThrustCoefficient(peOverPc: peOverPc, gamma: def.gamma)
        cfm = cfm0
        let cfSL: Double = cfm0 + (peOverPc - Atmosphere.p0 / pc100) * def.expansionRatio
        let cfVac: Double = cfm0 + peOverPc * def.expansionRatio
        if let f = figures {
            // published figures: the throat from the published thrust at its reference pressure (through the same
            // nozzle model, separation included), c* from the published vacuum Isp (Isp_vac·g0 = c*·Cf_vac);
            // everything else (sea-level Isp, the other thrust, the curve between) follows from the nozzle.
            let cfRef = EngineSpec.thrustCoefficient(pc: pc100, pa: Atmosphere.p0, gamma: gamma, eps: eps, peOverPc: peOverPc,
                                                     cfm: cfm0, combustion: 1).cf
            let cf: Double = f.reference == .seaLevel ? cfRef : cfVac
            throatArea = f.thrust / (cf * pc100)
            cStar = f.ispVac * 9.80665 / cfVac
        } else {
            // Size the throat so 100 % throttle at sea level gives the def's rating with the ideal
            // thrust coefficient for this ε and γ (absorbs real-gas / efficiency effects into Aₜ).
            throatArea = def.thrustSeaLevelN / (cfSL * pc100)
            cStar = def.cStar
        }
        exitArea = throatArea * def.expansionRatio
    }

    var mixtureRatio: Double { def.mixtureRatio }
    var minThrottle: Double { def.minThrottle }
    var maxGimbalDeg: Double { def.maxGimbalDeg }
    var gimbalRateDegS: Double { def.gimbalRateDegS }
    var exitRadius: Double { sqrt(exitArea / .pi) }

    /// Nozzle performance at chamber-pressure fraction `pcFrac` (Pc / Pc100) and ambient pressure `pa` (Pa).
    /// `combustion` < 1 during the light-up (the jet is not yet at full energy).
    func point(pcFrac: Double, combustion: Double, ambient pa: Double) -> EnginePoint {
        var o = EnginePoint()
        let pc = pcFrac * pc100
        o.exitPressure = pc * peOverPc
        let flowing = pcFrac > 0.005
        o.massFlow = flowing ? pc * throatArea / cStar : 0
        o.exitVelocity = flowing ? cfm * cStar * max(combustion, 0.35) : 0
        if flowing {
            // The flow separates where the wall pressure has fallen to p_sep; downstream of that the separated skirt
            // sits near ambient, so the nozzle works as one cut at the separation area ratio (thrustCoefficient).
            let k = EngineSpec.thrustCoefficient(pc: pc, pa: pa, gamma: gamma, eps: eps, peOverPc: peOverPc, cfm: cfm,
                                                 combustion: combustion)
            let f: Double = k.cf * pc * throatArea
            o.thrust = max(0, f)
            o.separation = k.separation
        }
        o.isp = o.massFlow > 1 ? o.thrust / (o.massFlow * g0) : 0
        return o
    }

    /// Full-throttle thrust / Isp at an ambient pressure.
    func fullThrottle(ambient pa: Double) -> EnginePoint { point(pcFrac: 1, combustion: 1, ambient: pa) }
    var vacuumThrust: Double { fullThrottle(ambient: 0).thrust }
    var seaLevelThrust: Double { fullThrottle(ambient: Atmosphere.p0).thrust }
    var vacuumIsp: Double { fullThrottle(ambient: 0).isp }
    var seaLevelIsp: Double { fullThrottle(ambient: Atmosphere.p0).isp }
    /// Vacuum effective exhaust velocity (guidance): c* · (Cf_m + pe/pc · ε).
    var vacuumExhaustVelocity: Double { cStar * (cfm + peOverPc * eps) }
}

extension EngineStartProfile {
    /// RS-25-style staged combustion (hydrolox): ~5 s start to mainstage, slow tail-off.
    static let stagedCombustion = EngineStartProfile(spin: 1.2, preburner: 1.0, mainIgnition: 0.4, ramp: 2.6, rampHold: 2.7,
                                                     shutdownTau: 0.35, shutdownTime: 2.0, purgeTime: 4.0, throttleSlew: 0.3)
    /// Merlin-style gas generator (kerolox): TEA-TEB light, ~1.5 s to mainstage, quick throttling.
    static let gasGenerator = EngineStartProfile(spin: 0.4, preburner: 0.3, mainIgnition: 0.15, ramp: 0.6, rampHold: 0.65,
                                                 shutdownTau: 0.1, shutdownTime: 0.6, purgeTime: 3.0, throttleSlew: 1.0)
    /// J-2X-style hydrolox gas generator (upper stage): spark start, slower ramp.
    static let hydroloxGG = EngineStartProfile(spin: 1.0, preburner: 0.8, mainIgnition: 0.3, ramp: 2.0, rampHold: 2.1,
                                               shutdownTau: 0.3, shutdownTime: 1.5, purgeTime: 4.0, throttleSlew: 0.3)
    /// Solid motor: igniter fires, the grain lights and pressurises in a few hundred ms; nothing else.
    static let solid = EngineStartProfile(chill: 0, chillFast: 0, spin: 0, preburner: 0, mainIgnition: 0.12, ramp: 0.3,
                                          rampHold: 0.35, shutdownTau: 0.5, shutdownTime: 3.0, purgeTime: 2.0, throttleSlew: 0)
    /// Oxidiser-rich staged combustion (Halberd, Corvid): long chill of the LOX side, hot ox-rich preburner, ~3 s
    /// to mainstage, a firm cut-off.
    static let orsc = EngineStartProfile(chill: 5.0, chillFast: 1.5, spin: 1.0, preburner: 0.8, mainIgnition: 0.3, ramp: 1.8,
                                         rampHold: 1.85, shutdownTau: 0.15, shutdownTime: 1.0, purgeTime: 4.0, throttleSlew: 0.5)
    /// Expander cycle (Ember): no preburner, the hydrogen warmed in the chamber jacket bootstraps the turbine; slow,
    /// soft start and a long hydrogen-rich tail.
    static let expander = EngineStartProfile(chill: 6.0, chillFast: 2.0, spin: 1.6, preburner: 0.0, mainIgnition: 0.35, ramp: 2.2,
                                             rampHold: 2.3, shutdownTau: 0.4, shutdownTime: 1.8, purgeTime: 5.0, throttleSlew: 0.2)
    /// Big gas-generator boosters (Granite, Colossus): heavy turbopumps take seconds to spin up; the main chamber lights
    /// fuel-rich (a bright orange flash) before the ramp.
    static let heavyGG = EngineStartProfile(chill: 4.0, chillFast: 1.2, spin: 1.6, preburner: 0.7, mainIgnition: 0.35, ramp: 1.6,
                                            rampHold: 1.7, shutdownTau: 0.25, shutdownTime: 1.4, purgeTime: 4.0, throttleSlew: 0.3)
    /// Electric pumps (Pixie): battery-driven motors reach speed almost at once, very quick start and stop.
    static let electricPump = EngineStartProfile(chill: 2.0, chillFast: 0.6, spin: 0.2, preburner: 0.0, mainIgnition: 0.12, ramp: 0.35,
                                                 rampHold: 0.4, shutdownTau: 0.06, shutdownTime: 0.4, purgeTime: 2.0, throttleSlew: 1.5)
}

extension EngineSpec {
    /// Published figures per engine id (the builder's EngineModel defs and the TSR's engines).
    static let published: [String: PublishedFigures] = [
        // SpaceX, Aug 2024: Raptor 3 (sea level) 280 tf, Isp 350 s (vacuum Isp of the sea-level engine); 1,525 kg.
        // x.com/SpaceX/status/1819772716339339664 · the May 2026 Starship V3 update rates flight engines at 250 tf
        // (spacex.com/updates/starship-v3): that is this engine at ~89 % throttle.
        "raptor3": PublishedFigures(reference: .seaLevel, thrust: 280 * 9_806.65, ispVac: 350,
                                    source: "SpaceX Aug 2024: 280 tf SL, 350 s"),
        // RVac 3: 306 tf vacuum (SpaceX Apr 2024 presentation), Isp ≈ 380 s (SpaceX's long-standing RVac target).
        "raptor3vac": PublishedFigures(reference: .vacuum, thrust: 306 * 9_806.65, ispVac: 380,
                                       source: "SpaceX Apr 2024: 306 tf vac, ~380 s"),
        // Kerolox / hydrolox: the published figures the builder's EngineModel already quotes (Craft.swift).
        // Merlin 1D (Falcon 9 Block 5): 845 kN SL / 914 kN vac, Isp 282 / 311 s.
        "merlin1d": PublishedFigures(reference: .seaLevel, thrust: 845_000, ispVac: 311, ispSL: 282, thrustOther: 914_000,
                                     source: "Merlin 1D figures as in EngineModel (Craft.swift): 845 / 914 kN, 282 / 311 s"),
        // Merlin Vacuum: 981 kN, Isp 348 s.
        "merlinvac": PublishedFigures(reference: .vacuum, thrust: 981_000, ispVac: 348, source: "MVac figures as in EngineModel: 981 kN, 348 s"),
        // RS-25 (SLS): 1,860 kN SL / 2,279 kN vac at 109 %, Isp 366 / 452 s.
        "rs25": PublishedFigures(reference: .seaLevel, thrust: 1_860_000, ispVac: 452, ispSL: 366, thrustOther: 2_279_000,
                                 source: "RS-25 figures as in EngineModel: 1,860 / 2,279 kN, 366 / 452 s"),
        // J-2X: 1,310 kN vac, Isp 448 s.
        "j2x": PublishedFigures(reference: .vacuum, thrust: 1_310_000, ispVac: 448, source: "J-2X figures as in EngineModel: 1,310 kN vac, 448 s"),
        // Parts-library engines: the public figures of the engines that inspired them (rounded).
        // BE-4: ~2,450 kN SL, Pc ~134 bar; Isp ~310 / ~339 s (estimates, Blue Origin publishes thrust only).
        "halberd": PublishedFigures(reference: .seaLevel, thrust: 2_450_000, ispVac: 339, ispSL: 310,
                                    source: "BE-4-class: 2,450 kN SL, ~310 / ~339 s (estimated Isp)"),
        // Archimedes: 733 kN SL, Isp ~328 s vac (Rocket Lab).
        "corvid": PublishedFigures(reference: .seaLevel, thrust: 733_000, ispVac: 328, ispSL: 303,
                                   source: "Archimedes-class: 733 kN SL, ~303 / 328 s"),
        // BE-3U: 710 kN vac, Isp ~445 s.
        "lumenvac": PublishedFigures(reference: .vacuum, thrust: 710_000, ispVac: 445, source: "BE-3U-class: 710 kN vac, ~445 s"),
        // RL10C-X / B-2: ~110 kN vac, Isp ~465 s.
        "ember": PublishedFigures(reference: .vacuum, thrust: 110_000, ispVac: 465, source: "RL10B-2-class: 110 kN vac, 465 s"),
        // RS-68A: 3,137 kN SL / 3,560 kN vac, Isp 362 / 412 s.
        "granite": PublishedFigures(reference: .seaLevel, thrust: 3_137_000, ispVac: 412, ispSL: 362, thrustOther: 3_560_000,
                                    source: "RS-68A-class: 3,137 / 3,560 kN, 362 / 412 s"),
        // F-1 (uprated): 6,770 kN SL / 7,770 kN vac, Isp 263 / 304 s.
        "colossus": PublishedFigures(reference: .seaLevel, thrust: 6_770_000, ispVac: 304, ispSL: 263, thrustOther: 7_770_000,
                                     source: "F-1-class: 6,770 / 7,770 kN, 263 / 304 s"),
        // Rutherford: 24.9 kN SL, Isp 311 s SL (Rocket Lab); vacuum version 25.8 kN, 343 s.
        "pixie": PublishedFigures(reference: .seaLevel, thrust: 24_900, ispVac: 330, ispSL: 311,
                                  source: "Rutherford-class: 24.9 kN SL, 311 s SL"),
        "pixievac": PublishedFigures(reference: .vacuum, thrust: 25_800, ispVac: 343, source: "Rutherford Vac-class: 25.8 kN, 343 s"),
    ]

    /// Cycle + start profile of an engine id.
    static func cycle(of id: String) -> (EngineCycle, EngineStartProfile) {
        switch id {
        case "raptor3", "raptor3vac": return (.fullFlowStaged, .fullFlow)
        case "merlin1d", "merlinvac": return (.gasGenerator, .gasGenerator)
        case "rs25": return (.stagedCombustion, .stagedCombustion)
        case "j2x": return (.gasGenerator, .hydroloxGG)
        case "halberd", "corvid": return (.stagedCombustion, .orsc)
        case "lumenvac": return (.gasGenerator, .hydroloxGG)       // tap-off: gas taken from the chamber, behaves like a GG
        case "ember": return (.gasGenerator, .expander)
        case "granite", "colossus": return (.gasGenerator, .heavyGG)
        case "pixie", "pixievac": return (.gasGenerator, .electricPump)
        case "srb": return (.solid, .solid)
        default: return (.fullFlowStaged, .fullFlow)
        }
    }

    /// The shared spec of an engine type, keyed by its part definition: cycle / start profile and published figures
    /// by id; an unknown id (a custom parts.json entry) flies its def as written. Cached per id (built once).
    static func of(def: PartDefinition) -> EngineSpec {
        if let s = cache.get(def) { return s }
        let (c, p) = cycle(of: def.id)
        let s = def.id == "srb" ? EngineSpec.solidBooster
            : EngineSpec(def: def, cycle: c, profile: p, figures: published[def.id])
        cache.put(def, s)
        return s
    }

    private static let cache = SpecCache()

    // MARK: solid motor

    /// Generic APCP strap-on booster (not a specific real motor): 1.25 MN sea level, Isp ≈ 251 / 276 s,
    /// Pc 65 bar, ε 10, 55 t of propellant over ~105 s with a max-Q thrust bucket; cannot throttle or shut down.
    static let solidBoosterDef = PartDefinition(
        id: "srb", name: "Solid booster", category: "engine", mesh: "srb", massKg: 6_500, heightM: 2.4,
        exitDiameterM: 1.6, chamberPressureBar: 65, thrustSeaLevelN: 1_250_000, expansionRatio: 10, gamma: 1.18,
        cStar: 1_540, mixtureRatio: 0, minThrottle: 1.0, maxGimbalDeg: 5, gimbalRateDegS: 10,
        oxPumpRPM: 0, fuelPumpRPM: 0, pickRadius: 0.9,
        description: "Generic APCP solid rocket motor: lights once, burns to burnout.")
    static let solidBooster = EngineSpec(
        def: solidBoosterDef, cycle: .solid, profile: .solid, figures: nil,
        grain: SolidGrain(propellant: 55_000, trace: [(0, 1.0), (0.25, 1.05), (0.4, 0.78), (0.55, 0.78), (0.7, 1.0), (0.92, 0.95), (1.0, 0.6)]))
}

/// Thread-safe-enough cache for EngineSpec.of (built from the main thread / the sim thread; values are immutable).
final class SpecCache: @unchecked Sendable {
    private var specs: [String: (PartDefinition, EngineSpec)] = [:]
    private let lock = NSLock()
    func get(_ d: PartDefinition) -> EngineSpec? {
        lock.lock(); defer { lock.unlock() }
        if let (def, s) = specs[d.id], def == d { return s }
        return nil
    }
    func put(_ d: PartDefinition, _ s: EngineSpec) {
        lock.lock(); defer { lock.unlock() }
        specs[d.id] = (d, s)
    }
}
