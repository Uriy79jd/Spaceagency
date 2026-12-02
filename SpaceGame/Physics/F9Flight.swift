import Foundation
import simd

// TSR ("The Stainless Rocket") launch-to-orbit simulation. Foundation + simd only (portable; the renderer and UI read it).
//
// Earth-centred inertial frame (double precision): z = spin axis, x through the pad meridian at sim time 0. Spherical
// Earth (μ = 398600.4418 km³/s², R = 6371 km) rotating at ω⊕, US-1976 atmosphere co-rotating. Every separable piece
// is a 6-DOF rigid body (semi-implicit Euler at a fixed 50 Hz step): gravity, nine / one RaptorSim engines through
// their gimbals, cold-gas RCS, axial drag with the transonic rise, linear normal force at a centre of pressure,
// aerodynamic damping. Pad frame for rendering: x = east, y = up, z = south, origin on the pad deck.
//
// tools/tsr_harness/tsr_model.py is a line-by-line Python mirror (same constants, same order of operations).

enum F9Frames {
    static let mu = 398600.4418e9
    static let earthRadius = 6_371_000.0
    static let earthRate = 7.2921159e-5
    static let padLatitude = 25.9970 * Double.pi / 180      // Starbase, South Texas
    static let padLongitude = -97.1570 * Double.pi / 180
    static let mountHeight = 6.0                            // booster heat-shield plane on the launch mount
    static let up0 = DVec3(cos(padLatitude), 0, sin(padLatitude))
    static let east0 = DVec3(0, 1, 0)
    static let north0 = DVec3(-sin(padLatitude), 0, cos(padLatitude))
    static let south0 = -north0
    /// Body (x = east, y = up, z = south on the pad) → ECI at sim time 0.
    static let qPad0 = quatFromBasis(east0, up0, south0)

    /// Rotation whose columns are the images of the body x, y, z axes.
    static func quatFromBasis(_ xa: DVec3, _ ya: DVec3, _ za: DVec3) -> simd_quatd {
        let m00 = xa.x, m10 = xa.y, m20 = xa.z
        let m01 = ya.x, m11 = ya.y, m21 = ya.z
        let m02 = za.x, m12 = za.y, m22 = za.z
        let tr = m00 + m11 + m22
        if tr > 0 {
            let s = sqrt(tr + 1.0) * 2
            return simd_normalize(simd_quatd(ix: (m21 - m12) / s, iy: (m02 - m20) / s, iz: (m10 - m01) / s, r: 0.25 * s))
        }
        if m00 > m11 && m00 > m22 {
            let s = sqrt(1.0 + m00 - m11 - m22) * 2
            return simd_normalize(simd_quatd(ix: 0.25 * s, iy: (m01 + m10) / s, iz: (m02 + m20) / s, r: (m21 - m12) / s))
        }
        if m11 > m22 {
            let s = sqrt(1.0 + m11 - m00 - m22) * 2
            return simd_normalize(simd_quatd(ix: (m01 + m10) / s, iy: 0.25 * s, iz: (m12 + m21) / s, r: (m02 - m20) / s))
        }
        let s = sqrt(1.0 + m22 - m00 - m11) * 2
        return simd_normalize(simd_quatd(ix: (m02 + m20) / s, iy: (m12 + m21) / s, iz: 0.25 * s, r: (m10 - m01) / s))
    }

    static func rotZ(_ th: Double, _ v: DVec3) -> DVec3 {
        let c = cos(th), s = sin(th)
        return DVec3(c * v.x - s * v.y, s * v.x + c * v.y, v.z)
    }

    struct Apsides { var apoapsis: Double?; var periapsis: Double?; var eccentricity: Double; var energy: Double; var h: DVec3 }

    /// Apoapsis / periapsis altitudes (m above R⊕). Both nil on an escape trajectory.
    static func apsides(_ r: DVec3, _ v: DVec3) -> Apsides {
        let rr = simd_length(r), vv = simd_dot(v, v)
        let eps = vv / 2 - mu / rr
        let h = simd_cross(r, v), hh = simd_length(h)
        if eps >= 0 { return Apsides(apoapsis: nil, periapsis: nil, eccentricity: 1, energy: eps, h: h) }
        let a = -mu / (2 * eps)
        let e = sqrt(max(0.0, 1 + 2 * eps * hh * hh / (mu * mu)))
        return Apsides(apoapsis: a * (1 + e) - earthRadius, periapsis: a * (1 - e) - earthRadius, eccentricity: e, energy: eps, h: h)
    }

    /// Points (ECI) of the osculating Kepler ellipse through state (r, v), one full revolution starting at the
    /// current position, for the renderer's orbit line. Empty for an escape trajectory or a degenerate state.
    static func orbitPoints(_ r: DVec3, _ v: DVec3, count: Int) -> [DVec3] {
        let rr = simd_length(r), vv = simd_dot(v, v)
        let hv = simd_cross(r, v)
        let hl = simd_length(hv)
        let eps = vv / 2 - mu / rr
        guard eps < 0, hl > 1, rr > 1, count >= 3 else { return [] }
        let a = -mu / (2 * eps)
        let ev = (r * (vv - mu / rr) - v * simd_dot(r, v)) / mu
        let e = simd_length(ev)
        guard e < 0.999 else { return [] }
        let hHat = hv / hl
        // in-plane basis: P toward periapsis (or the current position on a near-circular orbit), Q 90° ahead
        let pHat: DVec3 = e > 1e-6 ? ev / e : r / rr
        let qHat = simd_normalize(simd_cross(hHat, pHat))
        let p = a * (1 - e * e)
        // true anomaly of the current position, so the line starts at the vehicle
        let nu0 = atan2(simd_dot(r, qHat), simd_dot(r, pHat))
        var out: [DVec3] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            let nu = nu0 + 2 * Double.pi * Double(i) / Double(count - 1)
            let rad = p / (1 + e * cos(nu))
            out.append((pHat * cos(nu) + qHat * sin(nu)) * rad)
        }
        return out
    }

    /// Kepler time (s) to the next apoapsis (1e9 when not elliptic).
    static func timeToApoapsis(_ r: DVec3, _ v: DVec3) -> Double {
        let rr = simd_length(r), vv = simd_dot(v, v)
        let eps = vv / 2 - mu / rr
        if eps >= 0 { return 1e9 }
        let a = -mu / (2 * eps)
        let ev = (r * (vv - mu / rr) - v * simd_dot(r, v)) / mu
        let e = simd_length(ev)
        if e < 1e-6 { return 0 }
        let cnu = clampd(simd_dot(ev, r) / (e * rr), -1, 1)
        var nu = acos(cnu)
        if simd_dot(r, v) < 0 { nu = 2 * Double.pi - nu }
        var E = 2 * atan2(sqrt(1 - e) * sin(nu / 2), sqrt(1 + e) * cos(nu / 2))
        if E < 0 { E += 2 * Double.pi }
        let M = E - e * sin(E)
        let n = sqrt(mu / (a * a * a))
        var dM = Double.pi - M
        if dM < 0 { dM += 2 * Double.pi }
        return dM / n
    }

    /// ECI position → pad frame (x east, y up, z south; origin on the pad deck), at sim time t.
    static func padPosition(_ p: DVec3, time t: Double) -> DVec3 {
        let e = rotZ(-earthRate * t, p) - up0 * earthRadius
        return DVec3(simd_dot(e, east0), simd_dot(e, up0), simd_dot(e, south0))
    }

    /// ECI vector → pad-frame vector.
    static func padVector(_ v: DVec3, time t: Double) -> DVec3 {
        let e = rotZ(-earthRate * t, v)
        return DVec3(simd_dot(e, east0), simd_dot(e, up0), simd_dot(e, south0))
    }

    /// Body→ECI orientation → body→pad-frame orientation.
    static func padOrientation(_ q: simd_quatd, time t: Double) -> simd_quatd {
        qPad0.inverse * simd_quatd(angle: -earthRate * t, axis: DVec3(0, 0, 1)) * q
    }
}

/// Guidance / control constants (mirrored in tsr_model.py).
enum F9Tuning {
    static let kickAngle = 5.0 * Double.pi / 180
    static let kickRate = 0.6 * Double.pi / 180
    static let gammaMECO = 13.0
    static let loftPerLostThrust = 20.0
    static let guidedAlt = 30_000.0
    static let guidedQ = 8_000.0
    static let alphaCap = 10.0
    static let qAlphaMax = 60_000.0
    static let kGamma = 3.0
    static let kGT = 2.0
    static let alphaCapGT = 5.0
    /// Nominal gravity-turn flight-path angle (deg, air-relative) vs air-relative speed (m/s).
    static let gtProfile: [(Double, Double)] = [(150, 82.0), (200, 78.6), (250, 75.2), (300, 68.3), (350, 60.8), (400, 54.8),
                                                (500, 48.7), (600, 44.4), (700, 40.8), (800, 37.7), (1000, 32.9), (1200, 28.5)]
    static let mecoReserve = 0.006
    static let ventRate = 150.0                // kg/s dumped while a player-opened tank vent is open
    static let throttleLimitStep = 0.1
    static let s2Reserve = 0.01
    static let bucketMin = 0.72
    static let aMaxBooster = 4.5
    static let aMaxUpper = 4.0
    static let wnAttitude = 0.9
    static let wnRoll = 0.6
    static let pegCycle = 0.5
    static let pegFreeze = 4.0
    static let secoTail = 0.12
    static let pegInitIters = 30
    static let pegRelax = 0.5
    static let pegFrMax = 1.5
    static let pegBadLimit = 10
    static let minTargetAlt = 150_000.0
    static let retargetStep = 5_000.0
    static let circTol = 5_000.0
    static let rcsDeadband = 0.02
    static let rcsIters = 16
    static let rcsForceWeight = 6.0
    // spent booster after staging: RCS flip to engines-first and entry attitude hold (F9Flight.boosterAttitude)
    static let boosterFlipDelay = 3.0          // s after separation before the flip (upper stage clears)
    static let boosterWMax = 0.025             // rad/s flip rate cap (~1.4°/s: 2 kN cold gas on a ~6e7 kg·m² booster)
    static let boosterRCSQMax = 3000.0         // Pa: above this the air holds it engine-first, RCS stands down
    static let boosterRCSSelect = 0.6          // fire ports giving ≥ 60 % of the best torque per newton
    static let boosterRCSMinDuty = 0.08
    static let fmhLimit = 1135.0

    static func interp(_ table: [(Double, Double)], _ x: Double) -> Double {
        guard let first = table.first, let last = table.last else { return 0 }
        if x <= first.0 { return first.1 }
        for i in 1..<table.count where x <= table[i].0 {
            let (x0, y0) = table[i - 1], (x1, y1) = table[i]
            return y0 + (y1 - y0) * (x - x0) / (x1 - x0)
        }
        return last.1
    }

    static func machFactor(_ m: Double) -> Double {
        1 + 0.9 * smoothstepd(0.75, 1.1, m) - 0.95 * smoothstepd(1.2, 4.0, m)
    }

    /// Gulf-coast relative humidity profile (0…1) for the renderer's vapour effects.
    static func relativeHumidity(_ z: Double) -> Double {
        if z <= 0 { return 0.75 }
        return 0.75 * exp(-z / 4000.0) * (1 - smoothstepd(11_000, 15_000, z))
    }
}

/// A separable piece in flight. Its frame (segment → body) is `offset` + `rotation`; it carries its propellant.
final class F9Segment {
    let spec: F9Assembly.SegmentSpec
    var offset: DVec3
    var rotation: simd_quatd
    var lox: Double
    var ch4: Double
    var n2: Double
    var loxVent = false                        // player opened the tank vent / dump valve
    var ch4Vent = false
    init(_ spec: F9Assembly.SegmentSpec, offset: DVec3, rotation: simd_quatd = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), fresh: Bool = true) {
        self.spec = spec
        self.offset = offset
        self.rotation = rotation
        lox = fresh ? (spec.lox?.capacity ?? 0) : 0
        ch4 = fresh ? (spec.ch4?.capacity ?? 0) : 0
        n2 = fresh ? spec.n2Capacity : 0
    }
    var name: String { spec.name }
    func toBody(_ p: DVec3) -> DVec3 { offset + simd_act(rotation, p) }
    func vecToBody(_ v: DVec3) -> DVec3 { simd_act(rotation, v) }

    /// Mass items (mass, CoM in the body frame, diagonal inertia about own CoM).
    func items() -> [(Double, DVec3, DVec3)] {
        var out: [(Double, DVec3, DVec3)] = [(spec.mass, toBody(spec.com), spec.inertia)]
        if let tl = spec.lox, let tc = spec.ch4 {
            for (mass, t) in [(lox, tl), (ch4, tc)] where mass > 1 {
                let rl: Double = t.radius
                let area: Double = Double.pi * rl * rl
                let h = mass / t.density / area
                let ii = DVec3(mass * (rl * rl / 4 + h * h / 12), mass * rl * rl / 2, mass * (rl * rl / 4 + h * h / 12))
                out.append((mass, toBody(DVec3(0, t.baseY + h / 2, 0)), ii))
            }
            if n2 > 0.1 { out.append((n2, toBody(DVec3(0, spec.n2Y, 0)), .zero)) }
        }
        return out
    }
}

/// One free rigid body (a stack of segments until they separate).
final class F9Body {
    var name: String
    var segments: [F9Segment]
    var position = DVec3.zero                  // ECI, the body origin
    var velocity = DVec3.zero                  // ECI, of the CoM
    var orientation = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)   // body → ECI
    var omega = DVec3.zero                     // body rates
    var mass: Double = 0
    var com = DVec3.zero
    var inertia = DVec3(1, 1, 1)
    var held = false
    var landed = false                         // has come down (ground or water); sticky
    var touching = false                       // a hull point is on the ground this step
    var resting = false                        // asleep on an Earth-fixed pose (co-rotates with the Earth)
    var restPosition = DVec3.zero              // pad frame (Earth-fixed), body origin
    var restOrientation = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)   // body → pad frame
    var stillTime = 0.0
    var contactApproach = 0.0                  // m/s, largest approach speed of the current ground-contact episode
    var wetFraction = 0.0                      // share of the hull volume under water
    var dryTime = 1e9                          // s since last wet (splash only on a real entry)
    var sinkReported = false
    var aeroTorque = DVec3.zero
    var dynamicPressure: Double = 0
    var mach: Double = 0
    var alpha: Double = 0
    var vRelBody = DVec3.zero
    var nonGravAccelBody = DVec3.zero
    var altitude: Double = 0
    var ambient = Atmosphere.sample(altitude: 0)
    // reentry heating (F9Flight.updateHeating; read by the renderer for the plasma sheath / hot leading end)
    var heatFlux: Double = 0                   // W/m², stagnation (Sutton–Graves, 1 m nose radius) on the leading end
    var plasma: Double = 0                     // 0..1 shock-layer glow strength, smoothed (fades in/out over ~0.6 s)
    var leadingTemp: Double = 290              // K, lumped skin/bell temperature of the leading end (radiates)
    /// Manual flight only: reaction-torque (wheel) torque this step, body frame (the autopilot never sets it).
    var wheelTorque = DVec3.zero
    var wheelActive = false

    init(name: String, segments: [F9Segment]) {
        self.name = name
        self.segments = segments
        updateMass()
    }

    func updateMass() {
        var items: [(Double, DVec3, DVec3)] = []
        for s in segments { items += s.items() }
        var m = 0.0, mc = DVec3.zero
        for (pm, c, _) in items { m += pm; mc += c * pm }
        let c0 = mc / m
        var ixx = 0.0, iyy = 0.0, izz = 0.0
        for (pm, c, ic) in items {
            let d = c - c0
            ixx += ic.x + pm * (d.y * d.y + d.z * d.z)
            iyy += ic.y + pm * (d.x * d.x + d.z * d.z)
            izz += ic.z + pm * (d.x * d.x + d.y * d.y)
        }
        mass = m; com = c0; inertia = DVec3(ixx, iyy, izz)
    }
    var comWorld: DVec3 { position + simd_act(orientation, com) }
    func toWorld(_ p: DVec3) -> DVec3 { position + simd_act(orientation, p) }
    var length: Double {
        var top = 0.0
        for s in segments { top = max(top, s.offset.y + s.spec.length) }
        return top
    }
    func contains(_ s: F9Segment) -> Bool { segments.contains { $0 === s } }
}

