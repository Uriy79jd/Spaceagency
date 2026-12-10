// Renderer+Trees: the South-Texas scrub trees around the sites (Shaders/Trees.metal).
// Asset path (default): Poly Haven tree_small_02 (CC0) baked by Tools/TreeBake into Resources/Trees (TreeAssetData +
// ASTC KTX textures). A compute pass (encodeTreeCull, before the shadow pass) culls the tree grid into per-LOD
// instance lists + indirect draw arguments; drawAssetTrees draws 4 real-geometry LODs (wood, then alpha-tested
// leaves) with dithered cross-fades, each LOD only where its baked error is under ~1 px (screen-space error);
// drawTreeShadows adds the casters inside the sun-shadow box; the far tree shadow map (prepareTreeShadow /
// renderTreeShadowMap) covers the whole tree range so far trees keep their shadows (terrain, grass, PBR, trees read it).
// Fallback (asset missing / no ASTC): the procedural TreeMesh near + impostor far path, exactly as before.
// Depends on: Renderer stored state (treeAsset, pipelines), QualityLevel tree settings, FrameState.
import Foundation
import Metal
import simd

/// GPU side of the tree asset: mesh, textures, and the per-frame cull outputs (GPU-written, private).
final class TreeAssetGPU {
    let vertexBuffer: MTLBuffer
    let indexBuffer: MTLBuffer               // uint16
    let lods: [TreeAssetData.LOD]
    let trunkTex: MTLTexture
    let twigTex: MTLTexture
    let leafTex: MTLTexture
    let instances: MTLBuffer                 // TreeCull.listCount × listCap × TreeInstance
    let counts: MTLBuffer                    // listCount × atomic_uint
    let args: MTLBuffer                      // listCount × 2 (wood, leaves) × MTLDrawIndexedPrimitivesIndirectArguments
    var ranges: [SIMD4<UInt32>]              // per list: wood start / count, leaf start / count (indices)

    init(vertexBuffer: MTLBuffer, indexBuffer: MTLBuffer, lods: [TreeAssetData.LOD], trunkTex: MTLTexture, twigTex: MTLTexture,
         leafTex: MTLTexture, instances: MTLBuffer, counts: MTLBuffer, args: MTLBuffer) {
        self.vertexBuffer = vertexBuffer
        self.indexBuffer = indexBuffer
        self.lods = lods
        self.trunkTex = trunkTex
        self.twigTex = twigTex
        self.leafTex = leafTex
        self.instances = instances
        self.counts = counts
        self.args = args
        var r: [SIMD4<UInt32>] = []
        for l in 0..<TreeCull.listCount {
            // 0…3 view LODs, 4 near sun-box casters (~50 % mesh), 5…8 far tree-shadow casters by LOD
            let li = l < TreeCull.lodCount ? l : (l == TreeCull.lodCount ? 1 : l - TreeCull.farShadowList)
            let lod = lods[li]
            r.append(SIMD4<UInt32>(UInt32(lod.woodStart), UInt32(lod.woodCount), UInt32(lod.leafStart), UInt32(lod.leafCount)))
        }
        ranges = r
    }
}

extension Renderer {
    // MARK: loading

    /// Load the baked tree (mesh + 3 ASTC textures) and its pipelines. Any failure leaves `treeAsset` nil, which keeps
    /// the procedural fallback; the reason is logged once.
    func loadTreeAsset() {
        func fail(_ why: String) { logOnce("trees.asset", "tree asset unavailable (\(why)): procedural trees") }
        guard device.supportsFamily(.apple2) else { fail("no ASTC on this GPU"); return }
        guard let mu = Bundle.main.url(forResource: "tree_small_02", withExtension: "tmsh"),
              let mesh = TreeAssetData.load(url: mu), mesh.lods.count == TreeCull.lodCount else { fail("mesh"); return }
        guard let trunk = loadKTXTexture("tree_bark_trunk"), let twig = loadKTXTexture("tree_bark_branches"),
              let leaf = loadKTXTexture("tree_leaves") else { fail("textures"); return }
        let vLen = MemoryLayout<Vertex>.stride * mesh.vertices.count
        let iLen = MemoryLayout<UInt16>.stride * mesh.indices.count
        let instLen = MemoryLayout<TreeInstance>.stride * TreeCull.listCap * TreeCull.listCount
        guard let vb = device.makeBuffer(bytes: mesh.vertices, length: vLen, options: .storageModeShared),
              let ib = device.makeBuffer(bytes: mesh.indices, length: iLen, options: .storageModeShared),
              let inst = device.makeBuffer(length: instLen, options: .storageModePrivate),
              let cnt = device.makeBuffer(length: 4 * TreeCull.listCount, options: .storageModePrivate),
              let args = device.makeBuffer(length: TreeCull.argsStride * 2 * TreeCull.listCount, options: .storageModePrivate)
        else { fail("buffers"); return }
        treeCullResetPipeline = makeCompute("treeCullReset")
        treeCullPipeline = makeCompute("treeCullKernel")
        treeArgsPipeline = makeCompute("treeArgsKernel")
        guard treeCullResetPipeline != nil, treeCullPipeline != nil, treeArgsPipeline != nil else { fail("cull kernels"); return }
        treeAsset = TreeAssetGPU(vertexBuffer: vb, indexBuffer: ib, lods: mesh.lods, trunkTex: trunk, twigTex: twig, leafTex: leaf,
                                 instances: inst, counts: cnt, args: args)
    }

