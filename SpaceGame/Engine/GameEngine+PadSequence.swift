// GameEngine+PadSequence.swift — the TSR pad's terminal count and deluge (Ren 2026-12-08):
//  • Launch starts a terminal count at T−35 s (to liftoff). Ship QD arm swings away at T−30, the chopsticks open
//    from T−28, the tower's booster QD arm retracts at T−20, the sim's engine start (`FlightSim.launch`) is called
//    `startLead` seconds before the expected liftoff, the BQD hood slides back at liftoff. A second Launch tap skips
//    to T−6 (the arms finish their swing at full speed). Count time runs with the time warp.
//  • The water-cooled deflector deluge turns on with the sim's ignition event (the engine start sequence, ≈3 s before
//    main-chamber ignition) and runs until the vehicle's aft end clears the tower top (or ~2 s after an on-pad abort):
//    jets out of the ribbed ramps and the header manifold, a geyser up through the engine opening, mist along the
//    ribs, and — once the engines light — huge white steam clouds blasting out both trench ends and rolling up over
//    the deck. Wetness of the concrete / steel follows the flow and dries over minutes.
//  • Impingement surfaces for the TSR pad (trench cut, piers, the deflector as steps) so the plume clip / glow and
//    the GPU particle collisions see the real trench.
// Depends on: FlightSim (ignited / tLiftoff / phase / bodies), LaunchMount (Physics), LaunchPadLayout /
// LaunchTowerMesh / FlameTrenchMesh (pad geometry), ParticleSystem, FrameState.PadState.

import Foundation
import simd

extension GameEngine {

    static let padCountStart = 35.0
    /// Engine start sequence → liftoff for the TSR booster (fast-start chill + spin + preburner + main ignition +
    /// ramp hold of the Raptor profile, ≈ 4.4 s): the sim's launch() is called this long before T−0.
    static var padStartLead: Double {
        let p = EngineStartProfile.fullFlow
        return p.chillFast + p.spin + p.preburner + p.mainIgnition + p.rampHold
    }

    // MARK: count

    /// Launch button (TSR): start the terminal count; tapped again during the count, skip to T−6.
    func padLaunchPressed(_ f: FlightSim) {
        if f.phase != "idle" { return }
        if let c = padCount {
            if c > 6 { padCount = 6; padLog("Count skipped to T−6") }
            return
        }
        padCount = GameEngine.padCountStart
        padSequenceSim = ObjectIdentifier(f)
        padLog("Terminal count started, T−35")
    }

    func padLog(_ s: String) {
        let c = padCount.map { String(format: "T−%02.0f", max($0, 0).rounded(.up)) } ?? "T−"
        padEvents.append(c + "  " + s)
        if padEvents.count > 8 { padEvents.removeFirst(padEvents.count - 8) }
    }

    /// Reset everything pad-side (new vehicle on the pad).
    func resetPadSequence() {
        padCount = nil
        padState = PadState()
        padEvents = []
        padSequenceSim = nil
        padDelugeOffTimer = 0
    }

