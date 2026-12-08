import Foundation
import simd
import CoreGraphics

// Manual flight on the GameEngine side (Ren 2026-12-02, Juno-style): the UI's throttle / stage / AP / RCS /
// translate / roll / stick inputs (any of them hands off from the autopilot), the in-world steering rings (blue
// vertical = pitch, orange horizontal = heading, built each frame around the controlled vehicle and drawn by the
// renderer as glowing constant-width lines), their screen markers (target knobs, nose, prograde, retrograde) and the
// ring drag (finger → nearest ring angle, 5° detents or 1° fine, magnet to prograde / retrograde) with its tick +
// click feedback through UIFeedback. The sim (FlightSim manual extension) owns the controller.

enum SteeringRing: Equatable { case pitch, heading }

/// Screen marker on / around the steering rings (view points, top-left origin).
struct RingMarker: Equatable, Identifiable {
    var id: String                 // "pitch", "heading", "nose", "pro", "retro"
    var x: Double
    var y: Double
}

/// This frame's ring geometry in render space (for drawing, markers and hit tests).
struct RingFrame {
    var center: DVec3              // world
    var radius: Double
    var up: DVec3
    var north: DVec3
    var east: DVec3
    var fwd: DVec3                 // horizontal direction of the target heading
    var targetHeadingDeg: Double
}

extension GameEngine {
    // MARK: state the HUD reads

    /// Steering rings are on screen: manual flight (or AP off on the pad) or the eye toggle, flight camera only.
    var ringsShown: Bool {
        guard tsrMode, let f = tsr else { return false }
        if camera.mapBlend > 0.3 { return false }
        if tsrFocus != nil && tsrFocus != f.controlledBody.name { return false }
        return f.manual != nil || f.manualPending || ringsToggle
    }

    /// Largest time warp allowed now: manual flight keeps 1× while an engine burns or below 70 km; 50× only on a
    /// coast above 70 km in any mode.
    func tsrMaxWarp(_ f: FlightSim) -> Double {
        if f.canWarpOnRails { return max(50, f.railsWarpLimit) }   // on-rails warp in space (FlightSim+Orbit)
        let b = f.controlledBody
        let coastingHigh = !f.controlledThrusting && b.altitude > 70_000
        if f.manual != nil && !coastingHigh { return 1 }
        return coastingHigh ? 50 : 20
    }

    // MARK: inputs (each one hands off from the autopilot)

    /// Run `edit` on the manual input, taking the controls from the autopilot first (seeded from the current state).
    /// Before liftoff it only arms manual (the hold-down sequence still runs) and returns false.
    @discardableResult
    func tsrManual(_ edit: (inout ManualInput) -> Void) -> Bool {
        guard let f = tsr else { return false }
        if f.manual == nil {
            f.setAutopilot(false)
            if f.manual == nil { pushTSR(f); return false }
        }
        if var m = f.manual {
            edit(&m)
            f.manual = m
        }
        pushTSR(f)
        return true
    }

    /// Eye toggle: rings on screen with the autopilot flying too (manual flight always shows them).
    func tsrToggleRings() {
        ringsToggle.toggle()
        if let f = tsr { pushTSR(f) }
    }

    /// Fine ring detents (1° instead of 5°, roll 5° steps).
    func tsrToggleFine() {
        ringFine.toggle()
        if let f = tsr { pushTSR(f) }
    }

    func tsrSetAutopilot(_ on: Bool) {
        guard let f = tsr else { return }
        f.setAutopilot(on)
        if on { ringDragging = nil }
        pushTSR(f)
    }

    func tsrSetThrottle(_ v: Double) { tsrManual { $0.throttle = min(max(v, 0), 1) } }
    func tsrSetStick(_ v: SIMD2<Double>) {
        tsrManual { m in
            m.stick.x = v.y          // stick up = pitch up
            m.stick.y = v.x          // stick right = heading right
        }
    }
    func tsrSetRollRate(_ r: Double) { tsrManual { $0.stick.z = r } }
    func tsrSetTranslate(_ v: DVec3) { tsrManual { $0.translate = v } }
    func tsrSetRCS(_ on: Bool) {
        guard let f = tsr else { return }
        if f.manual == nil {
            // RCS valves without leaving the autopilot (it simply loses the jets)
            for t in f.thrusters { _ = f.setEnabled(t.id, on) }
            pushTSR(f)
            return
        }
        // the valves follow the toggle too: closed by an autopilot-time toggle they used to stay closed, so RCS on in
        // manual flight fired nothing (Ren 2026-12-08: "RCS still does not work")
        for t in f.thrusters where t.enabled != on { t.enabled = on; t.duty = 0 }
        tsrManual { $0.rcs = on }
    }

