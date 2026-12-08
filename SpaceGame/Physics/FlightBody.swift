// FlightBody.swift — the flight sim's physical pieces: FlightSegment (a separable piece + its propellant: mass items,
// propellant samples, structural mass distribution), FlightBody (a 6-DOF rigid body made of segments: state, live
// mass properties with the full inertia tensor, aero shape / surfaces / readouts, structural stations and loads,
// heating readouts, ground contact), FlightEngine (a RaptorSim through its gimbal slot) and FlightThruster (a cold-gas
// RCS port).
// Depends on: StackAssembly specs (Parts/), MassProperties, Aero, Structure, RaptorSim, Atmosphere, PartDefinition.
// FlightSim flies every craft: the TSR preset and builder crafts (naming history: docs/ARCHITECTURE.md).
// Foundation + simd only.

import Foundation
import simd

/// A separable piece in flight. Its frame (segment → body) is `offset` + `rotation`; it carries its propellant.
/// PROPULSION HOOK (physics round): the propellant lives in `tanks` (FlightTank: separate oxidiser / fuel tanks,
/// slosh, ullage); `lox` / `ch4` are the per-role totals over them (setting one drains / fills in tank order).
final class FlightSegment {
    let spec: StackAssembly.SegmentSpec
    var offset: DVec3
    var rotation: simd_quatd
    let tanks: [FlightTank]
    var n2: Double
    var loxVent = false                        // player opened the tank vent / dump valve
    var ch4Vent = false
    /// Dry mass lost in flight (kg): ablation, burn-up (FlightSim+Heating sets it from the segment's SegmentEnv).
    /// Entry mass loss (FlightSim+Heating): appendItems / appendStructuralMasses carry dry mass × dryKeep, tensor scaled alike.
    var massLoss = 0.0
    init(_ spec: StackAssembly.SegmentSpec, offset: DVec3, rotation: simd_quatd = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), fresh: Bool = true) {
        self.spec = spec
        self.offset = offset
        self.rotation = rotation
        tanks = FlightSegment.makeTanks(spec).map { FlightTank(spec: $0, fresh: fresh) }
        n2 = fresh ? min(spec.n2Initial ?? spec.n2Capacity, spec.n2Capacity) : 0
    }
    var name: String { spec.name }
    func toBody(_ p: DVec3) -> DVec3 { offset + simd_act(rotation, p) }
    func vecToBody(_ v: DVec3) -> DVec3 { simd_act(rotation, v) }

    /// Propulsion model hook (MassProperties.swift `PropellantMassSource`; FlightSim sets its FlightPropulsionState).
    /// nil = this segment's own tanks, which is the same answer.
    weak var propellantSource: PropellantMassSource? = nil

    /// What the tanks hold now, segment frame: one sample per FlightTank (Propulsion/FlightTank.swift).
    /// Slosh convention (physics-round merge): `com` already includes the slosh + ullage displacement, so the mass
    /// aggregation adds `com` as is and NEVER adds `sloshOffset` again (that field is a readout); the slosh mass's
    /// spring reaction enters only as a torque (FlightSim.sloshAdjustedTorque).
    func propellantSamples() -> [PropellantMassSample] {
        if let src = propellantSource { return src.propellantSamples(for: self) }
        return tankSamples
    }

    /// Mass items (mass, CoM in the body frame, diagonal inertia about own CoM): a light view of `appendItems` for
    /// mass sums (stage readouts, propulsion checks).
    func items() -> [(Double, DVec3, DVec3)] {
        var list: [MassItem] = []
        appendItems(&list)
        return list.map { ($0.mass, $0.center, $0.inertia.diagonal) }
    }

    /// Segment rotation is the identity (every stacked segment; only fairing halves turn).
    var unrotated: Bool { abs(rotation.real) > 1 - 1e-12 }

    /// Mass items in the body frame: dry segment (full tensor, less any entry mass loss), propellant (sample `com`
    /// already carries the slosh / ullage offset; liquid roll inertia cut to MassShapes.liquidRollCoupling), N₂.
    func appendItems(_ out: inout [MassItem]) {
        let flat = unrotated
        let keep: Double = dryKeep                                     // entry mass loss (ablation / burn-up)
        let dI: InertiaTensor = keep < 1 ? spec.dryInertia * keep : spec.dryInertia
        out.append(MassItem(spec.mass * keep, toBody(spec.com), flat ? dI : dI.rotated(rotation)))
        for p in propellantSamples() where p.mass > 0 {
            let li: InertiaTensor = p.liquidInertia
            out.append(MassItem(p.mass, toBody(p.com), flat ? li : li.rotated(rotation)))
        }
        if n2 > 0.1 { out.append(MassItem(n2, toBody(spec.n2Point))) }
    }

    /// Mass distribution for the structural model, body frame (dry stations as points, propellant as columns).
    /// Dry mass stations merged into 1.5 m axial bins (segment frame; built once): the load sums stay exact for any
    /// station outside a bin and cost a few dozen items per body instead of every bracket and valve.
    lazy var dryBins: [MassItem] = {
        guard let st = spec.massStations, !st.isEmpty else { return [MassItem(spec.mass, spec.com)] }
        var bins: [Int: (Double, DVec3)] = [:]
        for it in st {
            let k = Int((it.center.y / 1.5).rounded(.down))
            let cur = bins[k] ?? (0, .zero)
            bins[k] = (cur.0 + it.mass, cur.1 + it.center * it.mass)
        }
        return bins.keys.sorted().compactMap { k in
            guard let v = bins[k], v.0 > 0 else { return nil }
            return MassItem(v.0, v.1 / v.0)
        }
    }()

    /// Share of the dry mass still on board after entry mass loss (`massLoss`, FlightSim+Heating): ≥ 5 %.
    var dryKeep: Double {
        if massLoss <= 0 { return 1 }
        return max(spec.mass - massLoss, 0.05 * spec.mass) / spec.mass
    }

    func appendStructuralMasses(_ out: inout [StructuralMass], segmentIndex: Int, tags: inout [Int]) {
        let keep: Double = dryKeep
        if spec.massStations != nil {
            for it in dryBins {
                let c: DVec3 = toBody(it.center)
                out.append(StructuralMass(mass: it.mass * keep, center: c, bottomY: c.y, topY: c.y)); tags.append(segmentIndex)
            }
        } else {
            let c: DVec3 = toBody(spec.com)
            out.append(StructuralMass(mass: spec.mass * keep, center: c, bottomY: c.y, topY: c.y)); tags.append(segmentIndex)
        }
        for p in propellantSamples() where p.mass > 0 {
            let c: DVec3 = toBody(p.com)
            out.append(StructuralMass(mass: p.mass, center: c, bottomY: offset.y + p.bottomY, topY: offset.y + p.topY)); tags.append(segmentIndex)
        }
        if n2 > 0.1 {
            let c: DVec3 = toBody(spec.n2Point)
            out.append(StructuralMass(mass: n2, center: c, bottomY: c.y, topY: c.y)); tags.append(segmentIndex)
        }
    }
}