final class F9Engine {
    let slot: F9Assembly.EngineSlot
    let segment: F9Segment
    let sim: RaptorSim
    var enabled = true
    var throttleLimit = 1.0                    // player cap on the commanded throttle (floored at the engine's min)
    /// Player gimbal lock: the bell is held straight (tiny range so the allocator's saturation maths stays finite).
    var gimbalLocked = false {
        didSet { sim.gimbal.maxAngle = gimbalLocked ? 1e-4 : slot.maxGimbalDeg * Double.pi / 180 }
    }
    var diff = 0.0                             // differential-throttle trim
    init(slot: F9Assembly.EngineSlot, segment: F9Segment, def: PartDefinition) {
        self.slot = slot
        self.segment = segment
        sim = RaptorSim(def: def)
        sim.fastStart = true
        sim.externalFeed = true
        sim.gimbal.maxAngle = slot.maxGimbalDeg * Double.pi / 180
    }
    var id: String { slot.id }
    var running: Bool { sim.phase.isRunning }

    /// Thrust at 100 % in the current ambient (for throttle planning and guidance).
    var fullThrustEstimate: Double {
        if sim.pcFrac > 0.2 && sim.thrust > 0 { return sim.thrust / sim.pcFrac }
        let cfm = NozzleFlow.momentumThrustCoefficient(peOverPc: sim.peOverPc, gamma: sim.gamma)
        let mom = sim.pc100 * sim.throatArea / sim.def.cStar * cfm * sim.def.cStar
        let pe = sim.pc100 * sim.peOverPc
        return max(mom + (pe - sim.ambient.pressure) * sim.exitArea, 0.72 * mom)
    }
    var vacuumExhaustVelocity: Double {
        sim.def.cStar * (NozzleFlow.momentumThrustCoefficient(peOverPc: sim.peOverPc, gamma: sim.gamma) + sim.peOverPc * sim.eps)
    }
}

final class F9Thruster {
    let spec: F9Assembly.Thruster
    let segment: F9Segment
    var enabled = true
    var duty = 0.0
    var warm = 0.0
    init(spec: F9Assembly.Thruster, segment: F9Segment) { self.spec = spec; self.segment = segment }
    var id: String { spec.id }
}

struct F9Event: Equatable {
    var time: Double
    var tPlus: Double?
    var kind: String
    var text: String
}

/// What the UI / renderer reads each frame.
struct F9Telemetry: Equatable {
    var phase = "idle"
    var tPlus: Double? = nil                   // nil before liftoff
    var stage = 1
    var altitude: Double = 0                   // m, active vehicle CoM above R⊕
    var speedInertial: Double = 0
    var speedRelative: Double = 0
    var verticalSpeed: Double = 0
    var downrange: Double = 0                  // m along the surface from the pad
    var apoapsis: Double? = nil
    var periapsis: Double? = nil
    var inclinationDeg: Double = 0
    var mach: Double = 0
    var dynamicPressure: Double = 0
    var maxQ: Double = 0
    var angleOfAttackDeg: Double = 0
    var accelG: Double = 0
    var ambientTemperature: Double = 288
    var ambientPressure: Double = 101_325
    var ambientDensity: Double = 1.225
    var relativeHumidity: Double = 0.75
    var freestreamBody = DVec3.zero            // air velocity relative to the vehicle, body frame (m/s, toward the body)
    var freestreamPad = DVec3.zero             // same in the pad frame
    var boosterPropellant: Double = 0          // kg
    var upperPropellant: Double = 0
    var boosterN2: Double = 0
    var upperN2: Double = 0
    var targetAltitude: Double = 275_000
    var shortfall: Double = 0
    var fairing = "attached"
    var payloadPeakHeatFlux: Double = 0
    var payloadSkinK: Double = 290
    var payloadFlags: [String] = []
    var orbitAchieved = false
}

/// A part the player can act on (engines, engine skirt, RCS thrusters, tanks, interstage, fairing, payload).
struct F9PartInfo: Equatable {
    enum Action: String { case enable, disable, lowerThrottle, vent, closeValve, separate, deploy, lockGimbal, unlockGimbal }
    var id: String
    var kind: String                           // "engine", "skirt", "rcs", "tank", "interstage", "fairing", "payload"
    var name: String
    var state: String                          // "running", "off", "disabled", "attached", "separated", …
    var enabled: Bool
    var actions: [Action]
}

/// Renderer view of one engine.
struct F9EngineState {
    var id: String
    var segment: String
    var on: Bool
    var phase: EnginePhase
    var throttle: Double
    var thrust: Double
    var gimbalPitch: Double
    var gimbalYaw: Double
}

final class F9Flight {
    static let dt = 0.02

    // configuration
    let boosterSpec: F9Assembly.SegmentSpec
    let upperSpec: F9Assembly.SegmentSpec
    let fairingPlusSpec: F9Assembly.SegmentSpec
    let fairingMinusSpec: F9Assembly.SegmentSpec
    let payloadSpec: F9Assembly.SegmentSpec
    /// Stack geometry (segment frames): booster top (= upper base), fairing base and payload base above the upper base.
    let boosterTop: Double
    let fairingBaseY: Double
    let payloadBaseY: Double
    /// Hull radius of the stack (aero reference area, fairing hinge).
    var stackRadius: Double { boosterSpec.radius }

    // state
    private(set) var time: Double = 0
    private(set) var tLiftoff: Double? = nil
    private(set) var events: [F9Event] = []
    private(set) var bodies: [F9Body] = []
    private(set) var engines: [F9Engine] = []
    private(set) var thrusters: [F9Thruster] = []
    let segB: F9Segment
    let segU: F9Segment
    let segFp: F9Segment
    let segFm: F9Segment
    let segP: F9Segment
    private(set) var phase = "idle"
    private var phaseT: Double = 0
    private(set) var fairing = "attached"      // attached, opening, separated
    private(set) var fairingTheta: Double = 0
    private var fairingRate: Double = 0
    private(set) var fairingQ: Double = 0
    private(set) var fairingT: Double? = nil
    private(set) var fairingBy: String? = nil
    private(set) var payloadSep = false
    let nHat = F9Frames.north0
    private(set) var rT = F9Frames.earthRadius + 275_000
    let rTNominal = F9Frames.earthRadius + 275_000
    private var kickT0: Double = 0
    private var gammaRef: Double = 0
    private(set) var maxQ: Double = 0
    private(set) var maxQT: Double = 0
    private(set) var maxQAlt: Double = 0
    private var maxQEventDone = false
    private var bucketState = 0
    private(set) var meco: Double? = nil
    private(set) var sep: Double? = nil
    private(set) var ses: Double? = nil
    private(set) var seco: Double? = nil
    private(set) var paySepT: Double? = nil
    private(set) var sepClearance: Double? = nil
    private(set) var minClearance: Double = 1e9
    private var engineOutHandled = Set<String>()
    private var cmdDir: DVec3? = nil
    private var boosterCmd: DVec3? = nil
    /// Spent booster attitude mode after staging: "none" → "flip" (RCS turning engines-first) → "entry" (holding it).
    private(set) var boosterMode = "none"
    private var ignited = false
    private var secoChecked = true
    private(set) var shortfall: Double = 0
    private(set) var n2Used: Double = 0
    private(set) var heatPeakFlux: Double = 0
    private(set) var heatLoad: Double = 0
    private(set) var heatSkinT: Double = 290
    private(set) var heatPeakSkinT: Double = 290
    private(set) var heatExposedQ: Double? = nil
    private(set) var heatFlags: [String] = []
    private(set) var trims: [(String, Double, Double)] = []
    private(set) var bodyB: F9Body? = nil
    private(set) var bodyU: F9Body? = nil
    private(set) var bodyF: [F9Body] = []
    private(set) var bodyP: F9Body? = nil
    /// Snapshots at the key events (telemetry at that instant).
    private(set) var mecoInfo: F9Telemetry? = nil
    private(set) var sesInfo: F9Telemetry? = nil
    private(set) var secoInfo: F9Telemetry? = nil
    /// Manual flight (ManualControl.swift): nil = the autopilot flies. Set through setAutopilot / the manual API.
    var manual: ManualInput? = nil
    /// Autopilot switched off before liftoff: the hold-down / ignition sequence runs, manual takes over at liftoff.
    private(set) var manualPending = false
    /// Autopilot re-engaged with the stage's engines relighting: MECO / SES checks wait until this time.
    private var apGraceUntil = -1.0
    private var apResumeS2 = false
    /// Player staged in manual: separation pushers fire at this time (after the booster tail-off).
    private var manualSepAt: Double? = nil
    /// Test hooks: (T+ seconds, action) run inside step() once T+ passes.
    var scheduled: [(Double, (F9Flight) -> Void)] = []
    private var accumulator = 0.0
    /// Renderer position of the pad-frame origin (GameEngine sets F9PadSite.center): the swell is phased in world
    /// coordinates, so the sim must use the same origin to float on the waves that are drawn.
    var waveOrigin = DVec3.zero
    /// Wave clock: the sim time, so the drawn swell (GameEngine passes tsr.time to the ocean) is the simulated one.
    var waveClock: Double { time }
    /// Water entries since the last takeSplashes() (GameEngine turns them into spray).
    private(set) var splashes: [F9Splash] = []
    func takeSplashes() -> [F9Splash] { defer { splashes = [] }; return splashes }

    // PEG state
    private struct PEG {
        var A = 0.0, B = 0.0, T = 300.0, t0 = 0.0, last = -1e9, frozen = false
        var good = 0, short = 0, dv = 0.0, bad = 0, ok = 0, fallback = false
    }
    private var peg = PEG()

    /// The TSR (default) or a builder craft mapped onto the same two-stage + fairing + payload layout (CraftFlight).
    init(design: F9Design = F9Design.tsr()) {
        boosterSpec = design.booster
        upperSpec = design.upper
        fairingPlusSpec = design.fairingPlus
        fairingMinusSpec = design.fairingMinus
        payloadSpec = design.payload
        boosterTop = design.boosterTop
        fairingBaseY = design.fairingBaseY
        payloadBaseY = design.payloadBaseY
        segB = F9Segment(boosterSpec, offset: .zero)
        segU = F9Segment(upperSpec, offset: DVec3(0, boosterTop, 0))
        segFp = F9Segment(fairingPlusSpec, offset: DVec3(0, boosterTop + fairingBaseY, 0))
        segFm = F9Segment(fairingMinusSpec, offset: DVec3(0, boosterTop + fairingBaseY, 0))
        segP = F9Segment(payloadSpec, offset: DVec3(0, boosterTop + payloadBaseY, 0))
        let stack = F9Body(name: "stack", segments: [segB, segU, segFp, segFm, segP])
        bodies = [stack]
        let r3 = EngineModel.raptor3.def          // one engine source (EngineLook.swift)
        for s in boosterSpec.engines { engines.append(F9Engine(slot: s, segment: segB, def: s.def ?? r3)) }
        for s in upperSpec.engines { engines.append(F9Engine(slot: s, segment: segU, def: s.def ?? EngineModel.raptor3Vac.def)) }
        for t in boosterSpec.rcs { thrusters.append(F9Thruster(spec: t, segment: segB)) }
        for t in upperSpec.rcs { thrusters.append(F9Thruster(spec: t, segment: segU)) }
        placeOnPad(stack, 0)
        stack.held = true
        stack.altitude = simd_length(stack.comWorld) - F9Frames.earthRadius
    }

    // MARK: helpers

    var tPlus: Double? { tLiftoff.map { time - $0 } }
    var stack: F9Body { bodies[0] }
    var rvac: F9Engine { engines[engines.count - 1] }
    var boosterEngines: [F9Engine] { engines.filter { $0.segment === segB } }
    func body(of s: F9Segment) -> F9Body? { bodies.first { $0.contains(s) } }
    func engine(_ id: String) -> F9Engine? { engines.first { $0.id == id } }
    /// The vehicle the player follows: the stack, then the upper stage, then (after deployment) still the upper stage.
    var activeBody: F9Body { body(of: segU) ?? bodies[0] }

    private func event(_ kind: String, _ text: String) {
        events.append(F9Event(time: time, tPlus: tPlus, kind: kind, text: text))
    }

    private func placeOnPad(_ b: F9Body, _ t: Double) {
        let th = F9Frames.earthRate * t
        let up = F9Frames.rotZ(th, F9Frames.up0)
        b.orientation = simd_quatd(angle: th, axis: DVec3(0, 0, 1)) * F9Frames.qPad0
        b.position = up * (F9Frames.earthRadius + F9Frames.mountHeight)
        b.velocity = simd_cross(DVec3(0, 0, F9Frames.earthRate), b.comWorld)
        b.omega = simd_act(b.orientation.inverse, DVec3(0, 0, F9Frames.earthRate))
    }

    private func planeFrame(_ r: DVec3) -> (DVec3, DVec3) {
        let rhat = simd_normalize(r)
        return (rhat, simd_normalize(simd_cross(nHat, rhat)))
    }

    private func airVelocity(_ b: F9Body) -> DVec3 {
        b.velocity - simd_cross(DVec3(0, 0, F9Frames.earthRate), b.comWorld)
    }

    // MARK: player API

    /// Start the autopilot launch (ignition of all enabled booster engines, then the whole mission).
    func launch() {
        guard phase == "idle" else { return }
        enterPhase("prelaunch")
    }

