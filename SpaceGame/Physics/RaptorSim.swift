import Foundation
import simd

enum EnginePhase: String {
    case safed = "Safed"
    case chilldown = "Chill-down"
    case spinStart = "Spin start"
    case preburnerIgnition = "Preburner ignition"
    case mainIgnition = "Main chamber ignition"
    case ramp = "Ramp to mainstage"
    case mainstage = "Mainstage"
    case shutdown = "Shutdown"
    case purge = "Purge"
    case failure = "ENGINE FAILURE"

    var isRunning: Bool { self == .mainIgnition || self == .ramp || self == .mainstage }
    var isStarting: Bool { self == .chilldown || self == .spinStart || self == .preburnerIgnition || self == .mainIgnition || self == .ramp }
}

/// Plume / flow-field parameters derived from the nozzle state and ambient pressure.
struct PlumeState {
    var active: Double = 0            // 0..1 combustion intensity
    var exitPressure: Double = 0      // Pa
    var ambientPressure: Double = 101_325
    var exitMach: Double = 0
    var gamma: Double = 1.2           // exhaust ratio of specific heats (ShockTrain, the vacuum fan's spread)
    var jetMach: Double = 0           // fully-expanded Mach
    var jetRadius: Double = 0.665     // m, fully expanded jet radius
    var boundaryAngle: Double = 0     // rad, initial jet boundary turn (Prandtl-Meyer), + = expanding
    var shockSpacing: Double = 2.5    // m, cell length after the first (ShockTrain.spacing)
    var diamondStrength: Double = 0
    var vacuumness: Double = 0        // 0 = dense air, 1 = vacuum
    var separation: Double = 0        // 0 attached … 1: share of the bell the flow has separated from (EngineSpec)
    var brightness: Double = 0
    var afterburn: Double = 0         // orange afterburning of fuel-rich exhaust with ambient O2
    /// 0…1 how much of the shock-cell train has formed: the diamonds appear one by one down the jet as chamber
    /// pressure builds at start, and pull back up into the nozzle on shutdown (Renderer.plumeUniforms, mode 2).
    var formation: Double = 1
    /// 0…1 fuel-rich running (LOX side starved, mixture ratio well below nominal): unburnt fuel makes the flame
    /// orange, sooty and smoky (Renderer.plumeUniforms: rich colour + soot).
    var fuelRich: Double = 0
    var length: Double = 20
    var coreLength: Double = 2
    var expansionState: String = "—"
    // ground interaction
    var groundFactor: Double = 0      // 0..1 how much ground interaction to show (fades with altitude)
    var impingementDistance: Double = 5.2  // m along axis from exit to pad
    var wallJetRadius: Double = 0     // m
    var wallJetSpeed: Double = 0      // m/s at the stagnation edge
    var stagnationPressure: Double = 0 // Pa (estimate at the pad)
    var flash: Double = 0
    // oncoming airflow (retro-propulsion hook, not visualised yet): freestream velocity in the engine/world
    // frame (m/s) and dynamic pressure ½ρv² (Pa). Zero on the test stand.
    var freestreamVelocity = DVec3.zero
    var dynamicPressure: Double = 0
}

/// Raptor-class full-flow staged-combustion engine model: time-based start/shutdown state machine,
/// isentropic nozzle performance, altitude-dependent thrust, nozzle wall heating and pad heating.
/// The performance and the cycle timings come from `spec` (Physics/Propulsion/EngineSpec.swift), the one shared
/// engine model: the stand, TV-1 and every flight engine (TSR preset and builder crafts) run this class.
final class RaptorSim {
    let def: PartDefinition
    let spec: EngineSpec
    // nozzle constants
    let gamma: Double
    let eps: Double
    let exitMach: Double
    let peOverPc: Double
    let throatArea: Double
    let exitArea: Double
    let pc100: Double
    let g0 = 9.80665