/// One free rigid body (a stack of segments until they separate).
final class FlightBody {
    var name: String
    var segments: [FlightSegment]
    var position = DVec3.zero                  // ECI, the body origin
    var velocity = DVec3.zero                  // ECI, of the CoM
    var orientation = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)   // body → ECI
    var omega = DVec3.zero                     // body rates
    var mass: Double = 0
    var com = DVec3.zero
    var inertia = DVec3(1, 1, 1)                // principal diagonal of inertiaTensor (controllers, contact)
    var inertiaTensor = InertiaTensor.diagonal(DVec3(1, 1, 1))   // full tensor about the CoM, body frame
    var inertiaInverse = InertiaTensor.diagonal(DVec3(1, 1, 1))
    var angularAccel = DVec3.zero              // body frame, last step (structural loads)
    // aerodynamics (Aero.swift): shape cached per segment list, surface (grid fin / flap) state, last result
    var aeroShape: AeroShape? = nil
    var aeroShapeKey: [ObjectIdentifier] = []
    var aeroShapeFairing = ""
    var surfaces = AeroSurfaceState()
    var aero = AeroResult()
    var aeroLoads: [AeroPointLoad] = []
    // structure (Structure.swift, FlightSim+Structure.swift)
    var stations: [BodyStation] = []
    var jointLoads: [JointLoad] = []
    var structuralMasses: [StructuralMass] = []
    var structuralTags: [Int] = []
    var structuralAccel: [DVec3] = []
    var maxUtilisation: Double = 0             // worst joint this step
    var alphaLimit = DVec3(repeating: 1)       // rad/s², structural turn budget per body axis (structuralAlphaLimit)
    var alphaLimitTime: Double = -1e9          // sim time it was computed (cached StructureTuning.limitEvery s)
    var criticalJoint = ""
    var overstressTime = 0.0
    var flexWarned = false
    var structurallyFailed = false
    var held = false
    var landed = false                         // has come down (ground or water); sticky
    var touching = false                       // a hull point is on the ground this step
    var resting = false                        // asleep on an Earth-fixed pose (co-rotates with the Earth)
    var restPosition = DVec3.zero              // pad frame (Earth-fixed), body origin
    var restOrientation = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)   // body → pad frame
    var stillTime = 0.0
    var contactApproach = 0.0                  // m/s, largest approach speed of the current ground-contact episode
    var wetFraction = 0.0                      // share of the hull volume under water
    var dryTime = 1e9                          // s since last wet (splash only on a real entry)
    var sinkReported = false
    var aeroTorque = DVec3.zero
    var dynamicPressure: Double = 0
    var mach: Double = 0
    var alpha: Double = 0
    var vRelBody = DVec3.zero
    var nonGravAccelBody = DVec3.zero
    var altitude: Double = 0
    var ambient = Atmosphere.sample(altitude: 0)
    // reentry heating (FlightSim.updateHeating; read by the renderer for the plasma sheath / hot leading end)
    var heatFlux: Double = 0                   // W/m², stagnation (Sutton–Graves, 1 m nose radius) on the leading end
    var plasma: Double = 0                     // 0..1 shock-layer glow strength, smoothed (fades in/out over ~0.6 s)
    var leadingTemp: Double = 290              // K, lumped skin/bell temperature of the leading end (radiates)
    /// Manual flight only: reaction-torque (wheel) torque this step, body frame (the autopilot never sets it).
    var wheelTorque = DVec3.zero
    var wheelActive = false
    /// Patched-conic reference body + osculating elements, refreshed every step (FlightSim+Orbit.updateOrbits).
    var orbit = OrbitTrack()

    init(name: String, segments: [FlightSegment]) {
        self.name = name
        self.segments = segments
        updateMass()
    }

    /// Aggregate the live mass properties (dry parts + propellant samples + N₂ of every segment): mass, CoM and the
    /// full inertia tensor about the CoM. Runs every step, so the CoM moves as tanks drain and segments separate.
    func updateMass() {
        var items: [MassItem] = []
        items.reserveCapacity(segments.count * 4)
        for s in segments { s.appendItems(&items) }
        let mp = MassProperties.combine(items)
        mass = mp.mass; com = mp.com
        inertiaTensor = mp.inertia
        inertiaInverse = mp.inertia.inverse
        inertia = mp.inertia.diagonal
    }
    var comWorld: DVec3 { position + simd_act(orientation, com) }
    func toWorld(_ p: DVec3) -> DVec3 { position + simd_act(orientation, p) }
    var length: Double {
        var top = 0.0
        for s in segments { top = max(top, s.offset.y + s.spec.length) }
        return top
    }
    func contains(_ s: FlightSegment) -> Bool { segments.contains { $0 === s } }
}

