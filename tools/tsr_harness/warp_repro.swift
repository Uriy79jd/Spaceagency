// warp_repro.swift — Ren's build-192 bug: coasting to a node with time warp toggled 1× → rails → physics → 1×
// tumbles the vehicle. Mimics GameEngine's frame loop (60 Hz frames, rails above 50× when allowed, else physics warp
// clamped like tsrMaxWarp) and logs |ω|, N2 and slosh state.
import Foundation
import simd

private func reproFlyToOrbit(_ f: FlightSim) -> Bool {
    f.launch()
    var paySep: Double? = nil
    while f.time < 4000 {
        f.step()
        if f.phase == "done" && paySep == nil { paySep = f.time }
        if let p = paySep, f.time - p > 5 { return true }
    }
    return false
}

private func sloshStats(_ b: FlightBody) -> (q: Double, qd: Double, u: Double) {
    var q = 0.0, qd = 0.0, u = 0.0
    for s in b.segments { for t in s.tanks where t.mass > 1 {
        q = max(q, simd_length(t.slosh.q)); qd = max(qd, simd_length(t.slosh.qDot)); u = max(u, t.slosh.u)
    } }
    return (q, qd, u)
}

private func n2Left(_ f: FlightSim, _ b: FlightBody) -> Double {
    var n = 0.0
    for s in b.segments { n += s.n2 }
    return n
}

/// One game frame at `warp` (rails allowed or not).
private func frame(_ f: FlightSim, _ want: Double, rails: Bool) {
    let dt = 1.0 / 60.0
    var w = want
    let maxW: Double = (rails && f.canWarpOnRails) ? max(50, f.railsWarpLimit) : 50
    if w > maxW { w = maxW }
    if w > 50 && rails && f.canWarpOnRails { f.advanceOnRails(dt * w) } else { f.advance(dt * w) }
}


private func line(_ k: Int, _ w: Double, _ f: FlightSim, _ mx: Double) {
    let b = f.controlledBody
    let s = sloshStats(b)
    print(String(format: "  %4d w %6.0f %@ t-node %8.0f |ω|max %.4f now %.4f N2 %.1f q %.3f qd %.3f u %.3f rails %d", k, w, f.phase,
                 (f.maneuver?.node.startTime ?? f.time) - f.time, mx, simd_length(b.omega), n2Left(f, b), s.q, s.qd, s.u, f.canWarpOnRails ? 1 : 0))
}

/// Run `secs` real seconds at `w`; returns the peak |ω|.
private func run(_ f: FlightSim, _ w: Double, _ secs: Double, rails: Bool, stop: () -> Bool) -> Double {
    var mx = 0.0
    for _ in 0..<Int(secs * 60) {
        frame(f, w, rails: rails)
        mx = max(mx, simd_length(f.controlledBody.omega))
        if stop() { break }
    }
    return mx
}

private func toCoast(_ label: String, waitRails: Bool) -> FlightSim? {
    print("== warp_repro: \(label)")
    let f = FlightSim()
    guard reproFlyToOrbit(f) else { print("  FAILED to orbit"); return nil }
    if waitRails {
        let t0 = f.time
        while !f.canWarpOnRails && f.time - t0 < 3000 { f.advance(1) }
        print(String(format: "  rails available after %.0f s (%@)", f.time - t0, f.canWarpOnRails ? "yes" : "NO"))
    }
    return f
}

/// Autopilot node coast with warp toggling, then warp to the node and fly it.
private func runNodeCase(_ label: String, rails: Bool, hi: Double, moon: Bool) -> Bool {
    guard let f = toCoast(label, waitRails: rails) else { return false }
    let n0 = f.events.count
    if moon { f.planManeuver(.moonTransfer(periseleneAlt: 300_000)) } else { f.planManeuver(.orbitChange(apoapsisAlt: 400_000, periapsisAlt: 275_000)) }
    f.executeManeuver()
    print(String(format: "  node in %.0f s, phase %@", (f.maneuver?.node.startTime ?? f.time) - f.time, f.phase))
    var worst = 0.0
    let flying: () -> Bool = { !(f.phase == "nodeCoast" || f.phase == "nodeBurn") }
    var k = 0
    for _ in 0..<4 {
        for (w, secs) in [(1.0, 3.0), (hi, 2.0), (10.0, 3.0), (1.0, 3.0)] {
            k += 1
            let m = run(f, w, secs, rails: rails, stop: flying); worst = max(worst, m); line(k, w, f, m)
        }
    }
    // warp to the node (the frame clamp drops to physics at the margin), toggling down/up near it
    var guardN = 0
    while f.phase == "nodeCoast" && guardN < 20000 {
        guardN += 1; k += 1
        let left: Double = (f.maneuver?.node.startTime ?? f.time) - f.time
        let w: Double = left > 400 ? (rails ? 100_000 : 50) : (left > 60 ? 10 : 1)
        let m = run(f, w, 2, rails: rails, stop: flying); worst = max(worst, m)
        if left < 600 || k % 200 == 0 { line(k, w, f, m) }
    }
    var burnPeak = 0.0
    while f.phase == "nodeBurn" { k += 1; burnPeak = max(burnPeak, run(f, 1, 2, rails: rails, stop: flying)) }
    for _ in 0..<500 { f.step() }
    for e in f.events.dropFirst(n0) where ["maneuver", "burn", "replan"].contains(e.kind) {
        print(String(format: "  [T+%9.1f] %-9@ %@", e.tPlus ?? -1, e.kind, e.text))
    }
    let el = f.activeBody.orbit.elements
    let ok: Bool = moon ? (f.snapshot().encounter != nil) : ((el.apoapsisAltitude ?? 0) > 380_000)
    let pass: Bool = ok && worst < 0.05
    print(String(format: "  coast worst |ω| %.4f rad/s · burn peak %.4f · target %@ · %@", worst, burnPeak, ok ? "YES" : "no", pass ? "PASS" : "FAIL"))
    return pass
}

