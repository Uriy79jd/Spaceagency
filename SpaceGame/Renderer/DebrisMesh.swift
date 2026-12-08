// DebrisMesh.swift — unit-size meshes for crash debris (DebrisKind in Physics/CrashModel.swift): a crumpled chunk,
// a torn curved tank-wall panel, an engine bell (outer skin + liner) and a light composite panel. Each spans
// [−0.5, 0.5] on every axis (the bell: exit at y = −0.5, throat at +0.5) and is scaled per piece by its box size.
// uv.z carries a ragged heat weight so a hot piece glows in patches (PBR.metal kinds 2 / 5 read DrawUniforms.emissive.w).
// Deterministic jitter (fixed seeds): the same meshes every run. Depends on: Mesh.swift, MeshBuilder. simd only.

import simd
import Foundation

enum DebrisMesh {
    /// (mesh, material, two-sided) for a DebrisKind raw value.
    static func build(_ kind: Int) -> (MeshData, Material, Bool) {
        switch kind {
        case 1:
            return (shell(), Material(baseColor: Vec3(0.46, 0.45, 0.43), metallic: 1.0, roughness: 0.45, kind: .brushed), true)
        case 2:
            return (bell(), Material(baseColor: Vec3(0.05, 0.05, 0.052), metallic: 0.2, roughness: 0.6, kind: .nozzle), true)
        case 3:
            return (crumpledBox(seed: 7, jitter: 0.05, flat: 0.08), Material(baseColor: Vec3(0.74, 0.73, 0.71), metallic: 0.0, roughness: 0.55, kind: .paint), false)
        default:
            return (crumpledBox(seed: 3, jitter: 0.16, flat: 1), Material(baseColor: Vec3(0.24, 0.235, 0.23), metallic: 1.0, roughness: 0.55, kind: .brushed), false)
        }
    }

    private static func hash(_ i: Int, _ seed: Int) -> Float {
        var x = UInt32(truncatingIfNeeded: i &* 374_761_393 &+ seed &* 668_265_263)
        x = (x ^ (x >> 13)) &* 1_274_126_177
        x = x ^ (x >> 16)
        return Float(x & 0xFFFF) / 65535
    }

    /// Flat-shaded triangle (duplicated vertices: crumpled metal reads as facets).
    private static func tri(_ m: inout MeshData, _ a: Vec3, _ b: Vec3, _ c: Vec3, heat: (Vec3) -> Float) {
        let n0: Vec3 = simd_cross(b - a, c - a)
        let l: Float = simd_length(n0)
        guard l > 1e-9 else { return }
        let n: Vec3 = n0 / l
        let base = UInt32(m.vertices.count)
        for p in [a, b, c] {
            m.vertices.append(Vertex(position: Vec4(p, 1), normal: Vec4(n, 0), uv: Vec4(p.x + p.z, p.y, heat(p), 0)))
        }
        m.indices += [base, base + 1, base + 2]
    }

    /// A box subdivided 4 × 4 per face with every grid vertex pushed in / out: a crumpled lump of structure.
    /// `flat` scales the z extent before jitter (panels).
    private static func crumpledBox(seed: Int, jitter: Float, flat: Float) -> MeshData {
        var m = MeshData()
        let n = 4
        func corner(_ p: Vec3) -> Vec3 {
            // stable per-position jitter (shared edges get the same offset: no cracks)
            let key = Int((p.x * 97).rounded()) &* 73 &+ Int((p.y * 97).rounded()) &* 151 &+ Int((p.z * 97).rounded()) &* 283
            let j = Vec3(hash(key, seed), hash(key, seed + 1), hash(key, seed + 2)) - 0.5
            var q: Vec3 = p + j * (2 * jitter)
            q.z *= flat
            return simd_clamp(q, Vec3(repeating: -0.5), Vec3(repeating: 0.5))
        }
        func heat(_ p: Vec3) -> Float {
            let key = Int((p.x * 31).rounded()) &* 17 &+ Int((p.y * 31).rounded()) &* 59 &+ Int((p.z * 31).rounded()) &* 101
            return 0.25 + 0.75 * hash(key, seed + 9)
        }
        // 6 faces: (normal axis, sign)
        for axis in 0..<3 {
            for sgn in [-1.0 as Float, 1.0] {
                let u = (axis + 1) % 3, v = (axis + 2) % 3
                for i in 0..<n {
                    for k in 0..<n {
                        func pt(_ a: Int, _ b: Int) -> Vec3 {
                            var p = Vec3(repeating: 0)
                            p[axis] = 0.5 * sgn
                            p[u] = Float(a) / Float(n) - 0.5
                            p[v] = Float(b) / Float(n) - 0.5
                            return corner(p)
                        }
                        let p00 = pt(i, k), p10 = pt(i + 1, k), p01 = pt(i, k + 1), p11 = pt(i + 1, k + 1)
                        if sgn > 0 {
                            tri(&m, p00, p10, p11, heat: heat); tri(&m, p00, p11, p01, heat: heat)
                        } else {
                            tri(&m, p00, p11, p10, heat: heat); tri(&m, p00, p01, p11, heat: heat)
                        }
                    }
                }
            }
        }
        return m
    }

