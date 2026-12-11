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
        let now = CACurrentMediaTime()
        // the first frames after loading into a scene or changing tier carry one-off costs (textures and buffers
        // touched for the first time, the terrain streaming in): they say nothing about the steady frame time
        if graceFrames > 0 { graceFrames -= 1; return }
        gpuTimes.append(t)
        if gpuTimes.count > 45 { gpuTimes.removeFirst(gpuTimes.count - 45) }
        // far over budget (the planet on a hot phone): step down after 15 frames instead of sitting through 45 slow
        // ones (3 s of stutter at 14 fps) for each step
        if gpuTimes.count >= 15 && quality > 0 && now - lastQualityChange > 0.75 {
            let recent = gpuTimes.suffix(15).reduce(0, +) / 15
            if recent > 0.022 {
                stepQuality(-1, now)
                return
            }
        }
        guard gpuTimes.count >= 45 else { rememberSettledQuality(now); return }
        let avg = gpuTimes.reduce(0, +) / Double(gpuTimes.count)
        if avg > 0.0135 && quality > 0 && now - lastQualityChange > 1.5 {
            stepQuality(-1, now)
        } else if avg < 0.0080 && quality < min(QualityLevel.levels.count - 1, thermalCap) {
            if goodSince == 0 { goodSince = now }
            if now - goodSince > 6 && now - lastQualityChange > 10 {
                stepQuality(1, now)
            }
        } else {
            goodSince = now
        }
        rememberSettledQuality(now)
    }

    private func stepQuality(_ d: Int, _ now: CFTimeInterval) {
        quality = max(0, min(QualityLevel.levels.count - 1, quality + d))
        lastQualityChange = now
        gpuTimes.removeAll()
        goodSince = now
        graceFrames = 10
    }

    // MARK: start each kind of scene at the tier it settled on last time

    /// 0 hangar / indoors, 1 on the planet's surface (terrain, sea, grass, trees, clouds), 2 everything else (the Moon,
    /// high up, in orbit). The planet costs several times what the Moon does, so each keeps its own tier.
    static func sceneKind(_ fs: FrameState) -> Int {
        if !fs.outdoor { return 0 }
        if fs.moonSurface == nil, fs.earthCentre != nil, fs.cameraAltitude < 2_500, fs.siteFade > 0.99 { return 1 }
        return 2
    }

    private static func settledKey(_ c: Int) -> String { "renderer.settledQuality.\(c)" }

    /// Called once per frame with the frame's scene. Entering another kind of scene (loading onto the planet, landing
    /// on the Moon) starts it straight at the tier it held last time on this phone, instead of at Medium and then
    /// stepping down through seconds of slow frames: the same picture it ends up at anyway, without the stutter.
    func noteScene(_ fs: FrameState) {
        let c = Renderer.sceneKind(fs)
        guard c != sceneClass else { return }
        sceneClass = c
        settledSince = 0
        graceFrames = 20
        gpuTimes.removeAll()
        guard GameSettings.fixedQualityIndex == nil, !isSimulator else { return }
        let d = UserDefaults.standard
        guard d.object(forKey: Renderer.settledKey(c)) != nil else { return }
        let q = min(max(d.integer(forKey: Renderer.settledKey(c)), 0), min(QualityLevel.levels.count - 1, thermalCap))
        if q != quality {
            quality = q
            lastQualityChange = CACurrentMediaTime()
            goodSince = lastQualityChange
        }
    }

    /// A tier the scene has held for 12 s (cool phone or warm) is the one to start at next time.
    private func rememberSettledQuality(_ now: CFTimeInterval) {
        guard sceneClass >= 0 else { return }
        if now - lastQualityChange < 12 { settledSince = 0; return }
        if settledSince == quality + 1 { return }        // already stored for this tier
        settledSince = quality + 1
        UserDefaults.standard.set(quality, forKey: Renderer.settledKey(sceneClass))
    }
}
