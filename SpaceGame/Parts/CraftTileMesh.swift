// CraftTileMesh.swift — meshes for the one-side heat shield (Physics/HeatShield.swift): hexagonal tiles that follow
// each part's outer skin over its tiled arc (rows line up across joins from TileCover.rowPhase, columns from the arc's
// centre), and the body flap (a hinged stainless plate, tiled on one face).
// Part frame as every builder part; a part azimuth θ is the point (r cos θ, y, r sin θ) (lathe angle φ = π/2 − θ).
// Pieces named "flap…" turn with the flap's hinge (CraftArticulation). Foundation + simd only.

import Foundation
import simd

extension CraftMesh {
    /// Silica tiles: near-black, matte, a few slightly lighter (newer) ones mixed in.
    static let tileBlack = Material(baseColor: Vec3(0.032, 0.032, 0.035), metallic: 0.0, roughness: 0.74, kind: .paint)
    static let tileFresh = Material(baseColor: Vec3(0.058, 0.057, 0.060), metallic: 0.0, roughness: 0.66, kind: .paint)

    /// Tile meshes for a part that carries tiles (empty when it has none).
    static func tiles(_ p: CraftPart) -> [MeshPart] {
        guard let t = p.tiles, p.kind.tileable, p.kind != .flap else { return [] }
        let prof = tileProfile(p)
        guard prof.count >= 2 else { return [] }
        var a: Float = Float(CraftPart.tileSize)
        // very large parts: keep the tile count sane (bigger tiles, rows still line up with same-size neighbours)
        let estimate: Float = Float(p.tileArea) / (2.6 * a * a)
        if estimate > 7_000 { a *= sqrtf(estimate / 7_000) }
        var dark = MeshData(), fresh = MeshData()
        hexRows(on: prof, cover: t, size: a, keepOut: tileKeepOut(p)) { tile, seed in
            if seed < 0.12 { fresh.append(tile) } else { dark.append(tile) }
        }
        var out: [MeshPart] = []
        if !dark.vertices.isEmpty { out.append(MeshPart(name: "tiles", data: dark, material: tileBlack)) }
        if !fresh.vertices.isEmpty { out.append(MeshPart(name: "tilesFresh", data: fresh, material: tileFresh)) }
        return out
    }

    /// Meridian (r, y) of the skin under the tiles, bottom to top (part frame).
    static func tileProfile(_ p: CraftPart) -> [SIMD2<Float>] {
        let R = Float(p.radius)
        switch p.kind {
        case .tank:
            let top = Float(p.topY)
            return [SIMD2(R, 0), SIMD2(R, top)]
        case .interstage, .decoupler:
            return [SIMD2(R, 0), SIMD2(R, Float(p.height))]
        case .crewCabin:
            let r = Float(max(p.radius, 0.8)), H = Float(max(p.height, 2.2))
            let domeH = min(r * 0.35, H * 0.22)
            let hb = H - domeH
            var pr: [SIMD2<Float>] = [SIMD2(r, 0), SIMD2(r, hb)]
            for i in stride(from: 9, through: 4, by: -1) {              // up the dome while it is still steep enough
                let u = Float(i) / 10
                pr.append(SIMD2(r * sinf(u * .pi / 2), hb + domeH * cosf(u * .pi / 2)))
            }
            return pr
        case .noseCone:
            let L = Float(p.height)
            let og = ogive(radius: R, length: L, cylinder: 0, tip: min(0.25, R * 0.08))
            // ogive() runs tip → base; tiles from the base up to where the nose gets narrow
            return og.reversed().filter { $0.x >= 0.22 * R }
        default:
            return []
        }
    }

    /// Azimuth of a tank's cable raceway (part frame): +Z, or opposite the tiles when the tank has them.
    static func racewayAzimuth(_ p: CraftPart) -> Float {
        guard let t = p.tiles else { return .pi / 2 }
        return Float(t.azimuth) + .pi
    }