    /// Every part the player can act on, with its state and the actions that fit it now.
    var parts: [F9PartInfo] {
        var out: [F9PartInfo] = []
        let boosting = ["vertical", "pitchKick", "gravityTurn", "guidedAscent", "manual"].contains(phase)
        for e in engines {
            let st: String = !e.enabled ? "disabled" : (e.running ? "running" : (e.sim.phase == .safed ? "off" : e.sim.phase.rawValue))
            let isB = e.segment === segB
            let attached = body(of: e.segment).map { !$0.landed } ?? false
            let name = isB ? (e.slot.ring ? "Booster ring engine \(e.id.split(separator: ".").last ?? "")" : "Booster centre engine") : "Upper-stage RVac"
            var acts: [F9PartInfo.Action] = []
            if attached {
                acts.append(e.enabled ? .disable : .enable)
                if e.enabled && e.throttleLimit > e.sim.def.minThrottle + 1e-6 { acts.append(.lowerThrottle) }
                if e.enabled { acts.append(.closeValve) }
                acts.append(e.gimbalLocked ? .unlockGimbal : .lockGimbal)
            }
            var lim = e.throttleLimit < 1 ? String(format: " · limit %.0f%%", max(e.throttleLimit, e.sim.def.minThrottle) * 100) : ""
            lim += String(format: " · %.0f kN", e.sim.thrust / 1000) + (e.gimbalLocked ? " · gimbal locked" : "")
            out.append(F9PartInfo(id: e.id, kind: "engine", name: name, state: st + lim, enabled: e.enabled, actions: acts))
        }
        let bOn = boosterEngines.filter { $0.enabled }.count
        out.append(F9PartInfo(id: "booster.skirt", kind: "skirt", name: "Booster engine skirt (9 engines)",
                              state: "\(boosterEngines.filter { $0.running }.count) running · \(bOn) enabled", enabled: bOn > 0,
                              actions: (body(of: segB).map { !$0.landed } ?? false) ? [bOn > 0 ? .disable : .enable] : []))
        for t in thrusters {
            out.append(F9PartInfo(id: t.id, kind: "rcs", name: "RCS " + t.id, state: t.enabled ? (t.duty > 0 ? "firing" : "ready") : "valve closed",
                                  enabled: t.enabled, actions: t.enabled ? [.disable, .closeValve] : [.enable]))
        }
        for (seg, pre) in [(segB, "booster"), (segU, "upper")] {
            for ox in [true, false] {
                let mass = ox ? seg.lox : seg.ch4
                let venting = ox ? seg.loxVent : seg.ch4Vent
                let id = pre + (ox ? ".lox" : ".ch4")
                let name = (pre == "booster" ? "Booster " : "Upper-stage ") + (ox ? "LOX tank" : "CH4 tank")
                let st = String(format: "%.1f t%@", mass / 1000, venting ? " · VENTING" : "")
                out.append(F9PartInfo(id: id, kind: "tank", name: name, state: st, enabled: true,
                                      actions: venting ? [.closeValve] : (mass > 1 ? [.vent] : [])))
            }
        }
        out.append(F9PartInfo(id: "interstage", kind: "interstage", name: "Interstage (stage separation)",
                              state: bodyU == nil ? "attached" : "separated", enabled: true,
                              actions: (bodyU == nil && boosting) ? [.separate] : []))
        out.append(F9PartInfo(id: "fairing", kind: "fairing", name: "Payload fairing", state: fairing, enabled: true,
                              actions: fairing == "attached" ? [.separate] : []))
        out.append(F9PartInfo(id: "payload", kind: "payload", name: "Banana (5 t)", state: payloadSep ? "deployed" : "attached", enabled: true,
                              actions: canDeployPayload ? [.deploy] : []))
        return out
    }

    private var canDeployPayload: Bool {
        guard !payloadSep, fairing == "separated", seco != nil, let ub = bodyU else { return false }
        return ub.contains(segP)
    }

    /// Apply a player action to a part id. Returns false when the action is not available.
    @discardableResult
    func perform(_ action: F9PartInfo.Action, on id: String) -> Bool {
        switch action {
        case .enable:
            if id == "booster.skirt" { for e in boosterEngines { _ = setEnabled(e.id, true) }; return true }
            return setEnabled(id, true)
        case .disable:
            if id == "booster.skirt" { for e in boosterEngines { _ = setEnabled(e.id, false) }; return true }
            return setEnabled(id, false)
        case .lowerThrottle:
            guard let e = engine(id), e.enabled else { return false }
            let floor = e.sim.def.minThrottle
            let stepped: Double = ((e.throttleLimit - F9Tuning.throttleLimitStep) * 10).rounded() / 10
            e.throttleLimit = max(floor, stepped)
            event("replan", String(format: "%@ throttle limit %.0f%%: guidance re-plans (others throttle up, burn re-predicted)",
                                   id, e.throttleLimit * 100))
            return true
        case .vent:
            guard let tk = tank(id) else { return false }
            if tk.lox { tk.seg.loxVent = true } else { tk.seg.ch4Vent = true }
            event("vent", "\(id) vent opened: dumping propellant, guidance re-plans on what is left")
            return true
        case .closeValve:
            if let tk = tank(id) {
                if tk.lox { tk.seg.loxVent = false } else { tk.seg.ch4Vent = false }
                event("vent", "\(id) vent closed")
                return true
            }
            if let e = engine(id) {
                guard e.enabled else { return false }
                e.enabled = false
                e.sim.requestShutdown()
                event("partOff", "\(id) main valves closed (engine out)")
                return true
            }
            return setEnabled(id, false)
        case .lockGimbal, .unlockGimbal:
            guard let e = engine(id) else { return false }
            e.gimbalLocked = action == .lockGimbal
            event("gimbal", "\(id) gimbal " + (e.gimbalLocked ? "locked straight: the others steer" : "unlocked"))
            return true
        case .separate, .deploy:
            if id == "fairing" || id.hasPrefix("fairing") { guard fairing == "attached" else { return false }; separateFairing(by: "player"); return true }
            if id == "interstage" && phase == "manual" { return manualStageSeparation() }
            if id == "interstage" {
                guard bodyU == nil, ["vertical", "pitchKick", "gravityTurn", "guidedAscent"].contains(phase) else { return false }
                // early staging: MECO now, the autopilot separates after the usual 2 s coast and flies S2 from there
                for e in boosterEngines { e.sim.requestShutdown() }
                meco = time
                mecoInfo = snapshot(bodies[0])
                event("MECO", "MECO (player staging): booster engines shut down")
                event("replan", "Early staging: S2 takes over from this state (PEG re-targets if short)")
                enterPhase("mecoCoast")
                return true
            }
            if id == "payload", canDeployPayload {
                payloadSeparation(); paySepT = time; event("payloadSep", "Payload deployed (player)"); return true
            }
            return false
        }
    }

    /// Tank part id ("booster.lox", "upper.ch4", …) → its segment and whether it is the LOX tank.
    private func tank(_ id: String) -> (seg: F9Segment, lox: Bool)? {
        switch id {
        case "booster.lox": return (segB, true)
        case "booster.ch4": return (segB, false)
        case "upper.lox": return (segU, true)
        case "upper.ch4": return (segU, false)
        default: return nil
        }
    }

    @discardableResult
    func setEnabled(_ id: String, _ on: Bool) -> Bool {
        if let e = engine(id) {
            if e.enabled == on { return true }
            e.enabled = on
            if !on { e.sim.requestShutdown(); event("partOff", "\(id) disabled") } else { event("partOn", "\(id) enabled") }
            return true
        }
        if let t = thrusters.first(where: { $0.id == id }) {
            if t.enabled != on {
                t.enabled = on
                t.duty = 0
                event(on ? "partOn" : "partOff", "\(id) \(on ? "enabled" : "disabled")")
            }
            return true
        }
        return false
    }

    func separateFairing(by: String) {
        guard fairing == "attached", let ub = body(of: segU) else { return }
        fairing = "opening"; fairingTheta = 0; fairingRate = 0
        fairingBy = by
        fairingQ = ub.dynamicPressure
        fairingT = time
        event("fairingSep", String(format: "Fairing separation (%@) at %.1f km, q = %.0f Pa", by, ub.altitude / 1000, ub.dynamicPressure))
        if ub.dynamicPressure > 50 {
            heatExposedQ = ub.dynamicPressure
            heatFlags.append("EARLY_FAIRING_SEP_HIGH_Q")
        }
    }

    // MARK: main loop

    /// Advance by `dt` real seconds (any size: runs fixed 50 Hz substeps).
    func advance(_ dt: Double) {
        accumulator += dt
        var n = 0
        while accumulator >= F9Flight.dt && n < 2000 {
            step()
            accumulator -= F9Flight.dt
            n += 1
        }
    }

    func step() {
        let dt = F9Flight.dt
        time += dt
        phaseT += dt
        if let tp = tPlus {
            var keep: [(Double, (F9Flight) -> Void)] = []
            let due = scheduled
            scheduled = []
            for item in due { if tp >= item.0 { item.1(self) } else { keep.append(item) } }
            scheduled = keep + scheduled
        }
        for t in thrusters { t.duty = 0 }
        if manual != nil || (manualPending && tLiftoff != nil) { manualControl(dt) } else { autopilot(dt) }
        syncUpperEngines()
        boosterAttitude()
        for e in engines where e.throttleLimit < 1 {
            let lim: Double = max(e.throttleLimit, e.sim.def.minThrottle)
            e.sim.throttleCmd = min(e.sim.throttleCmd, lim)
        }
        for seg in [segB, segU] {
            let dm: Double = F9Tuning.ventRate * dt
            if seg.loxVent { seg.lox = max(0, seg.lox - dm); if seg.lox <= 0 { seg.loxVent = false } }
            if seg.ch4Vent { seg.ch4 = max(0, seg.ch4 - dm); if seg.ch4 <= 0 { seg.ch4Vent = false } }
        }
        for e in engines {
            if let b = body(of: e.segment) { e.sim.ambient = Atmosphere.sample(altitude: b.altitude) }
            e.sim.step(dt: dt)
        }
        for seg in [segB, segU] {
            var ox = 0.0, fu = 0.0
            for e in engines where e.segment === seg { ox += e.sim.oxFlow; fu += e.sim.fuelFlow }
            seg.lox = max(0, seg.lox - ox * dt)
            seg.ch4 = max(0, seg.ch4 - fu * dt)
        }
        for b in bodies { integrate(b, dt) }
        fairingStep(dt)
        postStep()
    }

    // MARK: dynamics

    private func integrate(_ b: F9Body, _ dt: Double) {
        b.updateMass()
        let m = b.mass, com = b.com, I = b.inertia
        let comW = b.comWorld
        let r = comW, rr = simd_length(r)
        b.altitude = rr - F9Frames.earthRadius
        if b.held {
            placeOnPad(b, time)
            b.altitude = simd_length(b.comWorld) - F9Frames.earthRadius
            _ = aero(b, comW: comW, com: com)
            updateHeating(b, dt)
            return
        }
        let thrusting = engines.contains { b.contains($0.segment) && $0.sim.thrust > 0 }
        if b.resting {
            if !thrusting { F9Ground.carry(b, time: time); return }
            b.resting = false; b.stillTime = 0
        }
        var F = r * (-F9Frames.mu * m / (rr * rr * rr))
        var Tb = DVec3.zero
        var fng = DVec3.zero
        for e in engines where b.contains(e.segment) {
            let s = e.sim
            if s.thrust <= 0 { continue }
            let fb = e.segment.vecToBody(s.gimbal.exhaustAxis * (-s.thrust))
            let pb = e.segment.toBody(e.slot.pivot)
            fng += fb
            Tb += simd_cross(pb - com, fb)
        }
        for t in thrusters where t.duty > 0 && b.contains(t.segment) {
            let fb = t.segment.vecToBody(t.spec.exhaust * (-t.spec.force * t.duty))
            let pb = t.segment.toBody(t.spec.position)
            fng += fb
            Tb += simd_cross(pb - com, fb)
            let used = t.spec.force * t.duty / (F9Assembly.rcsIsp * Atmosphere.g0) * dt
            t.segment.n2 = max(0, t.segment.n2 - used)
            n2Used += used
        }
        if b.wheelActive { Tb += b.wheelTorque }
        let (fa, ta) = aero(b, comW: comW, com: com)
        updateHeating(b, dt)
        fng += fa
        Tb += ta
        let wr = F9Water.forces(b, time: time, waveTime: waveClock, padOrigin: waveOrigin)
        // everything but the contact, as an ECI acceleration: friction / rolling resistance hold against it
        let extAccel = (F + simd_act(b.orientation, fng) + wr.force) / m
        let gc = F9Ground.contact(b, time: time, extAccel: extAccel)
        if gc.touching {
            if !b.landed { event("impact", b.name + String(format: " touched down at %.1f m/s", gc.impactSpeed)) }
            b.landed = true
            Tb += gc.torque
            fng += simd_act(b.orientation.inverse, gc.force)
        }
        b.touching = gc.touching
        if wr.wetFraction > 0 {
            if b.wetFraction == 0 && b.dryTime > 0.5, let pe = wr.entryPoint {
                let vRel = b.velocity - simd_cross(F9Ground.earthW, comW)
                let energy = 0.5 * m * simd_length_squared(vRel)
                if simd_length(vRel) > 1 {
                    splashes.append(F9Splash(position: F9Frames.padPosition(pe, time: time), energy: energy, time: time))
                }
                if !b.landed { event("splashdown", b.name + String(format: " hit the water at %.1f m/s", simd_length(vRel))) }
            }
            b.landed = true
            b.dryTime = 0
            Tb += wr.torque
            fng += simd_act(b.orientation.inverse, wr.force)
            if wr.wetFraction > 0.999 && wr.buoyancy < m * F9Frames.mu / (rr * rr) && !b.sinkReported {
                b.sinkReported = true
                event("sinking", b.name + " is sinking to the seafloor")
            }
        } else {
            b.dryTime += dt
        }
        b.wetFraction = wr.wetFraction
        b.nonGravAccelBody = fng / m
        F += simd_act(b.orientation, fng)
        b.velocity += F * (dt / m)
        let comNew = comW + b.velocity * dt
        let Iw = I * b.omega
        let gyro = simd_cross(b.omega, Iw)
        b.omega += (Tb - gyro) / I * dt
        if b.landed {
            // tumbling debris guard: cap the spin relative to the Earth (explicit gyro term on slender bodies)
            let wE = simd_act(b.orientation.inverse, F9Ground.earthW)
            let wr = b.omega - wE, wl = simd_length(wr)
            if wl > F9Ground.maxSpin { b.omega = wE + wr * (F9Ground.maxSpin / wl) }
        }
        let wq = simd_quatd(ix: b.omega.x, iy: b.omega.y, iz: b.omega.z, r: 0)
        b.orientation = simd_normalize(b.orientation + (b.orientation * wq) * (0.5 * dt))
        b.position = comNew - simd_act(b.orientation, com)
        // sleep once still on the ground (relative to the rotating Earth): then carried round on an Earth-fixed pose
        let (vRel, wRel) = F9Ground.relativeMotion(b)
        let afloat = b.wetFraction > 0 && b.wetFraction < 0.999          // bobbing on the swell: never sleeps
        if b.touching && !thrusting && !afloat && vRel < F9Ground.sleepSpeed && wRel < F9Ground.sleepRate {
            b.stillTime += dt
            if b.stillTime >= F9Ground.sleepTime { F9Ground.sleep(b, time: time) }
        } else {
            b.stillTime = 0
        }
    }

    private struct AeroConfig { var aref: Double; var cd: Double; var cna: Double; var cp: Double; var L: Double }

