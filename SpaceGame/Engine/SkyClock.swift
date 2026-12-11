// SkyClock.swift — time of day at the launch site: where the Sun is in the pad frame (x east, y up, z south) for a
// local solar time on today's date (10 December: declination −22.9°, sunrise ≈ 6:48, sunset ≈ 17:12 at 26.0° N), and
// the key light that lights the scene — the Sun by day (reddened and dimmed by the air mass toward the horizon), the
// Moon by night (scaled by its phase), handing over through twilight. Also the night factor that brings out the stars
// and lets the exposure open up. Pure math: Foundation + simd. Depends on: OrbitFrames (pad latitude).

import Foundation
import simd

enum SkyClock {
    /// Solar declination for the game's date (10 December).
    static let declination = -22.9 * Double.pi / 180
    /// Default time of day: mid-morning, the Sun ~37° up in the south-east (the original fixed sun).
    static let defaultHours = 10.6

    /// Named times for the time-of-day picker (hours, label).
    static let presets: [(Double, String)] = [
        (6.95, "Sunrise"), (9.0, "Morning"), (12.0, "Noon"), (15.0, "Afternoon"),
        (17.1, "Sunset"), (17.65, "Dusk"), (21.0, "Night"), (0.0, "Midnight"),
    ]

    /// Unit vector toward the Sun (pad frame) at local solar time `hours`.
    static func sunDirection(hours: Double) -> DVec3 {
        let phi = OrbitFrames.padLatitude
        let dec = declination
        let H = (hours - 12) * Double.pi / 12
        let up = sin(phi) * sin(dec) + cos(phi) * cos(dec) * cos(H)
        let east = -cos(dec) * sin(H)
        let north = cos(phi) * sin(dec) - sin(phi) * cos(dec) * cos(H)
        return simd_normalize(DVec3(east, up, -north))
    }

    struct KeyLight {
        var direction: DVec3          // toward the light
        var intensity: Double         // FrameUniforms.lightDir.w units (4.6 = the noon-ish Sun)
        var color: SIMD3<Double>
        var night: Double             // 0 day … 1 full night (stars, exposure)
    }

    /// Diffuse skylight relative to a clear day (horizontal illuminance from the sky dome: ~20 klux with the Sun high,
    /// ~400 lux at sunset, ~3 lux at the end of civil twilight, ~0.01 lux at the end of nautical twilight, then
    /// airglow + starlight), plus the Moon's share at night, fading to almost nothing above the air. Bluish once the
    /// Sun is down. Used for smoke, vapour, spray and water, which are not lit through the environment map.
    static func skyAmbient(sunSin s: Double, moonIntensity: Double, altitude: Double) -> SIMD3<Double> {
        let e = asin(max(-1, min(1, s))) * 180 / Double.pi
        let table: [(Double, Double)] = [(-18, -3.7), (-12, -3.4), (-6, -2.2), (-3, -1.5), (0, -0.92), (5, -0.46), (20, -0.12), (45, 0)]
        var lg = table.first!.1
        if e >= table.last!.0 { lg = table.last!.1 } else if e > table.first!.0 {
            for i in 1..<table.count where e <= table[i].0 {
                let (e0, l0) = table[i - 1], (e1, l1) = table[i]
                lg = l0 + (l1 - l0) * (e - e0) / (e1 - e0)
                break
            }
        }
        let sky = pow(10, lg)
        let moon = moonIntensity / 4.6 * 0.3
        let dusk = 1 - smoothstepd(-0.05, 0.12, s)
        let tint = SIMD3<Double>(1, 1, 1) * (1 - dusk) + SIMD3<Double>(0.72, 0.84, 1.18) * dusk
        let air = max(exp(-max(altitude, 0) / 12_000), 0.02)
        return tint * (sky + moon) * air
    }

    /// Kasten–Young relative air mass for a sine of elevation (1 at the zenith, ~38 at the horizon).
    static func airMass(_ s: Double) -> Double {
        let c = min(max(s, 0), 1)
        let elev = asin(c) * 180 / Double.pi
        return 1 / (c + 0.50572 * pow(elev + 6.07995, -1.6364))
    }

    /// The Sun's (or, at night, the Moon's) light on the scene. `moon` = unit vector toward the Moon (pad frame), nil
    /// when it is not known.
    static func keyLight(sun: DVec3, moon: DVec3?) -> KeyLight {
        let s = sun.y
        // direct sunlight through the air: zenith optical depths (Rayleigh + light haze, as ShaderCommon.h), relative to
        // the original mid-morning sun so the daytime look is unchanged
        let tauZ = SIMD3<Double>(0.09, 0.13, 0.24)
        let am = airMass(s)
        let rel = SIMD3<Double>(exp(-tauZ.x * (am - 1.6)), exp(-tauZ.y * (am - 1.6)), exp(-tauZ.z * (am - 1.6)))
        let up = smoothstepd(-0.015, 0.05, s)
        let sunC = SIMD3<Double>(1.0, 0.94, 0.86) * rel
        let sunLum = 0.2126 * sunC.x + 0.7152 * sunC.y + 0.0722 * sunC.z
        let sunI = 4.6 * up * min(sunLum, 1.15)
        let sunColor = sunC / max(sunLum, 1e-4)
        let night = 1 - smoothstepd(-0.18, -0.02, s)
        var key = KeyLight(direction: sun, intensity: sunI, color: sunColor, night: night)
        if let m = moon, m.y > -0.02 {
            // moonlight: phase = illuminated fraction (1 − cos elongation) / 2; brightened over the real
            // 1 : 400,000 so a moonlit night is dark and blue but readable once the eye (exposure) adapts
            let frac = (1 - simd_dot(sun, m)) * 0.5
            let moonI = 4.6 * 0.008 * frac * smoothstepd(-0.02, 0.08, m.y) * night
            if moonI > sunI {
                key = KeyLight(direction: m, intensity: moonI, color: SIMD3<Double>(0.74, 0.82, 1.0), night: night)
            }
        }
        if key.intensity < 1e-4 {
            key.intensity = 1e-4                   // no light at all: keep a valid direction for the shadow matrix
        }
        return key
    }
}
