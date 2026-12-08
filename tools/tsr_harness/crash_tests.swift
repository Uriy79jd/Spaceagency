// crash_tests.swift — crash / explosion checks for the TSR harness (`th crash`): the spent booster (10 t of methalox
// left) dropped upright onto land at 50 m/s, onto the sea at 50 m/s, set down at 2 m/s (soft landing, must survive)
// and at 10 m/s (engines crushed, stage intact). Checks destruction through partFailed, the fireball, debris count,
// debris settling (asleep / afloat / sunk before the forced-sleep time) and that nothing goes NaN.
// Model: SpaceGame/Physics/CrashModel.swift + FlightSim+Crash.swift.
import Foundation
import simd

private var crashFails = 0
private func ccheck(_ ok: Bool, _ name: String, _ detail: String) {
    if !ok { crashFails += 1 }
    print("  [\(ok ? "PASS" : "FAIL")] \(name): \(detail)")
}

/// Pad-frame point on the ground (or sea floor) below pad-frame (x, z).
private func groundPoint(_ x: Double, _ z: Double) -> DVec3 {
    let q = DVec3(x, 0, z) + DVec3(0, OrbitFrames.earthRadius, 0)
    let n = simd_normalize(q)
    return n * PlanetSurface.surfaceRadius(n) - DVec3(0, OrbitFrames.earthRadius, 0)
}

/// Find a flat dry-land and an open-water spot (pad frame) away from the pad.
private func findSpots() -> (land: DVec3, sea: DVec3) {
    var land: DVec3? = nil, sea: DVec3? = nil
    for i in 1...400 {
        let d = Double(i) * 250
        for (dx, dz) in [(1.0, 0.0), (-1.0, 0.0), (0.0, 1.0), (0.0, -1.0), (0.7, 0.7), (-0.7, -0.7), (0.7, -0.7), (-0.7, 0.7)] {
            let x = dx * d, z = dz * d
            let q = DVec3(x, 0, z) + DVec3(0, OrbitFrames.earthRadius, 0)
            let n = simd_normalize(q)
            let h = PlanetSurface.height(n)
            if sea == nil && h < -40 { sea = DVec3(x, 0, z) }
            if land == nil && h > 2 && d > 1500 {
                // flat: normal within 2° of the vertical
                let gn = PlanetSurface.groundNormal(n)
                if simd_dot(gn, n) > cos(2 * Double.pi / 180) { land = DVec3(x, 0, z) }
            }
        }
        if land != nil && sea != nil { break }
    }
    return (land ?? DVec3(-3000, 0, 0), sea ?? DVec3(8000, 0, 0))
}

/// Booster alone (upper stack removed), `prop` kg left, upright over pad-frame (x, z), its base ring `h` m above
/// the surface (ground or sea level), falling at `v` m/s.
private func dropBooster(at spot: DVec3, height h: Double, speed v: Double, prop: Double, sea: Bool) -> FlightSim {
    let f = FlightSim()
    let stack = f.bodies[0]
    stack.held = false
    let nb = f.splitBody(stack, moving: [f.segU, f.segFp, f.segFm, f.segP])
    f.bodies.removeAll { $0 === nb }
    let b = f.bodies[0]
    let ox: Double = prop * 0.78
    f.segB.lox = ox
    f.segB.ch4 = prop - ox
    var base: DVec3 = groundPoint(spot.x, spot.z)
    let up: DVec3 = simd_normalize(base + DVec3(0, OrbitFrames.earthRadius, 0))
    if sea { base = up * OrbitFrames.earthRadius - DVec3(0, OrbitFrames.earthRadius, 0) }
    // FlightGround holds a body on its hull cylinder's end rings (segment y = 0 … L); the engine bells below the
    // aft skirt are not contact points, so "height above the ground" is that of the base ring
    let lowest: Double = 0
    let originPad: DVec3 = base + up * (h - lowest)
    let t = f.time
    let ax = simd_cross(DVec3(0, 1, 0), up)
    let sn = simd_length(ax)
    let qUp = sn > 1e-12 ? simd_quatd(angle: atan2(sn, up.y), axis: ax / sn) : simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
    b.orientation = simd_quatd(angle: OrbitFrames.earthRate * t, axis: DVec3(0, 0, 1)) * OrbitFrames.qPad0 * qUp
    b.position = FlightGround.eciPoint(originPad + DVec3(0, OrbitFrames.earthRadius, 0), time: t)
    b.updateMass()
    b.velocity = simd_cross(FlightGround.earthW, b.comWorld) + FlightGround.eciVector(-up * v, time: t)
    b.omega = simd_act(b.orientation.inverse, FlightGround.earthW)
    b.altitude = simd_length(b.comWorld) - OrbitFrames.earthRadius
    return f
}

