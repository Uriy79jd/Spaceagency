import simd
import Foundation

/// StackMesh configuration taken from the TSR flight sim's dimensions (StackAssembly), so every rendered component sits
/// where its rigid body is: Ø5.8 m, booster barrel to the interstage at the sim's tank top, 6.5 m interstage, upper
/// stage / RVac / fairing / adapter at the sim's lengths. Booster engines keep the mesh's visual mount height.
enum TSRRender {
    static let config: StackMeshConfig = {
        var c = StackMeshConfig()
        c.radius = Float(StackAssembly.radius)
        c.boosterBodyHeight = Float(StackAssembly.boosterTankTop)
        c.interstageHeight = Float(StackAssembly.interstageHeight)
        c.engineRingRadius = Float(StackAssembly.ringRadius)
        c.boosterRCSHeight = 4.5
        c.s2Height = Float(StackAssembly.upperTop)
        // engines drawn at their model's real size (EngineLook): the same Raptor as the stand and the builder
        c.engineExitDiameter = Float(EngineModel.raptor3.def.exitDiameterM)
        c.rvacExitDiameter = Float(EngineModel.raptor3Vac.def.exitDiameterM)
        c.rvacHeight = Float(EngineModel.raptor3Vac.def.heightM)
        c.rvacMountY = Float(StackAssembly.upperEngineMountY)
        c.s2RCSY = Float(StackAssembly.upperTankTop + 0.9)
        c.fairingHeight = Float(StackAssembly.fairingLength)
        c.fairingCylinderHeight = Float(StackAssembly.fairingCylinder)
        c.adapterHeight = Float(StackAssembly.adapterHeight)
        c.adapterBaseRadius = 1.0
        return c
    }()
}
