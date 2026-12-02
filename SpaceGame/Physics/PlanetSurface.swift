import Foundation
import simd

// Whole-world surface: procedural terrain height, land / ocean mask, pad flattening and Gerstner swell.
// Foundation + simd only (portable; physics, renderer and tools read it).
//
// Input n is a unit direction from the Earth centre in the Earth-fixed PAD frame (x = east, y = up, z = south at the
// pad; the pad is n = (0, 1, 0)), the same frame earthLand / earthSkyRadiance use in ShaderCommon.h.
//
// GPU mirror: the ps* functions in Shaders/ShaderCommon.h follow this file line by line (same constants, same order,
// explicit fma). The noise lattice (uint32 hash -> 24-bit value) is bit-identical; the float path uses only
// + - * fma floor min max abs and one precise divide, so it matches bit-for-bit as long as the Metal compiler does
// not reassociate (MTL_FAST_MATH = YES may in principle; any difference is ulp-level). Waves use sin/cos and are
// NOT bit-identical (visual + buoyancy only). work/preview/planet_surface.py is a numpy mirror (two roundings
// where this fuses).

enum PlanetSurface {
    static let radius = F9Frames.earthRadius              // 6,371,000 m, datum = mean sea level
    /// Continent value threshold: ~29 % of the sphere is land (calibrated in planet_surface.py, 400k samples).
    static let landThreshold: Float = 0.524
    /// Coastline at the pad: 10 km east (n.x), land to the west, Gulf to the east.
    static let coastX: Float = 0.00157
    /// Pad flattening: full inside 6 km, back to procedural by 14 km (chord² in units of R²).
    static let pad6Sq: Float = 8.869e-07
    static let pad14Sq: Float = 4.8288e-06
    static let padInv: Float = 253685.25                  // 1 / (pad14Sq - pad6Sq)
    static let padPlaneDrop: Float = 0.05                 // pad plane = y = -0.05 m in the pad frame
    /// Terrain below this is ocean (the pad plane itself sits at -0.05 m).
    static let oceanEps: Float = -0.1

    // MARK: - Public API

    /// Terrain height above the datum (m) for a unit direction n.
    static func height(_ n: SIMD3<Float>) -> Float { heightAndLand(n).h }

    static func height(_ n: DVec3) -> Double { Double(height(SIMD3<Float>(simd_normalize(n)))) }

    /// Signed continent value (> 0 land, < 0 sea), the logic of earthLand with the coast pinned at the pad.
    static func landValue(_ n: SIMD3<Float>) -> Float {
        let c = fbm(vfma(n, 2.6, SIMD3<Float>(11.3, 4.7, 2.9)), octaves: 5, seed: 0x1234567)
        let det = fbm(vfma(n, 11.0, SIMD3<Float>(3.1, 3.1, 3.1)), octaves: 3, seed: 0x2345678)
        var v = fma(0.18, det - 0.5, c)
        let d2 = padDist2(n)
        let q = max(fma(d2, -25.0, 1.0), 0)
        let near = q * q * q                                  // ~exp(-(d/0.1)^2) of earthLand, polynomial
        let wob = fbm(vfma(n, 60.0, SIMD3<Float>(7.7, 7.7, 7.7)), octaves: 4, seed: 0x3456789) - 0.5
        let wamt = smooth(9e-6, 2564.1025, d2)                // straight coast within ~20 km, ragged beyond ~130 km
        let x = fma(0.03 * wob, wamt, coastX - n.x)
        let bias = min(max(x * 14.0, -0.35), 0.35)
        v = fma(near, bias, v)
        let core = 1.0 - smooth(0.0016, 500.0, d2)            // inside ~250 km the coast is exactly the pad's line
        v = fma(core, (landThreshold + bias) - v, v)
        return v - landThreshold
    }

    /// Smooth 0..1 land mask (1 = land).
    static func landMask(_ n: SIMD3<Float>) -> Float { smooth(-0.01, 50.0, landValue(n)) }

    static func isOcean(_ n: SIMD3<Float>) -> Bool { height(n) < oceanEps }
    static func isOcean(_ n: DVec3) -> Bool { isOcean(SIMD3<Float>(simd_normalize(n))) }

    /// Distance from the Earth centre to the terrain (m); over the ocean this is the seafloor (sea level = radius).
    static func surfaceRadius(_ n: DVec3) -> Double { radius + height(n) }
    /// Terrain or sea level, whichever is higher (what a falling body hits first, ignoring waves).
    /// NOT the solid contact: water is a separate physical system (buoyancy/drag), the seafloor below it is real ground.
    static func solidOrWaterRadius(_ n: DVec3) -> Double { radius + max(height(n), 0) }

