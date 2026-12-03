// Renderer+Quality.swift — adaptive quality: thermal-state cap (updateThermalCap) and GPU-time driven quality
// steps with hysteresis (adaptQuality).
// Depends on: Renderer stored state (gpuTimes, thermalCap, builtQuality …), GameSettings quality levels.
// Moved verbatim from Renderer.swift (organize pass); no behaviour change.

import Metal
import MetalKit
import simd
import QuartzCore

extension Renderer {

    // MARK: quality

    /// Simple thermal tiers: fair → at most Medium, serious/critical → Low.
    func updateThermalCap() {
        thermalCheck += 1
        guard thermalCheck % 30 == 1 else { return }
        let st = ProcessInfo.processInfo.thermalState
        var cap = QualityLevel.levels.count - 1
        var name = "OK"
        switch st {
        case .nominal: cap = QualityLevel.levels.count - 1; name = "OK"
        case .fair: cap = 1; name = "WARM"
        case .serious: cap = 0; name = "HOT"
        case .critical: cap = 0; name = "CRIT"
        @unknown default: cap = 1; name = "?"
        }
        thermalCap = cap
        if quality > cap {
            quality = cap
            lastQualityChange = CACurrentMediaTime()
            gpuTimes.removeAll()
        }
        // GPU time from the command buffer; when the driver reports none (simulator, or a frame whose handler
        // carried no timestamps) show the measured frame interval instead of "0.0 MS"
        lock.lock(); var gms = gpuTimeLatest * 1000; lock.unlock()
        if gms < 0.05 { gms = frameMsAvg }
        DispatchQueue.main.async { [weak self] in
            guard let ui = self?.engine.ui else { return }
            if ui.thermalName != name { ui.thermalName = name }
            if abs(ui.gpuMs - gms) > 0.3 { ui.gpuMs = gms }
        }
    }

    func adaptQuality() {
        // Settings: a fixed tier overrides the automatic one (still capped by the thermal state)
        if let fixed = GameSettings.fixedQualityIndex {
            let q = min(fixed, max(thermalCap, 0))
            if quality != q { quality = q; lastQualityChange = CACurrentMediaTime() }
            return
        }
        lock.lock(); let t = gpuTimeLatest; lock.unlock()
        guard t > 0, !isSimulator else { return }
        gpuTimes.append(t)
        if gpuTimes.count > 45 { gpuTimes.removeFirst(gpuTimes.count - 45) }
        guard gpuTimes.count >= 45 else { return }
        let avg = gpuTimes.reduce(0, +) / Double(gpuTimes.count)
        let now = CACurrentMediaTime()
        if avg > 0.0135 && quality > 0 && now - lastQualityChange > 1.5 {
            quality -= 1
            lastQualityChange = now
            gpuTimes.removeAll()
            goodSince = now
        } else if avg < 0.0080 && quality < min(QualityLevel.levels.count - 1, thermalCap) {
            if goodSince == 0 { goodSince = now }
            if now - goodSince > 6 && now - lastQualityChange > 10 {
                quality += 1
                lastQualityChange = now
                gpuTimes.removeAll()
                goodSince = now
            }
        } else {
            goodSince = now
        }
    }
}
