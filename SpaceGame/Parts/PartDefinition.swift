import Foundation

/// Data-driven part definition, loaded from parts.json in the app bundle.
struct PartDefinition: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var category: String
    var mesh: String
    var massKg: Double
    var heightM: Double
    var exitDiameterM: Double
    var chamberPressureBar: Double
    var thrustSeaLevelN: Double
    var expansionRatio: Double
    var gamma: Double
    var cStar: Double
    var mixtureRatio: Double
    var minThrottle: Double
    var maxGimbalDeg: Double
    var gimbalRateDegS: Double
    var oxPumpRPM: Double
    var fuelPumpRPM: Double
    var pickRadius: Double
    var description: String

    static let raptor3Fallback = PartDefinition(
        id: "raptor3", name: "Raptor 3", category: "engine", mesh: "raptor3", massKg: 1525, heightM: 3.10,
        exitDiameterM: 1.33, chamberPressureBar: 350, thrustSeaLevelN: 2_745_000, expansionRatio: 34.34, gamma: 1.2,
        cStar: 1830, mixtureRatio: 3.6, minThrottle: 0.4, maxGimbalDeg: 15, gimbalRateDegS: 25,
        oxPumpRPM: 20_000, fuelPumpRPM: 30_000, pickRadius: 0.75,
        description: "Full-flow staged combustion methalox engine, sea-level nozzle.")
}

extension PartDefinition {
    /// RVac-style vacuum Raptor (Ren said "its engine": assumed a big-bell RVac). Same throat and chamber as the
    /// sea-level Raptor 3 (sized the way RaptorSim sizes it), 2.5 m exit → ε ≈ 111. c* 1904 m/s stands in for the
    /// vacuum bell's efficiency so vacuum Isp ≈ 380 s (≈ 3.03 MN). thrustSeaLevelN is only the rating RaptorSim's
    /// throat sizing needs to reproduce that throat; the engine is never run at sea level.
    static let raptor3VacFallback: PartDefinition = {
        let g = 1.2, pc = 350e5, p0 = 101_325.0
        let base = PartDefinition.raptor3Fallback
        let me = NozzleFlow.supersonicMach(areaRatio: base.expansionRatio, gamma: g)
        let r = NozzleFlow.pressureRatio(mach: me, gamma: g)
        let cfSL = NozzleFlow.momentumThrustCoefficient(peOverPc: r, gamma: g) + (r - p0 / pc) * base.expansionRatio
        let at = base.thrustSeaLevelN / (cfSL * pc)
        let de = 2.5
        let eps = (de * de * Double.pi / 4) / at
        let me2 = NozzleFlow.supersonicMach(areaRatio: eps, gamma: g)
        let r2 = NozzleFlow.pressureRatio(mach: me2, gamma: g)
        let cfSL2 = NozzleFlow.momentumThrustCoefficient(peOverPc: r2, gamma: g) + (r2 - p0 / pc) * eps
        return PartDefinition(
            id: "raptor3vac", name: "Raptor 3 Vacuum", category: "engine", mesh: "raptor3vac", massKg: 2100, heightM: 4.4,
            exitDiameterM: de, chamberPressureBar: 350, thrustSeaLevelN: cfSL2 * pc * at, expansionRatio: eps, gamma: g,
            cStar: 1904, mixtureRatio: 3.6, minThrottle: 0.4, maxGimbalDeg: 6, gimbalRateDegS: 20,
            oxPumpRPM: 20_000, fuelPumpRPM: 30_000, pickRadius: 1.3,
            description: "Vacuum Raptor with the big radiatively cooled bell (assumed RVac-style).")
    }()
}

private struct PartFile: Codable { var parts: [PartDefinition] }

final class PartCatalog {
    static let shared = PartCatalog()
    let parts: [PartDefinition]

    private init() {
        if let url = Bundle.main.url(forResource: "parts", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let file = try? JSONDecoder().decode(PartFile.self, from: data), !file.parts.isEmpty {
            parts = file.parts
        } else {
            parts = [PartDefinition.raptor3Fallback]
        }
    }

    func part(_ id: String) -> PartDefinition? { parts.first { $0.id == id } }
}

/// Procedural mesh generators keyed by `PartDefinition.mesh`.
enum PartMeshLibrary {
    static func build(_ key: String) -> [MeshPart] {
        switch key {
        case "raptor3": return RaptorMesh.build()
        default: return RaptorMesh.build()
        }
    }
}