    /// Strips the tiles leave clear for hardware that stands off the skin: (azimuth, half width in metres, up to y).
    /// Tank: the cable raceway and pressurisation lines on +Z; big nose cones: the chines on ±X (CraftMesh.tank/nose).
    static func tileKeepOut(_ p: CraftPart) -> [SIMD3<Float>] {
        let r = Float(p.radius)
        switch p.kind {
        case .tank where r > 0.8 && Float(p.topY) > 3:
            let rw: Float = min(0.34, r * 0.1)
            let half: Float = max(rw / 2 + 0.07, r > 1.5 ? 0.124 * r + 0.06 : 0) + 0.06
            return [SIMD3(racewayAzimuth(p), half, Float(p.topY))]
        case .noseCone where r > 2:
            return [SIMD3(0, 0.14, Float(p.height) * 0.45), SIMD3(.pi, 0.14, Float(p.height) * 0.45)]
        default:
            return []
        }
    }

    /// Hex tiles (pointy along the meridian) over the arc `cover` of the surface of revolution `prof`, clear of the
    /// `keepOut` strips. Each tile is handed to `emit` with a stable pseudo-random value in 0..<1 (material mix).
    /// A row belongs to the part its centre falls on (half-open), so tiles run edge to edge across joins.
    static func hexRows(on prof: [SIMD2<Float>], cover: TileCover, size a: Float, keepOut: [SIMD3<Float>] = [],
                        emit: (MeshData, Float) -> Void) {
        // arc length along the meridian
        var cum: [Float] = [0]
        for i in 1..<prof.count { cum.append(cum[i - 1] + simd_length(prof[i] - prof[i - 1])) }
        let total = cum.last!
        let pitch: Float = 1.5 * a
        let width: Float = sqrtf(3) * a
        // rows at absolute heights k·pitch + pitch/2 (base height + arc length), so neighbours' rows meet at joins
        let s0: Float = prof[0].y + Float(cover.rowPhase)
        let kLo = Int(floorf(s0 / pitch)) - 1, kHi = Int(ceilf((s0 + total) / pitch)) + 1
        let centre = Float(cover.azimuth), half = Float(cover.arc) / 2
        guard kHi >= kLo else { return }
        for k in kLo...kHi {
            let s: Float = Float(k) * pitch + pitch / 2 - s0
            guard s >= 0, s < total else { continue }
            // point and tangent on the meridian at s
            var i = 0
            while i < prof.count - 2 && cum[i + 1] < s { i += 1 }
            let seg = prof[i + 1] - prof[i]
            let segL = max(cum[i + 1] - cum[i], 1e-5)
            let pt = prof[i] + seg * ((s - cum[i]) / segL)
            let tg = seg / segL                                  // (dr, dy) per metre of meridian
            let nm = SIMD2<Float>(tg.y, -tg.x)                   // outward normal in the (r, y) plane
            guard pt.x > 0.2 else { continue }
            let odd: Float = ((k % 2) + 2) % 2 == 1 ? 0.5 : 0
            let dth: Float = width / pt.x
            let room: Float = half - 0.5 * width / pt.x
            guard room >= 0 else { continue }
            let jLo = Int(ceilf(-room / dth - odd)), jHi = Int(floorf(room / dth - odd))
            guard jHi >= jLo else { continue }
            for j in jLo...jHi {
                let th: Float = centre + (Float(j) + odd) * dth
                var clear = true
                for ko in keepOut where pt.y < ko.z {
                    let d: Float = remainderf(th - ko.x, 2 * .pi)
                    if abs(d) * pt.x < ko.y + 0.5 * width { clear = false; break }
                }
                guard clear else { continue }
                emit(hexTile(pt, tg, nm, theta: th, size: a), tileHash(k, j))
            }
        }
    }

