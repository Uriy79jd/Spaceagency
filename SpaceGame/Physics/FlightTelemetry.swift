// FlightTelemetry.swift — value types the flight sim publishes to the engine / UI: FlightEvent (event log line),
// FlightTelemetry (per-frame flight readout), FlightPartInfo (+ its player Actions) and FlightEngineState.
// Depends on: EnginePhase (RaptorSim), DVec3.
// FlightSim flies every craft: the TSR preset and builder crafts (naming history: docs/ARCHITECTURE.md).
// Moved verbatim from FlightSim.swift (organize pass); no behaviour change. Foundation + simd only.

import Foundation
import simd

struct FlightEvent: Equatable {
    var time: Double
    var tPlus: Double?
    var kind: String
    var text: String
}

/// What the UI / renderer reads each frame.
struct FlightTelemetry: Equatable {
    var phase = "idle"
    var tPlus: Double? = nil                   // nil before liftoff
    var stage = 1
    var altitude: Double = 0                   // m, active vehicle CoM above R⊕
    var speedInertial: Double = 0
    var speedRelative: Double = 0
    var verticalSpeed: Double = 0
    var downrange: Double = 0                  // m along the surface from the pad
    var apoapsis: Double? = nil
    var periapsis: Double? = nil
    var inclinationDeg: Double = 0
    var mach: Double = 0
    var dynamicPressure: Double = 0
    var maxQ: Double = 0
    var angleOfAttackDeg: Double = 0
    var accelG: Double = 0
    var ambientTemperature: Double = 288
    var ambientPressure: Double = 101_325
    var ambientDensity: Double = 1.225
    var relativeHumidity: Double = 0.75
    var freestreamBody = DVec3.zero            // air velocity relative to the vehicle, body frame (m/s, toward the body)
    var freestreamPad = DVec3.zero             // same in the pad frame
    var boosterPropellant: Double = 0          // kg
    var upperPropellant: Double = 0
    var boosterN2: Double = 0
    var upperN2: Double = 0
    var targetAltitude: Double = 275_000
    var shortfall: Double = 0
    var fairing = "attached"
    var payloadPeakHeatFlux: Double = 0
    var payloadSkinK: Double = 290
    var payloadFlags: [String] = []
    var orbitAchieved = false
    // rigid body / aero / structure (phys-rigid-aero)
    var centerOfMassY: Double = 0              // m, body frame (axial station from the body origin)
    var centerOfPressureY: Double = 0          // m, linearised CoP, body frame
    var staticMargin: Double = 0               // calibers, + = aerodynamically stable
    var normalForce: Double = 0                // N, lateral aero force
    var structuralLoad: Double = 0             // worst joint utilisation (1 = at capacity)
    var structuralJoint = ""                   // its name
    var structuralWarning = 0                  // 0 ok, 1 flex (≥ 80 %), 2 structural failure happened
    var axialLoad: Double = 0                  // N, compression at the worst joint
    var bendingMoment: Double = 0              // N·m at the worst joint
    var bodyRateDeg: Double = 0                // °/s, rotation rate relative to the Earth
    var gridFinDeploy: Double = 0              // 0 stowed … 1 deployed
    /// Per-stage propellant, Δv (rocket equation) and burn time (FlightSim.stageReadouts). PROPULSION HOOK.
    var stages: [StagePropellantReadout] = []
    // entry heating of the vehicle's parts (FlightSim+Heating): hottest section relative to its material limit
    var skinTempMax: Double = 290              // K, hottest part's windward skin
    var skinTempLimit: Double = 1_450          // K, that part's failure temperature
    var hottestPart = ""                       // hull section name ("booster.engines", "upper.loxTank" …)
    var heatFlux: Double = 0                   // W/m² absorbed now by that part
    var peakHeatFlux: Double = 0               // W/m² peak absorbed by any part of the vehicle this flight
    var heatWarning = 0                        // 0 ok, 1 past the material's warning temperature, 2 ≥ 90 % of failure
    // orbital mechanics (FlightSim+Orbit.fillOrbit)
    var referenceBody = "Earth"
    var orbit = OrbitalElements.none           // osculating elements about referenceBody
    var encounter: SOI.Encounter? = nil        // next SOI change along the current conic (controlled vehicle)
    var maneuver: ManeuverNode? = nil          // planned burn (controlled vehicle)
    var maneuverArmed = false                  // the autopilot will fly it
    var maneuverRemaining: Double = 0          // m/s still to burn
    var stageDeltaV: Double = 0                // m/s in the burning stage (rocket equation)
}

/// A part the player can act on (engines, engine skirt, RCS thrusters, tanks, interstage, fairing, payload).
struct FlightPartInfo: Equatable {
    enum Action: String {
        case enable, disable, lowerThrottle, vent, closeValve, separate, deploy, lockGimbal, unlockGimbal
        case crossfeedOn, crossfeedOff, headerFeedOn, headerFeedOff        // propulsion round
    }
    var id: String
    var kind: String                           // "engine", "skirt", "rcs", "rcsTank", "tank", "interstage", "fairing", "payload"
    var name: String
    var state: String                          // "running", "off", "disabled", "attached", "separated", …
    var enabled: Bool
    var actions: [Action]
}

/// Renderer view of one engine.
struct FlightEngineState {
    var id: String
    var segment: String
    var on: Bool
    var phase: EnginePhase
    var throttle: Double
    var thrust: Double
    var gimbalPitch: Double
    var gimbalYaw: Double
}