/// Manual coast: hold on (RCS) or off (free drift), warp toggling; the rates after each return to 1× must stay small.
private func runManualCase(_ label: String, rcs: Bool, rails: Bool) -> Bool {
    guard let f = toCoast(label, waitRails: rails) else { return false }
    f.setAutopilot(false)
    if var m = f.manual { m.throttle = 0; m.rcs = rcs; f.manual = m }
    // a small turn in progress when warping (hold) / a small residual rate (free drift)
    if rcs, var m = f.manual { m.targetPitchDeg += 20; f.manual = m } else { f.controlledBody.omega = DVec3(0.01, 0, 0.005) }
    var worst = 0.0, k = 0
    let never: () -> Bool = { false }
    let w0: Double = simd_length(f.controlledBody.omega)
    for _ in 0..<5 {
        for (w, secs) in [(1.0, 3.0), (rails ? 1000.0 : 50.0, 3.0), (10.0, 3.0), (1.0, 3.0), (50.0, 2.0), (1.0, 3.0)] {
            k += 1
            let m = run(f, w, secs, rails: rails, stop: never); worst = max(worst, m); line(k, w, f, m)
        }
    }
    let lim: Double = rcs ? 0.13 : max(0.02, w0 * 1.5)
    let pass: Bool = worst < lim
    print(String(format: "  worst |ω| %.4f (limit %.3f) · %@", worst, lim, pass ? "PASS" : "FAIL"))
    return pass
}

func runWarpRepro() {
    setvbuf(stdout, nil, _IOLBF, 0)
    let which = CommandLine.arguments.dropFirst(2).first ?? "all"
    var r: [Bool] = []
    if which == "all" || which == "moon" { r.append(runNodeCase("autopilot TLI coast, rails 1→1000→10→1", rails: true, hi: 1000, moon: true)) }
    if which == "all" || which == "norails" { r.append(runNodeCase("autopilot node coast, NO rails 1→50→10→1", rails: false, hi: 50, moon: false)) }
    if which == "trace" { warpTrace(); return }
    if which == "all" || which == "manual" {
        r.append(runManualCase("manual coast, hold on, rails", rcs: true, rails: true))
        r.append(runManualCase("manual coast, hold off, rails", rcs: false, rails: true))
        r.append(runManualCase("manual coast, hold on, no rails", rcs: true, rails: false))
    }
    print(r.allSatisfy { $0 } ? "WARP REPRO: ALL PASS" : "WARP REPRO: \(r.filter { !$0 }.count) FAIL")
}

/// Debug: step-by-step after a rails skip (manual, hold off).
func warpTrace() {
    guard let f = toCoast("trace", waitRails: true) else { return }
    f.setAutopilot(false)
    if var m = f.manual { m.throttle = 0; m.rcs = false; f.manual = m }
    for _ in 0..<150 { f.step() }
    func err() -> Double {
        let b = f.controlledBody
        guard let m = f.manual else { return -1 }
        let d = FlightSim.direction(AttitudeAngles(pitchDeg: m.targetPitchDeg, headingDeg: m.targetHeadingDeg), at: b.comWorld)
        return acos(clampd(simd_dot(d, simd_act(b.orientation, DVec3(0, 1, 0))), -1, 1)) * 57.3
    }
    print(String(format: "before rails err %.2f° roll %.1f tgt %.1f", err(), f.rollDeg(f.controlledBody), f.manual?.targetRollDeg ?? 0))
    for _ in 0..<180 { f.advanceOnRails(16.7) }
    print(String(format: "after rails err %.2f° roll %.1f tgt %.1f", err(), f.rollDeg(f.controlledBody), f.manual?.targetRollDeg ?? 0))
    for i in 0..<40 {
        f.step()
        let b = f.controlledBody
        var s = ""
        for g in b.segments { for t in g.tanks where t.mass > 1 {
            s += String(format: " [%@ q%.2f qd%.2f u%.2f ax%.3f F(%.0f,%.0f) wn%.3f]", t.spec.role == .oxidizer ? "O" : "F", simd_length(t.slosh.q), simd_length(t.slosh.qDot), t.slosh.u, t.slosh.axial, t.slosh.force.x, t.slosh.force.z, t.slosh.omegaN)
        } }
        print(String(format: "%2d ω(%.4f,%.4f,%.4f) wheel %d%@", i, b.omega.x, b.omega.y, b.omega.z, b.wheelActive ? 1 : 0, s))
    }
}
