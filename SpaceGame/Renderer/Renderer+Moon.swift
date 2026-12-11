// Renderer+Moon.swift — the Moon's ground under Pot (Engine/MoonTerrain.swift): seven nested grids round him (0.5 m
// spacing over 64 m out to 2 km spacing over 262 km, past the horizon even from a crater rim), each a 128 × 128 quad grid on the real sphere with a hole where
// the next finer grid lies, its edge vertices following the coarser grid (no cracks) and a skirt under the edge;
// plus the boulders round him as real rocks (jittered, flattened icospheres) that cast shadows. Built on a background
// queue as he moves (a grid is rebuilt when its snapped centre moves, re-anchored every few km) and drawn with the
// PBR pipeline, material kind 24 (lunar regolith: PBR.metal adds the cm–m craters, pebbles and grain per pixel).
// Everything sits in the Moon's body frame relative to an anchor point on the surface (floats stay precise).
// Depends on: MoonTerrain, GPUMesh, Mesh (Vertex, MeshData, Material), drawMesh (Renderer+SceneDraw).

import Foundation
import Metal
import simd

/// What the engine hands the renderer while Pot is near the Moon (FrameState.moonSurface).
struct MoonSurfaceFrame {
    var centre: DVec3                  // the Moon's centre (world)
    var frame: MoonTerrain.Frame       // body frame in the world
    var focus: DVec3                   // Pot, body frame from the centre
}

final class MoonGround {
    static let grid = 128
    static let spacing: [Double] = [0.5, 2, 8, 32, 128, 512, 2048]
    static var levels: Int { spacing.count }
    static let material = Material(baseColor: Vec3(0.14, 0.135, 0.13), metallic: 0, roughness: 0.95, kind: .moonGround)

    private let device: MTLDevice
    private let queue = DispatchQueue(label: "moon.ground", qos: .userInitiated)
    private let lock = NSLock()

    // anchor: a surface point; the tangent plane there carries the grid coordinates (gnomonic: plane point → ray from
    // the centre), meshes are relative to anchor·R
    private(set) var anchor = DVec3(0, 0, 1)
    private var east = DVec3(1, 0, 0), north = DVec3(0, 1, 0)
    private var anchorID = 0
    private var anchored = false

    private var centres: [SIMD2<Double>?] = Array(repeating: nil, count: MoonGround.levels)
    // each mesh keeps the anchor it was built against: after a re-anchor the old grids stay on screen until their
    // replacements arrive (the ground used to vanish for a moment every few km)
    private var meshes: [(mesh: GPUMesh, anchor: DVec3)?] = Array(repeating: nil, count: MoonGround.levels)
    private var holeFor: [SIMD2<Double>?] = Array(repeating: nil, count: MoonGround.levels)   // the inner grid's centre each hole was cut for
    private var rockMesh: (mesh: GPUMesh, anchor: DVec3)? = nil
    private var rockCentre: DVec3? = nil
    private var busy = false
    private var nextLevel = 0            // round robin over the out-of-date grids
    private var built: [Bool] = Array(repeating: false, count: MoonGround.levels)   // built for the current anchor
    private var done: [(level: Int, anchor: Int, dir: DVec3, centre: SIMD2<Double>, hole: SIMD2<Double>?, mesh: GPUMesh?)] = []
    private var rocksDone: (anchor: Int, dir: DVec3, centre: DVec3, mesh: GPUMesh?)? = nil

    init(device: MTLDevice) { self.device = device }

    private func setAnchor(_ q: DVec3) {
        anchor = simd_normalize(q)
        var e = simd_cross(DVec3(0, 1, 0), anchor)
        if simd_length(e) < 1e-6 { e = simd_cross(DVec3(1, 0, 0), anchor) }
        east = simd_normalize(e)
        north = simd_cross(anchor, east)
        anchorID += 1
        centres = Array(repeating: nil, count: MoonGround.levels)
        holeFor = Array(repeating: nil, count: MoonGround.levels)
        built = Array(repeating: false, count: MoonGround.levels)
        rockCentre = nil
    }

    /// Plane coordinates (m) of body-frame direction q.
    private func plane(_ q: DVec3) -> SIMD2<Double> {
        let t = MoonTerrain.R / max(simd_dot(q, anchor), 1e-6)
        let p = q * t
        return SIMD2(simd_dot(p, east), simd_dot(p, north))
    }

