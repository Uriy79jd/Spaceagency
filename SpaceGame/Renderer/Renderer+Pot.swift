// Renderer+Pot.swift — draws Pot the explorer (Parts/PotMesh.swift meshes, posed by Engine/Pot.swift): the opaque
// parts in the PBR pass (and the shadow pass), the helmet glass and the jetpack exhaust afterwards with blending.
// Depends on: PotMesh, GPUMesh, drawMesh (Renderer+SceneDraw), pbrBlendPipeline (Renderer+Pipelines).

import Metal
import simd

extension Renderer {
    private func ensurePotMeshes() {
        guard potMeshes.isEmpty else { return }
        for (data, mat, twoSided) in PotMesh.build() {
            let blended = mat.kind == .potGlass || mat.kind == .potJet
            potMeshes.append(GPUMesh(device: device, data: data, material: mat, castsShadow: !blended))
            potTwoSided.append(twoSided)
        }
    }

    private func potBlended(_ id: Int) -> Bool { id == PotMesh.glass || id == PotMesh.flame }

    /// Opaque parts (main PBR pass and shadow pass).
    func drawPot(_ enc: MTLRenderCommandEncoder, fs: FrameState, shadowPass: Bool) {
        ensurePotMeshes()
        for (id, model) in fs.potParts where id >= 0 && id < potMeshes.count && !potBlended(id) {
            guard let m = potMeshes[id] else { continue }
            let two = potTwoSided[id]
            if two && !shadowPass { enc.setCullMode(.none) }
            drawMesh(enc, m, model: model)
            if two && !shadowPass { enc.setCullMode(.back) }
        }
    }

    /// Helmet glass + jet exhaust: premultiplied blend, depth-tested, no depth write. Exhaust first (it is behind the
    /// helmet from the usual third-person views), glass last.
    func drawPotBlended(_ enc: MTLRenderCommandEncoder, fs: FrameState, fu: inout FrameUniforms, samples: Int) {
        ensurePotMeshes()
        guard let pso = pbrBlendPipeline(samples: samples) else { return }
        enc.setRenderPipelineState(pso)
        enc.setDepthStencilState(depthLine)
        enc.setFrontFacing(.counterClockwise)
        enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentTexture(shadowMap, index: 0)
        enc.setFragmentTexture(envSpec, index: 1)
        enc.setFragmentTexture(materialDetailTex, index: 2)
        bindPadTextures(enc)
        for pass in [PotMesh.flame, PotMesh.glass] {
            enc.setCullMode(pass == PotMesh.flame ? .none : .back)
            for (id, model) in fs.potParts where id == pass && id < potMeshes.count {
                guard let m = potMeshes[id] else { continue }
                drawMesh(enc, m, model: model)
            }
        }
        enc.setCullMode(.back)
        enc.setDepthStencilState(depthWrite)
    }
}
