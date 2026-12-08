// OrbitFrames.swift — reference frames + orbital helpers for the flight sim (OrbitFrames: μ, R⊕, ω⊕, pad latitude /
// longitude, ECI ↔ pad-frame conversions, apsides, orbit points, time to apoapsis) and the guidance / control
// constants (GuidanceTuning, mirrored in tools/tsr_harness/tsr_model.py).
// Depends on: MathUtil (DVec3, simd_quatd helpers).
// FlightSim flies every craft: the TSR preset and builder crafts (naming history: docs/ARCHITECTURE.md).
// Moved verbatim from FlightSim.swift (organize pass); no behaviour change. Foundation + simd only.

import Foundation
import simd

enum OrbitFrames {
    static let mu = 398600.4418e9
    static let earthRadius = 6_371_000.0
    static let earthRate = 7.2921159e-5
    static let padLatitude = 25.9970 * Double.pi / 180      // Starbase, South Texas
    static let padLongitude = -97.1570 * Double.pi / 180
    static let mountHeight = LaunchMount.seatHeight         // booster aft plane on the hold-down clamps (18.0 m, Pad B mount)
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
enum GuidanceTuning {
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
    // engines-off coast attitude (FlightSim.coastAttitude): bang-coast-bang on cold gas, fuel-lean ports
    static let coastRate = 0.0105              // rad/s turn-rate cap (~0.6°/s): the gas a turn costs is ∝ its peak rate
    static let coastBrakeShare = 0.5           // plan the stop with half the RCS angular acceleration
    static let coastRateDeadband = 0.0008      // rad/s: rate error that starts a pulse (hysteresis: stops at 30 %)
    static let coastAttDeadband = 0.4 * Double.pi / 180   // rad: pointing error held without firing
    static let coastRollDeadband = 45.0 * Double.pi / 180 // rad: roll is held loosely (no engine cares on a coast)
    static let coastQMax = 1_000.0             // Pa: above this the air matters, the stiff controller flies
    static let ullageDuty = 0.5                // duty of the +Y ports while an ullage settle is needed
    // ullage-gas vent settle (FlightSim.ventSettle): the start interlock's fallback when no RCS ullage comes
    static let ventSettleDelay = 1.5           // s a start waits on the RCS before venting
    static let ventSettleAccel = 0.02          // m/s² vent push (≈ 2 kN on a 100 t stage)
    static let ventSettleMaxHold = 150.0       // s a held start may wait while settling
    // spent booster after staging: RCS flip to engines-first and entry attitude hold (FlightSim.boosterAttitude)
    static let boosterFlipDelay = 3.0          // s after separation before the flip (upper stage clears)
    static let boosterWMax = 0.025             // rad/s flip rate cap (~1.4°/s: 2 kN cold gas on a ~6e7 kg·m² booster)
    static let boosterRCSQMax = 3000.0         // Pa: above this the air holds it engine-first, RCS stands down
    static let boosterRCSSelect = 0.6          // fire ports giving ≥ 60 % of the best torque per newton
    static let boosterRCSMinDuty = 0.08
    static let slewQ = 500.0                   // Pa: above this the attitude command slews at most slewRate
    static let slewRate = 1.5 * Double.pi / 180
    static let gridFinQMin = 400.0             // Pa: below this the grid fins have too little bite to steer
    static let gridFinAuthority = 0.01         // rad/s², planning value for the turn-rate brake when the fins steer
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
