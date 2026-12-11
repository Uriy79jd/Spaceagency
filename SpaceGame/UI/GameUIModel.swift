import Foundation
import Combine
import CoreGraphics

struct Telemetry: Equatable {
    var phase: String = "Safed"
    var chamberPressureBar: Double = 0
    var thrustKN: Double = 0
    var oxRPM: Double = 0
    var fuelRPM: Double = 0
    var massFlow: Double = 0
    var oxFlow: Double = 0
    var fuelFlow: Double = 0
    var isp: Double = 0
    var exitPressureBar: Double = 0
    var ambientPressurePa: Double = 101_325
    var expansionState: String = "—"
    var nozzleTempK: Double = 293
    var padTempK: Double = 293
    var gimbalPitchDeg: Double = 0
    var gimbalYawDeg: Double = 0
    var sideForceKN: Double = 0
    var throttleActual: Double = 1
    var shockSpacing: Double = 0
    var clockText: String = "T- 00:00:00"
    var timelineProgress: Double = 0      // 0..4 across CHILL-DOWN, SPIN START, IGNITION, MAINSTAGE, SHUTDOWN
    var engineState: Int = 0              // 0 off, 1 starting / shutting down, 2 running
    var vacuum = false
    var engineRich: Double = 0
    var ch4Pct: Double = 100
    var mixtureRatio: Double = 3.6
    var warning = ""

    static let lbfPerNewton = 0.2248089431
    var thrustLbf: Double { thrustKN * 1000 * Telemetry.lbfPerNewton }
    var sideForceLbf: Double { sideForceKN * 1000 * Telemetry.lbfPerNewton }
}

/// One propellant tank as shown on the HUD.
struct TankReadout: Equatable {
    var name = ""
    var psi: Double = 0
    var bar: Double = 0
    var liquidK: Double = 0
    var ullageK: Double = 0
    var wallK: Double = 0
    var fillPct: Double = 0
    var massKg: Double = 0
    var trend: Int = 0                  // −1 falling, 0 steady, 1 rising (pressure)
    var history: [Float] = []           // pressure (bar) sparkline
    var venting = false
}

/// TV-1 flight telemetry (pushed at ~10 Hz).
struct TV1Telemetry: Equatable {
    var phase = "READY"
    var altitude: Double = 0            // m above ground
    var vSpeed: Double = 0
    var hSpeed: Double = 0
    var maxAltitude: Double = 0
    var targetApogee: Double = 0
    var lzDistance: Double = 0
    var lzBearing: Double = 0           // deg, 0 = north (−Z), clockwise
    var accuracy: Double? = nil
    var touchdownSpeed: Double? = nil
    var marginKg: Double = 0
    var tw: Double = 0
    var massT: Double = 0
    var lox = TankReadout()
    var ch4 = TankReadout()
    var burnTime: Double = 0
    var n2Pct: Double = 100
    var authority: Double = 0           // available control torque / disturbance torque
    var gimbalShare: Double = 0         // fraction of the achieved torque from the gimbal
    var warnings: [String] = []
    var timelineProgress: Double = 0
    var autopilot = true
    var missionTime: Double = -1
    var countdown: Double? = nil        // autopilot countdown clock (s relative to T-0), nil without one
    var mach: Double = 0
    var dynPressureKPa: Double = 0
}

/// TSR (The Stainless Rocket) launch-to-orbit state for the HUD / panels (pushed at ~10 Hz).
/// A vehicle marker on the map / far view (screen point in view points).
struct TSRMarker: Equatable, Identifiable {
    var id: String                  // FlightBody name: "stack", "booster", "upper", "payload"
    var label: String
    var detail: String
    var x: Double
    var y: Double
    var focused: Bool
    /// "vehicle" (tappable: Take Control), or an orbit marker shown on the map: "moon", "ap", "pe", "node", "soi".
    var kind = "vehicle"
}

/// Orbit readouts for the HUD / map (GameEngine+Orbit fills it from FlightTelemetry.orbit at the UI rate).
struct OrbitReadout: Equatable {
    var body = "Earth"
    var shape = "elliptic"                 // elliptic, hyperbolic, parabolic, radial, none
    var apKm: Double? = nil
    var peKm: Double? = nil
    var timeToAp: Double? = nil
    var timeToPe: Double? = nil
    var inclinationDeg: Double = 0
    var eccentricity: Double = 0
    var semiMajorKm: Double? = nil
    var period: Double? = nil
    var lanDeg: Double = 0
    var argPeDeg: Double = 0
    var trueAnomalyDeg: Double = 0
    var speed: Double = 0
    var circularSpeed: Double = 0
    var escapeSpeed: Double = 0
    var impacts = false
    var stageDeltaV: Double = 0
    var encounter: String? = nil           // "Moon SOI in 3d 14h · Pe 300 km"
    var canPlan = false
    var node: NodeReadout? = nil
    var lastMessage: String? = nil         // the planner's last answer ("Already circular", …)
}

