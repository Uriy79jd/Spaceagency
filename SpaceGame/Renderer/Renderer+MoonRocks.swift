// Renderer+MoonRocks.swift — the Moon rocks Pot can move (Engine/MoonRocks.swift), each drawn on its own where it is
// now (mesh in the Moon's body-frame axes about the rock's centre; LooseRockDraw.model turns and places it). The mesh is the same lumpy, flattened icosphere the Moon's rock mesh (Renderer+Moon) builds for it, from the
// same seed and the same random draws, so a rock looks the same before and after he moves it; lunar regolith material
// (kind 24, uv.w = 1: boulder). Meshes are cached by seed. Main and shadow passes.
// Depends on: MoonRockField.shape, MoonGround (icosphere, material), MoonTerrain (face), drawMesh.

import Foundation
import Metal
import simd

final class LooseRockMeshes {
    static let shared = LooseRockMeshes()
    private var cache: [UInt32: GPUMesh] = [:]

    func mesh(_ d: LooseRockDraw, device: MTLDevice) -> GPUMesh? {
        if let m = cache[d.seed] { return m }
        if cache.count > 600 { cache.removeAll() }
        let s = MoonRockField.shape(seed: d.seed, centre: d.restCentre)
        let ico = MoonGround.icosphere()
        var md = MeshData()
        for v in ico.vertices {
            let p = DVec3(Double(v.x), Double(v.y), Double(v.z))
            let bump = 1 + 0.22 * sin(p.x * 3.1 + s.lumps.x) * sin(p.y * 2.7 + s.lumps.y) * sin(p.z * 3.3 + s.lumps.z)
            let lr = DVec3(p.x * s.scale.x, p.y * s.scale.y, p.z * s.scale.z) * bump * d.radius
            // regolith pattern coordinates where the vertex was on the Moon (face metres wrapped to 1 km), carried with it
            let off = s.basis * lr                         // body-frame offset from the centre, as the Moon mesh has it
            let (_, u, w) = MoonTerrain.face(simd_normalize(d.restCentre + off))
            let U = u * MoonTerrain.R, V = w * MoonTerrain.R
            let uv = SIMD2(Float(U - floor(U / 1024) * 1024), Float(V - floor(V / 1024) * 1024))
            md.vertices.append(Vertex(position: Vec4(off.float, 1), normal: Vec4(0, 1, 0, 0), uv: Vec4(uv.x, uv.y, 0, 1)))
        }
        // the rock's basis (ax, up, az) is left-handed, which mirrors the icosphere: wind each triangle the other way
        // round so it is counter-clockwise from outside, as the Moon's rock mesh does (the near rocks, the ones Pot can
        // move, were drawn inside out: solid from afar, see-through up close showing only their inside)
        var ti = 0
        while ti + 2 < ico.indices.count {
            md.indices += [ico.indices[ti], ico.indices[ti + 2], ico.indices[ti + 1]]
            ti += 3
        }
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
            md.vertices[i].normal = Vec4(l > 1e-12 ? acc[i] / l : Vec3(0, 1, 0), 0)
        }
        let m = GPUMesh(device: device, data: md, material: MoonGround.material)
        cache[d.seed] = m
        return m
    }
}

extension Renderer {
    /// The loose Moon rocks (FrameState.looseMoonRocks), main and shadow passes.
    func drawLooseMoonRocks(_ enc: MTLRenderCommandEncoder, fs: FrameState) {
        enc.setCullMode(.back)
        for d in fs.looseMoonRocks {
            guard let m = LooseRockMeshes.shared.mesh(d, device: device) else { continue }
            drawMesh(enc, m, model: d.model)
        }
    }
}