    /// One fixed step of the pad sequence (simDt already includes the time warp).
    func stepPadSequence(_ f: FlightSim, simDt: Double, realDt: Double) {
        if padSequenceSim != nil && padSequenceSim != ObjectIdentifier(f) { resetPadSequence() }
        var tgtShip: Float = 0, tgtBooster: Float = 0, tgtChop: Float = 0, tgtHood: Float = 0
        if let c0 = padCount {
            let c = c0 - simDt
            padCount = c
            if c0 > 30 && c <= 30 { padLog("Ship QD arm swinging away") }
            if c0 > 28 && c <= 28 { padLog("Chopsticks opening") }
            if c0 > 20 && c <= 20 { padLog("Booster QD arm retracting") }
            if c0 > GameEngine.padStartLead && c <= GameEngine.padStartLead && f.phase == "idle" { f.launch() }
            if f.tLiftoff != nil { padCount = nil }
        }
        let c = padCount ?? (f.phase == "idle" ? 99 : -1)
        if c <= 30 { tgtShip = 1 }
        if c <= 28 { tgtChop = 1 }
        if c <= 20 { tgtBooster = 1 }
        if f.tLiftoff != nil { tgtHood = 1 }
        // swing rates (fraction of the full travel per second); a skipped count drives them at 4×
        let fast: Float = (padCount.map { $0 < 6.5 } ?? true) ? 4 : 1
        let st = Float(simDt)
        func approach(_ v: inout Float, _ t: Float, _ rate: Float) {
            let d: Float = t - v
            let step: Float = rate * st * fast
            v = abs(d) <= step ? t : v + (d > 0 ? step : -step)
        }
        approach(&padState.shipQD, tgtShip, 1 / 8)
        approach(&padState.chopsticksOpen, tgtChop, 1 / 10)
        approach(&padState.boosterQD, tgtBooster, 1 / 6)
        approach(&padState.bqdHood, tgtHood, 1 / 1.5)

        // deluge: on with the engine start sequence, off once the aft end clears the tower (or after an abort)
        let b: FlightBody = f.body(of: f.segB) ?? f.stack
        let aftY: Double = OrbitFrames.padPosition(b.position, time: f.time).y
        let thrusting: Bool = f.boosterEngines.contains { $0.sim.combustion > 0.05 || $0.sim.phase.isStarting }
        var want = false
        if f.ignited && aftY < Double(LaunchPadLayout.towerTop) + 5 {
            if thrusting || f.tLiftoff != nil { padDelugeOffTimer = 0; want = true }
            else { padDelugeOffTimer += simDt; want = padDelugeOffTimer < 2 }
        }
        let flowTarget: Float = want ? 1 : 0
        let kOn: Float = min(1, st / 0.8), kOff: Float = min(1, st / 3.0)
        padState.deluge += (flowTarget - padState.deluge) * (flowTarget > padState.deluge ? kOn : kOff)
        if padState.deluge < 0.002 { padState.deluge = 0 }
        // wetness: soaks in ~4 s under the flow, dries over ~4 min
        let wetTarget: Float = padState.deluge > 0.05 ? 1 : 0
        let kW: Float = wetTarget > padState.wetness ? min(1, st / 4) : min(1, st / 240)
        padState.wetness += (wetTarget - padState.wetness) * kW
        if padState.deluge > 0.02 { emitDeluge(f, dt: realDt) }
    }

    // MARK: deluge particles

