// CelestialBody.swift — the bodies the flight sim knows (Earth, Moon), their physical constants, the Moon's Keplerian
// ephemeris in the sim's Earth-centred inertial frame, and the gravity model (point mass + optional Earth J2).
// Depends on: MathUtil (DVec3, clampd), OrbitFrames (μ⊕, R⊕ — the flight sim's sphere).
// Foundation + simd only. Mirrored in tools/tsr_harness/orbit_model.py (same constants, same order of operations).
//
// Frame: the flight sim's ECI (z = Earth spin axis, x through the pad meridian at sim time 0). The Moon's elements are
// given in that frame at sim time 0; the epoch is a game epoch, not a calendar date. Its node is placed so a due-east
// launch from Starbase lands ~2.6° from the lunar orbit plane (a reachable Moon without a big plane change).

import Foundation
import simd

/// Which body a trajectory is referenced to (patched conics: exactly one at a time).
enum BodyID: String, Equatable, CaseIterable {
    case earth, moon

    var body: CelestialBody { self == .earth ? CelestialBody.earth : CelestialBody.moon }
}

struct CelestialBody: Equatable {
    let id: BodyID
    let name: String
    /// Gravitational parameter GM (m³/s²).
    let mu: Double
    /// Mass (kg).
    let mass: Double
    /// Surface radius the sim flies against (m). Earth: the sim's 6,371 km mean sphere (OrbitFrames.earthRadius).
    let radius: Double
    /// Sidereal rotation rate (rad/s) about its spin axis (ECI z for both; the Moon's ~1.5° axis tilt is ignored).
    let rotationRate: Double
    /// Second zonal harmonic and the equatorial radius it is normalised to (J2 = 0: point mass).
    let j2: Double
    let j2Radius: Double
    /// Sphere-of-influence radius (m) around this body; Earth's is unbounded in this two-body system.
    let soiRadius: Double
    /// Height (m) above the surface where the atmosphere ends (0 = airless). Information for the HUD / planner only.
    let atmosphereTop: Double

    static let earth = CelestialBody(id: .earth, name: "Earth", mu: OrbitFrames.mu, mass: 5.9722e24,
                                     radius: OrbitFrames.earthRadius, rotationRate: OrbitFrames.earthRate,
                                     j2: 1.08262668e-3, j2Radius: 6_378_137.0, soiRadius: Double.infinity,
                                     atmosphereTop: 140_000)

    /// SOI = a · (m / M)^0.4 (Laplace), a = the Moon's semi-major axis: ≈ 66,180 km.
    static let moon = CelestialBody(id: .moon, name: "Moon", mu: 4.9048695e12, mass: 7.342e22, radius: 1_737_400.0,
                                    rotationRate: 2.6616995e-6, j2: 0, j2Radius: 1_737_400.0,
                                    soiRadius: MoonEphemeris.semiMajorAxis * pow(7.342e22 / 5.9722e24, 0.4),
                                    atmosphereTop: 0)
}

/// Body state (position, velocity) in the sim's ECI frame.
struct BodyState: Equatable {
    var position: DVec3
    var velocity: DVec3
    static let origin = BodyState(position: .zero, velocity: .zero)
}

/// Simple Keplerian ephemeris of the Moon about the Earth (two-body, μ = μ⊕ + μ☾, fixed elements). The real Moon's
/// node regresses every 18.6 years and its orbit is perturbed by the Sun by up to ~5,000 km; neither matters for
/// the flights here.
enum MoonEphemeris {
    static let semiMajorAxis = 384_400_000.0                // m
    static let eccentricity = 0.0549
    static let inclination = 28.58 * Double.pi / 180        // to the Earth's equator (max of the 18.3…28.6° cycle)
    static let longitudeOfNode = 270.0 * Double.pi / 180    // ≈ a due-east Starbase launch at sim time 0
    static let argumentOfPeriapsis = 318.15 * Double.pi / 180
    static let meanAnomalyAtEpoch = 135.0 * Double.pi / 180
    static let mu = OrbitFrames.mu + 4.9048695e12
    static let meanMotion = (mu / (semiMajorAxis * semiMajorAxis * semiMajorAxis)).squareRoot()   // ≈ 27.28 d period