    /// A KTX 1.1 ASTC texture with its baked mip chain (Tools/TreeBake), uploaded level by level.
    func loadKTXTexture(_ name: String) -> MTLTexture? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "ktx"), let k = KTX1Image.load(url: url),
              let blk = k.astcBlock, let fmt = Renderer.astcFormat(blk.w, srgb: blk.srgb) else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: k.width, height: k.height, mipmapped: true)
        d.mipmapLevelCount = k.levels.count
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        for (i, lv) in k.levels.enumerated() {
            let w = max(k.width >> i, 1), h = max(k.height >> i, 1)
            let bw = (w + blk.w - 1) / blk.w, bh = (h + blk.h - 1) / blk.h
            guard lv.count >= bw * bh * 16 else { return nil }
            lv.withUnsafeBytes { raw in
                if let p = raw.baseAddress {
                    t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: i, withBytes: p, bytesPerRow: bw * 16)
                }
            }
        }
        return t
    }

    static func astcFormat(_ block: Int, srgb: Bool) -> MTLPixelFormat? {
        switch block {
        case 4: return srgb ? .astc_4x4_srgb : .astc_4x4_ldr
        case 5: return srgb ? .astc_5x5_srgb : .astc_5x5_ldr
        case 6: return srgb ? .astc_6x6_srgb : .astc_6x6_ldr
        case 8: return srgb ? .astc_8x8_srgb : .astc_8x8_ldr
        default: return nil
        }
    }

    // MARK: pipelines

    func treeAssetPipelines(samples: Int) -> (wood: MTLRenderPipelineState, leaf: MTLRenderPipelineState)? {
        if let p = treeAssetPSOs[samples] { return p }
        let w = makeRender("treeAssetVertex", "treeAssetWoodFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat,
                           samples: samples, vertexDesc: true)
        let l = makeRender("treeAssetVertex", "treeAssetLeafFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat,
                           samples: samples, vertexDesc: true) { d in
            d.isAlphaToCoverageEnabled = samples > 1          // sharpened-alpha coverage: anti-aliased leaf edges, no sorting
        }
        var r: (wood: MTLRenderPipelineState, leaf: MTLRenderPipelineState)? = nil
        if let w = w, let l = l { r = (w, l) }
        treeAssetPSOs[samples] = r
        return r
    }

    func treeShadowPipelines() -> (wood: MTLRenderPipelineState, leaf: MTLRenderPipelineState)? {
        if let p = treeShadowPSOs { return p }
        guard !treeShadowPSOsTried else { return nil }
        treeShadowPSOsTried = true
        let w = makeRender("treeShadowVertex", nil, colors: [], depth: Renderer.depthFormat, vertexDesc: true)
        let l = makeRender("treeShadowVertex", "treeShadowLeafFragment", colors: [], depth: Renderer.depthFormat, vertexDesc: true)
        if let w = w, let l = l { treeShadowPSOs = (w, l) }
        return treeShadowPSOs
    }

    // MARK: per frame

    /// Whether trees are drawn this frame at all (outdoors, below 2.5 km, the flat site fully faded in).
    func treesVisible(_ fs: FrameState) -> Bool {
        let camHeight: Double = fs.earthCentre != nil ? fs.cameraAltitude : fs.cameraWorld.y
        return fs.outdoor && camHeight < 2500 && fs.siteFade > 0.99
    }

    /// Asset trees: reset the counters, cull the grid into the LOD / shadow lists, write the indirect arguments.
    /// Encoded into the frame's compute pass after the nature ground lattice (serial dispatches: each sees the last).
    func encodeTreeCull(_ cenc: MTLComputeCommandEncoder, fu: inout FrameUniforms, natureG: inout NatureGround,
                        fs: FrameState, q: QualityLevel, msaa: Int) {
        treeCullActive = false
        guard let a = treeAsset, let rp = treeCullResetPipeline, let cp = treeCullPipeline, let ap = treeArgsPipeline,
              let nb = natureGroundBuffer else { return }
        let cell: Float = 16
        let camXZ = SIMD2<Float>(Float(fs.cameraWorld.x), Float(fs.cameraWorld.z))
        let c = (camXZ / cell).rounded(.toNearestOrAwayFromZero) * cell
        let n = q.treeFar
        let farEdge = Renderer.treeFarEdge(q)
        let time = Float(fs.time.truncatingRemainder(dividingBy: 1000))
        // screen-space error: a LOD's error e (m) is under 1 px beyond d = e · 0.5 · H · P11 (H render height in px)
        let pxAt1m = 0.5 * fu.screen.y * fu.proj.columns.1.y
        let e = SIMD3<Float>(a.lods[1].error, a.lods[2].error, a.lods[3].error)
        let lodPx = e * pxAt1m
        treeCullParams = TreeCullParams(grid: Vec4(c.x, c.y, cell, Float(n)),
                                        misc: Vec4(time, fs.wind.x, fs.wind.z, q.treeDensity),
                                        lodDist: Vec4(lodPx.x, lodPx.y, lodPx.z, farEdge),
                                        opts: Vec4(0.12, 1, Float(msaa), treeShadowRefresh ? 1 : 0),
                                        lodErr: Vec4(e.x, e.y, e.z, fu.treeShadow.y),
                                        lodPx: Vec4(TreeCull.maxErrorPx, 0, 0, 0))
        let one = MTLSize(width: 1, height: 1, depth: 1)
        let eight = MTLSize(width: 8, height: 1, depth: 1)
        cenc.setComputePipelineState(rp)
        cenc.setBuffer(a.counts, offset: 0, index: 0)
        cenc.dispatchThreadgroups(one, threadsPerThreadgroup: eight)
        cenc.setComputePipelineState(cp)
        cenc.setBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        cenc.setBytes(&treeCullParams, length: MemoryLayout<TreeCullParams>.stride, index: 1)
        cenc.setBuffer(nb, offset: 0, index: 2)
        cenc.setBytes(&natureG, length: MemoryLayout<NatureGround>.stride, index: 3)
        cenc.setBuffer(a.counts, offset: 0, index: 4)
        cenc.setBuffer(a.instances, offset: 0, index: 5)
        let cells = n * n
        cenc.dispatchThreadgroups(MTLSize(width: (cells + 63) / 64, height: 1, depth: 1),
                                  threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
        cenc.setComputePipelineState(ap)
        cenc.setBuffer(a.counts, offset: 0, index: 0)
        cenc.setBuffer(a.args, offset: 0, index: 1)
        a.ranges.withUnsafeBytes { raw in
            if let p = raw.baseAddress { cenc.setBytes(p, length: raw.count, index: 2) }
        }
        cenc.dispatchThreadgroups(one, threadsPerThreadgroup: eight)
        treeCullActive = true
    }

    /// Main pass: wood for LOD 0…3, then the alpha-tested leaves for LOD 0…3, all instanced + indirect.
    /// Returns false when the asset path cannot draw (the caller then draws the procedural trees).
    func drawAssetTrees(_ enc: MTLRenderCommandEncoder, fu: inout FrameUniforms, msaa: Int, shadowMap: MTLTexture) -> Bool {
        guard treeCullActive, let a = treeAsset, let pso = treeAssetPipelines(samples: msaa) else { return false }
        let listBytes = MemoryLayout<TreeInstance>.stride * TreeCull.listCap
        enc.setCullMode(.none)
        enc.setVertexBuffer(a.vertexBuffer, offset: 0, index: 0)
        enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setVertexBytes(&treeCullParams, length: MemoryLayout<TreeCullParams>.stride, index: 3)
        enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&treeCullParams, length: MemoryLayout<TreeCullParams>.stride, index: 3)
        enc.setFragmentTexture(shadowMap, index: 0)
        enc.setFragmentTexture(envSpec, index: 1)
        for leaves in [false, true] {
            enc.setRenderPipelineState(leaves ? pso.leaf : pso.wood)
            enc.setFragmentTexture(leaves ? a.leafTex : a.trunkTex, index: 2)
            enc.setFragmentTexture(a.twigTex, index: 3)
            for lod in 0..<TreeCull.lodCount {
                enc.setVertexBuffer(a.instances, offset: lod * listBytes, index: 2)
                enc.drawIndexedPrimitives(type: .triangle, indexType: .uint16, indexBuffer: a.indexBuffer, indexBufferOffset: 0,
                                          indirectBuffer: a.args, indirectBufferOffset: (lod * 2 + (leaves ? 1 : 0)) * TreeCull.argsStride)
            }
        }
        enc.setCullMode(.back)
        return true
    }

    /// Shadow pass: the casters inside the sun box (static pose, the shadow map is cached), leaves alpha-tested.
    func drawTreeShadows(_ enc: MTLRenderCommandEncoder, fu: inout FrameUniforms) {
        guard treeCullActive, let a = treeAsset, let pso = treeShadowPipelines() else { return }
        var lvp = fu.lightViewProj
        encodeTreeCasters(enc, a: a, pso: pso, fu: &fu, lvp: &lvp, lists: [TreeCull.lodCount])
    }

    /// Instanced + indirect caster draws of the given lists (wood depth-only, then alpha-tested leaves).
    func encodeTreeCasters(_ enc: MTLRenderCommandEncoder, a: TreeAssetGPU, pso: (wood: MTLRenderPipelineState, leaf: MTLRenderPipelineState),
                           fu: inout FrameUniforms, lvp: inout float4x4, lists: [Int]) {
        let listBytes = MemoryLayout<TreeInstance>.stride * TreeCull.listCap
        enc.setVertexBuffer(a.vertexBuffer, offset: 0, index: 0)
        enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setVertexBytes(&lvp, length: MemoryLayout<float4x4>.stride, index: 3)
        enc.setFragmentTexture(a.leafTex, index: 2)
        for leaves in [false, true] {
            enc.setRenderPipelineState(leaves ? pso.leaf : pso.wood)
            for list in lists {
                enc.setVertexBuffer(a.instances, offset: list * listBytes, index: 2)
                enc.drawIndexedPrimitives(type: .triangle, indexType: .uint16, indexBuffer: a.indexBuffer, indexBufferOffset: 0,
                                          indirectBuffer: a.args, indirectBufferOffset: (list * 2 + (leaves ? 1 : 0)) * TreeCull.argsStride)
            }
        }
    }

    // MARK: far tree shadow map

    /// Draw distance of the trees (m, horizontal): the tree grid's half width × 0.95, as before the asset.
    static func treeFarEdge(_ q: QualityLevel) -> Float { Float(q.treeFar) * 16 * 0.5 * 0.95 }

    /// Far tree shadow map: one orthographic depth map over the whole tree range, texels anchored to the world (a
    /// fixed light view, bounds snapped to whole texels), redrawn only when the camera has moved ~64 m (at most
    /// every 20 frames) since the sun and the trees' shadow pose are static. Sets fu.treeLightViewProj /
    /// fu.treeShadow and whether this frame refreshes it (the cull then fills the far-caster lists).
    func prepareTreeShadow(_ fu: inout FrameUniforms, fs: FrameState, q: QualityLevel, visible: Bool) {
        treeShadowRefresh = false
        fu.treeShadow = .zero
        guard visible, treeAsset != nil else { return }
        let far = Renderer.treeFarEdge(q)
        let size = far > 800 ? 3072 : 2048                     // ~0.5–0.65 m texels on every tier
        if treeShadowTex?.width != size {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.depthFormat, width: size, height: size, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            treeShadowTex = device.makeTexture(descriptor: d)
            treeShadowValid = false
        }
        guard treeShadowTex != nil else { return }
        let ext = far + 96                                     // the grid may move 64 m before the next redraw
        let texel = 2 * ext / Float(size)
        let L = Renderer.sunDirection
        let lv = float4x4.lookAt(eye: L * 5000, center: Vec3(0, 0, 0), up: Vec3(0, 1, 0))
        let cw = Vec4(Float(fs.cameraWorld.x), 0, Float(fs.cameraWorld.z), 1)
        let qc = lv * cw
        let snapC = (SIMD2<Float>(qc.x, qc.y) / 64).rounded(.toNearestOrAwayFromZero) * 64
        let snapT = (snapC / texel).rounded(.toNearestOrAwayFromZero) * texel
        let key = SIMD4<Float>(snapT.x, snapT.y, Float(size), ext)
        treeShadowFrames += 1
        if !treeShadowValid || (key != treeShadowKey && treeShadowFrames >= 20) {
            treeShadowKey = key
            treeShadowRefresh = true
            treeShadowFrames = 0
        }
        let k = SIMD2<Float>(treeShadowKey.x, treeShadowKey.y)
        let lp = float4x4.orthographic(left: k.x - ext, right: k.x + ext, bottom: k.y - ext, top: k.y + ext, near: 1, far: 10_000)
        fu.treeLightViewProj = lp * lv * float4x4(translation: fs.cameraWorld.float)
        fu.treeShadow = Vec4(treeShadowValid || treeShadowRefresh ? 1 : 0, texel, 1 / Float(size), 0)
    }

    /// Redraw the far tree shadow map from this frame's far-caster lists (after the cull, before the main pass).
    func renderTreeShadowMap(_ cb: MTLCommandBuffer, fu: inout FrameUniforms) {
        guard treeShadowRefresh else { return }
        guard treeCullActive, let a = treeAsset, let tex = treeShadowTex, let pso = treeShadowPipelines() else {
            if !treeShadowValid { fu.treeShadow.x = 0 }        // never read a map that was not drawn
            return
        }
        let rp = MTLRenderPassDescriptor()
        rp.depthAttachment.texture = tex
        rp.depthAttachment.loadAction = .clear
        rp.depthAttachment.storeAction = .store
        rp.depthAttachment.clearDepth = 1
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else {
            if !treeShadowValid { fu.treeShadow.x = 0 }
            return
        }
        enc.setDepthStencilState(depthShadow)
        enc.setFrontFacing(.counterClockwise)
        enc.setCullMode(.none)
        enc.setDepthBias(0.0, slopeScale: 1.5, clamp: 0.0)
        var lvp = fu.treeLightViewProj
        let far = TreeCull.farShadowList
        encodeTreeCasters(enc, a: a, pso: pso, fu: &fu, lvp: &lvp, lists: Array(far..<(far + TreeCull.lodCount)))
        enc.endEncoding()
        treeShadowValid = true
    }

    /// Fallback: the procedural TreeMesh near ring + impostor far ring (the pre-asset path, unchanged).
    func drawProceduralTrees(_ enc: MTLRenderCommandEncoder, fu: inout FrameUniforms, natureG: inout NatureGround, fs: FrameState,
                             q: QualityLevel, msaa: Int, shadowMap: MTLTexture) {
        guard let tm = treeMesh, let tp = treePipeline(samples: msaa), let ip = treeImpostorPipeline(samples: msaa) else { return }
        let cell: Float = 16
        let camXZ = SIMD2<Float>(Float(fs.cameraWorld.x), Float(fs.cameraWorld.z))
        let c = (camXZ / cell).rounded(.toNearestOrAwayFromZero) * cell
        let nearHalf = Float(q.treeNear) * cell * 0.5
        let farHalf = Float(q.treeFar) * cell * 0.5
        let tmisc = Vec4(Float(fs.time.truncatingRemainder(dividingBy: 1000)), fs.wind.x, fs.wind.z, q.treeDensity)
        let tlod = Vec4(nearHalf * 0.55, nearHalf * 0.85, farHalf * 0.95, 0)
        var near = TreeParams(grid: Vec4(c.x, c.y, cell, Float(q.treeNear)), misc: tmisc, lod: tlod)
        var far = TreeParams(grid: Vec4(c.x, c.y, cell, Float(q.treeFar)), misc: tmisc, lod: tlod)
        enc.setCullMode(.none)
        enc.setRenderPipelineState(tp)
        enc.setVertexBuffer(tm.vertexBuffer, offset: 0, index: 0)
        enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setVertexBytes(&near, length: MemoryLayout<TreeParams>.stride, index: 2)
        enc.setVertexBuffer(natureGroundBuffer, offset: 0, index: 3)
        enc.setVertexBytes(&natureG, length: MemoryLayout<NatureGround>.stride, index: 4)
        enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentTexture(shadowMap, index: 0)
        enc.setFragmentTexture(envSpec, index: 1)
        enc.drawIndexedPrimitives(type: .triangle, indexCount: tm.indexCount, indexType: .uint32, indexBuffer: tm.indexBuffer,
                                  indexBufferOffset: 0, instanceCount: q.treeNear * q.treeNear)
        enc.setRenderPipelineState(ip)
        enc.setVertexBytes(&far, length: MemoryLayout<TreeParams>.stride, index: 2)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: q.treeFar * q.treeFar)
        enc.setCullMode(.back)
    }
}
