// Rigid-body / aero / structure checks for the TSR harness (phys-rigid-aero). Run with the flight cases (main.swift
// calls rigidChecks()) or alone: `th checks`. Python counterpart: tools/tsr_harness/tsr_rigid.py.
//  1. mass properties: TSR stack mass / CoM / inertia tensor on the pad, then with the booster tanks drained (CoM
//     shift), and the stages apart.
//  2. torque-free rotation: an asymmetric body with a non-diagonal tensor conserves world angular momentum and energy;
//     a symmetric slender body precesses at the analytic rate (I_a − I_t)/I_t · ω_a.
//  3. static stability in a crosswind: a 20 m rocket released at 6° angle of attack in 250 m/s sea-level air (pinned
//     at its CoM, wind-tunnel style): fins aft → oscillates and damps out; no fins → diverges; tail-heavy → diverges;
//     nose-heavy → stable, stiffer.
//  (4. overstress breakup: the hard_pitch_maxQ flight case in main.swift.)
import Foundation
import simd

func rigidChecks() {
    print("== checks")
    massPropertiesCheck()
    precessionChecks()
    stabilityChecks()
    builderCraftCheck()
}

/// The builder's TSR preset (Craft.tsr → CraftFlightPlan): mass properties and aero / structure from the craft parts
/// (MassShapes, profile envelope, joints at the part bases, grid fins on the interstage), flown by the autopilot.
private func builderCraftCheck() {
    guard let plan = CraftFlightPlan.make(Craft.tsr()) else { print("  builder TSR preset: no flight plan"); return }
    let f = FlightSim(design: plan.design)
    f.launch()
    while f.time < 1200 {
        f.step()
        if f.phase == "done" || f.phase == "breakup" { break }
        if let u = f.body(of: f.segU), u.landed { break }
    }
    let u = f.snapshot(f.bodyU ?? f.stack)
    let nSurf: Int = plan.design.booster.aeroSurfaces.count
    print(String(format: "  builder TSR preset: %d booster joints, %d upper joints, %d grid fins · apo %@ / peri %@ km · peak load %.0f%% at %@ · %@",
                 plan.design.booster.joints.count, plan.design.upper.joints.count, nSurf,
                 u.apoapsis.map { String(format: "%.1f", $0 / 1000) } ?? "—", u.periapsis.map { String(format: "%.1f", $0 / 1000) } ?? "—",
                 f.peakLoad * 100, f.peakLoadJoint, f.events.contains { $0.kind == "structFail" } ? "BROKE APART" : "intact"))
}

private func fmtV(_ v: DVec3, _ f: String = "%.1f") -> String {
    "(" + String(format: f, v.x) + ", " + String(format: f, v.y) + ", " + String(format: f, v.z) + ")"
}

private func massPropertiesCheck() {
    let f = FlightSim()
    let b = f.stack
    b.updateMass()
    let I = b.inertiaTensor
    print(String(format: "  mass properties, pad: m %.1f t  CoM y %.2f m  Ixx %.3e Iyy %.3e Izz %.3e  |Ixy|+|Ixz|+|Iyz| %.1e kg·m²",
                 b.mass / 1000, b.com.y, I.xx, I.yy, I.zz, abs(I.xy) + abs(I.xz) + abs(I.yz)))
    let lox0 = f.segB.lox, ch40 = f.segB.ch4
    f.segB.lox = lox0 * 0.02
    f.segB.ch4 = ch40 * 0.02
    b.updateMass()
    print(String(format: "  booster tanks at 2 %%: m %.1f t  CoM y %.2f m (shift %+.2f m)  Ixx %.3e", b.mass / 1000, b.com.y,
                 b.com.y - 38.13, b.inertiaTensor.xx))
    f.segB.lox = lox0; f.segB.ch4 = ch40
    b.updateMass()
    let up = FlightBody(name: "u", segments: [FlightSegment(f.upperSpec, offset: .zero)])
    let bo = FlightBody(name: "b", segments: [FlightSegment(f.boosterSpec, offset: .zero)])
    print(String(format: "  stages apart: booster m %.1f t CoM y %.2f · upper m %.1f t CoM y %.2f (own frames)", bo.mass / 1000, bo.com.y,
                 up.mass / 1000, up.com.y))
}

