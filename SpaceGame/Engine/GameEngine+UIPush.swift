// GameEngine+UIPush.swift — pushUI (throttled stand HUD push into GameUIModel), tank readouts, pushTV1, and
// updateAudio (engine state → SynthAudio).
// Depends on: GameUIModel (UI/), RaptorSim / CryoTank, TV1Flight, SynthAudio (Audio/).
// Moved verbatim from GameEngine.swift (organize pass); no behaviour change.

import Foundation
import simd
import CoreGraphics
import QuartzCore

extension GameEngine {

    func pushUI(now: CFTimeInterval) {
        lastUIPush = now
        if explore != nil {
            let t = exploreInfoText()
            if ui.exploreInfo != t { ui.exploreInfo = t }
        }
        if fpsAccum > 0.5 {
            let fps = Double(fpsFrames) / fpsAccum
            fpsAccum = 0; fpsFrames = 0
            if abs(ui.fps - fps) > 0.5 { ui.fps = fps }
        }
        let cs = clock.stats
        if cs != lastClockStats {
            lastClockStats = cs
            let text = GameEngine.clockHealthText(cs)
            if ui.simHealth != text { ui.simHealth = text }
        }
        if tsrMode, let f = tsr { pushTSR(f) }
        if builderMode { pushBuilderUI(force: false) }
        guard let s = sim else { return }
        if tv1Mode, let fl = flight { pushTV1(fl) }
        var t = Telemetry()
        t.phase = s.phase.rawValue
        t.chamberPressureBar = s.chamberPressureBar
        t.thrustKN = s.thrust / 1000
        t.oxRPM = s.oxRPM
        t.fuelRPM = s.fuelRPM
        t.massFlow = s.massFlow
        t.oxFlow = s.oxFlow
        t.fuelFlow = s.fuelFlow
        t.isp = s.isp
        t.exitPressureBar = s.exitPressure / 1e5
        t.ambientPressurePa = s.ambient.pressure
        t.expansionState = s.combustion > 0.1 ? s.plume.expansionState : "—"
        t.nozzleTempK = s.wallTemp
        t.padTempK = s.padTemp
        t.gimbalPitchDeg = s.gimbal.pitch * 180 / .pi
        t.gimbalYawDeg = s.gimbal.yaw * 180 / .pi
        t.sideForceKN = s.sideForce / 1000
        t.throttleActual = s.throttleActualValue
        t.shockSpacing = s.plume.shockSpacing
        // webcast clock + timeline
        if tv1Mode, let fl = flight, let c = fl.countdownClock, fl.phase != .aborted {
            // autopilot countdown: T- to the clamp release, then T+ on the same clock
            t.clockText = c < 0 ? "T- " + GameEngine.clock((-c).rounded(.up)) : "T+ " + GameEngine.clock(c)
        } else if tv1Mode, let fl = flight, fl.missionTime >= 0 {
            t.clockText = "T+ " + GameEngine.clock(fl.missionTime)
        } else if tv1Mode, let fl = flight, fl.phase == .idle {
            t.clockText = "T- " + GameEngine.clock(TV1Flight.countdownLength)
        } else if let cd = s.countdownToIgnition {
            t.clockText = "T- " + GameEngine.clock(cd)
        } else if s.timeSinceIgnition >= 0 {
            if s.phase != .safed { lastClock = "T+ " + GameEngine.clock(s.timeSinceIgnition) }
            t.clockText = lastClock
        } else {
            t.clockText = "T- " + GameEngine.clock(s.chillDuration + 1.5)
        }
        switch s.phase {
        case .safed: t.timelineProgress = s.timeSinceIgnition >= 0 ? 4 : 0
        case .chilldown: t.timelineProgress = min(s.phaseTime / s.chillDuration, 1)
        case .spinStart: t.timelineProgress = 1 + min(s.phaseTime / 0.9, 1) * 0.6
        case .preburnerIgnition: t.timelineProgress = 1.6 + min(s.phaseTime / 0.6, 1) * 0.4
        case .mainIgnition: t.timelineProgress = 2 + min(s.phaseTime / 0.25, 1) * 0.15
        case .ramp: t.timelineProgress = 2.15 + min(s.phaseTime / 1.45, 1) * 0.85
        case .mainstage: t.timelineProgress = 3 + min(s.phaseTime / 60, 0.9)
        case .shutdown, .purge, .failure: t.timelineProgress = 4
        }
        t.engineState = s.phase.isRunning ? 2 : ((s.phase == .safed) ? 0 : 1)
        t.engineRich = s.engineRich
        t.ch4Pct = s.ch4Level * 100
        t.mixtureRatio = s.mixtureRatio
        if s.phase == .failure { t.warning = "ENGINE FAILURE · CHAMBER BREACH" }
        else if s.engineRich > 0.5 { t.warning = "ENGINE-RICH · COPPER EROSION · SHUT DOWN" }
        else if s.engineRich > 0.15 { t.warning = "MIXTURE RATIO HIGH · GREEN PLUME" }
        else if s.phase.isRunning && s.fuelStarve > 0.2 { t.warning = "CH4 INLET PRESSURE LOW" }
        else if s.fuelRich > 0.3 { t.warning = "FUEL-RICH · SOOTY PLUME · LOX INLET PRESSURE LOW" }
        else if s.phase.isRunning && s.oxStarve > 0.2 { t.warning = "LOX INLET PRESSURE LOW" }
        else { t.warning = "" }
        t.vacuum = s.ambient.pressure <= 0
        if t != ui.telemetry { ui.telemetry = t }
        let running = s.phase.isRunning
        let starting = s.phase.isStarting || s.phase == .shutdown
        if ui.running != running { ui.running = running }
        if ui.starting != starting { ui.starting = starting }
    }

