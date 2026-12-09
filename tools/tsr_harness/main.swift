// TSR launch-to-orbit harness: flies the full autopilot profile headless and prints the key numbers per case, then
// keeps flying until the spent booster and the fairing halves are down (entry heating per part, splashdown) and prints
// that too. `th checks` (also run after the cases) flies the entry-heating / water reference checks.
// Build (macOS / Linux with a Swift toolchain), from the repo root:
//   tools/tsr_harness/build.sh && /tmp/tsr_harness/tsr
// The Python mirror (tools/tsr_harness/tsr_model.py + tsr_heating.py + tsr_water.py, entry_checks.py) prints the same
// for the flight cases it mirrors (see work notes for what still differs); the rigid-body / aero / structure checks
// (rigid_checks.swift) have a Python counterpart in tsr_rigid.py.
import Foundation
import simd

struct Case { let name: String; let actions: [(Double, (FlightSim) -> Void)] }

let cases: [Case] = [
    Case(name: "nominal", actions: []),
    Case(name: "outer_out_T30", actions: [(30, { $0.setEnabled("booster.engine.3", false) })]),
    Case(name: "centre_out_T60", actions: [(60, { $0.setEnabled("booster.engine.0", false) })]),
    Case(name: "two_out_T90", actions: [(90, { f in f.setEnabled("booster.engine.1", false); f.setEnabled("booster.engine.2", false) })]),
    Case(name: "rcs_out", actions: [(10, { f in f.setEnabled("upper.rcs.0", false); f.setEnabled("booster.rcs.5", false) })]),
    Case(name: "early_fairing_T75", actions: [(75, { $0.separateFairing(by: "player") })]),
    // a hard manual pitch-over at max-Q (45° nose-down command): the stack must overstress and break apart
    Case(name: "hard_pitch_maxQ", actions: [(48, { f in f.setAutopilot(false); f.manual?.targetPitchDeg -= 45 })]),
]

func km(_ v: Double?) -> String { v.map { String(format: "%.2f", $0 / 1000) } ?? "—" }
func show(_ label: String, _ t: FlightTelemetry?) {
    guard let t = t else { print("  \(label): —"); return }
    print(String(format: "  %@: T+%.2f s  alt %.2f km  v %.1f m/s (air %.1f)  apo %@ / peri %@ km",
                 label, t.tPlus ?? -1, t.altitude / 1000, t.speedInertial, t.speedRelative, km(t.apoapsis), km(t.periapsis)))
}

/// Per-part entry summary of the pieces that came back down (peak skin vs limit, peak absorbed flux, failures, water).
func entryReport(_ f: FlightSim) {
    for name in ["booster", "fairing.plusX", "fairing.minusX"] {
        guard let env = f.segEnv[name] else { continue }
        var worst = (name: "", t: 0.0, lim: 1.0)
        var peakQ = (name: "", q: 0.0)
        for (k, s) in env.sections.enumerated() {
            let sk = env.skins[k]
            let lim = HeatingModel.failLimit(s.material, ablatorLeft: sk.ablator, hadAblator: s.ablator > 0)
            if sk.peakTemp / lim > worst.t / worst.lim { worst = (s.name, sk.peakTemp, lim) }
            if sk.peakFlux > peakQ.q { peakQ = (s.name, sk.peakFlux) }
        }
        let heatFails = f.failures.filter { $0.segment == name && !{ if case .slam = $0.cause { return true }; if case .breach = $0.cause { return true }; return false }($0) }
        print(String(format: "  entry %@: peak flux %.0f kW/m² (%@) · hottest %@ %.0f K / limit %.0f K (%.0f%%) · heat failures %d%@",
                     name, peakQ.q / 1000, peakQ.name, worst.name, worst.t, worst.lim, 100 * worst.t / worst.lim, heatFails.count,
                     env.burnedUp ? " · BURNT UP" : ""))
        let slam = env.water.map { $0.peakSlam }.max() ?? 0
        let broken = env.water.filter { $0.broken }.count
        if slam > 0 || broken > 0 {
            print(String(format: "  water %@: peak slam %.2f MPa · %d/%d sections broken · %@", name, slam / 1e6, broken, env.sections.count,
                         env.destroyed ? "wrecked" : "intact"))
        }
    }
    let dv = f.crash.debris
    if !dv.isEmpty {
        print(String(format: "  crash debris: %d pieces (asleep %d, afloat %d, sunk %d, awake %d)", dv.count, dv.filter { $0.sleeping }.count,
                     dv.filter { $0.floating }.count, dv.filter { $0.sunk }.count, dv.filter { !$0.settled }.count))
    }
    for e in f.events where ["splashdown", "partFailed", "burnUp", "sinking", "crash"].contains(e.kind) && !e.text.contains("upper") {
        print(String(format: "  [T+%7.2f] %-12@ %@", e.tPlus ?? -1, e.kind, e.text))
    }
}

