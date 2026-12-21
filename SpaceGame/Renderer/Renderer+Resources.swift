// Renderer+Resources.swift — GPU resources that are not pipelines: buildScene() (static scene meshes: hangar,
// test site, TSR pad, Mega Bay, engines, TV-1, trees), render targets (makeTex, effectiveMSAA, rebuildTargets for
// the HDR / depth / half-res / bloom / history chains) and the environment-map bake (ensureEnv).
// Depends on: Renderer stored state (Renderer.swift), mesh builders in Parts/, QualityLevel (GameSettings).
// Moved verbatim from Renderer.swift (organize pass); no behaviour change.

import Metal
#if !targetEnvironment(simulator)
import MetalFX
#endif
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
        if let tree = Renderer.loadTreeModel("tree_small_02") {
            treeMesh = GPUMesh(device: device, data: tree, material: .darkSteel, castsShadow: false)
        } else {
            logOnce("tree.model", "tree_small_02.bin missing: no trees")
        }
        treeTextures = loadTreeTextures()
        loadGroundTextures()
    }

    // MARK: trees

    /// The scanned tree (Resources/Models/<name>.bin, "TRE1": u32 vertexCount, u32 indexCount, Vertex records,
    /// u32 indices — written by tools/tree/convert_tree.py).
    static func loadTreeModel(_ name: String) -> MeshData? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "bin"),
              let data = try? Data(contentsOf: url), data.count >= 12 else { return nil }
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> MeshData? in
            guard raw[0] == 0x54, raw[1] == 0x52, raw[2] == 0x45, raw[3] == 0x31 else { return nil }   // "TRE1"
            let nv = Int(raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self).littleEndian)
            let ni = Int(raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self).littleEndian)
            let vb = nv * 48
            guard nv > 0, ni > 0, 12 + vb + ni * 4 <= raw.count else { return nil }
            var md = MeshData()
            md.vertices.reserveCapacity(nv)
            func f(_ o: Int) -> Float { Float(bitPattern: raw.loadUnaligned(fromByteOffset: o, as: UInt32.self).littleEndian) }
            for i in 0..<nv {
                let o = 12 + i * 48
                md.vertices.append(Vertex(position: Vec4(f(o), f(o + 4), f(o + 8), f(o + 12)),
                                          normal: Vec4(f(o + 16), f(o + 20), f(o + 24), f(o + 28)),
                                          uv: Vec4(f(o + 32), f(o + 36), f(o + 40), f(o + 44))))
            }
            md.indices.reserveCapacity(ni)
            for i in 0..<ni { md.indices.append(raw.loadUnaligned(fromByteOffset: 12 + vb + i * 4, as: UInt32.self).littleEndian) }
            return md
        }
    }

    /// Bark (trunk, branches), leaf-cluster and impostor textures with mip maps; empty if any is missing.
    func loadTreeTextures() -> [MTLTexture] {
        let loader = MTKTextureLoader(device: device)
        var out: [MTLTexture] = []
        // + the far impostor atlas baked from the same tree (tools/tree/bake_impostor.py): colour (sRGB) and normals (linear)
        for (name, ext) in [("tree_small_02_trunk", "jpg"), ("tree_small_02_branches", "jpg"), ("tree_small_02_leaves", "png"),
                            ("tree_imp_alb", "png"), ("tree_imp_nrm", "png")] {
            guard let url = Bundle.main.url(forResource: name, withExtension: ext),
                  let t = try? loader.newTexture(URL: url, options: [.SRGB: name != "tree_imp_nrm", .generateMipmaps: true,
                                                                     .textureUsage: MTLTextureUsage.shaderRead.rawValue,
                                                                     .textureStorageMode: MTLStorageMode.private.rawValue]) else {
                logOnce("treetex." + name, "tree texture \(name).\(ext) missing: no trees")
                return []
            }
            out.append(t)
        }
        return out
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
        if isSimulator || q.msaa <= 1 { return 1 }
        if pbrPipeline(samples: q.msaa) == nil {
            disable("msaa \(q.msaa)x", "PBR pipeline at \(q.msaa) samples failed; rendering without MSAA")
            return 1
        }
        return q.msaa
    }

    func rebuildTargets(drawableSize: CGSize) {
        let q = QualityLevel.levels[quality]
        let scale = min(q.renderScale / max(drawableScale, 1), 1)
        let w = Int(Float(drawableSize.width) * scale)
        let h = Int(Float(drawableSize.height) * scale)
        let msaa = effectiveMSAA(q)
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
        // MetalFX spatial upscaler: the scene is rendered at `scale` x the drawable; instead of stretching it with a
        // filter, composite at render resolution and let MetalFX reconstruct the full-resolution image (sharper edges and
        // thin structure: tower lattice, grid fins). Input is the tone-mapped sRGB LDR image, so `.perceptual`.
        spatialScaler = nil
        ldrLow = nil
        #if !targetEnvironment(simulator)
        let outW = Int(drawableSize.width), outH = Int(drawableSize.height)
        if !isSimulator, w > 0, h > 0, w < outW, h < outH, MTLFXSpatialScalerDescriptor.supportsDevice(device) {
            let d = MTLFXSpatialScalerDescriptor()
            d.inputWidth = w
            d.inputHeight = h
            d.outputWidth = outW
            d.outputHeight = outH
            d.colorTextureFormat = .rgba8Unorm
            d.outputTextureFormat = .rgba8Unorm
            d.colorProcessingMode = .perceptual
            let baseUsage: MTLTextureUsage = [.renderTarget, .shaderRead]
            if let sc = d.makeSpatialScaler(device: device),
               let lo = makeTex(.rgba8Unorm, w, h, usage: baseUsage.union(sc.colorTextureUsage)),
               let full = makeTex(.rgba8Unorm, outW, outH, usage: baseUsage.union(sc.outputTextureUsage)) {
                sc.inputContentWidth = w
                sc.inputContentHeight = h
                sc.colorTexture = lo
                sc.outputTexture = full
                ldrLow = lo
                ldr = full
                spatialScaler = sc
            } else {
                disable("metalfx", "spatial scaler could not be created; using the bicubic upscale")
            }
        }
        #endif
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
        if shadowMap?.width != q.shadowSize {
            shadowMap = makeTex(Renderer.depthFormat, q.shadowSize, q.shadowSize, usage: [.renderTarget, .shaderRead])
        }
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
        builtCartoony = GameSettings.cartoony
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.engine.ui.qualityName = QualityLevel.levels[self.quality].name
        }
    }

    func ensureEnv(_ cb: MTLCommandBuffer, altitude: Double, vacuum: Bool, time: Double, outdoor: Bool,
                   key: Vec3, keyIntensity: Float) {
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
        // the time of day moves the Sun: re-light the environment when it has moved by more than ~1°
        let sunMoved = simd_dot(Renderer.sunDirection, lastEnvSun) < 0.99985
        let changed = lastEnvAltitude < 0 || abs(altKm - lastEnvAltitude) > 0.8 || vacuum != lastEnvVacuum || outdoor != lastEnvOutdoor
            || sunMoved
        guard changed, let base = envBase, let gen = envGenPipeline, let pre = envPrefilterPipeline else { return }
        lastEnvSun = Renderer.sunDirection
        lastEnvAltitude = altKm
        lastEnvVacuum = vacuum
        lastEnvOutdoor = outdoor
        // [2]: the key light (the Sun by day, the Moon by night) that lights the ground seen in the lower hemisphere
        var envP: [Vec4] = [Vec4(Float(altKm), vacuum ? 1 : 0, Float(time), outdoor ? 2 : 1), Vec4(Renderer.sunDirection, 0),
                            Vec4(key, keyIntensity)]
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setComputePipelineState(gen)
            enc.setTexture(base, index: 0)
            enc.setBytes(&envP, length: MemoryLayout<Vec4>.stride * 3, index: 0)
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
