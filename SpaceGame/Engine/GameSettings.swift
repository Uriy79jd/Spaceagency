import Foundation

/// Player settings (Settings screen), persisted in UserDefaults and read live by the renderer, camera, audio and UI.
/// Foundation only: the SwiftUI screen binds to the same keys with @AppStorage.
enum GameSettings {
    enum Key {
        static let quality = "set.quality"            // "auto", "low", "mid", "high"
        static let fpsCap = "set.fpsCap"              // 30 / 60
        static let hdr = "set.hdr"                    // Bool: EDR (HDR) output where the display supports it (on by default)
        static let music = "musicVolume"              // 0…1 (SynthAudio reads it at launch)
        static let sfx = "sfxVolume"                  // 0…1
        static let haptics = "set.haptics"            // Bool
        static let uiScale = "set.uiScale"            // "small", "medium", "large"
        static let units = "set.units"                // "metric", "imperial"
        static let cameraSensitivity = "set.camSens"  // 0.5…2
        static let showFPS = "set.showFPS"            // Bool
        static let joysticks = "set.joysticks"        // Bool: on-screen flight sticks (manual flight), off by default
        static let breakups = "set.breakups"          // Bool: structural breakups (on by default)
        static let fuelSlosh = "set.fuelSlosh"        // Bool: lateral fuel slosh (off by default)
        static let panelPrefix = "panel."             // + panel id → "x,y" (moved panels)
    }

    private static var d: UserDefaults { .standard }

    static var quality: String { d.string(forKey: Key.quality) ?? "auto" }
    /// Fixed quality tier index (0 Low, 1 Medium, 2 High), nil = automatic (GPU time / thermal driven).
    static var fixedQualityIndex: Int? {
        switch quality {
        case "low": return 0
        case "mid": return 1
        case "high": return 2
        default: return nil
        }
    }
    static var fpsCap: Int { let v = d.integer(forKey: Key.fpsCap); return v == 30 ? 30 : 60 }
    /// HDR / EDR output (Settings → Graphics). On by default; the renderer still falls back to SDR when the display
    /// has no EDR headroom, on the Low tier and in Low Power Mode (Renderer+HDR).
    static var hdr: Bool { d.object(forKey: Key.hdr) as? Bool ?? true }
    /// Potential EDR headroom of the screen the game runs on (1 = SDR only). Written by MetalView (UIKit) when the view
    /// is made; Settings reads it to say whether the HDR toggle can do anything here.
    static var displayPotentialHeadroom: Double = 1
    static var haptics: Bool { d.object(forKey: Key.haptics) as? Bool ?? true }
    static var uiScaleName: String { d.string(forKey: Key.uiScale) ?? "medium" }
    /// Multiplier for UI sizes (fonts, paddings, panel widths).
    static var uiScale: Double {
        switch uiScaleName {
        case "small": return 0.86
        case "large": return 1.16
        default: return 1.0
        }
    }
    static var imperial: Bool { d.string(forKey: Key.units) == "imperial" }
    static var cameraSensitivity: Double {
        let v = d.object(forKey: Key.cameraSensitivity) as? Double ?? 1
        return min(max(v, 0.4), 2.5)
    }
    static var showFPS: Bool { d.object(forKey: Key.showFPS) as? Bool ?? false }
    static var joysticks: Bool { d.object(forKey: Key.joysticks) as? Bool ?? false }
    /// Structural breakups (Settings → Flight physics). Off: the structure never fails — FlightSim.applyStructuralBreakups.
    static var structuralBreakups: Bool { d.object(forKey: Key.breakups) as? Bool ?? true }
    /// Fuel slosh (Settings → Flight physics), off by default — also for installs that saved settings before the
    /// toggle existed (new key). Off: propellant rides rigidly sideways; ullage settling for engine starts stays.
    static var fuelSlosh: Bool { d.object(forKey: Key.fuelSlosh) as? Bool ?? false }

    /// Forget every moved panel position (Settings → Reset panel layout).
    static func resetPanels() {
        for k in d.dictionaryRepresentation().keys where k.hasPrefix(Key.panelPrefix) { d.removeObject(forKey: k) }
        NotificationCenter.default.post(name: GameSettings.panelsReset, object: nil)
    }
    static let panelsReset = Notification.Name("GameSettings.panelsReset")

    // MARK: units

    static func distance(_ m: Double) -> String {
        if imperial {
            let ft = m * 3.28084
            return ft >= 5280 * 10 ? String(format: "%.0f mi", ft / 5280) : (ft >= 5280 ? String(format: "%.1f mi", ft / 5280) : String(format: "%.0f ft", ft))
        }
        return m >= 10_000 ? String(format: "%.0f km", m / 1000) : (m >= 1000 ? String(format: "%.1f km", m / 1000) : String(format: "%.1f m", m))
    }
    /// Altitude readout (km / mi, one decimal below 10).
    static func altitude(_ m: Double) -> String {
        let v: Double = imperial ? m / 1609.344 : m / 1000
        return String(format: v < 10 ? "%.1f %@" : "%.0f %@", v, imperial ? "mi" : "km")
    }
    static func length(_ m: Double) -> String {
        imperial ? String(format: "%.1f ft", m * 3.28084) : String(format: "%.2f m", m)
    }
    static func mass(_ kg: Double) -> String {
        if imperial {
            let lb = kg * 2.20462
            return lb >= 20_000 ? String(format: "%.0f klb", lb / 1000) : String(format: "%.0f lb", lb)
        }
        return kg >= 10_000 ? String(format: "%.1f t", kg / 1000) : String(format: "%.0f kg", kg)
    }
    static func force(_ n: Double) -> String {
        imperial ? String(format: "%.0f klbf", n * 0.2248089431 / 1000) : String(format: "%.0f kN", n / 1000)
    }
    static func speed(_ ms: Double) -> String {
        imperial ? String(format: "%.0f mph", ms * 2.23694) : String(format: "%.0f m/s", ms)
    }
    static func deltaV(_ ms: Double) -> String {
        imperial ? String(format: "%.0f ft/s", ms * 3.28084) : String(format: "%.0f m/s", ms)
    }
}
