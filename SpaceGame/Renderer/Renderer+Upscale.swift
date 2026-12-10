// Renderer+Upscale.swift — MetalFX temporal upscaling + anti-aliasing (top-10 #1).
//
// The 3-D scene still renders at the quality tier's density (1.30 / 1.50 / 1.75 px per point = 43–58 % of a 3×
// screen) and is now reconstructed to the NATIVE drawable size by MetalFX instead of a bilinear stretch:
//   .temporal  MTLFXTemporalScaler: Halton (2, 3) sub-pixel jitter in the projection (32 phases), a motion-vector
//              target written by every opaque pass (static scene / terrain / sky from the camera, rocket and craft
//              parts from their previous model matrices, grass and trees with their wind sway at the previous
//              frame's time, the ocean swell from the previous wave table), the reversed-Z depth, a reactive mask
//              from the translucent layer (plume, steam, plasma, crash FX: trust the current frame there) and
//              auto exposure. MSAA and FXAA are off in this mode (the temporal resolve replaces both).
//   .spatial   MTLFXSpatialScaler (HDR colour mode) where the temporal one is unsupported: MSAA 2× kept, no jitter.
//   .none      the previous path (bilinear in the composite; simulator).
// Texture detail: material samples carry a negative LOD bias of log2(render / output) (FrameUniforms.taa.x), so far
// surfaces sample the mips the OUTPUT resolution needs, and the upscaler resolves the extra detail.
// History resets: camera cuts and jumps (> 60 m), rebuilt targets, a time-warp change, a mounted-camera switch,
// a large turn in one frame (> 25°), a field-of-view change.
// Motion and the 50 Hz flight sim: `renderAlpha` interpolation is not wired (see work/round-gfx-notes.md). Motion
// vectors are taken from the poses actually DRAWN this frame and last frame, so they always match the image (a
// frame where the 50 Hz state did not advance has zero object motion, the next one a double step): consistent for
// the upscaler, though the 50 / 60 Hz cadence itself is still visible on a fast vehicle until interpolation lands.
// Depends on: Renderer stored state (Renderer.swift), rebuildTargets (Renderer+Resources), FrameUniforms taa block,
// ShaderCommon.h `kMotion` / MotionOut, Post.metal reactiveMaskFragment.

import Metal
import MetalKit
import MetalFX
import simd
import QuartzCore

enum UpscaleMode {
    case none, spatial, temporal
}

/// Motion-vector keys of the moving draws (drawMesh `motionKey`): their model last frame is looked up by key.
enum MotionKey {
    static let stack = 1_000            // + StackModel component index
    static let craft = 100_000          // + index in FrameState.craftDraws
    static let debris = 200_000         // + index in FrameState.debrisDraws
    static let padMover = 300_000       // + pad mover
    static let tv1 = 400_000
    static let standFixed = 400_001
    static let standGimbal = 400_002
}

extension Renderer {
    static let motionFormat = MTLPixelFormat.rg16Float
    static let reactiveFormat = MTLPixelFormat.r8Unorm
    /// Jitter phases: ≥ 8 × (output / render)² for a 2× upscale (MetalFX guidance).
    static let jitterPhases = 32

    /// The best upscaler this device runs (decided once at init).
    func chooseUpscaler() -> UpscaleMode {
        if isSimulator { return .none }
        if MTLFXTemporalScalerDescriptor.supportsDevice(device) { return .temporal }
        if MTLFXSpatialScalerDescriptor.supportsDevice(device) { return .spatial }
        return .none
    }

    /// Whether this frame renders jittered with motion vectors (a temporal scaler exists for the current targets).
    var temporalActive: Bool { upscaleMode == .temporal && temporalScaler != nil && builtMotion }

    /// MSAA wanted for a tier under the current upscaler (the temporal resolve replaces it).
    func msaaForUpscaler(_ q: QualityLevel) -> Int { upscaleMode == .temporal ? 1 : q.msaa }

    // MARK: targets

