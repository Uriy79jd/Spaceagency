// Propulsion checks (physics round): engine thrust / Isp vs altitude against published figures, per-cycle start
// times, the solid motor, Δv by the rocket equation (stand-alone burn to depletion + the TSR's stage-2 readout vs the
// integrated thrust), the ullage start interlock (unit + in flight, with and without RCS), and slosh damping.
// Build: MAIN=<this file> work/prop/harness_build.sh (same sim sources as the TSR harness). Prints PASS / FAIL lines.
import Foundation
import simd

var fails = 0
func check(_ ok: Bool, _ what: String) {
    print((ok ? "  PASS " : "  FAIL ") + what)
    if !ok { fails += 1 }
}
func f1(_ x: Double) -> String { String(format: "%.1f", x) }
func f2(_ x: Double) -> String { String(format: "%.2f", x) }
func f3(_ x: Double) -> String { String(format: "%.3f", x) }
let g0 = 9.80665

// MARK: A. engine curves --------------------------------------------------------------------------------------------
print("== A. Engine thrust / Isp vs ambient pressure (EngineSpec, published-figure calibration)")
for m in EngineModel.allCases {
    let s = m.spec
    let vac = s.fullThrottle(ambient: 0), sl = s.fullThrottle(ambient: Atmosphere.p0)
    let de: Double = 2 * s.exitRadius
    print("  \(m.name): F_SL \(f1(sl.thrust / 1000)) kN  F_vac \(f1(vac.thrust / 1000)) kN  Isp \(f1(sl.isp)) / \(f1(vac.isp)) s  " +
          "ṁ \(f1(vac.massFlow)) kg/s  exit Ø \(f2(de)) m (drawn \(f2(m.def.exitDiameterM)))  SL sep \(f2(sl.separation))  cycle \(s.cycle.rawValue)")
    if let p = s.figures {
        let ref: Double = p.reference == .seaLevel ? sl.thrust : vac.thrust
        check(abs(ref / p.thrust - 1) < 1e-3, "\(m.name) published \(p.reference == .seaLevel ? "SL" : "vac") thrust \(f1(p.thrust / 1000)) kN (model \(f1(ref / 1000)))")
        check(abs(vac.isp / p.ispVac - 1) < 1e-3, "\(m.name) published vacuum Isp \(f1(p.ispVac)) s (model \(f1(vac.isp)))")
        if let isl = p.ispSL {
            check(abs(sl.isp / isl - 1) < 0.03, "\(m.name) published SL Isp \(f1(isl)) s within 3 % (model \(f1(sl.isp)), not imposed)")
        }
        if let fo = p.thrustOther {
            let other: Double = p.reference == .seaLevel ? vac.thrust : sl.thrust
            check(abs(other / fo - 1) < 0.03, "\(m.name) published other thrust \(f1(fo / 1000)) kN within 3 % (model \(f1(other / 1000)))")
        }
    }
    // attached flow: F(pa) = F_vac − pa·Ae exactly, Isp linear in pa between SL and vac; Isp never falls with altitude
    var maxRes = 0.0, maxIspRes = 0.0, lastIsp = 0.0, mono = true
    for km in [0.0, 1, 2, 3, 5, 7.5, 10, 15, 20, 25, 30, 40, 50, 60, 80, 100, 120] {
        let pa: Double = Atmosphere.sample(altitude: km * 1000).pressure
        let p = s.fullThrottle(ambient: pa)
        if p.separation == 0 {
            maxRes = max(maxRes, abs(p.thrust - (vac.thrust - pa * s.exitArea)))
            if sl.separation == 0 {
                let lin: Double = vac.isp - (vac.isp - sl.isp) * pa / Atmosphere.p0
                maxIspRes = max(maxIspRes, abs(p.isp - lin))
            }
        }
        if p.isp < lastIsp - 1e-9 { mono = false }
        lastIsp = p.isp
    }
    check(maxRes < 1, "\(m.name) attached F(pa) = F_vac − pa·A_exit (max residual \(f3(maxRes)) N)")
    if sl.separation == 0 { check(maxIspRes < 0.01, "\(m.name) Isp(pa) = Isp_vac − (Isp_vac − Isp_SL)·pa/p0 (max \(f3(maxIspRes)) s)") }
    check(mono, "\(m.name) Isp rises monotonically with altitude")
}
print("  altitude curve (100 %):        alt km    pa Pa      Raptor 3 kN / s       RVac kN / s (sep)       Merlin 1D kN / s     RS-25 kN / s")
for km in [0.0, 2, 5, 10, 15, 20, 30, 50, 80] {
    let pa: Double = Atmosphere.sample(altitude: km * 1000).pressure
    var row = String(format: "  %30.0f %9.0f", km, pa)
    for m in [EngineModel.raptor3, .raptor3Vac, .merlin1D, .rs25] {
        let p = m.spec.fullThrottle(ambient: pa)
        row += String(format: "   %7.0f / %5.1f", p.thrust / 1000, p.isp) + (m == .raptor3Vac ? String(format: " (%.2f)", p.separation) : "")
    }
    print(row)
}
// flow separation: an RVac throttled at sea level separates; the cut nozzle beats the (fictitious) attached thrust
do {
    let s = EngineModel.raptor3Vac.spec
    let p40 = s.point(pcFrac: 0.4, combustion: 1, ambient: Atmosphere.p0)
    let mom: Double = p40.massFlow * s.cfm * s.cStar
    let attached: Double = mom + (p40.exitPressure - Atmosphere.p0) * s.exitArea
    print("  RVac at sea level, 40 %: separated \(f2(p40.separation)) of the bell, thrust \(f1(p40.thrust / 1000)) kN (attached-flow formula would give \(f1(attached / 1000)) kN)")
    check(p40.separation > 0 && p40.thrust > attached, "over-expanded vacuum bell separates and recovers thrust (Summerfield cut)")
    let r3 = EngineModel.raptor3.spec.fullThrottle(ambient: Atmosphere.p0)
    check(r3.separation == 0, "Raptor 3 sea-level bell attached at 100 % on the pad (pe \(f1(r3.exitPressure / 1000)) kPa)")
}