    // MARK: - Solid ground contact (land AND seafloor; the ocean is never a void)

    /// Radius of the solid ground along n: dry land, or the seafloor under water. Same query the terrain mesh is built
    /// from (Renderer/PlanetTerrain.swift), so what the sim touches is what is drawn.
    static func groundRadius(_ n: DVec3) -> Double { surfaceRadius(n) }

    /// Signed height of point p (Earth-centred, pad frame, m) above the solid ground (negative = below / penetrating).
    static func groundClearance(_ p: DVec3) -> Double {
        let r = simd_length(p)
        return r > 0 ? r - groundRadius(p / r) : -radius
    }

    /// Solid-ground normal at direction n (finite differences of height over `spacing` metres along the surface).
    static func groundNormal(_ n: DVec3, spacing: Double = 2.0) -> DVec3 {
        let up = simd_normalize(n)
        var t = simd_cross(up, abs(up.y) < 0.9 ? DVec3(0, 1, 0) : DVec3(1, 0, 0))
        t = simd_normalize(t)
        let b = simd_cross(up, t)
        let e = spacing / radius
        let r0 = groundRadius(up)
        let pt = simd_normalize(up + t * e) * groundRadius(simd_normalize(up + t * e))
        let pb = simd_normalize(up + b * e) * groundRadius(simd_normalize(up + b * e))
        let p0 = up * r0
        var nrm = simd_normalize(simd_cross(pt - p0, pb - p0))
        if simd_dot(nrm, up) < 0 { nrm = -nrm }
        return nrm
    }

    /// 0..1 weight of the pad plane (1 inside 6 km, 0 beyond 14 km).
    static func padWeight(_ n: SIMD3<Float>) -> Float { 1.0 - smooth(pad6Sq, padInv, padDist2(n)) }

    // MARK: - Height

    static func heightAndLand(_ n: SIMD3<Float>) -> (h: Float, s: Float) {
        let s = landValue(n)
        let e = fbm(vfma(n, 24.0, SIMD3<Float>(5.1, 1.3, 8.7)), octaves: 10, seed: 0x456789a)   // cells 265 km .. 520 m
        var h: Float
        if s >= 0 {
            let a = smooth(0.0, 20.0, s)                                       // coast -> inland ramp
            let hills = fma(260.0, e * e, 8.0)
            let mtn = smooth(0.60, 5.5555553, fbm(vfma(n, 7.0, SIMD3<Float>(2.2, 6.6, 4.4)), octaves: 4, seed: 0x56789ab))
            let r = 1.0 - abs(fma(2.0, fbm(vfma(n, 48.0, SIMD3<Float>(0.7, 3.3, 9.9)), octaves: 6, seed: 0x6789abc), -1.0))
            h = a * fma(1400.0 * mtn, r * r, hills)                            // 0 .. ~1.5 km, mountains rare
            // great ranges (ridged multifractal on continental belts, 2..~7.5 km), never within 150 km of the pad:
            // where the mask is 0 the height is left bit-for-bit unchanged (the pad / harness terrain stays identical)
            let m = rangeMask(n, s)
            if m > 0 { h = fma(m, rangeHeight(n), h) }
        } else {
            let b = smooth(0.0, 12.5, -s)                                      // coast -> open sea
            let shelf = 120.0 * smooth(0.0, 4.0, b)
            let deep = 3800.0 * smooth(0.25, 1.3333334, b)
            h = fma(150.0 * (e - 0.5), b * b, -(shelf + deep))                 // 0 .. ~-4 km
        }
        // pad flattening: height of the pad plane y = -0.05 along n, R/n.y - R - 0.05 written cancellation-free
        let d2 = padDist2(n)
        let w = 1.0 - smooth(pad6Sq, padInv, d2)
        if w > 0 {
            let hPad = (Float(radius) * d2) / (n.y * (1.0 + n.y)) - padPlaneDrop
            h = fma(w, hPad - h, h)
        }
        return (h, s)
    }

    // MARK: - Mountain ranges

    /// Ranges only beyond 150 km of the pad (full by 320 km), in chord² units of R².
    static let rangeNearSq: Float = 5.543e-04
    static let rangeInv: Float = 508.0                    // 1 / ((320 km / R)² − rangeNearSq)