    /// One curved hex tile: centre on the meridian point `pt` at azimuth `theta`, following the skin.
    private static func hexTile(_ pt: SIMD2<Float>, _ tg: SIMD2<Float>, _ nm: SIMD2<Float>, theta: Float, size a: Float) -> MeshData {
        let gap: Float = 0.93                                     // ~4 cm between tiles
        let h1: Float = 0.042, h0: Float = 0.004                  // top above the skin, underside
        func at(_ du: Float, _ dv: Float, _ h: Float) -> Vec3 {
            let r: Float = pt.x + dv * tg.x
            let y: Float = pt.y + dv * tg.y
            let th: Float = theta + du / max(pt.x, 0.2)
            let c = cosf(th), sn = sinf(th)
            return Vec3((r + h * nm.x) * c, y + h * nm.y, (r + h * nm.x) * sn)
        }
        func normal(_ du: Float) -> Vec3 {
            let th: Float = theta + du / max(pt.x, 0.2)
            return simd_normalize(Vec3(nm.x * cosf(th), nm.y, nm.x * sinf(th)))
        }
        var m = MeshData()
        let nC = normal(0)
        // top face: centre + 6 corners (pointy along the meridian)
        m.vertices.append(Vertex(position: Vec4(at(0, 0, h1), 1), normal: Vec4(nC, 0), uv: Vec4(0.5, 0.5, 0, 0)))
        var corners: [(Float, Float)] = []
        for c in 0..<6 {
            let ang: Float = (30 + 60 * Float(c)) * .pi / 180
            corners.append((cosf(ang) * a * gap, sinf(ang) * a * gap))
        }
        for (du, dv) in corners {
            m.vertices.append(Vertex(position: Vec4(at(du * 0.96, dv * 0.96, h1), 1), normal: Vec4(normal(du), 0),
                                     uv: Vec4(0.5 + du / (2 * a), 0.5 + dv / (2 * a), 0, 0)))
        }
        for c in 0..<6 { addTri(&m, 0, UInt32(1 + c), UInt32(1 + (c + 1) % 6), facing: nC) }
        // sides: top ring → underside ring, normals leaning out of the tile
        let base = UInt32(m.vertices.count)
        for (du, dv) in corners {
            let n0 = normal(du)
            let out3: Vec3 = at(du, dv, h1) - at(0, 0, h1)
            let side = simd_normalize(simd_normalize(out3) * 0.8 + n0 * 0.6)
            m.vertices.append(Vertex(position: Vec4(at(du * 0.96, dv * 0.96, h1), 1), normal: Vec4(side, 0), uv: Vec4(0, 0, 0, 0)))
            m.vertices.append(Vertex(position: Vec4(at(du, dv, h0), 1), normal: Vec4(side, 0), uv: Vec4(0, 1, 0, 0)))
        }
        for c in 0..<6 {
            let i0 = base + UInt32(2 * c), i1 = base + UInt32(2 * ((c + 1) % 6))
            let mid = (corners[c].0 + corners[(c + 1) % 6].0) / 2, midv = (corners[c].1 + corners[(c + 1) % 6].1) / 2
            let face: Vec3 = simd_normalize(at(mid, midv, h1) - at(0, 0, h1))
            addTri(&m, i0, i0 + 1, i1, facing: face)
            addTri(&m, i1, i0 + 1, i1 + 1, facing: face)
        }
        return m
    }

    /// Append triangle (a, b, c), flipped if needed so its front (counter-clockwise, as MeshBuilder) faces `facing`.
    static func addTri(_ m: inout MeshData, _ a: UInt32, _ b: UInt32, _ c: UInt32, facing: Vec3) {
        let pa = m.vertices[Int(a)].position, pb = m.vertices[Int(b)].position, pc = m.vertices[Int(c)].position
        let e1 = Vec3(pb.x - pa.x, pb.y - pa.y, pb.z - pa.z), e2 = Vec3(pc.x - pa.x, pc.y - pa.y, pc.z - pa.z)
        if simd_dot(simd_cross(e1, e2), facing) >= 0 { m.indices += [a, b, c] } else { m.indices += [a, c, b] }
    }

    private static func tileHash(_ k: Int, _ j: Int) -> Float {
        var h = UInt32(truncatingIfNeeded: k &* 73_856_093) ^ UInt32(truncatingIfNeeded: j &* 19_349_663)
        h = (h ^ (h >> 13)) &* 1_274_126_177
        h ^= h >> 16
        return Float(h & 0xFFFF) / 65_536
    }

    // MARK: body flap