    /// Perifocal basis: P toward periapsis, Q 90° ahead in the orbit plane (ECI).
    static let basis: (p: DVec3, q: DVec3) = {
        let cO = cos(longitudeOfNode), sO = sin(longitudeOfNode)
        let cw = cos(argumentOfPeriapsis), sw = sin(argumentOfPeriapsis)
        let ci = cos(inclination), si = sin(inclination)
        let p = DVec3(cO * cw - sO * sw * ci, sO * cw + cO * sw * ci, sw * si)
        let q = DVec3(-cO * sw - sO * cw * ci, -sO * sw + cO * cw * ci, cw * si)
        return (p, q)
    }()

    /// Orbit normal of the Moon (unit, ECI).
    static let normal: DVec3 = simd_cross(basis.p, basis.q)

    /// Position + velocity of the Moon (ECI) at sim time t.
    static func state(at t: Double) -> BodyState {
        let e = eccentricity, a = semiMajorAxis
        var m = (meanAnomalyAtEpoch + meanMotion * t).truncatingRemainder(dividingBy: 2 * Double.pi)
        if m < 0 { m += 2 * Double.pi }
        let E = Kepler.eccentricAnomaly(meanAnomaly: m, eccentricity: e)
        let cE = cos(E), sE = sin(E)
        let b = (1 - e * e).squareRoot()
        let xp: Double = a * (cE - e)
        let yp: Double = a * b * sE
        let r: Double = a * (1 - e * cE)
        let k: Double = (mu * a).squareRoot() / r
        let vx: Double = -k * sE
        let vy: Double = k * b * cE
        let bs = basis
        return BodyState(position: bs.p * xp + bs.q * yp, velocity: bs.p * vx + bs.q * vy)
    }

    /// The Moon's ECI acceleration (two-body, from the ephemeris): the frame acceleration a craft in the Moon's SOI
    /// shares, so that its Moon-relative motion is the patched-conic Kepler orbit about the Moon.
    static func acceleration(_ s: BodyState) -> DVec3 {
        let r = simd_length(s.position)
        return s.position * (-mu / (r * r * r))
    }
}

/// Gravity: point mass of the reference body, Earth J2 when enabled, uniform-sphere interior below the surface (no
/// singularity if something tunnels). Patched conics: only the reference body pulls (plus, in the Moon's SOI, the
/// frame acceleration that keeps the motion Moon-relative).
struct GravityModel: Equatable {
    /// The toggle (Ren: "J2 oblateness, toggleable constant"). Flip to false for a pure point-mass Earth.
    static let j2Enabled = true
    static let standard = GravityModel(j2: GravityModel.j2Enabled)

    var j2: Bool

    /// Acceleration (m/s²) at `rel` = position relative to `body`'s centre (ECI axes).
    func acceleration(_ rel: DVec3, body: CelestialBody) -> DVec3 {
        let r2: Double = simd_dot(rel, rel)
        let r: Double = r2.squareRoot()
        let R: Double = body.radius
        if r < R {
            // inside the body (never in normal flight): uniform sphere, finite at the centre
            return rel * (-body.mu / (R * R * R))
        }
        let r3: Double = r2 * r
        var a: DVec3 = rel * (-body.mu / r3)
        if j2 && body.j2 != 0 {
            a += GravityModel.j2Acceleration(rel, mu: body.mu, j2: body.j2, re: body.j2Radius)
        }
        return a
    }

    /// J2 perturbation (z = spin axis): a = 3/2 J2 μ Re² / r⁵ · (x(5z²/r² − 1), y(5z²/r² − 1), z(5z²/r² − 3)).
    static func j2Acceleration(_ p: DVec3, mu: Double, j2: Double, re: Double) -> DVec3 {
        let r2: Double = simd_dot(p, p)
        let r: Double = r2.squareRoot()
        let r5: Double = r2 * r2 * r
        let k: Double = 1.5 * j2 * mu * re * re / r5
        let zz: Double = 5 * p.z * p.z / r2
        let ax: Double = k * p.x * (zz - 1)
        let ay: Double = k * p.y * (zz - 1)
        let az: Double = k * p.z * (zz - 3)
        return DVec3(ax, ay, az)
    }
}
