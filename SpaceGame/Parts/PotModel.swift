// PotModel.swift — loads Pot's sculpted meshes (Resources/Models/*.bin, made by tools/pot/gen_pot.py from smooth
// signed-distance shapes): the one-piece pressure suit, skinned to his skeleton, and his head. Format "POT1":
// u32 vertexCount, u32 indexCount, u32 skinned; per vertex 3 f32 position + 3 f32 normal (+ 4 u8 bone indices +
// 4 f32 weights when skinned); then u32 triangle indices (counter-clockwise seen from outside).
// The suit is skinned on the CPU (PotSkin.skin) into a vertex buffer every frame: ~20,000 vertices × ≤ 3 bones.
// Depends on: Mesh (Vertex, MeshData). Foundation + simd.

import Foundation
import simd

struct PotModelData {
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var bones: [SIMD4<UInt8>] = []
    var weights: [SIMD4<Float>] = []
    var indices: [UInt32] = []

    /// Reads a POT1 mesh from the app bundle; nil when it is missing or malformed.
    static func load(_ name: String) -> PotModelData? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "bin"),
              let data = try? Data(contentsOf: url), data.count >= 16 else { return nil }
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> PotModelData? in
            func u32(_ o: Int) -> UInt32 { raw.loadUnaligned(fromByteOffset: o, as: UInt32.self).littleEndian }
            func f32(_ o: Int) -> Float { Float(bitPattern: u32(o)) }
            guard raw[0] == 0x50, raw[1] == 0x4F, raw[2] == 0x54, raw[3] == 0x31 else { return nil }   // "POT1"
            let nv = Int(u32(4)), ni = Int(u32(8)), skinned = u32(12) != 0
            let stride = 24 + (skinned ? 20 : 0)
            guard nv > 0, ni > 0, 16 + nv * stride + ni * 4 <= raw.count else { return nil }
            var m = PotModelData()
            m.positions.reserveCapacity(nv)
            m.normals.reserveCapacity(nv)
            var o = 16
            for _ in 0..<nv {
                m.positions.append(SIMD3(f32(o), f32(o + 4), f32(o + 8)))
                m.normals.append(SIMD3(f32(o + 12), f32(o + 16), f32(o + 20)))
                if skinned {
                    m.bones.append(SIMD4(raw[o + 24], raw[o + 25], raw[o + 26], raw[o + 27]))
                    m.weights.append(SIMD4(f32(o + 28), f32(o + 32), f32(o + 36), f32(o + 40)))
                }
                o += stride
            }
            m.indices.reserveCapacity(ni)
            for i in 0..<ni { m.indices.append(u32(o + i * 4)) }
            return m
        }
    }

    /// Static mesh. uv.xyz = the rest position (the procedural materials paint in it), uv.w = `tag`.
    func meshData(tag: Float, scale: Float = 1) -> MeshData {
        var md = MeshData()
        md.vertices.reserveCapacity(positions.count)
        for i in 0..<positions.count {
            let p = positions[i] * scale, n = normals[i]
            md.vertices.append(Vertex(position: Vec4(p, 1), normal: Vec4(n, 0), uv: Vec4(p, tag)))
        }
        md.indices = indices
        return md
    }
}

/// Pot's suit skeleton in the pose the suit was sculpted in (arms 26° out, legs 7° out), mirrored by
/// tools/pot/gen_pot.py. Bone ids as there: 0 torso, 1/2 left thigh/shin, 4/5 right, 7/8 left upper arm/forearm,
/// 10/11 right. A skin matrix = the bone's current pose × the inverse of its bind matrix.
enum PotSkeleton {
    static let boneCount = 13
    static let legOut: Float = 0.12
    static let armOut: Float = 0.45

    static func bind() -> [float4x4] {
        var b = [float4x4](repeating: matrix_identity_float4x4, count: boneCount)
        for (side, ids) in [(Float(-1), (1, 2, 7, 8)), (Float(1), (4, 5, 10, 11))] {
            let thigh = float4x4(translation: Vec3(side * 0.115, 0.58, 0)) * float4x4(rotationAxis: Vec3(0, 0, 1), angle: side * legOut)
            b[ids.0] = thigh
            b[ids.1] = thigh * float4x4(translation: Vec3(0, -0.24, 0))
            let upper = float4x4(translation: Vec3(side * 0.265, 0.90, 0)) * float4x4(rotationAxis: Vec3(0, 0, 1), angle: side * armOut)
            b[ids.2] = upper
            b[ids.3] = upper * float4x4(translation: Vec3(0, -0.22, 0))
        }
        return b
    }
    static let inverseBind: [float4x4] = bind().map { $0.inverse }
}

/// CPU skinning of the suit into the GPU vertex layout (Vertex: position, normal, uv = rest position + tag 2).
final class PotSkin {
    let model: PotModelData
    private var restUV: [Vec4]

    init(_ model: PotModelData) {
        self.model = model
        restUV = model.positions.map { Vec4($0, 2) }
    }

    var vertexCount: Int { model.positions.count }

    /// Writes the skinned vertices to `out` (vertexCount Vertex slots). `skin` = per-bone skin matrices.
    func skin(_ skin: [float4x4], into out: UnsafeMutablePointer<Vertex>) {
        let n = model.positions.count
        let rot: [simd_float3x3] = skin.map { simd_float3x3(SIMD3($0.columns.0.x, $0.columns.0.y, $0.columns.0.z),
                                                              SIMD3($0.columns.1.x, $0.columns.1.y, $0.columns.1.z),
                                                              SIMD3($0.columns.2.x, $0.columns.2.y, $0.columns.2.z)) }
        let nb = skin.count
        model.positions.withUnsafeBufferPointer { P in
            model.normals.withUnsafeBufferPointer { N in
                model.bones.withUnsafeBufferPointer { B in
                    model.weights.withUnsafeBufferPointer { W in
                        for i in 0..<n {
                            let p4 = Vec4(P[i], 1)
                            let w = W[i], b = B[i]
                            var p = Vec4.zero
                            var nr = Vec3.zero
                            for k in 0..<3 {
                                let wk = w[k]
                                if wk <= 0 { continue }
                                let bi = min(Int(b[k]), nb - 1)
                                p += (skin[bi] * p4) * wk
                                nr += (rot[bi] * N[i]) * wk
                            }
                            let l = simd_length(nr)
                            out[i] = Vertex(position: Vec4(p.x, p.y, p.z, 1), normal: Vec4(l > 1e-6 ? nr / l : N[i], 0), uv: restUV[i])
                        }
                    }
                }
            }
        }
    }
}