    /// 0..1 weight of the great mountain ranges at n (s = landValue): long belts along the ridge lines of a
    /// continental-scale noise (~2,000 km cells, belts ~300-500 km wide), inland only, varying in strength along the belt.
    static func rangeMask(_ n: SIMD3<Float>, _ s: Float) -> Float {
        let far = smooth(rangeNearSq, rangeInv, padDist2(n))
        if far <= 0 { return 0 }
        let inland = smooth(0.005, 25.0, s)
        if inland <= 0 { return 0 }
        // belts follow the 0.5 contour of the continental noise (|bn − 0.5| < 0.012 full, gone by 0.042)
        let bn = fbm(vfma(n, 3.2, SIMD3<Float>(4.1, 7.3, 1.9)), octaves: 3, seed: 0x789abcd)
        let belt = 1.0 - smooth(0.012, 33.333332, abs(bn - 0.5))
        if belt <= 0 { return 0 }
        let iv = smooth(0.25, 4.0, fbm(vfma(n, 9.0, SIMD3<Float>(8.8, 2.4, 5.6)), octaves: 2, seed: 0x89abcde))
        return far * inland * belt * fma(0.65, iv, 0.35)
    }

    /// Range relief at full mask (m): domain-warped ridged multifractal (Musgrave), cells ~45 km .. ~0.7 km, so the
    /// ridges read as eroded crests with valleys between; ~1.5 km plateau + peaks up to ~7.5 km.
    static func rangeHeight(_ n: SIMD3<Float>) -> Float {
        let wx = fbm(vfma(n, 40.0, SIMD3<Float>(1.1, 5.5, 3.3)), octaves: 2, seed: 0x9abcdef) - 0.5
        let wz = fbm(vfma(n, 40.0, SIMD3<Float>(6.2, 0.4, 7.9)), octaves: 2, seed: 0xabcdef1) - 0.5
        var p = vfma(n, 140.0, SIMD3<Float>(wx * 2.6, 0.0, wz * 2.6))
        var sum: Float = 0, amp: Float = 1, weight: Float = 1
        for i in 0..<6 {
            let v = noise(p, 0xbcdef12 &+ UInt32(i) &* 0x9e3779b9)
            var sig = 1.0 - abs(fma(2.0, v, -1.0))
            sig = sig * sig * weight
            weight = min(max(sig * 2.0, 0), 1)
            sum = fma(sig, amp, sum)
            p = vfma(p, 2.03, SIMD3<Float>(3.7, 1.9, 6.1))
            amp *= 0.5
        }
        let r = sum * 0.5                                    // ~0 .. 1
        return fma(r, fma(6400.0, r, 2200.0), 700.0)         // 0.7 km foothills .. ~8 km peaks
    }

    // MARK: - Gerstner swell

    /// Wave k (rad/m) = 2π (a, b) / 1024 with integer (a, b): the field tiles exactly every 1024 m, so callers may
    /// wrap p into [0, 1024) to keep float phase precise far from the pad. Travel westward (toward the coast).
    struct Wave { let k: SIMD2<Float>; let amp: Float; let q: Float; let omega: Float }

    static let waves: [Wave] = {
        let spec: [(Float, Float, Float)] = [(-9, 2, 0.55), (-12, -5, 0.40), (-17, 6, 0.30),
                                             (-25, -9, 0.20), (-34, 14, 0.12), (-47, -20, 0.08)]
        let steep: Float = 0.8                                                  // Σ q k A < 1: no loops
        return spec.map { e -> Wave in
            let (a, b, amp) = e
            let k = SIMD2<Float>(a, b) * (2 * Float.pi / 1024)
            let kl = simd_length(k)
            return Wave(k: k, amp: amp, q: steep / (kl * amp * Float(spec.count)), omega: (9.81 * kl).squareRoot())
        }
    }()

    /// Gerstner displacement of the water particle at rest at horizontal pad-frame point p = (x, z), time t (s).
    static func waveDisplacement(_ p: SIMD2<Float>, _ t: Float) -> SIMD3<Float> {
        var d = SIMD3<Float>(0, 0, 0)
        for w in waves {
            let kl = simd_length(w.k)
            let dir = w.k / kl
            let th = simd_dot(w.k, p) - w.omega * t
            let c = cos(th), s = sin(th)
            d.x += w.q * w.amp * dir.x * c
            d.z += w.q * w.amp * dir.y * c
            d.y += w.amp * s
        }
        return d
    }

    /// Wave clock shared by the sim (F9Water) and the renderer (PlanetOcean.waveTime forwards here).
    static func waveTime(_ t: Double) -> Float { Float(t.truncatingRemainder(dividingBy: 86_400)) }

    /// Wave phase coordinate of a world (renderer) point: pad-frame x, z wrapped into [0, 1024) (the swell tile).
    static func wavePhase(_ p: DVec3) -> SIMD2<Float> {
        func w(_ x: Double) -> Float { let m = x.truncatingRemainder(dividingBy: 1024); return Float(m < 0 ? m + 1024 : m) }
        return SIMD2<Float>(w(p.x), w(p.z))
    }

