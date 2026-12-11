// Renderer+SceneDraw.swift — per-frame drawing helpers called from draw(in:): temporal resolve, the shared stand
// EngineLook, drawMesh, drawScene (opaque PBR + shadow pass), drawBay (Mega Bay), drawCraft (builder / TSR craft
// parts) and the terrain uniform block.
// Depends on: FrameState (Engine/FrameState.swift), GPUMesh, EngineLook, Metal-shared uniform structs.
// Moved verbatim from Renderer.swift (organize pass); no behaviour change.

import Metal
import MetalKit
import simd
import QuartzCore

extension Renderer {

    // MARK: drawing helpers

    /// Half-res temporal resolve: `current` (this frame's jittered march) + reprojected `history` → `out`.
    /// `depth` is the full-res scene depth (used when params.p.z = 1: clouds keep off the edges of what's in front).
    @discardableResult
    func resolveTemporal(_ cb: MTLCommandBuffer, fu: inout FrameUniforms, params: inout TemporalParams,
                                 current: MTLTexture, history: MTLTexture, depth: MTLTexture, out: MTLTexture, pso: MTLRenderPipelineState) -> Bool {
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = out
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return false }
        enc.setRenderPipelineState(pso)
        enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&params, length: MemoryLayout<TemporalParams>.stride, index: 0)
        enc.setFragmentTexture(current, index: 0)
        enc.setFragmentTexture(history, index: 1)
        enc.setFragmentTexture(depth, index: 2)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        return true
    }

    /// Meshes of the engine on the test stand: the Raptor keeps its stand meshes (fixed block + gimballed engine);
    /// the others are the same meshes the builder and flight draw (CraftMesh.engine), gimballed as one unit about
    /// the mount, liners and inner walls double-sided.
    func standEngineMeshes(_ m: EngineModel) -> [(GPUMesh, Bool, Bool)] {
        if m == .raptor3 { return engineMeshes }
        if let c = standEngineMeshCache[m] { return c }
        var out: [(GPUMesh, Bool, Bool)] = []
        for part in CraftMesh.engine(m) {
            guard let g = GPUMesh(device: device, data: part.data, material: part.material, castsShadow: part.castsShadow) else { continue }
            let n = part.name.lowercased()
            out.append((g, true, n.contains("inner") || n.contains("liner")))
        }
        standEngineMeshCache[m] = out
        return out
    }

    /// Engine model on the test stand / TV-1 (EngineLook): the stand goes through the same per-model look as flight.
    func standEngineLook(_ fs: FrameState) -> (model: EngineModel, bell: EngineLook.Bell, expansion: Double) {
        let def: PartDefinition = fs.engineDef ?? EngineModel.raptor3.def
        let m: EngineModel = GameEngine.engineModel(of: def)
        return (m, EngineLook.bell(m), def.expansionRatio)
    }

    func drawMesh(_ enc: MTLRenderCommandEncoder, _ m: GPUMesh, model: float4x4, highlight: Float = 0, ghost: Bool = false,
                          wallTemp: Float = 293, materialOverride: Material? = nil, combustion: Float = 0,
                          extraZW: SIMD2<Float> = .zero, site: Bool = false, propellant: Propellant = .methalox,
                          frost: FrostDraw? = nil) {
        let mat = materialOverride ?? m.material
        var du = DrawUniforms()
        du.model = model
        du.normalMatrix = model.upperLeftNormalMatrix
        // baseColor.w: 1 + propellant code (EngineLook.propellantCode; PBR.metal kind 9 bell glow). 1 = methalox.
        du.baseColor = Vec4(mat.baseColor, 1 + EngineLook.propellantCode(propellant))
        du.params = Vec4(mat.metallic, mat.roughness, mat.kind.rawValue, highlight)
        du.emissive = Vec4(mat.emissive, wallTemp)
        // extra.x: 1 = ghost, −1 = flat-site mesh (dithered out with altitude on the round Earth, PBR.metal)
        du.extra = Vec4(ghost ? 1 : (site ? -1 : 0), combustion, extraZW.x, extraZW.y)
        enc.setVertexBuffer(m.vertexBuffer, offset: 0, index: 0)
        enc.setVertexBytes(&du, length: MemoryLayout<DrawUniforms>.stride, index: 2)
        enc.setFragmentBytes(&du, length: MemoryLayout<DrawUniforms>.stride, index: 2)
        // cryogenic frost (PBR fragment buffer 3): this draw's tanks, or the shared zeroed description (count 0)
        if let fd = frost, m.frostable {
            var fu = Renderer.frostUniforms(fd)
            enc.setFragmentBytes(&fu, length: MemoryLayout<FrostUniforms>.stride, index: 3)
        } else if let zb = frostZeroBuffer {
            enc.setFragmentBuffer(zb, offset: 0, index: 3)
        }
        enc.drawIndexedPrimitives(type: .triangle, indexCount: m.indexCount, indexType: .uint32, indexBuffer: m.indexBuffer, indexBufferOffset: 0)
    }

    /// FrostDraw (Engine value type) → the Metal-mirrored FrostUniforms.
    static func frostUniforms(_ d: FrostDraw) -> FrostUniforms {
        var u = FrostUniforms()
        u.axis = d.axis
        u.info = d.info
        func t(_ i: Int) -> FrostTank {
            guard i < d.tanks.count else { return FrostTank() }
            let e = d.tanks[i]
            return FrostTank(range: e.range, plane: e.plane, lines: e.lines, state: e.state)
        }
        u.tanks = (t(0), t(1), t(2), t(3))
        u.info.x = Float(min(d.tanks.count, FrostUniforms.maxTanks))
        return u
    }

    /// True when the box lo…hi under `model` lies wholly outside one side of the current pass's view volume
    /// (`cullMatrix`: the camera's viewProj in the main pass, the light's in the shadow pass; nil = no culling).
    /// Only the four side planes are tested (homogeneous clip space, valid behind the camera too), so nothing that
    /// can put a single pixel or shadow texel on screen is ever skipped: the picture is identical, the GPU just stops
    /// transforming the launch tower, the bay and the stand while Pot walks a kilometre away from them.
    func offScreen(_ lo: Vec3, _ hi: Vec3, _ model: float4x4, pad: Float = 0.25) -> Bool {
        guard let vp = cullMatrix else { return false }
        let m = vp * model
        let a = lo - Vec3(repeating: pad), b = hi + Vec3(repeating: pad)
        guard a.x <= b.x, a.y <= b.y, a.z <= b.z else { return false }
        var l = true, r = true, d = true, u = true
        for i in 0..<8 {
            let p = Vec4(i & 1 == 0 ? a.x : b.x, i & 2 == 0 ? a.y : b.y, i & 4 == 0 ? a.z : b.z, 1)
            let c = m * p
            if c.x >= -c.w { l = false }
            if c.x <= c.w { r = false }
            if c.y >= -c.w { d = false }
            if c.y <= c.w { u = false }
            if !(l || r || d || u) { return false }
        }
        return true
    }

    func offScreen(_ m: GPUMesh, _ model: float4x4) -> Bool { offScreen(m.boundsLo, m.boundsHi, model) }

    func drawScene(_ enc: MTLRenderCommandEncoder, fs: FrameState, shadowPass: Bool) {
        if frostZeroBuffer == nil {
            var z = FrostUniforms()
            z.info = .zero
            frostZeroBuffer = device.makeBuffer(bytes: &z, length: MemoryLayout<FrostUniforms>.stride, options: .storageModeShared)
        }
        let rel = float4x4(translation: -fs.cameraWorld.float)
        // TSR (round Earth): PlanetTerrain is the ground, so the flat .field planes are skipped and the pads / stands
        // stay on it for good (no site dither). Flat-site mode keeps the old behaviour.
        let onPlanet = fs.earthCentre != nil && terrain != nil
        let siteOn = onPlanet || (fs.siteFade > 0.001 && (!shadowPass || fs.siteFade > 0.5))
        let dither = fs.outdoor && !onPlanet
        if siteOn || !fs.outdoor {
            for m in (fs.outdoor ? siteMeshes : hangarMeshes) where (!shadowPass || m.castsShadow) {
                if onPlanet && m.material.kind == .field { continue }
                if offScreen(m, rel) { continue }
                drawMesh(enc, m, model: rel, site: dither)
            }
        }
        if fs.outdoor && siteOn {
            drawPad(enc, fs: fs, shadowPass: shadowPass, dither: dither)       // Renderer+Pad (Pad B launch complex)
            if let bay = fs.bay { drawBay(enc, bay, fs: fs, shadowPass: shadowPass, dither: dither) }
        }
        drawCraft(enc, fs: fs, shadowPass: shadowPass)
        if !fs.debrisDraws.isEmpty { drawDebris(enc, fs: fs, shadowPass: shadowPass) }
        if !fs.potParts.isEmpty { drawPot(enc, fs: fs, shadowPass: shadowPass) }        // Renderer+Pot
        if fs.moonSurface != nil { drawMoonGround(enc, fs: fs, shadowPass: shadowPass) }  // Renderer+Moon
        if !fs.looseMoonRocks.isEmpty { drawLooseMoonRocks(enc, fs: fs) }                 // Renderer+MoonRocks
        let nStackE = engine.tsrModel.engines.count
        let iStackRvac = 1 + nStackE + 2
        for (idx, model) in fs.stackDraws where idx < stackComponentMeshes.count {
            let (ms, twoSided) = stackComponentMeshes[idx]
            if twoSided && !shadowPass { enc.setCullMode(.none) }
            // engines: per-engine nozzle wall temperature + combustion → white/orange-hot bell interior (as on the
            // stand), fading with the wall after shutdown; extra.zw = liner exit / throat y (mesh-local) for kind 9
            let glow = fs.stackGlow[idx] ?? SIMD2<Float>(293, 0)
            let frost: FrostDraw? = shadowPass ? nil : fs.stackFrost[idx]
            var liner = SIMD2<Float>.zero
            if idx >= 1 && idx <= nStackE {
                liner = EngineLook.bell(.raptor3).liner          // same Raptor (and glow) as the stand / crafts
            } else if idx == iStackRvac {
                liner = EngineLook.bell(.raptor3Vac).liner
            }
            for m in ms where (!shadowPass || m.castsShadow) {
                if liner == .zero {
                    drawMesh(enc, m, model: model, frost: frost)
                } else {
                    drawMesh(enc, m, model: model, wallTemp: glow.x, combustion: glow.y, extraZW: liner)
                }
            }
            if twoSided && !shadowPass { enc.setCullMode(.back) }
        }
        if let vm = fs.vehicleModel {
            for (m, twoSided, frosted) in tv1Meshes {
                if twoSided && !shadowPass { enc.setCullMode(.none) }
                drawMesh(enc, m, model: vm, extraZW: frosted ? SIMD2<Float>(1, fs.vehicleFrost) : .zero,
                         frost: frosted && !shadowPass ? fs.vehicleFrostDraw : nil)
                if twoSided && !shadowPass { enc.setCullMode(.back) }
            }
        }
        if let fixed = fs.engineFixedModel, let gim = fs.engineGimbalModel {
            let standLook = standEngineLook(fs)
            for (m, gimballed, inner) in standEngineMeshes(standLook.model) {
                if inner && !shadowPass { enc.setCullMode(.none) }
                defer { if inner && !shadowPass { enc.setCullMode(.back) } }
                drawMesh(enc, m, model: gimballed ? gim : fixed, highlight: fs.engineHighlight, ghost: fs.engineGhost, wallTemp: fs.wallTemp,
                         combustion: Float(fs.plume.brightness) + Float(fs.plume.flash), extraZW: standLook.bell.liner,
                         propellant: standLook.model.propellant)
            }
        }
        // gimbal actuators: housing fixed to the stand, polished rod to the engine
        if let cyl = unitCylinder {
            for i in 0..<2 {
                guard let (a, b) = (i == 0 ? fs.actuator0 : fs.actuator1) else { continue }
                let d = b - a
                let len = simd_length(d)
                guard len > 0.01 else { continue }
                let dir = d / len
                let axis = simd_cross(Vec3(0, 1, 0), dir)
                let s = simd_length(axis)
                let rot = s > 1e-5 ? float4x4(rotationAxis: axis / s, angle: atan2f(s, simd_dot(Vec3(0, 1, 0), dir))) : matrix_identity_float4x4
                let housingLen: Float = 0.55
                let housing = float4x4(translation: a) * rot * float4x4(translation: Vec3(0, housingLen / 2, 0)) * float4x4(scaling: Vec3(0.05, housingLen, 0.05))
                let rod = float4x4(translation: a) * rot * float4x4(translation: Vec3(0, len / 2, 0)) * float4x4(scaling: Vec3(0.022, len, 0.022))
                drawMesh(enc, cyl, model: housing, materialOverride: .darkSteel)
                drawMesh(enc, cyl, model: rod, materialOverride: .polishedSteel)
                let eye = float4x4(translation: b) * rot * float4x4(scaling: Vec3(0.04, 0.06, 0.04))
                drawMesh(enc, cyl, model: eye, materialOverride: .darkSteel)
            }
        }
    }

    /// Mega Bay: static floor / mount / apron, unit-height walls and doors scaled to the current height, roof +
    /// cranes riding on top, a work platform every 10 m. Cutaway (building inside): no outer cladding / roof.
    private func drawBay(_ enc: MTLRenderCommandEncoder, _ bay: BayState, fs: FrameState, shadowPass: Bool, dither: Bool) {
        let base = float4x4(translation: (bay.origin - fs.cameraWorld).float)
        let H = bay.height
        let doorH = max(H - MegaBayMesh.headerHeight, 1)
        for m in bayGround where (!shadowPass || m.castsShadow) && !offScreen(m, base) { drawMesh(enc, m, model: base, site: dither) }
        let walls = base * float4x4(scaling: Vec3(1, H, 1))
        for m in bayWallsIn where (!shadowPass || m.castsShadow) && !offScreen(m, walls) { drawMesh(enc, m, model: walls, site: dither) }
        if !bay.cutaway { for m in bayWallsOut where (!shadowPass || m.castsShadow) && !offScreen(m, walls) { drawMesh(enc, m, model: walls, site: dither) } }
        if !shadowPass { enc.setCullMode(.none) }
        let doors = base * float4x4(scaling: Vec3(1, doorH, 1))
        for m in bayDoors where (!shadowPass || m.castsShadow) && !offScreen(m, doors) { drawMesh(enc, m, model: doors, site: dither) }
        if !shadowPass { enc.setCullMode(.back) }
        let top = base * float4x4(translation: Vec3(0, H, 0))
        for m in bayTopIn where (!shadowPass || m.castsShadow) && !offScreen(m, top) { drawMesh(enc, m, model: top, site: dither) }
        if !bay.cutaway { for m in bayTopOut where (!shadowPass || m.castsShadow) && !offScreen(m, top) { drawMesh(enc, m, model: top, site: dither) } }
        if !shadowPass {
            var lv: Float = 10
            while lv < H - 9 {
                let pm = base * float4x4(translation: Vec3(0, lv, 0))
                for m in bayPlatform where !offScreen(m, pm) { drawMesh(enc, m, model: pm, site: dither) }
                lv += 10
            }
        }
    }

    /// Builder parts (in the bay, or a builder craft in flight) + the weld flash rings.
    private func drawCraft(_ enc: MTLRenderCommandEncoder, fs: FrameState, shadowPass: Bool) {
        guard !fs.craftDraws.isEmpty || !fs.welds.isEmpty else { return }
        for d in fs.craftDraws {
            if shadowPass && d.ghost { continue }
            let key = CraftMesh.key(d.part, half: d.half)
            var list = craftMeshes[key]
            if list == nil {
                var built: [(GPUMesh, Bool)] = []
                for part in CraftMesh.build(d.part, half: d.half) {
                    guard let m = GPUMesh(device: device, data: part.data, material: part.material, castsShadow: part.castsShadow) else { continue }
                    m.frostable = part.name == "tankSkin" || part.name == "tankWelds"
                    m.partName = part.name
                    let twoSided = part.name.contains("Inner") || part.name.contains("Liner") || part.name.contains("fairing")
                    built.append((m, twoSided))
                }
                craftMeshes[key] = built
                list = built
            }
            craftMeshLastUse[key] = frameIndex
            let em: EngineModel = d.part.engine ?? .raptor3
            let liner: SIMD2<Float> = d.part.kind == .engine ? EngineLook.bell(em).liner : .zero
            let hl: Float = d.pulse > 0 ? 2 + d.pulse : 0
            let articulated = d.part.kind.articulated
            for (m, twoSided) in list ?? [] where !shadowPass || m.castsShadow {
                if twoSided && !shadowPass { enc.setCullMode(.none) }
                if d.part.kind == .engine {
                    drawMesh(enc, m, model: d.model, highlight: hl, ghost: d.ghost, wallTemp: d.glow.x, combustion: d.glow.y, extraZW: liner,
                             propellant: em.propellant)
                } else {
                    // deployable parts: each moving piece rides its own fold / swing / Sun-tracking transform
                    let model: float4x4 = articulated ? d.model * CraftArticulation.transform(d.part, name: m.partName, d.articulation) : d.model
                    drawMesh(enc, m, model: model, highlight: hl, ghost: d.ghost, frost: shadowPass ? nil : d.frostDraw)
                }
                if twoSided && !shadowPass { enc.setCullMode(.back) }
            }
        }
        // weld flash: a white-hot ring at the seam that cools to orange and fades (~0.45 s)
        if !shadowPass, let ring = weldRing {
            for w in fs.welds {
                let t = Float(w.age / WeldFX.life)
                let heat: Float = (1 - t) * (1 - t)
                let col: Vec3 = simd_mix(Vec3(1.0, 0.45, 0.12), Vec3(1.0, 0.92, 0.8), Vec3(repeating: heat)) * (60 * heat + 2)
                let ax = simd_normalize(w.axis.float)
                let up = Vec3(0, 1, 0)
                let c = simd_cross(up, ax)
                let sn = simd_length(c)
                let rot: float4x4 = sn > 1e-5 ? float4x4(rotationAxis: c / sn, angle: atan2f(sn, simd_dot(up, ax))) : matrix_identity_float4x4
                let r = Float(w.radius) * (1.0 + 0.04 * t) + 0.02
                let model = float4x4(translation: (w.center - fs.cameraWorld).float) * rot * float4x4(scaling: Vec3(r, 1.5, r))
                let mat = Material(baseColor: Vec3(1, 0.7, 0.4), metallic: 0, roughness: 0.5, kind: .emissive, emissive: col)
                drawMesh(enc, ring, model: model, materialOverride: mat)
            }
        }
        // evict meshes unused for ~10 s (resizing makes a new key per size)
        if !shadowPass && craftMeshes.count > 40 {
            let stale = craftMeshLastUse.filter { frameIndex - $0.value > 30 }.map { $0.key }
            for k in stale { craftMeshes[k] = nil; craftMeshLastUse[k] = nil }
        }
    }

    /// Crash debris (Renderer/DebrisMesh.swift unit meshes, scaled per piece): hot pieces glow in patches.
    private func drawDebris(_ enc: MTLRenderCommandEncoder, fs: FrameState, shadowPass: Bool) {
        for d in fs.debrisDraws {
            var entry = debrisMeshes[d.kind]
            if entry == nil {
                let (data, mat, twoSided) = DebrisMesh.build(d.kind)
                if let m = GPUMesh(device: device, data: data, material: mat, castsShadow: true) {
                    entry = (m, twoSided)
                    debrisMeshes[d.kind] = entry
                }
            }
            guard let (m, twoSided) = entry else { continue }
            if twoSided && !shadowPass { enc.setCullMode(.none) }
            drawMesh(enc, m, model: d.model, wallTemp: d.wallTemp)
            if twoSided && !shadowPass { enc.setCullMode(.back) }
        }
    }

    /// Terrain cut-outs (camera-relative, double → float): the TSR flame trench (LaunchMount: open top between the
    /// angled walls, both ends) and the TV-1 flame trench go below the pad plane, so the terrain over them is discarded
    /// and the pad meshes show their walls and floors.
    func terrainParams(fs: FrameState, earthCentre: DVec3) -> TerrainParams {
        let cam = fs.cameraWorld
        func box(_ lo: DVec3, _ hi: DVec3) -> (SIMD4<Float>, SIMD4<Float>) {
            (SIMD4<Float>((lo - cam).float, 1), SIMD4<Float>((hi - cam).float, 1))
        }
        let pth: Double = LaunchMount.trenchTopHalfWidth + 0.02, tl: Double = LaunchMount.trenchHalfLength + 0.02
        let pd: Double = -LaunchMount.trenchFloor + 1
        let pit = box(LaunchPadSite.center + DVec3(-tl, -pd, -pth), LaunchPadSite.center + DVec3(tl, 0.5, pth))
        let tc = TV1Site.trenchCenter, th = TV1Site.trenchHalf
        let tr = box(DVec3(tc.x - th.x - 0.02, tc.y - th.y - 1, tc.z - th.z - 0.02), DVec3(tc.x + th.x + 0.02, 0.5, tc.z + th.z + 0.02))
        // detail-noise origin: camera world mod 4096 m (Double), so the close-range detail stays precise anywhere
        func wrap(_ x: Double) -> Float { let m = x.truncatingRemainder(dividingBy: 4096); return Float(m < 0 ? m + 4096 : m) }
        let octaves: Float = quality <= 0 ? 3 : (quality == 1 ? 4 : 5)
        return TerrainParams(cut0Min: pit.0, cut0Max: pit.1, cut1Min: tr.0, cut1Max: tr.1,
                             earth: SIMD4<Float>((earthCentre - cam).float, Float(PlanetSurface.radius)),
                             detail: SIMD4<Float>(wrap(cam.x), wrap(cam.y), wrap(cam.z), octaves))
    }
}