    private func aeroConfig(_ b: F9Body) -> AeroConfig {
        let names = b.segments.map { $0.name }
        let L = b.length
        let fl = fairingPlusSpec.length
        let rr: Double = stackRadius
        if names.count <= 2, let n0 = names.first, n0.hasPrefix("fairing") {
            return AeroConfig(aref: fairingPlusSpec.radius * fl, cd: 1.3, cna: 0, cp: fl * 0.45, L: fl)
        }
        if names.first == "payload" {
            let pl: Double = max(payloadSpec.length, 0.05)
            let pa: Double = payloadSpec.radius < 0.05 ? pl * 0.04 : Double.pi * payloadSpec.radius * payloadSpec.radius
            return AeroConfig(aref: pa, cd: 1.0, cna: 0, cp: pl / 2, L: pl)
        }
        let fairingOn = fairing == "attached" || fairing == "opening"
        let aref = Double.pi * rr * rr
        if names.first == "booster" && names.contains("upper") {
            return AeroConfig(aref: aref, cd: fairingOn ? 0.30 : 0.80, cna: 2.6, cp: 0.62 * L, L: L)
        }
        if names.first == "booster" { return AeroConfig(aref: aref, cd: 1.00, cna: 2.2, cp: 0.50 * L, L: L) }
        return AeroConfig(aref: aref, cd: fairingOn ? 0.30 : 0.80, cna: 2.4, cp: 0.65 * L, L: L)
    }

    private func aero(_ b: F9Body, comW: DVec3, com: DVec3) -> (DVec3, DVec3) {
        let atm = Atmosphere.sample(altitude: b.altitude)
        b.ambient = atm
        let rho = atm.density
        let vrel = b.velocity - simd_cross(DVec3(0, 0, F9Frames.earthRate), comW)
        let vb = simd_act(b.orientation.inverse, vrel)
        b.vRelBody = vb
        let speed = simd_length(vb)
        b.dynamicPressure = 0.5 * rho * speed * speed
        b.mach = atm.speedOfSound > 1 ? speed / atm.speedOfSound : 0
        b.alpha = speed > 1 ? acos(clampd(vb.y / speed, -1, 1)) : 0
        if rho <= 0 || speed < 1e-3 {
            b.aeroTorque = .zero
            return (.zero, .zero)
        }
        let cfg = aeroConfig(b)
        let mf = F9Tuning.machFactor(b.mach)
        let L = cfg.L
        if cfg.cna == 0 {
            let f = vb * (-0.5 * rho * speed * cfg.cd * cfg.aref)
            let damp: Double = 0.5 * rho * max(speed, 1) * 1.2 * L * L * L * L / 48 * 0.2
            let t = b.omega * (-damp)
            b.aeroTorque = t
            return (f, t)
        }
        let fax: Double = -0.5 * rho * abs(vb.y) * vb.y * cfg.cd * mf * cfg.aref
        let vn = DVec3(vb.x, 0, vb.z)
        let fn = vn * (-0.5 * rho * speed * cfg.cna * cfg.aref)
        let f = DVec3(0, fax, 0) + fn
        var t = simd_cross(DVec3(0, cfg.cp, 0) - com, fn)
        let damp: Double = 0.5 * rho * max(speed, 1) * 1.2 * 2 * stackRadius * L * L * L / 48
        t += DVec3(-damp * b.omega.x, -damp * 0.02 * b.omega.y, -damp * b.omega.z)
        b.aeroTorque = t
        return (f, t)
    }

    /// Reentry heating of a body from the atmosphere model (Foundation + simd only): stagnation heat flux
    /// q = 1.7415e-4 · √(ρ / Rn) · v³ (Sutton–Graves, Rn = 1 m) with the air-relative speed, the shock-layer
    /// glow it drives (b.plasma: needs v ≳ 1.5–2.5 km/s and q ≳ 20–300 kW/m², strongest ~40–70 km, weaker in the
    /// dense low air where the booster has slowed; smoothed τ 0.6 s) and the lumped temperature of the leading
    /// end (4 mm steel / bell wall: absorbs q, radiates ε 0.85). Visual + telemetry only (no force).
    private func updateHeating(_ b: F9Body, _ dt: Double) {
        let rho = b.ambient.density
        let v: Double = simd_length(b.vRelBody)
        let v3: Double = v * v * v
        let flux: Double = rho > 0 ? 1.7415e-4 * rho.squareRoot() * v3 : 0
        b.heatFlux = flux
        let lf: Double = log10(max(flux, 1))
        let vGate: Double = smoothstepd(1500, 2500, v)
        let fGate: Double = smoothstepd(4.3, 5.5, lf)                       // 20 kW/m² → 300 kW/m²
        let altShape: Double = 0.35 + 0.65 * smoothstepd(15_000, 35_000, b.altitude)
        let target: Double = vGate * fGate * altShape
        let k: Double = 1 - exp(-dt / 0.6)
        b.plasma += (target - b.plasma) * k
        let sigma = 5.670374e-8
        let t2: Double = b.leadingTemp * b.leadingTemp
        let t4: Double = t2 * t2
        let rad: Double = 0.85 * sigma * (t4 - 250.0 * 250.0 * 250.0 * 250.0)
        // once slow (subsonic-ish, no more stagnation heating), the dense air cools it by convection
        let hConv: Double = 12 * pow(max(rho * v, 0), 0.8) * (1 - vGate)
        let conv: Double = hConv * (b.leadingTemp - b.ambient.temperature)
        let dT: Double = (flux - rad - conv) / 15_800 * dt                   // 7900 kg/m³ · 500 J/kg/K · 4 mm
        b.leadingTemp = min(1900, max(250, b.leadingTemp + dT))
    }

    // MARK: fairing (two clamshell halves hinge open about their base, then fly free)

    private func fairingStep(_ dt: Double) {
        guard fairing == "opening", let ub = body(of: segU) else { return }
        let m = fairingPlusSpec.mass, c = fairingPlusSpec.com, I = fairingPlusSpec.inertia
        let fr: Double = fairingPlusSpec.radius
        let dx = abs(c.x) - fr, dy = c.y
        let ih = I.z + m * (dx * dx + dy * dy)
        let th = fairingTheta
        let fl = fairingPlusSpec.length
        let spring: Double = th < 8 * Double.pi / 180 ? 120_000 : 0
        let aeroArea: Double = 2 * fr * fl * 0.8
        let aeroT: Double = ub.dynamicPressure * aeroArea * 1.2 * sin(th + 0.02) * 0.45 * fl
        let ay = ub.nonGravAccelBody.y
        let cx = dx * cos(th) + dy * sin(th)
        let torque = spring + aeroT + m * ay * cx
        fairingRate += torque / ih * dt
        fairingRate = max(fairingRate, 0)
        fairingTheta += fairingRate * dt
        if fairingTheta >= 25 * Double.pi / 180 { releaseFairing(ub) }
    }

    /// Hinge pose of a half at opening angle th (segment frame → its place in the upper-stage frame, about the hinge).
    static func halfPose(side: Double, theta th: Double, radius: Double = F9Assembly.radius) -> (simd_quatd, DVec3) {
        let rot = simd_quatd(angle: -side * th, axis: DVec3(0, 0, 1))
        let hinge = DVec3(side * radius, 0, 0)
        return (rot, hinge - simd_act(rot, hinge))
    }

    private func releaseFairing(_ ub: F9Body) {
        let th = fairingTheta, wrel = fairingRate
        fairing = "separated"
        bodyF = []
        let ubCom = ub.com
        for seg in [segFp, segFm] {
            let side = seg.spec.side
            let (rot, trans) = F9Flight.halfPose(side: side, theta: th, radius: fairingPlusSpec.radius)
            ub.segments.removeAll { $0 === seg }
            let base = seg.offset + trans
            let nb = F9Body(name: seg.name, segments: [F9Segment(seg.spec, offset: .zero, fresh: false)])
            nb.orientation = ub.orientation * rot
            nb.position = ub.toWorld(base)
            let comB = base + simd_act(rot, seg.spec.com)
            let hingeB = seg.offset + DVec3(side * fairingPlusSpec.radius, 0, 0)
            let wrelB = DVec3(0, 0, -side * wrel)
            let vpt = ub.velocity + simd_act(ub.orientation, simd_cross(ub.omega, comB - ubCom))
            let vrot = simd_act(ub.orientation, simd_cross(wrelB, comB - hingeB))
            let kick = simd_act(ub.orientation, DVec3(side * 1.0, 0.3, 0))
            nb.velocity = vpt + vrot + kick
            nb.omega = simd_act(rot.inverse, ub.omega + wrelB)
            nb.updateMass()
            nb.altitude = ub.altitude
            bodies.append(nb)
            bodyF.append(nb)
        }
        ub.updateMass()
        event("fairingFree", String(format: "Fairing halves free (opened %.0f deg)", th * 180 / Double.pi))
    }

    // MARK: staging / deployment

    private func stageSeparation() {
        let st = bodies[0]
        let ub = F9Body(name: "upper", segments: st.segments.filter { $0 !== segB })
        for s in ub.segments { s.offset -= DVec3(0, boosterTop, 0) }
        ub.orientation = st.orientation
        ub.position = st.toWorld(DVec3(0, boosterTop, 0))
        ub.omega = st.omega
        ub.updateMass()
        ub.altitude = st.altitude
        st.segments = [segB]
        st.name = "booster"
        let comS = st.comWorld
        st.updateMass()
        let vS = st.velocity
        let wW = simd_act(st.orientation, st.omega)
        ub.velocity = vS + simd_cross(wW, ub.comWorld - comS)
        st.velocity = vS + simd_cross(wW, st.comWorld - comS)
        let J = 160_000.0                                      // pneumatic pushers, N·s along the axis
        let ax = simd_act(st.orientation, DVec3(0, 1, 0))
        ub.velocity += ax * (J / ub.mass)
        st.velocity -= ax * (J / st.mass)
        bodies.append(ub)
        bodyB = st
        bodyU = ub
    }

    private func payloadSeparation() {
        guard let ub = body(of: segU) else { return }
        ub.segments.removeAll { $0 === segP }
        let pb = F9Body(name: "payload", segments: [F9Segment(payloadSpec, offset: .zero, fresh: false)])
        pb.orientation = ub.orientation
        pb.position = ub.toWorld(segP.offset)
        pb.omega = ub.omega
        let comU = ub.comWorld
        ub.updateMass(); pb.updateMass()
        let wW = simd_act(ub.orientation, ub.omega)
        let v0 = ub.velocity
        pb.velocity = v0 + simd_cross(wW, pb.comWorld - comU)
        ub.velocity = v0 + simd_cross(wW, ub.comWorld - comU)
        let ax = simd_act(ub.orientation, DVec3(0, 1, 0))
        let J = 0.3 * pb.mass * ub.mass / (pb.mass + ub.mass)    // 0.3 m/s relative
        pb.velocity += ax * (J / pb.mass)
        ub.velocity -= ax * (J / ub.mass)
        pb.altitude = ub.altitude
        bodies.append(pb)
        bodyP = pb
        payloadSep = true
    }

    // MARK: autopilot

    /// Usable propellant (kg) above a reserve fraction of the full load, limited by the scarcer tank at O/F.
    func usable(_ seg: F9Segment, reserve: Double) -> Double {
        guard let tl = seg.spec.lox, let tc = seg.spec.ch4 else { return 0 }
        let mr = seg.spec.mixtureRatio
        let lox = seg.lox - reserve * tl.capacity, ch4 = seg.ch4 - reserve * tc.capacity
        return max(0, min(lox * (1 + mr) / mr, ch4 * (1 + mr)))
    }

    private func enterPhase(_ p: String) { phase = p; phaseT = 0 }

    /// Builder crafts may have several upper-stage engines: the guidance flies the last one (`rvac`) and every other
    /// enabled upper engine follows it (same throttle command, lights and shuts down with it). No-op for the TSR.
    private func syncUpperEngines() {
        let lead = rvac
        for e in engines where e.segment === segU && e !== lead && e.enabled {
            e.sim.throttleCmd = lead.sim.throttleCmd
            let leadOn = lead.sim.phase.isRunning || lead.sim.phase.isStarting
            let idle = e.sim.phase == .safed || e.sim.phase == .purge
            if leadOn && idle && lead.enabled { e.sim.requestRelight() }
            if !leadOn && (e.sim.phase.isRunning || e.sim.phase.isStarting) { e.sim.requestShutdown() }
        }
    }

    /// Full-throttle thrust (current ambient) of all enabled upper-stage engines, and their thrust-weighted
    /// vacuum exhaust velocity (guidance on a multi-engine upper stage).
    private var upperThrust: (full: Double, ve: Double) {
        var f = 0.0, fv = 0.0
        for e in engines where e.segment === segU && e.enabled {
            let t = e.fullThrustEstimate
            f += t
            fv += t * e.vacuumExhaustVelocity
        }
        if f <= 0 { return (rvac.fullThrustEstimate, rvac.vacuumExhaustVelocity) }
        return (f, fv / f)
    }

    private func autopilot(_ dt: Double) {
        let st = bodies[0]
        switch phase {
        case "idle":
            controlNone()
        case "prelaunch":
            if !ignited {
                var n = 0
                for e in boosterEngines where e.enabled { e.sim.requestStart(); n += 1 }
                ignited = true
                event("ignition", "Ignition sequence start: \(n) engines")
            }
            let run = boosterEngines.filter { $0.enabled }
            let ok = run.allSatisfy { $0.sim.phase == .mainstage }
            var thrust = 0.0
            for e in run { thrust += e.sim.thrust }
            if ok && !run.isEmpty && thrust > 1.2 * st.mass * Atmosphere.g0 {
                st.held = false
                tLiftoff = time
                enterPhase("vertical")
                event("liftoff", String(format: "Liftoff, T/W %.2f", thrust / (st.mass * Atmosphere.g0)))
            }
            controlNone()
        case "vertical", "pitchKick", "gravityTurn", "guidedAscent":
            boosterGuidance(dt)
        case "mecoCoast":
            holdAttitude(bodies[0])
            if phaseT >= 2.0 {
                stageSeparation()
                sep = time
                event("stageSep", "Stage separation (pneumatic pushers)")
                enterPhase("s2Coast")
            }
        case "s2Coast":
            guard let ub = bodyU else { return }
            holdAttitude(ub, ullage: true)
            trackClearance()
            let rv = rvac
            if phaseT >= 4.5 && (rv.sim.phase == .safed || rv.sim.phase == .purge || rv.sim.phase == .shutdown) && rv.enabled {
                rv.sim.throttleCmd = 1.0
                rv.sim.requestRelight()
            }
            if rv.sim.phase == .mainIgnition && (ses == nil || apResumeS2) {
                if ses == nil {
                    ses = time
                    sesInfo = snapshot(ub)
                    event("SES", "Second-stage engine start")
                }
                apResumeS2 = false
                pegInit()
                enterPhase("s2Burn")
            }
        case "s2Burn":
            s2Guidance(dt)
        case "circCoast", "circBurn":
            circularize(dt)
        case "secoCoast":
            guard let ub = bodyU else { return }
            holdAttitude(ub)
            if !secoChecked && phaseT >= 2.0 {
                secoChecked = true
                afterSECO()
                if phase != "secoCoast" { return }
            }
            if phaseT >= 10.0 && !payloadSep && secoChecked {
                if fairing == "attached" { separateFairing(by: "autopilot") }
                if fairing == "separated" {
                    payloadSeparation()
                    paySepT = time
                    event("payloadSep", "Payload separation (banana deployed)")
                    enterPhase("done")
                }
            }
        case "done":
            if let ub = bodyU { holdAttitude(ub) }
        default:
            break
        }
    }

