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

    static let lbfPerNewton = 0.2248089431
    var thrustLbf: Double { thrustKN * 1000 * Telemetry.lbfPerNewton }
    var sideForceLbf: Double { sideForceKN * 1000 * Telemetry.lbfPerNewton }
}

/// SwiftUI-facing state. Updated by `GameEngine` at ~10 Hz (telemetry) or on events.
final class GameUIModel: ObservableObject {
    @Published var enginePlaced = false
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
    @Published var gpuMs: Double = 0
    @Published var thermalName = "OK"
    @Published var showHint = true
    @Published var outdoor = true
    @Published var uiHidden = false

    /// Slider → altitude (m). Quadratic so low altitudes get resolution; last 3 % = vacuum.
    static func altitude(forSlider t: Double) -> (Double, Bool) {
        if t >= 0.97 { return (120_000, true) }
        let u = t / 0.97
        return (120_000 * u * u, false)
    }
}
