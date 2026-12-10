// Renderer+HDR.swift — display output (top-10 #10): EDR (HDR) or SDR each frame, the EDR headroom fed to the AgX
// composite (Post.metal compositeFragment), and the drawable format switch.
//   EDR: CAMetalLayer rgba16Float, wantsExtendedDynamicRangeContent, extended-linear Display P3; AgX's SDR image up to
//        the knee (UI white = SDR white 1.0), the brightest scene light (sun disc, plume, plasma, hot nozzles) extended
//        up to the screen's current headroom.
//   SDR: bgra8Unorm, display-encoded AgX 0…1 (no EDR headroom, Low tier, Low Power Mode, HDR off in Settings,
//        the simulator).
// The CAMetalLayer itself is configured by MetalView (UIKit), through `applyDisplayMode`; the screen's headroom comes
// through `displayHeadroom`. Both are optional: without them the renderer stays SDR.
// Depends on: Renderer stored state (Renderer.swift), GameSettings.hdr, CompositeParams (ShaderTypes.swift).

import Metal
import MetalKit
import simd
import QuartzCore

/// What the drawable shows this frame.
struct DisplayOutput {
    var edr = false
    /// EDR headroom (× SDR white) the tonemapper may use; 1 in SDR.
    var headroom: Float = 1
}

extension Renderer {
    static let edrDrawableFormat = MTLPixelFormat.rgba16Float
    static let sdrDrawableFormat = MTLPixelFormat.bgra8Unorm
    /// Never drive highlights brighter than this many × SDR white, even on a screen that offers more (comfort + bloom
    /// balance; XDR panels report up to 8–16 at low brightness).
    static let maxEDRHeadroom: Float = 8
    /// AgX pre-exposure (calibrated against the previous ACES composite: blacks, mid-grey and highlights within a few %).
    static let agxPreExposure: Float = 1.4

    /// Whether EDR is wanted right now (setting, display, tier, power, resources).
    func wantsEDR(potential: Float) -> Bool {
        guard GameSettings.hdr, !isSimulator, potential > 1.05 else { return false }
        guard quality > 0, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return false }
        return compositeEDRPipeline != nil && applyDisplayMode != nil
    }

    /// Decide SDR / EDR for this frame (before the drawable is taken) and switch the view when it changes. The headroom
    /// is the screen's CURRENT value (it follows the brightness slider and ambient light), eased so it never pops.
    func updateDisplayOutput(_ view: MTKView) -> DisplayOutput {
        let info = displayHeadroom?() ?? (potential: 1, current: 1)
        let want = wantsEDR(potential: info.potential)
        if want != edrActive || view.colorPixelFormat != (want ? Renderer.edrDrawableFormat : Renderer.sdrDrawableFormat) {
            edrActive = want
            view.colorPixelFormat = want ? Renderer.edrDrawableFormat : Renderer.sdrDrawableFormat
            applyDisplayMode?(want)
            edrHeadroom = 1
        }
        guard want else { return DisplayOutput(edr: false, headroom: 1) }
        let cur = min(max(info.current, 1), max(info.potential, 1))
        let target = min(cur, Renderer.maxEDRHeadroom)
        edrHeadroom += (target - edrHeadroom) * 0.08
        return DisplayOutput(edr: true, headroom: max(edrHeadroom, 1))
    }

    /// Composite pipeline matching the drawable the view hands out this frame.
    func drawablePipeline(for format: MTLPixelFormat) -> MTLRenderPipelineState? {
        format == Renderer.edrDrawableFormat ? compositeEDRPipeline : compositeDrawablePipeline
    }

    /// CompositeParams.s: display mode, headroom, AgX look, pre-exposure.
    func displayParams(_ d: DisplayOutput, drawableFormat: MTLPixelFormat) -> Vec4 {
        let edr = d.edr && drawableFormat == Renderer.edrDrawableFormat
        return Vec4(edr ? 1 : 0, edr ? d.headroom : 1, 1, Renderer.agxPreExposure)
    }
}