    private func controlNone() {
        for e in engines { e.sim.gimbal.cmdPitch = 0; e.sim.gimbal.cmdYaw = 0 }
        for t in thrusters { t.duty = 0 }
    }

    // MARK: booster guidance

    private func boosterGuidance(_ dt: Double) {
        let b = bodies[0]
        let comW = b.comWorld
        let (rhat, thHat) = planeFrame(comW)
        let vrel = b.velocity - simd_cross(DVec3(0, 0, F9Frames.earthRate), comW)
        let vin = vrel - nHat * simd_dot(vrel, nHat)
        let vup = simd_dot(b.velocity, rhat)
        let ph = phase
        engineOutManager(b)
        for e in boosterEngines where engineOutHandled.contains(e.id) && e.enabled && (e.sim.phase == .safed || e.sim.phase == .purge) {
            e.sim.requestRelight()
            engineOutHandled.remove(e.id)
            event("replan", "\(e.id) relit")
        }
        var d = rhat
        if ph == "vertical" {
            d = rhat
            if vup > 40.0 {
                enterPhase("pitchKick"); kickT0 = time
                event("pitchKick", "Pitch kick")
            }
        } else if ph == "pitchKick" {
            let kick = min(F9Tuning.kickAngle, F9Tuning.kickRate * (time - kickT0))
            d = rhat * cos(kick) + thHat * sin(kick)
            let vpitch = atan2(simd_dot(vin, thHat), simd_dot(vin, rhat))
            if kick >= F9Tuning.kickAngle && vpitch >= F9Tuning.kickAngle {
                enterPhase("gravityTurn"); event("gravityTurn", "Gravity turn (zero angle of attack)")
            }
        } else if ph == "gravityTurn" {
            let vmag = simd_length(vin)
            let grel = atan2(simd_dot(vin, rhat), simd_dot(vin, thHat))
            let gref = F9Tuning.interp(F9Tuning.gtProfile, vmag) * Double.pi / 180
            let amax = min(F9Tuning.alphaCapGT, F9Tuning.qAlphaMax / max(b.dynamicPressure, 1.0)) * Double.pi / 180
            let delta = vmag > F9Tuning.gtProfile[0].0 ? clampd(F9Tuning.kGT * (gref - grel), -amax, amax) : 0.0
            let th = grel + delta
            d = thHat * cos(th) + rhat * sin(th)
            if b.altitude > F9Tuning.guidedAlt && maxQ > 0 && b.dynamicPressure < F9Tuning.guidedQ {
                enterPhase("guidedAscent")
                gammaRef = atan2(simd_dot(b.velocity, rhat), simd_dot(b.velocity, thHat))
                event("guidedAscent", "Closed-loop ascent: flight-path angle to MECO target")
            }
        } else {
            let use = usable(segB, reserve: F9Tuning.mecoReserve)
            var mdot = 0.0
            for e in boosterEngines { mdot += e.sim.massFlow }
            let trem = use / max(mdot, 1.0)
            let frac = thrustFraction()
            let gEnd = (F9Tuning.gammaMECO + F9Tuning.loftPerLostThrust * (1 - frac)) * Double.pi / 180
            gammaRef += (gEnd - gammaRef) * dt / max(trem, 1.0)
            let gam = atan2(simd_dot(b.velocity, rhat), simd_dot(b.velocity, thHat))
            let amax = min(F9Tuning.alphaCap, F9Tuning.qAlphaMax / max(b.dynamicPressure, 1.0)) * Double.pi / 180
            let delta = clampd(F9Tuning.kGamma * (gammaRef - gam), -amax, amax)
            let th = gam + delta
            d = thHat * cos(th) + rhat * sin(th)
        }
        boosterThrottle(b)
        attitudeControl(b, d, dt)
        let anyRunning = boosterEngines.contains { $0.running }
        if (ph != "vertical" && usable(segB, reserve: F9Tuning.mecoReserve) <= 0) || (!anyRunning && time >= apGraceUntil) {
            for e in boosterEngines { e.sim.requestShutdown() }
            meco = time
            mecoInfo = snapshot(b)
            event("MECO", "MECO: all engines shut down together")
            enterPhase("mecoCoast")
        }
    }

    private func thrustFraction() -> Double {
        let n = boosterEngines.filter { $0.enabled && ($0.sim.phase == .mainstage || $0.sim.phase == .ramp || $0.sim.phase == .mainIgnition) }.count
        return Double(n) / 9.0
    }

    private func engineOutManager(_ b: F9Body) {
        for e in boosterEngines {
            if engineOutHandled.contains(e.id) { continue }
            guard !e.enabled || e.sim.phase == .shutdown || e.sim.phase == .purge || e.sim.phase == .safed else { continue }
            engineOutHandled.insert(e.id)
            let run = boosterEngines.filter { !engineOutHandled.contains($0.id) && $0.enabled }
            let n = run.count
            if n == 0 { return }
            var cx = 0.0, cz = 0.0
            for e2 in run { cx += e2.slot.pivot.x; cz += e2.slot.pivot.z }
            cx /= Double(n); cz /= Double(n)
            let off = (cx * cx + cz * cz).squareRoot()
            let arm = max(b.com.y - (boosterSpec.engines.first?.pivot.y ?? F9Assembly.boosterEnginePivotY), 1.0)
            let trim = atan2(off, arm) * 180 / Double.pi
            event("engineOut", String(format: "%@ out: %d engines left; thrust centroid offset %.2f m -> %.2f deg trim", e.id, n, off, trim))
            if trim > 0.5 * 6.0 && e.slot.ring {
                let px = e.slot.pivot.x, pz = e.slot.pivot.z
                var best: (Double, F9Engine)? = nil
                for e2 in boosterEngines where !engineOutHandled.contains(e2.id) && e2.slot.ring {
                    let dd = e2.slot.pivot.x * px + e2.slot.pivot.z * pz
                    if best == nil || dd < best!.0 { best = (dd, e2) }
                }
                if let bb = best {
                    bb.1.sim.requestShutdown()
                    event("replan", "Opposite engine \(bb.1.id) shut down to balance thrust")
                }
            }
            event("replan", String(format: "Re-plan: throttle up remaining engines, longer burn (MECO re-predicted), MECO flight-path target +%.1f deg",
                                   F9Tuning.loftPerLostThrust * (1 - thrustFraction())))
            trims.append((e.id, off, trim))
        }
    }

    private func boosterThrottle(_ b: F9Body) {
        let run = boosterEngines.filter { $0.enabled && $0.running }
        if run.isEmpty { return }
        let m = b.mach
        let bucket = 1 - (1 - F9Tuning.bucketMin) * smoothstepd(0.70, 0.90, m) * (1 - smoothstepd(1.25, 1.55, m))
        if bucket < 0.99 && bucketState == 0 { bucketState = 1; event("throttleBucket", "Max-Q throttle bucket") }
        if bucketState == 1 && bucket >= 0.999 && m > 1.55 { bucketState = 2; event("throttleUp", "Throttle up after max-Q") }
        // water-fill the wanted cluster thrust over the engines' player throttle limits (capped ones saturate,
        // the rest throttle up to make up the difference)
        let want: Double = min(1.0, bucket * 9.0 / Double(run.count)) * Double(run.count)
        let caps: [Double] = run.map { max($0.throttleLimit, $0.sim.def.minThrottle) }.sorted()
        var rem = want
        var k = caps.count
        for c in caps {
            let share: Double = rem / Double(max(k, 1))
            if c >= share { break }
            rem -= c
            k -= 1
        }
        let base: Double = k > 0 ? min(1.0, rem / Double(k)) : 1.0
        var f100 = 0.0
        for e in run { f100 += e.fullThrustEstimate }
        let lim = F9Tuning.aMaxBooster * Atmosphere.g0 * b.mass / max(f100, 1.0)
        let thr = clampd(min(base, lim), 0.4, 1.0)
        for e in run { e.sim.throttleCmd = clampd(thr + e.diff, 0.4, 1.0) }
    }

    // MARK: second stage (PEG)

    private struct PEGState { var r: Double; var vr: Double; var vt: Double; var vn: Double; var ve: Double; var a: Double; var rhat: DVec3; var thHat: DVec3 }

    private func pegState(_ b: F9Body) -> PEGState {
        let comW = b.comWorld
        let r = simd_length(comW)
        let (rhat, thHat) = planeFrame(comW)
        let e = rvac
        let ut = upperThrust
        let ve = ut.ve
        let thr = ut.full * clampd(e.sim.throttleCmd, e.sim.def.minThrottle, 1.0)
        let a = max(thr / b.mass, 0.5)
        return PEGState(r: r, vr: simd_dot(b.velocity, rhat), vt: simd_dot(b.velocity, thHat), vn: simd_dot(b.velocity, nHat),
                        ve: ve, a: a, rhat: rhat, thHat: thHat)
    }

    private func pegInit() {
        guard let b = bodyU else { return }
        let s = pegState(b)
        let vtT = sqrt(F9Frames.mu / rT)
        let dv0 = (rT * vtT - s.r * s.vt) / ((s.r + rT) / 2) + 0.6 * abs(s.vr)
        let tau = s.ve / s.a
        peg = PEG()
        peg.T = tau * (1 - exp(-dv0 / s.ve))
        peg.t0 = time
        peg.dv = dv0
        for _ in 0..<F9Tuning.pegInitIters { pegUpdate(initial: true) }
    }

    /// One PEG major cycle at time-to-go T: (A, B, T_new, Δv) or nil when the solution is unusable.
    private func pegSolve(_ Tin: Double) -> (Double, Double, Double, Double)? {
        guard let b = bodyU else { return nil }
        let s = pegState(b)
        let tau = s.ve / s.a
        let T = clampd(Tin, 1.0, tau * 0.98)
        let vtT = sqrt(F9Frames.mu / rT)
        let ve = s.ve, r = s.r, vr = s.vr, vt = s.vt, a = s.a
        let b0 = -ve * log(1 - T / tau)
        let b1 = b0 * tau - ve * T
        let c0 = b0 * T - b1
        let c1 = c0 * tau - ve * T * T / 2
        let mb0 = 0.0 - vr
        let mb1 = rT - r - vr * T
        let det = b0 * c1 - b1 * c0
        if abs(det) < 1e-9 { return nil }
        let A = (c1 * mb0 - b1 * mb1) / det
        let B = (-c0 * mb0 + b0 * mb1) / det
        let h = r * vt, hT = rT * vtT, dh = hT - h
        let rbar = (r + rT) / 2
        let C = (F9Frames.mu / (r * r) - vt * vt / r) / a
        let fr = A + C
        let aT = a / (1 - T / tau)
        let CT = (F9Frames.mu / (rT * rT) - vtT * vtT / rT) / aT
        let frT = A + B * T + CT
        let frdot = (frT - fr) / T
        let fth = 1 - fr * fr / 2
        let fthd = -fr * frdot
        let fthdd = -frdot * frdot / 2
        let den = fth + fthd * tau + fthdd * tau * tau
        if abs(den) < 1e-6 { return nil }
        let num: Double = dh / rbar + ve * T * (fthd + fthdd * tau) + fthdd * ve * T * T / 2
        let dv = num / den
        if !(dv > 0) || abs(fr) > F9Tuning.pegFrMax || abs(frT) > F9Tuning.pegFrMax { return nil }
        let Tn = tau * (1 - exp(-dv / ve))
        return (A, B, Tn, dv)
    }

    private func pegUpdate(initial: Bool = false) {
        let tgo = initial ? peg.T : peg.T - (time - peg.t0)
        guard let sol = pegSolve(tgo) else {
            if initial { peg.T *= 1.1 }
            peg.last = time
            if !initial {
                peg.bad += 1; peg.ok = 0
                if peg.bad >= F9Tuning.pegBadLimit && !peg.fallback {
                    peg.fallback = true
                    event("replan", "PEG has no solution from this state: best-effort climb-and-accelerate steering")
                }
            }
            return
        }
        let (A, B, TnRaw, dv) = sol
        if !initial {
            peg.bad = 0; peg.ok += 1
            if peg.fallback && peg.ok >= 4 {
                peg.fallback = false
                event("replan", "PEG re-converged: closed-loop insertion resumed")
            }
        }
        let Tn = tgo + F9Tuning.pegRelax * (TnRaw - tgo)
        peg.A = A; peg.B = B; peg.T = Tn; peg.t0 = time; peg.last = time; peg.dv = dv
        if initial { return }
        peg.good += 1
        guard let b = bodyU else { return }
        let s = pegState(b)
        let need = b.mass * (1 - exp(-dv / s.ve))
        let have = usable(segU, reserve: F9Tuning.s2Reserve)
        peg.short = (peg.good > 5 && need > have) ? peg.short + 1 : 0
        if peg.short >= 3 && rT > F9Frames.earthRadius + F9Tuning.minTargetAlt {
            let old = rT
            rT = max(rT - F9Tuning.retargetStep, F9Frames.earthRadius + F9Tuning.minTargetAlt)
            shortfall = rTNominal - rT
            peg.short = 0
            event("replan", String(format: "S2 propellant short by %.1f t: re-target %.0f -> %.0f km circular", (need - have) / 1000,
                                   (old - F9Frames.earthRadius) / 1000, (rT - F9Frames.earthRadius) / 1000))
        }
    }

    private func s2Guidance(_ dt: Double) {
        guard let b = bodyU else { return }
        let e = rvac
        let s = e.sim
        let tgo = peg.T - (time - peg.t0)
        if !peg.frozen && time - peg.last >= F9Tuning.pegCycle {
            if tgo > F9Tuning.pegFreeze { pegUpdate() } else { peg.frozen = true }
        }
        if peg.frozen && tgo < -F9Tuning.pegFreeze && !peg.fallback {
            event("replan", "PEG re-converge (cutoff overdue)")
            pegInit()
        }
        let st = pegState(b)
        let C = (F9Frames.mu / (st.r * st.r) - st.vt * st.vt / st.r) / st.a
        var fr: Double
        if peg.fallback {
            let vrCmd = clampd((rT - st.r) / 40.0, -100.0, 250.0)
            fr = clampd(C + (vrCmd - st.vr) / (st.a * 15.0), -0.3, 0.95)
        } else {
            fr = clampd(peg.A + peg.B * (time - peg.t0) + C, -0.95, 0.95)
        }
        let tg = max(peg.T - (time - peg.t0), 5.0)
        let fn = clampd(-st.vn / (st.a * max(tg, 20.0)), -0.05, 0.05)
        let ft = max(1 - fr * fr - fn * fn, 0.0).squareRoot()
        let d = st.rhat * fr + st.thHat * ft + nHat * fn
        let f100 = upperThrust.full
        s.throttleCmd = clampd(F9Tuning.aMaxUpper * Atmosphere.g0 * b.mass / max(f100, 1.0), 0.4, 1.0)
        attitudeControl(b, d, dt)
        if fairing == "attached" {
            let v = simd_length(airVelocity(b))
            let fmh = 0.5 * Atmosphere.sample(altitude: b.altitude).density * v * v * v
            if (b.altitude >= 110_000 && fmh < F9Tuning.fmhLimit) || b.altitude >= 125_000 { separateFairing(by: "autopilot") }
        }
        var energy = simd_dot(b.velocity, b.velocity) / 2 - F9Frames.mu / simd_length(b.comWorld)
        let eT = -F9Frames.mu / (2 * rT)
        energy += simd_length(b.velocity) * (s.thrust / b.mass) * F9Tuning.secoTail
        let out = usable(segU, reserve: 0) <= 0 || !e.enabled || !s.phase.isRunning
        var cut = energy >= eT
        if peg.fallback {
            let ap = F9Frames.apsides(b.comWorld, b.velocity)
            cut = (ap.apoapsis ?? Double.infinity) >= rT - F9Frames.earthRadius
        }
        if cut || out {
            s.requestShutdown()
            seco = time
            secoInfo = snapshot(b)
            event("SECO", "SECO" + (out && !cut ? " (propellant depleted / engine out)" : ""))
            enterPhase("secoCoast")
            secoChecked = false
        }
    }

