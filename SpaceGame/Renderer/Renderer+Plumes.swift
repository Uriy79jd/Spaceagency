// Renderer+Plumes.swift — exhaust + reentry effects: plume uniforms (jet layer, shock layer, ground; ShockTrain), reentry
// bow-shock plasma and hull heat glow (drawReentryHeat), plasma trail ribbons (trailIndices, drawPlasmaTrails),
// plus the matricesClose helper used by the shadow-cache test.
// Depends on: PlumeInstance / PlasmaInstance / TrailInstance (Engine/FrameState.swift), Metal-shared uniform structs.
// Moved verbatim from Renderer.swift (organize pass); no behaviour change.

import Metal
import MetalKit
import simd
import QuartzCore

extension Renderer {

    func plumeUniforms(_ fs: FrameState, _ inst: PlumeInstance, mode: Int, steps: Int) -> PlumeUniforms {
        let pl = inst.plume
        var u = PlumeUniforms()
        let re = inst.exitRadiusVisual
        let rePhys = max(inst.exitRadiusPhysical, 0.01)
        let reScale = re / rePhys
        // shock cells from the nozzle and the air (ShockTrain; same numbers as the stand panel and plume2.py)
        let train = ShockTrain.compute(exitMach: pl.exitMach, jetMach: pl.jetMach, jetRadius: pl.jetRadius,
                                       exitPressure: pl.exitPressure, ambientPressure: pl.ambientPressure,
                                       gamma: pl.gamma, re: Double(rePhys), separation: pl.separation)
        // fully expanded radius: over-expanded jets neck in below the exit radius, under-expanded ones swell
        let rjVis = Float(max(pl.jetRadius, 0.2 * Double(rePhys))) * reScale
        let gf = Float(pl.groundFactor)
        let zImp = gf > 0.02 ? Float(pl.impingementDistance) : 1e4
        let L = Float(pl.length)
        u.exitPos = Vec4(inst.exit, re)
        u.axis = Vec4(inst.axis, L)
        u.axisFar = Vec4(inst.axisFar, zImp)
        let vacF = Float(pl.vacuumness)
        // altitude look: 0 dense air (a column with shock cells) → 1 a wide fan (Pe/Pa ≳ 200, ~35 km for a sea-level
        // engine; a vacuum engine is there almost at once)
        let peRatio = pl.exitPressure / max(pl.ambientPressure, 1e-3)
        let A = Float(smoothstepd(0.3, 2.3, log10(max(peRatio, 1))))
        let Aeff = max(A, vacF)
        let sVis = Float(train.spacing) * reScale
        let dstr = Float(pl.diamondStrength) * (1 - vacF)
        u.shape = Vec4(rjVis, sVis, dstr, Float(pl.gamma))
        u.look = Vec4(vacF, Float(pl.brightness), Float(pl.afterburn), inst.copper)
        // fuel-rich running (LOX starved): orange like the rich start transient, and sooty
        let fuelRich = Float(pl.fuelRich)
        u.anim = Vec4(Float(fs.time.truncatingRemainder(dividingBy: 1000)), Float(pl.flash), Float(steps), Float(mode))
        u.ground = Vec4(inst.impingement, gf)
        let h = SIMD2<Float>(inst.axis.x, inst.axis.z)
        let hl = simd_length(h)
        let hn = hl > 1e-4 ? h / hl : SIMD2<Float>(1, 0)
        u.ground2 = Vec4(Float(pl.wallJetRadius), Float(pl.wallJetSpeed) * 0.16, fs.shockRingAge, hl)
        u.ground3 = Vec4(hn.x, hn.y, Float(fs.cameraWorld.y), max(inst.rich, 0.8 * fuelRich))
        // shock layer gain: none in vacuum; cold-gas RCS jets (prop.w < 0) have no shocks
        u.bell = Vec4(inst.bellLength, inst.throatRadius, A, inst.prop.w < 0 ? 0 : (1 - vacF))
        u.prop = inst.prop
        if fuelRich > 0.01 && inst.prop.w >= 0 { u.prop.z = max(u.prop.z, 0.85 * fuelRich) }
        u.shock = Vec4(Float(train.firstCell) * reScale, Float(train.machDiskRadius) * reScale,
                       Float(train.coreLength) * reScale, Float(pl.separation))
        let camY = Float(fs.cameraWorld.y)
        if mode == 2 {
            // shock layer: the diamonds inside the supersonic core; at start / shutdown only the cells that have
            // formed (whole cells), cut short by the pad
            let cellsAll = train.visibleCells
            let cells = max(1, Int((Double(cellsAll) * clampd(pl.formation, 0, 1)).rounded(.up)))
            let zLast = Float(train.cellStart(cells - 1)) * reScale
            let sLast = sVis * (1 - 0.06 * Float(cells - 1))
            let rBig = max(re, rjVis)
            let len = max(min(zLast + min(0.6 * sLast, 6 * rBig), zImp - 0.3), 0)
            // the shock sheets reach the jet edge (≈ 1.4 Rj in an under-expanded barrel)
            let rc = max(re, rjVis * 1.4, u.shock.y) * 1.08
            u.anim.z = Float(min(max(steps, cells * 8), 64))
            let a = inst.exit - inst.axis * 0.05
            let b = inst.exit + inst.axis * len
            u.boundsMin = Vec4(simd_min(a, b) - Vec3(repeating: rc), rc)
            u.boundsMax = Vec4(simd_max(a, b) + Vec3(repeating: rc), len)
        } else if mode == 0 {
            // column (sea level): jet edge ≤ ~1.4 Rj + the shear layer (Rj by the end of the supersonic core, then
            // 0.07 per side); thin air / vacuum: ~60 exit radii of fan whose cos^(2/(γ−1)) falls to 0.1 % by ~60°.
            // Plume.metal uses the same numbers (Lc, fan).
            let lCut: Float = L + (min(L, 60 * re) - L) * Aeff
            let reach = min(lCut, zImp + 1)
            let lCore = max(u.shock.z, 4 * re)
            var rCol: Float = max(re, rjVis) * 3.2 + 0.1 * max(reach - lCore, 0) + 0.035 * reach
            if gf > 0.02 { rCol = max(rCol, max(re, rjVis) * 3.8) }      // flattening into the plate shock
            let rFan: Float = (re + reach * 1.7) * Float(smoothstepd(0, 0.3, Double(Aeff)))
            let rmax: Float = min(max(rCol, rFan), 80)
            // more (jittered) steps through the bigger, softer volume: no step banding
            u.anim.z = Float(steps) * (1 + 0.6 * Aeff)
            let a = inst.exit - inst.axis * (inst.bellLength + 0.16)   // include the bell interior up to the throat
            let b = inst.exit + inst.axis * reach
            var lo = simd_min(a, b) - Vec3(repeating: rmax)
            let hi = simd_max(a, b) + Vec3(repeating: rmax)
            if !(fs.earthCentre != nil && fs.altitude > 5_000) {
                lo.y = max(lo.y, -camY - 4.0)      // down into the TV-1 flame trench (flat site only)
            }
            u.boundsMin = Vec4(lo, rmax)                       // w: bounding-cylinder radius around the axis
            u.boundsMax = Vec4(hi, 0)
        } else {
            let rw = max(Float(pl.wallJetRadius), 2) * 1.3
            let c = inst.impingement
            u.boundsMin = Vec4(c.x - rw, min(c.y - 0.5, -camY - 0.01), c.z - rw, 0)
            u.boundsMax = Vec4(c.x + rw, c.y + max(3.0, 0.40 * rw), c.z + rw, 0)
        }
        return u
    }

