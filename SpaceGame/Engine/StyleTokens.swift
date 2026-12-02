import Foundation
import simd

/// Colours shared by the SwiftUI theme AND the renderer (steering rings, ring markers), so a re-theme changes both
/// at once (Ren rule: one source of truth). UI/Theme.swift builds its Colors from these; nothing else defines them.
enum StyleTokens {
    static let accent = SIMD3<Double>(0.12, 0.55, 1.0)        // blue: pitch ring, tap pulse, primary
    static let accentBright = SIMD3<Double>(0.10, 0.86, 1.0)
    static let warn = SIMD3<Double>(1.0, 0.55, 0.10)          // orange: heading ring
    static let danger = SIMD3<Double>(0.92, 0.22, 0.20)       // retrograde
    static let good = SIMD3<Double>(0.16, 0.74, 0.42)         // green: prograde
    static let neutral = SIMD3<Double>(1.0, 1.0, 1.0)         // current nose

    /// Steering-ring colour table (index = Vec4.w integer part in FrameState.steeringRings): pitch, heading, nose,
    /// prograde, retrograde. Renderer → RingUniforms.colors.
    static let ringColors: [SIMD3<Double>] = [accent, warn, neutral, good, danger]
    /// Ring line width as a fraction of the screen height (≈ 2.2 pt on a 375 pt tall phone), and HDR brightness.
    static let ringWidth: Double = 0.006
    static let ringBrightness: Double = 2.2
}