final class FlightEngine {
    let slot: StackAssembly.EngineSlot
    let segment: FlightSegment
    let sim: RaptorSim
    var enabled = true
    var throttleLimit = 1.0                    // player cap on the commanded throttle (floored at the engine's min)
    /// Player gimbal lock: the bell is held straight (tiny range so the allocator's saturation maths stays finite).
    var gimbalLocked = false {
        didSet { sim.gimbal.maxAngle = gimbalLocked ? 1e-4 : slot.maxGimbalDeg * Double.pi / 180 }
    }
    var diff = 0.0                             // differential-throttle trim
    init(slot: StackAssembly.EngineSlot, segment: FlightSegment, def: PartDefinition) {
        self.slot = slot
        self.segment = segment
        sim = RaptorSim(def: def)
        sim.fastStart = true
        sim.externalFeed = true
        sim.gimbal.maxAngle = slot.maxGimbalDeg * Double.pi / 180
    }
    var id: String { slot.id }
    var running: Bool { sim.phase.isRunning }

    /// Thrust at 100 % in the current ambient (for throttle planning and guidance). PROPULSION HOOK: from the shared
    /// engine model (EngineSpec), separated-flow thrust included.
    var fullThrustEstimate: Double {
        if sim.pcFrac > 0.2 && sim.thrust > 0 { return sim.thrust / sim.pcFrac }
        return sim.spec.fullThrottle(ambient: sim.ambient.pressure).thrust
    }
    var vacuumExhaustVelocity: Double { sim.spec.vacuumExhaustVelocity }
}

final class FlightThruster {
    let spec: StackAssembly.Thruster
    let segment: FlightSegment
    var enabled = true
    var duty = 0.0
    var warm = 0.0
    init(spec: StackAssembly.Thruster, segment: FlightSegment) { self.spec = spec; self.segment = segment }
    var id: String { spec.id }
}