    func emitDeluge(_ f: FlightSim, dt: Double) {
        let fdt = Float(dt)
        let flow: Float = padState.deluge
        let c: Vec3 = LaunchPadSite.center.float
        let tw = Float(LaunchMount.trenchHalfWidth)
        let crest = Float(LaunchMount.deflectorCrest)
        let run = Float(LaunchMount.deflectorRun)
        let fl = Float(LaunchMount.trenchFloor)
        let rep = tsrRepresentativeEngine(f)
        let fire: Float = Float(min(max(rep.sim.combustion, 0), 1))
        let b: FlightBody = f.body(of: f.segB) ?? f.stack
        let aftY = Float(OrbitFrames.padPosition(b.position, time: f.time).y)
        let near: Float = 1 - min(max((aftY - 40) / 100, 0), 1)                   // the plume stops reaching the trench
        let wind = Vec3(1.2, 0, 0.4)                                               // light Gulf breeze (as the stand)
        func surf(_ x: Float) -> Float { Float(LaunchMount.deflectorHeight(x: Double(x))) }

        // 0. solid water: ropes of liquid shot out of the rib nozzles and the header, arcing and falling back, bursting
        //    into spray where they land (Particles.metal kind 8: glassy streaks that refract the pad behind them)
        particles.emit(.water, rate: 380 * flow, dt: fdt) { r in
            let side: Float = r.unit() < 0.5 ? -1 : 1
            let nozzle = Float(Int(r.unit() * 9)) / 8                                  // nine nozzle rows down each ramp
            let x: Float = run * (0.08 + 0.72 * nozzle)
            let y: Float = surf(x) + 0.15
            let row = Float(Int(r.unit() * 14)) / 13                                   // fourteen nozzles across
            let z: Float = (row * 2 - 1) * (tw - 0.4) + r.signed() * 0.05
            let dx: Float = 0.05
            let slope: Float = (surf(x + dx) - surf(max(x - dx, 0))) / (2 * dx)
            let nrm: Vec3 = simd_normalize(Vec3(-side * slope, 1, 0))
            // each nozzle a tight jet (small spread), all pulsing a little with the pumps
            let sp: Float = 15 + 3 * r.unit()
            let aim = simd_normalize(nrm * 1.0 + Vec3(side * 0.55, 0, 0) + Vec3(r.signed() * 0.03, 0, r.signed() * 0.03))
            return Particle(pos: c + Vec3(side * x, y, z), vel: aim * sp, age: 0, life: 2.2,
                            size0: 0.07 + 0.03 * r.unit(), size1: 0.11 + 0.05 * r.unit(), kind: .water, rot: 0, seed: r.unit())
        }
        particles.emit(.water, rate: 200 * flow, dt: fdt) { r in
            let z: Float = r.signed() * (tw - 0.5)
            let vel = Vec3(r.signed() * 2.0, 22 + 6 * r.unit(), r.signed() * 1.6)
            return Particle(pos: c + Vec3(r.signed() * 0.3, crest + 0.5, z), vel: vel, age: 0, life: 4.0,
                            size0: 0.10, size1: 0.16 + 0.06 * r.unit(), kind: .water, rot: 0, seed: r.unit())
        }
        // 1. spray torn off the ribbed ramps: white water thrown off the rib surface, along the surface normal
        particles.emit(.spray, rate: 180 * flow, dt: fdt) { r in
            let side: Float = r.unit() < 0.5 ? -1 : 1
            let u: Float = 0.04 + 0.8 * r.unit()
            let x: Float = run * u * u
            let y: Float = surf(x) + 0.12
            let z: Float = r.signed() * (tw - 0.3)
            let dx: Float = 0.05
            let slope: Float = (surf(x + dx) - surf(max(x - dx, 0))) / (2 * dx)
            let nrm: Vec3 = simd_normalize(Vec3(-side * slope, 1, 0))
            let sp: Float = 6 + 12 * r.unit()
            let vel: Vec3 = nrm * sp + Vec3(side * (2 + 6 * r.unit()), 0, r.signed() * 1.5)
            return Particle(pos: c + Vec3(side * x, y, z), vel: vel, age: 0, life: 1.0 + r.unit() * 1.0, size0: 0.25, size1: 1.1 + r.unit(),
                            kind: .spray, rot: r.unit() * 6.28, seed: r.unit())
        }
        // 2. the header manifold on the crest: spray fanning out round the water column through the engine opening
        particles.emit(.spray, rate: 110 * flow, dt: fdt) { r in
            let z: Float = r.signed() * (tw - 0.5)
            let lift: Float = 16 + 14 * r.unit()
            let vel = Vec3(r.signed() * 4.5, lift, r.signed() * 3.5)
            return Particle(pos: c + Vec3(r.signed() * 0.4, crest + 0.5, z), vel: vel, age: 0, life: 1.6 + r.unit() * 1.4,
                            size0: 0.4, size1: 1.8 + 1.4 * r.unit(), kind: .spray, rot: r.unit() * 6.28, seed: r.unit())
        }
        // 3. mist hanging along the ribs (cold water spray: sinks, spreads)
        particles.emit(.vapor, rate: 45 * flow, dt: fdt) { r in
            let side: Float = r.unit() < 0.5 ? -1 : 1
            let x: Float = run * (0.1 + 0.8 * r.unit())
            let pos = c + Vec3(side * x, surf(x) + 1.0 + r.unit() * 2.0, r.signed() * (tw - 1))
            return Particle(pos: pos, vel: Vec3(side * (2 + 3 * r.unit()), 1.0 + r.unit(), r.signed()), age: 0, life: 3 + 2 * r.unit(),
                            size0: 1.2, size1: 4.5 + 3 * r.unit(), kind: .vapor, rot: r.unit() * 6.28, seed: r.unit())
        }
        guard fire > 0.05 && near > 0.02 else { return }
        // 4. exhaust + water: steam blasting down the trench and out both ends, then billowing up over the apron
        let s: Float = fire * flow * near
        particles.emit(.cloud, rate: 70 * s, dt: fdt) { r in
            let side: Float = r.unit() < 0.5 ? -1 : 1
            let x: Float = 6 + 50 * r.unit()
            let y: Float = Float(LaunchMount.trenchFloorHeight(x: Double(x))) + 2 + 5 * r.unit()
            let sp: Float = 30 + 40 * r.unit()
            let vel = Vec3(side * sp, 4 + 10 * r.unit(), r.signed() * 3) + wind
            return Particle(pos: c + Vec3(side * x, max(y, fl + 2), r.signed() * (tw - 2)), vel: vel, age: 0, life: 7 + 6 * r.unit(),
                            size0: 6, size1: 22 + 14 * r.unit(), kind: .cloud, rot: r.unit() * 6.28, seed: r.unit())
        }
        // out of the trench mouths: the cloud wall rolling across the pad
        particles.emit(.cloud, rate: 40 * s, dt: fdt) { r in
            let side: Float = r.unit() < 0.5 ? -1 : 1
            let x: Float = Float(LaunchMount.trenchHalfLength) - 6 + 10 * r.unit()
            let vel = Vec3(side * (14 + 18 * r.unit()), 6 + 10 * r.unit(), r.signed() * 10) + wind
            return Particle(pos: c + Vec3(side * x, 2 + 4 * r.unit(), r.signed() * 10), vel: vel, age: 0, life: 9 + 7 * r.unit(),
                            size0: 10, size1: 30 + 18 * r.unit(), kind: .cloud, rot: r.unit() * 6.28, seed: r.unit())
        }
        // steam welling up through the engine opening / around the plinth edges while the vehicle is still close
        particles.emit(.cloud, rate: 22 * s, dt: fdt) { r in
            let a: Float = r.unit() * 6.2832
            let rr: Float = 10 + 9 * r.unit()
            let pos = c + Vec3(cosf(a) * rr, 8 + 10 * r.unit(), sinf(a) * rr)
            let vel = Vec3(cosf(a) * (6 + 8 * r.unit()), 5 + 8 * r.unit(), sinf(a) * (6 + 8 * r.unit())) + wind
            return Particle(pos: pos, vel: vel, age: 0, life: 6 + 5 * r.unit(), size0: 6, size1: 18 + 10 * r.unit(),
                            kind: .cloud, rot: r.unit() * 6.28, seed: r.unit())
        }
    }