    /// Roll the target one detent (15°, 5° in fine mode) left (−1) or right (+1).
    func tsrRollStep(_ dir: Double) {
        let step: Double = ringFine ? 5 : 15
        tsrManual { m in
            var r: Double = ((m.targetRollDeg + dir * step) / step).rounded() * step
            if r > 180 { r -= 360 }
            if r <= -180 { r += 360 }
            m.targetRollDeg = r
        }
    }

    /// STAGE button: launch on the pad, then separation / fairing / payload. Returns what happened.
    @discardableResult
    func tsrStage() -> String? {
        guard let f = tsr else { return nil }
        let r = f.stage()
        pushTSR(f)
        return r
    }

    /// What STAGE does next (button label), nil = nothing left.
    func tsrNextStage(_ f: FlightSim) -> String? {
        if f.phase == "idle" { return "LAUNCH" }
        guard f.tPlus != nil else { return nil }
        if f.bodyU == nil { return "STAGE" }
        if f.fairing == "attached" { return "FAIRING" }
        if !f.payloadSep && f.fairing == "separated" { return "DEPLOY" }
        return nil
    }

    // MARK: rings (geometry, drawing, markers)

    /// Ring frame around the controlled vehicle (render space), nil when the rings are hidden.
    func tsrRingFrame(_ f: FlightSim) -> RingFrame? {
        guard ringsShown else { return nil }
        let b = f.controlledBody
        let lf = FlightSim.localFrame(b.comWorld)
        let up: DVec3 = simd_normalize(OrbitFrames.padVector(lf.up, time: f.time))
        let north: DVec3 = simd_normalize(OrbitFrames.padVector(lf.north, time: f.time))
        let east: DVec3 = simd_normalize(OrbitFrames.padVector(lf.east, time: f.time))
        let center: DVec3 = tsrWorld(OrbitFrames.padPosition(b.comWorld, time: f.time))
        let camDist: Double = simd_length(center - camera.eye)
        // sized to frame the craft (Juno), never smaller than ~6 % of the view
        let radius: Double = max(0.6 * b.length, 0.06 * camDist)
        let hdg: Double = f.manual?.targetHeadingDeg ?? f.noseAngles.headingDeg
        let hr: Double = hdg * Double.pi / 180
        let fwd: DVec3 = north * cos(hr) + east * sin(hr)
        return RingFrame(center: center, radius: radius, up: up, north: north, east: east, fwd: fwd, targetHeadingDeg: hdg)
    }

    /// Render-space unit direction of (pitch, heading) in a ring frame.
    static func ringDirection(_ rf: RingFrame, _ a: AttitudeAngles) -> DVec3 {
        let p: Double = a.pitchDeg * Double.pi / 180
        let h: Double = a.headingDeg * Double.pi / 180
        let horiz: DVec3 = rf.north * cos(h) + rf.east * sin(h)
        return rf.up * sin(p) + horiz * cos(p)
    }

    /// Point on the pitch ring at angle θ (deg, from the target heading toward up).
    static func pitchRingPoint(_ rf: RingFrame, _ thetaDeg: Double) -> DVec3 {
        let t: Double = thetaDeg * Double.pi / 180
        let d: DVec3 = rf.fwd * cos(t) + rf.up * sin(t)
        return rf.center + d * rf.radius
    }

    /// Point on the heading ring at heading h (deg).
    static func headingRingPoint(_ rf: RingFrame, _ hDeg: Double) -> DVec3 {
        let h: Double = hDeg * Double.pi / 180
        let d: DVec3 = rf.north * cos(h) + rf.east * sin(h)
        return rf.center + d * rf.radius
    }

