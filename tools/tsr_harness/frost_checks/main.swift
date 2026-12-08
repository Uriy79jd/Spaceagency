// Frost checks (TankFrost.swift + FlightSim+FrostExport.swift): the visible frost line against the real liquid level
// through a nominal TSR ascent, the free-surface tilt under lateral acceleration, the receding lag (sea level vs
// vacuum vs max-q), growth on refill, splash hysteresis, substances. Build:
//   MAIN=tools/tsr_harness/frost_checks/main.swift CHECKS="" work/frost/harness_build.sh
import Foundation
import simd

var fails = 0
func check(_ ok: Bool, _ label: String, _ detail: String) {
    if !ok { fails += 1 }
    print("  [\(ok ? "PASS" : "FAIL")] \(label): \(detail)")
}
func f2(_ v: Double) -> String { String(format: "%.2f", v) }

// MARK: 1. nominal ascent: frost line vs liquid level per tank
print("== nominal ascent (TSR): liquid level vs visible frost line, segment frame (m)")
let f = FlightSim()
let field = TankFrostField()
field.update(f.tankLiquidStates(), dt: 0, spinUp: true)
let ids = ["booster.lox", "booster.ch4", "upper.lox", "upper.ch4"]
var padOK = true
var padDetail = ""
for id in ids {
    guard let s = f.tankLiquidStates().first(where: { $0.tankID == id }), let o = field.output(id) else { continue }
    padOK = padOK && abs(o.frostTop - s.level) < 0.15 && o.opaqueTop > s.level - 0.3
    padDetail += "\(id) level \(f2(s.level)) frost \(f2(o.frostTop)) opaque \(f2(o.opaqueTop)) wall \(f2(s.wallBottom))–\(f2(s.wallTop)) · "
}
check(padOK, "pad (after the loading history): frost line sits on each tank's liquid level", padDetail)
f.launch()
var lastPrint = -10.0
var neverBelow = true
var worstBelow = 0.0
var monotonic = true
var lastTop: [String: Double] = [:]
var lagAtMECO: [String: Double] = [:]
var maxLagB = 0.0
var maxQ = 0.0
var tMECO: Double? = nil
var frostTime = 0.0
var frostUpdates = 0
print("   T+     alt km   q kPa | B.LOX lvl  frost  opaque  wet   cold | B.CH4 lvl  frost | U.LOX lvl  frost | U.CH4 lvl  frost | flake")
while f.time < 700 {
    f.step()
    let states = f.tankLiquidStates()
    let c0 = Date().timeIntervalSince1970
    field.update(states, dt: FlightSim.dt, spinUp: false)
    frostTime += Date().timeIntervalSince1970 - c0
    frostUpdates += 1
    guard let tp = f.tPlus else { continue }
    if let b = f.bodyB { maxQ = max(maxQ, b.dynamicPressure) }
    if tMECO == nil, f.events.contains(where: { $0.kind == "MECO" }) {
        tMECO = tp
        for id in ids {
            if let s = states.first(where: { $0.tankID == id }), let o = field.output(id) { lagAtMECO[id] = o.frostTop - s.level }
        }
    }
    for id in ids {
        guard let s = states.first(where: { $0.tankID == id }), let o = field.output(id) else { continue }
        if s.mass > 1 && o.frostTop > s.wallBottom {
            let below: Double = s.level - o.frostTop
            if below > 0.05 && s.fill > 0.02 { neverBelow = false; worstBelow = max(worstBelow, below) }
        }
        if let lt = lastTop[id], o.frostTop > lt + 0.02 && o.frostTop > s.level + 0.02 { monotonic = false }
        lastTop[id] = o.frostTop
        if id == "booster.lox" && tp < 200 { maxLagB = max(maxLagB, o.frostTop - s.level) }
    }
    if tp - lastPrint >= 10 {
        lastPrint = tp
        func row(_ id: String, full: Bool) -> String {
            guard let s = states.first(where: { $0.tankID == id }), let o = field.output(id) else { return " (gone)          " }
            if full {
                return String(format: " %8.2f %6.2f %6.2f %6.2f %6.2f", s.level, o.frostTop, o.opaqueTop, o.wetTop, o.coldTop)
            }
            return String(format: " %8.2f %6.2f", s.level, o.frostTop)
        }
        let b = f.bodyB ?? f.bodyU
        let alt: Double = (b?.altitude ?? 0) / 1000
        let q: Double = (b?.dynamicPressure ?? 0) / 1000
        let fl: Double = field.output("booster.lox")?.flaking ?? 0
        print(String(format: "  %6.1f %7.2f %7.2f |", tp, alt, q) + row("booster.lox", full: true) + " |" + row("booster.ch4", full: false)
              + " |" + row("upper.lox", full: false) + " |" + row("upper.ch4", full: false) + String(format: " | %.2f", fl))
    }
}
check(neverBelow, "frost line never below the liquid level while the wall is frosted (frost where liquid is)",
      String(format: "worst %.2f m below", worstBelow))
