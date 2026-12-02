import Foundation
import simd

/// Colours shared by the SwiftUI theme AND the renderer (steering rings, ring markers), so a re-theme changes both
/// at once (Ren rule: one source of truth). UI/Theme.swift builds its Colors from these; nothing else defines them.
enum StyleTokens {
    // Juno-modern palette (Ren 2026-12-02 13:08): one cyan accent (#18B4E8), orange secondary
    static let accent = SIMD3<Double>(0.094, 0.706, 0.910)     // cyan #18B4E8: pitch ring, tap pulse, primary
    static let accentBright = SIMD3<Double>(0.36, 0.84, 1.0)
    static let warn = SIMD3<Double>(0.96, 0.60, 0.16)          // orange #F59929: heading ring, secondary accent
    static let danger = SIMD3<Double>(0.95, 0.33, 0.42)        // pink-red: retrograde
    static let good = SIMD3<Double>(0.30, 0.86, 0.45)          // green: prograde
    static let neutral = SIMD3<Double>(1.0, 1.0, 1.0)         // current nose

    /// Steering-ring colour table (index = Vec4.w integer part in FrameState.steeringRings): pitch, heading, nose,
    /// prograde, retrograde. Renderer → RingUniforms.colors.
    static let ringColors: [SIMD3<Double>] = [accent, warn, neutral, good, danger]
    /// Ring line width as a fraction of the screen height (≈ 2.2 pt on a 375 pt tall phone), and HDR brightness.
    /// Juno look (Ren 13:08): thin crisp anti-aliased lines (fraction of the render height ≈ 1.6–1.8 px on a phone),
    /// softly translucent (alpha-blended, not additive), faint glow only; the half behind the craft fades.
    static let ringWidth: Double = 0.0023
    static let ringBrightness: Double = 1.0
    static let ringOpacity: Double = 0.8
    static let ringGlow: Double = 0.14
    static let ringBehindFade: Double = 0.3
}
