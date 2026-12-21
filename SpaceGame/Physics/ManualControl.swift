import Foundation
import simd

// Manual flight (Juno-style, Ren 2026-12-02): the player's throttle, target attitude (steering rings), roll, RCS
// translation and stage, read by FlightSim (FlightSim.swift, "manual flight" extension). Foundation + simd only; the
// renderer (steering rings) and the UI (throttle slider, Stage, AP toggle) read and write it through GameEngine.
// `FlightSim.manual == nil` is the autopilot path, untouched (the TSR harness cases stay byte-identical).

/// What the player commands while the autopilot is off.
struct ManualInput: Equatable {
    /// 0…1 of the stage's engines (0 = shut down; any value above 0 runs at least the engine's minimum throttle).
    var throttle: Double = 1
    /// Target nose direction in the local horizon frame of the vehicle: pitch above the horizon (−90…90°), heading
    /// from north, clockwise (0…360°). The attitude controller turns the craft to it and holds it.
    var targetPitchDeg: Double = 90
    var targetHeadingDeg: Double = 90
    /// Roll about the nose relative to the autopilot's roll reference (no jump at handoff), degrees.
    var targetRollDeg: Double = 0
    /// Rate commands −1…1: z roll right (the roll arrows). x / y (compass pitch / heading rates) are no longer set by
    /// the UI: the steer pad and the optional stick turn the target on screen (GameEngine+Manual.steerTurn).
    var stick = DVec3.zero
    /// A roll arrow is held (GameEngine.tsrSetRollRate); on release the target settles where the roll stops.
    var rollHeld = false
    /// 0…1 ramp of the roll lead while an arrow is held (gentle start).
    var rollRamp = 0.0
    /// RCS translation, body axes −1…1 (x, y = nose, z).
    var translate = DVec3.zero
    /// RCS valves on (the RCS toggle). Off: gimbal + reaction torque only.
    var rcs = true
    /// Snapped to prograde / retrograde on the rings: the target follows that vector until the player drags away.
    var lock: ManualLock = .none
}

enum ManualLock: Equatable { case none, prograde, retrograde }

/// A nose direction in the local horizon frame.
struct AttitudeAngles: Equatable {
    var pitchDeg: Double
    var headingDeg: Double
}

