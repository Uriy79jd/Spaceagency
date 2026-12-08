// FlightSim+Failure.swift — the ONE entry point for a part giving way in flight: `partFailed(_:section:cause:)`.
// Callers: entry heating (overheat, ablator burn-through, FlightSim+Heating), water (slamming breach / break-up,
// FlightWater via FlightSim+Dynamics), ground impact (FlightSim+Crash: .impact; an impact / slam break-up → crashBreakup). MERGE HOOK: the structure / joint-failure system (phys-rigid-aero) should call
// this same function for structural overload so every failure takes one path (events, engine loss, wreck state,
// separation through the existing staging code).
// What a failure does:
//  - engine section (HullSection.structural == false, kind .engine): the segment's engines are lost (shut down,
//    disabled); the stage flies on.
//  - non-structural cargo (the banana): flagged only.
//  - structural section: the segment is a wreck (SegmentEnv.destroyed); if it is a piece the staging code can already
//    separate (a fairing half still attached → separateFairing; the payload before deployment → payloadSeparation),
//    it leaves through that existing path. A failed booster / upper stage still in the stack stays attached here —
//    splitting the stack at a failed joint is the structure system's call (it owns joint failure).
//  - slamming breach (cause .breach): the section floods (Hydro.SectionWater.breached), nothing else.
// Depends on: SegmentEnv (FlightEnvironment.swift), FlightSim+Staging. Foundation + simd only.

import Foundation
import simd

/// Why a part gave way.
enum PartFailureCause: Equatable {
    case overheat(kelvin: Double)              // skin past its material's failure temperature
    case burnThrough                           // ablator / tiles gone, carrier structure past its limit
    case slam(pascal: Double)                  // water impact pressure past 2 × the section's limit: broken up
    case breach(pascal: Double)                // water impact past the limit: holed, floods
    case structural(String)                    // reserved for the structure system (joint / load failure)
    case impact(speed: Double)                 // ground impact past the section's limit (FlightSim+Crash, CrashTuning)

    var label: String {
        switch self {
        case .overheat(let k): return String(format: "overheated (%.0f K)", k)
        case .burnThrough: return "heat shield burnt through"
        case .slam(let p): return String(format: "broke up on water impact (%.1f MPa)", p / 1e6)
        case .breach(let p): return String(format: "holed on water impact (%.1f MPa)", p / 1e6)
        case .structural(let why): return why
        case .impact(let v): return String(format: "destroyed on ground impact (%.0f m/s)", v)
        }
    }
}

/// One logged failure (FlightSim.failures; the event log carries the text too).
struct PartFailure: Equatable {
    var time: Double
    var segment: String
    var section: String
    var cause: PartFailureCause
}

extension FlightSim {

    /// A hull section of `seg` failed. Safe to call more than once for the same section (later calls only log).
    func partFailed(_ seg: FlightSegment, section k: Int, cause: PartFailureCause) {
        let env = segmentEnv(seg)
        guard k >= 0, k < env.sections.count else { return }
        let sec = env.sections[k]
        failures.append(PartFailure(time: time, segment: seg.name, section: sec.name, cause: cause))
        if case .breach = cause {
            if !env.water[k].breached {
                env.water[k].breached = true
                event("partFailed", "\(sec.name) \(cause.label): flooding")
            }
            return
        }
        env.water[k].broken = true
        env.skins[k].failed = true
        if sec.kind == .engine {
            var lost = 0
            var burnt = 0.0
            for e in engines where e.segment === seg || e.segment.name == seg.name {
                let y: Double = e.slot.exit.y
                guard y >= sec.y0 - 0.5 && y <= sec.y1 + 0.5 else { continue }
                let off: Double = simd_length(SIMD2<Double>(e.slot.pivot.x, e.slot.pivot.z) - sec.axisOffset)
                guard off <= max(sec.r0, sec.r1) + 0.1 else { continue }
                if e.enabled || e.running { lost += 1 }
                e.enabled = false
                e.sim.requestShutdown()
                burnt += 0.5 * e.sim.def.massKg               // bells / nozzle extensions melted or torn off
            }
            if case .overheat = cause { env.massLoss += burnt }
            event("partFailed", "\(sec.name) \(cause.label)" + (lost > 0 ? ": \(lost) engine\(lost == 1 ? "" : "s") lost" : ""))
            if case .impact(let v) = cause { crashCrushed(seg, section: k, speed: v) }      // CRASH HOOK (FlightSim+Crash)
            return
        }
        guard sec.structural else {
            event("partFailed", "\(sec.name) \(cause.label)")
            return
        }
        let first = !env.destroyed
        env.destroyed = true
        event("partFailed", "\(sec.name) \(cause.label)" + (first ? ": \(seg.name) breaks up" : ""))
        guard first else { return }
        // CRASH HOOK (FlightSim+Crash): an impact / slamming break-up explodes (fireball from the propellant left,
        // debris); the segment is shattered (not drawn, its body parked). Heat / structural failures do not.
        switch cause {
        case .impact, .slam:
            crashBreakup(seg, cause: cause)
            return
        default: break
        }
        // leave through the existing separation paths where the sequence already knows how to split
        if seg.name.hasPrefix("fairing") && fairing == "attached" && body(of: segU) != nil {
            separateFairing(by: "breakup")
        } else if seg === segP && !payloadSep && body(of: segU)?.contains(segP) == true {
            payloadSeparation()
            event("payloadSep", "Payload torn loose (breakup)")
        }
    }

    /// Wreck / burn-up state of a segment by name (renderer: hide burnt-up pieces; UI: part state).
    func segmentDestroyed(_ name: String) -> Bool { segEnv[name]?.destroyed ?? false }
    func segmentBurnedUp(_ name: String) -> Bool { segEnv[name]?.burnedUp ?? false }
}
