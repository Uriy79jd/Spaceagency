// Renderer+Shadows.swift — cascaded sun shadows (top-10 #3), replacing the single ±26–70 m shadow box.
//
// One depth16Unorm 2D-array texture (`shadowMap`), 7 slices on every tier (Ren's rule: nothing far away is skimped):
//   slice 0      the SUBJECT box: the old focus box (stand, TV-1, TSR vehicle CoM ±70 m, Mega Bay), so the hero
//                shadows stay as crisp as before wherever the camera is;
//   slices 1…6   VIEW cascades along the camera depth, practical split (λ 0.97 log / uniform) from 2 m out to 8 km
//                (2.5 × the camera height when higher, ≤ 60 km): pad, tower, terrain, trees and grass to the horizon
//                haze. Far splits stay ≈ 2–5 shadow texels per screen pixel at their near edge.
// Every slice is a bounding sphere (rotation-invariant size, quantised radius) whose centre is snapped to its own
// texel grid in light space, in double-precision world coordinates: no shimmer when the camera moves or turns, and
// it stays exact far from the world origin (floating origin: the GPU only ever gets camera-relative matrices).
// Depth is REVERSED (1 = toward the sun) and cleared to 0; receivers compare greater_equal (ShaderCommon.h).
// Bias: per slice, normal offset + constant depth bias, both in units of that slice's world texel size.
// Caching: a slice re-renders only when its snapped centre, radius or the scene key (moving vehicle / engine)
// changes; on tiers with `shadowFarHalfRate` the far cascades are staggered (4th: every 2nd frame, 5th / 6th: every
// 4th frame, interleaved) — at their 0.6–9 m texels a frame or three of lag on a moving caster is invisible.
// Casters: every castsShadow scene mesh (drawScene), the pad's instanced members (culled per slice), terrain patches
// (culled per slice, view cascades only), near tree meshes and far tree impostors (alpha-tested silhouette).
// Depends on: Renderer stored state (Renderer.swift), drawScene (Renderer+SceneDraw), PlanetTerrain draw items,
// QualityLevel (ShaderTypes.swift), FrameUniforms cascade block (ShaderTypes.swift ↔ ShaderCommon.h).

import Metal
import MetalKit
import simd
import QuartzCore

/// One slice of the shadow array: where it sits and what was last rendered into it.
struct ShadowSlice {
    var centre = DVec3.zero            // world (double), snapped to the slice's texel grid in light space
    var radius: Double = 0             // bounding-sphere radius (m)
    var sceneKey = SIMD4<Float>(repeating: -1)
    var rendered = false

    var depthRange: Double { 2 * radius + Renderer.shadowCasterMargin }
}

/// What this frame's shadow pass draws (planShadows → encodeShadows).
struct ShadowPlan {
    var slices: [Int] = []             // slice indices to re-render
    var viewCount = 0                  // live view cascades
}

extension Renderer {
    static let shadowFormat = MTLPixelFormat.depth16Unorm
    /// Casters on the sun side of a slice (m): tower ≈ 150 m + a vehicle on the mount + hills beyond the slice.
    static let shadowCasterMargin: Double = 320
    static let shadowSplitLambda: Double = 0.97
    static let shadowSplitNear: Double = 2
    /// reversed-Z for an orthographic [0, 1] projection: z' = 1 − z
    static let reverseZ = float4x4(columns: (Vec4(1, 0, 0, 0), Vec4(0, 1, 0, 0), Vec4(0, 0, -1, 0), Vec4(0, 0, 1, 1)))

    /// Light basis in double precision, the same one `float4x4.lookAt(…, up: +Y)` builds: s (right), u (up), f (forward
    /// = away from the sun).
    static var lightBasis: (s: DVec3, u: DVec3) {
        let sd = Renderer.sunDirection
        let f = -DVec3(Double(sd.x), Double(sd.y), Double(sd.z))
        let s = simd_normalize(simd_cross(f, DVec3(0, 1, 0)))
        return (s, simd_cross(s, f))
    }