func runCases(_ only: String?) {
    for c in cases where only == nil || only == c.name {
        let f = FlightSim()
        f.scheduled = c.actions
        f.launch()
        var paySep: Double? = nil
        var bMaxQ = 0.0, bMaxG = 0.0
        var bSplash: Double? = nil
        func track() {
            if let b = f.bodyB, !b.landed, f.sep != nil {
                bMaxQ = max(bMaxQ, b.dynamicPressure)
                bMaxG = max(bMaxG, simd_length(b.nonGravAccelBody) / Atmosphere.g0)
            }
            if bSplash == nil, let e = f.events.last(where: { ($0.kind == "splashdown" || $0.kind == "impact") && $0.text.hasPrefix("booster") }) {
                bSplash = e.tPlus
            }
        }
        while f.time < 4000 {
            f.step()
            track()
            if f.phase == "done" && paySep == nil { paySep = f.time }
            if let p = paySep, f.time - p > 20 { break }
            if let u = f.body(of: f.segU), u.landed { break }
            if f.phase == "breakup", f.bodies.allSatisfy({ $0.landed }) { break }
        }
        print("== \(c.name)")
        for e in f.events where ["MECO", "stageSep", "SES", "SECO", "fairingSep", "payloadSep", "replan", "engineOut", "maxQ", "impact", "payloadHeat", "circBurn",
                                 "boosterFlip", "boosterEntryAttitude", "gridFins", "structFlex", "structFail", "breakup"].contains(e.kind) {
            print(String(format: "  [T+%7.2f] %-12@ %@", e.tPlus ?? -1, e.kind, e.text))
        }
        show("MECO", f.mecoInfo); show("SES ", f.sesInfo); show("SECO", f.secoInfo)
        print(String(format: "  separation clearance at SES (RVac exit above interstage top): %.2f m", f.sepClearance ?? -1))
        let u = f.snapshot(f.bodyU)
        print("  final upper stage: apo \(km(u.apoapsis)) km  peri \(km(u.periapsis)) km  incl \(String(format: "%.3f", u.inclinationDeg))°")
        if let p = f.bodyP {
            let ap = OrbitFrames.apsides(p.comWorld, p.velocity)
            print("  banana: apo \(km(ap.apoapsis)) km  peri \(km(ap.periapsis)) km")
        }
        print(String(format: "  target %.0f km (shortfall %.1f km) · %@ · S2 propellant left %.2f t · booster left %.2f t · N2 B %.0f / U %.0f kg",
                     u.targetAltitude / 1000, u.shortfall / 1000, u.orbitAchieved ? "ORBIT ACHIEVED" : "ORBIT MISSED",
                     u.upperPropellant / 1000, u.boosterPropellant / 1000, u.boosterN2, u.upperN2))
        print(String(format: "  payload heating: peak %.0f W/m², skin %.0f K, flags %@", f.heatPeakFlux, f.heatPeakSkinT, f.heatFlags.joined(separator: ",")))
        print(String(format: "  structure: peak load %.0f%% at %@ (T+%.1f) · %@", f.peakLoad * 100, f.peakLoadJoint, f.peakLoadT,
                     f.events.contains { $0.kind == "structFail" } ? "BROKE APART" : (f.events.contains { $0.kind == "structFlex" } ? "flex warning, intact" : "intact")))
        // upper stage (the ship) on its ascent: hottest part vs its limit
        if let ub = f.bodyU {
            var hot = (name: "", t: 0.0, lim: 1.0)
            for p in f.partThermals(ub) {
                let peak = f.segEnv[p.segment].map { e in e.skins[e.sections.firstIndex { $0.name == p.section } ?? 0].peakTemp } ?? 0
                if peak / p.limit > hot.t / hot.lim { hot = (p.section, peak, p.limit) }
            }
            print(String(format: "  ascent upper stage: hottest %@ %.0f K / limit %.0f K · failures %d", hot.name, hot.t, hot.lim,
                         f.failures.filter { $0.segment == "upper" }.count))
        }
        // keep flying until the booster and the fairing halves are down
        let tStop = f.time
        while f.time < tStop + 900 {
            let down = [f.bodyB].compactMap { $0 } + f.bodyF
            if !down.isEmpty && down.allSatisfy({ $0.landed && ($0.resting || $0.wetFraction > 0) }) && f.time - tStop > 5 { break }
            f.step()
            track()
        }
        if f.sep != nil {
            print(String(format: "  booster: max q %.1f kPa, max %.1f g after staging · down at T+%@", bMaxQ / 1000, bMaxG, bSplash.map { String(format: "%.1f", $0) } ?? "—"))
        }
        entryReport(f)
    }
}