    /// Line segments (pairs of camera-relative points, w = colour index + 0.999 × alpha) for the renderer, and the
    /// screen markers for the HUD. Called every frame from the frame build.
    func tsrSteeringRings(_ f: FlightSim, cam: DVec3, view: float4x4) -> [Vec4] {
        guard let rf = tsrRingFrame(f) else {
            ringFrame = nil
            if !ui.tsrRingMarkers.isEmpty { ui.tsrRingMarkers = [] }
            return []
        }
        ringFrame = rf
        var out: [Vec4] = []
        out.reserveCapacity(640)
        func seg(_ a: DVec3, _ b: DVec3, _ colour: Double, _ alpha: Double) {
            let w = Float(colour + 0.999 * min(max(alpha, 0), 1))
            out.append(Vec4((a - cam).float, w))
            out.append(Vec4((b - cam).float, w))
        }
        let n = 240
        for i in 0..<n {
            let a0: Double = Double(i) * 360 / Double(n), a1: Double = Double(i + 1) * 360 / Double(n)
            seg(GameEngine.pitchRingPoint(rf, a0), GameEngine.pitchRingPoint(rf, a1), 0, 1)
            seg(GameEngine.headingRingPoint(rf, a0), GameEngine.headingRingPoint(rf, a1), 1, 1)
        }
        // Juno look (Ren 13:08): just the two thin rings, no ticks or spokes; the nose / prograde / retrograde and
        // the target handles are small flat chevrons drawn by the HUD (Theme.SteeringMarker)
        let b = f.controlledBody
        let noseW: DVec3 = simd_normalize(OrbitFrames.padVector(simd_act(b.orientation, DVec3(0, 1, 0)), time: f.time))
        var markers: [RingMarker] = []
        if let pg = f.prograde {
            let d: DVec3 = GameEngine.ringDirection(rf, pg.angles)
            if let p = tsrProject(rf.center + d * rf.radius - cam, view: view) { markers.append(marker("pro", p)) }
            if let p = tsrProject(rf.center - d * rf.radius - cam, view: view) { markers.append(marker("retro", p)) }
        }
        if let p = tsrProject(rf.center + noseW * rf.radius - cam, view: view) { markers.append(marker("nose", p)) }
        let tgt = AttitudeAngles(pitchDeg: f.manual?.targetPitchDeg ?? f.noseAngles.pitchDeg, headingDeg: rf.targetHeadingDeg)
        let td: DVec3 = GameEngine.ringDirection(rf, tgt)
        if let p = tsrProject(rf.center + td * rf.radius - cam, view: view) { markers.append(marker("pitch", p)) }
        if let p = tsrProject(rf.center + rf.fwd * rf.radius - cam, view: view) { markers.append(marker("heading", p)) }
        if markers != ui.tsrRingMarkers { ui.tsrRingMarkers = markers }
        ringCentre = Vec4((rf.center - cam).float, Float(rf.radius))
        return out
    }

    private func marker(_ id: String, _ p: CGPoint) -> RingMarker {
        RingMarker(id: id, x: (Double(p.x) * 2).rounded() / 2, y: (Double(p.y) * 2).rounded() / 2)
    }

    // MARK: ring drag

    /// One-finger pan began at `p` (view points): true = it grabbed a ring or a target handle, and the pan owns the
    /// gesture until lift (no camera orbit). Handles win within 44 pt, the ring lines within 30 pt; anywhere else
    /// the pan orbits the camera. Nothing moves on touch-down: the drag is relative (see ringPanMoved).
    func ringPanBegan(at p: CGPoint) -> Bool {
        guard let rf = ringFrame, let f = tsr else { return false }
        var best: (SteeringRing, Double)? = nil
        for m in ui.tsrRingMarkers where m.id == "pitch" || m.id == "heading" {
            let d: Double = hypot(m.x - Double(p.x), m.y - Double(p.y))
            if d < 44 && (best == nil || d < best!.1) { best = (m.id == "pitch" ? .pitch : .heading, d) }
        }
        let dp = nearestOnRing(.pitch, rf, p)
        let dh = nearestOnRing(.heading, rf, p)
        if best == nil {
            if dp.dist < 30 && dp.dist <= dh.dist { best = (.pitch, dp.dist) } else if dh.dist < 30 { best = (.heading, dh.dist) }
        }
        guard let pick = best else { return false }
        ringDragging = pick.0
        ringLastDetent = Int.min
        // grab offset: remember where on the ring the finger is and where the target is; moves add the finger's
        // travel along the ring to the target (1:1, no jump to the touch point)
        let cur = f.manual.map { AttitudeAngles(pitchDeg: $0.targetPitchDeg, headingDeg: $0.targetHeadingDeg) } ?? f.noseAngles
        switch pick.0 {
        case .heading:
            ringLastFingerAngle = dh.angle
            ringDragValue = cur.headingDeg
        case .pitch:
            ringLastFingerAngle = dp.angle
            ringDragValue = cur.pitchDeg               // θ on the pitch ring (from the target heading toward up)
        }
        ringLastDetent = Int((ringDragValue / (ringFine ? 1 : 5)).rounded(.down))
        UIFeedback.play(.tap)
        return true
    }