    // state
    private(set) var phase: EnginePhase = .safed
    private(set) var phaseTime: Double = 0
    private(set) var pcFrac: Double = 0          // Pc / Pc(100 %)
    private(set) var rpmFrac: Double = 0
    private(set) var vent: Double = 0            // cryogenic venting 0..1
    private(set) var flash: Double = 0           // ignition flash 0..1
    private(set) var combustion: Double = 0      // 0..1
    private(set) var wallTemp: Double = 293      // K, nozzle extension
    private(set) var padTemp: Double = 293       // K, concrete surface under the plume
    private(set) var scorch: Double = 0          // 0..1
    private(set) var shockRingAge: Double = 99   // s since main ignition (ground shock / dust ring)
    private(set) var ignitionEvents: Int = 0     // increments on main ignition (audio trigger)
    private(set) var popEvents: Int = 0          // preburner light / shutdown pop
    var throttleCmd: Double = 1.0
    /// Main-valve throttle slew (fraction / s). The hop controller uses a faster one.
    var throttleSlew: Double
    private var throttleActual: Double = 1.0
    var fastStart = false                        // compress chill-down (demo / screenshots)
    // propellant run tanks (fractions of a full load) and engine-rich (fuel-starved) state
    var ch4Level: Double = 1.0
    var loxLevel: Double = 1.0
    let ch4Capacity: Double = 190 * 95      // kg — ≈95 s at 100 % (gameplay-sized run tank)
    let loxCapacity: Double = 650 * 115     // kg — ≈115 s at 100 %
    private(set) var mixtureRatio: Double = 3.6
    private(set) var engineRich: Double = 0      // 0..1 copper-attack severity (green plume)
    private(set) var fuelRich: Double = 0        // 0..1 LOX-starved, fuel-rich running (orange, sooty plume)
    private(set) var richTime: Double = 0        // s spent heavily engine-rich
    private(set) var chamberWallTemp: Double = 293
    private(set) var instability: Double = 0     // 0..1 combustion roughness
    private(set) var failureEvents: Int = 0
    private var jitterRng = XorShift(seed: 77)
    private var jitter: Double = 0
    // vehicle feed / test-scenario hooks
    /// When true the propellant comes from an external tank model (vehicle) instead of the stand run tank.
    var externalFeed = false
    var externalFuelStarve: Double = 0           // 0…1 fuel-side starvation imposed by the feed system / scenario
    var externalOxStarve: Double = 0             // 0…1 LOX starvation (flame-out when it reaches 1)
    var startOvershoot: Double = 0               // hard-start scenario: chamber-pressure spike during ramp
    var ignitionFailures: Int = 0                // slow/failed-ignition scenario: next N main ignitions do not light
    private(set) var noLightEvents: Int = 0
    // vehicle feed system (FlightSim+Propulsion sets these each step; the stand / TV-1 leave the defaults)
    /// Propellant settled over both feed outlets and available. A start request while false is held (start
    /// interlock: the sequencer waits for an ullage settle) and goes ahead by itself once it turns true.
    var feedReady = true
    /// Every tank this engine can draw from is dry on one side: a running engine shuts down (depletion cutoff).
    var feedDepleted = false
    /// Gas at a feed outlet (0 … 1, unsettled propellant): chamber pressure sags; sustained ingestion fails the engine.
    var feedGas: Double = 0
    private(set) var pendingStart: EnginePhase? = nil
    private(set) var startHoldTime: Double = 0
    private(set) var startHolds: Int = 0          // start requests that had to wait for settled propellant
    private(set) var startAborts: Int = 0         // held starts abandoned after `maxStartHold`
    private(set) var depletionCutoffs: Int = 0
    private(set) var gasIngestionFailures: Int = 0
    private var gasTime: Double = 0
    let maxStartHold: Double = 30
    private(set) var timeSinceIgnition: Double = -1   // s since main ignition (−1 = not lit this run)
    var chillDuration: Double { fastStart ? spec.profile.chillFast : spec.profile.chill }
    /// Seconds until main-chamber ignition while starting (for the T− clock), nil otherwise.
    var countdownToIgnition: Double? {
        switch phase {
        case .chilldown: return max(0, chillDuration - phaseTime) + spec.profile.spin + spec.profile.preburner
        case .spinStart: return max(0, spec.profile.spin - phaseTime) + spec.profile.preburner
        case .preburnerIgnition: return max(0, spec.profile.preburner - phaseTime)
        default: return nil
        }
    }
    /// Fuel-rich start transient: orange/red flame for the first ~0.5–1 s after ignition.
    var richness: Double {
        if (phase == .shutdown || phase == .purge) && combustion > 0.05 {
            // tail-off: the valves close unevenly and the last of the flame burns fuel-rich (orange flare)
            return clampd(1 - pcFrac / 0.35, 0, 1) * combustion
        }
        guard timeSinceIgnition >= 0, combustion > 0.05 else { return 0 }
        return 1 - smoothstepd(0.45, 0.95, timeSinceIgnition)
    }

