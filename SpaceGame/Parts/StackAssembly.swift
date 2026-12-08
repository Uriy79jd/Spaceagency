import Foundation
import simd

/// TSR ("The Stainless Rocket"): Ren's expendable two-stage stainless launcher that looks like a Falcon 9 but flies
/// Raptor 3s. Built from the part library, one `VehicleAssembly` per separable segment (booster, upper stage, the
/// two fairing halves, the banana payload). Foundation + simd only: the flight sim (FlightSim) reads the mass
/// properties / engine / RCS layout from here; the renderer (StackMesh) is configured from the same numbers.
///
/// Sizing (see tools/tsr_harness/tsr_model.py, the Python mirror):
///  - Ø5.8 m stainless: the 8-engine ring sits on a 2.0 m radius, which keeps 0.12 m between the 1.39 m sea-level
///    nozzle exits RaptorSim sizes (its throat reproduces 2.745 MN at sea level) and the outer exits inside the skirt.
///  - Booster 1,400 t methalox, upper stage 300 t, both O/F 3.6, subcooled LOX 1,200 / CH4 440 kg/m³, 3 % ullage.
///  - Stainless dry masses from the part templates (4 mm barrels, 4.5 mm domes, 5–6 mm skirts / interstage).
/// Segment frames: origin on the axis at the segment's base, +Y up. The booster base is the heat-shield plane.
enum StackAssembly {
    static let radius = 2.9
    static let liquidRadius = radius - 0.02
    static let loxDensity = 1_200.0
    static let ch4Density = 440.0
    static let mixtureRatio = 3.6
    static let boosterPropellant = 1_400_000.0
    static let upperPropellant = 300_000.0
    static let ullage = 1.03
    static let ringRadius = 2.0
    static let boosterSkirt = 4.0
    static let upperSkirt = 1.6
    static let interstageHeight = 6.5
    static let forwardSkirt = 1.4
    static let fairingCylinder = 5.0
    static let fairingNose = 8.0
    static let adapterHeight = 0.8
    static let bananaLength = 0.2
    static let payloadMass = 5_000.0
    static let boosterEnginePivotY = -0.25
    static let upperEngineMountY = 0.7
    static let upperEnginePivotY = 0.4
    static let boosterRCSForce = 2_000.0
    static let upperRCSForce = 1_500.0
    // RCS gas: one N₂ COPV per stage INSIDE its LOX tank (build 194, like Falcon 9; was on the skin), RCSGas default
    // size (≈ 300 kg of N₂), against the wall at +X just under the common dome (CraftInterior rules, as the builder's
    // TSR preset: Craft.addInteriorCOPV). Its outer envelope comes out of the LOX load (copvDisplacedLOX).
    static let copvDiameter = RCSGas.defaultDiameter
    static let copvLength = RCSGas.defaultLength
    static var copvCapacity: Double { RCSGas.capsuleVolume(diameter: copvDiameter, length: copvLength) * RCSGas.density }
    static var copvDryMass: Double { RCSGas.copvDryMass(volume: RCSGas.capsuleVolume(diameter: copvDiameter, length: copvLength)) }
    /// COPV centres (segment frame): inside each stage's LOX tank, against the wall, top 0.5 m under the bulkhead gap.
    static var copvWallOffset: Double { liquidRadius - copvDiameter / 2 - CraftInterior.wallGap }
    static var boosterCOPV: DVec3 {
        let y: Double = boosterSkirt + boosterLOXHeight - CraftInterior.bulkheadGap - copvLength / 2 - 0.5
        return DVec3(copvWallOffset, y, 0)
    }
    static var upperCOPV: DVec3 {
        let y: Double = upperSkirt + upperLOXHeight - CraftInterior.bulkheadGap - copvLength / 2 - 0.5
        return DVec3(copvWallOffset, y, 0)
    }
    /// LOX (kg) the COPV's outer envelope displaces in its tank (capsule, as CraftInterior.displacedVolume).
    static var copvDisplacedLOX: Double {
        let r: Double = copvDiameter / 2
        let barrel: Double = max(copvLength - copvDiameter, 0)
        let v: Double = Double.pi * r * r * barrel + 4.0 / 3.0 * Double.pi * r * r * r
        return v * loxDensity
    }
    static var boosterN2: Double { copvCapacity }
    static var upperN2: Double { copvCapacity }
    static let rcsIsp = RCSGas.isp