    /// (Re)build the scaler and its targets for a render size and the native output size. Falls back temporal →
    /// spatial → none on any failure (logged once).
    func buildUpscaler(renderW w: Int, renderH h: Int, outW: Int, outH: Int) {
        temporalScaler = nil
        spatialScaler = nil
        motionTex = nil
        reactiveTex = nil
        upscaled = nil
        upscaleReset = true
        guard upscaleMode != .none, outW > w || outH > h else { builtMotion = false; return }
        if upscaleMode == .temporal {
            let d = MTLFXTemporalScalerDescriptor()
            d.inputWidth = w; d.inputHeight = h
            d.outputWidth = outW; d.outputHeight = outH
            d.colorTextureFormat = Renderer.hdrFormat
            d.depthTextureFormat = Renderer.depthFormat
            d.motionTextureFormat = Renderer.motionFormat
            d.outputTextureFormat = Renderer.hdrFormat
            d.isAutoExposureEnabled = true                      // HDR scene-linear input (plume / sun in the hundreds)
            d.isReactiveMaskTextureEnabled = true
            d.reactiveMaskTextureFormat = Renderer.reactiveFormat
            if let s = d.makeTemporalScaler(device: device) {
                let mt = makeTarget(Renderer.motionFormat, w, h, usage: s.motionTextureUsage.union([.renderTarget]))
                let rt = makeTarget(Renderer.reactiveFormat, w, h, usage: [.renderTarget, .shaderRead])
                let ot = makeTarget(Renderer.hdrFormat, outW, outH, usage: s.outputTextureUsage.union([.shaderRead]))
                if let mt = mt, let rt = rt, let ot = ot {
                    s.motionVectorScaleX = Float(w)               // motion is written in uv units (ShaderCommon.h motionUV)
                    s.motionVectorScaleY = Float(h)
                    s.isDepthReversed = true
                    s.inputContentWidth = w
                    s.inputContentHeight = h
                    temporalScaler = s
                    motionTex = mt; reactiveTex = rt; upscaled = ot
                    builtMotion = true
                    return
                }
            }
            disable("metalfx temporal", "temporal scaler / targets unavailable; using the spatial scaler")
            upscaleMode = .spatial
        }
        builtMotion = false
        let d = MTLFXSpatialScalerDescriptor()
        d.inputWidth = w; d.inputHeight = h
        d.outputWidth = outW; d.outputHeight = outH
        d.colorTextureFormat = Renderer.hdrFormat
        d.outputTextureFormat = Renderer.hdrFormat
        d.colorProcessingMode = .hdr
        if MTLFXSpatialScalerDescriptor.supportsDevice(device), let s = d.makeSpatialScaler(device: device),
           let ot = makeTarget(Renderer.hdrFormat, outW, outH, usage: s.outputTextureUsage.union([.shaderRead])) {
            s.inputContentWidth = w
            s.inputContentHeight = h
            spatialScaler = s
            upscaled = ot
            return
        }
        disable("metalfx spatial", "spatial scaler unavailable; bilinear upscale in the composite")
        upscaleMode = .none
    }

