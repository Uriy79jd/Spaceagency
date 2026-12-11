// Renderer+Pot.swift — draws Pot the explorer (Parts/PotMesh.swift meshes, posed by Engine/Pot.swift): the skinned
// one-piece suit (skinned on the CPU once per frame into one of three vertex buffers, so the GPU never reads a buffer
// being rewritten) and the opaque rigid parts in the PBR pass (and the shadow pass), the helmet glass and the jetpack
// exhaust afterwards with blending.
// Depends on: PotMesh, PotModel (PotSkin), GPUMesh, drawMesh (Renderer+SceneDraw), pbrBlendPipeline (Renderer+Pipelines).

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
        // the suit: three copies of its vertex buffer, rewritten in turn by the CPU skinning
        if let model = PotMesh.suitModel {
            potSkin = PotSkin(model)
            let rest = PotMesh.build()[PotMesh.suit].0
            potSuitFrames = (0..<3).compactMap { _ in GPUMesh(device: device, data: rest, material: PotMesh.suitMat) }
        }
    }

    private func potBlended(_ id: Int) -> Bool { id == PotMesh.glass || id == PotMesh.flame }

    /// The suit's mesh for this frame, skinned to the current pose (once per frame, shared by the shadow pass).
    private func potSuitMesh(_ fs: FrameState) -> GPUMesh? {
        guard let skin = potSkin, potSuitFrames.count == 3, fs.potBones.count == PotSkeleton.boneCount else {
            return potMeshes.indices.contains(PotMesh.suit) ? potMeshes[PotMesh.suit] : nil
        }
        if potSkinnedFrame != frameIndex {
            potSkinnedFrame = frameIndex
            potSuitSlot = (potSuitSlot + 1) % 3
            let m = potSuitFrames[potSuitSlot]
            let ptr = m.vertexBuffer.contents().bindMemory(to: Vertex.self, capacity: skin.vertexCount)
            skin.skin(fs.potBones, into: ptr)
        }
        return potSuitFrames[potSuitSlot]
    }

    /// Opaque parts (main PBR pass and shadow pass).
    func drawPot(_ enc: MTLRenderCommandEncoder, fs: FrameState, shadowPass: Bool) {
        ensurePotMeshes()
        for (id, model) in fs.potParts where id >= 0 && id < potMeshes.count && !potBlended(id) {
            let mesh: GPUMesh? = id == PotMesh.suit ? potSuitMesh(fs) : potMeshes[id]
            guard let m = mesh else { continue }
            let two = potTwoSided[id]
            if two && !shadowPass { enc.setCullMode(.none) }
            // the head carries his free-fall grin (PBR.metal kind 21, extra.z)
            drawMesh(enc, m, model: model, extraZW: id == PotMesh.head ? SIMD2(fs.potThrill, 0) : .zero)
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
