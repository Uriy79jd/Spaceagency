// CraftPartLibrary.swift — the parts-library round (2026-12-11): grid fins, landing legs, catch pins, solar arrays,
// crew cabins, windows, satellite buses and antenna dishes. Sizes, masses, frames and templates; Craft.swift's
// switches fall through to these. Foundation + simd only (physics side).
//
// Frames (CraftPart local, as every builder part):
//   stack parts (crewCabin, satBus)  origin on the axis at the base, +Y up, nodes at 0 and height
//   flush parts (gridFin, landingLeg, catchPin, solarArray, window, antenna)
//                                    origin on the parent's skin, +X straight out, +Y along the parent's axis
//                                    (Craft.localPose puts them at parent.outerRadius, like RCS pods)
// Sizes: diameter / height mean, per part:
//   gridFin     diameter = fin width (along the hull's circumference), height = span (out from the hull)
//   landingLeg  height = leg length (stowed: up along the hull from the hinge at y = 0)
//   solarArray  diameter = wing width, height = deployed wing length
//   window      diameter = pane diameter
//   antenna     diameter = dish diameter
//   crewCabin   diameter × height of the pressurised cabin (decks every ~2.6 m)
//   satBus      diameter × height of the bus
//   flap        diameter = span (out from the hull), height = length along the hull; a plate in the radial–axial
//               plane hinged on the skin (HeatShield.swift)

import Foundation
import simd

extension CraftPartKind {
    var libraryName: String {
        switch self {
        case .gridFin: return "Grid fin"
        case .landingLeg: return "Landing leg"
        case .catchPin: return "Catch pin"
        case .solarArray: return "Solar array"
        case .crewCabin: return "Crew cabin"
        case .window: return "Window"
        case .satBus: return "Satellite bus"
        case .antenna: return "Antenna dish"
        case .flap: return "Body flap"
        default: return rawValue
        }
    }
    /// Parts that sit flush on the parent's skin (their frame starts at the skin, +X outward).
    var flushMount: Bool {
        switch self {
        case .gridFin, .landingLeg, .catchPin, .solarArray, .window, .antenna, .flap: return true
        default: return false
        }
    }
    /// Parts that move (deploy / track): drawn with CraftArticulation, driven by GameEngine.partDeploy.
    var articulated: Bool { self == .gridFin || self == .landingLeg || self == .solarArray || self == .flap }
}

extension CraftPart {
    /// Height of the equipment bay under a crew cabin's first floor; it clears the forward dome of a tank of the same
    /// width that the cabin sits on (tank domes rise 0.32 r).
    var cabinFloorBase: Float { min(1.3, Float(radius) * 0.35) }
    /// Decks of a crew cabin (one every ~2.5 m above the equipment bay, at least one).
    var cabinDecks: Int { max(1, Int((Float(height) * 0.78 - cabinFloorBase) / 2.45)) }
    /// Pressurised volume of a crew cabin (m³).
    var cabinVolume: Double { Double.pi * radius * radius * height }

    var libraryBottomY: Double {
        switch kind {
        case .gridFin: return -0.25
        case .landingLeg: return 0
        case .catchPin: return -0.35
        case .solarArray: return -0.35
        case .window, .antenna: return -radius
        default: return 0
        }
    }
    var libraryTopY: Double {
        switch kind {
        case .gridFin: return 0.25
        case .landingLeg: return height
        case .catchPin: return 0.35
        case .solarArray: return 0.35
        case .window, .antenna: return radius
        default: return height
        }
    }
    /// How far a flush part reaches out from the skin (surface attach of children, picking, extents).
    var libraryOuterRadius: Double {
        switch kind {
        case .gridFin: return height
        case .landingLeg: return 0.6
        case .catchPin: return 0.9
        case .solarArray: return 0.6
        case .window: return 0.08
        case .antenna: return 0.7 + 0.25 * diameter
        case .flap: return diameter
        default: return radius
        }
    }

    var libraryDryMass: Double {
        let r = radius
        switch kind {
        case .gridFin:
            // welded titanium lattice ~110 kg per m² of fin plus the hinge actuator
            return 110 * diameter * height + 45
        case .landingLeg:
            // carbon-overwrapped leg + crush core + pneumatic deploy: ~75 kg per metre
            return 75 * height + 90
        case .catchPin:
            return 260                                                  // forged hardpoint + roller
        case .solarArray:
            return 2.6 * diameter * height + 35                         // panels ~2.6 kg/m² + drive and hinges
        case .crewCabin:
            // pressure shell, decks and outfitting (seats, bunks, lockers, life support)
            let shell: Double = 2 * Double.pi * r * height * 28 + 2 * Double.pi * r * r * 22
            let decks: Double = Double(cabinDecks) * Double.pi * r * r * 24
            return shell + decks + 25 * cabinVolume
        case .window:
            return 40 + 180 * r * r * Double.pi                         // fused-silica panes + frame
        case .satBus:
            return 230 * Double.pi * r * r * height + 60                // avionics, wheels, batteries, structure
        case .antenna:
            return 14 * Double.pi * r * r + 25
        case .flap:
            // stainless skin over ribs ~55 kg per m² of planform, hinge fitting and electric actuator ~300 kg
            return 55 * diameter * height + 300
        default:
            return 100
        }
    }