    private func makeTarget(_ fmt: MTLPixelFormat, _ w: Int, _ h: Int, usage: MTLTextureUsage) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: max(w, 1), height: max(h, 1), mipmapped: false)
        d.usage = usage
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    // MARK: jitter

    /// Radical inverse in base b (Halton), index ≥ 1.
    static func halton(_ index: Int, _ base: Int) -> Float {
        var f: Float = 1, r: Float = 0, i = index
        while i > 0 {
            f /= Float(base)
            r += f * Float(i % base)
            i /= base
        }
        return r
    }

    /// This frame's sub-pixel jitter in render pixels (x right, y down), −0.5…0.5; zero without the temporal scaler.
    func frameJitter() -> SIMD2<Float> {
        guard temporalActive else { return .zero }
        let i = frameIndex % Renderer.jitterPhases + 1
        return SIMD2<Float>(Renderer.halton(i, 2) - 0.5, Renderer.halton(i, 3) - 0.5)
    }

    /// Projection shifted by `jitter` render pixels. Reversed infinite perspective: clip.w = −z_view, so moving NDC by
    /// +d means subtracting d from column 2 (x), and y flips (pixels down = NDC up).
    static func jittered(_ p: float4x4, jitter: SIMD2<Float>, width: Int, height: Int) -> float4x4 {
        var m = p
        m.columns.2.x -= jitter.x * 2 / Float(max(width, 1))
        m.columns.2.y += jitter.y * 2 / Float(max(height, 1))
        return m
    }

    /// Texture LOD bias for the render / output ratio (negative when upscaling): log2(render width / output width).
    func textureLODBias() -> Float {
        guard upscaleMode != .none, let h = hdr, let up = upscaled, up.width > h.width else { return 0 }
        return log2(Float(h.width) / Float(up.width))
    }

    // MARK: motion bookkeeping

    /// Last frame's model of a keyed (moving) draw, in THIS frame's camera-relative space, and remember this frame's.
    /// Unkeyed draws are static (the camera motion is in FrameUniforms.prevViewProj): their previous model = model.
    func motionPrevModel(_ key: Int?, _ model: float4x4) -> float4x4 {
        guard let k = key, builtMotion else { return model }
        motionCurModels[k] = model
        guard let prev = motionPrevModels[k] else { return model }
        return motionCamShift * prev
    }

    /// End of a frame's motion bookkeeping: this frame's models become last frame's.
    func endMotionFrame() {
        motionPrevModels = motionCurModels
        motionCurModels.removeAll(keepingCapacity: true)
    }

    // MARK: per frame

    /// Whether the upscaler history must be dropped this frame (cuts, jumps, warp, mounted camera, big turn, FOV).
    func shouldResetHistory(fs: FrameState, camJump: Bool, view: float4x4, proj: float4x4) -> Bool {
        var reset = camJump || upscaleReset
        let warp = engine.tsrWarp
        if warp != lastUpscaleWarp { reset = true; lastUpscaleWarp = warp }
        let mounted = engine.camera.override != nil
        if mounted != lastUpscaleMounted { reset = true; lastUpscaleMounted = mounted }
        let fwd = Vec3(-view.columns.0.z, -view.columns.1.z, -view.columns.2.z)
        if simd_dot(fwd, lastUpscaleForward) < 0.906 { reset = true }            // > 25° in one frame
        lastUpscaleForward = fwd
        let fy = proj.columns.1.y
        if abs(fy - lastUpscaleFovY) > 0.02 * max(abs(fy), 1e-3) { reset = true }
        lastUpscaleFovY = fy
        upscaleReset = false
        return reset
    }

    /// Reactive mask (render size) from the translucent layer: where plume / steam / plasma / crash effects cover the
    /// scene the upscaler trusts the current frame (no smeared, ghosted jets).
    func encodeReactive(_ cb: MTLCommandBuffer, trans: MTLTexture) {
        guard let rt = reactiveTex, let pso = reactivePipeline else { return }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = rt
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        enc.setRenderPipelineState(pso)
        enc.setFragmentTexture(trans, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    /// Run the upscaler on the render-size HDR image. Returns the texture the composite reads (native size), or the
    /// render-size image itself when no upscaler runs.
    func encodeUpscale(_ cb: MTLCommandBuffer, color: MTLTexture, depth: MTLTexture, jitter: SIMD2<Float>, reset: Bool) -> MTLTexture {
        if temporalActive, let s = temporalScaler, let mt = motionTex, let out = upscaled {
            s.colorTexture = color
            s.depthTexture = depth
            s.motionTexture = mt
            s.reactiveMaskTexture = reactiveTex
            s.outputTexture = out
            // MetalFX wants the offset of this frame's sample from the pixel centre, in render pixels
            s.jitterOffsetX = jitter.x * Renderer.jitterSignX
            s.jitterOffsetY = jitter.y * Renderer.jitterSignY
            s.reset = reset
            s.encode(commandBuffer: cb)
            return out
        }
        if let s = spatialScaler, let out = upscaled {
            s.colorTexture = color
            s.outputTexture = out
            s.encode(commandBuffer: cb)
            return out
        }
        return color
    }

    /// Sign convention of MetalFX's jitter offset relative to `frameJitter` (sample offset, x right / y down). If a
    /// device build shows a soft, crawling image under the temporal scaler, flip these first.
    static let jitterSignX: Float = 1
    static let jitterSignY: Float = 1
}
