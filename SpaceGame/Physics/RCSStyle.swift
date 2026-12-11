import Foundation
import simd

/// The kinds of RCS thruster part (CraftPart.rcsStyle; nil = .quad, the original pod, so older saves decode unchanged).
///
/// Port layouts are in the PART'S OWN FRAME, as CraftPose places a surface part: origin on the parent's skin at the
/// attach height, +X straight out of the skin, +Y up the rocket, +Z along the skin (tangential). CraftFlight turns
/// them into sim thrusters with the part's pose, so the sim, the plumes / puffs (they read the thruster specs) and the
/// mesh (CraftPartMeshes.rcsStyled) all use the same points. Exhaust = the way the gas LEAVES (thrust is opposite).
///
/// .quad keeps its original path (StackAssembly.rcsPort, hull-curvature scarfed ports), so existing rockets fly
/// exactly as before.
enum RCSStyle: String, Codable, CaseIterable {
    /// Four-way quad block (Dragon / Apollo style): a box on the skin with up, down and two sideways nozzles. Cold gas.
    case quad
    /// Flush cold-gas ports level with the skin (Starship style): a recessed plate, five ports scarfed into the skin.
    case flush
    /// Single-nozzle linear port: one cold-gas nozzle pointing straight out of the skin (sideways push / pitch-yaw).
    case linear
    /// Small bipropellant pod: four hypergolic thrusters in a cowled pod; stronger and far more efficient than cold gas.
    case biprop

    var name: String {
        switch self {
        case .quad: return "Quad RCS block"
        case .flush: return "Flush RCS ports"
        case .linear: return "Linear RCS port"
        case .biprop: return "Biprop RCS pod"
        }
    }
    var shortName: String {
        switch self {
        case .quad: return "Quad block"
        case .flush: return "Flush ports"
        case .linear: return "Single nozzle"
        case .biprop: return "Biprop pod"
        }
    }
    var tip: String {
        switch self {
        case .quad: return "Quad RCS block: four cold-gas nozzles (up, down, both sides) on a small box. Needs an RCS tank on its stage"
        case .flush: return "Flush RCS ports: five cold-gas ports set into the skin, nothing sticks out. Needs an RCS tank on its stage"
        case .linear: return "Linear RCS port: one cold-gas nozzle pointing straight out. Use several for sideways pushes. Needs an RCS tank"
        case .biprop: return "Biprop RCS pod: four hot hypergolic thrusters, stronger and 4x more efficient than cold gas. Draws its stage's RCS tank"
        }
    }

    /// Thrust per nozzle (N).
    var force: Double {
        switch self {
        case .quad: return 2_000
        case .flush: return 1_500
        case .linear: return 900
        case .biprop: return 3_500
        }
    }
    /// Specific impulse (s): N₂ cold gas ≈ 70 s; MMH / NTO hypergolic pod thrusters ≈ 290 s. The sim draws the stage's
    /// RCS tank at force / (isp · g₀), so a biprop pod stretches the same tank about four times further.
    var isp: Double { self == .biprop ? 290 : RCSGas.isp }
    /// Dry mass (kg): body, valves, nozzles (biprop: injector heads, its small propellant lines and heater).
    var dryMass: Double {
        switch self {
        case .quad: return 95
        case .flush: return 45
        case .linear: return 14
        case .biprop: return 150
        }
    }
    /// Local extent along +Y (bottom, top) and how far it stands proud of the skin (m).
    var bottomY: Double {
        switch self {
        case .quad: return -0.45
        case .flush: return -0.34
        case .linear: return -0.14
        case .biprop: return -0.55
        }
    }
    var topY: Double { -bottomY }
    /// Radius used for picking / surface attach.
    var outerRadius: Double {
        switch self {
        case .quad: return 0.35
        case .flush: return 0.32
        case .linear: return 0.14
        case .biprop: return 0.42
        }
    }
    /// How far the body stands out of the skin (m): flush ports sit in it.
    var standOff: Double {
        switch self {
        case .quad: return 0.34
        case .flush: return 0.0
        case .linear: return 0.12
        case .biprop: return 0.46
        }
    }

    /// Nozzle ports in the part frame (see the type comment). Not used for .quad (StackAssembly.rcsPort).
    var localPorts: [(position: DVec3, exhaust: DVec3)] {
        let cant = 0.30                       // scarfed / canted out so the gas clears the skin
        switch self {
        case .quad:
            return (0..<4).map { (j: Int) -> (position: DVec3, exhaust: DVec3) in
                // the original pod's nozzles as drawn (CraftMesh.rcsPod); the sim keeps StackAssembly.rcsPort for .quad
                switch j {
                case 0: return (DVec3(0.19, 0, 0.36), simd_normalize(DVec3(0.25, 0, 1)))
                case 1: return (DVec3(0.19, 0, -0.36), simd_normalize(DVec3(0.25, 0, -1)))
                case 2: return (DVec3(0.19, 0.45, 0), simd_normalize(DVec3(0.25, 1, 0)))
                default: return (DVec3(0.19, -0.45, 0), simd_normalize(DVec3(0.25, -1, 0)))
                }
            }
        case .flush:
            // a 0.6 × 0.6 m plate: two tangential, one up, one down, and one straight out (translation)
            return [
                (DVec3(0, 0.0, 0.20), simd_normalize(DVec3(cant, 0, 1))),
                (DVec3(0, 0.0, -0.20), simd_normalize(DVec3(cant, 0, -1))),
                (DVec3(0, 0.20, 0), simd_normalize(DVec3(cant, 1, 0))),
                (DVec3(0, -0.20, 0), simd_normalize(DVec3(cant, -1, 0))),
                (DVec3(0, 0.0, 0.0), DVec3(1, 0, 0)),
            ]
        case .linear:
            return [(DVec3(standOff, 0, 0), DVec3(1, 0, 0))]
        case .biprop:
            // nozzles at the ends of a cowled pod: up, down and both sideways, canted 10° off the skin
            let c10 = 0.18
            return [
                (DVec3(0.26, 0, 0.36), simd_normalize(DVec3(c10, 0, 1))),
                (DVec3(0.26, 0, -0.36), simd_normalize(DVec3(c10, 0, -1))),
                (DVec3(0.26, 0.50, 0), simd_normalize(DVec3(c10, 1, 0))),
                (DVec3(0.26, -0.50, 0), simd_normalize(DVec3(c10, -1, 0))),
            ]
        }
    }
    var portCount: Int { self == .quad ? 4 : localPorts.count }
}

extension CraftPart {
    /// RCS thruster kind of an .rcs part (nil on older saves = the quad block).
    var rcsKind: RCSStyle { rcsStyle ?? .quad }
}
