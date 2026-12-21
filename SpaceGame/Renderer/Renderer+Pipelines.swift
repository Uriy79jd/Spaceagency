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
        logLock.lock()                                  // also called from the pipeline warm-up thread
        let fresh = loggedFailures.insert(key).inserted
        logLock.unlock()
        if fresh { print("[Renderer] \(message)") }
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

    func makeRender(_ v: String, _ f: String?, colors: [MTLPixelFormat], depth: MTLPixelFormat, samples: Int = 1,
                            vertexDesc: Bool = false, configure: ((MTLRenderPipelineDescriptor) -> Void)? = nil) -> MTLRenderPipelineState? {
        let d = MTLRenderPipelineDescriptor()
        guard let vf = fn(v) else {
            logOnce("fn." + v, "shader function \(v) missing: pipeline \(v)/\(f ?? "-") skipped")
            return nil
        }
        d.vertexFunction = vf
        if let f = f {
            guard let ff = fn(f) else {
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
        do { return try device.makeRenderPipelineState(descriptor: d) } catch {
            logOnce("pso.\(v)/\(f ?? "-")/\(samples)", "pipeline \(v)/\(f ?? "-") ×\(samples) failed: \(error)")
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

    // MARK: per-MSAA pipeline caches (thread-safe: the warm-up below fills them off the render thread)

    /// The cached pipeline for `samples`, built once. Guarded by `psoCond`, so the background warm-up and the render
    /// thread never build the same pipeline twice: if the warm-up is compiling it right now, the render thread waits
    /// for that compile (already under way) instead of starting a second one. A failed build is cached as nil.
    func cachedPSO(_ cache: ReferenceWritableKeyPath<Renderer, [Int: MTLRenderPipelineState?]>, samples: Int,
                   _ make: () -> MTLRenderPipelineState?) -> MTLRenderPipelineState? {
        let key = "\(cache.hashValue)#\(samples)"
        psoCond.lock()
        while true {
            if let p = self[keyPath: cache][samples] { psoCond.unlock(); return p }
            if !psoBuilding.contains(key) { break }
            psoCond.wait()
        }
        psoBuilding.insert(key)
        psoCond.unlock()
        let p = make()
        psoCond.lock()
        self[keyPath: cache][samples] = .some(p)
        psoBuilding.remove(key)
        psoCond.broadcast()
        psoCond.unlock()
        return p
    }

    /// Compile every per-MSAA scene pipeline in the background, right after launch, so the first frames on the planet
    /// (terrain, sea, grass, trees, bushes, sky, Pot's glass ...) never stop to compile a shader. Before this the
    /// render thread built each of them the first time it was drawn: 10+ big pipelines (terrain, trees and grass are
    /// long shaders) compiled one after another in the first second on the planet, which is the stutter right after
    /// loading in, and again whenever the quality step changed the MSAA count. The sample count the game starts with
    /// goes first, the planet's pipelines before the rest; then the other counts a quality change can switch to.
    func warmPipelines() {
        var counts: [Int] = [isSimulator ? 1 : max(QualityLevel.levels[quality].msaa, 1)]
        for lv in QualityLevel.levels {
            let m = isSimulator ? 1 : max(lv.msaa, 1)
            if !counts.contains(m) { counts.append(m) }
        }
        let jobs: [(Int) -> Void] = [
            { [weak self] s in _ = self?.terrainPipeline(samples: s) },
            { [weak self] s in _ = self?.grassPipeline(samples: s) },
            { [weak self] s in _ = self?.treePipeline(samples: s) },
            { [weak self] s in _ = self?.treeImpostorPipeline(samples: s) },
            { [weak self] s in _ = self?.bushPipeline(samples: s) },
            { [weak self] s in _ = self?.treeShadowPipeline(samples: s) },
            { [weak self] s in _ = self?.rockPipeline(samples: s) },
            { [weak self] s in _ = self?.skyPipeline(samples: s) },
            { [weak self] s in _ = self?.pbrPipeline(samples: s) },
            { [weak self] s in _ = self?.padInstancedPipeline(samples: s) },
            { [weak self] s in _ = self?.pbrBlendPipeline(samples: s) },
            { [weak self] s in _ = self?.oceanPipeline(grid: false, samples: s) },
            { [weak self] s in _ = self?.oceanPipeline(grid: true, samples: s) },
            { [weak self] s in _ = self?.moonOverPipeline(samples: s) },
            { [weak self] s in _ = self?.cloudShellPipeline(samples: s) },
            { [weak self] s in _ = self?.oceanFogPipeline(samples: s) },
            { [weak self] s in _ = self?.heatPipeline(samples: s) },
            { [weak self] s in _ = self?.orbitLinePipeline(samples: s) },
            { [weak self] s in _ = self?.ringPipeline(samples: s) },
        ]
        // two compiles at a time: quick, without starving the game's own threads while the menu is up
        let q = DispatchQueue(label: "renderer.pipeline-warmup", qos: .utility, attributes: .concurrent)
        let gate = DispatchSemaphore(value: 2)
        q.async { [weak self] in
            for s in counts {
                let group = DispatchGroup()
                for job in jobs {
                    guard self != nil else { return }
                    gate.wait()
                    group.enter()
                    q.async { job(s); gate.signal(); group.leave() }
                }
                group.wait()                    // the starting MSAA count completes before the others begin
            }
        }
    }

    func pbrPipeline(samples: Int) -> MTLRenderPipelineState? {
        cachedPSO(\.pbrPipelines, samples: samples) {
            makeRender("pbrVertex", "pbrFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples, vertexDesc: true)
        }
    }

    /// The PBR pass with premultiplied blending (Pot's helmet glass, kind 22; jet exhaust, kind 23 = alpha 0: additive),
    /// depth-tested against the opaque scene, no depth write.
    func pbrBlendPipeline(samples: Int) -> MTLRenderPipelineState? {
        cachedPSO(\.pbrBlendPipelines, samples: samples) {
            makeRender("pbrVertex", "pbrFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples,
                               vertexDesc: true) { d in
                guard let c = d.colorAttachments[0] else { return }
                c.isBlendingEnabled = true
                c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
                c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
            }
        }
    }

    /// Reentry heating on the vehicle's own meshes (ReentryHeat.metal): same vertex layout as the PBR pass, additive
    /// HDR (rgb only), depth-tested ≥ against the opaque pass (depthLine), no depth write.
    func heatPipeline(samples: Int) -> MTLRenderPipelineState? {
        cachedPSO(\.heatPipelines, samples: samples) {
            makeRender("heatVertex", "heatFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples,
                               vertexDesc: true) { d in
                guard let c = d.colorAttachments[0] else { return }
                c.isBlendingEnabled = true
                c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
                c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .one
                c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
            }
        }
    }

    func grassPipeline(samples: Int) -> MTLRenderPipelineState? {
        cachedPSO(\.grassPipelines, samples: samples) {
            makeRender("grassVertex", "grassFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples)
        }
    }

    func treePipeline(samples: Int) -> MTLRenderPipelineState? {
        cachedPSO(\.treePipelines, samples: samples) {
            makeRender("treeVertex", "treeFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples, vertexDesc: true) { d in
                d.isAlphaToCoverageEnabled = samples > 1          // ragged leaf clumps with a soft edge, no sorting needed
            }
        }
    }

    /// Bushes: procedural leaf-card shrubs drawn with the tree leaf shading (Trees.metal bushVertex + treeFragment).
    func bushPipeline(samples: Int) -> MTLRenderPipelineState? {
        cachedPSO(\.bushPipelines, samples: samples) {
            makeRender("bushVertex", "treeFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples) { d in
                d.isAlphaToCoverageEnabled = samples > 1
            }
        }
    }

    /// Rocks and boulders on the planet (Rocks.metal): procedural low-poly stones, no vertex buffer.
    func rockPipeline(samples: Int) -> MTLRenderPipelineState? {
        cachedPSO(\.rockPipelines, samples: samples) {
            makeRender("rockVertex", "rockFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples)
        }
    }

    /// Soft ground shadow under each tree: black with alpha, blended over the lit ground.
    func treeShadowPipeline(samples: Int) -> MTLRenderPipelineState? {
        cachedPSO(\.treeShadowPipelines, samples: samples) {
            makeRender("treeShadowVertex", "treeShadowFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples) { d in
                guard let c = d.colorAttachments[0] else { return }
                c.isBlendingEnabled = true
                c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
                c.sourceRGBBlendFactor = .sourceAlpha; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
            }
        }
    }

    func treeImpostorPipeline(samples: Int) -> MTLRenderPipelineState? {
        cachedPSO(\.treeImpostorPipelines, samples: samples) {
            makeRender("treeImpostorVertex", "treeImpostorFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples) { d in
                d.isAlphaToCoverageEnabled = samples > 1          // soft silhouette edge with MSAA, no sorting needed
            }
        }
    }

    func orbitLinePipeline(samples: Int) -> MTLRenderPipelineState? {
        cachedPSO(\.orbitLinePipelines, samples: samples) {
            makeRender("orbitLineVertex", "orbitLineFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples) { d in
                guard let c = d.colorAttachments[0] else { return }
                c.isBlendingEnabled = true
                c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
                c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .one
                c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
            }
        }
    }

    /// Steering rings (SteeringRings.metal): additive glowing lines, no depth test, drawn last in the main pass.
    func ringPipeline(samples: Int) -> MTLRenderPipelineState? {
        cachedPSO(\.ringPipelines, samples: samples) {
            makeRender("steeringRingVertex", "steeringRingFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples) { d in
                guard let c = d.colorAttachments[0] else { return }
                c.isBlendingEnabled = true
                c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
                // premultiplied alpha: thin translucent lines (Juno), not additive glow
                c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
            }
        }
    }

    func terrainPipeline(samples: Int) -> MTLRenderPipelineState? {
        cachedPSO(\.terrainPipelines, samples: samples) {
            makeRender("terrainVertex", "terrainFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples)
        }
    }

    /// Ocean surface pipelines: premultiplied-alpha blend over the seafloor (src one, dst 1 − src alpha), depth .greater + write.
    func oceanPipeline(grid: Bool, samples: Int) -> MTLRenderPipelineState? {
        cachedPSO(grid ? \.oceanGridPipelines : \.oceanPatchPipelines, samples: samples) {
            makeRender(grid ? "oceanGridVertex" : "oceanPatchVertex", "oceanFragment", colors: [Renderer.hdrFormat],
                       depth: Renderer.depthFormat, samples: samples) { d in
                guard let c = d.colorAttachments[0] else { return }
                c.isBlendingEnabled = true
                c.rgbBlendOperation = .add
                c.alphaBlendOperation = .add
                c.sourceRGBBlendFactor = .one
                c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                c.sourceAlphaBlendFactor = .one
                c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
        }
    }

    /// Under-water fog layers (Ocean.metal oceanFogVertex/Fragment): premultiplied-alpha blend, drawn with depthLine.
    func oceanFogPipeline(samples: Int) -> MTLRenderPipelineState? {
        cachedPSO(\.oceanFogPipelines, samples: samples) {
            makeRender("oceanFogVertex", "oceanFogFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples) { d in
                guard let c = d.colorAttachments[0] else { return }
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = .one
                c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                c.sourceAlphaBlendFactor = .one
                c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
        }
    }

    /// The Moon in front of the planet (PBR.metal moonOverFragment): premultiplied over, depth-tested at its distance.
    func moonOverPipeline(samples: Int) -> MTLRenderPipelineState? {
        cachedPSO(\.moonOverPipelines, samples: samples) {
            makeRender("skyVertex", "moonOverFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples) { d in
                guard let c = d.colorAttachments[0] else { return }
                c.isBlendingEnabled = true
                c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
                c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
            }
        }
    }

    /// Cloud shell seen from high up (PBR.metal cloudShellFragment): premultiplied over, writes its own depth.
    func cloudShellPipeline(samples: Int) -> MTLRenderPipelineState? {
        cachedPSO(\.cloudShellPipelines, samples: samples) {
            makeRender("skyVertex", "cloudShellFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples) { d in
                guard let c = d.colorAttachments[0] else { return }
                c.isBlendingEnabled = true
                c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
                c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
            }
        }
    }

    func skyPipeline(samples: Int) -> MTLRenderPipelineState? {
        cachedPSO(\.skyPipelines, samples: samples) {
            makeRender("skyVertex", "skyFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples)
        }
    }

    func buildPipelines() {
        // under water (Ocean.metal underwaterFragment): premultiplied over the resolved HDR image, reads the depth
        underwaterPipeline = makeRender("fullscreenVertex", "underwaterFragment", colors: [Renderer.hdrFormat], depth: .invalid) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
        }
        // ... and its first half: the scene multiplied by the water's per-colour transmittance (dst × src)
        underwaterAbsorbPipeline = makeRender("fullscreenVertex", "underwaterAbsorbFragment", colors: [Renderer.hdrFormat], depth: .invalid) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .zero; c.destinationRGBBlendFactor = .sourceColor
            c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
        }
        // boot-print decals: multiply the resolved image (dst × src)
        printPipeline = makeRender("printVertex", "printFragment", colors: [Renderer.hdrFormat], depth: .invalid) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .zero; c.destinationRGBBlendFactor = .sourceColor
            c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
        }
        shadowPipeline = makeRender("shadowVertex", nil, colors: [], depth: Renderer.depthFormat, vertexDesc: true)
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
        particleSpawnPipeline = makeCompute("particleSpawn")
        particleUpdatePipeline = makeCompute("particleUpdate")
        natureGroundPipeline = makeCompute("natureGroundKernel")
        natureGroundBuffer = device.makeBuffer(length: Renderer.natureNodes * Renderer.natureNodes * MemoryLayout<SIMD4<Float>>.stride,
                                               options: .storageModePrivate)
        treeCullPipeline = makeCompute("treeCullKernel")
        grassCullPipeline = makeCompute("grassCullKernel")
        natureCullIds = Renderer.natureCullCapacities().compactMap {
            device.makeBuffer(length: max($0, 1) * MemoryLayout<UInt32>.stride, options: .storageModePrivate)
        }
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
        dsh.depthCompareFunction = .less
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
            ("environment map", envGenPipeline != nil && envPrefilterPipeline != nil),
            ("auto exposure", lumPipeline != nil),
            ("bloom", bloomDownPipeline != nil && bloomUpPipeline != nil),
            ("depth states", depthShadow != nil && depthSky != nil && depthLine != nil && depthNone != nil),
        ]
        for (name, ok) in optional where !ok { disable(name, "pipeline / resource unavailable") }
    }
}