private func finite(_ v: DVec3) -> Bool { v.x.isFinite && v.y.isFinite && v.z.isFinite }

private func debrisSummary(_ f: FlightSim) -> (n: Int, asleep: Int, afloat: Int, sunk: Int, far: Double, ok: Bool) {
    let c0: DVec3 = f.crash.log.first?.position ?? .zero
    var far = 0.0
    var ok = true
    for d in f.crash.debris {
        if !finite(d.position) || !finite(d.velocity) { ok = false }
        let up = CrashDebrisSim.up(c0)
        let off = d.position - c0
        far = max(far, simd_length(off - up * simd_dot(off, up)))
    }
    return (f.crash.debris.count, f.crash.debris.filter { $0.sleeping }.count, f.crash.debris.filter { $0.floating }.count,
            f.crash.debris.filter { $0.sunk }.count, far, ok)
}

/// Run until every debris piece settled (or tMax); returns the time they all settled (nil = not settled).
private func runUntilSettled(_ f: FlightSim, tMax: Double) -> Double? {
    var settledAt: Double? = nil
    while f.time < tMax {
        f.step()
        if !f.crash.debris.isEmpty && f.crash.debris.allSatisfy({ $0.settled }) {
            if settledAt == nil { settledAt = f.time }
            if f.time > settledAt! + 2 { break }
        } else {
            settledAt = nil
        }
    }
    return settledAt
}

