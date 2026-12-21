import Foundation
import simd
import CoreGraphics
import QuartzCore

// Manual flight on the GameEngine side. Rebuilt 2026-12-21 (Camren: "it doesn't react to what you're doing right, like
// pitching downrange it interprets that I want to turn … it's touch sensitive"). What was wrong with the old rings:
//  1. Every input (the blue / orange rings, the steering pad arrows, the optional stick) edited a compass pitch and
//     heading, so "right" meant clockwise from north and "down" meant toward whatever heading the target had,
//     whatever the camera showed. Seen from the side, pitching over moved the nose toward or away from the camera,
//     and "right" could tilt it downrange: the rocket did something other than what the finger did.
//  2. Straight up the nose has no heading, but the hand-over seeded the target heading from it (noise), so the first
//     pitch-over could go off in any direction instead of downrange (FlightSim.takeManual now seeds downrange).
//  3. Any one-finger drag within 30 pt of either 3-D ring (or 44 pt of a knob) grabbed the steering instead of
//     orbiting the camera, and the drag sped up quadratically (300 pt = 144°): "touch sensitive".
// Now: the target is turned as a direction, never as compass numbers. The steer pad (FlightHUD, SteerPad) moves the
// target's marker the way the finger moves on screen: drag right and the target swings right on screen, drag down
// and it swings down, at a gentle linear rate, with a dead zone so a resting thumb moves nothing. The 3-D view only
// orbits the camera; its markers (nose, prograde, retrograde) are tap-only. The guides drawn around the craft: a faint
// horizon ring with compass ticks and a green downrange arrow, a cyan line to the target, a dashed drop to the horizon
// (how high it points) and an arc from the nose to the target (the turn the rocket is about to make).
// The sim (FlightSim manual extension) owns the controller; this file only edits ManualInput.

/// Screen marker around the guides (view points, top-left origin).
struct RingMarker: Equatable, Identifiable {
    var id: String                 // "target", "nose", "pro", "retro"
    var x: Double
    var y: Double
}

