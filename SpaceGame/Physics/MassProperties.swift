// MassProperties.swift — mass properties for the flight sim's rigid bodies: MassItem (a point / shape mass with its
// own inertia tensor), aggregation of many items into mass + CoM + full inertia tensor (parallel-axis theorem), the
// shape primitives parts are built from (thin cylinder shell, solid cylinder, thin cone / frustum shell, solid cone,
// liquid slug), and the propellant input the propulsion model feeds in (PropellantMassSample / PropellantMassSource).
// Depends on: InertiaTensor (Parts/PartLibrary.swift), DVec3. Foundation + simd only.
//
// MERGE HOOK (phys-propulsion): the propulsion branch owns propellant state. It reports what each tank holds as
// `PropellantMassSample`s through a `PropellantMassSource` set on `FlightSim.propellantSource`. Until that lands,
// `FlightSegment.fillLevelSamples()` builds the same samples from the current LOX / CH₄ fill (settled liquid at the
// tank bottom, no slosh). FlightBody.updateMass() aggregates whatever samples it gets every step, so the CoM shifts
// as the tanks drain and when segments separate.

import Foundation
import simd

/// One mass in a body: mass, centre in the body (or segment) frame, inertia about its own centre in that frame.
struct MassItem {
    var mass: Double
    var center: DVec3
    var inertia: InertiaTensor
    init(_ mass: Double, _ center: DVec3, _ inertia: InertiaTensor = .zero) {
        self.mass = mass
        self.center = center
        self.inertia = inertia
    }
}

/// Aggregate mass properties: mass, CoM, full symmetric inertia tensor about the CoM.
struct MassProperties {
    var mass: Double
    var com: DVec3
    var inertia: InertiaTensor
    static let unit = MassProperties(mass: 1, com: .zero, inertia: InertiaTensor.diagonal(DVec3(1, 1, 1)))
    var asItem: MassItem { MassItem(mass, com, inertia) }

    /// Σ items → (mass, CoM, I about CoM) with the parallel-axis theorem for every item.
    static func combine(_ items: [MassItem]) -> MassProperties {
        var m = 0.0
        var mc = DVec3.zero
        for it in items {
            m += it.mass
            mc += it.center * it.mass
        }
        guard m > 0 else { return .unit }
        let c0: DVec3 = mc / m
        var I = InertiaTensor.zero
        for it in items {
            let d: DVec3 = it.center - c0
            I = I + it.inertia + InertiaTensor.pointMass(it.mass, at: d)
        }
        return MassProperties(mass: m, com: c0, inertia: I)
    }
}

extension InertiaTensor {
    /// Principal-axis diagonal (xx, yy, zz), what the older diagonal-only code paths read.
    var diagonal: DVec3 { DVec3(xx, yy, zz) }

    /// Inverse of the symmetric tensor (cofactor form). Falls back to the inverted diagonal when singular.
    var inverse: InertiaTensor {
        let c00: Double = yy * zz - yz * yz
        let c01: Double = xz * yz - xy * zz
        let c02: Double = xy * yz - xz * yy
        let c11: Double = xx * zz - xz * xz
        let c12: Double = xy * xz - xx * yz
        let c22: Double = xx * yy - xy * xy
        let det: Double = xx * c00 + xy * c01 + xz * c02
        if abs(det) < 1e-30 {
            return InertiaTensor(xx: 1 / max(xx, 1e-9), yy: 1 / max(yy, 1e-9), zz: 1 / max(zz, 1e-9))
        }
        let k: Double = 1 / det
        return InertiaTensor(xx: c00 * k, yy: c11 * k, zz: c22 * k, xy: c01 * k, xz: c02 * k, yz: c12 * k)
    }

    static func * (a: InertiaTensor, s: Double) -> InertiaTensor {
        InertiaTensor(xx: a.xx * s, yy: a.yy * s, zz: a.zz * s, xy: a.xy * s, xz: a.xz * s, yz: a.yz * s)
    }
}

/// Shape primitives with real dimensions. Axis = +Y, origin at the base centre unless noted; every function returns
/// the item's centre and its inertia about that centre (segment frame once translated).
enum MassShapes {
    /// Thin-walled open cylinder (barrel, skirt, interstage): radius r, height h.
    static func cylinderShell(mass m: Double, radius r: Double, height h: Double, baseY: Double = 0) -> MassItem {
        let ia: Double = m * r * r
        let it: Double = m * (r * r / 2 + h * h / 12)
        return MassItem(m, DVec3(0, baseY + h / 2, 0), InertiaTensor.diagonal(DVec3(it, ia, it)))
    }