    private func afterSECO() {
        guard let b = bodyU else { return }
        let ap = F9Frames.apsides(b.comWorld, b.velocity)
        let e = rvac
        if let peri = ap.periapsis, let apo = ap.apoapsis, peri < rT - F9Frames.earthRadius - F9Tuning.circTol,
           usable(segU, reserve: 0) > 0, e.enabled {
            event("replan", String(format: "Periapsis %.0f km below target: coast to apoapsis (%.0f km) and circularize", peri / 1000, apo / 1000))
            enterPhase("circCoast")
        } else {
            enterPhase("secoCoast")
        }
    }

    private func circDir(_ b: F9Body) -> DVec3 {
        let s = pegState(b)
        let fr = clampd(-s.vr / (s.a * 20.0), -0.2, 0.2)
        let fn = clampd(-s.vn / (s.a * 20.0), -0.05, 0.05)
        let ft = max(1 - fr * fr - fn * fn, 0.0).squareRoot()
        return s.rhat * fr + s.thHat * ft + nHat * fn
    }

    private func circularize(_ dt: Double) {
        guard let b = bodyU else { return }
        let e = rvac
        let s = e.sim
        let st = pegState(b)
        let ap = F9Frames.apsides(b.comWorld, b.velocity)
        if phase == "circCoast" {
            let ra = (ap.apoapsis ?? 0) + F9Frames.earthRadius
            let dv = sqrt(F9Frames.mu / ra) - simd_length(ap.h) / ra
            let tb = max(dv, 0.0) / st.a
            let tApo = F9Frames.timeToApoapsis(b.comWorld, b.velocity)
            let lead = tb / 2 + 1.5
            attitudeControl(b, circDir(b), dt, ullage: tApo < lead + 8.0)
            if tApo <= lead && (s.phase == .safed || s.phase == .purge || s.phase == .shutdown) {
                s.throttleCmd = 1.0
                s.requestRelight()
                event("circBurn", "Circularization burn: second-stage relight")
                enterPhase("circBurn")
            }
            return
        }
        s.throttleCmd = clampd(F9Tuning.aMaxUpper * Atmosphere.g0 * b.mass / max(upperThrust.full, 1.0), 0.4, 1.0)
        attitudeControl(b, circDir(b), dt, ullage: !s.phase.isRunning)
        let ra: Double = ap.periapsis != nil ? min(rT, (ap.apoapsis ?? 0) + F9Frames.earthRadius) : rT
        let energy = simd_dot(b.velocity, b.velocity) / 2 - F9Frames.mu / simd_length(b.comWorld)
            + simd_length(b.velocity) * (s.thrust / b.mass) * F9Tuning.secoTail
        let out = usable(segU, reserve: 0) <= 0 || !e.enabled || (phaseT > 5.0 && !s.phase.isRunning)
        if (s.phase.isRunning && energy >= -F9Frames.mu / (2 * ra)) || out {
            s.requestShutdown()
            seco = time
            secoInfo = snapshot(b)
            event("SECO", out ? "SECO-2 (propellant depleted)" : "SECO-2 (circularization complete)")
            enterPhase("secoCoast")
            secoChecked = true
        }
    }

    // MARK: attitude control and allocation (gimbal → differential throttle → RCS)

    private func holdAttitude(_ b: F9Body, ullage: Bool = false) {
        if cmdDir == nil { cmdDir = simd_act(b.orientation, DVec3(0, 1, 0)) }
        attitudeControl(b, cmdDir ?? DVec3(0, 1, 0), F9Flight.dt, ullage: ullage)
    }

    private func attitudeControl(_ b: F9Body, _ d: DVec3, _ dt: Double, ullage: Bool = false) {
        cmdDir = d
        let I = b.inertia
        let yw = simd_act(b.orientation, DVec3(0, 1, 0)), zw = simd_act(b.orientation, DVec3(0, 0, 1))
        let e = simd_cross(yw, d)
        let s = simd_length(e), c = simd_dot(yw, d)
        let ang = atan2(s, c)
        let ew = s > 1e-9 ? e * (ang / s) : DVec3.zero
        let eb = simd_act(b.orientation.inverse, ew)
        let zref = -nHat
        var zt = zref - yw * simd_dot(zref, yw)
        var roll = 0.0
        if simd_length(zt) > 1e-6 {
            zt = simd_normalize(zt)
            roll = atan2(simd_dot(simd_cross(zw, zt), yw), simd_dot(zw, zt))
        }
        let E = DVec3(clampd(eb.x, -0.2, 0.2), clampd(roll, -0.3, 0.3), clampd(eb.z, -0.2, 0.2))
        let wn = F9Tuning.wnAttitude, z = 0.9, wr = F9Tuning.wnRoll
        let alpha = DVec3(wn * wn * E.x - 2 * z * wn * b.omega.x,
                          wr * wr * E.y - 2 * z * wr * b.omega.y,
                          wn * wn * E.z - 2 * z * wn * b.omega.z)
        let tau = I * alpha - b.aeroTorque
        let rem = allocateGimbal(b, tau)
        allocateRCS(b, rem, ullage: ullage)
    }

    /// Small-angle solve for a common pitch / yaw on every running engine plus a roll twist (ring engines deflect
    /// tangentially), including the thrust-centroid offset of an engine-out. Returns the torque left for the RCS.
    private func allocateGimbal(_ b: F9Body, _ tau: DVec3) -> DVec3 {
        let com = b.com
        let eng = engines.filter { b.contains($0.segment) }
        let run = eng.filter { $0.sim.thrust > 0.05 * $0.sim.def.thrustSeaLevelN && $0.running }
        for e in eng where !run.contains(where: { $0 === e }) { e.sim.gimbal.cmdPitch = 0; e.sim.gimbal.cmdYaw = 0 }
        if run.isEmpty { return tau }
        var Sy = 0.0, t0x = 0.0, t0z = 0.0, Sr2 = 0.0, Srx = 0.0, Srz = 0.0, Syx = 0.0, Syz = 0.0
        var rel: [DVec3] = []
        for e in run {
            let p = e.segment.toBody(e.slot.pivot) - com
            let T = e.sim.thrust
            rel.append(p)
            Sy += T * p.y; t0x += -p.z * T; t0z += p.x * T; Sr2 += T * (p.x * p.x + p.z * p.z)
            Srx += T * p.x; Srz += T * p.z; Syx += T * p.y * p.x; Syz += T * p.y * p.z
        }
        let sol = F9Flight.solve3([[Sy, 0.0, -Syx], [-Srx, -Srz, Sr2], [0.0, Sy, -Syz]],
                                  [tau.x - t0x, tau.y, tau.z - t0z], roll: Sr2 > 1)
        let pc = sol.0, yc = sol.1, k = sol.2
        var ach = DVec3.zero
        var maxsat = 0.0
        for (i, e) in run.enumerated() {
            let p = rel[i]
            let maxA = e.sim.gimbal.maxAngle
            let pi = clampd(pc - k * p.x, -maxA, maxA)
            let yi = clampd(yc - k * p.z, -maxA, maxA)
            e.sim.gimbal.cmdPitch = pi
            e.sim.gimbal.cmdYaw = yi
            let T = e.sim.thrust
            ach.x += p.y * T * pi - p.z * T
            ach.y += T * (-p.z * yi - p.x * pi)
            ach.z += p.x * T + p.y * T * yi
            maxsat = max(maxsat, abs(pc) / maxA, abs(yc) / maxA)
        }
        let rem = tau - ach
        if run.count > 1 {
            var den = 0.0
            for p in rel { den += p.x * p.x + p.z * p.z }
            let nom = run[0].sim.def.thrustSeaLevelN
            var dts: [Double] = []
            for p in rel { dts.append((maxsat > 0.7 && den > 1e-6) ? (-p.z * rem.x + p.x * rem.z) / den : 0.0) }
            let top = dts.max() ?? 0
            for (i, e) in run.enumerated() {
                let want = clampd((dts[i] - top) / nom, -0.10, 0.0)
                e.diff += (want - e.diff) * min(1.0, F9Flight.dt / 1.0)
            }
        }
        return rem
    }