    /// Called every frame with Pot's body-frame position: swaps in finished meshes, queues the next rebuild.
    func update(focus: DVec3) {
        let q = simd_normalize(focus)
        // anchor once on arrival (it used to re-anchor every frame until the first grid arrived — and every arrival
        // was then thrown away as belonging to an old anchor: the ground never appeared)
        if !anchored { setAnchor(q); anchored = true }
        lock.lock()
        for d in done where d.anchor == anchorID {
            if let m = d.mesh { meshes[d.level] = (mesh: m, anchor: d.dir) } else { meshes[d.level] = nil }
            centres[d.level] = d.centre
            holeFor[d.level] = d.hole
            built[d.level] = true
        }
        done.removeAll()
        if let r = rocksDone, r.anchor == anchorID {
            if let m = r.mesh { rockMesh = (mesh: m, anchor: r.dir) } else { rockMesh = nil }
            rockCentre = r.centre
        }
        rocksDone = nil
        let isBusy = busy
        lock.unlock()
        if isBusy { return }

        let p = plane(q)
        if simd_length(p) > 3_000 || simd_dot(q, anchor) < 0.99 {      // far from the anchor: start over here
            setAnchor(q)
        }
        let p2 = plane(q)
        func want(_ k: Int) -> SIMD2<Double> {
            let snap = MoonGround.spacing[k] * 4
            return SIMD2((p2.x / snap).rounded() * snap, (p2.y / snap).rounded() * snap)
        }
        // first any grid not built yet for this anchor (finest first: a hole needs the finer grid's centre). Then the
        // grids that are out of date, taken in turn: always rebuilding the finest one first starved the coarser ones
        // while Pot moved (the 0.5 m grid is out of date every 2 m), so the ground stopped at a small grey square in
        // the middle of the smooth sphere
        for k in 0..<MoonGround.levels where !built[k] {
            let inner: SIMD2<Double>? = k > 0 ? centres[k - 1] : nil
            if k > 0 && inner == nil { break }
            build(level: k, centre: want(k), hole: inner)
            return
        }
        // boulders round him (rebuilt every 25 m; before the grid round so moving never starves them)
        if rockCentre == nil || simd_length(q * MoonTerrain.R - (rockCentre ?? .zero)) > 25 || MoonRockField.shared.consumeRebuild() {
            buildRocks(around: q)
            return
        }
        for step in 0..<MoonGround.levels {
            let k = (nextLevel + step) % MoonGround.levels
            let inner: SIMD2<Double>? = k > 0 ? centres[k - 1] : nil
            if centres[k] != want(k) || (k > 0 && holeFor[k] != inner) {
                nextLevel = (k + 1) % MoonGround.levels
                build(level: k, centre: want(k), hole: inner)
                return
            }
        }
    }

    private func build(level k: Int, centre c: SIMD2<Double>, hole: SIMD2<Double>?) {
        busy = true
        let a = anchor, e = east, n = north, id = anchorID
        queue.async { [weak self] in
            guard let self = self else { return }
            let mesh = MoonGround.makeGrid(level: k, centre: c, hole: hole, anchor: a, east: e, north: n, device: self.device)
            self.lock.lock()
            self.done.append((k, id, a, c, hole, mesh))
            self.busy = false
            self.lock.unlock()
        }
    }

    private func buildRocks(around q: DVec3) {
        busy = true
        let a = anchor, id = anchorID
        let centre = q * MoonTerrain.R
        queue.async { [weak self] in
            guard let self = self else { return }
            let mesh = MoonGround.makeRocks(around: q, anchor: a, device: self.device)
            self.lock.lock()
            self.rocksDone = (id, a, centre, mesh)
            self.busy = false
            self.lock.unlock()
        }
    }

    /// Draw list: (mesh, model) with the model taking the anchor-relative body-frame mesh to camera-relative world.
    func draws(_ s: MoonSurfaceFrame, camera: DVec3) -> [(GPUMesh, float4x4)] {
        func model(_ a: DVec3) -> float4x4 {
            let origin = s.centre + s.frame.toWorld(a * MoonTerrain.R) - camera
            return float4x4(translation: origin.float) * s.frame.rotation
        }
        var out: [(GPUMesh, float4x4)] = []
        for m in meshes { if let m = m { out.append((m.mesh, model(m.anchor))) } }
        if let r = rockMesh { out.append((r.mesh, model(r.anchor))) }
        return out
    }

    // MARK: building (background queue)

