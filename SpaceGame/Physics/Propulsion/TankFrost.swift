// TankFrost.swift — frost on the outside of cryogenic tank walls, per tank, from a wall energy + mass balance.
//
// Every tank wall (the barrel the liquid can wet, TankLiquidState.wallBottom…wallTop) is cut into ~0.25 m axial bins.
// Each bin carries its wall temperature Tw (4 mm stainless, ρ·c·t ≈ 15.8 kJ/m²K), its frost load mf (kg/m²) and a
// melt-water film mw (kg/m²). Per step:
//   • inside: wall wetted by liquid (nucleate / film boiling, h ≈ 600 W/m²K to the liquid temperature) or facing the
//     warm ullage pressurant (~300 K; h ≈ 4 W/m²K still, ≈ 40 W/m²K while pressurant pours in as the tank drains).
//     Wetted share per bin from the liquid surface, tilt included.
//   • outside: convection (natural, or turbulent flat plate at the airspeed, recovery temperature) + linearised
//     radiation to the surroundings + sunlight, in series with the frost layer's conduction (k ≈ 0.12 W/mK).
//   • frost surface above 0 °C (only with air, p > 611 Pa): it melts → water film (the damp band); water refreezes on a
//     cold wall, evaporates, runs off, and is blown off by the airflow.
//   • water vapour: deposition from humid air onto a surface below the frost point (frost grows), sublimation when the
//     surface is warmer (diffusion-limited in air, free-molecular Hertz–Knudsen in vacuum), heat-limited by the wall.
//   • mechanical shedding at high dynamic pressure once the bond has weakened (wall warming), the visible flaking.
// So the visible frost line LAGS the liquid: frost above a falling level only goes once the wall behind it has warmed
// and the frost has melted / sublimated — minutes on the pad, tens of seconds under max-q heating, many minutes in
// vacuum (only the warm ullage gas heats the wall). Frost only grows upward where liquid really wetted the wall long
// enough to chill it (a brief slosh splash barely frosts).
// The renderer draws what TankFrostOutput reports (frost top, opaque top, damp band, wall-cold top, flaking).
// Visual-only state: it never feeds back into the flight sim (the harness reference output is unchanged).
// Depends on: PropellantData (substances), Atmosphere constants. Foundation + simd only.

import Foundation
import simd

/// Air around one tank (from its FlightBody).
struct FrostAmbient: Equatable {
    var pressure: Double = Atmosphere.p0          // Pa
    var temperature: Double = 288.15              // K
    var density: Double = 1.225                   // kg/m³
    var airspeed: Double = 0                      // m/s, relative air (pad wind on the ground)
    var mach: Double = 0
    var dynamicPressure: Double = 0               // Pa
    var altitude: Double = 0                      // m
    var humidity: Double = 0.7                    // relative humidity at the surface (Texas Gulf coast ~70 %)
    var sun: Double = 1                           // 0 night … 1 sunlit
}

/// What the flight sim exports per tank for the frost model and the renderer (FlightSim.tankLiquidStates).
/// Segment frame: origin on the axis at the segment base, +Y up.
struct TankLiquidState: Equatable {
    var tankID: String
    var segment: String
    var role: TankRole
    var substance: PropellantSubstance
    var wallBottom: Double                        // m, bottom of the wall the liquid can wet (empty level)
    var wallTop: Double                           // m, top of that wall (full load + ullage)
    var axis: SIMD2<Double>                       // (x, z) of the tank axis
    var radius: Double                            // m, liquid radius
    var liquidBottom: Double                      // m, bottom of the liquid (> wallBottom when it floats off the dome)
    var level: Double                             // m, liquid surface on the tank axis
    var slope: SIMD2<Double>                      // free-surface slope dη/dx, dη/dz (slosh + lateral acceleration)
    var surfacePoint: DVec3                       // a point of the liquid surface (segment frame)
    var surfaceNormal: DVec3                      // free-surface normal toward the ullage (segment frame, unit)
    var fill: Double                              // mass / capacity
    var mass: Double                              // kg
    var insulated = false                         // foam (SOFI) outside the wall: the skin stays warm, no frost
    var ambient = FrostAmbient()
}

