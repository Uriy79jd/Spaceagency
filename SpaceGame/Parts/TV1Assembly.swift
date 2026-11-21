import Foundation
import simd

/// TV-1 (Test Vehicle 1) assembled from the part library, after Ren's reference IMG_2594: a squat Ø9 m
/// wrinkled stainless barrel with weld rings, a domed top ringed with small tubular fittings, three angled
/// tripod legs hinged high on the barrel with foot pads, a conical aft skirt over an inverted aft dome and the
/// Raptor, external plumbing / conduits / raceway down the side, a round access hatch, and six quad RCS pods.
///
/// Body frame: origin on the ground plane under the vehicle axis (the foot-pad bottoms are at y = 0), +Y up.
/// Foundation + simd only: TV1Vehicle (physics) and TV1Mesh (renderer) both read this one assembly.
enum TV1Assembly {
    static let radius = 4.5
    static let skirtBottom = 3.4
    static let skirtBottomRadius = 3.6
    static let barrelBottom = 5.4
    static let barrelTop = 14.4
    static let domeHeight = 3.2
    static var top: Double { barrelTop + domeHeight }          // 17.6 m
    static let aftDomeRise = 1.4                                 // inverted aft dome apex above the barrel bottom
    static let mountHeight = 6.5                                 // Raptor attach face (top of the gimbal block)
    static let hingeHeight = 13.6                                // leg upper hinges, just under the dome weld
    static let footRadius = 7.6                                  // foot-pad centres from the axis
    static let legAngles: [Double] = [90, 210, 330].map { $0 * .pi / 180 }   // feet clear of the +X flame trench
    static let podAngles: [Double] = [30, 150, 270].map { $0 * .pi / 180 }   // RCS pods between the legs
    static let rcsTopHeight = 12.6
    static let rcsLowHeight = 6.3
    static let ballastMass = 40_000.0                            // test-article ballast ring in the aft skirt

    static let hull = HullProfile(points: {
        var p: [SIMD2<Double>] = [SIMD2(skirtBottom, skirtBottomRadius), SIMD2(barrelBottom, radius), SIMD2(barrelTop, radius)]
        for i in 1...8 {
            let t = Double(i) / 8
            p.append(SIMD2(barrelTop + domeHeight * t, radius * sqrt(max(1 - t * t, 0))))
        }
        return p
    }())

    /// Radial unit vector and the rotation that turns a part's +Z (outward) toward angle `a` about +Y.
    static func radial(_ a: Double) -> DVec3 { DVec3(cos(a), 0, sin(a)) }
    static func facing(_ a: Double) -> simd_quatd { simd_quatd(angle: .pi / 2 - a, axis: DVec3(0, 1, 0)) }

    struct Pod {
        var housing: Int
        var center: DVec3                      // body frame, housing centre
        var plus: Int                          // instance index of the "+tangent" thruster (t+x)
        var minus: Int                         // "−tangent" thruster (t−x)
        var top: Bool
    }

    /// The assembled vehicle. Built once (parts are immutable at runtime; damage is a separate state).
    static let shared: Built = build()

    final class Built {
        let assembly: VehicleAssembly
        let dry: AssemblyMass
        let pods: [Pod]
        let feet: [DVec3]                      // foot-pad bottoms (ground contacts), body frame
        let vents: [(DVec3, DVec3)]            // vent outlets (position, jet direction), body frame
        let engineMount: Int
        init(assembly: VehicleAssembly, pods: [Pod], feet: [DVec3], vents: [(DVec3, DVec3)], engineMount: Int) {
            self.assembly = assembly
            self.pods = pods
            self.feet = feet
            self.vents = vents
            self.engineMount = engineMount
            dry = assembly.massProperties()
        }
    }

