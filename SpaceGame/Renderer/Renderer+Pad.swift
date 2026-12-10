// Renderer+Pad.swift — the TSR launch pad (Pad B style, Renderer/Pad/*): GPU build of the PadAssembly (static pieces
// merged per material / mover, instanced member groups with two LODs, the tower's far impostor), the per-frame draw in
// both the shadow and the main pass (movers posed from FrameState.pad, LOD by camera distance scaled per quality
// tier, deluge wetness into the concrete / deflector materials), the instanced PBR pipelines and the Poly Haven
// concrete textures (CC0, bundled under SpaceGame/Resources/Textures; work/polyhaven/MANIFEST.md).
// Depends on: PadAssembly / LaunchPadMesh (Renderer/Pad), FrameState.pad, PadInstanceXform (ShaderTypes.swift ↔
// ShaderCommon.h), pbrVertexInstanced / shadowVertexInstanced (PBR.metal).

import Metal
import MetalKit
import simd

/// Static pad geometry merged per (material, mover).
struct PadGPUBatch {
    var mesh: GPUMesh
    var mover: PadMover
    var impostor: Bool
    var kind: MaterialKind
}

/// One instanced member group on the GPU.
struct PadGPUGroup {
    var name: String
    var lod0: GPUMesh
    var lod1: GPUMesh
    var instances: MTLBuffer
    var count: Int
    var lo: Vec3                    // pad-frame bounds (LOD distance)
    var hi: Vec3
    var lodNear: Float
    var lodFar: Float
    var castsShadow: Bool
    var wetSteel: Bool              // deflector ribs: wet sheen follows the live deluge flow
}

extension Renderer {

    // MARK: build

    func buildPad() {
        let a = LaunchPadMesh.assembly()
        padPivots = a.pivots
        struct Key: Hashable { var mat: Int; var mover: Int; var shadow: Bool; var impostor: Bool }
        var merged: [Key: MeshData] = [:]
        for p in a.pieces {
            let k = Key(mat: p.mat.rawValue, mover: p.mover.rawValue, shadow: p.castsShadow, impostor: p.name == "tower.impostor")
            merged[k, default: MeshData()].append(p.data)
        }
        padBatches = []
        for (k, d) in merged.sorted(by: { ($0.key.mat, $0.key.mover) < ($1.key.mat, $1.key.mover) }) {
            guard let mat = PadMaterial(rawValue: k.mat)?.material,
                  let m = GPUMesh(device: device, data: d, material: mat, castsShadow: k.shadow && !k.impostor) else { continue }
            padBatches.append(PadGPUBatch(mesh: m, mover: PadMover(rawValue: k.mover) ?? .none, impostor: k.impostor, kind: mat.kind))
        }
        padGroups = []
        for g in a.groups where !g.instances.isEmpty {
            let mat = g.mat.material
            guard let l0 = GPUMesh(device: device, data: g.lod0, material: mat, castsShadow: g.castsShadow),
                  let l1 = GPUMesh(device: device, data: g.lod1, material: mat, castsShadow: g.castsShadow) else { continue }
            var xs: [PadInstanceXform] = []
            xs.reserveCapacity(g.instances.count)
            var lo = Vec3(repeating: .greatestFiniteMagnitude), hi = Vec3(repeating: -.greatestFiniteMagnitude)
            for inst in g.instances {
                let nm = inst.xform.upperLeftNormalMatrix
                let len: Float = simd_length(inst.b - inst.a)
                xs.append(PadInstanceXform(model: inst.xform, n0: Vec4(nm.columns.0.x, nm.columns.0.y, nm.columns.0.z, len),
                                           n1: Vec4(nm.columns.1.x, nm.columns.1.y, nm.columns.1.z, inst.width),
                                           n2: Vec4(nm.columns.2.x, nm.columns.2.y, nm.columns.2.z, 0)))
                lo = simd_min(lo, simd_min(inst.a, inst.b) - Vec3(repeating: inst.width))
                hi = simd_max(hi, simd_max(inst.a, inst.b) + Vec3(repeating: inst.width))
            }
            if g.name.hasPrefix("deflector.ribs") {
                // ribs are pure translations of a curved pipe: bounds from the mesh, not the chord
                let (ml, mh) = g.lod0.bounds
                lo = simd_min(lo, Vec3(ml.x, ml.y, lo.z)); hi = simd_max(hi, Vec3(mh.x, mh.y, hi.z))
            }
            guard let buf = device.makeBuffer(bytes: xs, length: MemoryLayout<PadInstanceXform>.stride * xs.count, options: .storageModeShared) else { continue }
            padGroups.append(PadGPUGroup(name: g.name, lod0: l0, lod1: l1, instances: buf, count: xs.count, lo: lo, hi: hi,
                                         lodNear: g.lodNear, lodFar: g.lodFar, castsShadow: g.castsShadow,
                                         wetSteel: g.mat == .ribSteel))
        }
        padTextures = loadPadTextures()
    }

