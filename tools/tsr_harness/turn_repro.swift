// turn_repro.swift — Ren's build-192 reports: "rocket breaks up in manual control when turning" and "engine gimbal
// very weird in manual control, too much". Flies the TSR (or the builder TSR preset) on the autopilot to a chosen
// moment, hands over to manual and applies a player input (stick held for a while, or a ring drag = a target step),
// then logs the structural utilisation, body rates, gimbal angle / slew / reversals and the slosh state.
// Usage: th turn [all|atmo|maxq|vac|coast|rcs|builder]
import Foundation
import simd

struct TurnStats {
    var util = 0.0, joint = "", wMax = 0.0, alphaMax = 0.0
    var gMax = 0.0, gRateMax = 0.0, reversals = 0, sloshQ = 0.0, ampMax = 1.0
    var broke = false, aoaMax = 0.0, qMax = 0.0, rcsDutyMax = 0.0, turned = 0.0
    var n2Used = 0.0, finalErr = 0.0, n2Left = 0.0
}

/// Slosh rotational amplification the integrator applies (sloshAdjustedTorque's kx), for the report.
private func sloshAmp(_ b: FlightBody) -> Double {
    var dx = 0.0
    for s in b.segments {
        for t in s.tanks where t.mass > 1 && t.slosh.massFraction > 0 {
            let ms: Double = t.mass * t.slosh.massFraction
            let r: DVec3 = s.toBody(t.sloshPoint) - b.com
            dx += ms * r.y * r.y
        }
    }
    let I: Double = b.inertia.x
    return I / max(I - dx, 0.2 * I)
}

enum TurnInput {
    case stick(DVec3, Double)          // stick value, held seconds
    case step(Double, Double)          // target pitch Δ°, heading Δ°
}

private func makeSim(builder: Bool) -> FlightSim {
    if builder, let plan = CraftFlightPlan.make(Craft.tsr()) { return FlightSim(design: plan.design) }
    return FlightSim()
}

