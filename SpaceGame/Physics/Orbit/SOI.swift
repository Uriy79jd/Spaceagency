// SOI.swift — patched conics: which body a trajectory is referenced to (sphere-of-influence test with hysteresis),
// the per-body OrbitTrack the flight sim keeps (reference body + osculating elements, refreshed every step), the
// patched-conic gravity in the sim's ECI frame, and next-SOI-encounter prediction for the planner / map.
// Depends on: CelestialBody (bodies, MoonEphemeris, GravityModel), OrbitalElements (elements, Kepler).
// Foundation + simd only. Mirrored in tools/tsr_harness/orbit_model.py.
//
// Frames. Integration stays in the sim's Earth-centred inertial frame in double precision (at lunar distance the
// position ulp is ~6e-8 m, so no loss), which is what the renderer's pad-frame / floating-origin path consumes.
// Switching the reference body rebases everything *derived*: gravity is the reference body's (+ the Moon's own ECI
// acceleration, so the Moon-relative motion is exactly the patched-conic Kepler orbit), and elements, altitude,
// Ap/Pe and the map line are taken from the state relative to the reference body (r − r☾, v − v☾).

import Foundation
import simd

enum SOI {
    /// Relative hysteresis on the SOI boundary (66 km on the Moon's) so a trajectory grazing it does not flap.
    static let hysteresis = 1e-3
    /// Closer to the Earth than this (m) the Moon's SOI cannot be reached this step: skip the ephemeris entirely.
    static let moonCheckRadius: Double = MoonEphemeris.semiMajorAxis * (1 - MoonEphemeris.eccentricity) - CelestialBody.moon.soiRadius * 1.01

    /// Reference body for an ECI position at time t, given the current one (nil = first assignment, no hysteresis).
    static func reference(for p: DVec3, current: BodyID?, moon: () -> BodyState) -> BodyID {
        if current != .moon && simd_length(p) < moonCheckRadius { return .earth }
        let d: Double = simd_length(p - moon().position)
        let soi: Double = CelestialBody.moon.soiRadius
        switch current {
        case .moon?: return d > soi * (1 + hysteresis) ? .earth : .moon
        case .earth?: return d < soi * (1 - hysteresis) ? .moon : .earth
        case nil: return d < soi ? .moon : .earth
        }
    }

    /// Patched-conic gravity (m/s², ECI) at ECI position p for a trajectory referenced to `ref`.
    static func acceleration(_ p: DVec3, reference ref: BodyID, moon: BodyState?, model: GravityModel) -> DVec3 {
        if ref == .moon, let m = moon {
            let rel: DVec3 = p - m.position
            return model.acceleration(rel, body: CelestialBody.moon) + MoonEphemeris.acceleration(m)
        }
        return model.acceleration(p, body: CelestialBody.earth)
    }

    /// State of an ECI (r, v) relative to the reference body.
    static func relative(_ r: DVec3, _ v: DVec3, reference ref: BodyID, moon: BodyState?) -> (r: DVec3, v: DVec3) {
        if ref == .moon, let m = moon { return (r - m.position, v - m.velocity) }
        return (r, v)
    }

    /// A predicted SOI change along the current Kepler conic.
    struct Encounter: Equatable {
        var body: BodyID                // body whose SOI is entered (.moon) or left for (.earth)
        var time: Double                // sim time of the crossing
        var elements: OrbitalElements   // osculating elements about the new reference just after the crossing
    }

    /// Next SOI change of a trajectory referenced to `ref`, along its Kepler conic, within `horizon` seconds of
    /// time t (sampled, then bisected to ~1 s). Earth-referenced: first entry into the Moon's SOI. Moon-referenced:
    /// the exit (r = SOI) when the lunar orbit is open or reaches past the SOI. nil when none within the horizon.
    static func nextEncounter(r: DVec3, v: DVec3, time t: Double, reference ref: BodyID, horizon: Double) -> Encounter? {
        if ref == .moon {
            let m0 = MoonEphemeris.state(at: t)
            let rel = (r - m0.position, v - m0.velocity)
            let mu = CelestialBody.moon.mu
            let soi = CelestialBody.moon.soiRadius * (1 + hysteresis)
            let el = OrbitalElements.compute(rel.0, rel.1, mu: mu, bodyRadius: CelestialBody.moon.radius, reference: .moon)
            if let ra = el.apoapsisRadius, ra < soi { return nil }
            if el.impacts { return nil }
            func dist(_ dt: Double) -> Double { simd_length(Kepler.propagate(rel.0, rel.1, dt: dt, mu: mu).r) }
            let step: Double = max(60, min(3600, horizon / 400))
            var a = 0.0
            while a < horizon {
                let b: Double = min(a + step, horizon)
                if dist(b) > soi {
                    var lo = a, hi = b
                    while hi - lo > 1 { let mid = (lo + hi) / 2; if dist(mid) > soi { hi = mid } else { lo = mid } }
                    let s = Kepler.propagate(rel.0, rel.1, dt: hi, mu: mu)
                    let mh = MoonEphemeris.state(at: t + hi)
                    let er: DVec3 = s.r + mh.position, ev: DVec3 = s.v + mh.velocity
                    let elE = OrbitalElements.from(er, ev, body: CelestialBody.earth)
                    return Encounter(body: .earth, time: t + hi, elements: elE)
                }
                a = b
            }
            return nil
        }
        let mu = CelestialBody.earth.mu
        let el = OrbitalElements.from(r, v, body: CelestialBody.earth)
        if el.impacts { return nil }
        // cannot reach the Moon's SOI when the whole conic stays inside the inner check radius
        if let ra = el.apoapsisRadius, ra < moonCheckRadius { return nil }
        let soi = CelestialBody.moon.soiRadius * (1 - hysteresis)
        func gap(_ dt: Double) -> Double {
            let s = Kepler.propagate(r, v, dt: dt, mu: mu)
            return simd_length(s.r - MoonEphemeris.state(at: t + dt).position) - soi
        }
        // sample finely enough not to step over the SOI (≥ 132,000 km across, crossed at ≲ 3 km/s): ≤ 30 min
        let step: Double = max(60, min(1800, horizon / 2000))
        var a = 0.0
        var ga = gap(0)
        if ga < 0 { return nil }
        while a < horizon {
            let b: Double = min(a + step, horizon)
            let gb = gap(b)
            if gb < 0 {
                var lo = a, hi = b
                while hi - lo > 1 { let mid = (lo + hi) / 2; if gap(mid) < 0 { hi = mid } else { lo = mid } }
                let s = Kepler.propagate(r, v, dt: hi, mu: mu)
                let mh = MoonEphemeris.state(at: t + hi)
                let elM = OrbitalElements.from(s.r - mh.position, s.v - mh.velocity, body: CelestialBody.moon)
                return Encounter(body: .moon, time: t + hi, elements: elM)
            }
            a = b
            ga = gb
        }
        return nil
    }
}

/// What the flight sim tracks per body for orbital mechanics (FlightBody.orbit): its patched-conic reference body
/// and the osculating elements about it, refreshed every fixed step (FlightSim.updateOrbits).
struct OrbitTrack: Equatable {
    var reference: BodyID = .earth
    var assigned = false                        // false until the first update (then the SOI test uses hysteresis)
    var elements = OrbitalElements.none
    /// State relative to the reference body (ECI axes), as used for the elements.
    var relPosition = DVec3.zero
    var relVelocity = DVec3.zero
    var soiChanges = 0
    var lastSOIChange: Double? = nil
    /// Touched down on an airless body (crude contact: held on the surface, moving with it).
    var surfaceContact = false
}