    /// Poly Haven brushed_concrete_2 (1k: diff sRGB, nor_gl / arm linear). Falls back to flat 1×1 textures.
    func loadPadTextures() -> [MTLTexture] {
        let loader = MTKTextureLoader(device: device)
        var out: [MTLTexture] = []
        let names: [(String, Bool, [UInt8])] = [("brushed_concrete_2_diff_1k", true, [140, 136, 128, 255]),
                                                ("brushed_concrete_2_nor_gl_1k", false, [128, 128, 255, 255]),
                                                ("brushed_concrete_2_arm_1k", false, [255, 210, 0, 255])]
        for (name, srgb, flat) in names {
            var tex: MTLTexture? = nil
            if let url = Bundle.main.url(forResource: name, withExtension: "jpg") {
                tex = try? loader.newTexture(URL: url, options: [.SRGB: srgb, .generateMipmaps: true,
                                                                 .textureUsage: MTLTextureUsage.shaderRead.rawValue,
                                                                 .textureStorageMode: MTLStorageMode.private.rawValue])
            }
            if tex == nil {
                logOnce("padtex." + name, "pad texture \(name).jpg missing: flat fallback")
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: srgb ? .rgba8Unorm_srgb : .rgba8Unorm, width: 1, height: 1, mipmapped: false)
                if let t = device.makeTexture(descriptor: d) {
                    var px = flat
                    t.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &px, bytesPerRow: 4)
                    tex = t
                }
            }
            if let t = tex { out.append(t) }
        }
        return out
    }

    func padInstancedPipeline(samples: Int) -> MTLRenderPipelineState? {
        let key = mainKey(samples)
        if let p = padInstancedPipelines[key] { return p }
        let p = makeRender("pbrVertexInstanced", "pbrFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples,
                           vertexDesc: true, motionTarget: builtMotion, writesMotion: true)
        padInstancedPipelines[key] = p
        return p
    }

    func padShadowPipeline() -> MTLRenderPipelineState? {
        if padInstancedShadowPipeline == nil {
            padInstancedShadowPipeline = makeRender("shadowVertexInstanced", nil, colors: [], depth: Renderer.shadowFormat, vertexDesc: true)
        }
        return padInstancedShadowPipeline
    }

    /// Bind the pad concrete textures on the main pass (PBR fragment textures 3…5).
    func bindPadTextures(_ enc: MTLRenderCommandEncoder) {
        for (i, t) in padTextures.enumerated() { enc.setFragmentTexture(t, index: 3 + i) }
    }

    // MARK: draw

    /// LOD distances scale with the quality tier (low draws less detail, sooner).
    var padLODScale: Float { quality <= 0 ? 0.55 : (quality == 1 ? 0.8 : 1.0) }

    /// Pose of a mover (pad frame) from FrameState.pad (0 = engaged, 1 = retracted / open).
    func padMoverTransform(_ m: PadMover, _ s: PadState) -> float4x4 {
        guard m != .none, let pv = padPivots[m] else { return matrix_identity_float4x4 }
        let k: Float
        let angle: Float
        switch m {
        case .chopstickEast: k = s.chopsticksOpen; angle = PadMotion.chopsticksOpen
        case .chopstickWest: k = s.chopsticksOpen; angle = -PadMotion.chopsticksOpen
        case .shipQD: k = s.shipQD; angle = PadMotion.shipQDRetract
        case .boosterQD: k = s.boosterQD; angle = PadMotion.boosterQDRetract
        case .bqdHood:
            return float4x4(translation: pv.axis * (PadMotion.hoodTravel * s.bqdHood))
        case .none: return matrix_identity_float4x4
        }
        let e: Float = k * k * (3 - 2 * k)                               // eased swing
        return float4x4(translation: pv.point) * float4x4(rotationAxis: pv.axis, angle: angle * e) * float4x4(translation: -pv.point)
    }

    func drawPad(_ enc: MTLRenderCommandEncoder, fs: FrameState, shadowPass: Bool, dither: Bool) {
        let padModel = float4x4(translation: (LaunchPadSite.center - fs.cameraWorld).float)
        let camPad: Vec3 = (fs.cameraWorld - LaunchPadSite.center).float
        let scale = padLODScale
        let tc = LaunchPadLayout.towerCenter
        let towerDist: Float = simd_length(camPad - Vec3(tc.x, 70, tc.y))
        let farTower: Bool = towerDist > LaunchTowerMesh.impostorDistance * scale
        let wet: Float = fs.pad.wetness
        let steelWet: Float = max(fs.pad.deluge, fs.pad.wetness)
        for b in padBatches {
            if shadowPass && !b.mesh.castsShadow { continue }
            if b.impostor && !farTower { continue }                      // far impostor replaces the lattice groups
            let model = b.mover == .none ? padModel : padModel * padMoverTransform(b.mover, fs.pad)
            let w: Float = b.kind == .deflectorSteel ? steelWet : wet
            drawMesh(enc, b.mesh, model: model, extraZW: SIMD2<Float>(w, 0), site: dither,
                     motionKey: b.mover == .none ? nil : MotionKey.padMover + b.mover.rawValue)
        }
        guard let restore = padRestorePipeline,
              let pso = shadowPass ? padShadowPipeline() : padInstancedPipeline(samples: builtMSAA) else { return }
        enc.setRenderPipelineState(pso)
        let nm = padModel.upperLeftNormalMatrix
        for g in padGroups {
            if shadowPass && !g.castsShadow { continue }
            if shadowPass, let cs = shadowCullSphere {
                // cascaded shadows: skip member groups that cannot reach this slice (Renderer+Shadows.castsInto)
                let t4: Vec4 = padModel.columns.3
                let mid: Vec3 = (g.lo + g.hi) * 0.5
                let gc = Vec3(t4.x + mid.x, t4.y + mid.y, t4.z + mid.z)
                let gr: Float = simd_length(g.hi - g.lo) * 0.5
                if !Renderer.castsInto(gc, gr, centre: cs.centre, radius: cs.radius) { continue }
            }
            let q: Vec3 = simd_clamp(camPad, g.lo, g.hi)
            let dist: Float = simd_length(camPad - q)
            if dist > g.lodFar * scale { continue }
            if quality <= 0 && g.lodFar < 300 && dist > g.lodNear * scale { continue }   // low tier: tiny parts only up close
            let mesh = dist < g.lodNear * scale ? g.lod0 : g.lod1
            let mat = mesh.material
            var du = DrawUniforms()
            du.model = padModel
            du.normalMatrix = nm
            du.baseColor = Vec4(mat.baseColor, 1)
            du.params = Vec4(mat.metallic, mat.roughness, mat.kind.rawValue, 0)
            du.emissive = Vec4(mat.emissive, 293)
            du.extra = Vec4(dither ? -1 : 0, 0, g.wetSteel ? steelWet : wet, 0)
            du.prevModel = padModel                         // static members: camera motion only (motion vectors)
            enc.setVertexBuffer(mesh.vertexBuffer, offset: 0, index: 0)
            enc.setVertexBuffer(g.instances, offset: 0, index: 4)
            enc.setVertexBytes(&du, length: MemoryLayout<DrawUniforms>.stride, index: 2)
            enc.setFragmentBytes(&du, length: MemoryLayout<DrawUniforms>.stride, index: 2)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32, indexBuffer: mesh.indexBuffer,
                                      indexBufferOffset: 0, instanceCount: g.count)
        }
        enc.setRenderPipelineState(restore)
    }
}
