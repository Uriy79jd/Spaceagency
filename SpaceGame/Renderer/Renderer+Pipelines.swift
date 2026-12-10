// Renderer+Pipelines.swift — failure bookkeeping (logOnce / disable / makeFrameBuffers), shader function lookup,
// render + compute pipeline factories (per-MSAA-sample caches for PBR, sky, grass, trees, terrain, ocean, orbit
// line, rings, heat) and buildPipelines(), which creates every pipeline and depth state once at init.
// Depends on: Renderer stored state (Renderer.swift), Shaders.metal function names, Metal-shared structs.
// Moved verbatim from Renderer.swift (organize pass); no behaviour change.

import Metal
import MetalKit
import simd
import QuartzCore

extension Renderer {

    // MARK: failure bookkeeping (setup / lazy creation only, never per frame once a result is cached)

    /// Log a resource failure once per key.
    func logOnce(_ key: String, _ message: String) {
        guard !loggedFailures.contains(key) else { return }
        loggedFailures.insert(key)
        print("[Renderer] \(message)")
    }

    /// Switch an optional feature off (its draw is skipped because its resource is nil) and log it once.
    func disable(_ feature: String, _ why: String) {
        disabledFeatures.insert(feature)
        logOnce("feature." + feature, "feature '\(feature)' disabled: \(why)")
    }

    /// Exactly `count` shared buffers of `length`, or [] (and the feature disabled) — attempted once per feature.
    func makeFrameBuffers(_ feature: String, length: Int, count: Int = 3, tried: inout Bool) -> [MTLBuffer] {
        guard !tried else { return [] }
        tried = true
        var out: [MTLBuffer] = []
        for _ in 0..<count {
            guard let b = device.makeBuffer(length: length, options: .storageModeShared) else {
                disable(feature, "buffer allocation (\(length) B) failed")
                return []
            }
            out.append(b)
        }
        return out
    }

    // MARK: setup

    private func fn(_ name: String) -> MTLFunction? { library.makeFunction(name: name) }

    /// Shader function specialised for the main-pass motion target (ShaderCommon.h `kMotion`, function constant 20).
    /// Every render pipeline goes through here: functions without the constant ignore it.
    private func fn(_ name: String, motion: Bool) -> MTLFunction? {
        let cv = MTLFunctionConstantValues()
        var m = motion
        cv.setConstantValue(&m, type: .bool, index: 20)
        do { return try library.makeFunction(name: name, constantValues: cv) } catch {
            logOnce("fnc." + name + (motion ? ".m" : ""), "shader function \(name) (kMotion \(motion)) failed: \(error)")
            return nil
        }
    }

    /// Pipeline cache key for the main pass: MSAA samples + whether the targets carry the motion attachment.
    func mainKey(_ samples: Int) -> Int { samples + (builtMotion ? 1000 : 0) }

    /// `motionTarget`: the main pass has colour 1 = motion (rg16Float, temporal upscaler); `writesMotion`: this pipeline
    /// writes it (its fragment returns MotionOut); others keep the attachment with an empty write mask.
    func makeRender(_ v: String, _ f: String?, colors: [MTLPixelFormat], depth: MTLPixelFormat, samples: Int = 1,
                            vertexDesc: Bool = false, motionTarget: Bool = false, writesMotion: Bool = false,
                            configure: ((MTLRenderPipelineDescriptor) -> Void)? = nil) -> MTLRenderPipelineState? {
        let d = MTLRenderPipelineDescriptor()
        let mo = motionTarget && writesMotion
        guard let vf = fn(v, motion: mo) else {
            logOnce("fn." + v, "shader function \(v) missing: pipeline \(v)/\(f ?? "-") skipped")
            return nil
        }
        d.vertexFunction = vf
        if let f = f {
            guard let ff = fn(f, motion: mo) else {
                logOnce("fn." + f, "shader function \(f) missing: pipeline \(v)/\(f) skipped")
                return nil
            }
            d.fragmentFunction = ff
        }
        for (i, c) in colors.enumerated() { d.colorAttachments[i].pixelFormat = c }
        d.depthAttachmentPixelFormat = depth
        d.rasterSampleCount = samples
        if vertexDesc { d.vertexDescriptor = vertexDescriptor }
        configure?(d)
        if motionTarget, colors.count == 1 {
            d.colorAttachments[1].pixelFormat = Renderer.motionFormat
            d.colorAttachments[1].isBlendingEnabled = false
            d.colorAttachments[1].writeMask = writesMotion ? .all : []
        }
        do { return try device.makeRenderPipelineState(descriptor: d) } catch {
            logOnce("pso.\(v)/\(f ?? "-")/\(samples)/\(motionTarget)", "pipeline \(v)/\(f ?? "-") ×\(samples) failed: \(error)")
            return nil
        }
    }

