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
    @inline(__always) static func unit(_ h: UInt32) -> Double { Double(h) * (1.0 / 4_294_967_296.0) }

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

    /// Crater generations: cell size (m) and the chance a cell holds a crater.
    static let cells: [Double] = [4096, 1024, 256, 64, 16, 4]
    static let presence: [Double] = [0.42, 0.55, 0.6, 0.62, 0.58, 0.5]

    struct Sample {
        var h: Double          // height above the mean sphere (m)
        var fresh: Double      // 0…1 bright fresh ejecta
    }

    /// Ground at body-frame unit direction q. `minCell` drops the crater generations smaller than it (mesh LOD).
    static func sample(_ q: DVec3, minCell: Double = 0) -> Sample {
        let (f, u, v) = face(q)
        let U = u * R, V = v * R
        let fs = f &* 64
        // rolling highland relief (≈ ±60 m over kilometres, softer at smaller scales)
        var h = 110 * (vnoise(U / 9000, V / 9000, fs &+ 1) - 0.5) + 34 * (vnoise(U / 2300, V / 2300, fs &+ 2) - 0.5)
            + 9 * (vnoise(U / 520, V / 520, fs &+ 3) - 0.5)
        if minCell < 8 { h += 1.6 * (vnoise(U / 37, V / 37, fs &+ 4) - 0.5) }
        var fresh = 0.0
        for k in 0..<cells.count {
            let cs = cells[k]
            if cs < minCell { break }
            let ci = Int32(floor(U / cs)), cj = Int32(floor(V / cs))
            let salt = fs &+ 16 &+ Int32(k)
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
                    let D = 2 * rad
                    let depth = D * (0.07 + 0.13 * fr)            // old, infilled → fresh (d/D ≈ 0.2)
                    let rimH = D * (0.012 + 0.035 * fr)
                    if x < 1 {
                        h += -depth + (depth + rimH) * x * x
                    } else {
                        let t = min(max((x - 1.8) / 0.4, 0), 1)
                        h += rimH * exp(-(x - 1) * 3.2) * (1 - t * t * (3 - 2 * t))
                    }
                    if fr > 0.72 { fresh += (fr - 0.72) * 3.6 * (x < 1 ? 0.7 : exp(-(x - 1) * 1.4)) }
                }
            }
        }
        return Sample(h: h, fresh: min(fresh, 1))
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