/// The renderer's per-tank frost description (segment-frame heights along the tank axis).
struct TankFrostOutput: Equatable {
    var frostTop: Double                          // crisp top edge of visible frost (≥ liquid level while the wall is frosted)
    var opaqueTop: Double                         // top of the thick, fully opaque frost (≤ frostTop; between: thinning)
    var wetTop: Double                            // top of the damp band left by melted frost (≥ frostTop)
    var coldTop: Double                           // top of the wall still at cryogenic temperature
    var wetAmount: Double                         // 0…1, how wet the damp band is
    var flaking: Double                           // 0…1, aero shedding intensity now
    var thickness: Double                         // 0…1, mean frost load of the frosted wall (brightness / body)
    var level: Double                             // liquid level on the axis (echo, for the vapour / checks)
    var frostedArea: Double                       // m² of visibly frosted wall (vapour emission)
}

enum FrostPhysics {
    static let wallC = 7_900.0 * 500.0 * 0.004    // J/m²K, 4 mm 304L stainless
    static let kFrost = 0.12                      // W/mK, rime frost
    static let rhoFrost = 300.0                   // kg/m³
    static let latentSub = 2.834e6                // J/kg ice → vapour
    static let latentFus = 3.34e5                 // J/kg ice → water
    static let latentVap = 2.50e6                 // J/kg water → vapour
    static let hBoil = 600.0                      // W/m²K wall → boiling cryogen
    static let hUllage = 4.0                      // W/m²K wall → still ullage gas (pad, coast)
    static let hUllageFlow = 40.0                 // W/m²K wall → ullage while pressurant flows in (tank draining)
    static let tUllage = 300.0                    // K, warm autogenous / GN2 pressurant: the wall above the liquid stays
                                                  // near ambient, so the frost line is crisp at the level
    static let hFoam = 1.2                        // W/m²K through ~25 mm SOFI (k ≈ 0.03)
    static let emissivity = 0.95
    static let sigma = 5.670374e-8
    static let mfVisible = 0.015                  // kg/m² (~0.05 mm): reads as frost
    static let mfOpaque = 0.04                    // kg/m² (~0.13 mm): fully opaque white (rime scatters strongly)
    static let mwVisible = 0.008                  // kg/m² water film that darkens the steel
    static let mfMax = 3.0                        // kg/m² cap (1 cm)
    static let rv = 461.5                         // J/kgK, water vapour gas constant
    static let tMelt = 273.15

    /// Liquid temperature as loaded (densified LOX ~66 K, CH4 ~92 K; LH2 at its boiling point; RP-1 at ambient: no frost).
    static func liquidTemperature(_ s: PropellantSubstance) -> Double {
        switch s {
        case .lox: return 66
        case .ch4: return 92
        case .lh2: return 20.3
        case .rp1, .apcp: return 288
        }
    }

    /// Saturation vapour pressure over ice (Murphy & Koop 2005), Pa.
    static func pSatIce(_ t: Double) -> Double {
        guard t > 110 else { return 0 }
        let a: Double = 9.550426 - 5723.265 / t
        let b: Double = 3.53068 * log(t) - 0.00728332 * t
        return exp(a + b)
    }
    /// Saturation vapour pressure over liquid water (Magnus, WMO), Pa.
    static func pSatWater(_ t: Double) -> Double {
        let c: Double = t - tMelt
        return 611.2 * exp(17.62 * c / (243.12 + c))
    }
    static func rhoVapour(_ p: Double, _ t: Double) -> Double { p / (rv * max(t, 1)) }

    /// Frost point (K) of air holding `vapour` kg/m³ (bisection on the ice saturation curve), ≥ 150 K.
    static func frostPoint(_ vapour: Double) -> Double {
        var lo = 150.0, hi = tMelt
        if rhoVapour(pSatIce(lo), lo) >= vapour { return lo }
        for _ in 0..<24 {
            let mid: Double = 0.5 * (lo + hi)
            if rhoVapour(pSatIce(mid), mid) < vapour { lo = mid } else { hi = mid }
        }
        return 0.5 * (lo + hi)
    }

