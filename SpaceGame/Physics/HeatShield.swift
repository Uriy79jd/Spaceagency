// HeatShield.swift — one-side heat shield tiles (2026-12-11). The player picks ONE side of the rocket (drop the
// Heat tiles item on a part, or tap it to tile the side facing the camera) and every tile-able part is tiled on that
// side automatically: tanks, nose cones, crew cabins, interstages, decouplers, and body flaps (the flap's face on that
// side). Tiles follow parts as they are added, moved or resized (Builder.refresh → Craft.applyHeatShield), line up in
// rows across joins (row phase from each part's height on the craft), add their mass, and on entry the tiled side
// takes ceramic-tile limits (~1,950 K) instead of bare stainless (~1,450 K) when it faces the flow
// (FlightSim+Heating.swift, HullSection.tiles).
//
// Frames: azimuth θ is the surface-attach angle, radial = (cos θ, 0, sin θ) (craft frame for the craft's side, part
// frame for a part's tiles; a mesh lathe angle φ = π/2 − θ).
// Foundation + simd only (physics side). Meshes: Parts/CraftTileMesh.swift.

import Foundation
import simd

/// The craft's tiled side (craft frame).
struct HeatShieldSide: Codable, Equatable {
    var azimuth: Double                 // rad: the side faces (cos a, 0, sin a)
    var arc: Double = Double.pi         // full angular width covered (rad)

    /// Arc widths offered in the inspector: 120°, 180° (Starship-like belly), 240°.
    static let arcChoices: [Double] = [2 * Double.pi / 3, Double.pi, 4 * Double.pi / 3]
    var arcDegrees: Int { Int((arc * 180 / Double.pi).rounded()) }
}

/// Tiles on one part (part frame), derived from the craft's side by Craft.applyHeatShield.
struct TileCover: Codable, Equatable {
    var azimuth: Double                 // rad, part frame: centre of the tiled arc
    var arc: Double                     // rad, full width
    var rowPhase: Double = 0            // m: the part's base height on the craft, mod 2 rows (rows line up across joins)

    /// True when the local azimuth `a` (part frame) lies inside the tiled arc.
    func covers(_ a: Double) -> Bool {
        let d: Double = atan2(sin(a - azimuth), cos(a - azimuth))
        return abs(d) <= arc / 2 + 1e-9
    }
    /// Flaps: which face carries the tiles (+1 = local +Z face, −1 = −Z face).
    var flapFace: Double { sin(azimuth) >= 0 ? 1 : -1 }
}

extension CraftPartKind {
    /// Parts the craft's tiled side covers.
    var tileable: Bool {
        switch self {
        case .tank, .noseCone, .crewCabin, .interstage, .decoupler, .flap: return true
        default: return false
        }
    }
}

extension CraftPart {
    /// Hexagonal silica tiles: ~4.5 cm at ~300 kg/m³ plus strain-isolation felt and mounting studs.
    static let tileArealMass = 16.0                 // kg per m² covered
    static let tileThickness = 0.045                // m
    /// Hex tile circumradius (m) and the row pitch it gives (1.5 a): ~0.55 m across.
    static let tileSize = 0.32
    static var tileRowPitch: Double { 1.5 * tileSize }

    /// Area the tiles cover (m²).
    var tileArea: Double {
        guard let t = tiles else { return 0 }
        let share: Double = t.arc / (2 * Double.pi)
        switch kind {
        case .flap:
            return diameter * height                                     // one face
        case .noseCone:
            let slant: Double = (height * height + radius * radius).squareRoot()
            return Double.pi * radius * slant * share
        case .tank, .crewCabin, .interstage, .decoupler:
            return 2 * Double.pi * radius * max(topY - bottomY, 0) * share
        default:
            return 0
        }
    }
    var tileMass: Double { tileArea * CraftPart.tileArealMass }
}

extension Craft {
    /// Tile every tile-able part on the craft's side (part-frame azimuth and row phase from its pose), or take the
    /// tiles off when the craft has no side or the player switched a part off. Returns true if anything changed.
    @discardableResult
    mutating func applyHeatShield(_ poses: [Int: CraftPose]) -> Bool {
        var changed = false
        let pitch2: Double = 2 * CraftPart.tileRowPitch
        for i in parts.indices {
            let p = parts[i]
            var want: TileCover? = nil
            if let hs = heatShield, p.kind.tileable, p.tiled != false, let pose = poses[p.id] {
                let side = DVec3(cos(hs.azimuth), 0, sin(hs.azimuth))
                let d: DVec3 = simd_act(pose.rotation.inverse, side)
                // round to ~0.1° so a re-layout doesn't rebuild meshes over float noise
                let az: Double = (atan2(d.z, d.x) * 573).rounded() / 573
                let base: Double = pose.point(DVec3(0, p.bottomY, 0)).y
                var ph: Double = base.truncatingRemainder(dividingBy: pitch2)
                if ph < 0 { ph += pitch2 }
                want = TileCover(azimuth: az, arc: hs.arc, rowPhase: (ph * 100).rounded() / 100)
            }
            if p.tiles != want {
                parts[i].tiles = want
                changed = true
            }
        }
        return changed
    }

    /// Craft-frame azimuth of the side of part `id` that contains the craft-frame point `at` (a flap: the face it is
    /// on). nil when the part is unknown.
    func tileSide(of id: Int, at: DVec3, poses: [Int: CraftPose]) -> Double? {
        guard let p = part(id), let pose = poses[id] else { return nil }
        let local: DVec3 = simd_act(pose.rotation.inverse, at - pose.position)
        var dirLocal: DVec3
        if p.kind == .flap {
            dirLocal = DVec3(0, 0, local.z >= 0 ? 1 : -1)
        } else if p.kind.flushMount || p.kind == .rcs {
            dirLocal = DVec3(1, 0, 0)                     // a small skin part: the side it sits on
        } else {
            dirLocal = DVec3(local.x, 0, local.z)
            if simd_length(dirLocal) < 1e-6 { dirLocal = DVec3(1, 0, 0) }
        }
        let d: DVec3 = simd_act(pose.rotation, dirLocal)
        guard abs(d.x) + abs(d.z) > 1e-6 else { return nil }
        return atan2(d.z, d.x)
    }

    /// A craft-frame azimuth in whole degrees (0–359) for toasts and the inspector.
    static func sideName(_ a: Double) -> String {
        let deg: Int = Int(((a * 180 / Double.pi).truncatingRemainder(dividingBy: 360) + 360).rounded()) % 360
        return "\(deg)°"
    }
}
