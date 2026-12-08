// CrashModel.swift — the crash / explosion model of the flight sim (Ren 2026-12-08: "a rocket upon hitting the ground
// hard or water explodes realistically with parts flying and fire"). Pure data + physics, no FlightSim access:
//  - CrashTuning: impact-speed limits per hull-section kind (tanks / engines low, landing legs high), what an impact
//    passes on to the rest of the segment, debris budget.
//  - CrashFireball: fireball size / duration / soot from the propellant left on board (CCPS fireball correlations:
//    D = 5.8 M^(1/3) m, t = 0.45 M^(1/3) s below 30 t, 2.6 M^(1/6) s above; methalox burns bright orange with little
//    soot, kerolox sooty, hydrolox pale). Water impacts make a smaller fireball (the sea quenches and mixes it).
//  - CrashEvent: what the renderer / audio get (pad frame, Earth-fixed).
//  - CrashDebris + CrashDebrisSim: debris rigid bodies (oriented boxes) in the Earth-fixed pad frame: gravity, ground
//    (PlanetSurface, the one height function the terrain is built from) with restitution / friction / rolling, water
//    (FlightWater surface incl. swell: buoyancy, drag; floaters bob, sinkers go down), sleeping once settled.
// The sim side (detection, partFailed hook, spawning, stepping) is FlightSim+Crash.swift. Foundation + simd only.

import Foundation
import simd

enum CrashTuning {
    /// Impact speed (m/s, normal to the ground at the struck point) a hull section of this kind survives.
    static func limit(_ k: HullSection.Kind) -> Double {
        switch k {
        case .engine: return 7          // bells / thrust structure crush first
        case .tank: return 9            // pressurised thin-wall barrels: buckle + rupture
        case .nose, .payload: return 9
        case .fairing: return 15        // light composite: little momentum
        case .body: return 10
        case .skirt, .interstage, .adapter, .shield: return 12
        }
    }
    /// Landing legs (an assembly with landingLeg parts): what the base survives, and the stroke (m/s) the crush cores
    /// take out before the rest of the segment feels the hit.
    static let legLimit = 14.0
    static let legStroke = 6.0
    /// Share of the impact speed a crushing engine section passes on to the structure above it.
    static let engineTransmit = 0.8
    /// Below this approach speed (m/s) nothing is evaluated (soft landings never reach the per-section check).
    static let evaluateAbove = 5.0
    /// Debris budget: pieces alive at once, pieces per destroyed segment.
    static let maxDebris = 48
    static let minPieces = 5
    static let maxPieces = 18
    /// Propellant (kg) below which a breakup makes no fireball (sparks, dust, debris only).
    static let minFireballKg = 40.0
    /// Share of the chemical energy that ends up as debris kinetic energy (fragment throw); clamped speeds.
    static let throwEfficiency = 0.0015
    static let throwMin = 6.0
    static let throwMax = 55.0
    /// Debris that never settles is put to sleep after this long (s).
    static let debrisMaxAwake = 150.0
}

/// Fireball of a crash, from the propellant on board.
struct CrashFireball: Equatable {
    var diameter = 0.0          // m, maximum
    var duration = 0.0          // s, burning (expanding / rising) before it cools to smoke
    var soot = 0.0              // 0 clean … 1 black smoke
    var brightness = 0.0        // 0..1 flame luminosity (hydrolox ≈ 0.25: nearly invisible in daylight)
    var groundFire = 0.0        // s the spilled fuel keeps burning on the ground (0 on water)

    static let none = CrashFireball()

    /// Specific chemical energy of the propellant mixture (J per kg of oxidiser + fuel).
    static func specificEnergy(_ p: Propellant) -> Double {
        switch p {
        case .methalox: return 10.9e6       // 50 MJ/kg CH4 at O/F 3.6
        case .kerolox: return 12.8e6        // 43 MJ/kg RP-1 at O/F 2.36
        case .hydrolox: return 17.1e6       // 120 MJ/kg LH2 at O/F 6
        }
    }