    // ambient & geometry
    var ambient = Atmosphere.sample(altitude: 0)
    var exitHeight: Double = 5.2                 // m, nozzle exit above pad (untilted)
    var impingement = ImpingementHit()           // from ImpingementSystem (generic surface raycast)
    var freestreamVelocity = DVec3.zero          // m/s, oncoming air (vehicle milestone drives this)
    var gimbal = GimbalState()

    // outputs
    private(set) var thrust: Double = 0          // N
    private(set) var massFlow: Double = 0        // kg/s
    private(set) var isp: Double = 0             // s
    private(set) var exitVelocity: Double = 0    // m/s
    private(set) var exitPressure: Double = 0    // Pa
    private(set) var flowSeparation: Double = 0  // 0 attached … 1 (over-expanded bell at low altitude / deep throttle)
    private(set) var grainBurned: Double = 0     // kg, solid motors
    private(set) var plume = PlumeState()

    /// `spec` defaults to the engine type's shared spec (EngineSpec.of(def:)), so every consumer of a def flies the
    /// same engine.
    init(def: PartDefinition, spec sp: EngineSpec? = nil) {
        let s = sp ?? EngineSpec.of(def: def)
        self.def = def
        spec = s
        gamma = s.gamma
        eps = s.eps
        exitMach = s.exitMach
        peOverPc = s.peOverPc
        pc100 = s.pc100
        throatArea = s.throatArea
        exitArea = s.exitArea
        throttleSlew = s.profile.throttleSlew
        gimbal.maxAngle = def.maxGimbalDeg * .pi / 180
        gimbal.maxRate = def.gimbalRateDegS * .pi / 180
    }

    var exitRadiusPhysical: Double { sqrt(exitArea / .pi) }

    /// Solid motor: lights once, cannot throttle or shut down, burns to burnout.
    var isSolid: Bool { spec.grain != nil }
    var grainFraction: Double { spec.grain.map { grainBurned / max($0.propellant, 1) } ?? 0 }

    func requestStart() {
        guard phase == .safed || phase == .purge else { return }
        if isSolid && grainFraction >= 1 { return }                    // spent casing
        if !feedReady { hold(.chilldown); return }
        enter(.chilldown)
    }

    /// In-flight hot restart: the engine is still chilled, so skip chill-down and go straight to spin start.
    func requestRelight() {
        guard phase == .shutdown || phase == .purge || phase == .safed else { return }
        if !feedReady { hold(.spinStart); return }
        enter(.spinStart)
    }

    /// Start interlock: remember the start and wait for settled propellant (RaptorSim.step releases it).
    private func hold(_ p: EnginePhase) {
        if pendingStart == nil { startHolds += 1; startHoldTime = 0 }
        pendingStart = p
    }

    /// A start is waiting for an ullage settle.
    var startPending: Bool { pendingStart != nil }

    func requestShutdown() {
        pendingStart = nil
        guard phase != .safed && phase != .shutdown && phase != .purge else { return }
        if isSolid && phase.isRunning { return }                        // a lit solid burns to burnout
        if phase == .chilldown || phase == .spinStart { enter(.purge); return }
        enter(.shutdown)
    }

    private func enter(_ p: EnginePhase) {
        phase = p
        phaseTime = 0
        switch p {
        case .mainIgnition:
            flash = 1
            timeSinceIgnition = 0
            ignitionEvents += 1
            shockRingAge = 0
        case .preburnerIgnition:
            popEvents += 1
        case .shutdown:
            popEvents += 1
        case .failure:
            failureEvents += 1
            flash = 1
        default: break
        }
    }

