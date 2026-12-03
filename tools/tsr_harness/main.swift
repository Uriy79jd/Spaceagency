// TSR launch-to-orbit harness: flies the full autopilot profile headless and prints the key numbers per case.
// Build (macOS / Linux with a Swift toolchain), from the repo root:
//   tools/tsr_harness/build.sh && /tmp/tsr_harness/tsr
// The Python mirror (tools/tsr_harness/tsr_model.py) prints the same report for the flight cases; the rigid-body /
// aero / structure checks at the end (rigid_checks.swift) have a Python counterpart in tsr_rigid.py.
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

let only = CommandLine.arguments.dropFirst().first
for c in cases where only == nil || only == c.name {
    let f = FlightSim()
    f.scheduled = c.actions
    f.launch()
    var paySep: Double? = nil
    var bMaxQ = 0.0, bMaxG = 0.0
    var bSplash: Double? = nil
    while f.time < 4000 {
        f.step()
        if let b = f.bodyB, !b.landed, f.sep != nil {
            bMaxQ = max(bMaxQ, b.dynamicPressure)
            bMaxG = max(bMaxG, simd_length(b.nonGravAccelBody) / Atmosphere.g0)
        }
        if bSplash == nil, let e = f.events.last(where: { ($0.kind == "splashdown" || $0.kind == "impact") && $0.text.hasPrefix("booster") }) {
            bSplash = e.tPlus
        }
        if f.phase == "done" && paySep == nil { paySep = f.time }
        let boosterDown: Bool = f.bodyB.map { $0.landed } ?? true
        if let p = paySep, f.time - p > 20, boosterDown || f.time - p > 400 { break }
        if let u = f.body(of: f.segU), u.landed { break }
        if f.phase == "breakup", let b = f.bodies.first, b.landed, f.bodies.allSatisfy({ $0.landed }) { break }
    }
    print("== \(c.name)")
    for e in f.events where ["MECO", "stageSep", "SES", "SECO", "fairingSep", "payloadSep", "replan", "engineOut", "maxQ", "impact", "payloadHeat", "circBurn",
                             "boosterFlip", "boosterEntryAttitude", "gridFins", "splashdown", "structFlex", "structFail", "breakup"].contains(e.kind) {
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
    if f.sep != nil {
        print(String(format: "  booster: max q %.1f kPa, max %.1f g after staging · down at T+%@", bMaxQ / 1000, bMaxG, bSplash.map { String(format: "%.1f", $0) } ?? "—"))
    }
}

if only == nil || only == "checks" { rigidChecks() }
