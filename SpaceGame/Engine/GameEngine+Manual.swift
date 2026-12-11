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
        // squared response (Camren 2026-12-11 "touchy"): half deflection = a quarter of the rate, full = full
        let c = SIMD2<Double>(v.x * abs(v.x), v.y * abs(v.y))
        tsrManual { m in
            m.stick.x = c.y          // stick up = pitch up
            m.stick.y = c.x          // stick right = heading right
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

    /// Degrees of ring travel for a finger moved `d` points along the drag direction (Camren 2026-12-11: "very
    /// touchy … it should be fine-tuned, but a big turn like a booster flip must still work"): gentle near the start,
    /// faster the further the finger goes. Normal: 20 pt ≈ 3°, 50 pt ≈ 9°, 100 pt ≈ 24°, 200 pt ≈ 72°, 300 pt ≈ 144°.
    /// Fine: 100 pt ≈ 6°. Monotonic in |d|, so the target never runs the other way while the finger keeps going.
    static func ringDragDegrees(_ d: Double, fine: Bool) -> Double {
        let a: Double = abs(d)
        let deg: Double = fine ? (ManualTuning.dragFineLinear * a + ManualTuning.dragFineQuad * a * a)
                               : (ManualTuning.dragLinear * a + ManualTuning.dragQuad * a * a)
        return d < 0 ? -deg : deg
    }

    /// One-finger pan began at `p` (view points): true = it grabbed a ring or a target handle, and the pan owns the
    /// gesture until lift (no camera orbit). Handles win within 44 pt, the ring lines within 30 pt; anywhere else
    /// the pan orbits the camera. Nothing moves on touch-down.
    ///
    /// Why the old drag was twitchy and reversed (Camren 2026-12-11): every move it re-projected the 3-D ring and took
    /// the ring point nearest the finger. Seen nearly edge-on the ring is a thin ellipse, so the nearest point jumped
    /// between its near and far sides (a 180° jump in the finger's ring angle), the camera following the rocket moved
    /// the ring under a still finger, and a pitch drag past vertical flipped the heading by 180°, which rebuilt the
    /// pitch ring facing the other way, so the same finger motion then ran the target backwards.
    /// Now the drag is a screen-space slider frozen at touch-down: the direction the value grows along on screen is
    /// measured once from the ring as it looked then, the finger's travel along that direction maps to degrees
    /// (ringDragDegrees: fine near the start, fast for big turns), and pitch stops at straight up / down instead of
    /// going over the top (turn the orange ring to point the other way).
    func ringPanBegan(at p: CGPoint) -> Bool {
        guard let rf = ringFrame, let f = tsr else { return false }
        var best: (SteeringRing, Double)? = nil
        for m in ui.tsrRingMarkers where m.id == "pitch" || m.id == "heading" {
            let d: Double = hypot(m.x - Double(p.x), m.y - Double(p.y))
            if d < 44 && (best == nil || d < best!.1) { best = (m.id == "pitch" ? .pitch : .heading, d) }
        }
        if best == nil {
            let dp = nearestOnRing(.pitch, rf, p)
            let dh = nearestOnRing(.heading, rf, p)
            if dp.dist < 30 && dp.dist <= dh.dist { best = (.pitch, dp.dist) } else if dh.dist < 30 { best = (.heading, dh.dist) }
        }
        guard let pick = best else { return false }
        let cur = f.manual.map { AttitudeAngles(pitchDeg: $0.targetPitchDeg, headingDeg: $0.targetHeadingDeg) } ?? f.noseAngles
        ringDragging = pick.0
        ringDragFrame = rf
        ringDragStart = p
        switch pick.0 {
        case .heading: ringDragBase = cur.headingDeg
        case .pitch: ringDragBase = clampd(cur.pitchDeg, -90, 90)   // θ on the pitch ring = pitch (no over-the-top)
        }
        ringDragValue = ringDragBase
        ringDragAxis = ringScreenAxis(pick.0, rf, value: ringDragBase)
        ringLastDetent = Int((ringDragValue / (ringFine ? 1 : 5)).rounded(.down))
        ringLastLock = .none
        UIFeedback.play(.tap)
        return true
    }

    /// Unit screen direction (view points, y down) along which the dragged value grows, measured on the ring as it is
    /// on screen now (the knob and a point 2° further along it). Edge-on rings fall back to screen up (pitch) / right
    /// (heading). Straight up the pitch ring's own direction points over the top, so there it is the direction that
    /// pitches toward the target heading, reversed (the finger pulls the knob down toward where the nose should go).
    private func ringScreenAxis(_ ring: SteeringRing, _ rf: RingFrame, value: Double) -> SIMD2<Double> {
        let view = camera.viewMatrixRelative()
        let cam = camera.eye
        var a0: Double = value, a1: Double = value + 2
        if ring == .pitch && value > 88 { a0 = value - 2; a1 = value }   // near vertical: measure on the way down
        let w0: DVec3 = ring == .pitch ? GameEngine.pitchRingPoint(rf, a0) : GameEngine.headingRingPoint(rf, a0)
        let w1: DVec3 = ring == .pitch ? GameEngine.pitchRingPoint(rf, a1) : GameEngine.headingRingPoint(rf, a1)
        if let s0 = tsrProject(w0 - cam, view: view), let s1 = tsrProject(w1 - cam, view: view) {
            let d = SIMD2<Double>(Double(s1.x - s0.x), Double(s1.y - s0.y))
            let len: Double = simd_length(d)
            // under ~0.25 pt per degree the ring is edge-on: its on-screen direction means nothing
            if len > 0.5 { return d / len }
        }
        return ring == .pitch ? SIMD2<Double>(0, -1) : SIMD2<Double>(1, 0)
    }

    func ringPanMoved(to p: CGPoint) {
        guard let ring = ringDragging, let rf = ringDragFrame ?? ringFrame, let f = tsr else { return }
        let travel: Double = Double(p.x - ringDragStart.x) * ringDragAxis.x + Double(p.y - ringDragStart.y) * ringDragAxis.y
        var raw: Double = ringDragBase + GameEngine.ringDragDegrees(travel, fine: ringFine)
        var atStop = false
        if ring == .pitch && abs(raw) > 90 {
            // end stop at straight up / down; re-anchor so pulling back moves the target again at once
            raw = raw > 0 ? 90 : -90
            ringDragBase = raw
            ringDragStart = p
            atStop = true
        }
        ringDragValue = raw
        let step: Double = ringFine ? 1 : 5
        var lock: ManualLock = .none
        var target: AttitudeAngles
        let detentValue: Double
        let cur = f.manual.map { AttitudeAngles(pitchDeg: $0.targetPitchDeg, headingDeg: $0.targetHeadingDeg) } ?? f.noseAngles
        switch ring {
        case .heading:
            var h: Double = raw.truncatingRemainder(dividingBy: 360)
            if h < 0 { h += 360 }
            target = AttitudeAngles(pitchDeg: cur.pitchDeg, headingDeg: h)
            detentValue = h
        case .pitch:
            target = AttitudeAngles(pitchDeg: raw, headingDeg: rf.targetHeadingDeg)
            detentValue = raw
        }
        // magnet: within 3° (1.5° fine) of prograde / retrograde the target snaps onto it and then follows it
        if let pg = f.prograde {
            let mag: Double = ringFine ? 1.5 : 3
            let td: DVec3 = GameEngine.ringDirection(rf, target)
            let pd: DVec3 = GameEngine.ringDirection(rf, pg.angles)
            let c: Double = simd_dot(td, pd)
            let lim: Double = cos(mag * Double.pi / 180)
            if c >= lim { target = pg.angles; lock = .prograde } else if -c >= lim { target = FlightSim.retrograde(pg.angles); lock = .retrograde }
        }
        // a tick each time the value crosses a detent (5° / 1° fine), the snap sound when it locks on, a firm click at
        // the end stop (no snapping to the detents: the target is exactly where the finger puts it)
        let detent = Int((raw / step).rounded(.down))
        if lock != .none {
            if ringLastLock != lock { UIFeedback.play(.snap) }
        } else if atStop {
            if detent != ringLastDetent { UIFeedback.play(.snap) }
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
        ringDragFrame = nil
        ringLastLock = .none
    }

    /// Nudge the target a small step (the cartoony HUD's steering pad, FlightHUD): pitch toward the horizon along
    /// the target heading (−) or up (+), heading left (−) / right (+). 1° a tap (0.25° in fine mode).
    func tsrNudge(pitch dp: Double, heading dh: Double) {
        let k: Double = ringFine ? 0.25 : 1
        tsrManual { m in
            m.lock = .none
            m.targetPitchDeg = clampd(m.targetPitchDeg + dp * k, -90, 90)
            var h: Double = m.targetHeadingDeg + dh * k
            h = h.truncatingRemainder(dividingBy: 360)
            if h < 0 { h += 360 }
            m.targetHeadingDeg = h
        }
        UIFeedback.play(.detent, pitch: 1.0)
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