/// Fly on the autopilot to tPlus = t0 (or `until` returns true), then manual with `input`; watch `watch` seconds.
@discardableResult
func turnCase(_ label: String, t0: Double, input: TurnInput, rcs: Bool = true, throttle: Double? = nil, watch: Double = 25,
              builder: Bool = false, until: ((FlightSim) -> Bool)? = nil, quiet: Bool = false) -> TurnStats {
    let f = makeSim(builder: builder)
    f.launch()
    while f.time < 6000 {
        f.step()
        if let u = until { if u(f) { break } } else if let tp = f.tPlus, tp >= t0 { break }
        if f.phase == "breakup" { break }
    }
    let b0 = f.controlledBody
    let n2a: Double = b0.segments.reduce(0) { $0 + $1.n2 }
    f.setAutopilot(false)
    if var m = f.manual {
        m.rcs = rcs
        if let th = throttle { m.throttle = th }
        if case .step(let dp, let dh) = input { m.targetPitchDeg = clampd(m.targetPitchDeg + dp, -90, 90); m.targetHeadingDeg += dh }
        f.manual = m
    }
    var st = TurnStats()
    let nose0 = simd_act(b0.orientation, DVec3(0, 1, 0))
    var lastSign = [String: Double]()
    let tStart = f.time
    let n0 = f.events.count
    let head = String(format: "T+%.0f alt %.1f km q %.1f kPa v %.0f m/s %@", f.tPlus ?? 0, b0.altitude / 1000, b0.dynamicPressure / 1000,
                      simd_length(f.airVelocity(b0)), f.controlledThrusting ? "engines ON" : "engines off")
    while f.time - tStart < watch {
        if case .stick(let s, let secs) = input, var m = f.manual {
            m.stick = f.time - tStart < secs ? s : .zero
            f.manual = m
        }
        f.step()
        let b = f.controlledBody
        if f.phase == "breakup" { st.broke = true }
        if b.maxUtilisation > st.util { st.util = b.maxUtilisation; st.joint = b.criticalJoint }
        st.wMax = max(st.wMax, simd_length(DVec3(b.omega.x, 0, b.omega.z)))
        st.alphaMax = max(st.alphaMax, simd_length(DVec3(b.angularAccel.x, 0, b.angularAccel.z)))
        st.aoaMax = max(st.aoaMax, b.alpha * 180 / Double.pi)
        st.qMax = max(st.qMax, b.dynamicPressure)
        st.ampMax = max(st.ampMax, sloshAmp(b))
        for e in f.engines where b.contains(e.segment) && e.running {
            let g = e.sim.gimbal
            st.gMax = max(st.gMax, max(abs(g.pitch), abs(g.yaw)) * 180 / Double.pi)
            st.gRateMax = max(st.gRateMax, max(abs(g.pitchRate), abs(g.yawRate)) * 180 / Double.pi)
            for (k, v) in [("p" + e.id, g.pitchRate), ("y" + e.id, g.yawRate)] where abs(v) > 0.02 {
                let sg: Double = v > 0 ? 1 : -1
                if let l = lastSign[k], l != sg { st.reversals += 1 }
                lastSign[k] = sg
            }
        }
        for t in f.thrusters where b.contains(t.segment) { st.rcsDutyMax = max(st.rcsDutyMax, t.duty) }
        for s in b.segments { for t in s.tanks where t.mass > 1 { st.sloshQ = max(st.sloshQ, simd_length(t.slosh.q)) } }
        if st.broke { break }
        if ProcessInfo.processInfo.environment["TURN_SERIES"] != nil, Int((f.time - tStart) / FlightSim.dt) % 25 == 0 {
            let e = f.engines.first(where: { b.contains($0.segment) && $0.running })
            let duty: Double = f.thrusters.filter { b.contains($0.segment) }.reduce(0) { $0 + $1.duty }
            let n2: Double = b.segments.reduce(0) { $0 + $1.n2 }
            let m = f.manual
            let d = FlightSim.direction(AttitudeAngles(pitchDeg: m?.targetPitchDeg ?? 0, headingDeg: m?.targetHeadingDeg ?? 0), at: b.comWorld)
            let err: Double = acos(clampd(simd_dot(d, simd_act(b.orientation, DVec3(0, 1, 0))), -1, 1)) * 57.3
            print(String(format: "     t%5.1f gim(%.2f,%.2f)° ω(%.4f,%.4f,%.4f) err %.1f° dutyΣ %.2f N2 %.1f wheel %.0f util %.0f%% lim %.4f", f.time - tStart,
                         (e?.sim.gimbal.pitch ?? 0) * 57.3, (e?.sim.gimbal.yaw ?? 0) * 57.3,
                         b.omega.x, b.omega.y, b.omega.z, err, duty, n2, simd_length(b.wheelTorque), b.maxUtilisation * 100, b.alphaLimit.x))
        }
    }
    let b = f.controlledBody
    let nose = simd_act(b.orientation, DVec3(0, 1, 0))
    st.turned = acos(clampd(simd_dot(nose0, nose), -1, 1)) * 180 / Double.pi
    st.n2Used = n2a - b.segments.reduce(0) { $0 + $1.n2 }
    if let m = f.manual {
        let d = FlightSim.direction(AttitudeAngles(pitchDeg: m.targetPitchDeg, headingDeg: m.targetHeadingDeg), at: b.comWorld)
        st.finalErr = acos(clampd(simd_dot(d, nose), -1, 1)) * 180 / Double.pi
    }
    st.n2Left = b.segments.reduce(0) { $0 + $1.n2 }
    // reversals counted per engine axis: report per engine
    let nEng = max(1, f.engines.filter { b.contains($0.segment) && $0.running }.count)
    if !quiet {
        print("== turn: \(label)  [\(head)]")
        print(String(format: "   util %.0f%% (%@) %@ · |ω|max %.3f rad/s (%.1f°/s) · α %.3f rad/s² · AoA %.1f° · q %.1f kPa · turned %.1f°",
                     st.util * 100, st.joint, st.broke ? "BROKE" : "intact", st.wMax, st.wMax * 180 / Double.pi, st.alphaMax, st.aoaMax,
                     st.qMax / 1000, st.turned))
        print(String(format: "   gimbal max %.2f° slew %.1f°/s reversals/eng %d · slosh q %.2f m amp ×%.2f · RCS duty %.2f · N2 used %.1f kg (left %.0f) · final err %.1f°",
                     st.gMax, st.gRateMax, st.reversals / nEng, st.sloshQ, st.ampMax, st.rcsDutyMax, st.n2Used, st.n2Left, st.finalErr))
        for e in f.events.dropFirst(n0) where ["structFlex", "structFail", "breakup", "rcs"].contains(e.kind) {
            print(String(format: "   [T+%7.2f] %@", e.tPlus ?? -1, e.text))
        }
    }
    return st
}

