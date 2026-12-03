// FlightTank.swift — one propellant tank in flight: TankSpec (geometry + load, segment frame), FlightTank (live mass,
// slosh / ullage state, vent) and PropellantMassSample, the per-tank mass report the rigid-body side consumes
// (FlightSegment.appendItems → FlightBody.updateMass, the rigid-body mass-properties aggregation, and the structural
// mass columns).
// A segment carries separate oxidiser and fuel tanks with their real densities; builder crafts get one pair per tank
// part (sized from the part's geometry), the TSR preset one pair per stage. Drain order is top → bottom.
// Depends on: PropellantData, Slosh, StackAssembly.Tank. Foundation + simd only.

import Foundation
import simd

/// Static description of one tank (segment frame: origin on the axis at the segment base, +Y up).
struct TankSpec: Equatable {
    var id: String                       // part id the player sees: "booster.lox", "upper.ch4", "booster.t12.lox" …
    var role: TankRole
    var substance: PropellantSubstance
    var density: Double                  // kg/m³ as loaded
    var radius: Double                   // m, liquid radius (inside the wall)
    var baseY: Double                    // m, bottom of the liquid column (aft dome / bulkhead)
    var axis = SIMD2<Double>(0, 0)       // m, (x, z) of the tank axis in the segment frame (side / radial tanks)
    var height: Double                   // m, barrel height the liquid can occupy (full load + ullage)
    var capacity: Double                 // kg at a full load
    var load: Double = 1                 // fill fraction at launch
    var header = false                   // landing header tank: kept settled (propellant-management screen), used last
    var drainOrder = 0                   // lower drains first: top → bottom within a stage
    var baffles = BaffleSpec(spacing: 1.2, widthRatio: 0.15)

    /// The TSR / aggregate tanks of a SegmentSpec (StackAssembly.Tank), with the 3 % ullage barrel height.
    static func from(_ t: StackAssembly.Tank, id: String, role: TankRole, drainOrder: Int) -> TankSpec {
        let area: Double = Double.pi * t.radius * t.radius
        let h: Double = t.capacity / t.density / area * StackAssembly.ullage
        let sub: PropellantSubstance = role == .oxidizer ? .lox : TankSpec.fuelSubstance(density: t.density)
        return TankSpec(id: id, role: role, substance: sub, density: t.density, radius: t.radius, baseY: t.baseY, height: h,
                        capacity: t.capacity, drainOrder: drainOrder)
    }

    /// Fuel substance of an aggregate tank, from its density (CH4 ~440, RP-1 ~820, LH2 ~71).
    static func fuelSubstance(density d: Double) -> PropellantSubstance {
        if d < 200 { return .lh2 }
        if d < 600 { return .ch4 }
        return .rp1
    }
}

/// Per-tank mass report for the rigid body (segment frame; FlightSegment.toBody / vecToBody map it to the body).
/// Contract with the rigid-body / mass-properties side (physics round):
///  - `mass`, `com`, `inertia` are the liquid as one item: add it like any other part (com includes the slosh and
///    ullage offsets, inertia is the liquid column's diagonal about `com`, segment axes).
///  - `sloshForce` (N) acts on the structure at `sloshForcePoint`: it is the inertial reaction of the liquid's motion
///    relative to the tank. Translation is already carried by the shifted `com` (total momentum is unchanged), so
///    consumers add only its moment, (point − bodyCoM) × force, to the body torque. Zero under steady thrust.
struct PropellantMassSample: Equatable {
    var tankID: String
    var segment: String                  // owning FlightSegment name ("booster", "upper")
    var role: TankRole
    var mass: Double                     // kg of liquid
    var com: DVec3                       // segment frame, including slosh + axial offsets
    var inertia: DVec3                   // kg·m², diagonal about `com`, segment axes
    var sloshMass: Double                // kg moving in the first lateral mode
    var sloshOffset: DVec3               // m: slosh-mass lateral displacement (x, z) and the bulk's axial lift (y)
    var sloshForce: DVec3                // N, segment frame: slosh force beyond rigid-body motion (add its moment)
    var sloshSpringForce: DVec3          // N, segment frame: spring + damper pull alone (consumers that model the slosh
                                         // mass as its own body: take sloshMass out of the rigid inertia, apply this)
    var sloshForcePoint: DVec3           // segment frame
    var settled: Double                  // 1 = liquid on the outlet … 0 = gas at the outlet
    var bottomY: Double = 0              // liquid column bottom / top along the axis, segment frame (structural split)
    var topY: Double = 0

    /// The liquid's inertia tensor about `com` (segment axes) for the mass-properties aggregation: pitch / yaw of the
    /// column, roll cut to MassShapes.liquidRollCoupling (liquid does not spin up with the tank).
    var liquidInertia: InertiaTensor {
        InertiaTensor.diagonal(DVec3(inertia.x, inertia.y * MassShapes.liquidRollCoupling, inertia.z))
    }
}

final class FlightTank {
    let spec: TankSpec
    var mass: Double
    var slosh = SloshState()
    var vent = false
    var boiledOff: Double = 0            // kg lost to boil-off (only when enabled)

    init(spec: TankSpec, fresh: Bool) {
        self.spec = spec
        mass = fresh ? spec.capacity * spec.load : 0
    }

    var id: String { spec.id }
    var area: Double { Double.pi * spec.radius * spec.radius }
    var liquidHeight: Double { mass / spec.density / area }
    /// How far the liquid bulk can lift off the aft dome.
    var travel: Double { max(spec.height - liquidHeight, 0) }
    /// Feed-outlet coverage (header tanks are screened: always 1).
    var settled: Double { spec.header ? 1 : slosh.settled }

    /// The liquid as one mass item (mass, CoM, diagonal inertia about it), segment frame. With the liquid at rest this
    /// is exactly the bottom-filled solid cylinder the flight sim always used.
    func massItem() -> (Double, DVec3, DVec3) {
        let rl: Double = spec.radius
        let area: Double = Double.pi * rl * rl
        let h = mass / spec.density / area
        let ii = DVec3(mass * (rl * rl / 4 + h * h / 12), mass * rl * rl / 2, mass * (rl * rl / 4 + h * h / 12))
        return (mass, DVec3(spec.axis.x, spec.baseY + h / 2, spec.axis.y) + sloshComOffset, ii)
    }

    /// CoM shift of the whole liquid from its rest position: the slosh mass's lateral share plus the bulk's lift.
    var sloshComOffset: DVec3 {
        let f: Double = slosh.massFraction
        return DVec3(slosh.q.x * f, slosh.u, slosh.q.y * f)
    }

    func sample(segment: String) -> PropellantMassSample {
        let it = massItem()
        let ms: Double = mass * slosh.massFraction
        return PropellantMassSample(tankID: spec.id, segment: segment, role: spec.role, mass: it.0, com: it.1, inertia: it.2,
                                    sloshMass: ms, sloshOffset: DVec3(slosh.q.x, slosh.u, slosh.q.y), sloshForce: slosh.force, sloshSpringForce: slosh.springForce,
                                    sloshForcePoint: sloshPoint, settled: settled,
                                    bottomY: spec.baseY + slosh.u, topY: spec.baseY + slosh.u + liquidHeight)
    }

    /// Where the slosh mass rides now (segment frame).
    var sloshPoint: DVec3 {
        DVec3(spec.axis.x + slosh.q.x, spec.baseY + slosh.u + slosh.sloshHeight, spec.axis.y + slosh.q.y)
    }
}