// MARK: - reference checks (entry heating + water)

var failCount = 0
func check(_ ok: Bool, _ label: String, _ detail: String) {
    if !ok { failCount += 1 }
    print("  [\(ok ? "PASS" : "FAIL")] \(label): \(detail)")
}

/// A one-segment spec with its own hull (checks only).
func spec(_ name: String, mass: Double, com: DVec3, length: Double, radius: Double, hull: [HullSection]) -> StackAssembly.SegmentSpec {
    let ii = DVec3(mass * (radius * radius / 4 + length * length / 12), mass * radius * radius / 2, mass * (radius * radius / 4 + length * length / 12))
    var s = StackAssembly.SegmentSpec(name: name, assembly: VehicleAssembly(name: name, hull: HullProfile(points: [SIMD2(0, radius), SIMD2(length, radius)])),
                                      mass: mass, com: com, inertia: ii, length: length)
    s.radius = radius
    s.hull = hull
    return s
}

/// Place a body (Earth-fixed): over the Earth-fixed centred direction `dir` (pad frame axes) at `alt` m above the sphere,
/// moving at `vLocal` (pad-frame axes, m/s relative to the ground), oriented body → pad frame by `q`.
func place(_ f: FlightSim, _ b: FlightBody, dir: DVec3, alt: Double, vLocal: DVec3, q: simd_quatd) {
    let t = f.time
    let n = simd_normalize(dir)
    b.updateMass()
    b.orientation = simd_quatd(angle: OrbitFrames.earthRate * t, axis: DVec3(0, 0, 1)) * OrbitFrames.qPad0 * q
    let target = FlightGround.eciPoint(n * (OrbitFrames.earthRadius + alt), time: t)
    b.position = target - simd_act(b.orientation, b.com)
    b.velocity = simd_cross(FlightGround.earthW, b.comWorld) + FlightGround.eciVector(vLocal, time: t)
    b.omega = simd_act(b.orientation.inverse, FlightGround.earthW)
    b.altitude = simd_length(b.comWorld) - OrbitFrames.earthRadius
}

/// FlightSim whose payload spec is `pay` (aero: drag-only body of that radius), with `bodies` replaced by one body.
func soloSim(payload pay: StackAssembly.SegmentSpec? = nil) -> FlightSim {
    var d = FlightDesign.tsr()
    if let p = pay { d.payload = p }
    let f = FlightSim(design: d)
    f.fairing = "separated"
    f.bodies = []
    return f
}

/// Ballistic capsule entry. Returns (peak conv W/m², peak rad W/m², ablated kg, heat shield ablator left m, failed, peak g).
struct EntryResult { var conv = 0.0, rad = 0.0, ablated = 0.0, left = 0.0, failed = false, peakG = 0.0, rhoAtPeak = 0.0, vAtPeak = 0.0 }
func capsuleHull(ablator: Double) -> [HullSection] {
    // Apollo-class: Ø3.9 m, heat-shield nose radius 4.69 m (1.2 D), 0.3 m shield + conical backshell to Ø1.4 m.
    let shield = HullSection(name: "capsule.heatShield", kind: .shield, y0: 0, y1: 0.3, r0: 1.95, r1: 1.95, material: .ablator,
                             arealMass: ablator * 270 + 10, ablator: ablator, noseBottom: 4.69, sealed: 1)
    let back = HullSection(name: "capsule.backshell", kind: .body, y0: 0.3, y1: 3.4, r0: 1.95, r1: 0.7, material: .ablator,
                           arealMass: 0.015 * 270 + 8, ablator: 0.015, noseTop: 0.7, sealed: 1)
    return [shield, back]
}
func capsuleEntry(v0: Double, gammaDeg: Double, mass: Double = 5_500, ablator: Double = 0.045) -> EntryResult {
    let cs = spec("payload", mass: mass, com: DVec3(0, 1.0, 0), length: 3.4, radius: 1.95, hull: capsuleHull(ablator: ablator))
    let f = soloSim(payload: cs)
    let b = FlightBody(name: "payload", segments: [FlightSegment(cs, offset: .zero, fresh: false)])
    f.bodies = [b]
    let g = gammaDeg * Double.pi / 180
    let vl = DVec3(v0 * cos(g), v0 * sin(g), 0)                  // east, down (γ < 0)
    place(f, b, dir: DVec3(0, 1, 0), alt: 120_000, vLocal: vl, q: quatFromTo(DVec3(0, 1, 0), -simd_normalize(vl)))
    var r = EntryResult()
    let env = f.segmentEnv(b.segments[0])
    while f.time < 2_000 {
        f.step()
        let sk = env.skins[0]
        let rho = b.ambient.density, v = simd_length(b.vRelBody)
        let conv = HeatingModel.convective(rho: rho, v: v, rn: 4.69)
        if conv > r.conv { r.conv = conv; r.rhoAtPeak = rho; r.vAtPeak = v }
        r.rad = max(r.rad, HeatingModel.radiative(rho: rho, v: v, rn: 4.69))
        r.peakG = max(r.peakG, simd_length(b.nonGravAccelBody) / 9.80665)
        r.left = sk.ablator
        if v < 300 || b.altitude < 3_000 { break }
    }
    r.ablated = env.ablated
    r.failed = env.skins.contains { $0.failed } || env.destroyed
    return r
}