    /// A torn piece of tank wall: a curved sheet (outer + inner skin) with a ragged outline.
    private static func shell() -> MeshData {
        var m = MeshData()
        let nu = 8, nv = 6
        let sag: Float = 0.32
        func ragged(_ i: Int, _ k: Int) -> Float {
            let edge = (i == 0 || i == nu || k == 0 || k == nv)
            return edge ? 0.12 * (hash(i * 31 + k, 5) - 0.5) : 0
        }
        func p(_ i: Int, _ k: Int, _ off: Float) -> Vec3 {
            let x: Float = Float(i) / Float(nu) - 0.5
            let y: Float = Float(k) / Float(nv) - 0.5
            let z: Float = sag * (0.25 - x * x) * 4 - sag * 0.5 + off
            let r = ragged(i, k)
            let dent: Float = 0.05 * (hash(i * 7 + k * 13, 11) - 0.5)
            return Vec3(x * (1 + r), y * (1 + r * 0.8), z + dent)
        }
        func heat(_ q: Vec3) -> Float {
            0.3 + 0.7 * hash(Int((q.x * 40).rounded()) &* 41 &+ Int((q.y * 40).rounded()), 21)
        }
        let th: Float = 0.12
        for i in 0..<nu {
            for k in 0..<nv {
                let a = p(i, k, th), b = p(i + 1, k, th), c = p(i + 1, k + 1, th), d = p(i, k + 1, th)
                tri(&m, a, b, c, heat: heat); tri(&m, a, c, d, heat: heat)
                let a2 = p(i, k, -th), b2 = p(i + 1, k, -th), c2 = p(i + 1, k + 1, -th), d2 = p(i, k + 1, -th)
                tri(&m, a2, c2, b2, heat: heat); tri(&m, a2, d2, c2, heat: heat)
            }
        }
        // torn rim
        for i in 0..<nu {
            for k in [0, nv] {
                let a = p(i, k, th), b = p(i + 1, k, th), a2 = p(i, k, -th), b2 = p(i + 1, k, -th)
                tri(&m, a, a2, b2, heat: heat); tri(&m, a, b2, b, heat: heat)
            }
        }
        for k in 0..<nv {
            for i in [0, nu] {
                let a = p(i, k, th), b = p(i, k + 1, th), a2 = p(i, k, -th), b2 = p(i, k + 1, -th)
                tri(&m, a, b, b2, heat: heat); tri(&m, a, b2, a2, heat: heat)
            }
        }
        return m
    }

    /// An engine bell torn off at the throat: lathe profile (radius, y), exit at y = −0.5, dented.
    private static func bell() -> MeshData {
        var prof: [SIMD2<Float>] = []
        let steps = 10
        for i in 0...steps {
            let t: Float = Float(i) / Float(steps)
            let y: Float = 0.5 - t                               // throat (top) → exit (bottom)
            let r: Float = 0.17 + 0.33 * powf(t, 0.75)
            prof.append(SIMD2<Float>(r, y))
        }
        var m = MeshBuilder.lathe(prof, segments: 28, creaseDegrees: 40, heat: { y in 0.3 + 0.7 * (0.5 - y) })
        // liner (inside, reversed profile so its normals face the axis)
        let inner: [SIMD2<Float>] = prof.reversed().map { SIMD2<Float>($0.x * 0.95, $0.y) }
        m.append(MeshBuilder.lathe(inner, segments: 28, creaseDegrees: 40, heat: { y in 0.5 + 0.5 * (0.5 - y) }))
        // dents: squash a few vertices toward the axis
        for i in m.vertices.indices {
            let p = m.vertices[i].position
            let ang = atan2f(p.x, p.z)
            let dent: Float = 1 - 0.12 * max(0, sinf(ang * 3 + 1.3)) * (0.5 - p.y)
            m.vertices[i].position = Vec4(p.x * dent, p.y, p.z * dent, p.w)
        }
        return m
    }
}