    static func tankHeight(_ mass: Double, _ rho: Double) -> Double { mass / rho / (Double.pi * liquidRadius * liquidRadius) * ullage }
    static let boosterLOXHeight = tankHeight(boosterPropellant * mixtureRatio / (1 + mixtureRatio), loxDensity)
    static let boosterCH4Height = tankHeight(boosterPropellant / (1 + mixtureRatio), ch4Density)
    static let upperLOXHeight = tankHeight(upperPropellant * mixtureRatio / (1 + mixtureRatio), loxDensity)
    static let upperCH4Height = tankHeight(upperPropellant / (1 + mixtureRatio), ch4Density)
    static var boosterTankTop: Double { boosterSkirt + boosterLOXHeight + boosterCH4Height }   // ≈ 67.4 m
    static var boosterTop: Double { boosterTankTop + interstageHeight }                         // ≈ 73.9 m
    static var upperTankTop: Double { upperSkirt + upperLOXHeight + upperCH4Height }           // ≈ 15.2 m
    static var upperTop: Double { upperTankTop + forwardSkirt }                                 // ≈ 16.6 m
    static var fairingLength: Double { fairingCylinder + fairingNose }
    static var stackHeight: Double { boosterTop + upperTop + fairingLength }                    // ≈ 103.5 m

    struct Tank { var capacity: Double; var baseY: Double; var density: Double; var radius: Double = StackAssembly.liquidRadius }
    struct EngineSlot {
        var id: String; var pivot: DVec3; var exit: DVec3; var ring: Bool; var maxGimbalDeg: Double
        var def: PartDefinition? = nil        // builder crafts: this slot's engine (nil = the segment's default Raptor)
    }
    struct Thruster { var id: String; var position: DVec3; var exhaust: DVec3; var force: Double }

    /// One separable segment: dry mass properties (diagonal inertia about its CoM, segment frame) and what it carries.
    struct SegmentSpec {
        var name: String
        var assembly: VehicleAssembly
        var mass: Double
        var com: DVec3
        var inertia: DVec3
        var engines: [EngineSlot] = []
        var rcs: [Thruster] = []
        var lox: Tank? = nil
        var ch4: Tank? = nil
        /// RCS cold gas (N₂ COPVs, RCSGas): capacity, load at launch (nil = full), gas centre (segment frame: n2Y on the
        /// axis, n2Offset = x / z of an off-axis tank). 0 capacity = no RCS tank: the stage's thrusters cannot fire.
        var n2Capacity: Double = 0
        var n2Initial: Double? = nil
        var n2Y: Double = 0
        var n2Offset = SIMD2<Double>(0, 0)
        var n2Point: DVec3 { DVec3(n2Offset.x, n2Y, n2Offset.y) }
        var length: Double
        var side: Double = 0          // fairing halves: +1 / −1
        var radius: Double = StackAssembly.radius           // hull radius (aero reference, ground contact, fairing hinge)
        var mixtureRatio: Double = StackAssembly.mixtureRatio
        // rigid body / aero / structure (phys-rigid-aero; all optional, defaults derive from the fields above)
        var inertiaTensor: InertiaTensor? = nil             // full dry tensor about `com` (nil = diagonal `inertia`)
        var massStations: [MassItem]? = nil                 // dry mass distribution (structure); nil = one item at `com`
        var aeroProfile: [SIMD2<Double>]? = nil             // outer mold line (y, r), increasing y; nil = cylinder 0…length
        var aeroSurfaces: [AeroSurface] = []                // fins / grid fins / flaps, segment frame
        var joints: [StructuralJoint] = []                  // structural stations, segment frame
        var dryInertia: InertiaTensor { inertiaTensor ?? InertiaTensor.diagonal(inertia) }
        var profile: [SIMD2<Double>] { aeroProfile ?? [SIMD2(0, radius), SIMD2(max(length, 0.05), radius)] }
        /// PROPULSION HOOK: detailed tanks (builder crafts: one oxidiser + fuel pair per tank part). Empty = build the
        /// tanks from `lox` / `ch4` (the TSR preset). `lox` / `ch4` stay the aggregate (visuals, guidance).
        var tankLayout: [TankSpec] = []
        /// Outer hull section by section (entry heating + water, Parts/HullSections.swift). nil = a generic stainless
        /// cylinder of `radius` × `length`; [] = no hull (stand-in pieces that are never drawn).
        var hull: [HullSection]? = nil
    }

