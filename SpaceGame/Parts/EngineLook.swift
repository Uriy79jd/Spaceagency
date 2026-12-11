import Foundation
import simd

// THE engine look (Ren 2026-12-02): an engine looks and behaves identically everywhere — test stand, TV-1, the TSR
// preset, builder crafts, flight. The only things that may change it are (a) the player's builder customisation of
// that engine, (b) its model (Raptor / Merlin / RS-25 …: geometry, bell size, thrust, Isp) and (c) its propellant.
// So every consumer keys off the EngineModel:
//   sim        EngineModel.def → RaptorSim (Physics/Craft.swift; stand, TV-1, TSR preset and crafts all read it)
//   bell glow  EngineLook.bell(model).liner + propellantCode → PBR.metal kind 9 (DrawUniforms.extra.zw, baseColor.w)
//   plume      EngineLook.bell(model) + EngineLook.propellant(model.propellant) → Renderer.plumeUniforms → Plume.metal
//   mesh       CraftMesh.engine(model) (the stand draws the same Raptor mesh at the same size)
// Tweak an engine's look here (or in the shared shaders), never per vehicle.
enum EngineLook {
    struct Bell {
        var exitRadius: Float       // drawn nozzle exit radius (m)
        var bellLength: Float       // exit plane → throat, drawn (m): where the plume starts inside the bell
        var throatRadius: Float     // drawn throat radius (m)
        var liner: SIMD2<Float>     // PBR kind-9 liner depth map: mesh-local exit y, throat-end y
    }

    /// Bell numbers of an engine model (mesh-local, origin = mount plane, hanging down −Y).
    static func bell(_ e: EngineModel) -> Bell {
        let d = e.def
        let re: Float = Float(d.exitDiameterM / 2)
        let h: Float = Float(d.heightM)
        switch e {
        case .raptor3:
            // the test-stand Raptor (RaptorMesh) scaled to the def's exit: 1.54 m bell, 0.125 m throat at 0.665 m exit
            let s: Float = re / RaptorMesh.exitRadius
            let liner = SIMD2<Float>(-RaptorMesh.height, -1.5) * s
            return Bell(exitRadius: re, bellLength: 1.54 * s, throatRadius: 0.125 * s, liner: liner)
        case .raptor3Vac:
            return Bell(exitRadius: re, bellLength: max(h - 1.55, 0.5), throatRadius: 0.2, liner: SIMD2<Float>(-h, -1.55))
        case .merlin1D:
            return generic(re, h, bellTop: -1.15, throat: 0.13)
        case .merlinVac:
            return generic(re, h, bellTop: -1.0, throat: 0.13)
        case .rs25:
            return generic(re, h, bellTop: -1.5, throat: 0.14)
        case .j2x:
            return generic(re, h, bellTop: -1.6, throat: 0.16)
        default:
            // parts-library engines: throat and throat height from their detailed design (EngineDetailMesh)
            if let ds = EngineDetailMesh.design(e) { return generic(re, h, bellTop: ds.throatY, throat: ds.rt) }
            return generic(re, h, bellTop: -h * 0.35, throat: re * 0.2)
        }
    }

    private static func generic(_ re: Float, _ h: Float, bellTop: Float, throat: Float) -> Bell {
        let liner = SIMD2<Float>(-h, bellTop)
        return Bell(exitRadius: re, bellLength: max(liner.y - liner.x, 0.4), throatRadius: throat, liner: liner)
    }

    /// Propellant weights for the shared plume shader (PlumeUniforms.prop): x kerolox, y hydrolox, z soot, w nozzle
    /// expansion ratio / 100 (reserved). Methalox = all zero = the look approved on the stand (build 187).
    static func propellant(_ p: Propellant, expansion: Double = 0) -> SIMD4<Float> {
        let eps = Float(expansion / 100)
        switch p {
        case .methalox: return SIMD4<Float>(0, 0, 0, eps)
        case .kerolox: return SIMD4<Float>(1, 0, 1, eps)
        case .hydrolox: return SIMD4<Float>(0, 1, 0, eps)
        }
    }

    /// Propellant code for the bell-glow shader (DrawUniforms.baseColor.w = 1 + code; 1 = methalox = unchanged).
    static func propellantCode(_ p: Propellant) -> Float {
        switch p {
        case .methalox: return 0
        case .kerolox: return 1
        case .hydrolox: return 2
        }
    }
}

extension EngineModel {
    /// The model a part definition belongs to (stand / TV-1 engine entity, flight engine sims); nil = not a known model.
    static func from(def: PartDefinition) -> EngineModel? {
        EngineModel.allCases.first { $0.def.id == def.id }
    }
}