    func step(dt: Double) {
        phaseTime += dt
        if let p = pendingStart {
            if feedReady { pendingStart = nil; enter(p) }
            else {
                startHoldTime += dt
                if startHoldTime > maxStartHold { pendingStart = nil; startAborts += 1 }
            }
        }
        gimbal.step(dt: dt)
        if let g = spec.grain {
            throttleActual = g.pcFraction(burned: grainFraction)            // the grain sets the chamber pressure
        } else {
            let thrTarget = clampd(throttleCmd, def.minThrottle, 1)
            // throttle actuation rate limit (~0.5 /s main valve slew)
            throttleActual += clampd(thrTarget - throttleActual, -throttleSlew * dt, throttleSlew * dt)
        }

        let chillDur = chillDuration
        let pr = spec.profile
        if timeSinceIgnition >= 0 { timeSinceIgnition += dt }
        func approach(_ x: inout Double, _ target: Double, _ tau: Double) { x += (target - x) * (1 - exp(-dt / tau)) }

        switch phase {
        case .safed:
            approach(&pcFrac, 0, 0.1); approach(&rpmFrac, 0, 1.2); approach(&vent, 0, 0.6)
            combustion = 0
        case .chilldown:
            if phaseTime < 0.02 { timeSinceIgnition = -1 }
            // LOX/CH4 bled through the pumps and engine to bring hardware to cryogenic temperature.
            approach(&vent, 1, 0.4)
            approach(&rpmFrac, 0.02, 1.0) // windmilling from bleed flow
            if phaseTime > chillDur { enter(.spinStart) }
        case .spinStart:
            // High-pressure helium spin-start of both turbopumps.
            approach(&vent, 0.55, 0.3)
            approach(&rpmFrac, 0.22, 0.35)
            approach(&pcFrac, 0.02, 0.3)
            if phaseTime > pr.spin { enter(.preburnerIgnition) }
        case .preburnerIgnition:
            // Ox-rich and fuel-rich preburners light; turbines now driven by their own hot gas (bootstrap).
            approach(&vent, 0.25, 0.3)
            approach(&rpmFrac, 0.48, 0.25)
            approach(&pcFrac, 0.10, 0.25)
            if phaseTime > pr.preburner { enter(.mainIgnition) }
        case .mainIgnition:
            if ignitionFailures > 0 {
                // no light: torch fires but the chamber does not ignite → automatic abort to purge
                approach(&pcFrac, 0.06, 0.1)
                combustion = 0
                if phaseTime > 0.5 { ignitionFailures -= 1; noLightEvents += 1; enter(.purge) }
                break
            }
            // Torch igniters light the gas-gas main chamber.
            approach(&vent, 0.0, 0.2)
            approach(&pcFrac, 0.28, 0.08)
            approach(&combustion, 1, 0.05)
            approach(&rpmFrac, sqrt(pcFrac), 0.12)
            if phaseTime > pr.mainIgnition { enter(.ramp) }
        case .ramp:
            let t = clampd(phaseTime / pr.ramp, 0, 1)
            let s = t * t * (3 - 2 * t)
            var target = 0.28 + (throttleActual - 0.28) * s
            if startOvershoot > 0 {
                // hard start: pressure spike as excess propellant lights at once, rough combustion
                let spike = exp(-pow((phaseTime - 1.15) / 0.22, 2))
                target *= 1 + startOvershoot * spike + 0.1 * startOvershoot * sin(phaseTime * 90)
                // the excess propellant lights all at once: a fireball balloons out of the bell (Plume.metal flash)
                flash = max(flash, 0.55 * startOvershoot * spike)
            }
            approach(&pcFrac, target, 0.06)
            approach(&combustion, 1, 0.05)
            approach(&rpmFrac, sqrt(pcFrac), 0.12)
            if phaseTime > pr.rampHold { enter(.mainstage) }
        case .mainstage:
            // fuel starvation: as the CH4 run tank empties, fuel-pump inlet pressure falls and the
            // mixture ratio climbs oxidiser-rich; chamber pressure sags and becomes rough
            let starve = fuelStarve
            jitter += (jitterRng.unitD() * 2 - 1 - jitter) * min(1, dt * 25)
            var pcTarget = throttleActual * (1 - 0.55 * starve) * (1 - 0.45 * oxStarve) * (1 + 0.18 * instability * jitter)
            if feedGas > 0 { pcTarget *= 1 - 0.6 * feedGas }               // gas at the pump inlets: head collapses
            approach(&pcFrac, pcTarget, 0.12)
            combustion = 1
            approach(&rpmFrac, sqrt(pcFrac), 0.12)
            if isSolid && grainFraction >= 1 { enter(.shutdown); break }  // burnout: tail-off
            gasTime = feedGas > 0.5 ? gasTime + dt : 0
            if (!externalFeed && !isSolid && (ch4Level <= 0.0005 || loxLevel <= 0.0005)) || externalFuelStarve >= 0.999 || externalOxStarve >= 0.999
                || (richTime > 4.0 && engineRich > 0.85) { enter(.failure) }
            else if externalFeed && gasTime > 0.3 { gasIngestionFailures += 1; enter(.failure) }   // pump overspeed
            else if externalFeed && feedDepleted { depletionCutoffs += 1; enter(.shutdown) }       // depletion cutoff
        case .shutdown:
            // Main valves close: chamber pressure tail-off of a few hundred ms, pumps spin down.
            pcFrac *= exp(-dt / pr.shutdownTau)
            approach(&rpmFrac, 0, 1.1)
            if pcFrac < 0.03 { approach(&combustion, 0, 0.05) }
            if phaseTime > pr.shutdownTime { enter(.purge) }
        case .failure:
            // Hardware failure: chamber breached, flame-out — pressure collapses, pumps coast down.
            pcFrac *= exp(-dt / 0.05)
            combustion = max(0, combustion - dt * 6)
            approach(&rpmFrac, 0, 0.6)
            vent = 0.9 * exp(-phaseTime / 2.5)
            if phaseTime > 5.0 { enter(.safed) }
        case .purge:
            // Inert purge of manifolds: intermittent white vapour.
            pcFrac *= exp(-dt / 0.1)
            combustion = max(0, combustion - dt * 4)
            approach(&rpmFrac, 0, 1.2)
            vent = 0.85 * exp(-phaseTime / 1.8)
            if phaseTime > pr.purgeTime { enter(.safed) }
        }
        flash *= exp(-dt / 0.09)
        shockRingAge += dt

        computePropellant(dt: dt)
        computePerformance()
        computeThermal(dt: dt)
        computePlume()
    }