    private static func hull(_ h: Double) -> HullProfile { HullProfile(points: [SIMD2(0, radius), SIMD2(h, radius)]) }

    private static func finish(_ a: VehicleAssembly, name: String, length: Double) -> SegmentSpec {
        let mp = a.massProperties()
        var s = SegmentSpec(name: name, assembly: a, mass: mp.mass, com: mp.com,
                            inertia: DVec3(mp.inertia.xx, mp.inertia.yy, mp.inertia.zz), length: length)
        s.inertiaTensor = mp.inertia
        var stations: [MassItem] = []
        for inst in a.instances where inst.template.massKg > 0 {
            stations.append(MassItem(inst.template.massKg, inst.transform.point(inst.template.com),
                                     inst.template.inertia.rotated(inst.transform.rotation)))
        }
        // lines (feed lines, raceways) are spread over the hull: fold their mass into the parts proportionally
        let partMass: Double = stations.reduce(0) { $0 + $1.mass }
        if partMass > 0 && mp.mass > partMass {
            let k: Double = mp.mass / partMass
            for i in stations.indices { stations[i].mass *= k }
        }
        s.massStations = stations
        return s
    }

    /// Four grid fins (Falcon-style titanium lattices, 1.2 × 1.4 m) at `phase` + k·90° near the top of the booster
    /// interstage: stowed flat on ascent, deployed after staging; each rolls about its radial hinge. Same places as
    /// the stowed fins StackMesh (TSR: above the RCS panels, clear of the +Z raceway) and CraftMesh (builder) draw
    /// (out = (sin a, 0, cos a)).
    static let gridFinPhase = Double.pi / 4
    static let gridFinDrop = 0.8                 // fin centre below the booster top (StackMesh draws it there too)
    static func gridFins(y: Double, radius r: Double, prefix: String, phase: Double = gridFinPhase) -> [AeroSurface] {
        var out: [AeroSurface] = []
        for k in 0..<4 {
            let a: Double = Double(k) * Double.pi / 2 + phase
            let radial = DVec3(sin(a), 0, cos(a))
            let tangent = DVec3(cos(a), 0, -sin(a))
            let pos: DVec3 = radial * (r + 0.75) + DVec3(0, y, 0)
            out.append(AeroSurface(id: "\(prefix).gridfin.\(k)", kind: .gridFin, position: pos, normal: tangent, hinge: radial,
                                   area: 1.2 * 1.4, aspect: 1, maxDeflection: 20 * Double.pi / 180, deployable: true))
        }
        return out
    }

    /// Fairing outer mold line: cylinder, then a tangent ogive to a blunt tip (segment frame, base at y = 0).
    static func fairingProfile(radius r: Double, cylinder lc: Double, nose ln: Double, tip: Double = 0.35) -> [SIMD2<Double>] {
        var pts: [SIMD2<Double>] = [SIMD2(0, r), SIMD2(lc, r)]
        let rho: Double = (r * r + ln * ln) / (2 * r)
        let n = 12
        var last = SIMD2<Double>(lc, r)
        for i in 1...n {
            let x: Double = ln * Double(i) / Double(n)
            let rx: Double = (rho * rho - x * x).squareRoot() + r - rho
            if rx <= tip { break }
            last = SIMD2(lc + x, rx)
            pts.append(last)
        }
        pts.append(SIMD2(last.x + 0.15, 0))                 // blunt cap
        return pts
    }