/// Stick-to-motion latency (Ren 2026-12-08 "I move it and it takes forever"): full stick pitch from a steady hold;
/// time until the bells visibly move (any running engine's gimbal > 0.5°) and until the vehicle visibly turns
/// (pitch/yaw rate > 0.25°/s), plus the rate and angle turned 0.5 s / 1 s / 2 s after the input.
func latencyCase(_ label: String, until: @escaping (FlightSim) -> Bool) {
    let f = FlightSim()
    f.launch()
    while f.time < 6000 { f.step(); if until(f) { break } }
    f.setAutopilot(false)
    for _ in 0..<50 { f.step() }                                       // 1 s of manual hold first
    let b0 = f.controlledBody
    let nose0: DVec3 = simd_act(b0.orientation, DVec3(0, 1, 0))
    let g0: [SIMD2<Double>] = f.engines.filter { b0.contains($0.segment) && $0.running }.map { SIMD2($0.sim.gimbal.pitch, $0.sim.gimbal.yaw) }
    let t0 = f.time
    let q0: Double = b0.dynamicPressure
    var tG: Double? = nil, tW: Double? = nil
    var marks: [String] = []
    while f.time - t0 < 2.01 {
        if var m = f.manual { m.stick = DVec3(-1, 0, 0); f.manual = m }
        f.step()
        let b = f.controlledBody
        let dt: Double = f.time - t0
        let run = f.engines.filter { b.contains($0.segment) && $0.running }
        var gd = 0.0
        for (i, e) in run.enumerated() {
            let g: SIMD2<Double> = SIMD2(e.sim.gimbal.pitch, e.sim.gimbal.yaw) - (i < g0.count ? g0[i] : SIMD2(0, 0))
            gd = max(gd, simd_length(g) * 180 / Double.pi)
        }
        if tG == nil && gd > 0.5 { tG = dt }
        let w: Double = simd_length(DVec3(b.omega.x, 0, b.omega.z)) * 180 / Double.pi
        if tW == nil && w > 0.25 { tW = dt }
        for mk in [0.5, 1.0, 2.0] where abs(dt - mk) < FlightSim.dt / 2 {
            let ang: Double = acos(clampd(simd_dot(nose0, simd_act(b.orientation, DVec3(0, 1, 0))), -1, 1)) * 180 / Double.pi
            marks.append(String(format: "@%.1fs ω %.2f°/s turned %.2f° gimbal %.1f°", mk, w, ang, gd))
        }
    }
    print(String(format: "== latency: %@ (q %.1f kPa, %@)", label, q0 / 1000, f.controlledThrusting ? "engines ON" : "engines off"))
    print("   stick→gimbal > 0.5°: " + (tG.map { String(format: "%.2f s", $0) } ?? "never") +
          " · stick→rotation > 0.25°/s: " + (tW.map { String(format: "%.2f s", $0) } ?? "never"))
    print("   " + marks.joined(separator: " · "))
}