    /// Fuel-side starvation from the stand run tank or the vehicle feed system.
    var fuelStarve: Double { max(externalFeed || isSolid ? 0 : smoothstepd(0.10, 0.0, ch4Level), externalFuelStarve) }
    /// LOX-side starvation from the stand run tank or the vehicle feed system (fuel-rich running).
    var oxStarve: Double { max(externalFeed || isSolid ? 0 : smoothstepd(0.10, 0.0, loxLevel), min(externalOxStarve, 0.95)) }

    private func computePropellant(dt: Double) {
        let starve = fuelStarve
        // O/F: nominal 3.6 → up to ~8 as fuel flow collapses
        // LOX starvation pulls it the other way: fuel-rich, down to ~40 % of nominal
        let ox = oxStarve
        let mrTarget = def.mixtureRatio + 4.6 * starve * starve - 0.6 * def.mixtureRatio * ox * ox
        mixtureRatio += (mrTarget - mixtureRatio) * min(1, dt * 3)
        if combustion < 0.05 { mixtureRatio = def.mixtureRatio }
        // above stoichiometric (≈4.0 for CH4/O2) hot excess oxygen attacks the copper-alloy liner
        engineRich = combustion * smoothstepd(4.3, 7.0, mixtureRatio)
        fuelRich = combustion * smoothstepd(0.85, 0.55, mixtureRatio / max(def.mixtureRatio, 0.1))
        instability = min(1, engineRich * 1.2)
        richTime = engineRich > 0.6 ? richTime + dt : max(0, richTime - dt * 2)
        if isSolid { grainBurned += massFlow * dt }
        let fuelMdot = massFlow / (1 + mixtureRatio)
        let oxMdot = massFlow - fuelMdot
        if !externalFeed && !isSolid {
            ch4Level = max(0, ch4Level - fuelMdot * dt / ch4Capacity)
            loxLevel = max(0, loxLevel - oxMdot * dt / loxCapacity)
        }
        let wallTarget = 293 + (650 + 2200 * engineRich) * combustion * max(pcFrac, 0.3)
        chamberWallTemp += (wallTarget - chamberWallTemp) * min(1, dt / (wallTarget > chamberWallTemp ? 1.5 : 12))
    }

