// FlightSim+Water.swift — the FlightSim side of the water system: engines at / under the surface (no thrust from a
// submerged nozzle, flame-out once fully under) and slamming damage (SectionWater.slamNow from FlightWater.forces →
// breach above the section's limit, break-up above twice it, through partFailed).
// Depends on: FlightWater, Hydro, SegmentEnv / BodyLayout, FlightSim+Failure. Foundation + simd only.

import Foundation
import simd

extension FlightSim {

    /// Fully submerged this long (s) → the engine floods out.
    static let floodOutTime = 0.2

    /// Share of every engine's nozzle exit under water (FlightSim.engineWater), once per step before integrating.
    func updateEngineWater(_ dt: Double) {
        for (k, e) in engines.enumerated() {
            guard let b = body(of: e.segment), b.altitude - b.length < 50 else {
                engineWater[k] = 0
                engineFlooded[k] = 0
                continue
            }
            let pv = e.slot.pivot
            let exitLocal: DVec3 = pv + simd_act(e.sim.gimbal.rotation, e.slot.exit - pv)
            let p: DVec3 = b.toWorld(e.segment.toBody(exitLocal))
            let r: Double = e.sim.def.exitDiameterM / 2
            let sub: Double = FlightWater.submersion(p, radius: r, time: time, waveTime: waveClock, padOrigin: waveOrigin)
            engineWater[k] = sub
            if sub >= 0.999 {
                engineFlooded[k] += dt
                if engineFlooded[k] >= FlightSim.floodOutTime && e.sim.thrust > 0 {
                    e.sim.requestShutdown()
                    event("engineOut", "\(e.id) flooded: flame-out under water")
                }
            } else {
                engineFlooded[k] = 0
            }
        }
    }

    /// Slamming pressures of this step → damage (breach / break-up) per hull section.
    func waterDamage(_ b: FlightBody) {
        guard let L = layouts[ObjectIdentifier(b)] else { return }
        for it in L.items {
            let w = it.env.water[it.section]
            guard w.slamNow > 0, !w.broken else { continue }
            let sec = it.env.sections[it.section]
            let lim: Double = sec.material.slamPa
            let seg = b.segments[it.segment]
            if w.slamNow > 2 * lim {
                partFailed(seg, section: it.section, cause: .slam(pascal: w.slamNow))
            } else if w.slamNow > lim && !w.breached {
                partFailed(seg, section: it.section, cause: .breach(pascal: w.slamNow))
            }
        }
    }
}