func runChecks() {
    print("== checks (entry heating + water)")
    // 1. Sutton–Graves peak vs Allen–Eggers (ballistic, straight-line, exponential atmosphere H = 7.2 km)
    do {
        let v0 = 7_500.0, gam = -30.0, m = 5_500.0
        let r = capsuleEntry(v0: v0, gammaDeg: gam, mass: m)
        let beta: Double = m / (1.0 * Double.pi * 1.95 * 1.95)          // drag-only payload aero: cd 1.0, A = π r²
        let H = 7_200.0
        let rhoStar: Double = beta * sin(-gam * Double.pi / 180) / (3 * H)
        let vE: Double = v0                                              // speed at 120 km ≈ entry speed
        let qAE: Double = HeatingModel.suttonGravesK * (rhoStar / 4.69).squareRoot() * vE * vE * vE * exp(-0.5)
        let ratio = r.conv / qAE
        check(abs(ratio - 1) < 0.2, "capsule 7.5 km/s γ −30° peak stagnation flux vs Allen–Eggers",
              String(format: "sim %.2f MW/m² at ρ %.2e, v %.0f · analytic %.2f MW/m² (ρ* %.2e, v* %.0f) · ratio %.2f",
                     r.conv / 1e6, r.rhoAtPeak, r.vAtPeak, qAE / 1e6, rhoStar, vE * exp(-1.0 / 6), ratio))
    }
    // 2. Apollo-class lunar return, ballistic: published order (Apollo 4 ~4–5 MW/m² peak, radiative a large share)
    do {
        let r = capsuleEntry(v0: 11_000, gammaDeg: -6.5)
        check(r.conv > 1.5e6 && r.conv < 6e6 && r.rad > 5e5 && r.rad < 5e6 && !r.failed && r.ablated > 0,
              "Apollo-class 11 km/s γ −6.5° ballistic (published order: Apollo 4 ~4–5 MW/m² total; conv 1.5–6, rad 0.5–5 MW/m²; shield survives, ablates)",
              String(format: "conv %.2f MW/m² · rad %.2f MW/m² · ablated %.1f kg · shield left %.1f of 45 mm · %.1f g · %@",
                     r.conv / 1e6, r.rad / 1e6, r.ablated, r.left * 1000, r.peakG, r.failed ? "FAILED" : "intact"))
    }
    // 3. LEO capsule return (Soyuz / Dragon class): ~0.5–1.5 MW/m²
    do {
        let r = capsuleEntry(v0: 7_600, gammaDeg: -1.6, mass: 3_000)
        check(r.conv > 3e5 && r.conv < 1.6e6 && r.rad == 0 && !r.failed, "LEO capsule 7.6 km/s γ −1.6° (published order 0.3–1.6 MW/m², no radiative)",
              String(format: "conv %.2f MW/m² · ablated %.1f kg · %.1f g", r.conv / 1e6, r.ablated, r.peakG))
    }
    // 4. Capsule with no heat shield to speak of (2 mm) on the lunar return: burns through
    do {
        let r = capsuleEntry(v0: 11_000, gammaDeg: -6.5, ablator: 0.002)
        check(r.failed, "thin-shield capsule (2 mm) lunar return burns through", r.failed ? "shield failed" : "survived (wrong)")
    }
    // 5. Bare stainless upper stage, (a) steep entry 7.6 km/s γ −20°: engines burn off, the stage breaks up (a steep
    //    entry is short: heat load ∝ 1/√sin γ, so the heat-sink steel mostly survives as wreckage);
    //    (b) uncontrolled return from orbit (γ −2°, tumbling): breaks up high and burns up. (c) the spent booster likewise.
    func stageEntry(_ which: String, v0: Double, gammaDeg: Double, tumble: Bool) -> (FlightSim, SegmentEnv) {
        let f = soloSim()
        let sp = which == "booster" ? f.boosterSpec : f.upperSpec
        let b = FlightBody(name: which, segments: [FlightSegment(sp, offset: .zero, fresh: false)])
        f.bodies = [b]
        let g = gammaDeg * Double.pi / 180
        let vl = DVec3(v0 * cos(g), v0 * sin(g), 0)
        place(f, b, dir: DVec3(0, 1, 0), alt: 120_000, vLocal: vl, q: quatFromTo(DVec3(0, 1, 0), -simd_normalize(vl)))
        if tumble { b.omega += DVec3(0.25, 0, 0.1) }                  // a dead stage tumbles
        repeat { f.step() } while f.time < 1_500 && !b.landed && simd_length(b.vRelBody) > 150
        return (f, f.segmentEnv(b.segments[0]))
    }
    func firstFailure(_ f: FlightSim) -> String {
        f.failures.first.map { "\($0.section) \($0.cause.label) at t+\(String(format: "%.0f", $0.time)) s" } ?? "none"
    }
    do {
        let (f, env) = stageEntry("upper", v0: 7_600, gammaDeg: -20, tumble: false)
        check(env.destroyed, "steep entry (7.6 km/s, γ −20°): bare upper stage breaks up",
              "first failure: \(firstFailure(f)) · \(String(format: "%.0f%%", 100 * env.massLoss / env.dryMass)) of the dry mass lost")
    }
    do {
        let (f, env) = stageEntry("upper", v0: 7_300, gammaDeg: -2, tumble: true)
        check(env.destroyed && env.burnedUp, "uncontrolled return from orbit (γ −2°, tumbling): bare upper stage breaks up and burns up",
              "first failure: \(firstFailure(f)) · \(String(format: "%.1f of %.1f t (%.0f%%)", env.massLoss / 1000, env.dryMass / 1000, 100 * env.massLoss / env.dryMass)) burnt")
    }
    do {
        let (f, env) = stageEntry("booster", v0: 7_300, gammaDeg: -2, tumble: true)
        check(env.destroyed && env.burnedUp, "uncontrolled return from orbit (γ −2°, tumbling): spent booster breaks up and burns up",
              "first failure: \(firstFailure(f)) · \(String(format: "%.1f of %.1f t (%.0f%%)", env.massLoss / 1000, env.dryMass / 1000, 100 * env.massLoss / env.dryMass)) burnt")
    }
    // 6. Buoyant sealed tank floats upright at the right draft (Gulf, 30 km east of the pad, live swell)
    do {
        let m = 200_000.0, r = 2.9, L = 20.0
        let tank = HullSection(name: "tank.barrel", kind: .tank, y0: 0, y1: L, r0: r, r1: r, material: .stainless, arealMass: 31.6, sealed: 1)
        let ts = spec("booster", mass: m, com: DVec3(0, 2.0, 0), length: L, radius: r, hull: [tank])
        let f = soloSim()
        let b = FlightBody(name: "booster", segments: [FlightSegment(ts, offset: .zero, fresh: false)])
        f.bodies = [b]
        let dir = DVec3(30_000, OrbitFrames.earthRadius, 0)
        let n = simd_normalize(dir)
        place(f, b, dir: dir, alt: 0.5, vLocal: .zero, q: quatFromTo(DVec3(0, 1, 0), n))
        var sum = 0.0, cnt = 0.0, minUp = 1.0
        while f.time < 160 {
            f.step()
            if f.time > 60 {
                let bottom = FlightGround.earthFixed(b.toWorld(.zero), time: f.time)
                if let rs = FlightWater.surfaceRadius(bottom, padOrigin: f.waveOrigin, time: f.waveClock) {
                    sum += rs - simd_length(bottom); cnt += 1
                }
                let up = simd_dot(simd_act(b.orientation, DVec3(0, 1, 0)), simd_normalize(b.comWorld))
                minUp = min(minUp, up)
            }
        }
        let draft = sum / max(cnt, 1)
        let expect = m / (FlightWater.rho * Double.pi * r * r)
        check(abs(draft - expect) / expect < 0.04 && minUp > 0.95, "sealed tank (200 t, Ø5.8 m) floats upright at its draft",
              String(format: "mean draft %.2f m vs ρ-displacement %.2f m (%+.1f%%) · axis tilt ≤ %.1f°", draft, expect, 100 * (draft - expect) / expect,
                     acos(min(minUp, 1)) * 180 / Double.pi))
    }
    // 7. Hard splash (TSR booster, engines first at 100 m/s) breaks; soft capsule splash (8 m/s, 20° tilt) holds and floats
    do {
        let f = soloSim()
        let bs = f.boosterSpec
        let seg = FlightSegment(bs, offset: .zero, fresh: false)
        seg.lox = 3_000; seg.ch4 = 1_000
        let b = FlightBody(name: "booster", segments: [seg])
        f.bodies = [b]
        let dir = DVec3(30_000, OrbitFrames.earthRadius, 0)
        let n = simd_normalize(dir)
        place(f, b, dir: dir, alt: 30, vLocal: n * -100, q: quatFromTo(DVec3(0, 1, 0), n))
        while f.time < 20 { f.step() }
        let env = f.segmentEnv(seg)
        let slam = env.water.map { $0.peakSlam }.max() ?? 0
        check(env.destroyed, "hard splash: TSR booster engines-first at 100 m/s breaks up",
              String(format: "peak slam %.1f MPa · %d/%d sections broken", slam / 1e6, env.water.filter { $0.broken }.count, env.sections.count))
    }
    do {
        let cs = spec("payload", mass: 5_500, com: DVec3(0, 1.0, 0), length: 3.4, radius: 1.95, hull: capsuleHull(ablator: 0.03))
        let f = soloSim(payload: cs)
        let b = FlightBody(name: "payload", segments: [FlightSegment(cs, offset: .zero, fresh: false)])
        f.bodies = [b]
        let dir = DVec3(30_000, OrbitFrames.earthRadius, 0)
        let n = simd_normalize(dir)
        let tilt = simd_quatd(angle: 20 * Double.pi / 180, axis: DVec3(0, 0, 1))
        place(f, b, dir: dir, alt: 1.5, vLocal: n * -8, q: tilt * quatFromTo(DVec3(0, 1, 0), n))
        while f.time < 60 { f.step() }
        let env = f.segmentEnv(b.segments[0])
        let slam = env.water.map { $0.peakSlam }.max() ?? 0
        check(!env.destroyed && !env.water.contains { $0.breached } && b.wetFraction < 0.9, "soft splash: capsule at 8 m/s, 20° heel holds and floats",
              String(format: "peak slam %.2f MPa (limit %.1f) · wet %.2f", slam / 1e6, HullMaterial.ablator.slamPa / 1e6, b.wetFraction))
    }
    print(failCount == 0 ? "  ALL CHECKS PASS" : "  \(failCount) CHECK(S) FAILED")
}

