// CraftArticulation.swift — moving pieces of deployable builder parts (grid fins, landing legs, solar arrays).
// CraftPartMeshes builds each moving piece as its own named MeshPart in a rest pose; the renderer multiplies the
// part's model matrix by `transform(part, name:, articulation)` for that piece. Pieces with other names don't move.
//
//   grid fin     "fin*"      built deployed (lattice out along +X from the hinge at the origin); stowed = folded
//                            90° up against the hull (about +Z). track = control deflection about the span axis.
//   landing leg  "leg*"      built stowed (up along the hull, hinge at the origin); deploys out and down 118°
//                "strutOut*" telescoping strut (stretches ~1.6× as the leg opens): outer tube pivots on the hull
//                            anchor and aims at the leg's knee
//                "strutIn*"  inner tube pivots on the knee and aims back at the hull anchor
//   solar array  "panel<i>"  built flat at the origin (length along X, width along Y); placed by the accordion fold
//                            (each panel hinged to the next, zig-zag in the X–Z plane), then the whole wing turns
//                            about the boom (+X) by track for Sun pointing.
//                "boom*"     turns with the wing (track)

import simd
import Foundation

/// Live state of a deployable part's moving pieces.
struct PartArticulation {
    var deploy: Float = 0          // 0 stowed … 1 deployed
    var track: Float = 0           // solar arrays: wing angle about the boom (Sun pointing); flaps: deflection
}

enum CraftArticulation {
    // landing leg geometry (shared with CraftPartMeshes.landingLeg)
    static let legSwing: Float = 118 * .pi / 180
    static func legKnee(_ h: Float) -> Float { h * 0.55 }                // knee (strut joint) along the leg from the hinge
    static func legAnchor(_ h: Float) -> Vec3 { Vec3(0.1, h * 0.15, 0) }  // strut's hull anchor (low, near the hinge)
    static func legKneeRest(_ h: Float) -> Vec3 { Vec3(0.1, legKnee(h), 0) }
    // solar array geometry
    static let arrayRoot: Float = 0.55                                    // first hinge out from the skin (yoke length)
    static func panelCount(_ p: CraftPart) -> Int { max(2, min(10, Int((p.height / 1.3).rounded()))) }
    static func panelLength(_ p: CraftPart) -> Float { Float(p.height) / Float(panelCount(p)) }

    /// Extra transform (part frame) for the named piece of `p` at articulation `a`.
    static func transform(_ p: CraftPart, name: String, _ a: PartArticulation) -> float4x4 {
        let f = clampf(a.deploy, 0, 1)
        switch p.kind {
        case .gridFin:
            guard name.hasPrefix("fin") else { return matrix_identity_float4x4 }
            // fold: stowed fins point up along the hull; deflection about the span (X) axis once open
            let fold = float4x4(rotationAxis: Vec3(0, 0, 1), angle: (1 - smooth(f)) * .pi / 2)
            let defl = float4x4(rotationAxis: Vec3(1, 0, 0), angle: a.track * f)
            return fold * defl
        case .landingLeg:
            let h = Float(p.height)
            let swing = legSwing * smooth(f)
            let legRot = float4x4(rotationAxis: Vec3(0, 0, 1), angle: -swing)
            if name.hasPrefix("leg") { return legRot }
            // knee position after the swing, anchor fixed on the hull
            let kneeRest = legKneeRest(h)
            let k4 = legRot * Vec4(kneeRest, 1)
            let knee = Vec3(k4.x, k4.y, k4.z)
            let anchor = legAnchor(h)
            if name.hasPrefix("strutOut") {
                // built from the anchor toward the rest knee; re-aim at the moved knee
                return aim(pivot: anchor, from: kneeRest - anchor, to: knee - anchor)
            }
            if name.hasPrefix("strutIn") {
                // built from the rest knee toward the anchor; ride the knee and re-aim at the anchor
                let move = float4x4(translation: knee - kneeRest)
                return move * aim(pivot: kneeRest, from: anchor - kneeRest, to: anchor - knee)
            }
            return matrix_identity_float4x4
        case .flap:
            // body flap: plate, spine and its tiles turn about the hinge line (x 0.14, along y); track = deflection
            guard name.hasPrefix("flap") else { return matrix_identity_float4x4 }
            let pivot = Vec3(0.14, 0, 0)
            return float4x4(translation: pivot) * float4x4(rotationAxis: Vec3(0, 1, 0), angle: a.track) * float4x4(translation: -pivot)
        case .solarArray:
            let wing = float4x4(rotationAxis: Vec3(1, 0, 0), angle: a.track)
            if name.hasPrefix("boom") { return wing }
            guard name.hasPrefix("panel"), let i = Int(name.dropFirst(5)) else { return matrix_identity_float4x4 }
            let pl = panelLength(p)
            // accordion: fold angle between each panel and the boom axis (90° stowed → 0 deployed)
            let alpha = (1 - smooth(f)) * (.pi / 2 - 0.02)
            let c = cosf(alpha), s = sinf(alpha)
            let stack: Float = 0.035 * (1 - f)                    // stowed panels stack, not intersect
            func hinge(_ k: Int) -> Vec3 {
                Vec3(arrayRoot + Float(k) * (pl * c + stack), 0, k % 2 == 1 ? pl * s : 0)
            }
            let a0 = hinge(i), a1 = hinge(i + 1)
            let mid = (a0 + a1) * 0.5
            let ang: Float = i % 2 == 0 ? -alpha : alpha
            return wing * float4x4(translation: mid) * float4x4(rotationAxis: Vec3(0, 1, 0), angle: ang)
        default:
            return matrix_identity_float4x4
        }
    }

    /// Smoothstep: actuators start and stop gently.
    private static func smooth(_ x: Float) -> Float { let t = clampf(x, 0, 1); return t * t * (3 - 2 * t) }

    /// Rotation about `pivot` that turns direction `from` into `to`.
    private static func aim(pivot: Vec3, from: Vec3, to: Vec3) -> float4x4 {
        let a = simd_normalize(from), b = simd_normalize(to)
        let c = simd_cross(a, b)
        let s = simd_length(c)
        let ang = atan2f(s, simd_dot(a, b))
        guard s > 1e-6 else { return matrix_identity_float4x4 }
        return float4x4(translation: pivot) * float4x4(rotationAxis: c / s, angle: ang) * float4x4(translation: -pivot)
    }

    /// Wing angle about the boom that turns the cells (+Z face at track 0) toward the Sun; `sunLocal` in part frame.
    static func sunTrack(sunLocal s: Vec3) -> Float {
        // rotX(t) maps +Z to (0, −sin t, cos t): maximise its dot with s
        atan2f(-s.y, s.z)
    }
}