    /// 3×3 solve (Cramer). Without roll authority (one engine on the axis) the roll unknown is dropped.
    static func solve3(_ M: [[Double]], _ v: [Double], roll: Bool) -> (Double, Double, Double) {
        if !roll {
            let sy = M[0][0]
            if abs(sy) < 1 { return (0, 0, 0) }
            return (v[0] / sy, v[2] / M[2][1], 0)
        }
        func det(_ a: [[Double]]) -> Double {
            let p1: Double = a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1])
            let p2: Double = a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0])
            let p3: Double = a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0])
            return p1 - p2 + p3
        }
        let d = det(M)
        if abs(d) < 1e-9 { return (0, 0, 0) }
        var out: [Double] = []
        for c in 0..<3 {
            var a = M
            for r in 0..<3 { a[r][c] = v[r] }
            out.append(det(a) / d)
        }
        return (out[0], out[1], out[2])
    }

    /// Angular acceleration (body x, y, z) the RCS of body b gives in either direction: 0.35 × the one-sided torque
    /// capacity, so a request on the pitch/yaw diagonal fits without saturating every port.
    private func rcsAngularAuthority(_ b: F9Body) -> DVec3 {
        let com = b.com
        var pos = DVec3.zero, neg = DVec3.zero
        for t in thrusters where t.enabled && t.segment.n2 > 0.1 && b.contains(t.segment) {
            let f: DVec3 = t.segment.vecToBody(-t.spec.exhaust)
            let arm: DVec3 = t.segment.toBody(t.spec.position) - com
            let tq: DVec3 = simd_cross(arm, f) * t.spec.force
            pos += simd_max(tq, DVec3.zero)
            neg += simd_max(-tq, DVec3.zero)
        }
        let cap: DVec3 = simd_min(pos, neg) * 0.35
        let inertia: DVec3 = simd_max(b.inertia, DVec3(repeating: 1))
        return cap / inertia
    }

    /// Spent booster after staging: cold-gas RCS attitude control (it has no aero surfaces). Coasts free for
    /// boosterFlipDelay s (clear of the upper stage), then flips engines-first into the airflow (body +Y against the
    /// air-relative velocity) and holds that for entry, the turn rate capped by boosterWMax and by what the RCS can
    /// stop in the remaining angle. Stands down above boosterRCSQMax (engine-first is aerodynamically stable) or when
    /// its N₂ is gone. Mirror: tools/tsr_harness/tsr_model.py booster_attitude.
    private func boosterAttitude() {
        guard let b = bodyB, let tSep = sep, !b.landed, !b.held else { return }
        if segB.n2 <= 0.1 || b.dynamicPressure > F9Tuning.boosterRCSQMax { return }
        if time - tSep < F9Tuning.boosterFlipDelay { return }
        let vair = airVelocity(b)
        let yw: DVec3 = simd_act(b.orientation, DVec3(0, 1, 0))
        if boosterCmd == nil { boosterCmd = yw }
        var d: DVec3 = boosterCmd ?? yw
        if simd_length(vair) >= 50 {
            d = -simd_normalize(vair)
            if boosterMode == "none" {
                boosterMode = "flip"
                event("boosterFlip", "Booster flip (RCS): engines first into the airflow")
            }
        }
        let e: DVec3 = simd_cross(yw, d)
        let sn = simd_length(e)
        let c = simd_dot(yw, d)
        let ang = atan2(sn, c)
        var ew = DVec3.zero
        if sn >= 1e-6 {
            ew = e * (ang / sn)
        } else if c < 0 {
            ew = simd_act(b.orientation, DVec3(1, 0, 0)) * Double.pi
        }
        let eb: DVec3 = simd_act(b.orientation.inverse, ew)
        if boosterMode == "flip" && ang < 10 * Double.pi / 180 {
            boosterMode = "entry"
            event("boosterEntryAttitude", "Booster engines-first, holding for entry")
        }
        let aA = rcsAngularAuthority(b)
        func rateCmd(_ ei: Double, _ ai: Double) -> Double {
            let brake: Double = (2 * 0.6 * ai * abs(ei)).squareRoot()
            let mag: Double = min(F9Tuning.boosterWMax, min(brake, 0.8 * abs(ei)))
            return ei < 0 ? -mag : mag
        }
        var wx = rateCmd(eb.x, aA.x)
        var wz = rateCmd(eb.z, aA.z)
        let wl = (wx * wx + wz * wz).squareRoot()
        if wl > F9Tuning.boosterWMax {
            let k: Double = F9Tuning.boosterWMax / wl
            wx *= k; wz *= k
        }
        // ask only for what the thrusters can give (a saturated request fires every port and wastes the N₂)
        let ax: Double = clampd((wx - b.omega.x) / 0.8, -aA.x, aA.x)
        let ay: Double = clampd(-b.omega.y / 1.5, -aA.y, aA.y)
        let az: Double = clampd((wz - b.omega.z) / 0.8, -aA.z, aA.z)
        let tau: DVec3 = b.inertia * DVec3(ax, ay, az) - b.aeroTorque
        allocateRCSDirect(b, tau)
    }

    /// Fuel-lean RCS allocation (spent booster): fire the ports whose torque points along the wanted torque (≥
    /// boosterRCSSelect of the best one), all at the one duty that gives |tau|; the small net side force and the
    /// cross-axis leakage are corrected next step. Mirror: tsr_model.py allocate_rcs_direct.
    private func allocateRCSDirect(_ b: F9Body, _ tau: DVec3) {
        let ths = thrusters.filter { b.contains($0.segment) }
        for t in ths { t.duty = 0 }
        let act = ths.filter { $0.enabled && $0.segment.n2 > 0.1 }
        let tn = simd_length(tau)
        if act.isEmpty || tn < 1 { return }
        let that: DVec3 = tau / tn
        let com = b.com
        var proj: [Double] = []
        for t in act {
            let f: DVec3 = t.segment.vecToBody(-t.spec.exhaust)
            let arm: DVec3 = t.segment.toBody(t.spec.position) - com
            proj.append(simd_dot(simd_cross(arm, f), that) * t.spec.force)
        }
        let best = proj.max() ?? 0
        if best <= 0 { return }
        var sum = 0.0
        for p in proj where p >= F9Tuning.boosterRCSSelect * best { sum += p }
        let u: Double = min(1, tn / sum)
        if u < F9Tuning.boosterRCSMinDuty { return }
        for (j, t) in act.enumerated() where proj[j] >= F9Tuning.boosterRCSSelect * best {
            t.duty = u
            t.warm = 0
        }
    }

    /// Cold-gas RCS: projected-gradient NNLS over the enabled thrusters of this body for the wanted torque, with a
    /// net-force penalty so rotation does not push the vehicle. A disabled thruster simply drops out (re-allocation).
    private func allocateRCS(_ b: F9Body, _ tau: DVec3, ullage: Bool) {
        let ths = thrusters.filter { b.contains($0.segment) }
        let act = ths.filter { $0.enabled && $0.segment.n2 > 0.1 }
        for t in ths where !act.contains(where: { $0 === t }) { t.duty = 0 }
        if act.isEmpty { return }
        let com = b.com
        var tq: [DVec3] = [], fv: [DVec3] = [], fm: [Double] = []
        var auth = 0.0
        for t in act {
            let f = t.segment.vecToBody(-t.spec.exhaust)
            let p = t.segment.toBody(t.spec.position)
            let tj = simd_cross(p - com, f)
            tq.append(tj); fv.append(f); fm.append(t.spec.force)
            auth += simd_length(tj) * t.spec.force
        }
        let n = act.count
        var u = [Double](repeating: 0, count: n)
        let tn = simd_length(tau)
        var solved = false
        if tn > F9Tuning.rcsDeadband * auth / Double(n) {
            solved = true
            let w2 = F9Tuning.rcsForceWeight * F9Tuning.rcsForceWeight
            var Lc = 0.0
            for j in 0..<n { Lc += fm[j] * fm[j] * (simd_dot(tq[j], tq[j]) + w2 * simd_dot(fv[j], fv[j])) }
            let stepSize = 1.0 / max(Lc, 1e-9)
            for j in 0..<n { u[j] = act[j].warm }
            for _ in 0..<F9Tuning.rcsIters {
                var res = -tau
                var resf = DVec3.zero
                for j in 0..<n {
                    res += tq[j] * (u[j] * fm[j])
                    resf += fv[j] * (u[j] * fm[j])
                }
                for j in 0..<n {
                    let g = fm[j] * (simd_dot(tq[j], res) + w2 * simd_dot(fv[j], resf))
                    u[j] = clampd(u[j] - stepSize * g * 1.8, 0, 1)
                }
            }
        }
        for j in 0..<n {
            var v = solved ? u[j] : 0
            act[j].warm = v
            if v < 0.02 { v = 0 }
            if ullage && fv[j].y > 0.9 { v = 1 }
            act[j].duty = v
        }
    }

    // MARK: bookkeeping

    private func trackClearance() {
        guard let bb = bodyB, let ub = bodyU else { return }
        let top = bb.toWorld(DVec3(0, boosterTop, 0))
        let exitP = ub.toWorld(upperSpec.engines.first?.exit ?? .zero)
        let ax = simd_act(ub.orientation, DVec3(0, 1, 0))
        let gap = simd_dot(exitP - top, ax)
        minClearance = min(minClearance, gap)
        sepClearance = gap
    }

    private func postStep() {
        guard let b = body(of: segU) else { return }
        if tLiftoff != nil && b.dynamicPressure > maxQ && (phase == "vertical" || phase == "pitchKick" || phase == "gravityTurn") {
            maxQ = b.dynamicPressure; maxQT = tPlus ?? 0; maxQAlt = b.altitude
        }
        if maxQ > 0 && b.dynamicPressure < 0.8 * maxQ && !maxQEventDone && phase != "prelaunch" {
            maxQEventDone = true
            events.append(F9Event(time: time, tPlus: maxQT, kind: "maxQ", text: String(format: "Max-Q %.1f kPa at %.1f km", maxQ / 1000, maxQAlt / 1000)))
        }
        if (fairing == "separated" || fairing == "opening") && !payloadSep {
            let rho = Atmosphere.sample(altitude: b.altitude).density
            let v = simd_length(airVelocity(b))
            let sg = 1.7415e-4 * (rho / 0.02).squareRoot() * v * v * v
            let fmh = 0.5 * rho * v * v * v
            var flux = min(sg, fmh)
            if fairing == "opening" { flux *= 0.3 }
            heatPeakFlux = max(heatPeakFlux, flux)
            heatLoad += flux * F9Flight.dt
            let sigma = 5.670374e-8
            let t4 = heatSkinT * heatSkinT * heatSkinT * heatSkinT
            let net: Double = flux - 0.9 * sigma * t4 + 0.9 * sigma * 250.0 * 250.0 * 250.0 * 250.0
            heatSkinT += net / (950 * 3600 * 0.003) * F9Flight.dt       // banana peel: 3 mm, 950 kg/m³, cp 3600
            heatPeakSkinT = max(heatPeakSkinT, heatSkinT)
            if flux > F9Tuning.fmhLimit && !heatFlags.contains("FMH_LIMIT_EXCEEDED") { heatFlags.append("FMH_LIMIT_EXCEEDED") }
            if heatSkinT > 373 && !heatFlags.contains("PEEL_SCORCHED") { heatFlags.append("PEEL_SCORCHED"); event("payloadHeat", "Payload skin > 100 C") }
            if heatSkinT > 600 && !heatFlags.contains("PAYLOAD_CHARRED") { heatFlags.append("PAYLOAD_CHARRED"); event("payloadHeat", "Payload skin > 600 K") }
        }
    }

    /// Telemetry of a body (the active vehicle unless given).
    func snapshot(_ bIn: F9Body? = nil) -> F9Telemetry {
        let b = bIn ?? activeBody
        var t = F9Telemetry()
        t.phase = phase
        t.tPlus = tPlus
        t.stage = b.contains(segB) ? 1 : 2
        let comW = b.comWorld
        t.altitude = b.altitude
        t.speedInertial = simd_length(b.velocity)
        let vrel = airVelocity(b)
        t.speedRelative = simd_length(vrel)
        t.verticalSpeed = simd_dot(b.velocity, simd_normalize(comW))
        let pad0 = F9Frames.rotZ(F9Frames.earthRate * time, F9Frames.up0)
        t.downrange = F9Frames.earthRadius * acos(clampd(simd_dot(simd_normalize(comW), pad0), -1, 1))
        let ap = F9Frames.apsides(comW, b.velocity)
        t.apoapsis = ap.apoapsis
        t.periapsis = ap.periapsis
        let hl = simd_length(ap.h)
        t.inclinationDeg = hl > 0 ? acos(clampd(ap.h.z / hl, -1, 1)) * 180 / Double.pi : 0
        t.mach = b.mach
        t.dynamicPressure = b.dynamicPressure
        t.maxQ = maxQ
        t.angleOfAttackDeg = b.alpha * 180 / Double.pi
        t.accelG = simd_length(b.nonGravAccelBody) / Atmosphere.g0
        t.ambientTemperature = b.ambient.temperature
        t.ambientPressure = b.ambient.pressure
        t.ambientDensity = b.ambient.density
        t.relativeHumidity = F9Tuning.relativeHumidity(b.altitude)
        t.freestreamBody = -b.vRelBody
        t.freestreamPad = F9Frames.padVector(-vrel, time: time)
        t.boosterPropellant = segB.lox + segB.ch4
        t.upperPropellant = segU.lox + segU.ch4
        t.boosterN2 = segB.n2
        t.upperN2 = segU.n2
        t.targetAltitude = rT - F9Frames.earthRadius
        t.shortfall = shortfall
        t.fairing = fairing
        t.payloadPeakHeatFlux = heatPeakFlux
        t.payloadSkinK = heatSkinT
        t.payloadFlags = heatFlags
        if let p = ap.periapsis { t.orbitAchieved = p > 140_000 }
        return t
    }

    // MARK: renderer API

    struct Pose { var position: DVec3; var orientation: simd_quatd }

    /// Pad-frame pose (x east, y up, z south, origin on the pad deck) of every segment that still exists, by
    /// segment name: "booster", "upper", "fairing.plusX", "fairing.minusX", "payload". The fairing halves include the
    /// hinge opening while they swing open.
    func segmentPoses() -> [String: Pose] {
        var out: [String: Pose] = [:]
        for b in bodies {
            let q = F9Frames.padOrientation(b.orientation, time: time)
            let p = F9Frames.padPosition(b.position, time: time)
            for s in b.segments {
                var off = s.offset
                var rot = s.rotation
                if fairing == "opening" && (s === segFp || s === segFm) {
                    let (hr, ht) = F9Flight.halfPose(side: s.spec.side, theta: fairingTheta, radius: fairingPlusSpec.radius)
                    off = s.offset + ht
                    rot = hr * s.rotation
                }
                out[s.name] = Pose(position: p + simd_act(q, off), orientation: q * rot)
            }
        }
        return out
    }

    /// Pad-frame CoM of the active vehicle (camera target).
    var activeCoMPad: DVec3 { F9Frames.padPosition(activeBody.comWorld, time: time) }

    var engineStates: [F9EngineState] {
        engines.map { e in
            F9EngineState(id: e.id, segment: e.segment.name, on: e.sim.combustion > 0.05, phase: e.sim.phase,
                          throttle: e.sim.throttleActualValue, thrust: e.sim.thrust,
                          gimbalPitch: e.sim.gimbal.pitch, gimbalYaw: e.sim.gimbal.yaw)
        }
    }

    var thrusterDuties: [String: Double] {
        var d: [String: Double] = [:]
        for t in thrusters { d[t.id] = t.duty }
        return d
    }
}

// MARK: - manual flight (Juno-style controls; ManualControl.swift)
//
// Autopilot off: the player's throttle drives the current stage's engines, the steering rings set a target attitude
// the controller turns to and holds (gimbal while the engines fire with the RCS blending in to help turn; RCS +
// reaction torque with the engines off), STAGE separates / jettisons / deploys, RCS translation pushes along the
// body axes. Any player input hands off from the autopilot (GameEngine); engageAutopilot() picks the mission up from
// the current state. Not mirrored in tools/tsr_harness/tsr_model.py (the autopilot path is; manual never runs there).

extension F9Flight {
    /// True while the autopilot flies (no manual input, none pending for liftoff).
    var autopilotOn: Bool { manual == nil && !manualPending }

    /// Local horizon frame at an ECI position: up, north, east.
    static func localFrame(_ p: DVec3) -> (up: DVec3, north: DVec3, east: DVec3) {
        let up: DVec3 = simd_normalize(p)
        var east: DVec3 = simd_cross(DVec3(0, 0, 1), up)
        if simd_length(east) < 1e-9 { east = DVec3(0, 1, 0) }
        east = simd_normalize(east)
        let north: DVec3 = simd_cross(up, east)
        return (up, north, east)
    }

    /// Unit ECI direction of (pitch above the horizon, heading from north) at an ECI position.
    static func direction(_ a: AttitudeAngles, at p: DVec3) -> DVec3 {
        let f = localFrame(p)
        let pr: Double = a.pitchDeg * Double.pi / 180
        let hr: Double = a.headingDeg * Double.pi / 180
        let horiz: DVec3 = f.north * cos(hr) + f.east * sin(hr)
        let v: DVec3 = f.up * sin(pr) + horiz * cos(pr)
        return simd_normalize(v)
    }

    /// Pitch / heading of an ECI direction at an ECI position.
    static func angles(of d: DVec3, at p: DVec3) -> AttitudeAngles {
        let f = localFrame(p)
        let u: DVec3 = simd_normalize(d)
        let pitch: Double = asin(clampd(simd_dot(u, f.up), -1, 1)) * 180 / Double.pi
        var hdg: Double = atan2(simd_dot(u, f.east), simd_dot(u, f.north)) * 180 / Double.pi
        if hdg < 0 { hdg += 360 }
        return AttitudeAngles(pitchDeg: pitch, headingDeg: hdg)
    }

    /// The vehicle the player flies (stack, then the upper stage).
    var controlledBody: F9Body { activeBody }

    /// Nose direction of the controlled vehicle.
    var noseAngles: AttitudeAngles {
        let b = controlledBody
        return F9Flight.angles(of: simd_act(b.orientation, DVec3(0, 1, 0)), at: b.comWorld)
    }

    /// Prograde of the controlled vehicle: air-relative below ManualTuning.surfaceFrameAltitude, orbital above.
    /// nil when it is (almost) not moving. Retrograde = the opposite direction.
    var prograde: (angles: AttitudeAngles, surface: Bool)? {
        let b = controlledBody
        let surface = b.altitude < ManualTuning.surfaceFrameAltitude
        let v: DVec3 = surface ? airVelocity(b) : b.velocity
        if simd_length(v) < 2 { return nil }
        return (F9Flight.angles(of: v, at: b.comWorld), surface)
    }

    static func retrograde(_ a: AttitudeAngles) -> AttitudeAngles {
        var h: Double = a.headingDeg + 180
        if h >= 360 { h -= 360 }
        return AttitudeAngles(pitchDeg: -a.pitchDeg, headingDeg: h)
    }

    /// Roll of body b about its nose from the autopilot's roll reference (degrees).
    func rollDeg(_ b: F9Body) -> Double {
        let yw: DVec3 = simd_act(b.orientation, DVec3(0, 1, 0))
        let zw: DVec3 = simd_act(b.orientation, DVec3(0, 0, 1))
        let zref: DVec3 = -nHat
        var zt: DVec3 = zref - yw * simd_dot(zref, yw)
        if simd_length(zt) < 1e-6 { return 0 }
        zt = simd_normalize(zt)
        return atan2(simd_dot(simd_cross(zt, zw), yw), simd_dot(zt, zw)) * 180 / Double.pi
    }

    /// Is any engine of the controlled vehicle making thrust?
    var controlledThrusting: Bool {
        let b = controlledBody
        return engines.contains { b.contains($0.segment) && $0.sim.thrust > 0 }
    }

    /// Engines the throttle drives: the booster while stacked, the upper stage after separation.
    private var stageSegment: F9Segment { bodyU == nil ? segB : segU }

    /// Player throttle as the engines see it (0…1, nil before any manual input).
    var stageThrottleCommand: Double {
        let seg = stageSegment
        let e = engines.first { $0.segment === seg && $0.enabled && ($0.sim.phase.isRunning || $0.sim.phase.isStarting) }
        return e?.sim.throttleCmd ?? 0
    }

    /// Autopilot toggle. Off: manual from now (or from liftoff when still on the pad). On: re-plan from here.
    func setAutopilot(_ on: Bool) {
        if on {
            if manual == nil && !manualPending { return }
            manualPending = false
            if manual != nil { engageAutopilot() }
            return
        }
        guard manual == nil else { return }
        if tLiftoff == nil { manualPending = true; return }
        takeManual()
    }