    // MARK: impingement / collision surfaces of the TSR pad

    /// The trench cut, the plinth piers and the deflector (as steps) in world coordinates: the plume raycast /
    /// clip and the GPU particle collisions (ShaderCommon.h siteSDF) use these.
    func padImpingementSurfaces() -> [ImpingementSurface] {
        let c = LaunchPadSite.center
        let fl = LaunchMount.trenchFloor
        let tl = LaunchMount.trenchHalfLength
        let twMid = 0.5 * (LaunchMount.trenchHalfWidth + LaunchMount.trenchTopHalfWidth)
        var s: [ImpingementSurface] = [
            .groundWithTrench(trenchCenter: c + DVec3(0, fl / 2, 0), trenchHalf: DVec3(tl, -fl / 2, twMid)),
        ]
        let ph = LaunchMount.plinthHalf, tw = LaunchMount.trenchHalfWidth
        let top = LaunchMount.deckTop - LaunchMount.deckSteel
        for zs in [-1.0, 1.0] {
            let zc: Double = zs * (tw + ph) / 2
            s.append(.box(center: c + DVec3(0, (fl + top) / 2, zc), halfExtents: DVec3(ph, (top - fl) / 2, (ph - tw) / 2)))
        }
        let cuts: [Double] = [0, 1.5, 4, 8, 14, LaunchMount.deflectorRun]
        for xs in [-1.0, 1.0] {
            for i in 0..<(cuts.count - 1) {
                let x0 = cuts[i], x1 = cuts[i + 1]
                let hTop: Double = LaunchMount.deflectorHeight(x: (x0 + x1) / 2)
                s.append(.box(center: c + DVec3(xs * (x0 + x1) / 2, (fl + hTop) / 2, 0), halfExtents: DVec3((x1 - x0) / 2, (hTop - fl) / 2, tw)))
            }
        }
        return s
    }
}