    /// Solid cylinder (liquid slug, dense equipment): radius r, height h.
    static func solidCylinder(mass m: Double, radius r: Double, height h: Double, baseY: Double = 0) -> MassItem {
        let ia: Double = m * r * r / 2
        let it: Double = m * (r * r / 4 + h * h / 12)
        return MassItem(m, DVec3(0, baseY + h / 2, 0), InertiaTensor.diagonal(DVec3(it, ia, it)))
    }

    /// Thin conical frustum shell (nose cone, adapter, fairing ogive approx): base radius r0, top radius r1, height h.
    /// Area-weighted strips: centroid and inertia integrated over the slant surface (20 strips, exact enough).
    static func frustumShell(mass m: Double, r0: Double, r1: Double, height h: Double, baseY: Double = 0) -> MassItem {
        let n = 20
        var wsum = 0.0, ysum = 0.0
        var strips: [(Double, Double, Double)] = []        // (weight, y, r)
        strips.reserveCapacity(n)
        for i in 0..<n {
            let t: Double = (Double(i) + 0.5) / Double(n)
            let r: Double = r0 + (r1 - r0) * t
            let y: Double = h * t
            let w: Double = max(r, 1e-6)
            strips.append((w, y, r))
            wsum += w
            ysum += w * y
        }
        let yc: Double = ysum / wsum
        var ia = 0.0, it = 0.0
        let dh: Double = h / Double(n)
        for (w, y, r) in strips {
            let dm: Double = m * w / wsum
            let dy: Double = y - yc
            ia += dm * r * r
            it += dm * (r * r / 2 + dy * dy + dh * dh / 12)
        }
        return MassItem(m, DVec3(0, baseY + yc, 0), InertiaTensor.diagonal(DVec3(it, ia, it)))
    }

    /// Solid cone (engine bell / dense nose approximation), base radius r at baseY, apex at baseY + h.
    static func solidCone(mass m: Double, radius r: Double, height h: Double, baseY: Double = 0) -> MassItem {
        let ia: Double = 0.3 * m * r * r
        let it: Double = m * (3.0 / 20.0 * r * r + 3.0 / 80.0 * h * h)
        return MassItem(m, DVec3(0, baseY + h / 4, 0), InertiaTensor.diagonal(DVec3(it, ia, it)))
    }

    /// Settled liquid in a cylindrical tank: a slug of the given height at the tank bottom. Liquid does not spin up
    /// with the tank about its own axis (only the boundary layer follows a roll), so the roll inertia is cut to
    /// `rollCoupling` of the frozen value; pitch / yaw use the frozen-slug inertia (the slosh offset carries the rest).
    static func liquidSlug(mass m: Double, radius r: Double, density rho: Double, baseY: Double,
                           rollCoupling: Double = 0.2) -> (item: MassItem, height: Double) {
        let area: Double = Double.pi * r * r
        let h: Double = m / max(rho, 1) / area
        var it = solidCylinder(mass: m, radius: r, height: h, baseY: baseY)
        it.inertia.yy *= rollCoupling
        return (it, h)
    }
}

/// What one propellant tank holds right now, in its segment's frame (propulsion → rigid body interface).
struct PropellantMassSample {
    var tankID: String                 // "booster.lox", "upper.ch4", … (FlightSim part ids)
    var mass: Double                   // kg of liquid (+ ullage gas if the model tracks it)
    var com: DVec3                     // settled-liquid centre, segment frame
    var sloshOffset: DVec3             // displacement of the liquid centre from `com` by slosh (segment frame, m)
    var inertia: InertiaTensor         // about the liquid's own centre, segment frame
    /// Liquid column bottom / top along the axis (segment frame), for the structural load split at a station.
    var bottomY: Double
    var topY: Double
}

/// Implemented by the propulsion / tank model. Return every tank of the segment (empty = no propellant).
protocol PropellantMassSource: AnyObject {
    func propellantSamples(for segment: FlightSegment) -> [PropellantMassSample]
}