func runCrashTests() {
    print("== crash / explosion checks ==")
    let spots = findSpots()
    print(String(format: "  spots: land (%.0f, %.0f) h %.1f m · sea (%.0f, %.0f) depth %.0f m", spots.land.x, spots.land.z,
                 groundPoint(spots.land.x, spots.land.z).y, spots.sea.x, spots.sea.z, -groundPoint(spots.sea.x, spots.sea.z).y))
    // model checks
    let fm = CrashFireball.of(propellantKg: 10_000, propellant: .methalox, water: false)
    let fk = CrashFireball.of(propellantKg: 10_000, propellant: .kerolox, water: false)
    let fw = CrashFireball.of(propellantKg: 10_000, propellant: .methalox, water: true)
    ccheck(fk.soot > 0.6 && fm.soot < 0.3 && fw.diameter < fm.diameter && fm.diameter > 100 && fm.diameter < 150,
           "fireball model (10 t)", String(format: "methalox D %.0f m %.1f s soot %.2f · kerolox soot %.2f · water D %.0f m · ground fire %.0f s",
                                          fm.diameter, fm.duration, fm.soot, fk.soot, fw.diameter, fm.groundFire))

    // 1. ground at 50 m/s
    do {
        let t0 = Date()
        let f = dropBooster(at: spots.land, height: 3, speed: 50, prop: 10_000, sea: false)
        let settled = runUntilSettled(f, tMax: 140)
        let ex = f.crash.log.first { $0.kind == .explosion }
        let ds = debrisSummary(f)
        let viaPF = f.failures.contains { if case .impact = $0.cause { return true }; return false }
        print(String(format: "  ground 50 m/s: %@ · fireball %.0f m / %.1f s · debris %d (asleep %d) · spread %.0f m · settled at %@ · %.2f s CPU",
                     ex.map { String(format: "exploded at %.1f m/s, %.1f t", $0.impactSpeed, $0.propellantKg / 1000) } ?? "NO EXPLOSION",
                     ex?.fireball.diameter ?? 0, ex?.fireball.duration ?? 0, ds.n, ds.asleep, ds.far,
                     settled.map { String(format: "%.1f s", $0) } ?? "never", Date().timeIntervalSince(t0)))
        ccheck(ex != nil && viaPF && f.segmentShattered("booster") && !(ex?.water ?? true), "ground 50 m/s: booster destroyed via partFailed(.impact)",
               f.events.filter { $0.kind == "partFailed" || $0.kind == "crash" }.prefix(4).map { $0.text }.joined(separator: " | "))
        ccheck((ex?.fireball.diameter ?? 0) > 80, "ground 50 m/s: fireball from the 10 t left", String(format: "D %.0f m", ex?.fireball.diameter ?? 0))
        ccheck(ds.n >= CrashTuning.minPieces && ds.ok, "ground 50 m/s: debris spawned, finite", "\(ds.n) pieces")
        ccheck(settled != nil && settled! < CrashTuning.debrisMaxAwake && ds.asleep == ds.n, "ground 50 m/s: debris settles (asleep)",
               settled.map { String(format: "all asleep at T %.1f s, spread %.0f m", $0, ds.far) } ?? "not settled")
        let lost = f.events.filter { $0.kind == "impact" || $0.kind == "crash" }.count
        ccheck(lost >= 1, "ground 50 m/s: events", "\(lost) impact/crash events; first: \(f.events.first { $0.kind == "crash" }?.text ?? "-")")
    }

    // 2. water at 50 m/s
    do {
        let f = dropBooster(at: spots.sea, height: 3, speed: 50, prop: 10_000, sea: true)
        let settled = runUntilSettled(f, tMax: 160)
        let ex = f.crash.log.first { $0.kind == .explosion }
        let ds = debrisSummary(f)
        let slam = f.segEnv["booster"]?.water.map { $0.peakSlam }.max() ?? 0
        print(String(format: "  water 50 m/s: %@ · peak slam %.1f MPa · fireball %.0f m · debris %d (afloat %d, sunk %d, asleep %d) · settled at %@",
                     ex.map { String(format: "exploded (water %@), %.1f t", $0.water ? "yes" : "no", $0.propellantKg / 1000) } ?? "NO EXPLOSION",
                     slam / 1e6, ex?.fireball.diameter ?? 0, ds.n, ds.afloat, ds.sunk, ds.asleep, settled.map { String(format: "%.1f s", $0) } ?? "never"))
        let viaSlam = f.failures.contains { if case .slam = $0.cause { return true }; return false }
        ccheck(ex != nil && (ex?.water ?? false) && viaSlam && f.segmentShattered("booster"), "water 50 m/s: booster destroyed via partFailed(.slam)",
               f.events.filter { $0.kind == "partFailed" || $0.kind == "crash" }.prefix(4).map { $0.text }.joined(separator: " | "))
        ccheck((ex?.fireball.diameter ?? 0) > 0 && (ex?.fireball.diameter ?? 0) < fm.diameter, "water 50 m/s: smaller fireball", String(format: "D %.0f m vs ground %.0f m", ex?.fireball.diameter ?? 0, fm.diameter))
        ccheck(ds.n >= CrashTuning.minPieces && ds.ok && settled != nil && settled! < CrashTuning.debrisMaxAwake && ds.afloat + ds.sunk + ds.asleep == ds.n,
               "water 50 m/s: debris floats / sinks and settles", String(format: "%d afloat, %d sunk, %d on the floor", ds.afloat, ds.sunk, ds.asleep))
    }

    // 3. soft landing at 2 m/s (on the engine bells), 4. hard landing at 10 m/s (engines crushed, tanks hold)
    for (v, name) in [(2.0, "soft 2 m/s"), (10.0, "hard 10 m/s")] {
        let f = dropBooster(at: spots.land, height: 0.3, speed: v, prop: 10_000, sea: false)
        while f.time < 25 { f.step() }
        let b = f.bodies[0]
        let up = simd_normalize(b.comWorld)
        let ax = simd_act(b.orientation, DVec3(0, 1, 0))
        let upright = simd_dot(ax, up)
        let impactEv = f.events.first { $0.kind == "impact" }?.text ?? "-"
        if v < 3 {
            ccheck(f.crash.log.isEmpty && f.failures.isEmpty && f.crash.debris.isEmpty && !f.segmentShattered("booster") && upright > 0.99 && b.landed,
                   "\(name): no explosion, intact, standing", String(format: "%@ · upright %.4f · failures %d · resting %@", impactEv, upright, f.failures.count, b.resting ? "yes" : "no"))
        } else {
            let crushed = f.crash.log.contains { $0.kind == .crushed }
            let enginesOut = f.engines.filter { $0.segment === f.segB && $0.enabled }.isEmpty
            ccheck(crushed && enginesOut && !f.segmentShattered("booster") && f.crash.debris.isEmpty,
                   "\(name): engines crushed, stage intact (no fireball)",
                   String(format: "%@ · %d failures (%@) · upright %.3f", impactEv, f.failures.count, f.failures.first?.cause.label ?? "-", upright))
        }
    }
    print(crashFails == 0 ? "  ALL CRASH CHECKS PASS" : "  \(crashFails) CRASH CHECK(S) FAILED")
}