/// A planned burn as the HUD shows it.
struct NodeReadout: Equatable {
    var title: String
    var deltaV: Double                     // m/s at the node
    var totalDeltaV: Double                // incl. the follow-up burn
    var prograde: Double
    var normal: Double
    var radial: Double
    var burnTime: Double
    var timeToIgnition: Double
    var remaining: Double                  // m/s still to burn
    var armed: Bool
    var burning: Bool
    var short: Bool                        // more Δv than the stage holds
    var note: String
}

/// A flight action-group button (builder craft): toggle state or spent one-shot.
struct FlightActionState: Equatable, Identifiable {
    var id: Int
    var name: String
    var toggle: Bool            // has engines / RCS (shows on / off)
    var on: Bool
    var used: Bool              // only one-shots and all of them done (greyed out)
}

/// One engine dot of the in-flight engine diagram, at the engine's real position on its stage base (−1…1).
struct EngineDot: Equatable, Identifiable {
    var id: String              // FlightSim engine id (tap selects it)
    var stage: Int              // 1 booster, 2 upper
    var x: Double
    var y: Double
    var size: Double            // exit radius / stage radius
    var state: Int              // 0 off, 1 igniting / shutting down, 2 running, 3 failed, 4 disabled
    var throttle: Double
}

struct TSRUIState: Equatable {
    var actions: [FlightActionState] = []
    var engineDots: [EngineDot] = []
    var boosterPropFrac: Double = 1
    var upperPropFrac: Double = 1
    /// Per stage (1, 2): Δv left by the rocket equation (m/s), full-throttle burn time left (s), feed note
    /// ("", "ULLAGE", "HEADER", "XFEED", "DRY"). Propulsion round.
    var stageDeltaV: [Double] = [0, 0]
    var stageBurnTime: [Double] = [0, 0]
    var stageFeed: [String] = ["", ""]
    var boosterFuel = "Methalox"
    var upperFuel = "Methalox"
    var vehicleName = "TSR"
    var staged = false
    var phase = "READY"
    var clock = "T- 00:00:05"
    var stage = 1
    var altitudeKm: Double = 0
    var speed: Double = 0
    var airSpeed: Double = 0
    var apoKm: Double? = nil
    var periKm: Double? = nil
    var qKPa: Double = 0
    var maxQKPa: Double = 0
    var mach: Double = 0
    var accelG: Double = 0
    var aoaDeg: Double = 0                  // angle of attack (phys-rigid-aero)
    var structLoad: Double = 0              // worst joint utilisation (1 = at capacity)
    var structJoint = ""
    var structWarn = 0                      // 0 ok, 1 flex, 2 structural failure
    var downrangeKm: Double = 0
    var boosterPropT: Double = 1400
    var upperPropT: Double = 300
    var targetKm: Double = 275
    var orbit = false
    var fairing = "attached"
    var payloadFlags: [String] = []
    // entry heating of the vehicle's parts (FlightTelemetry, FlightSim+Heating): HUD warning chip + detail cells
    var heatWarning = 0                // 0 ok, 1 past the material's warning temperature, 2 ≥ 90 % of failure
    var heatPart = ""                  // hottest part, readable ("Booster engines")
    var skinK: Double = 290
    var skinLimitK: Double = 1450
    var heatFluxKW: Double = 0         // kW/m² absorbed now by the hottest part
    var peakHeatFluxKW: Double = 0
    var events: [String] = []
    var parts: [FlightPartInfo] = []
    var idle = true
    var engineOn: [Bool] = []
    var engineEnabled: [Bool] = []
    // manual flight (Juno-style controls)
    var autopilot = true
    var manual = false
    var manualPending = false
    var throttleCmd: Double = 0
    var throttleActual: Double = 0
    var rcsOn = true
    var rcsGasPct: Double = 100        // RCS N₂ left in the flown vehicle's RCS tanks (% of their capacity)
    var rcsGasKg: Double = 0
    var rcsAlert = ""                  // "", "RCS LOW", "RCS EMPTY", "NO RCS TANK" (shown while flying manually)
    var lock = ""                      // "PROGRADE" / "RETROGRADE" hold, "" = target
    var targetRollDeg: Double = 0
    var targetPitchDeg: Double = 90
    var targetHeadingDeg: Double = 90
    var nextStage: String? = nil       // STAGE button label, nil = nothing left
    var maxWarp: Double = 20
    var ringsShown = false
    var ringsToggle = false
    var fine = false
    var flying = false
    // orbital mechanics (GameEngine+Orbit)
    var orbitInfo = OrbitReadout()
    var warpLevels: [Double] = [1, 5, 20, 50]

    static func phaseName(_ p: String) -> String {
        switch p {
        case "idle": return "READY"
        case "prelaunch": return "IGNITION"
        case "vertical": return "LIFTOFF"
        case "pitchKick": return "PITCH KICK"
        case "gravityTurn": return "GRAVITY TURN"
        case "guidedAscent": return "CLOSED-LOOP ASCENT"
        case "mecoCoast": return "MECO"
        case "s2Coast": return "STAGE SEPARATION"
        case "s2Burn": return "SECOND STAGE BURN"
        case "secoCoast": return "SECO · COAST"
        case "circCoast": return "COAST TO APOAPSIS"
        case "circBurn": return "CIRCULARIZATION"
        case "done": return "PAYLOAD DEPLOYED"
        case "nodeCoast": return "COAST TO BURN"
        case "nodeBurn": return "MANEUVER BURN"
        case "manual": return "MANUAL"
        case "breakup": return "VEHICLE BREAKUP"
        default: return p.uppercased()
        }
    }
}