    static func of(propellantKg m: Double, propellant p: Propellant, water: Bool) -> CrashFireball {
        guard m >= CrashTuning.minFireballKg else { return .none }
        let c: Double = cbrt(m)
        var d: Double = 5.8 * c
        var t: Double = m < 30_000 ? 0.45 * c : 2.6 * pow(m, 1.0 / 6.0)
        var f = CrashFireball()
        switch p {
        case .methalox: f.soot = 0.18; f.brightness = 1.0
        case .kerolox: f.soot = 0.85; f.brightness = 0.9
        case .hydrolox: f.soot = 0.0; f.brightness = 0.25
        }
        if water {
            d *= 0.6
            t *= 0.6
            f.soot *= 0.7                     // steam mixes in: greyer, whiter
        } else {
            let fuelShare: Double = min(m / 2_000, 1)
            f.groundFire = (12 + 30 * fuelShare) * (p == .hydrolox ? 0.3 : 1)
        }
        f.diameter = d
        f.duration = max(t, 1.2)
        return f
    }
}

enum CrashEventKind: String {
    case explosion          // a segment destroyed by an impact, with or without a fireball
    case crushed            // an engine section crushed (engines lost), the segment survives
    case debrisImpact       // a debris piece hit the ground hard (sparks / dust puff)
    case debrisSplash       // a debris piece entered the water fast
}

/// One crash event for the renderer / audio. Positions and vectors are in the pad frame (Earth-fixed: x east,
/// y up, z south, origin on the pad deck).
struct CrashEvent {
    var kind: CrashEventKind
    var time: Double
    var segment: String
    var position: DVec3
    var up: DVec3                       // local vertical at the impact
    var velocity: DVec3                 // ground-relative velocity of the piece before the impact
    var impactSpeed: Double
    var water: Bool
    var propellantKg: Double = 0
    var propellant: Propellant? = nil
    var fireball = CrashFireball.none
    var dryMass: Double = 0
    var energy: Double = 0              // J released (chemical; or the impact's kinetic energy without a fireball)
    var radius: Double = 1              // hull radius of the destroyed part (m)
}

enum DebrisKind: Int {
    case chunk = 0          // crumpled structure / ring frames
    case shell = 1          // curved tank-wall panel
    case bell = 2           // engine bell
    case panel = 3          // light composite panel (fairing)
}

/// One debris rigid body (oriented box), pad frame.
final class CrashDebris {
    let id: Int
    let kind: DebrisKind
    let segment: String
    let half: DVec3                     // box half extents (m), body frame
    let mass: Double
    let inertia: DVec3                  // principal (box) about the centre, body frame
    let density: Double                 // effective (air trapped in panels / bells counts): < 1,025 floats
    var position: DVec3                 // centre, pad frame
    var velocity: DVec3                 // pad frame (ground-relative)
    var orientation: simd_quatd         // body → pad frame
    var omega: DVec3                    // pad frame
    var burning: Double                 // s of flame left on the piece
    var heat: Double                    // 0..1 glow (renderer)
    var age = 0.0
    var stillTime = 0.0
    var sleeping = false                // at rest on the ground / seafloor
    var floating = false                // settled afloat: bobs on the swell kinematically
    var sunk = false                    // gone below the surface (hidden)
    var wet = false
    var touching = false
    var lastHit = -10.0

    init(id: Int, kind: DebrisKind, segment: String, half: DVec3, mass: Double, density: Double, position: DVec3,
         velocity: DVec3, orientation: simd_quatd, omega: DVec3, burning: Double, heat: Double) {
        self.id = id
        self.kind = kind
        self.segment = segment
        self.half = half
        self.mass = mass
        let s: DVec3 = half * 2
        let ix: Double = mass * (s.y * s.y + s.z * s.z) / 12
        let iy: Double = mass * (s.x * s.x + s.z * s.z) / 12
        let iz: Double = mass * (s.x * s.x + s.y * s.y) / 12
        inertia = DVec3(max(ix, 1e-3), max(iy, 1e-3), max(iz, 1e-3))
        self.density = density
        self.position = position
        self.velocity = velocity
        self.orientation = orientation
        self.omega = omega
        self.burning = burning
        self.heat = heat
    }

    /// Settled for good (asleep, afloat or sunk).
    var settled: Bool { sleeping || floating || sunk }
    var volume: Double { 8 * half.x * half.y * half.z }
}

/// Crash state of one FlightSim (stored on the sim; FlightSim+Crash.swift drives it).
final class CrashState {
    var debris: [CrashDebris] = []
    var events: [CrashEvent] = []       // since the last take (GameEngine drains them every fixed step)
    var log: [CrashEvent] = []          // explosions + crushes this flight (harness / UI)
    var exploded = Set<String>()        // segments already turned into a fireball / debris
    /// Strongest ground strike per segment this step: ECI point, approach speed, contact normal (ECI).
    var strikes: [String: (point: DVec3, speed: Double, normal: DVec3)] = [:]
    var nextID = 0
    var rng: UInt64 = 0x9E37_79B9_7F4A_7C15
    var spawnedTotal = 0