func runTurnRepro() {
    setvbuf(stdout, nil, _IOLBF, 0)
    let which = CommandLine.arguments.dropFirst(2).first ?? "all"
    if which == "latency" {
        latencyCase("T+20 low q", until: { ($0.tPlus ?? 0) >= 20 })
        latencyCase("T+55 max-Q", until: { ($0.tPlus ?? 0) >= 55 })
        latencyCase("T+130 booster high alt", until: { ($0.tPlus ?? 0) >= 130 })
        latencyCase("S2 burn (vacuum)", until: { $0.ses != nil && ($0.tPlus ?? 0) > ($0.ses! - $0.tLiftoff!) + 20 })
        latencyCase("orbit coast, engines off (RCS)", until: { $0.phase == "done" })
        return
    }
    if which == "one" {
        // th turn one <t0> <stick pitch> <stick yaw> <secs> <rcs 0/1> [builder]
        let a = Array(CommandLine.arguments.dropFirst(3)).map { Double($0) ?? 0 }
        let st = DVec3(a.count > 1 ? a[1] : -1, a.count > 2 ? a[2] : 0, 0)
        if (a.first ?? 0) < 0 {
            // orbit coast, engines off, ring drag of a[1] degrees pitch
            turnCase("one coast", t0: 0, input: .step(a.count > 1 ? a[1] : -90, 0), rcs: (a.count > 4 ? a[4] : 1) > 0.5, throttle: 0, watch: 90,
                     builder: a.count > 5 && a[5] > 0.5, until: { $0.phase == "done" })
            return
        }
        turnCase("one", t0: a.first ?? 20, input: .stick(st, a.count > 3 ? a[3] : 2), rcs: (a.count > 4 ? a[4] : 1) > 0.5,
                 builder: a.count > 5 && a[5] > 0.5)
        return
    }
    var fails: [String] = []
    func expect(_ name: String, _ s: TurnStats, intact: Bool) {
        if s.broke == intact { fails.append(name) }
    }
    let pitch = DVec3(-1, 0, 0), yaw = DVec3(0, 1, 0)
    if which == "all" || which == "atmo" {
        for rcs in [true, false] {
            let h = rcs ? "hold on" : "hold off"
            expect("atmo20 half stick " + h, turnCase("T+20 low q, half stick pitch 3 s, " + h, t0: 20, input: .stick(pitch * 0.5, 3), rcs: rcs), intact: true)
            expect("atmo20 full stick " + h, turnCase("T+20 low q, full stick pitch 2 s, " + h, t0: 20, input: .stick(pitch, 2), rcs: rcs), intact: true)
            expect("atmo35 full yaw " + h, turnCase("T+35, full stick yaw 2 s, " + h, t0: 35, input: .stick(yaw, 2), rcs: rcs), intact: true)
            expect("atmo35 ring 10 " + h, turnCase("T+35, ring drag pitch −10°, " + h, t0: 35, input: .step(-10, 0), rcs: rcs), intact: true)
        }
    }
    if which == "all" || which == "maxq" {
        expect("maxq gentle", turnCase("T+55 max-Q, quarter stick pitch 2 s (≈12°)", t0: 55, input: .stick(pitch * 0.25, 2)), intact: true)
        expect("maxq ring 5", turnCase("T+55 max-Q, ring drag pitch −5°", t0: 55, input: .step(-5, 0)), intact: true)
        expect("maxq hard 45", turnCase("T+48 max-Q, ring drag pitch −45° (designed breakup)", t0: 48, input: .step(-45, 0)), intact: false)
    }
    if which == "all" || which == "vac" {
        for rcs in [true, false] {
            let h = rcs ? "hold on" : "hold off"
            expect("booster hi-alt full stick " + h, turnCase("T+130 booster high alt, full stick pitch 3 s, " + h, t0: 130, input: .stick(pitch, 3), rcs: rcs), intact: true)
            expect("S2 full stick " + h, turnCase("S2 burn, full stick yaw 3 s, " + h, t0: 0, input: .stick(yaw, 3), rcs: rcs,
                                                   until: { $0.ses != nil && ($0.tPlus ?? 0) > ($0.ses! - $0.tLiftoff!) + 20 }), intact: true)
            expect("S2 ring 60 " + h, turnCase("S2 burn, ring drag pitch −60°, " + h, t0: 0, input: .step(-60, 0), rcs: rcs,
                                               until: { $0.ses != nil && ($0.tPlus ?? 0) > ($0.ses! - $0.tLiftoff!) + 60 }), intact: true)
        }
    }
    if which == "all" || which == "coast" || which == "rcs" {
        for rcs in [true, false] {
            let h = rcs ? "RCS on" : "RCS off"
            expect("orbit coast stick " + h, turnCase("orbit coast, engines off, full stick pitch 3 s, " + h, t0: 0, input: .stick(pitch, 3), rcs: rcs,
                                                      throttle: 0, watch: 40, until: { $0.phase == "done" }), intact: true)
        }
        expect("orbit coast ring 90", turnCase("orbit coast, engines off, ring drag 90°, RCS on", t0: 0, input: .step(-90, 0), throttle: 0,
                                              watch: 60, until: { $0.phase == "done" }), intact: true)
    }
    if which == "all" || which == "rcs" {
        // RCS-only rotation in vacuum, engines off: 90° ring drags; settle within 2° and stop
        func rcsTurn(_ label: String, builder: Bool, until: @escaping (FlightSim) -> Bool) {
            let s0 = turnCase(label, t0: 0, input: .step(-90, 0), throttle: 0, watch: 120, builder: builder, until: until)
            let ok: Bool = !s0.broke && s0.finalErr < 2 && s0.n2Used > 0
            let per: Double = s0.n2Used > 0 ? (s0.n2Left + s0.n2Used) / s0.n2Used : 0
            print(String(format: "   RCS 90° turn: peak %.1f°/s, %.1f kg N₂ → %.0f such turns on a full load of what is left + used · %@",
                         s0.wMax * 180 / Double.pi, s0.n2Used, per, ok ? "PASS" : "FAIL"))
            if !ok { fails.append(label) }
        }
        rcsTurn("RCS only: upper stage in orbit", builder: false, until: { $0.phase == "done" })
        rcsTurn("RCS only: stack after MECO (booster + upper RCS)", builder: false, until: { $0.meco != nil && ($0.time - $0.meco!) > 1.0 })
        rcsTurn("RCS only: BUILDER TSR upper stage in orbit", builder: true, until: { $0.phase == "done" })
    }
    if which == "all" || which == "builder" {
        expect("builder atmo full stick", turnCase("BUILDER TSR T+25 full stick pitch 2 s", t0: 25, input: .stick(pitch, 2), builder: true), intact: true)
        expect("builder S2 full stick", turnCase("BUILDER TSR S2 burn full stick yaw 3 s", t0: 0, input: .stick(yaw, 3), builder: true,
                                                until: { $0.ses != nil && ($0.tPlus ?? 0) > ($0.ses! - $0.tLiftoff!) + 20 }), intact: true)
        expect("builder coast rcs", turnCase("BUILDER TSR orbit coast, RCS, full stick pitch 3 s", t0: 0, input: .stick(pitch, 3), throttle: 0,
                                            watch: 40, builder: true, until: { $0.phase == "done" }), intact: true)
    }
    print(fails.isEmpty ? "TURN REPRO: ALL PASS" : "TURN REPRO: \(fails.count) FAIL: " + fails.joined(separator: ", "))
}