    /// Water vapour in the free air (kg/m³): surface humidity thinning with a ~2.2 km scale height, never supersaturated.
    static func airVapour(_ a: FrostAmbient) -> Double {
        let sl: Double = a.humidity * rhoVapour(pSatWater(288.15), 288.15)
        let col: Double = sl * exp(-max(a.altitude, 0) / 2_200)
        let tA: Double = a.temperature
        let sat: Double = tA >= tMelt ? rhoVapour(pSatWater(tA), tA) : rhoVapour(pSatIce(tA), tA)
        return min(col, sat)
    }

    /// Outside convection coefficient (W/m²K) and adiabatic recovery temperature (K): natural convection off a cold
    /// vertical wall blended with a turbulent flat plate (x ≈ 20 m) at the airspeed.
    static func convection(_ a: FrostAmbient, surface ts: Double) -> (h: Double, tRec: Double) {
        let t: Double = max(a.temperature, 150)
        let rhoR: Double = max(a.density, 0) / 1.225
        let dT: Double = abs(t - ts)
        let hNat: Double = 1.31 * cbrt(dT) * pow(rhoR, 2.0 / 3.0)
        let mu: Double = 1.458e-6 * pow(t, 1.5) / (t + 110.4)
        let x = 20.0
        let re: Double = max(a.density, 0) * a.airspeed * x / mu
        let hF: Double = re > 1 ? 0.037 * pow(re, 0.8) * 0.89 * 0.025 / x : 0
        let h3: Double = hNat * hNat * hNat + hF * hF * hF
        let tRec: Double = t * (1 + 0.18 * a.mach * a.mach)
        return (cbrt(h3), tRec)
    }

    static func smooth(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
        let u: Double = min(max((x - e0) / (e1 - e0), 0), 1)
        return u * u * (3 - 2 * u)
    }
}

/// One tank's wall frost history.
final class TankFrostTank {
    let id: String
    private(set) var wallBottom: Double
    private(set) var wallTop: Double
    let n: Int
    var tw: [Double]
    var ts: [Double]
    var mf: [Double]
    var mw: [Double]
    var qLat: [Double]
    var reach: [Double]                           // share of the bin (from its bottom) the frost covers: a bin the
                                                  // liquid surface crosses frosts only up to the surface
    private(set) var shedRate: Double = 0
    private(set) var output: TankFrostOutput
    private var lastLevel: Double? = nil
    private var drainRate: Double = 0             // m/s the level falls (smoothed): pressurant flowing

    var binHeight: Double { (wallTop - wallBottom) / Double(n) }
    func center(_ i: Int) -> Double { wallBottom + (Double(i) + 0.5) * binHeight }

    init(_ s: TankLiquidState) {
        id = s.tankID
        wallBottom = s.wallBottom
        wallTop = max(s.wallTop, s.wallBottom + 0.1)
        let h: Double = wallTop - wallBottom
        n = max(8, min(160, Int((h / 0.25).rounded(.up))))
        let t0: Double = s.ambient.temperature
        tw = [Double](repeating: t0, count: n)
        ts = tw
        mf = [Double](repeating: 0, count: n)
        mw = [Double](repeating: 0, count: n)
        qLat = [Double](repeating: 0, count: n)
        reach = [Double](repeating: 0, count: n)
        output = TankFrostOutput(frostTop: wallBottom - 1, opaqueTop: wallBottom - 1, wetTop: wallBottom - 1, coldTop: wallBottom - 1,
                                 wetAmount: 0, flaking: 0, thickness: 0, level: s.level, frostedArea: 0)
    }

    func matches(_ s: TankLiquidState) -> Bool {
        abs(s.wallBottom - wallBottom) < 1e-6 && abs(max(s.wallTop, s.wallBottom + 0.1) - wallTop) < 1e-6
    }

