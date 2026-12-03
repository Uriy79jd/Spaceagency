// EngineSpec.swift — THE engine performance model (physics round, propulsion slice). One value per engine type:
// nozzle geometry (throat / exit area, expansion ratio, γ, c*), chamber pressure, mixture ratio, throttle range,
// start / shutdown profile by engine cycle, gimbal range / rate. Thrust and Isp are functions of chamber pressure
// (throttle) and ambient pressure:
//     F(pa) = F_vac(pc) − pa · A_exit          (attached flow, ideal quasi-1D nozzle)
//     ṁ     = pc · A_t / c*  =  F / (Isp · g0)
// so at full throttle Isp(pa) = Isp_vac − (Isp_vac − Isp_SL) · pa / p0 — the sea-level ↔ vacuum interpolation in
// ambient pressure, exact for this nozzle. Over-expanded bells separate (Summerfield, pe < 0.4 pa): EnginePoint.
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
    let g0 = 9.80665

    init(def: PartDefinition, cycle: EngineCycle = .fullFlowStaged, profile: EngineStartProfile = .fullFlow) {
        self.def = def
        self.cycle = cycle
        self.profile = profile
        gamma = def.gamma
        eps = def.expansionRatio
        exitMach = NozzleFlow.supersonicMach(areaRatio: eps, gamma: gamma)
        peOverPc = NozzleFlow.pressureRatio(mach: exitMach, gamma: gamma)
        pc100 = def.chamberPressureBar * 1e5
        cStar = def.cStar
        // Size the throat so 100 % throttle at sea level gives the published thrust with the ideal
        // thrust coefficient for this ε and γ (absorbs real-gas / efficiency effects into Aₜ).
        let cfm0 = NozzleFlow.momentumThrustCoefficient(peOverPc: peOverPc, gamma: def.gamma)
        cfm = cfm0
        let cfSL = cfm0 + (peOverPc - Atmosphere.p0 / pc100) * def.expansionRatio
        throatArea = def.thrustSeaLevelN / (cfSL * pc100)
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
        let momentum = o.massFlow * o.exitVelocity
        var f = momentum + (o.exitPressure - pa) * exitArea
        // Summerfield criterion: below pe ≈ 0.4 pa the flow separates from the wall and the
        // pressure deficit no longer acts on the whole exit area.
        if o.exitPressure < 0.4 * pa {
            f = max(f, momentum * 0.72)
        }
        o.thrust = flowing ? max(0, f) : 0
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

extension EngineSpec {
    /// The shared spec of an engine type, keyed by its part definition (id → cycle / start profile).
    static func of(def: PartDefinition) -> EngineSpec {
        EngineSpec(def: def, cycle: .fullFlowStaged, profile: .fullFlow)
    }
}