/// Step-by-step trace of the first steps after the hand-over (debug).
func turnTrace(_ t0: Double, steps: Int, stick: DVec3, rcs: Bool) {
    let f = FlightSim()
    f.launch()
    while (f.tPlus ?? 0) < t0 { f.step() }
    func dump(_ tag: String) {
        let b = f.controlledBody
        var gs = ""
        for e in f.engines.prefix(3) where b.contains(e.segment) {
            gs += String(format: " %@ T%.2fMN g(%.2f,%.2f)° c(%.2f,%.2f) d%.3f", e.id, e.sim.thrust / 1e6, e.sim.gimbal.pitch * 57.3, e.sim.gimbal.yaw * 57.3,
                         e.sim.gimbal.cmdPitch * 57.3, e.sim.gimbal.cmdYaw * 57.3, e.diff)
        }
        var jl = ""
        for l in b.jointLoads where l.utilisation > 0.3 { jl += String(format: " %@ %.0f%% C%.1fMN S%.2fMN M%.1fMNm", l.name, l.utilisation * 100, l.compression / 1e6, l.shear / 1e6, l.bending / 1e6) }
        let a = b.nonGravAccelBody
        let ths = f.thrusters.filter { b.contains($0.segment) }
        let rs = String(format: " rcs n%d en%d dutyΣ%.2f n2 %.1f lim(%.4f,%.4f)", ths.count, ths.filter { $0.enabled }.count, ths.reduce(0) { $0 + $1.duty },
                        b.segments.reduce(0) { $0 + $1.n2 }, b.alphaLimit.x, b.alphaLimit.z)
        jl = rs + jl
        print(String(format: "%@ t%.2f %@ ω(%.4f,%.4f,%.4f) α(%.3f,%.3f,%.3f) a(%.2f,%.2f,%.2f) wheel(%.1f,%.1f,%.1f)MNm%@ |%@", tag, f.tPlus ?? 0, f.phase,
                     b.omega.x, b.omega.y, b.omega.z, b.angularAccel.x, b.angularAccel.y, b.angularAccel.z, a.x, a.y, a.z,
                     b.wheelTorque.x / 1e6, b.wheelTorque.y / 1e6, b.wheelTorque.z / 1e6, gs, jl))
    }
    for _ in 0..<3 { f.step(); dump("AP ") }
    f.setAutopilot(false)
    if var m = f.manual { m.rcs = rcs; m.stick = stick; f.manual = m }
    for _ in 0..<steps { f.step(); dump("MAN") ; if f.phase == "breakup" { break } }
}