// MARK: B. start profiles + solid motor ----------------------------------------------------------------------------
print("== B. Start / shutdown transients by cycle (fastStart, sea level) + solid motor")
for m in EngineModel.allCases {
    let e = RaptorSim(def: m.def)
    e.fastStart = true
    e.ambient = Atmosphere.sample(altitude: m.vacuumOptimised ? 100_000 : 0)
    e.requestStart()
    var t = 0.0, tMain: Double? = nil, t90: Double? = nil
    while t < 20 {
        e.step(dt: 0.02); t += 0.02
        if tMain == nil && e.phase == .mainstage { tMain = t }
        if t90 == nil && e.pcFrac >= 0.9 { t90 = t }
    }
    e.requestShutdown()
    var ts = 0.0
    while e.thrust > 0.01 * m.spec.vacuumThrust && ts < 10 { e.step(dt: 0.02); ts += 0.02 }
    print("  \(m.name) (\(e.spec.cycle.rawValue)): mainstage at \(f2(tMain ?? -1)) s, 90 % Pc at \(f2(t90 ?? -1)) s, thrust < 1 % \(f2(ts)) s after cutoff")
}
do {
    let e = RaptorSim(def: EngineSpec.solidBoosterDef, spec: EngineSpec.solidBooster)
    e.fastStart = true
    e.ambient = Atmosphere.sample(altitude: 0)
    e.requestStart()
    var t = 0.0, impulse = 0.0, burned = 0.0, lit: Double? = nil, out: Double? = nil, triedShutdown = false, stillLit = false
    e.throttleCmd = 0.3
    while t < 200 {
        e.step(dt: 0.02); t += 0.02
        impulse += e.thrust * 0.02; burned += e.massFlow * 0.02
        if lit == nil && e.phase == .mainstage { lit = t }
        if t > 30 && !triedShutdown { triedShutdown = true; e.requestShutdown(); stillLit = e.phase == .mainstage }
        if lit != nil && out == nil && e.phase == .shutdown { out = t }
    }
    let isp: Double = impulse / max(burned, 1) / g0
    let s = EngineSpec.solidBooster
    print("  Solid booster: lit \(f2(lit ?? -1)) s, burnout \(f1(out ?? -1)) s, grain \(f1(burned / 1000)) t, total impulse \(f1(impulse / 1e6)) MN·s, mean Isp(SL) \(f1(isp)) s; " +
          "F_SL \(f1(s.seaLevelThrust / 1000)) kN, Isp \(f1(s.seaLevelIsp)) / \(f1(s.vacuumIsp)) s")
    check(stillLit, "solid motor ignores a shutdown command once lit")
    check(abs(burned / 55_000 - 1) < 0.01 && out != nil, "solid motor burns its whole grain, then tails off")
}