    /// Pattern coordinates for the regolith shader: face metres, wrapped to 1 km (stable as the grids move).
    private static func patternUV(_ q: DVec3) -> SIMD2<Float> {
        let (_, u, v) = MoonTerrain.face(q)
        let U = u * MoonTerrain.R, V = v * MoonTerrain.R
        return SIMD2(Float(U - floor(U / 1024) * 1024), Float(V - floor(V / 1024) * 1024))
    }

    static func makeGrid(level k: Int, centre c: SIMD2<Double>, hole: SIMD2<Double>?, anchor a: DVec3, east e: DVec3,
                         north n: DVec3, device: MTLDevice) -> GPUMesh? {
        let G = grid, s = spacing[k]
        let half = Double(G / 2) * s
        let minCell = 2 * s
        let R = MoonTerrain.R
        let base = a * R
        let coarseSpacing = k + 1 < spacing.count ? spacing[k + 1] : 0
        let outermost = k == spacing.count - 1
        // heights on a (G+3)² lattice (one extra ring for the normals)
        let W = G + 3
        var H = [Double](repeating: 0, count: W * W)
        var F = [Float](repeating: 0, count: W * W)
        func dirAt(_ x: Double, _ z: Double) -> DVec3 { simd_normalize(base + e * x + n * z) }
        func heightAt(_ x: Double, _ z: Double, _ mc: Double) -> MoonTerrain.Sample { MoonTerrain.sample(dirAt(x, z), minCell: mc) }
        for j in 0..<W {
            for i in 0..<W {
                let x = c.x + Double(i - 1 - G / 2) * s, z = c.y + Double(j - 1 - G / 2) * s
                var smp = heightAt(x, z, minCell)
                // the rim of this grid follows the next coarser one (its vertices lie every coarseSpacing along it)
                let onEdge = (i == 1 || i == G + 1 || j == 1 || j == G + 1) && coarseSpacing > 0
                if onEdge {
                    let alongX = j == 1 || j == G + 1
                    let t = alongX ? x : z
                    let t0 = floor(t / coarseSpacing) * coarseSpacing, t1 = t0 + coarseSpacing
                    let f = (t - t0) / coarseSpacing
                    if f > 1e-9 {
                        let h0 = alongX ? heightAt(t0, z, 2 * coarseSpacing) : heightAt(x, t0, 2 * coarseSpacing)
                        let h1 = alongX ? heightAt(t1, z, 2 * coarseSpacing) : heightAt(x, t1, 2 * coarseSpacing)
                        smp.h = h0.h + (h1.h - h0.h) * f
                    } else {
                        smp.h = (alongX ? heightAt(t0, z, 2 * coarseSpacing) : heightAt(x, t0, 2 * coarseSpacing)).h
                    }
                }
                if outermost {
                    // the far rim settles onto the smooth sphere the sky pass draws beyond it
                    let r = max(abs(x - c.x), abs(z - c.y)) / half
                    let t = min(max((r - 0.7) / 0.3, 0), 1)
                    smp.h *= 1 - t * t * (3 - 2 * t)
                }
                H[j * W + i] = smp.h
                F[j * W + i] = Float(smp.fresh)
            }
        }
        func pos(_ i: Int, _ j: Int) -> DVec3 {
            let x = c.x + Double(i - 1 - G / 2) * s, z = c.y + Double(j - 1 - G / 2) * s
            return dirAt(x, z) * (R + H[j * W + i]) - base
        }
        var md = MeshData()
        md.vertices.reserveCapacity((G + 1) * (G + 1) + 4 * (G + 1))
        for j in 1...(G + 1) {
            for i in 1...(G + 1) {
                let p = pos(i, j)
                let dx = pos(i + 1, j) - pos(i - 1, j), dz = pos(i, j + 1) - pos(i, j - 1)
                var nrm = simd_normalize(simd_cross(dz, dx))
                if simd_dot(nrm, p + base) < 0 { nrm = -nrm }
                let q = simd_normalize(p + base)
                let uv = patternUV(q)
                // normal.w: the albedo the Moon has here seen from orbit (maria, highlands, rays): PBR kind 24 tones
                // the regolith with it
                md.vertices.append(Vertex(position: Vec4(p.float, 1), normal: Vec4(nrm.float, MoonTerrain.albedo(q)),
                                          uv: Vec4(uv.x, uv.y, F[j * W + i], 0)))
            }
        }
        // quads, minus the hole where the finer grid lies
        let N = G + 1
        var hx0 = Double.infinity, hx1 = -Double.infinity, hz0 = Double.infinity, hz1 = -Double.infinity
        if let h = hole, k > 0 {
            let hh = Double(G / 2) * spacing[k - 1]
            hx0 = h.x - hh; hx1 = h.x + hh; hz0 = h.y - hh; hz1 = h.y + hh
        }
        for j in 0..<G {
            for i in 0..<G {
                let x0 = c.x + Double(i - G / 2) * s, z0 = c.y + Double(j - G / 2) * s
                if x0 >= hx0 - 1e-6 && x0 + s <= hx1 + 1e-6 && z0 >= hz0 - 1e-6 && z0 + s <= hz1 + 1e-6 { continue }
                let a0 = UInt32(j * N + i), b0 = a0 + 1, c0 = a0 + UInt32(N), d0 = c0 + 1
                md.indices += [a0, b0, c0, b0, d0, c0]            // counter-clockwise seen from above
            }
        }
        // skirt round the outer edge: hides any sliver against the coarser grid / the sphere beyond
        let drop = Float(0.3 + s * 0.6)
        var ring: [Int] = []
        for i in 0..<N { ring.append(i) }
        for j in 1..<N { ring.append(j * N + N - 1) }
        for i in stride(from: N - 2, through: 0, by: -1) { ring.append((N - 1) * N + i) }
        for j in stride(from: N - 2, through: 1, by: -1) { ring.append(j * N) }
        let startSkirt = UInt32(md.vertices.count)
        for vi in ring {
            var v = md.vertices[vi]
            let up = simd_normalize(Vec3(v.position.x, v.position.y, v.position.z) + base.float)
            v.position -= Vec4(up * drop, 0)
            md.vertices.append(v)
        }
        let rn = UInt32(ring.count)
        for r in 0..<rn {
            let a0 = UInt32(ring[Int(r)]), b0 = UInt32(ring[Int((r + 1) % rn)])
            let a1 = startSkirt + r, b1 = startSkirt + (r + 1) % rn
            md.indices += [a0, a1, b0, b0, a1, b1]                // facing outward
        }
        return GPUMesh(device: device, data: md, material: material)
    }

