// Structure.swift — structural loads for the flight sim (Foundation + simd only).
//
// A body is a stack of thin-walled shells. At each joint station (segment interfaces, tank / skirt / interstage
// welds, the thrust structure) the part of the body above the station must be pushed, turned and held against its
// own aero / thrust loads by the part below. With every mass item i above the station accelerating at
//   aᵢ = a₀ + α × rᵢ + ω × (ω × rᵢ)          (a₀ non-gravitational CoM acceleration; gravity loads every item alike)
// the internal force and moment the lower part applies, about the station point s, are
//   F = Σ mᵢ aᵢ − Σ F_ext,   M = Σ (cᵢ − s) × mᵢ aᵢ − Σ (p_f − s) × F_ext      (sums over the part above)
// Axial compression C = F·ŷ, bending moment |M_xz|. The shell running load (N per metre of circumference) is
//   n_comp = C / 2πr + M / (k·πr²) − p·r / 2   (ullage pressure relieves compression on tanks; k = bending
//                                               allowable / compression allowable, Structure.bendingFactor)
//   n_tens = −C / 2πr + M / (k·πr²)            (separation latches / bolted flanges: tension side)
// and the utilisation is the worse of n_comp / capacity and n_tens / tensionCapacity. Capacities scale with the
// radius and the joint kind (Structure.joint): buckling-limited stiffened shells, pressure-stabilised tank barrels,
// preloaded separation latches. Tuned so the nominal TSR ascent peaks near 60–70 % and a hard pitch at max-Q fails.
//
// FlightSim+Structure.swift turns utilisation into a flex warning (≥ flexThreshold) and a joint failure (≥ 1 for
// failHold s, or ≥ failInstant at once) → the body breaks apart at that joint (or, for a joint inside a segment, at
// the nearest separation plane) into the existing separated-body path; the pieces keep simulating.

import Foundation
import simd

/// A structural joint station on a segment (segment frame).
struct StructuralJoint {
    enum Kind: String { case thrustStructure, tank, skirt, interstage, separation, adapter, fairingBase, generic }
    var name: String
    var y: Double                       // axial station, segment frame
    var radius: Double
    var kind: Kind
    var capacity: Double                // N/m, compression running-load capacity
    var tensionCapacity: Double         // N/m
    var pressure: Double = 0            // Pa, ullage pressure (tank barrels: relieves compression)
    var bendingFactor: Double = 1       // bending allowable / compression allowable (line-load terms)
}

/// Load at one station of a body, this step.
struct JointLoad {
    var name: String
    var kind: StructuralJoint.Kind
    var y: Double                       // body frame
    var compression: Double             // N (+ = compression)
    var shear: Double                   // N
    var bending: Double                 // N·m
    var utilisation: Double             // 0… (1 = at capacity)
}

/// A joint station in a body (body frame), built when the body's segment list changes (FlightSim+Structure.swift).
struct BodyStation {
    var joint: StructuralJoint
    var y: Double                       // body frame
    var segment: Int                    // index in body.segments of the segment the joint belongs to
    var isBase: Bool                    // the segment's base (a separation plane between two segments)
    var carries: [UInt8]                // per body segment: 0 not carried, 1 all of it, 2 only what is above `y`
    var aero: Bool                      // aero loads above the station load it (false: payload shielded by a fairing)
}

/// A mass item spread along the axis (propellant column) or a point (dry parts), body frame.
struct StructuralMass {
    var mass: Double
    var center: DVec3                   // incl. slosh offset
    var bottomY: Double
    var topY: Double
}

enum Structure {
    // shell allowables (effective σ·t of a stringer-stiffened 304L shell, cryogenic where wetted)
    static let tankLine = 390_000.0     // N/m per metre of radius (× r): pressure-stabilised barrels
    static let skirtLine = 420_000.0    // skirts, interstage (stiffened, unpressurised)
    static let thrustLine = 900_000.0   // thrust structure (octaweb / puck)
    static let adapterLine = 110_000.0  // payload adapter / fairing base ring
    static let latchTension = 0.20      // separation latch tension capacity / compression capacity
    static let shellTension = 1.5
    static let ullagePressure = 2.5e5   // Pa
    /// Bending allowable as a share of the compression allowable (shell barrels, skirts, latches, adapters; the
    /// thrust structure is designed for the gimbal moment: 1). A clean shell buckles in bending at ~1.3× the axial
    /// line load, but weld lands, ring frames and dome joints are imperfection-sensitive under combined bending and
    /// shear, and the axial capacity already counts the stiffening that carries the 4.5 g MECO load. 0.6 puts the
    /// TSR's bending limit near qα ≈ 300 kPa·deg (≈ 12–13° at max-Q), 5× the guidance's qα cap of 60 kPa·deg.
    static let bendingFactor = 0.6