/// SwiftUI-facing state. Updated by `GameEngine` at ~10 Hz (telemetry) or on events.
final class GameUIModel: ObservableObject {
    @Published var enginePlaced = false
    /// Engine the test stand fires (picked in StandEnginePicker; the tray drags this one onto the stand).
    @Published var standEngine: EngineModel = .raptor3
    /// Engine picker sheet over the stand (opened from the tray, or by Pot tapping the test stand building).
    @Published var showStandPicker = false
    @Published var engineSelected = false
    @Published var running = false
    @Published var starting = false
    @Published var telemetry = Telemetry()
    @Published var throttle: Double = 1.0
    @Published var altitudeSlider: Double = 0      // 0..1, 1 = vacuum
    @Published var gimbalMode = false
    @Published var gimbalPattern: GimbalPattern = .none
    @Published var dragging = false
    @Published var dragSnaps = false
    @Published var qualityName = "High"
    @Published var fps: Double = 60
    /// Fixed-step clock health for the FPS overlay ("" = nothing to report). Formatted by GameEngine.pushUI.
    @Published var simHealth = ""
    /// Set when the renderer's required core could not start (RendererError); the UI shows RenderErrorCard.
    @Published var renderError: String?
    @Published var gpuMs: Double = 0
    @Published var thermalName = "OK"
    @Published var showHint = true
    @Published var outdoor = true
    @Published var uiHidden = false
    // TV-1 (launch pad site)
    @Published var site = "stand"                 // "stand", "pad", "hangar"
    @Published var tv1 = TV1Telemetry()
    @Published var tv1Autopilot = true
    @Published var tv1AssistAttitude = true
    @Published var tv1AssistHover = false
    @Published var tv1Translate = false              // manual: stick → RCS translation instead of rotation
    @Published var tv1Profile: FlightProfile = .tenK
    @Published var tv1Scenario: TestScenario = .nominal
    /// Test-stand fault armed for the next start (shown under the fault buttons), empty = none.
    @Published var standFault = ""
    @Published var tv1LandAtPad = false
    // TSR launch pad
    @Published var tsr = TSRUIState()
    @Published var tsrSelected: String? = nil
    @Published var showMainMenu = false
    @Published var tsrMapBlend: Double = 0              // 0 flight camera … 1 whole-Earth map
    @Published var tsrMarkers: [TSRMarker] = []
    @Published var tsrMarkerPicked: String? = nil       // marker tapped (shows TAKE CONTROL)               // title screen (fresh launch; MENU button returns to it)
    @Published var tsrSelectedAnchor: CGPoint? = nil  // screen point (view points) of the tapped part, for its bubble
    @Published var tsrWarp: Double = 1
    @Published var tsrRingMarkers: [RingMarker] = []      // steering-ring knobs / nose / prograde (view points)
    @Published var tsrTranslate = false                   // manual: RCS translation pad shown
    @Published var cameraMode = 0                 // 0 = MAIN, then the vehicle's mounts
    // BUILDER (Mega Bay)
    @Published var builder = BuilderUIState()
    @Published var builderHandles: [BuilderHandle] = []
    @Published var builderNodes: [BuilderNodeMarker] = []
    /// Entering the builder: "New rocket / Load saved rocket / Continue" card (Ren build-189 feedback).
    @Published var builderStart = false
    @Published var builderGizmo: BuilderGizmo? = nil
    /// Title flow: "welcome" (space backdrop + PLAY), "choice" (BUILDER / LAUNCH), "launch" (site + vehicle),
    /// "settings"; nil = in game.
    @Published var menuStage: String? = nil
    /// Building tapped on the site ("megabay", "stand", "tsrpad"): camera glides to it, a card offers its action.
    @Published var buildingFocus: String? = nil
    @Published var cameraNames: [String] = ["MAIN", "ENGINE"]
    /// EXPLORE (GameEngine+Explore): the spot being explored (ExploreSpot raw value, nil = not exploring), Pot's
    /// status line, first-person view, and the time of day (hours, Engine/SkyClock.swift).
    @Published var explore: String? = nil
    @Published var inCabin = false                     // Pot inside a crew cabin (GameEngine+Cabin)
    @Published var craftHasCabin = false               // the flown craft has a crew cabin (flight HUD: Go inside)
    @Published var exploreInfo = ""
    @Published var potFirstPerson = false
    @Published var timeOfDay: Double = 10.6

    /// Slider → altitude (m). Quadratic so low altitudes get resolution; last 3 % = vacuum.
    static func altitude(forSlider t: Double) -> (Double, Bool) {
        if t >= 0.97 { return (120_000, true) }
        let u = t / 0.97
        return (120_000 * u * u, false)
    }
}
