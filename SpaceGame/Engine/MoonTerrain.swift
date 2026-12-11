// MoonTerrain.swift — the Moon's surface up close, one height function for the ground mesh (Renderer+Moon) and for
// Pot's feet (PotWalker): rolling highland relief plus six generations of impact craters (cells of 4 km down to 4 m;
// bowl-shaped, depth ≈ 0.07–0.2 × diameter with a raised rim and an ejecta apron, the freshest with bright ejecta —
// Pike's depth/diameter for simple craters), and boulders scattered over it (most a few dm, a few metres). Everything
// lives in the Moon's body frame (tidally locked: z toward the Earth, y the lunar north — the same frame Space.h's
// moonSphere maps the maria in), so the ground does not slide as the Moon turns in the Earth-fixed render frame.
// Places on the sphere are addressed by gnomonic cube-face coordinates (face, U, V in metres, |U|,|V| ≤ R); every
// random choice is an integer hash of a cell there, so the same spot always looks the same.
// Pure math: Foundation + simd. Depends on: CelestialBody (radius).

import Foundation
import simd

enum MoonTerrain {
    static let R: Double = CelestialBody.moon.radius
    static let axisN = DVec3(0, 0.4384, -0.8988)

    // MARK: body frame

    struct Frame {
        var x: DVec3, y: DVec3, z: DVec3
        func toWorld(_ v: DVec3) -> DVec3 { x * v.x + y * v.y + z * v.z }
        func toBody(_ v: DVec3) -> DVec3 { DVec3(simd_dot(v, x), simd_dot(v, y), simd_dot(v, z)) }
        var rotation: float4x4 {
            float4x4(columns: (Vec4(x.float, 0), Vec4(y.float, 0), Vec4(z.float, 0), Vec4(0, 0, 0, 1)))
        }
    }

    /// The Moon's body frame in the world (z toward the Earth's centre, x = axisN × z, y = z × x).
    static func frame(moon: DVec3, earth: DVec3) -> Frame {
        let toE = simd_normalize(earth - moon)
        let x = simd_normalize(simd_cross(axisN, toE))
        return Frame(x: x, y: simd_cross(toE, x), z: toE)
    }

    // MARK: cube-face addressing

    @inline(__always) static func face(_ q: DVec3) -> (f: Int32, u: Double, v: Double) {
        let ax = abs(q.x), ay = abs(q.y), az = abs(q.z)
        if ax >= ay && ax >= az { return (q.x > 0 ? 0 : 1, q.y / ax, q.z / ax) }
        if ay >= az { return (q.y > 0 ? 2 : 3, q.x / ay, q.z / ay) }
        return (q.z > 0 ? 4 : 5, q.x / az, q.y / az)
    }

    @inline(__always) static func direction(face f: Int32, u: Double, v: Double) -> DVec3 {
        switch f {
        case 0: return simd_normalize(DVec3(1, u, v))
        case 1: return simd_normalize(DVec3(-1, u, v))
        case 2: return simd_normalize(DVec3(u, 1, v))
        case 3: return simd_normalize(DVec3(u, -1, v))
        case 4: return simd_normalize(DVec3(u, v, 1))
        default: return simd_normalize(DVec3(u, v, -1))
        }
    }

    // MARK: hashing / noise

    @inline(__always) static func hash(_ a: Int32, _ b: Int32, _ c: Int32) -> UInt32 {
        var h = UInt32(bitPattern: a) &* 0x8da6_b343
        h ^= UInt32(bitPattern: b) &* 0xd816_3841
        h ^= UInt32(bitPattern: c) &* 0xcb1a_b31f
        h ^= h >> 16; h = h &* 0x7feb_352d; h ^= h >> 15; h = h &* 0x846c_a68b; h ^= h >> 16
        return h
    }
    @inline(__always) static func next(_ h: UInt32) -> UInt32 {
        var x = h &+ 0x9e37_79b9
        x ^= x >> 16; x = x &* 0x7feb_352d; x ^= x >> 15; x = x &* 0x846c_a68b; x ^= x >> 16
        return x
    }
    /// 0..1 from a hash: its top 24 bits, so the GPU mirror (Space.h moonUnit) gets the very same value in float.
    @inline(__always) static func unit(_ h: UInt32) -> Double { Double(h >> 8) * (1.0 / 16_777_216.0) }