/// This frame's local frame around the controlled vehicle in render space (guides, markers, steering).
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

    /// Guides are on screen: manual flight (or AP off on the pad) or the eye toggle, flight camera only.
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

    /// Eye toggle: guides on screen with the autopilot flying too (manual flight always shows them).
    func tsrToggleRings() {
        ringsToggle.toggle()
        if let f = tsr { pushTSR(f) }
    }

    /// Fine steering (a quarter of the pad's turn per point, 0.25° taps).
    func tsrToggleFine() {
        ringFine.toggle()
        if let f = tsr { pushTSR(f) }
    }

    func tsrSetAutopilot(_ on: Bool) {
        guard let f = tsr else { return }
        f.setAutopilot(on)
        if on { steerDragging = false; steerStick = .zero }
        pushTSR(f)
    }

    func tsrSetThrottle(_ v: Double) { tsrManual { $0.throttle = min(max(v, 0), 1) } }

    /// Optional on-screen stick (Settings): turns the target on screen like the pad, at up to
    /// ManualTuning.steerStickRateDeg (squared response: half deflection = a quarter of the rate). x right, y up.
    func tsrSetStick(_ v: SIMD2<Double>) {
        let c = SIMD2<Double>(v.x * abs(v.x), v.y * abs(v.y))
        if simd_length(c) > 0.0001 && simd_length(steerStick) <= 0.0001 {
            steerStickLast = CACurrentMediaTime()
            tsrManual { $0.lock = .none }          // hands off from the autopilot / prograde hold at once
        }
        steerStick = c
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

    /// Roll the target one step (15°, 5° in fine mode) left (−1) or right (+1).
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

    // MARK: steering (steer pad, taps, stick)

    /// Steer pad touched (no turn yet: the pad's dead zone keeps a resting thumb from moving anything).
    func steerPadBegan() {
        steerDragging = true
        steerTickDeg = 0
        UIFeedback.play(.tap)
    }

    /// Steer pad finger moved by (dx, dy) view points since the last call (y down): the target swings that way on
    /// screen, ManualTuning.steerDegPerPt per point (Fine: steerFineDegPerPt).
    func steerPadMoved(dx: Double, dy: Double) {
        guard steerDragging else { return }
        let k: Double = ringFine ? ManualTuning.steerFineDegPerPt : ManualTuning.steerDegPerPt
        let turned: Double = steerTurn(dx: dx, dy: dy, degPerUnit: k)
        steerTickDeg += turned
        let tick: Double = ringFine ? ManualTuning.steerTickDeg * 0.25 : ManualTuning.steerTickDeg
        if steerTickDeg >= tick {
            steerTickDeg = steerTickDeg.truncatingRemainder(dividingBy: tick)
            let p: Double = (tsr?.manual?.targetPitchDeg ?? 0)
            UIFeedback.play(.detent, pitch: 0.8 + 0.5 * (p + 90) / 180)
        }
    }

    func steerPadEnded() {
        steerDragging = false
        steerTickDeg = 0
    }

    /// Tap on the steer pad at (dx, dy) points from its centre (y down): nudge the target 1° (Fine 0.25°) that way on
    /// screen.
    func steerPadTap(dx: Double, dy: Double) {
        let l: Double = (dx * dx + dy * dy).squareRoot()
        guard l > 1e-6 else { return }
        let deg: Double = ringFine ? ManualTuning.steerTapFineDeg : ManualTuning.steerTapDeg
        _ = steerTurn(dx: dx / l * deg, dy: dy / l * deg, degPerUnit: 1)
        UIFeedback.play(.detent, pitch: 1.0)
    }

    /// HOLD: the target becomes where the nose points now (stops any turn in progress, drops a prograde hold).
    func steerHoldNose() {
        guard let f = tsr else { return }
        let n = f.noseAngles
        let heading: Double = n.pitchDeg > ManualTuning.verticalSeedPitchDeg
            ? (f.manual?.targetHeadingDeg ?? f.downrangeHeadingDeg(f.controlledBody)) : n.headingDeg
        tsrManual { $0.targetPitchDeg = n.pitchDeg; $0.targetHeadingDeg = heading; $0.lock = .none }
        UIFeedback.play(.tap)
    }

    /// PRO / RETRO: follow prograde / retrograde (tap again to release it into a plain target where it is).
    func steerLock(_ lock: ManualLock) {
        guard let f = tsr else { return }
        if f.manual?.lock == lock {
            tsrManual { $0.lock = .none }
            UIFeedback.play(.tap)
            return
        }
        tsrManual { $0.lock = lock }
        UIFeedback.play(.snap)
    }

    /// Optional stick: turn the target at the stick's rate, screen-relative like the pad. Called every frame.
    private func steerStickStep() {
        guard simd_length(steerStick) > 0.0001, tsr?.manual != nil else { steerStickLast = CACurrentMediaTime(); return }
        let now = CACurrentMediaTime()
        let dt: Double = min(max(now - steerStickLast, 0), 0.05)
        steerStickLast = now
        let k: Double = ManualTuning.steerStickRateDeg * (ringFine ? 0.25 : 1) * dt
        _ = steerTurn(dx: steerStick.x * k, dy: -steerStick.y * k, degPerUnit: 1)
    }

    /// Camera right / up in render space as they run on screen: right = +x on screen, up = −y (checked by projecting
    /// around the craft, so a mounted camera or a mirrored basis cannot reverse the steering).
    private func steerScreenBasis(_ rf: RingFrame) -> (right: DVec3, up: DVec3) {
        var fwd: DVec3
        var upHint: DVec3
        if let o = camera.override {
            fwd = o.forward
            upHint = o.up
        } else {
            fwd = camera.target - camera.eye
            upHint = camera.upVector
        }
        if simd_length(fwd) < 1e-9 { fwd = rf.center - camera.eye }
        fwd = simd_normalize(fwd)
        var right: DVec3 = simd_cross(fwd, upHint)
        if simd_length(right) < 1e-6 { right = simd_cross(fwd, rf.up) }
        if simd_length(right) < 1e-6 { right = rf.east }
        right = simd_normalize(right)
        var up: DVec3 = simd_normalize(simd_cross(right, fwd))
        let view = camera.viewMatrixRelative()
        let cam = camera.eye
        let step: Double = max(rf.radius, 1) * 0.1
        if let c = tsrProject(rf.center - cam, view: view) {
            if let r = tsrProject(rf.center + right * step - cam, view: view), r.x < c.x { right = -right }
            if let u = tsrProject(rf.center + up * step - cam, view: view), u.y > c.y { up = -up }
        }
        return (right, up)
    }

    /// Turn the target by a screen motion (dx right, dy down) × degPerUnit: the target direction swings so its marker
    /// moves that way on screen. Only the part of the motion that moves the marker on screen counts (a target already
    /// at the right edge of the view does not swing toward or away from the camera when you push further right).
    /// Works the same at every attitude: straight up included, where compass numbers have no heading.
    /// Returns the degrees turned.
    @discardableResult
    func steerTurn(dx: Double, dy: Double, degPerUnit: Double) -> Double {
        guard let f = tsr else { return 0 }
        let rf = tsrLocalFrame(f)
        let basis = steerScreenBasis(rf)
        let cur = f.manual.map { AttitudeAngles(pitchDeg: $0.targetPitchDeg, headingDeg: $0.targetHeadingDeg) } ?? f.noseAngles
        let d: DVec3 = GameEngine.ringDirection(rf, cur)
        let mv: DVec3 = basis.right * dx - basis.up * dy
        let mp: DVec3 = mv - d * simd_dot(d, mv)
        let len: Double = simd_length(mp)
        guard len > 1e-9 else { return 0 }
        let deg: Double = len * degPerUnit
        let axis: DVec3 = simd_normalize(simd_cross(d, mp))
        let q = simd_quatd(angle: deg * Double.pi / 180, axis: axis)
        let d2: DVec3 = simd_normalize(simd_act(q, d))
        let pitch: Double = asin(clampd(simd_dot(d2, rf.up), -1, 1)) * 180 / Double.pi
        let hx: Double = simd_dot(d2, rf.east), hy: Double = simd_dot(d2, rf.north)
        var heading: Double = cur.headingDeg
        if (hx * hx + hy * hy).squareRoot() > 1e-7 {
            heading = atan2(hx, hy) * 180 / Double.pi
            if heading < 0 { heading += 360 }
        }
        tsrManual { m in
            m.lock = .none
            m.targetPitchDeg = pitch
            m.targetHeadingDeg = heading
        }
        return deg
    }

    // MARK: guides (geometry, drawing, markers)

    /// Local frame around the controlled vehicle (render space), always (steering uses it with the guides hidden).
    func tsrLocalFrame(_ f: FlightSim) -> RingFrame {
        let b = f.controlledBody
        let lf = FlightSim.localFrame(b.comWorld)
        let up: DVec3 = simd_normalize(OrbitFrames.padVector(lf.up, time: f.time))
        let north: DVec3 = simd_normalize(OrbitFrames.padVector(lf.north, time: f.time))
        let east: DVec3 = simd_normalize(OrbitFrames.padVector(lf.east, time: f.time))
        let center: DVec3 = tsrWorld(OrbitFrames.padPosition(b.comWorld, time: f.time))
        let camDist: Double = simd_length(center - camera.eye)
        // sized to frame the craft, never smaller than ~6 % of the view
        let radius: Double = max(0.6 * b.length, 0.06 * camDist)
        let hdg: Double = f.manual?.targetHeadingDeg ?? f.noseAngles.headingDeg
        let hr: Double = hdg * Double.pi / 180
        let fwd: DVec3 = north * cos(hr) + east * sin(hr)
        return RingFrame(center: center, radius: radius, up: up, north: north, east: east, fwd: fwd, targetHeadingDeg: hdg)
    }

    /// Guide frame, nil when the guides are hidden.
    func tsrRingFrame(_ f: FlightSim) -> RingFrame? {
        guard ringsShown else { return nil }
        return tsrLocalFrame(f)
    }

    /// Render-space unit direction of (pitch, heading) in a ring frame.
    static func ringDirection(_ rf: RingFrame, _ a: AttitudeAngles) -> DVec3 {
        let p: Double = a.pitchDeg * Double.pi / 180
        let h: Double = a.headingDeg * Double.pi / 180
        let horiz: DVec3 = rf.north * cos(h) + rf.east * sin(h)
        return rf.up * sin(p) + horiz * cos(p)
    }

    /// Line segments (pairs of camera-relative points, w = colour index + 0.999 × alpha; colours: 0 cyan, 1 orange,
    /// 2 white, 3 green, 4 pink) for the renderer, and the screen markers for the HUD. Called every frame.
    func tsrSteeringRings(_ f: FlightSim, cam: DVec3, view: float4x4) -> [Vec4] {
        steerStickStep()
        guard let rf = tsrRingFrame(f) else {
            ringFrame = nil
            if !ui.tsrRingMarkers.isEmpty { ui.tsrRingMarkers = [] }
            return []
        }
        ringFrame = rf
        var out: [Vec4] = []
        out.reserveCapacity(520)
        func seg(_ a: DVec3, _ b: DVec3, _ colour: Double, _ alpha: Double) {
            let w = Float(colour + 0.999 * min(max(alpha, 0), 1))
            out.append(Vec4((a - cam).float, w))
            out.append(Vec4((b - cam).float, w))
        }
        let c: DVec3 = rf.center
        let R: Double = rf.radius
        func horiz(_ hDeg: Double) -> DVec3 {
            let h: Double = hDeg * Double.pi / 180
            return rf.north * cos(h) + rf.east * sin(h)
        }
        // horizon ring: faint white, with a tick every 30° (north longer) pointing outward
        let n = 144
        for i in 0..<n {
            let a0: Double = Double(i) * 360 / Double(n), a1: Double = Double(i + 1) * 360 / Double(n)
            seg(c + horiz(a0) * R, c + horiz(a1) * R, 2, 0.35)
        }
        for k in 0..<12 {
            let h: Double = Double(k) * 30
            let len: Double = k == 0 ? 0.16 : 0.07
            seg(c + horiz(h) * R, c + horiz(h) * (R * (1 + len)), 2, k == 0 ? 0.6 : 0.4)
        }
        // downrange arrow on the horizon ring (green): where the ascent goes
        let dr: Double = f.downrangeHeadingDeg(f.controlledBody)
        let tip: DVec3 = c + horiz(dr) * (R * 1.22)
        let base: DVec3 = c + horiz(dr) * (R * 1.04)
        seg(base, tip, 3, 0.85)
        seg(tip, c + horiz(dr - 4) * (R * 1.12), 3, 0.85)
        seg(tip, c + horiz(dr + 4) * (R * 1.12), 3, 0.85)
        // target: cyan line from the craft out to it, a dashed drop to the horizon plane (how high it points)
        let tgt = AttitudeAngles(pitchDeg: f.manual?.targetPitchDeg ?? f.noseAngles.pitchDeg, headingDeg: rf.targetHeadingDeg)
        let td: DVec3 = GameEngine.ringDirection(rf, tgt)
        let tp: DVec3 = c + td * R
        seg(c + td * (R * 0.18), tp, 0, 0.9)
        let foot: DVec3 = c + (td - rf.up * simd_dot(td, rf.up)) * R
        let dashes = 10
        for i in 0..<dashes where i % 2 == 0 {
            let t0: Double = Double(i) / Double(dashes), t1: Double = Double(i + 1) / Double(dashes)
            seg(tp + (foot - tp) * t0, tp + (foot - tp) * t1, 0, 0.4)
        }
        // the turn the rocket is about to make: an arc from the nose to the target (fades out once it is there)
        let b = f.controlledBody
        let noseW: DVec3 = simd_normalize(OrbitFrames.padVector(simd_act(b.orientation, DVec3(0, 1, 0)), time: f.time))
        let cosA: Double = clampd(simd_dot(noseW, td), -1, 1)
        let ang: Double = acos(cosA)
        if ang > 0.5 * Double.pi / 180 {
            var axis: DVec3 = simd_cross(noseW, td)
            if simd_length(axis) < 1e-9 { axis = simd_cross(noseW, rf.up) }
            if simd_length(axis) < 1e-9 { axis = rf.east }
            axis = simd_normalize(axis)
            let steps: Int = max(4, min(48, Int(ang * 180 / Double.pi / 3)))
            let alpha: Double = 0.55 * smoothstepd(0.5, 4, ang * 180 / Double.pi)
            var prev: DVec3 = c + noseW * R
            for i in 1...steps {
                let q = simd_quatd(angle: ang * Double(i) / Double(steps), axis: axis)
                let p: DVec3 = c + simd_act(q, noseW) * R
                if i % 2 == 1 { seg(prev, p, 0, alpha) }
                prev = p
            }
        }
        // HUD markers: target reticle, nose, prograde / retrograde (tap-only)
        var markers: [RingMarker] = []
        if let pg = f.prograde {
            let d: DVec3 = GameEngine.ringDirection(rf, pg.angles)
            if let p = tsrProject(c + d * R - cam, view: view) { markers.append(marker("pro", p)) }
            if let p = tsrProject(c - d * R - cam, view: view) { markers.append(marker("retro", p)) }
        }
        if let p = tsrProject(c + noseW * R - cam, view: view) { markers.append(marker("nose", p)) }
        if let p = tsrProject(tp - cam, view: view) { markers.append(marker("target", p)) }
        if markers != ui.tsrRingMarkers { ui.tsrRingMarkers = markers }
        ringCentre = Vec4((c - cam).float, Float(R))
        return out
    }

    private func marker(_ id: String, _ p: CGPoint) -> RingMarker {
        RingMarker(id: id, x: (Double(p.x) * 2).rounded() / 2, y: (Double(p.y) * 2).rounded() / 2)
    }

    /// Tap on a guide marker: prograde / retrograde = follow it, nose = hold the current attitude. True = consumed.
    func ringTap(at p: CGPoint) -> Bool {
        guard ringFrame != nil, tsr != nil else { return false }
        for m in ui.tsrRingMarkers where m.id == "pro" || m.id == "retro" || m.id == "nose" {
            guard hypot(m.x - Double(p.x), m.y - Double(p.y)) < 26 else { continue }
            if m.id == "nose" {
                steerHoldNose()
            } else {
                let lock: ManualLock = m.id == "pro" ? .prograde : .retrograde
                tsrManual { $0.lock = lock }
                UIFeedback.play(.snap)
            }
            return true
        }
        return false
    }
}