    func refill() { ch4Level = 1; loxLevel = 1; richTime = 0 }
    func starveFuel() { ch4Level = min(ch4Level, 0.12) }
    /// Fuel-rich test: starve the LOX side (oxidiser inlet pressure collapses → fuel-rich, sooty orange flame).
    func starveOx() { loxLevel = min(loxLevel, 0.12) }

    /// Nozzle performance from the shared engine model (EngineSpec.point).
    private func computePerformance() {
        let o = spec.point(pcFrac: pcFrac, combustion: combustion, ambient: ambient.pressure)
        exitPressure = o.exitPressure
        massFlow = o.massFlow
        exitVelocity = o.exitVelocity
        thrust = o.thrust
        isp = o.isp
        flowSeparation = o.separation
    }

    private func computeThermal(dt: Double) {
        let wallTarget = 293 + 1080 * pcFrac * combustion
        let tauW = wallTarget > wallTemp ? 6.0 : 22.0
        wallTemp += (wallTarget - wallTemp) * (1 - exp(-dt / tauW))
        let ground = plume.groundFactor
        let standoff = plume.impingementDistance / (2 * exitRadiusPhysical)
        let loading = thrust / def.thrustSeaLevelN * min(1, 4.5 / max(standoff, 1))
        let padTarget = 293 + 950 * loading * ground
        let tauP = padTarget > padTemp ? 3.5 : 16.0
        padTemp += (padTarget - padTemp) * (1 - exp(-dt / tauP))
        scorch = min(1, scorch + dt * 0.012 * loading * ground)
    }