    func ringPanMoved(to p: CGPoint) {
        guard let ring = ringDragging, let rf = ringFrame, let f = tsr else { return }
        let hit = nearestOnRing(ring, rf, p)
        // finger travel along the ring since the last move (unwrapped to ±180°), added to the dragged value
        var dA: Double = hit.angle - ringLastFingerAngle
        if dA > 180 { dA -= 360 }
        if dA < -180 { dA += 360 }
        ringLastFingerAngle = hit.angle
        ringDragValue += dA
        let step: Double = ringFine ? 1 : 5
        // soft detents: within 25 % of a step the value rests on the detent, otherwise it follows the finger exactly
        let nearest: Double = (ringDragValue / step).rounded() * step
        let value: Double = abs(ringDragValue - nearest) < 0.25 * step ? nearest : ringDragValue
        var lock: ManualLock = .none
        var target: AttitudeAngles
        var detentValue: Double
        let cur = f.manual.map { AttitudeAngles(pitchDeg: $0.targetPitchDeg, headingDeg: $0.targetHeadingDeg) } ?? f.noseAngles
        switch ring {
        case .heading:
            var h: Double = value.truncatingRemainder(dividingBy: 360)
            if h < 0 { h += 360 }
            target = AttitudeAngles(pitchDeg: cur.pitchDeg, headingDeg: h)
            detentValue = h
        case .pitch:
            var th: Double = value.truncatingRemainder(dividingBy: 360)
            if th > 180 { th -= 360 }
            if th <= -180 { th += 360 }
            if abs(th) <= 90 {
                target = AttitudeAngles(pitchDeg: th, headingDeg: rf.targetHeadingDeg)
            } else {
                // over the top: the same ring plane seen from the other side (heading flips, pitch mirrors)
                var h: Double = rf.targetHeadingDeg + 180
                if h >= 360 { h -= 360 }
                target = AttitudeAngles(pitchDeg: (th > 0 ? 180 : -180) - th, headingDeg: h)
            }
            detentValue = target.pitchDeg
        }
        // magnet: within 4° (2° fine) of prograde / retrograde the target snaps onto it and then follows it
        if let pg = f.prograde {
            let mag: Double = ringFine ? 2 : 4
            let td: DVec3 = GameEngine.ringDirection(rf, target)
            let pd: DVec3 = GameEngine.ringDirection(rf, pg.angles)
            let c: Double = simd_dot(td, pd)
            let lim: Double = cos(mag * Double.pi / 180)
            if c >= lim { target = pg.angles; lock = .prograde } else if -c >= lim { target = FlightSim.retrograde(pg.angles); lock = .retrograde }
        }
        // a tick each time the value crosses a detent (5° / 1° fine), the snap sound when it locks on
        let detent = Int((ringDragValue / step).rounded(.down))
        _ = detentValue
        if lock != .none {
            if ringLastLock != lock { UIFeedback.play(.snap) }
        } else if detent != ringLastDetent && ringLastDetent != Int.min {
            let frac: Double = ring == .heading ? detentValue / 360 : (detentValue + 90) / 180
            UIFeedback.play(.detent, pitch: 0.8 + 0.5 * frac)
        }
        ringLastDetent = detent
        ringLastLock = lock
        tsrManual { m in
            m.targetPitchDeg = target.pitchDeg
            m.targetHeadingDeg = target.headingDeg
            m.lock = lock
        }
    }

    func ringPanEnded() {
        ringDragging = nil
        ringLastLock = .none
    }

    /// Tap on a ring marker: prograde / retrograde = lock onto it, nose = hold the current attitude. True = consumed.
    func ringTap(at p: CGPoint) -> Bool {
        guard ringFrame != nil, let f = tsr else { return false }
        for m in ui.tsrRingMarkers where m.id == "pro" || m.id == "retro" || m.id == "nose" {
            guard hypot(m.x - Double(p.x), m.y - Double(p.y)) < 26 else { continue }
            if m.id == "nose" {
                let n = f.noseAngles
                tsrManual { $0.targetPitchDeg = n.pitchDeg; $0.targetHeadingDeg = n.headingDeg; $0.lock = .none }
                UIFeedback.play(.tap)
            } else {
                let lock: ManualLock = m.id == "pro" ? .prograde : .retrograde
                tsrManual { $0.lock = lock }
                UIFeedback.play(.snap)
            }
            return true
        }
        return false
    }

    /// Nearest ring angle to a screen point (deg: heading 0…360 for the heading ring, θ 0…360 from the target
    /// heading toward up for the pitch ring) and its screen distance (pt). Samples the ring every 0.25°.
    private func nearestOnRing(_ ring: SteeringRing, _ rf: RingFrame, _ p: CGPoint) -> (angle: Double, dist: Double) {
        let view = camera.viewMatrixRelative()
        let cam = camera.eye
        var best: (Double, Double) = (0, 1e9)
        var i = 0
        while i < 1440 {
            let a: Double = Double(i) * 0.25
            let w: DVec3 = ring == .pitch ? GameEngine.pitchRingPoint(rf, a) : GameEngine.headingRingPoint(rf, a)
            if let s = tsrProject(w - cam, view: view) {
                let d: Double = hypot(Double(s.x - p.x), Double(s.y - p.y))
                if d < best.1 { best = (a, d) }
            }
            i += 1
        }
        return best
    }
}
