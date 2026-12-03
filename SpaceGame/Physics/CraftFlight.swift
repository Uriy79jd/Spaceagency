import Foundation
import simd

/// Builder craft → FlightSim (Foundation + simd). The flight sim flies a two-stage stack + two fairing halves +
/// payload (the TSR layout), so a craft maps onto it as:
///  - booster = the bottom stage (everything below the lowest decoupler / interstage, the separator included)
///  - upper   = the next stage, minus the fairing and what sits inside it
///  - fairing = a fairing part (split into its two clamshell halves); none → two 1 kg stand-ins (not drawn)
///  - payload = the fairing's contents, else payload parts on the upper stage; none → a 1 kg stand-in
/// Every part keeps its pose in its segment's frame so the renderer draws the craft from the sim's segment poses.
struct CraftFlightPlan {
    struct PartPlacement {
        var segment: String          // FlightSegment name: booster, upper, fairing.plusX (both halves), payload
        var pose: CraftPose          // part pose in that segment's frame
    }
    var design: FlightDesign
    var placements: [Int: PartPlacement] = [:]
    /// Builder part id of each FlightSim engine, in FlightSim.engines order (booster engines, then upper).
    var engineParts: [Int] = []
    var fairingPart: Int? = nil
    var craft: Craft
    /// FlightSim part ids each builder part answers to in flight (engines, RCS ports, separators, fairing, payload).
    var flightIDs: [Int: [String]] = [:]

    /// Why a craft can't fly yet (nil = it can).
    static func problem(_ c: Craft) -> String? {
        let st = c.stats()
        if c.parts.isEmpty { return "Build a rocket first" }
        if st.stages.count < 2 { return "Needs two stages: add a decoupler or interstage with an engine above it" }
        if st.stages.count > 2 { return "Three or more stages can't fly yet: use one decoupler" }
        for s in st.stages where s.engines.isEmpty { return "Stage \(s.index + 1) has no engine" }
        for s in st.stages where s.propellant < 1 { return "Stage \(s.index + 1) has no propellant tank" }
        for s in st.stages {
            for id in s.parts where c.mismatch(stageOf: id) { return "Stage \(s.index + 1): engines and tanks burn different propellants" }
        }
        return nil
    }

    /// Pre-launch check (LAUNCH in the builder): total Δv against the ~9.4 km/s a 275 km orbit costs with gravity
    /// and drag losses (scaled with the target altitude), and the liftoff thrust / weight.
    struct Preflight: Equatable {
        var deltaV: Double
        var needed: Double
        var twr: Double
        var shortfall: Double { max(needed - deltaV, 0) }
        var tooHeavy: Bool { twr < 1.1 }
        var ok: Bool { shortfall <= 0 && !tooHeavy }
    }
    static func preflight(_ c: Craft, targetKm: Double = 275) -> Preflight {
        let st = c.stats()
        let needed: Double = 9_400 + (targetKm - 275) * 0.9
        return Preflight(deltaV: st.totalDeltaV, needed: needed, twr: st.liftoffTWR)
    }