    func makeNoiseTextures() {
        let b = MTLTextureDescriptor()
        b.textureType = .type3D
        b.pixelFormat = .rg16Float
        b.width = 64; b.height = 64; b.depth = 64
        b.usage = [.shaderRead, .shaderWrite]
        b.storageMode = .private
        noiseBaseTex = device.makeTexture(descriptor: b)
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = .r16Float
        d.width = 32; d.height = 32; d.depth = 32
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        noiseDetailTex = device.makeTexture(descriptor: d)
        let m = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 512, height: 512, mipmapped: true)
        m.usage = [.shaderRead, .shaderWrite]
        m.storageMode = .private
        materialDetailTex = device.makeTexture(descriptor: m)
        if noiseBaseTex == nil || noiseDetailTex == nil { disable("volumetric noise", "3-D noise texture allocation failed") }
        if materialDetailTex == nil { disable("material detail", "detail texture allocation failed") }
    }

    /// Generates the tileable 3D noise once (first frame).
    func ensureNoise(_ cb: MTLCommandBuffer) {
        guard !noiseReady, let bt = noiseBaseTex, let dt = noiseDetailTex,
              let bp = noiseBasePipeline, let dp = noiseDetailPipeline, let enc = cb.makeComputeCommandEncoder() else { return }
        enc.setComputePipelineState(bp)
        enc.setTexture(bt, index: 0)
        enc.dispatchThreads(MTLSize(width: 64, height: 64, depth: 64), threadsPerThreadgroup: MTLSize(width: 4, height: 4, depth: 4))
        enc.setComputePipelineState(dp)
        enc.setTexture(dt, index: 0)
        enc.dispatchThreads(MTLSize(width: 32, height: 32, depth: 32), threadsPerThreadgroup: MTLSize(width: 4, height: 4, depth: 4))
        if let mp = materialDetailPipeline, let mt = materialDetailTex {
            enc.setComputePipelineState(mp)
            enc.setTexture(mt, index: 0)
            enc.dispatchThreads(MTLSize(width: mt.width, height: mt.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }
        enc.endEncoding()
        if let mt = materialDetailTex, let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: mt)
            blit.endEncoding()
        }
        noiseReady = true
    }

    private func makeCompute(_ name: String) -> MTLComputePipelineState? {
        guard let f = fn(name) else {
            logOnce("fn." + name, "compute function \(name) missing: kernel skipped")
            return nil
        }
        do { return try device.makeComputePipelineState(function: f) } catch {
            logOnce("cpso." + name, "compute pipeline \(name) failed: \(error)")
            return nil
        }
    }

    func pbrPipeline(samples: Int) -> MTLRenderPipelineState? {
        let key = mainKey(samples)
        if let p = pbrPipelines[key] { return p }
        let p = makeRender("pbrVertex", "pbrFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples, vertexDesc: true, motionTarget: builtMotion, writesMotion: true)
        pbrPipelines[key] = p
        return p
    }

    /// Builder x-ray hulls (Renderer+SceneDraw.drawCraftXray): the PBR shaders with premultiplied-alpha blending
    /// (PBR.metal returns colour × alpha, alpha for DrawUniforms.extra.x ≥ 2), depth-tested, no depth write.
    func pbrXrayPipeline(samples: Int) -> MTLRenderPipelineState? {
        let key = mainKey(samples)
        if let p = pbrXrayPipelines[key] { return p }
        let p = makeRender("pbrVertex", "pbrFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples, vertexDesc: true, motionTarget: builtMotion, writesMotion: false) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
        }
        pbrXrayPipelines[key] = p
        return p
    }

    /// Reentry heating on the vehicle's own meshes (ReentryHeat.metal): same vertex layout as the PBR pass, additive
    /// HDR (rgb only), depth-tested ≥ against the opaque pass (depthLine), no depth write.
    func heatPipeline(samples: Int) -> MTLRenderPipelineState? {
        let key = mainKey(samples)
        if let p = heatPipelines[key] { return p }
        let p = makeRender("heatVertex", "heatFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples, vertexDesc: true,
                           motionTarget: builtMotion, writesMotion: false) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .one
            c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
        }
        heatPipelines[key] = p
        return p
    }

    func grassPipeline(samples: Int) -> MTLRenderPipelineState? {
        let key = mainKey(samples)
        if let p = grassPipelines[key] { return p }
        let p = makeRender("grassVertex", "grassFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples, motionTarget: builtMotion, writesMotion: true)
        grassPipelines[key] = p
        return p
    }

    func treePipeline(samples: Int) -> MTLRenderPipelineState? {
        let key = mainKey(samples)
        if let p = treePipelines[key] { return p }
        let p = makeRender("treeVertex", "treeFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples, vertexDesc: true, motionTarget: builtMotion, writesMotion: true)
        treePipelines[key] = p
        return p
    }

    func treeImpostorPipeline(samples: Int) -> MTLRenderPipelineState? {
        let key = mainKey(samples)
        if let p = treeImpostorPipelines[key] { return p }
        let p = makeRender("treeImpostorVertex", "treeImpostorFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples, motionTarget: builtMotion, writesMotion: true) { d in
            d.isAlphaToCoverageEnabled = samples > 1          // soft silhouette edge with MSAA, no sorting needed
        }
        treeImpostorPipelines[key] = p
        return p
    }

    func orbitLinePipeline(samples: Int) -> MTLRenderPipelineState? {
        let key = mainKey(samples)
        if let p = orbitLinePipelines[key] { return p }
        let p = makeRender("orbitLineVertex", "orbitLineFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples, motionTarget: builtMotion, writesMotion: false) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .one
            // alpha = scene mask (Post.metal composite): UI lines clear it, so EDR never lifts them above UI white
            c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        orbitLinePipelines[key] = p
        return p
    }

    /// Steering rings (SteeringRings.metal): additive glowing lines, no depth test, drawn last in the main pass.
    func ringPipeline(samples: Int) -> MTLRenderPipelineState? {
        let key = mainKey(samples)
        if let p = ringPipelines[key] { return p }
        let p = makeRender("steeringRingVertex", "steeringRingFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples, motionTarget: builtMotion, writesMotion: false) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            // premultiplied alpha: thin translucent lines (Juno), not additive glow
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            // alpha = scene mask (see orbitLinePipeline): ring coverage clears it
            c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        ringPipelines[key] = p
        return p
    }

    func terrainPipeline(samples: Int) -> MTLRenderPipelineState? {
        let key = mainKey(samples)
        if let p = terrainPipelines[key] { return p }
        let p = makeRender("terrainVertex", "terrainFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples, motionTarget: builtMotion, writesMotion: true)
        terrainPipelines[key] = p
        return p
    }

    /// Ocean surface pipelines: premultiplied-alpha blend over the seafloor (src one, dst 1 − src alpha), depth .greater + write.
    func oceanPipeline(grid: Bool, samples: Int) -> MTLRenderPipelineState? {
        let key = mainKey(samples)
        if let p = (grid ? oceanGridPipelines : oceanPatchPipelines)[key] { return p }
        let p = makeRender(grid ? "oceanGridVertex" : "oceanPatchVertex", "oceanFragment", colors: [Renderer.hdrFormat],
                           depth: Renderer.depthFormat, samples: samples, motionTarget: builtMotion, writesMotion: true) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add
            c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one
            c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .one
            c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        if grid { oceanGridPipelines[key] = p } else { oceanPatchPipelines[key] = p }
        return p
    }

    /// Under-water fog layers (Ocean.metal oceanFogVertex/Fragment): premultiplied-alpha blend, drawn with depthLine.
    func oceanFogPipeline(samples: Int) -> MTLRenderPipelineState? {
        let key = mainKey(samples)
        if let p = oceanFogPipelines[key] { return p }
        let p = makeRender("oceanFogVertex", "oceanFogFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples, motionTarget: builtMotion, writesMotion: false) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.sourceRGBBlendFactor = .one
            c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .one
            c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        oceanFogPipelines[key] = p
        return p
    }

    func skyPipeline(samples: Int) -> MTLRenderPipelineState? {
        let key = mainKey(samples)
        if let p = skyPipelines[key] { return p }
        let p = makeRender("skyVertex", "skyFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples, motionTarget: builtMotion, writesMotion: true)
        skyPipelines[key] = p
        return p
    }

    func buildPipelines() {
        // cascaded shadows (Renderer+Shadows): depth only into the depth16Unorm array
        shadowPipeline = makeRender("shadowVertex", nil, colors: [], depth: Renderer.shadowFormat, vertexDesc: true)
        terrainShadowPipeline = makeRender("terrainShadowVertex", "terrainShadowFragment", colors: [], depth: Renderer.shadowFormat)
        treeShadowPipeline = makeRender("treeVertex", nil, colors: [], depth: Renderer.shadowFormat, vertexDesc: true)
        treeImpostorShadowPipeline = makeRender("treeImpostorShadowVertex", "treeImpostorShadowFragment", colors: [],
                                                depth: Renderer.shadowFormat)
        aoApplyPipeline = makeRender("fullscreenVertex", "aoApplyFragment", colors: [Renderer.hdrFormat], depth: .invalid) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .zero; c.destinationRGBBlendFactor = .sourceColor
            c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
        }
        transCompositePipeline = makeRender("fullscreenVertex", "transCompositeFragment", colors: [Renderer.hdrFormat], depth: .invalid) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
        }
        cloudPipeline = makeRender("fullscreenVertex", "cloudFragment", colors: [Renderer.hdrFormat], depth: .invalid)
        temporalPipeline = makeRender("fullscreenVertex", "temporalResolveFragment", colors: [Renderer.hdrFormat], depth: .invalid)
        plumePipeline = makeRender("plumeVertex", "plumeFragment", colors: [Renderer.hdrFormat, Renderer.distortFormat], depth: .invalid) { d in
            // colour: premultiplied emission + absorption (dense far plume partly hides what is behind it)
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            // heat-haze channel: additive
            guard let h = d.colorAttachments[1] else { return }
            h.isBlendingEnabled = true
            h.rgbBlendOperation = .add; h.alphaBlendOperation = .add
            h.sourceRGBBlendFactor = .one; h.destinationRGBBlendFactor = .one
            h.sourceAlphaBlendFactor = .zero; h.destinationAlphaBlendFactor = .one
        }
        plumeJetPipeline = makeRender("plumeVertex", "plumeFragment", colors: [Renderer.hdrFormat, Renderer.distortFormat], depth: .invalid) { d in
            // per pixel the strongest jet wins (colour, coverage and haze alike); order-independent, so the
            // instanced draw renders each engine exactly like the single test-stand plume
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .max; c.alphaBlendOperation = .max
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .one
            c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .one
            guard let h = d.colorAttachments[1] else { return }
            h.isBlendingEnabled = true
            h.rgbBlendOperation = .max; h.alphaBlendOperation = .add
            h.sourceRGBBlendFactor = .one; h.destinationRGBBlendFactor = .one
            h.sourceAlphaBlendFactor = .zero; h.destinationAlphaBlendFactor = .one
        }
        plasmaPipeline = makeRender("plasmaVertex", "plasmaFragment", colors: [Renderer.hdrFormat, Renderer.distortFormat], depth: .invalid) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            guard let h = d.colorAttachments[1] else { return }
            h.isBlendingEnabled = true
            h.rgbBlendOperation = .add; h.alphaBlendOperation = .add
            h.sourceRGBBlendFactor = .one; h.destinationRGBBlendFactor = .one
            h.sourceAlphaBlendFactor = .zero; h.destinationAlphaBlendFactor = .one
        }
        trailPipeline = makeRender("trailVertex", "trailFragment", colors: [Renderer.hdrFormat, Renderer.distortFormat], depth: .invalid) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            guard let h = d.colorAttachments[1] else { return }
            h.isBlendingEnabled = true
            h.rgbBlendOperation = .add; h.alphaBlendOperation = .add
            h.sourceRGBBlendFactor = .one; h.destinationRGBBlendFactor = .one
            h.sourceAlphaBlendFactor = .zero; h.destinationAlphaBlendFactor = .one
        }
        // full-res supersonic core + Mach diamonds: pure emission, additive onto the HDR image
        plumeCorePipeline = makeRender("plumeVertex", "plumeCoreFragment", colors: [Renderer.hdrFormat], depth: .invalid) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .one
            c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
        }
        particlePipeline = makeRender("particleVertex", "particleFragment", colors: [Renderer.hdrFormat, Renderer.distortFormat], depth: .invalid) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            guard let h = d.colorAttachments[1] else { return }
            h.isBlendingEnabled = true
            h.rgbBlendOperation = .add; h.alphaBlendOperation = .add
            h.sourceRGBBlendFactor = .one; h.destinationRGBBlendFactor = .one
            h.sourceAlphaBlendFactor = .zero; h.destinationAlphaBlendFactor = .one
        }
        // crash effects (CrashFX.metal): the same premultiplied-over / additive blending as the particles
        let transBlend: (MTLRenderPipelineDescriptor) -> Void = { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            guard let h = d.colorAttachments[1] else { return }
            h.isBlendingEnabled = true
            h.rgbBlendOperation = .add; h.alphaBlendOperation = .add
            h.sourceRGBBlendFactor = .one; h.destinationRGBBlendFactor = .one
            h.sourceAlphaBlendFactor = .zero; h.destinationAlphaBlendFactor = .one
        }
        crashSpritePipeline = makeRender("crashSpriteVertex", "crashSpriteFragment", colors: [Renderer.hdrFormat, Renderer.distortFormat],
                                         depth: .invalid, configure: transBlend)
        crashDecalPipeline = makeRender("crashDecalVertex", "crashDecalFragment", colors: [Renderer.hdrFormat, Renderer.distortFormat],
                                        depth: .invalid, configure: transBlend)
        compositePipeline = makeRender("fullscreenVertex", "compositeFragment", colors: [.rgba8Unorm], depth: .invalid)
        compositeDrawablePipeline = makeRender("fullscreenVertex", "compositeFragment", colors: [.bgra8Unorm], depth: .invalid)
        reactivePipeline = makeRender("fullscreenVertex", "reactiveMaskFragment", colors: [Renderer.reactiveFormat], depth: .invalid)
        compositeEDRPipeline = makeRender("fullscreenVertex", "compositeFragment", colors: [Renderer.edrDrawableFormat], depth: .invalid)
        particleSpawnPipeline = makeCompute("particleSpawn")
        particleUpdatePipeline = makeCompute("particleUpdate")
        natureGroundPipeline = makeCompute("natureGroundKernel")
        natureGroundBuffer = device.makeBuffer(length: Renderer.natureNodes * Renderer.natureNodes * MemoryLayout<SIMD4<Float>>.stride,
                                               options: .storageModePrivate)
        noiseBasePipeline = makeCompute("noiseBaseKernel")
        noiseDetailPipeline = makeCompute("noiseDetailKernel")
        materialDetailPipeline = makeCompute("materialDetailKernel")
        fxaaPipeline = makeRender("fullscreenVertex", "fxaaFragment", colors: [.bgra8Unorm], depth: .invalid)
        envGenPipeline = makeCompute("envGenerate")
        envPrefilterPipeline = makeCompute("envPrefilter")
        ssaoPipeline = makeCompute("ssaoKernel")
        lumPipeline = makeCompute("luminanceKernel")
        bloomDownPipeline = makeCompute("bloomDownsample")
        bloomUpPipeline = makeCompute("bloomUpsample")

        // main pass: reversed-Z with an infinite far plane (Camera.projection): nearer = larger depth, clear 0
        let dw = MTLDepthStencilDescriptor()
        dw.depthCompareFunction = .greater
        dw.isDepthWriteEnabled = true
        depthWrite = device.makeDepthStencilState(descriptor: dw)
        let dsh = MTLDepthStencilDescriptor()
        dsh.depthCompareFunction = .greater                // reversed orthographic shadow depth, cleared to 0
        dsh.isDepthWriteEnabled = true
        depthShadow = device.makeDepthStencilState(descriptor: dsh)
        let ds = MTLDepthStencilDescriptor()
        ds.depthCompareFunction = .greaterEqual
        ds.isDepthWriteEnabled = false
        depthSky = device.makeDepthStencilState(descriptor: ds)
        let dl = MTLDepthStencilDescriptor()
        dl.depthCompareFunction = .greaterEqual
        dl.isDepthWriteEnabled = false
        depthLine = device.makeDepthStencilState(descriptor: dl)
        let dn = MTLDepthStencilDescriptor()
        dn.depthCompareFunction = .always
        dn.isDepthWriteEnabled = false
        depthNone = device.makeDepthStencilState(descriptor: dn)

        // optional features: a missing pipeline skips that feature's draw (every use is `if let`); say so once
        let optional: [(String, Bool)] = [
            ("shadows", shadowPipeline != nil),
            ("terrain shadows", terrainShadowPipeline != nil),
            ("tree shadows", treeShadowPipeline != nil && treeImpostorShadowPipeline != nil),
            ("ssao", ssaoPipeline != nil && aoApplyPipeline != nil),
            ("plume", plumePipeline != nil),
            ("plume jets", plumeJetPipeline != nil),
            ("plume core", plumeCorePipeline != nil),
            ("plasma", plasmaPipeline != nil),
            ("plasma trails", trailPipeline != nil),
            ("particles", particlePipeline != nil && particleSpawnPipeline != nil && particleUpdatePipeline != nil),
            ("translucent composite", transCompositePipeline != nil),
            ("crash effects", crashSpritePipeline != nil && crashDecalPipeline != nil),
            ("clouds", cloudPipeline != nil && temporalPipeline != nil),
            ("nature ground", natureGroundPipeline != nil && natureGroundBuffer != nil),
            ("volumetric noise", noiseBasePipeline != nil && noiseDetailPipeline != nil),
            ("material detail", materialDetailPipeline != nil),
            ("fxaa", fxaaPipeline != nil && compositePipeline != nil),
            ("edr output", compositeEDRPipeline != nil),
            ("environment map", envGenPipeline != nil && envPrefilterPipeline != nil),
            ("auto exposure", lumPipeline != nil),
            ("bloom", bloomDownPipeline != nil && bloomUpPipeline != nil),
            ("depth states", depthShadow != nil && depthSky != nil && depthLine != nil && depthNone != nil),
        ]
        for (name, ok) in optional where !ok { disable(name, "pipeline / resource unavailable") }
    }
}
