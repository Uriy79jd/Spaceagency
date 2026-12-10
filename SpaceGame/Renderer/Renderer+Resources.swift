// Renderer+Resources.swift — GPU resources that are not pipelines: buildScene() (static scene meshes: hangar,
// test site, TSR pad, Mega Bay, engines, TV-1, trees), render targets (makeTex, effectiveMSAA, rebuildTargets for
// the HDR / depth / half-res / bloom / history chains) and the environment-map bake (ensureEnv).
// Depends on: Renderer stored state (Renderer.swift), mesh builders in Parts/, QualityLevel (GameSettings).
// Moved verbatim from Renderer.swift (organize pass); no behaviour change.

import Metal
import MetalKit
import simd
import QuartzCore

extension Renderer {

    func buildScene() {
        for part in HangarMesh.buildHangar() + HangarMesh.buildStand() {
            if let m = GPUMesh(device: device, data: part.data, material: part.material, castsShadow: part.castsShadow) { hangarMeshes.append(m) }
        }
        for part in TestSiteMesh.buildSite() + TV1SiteMesh.build() {
            if let m = GPUMesh(device: device, data: part.data, material: part.material, castsShadow: part.castsShadow) { siteMeshes.append(m) }
        }
        buildPad()                                         // Renderer+Pad: the Pad B launch complex
        for comp in engine.tsrModel.all {
            var ms: [GPUMesh] = []
            for part in comp.parts {
                if let m = GPUMesh(device: device, data: part.data, material: part.material, castsShadow: part.castsShadow) {
                    // stainless tank skins and their weld rings take the cryogenic frost (only the booster / ship
                    // components ever get a frost description)
                    m.frostable = part.name.hasSuffix("Skin") || part.name.hasSuffix("Welds")
                    ms.append(m)
                }
            }
            stackComponentMeshes.append((ms, comp.doubleSided))
        }
        let tv1 = TV1Mesh.build()
        for (i, (part, twoSided)) in tv1.parts.enumerated() {
            guard let m = GPUMesh(device: device, data: part.data, material: part.material, castsShadow: part.castsShadow) else { continue }
            m.frostable = part.material.kind == .frostedSteel
            tv1Meshes.append((m, twoSided, part.material.kind == .frostedSteel))
            if i == tv1.skirtIndex { tv1SkirtMesh = m; tv1SkirtBase = part.data.vertices }
        }
        let def = EngineModel.raptor3.def
        for part in PartMeshLibrary.build(def.mesh) {
            if let m = GPUMesh(device: device, data: part.data, material: part.material) {
                engineMeshes.append((m, !part.name.hasPrefix("fixed"), part.name == "nozzleInner"))
            }
        }
        unitCylinder = GPUMesh(device: device, data: MeshBuilder.cylinder(radius: 1, height: 1, segments: 20), material: .polishedSteel)
        func gpu(_ parts: [MeshPart], shadow: Bool = true) -> [GPUMesh] {
            parts.compactMap { GPUMesh(device: device, data: $0.data, material: $0.material, castsShadow: shadow && $0.castsShadow) }
        }
        bayGround = gpu(MegaBayMesh.ground())
        bayWallsIn = gpu(MegaBayMesh.walls(inner: true))
        bayWallsOut = gpu(MegaBayMesh.walls(inner: false), shadow: false)
        bayDoors = gpu(MegaBayMesh.doors())
        bayTopIn = gpu(MegaBayMesh.top(inner: true))
        bayTopOut = gpu(MegaBayMesh.top(inner: false))
        bayPlatform = gpu(MegaBayMesh.platform())
        weldRing = GPUMesh(device: device, data: MeshBuilder.torus(major: 1, minor: 0.018, majorSegments: 96, minorSegments: 6),
                           material: Material(baseColor: Vec3(1, 0.7, 0.4), metallic: 0, roughness: 0.5, kind: .emissive), castsShadow: false)
        treeMesh = GPUMesh(device: device, data: TreeMesh.build(), material: .darkSteel, castsShadow: false)   // fallback
        loadTreeAsset()                                   // baked tree_small_02 (Renderer+Trees); nil → procedural
    }