    /// Pad loading history: the tank was filled from empty over `fillTime` s and held `holdTime` s at the given ambient
    /// (a real Starship load runs ~40 min, then a hold before liftoff), so frost is thickest low down and the line sits at the level.
    func spinUp(_ s: TankLiquidState, fillTime: Double = 2_400, holdTime: Double = 900, dt: Double = 30) {
        guard s.mass > 1 else { return }
        var st = s
        st.slope = .zero
        var t = 0.0
        while t < fillTime {
            let f: Double = (t + dt) / fillTime
            st.level = s.liquidBottom + (s.level - s.liquidBottom) * f
            step(st, dt)
            t += dt
        }
        st.level = s.level
        var th = 0.0
        while th < holdTime { step(st, dt); th += dt }
        shedRate = 0
        lastLevel = nil
        drainRate = 0
        refreshOutput(s)
    }

    /// Advance the wall by dt seconds (any dt: the wall temperature is integrated exactly, fluxes are clamped).
    func step(_ s: TankLiquidState, _ dt: Double) {
        let P = FrostPhysics.self
        let a = s.ambient
        let air: Bool = a.pressure > 611                                   // liquid water possible (triple point)
        let rvAir: Double = P.airVapour(a)
        let tLiq: Double = P.liquidTemperature(s.substance)
        let bh: Double = binHeight
        let tilt: Double = simd_length(s.slope) * s.radius
        let width: Double = max(bh, 2 * tilt)
        let solar: Double = 1361 * (air ? 0.75 : 1) * a.sun / Double.pi   // cylinder-averaged sunlight
        let airFrac: Double = min(1, a.pressure / 5_000)
        let tEnv: Double = 214 + (a.temperature - 10 - 214) * airFrac    // sky / ground / Earth-and-space radiation temperature
        let kn: Double = exp(-a.pressure / 10)                            // free-molecular share of the vapour exchange
        let rhoCp: Double = max(a.density, 1e-9) * 1005 * 0.897
        let q: Double = a.dynamicPressure
        if let l = lastLevel, dt > 0 {
            let r: Double = (l - s.level) / dt
            drainRate += (r - drainRate) * min(1, dt / 2)
        }
        lastLevel = s.level
        let hUll: Double = P.hUllage + (P.hUllageFlow - P.hUllage) * P.smooth(0.002, 0.02, drainRate)
        // sublimation may cool the wall at most halfway to the frost point (heat-limited, stable at any dt)
        let tFloorBase: Double = P.frostPoint(rvAir)
        var shed = 0.0
        for i in 0..<n {
            let y: Double = center(i)
            // wetted share (liquid between liquidBottom and the tilted surface)
            let wTop: Double = min(max((s.level - y) / width + 0.5, 0), 1)
            let wBot: Double = min(max((y - s.liquidBottom) / bh + 0.5, 0), 1)
            let w: Double = s.mass > 1 ? wTop * wBot : 0
            var Tw: Double = tw[i]
            var m: Double = mf[i]
            var water: Double = mw[i]
            let R: Double = max(m, 0.003) / (P.rhoFrost * P.kFrost)
            // outside: convection + radiation + sun → one conductance ho to an effective temperature To
            let cv = P.convection(a, surface: ts[i])
            let tm: Double = 0.5 * (ts[i] + tEnv)
            let hr: Double = 4 * P.emissivity * P.sigma * tm * tm * tm
            let absorb: Double = m > P.mfVisible ? 0.2 : 0.45
            let ho: Double = cv.h + hr
            let To: Double = (cv.h * cv.tRec + hr * tEnv + absorb * solar) / ho
            let U: Double = 1 / (1 / ho + R)
            // inside: boiling liquid / ullage gas (or foam)
            let hL: Double = w * P.hBoil
            let hG: Double = (1 - w) * hUll
            var hIn: Double = hL + hG
            let tIn: Double = (hL * tLiq + hG * P.tUllage) / max(hIn, 1e-9)
            if s.insulated { hIn = P.hFoam }
            // frost surface regime: melting at 0 °C (air only) or free
            let tsFree: Double = Tw + U * (To - Tw) * R
            let melting: Bool = air && m > 1e-4 && tsFree > P.tMelt
            let G: Double = melting ? 1 / R : U
            let Tg: Double = melting ? P.tMelt : To
            let src: Double = qLat[i]
            let gSum: Double = G + hIn
            let teq: Double = (G * Tg + hIn * tIn + src) / gSum
            Tw = teq + (Tw - teq) * exp(-dt * gSum / P.wallC)
            var Ts: Double = melting ? P.tMelt : Tw + U * (To - Tw) * R
            if m < 1e-4 { Ts = Tw + (To - Tw) * ho / (ho + 1e4) }
            // melting → water film
            if melting {
                let qIn: Double = ho * (To - P.tMelt)
                let qCond: Double = (P.tMelt - Tw) / R
                let rate: Double = max(0, qIn - qCond) / P.latentFus
                let dm: Double = min(m, rate * dt)
                m -= dm
                water += dm
            }
            // vapour exchange: deposition (frost grows) or sublimation (heat-limited by the wall)
            let hm: Double = air ? cv.h / rhoCp : 0
            let vHK: Double = (P.rv * max(Ts, 50) / (2 * Double.pi)).squareRoot() * kn
            let g: Double = hm + vHK
            let rSat: Double = P.rhoVapour(P.pSatIce(Ts), Ts)
            var flux: Double = g * (rvAir - rSat)                          // kg/m²s, + = deposition
            var lat = 0.0
            if flux > 0 {
                if Ts < P.tMelt && m < P.mfMax {
                    let boost: Double = Ts < 77 && air ? 2.5 : 1                // LH2: air condenses on the surface too (heavier rime)
                    let dm: Double = flux * boost * dt
                    m += dm
                    lat = P.latentSub * flux
                } else { flux = 0 }
            } else if m > 0 {
                let tFloor: Double = 0.5 * (Tw + tFloorBase)
                let heatCap: Double = max(0, P.wallC * (Tw - tFloor) / dt + ho * (To - Tw))
                let sub: Double = min(-flux, heatCap / P.latentSub, m / dt)
                m -= sub * dt
                Tw -= sub * P.latentSub * dt / P.wallC                      // the wall pays the latent heat
            }
            qLat[i] = lat
            // water film: refreeze on a cold wall, evaporate, blow off, run off
            if water > 0 {
                if Tw < P.tMelt - 8 && !melting {
                    let dm: Double = water * (1 - exp(-dt / 15))
                    water -= dm
                    m += dm
                } else {
                    let tF: Double = max(Tw, P.tMelt)
                    let rW: Double = P.rhoVapour(P.pSatWater(tF), tF)
                    let ev: Double = max(0, g * (rW - rvAir)) * dt
                    water -= min(water, ev)
                }
                water *= exp(-dt * q / 1_500)
                water = min(water, m > P.mfVisible ? 0.03 : 0.15)       // melt water drains through / off the frost
                if water < 1e-6 { water = 0 }
            }
            // mechanical shedding at high q once the bond weakens (the wall behind has warmed)
            if q > 2_000 && m > 0 {
                let bond: Double = w > 0.5 ? 0.03 : P.smooth(120, 240, Tw)
                let rate: Double = 0.05 * pow(q / 20_000, 1.5) * bond
                let d: Double = m * (1 - exp(-rate * dt))
                m -= d
                shed += d
            }
            if w > reach[i] && Tw < 200 { reach[i] = w }
            if m < 1e-3 { reach[i] = 0 }
            tw[i] = Tw
            ts[i] = Ts
            mf[i] = min(max(m, 0), P.mfMax)
            mw[i] = water
        }
        shedRate = shed / max(dt, 1e-6) / Double(n)
        refreshOutput(s)
    }

