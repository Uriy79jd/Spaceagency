import Foundation

// ONE path for UI feedback (Ren 2026-12-02): every button, toggle, tab, slider detent, steering-ring detent and 3-D
// part tap plays a short game-style sound through the shared SFX synth (SynthAudio, Settings SFX volume) plus a
// light haptic (Settings haptics). The Theme widgets and GameEngine call UIFeedback.play; nothing else makes UI
// sounds. Foundation only: the haptic engine is installed by the UI layer (Theme.swift Haptics.install()).

/// UI sound kinds (each a short synthesized one-shot in SynthDSP).
enum UISound: Int32 {
    case tap = 0          // soft pop with a bit of tone (buttons, menu items, cards, tabs)
    case primary = 1      // bright chime (LAUNCH, STAGE, PLAY)
    case toggleOn = 2     // two quick rising notes
    case toggleOff = 3    // two quick falling notes
    case back = 4         // lower, rounder pop (back / close / dismiss)
    case detent = 5       // tiny tick (ring / slider detents); pitch follows the value
    case snap = 6         // stronger tick with tone (snap to prograde / retrograde, slider end stops)
    case select = 7       // bubbly upward blip (tapping a part in the 3-D scene)

    /// Haptic weight the UI layer maps to a generator.
    var hapticWeight: Int {
        switch self {
        case .detent: return 0             // selection tick
        case .tap, .back, .select, .toggleOn, .toggleOff: return 1   // light impact
        case .snap: return 2               // rigid impact
        case .primary: return 3            // medium impact
        }
    }
}

enum UIFeedback {
    /// The game's single SFX synth (set by GameEngine at start-up).
    static weak var audio: SynthAudio?
    /// Haptic sink installed by the UI layer (UIKit generators live in Theme.swift).
    static var haptic: ((UISound) -> Void)?
    private static var lastTime: [Int32: Double] = [:]
    /// Heavy impact haptic (0…1) installed by the UI layer (Theme.swift Haptics): crash blast waves.
    static var impactHaptic: ((Double) -> Void)?

    /// A blast wave reaching the camera (GameEngine+Crash): heavy impact scaled 0…1 (Settings haptics). Main thread.
    static func impact(_ intensity: Double) {
        guard GameSettings.haptics, let h = impactHaptic else { return }
        let k = min(max(intensity, 0.15), 1)
        if Thread.isMainThread { h(k) } else { DispatchQueue.main.async { h(k) } }
    }

    /// Play a UI sound (+ light haptic). `pitch` (0.5…2) shifts detent / tick sounds (the throttle ticks rise).
    /// Rapid repeats of the same kind closer than 28 ms are dropped (fast drags across many detents).
    static func play(_ s: UISound, pitch: Double = 1, haptic withHaptic: Bool = true) {
        let now = ProcessInfo.processInfo.systemUptime
        if let t = lastTime[s.rawValue], now - t < 0.028 { return }
        lastTime[s.rawValue] = now
        audio?.uiSound(s, pitch: pitch)
        if withHaptic && GameSettings.haptics { haptic?(s) }
    }
}