    // MARK: resources

    /// (Re)allocate the shadow array for a tier: 1 subject slice + the tier's view cascades, all `shadowSize`².
    func allocateShadowArray(_ q: QualityLevel) {
        let slices = 1 + min(max(q.shadowCascades, 0), FrameUniforms.shadowSlices - 1)
        if let t = shadowMap, t.width == q.shadowSize, t.arrayLength == slices { return }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.shadowFormat, width: q.shadowSize, height: q.shadowSize,
                                                         mipmapped: false)
        d.textureType = .type2DArray
        d.arrayLength = slices
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        shadowMap = device.makeTexture(descriptor: d)
        if shadowMap == nil { disable("shadows", "shadow array allocation failed") }
        shadowSlices = Array(repeating: ShadowSlice(), count: slices)
    }

    // MARK: geometry

    /// Snap a world centre to the slice's texel grid across the sun (shimmer-free while the slice follows the camera).
    static func snapped(_ c: DVec3, radius: Double, res: Int) -> DVec3 {
        let (s, u) = Renderer.lightBasis
        let texel = 2 * radius / Double(max(res, 1))
        let a = simd_dot(c, s), b = simd_dot(c, u)
        let da = (a / texel).rounded() * texel - a
        let db = (b / texel).rounded() * texel - b
        return c + s * da + u * db
    }

    /// Quantise a radius up to steps of 2^(1/8) (≈ 9 %), so small split changes never resize a slice's texels.
    static func quantisedRadius(_ r: Double) -> Double {
        let e = (log2(max(r, 0.5)) * 8).rounded(.up) / 8
        return exp2(e)
    }

    /// Light matrix of a slice for this frame's camera: camera-relative position → reversed orthographic clip.
    func sliceMatrix(_ sl: ShadowSlice, camera: DVec3) -> float4x4 {
        let cRel: Vec3 = (sl.centre - camera).float
        let r = Float(sl.radius)
        let back = Float(sl.radius + Renderer.shadowCasterMargin)
        let lv = float4x4.lookAt(eye: cRel + Renderer.sunDirection * back, center: cRel, up: Vec3(0, 1, 0))
        let lp = float4x4.orthographic(left: -r, right: r, bottom: -r, top: r, near: 0, far: Float(sl.depthRange))
        return Renderer.reverseZ * lp * lv
    }

    /// Per-slice texel info for the receivers: x world texel, y depth per metre, z normal offset, w filter radius.
    func sliceTexel(_ sl: ShadowSlice, res: Int, filterTexels: Float) -> Vec4 {
        let texel = Float(2 * sl.radius / Double(max(res, 1)))
        let perMetre = Float(1 / sl.depthRange)
        return Vec4(texel, perMetre, min(texel * 1.4, 1.5), filterTexels)
    }

    /// Bounding sphere (centre distance along the view axis, radius) of the view-frustum slice [a, b].
    static func frustumSliceSphere(near a: Double, far b: Double, tan2: Double) -> (z: Double, r: Double) {
        var zc = 0.5 * (a + b) * (1 + tan2)
        if zc > b { zc = b }
        let r = ((b - zc) * (b - zc) + b * b * tan2).squareRoot()
        return (zc, r)
    }

    /// Practical split scheme (Zhang et al.): far view distance of cascade i (1…n) between `near` and `far`.
    static func practicalSplit(_ i: Int, of n: Int, near: Double, far: Double) -> Double {
        let t = Double(i) / Double(n)
        let lg = near * pow(far / near, t)
        let un = near + (far - near) * t
        return Renderer.shadowSplitLambda * lg + (1 - Renderer.shadowSplitLambda) * un
    }

    // MARK: per frame

    /// The subject box (old single shadow map): centre (world, double) and half extent.
    func shadowSubject(_ fs: FrameState) -> (centre: DVec3, extent: Double) {
        let outdoor = fs.outdoor
        let ext = Double(fs.shadowExtent ?? (fs.shadowCenter != nil ? 26 : (outdoor ? 36 : 22)))
        if let cw = fs.shadowCenterWorld { return (cw, ext) }
        let c: Vec3 = fs.shadowCenter ?? (outdoor ? Vec3(0, 22, 0) : Vec3(0, 4, 0))
        return (DVec3(Double(c.x), Double(c.y), Double(c.z)), ext)
    }

    /// Place every slice for this frame, fill FrameUniforms' cascade block, and decide which slices re-render.
    func planShadows(fs: FrameState, proj: float4x4, sceneKey: SIMD4<Float>, fu: inout FrameUniforms) -> ShadowPlan {
        var plan = ShadowPlan()
        guard let sm = shadowMap, !shadowSlices.isEmpty else { return plan }
        let q = QualityLevel.levels[quality]
        let res = sm.width
        let cam = fs.cameraWorld
        // slice 0: the subject box
        let subj = shadowSubject(fs)
        let r0 = Renderer.quantisedRadius(subj.extent)
        var s0 = shadowSlices[0]
        let c0 = Renderer.snapped(subj.centre, radius: r0, res: res)
        if !s0.rendered || c0 != s0.centre || r0 != s0.radius || sceneKey != s0.sceneKey {
            s0.centre = c0; s0.radius = r0; s0.sceneKey = sceneKey
            plan.slices.append(0)
        }
        shadowSlices[0] = s0
        fu.setCascade(0, sliceMatrix(s0, camera: cam), sliceTexel(s0, res: res, filterTexels: 1.8))
        fu.shadowSubject = Vec4((s0.centre - cam).float, 1)
        // view cascades: full view distance; high above the ground they reach further down to it (≤ 60 km)
        let height: Double = max(fs.earthCentre != nil ? fs.cameraAltitude : fs.cameraWorld.y, 0)
        let far = min(max(Double(q.shadowDistance), height * 2.5), 60_000)
        let n = min(q.shadowCascades, shadowSlices.count - 1)
        plan.viewCount = n
        let near = max(Double(proj.columns.3.z), 0.01)          // reversed infinite: column 3 = (0, 0, near, 0)
        let tx = 1 / Double(max(proj.columns.0.x, 1e-3)), ty = 1 / Double(max(proj.columns.1.y, 1e-3))
        let tan2 = tx * tx + ty * ty
        let v = fs.view
        let fwd = simd_normalize(DVec3(Double(-v.columns.0.z), Double(-v.columns.1.z), Double(-v.columns.2.z)))
        var lo = near
        for i in 0..<n {
            let hi = Renderer.practicalSplit(i + 1, of: n, near: Renderer.shadowSplitNear, far: far)
            fu.setSplit(i, Float(hi))
            let sph = Renderer.frustumSliceSphere(near: lo, far: hi, tan2: tan2)
            let r = Renderer.quantisedRadius(sph.r)
            let c = Renderer.snapped(cam + fwd * sph.z, radius: r, res: res)
            var sl = shadowSlices[i + 1]
            // a moving subject (vehicle / engine: the scene key) only invalidates view slices its shadow can reach
            let keyReaches = Renderer.castsInto((subj.centre - cam).float, Float(subj.extent),
                                                centre: (c - cam).float, radius: Float(r))
            let keyChanged = sceneKey != sl.sceneKey && (keyReaches || !sl.rendered)
            let changed = !sl.rendered || c != sl.centre || r != sl.radius || keyChanged
            // staggered far cascades (Low / Medium): keep last frame's slice (its own matrix below) on off frames
            var offFrame = false
            if q.shadowFarHalfRate && sl.rendered && r == sl.radius {
                if i == 3 { offFrame = frameIndex % 2 != 0 }
                if i == 4 { offFrame = frameIndex % 4 != 1 }
                if i >= 5 { offFrame = frameIndex % 4 != 3 }
            }
            if changed && !offFrame {
                sl.centre = c; sl.radius = r; sl.sceneKey = sceneKey
                plan.slices.append(i + 1)
            }
            shadowSlices[i + 1] = sl
            let filt: Float = i < 2 ? 1.6 : 1.2
            fu.setCascade(i + 1, sliceMatrix(sl, camera: cam), sliceTexel(sl, res: res, filterTexels: filt))
            lo = hi
        }
        let taps: Float = q.shadowTaps > 1.5 ? 16 : (q.shadowTaps > 0.5 ? 12 : 8)
        fu.shadowMisc = Vec4(Float(n), taps, 0.12, quality == 0 ? 1 : 0)
        return plan
    }

    /// Encode the slices `plan` says changed. `fu` is this frame's uniforms (each slice gets a copy with its own light
    /// matrix in lightViewProj / viewProj). `terrainItems`: this frame's terrain patches; `trees`: (near, far) params
    /// when trees are drawn this frame.
    func encodeShadows(_ cb: MTLCommandBuffer, fs: FrameState, fu: FrameUniforms, plan: ShadowPlan,
                       terrainItems: [PlanetTerrain.DrawItem], trees: (near: TreeParams, far: TreeParams, ground: NatureGround)?) {
        guard let sm = shadowMap, let pso = shadowPipeline else { return }
        for i in plan.slices where i < shadowSlices.count {
            let sl = shadowSlices[i]
            let rp = MTLRenderPassDescriptor()
            rp.depthAttachment.texture = sm
            rp.depthAttachment.slice = i
            rp.depthAttachment.loadAction = .clear
            rp.depthAttachment.storeAction = .store
            rp.depthAttachment.clearDepth = 0                    // reversed: 0 = farthest from the sun
            guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { continue }
            var fc = fu
            let m = sliceMatrix(sl, camera: fs.cameraWorld)
            fc.lightViewProj = m
            fc.viewProj = m                                      // tree casters reuse their main-pass vertex shaders
            enc.setRenderPipelineState(pso)
            padRestorePipeline = pso                             // Renderer+Pad switches to its instanced PSO and back
            enc.setDepthStencilState(depthShadow)
            enc.setFrontFacing(.counterClockwise)
            enc.setCullMode(.none)
            enc.setDepthBias(-2, slopeScale: -1.5, clamp: -0.004)  // reversed depth: push away from the sun
            enc.setVertexBytes(&fc, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            let cRel: Vec3 = (sl.centre - fs.cameraWorld).float
            shadowCullSphere = (cRel, Float(sl.radius))
            drawScene(enc, fs: fs, shadowPass: true)
            if i > 0 { encodeTerrainCasters(enc, fs: fs, fc: &fc, items: terrainItems, centre: cRel, radius: Float(sl.radius)) }
            if let t = trees { encodeTreeCasters(enc, fc: &fc, trees: t, sliceRadius: Float(sl.radius)) }
            shadowCullSphere = nil
            enc.endEncoding()
            shadowSlices[i].rendered = true
        }
    }

    /// Whether a sphere (camera-relative centre, radius) can cast into a slice: its distance from the slice's sun-ward
    /// axis must be within the slice radius (casters anywhere along the sun ray, within the depth range).
    static func castsInto(_ p: Vec3, _ pr: Float, centre: Vec3, radius: Float) -> Bool {
        let d = p - centre
        let L = Renderer.sunDirection
        let across = d - L * simd_dot(d, L)
        return simd_length(across) <= radius + pr
    }

    private func encodeTerrainCasters(_ enc: MTLRenderCommandEncoder, fs: FrameState, fc: inout FrameUniforms,
                                      items: [PlanetTerrain.DrawItem], centre: Vec3, radius: Float) {
        guard !items.isEmpty, let ec = fs.earthCentre, let tr = terrain, let tpso = terrainShadowPipeline else { return }
        var tpar = terrainParams(fs: fs, earthCentre: ec)
        enc.setRenderPipelineState(tpso)
        enc.setVertexBytes(&fc, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&tpar, length: MemoryLayout<TerrainParams>.stride, index: 3)
        for it in items {
            let o = Vec3(it.draw.offset.x, it.draw.offset.y, it.draw.offset.z)
            if !Renderer.castsInto(o, it.bound, centre: centre, radius: radius) { continue }
            var d = it.draw
            enc.setVertexBuffer(it.buffer, offset: 0, index: 0)
            enc.setVertexBytes(&d, length: MemoryLayout<TerrainDraw>.stride, index: 2)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: tr.indexCount, indexType: .uint16,
                                      indexBuffer: tr.indexBuffer, indexBufferOffset: 0)
        }
    }

    /// Trees (procedural Trees.metal): near meshes through their own vertex shader (viewProj = the light matrix),
    /// far impostors as sun-facing alpha-tested silhouettes. Isolated here so the GLB tree branch can swap it out.
    private func encodeTreeCasters(_ enc: MTLRenderCommandEncoder, fc: inout FrameUniforms,
                                   trees: (near: TreeParams, far: TreeParams, ground: NatureGround), sliceRadius: Float) {
        guard let tm = treeMesh, let nb = natureGroundBuffer else { return }
        var near = trees.near, far = trees.far, ng = trees.ground
        if let tp = treeShadowPipeline {
            enc.setRenderPipelineState(tp)
            enc.setVertexBuffer(tm.vertexBuffer, offset: 0, index: 0)
            enc.setVertexBytes(&fc, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            enc.setVertexBytes(&near, length: MemoryLayout<TreeParams>.stride, index: 2)
            enc.setVertexBuffer(nb, offset: 0, index: 3)
            enc.setVertexBytes(&ng, length: MemoryLayout<NatureGround>.stride, index: 4)
            let n = Int(near.grid.w)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: tm.indexCount, indexType: .uint32, indexBuffer: tm.indexBuffer,
                                      indexBufferOffset: 0, instanceCount: n * n)
        }
        // impostors only matter in slices big enough to reach past the near-mesh ring
        if sliceRadius > near.lod.x, let ip = treeImpostorShadowPipeline {
            enc.setRenderPipelineState(ip)
            enc.setVertexBytes(&fc, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            enc.setVertexBytes(&far, length: MemoryLayout<TreeParams>.stride, index: 2)
            enc.setVertexBuffer(nb, offset: 0, index: 3)
            enc.setVertexBytes(&ng, length: MemoryLayout<NatureGround>.stride, index: 4)
            let n = Int(far.grid.w)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: n * n)
        }
    }

    /// Tree grid parameters for this frame (main pass and shadow casters share them).
    func treeParams(fs: FrameState, q: QualityLevel) -> (near: TreeParams, far: TreeParams) {
        let cell: Float = 16
        let camXZ = SIMD2<Float>(Float(fs.cameraWorld.x), Float(fs.cameraWorld.z))
        let c = (camXZ / cell).rounded(.toNearestOrAwayFromZero) * cell
        let nearHalf = Float(q.treeNear) * cell * 0.5
        let farHalf = Float(q.treeFar) * cell * 0.5
        let tmisc = Vec4(Float(fs.time.truncatingRemainder(dividingBy: 1000)), fs.wind.x, fs.wind.z, q.treeDensity)
        let tlod = Vec4(nearHalf * 0.55, nearHalf * 0.85, farHalf * 0.95, 0)
        let near = TreeParams(grid: Vec4(c.x, c.y, cell, Float(q.treeNear)), misc: tmisc, lod: tlod)
        let far = TreeParams(grid: Vec4(c.x, c.y, cell, Float(q.treeFar)), misc: tmisc, lod: tlod)
        return (near, far)
    }
}