    private func tankReadout(_ k: CryoTank, history: [Float], last: inout Double) -> TankReadout {
        var r = TankReadout()
        r.name = k.name
        r.bar = k.pressure / 1e5
        r.psi = k.pressure / 6894.757
        r.liquidK = k.liquidTemp
        r.ullageK = k.ullageTemp
        r.wallK = k.wallTemp
        r.fillPct = k.fillFraction * 100
        r.massKg = k.liquidMass
        let d = r.bar - last
        r.trend = d > 0.004 ? 1 : (d < -0.004 ? -1 : 0)
        last = r.bar
        r.history = history
        r.venting = k.ventRate > 0.05
        return r
    }

    private func pushTV1(_ fl: TV1Flight) {
        let v = fl.vehicle
        let e = fl.engine
        var t = TV1Telemetry()
        t.phase = fl.phase.rawValue
        t.altitude = max(fl.altitudeAGL, 0)
        t.vSpeed = v.velocity.y
        t.hSpeed = simd_length(DVec3(v.velocity.x, 0, v.velocity.z))
        t.maxAltitude = fl.maxAltitude
        t.targetApogee = fl.targetApogee
        let tgt = fl.landAtPad ? fl.padCenter : fl.landingZone
        let d = DVec3(tgt.x - v.position.x, 0, tgt.z - v.position.z)
        t.lzDistance = simd_length(d)
        var b = atan2(d.x, -d.z) * 180 / .pi
        if b < 0 { b += 360 }
        t.lzBearing = b
        t.accuracy = fl.landingAccuracy
        t.touchdownSpeed = v.touchdownSpeed
        t.marginKg = fl.propellantMarginKg
        t.tw = fl.thrustToWeight
        t.massT = v.mass / 1000
        t.lox = tankReadout(v.tanks.lox, history: v.tanks.loxHistory, last: &lastLoxBar)
        t.ch4 = tankReadout(v.tanks.ch4, history: v.tanks.ch4History, last: &lastCh4Bar)
        t.burnTime = v.tanks.burnTime(massFlow: e.massFlow, mixtureRatio: e.def.mixtureRatio)
        t.n2Pct = v.rcs.n2Mass / v.rcs.n2Capacity * 100
        var avail = DVec3.zero
        for a in v.actuators { avail += a.authority(v, e) }
        let dist = max(simd_length(DVec3(v.aeroTorqueBody.x, 0, v.aeroTorqueBody.z)), 1)
        t.authority = simd_length(DVec3(avail.x, 0, avail.z)) / dist
        let ach = simd_length(v.achievedTorque)
        t.gimbalShare = ach > 1 ? max(0, 1 - simd_length(v.rcs.lastTorqueBody) / ach) : 0
        t.warnings = fl.warnings
        if let td = v.touchdownSpeed, td > 2.5, !t.warnings.contains(where: { $0.hasPrefix("HARD") }) {
            t.warnings.append(String(format: "HARD TOUCHDOWN · %.1f M/S", td))
        }
        t.timelineProgress = fl.timelineProgress
        t.autopilot = fl.autopilot
        t.missionTime = fl.missionTime
        t.countdown = fl.countdownClock
        t.mach = v.mach
        t.dynPressureKPa = v.dynamicPressure / 1000
        if t != ui.tv1 { ui.tv1 = t }
        if ui.tv1Autopilot != fl.autopilot { ui.tv1Autopilot = fl.autopilot }
    }

    /// Audio parameters, called every frame.
    func updateAudio() {
        audio.setFire(crashFireLevel)                       // crash fires (GameEngine+Crash)
        guard let s = sim else {
            audio.update(SynthParams())
            return
        }
        var p = SynthParams()
        p.vent = Float(s.vent)
        p.rpm = Float(s.rpmFrac)
        p.combustion = Float(s.combustion)
        p.pc = Float(s.chamberPressureBar / s.def.chamberPressureBar)
        p.air = Float(clampd(s.ambient.pressure / Atmosphere.p0, 0, 1))
        p.ground = Float(s.plume.groundFactor)
        p.ignitionEvents = s.ignitionEvents
        p.popEvents = s.popEvents
        if let fl = flight, tv1Mode {
            let rcs = fl.vehicle.rcs.podFiring.contains { simd_length($0) > 1 } ? Float(0.5) : 0
            p.vent = max(p.vent, max(rcs, Float(min(fl.vehicle.tanks.ventRate / 5, 1))))
        }
        let dist = Float(simd_length(camera.eye - (engineEntity?.position ?? mountPoint)))
        p.distanceGain = min(1.0, 14 / max(dist, 4))
        if tsrMode && padState.deluge > 0.001 {
            // the deluge is heard from the pad itself (not the engine): its own distance law, ~60 m reference
            let dPad = Float(simd_length(camera.eye - LaunchPadSite.center))
            p.deluge = padState.deluge * min(1, 60 / max(dPad, 20)) / max(p.distanceGain, 0.05)
            p.deluge = min(p.deluge, 1.5)
        }
        audio.update(p)
    }
}