// MARK: C. rocket equation ------------------------------------------------------------------------------------------
print("== C. Δv per stage vs the rocket equation")
do {
    // stand-alone: the TSR upper stage + 10 t payload in vacuum, RVac at 100 % until the depletion cutoff
    let design = FlightDesign.tsr()
    let seg = FlightSegment(design.upper, offset: .zero)
    let e = RaptorSim(def: EngineModel.raptor3Vac.def)
    e.fastStart = true; e.externalFeed = true
    e.ambient = Atmosphere.sample(altitude: 300_000)
    let payload = 10_000.0
    func mass() -> Double { var m = payload; for it in seg.items() { m += it.0 }; return m }
    let m0: Double = mass()
    let mr: Double = design.upper.mixtureRatio
    let usable: Double = min(seg.lox * (1 + mr) / mr, seg.ch4 * (1 + mr))
    let isp: Double = e.spec.vacuumIsp
    let predicted: Double = isp * g0 * log(m0 / (m0 - usable))
    e.requestRelight()
    var dv = 0.0, t = 0.0
    while t < 2000 {
        e.feedDepleted = seg.lox <= 0 || seg.ch4 <= 0
        e.step(dt: FlightSim.dt)
        seg.lox = max(0, seg.lox - e.oxFlow * FlightSim.dt)
        seg.ch4 = max(0, seg.ch4 - e.fuelFlow * FlightSim.dt)
        dv += e.thrust / mass() * FlightSim.dt
        t += FlightSim.dt
        if e.phase == .safed && t > 10 { break }
    }
    print("  upper stage + 10 t, vacuum, to depletion: m0 \(f1(m0 / 1000)) t, usable \(f1(usable / 1000)) t, Isp \(f1(isp)) s → rocket equation \(f1(predicted)) m/s, integrated \(f1(dv)) m/s; cutoffs \(e.depletionCutoffs), left LOX \(f1(seg.lox)) kg CH4 \(f1(seg.ch4)) kg")
    check(abs(dv / predicted - 1) < 0.005, "integrated Δv within 0.5 % of the rocket equation (start / tail-off transients only)")
    check(e.depletionCutoffs == 1, "engine shuts down by itself when a tank runs dry (depletion cutoff)")
}
do {
    // in flight: TSR nominal, stage-2 readout Δv at T+250 minus at engine-out vs ∫ thrust / m dt
    let f = FlightSim()
    f.launch()
    var dv0: Double? = nil, integ = 0.0, done = false
    var readAt250: StagePropellantReadout? = nil
    while f.time < 900 && !done {
        f.step()
        guard let tp = f.tPlus, let ub = f.bodyU else { continue }
        if tp >= 250 && dv0 == nil {
            let r = f.stageReadouts()[1]
            dv0 = r.deltaV; readAt250 = r
        }
        if dv0 != nil {
            integ += f.rvac.sim.thrust / ub.mass * FlightSim.dt
            if f.seco != nil && f.rvac.sim.thrust <= 0 { done = true }
        }
    }
    let r1 = f.stageReadouts()[1]
    let used: Double = (dv0 ?? 0) - r1.deltaV
    print("  TSR S2 readout at T+250: Δv left \(f1(dv0 ?? 0)) m/s, Isp \(f1(readAt250?.isp ?? 0)) s, burn left \(f1(readAt250?.burnTime ?? 0)) s; after SECO: Δv left \(f1(r1.deltaV)) m/s, \(f1(r1.usable / 1000)) t usable")
    print("  readout Δv used \(f1(used)) m/s vs integrated thrust / mass \(f1(integ)) m/s")
    check(abs(used / integ - 1) < 0.003, "stage readout matches the integrated burn (rocket equation, within 0.3 %)")
    let s1 = f.mecoInfo?.stages.first
    print("  booster readout at MECO: \(f1((s1?.usable ?? 0) / 1000)) t usable, Δv left \(f1(s1?.deltaV ?? 0)) m/s")
}

