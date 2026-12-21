import Metal
import simd

// GPU culling of the instanced nature on Pot's planet: the near trees (scanned mesh, ~4.7 k vertices each) and the two
// grass layers used to run their whole vertex shader for every grid cell, off-screen and empty cells included, and
// only then throw the result away (millions of vertex runs a frame). Before the main pass a small kernel per draw
// (treeCullKernel, grassCullKernel) now checks each cell once, with the SAME placement code the vertex shader uses,
// and packs the cells that can show anything into a list; the draws then run indirectly over that list only.
// Nothing is thinned or shortened: a cell is left out only when the vertex shader would have drawn nothing for it.

extension Renderer {
    /// Bytes between the three indirect argument blocks in a frame's args buffer ([0] trees, [1] near grass, [2] far grass).
    static let natureArgsStride = 32

    /// Largest instance counts any quality level asks for: [0] near trees, [1] near grass, [2] far grass.
    static func natureCullCapacities() -> [Int] {
        let lv = QualityLevel.realisticLevels + QualityLevel.cartoonyLevels     // either art style
        return [lv.map { $0.treeNear * $0.treeNear }.max() ?? 0,
                lv.map { $0.grassCells * $0.grassCells }.max() ?? 0,
                lv.map { l -> Int in let f = Int(Float(l.grassCells) * 0.9); return f * f }.max() ?? 0]
    }

    /// This frame's camera-centred nature grids, shared by the cull kernels and the draws so both pick the same cells.
    struct NatureLayout {
        var grassNear = Vec4.zero       // GrassParams.grid of the dense near layer
        var grassNearBand = Vec4.zero
        var grassFar = Vec4.zero        // the sparse far layer
        var grassFarBand = Vec4.zero
        var treeNear = TreeParams()     // the near tree meshes
        var treeFar = TreeParams()      // impostors and tree ground shadows
    }

    static func natureLayout(_ fs: FrameState, _ q: QualityLevel) -> NatureLayout {
        var l = NatureLayout()
        let camXZ = SIMD2<Float>(Float(fs.cameraWorld.x), Float(fs.cameraWorld.z))
        // grass: centred ON the camera, snapped to the cell size (the patch does not move when the view turns)
        let n = q.grassCells
        let cell = q.grassCell
        let c = (camXZ / cell).rounded(.toNearestOrAwayFromZero) * cell
        let half = Float(n) * cell * 0.5
        l.grassNear = Vec4(c.x, c.y, cell, Float(n))
        l.grassNearBand = Vec4(0, 0, half * 0.55, half * 0.95)
        // the sparse far layer: 4× the cell, handing over across the near layer's outer band
        let farCell = cell * 4
        let farN = Int(Float(n) * 0.9)
        let fc = (camXZ / farCell).rounded(.toNearestOrAwayFromZero) * farCell
        let farHalf = Float(farN) * farCell * 0.5
        l.grassFar = Vec4(fc.x, fc.y, farCell, Float(farN))
        l.grassFarBand = Vec4(half * 0.55, half * 0.95, farHalf * 0.6, farHalf * 0.96)
        // trees: 16 m world cells round the camera
        let tcell: Float = 16
        let tc = (camXZ / tcell).rounded(.toNearestOrAwayFromZero) * tcell
        let nearHalf = Float(q.treeNear) * tcell * 0.5
        let treeFarHalf = Float(q.treeFar) * tcell * 0.5
        let tmisc = Vec4(Float(fs.time.truncatingRemainder(dividingBy: 1000)), fs.wind.x, fs.wind.z, q.treeDensity)
        let tlod = Vec4(nearHalf * 0.55, nearHalf * 0.85, treeFarHalf * 0.95, 0)
        l.treeNear = TreeParams(grid: Vec4(tc.x, tc.y, tcell, Float(q.treeNear)), misc: tmisc, lod: tlod)
        l.treeFar = TreeParams(grid: Vec4(tc.x, tc.y, tcell, Float(q.treeFar)), misc: tmisc, lod: tlod)
        return l
    }

    /// The instance list for draw `i` (0 trees, 1 near grass, 2 far grass); some buffer is always bound at index 5.
    func natureIds(_ i: Int) -> MTLBuffer? {
        natureCullIds.count == 3 ? natureCullIds[i] : natureGroundBuffer
    }

    /// This frame's indirect argument buffer (only valid after cullNature said it culled something this frame).
    func natureArgs() -> MTLBuffer? {
        natureCullArgs.isEmpty ? nil : natureCullArgs[frameIndex % natureCullArgs.count]
    }