    static func make(_ c: Craft) -> CraftFlightPlan? {
        guard problem(c) == nil else { return nil }
        let poses = c.layout()
        let groups = c.stageGroups(poses)
        guard groups.count == 2 else { return nil }
        let lower = groups[0]
        var upperIDs = groups[1]
        // fairing + its contents, or loose payload parts on the upper stage
        let fairing = upperIDs.first { c.part($0)?.kind == .fairing }
        var payloadIDs: [Int] = []
        if let f = fairing {
            payloadIDs = c.subtree(f).filter { $0 != f }
        } else {
            payloadIDs = upperIDs.filter { c.part($0)?.kind == .payload }
            var withSub: [Int] = []
            for p in payloadIDs { withSub += c.subtree(p) }
            payloadIDs = Array(Set(withSub))
        }
        let removed = Set(payloadIDs + (fairing.map { [$0] } ?? []))
        upperIDs = upperIDs.filter { !removed.contains($0) }

        func baseY(_ ids: [Int]) -> Double {
            var m = Double.greatestFiniteMagnitude
            for id in ids {
                guard let p = c.part(id), let pose = poses[id], p.kind != .engine else { continue }
                m = min(m, pose.point(DVec3(0, p.bottomY, 0)).y)
            }
            return m == Double.greatestFiniteMagnitude ? 0 : m
        }
        func topY(_ ids: [Int]) -> Double {
            var m = -Double.greatestFiniteMagnitude
            for id in ids {
                guard let p = c.part(id), let pose = poses[id] else { continue }
                m = max(m, pose.point(DVec3(0, p.topY, 0)).y)
            }
            return m == -Double.greatestFiniteMagnitude ? 0 : m
        }
        let bOrigin = baseY(lower)
        let uOrigin = baseY(upperIDs)
        let boosterTop: Double = uOrigin - bOrigin
        let upperTopRel: Double = topY(upperIDs) - uOrigin

        var plan = CraftFlightPlan(design: FlightDesign.tsr(), craft: c)
        func place(_ ids: [Int], _ seg: String, _ origin: Double) {
            for id in ids {
                guard let pose = poses[id] else { continue }
                var local = pose
                local.position.y -= origin
                plan.placements[id] = PartPlacement(segment: seg, pose: local)
            }
        }
        place(lower, "booster", bOrigin)
        place(upperIDs, "upper", uOrigin)

        var booster = segment(c, lower, poses, origin: bOrigin, name: "booster", prefix: "booster", length: boosterTop)
        var upper = segment(c, upperIDs, poses, origin: uOrigin, name: "upper", prefix: "upper", length: max(upperTopRel, 1))
        plan.engineParts = booster.engineParts + upper.engineParts

        // fairing halves
        var fp: StackAssembly.SegmentSpec
        var fm: StackAssembly.SegmentSpec
        var fairingBase: Double = upperTopRel
        if let f = fairing, let fpart = c.part(f), let fpose = poses[f] {
            fairingBase = fpose.position.y - uOrigin
            fp = fairingHalf(fpart, side: 1)
            fm = fairingHalf(fpart, side: -1)
            var local = fpose
            local.position.y = 0
            plan.placements[f] = PartPlacement(segment: "fairing.plusX", pose: local)
            plan.fairingPart = f
        } else {
            fp = standIn("fairing.plusX", side: 1, radius: booster.spec.radius)
            fm = standIn("fairing.minusX", side: -1, radius: booster.spec.radius)
        }
        // payload
        var pay: StackAssembly.SegmentSpec
        var payloadBase: Double = fairingBase + CraftPart.fairingDeck
        if !payloadIDs.isEmpty {
            let pOrigin = baseY(payloadIDs)
            payloadBase = pOrigin - uOrigin
            let ps = segment(c, payloadIDs, poses, origin: pOrigin, name: "payload", prefix: "payload", length: max(topY(payloadIDs) - pOrigin, 0.2))
            pay = ps.spec
            place(payloadIDs, "payload", pOrigin)
        } else {
            pay = standIn("payload", side: 0, radius: 0.3)
        }
        if fairing == nil { payloadBase = max(payloadBase, upperTopRel) }
        booster.spec.length = boosterTop
        upper.spec.length = max(upperTopRel, payloadBase)
        plan.design = FlightDesign(booster: booster.spec, upper: upper.spec, fairingPlus: fp, fairingMinus: fm, payload: pay,
                               boosterTop: boosterTop, fairingBaseY: fairingBase, payloadBaseY: payloadBase)
        // flight ids for action groups: engines in FlightSim order, RCS pods → their 4 ports, separators of the booster
        for (k, pid) in plan.engineParts.enumerated() {
            let id: String = k < booster.engineParts.count ? "booster.engine.\(k)" : "upper.engine.\(k - booster.engineParts.count)"
            plan.flightIDs[pid] = [id]
        }
        for (seg, ids) in [("booster", lower), ("upper", upperIDs)] {
            var pod = 0
            for id in ids.sorted() where c.part(id)?.kind == .rcs {
                plan.flightIDs[id] = (0..<4).map { "\(seg).rcs.\(pod * 4 + $0)" }
                pod += 1
            }
        }
        for id in lower where c.part(id)?.kind.separates == true { plan.flightIDs[id] = ["interstage"] }
        if let f = fairing { plan.flightIDs[f] = ["fairing"] }
        for id in payloadIDs where c.part(id)?.kind == .payload { plan.flightIDs[id] = ["payload"] }
        return plan
    }

    // MARK: segment mass properties

    private struct Built { var spec: StackAssembly.SegmentSpec; var engineParts: [Int] }

    private static func emptyAssembly(_ name: String, _ length: Double, _ r: Double) -> VehicleAssembly {
        VehicleAssembly(name: name, hull: HullProfile(points: [SIMD2(0, r), SIMD2(max(length, 0.1), r)]))
    }

