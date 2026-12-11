// Renderer+Crash.swift — draws the crash effects into the half-resolution translucent layer (inside the plume /
// particle pass): ground effects first (CrashDecal boxes projected onto the scene depth: scorch, shock ring, foam),
// then the sprites (CrashSprite impostors, already sorted back to front by CrashFX), both instanced from per-frame
// ring buffers. Debris meshes are drawn with the opaque scene (Renderer+SceneDraw.drawDebris), the fire's light
// takes plumeLight1 (Renderer.draw).
// Depends on: FrameState.crashSprites / crashDecals, Shaders/CrashFX.metal, ShaderTypes (CrashSprite / CrashDecal).

import Metal
import simd

extension Renderer {
    static let maxCrashSprites = 3_200                  // room for the Moon's powder sprays (MoonDust cap 2,400) on top of crash debris
    static let maxCrashDecals = 64

    /// A crash fireball / ground fire brighter than the plume's ground-interaction light takes plumeLight1.
    func applyCrashLight(_ fu: inout FrameUniforms, _ fs: FrameState) {
        guard let cl = fs.crashLight, cl.w > fu.plumeLight1.w else { return }
        fu.plumeLight1 = cl
        fu.plumeLight1Color = Vec4(fs.crashLightColor, 1)
    }

    func drawCrashFX(_ enc: MTLRenderCommandEncoder, fs: FrameState, fu: inout FrameUniforms) {
        if crashDecalBuffers.isEmpty {
            crashDecalBuffers = makeFrameBuffers("crash effects", length: MemoryLayout<CrashDecal>.stride * Renderer.maxCrashDecals,
                                                 tried: &crashDecalBuffersTried)
        }
        if crashSpriteBuffers.isEmpty {
            crashSpriteBuffers = makeFrameBuffers("crash effects", length: MemoryLayout<CrashSprite>.stride * Renderer.maxCrashSprites,
                                                  tried: &crashSpriteBuffersTried)
        }
        let fuLen: Int = MemoryLayout<FrameUniforms>.stride
        // ground effects: oriented boxes, back faces only (one fragment per pixel, camera may be inside)
        let nD: Int = min(fs.crashDecals.count, Renderer.maxCrashDecals)
        if nD > 0, !crashDecalBuffers.isEmpty, let pso = crashDecalPipeline {
            let buf = crashDecalBuffers[frameIndex % crashDecalBuffers.count]
            fs.crashDecals.withUnsafeBytes { raw in
                if let base = raw.baseAddress { buf.contents().copyMemory(from: base, byteCount: nD * MemoryLayout<CrashDecal>.stride) }
            }
            enc.setRenderPipelineState(pso)
            enc.setCullMode(.front)
            enc.setVertexBytes(&fu, length: fuLen, index: 1)
            enc.setVertexBuffer(buf, offset: 0, index: 2)
            enc.setFragmentBytes(&fu, length: fuLen, index: 1)
            enc.setFragmentBuffer(buf, offset: 0, index: 2)
            enc.setFragmentTexture(depth, index: 0)
            enc.setFragmentTexture(noiseBaseTex, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36, instanceCount: nD)
        }
        // sprites: camera-facing quads, sorted back to front on the CPU
        let nS: Int = min(fs.crashSprites.count, Renderer.maxCrashSprites)
        if nS > 0, !crashSpriteBuffers.isEmpty, let pso = crashSpritePipeline {
            let buf = crashSpriteBuffers[frameIndex % crashSpriteBuffers.count]
            // keep the nearest ones when over budget (the array is far → near)
            let first: Int = fs.crashSprites.count - nS
            fs.crashSprites.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    let stride: Int = MemoryLayout<CrashSprite>.stride
                    buf.contents().copyMemory(from: base + first * stride, byteCount: nS * stride)
                }
            }
            enc.setRenderPipelineState(pso)
            enc.setCullMode(.none)
            enc.setVertexBytes(&fu, length: fuLen, index: 1)
            enc.setVertexBuffer(buf, offset: 0, index: 2)
            enc.setFragmentBytes(&fu, length: fuLen, index: 1)
            enc.setFragmentTexture(depth, index: 0)
            enc.setFragmentTexture(noiseBaseTex, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: nS)
        }
    }
}