    /// Runs the cull kernels for this frame (after the nature ground lattice, before the main pass). Returns which
    /// draws may use the packed lists; anything not culled is drawn the old way, in full.
    func cullNature(_ cb: MTLCommandBuffer, q: QualityLevel, layout: NatureLayout, fu: inout FrameUniforms,
                    natureG: inout NatureGround, grass: Bool, trees: Bool, tuftVerts: Int) -> (trees: Bool, grass: Bool) {
        var did = (trees: false, grass: false)
        guard grass || trees, natureCullIds.count == 3, let nb = natureGroundBuffer else { return did }
        if natureCullArgs.isEmpty {
            natureCullArgs = makeFrameBuffers("nature culling", length: Renderer.natureArgsStride * 3, tried: &natureCullArgsTried)
        }
        guard let args = natureArgs() else { return did }
        let treeCount = q.treeNear * q.treeNear
        let nearCount = q.grassCells * q.grassCells
        let farN = Int(layout.grassFar.w)
        let farCount = farN * farN
        let doTrees = trees && treeCullPipeline != nil && treeMesh != nil && treeCount > 0
            && treeCount * 4 <= natureCullIds[0].length
        let doGrass = grass && grassCullPipeline != nil && nearCount > 0 && farCount > 0
            && nearCount * 4 <= natureCullIds[1].length && farCount * 4 <= natureCullIds[2].length
        guard doTrees || doGrass, let enc = cb.makeComputeCommandEncoder() else { return did }
        enc.setBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 2)
        enc.setBuffer(nb, offset: 0, index: 4)
        enc.setBytes(&natureG, length: MemoryLayout<NatureGround>.stride, index: 5)
        let base = args.contents()

        if doTrees, let pso = treeCullPipeline, let tm = treeMesh {
            let a = MTLDrawIndexedPrimitivesIndirectArguments(indexCount: UInt32(tm.indexCount), instanceCount: 0,
                                                              indexStart: 0, baseVertex: 0, baseInstance: 0)
            base.storeBytes(of: a, toByteOffset: 0, as: MTLDrawIndexedPrimitivesIndirectArguments.self)
            // radius of the unscaled mesh round its root (the farthest corner of its bounding box)
            let lo = tm.boundsLo, hi = tm.boundsHi
            let reach = Vec3(max(abs(lo.x), abs(hi.x)), max(abs(lo.y), abs(hi.y)), max(abs(lo.z), abs(hi.z)))
            var cp = Vec4(Float(treeCount), simd_length(reach), 0, 0)
            var tparams = layout.treeNear
            enc.setComputePipelineState(pso)
            enc.setBuffer(natureCullIds[0], offset: 0, index: 0)
            enc.setBuffer(args, offset: 0, index: 1)
            enc.setBytes(&tparams, length: MemoryLayout<TreeParams>.stride, index: 3)
            enc.setBytes(&cp, length: MemoryLayout<Vec4>.stride, index: 6)
            dispatchCull(enc, pso, count: treeCount)
            did.trees = true
        }
        if doGrass, let pso = grassCullPipeline {
            let layers: [(slot: Int, grid: Vec4, band: Vec4, verts: Int, count: Int)] = [
                (1, layout.grassNear, layout.grassNearBand, tuftVerts, nearCount),
                (2, layout.grassFar, layout.grassFarBand, 25, farCount)]
            enc.setComputePipelineState(pso)
            for l in layers {
                let off = l.slot * Renderer.natureArgsStride
                let a = MTLDrawPrimitivesIndirectArguments(vertexCount: UInt32(l.verts), instanceCount: 0,
                                                           vertexStart: 0, baseInstance: 0)
                base.storeBytes(of: a, toByteOffset: off, as: MTLDrawPrimitivesIndirectArguments.self)
                var gp = GrassParams()
                gp.grid = l.grid
                gp.band = l.band
                enc.setBuffer(natureCullIds[l.slot], offset: 0, index: 0)
                enc.setBuffer(args, offset: off, index: 1)
                enc.setBytes(&gp, length: MemoryLayout<GrassParams>.stride, index: 3)
                dispatchCull(enc, pso, count: l.count)
            }
            did.grass = true
        }
        enc.endEncoding()
        return did
    }

    private func dispatchCull(_ enc: MTLComputeCommandEncoder, _ pso: MTLComputePipelineState, count: Int) {
        let w = max(pso.threadExecutionWidth, 1)
        enc.dispatchThreadgroups(MTLSize(width: (count + w - 1) / w, height: 1, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: w, height: 1, depth: 1))
    }
}