    /// Highest height where `v` crosses `thr` (interpolated between bin centres), nil if no bin reaches it.
    private func top(_ v: [Double], _ thr: Double, below: Bool = false) -> Double? {
        var hi = -1
        for i in stride(from: n - 1, through: 0, by: -1) {
            let hit: Bool = below ? v[i] < thr : v[i] >= thr
            if hit { hi = i; break }
        }
        if hi < 0 { return nil }
        let bh: Double = binHeight
        if hi == n - 1 { return wallTop }
        let a: Double = v[hi], b: Double = v[hi + 1]
        let den: Double = a - b
        let t: Double = abs(den) > 1e-12 ? min(max((a - thr) / den, 0), 1) : 0.5
        return center(hi) + t * bh
    }

    /// Top edge of frost at least `thr` thick: inside a bin the liquid surface only partly wetted, up to its reach;
    /// otherwise interpolated between bin centres where the load crosses `thr`.
    private func frostLine(_ thr: Double) -> Double? {
        var hi = -1
        for i in stride(from: n - 1, through: 0, by: -1) where mf[i] >= thr { hi = i; break }
        if hi < 0 { return nil }
        let bh: Double = binHeight
        let lo: Double = wallBottom + Double(hi) * bh
        if reach[hi] < 0.999 { return lo + bh * max(reach[hi], 0.02) }
        if hi == n - 1 { return wallTop }
        let a: Double = mf[hi], b: Double = mf[hi + 1]
        let den: Double = a - b
        let t: Double = abs(den) > 1e-12 ? min(max((a - thr) / den, 0), 1) : 0.5
        let y: Double = center(hi) + t * bh
        return min(y, lo + bh + bh * reach[hi + 1])
    }