    /// Flush RCS ports as drawn (StackMesh.rcsPanel) and where the cold-gas puffs leave the skin: per pod a recessed
    /// panel with four nozzle ports (+t, −t tangential at ±rcsPortTangent, +y, −y axial at ±rcsPortAxial). The sim's
    /// thrust points are these ports too (addRCS), mirrored in tools/tsr_harness/tsr_model.py rcs_port().
    static var boosterRCSY: Double { boosterTankTop + 4.5 }      // pod centre, booster segment frame
    static var upperRCSY: Double { upperTankTop + 0.9 }          // pod centre, upper segment frame
    static let rcsPortTangent = 0.30
    static let rcsPortAxial = 0.36
    static let rcsPanelHalfWidth = 0.42
    static let rcsPanelHalfHeight = 0.50
    /// Pod angle k (sim convention: radial = (cos a, 0, sin a), tangent +x = (sin a, 0, −cos a)).
    static func rcsPodAngle(_ k: Int) -> Double { Double.pi / 4 + Double(k) * Double.pi / 2 }
    /// Port j (0 +t, 1 −t, 2 +y, 3 −y) of pod k on a hull of radius r at height y (segment frame): position on the
    /// skin and the exhaust direction (tangential ports scarfed along the skin, axial ports along ±Y, both with a
    /// little outward cant so the gas clears the hull).
    static func rcsPort(pod k: Int, port j: Int, y: Double, radius r: Double = radius) -> (position: DVec3, exhaust: DVec3) {
        rcsPort(angle: rcsPodAngle(k), port: j, y: y, radius: r)
    }
    /// Same for a pod at any angle a (builder crafts place pods anywhere around the hull).
    static func rcsPort(angle a: Double, port j: Int, y: Double, radius r: Double) -> (position: DVec3, exhaust: DVec3) {
        let rad = DVec3(cos(a), 0, sin(a)), tan = DVec3(sin(a), 0, -cos(a))
        switch j {
        case 0, 1:
            let s: Double = j == 0 ? 1 : -1
            let th = s * rcsPortTangent / r
            let radPart: DVec3 = rad * cos(th)
            let tanPart: DVec3 = tan * sin(th)
            let dirOut: DVec3 = radPart + tanPart                                 // radial at the port
            let dirTan: DVec3 = simd_normalize(simd_cross(DVec3(0, 1, 0), dirOut)) * s   // along the skin, away from the panel centre
            let pos: DVec3 = dirOut * r + DVec3(0, y, 0)
            let ex: DVec3 = simd_normalize(dirTan + dirOut * 0.25)
            return (pos, ex)
        default:
            let s: Double = j == 2 ? 1 : -1
            let pos: DVec3 = rad * r + DVec3(0, y + s * rcsPortAxial, 0)
            let ex: DVec3 = simd_normalize(DVec3(0, s, 0) + rad * 0.25)
            return (pos, ex)
        }
    }

    /// Four RCS quad pods at 45° + k·90° on the hull at height y; each pod carries t+x, t−x (tangential) and t+y, t−y
    /// (axial) cold-gas thrusters. Returns the thrusters in the pod order (pod k → ids k·4 … k·4+3).
    private static func addRCS(_ a: VehicleAssembly, y: Double, force: Double, prefix: String) -> [Thruster] {
        let thr = PartLibrary.rcsThruster(force: force)
        var out: [Thruster] = []
        for k in 0..<4 {
            let ang = Double.pi / 4 + Double(k) * Double.pi / 2
            let h = a.add("rcsPod", PartLibrary.rcsPod(),
                          PartTransform(rotation: TV1Assembly.facing(ang), translation: TV1Assembly.radial(ang) * radius + DVec3(0, y, 0)))
            let ids = [a.attach("rcs+t", thr, childNode: "mount", to: h, node: "t+x"),
                       a.attach("rcs-t", thr, childNode: "mount", to: h, node: "t-x"),
                       a.attach("rcs+y", thr, childNode: "mount", to: h, node: "t+y"),
                       a.attach("rcs-y", thr, childNode: "mount", to: h, node: "t-y")]
            // thrust acts at the FLUSH port as drawn (rcsPort: skin position + canted exhaust); the pod / thruster
            // parts above only carry the valve + plumbing mass
            for j in 0..<ids.count {
                let port = rcsPort(pod: k, port: j, y: y)
                out.append(Thruster(id: "\(prefix).rcs.\(k * 4 + j)", position: port.position, exhaust: port.exhaust, force: force))
            }
        }
        return out
    }