    /// Deterministic uniform 0..1 (splitmix64): the harness and replays get the same debris.
    func unit() -> Double {
        rng = rng &+ 0x9E37_79B9_7F4A_7C15
        var z: UInt64 = rng
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z = z ^ (z >> 31)
        return Double(z >> 11) / Double(1 << 53)
    }
    func signed() -> Double { unit() * 2 - 1 }
    func randomUnit() -> DVec3 {
        let zz: Double = signed()
        let a: Double = unit() * 2 * Double.pi
        let r: Double = (max(0, 1 - zz * zz)).squareRoot()
        return DVec3(r * cos(a), zz, r * sin(a))
    }
}

/// Debris rigid-body integration (pad frame, Earth-fixed; Coriolis / centrifugal ignored over a debris lifetime).
enum CrashDebrisSim {
    static let g = 9.81
    static let restitution = 0.28
    static let mu = 0.55
    static let sleepSpeed = 0.3
    static let sleepRate = 0.4
    static let sleepTime = 0.8
    static let sinkDepth = 25.0          // m below the surface: out of sight, settled
    static let rhoWater = FlightWater.rho

    /// Earth-centred, Earth-fixed point of a pad-frame point (what PlanetSurface / FlightWater take).
    @inline(__always) static func earthFixed(_ p: DVec3) -> DVec3 { p + DVec3(0, OrbitFrames.earthRadius, 0) }

    /// Local vertical (pad frame) at a pad-frame point.
    static func up(_ p: DVec3) -> DVec3 { simd_normalize(earthFixed(p)) }

    /// Ground below a pad-frame point: (height of p above it, ground normal, pad frame).
    static func ground(_ p: DVec3) -> (clearance: Double, normal: DVec3) {
        let q: DVec3 = earthFixed(p)
        let clr: Double = PlanetSurface.groundClearance(q)
        let n: DVec3 = PlanetSurface.groundNormal(q / simd_length(q))
        return (clr, n)
    }

    /// Water depth of a pad-frame point below the (swell) surface: > 0 under water, nil over land.
    static func waterDepth(_ p: DVec3, time t: Double, waveOrigin: DVec3) -> Double? {
        let q: DVec3 = earthFixed(p)
        guard let rs = FlightWater.surfaceRadius(q, padOrigin: waveOrigin, time: t) else { return nil }
        return rs - simd_length(q)
    }

    /// World-frame inverse inertia applied to a vector.
    @inline(__always) static func invI(_ d: CrashDebris, _ v: DVec3) -> DVec3 {
        let vb: DVec3 = simd_act(d.orientation.inverse, v)
        return simd_act(d.orientation, vb / d.inertia)
    }