    /// Dry mass items of a part: (mass, centre in the segment frame, diagonal inertia about its own centre).
    private static func massItem(_ p: CraftPart, _ pose: CraftPose, origin: Double) -> (Double, DVec3, DVec3) {
        let m = p.dryMass
        let midY: Double = (p.bottomY + p.topY) / 2
        var c = pose.point(DVec3(0, midY, 0))
        c.y -= origin
        let r: Double = max(p.outerRadius, 0.2)
        let h: Double = max(p.topY - p.bottomY, 0.2)
        let shell: Double = p.kind == .engine || p.kind == .payload || p.kind == .rcs ? 0.5 : 1.0   // solid-ish vs thin shell
        let ia: Double = m * r * r * shell
        let it: Double = m * (r * r * shell / 2 + h * h / 12)
        return (m, c, DVec3(it, ia, it))
    }

    private static func combine(_ items: [(Double, DVec3, DVec3)]) -> (Double, DVec3, DVec3) {
        var m = 0.0, mc = DVec3.zero
        for (pm, c, _) in items { m += pm; mc += c * pm }
        guard m > 0 else { return (1, .zero, DVec3(1, 1, 1)) }
        let c0: DVec3 = mc / m
        var ixx = 0.0, iyy = 0.0, izz = 0.0
        for (pm, c, ic) in items {
            let d: DVec3 = c - c0
            ixx += ic.x + pm * (d.y * d.y + d.z * d.z)
            iyy += ic.y + pm * (d.x * d.x + d.z * d.z)
            izz += ic.z + pm * (d.x * d.x + d.y * d.y)
        }
        return (m, c0, DVec3(ixx, iyy, izz))
    }

    private static func segment(_ c: Craft, _ ids: [Int], _ poses: [Int: CraftPose], origin: Double, name: String, prefix: String,
                                length: Double) -> Built {
        var items: [(Double, DVec3, DVec3)] = []
        var engines: [StackAssembly.EngineSlot] = []
        var engineParts: [Int] = []
        var rcs: [StackAssembly.Thruster] = []
        var ox = 0.0, fuel = 0.0
        var mainTank: CraftPart? = nil
        var mainBase = 0.0
        var radius = 0.0
        var prop: Propellant = .methalox
        var rcsY = 0.0
        var nPods = 0
        var layout: [TankSpec] = []
        // stable order: engines by part id (the centre engine first in presets)
        for id in ids.sorted() {
            guard let p = c.part(id), let pose = poses[id] else { continue }
            items.append(massItem(p, pose, origin: origin))
            switch p.kind {
            case .tank:
                let s = p.split(p.propellantMass)
                ox += s.ox; fuel += s.fuel
                layout += tankPair(p, pose, origin: origin, prefix: prefix, partID: id)
                if mainTank == nil || p.propellantCapacity > mainTank!.propellantCapacity {
                    mainTank = p
                    mainBase = pose.point(DVec3(0, p.aftSkirt, 0)).y - origin
                    prop = p.propellant
                }
                radius = max(radius, p.radius)
            case .engine:
                guard let e = p.engine else { continue }
                let def = e.def
                var mount = pose.position
                mount.y -= origin
                let down: DVec3 = pose.vector(DVec3(0, -1, 0))
                let pivot: DVec3 = mount + down * 0.25
                let exit: DVec3 = mount + down * def.heightM
                let off: Double = simd_length(SIMD2<Double>(mount.x, mount.z))
                engines.append(StackAssembly.EngineSlot(id: "\(prefix).engine.\(engines.count)", pivot: pivot, exit: exit, ring: off > 0.2,
                                                     maxGimbalDeg: min(def.maxGimbalDeg, max(p.gimbalLimit ?? def.maxGimbalDeg, 0)), def: def))
                engineParts.append(id)
            case .rcs:
                let ang: Double = atan2(pose.position.z, pose.position.x)
                let rr: Double = simd_length(SIMD2<Double>(pose.position.x, pose.position.z))
                let y: Double = pose.position.y - origin
                for j in 0..<4 {
                    let port = StackAssembly.rcsPort(angle: ang, port: j, y: y, radius: max(rr, 0.3))
                    rcs.append(StackAssembly.Thruster(id: "\(prefix).rcs.\(rcs.count)", position: port.position, exhaust: port.exhaust, force: 2_000))
                }
                rcsY += y; nPods += 1
            default:
                radius = max(radius, p.radius)
            }
        }
        let mp = combine(items)
        var spec = StackAssembly.SegmentSpec(name: name, assembly: emptyAssembly(name, length, max(radius, 0.3)), mass: mp.0, com: mp.1,
                                          inertia: mp.2, length: length)
        spec.engines = engines
        spec.rcs = rcs
        spec.radius = max(radius, name == "payload" ? 0.05 : 0.3)
        spec.mixtureRatio = prop.mixtureRatio
        if let t = mainTank, ox + fuel > 1 {
            let rl: Double = max(t.radius - 0.02, 0.2)
            let area: Double = Double.pi * rl * rl
            let oxH: Double = ox / prop.oxDensity / area * StackAssembly.ullage
            spec.lox = StackAssembly.Tank(capacity: ox, baseY: mainBase, density: prop.oxDensity, radius: rl)
            spec.ch4 = StackAssembly.Tank(capacity: fuel, baseY: mainBase + oxH, density: prop.fuelDensity, radius: rl)
        }
        // PROPULSION HOOK: one oxidiser + fuel tank per tank part, drained top → bottom (header tanks last)
        let tops: [Double] = Array(Set(layout.map { $0.baseY })).sorted(by: >)
        for k in layout.indices { layout[k].drainOrder = tops.firstIndex(of: layout[k].baseY) ?? 0 }
        spec.tankLayout = layout
        if nPods > 0 {
            spec.n2Capacity = 75 * Double(nPods)
            spec.n2Y = rcsY / Double(nPods)
        }
        return Built(spec: spec, engineParts: engineParts)
    }

