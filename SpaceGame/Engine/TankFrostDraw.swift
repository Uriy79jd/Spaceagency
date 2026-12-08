// TankFrostDraw.swift — the renderer-facing frost description of one draw (FrameState.stackFrost / CraftDraw.frostDraw
// / FrameState.vehicleFrostDraw), built from the sim's tank export (TankLiquidState) and the frost model
// (TankFrostOutput). The Renderer packs it into FrostUniforms (ShaderCommon.h) for PBR.metal applyTankFrost.
// Heights `s` along the tank axis are in the owning segment's frame; `axis` maps mesh-local positions onto them.
// Depends on: TankFrost (Physics/Propulsion), MathUtil. Foundation + simd only.

import Foundation
import simd

struct FrostTankDraw: Equatable {
    var range = Vec4.zero        // wall bottom s, wall top s, strength, fill
    var plane = Vec4.zero        // liquid surface normal (mesh-local), dot(n, p) on the surface
    var lines = Vec4.zero        // frost top s, opaque top s, damp top s, damp wetness
    var state = Vec4.zero        // flaking, splash allowance, cold-wall top s, thickness
}

struct FrostDraw: Equatable {
    static let maxTanks = 4
    var axis = Vec4(0, 1, 0, 0)  // mesh-local tank axis, s offset
    var info = Vec4.zero         // count, seed, vacuum
    var tanks: [FrostTankDraw] = []

    /// Frost strength by substance: LOX / CH4 1, LH2 1.25 (heavier rime), RP-1 / solids 0; insulated (foam) skins 0.
    static func strength(_ s: TankLiquidState) -> Float {
        if s.insulated { return 0 }
        switch s.substance {
        case .lox, .ch4: return 1
        case .lh2: return 1.25
        case .rp1, .apcp: return 0
        }
    }

    /// Build the draw description of the tanks drawn by one mesh. `segToMesh` takes segment-frame points to the mesh's
    /// local space (rigid). Tanks without visible frost or damp steel are left out; nil when none is left.
    static func make(_ tanks: [(TankLiquidState, TankFrostOutput)], segToMesh: float4x4, seed: Float, vacuum: Float) -> FrostDraw? {
        let rot = simd_float3x3(SIMD3<Float>(segToMesh.columns.0.x, segToMesh.columns.0.y, segToMesh.columns.0.z),
                                SIMD3<Float>(segToMesh.columns.1.x, segToMesh.columns.1.y, segToMesh.columns.1.z),
                                SIMD3<Float>(segToMesh.columns.2.x, segToMesh.columns.2.y, segToMesh.columns.2.z))
        let t = SIMD3<Float>(segToMesh.columns.3.x, segToMesh.columns.3.y, segToMesh.columns.3.z)
        let ax: SIMD3<Float> = simd_normalize(rot * SIMD3<Float>(0, 1, 0))
        var d = FrostDraw()
        d.axis = Vec4(ax, -simd_dot(t, ax))
        for (s, o) in tanks where d.tanks.count < maxTanks {
            let str: Float = strength(s)
            let visible: Bool = o.frostTop > s.wallBottom || o.wetTop > s.wallBottom
            if str <= 0 || !visible { continue }
            let nSeg = SIMD3<Float>(Float(s.surfaceNormal.x), Float(s.surfaceNormal.y), Float(s.surfaceNormal.z))
            let n: SIMD3<Float> = simd_normalize(rot * nSeg)
            let pSeg = SIMD3<Float>(Float(s.surfacePoint.x), Float(s.surfacePoint.y), Float(s.surfacePoint.z))
            let p: SIMD3<Float> = rot * pSeg + t
            var e = FrostTankDraw()
            e.range = Vec4(Float(s.wallBottom), Float(s.wallTop), str, Float(min(max(s.fill, 0), 1)))
            e.plane = Vec4(n, simd_dot(n, p))
            e.lines = Vec4(Float(o.frostTop), Float(o.opaqueTop), Float(o.wetTop), Float(o.wetAmount))
            let splash: Float = 0.12
            e.state = Vec4(Float(o.flaking), splash, Float(o.coldTop), Float(o.thickness))
            d.tanks.append(e)
        }
        if d.tanks.isEmpty { return nil }
        d.info = Vec4(Float(d.tanks.count), seed, vacuum, 0)
        return d
    }
}