    @inline(__always) static func vnoise(_ x: Double, _ y: Double, _ salt: Int32) -> Double {
        let xf = floor(x), yf = floor(y)
        let fx = x - xf, fy = y - yf
        let ux = fx * fx * (3 - 2 * fx), uy = fy * fy * (3 - 2 * fy)
        let ix = Int32(xf), iy = Int32(yf)
        let a = unit(hash(ix, iy, salt)), b = unit(hash(ix &+ 1, iy, salt))
        let c = unit(hash(ix, iy &+ 1, salt)), d = unit(hash(ix &+ 1, iy &+ 1, salt))
        return (a + (b - a) * ux) + ((c + (d - c) * ux) - (a + (b - a) * ux)) * uy
    }

    // MARK: height

    /// Crater generations, largest first: cell size (m), the chance a cell holds a crater, and the hash salt (the
    /// four-to-four-km generations keep their old salts, so the ground round the landing spots is the same as before).
    /// The two big generations are what the Moon shows from orbit: complex craters 20–60 km across with flat floors,
    /// terraced walls and central peaks, and simple bowls of a few km. Space.h moonRelief mirrors this table exactly.
    static let cells: [Double] = [65536, 16384, 4096, 1024, 256, 64, 16, 4]
    static let presence: [Double] = [0.55, 0.5, 0.42, 0.55, 0.6, 0.62, 0.58, 0.5]
    static let salts: [Int32] = [40, 41, 16, 17, 18, 19, 20, 21]

    struct Sample {
        var h: Double          // height above the mean sphere (m)
        var fresh: Double      // 0…1 bright fresh ejecta
    }

    /// One crater's height at x = distance / radius (rad in m, fr 0 old … 1 fresh). Simple bowls (Pike: d/D up to
    /// ~0.2, raised rim, ejecta apron); above 18 km across, complex craters: shallower (d ≈ 1.04 D^0.3 km), a flat floor
    /// with a central peak, terraced walls. Space.h moonCrater is the same function in float.
    @inline(__always) static func crater(_ x: Double, rad: Double, fr: Double) -> Double {
        let D = 2 * rad
        if D < 18_000 {
            let depth = D * (0.07 + 0.13 * fr)
            let rimH = D * (0.012 + 0.035 * fr)
            if x < 1 { return -depth + (depth + rimH) * x * x }
            let t = min(max((x - 1.8) / 0.4, 0), 1)
            return rimH * exp(-(x - 1) * 3.2) * (1 - t * t * (3 - 2 * t))
        }
        let depth = 1044 * pow(D / 1000, 0.301) * (0.55 + 0.45 * fr)
        let rimH = depth * 0.28
        if x < 1 {
            let xf = 0.42
            if x < xf {
                let peak = fr > 0.25 ? depth * 0.42 * exp(-(x / 0.13) * (x / 0.13)) : 0
                return -depth + peak
            }
            let s = (x - xf) / (1 - xf)
            let w = s + 0.04 * sin(s * 6 * Double.pi)                   // terraces slumped down the wall
            return -depth + (depth + rimH) * w * w * (3 - 2 * w)
        }
        let t = min(max((x - 1.8) / 0.4, 0), 1)
        return rimH * exp(-(x - 1) * 3.2) * (1 - t * t * (3 - 2 * t))
    }

    /// Ground at body-frame unit direction q. `minCell` drops the crater generations smaller than it (mesh LOD).
    static func sample(_ q: DVec3, minCell: Double = 0) -> Sample {
        let (f, u, v) = face(q)
        let U = u * R, V = v * R
        let fs = f &* 64
        // basin-scale undulation (hundreds of m over tens of km), then the rolling highland relief (≈ ±60 m over
        // kilometres, softer at smaller scales)
        var h = 420 * (vnoise(U / 70_000, V / 70_000, fs &+ 5) - 0.5) + 180 * (vnoise(U / 24_000, V / 24_000, fs &+ 6) - 0.5)
        h += 110 * (vnoise(U / 9000, V / 9000, fs &+ 1) - 0.5) + 34 * (vnoise(U / 2300, V / 2300, fs &+ 2) - 0.5)
            + 9 * (vnoise(U / 520, V / 520, fs &+ 3) - 0.5)
        if minCell < 8 { h += 1.6 * (vnoise(U / 37, V / 37, fs &+ 4) - 0.5) }
        var fresh = 0.0
        for k in 0..<cells.count {
            let cs = cells[k]
            if cs < minCell { break }
            let ci = Int32(floor(U / cs)), cj = Int32(floor(V / cs))
            let salt = fs &+ salts[k]
            let pk = presence[k]
            for dj: Int32 in -1...1 {
                for di: Int32 in -1...1 {
                    let ix = ci &+ di, iy = cj &+ dj
                    var hs = hash(ix, iy, salt)
                    if unit(hs) > pk { continue }
                    hs = next(hs); let r1 = unit(hs)
                    hs = next(hs); let r2 = unit(hs)
                    hs = next(hs); let r3 = unit(hs)
                    hs = next(hs); let fr = unit(hs)
                    let cx = (Double(ix) + 0.2 + 0.6 * r1) * cs, cy = (Double(iy) + 0.2 + 0.6 * r2) * cs
                    let rad = cs * (0.06 + 0.38 * pow(r3, 2.2))
                    let dx = U - cx, dy = V - cy
                    let d2 = dx * dx + dy * dy
                    let reach = rad * 2.2
                    if d2 > reach * reach { continue }
                    let x = d2.squareRoot() / rad
                    h += crater(x, rad: rad, fr: fr)
                    if fr > 0.72 { fresh += (fr - 0.72) * 3.6 * (x < 1 ? 0.7 : exp(-(x - 1) * 1.4)) }
                }
            }
        }
        return Sample(h: h, fresh: min(fresh, 1))
    }