    func refreshOutput(_ s: TankLiquidState) {
        let P = FrostPhysics.self
        let none: Double = wallBottom - 1
        var frost: Double = frostLine(P.mfVisible) ?? none
        var opaque: Double = frostLine(P.mfOpaque) ?? none
        // where the liquid is now and the wall below it is frosted, the frost reaches the liquid surface
        let lvl: Double = min(max(s.level, wallBottom), wallTop)
        let iL: Int = min(max(Int(((lvl - wallBottom) / binHeight - 0.75).rounded(.down)), 0), n - 1)
        if s.mass > 1 && mf[iL] >= P.mfVisible { frost = max(frost, lvl) }
        if s.mass > 1 && mf[iL] >= P.mfOpaque { opaque = max(opaque, lvl) }
        opaque = min(opaque, frost)
        let wet: Double = max(top(mw, P.mwVisible) ?? none, frost)
        let cold: Double = top(tw, 160, below: true) ?? none
        var wetMax = 0.0, sum = 0.0, cnt = 0.0, area = 0.0
        for i in 0..<n {
            let y: Double = center(i)
            if y > frost { wetMax = max(wetMax, mw[i]) } else { sum += mf[i]; cnt += 1 }
            if mf[i] >= P.mfVisible { area += binHeight * 2 * Double.pi * s.radius }
        }
        let thick: Double = cnt > 0 ? min(1, sum / cnt / 0.5) : 0
        output = TankFrostOutput(frostTop: frost, opaqueTop: opaque, wetTop: wet, coldTop: cold,
                                 wetAmount: min(1, wetMax / 0.05), flaking: min(1, shedRate / 0.004), thickness: thick,
                                 level: s.level, frostedArea: area)
    }
}

/// Every tank's frost of one flight (by tank id: survives staging, where FlightSegment objects are re-created).
final class TankFrostField {
    private(set) var tanks: [String: TankFrostTank] = [:]
    var stepInterval = 0.1                        // s of sim time between updates (10 Hz is plenty for a thermal model)
    private var pending = 0.0

    func reset() { tanks = [:]; pending = 0 }

    /// Advance by `dt` seconds of sim time. New tanks start from the pad loading history when `spinUp` (prelaunch),
    /// else from the same history (a vehicle that appears mid-flight was loaded on a pad too).
    func update(_ states: [TankLiquidState], dt: Double, spinUp: Bool = true) {
        var seen = Set<String>()
        for s in states {
            seen.insert(s.tankID)
            if let t = tanks[s.tankID], t.matches(s) { continue }
            let t = TankFrostTank(s)
            if spinUp { t.spinUp(s) } else { t.refreshOutput(s) }
            tanks[s.tankID] = t
        }
        for k in tanks.keys where !seen.contains(k) { tanks[k] = nil }
        pending += max(dt, 0)
        guard pending >= stepInterval else { return }
        let total: Double = pending
        pending = 0
        let nSub: Int = min(400, max(1, Int((total / 0.5).rounded(.up))))
        let sub: Double = total / Double(nSub)
        for s in states {
            guard let t = tanks[s.tankID] else { continue }
            for _ in 0..<nSub { t.step(s, sub) }
        }
    }

    func output(_ id: String) -> TankFrostOutput? { tanks[id]?.output }
}