    /// Proxy box + parameters of one body's bow shock (Plasma.metal: same stand-off formulas: shock capsule shifted
    /// upstream by 0.65 δ, radius R + 0.35 δ, δ ≤ 0.28 R).
    func plasmaUniforms(_ fs: FrameState, _ p: PlasmaInstance, octaves: Int) -> PlasmaUniforms {
        var u = PlasmaUniforms()
        let I: Float = min(max(p.strength, 0), 1)
        u.a = Vec4(p.base, p.radius)
        u.b = Vec4(p.top, I)
        u.flow = Vec4(p.flow, p.speedKms)
        let R: Float = max(p.radius, 0.1)
        let shift: Vec3 = p.flow * (-0.65 * 0.28 * R)                       // upstream = −flow
        let a2: Vec3 = p.base + shift
        let b2: Vec3 = p.top + shift
        let pad = Vec3(repeating: R * 1.35 + 0.5)
        let lo: Vec3 = simd_min(simd_min(p.base, p.top), simd_min(a2, b2)) - pad
        let hi: Vec3 = simd_max(simd_max(p.base, p.top), simd_max(a2, b2)) + pad
        u.boundsMin = Vec4(lo, Float(octaves))
        u.boundsMax = Vec4(hi, Float(fs.time.truncatingRemainder(dividingBy: 1000)))
        return u
    }