    /// Hand the controls to the player, seeded from the current state (no jump in attitude or throttle).
    private func takeManual() {
        let b = controlledBody
        var m = ManualInput()
        let nose = noseAngles
        m.targetPitchDeg = nose.pitchDeg
        m.targetHeadingDeg = nose.headingDeg
        m.targetRollDeg = rollDeg(b)
        let seg = stageSegment
        let run = engines.first { $0.segment === seg && $0.enabled && ($0.sim.phase.isRunning || $0.sim.phase.isStarting) }
        m.throttle = run.map { clampd($0.sim.throttleCmd, 0, 1) } ?? 0
        m.rcs = thrusters.contains { $0.enabled }
        manual = m
        manualPending = false
        if phase == "mecoCoast" && bodyU == nil { manualSepAt = time + max(0, 2.0 - phaseT) }
        enterPhase("manual")
        event("manual", "Autopilot off: manual control")
    }

    /// Autopilot back on: pick the mission up from the current state (booster ascent, staging, S2 burn / coast).
    private func engageAutopilot() {
        manual = nil
        for bd in bodies { bd.wheelActive = false; bd.wheelTorque = .zero }
        let b = controlledBody
        cmdDir = simd_act(b.orientation, DVec3(0, 1, 0))
        if bodyU == nil {
            if manualSepAt != nil || usable(segB, reserve: F9Tuning.mecoReserve) <= 0 {
                manualSepAt = nil
                for e in boosterEngines { e.sim.requestShutdown() }
                if meco == nil { meco = time; mecoInfo = snapshot(b) }
                enterPhase("mecoCoast")
            } else {
                for e in boosterEngines where e.enabled && !(e.sim.phase.isRunning || e.sim.phase.isStarting) {
                    e.sim.requestRelight()
                    apGraceUntil = time + 6
                }
                if b.altitude > F9Tuning.guidedAlt {
                    let (rhat, thHat) = planeFrame(b.comWorld)
                    gammaRef = atan2(simd_dot(b.velocity, rhat), simd_dot(b.velocity, thHat))
                    enterPhase("guidedAscent")
                } else {
                    enterPhase("gravityTurn")
                }
            }
            event("manual", "Autopilot on: booster ascent resumes from here")
            return
        }
        let rv = rvac
        let ap = F9Frames.apsides(b.comWorld, b.velocity)
        let tgtAlt: Double = rT - F9Frames.earthRadius
        if rv.sim.phase.isRunning {
            if ses == nil { ses = time; sesInfo = snapshot(b) }
            pegInit()
            enterPhase("s2Burn")
            event("manual", "Autopilot on: second-stage guidance re-planned from here")
        } else if let peri = ap.periapsis, peri >= tgtAlt - F9Tuning.circTol {
            secoChecked = true
            if seco == nil { seco = time }
            enterPhase(payloadSep ? "done" : "secoCoast")
            event("manual", "Autopilot on: in orbit, holding attitude")
        } else if let apo = ap.apoapsis, apo >= tgtAlt - F9Tuning.circTol, rv.enabled, usable(segU, reserve: 0) > 0 {
            enterPhase("circCoast")
            event("manual", "Autopilot on: coast to apoapsis and circularize")
        } else if rv.enabled && usable(segU, reserve: 0) > 0 {
            apResumeS2 = true
            enterPhase("s2Coast")
            phaseT = 4.5
            event("manual", "Autopilot on: second-stage relight, guidance re-plans")
        } else {
            enterPhase("done")
            event("manual", "Autopilot on: no propellant left, holding attitude")
        }
    }

    /// STAGE: next event of the vehicle. On the pad = launch; stacked = MECO + separation; then the fairing, then the
    /// payload. Returns what happened ("launch", "stage", "fairing", "payload") or nil when nothing is left.
    @discardableResult
    func stage() -> String? {
        if phase == "idle" { launch(); return "launch" }
        guard tLiftoff != nil else { return nil }
        if bodyU == nil {
            if manualSepAt != nil { return nil }
            if manual == nil { return perform(.separate, on: "interstage") ? "stage" : nil }
            return manualStageSeparation() ? "stage" : nil
        }
        if fairing == "attached" { separateFairing(by: "player"); return "fairing" }
        if !payloadSep, fairing == "separated", let ub = bodyU, ub.contains(segP) {
            payloadSeparation()
            paySepT = time
            event("payloadSep", "Payload deployed (player)")
            if manual == nil { enterPhase("done") }
            return "payload"
        }
        return nil
    }

    /// Manual staging: MECO now, separation pushers after the tail-off (ManualTuning.stageSepDelay).
    fileprivate func manualStageSeparation() -> Bool {
        guard bodyU == nil, manualSepAt == nil else { return false }
        for e in boosterEngines { e.sim.requestShutdown() }
        if meco == nil {
            meco = time
            mecoInfo = snapshot(bodies[0])
        }
        event("MECO", "MECO (player staging): booster engines shut down")
        manualSepAt = time + ManualTuning.stageSepDelay
        return true
    }

    /// One manual control step (replaces autopilot(dt) while the player flies).
    fileprivate func manualControl(_ dt: Double) {
        if manual == nil { takeManual() }
        guard var m = manual else { return }
        // the stick / roll buttons move the target
        if simd_length(m.stick) > 0.001 {
            if abs(m.stick.x) + abs(m.stick.y) > 0.001 { m.lock = .none }
            let k: Double = ManualTuning.stickRateDeg * dt
            m.targetPitchDeg = clampd(m.targetPitchDeg + m.stick.x * k, -90, 90)
            var h: Double = m.targetHeadingDeg + m.stick.y * k
            h = h.truncatingRemainder(dividingBy: 360)
            if h < 0 { h += 360 }
            m.targetHeadingDeg = h
            var r: Double = m.targetRollDeg + m.stick.z * ManualTuning.rollRateDeg * dt
            if r > 180 { r -= 360 }
            if r < -180 { r += 360 }
            m.targetRollDeg = r
            manual = m
        }
        if m.lock != .none, let pg = prograde {
            let a: AttitudeAngles = m.lock == .prograde ? pg.angles : F9Flight.retrograde(pg.angles)
            m.targetPitchDeg = a.pitchDeg
            m.targetHeadingDeg = a.headingDeg
            manual = m
        }
        if let ts = manualSepAt, time >= ts, bodyU == nil {
            manualSepAt = nil
            stageSeparation()
            sep = time
            event("stageSep", "Stage separation (player)")
        }
        let b = controlledBody
        manualEngines(m)
        let rv = rvac
        if bodyU != nil && ses == nil && rv.sim.phase == .mainIgnition {
            ses = time
            sesInfo = snapshot(b)
            event("SES", "Second-stage engine start")
        }
        let starting = engines.contains { b.contains($0.segment) && $0.segment === stageSegment && $0.sim.phase.isStarting && !$0.sim.phase.isRunning }
        manualAttitude(b, m, dt, ullage: starting && bodyU != nil)
    }

    /// Throttle → the current stage's engines: 0 shuts them down, above 0 runs (relighting when needed), out of
    /// propellant shuts them down. Extra upper-stage engines follow the lead one (syncUpperEngines).
    private func manualEngines(_ m: ManualInput) {
        let seg = stageSegment
        let thr: Double = clampd(m.throttle, 0, 1)
        let fuel: Bool = usable(seg, reserve: 0) > 0
        let upperClear: Bool = seg !== segU || time - (sep ?? -1e9) >= ManualTuning.upperLightDelay
        for e in engines where e.segment === seg && e.enabled {
            if seg === segU && e !== rvac { continue }
            if thr <= 0.001 || !fuel {
                if e.sim.phase.isRunning || e.sim.phase.isStarting { e.sim.requestShutdown() }
                continue
            }
            e.sim.throttleCmd = max(thr, e.sim.def.minThrottle)
            let off = e.sim.phase == .safed || e.sim.phase == .purge || e.sim.phase == .shutdown
            if off && upperClear { e.sim.requestRelight() }
        }
    }

    /// Angular acceleration (body x, y, z) the controller can count on: gimbal (engines firing), RCS (when on),
    /// reaction torque.
    private func manualAuthority(_ b: F9Body, rcs: Bool) -> DVec3 {
        var tq = DVec3.zero
        let com = b.com
        for e in engines where b.contains(e.segment) && e.running {
            let p: DVec3 = e.segment.toBody(e.slot.pivot) - com
            let arm: Double = abs(p.y)
            let side: Double = e.sim.thrust * sin(e.sim.gimbal.maxAngle) * arm
            tq += DVec3(side, 0, side)
        }
        let I: DVec3 = simd_max(b.inertia, DVec3(repeating: 1))
        var a: DVec3 = tq / I
        if rcs { a += rcsAngularAuthority(b) }
        a += DVec3(repeating: ManualTuning.wheelAccel)
        return simd_max(a, DVec3(repeating: 1e-4))
    }

    /// Turn to the target attitude and hold it: rate command (braking curve from the available authority) → angular
    /// acceleration → torque, split gimbal / RCS / reaction torque.
    private func manualAttitude(_ b: F9Body, _ m: ManualInput, _ dt: Double, ullage: Bool) {
        let tgt = AttitudeAngles(pitchDeg: m.targetPitchDeg, headingDeg: m.targetHeadingDeg)
        let d: DVec3 = F9Flight.direction(tgt, at: b.comWorld)
        cmdDir = d
        let yw: DVec3 = simd_act(b.orientation, DVec3(0, 1, 0))
        let e: DVec3 = simd_cross(yw, d)
        let sn: Double = simd_length(e)
        let c: Double = simd_dot(yw, d)
        let ang: Double = atan2(sn, c)
        var ew = DVec3.zero
        if sn >= 1e-9 {
            ew = e * (ang / sn)
        } else if c < 0 {
            ew = simd_act(b.orientation, DVec3(1, 0, 0)) * Double.pi
        }
        let eb: DVec3 = simd_act(b.orientation.inverse, ew)
        var rollErr: Double = (m.targetRollDeg - rollDeg(b)) * Double.pi / 180
        if rollErr > Double.pi { rollErr -= 2 * Double.pi }
        if rollErr < -Double.pi { rollErr += 2 * Double.pi }
        let auth = manualAuthority(b, rcs: m.rcs)
        func rateCmd(_ ei: Double, _ ai: Double) -> Double {
            let brake: Double = (2 * ManualTuning.brakeShare * ai * abs(ei)).squareRoot()
            let mag: Double = min(ManualTuning.maxRate, min(brake, 1.5 * abs(ei)))
            return ei < 0 ? -mag : mag
        }
        let wc = DVec3(rateCmd(eb.x, auth.x), rateCmd(rollErr, auth.y), rateCmd(eb.z, auth.z))
        let g: Double = ManualTuning.rateGain
        let ax: Double = clampd((wc.x - b.omega.x) * g, -auth.x, auth.x)
        let ay: Double = clampd((wc.y - b.omega.y) * g, -auth.y, auth.y)
        let az: Double = clampd((wc.z - b.omega.z) * g, -auth.z, auth.z)
        let tau: DVec3 = b.inertia * DVec3(ax, ay, az) - b.aeroTorque
        // engines firing: gimbal steers, the RCS takes a share of the pitch / yaw turn torque while turning
        let firing = engines.contains { b.contains($0.segment) && $0.running && $0.sim.thrust > 0 }
        var tauRCS = DVec3.zero
        var tauG: DVec3 = tau
        if firing && m.rcs && ang > ManualTuning.rcsAssistAngle {
            let share = DVec3(tau.x, 0, tau.z) * ManualTuning.rcsAssist
            tauRCS = share
            tauG = tau - share
        }
        let remG: DVec3 = allocateGimbal(b, tauG)
        let rem: DVec3 = remG + tauRCS
        // reaction torque: a small, fuel-free share of what is left
        let wl: DVec3 = b.inertia * ManualTuning.wheelAccel
        let wheel = DVec3(clampd(rem.x, -wl.x, wl.x), clampd(rem.y, -wl.y, wl.y), clampd(rem.z, -wl.z, wl.z))
        b.wheelTorque = wheel
        b.wheelActive = true
        let rcsTau: DVec3 = rem - wheel
        if m.rcs {
            var tr: DVec3 = simd_clamp(m.translate, DVec3(repeating: -1), DVec3(repeating: 1))
            if ullage { tr.y = max(tr.y, 1) }
            allocateRCSWrench(b, rcsTau, translate: tr)
        } else {
            for t in thrusters where b.contains(t.segment) { t.duty = 0 }
        }
    }

    /// Cold-gas RCS for a wanted torque AND a wanted body force (translation; −1…1 per axis of
    /// ManualTuning.translateShare × the summed thrust): the same projected-gradient NNLS as allocateRCS with the force
    /// target instead of zero. Manual flight only.
    private func allocateRCSWrench(_ b: F9Body, _ tau: DVec3, translate: DVec3) {
        let ths = thrusters.filter { b.contains($0.segment) }
        let act = ths.filter { $0.enabled && $0.segment.n2 > 0.1 }
        for t in ths where !act.contains(where: { $0 === t }) { t.duty = 0 }
        if act.isEmpty { return }
        let com = b.com
        var tq: [DVec3] = [], fv: [DVec3] = [], fm: [Double] = []
        var auth = 0.0, fsum = 0.0
        for t in act {
            let f: DVec3 = t.segment.vecToBody(-t.spec.exhaust)
            let p: DVec3 = t.segment.toBody(t.spec.position)
            let tj: DVec3 = simd_cross(p - com, f)
            tq.append(tj); fv.append(f); fm.append(t.spec.force)
            auth += simd_length(tj) * t.spec.force
            fsum += t.spec.force
        }
        let n = act.count
        let fWant: DVec3 = translate * (fsum * ManualTuning.translateShare)
        var u = [Double](repeating: 0, count: n)
        let tn = simd_length(tau)
        let wantForce = simd_length(translate) > 0.01
        let solved = wantForce || tn > F9Tuning.rcsDeadband * auth / Double(n)
        if solved {
            let w2: Double = F9Tuning.rcsForceWeight * F9Tuning.rcsForceWeight
            var Lc = 0.0
            for j in 0..<n { Lc += fm[j] * fm[j] * (simd_dot(tq[j], tq[j]) + w2 * simd_dot(fv[j], fv[j])) }
            let stepSize: Double = 1.0 / max(Lc, 1e-9)
            for j in 0..<n { u[j] = act[j].warm }
            for _ in 0..<F9Tuning.rcsIters {
                var res: DVec3 = -tau
                var resf: DVec3 = -fWant
                for j in 0..<n {
                    res += tq[j] * (u[j] * fm[j])
                    resf += fv[j] * (u[j] * fm[j])
                }
                for j in 0..<n {
                    let g: Double = fm[j] * (simd_dot(tq[j], res) + w2 * simd_dot(fv[j], resf))
                    u[j] = clampd(u[j] - stepSize * g * 1.8, 0, 1)
                }
            }
        }
        for j in 0..<n {
            var v: Double = solved ? u[j] : 0
            act[j].warm = v
            if v < 0.02 { v = 0 }
            act[j].duty = v
        }
    }
}
