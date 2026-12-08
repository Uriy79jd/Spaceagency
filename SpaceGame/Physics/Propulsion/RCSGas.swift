// RCSGas.swift — the RCS cold-gas supply: gaseous N₂ stored at high pressure in a carbon-overwrapped pressure vessel
// (COPV, as on Starship / Falcon 9). One number set shared by the builder's RCS tank part (CraftPart.gasCapacity,
// dry mass), the TSR stack's COPVs (StackAssembly) and the flight sim (FlightSegment.n2 is the gas left in the
// stage's RCS tanks; the thrusters of a stage draw only their own stage's gas, FlightSim.rcsGas).
// Foundation only.

import Foundation

enum RCSGas {
    /// Storage pressure (Pa) and temperature (K) of the loaded COPV.
    static let pressure = 30.0e6                 // 300 bar
    static let temperature = 293.0
    /// N₂ density at 300 bar / 293 K (real gas, Z ≈ 1.13): ρ = pM / (Z R T) ≈ 305 kg/m³.
    static let density = 305.0
    /// Specific impulse of the cold-gas thrusters (s): N₂ ideal vacuum ≈ 73 s, less nozzle / plumbing losses.
    static let isp = 70.0
    /// COPV performance factor P·V / (m·g₀) in metres (carbon / Al-liner vessels ≈ 25 km) → shell mass per volume.
    static let performanceFactor = 25_000.0
    /// Dry mass of a COPV holding `volume` m³ at `pressure`: shell + boss, valve, regulator and lines.
    static func copvDryMass(volume: Double) -> Double {
        let shell: Double = pressure * volume / (9.80665 * performanceFactor)
        return shell + 8 + 6 * volume
    }
    /// Builder default: Ø1.0 m × 1.6 m (≈ 1 m³, ≈ 300 kg of N₂ — the TSR's per-stage load).
    static let defaultDiameter = 1.0
    static let defaultLength = 1.6

    /// Inner volume (m³) of a capsule COPV of outer diameter d and overall length l (hemispherical ends).
    static func capsuleVolume(diameter d: Double, length l: Double) -> Double {
        let r: Double = max(d / 2 - 0.01, 0.05)
        let barrel: Double = max(l - d, 0)
        let sphere: Double = 4.0 / 3.0 * Double.pi * r * r * r
        return Double.pi * r * r * barrel + sphere
    }
}