    private func computePlume() {
        var p = PlumeState()
        let g = gamma
        let pa = ambient.pressure
        let pc = max(pcFrac * pc100, 1)
        let re = exitRadiusPhysical
        p.active = combustion
        p.flash = flash
        p.ambientPressure = pa
        p.exitPressure = exitPressure
        p.exitMach = exitMach
        p.separation = flowSeparation
        // vacuumness on a log scale of ambient pressure: 1 kPa → 0, 0.01 Pa → 1
        let lp = log10(max(pa, 1e-6))
        p.vacuumness = clampd((3 - lp) / 5, 0, 1)
        if pa > 1 {
            p.jetMach = NozzleFlow.machFromPressureRatio(p0OverP: pc / pa, gamma: g)
        } else {
            p.jetMach = 12
        }
        let mj = max(p.jetMach, 1.05)
        // Fully-expanded jet radius from isentropic area ratio.
        let ar = NozzleFlow.areaRatio(mach: mj, gamma: g) / eps
        p.jetRadius = re * min(sqrt(ar), 6)
        // Initial boundary turn: Prandtl–Meyer angle difference (positive = under-expanded, plume balloons).
        p.boundaryAngle = NozzleFlow.prandtlMeyer(mach: mj, gamma: g) - NozzleFlow.prandtlMeyer(mach: exitMach, gamma: g)
        p.gamma = g
        // Shock cells from the nozzle and the air (ShockTrain: lip shock / Mach disk, Tam spacing, Lau core length)
        let train = ShockTrain.compute(exitMach: exitMach, jetMach: p.jetMach, jetRadius: p.jetRadius, exitPressure: exitPressure,
                                       ambientPressure: pa, gamma: g, re: re, separation: flowSeparation)
        p.shockSpacing = train.spacing
        let ratio = exitPressure / max(pa, 1e-3)
        if pa < 1 { p.expansionState = "Vacuum (fully under-expanded)" }
        else if ratio < 0.4 { p.expansionState = "Over-expanded (separation risk)" }
        else if ratio < 0.85 { p.expansionState = "Over-expanded" }
        else if ratio < 1.18 { p.expansionState = "Near ideal" }
        else { p.expansionState = "Under-expanded" }
        // Shock diamonds glow where the shocks re-heat the gas: clearly visible even near design (the nozzle's own
        // weak waves), stronger off design; they fade out as the air thins (~20 kPa → gone by ~500 Pa, ≈ 37 km).
        let airK = smoothstepd(2.7, 4.3, log10(max(pa, 1e-6)))
        p.diamondStrength = combustion * (0.55 + 0.45 * train.offDesign) * airK
        p.afterburn = combustion * pow(clampd(pa / Atmosphere.p0, 0, 1), 0.7)
        let thr = thrust / def.thrustSeaLevelN
        p.brightness = combustion * (0.35 + 0.65 * pcFrac) * (1 - 0.65 * p.vacuumness)
        // start and shutdown are rough: while the chamber is below its target pressure the flame sputters (the
        // light it throws flickers with it); steady once mainstage holds
        switch phase {
        case .mainIgnition, .ramp:
            p.formation = clampd((pcFrac - 0.2) / max(throttleActual - 0.2, 0.1), 0, 1)
        case .shutdown, .purge, .failure:
            p.formation = clampd((pcFrac - 0.05) / 0.55, 0, 1)
        default:
            p.formation = combustion > 0 ? 1 : 0
        }
        p.fuelRich = fuelRich
        let rough = combustion * (1 - p.formation)
        if rough > 0.01 {
            let ts = timeSinceIgnition >= 0 ? timeSinceIgnition : phaseTime
            let sputter = 0.5 * sin(ts * 37) + 0.3 * sin(ts * 61 + 1.3) + 0.2 * sin(ts * 113 + 2.1)
            p.brightness *= max(0.2, 1 + 0.35 * rough * sputter)
        }
        // luminous column ≈ 30–45 exit diameters at sea level / 100 % (flight footage), fading out by ~70 m;
        // longer and wider as ambient pressure drops
        p.length = 2 * re * (22 + 30 * thr) * (1 + 0.6 * (1 - pow(clampd(pa / Atmosphere.p0, 0, 1), 0.3))) * (1 + 3 * p.vacuumness)
        p.coreLength = 2 * re * (1.4 + 2.5 * p.vacuumness)

        // Ground interaction
        let axis = gimbal.exhaustAxis
        let down = max(-axis.y, 0.2)
        _ = down
        let hit = impingement
        p.impingementDistance = hit.hit ? hit.distance : 1e4
        p.groundFactor = hit.hit ? combustion * pow(clampd(pa / 20_000, 0, 1), 0.5) * hit.strength : 0
        p.freestreamVelocity = freestreamVelocity
        let v2 = simd_length_squared(freestreamVelocity)
        p.dynamicPressure = 0.5 * ambient.density * v2
        // Jet centreline dynamic pressure decays past the supersonic core (~ 8 exit diameters here).
        let coreLen = 2 * re * 8
        let decay = p.impingementDistance < coreLen ? 1 : coreLen / p.impingementDistance
        p.stagnationPressure = thrust / (Double.pi * pow(max(p.jetRadius, re), 2)) * decay
        // Radial wall jet: momentum flux ≈ thrust; reach and speed scale ~ √F, reduced by standoff.
        let standoffD = p.impingementDistance / (2 * re)
        p.wallJetRadius = (2 * re) * (3.5 + 9 * sqrt(max(thr, 0))) * (1 / (1 + 0.04 * standoffD)) * (0.4 + 0.6 * p.groundFactor)
        p.wallJetSpeed = 320 * sqrt(max(thr, 0)) * decay * p.groundFactor
        plume = p
    }

    var thrustVector: DVec3 { -gimbal.exhaustAxis * thrust }
    var sideForce: Double { let v = thrustVector; return sqrt(v.x * v.x + v.z * v.z) }

    var oxFlow: Double { massFlow * mixtureRatio / (1 + mixtureRatio) }
    var fuelFlow: Double { massFlow / (1 + mixtureRatio) }
    var oxRPM: Double { rpmFrac * def.oxPumpRPM }
    var fuelRPM: Double { rpmFrac * def.fuelPumpRPM }
    var chamberPressureBar: Double { pcFrac * pc100 / 1e5 }
    var throttleActualValue: Double { throttleActual }
}