do {
    // propellant margin of the TSR: what the 5 t banana leaves, and how much payload that margin would carry
    for pay in [5.0, 40.0, 70.0] {
        var d = FlightDesign.tsr()
        d.payload.mass = pay * 1000
        let f = FlightSim(design: d)
        f.launch()
        var paySep: Double? = nil
        while f.time < 1500 {
            f.step()
            if f.phase == "done" && paySep == nil { paySep = f.time }
            if let p = paySep, f.time - p > 5 { break }
        }
        let u = f.snapshot(f.bodyU)
        let s2 = f.secoInfo?.stages.last
        print(String(format: "  payload %4.0f t: %@ · apo %.1f / peri %.1f km · S2 left %.1f t (%.1f %% of the load) · S2 Δv left at SECO %.0f m/s · booster left %.1f t",
                     pay, u.orbitAchieved ? "ORBIT" : "MISSED", (u.apoapsis ?? 0) / 1000, (u.periapsis ?? 0) / 1000,
                     u.upperPropellant / 1000, u.upperPropellant / 3000, s2?.deltaV ?? 0, u.boosterPropellant / 1000))
    }
}

// MARK: D. ullage start interlock -----------------------------------------------------------------------------------
print("== D. Ullage: engines cannot start with unsettled propellant")
do {
    let e = RaptorSim(def: EngineModel.raptor3Vac.def)
    e.fastStart = true; e.externalFeed = true
    e.feedReady = false
    e.requestRelight()
    for _ in 0..<100 { e.step(dt: 0.02) }
    check(e.phase == .safed && e.startPending, "unit: start held for 2 s while the feed is unsettled (phase \(e.phase.rawValue))")
    e.feedReady = true
    e.step(dt: 0.02)
    check(e.phase == .spinStart && !e.startPending, "unit: start proceeds the step the propellant settles")
    let e2 = RaptorSim(def: EngineModel.raptor3Vac.def)
    e2.feedReady = false
    e2.requestRelight()
    for _ in 0..<1600 { e2.step(dt: 0.02) }
    check(e2.startAborts == 1 && e2.phase == .safed, "unit: a start held 30 s is abandoned")
}
func coastScenario(rcs: Bool) -> (heldEvent: Bool, startedAfter: Double?, abandoned: Bool, maxU: Double) {
    let f = FlightSim()
    f.launch()
    while f.time < 900 && f.phase != "done" { f.step() }
    for _ in 0..<500 { f.step() }                                     // 10 s of quiet coast after deployment
    f.setAutopilot(false)
    var m = f.manual ?? ManualInput()
    m.throttle = 0; m.translate = DVec3(0, -1, 0)                     // retro RCS: the liquid floats forward
    f.manual = m
    var maxU = 0.0
    for _ in 0..<150 { f.step(); for t in f.segU.tanks { maxU = max(maxU, t.slosh.u) } }   // 3 s
    m.translate = .zero; f.manual = m
    for _ in 0..<250 { f.step(); for t in f.segU.tanks { maxU = max(maxU, t.slosh.u) } }   // 5 s drifting
    m.throttle = 1; m.rcs = rcs; f.manual = m
    let t0 = f.time
    var started: Double? = nil
    let nEv = f.events.count
    for _ in 0..<2000 {
        f.step()
        if started == nil && f.rvac.sim.phase.isStarting && !f.rvac.sim.startPending { started = f.time - t0 }
        if started != nil { break }
    }
    let ev = f.events[nEv...]
    let held = ev.contains { $0.kind == "ullage" && $0.text.contains("held") }
    let abandoned = f.rvac.sim.startAborts > 0
    return (held, started, abandoned, maxU)
}
do {
    let a = coastScenario(rcs: true)
    print("  coast after deployment, 3 s retro RCS: liquid lifted up to \(f2(a.maxU)) m; throttle up with RCS → start \(a.startedAfter.map { "after " + f1($0) + " s of ullage" } ?? "never")")
    check(a.heldEvent, "in flight: the start is held while the propellant floats (event logged)")
    check(a.startedAfter != nil && (a.startedAfter ?? 0) > 0.5, "in flight: RCS ullage settles the tanks and the engine lights")
    let b = coastScenario(rcs: false)
    print("  same with the RCS valves closed → start \(b.startedAfter.map { "after " + f1($0) + " s" } ?? "never"), abandoned \(b.abandoned)")
    check(b.startedAfter == nil && b.abandoned, "in flight: no ullage → no start (held, then abandoned after 30 s)")
}