    /// Default parts as the tray creates them.
    static func libraryTemplate(_ kind: CraftPartKind) -> CraftPart {
        switch kind {
        case .gridFin: return CraftPart(id: 0, kind: .gridFin, diameter: 1.6, height: 1.4)
        case .landingLeg: return CraftPart(id: 0, kind: .landingLeg, diameter: 0.6, height: 7.5)
        case .catchPin: return CraftPart(id: 0, kind: .catchPin, diameter: 0.6, height: 0.9)
        case .solarArray: return CraftPart(id: 0, kind: .solarArray, diameter: 2.0, height: 7.0)
        case .crewCabin: return CraftPart(id: 0, kind: .crewCabin, diameter: 5.8, height: 8.2)
        case .window: return CraftPart(id: 0, kind: .window, diameter: 0.8, height: 0.2)
        case .satBus: return CraftPart(id: 0, kind: .satBus, diameter: 1.8, height: 1.6)
        case .antenna: return CraftPart(id: 0, kind: .antenna, diameter: 1.4, height: 0.6)
        case .flap: return CraftPart(id: 0, kind: .flap, diameter: 3.0, height: 8.0)
        default: return CraftPart(id: 0, kind: kind)
        }
    }
}

// MARK: tower catch (catch pins)

/// Where a booster's catch pins sit and what the tower's arms will do with them. The pins tell the tower their height
/// (the arms close under them, wherever they are), so a booster is always caught; if the highest pins are below half
/// the booster's height the centre of mass sits above the support and the booster tips over in the arms.
struct TowerCatchPlan: Equatable {
    var pinHeights: [Double]           // above the booster's base, m (one per pin)
    var boosterHeight: Double
    var comHeight: Double              // booster centre of mass above its base (dry, as it returns)
    var catchHeight: Double { pinHeights.max() ?? 0 }
    var catchable: Bool { !pinHeights.isEmpty }
    /// Pins below half the booster: it is caught, then tips over.
    var tipsOver: Bool { catchable && catchHeight < 0.5 * boosterHeight }
    /// Lean the arms can't hold back: how far the CoM sits above the pins, as a fraction of the booster.
    var overhang: Double { max(comHeight - catchHeight, 0) / max(boosterHeight, 1) }

    static func of(pins: [Double], boosterHeight h: Double, comHeight c: Double) -> TowerCatchPlan {
        TowerCatchPlan(pinHeights: pins.sorted(), boosterHeight: h, comHeight: c)
    }

    /// Player-facing line for the builder's stats.
    var summary: String {
        guard catchable else { return "No catch pins: the tower can't catch this booster" }
        let at = String(format: "%.1f m", catchHeight)
        if tipsOver { return "Catch pins at \(at), below half the booster: it is caught, then tips over" }
        return "Catch pins at \(at): the tower catches it there"
    }
}

/// Tip-over after a catch with the pins below half the booster: an inverted pendulum about the arms' support,
/// starting from a small lean, until the booster lies against the tower (≈ 75°). Foundation only.
struct CatchTipOver {
    var angle: Double = 0.02           // rad from vertical
    var rate: Double = 0
    let pivotToCoM: Double             // m (CoM above the pins)
    var fallen: Bool { angle >= 75 * Double.pi / 180 }

    mutating func step(dt: Double, g: Double = 9.81) {
        guard !fallen else { rate = 0; return }
        let l: Double = max(pivotToCoM, 0.5)
        // point mass on a massless rod: θ'' = g / l · sin θ, light damping from the arms' friction
        let acc: Double = g / l * sin(angle) - 0.15 * rate
        rate += acc * dt
        angle = min(angle + rate * dt, 75 * Double.pi / 180)
    }
}

extension Craft {
    /// Tower-catch plan of the first stage (the booster): its catch pins' heights above its base, its height and its
    /// dry centre of mass. nil when the booster has no catch pins.
    func towerCatchPlan() -> TowerCatchPlan? {
        let poses = layout()
        guard let booster = stageGroups(poses).first else { return nil }
        var lo = Double.greatestFiniteMagnitude, hi = -Double.greatestFiniteMagnitude
        var mass = 0.0, moment = 0.0
        var pins: [Double] = []
        for id in booster {
            guard let p = part(id), let pose = poses[id] else { continue }
            let a: Double = pose.point(DVec3(0, p.bottomY, 0)).y
            let b: Double = pose.point(DVec3(0, p.topY, 0)).y
            lo = min(lo, min(a, b)); hi = max(hi, max(a, b))
            let m: Double = p.dryMass
            mass += m
            moment += m * pose.point(DVec3(0, (p.bottomY + p.topY) / 2, 0)).y
            if p.kind == .catchPin { pins.append(pose.position.y) }
        }
        guard !pins.isEmpty, hi > lo, mass > 0 else { return nil }
        return TowerCatchPlan.of(pins: pins.map { $0 - lo }, boosterHeight: hi - lo, comHeight: moment / mass - lo)
    }
}