    static func build() -> Built {
        let a = VehicleAssembly(name: "TV-1", hull: hull)
        let L = PartLibrary.self
        // --- primary structure ---
        let skirt = a.add("aftSkirt", L.aftSkirt(bottomRadius: skirtBottomRadius, topRadius: radius, height: barrelBottom - skirtBottom),
                          PartTransform(translation: DVec3(0, skirtBottom, 0)))
        let barrel = a.add("barrel", L.tankBarrel(radius: radius, height: barrelTop - barrelBottom, stringers: 6),
                           PartTransform(translation: DVec3(0, barrelBottom, 0)))
        a.add("forwardDome", L.dome(radius: radius, height: domeHeight, id: "forwardDome"), PartTransform(translation: DVec3(0, barrelTop, 0)))
        a.add("aftDome", L.dome(radius: radius - 0.02, height: aftDomeRise, wall: 0.005, id: "aftDome"),
              PartTransform(translation: DVec3(0, barrelBottom, 0)))
        // engine mount under the aft dome apex, the Raptor on it
        let mountPart = L.raptorMount(height: barrelBottom + aftDomeRise - mountHeight)
        let mount = a.add("raptorMount", mountPart, PartTransform(translation: DVec3(0, mountHeight, 0)))
        a.add("raptor", L.raptorEngine(PartCatalog.shared.part("raptor3") ?? .raptor3Fallback), PartTransform(translation: DVec3(0, mountHeight, 0)))
        a.add("equipment", L.equipment(mass: 6_500, radius: 3.4), PartTransform(translation: DVec3(0, 12.2, 0)))
        a.add("ballast", L.ballastRing(mass: ballastMass, radius: 3.3), PartTransform(translation: DVec3(0, 4.25, 0)))
        _ = skirt; _ = barrel

        // --- tripod legs ---
        var feet: [DVec3] = []
        let hingeR = radius + 0.22
        let braceY = 4.0
        let braceR = hull.radius(at: braceY) + 0.16
        for (i, ang) in legAngles.enumerated() {
            let leg = L.landingLeg(footOut: footRadius - hingeR, footDown: hingeHeight, braceDown: hingeHeight - braceY, braceIn: hingeR - braceR)
            let idx = a.add("leg\(i)", leg, PartTransform(rotation: facing(ang), translation: radial(ang) * hingeR + DVec3(0, hingeHeight, 0)))
            if let f = a.instances[idx].nodeBody("foot") { feet.append(f.position) }
        }

        // --- forward dome fittings: eight tubular fittings around the shoulder (two are vents) + crown cap ---
        var vents: [(DVec3, DVec3)] = []
        for k in 0..<8 {
            let ang = (Double(k) + 0.5) / 8 * 2 * .pi
            let t = 0.55                                  // height fraction on the dome
            let y = barrelTop + domeHeight * t
            let r = radius * sqrt(1 - t * t)
            // dome surface normal of the spheroid (x²/R² + y²/H² = 1)
            let nrm = simd_normalize(DVec3(cos(ang) * r / (radius * radius), (y - barrelTop) / (domeHeight * domeHeight), sin(ang) * r / (radius * radius)))
            let vent = k == 1 || k == 5
            let fit = L.domeFitting(length: vent ? 0.85 : 0.62, radius: vent ? 0.13 : 0.10, vent: vent)
            // short tubes lying on the shoulder along the meridian, standing slightly proud of the skin (the
            // reference's white fittings around the dome)
            let mer = simd_normalize(radial(ang) * (radius * t / sqrt(1 - t * t)) + DVec3(0, -domeHeight, 0))
            let axis = simd_normalize(nrm * 0.55 + mer * 0.8)
            let rot = frameAligning(axis: axis, toward: DVec3(0, 1, 0))
            let base = DVec3(cos(ang) * r, y, sin(ang) * r)
            let idx = a.add(vent ? "vent\(k)" : "fitting\(k)", fit, PartTransform(rotation: rot, translation: base))
            if vent, let o = a.instances[idx].nodeBody("outlet") { vents.append((o.position, o.direction)) }
        }
        a.add("crownCap", L.domeFitting(length: 0.35, radius: 0.32), PartTransform(translation: DVec3(0, top - 0.04, 0)))
        // side vents on the barrel (LOX / CH4 depress, as in the annotated reference)
        for (ang, y) in [(-0.35, 9.3), (2.6, 6.9)] {
            let n = radial(ang)
            let idx = a.add("sideVent", L.domeFitting(length: 0.45, radius: 0.12, vent: true),
                            PartTransform(rotation: quatFromTo(DVec3(0, 1, 0), n), translation: n * radius + DVec3(0, y, 0)))
            if let o = a.instances[idx].nodeBody("outlet") { vents.append((o.position, o.direction)) }
        }

        // --- access hatch / porthole on the barrel (reference: round hatch left of the plumbing) ---
        let hatchAng = -0.18
        a.add("hatch", L.hatch(radius: 0.55), PartTransform(rotation: facing(hatchAng), translation: radial(hatchAng) * radius + DVec3(0, 10.6, 0)))

        // --- RCS: six quad pods (three per ring between the legs); each pod instantiates four thrusters ---
        var pods: [Pod] = []
        let thr = L.rcsThruster()
        for top in [true, false] {
            for ang in podAngles {
                let y = top ? rcsTopHeight : rcsLowHeight
                let h = a.add("rcsPod", L.rcsPod(), PartTransform(rotation: facing(ang), translation: radial(ang) * radius + DVec3(0, y, 0)))
                let p = a.attach("rcs+t", thr, childNode: "mount", to: h, node: "t+x")
                let m = a.attach("rcs-t", thr, childNode: "mount", to: h, node: "t-x")
                a.attach("rcs+y", thr, childNode: "mount", to: h, node: "t+y")
                a.attach("rcs-y", thr, childNode: "mount", to: h, node: "t-y")
                let c = a.instances[h].transform.point(a.instances[h].template.com)
                pods.append(Pod(housing: h, center: c, plus: p, minus: m, top: top))
            }
        }

        // --- lines: N₂ feed lines from every pod to the bottle bay manifold, raceway, pipe runs, conduits ---
        let manifoldAng = 0.0                              // plumbing column on the +X side (faces the trench)
        let manifoldTop = DVec3(cos(manifoldAng) * (radius + 0.3), 11.8, sin(manifoldAng) * (radius + 0.3))
        for pod in pods {
            let podAng = atan2(pod.center.z, pod.center.x)
            // run around the hull at the pod's ring height, then up/down to the manifold
            a.addLine(LineSpec(name: "n2Feed", from: .node(pod.housing, "feed"), to: .port(manifoldTop, DVec3(0, pod.top ? 1 : -1, 0)),
                               radius: 0.035, style: .pipe, standoff: 0.16, clampSpacing: 1.0, linearDensity: 2.5,
                               via: [SIMD2(podAng, pod.center.y - 0.6), SIMD2(manifoldAng + (podAng > 0 ? 0.12 : -0.12), pod.center.y - 0.6)]))
        }
        // main raceway (cable tray) from the forward equipment ring down the barrel and skirt
        let rwAng = 0.16
        a.addLine(LineSpec(name: "raceway", from: .port(radial(rwAng) * (radius + 0.05) + DVec3(0, 14.2, 0), DVec3(0, 1, 0)),
                           to: .port(radial(rwAng) * (skirtBottomRadius + 0.05) + DVec3(0, skirtBottom + 0.3, 0), DVec3(0, -1, 0)),
                           radius: 0.17, style: .raceway, standoff: 0.2, clampSpacing: 0.9, linearDensity: 22))
        // pressurisation / autogenous lines and the fuel downcomer beside the raceway
        for (k, (dA, r, dens)) in [(0.055, 0.075, 9.0), (0.09, 0.05, 5.0), (-0.07, 0.11, 16.0)].enumerated() {
            let ang = rwAng + dA
            a.addLine(LineSpec(name: k == 2 ? "fuelDowncomer" : "pressLine\(k)", from: .port(radial(ang) * radius + DVec3(0, 14.3 - Double(k) * 0.6, 0), radial(ang)),
                               to: .port(radial(ang) * (skirtBottomRadius + 0.02) + DVec3(0, skirtBottom + 0.5, 0), DVec3(0, -1, 0)),
                               radius: r, style: .pipe, standoff: 0.16 + r, clampSpacing: 1.4, linearDensity: dens))
        }
        // electrical conduits: thin runs on the far side and up to the dome fittings
        for (k, ang) in [2.15, 2.25, -2.0].enumerated() {
            a.addLine(LineSpec(name: "conduit\(k)", from: .port(radial(ang) * radius + DVec3(0, 14.0, 0), DVec3(0, 1, 0)),
                               to: .port(radial(ang) * radius + DVec3(0, 5.6, 0), DVec3(0, -1, 0)),
                               radius: 0.03, style: .conduit, standoff: 0.08, clampSpacing: 0.8, linearDensity: 1.5))
        }
        // vent line from the dome down to the barrel side vent
        a.addLine(LineSpec(name: "ventLine", from: .port(DVec3(radius * 0.62 * cos(-0.35), barrelTop + domeHeight * 0.78, radius * 0.62 * sin(-0.35)), DVec3(0, 1, 0)),
                           to: .port(radial(-0.35) * radius + DVec3(0, 9.9, 0), radial(-0.35)),
                           radius: 0.06, style: .pipe, standoff: 0.14, clampSpacing: 1.2, linearDensity: 4,
                           via: [SIMD2(-0.35, barrelTop + 0.4)]))
        a.resolveLines()
        return Built(assembly: a, pods: pods, feet: feet, vents: vents, engineMount: mount)
    }
}