    /// Water surface height above sea level (m) at p (rest-position approximation, < 0.3 m error at this steepness).
    static func waveHeight(_ p: SIMD2<Float>, _ t: Float) -> Float { waveDisplacement(p, t).y }

    /// Unit surface normal of the swell at p (GPU Gems 1 ch. 1).
    static func waveNormal(_ p: SIMD2<Float>, _ t: Float) -> SIMD3<Float> {
        var nrm = SIMD3<Float>(0, 1, 0)
        for w in waves {
            let kl = simd_length(w.k)
            let dir = w.k / kl
            let th = simd_dot(w.k, p) - w.omega * t
            let wa = kl * w.amp
            let c = cos(th), s = sin(th)
            nrm.x -= dir.x * wa * c
            nrm.z -= dir.y * wa * c
            nrm.y -= w.q * wa * s
        }
        return simd_normalize(nrm)
    }

    // MARK: - Noise (mirrored by psHash / psNoise / psFbm in ShaderCommon.h)

    @inline(__always) static func fma(_ a: Float, _ b: Float, _ c: Float) -> Float { c.addingProduct(a, b) }

    @inline(__always) static func vfma(_ a: SIMD3<Float>, _ b: Float, _ c: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(fma(a.x, b, c.x), fma(a.y, b, c.y), fma(a.z, b, c.z))
    }

    /// Hermite step from lo over 1/inv: t = clamp((x - lo) * inv), t²(3 - 2t).
    @inline(__always) static func smooth(_ lo: Float, _ inv: Float, _ x: Float) -> Float {
        let t = min(max((x - lo) * inv, 0), 1)
        return t * t * fma(-2.0, t, 3.0)
    }

    /// Squared chord from the pad direction (units of R²); far side of the planet = 4.
    @inline(__always) static func padDist2(_ n: SIMD3<Float>) -> Float {
        n.y > 0 ? fma(n.x, n.x, n.z * n.z) : 4.0
    }

    /// lowbias32 (Wellons) over the lattice cell; returns [0, 1) with 24 bits.
    @inline(__always) static func hash(_ ix: Int32, _ iy: Int32, _ iz: Int32, _ seed: UInt32) -> Float {
        var h = UInt32(bitPattern: ix) &* 0x8da6b343 &+ UInt32(bitPattern: iy) &* 0xd8163841
            &+ UInt32(bitPattern: iz) &* 0xcb1ab31f &+ seed
        h ^= h >> 16
        h = h &* 0x7feb352d
        h ^= h >> 15
        h = h &* 0x846ca68b
        h ^= h >> 16
        return Float(h >> 8) * 5.9604645e-08
    }

    @inline(__always) static func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float { fma(t, b - a, a) }

    static func noise(_ p: SIMD3<Float>, _ seed: UInt32) -> Float {
        let fl = SIMD3<Float>(p.x.rounded(.down), p.y.rounded(.down), p.z.rounded(.down))
        let f = p - fl
        let ix = Int32(fl.x), iy = Int32(fl.y), iz = Int32(fl.z)
        let ux = f.x * f.x * fma(-2.0, f.x, 3.0)
        let uy = f.y * f.y * fma(-2.0, f.y, 3.0)
        let uz = f.z * f.z * fma(-2.0, f.z, 3.0)
        let x00 = lerp(hash(ix, iy, iz, seed), hash(ix &+ 1, iy, iz, seed), ux)
        let x10 = lerp(hash(ix, iy &+ 1, iz, seed), hash(ix &+ 1, iy &+ 1, iz, seed), ux)
        let x01 = lerp(hash(ix, iy, iz &+ 1, seed), hash(ix &+ 1, iy, iz &+ 1, seed), ux)
        let x11 = lerp(hash(ix, iy &+ 1, iz &+ 1, seed), hash(ix &+ 1, iy &+ 1, iz &+ 1, seed), ux)
        return lerp(lerp(x00, x10, uy), lerp(x01, x11, uy), uz)
    }

    static func fbm(_ p0: SIMD3<Float>, octaves: Int, seed: UInt32) -> Float {
        var p = p0, a: Float = 0.5, s: Float = 0
        for i in 0..<octaves {
            s = fma(a, noise(p, seed &+ UInt32(i) &* 0x9e3779b9), s)
            p = vfma(p, 2.0, SIMD3<Float>(1.7, 9.2, 3.1))
            a *= 0.5
        }
        return s
    }
}