    /// Outline of a body flap in its plate plane (x out from the hull, y along it): a trapezoid, full length at the
    /// root, shorter at the tip with a swept leading edge (belly-flop ship style).
    static func flapOutline(_ p: CraftPart) -> [SIMD2<Float>] {
        let S = Float(max(p.diameter, 0.6)), L = Float(max(p.height, 1.0))
        let x0: Float = 0.28
        return [SIMD2(x0, 0), SIMD2(S, L * 0.12), SIMD2(S, L * 0.80), SIMD2(x0, L)]
    }

    /// Body flap: stainless plate (x 0.28…span, a little thicker at the root), hinge spine along y at x 0.14, an
    /// aero cover on the hull over the actuator, and tiles on the face toward the craft's tiled side.
    static func flap(_ p: CraftPart) -> [MeshPart] {
        let L = Float(max(p.height, 1.0))
        let ol = flapOutline(p)
        let tRoot: Float = 0.24, tTip: Float = 0.12
        var body = MeshData(), spine = MeshData(), cover = MeshData()
        let thick: (Float) -> Float = { x in tRoot + (tTip - tRoot) * min(max((x - ol[0].x) / max(ol[1].x - ol[0].x, 0.1), 0), 1) }
        body.append(slab(ol, thickness: thick))
        // hinge spine: tube along the hull with lugs into the plate
        spine.append(MeshBuilder.cylinder(radius: 0.13, height: L * 0.96, segments: 16), transform: float4x4(translation: Vec3(0.14, L / 2, 0)))
        var y: Float = 0.5
        while y < L - 0.4 {
            spine.append(MeshBuilder.box(size: Vec3(0.24, 0.16, 0.2)), transform: float4x4(translation: Vec3(0.22, y, 0)))
            y += 1.4
        }
        // fixed aero cover on the hull over the actuator (does not turn)
        cover.append(MeshBuilder.box(size: Vec3(0.1, L * 0.5, 0.7)), transform: float4x4(translation: Vec3(0.05, L * 0.5, 0)))
        var out: [MeshPart] = [
            MeshPart(name: "flapBody", data: body, material: CraftMesh.skin(p, default: stainless)),
            MeshPart(name: "flapSpine", data: spine, material: darkSteel),
            MeshPart(name: "mount", data: cover, material: CraftMesh.skin(p, default: stainless)),
        ]
        if let t = p.tiles {
            var dark = MeshData(), fresh = MeshData()
            flapTiles(ol, face: Float(t.flapFace), rowPhase: Float(t.rowPhase), thickness: thick) { tile, seed in
                if seed < 0.12 { fresh.append(tile) } else { dark.append(tile) }
            }
            if !dark.vertices.isEmpty { out.append(MeshPart(name: "flapTiles", data: dark, material: tileBlack)) }
            if !fresh.vertices.isEmpty { out.append(MeshPart(name: "flapTilesFresh", data: fresh, material: tileFresh)) }
        }
        return out
    }

    /// Flat prism over a convex outline in the x–y plane, thickness(x) along z (both faces + rim).
    private static func slab(_ ol: [SIMD2<Float>], thickness: (Float) -> Float) -> MeshData {
        var m = MeshData()
        for side in [Float(1), -1] {
            let base = UInt32(m.vertices.count)
            for q in ol {
                m.vertices.append(Vertex(position: Vec4(q.x, q.y, side * thickness(q.x) / 2, 1), normal: Vec4(0, 0, side, 0),
                                         uv: Vec4(q.x, q.y, 0, 0)))
            }
            for i in 1..<(ol.count - 1) { addTri(&m, base, base + UInt32(i), base + UInt32(i + 1), facing: Vec3(0, 0, side)) }
        }
        let cx = ol.reduce(SIMD2<Float>(0, 0), +) / Float(ol.count)
        for i in 0..<ol.count {
            let a = ol[i], b = ol[(i + 1) % ol.count]
            let e = b - a
            var n = SIMD2<Float>(e.y, -e.x)
            if simd_dot(n, (a + b) / 2 - cx) < 0 { n = -n }
            let nn = Vec3(simd_normalize(n).x, simd_normalize(n).y, 0)
            let base = UInt32(m.vertices.count)
            for q in [a, b] {
                for side in [Float(1), -1] {
                    m.vertices.append(Vertex(position: Vec4(q.x, q.y, side * thickness(q.x) / 2, 1), normal: Vec4(nn, 0), uv: Vec4(0, 0, 0, 0)))
                }
            }
            addTri(&m, base, base + 1, base + 2, facing: nn)
            addTri(&m, base + 2, base + 1, base + 3, facing: nn)
        }
        return m
    }