enum ManualTuning {
    static let maxRate = 0.12                  // rad/s turn-rate cap (~7°/s) for small and medium turns
    static let maxRateRCS = 0.06               // rad/s, engines off (RCS / reaction torque only, ~3.4°/s)
    // big turns (Camren 2026-12-11: "a big turn like flipping the booster after separation must still work"): the
    // rate and angular-acceleration caps grow with the size of the turn, blended from bigTurnFrom to bigTurnFull
    static let maxRateBig = 0.20               // rad/s (~11.5°/s), engines firing, big turn in thin air
    static let maxRateRCSBig = 0.14            // rad/s (~8°/s), cold gas, big turn (a booster flip in ~25 s)
    static let maxAccelBig = 0.10              // rad/s² cap on a big turn
    static let bigTurnFrom = 5 * Double.pi / 180
    static let bigTurnFull = 60 * Double.pi / 180
    // settling (Camren 2026-12-11: "a small turn should turn it a little, the engine shouldn't gimbal all the way and
    // overturn it"): near the target the commanded rate is settleGain × the error (a 1/settleGain s glide in, no
    // overshoot through the ~0.3 s bell lag) instead of 1.5 × the error
    static let settleGain = 0.8
    // steer pad (GameEngine+Manual, rebuilt Camren 2026-12-21 "touch sensitive"): the target turns the way the finger
    // moves on screen, linearly (no speed-up the further the finger goes): 100 pt = 15°, Fine 100 pt = 4°. A tap on
    // the pad nudges 1° (Fine 0.25°) toward where it was tapped; the optional stick turns the target up to 20°/s.
    static let steerDegPerPt = 0.15
    static let steerFineDegPerPt = 0.04
    static let steerTapDeg = 1.0
    static let steerTapFineDeg = 0.25
    static let steerStickRateDeg = 20.0
    static let steerTickDeg = 2.0              // a soft tick every 2° of turn while dragging (0.5° in Fine)
    // at handover with the nose (near) vertical the target heading is the ascent's downrange direction instead of
    // the noise a straight-up nose gives (Camren 2026-12-21: "pitching downrange it interprets that I want to turn")
    static let verticalSeedPitchDeg = 88.0
    static let maxRateAir = 0.035              // rad/s turn-rate cap at q ≥ 15 kPa (~2°/s; blended from 2 kPa)
    static let maxAccel = 0.06                 // rad/s² angular-acceleration cap anywhere (handling: no rate overshoot)
    static let maxAccelAir = 0.006             // rad/s² angular-acceleration cap at q ≥ 15 kPa (inertial bending of a 1e9 kg·m² stack)
    static let rateGain = 2.5                  // 1/s, rate error → angular acceleration
    static let brakeShare = 0.5                // plan the stop with half the available angular acceleration
    static let wheelAccel = 0.002              // rad/s² reaction-torque trim per axis, after the RCS (was 0.02: it did
                                               // every turn and made the RCS toggle meaningless)
    static let rcsAssist = 0.5                 // engines firing: share of the turn torque the RCS takes while turning
    static let rcsAssistAngle = 1.5 * Double.pi / 180   // … when the error is above this
    static let rcsAssistMinShare = 0.1         // … and the RCS can add at least this share of the gimbal's authority
    static let stickRateDeg = 25.0             // °/s target motion at full stick
    static let rollRateDeg = 20.0              // °/s target roll at full roll input (legacy, unused by the roll arrows)
    static let rollLeadMinDeg = 3.0            // roll arrow held: target lead over the actual roll at the first press…
    static let rollLeadMaxDeg = 25.0           // …growing to this (the roll rate then sits at the rate cap)
    static let rollRampTime = 1.2              // s for the lead to grow (gentle start of a held roll)
    static let stageSepDelay = 1.0             // s from the player's MECO to the separation pushers
    static let upperLightDelay = 2.0           // s after separation before the upper stage may light (clear of the booster)
    static let surfaceFrameAltitude = 30_000.0 // m: below, prograde = air-relative velocity; above, orbital
    static let translateShare = 0.5            // share of the summed RCS force a full translation asks for
    // manual gimbal shaping (FlightSim+Manual.manualAttitude → allocateGimbal)
    static let gimbalHold = 0.25               // share of the gimbal travel used to hold attitude (stick released)
    static let gimbalFullErr = 30 * Double.pi / 180   // attitude error that asks for the full travel (was 10°: a 5°
                                                      // nudge took two thirds of the travel and overturned the stack)
    static let gimbalAirCut = 0.5              // travel cut at q ≥ 15 kPa (blended from 2 kPa)
    static let gimbalSlewShare = 0.5           // command slew as a share of the actuator's rate
    static let gimbalLag = 0.12                // s, command low-pass
}

/// Where a launch happens (sim-side hook for the queued launch-site picker: Earth sites first, other bodies later).
/// OrbitFrames still flies from Starbase only; this is the type the picker and a future configurable frame will share.
struct LaunchLocation: Equatable, Identifiable {
    let id: String
    let name: String
    let body: String                           // "earth" (later "moon", …)
    let latitudeDeg: Double
    let longitudeDeg: Double
    let elevationM: Double

    static let starbase = LaunchLocation(id: "starbase", name: "Starbase, Texas", body: "earth",
                                         latitudeDeg: OrbitFrames.padLatitude * 180 / Double.pi,
                                         longitudeDeg: OrbitFrames.padLongitude * 180 / Double.pi, elevationM: 0)
    /// Sites the sim can fly from today.
    static let available: [LaunchLocation] = [.starbase]
}