// MARK: E. slosh -----------------------------------------------------------------------------------------------------
print("== E. Slosh: spring-mass damping, steady thrust vs coast / flip")
do {
    func decay(_ h: Double, _ baffles: BaffleSpec) -> (model: Double, measured: Double, omega: Double) {
        var s = SloshState()
        s.q = SIMD2(0.2, 0)
        let input = SloshInput(axial: 10, lateral: .zero, linearLateral: .zero, rate: .zero)
        var peaks: [Double] = []
        var prev = 0.2, prev2 = 0.2
        for _ in 0..<6000 {
            SloshModel.step(&s, input: input, liquid: 100_000, radius: 2.88, height: h, travel: 1, baffles: baffles, dt: 0.02)
            let x = s.q.x
            if prev > prev2 && prev > x && prev > 1e-6 { peaks.append(prev) }
            prev2 = prev; prev = x
            if peaks.count > 6 { break }
        }
        var zm = 0.0
        if peaks.count >= 3 {
            let n = Double(peaks.count - 1)
            let d: Double = log(peaks[0] / peaks[peaks.count - 1]) / n
            zm = d / (4 * Double.pi * Double.pi + d * d).squareRoot()
        }
        let p = SloshModel.parameters(radius: 2.88, height: h, accel: 10, baffles: baffles)
        let zFree: Double = SloshModel.freeDrag / (2 * p.omega)
        return (p.zeta + zFree, zm, p.omega)
    }
    for (label, h, b) in [("smooth wall, h 5.0 m", 5.0, BaffleSpec.none),
                          ("baffled 1.2 m, surface 0.1 m above a ring", 6.1, BaffleSpec(spacing: 1.2, widthRatio: 0.15)),
                          ("baffled 1.2 m, surface between rings", 5.4, BaffleSpec(spacing: 1.2, widthRatio: 0.15))] {
        let r = decay(h, b)
        print("  \(label): ω \(f2(r.omega)) rad/s, ζ model \(f3(r.model)), from the decay \(f3(r.measured))")
        check(abs(r.measured - r.model) < 0.15 * r.model + 0.002, "\(label): measured damping matches the model")
    }
    let p = SloshModel.parameters(radius: 2.88, height: 5, accel: 10, baffles: BaffleSpec(spacing: 1.2, widthRatio: 0.15))
    print("  steady 10 m/s² thrust, 0.3 m/s² side acceleration: slosh mass offset \(f3(0.3 / (p.omega * p.omega))) m (\(f1(p.fraction * 100)) % of the liquid)")
}
do {
    let f = FlightSim()
    f.sloshEnabled = true                                             // Settings → Fuel slosh is off by default
    f.launch()
    var steady = (0.0, 0.0), ses = (0.0, 0.0), coast = (0.0, 0.0), flip = (0.0, 0.0)
    while f.time < 900 && f.phase != "done" {
        f.step()
        guard let tp = f.tPlus else { continue }
        var q = 0.0, fo = 0.0
        for t in f.segU.tanks { q = max(q, simd_length(t.slosh.q)); fo = max(fo, simd_length(t.slosh.force)) }
        var qb = 0.0, fb = 0.0
        for t in f.segB.tanks { qb = max(qb, simd_length(t.slosh.q)); fb = max(fb, simd_length(t.slosh.force)) }
        if tp > 240 && tp < 470 { steady = (max(steady.0, q), max(steady.1, fo)) }
        if let s = f.ses, f.time - s >= 0, f.time - s < 12 { ses = (max(ses.0, q), max(ses.1, fo)) }
        if f.phase == "s2Coast" || f.phase == "mecoCoast" { coast = (max(coast.0, q), max(coast.1, fo)) }
        if f.boosterMode == "flip" { flip = (max(flip.0, qb), max(flip.1, fb)) }
    }
    print("  TSR upper stage, max slosh offset / force: steady S2 burn \(f3(steady.0)) m / \(f1(steady.1 / 1000)) kN · first 12 s after SES \(f3(ses.0)) m / \(f1(ses.1 / 1000)) kN · MECO→SES coast \(f3(coast.0)) m")
    print("  spent booster during the RCS flip: \(f3(flip.0)) m / \(f1(flip.1 / 1000)) kN")
    check(steady.0 < 0.02, "negligible under steady thrust (S2 burn offset < 2 cm)")
    check(coast.0 > 5 * steady.0 && ses.1 > 5 * steady.1, "noticeable in coast and at the burn start after it")
    check(flip.0 > 0.1, "noticeable in the booster flip")
    let samples = f.propellantSamples
    print("  PropellantMassSample count \(samples.count); e.g. \(samples.first.map { "\($0.tankID): \(f1($0.mass)) kg, com y \(f2($0.com.y)) m, slosh mass \(f1($0.sloshMass)) kg" } ?? "—")")
}

print(fails == 0 ? "ALL PROPULSION CHECKS PASS" : "\(fails) PROPULSION CHECK(S) FAILED")