    /// One fixed step of a debris piece. Returns a hard ground hit / fast water entry speed for events (0 = none).
    static func step(_ d: CrashDebris, dt: Double, time t: Double, waveOrigin: DVec3) -> (hit: Double, splash: Double) {
        d.age += dt
        d.burning = max(0, d.burning - dt)
        let cool: Double = d.wet ? dt / 2.5 : dt / 45
        d.heat = max(0, d.heat - cool)
        if d.sunk || d.sleeping { return (0, 0) }
        let up: DVec3 = CrashDebrisSim.up(d.position)
        let hMean: Double = (d.half.x + d.half.y + d.half.z) / 3
        if d.floating {
            // bob on the swell: centre held at the surface minus the draft (kinematic, no integration)
            if let depth = waterDepth(d.position, time: t, waveOrigin: waveOrigin) {
                let draft: Double = (2 * d.density / rhoWater - 1) * hMean
                d.position += up * (depth - draft)
            }
            return (0, 0)
        }
        var hitSpeed = 0.0
        var splashSpeed = 0.0
        // forces: gravity, water (buoyancy + drag), a little air drag
        var acc: DVec3 = -up * g
        var angDamp = 0.05
        let depth: Double? = waterDepth(d.position, time: t, waveOrigin: waveOrigin)
        var sub = 0.0
        if let dep = depth {
            sub = clampd((dep + hMean) / (2 * hMean), 0, 1)
            if sub > 0 {
                if !d.wet {
                    let vin: Double = -simd_dot(d.velocity, up)
                    if vin > 4 { splashSpeed = vin }
                    d.wet = true
                    d.burning = min(d.burning, 0.5)     // the sea puts the flames out
                }
                let buoy: Double = rhoWater / d.density * sub * g
                acc += up * buoy
                let area: Double = 4 * (d.half.x * d.half.y + d.half.y * d.half.z + d.half.x * d.half.z) / 3
                let vl: Double = simd_length(d.velocity)
                let drag: Double = 0.5 * rhoWater * 1.0 * area * vl * sub / d.mass
                acc -= d.velocity * min(drag, 0.9 / dt)
                angDamp = 1.5 * sub
                if dep > sinkDepth + hMean && d.density > rhoWater {
                    d.sunk = true
                    d.velocity = .zero
                    d.omega = .zero
                    return (0, 0)
                }
            }
        }
        let vAir: Double = simd_length(d.velocity)
        acc -= d.velocity * (0.002 * vAir)
        d.velocity += acc * dt
        d.omega *= max(0, 1 - angDamp * dt)
        d.position += d.velocity * dt
        let wl: Double = simd_length(d.omega)
        if wl > 1e-9 {
            let dq = simd_quatd(angle: wl * dt, axis: d.omega / wl)
            d.orientation = simd_normalize(dq * d.orientation)
        }
        // ground / seafloor: the box's 8 corners against the local ground plane under the centre
        let gr = ground(d.position)
        d.touching = false
        let reach: Double = simd_length(d.half)
        if gr.clearance < reach + 0.05 {
            let n: DVec3 = gr.normal
            // plane through the ground point below the centre (clearance is along the radial; close enough)
            let planeD: Double = gr.clearance * simd_dot(up, n)
            var maxPen = 0.0
            for pass in 0..<2 {
                for i in 0..<8 {
                    let c = DVec3(i & 1 == 0 ? -d.half.x : d.half.x, i & 2 == 0 ? -d.half.y : d.half.y, i & 4 == 0 ? -d.half.z : d.half.z)
                    let r: DVec3 = simd_act(d.orientation, c)
                    let dist: Double = planeD + simd_dot(r, n)
                    if dist >= 0 { continue }
                    d.touching = true
                    if pass == 0 { maxPen = max(maxPen, -dist) }
                    let vc: DVec3 = d.velocity + simd_cross(d.omega, r)
                    let vn: Double = simd_dot(vc, n)
                    if vn >= 0 { continue }
                    if pass == 0 { hitSpeed = max(hitSpeed, -vn) }
                    let rn: DVec3 = simd_cross(r, n)
                    let kN: Double = 1 / d.mass + simd_dot(simd_cross(invI(d, rn), r), n)
                    let e: Double = -vn > 2 ? restitution : 0
                    let jn: Double = -(1 + e) * vn / kN
                    var imp: DVec3 = n * jn
                    let vt: DVec3 = vc - n * vn
                    let vts: Double = simd_length(vt)
                    if vts > 1e-6 {
                        let tdir: DVec3 = vt / vts
                        let rt: DVec3 = simd_cross(r, tdir)
                        let kT: Double = 1 / d.mass + simd_dot(simd_cross(invI(d, rt), r), tdir)
                        let jt: Double = min(mu * jn, vts / kT)
                        imp -= tdir * jt
                    }
                    d.velocity += imp / d.mass
                    d.omega += invI(d, simd_cross(r, imp))
                }
            }
            if maxPen > 0 { d.position += n * (maxPen * 0.8) }
            if d.touching { d.omega *= max(0, 1 - 2.0 * dt) }        // rolling / scraping resistance
        }
        // settle
        let still: Bool = simd_length(d.velocity) < sleepSpeed && simd_length(d.omega) < sleepRate
        if d.touching && still {
            d.stillTime += dt
            if d.stillTime >= sleepTime { d.sleeping = true; d.velocity = .zero; d.omega = .zero }
        } else if sub > 0 && sub < 1 && d.density < rhoWater && abs(simd_dot(d.velocity, up)) < 0.4 && simd_length(d.velocity) < 1.2 {
            d.stillTime += dt
            if d.stillTime >= 2.0 { d.floating = true; d.velocity = .zero; d.omega = .zero }
        } else {
            d.stillTime = 0
        }
        if d.age > CrashTuning.debrisMaxAwake && !d.settled {
            if d.wet && d.density < rhoWater { d.floating = true } else if d.wet { d.sunk = true } else { d.sleeping = true }
            d.velocity = .zero
            d.omega = .zero
        }
        if hitSpeed > 0 && t - d.lastHit > 0.4 && hitSpeed > 8 { d.lastHit = t } else { hitSpeed = 0 }
        return (hitSpeed, splashSpeed)
    }
}