private func precessionChecks() {
    // asymmetric, non-diagonal: principal (1200, 800, 300) turned 0.7 rad about (1, 2, 3)
    let qI = simd_quatd(angle: 0.7, axis: simd_normalize(DVec3(1, 2, 3)))
    let I = InertiaTensor.diagonal(DVec3(1200, 800, 300)).rotated(qI)
    let Iinv = I.inverse
    var w = DVec3(0.4, 0.1, 1.5)
    var q = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
    let L0 = RigidBody.angularMomentumWorld(q, omega: w, inertia: I)
    let E0 = RigidBody.rotationalEnergy(omega: w, inertia: I)
    var dLmax = 0.0, dEmax = 0.0
    let dt = FlightSim.dt
    for _ in 0..<6000 {                                       // 120 s
        (q, w) = RigidBody.step(q, w, torque: .zero, inertia: I, inverse: Iinv, dt: dt)
        let L = RigidBody.angularMomentumWorld(q, omega: w, inertia: I)
        dLmax = max(dLmax, simd_length(L - L0) / simd_length(L0))
        dEmax = max(dEmax, abs(RigidBody.rotationalEnergy(omega: w, inertia: I) - E0) / E0)
    }
    let okL = dLmax < 1e-6 && dEmax < 1e-6
    print(String(format: "  torque-free asymmetric body (non-diagonal I), 120 s @ 50 Hz: max |ΔL|/|L| %.2e, max |ΔE|/E %.2e · %@",
                 dLmax, dEmax, okL ? "PASS" : "FAIL"))
    // symmetric slender body: body-frame precession of ω about the axis at Ω = (Ia − It)/It · ωa (ω̇x = Ω ωz, ω̇z = −Ω ωx)
    let It = 1.0e6, Ia = 2.0e4
    let Is = InertiaTensor.diagonal(DVec3(It, Ia, It))
    var ws = DVec3(0.05, 2.0, 0)
    var phase = 0.0
    var last = atan2(ws.z, ws.x)
    let n = 3000
    for _ in 0..<n {
        ws = RigidBody.stepOmega(ws, torque: .zero, inertia: Is, inverse: Is.inverse, dt: dt)
        let a = atan2(ws.z, ws.x)
        var d = a - last
        while d > Double.pi { d -= 2 * Double.pi }
        while d < -Double.pi { d += 2 * Double.pi }
        phase += d
        last = a
    }
    let rate = phase / (Double(n) * dt)
    let analytic = -(Ia - It) / It * 2.0                      // angle of (ωx, ωz) turns at −Ω, Ω = (Ia − It)/It · ωa
    let okP = abs(rate - analytic) < 1e-6 * abs(analytic) + 1e-9
    print(String(format: "  symmetric slender body (It %.0e, Ia %.0e, ωa 2 rad/s): body precession %.6f rad/s vs analytic %.6f · %@",
                 It, Ia, rate, analytic, okP ? "PASS" : "FAIL"))
    // the old integrator for comparison (semi-implicit Euler with the explicit gyro term, diagonal I)
    var wo = DVec3(0.4, 0.1, 1.5)
    let Id = DVec3(1200, 800, 300)
    let E0d = 0.5 * simd_dot(wo, Id * wo)
    for _ in 0..<6000 { wo += (DVec3.zero - simd_cross(wo, Id * wo)) / Id * dt }
    let dEold = abs(0.5 * simd_dot(wo, Id * wo) - E0d) / E0d
    print(String(format: "  (old explicit-gyro Euler, same 120 s on the principal tensor: |ΔE|/E %.2e)", dEold))
}

/// 20 m × Ø1 m rocket with a 2 m cone nose; optional four aft fins (0.6 m² each, root at the base).
private func testRocket(fins: Bool) -> AeroShape {
    let prof: [SIMD2<Double>] = [SIMD2(0, 0.5), SIMD2(18, 0.5), SIMD2(20, 0.02)]
    var surf: [AeroSurface] = []
    if fins {
        for k in 0..<4 {
            let a: Double = Double(k) * Double.pi / 2
            let radial = DVec3(cos(a), 0, sin(a))
            let tangent = DVec3(-sin(a), 0, cos(a))
            surf.append(AeroSurface(id: "fin\(k)", kind: .fin, position: radial * 0.9 + DVec3(0, 0.8, 0), normal: tangent, hinge: radial,
                                    area: 0.6, aspect: 1.2))
        }
    }
    return AeroShape.axisymmetric(profiles: [prof], surfaces: surf)
}

private func stabilityChecks() {
    let atm = Atmosphere.sample(altitude: 0)
    let V = 250.0
    struct Variant { let name: String; let fins: Bool; let comY: Double; let expectStable: Bool }
    let variants = [Variant(name: "fins aft, CoM 9 m (45 %)", fins: true, comY: 9, expectStable: true),
                    Variant(name: "no fins, CoM 9 m", fins: false, comY: 9, expectStable: false),
                    Variant(name: "fins aft, tail-heavy CoM 4 m", fins: true, comY: 4, expectStable: false),
                    Variant(name: "fins aft, nose-heavy CoM 12 m", fins: true, comY: 12, expectStable: true)]
    var allOK = true
    for v in variants {
        let shape = testRocket(fins: v.fins)
        let m = 2000.0
        let L = 20.0
        let dy: Double = v.comY - 10
        let It: Double = m * L * L / 12 + m * dy * dy
        let I = InertiaTensor.diagonal(DVec3(It, m * 0.25 / 2, It))
        let Iinv = I.inverse
        let com = DVec3(0, v.comY, 0)
        var q = simd_quatd(angle: 6 * Double.pi / 180, axis: DVec3(0, 0, 1))   // nose tilted 6° off the flow
        var w = DVec3.zero
        let vWorld = DVec3(0, V, 0)                                            // body moves +Y through still air
        var loads: [AeroPointLoad] = []
        let surf = AeroSurfaceState()
        var maxLate = 0.0, maxAll = 0.0
        var sm = 0.0
        let dt = FlightSim.dt
        for i in 0..<400 {                                                     // 8 s
            let vb: DVec3 = simd_act(q.inverse, vWorld)
            let r = Aero.evaluate(shape, vAir: vb, omega: w, com: com, atm: atm, plume: false, surf: surf, loads: &loads)
            if i == 0 { sm = r.staticMargin }
            (q, w) = RigidBody.step(q, w, torque: r.torque, inertia: I, inverse: Iinv, dt: dt)
            let aoa: Double = r.alpha * 180 / Double.pi
            maxAll = max(maxAll, aoa)
            if i >= 300 { maxLate = max(maxLate, aoa) }
        }
        let stable: Bool = maxLate < 6 && maxAll < 12
        let ok = stable == v.expectStable
        allOK = allOK && ok
        print(String(format: "  crosswind 6° @ 250 m/s, %@: static margin %+.2f cal · max AoA %.1f° (last 2 s %.1f°) → %@ · %@",
                     v.name, sm, maxAll, maxLate, stable ? "stable" : "UNSTABLE", ok ? "PASS" : "FAIL"))
    }
    print("  stability checks: " + (allOK ? "PASS" : "FAIL"))
}