    /// Flat hex tiles on one face (z = face · thickness / 2) of a flap outline, rows on the craft's row phase.
    private static func flapTiles(_ ol: [SIMD2<Float>], face: Float, rowPhase: Float, thickness: (Float) -> Float,
                                  emit: (MeshData, Float) -> Void) {
        let a = Float(CraftPart.tileSize)
        let pitch: Float = 1.5 * a, width: Float = sqrtf(3) * a
        func inside(_ q: SIMD2<Float>, margin: Float) -> Bool {
            // convex outline, either winding: q must sit on the same side of every edge, `margin` in from it
            let cx = ol.reduce(SIMD2<Float>(0, 0), +) / Float(ol.count)
            for i in 0..<ol.count {
                let p0 = ol[i], p1 = ol[(i + 1) % ol.count]
                let e = simd_normalize(p1 - p0)
                var n = SIMD2<Float>(e.y, -e.x)
                if simd_dot(n, cx - p0) < 0 { n = -n }          // inward
                if simd_dot(q - p0, n) < margin { return false }
            }
            return true
        }
        let yMax: Float = ol.map { $0.y }.max() ?? 0
        let xMin: Float = ol.map { $0.x }.min() ?? 0, xMax: Float = ol.map { $0.x }.max() ?? 0
        let kLo = Int(floorf(rowPhase / pitch)) - 1, kHi = Int(ceilf((rowPhase + yMax) / pitch)) + 1
        for k in kLo...kHi {
            let y: Float = Float(k) * pitch + pitch / 2 - rowPhase
            let odd: Float = ((k % 2) + 2) % 2 == 1 ? 0.5 : 0
            var j = 0
            while true {
                let x: Float = xMin + width * (Float(j) + 0.5 + odd)
                if x > xMax { break }
                j += 1
                guard inside(SIMD2(x, y), margin: a * 0.95) else { continue }
                let z0: Float = face * (thickness(x) / 2 + 0.004), z1: Float = face * (thickness(x) / 2 + 0.042)
                var m = MeshData()
                let n = Vec3(0, 0, face)
                m.vertices.append(Vertex(position: Vec4(x, y, z1, 1), normal: Vec4(n, 0), uv: Vec4(0.5, 0.5, 0, 0)))
                var cs: [Vec3] = []
                for c in 0..<6 {
                    let ang: Float = (30 + 60 * Float(c)) * .pi / 180
                    cs.append(Vec3(x + cosf(ang) * a * 0.93, y + sinf(ang) * a * 0.93, 0))
                }
                for q in cs { m.vertices.append(Vertex(position: Vec4(q.x, q.y, z1, 1), normal: Vec4(n, 0), uv: Vec4(0, 0, 0, 0))) }
                for c in 0..<6 { addTri(&m, 0, UInt32(1 + c), UInt32(1 + (c + 1) % 6), facing: n) }
                let base = UInt32(m.vertices.count)
                for q in cs {
                    let o = simd_normalize(Vec3(q.x - x, q.y - y, 0) * 0.8 + n * 0.6)
                    m.vertices.append(Vertex(position: Vec4(q.x, q.y, z1, 1), normal: Vec4(o, 0), uv: Vec4(0, 0, 0, 0)))
                    m.vertices.append(Vertex(position: Vec4(q.x, q.y, z0, 1), normal: Vec4(o, 0), uv: Vec4(0, 1, 0, 0)))
                }
                for c in 0..<6 {
                    let i0 = base + UInt32(2 * c), i1 = base + UInt32(2 * ((c + 1) % 6))
                    let mid = (cs[c] + cs[(c + 1) % 6]) / 2
                    let f = simd_normalize(Vec3(mid.x - x, mid.y - y, 0))
                    addTri(&m, i0, i0 + 1, i1, facing: f)
                    addTri(&m, i1, i0 + 1, i1 + 1, facing: f)
                }
                emit(m, tileHash(k, j))
            }
        }
    }
}
