// FlightBody.swift — the flight sim's physical pieces: FlightSegment (a separable piece + its propellant), FlightBody (a
// 6-DOF rigid body made of segments: state, mass properties, aero / heating readouts, ground contact), FlightEngine
// (a RaptorSim through its gimbal slot) and FlightThruster (a cold-gas RCS port).
// Depends on: StackAssembly specs (Parts/), RaptorSim, Atmosphere, PartDefinition.
// FlightSim flies every craft: the TSR preset and builder crafts (naming history: docs/ARCHITECTURE.md).
// Moved verbatim from FlightSim.swift (organize pass); no behaviour change. Foundation + simd only.

import Foundation
import simd

/// A separable piece in flight. Its frame (segment → body) is `offset` + `rotation`; it carries its propellant.
final class FlightSegment {
    let spec: StackAssembly.SegmentSpec
    var offset: DVec3
    var rotation: simd_quatd
    var lox: Double
    var ch4: Double
    var n2: Double
    var loxVent = false                        // player opened the tank vent / dump valve
    var ch4Vent = false
    /// Dry mass lost in flight (kg): ablation, burn-up (FlightSim+Heating sets it from the segment's SegmentEnv).
    /// Hook for the mass-properties owner: dry mass = spec.mass − massLoss, inertia scaled by the same ratio.
    var massLoss = 0.0
    init(_ spec: StackAssembly.SegmentSpec, offset: DVec3, rotation: simd_quatd = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), fresh: Bool = true) {
        self.spec = spec
        self.offset = offset
        self.rotation = rotation
        lox = fresh ? (spec.lox?.capacity ?? 0) : 0
        ch4 = fresh ? (spec.ch4?.capacity ?? 0) : 0
        n2 = fresh ? spec.n2Capacity : 0
    }
    var name: String { spec.name }
    func toBody(_ p: DVec3) -> DVec3 { offset + simd_act(rotation, p) }
    func vecToBody(_ v: DVec3) -> DVec3 { simd_act(rotation, v) }

    /// Mass items (mass, CoM in the body frame, diagonal inertia about own CoM).
    func items() -> [(Double, DVec3, DVec3)] {
        let dry: Double = max(spec.mass - massLoss, 0.05 * spec.mass)
        let keep: Double = dry / spec.mass
        var out: [(Double, DVec3, DVec3)] = [(dry, toBody(spec.com), spec.inertia * keep)]
        if let tl = spec.lox, let tc = spec.ch4 {
            for (mass, t) in [(lox, tl), (ch4, tc)] where mass > 1 {
                let rl: Double = t.radius
                let area: Double = Double.pi * rl * rl
                let h = mass / t.density / area
                let ii = DVec3(mass * (rl * rl / 4 + h * h / 12), mass * rl * rl / 2, mass * (rl * rl / 4 + h * h / 12))
                out.append((mass, toBody(DVec3(0, t.baseY + h / 2, 0)), ii))
            }
            if n2 > 0.1 { out.append((n2, toBody(DVec3(0, spec.n2Y, 0)), .zero)) }
        }
        return out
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
    var inertia = DVec3(1, 1, 1)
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

    init(name: String, segments: [FlightSegment]) {
        self.name = name
        self.segments = segments
        updateMass()
    }

    func updateMass() {
        var items: [(Double, DVec3, DVec3)] = []
        for s in segments { items += s.items() }
        var m = 0.0, mc = DVec3.zero
        for (pm, c, _) in items { m += pm; mc += c * pm }
        let c0 = mc / m
        var ixx = 0.0, iyy = 0.0, izz = 0.0
        for (pm, c, ic) in items {
            let d = c - c0
            ixx += ic.x + pm * (d.y * d.y + d.z * d.z)
            iyy += ic.y + pm * (d.x * d.x + d.z * d.z)
            izz += ic.z + pm * (d.x * d.x + d.y * d.y)
        }
        mass = m; com = c0; inertia = DVec3(ixx, iyy, izz)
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

    /// Thrust at 100 % in the current ambient (for throttle planning and guidance).
    var fullThrustEstimate: Double {
        if sim.pcFrac > 0.2 && sim.thrust > 0 { return sim.thrust / sim.pcFrac }
        let cfm = NozzleFlow.momentumThrustCoefficient(peOverPc: sim.peOverPc, gamma: sim.gamma)
        let mom = sim.pc100 * sim.throatArea / sim.def.cStar * cfm * sim.def.cStar
        let pe = sim.pc100 * sim.peOverPc
        return max(mom + (pe - sim.ambient.pressure) * sim.exitArea, 0.72 * mom)
    }
    var vacuumExhaustVelocity: Double {
        sim.def.cStar * (NozzleFlow.momentumThrustCoefficient(peOverPc: sim.peOverPc, gamma: sim.gamma) + sim.peOverPc * sim.eps)
    }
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