    /// Per-body parameters of the hull heating pass (ReentryHeat.metal).
    private func heatUniforms(_ fs: FrameState, _ p: PlasmaInstance, octaves: Int) -> HeatUniforms {
        var u = HeatUniforms()
        let ax: Vec3 = p.top - p.base
        let L: Float = max(simd_length(ax), 0.1)
        let ua: Vec3 = ax / L
        let cw: Float = simd_dot(ua, p.flow)
        let sw: Float = sqrtf(max(1 - cw * cw, 0))
        let R: Float = max(p.radius, 0.1)
        let hAlong: Float = 0.5 * L * abs(cw) + R * sw
        let centre: Vec3 = (p.base + p.top) * 0.5
        u.flow = Vec4(p.flow, p.speedKms)
        u.centre = Vec4(centre, hAlong)
        u.heat = Vec4(min(max(p.strength, 0), 1), p.skinTemp, p.qNorm, Float(fs.time.truncatingRemainder(dividingBy: 1000)))
        u.shape = Vec4(R, L, Float(octaves), p.seed)
        u.axis = Vec4(ua, p.fluxNorm)
        u.tempLo = p.tempLo
        u.tempHi = p.tempHi
        u.profile = p.profileY
        return u
    }

    /// Reentry glow ON the vehicle: re-draws every mesh of each hot body (TSR preset components and builder-craft parts
    /// alike, mapped through FrameState.stackDrawHeat / craftDrawHeat) with the additive heat shader. Meshes come from the
    /// same caches the opaque pass just used (drawScene / drawCraft), so the glow sits exactly on the hull.
    func drawReentryHeat(_ enc: MTLRenderCommandEncoder, fs: FrameState, fu: inout FrameUniforms, samples: Int, octaves: Int) {
        guard noiseReady, let noise = noiseBaseTex, let pso = heatPipeline(samples: samples) else { return }
        let hus: [HeatUniforms] = fs.plasmas.map { heatUniforms(fs, $0, octaves: octaves) }
        enc.setRenderPipelineState(pso)
        enc.setDepthStencilState(depthLine)
        enc.setCullMode(.back)
        enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentTexture(noise, index: 0)
        var lastBody: Int = -1
        func draw(_ m: GPUMesh, _ model: float4x4, _ k: Int, _ twoSided: Bool) {
            var du = DrawUniforms()
            du.model = model
            du.normalMatrix = model.upperLeftNormalMatrix
            if k != lastBody {
                var hu: HeatUniforms = hus[k]
                enc.setFragmentBytes(&hu, length: MemoryLayout<HeatUniforms>.stride, index: 3)
                lastBody = k
            }
            if twoSided { enc.setCullMode(.none) }
            enc.setVertexBuffer(m.vertexBuffer, offset: 0, index: 0)
            enc.setVertexBytes(&du, length: MemoryLayout<DrawUniforms>.stride, index: 2)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: m.indexCount, indexType: .uint32, indexBuffer: m.indexBuffer, indexBufferOffset: 0)
            if twoSided { enc.setCullMode(.back) }
        }
        for (i, entry) in fs.stackDraws.enumerated() {
            let idx: Int = entry.0
            let k: Int = i < fs.stackDrawHeat.count ? fs.stackDrawHeat[i] : -1
            guard k >= 0, k < hus.count, idx < stackComponentMeshes.count else { continue }
            let (ms, twoSided) = stackComponentMeshes[idx]
            for m in ms { draw(m, entry.1, k, twoSided) }
        }
        for (i, d) in fs.craftDraws.enumerated() where !d.ghost {
            let k: Int = i < fs.craftDrawHeat.count ? fs.craftDrawHeat[i] : -1
            guard k >= 0, k < hus.count else { continue }
            guard let list = craftMeshes[CraftMesh.key(d.part, half: d.half)] else { continue }
            for (m, twoSided) in list {
                let model: float4x4 = d.part.kind.articulated ? d.model * CraftArticulation.transform(d.part, name: m.partName, d.articulation) : d.model
                draw(m, model, k, twoSided)
            }
        }
        enc.setCullMode(.back)
    }

    /// Decimate a trail to the tier's point budget, denser near the head (where it is brightest and most detailed).
    static func trailIndices(count n: Int, budget: Int) -> [Int] {
        if n <= budget { return Array(0..<n) }
        var out: [Int] = []
        out.reserveCapacity(budget)
        let last: Double = Double(n - 1)
        var prev = -1
        for k in 0..<budget {
            let fr: Double = Double(k) / Double(budget - 1)
            var idx = Int((pow(fr, 1.6) * last).rounded())
            idx = max(idx, prev + 1)
            if idx > n - 1 { break }
            out.append(idx)
            prev = idx
        }
        if out.last != n - 1 { out[out.count - 1] = n - 1 }
        return out
    }

    /// Plasma trail ribbons into the half-res translucent layer (Plasma.metal trailVertex / trailFragment).
    func drawPlasmaTrails(_ enc: MTLRenderCommandEncoder, fs: FrameState, fu: inout FrameUniforms, pso: MTLRenderPipelineState,
                                  budget: Int, octaves: Int) {
        guard noiseReady, let noise = noiseBaseTex else { return }
        let perTrail: Int = min(max(budget, 8), Renderer.trailMaxPoints)
        let stride: Int = MemoryLayout<TrailPoint>.stride
        let len: Int = stride * Renderer.trailMaxPoints * Renderer.trailMaxTrails
        if trailBuffers.isEmpty {
            trailBuffers = makeFrameBuffers("plasma trails", length: len, tried: &trailBuffersTried)
        }
        guard !trailBuffers.isEmpty else { return }
        let buf = trailBuffers[frameIndex % trailBuffers.count]
        let base = buf.contents().bindMemory(to: TrailPoint.self, capacity: Renderer.trailMaxPoints * Renderer.trailMaxTrails)
        enc.setRenderPipelineState(pso)
        enc.setCullMode(.none)
        enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentTexture(depth, index: 0)
        enc.setFragmentTexture(noise, index: 1)
        let time: Float = Float(fs.time.truncatingRemainder(dividingBy: 1000))
        for (t, tr) in fs.trails.prefix(Renderer.trailMaxTrails).enumerated() {
            let ids = Renderer.trailIndices(count: tr.points.count, budget: perTrail)
            if ids.count < 2 { continue }
            let slot: Int = t * Renderer.trailMaxPoints
            for (j, id) in ids.enumerated() { base[slot + j] = tr.points[id] }
            var tu = TrailUniforms()
            tu.p = Vec4(Float(ids.count), tr.speedKms, time, tr.seed)
            tu.q = Vec4(tr.ion, Float(octaves), tr.headGlow, tr.headArc)
            tu.r = Vec4(1.6, 0, 0, 0)
            enc.setVertexBuffer(buf, offset: slot * stride, index: 2)
            enc.setVertexBytes(&tu, length: MemoryLayout<TrailUniforms>.stride, index: 3)
            enc.setFragmentBytes(&tu, length: MemoryLayout<TrailUniforms>.stride, index: 3)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * ids.count)
        }
    }

    static func matricesClose(_ a: float4x4, _ b: float4x4) -> Bool {
        var d: Float = 0
        for i in 0..<4 {
            let ca = a[i], cb = b[i]
            d = max(d, simd_reduce_max(simd_abs(ca - cb)))
        }
        return d < 1e-4
    }
}