    /// Joint with capacities scaled by radius (line capacity ∝ r: a bigger stage carries proportionally more).
    static func joint(_ name: String, y: Double, radius r: Double, kind: StructuralJoint.Kind) -> StructuralJoint {
        let rr: Double = max(r, 0.2)
        var line: Double
        var tension: Double = shellTension
        var p = 0.0
        switch kind {
        case .tank: line = tankLine * rr; p = ullagePressure
        case .skirt, .interstage, .generic: line = skirtLine * rr
        case .thrustStructure: line = thrustLine * rr
        case .separation: line = skirtLine * rr; tension = latchTension
        case .adapter, .fairingBase: line = adapterLine * rr; tension = 0.6
        }
        let bend: Double = kind == .thrustStructure ? 1.0 : bendingFactor
        return StructuralJoint(name: name, y: y, radius: rr, kind: kind, capacity: line, tensionCapacity: line * tension, pressure: p,
                               bendingFactor: bend)
    }

    /// Loads at every station of a body. `masses` / `massTags` = structural masses and the index of the segment each
    /// belongs to; `a0` non-gravitational CoM acceleration, `alpha` angular acceleration, `omega` body rate (body
    /// frame); external loads: aero point loads (by station height) and thrust (point, force, segment index).
    static func loads(stations: [BodyStation], masses: [StructuralMass], massTags: [Int], com: DVec3,
                      a0: DVec3, alpha: DVec3, omega: DVec3, aero: [AeroPointLoad], thrust: [(DVec3, DVec3, Int)],
                      acc: inout [DVec3], out: inout [JointLoad]) {
        out.removeAll(keepingCapacity: true)
        // per-item accelerations once
        acc.removeAll(keepingCapacity: true)
        for mi in masses {
            let r: DVec3 = mi.center - com
            let a: DVec3 = a0 + simd_cross(alpha, r) + simd_cross(omega, simd_cross(omega, r))
            acc.append(a)
        }
        for st in stations {
            let ys: Double = st.y
            let s = DVec3(0, ys, 0)
            var F = DVec3.zero
            var M = DVec3.zero
            for (i, mi) in masses.enumerated() {
                let tag: Int = massTags[i]
                let mode: UInt8 = tag < st.carries.count ? st.carries[tag] : 0
                if mode == 0 { continue }
                var frac = 1.0
                var c: DVec3 = mi.center
                if mode == 2 {
                    if mi.topY - mi.bottomY > 1e-6 {
                        if mi.topY <= ys { continue }
                        if mi.bottomY < ys {
                            frac = (mi.topY - ys) / (mi.topY - mi.bottomY)
                            c.y = 0.5 * (mi.topY + ys)
                        }
                    } else if mi.center.y <= ys {
                        continue
                    }
                }
                let f: DVec3 = acc[i] * (mi.mass * frac)
                F += f
                M += simd_cross(c - s, f)
            }
            if st.aero {
                for l in aero where l.y > ys {
                    F -= l.force
                    M -= simd_cross(l.point - s, l.force)
                }
            }
            for (p, f, tag) in thrust {
                let mode: UInt8 = tag < st.carries.count ? st.carries[tag] : 0
                if mode == 0 || (mode == 2 && p.y <= ys) { continue }
                F -= f
                M -= simd_cross(p - s, f)
            }
            let r: Double = st.joint.radius
            let circ: Double = 2 * Double.pi * r
            let sect: Double = Double.pi * r * r
            let comp: Double = F.y
            let bend: Double = (M.x * M.x + M.z * M.z).squareRoot()
            let nBend: Double = bend / sect / st.joint.bendingFactor
            let nComp: Double = comp / circ + nBend - st.joint.pressure * r / 2
            let nTens: Double = -comp / circ + nBend
            let uc: Double = nComp / st.joint.capacity
            let ut: Double = nTens / st.joint.tensionCapacity
            out.append(JointLoad(name: st.joint.name, kind: st.joint.kind, y: ys, compression: comp,
                                 shear: (F.x * F.x + F.z * F.z).squareRoot(), bending: bend, utilisation: max(uc, ut, 0)))
        }
    }
}