    // MARK: albedo (the same map the Moon shows from orbit)

    // float mirrors of ShaderCommon.h hash31 / hash21 / vnoise3 / vnoise2 / fbm3 (Float math, as on the GPU)
    @inline(__always) private static func fr(_ x: Float) -> Float { x - x.rounded(.down) }
    private static func hash31(_ p: SIMD3<Float>) -> Float {
        var p3 = SIMD3<Float>(fr(p.x * 0.1031), fr(p.y * 0.1031), fr(p.z * 0.1031))
        let d = simd_dot(p3, SIMD3<Float>(p3.z, p3.y, p3.x) + 31.32)
        p3 += d
        return fr((p3.x + p3.y) * p3.z)
    }
    private static func hash21(_ p: SIMD2<Float>) -> Float {
        var p3 = SIMD3<Float>(fr(p.x * 0.1031), fr(p.y * 0.1031), fr(p.x * 0.1031))
        let d = simd_dot(p3, SIMD3<Float>(p3.y, p3.z, p3.x) + 33.33)
        p3 += d
        return fr((p3.x + p3.y) * p3.z)
    }
    @inline(__always) private static func mixf(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
    @inline(__always) private static func sstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t)
    }
    private static func vnoise3(_ p: SIMD3<Float>) -> Float {
        let i = SIMD3<Float>(p.x.rounded(.down), p.y.rounded(.down), p.z.rounded(.down))
        let f = p - i
        let u = f * f * (3 - 2 * f)
        func h(_ x: Float, _ y: Float, _ z: Float) -> Float { hash31(i + SIMD3<Float>(x, y, z)) }
        return mixf(mixf(mixf(h(0, 0, 0), h(1, 0, 0), u.x), mixf(h(0, 1, 0), h(1, 1, 0), u.x), u.y),
                    mixf(mixf(h(0, 0, 1), h(1, 0, 1), u.x), mixf(h(0, 1, 1), h(1, 1, 1), u.x), u.y), u.z)
    }
    private static func vnoise2(_ p: SIMD2<Float>) -> Float {
        let i = SIMD2<Float>(p.x.rounded(.down), p.y.rounded(.down))
        let f = p - i
        let u = f * f * (3 - 2 * f)
        return mixf(mixf(hash21(i), hash21(i + SIMD2(1, 0)), u.x), mixf(hash21(i + SIMD2(0, 1)), hash21(i + SIMD2(1, 1)), u.x), u.y)
    }
    private static func fbm3(_ p0: SIMD3<Float>, _ oct: Int) -> Float {
        var p = p0, a: Float = 0.5, s: Float = 0
        for _ in 0..<oct { s += a * vnoise3(p); p = p * 2.03 + SIMD3<Float>(1.7, 9.2, 3.1); a *= 0.5 }
        return s
    }
    private static func seleno(_ lat: Float, _ lon: Float) -> SIMD3<Float> {
        let la = lat * 0.0174533, lo = lon * 0.0174533
        return SIMD3<Float>(cos(la) * sin(lo), sin(la), cos(la) * cos(lo))
    }

    /// Near-side maria (lat, lon, radius km, blue tint) and named craters (lat, lon, radius km, ray reach / −1 dark
    /// floor): the tables of Space.h moonAlbedo.
    static let maria: [SIMD4<Float>] = [
        SIMD4(32.8, -15.6, 560, 0.2), SIMD4(28.0, 17.5, 345, 0), SIMD4(8.5, 31.4, 430, 1), SIMD4(17.0, 59.1, 275, 0.3),
        SIMD4(-7.8, 51.3, 330, 0.4), SIMD4(-3.0, 56.0, 220, 0.4), SIMD4(-15.2, 35.5, 165, 0.3), SIMD4(-21.3, -16.6, 350, 0.3),
        SIMD4(-24.4, -38.6, 190, 0.3), SIMD4(13.3, 3.6, 120, 0.1), SIMD4(-10.0, -23.0, 185, 0.4), SIMD4(7.5, -30.9, 250, 0.6),
        SIMD4(18.0, -57.0, 520, 0.8), SIMD4(32.0, -60.0, 420, 0.8), SIMD4(-2.0, -48.0, 420, 0.8), SIMD4(5.0, -68.0, 260, 0.7),
        SIMD4(56.0, -18.0, 190, 0.1), SIMD4(57.0, 8.0, 180, 0.1), SIMD4(55.0, 30.0, 150, 0.1)]
    static let named: [SIMD4<Float>] = [
        SIMD4(-43.3, -11.2, 43, 1), SIMD4(9.6, -20.1, 47, 0.6), SIMD4(8.1, -38.0, 16, 0.3), SIMD4(23.7, -47.4, 20, 0.25),
        SIMD4(51.6, -9.4, 51, -1), SIMD4(-5.2, -68.6, 86, -1)]

    /// A young crater's ray system at q (Space.h moonRays, the same function): long narrow broken streaks and a
    /// shorter feathery set over a bright blanket past the rim. 0…~1.
    static func rays(_ q: SIMD3<Float>, _ c: SIMD3<Float>, _ rr: Float, _ reach: Float, _ salt: Int32) -> Float {
        let a = acos(min(max(simd_dot(q, c), -1), 1))
        if a > reach || a < rr * 0.9 { return 0 }
        let t1 = simd_normalize(simd_cross(c, SIMD3<Float>(0, 1, 0)))
        let t2 = simd_cross(c, t1)
        let tq = q - c * simd_dot(q, c)
        let az = atan2(simd_dot(tq, t2), simd_dot(tq, t1))
        let km = a * 1737.4
        let sa = max(sin(a), 1e-4)
        var sum: Float = 0
        for o in 0..<2 {
            let K = o == 0 ? 30 : 76
            let x = (az + Float.pi) / (2 * Float.pi) * Float(K)
            let ci = Int(x.rounded(.down))
            let wKm: Float = (o == 0 ? 9 : 5) + 0.022 * km
            let wC = wKm / 1737.4 / sa * Float(K) / (2 * Float.pi)
            for dc in -1...1 {
                let cell = ((ci + dc) % K + K) % K
                var h = hash(Int32(cell), Int32(o), salt)
                let u1 = Float(unit(h)); h = next(h)
                let u2 = Float(unit(h)); h = next(h)
                let u3 = Float(unit(h))
                if u3 > (o == 0 ? 0.78 : 0.62) { continue }
                let L = reach * (o == 0 ? 0.3 + 0.7 * u2.squareRoot() : 0.12 + 0.38 * u2)
                if a > L { continue }
                let xc = Float(ci + dc) + 0.15 + 0.7 * u1
                let dx = (x - xc) / wC
                let across = exp(-dx * dx)
                if across < 0.01 { continue }
                let seg = sstep(0.28, 0.72, vnoise2(SIMD2(km / (o == 0 ? 45 : 25), Float(cell) * 1.71 + Float(salt))))
                let fade = (1 - sstep(0.5 * L, L, a)) * (0.45 + 0.55 * (1 - a / L))
                sum = max(sum, across * (0.35 + 0.65 * seg) * fade * (o == 0 ? 1 : 0.65))
            }
        }
        let streaks = vnoise2(SIMD2((az + Float.pi) * 26, km / 30 + Float(salt)))
        let blanket = (1 - sstep(rr * 1.15, rr * 3.0, a)) * (0.5 + 0.5 * streaks)
        return max(sum, blanket) * sstep(rr * 0.9, rr * 1.2, a)
    }

    /// Albedo (grey, ~0.07 mare … 0.15 highland … 0.2 young crater) at body-frame direction q: the very map the sky pass
    /// paints the Moon with from orbit (Space.h moonAlbedo), so the ground round Pot has the tone of the place he sees
    /// from above — dark mare basalt, bright highlands, Tycho's rays.
    static func albedo(_ qd: DVec3) -> Float {
        let q = SIMD3<Float>(Float(qd.x), Float(qd.y), Float(qd.z))
        var m: Float = 0
        for (i, mr) in maria.enumerated() {
            let a = acos(min(max(simd_dot(q, seleno(mr.x, mr.y)), -1), 1))
            let rr = mr.z / 1737.4
            if a > rr * 1.4 { continue }                                  // the wobble never reaches this far
            let wob = (fbm3(q * 7 + Float(i) * 3.1, 2) - 0.5) * 0.45 * rr
            m = max(m, 1 - sstep(rr * 0.82, rr * 1.06, a + wob))
        }
        let spa = 1 - sstep(0.6, 0.85, acos(min(max(simd_dot(q, seleno(-53, 169)), -1), 1)))
        let tex = fbm3(q * 25, 3)
        let high = 0.139 * (0.86 + 0.28 * tex) * (1 - 0.18 * spa)
        let mare = 0.068 * (0.85 + 0.30 * fbm3(q * 40 + 2.2, 2))
        var alb = mixf(high, mare, m)
        for (i, cr) in named.enumerated() {
            let c = seleno(cr.x, cr.y)
            let a = acos(min(max(simd_dot(q, c), -1), 1))
            let rr = cr.z / 1737.4
            if cr.w < 0 { alb = mixf(alb, 0.052, 1 - sstep(rr * 0.75, rr * 0.95, a)); continue }
            alb = mixf(alb, 0.19, 1 - sstep(rr * 0.9, rr * 1.6, a))
            if i == 0 { let z = (a - rr * 1.25) / (rr * 0.18); alb *= 1 - 0.22 * exp(-z * z) }        // Tycho's collar
            if cr.w > 0.2 { alb += 0.073 * rays(q, c, rr, cr.w * 0.9, Int32(7100 + i)) }
            if i == 3 { alb = mixf(alb, 0.29, 1 - sstep(rr * 0.6, rr * 1.3, a)) }                   // Aristarchus
        }
        return alb
    }

    // MARK: boulders

    struct Rock {
        var centre: DVec3      // body frame, from the Moon's centre
        var radius: Double
        var seed: UInt32
    }

    /// Boulders within `radius` m of body-frame direction q: small rocks in 3 m cells, boulders in 14 m cells.
    static func rocks(near q: DVec3, radius: Double, small: Bool = true, big: Bool = true) -> [Rock] {
        var out: [Rock] = []
        let (f, u, v) = face(q)
        let U = u * R, V = v * R
        let sets: [(cell: Double, p: Double, rMin: Double, rMax: Double, salt: Int32, on: Bool)] = [
            (3, 0.16, 0.06, 0.45, 901, small), (14, 0.14, 0.4, 1.8, 907, big)]
        for s in sets where s.on {
            let n = Int32(ceil(radius / s.cell)) + 1
            let ci = Int32(floor(U / s.cell)), cj = Int32(floor(V / s.cell))
            for dj in -n...n {
                for di in -n...n {
                    let ix = ci &+ di, iy = cj &+ dj
                    var hs = hash(ix, iy, f &* 64 &+ s.salt)
                    // more rocks on rough ground (patches), fewer on the smooth plains between
                    let patch = vnoise(Double(ix) * s.cell / 260, Double(iy) * s.cell / 260, f &* 64 &+ s.salt &+ 1)
                    if unit(hs) > s.p * (0.3 + 1.4 * patch) { continue }
                    hs = next(hs); let a = unit(hs)
                    hs = next(hs); let b = unit(hs)
                    hs = next(hs); let c = unit(hs)
                    let px = (Double(ix) + a) * s.cell, py = (Double(iy) + b) * s.cell
                    let dx = px - U, dy = py - V
                    if dx * dx + dy * dy > radius * radius { continue }
                    let r = s.rMin + (s.rMax - s.rMin) * pow(c, 3)
                    let dir = direction(face: f, u: px / R, v: py / R)
                    let g = sample(dir, minCell: 4)
                    out.append(Rock(centre: dir * (R + g.h + r * 0.3), radius: r, seed: next(hs)))
                }
            }
        }
        return out
    }

    /// Distance from the Moon's centre to what Pot stands on at body-frame position `local`: the ground, or the top
    /// of a boulder under him (rocks are solid: he steps up onto the small ones and climbs over the big ones).
    static func supportRadius(_ local: DVec3) -> Double {
        let q = simd_normalize(local)
        var top = R + sample(q).h
        for rk in rocks(near: q, radius: 4) {
            let c = rk.centre
            let along = simd_dot(c, q)
            let lateral = simd_length(c - q * along)
            if lateral < rk.radius * 0.95 {
                let k = lateral / rk.radius
                top = max(top, along + rk.radius * 0.72 * (1 - k * k).squareRoot())
            }
        }
        return top
    }
}