    static func booster() -> SegmentSpec {
        let L = PartLibrary.self
        let a = VehicleAssembly(name: "TSR booster", hull: hull(boosterTop))
        a.add("aftSkirt", L.aftSkirt(bottomRadius: radius, topRadius: radius, height: boosterSkirt, wall: 0.006), PartTransform())
        a.add("octaweb", L.thrustStructure(mass: 9_000, radius: 2.6, height: 1.2), PartTransform(translation: DVec3(0, 0.4, 0)))
        let def = EngineModel.raptor3.def
        var engines: [EngineSlot] = []
        for k in 0..<9 {
            var x = 0.0, z = 0.0
            if k > 0 {
                let ang = Double(k - 1) * Double.pi / 4
                x = ringRadius * sin(ang); z = ringRadius * cos(ang)          // same layout as StackMesh (ring starts on +Z)
            }
            a.add("raptor\(k)", L.raptorEngine(def), PartTransform(translation: DVec3(x, 0, z)))
            engines.append(EngineSlot(id: "booster.engine.\(k)", pivot: DVec3(x, boosterEnginePivotY, z), exit: DVec3(x, -def.heightM, z),
                                      ring: k > 0, maxGimbalDeg: k == 0 ? 8 : 6))
        }
        a.add("loxBarrel", L.tankBarrel(radius: radius, height: boosterLOXHeight, wall: 0.004), PartTransform(translation: DVec3(0, boosterSkirt, 0)))
        a.add("aftDome", L.dome(radius: liquidRadius, height: 1.2), PartTransform(translation: DVec3(0, boosterSkirt, 0)))
        a.add("commonDome", L.dome(radius: liquidRadius, height: 1.2), PartTransform(translation: DVec3(0, boosterSkirt + boosterLOXHeight, 0)))
        a.add("ch4Barrel", L.tankBarrel(radius: radius, height: boosterCH4Height, wall: 0.004),
              PartTransform(translation: DVec3(0, boosterSkirt + boosterLOXHeight, 0)))
        a.add("forwardDome", L.dome(radius: liquidRadius, height: 1.2), PartTransform(translation: DVec3(0, boosterTankTop, 0)))
        a.add("interstage", L.interstage(radius: radius, height: interstageHeight, wall: 0.005), PartTransform(translation: DVec3(0, boosterTankTop, 0)))
        a.add("avionics", L.equipment(mass: 4_000 - copvDryMass, radius: 2.5), PartTransform(translation: DVec3(0, boosterTankTop + 1.0, 0)))
        a.add("rcsTank", L.copvTank(diameter: copvDiameter, length: copvLength),
              PartTransform(translation: boosterCOPV - DVec3(0, copvLength / 2, 0)))
        let rcs = addRCS(a, y: boosterRCSY, force: boosterRCSForce, prefix: "booster")
        var s = finish(a, name: "booster", length: boosterTop)
        s.engines = engines
        s.rcs = rcs
        s.lox = Tank(capacity: boosterPropellant * mixtureRatio / (1 + mixtureRatio) - copvDisplacedLOX, baseY: boosterSkirt, density: loxDensity)
        s.ch4 = Tank(capacity: boosterPropellant / (1 + mixtureRatio), baseY: boosterSkirt + boosterLOXHeight, density: ch4Density)
        s.n2Capacity = boosterN2
        s.n2Y = boosterCOPV.y
        s.n2Offset = SIMD2(boosterCOPV.x, boosterCOPV.z)
        s.aeroSurfaces = gridFins(y: boosterTop - gridFinDrop, radius: radius, prefix: "booster")
        let J = Structure.self
        s.joints = [J.joint("thrust structure", y: 0.3, radius: radius, kind: .thrustStructure),
                    J.joint("aft skirt", y: boosterSkirt, radius: radius, kind: .thrustStructure),
                    J.joint("LOX tank", y: boosterSkirt + boosterLOXHeight / 2, radius: radius, kind: .tank),
                    J.joint("common dome", y: boosterSkirt + boosterLOXHeight, radius: radius, kind: .tank),
                    J.joint("CH4 tank", y: boosterSkirt + boosterLOXHeight + boosterCH4Height / 2, radius: radius, kind: .tank),
                    J.joint("interstage", y: boosterTankTop, radius: radius, kind: .interstage)]
        s.hull = tsrHull("booster")
        return s
    }