    // MARK: targets

    private func makeTex(_ fmt: MTLPixelFormat, _ w: Int, _ h: Int, usage: MTLTextureUsage, samples: Int = 1, memoryless: Bool = false) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: max(w, 1), height: max(h, 1), mipmapped: false)
        d.usage = usage
        if samples > 1 {
            d.textureType = .type2DMultisample
            d.sampleCount = samples
        }
        d.storageMode = (memoryless && !isSimulator) ? .memoryless : .private
        return device.makeTexture(descriptor: d)
    }

    /// MSAA sample count for a quality level: 1 on the simulator, and 1 when the main pipeline cannot be built at
    /// the level's count (the core pipeline at 1 sample is guaranteed by init).
    private func effectiveMSAA(_ q: QualityLevel) -> Int {
        let want = msaaForUpscaler(q)
        if isSimulator || want <= 1 { return 1 }
        if pbrPipeline(samples: want) == nil {
            disable("msaa \(want)x", "PBR pipeline at \(want) samples failed; rendering without MSAA")
            return 1
        }
        return want
    }

    func rebuildTargets(drawableSize: CGSize) {
        let q = QualityLevel.levels[quality]
        let scale = min(q.renderScale / max(drawableScale, 1), 1)
        let w = Int(Float(drawableSize.width) * scale)
        let h = Int(Float(drawableSize.height) * scale)
        let msaa = effectiveMSAA(q)                       // 1 under the temporal upscaler (Renderer+Upscale)
        if msaa > 1 {
            hdrMSAA = makeTex(Renderer.hdrFormat, w, h, usage: .renderTarget, samples: msaa, memoryless: true)
            depthMSAA = makeTex(Renderer.depthFormat, w, h, usage: .renderTarget, samples: msaa, memoryless: true)
            if hdrMSAA == nil || depthMSAA == nil {
                disable("msaa \(msaa)x", "MSAA target allocation failed; rendering without MSAA")
                hdrMSAA = nil
                depthMSAA = nil
            }
        } else {
            hdrMSAA = nil
            depthMSAA = nil
        }
        builtMSAA = hdrMSAA != nil ? msaa : 1
        hdr = makeTex(Renderer.hdrFormat, w, h, usage: [.renderTarget, .shaderRead])
        depth = makeTex(Renderer.depthFormat, w, h, usage: [.renderTarget, .shaderRead])
        // MetalFX to the native drawable size (temporal: + motion / reactive targets, builtMotion)
        buildUpscaler(renderW: w, renderH: h, outW: Int(drawableSize.width), outH: Int(drawableSize.height))
        let hw = max(w / 2, 1), hh = max(h / 2, 1)
        distort = makeTex(Renderer.distortFormat, hw, hh, usage: [.renderTarget, .shaderRead])
        trans = makeTex(Renderer.hdrFormat, hw, hh, usage: [.renderTarget, .shaderRead])
        cloudTex = (0..<1).compactMap { _ in makeTex(Renderer.hdrFormat, hw, hh, usage: [.renderTarget, .shaderRead]) }
        cloudHist = (0..<2).compactMap { _ in makeTex(Renderer.hdrFormat, hw, hh, usage: [.renderTarget, .shaderRead]) }
        transHist = (0..<2).compactMap { _ in makeTex(Renderer.hdrFormat, hw, hh, usage: [.renderTarget, .shaderRead]) }
        cloudHistoryValid = false
        transHistoryValid = false
        aoTex = makeTex(.r16Float, max(w / 2, 1), max(h / 2, 1), usage: [.shaderRead, .shaderWrite])
        ldr = makeTex(.rgba8Unorm, Int(drawableSize.width), Int(drawableSize.height), usage: [.renderTarget, .shaderRead])
        bloomDown = []
        bloomUp = []
        var bw = w / 2, bh = h / 2
        for _ in 0..<q.bloomLevels {
            if let t = makeTex(Renderer.hdrFormat, max(bw, 1), max(bh, 1), usage: [.shaderRead, .shaderWrite]) { bloomDown.append(t) }
            bw /= 2; bh /= 2
        }
        for i in 0..<max(bloomDown.count - 1, 0) {
            if let t = makeTex(Renderer.hdrFormat, bloomDown[i].width, bloomDown[i].height, usage: [.shaderRead, .shaderWrite]) { bloomUp.append(t) }
        }
        allocateShadowArray(q)                              // cascaded sun shadows (Renderer+Shadows)
        if engine.particles.capacity != q.particleCap {
            engine.particles.capacity = min(q.particleCap, QualityLevel.maxParticles)
            engine.particles.reset()
        }
        engine.particles.rateScale = q.particleRate
        // crash effects follow the particle budget (sprites: 768 / 1,152 / 1,536 on Low / Medium / High)
        engine.crashFX.spriteCap = q.particleCap * 3 / 4
        engine.crashFX.rate = Double(q.particleRate) * 0.5 + 0.5
        shadowValid = false
        targetSize = drawableSize
        builtQuality = quality
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.engine.ui.qualityName = QualityLevel.levels[self.quality].name
        }
    }

    func ensureEnv(_ cb: MTLCommandBuffer, altitude: Double, vacuum: Bool, time: Double, outdoor: Bool) {
        if envBase == nil {
            let d = MTLTextureDescriptor.textureCubeDescriptor(pixelFormat: Renderer.hdrFormat, size: envSize, mipmapped: true)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            envBase = device.makeTexture(descriptor: d)
            let s = MTLTextureDescriptor.textureCubeDescriptor(pixelFormat: Renderer.hdrFormat, size: envSize, mipmapped: true)
            s.mipmapLevelCount = envMips
            s.usage = [.shaderRead, .shaderWrite]
            s.storageMode = .private
            envSpec = device.makeTexture(descriptor: s)
            if let spec = envSpec {
                envSpecViews = (0..<envMips).compactMap { lvl in
                    spec.makeTextureView(pixelFormat: Renderer.hdrFormat, textureType: .typeCube, levels: lvl..<(lvl + 1), slices: 0..<6)
                }
            }
        }
        let altKm = altitude / 1000
        let changed = lastEnvAltitude < 0 || abs(altKm - lastEnvAltitude) > 0.8 || vacuum != lastEnvVacuum || outdoor != lastEnvOutdoor
        guard changed, let base = envBase, let gen = envGenPipeline, let pre = envPrefilterPipeline else { return }
        lastEnvAltitude = altKm
        lastEnvVacuum = vacuum
        lastEnvOutdoor = outdoor
        var envP: [Vec4] = [Vec4(Float(altKm), vacuum ? 1 : 0, Float(time), outdoor ? 2 : 1), Vec4(Renderer.sunDirection, 0)]
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setComputePipelineState(gen)
            enc.setTexture(base, index: 0)
            enc.setBytes(&envP, length: MemoryLayout<Vec4>.stride * 2, index: 0)
            enc.dispatchThreads(MTLSize(width: envSize, height: envSize, depth: 6), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            enc.endEncoding()
        }
        if let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: base)
            blit.endEncoding()
        }
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setComputePipelineState(pre)
            enc.setTexture(base, index: 0)
            for (lvl, view) in envSpecViews.enumerated() {
                var p = Vec4(Float(lvl) / Float(envMips - 1), Float(base.mipmapLevelCount - 1), 0, 0)
                enc.setTexture(view, index: 1)
                enc.setBytes(&p, length: MemoryLayout<Vec4>.stride, index: 0)
                let sz = max(envSize >> lvl, 1)
                enc.dispatchThreads(MTLSize(width: sz, height: sz, depth: 6), threadsPerThreadgroup: MTLSize(width: min(8, sz), height: min(8, sz), depth: 1))
            }
            enc.endEncoding()
        }
    }
}