check(monotonic, "frost line never climbs above the liquid during ascent (grows upward only by refilling)", "")
let lagB: Double = lagAtMECO["booster.lox"] ?? 0
check(lagB > 0.5, "frost line lags the falling LOX level (does not snap down)", String(format: "booster LOX frost line %.2f m above the liquid at MECO, peak lag %.2f m", lagB, maxLagB))
print(String(format: "  frost model cost: %.3f ms per 50 Hz call on average (export + update, 4 tanks; steps at 10 Hz) · max-q %.1f kPa", frostTime / Double(frostUpdates) * 1000, maxQ / 1000))

// MARK: 2. free-surface tilt under a steady lateral acceleration
print("== free-surface tilt (TSR upper LOX tank alone, 9.8 m/s² axial + 2.0 m/s² lateral +X)")
do {
    let spec = TankSpec(id: "t.lox", role: .oxidizer, substance: .lox, density: 1200, radius: 2.88, baseY: 1.6, height: 9, capacity: 150_000, load: 0.6)
    let t = FlightTank(spec: spec, fresh: true)
    let inp = SloshInput(axial: 9.8, lateral: SIMD2(2.0, 0), linearLateral: SIMD2(2.0, 0), rate: .zero)
    for _ in 0..<3000 {
        SloshModel.step(&t.slosh, input: inp, liquid: t.mass, radius: spec.radius, height: t.liquidHeight, travel: t.travel, baffles: spec.baffles, dt: 0.02)
    }
    let s = FlightSim.liquidState(t, segment: "upper", ambient: FrostAmbient())
    let want: Double = -2.0 / 9.8
    let hiX: Double = s.level + s.slope.x * spec.radius
    let loX: Double = s.level - s.slope.x * spec.radius
    check(abs(s.slope.x - want) < 0.01 * 2 + 0.05 * abs(want), "steady tilt equals −a_lat/a_axial (liquid piles up opposite the acceleration)",
          String(format: "slope %.4f vs %.4f · surface at −X wall %.2f m, +X wall %.2f m (axis %.2f)", s.slope.x, want, loX, hiX, s.level))
    // released: it sloshes and settles back flat
    let calm = SloshInput(axial: 9.8, lateral: .zero, linearLateral: .zero, rate: .zero)
    var peak = 0.0
    for k in 0..<4000 {
        SloshModel.step(&t.slosh, input: calm, liquid: t.mass, radius: spec.radius, height: t.liquidHeight, travel: t.travel, baffles: spec.baffles, dt: 0.02)
        if k > 25 { peak = max(peak, abs(FlightSim.liquidState(t, segment: "upper", ambient: FrostAmbient()).slope.x)) }
    }
    let after = FlightSim.liquidState(t, segment: "upper", ambient: FrostAmbient())
    check(abs(after.slope.x) < 0.02, "released, it sloshes and settles flat (at rest the line is level)",
          String(format: "slosh peak slope %.3f after release, %.4f after 80 s", peak, after.slope.x))
}

// MARK: 3. receding lag: drop the level 8 m at once, time until the frost line has followed 4 m
func recede(_ amb: FrostAmbient, label: String) -> Double {
    let spec = TankSpec(id: "r.lox", role: .oxidizer, substance: .lox, density: 1200, radius: 2.88, baseY: 0, height: 20, capacity: 520_000, load: 0.9)
    let t = FlightTank(spec: spec, fresh: true)
    let fld = TankFrostField()
    var pad = FrostAmbient(); pad.airspeed = 5
    fld.update([FlightSim.liquidState(t, segment: "s", ambient: pad)], dt: 0, spinUp: true)
    let l0: Double = FlightSim.liquidState(t, segment: "s", ambient: pad).level
    t.mass -= 8 * 1200 * Double.pi * 2.88 * 2.88
    var time = 0.0
    var done: Double? = nil
    while time < 7_200 {
        let s = FlightSim.liquidState(t, segment: "s", ambient: amb)
        fld.update([s], dt: 0.5, spinUp: false)
        time += 0.5
        if done == nil, let o = fld.output("r.lox"), o.frostTop < l0 - 4 { done = time }
        if done != nil { break }
    }
    let o = fld.output("r.lox")!
    print(String(format: "  %@: frost line 4 m down after %@ (level %.2f → %.2f, wet top %.2f, wet %.2f)", label,
                 done.map { String(format: "%.0f s", $0) } ?? "> 7200 s", l0, l0 - 8, o.wetTop, o.wetAmount))
    return done ?? 1e9
}
print("== receding lag after an 8 m level drop")
var sl = FrostAmbient(); sl.airspeed = 5
var mq = FrostAmbient(); mq.pressure = 19_000; mq.temperature = 217; mq.density = 0.31; mq.airspeed = 420; mq.mach = 1.4; mq.dynamicPressure = 27_000; mq.altitude = 12_000
var vac = FrostAmbient(); vac.pressure = 0; vac.temperature = 220; vac.density = 0; vac.altitude = 200_000
let tSL = recede(sl, label: "sea level, 5 m/s wind")
let tMQ = recede(mq, label: "max-q (12 km, M1.4, 27 kPa)")
let tVac = recede(vac, label: "vacuum, sunlit")
check(tMQ < tSL && tSL < tVac, "lag ordering: max-q fastest, vacuum slowest", String(format: "%.0f s < %.0f s < %.0f s", tMQ, tSL, tVac))
check(tMQ > 8 && tVac > 120, "never snaps: tens of seconds even under max-q, minutes in vacuum", "")