    static func upper() -> SegmentSpec {
        let L = PartLibrary.self
        let a = VehicleAssembly(name: "TSR upper stage", hull: hull(upperTop))
        a.add("aftSkirt", L.aftSkirt(bottomRadius: radius, topRadius: radius, height: upperSkirt, wall: 0.005), PartTransform())
        a.add("thrustPuck", L.thrustStructure(mass: 2_500, radius: 1.2, height: 0.6), PartTransform(translation: DVec3(0, upperEngineMountY, 0)))
        let def = EngineModel.raptor3Vac.def
        a.add("rvac", L.raptorVacEngine(def, mass: 2_100), PartTransform(translation: DVec3(0, upperEngineMountY, 0)))
        let engines = [EngineSlot(id: "upper.engine.0", pivot: DVec3(0, upperEnginePivotY, 0), exit: DVec3(0, upperEngineMountY - def.heightM, 0),
                                  ring: false, maxGimbalDeg: def.maxGimbalDeg)]
        a.add("loxBarrel", L.tankBarrel(radius: radius, height: upperLOXHeight, wall: 0.004), PartTransform(translation: DVec3(0, upperSkirt, 0)))
        a.add("aftDome", L.dome(radius: liquidRadius, height: 1.2), PartTransform(translation: DVec3(0, upperSkirt, 0)))
        a.add("commonDome", L.dome(radius: liquidRadius, height: 1.2), PartTransform(translation: DVec3(0, upperSkirt + upperLOXHeight, 0)))
        a.add("ch4Barrel", L.tankBarrel(radius: radius, height: upperCH4Height, wall: 0.004),
              PartTransform(translation: DVec3(0, upperSkirt + upperLOXHeight, 0)))
        a.add("forwardDome", L.dome(radius: liquidRadius, height: 1.2), PartTransform(translation: DVec3(0, upperTankTop, 0)))
        a.add("forwardSkirt", L.aftSkirt(bottomRadius: radius, topRadius: radius, height: forwardSkirt, wall: 0.005),
              PartTransform(translation: DVec3(0, upperTankTop, 0)))
        a.add("avionics", L.equipment(mass: 2_500 - copvDryMass, radius: 2.4), PartTransform(translation: DVec3(0, upperTankTop + 0.6, 0)))
        a.add("rcsTank", L.copvTank(diameter: copvDiameter, length: copvLength),
              PartTransform(translation: upperCOPV - DVec3(0, copvLength / 2, 0)))
        a.add("payloadAdapter", L.payloadAdapter(mass: 400, radius: 1.0, height: adapterHeight), PartTransform(translation: DVec3(0, upperTop, 0)))
        let rcs = addRCS(a, y: upperRCSY, force: upperRCSForce, prefix: "upper")
        var s = finish(a, name: "upper", length: upperTop + adapterHeight)
        s.engines = engines
        s.rcs = rcs
        s.lox = Tank(capacity: upperPropellant * mixtureRatio / (1 + mixtureRatio) - copvDisplacedLOX, baseY: upperSkirt, density: loxDensity)
        s.ch4 = Tank(capacity: upperPropellant / (1 + mixtureRatio), baseY: upperSkirt + upperLOXHeight, density: ch4Density)
        s.n2Capacity = upperN2
        s.n2Y = upperCOPV.y
        s.n2Offset = SIMD2(upperCOPV.x, upperCOPV.z)
        s.aeroProfile = [SIMD2(0, radius), SIMD2(upperTop, radius), SIMD2(upperTop, 1.0), SIMD2(upperTop + adapterHeight, 1.0)]
        let J = Structure.self
        s.joints = [J.joint("stage separation", y: 0, radius: radius, kind: .separation),
                    J.joint("upper aft skirt", y: upperSkirt, radius: radius, kind: .skirt),
                    J.joint("upper LOX tank", y: upperSkirt + upperLOXHeight / 2, radius: radius, kind: .tank),
                    J.joint("upper CH4 tank", y: upperSkirt + upperLOXHeight + upperCH4Height / 2, radius: radius, kind: .tank),
                    J.joint("forward skirt", y: upperTankTop, radius: radius, kind: .skirt)]
        s.hull = tsrHull("upper")
        return s
    }