    /// The oxidiser (aft) + fuel (forward) tanks of one builder tank part, from its geometry: the barrel split by
    /// volume at the family mixture ratio, 90 % usable (CraftPart.propellantVolume), loaded to the part's fill.
    private static func tankPair(_ p: CraftPart, _ pose: CraftPose, origin: Double, prefix: String, partID: Int) -> [TankSpec] {
        let prop = p.propellant
        let rl: Double = max(p.radius - 0.02, 0.2)
        let base: DVec3 = pose.point(DVec3(0, p.aftSkirt, 0))
        let y0: Double = base.y - origin
        let vf: Double = prop.oxVolumeFraction
        let hOx: Double = p.height * vf
        let cap = p.split(p.propellantCapacity)
        let header: Bool = p.headerTank ?? false
        let axis = SIMD2<Double>(base.x, base.z)
        let baffles = BaffleSpec(spacing: max(0.6, 0.41 * p.diameter), widthRatio: 0.15)
        let ox = TankSpec(id: "\(prefix).t\(partID).lox", role: .oxidizer, substance: prop.oxSubstance, density: prop.oxDensity, radius: rl,
                          baseY: y0, axis: axis, height: hOx, capacity: cap.ox, load: p.fill, header: header, baffles: baffles)
        let fu = TankSpec(id: "\(prefix).t\(partID).fuel", role: .fuel, substance: prop.fuelSubstance, density: prop.fuelDensity, radius: rl,
                          baseY: y0 + hOx, axis: axis, height: p.height - hOx, capacity: cap.fuel, load: p.fill, header: header, baffles: baffles)
        return [ox, fu]
    }

    /// One clamshell half of a fairing part (its own frame at the fairing base, like StackAssembly.fairingHalf).
    private static func fairingHalf(_ f: CraftPart, side: Double) -> StackAssembly.SegmentSpec {
        let m: Double = f.dryMass / 2
        let r = f.radius
        let L = f.height
        let cx: Double = side * 2 * r / Double.pi
        let com = DVec3(cx, L * 0.4, 0)
        let ia: Double = m * r * r
        let it: Double = m * (r * r / 2 + L * L / 12)
        var s = StackAssembly.SegmentSpec(name: side > 0 ? "fairing.plusX" : "fairing.minusX", assembly: emptyAssembly("fairing", L, r),
                                       mass: m, com: com, inertia: DVec3(it, ia, it), length: L)
        s.side = side
        s.radius = r
        return s
    }

    /// 1 kg placeholder (no fairing / payload on the craft): keeps FlightSim's sequence, never drawn.
    private static func standIn(_ name: String, side: Double, radius: Double) -> StackAssembly.SegmentSpec {
        var s = StackAssembly.SegmentSpec(name: name, assembly: emptyAssembly(name, 0.2, radius), mass: 1, com: DVec3(side * 0.1, 0.1, 0),
                                       inertia: DVec3(0.01, 0.01, 0.01), length: 0.2)
        s.side = side
        s.radius = name == "payload" ? 0.3 : radius
        return s
    }
}