// MARK: 4. refill: frost grows upward with the liquid, never beyond it
print("== refill on the pad (empty warm tank filled to 50 % over 20 min)")
do {
    let spec = TankSpec(id: "g.lox", role: .oxidizer, substance: .lox, density: 1200, radius: 2.88, baseY: 0, height: 20, capacity: 520_000, load: 0)
    let t = FlightTank(spec: spec, fresh: true)
    let fld = TankFrostField()
    var pad = FrostAmbient(); pad.airspeed = 5
    fld.update([FlightSim.liquidState(t, segment: "s", ambient: pad)], dt: 0, spinUp: false)
    var ok = true
    var time = 0.0
    while time < 1_800 {
        if time < 1_200 { t.mass = 0.5 * spec.capacity * time / 1_200 }
        let s = FlightSim.liquidState(t, segment: "s", ambient: pad)
        fld.update([s], dt: 1, spinUp: false)
        time += 1
        let o = fld.output("g.lox")!
        if o.frostTop > s.level + 0.3 { ok = false }
        if Int(time) % 300 == 0 { print(String(format: "  t %5.0f s  level %.2f  frost %.2f  thickness %.2f", time, s.level, o.frostTop, o.thickness)) }
    }
    let s = FlightSim.liquidState(t, segment: "s", ambient: pad)
    let o = fld.output("g.lox")!
    check(ok && abs(o.frostTop - s.level) < 0.3, "frost grows up behind the rising liquid and stops at it", String(format: "level %.2f frost %.2f", s.level, o.frostTop))
}

// MARK: 5. splash: a 2 s slosh wave 0.5 m up the wall barely frosts above the old line
print("== slosh splash hysteresis")
do {
    let spec = TankSpec(id: "h.lox", role: .oxidizer, substance: .lox, density: 1200, radius: 2.88, baseY: 0, height: 20, capacity: 520_000, load: 0.7)
    let t = FlightTank(spec: spec, fresh: true)
    let fld = TankFrostField()
    var pad = FrostAmbient(); pad.airspeed = 5
    var s = FlightSim.liquidState(t, segment: "s", ambient: pad)
    fld.update([s], dt: 0, spinUp: true)
    let before: Double = fld.output("h.lox")!.frostTop
    for k in 0..<120 {
        s.slope = k < 20 ? SIMD2(0.35, 0) : .zero                          // wave ~1 m up the +X wall for 2 s
        fld.update([s], dt: 0.1, spinUp: false)
    }
    let after: Double = fld.output("h.lox")!.frostTop
    check(after - before < 0.15, "a brief splash does not re-frost upward beyond a small amount", String(format: "frost line %.2f → %.2f m", before, after))
}

// MARK: 6. substances
print("== substances (pad loading history)")
do {
    func padFrost(_ sub: PropellantSubstance, insulated: Bool = false) -> TankFrostOutput {
        let spec = TankSpec(id: "s.\(sub.rawValue)", role: sub == .lox ? .oxidizer : .fuel, substance: sub, density: sub.densityDensified, radius: 1.8,
                            baseY: 0, height: 10, capacity: sub.densityDensified * Double.pi * 1.8 * 1.8 * 9.5, load: 0.9)
        let t = FlightTank(spec: spec, fresh: true)
        var st = FlightSim.liquidState(t, segment: "s", ambient: FrostAmbient())
        st.insulated = insulated
        let fld = TankFrostField()
        fld.update([st], dt: 0, spinUp: true)
        return fld.output(spec.id)!
    }
    let lox = padFrost(.lox), ch4 = padFrost(.ch4), rp1 = padFrost(.rp1), lh2 = padFrost(.lh2), sofi = padFrost(.lh2, insulated: true)
    print(String(format: "  frost top / thickness: LOX %.2f/%.2f  CH4 %.2f/%.2f  RP-1 %.2f/%.2f  LH2 %.2f/%.2f  LH2+SOFI %.2f/%.2f",
                 lox.frostTop, lox.thickness, ch4.frostTop, ch4.thickness, rp1.frostTop, rp1.thickness, lh2.frostTop, lh2.thickness, sofi.frostTop, sofi.thickness))
    check(rp1.frostTop < 0 && lox.frostTop > 8 && ch4.frostTop > 8, "RP-1 never frosts; LOX and CH4 frost to the level", "")
    check(lh2.thickness > lox.thickness, "LH2 frosts heaviest (air condenses on a 20 K wall)", "")
    check(sofi.thickness < 0.25 * lh2.thickness, "foam-insulated tank: warm skin, at most a trace of rime (the renderer draws none)",
          String(format: "thickness %.2f vs bare %.2f", sofi.thickness, lh2.thickness))
}

print(fails == 0 ? "  ALL FROST CHECKS PASS" : "  \(fails) FROST CHECK(S) FAILED")