    /// Fairing half: side +1 = the +X half (StackMesh fairingA), −1 = the −X half (fairingB, the same part turned π about +Y).
    static func fairingHalf(side: Double) -> SegmentSpec {
        let a = VehicleAssembly(name: "TSR fairing", hull: hull(fairingLength))
        let rot = side > 0 ? simd_quatd(ix: 0, iy: 0, iz: 0, r: 1) : simd_quatd(angle: Double.pi, axis: DVec3(0, 1, 0))
        a.add("fairingHalf", PartLibrary.fairingHalf(radius: radius, cylinder: fairingCylinder, nose: fairingNose, wall: 0.0025),
              PartTransform(rotation: rot, translation: .zero))
        var s = finish(a, name: side > 0 ? "fairing.plusX" : "fairing.minusX", length: fairingLength)
        s.side = side
        s.aeroProfile = fairingProfile(radius: radius, cylinder: fairingCylinder, nose: fairingNose)
        s.joints = [Structure.joint("fairing base", y: 0, radius: radius, kind: .fairingBase)]
        s.hull = tsrHull(s.name)
        return s
    }

    static func payload() -> SegmentSpec {
        let a = VehicleAssembly(name: "Banana", hull: hull(bananaLength))
        a.add("banana", PartLibrary.bananaPayload(mass: payloadMass, length: bananaLength), PartTransform())
        var s = finish(a, name: "payload", length: bananaLength)
        s.radius = 0.02                                   // the banana: thin (aero / ground contact use its own size)
        s.joints = [Structure.joint("payload adapter", y: 0, radius: 1.0, kind: .adapter)]
        s.hull = tsrHull("payload")
        return s
    }
}

/// What FlightSim flies: booster + upper stage + two fairing halves + payload, and where they sit in the stack.
/// The TSR is the default; CraftFlight maps a builder craft onto the same layout.
struct FlightDesign {
    var booster: StackAssembly.SegmentSpec
    var upper: StackAssembly.SegmentSpec
    var fairingPlus: StackAssembly.SegmentSpec
    var fairingMinus: StackAssembly.SegmentSpec
    var payload: StackAssembly.SegmentSpec
    var boosterTop: Double            // upper-stage base, booster frame
    var fairingBaseY: Double          // fairing base above the upper-stage base
    var payloadBaseY: Double          // payload base above the upper-stage base

    static func tsr() -> FlightDesign {
        let A = StackAssembly.self
        return FlightDesign(booster: A.booster(), upper: A.upper(), fairingPlus: A.fairingHalf(side: 1), fairingMinus: A.fairingHalf(side: -1),
                        payload: A.payload(), boosterTop: A.boosterTop, fairingBaseY: A.upperTop, payloadBaseY: A.upperTop + A.adapterHeight)
    }
}
