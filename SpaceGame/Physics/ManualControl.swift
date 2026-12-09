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
    /// Rate commands −1…1 (optional joysticks / roll buttons): x pitch up, y heading right, z roll right. They move the
    /// target; releasing holds where it is (SAS-style).
    var stick = DVec3.zero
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
    static let maxRate = 0.12                  // rad/s turn-rate cap (~7°/s)
    static let maxRateRCS = 0.06               // rad/s, engines off (RCS / reaction torque only, ~3.4°/s)
    static let maxRateAir = 0.035              // rad/s turn-rate cap at q ≥ 15 kPa (~2°/s; blended from 2 kPa)
    static let maxAccel = 0.15                 // rad/s² handling cap (was 0.06: "I move it and it takes forever"); in the air
                                               // and on a big stack the structural turn budget (structuralAlphaLimit)
                                               // is the real limit — the old flat 0.006 rad/s² q cap is gone
    static let rateGain = 2.5                  // 1/s, rate error → angular acceleration
    static let brakeShare = 0.5                // plan the stop with half the available angular acceleration
    static let wheelAccel = 0.002              // rad/s² reaction-torque trim per axis, after the RCS (was 0.02: it did
                                               // every turn and made the RCS toggle meaningless)
    static let rcsAssist = 0.5                 // engines firing: share of the turn torque the RCS takes while turning
    static let rcsAssistAngle = 1.5 * Double.pi / 180   // … when the error is above this
    static let rcsAssistMinShare = 0.1         // … and the RCS can add at least this share of the gimbal's authority
    static let stickRateDeg = 25.0             // °/s target motion at full stick
    static let rollRateDeg = 20.0              // °/s target roll at full roll input
    static let stageSepDelay = 1.0             // s from the player's MECO to the separation pushers
    static let upperLightDelay = 2.0           // s after separation before the upper stage may light (clear of the booster)
    static let surfaceFrameAltitude = 30_000.0 // m: below, prograde = air-relative velocity; above, orbital
    static let translateShare = 0.5            // share of the summed RCS force a full translation asks for
    // manual gimbal shaping (FlightSim+Manual.manualAttitude → allocateGimbal)
    // (Ren 2026-12-08 "too slow" after b193: middle ground between b192's 25°/s slam and b193's crawl)
    static let gimbalHold = 0.5                // share of the gimbal travel used to hold attitude (stick released)
    static let gimbalFullErr = 10 * Double.pi / 180   // attitude error that asks for the full travel (ring drags)
    static let gimbalAirCut = 0.3              // travel cut at q ≥ 15 kPa (blended from 2 kPa): 70 % of it left
    static let gimbalSlew = 11 * Double.pi / 180      // rad/s command slew (capped by the actuator's own rate)
    static let gimbalLag = 0.06                // s, command low-pass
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
