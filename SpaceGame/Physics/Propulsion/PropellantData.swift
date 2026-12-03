// PropellantData.swift — what a tank holds: the substances (LOX, CH4, RP-1, LH2, solid APCP) with their real
// densities, boiling points and heats of vaporisation, and which pair each propellant family burns.
// The builder's `Propellant` (Craft.swift) stays the family the player picks; this maps it onto substances.
// Depends on: Propellant (Physics/Craft.swift). Foundation only.

import Foundation

/// A single propellant substance as loaded in a tank.
enum PropellantSubstance: String, Codable, CaseIterable {
    case lox, ch4, rp1, lh2, apcp

    var name: String {
        switch self {
        case .lox: return "LOX"
        case .ch4: return "CH4"
        case .rp1: return "RP-1"
        case .lh2: return "LH2"
        case .apcp: return "APCP"
        }
    }
    /// Density at the normal boiling point (kg/m³): LOX 1,141 (90.2 K), CH4 422.6 (111.7 K), LH2 70.85 (20.3 K);
    /// RP-1 810 at 288 K; APCP (ammonium perchlorate composite) 1,770 cast grain.
    var densityNBP: Double {
        switch self {
        case .lox: return 1_141
        case .ch4: return 422.6
        case .rp1: return 810
        case .lh2: return 70.85
        case .apcp: return 1_770
        }
    }
    /// Densified (subcooled / chilled) load modern launchers fly: LOX ~66 K 1,200, CH4 ~92 K 440, chilled RP-1 820.
    /// LH2 and APCP are not densified.
    var densityDensified: Double {
        switch self {
        case .lox: return 1_200
        case .ch4: return 440
        case .rp1: return 820
        case .lh2: return 70.85
        case .apcp: return 1_770
        }
    }
    /// Normal boiling point (K); 0 = not cryogenic.
    var boilingK: Double {
        switch self {
        case .lox: return 90.2
        case .ch4: return 111.7
        case .lh2: return 20.3
        case .rp1, .apcp: return 0
        }
    }
    /// Latent heat of vaporisation at the boiling point (J/kg).
    var latentHeat: Double {
        switch self {
        case .lox: return 213_000
        case .ch4: return 510_000
        case .lh2: return 446_000
        case .rp1, .apcp: return 0
        }
    }
    var cryogenic: Bool { boilingK > 0 }
    /// Heat flux into a cryogenic tank wall in flight (W/m²): bare stainless ~150, SOFI-insulated LH2 ~25
    /// (order-of-magnitude figures; boil-off is off by default, FlightPropulsionState.boilOff).
    var wallHeatFlux: Double {
        switch self {
        case .lox, .ch4: return 150
        case .lh2: return 25
        case .rp1, .apcp: return 0
        }
    }
}

/// Oxidiser or fuel side of a bipropellant feed.
enum TankRole: String, Codable {
    case oxidizer, fuel
}

extension Propellant {
    /// Oxidiser / fuel substances of a bipropellant family.
    var oxSubstance: PropellantSubstance { .lox }
    var fuelSubstance: PropellantSubstance {
        switch self {
        case .methalox: return .ch4
        case .kerolox: return .rp1
        case .hydrolox: return .lh2
        }
    }
    /// Volume split of a tank at the family mixture ratio: fraction of the volume that is oxidiser.
    var oxVolumeFraction: Double {
        let vo: Double = mixtureRatio / oxDensity
        let vf: Double = 1 / fuelDensity
        return vo / (vo + vf)
    }
}