let arg = CommandLine.arguments.dropFirst().first
if arg == "checks" {
    runChecks()
    rigidChecks()
} else if arg == "warp" {
    runWarpRepro()
} else if arg == "turn" {
    runTurnRepro()
} else if arg == "trace" {
    let a = CommandLine.arguments
    turnTrace(Double(a.count > 2 ? a[2] : "20") ?? 20, steps: Int(a.count > 3 ? a[3] : "12") ?? 12, stick: DVec3(a.count > 4 ? Double(a[4]) ?? 0 : 0, 0, 0), rcs: a.count > 5 ? a[5] == "1" : true)
} else if arg == "crash" {
    runCrashTests()
} else if arg == "interior" {
    runInteriorChecks()
} else if arg != "orbit" && arg != "missions" && arg != "turn" && arg != "trace" && arg != "crash" && arg != "interior" {
    runCases(arg)
    if arg == nil { runChecks(); rigidChecks() }
}

// orbital mechanics (tools/tsr_harness/orbit_tests.swift): analytic element checks, planner, Moon SOI crossing, and
// full-sim missions (insertion target, Hohmann, plane change, TSR to lunar orbit)
if arg == nil || arg == "orbit" { runOrbitTests() }
if arg == nil || arg == "missions" { runOrbitMissions() }
