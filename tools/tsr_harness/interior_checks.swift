// interior_checks.swift — parts mounted inside propellant tanks (build 194, Physics/CraftInterior.swift).
// The builder TSR preset carries its N₂ COPVs inside the LOX tanks; these checks compare it with the same craft
// without the booster COPV: dry mass + centre of mass move by exactly the COPV at its interior position, the LOX
// capacity drops by its displaced envelope, the aero profile / hull are untouched, the booster's RCS draws its gas in
// flight, saves round-trip (and older / invalid saves load), and a second COPV slides clear of the first.
// Usage: th interior
import Foundation
import simd

func runInteriorChecks() {
    print("interior mounting (COPVs inside tanks)")
    let withC = Craft.tsr()
    guard let copv = withC.parts.first(where: { $0.kind == .rcsTank && $0.parent == withC.root?.id }),
          let hostID = copv.parent, let hostB = withC.part(hostID) else {
        check(false, "preset", "no interior booster COPV in Craft.tsr()")
        return
    }
    check(copv.isInterior, "preset COPV attach", "\(copv.attach)")
    var without = withC
    without.remove(copv.id)
    guard let hostA = without.part(hostID),
          let pB = CraftFlightPlan.make(withC), let pA = CraftFlightPlan.make(without) else {
        check(false, "flight plans", "make failed")
        return
    }
    // propellant volume / capacity
    let vDisp: Double = CraftInterior.displacedVolume(copv)
    let dVol: Double = hostA.propellantVolume - hostB.propellantVolume
    check(abs(dVol - vDisp) < 1e-9, "host propellant volume", String(format: "−%.4f m³ (COPV envelope %.4f m³)", dVol, vDisp))
    let dOx: Double = hostA.oxCapacity - hostB.oxCapacity
    let wantOx: Double = vDisp * hostB.propellant.oxDensity
    let dFu: Double = hostA.fuelCapacity - hostB.fuelCapacity
    check(abs(dOx - wantOx) < 1e-6 && abs(dFu) < 1e-9, "LOX side only", String(format: "LOX −%.1f kg (want %.1f) · fuel −%.3f kg", dOx, wantOx, dFu))
    func oxTotal(_ s: StackAssembly.SegmentSpec) -> Double { s.tankLayout.filter { $0.role == .oxidizer }.reduce(0) { $0 + $1.capacity } }
    let dSeg: Double = oxTotal(pA.design.booster) - oxTotal(pB.design.booster)
    check(abs(dSeg - wantOx) < 1e-6, "booster LOX tanks in flight", String(format: "−%.1f kg", dSeg))
    // dry mass + centre of mass
    let a = pA.design.booster, b = pB.design.booster
    let md: Double = copv.dryMass
    guard let pl = pB.placements[copv.id] else { check(false, "COPV placement", "missing"); return }
    let pc: DVec3 = pl.pose.point(DVec3(0, copv.height / 2, 0))
    let comWant: DVec3 = (a.com * a.mass + pc * md) / (a.mass + md)
    let comErr: Double = simd_length(b.com - comWant)
    check(abs(b.mass - a.mass - md) < 1e-6 && comErr < 1e-6, "dry mass + CoM",
          String(format: "+%.1f kg at (%.2f, %.2f, %.2f) m · CoM shift %.4f m (err %.1e)", b.mass - a.mass, pc.x, pc.y, pc.z,
                 simd_length(b.com - a.com), comErr))
    let insideR: Bool = simd_length(SIMD2<Double>(pc.x, pc.z)) + copv.radius <= CraftInterior.innerRadius(hostB) + 1e-9
    check(insideR, "inside the inner radius", String(format: "axis %.3f m + r %.2f ≤ %.3f m", simd_length(SIMD2<Double>(pc.x, pc.z)), copv.radius,
                                                      CraftInterior.innerRadius(hostB)))
    // gas: the booster's RCS supply sits at the COPV
    check(abs(b.n2Capacity - copv.gasCapacity) < 1e-9 && abs(b.n2Y - pc.y) < 1e-9 && a.n2Capacity == 0,
          "N₂ supply", String(format: "%.1f kg at y %.2f m (without it: %.0f kg)", b.n2Capacity, b.n2Y, a.n2Capacity))
    // no aero / no hull of its own
    let sameProfile: Bool = (a.aeroProfile ?? []) == (b.aeroProfile ?? [])
    check(sameProfile && (a.hull ?? []).count == (b.hull ?? []).count && a.aeroSurfaces.count == b.aeroSurfaces.count,
          "no drag / heat / impact exposure", "profile pts \((b.aeroProfile ?? []).count), hull sections \((b.hull ?? []).count) (same as without)")
    // flight: the booster's RCS fires from the interior COPV (the flip after staging)
    let f = FlightSim(design: pB.design)
    f.launch()
    let n0: Double = f.segB.n2
    var flipT: Double? = nil
    while f.time < 900 {
        f.step()
        if flipT == nil, f.events.contains(where: { $0.kind == "boosterFlip" }) { flipT = f.time }
        if let t = flipT, f.time > t + 30 { break }
    }
    let used: Double = n0 - f.segB.n2
    check(flipT != nil && used > 1, "booster RCS from the interior COPV", String(format: "flip %@ · N₂ used %.1f of %.1f kg",
                                                                                   flipT != nil ? "yes" : "no", used, n0))
    // save / load
    if let data = CraftSaveFormat.encode(CraftSaveEnvelope(name: withC.name, savedAt: Date(timeIntervalSinceReferenceDate: 0), craft: withC)),
       case .success(let r) = CraftSaveFormat.decode(data) {
        check(r.envelope.craft == withC && r.repairs.isEmpty, "save → load round trip", "\(data.count) B, repairs \(r.repairs.count)")
    } else {
        check(false, "save → load round trip", "encode / decode failed")
    }
    // an older save (no interior case, no displaced keys): build-193 TSR with the COPV on the skin
    var old = without
    for p in old.parts where p.isInterior { old.remove(p.id) }          // the upper stage's COPV too
    var sk = Craft.template(.rcsTank)
    sk.parent = hostID
    sk.attach = .surface(theta: 0, y: hostA.topY - 4)
    old.add(sk)
    if let data = CraftSaveFormat.encode(CraftSaveEnvelope(name: "old", savedAt: Date(timeIntervalSinceReferenceDate: 0), craft: old)),
       let text = String(data: data, encoding: .utf8) {
        let clean: Bool = !text.contains("interior") && !text.contains("displaced")
        if case .success(let r) = CraftSaveFormat.decode(data) {
            check(clean && r.envelope.craft == old, "older save loads unchanged", "surface COPV, no new keys in the file")
        } else {
            check(false, "older save loads unchanged", "decode failed")
        }
    }
    // an interior attach on a part that can't hold it (payload) falls back to the skin
    var bad = withC
    if let pay = bad.parts.first(where: { $0.kind == .payload }), let i = bad.index(copv.id) {
        bad.parts[i].parent = pay.id
        bad.parts[i].attach = .interior(y: 1, offset: 0, theta: 0)
        if let data = CraftSaveFormat.encode(CraftSaveEnvelope(name: "bad", savedAt: Date(timeIntervalSinceReferenceDate: 0), craft: bad)),
           case .success(let r) = CraftSaveFormat.decode(data), let q = r.envelope.craft.part(copv.id) {
            var onSkin = false
            if case .surface = q.attach { onSkin = true }
            check(onSkin, "invalid interior host → skin", "\(q.attach)")
        } else {
            check(false, "invalid interior host → skin", "decode failed")
        }
    }
    // collisions: a second COPV asked for the same spot slides clear of the first, still inside the tank
    if let s0 = Craft.spot(copv), let s1 = withC.resolveInterior(copv, in: hostB, want: s0, excluding: []) {
        let clear: Bool = !CraftInterior.overlaps(copv, s0, copv, s1)
        check(clear && s1 != s0, "second COPV slides clear", String(format: "y %.2f → %.2f m", s0.y, s1.y))
    } else {
        check(false, "second COPV slides clear", "no spot")
    }
    print(failCount == 0 ? "  ALL INTERIOR CHECKS PASS" : "  \(failCount) CHECK(S) FAILED")
}