    /// The boulders within 140 m (small rocks within 45 m): flattened, jittered icospheres, sunk into the dust.
    static func makeRocks(around q: DVec3, anchor a: DVec3, device: MTLDevice) -> GPUMesh? {
        let base = a * MoonTerrain.R
        var rocks = MoonTerrain.rocks(near: q, radius: 45, small: true, big: false)
        rocks += MoonTerrain.rocks(near: q, radius: 140, small: false, big: true)
        rocks.removeAll { MoonRockField.shared.isLoose($0.seed) }      // the ones Pot can move: Renderer+MoonRocks
        if rocks.isEmpty { return nil }
        let ico = icosphere()
        var md = MeshData()
        md.vertices.reserveCapacity(rocks.count * ico.vertices.count)
        for rk in rocks {
            let up = simd_normalize(rk.centre)
            var e = simd_cross(DVec3(0, 1, 0), up)
            if simd_length(e) < 1e-6 { e = DVec3(1, 0, 0) }
            e = simd_normalize(e)
            let nn = simd_cross(up, e)
            var h = rk.seed
            func rnd() -> Double { h = MoonTerrain.next(h); return MoonTerrain.unit(h) }
            let yaw = rnd() * 2 * Double.pi
            let ce = cos(yaw), se = sin(yaw)
            let ax = e * ce + nn * se, az = nn * ce - e * se
            let sx = 0.8 + 0.5 * rnd(), sz = 0.8 + 0.5 * rnd(), sy = 0.55 + 0.3 * rnd()
            let lumps = (rnd() * 40, rnd() * 40, rnd() * 40)
            let baseIdx = UInt32(md.vertices.count)
            for v in ico.vertices {
                let d = DVec3(Double(v.x), Double(v.y), Double(v.z))
                // lumpy, faceted: a few low-frequency bumps + flattened faces
                let bump = 1 + 0.22 * sin(d.x * 3.1 + lumps.0) * sin(d.y * 2.7 + lumps.1) * sin(d.z * 3.3 + lumps.2)
                let lr = DVec3(d.x * sx, d.y * sy, d.z * sz) * bump * rk.radius
                let p = rk.centre + ax * lr.x + up * lr.y + az * lr.z - base
                let qd = simd_normalize(p + base)
                let uv = patternUV(qd)
                md.vertices.append(Vertex(position: Vec4(p.float, 1), normal: Vec4(0, 1, 0, 0), uv: Vec4(uv.x, uv.y, 0, 1)))
            }
            // the rock's frame (ax, up, az) is left-handed (ax × up = −az), which mirrors the icosphere: wind each
            // triangle the other way round so it is counter-clockwise from outside again (the back faces were drawn
            // and the fronts culled — the boulders looked hollow, see-through)
            var ti = 0
            while ti + 2 < ico.indices.count {
                md.indices += [baseIdx + ico.indices[ti], baseIdx + ico.indices[ti + 2], baseIdx + ico.indices[ti + 1]]
                ti += 3
            }
            // flat-ish normals from the faces (rocks are faceted)
        }
        // per-vertex normals from the triangles
        var acc = [Vec3](repeating: .zero, count: md.vertices.count)
        var t = 0
        while t + 2 < md.indices.count {
            let i0 = Int(md.indices[t]), i1 = Int(md.indices[t + 1]), i2 = Int(md.indices[t + 2])
            let p0 = Vec3(md.vertices[i0].position.x, md.vertices[i0].position.y, md.vertices[i0].position.z)
            let p1 = Vec3(md.vertices[i1].position.x, md.vertices[i1].position.y, md.vertices[i1].position.z)
            let p2 = Vec3(md.vertices[i2].position.x, md.vertices[i2].position.y, md.vertices[i2].position.z)
            let fn = simd_cross(p1 - p0, p2 - p0)
            acc[i0] += fn; acc[i1] += fn; acc[i2] += fn
            t += 3
        }
        for i in 0..<md.vertices.count {
            let l = simd_length(acc[i])
            let nrm = l > 1e-12 ? acc[i] / l : Vec3(0, 1, 0)
            md.vertices[i].normal = Vec4(nrm, 0)
        }
        return GPUMesh(device: device, data: md, material: material)
    }

