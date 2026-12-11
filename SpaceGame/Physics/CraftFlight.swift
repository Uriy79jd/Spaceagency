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
        /// Stages whose RCS has no gas to fire (RCS pods but no RCS tank), shown as a warning (the craft still flies).
        var rcsNoGas: [Int] = []
        var shortfall: Double { max(needed - deltaV, 0) }
        var tooHeavy: Bool { twr < 1.1 }
        var ok: Bool { shortfall <= 0 && !tooHeavy }
    }
    static func preflight(_ c: Craft, targetKm: Double = 275) -> Preflight {
        let st = c.stats()
        let needed: Double = 9_400 + (targetKm - 275) * 0.9
        var pf = Preflight(deltaV: st.totalDeltaV, needed: needed, twr: st.liftoffTWR)
        for sg in st.stages {
            let kinds: [CraftPartKind] = sg.parts.compactMap { c.part($0)?.kind }
            if kinds.contains(.rcs) && !kinds.contains(.rcsTank) { pf.rcsNoGas.append(sg.index + 1) }
        }
        return pf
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
        // flight ids for action groups: engines in FlightSim order, RCS parts → their ports, separators of the booster
        for (k, pid) in plan.engineParts.enumerated() {
            let id: String = k < booster.engineParts.count ? "booster.engine.\(k)" : "upper.engine.\(k - booster.engineParts.count)"
            plan.flightIDs[pid] = [id]
        }
        for (seg, ids) in [("booster", lower), ("upper", upperIDs)] {
            var port = 0                       // RCS parts carry 4 (quad / biprop), 5 (flush) or 1 (single nozzle) ports
            for id in ids.sorted() {
                guard let p = c.part(id), p.kind == .rcs else { continue }
                let n: Int = p.rcsKind.portCount
                plan.flightIDs[id] = (0..<n).map { "\(seg).rcs.\(port + $0)" }
                port += n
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

    /// Dry mass item of a part from its real geometry (MassShapes; phys-rigid-aero): tanks are thin shells (barrel +
    /// skirts) with their domes / thrust structure lumped at the base, nose cones and fairings conical / ogive shells,
    /// interstages and decouplers cylinder shells, engines solid cones hanging below their mount, payloads solid
    /// cylinders, RCS pods points. Centre in the segment frame, inertia about the item's centre turned into it.
    static func massItem(_ p: CraftPart, _ pose: CraftPose, origin: Double) -> MassItem {
        let m: Double = max(p.dryMass, 1e-3)
        let r: Double = max(p.radius, 0.05)
        var local: MassItem
        switch p.kind {
        case .tank:
            let h: Double = max(p.topY - p.bottomY, 0.2)
            local = MassShapes.cylinderShell(mass: m, radius: r, height: h)
        case .noseCone:
            local = MassShapes.frustumShell(mass: m, r0: r, r1: 0, height: max(p.height, 0.2))
        case .fairing:
            let ln: Double = p.fairingNoseLength
            let lc: Double = max(p.height - ln, 0)
            let cyl = MassShapes.cylinderShell(mass: m * lc / max(lc + ln * 0.6, 0.1), radius: r, height: max(lc, 0.01))
            let nose = MassShapes.frustumShell(mass: m - cyl.mass, r0: r, r1: 0.1 * r, height: max(ln, 0.1), baseY: lc)
            local = MassProperties.combine([cyl, nose]).asItem
        case .interstage, .decoupler:
            local = MassShapes.cylinderShell(mass: m, radius: r, height: max(p.height, 0.1))
        case .engine:
            let h: Double = p.engine?.def.heightM ?? 3.1
            let re: Double = max(p.outerRadius, 0.3)
            local = MassShapes.solidCone(mass: m, radius: re, height: h, baseY: -h)   // dense head at the top
            local.center.y = -0.3 * h
        case .payload:
            local = MassShapes.solidCylinder(mass: m, radius: r, height: max(p.height, 0.2))
        case .rcsTank:
            local = MassShapes.cylinderShell(mass: m, radius: r, height: max(p.height, 0.2))
        case .rcs:
            local = MassItem(m, .zero, InertiaTensor.diagonal(DVec3(repeating: m * 0.05)))
        case .crewCabin:
            local = MassShapes.cylinderShell(mass: m, radius: r, height: max(p.height, 0.2))
        case .satBus:
            local = MassShapes.solidCylinder(mass: m, radius: r, height: max(p.height, 0.2))
        case .gridFin, .landingLeg, .catchPin, .solarArray, .window, .antenna, .flap:
            // small flush parts: a lump at their middle (a leg's along its stowed length, a fin's mid-span, a flap's
            // plate centre)
            let L: Double = max(p.topY - p.bottomY, p.outerRadius)
            let c: DVec3
            switch p.kind {
            case .gridFin: c = DVec3(p.height / 2, 0, 0)
            case .flap: c = DVec3(p.diameter * 0.45, p.height / 2, 0)
            default: c = DVec3(p.outerRadius * 0.4, (p.bottomY + p.topY) / 2, 0)
            }
            local = MassItem(m, c, InertiaTensor.diagonal(DVec3(repeating: m * L * L / 12)))
        }
        var c: DVec3 = pose.point(local.center)
        c.y -= origin
        return MassItem(m, c, local.inertia.rotated(pose.rotation))
    }
    private static func segment(_ c: Craft, _ ids: [Int], _ poses: [Int: CraftPose], origin: Double, name: String, prefix: String,
                                length: Double) -> Built {
        var items: [MassItem] = []
        var profile: [SIMD2<Double>] = []               // on-axis outer mold line pieces (segment frame)
        var joints: [StructuralJoint] = []
        var surfaces: [AeroSurface] = []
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
        var gasCap = 0.0, gasLoad = 0.0
        var gasAt = DVec3.zero
        var legs = false
        var pins: [Double] = []
        var layout: [TankSpec] = []
        var hull: [HullSection] = []
        // stable order: engines by part id (the centre engine first in presets)
        for id in ids.sorted() {
            guard let p = c.part(id), let pose = poses[id] else { continue }
            items.append(massItem(p, pose, origin: origin))
            addAero(p, pose, origin: origin, prefix: prefix, profile: &profile, joints: &joints, surfaces: &surfaces)
            if let h = hullSection(p, pose, origin: origin, segment: name) { hull.append(h) }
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
                let y: Double = pose.position.y - origin
                let style: RCSStyle = p.rcsKind
                if style == .quad {
                    // the original quad block: hull-scarfed ports exactly as before (StackAssembly.rcsPort)
                    let ang: Double = atan2(pose.position.z, pose.position.x)
                    let rr: Double = simd_length(SIMD2<Double>(pose.position.x, pose.position.z))
                    for j in 0..<4 {
                        let port = StackAssembly.rcsPort(angle: ang, port: j, y: y, radius: max(rr, 0.3))
                        rcs.append(StackAssembly.Thruster(id: "\(prefix).rcs.\(rcs.count)", position: port.position, exhaust: port.exhaust,
                                                          force: style.force, isp: style.isp))
                    }
                } else {
                    // flush ports / single nozzle / biprop pod: the style's ports in the part frame (RCSStyle.localPorts)
                    for port in style.localPorts {
                        var at: DVec3 = pose.point(port.position)
                        at.y -= origin
                        let ex: DVec3 = simd_normalize(pose.vector(port.exhaust))
                        rcs.append(StackAssembly.Thruster(id: "\(prefix).rcs.\(rcs.count)", position: at, exhaust: ex,
                                                          force: style.force, isp: style.isp))
                    }
                }
                rcsY += y; nPods += 1
            case .rcsTank:
                // the stage's RCS gas (its thrusters draw only from this stage's tanks)
                var at: DVec3 = pose.point(DVec3(0, p.height / 2, 0))
                at.y -= origin
                gasCap += p.gasCapacity
                gasLoad += p.gasMass
                gasAt += at * p.gasCapacity
            case .gridFin:
                // a lifting lattice at its mid-span: hinge along the radial, deploys with the booster's entry
                let radial: DVec3 = pose.vector(DVec3(1, 0, 0))
                let tangent: DVec3 = pose.vector(DVec3(0, 0, 1))
                var at: DVec3 = pose.point(DVec3(p.height * 0.5, 0, 0))
                at.y -= origin
                surfaces.append(AeroSurface(id: "\(prefix).gridfin.p\(id)", kind: .gridFin, position: at, normal: tangent, hinge: radial,
                                            area: max(p.diameter * p.height, 0.1), aspect: 1, maxDeflection: 20 * Double.pi / 180,
                                            deployable: true))
            case .flap:
                // body flap: a plate in the radial–axial plane hinged along the hull (normal = tangent); turning it
                // about the hinge trims how much it catches the flow on a belly-first fall (HeatShield.swift)
                let tangent: DVec3 = pose.vector(DVec3(0, 0, 1))
                let axis: DVec3 = pose.vector(DVec3(0, 1, 0))
                var at: DVec3 = pose.point(DVec3(p.diameter * 0.5, p.height * 0.5, 0))
                at.y -= origin
                surfaces.append(AeroSurface(id: "\(prefix).flap.p\(id)", kind: .flap, position: at, normal: tangent, hinge: axis,
                                            area: max(p.diameter * p.height, 0.1), aspect: max(p.diameter * p.diameter / max(p.diameter * p.height, 0.1), 0.3),
                                            maxDeflection: 35 * Double.pi / 180))
            case .landingLeg:
                legs = true
            case .catchPin:
                pins.append(pose.position.y - origin)
            default:
                radius = max(radius, p.radius)
            }
        }
        let mp = MassProperties.combine(items)
        var spec = StackAssembly.SegmentSpec(name: name, assembly: emptyAssembly(name, length, max(radius, 0.3)), mass: mp.mass, com: mp.com,
                                          inertia: mp.inertia.diagonal, length: length)
        spec.inertiaTensor = mp.inertia
        spec.massStations = items
        if profile.count >= 2 { spec.aeroProfile = profile }
        spec.joints = joints
        spec.aeroSurfaces = surfaces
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
        // RCS gas comes from the stage's RCS tank parts (no tank: no RCS; the preflight check says so)
        if gasCap > 0 {
            let cg: DVec3 = gasAt / gasCap
            spec.n2Capacity = gasCap
            spec.n2Initial = gasLoad
            spec.n2Y = cg.y
            spec.n2Offset = SIMD2(cg.x, cg.z)
        } else if nPods > 0 {
            spec.n2Y = rcsY / Double(nPods)
        }
        spec.hull = hull
        spec.landingLegs = legs
        spec.catchPins = pins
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

    // MARK: hull sections (entry heating + water, Parts/HullSections.swift)

    /// One hull section per builder part, in the segment frame (partID = the builder part id, so per-part heat reaches
    /// the part's own draw). Materials: tanks / nose cones / interstages / decouplers stainless (304L, the builder's
    /// wall), engines nozzle alloy (non-structural: an engine burning off is lost, the stage flies on), payloads
    /// aluminium. RCS pods are too small to matter. MERGE NOTE (builder-parts): a heat-shield part maps to
    /// kind .shield, material .ablator (or .tile), ablator = its thickness, noseBottom ≈ 1.2 × diameter.
    private static func hullSection(_ p: CraftPart, _ pose: CraftPose, origin: Double, segment: String) -> HullSection? {
        let a: DVec3 = pose.point(DVec3(0, p.bottomY, 0))
        let b: DVec3 = pose.point(DVec3(0, p.topY, 0))
        let y0: Double = min(a.y, b.y) - origin
        let y1: Double = max(a.y, b.y) - origin
        let r: Double = max(p.radius, 0.1)
        let steelWall: Double = p.wall * CraftPart.steelDensity * 1.15
        var h: HullSection
        switch p.kind {
        case .tank:
            let foam: Double = p.propellant.insulationKgPerM2
            h = HullSection(name: "\(segment).tank\(p.id)", kind: .tank, y0: y0, y1: y1, r0: r, r1: r, material: .stainless,
                            arealMass: steelWall + foam, noseBottom: 2.5 * r, noseTop: 2.0 * r)
            h.sealed = p.height / max(p.topY - p.bottomY, 0.1)
        case .engine:
            let re: Double = max(p.outerRadius, 0.2)
            h = HullSection(name: "\(segment).engine\(p.id)", kind: .engine, y0: y0, y1: y1, r0: re, r1: re, material: .nozzle,
                            arealMass: 40, noseBottom: 2.5 * re, structural: false)
        case .noseCone:
            let tip: Double = max(0.08 * r, 0.12)
            h = HullSection(name: "\(segment).nose\(p.id)", kind: .nose, y0: y0, y1: y1, r0: r, r1: tip, material: .stainless,
                            arealMass: steelWall, noseBottom: 2.0 * r, noseTop: tip)
            h.sealed = 0.5
        case .payload:
            h = HullSection(name: "\(segment).payload\(p.id)", kind: .payload, y0: y0, y1: y1, r0: r, r1: r, material: .aluminium,
                            arealMass: 20, noseBottom: 2.0 * r, noseTop: 2.0 * r)
            h.sealed = 1
        case .decoupler, .interstage:
            let w: Double = p.kind == .decoupler ? 0.012 * 0.5 : 0.005 * 1.2
            h = HullSection(name: "\(segment).\(p.kind.rawValue)\(p.id)", kind: .interstage, y0: y0, y1: y1, r0: r, r1: r,
                            material: .stainless, arealMass: w * CraftPart.steelDensity, noseBottom: 2.0 * r, noseTop: 2.0 * r)
        case .crewCabin, .satBus:
            h = HullSection(name: "\(segment).\(p.kind.rawValue)\(p.id)", kind: .payload, y0: y0, y1: y1, r0: r, r1: r, material: .aluminium,
                            arealMass: p.kind == .crewCabin ? 28 : 20, noseBottom: 2.0 * r, noseTop: 2.0 * r)
            h.sealed = 1
        case .fairing, .rcs, .rcsTank, .gridFin, .landingLeg, .catchPin, .solarArray, .window, .antenna, .flap:
            return nil
        }
        // one-side heat shield tiles (HeatShield.swift): the tiled arc, in the segment frame
        if let t = p.tiles {
            let d: DVec3 = pose.vector(DVec3(cos(t.azimuth), 0, sin(t.azimuth)))
            h.tiles = TileCover(azimuth: atan2(d.z, d.x), arc: t.arc)
        }
        // a rotated part (free attach, upside down) swaps its end faces
        if b.y < a.y {
            swap(&h.r0, &h.r1)
            swap(&h.noseBottom, &h.noseTop)
        }
        h.partID = p.id
        h.axisOffset = SIMD2<Double>(pose.position.x, pose.position.z)
        return h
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
        let ln: Double = f.fairingNoseLength
        s.aeroProfile = StackAssembly.fairingProfile(radius: r, cylinder: max(L - ln, 0), nose: max(ln, 0.1), tip: min(0.35, 0.12 * r))
        s.joints = [Structure.joint("fairing base", y: 0, radius: r, kind: .fairingBase)]
        // carbon sandwich shell like the TSR fairing: cylinder + cork-tipped nose; honeycomb shell volume floats
        let nl: Double = f.fairingNoseLength
        let cylTop: Double = max(L - nl, 0.1)
        let tip: Double = max(0.12 * r, 0.15)
        var cyl = HullSection(name: s.name + ".cylinder", kind: .fairing, y0: 0, y1: cylTop, r0: r, r1: r, material: .carbon,
                              arealMass: 9.5, noseBottom: 2.0 * r)
        var nose = HullSection(name: s.name + ".nose", kind: .nose, y0: cylTop, y1: L, r0: r, r1: tip, material: .cork,
                               arealMass: 11 + 2.9, ablator: 0.006, noseTop: tip)
        cyl.solidVolume = 0.5 * cyl.sideArea * cyl.arealMass / 450
        nose.solidVolume = 0.5 * nose.sideArea * nose.arealMass / 450
        cyl.partID = f.id
        nose.partID = f.id
        s.hull = [cyl, nose]
        return s
    }

    /// Outer mold line, joints and lifting surfaces a part adds to its segment (parts on the axis only; radial parts
    /// such as RCS pods add mass, not profile). Joints sit at each stacked part's base; tanks add a mid-barrel
    /// station (pressure-stabilised); a big interstage carries the four stowed grid fins CraftMesh draws.
    private static func addAero(_ p: CraftPart, _ pose: CraftPose, origin: Double, prefix: String, profile: inout [SIMD2<Double>],
                                joints: inout [StructuralJoint], surfaces: inout [AeroSurface]) {
        let off: Double = simd_length(SIMD2<Double>(pose.position.x, pose.position.z))
        let axial: Bool = off < 0.2 && abs(pose.vector(DVec3(0, 1, 0)).y) > 0.99
        guard axial, p.kind != .rcs, p.kind != .engine, p.kind != .rcsTank, !p.kind.flushMount else { return }
        let y0: Double = pose.position.y - origin + p.bottomY
        let y1: Double = pose.position.y - origin + p.topY
        let r: Double = p.radius
        var pts: [SIMD2<Double>] = []
        switch p.kind {
        case .noseCone:
            let n = 8
            for i in 0...n {
                let t: Double = Double(i) / Double(n)
                let rr: Double = r * (1 - t * t * 0.85 - t * 0.15)            // gently convex, blunt tip
                pts.append(SIMD2(y0 + (y1 - y0) * t, max(rr, 0.04 * r)))
            }
        case .fairing:
            return                                                             // the fairing halves carry it
        default:
            pts = [SIMD2(y0, r), SIMD2(y1, r)]
        }
        // profile pieces stay in y order; a gap or overlap with the previous piece just becomes a step
        if let last = profile.last, let first = pts.first, first.x < last.x - 1e-6 {
            pts = pts.filter { $0.x >= last.x - 1e-6 }
        }
        profile += pts
        let kind: StructuralJoint.Kind
        switch p.kind {
        case .tank: kind = .skirt
        case .interstage: kind = .interstage
        case .decoupler: kind = .separation
        case .payload: kind = .adapter
        default: kind = .generic
        }
        let label: String = p.kind.rawValue
        joints.append(Structure.joint(label + " base", y: max(y0, 0), radius: r, kind: y0 < 0.05 && kind == .skirt ? .thrustStructure : kind))
        if p.kind == .tank {
            joints.append(Structure.joint(label + " barrel", y: 0.5 * (y0 + y1), radius: r, kind: .tank))
        }
        if p.kind == .interstage && r > 1.5 && p.height > 2 {
            surfaces += StackAssembly.gridFins(y: y1 - 1.1, radius: r, prefix: prefix)
        }
    }

    /// 1 kg placeholder (no fairing / payload on the craft): keeps FlightSim's sequence, never drawn.
    private static func standIn(_ name: String, side: Double, radius: Double) -> StackAssembly.SegmentSpec {
        var s = StackAssembly.SegmentSpec(name: name, assembly: emptyAssembly(name, 0.2, radius), mass: 1, com: DVec3(side * 0.1, 0.1, 0),
                                       inertia: DVec3(0.01, 0.01, 0.01), length: 0.2)
        s.side = side
        s.radius = name == "payload" ? 0.3 : radius
        s.hull = []                                       // never drawn: no hull to heat or float
        return s
    }
}
