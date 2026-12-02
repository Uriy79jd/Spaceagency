import simd
import Foundation

/// F9Mesh configuration taken from the TSR flight sim's dimensions (F9Assembly), so every rendered component sits
/// where its rigid body is: Ø5.8 m, booster barrel to the interstage at the sim's tank top, 6.5 m interstage, upper
/// stage / RVac / fairing / adapter at the sim's lengths. Booster engines keep the mesh's visual mount height.
enum TSRRender {
    static let config: F9Config = {
        var c = F9Config()
        c.radius = Float(F9Assembly.radius)
        c.boosterBodyHeight = Float(F9Assembly.boosterTankTop)
        c.interstageHeight = Float(F9Assembly.interstageHeight)
        c.engineRingRadius = Float(F9Assembly.ringRadius)
        c.boosterRCSHeight = 4.5
        c.s2Height = Float(F9Assembly.upperTop)
        // engines drawn at their model's real size (EngineLook): the same Raptor as the stand and the builder
        c.engineExitDiameter = Float(EngineModel.raptor3.def.exitDiameterM)
        c.rvacExitDiameter = Float(EngineModel.raptor3Vac.def.exitDiameterM)
        c.rvacHeight = Float(EngineModel.raptor3Vac.def.heightM)
        c.rvacMountY = Float(F9Assembly.upperEngineMountY)
        c.s2RCSY = Float(F9Assembly.upperTankTop + 0.9)
        c.fairingHeight = Float(F9Assembly.fairingLength)
        c.fairingCylinderHeight = Float(F9Assembly.fairingCylinder)
        c.adapterHeight = Float(F9Assembly.adapterHeight)
        c.adapterBaseRadius = 1.0
        return c
    }()
}