    /// Unit icosphere, one subdivision (42 vertices, 80 triangles), counter-clockwise from outside.
    static func icosphere() -> (vertices: [Vec3], indices: [UInt32]) {
        let t: Float = (1 + Float(5).squareRoot()) / 2
        var v: [Vec3] = [Vec3(-1, t, 0), Vec3(1, t, 0), Vec3(-1, -t, 0), Vec3(1, -t, 0), Vec3(0, -1, t), Vec3(0, 1, t),
                         Vec3(0, -1, -t), Vec3(0, 1, -t), Vec3(t, 0, -1), Vec3(t, 0, 1), Vec3(-t, 0, -1), Vec3(-t, 0, 1)].map { simd_normalize($0) }
        var f: [(UInt32, UInt32, UInt32)] = [(0, 11, 5), (0, 5, 1), (0, 1, 7), (0, 7, 10), (0, 10, 11), (1, 5, 9), (5, 11, 4), (11, 10, 2),
                                             (10, 7, 6), (7, 1, 8), (3, 9, 4), (3, 4, 2), (3, 2, 6), (3, 6, 8), (3, 8, 9), (4, 9, 5),
                                             (2, 4, 11), (6, 2, 10), (8, 6, 7), (9, 8, 1)]
        var mid: [UInt64: UInt32] = [:]
        func m(_ a: UInt32, _ b: UInt32) -> UInt32 {
            let key = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
            if let i = mid[key] { return i }
            v.append(simd_normalize((v[Int(a)] + v[Int(b)]) * 0.5))
            let i = UInt32(v.count - 1)
            mid[key] = i
            return i
        }
        var nf: [(UInt32, UInt32, UInt32)] = []
        for (a, b, c) in f {
            let ab = m(a, b), bc = m(b, c), ca = m(c, a)
            nf += [(a, ab, ca), (b, bc, ab), (c, ca, bc), (ab, bc, ca)]
        }
        f = nf
        return (v, f.flatMap { [$0.0, $0.1, $0.2] })
    }
}

extension Renderer {
    /// The Moon's ground round Pot (main and shadow passes), while he is near it.
    func drawMoonGround(_ enc: MTLRenderCommandEncoder, fs: FrameState, shadowPass: Bool) {
        guard let s = fs.moonSurface else { return }
        if moonGround == nil { moonGround = MoonGround(device: device) }
        guard let mg = moonGround else { return }
        if !shadowPass { mg.update(focus: s.focus) }
        enc.setCullMode(.back)
        for (m, model) in mg.draws(s, camera: fs.cameraWorld) {
            drawMesh(enc, m, model: model)
        }
    }
}
